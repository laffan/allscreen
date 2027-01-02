// CarnetCore.h
//
// The paint engine's physics, written once and compiled twice:
//   * by the Metal compiler for the iPad (Kernels.metal includes this file)
//   * by clang as C++ for the verification harness in /harness, which runs
//     the very same functions on the CPU and writes images of test strokes.
//
// Everything here is a pure function of values: the kernels gather texels,
// call into this file, and write the results back. See CarnetCompat.h for
// the language subset that keeps both compilers happy.
//
// Model overview
// --------------
//   paper    relief, absorbency and albedo of the chosen surface; it can
//            be swapped under the other layers at any time
//   base     dry reflectance beneath the wet paint as it would look on white
//            paper, plus how much of the paper still shows through (rgb, a)
//   oil      wet paint layer: color + volume (thickness), opaque by volume
//   stain    ink pigment deposited in/on the surface, a transparent glaze
//            (Beer-Lambert optical density per RGB channel) on top of paint
//   ink      surface water: depth + suspended pigment density; flows as a
//            thin film over the paper relief, soaks in, evaporates
//   moisture water held by the paper fibres
//   pencil   amount + burnish (compressed tooth) + color, on top of all
//
// Paint colors mix with a Kubelka-Munk model in the spectral domain
// (method and data from spectral.js by Ronald van Wijnen, MIT licence, see
// THIRD_PARTY_NOTICES.md). Inks mix by adding optical density, which is
// what transparent dyes physically do.

#ifndef CARNET_CORE_H
#define CARNET_CORE_H

#include "CarnetTypes.h"
#include "CarnetCompat.h"

namespace carnet {

SPL_CONSTANT float PI_F = 3.14159265f;

// ---------------------------------------------------------------------------
// Tuning constants that are not surface specific
// ---------------------------------------------------------------------------

// Ink depth is measured in brush-film units. Transport rates are per
// second; inkFaceFlux bounds export per face so four faces stay positive.
SPL_CONSTANT float INK_HWET     = 0.012f;
SPL_CONSTANT float INK_HMIN     = 0.002f;
SPL_CONSTANT float INK_HCAP     = 4.0f;
SPL_CONSTANT float WATER_RELIEF = 0.9f;    // water depth -> pixels, for shading

// Oil / heavy-body paint.
SPL_CONSTANT float OIL_DEPOSIT  = 0.18f;   // fraction of brush paint left per dab
SPL_CONSTANT float OIL_PICKUP   = 0.15f;   // fraction of wet canvas paint lifted
SPL_CONSTANT float OIL_REFILL   = 0.35f;   // belly -> contact layer refill rate
SPL_CONSTANT float OIL_VTARGET  = 0.85f;   // contact-layer volume of a full brush
SPL_CONSTANT float OIL_VMAX     = 3.0f;    // thickest paint a pixel can hold
SPL_CONSTANT float OIL_HIDING   = 13.0f;   // opacity per unit volume
SPL_CONSTANT float OIL_STARVED  = 0.10f;   // contact-layer volume under which the brush's weak hairs let go
SPL_CONSTANT float OIL_LOADED   = 0.35f;   // and from which every hair lays paint
SPL_CONSTANT float OIL_RELIEF   = 1.7f;    // paint volume -> pixels, for shading

// Graphite.
SPL_CONSTANT float GRAPHITE_RATE = 2.35f;   // deposit per pass at full contact
SPL_CONSTANT float GRAPHITE_MAX  = 1.40f;  // tooth saturation

// ---------------------------------------------------------------------------
// Hashing and noise
// ---------------------------------------------------------------------------

SPL_INLINE uint hashU(uint x)
{
    x ^= x >> 16; x *= 0x7feb352dU;
    x ^= x >> 15; x *= 0x846ca68bU;
    x ^= x >> 16;
    return x;
}

SPL_INLINE uint hash2i(int x, int y, uint seed)
{
    return hashU(uint(x) * 0x8da6b343U + hashU(uint(y) * 0xd8163841U + seed * 0xcb1ab31fU));
}

SPL_INLINE float h01(uint h) { return float(h >> 8) * (1.0f / 16777216.0f); }

SPL_INLINE float2 h2(uint h) { return f2(h01(h), h01(hashU(h ^ 0x9e3779b9U))); }

SPL_INLINE float gradDot(int x, int y, uint seed, float2 d)
{
    float a = h01(hash2i(x, y, seed)) * 6.2831853f;
    return cos(a) * d.x + sin(a) * d.y;
}

// Gradient noise, roughly [-0.7, 0.7].
SPL_INLINE float gnoise(float2 p, uint seed)
{
    float2 i = floor(p);
    float2 f = p - i;
    int ix = int(i.x);
    int iy = int(i.y);
    float a = gradDot(ix,     iy,     seed, f);
    float b = gradDot(ix + 1, iy,     seed, f - f2(1.0f, 0.0f));
    float c = gradDot(ix,     iy + 1, seed, f - f2(0.0f, 1.0f));
    float d = gradDot(ix + 1, iy + 1, seed, f - f2(1.0f, 1.0f));
    float2 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

SPL_INLINE float fbm(float2 p, int octaves, uint seed)
{
    float sum = 0.0f;
    float amp = 0.5f;
    float norm = 0.0f;
    for (int o = 0; o < octaves; ++o) {
        sum += amp * gnoise(p, seed + uint(o) * 1013U);
        norm += amp;
        p = p * 2.03f + f2(17.3f, 9.1f);
        amp *= 0.5f;
    }
    return sum / norm;
}

// Cellular noise: (distance to nearest feature, distance to second nearest).
SPL_INLINE float2 worley(float2 p, uint seed)
{
    float2 i = floor(p);
    float2 f = p - i;
    float d1 = 9.0f;
    float d2 = 9.0f;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            uint h = hash2i(int(i.x) + x, int(i.y) + y, seed);
            float2 o = f2(float(x), float(y)) + h2(h) - f;
            float d = dot(o, o);
            if (d < d1) { d2 = d1; d1 = d; }
            else if (d < d2) { d2 = d; }
        }
    }
    return f2(sqrt(d1), sqrt(d2));
}

// ---------------------------------------------------------------------------
// Color
// ---------------------------------------------------------------------------

SPL_INLINE float srgbToLinear(float c)
{
    return c <= 0.04045f ? c / 12.92f : pow((c + 0.055f) / 1.055f, 2.4f);
}

SPL_INLINE float3 srgbToLinear(float3 c)
{
    return f3(srgbToLinear(c.x), srgbToLinear(c.y), srgbToLinear(c.z));
}

SPL_INLINE float linearToSrgb(float c)
{
    c = max(c, 0.0f);
    return c <= 0.0031308f ? c * 12.92f : 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

SPL_INLINE float3 linearToSrgb(float3 c)
{
    return f3(linearToSrgb(c.x), linearToSrgb(c.y), linearToSrgb(c.z));
}

SPL_INLINE float luminance(float3 c)
{
    return dot(c, f3(0.2126729f, 0.7151522f, 0.0721750f));
}

// Optical density of a transparent ink whose full-strength color on white
// is `c` (linear). Clamped so black ink is a finite, very dark density.
SPL_INLINE float3 inkDensity(float3 c)
{
    float3 cc = clamp(c, float3(0.003f), float3(1.0f));
    return -log(cc);
}

// Light inks are not only dyes: a white or pale ink carries an opaque,
// scattering pigment that covers what is under it, so it shows on dark
// paper where a dye has nothing to darken. The share of an ink's pigment
// that scatters rises with its luminance (black and dark inks: none,
// white and pale inks: all). The scattering amount ("body") is kept in stain.w where the
// brush lays the ink; its color is the dye present per unit of body.
SPL_CONSTANT float INK_BODY_COVER = 2.2f;   // cover per unit of scattering ink

SPL_INLINE float inkScatter(float3 c)
{
    return smoothstep(0.06f, 0.80f, luminance(c));
}

SPL_INLINE float inkBodyCover(float body)
{
    return 1.0f - exp(-INK_BODY_COVER * max(body, 0.0f));
}

SPL_INLINE float3 inkBodyColor(float3 dens, float body)
{
    return exp(-max(dens, float3(0.0f)) / max(body, 1e-3f));
}

// Light ink over `col` (already darkened by the dye): it only ever lifts
// what is under it, so dye washes on light paper look as before. `cover`
// is inkBodyCover(body), less whatever lies on top of the ink.
SPL_INLINE float3 inkBodyOver(float3 col, float3 dens, float body, float cover)
{
    if (cover <= 0.0f) return col;
    return max(col, lerp(col, inkBodyColor(dens, body), cover));
}

// ---------------------------------------------------------------------------
// Kubelka-Munk spectral mixing
// ---------------------------------------------------------------------------

// Reflectance spectra (380-750 nm, 10 nm steps) of the 7 basis colors and
// the CIE 1931 color matching functions weighted by D65, from spectral.js.
SPL_CONSTANT float SPECTRAL_BASE[7][38] = {
    { // W
      1.00116073f, 1.00116065f, 1.00116032f, 1.00115867f, 1.0011526f, 1.00113253f, 1.00108501f, 1.00099688f, 1.00086525f, 1.00069629f, 1.00050496f, 1.00030808f, 1.00011967f, 0.999952766f, 0.999821837f, 0.99973861f, 0.999709552f, 0.99973193f, 0.999799436f, 0.99990033f, 1.00002041f, 1.00014479f, 1.00025998f, 1.0003558f, 1.00042754f, 1.00047623f, 1.00050721f, 1.00052519f, 1.0005351f, 1.00054022f, 1.00054273f, 1.0005439f, 1.00054448f, 1.00054477f, 1.0005449f, 1.00054496f, 1.00054499f, 1.000545f },
    { // C
      0.970585001f, 0.970592498f, 0.970625349f, 0.970786806f, 0.971368673f, 0.973163231f, 0.976740223f, 0.981587605f, 0.986280266f, 0.989949148f, 0.992492702f, 0.99414568f, 0.995183975f, 0.99575675f, 0.995912818f, 0.995606158f, 0.994597601f, 0.992215715f, 0.986236453f, 0.967943337f, 0.891285004f, 0.536202478f, 0.154108119f, 0.0574575093f, 0.0315349873f, 0.022263392f, 0.0182022841f, 0.016299056f, 0.0153656239f, 0.0149111569f, 0.014695434f, 0.0145964147f, 0.0145470157f, 0.0145228772f, 0.0145120341f, 0.0145066941f, 0.0145044507f, 0.0145038009f },
    { // M
      0.990673557f, 0.990671525f, 0.990662582f, 0.990618108f, 0.990451481f, 0.989871081f, 0.988286609f, 0.984290693f, 0.973934906f, 0.941817838f, 0.817390326f, 0.432472805f, 0.138453978f, 0.0537347217f, 0.0292174997f, 0.0213136518f, 0.020134953f, 0.0241323096f, 0.0372236145f, 0.0760506553f, 0.205375472f, 0.541268903f, 0.815841685f, 0.912817704f, 0.94633983f, 0.959927696f, 0.966260595f, 0.96932597f, 0.970854537f, 0.971605067f, 0.97196277f, 0.972127272f, 0.972209418f, 0.972249578f, 0.972267622f, 0.972276509f, 0.972280243f, 0.972281325f },
    { // Y
      0.0210523372f, 0.0210564628f, 0.0210746179f, 0.0211649058f, 0.0215027957f, 0.0226738799f, 0.025823565f, 0.0334879386f, 0.0519069664f, 0.100749015f, 0.2391299f, 0.534804312f, 0.797807579f, 0.911449894f, 0.953797963f, 0.971241615f, 0.979303124f, 0.98338012f, 0.985461247f, 0.986435047f, 0.986738251f, 0.986617882f, 0.986277777f, 0.985860592f, 0.985474928f, 0.985176935f, 0.984971574f, 0.984846303f, 0.984775352f, 0.984738067f, 0.984719648f, 0.984711023f, 0.984706683f, 0.984704554f, 0.984703596f, 0.984703124f, 0.984702926f, 0.984702868f },
    { // R
      0.0315605738f, 0.0315520718f, 0.0315148216f, 0.0313318045f, 0.0306729858f, 0.0286480477f, 0.0246450407f, 0.0192960754f, 0.0142066612f, 0.0102942609f, 0.00761914605f, 0.00589804108f, 0.00482332478f, 0.00422987484f, 0.00405991713f, 0.00435336956f, 0.0053434426f, 0.0076917201f, 0.0135969796f, 0.0316975443f, 0.107861196f, 0.463812603f, 0.847055405f, 0.943185409f, 0.968862151f, 0.978030667f, 0.982043644f, 0.983923624f, 0.984845484f, 0.985294276f, 0.985507295f, 0.985605072f, 0.98565385f, 0.985677685f, 0.985688392f, 0.985693665f, 0.98569588f, 0.985696521f },
    { // G
      0.00955607476f, 0.00955815801f, 0.00956732454f, 0.00961291263f, 0.00978370904f, 0.0103786227f, 0.0120026452f, 0.0160977721f, 0.0267061902f, 0.059555544f, 0.186039827f, 0.57057982f, 0.861467768f, 0.94587909f, 0.970465486f, 0.97841363f, 0.979589031f, 0.975533537f, 0.962288755f, 0.923121575f, 0.793434019f, 0.459270136f, 0.185574104f, 0.088177496f, 0.0543630229f, 0.0406288447f, 0.0342215204f, 0.0311185791f, 0.0295708898f, 0.0288108739f, 0.0284486271f, 0.0282820302f, 0.0281988376f, 0.0281581655f, 0.028139891f, 0.0281308902f, 0.0281271087f, 0.0281260134f },
    { // B
      0.979404753f, 0.979400707f, 0.979382903f, 0.979294365f, 0.978963015f, 0.977814467f, 0.974724321f, 0.967198482f, 0.949079658f, 0.900850129f, 0.763150445f, 0.465922172f, 0.20126328f, 0.0877524413f, 0.0457176793f, 0.0284706051f, 0.0205271768f, 0.0165302792f, 0.0145135107f, 0.0136003509f, 0.0133604259f, 0.0135488943f, 0.0139594356f, 0.0144434256f, 0.0148854441f, 0.0152254297f, 0.0154592848f, 0.0156018026f, 0.0156824871f, 0.0157248764f, 0.0157458109f, 0.0157556123f, 0.0157605444f, 0.0157629638f, 0.0157640526f, 0.0157645892f, 0.0157648148f, 0.0157648801f },
};
SPL_CONSTANT float SPECTRAL_CMF[3][38] = {
    { // X
      6.4691999e-05f, 0.0002194099f, 0.00112057435f, 0.00376661341f, 0.0118805536f, 0.0232864424f, 0.0345594182f, 0.0372237901f, 0.0324183761f, 0.0212332056f, 0.0104909908f, 0.00329583758f, 0.000507035163f, 0.000948674206f, 0.0062737181f, 0.0168646242f, 0.028689649f, 0.0426748125f, 0.0562547481f, 0.0694703973f, 0.0830531517f, 0.0861260963f, 0.0904661377f, 0.0850038651f, 0.0709066691f, 0.0506288916f, 0.0354739619f, 0.0214682103f, 0.0125164568f, 0.00680458164f, 0.00346456579f, 0.00149760975f, 0.000769700481f, 0.000407368058f, 0.000169010403f, 9.5224515e-05f, 4.90309873e-05f, 1.99961492e-05f },
    { // Y
      1.84428944e-06f, 6.20532359e-06f, 3.10096047e-05f, 0.000104748385f, 0.00035364053f, 0.000951471406f, 0.00228226317f, 0.00420732904f, 0.00668879837f, 0.00988839602f, 0.0152494514f, 0.0214183109f, 0.0334229302f, 0.0513100135f, 0.0704020839f, 0.0878387073f, 0.0942490536f, 0.0979566703f, 0.0941521857f, 0.0867810237f, 0.0788565339f, 0.0635267026f, 0.0537414168f, 0.0426460644f, 0.0316173493f, 0.0208852059f, 0.0138601101f, 0.0081026402f, 0.00463010226f, 0.00249138001f, 0.00125930337f, 0.000541646522f, 0.000277952892f, 0.000147108067f, 6.10327473e-05f, 3.4387323e-05f, 1.7705986e-05f, 7.22097491e-06f },
    { // Z
      0.000305017148f, 0.00103680667f, 0.00531313633f, 0.0179543926f, 0.0570775815f, 0.113651619f, 0.173358726f, 0.196206576f, 0.186082371f, 0.139950475f, 0.0891745294f, 0.0478962114f, 0.0281456254f, 0.0161376623f, 0.00775910192f, 0.00429614837f, 0.00200550921f, 0.00086147111f, 0.000369038718f, 0.000191428729f, 0.000149555586f, 9.23109285e-05f, 6.81349182e-05f, 2.88263656e-05f, 1.57671821e-05f, 3.9406041e-06f, 1.58401259e-06f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f },
};

struct SpectralWeights {
    float w; float c; float m; float y; float r; float g; float b;
};

// Split a linear RGB color into white + secondary + primary parts, each of
// which has a measured-like reflectance spectrum (spectral.js method).
SPL_INLINE SpectralWeights spectralDecompose(float3 rgb)
{
    float3 v = clamp(rgb, float3(0.0f), float3(1.0f));
    SpectralWeights s;
    s.w = min(v.x, min(v.y, v.z));
    v = v - float3(s.w);
    s.c = min(v.y, v.z);
    s.m = min(v.x, v.z);
    s.y = min(v.x, v.y);
    s.r = max(0.0f, min(v.x - v.z, v.x - v.y));
    s.g = max(0.0f, min(v.y - v.z, v.y - v.x));
    s.b = max(0.0f, min(v.z - v.y, v.z - v.x));
    return s;
}

SPL_INLINE float spectralReflectance(SpectralWeights s, int i)
{
    float r = s.w * SPECTRAL_BASE[0][i] + s.c * SPECTRAL_BASE[1][i]
            + s.m * SPECTRAL_BASE[2][i] + s.y * SPECTRAL_BASE[3][i]
            + s.r * SPECTRAL_BASE[4][i] + s.g * SPECTRAL_BASE[5][i]
            + s.b * SPECTRAL_BASE[6][i];
    return clamp(r, 0.0001f, 1.0f);
}

SPL_INLINE float kmKS(float r) { return sq(1.0f - r) / (2.0f * r); }

// Inverse of kmKS, written in the cancellation-free form
// 1 + ks - sqrt(ks^2 + 2ks) == 1 / (1 + ks + sqrt(ks^2 + 2ks)).
SPL_INLINE float kmR(float ks) { return 1.0f / (1.0f + ks + sqrt(ks * ks + 2.0f * ks)); }

SPL_INLINE float3 xyzToLinear(float3 v)
{
    return f3( 3.2409699f * v.x - 1.5373832f * v.y - 0.4986108f * v.z,
              -0.9692436f * v.x + 1.8759675f * v.y + 0.0415551f * v.z,
               0.0556301f * v.x - 0.2039770f * v.y + 1.0569715f * v.z);
}

// Pigment concentration of `volume` of paint of color `c`. Concentration is
// linear in volume (physical), scaled by a tinting-strength term that gives
// dark pigments less weight, so black greys white instead of swallowing it
// (spectral.js uses luminance for this; sqrt keeps black stronger, closer to
// real carbon black against titanium white).
SPL_INLINE float pigmentConcentration(float3 c, float volume)
{
    return volume * (0.03f + sqrt(max(luminance(c), 0.0f)));
}

// Mix two paints given their volumes.
SPL_INLINE float3 kmMix(float3 c1, float v1, float3 c2, float v2)
{
    float a = pigmentConcentration(c1, max(v1, 0.0f));
    float b = pigmentConcentration(c2, max(v2, 0.0f));
    float sum = a + b;
    if (sum <= 1e-12f) return c1;
    float t2 = b / sum;
    if (t2 < 0.0005f) return c1;
    if (t2 > 0.9995f) return c2;
    float t1 = 1.0f - t2;
    SpectralWeights s1 = spectralDecompose(c1);
    SpectralWeights s2 = spectralDecompose(c2);
    float3 xyz = float3(0.0f);
    for (int i = 0; i < 38; ++i) {
        float ks = t1 * kmKS(spectralReflectance(s1, i)) + t2 * kmKS(spectralReflectance(s2, i));
        float r = kmR(ks);
        xyz += r * f3(SPECTRAL_CMF[0][i], SPECTRAL_CMF[1][i], SPECTRAL_CMF[2][i]);
    }
    return clamp(xyzToLinear(xyz), float3(0.0f), float3(1.0f));
}

// ---------------------------------------------------------------------------
// Paper
// ---------------------------------------------------------------------------

struct PaperSample {
    float  height;   // normalised relief 0..1, mean ~0.5
    float  absorb;   // local absorbency multiplier ~1
    float  shade;    // albedo darkening from fibres and sizing, 0..~0.05
    float  line;     // printed rule coverage 0..1
};

// A color of full saturation and value at `h` round the wheel (0..1), sRGB.
SPL_INLINE float3 hueColor(float h)
{
    float3 k = f3(abs(fract(h + 1.0f) * 6.0f - 3.0f) - 1.0f,
                  2.0f - abs(fract(h + 1.0f) * 6.0f - 2.0f),
                  2.0f - abs(fract(h + 1.0f) * 6.0f - 4.0f));
    return clamp(k, f3(0.0f, 0.0f, 0.0f), f3(1.0f, 1.0f, 1.0f));
}

// A paper set in the canvas settings: the bristol's white turning to the
// cotton sheet's with its texture, light or slate, then tinted.
SPL_INLINE float3 customPaperWhite(int kind)
{
    float t = float(CARNET_SURFACE_GRAIN(kind)) / 127.0f;
    bool dark = CARNET_SURFACE_IS_DARK(kind);
    float3 c = dark ? lerp(f3(0.145f, 0.157f, 0.173f), f3(0.157f, 0.157f, 0.165f), t)
                    : lerp(f3(0.976f, 0.976f, 0.966f), f3(0.965f, 0.950f, 0.912f), t);
    float k = float(CARNET_SURFACE_TINT(kind)) / 15.0f;
    if (k > 0.0f) {
        float3 hue = hueColor(float(CARNET_SURFACE_HUE(kind)) / 64.0f);
        // Light stock takes the hue as a wash (pastel at full strength);
        // slate takes a cast of it.
        c = dark ? lerp(c, c * 0.55f + hue * 0.20f, k)
                 : c * (1.0f - 0.42f * k * (f3(1.0f, 1.0f, 1.0f) - hue));
    }
    return srgbToLinear(c);
}

SPL_INLINE float3 paperWhite(int kind)
{
    if (CARNET_SURFACE_IS_CUSTOM(kind)) return customPaperWhite(kind);
    int t = CARNET_SURFACE_TEXTURE(kind);
    if (CARNET_SURFACE_IS_DARK(kind)) {
        // Nearly black slate grey; the cotton sheet a touch warmer.
        if (t == CARNET_SURFACE_WATERCOLOR) return srgbToLinear(f3(0.157f, 0.157f, 0.165f));
        return srgbToLinear(f3(0.145f, 0.157f, 0.173f));
    }
    if (t == CARNET_SURFACE_GRAPH || t == CARNET_SURFACE_DOT) return srgbToLinear(f3(0.984f, 0.984f, 0.976f));
    if (t == CARNET_SURFACE_WATERCOLOR) return srgbToLinear(f3(0.965f, 0.950f, 0.912f));
    return srgbToLinear(f3(0.976f, 0.976f, 0.966f));
}

// Linear reflectance of the bare paper from the stored shade and rule.
SPL_INLINE float3 paperAlbedo(int kind, float shade, float line)
{
    bool dot = CARNET_SURFACE_IS_CUSTOM(kind) ? CARNET_SURFACE_PATTERN(kind) == CARNET_PATTERN_DOT
                                             : CARNET_SURFACE_TEXTURE(kind) == CARNET_SURFACE_DOT;
    float3 rule;
    if (CARNET_SURFACE_IS_DARK(kind)) {
        // Printed lighter than the slate, and quieter than on white.
        rule = dot ? srgbToLinear(f3(0.36f, 0.38f, 0.41f))
                   : srgbToLinear(f3(0.24f, 0.33f, 0.42f));
    } else {
        rule = dot ? srgbToLinear(f3(0.62f, 0.65f, 0.70f))
                   : srgbToLinear(f3(0.56f, 0.74f, 0.88f));
    }
    return lerp(paperWhite(kind) * (1.0f - shade), rule, line);
}

// Raised paper fibres: short tapered segments scattered over a cell grid,
// biased towards the machine direction (horizontal).
SPL_INLINE float paperFibres(float2 p, float cell, uint seed)
{
    float2 c = floor(p / cell);
    float acc = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int cx = int(c.x) + dx;
            int cy = int(c.y) + dy;
            for (int k = 0; k < 3; ++k) {
                uint h = hash2i(cx, cy, seed + uint(k) * 7919U);
                float2 ctr = (f2(float(cx), float(cy)) + h2(h)) * cell;
                float ang = (h01(hashU(h + 1U)) - 0.5f) * 2.4f;
                float2 dir = f2(cos(ang), sin(ang));
                float halfLen = cell * (0.22f + 0.27f * h01(hashU(h + 2U)));
                float width = 0.35f + 0.65f * h01(hashU(h + 3U));
                float2 rel = p - ctr;
                float t = clamp(dot(rel, dir), -halfLen, halfLen);
                float d = length(rel - dir * t);
                float taper = 1.0f - 0.7f * smoothstep(halfLen * 0.5f, halfLen, abs(t));
                float v = (1.0f - smoothstep(0.0f, width + 0.7f, d)) * taper
                        * (0.45f + 0.55f * h01(hashU(h + 4U)));
                acc = max(acc, v);
            }
        }
    }
    return acc;
}

// Smooth hard-sized bristol.
SPL_INLINE PaperSample paperFlat(float2 p, float mm)
{
    float g1 = fbm(p / (0.21f * mm), 2, 11U);
    float g2 = fbm(p / (0.60f * mm), 3, 23U);
    float g3 = fbm(p / (4.0f * mm), 2, 37U);
    PaperSample s;
    s.height = saturate(0.5f + 0.80f * g1 + 0.45f * g2 + 0.12f * g3);
    s.absorb = 1.0f + 0.25f * g3;
    s.shade = 0.015f * g2;
    s.line = 0.0f;
    return s;
}

// Uncoated graph paper, quarter-inch light blue rule.
SPL_INLINE PaperSample paperGraph(float2 p, float mm)
{
    float g1 = fbm(p / (0.19f * mm), 2, 41U);
    float fib = paperFibres(p, 2.6f * mm, 53U);
    float g3 = fbm(p / (3.0f * mm), 2, 67U);
    float gl = fbm(p / (0.3f * mm), 2, 71U);
    PaperSample s;
    s.height = saturate(0.47f + 0.75f * g1 + 0.12f * fib + 0.10f * g3);
    // Uncoated fibres offer connected paths for a wet front to feather.
    s.absorb = 0.80f + 0.55f * g3 + 1.1f * fib;

    float pitch = 6.35f * mm;
    float2 gp = abs(fract(p / pitch + f2(0.37f, 0.61f)) - float2(0.5f)) * pitch;
    float halfWidth = 0.085f * mm;
    float lx = 1.0f - smoothstep(halfWidth - 0.55f, halfWidth + 0.55f, gp.x);
    float ly = 1.0f - smoothstep(halfWidth - 0.55f, halfWidth + 0.55f, gp.y);
    float line = max(lx, ly) * (0.80f + 0.25f * gl);
    s.shade = 0.02f * fib;
    s.line = saturate(line) * 0.85f;
    return s;
}

// The graph paper's stock printed with a 5 mm grid of soft grey dots.
SPL_INLINE PaperSample paperDot(float2 p, float mm)
{
    PaperSample s = paperGraph(p, mm);
    float gl = fbm(p / (0.3f * mm), 2, 71U);
    float pitch = 5.0f * mm;
    float2 gp = (fract(p / pitch + f2(0.37f, 0.61f)) - float2(0.5f)) * pitch;
    float r = 0.24f * mm;
    float spot = 1.0f - smoothstep(r - 0.6f, r + 0.6f, length(gp));
    s.line = saturate(spot * (0.85f + 0.2f * gl)) * 0.9f;
    return s;
}

// 300 gsm cold-press watercolor paper, as a photograph of the sheet
// shows it: a fine, even tooth of small rounded grains a few tenths of a
// millimetre across with narrow pits between them (where the shadows
// gather), a faint swell over several millimetres, and soft cloudy
// mottling in its tone.
SPL_INLINE PaperSample paperWatercolor(float2 p, float mm)
{
    float2 warp = f2(fbm(p / (0.9f * mm), 2, 71U), fbm(p / (0.9f * mm), 2, 79U));
    float2 q = p + warp * (0.35f * mm);
    // Fine grains, gathered into small clumps; rougher in some patches.
    float n1 = fbm(q / (0.11f * mm), 3, 97U);
    float n2 = fbm(q / (0.32f * mm), 3, 89U);
    float rough = 0.75f + 0.7f * fbm(p / (2.2f * mm), 2, 83U);
    // Narrow pits where both are low: the specks of shadow.
    float pit = smoothstep(0.05f, 0.40f, -(n1 * rough + 0.7f * n2));
    float mid = fbm(q / (1.2f * mm), 2, 109U);
    float swell = fbm(p / (3.5f * mm), 2, 101U);
    float big = fbm(p / (9.0f * mm), 2, 103U);
    PaperSample s;
    float mottle = fbm(p / (5.5f * mm), 3, 107U);
    float h = 0.5f + 0.16f * n1 * rough + 0.26f * n2 + 0.10f * mid + 0.14f * swell - 0.12f * pit;
    s.height = saturate(h);
    s.absorb = 0.88f + 0.65f * big + 0.55f * (0.5f - h) + 0.30f * n2;
    // Tone as well as relief: the pits and hollows a little grey, and a
    // faint cloudiness over the sheet.
    s.shade = 0.16f * pit - 0.26f * n1 * rough - 0.16f * n2 - 0.10f * mid + 0.05f * mottle + 0.02f * big + 0.03f;
    s.line = 0.0f;
    return s;
}

// Uneven sizing (-1..1): blotches a few millimetres across where the paper
// takes water and pigment a little differently.
SPL_INLINE float paperSizing(int kind, float2 p, float mm)
{
    float scale;
    if (CARNET_SURFACE_IS_CUSTOM(kind)) {
        scale = 2.6f + 0.6f * float(CARNET_SURFACE_GRAIN(kind)) / 127.0f;
    } else {
        kind = CARNET_SURFACE_TEXTURE(kind);
        scale = kind == CARNET_SURFACE_WATERCOLOR ? 3.2f
              : (kind == CARNET_SURFACE_GRAPH || kind == CARNET_SURFACE_DOT ? 1.8f : 2.6f);
    }
    float n = fbm(p / (scale * mm), 3, 131U) + 0.35f * fbm(p / (0.7f * mm), 2, 137U);
    return clamp(n * 2.2f, -1.0f, 1.0f);
}

// A rule `halfWidth` mm wide either side of the lines d = n * pitch (d
// in pixels across the rule), antialiased over a pixel.
SPL_INLINE float paperRule(float d, float pitch, float halfWidth)
{
    float g = abs(fract(d / pitch) - 0.5f) * pitch;
    return 1.0f - smoothstep(halfWidth - 0.55f, halfWidth + 0.55f, g);
}

// The printed pattern's coverage (0..1) for a paper set in the settings:
// the same rules as the graph and dot papers, spaced `spacing` times.
SPL_INLINE float paperPattern(int pattern, float spacing, float2 p, float mm)
{
    if (pattern == CARNET_PATTERN_NONE) return 0.0f;
    float gl = fbm(p / (0.3f * mm), 2, 71U);
    float halfWidth = 0.085f * mm;
    if (pattern == CARNET_PATTERN_DOT) {
        float pitch = 5.0f * mm * spacing;
        float2 gp = (fract(p / pitch + f2(0.37f, 0.61f)) - float2(0.5f)) * pitch;
        float r = 0.24f * mm;
        float spot = 1.0f - smoothstep(r - 0.6f, r + 0.6f, length(gp));
        return saturate(spot * (0.85f + 0.2f * gl)) * 0.9f;
    }
    float line;
    if (pattern == CARNET_PATTERN_GRID) {
        float pitch = 6.35f * mm * spacing;
        float2 q = p + f2(0.37f, 0.61f) * pitch;
        line = max(paperRule(q.x, pitch, halfWidth), paperRule(q.y, pitch, halfWidth));
    } else if (pattern == CARNET_PATTERN_LINES) {
        float pitch = 7.1f * mm * spacing;
        line = paperRule(p.y + 0.61f * pitch, pitch, halfWidth);
    } else {
        // Isometric: vertical rules `pitch` apart and rules at +-30 degrees
        // through the same crossings, so they meet in equilateral triangles.
        float pitch = 5.0f * mm * spacing;
        float2 q = p + f2(0.37f, 0.61f) * pitch;
        // (the vertical rules shifted half a pitch to pass through them)
        float a = paperRule(q.x + 0.5f * pitch, pitch, halfWidth);
        float b = paperRule(q.x * 0.5f + q.y * 0.8660254f, pitch, halfWidth);
        float c = paperRule(q.x * 0.5f - q.y * 0.8660254f, pitch, halfWidth);
        line = max(a, max(b, c));
    }
    return saturate(line * (0.80f + 0.25f * gl)) * 0.85f;
}

// Floodfill's background pattern (CarnetUniforms.background): the paper's
// grid, dots or isometric rules as a drawing aid, 0..1 at canvas pixel p.
// Clean, with no paper under it to break it up, and counted from the
// canvas's top left corner, as the rulers are.
SPL_INLINE float backgroundPattern(float4 b, float2 p)
{
    int pattern = int(b.x);
    float pitch = max(b.y, 1.0f), halfWidth = b.z;
    if (pattern == CARNET_PATTERN_NONE) return 0.0f;
    if (pattern == CARNET_PATTERN_DOT) {
        float2 d = (fract(p / pitch + f2(0.5f, 0.5f)) - float2(0.5f)) * pitch;
        // As much larger than a rule is wide as on dot paper.
        float r = 2.8f * halfWidth;
        return 0.9f * saturate(b.w) * (1.0f - smoothstep(r - 0.6f, r + 0.6f, length(d)));
    }
    float line = paperRule(p.x + 0.5f * pitch, pitch, halfWidth);
    if (pattern == CARNET_PATTERN_GRID) {
        line = max(line, paperRule(p.y + 0.5f * pitch, pitch, halfWidth));
    } else {
        // The other two at 30 degrees either way, through the same crossings.
        float across = 0.5f * (p.x + pitch), down = 0.8660254f * p.y;
        line = max(line, max(paperRule(across + down, pitch, halfWidth), paperRule(across - down, pitch, halfWidth)));
    }
    return 0.85f * saturate(b.w) * line;
}

// Its color on a canvas (or, an overlay, a mark) of color c (both sRGB):
// the paper's pale blue rules and grey dots printed on it, or on a dark
// color laid lighter.
SPL_INLINE float3 backgroundRuleColor(float4 b, float3 c)
{
    float3 rule = int(b.x) == CARNET_PATTERN_DOT ? f3(0.62f, 0.65f, 0.70f) : f3(0.56f, 0.74f, 0.88f);
    if (dot(c, f3(0.2126f, 0.7152f, 0.0722f)) > 0.35f) return c * rule;
    return lerp(c, rule, 0.5f);
}

// A paper set in the canvas settings: the bristol's grain giving way to
// the cold-press sheet's as its texture rises, with its pattern printed.
SPL_INLINE PaperSample paperCustom(int kind, float2 p, float mm)
{
    float t = float(CARNET_SURFACE_GRAIN(kind)) / 127.0f;
    PaperSample s = paperFlat(p, mm);
    if (t > 0.0f) {
        PaperSample w = paperWatercolor(p, mm);
        s.height = mix(s.height, w.height, t);
        s.absorb = mix(s.absorb, w.absorb, t);
        s.shade = mix(s.shade, w.shade, t);
    }
    float spacing = 0.5f * exp2(float(CARNET_SURFACE_SPACING(kind)) * 0.1f);
    s.line = paperPattern(CARNET_SURFACE_PATTERN(kind), spacing, p, mm);
    return s;
}

SPL_INLINE PaperSample paperSample(int kind, float2 p, float mm)
{
    if (CARNET_SURFACE_IS_CUSTOM(kind)) return paperCustom(kind, p, mm);
    kind = CARNET_SURFACE_TEXTURE(kind);
    if (kind == CARNET_SURFACE_GRAPH) return paperGraph(p, mm);
    if (kind == CARNET_SURFACE_DOT) return paperDot(p, mm);
    if (kind == CARNET_SURFACE_WATERCOLOR) return paperWatercolor(p, mm);
    return paperFlat(p, mm);
}

// ---------------------------------------------------------------------------
// Shared surface helpers
// ---------------------------------------------------------------------------

SPL_INLINE float3 graphiteColor() { return f3(0.0040f, 0.0043f, 0.0052f); }

// Pencil color is kept as optical density so overlapping colors mix
// (an amount-weighted mean of densities, i.e. a geometric mean of colors).
SPL_INLINE float3 leadDensity(float3 c)
{
    float3 cc = clamp(c, float3(0.003f), float3(1.0f));
    return -log(cc);
}

SPL_INLINE float3 leadColor(float3 density) { return exp(-max(density, float3(0.0f))); }

// Density of the pencil laid at a point after `added` more of color
// density `d` joins `before` of color density `old`.
SPL_INLINE float3 leadMix(float3 old, float before, float3 d, float added)
{
    float total = max(before, 0.0f) + max(added, 0.0f);
    if (total <= 1e-6f) return d;
    return (old * max(before, 0.0f) + d * max(added, 0.0f)) / total;
}

// Burnished sheen belongs to graphite, not to colored wax leads.
SPL_INLINE float leadSheen(float3 density)
{
    return saturate((min(density.x, min(density.y, density.z)) - 2.0f) / 2.5f);
}

SPL_INLINE float graphiteCoverage(float g)
{
    return 1.0f - exp(-4.8f * max(g, 0.0f));
}

SPL_INLINE float oilCoverage(float v)
{
    return 1.0f - exp(-OIL_HIDING * max(v, 0.0f));
}

// How much a point resists water: paint and heavy graphite seal the paper.
SPL_INLINE float surfaceSealing(float oilV, float dryH, float g)
{
    return saturate((oilV + dryH) * 5.0f + g * 0.35f);
}

// Height in pixels used for lighting.
// Paint density: how much of its brushed shape the paint keeps. Soft
// paint levels out (a smooth finish, little shadow or highlight); stiff
// paint stands up. Kept per pixel in surf.w as relief - 1, so bare or
// older paint (0) has the default relief. Density 0.5 is the default.
SPL_INLINE float oilReliefOf(float density)
{
    float d = saturate(density);
    return d < 0.5f ? 0.12f + 0.88f * (d * 2.0f) : 1.0f + 0.9f * (d * 2.0f - 1.0f);
}

// Relief of the paint here after `laid` new paint of `relief`, over
// `total` paint (old plus new): the new paint's share of the height.
SPL_INLINE float oilReliefMix(float stored, float relief, float laid, float total)
{
    if (laid <= 0.0f) return stored;
    return mix(stored, relief - 1.0f, saturate(laid / max(total, 1e-4f)));
}

SPL_INLINE float surfaceHeightPx(float paperH, float burnish, float dryH, float oilV, float relief,
                                 CarnetSurfaceParams S)
{
    float paint = dryH + oilV;
    float hide = saturate(paint * 2.5f);
    float paper = (paperH - 0.5f) * 1.6f * S.relief * (1.0f - 0.55f * burnish);
    return paper * (1.0f - hide) + paint * OIL_RELIEF * max(1.0f + relief, 0.0f);
}

// Height of the ground the ink water flows over, in ink depth units.
SPL_INLINE float inkTerrain(float paperH, float dryH, float oilV, CarnetSurfaceParams S)
{
    float paint = dryH + oilV;
    float hide = saturate(paint * 2.5f);
    return (paperH - 0.5f) * S.terrain * (1.0f - hide) + paint * 0.8f;
}

// ---------------------------------------------------------------------------
// Ink: deposit from the brush
// ---------------------------------------------------------------------------

// Straight ink already contains a small volume of vehicle. Adding water
// increases that volume while displacing stock ink from the brush belly.
SPL_INLINE float inkWaterMultiplier(float wash) { return 0.52f + 2.65f * wash; }
SPL_INLINE float inkPigmentLoad(float wash) { return 0.075f + 0.925f * sq(1.0f - wash); }
// Liquid a brush carries (0..1): stock ink or clear water, whichever the
// sliders ask for more of. Load sets how much of that liquid is ink.
SPL_INLINE float inkLiquid(CarnetToolParams T) { return max(saturate(T.load), saturate(T.water)); }
SPL_INLINE float inkStockShare(CarnetToolParams T)
{
    float l = inkLiquid(T);
    return l > 1e-4f ? saturate(T.load) / l : 0.0f;
}

// Pigment per unit of water in the brush's own mixture (density units).
SPL_INLINE float3 inkLoadConcentration(CarnetToolParams T)
{
    float wash = saturate(T.water);
    return inkDensity(T.color.xyz) * (inkPigmentLoad(wash) * inkStockShare(T) / inkWaterMultiplier(wash));
}

// Smooth random value along one dimension (0..1), for hair patterns.
SPL_INLINE float noise1(float t, uint seed)
{
    float i = floor(t);
    float f = t - i;
    float a = h01(hashU(uint(int(i) + 4096) * 747796405U + seed));
    float b = h01(hashU(uint(int(i) + 4097) * 747796405U + seed));
    return mix(a, b, f * f * (3.0f - 2.0f * f));
}

// A 1-D pattern that slowly re-forms as the brush travels: every `period`
// units it blends into a fresh arrangement, so lines run with the stroke
// but part and rejoin over its length instead of repeating exactly.
SPL_INLINE float noise1Morph(float t, uint seed, float travel)
{
    float k = floor(max(travel, 0.0f));
    float f = max(travel, 0.0f) - k;
    f = f * f * (3.0f - 2.0f * f);
    uint s0 = seed + uint(int(k)) * 2654435761U;
    return mix(noise1(t, s0), noise1(t, s0 + 2654435761U), f);
}

// Hairs across a round brush (`across` -1..1): bundles of a few hairs plus
// single hair lines. `size` is the brush radius in reference pixels;
// `travel` is in brush radii. Each stroke (seed) forms its own pattern.
SPL_INLINE float inkHairs(float across, float seed, float size, float travel)
{
    uint s = uint(seed * 65535.0f);
    float count = (5.0f + 0.28f * size) * (0.88f + 0.24f * h01(hashU(s + 7U)));
    float t = (0.5f + 0.5f * across) * count;
    float morph = travel / 8.0f;
    return 0.62f * noise1Morph(t, s, morph) + 0.38f * noise1Morph(t * 2.7f + 31.0f, s + 977U, morph * 1.3f);
}

// Where a point sits on the ink nib: (along, across) in nib radii. Each
// stroke's seed sets a slightly different width and belly offset, the way
// a real brush never forms exactly the same point twice.
SPL_INLINE float2 inkNibCoords(float2 x, CarnetDab d, CarnetToolParams T, float resScale, float r)
{
    uint s = uint(d.seed * 65535.0f);
    float width = 0.93f + 0.14f * h01(hashU(s + 41U));
    float offset = 0.10f * (h01(hashU(s + 43U)) - 0.5f);
    float2 rel = x - d.pos;
    float drag = saturate(d.speed / (900.0f * max(resScale, 0.05f)));
    float along = (dot(rel, d.dir) / r + 0.20f * drag) / (1.0f + 0.30f * drag);
    float across = (rel.y * d.dir.x - rel.x * d.dir.y) / (r * width) - offset;
    return f2(along, across);
}

struct InkDeposit {
    float water;
    float pigment;  // stock ink transferred into the water, at this brush color
    float stain;    // stock ink pressed straight into the paper by the hairs
};

// Sponge: pressed into wet ink it drinks the water under it within a
// fraction of a second, with the pigment still suspended in it; what has
// settled or been pressed into the paper stays. It leaves a thin standing
// film rather than dry paper, so while it is held there the wash around it
// keeps running in toward it and drags its ink along. Absorb (the load
// slider) sets how fast it drinks.
SPL_CONSTANT float INK_SPONGE_RATE  = 45.0f;   // per second at the centre, full absorb
SPL_CONSTANT float INK_SPONGE_FLOOR = 0.04f;   // film it leaves under its holes (water depth)
SPL_CONSTANT float INK_SPONGE_WALL  = 0.006f;  // damp paper it leaves under its walls

// Radius of the sponge's contact at pressure p (pixels on the canvas).
SPL_INLINE float inkSpongeRadius(float p, CarnetToolParams T)
{
    // A sponge is as wide at a light touch as at a hard one; pressure sets
    // how much it moves (spongePress), not its size.
    (void)p;
    return max(T.radius, 1.0f);
}

// How hard the sponge bears, 0..1: a light touch takes little, pressing
// down takes much more.
SPL_INLINE float spongePress(float p)
{
    p = saturate(p);
    return 0.08f + 0.92f * p * (0.55f + 0.45f * p);
}

// The sponge's outline: canvas point x's distance from the centre of a
// sponge pressed at d, as a share of the way to its edge in that direction
// (1 = on the edge). The outline is turned by the stroke's seed, so it
// lies differently each time the sponge is pressed (or the same way when
// the pattern is kept); T.shape picks a roughly round sponge (0), a
// roughly square one (1) or a torn piece (2). It stays inside the radius.
SPL_INLINE float spongeQ(float2 x, CarnetDab d, CarnetToolParams T)
{
    float2 rel = (x - d.pos) / inkSpongeRadius(d.pressure, T);
    float r = length(rel);
    if (r >= 1.0f) return r;
    float a = d.seed * 6.2831853f;
    float2 u = r > 1e-5f ? rel / r : f2(1.0f, 0.0f);
    u = f2(u.x * cos(a) - u.y * sin(a), u.x * sin(a) + u.y * cos(a));
    uint seed = uint(saturate(d.seed) * 16777215.0f) * 2654435761U + 0x3c6ef372U;
    int shape = int(clamp(T.shape + 0.5f, 0.0f, 2.0f));
    float rim;
    if (shape == 1) {
        // Rounded square, its sides a little bowed and uneven.
        float n = 5.0f;
        float sq5 = pow(pow(abs(u.x), n) + pow(abs(u.y), n), -1.0f / n);
        rim = 0.77f * sq5 * (1.0f + 0.09f * gnoise(u * 2.2f, seed));
    } else if (shape == 2) {
        // Torn: big bites and tongues, with a ragged fringe along them.
        rim = 0.82f + 0.40f * gnoise(u * 1.25f, seed) + 0.20f * gnoise(u * 3.6f, seed ^ 0x9e3779b9U)
            + 0.09f * gnoise(u * 11.0f, seed ^ 0x7f4a7c15U);
    } else {
        rim = 0.93f + 0.13f * gnoise(u * 1.6f, seed);
    }
    return r / clamp(rim, 0.4f, 1.0f);
}

// The sponge's face: which points of it touch the paper (0..1) at canvas
// point x. Its walls touch, its holes do not. Softness (T.paintDensity)
// runs from a hard sea sponge (0: big, irregular holes in a lumpy face,
// with fine pores in its walls) to a soft kitchen sponge (1: an even, fine
// open-cell foam). Pressing harder squashes the walls wider. Pressed, it
// prints its face, turned by the stroke's seed. Dragged, each wall that
// touches draws a streak along the path: the face is then read in the
// paper's frame along the path (across it the sponge's, along it stretched
// out), so the dabs of a stroke agree point for point and the smear is
// continuous rather than a row of stamps.
SPL_CONSTANT float SPONGE_FOAM_CELL = 3.2f;   // kitchen sponge cell, reference px
SPL_CONSTANT float SPONGE_SEA_CELL  = 9.0f;   // sea sponge hole, reference px
SPL_CONSTANT float SPONGE_SEA_LUMP  = 34.0f;  // sea sponge lumps, reference px
SPL_CONSTANT float SPONGE_STREAK    = 10.0f;   // how far a dragged wall's streak is drawn out
SPL_CONSTANT float SPONGE_INK_BLOT  = 2.0f;   // extra pigment the walls take with the water
SPL_CONSTANT float SPONGE_OIL_WORK  = 2.0f;   // wet paint: the sponge works it as an empty oil brush, this hard
SPL_CONSTANT float SPONGE_SQUEEZE   = 0.2f;   // contact of a dragged sponge between its walls (paint squeezed out)

// The face pattern at p (reference px, in the sponge's frame).
SPL_INLINE float spongePattern(float2 p, float soft, float pr, uint seed)
{
    // Kitchen sponge: fine foam; walls about half its area, more when pressed.
    float2 wf = worley(p / SPONGE_FOAM_CELL, seed);
    float tf = 0.16f + 0.22f * pr;
    float foam = 1.0f - smoothstep(tf, tf + 0.14f, wf.y - wf.x);
    // Patches where the foam bears harder or lighter.
    foam *= 0.45f + 0.55f * smoothstep(-0.30f, 0.30f, fbm(p / 12.0f, 3, seed ^ 0x2c1b3c6dU));

    // Sea sponge: holes of very different sizes in a warped cell pattern,
    // the walls themselves pitted, and the whole face lumpy.
    float2 warp = f2(fbm(p / 16.0f, 3, seed ^ 0x297a2d39U), fbm(p / 16.0f + 7.3f, 3, seed ^ 0x6c8e9cf5U));
    float2 ws = worley(p / SPONGE_SEA_CELL + 1.6f * warp, seed ^ 0x165667b1U);
    float wall = 0.12f + 0.20f * pr + 0.14f * fbm(p / 6.0f, 2, seed ^ 0x27d4eb2fU);
    float sea = 1.0f - smoothstep(wall, wall + 0.10f, ws.y - ws.x);
    float2 wp = worley(p / 2.2f, seed ^ 0x85ebca6bU);
    sea *= 0.35f + 0.65f * smoothstep(0.08f, 0.30f, wp.x);          // pits in the walls
    float lump = fbm(p / SPONGE_SEA_LUMP, 3, seed ^ 0xc2b2ae35U);
    sea *= smoothstep(-0.30f + 0.25f * (1.0f - pr), 0.05f + 0.25f * (1.0f - pr), lump + 0.15f);
    return saturate(mix(sea, foam, soft));
}

SPL_INLINE float spongeFace(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S)
{
    float soft = saturate(T.paintDensity);
    float pr = saturate(d.pressure);
    uint seed = uint(saturate(d.seed) * 16777215.0f) * 747796405U + 0x51ed27U;
    float rs = max(S.resScale, 0.25f);
    float2 rel = (x - d.pos) / rs;
    float a = d.seed * 6.2831853f;
    float2 pressed = f2(rel.x * cos(a) - rel.y * sin(a), rel.x * sin(a) + rel.y * cos(a));
    float printFace = spongePattern(pressed, soft, pr, seed);
    // Once it has moved more than a little, the walls drag streaks.
    float drag = smoothstep(0.08f, 0.45f, d.travel / inkSpongeRadius(d.pressure, T));
    if (drag <= 0.0f) return printFace;
    float2 dir = d.dir;
    float across = rel.y * dir.x - rel.x * dir.y;
    float along = dot(rel, dir) + d.travel / rs;
    float streak = spongePattern(f2(across, along / SPONGE_STREAK), soft, pr, seed);
    // A dragged sponge's grip comes and goes along the way.
    float grip = 0.6f + 0.4f * smoothstep(-0.25f, 0.25f, gnoise(f2(along / 26.0f, d.seed * 31.0f), seed ^ 0x9e3779b9U));
    return mix(printFace, (SPONGE_SQUEEZE + (1.0f - SPONGE_SQUEEZE) * streak) * grip, drag);
}

// Ink texel (pigment rgb, water) after a sponge dab at canvas point x.
SPL_INLINE float4 inkSponge(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S, float4 ink)
{
    float h = ink.w;
    float q = spongeQ(x, d, T);
    if (q >= 1.0f) return ink;
    // The walls drink the paper nearly dry, so the wash cannot run back over
    // them; the holes only wick a little and keep a thin film.
    float face = spongeFace(x, d, T, S);
    float floorH = mix(INK_SPONGE_FLOOR, INK_SPONGE_WALL, face);
    if (h <= floorH) return ink;
    float f = (1.0f - smoothstep(0.55f, 1.0f, q)) * (0.05f + 0.95f * face);
    float rate = INK_SPONGE_RATE * (0.2f + 0.8f * saturate(T.load)) * spongePress(d.pressure);
    float h2 = floorH + (h - floorH) * exp(-rate * f * max(d.dt, 0.0f));
    // Where its walls press, the foam takes the pigment-laden layer at the
    // paper more readily than the water above it, so the wash there pales;
    // the holes keep their ink and print the sponge's face.
    float keep = h2 / h;
    return f4(max(ink.xyz, float3(0.0f)) * pow(keep, 1.0f + SPONGE_INK_BLOT * f), h2);
}

// An ink brush with neither ink nor water is thirsty: under its nib it
// blots up wet ink, water and suspended pigment together, and keeps it.
SPL_CONSTANT float INK_BLOT_RATE  = 14.0f;   // per second at full contact
SPL_CONSTANT float INK_BLOT_FLOOR = 0.03f;   // damp film it leaves

SPL_INLINE float4 inkBlot(float k, float dt, float4 ink)
{
    float h = ink.w;
    if (h <= INK_BLOT_FLOOR || k <= 0.0f) return ink;
    float h2 = INK_BLOT_FLOOR + (h - INK_BLOT_FLOOR) * exp(-INK_BLOT_RATE * k * max(dt, 0.0f));
    return f4(max(ink.xyz, float3(0.0f)) * (h2 / h), h2);
}

// How firmly the sponge touches canvas point x (0..1).
SPL_INLINE float spongeBear(float2 x, CarnetDab d, CarnetToolParams T)
{
    float q = spongeQ(x, d, T);
    if (q >= 1.0f) return 0.0f;
    // Pressed, the outline prints crisp; dragged, the sponge bears less
    // towards its edges (it is rounded there), so each point of the paper
    // is worked over several dabs and the smear has no dab marks.
    float drag = smoothstep(0.08f, 0.45f, d.travel / inkSpongeRadius(d.pressure, T));
    return (1.0f - smoothstep(mix(0.80f, 0.35f, drag), 1.0f, q)) * spongePress(d.pressure);
}

SPL_INLINE float spongeContact(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S)
{
    float bear = spongeBear(x, d, T);
    return bear > 0.0f ? bear * spongeFace(x, d, T, S) : 0.0f;
}

// Graphite: dry powder on the paper's tooth, wiped by the whole face that
// bears on it (the holes' rims too), so the smudge is a soft smear with
// only a hint of the sponge's streaks.
SPL_INLINE float spongeLeadContact(float bear, float k)
{
    return 0.5f * bear + 0.5f * k;
}

// Wet ink: ink that has already gone into the paper but is still wet can
// be lifted. Where its walls scrub, the sponge takes that ink back into the
// wet film (inkSponge then drinks it with the water), so the walls pull
// color out in streaks along the stroke and the holes leave ink behind to
// dry in new shapes. A slow pass or a firm one lifts more.
SPL_CONSTANT float SPONGE_INK_SCRUB = 40.0f;   // per second at full contact

// Share of the stain at x that a sponge dab takes back into a film of depth h.
SPL_INLINE float spongeScrub(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S, float h)
{
    float wet = smoothstep(INK_HWET, 0.06f, h);   // up to standing water (INK_STAND_LO)
    if (wet <= 0.0f) return 0.0f;
    float k = spongeContact(x, d, T, S);
    return k > 0.0f ? 1.0f - exp(-SPONGE_INK_SCRUB * k * wet * max(d.dt, 0.0f)) : 0.0f;
}

// Floodfill's Ink past about 85% (stock ink load over INK_FLOOD_FROM): the
// brush carries more than the paper takes in, and floods it. It lays more
// water, lets it stand deeper and beads more where it rests, so the
// stroke pools: puddles spread past the hairs' track and stand in blobs
// where the hand slows, rests or turns, wet long enough to be pulled out
// (inkBrushWork).
SPL_CONSTANT float INK_FLOOD_FROM  = 0.86f;
SPL_CONSTANT float INK_FLOOD_WATER = 1.6f;   // extra water at full flood, share of the usual
SPL_CONSTANT float INK_FLOOD_DEPTH = 1.2f;   // extra depth a flooded spot holds, share of the usual
SPL_CONSTANT float INK_FLOOD_BEAD  = 1.2f;   // extra dwell bead, share of the usual

SPL_INLINE float inkFlood(CarnetToolParams T)
{
    return T.kind == CARNET_TOOL_INK ? smoothstep(INK_FLOOD_FROM, 1.0f, saturate(T.load)) : 0.0f;
}

// About how deep the film an ink brush lays itself stands while fresh
// (water depth; measured: a full flooding brush about 3.5, Floodfill's
// Ink 50% about 0.6, a nearly dry brush under 0.1).
SPL_INLINE float inkOwnFilm(CarnetToolParams T)
{
    return 1.2f * inkWaterMultiplier(saturate(T.water)) * (1.0f + INK_FLOOD_WATER * inkFlood(T)) * inkLiquid(T);
}

// Water and pigment a single ink-brush dab adds at canvas point x.
// `existing` is the water already there; a soaked spot takes less.
SPL_INLINE InkDeposit inkBrushDeposit(float2 x, CarnetDab d, CarnetToolParams T,
                                      float paperH, float existing, CarnetSurfaceParams S)
{
    InkDeposit out;
    out.water = 0.0f;
    out.pigment = 0.0f;
    out.stain = 0.0f;

    float p = saturate(d.pressure);
    float wash = saturate(T.water);
    float charge = sqrt(saturate(d.reservoir)) * inkLiquid(T);
    if (charge <= 0.0f) return out;

    // A pointed nib flexes under pressure, with the belly trailing the tip.
    // At its margin the hairs reach a little further onto the paper's high
    // points, so the edge follows the grain instead of a perfect curve.
    float r = max(T.radius * (0.07f + 0.93f * p * (0.75f + 0.25f * p)), 0.8f);
    float drag = saturate(d.speed / (900.0f * max(S.resScale, 0.05f)));
    float2 nib = inkNibCoords(x, d, T, S.resScale, r);
    float along = nib.x;
    float across = nib.y;
    float size = T.radius / max(S.resScale, 0.05f);
    float reach = 1.0f + S.edgeTexture * 0.6f * (paperH - 0.5f);
    float q = (along * along + across * across) / (reach * reach);
    if (q >= 1.0f) return out;
    float prof = sqrt(1.0f - q);

    // Persistent bristle bundles stripe a fast or depleted stroke. The
    // variation also seeds concentration gradients inside a fresh wash.
    float t = (0.5f + 0.5f * across) * (5.0f + 0.28f * size);
    uint seed = uint(d.seed * 65535.0f) + uint(floor(t)) * 747796405U;
    float groove = smoothstep(0.04f, 0.34f, min(fract(t), 1.0f - fract(t)));
    float bundle = mix(0.18f, 0.45f + 0.55f * h01(hashU(seed)), groove);
    float dryness = (1.0f - 0.9f * wash) * saturate(1.06f - charge + 0.22f * drag);
    float tooth = 0.5f + (paperH - 0.5f) * S.tooth;
    float contact = smoothstep(dryness - 0.26f, dryness + 0.12f, 0.6f * bundle + 0.58f * tooth);
    float mask = mix(1.0f, contact, dryness);

    // A moving brush transfers a film per unit distance. Dwell adds a
    // pressure-dependent bead. Both use the remaining charge, so an empty
    // brush cannot keep laying down pigment indefinitely. Floodfill: only
    // a wet brush beads where it rests; a dry one held still (moving less
    // than a dab's spacing) leaves no more than its hairs already printed,
    // so there is no blot where it lifts.
    float flood = inkFlood(T);
    float travel = 0.62f * min(d.ds / r, 1.0f);
    float wetHold = mix((1.0f - dryness) * (1.0f - dryness), 1.0f, saturate(d.ds / (0.34f * r)));
    float dwell = (7.0f + 23.0f * p) * d.dt * (1.0f + INK_FLOOD_BEAD * flood) * wetHold;
    float room = saturate(1.0f - existing / (INK_HCAP * (0.48f + wash) * (1.0f + INK_FLOOD_DEPTH * flood)));
    float transfer = (travel + dwell) * charge * prof * mask;

    // Brush presence: hairs carry unequal amounts of ink and press some of
    // it straight into the paper, so the stroke keeps lines running along
    // it after the water levels out. Less water, stronger lines.
    float presence = saturate(T.presence);
    float hair = inkHairs(across, d.seed, size, d.travel / max(T.radius, 1.0f)) - 0.5f;
    float lines = presence * (1.0f - 0.65f * wash);

    // Water comes from the belly and fills hollows. Some stock ink stays
    // concentrated along the bristle bundles as fresh water runs past it.
    float hollow = S.tooth * (0.5f - paperH);
    float belly = 1.0f + wash * (0.25f * hollow - 0.28f * along) + 0.35f * lines * hair;
    float pigment = inkPigmentLoad(wash) * inkStockShare(T)
                  * (1.0f + wash * (0.64f * (bundle - 0.5f) + 0.24f * along))
                  * max(1.0f + 1.9f * lines * hair, 0.0f);
    out.water = transfer * inkWaterMultiplier(wash) * belly * room * (1.0f + INK_FLOOD_WATER * flood);
    // A full pool resists additional volume. Loaded hairs can still release
    // concentrated pigment directly into that water without raising the bead.
    float laid = transfer * pigment * mix(0.65f, 1.0f, room);
    // Hairs touching the paper (not riding on a deep pool) stain it directly.
    float pressed = lines * (0.30f + 0.25f * p) * smoothstep(-0.15f, 0.25f, hair) * room;
    out.stain = laid * pressed;
    out.pigment = laid - out.stain;
    return out;
}

// Where an ink brush touches at canvas point x: the nib profile of
// inkBrushDeposit (0..1), used for mixing with wet ink and dragging paint.
SPL_INLINE float inkBrushContact(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S)
{
    float p = saturate(d.pressure);
    float r = max(T.radius * (0.07f + 0.93f * p * (0.75f + 0.25f * p)), 0.8f);
    float2 nib = inkNibCoords(x, d, T, S.resScale, r);
    float q = nib.x * nib.x + nib.y * nib.y;
    return q >= 1.0f ? 0.0f : sqrt(1.0f - q);
}

// The ink brush turned into an eraser (a double tap on the barrel): a
// brush of the same size and the same pressure law (a fine point at a
// light touch, its full belly pressed down) that takes ink away, dried
// and wet. Its hairs mark what it leaves as the brush marks what it lays.
// Returns the share of ink left at x after this dab.
SPL_CONSTANT float INK_ERASE = 3.0f;      // ink taken per unit of contact and travel

SPL_INLINE float inkEraseKeep(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S)
{
    float p = saturate(d.pressure);
    float r = max(T.radius * (0.07f + 0.93f * p * (0.75f + 0.25f * p)), 0.8f);
    float2 nib = inkNibCoords(x, d, T, S.resScale, r);
    float q = nib.x * nib.x + nib.y * nib.y;
    if (q >= 1.0f) return 1.0f;
    float prof = sqrt(1.0f - q);
    float size = r / max(S.resScale, 0.05f);
    float hairs = inkHairs(clamp(nib.y, -1.0f, 1.0f), d.seed, size, d.travel / max(r, 1.0f));
    float lines = mix(1.0f, saturate(0.35f + 1.3f * hairs), 0.75f * saturate(T.presence));
    float travel = 0.62f * min(d.ds / r, 1.0f);
    float dwell = (2.0f + 6.0f * p) * max(d.dt, 0.0f);
    return exp(-INK_ERASE * prof * lines * (0.4f + 0.6f * p) * (travel + dwell));
}

// ---------------------------------------------------------------------------
// Ink transport on two grids
// ---------------------------------------------------------------------------
//
// Fine grid (canvas pixels, RGBA16F): water depth h and suspended pigment p.
// Coarse grid (CARNET_INK_COARSE px cells): mean water, wet fraction, water
// absorbed and paint height per cell, from which the coarse pass derives a
// smooth velocity field and fibre moisture. Per fine step:
//   * water and pigment ride the coarse velocity (upwind, conservative);
//   * the wet front only advances where the fine head beats surface
//     tension, so edges stay crisp at pixel scale;
//   * a short-range leveling flux flattens the film and carries pigment
//     towards evaporating rims (coffee ring) and paper valleys;
//   * absorption, evaporation, granulation and dry-out are local.
// Cells whose tile is not simulated in this pass are walls (dt = 0).
//
// Resolution: rates are tuned at the reference density (264 ppi). On a
// canvas S.resScale times denser, flow speeds (px / s) scale by s and the
// diffusive exchanges (leveling, spill, wicking, dispersion, fibre
// moisture) by s^2, so the same physical stroke spreads the same physical
// distance. The per-step caps that keep the explicit scheme stable stay;
// where they bind (deep pools), a denser canvas levels more slowly.

SPL_CONSTANT float INK_COURANT  = 0.45f;   // max fine pixels moved per step
SPL_CONSTANT float INK_LEVEL    = 12.0f;   // free-surface leveling, 1 / s
SPL_CONSTANT float INK_SPILL    = 12.0f;   // front advance beyond the pin, 1 / s
// The wet front's spill and wick (inkFaceFlux step 3) cross the four
// faces at INK_FACE_FRONT and the four diagonals at INK_DIAGONAL of the
// rate one face had before diagonals took part (see inkDiagonalFlux).
SPL_CONSTANT float INK_FACE_FRONT = 0.25f;
SPL_CONSTANT float INK_DIAGONAL   = 0.5f;
SPL_CONSTANT float INK_KCOARSE  = 20.0f;   // coarse velocity per head unit, px / s
SPL_CONSTANT float INK_UMAX     = 40.0f;   // fastest coarse flow, px / s
SPL_CONSTANT float INK_INTO_PAINT = 1.6f;  // ink dissolving into wet acrylic, 1 / s
SPL_CONSTANT float INK_FLOWING  = 2.0f;    // coarse speed (px / s) that needs full-rate steps

// Standing water: a film deep enough that it still lies on the surface as
// a glossy layer rather than in the fibres (between these depths it goes
// from damp to standing). Ink meeting standing water merges with it: no
// contact line forms there, pigment disperses freely and eddies stir it.
// Edges and tide marks form only where the water has thinned toward dry.
SPL_CONSTANT float INK_STAND_LO = 0.06f;
SPL_CONSTANT float INK_STAND_HI = 0.30f;
SPL_CONSTANT float INK_SWIRL_SIZE = 120.0f;  // eddy size, reference px
SPL_CONSTANT float INK_SWIRL_TURN = 0.3f;   // how fast the eddy pattern changes, rad / s
SPL_CONSTANT float INK_STAND_MIX = 0.06f;    // pigment dispersion cap per face per step in standing water
// Ink spreading into water it has not colored yet (see inkFaceFlux):
// water counts as reached once it holds this share of the ink's strength;
// below that, ink of strength c gets into paper whose fibre openness
// (inkFibre) is above c / (c + INK_INVADE_C) short of full, so strong ink
// goes almost anywhere and dilute ink only along the most open paths;
// ink carried by the water's own flow is only slowed there.
SPL_CONSTANT float INK_INVADE_REACHED = 0.3f;
SPL_CONSTANT float INK_INVADE_C       = 8.0f;
SPL_CONSTANT float INK_INVADE_FLOW    = 0.35f;   // share of flow-carried ink closed paper still lets by
// Eddies stir ink that lands in a puddle (a pre-wetted patch, a pooled
// stroke): water at least this deep on average over a coarse cell, not
// the film under an ordinary stroke, which would be churned into
// blotches. Between these depths they go from still to full.
SPL_CONSTANT float INK_SWIRL_H0 = 1.2f;
SPL_CONSTANT float INK_SWIRL_H1 = 2.4f;
// Ink at least this strong (suspended pigment per unit depth) keeps a
// stirred tile stepping at the full rate; clear stirred water may slow.
SPL_CONSTANT float INK_SWIRL_K0 = 0.3f;
// Only where two liquids met: ink laid into standing water (or water into
// standing ink) stirs the puddle there (TEX_CFIELD.a, 0..1). The stir
// runs quickly through the whole connected puddle (INK_STIR_SPREAD, per
// second), so the eddies have the puddle's shape, not the dab's,
// and dies away over INK_STIR_LIFE seconds; a stroke laid on dry paper
// never stirs, so its film is not churned into blotches.
SPL_CONSTANT float INK_STIR_LIFE = 6.0f;
SPL_CONSTANT float INK_STIR_SPREAD = 30.0f;

// Does this deposit pour one liquid into another? `before` is what stood
// here before the dabs (pigment rgb, water).
SPL_INLINE bool inkStirs(float4 before, float addedWater, float addedPigment)
{
    if (before.w < INK_STAND_LO) return false;
    bool inkIn = addedPigment > 1e-3f;
    bool waterIntoInk = addedWater > 1e-3f && (before.x + before.y + before.z) > 0.05f * before.w;
    return inkIn || waterIntoInk;
}

// Coarse pass: the stir spreads to wet neighbours and dies away; it is
// held down where the puddle (mean depth h over the cell's wet part) is
// too shallow to stir.
SPL_INLINE float inkStirNext(float s, float sl, float sr, float su, float sd, bool wet, float h, float dt)
{
    if (!wet) return 0.0f;
    float n = max(max(sl, sr), max(su, sd));
    s = max(s, s + saturate(dt * INK_STIR_SPREAD) * (n - s));
    return min(saturate(s * exp(-dt / INK_STIR_LIFE)), smoothstep(INK_SWIRL_H0, INK_SWIRL_H1, h));
}
// A drying edge leaves pigment at its contact line (the tide line). Until
// the fibres under it have dried (moisture below INK_FIX_M) that pigment
// is not fixed: water standing over it again takes it back into
// suspension at INK_REWET per second, so a stroke laid into one that is
// still wet merges with it instead of showing the earlier edge. Pressed
// bristle marks and pigment that settled under the water stay put.
SPL_CONSTANT float INK_REWET = 8.0f;
SPL_CONSTANT float INK_FIX_M = 0.03f;

SPL_INLINE float inkMobility(float h) { return min(h * h / (h + 0.20f), 1.15f); }

SPL_INLINE float inkStanding(float h) { return smoothstep(INK_STAND_LO, INK_STAND_HI, h); }

struct InkFine {
    float3 p;      // suspended pigment
    float  h;      // water depth
    float  z;      // terrain under the water (paper relief + paint)
    float  dt;     // seconds this cell advances in this pass, 0 = wall
    float  m;      // fibre moisture (coarse field, bilinear)
    float  pore;   // absorbency after sealing by paint and graphite
    float  grain;  // paper relief 0..1 (fibres and tooth)
    float2 u;      // coarse velocity at this pixel, px / s
    float  stir;   // how stirred the puddle here is (coarse field), 0..1
    float2 sw;     // eddy flow out through the right and bottom faces, px / s
    float  fib;    // fibre under this cell (inkFibre), 0..1
};

// The sheet's fibres (0..1): thin threads about a millimetre and a half
// long, in three loose families of directions, laid over each other. A
// wet front runs along them before it crosses the gaps between them, and
// ink spreading into water follows them, so edges branch and feather
// instead of blurring. x is in canvas pixels on the sheet.
SPL_INLINE float inkFibre(float2 x, float resScale)
{
    float2 p = x / max(resScale, 0.05f);
    // Directions 0.35, 2.44 and 4.54 rad; fibres about 22 px long and 1 px
    // wide, some 6 px apart in each family, over fine pulp between them.
    const float2 d0 = f2(0.9394f, 0.3429f), d1 = f2(-0.7643f, 0.6448f), d2 = f2(-0.1745f, -0.9847f);
    float r0 = 1.0f - min(abs(gnoise(f2(dot(p, d0) / 22.0f, (p.y * d0.x - p.x * d0.y) / 6.0f), 0x3F11u)) * 7.0f, 1.0f);
    float r1 = 1.0f - min(abs(gnoise(f2(dot(p, d1) / 22.0f, (p.y * d1.x - p.x * d1.y) / 6.0f), 0x3F23u)) * 7.0f, 1.0f);
    float r2 = 1.0f - min(abs(gnoise(f2(dot(p, d2) / 22.0f, (p.y * d2.x - p.x * d2.y) / 6.0f), 0x3F37u)) * 7.0f, 1.0f);
    float r = max(r0, max(r1, r2));
    // How open the sheet is between them: clumps of pulp at several sizes,
    // so a front held back by the closed parts advances in lobes that
    // branch into smaller lobes (and closes round a few dry flecks).
    float pulp = 0.5f + 1.0f * (0.5f * gnoise(p / 26.0f, 0x3F41u) + 0.3f * gnoise(p / 11.0f, 0x3F53u)
                               + 0.2f * gnoise(p / 4.5f, 0x3F67u));
    return saturate(max(pulp, mix(pulp, 1.0f, 0.35f * r * r)));
}

SPL_INLINE InkFine inkFineMake(float4 ink, float4 paper, float4 surf, float4 oil, float4 field,
                               float dt, float fib, CarnetSurfaceParams S)
{
    InkFine c;
    c.fib = fib;
    c.p = max(ink.xyz, float3(0.0f));
    c.h = max(ink.w, 0.0f);
    c.z = inkTerrain(paper.x, surf.z, oil.w, S);
    c.dt = dt;
    c.m = saturate(field.z);
    c.pore = paper.y * (1.0f - surfaceSealing(oil.w, surf.z, surf.x));
    c.grain = paper.x;
    c.u = field.xy;
    c.stir = saturate(field.w);
    c.sw = f2(0.0f, 0.0f);   // filled in from inkSwirlCorner by the caller
    return c;
}

// Stream function of the eddies at the pixel corner x (canvas px on the
// sheet) shared by four cells, at time t (document seconds). It fades to
// zero wherever any of the four is not a puddle or the ink in them is
// weak, so the flow (the difference of the function across each face)
// has no divergence and runs along the edge of the stirred water rather
// than into it: stirring never piles pigment up. The pattern turns over slowly, so ink wanders through
// the puddle instead of circling one fixed eddy.
SPL_INLINE float inkSwirlCorner(float2 x, InkFine a, InkFine b, InkFine c, InkFine d, float t,
                                CarnetSurfaceParams S)
{
    float ha = a.dt > 0.0f ? a.h : 0.0f, hb = b.dt > 0.0f ? b.h : 0.0f;
    float hc = c.dt > 0.0f ? c.h : 0.0f, hd = d.dt > 0.0f ? d.h : 0.0f;
    // The gain comes only from fields that are smooth at the pixel scale
    // (the stir, a coarse field that already fades out where the puddle
    // is shallow), apart from a hard edge where the water ends. The flow is
    // the difference of the function across a face, and the function's
    // size is the eddy's size: anything that varies from pixel to pixel in
    // the gain (paper grain in the depth, ink strength) would turn into
    // fast pixel-scale flow and churn the ink into grain.
    float hmin = min(min(ha, hb), min(hc, hd));
    float g = hmin > INK_STAND_LO ? min(min(a.stir, b.stir), min(c.stir, d.stir)) : 0.0f;
    if (S.swirl <= 0.0f || g <= 0.0f) return 0.0f;
    float L = INK_SWIRL_SIZE * max(S.resScale, 0.05f);
    float phase = INK_SWIRL_TURN * t;
    float2 q = x / L;
    return g * S.swirl * L * (cos(phase) * gnoise(q, 0x5157u) + sin(phase) * gnoise(q, 0x5158u));
}

// Head a dry receiver needs before the meniscus advances onto it. Damp,
// absorbent fibres lower it; fibres and grain catch the meniscus unevenly,
// which gives the wet edge a fine, irregular texture.
SPL_INLINE float inkPin(InkFine r, CarnetSurfaceParams S)
{
    float fibre = max(1.0f + S.edgeTexture * 1.6f * (r.grain - 0.5f), 0.3f)
                * exp(S.feather * (1.07f - 2.2f * r.fib));
    return S.tauDry * (1.0f - 0.90f * r.m) / (0.25f + r.pore) * fibre;
}

// Flow into a dry or barely wet cell advances the wet front; it runs at
// S.frontRate (the dry time's multiplier, 1 = natural), so a wash kept wet
// longer stays workable without creeping further across the paper.
SPL_INLINE float inkFrontRate(float hReceiver, CarnetSurfaceParams S)
{
    float front = smoothstep(INK_HWET, 4.0f * INK_HWET, hReceiver);
    return S.frontRate + (1.0f - S.frontRate) * front;
}

struct InkFlux {
    float  w;       // water a -> b
    float3 p;       // pigment a -> b
};

// Exchange across the face from a to b along unit axis n (computed with the
// same result, opposite sign, from b's side).
SPL_INLINE InkFlux inkFaceFlux(InkFine a, InkFine b, float2 n, CarnetSurfaceParams S)
{
    InkFlux f;
    f.w = 0.0f;
    f.p = float3(0.0f);
    float dt = min(a.dt, b.dt);
    if (dt <= 0.0f || a.h + b.h <= 0.0f) return f;
    float s2 = sq(S.resScale);
    bool aWet = a.h > INK_HWET;
    bool bWet = b.h > INK_HWET;
    float headA = a.z + a.h;
    float headB = b.z + b.h;

    // 1. Carried by the coarse flow (Courant number c, upwind donor).
    float c = clamp(dot(a.u + b.u, n) * 0.5f * dt, -INK_COURANT, INK_COURANT);
    float w = 0.0f;
    if (c > 0.0f && a.h > 0.0f && (bWet || headA - b.z > inkPin(b, S))) w += c * a.h * inkFrontRate(b.h, S);
    if (c < 0.0f && b.h > 0.0f && (aWet || headB - a.z > inkPin(a, S))) w += c * b.h * inkFrontRate(a.h, S);

    if (aWet && bWet) {
        // 2. Surface tension levels the film and feeds evaporating rims.
        float k = min(INK_LEVEL * s2 * dt * inkMobility(min(a.h, b.h)), 0.2f);
        k *= inkFrontRate(headA > headB ? b.h : a.h, S);
        w += k * (headA - headB);
    } else if (aWet != bWet) {
        // 3. A deep enough bead spills over its pinned edge; thirsty fibres
        //    wick a little water past it (feathering on uncoated paper).
        InkFine wet = aWet ? a : b;
        InkFine dry = aWet ? b : a;
        float sgn = aWet ? 1.0f : -1.0f;
        float excess = wet.z + wet.h - dry.z - inkPin(dry, S);
        float spill = min(INK_SPILL * S.frontRate * s2 * dt * inkMobility(wet.h), 0.2f) * max(excess, 0.0f);
        float wick = min(3.0f * S.absorbency * dry.pore * s2 * dt, 0.1f) * wet.h;
        w += sgn * INK_FACE_FRONT * (spill + wick);
    }

    // Export at most a fifth of the donor per face (four faces stay positive).
    InkFine donor = w > 0.0f ? a : b;
    w = sign(w) * min(abs(w), 0.2f * donor.h);
    f.w = w;
    if (donor.h > 1e-6f) f.p = donor.p * (w / donor.h);
    float3 carried = f.p;   // pigment riding the water flow itself

    if (aWet && bWet) {
        // Dye disperses within a connected wash even where it is level.
        // What the water flux already exports from the donor is reserved,
        // so each face moves at most 24% of either cell's pigment.
        float depth = min(a.h, b.h);
        float budget = max(0.24f - abs(w) / max(donor.h, 1e-6f), 0.0f);
        // Standing water is stirred by eddies: pigment rides them (upwind),
        // while the water itself stays level.
        float stand = inkStanding(depth);
        // A settled tile's long step would carry pigment past its
        // neighbours, so eddies advance at most a sixtieth of a second per
        // step there (tiles still being stirred step at the full rate).
        float vn = n.x + n.y > 0.0f ? dot(a.sw, n) : dot(b.sw, n);
        // The eddies move water volume: the share of the donor cell that
        // crosses is that volume over its depth, so ink of even strength
        // stays even however the depth varies.
        float q = vn * min(dt, 1.0f / 60.0f);
        float cs = clamp(q / max(q > 0.0f ? a.h : b.h, 1e-6f), -min(budget, 0.2f), min(budget, 0.2f));
        f.p += cs > 0.0f ? a.p * cs : b.p * cs;
        budget -= abs(cs);
        // Capped well below the budget in a thinning film: faster dispersion
        // would carry the pigment back from the evaporating rim and flatten
        // the tide mark. Standing water has no rim to feed and mixes freely.
        // Ink disperses along the fibres more readily than across them.
        float spread = exp(S.feather * (0.8f * (a.fib + b.fib) - 0.84f));
        float rate = min((1.2f + 12.3f * depth / (0.40f + depth)) * s2 * dt * spread,
                         min(budget, mix(0.06f, INK_STAND_MIX, stand)));
        f.p += rate * depth * (a.p / a.h - b.p / b.h);
        budget -= rate;

        float ca = (a.p.x + a.p.y + a.p.z) / a.h, cb = (b.p.x + b.p.y + b.p.z) / b.h;
        float cHi = max(ca, cb);

        // Ink reaching water it has not yet colored gets in only where the
        // paper opens a way (inkFibre); elsewhere it waits behind its front
        // while the water itself flows on. Strong ink finds a way almost
        // everywhere; as it thins at the front only the more open paths
        // let it on, so it advances in lobes that branch and stops with
        // sharp tips, and the front dries as it stood.
        float toward = f.p.x + f.p.y + f.p.z;
        bool fromA = ca >= cb;
        if (S.feather > 0.0f && (fromA ? toward > 0.0f : toward < 0.0f)
            && min(ca, cb) < INK_INVADE_REACHED * max(ca, cb)) {
            float into = fromA ? b.fib : a.fib;
            float theta = 1.0f - cHi / (cHi + INK_INVADE_C);
            float gate = mix(1.0f, smoothstep(theta - 0.05f, theta + 0.05f, into), saturate(S.feather));
            // Pigment the water flow carries still gets through closed
            // paper, only slower, so color keeps travelling through a wet
            // wash and its front fingers ahead along the open paths.
            f.p = carried * mix(INK_INVADE_FLOW, 1.0f, gate) + (f.p - carried) * gate;
        }
    }
    return f;
}

// The same wet-front exchange (the spill over a pinned edge and the wick
// into thirsty fibres, step 3 of inkFaceFlux) across a diagonal, from a to
// the diagonal neighbour b, at `weight` of a face's rate.
// With the four faces alone, a dry cell on a diagonal stretch of edge is
// fed by two wet neighbours and one on a straight stretch by one, so
// diagonal stretches ran ahead and a front that crept for long (a long dry
// time) squared off into straight sides and stair-stepped corners along
// the pixel grid. Fed across the diagonals too (straight stretch: one face
// and two diagonals; diagonal stretch: two faces and one diagonal), both
// kinds of edge advance at about the same speed; the faces' share is cut
// to a quarter so a wash spreads as far as before (same area within 1%).
// Measured on a round puddle left to dry slowly, the diagonal radius now
// exceeds the axis radius by 1 to 6% instead of 16 to 20%. At most a twentieth of the donor crosses
// each diagonal, so the four faces (a fifth each) and the four diagonals
// never take more than the cell holds.
SPL_INLINE InkFlux inkDiagonalFlux(InkFine a, InkFine b, float weight, CarnetSurfaceParams S)
{
    InkFlux f;
    f.w = 0.0f;
    f.p = float3(0.0f);
    float dt = min(a.dt, b.dt);
    bool aWet = a.h > INK_HWET;
    bool bWet = b.h > INK_HWET;
    if (dt <= 0.0f || aWet == bWet || weight <= 0.0f) return f;
    float s2 = sq(S.resScale);
    InkFine wet = aWet ? a : b;
    InkFine dry = aWet ? b : a;
    float excess = wet.z + wet.h - dry.z - inkPin(dry, S);
    float spill = min(INK_SPILL * S.frontRate * s2 * dt * inkMobility(wet.h), 0.2f) * max(excess, 0.0f);
    float wick = min(3.0f * S.absorbency * dry.pore * s2 * dt, 0.1f) * wet.h;
    float w = min(weight * (spill + wick), 0.05f * wet.h);
    float sgn = aWet ? 1.0f : -1.0f;
    f.w = sgn * w;
    f.p = wet.p * (f.w / wet.h);
    return f;
}

// True while eddies are moving ink at this cell: a puddle with ink
// strong enough to drive them here or next door. Such tiles step at the
// full rate until the ink has thinned out or the water has soaked away.
SPL_INLINE bool inkStirred(InkFine me, InkFine l, InkFine r, InkFine u, InkFine d, CarnetSurfaceParams S)
{
    if (S.swirl <= 0.0f || me.h < INK_SWIRL_H0 || me.stir < 0.02f) return false;
    float most = 0.0f;
    InkFine n[5] = { me, l, r, u, d };
    for (int k = 0; k < 5; ++k)
        if (n[k].h > INK_STAND_LO) most = max(most, (n[k].p.x + n[k].p.y + n[k].p.z) / n[k].h);
    return most > INK_SWIRL_K0;
}

// True where a standing puddle's surface is not yet level with its
// neighbours'. Such tiles step at the full rate: a puddle stepped at the
// settled rate next to one stepped at the full rate would otherwise keep
// a small step in its surface along the tile border, which shows as a
// straight ridge in the water's sheen.
SPL_CONSTANT float INK_LEVEL_TOL = 0.04f;
SPL_INLINE bool inkUnlevel(InkFine me, InkFine l, InkFine r, InkFine u, InkFine d)
{
    if (me.h < INK_STAND_HI) return false;
    float s = me.h + me.z, most = 0.0f;
    InkFine n[4] = { l, r, u, d };
    for (int k = 0; k < 4; ++k)
        if (n[k].h > INK_STAND_HI && n[k].dt > 0.0f) most = max(most, abs(n[k].h + n[k].z - s));
    return most > INK_LEVEL_TOL;
}

struct InkLocalOut {
    float  h;
    float3 p;
    float3 stainAdd;
    float  absorbed;
    float  open;    // share of the cell's stain left by a drying edge and not yet fixed
};

// Absorption, settling, evaporation and dry-out for one cell after the
// transport fluxes. `shallow` is the shallowest neighbouring film (rim).
// `sizing` (-1..1) is the paper's uneven sizing at a few millimetres: the
// film evaporates, soaks in and drops pigment unevenly, so a drying wash
// mottles instead of fading uniformly.
// `stain` is the pigment already lodged here and `open` its unfixed share
// (TEX_LEAD.a); both are only read where h > 0.
SPL_INLINE InkLocalOut inkLocal(float h, float3 p, float3 stain, float open, float shallow, float paperH,
                                float pore, float m, float sizing, CarnetSurfaceParams S, float dt)
{
    InkLocalOut o;
    o.h = max(h, 0.0f);
    o.p = max(p, float3(0.0f));
    o.stainAdd = float3(0.0f);
    o.absorbed = 0.0f;
    o.open = open;
    float total = 0.0f, fresh = 0.0f;   // stain after this step, and its unfixed part
    if (o.h > 0.0f) {
        // Water standing again over an edge that has not dried lifts it.
        // Only the amount of unfixed pigment is known, not its color: it
        // came from water like this, so it is lifted in the color of the
        // pigment now suspended here (the stain's own color in clear
        // water), and a dry glaze of another color under it stays put.
        stain = max(stain, float3(0.0f));
        total = stain.x + stain.y + stain.z;
        float unfixed = m < INK_FIX_M ? 0.0f : saturate(open) * total;
        float amount = unfixed * saturate(INK_REWET * dt * inkStanding(o.h));
        float3 tint = o.p.x + o.p.y + o.p.z > 1e-4f ? o.p : stain;
        float3 lifted = min(tint * (amount / max(tint.x + tint.y + tint.z, 1e-6f)), stain);
        float liftedSum = lifted.x + lifted.y + lifted.z;
        o.p += lifted;
        o.stainAdd = -lifted;
        fresh = max(unfixed - liftedSum, 0.0f);
        total -= liftedSum;
        float uneven = S.mottle * clamp(sizing, -1.0f, 1.0f);
        // Pigment travels toward the evaporating meniscus. Some lodges at
        // this contact line, leaving a tide mark after the bead retreats;
        // fibres catch more of it than the gaps between them. Next to water
        // still standing there is no meniscus (the films have merged), so
        // fresh ink laid into a wet wash leaves no line where it meets it.
        float rim = saturate((o.h - shallow) / (o.h + 0.015f)) * (1.0f - inkStanding(shallow));
        float space = max(1.0f - m, 0.0f);
        float absorbed = min(o.h, min(S.capacity * space,
                                      S.absorbency * pore * space * dt * max(1.0f + 0.9f * uneven, 0.1f)));
        float valley = saturate(1.0f - paperH);
        float fibre = max(1.0f + S.edgeTexture * 1.2f * (paperH - 0.5f), 0.2f);
        float edge = S.edgeEvaporation * S.evaporation * 0.85f * rim * rim * fibre;
        float settle = S.settle * (0.45f + S.granulation * 4.0f * sq(valley)) * max(1.0f + 1.3f * uneven, 0.1f)
                     + edge;
        float trapping = 0.42f * absorbed / o.h + settle * dt / (0.12f + o.h);
        float3 lodged = o.p * saturate(trapping);
        o.stainAdd += lodged;
        o.p -= lodged;
        float lodgedSum = lodged.x + lodged.y + lodged.z;
        total += lodgedSum;
        if (trapping > 0.0f) fresh += lodgedSum * (edge * dt / (0.12f + o.h)) / trapping;
        o.absorbed = absorbed;
        o.h -= absorbed;
        float evap = S.evaporation * max(1.0f + 1.1f * uneven, 0.2f) * (1.0f + S.edgeEvaporation * rim);
        o.h = max(0.0f, o.h - evap * dt);
    }
    if (o.h < INK_HMIN) {
        // What is left when the film vanishes lodges where it last stood.
        float left = o.p.x + o.p.y + o.p.z;
        total += left;
        fresh += left;
        o.stainAdd += o.p;
        o.p = float3(0.0f);
        o.h = 0.0f;
    }
    if (h > 0.0f) o.open = total > 1e-6f ? saturate(fresh / total) : 0.0f;
    return o;
}

// Ink resting on wet acrylic dissolves into it: a fraction of the
// suspended pigment becomes a tint of the paint color (Beer-Lambert).
struct InkIntoPaint {
    float3 paint;
    float3 p;
};

SPL_INLINE InkIntoPaint inkIntoPaint(float3 paint, float volume, float3 p, float dt)
{
    InkIntoPaint o;
    o.paint = paint;
    o.p = p;
    if (volume <= 0.0f) return o;
    float t = saturate(INK_INTO_PAINT * dt) * saturate(volume * 6.0f);
    float3 moved = p * t;
    o.paint = paint * exp(-moved / max(volume, 0.05f) * 0.6f);
    o.p = p - moved;
    return o;
}

// Coarse cell: the fine pass's reduction plus the static paper mean.
struct InkCoarse {
    float h;        // mean depth over the wet part of the cell
    float frac;     // wet fraction 0..1
    float head;     // terrain + h
};

SPL_INLINE InkCoarse inkCoarseMake(float4 water, float4 cpaper, CarnetSurfaceParams S)
{
    InkCoarse c;
    c.frac = saturate(water.y);
    c.h = c.frac > 0.0f ? max(water.x, 0.0f) / max(c.frac, 0.0625f) : 0.0f;
    c.head = inkTerrain(cpaper.x, 0.0f, water.w, S) + c.h;
    return c;
}

// Velocity (fine px / s) across the face between two coarse cells, a -> b.
// Only connected water flows at this scale; fronts are handled per pixel.
// A denser canvas has smaller cells: the head difference across one cell
// shrinks by s while the speed in pixels must grow by s, hence s^2.
SPL_INLINE float inkCoarseFace(InkCoarse a, InkCoarse b, CarnetSurfaceParams S)
{
    if (a.frac < 0.05f || b.frac < 0.05f) return 0.0f;
    float rs = max(S.resScale, 0.05f);
    float d = a.head - b.head;
    d = sign(d) * max(abs(d) - 0.02f / rs, 0.0f);
    float up = d > 0.0f ? a.h : b.h;
    float connect = sqrt(min(a.frac, b.frac));
    float umax = INK_UMAX * rs;
    return clamp(INK_KCOARSE * rs * rs * d * inkMobility(up) * connect, -umax, umax);
}

// Fibre moisture: gains the water absorbed below, spreads through the
// fibres to neighbouring cells, and dries (slowly under standing water).
SPL_INLINE float inkMoisture(float m, float ml, float mr, float mu, float md, float absorbedMean,
                             bool water, float pore, CarnetSurfaceParams S, float dt)
{
    float spread = min(0.22f, S.capillary * 150.0f * pore * sq(S.resScale) * dt
                              / float(CARNET_INK_COARSE * CARNET_INK_COARSE));
    float lap = (ml + mr + mu + md) - 4.0f * m;
    float next = m + absorbedMean / S.capacity + spread * lap;
    next -= S.moistureEvap * dt * (water ? 0.15f : 1.0f);
    next = saturate(next);
    return next < 0.002f ? 0.0f : next;
}

// Unbiased rounding of a value about to be stored in a 16-bit float, so
// small per-step changes accumulate correctly instead of being lost. The
// noise stays just inside +-half a 16-bit step (0.998): float32 sums closer
// to the midpoint than that land exactly on the tie and round to even.
SPL_INLINE float halfDither(float v, float r)
{
    float a = abs(v);
    if (a < 6.1e-5f) return v;
    float ulp = exp2(floor(log2(a)) - 10.0f);
    return v + (r - 0.5f) * 0.998f * ulp;
}

// Channels that are already exact 16-bit values (nothing was added to
// them) are stored unchanged.
SPL_INLINE float4 halfDither(float4 v, uint seed)
{
    float4 e = roundHalf(v);
    float4 d = roundHalf(f4(halfDither(v.x, h01(hashU(seed))), halfDither(v.y, h01(hashU(seed + 1U))),
                            halfDither(v.z, h01(hashU(seed + 2U))), halfDither(v.w, h01(hashU(seed + 3U)))));
    return f4(e.x == v.x ? v.x : d.x, e.y == v.y ? v.y : d.y,
              e.z == v.z ? v.z : d.z, e.w == v.w ? v.w : d.w);
}

// ---------------------------------------------------------------------------
// Graphite
// ---------------------------------------------------------------------------

struct PencilOut {
    float k;        // deposit exponent contributed by this dab
    float burnish;  // burnish exponent contributed by this dab
};

// Grades run 8B ... B, HB, F, H ... 6H: hardness 0 is 8B, each grade a
// fifteenth harder, 1 is 6H. Below 0: the pencil before grades (strokes
// recorded by older versions), drawn exactly as it was.
SPL_INLINE bool pencilGraded(CarnetToolParams T) { return T.hardness >= 0.0f; }

// The darkest a grade can make the paper (graphite on the tooth, as in
// pencilAccumulate). Soft leads are mostly graphite and fill the tooth
// to a near black; hard leads are mostly clay and never pass a mid grey
// however long they are worked. 4B is the old pencil's tuning.
SPL_INLINE float pencilCap(CarnetToolParams T)
{
    return pencilGraded(T) ? 1.6f * exp(-1.85f * saturate(T.hardness)) : GRAPHITE_MAX;
}

// Radius of the point's contact at a pressure. A soft lead squashes and
// widens as it is pressed; a hard point keeps its width. Never narrower
// than the old pencil's (StrokeEngine spaces the dabs for that), and
// CanvasTiles.contact follows this law.
SPL_INLINE float pencilTipRadius(float R, float p, float h)
{
    if (h < 0.0f) return R * (0.52f + 0.48f * p);
    return R * (mix(0.52f, 0.72f, h) + mix(0.48f, 0.28f, h) * p) * (1.0f + 0.22f * (1.0f - h) * p * p);
}

// How far, in contact radii, a graded dab can reach: its outline wanders
// out by up to PENCIL_EDGE_WANDER and soft leads drop crumbs out to
// sqrt(PENCIL_CRUMB_Q) radii.
SPL_CONSTANT float PENCIL_EDGE_WANDER = 0.12f;
SPL_CONSTANT float PENCIL_CRUMB_Q     = 1.5f;

// The pencil before grades.
SPL_INLINE PencilOut pencilDabBefore(float2 x, CarnetDab d, CarnetToolParams T, float paperH,
                                     float burnish, float paintCover, CarnetSurfaceParams S)
{
    PencilOut o;
    o.k = 0.0f;
    o.burnish = 0.0f;

    float p = saturate(d.pressure);
    // 0 = upright on the point, 1 = shading with the side of the lead.
    float tilt = saturate((1.15f - d.altitude) / 0.80f);
    float r = T.radius * (0.52f + 0.48f * p);
    float rMinor = r * (1.0f + 0.55f * tilt);
    float rMajor = r * (1.0f + 3.0f * tilt);
    float2 rel = x - d.pos;
    float along = dot(rel, d.azimuth) - 0.35f * (rMajor - r);
    float across = rel.y * d.azimuth.x - rel.x * d.azimuth.y;
    // A subpixel falloff around the contact patch keeps fine tips continuous.
    float q = sq(along / (rMajor + 0.65f)) + sq(across / (rMinor + 0.65f));
    if (q >= 1.0f) return o;
    float mask = saturate((1.0f - q) * (rMinor + 0.65f) / 1.45f);

    // The precomputed paper relief supplies clumps and fibres. A much finer
    // stationary grain breaks those into individual graphite contacts. Both
    // stay anchored to the sheet as the tip moves and hatching accumulates.
    float2 grainCell = floor(x / max(S.resScale, 0.05f));   // a fixed physical size
    float fleck = h01(hash2i(int(grainCell.x), int(grainCell.y), 277U)) - 0.5f;
    float tooth = (paperH - 0.50f) * (0.60f + 0.90f * S.tooth)
                + fleck * (0.20f + 0.22f * S.tooth);
    tooth *= (1.0f - 0.82f * paintCover) * (1.0f - 0.45f * burnish);

    // Tilting distributes the hand's force over the lead face. Its edge
    // contacts the paper first, giving broad shading an asymmetric profile.
    float face = saturate(0.5f + 0.5f * along / rMajor);
    float load = p * mix(1.0f, 0.40f + 0.24f * face, tilt);
    float plane = 0.10f - 0.47f * load;
    float contact = smoothstep(plane - 0.18f, plane + 0.18f, tooth);
    float amount = load * (0.16f + 0.84f * load);
    float travel = min(d.ds / (2.0f * rMinor), 1.0f);
    o.k = GRAPHITE_RATE * travel * mask * (1.0f - 0.26f * q) * contact * amount;
    o.burnish = 0.85f * load * load * mask * contact * travel;
    return o;
}

// Floodfill: how much of the paper's tooth and grain a graded pencil
// shows (1 = all, as Carnet draws). Less, so a pencil line prints as a
// line with a soft, slightly broken edge rather than a scatter of grains;
// light pressure still breaks it up some. Crumbs off soft leads are as
// much fewer.
SPL_CONSTANT float PENCIL_GRAIN = 0.5f;

// A graded lead, as a pencil behaves rather than a stamp:
//  - The point bears hardest at its middle and hardly at all at its rim,
//    so at the rim only the highest grains of the tooth are touched and
//    the line's edge breaks up into the paper's grain instead of a smooth
//    outline. A soft lead flattens and bears more evenly across.
//  - The lead's face is never even: grit and worn ridges in it leave fine
//    lines running with the stroke, denser or emptier, that drift apart
//    and rejoin as the point wears (scratchy in hard leads, broad in soft).
//  - Each side of the line wanders a little as the point turns, and the
//    tone drifts along the stroke as the hand's pressure does.
//  - Soft leads shed crumbs: dark specks in the line and just outside it,
//    caught on the tooth.
//  - Hardness sets how deep the point reaches into the tooth, how fast it
//    lays graphite, how dark it can get (pencilCap) and how much pressure
//    widens it. A quick stroke skips more of the tooth than a slow one.
SPL_INLINE PencilOut pencilDabGraded(float2 x, CarnetDab d, CarnetToolParams T, float paperH,
                                     float burnish, float paintCover, CarnetSurfaceParams S)
{
    PencilOut o;
    o.k = 0.0f;
    o.burnish = 0.0f;

    float h = saturate(T.hardness);
    float soft = 1.0f - h;
    float p = saturate(d.pressure);
    float res = max(S.resScale, 0.05f);            // canvas pixels per reference pixel
    uint seed = uint(d.seed * 65535.0f) * 2654435761U;
    // 0 = upright on the point, 1 = shading with the side of the lead.
    float tilt = saturate((1.15f - d.altitude) / 0.80f);
    float r = pencilTipRadius(T.radius, p, h);
    float rMinor = r * (1.0f + 0.55f * tilt);
    float rMajor = r * (1.0f + 3.0f * tilt);
    float2 rel = x - d.pos;
    float along = dot(rel, d.azimuth) - 0.35f * (rMajor - r);
    float across = rel.y * d.azimuth.x - rel.x * d.azimuth.y;
    // Across the path (not the barrel): the line's two sides and the
    // lead's streaks are laid out along it.
    float lateral = rel.y * d.dir.x - rel.x * d.dir.y;

    // Each side of the line wanders on its own over a few millimetres.
    float wander = noise1(d.travel / (res * (16.0f + 10.0f * soft)), seed + (lateral > 0.0f ? 11U : 23U));
    float edge = 1.0f + PENCIL_EDGE_WANDER * (0.5f + 0.5f * soft) * (2.0f * wander - 1.0f);
    float ra = rMajor * edge + 0.65f;
    float rb = rMinor * edge + 0.65f;
    float q = sq(along / ra) + sq(across / rb);
    if (q >= PENCIL_CRUMB_Q) return o;

    // The paper's relief and a finer stationary grain (as before grades).
    float2 grainCell = floor(x / res);
    float fleck = h01(hash2i(int(grainCell.x), int(grainCell.y), 277U)) - 0.5f;
    float tooth = (paperH - 0.50f) * (0.60f + 0.90f * S.tooth)
                + fleck * (0.20f + 0.22f * S.tooth);
    tooth *= (1.0f - 0.82f * paintCover) * (1.0f - 0.45f * burnish) * PENCIL_GRAIN;

    float face = saturate(0.5f + 0.5f * along / rMajor);
    float load = p * mix(1.0f, 0.40f + 0.24f * face, tilt);
    // Soft graphite comes off at a touch; a hard lead needs pressing.
    float light = 0.40f - 0.30f * h;
    float amount = load * (light + (1.0f - light) * load);
    float travel = min(d.ds / (2.0f * rMinor), 1.0f);

    // Crumbs off a soft lead, once per stretch of the stroke at each grain.
    float crumbs = sq(saturate((soft - 0.30f) / 0.70f));
    if (crumbs > 0.0f) {
        uint stretch = uint(int(floor(d.travel / max(1.5f * r, 1.0f))));
        uint hc = hash2i(int(grainCell.x), int(grainCell.y), seed ^ (stretch * 0x9e3779b9U) ^ 0x51edU);
        float rim = q < 1.0f ? 0.5f : 2.0f * (PENCIL_CRUMB_Q - q);
        float chance = 0.05f * PENCIL_GRAIN * crumbs * load * rim * (0.4f + 1.2f * saturate(paperH));
        if (h01(hc) < chance) o.k += 5.0f * travel * (0.5f + 0.5f * load);
    }
    if (q >= 1.0f) return o;
    float mask = saturate((1.0f - q) * rb / 1.45f);

    // Streaks in the lead's face, two sizes, re-forming as it wears.
    float grit = res * (1.3f + 1.5f * soft);
    float streak = 0.65f * noise1Morph(lateral / grit, seed + 101U, d.travel / (res * 60.0f))
                 + 0.35f * noise1Morph(lateral / (3.1f * grit), seed + 211U, d.travel / (res * 150.0f));
    streak = 2.0f * streak - 1.0f;

    // Bearing pressure across the point: highest in the middle, nothing
    // at the rim. Soft leads flatten and bear more evenly.
    float bear = pow(saturate(1.0f - q), mix(0.45f, 1.0f, h));
    float local = load * 1.3f * bear;
    // How deep into the tooth the point reaches: hard points ride the
    // tops of the grain, soft ones sink into it under pressure, but no
    // point reaches the bottom of the deepest pits.
    float plane = (0.12f + 0.06f * h) - (0.66f - 0.32f * h) * local
                + 0.05f * saturate(d.speed / (2500.0f * res))
                - 0.10f * (0.7f + 0.6f * h) * streak;
    plane = max(plane, -0.34f + 0.22f * h);
    float width = (0.10f + 0.10f * soft) * (2.0f - PENCIL_GRAIN);
    float contact = smoothstep(plane - width, plane + width, tooth);

    // The hand's pressure drifts along the stroke.
    float drift = 1.0f + (0.10f + 0.08f * soft) * (2.0f * noise1(d.travel / (res * 45.0f), seed + 307U) - 1.0f);
    float rate = GRAPHITE_RATE * exp(-0.8f * (h - 4.0f / 15.0f));
    o.k += rate * travel * mask * (1.0f - 0.26f * q) * contact * amount * drift
         * max(1.0f + 0.40f * streak, 0.0f);
    // Hard points press into the paper more for the same hand.
    o.burnish = 0.85f * (0.75f + 0.5f * h) * load * load * mask * contact * travel;
    return o;
}

SPL_INLINE PencilOut pencilDab(float2 x, CarnetDab d, CarnetToolParams T, float paperH,
                               float burnish, float paintCover, CarnetSurfaceParams S)
{
    // The eraser end keeps the old contact whatever the grade.
    if (!pencilGraded(T) || T.erase > 0.5f) return pencilDabBefore(x, d, T, paperH, burnish, paintCover, S);
    return pencilDabGraded(x, d, T, paperH, burnish, paintCover, S);
}

// ---------------------------------------------------------------------------
// Floodfill's marker: a poster marker's chisel felt nib laying opaque ink.
// Its ink goes straight into the stain (as the stamp's does), already
// dry, and where the line crosses itself or other ink it does not get
// darker (k_marker keeps the denser of the two).
//
// The nib is a broad felt face MARKER_CHISEL as thick as it is wide, its
// corners a little worn. By default (CarnetToolParams.chisel 0) it sits
// square across the stroke, so a line keeps its width and starts and
// ends flat, those ends frayed along the felt's lanes rather than cut.
// As a chisel (chisel 1), held as a marker is held, its face sits flat on
// the paper, so its broad edge lies across the way the barrel leans (the
// Pencil's azimuth): a line drawn across that edge is broad and one drawn
// along it thin, and every stroke starts and ends on the edge's slanted
// cut. The edge of the line is never ruled: it follows the paper's fibres
// and wanders a little with the hand.
//
// The felt holds ink and passes it on. Soaked, it lays a solid line,
// pressed lightly at its edges, so the paper's tooth shows through there
// in specks, more when the nib goes quickly. Starved, the line breaks up:
// streaks run along the stroke where the felt's fibre lanes run dry (they
// hold their places across the nib and drift apart and rejoin slowly
// along it), short skips where the nib jumps the paper's tooth, and a
// ragged rim. The stroke engine keeps how wet the nib is
// (CarnetDab.reservoir: StrokeEngine's marker nib): a stroke drains it
// with distance and the barrel refills it with time, the faster the
// fresher the marker (CarnetToolParams.load: 1 new .. 0 dried out; the
// app's Age is 1 - load). A quick stroke also outruns the felt's flow.
//
// The ends: a nib landed or lifted on the move meets the paper with its
// edge first, so that end is thin and breaks into streaks. Held still, a
// fresh nib bleeds into the paper, spreading round the chisel's print with
// the time held (CarnetDab.pad1, seconds) and filling its streaks; an old
// one gives up only a little more ink, so its ends stay streaked.
// ---------------------------------------------------------------------------
SPL_CONSTANT float MARKER_CHISEL     = 0.32f;  // the chisel's thickness, share of its width
SPL_CONSTANT float MARKER_BLEED      = 0.22f;  // bleed, nib half-widths after 1 s held (fresh marker)
SPL_CONSTANT float MARKER_BLEED_TIME = 4.0f;   // s held after which it spreads no more (StrokeEngine.markerBleedMax)

// How fully the nib meets the paper: it eases in as the tip lands and out
// as it lifts (pressure near zero).
SPL_INLINE float markerContact(float pressure)
{
    return smoothstep(0.0f, 0.22f, saturate(pressure));
}

// The chisel's half extents in canvas px: along its broad edge (x) and
// across it (y). Firm felt: pressing barely widens it; meeting the paper
// with its edge first, it is thin.
SPL_INLINE float2 markerHalf(float R, float pressure)
{
    float p = saturate(pressure);
    float c = markerContact(p);
    float w = R * (0.93f + 0.07f * p) * (0.8f + 0.2f * c);
    float t = R * MARKER_CHISEL * (0.85f + 0.25f * p) * (0.4f + 0.6f * c);
    return f2(max(w, 0.6f), max(t, 0.5f));
}

// The nib's broad edge (unit vector): across the stroke, or for a chisel
// across the barrel's lean.
SPL_INLINE float2 markerEdge(CarnetDab d, CarnetToolParams T)
{
    if (T.chisel < 0.5f) return f2(-d.dir.y, d.dir.x);
    float l = length(d.azimuth);
    float2 az = l > 1e-3f ? d.azimuth / l : f2(0.7071f, 0.7071f);
    return f2(-az.y, az.x);
}

// A rectangle's signed distance (half extents h) at nib-frame offset (u, w).
SPL_INLINE float markerBox(float u, float w, float2 h)
{
    float fu = abs(u) - h.x, fw = abs(w) - h.y;
    return fu > 0.0f && fw > 0.0f ? sqrt(fu * fu + fw * fw) : max(fu, fw);
}

// Signed distance (canvas px, < 0 inside) from x to the chisel (half
// extents h, broad edge e) swept from a to b, its corners rounded by rc:
// the least over the sweep of the distance to the chisel there. That is
// a convex function of the sweep's parameter, least at an end, where the
// distance along one of the chisel's axes is least, or where the two
// axes' distances cross; those are tried.
SPL_INLINE float markerSweep(float2 x, float2 a, float2 b, float2 e, float2 h, float rc)
{
    float2 n = f2(-e.y, e.x);
    float2 hr = max(h - f2(rc, rc), f2(0.0f, 0.0f));
    float2 rel = x - a, ab = b - a;
    float Ae = dot(rel, e), Be = dot(ab, e), An = dot(rel, n), Bn = dot(ab, n);
    float best = min(markerBox(Ae, An, hr), markerBox(Ae - Be, An - Bn, hr));
    float t;
    if (abs(Be) > 1e-6f) { t = saturate(Ae / Be); best = min(best, markerBox(Ae - t * Be, An - t * Bn, hr)); }
    if (abs(Bn) > 1e-6f) { t = saturate(An / Bn); best = min(best, markerBox(Ae - t * Be, An - t * Bn, hr)); }
    for (int i = 0; i < 4; ++i) {
        float s1 = (i & 1) ? 1.0f : -1.0f, s2 = (i & 2) ? 1.0f : -1.0f;
        float den = s1 * Be - s2 * Bn;
        if (abs(den) < 1e-6f) continue;
        t = saturate((s1 * Ae - s2 * An - hr.x + hr.y) / den);
        best = min(best, markerBox(Ae - t * Be, An - t * Bn, hr));
    }
    return best - rc;
}

// How starved of ink the nib is as it lays this dab: 0, soaked (a solid
// line) .. 1, nothing left to give.
SPL_INLINE float markerStarve(CarnetDab d, CarnetToolParams T)
{
    float fresh = saturate(T.load);
    float p = saturate(d.pressure);
    // Pace in nib radii per second: a quick stroke outruns the felt's flow,
    // an old felt's sooner.
    float pace = max(d.speed, 0.0f) / max(T.radius, 1.0f);
    float lag = pace / (pace + 150.0f + 1350.0f * fresh * fresh);
    float dry = 1.0f - saturate(d.reservoir);
    // A nib only grazing the paper, as it lands or lifts, skips: a soaked
    // one barely (it wicks ink across the gap), one going quickly or
    // drained a good deal. So a flick or an old marker's ends break up.
    float graze = (1.0f - markerContact(p)) * (0.15f + 0.85f * saturate(dry + pace / (pace + 120.0f)));
    float s = 0.6f * dry
            + 0.08f * (1.0f - fresh)
            + 0.7f * lag
            + 0.75f * graze
            - 0.1f * p;
    // Held still, the felt gives up what it has: a fresh one soaks its
    // print solid, an old one gives a little more.
    float held = 1.0f - exp(-3.0f * clamp(d.pad1, 0.0f, MARKER_BLEED_TIME));
    return saturate(s) * (1.0f - held * (0.2f + 0.8f * fresh * fresh));
}

// Where a starved nib still lays ink (higher: sooner). `v` canvas px across
// the stroke from its centre line, `s` along it, `r` the line's half
// width there; `res` canvas px per reference px. Without a heading (the
// first touch) the felt's face lands flat: a mottle, no lanes. Roughly
// -1 .. 0.7 (quantiles: markerThreshold).
SPL_INLINE float markerTexture(float2 x, float v, float s, float r, uint seed, float res, bool heading)
{
    float k = 1.0f / max(res, 0.25f);
    float felt;
    if (heading) {
        float lanes  = gnoise(f2(v * k / 1.4f, s * k / 110.0f), seed);          // the felt's fibre lanes
        float bundle = gnoise(f2(v * k / 4.5f, s * k / 240.0f), seed + 101U);   // and bundles of them
        float skips  = gnoise(f2(v * k / 2.2f, s * k / 7.0f), seed + 202U);     // the nib jumping the tooth
        felt = 0.62f * lanes + 0.45f * bundle + 0.3f * skips;
    } else {
        felt = 0.85f * gnoise(x * (k / 2.0f), seed) + 0.3f * gnoise(x * (k / 5.0f), seed + 101U);
    }
    float tooth = gnoise(x * (k / 1.6f), 0x5eedU);   // the paper's own, the same under every stroke
    float rim = smoothstep(0.6f, 1.0f, abs(v) / max(r, 0.5f));
    return felt + 0.25f * tooth - 0.35f * rim;
}

// The texture value above which a nib this starved still lays ink: the
// texture's measured quantiles, so that about 1 - starve of the line
// covers (and all of it at 0, none at 1).
SPL_INLINE float markerThreshold(float starve)
{
    float s = saturate(starve);
    if (s < 0.05f) return mix(-1.6f, -0.463f, s / 0.05f);
    if (s < 0.2f) return mix(-0.463f, -0.266f, (s - 0.05f) / 0.15f);
    if (s < 0.5f) return mix(-0.266f, -0.069f, (s - 0.2f) / 0.3f);
    if (s < 0.8f) return mix(-0.069f, 0.114f, (s - 0.5f) / 0.3f);
    if (s < 0.95f) return mix(0.114f, 0.274f, (s - 0.8f) / 0.15f);
    return mix(0.274f, 0.9f, (s - 0.95f) / 0.05f);
}

// How much of a pixel (its centre x) one dab covers: the chisel swept
// from where the last dab was (d.ds back along d.dir) to this one, so the
// line's edge stays straight however far apart the dabs fall, its edge
// roughened, then thinned to the specks and streaks of a pressed edge and
// a starved nib. The texture and the edge's roughness are read across and
// along the stroke's own line or from the canvas, not round each dab, so
// the overlapping dabs of one stroke agree on them.
SPL_INLINE float markerCover(float2 x, CarnetDab d, CarnetToolParams T, float res)
{
    float fresh = saturate(T.load);
    float2 h = markerHalf(T.radius, d.pressure);
    float2 e = markerEdge(d, T);
    float held = clamp(d.pad1, 0.0f, MARKER_BLEED_TIME);
    float blot = h.x * MARKER_BLEED * fresh * sqrt(held);
    // A fresh nib moving slowly has time to wick into the paper.
    float pace = max(d.speed, 0.0f) / max(T.radius, 1.0f);
    float wick = h.x * 0.05f * fresh * (1.0f - smoothstep(2.0f, 12.0f, pace));
    float2 b = d.pos;
    float2 a = b - d.dir * max(d.ds, 0.0f);
    float dist = markerSweep(x, a, b, e, h, 0.3f * h.y);
    float k = 1.0f / max(res, 0.25f);
    // The edge follows the paper's fibres, more round a bleed, wanders with
    // the hand and the worn felt, and has bumps and bites a few hundredths
    // of the nib's width (the same for every dab: read from the canvas).
    uint hs = hashU(uint(d.seed * 65535.0f) + 0x77U);
    float fibres = fbm(x * (k / 2.4f), 2, 0x51bU);
    float wander = fbm(x / max(0.8f * T.radius, 3.0f), 2, hs);
    float bumps = fbm(x / max(0.18f * T.radius, 1.5f), 2, hs + 31U);
    float edge = (0.5f * res * (0.35f + 0.65f * fresh) + 0.35f * blot) * fibres
               + h.x * (0.05f * wander + 0.045f * bumps);
    // Landing, a fresh nib floods a little ink where it first touches,
    // in an uneven lip.
    float pool = h.y * 0.45f * fresh * (1.0f - smoothstep(0.0f, 2.5f * h.y, d.travel)) * saturate(0.6f + bumps);
    float shape = saturate(0.5f - (dist - blot - wick - pool - edge) / max(res, 1.0f));
    if (shape <= 0.0f) return 0.0f;
    // Across the line: how wide it is here, so its edges can be found.
    float2 across = f2(-d.dir.y, d.dir.x);
    float2 nn = f2(-e.y, e.x);
    bool heading = d.ds > 0.0f || d.travel > 0.0f;
    float halfW = heading ? h.x * abs(dot(e, across)) + h.y * abs(dot(nn, across)) : h.x;
    float v = heading ? dot(x - b, across) : length(x - b);
    // The felt presses lightly at the line's edges: there the paper's
    // tooth shows in specks, more at pace.
    float rimZone = smoothstep(0.78f, 1.0f, abs(v) / max(halfW, 0.5f));
    float lag = pace / (pace + 150.0f);
    float starve = max(markerStarve(d, T), rimZone * (0.12f + 0.5f * lag));
    // Square across the stroke, its ends are frayed, not cut: the felt's
    // lanes start and stop unevenly over the first part of the line and
    // at this dab's front (which the next dabs cover, so only the last
    // one's stays). Held still, the ink fills them in.
    if (T.chisel < 0.5f && heading) {
        float along = dot(x - b, d.dir);
        float reachF = max(0.6f * h.x, 3.0f * res);
        float fromStart = d.travel + along + h.y;
        float toFront = h.y - along;
        float fray = max(1.0f - smoothstep(0.0f, reachF, fromStart),
                         0.8f * (1.0f - smoothstep(0.0f, 0.6f * reachF, toFront)));
        starve = max(starve, 0.8f * fray * exp(-3.0f * held));
    }
    if (starve <= 0.0f) return shape;
    float s = d.travel + dot(x - b, d.dir);
    float f = markerTexture(x, v, s, halfW, hashU(uint(d.seed * 65535.0f) + 0x3a7U), res, heading);
    float th = markerThreshold(starve);
    return shape * smoothstep(th - 0.06f, th + 0.06f, f);
}

// The marker's ink as optical density, from its color (black: about 4.6).
SPL_INLINE float3 markerDensity(float3 color)
{
    return -log(clamp(color, float3(0.01f), float3(1.0f)));
}

// Water-soluble leads (watercolor pencils, water-soluble graphite). The
// marks are laid like any pencil; TEX_SOLUBLE keeps the share of the laid
// amount that water can still take up. Water standing on the marks, from a
// wet brush, a wash flowing in or wet paper drawn into, dissolves that
// share into the film, where it flows, mixes and dries like ink. Part of
// the binder stays put, so a firm line still shows faintly under a wash.
SPL_CONSTANT float SOLUBLE_SHARE  = 0.94f;  // share of a soluble lead's mark water can take up
SPL_CONSTANT float SOLUBLE_RATE   = 3.0f;   // 1 / s under standing water
SPL_CONSTANT float SOLUBLE_DEEPEN = 1.3f;   // ink density per unit of lead amount, per unit of its density

// Share after `added` of a lead (soluble or not) joins `before` of share `old`.
SPL_INLINE float solubleMix(float old, float before, float added, float soluble)
{
    float total = max(before, 0.0f) + max(added, 0.0f);
    if (total <= 1e-6f) return 0.0f;
    return (saturate(old) * max(before, 0.0f) + soluble * SOLUBLE_SHARE * max(added, 0.0f)) / total;
}

struct SolubleOut {
    float  g;        // pencil amount left
    float  share;    // its soluble share
    float3 pigment;  // ink pigment (optical density) put into the film
};

// Water of depth h over pencil amount g of color density `lead`, of which
// `share` is soluble, for dt seconds. Paint over the marks keeps water off.
SPL_INLINE SolubleOut pencilDissolve(float g, float share, float3 lead, float h, float paintCover, float dt)
{
    SolubleOut o;
    o.g = g;
    o.share = share;
    o.pigment = float3(0.0f);
    float soluble = max(g, 0.0f) * saturate(share);
    if (soluble <= 0.0f || h <= INK_HWET) return o;
    float wet = smoothstep(INK_HWET, INK_STAND_LO, h);
    float a = soluble * (1.0f - exp(-SOLUBLE_RATE * wet * (1.0f - paintCover) * max(dt, 0.0f)));
    if (a <= 0.0f) return o;
    o.g = max(g - a, 0.0f);
    o.share = o.g > 1e-5f ? saturate((soluble - a) / o.g) : 0.0f;
    // The lead taken up goes into the water as ink of the lead's own
    // color. Spread over the paper between the marks a firm hatching
    // reads about as strong as it did dry; where it pools it is deeper.
    o.pigment = min(max(lead, float3(0.0f)), float3(4.0f)) * (a * SOLUBLE_DEEPEN);
    return o;
}

// Under a wet ink brush a soluble lead dissolves at once where the nib and
// the belly touch (k), into the film the brush is working, so the brush's
// sweep (inkBrushWork) carries its color along the stroke. The more the
// hairs work the paper (brush presence) the more is taken up per dab:
// SOLUBLE_BRUSH * (SOLUBLE_BRUSH_BASE + presence) of the soluble lead at
// full contact. What is left dissolves in place (pencilDissolve).
SPL_CONSTANT float SOLUBLE_BRUSH      = 0.12f;
SPL_CONSTANT float SOLUBLE_BRUSH_BASE = 0.0f;
// Over the marks, the brush works the wet film (inkBrushWork) this much,
// from SOLUBLE_WORK_LO with no presence to all of it at full presence: a
// smooth brush with no presence only slightly drags what has dissolved.
SPL_CONSTANT float SOLUBLE_WORK_LO    = 0.25f;

SPL_INLINE float solubleBrushWork(float share, CarnetToolParams T)
{
    return share > 0.0f ? SOLUBLE_WORK_LO + (1.0f - SOLUBLE_WORK_LO) * saturate(T.presence) : 1.0f;
}

SPL_INLINE SolubleOut pencilBrushDissolve(float k, float g, float share, float3 lead, CarnetToolParams T,
                                          float paintCover)
{
    SolubleOut o;
    o.g = g;
    o.share = share;
    o.pigment = float3(0.0f);
    float soluble = max(g, 0.0f) * saturate(share);
    if (soluble <= 0.0f || k <= 0.0f) return o;
    float f = saturate(k) * inkLiquid(T) * SOLUBLE_BRUSH * (SOLUBLE_BRUSH_BASE + saturate(T.presence));
    float a = soluble * saturate(f * (1.0f - paintCover));
    if (a <= 0.0f) return o;
    o.g = max(g - a, 0.0f);
    o.share = o.g > 1e-5f ? saturate((soluble - a) / o.g) : 0.0f;
    o.pigment = min(max(lead, float3(0.0f)), float3(4.0f)) * (a * SOLUBLE_DEEPEN);
    return o;
}

// ---------------------------------------------------------------------------
// Oil / heavy-body acrylic
// ---------------------------------------------------------------------------

// Brush-local coordinates of canvas point x, in units of the brush radius:
// x = along the stroke (forward), y = across.
SPL_INLINE float2 oilLocal(float2 x, CarnetDab d, float R)
{
    float2 rel = x - d.pos;
    return f2(dot(rel, d.dir), rel.y * d.dir.x - rel.x * d.dir.y) / R;
}

SPL_INLINE float2 oilCanvasPoint(float2 uv, CarnetDab d, float R)
{
    float2 perp = f2(-d.dir.y, d.dir.x);
    return d.pos + (d.dir * uv.x + perp * uv.y) * R;
}

// Footprint radius (relative to R) at a given pressure.
SPL_INLINE float oilFootprint(float pressure)
{
    // A light touch puts only the tip of the filbert on the canvas: the
    // footprint follows the ink brush's pressure curve and opens from
    // nothing. The small floor only keeps the division by it finite.
    float p = saturate(pressure);
    return max(p * (0.75f + 0.25f * p), 0.02f);
}

// Bristle contact pattern in footprint space (q.y across, -1..1).
// Individual hairs vary in stiffness and length and gather in clumps; at
// low pressure or load only the stronger ones reach the canvas. Each
// stroke (seed) re-forms the brush: a few more or fewer hairs, different
// stiff ones, its own clumps. The clumps part and rejoin as the brush
// travels (`travel` in brush radii), so streaks run with the stroke
// without repeating the same stamp.
SPL_INLINE float oilBristles(float2 q, float bristles, float seed, float pressure, float travel)
{
    float across01 = q.y * 0.5f + 0.5f;
    uint s = uint(seed * 65535.0f);
    float count = bristles * (0.9f + 0.2f * h01(hashU(s + 11U)));
    float t = across01 * count;
    float idx = floor(t);
    float fr = t - idx;
    float stiff = h01(hashU(uint(int(idx) + 8192) * 747796405U + s));
    float clumps = 7.0f + 4.0f * h01(hashU(s + 23U));
    float clump = noise1Morph(across01 * clumps, s + 512U, travel / 6.0f);
    float across = 0.90f + 0.10f * sin(PI_F * fr);
    float strength = 0.42f + 0.22f * stiff + 0.36f * clump;
    float touch = smoothstep(0.0f, 0.35f, strength - 0.80f + pressure * 0.95f);
    float reach = 0.80f + 0.20f * stiff;
    float ends = 1.0f - smoothstep(reach - 0.22f, reach, abs(q.x));
    return across * touch * ends;
}

// Contact strength between the brush and the canvas at footprint point q.
SPL_INLINE float oilContact(float2 uv, CarnetDab d, CarnetToolParams T, float paperH,
                            float surfacePaint, float brushVol, CarnetSurfaceParams S)
{
    float p = saturate(d.pressure);
    float rf = oilFootprint(p);
    float2 q = uv / rf;
    // Floodfill's flat: a little shorter along the stroke than across, by a
    // slightly different amount each time the brush is loaded, its front
    // and back squared off (a flat's chisel edge, not a filbert's dome), so
    // where it lifts the stroke ends square, ragged by its bristles.
    float aspect = 0.80f + 0.10f * h01(hashU(uint(d.seed * 65535.0f) + 31U));
    float side = 1.0f - sq(q.y);
    if (side <= 0.0f) return 0.0f;
    // Its bristles are not all the same length: each reaches a little
    // more or less far, in clumps, so its front and back edge are ragged.
    uint hs = uint(d.seed * 65535.0f);
    float hairs = T.bristles * 1.5f;
    float hair = h01(hashU(uint(int(floor((q.y * 0.5f + 0.5f) * hairs)) + 4096) * 2654435761U + hs));
    float clump = h01(hashU(uint(int(floor((q.y * 0.5f + 0.5f) * 6.0f)) + 977) * 2246822519U + hs));
    float chord = aspect * sqrt(sqrt(side)) * (0.84f + 0.09f * hair + 0.07f * clump);   // half its length here
    float a = abs(q.x) / chord;
    if (a >= 1.0f) return 0.0f;
    // Along each chord the exchange tapers smoothly over many dabs' spacing,
    // so the dabs overlapping a point add up evenly: a hard front and back
    // edge left each dab's outline as an arc where the brush ran dry.
    float shape = saturate(1.3f * (1.0f - smoothstep(0.35f, 1.0f, a)))
                * (1.0f - smoothstep(0.90f, 1.0f, abs(q.y)));
    // A starving brush splits into clumps: only the stronger bristles still
    // carry paint, so the stroke breaks up instead of fading evenly.
    // Lifting (Floodfill; StrokeEngine.liftOil): the weaker bristles let
    // go first and the rest touch only the tops of the tooth.
    // A brush with paint in it lays its whole footprint (Floodfill: the
    // footprint narrows with pressure already). Hairs that let go on a
    // loaded brush left pale lines along the stroke that read as light on
    // wet paint; they show only as the brush lands and lifts, which keeps
    // its ends ragged, and where it runs dry.
    float lift = saturate(d.pad1);
    float whole = smoothstep(OIL_STARVED, OIL_LOADED, brushVol) * smoothstep(0.05f, 0.16f, p)
                * (1.0f - saturate(3.0f * lift));
    float carry = mix(p * (0.4f + 0.6f * saturate(brushVol * 1.6f)), 1.0f, whole) * (1.0f - 0.85f * lift);
    float bristle = oilBristles(q, T.bristles, d.seed, carry, d.travel / max(T.radius, 1.0f));
    // Light, dry strokes only touch the tops of the tooth; paint on the
    // canvas or on the brush fills the gaps.
    float tooth = 0.5f + (paperH - 0.5f) * S.tooth;
    float level = 0.80f - 1.25f * p - 0.9f * min(brushVol, 1.0f) + 1.3f * lift;
    float top = tooth + surfacePaint * 1.5f;
    float gate = smoothstep(level - 0.15f, level + 0.15f, top);
    return shape * bristle * gate;
}

// The oil brush loaded with solvent (a double tap on the barrel). It
// softens the paint it touches and lifts it, but not cleanly: it bites
// first on the tops of the tooth and along the bristles (oilContact),
// the solvent pools in blotches, some of them fixed in the paint itself,
// and the paint it dissolves from the wet layer is left behind as a thin
// glaze of its color. Dried paint gives way slower than wet.
SPL_CONSTANT float SOLVENT_WET   = 4.5f;   // wet paint lifted per unit of work
SPL_CONSTANT float SOLVENT_DRY   = 0.75f;  // dried paint lifted per unit of work
SPL_CONSTANT float SOLVENT_GLAZE = 0.35f;  // share of the lifted paint's cover left as a glaze
SPL_CONSTANT float SOLVENT_TAPER = 1.45f;  // work per contact, for the flat's tapered contact (oilContact)

// Work the solvent does at canvas point x (brush space uv) this dab.
SPL_INLINE float solventWork(float2 x, float2 uv, CarnetDab d, CarnetToolParams T, float paperH,
                             float paint, CarnetSurfaceParams S)
{
    float k = oilContact(uv, d, T, paperH, paint, 0.7f, S);
    if (k <= 0.0f) return 0.0f;
    float p = saturate(d.pressure);
    float R = max(T.radius, 1.0f);
    float scale = 1.0f / (18.0f * max(S.resScale, 0.05f));
    uint s = uint(d.seed * 65535.0f);
    // Blotches: half of them belong to the paint (the same on every pass),
    // half to this brushful of solvent.
    float pool = saturate(0.55f + 1.25f * fbm(x * scale, 3, 4409U) + 0.85f * fbm(x * scale * 1.7f, 2, s + 91U));
    float travel = min(d.ds / (R * oilFootprint(p)), 1.0f);
    float dwell = 1.5f * max(d.dt, 0.0f);
    // (The flat's contact tapers along the stroke: SOLVENT_TAPER makes up
    // the work its taper leaves out, as the filbert's hard edge did not.)
    return SOLVENT_TAPER * k * pool * (0.35f + 0.65f * p) * (travel + dwell);
}

struct SolventOut {
    float4 base;
    float4 oil;
    float  dryH;
};

SPL_INLINE SolventOut solventLift(float w, float4 base, float4 oil, float dryH)
{
    SolventOut o;
    o.base = base;
    o.oil = oil;
    o.dryH = dryH;
    if (w <= 0.0f) return o;
    // Wet paint dissolves and comes away, leaving a glaze of its color.
    if (oil.w > 0.0f) {
        float removed = oil.w * (1.0f - exp(-SOLVENT_WET * w));
        float g = SOLVENT_GLAZE * oilCoverage(removed);
        o.base = f4(lerp(base.xyz, oil.xyz, g), base.w * (1.0f - g));
        o.oil = f4(oil.xyz, oil.w - removed);
    }
    // Dried paint (what the base holds over the paper, and its height)
    // under what wet paint is left.
    float lift = (1.0f - exp(-SOLVENT_DRY * w)) * (1.0f - oilCoverage(o.oil.w));
    if (dryH > 0.0f || o.base.w < 1.0f) {
        o.base = f4(lerp(o.base.xyz, float3(1.0f), lift), o.base.w + (1.0f - o.base.w) * lift);
        o.dryH = dryH * (1.0f - lift);
    }
    return o;
}

// ---------------------------------------------------------------------------
// Floodfill's print look (CARNET_COMPOSITE_PRINT): how much of the paper
// the marks cover, as flat ink: no light, relief, gloss, damp or dry
// shift. Every medium is drawn in black and printed as one color (the
// layer's color group), so coverage is all a layer keeps. Ink is
// opaque: past a thin wash it covers fully, so its pools, runs and
// feathered edges keep their shapes without the greys between; paint
// does too, whatever its thickness; pencil covers as its graphite does.
// ---------------------------------------------------------------------------
SPL_CONSTANT float PRINT_INK_LO = 0.04f;   // ink darkness (sRGB, on white) that starts to print
SPL_CONSTANT float PRINT_INK_HI = 0.28f;   // and that prints solid

SPL_CONSTANT float PRINT_PAINT_LO = 0.15f; // wet paint's cover (oilCoverage) that starts to print
SPL_CONSTANT float PRINT_PAINT_HI = 0.75f; // and that prints solid

// Wet paint as it prints: flat, covering whole past a thin smear, so how
// thickly it lies never shows as light and dark along a stroke.
SPL_INLINE float printPaint(float volume)
{
    return smoothstep(PRINT_PAINT_LO, PRINT_PAINT_HI, oilCoverage(volume));
}

// How dark a color (linear) reads on white, in sRGB: its darkest channel.
SPL_INLINE float printDarkness(float3 linear)
{
    float3 s = linearToSrgb(clamp(linear, float3(0.0f), float3(1.0f)));
    return 1.0f - min(s.x, min(s.y, s.z));
}

// Ink (optical densities, dry and suspended together) as it prints.
SPL_INLINE float printInk(float3 density)
{
    return smoothstep(PRINT_INK_LO, PRINT_INK_HI, printDarkness(exp(-max(density, float3(0.0f)))));
}

// base: the base layer's rgb; oil: wet paint (rgb = color, a = volume);
// ink: stain and suspended ink together; graphite: surf.x.
SPL_INLINE float printCoverageOf(float3 base, float4 oil, float3 ink, float graphite)
{
    // What is baked into the base (paint dried under fresh paint, a
    // pasted picture), as it reads on white; then wet paint over it, ink
    // over that, and pencil on top.
    float d = printDarkness(base);
    d = mix(d, printDarkness(oil.xyz), printPaint(oil.w));
    d = 1.0f - (1.0f - d) * (1.0f - printInk(ink));
    return saturate(mix(d, 1.0f, graphiteCoverage(graphite)));
}

// A mark folded into another layer keeps the cover it prints with. Ink
// and pencil print solid well before they are black, and wet paint before
// it hides what is under it, so a color mixed as Carnet mixes it prints
// paler than the marks did: a pale line along a paint stroke's edges over
// dark ink, where the brush touched and laid next to nothing. `c` (rgb,
// and in a the share of the paper still showing) made to print as `d`,
// its hue kept.
SPL_INLINE float4 printedAs(float4 c, float d)
{
    float have = srgbToLinear(1.0f - printDarkness(c.xyz));
    float want = srgbToLinear(1.0f - saturate(d));
    if (want == have) return c;
    if (have >= 1.0f) return f4(float3(want), c.w * want);
    // Darkness is the darkest channel's: nearer to white or further from
    // it, so a colored mark darkens to its full color, not to black.
    float k = (1.0f - want) / (1.0f - have);
    float3 rgb = max(float3(1.0f) - (float3(1.0f) - c.xyz) * k, float3(0.0f));
    return f4(rgb, want < have ? c.w * (want / have) : 1.0f - (1.0f - c.w) * k);
}

// Wet paint (rgb = color, a = volume) dried into the base under it.
SPL_INLINE float4 paintDried(float4 base, float4 oil)
{
    float cov = oilCoverage(oil.w);
    return printedAs(f4(lerp(base.xyz, oil.xyz, cov), base.w * (1.0f - cov)),
                     printCoverageOf(base.xyz, oil, float3(0.0f), 0.0f));
}

struct OilSide {
    float3 c;
    float  v;
};

// Paint, ink and pencil that end up under fresh paint are folded into
// both the base and the wet paint color, which leaves what prints
// unchanged at that instant and puts them below the new paint. The base
// keeps how much paper still shows (its alpha) so the paper can change.
struct OilBakeOut {
    float4 base;
    float3 oil;
};

SPL_INLINE OilBakeOut oilBake(float4 base, float3 oilC, float4 inkStain, float g, float3 lead)
{
    float3 inkDens = inkStain.xyz;
    float3 t = exp(-max(inkDens, float3(0.0f)));
    OilBakeOut o;
    float cg = graphiteCoverage(g);
    float3 lc = leadColor(lead);
    float bc = inkBodyCover(inkStain.w);
    float3 under = inkBodyOver(base.xyz * t, inkDens, inkStain.w, bc);
    o.base = printedAs(f4(lerp(under, lc, cg), base.w * luminance(t) * (1.0f - bc) * (1.0f - cg)),
                       printCoverageOf(base.xyz, float4(0.0f), inkDens, g));
    o.oil = printedAs(f4(lerp(inkBodyOver(oilC * t, inkDens, inkStain.w, bc), lc, cg), 0.0f),
                      printCoverageOf(oilC, float4(0.0f), inkDens, g)).xyz;
    return o;
}

// What the brush sees when it lifts paint: the wet paint (already baked
// with any ink above it) plus a little pencil smeared off the surface.
SPL_INLINE OilSide oilCanvasForPickup(float3 bakedOil, float oilV, float graphite, float3 lead)
{
    OilSide s;
    s.c = bakedOil;
    s.v = oilV;
    float gv = max(graphite, 0.0f) * 0.12f;
    if (gv > 0.0f) {
        s.c = kmMix(s.c, s.v, leadColor(lead), gv);
        s.v += gv;
    }
    return s;
}

// How much of the brush's paint is laid across its width: the same all the
// way (Floodfill prints flat ink). Carnet's ridges, paint squeezed out
// thicker along the sides, outlined a stroke as the brush ran dry. The
// belly still lifts a little more.
SPL_INLINE float oilDepositProfile(float2 q)
{
    (void)q;
    return 1.0f;
}

SPL_INLINE float oilPickupProfile(float2 q)
{
    return 1.12f - 0.45f * q.y * q.y;
}

// Canvas side of the exchange.
SPL_INLINE OilSide oilCanvasExchange(float k, float2 q, float pressure, OilSide canvas, OilSide brush)
{
    float dep = k * OIL_DEPOSIT * (0.55f + 0.90f * pressure) * oilDepositProfile(q);
    float pick = k * OIL_PICKUP * oilPickupProfile(q);
    float d = saturate(dep) * brush.v;
    float u = saturate(pick) * canvas.v;
    OilSide o;
    o.v = min(canvas.v - u + d, OIL_VMAX);
    o.c = kmMix(canvas.c, canvas.v - u, brush.c, d);
    return o;
}

// Brush side of the exchange (mirror of the above).
SPL_INLINE OilSide oilBrushExchange(float k, float2 q, float pressure, OilSide canvas, OilSide brush)
{
    float dep = k * OIL_DEPOSIT * (0.55f + 0.90f * pressure) * oilDepositProfile(q);
    float pick = k * OIL_PICKUP * oilPickupProfile(q);
    float d = saturate(dep) * brush.v;
    float u = saturate(pick) * canvas.v;
    OilSide o;
    o.v = brush.v - d + u;
    o.c = kmMix(brush.c, brush.v - d, canvas.c, u);
    return o;
}

// The brush belly keeps pushing clean paint into the contact layer while it
// lasts (`reservoir` 0..1), displacing paint the bristles picked up. The
// contact layer cannot hold more than a little over its loaded volume.
SPL_INLINE OilSide oilRefill(OilSide brush, float3 loadColor, float reservoir, float bristle)
{
    float target = OIL_VTARGET * (0.6f + 0.4f * bristle);
    float r = saturate(reservoir);
    float add = OIL_REFILL * r * (max(target - brush.v, 0.0f) + 0.45f * target);
    OilSide o;
    o.c = kmMix(brush.c, brush.v, loadColor, add);
    o.v = min(brush.v + add, target * 1.25f);
    return o;
}

// ---------------------------------------------------------------------------
// Wet media meeting under a brush
// ---------------------------------------------------------------------------

SPL_CONSTANT float BRUSH_INK_PICKUP  = 0.30f;  // share of touched wet ink lifted per dab
SPL_CONSTANT float BRUSH_INK_RELEASE = 0.22f;  // share of carried ink laid down per dab

struct InkPair {
    float4 canvas;  // (suspended pigment rgb, water)
    float4 brush;
};

// Bristles lift wet ink they touch and release part of what they carry, so
// a paint stroke drags wet ink along with it.
SPL_INLINE InkPair brushInkExchange(float k, float4 canvasInk, float4 brushInk)
{
    float pick = saturate(k * BRUSH_INK_PICKUP);
    float give = saturate(k * BRUSH_INK_RELEASE);
    InkPair o;
    o.canvas = canvasInk * (1.0f - pick) + brushInk * give;
    o.brush = brushInk * (1.0f - give) + canvasInk * pick;
    return o;
}

// Ink brush tip, per brush texel: (pigment, liquid) per unit area, like the
// canvas ink layer, so the brush and canvas sides of an exchange agree.
SPL_CONSTANT float INK_BRUSH_VOL    = 1.5f;   // liquid the tip of a full brush holds
SPL_CONSTANT float INK_BRUSH_MIX    = 0.30f;  // share of the shallower liquid mixed per dab
SPL_CONSTANT float INK_BRUSH_THIRST = 0.30f;  // surface water a part-empty brush soaks up per dab
SPL_CONSTANT float INK_BRUSH_FLUSH  = 0.03f;  // tip liquid replaced from the belly per dab
SPL_CONSTANT float INK_LIFT         = 0.18f;  // settled, still damp pigment a clean wet brush loosens per dab
SPL_CONSTANT float INK_DRAG_PICK    = 0.80f;  // standing wet pigment a clean brush sweeps up per dab
SPL_CONSTANT float INK_DRAG_GIVE    = 0.60f;  // share of swept pigment a wet brush lets go per dab
SPL_CONSTANT float INK_BODY         = 0.35f;  // brush body radius at no pressure, share of R
SPL_CONSTANT float INK_PULL_PICK    = 0.50f;  // share of a standing pool under the belly that clings to the brush per dab
SPL_CONSTANT float INK_PULL_REACH   = 6.0f;   // brush radii over which liquid carried over the tip's fill runs off (1/e)
SPL_CONSTANT float INK_PULL_HOLD    = 3.0f;   // most liquid the brush drags along over its fill, in tip volumes

SPL_INLINE float4 inkBrushLoadTexel(CarnetToolParams T, float reservoir)
{
    float w = INK_BRUSH_VOL * inkLiquid(T) * sqrt(saturate(reservoir));
    return f4(inkLoadConcentration(T) * w, w);
}

// Where a wet brush touches wet ink the two liquids mix: pigment moves from
// the stronger to the weaker. A clean wet brush lifts color and lays it
// further along (blending); a loaded brush in its own wet stroke changes
// little. A brush holding less than its fill also soaks up surface water.
SPL_INLINE InkPair inkBrushMix(float k, float4 canvasInk, float4 brushInk)
{
    float h = max(canvasInk.w, 0.0f);
    float w = max(brushInk.w, 0.0f);
    float3 cc = h > 1e-4f ? max(canvasInk.xyz, float3(0.0f)) / h : float3(0.0f);
    float3 cb = w > 1e-4f ? max(brushInk.xyz, float3(0.0f)) / w : float3(0.0f);
    float e = saturate(k) * INK_BRUSH_MIX * min(h, w);
    float thirst = saturate(1.0f - w / INK_BRUSH_VOL);
    float soak = saturate(k * INK_BRUSH_THIRST * thirst) * h;
    float3 toBrush = e * (cc - cb) + soak * cc;
    InkPair o;
    o.canvas = f4(max(canvasInk.xyz - toBrush, float3(0.0f)), h - soak);
    o.brush = f4(max(brushInk.xyz + toBrush, float3(0.0f)), w + soak);
    return o;
}

// Where the belly of an ink brush sits in standing liquid at canvas point
// x (0..1). Wider than the nib's paper contact: a lightly touching brush
// still trails its hairs through a wet bead.
SPL_INLINE float inkBrushBody(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S)
{
    float p = saturate(d.pressure);
    float r = max(T.radius * (INK_BODY + (1.0f - INK_BODY) * p), 0.8f);
    float2 nib = inkNibCoords(x, d, T, S.resScale, r);
    float q = nib.x * nib.x + nib.y * nib.y;
    return q >= 1.0f ? 0.0f : sqrt(1.0f - q);
}

// Everything an ink brush's tip trades with the canvas in one dab: the
// liquids mix under the nib (inkBrushMix), and where the belly passes
// through standing ink a clean brush sweeps pigment along with it. A wet
// brush lets it go again within a few dabs, so it pushes wet ink ahead of
// it rather than taking it away. An empty, dry brush (no ink, no water)
// keeps what it picks up: it lifts color without smearing it. A loaded
// brush lays its own ink instead.
//
// Floodfill: liquid also clings to whatever is drawn through it. Where the
// belly passes through a standing pool, part of the pool (its water and
// the pigment in it) rides along over what the tip holds, and runs back
// onto the paper as the brush goes on (over INK_PULL_REACH brush radii),
// so a stroke drawn through a wet pool pulls it out along its path, as a
// stick does, thinning as it goes. Only ink that was wet before the
// stroke began clings (`pool`: 1 where the dab is over it, CarnetDab.pad1
// for the exchange), and only what stands deeper than the film the brush
// lays itself (inkOwnFilm): the brush's own film stays where it lays it,
// and a full brush through a full pool floods it rather than pulling it.
// So the drier the brush, the more it pulls, like a stick. `step` is the
// dab's travel in brush radii.
SPL_INLINE InkPair inkBrushWork(float k, float body, float4 canvasInk, float4 brushInk, CarnetToolParams T,
                                float step, float pool)
{
    InkPair o = inkBrushMix(k, canvasInk, brushInk);
    float clean = (1.0f - inkStockShare(T)) * (0.5f + 0.5f * saturate(T.water));
    float standing = smoothstep(INK_HWET, INK_STAND_LO, o.canvas.w);
    // The belly's sweep fades out smoothly at its rim, (1 - q)^2 rather than
    // the hemisphere's sqrt(1 - q): the brush and canvas sides sample the
    // belly on different grids, and a steep rim left a faint ring per dab.
    float b2 = body * body;
    float sweep = 2.0f * b2 * b2;
    float pick = saturate(sweep * INK_DRAG_PICK * clean * standing);
    float give = inkLiquid(T) > 0.0f ? saturate(sweep * INK_DRAG_GIVE * clean) : 0.0f;
    float3 moved = pick * max(o.canvas.xyz, float3(0.0f)) - give * max(o.brush.xyz, float3(0.0f));
    o.canvas = f4(max(o.canvas.xyz - moved, float3(0.0f)), o.canvas.w);
    o.brush = f4(max(o.brush.xyz + moved, float3(0.0f)), o.brush.w);

    // The pull: liquid over the tip's fill is what clings to the brush. An
    // empty, dry brush has no fill: its hairs drink what they touch and
    // keep it (it blots; inkBlot), so nothing clings to run off.
    if (inkLiquid(T) <= 0.0f) return o;
    float full = INK_BRUSH_VOL * inkLiquid(T);
    float over = max(o.brush.w - full, 0.0f);
    float h = max(o.canvas.w, 0.0f);
    float excess = max(h - inkOwnFilm(T), 0.0f);
    float hold = saturate(1.0f - over / (INK_PULL_HOLD * INK_BRUSH_VOL));
    float cling = saturate(sweep * INK_PULL_PICK * smoothstep(INK_STAND_LO, INK_STAND_HI, excess) * saturate(pool) * hold)
                * (h > 1e-4f ? excess / h : 0.0f);
    float runoff = over > 1e-4f && o.brush.w > 1e-4f
                 ? saturate(sweep * (1.0f - exp(-max(step, 0.0f) / INK_PULL_REACH))) * over / o.brush.w : 0.0f;
    float4 up = f4(max(o.canvas.xyz, float3(0.0f)), max(o.canvas.w, 0.0f)) * cling;
    float4 down = f4(max(o.brush.xyz, float3(0.0f)), o.brush.w) * runoff;
    o.canvas = o.canvas - up + down;
    o.brush = o.brush + up - down;
    return o;
}

// The belly keeps flushing the tip with the brush's own ink, pushing out
// what the tip picked up. A clean brush has no ink to flush with: whatever
// it swept up stays in the tip until it is laid down.
// Liquid clinging to the brush over its fill (the pull, inkBrushWork) is
// outside the tip: it runs off onto the paper, not back into the belly.
SPL_INLINE float4 inkBrushFlush(float4 brushInk, CarnetToolParams T, float reservoir)
{
    float f = INK_BRUSH_FLUSH * sqrt(saturate(reservoir)) * inkLiquid(T) * inkStockShare(T);
    float w = max(brushInk.w, 0.0f);
    float over = max(w - INK_BRUSH_VOL * inkLiquid(T), 0.0f);
    float4 clinging = w > 1e-4f ? brushInk * (over / w) : float4(0.0f);
    return lerp(brushInk - clinging, inkBrushLoadTexel(T, reservoir), f) + clinging;
}

// Sponge, per dab: it smears what is still wet as it is dragged. It sweeps
// up wet ink standing under it and lets part of it go further along (the
// water itself it drinks, see inkSponge), and wipes graphite off the paper
// tooth onto itself and onto the paper further on: a smudge. Wet paint it
// picks up and lays down with the paint exchange (oilCanvasExchange), so
// colors it drags through mix.
SPL_CONSTANT float SPONGE_INK_PICK  = 0.21f;  // standing wet pigment swept up per dab, full contact
SPL_CONSTANT float SPONGE_INK_GIVE  = 0.13f;  // share of carried pigment let go per dab
SPL_CONSTANT float SPONGE_LEAD_PICK = 0.095f;  // graphite wiped up per dab, full contact
SPL_CONSTANT float SPONGE_LEAD_GIVE = 0.11f;  // share of carried graphite rubbed back per dab

SPL_INLINE InkPair spongeInkWork(float k, float4 canvasInk, float4 brushInk)
{
    float standing = smoothstep(INK_HWET, INK_STAND_LO, canvasInk.w);
    float pick = saturate(k * SPONGE_INK_PICK * standing);
    float give = saturate(k * SPONGE_INK_GIVE);
    float3 moved = pick * max(canvasInk.xyz, float3(0.0f)) - give * max(brushInk.xyz, float3(0.0f));
    InkPair o;
    o.canvas = f4(max(canvasInk.xyz - moved, float3(0.0f)), canvasInk.w);
    o.brush = f4(max(brushInk.xyz + moved, float3(0.0f)), brushInk.w);
    return o;
}

// Graphite: (optical density rgb of its color, amount), for the paper
// (TEX_LEAD.rgb with TEX_SURF.r) and for the sponge (TEX_BRUSH_LEAD).
struct LeadPair {
    float4 canvas;
    float4 brush;
};

SPL_INLINE LeadPair spongeLeadWork(float k, float4 canvasLead, float4 brushLead)
{
    float g = max(canvasLead.w, 0.0f);
    float b = max(brushLead.w, 0.0f);
    float up = saturate(k * SPONGE_LEAD_PICK) * g;
    float down = saturate(k * SPONGE_LEAD_GIVE) * b;
    LeadPair o;
    float gLeft = g - up, bLeft = b - down;
    o.canvas.w = gLeft + down;
    o.brush.w = bLeft + up;
    // Densities mix by amount, as leadMix does for fresh graphite.
    o.canvas.xyz = o.canvas.w > 1e-6f ? (canvasLead.xyz * gLeft + brushLead.xyz * down) / o.canvas.w
                                      : canvasLead.xyz;
    o.brush.xyz = o.brush.w > 1e-6f ? (brushLead.xyz * bLeft + canvasLead.xyz * up) / o.brush.w
                                    : brushLead.xyz;
    return o;
}

// Pigment that settled into still-damp fibres is loosened again by a
// cleaner, wetter brush, back into the water there, so the brush can push
// it on; once the paper has dried it stays put.
SPL_INLINE float inkLiftShare(float k, float moisture, float water, CarnetToolParams T, CarnetSurfaceParams S)
{
    if (water <= INK_HWET) return 0.0f;
    float clean = (1.0f - inkStockShare(T)) * saturate(T.water);
    return saturate(k * clean * INK_LIFT * saturate(moisture));
}


// Ink pigment worked into wet paint tints it (Beer-Lambert in the paint).
SPL_INLINE float3 inkTint(float3 paint, float volume, float3 pigment)
{
    return paint * exp(-max(pigment, float3(0.0f)) / max(volume, 0.05f) * 0.6f);
}

// ---------------------------------------------------------------------------
// Texel packing helpers (keep the kernels in Kernels.metal and the harness
// identical: they only read texels, call these, and write results)
// ---------------------------------------------------------------------------

// paper = (height, absorb, -, -); surf = (graphite, burnish, dryH, -);
// oil = (rgb, volume); ink = (suspended rgb, water)

SPL_INLINE float2 pencilAccumulate(float g, float burnish, float kSum, float bSum, float cap)
{
    float g2 = cap - max(cap - g, 0.0f) * exp(-kSum);
    float b2 = 1.0f - (1.0f - burnish) * exp(-bSum);
    return f2(max(g, g2), b2);
}

// The pencil turned into an eraser (a double tap on the barrel): the same
// contact as laying graphite (pencilDab, whose exponent is kSum), so its
// mark has the lead's size and grain. It takes from the tops of the tooth
// first and reaches less into the hollows (paperH), and a burnished
// (pressed-in) mark resists. The dents stay (surf.y).
SPL_CONSTANT float PENCIL_ERASE = 1.6f;   // graphite taken per unit of deposit exponent

SPL_INLINE float pencilErase(float g, float burnish, float kSum, float paperH)
{
    float reach = 0.30f + 0.70f * smoothstep(0.30f, 0.62f, paperH);
    return max(g, 0.0f) * exp(-PENCIL_ERASE * max(kSum, 0.0f) * reach * (1.0f - 0.5f * saturate(burnish)));
}

// Heights for lighting, in canvas pixels: a denser canvas has proportionally
// taller relief per pixel, so slopes (and the lit look) stay the same.
SPL_INLINE float heightAt(float4 paper, float4 surf, float4 oil, CarnetSurfaceParams S)
{
    return surfaceHeightPx(paper.x, surf.y, surf.z, oil.w, surf.w, S) * S.resScale;
}

SPL_INLINE float waterSurfaceAt(float4 paper, float4 surf, float4 oil, float4 ink, CarnetSurfaceParams S)
{
    return (inkTerrain(paper.x, surf.z, oil.w, S) + max(ink.w, 0.0f)) * WATER_RELIEF * S.resScale;
}

// Paint covering the pencil's tooth (0..1).
SPL_INLINE float paintCoverAt(float4 surf, float4 oil)
{
    return saturate((oil.w + surf.z) * 4.0f);
}

// ---------------------------------------------------------------------------
// An imported brush (a Procreate brush file, CarnetTipParams), drawn as
// Procreate draws it. Each dab stamps the brush's shape image, sized by
// pressure and turned with the stroke, the Pencil's lean or at random as
// the brush is set. A Moving grain goes into each dab (tipBlendGrain); the
// dab then raises how far the stroke has built up at each pixel, its
// amount (tipAmount): by default a share of what is left, so close dabs
// run up to full, or, for the glazes, to the dab's own level and no
// further. What shows is the stroke's opacity times its amount, after
// wet edges and a Texturized grain, which goes into the whole stroke
// (tipShown). The amount is kept per stroke (TEX_TIP_AMOUNT); what was on
// the paper before the stroke is worked back out from it (tipLay, below,
// with the print), so the ink can be laid as the dabs come. Its ink goes
// into the stain dry, as the marker's does, and denser ink already there
// stays.
//
// The blends, the grain's contrast and brightness, bleed, the amount and
// wet edges are Procreate's own (its dab and stroke shaders); where each
// dab goes, its size, opacity and flow are worked out on its CPU, and are
// fitted to its previews (docs/imported-brushes.md). Wet mixing and burnt
// edges are not drawn.
//
// A dual brush is two brushes drawn along the same stroke, each with its
// own dabs, shape, grain and amount (TEX_TIP_AMOUNT2 the second's); what
// shows is the first's with the second's amount blended in by the brush's
// combine mode (tipShownDual), as Procreate's stroke shader does.
//
// A brush whose shape or grain is one of Procreate's own (the file only
// names it) has no image: the shape is drawn as a round tip and the grain
// as a stand-in, noise of about the paper's scale.
// ---------------------------------------------------------------------------

struct TipFrame {
    float2 c;          // canvas px: the dab's centre, strewn across the stroke
    float2 ax;         // unit: the shape image's x across the canvas
    float2 ay;         // unit: its y
    float r;           // canvas px: half the tip's size
    float2 grainCentre; // moving grain origin, in canvas pixels
    float depth;       // per-stamp grain depth
    float roundness;   // transverse scale, including pressure
    float alpha;       // the dab's opacity
    float transfer;    // its flow
    float bleed;       // its shape and grain go through saturate(bleed * v + bleedOffset)
    float bleedOffset;
};

SPL_INLINE uint tipHash(CarnetDab d)
{
    return hashU(uint(d.seed * 65535.0f) ^ hashU(uint(max(d.travel, 0.0f) * 16.0f) + 0x71U));
}

// The tip's half size at full (canvas px): the tool's, or for a dual
// brush's second, its own share of it.
SPL_INLINE float tipRadius(CarnetToolParams T, CarnetTipParams P)
{
    return T.radius * (P.sizeScale > 0.0f ? P.sizeScale : 1.0f);
}

// How far from a dab's centre (canvas px) its tip can reach: its square at
// full size, turned any way and strewn across the stroke (BrushTip.reach,
// less its margin). Past it there is nothing to work out.
SPL_INLINE float tipReach(CarnetToolParams T, CarnetTipParams P)
{
    return max(tipRadius(T, P), 0.5f) * (1.4143f + 2.0f * max(P.jitter, 0.0f));
}

// A dab's opacity from its pressure channel (after the brush's curves) and
// its speed. Fitted to Procreate's previews (docs/imported-brushes.md):
// opacity goes by the square of the pressure. Above 0, Speed > Opacity
// makes fast strokes fainter; below 0, slow ones.
SPL_INLINE float tipOpacity(float pressure, float speed, CarnetTipParams P)
{
    float amount = saturate(abs(P.opacityPressure));
    float v = max(speed, 0.0f) / max(P.speedFull, 1.0f);
    float slow = 1.0f / (1.0f + v * v * v * v);
    float keep = P.speedOpacity < 0.0f ? 1.0f + P.speedOpacity * slow
                                       : 1.0f - P.speedOpacity * (1.0f - slow);
    if (P.opacityPressure < 0.0f) return mix(1.0f, 1.0f - pressure, amount) * keep;
    // Only the strongest dab at a point shows in a maximum transfer glaze.
    // There speed adds to the pressure itself: a slow wash is nearly full
    // at a light touch. Nothing is added where the Pencil has lifted off.
    if (P.maxTransfer > 0.5f && P.modulated < 0.5f) {
        if (P.speedOpacity > 0.0f) {
            pressure = saturate(pressure + 1.3f * P.speedOpacity * slow * saturate(12.5f * pressure));
            keep = 1.0f;
        }
        return pow(max(pressure, 1e-4f), 2.0f * amount) * keep;
    }
    // A single wet brush's dilution already lightens a light touch.
    bool diluted = P.wetMix > 0.0f && P.dualMode < 0.5f && P.secondPass < 0.5f;
    return mix(1.0f, diluted ? pressure : pressure * pressure, amount) * keep;
}

// A wet Normal pair with moving Multiply grain. The glaze also
// follows the bristles, but only the accumulating tip needs less paint.
SPL_INLINE bool tipWetBristles(CarnetTipParams P)
{
    return P.dynamics >= 5.0f && P.dualMode == CARNET_TIP_NORMAL && P.wetMix > 0.0f
        && P.grainBlend == 1.0f && P.hasGrain > 0.5f && P.grainDepth > 0.0f && P.texturized < 0.5f;
}

SPL_INLINE TipFrame tipFrame(CarnetDab d, CarnetToolParams T, CarnetTipParams P)
{
    TipFrame f;
    float p = saturate(d.pressure);
    float size = mix(1.0f, mix(saturate(P.minSize), 1.0f, p), saturate(P.sizePressure));
    uint h = tipHash(d);
    size *= 1.0f - saturate(P.sizeJitter) * h01(hashU(h + 0x91U));
    f.r = max(tipRadius(T, P) * size, 0.5f);
    // A pattern layer's copy of a dab: its frame is worked out as the dab
    // was made, then turned (and mirrored) whole, so the copies meet.
    bool mirrored = d.pad1 > 0.5f * CARNET_TIP_MIRRORED;
    float turn = mirrored ? d.pad1 - CARNET_TIP_MIRRORED : d.pad1;
    float2 tx = f2(cos(turn), sin(turn));
    float2 ty = mirrored ? f2(tx.y, -tx.x) : f2(-tx.y, tx.x);
    float2 dir = f2(dot(d.dir, tx), dot(d.dir, ty));
    float2 azimuth = f2(dot(d.azimuth, tx), dot(d.azimuth, ty));
    float heading = atan2(dir.y, dir.x);
    // Azimuth: the shape turns with the Pencil's lean a quarter turn on
    // from the stroke's frame, as Procreate lays it (the same hand gives a
    // flat tip across both down and sideways strokes there, as the user's
    // strokes in both apps showed; a tip that follows the stroke lies along
    // it, as Meander's dashes do in its preview).
    float lean = length(azimuth) > 1e-3f ? atan2(azimuth.y, azimuth.x) + 1.5707963f : heading;
    float scatter = saturate(P.scatter);
    if (tipWetBristles(P)) scatter *= 1.0f - 0.5f * P.wetMix;
    float a = P.angle + (P.azimuth > 0.5f ? lean : clamp(P.rotation, -1.0f, 1.0f) * heading)
            + scatter * 3.14159265f * (2.0f * h01(h) - 1.0f);
    f.ax = tx * cos(a) + ty * sin(a);
    f.ay = ty * cos(a) - tx * sin(a);
    float jit = P.jitter * 2.0f * f.r * (2.0f * h01(hashU(h + 0x5bU)) - 1.0f);
    f.c = d.pos + (ty * dir.x - tx * dir.y) * jit;
    f.grainCentre = f.c * saturate(P.grainMovement);
    // Carry grain with the bristles for a short part of the stroke.
    // Refresh by distance, independent of sample rate and tile batches.
    if (P.dynamics >= 2.0f && P.dualMode == CARNET_TIP_NORMAL && P.wetMix > 0.0f) {
        float interval = max(1.0f, 0.5f * tipRadius(T, P));
        float previous = floor(d.travel / interval) * interval;
        f.grainCentre = f.c - d.dir * (previous * (1.0f - 0.75f * P.wetMix));
    }
    bool dynamicTip = P.dynamics > 0.5f;
    if (P.flipJitterX > 0.5f && (h & 1U)) f.ax = -f.ax;
    if (P.flipJitterY > 0.5f && (h & 2U)) f.ay = -f.ay;
    f.depth = P.grainDepth;
    if (dynamicTip) {
        float minimum = min(P.grainDepth, P.depthMinimum);
        float depth = saturate(d.altitude) * (1.0f - P.depthJitter * h01(hashU(h + 0x64U)));
        f.depth = mix(minimum, P.grainDepth, depth);
    }
    float opacity = dynamicTip ? saturate(d.reservoir) : p;
    f.roundness = clamp(P.roundness, 0.05f, 1.0f);
    if (P.dynamics >= 2.0f)
        f.roundness *= max(0.05f, mix(P.roundnessMinimum, 1.0f, opacity));
    float flow = dynamicTip ? saturate(d.dt) : mix(1.0f, p, saturate(P.flowPressure));
    float bleed = dynamicTip ? saturate(d.strokeTime) : p;
    f.alpha = (P.dynamics >= 3.0f ? tipOpacity(opacity, d.speed, P)
               : mix(1.0f, P.opacityPressure < 0.0f ? 1.0f - opacity : opacity, saturate(abs(P.opacityPressure))))
            * (1.0f - saturate(P.opacityJitter) * h01(hashU(h + 0x2dU)));
    // A dual brush's second brush: its opacity goes into each dab (the
    // stroke's, the first's, into what shows).
    if (P.secondPass > 0.5f) f.alpha *= saturate(P.opacity);
    else if (dynamicTip) f.alpha *= saturate(P.dabOpacity);
    // Speed > Opacity in earlier recordings: faster, fainter.
    if (P.dynamics < 3.0f && P.speedOpacity != 0.0f && P.speedFull > 0.0f) {
        float v = max(d.speed, 0.0f) / P.speedFull;
        // A soft knee avoids pinning all fast strokes to minimum opacity.
        f.alpha *= saturate(1.0f - P.speedOpacity * (dynamicTip ? v / (1.0f + v) : saturate(v)));
    }
    if (P.dynamics >= 2.0f) {
        // The modulated Divide pair needs an established mask at first
        // contact. If both tips start empty their pressure terms cancel.
        if (P.dualMode == CARNET_TIP_DIVIDE && P.modulated > 0.5f) {
            if (P.secondPass > 0.5f) {
                float light = (1.0f - opacity) * (1.0f - opacity);
                flow = max(flow, P.flow * (1.0f - saturate(P.opacityPressure)) * light * light);
            } else {
                flow *= 1.0f + opacity;
            }
        }
        // Only the strongest stamp survives maximum transfer. Bring out
        // the subtractive grain at firm pressure without cutting the wash.
        if (P.dualMode == CARNET_TIP_DIFFERENCE && P.secondPass > 0.5f && P.maxTransfer > 0.5f)
            f.alpha = saturate(f.alpha * (0.4f + 4.0f * opacity * opacity));
    }
    if (tipWetBristles(P) && P.secondPass < 0.5f && P.maxTransfer < 0.5f) {
        // Closely spaced bristles revisit the same pixel hundreds of times.
        // Ease in the deposit along the imported opacity curve, leaving the
        // glaze visible even when the Pencil barely touches the paper.
        float deposit = 0.15f * smoothstep(0.21f, 0.36f, opacity);
        flow *= mix(1.0f, deposit, saturate(2.0f * P.wetMix));
    }
    if (P.dynamics >= 5.0f && P.dualMode == CARNET_TIP_DODGE && P.hasGrain > 0.5f
        && P.texturized < 0.5f && P.grainDepth > 0.0f) {
        // Colour Dodge magnifies even small deposits in the grain's gaps.
        // Deep Linear Burn and Hard Mix grains need those gaps to stay open.
        bool secondary = P.secondPass > 0.5f;
        if (P.grainBlend == (secondary ? 20.0f : 8.0f)) {
            float depth = saturate(min(P.depthMinimum, P.grainDepth));
            f.depth = mix(f.depth, 1.0f, depth * smoothstep(0.0f, 0.155f, p));
            float fast = smoothstep(0.6f, 1.1f, d.speed / max(P.speedFull, 1.0f));
            float reduction = secondary ? 0.65f : mix(0.15f, 0.85f, fast);
            flow *= 1.0f - saturate(P.speedOpacity) * reduction * smoothstep(0.0f, 0.8f, depth);
        }
    }
    f.transfer = saturate(saturate(P.flow) * flow);
    // Bleed: light pressure lets only what is dense enough through, past
    // a floor that rises as the pressure falls; the more bleed, the harder
    // the edge, so a full-bleed brush lays crisp, solid stamps. (Procreate
    // works out bleed and bleedOffset on its CPU; this rule was fitted to
    // the previews of 131 bleed brushes.)
    float bleedAmount = saturate(P.bleedPressure);
    float edge = max(1.0f - bleedAmount, 0.05f), above = bleedAmount * (1.0f - bleed);
    f.bleed = 1.0f / edge;
    f.bleedOffset = -above / edge;
    return f;
}

// Where canvas point x falls on the shape image (xy, 0..1 each way), and
// z 1 inside the tip's square, 0 outside it.
SPL_INLINE float3 tipLocal(float2 x, TipFrame f, CarnetTipParams P)
{
    float2 rel = x - f.c;
    float u = dot(rel, f.ax) / f.r;
    float v = dot(rel, f.ay) / (f.r * f.roundness);
    if (abs(u) > 1.0f || abs(v) > 1.0f) return float3(0.0f);
    if (P.flipX > 0.5f) u = -u;
    if (P.flipY > 0.5f) v = -v;
    float3 o;
    o.x = 0.5f + 0.5f * u;
    o.y = 0.5f + 0.5f * v;
    o.z = 1.0f;
    return o;
}

// Texturized grain stays on the page. Moving grain uses the origin
// computed for this stamp in tipFrame, including any wet carry.
SPL_INLINE float2 tipGrainUV(float2 x, TipFrame f, CarnetTipParams P)
{
    float2 g = P.texturized > 0.5f ? x : x - f.grainCentre;
    float2 tile = max(P.grainSize, f2(1.0f, 1.0f)) * max(P.grainScale, 0.01f);
    return f2(g.x / tile.x, g.y / tile.y) + P.grainOffset;
}

// Approximate wet pickup on unpainted paper: some grain follows the
// tip and some remains in the sheet. The stationary tap keeps pigment
// variation across the length of fast strokes.
SPL_INLINE float2 tipPaperUV(float2 x, CarnetTipParams P)
{
    float2 tile = max(P.grainSize, f2(1.0f, 1.0f)) * max(P.grainScale, 0.01f);
    return f2(x.x / tile.x, x.y / tile.y) + P.grainOffset;
}

SPL_INLINE float tipWetGrain(float moving, float paper, CarnetTipParams P)
{
    if (P.dynamics >= 2.0f) {
        float fixedShare = tipWetBristles(P) ? 0.32f : 0.18f;
        return mix(moving, saturate(0.5f + 2.5f * (paper - 0.5f)), fixedShare * P.wetMix);
    }
    return mix(moving, paper, 0.75f * P.wetMix);
}

// The mip levels to sample the images at, so that an image much larger
// than it is drawn (they run to 2048 px, stamped a few dozen across) is
// averaged down rather than picked at: a canvas pixel to a texel.
SPL_INLINE float tipShapeLevel(TipFrame f, CarnetTipParams P)
{
    float across = max(max(P.shapeSize.x, P.shapeSize.y), 1.0f);
    return max(log2(across / max(2.0f * f.r, 1.0f)), 0.0f);
}

// A Moving grain is sampled at full size, as Procreate does: averaged
// down, a fine grain turns flat grey, and blends such as Linear Burn,
// which only let its light through, then take nearly all of it (the
// close dabs smooth what it picks at). A Texturized grain, sampled once
// where each pixel lies, is averaged down.
SPL_INLINE float tipGrainLevel(CarnetTipParams P)
{
    return P.texturized > 0.5f ? max(-log2(max(P.grainScale, 0.01f)), 0.0f) : 0.0f;
}

// The stand-in grain (no image): paper-scale specks, about half light and
// half dark, with soft edges between, 0..1.
SPL_INLINE float tipStandInGrain(float2 x, TipFrame f, CarnetTipParams P, float res)
{
    float move = P.texturized > 0.5f ? 0.0f : saturate(P.grainMovement);
    float2 g = x - move * f.c;
    float k = 1.0f / max(3.0f * res, 0.5f);
    return smoothstep(-0.18f, 0.18f, fbm(g * k, 3, 0x6a1U));
}

// Procreate's blend of b into a, one channel (its blend modes by the
// brush file's numbers: 0 Normal, 1 Multiply, 2 Screen, 3 Add, 4 Lighten,
// 5 Exclusion, 6 Difference, 7 Subtract, 8 Linear Burn, 9 Colour Dodge,
// 10 Colour Burn, 11 Overlay, 12 Hard Light, 17 Soft Light, 19 Darken,
// 20 Hard Mix, 21 Vivid Light, 22 Linear Light, 23 Pin Light, 26 Divide).
// The colour-only modes leave a as it is.
SPL_INLINE float tipVivid(float a, float b)
{
    float burn = 1.0f - saturate((1.0f - a) / max(2.0f * b, 6.1e-5f));
    float dodge = saturate(a / max(1.0f - 2.0f * (b - 0.5f), 6.1e-5f));
    return saturate(b < 0.5f ? burn : dodge);
}

SPL_INLINE float tipBlendChannel(int mode, float a, float b)
{
    switch (mode) {
    case 0:  return (1.0f - b) * a + b;
    case 1:  return saturate(a * b);
    case 2:  return saturate(1.0f - (1.0f - a) * (1.0f - b));
    case 3:  return saturate(a + b);
    case 4:  return saturate(max(a, b));
    case 5:  return saturate(a + b - 2.0f * a * b);
    case 6:  return saturate(abs(b - a));
    case 7:  return saturate(a - b);
    case 8:  return saturate(a + b - 1.0f);
    case 9:  return saturate(a / max(1.0f - b, 6.1e-5f));
    case 10: return 1.0f - saturate((1.0f - a) / max(b, 6.1e-5f));
    case 11: return saturate(a < 0.5f ? 2.0f * a * b : 1.0f - 2.0f * (1.0f - a) * (1.0f - b));
    case 12: return saturate(b < 0.5f ? 2.0f * a * b : 1.0f - 2.0f * (1.0f - a) * (1.0f - b));
    case 17: {
        float c = 0.5f * a + 0.25f;
        return saturate(b < 0.5f ? 2.0f * b * c : 1.0f - 2.0f * (1.0f - b) * (1.0f - c));
    }
    case 19: case 34: return saturate(min(a, b));
    case 20: return tipVivid(a, b) >= 0.5f ? 1.0f : 0.0f;
    case 21: return tipVivid(a, b);
    case 22: return saturate(b < 0.5f ? a - 1.0f + 2.0f * b : a + 2.0f * (b - 0.5f));
    case 23: return saturate(b < 0.5f ? min(a, 2.0f * b) : max(a, 2.0f * (b - 0.5f)));
    case 26: return saturate(a / max(b, 6.1e-5f));
    default: return saturate(a);
    }
}

// The grain g (0..1, white letting paint through) into a value s, as
// Procreate does it: the grain's contrast and brightness first, then the
// blend, by depth. 27 Height and 28 Linear Height, grain-only modes, push
// the grain up through s (depth the height) instead.
SPL_INLINE float tipBlendGrain(int mode, float s, float g, float depth, float contrast, float brightness)
{
    float G = saturate((contrast + 1.0f) * (g - 0.5f) + brightness + 0.5f);
    if (mode == 27) return saturate(s * 12.0f * depth - G);
    if (mode == 28) {
        float t = s * 12.0f * depth;
        return saturate(max(t * (1.0f - G), saturate(t - G)));
    }
    return mix(s, tipBlendChannel(mode, s, G), saturate(depth));
}

// One dab at a pixel, 0..1: the shape there (`shape`, the image sampled
// at tipLocal; ignored for a round tip), with a Moving grain (`grain`, the
// image sampled at tipGrainUV; ignored without one) blended in, through
// the dab's bleed, at its opacity.
SPL_INLINE float tipDab(float2 x, TipFrame f, CarnetTipParams P, float shape, float grain, float res)
{
    float s;
    if (P.hasShape > 0.5f) {
        s = P.shapeInvert > 0.5f ? 1.0f - shape : shape;
    } else {
        float2 rel = x - f.c;
        float u = dot(rel, f.ax);
        float v = dot(rel, f.ay) / clamp(P.roundness, 0.05f, 1.0f);
        float rho = sqrt(u * u + v * v);
        float edge = max(mix(0.5f, 0.02f, saturate(P.hardness)) * f.r, max(res, 0.75f));
        s = saturate((f.r - rho) / edge);
    }
    if (s <= 0.0f) return 0.0f;
    if (P.texturized < 0.5f && P.grainDepth > 0.0f) {
        float g = P.hasGrain > 0.5f ? grain : tipStandInGrain(x, f, P, res);
        if (P.grainInvert > 0.5f && P.hasGrain > 0.5f) g = 1.0f - g;
        // Wet bristles pick up the raw canvas relief before brightness
        // clips the Multiply grain. Reuse the same sample for both.
        if (tipWetBristles(P) && P.secondPass < 0.5f && P.maxTransfer < 0.5f)
            s *= mix(1.0f, g, saturate(1.7f * P.wetMix * P.grainDepth));
        s = tipBlendGrain(int(P.grainBlend), s, g, f.depth, P.grainContrast, P.grainBrightness);
    }
    return saturate(f.bleed * s + f.bleedOffset) * f.alpha;
}

// The stroke's amount at a pixel after one more dab (`a`, tipDab, with
// flow `t`). By default each dab covers its share of what is left, so the
// amount runs up to full under close dabs; modulated, the share also goes
// by what is left. A glaze (maxTransfer) raises it to the dab's own level
// and no further: a * t, or modulated, that share of the way to t.
SPL_INLINE float tipAmount(float A, float a, float t, CarnetTipParams P)
{
    if (P.maxTransfer > 0.5f) {
        float v = P.modulated > 0.5f ? mix(A, t, a) : a * t;
        return max(A, v);
    }
    float d = (P.modulated > 0.5f ? a * (1.0f - A) : a) * t;
    return max(A, d + (1.0f - d) * A);
}

// How much of the stroke shows where its amount is A (and, for a dual
// brush, its second brush's is B), before its opacity: wet edges hold the
// middle back from the edges, a Texturized grain (`grain`, sampled where
// the pixel lies on the paper) goes in, and then the second brush, by the
// combine mode (P.dualMode - 1, a blend as the grain's, the first's value
// under the second's amount). Neither the grain nor the second brush adds
// paint where the first has none, except in Normal, where the second
// brush is laid over the first as a stroke of its own. A brush with an
// alpha threshold shows solid wherever that passes it, and nowhere else.
SPL_INLINE float tipShownDual(float A, float B, float grain, CarnetTipParams P)
{
    bool dual = P.dualMode > 0.5f;
    if (A <= 0.0f && (!dual || B <= 0.0f)) return 0.0f;
    float shown = 0.0f;
    if (A > 0.0f) {
        float k = 4.5f * A;
        shown = mix(A, 1.0f - abs(sin(k) / k), saturate(P.wetEdges));
    }
    if (P.texturized > 0.5f && P.grainDepth > 0.0f && shown > 0.0f) {
        float g = P.grainInvert > 0.5f && P.hasGrain > 0.5f ? 1.0f - grain : grain;
        shown = tipBlendGrain(int(P.grainBlend), shown, g, P.grainDepth, P.grainContrast, P.grainBrightness);
    }
    int mode = int(P.dualMode + 0.5f) - 1;
    if (dual) shown = tipBlendChannel(mode, shown, saturate(B));
    if (!dual || mode != 0) {
        float more = saturate(shown - A);
        shown = more > 0.0f ? A + min(1.0f, 63.75f * A) * more : shown;
    }
    // Alpha threshold: past it the stroke is solid, short of it nothing.
    if (P.alphaThreshold >= 0.0f) shown = shown > P.alphaThreshold ? 1.0f : 0.0f;
    return shown;
}

SPL_INLINE float tipShown(float A, float grain, CarnetTipParams P)
{
    return tipShownDual(A, 0.0f, grain, P);
}

// The packed amount (TEX_TIP_AMOUNT): this stroke's, or none.
SPL_INLINE float tipAmountOf(uint packed, CarnetTipParams P)
{
    return (packed >> 16) == uint(P.serial) ? float(packed & 0xffffU) / 65535.0f : 0.0f;
}

SPL_INLINE uint tipPackAmount(float A, CarnetTipParams P)
{
    return (uint(P.serial) << 16) | uint(round(saturate(A) * 65535.0f));
}

// The inverted imported brush: its tip takes the marks it covers (`cover`,
// a dab, tipDab, at the stroke's opacity), by how far it moved (a first
// touch as a whole tip's breadth), as the marker's nib does.
SPL_CONSTANT float INVERT_TIP = 5.0f;

SPL_INLINE float tipEraseKeep(float cover, CarnetDab d, TipFrame f)
{
    if (cover <= 0.0f) return 1.0f;
    float travel = d.ds > 0.0f ? min(d.ds / (2.0f * f.r), 1.0f) : (d.travel <= 0.0f ? 1.0f : 0.0f);
    float dwell = 3.0f * max(d.dt, 0.0f);
    return exp(-INVERT_TIP * cover * (travel + dwell));
}

// ---------------------------------------------------------------------------
// The inverted tool (a double tap on the Pencil's barrel): the tool as it
// is set, its size, pressure, grain, hairs, bristles, nib or sponge face,
// takes away instead of laying down. Where it bears it takes every kind of
// mark alike: graphite and coloured lead, wet and dried ink and marker ink,
// wet paint and dried paint (with what was baked under it). The paper and
// the dents pressed into it stay. Each dab gives the share of what is
// there that it leaves (`keep`, 0..1); the shares multiply, so the result
// does not depend on how the dabs are batched.
// ---------------------------------------------------------------------------

SPL_CONSTANT float INVERT_MARKER = 6.0f;   // marks taken per nib's breadth of travel at full cover
SPL_CONSTANT float INVERT_OIL    = 3.0f;   // per unit of bristle contact and travel
SPL_CONSTANT float INVERT_SPONGE = 3.5f;   // per unit of face contact and travel

// Share left at canvas point x by one dab of the inverted tool. `paperH`
// is the paper's height there, `burnish` the pencil's dents, `cover` how
// much paint fills the tooth (paintCoverAt) and `paint` its volume (wet
// plus dried).
SPL_INLINE float invertKeep(float2 x, CarnetDab d, CarnetToolParams T, CarnetSurfaceParams S,
                            float paperH, float burnish, float cover, float paint)
{
    float p = saturate(d.pressure);
    if (T.kind == CARNET_TOOL_PENCIL) {
        // The lead's own contact, as the pencil eraser (pencilErase).
        PencilOut o = pencilDab(x, d, T, paperH, burnish, cover, S);
        if (o.k <= 0.0f) return 1.0f;
        float reach = 0.30f + 0.70f * smoothstep(0.30f, 0.62f, paperH);
        return exp(-PENCIL_ERASE * o.k * reach * (1.0f - 0.5f * saturate(burnish)));
    }
    if (T.kind == CARNET_TOOL_INK) {
        // The ink brush's nib and hairs, as the brush eraser.
        return inkEraseKeep(x, d, T, S);
    }
    if (T.kind == CARNET_TOOL_MARKER) {
        // The felt's print, streaks and frayed ends: each sweep of the nib
        // takes by its cover and how far it moved, a first touch as a
        // whole sweep (a dot), a nib held still a little more each moment.
        float c = markerCover(x, d, T, S.resScale);
        if (c <= 0.0f) return 1.0f;
        float2 h = markerHalf(T.radius, d.pressure);
        float travel = d.ds > 0.0f ? min(d.ds / (2.0f * h.y), 1.0f) : (d.travel <= 0.0f ? 1.0f : 0.0f);
        float dwell = 4.0f * max(d.dt, 0.0f);
        return exp(-INVERT_MARKER * c * (travel + dwell));
    }
    if (T.kind == CARNET_TOOL_OIL) {
        // The filbert's bristles, biting first on the tops of the tooth at
        // a light touch, as the brush paints (oilContact, a brush half full).
        float R = max(T.radius, 1.0f);
        float2 uv = oilLocal(x, d, R);
        if (abs(uv.x) >= 1.0f || abs(uv.y) >= 1.0f) return 1.0f;
        float k = oilContact(uv, d, T, paperH, paint, 0.5f, S);
        if (k <= 0.0f) return 1.0f;
        float travel = min(d.ds / (R * oilFootprint(p)), 1.0f);
        float dwell = 1.5f * max(d.dt, 0.0f);
        return exp(-INVERT_OIL * k * (0.35f + 0.65f * p) * (travel + dwell));
    }
    // The sponge: its face, holes and outline, as it bears.
    float k = spongeContact(x, d, T, S);
    if (k <= 0.0f) return 1.0f;
    float travel = min(d.ds / max(inkSpongeRadius(p, T), 1.0f), 1.0f);
    float dwell = 2.0f * max(d.dt, 0.0f);
    return exp(-INVERT_SPONGE * k * (travel + dwell));
}

struct InvertOut {
    float4 base;
    float4 surf;
    float4 oil;
    float4 stain;
    float4 ink;
};

// Every mark at a pixel, `keep` of it left: graphite (surf.x), dried paint
// (its height, surf.z, and what the base holds over the paper), wet paint
// (oil.w), the stain (dried and marker ink) and wet ink with its water.
// Wet paint is soft and thick (its cover hardly changes until little is
// left), so it comes away faster: keep to the fourth power, as the solvent
// lifts wet paint several times faster than dried. The dents (surf.y), the
// paint's relief setting (surf.w) and the lead's and wet paint's colours
// stay, so what is left looks as it did, thinner.
SPL_CONSTANT float INVERT_WET_PAINT = 4.0f;

SPL_INLINE InvertOut invertTake(float keep, float4 base, float4 surf, float4 oil, float4 stain, float4 ink)
{
    InvertOut o;
    float k = saturate(keep);
    float take = 1.0f - k;
    o.base = f4(lerp(base.xyz, float3(1.0f), take), base.w + (1.0f - base.w) * take);
    o.surf = f4(max(surf.x, 0.0f) * k, surf.y, max(surf.z, 0.0f) * k, surf.w);
    o.oil = f4(oil.xyz, max(oil.w, 0.0f) * pow(k, INVERT_WET_PAINT));
    o.stain = stain * k;
    o.ink = ink * k;
    return o;
}

// Whether a pixel holds anything the inverted tool could take.
SPL_INLINE bool invertHasMarks(float4 base, float4 surf, float4 oil, float4 stain, float4 ink)
{
    return surf.x > 0.0f || surf.z > 0.0f || oil.w > 0.0f || base.w < 1.0f
        || stain.x + stain.y + stain.z + stain.w > 0.0f || ink.w > 0.0f || ink.x + ink.y + ink.z > 0.0f;
}

// Initial paint on a freshly loaded brush texel (uv in -1..1 brush space).
SPL_INLINE float4 oilBrushLoadTexel(float2 uv, CarnetToolParams T, float seed)
{
    float b = oilBristles(uv, T.bristles, seed, 1.0f, 0.0f);
    float v = OIL_VTARGET * T.load * (0.6f + 0.4f * b);
    return f4(T.color.xyz, v);
}

// ---------------------------------------------------------------------------
// Composite: everything above, lit.
// ---------------------------------------------------------------------------

struct CompositeIn {
    float4 base;    // rgb = result on white paper, a = paper showing through
    float3 paper;   // bare paper reflectance (white for a transparent export)
    float3 oilC;
    float  oilV;
    float  dryH;
    float  graphite;
    float  burnish;
    float3 lead;    // pencil color density
    float3 stain;
    float  body;    // scattering (light) ink laid here, stain.w
    float3 susp;
    float  water;
    float  moist;
    float  paperH;
    // surfaceHeightPx at the four neighbours (left, right, up, down)
    float  hl; float hr; float hu; float hd;
    // water surface (px) at the centre and the four neighbours
    float  wc; float wl; float wr; float wu; float wd;
};

// Lit linear color (rgb) and how much of the paper is hidden (a).
SPL_INLINE float4 composite(CompositeIn c, CarnetSurfaceParams S, float3 L)
{
    // Pigments, bottom to top.
    float3 col = c.base.xyz + (c.paper - float3(1.0f)) * c.base.w;
    float cov = oilCoverage(c.oilV);
    col = lerp(col, c.oilC, cov);
    float wetness = saturate(c.water * 3.0f);
    float3 susp = c.susp;
    float body = c.body;
    // Pigment still in suspension reads darker than when dry ("dry shift").
    col *= exp(-(c.stain + susp * 1.25f));
    // Light ink covers what it lies on (white ink on dark paper).
    float bc = inkBodyCover(body);
    col = inkBodyOver(col, c.stain + susp, body, bc);
    // Damp paper and wet ink look deeper.
    col *= 1.0f - 0.10f * c.moist * (1.0f - cov) - 0.06f * wetness;
    float cg = graphiteCoverage(c.graphite);
    col = lerp(col, leadColor(c.lead), cg);

    // Relief lighting from paper grain and paint. Paint relief is lit more
    // gently than the paper grain so impasto reads without hard shadows.
    float paint = saturate((c.oilV + c.dryH) * 2.5f);
    float3 N = normalize(f3(-(c.hr - c.hl) * 0.5f, -(c.hd - c.hu) * 0.5f, 1.0f));
    float diff = dot(N, L) / L.z;
    float shade = clamp(1.0f + (diff - 1.0f) * mix(0.85f, 0.50f, paint), mix(0.45f, 0.70f, paint),
                        mix(1.6f, 1.25f, paint));
    col *= shade;

    float3 H = normalize(L + f3(0.0f, 0.0f, 1.0f));
    // Wet paint gloss.
    float paintSpec = pow(max(dot(N, H), 0.0f), 40.0f) * 0.24f * saturate(c.oilV * 4.0f);
    // Burnished graphite sheen.
    float gSpec = pow(max(dot(N, H), 0.0f), 24.0f) * 0.020f * cg * c.burnish * leadSheen(c.lead);
    float3 spec = float3(paintSpec + gSpec);

    // Water film: glossy highlight where the film curves, plus a faint
    // sky reflection over the whole wet area.
    if (c.water > 0.0f) {
        float3 Nw = normalize(f3(-(c.wr - c.wl) * 0.5f, -(c.wd - c.wu) * 0.5f, 1.0f));
        // Highlight only where the film curves towards the light: subtract
        // what a flat film would reflect, or wide washes turn milky.
        float ws = max(pow(max(dot(Nw, H), 0.0f), 24.0f) - pow(H.z, 24.0f), 0.0f) * 0.75f;
        float rim = saturate(length(f2(c.wr - c.wl, c.wd - c.wu)) * 0.6f);
        // The bead is raised: light it a little, not just its highlight.
        float wdiff = clamp(dot(Nw, L) / L.z, 0.5f, 1.4f);
        col *= 1.0f + (wdiff - 1.0f) * 0.35f * wetness;
        spec += float3((ws + 0.04f * rim) * wetness);
    }
    float hidden = 1.0f - c.base.w * (1.0f - cov) * (1.0f - cg) * (1.0f - bc);
    return f4(col + spec, hidden);
}

// The marker's ink (markerDensity) for a pixel its nib covers `m` of: thin
// enough that printInk gives back m, so its streaks and edges print as
// they cover; a pixel covered whole gets the ink's full density.
SPL_INLINE float3 markerPrintDensity(float3 full, float m)
{
    if (m >= 0.999f) return full;
    if (m <= 0.0f) return float3(0.0f);
    // smoothstep's inverse: t = 1/2 - sin(asin(1 - 2m) / 3).
    float y = 1.0f - 2.0f * m;
    float t = 0.5f - sin(atan2(y, sqrt(max(1.0f - y * y, 0.0f))) / 3.0f);
    float dark = mix(PRINT_INK_LO, PRINT_INK_HI, t);
    float d = -log(max(srgbToLinear(1.0f - dark), 1e-4f));
    float top = max(full.x, max(full.y, full.z));
    return full * min(d / max(top, 1e-4f), 1.0f);
}

// An imported brush's stroke over a pixel inked to `m` (printInk) as it
// shows more (or, as wet edges hold its middle back, less): from covering
// `was` (the stroke's opacity times tipShown, before these dabs) to `now`.
// What was printed before the stroke is worked back out, so the result is
// the same however the dabs come. The ink is the marker's
// (markerPrintDensity), so it prints as it covers (tipPrint).
SPL_INLINE float tipLay(float m, float was, float now)
{
    if (now == was) return m;
    float ratio = (1.0f - saturate(now)) / (1.0f - min(was, 0.999f));
    return saturate(1.0f - (1.0f - saturate(m)) * ratio);
}

// The stain after tipLay took the print from `m` to `laid`, of colour
// density `colour` (markerDensity): where the stroke's own ink is what
// shows, it goes to the new print, lighter too; where denser ink was there
// before, that stays.
SPL_INLINE float3 tipPrint(float3 stain, float3 colour, float m, float laid)
{
    float3 before = markerPrintDensity(colour, m), after = markerPrintDensity(colour, laid);
    return f3(stain.x <= before.x + 1e-3f ? after.x : max(stain.x, after.x),
              stain.y <= before.y + 1e-3f ? after.y : max(stain.y, after.y),
              stain.z <= before.z + 1e-3f ? after.z : max(stain.z, after.z));
}

// ---------------------------------------------------------------------------
// Floodfill: pattern layers (PatternRepeat.swift). The tile is `rect`
// (canvas pixels: x, y, width, height, whole pixels); params.x is how it
// repeats (CARNET_REPEAT_*), y the radial copies, zw the middle they turn
// about. Points are in canvas pixels, a pixel's middle at +0.5.
// ---------------------------------------------------------------------------

// The point of the tile that shows at p: the grid, brick, half drop and
// mirror (PatternTiling.source in PatternRepeat.swift).
SPL_INLINE float2 patternSource(float2 p, float4 rect, float4 params)
{
    float w = max(rect.z, 1.0f), h = max(rect.w, 1.0f);
    float qx = p.x - rect.x, qy = p.y - rect.y;
    int mode = int(params.x);
    if (mode == CARNET_REPEAT_BRICK) qx -= floor(qy / h) * floor(w * 0.5f);
    else if (mode == CARNET_REPEAT_DROP) qy -= floor(qx / w) * floor(h * 0.5f);
    if (mode == CARNET_REPEAT_MIRROR) {
        qx -= 2.0f * w * floor(qx / (2.0f * w));
        qy -= 2.0f * h * floor(qy / (2.0f * h));
        if (qx >= w) qx = 2.0f * w - qx;
        if (qy >= h) qy = 2.0f * h - qy;
    } else {
        qx -= w * floor(qx / w);
        qy -= h * floor(qy / h);
    }
    return f2(rect.x + qx, rect.y + qy);
}

// Radial: the point that copy k (turned k / count of a full turn about
// params.zw) shows at p. Copy k shows there only if it is in the tile.
SPL_INLINE float2 patternTurnBack(float2 p, float4 params, int k)
{
    float a = -6.2831853f * float(k) / max(params.y, 1.0f);
    float co = cos(a), si = sin(a);
    float dx = p.x - params.z, dy = p.y - params.w;
    return f2(params.z + co * dx - si * dy, params.w + si * dx + co * dy);
}

SPL_INLINE bool patternInside(float2 p, float4 rect)
{
    return p.x >= rect.x && p.y >= rect.y && p.x < rect.x + rect.z && p.y < rect.y + rect.w;
}

SPL_INLINE float printCoverage(CompositeIn c)
{
    return printCoverageOf(c.base.xyz, f4(c.oilC, c.oilV), c.stain + c.susp, c.graphite);
}


// ---------------------------------------------------------------------------
// Pieces: marks lifted with the scissors, or a pasted image, floating over
// the canvas until they are placed (moved, turned and scaled).
//
// A piece is kept so that zero means empty, so it can be sampled between
// pixels and past its edges: the base as the paint over black (base rgb
// less the paper showing through) and how much it hides the paper; the
// pencil, ink and relief layers as on the canvas; the pencil's soluble
// share in the lead's alpha. Everything is already multiplied by the
// outline (antialiased), so a pixel half inside the outline is half there.
// ---------------------------------------------------------------------------

struct Piece {
    float4 base;    // rgb = paint on black, a = how much it hides the paper
    float4 surf;    // as the canvas's surf
    float4 stain;   // as the canvas's stain
    float4 lead;    // rgb = pencil color density, a = soluble share
    float4 oil;     // wet paint, still workable: rgb = color x volume, a = volume
};

// The piece's share of one canvas pixel: `inside` is the outline's
// coverage there.
SPL_INLINE Piece pieceLift(float4 base, float4 surf, float4 stain, float4 lead, float soluble, float4 oil,
                           float inside)
{
    Piece p;
    float m = saturate(inside);
    p.base = f4(base.xyz - float3(base.w), 1.0f - base.w) * m;
    p.surf = surf * m;
    p.stain = stain * m;
    p.lead = f4(lead.xyz, soluble) * m;
    float v = max(oil.w, 0.0f);
    p.oil = f4(oil.xyz * v, v) * m;
    return p;
}

// The color of the piece's wet paint.
SPL_INLINE float3 pieceOilColor(Piece p)
{
    return p.oil.w > 1e-6f ? max(p.oil.xyz, float3(0.0f)) / p.oil.w : float3(0.0f);
}

// A pasted image's pixel (sRGB, premultiplied alpha) as a piece's base:
// printed on the paper, like opaque paint where it is opaque.
SPL_INLINE float4 pieceImageBase(float4 rgba)
{
    float a = saturate(rgba.w);
    if (a <= 0.0f) return float4(0.0f);
    float3 linear = srgbToLinear(clamp(rgba.xyz / a, float3(0.0f), float3(1.0f)));
    return f4(linear * a, a);
}

// Ink and pencil folded into a base, as when fresh paint covers them
// (oilBake with no paint): the result on white paper, and the paper
// still showing through. What prints is unchanged.
SPL_INLINE float4 foldedBase(float4 base, float4 stain, float graphite, float3 lead)
{
    float3 t = exp(-max(stain.xyz, float3(0.0f)));
    float cg = graphiteCoverage(graphite);
    float3 lc = leadColor(lead);
    float bc = inkBodyCover(stain.w);
    float3 under = inkBodyOver(base.xyz * t, stain.xyz, stain.w, bc);
    return printedAs(f4(lerp(under, lc, cg), base.w * luminance(t) * (1.0f - bc) * (1.0f - cg)),
                     printCoverageOf(base.xyz, float4(0.0f), stain.xyz, graphite));
}

// The piece folded the same way, as paint over black (rgb) and the share
// of what is under it that still shows (a): over a background b it reads
// rgb + a * b. Used for the preview and where it lands on other marks.
// pieceLookDry leaves its wet paint out; pieceLook lays the wet paint
// over the base and under the ink and pencil, as the canvas shows them.
SPL_INLINE float4 pieceLookWith(Piece p, bool withOil)
{
    float w = 1.0f - saturate(p.base.w);
    float4 b = f4(p.base.xyz + float3(w), w);
    if (withOil && p.oil.w > 1e-6f) b = paintDried(b, f4(pieceOilColor(p), p.oil.w));
    float4 f = foldedBase(b, p.stain, p.surf.x, p.lead.xyz);
    return f4(f.xyz - float3(f.w), f.w);
}

SPL_INLINE float4 pieceLook(Piece p)
{
    return pieceLookWith(p, true);
}

SPL_INLINE float4 pieceLookDry(Piece p)
{
    return pieceLookWith(p, false);
}

// The piece as it will print (see printCoverage): how much of the paper
// it covers where it lands. Its values are already multiplied by the
// outline, so its edge fades out.
SPL_INLINE float printPieceCoverage(Piece p)
{
    float d = printDarkness(p.base.xyz + float3(1.0f - saturate(p.base.w)));
    if (p.oil.w > 1e-6f) d = mix(d, printDarkness(pieceOilColor(p)), printPaint(p.oil.w));
    d = 1.0f - (1.0f - d) * (1.0f - printInk(p.stain.xyz));
    return saturate(mix(d, 1.0f, graphiteCoverage(p.surf.x)));
}

// The piece's wet paint color with its ink and pencil (which lie over
// the paint) folded in, as oilBake folds them: for where they can no
// longer lie over it as layers of their own.
SPL_INLINE float3 pieceOilFolded(Piece p)
{
    float3 t = exp(-max(p.stain.xyz, float3(0.0f)));
    float bc = inkBodyCover(p.stain.w);
    float3 c = inkBodyOver(pieceOilColor(p) * t, p.stain.xyz, p.stain.w, bc);
    return printedAs(f4(lerp(c, leadColor(p.lead.xyz), graphiteCoverage(p.surf.x)), 0.0f),
                     printCoverageOf(pieceOilColor(p), float4(0.0f), p.stain.xyz, p.surf.x)).xyz;
}

// How much of the paper the piece hides: what counts as marks when the
// scissors lift it (wet paint included).
SPL_INLINE float pieceHides(Piece p)
{
    return 1.0f - pieceLook(p).w;
}

// Nothing but (at most) wet paint.
SPL_INLINE bool pieceDryIsEmpty(Piece p)
{
    return p.base.w < 1e-4f && p.surf.x < 1e-4f && p.surf.z < 1e-4f &&
           max(p.stain.x, max(p.stain.y, max(p.stain.z, p.stain.w))) < 1e-4f;
}

SPL_INLINE bool pieceIsEmpty(Piece p)
{
    return pieceDryIsEmpty(p) && p.oil.w < 1e-5f;
}

// The canvas at one pixel, the layers a piece touches.
struct PieceCanvas {
    float4 base;
    float4 surf;
    float4 stain;
    float4 lead;
    float  soluble;
    float4 oil;     // as the canvas's oil: rgb = color, a = volume
};

// Places a piece on a canvas pixel. Where the paper is bare, the piece's
// layers are laid as they were, so moved pencil stays pencil and ink
// stays ink. Over other marks, both are folded into the base (the
// composite is unchanged where the piece is clear) and the piece covers
// them as far as it hides the paper.
//
// The piece's wet paint stays wet: it mixes into the wet paint where it
// lands. Where the piece also holds dry marks, the wet paint under them
// dries first (as Dry), so they lie on it, and the piece's own wet paint
// goes on top of them.
SPL_INLINE PieceCanvas piecePlace(PieceCanvas c, Piece p)
{
    if (pieceIsEmpty(p)) return c;
    PieceCanvas o = c;
    float3 oilC = pieceOilColor(p);
    if (!pieceDryIsEmpty(p)) {
        if (c.oil.w > 0.0f) {
            c.base = paintDried(c.base, c.oil);
            c.surf = f4(c.surf.x, c.surf.y, c.surf.z + c.oil.w, c.surf.w);
            c.oil = float4(0.0f);
        }
        bool bare = c.base.w > 0.9999f && c.surf.x < 1e-5f && c.surf.z < 1e-5f &&
                    max(c.stain.x, max(c.stain.y, max(c.stain.z, c.stain.w))) < 1e-5f;
        if (bare) {
            float w = 1.0f - saturate(p.base.w);
            o.base = f4(p.base.xyz + float3(w), w);
            o.surf = p.surf;
            o.stain = p.stain;
            o.lead = f4(p.lead.xyz, 0.0f);
            o.soluble = saturate(p.lead.w);
        } else {
            float4 look = pieceLookDry(p);
            float4 under = foldedBase(c.base, c.stain, c.surf.x, c.lead.xyz);
            o.base = f4(look.xyz + under.xyz * look.w, under.w * look.w);
            o.surf = f4(0.0f, 0.0f, c.surf.z * look.w + p.surf.z, c.surf.w * look.w + p.surf.w);
            o.stain = float4(0.0f);
            o.lead = float4(0.0f);
            o.soluble = 0.0f;
            // Its ink and pencil no longer lie over its paint as layers.
            oilC = pieceOilFolded(p);
        }
        o.oil = c.oil;
    }
    if (p.oil.w > 1e-6f) {
        float v = max(o.oil.w, 0.0f);
        o.oil = f4(v > 0.0f ? kmMix(o.oil.xyz, v, oilC, p.oil.w) : oilC, v + p.oil.w);
    }
    return o;
}

// ---------------------------------------------------------------------------
// A floating piece's color and repeats (the transform tools)
// ---------------------------------------------------------------------------

// A grid of copies, columns grid.x...grid.z and rows grid.y...grid.w,
// copy (i, j) laid i * stepX + j * stepY piece pixels from the piece
// (copy 0, 0 is the piece itself; copy k's pixel q - shift(k) is at the
// piece's pixel q), each perhaps a little off that place (see
// CarnetPieceWarp). The copies may overlap: each is placed in turn, row
// by row, later ones over earlier ones.
struct PieceCopies {
    int2 lo;    // first column and row
    int2 hi;    // last (inclusive; below lo: none)
};

// The copies that may hold piece point q, `margin` piece pixels taken
// in each way (for sampling between pixels, and for copies' offsets off
// the grid). Just copy 0, 0 when the grid is the piece alone.
SPL_INLINE PieceCopies pieceCopiesAt(float2 q, float2 size, float2 stepX, float2 stepY, int4 grid, float margin)
{
    PieceCopies c;
    if (grid.x >= grid.z && grid.y >= grid.w) {
        c.lo = i2(0, 0);
        c.hi = i2(0, 0);
        return c;
    }
    // Copy (i, j) may hold q when i * stepX + j * stepY lies in the box
    // [q - size - margin, q + margin]: the box's corners taken back to
    // grid steps give the columns and rows to look at.
    float det = stepX.x * stepY.y - stepX.y * stepY.x;
    if (abs(det) < 1e-3f * max(length(stepX) * length(stepY), 1e-6f)) {
        // The steps (nearly) in a line: every copy.
        c.lo = grid.xy;
        c.hi = grid.zw;
        return c;
    }
    float2 lo = q - size - float2(margin), hi = q + float2(margin);
    float2 ix = f2(stepY.y, -stepY.x) / det;   // (i, j) = (dot(p, ix), dot(p, iy))
    float2 iy = f2(-stepX.y, stepX.x) / det;
    float2 a = f2(dot(lo, ix), dot(lo, iy));
    float2 b = f2(dot(f2(hi.x, lo.y), ix), dot(f2(hi.x, lo.y), iy));
    float2 d = f2(dot(f2(lo.x, hi.y), ix), dot(f2(lo.x, hi.y), iy));
    float2 e = f2(dot(hi, ix), dot(hi, iy));
    float2 mn = min(min(a, b), min(d, e)), mx = max(max(a, b), max(d, e));
    c.lo = i2(max(grid.x, int(ceil(mn.x - 1e-4f))), max(grid.y, int(ceil(mn.y - 1e-4f))));
    c.hi = i2(min(grid.z, int(floor(mx.x + 1e-4f))), min(grid.w, int(floor(mx.y + 1e-4f))));
    return c;
}

// Where copy (kx, ky) lies from the piece (piece pixels): its place on
// the grid, plus `offset` (its warp, or zero).
SPL_INLINE float2 pieceCopyShift(int kx, int ky, float2 stepX, float2 stepY, float2 offset)
{
    return stepX * float(kx) + stepY * float(ky) + offset;
}

// Copy (kx, ky)'s offset's index in CarnetPieceWarp.
SPL_INLINE int pieceCopyIndex(int kx, int ky, int4 grid)
{
    return (ky - grid.y) * (grid.z - grid.x + 1) + (kx - grid.x);
}

// Copies turned, sized and tinted at random (Rotate, Scale and Tint in
// the copies' panel): each copy, the piece among them, keeps a turn of
// its own, any angle, a size up to `scale` (a share, at most
// PIECE_JITTER_SCALE_MAX) larger or smaller, and one of the tints chosen,
// picked from its column, row and the grid's seed. `jitter` is seed * 4 +
// flags (1: turned, 2: sized; 0: as laid). pieceCopyJitter gives (cos,
// sin) of the turn and the size. PieceGrid.copyJitter in
// StrokeDocument.swift works them out the same way, bit for bit up to
// the last float rounding.
SPL_CONSTANT float PIECE_JITTER_SCALE_MAX = 0.9f;

SPL_INLINE uint pieceJitterHash(uint h)
{
    h ^= h >> 16;
    h *= 0x7feb352dU;
    h ^= h >> 15;
    h *= 0x846ca68bU;
    h ^= h >> 16;
    return h;
}

// Copy (kx, ky)'s own hash of the grid's seed.
SPL_INLINE uint pieceCopyHash(int kx, int ky, float jitter)
{
    int code = int(jitter + 0.5f);
    uint seed = uint(code >> 2);
    return pieceJitterHash((uint(kx) * 0x8da6b343U) ^ (uint(ky) * 0xd8163841U) ^ (seed * 0xcb1ab31fU));
}

SPL_INLINE float3 pieceCopyJitter(int kx, int ky, float jitter, float scale)
{
    int flags = int(jitter + 0.5f) & 3;
    if (flags == 0) return f3(1.0f, 0.0f, 1.0f);
    uint h = pieceCopyHash(kx, ky, jitter);
    float a = (flags & 1) != 0 ? float(h & 0xFFFFU) * (6.2831853f / 65536.0f) : 0.0f;
    uint h2 = pieceJitterHash(h ^ 0x9e3779b9U);
    float k = clamp(scale, 0.0f, PIECE_JITTER_SCALE_MAX);
    float s = (flags & 2) != 0 ? 1.0f + k * (float(h2 & 0xFFFFU) * (2.0f / 65535.0f) - 1.0f) : 1.0f;
    return f3(cos(a), sin(a), s);
}

// Which of `count` tints copy (kx, ky) takes (-1: none chosen).
SPL_INLINE int pieceCopyTint(int kx, int ky, float jitter, int count)
{
    if (count <= 0) return -1;
    uint h3 = pieceJitterHash(pieceCopyHash(kx, ky, jitter) ^ 0x85ebca6bU);
    return min(int(((h3 & 0xFFFFU) * uint(count)) >> 16), count - 1);
}

// A point of a copy (piece pixels from its own top left, as if laid
// plain) taken back through the copy's turn and size (`j`, from
// pieceCopyJitter) about `pivot` (piece pixels): the piece pixel shown
// there.
SPL_INLINE float2 pieceCopyLocal(float2 q, float2 pivot, float3 j)
{
    float2 v = q - pivot;
    return f2(j.x * v.x + j.y * v.y, -j.y * v.x + j.x * v.y) / j.z + pivot;
}

// An sRGB color turned round the color wheel by `turns` (YIQ, so its
// lightness stays).
SPL_INLINE float3 hueShifted(float3 s, float turns)
{
    // Positive turns go red to yellow to green.
    float a = -turns * 6.2831853f;
    float c = cos(a), sn = sin(a);
    float y = dot(s, f3(0.299f, 0.587f, 0.114f));
    float i = dot(s, f3(0.596f, -0.274f, -0.322f));
    float q = dot(s, f3(0.211f, -0.523f, 0.312f));
    float i2 = i * c - q * sn, q2 = i * sn + q * c;
    float3 o = f3(y + 0.956f * i2 + 0.621f * q2, y - 0.272f * i2 - 0.647f * q2, y - 1.106f * i2 + 1.703f * q2);
    return clamp(o, float3(0.0f), float3(1.0f));
}

// An sRGB color tinted: its darks stay dark, its lights light, and its
// middle tones take tint.rgb (sRGB), as far as tint.w.
SPL_INLINE float3 tinted(float3 s, float4 tint)
{
    float l = saturate(dot(s, f3(0.299f, 0.587f, 0.114f)));
    float3 t = l < 0.5f ? tint.xyz * (2.0f * l) : lerp(tint.xyz, float3(1.0f), 2.0f * l - 1.0f);
    return lerp(s, t, saturate(tint.w));
}

// The piece with its color turned (`hue`, turns) and tinted (`tint`):
// how it looks on white paper is recolored, and how much of what is
// under it shows stays, so its pencil and ink are folded into its paint
// (as pieceLookDry sees them); its wet paint is recolored too and stays
// wet. Unchanged when neither is set.
SPL_INLINE Piece pieceAdjusted(Piece p, float hue, float4 tint)
{
    if (abs(hue) < 1e-4f && tint.w < 1e-4f) return p;
    if (pieceIsEmpty(p)) return p;
    float4 look = pieceLookDry(p);
    float w = saturate(look.w);
    float3 onWhite = clamp(look.xyz + float3(w), float3(0.0f), float3(1.0f));
    float3 s = tinted(hueShifted(linearToSrgb(onWhite), hue), tint);
    Piece o;
    o.base = f4(srgbToLinear(s) - float3(w), 1.0f - w);
    o.surf = f4(0.0f, 0.0f, p.surf.z, p.surf.w);
    o.stain = float4(0.0f);
    o.lead = f4(0.0f, 0.0f, 0.0f, p.lead.w);
    // Its wet paint is recolored the same way and stays wet.
    o.oil = p.oil;
    if (p.oil.w > 1e-6f) {
        float3 c = clamp(pieceOilFolded(p), float3(0.0f), float3(1.0f));
        float3 so = tinted(hueShifted(linearToSrgb(c), hue), tint);
        o.oil = f4(srgbToLinear(so) * p.oil.w, p.oil.w);
    }
    return o;
}

// ---------------------------------------------------------------------------
// Tearing (k_tear): a floating piece torn by hand along the tool's path
// ---------------------------------------------------------------------------

// Value noise, 0...1.
SPL_INLINE float tearNoise(float2 p, uint seed)
{
    float2 i = floor(p);
    float2 f = p - i;
    int ix = int(i.x);
    int iy = int(i.y);
    float a = h01(hash2i(ix, iy, seed));
    float b = h01(hash2i(ix + 1, iy, seed));
    float c = h01(hash2i(ix, iy + 1, seed));
    float d = h01(hash2i(ix + 1, iy + 1, seed));
    float2 u = f * f * (3.0f - 2.0f * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Value noise at a few sizes, -1...1.
SPL_INLINE float tearFbm(float2 p, uint seed, int octaves)
{
    float sum = 0.0f;
    float amp = 0.5f;
    float total = 0.0f;
    for (int o = 0; o < octaves; ++o) {
        sum += amp * tearNoise(p, seed + uint(o));
        total += amp;
        amp *= 0.55f;
        p = p * 2.03f;
    }
    return sum / total * 2.0f - 1.0f;
}

// Loose fibres for a torn edge: thin strands every way, fixed to the
// paper (so every stretch of a pull agrees where they are), 0...1.
SPL_INLINE float tearFibres(float2 p)
{
    const float cell = 7.0f;
    float2 c = floor(p / cell);
    float acc = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int cx = int(c.x) + dx;
            int cy = int(c.y) + dy;
            for (int k = 0; k < 3; ++k) {
                uint h = hash2i(cx, cy, 61U + uint(k) * 7919U);
                float2 ctr = (f2(float(cx), float(cy)) + h2(h)) * cell;
                float ang = h01(hashU(h + 1U)) * 3.14159265f;
                float2 dir = f2(cos(ang), sin(ang));
                float halfLen = cell * (0.3f + 0.5f * h01(hashU(h + 2U)));
                float width = 0.15f + 0.3f * h01(hashU(h + 3U));
                float2 rel = p - ctr;
                float t = clamp(dot(rel, dir), -halfLen, halfLen);
                float d = length(rel - dir * t);
                float taper = 1.0f - 0.6f * smoothstep(halfLen * 0.4f, halfLen, abs(t));
                float v = (1.0f - smoothstep(width, width + 0.7f, d)) * taper;
                acc = max(acc, v);
            }
        }
    }
    return acc;
}

// How much of the piece is left at tear point q (tear units) after the
// stretch of a pull from a to b (xy and the tool's radius): 1 out of
// reach. Inside the radius the piece is gone. The torn line wanders,
// wobbles and frays (noise fixed to the paper, so the same place always
// tears the same way). Fibres pulled out of the paper stand past it in a
// fringe, longer in places; behind it a band where the paper split in
// two shows thinner, wide in places and gone in others.
SPL_INLINE float tearLeft(float2 q, float3 a, float3 b)
{
    float2 pa = f2(a.x, a.y);
    float2 ab = f2(b.x - a.x, b.y - a.y);
    float l2 = dot(ab, ab);
    float t = l2 > 1e-6f ? clamp(dot(q - pa, ab) / l2, 0.0f, 1.0f) : 0.0f;
    float d = length(q - (pa + ab * t));
    float r = a.z + (b.z - a.z) * t;
    float fringe = 3.0f + 0.4f * r;
    if (!(r > 0.0f) || d > r * 1.9f + fringe + 4.0f) return 1.0f;
    float edge = r * (1.0f + 0.42f * tearFbm(q / 55.0f, 11u, 3)) + 0.22f * r * tearFbm(q / 9.0f, 17u, 3)
               + 1.0f * tearFbm(q / 2.2f, 23u, 2);
    float e = d - edge;                  // past the torn line: > 0 kept, < 0 torn away
    float fibre = tearFibres(q);
    // The fringe: as long as `fringe` in places, short in others.
    float reach = fringe * (0.15f + 0.85f * smoothstep(0.3f, 0.75f, tearNoise(q / 6.0f, 43u)));
    float hairs = fibre * (1.0f - smoothstep(0.0f, reach, max(-e, 0.0f))) * 0.9f;
    // The torn line itself, roughened by the fibres.
    float body = smoothstep(-0.4f, 0.9f, e + (fibre - 0.3f) * 1.5f);
    // The split band behind it: the paper thinner, but where fibres hold.
    float band = r * 0.45f * max(tearFbm(q / 30.0f, 53u, 3) + 0.3f, 0.0f) + 1.2f;
    float split = 1.0f - smoothstep(0.0f, band, e);
    float thin = 1.0f - split * 0.5f * (1.0f - fibre);
    return clamp(max(body * thin, hairs), 0.0f, 1.0f);
}

// ---------------------------------------------------------------------------
// Rubber stamps (k_stamp)
// ---------------------------------------------------------------------------
// Floodfill prints a stamp clean: the rubber's shape laid flat at full
// strength, as a layer for a screen. Carnet's print (ink missing in the
// paper's hollows, the pad's clouds, a tilted press, grit) read as noise
// there, so none of it is kept.

// face: the rubber over the pixel (0..1, averaged over it). What share of
// the pixel the ink covers: the rubber where it stands, its edge kept
// smooth over a pixel, grey in the picture rounded to rubber or none.
SPL_INLINE float stampCover(float face)
{
    return smoothstep(0.2f, 0.8f, face);
}

} // namespace carnet

#endif // CARNET_CORE_H

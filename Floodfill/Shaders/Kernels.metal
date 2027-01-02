// Kernels.metal
//
// GPU entry points. Each kernel only gathers texels, calls the shared
// physics in CarnetCore.h and writes results back; /harness/engine.cpp
// mirrors every kernel on the CPU so the physics can be verified off-device.
//
// Vectors are built with carnet::f2/f3/f4 rather than float4(a, b, c, d) so
// that this file also passes the strict C++ syntax check in
// /harness/mock_metal (see harness/README.md).

#include <metal_stdlib>
#include "CarnetTypes.h"
#include "CarnetCore.h"

using namespace metal;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

static inline bool insideCanvas(int2 p, constant CarnetUniforms& U)
{
    return p.x >= 0 && p.y >= 0 && p.x < U.canvasSize.x && p.y < U.canvasSize.y;
}

static inline int2 clampToCanvas(int2 p, constant CarnetUniforms& U)
{
    return carnet::i2(clamp(p.x, 0, U.canvasSize.x - 1), clamp(p.y, 0, U.canvasSize.y - 1));
}

static inline int2 tilePixel(uint packed, uint2 tid)
{
    int tx = int(packed & 0x7FFFu);
    int ty = int((packed >> 16) & 0x7FFFu);
    return carnet::i2(tx * CARNET_TILE_SIZE + int(tid.x), ty * CARNET_TILE_SIZE + int(tid.y));
}

static inline uint tileIndexOf(int2 p, constant CarnetUniforms& U)
{
    int tilesX = (U.canvasSize.x + CARNET_TILE_SIZE - 1) / CARNET_TILE_SIZE;
    return uint((p.y / CARNET_TILE_SIZE) * tilesX + p.x / CARNET_TILE_SIZE);
}

// Coarse ink field at a fine pixel centre, bilinear (normalised coordinates).
static inline float4 coarseAt(texture2d<float, access::sample> field, int2 p, constant CarnetUniforms& U)
{
    constexpr sampler bilinear(filter::linear, address::clamp_to_edge);
    float2 uv = (carnet::toF2(p) + 0.5f) / (float(CARNET_INK_COARSE) * carnet::toF2(carnet::i2(U.coarseW, U.coarseH)));
    return field.sample(bilinear, uv);
}

// Per-pixel random stream for unbiased half-float rounding.
static inline uint ditherSeed(int2 p, constant CarnetUniforms& U)
{
    return carnet::hash2i(p.x, p.y, uint(U.seed * 16777216.0f));
}

// ---------------------------------------------------------------------------
// Generate the paper. The other layers are independent of it, so the
// surface can change under existing work. Dispatched over the whole canvas.
// ---------------------------------------------------------------------------
kernel void k_paperInit(constant CarnetUniforms& U          [[buffer(BUF_UNIFORMS)]],
                        texture2d<float, access::write> paper  [[texture(TEX_PAPER)]],
                        uint2 gid [[thread_position_in_grid]])
{
    int2 p = carnet::toI2(gid);
    if (!insideCanvas(p, U)) return;
    // Paper is generated in sheet coordinates, so a cropped or rescaled
    // canvas shows the same fibres and sizing at the same physical size.
    float2 x = carnet::toF2(p) + 0.5f + U.paperOrigin;
    carnet::PaperSample s = carnet::paperSample(U.surfaceKind, x, U.pxPerMM);
    // The settings' pattern opacity.
    s.line *= 1.0f - saturate(U.patternFade);
    paper.write(carnet::f4(s.height, s.absorb, s.shade, s.line), gid);
}

// New canvas: clear every layer above the paper. Whole canvas.
kernel void k_canvasClear(constant CarnetUniforms& U          [[buffer(BUF_UNIFORMS)]],
                          texture2d<float, access::write> base   [[texture(TEX_BASE)]],
                          texture2d<float, access::write> surf   [[texture(TEX_SURF)]],
                          texture2d<float, access::write> oil    [[texture(TEX_OIL)]],
                          texture2d<float, access::write> inkA   [[texture(TEX_INK)]],
                          texture2d<float, access::write> inkB   [[texture(TEX_INK_NEXT)]],
                          texture2d<float, access::write> stain  [[texture(TEX_STAIN)]],
                          texture2d<float, access::write> lead   [[texture(TEX_LEAD)]],
                          texture2d<float, access::write> soluble [[texture(TEX_SOLUBLE)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (!insideCanvas(carnet::toI2(gid), U)) return;
    float4 zero = float4(0.0f);
    soluble.write(zero, gid);
    base.write(float4(1.0f), gid);
    surf.write(zero, gid);
    oil.write(zero, gid);
    inkA.write(zero, gid);
    inkB.write(zero, gid);
    stain.write(zero, gid);
    lead.write(zero, gid);
}

// ---------------------------------------------------------------------------
// Coarse ink grid: paper means and sizing. Dispatched over the coarse grid
// after k_paperInit.
// ---------------------------------------------------------------------------
kernel void k_coarsePaper(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                          texture2d<float, access::read> paper      [[texture(TEX_PAPER)]],
                          texture2d<float, access::write> cpaper    [[texture(TEX_CPAPER)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (int(gid.x) >= U.coarseW || int(gid.y) >= U.coarseH) return;
    float2 sum = float2(0.0f);
    float n = 0.0f;
    for (int j = 0; j < CARNET_INK_COARSE; ++j) {
        for (int i = 0; i < CARNET_INK_COARSE; ++i) {
            int2 q = carnet::toI2(gid) * CARNET_INK_COARSE + carnet::i2(i, j);
            if (!insideCanvas(q, U)) continue;
            sum += paper.read(carnet::toU2(q)).xy;
            n += 1.0f;
        }
    }
    float2 centre = (carnet::toF2(gid) + 0.5f) * float(CARNET_INK_COARSE) + U.paperOrigin;
    float sizing = carnet::paperSizing(U.surfaceKind, centre, U.pxPerMM);
    cpaper.write(carnet::f4(sum / max(n, 1.0f), sizing, 0.0f), gid);
}

// New canvas or Dry: empty the coarse fields (fibre moisture and flow).
kernel void k_coarseClear(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                          texture2d<float, access::write> cwater    [[texture(TEX_CWATER)]],
                          texture2d<float, access::write> field     [[texture(TEX_CFIELD)]],
                          texture2d<float, access::write> fieldNext [[texture(TEX_CFIELD_NEXT)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (int(gid.x) >= U.coarseW || int(gid.y) >= U.coarseH) return;
    float4 zero = float4(0.0f);
    cwater.write(zero, gid);
    field.write(zero, gid);
    fieldNext.write(zero, gid);
}

// ---------------------------------------------------------------------------
// Graphite: one threadgroup per touched tile. Each tile carries a bit
// mask selecting the dabs whose contact bounds overlap that tile.
// ---------------------------------------------------------------------------
kernel void k_pencil(constant CarnetUniforms& U               [[buffer(BUF_UNIFORMS)]],
                     device const CarnetDab* dabs              [[buffer(BUF_DABS)]],
                     device const uint2* bins                 [[buffer(BUF_TILES)]],
                     texture2d<float, access::read> paper     [[texture(TEX_PAPER)]],
                     texture2d<float, access::read> oil       [[texture(TEX_OIL)]],
                     texture2d<float, access::read_write> surf [[texture(TEX_SURF)]],
                     texture2d<float, access::read_write> lead [[texture(TEX_LEAD)]],
                     texture2d<float, access::read_write> soluble [[texture(TEX_SOLUBLE)]],
                     uint2 tg [[threadgroup_position_in_grid]],
                     uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 bin = bins[tg.x];
    int2 p = tilePixel(bin.x, tid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    float2 x = carnet::toF2(p) + 0.5f;

    float4 sf = surf.read(c);
    float4 pa = paper.read(c);
    float4 ol = oil.read(c);
    float cover = carnet::paintCoverAt(sf, ol);

    float kSum = 0.0f;
    float bSum = 0.0f;
    for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
        CarnetDab d = dabs[ctz(mask)];
        carnet::PencilOut o = carnet::pencilDab(x, d, U.tool, pa.x, sf.y, cover, U.surface);
        kSum += o.k;
        bSum += o.burnish;
    }
    if (U.tool.erase > 0.5f) {
        // The eraser end: takes graphite in the lead's own grain.
        if (kSum <= 0.0f || sf.x <= 0.0f) return;
        surf.write(carnet::f4(carnet::pencilErase(sf.x, sf.y, kSum, pa.x), sf.y, sf.z, sf.w), c);
        return;
    }
    if (kSum <= 0.0f && bSum <= 0.0f) return;
    float2 gb = carnet::pencilAccumulate(sf.x, sf.y, kSum, bSum, carnet::pencilCap(U.tool));
    surf.write(carnet::f4(gb.x, gb.y, sf.z, sf.w), c);
    float added = gb.x - max(sf.x, 0.0f);
    if (added > 0.0f) {
        float3 d = carnet::leadMix(lead.read(c).xyz, sf.x, carnet::leadDensity(U.tool.color.xyz), added);
        lead.write(carnet::f4(d, 0.0f), c);
        // Water-soluble leads (tool.water = 1) mark their share as soluble;
        // ordinary ones dilute what is there.
        float old = soluble.read(c).x;
        float mixed = carnet::solubleMix(old, sf.x, added, U.tool.water > 0.5f ? 1.0f : 0.0f);
        if (mixed != old) soluble.write(float4(mixed), c);
    }
}

// ---------------------------------------------------------------------------
// Floodfill's marker: one threadgroup per touched tile, as k_pencil. The
// nib's cover over the tile's dabs, laid into the stain as dry ink; where
// ink is already as dense, nothing changes (a flat line).
// ---------------------------------------------------------------------------
kernel void k_marker(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                     device const CarnetDab* dabs               [[buffer(BUF_DABS)]],
                     device const uint2* bins                  [[buffer(BUF_TILES)]],
                     texture2d<float, access::read_write> stain [[texture(TEX_STAIN)]],
                     uint2 tg [[threadgroup_position_in_grid]],
                     uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 bin = bins[tg.x];
    int2 p = tilePixel(bin.x, tid);
    if (!insideCanvas(p, U)) return;
    float2 x = carnet::toF2(p) + 0.5f;
    float m = 0.0f;
    for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
        m = max(m, carnet::markerCover(x, dabs[ctz(mask)], U.tool, U.surface.resScale));
    }
    if (m <= 0.0f) return;
    uint2 c = carnet::toU2(p);
    float4 st = stain.read(c);
    float3 od = carnet::markerPrintDensity(carnet::markerDensity(U.tool.color.xyz), m);
    if (od.x <= st.x && od.y <= st.y && od.z <= st.z) return;
    stain.write(carnet::roundHalf(carnet::f4(max(st.xyz, od), st.w)), c);
}

// ---------------------------------------------------------------------------
// An imported brush: one threadgroup per touched tile, as k_marker. Each
// dab raises the stroke's amount at the pixel (carnet::tipDab,
// carnet::tipAmount, kept in TEX_TIP_AMOUNT across batches), and the stain
// prints the stroke as it now shows (carnet::tipShownDual, carnet::tipLay,
// carnet::tipPrint), its ink dry. A dual brush's second brush's dabs come
// in a pass of their own (secondPass), raising its amount (TEX_TIP_AMOUNT2)
// with its own settings and images (BUF_TIP2, TEX_TIP_SHAPE2,
// TEX_TIP_GRAIN2); both passes show the two amounts combined.
// ---------------------------------------------------------------------------
constexpr sampler tipInside(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler tipTiled(filter::linear, mip_filter::linear, address::repeat);

// One dab at x (carnet::tipDab), the brush's images sampled (no image: the
// round tip or the stand-in grain).
static float tipDabValue(float2 x, carnet::TipFrame f, float shapeLevel, constant CarnetUniforms& U,
                         constant CarnetTipParams& P, texture2d<float, access::sample> shape,
                         texture2d<float, access::sample> grain)
{
    CarnetTipParams tp = P;
    float3 l = carnet::tipLocal(x, f, tp);
    if (l.z <= 0.0f) return 0.0f;
    float s = tp.hasShape > 0.5f ? shape.sample(tipInside, l.xy, level(shapeLevel)).x : 1.0f;
    // tipDab rejects an empty shape before mixing in grain. Avoid the
    // texture fetch as well, particularly for sparse, inverted stamps.
    if (tp.hasShape > 0.5f && (tp.shapeInvert > 0.5f ? s >= 1.0f : s <= 0.0f)) return 0.0f;
    float g = tp.hasGrain > 0.5f && tp.texturized < 0.5f
        ? grain.sample(tipTiled, carnet::tipGrainUV(x, f, tp), level(carnet::tipGrainLevel(tp))).x : 0.5f;
    if ((tp.dynamics < 2.0f || tp.dualMode == CARNET_TIP_NORMAL) && tp.wetMix > 0.0f && tp.hasGrain > 0.5f && tp.texturized < 0.5f && tp.grainMovement > 0.0f) {
        float paper = grain.sample(tipTiled, carnet::tipPaperUV(x, tp), level(0.0f)).x;
        g = carnet::tipWetGrain(g, paper, tp);
    }
    return carnet::tipDab(x, f, tp, s, g, U.surface.resScale);
}

kernel void k_tip(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                  device const CarnetDab* dabs               [[buffer(BUF_DABS)]],
                  device const uint2* bins                  [[buffer(BUF_TILES)]],
                  constant CarnetTipParams& P               [[buffer(BUF_TIP)]],
                  constant CarnetTipParams& P2              [[buffer(BUF_TIP2)]],
                  texture2d<float, access::read_write> stain [[texture(TEX_STAIN)]],
                  texture2d<float, access::sample> shape    [[texture(TEX_TIP_SHAPE)]],
                  texture2d<float, access::sample> grain    [[texture(TEX_TIP_GRAIN)]],
                  texture2d<uint, access::read_write> amount [[texture(TEX_TIP_AMOUNT)]],
                  texture2d<float, access::sample> shape2   [[texture(TEX_TIP_SHAPE2)]],
                  texture2d<float, access::sample> grain2   [[texture(TEX_TIP_GRAIN2)]],
                  texture2d<uint, access::read_write> amount2 [[texture(TEX_TIP_AMOUNT2)]],
                  texture2d<float, access::read_write> original [[texture(TEX_TIP_BASE)]],
                  uint2 tg [[threadgroup_position_in_grid]],
                  uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 bin = bins[tg.x];
    CarnetTipParams tp = P;
    bool dual = tp.dualMode > 0.5f, second = dual && tp.secondPass > 0.5f;
    // Every pixel in the tile sees the same stamp transforms. One lane
    // per set bit prepares the angle, pressure response and mip level.
    // Even the lanes outside a partial edge tile must reach the barrier.
    threadgroup carnet::TipFrame frames[32];
    threadgroup float levels[32];
    uint lane = tid.y * CARNET_TILE_SIZE + tid.x;
    if (lane < 32u && (bin.y & (1u << lane)) != 0u) {
        CarnetTipParams brush = second ? P2 : P;
        carnet::TipFrame frame = carnet::tipFrame(dabs[lane], U.tool, brush);
        frames[lane] = frame;
        levels[lane] = carnet::tipShapeLevel(frame, brush);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    int2 p = tilePixel(bin.x, tid);
    if (!insideCanvas(p, U)) return;
    float2 x = carnet::toF2(p) + 0.5f;
    uint2 c = carnet::toU2(p);
    // One serial guards both amounts. In a dual stroke the upper
    // half of the second texture holds pigment separately from coverage.
    uint packed = amount.read(c).x;
    uint packed2 = dual ? amount2.read(c).x : 0u;
    float first = carnet::tipAmountOf(packed, tp);
    bool fresh = (packed >> 16) != uint(tp.serial);
    float other = dual && !fresh ? float(packed2 & 65535u) / 65535.0f : 0.0f;
    bool wetMask = tp.dynamics >= 2.0f && tp.dualMode > CARNET_TIP_NORMAL && tp.wetMix > 0.0f;
    float strength = wetMask && !fresh ? float(packed2 >> 16) / 65535.0f : 1.0f;
    float oldStrength = strength;
    float was = second ? other : first, now = was;
    carnet::TipFrame f;
    if (second) {
        CarnetTipParams tp2 = P2;
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            if (now >= 1.0f) break;
            uint i = ctz(mask);
            f = frames[i];
            float a = tipDabValue(x, f, levels[i], U, P2, shape2, grain2);
            if (a > 0.0f) now = carnet::tipAmount(now, a, f.transfer, tp2);
        }
    } else {
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            // A wet mask can still gain pigment at full coverage.
            if (now >= 1.0f && !wetMask) break;
            uint i = ctz(mask);
            f = frames[i];
            float a = tipDabValue(x, f, levels[i], U, P, shape, grain);
            if (a > 0.0f) {
                float next = carnet::tipAmount(now, a, f.transfer, tp);
                if (wetMask && next > 0.0f) {
                    float pigment = saturate(dabs[i].ds);
                    float share = saturate(a * f.transfer / next);
                    strength = mix(strength, pigment, share);
                }
                now = next;
            }
        }
    }
    if (now == was && strength == oldStrength) return;
    // A combined stroke can lose coverage even after an opaque pass
    // (Divide, Difference). Save the original on either tip's first hit,
    // including when that hit alone leaves the visible colour unchanged.
    bool snapshot = dual && tp.dynamics >= 2.0f && original.get_width() > 1u;
    // Keep a first hit in a register. A texture read in the same
    // invocation as a write can still return the previous stroke's base.
    float4 st = snapshot && !fresh ? original.read(c) : stain.read(c);
    if (snapshot && fresh) original.write(st, c);
    if (fresh || !second) amount.write(uint4(carnet::tipPackAmount(second ? first : now, tp)), c);
    if (dual && (fresh || second || wetMask)) {
        uint both = (uint(round(strength * 65535.0f)) << 16) | uint(round((second ? now : other) * 65535.0f));
        amount2.write(uint4(both), c);
    }
    // A Texturized grain lies still on the paper: sampled where x is (the
    // first brush's; the dab's frame does not come into it).
    float g = 0.5f;
    if (tp.texturized > 0.5f && tp.hasGrain > 0.5f) {
        g = grain.sample(tipTiled, carnet::tipGrainUV(x, f, tp), level(carnet::tipGrainLevel(tp))).x;
    } else if (tp.texturized > 0.5f) {
        g = carnet::tipStandInGrain(x, f, tp, U.surface.resScale);
    }
    float opacity = saturate(tp.opacity);
    float shownWas = opacity * oldStrength * carnet::tipShownDual(second ? first : was, second ? was : other, g, tp);
    float shownNow = opacity * strength * carnet::tipShownDual(second ? first : now, second ? now : other, g, tp);
    if (shownNow == shownWas) return;
    if (snapshot) shownWas = 0.0f;
    float m = carnet::printInk(st.xyz);
    float laid = carnet::tipLay(m, shownWas, shownNow);
    float3 od = carnet::tipPrint(st.xyz, carnet::markerDensity(U.tool.color.xyz), m, laid);
    stain.write(carnet::roundHalf(carnet::f4(od, st.w)), c);
}

// ---------------------------------------------------------------------------
// The inverted tool (a double tap on the Pencil's barrel): one threadgroup
// per touched tile, as k_pencil. The tool's own footprint over the tile's
// dabs gives the share of the marks left (carnet::invertKeep), and every
// kind of mark is thinned by it (carnet::invertTake).
// ---------------------------------------------------------------------------
kernel void k_invert(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                     device const CarnetDab* dabs               [[buffer(BUF_DABS)]],
                     device const uint2* bins                  [[buffer(BUF_TILES)]],
                     texture2d<float, access::read> paper      [[texture(TEX_PAPER)]],
                     texture2d<float, access::read_write> base  [[texture(TEX_BASE)]],
                     texture2d<float, access::read_write> surf  [[texture(TEX_SURF)]],
                     texture2d<float, access::read_write> oil   [[texture(TEX_OIL)]],
                     texture2d<float, access::read_write> stain [[texture(TEX_STAIN)]],
                     texture2d<float, access::read_write> ink   [[texture(TEX_INK)]],
                     constant CarnetTipParams& P               [[buffer(BUF_TIP)]],
                     texture2d<float, access::sample> shape    [[texture(TEX_TIP_SHAPE)]],
                     texture2d<float, access::sample> grain    [[texture(TEX_TIP_GRAIN)]],
                     uint2 tg [[threadgroup_position_in_grid]],
                     uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 bin = bins[tg.x];
    int2 p = tilePixel(bin.x, tid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    float2 x = carnet::toF2(p) + 0.5f;

    float4 bs = base.read(c);
    float4 sf = surf.read(c);
    float4 ol = oil.read(c);
    float4 st = stain.read(c);
    float4 wet = ink.read(c);
    if (!carnet::invertHasMarks(bs, sf, ol, st, wet)) return;
    float paperH = paper.read(c).x;
    float cover = carnet::paintCoverAt(sf, ol);
    float paint = max(ol.w, 0.0f) + max(sf.z, 0.0f);
    float keep = 1.0f;
    if (U.tool.kind == CARNET_TOOL_IMPORTED) {
        // An imported brush: its own tip and grain (TEX_TIP_*, BUF_TIP).
        carnet::TipFrame f;
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            CarnetDab d = dabs[ctz(mask)];
            f = carnet::tipFrame(d, U.tool, P);
            float a = tipDabValue(x, f, carnet::tipShapeLevel(f, P), U, P, shape, grain);
            keep *= carnet::tipEraseKeep(a * saturate(P.opacity), d, f);
        }
    } else {
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            keep *= carnet::invertKeep(x, dabs[ctz(mask)], U.tool, U.surface, paperH, sf.y, cover, paint);
        }
    }
    if (keep >= 1.0f) return;
    carnet::InvertOut o = carnet::invertTake(keep, bs, sf, ol, st, wet);
    base.write(o.base, c);
    surf.write(o.surf, c);
    oil.write(o.oil, c);
    if (st.x + st.y + st.z + st.w > 0.0f) stain.write(carnet::halfDither(o.stain, ditherSeed(p, U) + 7U), c);
    if (wet.w > 0.0f || wet.x + wet.y + wet.z > 0.0f) ink.write(carnet::halfDither(o.ink, ditherSeed(p, U)), c);
}

// ---------------------------------------------------------------------------
// Ink brush: accumulate each tile's dabs in stroke order into the
// current wet film, including film laid by previous dabs in this batch.
// ---------------------------------------------------------------------------
kernel void k_inkDeposit(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                         device const CarnetDab* dabs               [[buffer(BUF_DABS)]],
                         device const uint2* bins                  [[buffer(BUF_TILES)]],
                         texture2d<float, access::read> paper      [[texture(TEX_PAPER)]],
                         texture2d<float, access::read_write> ink  [[texture(TEX_INK)]],
                         texture2d<float, access::read_write> stain [[texture(TEX_STAIN)]],
                         texture2d<float, access::read_write> lead [[texture(TEX_LEAD)]],
                         texture2d<float, access::read_write> field [[texture(TEX_CFIELD)]],
                         uint2 tg [[threadgroup_position_in_grid]],
                         uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 bin = bins[tg.x];
    int2 p = tilePixel(bin.x, tid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    float2 x = carnet::toF2(p) + 0.5f;

    float4 wet = ink.read(c);
    if (U.tool.erase > 0.5f) {
        // The brush eraser: takes dried and wet ink under its nib.
        float keep = 1.0f;
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            keep *= carnet::inkEraseKeep(x, dabs[ctz(mask)], U.tool, U.surface);
        }
        if (keep >= 1.0f) return;
        float4 st = stain.read(c);
        if (st.x + st.y + st.z + st.w > 0.0f) stain.write(carnet::halfDither(st * keep, ditherSeed(p, U) + 7U), c);
        if (wet.w > 0.0f || wet.x + wet.y + wet.z > 0.0f) ink.write(carnet::halfDither(wet * keep, ditherSeed(p, U)), c);
        return;
    }
    if (U.tool.kind == CARNET_TOOL_SPONGE) {
        // The sponge only takes: its walls lift wet ink out of the paper
        // into the film, and it drinks the water and the pigment in it.
        if (wet.w <= carnet::INK_SPONGE_WALL) return;
        float4 left = wet;
        float4 st = stain.read(c);
        bool lifted = false;
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            CarnetDab d = dabs[ctz(mask)];
            float lift = carnet::spongeScrub(x, d, U.tool, U.surface, left.w);
            if (lift > 0.0f) {
                float3 up = max(st.xyz, float3(0.0f)) * lift;
                st = carnet::f4(st.xyz - up, st.w * (1.0f - lift));
                left = carnet::f4(left.xyz + up, left.w);
                lifted = true;
            }
            left = carnet::inkSponge(x, d, U.tool, U.surface, left);
        }
        if (lifted) stain.write(carnet::halfDither(st, ditherSeed(p, U) + 7U), c);
        if (lifted || left.w < wet.w) ink.write(carnet::halfDither(left, ditherSeed(p, U)), c);
        return;
    }
    if (carnet::inkLiquid(U.tool) <= 0.0f) {
        // An empty, dry ink brush blots: it takes up wet ink under its nib.
        float4 left = wet;
        for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
            CarnetDab d = dabs[ctz(mask)];
            left = carnet::inkBlot(carnet::inkBrushContact(x, d, U.tool, U.surface), d.dt, left);
        }
        if (left.w < wet.w) ink.write(carnet::halfDither(left, ditherSeed(p, U)), c);
        return;
    }
    float paperH = paper.read(c).x;
    float water = wet.w;
    float addedPigment = 0.0f;
    float pressed = 0.0f;
    for (uint mask = bin.y; mask != 0; mask &= mask - 1u) {
        CarnetDab d = dabs[ctz(mask)];
        carnet::InkDeposit dep = carnet::inkBrushDeposit(x, d, U.tool, paperH, water, U.surface);
        water += dep.water;
        addedPigment += dep.pigment;
        pressed += dep.stain;
    }
    float3 density = carnet::inkDensity(U.tool.color.xyz);
    // A light ink's scattering pigment stays where the brush lays it.
    float body = carnet::inkScatter(U.tool.color.xyz) * (addedPigment + pressed);
    uint seed = ditherSeed(p, U);
    if (addedPigment > 0.0f || water > wet.w) {
        float3 pigment = wet.xyz + density * addedPigment;
        ink.write(carnet::halfDither(carnet::f4(pigment, water), seed), c);
    }
    // Ink poured into standing water stirs the puddle (every pixel of a
    // coarse cell that writes, writes the same value), but only in tiles
    // that were wet when the stroke began (bit 31 of the packed tile): a
    // stroke does not stir its own trail on paper it wetted itself.
    if ((bin.x & 0x80000000u) != 0u && carnet::inkStirs(wet, water - wet.w, addedPigment)) {
        uint2 cq = c / uint(CARNET_INK_COARSE);
        float4 f = field.read(cq);
        if (f.w < 1.0f) field.write(carnet::f4(f.xyz, 1.0f), cq);
    }
    if (pressed > 0.0f || body > 0.0f) {
        float4 st = stain.read(c);
        float3 add = density * pressed;
        stain.write(carnet::halfDither(carnet::f4(st.xyz + add, st.w + body), seed + 7U), c);
        // Hairs press their marks into the fibres: fixed, unlike a drying edge.
        float4 ld = lead.read(c);
        if (ld.w > 0.0f) {
            float before = st.x + st.y + st.z;
            float after = before + add.x + add.y + add.z;
            lead.write(carnet::f4(ld.xyz, after > 0.0f ? ld.w * before / after : 0.0f), c);
        }
    }
}

// ---------------------------------------------------------------------------
// Ink, fine pass: transport + local drying for one 16 x 16 tile per
// threadgroup, reading TEX_INK and writing TEX_INK_NEXT (copied back by
// k_inkCopy). Cells in tiles with tileDt == 0 are walls this pass.
// Also reduces each 4 x 4 block to the coarse grid and flags the tile.
// List entries: tile xy packed (bit 31 unused here).
// ---------------------------------------------------------------------------
kernel void k_inkFine(constant CarnetUniforms& U                     [[buffer(BUF_UNIFORMS)]],
                      device const uint* tiles                       [[buffer(BUF_TILES)]],
                      device uchar* flags                            [[buffer(BUF_WET_FLAGS)]],
                      device const float* tileDt                     [[buffer(BUF_TILE_DT)]],
                      texture2d<float, access::read> paper           [[texture(TEX_PAPER)]],
                      texture2d<float, access::read_write> surf      [[texture(TEX_SURF)]],
                      texture2d<float, access::read_write> oil       [[texture(TEX_OIL)]],
                      texture2d<float, access::read> ink             [[texture(TEX_INK)]],
                      texture2d<float, access::write> inkNext        [[texture(TEX_INK_NEXT)]],
                      texture2d<float, access::sample> field         [[texture(TEX_CFIELD)]],
                      texture2d<float, access::write> cwater         [[texture(TEX_CWATER)]],
                      texture2d<float, access::read_write> stain     [[texture(TEX_STAIN)]],
                      texture2d<float, access::sample> cpaper        [[texture(TEX_CPAPER)]],
                      texture2d<float, access::read_write> lead      [[texture(TEX_LEAD)]],
                      texture2d<float, access::read_write> soluble   [[texture(TEX_SOLUBLE)]],
                      uint2 tg  [[threadgroup_position_in_grid]],
                      uint2 tid [[thread_position_in_threadgroup]])
{
    constexpr uint side = CARNET_TILE_SIZE + 2;
    threadgroup carnet::InkFine cells[side * side];
    threadgroup atomic_uint tileFlags;
    uint lane = tid.y * CARNET_TILE_SIZE + tid.x;
    if (lane == 0) atomic_store_explicit(&tileFlags, 0u, memory_order_relaxed);
    uint packed = tiles[tg.x];
    int2 origin = tilePixel(packed, uint2(0));
    for (uint i = lane; i < side * side; i += CARNET_TILE_SIZE * CARNET_TILE_SIZE) {
        int2 q = origin + carnet::i2(int(i % side) - 1, int(i / side) - 1);
        bool in = insideCanvas(q, U);
        int2 r = clampToCanvas(q, U);
        uint2 c = carnet::toU2(r);
        float dt = in ? tileDt[tileIndexOf(r, U)] : 0.0f;
        float fib = carnet::inkFibre(carnet::toF2(r) + U.paperOrigin, U.surface.resScale);
        cells[i] = carnet::inkFineMake(ink.read(c), paper.read(c), surf.read(c), oil.read(c),
                                      coarseAt(field, r, U), dt, fib, U.surface);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Eddy stream function at the bottom-right corner of each cache cell
    // but the last row and column (walls count as dry).
    constexpr uint cside = side - 1;
    threadgroup float corner[cside * cside];
    for (uint k = lane; k < cside * cside; k += CARNET_TILE_SIZE * CARNET_TILE_SIZE) {
        uint cx = k % cside, cy = k / cside, j = cy * side + cx;
        float2 x = carnet::toF2(origin + carnet::i2(int(cx), int(cy))) + U.paperOrigin;
        corner[k] = carnet::inkSwirlCorner(x, cells[j], cells[j + 1],
                                          cells[j + side], cells[j + side + 1],
                                          U.time, U.surface);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    int2 p = origin + carnet::toI2(tid);
    uint i = (tid.y + 1) * side + tid.x + 1;
    float4 reduced = float4(0.0f);   // (water, wet, absorbed, paint)
    if (insideCanvas(p, U)) {
        uint2 c = carnet::toU2(p);
        carnet::InkFine me = cells[i];
        carnet::InkFine l = cells[i - 1];
        carnet::InkFine r = cells[i + 1];
        carnet::InkFine up = cells[i - side];
        carnet::InkFine dn = cells[i + side];
        // Eddy flow out through the right and bottom faces: differences of
        // the stream function at the face's two corners.
        uint k = (tid.y + 1) * cside + tid.x + 1;
        me.sw = carnet::f2(corner[k] - corner[k - cside], corner[k - 1] - corner[k]);
        l.sw.x = corner[k - 1] - corner[k - 1 - cside];
        up.sw.y = corner[k - cside - 1] - corner[k - cside];
        carnet::InkFlux fl = carnet::inkFaceFlux(me, l, carnet::f2(-1.0f, 0.0f), U.surface);
        carnet::InkFlux fr = carnet::inkFaceFlux(me, r, carnet::f2(1.0f, 0.0f), U.surface);
        carnet::InkFlux fu = carnet::inkFaceFlux(me, up, carnet::f2(0.0f, -1.0f), U.surface);
        carnet::InkFlux fd = carnet::inkFaceFlux(me, dn, carnet::f2(0.0f, 1.0f), U.surface);
        // The wet front also crosses the diagonals (round edges, not stairs).
        carnet::InkFlux g0 = carnet::inkDiagonalFlux(me, cells[i - side - 1], carnet::INK_DIAGONAL, U.surface);
        carnet::InkFlux g1 = carnet::inkDiagonalFlux(me, cells[i - side + 1], carnet::INK_DIAGONAL, U.surface);
        carnet::InkFlux g2 = carnet::inkDiagonalFlux(me, cells[i + side - 1], carnet::INK_DIAGONAL, U.surface);
        carnet::InkFlux g3 = carnet::inkDiagonalFlux(me, cells[i + side + 1], carnet::INK_DIAGONAL, U.surface);
        float moved = abs(fl.w) + abs(fr.w) + abs(fu.w) + abs(fd.w)
                    + abs(g0.w) + abs(g1.w) + abs(g2.w) + abs(g3.w);
        float h = me.h - (fl.w + fr.w + fu.w + fd.w) - (g0.w + g1.w + g2.w + g3.w);
        float3 pig = me.p - (fl.p + fr.p + fu.p + fd.p) - (g0.p + g1.p + g2.p + g3.p);
        float shallow = min(min(l.h, r.h), min(up.h, dn.h));
        float sizing = coarseAt(cpaper, p, U).z;
        // Lodged pigment and its unfixed share (lead.a), read only under water.
        float4 st = h > 0.0f ? stain.read(c) : float4(0.0f);
        float4 ld = h > 0.0f ? lead.read(c) : float4(0.0f);
        carnet::InkLocalOut o = carnet::inkLocal(h, pig, st.xyz, ld.w, shallow, me.grain, me.pore, me.m, sizing,
                                               U.surface, me.dt);

        float4 ol = oil.read(c);
        float4 sf = surf.read(c);
        // Water over a water-soluble lead's marks takes their color up.
        if (o.h > carnet::INK_HWET && sf.x > 0.0f) {
            float share = soluble.read(c).x;
            if (share > 0.0f) {
                float3 color = h > 0.0f ? ld.xyz : lead.read(c).xyz;
                carnet::SolubleOut so = carnet::pencilDissolve(sf.x, share, color, o.h,
                                                             carnet::paintCoverAt(sf, ol), me.dt);
                if (so.g != sf.x) {
                    o.p += so.pigment;
                    sf.x = so.g;
                    surf.write(sf, c);
                    soluble.write(float4(so.share), c);
                }
            }
        }
        if (ol.w > 0.0f && o.h > 0.0f) {
            carnet::InkIntoPaint ip = carnet::inkIntoPaint(ol.xyz, ol.w, o.p, me.dt);
            o.p = ip.p;
            oil.write(carnet::f4(ip.paint, ol.w), c);
        }
        uint seed = ditherSeed(p, U);
        inkNext.write(carnet::halfDither(carnet::f4(o.p, o.h), seed), c);
        if (o.stainAdd.x != 0.0f || o.stainAdd.y != 0.0f || o.stainAdd.z != 0.0f) {
            if (h <= 0.0f) st = stain.read(c);
            stain.write(carnet::halfDither(carnet::f4(max(st.xyz + o.stainAdd, float3(0.0f)), st.w), seed + 7U), c);
        }
        if (h > 0.0f && o.open != ld.w) lead.write(carnet::f4(ld.xyz, o.open), c);
        // Full-rate steps only for visible transport: the coarse flow is
        // moving this water, or the wet front just advanced. Slow leveling
        // and rim flow in a drying film are fine at the settled rate.
        uint bits = 0u;
        if (o.h > 0.0f) bits |= uint(CARNET_TILE_WET) | uint(CARNET_TILE_CHANGED);
        bool carried = me.h > 0.0f && length(me.u) > carnet::INK_FLOWING * U.surface.resScale;
        bool advanced = me.h <= carnet::INK_HWET && o.h > carnet::INK_HWET;
        bool stirred = carnet::inkStirred(me, l, r, up, dn, U.surface) || carnet::inkUnlevel(me, l, r, up, dn);
        if (carried || advanced || stirred) bits |= uint(CARNET_TILE_FLOWING);
        // A cell that just dried still needs its final stain composited.
        if (me.h > 0.0f || moved > 0.0f) bits |= uint(CARNET_TILE_CHANGED);
        if (bits != 0u) atomic_fetch_or_explicit(&tileFlags, bits, memory_order_relaxed);
        reduced = carnet::f4(o.h, o.h > 0.0f ? 1.0f : 0.0f, o.absorbed, ol.w + sf.z);
    }

    // Reduce 4 x 4 blocks to the coarse grid, reusing the cell cache.
    threadgroup_barrier(mem_flags::mem_threadgroup);
    cells[i].p = reduced.xyz;
    cells[i].h = reduced.w;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    constexpr uint blocks = CARNET_TILE_SIZE / CARNET_INK_COARSE;
    if (lane < blocks * blocks) {
        uint bx = lane % blocks, by = lane / blocks;
        float4 sum = float4(0.0f);
        for (uint y = 0; y < uint(CARNET_INK_COARSE); ++y) {
            for (uint x = 0; x < uint(CARNET_INK_COARSE); ++x) {
                uint k = (by * CARNET_INK_COARSE + y + 1) * side + bx * CARNET_INK_COARSE + x + 1;
                sum += carnet::f4(cells[k].p, cells[k].h);
            }
        }
        int2 cc = origin / CARNET_INK_COARSE + carnet::i2(int(bx), int(by));
        if (cc.x < U.coarseW && cc.y < U.coarseH) {
            cwater.write(sum / float(CARNET_INK_COARSE * CARNET_INK_COARSE), carnet::toU2(cc));
        }
    }
    if (lane == 0) {
        flags[tg.x] = uchar(atomic_load_explicit(&tileFlags, memory_order_relaxed));
    }
}

// Copy the fine pass result back for the tiles it covered.
kernel void k_inkCopy(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                      device const uint* tiles                  [[buffer(BUF_TILES)]],
                      texture2d<float, access::read> inkNext    [[texture(TEX_INK_NEXT)]],
                      texture2d<float, access::write> ink       [[texture(TEX_INK)]],
                      uint2 tg  [[threadgroup_position_in_grid]],
                      uint2 tid [[thread_position_in_threadgroup]])
{
    int2 p = tilePixel(tiles[tg.x], tid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    ink.write(inkNext.read(c), c);
}

// ---------------------------------------------------------------------------
// Ink, coarse pass: flow velocity and fibre moisture for the 4 x 4 coarse
// cells of each listed tile (one 4 x 4 threadgroup per tile). Bit 31 of a
// list entry says the fine pass ran on that tile this frame, so its mean
// absorbed water is fresh and must be added to the fibres exactly once.
// ---------------------------------------------------------------------------
static inline carnet::InkCoarse coarseCell(int2 q, constant CarnetUniforms& U, device const float* tileDt,
                                          texture2d<float, access::read> cwater,
                                          texture2d<float, access::read> cpaper)
{
    carnet::InkCoarse c;
    c.h = 0.0f; c.frac = 0.0f; c.head = 0.0f;
    if (q.x < 0 || q.y < 0 || q.x >= U.coarseW || q.y >= U.coarseH) return c;
    int2 fine = clampToCanvas(q * CARNET_INK_COARSE, U);
    if (tileDt[tileIndexOf(fine, U)] <= 0.0f) return c;
    uint2 cq = carnet::toU2(q);
    return carnet::inkCoarseMake(cwater.read(cq), cpaper.read(cq), U.surface);
}

static inline float coarseMoisture(int2 q, float fallback, constant CarnetUniforms& U,
                                   texture2d<float, access::read> field)
{
    if (q.x < 0 || q.y < 0 || q.x >= U.coarseW || q.y >= U.coarseH) return fallback;
    return field.read(carnet::toU2(q)).z;
}

static inline float coarseStir(int2 q, constant CarnetUniforms& U, texture2d<float, access::read> field)
{
    if (q.x < 0 || q.y < 0 || q.x >= U.coarseW || q.y >= U.coarseH) return 0.0f;
    return field.read(carnet::toU2(q)).w;
}

kernel void k_inkCoarse(constant CarnetUniforms& U                  [[buffer(BUF_UNIFORMS)]],
                        device const uint* tiles                    [[buffer(BUF_TILES)]],
                        device uchar* flags                         [[buffer(BUF_WET_FLAGS)]],
                        device const float* tileDt                  [[buffer(BUF_TILE_DT)]],
                        texture2d<float, access::read> cwater       [[texture(TEX_CWATER)]],
                        texture2d<float, access::read> cpaper       [[texture(TEX_CPAPER)]],
                        texture2d<float, access::read> field        [[texture(TEX_CFIELD)]],
                        texture2d<float, access::write> fieldNext   [[texture(TEX_CFIELD_NEXT)]],
                        uint2 tg  [[threadgroup_position_in_grid]],
                        uint2 tid [[thread_position_in_threadgroup]])
{
    threadgroup atomic_uint moist;
    uint lane = tid.y * CARNET_INK_COARSE + tid.x;
    if (lane == 0) atomic_store_explicit(&moist, 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    uint packed = tiles[tg.x];
    bool fineRan = (packed & 0x80000000u) != 0u;
    int2 origin = tilePixel(packed, uint2(0));
    int2 q = origin / CARNET_INK_COARSE + carnet::toI2(tid);
    if (q.x < U.coarseW && q.y < U.coarseH) {
        float dt = tileDt[tileIndexOf(clampToCanvas(origin, U), U)];
        uint2 cq = carnet::toU2(q);
        float4 w = cwater.read(cq);
        float4 cp = cpaper.read(cq);
        carnet::InkCoarse me = carnet::inkCoarseMake(w, cp, U.surface);
        float vl = carnet::inkCoarseFace(coarseCell(q + carnet::i2(-1, 0), U, tileDt, cwater, cpaper), me, U.surface);
        float vr = carnet::inkCoarseFace(me, coarseCell(q + carnet::i2(1, 0), U, tileDt, cwater, cpaper), U.surface);
        float vu = carnet::inkCoarseFace(coarseCell(q + carnet::i2(0, -1), U, tileDt, cwater, cpaper), me, U.surface);
        float vd = carnet::inkCoarseFace(me, coarseCell(q + carnet::i2(0, 1), U, tileDt, cwater, cpaper), U.surface);
        float2 u = me.frac > 0.0f ? carnet::f2(0.5f * (vl + vr), 0.5f * (vu + vd)) : float2(0.0f);

        float m = field.read(cq).z;
        float m2 = carnet::inkMoisture(m,
                                      coarseMoisture(q + carnet::i2(-1, 0), m, U, field),
                                      coarseMoisture(q + carnet::i2(1, 0), m, U, field),
                                      coarseMoisture(q + carnet::i2(0, -1), m, U, field),
                                      coarseMoisture(q + carnet::i2(0, 1), m, U, field),
                                      fineRan ? w.z : 0.0f, me.frac > 0.0f, cp.y, U.surface, dt);
        float stir = carnet::inkStirNext(field.read(cq).w, coarseStir(q + carnet::i2(-1, 0), U, field),
                                        coarseStir(q + carnet::i2(1, 0), U, field),
                                        coarseStir(q + carnet::i2(0, -1), U, field),
                                        coarseStir(q + carnet::i2(0, 1), U, field), me.frac > 0.0f, me.h, dt);
        uint seed = carnet::hash2i(q.x, q.y, uint(U.seed * 16777216.0f) + 11U);
        fieldNext.write(carnet::halfDither(carnet::f4(u, m2, stir), seed), cq);
        if (m2 > 0.0f) atomic_store_explicit(&moist, uint(CARNET_TILE_MOIST), memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (lane == 0) flags[tg.x] = uchar(atomic_load_explicit(&moist, memory_order_relaxed));
}

// Copy the coarse pass result back for the tiles it covered.
kernel void k_coarseCopy(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                         device const uint* tiles                  [[buffer(BUF_TILES)]],
                         texture2d<float, access::read> fieldNext  [[texture(TEX_CFIELD_NEXT)]],
                         texture2d<float, access::write> field     [[texture(TEX_CFIELD)]],
                         uint2 tg  [[threadgroup_position_in_grid]],
                         uint2 tid [[thread_position_in_threadgroup]])
{
    int2 q = tilePixel(tiles[tg.x], uint2(0)) / CARNET_INK_COARSE + carnet::toI2(tid);
    if (q.x >= U.coarseW || q.y >= U.coarseH) return;
    uint2 cq = carnet::toU2(q);
    field.write(fieldNext.read(cq), cq);
}

// ---------------------------------------------------------------------------
// Oil brush: load fresh paint. Dispatched over CARNET_BRUSH_RES^2.
// ---------------------------------------------------------------------------
kernel void k_oilBrushLoad(constant CarnetUniforms& U                   [[buffer(BUF_UNIFORMS)]],
                           texture2d<float, access::write> brushOut     [[texture(TEX_BRUSH_OUT)]],
                           texture2d<float, access::write> brushInkOut  [[texture(TEX_BRUSH_INK_OUT)]],
                           texture2d<float, access::write> brushLeadOut [[texture(TEX_BRUSH_LEAD_OUT)]],
                           uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uint(CARNET_BRUSH_RES) || gid.y >= uint(CARNET_BRUSH_RES)) return;
    float2 uv = (carnet::toF2(gid) + 0.5f) / float(CARNET_BRUSH_RES) * 2.0f - 1.0f;
    brushLeadOut.write(float4(0.0f), gid);
    if (U.flags == CARNET_EXCHANGE_SPONGE) {
        // A clean sponge: it carries nothing until it touches the canvas.
        brushOut.write(float4(0.0f), gid);
        brushInkOut.write(float4(0.0f), gid);
    } else if (U.flags == CARNET_EXCHANGE_INK) {
        // Ink brush: no paint, its tip full of its own ink or water.
        brushOut.write(float4(0.0f), gid);
        brushInkOut.write(carnet::inkBrushLoadTexel(U.tool, U.dab.reservoir), gid);
    } else {
        brushOut.write(carnet::oilBrushLoadTexel(uv, U.tool, U.dab.seed), gid);
        brushInkOut.write(float4(0.0f), gid);
    }
}

// Bilinear read of the ink carried by the brush at brush-space uv.
static inline float4 sampleBrushInk(texture2d<float, access::read> brush, float2 uv)
{
    float res = float(CARNET_BRUSH_RES);
    float2 tc = (uv * 0.5f + 0.5f) * res - 0.5f;
    float2 f0 = floor(tc);
    float2 f = tc - f0;
    int2 i0 = carnet::toI2(f0);
    float4 acc = float4(0.0f);
    for (int j = 0; j < 2; ++j) {
        for (int i = 0; i < 2; ++i) {
            int2 q = carnet::i2(clamp(i0.x + i, 0, CARNET_BRUSH_RES - 1), clamp(i0.y + j, 0, CARNET_BRUSH_RES - 1));
            float w = (i == 0 ? 1.0f - f.x : f.x) * (j == 0 ? 1.0f - f.y : f.y);
            acc += brush.read(carnet::toU2(q)) * w;
        }
    }
    return acc;
}

// Premultiplied bilinear read of the brush buffer at brush-space uv.
static inline carnet::OilSide sampleBrush(texture2d<float, access::read> brush, float2 uv)
{
    float res = float(CARNET_BRUSH_RES);
    float2 tc = (uv * 0.5f + 0.5f) * res - 0.5f;
    float2 f0 = floor(tc);
    float2 f = tc - f0;
    int2 i0 = carnet::toI2(f0);
    float4 acc = float4(0.0f);
    float wsum = 0.0f;
    for (int j = 0; j < 2; ++j) {
        for (int i = 0; i < 2; ++i) {
            int2 q = carnet::i2(clamp(i0.x + i, 0, CARNET_BRUSH_RES - 1), clamp(i0.y + j, 0, CARNET_BRUSH_RES - 1));
            float w = (i == 0 ? 1.0f - f.x : f.x) * (j == 0 ? 1.0f - f.y : f.y);
            float4 t = brush.read(carnet::toU2(q));
            acc += carnet::f4(t.xyz * t.w, t.w) * w;
            wsum += w;
        }
    }
    carnet::OilSide s;
    s.v = acc.w / max(wsum, 1e-6f);
    s.c = acc.w > 1e-6f ? acc.xyz / acc.w : float3(0.0f);
    return s;
}

// ---------------------------------------------------------------------------
// Brush dab, brush side: every brush texel trades paint and wet ink with
// the canvas point beneath it, then the brush is topped up from its belly.
// U.flags selects CARNET_EXCHANGE_OIL (oil brush: refills paint, carries
// ink) or CARNET_EXCHANGE_INK (ink brush: its tip liquid mixes with wet ink
// and it drags wet paint; its own fresh ink is laid by k_inkDeposit). Run
// before k_oilCanvas for the same dab; both read the same old state.
// ---------------------------------------------------------------------------
kernel void k_oilBrush(constant CarnetUniforms& U                     [[buffer(BUF_UNIFORMS)]],
                       texture2d<float, access::read> paper           [[texture(TEX_PAPER)]],
                       texture2d<float, access::read> base            [[texture(TEX_BASE)]],
                       texture2d<float, access::read> surf            [[texture(TEX_SURF)]],
                       texture2d<float, access::read> oil             [[texture(TEX_OIL)]],
                       texture2d<float, access::read> ink             [[texture(TEX_INK)]],
                       texture2d<float, access::read> stain           [[texture(TEX_STAIN)]],
                       texture2d<float, access::read> brushIn         [[texture(TEX_BRUSH_IN)]],
                       texture2d<float, access::write> brushOut       [[texture(TEX_BRUSH_OUT)]],
                       texture2d<float, access::read> brushInkIn      [[texture(TEX_BRUSH_INK_IN)]],
                       texture2d<float, access::write> brushInkOut    [[texture(TEX_BRUSH_INK_OUT)]],
                       texture2d<float, access::read> lead            [[texture(TEX_LEAD)]],
                       texture2d<float, access::read> brushLeadIn     [[texture(TEX_BRUSH_LEAD_IN)]],
                       texture2d<float, access::write> brushLeadOut   [[texture(TEX_BRUSH_LEAD_OUT)]],
                       texture2d<float, access::read> soluble         [[texture(TEX_SOLUBLE)]],
                       uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uint(CARNET_BRUSH_RES) || gid.y >= uint(CARNET_BRUSH_RES)) return;
    bool oilMode = U.flags == CARNET_EXCHANGE_OIL;
    float2 uv = (carnet::toF2(gid) + 0.5f) / float(CARNET_BRUSH_RES) * 2.0f - 1.0f;
    float4 b = brushIn.read(gid);
    carnet::OilSide brush;
    brush.c = b.xyz;
    brush.v = b.w;
    float4 carried = brushInkIn.read(gid);
    float4 carriedLead = brushLeadIn.read(gid);

    float R = U.tool.radius;
    float pr = saturate(U.dab.pressure);
    float2 q = uv / carnet::oilFootprint(pr);
    float2 x = carnet::oilCanvasPoint(uv, U.dab, R);
    int2 p = carnet::toI2(floor(x));
    if (U.flags == CARNET_EXCHANGE_SPONGE) {
        // Sponge: works wet paint as an empty oil brush does, smears wet
        // ink, smudges pencil; no refill.
        if (insideCanvas(p, U)) {
            uint2 c = carnet::toU2(p);
            float bear = carnet::spongeBear(x, U.dab, U.tool);
            float k = bear > 0.0f ? bear * carnet::spongeFace(x, U.dab, U.tool, U.surface) : 0.0f;
            if (bear > 0.002f) {
                float4 ol = oil.read(c);
                if (k > 0.002f && (ol.w > 0.0f || brush.v > 0.0f)) {
                    carnet::OilBakeOut bk = carnet::oilBake(base.read(c), ol.xyz, stain.read(c), 0.0f, float3(0.0f));
                    carnet::OilSide canvas = carnet::oilCanvasForPickup(bk.oil, ol.w, 0.0f, float3(0.0f));
                    float2 qs = uv * (R / carnet::inkSpongeRadius(pr, U.tool));
                    brush = carnet::oilBrushExchange(k * carnet::SPONGE_OIL_WORK, qs, pr, canvas, brush);
                }
                carried = carnet::spongeInkWork(k, ink.read(c), carried).brush;
                // Graphite under wet paint is out of reach.
                if (ol.w <= 0.0f) {
                    float4 ld = lead.read(c);
                    carriedLead = carnet::spongeLeadWork(carnet::spongeLeadContact(bear, k),
                                                        carnet::f4(ld.xyz, surf.read(c).x), carriedLead).brush;
                }
            }
        }
        brushOut.write(carnet::f4(brush.c, brush.v), gid);
        brushInkOut.write(carried, gid);
        brushLeadOut.write(carriedLead, gid);
        return;
    }
    if (insideCanvas(p, U)) {
        uint2 c = carnet::toU2(p);
        float4 pa = paper.read(c);
        float4 sf = surf.read(c);
        float4 ol = oil.read(c);
        float k = oilMode ? carnet::oilContact(uv, U.dab, U.tool, pa.x, ol.w + sf.z, brush.v, U.surface)
                          : carnet::inkBrushContact(x, U.dab, U.tool, U.surface);
        float body = oilMode ? 0.0f : carnet::inkBrushBody(x, U.dab, U.tool, U.surface);
        if (max(k, body) > 0.002f) {
            if (k > 0.002f && (oilMode || ol.w > 0.0f || brush.v > 0.0f)) {
                // Dry ink and pencil under the paint, as the canvas side bakes them.
                carnet::OilBakeOut bk = carnet::oilBake(base.read(c), ol.xyz, stain.read(c), 0.0f, float3(0.0f));
                carnet::OilSide canvas = carnet::oilCanvasForPickup(bk.oil, ol.w, sf.x, lead.read(c).xyz);
                brush = carnet::oilBrushExchange(k, q, pr, canvas, brush);
            }
            if (oilMode) {
                carried = carnet::brushInkExchange(k, ink.read(c), carried).brush;
                // Ink in the bristles works into the paint they hold.
                if (brush.v > 0.0f) {
                    float share = saturate(k * 0.12f);
                    brush.c = carnet::inkTint(brush.c, brush.v, carried.xyz * share);
                    carried = carnet::f4(carried.xyz * (1.0f - share), carried.w);
                }
            } else {
                // A soluble lead under the brush dissolves into the film
                // it works (as k_oilCanvas does), so the sweep carries it.
                float4 here = ink.read(c);
                float work = 1.0f;
                if (sf.x > 0.0f) {
                    float share = soluble.read(c).x;
                    carnet::SolubleOut so = carnet::pencilBrushDissolve(max(k, body), sf.x, share,
                                                                      lead.read(c).xyz, U.tool,
                                                                      carnet::paintCoverAt(sf, ol));
                    here = carnet::f4(here.xyz + so.pigment, here.w);
                    work = carnet::solubleBrushWork(share, U.tool);
                }
                carried = carnet::inkBrushWork(k * work, body * work, here, carried, U.tool,
                                               U.dab.ds / max(U.tool.radius, 1.0f), U.dab.pad1).brush;
            }
        }
    }
    if (oilMode) {
        float bristle = carnet::oilBristles(uv, U.tool.bristles, U.dab.seed, 1.0f,
                                           U.dab.travel / max(U.tool.radius, 1.0f));
        brush = carnet::oilRefill(brush, U.tool.color.xyz, U.dab.reservoir, bristle);
    } else {
        carried = carnet::inkBrushFlush(carried, U.tool, U.dab.reservoir);
    }
    brushOut.write(carnet::f4(brush.c, brush.v), gid);
    brushInkOut.write(carried, gid);
    brushLeadOut.write(carriedLead, gid);
}

// ---------------------------------------------------------------------------
// Brush dab, canvas side. Dispatched over the dab's bounding rectangle.
// Dry ink and pencil end up under fresh paint. Wet ink is dragged by the
// oil brush and worked into the paint where much paint is laid; under the
// ink brush it mixes with the liquid in the tip.
// ---------------------------------------------------------------------------
kernel void k_oilCanvas(constant CarnetUniforms& U                     [[buffer(BUF_UNIFORMS)]],
                        texture2d<float, access::read> paper           [[texture(TEX_PAPER)]],
                        texture2d<float, access::read_write> base      [[texture(TEX_BASE)]],
                        texture2d<float, access::read_write> surf      [[texture(TEX_SURF)]],
                        texture2d<float, access::read_write> oil       [[texture(TEX_OIL)]],
                        texture2d<float, access::read_write> ink       [[texture(TEX_INK)]],
                        texture2d<float, access::read_write> stain     [[texture(TEX_STAIN)]],
                        texture2d<float, access::read> brushIn         [[texture(TEX_BRUSH_IN)]],
                        texture2d<float, access::read> brushInkIn      [[texture(TEX_BRUSH_INK_IN)]],
                        texture2d<float, access::read_write> lead      [[texture(TEX_LEAD)]],
                        texture2d<float, access::sample> field         [[texture(TEX_CFIELD)]],
                        texture2d<float, access::read> brushLeadIn     [[texture(TEX_BRUSH_LEAD_IN)]],
                        texture2d<float, access::read_write> soluble   [[texture(TEX_SOLUBLE)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (int(gid.x) >= U.rectSize.x || int(gid.y) >= U.rectSize.y) return;
    int2 p = U.rectOrigin + carnet::toI2(gid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    float2 x = carnet::toF2(p) + 0.5f;
    bool oilMode = U.flags == CARNET_EXCHANGE_OIL;
    bool spongeMode = U.flags == CARNET_EXCHANGE_SPONGE;

    float R = U.tool.radius;
    float2 uv = carnet::oilLocal(x, U.dab, R);
    if (abs(uv.x) >= 1.0f || abs(uv.y) >= 1.0f) return;

    carnet::OilSide brush = sampleBrush(brushIn, uv);
    float4 pa = paper.read(c);
    float4 sf = surf.read(c);
    float4 ol = oil.read(c);
    float bear = spongeMode ? carnet::spongeBear(x, U.dab, U.tool) : 0.0f;
    float k = spongeMode ? (bear > 0.0f ? bear * carnet::spongeFace(x, U.dab, U.tool, U.surface) : 0.0f)
            : oilMode ? carnet::oilContact(uv, U.dab, U.tool, pa.x, ol.w + sf.z, brush.v, U.surface)
                      : carnet::inkBrushContact(x, U.dab, U.tool, U.surface);
    float body = oilMode || spongeMode ? 0.0f : carnet::inkBrushBody(x, U.dab, U.tool, U.surface);
    if (max(max(k, body), bear) <= 0.002f) return;

    float pr = saturate(U.dab.pressure);
    float2 q = spongeMode ? uv * (R / carnet::inkSpongeRadius(pr, U.tool)) : uv / carnet::oilFootprint(pr);
    float4 wet = ink.read(c);
    float4 st = stain.read(c);
    float4 ld = lead.read(c);
    uint seed = ditherSeed(p, U);
    if (spongeMode) {
        // Wet ink is smeared along; graphite (not under wet paint) smudged.
        wet = carnet::spongeInkWork(k, wet, sampleBrushInk(brushInkIn, uv)).canvas;
        bool smudged = false;
        if (ol.w <= 0.0f) {
            float4 carriedLead = sampleBrushInk(brushLeadIn, uv);
            if (sf.x > 0.0f || carriedLead.w > 0.0f) {
                carnet::LeadPair lp = carnet::spongeLeadWork(carnet::spongeLeadContact(bear, k),
                                                           carnet::f4(ld.xyz, sf.x), carriedLead);
                sf.x = lp.canvas.w;
                ld = carnet::f4(lp.canvas.xyz, ld.w);
                smudged = true;
            }
        }
        if (ol.w <= 0.0f && brush.v <= 0.0f) {
            if (smudged) {
                surf.write(sf, c);
                lead.write(ld, c);
            }
            ink.write(carnet::halfDither(wet, seed), c);
            return;
        }
    } else if (!oilMode) {
        // A soluble lead under the brush dissolves at once into the film,
        // which the brush then works (as k_oilBrush sees it).
        float work = 1.0f;
        if (sf.x > 0.0f) {
            float old = soluble.read(c).x;
            work = carnet::solubleBrushWork(old, U.tool);
            carnet::SolubleOut so = carnet::pencilBrushDissolve(max(k, body), sf.x, old, ld.xyz, U.tool,
                                                              carnet::paintCoverAt(sf, ol));
            if (so.g != sf.x) {
                wet = carnet::f4(wet.xyz + so.pigment, wet.w);
                sf.x = so.g;
                surf.write(sf, c);
                soluble.write(float4(so.share), c);
            }
        }
        float share = carnet::inkLiftShare(k, coarseAt(field, p, U).z, wet.w, U.tool, U.surface);
        float3 lifted = max(st.xyz, float3(0.0f)) * share;
        bool lift = share > 0.0f && lifted.x + lifted.y + lifted.z + st.w > 0.0f;
        if (lift) {
            st = carnet::f4(st.xyz - lifted, st.w * (1.0f - share));
            wet = carnet::f4(wet.xyz + lifted, wet.w);
        }
        wet = carnet::inkBrushWork(k * work, body * work, wet, sampleBrushInk(brushInkIn, uv), U.tool,
                                   U.dab.ds / max(U.tool.radius, 1.0f), U.dab.pad1).canvas;
        if ((ol.w <= 0.0f && brush.v <= 0.0f) || k <= 0.002f) {
            if (lift) stain.write(carnet::halfDither(st, seed + 7U), c);
            ink.write(carnet::halfDither(wet, seed), c);
            return;
        }
    }

    float4 bs = base.read(c);
    carnet::OilBakeOut bk = carnet::oilBake(bs, ol.xyz, st, sf.x, ld.xyz);
    carnet::OilSide canvas;
    canvas.c = bk.oil;
    canvas.v = ol.w;
    float before = canvas.v;
    canvas = carnet::oilCanvasExchange(spongeMode ? k * carnet::SPONGE_OIL_WORK : k, q, pr, canvas, brush);
    if (oilMode) wet = carnet::brushInkExchange(k, wet, sampleBrushInk(brushInkIn, uv)).canvas;
    // Ink under a thick new layer of wet acrylic is worked into it; a brush
    // laying little paint leaves the ink on top, dragged along.
    float laid = max(canvas.v - before, 0.0f);
    if (canvas.v > 0.0f && wet.x + wet.y + wet.z > 0.0f) {
        float share = saturate(laid * 3.0f);
        canvas.c = carnet::inkTint(canvas.c, canvas.v, wet.xyz * share);
        wet = wet * (1.0f - share);
    }

    float relief = oilMode ? carnet::oilReliefMix(sf.w, carnet::oilReliefOf(U.tool.paintDensity), laid,
                                                 canvas.v + sf.z)
                           : sf.w;
    base.write(bk.base, c);
    oil.write(carnet::f4(canvas.c, canvas.v), c);
    surf.write(carnet::f4(0.0f, sf.y, sf.z, relief), c);
    stain.write(float4(0.0f), c);
    ink.write(carnet::halfDither(wet, seed), c);
}

// ---------------------------------------------------------------------------
// The oil brush loaded with solvent: one dab over its rectangle. It lifts
// wet and dried paint unevenly (carnet::solventLift) and trades nothing
// with the brush.
// ---------------------------------------------------------------------------
kernel void k_solvent(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                      texture2d<float, access::read> paper      [[texture(TEX_PAPER)]],
                      texture2d<float, access::read_write> base [[texture(TEX_BASE)]],
                      texture2d<float, access::read_write> surf [[texture(TEX_SURF)]],
                      texture2d<float, access::read_write> oil  [[texture(TEX_OIL)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (int(gid.x) >= U.rectSize.x || int(gid.y) >= U.rectSize.y) return;
    int2 p = U.rectOrigin + carnet::toI2(gid);
    if (!insideCanvas(p, U)) return;
    uint2 c = carnet::toU2(p);
    float2 x = carnet::toF2(p) + 0.5f;
    float2 uv = carnet::oilLocal(x, U.dab, U.tool.radius);
    if (abs(uv.x) >= 1.0f || abs(uv.y) >= 1.0f) return;

    float4 sf = surf.read(c);
    float4 ol = oil.read(c);
    float4 bs = base.read(c);
    if (ol.w <= 0.0f && sf.z <= 0.0f && bs.w >= 1.0f) return;
    float w = carnet::solventWork(x, uv, U.dab, U.tool, paper.read(c).x, ol.w + sf.z, U.surface);
    if (w <= 0.0f) return;
    carnet::SolventOut o = carnet::solventLift(w, bs, ol, sf.z);
    base.write(o.base, c);
    oil.write(o.oil, c);
    surf.write(carnet::f4(sf.x, sf.y, o.dryH, sf.w), c);
}

// ---------------------------------------------------------------------------
// Dry everything now: wet paint becomes part of the base and its relief,
// suspended ink settles (CARNET_DRY_INK_ONLY: only the ink). Dispatched
// over candidate wet tiles.
// ---------------------------------------------------------------------------
kernel void k_dryAll(constant CarnetUniforms& U                   [[buffer(BUF_UNIFORMS)]],
                     device const uint* tiles                     [[buffer(BUF_TILES)]],
                     texture2d<float, access::read_write> base    [[texture(TEX_BASE)]],
                     texture2d<float, access::read_write> surf    [[texture(TEX_SURF)]],
                     texture2d<float, access::read_write> oil     [[texture(TEX_OIL)]],
                     texture2d<float, access::read_write> inkA    [[texture(TEX_INK)]],
                     texture2d<float, access::write> inkB         [[texture(TEX_INK_NEXT)]],
                     texture2d<float, access::read_write> stain   [[texture(TEX_STAIN)]],
                     texture2d<float, access::read_write> lead    [[texture(TEX_LEAD)]],
                     uint2 tg [[threadgroup_position_in_grid]],
                     uint2 tid [[thread_position_in_threadgroup]])
{
    int2 p = tilePixel(tiles[tg.x], tid);
    if (!insideCanvas(p, U)) return;
    uint2 gid = carnet::toU2(p);
    float4 ol = oil.read(gid);
    float4 wet = inkA.read(gid);
    float4 zero = float4(0.0f);
    if (ol.w > 0.0f && U.flags != CARNET_DRY_INK_ONLY) {
        float4 b = base.read(gid);
        float4 sf = surf.read(gid);
        base.write(carnet::paintDried(b, ol), gid);
        surf.write(carnet::f4(sf.x, sf.y, sf.z + ol.w, sf.w), gid);
        oil.write(zero, gid);
    }
    if (wet.x + wet.y + wet.z > 0.0f) {
        float4 st = stain.read(gid);
        stain.write(carnet::roundHalf(carnet::f4(st.xyz + wet.xyz, st.w)), gid);
    }
    // Everything is dry now: no edge can be lifted again.
    float4 ld = lead.read(gid);
    if (ld.w != 0.0f) lead.write(carnet::f4(ld.xyz, 0.0f), gid);
    inkA.write(zero, gid);
    inkB.write(zero, gid);
}

// ---------------------------------------------------------------------------
// Move: one layer slides by U.rectOrigin canvas pixels. TEX_SHIFT_SRC holds
// the layer as it was; pixels the move uncovers take U.tool.color, the
// layer's cleared value (see k_canvasClear). Over a tile list.
// ---------------------------------------------------------------------------
kernel void k_shiftLayer(constant CarnetUniforms& U                [[buffer(BUF_UNIFORMS)]],
                         device const uint* tiles                  [[buffer(BUF_TILES)]],
                         texture2d<float, access::read> src        [[texture(TEX_SHIFT_SRC)]],
                         texture2d<float, access::write> dst       [[texture(TEX_SHIFT_DST)]],
                         uint2 tg [[threadgroup_position_in_grid]],
                         uint2 tid [[thread_position_in_threadgroup]])
{
    int2 p = tilePixel(tiles[tg.x], tid);
    if (!insideCanvas(p, U)) return;
    int2 q = p - U.rectOrigin;
    float4 v = insideCanvas(q, U) ? src.read(carnet::toU2(q)) : U.tool.color;
    dst.write(v, carnet::toU2(p));
}

// ---------------------------------------------------------------------------
// Pieces (the scissors, pasted images). See carnet::Piece.
// ---------------------------------------------------------------------------

// The scissors: the marks inside the drawn outline leave the canvas for
// the piece; the canvas keeps what lies outside it. Counts the lifted
// pixels that hold marks. Dispatched over the piece's pixels.
kernel void k_liftPiece(constant CarnetUniforms& U                   [[buffer(BUF_UNIFORMS)]],
                        constant CarnetPieceUniforms& P              [[buffer(BUF_PIECE)]],
                        device atomic_uint* count                   [[buffer(BUF_COUNT)]],
                        texture2d<float, access::read> mask          [[texture(TEX_PIECE_MASK)]],
                        texture2d<float, access::read_write> base    [[texture(TEX_BASE)]],
                        texture2d<float, access::read_write> surf    [[texture(TEX_SURF)]],
                        texture2d<float, access::read_write> stain   [[texture(TEX_STAIN)]],
                        texture2d<float, access::read_write> lead    [[texture(TEX_LEAD)]],
                        texture2d<float, access::read_write> soluble [[texture(TEX_SOLUBLE)]],
                        texture2d<float, access::read_write> oil     [[texture(TEX_OIL)]],
                        texture2d<float, access::write> pBase        [[texture(TEX_PIECE_BASE)]],
                        texture2d<float, access::write> pSurf        [[texture(TEX_PIECE_SURF)]],
                        texture2d<float, access::write> pStain       [[texture(TEX_PIECE_STAIN)]],
                        texture2d<float, access::write> pLead        [[texture(TEX_PIECE_LEAD)]],
                        texture2d<float, access::write> pOil         [[texture(TEX_PIECE_OIL)]],
                        uint2 gid [[thread_position_in_grid]])
{
    if (float(gid.x) >= P.size.x || float(gid.y) >= P.size.y) return;
    int2 p = P.origin + carnet::toI2(gid);
    float m = insideCanvas(p, U) ? saturate(mask.read(gid).x) : 0.0f;
    float4 zero = float4(0.0f);
    if (m <= 0.0f) {
        pBase.write(zero, gid);
        pSurf.write(zero, gid);
        pStain.write(zero, gid);
        pLead.write(zero, gid);
        pOil.write(zero, gid);
        return;
    }
    uint2 c = carnet::toU2(p);
    float4 b = base.read(c), sf = surf.read(c), st = stain.read(c), ld = lead.read(c), ol = oil.read(c);
    float sol = soluble.read(c).x;
    carnet::Piece piece = carnet::pieceLift(b, sf, st, ld, sol, ol, m);
    pBase.write(piece.base, gid);
    pSurf.write(piece.surf, gid);
    pStain.write(piece.stain, gid);
    pLead.write(piece.lead, gid);
    pOil.write(piece.oil, gid);
    if (m > 0.5f && carnet::pieceHides(piece) > 0.02f) atomic_fetch_add_explicit(count, 1u, memory_order_relaxed);
    // What stays behind: the share outside the outline.
    float k = 1.0f - m;
    base.write(carnet::f4(carnet::lerp(b.xyz, float3(1.0f), m), b.w + (1.0f - b.w) * m), c);
    surf.write(sf * k, c);
    stain.write(st * k, c);
    lead.write(ld * k, c);
    soluble.write(carnet::f4(sol * k, 0.0f, 0.0f, 0.0f), c);
    if (ol.w > 0.0f) oil.write(carnet::f4(ol.xyz, ol.w * k), c);
}

// A pasted image becomes a piece's base. Over the image's pixels.
kernel void k_pieceFromImage(constant CarnetPieceUniforms& P        [[buffer(BUF_PIECE)]],
                             texture2d<float, access::read> image   [[texture(TEX_PIECE_IMAGE)]],
                             texture2d<float, access::write> pBase  [[texture(TEX_PIECE_BASE)]],
                             uint2 gid [[thread_position_in_grid]])
{
    if (float(gid.x) >= P.size.x || float(gid.y) >= P.size.y) return;
    pBase.write(carnet::pieceImageBase(image.read(gid)), gid);
}

// Cut marks as a picture (for a guide, see Renderer.makeGuide): each
// piece pixel as it looks over white, less what tearing took, as sRGB
// with premultiplied alpha (what k_pieceFromImage reads back). Over the
// piece's pixels.
kernel void k_pieceRaster(constant CarnetPieceUniforms& P            [[buffer(BUF_PIECE)]],
                          texture2d<float, access::read> pBase       [[texture(TEX_PIECE_BASE)]],
                          texture2d<float, access::read> pSurf       [[texture(TEX_PIECE_SURF)]],
                          texture2d<float, access::read> pStain      [[texture(TEX_PIECE_STAIN)]],
                          texture2d<float, access::read> pLead       [[texture(TEX_PIECE_LEAD)]],
                          texture2d<float, access::read> pOil        [[texture(TEX_PIECE_OIL)]],
                          texture2d<float, access::sample> pTear     [[texture(TEX_PIECE_TEAR)]],
                          texture2d<float, access::write> image      [[texture(TEX_PIECE_IMAGE)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if (float(gid.x) >= P.size.x || float(gid.y) >= P.size.y) return;
    // The tear may be the 1 x 1 untorn texture: sampled, not read.
    constexpr sampler e(filter::linear, address::clamp_to_edge);
    float left = pTear.sample(e, (carnet::toF2(gid) + 0.5f) / P.size).x;
    carnet::Piece piece;
    piece.base = pBase.read(gid) * left;
    piece.surf = pSurf.read(gid) * left;
    piece.stain = pStain.read(gid) * left;
    piece.lead = pLead.read(gid) * left;
    piece.oil = pOil.read(gid) * left;
    piece = carnet::pieceAdjusted(piece, P.hue, P.tint);
    float4 look = carnet::pieceLook(piece);
    float a = saturate(1.0f - look.w);
    float3 rgb = a > 1e-4f ? carnet::linearToSrgb(saturate(max(look.xyz, float3(0.0f)) / a)) * a : float3(0.0f);
    image.write(carnet::f4(rgb, a), gid);
}

// The tear tool: one stretch of a pull taken out of a floating piece's
// tear, keeping the least of what was left and what it leaves. Over the
// piece pixels in its reach (T.rect).
kernel void k_tear(constant CarnetTearUniforms& T                    [[buffer(BUF_TEAR)]],
                   texture2d<float, access::read_write> tear        [[texture(TEX_PIECE_TEAR)]],
                   uint2 gid [[thread_position_in_grid]])
{
    int x = T.rect.x + int(gid.x);
    int y = T.rect.y + int(gid.y);
    if (x >= T.rect.z || y >= T.rect.w) return;
    uint2 c = carnet::toU2(carnet::i2(x, y));
    float was = tear.read(c).x;
    if (was <= 0.0f) return;
    // The tear scale: the whole edge drawn at a larger or smaller size,
    // along the same path at the same width.
    float k = 1.0f / max(T.scale, 0.05f);
    float2 q = (carnet::f2(float(x), float(y)) + 0.5f + T.origin) / T.unit;
    float left = carnet::tearLeft(q * k, T.a.xyz * k, T.b.xyz * k);
    if (left < was) tear.write(float4(left), c);
}

// The piece at canvas pixel p: n x n bilinear taps over the pixel when
// the piece is shrunk (so it does not alias). Zero past its edges.
// `shift`: one of its copies (see carnet::pieceCopyShift, piece pixels),
// turned and sized by `jit` (carnet::pieceCopyJitter) about `pivot`, and
// tinted by `tint` (P.tint, or the copy's own).
static inline carnet::Piece samplePiece(float2 cp, float2 shift, float3 jit, float2 pivot, float4 tint,
                                       constant CarnetPieceUniforms& P,
                                       texture2d<float, access::sample> pBase,
                                       texture2d<float, access::sample> pSurf,
                                       texture2d<float, access::sample> pStain,
                                       texture2d<float, access::sample> pLead,
                                       texture2d<float, access::sample> pOil,
                                       texture2d<float, access::sample> pTear)
{
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    // The tear is as large as the piece and only ever multiplies it, so
    // its edge pixels stand for past the edge (where the piece is zero).
    constexpr sampler e(filter::linear, address::clamp_to_edge);
    int n = clamp(P.taps, 1, 4);
    carnet::Piece acc;
    acc.base = float4(0.0f); acc.surf = float4(0.0f); acc.stain = float4(0.0f); acc.lead = float4(0.0f);
    acc.oil = float4(0.0f);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 o = (carnet::f2(float(i), float(j)) + 0.5f) / float(n) - 0.5f;
            float2 d = cp + o - P.center;
            float2 q = carnet::f2(dot(P.axisX, d), dot(P.axisY, d)) + P.size * 0.5f - shift;
            q = carnet::pieceCopyLocal(q, pivot, jit);
            float2 uv = q / P.size;
            float left = pTear.sample(e, uv).x;
            acc.base += pBase.sample(s, uv) * left;
            if (P.image == 0) {
                acc.surf += pSurf.sample(s, uv) * left;
                acc.stain += pStain.sample(s, uv) * left;
                acc.lead += pLead.sample(s, uv) * left;
                acc.oil += pOil.sample(s, uv) * left;
            }
        }
    }
    float k = 1.0f / float(n * n);
    acc.base *= k; acc.surf *= k; acc.stain *= k; acc.lead *= k; acc.oil *= k;
    return carnet::pieceAdjusted(acc, P.hue, tint);
}

// Places the piece where it has been moved, turned and scaled to. Over
// the tiles it covers.
kernel void k_placePiece(constant CarnetUniforms& U                   [[buffer(BUF_UNIFORMS)]],
                         constant CarnetPieceUniforms& P              [[buffer(BUF_PIECE)]],
                         constant CarnetPieceWarp& W                  [[buffer(BUF_PIECE_WARP)]],
                         device const uint* tiles                    [[buffer(BUF_TILES)]],
                         texture2d<float, access::sample> pBase      [[texture(TEX_PIECE_BASE)]],
                         texture2d<float, access::sample> pSurf      [[texture(TEX_PIECE_SURF)]],
                         texture2d<float, access::sample> pStain     [[texture(TEX_PIECE_STAIN)]],
                         texture2d<float, access::sample> pLead      [[texture(TEX_PIECE_LEAD)]],
                         texture2d<float, access::sample> pOil       [[texture(TEX_PIECE_OIL)]],
                         texture2d<float, access::sample> pTear      [[texture(TEX_PIECE_TEAR)]],
                         texture2d<float, access::read_write> base    [[texture(TEX_BASE)]],
                         texture2d<float, access::read_write> surf    [[texture(TEX_SURF)]],
                         texture2d<float, access::read_write> stain   [[texture(TEX_STAIN)]],
                         texture2d<float, access::read_write> lead    [[texture(TEX_LEAD)]],
                         texture2d<float, access::read_write> soluble [[texture(TEX_SOLUBLE)]],
                         texture2d<float, access::read_write> oil     [[texture(TEX_OIL)]],
                         uint2 tg [[threadgroup_position_in_grid]],
                         uint2 tid [[thread_position_in_threadgroup]])
{
    int2 p = tilePixel(tiles[tg.x], tid);
    if (!insideCanvas(p, U)) return;
    float2 cp = carnet::toF2(p) + 0.5f;
    float2 d = cp - P.center;
    float2 q = carnet::f2(dot(P.axisX, d), dot(P.axisY, d)) + P.size * 0.5f;
    // The taps reach half a canvas pixel each way, and bilinear one more.
    float margin = 0.5f * length(P.axisX) + 1.5f;
    carnet::PieceCopies copies = carnet::pieceCopiesAt(q, P.size, P.stepX, P.stepY, P.grid,
                                                     margin + P.warp + P.jitterReach);
    uint2 c = carnet::toU2(p);
    carnet::PieceCanvas o;
    bool read = false;
    for (int ky = copies.lo.y; ky <= copies.hi.y; ++ky) {
        for (int kx = copies.lo.x; kx <= copies.hi.x; ++kx) {
            float2 off = P.warp > 0.0f ? W.offset[carnet::pieceCopyIndex(kx, ky, P.grid)] : float2(0.0f);
            float2 shift = carnet::pieceCopyShift(kx, ky, P.stepX, P.stepY, off);
            float3 jit = carnet::pieceCopyJitter(kx, ky, P.jitter, W.scale);
            float2 qk = carnet::pieceCopyLocal(q - shift, W.pivot, jit);
            float reach = margin / jit.z;
            if (qk.x < -reach || qk.y < -reach || qk.x > P.size.x + reach || qk.y > P.size.y + reach) continue;
            int t = carnet::pieceCopyTint(kx, ky, P.jitter, min(W.tintCount, CARNET_PIECE_TINTS_MAX));
            float4 tint = t >= 0 ? W.tints[t] : P.tint;
            carnet::Piece piece = samplePiece(cp, shift, jit, W.pivot, tint, P, pBase, pSurf, pStain, pLead, pOil, pTear);
            if (carnet::pieceIsEmpty(piece)) continue;
            if (!read) {
                o.base = base.read(c);
                o.surf = surf.read(c);
                o.stain = stain.read(c);
                o.lead = lead.read(c);
                o.soluble = soluble.read(c).x;
                o.oil = oil.read(c);
                read = true;
            }
            o = carnet::piecePlace(o, piece);
        }
    }
    if (!read) return;
    base.write(o.base, c);
    surf.write(o.surf, c);
    stain.write(o.stain, c);
    lead.write(o.lead, c);
    soluble.write(carnet::f4(o.soluble, 0.0f, 0.0f, 0.0f), c);
    oil.write(o.oil, c);
}

// ---------------------------------------------------------------------------
// The stamp: one press of a rubber stamp, its shape laid flat into the
// stain as dry ink (see carnet::stampCover). Over the tiles it covers.
// ---------------------------------------------------------------------------
kernel void k_stamp(constant CarnetUniforms& U                  [[buffer(BUF_UNIFORMS)]],
                    constant CarnetStampUniforms& S              [[buffer(BUF_STAMP)]],
                    device const uint* tiles                    [[buffer(BUF_TILES)]],
                    texture2d<float, access::sample> face       [[texture(TEX_STAMP_FACE)]],
                    texture2d<float, access::read_write> stain  [[texture(TEX_STAIN)]],
                    uint2 tg [[threadgroup_position_in_grid]],
                    uint2 tid [[thread_position_in_threadgroup]],
                    uint2 group [[threads_per_threadgroup]])
{
    // A tile may take more than one group (a few rows each): the kernel can
    // allow fewer than a tile's 256 threads (see Renderer.dispatchTileRows).
    int2 p = tilePixel(tiles[tg.x], tid);
    p.y += int(tg.y * group.y);
    if (!insideCanvas(p, U)) return;
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float2 cp = carnet::toF2(p) + 0.5f;
    float2 d = cp - S.center;
    float2 q = carnet::f2(dot(S.axisX, d), dot(S.axisY, d)) + S.size * 0.5f;
    // The face's reach: a little past its edge (its taps).
    float reach = 3.0f * S.faceScale;
    if (q.x < -reach || q.y < -reach || q.x > S.size.x + reach || q.y > S.size.y + reach) return;
    float2 uv = q / S.size;
    // The face over the pixel (2 x 2 taps, so a large face shrunk onto the
    // canvas does not alias).
    float2 px = carnet::f2(length(S.axisX), length(S.axisY)) / S.size * 0.25f;
    float f = 0.25f * (face.sample(s, uv + carnet::f2(-px.x, -px.y)).x + face.sample(s, uv + carnet::f2(px.x, -px.y)).x
                     + face.sample(s, uv + carnet::f2(-px.x, px.y)).x + face.sample(s, uv + carnet::f2(px.x, px.y)).x);
    if (S.ink > 0.5f * (1.0f + CARNET_STAMP_FILL)) {
        // Floodfill's Fill: the mask, flat, as dry ink; where ink is
        // already as dense nothing changes (k_marker does the same).
        if (f <= 0.0f) return;
        uint2 cf = carnet::toU2(p);
        float4 st = stain.read(cf);
        float3 od = S.density.xyz * saturate(f);
        if (od.x <= st.x && od.y <= st.y && od.z <= st.z) return;
        stain.write(carnet::roundHalf(carnet::f4(max(st.xyz, od), st.w)), cf);
        return;
    }
    // A stamp: its shape, flat, as dry ink thin enough at its edge to
    // print as it covers (as the marker's); where ink is already as dense
    // nothing changes.
    float m = carnet::stampCover(f);
    if (m <= 0.0f) return;
    uint2 c = carnet::toU2(p);
    float4 st = stain.read(c);
    float3 od = carnet::markerPrintDensity(S.density.xyz, m);
    if (od.x <= st.x && od.y <= st.y && od.z <= st.z) return;
    stain.write(carnet::roundHalf(carnet::f4(max(st.xyz, od), st.w)), c);
}

// ---------------------------------------------------------------------------
// Composite + lighting into the display texture, over a tile list.
// ---------------------------------------------------------------------------
// k_composite: the marks alone, on flat white, alpha = how much they hide
// the paper (a transparent export, or a layered scrap's open layer).
static inline bool marksAlone(constant CarnetUniforms& U)
{
    int mode = CARNET_COMPOSITE_MODE(U.flags);
    return mode == CARNET_COMPOSITE_CLEAR || ((U.flags & CARNET_COMPOSITE_LAYERS) != 0 && mode == CARNET_COMPOSITE_VIEW);
}

static inline float2 heights(float4 pa, float4 sf, float4 ol, float4 wet, constant CarnetUniforms& U)
{
    // A transparent export has no paper grain to light (nor a layer of a
    // layered scrap, which is shown as its export).
    if (marksAlone(U)) pa.x = 0.5f;
    return carnet::f2(carnet::heightAt(pa, sf, ol, U.surface),
                     carnet::waterSurfaceAt(pa, sf, ol, wet, U.surface));
}

static inline float2 gatherHeights(int2 q, constant CarnetUniforms& U,
                                   texture2d<float, access::read> paper,
                                   texture2d<float, access::read> surf,
                                   texture2d<float, access::read> oil,
                                   texture2d<float, access::read> ink)
{
    uint2 c = carnet::toU2(clampToCanvas(q, U));
    if (CARNET_COMPOSITE_MODE(U.flags) == CARNET_COMPOSITE_PAPER) {
        return heights(paper.read(c), float4(0.0f), float4(0.0f), float4(0.0f), U);
    }
    return heights(paper.read(c), surf.read(c), oil.read(c), ink.read(c), U);
}

// Floodfill: how much of the paper the open layer's marks cover at canvas
// pixel c, as they print (carnet::printCoverage).
static inline float printCoverageAt(uint2 c,
                                    texture2d<float, access::read> base,
                                    texture2d<float, access::read> surf,
                                    texture2d<float, access::read> oil,
                                    texture2d<float, access::read> ink,
                                    texture2d<float, access::read> stain)
{
    return carnet::printCoverageOf(base.read(c).xyz, oil.read(c), stain.read(c).xyz + ink.read(c).xyz,
                                   surf.read(c).x);
}

// The same at canvas pixel p for a pattern layer: what its tile shows there
// (U.patternRect; the canvas outside the tile holds no marks of its own).
// While its frame is dragged with its design, the tile's marks are read
// from where they lie, U.patternSlide.xy back.
static inline float patternCoverageAt(int2 p, constant CarnetUniforms& U,
                                      texture2d<float, access::read> base,
                                      texture2d<float, access::read> surf,
                                      texture2d<float, access::read> oil,
                                      texture2d<float, access::read> ink,
                                      texture2d<float, access::read> stain)
{
    if (U.patternRect.z <= 0.0f) {
        return printCoverageAt(carnet::toU2(clampToCanvas(p, U)), base, surf, oil, ink, stain);
    }
    float2 q = carnet::toF2(p) + carnet::f2(0.5f, 0.5f);
    float2 slide = U.patternSlide.xy;
    if (int(U.patternParams.x) == CARNET_REPEAT_RADIAL) {
        // Copies may overlap: the darkest shows.
        float cov = 0.0f;
        int n = clamp(int(U.patternParams.y), 1, 64);
        for (int k = 0; k < n; k++) {
            float2 s = carnet::patternTurnBack(q, U.patternParams, k);
            if (!carnet::patternInside(s, U.patternRect)) continue;
            int2 sp = carnet::i2(int(floor(s.x - slide.x)), int(floor(s.y - slide.y)));
            cov = max(cov, printCoverageAt(carnet::toU2(clampToCanvas(sp, U)), base, surf, oil, ink, stain));
        }
        return cov;
    }
    float2 s = carnet::patternSource(q, U.patternRect, U.patternParams);
    int2 sp = carnet::i2(int(floor(s.x - slide.x)), int(floor(s.y - slide.y)));
    return printCoverageAt(carnet::toU2(clampToCanvas(sp, U)), base, surf, oil, ink, stain);
}

// Floodfill: how much of the open layer shows at p when a clipping layer
// clips it (CarnetUniforms.layerClipRect, layerClipParams): all of it
// where that layer has ink, layerClipParams.y where it has none. 1 when
// it is not clipped.
static inline float layerClipShown(int2 p, constant CarnetUniforms& U, texture2d<float, access::read> clip)
{
    if (U.layerClipParams.x < 0.5f) return 1.0f;
    float4 r = U.layerClipRect;
    float m = 0.0f;
    if (float(p.x) >= r.x && float(p.y) >= r.y && float(p.x) < r.z && float(p.y) < r.w) {
        m = clip.read(carnet::toU2(carnet::i2(p.x - int(r.x), p.y - int(r.y)))).x;
    }
    float outside = saturate(U.layerClipParams.y);
    return outside + (1.0f - outside) * m;
}

// Ink (0...1) through a layer's levels and threshold (BUF_TONE):
// between the table's steps, the steps either side blended.
static inline float tonedInk(float ink, constant float* tone)
{
    if (tone[CARNET_TONE_STEPS] < 0.5f) return ink;
    float x = saturate(ink) * float(CARNET_TONE_STEPS - 1);
    int i = clamp(int(x), 0, CARNET_TONE_STEPS - 2);
    return tone[i] + (tone[i + 1] - tone[i]) * (x - float(i));
}

kernel void k_composite(constant CarnetUniforms& U               [[buffer(BUF_UNIFORMS)]],
                        device const uint2* tiles                 [[buffer(BUF_TILES)]],
                        device const uchar* wetFlags              [[buffer(BUF_WET_FLAGS)]],
                        constant float* tone                      [[buffer(BUF_TONE)]],
                        texture2d<float, access::read> paper     [[texture(TEX_PAPER)]],
                        texture2d<float, access::read> base      [[texture(TEX_BASE)]],
                        texture2d<float, access::read> surf      [[texture(TEX_SURF)]],
                        texture2d<float, access::read> oil       [[texture(TEX_OIL)]],
                        texture2d<float, access::read> ink       [[texture(TEX_INK)]],
                        texture2d<float, access::sample> field   [[texture(TEX_CFIELD)]],
                        texture2d<float, access::read> stain     [[texture(TEX_STAIN)]],
                        texture2d<float, access::read> lead      [[texture(TEX_LEAD)]],
                        texture2d<float, access::write> display  [[texture(TEX_DISPLAY)]],
                        texture2d<float, access::read> layersUnder [[texture(TEX_LAYERS_UNDER)]],
                        texture2d<float, access::read> layersOver  [[texture(TEX_LAYERS_OVER)]],
                        texture2d<float, access::read> layerClip   [[texture(TEX_LAYER_CLIP)]],
                        uint2 tg  [[threadgroup_position_in_grid]],
                        uint2 tid [[thread_position_in_threadgroup]])
{
    uint2 tile = tiles[tg.x];
    if (tile.y != 0 && wetFlags[tile.y - 1] == 0) return;
    int2 p = tilePixel(tile.x, tid);
    uint2 c = carnet::toU2(clampToCanvas(p, U));

    // The paper alone (move preview): every layer reads as just cleared.
    bool paperOnly = CARNET_COMPOSITE_MODE(U.flags) == CARNET_COMPOSITE_PAPER;
    bool layered = (U.flags & CARNET_COMPOSITE_LAYERS) != 0;

    if ((U.flags & CARNET_COMPOSITE_PRINT) != 0) {
        // Floodfill: the marks as flat ink (carnet::printCoverage) in the
        // open group's color, over the canvas color and the layers under
        // the open one, under the layers over it (all premultiplied sRGB,
        // already in their groups' colors). An export of the marks alone
        // is their coverage as grey on white, alpha = coverage. A pattern
        // layer shows its tile everywhere. (The flags are the same for the
        // whole dispatch, so leaving before the barrier below is safe.)
        // On screen, a background pattern that is not an overlay (see
        // f_display) lies on the canvas color.
        if (!insideCanvas(p, U)) return;
        float cov = paperOnly ? 0.0f : patternCoverageAt(p, U, base, surf, oil, ink, stain);
        if (CARNET_COMPOSITE_MODE(U.flags) == CARNET_COMPOSITE_CLEAR) {
            // (Clipped only while its color group is dragged.)
            cov *= layerClipShown(p, U, layerClip);
            display.write(carnet::f4(float3(1.0f - cov), cov), c);
            return;
        }
        // (The layer alone, above, is kept and exported as it was drawn;
        // its tone is laid over it where it is used.)
        cov = tonedInk(cov, tone);
        float3 col = U.canvasColor.xyz;
        if (U.background.x > 0.5f) {
            float line = carnet::backgroundPattern(U.background, carnet::toF2(p) + 0.5f);
            col = carnet::lerp(col, carnet::backgroundRuleColor(U.background, col), line);
        }
        if (layered) {
            float4 below = layersUnder.read(c);
            col = col * (1.0f - below.w) + below.xyz;
        }
        float k = layered ? saturate(U.layerOpacity) * layerClipShown(p, U, layerClip) : 1.0f;
        col = carnet::lerp(col, U.inkColor.xyz, cov * k);
        if (layered && !paperOnly) {
            float4 above = layersOver.read(c);
            col = above.xyz + (1.0f - above.w) * col;
        }
        display.write(carnet::f4(clamp(col, float3(0.0f), float3(1.0f)), 1.0f), c);
        return;
    }

    float4 pa = paper.read(c);
    float4 sf = paperOnly ? float4(0.0f) : surf.read(c);
    float4 ol = paperOnly ? float4(0.0f) : oil.read(c);
    float4 wet = paperOnly ? float4(0.0f) : ink.read(c);

    // Read each interior surface/water height once for the four lighting
    // stencils that need it. Only the boundary lanes fetch a halo texel.
    constexpr uint side = CARNET_TILE_SIZE + 2;
    threadgroup float2 height[side * side];
    uint i = (tid.y + 1) * side + tid.x + 1;
    height[i] = heights(pa, sf, ol, wet, U);
    if (tid.x == 0) height[i - 1] = gatherHeights(p + carnet::i2(-1, 0), U, paper, surf, oil, ink);
    if (tid.x == CARNET_TILE_SIZE - 1) height[i + 1] = gatherHeights(p + carnet::i2(1, 0), U, paper, surf, oil, ink);
    if (tid.y == 0) height[i - side] = gatherHeights(p + carnet::i2(0, -1), U, paper, surf, oil, ink);
    if (tid.y == CARNET_TILE_SIZE - 1) height[i + side] = gatherHeights(p + carnet::i2(0, 1), U, paper, surf, oil, ink);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!insideCanvas(p, U)) return;

    bool clear = marksAlone(U);
    carnet::CompositeIn ci;
    ci.base = paperOnly ? float4(1.0f) : base.read(c);
    ci.paper = clear ? float3(1.0f) : carnet::paperAlbedo(U.surfaceKind, pa.z, pa.w);
    ci.lead = paperOnly ? float3(0.0f) : lead.read(c).xyz;
    ci.oilC = ol.xyz;
    ci.oilV = ol.w;
    ci.dryH = sf.z;
    ci.graphite = sf.x;
    ci.burnish = sf.y;
    float4 inkStain = paperOnly ? float4(0.0f) : stain.read(c);
    ci.stain = inkStain.xyz;
    ci.body = inkStain.w;
    ci.susp = wet.xyz;
    ci.water = wet.w;
    ci.moist = paperOnly ? 0.0f : saturate(coarseAt(field, p, U).z);
    ci.paperH = clear ? 0.5f : pa.x;
    ci.wc = height[i].y;
    ci.hl = height[i - 1].x;     ci.wl = height[i - 1].y;
    ci.hr = height[i + 1].x;     ci.wr = height[i + 1].y;
    ci.hu = height[i - side].x;  ci.wu = height[i - side].y;
    ci.hd = height[i + side].x;  ci.wd = height[i + side].y;

    float4 lit = carnet::composite(ci, U.surface, U.light.xyz);
    float3 srgb = carnet::linearToSrgb(lit.xyz);
    uint h = carnet::hash2i(p.x, p.y, 7u);
    float noise = (carnet::h01(h) + carnet::h01(carnet::hashU(h)) - 1.0f) / 255.0f;
    if (layered) {
        // A layered scrap: the paper's color (no grain: the layers are
        // pictures, not paint on it), the layers under the open one, the
        // open one as its transparent export lays it, the layers over it.
        // All premultiplied, in sRGB, as a PSD's layers combine.
        float3 col = carnet::linearToSrgb(carnet::paperAlbedo(U.surfaceKind, pa.z, pa.w));
        float4 under = layersUnder.read(c);
        col = col * (1.0f - under.w) + under.xyz;
        if (!paperOnly) {
            float3 m = saturate(srgb);
            float a = max(saturate(lit.w), 1.0f - min(m.x, min(m.y, m.z)));
            float k = saturate(U.layerOpacity) * layerClipShown(p, U, layerClip);
            col = max(m - float3(1.0f - a), float3(0.0f)) * k + (1.0f - a * k) * col;
            float4 over = layersOver.read(c);
            col = over.xyz + (1.0f - over.w) * col;
        }
        display.write(carnet::f4(clamp(col + float3(noise), float3(0.0f), float3(1.0f)), 1.0f), c);
        return;
    }
    // Triangular dither so smooth washes do not band in 8 bits (not for a
    // transparent export, where untouched paper must stay exactly white).
    float dither = clear ? 0.0f : noise;
    // Alpha: opaque on screen; for an export, how much the paper is hidden.
    display.write(carnet::f4(clamp(srgb + float3(dither), float3(0.0f), float3(1.0f)), clear ? lit.w : 1.0f), c);
}

// ---------------------------------------------------------------------------
// Floodfill: the other layers of a project, composed on the GPU (see
// CarnetLayerInkUniforms).
// ---------------------------------------------------------------------------
kernel void k_inkTake(constant CarnetLayerInkUniforms& L      [[buffer(0)]],
                      texture2d<float, access::read> display  [[texture(TEX_DISPLAY)]],
                      texture2d<float, access::write> ink     [[texture(TEX_LAYER_INK)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= ink.get_width() || gid.y >= ink.get_height()) return;
    int2 c = carnet::toI2(gid) + carnet::i2(int(L.rect.x), int(L.rect.y));
    ink.write(carnet::f4(display.read(carnet::toU2(c)).w, 0.0f, 0.0f, 0.0f), gid);
}

struct LayerInkVertexOut {
    float4 position [[position]];
};

vertex LayerInkVertexOut v_layerInk(uint vid [[vertex_id]],
                                    constant CarnetLayerInkUniforms& L [[buffer(0)]])
{
    // A strip of four corners over rect.
    float2 t = carnet::f2(float(vid & 1u), float((vid >> 1) & 1u));
    float2 p = L.rect.xy + (L.rect.zw - L.rect.xy) * t;
    LayerInkVertexOut o;
    o.position = carnet::f4(p.x / L.target.x * 2.0f - 1.0f, 1.0f - p.y / L.target.y * 2.0f, 0.0f, 1.0f);
    return o;
}

fragment float4 f_layerInk(LayerInkVertexOut in               [[stage_in]],
                           constant CarnetLayerInkUniforms& L [[buffer(0)]],
                           texture2d<float, access::read> ink [[texture(0)]])
{
    // The target pixel's centre, less rect's corner: the texture's pixel.
    int2 q = carnet::toI2(in.position.xy - L.rect.xy);
    q = carnet::i2(clamp(q.x, 0, int(ink.get_width()) - 1), clamp(q.y, 0, int(ink.get_height()) - 1));
    float k = ink.read(carnet::toU2(q)).x * L.color.w;
    return carnet::f4(L.color.xyz * k, k);
}

fragment float4 f_layerClip(LayerInkVertexOut in                [[stage_in]],
                            constant CarnetLayerInkUniforms& L  [[buffer(0)]],
                            texture2d<float, access::read> ink  [[texture(0)]],
                            texture2d<float, access::read> base [[texture(1)]])
{
    int2 q = carnet::toI2(in.position.xy - L.rect.xy);
    q = carnet::i2(clamp(q.x, 0, int(ink.get_width()) - 1), clamp(q.y, 0, int(ink.get_height()) - 1));
    // The same canvas pixel in the clipping layer's ink.
    int2 b = q + carnet::toI2(L.unused) - carnet::toI2(L.color.xy);
    float m = 0.0f;
    if (b.x >= 0 && b.y >= 0 && b.x < int(base.get_width()) && b.y < int(base.get_height())) {
        m = base.read(carnet::toU2(b)).x;
    }
    float outside = saturate(L.color.z);
    float k = ink.read(carnet::toU2(q)).x * (outside + (1.0f - outside) * m);
    return carnet::f4(k, k, k, k);
}

fragment float4 f_layerTone(LayerInkVertexOut in               [[stage_in]],
                            constant CarnetLayerInkUniforms& L [[buffer(0)]],
                            constant float* tone               [[buffer(1)]],
                            texture2d<float, access::read> ink [[texture(0)]])
{
    int2 q = carnet::toI2(in.position.xy - L.rect.xy);
    q = carnet::i2(clamp(q.x, 0, int(ink.get_width()) - 1), clamp(q.y, 0, int(ink.get_height()) - 1));
    float k = tonedInk(ink.read(carnet::toU2(q)).x, tone);
    return carnet::f4(k, k, k, k);
}

// ---------------------------------------------------------------------------
// Present: draw the display texture into the view, aspect-fit.
// ---------------------------------------------------------------------------
struct DisplayVertexOut {
    float4 position [[position]];
};

vertex DisplayVertexOut v_display(uint vid [[vertex_id]])
{
    // One triangle that covers the whole viewport.
    float2 p = carnet::f2(float((vid << 1) & 2u), float(vid & 2u));
    DisplayVertexOut o;
    o.position = carnet::f4(p.x * 2.0f - 1.0f, 1.0f - p.y * 2.0f, 0.0f, 1.0f);
    return o;
}

// Bilinear taps averaged over a screen pixel's footprint (n x n).
static inline float4 displayTap(texture2d<float, access::sample> image, float2 cp, float2 size,
                                float footprint, int n)
{
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    if (n == 1) return image.sample(s, cp / size);
    float4 acc = float4(0.0f);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 o = (carnet::f2(float(i), float(j)) + 0.5f) / float(n) - 0.5f;
            acc += image.sample(s, (cp + o * footprint) / size);
        }
    }
    return acc / float(n * n);
}

// The share of a screen pixel's footprint (n x n points of it) that the
// background pattern covers.
static inline float overlayCover(float4 b, float2 cp, float footprint, int n)
{
    float acc = 0.0f;
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 o = (carnet::f2(float(i), float(j)) + 0.5f) / float(n) - 0.5f;
            acc += carnet::backgroundPattern(b, cp + o * footprint);
        }
    }
    return acc / float(n * n);
}

fragment float4 f_display(DisplayVertexOut in                     [[stage_in]],
                          constant CarnetDisplayUniforms& D        [[buffer(0)]],
                          constant CarnetPieceWarp& W              [[buffer(1)]],
                          constant float* tone                     [[buffer(2)]],
                          texture2d<float, access::sample> image  [[texture(0)]],
                          texture2d<float, access::sample> paperOnly [[texture(1)]],
                          texture2d<float, access::sample> marks  [[texture(2)]],
                          texture2d<float, access::sample> pBase  [[texture(3)]],
                          texture2d<float, access::sample> pSurf  [[texture(4)]],
                          texture2d<float, access::sample> pStain [[texture(5)]],
                          texture2d<float, access::sample> pLead  [[texture(6)]],
                          texture2d<float, access::sample> under  [[texture(7)]],
                          texture2d<float, access::sample> pTear  [[texture(8)]],
                          texture2d<float, access::sample> gBase  [[texture(9)]],
                          texture2d<float, access::sample> gTear  [[texture(10)]],
                          texture2d<float, access::sample> pOil   [[texture(11)]],
                          texture2d<float, access::sample> over   [[texture(12)]])
{
    // Past the canvas: the gutter's grey, or clear over the background
    // sheet (premultiplied either way).
    const float4 gutter = D.gutter;
    // The page may be turned on screen: everything below works on the
    // point as it would be with the page square to the screen.
    float2 pos = in.position.xy;
    if (D.turn.x != 0.0f || D.turn.y != 0.0f) {
        float2 d = pos - D.turnPivot;
        pos = D.turnPivot + carnet::f2(D.turn.x * d.x + D.turn.y * d.y, -D.turn.y * d.x + D.turn.x * d.y);
    }
    float2 cp = (pos - D.offset) / D.scale;
    if (cp.x < 0.0f || cp.y < 0.0f || cp.x >= D.canvasSize.x || cp.y >= D.canvasSize.y) {
        return D.backdrop > 0.5f ? float4(0.0f) : gutter;
    }
    if (D.backdrop > 0.5f) {
        // The background sheet: the marks (composited on white, alpha =
        // how much they hide what is under them) over its picture (its
        // color), as the move preview lays them over the paper.
        // Transparent media multiply, opaque paint covers; where the
        // picture is clear, so is the sheet. Premultiplied for the layer.
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float4 m = image.sample(s, cp / D.canvasSize);
        float4 t = under.sample(s, cp / D.canvasSize);
        float3 rgb = carnet::lerp(t.xyz * m.xyz, m.xyz, saturate(m.w));
        return carnet::f4(rgb * t.w, t.w);
    }
    // A canvas larger than the view is shown smaller than its pixels:
    // average an n x n grid of bilinear taps over the screen pixel's
    // footprint instead of skipping canvas pixels (which would alias).
    float footprint = 1.0f / max(D.scale, 1e-3f);
    int n = clamp(int(ceil(footprint - 0.01f)), 1, 4);
    float4 c;
    if (D.moving < 0.5f) {
        c = displayTap(image, cp, D.canvasSize, footprint, n);
    } else {
        // Dragging with the move tool: the marks (composited on white, alpha =
        // paint hiding the paper) slide over the paper, which stays put.
        // Transparent media multiply; opaque paint covers.
        c = displayTap(paperOnly, cp, D.canvasSize, footprint, n);
        float2 q = cp - D.shift;
        if (q.x >= 0.0f && q.y >= 0.0f && q.x < D.canvasSize.x && q.y < D.canvasSize.y) {
            float4 m = displayTap(marks, q, D.canvasSize, footprint, n);
            if (D.print > 0.5f) {
                // Floodfill: the marks' coverage (grey on white, alpha =
                // coverage) slides in the open group's color.
                c = carnet::f4(carnet::lerp(c.xyz, D.inkColor.xyz, tonedInk(saturate(m.w), tone) * D.inkColor.w), 1.0f);
            } else if (D.layers > 0.5f) {
                // A layered scrap: the open layer slides as k_composite
                // lays it (over the paper and the layers under it, which
                // stay put), the layers over it stay on top below.
                float a = max(saturate(m.w), 1.0f - min(m.x, min(m.y, m.z)));
                c = carnet::f4(max(m.xyz - float3(1.0f - a), float3(0.0f)) + (1.0f - a) * c.xyz, 1.0f);
            } else {
                c = carnet::f4(carnet::lerp(c.xyz * m.xyz, m.xyz, saturate(m.w)), 1.0f);
            }
        }
        if (D.layers > 0.5f) {
            float4 o = displayTap(over, cp, D.canvasSize, footprint, n);
            c = carnet::f4(o.xyz + (1.0f - o.w) * c.xyz, 1.0f);
        }
    }
    if (D.guide > 0.5f) {
        // The guide, over the canvas and under a floating piece: an image
        // laid at its opacity, its colors or (tinted) its darks in the
        // tint and its lights white. Shown only, never drawn into the
        // canvas or an export.
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        constexpr sampler e(filter::linear, address::clamp_to_edge);
        float2 d = cp - D.guideCenter;
        float2 q = carnet::f2(dot(D.guideAxisX, d), dot(D.guideAxisY, d)) + D.guideSize * 0.5f;
        if (q.x > -2.0f && q.y > -2.0f && q.x < D.guideSize.x + 2.0f && q.y < D.guideSize.y + 2.0f) {
            float2 uv = q / D.guideSize;
            float4 b = gBase.sample(s, uv) * gTear.sample(e, uv).x;
            float a = saturate(b.w) * saturate(D.guideOpacity);
            if (a > 0.0f) {
                float3 col = max(b.xyz, float3(0.0f)) / max(b.w, 1e-4f);
                if (D.guideTint.w > 0.5f) {
                    float L = saturate(dot(col, carnet::f3(0.2126f, 0.7152f, 0.0722f)));
                    col = carnet::lerp(D.guideTint.xyz, carnet::f3(1.0f, 1.0f, 1.0f), L);
                }
                float3 under = carnet::srgbToLinear(c.xyz);
                c = carnet::f4(carnet::linearToSrgb(carnet::lerp(under, col, a)), c.w);
            }
        }
    }
    if (D.floating > 0.5f) {
        // A piece floating over the canvas (being placed): folded as it
        // will be where it lands on other marks, over what is shown here.
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        float2 d = cp - D.pieceCenter;
        float2 q0 = carnet::f2(dot(D.pieceAxisX, d), dot(D.pieceAxisY, d)) + D.pieceSize * 0.5f;
        // Each copy that may be here, in the order they are placed.
        carnet::PieceCopies copies = carnet::pieceCopiesAt(q0, D.pieceSize, D.pieceStepX, D.pieceStepY, D.pieceGrid,
                                                         2.0f + D.pieceWarp + D.pieceJitterReach);
        for (int ky = copies.lo.y; ky <= copies.hi.y; ++ky)
        for (int kx = copies.lo.x; kx <= copies.hi.x; ++kx) {
            float2 off = D.pieceWarp > 0.0f ? W.offset[carnet::pieceCopyIndex(kx, ky, D.pieceGrid)] : float2(0.0f);
            float2 q = q0 - carnet::pieceCopyShift(kx, ky, D.pieceStepX, D.pieceStepY, off);
            q = carnet::pieceCopyLocal(q, W.pivot, carnet::pieceCopyJitter(kx, ky, D.pieceJitter, W.scale));
            if (q.x > -2.0f && q.y > -2.0f && q.x < D.pieceSize.x + 2.0f && q.y < D.pieceSize.y + 2.0f) {
                float2 uv = q / D.pieceSize;
                // What tearing has left of it (see samplePiece).
                constexpr sampler e(filter::linear, address::clamp_to_edge);
                float left = pTear.sample(e, uv).x;
                carnet::Piece piece;
                piece.base = pBase.sample(s, uv) * left;
                piece.surf = pSurf.sample(s, uv) * left;
                piece.stain = pStain.sample(s, uv) * left;
                piece.lead = pLead.sample(s, uv) * left;
                piece.oil = pOil.sample(s, uv) * left;
                int t = carnet::pieceCopyTint(kx, ky, D.pieceJitter, min(W.tintCount, CARNET_PIECE_TINTS_MAX));
                piece = carnet::pieceAdjusted(piece, D.pieceHue, t >= 0 ? W.tints[t] : D.pieceTint);
                if (!carnet::pieceIsEmpty(piece) && D.print > 0.5f) {
                    // Floodfill: as it will print, in the open group's color.
                    c = carnet::f4(carnet::lerp(c.xyz, D.inkColor.xyz, tonedInk(carnet::printPieceCoverage(piece), tone)), c.w);
                } else if (!carnet::pieceIsEmpty(piece)) {
                    float4 look = carnet::pieceLook(piece);
                    float3 under = carnet::srgbToLinear(c.xyz);
                    float3 out = max(look.xyz + under * look.w, float3(0.0f));
                    c = carnet::f4(carnet::linearToSrgb(out), c.w);
                }
            }
        }
    }
    if (D.fold > 0.5f) {
        // A notebook page's fold: a gray line down the middle, about 2.5
        // drawable pixels (a little over 1 point) wide with soft edges.
        // Shown only, never drawn into the canvas or an export.
        float dx = abs(pos.x - (D.offset.x + 0.5f * D.canvasSize.x * D.scale));
        float a = 0.5f * saturate(1.75f - dx);
        c = carnet::f4(mix(c.xyz, float3(0.45f), a), c.w);
    }
    if (D.overlay.x > 0.5f) {
        // The background pattern over all of it, to draw by. Shown only,
        // never drawn into the canvas or an export.
        float a = overlayCover(D.overlay, cp, footprint, n);
        c = carnet::f4(carnet::lerp(c.xyz, carnet::backgroundRuleColor(D.overlay, c.xyz), a), c.w);
    }
    // The canvas's edge: where it lies on screen, cut to D.frame when one
    // is given (the renderer gives the page's own place, so nothing is cut
    // and a zoomed page spreads under the bars). Outside is the gutter,
    // with rounded corners when asked (antialiased).
    float2 lo = D.offset, hi = D.offset + D.canvasSize * D.scale;
    if (D.frame.z > D.frame.x) {
        lo = max(lo, D.frame.xy);
        hi = min(hi, D.frame.zw);
    }
    {
        float2 halfSize = max(0.5f * (hi - lo), float2(0.0f));
        float2 centre = 0.5f * (lo + hi);
        float r = min(max(D.radius, 0.0f), min(halfSize.x, halfSize.y));
        float2 q = abs(pos - centre) - (halfSize - r);
        float d = length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - r;
        c = mix(c, gutter, saturate(d + 0.5f));
    }
    return c;
}

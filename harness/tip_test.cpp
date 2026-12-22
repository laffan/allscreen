// An imported brush (a Procreate brush file): the tip's shape stamped and
// turned, its grain lying on the paper or dragged along by the tip, pressure
// on size and opacity, how a stroke builds up (Procreate's blends, flow,
// glazes, wet edges and bleed), and the inverted brush, through the CPU
// mirror of k_tip and k_invert. Writes a sheet of strokes to the directory given as
// the first argument (PPM).
#include "engine.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <functional>
#include <string>

using namespace carnet;

namespace {

int failures = 0;

void check(bool passes, const char* message)
{
    std::printf("%s %s\n", passes ? "ok  " : "FAIL", message);
    if (!passes) ++failures;
}

// A straight stroke from a to b, dabs `step` apart; `pressure(t)` over
// t = 0..1 along it.
std::vector<CarnetDab> stroke(float2 a, float2 b, float step, std::function<float(float)> pressure,
                              float seed = 0.37f)
{
    std::vector<CarnetDab> dabs;
    float len = length(b - a);
    float2 dir = (b - a) / std::max(len, 1e-3f);
    float travel = 0;
    for (float s = 0; s <= len; s += step) {
        CarnetDab d{};
        d.pos = a + dir * s;
        d.dir = dir;
        d.azimuth = f2(0.6f, 0.8f);
        d.altitude = 1.2f;
        d.pressure = pressure(s / std::max(len, 1.0f));
        d.ds = s > 0 ? step : 0;
        d.dt = step / 400.0f;
        d.speed = 400;
        d.reservoir = 1;
        d.seed = seed;
        d.travel = travel;
        travel += d.ds;
        dabs.push_back(d);
    }
    return dabs;
}

CarnetTipParams roundTip()
{
    CarnetTipParams P{};
    P.opacity = 1;
    P.roundness = 1;
    P.hardness = 0.8f;
    P.grainScale = 1;
    P.grainSize = f2(64, 64);
    P.grainBlend = 1;
    P.flow = 1;
    P.serial = 1;
    P.alphaThreshold = -1;
    return P;
}

// The next stroke: its amount starts afresh (Renderer.nextTipStroke).
void nextStroke(Engine& e) { e.tipParams.serial += 1; }

void setup(Engine& e, int w, int h, float radius)
{
    e.init(w, h, CARNET_SURFACE_FLAT, 264.0f / 25.4f, 1.0f);
    e.U.tool = CarnetToolParams{};
    e.U.tool.kind = CARNET_TOOL_IMPORTED;
    e.U.tool.radius = radius;
    e.U.tool.color = f4(0.02f, 0.02f, 0.03f, 1.0f);
    e.U.tool.load = 1;
    e.tipParams = roundTip();
    e.tipShape.init(1, 1);
    e.tipGrain.init(1, 1);
}

// A shape image: a bar along x, `thick` of the height, white on black.
Tex4 barShape(int n, float thick)
{
    Tex4 t;
    t.init(n, n);
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) {
            float v = std::abs((y + 0.5f) / n - 0.5f) < thick * 0.5f ? 1.0f : 0.0f;
            t.write(float4(v), x, y);
        }
    return t;
}

// A grain image: squares of light and dark, `cell` pixels each.
Tex4 checker(int n, int cell)
{
    Tex4 t;
    t.init(n, n);
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) t.write(float4(((x / cell + y / cell) & 1) ? 1.0f : 0.0f), x, y);
    return t;
}

float density(const Engine& e, int x, int y) { return e.stain.read(x, y).x; }

// How many pixels across (along a column, or a row with `rows`) hold ink.
int extent(const Engine& e, int at, int from, int to, bool rows = false)
{
    int n = 0;
    for (int i = from; i < to; ++i) {
        float d = rows ? density(e, i, at) : density(e, at, i);
        if (d > 0.05f) ++n;
    }
    return n;
}

void save(const Engine& e, const std::string& dir, const char* name)
{
    if (dir.empty()) return;
    // As the app shows it: the ink's print cover, here black on white.
    std::vector<uint8_t> rgb;
    for (int y = 0; y < e.H; ++y)
        for (int x = 0; x < e.W; ++x)
            rgb.insert(rgb.end(), 3, uint8_t(std::lround(255.0f * (1.0f - printInk(e.stain.read(x, y).xyz)))));
    std::string path = dir + "/" + name + ".ppm";
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return;
    std::fprintf(f, "P6\n%d %d\n255\n", e.W, e.H);
    std::fwrite(rgb.data(), 1, rgb.size(), f);
    std::fclose(f);
}

auto full = [](float) { return 1.0f; };

// The density of the brush's ink where it covers `m` of a pixel.
float inkAt(const Engine& e, float m) { return markerPrintDensity(markerDensity(e.U.tool.color.xyz), m).x; }

// One dab, as a tap leaves it.
std::vector<CarnetDab> tap(float2 at)
{
    std::vector<CarnetDab> d = stroke(at, at + f2(4, 0), 1.0f, full);
    d.resize(1);
    return d;
}

void roundAndOpacity()
{
    Engine e;
    setup(e, 160, 64, 10);
    e.tip(stroke(f2(20, 32), f2(140, 32), 1.0f, full));
    float solid = inkAt(e, 1.0f);
    check(std::abs(density(e, 80, 32) - solid) < 0.02f * solid, "a round tip lays the ink's full density on its line");
    int across = extent(e, 80, 0, 64);
    check(across >= 18 && across <= 22, "and is as wide as the tip");
    check(density(e, 80, 32 + 14) == 0.0f, "nothing past its edge");

    // Half opacity: half the cover, and a second stroke over it no denser.
    Engine h;
    setup(h, 160, 64, 10);
    h.tipParams.opacity = 0.5f;
    auto s = stroke(f2(20, 32), f2(140, 32), 1.0f, full);
    h.tip(s);
    float half = inkAt(h, 0.5f);
    check(std::abs(density(h, 80, 32) - half) < 0.02f * half, "at half opacity, half the cover");
    h.tip(stroke(f2(140, 33), f2(20, 33), 1.0f, full));
    check(std::abs(density(h, 80, 32) - half) < 0.02f * half, "the stroke going back over itself does not build past its opacity");
    nextStroke(h);
    h.tip(stroke(f2(140, 33), f2(20, 33), 1.0f, full));
    float twice = inkAt(h, 0.75f);
    check(std::abs(density(h, 80, 32) - twice) < 0.02f * twice, "a second stroke covers half of what is left");

    // Size and opacity follow pressure.
    Engine p;
    setup(p, 160, 64, 10);
    p.tipParams.sizePressure = 1;
    p.tipParams.minSize = 0.2f;
    p.tipParams.opacityPressure = 1;
    p.tip(stroke(f2(10, 32), f2(150, 32), 1.0f, [](float t) { return 0.15f + 0.85f * t; }));
    check(extent(p, 30, 0, 64) < extent(p, 140, 0, 64), "pressed harder, the tip is wider");
    check(density(p, 30, 32) < density(p, 140, 32), "and darker");
}

void shapeTurns()
{
    // A bar along the image's x. Turning with the stroke, it lies along
    // a vertical stroke too: thin across both. Not turning, it lies
    // across the vertical stroke: as wide as the tip.
    auto run = [](float rotation, int& across, int& alongV) {
        Engine e;
        setup(e, 200, 200, 16);
        e.tipShape = barShape(64, 0.25f);
        e.tipParams.hasShape = 1;
        e.tipParams.rotation = rotation;
        e.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
        e.tip(stroke(f2(100, 70), f2(100, 190), 1.0f, full));
        across = extent(e, 60, 0, 70);
        alongV = extent(e, 130, 60, 140, true);
    };
    int hFollow, vFollow, hFixed, vFixed;
    run(1.0f, hFollow, vFollow);
    run(0.0f, hFixed, vFixed);
    std::printf("     bar tip: follows stroke %d / %d px, fixed %d / %d px\n", hFollow, vFollow, hFixed, vFixed);
    check(hFollow <= 10 && vFollow <= 10, "turning with the stroke, the bar lies along each stroke");
    check(hFixed <= 10 && vFixed >= 28, "fixed, it lies across a stroke at right angles to it");

    // Inverted, the image's dark is the paint: the bar's two sides.
    Engine e;
    setup(e, 200, 80, 16);
    e.tipShape = barShape(64, 0.25f);
    e.tipParams.hasShape = 1;
    e.tipParams.shapeInvert = 1;
    e.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    check(density(e, 100, 40) == 0.0f && density(e, 100, 30) > 0.1f, "an inverted shape paints where its image is dark");
}

void grain()
{
    Engine e;
    setup(e, 200, 80, 18);
    e.tipGrain = checker(32, 8);
    e.tipParams.hasGrain = 1;
    e.tipParams.grainDepth = 1;
    e.tipParams.grainSize = f2(32, 32);
    e.tipParams.grainScale = 1;
    e.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    // Lying on the paper: the stroke shows the checks (dark squares empty).
    int lit = 0, dark = 0, n = 0;
    for (int y = 30; y < 50; ++y)
        for (int x = 60; x < 140; ++x) {
            bool white = (((x / 8) + (y / 8)) & 1) != 0;
            bool edge = x % 8 == 0 || x % 8 == 7 || y % 8 == 0 || y % 8 == 7;
            if (edge) continue;
            ++n;
            if (white && density(e, x, y) > 0.5f) ++lit;
            if (!white && density(e, x, y) < 0.05f) ++dark;
        }
    check(lit + dark > n * 9 / 10, "grain on the paper: the stroke shows it as a stencil");

    // Dragged with the tip, each dab's grain is in another place: the
    // stroke streaks along its length instead.
    Engine m;
    setup(m, 200, 80, 18);
    m.tipGrain = checker(32, 8);
    m.tipParams.hasGrain = 1;
    m.tipParams.grainDepth = 1;
    m.tipParams.grainSize = f2(32, 32);
    m.tipParams.grainScale = 1;
    m.tipParams.grainMovement = 1;
    m.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    float rowVar = 0;
    for (int y = 30; y < 50; ++y) {
        float lo = 1e9f, hi = 0;
        for (int x = 60; x < 140; ++x) { lo = std::min(lo, density(m, x, y)); hi = std::max(hi, density(m, x, y)); }
        rowVar = std::max(rowVar, hi - lo);
    }
    check(rowVar < 0.05f, "grain dragged with the tip: even along the stroke (streaks)");

    // Depth: half the grain's dark lets half the paint through.
    Engine d;
    setup(d, 200, 80, 18);
    d.tipGrain = checker(32, 8);
    d.tipParams.hasGrain = 1;
    d.tipParams.grainDepth = 0.5f;
    d.tipParams.grainSize = f2(32, 32);
    d.tipParams.grainScale = 1;
    d.tip(tap(f2(84, 40)));
    float half = inkAt(d, 0.5f);
    check(std::abs(density(d, 84, 36) - half) < 0.05f * half, "half depth: the grain's dark lets half of a dab through");
    // The next dab covers half of what that left.
    d.tip(tap(f2(84, 40)));
    float two = inkAt(d, 0.75f);
    check(std::abs(density(d, 84, 36) - two) < 0.05f * two, "and the next dab builds on it");

    // A stroke's dabs build up to its opacity and stop there, however they
    // are split into batches.
    Engine b, c;
    for (Engine* e : {&b, &c}) {
        setup(*e, 200, 80, 18);
        e->tipGrain = checker(32, 8);
        e->tipParams.hasGrain = 1;
        e->tipParams.grainDepth = 0.5f;
        e->tipParams.grainSize = f2(32, 32);
        e->tipParams.grainScale = 1;
        e->tipParams.opacity = 0.6f;
    }
    std::vector<CarnetDab> all = stroke(f2(20, 40), f2(180, 40), 1.0f, full);
    b.tip(all);
    for (size_t i = 0; i < all.size(); i += 7)
        c.tip(std::vector<CarnetDab>(all.begin() + i, all.begin() + std::min(i + 7, all.size())));
    float cap = inkAt(b, 0.6f), most = 0, apart = 0;
    for (int y = 10; y < 70; ++y)
        for (int x = 10; x < 190; ++x) {
            most = std::max(most, density(b, x, y));
            apart = std::max(apart, std::abs(density(b, x, y) - density(c, x, y)));
        }
    check(std::abs(density(b, 84, 36) - cap) < 0.02f * cap, "close dabs build up to the stroke's opacity");
    check(most < 1.01f * cap, "and not past it");
    std::printf("     split into batches: at most %.4f apart\n", apart);
    check(apart < 0.01f * cap, "the same however the dabs are batched");

    // No image (Procreate's own grain): the stand-in breaks the stroke up.
    Engine s;
    setup(s, 200, 80, 18);
    s.tipParams.grainDepth = 1;
    s.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    int empty = 0, solid = 0;
    float full1 = inkAt(s, 1.0f);
    for (int y = 34; y < 46; ++y)
        for (int x = 60; x < 140; ++x) {
            float v = density(s, x, y);
            if (v < 0.1f * full1) ++empty;
            if (v > inkAt(s, 0.75f)) ++solid;
        }
    std::printf("     stand-in grain: %d of %d pixels light, %d dense\n", empty, 12 * 80, solid);
    check(empty > 60 && solid > 60, "a missing grain has a stand-in: the stroke is broken up");
}

void inverted()
{
    Engine e;
    setup(e, 200, 80, 14);
    e.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    float before = density(e, 100, 40);
    e.U.tool.erase = 1;
    e.invert(stroke(f2(100, 5), f2(100, 75), 1.0f, full));
    float after = density(e, 100, 40);
    check(before > 0.5f && after < 0.1f * before, "the inverted imported brush takes its own ink");
    check(std::abs(density(e, 40, 40) - before) < 1e-3f, "and leaves what it did not cross");
}

// A pattern layer's copies of a dab: the tip, set at an angle of its own
// and strewn, is drawn as the copy of what the dab itself draws.
void patternCopies()
{
    auto make = [](Engine& e) {
        setup(e, 160, 160, 16);
        e.tipShape.init(64, 64);   // an L: no turn or mirror of it is itself
        for (int y = 0; y < 64; ++y)
            for (int x = 0; x < 64; ++x)
                e.tipShape.write(float4(x < 20 || (y > 44 && x < 50) ? 1.0f : 0.0f), x, y);
        e.tipParams.hasShape = 1;
        e.tipParams.angle = 0.4f;
        e.tipParams.rotation = 0.5f;
        e.tipParams.jitter = 0.3f;
        e.tipParams.scatter = 0.2f;
    };
    std::vector<CarnetDab> one = tap(f2(80, 80));
    one[0].dir = f2(0.8f, 0.6f);
    Engine e;
    make(e);
    e.tip(one);
    const float quarter = 1.5707963f;
    struct { const char* what; float a, b, c, d, turn; } copies[] = {
        {"turned a quarter", 0, -1, 1, 0, quarter},
        {"turned half", -1, 0, 0, -1, 2 * quarter},
        {"mirrored across", -1, 0, 0, 1, 2 * quarter + CARNET_TIP_MIRRORED},
        {"mirrored down", 1, 0, 0, -1, CARNET_TIP_MIRRORED},
    };
    for (auto& k : copies) {
        std::vector<CarnetDab> d = one;
        d[0].dir = f2(k.a * 0.8f + k.b * 0.6f, k.c * 0.8f + k.d * 0.6f);
        d[0].pad1 = k.turn;
        Engine m;
        make(m);
        m.tip(d);
        float most = 0, ink = 0;
        for (int y = 30; y < 130; ++y)
            for (int x = 30; x < 130; ++x) {
                float u = x + 0.5f - 80, v = y + 0.5f - 80;
                int tx = int(std::floor(80 + k.a * u + k.b * v)), ty = int(std::floor(80 + k.c * u + k.d * v));
                most = std::max(most, std::abs(density(e, x, y) - density(m, tx, ty)));
                ink = std::max(ink, density(e, x, y));
            }
        std::printf("     %s: at most %.4f apart, ink %.2f\n", k.what, most, ink);
        check(ink > 1 && most < 0.02f * ink, "a pattern's copy of a dab is the dab, turned or mirrored with it");
    }
}

// Images far larger than they are drawn, as Procreate's are (a 1024 px
// shape stamped 24 px across, a grain at a quarter its size).
void largeImages()
{
    // Inverted (dark on white, as Platypus's is): its white edge paints
    // nothing, so no square shows round the bar.
    Engine e;
    setup(e, 200, 80, 12);
    e.tipShape.init(1024, 1024);
    for (int y = 0; y < 1024; ++y)
        for (int x = 0; x < 1024; ++x)
            e.tipShape.write(float4(std::abs(y - 512) < 128 && std::abs(x - 512) < 400 ? 0.0f : 1.0f), x, y);
    e.tipParams.hasShape = 1;
    e.tipParams.shapeInvert = 1;
    e.tip(stroke(f2(40, 40), f2(160, 40), 1.0f, full));
    check(density(e, 100, 40) > 0.5f, "a large inverted shape paints its dark");
    float rim = 0;
    for (int y = 0; y < 80; ++y)
        if (std::abs(y - 40) > 6) rim = std::max(rim, density(e, 100, y));
    check(rim == 0.0f, "and leaves no outline of its square");

    // Single-pixel checks drawn at a quarter size. A Texturized grain,
    // sampled once where each pixel lies, averages to its mean: an even
    // tone, not the moire of picking one pixel in four. A Moving grain is
    // sampled at full size, as Procreate does, and keeps its contrast.
    for (int moving = 0; moving < 2; ++moving) {
        Engine g;
        setup(g, 200, 80, 18);
        g.tipGrain = checker(512, 1);
        g.tipParams.hasGrain = 1;
        g.tipParams.grainDepth = 1;
        g.tipParams.texturized = moving ? 0.0f : 1.0f;
        g.tipParams.grainSize = f2(512, 512);
        g.tipParams.grainScale = 0.23f;
        g.tip(tap(f2(100, 40)));
        float lo = 1e9f, hi = 0;
        for (int y = 34; y < 46; ++y)
            for (int x = 92; x < 108; ++x) { lo = std::min(lo, density(g, x, y)); hi = std::max(hi, density(g, x, y)); }
        float half = inkAt(g, 0.5f);
        std::printf("     fine grain drawn small (%s): %.3f to %.3f, half cover %.3f\n",
                    moving ? "moving" : "texturized", lo, hi, half);
        if (moving)
            check(hi - lo > 0.5f * half, "a fine Moving grain drawn small keeps its contrast");
        else
            check(hi - lo < 0.1f * half && std::abs(0.5f * (lo + hi) - half) < 0.1f * half,
                  "a fine Texturized grain drawn small is an even tone");
    }
}

// Procreate's own arithmetic, as its shaders have it.
void procreateMath()
{
    auto near = [](float a, float b) { return std::abs(a - b) < 1e-4f; };
    check(near(tipBlendChannel(1, 0.6f, 0.5f), 0.3f) && near(tipBlendChannel(8, 0.6f, 0.5f), 0.1f)
          && near(tipBlendChannel(7, 0.6f, 0.5f), 0.1f) && near(tipBlendChannel(2, 0.6f, 0.5f), 0.8f)
          && near(tipBlendChannel(19, 0.6f, 0.5f), 0.5f) && near(tipBlendChannel(0, 0.6f, 0.5f), 0.8f),
          "blends: multiply, linear burn, subtract, screen, darken, normal");
    check(near(tipBlendChannel(11, 0.25f, 0.5f), 0.25f) && near(tipBlendChannel(9, 0.25f, 0.5f), 0.5f)
          && near(tipBlendChannel(10, 0.75f, 0.5f), 0.5f) && near(tipBlendChannel(26, 0.25f, 0.5f), 0.5f)
          && near(tipBlendChannel(13, 0.6f, 0.5f), 0.6f),
          "overlay, colour dodge and burn, divide; a colour-only mode leaves it");
    // The grain's contrast and brightness before it is blended.
    check(near(tipBlendGrain(1, 1.0f, 0.75f, 1.0f, 1.0f, 0.0f), 1.0f)
          && near(tipBlendGrain(1, 1.0f, 0.5f, 1.0f, 0.0f, -0.25f), 0.25f)
          && near(tipBlendGrain(1, 1.0f, 0.0f, 0.5f, 0.0f, 0.0f), 0.5f),
          "the grain's contrast, brightness and depth");
    check(near(tipBlendGrain(27, 0.05f, 0.3f, 1.0f, 0.0f, 0.0f), 0.3f) && near(tipBlendGrain(27, 0.02f, 0.3f, 1.0f, 0.0f, 0.0f), 0.0f),
          "height: the grain pushes up through the shape");
    // How a stroke builds.
    CarnetTipParams P = roundTip();
    float A = 0;
    for (int i = 0; i < 4; ++i) A = tipAmount(A, 0.5f, 1.0f, P);
    check(near(A, 1.0f - 0.0625f), "each dab covers its share of what is left");
    P.maxTransfer = 1;
    A = 0;
    for (int i = 0; i < 4; ++i) A = tipAmount(A, 1.0f, 0.4f, P);
    check(near(A, 0.4f), "a glaze rises to its flow and no further");
    P.modulated = 1;
    A = 0.2f;
    check(near(tipAmount(A, 0.5f, 0.6f, P), 0.4f), "modulated, half the way to its flow");
    P = roundTip();
    P.wetEdges = 1;
    check(tipShown(1.0f, 0.5f, P) < 0.8f && tipShown(0.7f, 0.5f, P) > 0.95f && tipShown(0.0f, 0.5f, P) == 0.0f,
          "wet edges: a built-up middle holds back from its edge");
    P = roundTip();
    P.texturized = 1;
    P.grainDepth = 1;
    P.grainBlend = 3;   // add: the grain gives paint where the stroke has a little
    check(near(tipShown(0.5f, 0.4f, P), 0.9f) && near(tipShown(0.004f, 0.4f, P), 0.004f + 0.255f * 0.4f)
          && tipShown(0.0f, 1.0f, P) == 0.0f,
          "a Texturized grain adds paint only where the stroke has some");
    P = roundTip();
    P.alphaThreshold = 0.3f;
    check(tipShown(0.31f, 0.5f, P) == 1.0f && tipShown(0.29f, 0.5f, P) == 0.0f, "an alpha threshold: solid past it, nothing short of it");
    // A dual brush: its second brush's amount combined with the first's.
    P = roundTip();
    P.dualMode = 1;     // Normal: together
    check(near(tipShownDual(0.5f, 0.5f, 0.5f, P), 0.75f) && near(tipShownDual(0.0f, 0.6f, 0.5f, P), 0.6f),
          "Normal: the two together, the second showing where the first has none");
    P.dualMode = 7;     // Difference
    check(near(tipShownDual(0.6f, 0.2f, 0.5f, P), 0.4f) && near(tipShownDual(0.3f, 0.0f, 0.5f, P), 0.3f)
          && tipShownDual(0.0f, 0.7f, 0.5f, P) == 0.0f,
          "Difference: the second carves into the first, and shows nowhere outside it");
    P.dualMode = 10;    // Color Dodge
    check(near(tipShownDual(0.25f, 0.5f, 0.5f, P), 0.5f) && tipShownDual(0.0f, 0.9f, 0.5f, P) == 0.0f,
          "Color Dodge: the second darkens the first where it has some, and leaves its gaps");
    P.dualMode = 0;
    check(tipShownDual(0.4f, 0.9f, 0.5f, P) == tipShown(0.4f, 0.5f, P), "one brush: the second counts for nothing");
    {
        CarnetToolParams tool{};
        tool.radius = 10;
        CarnetDab d{};
        d.pressure = 0.6f;
        d.reservoir = 0.25f;
        d.dt = 0.7f;
        d.altitude = 0.5f;
        CarnetTipParams q = roundTip();
        q.dynamics = q.sizePressure = q.grainDepth = 1;
        q.dabOpacity = 0.8f;
        q.opacityPressure = -0.5f;
        q.depthMinimum = 0.2f;
        auto frame = tipFrame(d, tool, q);
        check(near(frame.r, 6) && near(frame.alpha, 0.7f) && near(frame.transfer, 0.7f)
              && near(frame.depth, 0.6f), "prepared stamp uses independent pressure inputs");
        q.speedFull = d.speed = 600;
        q.speedOpacity = 0.8f;
        check(near(tipFrame(d, tool, q).alpha, 0.42f), "continuous speed response at its midpoint");
        q.wetMix = 1;
        check(near(tipWetGrain(0.4f, 0.8f, q), 0.7f), "wet grain carries both moving and fixed detail");
    }
    // Speed > Opacity: faster, fainter.
    {
        CarnetToolParams T0{};
        T0.radius = 10;
        CarnetDab d{};
        d.pressure = 1;
        d.speed = 1200;
        CarnetTipParams Q = roundTip();
        float still = tipFrame(d, T0, Q).alpha;
        Q.speedOpacity = 0.8f;
        Q.speedFull = 2400;
        check(near(tipFrame(d, T0, Q).alpha, still * 0.6f), "speed opacity: half speed, 40% fainter at 80%");
        d.speed = 9000;
        check(near(tipFrame(d, T0, Q).alpha, still * 0.2f), "and past full speed, no fainter");
    }
    // Version 3: opacity by the square of the pressure, and speed.
    {
        CarnetToolParams T0{};
        T0.radius = 10;
        CarnetDab d{};
        d.pressure = d.dt = d.altitude = d.strokeTime = 1;
        auto alpha = [&](CarnetTipParams Q, float pressure, float speed) {
            d.reservoir = pressure;
            d.speed = speed;
            return tipFrame(d, T0, Q).alpha;
        };
        CarnetTipParams Q = roundTip();
        Q.dynamics = 3;
        Q.dabOpacity = Q.opacityPressure = 1;
        Q.speedFull = 4500;
        check(near(alpha(Q, 0.5f, 900), 0.25f) && near(alpha(Q, 0, 0), 0) && near(alpha(Q, 1, 9000), 1),
              "opacity goes by the square of the pressure");
        Q.speedOpacity = 0.6f;
        check(near(alpha(Q, 1, 0), 1) && near(alpha(Q, 1, 4500), 0.7f) && alpha(Q, 1, 1e6f) > 0.39f,
              "speed opacity: a fast stroke fainter by no more than its share");
        Q.speedOpacity = -0.6f;
        check(near(alpha(Q, 1, 0), 0.4f) && near(alpha(Q, 1, 1e6f), 1), "below 0, a slow stroke fainter");
        Q.speedOpacity = 0.6f;
        Q.maxTransfer = 1;
        check(alpha(Q, 0.1f, 500) > 0.7f && alpha(Q, 0.1f, 9000) < 0.05f && alpha(Q, 0, 0) < 1e-3f && near(alpha(Q, 1, 9000), 1),
              "a slow glaze is nearly full at a light touch, and lifts off to nothing");
        bool rises = true;
        for (int i = 0; i < 100; ++i) rises = rises && alpha(Q, i / 100.0f, 2000) <= alpha(Q, (i + 1) / 100.0f, 2000) + 1e-6f;
        check(rises, "a glaze never fades as pressure rises");
        Q.opacityPressure = 0;
        check(near(alpha(Q, 0.1f, 9000), 1), "no pressure opacity, no change with speed in a glaze");
        Q.opacityPressure = 1;
        Q.roundnessMinimum = 0.5f;
        alpha(Q, 0.4f, 500);
        check(near(tipFrame(d, T0, Q).roundness, clamp(Q.roundness, 0.05f, 1.0f) * 0.7f), "roundness still goes by the pressure alone");
        Q.dynamics = 2;
        Q.speedFull = 460;
        check(near(alpha(Q, 0.5f, 460), 0.35f), "version 2 strokes keep their opacity");
    }
    // The print: laid over what was there, whatever came between.
    float a = tipLay(0.2f, 0.0f, 0.3f), b = tipLay(a, 0.3f, 0.8f), c = tipLay(0.2f, 0.0f, 0.8f);
    check(near(b, c) && near(c, 1.0f - 0.8f * 0.2f), "laid in steps or at once, the same");
    check(near(tipLay(b, 0.8f, 0.6f), tipLay(0.2f, 0.0f, 0.6f)), "and as wet edges hold it back, back to less");
    float3 dark = f3(2.0f, 2.0f, 2.0f), light = f3(0.1f, 0.1f, 0.1f);
    float3 kept = tipPrint(dark, light, 0.5f, 0.9f);
    check(near(kept.x, 2.0f), "ink lighter than what is under it does not lighten it");
    float3 own = markerPrintDensity(light, 0.9f), back = tipPrint(own, light, 0.9f, 0.6f);
    check(near(back.x, markerPrintDensity(light, 0.6f).x), "but the stroke's own ink can go back");
    // Repeated wet bristles and deep Colour Dodge grain, including old recordings.
    {
        CarnetToolParams tool{};
        tool.radius = 10;
        CarnetDab dab{};
        dab.dir = f2(1, 0);
        dab.pressure = dab.dt = 1;
        dab.reservoir = 0.25f;
        CarnetTipParams q = roundTip();
        q.dynamics = 5;
        q.hasShape = q.hasGrain = q.dabOpacity = 1;
        q.grainDepth = 0.85f;
        q.dualMode = CARNET_TIP_NORMAL;
        q.wetMix = 0.66f;
        q.grainBrightness = 0.75f;
        auto light = tipFrame(dab, tool, q);
        dab.reservoir = 1;
        auto firm = tipFrame(dab, tool, q);
        check(light.transfer > 0 && light.transfer < firm.transfer && firm.transfer < 1,
              "pressure raises wet bristle flow without flooding the grain");
        auto relief = [&](TipFrame frame) {
            return tipDab(frame.c, frame, q, 1, 0.9f, 1) - tipDab(frame.c, frame, q, 1, 0.3f, 1);
        };
        check(relief(firm) > 0.4f, "raw grain survives clipped Multiply brightness");
        float paper = tipWetGrain(0.2f, 0.9f, q);
        q.texturized = 1;
        check(near(tipFrame(dab, tool, q).transfer, 1), "stationary grain keeps full flow");
        q.texturized = 0;
        q.dynamics = 4;
        check(paper > tipWetGrain(0.2f, 0.9f, q), "wet bristles keep more of the paper texture");
        auto old = tipFrame(dab, tool, q);
        check(near(old.transfer, 1) && near(relief(old), 0), "version 4 keeps wet grain and flow");
        q.dynamics = 5;
        q.secondPass = q.maxTransfer = 1;
        check(near(tipFrame(dab, tool, q).transfer, 1), "wet glaze keeps full flow");

        q.secondPass = q.maxTransfer = q.wetMix = 0;
        q.dualMode = CARNET_TIP_DODGE;
        q.speedFull = 4500;
        q.speedOpacity = q.depthMinimum = 0.9f;
        q.grainDepth = 1;
        q.grainBlend = 8;
        auto slow = tipFrame(dab, tool, q);
        dab.speed = 5000;
        auto fast = tipFrame(dab, tool, q);
        check(fast.depth > 0.98f && fast.transfer < slow.transfer, "fast Linear Burn keeps paper gaps");
        q.depthMinimum = 0;
        check(near(tipFrame(dab, tool, q).transfer, 1), "shallow grain keeps full flow");
        q.depthMinimum = 0.9f;
        q.secondPass = 1;
        q.grainBlend = 20;
        auto mask = tipFrame(dab, tool, q);
        check(mask.depth > 0.98f && mask.transfer < 1, "Hard Mix mask preserves grain");
        q.dynamics = 4;
        auto original = tipFrame(dab, tool, q);
        check(near(original.depth, 0.9f) && near(original.transfer, 1), "version 4 keeps original Colour Dodge");
    }
    // Bleed: light pressure lets only the shape's light through.
    P = roundTip();
    P.bleedPressure = 1;
    CarnetToolParams T{};
    T.radius = 10;
    CarnetDab d{};
    d.dir = f2(1, 0);
    d.pressure = 0.5f;
    TipFrame f = tipFrame(d, T, P);
    check(near(f.bleed * 0.5f + f.bleedOffset, 0.0f) && f.bleed * 0.56f + f.bleedOffset >= 1.0f,
          "full bleed at half pressure: what is under half is lost, the rest solid");
    d.pressure = 1;
    f = tipFrame(d, T, P);
    check(f.bleed * 0.05f + f.bleedOffset >= 1.0f - 1e-4f && f.bleedOffset == 0.0f, "and pressed fully, a crisp, solid stamp");
    P.bleedPressure = 0;
    d.pressure = 0.3f;
    f = tipFrame(d, T, P);
    check(near(f.bleed, 1.0f) && near(f.bleedOffset, 0.0f), "no bleed: the shape as it is");
}

// A stroke as Procreate builds it: a glaze holds at its flow, wet edges
// ring a wide stroke, a white ink over dark paper leaves it.
void buildUp()
{
    Engine g;
    setup(g, 200, 80, 14);
    g.tipParams.maxTransfer = 1;
    g.tipParams.flow = 0.4f;
    g.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    g.tip(stroke(f2(180, 41), f2(20, 41), 1.0f, full));
    float glaze = inkAt(g, 0.4f);
    check(std::abs(density(g, 100, 40) - glaze) < 0.03f * glaze, "a glaze stroke holds at its flow, gone over or not");

    Engine w;
    setup(w, 200, 80, 24);
    w.tipParams.wetEdges = 1;
    w.tipParams.hardness = 0;
    w.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    float middle = density(w, 100, 40), ring = 0;
    for (int y = 40; y < 70; ++y) ring = std::max(ring, density(w, 100, y));
    std::printf("     wet edges: middle %.3f, ring %.3f\n", middle, ring);
    check(ring > 1.15f * middle, "wet edges: the stroke's edge is darker than its middle");

    Engine k;
    setup(k, 200, 80, 14);
    k.tip(stroke(f2(20, 40), f2(180, 40), 1.0f, full));
    float dark = density(k, 100, 40);
    nextStroke(k);
    k.U.tool.color = f4(0.98f, 0.98f, 0.98f, 1.0f);
    k.tip(stroke(f2(100, 10), f2(100, 70), 1.0f, full));
    check(density(k, 100, 40) >= dark - 1e-3f, "a light ink does not lighten a dark one");
}

// The sheet: a round tip; a turning bar; grain on the paper; grain
// dragged; the stand-in grain; pressure on size and opacity.
void sheet(const std::string& dir)
{
    if (dir.empty()) return;
    Engine e;
    setup(e, 640, 300, 14);
    auto wave = [](float x0, float x1, float y, float amp) {
        std::vector<CarnetDab> all;
        float px = x0, py = y, travel = 0;
        for (float x = x0 + 1; x <= x1; x += 1.0f) {
            float yy = y + amp * std::sin((x - x0) / 40.0f);
            float2 dir = f2(x - px, yy - py);
            float l = length(dir);
            CarnetDab d{};
            d.pos = f2(x, yy);
            d.dir = dir / l;
            d.azimuth = f2(0.6f, 0.8f);
            d.pressure = 0.25f + 0.75f * std::sin(3.14159f * (x - x0) / (x1 - x0));
            d.ds = l;
            d.dt = l / 400;
            d.speed = 400;
            d.seed = 0.4f;
            d.travel = travel;
            travel += l;
            px = x; py = yy;
            all.push_back(d);
        }
        return all;
    };
    e.tip(wave(20, 300, 40, 12));
    e.tipShape = barShape(64, 0.3f);
    e.tipParams.hasShape = 1;
    e.tipParams.rotation = 1;
    e.tip(wave(340, 620, 40, 12));
    e.tipParams.hasShape = 0;
    e.tipGrain = checker(32, 4);
    e.tipParams.hasGrain = 1;
    e.tipParams.grainDepth = 0.9f;
    e.tipParams.grainSize = f2(32, 32);
    e.tip(wave(20, 300, 130, 12));
    e.tipParams.grainMovement = 0.8f;
    e.tip(wave(340, 620, 130, 12));
    e.tipParams.hasGrain = 0;
    e.tipParams.grainMovement = 0;
    e.tip(wave(20, 300, 220, 12));
    e.tipParams.grainDepth = 0;
    e.tipParams.sizePressure = 1;
    e.tipParams.minSize = 0.1f;
    e.tipParams.opacityPressure = 0.7f;
    // A glaze (Procreate's Light Glaze), so its dabs' opacity shows: an
    // ordinary stroke runs up to full where its dabs crowd.
    e.tipParams.maxTransfer = 1;
    e.U.tool.color = f4(0.05f, 0.12f, 0.5f, 1.0f);
    e.tip(wave(340, 620, 220, 12));
    save(e, dir, "imported");
}

} // namespace

int main(int argc, char** argv)
{
    std::string dir = argc > 1 ? argv[1] : "";
    roundAndOpacity();
    shapeTurns();
    grain();
    procreateMath();
    buildUp();
    inverted();
    patternCopies();
    largeImages();
    sheet(dir);
    if (failures) std::printf("%d failed\n", failures);
    return failures ? 1 : 0;
}

// Drive the actual input resampler, tile membership and delayed wet feedback.
import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

func sample(_ x: Float, _ y: Float, _ time: Double, force: Float = 0.35) -> StylusSample {
    StylusSample(position: SIMD2(x, y), force: force, altitude: 1.4,
                 azimuth: SIMD2(1, 0), timestamp: time)
}

let ink = BrushConfig(kind: .ink, radius: 14, load: 1)
let engine = StrokeEngine()
engine.begin(sample(20, 30, 0, force: 0), config: ink)
let first = engine.drainDabs()
require(first.isEmpty, "a brush lays no bead at touchdown")
for i in 1...24 {
    engine.add(sample(20 + Float(i), 30, Double(i) / 240))
    if i.isMultiple(of: 2) { engine.tick(now: Double(i) / 240) }
}
engine.tick(now: 0.15)
let pool = engine.drainDabs().last!
require(pool.pos == SIMD2(44, 30), "pool at the latest tip")
engine.tick(now: 0.175)
let dwell = engine.drainDabs()
require(dwell.count == 1 && dwell[0].ds == 0 && abs(dwell[0].dt - 0.025) < 1e-5, "dwell counted once")
engine.add(sample(45, 30, 0.18))
engine.end(sample(45.6, 30, 0.184))
let tail = engine.drainDabs()
require(tail.last?.pos == SIMD2(45.6, 30), "stroke finishes at lift")
require(abs(tail.reduce(0) { $0 + $1.dt } - 0.009) < 1e-5, "resuming does not redeposit time spent paused")

// A brush that rests briefly after touchdown does not pool there, and its
// first moving dab does not count the rest as dwell. A tap still marks.
engine.begin(sample(50, 50, 0, force: 0.3), config: ink)
for i in 1...12 {
    engine.add(sample(50, 50, Double(i) / 240, force: 0.3))
    engine.tick(now: Double(i) / 240)
}
require(!engine.hasPendingDabs, "no pool during the touchdown grace")
for i in 1...12 { engine.add(sample(50 + Float(i), 50, 0.05 + Double(i) / 240, force: 0.3)) }
let moving = engine.drainDabs()
require(!moving.isEmpty && moving[0].dt < 0.02 && moving[0].pos.x > 50, "rest before moving is not dwell")
engine.end(nil)
_ = engine.drainDabs()
for kind in [ToolKind.ink, .oil] {
    engine.begin(sample(80, 80, 1, force: 0.3), config: BrushConfig(kind: kind, radius: 14, load: 1))
    require(!engine.hasPendingDabs, "no touchdown dab")
    engine.end(sample(80, 80, 1.02, force: 0.3))
    let tap = engine.drainDabs()
    require(tap.count == 1 && tap[0].ds > 0 && tap[0].dt > 0, "a tap leaves one dab")
}
// The tip wobbling as it lands lays nothing; the brush then opens from
// zero width over a short taper, and a redraw resuming mid-stroke does not.
for kind in [ToolKind.ink, .oil] {
    let brush = BrushConfig(kind: kind, radius: 40, load: 1)
    engine.begin(sample(200, 200, 0, force: 0.4), config: brush)
    for i in 1...16 {
        let wobble = SIMD2<Float>(i.isMultiple(of: 2) ? 0.8 : -0.7, i.isMultiple(of: 3) ? 0.6 : -0.5)
        engine.add(sample(200 + wobble.x, 200 + wobble.y, Double(i) / 240, force: 0.4))
        engine.tick(now: Double(i) / 240)
    }
    require(!engine.hasPendingDabs, "touchdown wobble lays no dabs")
    for i in 1...40 { engine.add(sample(200 + Float(i) * 2, 200, (16 + Double(i)) / 240, force: 0.4)) }
    engine.end(nil)
    let opening = engine.drainDabs()
    let full = opening.map(\.pressure).max()!
    require(opening[0].pressure < 0.25 * full && opening[0].pos.x > 200 + engine.touchdownDeadZone,
            "a brush opens from zero width past the dead zone")
    require(opening.contains { $0.pos.x > 200 + engine.touchdownDeadZone + engine.touchdownTaper && $0.pressure > 0.99 * full },
            "full width once past the taper")
    var resumed = brush
    resumed.resume = StrokeResume(reservoir: 0.8, travel: 300)
    engine.begin(sample(200, 200, 0, force: 0.4), config: resumed)
    for i in 1...6 { engine.add(sample(200 + Float(i) * 4, 200, Double(i) / 240, force: 0.4)) }
    engine.end(nil)
    require(engine.drainDabs().first.map { $0.pressure > 0.4 } == true, "a resumed stroke does not taper")
}
engine.begin(sample(20, 20, 0, force: 0), config: BrushConfig(kind: .pencil, radius: 4, load: 1))
require(engine.drainDabs().count == 1, "a pencil marks at first contact")
for i in 1...30 {
    engine.add(sample(20, 20, Double(i) / 240, force: 0.6))
    engine.tick(now: Double(i) / 240)
}
require(engine.drainDabs().contains { $0.pressure > 0.75 && $0.ds > 0 }, "pressure alone can make a graphite dot")
engine.tick(now: 1.0)
require(!engine.hasPendingDabs, "a resting pencil does not accumulate with time")

// A wide ink belly can travel for several refreshes within a single nominal
// spacing. It must follow real motion without emitting stationary pool dabs.
engine.begin(sample(10, 20, 0), config: BrushConfig(kind: .ink, radius: 80, load: 1))
_ = engine.drainDabs()
for i in 1...120 {
    engine.add(sample(10 + Float(i) * 0.08, 20, Double(i) / 240))
    if i.isMultiple(of: 2) { engine.tick(now: Double(i) / 240) }
}
let slow = engine.drainDabs()
require(!slow.isEmpty && slow.allSatisfy { $0.ds > 0 && $0.pos.x > 10 }, "slow drag stays under the tip")

// Ink over half load never runs dry (StrokeEngine.steadyInkLoad); up to
// half it drains with time and travel.
for (load, full) in [(Float(1), true), (Float(0.7), true), (Float(0.4), false)] {
    engine.begin(sample(10, 40, 0), config: BrushConfig(kind: .ink, radius: 14, load: load))
    for i in 1...480 {
        engine.add(sample(10 + Float(i) * 3, 40, Double(i) / 240))
        if i.isMultiple(of: 2) { engine.tick(now: Double(i) / 240) }
    }
    engine.end(nil)
    let lowest = engine.drainDabs().map { $0.reservoir }.min() ?? 0
    require(full ? lowest == 1 : lowest < 0.9, full ? "a steady ink load never drains" : "a partial ink load drains")
}

// Compare candidate pixel/dab tests on an identical native-resolution input
// burst. Count the legacy bounding rectangle and the actual tile bit masks.
let grid = CanvasTiles(width: 2732, height: 2048, side: 16)
var bins = DabBins(capacity: grid.count)
func compareBinning(_ dabs: [Dab]) {
    var rectangleTests = 0, tileTests = 0
    let oldReach = ink.radius * 1.5 + 3
    for start in stride(from: 0, to: dabs.count, by: 512) {
        let group = dabs[start..<min(start + 512, dabs.count)]
        let x0 = max(0, Int(floor(group.map { $0.pos.x }.min()! - oldReach)))
        let y0 = max(0, Int(floor(group.map { $0.pos.y }.min()! - oldReach)))
        let x1 = min(grid.width, Int(ceil(group.map { $0.pos.x }.max()! + oldReach)) + 1)
        let y1 = min(grid.height, Int(ceil(group.map { $0.pos.y }.max()! + oldReach)) + 1)
        rectangleTests += group.count * (x1 - x0) * (y1 - y0)
    }
    for start in stride(from: 0, to: dabs.count, by: UInt32.bitWidth) {
        let group = dabs[start..<min(start + UInt32.bitWidth, dabs.count)]
        var seen = Array(repeating: 0, count: group.count)
        for (bit, d) in group.enumerated() {
            grid.forEachTile(grid.contact(d, kind: .ink, radius: ink.radius)) {
                bins.insert(tile: $0, bit: UInt32(1) << bit)
            }
        }
        bins.drain { tile, mask in
            var bits = mask
            let width = min(grid.side, grid.width - tile % grid.columns * grid.side)
            let height = min(grid.side, grid.height - tile / grid.columns * grid.side)
            tileTests += width * height * bits.nonzeroBitCount
            while bits != 0 {
                seen[bits.trailingZeroBitCount] += 1
                bits &= bits - 1
            }
        }
        require(seen.allSatisfy { $0 > 0 }, "every in-bounds dab survives batching")
    }
    print("Ink burst: \(dabs.count) dabs, \(rectangleTests) rectangle vs \(tileTests) tile candidate tests")
    require(tileTests < rectangleTests / 2, "binning bounds the cost of a diagonal burst")
}

engine.begin(sample(120, 120, 0), config: ink)
for i in 1...8 { engine.add(sample(120 + Float(i) * 18, 120 + Float(i) * 12, Double(i) / 240)) }
engine.end(nil)
compareBinning(engine.drainDabs())

engine.begin(sample(10, 10, 0, force: 0.01), config: ink)
for i in 1...12 {
    engine.add(sample(i.isMultiple(of: 2) ? 10 : 2450, Float(40 + i * 20), Double(i) / 240, force: 0.01))
}
engine.end(nil)
let burst = engine.drainDabs()
require(burst.count > 4096 && burst.last?.pos == SIMD2(10, 280), "queued burst reaches final sample")
compareBinning(burst)

// Render-only frames can reuse a slot between two fluid steps. Stale feedback
// must never expire ink deposited after that step. Reset must reject old flags.
let edgeGrid = CanvasTiles(width: 151, height: 77, side: 16)
var clipped: [Int] = []
edgeGrid.forEachTile(PixelRect(x0: 150, y0: 76, x1: 151, y1: 77), margin: 1) { clipped.append($0) }
require(clipped == [edgeGrid.count - 1], "clip the lighting halo to the partial corner tile")
// Ink scheduling. Fresh ink steps every refresh with one ring of
// neighbours; settled wet tiles step only on slow ticks with a longer
// timestep; damp tiles update only coarse moisture; a slot with no
// submission retires nothing; feedback from before a reset is ignored.
let scheduler = InkScheduler(grid: grid, slots: 2)
let left = grid.columns + 1, right = 8 * grid.columns + 13
scheduler.markFresh(left, now: 10)
var plan = scheduler.plan(now: 10, slot: 0)
require(plan.fine.count == 9 && plan.fast.count == 9 && plan.fine.contains(left), "fresh ink steps with one ring of neighbours")
scheduler.markFresh(right, now: 10.01)
var fineFlags = Array(repeating: UInt8(0), count: grid.count)
var coarseFlags = Array(repeating: UInt8(0), count: grid.count)
func collect(_ slot: Int, _ now: Double) {
    fineFlags.withUnsafeBufferPointer { f in
        coarseFlags.withUnsafeBufferPointer { c in
            scheduler.collect(slot: slot, fineFlags: f.baseAddress!, coarseFlags: c.baseAddress!, now: now)
        }
    }
}
collect(1, 10.02)
plan = scheduler.plan(now: 10.02, slot: 1)
require(plan.fine.contains(left) && plan.fine.contains(right), "fresh tiles keep stepping before feedback arrives")
require(plan.fineDt.allSatisfy { $0 > 0 && $0 <= Float(InkScheduler.maxFastDt) }, "fast steps use the refresh interval")
fineFlags[plan.fine.firstIndex(of: left)!] = InkScheduler.wet
collect(1, 11)
plan = scheduler.plan(now: 11, slot: 0)
require(plan.fast.isEmpty && plan.fine.contains(left) && !plan.fine.contains(right), "settled wet ink steps on a slow tick; dry ink retires")
require(plan.fineDt[plan.fine.firstIndex(of: left)!] == Float(InkScheduler.maxSlowDt), "slow steps carry the elapsed time, capped")
fineFlags = Array(repeating: 0, count: grid.count)
coarseFlags = Array(repeating: 0, count: grid.count)
coarseFlags[plan.fine.firstIndex(of: left)!] = InkScheduler.moist
collect(0, 11.01)
require(scheduler.plan(now: 11.05, slot: 1).isEmpty, "nothing steps between slow ticks")
collect(1, 11.06)
plan = scheduler.plan(now: 11.2, slot: 0)
require(plan.fine.isEmpty && plan.coarseOnly == [left], "damp fibres update only on the coarse grid")
scheduler.reset()
coarseFlags = Array(repeating: InkScheduler.moist, count: grid.count)
collect(0, 11.3)
require(!scheduler.isActive, "reset discards older feedback")

// Ink strokes start mixing once they reach ink that was there before them.
var origin = TileSet(capacity: grid.count)
scheduler.markFresh(left, now: 12)
scheduler.snapshotTracked(into: &origin)
require(origin.contains(left) && origin.contains(left + 1) && !origin.contains(right),
        "the pre-stroke snapshot holds wet tiles and their halo only")

// Transparent export: white paper vanishes, a grey glaze keeps its look
// over white, and opaque white paint stays opaque.
var px: [UInt8] = [255, 255, 255, 0,  128, 128, 128, 0,  255, 255, 255, 255,  200, 120, 40, 30]
px.withUnsafeMutableBufferPointer { ImageExport.whiteToAlpha($0.baseAddress!, count: 4) }
require(px[3] == 0, "untouched paper exports transparent")
require(px[7] == 127 && Int(px[4]) + 255 - Int(px[7]) == 128, "a glaze over white matches the composite")
require(px[11] == 255 && px[8] == 255, "white paint stays opaque white")
require(px[15] == 215 && Int(px[14]) + 255 - Int(px[15]) == 40, "color is recovered from the darkest channel")
// Each stroke can carry its own brush form; travel accumulates along it.
let formed = StrokeEngine()
formed.begin(StylusSample(position: SIMD2(0, 0), force: 0.3, altitude: 1.2, azimuth: SIMD2(1, 0), timestamp: 50),
             config: BrushConfig(kind: .oil, radius: 20, load: 1, seed: 0.8125))
for i in 1...40 {
    formed.add(StylusSample(position: SIMD2(Float(i) * 3, 0), force: 0.3, altitude: 1.2, azimuth: SIMD2(1, 0),
                            timestamp: 50 + Double(i) / 240))
}
formed.end(nil)
let formedDabs = formed.drainDabs()
require(formedDabs.allSatisfy { $0.seed == 0.8125 }, "dabs carry the stroke's brush form")
require(zip(formedDabs, formedDabs.dropFirst()).allSatisfy { $0.travel <= $1.travel } &&
        abs(formedDabs.last!.travel - 120) < 30, "dabs carry the distance travelled")

// Recorded documents: reference units, undo levels, crop and resize.
let doc = StrokeDocument(name: "Test", size: SIMD2(2000, 1500), scale: 2, surface: 0)
require(doc.canvasSize == (4000, 3000), "canvas size is the document size times its scale")
func docTool(_ seed: Float, load: Float = 0.8) -> RecordedTool {
    RecordedTool(kind: .ink, radius: 10, load: load, water: 0.3, presence: 0.5, color: SIMD3(0, 0, 0), seed: seed)
}
func docSample(_ x: Float, _ y: Float, _ t: Double) -> StylusSample {
    StylusSample(position: SIMD2(x, y), force: 0.3, altitude: 1.2, azimuth: SIMD2(1, 0), timestamp: t)
}
doc.beginStroke(tool: docTool(0.1), sample: docSample(100, 100, 1))
doc.addSample(docSample(300, 120, 1.2))
doc.endStroke()
doc.beginStroke(tool: docTool(0.2), sample: docSample(1500, 1200, 2))
doc.addSample(docSample(1600, 1250, 2.2))
doc.endStroke()
doc.recordSurface(2, time: 3)
doc.beginStroke(tool: docTool(0.3), sample: docSample(900, 700, 4))
doc.endStroke()
require(doc.events.count == 4 && abs(doc.duration - 4) < 1e-9, "strokes and paper changes are recorded")
doc.undo()
doc.undo()
require(doc.events.count == 2, "undo takes back the latest strokes, passing over paper changes")
if case .stroke(let s) = doc.events[0] { require(s.tool.seed == 0.1, "the oldest stroke stays") }
require(abs(doc.scaleToFit(width: 6000, height: 6000) - 3) < 1e-6, "resize keeps the aspect ratio")
doc.beginStroke(tool: docTool(0.4), sample: docSample(1550, 1220, 5))
doc.endStroke()
let crop = doc.cropped(origin: SIMD2(1400, 1100), size: SIMD2(400, 300), longEdge: 4000, name: "Crop")
require(abs(crop.scale - 10) < 1e-5 && crop.canvasSize == (4000, 3000),
        "a crop's long edge is drawn at the document's long edge")
require(abs(crop.density - 2) < 1e-5 && abs(crop.magnification - 5) < 1e-5,
        "a crop magnifies the strokes, not the paper")
require(crop.paperOrigin == SIMD2(1400, 1100), "a crop keeps its place on the paper")
let kept = crop.events.compactMap { e -> RecordedStroke? in if case .stroke(let s) = e { return s } else { return nil } }
require(kept.count == 1 && kept[0].samples[0].position == SIMD2(150, 120),
        "strokes far from the crop are left out; kept ones move into its frame")
crop.undo()
require(crop.events.contains { if case .surface = $0 { return true } else { return false } } && crop.events.count == 1,
        "after a redraw, undo removes the latest strokes")
let resized = StrokeDocument(name: "R", size: SIMD2(1000, 750), scale: 1, surface: 0)
resized.setScale(3)
require(resized.scale == 3 && resized.density == 3, "a resize changes the paper density with the strokes")

// Cropping trims strokes to the stretches near the box: a long stroke
// across the page keeps only the part over the box (plus one sample each
// side), starting with the brush load and travel it had there.
let page = StrokeDocument(name: "Page", size: SIMD2(2000, 1500), scale: 1, surface: 0)
var across: [StylusSample] = []
for i in 0...200 { across.append(docSample(Float(i) * 10, 700, 10 + Double(i) / 100)) }
// (A load under half, so the brush drains: StrokeEngine.steadyInkLoad.)
page.beginStroke(tool: docTool(0.5, load: 0.4), sample: across[0])
for p in across.dropFirst() { page.addSample(p) }
page.endStroke()
for k in 0..<6 {     // strokes elsewhere on the page
    page.beginStroke(tool: docTool(0.6), sample: docSample(100 + Float(k) * 50, 100, 20 + Double(k)))
    page.addSample(docSample(400 + Float(k) * 50, 300, 20.5 + Double(k)))
    page.endStroke()
}
func strokeTime(_ d: StrokeDocument) -> Double {
    d.events.reduce(0) { t, e in
        if case .stroke(let s) = e { return t + (s.samples.last!.timestamp - s.samples.first!.timestamp) }
        return t
    }
}
let trimmed = page.cropped(origin: SIMD2(900, 600), size: SIMD2(200, 150), longEdge: 2000, name: "T")
let whole = page.cropped(origin: SIMD2(900, 600), size: SIMD2(200, 150), longEdge: 2000, name: "W", onlyInside: false)
let parts = trimmed.events.compactMap { e -> RecordedStroke? in if case .stroke(let s) = e { return s } else { return nil } }
require(parts.count == 1, "only the stroke that crosses the box is kept")
let part = parts[0]
require(part.samples.first!.position.x < -50 && part.samples.last!.position.x > 250 && part.samples.count < 60,
        "the kept stretch spans the box and its margin, not the whole stroke")
require(part.resume.map { $0.reservoir < 0.999 && $0.travel > 700 } == true,
        "the stretch starts with the brush load and travel the stroke had there")
require(whole.events.count == page.events.count, "the full option redraws every stroke whole")
print(String(format: "Crop redraw: %.1f s of strokes trimmed vs %.1f s whole", strokeTime(trimmed), strokeTime(whole)))

// The marker: no dab before the nib moves or rests; its first dab sweeps
// back to the touchdown point; held still it bleeds, the blot's time
// growing; a stroke drains the nib and a pause refills it; and an old
// marker runs drier than a fresh one over the same line.
do {
    let fresh = BrushConfig(kind: .marker, radius: 12, load: 1)
    engine.begin(sample(300, 300, 0, force: 0.35), config: fresh)
    require(!engine.hasPendingDabs, "a marker lays nothing before it moves or rests")
    for i in 1...6 { engine.add(sample(300 + Float(i) * 4, 300, Double(i) / 240)) }
    let start = engine.drainDabs()
    require(!start.isEmpty && simd_distance_f(start[0].pos - start[0].dir * start[0].ds, SIMD2(300, 300)) < 0.5,
            "the first marker dab sweeps back to touchdown")
    require(start.allSatisfy { $0.bleed == 0 }, "a moving marker does not bleed")
    engine.end(nil)
    _ = engine.drainDabs()

    engine.begin(sample(300, 340, 2, force: 0.35), config: fresh)
    var bleeds: [Float] = []
    for i in 1...120 {
        let t = 2 + Double(i) / 120
        engine.add(sample(300, 340, t))
        engine.tick(now: t)
        bleeds += engine.drainDabs().map { $0.bleed }
    }
    require(bleeds.count > 60, "a marker held still keeps marking")
    require(bleeds.first == 0 && abs(bleeds.last! - Float(1 - StrokeEngine.markerBleedGrace)) < 0.02,
            "the blot's time grows past the grace")
    require(zip(bleeds, bleeds.dropFirst()).allSatisfy { $0 <= $1 }, "the blot only grows while held")
    engine.end(nil)
    let lift = engine.drainDabs()
    require(lift.allSatisfy { $0.pos == SIMD2(300, 340) }, "a held marker's last dab stays put")

    func line(_ config: BrushConfig, pause: Bool) -> [Float] {
        engine.begin(sample(0, 500, 10, force: 0.35), config: config)
        var wet: [Float] = []
        var t = 10.0
        for i in 1...480 {
            t += 1.0 / 240
            if pause && i == 240 { t += 0.5 }
            engine.add(sample(Float(i) * 4, 500, t))
            wet += engine.drainDabs().map { $0.reservoir }
        }
        engine.end(nil)
        _ = engine.drainDabs()
        return wet
    }
    let freshLine = line(fresh, pause: false)
    let oldLine = line(BrushConfig(kind: .marker, radius: 12, load: 0.1), pause: false)
    let paused = line(BrushConfig(kind: .marker, radius: 12, load: 0.1), pause: true)
    require(freshLine.min()! > 0.9, "a fresh marker stays soaked at 80 nib radii a second")
    require(oldLine.last! < 0.5 && oldLine.first! > oldLine.last! + 0.1, "an old marker drains along a stroke")
    let half = oldLine.count / 2
    require(paused[half + 2] > oldLine[half + 2] + 0.15, "a pause refills an old marker's nib")
    let tap = BrushConfig(kind: .marker, radius: 12, load: 1)
    engine.begin(sample(500, 500, 20, force: 0.35), config: tap)
    engine.end(sample(500, 500, 20.01, force: 0.35))
    let dot = engine.drainDabs()
    require(dot.count == 1 && dot[0].ds == 0, "a marker tap is the nib's round print")
}

// Pattern layers (PatternRepeat.swift): what the composite shows at each
// point (source, as patternSource in CarnetCore.h), the images a dab is
// drawn at, the copies a change shows on, and a move's reduction.
do {
    let canvas = SIMD2<Float>(1400, 900)
    var rng = SystemRandomNumberGenerator()
    func rand(_ lo: Float, _ hi: Float) -> Float { Float.random(in: lo..<hi, using: &rng) }
    func near(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ eps: Float = 0.01) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps
    }
    func inside(_ t: PatternTiling, _ p: SIMD2<Float>) -> Bool {
        p.x >= t.x0 && p.y >= t.y0 && p.x < t.x0 + t.w && p.y < t.y0 + t.h
    }
    for mode in [PatternRepeat.Mode.grid, .brick, .drop, .mirror] {
        let p = PatternRepeat(mode: mode, tile: SIMD4(240, 180, 161, 123))
        let t = PatternTiling(p, scale: 1, shift: SIMD2(0, 0), canvas: canvas)
        for _ in 0..<2000 {
            let q = SIMD2(rand(0, canvas.x), rand(0, canvas.y))
            let s = t.source(q)
            require(inside(t, s), "\(mode): every point shows a point of the tile")
            let images = t.images(of: q, reach: 12)
            require(images.contains { inside(t, $0.apply(q)) }, "\(mode): a dab anywhere is drawn into the tile")
            for g in images {
                require(near(t.source(g.apply(q)), s, 0.02), "\(mode): each image of a dab shows as the dab does")
            }
            if inside(t, q) {
                require(images.contains { near($0.apply(q), q) }, "\(mode): a dab in the tile is drawn where it is")
            }
        }
        // Over an edge: a dab just inside the right edge also lands just
        // past the left (or, mirrored, past the right edge itself).
        let edge = SIMD2(t.x0 + t.w - 2, t.y0 + t.h * 0.5)
        let across = t.images(of: edge, reach: 6).map { $0.apply(edge) }
        require(across.contains { $0.x < t.x0 + 6 } || mode == .mirror, "\(mode): the edge's far side gets the dab")
        // Copies: every canvas pixel showing a changed tile pixel is in one.
        let part = SIMD4<Float>(t.x0 + 30, t.y0 + 20, t.x0 + 62, t.y0 + 52)
        let copies = t.copies(of: part, size: canvas)
        for _ in 0..<3000 {
            let q = SIMD2(rand(0, canvas.x), rand(0, canvas.y))
            let s = t.source(q)
            if s.x >= part.x && s.x < part.z && s.y >= part.y && s.y < part.w {
                require(copies.contains { q.x >= $0.x - 0.5 && q.x <= $0.z + 0.5 && q.y >= $0.y - 0.5 && q.y <= $0.w + 0.5 },
                        "\(mode): a changed tile pixel's copies are all refreshed")
            }
        }
        // A move by d: marks and tile slide by the reduced d, and the
        // pattern looks as if slid by d.
        for _ in 0..<200 {
            let d = SIMD2(rand(-900, 900), rand(-600, 600)).rounded(.toNearestOrAwayFromZero)
            let r = t.reduced(d, size: canvas)
            require(abs(r.x) <= max(t.w, t.h) * 3 + 1 && abs(r.y) <= max(t.w, t.h) * 3 + 1, "\(mode): a move is reduced")
            var moved = p
            moved.tile.x += r.x
            moved.tile.y += r.y
            let tm = PatternTiling(moved, scale: 1, shift: SIMD2(0, 0), canvas: canvas)
            require(tm.x0 >= 0 && tm.y0 >= 0 && tm.x0 + tm.w <= canvas.x && tm.y0 + tm.h <= canvas.y,
                    "\(mode): a moved tile stays on the canvas")
            for _ in 0..<20 {
                let q = SIMD2(rand(0, canvas.x), rand(0, canvas.y)).rounded(.down) + 0.5
                require(near(tm.source(q) - r, t.source(q - d), 0.02), "\(mode): a move slides the whole pattern")
            }
        }
    }
    // A copy's dab carries its turn, for an imported brush's tip.
    var d = Dab(pos: .zero, dir: SIMD2(1, 0), azimuth: .zero, pressure: 1, altitude: 1, dt: 0, ds: 1, speed: 0,
                reservoir: 1, seed: 0, strokeTime: 0)
    require(PatternImage(linear: .identity, offset: SIMD2(5, 0)).apply(to: d).turn == 0, "a moved dab is not turned")
    require(abs(PatternImage(linear: .turn(1), offset: .zero).apply(to: d).turn - 1) < 1e-5, "a turned dab keeps its turn")
    d = PatternImage(linear: PatternLinear(a: -1, b: 0, c: 0, d: 1), offset: .zero).apply(to: d)
    require(d.turn > Dab.mirrored * 0.5, "and a mirrored one says so")
    // Radial: copies turned about the middle.
    let radial = PatternTiling(PatternRepeat(mode: .radial, tile: SIMD4(600, 100, 200, 160), count: 6), scale: 1,
                               shift: SIMD2(0, 0), canvas: canvas)
    let q = SIMD2<Float>(700, 180)
    let turned = radial.images(of: q, reach: 4)
    require(turned.count == 1 && near(turned[0].apply(q), q), "radial: a dab in the tile is drawn once, there")
    let r60 = PatternLinear.turn(.pi / 3)
    let elsewhere = r60.apply(q - radial.centre) + radial.centre
    require(radial.images(of: elsewhere, reach: 4).contains { near($0.apply(elsewhere), q, 0.05) },
            "radial: a dab on a copy is turned back into the tile")
    // The document keeps a pattern, and a move slides it.
    let doc = StrokeDocument(name: "p", size: SIMD2(700, 450), scale: 2, surface: 0)
    doc.pattern = PatternRepeat(mode: .drop, tile: SIMD4(100, 80, 64, 48), count: 9)
    doc.recordMove(SIMD2(10, -4), time: 1)
    let back = try! StrokeDocument.decode(doc.encoded())
    require(back.pattern == doc.pattern, "a pattern layer's tile and repeat are saved")
    require(back.currentPattern?.tile == SIMD4(110, 76, 64, 48), "a move slides the tile")
    back.clear()
    require(back.pattern?.tile == SIMD4(110, 76, 64, 48), "Clear keeps the tile where it was moved")
    let plain = StrokeDocument(name: "q", size: SIMD2(700, 450), scale: 1, surface: 0)
    require(try! StrokeDocument.decode(plain.encoded()).pattern == nil, "other layers have no pattern")
}

// A color group moved with the move tool: a closed pattern layer's picture is
// made again from itself (PatternTiling.slid), and a layer's drawing takes the
// whole way it went as one move (StrokeDocument.slide).
do {
    let w = 350, h = 225, size = SIMD2<Float>(350, 225)
    for mode in [PatternRepeat.Mode.grid, .brick, .drop, .mirror] {
        let base = PatternTiling(PatternRepeat(mode: mode, tile: SIMD4(120, 90, 61, 43)), scale: 1, shift: .zero,
                                 canvas: size)
        // What is drawn in the tile, nowhere the same.
        func drawn(_ p: SIMD2<Float>) -> UInt8 {
            UInt8(truncatingIfNeeded: (Int(p.x.rounded(.down)) * 7919 + Int(p.y.rounded(.down)) * 104_729) >> 3)
        }
        // The layer's picture with its tile gone by `d`.
        func picture(_ d: SIMD2<Float>) -> [UInt8] {
            var t = base
            t.x0 += d.x
            t.y0 += d.y
            return (0..<w * h).map { i in drawn(t.source(SIMD2(Float(i % w) + 0.5, Float(i / w) + 0.5)) - d) }
        }
        let still = picture(.zero)
        var now = still, at = SIMD2<Float>(0, 0), same = true, along = true
        for to in [SIMD2<Float>(17, -12), SIMD2(-140, 133), SIMD2(61, 43), SIMD2(0, 0)] {
            let was = base.slide(by: at, size: size), next = base.slide(by: to, size: size)
            var t = base
            t.x0 += was.x
            t.y0 += was.y
            now = t.slid(now, by: next - was, width: w, height: h)
            at = to
            same = same && now == picture(next)
            // The whole pattern has gone by `to`.
            for y in 0..<h {
                for x in 0..<w {
                    let fx = x - Int(to.x), fy = y - Int(to.y)
                    guard fx >= 0, fy >= 0, fx < w, fy < h else { continue }
                    along = along && now[y * w + x] == still[fy * w + fx]
                }
            }
        }
        require(same && now == still, "\(mode): a picture slid with its tile is the pattern drawn there, and back")
        require(along, "\(mode): the whole pattern goes as far as its color group")
    }
    let empty = StrokeDocument(name: "e", size: SIMD2(300, 200), scale: 2, surface: 0)
    require(empty.slide(by: SIMD2(8, 8)) == .zero && empty.isEmpty, "an empty layer moves nowhere")
    let some = StrokeDocument(name: "s", size: SIMD2(300, 200), scale: 2, surface: 0)
    some.recordDry(time: 1)
    require(some.slide(by: SIMD2(0.3, -0.2)) == .zero && some.patternShift == .zero, "less than a pixel is no move")
    require(some.slide(by: SIMD2(10.4, -7)) == SIMD2(10, -7) && some.patternShift == SIMD2(5, -3.5),
            "a layer moves by whole canvas pixels, kept in reference pixels")
    let tiled = StrokeDocument(name: "t", size: SIMD2(300, 200), scale: 1, surface: 0)
    tiled.pattern = PatternRepeat(mode: .grid, tile: SIMD4(280, 10, 50, 50))
    require(tiled.slide(by: .zero) == .zero && tiled.isEmpty, "a tile off the page stays when nothing moves")
    require(tiled.slide(by: SIMD2(53, 4)) == SIMD2(-47, 4), "a pattern moves less whole steps, onto the page")
}

// Clear keeps the paper and the dry time last set: the marks drawn next are
// redrawn on them.
do {
    let doc = StrokeDocument(name: "Cleared", size: SIMD2(400, 300), scale: 1, surface: 0)
    doc.recordSurface(2, time: 1)
    doc.recordDryTime(9, time: 2)
    doc.clear()
    require(doc.surface == 2 && doc.dryTime == 9, "Clear forgot the paper or the dry time")
}

print("Stroke and tile checks passed")

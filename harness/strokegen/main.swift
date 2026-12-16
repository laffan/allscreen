// strokegen: drives the app's real StrokeEngine.swift with scripted Apple
// Pencil input (240 Hz samples, 120 Hz frames) and writes the resulting
// dab stream for the C++ harness (harness/run.cpp) to paint.
//
// Build (Linux):  swiftc -O ../Allscreen/Engine/StrokeEngine.swift strokegen/main.swift -o build/strokegen
// Usage:          strokegen <scenario> <out.dabs>

import Foundation

// MARK: - Output

final class DabWriter {
    var data = Data()
    func i32(_ v: Int32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    func f32(_ v: Float) { var x = v.bitPattern.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    func header(width: Int, height: Int) {
        data.append(contentsOf: Array("SPLD".utf8))
        i32(3); i32(Int32(width)); i32(Int32(height))
    }
    func frame(time: Float, flags: Int32, spec: StrokeSpec, surface: Int32, snapshot: Int32, dabs: [Dab]) {
        i32(0x454D_5246) // "FRME"
        f32(time); i32(flags); i32(Int32(spec.tool.rawValue))
        f32(spec.radius); f32(spec.load); f32(spec.water); f32(spec.presence)
        f32(spec.color.x); f32(spec.color.y); f32(spec.color.z)
        i32(surface); i32(snapshot); i32(Int32(dabs.count))
        for d in dabs {
            f32(d.pos.x); f32(d.pos.y); f32(d.dir.x); f32(d.dir.y); f32(d.azimuth.x); f32(d.azimuth.y)
            f32(d.pressure); f32(d.altitude); f32(d.dt); f32(d.ds); f32(d.speed)
            f32(d.reservoir); f32(d.seed); f32(d.strokeTime); f32(d.travel); f32(d.bleed)
        }
    }
}

let FLAG_BEGIN: Int32 = 1, FLAG_END: Int32 = 2, FLAG_DRY: Int32 = 4, FLAG_SNAP: Int32 = 8

func srgbToLinear(_ c: Float) -> Float {
    c <= 0.04045 ? c / 12.92 : Float(pow(Double((c + 0.055) / 1.055), 2.4))
}
func color(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
    SIMD3(srgbToLinear(r / 255), srgbToLinear(g / 255), srgbToLinear(b / 255))
}

// MARK: - Script

struct StrokeSpec {
    var tool: ToolKind
    var radius: Float
    var load: Float = 1
    var water: Float = 0
    var presence: Float = 0.5
    /// Brush form; nil = the fixed per-tool seed (the app draws a new one per stroke).
    var seed: Float? = nil
    var color: SIMD3<Float> = SIMD3(0, 0, 0)
    var duration: Double
    var path: (Float) -> SIMD2<Float>
    var pressure: (Float) -> Float = { _ in 0.5 }
    var altitude: (Float) -> Float = { _ in 1.2 }
    var azimuthAngle: (Float) -> Float = { _ in 0.8 }
    /// Optional pause: (fraction of the path, seconds held still).
    var pause: (Float, Double)? = nil
}

enum Action {
    case stroke(StrokeSpec)
    case wait(Double)
    case snapshot(Int32)
    case dry
    case surface(Int32)     // change the paper under the existing work
    /// Recorded samples (timestamps relative to the first), as a redraw
    /// feeds them, optionally resuming part-way through a stroke.
    case recorded(StrokeSpec, [StylusSample], StrokeResume?)
}

final class Simulator {
    let w = DabWriter()
    let engine = StrokeEngine()
    var time: Double = 1000          // arbitrary clock origin
    let frameDt = 1.0 / 120.0
    let sampleDt = 1.0 / 240.0
    var lastSpec = StrokeSpec(tool: .pencil, radius: 4, duration: 0, path: { _ in .zero })
    var pendingFlags: Int32 = 0
    var pendingSnap: Int32 = -1
    var pendingSurface: Int32 = -1
    /// A pattern layer (PatternRepeat.swift): each frame's dabs are drawn
    /// into its tile as Renderer's stroke edit draws them.
    var pattern: PatternTiling?

    init(width: Int, height: Int) { w.header(width: width, height: height) }

    func emitFrame() {
        engine.tick(now: time)
        var dabs = engine.drainDabs()
        if let p = pattern {
            // How far a dab reaches (CanvasTiles.reach, roughly: a tilted
            // pencil reaches furthest).
            let spec = lastSpec
            dabs = p.dabs(dabs) { _ in spec.radius * (spec.tool == .pencil ? 4.2 : 1.6) + 4 }
        }
        w.frame(time: Float(time - 1000), flags: pendingFlags, spec: lastSpec, surface: pendingSurface,
                snapshot: pendingSnap, dabs: dabs)
        pendingFlags = 0
        pendingSnap = -1
        pendingSurface = -1
    }

    func forceFor(_ p: Float) -> Float {
        // Inverse of StrokeEngine.pressureCurve.
        0.66 * Float(pow(Double(max(p, 0)), 1.0 / 0.8))
    }

    func sample(_ s: StrokeSpec, _ t: Float, at time: Double) -> StylusSample {
        let az = s.azimuthAngle(t)
        return StylusSample(position: s.path(t), force: forceFor(s.pressure(t)), altitude: s.altitude(t),
                            azimuth: SIMD2(cos(az), sin(az)), timestamp: time)
    }

    func run(_ actions: [Action]) {
        for a in actions {
            switch a {
            case .wait(let secs):
                let frames = Int((secs / frameDt).rounded())
                for _ in 0..<frames { time += frameDt; emitFrame() }
            case .snapshot(let id):
                pendingSnap = id
                time += frameDt
                emitFrame()
            case .dry:
                pendingFlags |= FLAG_DRY
                time += frameDt
                emitFrame()
            case .surface(let kind):
                pendingSurface = kind
                time += frameDt
                emitFrame()
            case .recorded(let s, let samples, let resume):
                guard let first = samples.first else { continue }
                lastSpec = s
                let config = BrushConfig(kind: s.tool, radius: s.radius,
                                         load: s.tool == .ink ? max(s.load, s.water) : s.load,
                                         seed: s.seed, resume: resume)
                let start = time - first.timestamp
                var head = first
                head.timestamp = time
                engine.begin(head, config: config)
                pendingFlags |= FLAG_BEGIN
                var nextFrame = time + frameDt
                for p in samples.dropFirst() {
                    var q = p
                    q.timestamp = start + p.timestamp
                    while nextFrame <= q.timestamp { time = nextFrame; emitFrame(); nextFrame += frameDt }
                    time = q.timestamp
                    engine.add(q)
                }
                engine.end(nil)
                pendingFlags |= FLAG_END
                time += frameDt
                emitFrame()
            case .stroke(let s):
                lastSpec = s
                // As Renderer: an ink brush holds stock ink or clear water.
                let config = BrushConfig(kind: s.tool, radius: s.radius,
                                         load: s.tool == .ink ? max(s.load, s.water) : s.load, seed: s.seed)
                // Timeline of samples: path time plus an optional pause.
                let pauseDur = s.pause?.1 ?? 0
                let total = s.duration + pauseDur
                var st: Double = 0
                var nextFrame = time + frameDt
                engine.begin(sample(s, 0, at: time), config: config)
                pendingFlags |= FLAG_BEGIN
                while st < total {
                    st += sampleDt
                    let now = time + sampleDt
                    // map elapsed time to path fraction, holding still in the pause
                    var pathTime = st
                    if let (frac, dur) = s.pause {
                        let pStart = Double(frac) * s.duration
                        if st > pStart { pathTime = st > pStart + dur ? st - dur : pStart }
                    }
                    let t = Float(min(pathTime / s.duration, 1))
                    time = now
                    // While paused, the Pencil sends no new samples.
                    let paused: Bool = {
                        guard let (frac, dur) = s.pause else { return false }
                        let pStart = Double(frac) * s.duration
                        return st > pStart + sampleDt && st <= pStart + dur
                    }()
                    if !paused { engine.add(sample(s, t, at: now)) }
                    if time >= nextFrame - 1e-9 { emitFrame(); nextFrame += frameDt }
                }
                engine.end(nil)
                pendingFlags |= FLAG_END
                time += frameDt
                emitFrame()
            }
        }
    }
}

// MARK: - Scenarios

let W = 1400, H = 900

func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> (Float) -> SIMD2<Float> { { t in a + (b - a) * t } }
func wave(_ a: SIMD2<Float>, _ b: SIMD2<Float>, amp: Float, cycles: Float) -> (Float) -> SIMD2<Float> {
    { t in
        let p = a + (b - a) * t
        let d = b - a
        let n = SIMD2<Float>(-d.y, d.x) / max(simd_length_f(d), 1e-3)
        return p + n * (amp * sin(t * cycles * 2 * .pi))
    }
}
func zigzag(origin: SIMD2<Float>, width: Float, height: Float, rows: Int) -> (Float) -> SIMD2<Float> {
    { t in
        let r = t * Float(rows)
        let i = min(Int(r), rows - 1)
        let f = r - Float(i)
        let x = (i % 2 == 0) ? f * width : (1 - f) * width
        let y = (Float(i) + f) / Float(rows) * height
        return origin + SIMD2(x, y)
    }
}

func ramp(_ a: Float, _ b: Float) -> (Float) -> Float { { t in a + (b - a) * t } }
func bell(_ lo: Float, _ hi: Float) -> (Float) -> Float { { t in lo + (hi - lo) * sin(t * .pi) } }

let sepia = color(92, 52, 22)
let black = color(12, 12, 14)
let ultramarine = color(28, 52, 170)
let cadYellow = color(250, 205, 20)
let cadRed = color(205, 30, 30)
let white = color(250, 250, 248)
let phthaloGreen = color(10, 110, 80)

func inkScenario() -> [Action] {
    let R: Float = 14
    return [
        .stroke(StrokeSpec(tool: .ink, radius: R, color: black, duration: 1.4,
                           path: wave(SIMD2(80, 120), SIMD2(1320, 120), amp: 40, cycles: 1.5),
                           pressure: { t in 0.15 + 0.8 * sin(min(t * 1.3, 1) * .pi * 0.5) * (1 - 0.6 * t * t) })),
        .stroke(StrokeSpec(tool: .ink, radius: R, color: black, duration: 0.14,
                           path: line(SIMD2(100, 330), SIMD2(420, 220)), pressure: bell(0.2, 0.8))),
        .stroke(StrokeSpec(tool: .ink, radius: 10, color: black, duration: 1.0,
                           path: line(SIMD2(500, 300), SIMD2(900, 300)), pressure: { _ in 0.55 },
                           pause: (0.5, 0.8))),
        .stroke(StrokeSpec(tool: .ink, radius: 18, color: sepia, duration: 0.9,
                           path: line(SIMD2(1000, 200), SIMD2(1300, 420)), pressure: bell(0.4, 0.9))),
        .stroke(StrokeSpec(tool: .ink, radius: 18, color: ultramarine, duration: 0.9,
                           path: line(SIMD2(1300, 220), SIMD2(1000, 420)), pressure: bell(0.4, 0.9))),
        .stroke(StrokeSpec(tool: .ink, radius: 16, load: 0.35, color: black, duration: 0.6,
                           path: wave(SIMD2(80, 560), SIMD2(1320, 600), amp: 25, cycles: 1), pressure: bell(0.5, 0.85))),
        .snapshot(0),
        .stroke(StrokeSpec(tool: .ink, radius: 12, color: sepia, duration: 0.8,
                           path: line(SIMD2(200, 700), SIMD2(700, 700)), pressure: bell(0.4, 0.8))),
        .wait(3.5),
        .stroke(StrokeSpec(tool: .ink, radius: 12, color: ultramarine, duration: 0.6,
                           path: line(SIMD2(450, 620), SIMD2(450, 820)), pressure: bell(0.4, 0.8))),
        .stroke(StrokeSpec(tool: .ink, radius: 6, color: black, duration: 1.2,
                           path: wave(SIMD2(800, 760), SIMD2(1320, 760), amp: 50, cycles: 2.5), pressure: bell(0.2, 0.6))),
        .snapshot(1),
        .wait(9.0),
        .snapshot(2),
    ]
}

func pencilScenario() -> [Action] {
    let R: Float = 3.5
    var a: [Action] = [
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 1.6,
                           path: line(SIMD2(60, 60), SIMD2(1340, 60)), pressure: ramp(0.05, 1.0))),
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 1.2,
                           path: wave(SIMD2(60, 130), SIMD2(1340, 130), amp: 20, cycles: 3), pressure: { _ in 0.25 })),
    ]
    // hatching patch
    for i in 0..<26 {
        let x = 80 + Float(i) * 9
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: R, duration: 0.12,
                                    path: line(SIMD2(x, 220), SIMD2(x + 60, 420)), pressure: bell(0.2, 0.5))))
    }
    a += [
        // side-of-lead shading
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 3.0,
                           path: zigzag(origin: SIMD2(420, 220), width: 260, height: 200, rows: 18),
                           pressure: { _ in 0.45 }, altitude: { _ in 0.42 }, azimuthAngle: { _ in 2.4 })),
        // heavy, burnished
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 3.0,
                           path: zigzag(origin: SIMD2(760, 220), width: 240, height: 200, rows: 30),
                           pressure: { _ in 0.95 })),
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 3.0,
                           path: zigzag(origin: SIMD2(760, 220), width: 240, height: 200, rows: 30),
                           pressure: { _ in 0.95 })),
        // light tone, many passes
        .stroke(StrokeSpec(tool: .pencil, radius: R, duration: 3.0,
                           path: zigzag(origin: SIMD2(1060, 220), width: 260, height: 200, rows: 34),
                           pressure: { _ in 0.18 })),
    ]
    // pressure steps
    for i in 0..<8 {
        let p = 0.1 + Float(i) * 0.125
        let y = 500 + Float(i) * 45
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: R, duration: 0.6,
                                    path: line(SIMD2(80, y), SIMD2(600, y)), pressure: { _ in p })))
    }
    a.append(.stroke(StrokeSpec(tool: .pencil, radius: 2, duration: 1.5,
                                path: wave(SIMD2(700, 560), SIMD2(1320, 820), amp: 60, cycles: 3), pressure: bell(0.2, 0.7))))
    a.append(.snapshot(0))
    return a
}

func oilScenario() -> [Action] {
    let R: Float = 38
    return [
        .stroke(StrokeSpec(tool: .oil, radius: R, color: ultramarine, duration: 1.0,
                           path: line(SIMD2(100, 150), SIMD2(900, 170)), pressure: bell(0.45, 0.75))),
        .stroke(StrokeSpec(tool: .oil, radius: R, color: cadYellow, duration: 0.8,
                           path: line(SIMD2(500, 40), SIMD2(520, 330)), pressure: bell(0.45, 0.8))),
        .stroke(StrokeSpec(tool: .oil, radius: R, color: cadRed, duration: 0.9,
                           path: line(SIMD2(100, 420), SIMD2(700, 420)), pressure: bell(0.5, 0.8))),
        .stroke(StrokeSpec(tool: .oil, radius: R, color: white, duration: 0.7,
                           path: line(SIMD2(380, 380), SIMD2(800, 470)), pressure: bell(0.5, 0.8))),
        .stroke(StrokeSpec(tool: .oil, radius: R, load: 0, color: white, duration: 0.8,
                           path: line(SIMD2(250, 260), SIMD2(800, 80)), pressure: bell(0.4, 0.7))),
        .stroke(StrokeSpec(tool: .oil, radius: 26, load: 0.5, color: phthaloGreen, duration: 1.6,
                           path: wave(SIMD2(80, 620), SIMD2(1340, 640), amp: 40, cycles: 1), pressure: bell(0.5, 0.75))),
        .stroke(StrokeSpec(tool: .oil, radius: R, load: 0.45, color: cadRed, duration: 0.8,
                           path: line(SIMD2(100, 800), SIMD2(800, 800)), pressure: { _ in 0.15 })),
        .stroke(StrokeSpec(tool: .oil, radius: 60, color: cadYellow, duration: 1.0,
                           path: wave(SIMD2(950, 300), SIMD2(1300, 500), amp: 60, cycles: 1), pressure: bell(0.5, 0.9))),
        .stroke(StrokeSpec(tool: .oil, radius: 60, color: ultramarine, duration: 1.0,
                           path: wave(SIMD2(950, 500), SIMD2(1300, 300), amp: 60, cycles: 1), pressure: bell(0.5, 0.9))),
        .snapshot(0),
    ]
}

func mixedScenario() -> [Action] {
    var a: [Action] = []
    // pencil sketch
    for i in 0..<5 {
        let y = 150 + Float(i) * 120
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: 3, duration: 1.0,
                                    path: wave(SIMD2(80, y), SIMD2(1320, y + 40), amp: 30, cycles: 1.2), pressure: { _ in 0.7 })))
    }
    a += [
        // ink over pencil
        .stroke(StrokeSpec(tool: .ink, radius: 16, color: sepia, duration: 1.2,
                           path: line(SIMD2(200, 80), SIMD2(300, 820)), pressure: bell(0.4, 0.9))),
        .wait(4.0),
        // oil over ink + pencil
        .stroke(StrokeSpec(tool: .oil, radius: 45, color: cadYellow, duration: 1.2,
                           path: line(SIMD2(120, 400), SIMD2(1000, 420)), pressure: bell(0.5, 0.8))),
        // pencil over the wet paint
        .stroke(StrokeSpec(tool: .pencil, radius: 3, duration: 0.8,
                           path: wave(SIMD2(500, 330), SIMD2(900, 480), amp: 30, cycles: 2), pressure: { _ in 0.8 })),
        // ink over the paint
        .stroke(StrokeSpec(tool: .ink, radius: 10, color: ultramarine, duration: 0.8,
                           path: line(SIMD2(700, 300), SIMD2(760, 560)), pressure: bell(0.4, 0.9))),
        // a second oil stroke dragging through ink, pencil and yellow
        .stroke(StrokeSpec(tool: .oil, radius: 40, color: cadRed, duration: 1.0,
                           path: line(SIMD2(1100, 300), SIMD2(600, 560)), pressure: bell(0.5, 0.8))),
        .wait(8.0),
        .snapshot(0),
    ]
    return a
}

func paperTestScenario() -> [Action] {
    var a: [Action] = []
    let pressures: [Float] = [0.12, 0.3, 0.55, 0.9]
    for (i, p) in pressures.enumerated() {
        let x = 40 + Float(i) * 170
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: 3.5, duration: 2.5,
                                    path: zigzag(origin: SIMD2(x, 40), width: 140, height: 160, rows: 24),
                                    pressure: { _ in p })))
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: 3.5, duration: 2.5,
                                    path: zigzag(origin: SIMD2(x, 240), width: 140, height: 160, rows: 8),
                                    pressure: { _ in p }, altitude: { _ in 0.45 }, azimuthAngle: { _ in 2.4 })))
    }
    a.append(.snapshot(0))
    return a
}

/// Dilution test: water 0 / 0.25 / 0.5 / 0.75 / 1, with a pause (pool) in
/// each ultramarine stroke, a wet-in-wet crossing, then the drying recorded.
func washScenario() -> [Action] {
    var a: [Action] = []
    let levels: [Float] = [0, 0.25, 0.5, 0.75, 1.0]
    for (i, wv) in levels.enumerated() {
        let x = 60 + Float(i) * 270
        a.append(.stroke(StrokeSpec(tool: .ink, radius: 18, water: wv, color: sepia, duration: 0.7,
                                    path: line(SIMD2(x, 80), SIMD2(x + 200, 110)), pressure: bell(0.4, 0.85))))
        a.append(.stroke(StrokeSpec(tool: .ink, radius: 14, water: wv, color: ultramarine, duration: 0.8,
                                    path: line(SIMD2(x, 260), SIMD2(x + 200, 260)), pressure: { _ in 0.6 },
                                    pause: (0.5, 0.6))))
    }
    // wet-in-wet: a pale sepia wash, then ultramarine dropped across it
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 30, water: 0.8, color: sepia, duration: 1.2,
                                path: wave(SIMD2(100, 520), SIMD2(1300, 540), amp: 30, cycles: 1), pressure: bell(0.5, 0.9))))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 14, water: 0.5, color: ultramarine, duration: 0.6,
                                path: line(SIMD2(500, 420), SIMD2(560, 650)), pressure: bell(0.5, 0.9))))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 14, water: 0.5, color: ultramarine, duration: 0.6,
                                path: line(SIMD2(900, 420), SIMD2(960, 650)), pressure: bell(0.5, 0.9))))
    // time-lapse of the drying
    a.append(.snapshot(0))
    a.append(.wait(1.0)); a.append(.snapshot(1))
    a.append(.wait(3.0)); a.append(.snapshot(2))
    a.append(.wait(6.0)); a.append(.snapshot(3))
    a.append(.wait(15.0)); a.append(.snapshot(4))
    return a
}

// Compact matched swatches for before/after and paper comparisons.
func mediaSwatch(pencil: Bool, water: Float, presence: Float = 0.5) -> [Action] {
    var stroke = StrokeSpec(tool: pencil ? .pencil : .ink, radius: pencil ? 9 : 15,
                            water: water, color: pencil ? color(13, 14, 17) : SIMD3<Float>(0.005, 0.022, 0.09),
                            duration: 0.72,
                            path: { t in SIMD2(14 + 270 * t, 43 - 14 * sin(t * 2.4 * .pi) + 7 * sin(t * 4 * .pi)) },
                            pressure: { t in pencil ? 0.04 + 0.96 * t : 0.12 + 0.82 * sin(.pi * t) },
                            altitude: { _ in pencil ? 0.95 : 1.4 }, azimuthAngle: { _ in 2.4 },
                            pause: pencil ? nil : (0.58, 0.35))
    stroke.presence = presence
    if pencil { return [.stroke(stroke), .snapshot(0)] }
    return [.stroke(stroke), .snapshot(0), .wait(1.5), .snapshot(1), .wait(12), .snapshot(2)]
}

// A loaded blue tip rests inside a freshly painted, dilute amber band.
// All snapshots after lift run without further deposits.
/// Wet media meeting under a brush: paint dragged through wet ink (left),
/// a paint-free brush smearing wet ink (centre), an ink brush dragged
/// through wet paint (right). Snapshot 0 while wet, 1 once the ink dried.
func interactScenario() -> [Action] {
    var a: [Action] = []
    // Left and centre: wet ink lines, then brushes across them.
    for i in 0..<4 {
        let y = 140 + Float(i) * 70
        a.append(.stroke(StrokeSpec(tool: .ink, radius: 9, water: 0.3, color: i % 2 == 0 ? black : ultramarine,
                                    duration: 0.5, path: line(SIMD2(60, y), SIMD2(860, y)), pressure: bell(0.5, 0.8))))
    }
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 34, color: cadYellow, duration: 0.8,
                                path: line(SIMD2(180, 90), SIMD2(260, 420)), pressure: bell(0.5, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 34, color: white, duration: 0.8,
                                path: line(SIMD2(360, 90), SIMD2(440, 420)), pressure: bell(0.5, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 30, load: 0, color: white, duration: 0.8,
                                path: line(SIMD2(600, 90), SIMD2(700, 420)), pressure: bell(0.5, 0.8))))
    // Right: wet paint, then an ink brush across it.
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 40, color: cadYellow, duration: 0.9,
                                path: line(SIMD2(960, 120), SIMD2(1340, 140)), pressure: bell(0.5, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 40, color: white, duration: 0.9,
                                path: line(SIMD2(960, 300), SIMD2(1340, 320)), pressure: bell(0.5, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 14, water: 0.2, color: ultramarine, duration: 0.8,
                                path: line(SIMD2(1020, 60), SIMD2(1100, 400)), pressure: bell(0.5, 0.9))))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 14, water: 0.6, color: black, duration: 0.8,
                                path: line(SIMD2(1240, 60), SIMD2(1180, 400)), pressure: bell(0.5, 0.9))))
    a.append(.snapshot(0))
    a.append(.wait(8))
    a.append(.snapshot(1))
    return a
}

/// Blending with a clean wet brush (load 0, water 100%): left, through wet
/// strokes; centre, through strokes whose surface water has gone but whose
/// paper is still damp; right, the same strokes after Dry (fixed).
func blendScenario() -> [Action] {
    var a: [Action] = []
    let sepia = color(92, 52, 22)
    func strokes(_ x0: Float) -> [Action] {
        (0..<3).map { i in
            let y = 70 + Float(i) * 60
            return .stroke(StrokeSpec(tool: .ink, radius: 12, water: 0.35, color: i == 1 ? ultramarine : sepia,
                                      duration: 0.35, path: line(SIMD2(x0, y), SIMD2(x0 + 160, y)),
                                      pressure: bell(0.5, 0.85)))
        }
    }
    func waterBrush(_ x: Float) -> Action {
        .stroke(StrokeSpec(tool: .ink, radius: 16, load: 0, water: 1, duration: 0.9,
                           path: wave(SIMD2(x, 40), SIMD2(x + 30, 230), amp: 12, cycles: 1),
                           pressure: bell(0.5, 0.75)))
    }
    a += strokes(440)
    a.append(.dry)
    a += strokes(240)
    a.append(.wait(2.5))
    a += strokes(40)
    a.append(.wait(0.3))
    a.append(waterBrush(100))
    a.append(waterBrush(300))
    a.append(waterBrush(500))
    a.append(.snapshot(0))
    a.append(.wait(12))
    a.append(.snapshot(1))
    return a
}

/// One set of marks shown on each paper in turn: graphite and coloured
/// pencil, an ink wash and line, oil paint. The paper changes underneath.
func paperSwitchScenario() -> [Action] {
    var a: [Action] = []
    a.append(.stroke(StrokeSpec(tool: .pencil, radius: 4, color: color(13, 14, 17), duration: 0.8,
                                path: wave(SIMD2(30, 50), SIMD2(250, 60), amp: 10, cycles: 1.5),
                                pressure: { t in 0.3 + 0.6 * t }, altitude: { _ in 1.0 })))
    a.append(.stroke(StrokeSpec(tool: .pencil, radius: 4, color: color(200, 30, 40), duration: 0.8,
                                path: wave(SIMD2(30, 90), SIMD2(250, 100), amp: 10, cycles: 1.5),
                                pressure: { t in 0.3 + 0.6 * t }, altitude: { _ in 1.0 })))
    a.append(.stroke(StrokeSpec(tool: .pencil, radius: 4, color: color(30, 80, 200), duration: 0.8,
                                path: wave(SIMD2(30, 130), SIMD2(250, 140), amp: 10, cycles: 1.5),
                                pressure: { t in 0.3 + 0.6 * t }, altitude: { _ in 1.0 })))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 22, water: 0.7, color: color(92, 52, 22), duration: 0.9,
                                path: line(SIMD2(290, 60), SIMD2(560, 80)), pressure: bell(0.5, 0.9))))
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 10, water: 0.1, color: ultramarine, duration: 0.6,
                                path: wave(SIMD2(300, 140), SIMD2(560, 130), amp: 14, cycles: 1), pressure: bell(0.4, 0.9))))
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 26, color: cadYellow, duration: 0.7,
                                path: line(SIMD2(330, 180), SIMD2(540, 190)), pressure: bell(0.5, 0.8))))
    a.append(.wait(10))
    a.append(.snapshot(0))
    a.append(.surface(1))
    a.append(.snapshot(1))
    a.append(.surface(2))
    a.append(.snapshot(2))
    return a
}

/// The same oil and ink strokes, five times each: top rows with one fixed
/// brush form (the previous behaviour), bottom rows re-formed per stroke.
func stampScenario() -> [Action] {
    var a: [Action] = []
    for row in 0..<2 {
        for i in 0..<5 {
            let x = 40 + Float(i) * 150
            let seed: Float? = row == 0 ? nil : Float(i) * 0.1937 + 0.071
            a.append(.stroke(StrokeSpec(tool: .oil, radius: 26, load: 0.12, seed: seed, color: ultramarine, duration: 0.9,
                                        path: line(SIMD2(x, 30 + Float(row) * 280), SIMD2(x + 40, 250 + Float(row) * 280)),
                                        pressure: bell(0.45, 0.75))))
            a.append(.stroke(StrokeSpec(tool: .ink, radius: 16, water: 0.15, presence: 1, seed: seed, color: color(30, 30, 34),
                                        duration: 0.5,
                                        path: line(SIMD2(x + 70, 30 + Float(row) * 280), SIMD2(x + 110, 250 + Float(row) * 280)),
                                        pressure: bell(0.5, 0.85))))
        }
    }
    a.append(.wait(10))
    a.append(.snapshot(0))
    return a
}

/// Long ink and oil strokes across the page, drawn whole or, as a crop of
/// the box x 330...470 redraws them, trimmed to the stretches near it.
func trimScenario(trimmed: Bool, sim: Simulator) -> [Action] {
    let specs = [
        StrokeSpec(tool: .ink, radius: 14, water: 0.4, presence: 0.7, color: color(92, 52, 22), duration: 1.6,
                   path: wave(SIMD2(30, 90), SIMD2(770, 110), amp: 20, cycles: 1.5), pressure: bell(0.5, 0.85)),
        StrokeSpec(tool: .oil, radius: 22, load: 0.5, color: ultramarine, duration: 1.6,
                   path: wave(SIMD2(30, 200), SIMD2(770, 190), amp: 15, cycles: 1), pressure: bell(0.5, 0.8)),
    ]
    var a: [Action] = []
    for spec in specs {
        var samples: [StylusSample] = []
        var t = 0.0
        while t <= spec.duration {
            samples.append(sim.sample(spec, Float(t / spec.duration), at: t))
            t += sim.sampleDt
        }
        let tool = RecordedTool(kind: spec.tool, radius: spec.radius, load: spec.load, water: spec.water,
                                presence: spec.presence, color: spec.color, seed: spec.seed ?? StrokeEngine.seed(for: spec.tool))
        let stroke = RecordedStroke(tool: tool, samples: samples)
        let parts = trimmed ? StrokeDocument.parts(of: stroke, near: SIMD2(330, 0), size: SIMD2(140, 300)) : [stroke]
        var cursor = 0.0      // stroke time already played
        for part in parts {
            let start = part.samples[0].timestamp
            let rel = part.samples.map { p -> StylusSample in var q = p; q.timestamp -= start; return q }
            if start - cursor > 0 { a.append(.wait(start - cursor)) }
            a.append(.recorded(spec, rel, part.resume))
            cursor = part.samples.last!.timestamp
        }
        if spec.duration - cursor > 0 { a.append(.wait(spec.duration - cursor)) }
    }
    a.append(.wait(10))
    a.append(.snapshot(0))
    return a
}

func flowScenario() -> [Action] {
    let band = StrokeSpec(tool: .ink, radius: 16, water: 0.95, color: color(209, 151, 69),
                          duration: 0.55, path: line(SIMD2(12, 30), SIMD2(148, 31)),
                          pressure: { _ in 0.80 })
    let point = StrokeSpec(tool: .ink, radius: 6, water: 0.38, color: ultramarine,
                           duration: 0.09, path: { _ in SIMD2(87, 29) }, pressure: { _ in 0.75 })
    return [.stroke(band), .stroke(point), .snapshot(0), .wait(0.24), .snapshot(1),
            .wait(0.74), .snapshot(2), .wait(10), .snapshot(3)]
}

// Allscreen's print look: rows of ink brush strokes at Ink 0, 0.25,
// 0.5, 0.75 and 1 (InkAmount), each a long stroke of changing pressure,
// a quick flick, a slow stroke that rests, and two crossing strokes; then
// pencil (a line of rising pressure, and shading at three pressures) and oil (render with CARNET_PRINT=1).
func printScenario() -> [Action] {
    var a: [Action] = []
    for (i, ink) in [Float(0), 0.25, 0.5, 0.75, 1].enumerated() {
        let y = 70 + Float(i) * 120
        func spec(_ r: Float, _ d: Double, _ path: @escaping (Float) -> SIMD2<Float>,
                  _ p: @escaping (Float) -> Float, pause: (Float, Double)? = nil) -> StrokeSpec {
            StrokeSpec(tool: .ink, radius: r, load: InkAmount.load(ink), water: InkAmount.water(ink),
                       presence: InkAmount.presence(ink), color: black, duration: d, path: path, pressure: p,
                       pause: pause)
        }
        a.append(.stroke(spec(14, 1.2, wave(SIMD2(40, y), SIMD2(560, y), amp: 25, cycles: 1.5),
                              { t in 0.15 + 0.8 * sin(min(t * 1.3, 1) * .pi * 0.5) * (1 - 0.6 * t * t) })))
        a.append(.stroke(spec(14, 0.14, line(SIMD2(600, y + 35), SIMD2(760, y - 35)), bell(0.2, 0.8))))
        a.append(.stroke(spec(10, 1.0, line(SIMD2(800, y), SIMD2(1020, y)), { _ in 0.55 }, pause: (0.5, 0.8))))
        a.append(.stroke(spec(16, 0.6, line(SIMD2(1060, y - 40), SIMD2(1200, y + 40)), bell(0.4, 0.9))))
        a.append(.stroke(spec(16, 0.6, line(SIMD2(1200, y - 40), SIMD2(1060, y + 40)), bell(0.4, 0.9))))
    }
    for (i, pressure) in [Float(0.2), 0.5, 0.9].enumerated() {
        let y = 690 + Float(i) * 40
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: 3.5, duration: 1.4,
                                    path: line(SIMD2(40, y), SIMD2(560, y)), pressure: ramp(0.05, 1.0))))
        a.append(.stroke(StrokeSpec(tool: .pencil, radius: 3.5, duration: 2.0,
                                    path: zigzag(origin: SIMD2(600 + Float(i) * 140, 670), width: 120, height: 120, rows: 16),
                                    pressure: { _ in pressure })))
    }
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 22, load: 0.8, color: black, duration: 1.2,
                                path: wave(SIMD2(40, 840), SIMD2(1300, 840), amp: 20, cycles: 1), pressure: bell(0.3, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .oil, radius: 22, load: 0.4, color: black, duration: 1.2,
                                path: line(SIMD2(40, 880), SIMD2(1300, 880)), pressure: bell(0.2, 0.5))))
    // Markers: a fast curve, a slow line of changing pressure, crossing
    // strokes, and a scribble at the smallest size.
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 9, duration: 0.5,
                                path: wave(SIMD2(1240, 60), SIMD2(1380, 560), amp: 40, cycles: 1.5),
                                pressure: bell(0.3, 0.8))))
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 13.5, duration: 1.6,
                                path: line(SIMD2(1060, 640), SIMD2(1380, 640)), pressure: ramp(0.1, 1.0))))
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 6, duration: 0.3,
                                path: line(SIMD2(1080, 690), SIMD2(1360, 780)), pressure: { _ in 0.5 })))
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 6, duration: 0.3,
                                path: line(SIMD2(1360, 690), SIMD2(1080, 780)), pressure: { _ in 0.5 })))
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 4, duration: 1.0,
                                path: zigzag(origin: SIMD2(1080, 795), width: 280, height: 20, rows: 4),
                                pressure: { _ in 0.5 })))
    a += [.snapshot(0), .wait(12.0), .snapshot(1)]
    return a
}

// Markers of five ages (Age 0, 25, 50, 75 and 100%: load 1 - age), a row
// each: a stroke at an everyday pace that lands and lifts with the hand,
// a quick flick landed and lifted on the move, a slow stroke, a stroke
// that rests half-way, a touchdown held a second before it moves, and a
// quick scribble (render with CARNET_PRINT=1).
func markerScenario() -> [Action] {
    var a: [Action] = []
    for (i, age) in [Float(0), 0.25, 0.5, 0.75, 1].enumerated() {
        let y = 70 + Float(i) * 170
        func spec(_ r: Float, _ d: Double, _ path: @escaping (Float) -> SIMD2<Float>,
                  _ p: @escaping (Float) -> Float, pause: (Float, Double)? = nil) -> StrokeSpec {
            StrokeSpec(tool: .marker, radius: r, load: 1 - age, seed: 0.11 + Float(i) * 0.17, color: black,
                       duration: d, path: path, pressure: p, pause: pause)
        }
        // Lands and lifts with the hand: pressure eases in and out.
        let hand: (Float) -> Float = { t in 0.55 * min(t / 0.06, 1) * min((1 - t) / 0.08, 1) + 0.02 }
        // On the move: lands light, lifts while still going.
        let flick: (Float) -> Float = { t in 0.5 * sin(min(max(t, 0), 1) * .pi) + 0.01 }
        a.append(.stroke(spec(14, 0.45, wave(SIMD2(40, y), SIMD2(420, y), amp: 20, cycles: 1), hand)))
        a.append(.stroke(spec(14, 0.12, line(SIMD2(460, y + 50), SIMD2(640, y - 50)), flick)))
        a.append(.stroke(spec(14, 2.0, line(SIMD2(680, y - 40), SIMD2(900, y - 40)), hand)))
        a.append(.stroke(spec(14, 0.6, line(SIMD2(680, y + 30), SIMD2(900, y + 30)), hand, pause: (0.5, 1.0))))
        a.append(.stroke(spec(14, 0.5, line(SIMD2(940, y), SIMD2(1120, y)), { _ in 0.55 }, pause: (0.0, 1.0))))
        a.append(.stroke(spec(9, 0.5, zigzag(origin: SIMD2(1160, y - 45), width: 200, height: 90, rows: 5), hand)))
    }
    a += [.snapshot(0)]
    return a
}

// A pattern layer (render with CARNET_PRINT=1 and the CARNET_PATTERN this
// prints): strokes across the tile's edges and corner, one inside it and
// one made on a copy far from it, which must show on every copy.
func patternScenario(_ mode: PatternRepeat.Mode, sim: Simulator) -> [Action] {
    let tile: SIMD4<Float> = mode == .radial ? SIMD4(260, 40, 120, 150) : SIMD4(240, 180, 160, 120)
    let p = PatternRepeat(mode: mode, tile: tile, count: 6)
    let t = PatternTiling(p, scale: 1, shift: SIMD2(0, 0), canvas: SIMD2(Float(W), Float(H)))
    sim.pattern = t
    print(String(format: "CARNET_PATTERN=%.0f,%.0f,%.0f,%.0f,%d,%d", t.x0, t.y0, t.w, t.h, mode.rawValue, t.count))
    let hand: (Float) -> Float = { t in 0.6 * min(t / 0.08, 1) * min((1 - t) / 0.1, 1) + 0.05 }
    let x0 = tile.x, y0 = tile.y, w = tile.z, h = tile.w
    var a: [Action] = []
    // Across the right edge (back in at the left).
    a.append(.stroke(StrokeSpec(tool: .ink, radius: 7, load: 1, color: black, duration: 0.5,
                                path: wave(SIMD2(x0 + w * 0.45, y0 + h * 0.3), SIMD2(x0 + w * 1.25, y0 + h * 0.3),
                                           amp: 10, cycles: 1), pressure: hand)))
    // Across the top left corner.
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 8, load: 1, seed: 0.3, color: black, duration: 0.4,
                                path: line(SIMD2(x0 - 30, y0 - 25), SIMD2(x0 + 40, y0 + 35)), pressure: hand)))
    // Inside.
    a.append(.stroke(StrokeSpec(tool: .pencil, radius: 2.5, color: black, duration: 0.6,
                                path: wave(SIMD2(x0 + 20, y0 + h * 0.75), SIMD2(x0 + w * 0.7, y0 + h * 0.7),
                                           amp: 12, cycles: 2), pressure: { _ in 0.7 })))
    // On a copy far from the tile.
    a.append(.stroke(StrokeSpec(tool: .marker, radius: 5, load: 1, seed: 0.7, color: black, duration: 0.4,
                                path: line(SIMD2(40, 420), SIMD2(110, 380)), pressure: hand)))
    a.append(.wait(1.5))
    a.append(.snapshot(0))
    return a
}

// Ink pooling and pulling (render with CARNET_PRINT=1). Left: a slow
// stroke that rests at Ink 70, 85 and 100%. Right, a row each: an Ink 100%
// pool, then while it is wet a stroke through it and out, at Ink 100, 50
// and 0% (a near-dry brush, like a stick).
func pullScenario(pullOnly: Bool = false) -> [Action] {
    var a: [Action] = []
    func ink(_ amount: Float, _ r: Float, _ d: Double, _ path: @escaping (Float) -> SIMD2<Float>,
             _ p: @escaping (Float) -> Float, pause: (Float, Double)? = nil) -> StrokeSpec {
        StrokeSpec(tool: .ink, radius: r, load: InkAmount.load(amount), water: InkAmount.water(amount),
                   presence: InkAmount.presence(amount), color: black, duration: d, path: path, pressure: p,
                   pause: pause)
    }
    for (i, amount) in [Float(0.7), 0.85, 1].enumerated() where !pullOnly {
        let y = 110 + Float(i) * 250
        a.append(.stroke(ink(amount, 16, 1.2, wave(SIMD2(60, y), SIMD2(480, y), amp: 30, cycles: 1),
                             bell(0.4, 0.8), pause: (0.5, 1.0))))
    }
    for (i, amount) in [Float(1), 0.5, 0].enumerated() {
        let y = 110 + Float(i) * 250
        a.append(.stroke(ink(1, 22, 0.8, line(SIMD2(640, y), SIMD2(860, y)), bell(0.6, 0.9), pause: (0.5, 0.8))))
        a.append(.wait(0.4))
        a.append(.stroke(ink(amount, 12, 0.45, line(SIMD2(690, y - 120), SIMD2(850, y + 150)), { _ in 0.5 })))
        a.append(.stroke(ink(amount, 12, 0.35, line(SIMD2(820, y + 10), SIMD2(1250, y - 40)), { _ in 0.4 })))
    }
    a += pullOnly ? [.snapshot(0), .wait(3.0), .snapshot(1)] : [.snapshot(0), .wait(10.0), .snapshot(1)]
    return a
}

// MARK: - main

let args = CommandLine.arguments
/// The review sheet's six rows (A-F): oil 100% and 20% paint, ink 100%
/// and 0%, marker age 0 and 100. Left: a stroke that eases in and out and
/// rests a moment before lifting; right: one that eases in and is lifted
/// on the move, its pressure falling.
/// `markers`: instead, the marker fresh and old, across the stroke and as
/// a chisel (whose toggle travels in the water field, see run.cpp).
func reviewScenario(markers: Bool = false) -> [Action] {
    var a: [Action] = []
    let rows: [(ToolKind, Float, Bool)] = markers
        ? [(.marker, 1, false), (.marker, 0, false), (.marker, 1, true), (.marker, 0, true)]
        : [(.oil, 1, false), (.oil, 0.2, false), (.ink, 1, false), (.ink, 0, false), (.marker, 1, false), (.marker, 0, false)]
    func ease(_ t: Float) -> Float { t * t * (3 - 2 * t) }
    func easeIn(_ t: Float) -> Float { t < 0.3 ? t * t / 0.6 : 0.15 + (t - 0.3) / 0.7 * 0.85 }
    for (i, row) in rows.enumerated() {
        let y = 75 + Float(i) * 150
        func spec(_ path: @escaping (Float) -> SIMD2<Float>, _ p: @escaping (Float) -> Float, _ d: Double,
                  pause: (Float, Double)?) -> StrokeSpec {
            var s = StrokeSpec(tool: row.0, radius: 30, duration: d, path: path, pressure: p, pause: pause)
            switch row.0 {
            case .ink:
                s.load = InkAmount.load(row.1); s.water = InkAmount.water(row.1); s.presence = InkAmount.presence(row.1)
            case .marker: s.load = row.1; s.water = row.2 ? 1 : 0
            default: s.load = row.1
            }
            s.color = black
            return s
        }
        // Dry ink runs out sooner: its strokes are shorter, to show the lift.
        let reach: Float = row.0 == .ink && row.1 == 0 ? 0.8 : 1
        let l = line(SIMD2(70, y), SIMD2(70 + 570 * reach, y + 8)), r = line(SIMD2(730, y + 6), SIMD2(730 + 600 * reach, y - 4))
        // Left: eased in and out, then held 0.3 s with the hand's tremor
        // (a fraction of a pixel; the Pencil keeps reporting while held).
        a.append(.stroke(spec({ t in
            let u = min(t / 0.75, 1)
            let w = max(t - 0.7, 0) * 20
            return l(ease(u)) + SIMD2(0.5 * sin(t * 311) * min(w, 1), 0.5 * cos(t * 217 + 1) * min(w, 1))
        }, { t in 0.25 + 0.5 * min(t * 5, 1) }, 1.4, pause: nil)))
        a.append(.stroke(spec({ t in r(easeIn(t)) }, { t in 0.25 + 0.5 * min(t * 5, 1) * (1 - 0.8 * max(t - 0.75, 0) / 0.25) },
                              0.8, pause: nil)))
        a.append(.wait(0.2))
    }
    a.append(.wait(1.5))
    a.append(.snapshot(0))
    return a
}

guard args.count >= 3 else {
    print("usage: strokegen <ink|wash|pencil|oil|mixed|papertest|swatch|flow> <out.dabs> [pencil|water fraction] [presence]")
    exit(1)
}
let sim: Simulator
switch args[1] {
case "swatch": sim = Simulator(width: 300, height: 90)
case "flow": sim = Simulator(width: 160, height: 64)
case "blend": sim = Simulator(width: 640, height: 270)
case "papers": sim = Simulator(width: 600, height: 230)
case "stamps": sim = Simulator(width: 800, height: 560)
case "trim": sim = Simulator(width: 800, height: 300)
default: sim = Simulator(width: W, height: H)
}
switch args[1] {
case "ink": sim.run(inkScenario())
case "pencil": sim.run(pencilScenario())
case "oil": sim.run(oilScenario())
case "mixed": sim.run(mixedScenario())
case "papertest": sim.run(paperTestScenario())
case "wash": sim.run(washScenario())
case "flow": sim.run(flowScenario())
case "interact": sim.run(interactScenario())
case "blend": sim.run(blendScenario())
case "papers": sim.run(paperSwitchScenario())
case "stamps": sim.run(stampScenario())
case "print": sim.run(printScenario())
case "markers": sim.run(markerScenario())
case "review": sim.run(reviewScenario())
case "review-markers": sim.run(reviewScenario(markers: true))
case "pattern":
    let mode = PatternRepeat.Mode.allCases.first { args.count > 3 && $0.title.lowercased().hasPrefix(args[3]) } ?? .grid
    sim.run(patternScenario(mode, sim: sim))
case "pull": sim.run(pullScenario())
case "pullonly": sim.run(pullScenario(pullOnly: true))
case "trim": sim.run(trimScenario(trimmed: args.count > 3 && args[3] == "trimmed", sim: sim))
case "swatch":
    guard args.count >= 4, args[3] == "pencil" || Float(args[3]).map({ (0...1).contains($0) }) == true else {
        print("swatch needs pencil or water fraction (0...1)"); exit(1)
    }
    sim.run(mediaSwatch(pencil: args[3] == "pencil", water: Float(args[3]) ?? 0,
                        presence: args.count > 4 ? Float(args[4]) ?? 0.5 : 0.5))
default: print("unknown scenario"); exit(1)
}
try sim.w.data.write(to: URL(fileURLWithPath: args[2]))

// StrokeEngine.swift
//
// Turns raw Apple Pencil samples into evenly spaced "dabs" along a smooth
// path. Pure Swift (no UIKit / Metal) so it also builds on Linux, where the
// verification harness drives it with scripted strokes.

import Foundation

public enum ToolKind: Int, CaseIterable {
    case ink = 0
    case pencil = 1
    case oil = 2
    /// Drinks wet ink (CARNET_TOOL_SPONGE); lays nothing.
    case sponge = 3
    /// Allscreen: a poster marker's flat, opaque line (CARNET_TOOL_MARKER).
    case marker = 4
    /// A brush imported from Procreate (CARNET_TOOL_IMPORTED): its tip and
    /// grain stamped, its ink laid dry (BrushTip).
    case imported = 5
}

/// Allscreen's ink brush has one setting, Ink (0...1): how much ink the
/// brush carries. A full brush lays wet ink that flows and pools, its film
/// smooth; a nearly dry one drags, its hairs showing (dry brush). The ink
/// prints opaque either way (CARNET_COMPOSITE_PRINT). These give the
/// engine's load, water and hair presence for it.
public enum InkAmount {
    public static let standard: Float = 0.7

    public static func load(_ ink: Float) -> Float { 0.45 + 0.55 * clamped(ink) }
    public static func water(_ ink: Float) -> Float { 0.3 * clamped(ink) }
    public static func presence(_ ink: Float) -> Float { 0.85 - 0.75 * clamped(ink) }

    private static func clamped(_ v: Float) -> Float { min(max(v, 0), 1) }
}

/// One raw stylus sample in canvas pixel space.
public struct StylusSample {
    public var position: SIMD2<Float>
    /// Force normalised by the device's maximum possible force (0...1).
    public var force: Float
    /// Radians; pi/2 means the pencil is perpendicular to the glass.
    public var altitude: Float
    /// Unit vector in canvas space pointing from the tip along the barrel.
    public var azimuth: SIMD2<Float>
    /// Seconds (same clock as UITouch.timestamp / CACurrentMediaTime).
    public var timestamp: Double

    public init(position: SIMD2<Float>, force: Float, altitude: Float,
                azimuth: SIMD2<Float>, timestamp: Double) {
        self.position = position
        self.force = force
        self.altitude = altitude
        self.azimuth = azimuth
        self.timestamp = timestamp
    }
}

/// The forces at the start of an Apple Pencil stroke with an imported brush.
///
/// The Pencil sends its force by radio, later than the glass reports the
/// touch. Until it comes iOS gives every sample the same made-up force, and
/// it may correct them afterwards. A mark made with that force is a stamp
/// the same size and strength however lightly the Pencil lands. So the
/// first samples are held until a force has been read. Those from before
/// the first reading rise to it from nothing, as the real force does.
public struct TouchdownForces {
    /// Samples held at most (some 80 ms at 240 Hz). If no force has been
    /// read by then, the stroke opens with a light touch and follows the
    /// force once it comes.
    public static let longestHold = 20
    public static let lightTouch: Float = 0.02
    /// How long after touchdown to give up on a reading (seconds), and draw
    /// with what iOS says: a Pencil without a force sensor.
    public static let longestWait: Double = 0.25

    private struct Held {
        var sample: StylusSample
        /// Where iOS will report the force read for it, if it will.
        var update: Int?
        var isRead: Bool
    }
    private var held: [Held] = []
    private var began: Double?
    /// The forces iOS gave before the first reading came.
    private var madeUp: [Float] = []
    /// The last force read.
    private var known: Float?
    /// iOS's force is taken as it comes (this Pencil sends none).
    private let trusting: Bool
    /// The Pencil has sent a force during this touch.
    public private(set) var hasRead = false
    /// It has had `longestWait` to send one, and hasn't.
    public private(set) var gaveUp = false

    public init(trusting: Bool = false) { self.trusting = trusting }

    /// Holds a sample. `estimated`: iOS does not have its force yet;
    /// `update`: the index under which it will send it.
    public mutating func hold(_ s: StylusSample, estimated: Bool, update: Int?) {
        let read = take(s, estimated: estimated)
        held.append(Held(sample: s, update: read ? nil : update, isRead: read))
    }

    /// The force read for the sample with this update index has come.
    public mutating func read(_ force: Float, update: Int) {
        hasRead = true
        known = force
        if let i = held.firstIndex(where: { $0.update == update }) {
            held[i].sample.force = force
            held[i].update = nil
            held[i].isRead = true
        }
    }

    /// Whether the stroke can start: the newest sample's force is known, or
    /// an earlier one's is and the tip is on its way, or it has been long
    /// enough.
    public var isReady: Bool {
        guard let first = held.first, let last = held.last else { return false }
        return last.isRead || held.count >= Self.longestHold
            || (known != nil && simd_distance_f(first.sample.position, last.sample.position) >= 6)
    }

    /// The Pencil has lifted already, and forces are still to come.
    public var isWaiting: Bool { held.contains { $0.update != nil } }

    /// The samples held, with the forces known for them.
    public mutating func release() -> [StylusSample] {
        var samples = held.map(\.sample)
        let firstRead = held.firstIndex { $0.isRead }
        let to = firstRead ?? held.count - 1
        if !held.isEmpty {
            let force = firstRead.map { samples[$0].force } ?? known ?? Self.lightTouch
            let start = samples[0].timestamp, time = samples[to].timestamp - start
            for i in 0...to { samples[i].force = time > 0 ? force * Float((samples[i].timestamp - start) / time) : force }
            var last = force
            for i in to..<samples.count {
                if held[i].isRead { last = samples[i].force } else { samples[i].force = last }
            }
        }
        held.removeAll()
        return samples
    }

    /// A sample once the stroke has started: with its own force if it has
    /// been read, else the last that was.
    public mutating func follow(_ s: StylusSample, estimated: Bool) -> StylusSample {
        var s = s
        if !take(s, estimated: estimated) { s.force = known ?? Self.lightTouch }
        return s
    }

    /// Whether the sample's force can be used. Once the Pencil has sent
    /// one, iOS's estimates go by that, unless they are still the first.
    private mutating func take(_ s: StylusSample, estimated: Bool) -> Bool {
        let start = began ?? s.timestamp
        began = start
        if !estimated {
            hasRead = true
        } else if !hasRead {
            if s.timestamp - start > Self.longestWait { gaveUp = true }
            guard trusting || gaveUp else {
                madeUp.append(s.force)
                return false
            }
        } else if madeUp.contains(where: { abs($0 - s.force) < 1e-4 }) {
            return false
        }
        known = s.force
        return true
    }
}

/// Mirrors the C struct `CarnetDab` field for field.
public struct Dab {
    public var pos: SIMD2<Float>
    public var dir: SIMD2<Float>
    public var azimuth: SIMD2<Float>
    public var pressure: Float
    public var altitude: Float
    public var dt: Float
    public var ds: Float
    public var speed: Float
    public var reservoir: Float
    public var seed: Float
    public var strokeTime: Float
    /// Canvas pixels travelled since the stroke began.
    public var travel: Float = 0
    /// Marker: seconds the nib has stood at this spot, soaking into the
    /// paper (CarnetDab.pad1); 0 while it moves.
    public var bleed: Float = 0
    /// Imported brush: how a pattern layer's copy of this dab is turned
    /// (radians, plus Dab.mirrored when it is a mirror image), so its tip
    /// turns with it (CarnetDab.pad1, tipFrame() in CarnetCore.h). 0 for a
    /// dab as it was made.
    public var turn: Float = 0
    /// Added to `turn` for a mirror image (CARNET_TIP_MIRRORED).
    public static let mirrored: Float = 8
}

extension TipDynamics {
    /// Convert path samples into individual stamps immediately before GPU
    /// upload. These are copies. The other brush still gets the raw path.
    /// Reuse channels that imported tips don't consume to keep the shared
    /// Dab layout at 64 bytes. See CarnetTypes.h and tipFrame.
    func stamps(_ path: [Dab], tip: BrushTip, radius: Float, resScale: Float = 1, inverts: Bool = false) -> [Dab] {
        func random(_ key: UInt32) -> Float {
            var h = key
            h = (h ^ (h >> 16)) &* 0x7feb352d
            h = (h ^ (h >> 15)) &* 0x846ca68b
            return Float(h >> 8) / 16777216
        }
        var result = [Dab]()
        result.reserveCapacity(path.count * count)
        for d in path {
            var stamp = d
            let p = overall.value(d.pressure)
            let v = speedInput(d.speed, scale: resScale)
            let scale = diameterFraction(d.pressure, sensitivity: tip.sizePressure) * sizeAtSpeed(d.pressure, v)
            stamp.reservoir = opacity.value(p)
            stamp.dt = 1 + tip.flowPressure * (flow.value(p) - 1)
            if version >= 2 && tip.dualMode > 1 && wetMix > 0 && !inverts {
                // A wet primary and a secondary mask must build up
                // independently. Dilution affects the pigment left after
                // the blend. Use the spare distance channel on paint only.
                stamp.ds = 1 - wetMix * powf(1 - p, 1 + 5 * wetPressure)
            } else if wetMix > 0 {
                // Approximate the pigment available on clear paper. Pressure
                // adds fresh paint to the diluted load. This does not pick
                // up other colours from the canvas.
                let charge = powf(p, 1 + 4 * wetPressure)
                stamp.dt *= 1 - wetMix * (1 - charge)
            }
            // An inverted tip uses travel and elapsed time for erasure.
            if inverts && version >= 2 { stamp.dt = d.dt }
            stamp.strokeTime = bleed.value(p)
            stamp.altitude = depth.isIdentity ? 1 : depth.value(p)
            // No mutable RNG state: coalesced input, replay and a different
            // cut into Metal batches all choose the same stamp count.
            let key = d.travel.bitPattern ^ d.seed.bitPattern
            let n = count - Int((Float(count - 1) * countJitter * random(key)).rounded())
            for i in 0..<n {
                stamp.seed = (d.seed + Float(i) * 0.618034).truncatingRemainder(dividingBy: 1)
                // Scatter the actual centre before binning. Binning each
                // stamp over its entire possible jitter range is expensive,
                // especially on a dual brush with a large secondary tip.
                let salt = key &+ UInt32(i) &* 0x9e3779b9
                stamp.pressure = scale * (1 - tip.sizeJitter * random(salt &+ 0x91))
                if tip.jitter > 0 || longitudinal > 0 {
                    let across = d.turn > Dab.mirrored * 0.5 ? -tip.jitter : tip.jitter
                    let side = SIMD2<Float>(-d.dir.y, d.dir.x) * (across * (2 * random(salt &+ 0x5b) - 1))
                    let along = d.dir * (longitudinal * (2 * random(salt &+ 0xc5) - 1))
                    stamp.pos = d.pos + (side + along) * max(0.5, radius * stamp.pressure)
                }
                result.append(stamp)
            }
        }
        return result
    }
}

public struct BrushConfig {
    public var kind: ToolKind
    /// Maximum contact radius in canvas pixels (the size slider).
    public var radius: Float
    /// 0...1 ink / paint load.
    public var load: Float
    /// Re-forms the brush (bristle clumps, hair pattern, nib shape). The app
    /// draws a new one for every stroke; the default is a fixed per-tool
    /// value so scripted harness strokes stay reproducible.
    public var seed: Float
    /// Continue a stroke part-way: brush load left and distance travelled
    /// so far (a redraw that skips the part of a stroke outside a crop).
    public var resume: StrokeResume?
    /// Ink: the brush never runs dry (stock ink load over 50%). Defaults to
    /// that test on `load`; the app passes the stock ink load's own setting,
    /// as `load` is then the larger of ink and water. Ink only, unless it
    /// is set after.
    public var neverDry: Bool
    /// An imported brush: dab spacing (a share of the tip's diameter), how
    /// far pressure sets its size, and how far its dabs stray across the
    /// stroke (BrushTip).
    public var tipSpacing: Float = 0.1
    public var tipSizePressure: Float = 0
    var tipDynamics: TipDynamics?
    var tipResolution: Float = 1
    /// It is stronger when slow (BrushTip.strongerSlow).
    var tipStrongerSlow = false
    public var tipJitter: Float = 0

    public init(kind: ToolKind, radius: Float, load: Float, seed: Float? = nil, resume: StrokeResume? = nil,
                neverDry: Bool? = nil) {
        self.kind = kind
        self.radius = radius
        self.load = load
        self.seed = seed ?? StrokeEngine.seed(for: kind)
        self.resume = resume
        self.neverDry = kind == .ink && (neverDry ?? StrokeEngine.inkNeverDries(load: load))
    }
}

/// Brush state part-way through a stroke.
public struct StrokeResume {
    public var reservoir: Float
    /// Distance travelled, in the same units as the stroke's samples.
    public var travel: Float
    public init(reservoir: Float, travel: Float) {
        self.reservoir = reservoir
        self.travel = travel
    }
}

public final class StrokeEngine {

    public private(set) var isActive = false
    public private(set) var config = BrushConfig(kind: .pencil, radius: 4, load: 1)

    /// Raw samples not yet fully consumed by the spline (at most 4 kept).
    private var points: [StylusSample] = []
    private var previousPoint: StylusSample?
    private var pending: [Dab] = []

    private var lastMotionTime: Double = 0
    private var lastMotionPos = SIMD2<Float>(0, 0)
    private var hasMoved = false
    private var dabCount = 0
    private var strokeStart: Double = 0
    private var lastDabTime: Double = 0
    private var lastDabPos = SIMD2<Float>(0, 0)
    private var carry: Float = 0            // arc length since the last dab
    /// Ink load above half (the slider's 51% and up) never drains: the
    /// brush puts out a steady amount of ink, set by the load, like a flow
    /// setting. Up to 50% it holds a finite charge and runs dry.
    public static let steadyInkLoad: Float = 0.505

    public static func inkNeverDries(load: Float) -> Bool { load >= steadyInkLoad }
    private var reservoir: Float = 1
    private var smoothPressure: Float = 0
    private var restingPressure: Float = 0
    private var smoothSpeed: Float = 0
    private var direction = SIMD2<Float>(1, 0)
    private var hasDirection = false
    private var seed: Float = 0.37
    private var travel: Float = 0
    /// Touchdown point and the furthest the tip has got from it (brushes).
    private var startPos = SIMD2<Float>(0, 0)
    private var reach: Float = 0
    /// Start taper (0...1) at the furthest point reached so far.
    private var taperScale: Float = 1
    /// The hardest press so far (a tap marks with it), and the speed the
    /// dabs of an imported brush that is stronger when slow are still drawn
    /// at as its stroke opens.
    private var peakPressure: Float = 0
    private var opening: Float = 0
    private var openedAt: Double = 0

    public init() {}

    /// Fixed per-tool seed, the default for scripted strokes.
    public static func seed(for kind: ToolKind) -> Float {
        switch kind {
        case .ink: return 0.613
        case .pencil: return 0.271
        case .oil: return 0.457
        case .sponge: return 0.839
        case .marker: return 0.193
        case .imported: return 0.733
        }
    }

    // MARK: - Pressure

    /// Maps normalised Pencil force to the 0...1 pressure the brushes use.
    /// Apple Pencil reports ~0.24 of maximum for an "average" touch.
    public static func pressureCurve(_ force: Float) -> Float {
        let x = min(max(force / 0.66, 0), 1)
        return Float(pow(Double(x), 0.8))
    }

    // MARK: - Stroke lifecycle

    public func begin(_ s: StylusSample, config: BrushConfig) {
        self.config = config
        isActive = true
        previousPoint = nil
        points = [s]
        pending.removeAll(keepingCapacity: true)
        lastMotionTime = s.timestamp
        lastMotionPos = s.position
        strokeStart = s.timestamp
        lastDabTime = s.timestamp
        lastDabPos = s.position
        carry = 0
        reservoir = config.resume?.reservoir ?? (config.kind == .oil ? config.load
            : config.kind == .marker ? StrokeEngine.markerSoaked(fresh: config.load) : 1)
        smoothPressure = StrokeEngine.pressureCurve(s.force)
        restingPressure = smoothPressure
        peakPressure = smoothPressure
        smoothSpeed = 0
        opening = waitsToMark && config.tipStrongerSlow && config.resume == nil
            ? StrokeEngine.openingSpeed * max(config.tipResolution, 0.01) : 0
        hasDirection = false
        direction = SIMD2<Float>(1, 0)
        seed = config.seed
        travel = config.resume?.travel ?? 0
        hasMoved = false
        dabCount = 0
        startPos = s.position
        reach = 0
        taperScale = tapersStart ? 0 : 1
        // A pencil marks the paper at first contact. A brush waits until it
        // moves or rests: its first dab would otherwise be a round bead at
        // touchdown pressure, which reads as a dot before the stroke's
        // pressure-shaped body. So does the marker, which has no taper: its
        // first dab sweeps back to the touchdown point, and one held still
        // marks within a frame (tick()). A tap still leaves a mark (end()).
        // An imported brush waits too, but opens at the touchdown point.
        if config.kind == .pencil || (config.kind == .imported && !waitsToMark) {
            emitDab(at: s, pressure: smoothPressure, dt: 1.0 / 240.0, ds: spacing(for: smoothPressure))
        }
    }

    /// How long a brush that has not moved yet waits before ink pools under
    /// it. Most strokes start moving within this time after touchdown.
    static let touchdownGrace: Double = 0.12

    // MARK: - Touchdown

    // The tip wobbles a pixel or so as it lands and settles, and it starts
    // slowly. Walked as stroke, the wobble stacks dabs on the touchdown
    // point and the slow start counts as dwell (ink beads where a brush
    // lingers), which together leave a dot. So a brush lays nothing until
    // the tip has left a small dead zone around the touchdown point, then
    // opens over a short taper: pressure (width) and dwell both scale from
    // zero. A tap or a deliberate rest still marks (end(), tick()).

    // An imported brush has no taper of ours: its strokes open as thin and
    // as light as the Pencil's force does, as in Procreate. A dab laid the
    // moment the Pencil lands has no speed yet, and so shows at full
    // strength in a brush that is stronger when slow: a stamp at the head
    // of the lightest stroke. So its first dab, too, waits until the tip
    // leaves the dead zone (or rests, or lifts), and is laid back at the
    // touchdown point with the pressure and heading it has by then.

    /// An imported brush whose first dab waits for the tip to move off
    /// (strokes recorded before dynamics version 4 keep theirs).
    private var waitsToMark: Bool { config.kind == .imported && (config.tipDynamics?.version ?? 0) >= 4 }

    /// The speed (reference pixels a second) at which a stroke opens when
    /// its brush is stronger the slower it goes, whatever the tip's own, and
    /// how long it takes to come down to that (seconds, to 1/e). The tip
    /// starts from rest, so all that slowness adds would otherwise come at
    /// once. In Procreate it comes in over the first tenth of a second or so.
    static let openingSpeed: Float = 6000
    static let openingTime: Double = 0.1

    /// Radius around the touchdown point in which a brush lays nothing.
    var touchdownDeadZone: Float { max(1.0, 0.06 * config.radius) }

    /// Distance past the dead zone over which a brush opens to full pressure.
    var touchdownTaper: Float { max(2.0, 0.35 * config.radius) }

    /// Brushes taper in; a redraw resuming part-way through a stroke does
    /// not, nor do the pencil and the marker, which lay at first contact.
    private var tapersStart: Bool {
        config.kind != .pencil && config.kind != .marker && config.kind != .imported && config.resume == nil
    }

    // MARK: - Marker nib

    // The marker's felt nib holds ink and passes it on: a stroke drains it
    // with the distance it covers, and the barrel refills it with time. A
    // fresh marker (load 1; the app's Age is 1 - load) refills quickly and
    // holds a long line, so it stays soaked; an old one drains within a few
    // nib widths and refills slowly, so its line streaks soon after it
    // starts and more the quicker it goes, and comes back after a rest.
    // CarnetDab.reservoir carries how wet the nib is (markerStarve() in
    // CarnetCore.h).

    /// How wet the nib is as a stroke starts: soaked from its time in the
    /// air, less so for a marker nearly dried out.
    static func markerSoaked(fresh: Float) -> Float {
        0.55 + 0.45 * min(max(fresh, 0), 1).squareRoot()
    }

    /// Refill rate from the barrel, 1 / s.
    static func markerFeed(fresh: Float) -> Float { exp(2.08 * min(max(fresh, 0), 1)) }

    /// Line (in nib radii) that drains a soaked nib by a factor of e.
    static func markerHold(fresh: Float) -> Float { 14 * exp(3.57 * min(max(fresh, 0), 1)) }

    /// Seconds the nib can stand still before it starts to bleed a blot:
    /// a stroke's usual pause as it lands or turns leaves none.
    static let markerBleedGrace: Double = 0.06

    /// Seconds the marker nib has stood still at the tip, past the grace.
    private func markerHeld(at time: Double) -> Float {
        guard config.kind == .marker else { return 0 }
        return Float(max(time - lastMotionTime - StrokeEngine.markerBleedGrace, 0))
    }

    /// Start taper at a dab position; also advances the furthest reach.
    private func startTaper(at pos: SIMD2<Float>) -> Float {
        reach = max(reach, simd_distance_f(pos, startPos))
        let dead = touchdownDeadZone
        let t = min(max((reach - dead) / touchdownTaper, 0), 1)
        taperScale = t * t * (3 - 2 * t)
        return taperScale
    }

    public func add(_ s: StylusSample) {
        guard isActive else { return }
        var s = s
        // A marker held still: the hand's tremor is not motion. Within a
        // pixel or so of where it last moved, the nib stays put, so its
        // felt's streaks stay where they lie instead of filling in.
        if config.kind == .marker,
           simd_distance_f(lastMotionPos, s.position) < max(1, 0.04 * config.radius) {
            s.position = lastMotionPos
        }
        if let last = points.last {
            // Drop exact duplicates (UIKit can repeat a coalesced sample).
            if simd_distance_f(last.position, s.position) < 0.01 && s.timestamp - last.timestamp < 1e-4 {
                return
            }
        }
        if simd_distance_f(lastMotionPos, s.position) >= 0.05 {
            lastMotionTime = s.timestamp
            lastMotionPos = s.position
        }
        // Wobble while the tip settles is not moving off: only leaving the
        // dead zone ends the touchdown grace.
        if !tapersStart || simd_distance_f(s.position, startPos) >= touchdownDeadZone { hasMoved = true }
        peakPressure = max(peakPressure, StrokeEngine.pressureCurve(s.force))
        points.append(s)
        if points.count > 4 { points.removeFirst(points.count - 4) }
        // Segment p1 -> p2 is final once p3 exists (one sample of latency,
        // ~4 ms at 240 Hz).
        if points.count == 4 {
            walkSegment(points[0], points[1], points[2], points[3])
        } else if points.count == 3 {
            walkSegment(previousPoint ?? points[0], points[0], points[1], points[2])
        }
    }

    public func end(_ s: StylusSample?) {
        guard isActive else { return }
        if let s = s { add(s) }
        flushTail()
        // Carry is the distance from the last regularly spaced dab to lift.
        // Finish broad strokes at the actual tip using only that remainder.
        if dabCount == 0, let last = points.last {
            // A tap, or a brush lifted before it moved: one dab at the
            // settled pressure, as much as first contact used to leave.
            // A marker's is the chisel's print, swept nowhere. An imported
            // brush's is as hard as it was pressed: by now the Pencil is
            // lifting off.
            let elapsed = max(last.timestamp - lastDabTime, 1.0 / 240.0)
            let pressure = waitsToMark ? peakPressure : smoothPressure
            emitDab(at: last, pressure: pressure, dt: Float(min(elapsed, 1.0 / 15.0)),
                    ds: config.kind == .marker ? 0 : spacing(for: pressure), taper: false,
                    bleed: markerHeld(at: last.timestamp))
        } else if config.kind != .oil, let last = points.last {
            let elapsed = max(last.timestamp - lastDabTime, 0)
            let held = (config.kind == .ink || config.kind == .sponge || config.kind == .marker)
                && elapsed > 0 && last.timestamp - lastMotionTime >= 0.012
            if carry > 0.05 || held {
                updateDirection(towards: last.position)
                emitDab(at: last, pressure: smoothPressure, dt: Float(min(elapsed, 1.0 / 15.0)), ds: carry,
                        bleed: held ? markerHeld(at: last.timestamp) : 0)
            }
        }
        if config.kind == .oil, dabCount > 0, let last = points.last { liftOil(from: last) }
        isActive = false
        points.removeAll()
    }

    /// Allscreen: an oil brush lifted on the move goes on travelling while
    /// it leaves the canvas (the hand moves on as it rises, some 30 ms).
    /// Its bristles let go unevenly, the weaker first, so the stroke ends
    /// ragged and streaked instead of on the footprint's outline; the flat
    /// keeps its width as it rises. Each of these dabs carries how far the
    /// brush has risen (Dab.bleed, which oil does not otherwise use; see
    /// oilContact in CarnetCore.h). Lifted while still, it leaves its
    /// footprint as it is.
    private func liftOil(from last: StylusSample) {
        let R = max(config.radius, 1)
        let reach = min(smoothSpeed * 0.03, 0.9 * R)
        guard hasDirection, reach > 0.12 * R, smoothPressure > 0.05 else { return }
        let step = max(spacing(for: smoothPressure), 0.5)
        let n = max(Int((reach / step).rounded(.up)), 2)
        let dt = Float(reach / max(smoothSpeed, 1)) / Float(n)
        var s = last
        for i in 1...n {
            let f = Float(i) / Float(n)
            s.position = last.position + direction * (reach * f)
            s.timestamp = last.timestamp + Double(dt * Float(i))
            emitDab(at: s, pressure: smoothPressure * (1 - 0.25 * f), dt: dt, ds: reach / Float(n), taper: false,
                    bleed: min(f * 1.15, 1))
        }
    }

    /// Commit the latest measured tip position in time for this refresh.
    /// A stationary ink brush continues to feed its pool between input events.
    public func tick(now: Double) {
        guard isActive, let last = points.last else { return }
        if config.kind != .oil || now - last.timestamp > 0.012 { flushTail() }
        // An imported brush pressed and held still marks once it has rested.
        if waitsToMark, dabCount == 0, now - strokeStart >= StrokeEngine.touchdownGrace {
            emitDab(at: last, pressure: smoothPressure, dt: 1.0 / 240.0, ds: spacing(for: smoothPressure))
        }
        // A sponge held still keeps drinking, as an ink brush keeps feeding
        // and a marker's felt keeps bleeding into the paper.
        guard config.kind == .ink || config.kind == .sponge || config.kind == .marker else { return }

        if now - lastMotionTime < 0.012 {
            // Wide brushes may move less than one spacing for several frames.
            // Account for that short travel at the tip before lag is visible.
            if last.timestamp - lastDabTime >= 1.0 / 60.0 && carry > 0.05 {
                updateDirection(towards: last.position)
                let dt = min(last.timestamp - lastDabTime, 1.0 / 15.0)
                emitDab(at: last, pressure: smoothPressure, dt: Float(dt), ds: carry)
                carry = 0
            }
            return
        }

        // Right after touchdown the brush is usually about to move. Pooling
        // then would leave a bead where the stroke starts. A sponge is
        // pressed and lifted in a moment, so it drinks from the start.
        if config.kind != .sponge && !hasMoved && now - strokeStart < StrokeEngine.touchdownGrace { return }
        let idle = now - lastDabTime
        guard idle >= 1.0 / 240.0 else { return }
        var s = last
        s.timestamp = now
        smoothSpeed *= Float(exp(-idle * 80))
        // A marker held still keeps its streaks where they lie: the hand's
        // tremor is not travel (which would slide the felt's texture under
        // the nib until it filled in).
        emitDab(at: s, pressure: smoothPressure, dt: Float(min(idle, 1.0 / 15.0)),
                ds: config.kind == .marker ? 0 : carry, taper: false, bleed: markerHeld(at: now))
        carry = 0
    }

    private func flushTail() {
        let n = points.count
        guard n >= 2 else { return }
        let p1 = points[n - 2], p2 = points[n - 1]
        let p0 = n >= 3 ? points[n - 3] : (previousPoint ?? p1)
        var ahead = p2
        if config.kind != .oil { ahead.position += p2.position - p1.position }
        walkSegment(p0, p1, p2, ahead)
        previousPoint = p1
        points.removeAll(keepingCapacity: true)
        points.append(p2)
    }

    public var hasPendingDabs: Bool { !pending.isEmpty }

    public func drainDabs() -> [Dab] {
        let out = pending
        pending.removeAll(keepingCapacity: true)
        return out
    }

    public var currentReservoir: Float { reservoir }
    public var currentTravel: Float { travel }

    // MARK: - Spacing

    /// Distance between dabs for the current tool at a given pressure.
    public func spacing(for pressure: Float) -> Float {
        let R = config.radius
        switch config.kind {
        case .pencil:
            // Graphite is deposited per unit distance. Overlap just enough
            // to keep the narrow point continuous at light pressure.
            let tipRadius: Float = R * (0.52 + 0.48 * pressure)
            return max(0.5, 0.52 * tipRadius)
        case .ink:
            // Must follow the brush's pressure -> radius law in CarnetCore.h
            // (inkBrushDeposit) so a hairline does not bead.
            let r = R * (0.07 + 0.93 * pressure * (0.75 + 0.25 * pressure))
            return max(0.5, 0.34 * max(r, 0.8))
        case .oil:
            // oilFootprint() in CarnetCore.h.
            let p = min(max(pressure, 0), 1)
            let f = max(p * (0.75 + 0.25 * p), 0.02)
            return max(1.0, 0.09 * R * f)
        case .sponge:
            // inkSpongeRadius() in CarnetCore.h: the same width at any
            // pressure. Close dabs, as the oil brush's, since it works wet
            // paint as an empty oil brush does.
            return max(0.5, 0.1 * max(R, 1))
        case .marker:
            // markerCover() in CarnetCore.h sweeps the nib from one dab to
            // the next, so the spacing need only follow the turns.
            return max(0.5, 0.25 * max(R, 1))
        case .imported:
            // The brush's own spacing, of the tip as wide as pressure makes
            // it (tipFrame() in CarnetCore.h).
            let raw = min(max(pressure, 0), 1)
            let sensitivity = min(max(config.tipSizePressure, 0), 1)
            let size = config.tipDynamics?.diameterFraction(raw, sensitivity: sensitivity)
                ?? (1 + (raw - 1) * sensitivity)
            let dynamics = config.tipDynamics
            let v = dynamics?.speedInput(smoothSpeed, scale: config.tipResolution) ?? 0
            let drawn = dynamics?.speedInput(max(smoothSpeed, opening), scale: config.tipResolution)
            return max(0.5, config.tipSpacing * 2 * max(R * size, 0.5)
                       * (dynamics?.spacingScale(raw, v, drawn: drawn) ?? 1))
        }
    }

    /// Conservative pixel radius around a dab centre that a dab can touch.
    public static func reach(for config: BrushConfig) -> Float {
        switch config.kind {
        case .pencil: return config.radius * 5.05 + 2
        case .ink: return config.radius * 1.5 + 3
        case .oil: return config.radius * 1.42 + 3
        case .sponge: return config.radius + 3
        case .marker: return markerReach(radius: config.radius, ds: 0, bleed: Float(StrokeEngine.markerBleedMax))
        case .imported: return BrushTip.reach(radius: config.radius, jitter: config.tipJitter)
        }
    }

    // MARK: - Path walking

    private func walkSegment(_ p0: StylusSample, _ p1: StylusSample, _ p2: StylusSample, _ p3: StylusSample) {
        var a = p1.position
        let b = p2.position
        var chord = simd_distance_f(a, b)
        var behind = p0.position
        // Time the brush rested after touchdown without pooling deposits
        // nothing when it starts to move.
        if dabCount == 0 { lastDabTime = max(lastDabTime, p1.timestamp) }
        // Display ticks may already have accounted for time spent pooling
        // at p1. Resume from the last deposit when that happens.
        let startTime = max(p1.timestamp, lastDabTime)
        let dtSeg = max(p2.timestamp - startTime, 0)

        // Match the original response at 240 Hz across coalesced input rates.
        let sampleInterval = max(0, p2.timestamp - p1.timestamp)
        let targetP = StrokeEngine.pressureCurve(p2.force)
        let startP = smoothPressure
        let blend: Float = config.kind == .oil ? 0.6 : Float(-expm1(-220 * sampleInterval))
        let endP = startP + (targetP - startP) * blend

        let segSpeed = chord / Float(max(dtSeg, 1e-4))
        let speedBlend: Float = config.kind == .oil ? 0.35 : Float(-expm1(-103 * sampleInterval))
        smoothSpeed += (segSpeed - smoothSpeed) * speedBlend

        if waitsToMark && dabCount == 0 {
            guard simd_distance_f(startPos, b) >= touchdownDeadZone else {
                smoothPressure = endP
                return
            }
            // The tip moves off: the stroke is walked from where it landed.
            smoothSpeed = segSpeed
            updateDirection(towards: b)
            var s = p1
            s.position = startPos
            emitDab(at: s, pressure: startP, dt: 1.0 / 240.0, ds: spacing(for: startP))
            a = startPos
            behind = startPos
            chord = simd_distance_f(a, b)
        }

        if chord < 1e-5 {
            // Pressing the point into the sheet can make a dot. Only newly
            // reached pressure compresses more tooth while it stays there.
            if config.kind == .pencil && endP > restingPressure {
                let imprint = 2 * config.radius * (endP - restingPressure)
                emitDab(at: p2, pressure: endP, dt: Float(dtSeg), ds: imprint)
                restingPressure = endP
            }
            smoothPressure = endP
            return
        }
        restingPressure = endP

        // Hermite form of the centripetal Catmull-Rom segment. Compute
        // its tangents once per input sample. Straight, evenly sampled
        // runs need just one line segment, regardless of stroke speed.
        let span = chord.squareRoot()
        let before = max(simd_distance_f(behind, a).squareRoot(), 1e-4)
        let after = max(simd_distance_f(b, p3.position).squareRoot(), 1e-4)
        let delta = b - a
        let m1 = span * ((a - behind) / before - (b - behind) / (before + span)) + delta
        let m2 = span * ((p3.position - b) / after - (p3.position - a) / (span + after)) + delta
        let cubic = m1 + m2 - 2 * delta
        let quadratic = 3 * delta - 2 * m1 - m2
        // Linear interpolation error is bounded by max |P''| / (8*n*n).
        // Limit chord error to 1/8 pixel, including at tight turns.
        let curvature = max(simd_length_f(2 * quadratic), simd_length_f(6 * cubic + 2 * quadratic))
        let steps = max(1, min(64, Int(ceil(curvature.squareRoot()))))
        var prev = a
        for i in 1...steps {
            let t = Float(i) / Float(steps)
            let pt = i == steps ? b : a + ((cubic * t + quadratic) * t + m1) * t
            let segLen = simd_distance_f(prev, pt)
            if segLen <= 0 { continue }
            var walked: Float = 0
            while true {
                let tNow = (Float(i - 1) + walked / segLen) / Float(steps)
                // Tapered dabs are narrower: space them for the size they
                // are drawn at (taperScale only grows, so this errs dense).
                let sp = spacing(for: (startP + (endP - startP) * tNow) * taperScale)
                let need = max(sp - carry, 0)
                if walked + need > segLen { break }
                walked += need
                let f = walked / segLen
                let tt = (Float(i - 1) + f) / Float(steps)
                let pr = startP + (endP - startP) * tt
                let pos = prev + (pt - prev) * f
                updateDirection(towards: pos)
                var s = p1
                s.position = pos
                s.timestamp = startTime + Double(tt) * dtSeg
                s.altitude = p1.altitude + (p2.altitude - p1.altitude) * tt
                s.azimuth = normalizeSafe(p1.azimuth + (p2.azimuth - p1.azimuth) * tt, fallback: p2.azimuth)
                let dt = Float(max(s.timestamp - lastDabTime, 0))
                emitDab(at: s, pressure: pr, dt: dt, ds: carry + need)
                carry = 0
            }
            carry += segLen - walked
            prev = pt
        }
        smoothPressure = endP
    }

    private func updateDirection(towards pos: SIMD2<Float>) {
        let d = pos - lastDabPos
        let len = simd_length_f(d)
        guard len > 1e-3 else { return }
        let nd = d / len
        if !hasDirection {
            direction = nd
            hasDirection = true
        } else {
            // Brushes trail behind the hand; the heading turns with the
            // distance travelled (fully over a dab's spacing), so the hand's
            // tremor as it stops, a fraction of a pixel, leaves the hairs,
            // nib and footprint as they were instead of spinning them.
            let k: Float = config.kind == .oil ? 0.30 : 0.6
            let turn = k * min(len / max(spacing(for: smoothPressure), 0.5), 1)
            direction = normalizeSafe(direction + (nd - direction) * turn, fallback: nd)
        }
    }

    /// Seconds of standing still past which a marker's blot grows no more
    /// (MARKER_BLEED_TIME in CarnetCore.h).
    static let markerBleedMax: Double = 4

    /// Conservative reach of a marker dab around its centre: the chisel's
    /// corners swept back `ds`, grown by its bleed, the lip it floods as it
    /// lands, the ink wicking along the paper's fibres and the edge's
    /// wander (markerCover() in CarnetCore.h).
    public static func markerReach(radius: Float, ds: Float, bleed: Float) -> Float {
        let held = min(max(bleed, 0), Float(markerBleedMax))
        return max(radius, 0.6) * (1.25 + 0.35 * held.squareRoot()) * 1.15 + max(ds, 0) + 3
    }

    /// `taper: false` for a tap or a rest, which mark at full pressure.
    private func emitDab(at s: StylusSample, pressure: Float, dt: Float, ds: Float, taper: Bool = true,
                         bleed: Float = 0) {
        var pressure = pressure, dt = dt
        if taper && tapersStart {
            let k = startTaper(at: s.position)
            if k <= 0 {
                // Still within the touchdown dead zone: no dab. The distance
                // and time spent there are not carried into the first dab.
                lastDabPos = s.position
                lastDabTime = s.timestamp
                return
            }
            pressure *= k
            dt *= k
        }
        // Brush load drains with time on the paper (ink flows) and distance.
        let R = max(config.radius, 1)
        let pf = 0.3 + 0.7 * pressure
        switch config.kind {
        case .ink:
            // Over half load, a brush that never runs dry (a steady flow).
            if !config.neverDry {
                let use = (0.20 * dt + 0.018 * ds / R) * pf / max(config.load, 0.05)
                reservoir = max(0, reservoir - use)
            }
        case .oil:
            if !config.neverDry {
                let use = 0.0105 * ds / R * pf / max(config.load, 0.05)
                reservoir = max(0, reservoir - use)
            }
        case .marker:
            // The barrel refills the nib with time; the line drains it, the
            // more the harder the nib is pressed.
            let fresh = config.load
            reservoir += (1 - reservoir) * (1 - exp(-StrokeEngine.markerFeed(fresh: fresh) * max(dt, 0)))
            let hold = StrokeEngine.markerHold(fresh: fresh) * R
            reservoir *= exp(-max(ds, 0) * (0.55 + 0.45 * pressure) / hold)
        case .pencil, .sponge, .imported:
            break
        }
        travel += ds
        if opening > 0 {
            if dabCount == 0 { openedAt = s.timestamp }
            opening = StrokeEngine.openingSpeed * max(config.tipResolution, 0.01)
                * Float(exp(-max(s.timestamp - openedAt, 0) / StrokeEngine.openingTime))
        }
        let dab = Dab(pos: s.position,
                      dir: direction,
                      azimuth: normalizeSafe(s.azimuth, fallback: SIMD2<Float>(1, 0)),
                      pressure: pressure,
                      altitude: s.altitude,
                      dt: dt,
                      ds: ds,
                      speed: max(smoothSpeed, opening),
                      reservoir: reservoir,
                      seed: seed,
                      strokeTime: Float(s.timestamp - strokeStart),
                      travel: travel,
                      bleed: bleed)
        pending.append(dab)
        dabCount += 1
        lastDabPos = s.position
        lastDabTime = s.timestamp
    }
}

// MARK: - Small vector helpers (Linux has no simd module)

@inline(__always) func simd_length_f(_ v: SIMD2<Float>) -> Float {
    (v.x * v.x + v.y * v.y).squareRoot()
}

@inline(__always) func simd_distance_f(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
    simd_length_f(a - b)
}

@inline(__always) func normalizeSafe(_ v: SIMD2<Float>, fallback: SIMD2<Float>) -> SIMD2<Float> {
    let l = simd_length_f(v)
    return l > 1e-6 ? v / l : fallback
}

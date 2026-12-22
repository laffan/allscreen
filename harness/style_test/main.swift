// A placed piece's style written and read back (file version 15: copies
// turned, sized by an amount and tinted at random about a pivot), and the
// reach of copies so turned and sized.
import Foundation

func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { exit(1) }
}

let doc = StrokeDocument(name: "t", size: SIMD2<Float>(400, 300), scale: 1, surface: 0)
var g = PieceGrid(columns: -1...2, rows: 0...1, gap: SIMD2<Float>(0.2, 0.1))
g.rotates = true
g.scales = true
g.tinting = true
g.seed = 4321
g.scaleAmount = 0.35
g.pivot = SIMD2<Float>(0.125, -0.25)
g.tints = [SIMD3<Float>(1, 0.2, 0.1), SIMD3<Float>(0.1, 0.6, 1)]
let style = PieceStyle(hue: 0.1, tint: SIMD4<Float>(0.5, 0.5, 0.2, 0.4), grid: g)
doc.recordLift(outline: [SIMD2(10, 10), SIMD2(60, 10), SIMD2(60, 50)],
               to: Placement(center: SIMD2(100, 100), scale: 1, rotation: 0.3, style: style), time: 1)
let data = doc.encoded()
let back = try StrokeDocument.decode(data)
guard case .lift(_, let at, _, _, _)? = back.events.last else { check(false, "the lift comes back"); exit(1) }
let r = at.style.grid!
check(r.rotates && r.scales && r.tinting && r.seed == 4321, "flags and seed come back")
check(abs(r.scaleAmount - 0.35) < 1e-6, "Scale's amount comes back")
check(r.pivot == g.pivot, "the pivot comes back")
check(r.tints == g.tints, "the tints come back")
check(at.style == style, "the whole style comes back")
// The inverted tool's strokes (flag 16): written and read back, the old
// eraser (flag 2 alone) still read as the old eraser, and the file's
// version raised only when an inverted stroke is in it.
do {
    func sample(_ x: Float, _ t: Double) -> StylusSample {
        StylusSample(position: SIMD2(x, 40), force: 0.5, altitude: 1.2, azimuth: SIMD2(0, 1), timestamp: t)
    }
    let strokes = StrokeDocument(name: "e", size: SIMD2<Float>(200, 100), scale: 1, surface: 0)
    let old = RecordedTool(kind: .ink, radius: 8, load: 0.5, water: 0, presence: 0.5, color: SIMD3(0, 0, 0),
                           seed: 0.3, erase: true)
    strokes.beginStroke(tool: old, sample: sample(10, 0)); strokes.addSample(sample(40, 0.1)); strokes.endStroke()
    let plain = strokes.encoded()
    let version = { (d: Data) -> UInt32 in d.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
    check(version(plain) < 18, "no inverted stroke: the version older apps read")
    let inv = RecordedTool(kind: .marker, radius: 9, load: 0.85, water: 0, presence: 0, color: SIMD3(0, 0.3, 0),
                           seed: 0.4, erase: true, invert: true)
    strokes.beginStroke(tool: inv, sample: sample(10, 1)); strokes.addSample(sample(60, 1.1)); strokes.endStroke()
    let data = strokes.encoded()
    check(version(data) == 18, "an inverted stroke: version 18")
    let read = try StrokeDocument.decode(data)
    var tools: [RecordedTool] = []
    for e in read.events { if case .stroke(let s) = e { tools.append(s.tool) } }
    check(tools.count == 2 && tools[0].erase && !tools[0].invert, "the old eraser comes back as the old eraser")
    check(tools.count == 2 && tools[1].erase && tools[1].invert && tools[1].kind == .marker, "the inverted marker comes back inverted")
    check(!RecordedTool(kind: .pencil, radius: 2, load: 1, water: 0, presence: 0, color: .zero, seed: 0, invert: true).invert,
          "invert alone (not erasing) is not kept")
}
// Imported brushes: a Procreate brush's settings read into a tip (as the
// attached Platypus brush holds them), and their strokes written with the
// tip (version 19) and read back.
do {
    let platypus: [String: BrushSetting] = [
        "name": .text("Platypus"), "plotSpacing": .number(0.00168098), "dynamicsPressureSize": .number(0.55),
        "dynamicsPressureOpacity": .number(0.3), "paintOpacity": .number(1), "minOpacity": .number(0),
        "maxOpacity": .number(1), "shapeRotation": .number(0.0612289), "shapeAngle": .number(-1.57206),
        "shapeAzimuth": .flag(true), "shapeInverted": .flag(true), "grainDepth": .number(0.966519),
        "textureScale": .number(5.76), "textureMovement": .number(0.76), "textureInverted": .flag(false),
        "textureApplication": .number(0), "textureZoom": .number(0.596795), "grainBlendMode": .number(8),
        "bundledShapePath": .text("Procreate_Library/Platypus_Shape.png"),
        "bundledGrainPath": .text("Procreate_Library/Sandpiper_Grain.png"),
    ]
    var custom = platypus
    custom["dynamicsPressureOverall"] = .text("{0, 0}{1, 1}{0.25, 0.5}")
    custom["dynamicsPressureSizeCurve"] = .text("{0, 0}{1, 1}{0.5, 0.75}")
    custom["dynamicsPressureOpacity"] = .number(-0.29)
    custom["shapeCount"] = .number(0.125)
    custom["plotJitterLongitudinal"] = .number(0.25)
    let pen = BrushTip(id: "pen", settings: custom, hasShape: true, hasGrain: true)
    let response = pen.dynamics!
    check(response.sizeInput(0.25) == 0.75 && response.overall.value(0.125) == 0.25 && pen.opacityPressure == -0.29,
          "pressure through sorted overall and channel knots, negative opacity retained")
    check(TipCurve(.text("{0, 1}{0, 0}")).value(0.3) == 0.3 && TipCurve(.text("{nan, 1}{1, 0}")).value(0.4) == 0.4,
          "invalid curves revert to linear")
    var config = BrushConfig(kind: .imported, radius: 100, load: 1)
    config.tipSpacing = 0.1
    config.tipSizePressure = pen.sizePressure
    config.tipDynamics = response
    let path = StrokeEngine()
    path.begin(sample(10, 0), config: config)
    path.end(sample(120, 0.3))
    var dabs = path.drainDabs()
    dabs[0].pressure = 0.25
    let stamps = response.stamps(dabs, tip: pen, radius: 100)
    let split = dabs.flatMap { response.stamps([$0], tip: pen, radius: 100) }
    check(stamps.count == dabs.count * 3 && stamps.map(\.pos) == split.map(\.pos)
          && stamps[0].seed != stamps[1].seed, "count and jitter stable across batches")
    check(abs(stamps[0].pressure * 20 - path.spacing(for: 0.25)) < 0.001,
          "placement and stamp use the same size curve")
    check(BrushTip(id: pen.id, name: pen.name, numbers: pen.numbers) == pen, "curves survive stroke encoding")
    check(BrushTip(id: pen.id, name: pen.name, numbers: Array(pen.numbers.prefix(36))).dynamics == nil,
          "a legacy stroke keeps the old response")

    // Fine Engraver Triple stores the three spots along the source x axis.
    // Orientation 4 puts that row across the stroke before Follow Stroke.
    let turns: [Float] = [0, 0, .pi, .pi / 2, -.pi / 2, 0]
    check(turns.enumerated().allSatisfy { index, turn in
        let settings: [String: BrushSetting] = ["shapeOrientation": .number(Double(index)),
            "shapeRotation": .number(1), "shapeAngle": .number(0.2)]
        let nib = BrushTip(id: "nib", settings: settings, hasShape: true, hasGrain: false)
        return abs(nib.angle - (0.2 + turn)) < 1e-6 && nib.rotation == 1
            && BrushTip(id: nib.id, name: nib.name, numbers: nib.numbers) == nib
    }, "source orientation adds to the user angle exactly once across replay")
    var dots: [String: BrushSetting] = ["shapeOrientation": .number(4), "shapeRotation": .number(1),
        "plotSpacing": .number(0), "dynamicsPressureBleed": .number(1), "dynamicsPressureSize": .number(0.17)]
    let triple = BrushTip(id: "dots", settings: dots, hasShape: true, hasGrain: true)
    let bleed = triple.dynamics!.bleed
    check(triple.dynamics?.count == 1 && bleed.value(0) == 0 && bleed.value(StrokeEngine.pressureCurve(0.24)) > 0.55
          && abs(bleed.value(1) - 0.668) < 1e-5
          && BrushTip(id: triple.id, name: triple.name, numbers: triple.numbers) == triple,
          "a single multi-spot stamp retains its bleed response on replay")
    dots["dynamicsPressureBleedCurve"] = .text("{0,0}{1,1}{0.5,0.9}")
    let customBleed = BrushTip(id: "custom", settings: dots, hasShape: true, hasGrain: true)
    check(customBleed.dynamics?.bleed.value(0.5) == 0.9, "an explicit bleed curve takes precedence")
    dots["shapeAzimuth"] = .flag(true)
    let tilted = BrushTip(id: "tilted", settings: dots, hasShape: true, hasGrain: true)
    check(tilted.angle == .pi / 2, "Pencil azimuth uses the opposite quarter turn")

    var dynamic = custom
    dynamic["shapeFlipXJitter"] = .flag(true)
    dynamic["renderingRecursiveMixing"] = .flag(true)
    dynamic["plotSpacingSpeed"] = .number(1.5)
    dynamic["dynamicsSpeedSize"] = .number(0.4)
    dynamic["dynamicsPressureShapeRoundness"] = .number(1)
    dynamic["dynamicsPressureShapeRoundnessMinimum"] = .number(0.7)
    let fast = BrushTip(id: "fast", settings: dynamic, hasShape: true, hasGrain: true)
    let fd = fast.dynamics!
    let speed = fd.speedInput(2400, scale: 1)
    check(speed == fd.speedInput(4800, scale: 2) && fd.spacingScale(0.25, speed) > 1,
          "speed response follows document scale")
    check(BrushTip(id: fast.id, name: fast.name, numbers: fast.numbers) == fast && fd.flipX && fd.recursive
          && fd.roundnessMinimum == 0.7, "version 2 retains motion, roundness and flags")
    let grid = CanvasTiles(width: 1200, height: 1200, side: 16)
    var stamp = stamps[0]
    stamp.pos = SIMD2(600, 600)
    stamp.pressure = 0.8
    stamp.reservoir = 0.42
    stamp.dir = SIMD2(1, 0)
    var nib = fast
    nib.azimuth = false
    nib.angle = .pi / 2
    nib.rotation = 1
    nib.roundness = 0.45
    nib.scatter = 0
    let box = grid.stampContact(stamp, radius: 200, tip: nib)
    check(box.width < 140 && box.height >= 320 && box.height < 330,
          "a narrow rotated stamp visits a smaller rectangle")
    let q = nib.roundness * (fd.roundnessMinimum + (1 - fd.roundnessMinimum) * stamp.reservoir)
    var covers = true
    for scatter: Float in [0, 0.03, 0.5] {
        nib.scatter = scatter
        for i in -12...12 {
            let theta = Float(i) * .pi / 12
            stamp.dir = SIMD2(cos(theta), sin(theta))
            let rect = grid.stampContact(stamp, radius: 200, tip: nib)
            for delta: Float in [-1, 0, 1] {
                let a = nib.angle + theta + delta * scatter * .pi
                let x = 160 * (abs(cos(a)) + q * abs(sin(a)))
                let y = 160 * (abs(sin(a)) + q * abs(cos(a)))
                covers = covers && Float(rect.x0) <= 599 - x && Float(rect.x1) >= 601 + x
                    && Float(rect.y0) <= 599 - y && Float(rect.y1) >= 601 + y
            }
        }
    }
    check(covers, "all rotated stamp corners and their composite margin stay inside scheduled tiles")
    nib.scatter = 0
    nib.azimuth = true
    check(grid.stampContact(stamp, radius: 200, tip: nib).width > 320,
          "Pencil azimuth allows any stamp orientation")
    nib.azimuth = false
    stamp.turn = .pi / 2
    check(grid.stampContact(stamp, radius: 200, tip: nib).width > 320,
          "a rotated pattern copy allows any stamp orientation")

    var previous = response.numbers
    previous[0] = 1
    previous[5] = 1
    previous[6] = 0
    previous[7] = 0
    previous[11] = 1
    let original = TipDynamics(previous[...])!
    check(original.numbers == previous && original.version == 1 && original.offsetJitter && original.recursive
          && original.spacingScale(0.25, 1) == 1, "previous pressure strokes retain their flags and spacing")

    // Speed > Size below 0 thins slow strokes (Classic Watercolor Wash).
    var wash = custom
    wash["dynamicsSpeedSize"] = .number(-0.679167)
    let slowThin = BrushTip(id: "wash", settings: wash, hasShape: true, hasGrain: true)
    let sd = slowThin.dynamics!
    check(sd.version == 5 && sd.speedSize == -0.679167 && abs(sd.slowSize - 0.320833) < 1e-5 && fd.slowSize == 1
          && BrushTip(id: slowThin.id, name: slowThin.name, numbers: slowThin.numbers) == slowThin,
          "a negative speed size survives import and stroke encoding")
    let speeds = stride(from: Float(0), through: 60000, by: 250).map { sd.speedInput($0, scale: 1) }
    let sizes = speeds.map { sd.sizeAtSpeed(0.3, $0) }
    check(abs(sizes[0] - sd.slowSize) < 1e-6 && zip(sizes, sizes.dropFirst()).allSatisfy { $0 <= $1 }
          && sizes.allSatisfy { $0 <= 1 } && sizes.last! > 0.99 && sizes[16] < 0.34,
          "a slow stroke starts at its thinnest, stays near it at drawing speed and never passes the chosen size")
    check(speeds.allSatisfy { sd.sizeAtSpeed(0.05, $0) == sd.sizeAtSpeed(1, $0) }
          && sd.sizeAtSpeed(1, sd.speedInput(3000, scale: 1)) == sd.sizeAtSpeed(1, sd.speedInput(6000, scale: 2)),
          "it depends on neither pressure nor document scale")
    wash["dynamicsSpeedSize"] = .number(-1)
    let thinnest = TipDynamics(wash)
    wash["dynamicsSpeedSize"] = .number(.nan)
    check(thinnest.sizeAtSpeed(1, 0) == 0.05 && thinnest.slowSize == 0.05 && TipDynamics(wash).speedSize == 0,
          "the extreme setting still leaves a mark, and a damaged one does nothing")
    var tap = dabs[0]
    tap.speed = 0
    let landing = sd.stamps([tap], tip: slowThin, radius: 100)[0]
    tap.speed = 4000
    check(landing.pressure <= sd.stamps([tap], tip: slowThin, radius: 100)[0].pressure,
          "the first dab is no wider than those after it")
    // Version 2 recordings, made when a negative speed size was dropped.
    var recorded = fd.numbers
    recorded[0] = 2
    let replay = TipDynamics(recorded[...])!
    check(replay.numbers == recorded && replay.version == 2 && replay.speedSize == fd.speedSize
          && replay.sizeAtSpeed(0.25, 0.5) == fd.sizeAtSpeed(0.25, 0.5), "version 2 strokes keep their numbers and size")
    recorded[11] = -0.5
    check(TipDynamics(recorded[...])!.speedSize == 0, "version 2 strokes never thin when slow")
    recorded = sd.numbers
    recorded[0] = 4
    check(TipDynamics(recorded[...])?.numbers == recorded, "pre-grain-change strokes keep version 4")
    recorded[0] = 6
    check(TipDynamics(recorded[...]) == nil, "an unknown version is not guessed at")

    // The start of a stroke: no stamp where the Pencil lands.
    func press(_ x: Float, _ t: Double, _ force: Float) -> StylusSample {
        StylusSample(position: SIMD2(x, 40), force: force, altitude: 1.2, azimuth: SIMD2(0, 1), timestamp: t)
    }
    func opening(_ version: Float, _ forces: [Float], step: Float, slow: Bool = false, heldAt: Double? = nil) -> [Dab] {
        var c = BrushConfig(kind: .imported, radius: 50, load: 1)
        c.tipSpacing = 0.05
        c.tipSizePressure = 1
        c.tipDynamics = TipDynamics(["dynamicsPressureSize": .number(1)])
        c.tipDynamics!.version = version
        c.tipStrongerSlow = slow
        let e = StrokeEngine()
        func at(_ i: Int) -> StylusSample { press(100 + step * Float(i), Double(i) / 240, forces[i]) }
        e.begin(at(0), config: c)
        for i in 1..<(forces.count - 1) { e.add(at(i)) }
        if let t = heldAt { e.tick(now: t) }
        let held = heldAt == nil ? [] : e.drainDabs()
        e.end(at(forces.count - 1))
        return heldAt == nil ? e.drainDabs() : held
    }
    let rising = (0..<48).map { 0.2 * min(Float($0) / 24, 1) }
    let was = opening(3, rising, step: 8), opens = opening(4, rising, step: 8)
    check(was[0].speed == 0 && was[0].strokeTime == 0, "version 3 strokes keep the dab laid at touchdown")
    check(opens[0].pos == SIMD2(100, 40) && opens[0].speed > 1500 && opens[0].dir == SIMD2(1, 0),
          "a stroke opens where the Pencil landed, at the speed and heading it moves off with")
    check(zip(opens, opens.dropFirst()).allSatisfy { $0.pressure <= $1.pressure + 1e-6 && $0.pos.x < $1.pos.x }
          && opens[0].pressure < 0.1 && opens.last!.pressure > 0.37, "it swells with the force, with no dab ahead of it")
    let resting = [Float](repeating: 0.004, count: 6) + [0.05, 0.3, 0.12, 0.01]
    let tapped = opening(4, resting, step: 0.05)
    check(tapped.count == 1 && abs(tapped[0].pressure - StrokeEngine.pressureCurve(0.3)) < 1e-6,
          "a tap leaves one mark, as hard as it was pressed")
    check(opening(4, resting, step: 0.05, heldAt: 0.05).isEmpty && opening(4, resting, step: 0.05, heldAt: 0.13).count == 1,
          "held still, it marks once it has rested")
    let eases = opening(4, [Float](repeating: 0.1, count: 200), step: 4, slow: true)
    check(eases[0].speed == StrokeEngine.openingSpeed && abs(eases.last!.speed - 960) < 1
          && zip(eases, eases.dropFirst()).allSatisfy { $0.speed >= $1.speed - 0.5 },
          "a brush stronger when slow comes to its strength as the stroke gets going")
    var glaze = BrushTip(id: "glaze", settings: ["dynamicsSpeedOpacity": .number(0.45)], hasShape: true, hasGrain: false)
    glaze.maxTransfer = true
    glaze.modulated = false
    glaze.opacityPressure = 1
    var plain = glaze
    plain.maxTransfer = false
    check(glaze.strongerSlow && !plain.strongerSlow, "only a glaze adds to the pressure when slow")

    // The forces at touchdown: iOS's stand-in is .08 until the Pencil's come.
    func touch(_ i: Int, _ f: Float, x: Float = 0) -> StylusSample { press(x, Double(i) / 240, f) }
    var direct = TouchdownForces()
    direct.hold(touch(0, 0.01), estimated: false, update: nil)
    check(direct.isReady && direct.release().map(\.force) == [0.01], "a force already read is drawn at once")
    var late = TouchdownForces()
    for i in 0..<5 { late.hold(touch(i, i == 0 ? 0 : 0.08), estimated: true, update: i) }
    check(!late.isReady && late.isWaiting, "the stand-in never starts a stroke, even when it changes")
    late.hold(touch(5, 0.03), estimated: false, update: nil)
    let begun = late.isReady ? late.release().map(\.force) : []
    check(begun.count == 6 && begun[0] == 0 && begun[5] == 0.03 && zip(begun, begun.dropFirst()).allSatisfy { $0 < $1 },
          "the samples before the first reading rise to it")
    check(late.follow(touch(6, 0.08), estimated: true).force == 0.03
          && late.follow(touch(7, 0.05), estimated: true).force == 0.05, "then the last force read stands in for the stand-in")
    var updated = TouchdownForces()
    for i in 0..<4 { updated.hold(touch(i, 0.08, x: Float(i) * 3), estimated: true, update: 70 + i) }
    updated.read(0.002, update: 70)
    updated.read(0.01, update: 71)
    check(updated.isReady && updated.release().map(\.force) == [0.002, 0.01, 0.01, 0.01], "readings sent later go to their samples")
    var timid = TouchdownForces()
    for i in 0..<TouchdownForces.longestHold { timid.hold(touch(i, 0.08), estimated: true, update: i) }
    check(timid.isReady && timid.release().allSatisfy { $0.force <= TouchdownForces.lightTouch },
          "held long enough, a stroke opens with a light touch")
    let mute = (20..<80).map { timid.follow(touch($0, 0.08), estimated: true).force }
    check(mute[0] == TouchdownForces.lightTouch && mute.last == 0.08 && timid.gaveUp && !timid.hasRead,
          "a Pencil that never sends its force draws with iOS's")
    var trusted = TouchdownForces(trusting: true)
    trusted.hold(touch(0, 0.08), estimated: true, update: 0)
    check(trusted.isReady && trusted.release()[0].force == 0.08, "from then on, from the start")

    let inv = fd.stamps(dabs, tip: fast, radius: 100, inverts: true)
    check(inv[0].ds == dabs[0].ds && inv[0].dt == dabs[0].dt, "inverted tip retains real travel and time")

    var full = custom
    for key in ["Overall", "SizeCurve", "OpacityCurve", "TransferModulationCurve", "BleedCurve", "GrainDepthCurve"] {
        full["dynamicsPressure" + key] = .text("{0, 0}{1, 1}{0.2, 0.3}{0.3, 0.5}{0.6, 0.8}{0.8, 0.9}")
    }
    var largest = BrushTip(id: "full", settings: full, hasShape: true, hasGrain: true)
    largest.pair(with: largest, settings: [:])
    largest.second?.sizeScale = 2
    check(largest.numbers.count == 252 && BrushTip(id: largest.id, name: largest.name, numbers: largest.numbers) == largest,
          "two tips with all six curves fit the stroke's one-byte length and round trip")
    check(BrushTip.reach(radius: 50, jitter: largest.jitterReach) >=
          BrushTip.reach(radius: 100, jitter: largest.second!.jitterReach),
          "undo covers a larger secondary tip in Normal mode")

    let tip = BrushTip(id: "A1", settings: platypus, hasShape: false, hasGrain: false)
    check(tip.name == "Platypus", "the brush's name")
    check(abs(tip.spacing - 0.01414) < 0.0002, "spacing: plotSpacing to the 2/3 (1.4%)")
    check(abs(BrushTip(id: "M", settings: ["plotSpacing": .number(0.4376)], hasShape: true, hasGrain: true).spacing - 0.5763) < 0.001,
          "Meander's dashes: 58% of the tip apart")
    // Procreate's sliders.
    var sized = platypus
    sized["maxSize"] = .number(2.26073); sized["minSize"] = .number(0); sized["paintSize"] = .number(0.290199)
    check(abs(BrushTip.diameter(slider: 0.290199, settings: sized) - 347.7) < 0.5,
          "Size: Platypus as left in Procreate, 348 px across (its strokes on an iPad)")
    check(abs(BrushTip.diameter(slider: 1, settings: sized) - 530 * 2.26073) < 0.5, "at 100%, maxSize")
    var huge = sized
    huge["maxSize"] = .number(9.8)
    check(BrushTip.diameter(slider: 1, settings: huge) == BrushTip.largestDiameter, "a larger one kept to the widest drawn")
    check(abs(BrushTip.diameter(slider: 0, settings: sized) - 530 * 2.26073 * 0.01) < 0.01, "and at the slider's foot, 1%")
    check(BrushTip.startingSliders(sized).size == Float(0.290199) && BrushTip.startingSliders(sized).opacity == 1,
          "the sliders start where Procreate left them")
    var faint = sized
    faint["paintOpacity"] = .number(0); faint["minOpacity"] = .number(0.2); faint["maxOpacity"] = .number(0.8)
    check(BrushTip.startingSliders(faint).opacity == 1, "an opacity left at none starts full")
    check(abs(BrushTip.opacityLoad(slider: 0, settings: faint) - 0.25) < 1e-6
          && abs(BrushTip.opacityLoad(slider: 1, settings: faint) - 1) < 1e-6,
          "Opacity: from minOpacity to maxOpacity, as a share of the most")
    check(tip.azimuth && tip.shapeInvert && !tip.grainInvert, "its flags")
    check(abs(tip.grainMovement - 0.76) < 1e-6 && abs(tip.grainDepth - 0.966519) < 1e-6,
          "its grain: Movement 76%, going most of the way with the tip (its streaks in Procreate)")
    check(abs(tip.grainTile - 2085.3) < 0.1 && abs(tip.grainFollow - 0.403205) < 1e-5, "its size, and how it follows the tip's")
    check(abs(tip.grainPixel(radius: 132, width: 2048) - 2085.3 / 2048) < 1e-3, "at a tip 264 across, its own size")
    check(tip.grainPixel(radius: 33, width: 2048) < 0.6 * tip.grainPixel(radius: 132, width: 2048)
          && tip.grainPixel(radius: 33, width: 1024) == 2 * tip.grainPixel(radius: 33, width: 2048),
          "smaller with a smaller tip, and the same size whatever the image's pixels")
    var still = platypus
    still["textureApplication"] = .number(1)
    still["textureMovement"] = .number(1)
    let lying = BrushTip(id: "T", settings: still, hasShape: true, hasGrain: true)
    check(lying.grainMovement == 0 && lying.grainTile == 0 && lying.grainFollow == 0,
          "a Texturized grain lies on the paper, whatever its Movement")
    check(abs(lying.grainPixel(radius: 5, width: 1024) - 5.76 / Float(2).squareRoot()) < 1e-5
          && lying.grainPixel(radius: 5, width: 1024) == lying.grainPixel(radius: 90, width: 2048),
          "its size by its pixels, whatever the tip's")
    still["grainBlendMode"] = .number(7)
    let subtracted = BrushTip(id: "S", settings: still, hasShape: true, hasGrain: true)
    check(subtracted.grainBlend == 7 && !subtracted.grainInvert, "a subtracted grain is subtracted, not turned round")
    still["grainBlendModeExtended"] = .number(27)
    check(BrushTip(id: "S", settings: still, hasShape: true, hasGrain: true).grainBlend == 27,
          "the extended blend mode (Height) over the plain one")
    var rendered = platypus
    rendered["textureContrast"] = .number(0.149); rendered["textureBrightness"] = .number(-0.049)
    rendered["dynamicsGlazedFlow"] = .number(0.6); rendered["dynamicsPressureOpacityTransfer"] = .number(0.755)
    rendered["renderingMaxTransfer"] = .flag(true); rendered["renderingModulatedTransfer"] = .flag(true)
    rendered["wetEdgesAmount"] = .number(0.22); rendered["dynamicsPressureBleed"] = .number(1)
    rendered["dynamicsJitterOpacity"] = .number(0.15)
    let r = BrushTip(id: "R", settings: rendered, hasShape: true, hasGrain: true)
    check(r.grainBlend == 8 && abs(r.grainContrast - 0.149) < 1e-6 && abs(r.grainBrightness + 0.049) < 1e-6,
          "its grain's blend (Linear Burn), contrast and brightness")
    check(abs(r.flow - 0.6) < 1e-6 && abs(r.flowPressure - 0.755) < 1e-6 && r.maxTransfer && r.modulated,
          "its flow and rendering mode")
    check(abs(r.wetEdges - 0.22) < 1e-6 && r.bleedPressure == 1 && abs(r.opacityJitter - 0.15) < 1e-6,
          "its wet edges, bleed and opacity jitter")
    var solid = rendered
    solid["alphaThreshold"] = .flag(true); solid["alphaThresholdAmount"] = .number(0.3)
    solid["paintOpacity"] = .number(0.2); solid["maxOpacity"] = .number(0.9)
    let t2 = BrushTip(id: "Q", settings: solid, hasShape: true, hasGrain: true)
    check(t2.alphaThreshold == 0.3 && r.alphaThreshold == nil, "its alpha threshold, when it has one")
    check(abs(t2.opacity - 0.9) < 1e-6, "its opacity is its most (paintOpacity is only the last one chosen)")
    check(BrushTip(id: "Q", name: t2.name, numbers: t2.numbers) == t2, "the threshold comes back from its numbers")
    check(BrushTip(id: "R", name: r.name, numbers: r.numbers) == r, "all of it comes back from its numbers")
    var quick = rendered
    quick["dynamicsSpeedOpacity"] = .number(0.89); quick["dynamicsJitterSize"] = .number(0.8)
    quick["dualBlendMode"] = .number(9)
    var dual = BrushTip(id: "D", settings: quick, hasShape: true, hasGrain: true)
    check(abs(dual.speedOpacity - 0.89) < 1e-6 && abs(dual.sizeJitter - 0.8) < 1e-6, "its speed opacity and size jitter")
    check(dual.second == nil && dual.dualMode == 0, "one brush until it is paired")
    var sub = platypus
    sub["maxSize"] = .number(0.659); sub["minSize"] = .number(0.143)
    sub["dualBlendMode"] = .number(0); sub["grainBlendMode"] = .number(20)
    dual.pair(with: BrushTip(id: "x", settings: sub, hasShape: true, hasGrain: false), settings: quick)
    check(dual.dualMode == 10 && dual.second?.id == "D" + BrushTip.secondSuffix && dual.second?.grainBlend == 20
          && dual.second?.second == nil, "a dual brush: its second, combined by the first's mode (Color Dodge)")
    quick["dualBlendModeExtended"] = .number(6)
    var extended = BrushTip(id: "E", settings: quick, hasShape: true, hasGrain: true)
    extended.pair(with: dual.second!, settings: quick)
    check(extended.dualMode == 7, "the extended mode over the plain one")
    var first = quick
    first["maxSize"] = .number(0.392); first["minSize"] = .number(0.000146)
    check(abs(BrushTip.secondScale(slider: 0.2, first: first, second: sub)
              - BrushTip.diameter(slider: 0.2, settings: sub) / BrushTip.diameter(slider: 0.2, settings: first)) < 1e-5
          && BrushTip.secondScale(slider: 0.2, first: first, second: sub) > 3,
          "the second's size: its own at the same slider, to the first's")
    dual.second?.sizeScale = 3.1
    let back2 = BrushTip(id: "D", name: dual.name, numbers: dual.numbers)
    check(back2 == dual && back2.second?.sizeScale == 3.1, "a dual brush comes back whole from its numbers")
    check(BrushTip(id: "D", name: dual.name, numbers: Array(dual.numbers.prefix(36))).second == nil,
          "and without its second's numbers, as one brush")
    let older = BrushTip(id: "O", name: "Old", numbers: Array(r.numbers.prefix(20)))
    check(older.grainBlend == 1 && older.flow == 1 && !older.maxTransfer && older.wetEdges == 0,
          "an earlier version's shorter numbers: the rest as Procreate's defaults")
    if let data = try? JSONEncoder().encode(r), let back = try? JSONDecoder().decode(BrushTip.self, from: data) {
        check(back == r, "saved and read back")
    } else {
        check(false, "saved and read back")
    }
    var bare = platypus
    bare["bundledGrainPath"] = nil
    check(BrushTip(id: "N", settings: bare, hasShape: false, hasGrain: false).grainDepth == 0, "no grain named: none drawn")
    bare["bundledGrainPath"] = .text("Brush-Preset-Blank.png")
    check(BrushTip(id: "N", settings: bare, hasShape: false, hasGrain: false).grainDepth == 0, "nor for a blank one")
    check(!tip.hasShape && !tip.hasGrain, "no images in the file: the round tip and the stand-in")
    let odd = BrushTip(id: "B", settings: ["plotSpacing": .number(-3), "shapeRoundness": .number(9),
                                            "grainDepth": .number(.nan)], hasShape: true, hasGrain: true)
    check(odd.spacing == 0.003 && odd.roundness == 1 && odd.grainDepth == 0 && odd.name == "Brush",
          "settings out of range are brought in")

    func sample(_ x: Float, _ t: Double) -> StylusSample {
        StylusSample(position: SIMD2(x, 40), force: 0.5, altitude: 1.2, azimuth: SIMD2(0, 1), timestamp: t)
    }
    let strokes = StrokeDocument(name: "i", size: SIMD2<Float>(200, 100), scale: 1, surface: 0)
    let tool = RecordedTool(kind: .imported, radius: 12, load: 1, water: 0, presence: 0, color: SIMD3(0.1, 0, 0),
                            seed: 0.5, tip: tip)
    strokes.beginStroke(tool: tool, sample: sample(10, 0)); strokes.addSample(sample(80, 0.1)); strokes.endStroke()
    let erase = RecordedTool(kind: .imported, radius: 12, load: 1, water: 0, presence: 0, color: .zero,
                             seed: 0.6, erase: true, invert: true, tip: odd)
    strokes.beginStroke(tool: erase, sample: sample(40, 1)); strokes.addSample(sample(60, 1.1)); strokes.endStroke()
    let data = strokes.encoded()
    let version = data.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    check(version == 19, "an imported brush's stroke: version 19")
    let read = try StrokeDocument.decode(data)
    var tools: [RecordedTool] = []
    for e in read.events { if case .stroke(let s) = e { tools.append(s.tool) } }
    check(tools.count == 2 && tools[0].kind == .imported && tools[0].tip == tip, "its tip comes back whole")
    check(tools.count == 2 && tools[1].invert && tools[1].tip == odd, "and the inverted one's")
    check(RecordedTool(kind: .ink, radius: 2, load: 1, water: 0, presence: 0, color: .zero, seed: 0, tip: tip).tip == nil,
          "other tools keep no tip")
    // A later version's longer list of numbers: the known ones are read.
    let more = BrushTip(id: "C", name: "More", numbers: tip.numbers + [7, 8, 9])
    check(more == BrushTip(id: "C", name: "More", numbers: tip.numbers), "numbers a later version adds are passed over")
}
// Tint alone still makes a jittered grid; tints kept while Tint is off.
var t = PieceGrid(columns: 0...1, rows: 0...0, gap: .zero)
t.tints = [SIMD3<Float>(0, 0, 1)]
check(!t.isJittered, "tints with Tint off: no jitter")
t.tinting = true
t.seed = 7
check(t.isJittered && t.jitterCode == 28, "Tint alone jitters (seed * 4, no turn or size flags)")
// The reach: turned about an off-centre pivot reaches further on the far side.
var j = PieceGrid(columns: 0...1, rows: 0...0, gap: .zero)
j.rotates = true
let size = SIMD2<Float>(100, 50)
let mid = j.jitterReach(size: size)
let off = j.jitterReach(size: size, pivot: SIMD2<Float>(90, 25))
print("reach about the middle \(mid), about (90, 25) \(off)")
check(abs(mid - (Float(125).squareRoot() * 5 - 25)) < 1e-3, "about the middle: half the diagonal less half the short side")
check(off > mid, "about a pivot near one end, further")
j.rotates = false
j.scales = true
j.scaleAmount = 0.2
let sc = j.jitterReach(size: size)
check(abs(sc - 10) < 1e-3, "sized 20% about the middle: a tenth of the width past the box")
// A flipped placement (version 17): written as a negative scale, read back
// as mirrored with its scale; a drawing with none keeps its older version.
let flip = StrokeDocument(name: "f", size: SIMD2<Float>(400, 300), scale: 1, surface: 0)
flip.recordLift(outline: [SIMD2(10, 10), SIMD2(60, 10), SIMD2(60, 50)],
                to: Placement(center: SIMD2(100, 100), scale: 1.5, rotation: -0.4, mirrored: true), time: 1)
flip.recordImage(PlacedImage(data: [1, 2, 3], width: 1, height: 1),
                 at: Placement(center: SIMD2(50, 60), scale: 0.5, rotation: 0, mirrored: true), tears: [], time: 2)
let flipData = flip.encoded()
let flipVersion = flipData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
check(flipVersion == 17, "a flipped placement is written as version 17")
let flipBack = try StrokeDocument.decode(flipData)
guard case .lift(_, let fl, _, _, _)? = flipBack.events.first,
      case .image(_, let fi, _, _)? = flipBack.events.last else { check(false, "the flipped events come back"); exit(1) }
check(fl.mirrored && fl.scale == 1.5 && abs(fl.rotation + 0.4) < 1e-6, "a flipped lift comes back flipped, its scale positive")
check(fi.mirrored && fi.scale == 0.5, "a flipped image comes back flipped")
let plainVersion = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
check(plainVersion == 15, "with nothing flipped, the version stays as it was (15 here)")
// Crop (a project's): the drawing shows the region alone, at its own scale
// and on the same paper, keeping its id; its marks and a pattern's tile move
// by the region's corner.
let page = StrokeDocument(name: "p", size: SIMD2<Float>(400, 300), scale: 2, surface: 0)
page.pattern = PatternRepeat.starting(size: page.size)
page.recordLift(outline: [SIMD2(110, 60), SIMD2(160, 60), SIMD2(160, 100)],
                to: Placement(center: SIMD2(150, 90), scale: 1, rotation: 0), time: 1)
page.recordImage(PlacedImage(data: [1, 2, 3], width: 1, height: 1),
                 at: Placement(center: SIMD2(200, 150), scale: 0.5, rotation: 0), tears: [], time: 2)
let cut = page.trimmed(origin: SIMD2<Float>(100, 50), size: SIMD2<Float>(200, 120))
check(cut.id == page.id && cut.name == page.name, "a cropped drawing keeps its id and name")
check(cut.scale == page.scale && cut.density == page.density, "same scale and paper density")
check(cut.canvasSize.width == 400 && cut.canvasSize.height == 240, "its canvas is the region's pixels (200 x 120 at 2)")
check(cut.paperOrigin == page.paperOrigin + SIMD2<Float>(100, 50), "the paper stays where it was under the marks")
guard case .lift(let cutOutline, let cutTo, _, _, _)? = cut.events.first,
      case .image(_, let cutAt, _, _)? = cut.events.last else { check(false, "the cropped events come"); exit(1) }
check(cutOutline.first == SIMD2<Float>(10, 10) && cutTo.center == SIMD2<Float>(50, 40),
      "a lift moves by the region's corner")
check(cutAt.center == SIMD2<Float>(100, 100), "an image moves by the region's corner")
let tile0 = page.pattern!.tile, tile1 = cut.pattern!.tile
check(tile1 == SIMD4<Float>(tile0.x - 100, tile0.y - 50, tile0.z, tile0.w), "the pattern's tile moves with the page")
check(cut.events.count == page.events.count, "every event is kept")

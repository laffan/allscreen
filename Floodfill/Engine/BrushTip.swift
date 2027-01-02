// BrushTip.swift
//
// An imported brush's tip (ToolKind.imported): the settings of a Procreate
// brush, read from its file (BrushCodec.c), in the engine's terms
// (CarnetTipParams in CarnetTypes.h, carnet::tipCover in CarnetCore.h).
// Pure Swift, so the harness tests it and the stroke files on Linux.
//
// Procreate does not publish its brush format. The settings' names are
// its own (as the file holds them); what each does is read from the
// Procreate Handbook's description of the Brush Studio where it says,
// and otherwise inferred:
//   plotSpacing      Spacing: dabs plotSpacing^(2/3) of the tip's width
//                    apart. Measured, not read: Meander's dashes (0.44 ->
//                    0.61 of its tip) and the faint ripple in Platypus's
//                    own preview (0.0017 -> about 1.5%); Procreate's
//                    strokes show no dab rhythm at small spacings
//   shapeRotation    Rotation, -1 (against the stroke) .. 1 (Follow Stroke)
//   shapeAngle       the shape's own turn, radians
//   shapeOrientation the source's quarter turn before stroke rotation
//   shapeAzimuth     Azimuth: the shape follows the Pencil's lean instead
//   shapeScatter     Scatter: each dab turned at random
//   shapeRoundness   Roundness: the shape squashed across
//   shapeInverted    the shape image's dark is the paint (white otherwise)
//   plotJitter       Jitter: dabs strewn across the stroke
//   maxOpacity       opacity limit for a dab in recursive accumulation
//                    modes or the stroke otherwise. paintOpacity is the
//                    opacity last chosen in Procreate.
//   dynamicsPressureSize, dynamicsPressureOpacity
//                    how far pressure sets size and opacity
//   grainDepth       Depth: how strongly the grain shows
//   textureApplication  1 Texturized: the grain lies still on the paper;
//                    0 Moving: textureMovement says how it goes
//   textureMovement  grain movement, combined with textureZoom in
//                    tipParams. A cropped grain rolls over the paper at
//                    full movement. A following grain travels with the tip.
//   textureScale     Scale. Texturized, a grain pixel is textureScale /
//                    sqrt 2 reference pixels; Moving, the whole image is
//                    256 sqrt 2 textureScale across, whatever its pixels
//   textureZoom      Zoom, for a Moving grain: 1 Cropped, the size above;
//                    0 Follow Size, that much at a tip 264 px across and
//                    in proportion to the tip
//   textureInverted  the grain image's dark lets the paint through
//   grainBlendMode   how the grain goes into the shape: Procreate's blend
//                    modes by number (grainBlendModeExtended when there,
//                    which adds 27 Height and 28 Linear Height)
//   textureContrast, textureBrightness  the grain's, before it is blended
//   dynamicsGlazedFlow  Flow: each dab's share of the way to full
//   dynamicsPressureOpacityTransfer  how far pressure sets the flow
//   renderingMaxTransfer, renderingModulatedTransfer  the rendering mode:
//                    a glaze raises the stroke to each dab's own level
//                    and no further; modulated, a dab's share goes by what
//                    is left
//   wetEdgesAmount   Wet edges
//   dynamicsPressureBleed  Bleed: light pressure lets only the shape's
//                    and grain's light through
//   dynamicsJitterOpacity  each dab's opacity lowered at random
//   alphaThreshold, alphaThresholdAmount  the stroke solid wherever it
//                    shows more than the amount, and nothing elsewhere
//   dynamicsJitterSize  each dab made smaller at random
//   dynamicsSpeedSize  Speed > Size: above 0 fast strokes are thinner,
//                    below 0 slow ones are
//   dynamicsSpeedOpacity  Speed > Opacity: above 0 fast strokes are
//                    fainter, below 0 slow ones are. In a maximum transfer
//                    glaze it strengthens slow ones (tipOpacity in
//                    CarnetCore.h)
//   Sub01/Brush.archive  a dual brush's second brush, with its own images
//                    (Sub01/Shape.png, Grain.png) and settings; the first's
//                    dualBlendMode (dualBlendModeExtended when there)
//                    combines the two, as Procreate's shaders do
// How the blends, contrast, bleed, flow, the modes and wet edges work is
// Procreate's own, read from its shaders (docs/imported-brushes.md).
// The grain's sizes were measured, not read anywhere: each brush's own
// preview (QuickLook/Thumbnail.png, 264 ppi) matched against its grain
// image at every size (docs/imported-brushes.md has the numbers). In both
// images white is the paint; shapeInverted and textureInverted turn that.
// The brush's size and opacity come from sliders as Procreate's
// (BrushTip.diameter, BrushTip.opacityLoad): Size runs from minSize to
// maxSize, 530 reference pixels across at a size of 1 (Procreate's
// previews, and Platypus's strokes on an iPad at its paintSize, fit it);
// Opacity from minOpacity to maxOpacity. paintSize and paintOpacity, the
// sliders as last left in Procreate, are where they start.

import Foundation

/// One setting from a brush file, by Procreate's own name for it.
public enum BrushSetting: Codable, Equatable {
    case number(Double)
    case flag(Bool)
    case text(String)

    var number: Double? {
        switch self {
        case .number(let v): return v
        case .flag(let b): return b ? 1 : 0
        case .text: return nil
        }
    }
}

/// The archive puts the two ends first, then the interior knots in edit
/// order. Interpolate between sorted knots without extrapolating. A missing,
/// malformed or identity curve needs no storage in a recorded stroke.
struct TipCurve: Equatable {
    private var knots: [SIMD2<Float>] = []

    init(_ setting: BrushSetting? = nil) {
        self.init(points: Self.parse(setting))
    }

    private static func parse(_ setting: BrushSetting?) -> [SIMD2<Float>] {
        guard case let .text(text)? = setting, text.first == "{", text.last == "}" else { return [] }
        var points: [SIMD2<Float>] = []
        for pair in text.dropFirst().dropLast().components(separatedBy: "}{") {
            let xy = pair.components(separatedBy: ",")
            guard xy.count == 2, let x = Float(xy[0].trimmingCharacters(in: .whitespaces)),
                  let y = Float(xy[1].trimmingCharacters(in: .whitespaces)) else { return [] }
            points.append(SIMD2(x, y))
        }
        return points
    }

    fileprivate init(points: [SIMD2<Float>]) {
        guard (2...6).contains(points.count),
              points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return }
        let sorted = points.sorted { $0.x < $1.x }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.x < $1.x }),
              sorted != [SIMD2(0, 0), SIMD2(1, 1)] else { return }
        knots = sorted
    }

    func value(_ x: Float) -> Float {
        guard var a = knots.first else { return x }
        if x <= a.x { return a.y }
        for b in knots.dropFirst() {
            if x <= b.x { return a.y + (b.y - a.y) * ((x - a.x) / (b.x - a.x)) }
            a = b
        }
        return a.y
    }

    var isIdentity: Bool { knots.isEmpty }
    var numbers: [Float] { [Float(knots.count)] + knots.flatMap { [$0.x, $0.y] } }

    init?(reading values: inout ArraySlice<Float>) {
        guard let n = values.popFirst(), (0...6).contains(n), n.rounded() == n else { return nil }
        var points: [SIMD2<Float>] = []
        for _ in 0..<Int(n) {
            guard let x = values.popFirst(), let y = values.popFirst() else { return nil }
            points.append(SIMD2(x, y))
        }
        self.init(points: points)
    }
}

struct TipDynamics: Equatable {
    var overall: TipCurve
    var size: TipCurve
    var opacity: TipCurve
    var flow: TipCurve
    var bleed: TipCurve
    var depth: TipCurve
    var count: Int
    var countJitter: Float
    var depthJitter: Float
    var depthMinimum: Float
    var offsetJitter: Bool
    var flipX: Bool
    var flipY: Bool
    var longitudinal: Float
    var recursive: Bool
    var wetMix: Float
    var wetPressure: Float
    // Older stroke files retain their original grain motion and wet flow,
    // before version 3 their opacity and speed responses, and before
    // version 4 the dab they laid as the Pencil landed. Version 5
    // changes how moving grain builds up on some dual brushes.
    var version: Float = 5
    var roundnessMinimum: Float = 1
    var speedSpacing: Float = 0
    /// Speed > Size, -1...1: above 0 thins fast strokes, below 0 slow ones.
    var speedSize: Float = 0

    init(_ settings: [String: BrushSetting]) {
        func value(_ key: String, max limit: Double = 1) -> Float {
            let v = settings[key]?.number ?? 0
            return v.isFinite ? Float(min(max(v, 0), limit)) : 0
        }
        overall = TipCurve(settings["dynamicsPressureOverall"])
        size = TipCurve(settings["dynamicsPressureSizeCurve"])
        opacity = TipCurve(settings["dynamicsPressureOpacityCurve"])
        flow = TipCurve(settings["dynamicsPressureTransferModulationCurve"])
        bleed = TipCurve(settings["dynamicsPressureBleedCurve"])
        depth = TipCurve(settings["dynamicsPressureGrainDepthCurve"])
        count = 1 + Int((value("shapeCount") * 15).rounded())
        countJitter = value("shapeCountJitter")
        depthJitter = value("grainDepthJitter")
        depthMinimum = value("grainDepthMinimum")
        offsetJitter = value("textureOffsetJitter") > 0
        flipX = value("shapeFlipXJitter") > 0
        flipY = value("shapeFlipYJitter") > 0
        longitudinal = value("plotJitterLongitudinal", max: 4)
        recursive = value("renderingRecursiveMixing") > 0
        wetMix = recursive ? value("dynamicsMix") : 0
        wetPressure = value("dynamicsPressureMix")
        if value("dynamicsPressureShapeRoundness") > 0 {
            roundnessMinimum = 1 - value("dynamicsPressureShapeRoundness")
                * (1 - value("dynamicsPressureShapeRoundnessMinimum"))
        }
        speedSpacing = value("plotSpacingSpeed", max: 4)
        let thinning = settings["dynamicsSpeedSize"]?.number ?? 0
        speedSize = thinning.isFinite ? Float(min(max(thinning, -1), 1)) : 0
    }

    func sizeInput(_ p: Float) -> Float { size.value(overall.value(p)) }

    // Interpolate geometrically from fixed diameter to pressure-proportional
    // diameter. Linear interpolation gave light strokes a large fixed width.
    // Use the same law for both tip paths and stamp geometry.
    func diameterFraction(_ pressure: Float, sensitivity: Float) -> Float {
        if sensitivity <= 0 { return 1 }
        let input = sizeInput(pressure)
        if sensitivity >= 1 { return input }
        return powf(max(0.001, input), sensitivity)
    }

    /// Speed is in canvas pixels per second. Use one response for both
    /// paths and the stamp, independent of document scale.
    func speedInput(_ speed: Float, scale: Float) -> Float {
        let v = max(speed, 0) / max(scale, 0.01)
        return v / (v + 2400)
    }

    // Approximate speed thinning as a change in the remaining range.
    // Full pressure can still reach the diameter chosen by the artist.
    // A negative setting thins slow strokes instead, whatever the pressure.
    // Ordinary drawing speeds stay close to the width at rest, so a stroke
    // never starts with a dab wider than the ones that follow.
    func sizeAtSpeed(_ p: Float, _ v: Float) -> Float {
        guard speedSize < 0 else { return 1 - speedSize * v * (1 - overall.value(p)) }
        // `v` is speedInput's s / (s + 2400): back to s over 12000.
        let fast = powf(0.2 * v / max(1 - v, 0.001), 4)
        return max(0.05, 1 + speedSize / (1 + fast))
    }

    /// The share of the chosen diameter a slow stroke is drawn at. Grain
    /// that follows the brush size goes by this width. It is the same all
    /// along a stroke, so the grain keeps its phase.
    var slowSize: Float { max(0.05, 1 + min(speedSize, 0)) }

    /// `drawn`: the speed the dabs are drawn at, if not the tip's own `v`
    /// (faster as a stroke opens, see StrokeEngine.openingSpeed).
    func spacingScale(_ p: Float, _ v: Float, drawn: Float? = nil) -> Float {
        sizeAtSpeed(p, drawn ?? v) * (1 + speedSpacing * v)
    }

    // Appended after the second brush. A stroke stores the total count in
    // one byte: at most 36 + 12 + 6 * 13 = 126 floats per brush.
    var numbers: [Float] {
        var values: [Float] = [version, Float(count), countJitter, depthJitter, depthMinimum]
        if version >= 2 {
            // Share one flag slot to retain the 126-number limit per tip.
            let flags = (offsetJitter ? 1 : 0) | (flipX ? 2 : 0) | (flipY ? 4 : 0) | (recursive ? 8 : 0)
            values += [Float(flags), roundnessMinimum, speedSpacing, longitudinal, wetMix, wetPressure, speedSize]
        } else {
            values += [offsetJitter ? 1 : 0, flipX ? 1 : 0, flipY ? 1 : 0,
                       longitudinal, wetMix, wetPressure, recursive ? 1 : 0]
        }
        return values + [overall, size, opacity, flow, bleed, depth].flatMap { $0.numbers }
    }

    init?(_ v: ArraySlice<Float>) {
        guard v.count >= 18, let first = v.first, [1, 2, 3, 4, 5].contains(first), v.prefix(12).allSatisfy({ $0.isFinite }) else { return nil }
        let a = Array(v.prefix(12))
        var rest = v.dropFirst(12)
        guard let overall = TipCurve(reading: &rest), let size = TipCurve(reading: &rest),
              let opacity = TipCurve(reading: &rest), let flow = TipCurve(reading: &rest),
              let bleed = TipCurve(reading: &rest), let depth = TipCurve(reading: &rest) else { return nil }
        self.overall = overall
        self.size = size
        self.opacity = opacity
        self.flow = flow
        self.bleed = bleed
        self.depth = depth
        count = Int(min(max(a[1], 1), 16))
        countJitter = min(max(a[2], 0), 1)
        depthJitter = min(max(a[3], 0), 1)
        depthMinimum = min(max(a[4], 0), 1)
        longitudinal = min(max(a[8], 0), 4)
        wetMix = min(max(a[9], 0), 1)
        wetPressure = min(max(a[10], 0), 1)
        version = a[0]
        if version >= 2 {
            let flags = Int(min(max(a[5], 0), 15))
            offsetJitter = flags & 1 != 0
            flipX = flags & 2 != 0
            flipY = flags & 4 != 0
            recursive = flags & 8 != 0
            roundnessMinimum = min(max(a[6], 0), 1)
            speedSpacing = min(max(a[7], 0), 4)
            speedSize = min(max(a[11], version >= 3 ? -1 : 0), 1)
        } else {
            offsetJitter = a[5] != 0
            flipX = a[6] != 0
            flipY = a[7] != 0
            recursive = a[11] != 0
        }
    }
}

public struct BrushTip: Codable, Equatable {
    /// The brush in the app's library (ImportedBrushes: its folder).
    public var id: String
    public var name: String
    /// Dab spacing, a share of the tip's diameter.
    public var spacing: Float
    /// 0: pressure leaves the size .. 1: the size follows it from nothing.
    public var sizePressure: Float
    /// The tip's opacity limit, applied per dab or per stroke, 0...1.
    public var opacity: Float
    public var opacityPressure: Float
    /// How far the tip turns with the stroke's heading, -1...1.
    public var rotation: Float
    /// The tip's own turn, radians.
    public var angle: Float
    /// The tip turns with the Pencil's lean (instead of the stroke).
    public var azimuth: Bool
    /// Each dab turned at random, up to this share of a half turn.
    public var scatter: Float
    /// Across-stroke jitter in radii (diameters in legacy recorded strokes).
    public var jitter: Float
    public var shapeInvert: Bool
    /// The tip squashed across: 1 as drawn ... 0.05.
    public var roundness: Float
    public var grainDepth: Float
    /// Reference pixels per grain image pixel (Texturized; see grainTile).
    public var grainScale: Float
    /// Moving: reference pixels across the whole grain image, however many
    /// pixels it has. 0: its size goes by grainScale.
    public var grainTile: Float
    /// Moving: 0 the grain keeps its size ... 1 it grows with the tip
    /// (grainTile is its size at a tip `grainFollowSize` across).
    public var grainFollow: Float
    /// 0: the grain lies on the paper ... 1: it is dragged with the tip.
    public var grainMovement: Float
    public var grainInvert: Bool
    /// The file held the shape image (otherwise it names one of
    /// Procreate's own, and the tip is drawn round).
    public var hasShape: Bool
    /// The file held the grain image (otherwise a stand-in grain).
    public var hasGrain: Bool
    /// The round tip's edge, 0 soft ... 1 hard (no shape image).
    public var hardness: Float
    /// How the grain goes into the shape: Procreate's blend mode, by the
    /// brush file's numbers (carnet::tipBlendChannel).
    public var grainBlend: Float
    /// The grain's contrast and brightness, before it is blended.
    public var grainContrast: Float
    public var grainBrightness: Float
    /// Each dab's share of the way to full, and how far pressure sets it.
    public var flow: Float
    public var flowPressure: Float
    /// A glaze: a dab raises the stroke to its own level and no further.
    public var maxTransfer: Bool
    /// A dab's share goes by what the stroke has yet to cover.
    public var modulated: Bool
    /// The stroke's middle held back from its edges, 0...1.
    public var wetEdges: Float
    /// Light pressure lets only the shape's and grain's light through.
    public var bleedPressure: Float
    /// Each dab's opacity lowered at random, up to this share.
    public var opacityJitter: Float
    /// The stroke solid where it shows more than this, and nothing
    /// elsewhere; nil: no threshold.
    public var alphaThreshold: Float?
    /// Each dab made smaller at random, up to this share.
    public var sizeJitter: Float
    /// Above 0 fast strokes lay fainter dabs, below 0 slow ones do
    /// (Speed > Opacity).
    public var speedOpacity: Float = 0
    /// Going slowly adds to the pressure (tipOpacity in CarnetCore.h), so a
    /// tip at rest would show at nearly full strength at the lightest touch.
    var strongerSlow: Bool { maxTransfer && !modulated && opacityPressure >= 0 && speedOpacity > 0 }
    /// nil on legacy recorded strokes, which used a single stamp and
    /// linear pressure on every channel.
    var dynamics: TipDynamics?
    private static let halfDiagonal: Float = 0.70715  // unit square, rounded up

    /// Extra reach in diameters for undo snapshots and repeated tiles.
    /// Only Normal can paint outside the primary footprint. A secondary
    /// stamp between path samples may be half a spacing from either one.
    var jitterReach: Float {
        let own = dynamics.map { 0.5 * (jitter + $0.longitudinal) } ?? jitter
        guard dualMode == 1, let sub = second else { return own }
        let extra = (Self.halfDiagonal + sub.jitterReach) * sub.sizeScale + spacing * (1 + (dynamics?.speedSpacing ?? 0)) * 0.5 - Self.halfDiagonal
        return max(own, extra)
    }
    /// The tip's size to the tool's: 1, but for a dual brush's second
    /// brush, which has a size slider of its own (secondScale).
    public var sizeScale: Float = 1
    /// A dual brush: 0 for one brush; else how its second is combined with
    /// the first, Procreate's blend mode by the file's number, plus 1.
    public var dualMode: Float = 0
    /// A dual brush's second brush (held in an array: a struct cannot hold
    /// itself).
    private var seconds: [BrushTip] = []
    public var second: BrushTip? {
        get { seconds.first }
        set { seconds = newValue.map { [$0] } ?? [] }
    }
    /// The grain lies still on the paper and goes into the whole stroke
    /// (Texturized); otherwise into each dab (Moving).
    public var texturized: Bool { grainTile <= 0 }

    public init(id: String, name: String, spacing: Float = 0.1, sizePressure: Float = 0, opacity: Float = 1,
                opacityPressure: Float = 0, rotation: Float = 0, angle: Float = 0, azimuth: Bool = false,
                scatter: Float = 0, jitter: Float = 0, shapeInvert: Bool = false, roundness: Float = 1,
                grainDepth: Float = 0, grainScale: Float = 0.5, grainMovement: Float = 0, grainInvert: Bool = false,
                hasShape: Bool = false, hasGrain: Bool = false, hardness: Float = 0.8,
                grainTile: Float = 0, grainFollow: Float = 0, grainBlend: Float = 1, grainContrast: Float = 0,
                grainBrightness: Float = 0, flow: Float = 1, flowPressure: Float = 0, maxTransfer: Bool = false,
                modulated: Bool = false, wetEdges: Float = 0, bleedPressure: Float = 0, opacityJitter: Float = 0,
                alphaThreshold: Float? = nil, sizeJitter: Float = 0) {
        self.id = id
        self.name = name
        self.sizeJitter = sizeJitter
        self.spacing = spacing
        self.sizePressure = sizePressure
        self.opacity = opacity
        self.opacityPressure = opacityPressure
        self.rotation = rotation
        self.angle = angle
        self.azimuth = azimuth
        self.scatter = scatter
        self.jitter = jitter
        self.shapeInvert = shapeInvert
        self.roundness = roundness
        self.grainDepth = grainDepth
        self.grainScale = grainScale
        self.grainMovement = grainMovement
        self.grainInvert = grainInvert
        self.hasShape = hasShape
        self.hasGrain = hasGrain
        self.hardness = hardness
        self.grainTile = grainTile
        self.grainFollow = grainFollow
        self.grainBlend = grainBlend
        self.grainContrast = grainContrast
        self.grainBrightness = grainBrightness
        self.flow = flow
        self.flowPressure = flowPressure
        self.maxTransfer = maxTransfer
        self.modulated = modulated
        self.wetEdges = wetEdges
        self.bleedPressure = bleedPressure
        self.opacityJitter = opacityJitter
        self.alphaThreshold = alphaThreshold
        clamp()
    }

    /// A Procreate brush's settings (`settings`, as its Brush.archive
    /// holds them). `hasShape` and `hasGrain`: those images are at hand,
    /// from the file or from Procreate's library.
    public init(id: String, settings: [String: BrushSetting], hasShape: Bool, hasGrain: Bool) {
        func num(_ key: String, _ fallback: Double) -> Float { Float(settings[key]?.number ?? fallback) }
        func flag(_ key: String) -> Bool { (settings[key]?.number ?? 0) != 0 }
        var name = "Brush"
        if case .text(let n)? = settings["name"], !n.trimmingCharacters(in: .whitespaces).isEmpty { name = n }
        // Embedded source images can be stored sideways. Apply their
        // orientation separately from the user's angle and Follow Stroke.
        // Store the combined angle so replay needs no new file field.
        // The azimuth frame measures the turn in the opposite direction.
        // Asymmetric nibs make this visible on the two sides of a stroke.
        let quarter: Float = flag("shapeAzimuth") ? .pi / 2 : -.pi / 2
        let sourceTurn: Float
        switch num("shapeOrientation", 1) {
        case 2: sourceTurn = .pi
        case 3: sourceTurn = -quarter
        case 4: sourceTurn = quarter
        default: sourceTurn = 0
        }
        let plot = max(num("plotSpacing", 0.01), 0)
        let opacity = num("maxOpacity", 1)
        // A brush that has no grain, or a blank one, has nothing to show a
        // stand-in for.
        let depth = hasGrain || Self.named("bundledGrainPath", in: settings) != nil ? num("grainDepth", 0) : 0
        let still = flag("textureApplication")
        let scale = max(num("textureScale", 1), 0)
        let root2 = Float(2).squareRoot()
        self.init(id: id, name: name,
                  spacing: powf(plot, 2.0 / 3.0),
                  sizePressure: num("dynamicsPressureSize", 0),
                  opacity: opacity,
                  opacityPressure: num("dynamicsPressureOpacity", 0),
                  rotation: num("shapeRotation", 0),
                  angle: num("shapeAngle", 0) + sourceTurn,
                  azimuth: flag("shapeAzimuth"),
                  scatter: num("shapeScatter", 0),
                  jitter: num("plotJitter", 0),
                  shapeInvert: flag("shapeInverted"),
                  roundness: num("shapeRoundness", 1),
                  grainDepth: depth,
                  grainScale: scale / root2,
                  grainMovement: still ? 0 : num("textureMovement", 0),
                  grainInvert: flag("textureInverted"),
                  hasShape: hasShape, hasGrain: hasGrain,
                  grainTile: still ? 0 : max(256 * root2 * scale, 1),
                  grainFollow: still ? 0 : 1 - num("textureZoom", 1),
                  grainBlend: Float(settings["grainBlendModeExtended"]?.number ?? settings["grainBlendMode"]?.number ?? 1),
                  grainContrast: num("textureContrast", 0),
                  grainBrightness: num("textureBrightness", 0),
                  flow: num("dynamicsGlazedFlow", 1),
                  flowPressure: num("dynamicsPressureOpacityTransfer", 0),
                  maxTransfer: flag("renderingMaxTransfer"),
                  modulated: flag("renderingModulatedTransfer"),
                  wetEdges: num("wetEdgesAmount", 0),
                  bleedPressure: num("dynamicsPressureBleed", 0),
                  opacityJitter: num("dynamicsJitterOpacity", 0),
                  alphaThreshold: flag("alphaThreshold") ? num("alphaThresholdAmount", 0) : nil,
                  sizeJitter: num("dynamicsJitterSize", 0))
        dynamics = TipDynamics(settings)
        speedOpacity = num("dynamicsSpeedOpacity", 0)
        clamp()
        // Closely overlapping full-bleed tips that follow the stroke
        // turn the faint tails of each spot solid at firm pressure. Fit
        // the fixed-width part to the Engraver previews. It reaches 60%
        // bleed at ordinary Pencil pressure (0.24 force maps to 0.45).
        // The pressure-sized part retains its linear response.
        if hasShape, !azimuth, rotation == 1, plot == 0, bleedPressure == 1,
           sizePressure < 1, dynamics?.bleed.isIdentity == true {
            let fixed = 0.6 * (1 - sizePressure)
            dynamics?.bleed = TipCurve(points: [.zero, SIMD2(0.45, fixed + 0.45 * sizePressure),
                                               SIMD2(1, fixed + sizePressure)])
        }
    }

    /// The tip's dual brush made of it and `second` (its second brush, the
    /// file's Sub01), combined by the mode the first's `settings` name.
    public mutating func pair(with second: BrushTip, settings: [String: BrushSetting]) {
        var s = second
        s.id = id + Self.secondSuffix
        s.name = name
        s.second = nil
        s.dualMode = 0
        let mode = settings["dualBlendModeExtended"]?.number ?? settings["dualBlendMode"]?.number ?? 0
        dualMode = Float(min(max(mode.isFinite ? mode.rounded() : 0, 0), 62)) + 1
        // Normal adds both tips' pigment to the same stroke. Apply its
        // dilution to both. Other combine modes use the second as a mask.
        if dualMode == 1, let first = dynamics, first.wetMix > 0 {
            s.dynamics?.wetMix = first.wetMix
            s.dynamics?.wetPressure = first.wetPressure
        }
        self.second = s
    }

    /// A second brush's id: its first's and this (its images are kept by
    /// the first's, ImportedBrushes.images).
    public static let secondSuffix = "#2"

    /// A second brush's size to its first's at Size `slider`: each has its
    /// own smallest and largest (`first`, `second`: their settings).
    public static func secondScale(slider: Float, first: [String: BrushSetting],
                                   second: [String: BrushSetting]) -> Float {
        diameter(slider: slider, settings: second) / diameter(slider: slider, settings: first)
    }

    /// The image of Procreate's own that a brush names under `key`
    /// (bundledShapePath, bundledGrainPath), or nil. A blank grain is none.
    public static func named(_ key: String, in settings: [String: BrushSetting]) -> String? {
        guard case .text(let path)? = settings[key], !path.isEmpty else { return nil }
        if key == "bundledGrainPath", path.hasSuffix("Brush-Preset-Blank.png") { return nil }
        return path
    }

    // MARK: - Procreate's sliders

    /// Reference pixels across at a Size of 1 (Procreate's sizes run from
    /// minSize to maxSize on that scale).
    public static let sizeBase: Float = 530
    /// The widest tip drawn, reference pixels.
    public static let largestDiameter: Float = 1600

    /// Where a brush's Size and Opacity sliders start: as last left in
    /// Procreate (an opacity of none, which would draw nothing, is full).
    public static func startingSliders(_ settings: [String: BrushSetting]) -> (size: Float, opacity: Float) {
        let size = Float(settings["paintSize"]?.number ?? 0.3)
        let opacity = Float(settings["paintOpacity"]?.number ?? 1)
        return (min(max(size.isFinite ? size : 0.3, 0.01), 1), opacity > 0.005 && opacity.isFinite ? min(opacity, 1) : 1)
    }

    /// The tip's width (reference pixels) at Size `slider` (0...1): from
    /// the brush's minSize to its maxSize, as Procreate's slider runs.
    public static func diameter(slider: Float, settings: [String: BrushSetting]) -> Float {
        let lo = max(Float(settings["minSize"]?.number ?? 0), 0)
        let hi = max(Float(settings["maxSize"]?.number ?? 1), lo)
        let s = min(max(slider.isFinite ? slider : 0.3, 0.01), 1)
        return min(max(sizeBase * (lo + (hi - lo) * s), 1), largestDiameter)
    }

    /// The tool's load (the share of `opacity`, maxOpacity, it draws at) at
    /// Opacity `slider` (0...1): from minOpacity to maxOpacity.
    public static func opacityLoad(slider: Float, settings: [String: BrushSetting]) -> Float {
        let hi = min(max(Float(settings["maxOpacity"]?.number ?? 1), 0), 1)
        let lo = min(max(Float(settings["minOpacity"]?.number ?? 0), 0), hi)
        let s = min(max(slider.isFinite ? slider : 1, 0), 1)
        return hi > 0 ? (lo + (hi - lo) * s) / hi : 0
    }

    /// The tip's width (reference pixels) that a grain set to follow it is
    /// at its own size for.
    public static let grainFollowSize: Float = 264

    /// Reference pixels per pixel of a grain image `width` pixels across,
    /// for a tip of `radius` reference pixels.
    public func grainPixel(radius: Float, width: Int) -> Float {
        guard grainTile > 0 else { return grainScale }
        let grown = powf(max(radius * 2, 1) / Self.grainFollowSize, grainFollow)
        return grainTile * grown / Float(max(width, 1))
    }

    private mutating func clamp() {
        func c(_ v: Float, _ lo: Float, _ hi: Float) -> Float { v.isFinite ? min(max(v, lo), hi) : lo }
        spacing = c(spacing, 0.003, 2)
        sizePressure = c(sizePressure, 0, 1)
        opacity = c(opacity, 0, 1)
        opacityPressure = c(opacityPressure, -1, 1)
        rotation = c(rotation, -1, 1)
        angle = angle.isFinite ? angle : 0
        scatter = c(scatter, 0, 1)
        jitter = c(jitter, 0, 4)
        roundness = c(roundness, 0.05, 1)
        grainDepth = c(grainDepth, 0, 1)
        grainScale = c(grainScale, 0.01, 20)
        grainMovement = c(grainMovement, 0, 1)
        hardness = c(hardness, 0, 1)
        grainTile = c(grainTile, 0, 20000)
        grainFollow = c(grainFollow, 0, 1)
        grainBlend = c(grainBlend.rounded(), 0, 63)
        grainContrast = c(grainContrast, -1, 4)
        grainBrightness = c(grainBrightness, -1, 1)
        flow = c(flow, 0, 1)
        flowPressure = c(flowPressure, 0, 1)
        wetEdges = c(wetEdges, 0, 1)
        bleedPressure = c(bleedPressure, 0, 1)
        opacityJitter = c(opacityJitter, 0, 1)
        alphaThreshold = alphaThreshold.map { c($0, 0, 1) }
        sizeJitter = c(sizeJitter, 0, 1)
        speedOpacity = c(speedOpacity, -1, 1)
    }

    /// Conservative reach (canvas px) of a dab round its centre: the tip's
    /// square turned any way, strewn across the stroke.
    public static func reach(radius: Float, jitter: Float) -> Float {
        max(radius, 0.5) * 2 * (halfDiagonal + max(jitter, 0)) + 2
    }

    // MARK: - Saved (ImportedBrushes, StrokeDocument)

    private enum CodingKeys: String, CodingKey { case id, name, numbers }

    /// As `numbers`, so a brush saved by an earlier version, which held
    /// fewer, still reads (the library reads its settings afresh anyway).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        let numbers = try c.decodeIfPresent([Float].self, forKey: .numbers) ?? []
        self.init(id: id, name: name, numbers: numbers)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(numbers, forKey: .numbers)
    }

    // MARK: - In stroke files (StrokeDocument)

    /// The fixed prefix ends with the length of the secondary tip's block.
    /// Its numbers follow, then this tip's optional dynamics.
    var numbers: [Float] {
        let more = second?.numbers ?? []
        return [spacing, sizePressure, opacity, opacityPressure, rotation, angle, azimuth ? 1 : 0, scatter, jitter,
                shapeInvert ? 1 : 0, roundness, grainDepth, grainScale, grainMovement, grainInvert ? 1 : 0,
                hasShape ? 1 : 0, hasGrain ? 1 : 0, hardness, grainTile, grainFollow,
                grainBlend, grainContrast, grainBrightness, flow, flowPressure, maxTransfer ? 1 : 0,
                modulated ? 1 : 0, wetEdges, bleedPressure, opacityJitter, alphaThreshold ?? -1,
                sizeJitter, sizeScale, dualMode, speedOpacity, Float(more.count)] + more + (dynamics?.numbers ?? [])
    }

    /// From `numbers`; a file from a later version may hold more, which
    /// are passed over, or fewer, which keep their defaults.
    init(id: String, name: String, numbers v: [Float]) {
        func at(_ i: Int, _ fallback: Float) -> Float { i < v.count ? v[i] : fallback }
        self.init(id: id, name: name, spacing: at(0, 0.1), sizePressure: at(1, 0), opacity: at(2, 1),
                  opacityPressure: at(3, 0), rotation: at(4, 0), angle: at(5, 0), azimuth: at(6, 0) != 0,
                  scatter: at(7, 0), jitter: at(8, 0), shapeInvert: at(9, 0) != 0, roundness: at(10, 1),
                  grainDepth: at(11, 0), grainScale: at(12, 0.5), grainMovement: at(13, 0),
                  grainInvert: at(14, 0) != 0, hasShape: at(15, 0) != 0, hasGrain: at(16, 0) != 0,
                  hardness: at(17, 0.8), grainTile: at(18, 0), grainFollow: at(19, 0),
                  grainBlend: at(20, 1), grainContrast: at(21, 0), grainBrightness: at(22, 0), flow: at(23, 1),
                  flowPressure: at(24, 0), maxTransfer: at(25, 0) != 0, modulated: at(26, 0) != 0,
                  wetEdges: at(27, 0), bleedPressure: at(28, 0), opacityJitter: at(29, 0),
                  alphaThreshold: at(30, -1) < 0 ? nil : at(30, -1), sizeJitter: at(31, 0))
        sizeScale = at(32, 1).isFinite ? min(max(at(32, 1), 0.01), 100) : 1
        speedOpacity = at(34, 0).isFinite ? min(max(at(34, 0), -1), 1) : 0
        let count = Int(min(max(at(35, 0).isFinite ? at(35, 0) : 0, 0), Float(max(v.count - 36, 0))))
        dynamics = TipDynamics(v.dropFirst(36 + count))
        if at(33, 0) >= 1, count > 0 {
            var s = BrushTip(id: id + Self.secondSuffix, name: name, numbers: Array(v[36..<(36 + count)]))
            s.second = nil
            s.dualMode = 0
            second = s
            dualMode = min(at(33, 0).rounded(), 63)
        }
    }
}

/// One of an imported brush's images as the engine samples it: one byte a
/// pixel, how much paint passes (the image's own grey, white the paint;
/// BrushTip's shapeInvert and grainInvert say when it is the other way).
public struct TipImage {
    public var width: Int
    public var height: Int
    public var pixels: [UInt8]
    /// How wide the image was before it was made smaller to be kept in
    /// memory: a Texturized grain's size goes by its own pixels.
    public var sourceWidth: Int

    public init(width: Int, height: Int, pixels: [UInt8], sourceWidth: Int? = nil) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.sourceWidth = sourceWidth ?? width
    }
}

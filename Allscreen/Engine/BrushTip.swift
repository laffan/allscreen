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
//   plotSpacing      Spacing, stored squared (a brush at 5% stores 0.0025),
//                    as other readers of the format take it
//   shapeRotation    Rotation, -1 (against the stroke) .. 1 (Follow Stroke)
//   shapeAngle       the shape's own turn, radians
//   shapeAzimuth     Azimuth: the shape follows the Pencil's lean instead
//   shapeScatter     Scatter: each dab turned at random
//   shapeRoundness   Roundness: the shape squashed across
//   shapeInverted    the shape image's dark is the paint (white otherwise)
//   plotJitter       Jitter: dabs strewn across the stroke
//   paintOpacity     Opacity, between minOpacity and maxOpacity
//   dynamicsPressureSize, dynamicsPressureOpacity
//                    how far pressure sets size and opacity
//   grainDepth       Depth: how strongly the grain shows
//   textureApplication  1 Texturized: the grain lies still on the paper;
//                    0 Moving: textureMovement says how it goes
//   textureMovement  Movement, for a Moving grain: 1 (Rolling) it still
//                    lies on the paper, 0 it is dragged along with the tip
//   textureScale     Scale. Texturized, a grain pixel is textureScale /
//                    sqrt 2 reference pixels; Moving, the whole image is
//                    256 sqrt 2 textureScale across, whatever its pixels
//   textureZoom      Zoom, for a Moving grain: 1 Cropped, the size above;
//                    0 Follow Size, that much at a tip 264 px across and
//                    in proportion to the tip
//   textureInverted  the grain image's dark lets the paint through
//   grainBlendMode   only 7, Subtract, is told from Multiply: it takes the
//                    grain away, so its light is what holds paint back
// The grain's sizes were measured, not read anywhere: each brush's own
// preview (QuickLook/Thumbnail.png, 264 ppi) matched against its grain
// image at every size (docs/imported-brushes.md has the numbers). In both
// images white is the paint; shapeInverted and textureInverted turn that.
// The brush's size and its size range (paintSize, minSize, maxSize) are
// not used: the tip comes in the app's six sizes, as every tool does.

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

public struct BrushTip: Codable, Equatable {
    /// The brush in the app's library (ImportedBrushes: its folder).
    public var id: String
    public var name: String
    /// Dab spacing, a share of the tip's diameter.
    public var spacing: Float
    /// 0: pressure leaves the size .. 1: the size follows it from nothing.
    public var sizePressure: Float
    /// The stroke's most opacity, 0...1.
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
    /// Dabs strewn across the stroke, a share of the tip's diameter.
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

    public init(id: String, name: String, spacing: Float = 0.1, sizePressure: Float = 0, opacity: Float = 1,
                opacityPressure: Float = 0, rotation: Float = 0, angle: Float = 0, azimuth: Bool = false,
                scatter: Float = 0, jitter: Float = 0, shapeInvert: Bool = false, roundness: Float = 1,
                grainDepth: Float = 0, grainScale: Float = 0.5, grainMovement: Float = 0, grainInvert: Bool = false,
                hasShape: Bool = false, hasGrain: Bool = false, hardness: Float = 0.8,
                grainTile: Float = 0, grainFollow: Float = 0) {
        self.id = id
        self.name = name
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
        let plot = max(num("plotSpacing", 0.01), 0)
        let minO = num("minOpacity", 0), maxO = num("maxOpacity", 1)
        let opacity = minO + (maxO - minO) * min(max(num("paintOpacity", 1), 0), 1)
        // A brush that has no grain, or a blank one, has nothing to show a
        // stand-in for.
        let depth = hasGrain || Self.named("bundledGrainPath", in: settings) != nil ? num("grainDepth", 0) : 0
        let still = flag("textureApplication")
        let scale = max(num("textureScale", 1), 0)
        let root2 = Float(2).squareRoot()
        self.init(id: id, name: name,
                  spacing: plot.squareRoot(),
                  sizePressure: num("dynamicsPressureSize", 0),
                  opacity: opacity,
                  opacityPressure: num("dynamicsPressureOpacity", 0),
                  rotation: num("shapeRotation", 0),
                  angle: num("shapeAngle", 0),
                  azimuth: flag("shapeAzimuth"),
                  scatter: num("shapeScatter", 0),
                  jitter: num("plotJitter", 0),
                  shapeInvert: flag("shapeInverted"),
                  roundness: num("shapeRoundness", 1),
                  grainDepth: depth,
                  grainScale: scale / root2,
                  grainMovement: still ? 0 : 1 - num("textureMovement", 1),
                  grainInvert: flag("textureInverted") != (settings["grainBlendMode"]?.number == 7),
                  hasShape: hasShape, hasGrain: hasGrain,
                  grainTile: still ? 0 : max(256 * root2 * scale, 1),
                  grainFollow: still ? 0 : 1 - num("textureZoom", 1))
    }

    /// The image of Procreate's own that a brush names under `key`
    /// (bundledShapePath, bundledGrainPath), or nil. A blank grain is none.
    public static func named(_ key: String, in settings: [String: BrushSetting]) -> String? {
        guard case .text(let path)? = settings[key], !path.isEmpty else { return nil }
        if key == "bundledGrainPath", path.hasSuffix("Brush-Preset-Blank.png") { return nil }
        return path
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
        spacing = c(spacing, 0.01, 2)
        sizePressure = c(sizePressure, 0, 1)
        opacity = c(opacity, 0, 1)
        opacityPressure = c(opacityPressure, 0, 1)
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
    }

    /// Conservative reach (canvas px) of a dab round its centre: the tip's
    /// square turned any way, strewn across the stroke.
    public static func reach(radius: Float, jitter: Float) -> Float {
        max(radius, 0.5) * (1.4143 + 2 * max(jitter, 0)) + 2
    }

    // MARK: - In stroke files (StrokeDocument)

    /// The numbers, in a fixed order; flags as 0 or 1.
    var numbers: [Float] {
        [spacing, sizePressure, opacity, opacityPressure, rotation, angle, azimuth ? 1 : 0, scatter, jitter,
         shapeInvert ? 1 : 0, roundness, grainDepth, grainScale, grainMovement, grainInvert ? 1 : 0,
         hasShape ? 1 : 0, hasGrain ? 1 : 0, hardness, grainTile, grainFollow]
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
                  hardness: at(17, 0.8), grainTile: at(18, 0), grainFollow: at(19, 0))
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

// Renderer.swift
//
// Owns the canvas textures and schedules the Metal kernels in Kernels.metal.
//
// Dabs can be presented on every display refresh. Ink runs on two grids
// (see CarnetCore.h): fine pixels for water and pigment, a 4x coarser grid
// for flow and fibre moisture. InkScheduler (CanvasTiles.swift) steps fresh
// or flowing tiles every refresh and merely drying tiles ten times a
// second. The GPU reports per-tile state when a frame slot is reused.

import Metal
import MetalKit
import QuartzCore
import os
import ImageIO
#if canImport(UIKit)
import UIKit
#endif
import simd

/// Tool parameters; frozen for each stroke. Sizes are in reference pixels
/// (264 ppi) of the document; `resScale` converts them to canvas pixels and
/// `density` is the canvas's pixels per reference pixel of paper.
struct ToolState {
    var kind: ToolKind
    var radius: Float
    var load: Float
    /// Ink dilution, 0 = straight ink .. 1 = very dilute wash.
    var water: Float = 0
    /// Ink: how strongly the hairs mark the stroke, 0 = smooth film.
    var presence: Float = 0.5
    /// Oil: 0 = soft paint that levels smooth .. 1 = stiff impasto.
    var paintDensity: Float = 0.5
    /// Sponge outline: 0 = roughly round, 1 = roughly square, 2 = torn.
    var shape: Float = 0
    /// Pencil: a water-soluble lead, whose marks water dissolves.
    var soluble = false
    /// Marker: a chisel nib, following the Pencil's lean; otherwise the
    /// nib sits square across the stroke.
    var chisel = false
    /// Pencil: its grade (0 = 8B ... 1 = 6H); nil draws as the pencil did
    /// before grades (strokes older versions recorded).
    var hardness: Float? = PencilGrade.defaultHardness
    /// The other end of the tool (a double tap on the Pencil's barrel). With
    /// `invert` (every stroke made now), the tool as it is set takes away
    /// every kind of mark (k_invert); without (strokes older versions
    /// recorded), the pencil and ink brush erase their own marks and the
    /// oil brush carries solvent.
    var erase = false
    var invert = false
    /// Sponge: a pattern to keep (the seed of the stroke it came from);
    /// nil gives every press a new one.
    var keptSeed: Float?
    /// An imported brush's tip (kind .imported).
    var tip: BrushTip?
    /// Linear-light RGB.
    var color: SIMD3<Float>
    /// Canvas pixels per reference pixel, set when a stroke begins.
    var resScale: Float = 1
    /// Canvas pixels per reference pixel of paper (see StrokeDocument).
    var density: Float = 1
    /// Brush form of this stroke (bristles, hairs, nib); new for each stroke.
    var seed: Float = 0.5
    /// A redraw continuing part of a stroke (travel in canvas pixels).
    var resume: StrokeResume?

    var canvasRadius: Float { radius * resScale }

    var params: CarnetToolParams {
        var p = CarnetToolParams()
        p.color = SIMD4<Float>(color, 1)
        p.radius = canvasRadius
        p.load = load
        p.kind = Int32(kind.rawValue)
        // Bristle count follows the brush's size on the paper.
        p.bristles = max(16, min(canvasRadius / max(density, 0.05) * 0.5, 80))
        p.water = kind == .ink ? water : (kind == .pencil && soluble ? 1 : 0)
        p.presence = kind == .ink ? presence : 0
        p.paintDensity = paintDensity
        p.shape = kind == .sponge ? shape : 0
        p.erase = erases ? 1 : 0
        p.hardness = kind == .pencil ? (hardness ?? -1) : 0
        p.chisel = kind == .marker && chisel ? 1 : 0
        return p
    }

    /// Liquid the brush holds (ink: stock ink or clear water), which sets
    /// how fast a stroke runs dry.
    var strokeLoad: Float {
        // (Inverted, the tool runs down as it does drawing.)
        if erases && !invert { return 1 }
        return kind == .ink ? max(load, water) : load
    }

    /// Erasing (pencil, ink) or lifting with solvent (oil); or, inverted,
    /// any tool taking away.
    var erases: Bool { erase && (invert || kind != .sponge) }

    /// The inverted tool: its own footprint takes every kind of mark.
    var inverts: Bool { erase && invert }

    /// A graded pencil's hardness for its dabs' reach (CanvasTiles.contact);
    /// nil for the pencil before grades and the eraser end.
    var pencilReach: Float? { kind == .pencil && !erases ? hardness : nil }

    var brushConfig: BrushConfig {
        var c = BrushConfig(kind: kind, radius: canvasRadius, load: strokeLoad, seed: seed, resume: resume,
                            neverDry: kind == .ink && (erases || StrokeEngine.inkNeverDries(load: load)))
        if kind == .imported, let tip {
            c.tipSpacing = tip.spacing
            c.tipSizePressure = tip.sizePressure
            c.tipJitter = tip.jitterReach
            c.tipDynamics = tip.dynamics
            c.tipResolution = resScale
            c.tipStrongerSlow = tip.strongerSlow
        }
        return c
    }

    /// How far an imported brush's dabs stray across the stroke (its
    /// tiles' reach, CanvasTiles.contact).
    var tipJitter: Float { kind == .imported ? tip?.jitterReach ?? 0 : 0 }

    var recorded: RecordedTool {
        RecordedTool(kind: kind, radius: radius, load: load, water: water, presence: presence,
                     paintDensity: paintDensity, color: color, seed: seed, shape: shape,
                     soluble: kind == .pencil && soluble, erase: erases,
                     hardness: kind == .pencil ? hardness : nil, chisel: kind == .marker && chisel, invert: inverts,
                     tip: kind == .imported ? tip : nil)
    }

    init(kind: ToolKind, radius: Float, load: Float, water: Float = 0, presence: Float = 0.5,
         paintDensity: Float = 0.5, color: SIMD3<Float>, resScale: Float = 1, density: Float = 1,
         seed: Float = 0.5, shape: Float = 0, soluble: Bool = false, erase: Bool = false,
         hardness: Float? = PencilGrade.defaultHardness, chisel: Bool = false, invert: Bool = false) {
        self.kind = kind
        self.radius = radius
        self.load = load
        self.water = water
        self.presence = presence
        self.paintDensity = paintDensity
        self.color = color
        self.resScale = resScale
        self.density = density
        self.seed = seed
        self.shape = shape
        self.soluble = soluble
        self.erase = erase
        self.invert = invert
        self.hardness = hardness
        self.chisel = chisel
    }

    init(_ r: RecordedTool, for doc: StrokeDocument) {
        self.init(kind: r.kind, radius: r.radius, load: r.load, water: r.water, presence: r.presence,
                  paintDensity: r.paintDensity, color: r.color, resScale: doc.scale, density: doc.density, seed: r.seed,
                  shape: r.shape, soluble: r.soluble, erase: r.erase, hardness: r.hardness, chisel: r.chisel,
                  invert: r.invert)
        // An imported brush redraws with the tip it was drawn with.
        tip = r.kind == .imported ? r.tip : nil
    }
}

/// A project's background pattern (Background Pattern, in the top bar): a
/// grid, dots or isometric rules, to draw by, over the layers or on the
/// canvas color under them. Shown only on screen, never in an export or a
/// thumbnail. Carnet's paper patterns, at its sizes.
struct BackgroundPattern: Equatable, Codable {
    /// A SurfaceKind.Pattern, by its number.
    var kind = SurfaceKind.Pattern.none.rawValue
    /// As SurfaceKind's: 0.5x * 2^(step / 10), 10 its usual size.
    var spacing = SurfaceKind.usualSpacing
    /// Percent.
    var opacity = 100
    /// Over everything on the canvas; false: under every layer.
    var overlay = true

    var pattern: SurfaceKind.Pattern {
        get { SurfaceKind.Pattern(rawValue: kind) ?? .none }
        set { kind = newValue.rawValue }
    }

    /// How many times the pattern's usual size.
    var spacingScale: Float { 0.5 * pow(2, Float(spacing) / 10) }

    /// CarnetUniforms.background, on a canvas `longest` pixels long at
    /// `pixelsPerMM`. A rule is as wide as Carnet's (0.17 mm), or on a
    /// large sheet as wide as it takes to show with the whole sheet on
    /// the screen, a couple of thousand pixels of it.
    func uniform(pixelsPerMM mm: Float, longest: Int) -> SIMD4<Float> {
        guard pattern != .none, mm > 0 else { return .zero }
        // A quarter inch between a grid's rules, 5 mm for the others.
        let pitch = (pattern == .grid ? 6.35 : 5) * mm * spacingScale
        let halfWidth = max(0.085 * mm, Float(longest) / 3000)
        return SIMD4<Float>(Float(kind), pitch, halfWidth, Float(min(max(opacity, 0), 100)) / 100)
    }
}

extension BackgroundPattern {
    /// (A project saved before `overlay` was there has none: its pattern
    /// is an overlay, as a new one is.)
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        kind = try c.decodeIfPresent(Int.self, forKey: .kind) ?? kind
        spacing = try c.decodeIfPresent(Int.self, forKey: .spacing) ?? spacing
        opacity = try c.decodeIfPresent(Int.self, forKey: .opacity) ?? opacity
        overlay = try c.decodeIfPresent(Bool.self, forKey: .overlay) ?? overlay
    }
}

/// The paper: one of four textures (CARNET_SURFACE_FLAT ... DOT) in light
/// or dark stock, or one set in the canvas settings (`custom`): a texture
/// from smooth bristol to cold-press watercolor (`grain`), a printed
/// pattern at a spacing, and a tint. Stored in documents as one Int32:
/// `texture | CARNET_SURFACE_DARK_BIT` when dark, the settings' fields
/// packed above CARNET_SURFACE_CUSTOM_BIT (see CarnetTypes.h).
struct SurfaceKind: Equatable, Codable, CustomStringConvertible {
    enum Texture: Int, CaseIterable {
        case flat = 0
        case graph = 1
        case watercolor = 2
        case dot = 3
    }
    enum Pattern: Int, CaseIterable {
        case none = 0
        case grid = 1
        case dot = 2
        case lines = 3
        case isometric = 4
    }
    var texture: Texture
    var dark: Bool
    /// Set in the canvas settings: the fields below say what it is, and
    /// `texture` is the nearest of the four (the dry time goes by it).
    var custom = false
    /// Smooth (0) .. cold press (127).
    var grain = 0
    var pattern: Pattern = .none
    /// 0.5x * 2^(step / 10): 10 is the pattern's usual size.
    var spacing = SurfaceKind.usualSpacing
    /// 0..<64 round the color wheel.
    var hue = 0
    /// 0 (untinted) .. 15.
    var tint = 0
    /// How strongly the pattern is printed, in percent (100: as it always
    /// was). Kept above the 32 bits the documents and the shaders read as
    /// the kind: as how much fainter, so 0 means as printed.
    var patternOpacity = 100

    static let usualSpacing = 10
    static let maxGrain = 127
    static let maxSpacing = 30
    static let hues = 64
    static let maxTint = 15

    init(_ texture: Texture, dark: Bool = false) {
        self.texture = texture
        self.dark = dark
    }

    /// A paper from the canvas settings.
    init(grain: Int, pattern: Pattern, spacing: Int, hue: Int, tint: Int, dark: Bool, patternOpacity: Int = 100) {
        self.grain = min(max(grain, 0), Self.maxGrain)
        self.texture = self.grain >= 64 ? .watercolor : .flat
        self.dark = dark
        self.custom = true
        self.pattern = pattern
        self.spacing = min(max(spacing, 0), 31)
        self.hue = ((hue % Self.hues) + Self.hues) % Self.hues
        self.tint = min(max(tint, 0), Self.maxTint)
        self.patternOpacity = min(max(patternOpacity, 0), 100)
    }

    init?(rawValue: Int) {
        // 4 was a "dark" texture (flat stock) before light/dark applied to all.
        if rawValue == 4 { self.init(.flat, dark: true); return }
        let dark = rawValue & Int(CARNET_SURFACE_DARK_BIT) != 0
        if rawValue & Int(CARNET_SURFACE_CUSTOM_BIT) != 0 {
            self.init(grain: (rawValue >> 6) & 127, pattern: Pattern(rawValue: (rawValue >> 13) & 7) ?? .none,
                      spacing: (rawValue >> 16) & 31, hue: (rawValue >> 21) & 63, tint: (rawValue >> 27) & 15,
                      dark: dark, patternOpacity: 100 - min((rawValue >> Self.fadeShift) & 127, 100))
            return
        }
        guard let t = Texture(rawValue: rawValue & 15) else { return nil }
        self.init(t, dark: dark)
    }

    var rawValue: Int {
        var v = texture.rawValue | (dark ? Int(CARNET_SURFACE_DARK_BIT) : 0)
        if custom {
            v |= Int(CARNET_SURFACE_CUSTOM_BIT) | grain << 6 | pattern.rawValue << 13 | spacing << 16
                | hue << 21 | tint << 27 | (100 - patternOpacity) << Self.fadeShift
        }
        return v
    }

    /// Where the pattern's fade sits in the stored Int, above the 32 bits
    /// of the kind (see StrokeDocument's file, which keeps it apart).
    static let fadeShift = 32

    /// The kind as the shaders read it (the low 32 bits).
    var kind32: Int32 { Int32(truncatingIfNeeded: rawValue) }
    /// How faint the pattern is, 0 (as printed) to 1 (gone).
    var patternFade: Float { custom ? Float(100 - patternOpacity) / 100 : 0 }

    /// This paper as the settings show it: the four papers as the texture
    /// and pattern they have (graph paper is fairly smooth).
    var asCustom: SurfaceKind {
        if custom { return self }
        switch texture {
        case .flat: return SurfaceKind(grain: 0, pattern: .none, spacing: Self.usualSpacing, hue: 0, tint: 0, dark: dark)
        case .graph: return SurfaceKind(grain: 20, pattern: .grid, spacing: Self.usualSpacing, hue: 0, tint: 0, dark: dark)
        case .dot: return SurfaceKind(grain: 20, pattern: .dot, spacing: Self.usualSpacing, hue: 0, tint: 0, dark: dark)
        case .watercolor:
            return SurfaceKind(grain: Self.maxGrain, pattern: .none, spacing: Self.usualSpacing, hue: 0, tint: 0, dark: dark)
        }
    }

    /// How many times the pattern's usual size.
    var spacingScale: Float { 0.5 * pow(2, Float(spacing) / 10) }

    static let flat = SurfaceKind(.flat)
    static let graph = SurfaceKind(.graph)
    static let watercolor = SurfaceKind(.watercolor)
    static let dot = SurfaceKind(.dot)

    var description: String {
        guard custom else { return "\(texture)\(dark ? " dark" : "")" }
        return "grain \(grain) \(pattern) x\(spacingScale) \(patternOpacity)% hue \(hue) tint \(tint)\(dark ? " dark" : "")"
    }

    // Codable as its stored Int.
    init(from decoder: Decoder) throws {
        let v = try decoder.singleValueContainer().decode(Int.self)
        self = SurfaceKind(rawValue: v) ?? .flat
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

final class Renderer: NSObject, MTKViewDelegate {

    // MARK: Public state (set by the UI)

    var tool = ToolState(kind: .ink, radius: 15, load: 0.7, water: 0.5, color: SIMD3<Float>(0.004, 0.004, 0.005))
    /// The pattern of the most recent sponge stroke (what "Keep pattern" keeps).
    private(set) var lastSpongeSeed: Float?
    private(set) var surface: SurfaceKind = .flat
    /// Dry time the paint is simulated with (render side; see setDryTime).
    private var dryTime: Float?

    /// The drawing as recorded strokes; the canvas is its rendering.
    private(set) var document = StrokeDocument(name: "Document 1", size: SIMD2<Float>(0, 0), scale: 1,
                                               surface: SurfaceKind.flat.rawValue)
    /// The screen's canvas in reference pixels (landscape): the size of new
    /// documents. Known once the view is on screen.
    private(set) var baseSize = SIMD2<Float>(0, 0)
    // Renderer time of the current document's second 0.
    private var documentEpoch = CACurrentMediaTime()
    private var replay: Replay?
    /// A document is being redrawn from its strokes; input is ignored.
    var isRedrawing: Bool { replay != nil }
    /// A document has been handed to `load` and its canvas not made yet:
    /// `document` and the canvas still show the one before.
    /// The document last handed to `load` or `open`: `document` once its
    /// canvas is made, which happens on the next refresh. What the app
    /// shows around the canvas (its notebook, its paper) goes by this.
    var latestDocument: StrokeDocument {
        for e in edits.reversed() {
            switch e {
            case .load(let doc), .restore(let doc, _, _): return doc
            default: continue
            }
        }
        return document
    }

    var hasPendingLoad: Bool {
        edits.contains {
            switch $0 {
            case .load, .restore: return true
            default: return false
            }
        }
    }
    /// No stroke, redraw or command under way (ink may still be drying).
    var isQuiet: Bool {
        replay == nil && edits.isEmpty && !strokes.isActive && !strokes.hasPendingDabs && piece == nil
    }
    /// Ink or damp paper is still being simulated.
    var isWet: Bool { inkTiles?.isActive ?? false }
    /// Redraw progress 0...1, then nil when it has finished (main thread).
    var onRedrawProgress: ((Double?) -> Void)?
    // View transform: zoom relative to fit; the page's middle slid on the
    // screen (viewShift); the page's turn on screen (radians, clockwise),
    // about its own middle.
    private var viewZoom: Float = 1 { didSet { if viewZoom != oldValue { onViewChanged?() } } }
    /// The page turned on the screen, as a notebook turned on a desk
    /// (radians, clockwise). Main thread.
    var viewTurn: Float = 0 {
        didSet {
            guard viewTurn != oldValue else { return }
            // Turned a quarter (or back): the page fits on its side, so
            // the chosen size is taken again from the new fit.
            if Self.isQuarterTurn(viewTurn) != Self.isQuarterTurn(oldValue) { holdViewSize() }
            onViewChanged?()
            needsPresent = true
        }
    }

    /// A turn of exactly a quarter or three quarters (as a project opens
    /// turned, see the app's saved turn): the page lies on its side.
    static func isQuarterTurn(_ t: Float) -> Bool { abs(abs(sin(t)) - 1) < 1e-4 }
    /// The whole page slid on the screen by two fingers, in drawable
    /// pixels from the middle of the space between the bars (it may slide
    /// under the bars). Kept so some of the page stays on the screen (see
    /// shiftInView).
    private var viewShift = SIMD2<Float>(0, 0) { didSet { if viewShift != oldValue { onViewChanged?() } } }
    /// The canvas moved on screen (zoom, pan, a new size): views that
    /// follow something on it (a guide's menu) lay themselves out again.
    var onViewChanged: (() -> Void)?

    /// Message for the UI if Metal setup failed.
    private(set) var setupError: String?
    /// Where each stroke's seed (its brush's own form) comes from. The
    /// harness gives its own, to draw a stroke twice alike.
    var newSeed: () -> Float = { Float.random(in: 0..<1) }
    /// The time edits are made at, as the Pencil's samples tell it. The
    /// harness gives its own, which runs faster than the wall's.
    var wallClock: () -> Double = { CACurrentMediaTime() }

    // Hooks for the offscreen checks and benchmarks in harness/.
    /// Called with each command buffer just before it is committed.
    var willCommit: ((MTLCommandBuffer) -> Void)?
    /// Never acquire a drawable (no window to present into).
    var offscreen = false
    /// Work scheduled by the last submission, in 16 x 16 tiles.
    private(set) var lastSimulatedTiles = 0
    private(set) var lastCompositedTiles = 0
    /// Flowing ink stepped on the last refresh but not yet recomposited.
    var hasDeferredComposite: Bool { !fastCompositeLater.indices.isEmpty }

    // MARK: Metal objects

    let device: MTLDevice
    private let metrics = FrameMetrics.configured()
    private let queue: MTLCommandQueue
    private var kernels: [String: MTLComputePipelineState] = [:]
    private var displayPipeline: MTLRenderPipelineState?

    // MARK: Canvas

    private(set) var canvasWidth = 0
    private(set) var canvasHeight = 0
    private var paper: MTLTexture!
    private var base: MTLTexture!
    private var surf: MTLTexture!
    private var oil: MTLTexture!
    private var ink: MTLTexture!         // TEX_INK, authoritative
    private var inkNext: MTLTexture!     // TEX_INK_NEXT, fine pass output
    private var stain: MTLTexture!
    /// k_tip: the imported brush's stroke, built up at each pixel
    /// (TEX_TIP_AMOUNT), made with the first such stroke; and the stroke's
    /// serial, which tags it.
    private var tipAmount: MTLTexture?
    private var tipSerial: UInt32 = 0
    /// A dual brush's second brush's amount (TEX_TIP_AMOUNT2), made with
    /// the first dual brush stroke and tagged by the same serial; and where
    /// its dabs have got to along the stroke (secondDabs).
    private var tipAmount2: MTLTexture?
    // Either tip can undo coverage left by the other. Once opacity
    // reaches one there is no way to recover the original by division.
    private var tipBase: MTLTexture?
    private lazy var noTipBase = makeTexture(.rgba16Float, 1, 1)
    private var tipSecond = SecondDabs()
    private var lead: MTLTexture!        // pencil color; a = liftable share of a drying ink edge
    private var soluble: MTLTexture!     // share of the pencil laid that water can dissolve
    private(set) var display: MTLTexture!
    private var exportImage: MTLTexture?
    private var exportList: MTLBuffer?
    private var brushA: MTLTexture!
    private var brushB: MTLTexture!
    private var brushInkA: MTLTexture!
    private var brushInkB: MTLTexture!
    // Graphite the sponge carries (rgb density, a amount).
    private var brushLeadA: MTLTexture!
    private var brushLeadB: MTLTexture!
    // Coarse ink grid (CARNET_INK_COARSE px per cell).
    private var coarseW = 0
    private var coarseH = 0
    private var cWater: MTLTexture!
    private var cPaper: MTLTexture!
    private var cField: MTLTexture!
    private var cFieldNext: MTLTexture!

    private var grid: CanvasTiles!
    private var inkTiles: InkScheduler!
    private var oilTiles = TileSet(capacity: 0)
    private var oilStrokeCarriesInk = false
    // An ink stroke mixes with wet ink and drags paint once it reaches ink
    // or paint that was already on the canvas when it started.
    private var inkStrokeMixes = false
    private var inkStrokeOrigin = TileSet(capacity: 0)
    /// Tiles a water-soluble pencil has drawn on: an ink brush that
    /// reaches them works the pencil it dissolves (the brush exchange).
    private var solubleTiles = TileSet(capacity: 0)
    // The sponge has reached paint this stroke, so it may lay some down.
    private var spongeCarriesPaint = false
    private var blockGrid: CanvasTiles!
    private var pendingBlocks = TileSet(capacity: 0)
    /// Undo blocks that may hold marks (never fewer): a move saves and
    /// shifts only these and where they land.
    private var contentBlocks = TileSet(capacity: 0)
    // The move tool's preview while a drag is under way: the paper alone
    // and the marks on white, composited when the drag starts, and the
    // drag so far in canvas pixels (nil when not dragging).
    private var movePaper: MTLTexture?
    private var moveMarks: MTLTexture?
    private var moveShift: SIMD2<Float>?
    private var dirty = TileSet(capacity: 0)
    private var dabBins = DabBins(capacity: 0)

    // Two submissions keep the GPU fed without queueing a third refresh
    // of brush latency. The main thread never waits for a busy slot.
    private static let frameSlots = 2
    private let inFlight = DispatchSemaphore(value: Renderer.frameSlots)
    private var slot = 0
    private var fineListBuffers: [MTLBuffer] = []
    private var coarseListBuffers: [MTLBuffer] = []
    private var tileDtBuffers: [MTLBuffer] = []
    private var tileDtWritten: [[Int]] = []
    private var compositeListBuffers: [MTLBuffer] = []
    private var wetFlagBuffers: [MTLBuffer] = []      // fine pass feedback
    private var coarseFlagBuffers: [MTLBuffer] = []   // coarse pass feedback
    private var composed = TileSet(capacity: 0)
    // Flowing ink is recomposited at 30 Hz; tiles stepped on the skipped
    // refresh wait here so their final state is never missed.
    private var fastCompositeDue = false
    private var fastCompositeLater = TileSet(capacity: 0)

    // MARK: Strokes

    let strokes = StrokeEngine()

    private struct Segment {
        var touchdown: Double?
        var begins: Bool { touchdown != nil }
        var tool: ToolState
        var dabs: [Dab]
    }
    private var strokeTool: ToolState?
    private var touchdown: Double?

    // Keep UI commands and stroke boundaries ordered even when they arrive
    // between the same two GPU submissions.
    private enum Edit {
        case stroke(Segment)
        case surface(SurfaceKind)
        case dryTime(Float?)
        case clear
        case dry
        case undo
        case redo
        case load(StrokeDocument)
        case snapshot(completion: (UUID, CanvasSnapshot?) -> Void)
        /// `slid`: moved by so much once it is back (see open).
        case restore(StrokeDocument, CanvasSnapshot, slid: SIMD2<Int>)
        case export(transparent: Bool, completion: (Data?) -> Void)
        case coverage(completion: ([UInt8]?, Int, Int) -> Void)
        case thumbnail(maxSide: Int, completion: (Data?, Int, Int) -> Void)
        case paperSwatch(width: Int, height: Int, completion: (CGImage?) -> Void)
        case pick(center: SIMD2<Int>, radius: Int, completion: (SIMD3<Float>?) -> Void)
        case region(origin: SIMD2<Int>, side: Int, completion: (CGImage?) -> Void)
        case moveBegin
        case move(SIMD2<Int>)
        case moveCancel
        /// Nothing done so far can be undone or redone (see slideDrawing).
        case forgetUndo
        // Pieces (the scissors, pasted images): see Piece.
        case lift(Piece, completion: ((Bool) -> Void)?)
        case pieceImage(Piece, image: MTLTexture)
        case place(Piece, at: PiecePose, torn: Bool)
        /// Put back where it was through `mask` (a cropped cut's outside).
        case placeMasked(Piece, at: PiecePose, mask: MTLTexture)
        case pieceAbort(Piece)
        /// Into the tear texture it names (the piece's when it was queued:
        /// Undo can swap in a new one).
        case tear(Piece, MTLTexture, from: SIMD3<Float>, to: SIMD3<Float>, scale: Float)
        /// Cut marks as a picture, for a guide (k_pieceRaster).
        case pieceRaster(Piece, completion: (CGImage?) -> Void)
        /// A stamp pressed onto the page (k_stamp), in canvas pixels.
        case stamp(StampPress, face: MTLTexture)
        /// Floodfill: the open layer's ink, kept for a layer (takeLayerInk).
        case takeInk(UUID, version: Date, completion: ((LayerCoverage?) -> Void)?)
    }

    /// A stamp's print as the GPU takes it: StampPrint in canvas pixels.
    private struct StampPress {
        var center: SIMD2<Float>
        var side: Float
        var rotation: Float
        var color: SIMD3<Float>
        var ink: Float
        var seed: Float
        /// Canvas pixels to the reference pixel.
        var refScale: Float
        /// A pattern layer's copy of the press: turned or mirrored with it.
        var linear = PatternLinear.identity
    }
    /// The last stamp face made into a texture, by its PNG and its width.
    private var stampFace: (data: [UInt8], texture: MTLTexture)?
    private var edits: [Edit] = [.surface(.flat), .clear]
    // Floodfill: the open layer's pattern, if it is a pattern layer (render
    // side: as the strokes redrawn so far left it). See PatternRepeat.
    private var pattern: PatternRepeat?
    /// Reference pixels the moves made or redrawn so far have slid its tile.
    private var patternShift = SIMD2<Float>(0, 0)
    /// While the tile's frame is dragged: the pattern shown (where it
    /// stands, moves and all), not yet drawn with.
    private var patternPreview: PatternRepeat?
    /// While the frame is dragged whole: how far its design shows slid
    /// with it (canvas pixels; see slidePattern).
    private var patternSlide = SIMD2<Float>(0, 0)
    /// The pattern in canvas pixels, as the composite reads it and strokes
    /// are drawn into it.
    private(set) var tiling: PatternTiling?
    /// `tiling` changed (main thread): a pattern layer opened or closed,
    /// or its tile moved or changed.
    var onPatternChanged: (() -> Void)?
    /// The next load redraws in place (the view stays where it is).
    private var keepViewOnLoad = false
    private var needsFullComposite = true
    private var needsPresent = true
    /// Draws a notebook page's fold, a faint line down the middle of the
    /// view (never into the canvas). Main thread.
    var showsFold = false { didSet { if showsFold != oldValue { needsPresent = true } } }
    /// The canvas shows its marks alone over `backdrop` (the notebook
    /// cover's leather), and is clear outside it.
    private(set) var backdrop: MTLTexture?
    /// What shows past the canvas's edge, premultiplied: the gutter's grey,
    /// or clear where the scratch paper lies under this canvas. Main thread.
    var gutterColor = SIMD4<Float>(0.17, 0.17, 0.18, 1) { didSet { if gutterColor != oldValue { needsPresent = true } } }
    /// What the eyedropper's magnifier shows past the canvas's edge (sRGB
    /// 0...1): the gutter's grey, or the color round the page that shows
    /// through a clear gutter. Main thread.
    var magnifierGutter = SIMD3<Float>(0.17, 0.17, 0.18)
    /// A project's layers under and over the open one, laid in their
    /// groups' colors (sRGB, premultiplied, canvas sized), which the
    /// canvas is shown between (see CARNET_COMPOSITE_LAYERS and
    /// showLayers). Nil for a drawing on its own.
    private var layersUnder: MTLTexture?
    private var layersOver: MTLTexture?
    /// Each layer's ink as kept here (see LayerInk.swift): coverage (R8)
    /// cropped to where it has any, its top left at `origin` (canvas
    /// pixels); no texture when it has none. `version` is the layer's as
    /// of when it was taken. Main thread.
    private struct LayerInk {
        var texture: MTLTexture?
        var origin: SIMD2<Int>
        var version: Date
    }
    private var layerInks: [UUID: LayerInk] = [:]
    /// How far from there a layer's ink shows (canvas pixels): it has
    /// moved with its color group since (showLayers).
    private var layerShifts: [UUID: SIMD2<Int>] = [:]
    /// The layers a drag of the move tool takes along, the open one among
    /// them if it goes too (beginMove). Empty: only the open one moves.
    private var moveGroup: Set<UUID> = []
    /// Clipping layers (masks): each clipped layer under or over the open
    /// one and the layer clipping it, which it shows only where that has
    /// ink; a layer clipping others is not drawn itself (but at 30% when
    /// it is the open layer, `openMask`). `openClipBase`: the layer
    /// clipping the open one, which shows at 30% where that has no ink.
    private var layerClips: [UUID: UUID] = [:]
    private var openClipBase: UUID?
    private var openClipLayer: UUID?
    private var openMask: UUID?
    private var layerClipPipeline: MTLRenderPipelineState?
    /// Layers' levels and thresholds: for each layer that has any,
    /// the ink shown for each amount drawn (CARNET_TONE_FLOATS). A layer
    /// under or over the open one is drawn from a copy of its ink made
    /// through them (`tonedInks`, kept while neither changes); the open
    /// one goes through them as it is composited.
    private var layerTones: [UUID: [Float]] = [:]
    private var tonedInks: [UUID: (from: MTLTexture, tone: [Float], texture: MTLTexture)] = [:]
    private var layerTonePipeline: MTLRenderPipelineState?
    private static let noTone = [Float](repeating: 0, count: Int(CARNET_TONE_FLOATS))
    /// What lies under and over the open layer (nil: it is on its own),
    /// laid at the next refresh when changed.
    private var layerRuns: (under: [LayerRun], over: [LayerRun])?
    private var layerRunsChanged = false
    /// A color group's layers gathered, ink over ink (R8, canvas sized).
    private var layerGather: MTLTexture?
    private var layerTintPipeline: MTLRenderPipelineState?
    private var layerGatherPipeline: MTLRenderPipelineState?
    /// The open layer's opacity, as it is shown (its exports are opaque).
    private var layerOpacity: Float = 1
    /// Floodfill's print look (CARNET_COMPOSITE_PRINT): the open layer's
    /// marks shown as flat ink in `inkColor` (its color group's), over
    /// `canvasColor`. Both sRGB 0...1. Main thread.
    var inkColor = SIMD3<Float>(0, 0, 0) {
        didSet { if inkColor != oldValue { needsFullComposite = true; needsPresent = true } }
    }
    var canvasColor = SIMD3<Float>(1, 1, 1) {
        didSet { if canvasColor != oldValue { needsFullComposite = true; needsPresent = true } }
    }
    /// The background pattern, on screen only, and the canvas pixels to a
    /// millimetre of the print it is measured in. Main thread. An overlay
    /// is laid as the canvas is shown (f_display), over whatever floats or
    /// moves on it, and is not in `display`, so the eyedropper picks the
    /// colors under it; the other is composited into `display`.
    var backgroundPattern = BackgroundPattern() {
        didSet {
            guard backgroundPattern != oldValue else { return }
            if !backgroundPattern.overlay || !oldValue.overlay { needsFullComposite = true }
            needsPresent = true
        }
    }
    var printPixelsPerMM: Float = 300 / 25.4 {
        didSet {
            guard printPixelsPerMM != oldValue, backgroundPattern.pattern != .none else { return }
            if !backgroundPattern.overlay { needsFullComposite = true }
            needsPresent = true
        }
    }
    /// CarnetUniforms.background or (`overlay`) CarnetDisplayUniforms.overlay:
    /// the pattern in the one it belongs in, none in the other.
    private func backgroundUniform(overlay: Bool) -> SIMD4<Float> {
        guard backgroundPattern.overlay == overlay else { return .zero }
        return backgroundPattern.uniform(pixelsPerMM: printPixelsPerMM, longest: max(canvasWidth, canvasHeight))
    }
    /// k_composite's flags with the print look.
    private static func printFlags(_ flags: Int32) -> Int32 { flags | Int32(CARNET_COMPOSITE_PRINT) }
    /// Rounding at the canvas corners, in drawable pixels (0: square). Main thread.
    var cornerRadius: Float = 0 { didSet { if cornerRadius != oldValue { needsPresent = true } } }
    /// Drawable pixels kept clear around the canvas (top, left, bottom,
    /// right) when it is fitted to the view: the gutter the bars sit in.
    private var displayInsets = SIMD4<Float>(0, 0, 0, 0)

    /// Fits the canvas inside the view less these insets (UIKit points),
    /// so the top bar and sidebar sit beside it instead of over it.
    func setDisplayInsets(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat, scale: CGFloat) {
        let i = SIMD4<Float>(Float(top), Float(left), Float(bottom), Float(right)) * Float(scale)
        guard i != displayInsets else { return }
        displayInsets = i
        holdViewSize()
        onViewChanged?()
        needsPresent = true
    }

    /// The part of the drawable inside the bars: what the page is fitted
    /// to at zoom 1, before it is slid.
    private func fitArea() -> (origin: SIMD2<Float>, size: SIMD2<Float>) {
        let dw = Float(drawableSize.width), dh = Float(drawableSize.height)
        let i = displayInsets
        var w = dw - i.y - i.w, h = dh - i.x - i.z
        // Too little room left (a tiny window): ignore the insets.
        if w < dw * 0.3 || h < dh * 0.3 { return (SIMD2<Float>(0, 0), SIMD2<Float>(dw, dh)) }
        w = max(w, 1); h = max(h, 1)
        return (SIMD2<Float>(i.y, i.x), SIMD2<Float>(w, h))
    }

    /// A slide held so a band of the page (a fifth of the screen's short
    /// side, or all of it when smaller) stays on the screen, at any zoom.
    private func shiftInView(_ shift: SIMD2<Float>) -> SIMD2<Float> {
        let a = fitArea()
        let mid = a.origin + a.size * 0.5
        let screen = SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))
        let half = SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)) * 0.5 * fitScale(a) * viewZoom
        let band = pointwiseMin(half, SIMD2<Float>(repeating: 0.2 * min(screen.x, screen.y)))
        // The page's middle may go from (band - half) off the left or top
        // to as far past the right or bottom.
        let lo = band - half - mid, hi = screen - band + half - mid
        return pointwiseMin(pointwiseMax(shift, lo), pointwiseMax(lo, hi))
    }

    /// Where the page's middle is on the screen (drawable pixels): the
    /// middle of the space between the bars, slid. The page turns about it.
    private func pageMiddle() -> SIMD2<Float> {
        let a = fitArea()
        return a.origin + a.size * 0.5 + shiftInView(viewShift)
    }
    private var drawableSize = CGSize.zero {
        didSet {
            guard drawableSize != oldValue else { return }
            holdViewSize()
            onViewChanged?()
        }
    }

    // MARK: Undo

    // Allocate undo storage on the first write to each 64px square.
    // Width is a multiple of 64 so all texture-to-buffer rows are 256-byte aligned.
    private let undoBlockSize = 64
    private struct UndoLevel {
        var blocks: [MTLBuffer?]
        var saved: [Int] = []
        var bytes = 0
    }
    private var undoStack: [UndoLevel] = []
    /// What Undo took back, newest last: the same blocks as they were just
    /// before it (Redo restores them). Anything new that opens an undo
    /// level clears it, here and in the document.
    private var redoStack: [UndoLevel] = []
    private let maxUndo = StrokeDocument.undoLevels
    // Undo levels together stay under this (a block is 200 KB, so a stroke
    // across a whole 2048 x 1536 canvas holds about 150 MB); the oldest
    // levels go first, never the newest.
    private let undoBudget: Int = {
        let tenth = Int(min(ProcessInfo.processInfo.physicalMemory / 10, UInt64(Int.max)))
        return min(max(tenth, 128 << 20), 768 << 20)
    }()
    // Block buffers from discarded levels, reused instead of reallocated
    // (allocation on first write would otherwise stall the stroke).
    private var spareBlocks: [MTLBuffer] = []
    private let maxSpareBlocks = 512

    private func recycle(_ level: UndoLevel) {
        for block in level.saved where spareBlocks.count < maxSpareBlocks {
            if let b = level.blocks[block] { spareBlocks.append(b) }
        }
    }

    // MARK: - Setup

    init?(device: MTLDevice, commandQueue: MTLCommandQueue? = nil, library: MTLLibrary? = nil) {
        guard let q = commandQueue ?? device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = q
        super.init()
        do {
            try buildPipelines(library ?? device.makeDefaultLibrary())
        } catch {
            setupError = "Metal pipeline setup failed: \(error)"
            print(setupError!)
        }
        if device.readWriteTextureSupport != .tier2 {
            setupError = "This GPU lacks tier 2 read-write textures."
        }
    }

    private func buildPipelines(_ library: MTLLibrary?) throws {
        guard let lib = library else {
            throw NSError(domain: "Floodfill", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "default.metallib not found"])
        }
        let names = ["k_paperInit", "k_canvasClear", "k_coarsePaper", "k_coarseClear", "k_pencil", "k_inkDeposit",
                     "k_inkFine", "k_inkCopy", "k_inkCoarse", "k_coarseCopy", "k_oilBrushLoad",
                     "k_oilBrush", "k_oilCanvas", "k_solvent", "k_dryAll", "k_composite", "k_shiftLayer",
                     "k_liftPiece", "k_pieceFromImage", "k_placePiece", "k_tear", "k_pieceRaster", "k_stamp",
                     "k_marker", "k_invert", "k_inkTake", "k_tip"]
        for n in names {
            guard let f = lib.makeFunction(name: n) else {
                throw NSError(domain: "Floodfill", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "missing kernel \(n)"])
            }
            let p = try device.makeComputePipelineState(function: f)
            if p.maxTotalThreadsPerThreadgroup < 256 {
                print("warning: \(n) allows only \(p.maxTotalThreadsPerThreadgroup) threads per threadgroup")
            }
            kernels[n] = p
        }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "v_display")
        d.fragmentFunction = lib.makeFunction(name: "f_display")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        displayPipeline = try device.makeRenderPipelineState(descriptor: d)
        // A layer's ink laid "over" in its color (premultiplied), or
        // gathered with its group's as ink over ink (see CarnetLayerInkUniforms).
        func inkPipeline(_ format: MTLPixelFormat, gather: Bool) throws -> MTLRenderPipelineState {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "v_layerInk")
            p.fragmentFunction = lib.makeFunction(name: "f_layerInk")
            let a = p.colorAttachments[0]!
            a.pixelFormat = format
            a.isBlendingEnabled = true
            a.rgbBlendOperation = .add
            a.alphaBlendOperation = .add
            a.sourceRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .one
            a.destinationRGBBlendFactor = gather ? .oneMinusSourceColor : .oneMinusSourceAlpha
            a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: p)
        }
        layerTintPipeline = try inkPipeline(.rgba8Unorm, gather: false)
        layerGatherPipeline = try inkPipeline(.r8Unorm, gather: true)
        // A clipped layer's ink where the layer clipping it has ink.
        let clip = MTLRenderPipelineDescriptor()
        clip.vertexFunction = lib.makeFunction(name: "v_layerInk")
        clip.fragmentFunction = lib.makeFunction(name: "f_layerClip")
        clip.colorAttachments[0].pixelFormat = .r8Unorm
        layerClipPipeline = try device.makeRenderPipelineState(descriptor: clip)
        // A layer's ink through its levels and threshold.
        let toned = MTLRenderPipelineDescriptor()
        toned.vertexFunction = lib.makeFunction(name: "v_layerInk")
        toned.fragmentFunction = lib.makeFunction(name: "f_layerTone")
        toned.colorAttachments[0].pixelFormat = .r8Unorm
        layerTonePipeline = try device.makeRenderPipelineState(descriptor: toned)
    }

    /// Creates the canvas the first time the view knows its screen.
    private func ensureCanvas(for view: MTKView) -> Bool {
        if canvasWidth > 0 { return true }
        var w = Int(view.drawableSize.width)
        var h = Int(view.drawableSize.height)
        #if canImport(UIKit)
        if let screen = view.window?.windowScene?.screen {
            w = Int(screen.nativeBounds.width)
            h = Int(screen.nativeBounds.height)
        }
        #endif
        guard w > 0, h > 0 else { return false }
        // Documents default to a landscape canvas the size of the display.
        baseSize = SIMD2<Float>(Float(max(w, h)), Float(min(w, h)))
        if document.size.x <= 0 { document.size = baseSize }
        // A document waiting to load sizes it instead, so no canvas is
        // made only to be replaced.
        let next = latestDocument
        let size = hasPendingLoad && next.size.x > 0 ? next.canvasSize : document.canvasSize
        allocateCanvas(width: size.width, height: size.height)
        return true
    }

    private func makeTexture(_ format: MTLPixelFormat, _ w: Int, _ h: Int) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else {
            fatalError("Could not allocate a \(w)x\(h) \(format) texture")
        }
        return t
    }

    private func allocateCanvas(width w: Int, height h: Int) {
        canvasWidth = w
        canvasHeight = h
        // Release the previous canvas first (frames in flight keep their own references).
        paper = nil; base = nil; surf = nil; oil = nil; ink = nil; inkNext = nil
        stain = nil; lead = nil; soluble = nil; display = nil; exportImage = nil; exportList = nil
        tipAmount = nil
        tipAmount2 = nil
        tipBase = nil
        fineListBuffers = []; coarseListBuffers = []; tileDtBuffers = []; tileDtWritten = []
        compositeListBuffers = []; wetFlagBuffers = []; coarseFlagBuffers = []
        paper = makeTexture(.rgba16Float, w, h)
        base = makeTexture(.rgba16Float, w, h)
        surf = makeTexture(.rgba16Float, w, h)
        oil = makeTexture(.rgba16Float, w, h)
        // Half floats for ink: every write uses unbiased (dithered) rounding.
        ink = makeTexture(.rgba16Float, w, h)
        inkNext = makeTexture(.rgba16Float, w, h)
        stain = makeTexture(.rgba16Float, w, h)
        lead = makeTexture(.rgba16Float, w, h)
        soluble = makeTexture(.r16Float, w, h)
        display = makeTexture(.rgba8Unorm, w, h)
        let br = Int(CARNET_BRUSH_RES)
        brushA = makeTexture(.rgba32Float, br, br)
        brushB = makeTexture(.rgba32Float, br, br)
        brushInkA = makeTexture(.rgba16Float, br, br)
        brushInkB = makeTexture(.rgba16Float, br, br)
        brushLeadA = makeTexture(.rgba16Float, br, br)
        brushLeadB = makeTexture(.rgba16Float, br, br)
        let cs = Int(CARNET_INK_COARSE)
        coarseW = (w + cs - 1) / cs
        coarseH = (h + cs - 1) / cs
        cWater = makeTexture(.rgba16Float, coarseW, coarseH)
        cPaper = makeTexture(.rgba16Float, coarseW, coarseH)
        cField = makeTexture(.rgba16Float, coarseW, coarseH)
        cFieldNext = makeTexture(.rgba16Float, coarseW, coarseH)

        grid = CanvasTiles(width: w, height: h, side: Int(CARNET_TILE_SIZE))
        let n = grid.count
        inkTiles = InkScheduler(grid: grid, slots: Self.frameSlots)
        oilTiles = TileSet(capacity: n)
        inkStrokeOrigin = TileSet(capacity: n)
        solubleTiles = TileSet(capacity: n)
        composed = TileSet(capacity: n)
        fastCompositeLater = TileSet(capacity: n)
        blockGrid = CanvasTiles(width: w, height: h, side: undoBlockSize)
        pendingBlocks = TileSet(capacity: blockGrid.count)
        contentBlocks = TileSet(capacity: blockGrid.count)
        movePaper = nil; moveMarks = nil; moveShift = nil; moveGroup = []
        // The other layers are laid again at the new size.
        if layerRuns != nil { layerRunsChanged = true }
        dirty = TileSet(capacity: n)
        dabBins = DabBins(capacity: n)
        for _ in 0..<Self.frameSlots {
            fineListBuffers.append(device.makeBuffer(length: n * 4, options: .storageModeShared)!)
            coarseListBuffers.append(device.makeBuffer(length: n * 4, options: .storageModeShared)!)
            let dt = device.makeBuffer(length: n * 4, options: .storageModeShared)!
            memset(dt.contents(), 0, n * 4)
            tileDtBuffers.append(dt)
            tileDtWritten.append([])
            compositeListBuffers.append(device.makeBuffer(length: n * 8, options: .storageModeShared)!)
            wetFlagBuffers.append(device.makeBuffer(length: n, options: .storageModeShared)!)
            coarseFlagBuffers.append(device.makeBuffer(length: n, options: .storageModeShared)!)
        }
    }

    // MARK: - UI commands

    private func enqueue(_ command: Edit) {
        if strokes.isActive { endStroke(nil) }
        edits.append(command)
    }

    /// Document time (seconds) of a renderer timestamp.
    private func documentTime(_ t: Double) -> Double { t - documentEpoch }

    /// Changes the paper under the existing work.
    func setSurface(_ s: SurfaceKind) {
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        document.recordSurface(s.rawValue, time: documentTime(wallClock()))
        // A slider's changes faster than the frames: only the newest paper is made.
        if case .surface = edits.last { edits.removeLast() }
        enqueue(.surface(s))
    }

    /// Lays the canvas's marks over a picture (sRGB RGBA, straight alpha,
    /// `width` x `height`, stretched over the canvas), as the notebook
    /// cover's leather; nil puts them back on their paper.
    func setBackdrop(_ rgba: [UInt8]?, width: Int, height: Int) {
        guard let rgba = rgba, width > 0, height > 0, rgba.count >= width * height * 4 else {
            backdrop = nil
            needsFullComposite = true
            needsPresent = true
            return
        }
        backdrop = rgba.withUnsafeBytes { b in
            uploadedTexture(.rgba8Unorm, width, height, bytes: b.baseAddress!, bytesPerRow: width * 4)
        }
        needsFullComposite = true
        needsPresent = true
    }

    // MARK: - Floodfill: the other layers

    /// Shows the canvas as one layer of a project, between `under` and
    /// `over` (bottom first), at `opacity`. They are laid at the next
    /// refresh from the layers' ink kept here (keepLayerInk, takeLayerInk);
    /// a layer with none kept is left out until it is. Main thread.
    /// `clips`: each clipped layer and the layer clipping it (both among
    /// `under` and `over`); `openClip`: the layer clipping the open one.
    /// An open layer among `under` (a picture layer, drawn from its ink)
    /// that is clipped shows at 30% where its clipping layer has no ink.
    /// A layer clipping others is a mask, not drawn itself, unless it is
    /// open (`openMask`): then it shows at 30% (the caller gives the open
    /// canvas that opacity), and its ink is taken again as it changes so
    /// the layers clipped to it follow (refreshOpenMask).
    /// `tones`: for each layer with levels or a threshold (the open
    /// one among them), the ink shown for each amount drawn, 0...255.
    /// `shifts`: how far from where it was taken a layer's ink shows
    /// (canvas pixels).
    func showLayers(under: [LayerRun], over: [LayerRun], opacity: Float, clips: [UUID: UUID] = [:],
                    openClip: (layer: UUID, base: UUID)? = nil, openMask: UUID? = nil,
                    tones: [UUID: [Float]] = [:], shifts: [UUID: SIMD2<Int>] = [:]) {
        layerShifts = shifts
        layerTones = tones.filter { $0.value.count == Int(CARNET_TONE_STEPS) }.mapValues { $0 + [1] }
        layerRuns = (under, over)
        layerOpacity = min(max(opacity, 0), 1)
        layerClips = clips
        openClipBase = openClip?.base
        openClipLayer = openClip?.layer
        self.openMask = openMask
        layerRunsChanged = true
    }

    /// The open layer, when it is a mask for layers kept here: its ink is
    /// taken again once it has changed (between strokes, not mid-stroke),
    /// so the layers clipped to it show where it now has ink.
    private func refreshOpenMask() {
        guard let id = openMask, layerRuns != nil, replay == nil, !strokes.isActive, !strokes.hasPendingDabs,
              !hasPendingLoad, piece == nil, document.id == id else { return }
        let version = document.modified
        if let kept = layerInks[id], kept.version >= version { return }
        takeLayerInk(id, version: version)
    }

    /// The canvas is a drawing on its own again.
    func showLayersAlone() {
        layerTones = [:]
        layerShifts = [:]
        guard layerRuns != nil || layersUnder != nil else { return }
        layerRuns = nil
        layerRunsChanged = true
    }

    /// The version of a layer's ink kept here (nil: none is).
    func layerInkVersion(_ id: UUID) -> Date? { layerInks[id]?.version }

    /// Keeps a layer's ink (nil or empty: it has none) as of `version`,
    /// unless a newer one is kept; the layers are laid again with it.
    func keepLayerInk(_ id: UUID, _ ink: LayerCoverage?, version: Date) {
        if let kept = layerInks[id], kept.version > version { return }
        var texture: MTLTexture?
        if let ink = ink, !ink.isEmpty {
            texture = ink.bytes.withUnsafeBytes { b in
                uploadedTexture(.r8Unorm, ink.width, ink.height, bytes: b.baseAddress!, bytesPerRow: ink.width)
            }
        }
        layerInks[id] = LayerInk(texture: texture, origin: SIMD2<Int>(ink?.x ?? 0, ink?.y ?? 0), version: version)
        if layerRuns != nil { layerRunsChanged = true }
    }

    /// A layer's ink kept here goes `d` canvas pixels from where it is,
    /// until it is kept again (its picture is being made there).
    func shiftLayerInk(_ id: UUID, by d: SIMD2<Int>) {
        guard layerInks[id] != nil, d != SIMD2<Int>(0, 0) else { return }
        layerInks[id]!.origin = layerInks[id]!.origin &+ d
        if layerRuns != nil { layerRunsChanged = true }
    }

    /// Where a kept layer's ink is drawn: with what the move tool drags,
    /// while it is dragged along.
    private func inkOrigin(_ id: UUID, _ k: LayerInk) -> SIMD2<Int> {
        var o = k.origin &+ (layerShifts[id] ?? SIMD2<Int>(0, 0))
        if let s = moveShift, moveGroup.contains(id) { o = o &+ SIMD2<Int>(Int(s.x), Int(s.y)) }
        return o
    }

    /// Forgets the ink kept for every layer but those in `ids`.
    func forgetLayerInks(keeping ids: Set<UUID>) {
        layerInks = layerInks.filter { ids.contains($0.key) }
    }

    /// Keeps the open layer's ink for layer `id` as of `version`, taken
    /// once the edits before this call have run (before a drawing loaded
    /// after it replaces the canvas), to lie under or over the next layer
    /// opened at once. It counts as kept from now. `completion`, if
    /// given, gets it too (main queue; nil if it could not be read).
    func takeLayerInk(_ id: UUID, version: Date, completion: ((LayerCoverage?) -> Void)? = nil) {
        if let kept = layerInks[id], kept.version > version {
            if let completion = completion { DispatchQueue.main.async { completion(nil) } }
            return
        }
        layerInks[id] = LayerInk(texture: layerInks[id]?.texture, origin: layerInks[id]?.origin ?? .zero,
                                 version: version)
        enqueue(.takeInk(id, version: version, completion: completion))
    }

    /// The open layer's ink into a texture of its own (k_inkTake): where
    /// the canvas may hold marks (the blocks a snapshot keeps), from its
    /// transparent export.
    private func encodeTakeInk(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?, id: UUID,
                               version: Date, completion: ((LayerCoverage?) -> Void)?) {
        let w = canvasWidth, h = canvasHeight
        func keep(_ texture: MTLTexture?, _ origin: SIMD2<Int>) {
            if let kept = layerInks[id], kept.version > version { return }
            layerInks[id] = LayerInk(texture: texture, origin: origin, version: version)
            if layerRuns != nil { layerRunsChanged = true }
        }
        func finish(_ c: LayerCoverage?) {
            if let completion = completion { DispatchQueue.main.async { completion(c) } }
        }
        let done = completion
        var x0 = w, y0 = h, x1 = 0, y1 = 0
        func add(_ r: PixelRect) {
            x0 = min(x0, r.x0); y0 = min(y0, r.y0); x1 = max(x1, r.x1); y1 = max(y1, r.y1)
        }
        if w > 0 {
            let b = blockGrid.side
            for i in contentBlocks.indices {
                let bx = i % blockGrid.columns, by = i / blockGrid.columns
                add(PixelRect(x0: bx * b, y0: by * b, x1: (bx + 1) * b, y1: (by + 1) * b))
            }
            let t = grid.side
            for i in inkTiles.candidates + oilTiles.indices + solubleTiles.indices {
                let tx = i % grid.columns, ty = i / grid.columns
                add(PixelRect(x0: tx * t, y0: ty * t, x1: (tx + 1) * t, y1: (ty + 1) * t))
            }
        }
        var box = PixelRect(x0: max(x0, 0), y0: max(y0, 0), x1: min(x1, w), y1: min(y1, h))
        // A pattern layer's marks show everywhere.
        if tiling != nil && !box.isEmpty { box = PixelRect(x0: 0, y0: 0, x1: w, y1: h) }
        guard !box.isEmpty else {
            keep(nil, .zero)
            finish(LayerCoverage())
            return
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: box.width, height: box.height,
                                                         mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d),
              let image = encodeExportImage(cb, compute: &compute, transparent: true),
              let enc = cb.makeComputeCommandEncoder() else {
            // Not kept: read from its picture instead.
            layerInks[id] = nil
            finish(nil)
            return
        }
        var L = CarnetLayerInkUniforms()
        L.rect = SIMD4<Float>(Float(box.x0), Float(box.y0), Float(box.x1), Float(box.y1))
        enc.setBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
        enc.setTexture(image, index: Int(TEX_DISPLAY))
        enc.setTexture(texture, index: Int(TEX_LAYER_INK))
        dispatchRect(enc, "k_inkTake", width: box.width, height: box.height)
        enc.endEncoding()
        keep(texture, SIMD2<Int>(box.x0, box.y0))
        guard completion != nil else { return }
        let n = box.width * box.height
        guard let buffer = device.makeBuffer(length: n, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { finish(nil); return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: box.width, height: box.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: box.width, destinationBytesPerImage: n)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            DispatchQueue.global(qos: .userInitiated).async {
                // Cropped again, to the ink itself.
                let c = LayerCoverage(cropping: UnsafeRawBufferPointer(start: buffer.contents(), count: n),
                                      width: box.width, height: box.height, stride: box.width, x: box.x0, y: box.y0)
                DispatchQueue.main.async { done?(c) }
            }
        }
    }

    /// Lays the layers under and over the open one (layerRuns) from their
    /// ink: each color group's run gathered, ink over ink (a run of one
    /// layer needs none), then laid "over" in the group's color.
    private func encodeLayerRuns(_ cb: MTLCommandBuffer) {
        layerRunsChanged = false
        needsFullComposite = true
        needsPresent = true
        let w = canvasWidth, h = canvasHeight
        guard let runs = layerRuns, w > 0, h > 0, let tint = layerTintPipeline, let gather = layerGatherPipeline else {
            layersUnder = nil
            layersOver = nil
            layerGather = nil
            tonedInks = [:]
            return
        }
        func target(_ t: MTLTexture?, _ format: MTLPixelFormat) -> MTLTexture? {
            if let t = t, t.width == w, t.height == h { return t }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let under = target(layersUnder, .rgba8Unorm), let over = target(layersOver, .rgba8Unorm) else {
            layersUnder = nil
            layersOver = nil
            return
        }
        layersUnder = under
        layersOver = over
        let size = SIMD2<Float>(Float(w), Float(h))
        func pass(_ t: MTLTexture, clear: Bool, _ pipe: MTLRenderPipelineState) -> MTLRenderCommandEncoder? {
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = t
            rpd.colorAttachments[0].loadAction = clear ? .clear : .load
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            rpd.colorAttachments[0].storeAction = .store
            let e = cb.makeRenderCommandEncoder(descriptor: rpd)
            e?.setRenderPipelineState(pipe)
            return e
        }
        func draw(_ e: MTLRenderCommandEncoder, _ tex: MTLTexture, at origin: SIMD2<Int>, color: SIMD3<Float>,
                  opacity: Float) {
            var L = CarnetLayerInkUniforms()
            L.rect = SIMD4<Float>(Float(origin.x), Float(origin.y), Float(origin.x + tex.width),
                                  Float(origin.y + tex.height))
            L.color = SIMD4<Float>(color, min(max(opacity, 0), 1))
            L.target = size
            e.setVertexBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
            e.setFragmentBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
            e.setFragmentTexture(tex, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        // Layers with levels or a threshold: their ink through them,
        // which everything below draws in place of it.
        let laid = Set((runs.under + runs.over).flatMap { $0.layers.map { $0.id } } + Array(layerClips.values))
        tonedInks = tonedInks.filter { laid.contains($0.key) && layerTones[$0.key] != nil }
        for (id, tone) in layerTones where laid.contains(id) {
            guard let tex = layerInks[id]?.texture, let pipe = layerTonePipeline else { tonedInks[id] = nil; continue }
            if let made = tonedInks[id], made.from === tex, made.tone == tone { continue }
            // Made over in the same texture while a slider moves.
            var made = tonedInks[id]?.texture
            tonedInks[id] = nil
            if made?.width != tex.width || made?.height != tex.height {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: tex.width,
                                                                 height: tex.height, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                made = device.makeTexture(descriptor: d)
            }
            guard let out = made, let e = pass(out, clear: true, pipe) else { continue }
            var L = CarnetLayerInkUniforms()
            L.rect = SIMD4<Float>(0, 0, Float(tex.width), Float(tex.height))
            L.target = SIMD2<Float>(Float(tex.width), Float(tex.height))
            e.setVertexBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
            e.setFragmentBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
            e.setFragmentBytes(tone, length: tone.count * MemoryLayout<Float>.stride, index: 1)
            e.setFragmentTexture(tex, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
            tonedInks[id] = (tex, tone, out)
        }
        // Clipped layers first: each one's ink where the layer clipping it
        // has ink (none where that has none, or isn't kept yet). The
        // layers clipping them are masks, not drawn (the open one at 30%).
        var clippedInks: [UUID: (texture: MTLTexture, origin: SIMD2<Int>)] = [:]
        var clippedAway = Set<UUID>()
        let masks = Set(layerClips.values)
        if !layerClips.isEmpty, let clipPipe = layerClipPipeline {
            for l in (runs.under + runs.over).flatMap({ $0.layers }) {
                guard let b = layerClips[l.id] else { continue }
                guard let k = layerInks[l.id], let tex = shownInk(l.id), let bk = layerInks[b], let btex = shownInk(b) else {
                    clippedAway.insert(l.id)
                    continue
                }
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: tex.width,
                                                                 height: tex.height, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                guard let out = device.makeTexture(descriptor: d), let ce = pass(out, clear: true, clipPipe) else {
                    clippedAway.insert(l.id)
                    continue
                }
                let at = inkOrigin(l.id, k), base = inkOrigin(b, bk)
                var L = CarnetLayerInkUniforms()
                L.rect = SIMD4<Float>(0, 0, Float(tex.width), Float(tex.height))
                L.color = SIMD4<Float>(Float(base.x), Float(base.y), l.id == openClipLayer ? 0.3 : 0, 0)
                L.target = SIMD2<Float>(Float(tex.width), Float(tex.height))
                L.unused = SIMD2<Float>(Float(at.x), Float(at.y))
                ce.setVertexBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
                ce.setFragmentBytes(&L, length: MemoryLayout<CarnetLayerInkUniforms>.stride, index: 0)
                ce.setFragmentTexture(tex, index: 0)
                ce.setFragmentTexture(btex, index: 1)
                ce.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                ce.endEncoding()
                clippedInks[l.id] = (out, at)
            }
        }
        for (t, list) in [(under, runs.under), (over, runs.over)] {
            var e = pass(t, clear: true, tint)
            for run in list where run.opacity > 0 {
                let inks: [(texture: MTLTexture, origin: SIMD2<Int>, opacity: Float)] = run.layers.compactMap { l in
                    guard l.opacity > 0, !clippedAway.contains(l.id) else { return nil }
                    if masks.contains(l.id) && l.id != openMask { return nil }
                    if let c = clippedInks[l.id] { return (c.texture, c.origin, l.opacity) }
                    guard let k = layerInks[l.id], let tex = shownInk(l.id) else { return nil }
                    return (tex, inkOrigin(l.id, k), l.id == openMask ? l.opacity * 0.3 : l.opacity)
                }
                if inks.count == 1, let one = inks.first, let e = e {
                    draw(e, one.texture, at: one.origin, color: run.color, opacity: run.opacity * one.opacity)
                    continue
                }
                guard inks.count > 1, let g = target(layerGather, .r8Unorm) else { continue }
                layerGather = g
                e?.endEncoding()
                if let ge = pass(g, clear: true, gather) {
                    for k in inks {
                        draw(ge, k.texture, at: k.origin, color: SIMD3<Float>(1, 1, 1), opacity: k.opacity)
                    }
                    ge.endEncoding()
                }
                e = pass(t, clear: false, tint)
                guard let next = e else { continue }
                // The group's gathered ink, over where its layers lie.
                var bx0 = w, by0 = h, bx1 = 0, by1 = 0
                for k in inks {
                    bx0 = min(bx0, k.origin.x); by0 = min(by0, k.origin.y)
                    bx1 = max(bx1, k.origin.x + k.texture.width); by1 = max(by1, k.origin.y + k.texture.height)
                }
                bx0 = max(bx0, 0); by0 = max(by0, 0); bx1 = min(bx1, w); by1 = min(by1, h)
                guard bx1 > bx0, by1 > by0 else { continue }
                next.setScissorRect(MTLScissorRect(x: bx0, y: by0, width: bx1 - bx0, height: by1 - by0))
                draw(next, g, at: SIMD2<Int>(0, 0), color: run.color, opacity: run.opacity)
                next.setScissorRect(MTLScissorRect(x: 0, y: 0, width: w, height: h))
            }
            e?.endEncoding()
        }
    }

    /// A kept layer's ink as it is shown: through its levels and threshold
    /// if it has any (once encodeLayerRuns has made that copy).
    private func shownInk(_ id: UUID) -> MTLTexture? {
        guard let t = layerInks[id]?.texture else { return nil }
        if let toned = tonedInks[id], toned.from === t { return toned.texture }
        return t
    }

    /// The open layer's levels and threshold, as k_composite and
    /// f_display take them.
    private var openTone: [Float] { layerTones[document.id] ?? Self.noTone }

    /// The layered scrap's other layers, when they fit the canvas.
    private var shownLayers: (under: MTLTexture, over: MTLTexture)? {
        guard let u = layersUnder, let o = layersOver, canvasWidth > 0,
              u.width == canvasWidth, u.height == canvasHeight, o.width == canvasWidth, o.height == canvasHeight else {
            return nil
        }
        return (u, o)
    }

    /// k_composite's layer textures: the other layers, or a stand-in it
    /// never reads (its flags say whether it does); and the open layer's
    /// tone.
    private func bindLayers(_ enc: MTLComputeCommandEncoder, _ layers: (under: MTLTexture, over: MTLTexture)?) {
        enc.setTexture(layers?.under ?? untorn, index: Int(TEX_LAYERS_UNDER))
        enc.setTexture(layers?.over ?? untorn, index: Int(TEX_LAYERS_OVER))
        // The clipping layer's ink, when the open layer is clipped (see
        // clipOpenLayer); else a stand-in it never reads.
        let clip = openClipBase.flatMap { shownInk($0) }
        enc.setTexture(clip ?? untorn, index: Int(TEX_LAYER_CLIP))
        let tone = openTone
        enc.setBytes(tone, length: tone.count * MemoryLayout<Float>.stride, index: Int(BUF_TONE))
    }

    /// k_composite's clip of the open layer, when a clipping layer clips
    /// it and that layer's ink is kept: all of it shows where that layer
    /// has ink, `outside` of it elsewhere.
    private func clipOpenLayer(_ u: inout CarnetUniforms, outside: Float) {
        guard let b = openClipBase, let k = layerInks[b] else { return }
        u.layerClipParams = SIMD4<Float>(1, outside, 0, 0)
        if let t = k.texture {
            let o = k.origin &+ (layerShifts[b] ?? SIMD2<Int>(0, 0))
            u.layerClipRect = SIMD4<Float>(Float(o.x), Float(o.y), Float(o.x + t.width), Float(o.y + t.height))
        } else {
            u.layerClipRect = .zero
        }
    }

    func clear() {
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        cancelPiece()
        dropGuide()
        document.clear()
        documentEpoch = wallClock()
        enqueue(.clear)
    }

    // MARK: - Pattern layers

    /// The open layer's pattern changes (`current`: its tile where it
    /// stands now, after the moves; nil: none). Its strokes are redrawn
    /// with it, so they repeat as it now does.
    func setPattern(_ current: PatternRepeat?) {
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        commitPiece()
        var base = current
        if var b = base {
            let shift = document.patternShift
            b.tile.x -= shift.x
            b.tile.y -= shift.y
            base = b
        }
        patternPreview = nil
        patternSlide = .zero
        guard base != document.pattern else { updateTiling(); return }
        document.pattern = base
        document.modified = Date()
        keepViewOnLoad = true
        load(document)
    }

    /// While the tile's frame is dragged: the pattern shows as `current`
    /// would make it (nil: as it is), without redrawing. `slide`: the
    /// frame is dragged whole with its design, which shows moved with it
    /// by that much (canvas pixels).
    func previewPattern(_ current: PatternRepeat?, slide: SIMD2<Float> = .zero) {
        patternPreview = current
        let next = current == nil ? SIMD2<Float>(0, 0) : slide
        if next != patternSlide { patternSlide = next; needsFullComposite = true }
        updateTiling()
        needsPresent = true
    }

    /// The tile's frame was dragged whole by `d` (canvas pixels, keeping
    /// it on the canvas): its design moves with it, as the move tool
    /// moves the layer (recorded, so Undo puts it back).
    func slidePattern(by d: SIMD2<Float>) {
        guard replay == nil, canvasWidth > 0, piece == nil, moveShift == nil else {
            previewPattern(nil)
            return
        }
        if strokes.isActive { strokeEnded(nil) }
        // The preview gives way in the refresh that makes the move.
        patternPreview = nil
        patternSlide = .zero
        let step = d.rounded(.toNearestOrAwayFromZero)
        guard step.x != 0 || step.y != 0 else {
            updateTiling()
            needsFullComposite = true
            needsPresent = true
            return
        }
        document.recordMove(step / document.scale, time: documentTime(wallClock()))
        enqueue(.move(SIMD2<Int>(Int(step.x), Int(step.y))))
    }

    /// `force`: tell onPatternChanged even if it is the same (another
    /// layer opened).
    private func updateTiling(force: Bool = false) {
        var next: PatternTiling?
        if canvasWidth > 0, let p = patternPreview ?? pattern {
            next = PatternTiling(p, scale: document.scale, shift: patternPreview == nil ? patternShift : SIMD2(0, 0),
                                 canvas: SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)))
        }
        if next != tiling || force {
            tiling = next
            needsFullComposite = true
            if let tell = onPatternChanged {
                if Thread.isMainThread { tell() } else { DispatchQueue.main.async(execute: tell) }
            }
        }
    }

    /// Where a change to the tiles in `tiles` shows besides: on every copy
    /// of the tile (each tile index once, not those already in `seen`).
    private func patternCopies(of tiles: [Int], seen: inout TileSet) -> [Int] {
        guard let t = tiling, !tiles.isEmpty else { return [] }
        let side = Float(grid.side)
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for i in tiles {
            let x = Float(i % grid.columns) * side, y = Float(i / grid.columns) * side
            lo = pointwiseMin(lo, SIMD2(x, y))
            hi = pointwiseMax(hi, SIMD2(x + side, y + side))
        }
        var out: [Int] = []
        let size = SIMD2<Float>(Float(canvasWidth), Float(canvasHeight))
        for r in t.copies(of: SIMD4(lo.x, lo.y, hi.x, hi.y), size: size) {
            let rect = PixelRect(x0: Int(r.x.rounded(.down)), y0: Int(r.y.rounded(.down)),
                                 x1: Int(r.z.rounded(.up)), y1: Int(r.w.rounded(.up)))
            grid.forEachTile(rect) { i in
                if !seen.contains(i) {
                    seen.insert(i)
                    out.append(i)
                }
            }
        }
        return out
    }

    /// Renders the canvas once the edits before this call have run. JPEG
    /// includes the paper; `transparent` gives a PNG of the marks alone.
    /// `completion` runs on the main queue.
    func export(transparent: Bool, completion: @escaping (Data?) -> Void) {
        enqueue(.export(transparent: transparent, completion: completion))
    }

    /// The open layer's ink once the edits before this call have run: how
    /// much of each canvas pixel it covers (0...255, rows top down), as
    /// its transparent export has it, and the canvas's width and height.
    /// `completion` runs on the main queue (nil if it could not be read).
    func readCoverage(completion: @escaping ([UInt8]?, Int, Int) -> Void) {
        enqueue(.coverage(completion: completion))
    }

    /// Floodfill's Fill: lays `mask` (how much of each pixel to cover,
    /// 0...255, `width` x `height` canvas pixels, its top left at canvas
    /// pixel `origin`) as flat, dry ink. It is kept as the press of a
    /// stamp whose face is the mask (CARNET_STAMP_FILL), so Undo takes it
    /// back in one step and a redraw lays it again. Main thread.
    @discardableResult
    func fill(mask: [UInt8], width: Int, height: Int, origin: SIMD2<Int>) -> Bool {
        guard replay == nil, width > 0, height > 0, mask.count >= width * height,
              let face = Self.fillFace(mask, width: width, height: height) else { return false }
        let k = document.scale
        let side = Float(face.width)
        let center = (SIMD2<Float>(Float(origin.x), Float(origin.y)) + side / 2) / k
        printStamp(StampPrint(face: face, center: center, side: side / k, rotation: 0,
                              color: SIMD3<Float>(0, 0, 0), ink: CARNET_STAMP_FILL, seed: 0.5))
        return true
    }

    /// A Fill's mask as a stamp's face: a square PNG (stamps are square),
    /// black where it fills, white elsewhere, the mask at its top left.
    private static func fillFace(_ mask: [UInt8], width: Int, height: Int) -> PlacedImage? {
        let side = max(width, height)
        var gray = [UInt8](repeating: 255, count: side * side)
        for y in 0..<height {
            let row = y * width, out = y * side
            for x in 0..<width { gray[out + x] = 255 - mask[row + x] }
        }
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return PlacedImage(data: [UInt8](data as Data), width: side, height: side)
    }

    /// A small picture of the canvas as it is shown, at most `maxSide`
    /// pixels on its long edge: BGRA bytes (sRGB, opaque), its width and
    /// height. A stroke in progress carries on. `completion` runs on the
    /// main queue.
    func thumbnail(maxSide: Int, completion: @escaping (Data?, Int, Int) -> Void) {
        edits.append(.thumbnail(maxSide: maxSide, completion: completion))
    }

    /// A piece of the current paper alone (no marks), as it shows on the
    /// canvas: `width` x `height` canvas pixels from its top left corner,
    /// less where the canvas is smaller. `completion` runs on the main
    /// queue (nil before there is a canvas).
    func paperSwatch(width: Int, height: Int, completion: @escaping (CGImage?) -> Void) {
        edits.append(.paperSwatch(width: width, height: height, completion: completion))
        needsPresent = true
    }

    /// How long a typical ink stroke stays wet, in seconds (nil: the
    /// paper's natural drying). Applies from now on, and in replays.
    func setDryTime(_ seconds: Float?) {
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        document.recordDryTime(seconds, time: documentTime(wallClock()))
        enqueue(.dryTime(seconds))
    }

    func dryAll() {
        guard replay == nil, piece == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        document.recordDry(time: documentTime(wallClock()))
        enqueue(.dry)
    }

    // MARK: - Eyedropper

    /// The color shown at a view point, as sRGB 0...1, averaged over a
    /// small disc about a view point across; nil off the canvas. Read from
    /// the picture as last shown. `completion` runs on the main queue.
    func pickColor(atViewPoint p: CGPoint, scale: CGFloat, completion: @escaping (SIMD3<Float>?) -> Void) {
        let c = canvasPoint(fromViewPoint: p, scale: scale)
        guard canvasWidth > 0, c.x >= 0, c.y >= 0, c.x < Float(canvasWidth), c.y < Float(canvasHeight) else {
            completion(nil)
            return
        }
        let m = displayMapping()
        let r = min(max(Int((Float(scale) / max(m.scale, 1e-3)).rounded()), 1), 24)
        edits.append(.pick(center: SIMD2<Int>(Int(c.x), Int(c.y)), radius: r, completion: completion))
    }

    /// The eyedropper's magnifier: the canvas as shown around view point
    /// `p`, `zoom` times larger, as a picture `diameter` view points across
    /// (canvas pixels, at most 160 of them across; `magnifierGutter` past the
    /// canvas).
    func magnified(atViewPoint p: CGPoint, scale: CGFloat, diameter: CGFloat, zoom: CGFloat,
                   completion: @escaping (CGImage?) -> Void) {
        let c = canvasPoint(fromViewPoint: p, scale: scale)
        guard canvasWidth > 0, c.x.isFinite, c.y.isFinite else {
            completion(nil)
            return
        }
        let m = displayMapping()
        let across = Float(diameter * scale / max(zoom, 1)) / max(m.scale, 1e-3)
        let side = min(max(Int(across.rounded()), 6), 160)
        let origin = SIMD2<Int>(Int((c.x - Float(side) / 2).rounded(.down)), Int((c.y - Float(side) / 2).rounded(.down)))
        edits.append(.region(origin: origin, side: side, completion: completion))
        needsPresent = true
    }

    private func encodeRegion(_ cb: MTLCommandBuffer, origin: SIMD2<Int>, side: Int,
                              completion: @escaping (CGImage?) -> Void) {
        let x0 = max(origin.x, 0), y0 = max(origin.y, 0)
        let x1 = min(origin.x + side, canvasWidth), y1 = min(origin.y + side, canvasHeight)
        let rowBytes = 1024   // 160 pixels at most
        guard side > 0, side * 4 <= rowBytes, let image = display else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let w = x1 - x0, h = y1 - y0
        var pixels: MTLBuffer?
        if w > 0, h > 0, let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
           let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: image, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x0, y: y0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
            blit.endEncoding()
            pixels = buffer
        }
        let past = (magnifierGutter.clamped(lowerBound: .zero, upperBound: .one) * 255).rounded(.toNearestOrAwayFromZero)
        let edge = (UInt8(past.x), UInt8(past.y), UInt8(past.z))
        cb.addCompletedHandler { _ in
            // The gutter's color past the canvas; the canvas opaque.
            var out = [UInt8](repeating: 0, count: side * side * 4)
            for i in stride(from: 0, to: out.count, by: 4) {
                out[i] = edge.0; out[i + 1] = edge.1; out[i + 2] = edge.2; out[i + 3] = 255
            }
            if let px = pixels?.contents().assumingMemoryBound(to: UInt8.self) {
                for j in 0..<h {
                    for i in 0..<w {
                        let o = j * rowBytes + i * 4
                        let d = ((y0 - origin.y + j) * side + (x0 - origin.x + i)) * 4
                        out[d] = px[o]; out[d + 1] = px[o + 1]; out[d + 2] = px[o + 2]; out[d + 3] = 255
                    }
                }
            }
            var picture: CGImage?
            if let space = CGColorSpace(name: CGColorSpace.sRGB),
               let provider = CGDataProvider(data: Data(out) as CFData) {
                picture = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            }
            DispatchQueue.main.async { completion(picture) }
        }
    }

    // MARK: - Move tool

    /// True while the move tool drags the marks.
    var isMoving: Bool { moveShift != nil }

    /// A drag with the move tool starts: the marks slide over the paper in
    /// the view until it ends. `group`: every layer that moves, the open
    /// one among them if it does (none: the open one alone).
    func beginMove(with group: Set<UUID> = []) {
        guard replay == nil, canvasWidth > 0, moveShift == nil, piece == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        moveShift = SIMD2<Float>(0, 0)
        moveGroup = group
        edits.append(.moveBegin)
    }

    /// The drag so far, in view points.
    func updateMove(viewTranslation t: CGPoint, scale: CGFloat) {
        guard moveShift != nil else { return }
        let d = moveDelta(t, scale: scale)
        // The layers that go along are laid again where they are now.
        if !moveGroup.isEmpty && d != moveShift { layerRunsChanged = true }
        moveShift = d
        needsPresent = true
    }

    /// The drag ends: everything wet dries (as Dry) and the marks move by
    /// whole canvas pixels. What goes past the edge is cut off; Undo
    /// brings it back.
    func endMove(viewTranslation t: CGPoint, scale: CGFloat) {
        guard moveShift != nil else { return }
        var d = moveDelta(t, scale: scale)
        // A pattern slides by any whole step of its repeat less and looks
        // the same; its tile is kept on the canvas.
        if let p = tiling { d = p.reduced(d, size: SIMD2<Float>(Float(canvasWidth), Float(canvasHeight))) }
        guard d.x != 0 || d.y != 0 else { cancelMove(); return }
        moveShift = d
        document.recordMove(d / document.scale, time: documentTime(wallClock()))
        enqueue(.move(SIMD2<Int>(Int(d.x), Int(d.y))))
    }

    /// The drag of a color group ends. The open layer's drawing moves as
    /// in endMove if `drawing` (an undo step of its own); the others are
    /// the caller's to move, before the next refresh. Gives how far they
    /// went (whole canvas pixels), and whether the drawing took a step.
    func endGroupMove(viewTranslation t: CGPoint, scale: CGFloat, drawing: Bool) -> (by: SIMD2<Float>, drawn: Bool) {
        guard moveShift != nil else { return (.zero, false) }
        let d = moveDelta(t, scale: scale)
        moveGroup = []
        layerRunsChanged = true
        let step = drawing ? document.slide(by: d, time: documentTime(wallClock())) : .zero
        guard step != .zero else {
            cancelMove()
            return (d, false)
        }
        moveShift = step
        enqueue(.move(SIMD2<Int>(Int(step.x), Int(step.y))))
        return (d, true)
    }

    /// The open layer's drawing goes `d` canvas pixels with its color
    /// group, undone or redone as a whole by the caller: no step here, and
    /// none from before it is left to undo.
    func slideDrawing(by d: SIMD2<Float>) {
        guard replay == nil, canvasWidth > 0, moveShift == nil, piece == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        let step = document.slide(by: d, time: documentTime(wallClock()))
        guard step != .zero else { return }
        document.clearUndo()
        enqueue(.move(SIMD2<Int>(Int(step.x), Int(step.y))))
        edits.append(.forgetUndo)
    }

    func cancelMove() {
        guard moveShift != nil else { return }
        edits.append(.moveCancel)
    }

    private func moveDelta(_ t: CGPoint, scale: CGFloat) -> SIMD2<Float> {
        let m = displayMapping()
        let d = canvasDirection(fromViewVector: SIMD2<Float>(Float(t.x), Float(t.y)) * Float(scale))
        return (d / max(m.scale, 1e-3)).rounded(.toNearestOrAwayFromZero)
    }

    private func endMovePreview() {
        moveShift = nil
        movePaper = nil
        moveMarks = nil
        if !moveGroup.isEmpty {
            moveGroup = []
            layerRunsChanged = true
        }
        needsPresent = true
    }

    // MARK: - Pieces (the scissors, pasted images)

    /// Where a floating piece sits: its centre in canvas pixels, canvas
    /// pixels per piece pixel, and its turn in radians (clockwise on screen).
    struct PiecePose: Equatable {
        var center: SIMD2<Float>
        var scale: Float
        var rotation: Float
        /// Mirrored left to right on its own axes, before it is scaled and
        /// turned (a flip; see flipPiece).
        var mirrored = false

        /// A point on the piece's axes (piece pixels from its middle) on
        /// the canvas.
        func apply(_ q: SIMD2<Float>) -> SIMD2<Float> {
            center + linear(q)
        }

        /// The same without the move: a step on the piece's axes as a step
        /// on the canvas.
        func linear(_ q: SIMD2<Float>) -> SIMD2<Float> {
            let x = mirrored ? -q.x : q.x
            let c = cos(rotation) * scale, s = sin(rotation) * scale
            return SIMD2(c * x - s * q.y, s * x + c * q.y)
        }

        /// A step on the canvas as a step on the piece's axes (its pixels).
        func local(_ v: SIMD2<Float>) -> SIMD2<Float> {
            let c = cos(rotation), s = sin(rotation)
            var l = SIMD2<Float>(c * v.x + s * v.y, -s * v.x + c * v.y) / max(scale, 1e-4)
            if mirrored { l.x = -l.x }
            return l
        }
    }

    /// Marks cut out with the scissors, or a pasted image, floating over
    /// the canvas while they are moved, turned and scaled. The canvas does
    /// not change until the piece is placed (a lift has already taken its
    /// marks off the canvas; Cancel puts them back).
    final class Piece {
        enum Source {
            case lift(outline: [SIMD2<Float>])   // canvas pixels
            case image(PlacedImage)
        }
        let source: Source
        let base: MTLTexture
        let surf: MTLTexture?, stain: MTLTexture?, lead: MTLTexture?   // nil for an image
        /// Wet paint lifted with the marks, still workable (nil for an image).
        let oil: MTLTexture?
        let mask: MTLTexture?                  // a lift's outline, antialiased
        let size: SIMD2<Float>                 // piece pixels
        let origin: SIMD2<Int>                 // a lift: canvas pixel of piece pixel (0, 0)
        let start: PiecePose
        var pose: PiecePose
        /// Shown and movable (a lift: once it turned out to hold marks, or
        /// kept empty, see `empty`).
        var ready = false
        /// A lift that found nothing, kept as a selection to fill: its
        /// outline alone, not moved, copied, cut, torn or placed (placing
        /// it drops it, as Cancel does).
        var empty = false
        // Set on the render side when the piece is lifted.
        var soluble = false
        /// It may carry wet paint (tiles under it were wet when it was lifted).
        var oily = false
        /// Wet paint stays wet when it is lifted and placed (only the ink
        /// dries). False when redrawing what older versions recorded, which
        /// dried everything first.
        var keepsPaintWet = true
        var evictedUndo = false
        var unsaved = false
        /// Copy was pressed: the lifted marks are back where they were and
        /// this is a copy of them.
        var copied = false
        /// What tearing has left of the piece (r8, per piece pixel; 1: all
        /// of it, torn by k_tear); nil until it is first torn. Only where
        /// the piece is placed: Copy's original and Cancel put the marks
        /// back whole.
        var tear: MTLTexture?
        /// The pulls of the tear tool so far, in tear units: piece pixel q
        /// is at tear point (q + origin) / tearUnit (a lift: the outline's
        /// reference pixels; an image: its pixels).
        var tears: [TearStroke] = []
        var tearUnit: Float = 1
        var tearOrigin: SIMD2<Float> { SIMD2<Float>(Float(origin.x), Float(origin.y)) }

        var isImage: Bool { if case .image = source { return true } else { return false } }
        /// Held as the guide, or taken from it to be moved (Edit Guide).
        var isGuide = false
        /// A picture layer (see PictureLayers) floated to be moved, turned
        /// or scaled: never placed on the canvas (the app keeps where it
        /// was left), never cropped, torn or repeated.
        var isLayer = false
        /// Its color change and repeats (the transform tools): shown while
        /// it floats and applied where it is placed.
        var style = PieceStyle()
        /// Cropped by the frame's side handles: the piece pixels kept (x0,
        /// y0, x1, y1, whole pixels), nil for all of it. Where it is placed
        /// the rest is not: cut marks outside it stay where they were, an
        /// image's edges are dropped. Built into `tear`.
        var crop: SIMD4<Float>?
        /// The box the cropped piece is recorded as (an image: the crop; a
        /// lift: the box round its outline cut by the crop, a pixel more
        /// each way, as makeLiftPiece makes it); nil uncropped. The frame,
        /// and the copies' spacing, follow it.
        var cropBox: SIMD4<Float>?
        /// The frame where a side handle drew it out past the piece (piece
        /// pixels; empty there), nil when it reaches no further than the
        /// piece. The copies' spacing follows it; what is recorded is the
        /// piece within it (see recordedGrid).
        var frame: SIMD4<Float>?
        /// What is kept of the piece: its crop box, or all of it.
        var contentBox: SIMD4<Float> { cropBox ?? SIMD4<Float>(0, 0, size.x, size.y) }
        var box: SIMD4<Float> { frame ?? contentBox }
        /// The frame's width and height (piece pixels): the copies' tile.
        var tileSize: SIMD2<Float> { SIMD2<Float>(box.z - box.x, box.w - box.y) }
        /// The frame's middle from the piece's (piece pixels, on its axes).
        var boxShift: SIMD2<Float> { SIMD2<Float>((box.x + box.z) * 0.5, (box.y + box.w) * 0.5) - size * 0.5 }
        /// The kept part's middle from the piece's (piece pixels, on its axes).
        var contentShift: SIMD2<Float> {
            let b = contentBox
            return SIMD2<Float>((b.x + b.z) * 0.5, (b.y + b.w) * 0.5) - size * 0.5
        }
        /// Its repeats as recorded: the piece is recorded as the kept part,
        /// so a grid spaced by a frame drawn out past it is rescaled to
        /// put every copy where it shows.
        /// Copies turned or sized at random turn about the frame's middle,
        /// so the recorded grid says where that is from the kept part's.
        var recordedStyle: PieceStyle {
            guard var g = style.grid else { return style }
            let b = contentBox
            let kept = SIMD2<Float>(b.z - b.x, b.w - b.y)
            if frame != nil { g = g.rescaled(from: tileSize, to: kept) }
            if g.rotates || g.scales, kept.x > 0, kept.y > 0 {
                g.pivot = (copyPivot(g) - SIMD2<Float>((b.x + b.z) * 0.5, (b.y + b.w) * 0.5)) / kept
            }
            var out = style
            out.grid = g
            return out
        }
        /// Where copies of grid `g` turn and size about (piece pixels): the
        /// frame's middle, or where the grid puts it from there.
        func copyPivot(_ g: PieceGrid? = nil) -> SIMD2<Float> {
            let b = box
            let pivot = (g ?? style.grid)?.pivot ?? .zero
            return SIMD2<Float>((b.x + b.z) * 0.5, (b.y + b.w) * 0.5) + pivot * size
        }
        /// The grid its copies' offsets were last worked out for, and them.
        private var warpGrid: PieceGrid?
        private var warpSize: SIMD2<Float>?
        private var warpOffsets: [SIMD2<Float>]?

        /// Each copy's offset off its grid (piece pixels, row by row), nil
        /// when none is off it. Worked out again only when the grid (or
        /// the crop) changes.
        func copyWarp() -> [SIMD2<Float>]? {
            guard let g = style.grid, g.count > 1 else { return nil }
            if warpGrid != g || warpSize != tileSize {
                warpGrid = g
                warpSize = tileSize
                warpOffsets = g.warpOffsets(size: tileSize)
            }
            return warpOffsets
        }

        /// Where each copy lies (piece pixels from the piece, on its axes),
        /// row by row; just the piece when it has no copies.
        func copyPositions() -> [(column: Int, row: Int, at: SIMD2<Float>)] {
            guard let g = style.grid, g.count > 1 else { return [(0, 0, .zero)] }
            let warp = copyWarp()
            var out: [(column: Int, row: Int, at: SIMD2<Float>)] = []
            var k = 0
            for j in g.rows {
                for i in g.columns {
                    out.append((i, j, g.latticePosition(column: i, row: j, size: tileSize) + (warp?[k] ?? .zero)))
                    k += 1
                }
            }
            return out
        }
        /// What Undo goes back to while it floats, oldest first.
        var history: [PieceState] = []
        /// States Undo went back from, newest last, with the pulls torn
        /// then (Redo goes forward to them); a new change clears them.
        var future: [(state: PieceState, tears: [TearStroke])] = []

        init(source: Source, base: MTLTexture, surf: MTLTexture?, stain: MTLTexture?, lead: MTLTexture?,
             oil: MTLTexture?, mask: MTLTexture?, size: SIMD2<Float>, origin: SIMD2<Int>, pose: PiecePose) {
            self.source = source
            self.base = base
            self.surf = surf
            self.stain = stain
            self.lead = lead
            self.oil = oil
            self.mask = mask
            self.size = size
            self.origin = origin
            self.start = pose
            self.pose = pose
        }
    }

    /// A floating piece as Undo restores it: where it sat, how many of its
    /// tears it had, and its color and repeats.
    struct PieceState: Equatable {
        var pose: PiecePose
        var tears: Int
        var style: PieceStyle
        var crop: SIMD4<Float>?
        var cropBox: SIMD4<Float>?
        var frame: SIMD4<Float>?
    }

    private var piece: Piece?
    // A 1 x 1 piece pixel of nothing: stands in for an image's missing layers.
    private var emptyPiece: MTLTexture?

    /// A piece floats over the canvas, waiting to be placed.
    var isPlacing: Bool { piece != nil }
    /// The floating piece was placed or dropped, by the UI or because the
    /// canvas changed under it (another document, Clear). Main thread.
    var onPieceDone: (() -> Void)?
    /// The floating piece is ready to be moved (a lift found marks).
    var pieceIsReady: Bool { piece?.ready ?? false }
    /// The floating piece is cut out (not a pasted image), so it can be
    /// copied or removed.
    var pieceIsCut: Bool { piece.map { !$0.isImage } ?? false }
    /// The floating piece is a selection that holds nothing (yet): only
    /// Fill (or Cancel) can be used on it.
    var pieceIsEmpty: Bool { piece?.empty ?? false }
    /// Copy was used on the floating piece.
    var pieceIsCopied: Bool { piece?.copied ?? false }
    /// The floating piece is the guide, taken up to be moved (Edit Guide).
    var pieceIsGuide: Bool { piece?.isGuide ?? false }

    // MARK: Guides

    /// A pasted image or cut marks held over the canvas to work from: shown
    /// (tinted, at an opacity) but not part of the drawing, which goes on
    /// under it as usual, until it is released (placed on the page as an
    /// image where it is) or deleted (dropped, nothing placed). Cut marks
    /// become a picture of themselves for it and come off the page (after
    /// Copy, the copy does and the original stays). One at a time. Not
    /// saved with the drawing: the app keeps it beside the drawing while it
    /// is away (keptGuide, restoreGuide).
    private var guide: Piece? {
        didSet { needsPresent = true; onGuideChanged?() }
    }
    var hasGuide: Bool { guide != nil }
    /// A guide was made, taken up or released (main thread).
    var onGuideChanged: (() -> Void)?
    /// The guide's tint (sRGB 0...1; nil: its own colors).
    var guideTint: SIMD3<Float>? = Renderer.defaultGuideTint { didSet { needsPresent = true } }
    /// How strongly the guide shows (0...1).
    var guideOpacity: Float = Renderer.defaultGuideOpacity { didSet { needsPresent = true } }
    /// A new guide starts light blue (the hue strip's sky blue) at 25%.
    static let defaultGuideTint = SIMD3<Float>(0, 0.64, 1)
    static let defaultGuideOpacity: Float = 0.25

    /// The guide's corners in view points, clockwise from its top left.
    func guideCorners(scale: CGFloat) -> [CGPoint]? {
        guard let g = guide else { return nil }
        return Renderer.corners(of: g, framed: true).map { viewPoint(fromCanvasPoint: $0, scale: scale) }
    }

    /// Create Guide: the floating piece becomes the guide (a guide already
    /// there is released first). A pasted image is the guide as it is; a
    /// picture of cut marks, as they float (torn, turned, scaled), becomes
    /// the guide and the marks come off the page (one step Undo takes back),
    /// so the guide alone shows them until it is released or deleted. `completion` (main queue)
    /// says whether it was made; the piece is gone then either way but on
    /// failure.
    func makeGuide(completion: @escaping (Bool) -> Void) {
        guard let p = piece, p.ready, !p.empty else { completion(false); return }
        tearEnded()
        tearing = nil
        if !p.isGuide {
            // A new guide (not one taken up with Edit Guide): the defaults.
            guideTint = Renderer.defaultGuideTint
            guideOpacity = Renderer.defaultGuideOpacity
        }
        if p.isImage {
            releaseGuide()
            // A guide shows the image as it is: no color change or repeats.
            p.style = PieceStyle()
            p.history = []
            p.isGuide = true
            piece = nil
            guide = p
            completion(true)
            return
        }
        edits.append(.pieceRaster(p, completion: { [weak self, weak p] picture in
            guard let self = self, let p = p, self.piece === p, let cg = picture,
                  let placed = Renderer.placedImage(cg, maxSide: max(cg.width, cg.height)),
                  let made = self.makeImagePiece(placed) else {
                completion(false)
                return
            }
            let g = made.piece
            g.pose = p.pose
            g.ready = true
            g.isGuide = true
            self.edits.append(.pieceImage(g, image: made.texture))
            // The marks come off the page, as Remove takes them (after
            // Copy, the copy goes and the original stays).
            self.takeOff(p)
            self.releaseGuide()
            self.guide = g
            completion(true)
        }))
        needsPresent = true
    }

    /// Edit Guide: the guide floats again as a piece, to be moved, turned,
    /// scaled or torn; Create Guide holds it again, Place releases it and
    /// Cancel drops it. False when something else is under way.
    @discardableResult
    func editGuide() -> Bool {
        guard let g = guide, piece == nil, replay == nil, moveShift == nil else { return false }
        if strokes.isActive { strokeEnded(nil) }
        guide = nil
        piece = g
        return true
    }

    /// Release Guide: the guide is placed on the page where it is, as an
    /// image (one step Undo takes back): cut marks made into a guide go
    /// back on the page there. It is a guide no more.
    func releaseGuide() {
        guard let g = guide else { return }
        if strokes.isActive { strokeEnded(nil) }
        guide = nil
        guard case .image(let image) = g.source else { return }
        let k = document.scale
        document.recordImage(image, at: Placement(center: g.pose.center / k, scale: g.pose.scale / k,
                                                  rotation: g.pose.rotation, style: g.style,
                                                  mirrored: g.pose.mirrored),
                             tears: g.tears, time: documentTime(wallClock()))
        edits.append(.place(g, at: g.pose, torn: true))
        needsPresent = true
    }

    /// Release Guide for the guide taken up to be moved: as releaseGuide.
    func releaseFloatingGuide() {
        guard let p = piece, p.isGuide else { return }
        commitPiece()
    }

    /// Delete Guide: the guide goes and nothing is placed (cut marks made
    /// into it stay off the page; Undo can bring them back).
    func dropGuide() {
        guide = nil
    }

    /// The guide (or the guide taken up to be moved), as the app keeps it
    /// beside its drawing while it is away: its picture, where it lies
    /// (canvas pixels), its tint and opacity. Tears made on it after it
    /// became a guide are not kept.
    struct KeptGuide: Codable {
        var data: Data
        var width: Int
        var height: Int
        var center: [Float]
        var scale: Float
        var rotation: Float
        var mirrored: Bool
        var tint: [Float]?
        var opacity: Float
    }

    func keptGuide() -> KeptGuide? {
        guard let g = guide ?? piece.flatMap({ $0.isGuide ? $0 : nil }), case .image(let image) = g.source else {
            return nil
        }
        return KeptGuide(data: Data(image.data), width: image.width, height: image.height,
                         center: [g.pose.center.x, g.pose.center.y], scale: g.pose.scale, rotation: g.pose.rotation,
                         mirrored: g.pose.mirrored, tint: guideTint.map { [$0.x, $0.y, $0.z] },
                         opacity: guideOpacity)
    }

    /// Holds a kept guide over the drawing again (after a load: it follows
    /// it). False when one is held or a piece floats already.
    @discardableResult
    func restoreGuide(_ k: KeptGuide) -> Bool {
        guard guide == nil, piece == nil, k.center.count == 2, k.width > 0, k.height > 0,
              let made = makeImagePiece(PlacedImage(data: [UInt8](k.data), width: k.width, height: k.height)) else {
            return false
        }
        let g = made.piece
        g.pose = PiecePose(center: SIMD2<Float>(k.center[0], k.center[1]), scale: max(k.scale, 1e-4),
                           rotation: k.rotation, mirrored: k.mirrored)
        g.isGuide = true
        edits.append(.pieceImage(g, image: made.texture))
        guideTint = k.tint.flatMap { $0.count == 3 ? SIMD3<Float>($0[0], $0[1], $0[2]) : nil }
        guideOpacity = min(max(k.opacity, 0.05), 1)
        guide = g
        return true
    }

    private func encodePieceRaster(_ cb: MTLCommandBuffer, piece p: Piece, completion: @escaping (CGImage?) -> Void) {
        let w = Int(p.size.x), h = Int(p.size.y)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: max(w, 1), height: max(h, 1),
                                                         mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        #if os(macOS)
        d.storageMode = .managed
        #else
        d.storageMode = .shared
        #endif
        guard w > 0, h > 0, !p.isImage, let target = device.makeTexture(descriptor: d),
              let enc = cb.makeComputeCommandEncoder() else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        bindPiece(enc, p, styled: true)
        enc.setTexture(p.tear ?? untorn, index: Int(TEX_PIECE_TEAR))
        enc.setTexture(target, index: Int(TEX_PIECE_IMAGE))
        dispatchRect(enc, "k_pieceRaster", width: w, height: h)
        enc.endEncoding()
        #if os(macOS)
        if let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        #endif
        cb.addCompletedHandler { _ in
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            bytes.withUnsafeMutableBytes { b in
                target.getBytes(b.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
            var picture: CGImage?
            if let space = CGColorSpace(name: CGColorSpace.sRGB),
               let provider = CGDataProvider(data: Data(bytes) as CFData) {
                picture = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            DispatchQueue.main.async { completion(picture) }
        }
    }

    /// Cuts out the marks inside a closed outline drawn on the view (view
    /// points) and floats them. Everything wet dries first. `completion`
    /// runs on the main queue: false if the outline held no marks (the
    /// canvas is left as it was, wet paint and all), unless `keepsEmpty`.
    func beginLift(viewOutline: [CGPoint], scale: CGFloat, keepsEmpty: Bool = false,
                   completion: @escaping (Bool) -> Void) {
        guard viewOutline.count >= 3 else { completion(false); return }
        beginLift(canvasOutline: viewOutline.map { canvasPoint(fromViewPoint: $0, scale: scale) },
                  keepsEmpty: keepsEmpty, completion: completion)
    }

    /// As beginLift(viewOutline:), the outline in canvas pixels. With
    /// `keepsEmpty`, an outline round nothing stays up as an empty
    /// selection (Piece.empty) and `completion` gets true.
    func beginLift(canvasOutline outline: [SIMD2<Float>], keepsEmpty: Bool = false,
                   completion: @escaping (Bool) -> Void) {
        guard replay == nil, canvasWidth > 0, piece == nil, moveShift == nil, outline.count >= 3 else {
            completion(false)
            return
        }
        if strokes.isActive { strokeEnded(nil) }
        guard let p = makeLiftPiece(outline: outline) else { completion(false); return }
        p.tearUnit = document.scale
        piece = p
        edits.append(.lift(p, completion: { [weak self, weak p] found in
            guard let self = self, let p = p, self.piece === p else { completion(false); return }
            if found || keepsEmpty {
                p.ready = true
                p.empty = !found
            } else {
                self.piece = nil
                self.edits.append(.pieceAbort(p))
            }
            self.needsPresent = true
            completion(found || keepsEmpty)
        }))
    }

    /// Floats a pasted or dropped image over the view, fitted inside it:
    /// centred on `viewPoint` (view points) when given, else on the middle
    /// of what shows of the canvas. False if it cannot be used.
    @discardableResult
    func beginImage(_ image: CGImage, atViewPoint viewPoint: CGPoint? = nil, scale: CGFloat = 1) -> Bool {
        guard replay == nil, canvasWidth > 0, piece == nil, moveShift == nil else { return false }
        if strokes.isActive { strokeEnded(nil) }
        guard let placed = Renderer.placedImage(image, maxSide: min(4096, maxTextureSide,
                                                                    2 * max(canvasWidth, canvasHeight))),
              let made = makeImagePiece(placed) else { return false }
        let p = made.piece
        p.pose = fittedPose(size: p.size, atViewPoint: viewPoint, scale: scale)
        p.pose = clampedPose(p.pose, for: p)
        p.ready = true
        piece = p
        edits.append(.pieceImage(p, image: made.texture))
        needsPresent = true
        return true
    }

    /// Where a picture `size` pixels across first goes: fitted inside what
    /// shows of the canvas (at most its own size), centred on `viewPoint`
    /// (view points) when given, else on the middle of what shows, turned
    /// `rotation` on the canvas. Its scale is canvas pixels per pixel of
    /// the picture.
    func fittedPose(size: SIMD2<Float>, rotation: Float = 0, atViewPoint viewPoint: CGPoint? = nil,
                    scale: CGFloat = 1) -> PiecePose {
        // Nearer on its side than upright: its width and height change over.
        func onSide(_ turn: Float) -> Bool { abs(sin(turn)) > abs(cos(turn)) }
        func swapped(_ v: SIMD2<Float>) -> SIMD2<Float> { SIMD2<Float>(v.y, v.x) }
        // The visible part of the canvas, in canvas pixels (the page's
        // turn taken to the nearest quarter).
        let m = displayMapping()
        let area = fitArea()
        let middle = (unturned(area.origin + area.size * 0.5) - m.offset) / m.scale
        let half = (onSide(viewTurn) ? swapped(area.size) : area.size) * 0.5 / m.scale
        let lo = pointwiseMax(middle - half, SIMD2<Float>(0, 0))
        let hi = pointwiseMin(middle + half, SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)))
        let seen = pointwiseMax(hi - lo, SIMD2<Float>(1, 1))
        let across = onSide(rotation) ? swapped(size) : size
        let fit = min(seen.x / max(across.x, 1), seen.y / max(across.y, 1)) * 0.7
        let center = viewPoint.map { canvasPoint(fromViewPoint: $0, scale: scale) } ?? (lo + hi) * 0.5
        return PiecePose(center: center, scale: min(fit, 1), rotation: rotation)
    }

    /// Floats a picture layer (see PictureLayers) to be moved, turned and
    /// scaled: `image` (its ink) shown `size` canvas pixels across, its
    /// middle at `center`, turned `rotation`. It is never placed: the app
    /// reads where it was left (layerPiecePlacement) and drops it.
    @discardableResult
    func beginLayerPiece(_ image: CGImage, center: SIMD2<Float>, size: SIMD2<Float>, rotation: Float,
                         maxSide: Int = 4096) -> Bool {
        guard replay == nil, canvasWidth > 0, piece == nil, moveShift == nil, size.x > 0, size.y > 0 else { return false }
        if strokes.isActive { strokeEnded(nil) }
        guard let placed = Renderer.placedImage(image, maxSide: min(maxSide, maxTextureSide)),
              let made = makeImagePiece(placed) else { return false }
        let p = made.piece
        p.isLayer = true
        p.pose = PiecePose(center: center, scale: size.x / p.size.x, rotation: rotation)
        p.ready = true
        piece = p
        edits.append(.pieceImage(p, image: made.texture))
        needsPresent = true
        return true
    }

    /// The floating picture layer's picture again from `image`, a picture
    /// of the same thing with more (or fewer) pixels: where it sits, as
    /// large as it shows (its Undo steps kept), so text scaled up in the
    /// frame is sharp. False if it can't be.
    @discardableResult
    func resharpenLayerPiece(_ image: CGImage) -> Bool {
        guard let old = piece, old.ready, old.isLayer, !old.empty, moveShift == nil, old.tears.isEmpty,
              old.crop == nil, old.frame == nil, old.style.isPlain,
              let placed = Renderer.placedImage(image, maxSide: maxTextureSide),
              let made = makeImagePiece(placed) else { return false }
        let p = made.piece
        p.isLayer = true
        // Poses for the new picture: as large on the canvas as for the old.
        let k = old.size.x / max(p.size.x, 1)
        func rescaled(_ s: PieceState) -> PieceState {
            var s = s
            s.pose.scale *= k
            return s
        }
        p.pose = PiecePose(center: old.pose.center, scale: old.pose.scale * k, rotation: old.pose.rotation)
        p.history = old.history.map(rescaled)
        p.future = old.future.map { (rescaled($0.0), $0.1) }
        p.ready = true
        piece = p
        edits.append(.pieceImage(p, image: made.texture))
        needsPresent = true
        return true
    }

    /// The floating picture layer's place: its middle and size in canvas
    /// pixels, and its turn (nil when none floats).
    var layerPiecePlacement: (center: SIMD2<Float>, size: SIMD2<Float>, rotation: Float)? {
        guard let p = piece, p.ready, p.isLayer else { return nil }
        return (p.pose.center, p.size * p.pose.scale, p.pose.rotation)
    }

    /// Merge Down: draws `image` onto the open layer as a pasted picture is
    /// placed (one step Undo takes back), `size` canvas pixels across, its
    /// middle at `center`, turned `rotation`. Kept at up to twice the
    /// canvas's size, so the canvas gets all it can show.
    @discardableResult
    func placePicture(_ image: CGImage, center: SIMD2<Float>, size: SIMD2<Float>, rotation: Float) -> Bool {
        finishPieceIfAny()
        guard beginLayerPiece(image, center: center, size: size, rotation: rotation,
                              maxSide: 2 * max(canvasWidth, canvasHeight)), let p = piece else { return false }
        p.isLayer = false
        commitPiece()
        return true
    }

    /// Drops a floating piece that is not this one's to place.
    private func finishPieceIfAny() {
        if piece != nil { cancelPiece() }
    }

    /// Where the floating piece sits (nil when none floats).
    var piecePose: PiecePose? { piece?.pose }

    /// Moves, turns or scales the floating piece. Its centre stays on the
    /// canvas, and it stays between a few pixels and a few canvases across.
    func setPiecePose(_ pose: PiecePose) {
        guard let p = piece, p.ready, !p.empty else { return }
        p.pose = clampedPose(pose, for: p)
        needsPresent = true
    }

    /// Flips the floating piece as it is seen on the canvas: left to right
    /// (`vertical` false) or top to bottom, about its frame's middle (one
    /// step the piece's Undo takes back). Not for a picture layer, whose
    /// place has no mirror.
    func flipPiece(vertical: Bool) {
        guard let p = piece, p.ready, !p.empty, !p.isLayer else { return }
        notePieceEdit()
        let was = p.pose
        let middle = was.apply(p.boxShift)
        var next = was
        next.mirrored.toggle()
        // Across a line down the canvas: the turn runs the other way; across
        // one along it, the same and half a turn more.
        next.rotation = vertical ? Float.pi - was.rotation : -was.rotation
        // Wrapped to (-pi, pi], so it reads as the same turn.
        next.rotation = atan2(sin(next.rotation), cos(next.rotation))
        next.center = middle - next.linear(p.boxShift)
        p.pose = clampedPose(next, for: p)
        needsPresent = true
    }

    /// The floating piece's color change and repeats (nil when none floats).
    var pieceStyle: PieceStyle? { piece?.style }

    /// The floating piece's width and height in canvas pixels, as it is
    /// scaled now (nil when none floats).
    var pieceSizeOnCanvas: SIMD2<Float>? {
        guard let p = piece, p.ready else { return nil }
        return p.size * p.pose.scale
    }

    /// Recolors or repeats the floating piece (see PieceStyle); shown at
    /// once, applied when it is placed. Not for the guide being moved.
    func setPieceStyle(_ style: PieceStyle) {
        guard let p = piece, p.ready, !p.empty, !p.isGuide, !p.isLayer else { return }
        var s = style
        s.hue = s.hue.isFinite ? min(max(s.hue, -0.5), 0.5) : 0
        s.tint = s.tint.clamped(lowerBound: SIMD4<Float>(repeating: 0), upperBound: SIMD4<Float>(repeating: 1))
        if !s.tint.x.isFinite || !s.tint.y.isFinite || !s.tint.z.isFinite || !s.tint.w.isFinite {
            s.tint = PieceStyle().tint
        }
        if var g = s.grid {
            g.gap = g.gap.clamped(lowerBound: SIMD2<Float>(repeating: PieceGrid.minGap),
                                  upperBound: SIMD2<Float>(4, 4))
            if !g.gap.x.isFinite || !g.gap.y.isFinite { g.gap = SIMD2<Float>(0.1, 0.1) }
            g.columns = min(g.columns.lowerBound, 0)...max(g.columns.upperBound, 0)
            g.rows = min(g.rows.lowerBound, 0)...max(g.rows.upperBound, 0)
            // The grid's lean and pins stay within a few pieces.
            let reach = SIMD2<Float>(repeating: 20)
            func kept(_ v: SIMD2<Float>) -> SIMD2<Float> {
                v.x.isFinite && v.y.isFinite ? v.clamped(lowerBound: -reach, upperBound: reach) : .zero
            }
            g.skewX = kept(g.skewX)
            g.skewY = kept(g.skewY)
            g.pins = g.pins.map { PieceGrid.Pin(column: $0.column, row: $0.row, offset: kept($0.offset)) }
            g.seed %= PieceGrid.seedLimit
            s.grid = g.count > 1 && g.count <= PieceGrid.maxCopies ? g : (g.count > 1 ? p.style.grid : nil)
        }
        p.style = s
        needsPresent = true
    }

    /// Remembers the floating piece as it is now, for Undo: called before
    /// each change to it (a drag, a pinch, a slider, Copy). One that turns
    /// out to change nothing is passed over when undoing.
    func notePieceEdit() {
        guard let p = piece, p.ready else { return }
        let now = state(of: p)
        if p.history.last != now { p.history.append(now) }
        if p.history.count > 200 { p.history.removeFirst() }
        p.future.removeAll()
    }

    private func state(of p: Piece) -> PieceState {
        PieceState(pose: p.pose, tears: p.tears.count, style: p.style, crop: p.crop, cropBox: p.cropBox,
                   frame: p.frame)
    }

    /// Undo while a piece floats: it goes back to how it was before its
    /// latest change (where it sat, a tear, its color or repeats). False
    /// when there is nothing to take back.
    @discardableResult
    func undoPieceEdit() -> Bool {
        guard let p = piece, p.ready else { return false }
        tearEnded()
        let now = state(of: p)
        while let last = p.history.popLast() {
            if last == now { continue }
            p.future.append((now, p.tears))
            p.pose = last.pose
            p.style = last.style
            p.frame = last.frame
            if last.crop != p.crop {
                p.crop = last.crop
                p.cropBox = last.cropBox
                p.tears = Array(p.tears.prefix(max(last.tears, 0)))
                rebuildTear(p)
            } else if last.tears < p.tears.count {
                retear(p, keeping: last.tears)
            }
            needsPresent = true
            return true
        }
        return false
    }

    /// Redo while a piece floats: forward again to how it was before the
    /// latest Undo of its changes. False when there is nothing to redo.
    @discardableResult
    func redoPieceEdit() -> Bool {
        guard let p = piece, p.ready else { return false }
        tearEnded()
        let now = state(of: p)
        while let next = p.future.popLast() {
            if next.state == now { continue }
            if p.history.last != now { p.history.append(now) }
            p.pose = next.state.pose
            p.style = next.state.style
            let cropChanged = next.state.crop != p.crop
            p.crop = next.state.crop
            p.cropBox = next.state.cropBox
            p.frame = next.state.frame
            if next.state.tears > p.tears.count {
                applyTears(Array(next.tears.prefix(next.state.tears)), to: p)
            } else if next.state.tears < p.tears.count {
                retear(p, keeping: next.state.tears)
            } else if cropChanged {
                rebuildTear(p)
            }
            needsPresent = true
            return true
        }
        return false
    }

    /// Tears the piece again from whole along its first `n` pulls (Undo).
    private func retear(_ p: Piece, keeping n: Int) {
        let kept = Array(p.tears.prefix(max(n, 0)))
        if kept.isEmpty {
            p.tears = []
            p.tear = tearing != nil || p.crop != nil ? untornTexture(for: p) : nil
        } else {
            applyTears(kept, to: p)
        }
    }

    /// The tear texture made again for the crop and every pull so far.
    private func rebuildTear(_ p: Piece) {
        if p.tears.isEmpty && p.crop == nil {
            p.tear = tearing != nil ? untornTexture(for: p) : nil
        } else if p.tears.isEmpty {
            p.tear = untornTexture(for: p)
        } else {
            applyTears(p.tears, to: p)
        }
    }

    // MARK: Cropping

    /// The floating piece's crop (piece pixels: x0, y0, x1, y1), nil
    /// when it is whole.
    var pieceCrop: SIMD4<Float>? { piece?.crop }
    /// The floating piece's whole size (piece pixels).
    var pieceFullSize: SIMD2<Float>? { piece?.size }
    /// The frame's middle from the piece's (piece pixels, on its axes):
    /// what the frame turns and scales about.
    var pieceBoxShift: SIMD2<Float> { piece?.boxShift ?? .zero }
    /// The piece can be cropped (not the guide being moved).
    var pieceCanCrop: Bool { piece.map { $0.ready && !$0.empty && !$0.isGuide && !$0.isLayer } ?? false }

    /// The floating piece is a picture layer being moved (see beginLayerPiece).
    var pieceIsLayer: Bool { piece?.isLayer ?? false }

    /// The floating piece's frame (piece pixels: x0, y0, x1, y1): what the
    /// side handles move.
    var pieceFrame: SIMD4<Float>? { piece.map { $0.box } }

    /// Sets the floating piece's frame to `rect` (piece pixels, rounded to
    /// whole ones; nil: the whole piece). Inside the piece a side crops it;
    /// past it, the frame reaches into empty space (the copies spread with
    /// it). False when that would leave nothing (too small, or no part of
    /// a cut's outline).
    @discardableResult
    func setPieceCrop(_ rect: SIMD4<Float>?) -> Bool {
        guard let p = piece, p.ready, !p.empty, !p.isGuide else { return false }
        var crop: SIMD4<Float>?
        var box: SIMD4<Float>?
        var frame: SIMD4<Float>?
        if let r0 = rect {
            let raw = SIMD4<Float>(r0.x.rounded(), r0.y.rounded(), r0.z.rounded(), r0.w.rounded())
            guard raw.x.isFinite, raw.y.isFinite, raw.z.isFinite, raw.w.isFinite,
                  raw.z - raw.x >= 4, raw.w - raw.y >= 4 else { return false }
            // The piece's own pixels inside it.
            let r = SIMD4<Float>(max(raw.x, 0), max(raw.y, 0), min(raw.z, p.size.x), min(raw.w, p.size.y))
            guard r.z - r.x >= 4, r.w - r.y >= 4 else { return false }
            if r != SIMD4<Float>(0, 0, p.size.x, p.size.y) {
                crop = r
                switch p.source {
                case .image:
                    box = r
                case .lift(let outline):
                    guard let b = liftBox(p, outline: outline, crop: r) else { return false }
                    box = b
                }
            }
            // Each side drawn past the piece goes where it was drawn; the
            // others are the kept part's.
            let kept = box ?? SIMD4<Float>(0, 0, p.size.x, p.size.y)
            let f = SIMD4<Float>(raw.x < 0 ? raw.x : kept.x, raw.y < 0 ? raw.y : kept.y,
                                 raw.z > p.size.x ? raw.z : kept.z, raw.w > p.size.y ? raw.w : kept.w)
            if f != kept { frame = f }
        }
        guard crop != p.crop || frame != p.frame else { return true }
        let cropChanged = crop != p.crop
        p.crop = crop
        p.cropBox = box
        p.frame = frame
        if cropChanged { rebuildTear(p) }
        needsPresent = true
        return true
    }

    /// The crop on the canvas where the piece was lifted (canvas pixels).
    private static func canvasRect(_ p: Piece, _ crop: SIMD4<Float>) -> SIMD4<Float> {
        let o = p.tearOrigin
        return SIMD4<Float>(crop.x + o.x, crop.y + o.y, crop.z + o.x, crop.w + o.y)
    }

    /// Where the middle of what is kept of the piece (its crop box, not a
    /// frame drawn out past it) lands at `pose`: where it is recorded.
    private static func contentCenter(_ p: Piece, at pose: PiecePose) -> SIMD2<Float> {
        pose.apply(p.contentShift)
    }

    /// The box a lift cut by `crop` is recorded as, in its piece pixels:
    /// the cut outline's box, a pixel more each way, on the canvas (as
    /// makeLiftPiece makes a lift's piece).
    private func liftBox(_ p: Piece, outline: [SIMD2<Float>], crop: SIMD4<Float>) -> SIMD4<Float>? {
        let cut = Renderer.clip(outline, to: Renderer.canvasRect(p, crop))
        guard cut.count >= 3 else { return nil }
        let lo = cut.reduce(SIMD2<Float>(repeating: .infinity)) { pointwiseMin($0, $1) }
        let hi = cut.reduce(SIMD2<Float>(repeating: -.infinity)) { pointwiseMax($0, $1) }
        let x0 = max(Int(lo.x.rounded(.down)) - 1, 0), y0 = max(Int(lo.y.rounded(.down)) - 1, 0)
        let x1 = min(Int(hi.x.rounded(.up)) + 1, canvasWidth), y1 = min(Int(hi.y.rounded(.up)) + 1, canvasHeight)
        guard x1 - x0 >= 2, y1 - y0 >= 2 else { return nil }
        let o = p.origin
        let b = SIMD4<Float>(Float(max(x0 - o.x, 0)), Float(max(y0 - o.y, 0)),
                             min(Float(x1 - o.x), p.size.x), min(Float(y1 - o.y), p.size.y))
        return b.z - b.x >= 2 && b.w - b.y >= 2 ? b : nil
    }

    /// A polygon cut to a rectangle (x0, y0, x1, y1): Sutherland–Hodgman.
    static func clip(_ polygon: [SIMD2<Float>], to r: SIMD4<Float>) -> [SIMD2<Float>] {
        var out = polygon
        for (axis, bound, above) in [(0, r.x, true), (0, r.z, false), (1, r.y, true), (1, r.w, false)] {
            let input = out
            out = []
            guard var s = input.last else { break }
            func inside(_ q: SIMD2<Float>) -> Bool { above ? q[axis] >= bound : q[axis] <= bound }
            func crossing(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
                let d = b[axis] - a[axis]
                let t = abs(d) > 1e-9 ? (bound - a[axis]) / d : 0
                return a + (b - a) * t
            }
            for e in input {
                if inside(e) {
                    if !inside(s) { out.append(crossing(s, e)) }
                    out.append(e)
                } else if inside(s) {
                    out.append(crossing(s, e))
                }
                s = e
            }
        }
        return out
    }

    /// The piece's pixels outside its crop: 1 outside, 0 inside (what a
    /// cropped cut leaves where it was).
    private func outsideCropTexture(for p: Piece) -> MTLTexture? {
        guard let crop = p.crop else { return nil }
        let w = Int(p.size.x), h = Int(p.size.y)
        guard w > 0, h > 0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: w * h)
        let x0 = max(Int(crop.x), 0), y0 = max(Int(crop.y), 0), x1 = min(Int(crop.z), w), y1 = min(Int(crop.w), h)
        if x1 > x0 && y1 > y0 {
            for y in y0..<y1 { for x in x0..<x1 { bytes[y * w + x] = 0 } }
        }
        return bytes.withUnsafeBytes { b in uploadedTexture(.r8Unorm, w, h, bytes: b.baseAddress!, bytesPerRow: w) }
    }

    /// An image cut to `crop` (its pixels), and the tears moved with it.
    private static func croppedImage(_ image: PlacedImage, _ crop: SIMD4<Float>,
                                     tears: [TearStroke]) -> (PlacedImage, [TearStroke])? {
        guard let source = CGImageSourceCreateWithData(Data(image.data) as CFData, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // In the image's own pixels, should it differ from its record.
        let kx = Float(full.width) / Float(max(image.width, 1)), ky = Float(full.height) / Float(max(image.height, 1))
        let rect = CGRect(x: CGFloat(crop.x * kx), y: CGFloat(crop.y * ky),
                          width: CGFloat((crop.z - crop.x) * kx), height: CGFloat((crop.w - crop.y) * ky)).integral
        guard let cut = full.cropping(to: rect),
              let placed = placedImage(cut, maxSide: max(Int(crop.z - crop.x), Int(crop.w - crop.y))) else { return nil }
        let moved = tears.map { t in
            TearStroke(points: t.points.map { SIMD3<Float>($0.x - crop.x, $0.y - crop.y, $0.z) }, scale: t.scale)
        }
        return (placed, moved)
    }

    /// The floating piece's corners in view points, clockwise from its top
    /// left (as it was before turning).
    /// The floating cut's outline where it now lies (canvas pixels), for
    /// Fill; nil for a pasted image or no piece.
    func pieceOutline() -> [SIMD2<Float>]? {
        guard let p = piece, p.ready, case .lift(let outline) = p.source else { return nil }
        let pose = p.pose
        let middle = SIMD2<Float>(Float(p.origin.x), Float(p.origin.y)) + p.size * 0.5
        return outline.map { pose.apply($0 - middle) }
    }

    func pieceCorners(scale: CGFloat) -> [CGPoint]? {
        guard let p = piece, p.ready else { return nil }
        return Renderer.corners(of: p, framed: true).map { viewPoint(fromCanvasPoint: $0, scale: scale) }
    }

    /// One of the floating piece's copies on screen (the piece is copy 0, 0).
    struct PieceCopyOnScreen {
        let column: Int
        let row: Int
        /// Its middle and its corners (clockwise from its top left), in
        /// view points.
        let centre: CGPoint
        let corners: [CGPoint]
    }

    /// The floating piece and each of its copies on screen, row by row.
    func pieceCopies(scale: CGFloat) -> [PieceCopyOnScreen] {
        guard let p = piece, p.ready else { return [] }
        let pose = p.pose
        func onCanvas(_ q: SIMD2<Float>) -> CGPoint {
            viewPoint(fromCanvasPoint: pose.apply(q), scale: scale)
        }
        let h = p.tileSize * 0.5
        // A copy turned or sized at random keeps its place on the grid
        // here (the frame, outline and handles go by the grid's boxes).
        return p.copyPositions().map { k in
            let q = k.at + p.boxShift
            return PieceCopyOnScreen(column: k.column, row: k.row, centre: onCanvas(q),
                                     corners: [onCanvas(q + SIMD2(-h.x, -h.y)), onCanvas(q + SIMD2(h.x, -h.y)),
                                               onCanvas(q + SIMD2(h.x, h.y)), onCanvas(q + SIMD2(-h.x, h.y))])
        }
    }

    /// Copy (column, row)'s offset off the floating piece's grid, as a
    /// share of the piece's width and height (zero when none).
    func pieceCopyOffset(column: Int, row: Int) -> SIMD2<Float> {
        guard let p = piece, let g = p.style.grid, g.columns.contains(column), g.rows.contains(row),
              let w = p.copyWarp() else { return .zero }
        let k = (row - g.rows.lowerBound) * g.columns.count + (column - g.columns.lowerBound)
        guard k < w.count else { return .zero }
        return w[k] / pointwiseMax(p.tileSize, SIMD2<Float>(repeating: 1))
    }

    /// A move on screen (view points) as a move on the floating piece's
    /// axes, as a share of its width and height.
    func pieceShare(fromViewMove d: CGPoint, at p: CGPoint, scale: CGFloat) -> SIMD2<Float>? {
        guard let pc = piece, pc.ready else { return nil }
        let v = canvasPoint(fromViewPoint: CGPoint(x: p.x + d.x, y: p.y + d.y), scale: scale)
            - canvasPoint(fromViewPoint: p, scale: scale)
        return pc.pose.local(v) / pointwiseMax(pc.tileSize, SIMD2<Float>(repeating: 1))
    }

    /// A move on screen (view points) as a move on the floating piece's
    /// axes, in its pixels.
    func pieceLocal(fromViewMove d: CGPoint, at p: CGPoint, scale: CGFloat) -> SIMD2<Float>? {
        guard let pc = piece, pc.ready else { return nil }
        let v = canvasPoint(fromViewPoint: CGPoint(x: p.x + d.x, y: p.y + d.y), scale: scale)
            - canvasPoint(fromViewPoint: p, scale: scale)
        return pc.pose.local(v)
    }

    /// Places the floating piece where it sits, as one step Undo takes back.
    /// Cut marks that have not moved go back as they were (a copy on top
    /// of its original is dropped too).
    func commitPiece() {
        guard let p = piece else { return }
        guard p.ready, !p.empty else { cancelPiece(); return }
        tearEnded()
        if case .lift = p.source, p.pose == p.start, p.tears.isEmpty, p.style.isPlain { cancelPiece(); return }
        piece = nil
        tearing = nil
        let time = documentTime(wallClock())
        let k = document.scale
        // Cropped, it is recorded as the piece it was cut down to, whose
        // middle is the crop box's (with its frame drawn out past it, its
        // copies spaced to match: see recordedStyle).
        let center = Renderer.contentCenter(p, at: p.pose)
        let style = p.recordedStyle
        switch p.source {
        case .lift(let outline):
            let kept = p.crop.map { Renderer.clip(outline, to: Renderer.canvasRect(p, $0)) } ?? outline
            document.recordLift(outline: kept.map { $0 / k },
                                to: Placement(center: center / k, scale: p.pose.scale, rotation: p.pose.rotation,
                                              style: style, mirrored: p.pose.mirrored),
                                mode: p.copied ? .copy : .move, tears: p.tears, time: time)
        case .image(let image):
            var placed = image, tears = p.tears, at = center
            if let crop = p.crop {
                if let cut = Renderer.croppedImage(image, crop, tears: p.tears) {
                    (placed, tears) = cut
                } else {
                    at = p.pose.center
                }
            }
            document.recordImage(placed, at: Placement(center: at / k, scale: p.pose.scale / k,
                                                       rotation: p.pose.rotation, style: style,
                                                       mirrored: p.pose.mirrored),
                                 tears: tears, time: time)
        }
        // A cropped cut: what lies outside the crop goes back where it was,
        // under what is placed.
        if case .lift = p.source, !p.copied, let rest = outsideCropTexture(for: p) {
            edits.append(.placeMasked(p, at: p.start, mask: rest))
        }
        edits.append(.place(p, at: p.pose, torn: true))
        needsPresent = true
        onPieceDone?()
    }

    /// Copy: the cut marks go back where they were, and a copy of them
    /// floats on, to be moved and placed (Cancel takes the copy away).
    /// Once per piece; not for a pasted image.
    func copyPiece() {
        guard let p = piece, p.ready, !p.empty, !p.isImage, !p.copied else { return }
        p.copied = true
        edits.append(.place(p, at: p.start, torn: false))
        needsPresent = true
    }

    /// Cut: a picture of the floating cut marks as they look now (torn and
    /// recolored, without their copies) for the clipboard, then the marks
    /// come off the page as Remove takes them (after Copy, the copy goes
    /// and the original stays). `completion` (main queue) gets the
    /// picture; nil when it could not be made, and nothing is removed.
    func cutPiece(completion: @escaping (CGImage?) -> Void) {
        guard let p = piece, p.ready, !p.empty, !p.isImage, !p.isGuide else { completion(nil); return }
        tearEnded()
        edits.append(.pieceRaster(p, completion: { [weak self, weak p] picture in
            guard let self = self, let p = p, self.piece === p, let picture = picture else {
                completion(nil)
                return
            }
            self.removePiece()
            completion(picture)
        }))
        needsPresent = true
    }

    /// Remove: the cut marks come off the page, as one step Undo takes
    /// back. After Copy, the copy is dropped and the original stays.
    func removePiece() {
        guard let p = piece, p.ready, !p.empty, case .lift = p.source else { return }
        if p.copied { cancelPiece(); return }
        takeOff(p)
        onPieceDone?()
    }

    /// The floating cut marks come off the page (one step Undo takes back);
    /// after Copy, the copy is dropped and the original stays. The piece
    /// goes.
    private func takeOff(_ p: Piece) {
        guard case .lift(let outline) = p.source else { return }
        if piece === p {
            piece = nil
            tearing = nil
        }
        if p.copied {
            edits.append(.pieceAbort(p))
            needsPresent = true
            return
        }
        let k = document.scale
        let kept = p.crop.map { Renderer.clip(outline, to: Renderer.canvasRect(p, $0)) } ?? outline
        document.recordLift(outline: kept.map { $0 / k },
                            to: Placement(center: Renderer.contentCenter(p, at: p.start) / k, scale: 1, rotation: 0),
                            mode: .remove, time: documentTime(wallClock()))
        // The lift already took the marks off the canvas; nothing is placed
        // (cropped, the marks outside the crop go back).
        if let rest = outsideCropTexture(for: p) { edits.append(.placeMasked(p, at: p.start, mask: rest)) }
        needsPresent = true
    }

    /// Copy to New Layer and Cut to New Layer: a picture of the floating cut
    /// marks as they look now (torn and recolored, without their copies)
    /// and where it lies, as another drawing of this size records an image
    /// (see releaseGuide). Then the marks go back as they were (`cut`
    /// false) or come off the page as Remove takes them. `completion`
    /// (main queue) gets nil when no picture could be made, and the piece
    /// stays.
    func pieceForNewLayer(cut: Bool, completion: @escaping ((image: PlacedImage, at: Placement)?) -> Void) {
        guard let p = piece, p.ready, !p.empty, !p.isImage, !p.isGuide else { completion(nil); return }
        tearEnded()
        edits.append(.pieceRaster(p, completion: { [weak self, weak p] picture in
            guard let self = self, let p = p, self.piece === p, let cg = picture,
                  let placed = Renderer.placedImage(cg, maxSide: max(cg.width, cg.height)) else {
                completion(nil)
                return
            }
            let k = self.document.scale
            let at = Placement(center: p.pose.center / k, scale: p.pose.scale / k, rotation: p.pose.rotation,
                               mirrored: p.pose.mirrored)
            if cut { self.removePiece() } else { self.cancelPiece() }
            completion((placed, at))
        }))
        needsPresent = true
    }

    /// Drops the floating piece: lifted marks go back as they were, a
    /// pasted image is not placed.
    func cancelPiece() {
        guard let p = piece else { return }
        piece = nil
        tearing = nil
        if case .lift = p.source { edits.append(.pieceAbort(p)) }
        needsPresent = true
        onPieceDone?()
    }

    // MARK: Tearing

    /// The tear tool at work on the floating piece: the pull in progress
    /// (tear units, with the radius at each point) and where the tool was.
    private final class TearSession {
        var pull: [SIMD3<Float>] = []
        var last: (point: CGPoint, time: TimeInterval)?
        var radius: Float = 0
        /// The tear scale this pull keeps from start to end.
        var scale: Float = 1
    }
    private var tearing: TearSession?

    /// The tear tool is on: the Pencil (or a finger) tears the floating
    /// piece where it passes, until `endTearing`.
    var isTearing: Bool { tearing != nil }

    /// How wide the tear tool tears at a medium press, in view points (the
    /// Size slider over Finish Tearing).
    var tearSize: Float = 12
    /// How large the torn edge's wander and fibres are, against the usual
    /// (the Tear scale slider); read as each pull starts.
    var tearScale: Float = 1

    /// Turns the tear tool on for the floating piece.
    func beginTearing() {
        guard let p = piece, p.ready, !p.empty, !p.isLayer, tearing == nil else { return }
        if p.tear == nil { p.tear = untornTexture(for: p) }
        guard p.tear != nil else { return }
        tearing = TearSession()
    }

    /// Turns the tear tool off; what it tore stays torn.
    func endTearing() {
        tearEnded()
        tearing = nil
    }

    /// The tear tool at a view point (a pull starts with its first point):
    /// `force` 0...1, `time` in seconds. Pressing harder tears a wider
    /// strip; moving fast, a narrower one.
    func tearMoved(toViewPoint v: CGPoint, force: Float, time: TimeInterval, scale: CGFloat) {
        guard let p = piece, let t = tearing, p.tear != nil else { return }
        let pose = p.pose
        let k = max(pose.scale, 1e-4)
        let d = canvasPoint(fromViewPoint: v, scale: scale) - pose.center
        let local = pose.local(d) + p.size * 0.5
        let q = (local + p.tearOrigin) / p.tearUnit
        var speed: Float = 0
        if let last = t.last, time > last.time {
            speed = Float(hypot(v.x - last.point.x, v.y - last.point.y) / CGFloat(time - last.time))
        }
        t.last = (v, time)
        // tearSize points across at a medium press, in view points, then in tear units.
        if t.pull.isEmpty { t.scale = min(max(tearScale, 0.1), 10) }
        let points = tearSize * (0.4 + 1.2 * min(max(force, 0), 1)) / (1 + speed / 1800)
        let r = points * Float(scale) / max(displayMapping().scale, 1e-4) / k / p.tearUnit
        guard r.isFinite, q.x.isFinite, q.y.isFinite else { return }
        if t.pull.isEmpty { notePieceEdit() }
        t.radius = t.pull.isEmpty ? r : t.radius * 0.75 + r * 0.25
        let point = SIMD3<Float>(q.x, q.y, t.radius)
        if let prev = t.pull.last {
            guard simd_distance(SIMD2<Float>(prev.x, prev.y), q) >= max(0.25 * t.radius, 0.75) else { return }
            tear(p, from: prev, to: point, scale: t.scale)
        }
        t.pull.append(point)
    }

    /// The tool lifts: a touch that did not move tears where it was.
    func tearEnded() {
        guard let p = piece, let t = tearing, !t.pull.isEmpty else { return }
        if t.pull.count == 1 { tear(p, from: t.pull[0], to: t.pull[0], scale: t.scale) }
        p.tears.append(TearStroke(points: t.pull, scale: t.scale))
        t.pull = []
        t.last = nil
    }

    /// Tears a piece along recorded pulls (a redraw), before it is placed:
    /// queued before the edits that place it.
    private func applyTears(_ tears: [TearStroke], to p: Piece) {
        guard !tears.isEmpty || p.crop != nil, let tex = untornTexture(for: p) else { return }
        p.tear = tex
        p.tears = tears
        for pull in tears {
            guard let first = pull.points.first else { continue }
            if pull.points.count == 1 { tear(p, from: first, to: first, scale: pull.scale) }
            for (a, b) in zip(pull.points, pull.points.dropFirst()) { tear(p, from: a, to: b, scale: pull.scale) }
        }
    }

    /// A tear texture as large as the piece with nothing torn yet (and
    /// nothing outside its crop).
    private func untornTexture(for p: Piece) -> MTLTexture? {
        let w = Int(p.size.x), h = Int(p.size.y)
        guard w > 0, h > 0 else { return nil }
        var ones = [UInt8](repeating: 255, count: w * h)
        if let crop = p.crop {
            let x0 = max(Int(crop.x), 0), y0 = max(Int(crop.y), 0), x1 = min(Int(crop.z), w), y1 = min(Int(crop.w), h)
            for y in 0..<h {
                for x in 0..<w where y < y0 || y >= y1 || x < x0 || x >= x1 { ones[y * w + x] = 0 }
            }
        }
        return ones.withUnsafeBytes { b in
            uploadedTexture(.r8Unorm, w, h, bytes: b.baseAddress!, bytesPerRow: w, writable: true)
        }
    }

    /// One stretch of a pull, torn on the GPU with the next frame.
    private func tear(_ p: Piece, from a: SIMD3<Float>, to b: SIMD3<Float>, scale: Float) {
        guard let tex = p.tear else { return }
        enqueue(.tear(p, tex, from: a, to: b, scale: scale))
    }

    /// Tears the stretch of a pull from `a` to `b` (tear units: x, y and
    /// the tool's radius) out of the piece's tear with k_tear, keeping the
    /// least of what was left and what this leaves, so pulls and stretches
    /// can come in any order and tear the same (carnet::tearLeft has the
    /// look). Over the piece pixels within its reach only.
    private func encodeTear(_ enc: MTLComputeCommandEncoder, piece p: Piece, into tex: MTLTexture,
                            from a: SIMD3<Float>, to b: SIMD3<Float>, scale: Float) {
        guard let r = Renderer.tearRect(width: tex.width, height: tex.height, unit: p.tearUnit,
                                                         origin: p.tearOrigin, from: a, to: b,
                                                         scale: scale) else { return }
        var T = CarnetTearUniforms()
        T.a = SIMD4<Float>(a.x, a.y, a.z, 0)
        T.b = SIMD4<Float>(b.x, b.y, b.z, 0)
        T.origin = p.tearOrigin
        T.unit = p.tearUnit
        T.scale = scale
        T.rect = SIMD4<Int32>(Int32(r.x0), Int32(r.y0), Int32(r.x1), Int32(r.y1))
        enc.setBytes(&T, length: MemoryLayout<CarnetTearUniforms>.stride, index: Int(BUF_TEAR))
        enc.setTexture(tex, index: Int(TEX_PIECE_TEAR))
        dispatchRect(enc, "k_tear", width: r.x1 - r.x0, height: r.y1 - r.y0)
        needsPresent = true
    }

    /// The piece pixels a stretch of a pull can change (x1, y1 past the
    /// end), nil when none: as far as carnet::tearLeft reaches.
    static func tearRect(width w: Int, height h: Int, unit k: Float, origin: SIMD2<Float>,
                         from a: SIMD3<Float>, to b: SIMD3<Float>,
                         scale: Float = 1) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        let rmax = max(a.z, b.z)
        guard k > 0, rmax > 0, rmax.isFinite, a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return nil }
        // tearLeft's reach (r * 1.9 + 3 + 0.4 r, 6 to spare), its fixed
        // parts drawn at the tear scale as k_tear draws them.
        let reach = rmax * 2.3 + 9 * max(scale, 0.05)
        let lo = (pointwiseMin(SIMD2<Float>(a.x, a.y), SIMD2<Float>(b.x, b.y)) - reach) * k - origin
        let hi = (pointwiseMax(SIMD2<Float>(a.x, a.y), SIMD2<Float>(b.x, b.y)) + reach) * k - origin
        guard lo.x.isFinite, lo.y.isFinite, hi.x.isFinite, hi.y.isFinite else { return nil }
        let x0 = max(Int(max(lo.x, -1).rounded(.down)), 0), y0 = max(Int(max(lo.y, -1).rounded(.down)), 0)
        let x1 = min(Int(min(hi.x, Float(w)).rounded(.up)) + 1, w), y1 = min(Int(min(hi.y, Float(h)).rounded(.up)) + 1, h)
        guard x1 > x0, y1 > y0 else { return nil }
        return (x0, y0, x1, y1)
    }

    private func clampedPose(_ pose: PiecePose, for p: Piece) -> PiecePose {
        var out = pose
        let side = max(p.size.x, p.size.y, 1)
        let long = Float(max(canvasWidth, canvasHeight))
        let lo = 16 / side, hi = max(4 * long / side, 1)
        out.scale = min(max(pose.scale.isFinite ? pose.scale : 1, lo), hi)
        out.center = pose.center.clamped(lowerBound: SIMD2<Float>(0, 0),
                                         upperBound: SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)))
        if !out.rotation.isFinite { out.rotation = 0 }
        return out
    }

    /// The piece's corners in canvas pixels, clockwise from its top left,
    /// where it sits or at `pose`.
    /// `framed`: the frame's (the crop's box) in place of the whole piece's.
    private static func corners(of p: Piece, at pose: PiecePose? = nil, grid: PieceGrid? = nil,
                                framed: Bool = false) -> [SIMD2<Float>] {
        let pose = pose ?? p.pose
        let h = p.size * 0.5
        var lo = -h, hi = h
        if framed {
            let b = p.box
            lo = SIMD2<Float>(b.x, b.y) - h
            hi = SIMD2<Float>(b.z, b.w) - h
        }
        if let g = grid, g.count > 1 {
            // The box round every copy, on the piece's axes.
            let at = g == p.style.grid ? p.copyPositions().map { $0.at } : g.copyPositions(size: p.tileSize)
            for q in at {
                lo = pointwiseMin(lo, q - h)
                hi = pointwiseMax(hi, q + h)
            }
            // Copies turned or sized at random reach past their boxes.
            let reach = g.jitterReach(size: p.size, content: p.contentBox, pivot: p.copyPivot(g))
            lo -= SIMD2<Float>(repeating: reach)
            hi += SIMD2<Float>(repeating: reach)
        }
        return [SIMD2(lo.x, lo.y), SIMD2(hi.x, lo.y), SIMD2(hi.x, hi.y), SIMD2(lo.x, hi.y)].map { pose.apply($0) }
    }

    /// The canvas pixels the piece placed at `pose` can touch.
    private func placedRect(_ p: Piece, at pose: PiecePose, styled: Bool = false) -> PixelRect {
        let pts = Renderer.corners(of: p, at: pose, grid: styled ? p.style.grid : nil)
        let lo = pts.reduce(SIMD2<Float>(repeating: .infinity)) { pointwiseMin($0, $1) }
        let hi = pts.reduce(SIMD2<Float>(repeating: -.infinity)) { pointwiseMax($0, $1) }
        guard lo.x.isFinite, hi.x.isFinite, lo.y.isFinite, hi.y.isFinite else {
            return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
        }
        return PixelRect(x0: max(Int(lo.x.rounded(.down)) - 2, 0), y0: max(Int(lo.y.rounded(.down)) - 2, 0),
                         x1: min(Int(hi.x.rounded(.up)) + 2, canvasWidth),
                         y1: min(Int(hi.y.rounded(.up)) + 2, canvasHeight))
    }

    private func pieceUniforms(_ p: Piece, at pose: PiecePose? = nil, styled: Bool = false) -> CarnetPieceUniforms {
        let pose = pose ?? p.pose
        var P = CarnetPieceUniforms()
        let scale = max(pose.scale, 1e-4)
        let c = cos(pose.rotation) / scale, s = sin(pose.rotation) / scale
        P.center = pose.center
        // Mirrored: the piece's x runs the other way (PiecePose.local).
        P.axisX = SIMD2<Float>(c, s) * (pose.mirrored ? -1 : 1)
        P.axisY = SIMD2<Float>(-s, c)
        P.size = p.size
        P.origin = SIMD2<Int32>(Int32(p.origin.x), Int32(p.origin.y))
        P.taps = Int32(min(4, max(1, Int((1 / scale - 0.01).rounded(.up)))))
        P.image = p.isImage ? 1 : 0
        if styled {
            P.hue = p.style.hue
            P.tint = p.style.tint
            if let g = p.style.grid, g.count > 1 {
                let steps = g.steps(size: p.tileSize)
                P.stepX = steps.x
                P.stepY = steps.y
                P.grid = SIMD4<Int32>(Int32(g.columns.lowerBound), Int32(g.rows.lowerBound),
                                      Int32(g.columns.upperBound), Int32(g.rows.upperBound))
                if let w = p.copyWarp() {
                    let far = w.map { simd_length($0) }.max() ?? 0
                    P.warp = far.isFinite && far > 1e-3 ? far : 0
                }
                P.jitter = g.jitterCode
                P.jitterReach = g.jitterReach(size: p.size, content: p.contentBox, pivot: p.copyPivot(g))
            }
        }
        return P
    }

    /// How the copies differ, as CarnetPieceWarp holds it: each copy's
    /// offset off its grid (all zero unless the piece is placed or shown
    /// styled with a warped grid), and the turns' pivot, Scale's amount
    /// and the tints picked from (read only with copies jittered).
    private func pieceWarp(_ p: Piece?, styled: Bool) -> CarnetPieceWarp {
        var out = CarnetPieceWarp()
        guard styled, let p = p else { return out }
        if let w = p.copyWarp() {
            withUnsafeMutableBytes(of: &out.offset) { b in
                let v = b.bindMemory(to: SIMD2<Float>.self)
                for (k, o) in w.prefix(v.count).enumerated() { v[k] = o }
            }
        }
        if let g = p.style.grid, g.count > 1, g.isJittered {
            out.pivot = p.copyPivot(g)
            out.scale = g.clampedScaleAmount
            if g.isTinted {
                // As strong as the piece's own tint, or wholly with none.
                let w = p.style.tint.w > 0 ? min(p.style.tint.w, 1) : 1
                let tints = Array(g.tints.prefix(PieceGrid.maxTints))
                withUnsafeMutableBytes(of: &out.tints) { b in
                    let v = b.bindMemory(to: SIMD4<Float>.self)
                    for (k, t) in tints.prefix(v.count).enumerated() {
                        v[k] = SIMD4<Float>(t.clamped(lowerBound: .zero, upperBound: SIMD3<Float>(repeating: 1)), w)
                    }
                }
                out.tintCount = Int32(min(tints.count, Int(CARNET_PIECE_TINTS_MAX)))
            }
        }
        return out
    }

    /// A texture filled from bytes on the CPU (read by kernels only, unless
    /// `writable`).
    private func uploadedTexture(_ format: MTLPixelFormat, _ w: Int, _ h: Int,
                                 bytes: UnsafeRawPointer, bytesPerRow: Int, writable: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = writable ? [.shaderRead, .shaderWrite] : [.shaderRead]
        #if os(macOS)
        d.storageMode = .managed
        #else
        d.storageMode = .shared
        #endif
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: bytesPerRow)
        return t
    }

    private func ensureEmptyPiece() {
        guard emptyPiece == nil else { return }
        var zero = [UInt16](repeating: 0, count: 4)
        emptyPiece = uploadedTexture(.rgba16Float, 1, 1, bytes: &zero, bytesPerRow: 8)
    }

    /// A tear that has taken nothing: stands in for a piece not torn.
    private lazy var untorn: MTLTexture? = {
        var one: UInt8 = 255
        return uploadedTexture(.r8Unorm, 1, 1, bytes: &one, bytesPerRow: 1)
    }()

    /// Bound as the second brush's amount when a brush has none (k_tip does
    /// not touch it then).
    private lazy var noAmount: MTLTexture? = {
        var zero: UInt32 = 0
        return uploadedTexture(.r32Uint, 1, 1, bytes: &zero, bytesPerRow: 4, writable: true)
    }()

    /// The piece an outline (canvas pixels) cuts out: its bounding box, a
    /// pixel more each way, on the canvas, and the outline's coverage of
    /// each of its pixels. The same outline always gives the same piece,
    /// live and when redrawn.
    private func makeLiftPiece(outline: [SIMD2<Float>]) -> Piece? {
        guard canvasWidth > 0, outline.count >= 3, outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            return nil
        }
        let lo = outline.reduce(SIMD2<Float>(repeating: .infinity)) { pointwiseMin($0, $1) }
        let hi = outline.reduce(SIMD2<Float>(repeating: -.infinity)) { pointwiseMax($0, $1) }
        let x0 = max(Int(lo.x.rounded(.down)) - 1, 0), y0 = max(Int(lo.y.rounded(.down)) - 1, 0)
        let x1 = min(Int(hi.x.rounded(.up)) + 1, canvasWidth), y1 = min(Int(hi.y.rounded(.up)) + 1, canvasHeight)
        let w = x1 - x0, h = y1 - y0
        guard w >= 2, h >= 2,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // Rows top to bottom, as the canvas.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: CGFloat(-x0), y: CGFloat(-y0))
        ctx.setShouldAntialias(true)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.move(to: CGPoint(x: CGFloat(outline[0].x), y: CGFloat(outline[0].y)))
        for q in outline.dropFirst() { ctx.addLine(to: CGPoint(x: CGFloat(q.x), y: CGFloat(q.y))) }
        ctx.closePath()
        ctx.fillPath()
        guard let data = ctx.data,
              let mask = uploadedTexture(.r8Unorm, w, h, bytes: data, bytesPerRow: ctx.bytesPerRow) else { return nil }
        ensureEmptyPiece()
        let size = SIMD2<Float>(Float(w), Float(h))
        return Piece(source: .lift(outline: outline),
                     base: makeTexture(.rgba16Float, w, h), surf: makeTexture(.rgba16Float, w, h),
                     stain: makeTexture(.rgba16Float, w, h), lead: makeTexture(.rgba16Float, w, h),
                     oil: makeTexture(.rgba16Float, w, h), mask: mask, size: size, origin: SIMD2<Int>(x0, y0),
                     pose: PiecePose(center: SIMD2<Float>(Float(x0), Float(y0)) + size * 0.5, scale: 1, rotation: 0))
    }

    /// An image as a piece: its pixels (sRGB, premultiplied) to upload and
    /// the base they become (k_pieceFromImage).
    private func makeImagePiece(_ placed: PlacedImage) -> (piece: Piece, texture: MTLTexture)? {
        guard let source = CGImageSourceCreateWithData(Data(placed.data) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let rgba = Renderer.premultipliedPixels(image, width: placed.width, height: placed.height),
              let texture = rgba.withUnsafeBytes({ b in
                  uploadedTexture(.rgba8Unorm, placed.width, placed.height, bytes: b.baseAddress!,
                                  bytesPerRow: placed.width * 4)
              }) else { return nil }
        ensureEmptyPiece()
        let size = SIMD2<Float>(Float(placed.width), Float(placed.height))
        let p = Piece(source: .image(placed), base: makeTexture(.rgba16Float, placed.width, placed.height),
                      surf: nil, stain: nil, lead: nil, oil: nil, mask: nil, size: size, origin: SIMD2<Int>(0, 0),
                      pose: PiecePose(center: size * 0.5, scale: 1, rotation: 0))
        p.ready = true
        return (p, texture)
    }

    /// RGBA bytes of an image drawn at width x height (sRGB, alpha
    /// premultiplied, rows top to bottom).
    private static func premultipliedPixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }

    /// A pasted image as the document keeps it: at most `maxSide` pixels
    /// across, PNG where any of it is see-through and JPEG otherwise.
    static func placedImage(_ image: CGImage, maxSide: Int) -> PlacedImage? {
        let w0 = image.width, h0 = image.height
        guard w0 > 0, h0 > 0, maxSide > 0 else { return nil }
        let k = min(1, Double(maxSide) / Double(max(w0, h0)))
        let w = max(1, Int((Double(w0) * k).rounded())), h = max(1, Int((Double(h0) * k).rounded()))
        guard var rgba = premultipliedPixels(image, width: w, height: h),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var clear = false
        for i in stride(from: 3, to: rgba.count, by: 4) where rgba[i] < 255 { clear = true; break }
        let made: CGImage? = rgba.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)?.makeImage()
        }
        guard let flat = made else { return nil }
        let out = NSMutableData()
        let type = (clear ? "public.png" : "public.jpeg") as CFString
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type, 1, nil) else { return nil }
        let options: CFDictionary? = clear ? nil :
            [kCGImageDestinationLossyCompressionQuality as String: 0.92] as CFDictionary
        CGImageDestinationAddImage(dest, flat, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return PlacedImage(data: [UInt8](out as Data), width: w, height: h)
    }

    /// Takes back the latest stroke, Dry, move or placement. While a piece
    /// floats, its own changes instead; with none left, cut marks go back
    /// and a pasted image goes (the guide being moved stays).
    func undo() {
        if let p = piece {
            if !undoPieceEdit(), p.ready, !p.isGuide { cancelPiece() }
            return
        }
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        document.undo()
        enqueue(.undo)
    }

    /// Puts back what the latest Undo took back. While a piece floats, its
    /// own changes instead.
    func redo() {
        if piece != nil {
            redoPieceEdit()
            return
        }
        guard replay == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        guard document.canRedo else { return }
        document.redo()
        enqueue(.redo)
    }

    /// Shows `doc`: reallocates the canvas for its size and redraws its
    /// strokes (a replay on a simulated clock; see `isRedrawing`). The doc
    /// becomes the one new strokes are recorded into.
    func load(_ doc: StrokeDocument) {
        if strokes.isActive { strokeEnded(nil) }
        commitPiece()
        releaseGuide()
        if replay == nil { document.elapsed = documentTime(wallClock()) }
        replay = nil
        enqueue(.load(doc))
    }

    /// Shows `doc` from a canvas saved with it, with no redraw, when the
    /// snapshot is of this version of its strokes at this size; otherwise
    /// as `load`. Undo starts empty. `slid`: how far the layer went with
    /// its color group while it was closed (canvas pixels), which is made
    /// into its drawing now.
    func open(_ doc: StrokeDocument, snapshot: CanvasSnapshot?, slid: SIMD2<Float> = .zero) {
        // (The canvas was saved before it moved.)
        let restores = snapshot.map { canRestore($0, for: doc) } ?? false
        let step = doc.slide(by: slid)
        guard let snap = snapshot, restores else { load(doc); return }
        if strokes.isActive { strokeEnded(nil) }
        commitPiece()
        releaseGuide()
        if replay == nil { document.elapsed = documentTime(wallClock()) }
        replay = nil
        enqueue(.restore(doc, snap, slid: SIMD2<Int>(Int(step.x), Int(step.y))))
    }

    private static let undoLayerBytes = 8 * 6 + 2
    /// Largest saved canvas: the GPU's buffer limit, and room left in
    /// memory for it beside the canvas (it is written out in pieces, so
    /// it is held once). It was a flat 768 MB, which a well-covered page
    /// at 2x went over, so such pages were redrawn every time they opened.
    private var maxSnapshotBytes: Int {
        var limit = device.maxBufferLength
        #if os(iOS)
        limit = min(limit, max(Int(os_proc_available_memory()) - (600 << 20), 0))
        #endif
        return limit
    }

    private func canRestore(_ snap: CanvasSnapshot, for doc: StrokeDocument) -> Bool {
        let size = doc.canvasSize
        let cs = Int(CARNET_INK_COARSE)
        return snap.matches(doc) && snap.blockSize == undoBlockSize && snap.layerBytes == Self.undoLayerBytes &&
            snap.coarseW == (size.width + cs - 1) / cs && snap.coarseH == (size.height + cs - 1) / cs &&
            snap.payload.count <= device.maxBufferLength && snapshotFitsInMemory(snap.payload.count)
    }

    /// Room to copy a saved canvas of `bytes` in (it is read into memory
    /// first, then into a buffer for the GPU).
    private func snapshotFitsInMemory(_ bytes: Int) -> Bool {
        #if os(iOS)
        return bytes <= Int(os_proc_available_memory()) - (400 << 20)
        #else
        return true
        #endif
    }

    /// The canvas as it stands, to save beside its document so it opens
    /// without a redraw. Nil while a stroke, redraw or move is under way,
    /// or for a canvas too large to hold in memory twice. `completion`
    /// runs on the main queue with the document's id.
    func snapshot(completion: @escaping (UUID, CanvasSnapshot?) -> Void) {
        edits.append(.snapshot(completion: completion))
    }

    /// A new, empty document of `size` reference pixels (the screen's size
    /// when nil) at `scale` canvas pixels per reference pixel.
    func newDocument(scale: Float, name: String, size: SIMD2<Float>? = nil,
                     prepare: ((StrokeDocument) -> Void)? = nil) -> StrokeDocument {
        let size = size ?? (baseSize.x > 0 ? baseSize : document.size)
        let doc = StrokeDocument(name: name, size: size, scale: scale, surface: surface.rawValue)
        doc.dryTime = document.currentDryTime
        // What it starts with (drawn as it loads).
        prepare?(doc)
        load(doc)
        return doc
    }

    /// Bytes of GPU memory a canvas of this size needs (textures only;
    /// undo grows with the area each saved edit touches).
    static func canvasBytes(width: Int, height: Int) -> Int {
        // 8 RGBA16F layers + R16F soluble pencil + RGBA8 display + coarse
        // fields (4 x 8 bytes per 16 px).
        width * height * (8 * 8 + 2 + 4 + 2)
    }

    var canvasBytes: Int { canvasWidth > 0 ? Renderer.canvasBytes(width: canvasWidth, height: canvasHeight) : 0 }

    /// Largest texture side this GPU supports.
    var maxTextureSide: Int { device.supportsFamily(.apple3) ? 16384 : 8192 }

    // MARK: - Input (main thread)

    func strokeBegan(_ s: StylusSample) {
        guard replay == nil, piece == nil else { return }
        if strokes.isActive { strokeEnded(nil) }
        // The size slider is in screen pixels on the paper: on a magnified
        // (cropped) document the stroke is recorded correspondingly smaller.
        var t = tool
        t.radius = tool.radius / document.magnification
        t.resScale = document.scale
        t.density = document.density
        // A freshly formed brush; a sponge whose pattern is kept presses the
        // same face (and outline) every time.
        t.seed = t.kind == .sponge ? (t.keptSeed ?? newSeed()) : newSeed()
        if t.kind == .sponge { lastSpongeSeed = t.seed }
        beginStroke(s, tool: t)
        document.beginStroke(tool: t.recorded, sample: documentSample(s))
    }

    func strokeMoved(_ s: StylusSample) {
        guard replay == nil, strokes.isActive else { return }
        strokes.add(s)
        document.addSample(documentSample(s))
    }

    func strokeEnded(_ s: StylusSample?) {
        guard replay == nil else { return }
        if let s = s, strokes.isActive { document.addSample(documentSample(s)) }
        document.endStroke()
        endStroke(s)
    }

    private static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func f(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
        return SIMD3<Float>(f(c.x), f(c.y), f(c.z))
    }

    private func documentSample(_ s: StylusSample) -> StylusSample {
        var r = s
        r.position = s.position / document.scale
        r.timestamp = documentTime(s.timestamp)
        return r
    }

    private func beginStroke(_ s: StylusSample, tool t: ToolState) {
        if strokes.isActive { endStroke(nil) }
        strokeTool = t
        touchdown = s.timestamp
        strokes.begin(s, config: t.brushConfig)
    }

    private func endStroke(_ s: StylusSample?) {
        strokes.end(s)
        flushStrokeDabs()
        // A stroke that laid nothing (a tap inside the dead zone) still
        // opens its own, empty, undo level: the document records it as a
        // stroke, and the two must undo one to one.
        if let start = touchdown, let tool = strokeTool {
            edits.append(.stroke(Segment(touchdown: start, tool: tool, dabs: [])))
            touchdown = nil
        }
        strokeTool = nil
    }

    private func flushStrokeDabs() {
        guard let tool = strokeTool, strokes.hasPendingDabs else { return }
        edits.append(.stroke(Segment(touchdown: touchdown, tool: tool, dabs: strokes.drainDabs())))
        touchdown = nil
    }

    // MARK: - View transform (pinch zoom, two-finger pan)

    /// The middle of the area the canvas is fitted into (drawable
    /// pixels): what the page turns about.
    private func turnPivot() -> SIMD2<Float> { pageMiddle() }

    /// A drawable point as it would be with the page not turned.
    private func unturned(_ p: SIMD2<Float>) -> SIMD2<Float> {
        guard viewTurn != 0 else { return p }
        let o = turnPivot(), d = p - o
        let c = cos(viewTurn), s = sin(viewTurn)
        return o + SIMD2<Float>(c * d.x + s * d.y, -s * d.x + c * d.y)
    }

    /// A drawable point of the unturned page, where the turn puts it.
    private func turned(_ p: SIMD2<Float>) -> SIMD2<Float> {
        guard viewTurn != 0 else { return p }
        let o = turnPivot(), d = p - o
        let c = cos(viewTurn), s = sin(viewTurn)
        return o + SIMD2<Float>(c * d.x - s * d.y, s * d.x + c * d.y)
    }

    /// A direction on screen (the Pencil's azimuth) on the canvas.
    func canvasDirection(fromViewVector v: SIMD2<Float>) -> SIMD2<Float> {
        guard viewTurn != 0 else { return v }
        let c = cos(viewTurn), s = sin(viewTurn)
        return SIMD2<Float>(c * v.x + s * v.y, -s * v.x + c * v.y)
    }

    /// View point (UIKit points) -> canvas pixel.
    func canvasPoint(fromViewPoint p: CGPoint, scale: CGFloat) -> SIMD2<Float> {
        let m = displayMapping()
        let q = unturned(SIMD2<Float>(Float(p.x * scale), Float(p.y * scale)))
        return (q - m.offset) / m.scale
    }

    /// Canvas pixel -> view point (UIKit points).
    func viewPoint(fromCanvasPoint c: SIMD2<Float>, scale: CGFloat) -> CGPoint {
        let m = displayMapping()
        let q = turned(c * m.scale + m.offset)
        return CGPoint(x: CGFloat(q.x) / scale, y: CGFloat(q.y) / scale)
    }

    #if canImport(UIKit)
    /// The page's outline on screen (UIKit points, the canvas view's
    /// coordinates): where it lies at its zoom, turned with it, its
    /// corners rounded as shown. Nil before the
    /// canvas is laid out.
    func pageOutline(scale: CGFloat) -> UIBezierPath? {
        let f = displayFrame()
        guard f.z > f.x, f.w > f.y, scale > 0 else { return nil }
        let k = 1 / Float(scale)
        let rect = CGRect(x: CGFloat(f.x * k), y: CGFloat(f.y * k), width: CGFloat((f.z - f.x) * k),
                          height: CGFloat((f.w - f.y) * k))
        let r = min(CGFloat(cornerRadius * k), min(rect.width, rect.height) / 2)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: max(r, 0))
        if viewTurn != 0 {
            let o = turnPivot() * k
            var t = CGAffineTransform(translationX: CGFloat(o.x), y: CGFloat(o.y))
            t = t.rotated(by: CGFloat(viewTurn))
            t = t.translatedBy(x: CGFloat(-o.x), y: CGFloat(-o.y))
            path.apply(t)
        }
        return path
    }
    #endif

    /// Zoom by `factor` keeping the canvas point under `viewPoint` fixed.
    func zoom(by factor: Float, around viewPoint: CGPoint, scale: CGFloat) {
        guard canvasWidth > 0 else { return }
        viewSizeHeld = false
        zoom(to: viewZoom * factor, around: viewPoint, scale: scale)
    }

    /// Zoom to `target` (times the fit) keeping the canvas point under
    /// `viewPoint` fixed.
    private func zoom(to target: Float, around viewPoint: CGPoint, scale: CGFloat) {
        guard canvasWidth > 0 else { return }
        let was = viewZoom
        let c = pageMiddle(), from = shiftInView(viewShift)
        let range = zoomRange
        viewZoom = min(max(target, range.lowerBound), range.upperBound)
        let k = viewZoom / was
        // Keep the page point under `viewPoint` there: the page's middle
        // moves toward or away from it by the change in scale (the same
        // turned or not).
        let p = SIMD2<Float>(Float(viewPoint.x * scale), Float(viewPoint.y * scale))
        viewShift = shiftInView(from + (p - c) * (1 - k))
        needsPresent = true
    }

    /// One or two fingers dragging: the whole page slides on the screen,
    /// under the bars if need be, zoomed or not.
    func pan(by delta: CGPoint, scale: CGFloat) {
        guard canvasWidth > 0 else { return }
        let v = SIMD2<Float>(Float(delta.x * scale), Float(delta.y * scale))
        viewShift = shiftInView(shiftInView(viewShift) + v)
        needsPresent = true
    }

    /// Two fingers twisting: the page turns by `angle` (radians,
    /// clockwise) about the point between the fingers, so the paper under
    /// them stays under them, as a sheet turned on a desk. With the slide
    /// at its limit the page turns about its own middle instead.
    func turn(by angle: Float, around viewPoint: CGPoint, scale: CGFloat) {
        guard canvasWidth > 0, angle != 0 else { return }
        let c = pageMiddle(), from = shiftInView(viewShift)
        let p = SIMD2<Float>(Float(viewPoint.x * scale), Float(viewPoint.y * scale))
        let d = p - c
        let co = cos(angle), si = sin(angle)
        let turnedD = SIMD2<Float>(co * d.x - si * d.y, si * d.x + co * d.y)
        // The page's middle swings about p by the same angle.
        viewShift = shiftInView(from + d - turnedD)
        viewTurn += angle
        needsPresent = true
    }

    // MARK: View size

    /// How large the page is shown (the Zoom button): the size it prints
    /// at, fitted whole between the bars, or `zoomLevel` times the size it
    /// prints at.
    enum ViewSize: Int, CaseIterable {
        case actual, fit, zoom
        var next: ViewSize { ViewSize(rawValue: (rawValue + 1) % ViewSize.allCases.count) ?? .actual }
    }
    /// The size pages open at: the one Zoom last chose (the print size
    /// at first). Main thread.
    private(set) var viewSize: ViewSize = .actual
    /// How many times its print size the page is shown at .zoom.
    var zoomLevel: Float = 2
    /// Drawable pixels per inch of this screen (the controller sets it:
    /// iOS doesn't say).
    var screenPixelsPerInch: Float = 264 {
        didSet { if screenPixelsPerInch != oldValue { holdViewSize() } }
    }
    /// Canvas pixels per inch of a page when printed, asked as it opens
    /// (main thread). Nil, or no answer: a canvas pixel is a screen pixel.
    var printDensity: ((StrokeDocument) -> Float?)?
    /// The open page's canvas pixels per inch.
    private var canvasPerInch: Float = 0
    /// The view is at viewSize (not pinched since it was chosen), so it is
    /// kept there when the screen turns or the bars move.
    private var viewSizeHeld = true

    /// Shown at `size`, as a zoom (times the fit).
    private func zoom(for size: ViewSize) -> Float {
        guard size != .fit, canvasWidth > 0 else { return 1 }
        let fit = fitScale(fitArea())
        let perInch = canvasPerInch > 0 ? canvasPerInch : screenPixelsPerInch
        guard fit > 0, perInch > 0 else { return 1 }
        let actual = screenPixelsPerInch / perInch / fit
        return size == .zoom ? actual * zoomLevel : actual
    }

    /// How far a pinch may zoom: out to the print size or the whole page,
    /// whichever is smaller, and in to 16 times the fit or 4 times the
    /// print size, whichever is larger.
    private var zoomRange: ClosedRange<Float> {
        let actual = zoom(for: .actual)
        return min(1, actual)...max(16, actual * 4)
    }

    /// The Zoom button: the page at `size`, zoomed about the middle of the
    /// space between the bars (or the page's own middle when it has slid
    /// away from it); the whole page goes back to that middle.
    func show(_ size: ViewSize, scale: CGFloat) {
        viewSize = size
        viewSizeHeld = true
        guard canvasWidth > 0 else { return }
        if size == .fit {
            viewZoom = 1
            viewShift = SIMD2<Float>(0, 0)
            needsPresent = true
            return
        }
        let a = fitArea()
        let k = 1 / Float(max(scale, 1e-3))
        let mid = (a.origin + a.size * 0.5) * k
        var at = CGPoint(x: CGFloat(mid.x), y: CGFloat(mid.y))
        if !isInsideFrame(viewPoint: at, scale: scale) {
            let c = pageMiddle() * k
            at = CGPoint(x: CGFloat(c.x), y: CGFloat(c.y))
        }
        zoom(to: zoom(for: size), around: at, scale: scale)
    }

    /// Back to the chosen size when the space for the page changes (the
    /// screen turned, the bars moved), unless the page was pinched since.
    private func holdViewSize() {
        guard viewSizeHeld, canvasWidth > 0 else { return }
        let range = zoomRange
        viewZoom = min(max(zoom(for: viewSize), range.lowerBound), range.upperBound)
        needsPresent = true
    }

    /// A page opening: its print size, and the view at the chosen size,
    /// in the middle (unless `keep`).
    private func openView(_ doc: StrokeDocument, keep: Bool = false) {
        canvasPerInch = printDensity?(doc) ?? 0
        guard !keep else { return }
        viewSizeHeld = true
        viewShift = SIMD2<Float>(0, 0)
        viewZoom = zoom(for: viewSize)
    }

    /// Back to the whole page fitted between the bars, not slid (the
    /// turn is left as it is).
    func resetView() {
        viewSizeHeld = false
        viewZoom = 1
        viewShift = SIMD2<Float>(0, 0)
        needsPresent = true
    }

    /// Canvas -> drawable mapping, before the turn: aspect fit into the
    /// area inside the insets, times the zoom, the page's middle at
    /// pageMiddle().
    private func displayMapping() -> (scale: Float, offset: SIMD2<Float>) {
        let dw = Float(drawableSize.width), dh = Float(drawableSize.height)
        guard canvasWidth > 0, dw > 0, dh > 0 else { return (1, SIMD2<Float>(0, 0)) }
        let s = fitScale(fitArea()) * viewZoom
        let centre = SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)) * 0.5
        return (s, pageMiddle() - centre * s)
    }

    /// Drawable pixels per canvas pixel at zoom 1: the whole page, square
    /// to the screen, fits the area. Turning doesn't change it (a turned
    /// page's corners go under the bars), but a page turned exactly a
    /// quarter fits on its side (its width up the screen).
    private func fitScale(_ area: (origin: SIMD2<Float>, size: SIMD2<Float>)) -> Float {
        var w = Float(canvasWidth), h = Float(canvasHeight)
        if Self.isQuarterTurn(viewTurn) { swap(&w, &h) }
        return min(area.size.x / max(w, 1), area.size.y / max(h, 1))
    }

    /// Where the page lies in the drawable (x0, y0, x1, y1), before the
    /// turn, at its zoom: nothing outside it is shown.
    private func displayFrame() -> SIMD4<Float> {
        let dw = Float(drawableSize.width), dh = Float(drawableSize.height)
        guard canvasWidth > 0, canvasHeight > 0, dw > 0, dh > 0 else { return SIMD4<Float>(0, 0, 0, 0) }
        let m = displayMapping()
        let size = SIMD2<Float>(Float(canvasWidth), Float(canvasHeight)) * m.scale
        return SIMD4<Float>(m.offset.x, m.offset.y, m.offset.x + size.x, m.offset.y + size.y)
    }

    /// Whether a view point (UIKit points) is on the page as it is shown.
    /// `margin` (UIKit points) widens the page on every side.
    func isInsideFrame(viewPoint p: CGPoint, scale: CGFloat, margin: CGFloat = 0) -> Bool {
        let f = displayFrame()
        guard f.z > f.x else { return true }
        let q = unturned(SIMD2<Float>(Float(p.x * scale), Float(p.y * scale)))
        let m = Float(margin * scale)
        return q.x >= f.x - m && q.y >= f.y - m && q.x <= f.z + m && q.y <= f.w + m
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        drawableSize = size
        needsPresent = true
    }

    func draw(in view: MTKView) {
        draw(in: view, at: CACurrentMediaTime())
    }

    /// One display refresh. While a redraw is running, this advances the
    /// replay instead (as many simulated frames as fit in a refresh).
    func draw(in view: MTKView, at now: Double) {
        guard setupError == nil else { return }
        if drawableSize == .zero { drawableSize = view.drawableSize }
        guard ensureCanvas(for: view) else { return }
        if replay != nil {
            advanceReplay(view)
        } else {
            frame(view, now: now, present: true, waitForSlot: false)
        }
    }

    // MARK: - Redraw from recorded strokes

    private final class Replay {
        let doc: StrokeDocument
        let events: [DocumentEvent]
        let epoch: Double         // renderer time of document second 0
        let end: Double           // document time the redraw catches up to
        var next = 0
        var stroke: RecordedStroke?
        var sample = 0
        var clock: Double = 0
        var lastShown: Double = 0
        init(doc: StrokeDocument, epoch: Double, end: Double) {
            self.doc = doc
            self.events = doc.events.sorted { $0.time < $1.time }
            self.epoch = epoch
            self.end = end
        }
        var progress: Double {
            events.isEmpty ? 1 : min(Double(next) / Double(events.count), 1)
        }
    }

    /// Simulated frame interval of a redraw (the ink's full-rate step).
    private static let replayFrame = 1.0 / 60.0

    private func startReplay(_ doc: StrokeDocument) {
        let now = wallClock()
        // Simulated times stay in the past of the live clock, so live
        // scheduling continues normally afterwards.
        let end = max(doc.elapsed, doc.duration)
        let r = Replay(doc: doc, epoch: now - end - 120, end: end)
        if r.events.isEmpty {
            documentEpoch = now - end
            return
        }
        replay = r
        // The ink is stepped on the redraw's clock from here on.
        inkTiles.shiftClock(by: r.epoch - now)
        onRedrawProgress?(0)
    }

    private func replaySample(_ s: StylusSample, _ r: Replay) -> StylusSample {
        var out = s
        out.position = s.position * r.doc.scale
        out.timestamp = r.epoch + s.timestamp
        return out
    }

    /// Feed recorded input whose time has come, as the Pencil delivered it.
    private func feedReplay(_ r: Replay, upTo t: Double) {
        while true {
            if let s = r.stroke {
                while r.sample < s.samples.count && s.samples[r.sample].timestamp <= t {
                    strokes.add(replaySample(s.samples[r.sample], r))
                    r.sample += 1
                }
                if r.sample < s.samples.count { return }
                endStroke(nil)
                r.stroke = nil
                r.next += 1
                continue
            }
            guard r.next < r.events.count, r.events[r.next].time <= t else { return }
            switch r.events[r.next] {
            case .stroke(let s):
                guard let first = s.samples.first else { r.next += 1; continue }
                var t = ToolState(s.tool, for: r.doc)
                t.resume = s.resume.map { StrokeResume(reservoir: $0.reservoir, travel: $0.travel * r.doc.scale) }
                beginStroke(replaySample(first, r), tool: t)
                r.stroke = s
                r.sample = 1
            case .dry:
                enqueue(.dry)
                r.next += 1
            case .surface(let kind, _):
                enqueue(.surface(SurfaceKind(rawValue: kind) ?? .flat))
                r.next += 1
            case .dryTime(let seconds, _):
                enqueue(.dryTime(seconds))
                r.next += 1
            case .move(let offset, _):
                let d = (offset * r.doc.scale).rounded(.toNearestOrAwayFromZero)
                enqueue(.move(SIMD2<Int>(Int(d.x), Int(d.y))))
                r.next += 1
            case .image(let image, let at, let tears, _):
                if let made = makeImagePiece(image) {
                    made.piece.pose = PiecePose(center: at.center * r.doc.scale, scale: at.scale * r.doc.scale,
                                                rotation: at.rotation, mirrored: at.mirrored)
                    made.piece.style = at.style
                    made.piece.keepsPaintWet = at.keepsPaintWet
                    applyTears(tears, to: made.piece)
                    enqueue(.pieceImage(made.piece, image: made.texture))
                    enqueue(.place(made.piece, at: made.piece.pose, torn: true))
                }
                r.next += 1
            case .lift(let outline, let to, let mode, let tears, _):
                if let p = makeLiftPiece(outline: outline.map { $0 * r.doc.scale }) {
                    let pose = PiecePose(center: to.center * r.doc.scale, scale: to.scale, rotation: to.rotation,
                                         mirrored: to.mirrored)
                    p.tearUnit = r.doc.scale
                    p.style = to.style
                    p.keepsPaintWet = to.keepsPaintWet
                    applyTears(tears, to: p)
                    enqueue(.lift(p, completion: nil))
                    switch mode {
                    case .move:
                        enqueue(.place(p, at: pose, torn: true))
                    case .copy:
                        enqueue(.place(p, at: p.start, torn: false))
                        enqueue(.place(p, at: pose, torn: true))
                    case .remove:
                        break
                    }
                }
                r.next += 1
            case .stamp(let print, _):
                if let face = stampFaceTexture(print.face, across: print.side * r.doc.scale) {
                    enqueue(.stamp(press(print, scale: r.doc.scale), face: face))
                }
                r.next += 1
            }
        }
    }

    private func advanceReplay(_ view: MTKView) {
        let wallStart = CACurrentMediaTime()
        // Redrawing gets most of each refresh; the UI only shows progress.
        while let r = replay, CACurrentMediaTime() - wallStart < 0.028 {
            let busy = r.stroke != nil || !edits.isEmpty || strokes.isActive || strokes.hasPendingDabs ||
                inkTiles.isActive || !fastCompositeLater.indices.isEmpty
            if !busy {
                // Nothing wet or moving: jump to the next recorded event.
                guard r.next < r.events.count else { finishReplay(); break }
                r.clock = max(r.clock, r.events[r.next].time - Self.replayFrame)
            } else if r.next >= r.events.count && r.stroke == nil && r.clock >= r.end {
                // Caught up with the moment the redraw was asked for; any
                // ink still wet carries on live.
                finishReplay()
                break
            }
            r.clock += Self.replayFrame
            feedReplay(r, upTo: r.clock)
            strokes.tick(now: r.epoch + r.clock)
            frame(view, now: r.epoch + r.clock, present: false, waitForSlot: true)
        }
        guard let r = replay else { return }
        let wall = CACurrentMediaTime()
        if wall - r.lastShown > 0.25 {
            r.lastShown = wall
            needsFullComposite = true
            frame(view, now: r.epoch + r.clock, present: true, waitForSlot: true)
        }
        onRedrawProgress?(r.progress)
    }

    private func finishReplay() {
        guard let r = replay else { return }
        replay = nil
        r.doc.resetUndoToEnd(levels: undoStack.count)
        let now = wallClock()
        // Ink still wet at the end of the redraw carries on drying on the
        // live clock, from where the redraw left it.
        inkTiles.shiftClock(by: now - (r.epoch + r.clock))
        documentEpoch = now - max(r.clock, r.doc.duration) - 1
        needsFullComposite = true
        needsPresent = true
        onRedrawProgress?(nil)
    }

    // MARK: - Frame

    private func frame(_ view: MTKView, now: Double, present: Bool, waitForSlot: Bool) {
        let encodeStart = metrics == nil ? 0 : CACurrentMediaTime()
        if replay == nil { strokes.tick(now: now) }
        refreshOpenMask()
        guard !edits.isEmpty || strokes.hasPendingDabs || needsPresent || needsFullComposite || layerRunsChanged ||
                inkTiles.isActive || !fastCompositeLater.indices.isEmpty else { return }

        let timeout: DispatchTime = waitForSlot ? .now() + .milliseconds(250) : .now()
        guard inFlight.wait(timeout: timeout) == .success else { metrics?.missedSlot(); return }
        guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); return }
        let fi = slot
        slot = (slot + 1) % Self.frameSlots
        inkTiles.collect(slot: fi, fineFlags: wetFlagBuffers[fi].contents().assumingMemoryBound(to: UInt8.self),
                         coarseFlags: coarseFlagBuffers[fi].contents().assumingMemoryBound(to: UInt8.self),
                         now: now)
        let sem = inFlight
        cb.addCompletedHandler { _ in sem.signal() }

        flushStrokeDabs()
        dirty.clear()
        lastCompositedTiles = 0
        var compute: MTLComputeCommandEncoder?
        func encoder() -> MTLComputeCommandEncoder {
            if let existing = compute { return existing }
            let next = cb.makeComputeCommandEncoder()!
            compute = next
            return next
        }

        // Edits may append more edits (a load starting a replay does not);
        // take the current list.
        let pending = edits
        edits.removeAll(keepingCapacity: true)
        for edit in pending {
            switch edit {
            case .undo:
                metrics?.touchdowns.removeAll()
                compute?.endEncoding()
                compute = nil
                undoLast(cb, now: now, keepRedo: true)
                if pattern != nil && replay == nil { patternShift = document.patternShift; updateTiling() }
            case .redo:
                metrics?.touchdowns.removeAll()
                compute?.endEncoding()
                compute = nil
                redoLast(cb, now: now)
                if pattern != nil && replay == nil { patternShift = document.patternShift; updateTiling() }
            case .surface(let next):
                // Only the paper changes; strokes, wet ink and undo remain.
                surface = next
                encodePaper(encoder())
                needsFullComposite = true
            case .dryTime(let seconds):
                dryTime = seconds
            case .clear:
                metrics?.touchdowns.removeAll()
                undoStack.forEach(recycle)
                undoStack.removeAll()
                dropRedo()
                encodeClear(encoder())
                inkTiles.reset()
                oilTiles.clear()
                solubleTiles.clear()
                contentBlocks.clear()
                // A pattern's tile stays where the moves left it.
                pattern = document.pattern
                patternShift = SIMD2<Float>(0, 0)
                updateTiling()
                needsFullComposite = true
            case .load(let doc):
                // A new canvas for the document: size, paper, empty layers,
                // then its strokes are redrawn on the following refreshes.
                metrics?.touchdowns.removeAll()
                compute?.endEncoding()
                compute = nil
                document = doc
                surface = SurfaceKind(rawValue: doc.surface) ?? .flat
                dryTime = doc.dryTime
                let size = doc.canvasSize
                if size.width != canvasWidth || size.height != canvasHeight {
                    allocateCanvas(width: size.width, height: size.height)
                }
                undoStack.forEach(recycle)
                undoStack.removeAll()
                dropRedo()
                encodePaper(encoder())
                encodeClear(encoder())
                inkTiles.reset()
                oilTiles.clear()
                solubleTiles.clear()
                contentBlocks.clear()
                movePaper = nil; moveMarks = nil; moveShift = nil; moveGroup = []
                openView(doc, keep: keepViewOnLoad)
                keepViewOnLoad = false
                pattern = doc.pattern
                patternShift = SIMD2<Float>(0, 0)
                patternPreview = nil
                updateTiling(force: true)
                needsFullComposite = true
                startReplay(doc)
            case .restore(let doc, let snap, let slid):
                // As .load, then the saved canvas instead of a redraw.
                metrics?.touchdowns.removeAll()
                compute?.endEncoding()
                compute = nil
                document = doc
                surface = SurfaceKind(rawValue: snap.surface) ?? .flat
                dryTime = doc.currentDryTime
                let size = doc.canvasSize
                if size.width != canvasWidth || size.height != canvasHeight {
                    allocateCanvas(width: size.width, height: size.height)
                }
                undoStack.forEach(recycle)
                undoStack.removeAll()
                dropRedo()
                encodePaper(encoder())
                encodeClear(encoder())
                compute?.endEncoding()
                compute = nil
                inkTiles.reset()
                oilTiles.clear()
                solubleTiles.clear()
                contentBlocks.clear()
                movePaper = nil; moveMarks = nil; moveShift = nil; moveGroup = []
                openView(doc)
                pattern = doc.pattern
                patternShift = doc.patternShift
                patternPreview = nil
                updateTiling(force: true)
                needsFullComposite = true
                needsPresent = true
                if encodeRestore(cb, snap, now: now) {
                    if slid != SIMD2<Int>(0, 0) {
                        encodeMove(cb, compute: &compute, by: slid, now: now)
                        undoStack.forEach(recycle)
                        undoStack.removeAll()
                    }
                    doc.clearUndo()
                    documentEpoch = wallClock() - max(doc.elapsed, doc.duration) - 1
                    onRedrawProgress?(nil)
                } else {
                    // Could not be copied in: redraw the strokes instead.
                    startReplay(doc)
                    if replay == nil { onRedrawProgress?(nil) }
                }
            case .snapshot(let completion):
                compute?.endEncoding()
                compute = nil
                encodeSnapshot(cb, completion: completion)
            case .export(let transparent, let completion):
                encodeExport(cb, compute: &compute, transparent: transparent, completion: completion)
            case .coverage(let completion):
                encodeExport(cb, compute: &compute, transparent: true, coverage: completion) { _ in }
            case .takeInk(let id, let version, let completion):
                encodeTakeInk(cb, compute: &compute, id: id, version: version, completion: completion)
            case .thumbnail(let maxSide, let completion):
                // The canvas as shown; without a background pattern under
                // its layers, which is no part of the picture.
                let plain = backgroundPattern.pattern == .none || backgroundPattern.overlay ? nil
                    : encodeExportImage(cb, compute: &compute, transparent: false)
                compute?.endEncoding()
                compute = nil
                encodeThumbnail(cb, of: plain ?? display, maxSide: maxSide, completion: completion)
            case .paperSwatch(let width, let height, let completion):
                compute?.endEncoding()
                compute = nil
                encodePaperSwatch(cb, width: width, height: height, completion: completion)
            case .pick(let center, let radius, let completion):
                compute?.endEncoding()
                compute = nil
                encodePick(cb, center: center, radius: radius, completion: completion)
            case .region(let origin, let side, let completion):
                compute?.endEncoding()
                compute = nil
                encodeRegion(cb, origin: origin, side: side, completion: completion)
            case .moveBegin:
                compute?.endEncoding()
                compute = nil
                encodeMovePreview(cb)
                needsPresent = true
            case .moveCancel:
                endMovePreview()
            case .forgetUndo:
                undoStack.forEach(recycle)
                undoStack.removeAll()
                dropRedo()
            case .move(let d):
                metrics?.touchdowns.removeAll()
                encodeMove(cb, compute: &compute, by: d, now: now)
                // A pattern's tile slides with its marks.
                if pattern != nil {
                    patternShift += SIMD2<Float>(Float(d.x), Float(d.y)) / document.scale
                    updateTiling()
                }
                // The moved canvas is composited below, before this refresh
                // presents, so the preview gives way without a flash.
                endMovePreview()
            case .lift(let p, let completion):
                metrics?.touchdowns.removeAll()
                encodeLift(cb, compute: &compute, piece: p, completion: completion)
            case .pieceImage(let p, let image):
                encodePieceImage(encoder(), piece: p, image: image)
            case .pieceRaster(let p, let completion):
                compute?.endEncoding()
                compute = nil
                encodePieceRaster(cb, piece: p, completion: completion)
            case .tear(let p, let tex, let a, let b, let scale):
                encodeTear(encoder(), piece: p, into: tex, from: a, to: b, scale: scale)
            case .place(let p, let pose, let torn):
                metrics?.touchdowns.removeAll()
                encodePlace(cb, compute: &compute, piece: p, at: pose, torn: torn)
            case .placeMasked(let p, let pose, let mask):
                encodePlace(cb, compute: &compute, piece: p, at: pose, torn: false, mask: mask)
            case .stamp(let press, let face):
                metrics?.touchdowns.removeAll()
                if let t = tiling {
                    // A pattern layer: pressed into its tile, wherever on the
                    // pattern it landed (once for each image that reaches it).
                    let reach = press.side * 0.71 + 4 * press.refScale + 2
                    openUndoLevel()
                    for img in t.images(of: press.center, reach: reach, limit: 16) {
                        var p = press
                        p.center = img.apply(press.center)
                        p.linear = img.linear
                        encodeStamp(cb, compute: &compute, p, face: face, opensLevel: false)
                    }
                } else {
                    encodeStamp(cb, compute: &compute, press, face: face)
                }
            case .pieceAbort(let p):
                encodePieceAbort(cb, compute: &compute, piece: p, now: now)
            case .dry:
                // Dry writes only possible wet oil/ink. Snapshot and bake the
                // same domain; fibre moisture lives on the coarse grid.
                for tile in inkTiles.candidates { oilTiles.insert(tile) }
                let tiles = oilTiles.indices
                // A level even when nothing is wet, so Undo here and in the
                // document stay one to one.
                openUndoLevel()
                if !tiles.isEmpty {
                    markBlocks(for: tiles)
                    saveBlocks(cb: cb, compute: &compute)
                    encodeDryAll(encoder(), tiles: tiles)
                    for tile in tiles { grid.addHalo(around: tile, to: &dirty) }
                }
                encodeCoarseClear(encoder())
                inkTiles.reset()
                oilTiles.clear()
            case .stroke(var segment):
                // A pattern layer: the dabs are drawn into its tile, wherever
                // on the pattern they fell.
                if let t = tiling, !segment.dabs.isEmpty {
                    let tool = segment.tool
                    let kinds: [ToolKind] = tool.kind == .ink ? [.ink, .oil] : [tool.kind]
                    segment.dabs = t.dabs(segment.dabs) { d in
                        kinds.map { grid.reach(d, kind: $0, radius: tool.canvasRadius,
                                               pencilHardness: tool.pencilReach, tipJitter: tool.tipJitter) }.max() ?? 0
                    }
                }
                if let start = segment.touchdown {
                    openUndoLevel()
                    metrics?.touchdowns.append(start)
                }
                pendingBlocks.clear()
                // An ink brush may also drag wet paint with the oil footprint.
                let kinds: [ToolKind] = segment.tool.kind == .ink ? [.ink, .oil] : [segment.tool.kind]
                for d in segment.dabs {
                    for kind in kinds {
                        let r = grid.contact(d, kind: kind, radius: segment.tool.canvasRadius,
                                                 pencilHardness: segment.tool.pencilReach,
                                                 tipJitter: segment.tool.tipJitter)
                        blockGrid.forEachTile(r) { pendingBlocks.insert($0) }
                    }
                }
                for b in pendingBlocks.indices { contentBlocks.insert(b) }
                saveBlocks(cb: cb, compute: &compute)
                if !segment.dabs.isEmpty { encodeSegment(segment, enc: encoder(), now: now) }
            }
        }

        // Ink: fine + coarse passes over the scheduled tiles.
        let plan = inkTiles.plan(now: now, slot: fi)
        if !plan.isEmpty {
            markBlocks(for: plan.fine)
            saveBlocks(cb: cb, compute: &compute)
            // Spreading ink can reach blocks no stroke touched.
            for b in pendingBlocks.indices { contentBlocks.insert(b) }
            encodeInk(encoder(), plan: plan, slot: fi, now: now)
        }
        lastSimulatedTiles = plan.fine.count

        // Floodfill: the other layers, laid again when they changed.
        if layerRunsChanged {
            compute?.endEncoding()
            compute = nil
            let full = needsFullComposite
            encodeLayerRuns(cb)
            if moveShift != nil && !moveGroup.isEmpty && movePaper != nil {
                // A color group dragged: the preview's still part holds
                // the layers under the open one. The canvas itself isn't
                // shown until the drag ends.
                needsFullComposite = full
                encodeMovePreview(cb, marks: false)
            }
        }

        // Composite: direct edits, tiles stepped at full rate (skipped if
        // the fine pass found them dry and unchanged), and a slice of the
        // settled tiles stepped on the last slow step. A redraw composites
        // only when it shows its progress (then the whole canvas).
        composed.clear()
        var entries: [SIMD2<UInt32>] = []
        if replay != nil && !present {
            fastCompositeLater.clear()
        } else if needsFullComposite {
            for t in 0..<grid.count { entries.append(SIMD2(grid.packed(t), 0)) }
            fastCompositeLater.clear()
        } else {
            for t in dirty.indices {
                composed.insert(t)
                entries.append(SIMD2(grid.packed(t), 0))
            }
            if !plan.fast.isEmpty { fastCompositeDue.toggle() }
            if fastCompositeDue {
                for (i, t) in plan.fast.enumerated() where !composed.contains(t) {
                    composed.insert(t)
                    entries.append(SIMD2(grid.packed(t), UInt32(i + 1)))
                }
                for t in fastCompositeLater.indices where !composed.contains(t) {
                    composed.insert(t)
                    entries.append(SIMD2(grid.packed(t), 0))
                }
                fastCompositeLater.clear()
            } else {
                for t in plan.fast where !composed.contains(t) { fastCompositeLater.insert(t) }
            }
            for t in inkTiles.slowCompositeSlice(refreshesPerSlowStep: 6) where !composed.contains(t) {
                composed.insert(t)
                entries.append(SIMD2(grid.packed(t), 0))
            }
            // A pattern layer: what changed in its tile shows on every copy.
            if tiling != nil && !entries.isEmpty {
                let changed = entries.map { e in
                    Int(e.x >> 16 & 0x7FFF) * grid.columns + Int(e.x & 0x7FFF)
                }
                for t in patternCopies(of: changed, seen: &composed) {
                    entries.append(SIMD2(grid.packed(t), 0))
                }
            }
        }
        if !entries.isEmpty {
            encodeComposite(encoder(), slot: fi, entries: entries)
            needsFullComposite = false
            needsPresent = true
        }
        compute?.endEncoding()

        // Present when dirty. Retry on the next refresh if the drawable is unavailable.
        if present && needsPresent && !offscreen {
            if let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
               let pipe = displayPipeline,
               let re = cb.makeRenderCommandEncoder(descriptor: rpd) {
                let m = displayMapping()
                let preview = moveShift.flatMap { s in movePaper.flatMap { p in moveMarks.map { (s, p, $0) } } }
                var du = CarnetDisplayUniforms()
                du.canvasSize = SIMD2<Float>(Float(canvasWidth), Float(canvasHeight))
                du.offset = m.offset
                du.scale = m.scale
                du.moving = preview == nil ? 0 : 1
                // (A color group can move without the open layer: a radial
                // pattern stays.)
                du.shift = moveGroup.isEmpty || moveGroup.contains(document.id) ? preview?.0 ?? SIMD2<Float>(0, 0)
                    : SIMD2<Float>(0, 0)
                du.fold = showsFold ? 1 : 0
                du.radius = cornerRadius
                if backdrop == nil { du.frame = displayFrame() }
                if viewTurn != 0 {
                    du.turn = SIMD2<Float>(cos(viewTurn), sin(viewTurn))
                    du.turnPivot = turnPivot()
                }
                du.gutter = gutterColor
                du.overlay = backgroundUniform(overlay: true)
                let floating = piece.flatMap { p in emptyPiece.map { (p, $0) } }
                if let g = guide {
                    let G = pieceUniforms(g)
                    du.guide = 1
                    du.guideCenter = G.center
                    du.guideAxisX = G.axisX
                    du.guideAxisY = G.axisY
                    du.guideSize = G.size
                    du.guideOpacity = guideOpacity
                    if let t = guideTint { du.guideTint = SIMD4<Float>(Renderer.linear(t), 1) }
                }
                if let f = floating {
                    let P = pieceUniforms(f.0, styled: true)
                    du.floating = 1
                    du.pieceCenter = P.center
                    du.pieceAxisX = P.axisX
                    du.pieceAxisY = P.axisY
                    du.pieceSize = P.size
                    du.pieceTint = P.tint
                    du.pieceHue = P.hue
                    du.pieceStepX = P.stepX
                    du.pieceStepY = P.stepY
                    du.pieceWarp = P.warp
                    du.pieceGrid = P.grid
                    du.pieceJitter = P.jitter
                    du.pieceJitterReach = P.jitterReach
                }
                re.setRenderPipelineState(pipe)
                re.setFragmentBytes(&du, length: MemoryLayout<CarnetDisplayUniforms>.stride, index: 0)
                var warp = pieceWarp(floating?.0, styled: true)
                re.setFragmentBytes(&warp, length: MemoryLayout<CarnetPieceWarp>.stride, index: 1)
                let tone = openTone
                re.setFragmentBytes(tone, length: tone.count * MemoryLayout<Float>.stride, index: 2)
                re.setFragmentTexture(display, index: 0)
                re.setFragmentTexture(preview?.1 ?? display, index: 1)
                re.setFragmentTexture(preview?.2 ?? display, index: 2)
                // Textures 3 to 6 are read only while a piece floats; the
                // empty piece stands in for an image's missing layers.
                let empty = floating?.1 ?? display!
                re.setFragmentTexture(floating?.0.base ?? empty, index: 3)
                re.setFragmentTexture(floating?.0.surf ?? empty, index: 4)
                re.setFragmentTexture(floating?.0.stain ?? empty, index: 5)
                re.setFragmentTexture(floating?.0.lead ?? empty, index: 6)
                re.setFragmentTexture(backdrop ?? display, index: 7)
                re.setFragmentTexture(floating?.0.tear ?? untorn, index: 8)
                re.setFragmentTexture(guide?.base ?? empty, index: 9)
                re.setFragmentTexture(guide?.tear ?? untorn, index: 10)
                re.setFragmentTexture(floating?.0.oil ?? empty, index: 11)
                // While moving in a layered scrap, the layers over the open
                // one stay on top of the dragged marks.
                let layers = preview == nil ? nil : shownLayers
                re.setFragmentTexture(layers?.over ?? display, index: 12)
                du.layers = layers == nil ? 0 : 1
                du.print = 1
                // Dragged, the marks keep the opacity they show at.
                du.inkColor = SIMD4<Float>(inkColor, layers == nil ? 1 : layerOpacity)
                re.setFragmentBytes(&du, length: MemoryLayout<CarnetDisplayUniforms>.stride, index: 0)
                du.backdrop = backdrop == nil ? 0 : 1
                if backdrop != nil {
                    re.setFragmentBytes(&du, length: MemoryLayout<CarnetDisplayUniforms>.stride, index: 0)
                }
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                re.endEncoding()
                metrics?.presenting(drawable)
                cb.present(drawable)
                needsPresent = false
            }
        }
        metrics?.encoded(cb, since: encodeStart, bytes: device.currentAllocatedSize)
        willCommit?(cb)
        cb.commit()
    }

    // MARK: - Dry time

    /// Seconds until the film of a typical ink stroke (radius 15, load 70%,
    /// water 50%, 100 px long) has gone, by drying multiplier k
    /// (CarnetSurfaceDrying), measured in the harness for each paper.
    private static let dryingK: [Float] = [10, 4, 2, 1, 0.5, 0.25, 0.12, 0.05, 0.02, 0.01]
    private static let dryingSeconds: [SurfaceKind.Texture: [Float]] = [
        .flat:       [0.8, 1.8, 3.1, 5.4, 10.5, 17.4, 32.6, 72.9, 162.8, 288.4],
        .graph:      [0.6, 1.3, 2.3, 3.8, 6.8, 11.8, 21.0, 25.2, 59.2, 115.3],
        .dot:        [0.6, 1.3, 2.3, 3.8, 6.8, 11.8, 21.0, 25.2, 59.2, 115.3],
        .watercolor: [0.6, 1.2, 2.1, 3.7, 6.9, 11.4, 22.1, 49.5, 123.1, 227.9],
    ]

    /// Natural dry time of a typical stroke on this paper, in seconds.
    static func naturalDryTime(paper: SurfaceKind.Texture) -> Float {
        dryingSeconds[paper]?[3] ?? 5
    }

    /// The drying multiplier that makes a typical stroke on `paper` stay
    /// wet for `seconds` (log-log interpolation in the measured table).
    static func dryingMultiplier(seconds: Float, paper: SurfaceKind.Texture) -> Float {
        guard let table = dryingSeconds[paper] else { return 1 }
        let t = log(max(seconds, 0.05))
        var i = 0
        while i < table.count - 2 && t > log(table[i + 1]) { i += 1 }
        let t0 = log(table[i]), t1 = log(table[i + 1])
        let f = (t - t0) / max(t1 - t0, 1e-4)
        let k = exp(log(dryingK[i]) + f * (log(dryingK[i + 1]) - log(dryingK[i])))
        return min(max(k, 0.002), 20)
    }

    /// Drying sped up so ink stays wet about as long at any canvas
    /// density and in a magnified crop as on a 1x canvas. Without it the
    /// same strokes stayed wet 10-30% longer at 2x to 3x (Resize) and up
    /// to about twice as long magnified 2x to 4x (Crop), so strokes that
    /// met dry ink when they were drawn met wet ink in the redraw. Fitted
    /// in the harness on two test drawings (a single stroke and a page of
    /// strokes): redrawn or cropped at 2x and 3x, they now stay wet 18%
    /// shorter to 28% longer than at 1x. `run.cpp` applies the same factor.
    static func redrawDryingFactor(density: Float, magnification: Float) -> Float {
        let d = max(density, 0.01)
        let m = max(magnification, 1)
        return powf(d, d >= 1 ? 0.2 : 0.12) * powf(min(m, 4), 0.6)
    }

    // MARK: - Uniforms

    private func uniforms(tool t: ToolState? = nil) -> CarnetUniforms {
        var u = CarnetUniforms()
        u.canvasSize = SIMD2<Int32>(Int32(canvasWidth), Int32(canvasHeight))
        u.surfaceKind = surface.kind32
        u.patternFade = surface.patternFade
        u.dt = 1.0 / 120.0
        // Paper and the physical scale of the paint follow the canvas's
        // paper density (stroke geometry is already in canvas pixels).
        u.pxPerMM = 264.0 / 25.4 * document.density
        u.seed = Float.random(in: 0..<1)
        u.coarseW = Int32(coarseW)
        u.coarseH = Int32(coarseH)
        let L = simd_normalize(SIMD3<Float>(-0.45, -0.55, 0.70))
        u.light = SIMD4<Float>(L, 0)
        u.surface = CarnetDefaultSurface(surface.kind32)
        var k = Renderer.redrawDryingFactor(density: document.density, magnification: document.magnification)
        if let seconds = dryTime { k *= Renderer.dryingMultiplier(seconds: seconds, paper: surface.texture) }
        if k != 1 { u.surface = CarnetSurfaceDrying(u.surface, k) }
        u.surface.resScale = document.density
        u.paperOrigin = document.paperOrigin * document.density
        u.tool = (t ?? tool).params
        u.inkColor = SIMD4<Float>(inkColor, 1)
        u.canvasColor = SIMD4<Float>(canvasColor, 1)
        if let t = tiling {
            u.patternRect = t.rect
            u.patternParams = t.params
            u.patternSlide = SIMD4<Float>(patternSlide.x, patternSlide.y, 0, 0)
        }
        return u
    }

    private func setUniforms(_ enc: MTLComputeCommandEncoder, _ u: CarnetUniforms) {
        var u = u
        enc.setBytes(&u, length: MemoryLayout<CarnetUniforms>.stride, index: Int(BUF_UNIFORMS))
    }

    private func dispatchRect(_ enc: MTLComputeCommandEncoder, _ name: String, width: Int, height: Int) {
        guard width > 0, height > 0, let p = kernels[name] else { return }
        enc.setComputePipelineState(p)
        // Register-heavy kernels (the spectral paint mixing) may allow fewer
        // than 256 threads per threadgroup; size the group from the pipeline.
        let w = max(p.threadExecutionWidth, 1)
        let h = max(1, min(16, p.maxTotalThreadsPerThreadgroup / w))
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
    }

    /// As dispatchTiles, for a kernel that may allow fewer threads than a
    /// tile has pixels: each tile takes groups of a few full rows (the
    /// kernel offsets its rows by the group's y).
    private func dispatchTileRows(_ enc: MTLComputeCommandEncoder, _ name: String, count: Int) {
        guard count > 0, let p = kernels[name] else { return }
        let side = Int(CARNET_TILE_SIZE)
        var rows = side
        while rows > 1 && side * rows > p.maxTotalThreadsPerThreadgroup { rows /= 2 }
        enc.setComputePipelineState(p)
        enc.dispatchThreadgroups(MTLSize(width: count, height: side / rows, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: side, height: rows, depth: 1))
    }

    private func dispatchTiles(_ enc: MTLComputeCommandEncoder, _ name: String, count: Int) {
        guard count > 0, let p = kernels[name] else { return }
        enc.setComputePipelineState(p)
        enc.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: Int(CARNET_TILE_SIZE),
                                                                height: Int(CARNET_TILE_SIZE), depth: 1))
    }

    // MARK: - Clear / dry

    /// Paper for the current surface, fine and coarse.
    private func encodePaper(_ enc: MTLComputeCommandEncoder) {
        setUniforms(enc, uniforms())
        enc.setTexture(paper, index: Int(TEX_PAPER))
        dispatchRect(enc, "k_paperInit", width: canvasWidth, height: canvasHeight)
        enc.setTexture(cPaper, index: Int(TEX_CPAPER))
        dispatchRect(enc, "k_coarsePaper", width: coarseW, height: coarseH)
    }

    /// Empty every layer above the paper.
    private func encodeClear(_ enc: MTLComputeCommandEncoder) {
        setUniforms(enc, uniforms())
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(inkNext, index: Int(TEX_INK_NEXT))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(soluble, index: Int(TEX_SOLUBLE))
        dispatchRect(enc, "k_canvasClear", width: canvasWidth, height: canvasHeight)
        encodeCoarseClear(enc)
    }

    private func encodeCoarseClear(_ enc: MTLComputeCommandEncoder) {
        setUniforms(enc, uniforms())
        enc.setTexture(cWater, index: Int(TEX_CWATER))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(cFieldNext, index: Int(TEX_CFIELD_NEXT))
        dispatchRect(enc, "k_coarseClear", width: coarseW, height: coarseH)
    }

    /// `inkOnly`: wet paint stays wet (CARNET_DRY_INK_ONLY).
    private func encodeDryAll(_ enc: MTLComputeCommandEncoder, tiles: [Int], inkOnly: Bool = false) {
        var u = uniforms()
        u.flags = Int32(inkOnly ? CARNET_DRY_INK_ONLY : CARNET_DRY_ALL)
        setUniforms(enc, u)
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(inkNext, index: Int(TEX_INK_NEXT))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        upload(tiles.map { grid.packed($0) }, to: enc, index: Int(BUF_TILES))
        dispatchTiles(enc, "k_dryAll", count: tiles.count)
    }

    // MARK: - Tools

    private func toCarnet(_ d: Dab, kind: ToolKind) -> CarnetDab {
        var s = CarnetDab()
        s.pos = d.pos
        s.dir = d.dir
        s.azimuth = d.azimuth
        s.pressure = d.pressure
        s.altitude = d.altitude
        s.dt = d.dt
        s.ds = d.ds
        s.speed = d.speed
        s.reservoir = d.reservoir
        s.seed = d.seed
        s.strokeTime = d.strokeTime
        s.travel = d.travel
        s.pad1 = kind == .imported ? d.turn : d.bleed
        return s
    }

    private func encodeSegment(_ seg: Segment, enc: MTLComputeCommandEncoder, now: Double) {
        var seg = seg
        let t = seg.tool

        if seg.begins && t.kind != .pencil && !t.erases {
            // Fresh brush: oil loaded with the current color; the ink brush
            // with no paint and its tip full of its own ink (or water); the
            // sponge clean.
            // Load: full at the start of a stroke; a redraw continuing part of
            // a stroke starts with the load the brush had there.
            var loaded = t
            let reservoir = seg.dabs.first?.reservoir ?? 1
            if t.kind == .oil { loaded.load = t.load * min(1, reservoir / max(t.load, 0.05)) }
            var u = uniforms(tool: loaded)
            u.dab.seed = t.seed
            u.dab.reservoir = reservoir
            u.flags = exchangeMode(t.kind)
            setUniforms(enc, u)
            enc.setTexture(brushA, index: Int(TEX_BRUSH_OUT))
            enc.setTexture(brushInkA, index: Int(TEX_BRUSH_INK_OUT))
            enc.setTexture(brushLeadA, index: Int(TEX_BRUSH_LEAD_OUT))
            dispatchRect(enc, "k_oilBrushLoad", width: Int(CARNET_BRUSH_RES), height: Int(CARNET_BRUSH_RES))
            oilStrokeCarriesInk = false
            inkStrokeMixes = false
            spongeCarriesPaint = false
            if t.kind == .ink { inkTiles.snapshotTracked(into: &inkStrokeOrigin) }
        }
        guard !seg.dabs.isEmpty else { return }

        if t.inverts {
            // The inverted tool takes every kind of mark in place.
            encodeDabTiles(seg, enc: enc, now: now)
            return
        }
        if t.erases {
            // The old eraser ends trade nothing with a brush: the pencil and
            // ink kernels take away in place, the solvent lifts paint.
            if t.kind == .oil {
                encodeSolvent(seg.dabs, tool: t, enc: enc)
            } else {
                encodeDabTiles(seg, enc: enc, now: now)
            }
            return
        }

        switch t.kind {
        case .pencil:
            encodeDabTiles(seg, enc: enc, now: now)
            if t.soluble {
                for d in seg.dabs {
                    grid.forEachTile(grid.contact(d, kind: .pencil, radius: t.canvasRadius, pencilHardness: t.pencilReach)) { solubleTiles.insert($0) }
                }
            }

        case .ink:
            // The brush lays its own ink (the decal). Once it reaches ink or
            // paint that was there before the stroke, or soluble pencil, its tip also mixes
            // with wet ink (a clean wet brush blends) and drags wet paint,
            // for the rest of the stroke.
            encodeDabTiles(seg, enc: enc, now: now)
            let mixing = seg.dabs.filter { d in
                if !inkStrokeMixes {
                    grid.forEachTile(grid.contact(d, kind: .oil, radius: t.canvasRadius)) {
                        if inkStrokeOrigin.contains($0) || oilTiles.contains($0) || solubleTiles.contains($0) {
                            inkStrokeMixes = true
                        }
                    }
                }
                return inkStrokeMixes
            }
            if !mixing.isEmpty {
                encodeBrushExchange(mixing, tool: t, mode: Int32(CARNET_EXCHANGE_INK), enc: enc, now: now)
            }

        case .oil:
            encodeBrushExchange(seg.dabs, tool: t, mode: Int32(CARNET_EXCHANGE_OIL), enc: enc, now: now)

        case .sponge:
            // k_inkDeposit drinks the wet ink under it (U.tool.kind); the
            // exchange then smears wet ink and paint and smudges pencil.
            encodeDabTiles(seg, enc: enc, now: now)
            encodeBrushExchange(seg.dabs, tool: t, mode: Int32(CARNET_EXCHANGE_SPONGE), enc: enc, now: now)

        case .marker:
            // k_marker lays its dry ink into the stain.
            encodeDabTiles(seg, enc: enc, now: now)

        case .imported:
            // k_tip stamps the brush's tip into the stain, its ink dry,
            // each stroke building up afresh (TEX_TIP_AMOUNT). A dual
            // brush's second brush follows with dabs of its own.
            let dual = !t.inverts && t.tip?.second != nil
            if seg.begins || tipAmount == nil || (dual && tipAmount2 == nil) { nextTipStroke(dual: dual) }
            encodeDabTiles(seg, enc: enc, now: now)
            if dual, let second = t.tip?.second {
                if seg.begins { tipSecond = SecondDabs() }
                let dabs = secondDabs(seg.dabs, tool: t, second: second)
                if !dabs.isEmpty { encodeDabTiles(Segment(touchdown: nil, tool: t, dabs: dabs), enc: enc, now: now, second: true) }
            }
        }
    }

    // Solvent on the oil brush: each dab lifts paint from what the last left.
    private func encodeSolvent(_ dabs: [Dab], tool t: ToolState, enc: MTLComputeCommandEncoder) {
        enc.setTexture(paper, index: Int(TEX_PAPER))
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        for d in dabs {
            let r = grid.contact(d, kind: .oil, radius: t.canvasRadius)
            if r.isEmpty { continue }
            var u = uniforms(tool: t)
            u.dab = toCarnet(d, kind: .oil)
            u.rectOrigin = SIMD2<Int32>(Int32(r.x0), Int32(r.y0))
            u.rectSize = SIMD2<Int32>(Int32(r.width), Int32(r.height))
            setUniforms(enc, u)
            dispatchRect(enc, "k_solvent", width: r.width, height: r.height)
            grid.forEachTile(r, margin: 1) { dirty.insert($0) }
        }
    }

    private func exchangeMode(_ kind: ToolKind) -> Int32 {
        switch kind {
        case .ink: return Int32(CARNET_EXCHANGE_INK)
        case .sponge: return Int32(CARNET_EXCHANGE_SPONGE)
        default: return Int32(CARNET_EXCHANGE_OIL)
        }
    }

    // Sequential: each dab trades paint (and wet ink) with the result of the last.
    private func encodeBrushExchange(_ dabs: [Dab], tool t: ToolState, mode: Int32,
                                     enc: MTLComputeCommandEncoder, now: Double) {
        let oilMode = mode == Int32(CARNET_EXCHANGE_OIL)
        let spongeMode = mode == Int32(CARNET_EXCHANGE_SPONGE)
        enc.setTexture(paper, index: Int(TEX_PAPER))
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(soluble, index: Int(TEX_SOLUBLE))
        for d in dabs {
            var u = uniforms(tool: t)
            u.flags = mode
            u.dab = toCarnet(d, kind: .oil)
            let r = grid.contact(d, kind: .oil, radius: t.canvasRadius)
            u.rectOrigin = SIMD2<Int32>(Int32(r.x0), Int32(r.y0))
            u.rectSize = SIMD2<Int32>(Int32(max(r.width, 0)), Int32(max(r.height, 0)))
            if mode == Int32(CARNET_EXCHANGE_INK) {
                // The ink brush pulls out ink that was wet when its stroke
                // began, not its own fresh film (inkBrushWork's pool).
                var pool = false
                grid.forEachTile(r) { if !pool && inkStrokeOrigin.contains($0) { pool = true } }
                u.dab.pad1 = pool ? 1 : 0
            }
            setUniforms(enc, u)

            enc.setTexture(brushA, index: Int(TEX_BRUSH_IN))
            enc.setTexture(brushB, index: Int(TEX_BRUSH_OUT))
            enc.setTexture(brushInkA, index: Int(TEX_BRUSH_INK_IN))
            enc.setTexture(brushInkB, index: Int(TEX_BRUSH_INK_OUT))
            enc.setTexture(brushLeadA, index: Int(TEX_BRUSH_LEAD_IN))
            enc.setTexture(brushLeadB, index: Int(TEX_BRUSH_LEAD_OUT))
            dispatchRect(enc, "k_oilBrush", width: Int(CARNET_BRUSH_RES), height: Int(CARNET_BRUSH_RES))
            if !r.isEmpty {
                dispatchRect(enc, "k_oilCanvas", width: r.width, height: r.height)
                // The sponge lays paint only where it has picked some up.
                if spongeMode && !spongeCarriesPaint {
                    grid.forEachTile(r) { if oilTiles.contains($0) { spongeCarriesPaint = true } }
                }
                if oilMode || spongeCarriesPaint { grid.forEachTile(r) { oilTiles.insert($0) } }
                grid.forEachTile(r, margin: 1) { dirty.insert($0) }
                // Wet ink this brush moves (or carries onward) keeps flowing
                // and drying; plain paint strokes leave the ink passes idle.
                if !oilStrokeCarriesInk && inkTiles.touchesTracked(r) { oilStrokeCarriesInk = true }
                if oilStrokeCarriesInk || !oilMode { grid.forEachTile(r) { inkTiles.markFresh($0, now: now) } }
            }
            swap(&brushA, &brushB)
            swap(&brushInkA, &brushInkB)
            swap(&brushLeadA, &brushLeadB)
        }
    }

    /// `second`: the dabs are a dual brush's second brush's (k_tip).
    private func encodeDabTiles(_ seg: Segment, enc: MTLComputeCommandEncoder, now: Double, second: Bool = false) {
        let t = seg.tool
        // The sponge works on the ink layer through the same kernel; the
        // inverted tool on every layer of marks (and wet ink may run back).
        let inverts = t.inverts
        let isInk = t.kind == .ink || t.kind == .sponge || inverts
        let isMarker = t.kind == .marker && !inverts
        let isTip = t.kind == .imported && !inverts
        setUniforms(enc, uniforms(tool: t))
        enc.setTexture(paper, index: Int(TEX_PAPER))
        if inverts || isTip {
            // An imported brush's tip and grain (k_invert binds them for
            // every tool; it reads them only for an imported brush).
            bindTip(t, enc: enc, secondPass: second)
        }
        if inverts {
            enc.setTexture(base, index: Int(TEX_BASE))
            enc.setTexture(surf, index: Int(TEX_SURF))
            enc.setTexture(oil, index: Int(TEX_OIL))
            enc.setTexture(stain, index: Int(TEX_STAIN))
            enc.setTexture(ink, index: Int(TEX_INK))
        } else if isMarker || isTip {
            enc.setTexture(stain, index: Int(TEX_STAIN))
            if isTip {
                enc.setTexture(tipAmount, index: Int(TEX_TIP_AMOUNT))
                enc.setTexture(tipBase ?? noTipBase, index: Int(TEX_TIP_BASE))
                enc.setTexture(t.tip?.second != nil ? tipAmount2 ?? noAmount : noAmount, index: Int(TEX_TIP_AMOUNT2))
            }
        } else if isInk {
            enc.setTexture(ink, index: Int(TEX_INK))
            enc.setTexture(stain, index: Int(TEX_STAIN))
            enc.setTexture(lead, index: Int(TEX_LEAD))
            enc.setTexture(cField, index: Int(TEX_CFIELD))   // .a: puddle stir
        } else {
            enc.setTexture(oil, index: Int(TEX_OIL))
            enc.setTexture(surf, index: Int(TEX_SURF))
            enc.setTexture(lead, index: Int(TEX_LEAD))
            enc.setTexture(soluble, index: Int(TEX_SOLUBLE))
        }

        var dabs: [CarnetDab] = []
        var bins: [SIMD2<UInt32>] = []
        // Expand only after spacing the two paths. Repeated stamps share a
        // centre and travel distance, but sample their own jitter and scatter.
        let brush = second ? t.tip?.second : t.tip
        let stampRadius = t.canvasRadius * (brush?.sizeScale ?? 1)
        let prepared = t.kind == .imported && brush?.dynamics != nil
        let stamps: [Dab]
        if t.kind == .imported, let brush, let dynamics = brush.dynamics {
            stamps = dynamics.stamps(seg.dabs, tip: brush, radius: stampRadius,
                                     resScale: t.resScale, inverts: t.inverts)
        } else {
            stamps = seg.dabs
        }
        // Each bit selects one dab for this 16x16 tile. The shader visits
        // set bits from low to high so wet deposition sees earlier dabs.
        let batchSize = UInt32.bitWidth
        for start in stride(from: 0, to: stamps.count, by: batchSize) {
            dabs.removeAll(keepingCapacity: true)
            bins.removeAll(keepingCapacity: true)
            for d in stamps[start..<min(start + batchSize, stamps.count)] {
                let bit = UInt32(1) << dabs.count
                let r: PixelRect
                if prepared, let brush {
                    r = grid.stampContact(d, radius: stampRadius, tip: brush)
                } else {
                    r = grid.contact(d, kind: t.kind, radius: stampRadius,
                                     pencilHardness: t.pencilReach, tipJitter: brush?.jitter ?? 0)
                }
                dabs.append(toCarnet(d, kind: t.kind))
                dabBins.insert(r, grid: grid, bit: bit)
                if !isTip { grid.forEachTile(r, margin: 1) { dirty.insert($0) } }
            }
            dabBins.drain { tile, mask in
                // Dry tip bounds include a composite margin. Mark the
                // union once per batch, even for closely spaced stamps.
                if isTip { dirty.insert(tile) }
                // Bit 31: the tile was wet when this ink stroke began, so
                // ink laid here may stir the puddle (k_inkDeposit).
                let stirs: UInt32 = t.kind == .ink && !t.erases && inkStrokeOrigin.contains(tile) ? 0x8000_0000 : 0
                bins.append(SIMD2<UInt32>(grid.packed(tile) | stirs, mask))
                if isInk { inkTiles.markFresh(tile, now: now) }
            }
            guard !bins.isEmpty else { continue }
            upload(dabs, to: enc, index: Int(BUF_DABS))
            upload(bins, to: enc, index: Int(BUF_TILES))
            dispatchTiles(enc, inverts ? "k_invert" : isTip ? "k_tip" : isMarker ? "k_marker"
                            : isInk ? "k_inkDeposit" : "k_pencil",
                          count: bins.count)
        }
    }

    // Small arguments are copied into the encoder. A long sweep or a
    // canvas-wide Dry can exceed Metal's 4 KiB inline argument limit.
    private func upload<T>(_ values: [T], to enc: MTLComputeCommandEncoder, index: Int) {
        values.withUnsafeBytes { bytes in
            if bytes.count <= 4096 {
                enc.setBytes(bytes.baseAddress!, length: bytes.count, index: index)
            } else {
                let buffer = device.makeBuffer(length: bytes.count, options: .storageModeShared)!
                buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                enc.setBuffer(buffer, offset: 0, index: index)
            }
        }
    }

    // MARK: - Ink simulation

    private func encodeInk(_ enc: MTLComputeCommandEncoder, plan: InkScheduler.Plan, slot fi: Int, now: Double) {
        // Per-tile timestep for this pass; tiles absent from it are walls.
        let dtTable = tileDtBuffers[fi].contents().assumingMemoryBound(to: Float.self)
        for t in tileDtWritten[fi] { dtTable[t] = 0 }
        tileDtWritten[fi].removeAll(keepingCapacity: true)
        for (t, d) in zip(plan.fine, plan.fineDt) { dtTable[t] = d; tileDtWritten[fi].append(t) }
        for (t, d) in zip(plan.coarseOnly, plan.coarseOnlyDt) { dtTable[t] = d; tileDtWritten[fi].append(t) }

        let fineList = fineListBuffers[fi].contents().assumingMemoryBound(to: UInt32.self)
        for (i, t) in plan.fine.enumerated() { fineList[i] = grid.packed(t) }
        // Bit 31: the fine pass ran on this tile, so its absorbed water is new.
        let coarseList = coarseListBuffers[fi].contents().assumingMemoryBound(to: UInt32.self)
        var coarseCount = 0
        for t in plan.fine { coarseList[coarseCount] = grid.packed(t) | 0x8000_0000; coarseCount += 1 }
        for t in plan.coarseOnly { coarseList[coarseCount] = grid.packed(t); coarseCount += 1 }

        // Eddies in standing water follow the document's clock, so a
        // redraw stirs the ink as it was stirred when it was painted.
        var u = uniforms()
        u.time = Float(replay.map { now - $0.epoch } ?? documentTime(now))
        setUniforms(enc, u)
        enc.setBuffer(tileDtBuffers[fi], offset: 0, index: Int(BUF_TILE_DT))
        if !plan.fine.isEmpty {
            enc.setBuffer(fineListBuffers[fi], offset: 0, index: Int(BUF_TILES))
            enc.setBuffer(wetFlagBuffers[fi], offset: 0, index: Int(BUF_WET_FLAGS))
            enc.setTexture(paper, index: Int(TEX_PAPER))
            enc.setTexture(surf, index: Int(TEX_SURF))
            enc.setTexture(oil, index: Int(TEX_OIL))
            enc.setTexture(ink, index: Int(TEX_INK))
            enc.setTexture(inkNext, index: Int(TEX_INK_NEXT))
            enc.setTexture(cField, index: Int(TEX_CFIELD))
            enc.setTexture(cWater, index: Int(TEX_CWATER))
            enc.setTexture(stain, index: Int(TEX_STAIN))
            enc.setTexture(cPaper, index: Int(TEX_CPAPER))
            enc.setTexture(lead, index: Int(TEX_LEAD))
            enc.setTexture(soluble, index: Int(TEX_SOLUBLE))
            dispatchTiles(enc, "k_inkFine", count: plan.fine.count)
            dispatchTiles(enc, "k_inkCopy", count: plan.fine.count)
        }
        enc.setBuffer(coarseListBuffers[fi], offset: 0, index: Int(BUF_TILES))
        enc.setBuffer(coarseFlagBuffers[fi], offset: 0, index: Int(BUF_WET_FLAGS))
        enc.setTexture(cWater, index: Int(TEX_CWATER))
        enc.setTexture(cPaper, index: Int(TEX_CPAPER))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(cFieldNext, index: Int(TEX_CFIELD_NEXT))
        dispatchCoarse(enc, "k_inkCoarse", count: coarseCount)
        dispatchCoarse(enc, "k_coarseCopy", count: coarseCount)
    }

    /// One 4 x 4 threadgroup per listed tile: its coarse ink cells.
    private func dispatchCoarse(_ enc: MTLComputeCommandEncoder, _ name: String, count: Int) {
        guard count > 0, let p = kernels[name] else { return }
        let side = Int(CARNET_TILE_SIZE / CARNET_INK_COARSE)
        enc.setComputePipelineState(p)
        enc.dispatchThreadgroups(MTLSize(width: count, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: side, height: side, depth: 1))
    }

    // MARK: - Composite

    private func encodeComposite(_ enc: MTLComputeCommandEncoder, slot fi: Int, entries: [SIMD2<UInt32>]) {
        let list = compositeListBuffers[fi].contents().assumingMemoryBound(to: SIMD2<UInt32>.self)
        for (i, e) in entries.enumerated() { list[i] = e }
        lastCompositedTiles = entries.count
        var u = uniforms()
        u.tileCount = Int32(entries.count)
        // Over a backdrop: the marks alone, on white, alpha = cover.
        if backdrop != nil { u.flags = Int32(CARNET_COMPOSITE_CLEAR) }
        let layers = backdrop == nil ? shownLayers : nil
        if layers != nil {
            u.flags = Int32(CARNET_COMPOSITE_VIEW | CARNET_COMPOSITE_LAYERS)
            u.layerOpacity = layerOpacity
            // On screen, what a clipping layer clips away shows faintly.
            clipOpenLayer(&u, outside: 0.3)
        }
        u.background = backgroundUniform(overlay: false)
        u.flags = Self.printFlags(u.flags)
        setUniforms(enc, u)
        enc.setBuffer(compositeListBuffers[fi], offset: 0, index: Int(BUF_TILES))
        enc.setBuffer(wetFlagBuffers[fi], offset: 0, index: Int(BUF_WET_FLAGS))
        enc.setTexture(paper, index: Int(TEX_PAPER))
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(display, index: Int(TEX_DISPLAY))
        bindLayers(enc, layers)
        dispatchTiles(enc, "k_composite", count: entries.count)
    }

    // MARK: - Export

    /// With `coverage`, the transparent composite's alpha goes to it
    /// instead of an encoded picture to `completion`.
    private func encodeExport(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                              transparent: Bool, coverage: (([UInt8]?, Int, Int) -> Void)? = nil,
                              completion: @escaping (Data?) -> Void) {
        let w = canvasWidth, h = canvasHeight
        let rowBytes = w * 4
        guard w > 0, h > 0, let pixels = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let image = encodeExportImage(cb, compute: &compute, transparent: transparent) else {
            DispatchQueue.main.async {
                if let coverage = coverage { coverage(nil, 0, 0) } else { completion(nil) }
            }
            return
        }
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: image, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            DispatchQueue.global(qos: .userInitiated).async {
                if let coverage = coverage {
                    let px = pixels.contents().assumingMemoryBound(to: UInt8.self)
                    var alpha = [UInt8](repeating: 0, count: w * h)
                    for i in 0..<(w * h) { alpha[i] = px[i * 4 + 3] }
                    DispatchQueue.main.async { coverage(alpha, w, h) }
                    return
                }
                let data = ImageExport.encode(pixels.contents(), width: w, height: h, transparent: transparent)
                DispatchQueue.main.async { completion(data) }
            }
        }
    }

    /// The whole canvas composited (k_composite) into exportImage, made
    /// the first time: with its paper and every layer as shown, or
    /// `transparent` (CARNET_COMPOSITE_CLEAR), the open layer's marks
    /// alone. Nil if it could not be made. Ends `compute`.
    private func encodeExportImage(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                                   transparent: Bool) -> MTLTexture? {
        let w = canvasWidth, h = canvasHeight
        guard w > 0, h > 0 else { return nil }
        if exportImage == nil { exportImage = makeTexture(.rgba8Unorm, w, h) }
        if exportList == nil { exportList = device.makeBuffer(length: grid.count * 8, options: .storageModeShared) }
        guard let image = exportImage, let list = exportList else { return nil }
        let entries = list.contents().assumingMemoryBound(to: SIMD2<UInt32>.self)
        for t in 0..<grid.count { entries[t] = SIMD2(grid.packed(t), 0) }

        let enc: MTLComputeCommandEncoder
        if let existing = compute { enc = existing } else { enc = cb.makeComputeCommandEncoder()! }
        var u = uniforms()
        u.tileCount = Int32(grid.count)
        u.flags = transparent ? Int32(CARNET_COMPOSITE_CLEAR) : Int32(CARNET_COMPOSITE_VIEW)
        // A layered scrap's picture with its paper is every layer, as
        // shown; transparent, the open layer alone (it is kept so).
        let layers = transparent ? nil : shownLayers
        if layers != nil {
            u.flags = Int32(CARNET_COMPOSITE_VIEW | CARNET_COMPOSITE_LAYERS)
            // An open mask doesn't print (it shows at 30% on screen).
            u.layerOpacity = openMask != nil && openMask == document.id ? 0 : layerOpacity
            // In a picture, it is clipped as it will print.
            clipOpenLayer(&u, outside: 0)
        }
        u.flags = Self.printFlags(u.flags)
        setUniforms(enc, u)
        enc.setBuffer(list, offset: 0, index: Int(BUF_TILES))
        enc.setBuffer(wetFlagBuffers[0], offset: 0, index: Int(BUF_WET_FLAGS))
        enc.setTexture(paper, index: Int(TEX_PAPER))
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(image, index: Int(TEX_DISPLAY))
        bindLayers(enc, layers)
        dispatchTiles(enc, "k_composite", count: grid.count)
        enc.endEncoding()
        compute = nil
        return image
    }

    // MARK: - Thumbnail

    private func encodeThumbnail(_ cb: MTLCommandBuffer, of image: MTLTexture?, maxSide: Int,
                                 completion: @escaping (Data?, Int, Int) -> Void) {
        let w = canvasWidth, h = canvasHeight
        let s = min(Float(maxSide) / Float(max(w, h, 1)), 1)
        let tw = max(1, Int(Float(w) * s)), th = max(1, Int(Float(h) * s))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: tw, height: th, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let rowBytes = tw * 4
        guard w > 0, let pipe = displayPipeline, let target = device.makeTexture(descriptor: d),
              let pixels = device.makeBuffer(length: rowBytes * th, options: .storageModeShared) else {
            DispatchQueue.main.async { completion(nil, 0, 0) }
            return
        }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .dontCare
        rpd.colorAttachments[0].storeAction = .store
        guard let re = cb.makeRenderCommandEncoder(descriptor: rpd) else {
            DispatchQueue.main.async { completion(nil, 0, 0) }
            return
        }
        // Exactly the canvas: pixel centres map inside it at this scale.
        // Nothing moving or floating: the other fields stay zero.
        var du = CarnetDisplayUniforms()
        du.canvasSize = SIMD2<Float>(Float(w), Float(h))
        du.scale = Float(tw) / Float(w)
        re.setRenderPipelineState(pipe)
        re.setFragmentBytes(&du, length: MemoryLayout<CarnetDisplayUniforms>.stride, index: 0)
        // No piece: the copies' warp is all zero, but f_display reads it.
        var warp = pieceWarp(nil, styled: false)
        re.setFragmentBytes(&warp, length: MemoryLayout<CarnetPieceWarp>.stride, index: 1)
        re.setFragmentBytes(Self.noTone, length: Self.noTone.count * MemoryLayout<Float>.stride, index: 2)
        for i in 0...12 { re.setFragmentTexture(image, index: i) }
        re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        re.endEncoding()
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: tw, height: th, depth: 1), to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * th)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            let data = Data(bytes: pixels.contents(), count: rowBytes * th)
            DispatchQueue.main.async { completion(data, tw, th) }
        }
    }

    // MARK: - Paper swatch

    /// The paper alone (as the move preview), composited over the tiles at
    /// the canvas's top left into a texture just that big, and read back.
    private func encodePaperSwatch(_ cb: MTLCommandBuffer, width: Int, height: Int,
                                   completion: @escaping (CGImage?) -> Void) {
        let w = min(width, canvasWidth), h = min(height, canvasHeight)
        guard w > 0, h > 0, paper != nil, !wetFlagBuffers.isEmpty else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var tiles: [UInt32] = []
        grid.forEachTile(PixelRect(x0: 0, y0: 0, x1: w, y1: h)) { tiles.append(grid.packed($0)) }
        // Whole tiles from the corner, so every pixel written is inside.
        let side = grid.side
        let tw = min((w + side - 1) / side * side, canvasWidth)
        let th = min((h + side - 1) / side * side, canvasHeight)
        let rowBytes = tw * 4
        guard !tiles.isEmpty,
              let list = device.makeBuffer(length: tiles.count * 8, options: .storageModeShared),
              let pixels = device.makeBuffer(length: rowBytes * th, options: .storageModeShared),
              let enc = cb.makeComputeCommandEncoder() else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let target = makeTexture(.rgba8Unorm, tw, th)
        let entries = list.contents().assumingMemoryBound(to: SIMD2<UInt32>.self)
        for (i, t) in tiles.enumerated() { entries[i] = SIMD2<UInt32>(t, 0) }
        var u = uniforms()
        u.tileCount = Int32(tiles.count)
        u.flags = Int32(CARNET_COMPOSITE_PAPER)
        setUniforms(enc, u)
        enc.setBuffer(list, offset: 0, index: Int(BUF_TILES))
        enc.setBuffer(wetFlagBuffers[0], offset: 0, index: Int(BUF_WET_FLAGS))
        enc.setTexture(paper, index: Int(TEX_PAPER))
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(oil, index: Int(TEX_OIL))
        enc.setTexture(ink, index: Int(TEX_INK))
        enc.setTexture(cField, index: Int(TEX_CFIELD))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(target, index: Int(TEX_DISPLAY))
        bindLayers(enc, nil)
        dispatchTiles(enc, "k_composite", count: tiles.count)
        enc.endEncoding()
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: tw, height: th, depth: 1), to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * th)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            // sRGB RGBA bytes, opaque; the part asked for.
            let data = Data(bytes: pixels.contents(), count: rowBytes * th)
            var image: CGImage?
            if let provider = CGDataProvider(data: data as CFData),
               let space = CGColorSpace(name: CGColorSpace.sRGB),
               let full = CGImage(width: tw, height: th, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) {
                image = full.cropping(to: CGRect(x: 0, y: 0, width: w, height: h))
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    // MARK: - Eyedropper

    private func encodePick(_ cb: MTLCommandBuffer, center: SIMD2<Int>, radius r: Int,
                            completion: @escaping (SIMD3<Float>?) -> Void) {
        let x0 = max(center.x - r, 0), y0 = max(center.y - r, 0)
        let x1 = min(center.x + r, canvasWidth - 1), y1 = min(center.y + r, canvasHeight - 1)
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        // At most 49 pixels a row (radius 24): 256-byte rows suit every GPU.
        let rowBytes = 256
        guard w > 0, h > 0, let image = display,
              let pixels = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        blit.copy(from: image, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: x0, y: y0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: pixels, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            // The display texture is sRGB RGBA bytes; average in linear light.
            func linear(_ v: UInt8) -> Float {
                let c = Float(v) / 255
                return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
            }
            func encoded(_ v: Float) -> Float {
                let c = min(max(v, 0), 1)
                return c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
            }
            let px = pixels.contents().assumingMemoryBound(to: UInt8.self)
            let reach = (Float(r) + 0.5) * (Float(r) + 0.5)
            var sum = SIMD3<Float>(0, 0, 0)
            var n: Float = 0
            for j in 0..<h {
                for i in 0..<w {
                    let dx = Float(x0 + i - center.x), dy = Float(y0 + j - center.y)
                    guard dx * dx + dy * dy <= reach else { continue }
                    let o = j * rowBytes + i * 4
                    sum += SIMD3<Float>(linear(px[o]), linear(px[o + 1]), linear(px[o + 2]))
                    n += 1
                }
            }
            let color = n > 0 ? SIMD3<Float>(encoded(sum.x / n), encoded(sum.y / n), encoded(sum.z / n)) : nil
            DispatchQueue.main.async { completion(color) }
        }
    }

    // MARK: - Move

    /// The move preview: the paper alone and the marks on white (alpha =
    /// paint hiding the paper), each composited once over the whole canvas.
    /// `marks` false: only the still part, made again under the marks as
    /// they are.
    private func encodeMovePreview(_ cb: MTLCommandBuffer, marks withMarks: Bool = true) {
        let w = canvasWidth, h = canvasHeight
        if exportList == nil { exportList = device.makeBuffer(length: grid.count * 8, options: .storageModeShared) }
        guard w > 0, let list = exportList, let enc = cb.makeComputeCommandEncoder() else {
            moveShift = nil
            return
        }
        let paperOnly = withMarks ? makeTexture(.rgba8Unorm, w, h) : movePaper ?? makeTexture(.rgba8Unorm, w, h)
        let marks = withMarks ? makeTexture(.rgba8Unorm, w, h) : moveMarks ?? makeTexture(.rgba8Unorm, w, h)
        let entries = list.contents().assumingMemoryBound(to: SIMD2<UInt32>.self)
        for t in 0..<grid.count { entries[t] = SIMD2(grid.packed(t), 0) }
        // In a layered scrap the still part is the paper with the layers
        // under the open one (those over it are laid on top as it shows).
        let layers = shownLayers
        let still = layers == nil ? CARNET_COMPOSITE_PAPER : CARNET_COMPOSITE_PAPER | CARNET_COMPOSITE_LAYERS
        for (target, flags) in [(paperOnly, still), (marks, CARNET_COMPOSITE_CLEAR)] where withMarks || flags == still {
            var u = uniforms()
            u.tileCount = Int32(grid.count)
            u.flags = Self.printFlags(Int32(flags))
            u.layerOpacity = layerOpacity
            u.background = backgroundUniform(overlay: false)
            // Clipped to a layer that moves with it, it stays clipped (as
            // encodeComposite shows it; its tone comes after, so what is
            // clipped away can't be left faint for that to work on).
            if flags != still, let b = openClipBase, moveGroup.contains(b) {
                clipOpenLayer(&u, outside: layerTones[document.id] == nil ? 0.3 : 0)
            }
            setUniforms(enc, u)
            enc.setBuffer(list, offset: 0, index: Int(BUF_TILES))
            enc.setBuffer(wetFlagBuffers[0], offset: 0, index: Int(BUF_WET_FLAGS))
            enc.setTexture(paper, index: Int(TEX_PAPER))
            enc.setTexture(base, index: Int(TEX_BASE))
            enc.setTexture(surf, index: Int(TEX_SURF))
            enc.setTexture(oil, index: Int(TEX_OIL))
            enc.setTexture(ink, index: Int(TEX_INK))
            enc.setTexture(cField, index: Int(TEX_CFIELD))
            enc.setTexture(stain, index: Int(TEX_STAIN))
            enc.setTexture(lead, index: Int(TEX_LEAD))
            enc.setTexture(target, index: Int(TEX_DISPLAY))
            bindLayers(enc, flags == still ? layers : nil)
            dispatchTiles(enc, "k_composite", count: grid.count)
        }
        enc.endEncoding()
        movePaper = paperOnly
        moveMarks = marks
    }

    /// Moves the marks by `d` canvas pixels; the paper stays. Wet ink and
    /// paint dry first (as Dry), so only the dry layers move. One undo level
    /// holds the blocks that may hold marks and the blocks they land on.
    private func encodeMove(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                            by d: SIMD2<Int>, now: Double) {
        let w = canvasWidth, h = canvasHeight
        guard w > 0 else { return }
        let ratio = undoBlockSize / grid.side
        func block(ofTile t: Int) -> Int {
            ((t / grid.columns) / ratio) * blockGrid.columns + (t % grid.columns) / ratio
        }
        // Ink may have spread a little past the blocks its strokes touched:
        // take one block more around each.
        var held = contentBlocks.indices
        for t in inkTiles.candidates { held.append(block(ofTile: t)) }
        for t in oilTiles.indices { held.append(block(ofTile: t)) }
        pendingBlocks.clear()
        for b in held {
            let r = blockRegion(b)
            let x0 = r.origin.x, y0 = r.origin.y
            let rect = PixelRect(x0: x0, y0: y0, x1: x0 + r.size.width, y1: y0 + r.size.height)
            blockGrid.forEachTile(rect, margin: undoBlockSize) { pendingBlocks.insert($0) }
            let moved = PixelRect(x0: max(rect.x0 + d.x, 0), y0: max(rect.y0 + d.y, 0),
                                  x1: min(rect.x1 + d.x, w), y1: min(rect.y1 + d.y, h))
            if !moved.isEmpty { blockGrid.forEachTile(moved, margin: undoBlockSize) { pendingBlocks.insert($0) } }
        }
        let blocks = pendingBlocks.indices
        openUndoLevel()
        saveBlocks(cb: cb, compute: &compute)
        for b in blocks { contentBlocks.insert(b) }

        // Dry everything first.
        if compute == nil { compute = cb.makeComputeCommandEncoder()! }
        for t in inkTiles.candidates { oilTiles.insert(t) }
        let wetTiles = oilTiles.indices
        if !wetTiles.isEmpty { encodeDryAll(compute!, tiles: wetTiles) }
        encodeCoarseClear(compute!)
        inkTiles.reset()
        oilTiles.clear()
        compute?.endEncoding()
        compute = nil
        guard !blocks.isEmpty else { needsFullComposite = true; return }

        // The 16 px tiles of those blocks.
        var tiles: [UInt32] = []
        for b in blocks {
            let r = blockRegion(b)
            let rect = PixelRect(x0: r.origin.x, y0: r.origin.y,
                                 x1: r.origin.x + r.size.width, y1: r.origin.y + r.size.height)
            grid.forEachTile(rect) { tiles.append(grid.packed($0)) }
        }
        // Each layer is copied aside, then moved back in from the copy.
        // Uncovered pixels take the layer's cleared value (k_canvasClear).
        let wide = makeTexture(.rgba16Float, w, h)
        let narrow = makeTexture(.r16Float, w, h)
        let layers: [(MTLTexture, MTLTexture, SIMD4<Float>)] = [
            (base!, wide, SIMD4<Float>(1, 1, 1, 1)), (surf!, wide, .zero), (stain!, wide, .zero),
            (lead!, wide, .zero), (soluble!, narrow, .zero),
        ]
        for (layer, copy, cleared) in layers {
            let blit = cb.makeBlitCommandEncoder()!
            blit.copy(from: layer, to: copy)
            blit.endEncoding()
            let enc = cb.makeComputeCommandEncoder()!
            var u = uniforms()
            u.rectOrigin = SIMD2<Int32>(Int32(d.x), Int32(d.y))
            u.tool.color = cleared
            setUniforms(enc, u)
            upload(tiles, to: enc, index: Int(BUF_TILES))
            enc.setTexture(copy, index: Int(TEX_SHIFT_SRC))
            enc.setTexture(layer, index: Int(TEX_SHIFT_DST))
            dispatchTiles(enc, "k_shiftLayer", count: tiles.count)
            enc.endEncoding()
        }
        // Water-soluble pencil moves with the rest.
        for t in solubleTiles.indices {
            let x = (t % grid.columns) * grid.side + d.x, y = (t / grid.columns) * grid.side + d.y
            let rect = PixelRect(x0: max(x, 0), y0: max(y, 0), x1: min(x + grid.side, w), y1: min(y + grid.side, h))
            if !rect.isEmpty { grid.forEachTile(rect) { solubleTiles.insert($0) } }
        }
        needsFullComposite = true
    }

    // MARK: - Pieces

    /// Dries everything wet (as Dry) and saves into the newest undo level
    /// the blocks that changes and the blocks of `rect`.
    private func encodeDryEverything(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                                     saving rect: PixelRect) {
        for t in inkTiles.candidates { oilTiles.insert(t) }
        let wet = oilTiles.indices
        markBlocks(for: wet)
        if !rect.isEmpty { blockGrid.forEachTile(rect) { pendingBlocks.insert($0) } }
        for b in pendingBlocks.indices { contentBlocks.insert(b) }
        saveBlocks(cb: cb, compute: &compute)
        if compute == nil { compute = cb.makeComputeCommandEncoder()! }
        if !wet.isEmpty {
            encodeDryAll(compute!, tiles: wet)
            for t in wet { grid.addHalo(around: t, to: &dirty) }
        }
        encodeCoarseClear(compute!)
        inkTiles.reset()
        oilTiles.clear()
    }

    /// As encodeDryEverything, for a piece that keeps wet paint wet: only
    /// the ink dries.
    private func encodeDryInk(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                              saving rect: PixelRect) {
        let wet = inkTiles.candidates
        markBlocks(for: wet)
        if !rect.isEmpty { blockGrid.forEachTile(rect) { pendingBlocks.insert($0) } }
        for b in pendingBlocks.indices { contentBlocks.insert(b) }
        saveBlocks(cb: cb, compute: &compute)
        if compute == nil { compute = cb.makeComputeCommandEncoder()! }
        if !wet.isEmpty {
            encodeDryAll(compute!, tiles: wet, inkOnly: true)
            for t in wet { grid.addHalo(around: t, to: &dirty) }
        }
        encodeCoarseClear(compute!)
        // An ink brush can drag wet paint: its tiles may still hold some.
        for t in wet { oilTiles.insert(t) }
        inkTiles.reset()
    }

    /// Dries what a piece's lift or placing dries (see Piece.keepsPaintWet).
    private func encodeDry(for p: Piece, _ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?,
                           saving rect: PixelRect) {
        if p.keepsPaintWet {
            encodeDryInk(cb, compute: &compute, saving: rect)
        } else {
            encodeDryEverything(cb, compute: &compute, saving: rect)
        }
    }

    private func bindPiece(_ enc: MTLComputeCommandEncoder, _ p: Piece, at pose: PiecePose? = nil,
                           styled: Bool = false) {
        var P = pieceUniforms(p, at: pose, styled: styled)
        enc.setBytes(&P, length: MemoryLayout<CarnetPieceUniforms>.stride, index: Int(BUF_PIECE))
        var warp = pieceWarp(p, styled: styled)
        enc.setBytes(&warp, length: MemoryLayout<CarnetPieceWarp>.stride, index: Int(BUF_PIECE_WARP))
        let empty = emptyPiece ?? p.base
        enc.setTexture(p.base, index: Int(TEX_PIECE_BASE))
        enc.setTexture(p.surf ?? empty, index: Int(TEX_PIECE_SURF))
        enc.setTexture(p.stain ?? empty, index: Int(TEX_PIECE_STAIN))
        enc.setTexture(p.lead ?? empty, index: Int(TEX_PIECE_LEAD))
        enc.setTexture(p.oil ?? empty, index: Int(TEX_PIECE_OIL))
    }

    private func bindPieceCanvas(_ enc: MTLComputeCommandEncoder) {
        enc.setTexture(base, index: Int(TEX_BASE))
        enc.setTexture(surf, index: Int(TEX_SURF))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        enc.setTexture(lead, index: Int(TEX_LEAD))
        enc.setTexture(soluble, index: Int(TEX_SOLUBLE))
        enc.setTexture(oil, index: Int(TEX_OIL))
    }

    /// The scissors: one undo level opens, the ink dries (and, redrawing
    /// older drawings, the paint), and the marks inside the outline move
    /// from the canvas into the piece, wet paint and all.
    /// `completion` (when given) learns whether any marks were lifted.
    private func encodeLift(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?, piece p: Piece,
                            completion: ((Bool) -> Void)?) {
        guard let mask = p.mask, canvasWidth > 0 else {
            if let completion = completion { DispatchQueue.main.async { completion(false) } }
            return
        }
        let rect = PixelRect(x0: p.origin.x, y0: p.origin.y,
                             x1: p.origin.x + Int(p.size.x), y1: p.origin.y + Int(p.size.y))
        p.evictedUndo = undoStack.count >= maxUndo
        openUndoLevel()
        encodeDry(for: p, cb, compute: &compute, saving: rect)
        p.unsaved = undoStack.isEmpty
        grid.forEachTile(rect) {
            if solubleTiles.contains($0) { p.soluble = true }
            if oilTiles.contains($0) { p.oily = true }
        }

        let count = device.makeBuffer(length: 4, options: .storageModeShared)!
        count.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        let enc = compute!
        setUniforms(enc, uniforms())
        bindPiece(enc, p)
        enc.setBuffer(count, offset: 0, index: Int(BUF_COUNT))
        enc.setTexture(mask, index: Int(TEX_PIECE_MASK))
        bindPieceCanvas(enc)
        dispatchRect(enc, "k_liftPiece", width: rect.width, height: rect.height)
        grid.forEachTile(rect, margin: 1) { dirty.insert($0) }
        if let completion = completion {
            cb.addCompletedHandler { _ in
                let n = count.contents().load(as: UInt32.self)
                DispatchQueue.main.async { completion(n > 0) }
            }
        }
    }

    /// A pasted image's pixels become its piece.
    private func encodePieceImage(_ enc: MTLComputeCommandEncoder, piece p: Piece, image: MTLTexture) {
        var P = pieceUniforms(p)
        enc.setBytes(&P, length: MemoryLayout<CarnetPieceUniforms>.stride, index: Int(BUF_PIECE))
        enc.setTexture(image, index: Int(TEX_PIECE_IMAGE))
        enc.setTexture(p.base, index: Int(TEX_PIECE_BASE))
        dispatchRect(enc, "k_pieceFromImage", width: Int(p.size.x), height: Int(p.size.y))
    }

    /// Lays the piece on the canvas at `pose`. A lift adds to the undo
    /// level its lifting opened (Copy's put-back and the copy both go
    /// there); an image opens one (everything wet dries first, as for a
    /// lift).
    private func encodePlace(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?, piece p: Piece,
                             at pose: PiecePose, torn: Bool, mask: MTLTexture? = nil) {
        guard canvasWidth > 0 else { return }
        if p.isImage { openUndoLevel() }
        // Where it is placed (torn), with its color and repeats; put back
        // (Copy's original, Cancel), as it was.
        let rect = placedRect(p, at: pose, styled: torn)
        encodeDry(for: p, cb, compute: &compute, saving: rect)
        guard !rect.isEmpty else { return }
        var tiles: [UInt32] = []
        grid.forEachTile(rect) { tiles.append(grid.packed($0)) }
        let enc = compute!
        setUniforms(enc, uniforms())
        bindPiece(enc, p, at: pose, styled: torn)
        enc.setTexture(mask ?? (torn ? p.tear ?? untorn : untorn), index: Int(TEX_PIECE_TEAR))
        bindPieceCanvas(enc)
        upload(tiles, to: enc, index: Int(BUF_TILES))
        dispatchTiles(enc, "k_placePiece", count: tiles.count)
        if p.soluble { grid.forEachTile(rect) { solubleTiles.insert($0) } }
        // Its wet paint lands wet (and the sponge and Dry find it there).
        if p.oily { grid.forEachTile(rect) { oilTiles.insert($0) } }
        grid.forEachTile(rect, margin: 1) { dirty.insert($0) }
    }

    // MARK: - Stamps

    /// Presses a stamp onto the page (one step Undo takes back). Main thread.
    func printStamp(_ print: StampPrint) {
        guard replay == nil, canvasWidth > 0,
              let face = stampFaceTexture(print.face, across: print.side * document.scale) else { return }
        if strokes.isActive { strokeEnded(nil) }
        document.recordStamp(print, time: documentTime(wallClock()))
        enqueue(.stamp(press(print, scale: document.scale), face: face))
        needsPresent = true
    }

    private func press(_ p: StampPrint, scale k: Float) -> StampPress {
        StampPress(center: p.center * k, side: p.side * k, rotation: p.rotation, color: p.color,
                   ink: p.ink, seed: p.seed, refScale: k)
    }

    // MARK: - Imported brushes

    /// An imported brush's images by its id (the app's library, see
    /// ImportedBrushes), loaded when a stroke first needs them. Nil, or a
    /// brush no longer there: the round tip and the stand-in grain.
    static var tipImages: ((String) -> (shape: TipImage?, grain: TipImage?))?

    private struct TipTextures {
        var shape: MTLTexture?
        var grain: MTLTexture?
        /// The grain image's own width (TipImage.sourceWidth).
        var grainSource = 1
    }
    private var tipTextures: [String: TipTextures] = [:]

    /// Forgets a brush's images (it was deleted or imported again).
    func forgetTip(_ id: String) {
        tipTextures[id] = nil
        tipTextures[id + BrushTip.secondSuffix] = nil
    }

    /// Reads a brush's images now, so its first stroke does not wait for them.
    func prepareTip(_ id: String) {
        _ = textures(forTip: id)
        _ = textures(forTip: id + BrushTip.secondSuffix)
    }

    private func tipTexture(_ image: TipImage?) -> MTLTexture? {
        guard let im = image, im.width > 0, im.height > 0, im.pixels.count >= im.width * im.height else { return nil }
        // With its mip levels: it is stamped far smaller than it is.
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: im.width, height: im.height,
                                                         mipmapped: true)
        d.usage = [.shaderRead]
        #if os(macOS)
        d.storageMode = .managed
        #else
        d.storageMode = .shared
        #endif
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        im.pixels.withUnsafeBytes { b in
            t.replace(region: MTLRegionMake2D(0, 0, im.width, im.height), mipmapLevel: 0,
                      withBytes: b.baseAddress!, bytesPerRow: im.width)
        }
        // Committed before the buffer the stroke is being written to, so the
        // levels are there when it runs.
        if t.mipmapLevelCount > 1, let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: t)
            blit.endEncoding()
            cb.commit()
        }
        return t
    }

    private func textures(forTip id: String) -> TipTextures {
        if let t = tipTextures[id] { return t }
        let images = id.isEmpty ? nil : Self.tipImages?(id)
        let t = TipTextures(shape: tipTexture(images?.shape), grain: tipTexture(images?.grain),
                            grainSource: images?.grain?.sourceWidth ?? 1)
        tipTextures[id] = t
        return t
    }

    /// A new imported brush stroke: the next serial. The amounts start at
    /// none, and start again when the serials run out. A dual brush's
    /// second brush's amounts are made with its first stroke.
    private func nextTipStroke(dual: Bool = false) {
        tipSerial = tipSerial >= 65535 ? 0 : tipSerial
        let fresh = tipSerial == 0 || tipAmount == nil
        if fresh { tipAmount = makeTipAmount() }
        if dual && (fresh || tipAmount2 == nil) {
            // The primary serial guards both textures. No initial clear
            // of the mask or original is necessary.
            tipAmount2 = makeTexture(.r32Uint, canvasWidth, canvasHeight)
            if tipBase == nil {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                    width: canvasWidth, height: canvasHeight, mipmapped: false)
                desc.storageMode = .private
                desc.usage = [.shaderRead, .shaderWrite]
                // Fall back to incremental compositing on a tight budget.
                tipBase = device.makeTexture(descriptor: desc)
            }
        } else if fresh && tipAmount2 != nil {
            tipAmount2 = nil
            tipBase = nil
        }
        tipSerial += 1
    }

    /// The primary amount and serial texture, initially zero.
    private func makeTipAmount() -> MTLTexture {
        let tex = makeTexture(.r32Uint, canvasWidth, canvasHeight)
        // Cleared before any frame that draws with it (one queue, in order).
        let rowBytes = canvasWidth * 4
        if let zeros = device.makeBuffer(length: rowBytes * canvasHeight, options: .storageModePrivate),
           let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.fill(buffer: zeros, range: 0..<zeros.length, value: 0)
            blit.copy(from: zeros, sourceOffset: 0, sourceBytesPerRow: rowBytes,
                      sourceBytesPerImage: rowBytes * canvasHeight,
                      sourceSize: MTLSize(width: canvasWidth, height: canvasHeight, depth: 1),
                      to: tex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            blit.endEncoding()
            cb.commit()
        }
        return tex
    }

    /// Where a dual brush's second brush's dabs have got to in the stroke:
    /// the last of the first brush's dabs seen, and how far along the
    /// stroke (canvas px) its next dab goes.
    private struct SecondDabs {
        var last: Dab?
        var next: Float = 0
        var count: UInt32 = 0
    }

    /// A dual brush's second brush's dabs along the first's (`dabs`, the
    /// next of the stroke's): at its own spacing, of its own size as
    /// pressure makes it, each where the stroke was then (between the
    /// first's dabs, which follow it closely). It goes on from where the
    /// last call left it (tipSecond), so they are the same however the
    /// stroke is cut up.
    private func secondDabs(_ dabs: [Dab], tool t: ToolState, second: BrushTip) -> [Dab] {
        var out: [Dab] = []
        let radius = t.canvasRadius * second.sizeScale
        func step(_ d: Dab) -> Float {
            let p = d.pressure
            let size = second.dynamics?.diameterFraction(p, sensitivity: second.sizePressure)
                ?? (1 + (min(max(p, 0), 1) - 1) * min(max(second.sizePressure, 0), 1))
            let v = second.dynamics?.speedInput(d.speed, scale: t.resScale) ?? 0
            return max(0.5, second.spacing * 2 * max(radius * size, 0.5) * (second.dynamics?.spacingScale(p, v) ?? 1))
        }
        func emit(_ d: Dab) {
            var e = d
            // Its own dabs strew and turn apart from the first's.
            e.seed = (d.seed + 0.5).truncatingRemainder(dividingBy: 1)
            e.ds = step(d)
            out.append(e)
            tipSecond.count += 1
        }
        for d in dabs {
            guard let a = tipSecond.last else {
                emit(d)
                tipSecond.next = d.travel + step(d)
                tipSecond.last = d
                continue
            }
            let span = d.travel - a.travel
            if span > 1e-4 {
                while tipSecond.next <= d.travel {
                    let u = min(max((tipSecond.next - a.travel) / span, 0), 1)
                    var m = d
                    m.pos = a.pos + (d.pos - a.pos) * u
                    m.pressure = a.pressure + (d.pressure - a.pressure) * u
                    m.altitude = a.altitude + (d.altitude - a.altitude) * u
                    m.speed = a.speed + (d.speed - a.speed) * u
                    m.strokeTime = a.strokeTime + (d.strokeTime - a.strokeTime) * u
                    let dir = a.dir + (d.dir - a.dir) * u
                    m.dir = simd_length(dir) > 1e-6 ? simd_normalize(dir) : d.dir
                    let az = a.azimuth + (d.azimuth - a.azimuth) * u
                    m.azimuth = simd_length(az) > 1e-3 ? simd_normalize(az) : d.azimuth
                    m.travel = tipSecond.next
                    emit(m)
                    tipSecond.next += step(m)
                }
            }
            tipSecond.last = d
        }
        return out
    }

    /// k_tip's and k_invert's tip: its settings (BUF_TIP) and images
    /// (TEX_TIP_SHAPE, TEX_TIP_GRAIN; a blank stands in for any missing),
    /// and a dual brush's second brush's (BUF_TIP2, TEX_TIP_SHAPE2,
    /// TEX_TIP_GRAIN2). `secondPass`: the dabs are the second brush's.
    private func bindTip(_ t: ToolState, enc: MTLComputeCommandEncoder, secondPass: Bool = false) {
        let first = t.kind == .imported ? t.tip : nil
        var p = tipParams(first, tool: t)
        if let tip = first, tip.second != nil, !t.inverts {
            p.dualMode = tip.dualMode
            p.secondPass = secondPass ? 1 : 0
        }
        var p2 = tipParams(p.dualMode > 0 ? first?.second : nil, tool: t)
        // The second brush's own opacity goes into its dabs (secondPass);
        // the stroke's (the first's, at the Opacity slider) into what shows.
        p2.opacity = first?.second?.opacity ?? 1
        p2.secondPass = 1
        // Mask response depends on the operation combining the two tips.
        if p2.dynamics >= 2 { p2.dualMode = p.dualMode }
        // A Texturized grain lies still on the paper in each of its dabs.
        if p2.texturized > 0.5 { p2.texturized = 0; p2.grainMovement = 0 }
        p2.serial = p.serial
        if p.dynamics >= 2 && p.dualMode == Float(CARNET_TIP_DIVIDE) {
            // Divide exposes very fine grain at light pressure. Sample
            // both tips at the same relative magnification.
            p.grainScale *= 1.65
            p2.grainScale *= 1.65
        }
        enc.setBytes(&p, length: MemoryLayout<CarnetTipParams>.stride, index: Int(BUF_TIP))
        enc.setBytes(&p2, length: MemoryLayout<CarnetTipParams>.stride, index: Int(BUF_TIP2))
        let tex = first.map { textures(forTip: $0.id) }
        enc.setTexture(p.hasShape > 0.5 ? tex?.shape ?? untorn : untorn, index: Int(TEX_TIP_SHAPE))
        enc.setTexture(p.hasGrain > 0.5 ? tex?.grain ?? untorn : untorn, index: Int(TEX_TIP_GRAIN))
        let tex2 = p.dualMode > 0 ? first?.second.map { textures(forTip: $0.id) } : nil
        enc.setTexture(p2.hasShape > 0.5 ? tex2?.shape ?? untorn : untorn, index: Int(TEX_TIP_SHAPE2))
        enc.setTexture(p2.hasGrain > 0.5 ? tex2?.grain ?? untorn : untorn, index: Int(TEX_TIP_GRAIN2))
    }

    /// One brush's settings for k_tip (none: the defaults, drawing nothing
    /// odd), its images' sizes and its grain's scale at the tool's size.
    private func tipParams(_ brush: BrushTip?, tool t: ToolState) -> CarnetTipParams {
        var p = CarnetTipParams()
        p.opacity = 1
        p.roundness = 1
        p.grainScale = 1
        p.grainSize = SIMD2<Float>(1, 1)
        p.shapeSize = SIMD2<Float>(1, 1)
        p.grainBlend = 1
        p.flow = 1
        p.alphaThreshold = -1
        p.sizeScale = 1
        guard let tip = brush else { return p }
        let tex = textures(forTip: tip.id)
        let shape = tip.hasShape ? tex.shape : nil
        let grain = tip.hasGrain ? tex.grain : nil
        p.sizePressure = tip.sizePressure
        p.minSize = 0
        // The load is the brush's Opacity control.
        p.opacity = tip.opacity * min(max(t.load, 0), 1)
        p.opacityPressure = tip.opacityPressure
        p.rotation = tip.rotation
        p.angle = tip.angle
        p.azimuth = tip.azimuth ? 1 : 0
        p.scatter = tip.scatter
        p.jitter = tip.jitter
        p.shapeInvert = tip.shapeInvert ? 1 : 0
        p.hasShape = shape != nil ? 1 : 0
        p.hardness = tip.hardness
        p.grainDepth = tip.grainDepth
        p.grainMovement = tip.grainMovement
        p.grainInvert = tip.grainInvert ? 1 : 0
        p.hasGrain = grain != nil ? 1 : 0
        p.roundness = tip.roundness
        p.grainBlend = tip.grainBlend
        p.grainContrast = tip.grainContrast
        p.grainBrightness = tip.grainBrightness
        p.flow = tip.flow
        p.flowPressure = tip.flowPressure
        p.maxTransfer = tip.maxTransfer ? 1 : 0
        p.modulated = tip.modulated ? 1 : 0
        p.wetEdges = tip.wetEdges
        p.texturized = tip.texturized ? 1 : 0
        p.bleedPressure = tip.bleedPressure
        p.opacityJitter = tip.opacityJitter
        p.serial = Float(tipSerial)
        p.alphaThreshold = tip.alphaThreshold ?? -1
        p.sizeJitter = tip.sizeJitter
        p.sizeScale = tip.sizeScale
        p.speedOpacity = tip.speedOpacity
        // Legacy strokes saturate at 2400 reference pixels/s. New tips
        // use a continuous speed response in reference pixels/s.
        p.speedFull = 2400 * t.resScale
        if let dynamics = tip.dynamics {
            p.dynamics = dynamics.version
            p.roundnessMinimum = dynamics.roundnessMinimum
            p.depthJitter = dynamics.depthJitter
            p.depthMinimum = dynamics.depthMinimum
            // The uploaded radius fraction and centre already include jitter.
            p.sizePressure = 1
            p.sizeJitter = 0
            p.jitter = 0
            p.speedFull = (dynamics.version >= 3 ? 4500 : dynamics.version >= 2 ? 460 : 600) * t.resScale
            if dynamics.version >= 2 && !tip.texturized {
                // Cropped grain rolls over the page at maximum Movement.
                // Grain following brush size moves with the stamp instead.
                let movement = tip.grainMovement
                p.grainMovement = (1 - movement) + (2 * movement - 1) * tip.grainFollow
            }
            p.flipJitterX = dynamics.flipX ? 1 : 0
            p.flipJitterY = dynamics.flipY ? 1 : 0
            p.wetMix = dynamics.wetMix
            // In recursive modes the brush's maximum limits individual
            // deposits. The user's Opacity slider still caps the stroke.
            p.dabOpacity = 1
            if dynamics.recursive && !tip.maxTransfer && !tip.id.hasSuffix(BrushTip.secondSuffix) {
                p.dabOpacity = tip.opacity
                p.opacity = min(max(t.load, 0), 1)
            }
            if dynamics.offsetJitter && !tip.texturized {
                // One phase per stroke, including across redraws and batches.
                let seed = t.seed + (tip.id.hasSuffix(BrushTip.secondSuffix) ? 0.5 : 0)
                p.grainOffset = SIMD2((seed * 37).truncatingRemainder(dividingBy: 1),
                                      (seed * 97).truncatingRemainder(dividingBy: 1))
            }
        }
        if let s = shape { p.shapeSize = SIMD2<Float>(Float(s.width), Float(s.height)) }
        if let g = grain {
            p.grainSize = SIMD2<Float>(Float(g.width), Float(g.height))
            // Grain pixels follow the strokes' scale, as the tip's size
            // does; an image made smaller to be kept, its own pixels.
            p.grainScale = tip.grainPixel(radius: t.radius * tip.sizeScale * (tip.dynamics?.slowSize ?? 1),
                                          width: tex.grainSource) * t.resScale
                * Float(tex.grainSource) / Float(g.width)
        }
        return p
    }

    /// A stamp's face as the GPU samples it: one channel, 1 where the
    /// rubber stands (the dark of the picture). `across`: the canvas pixels
    /// it prints over. Printed at much less than its own size it is scaled
    /// down here first, to two of its pixels a canvas pixel (k_stamp's four
    /// taps average that many, and would skip over any more).
    private func stampFaceTexture(_ face: PlacedImage, across: Float) -> MTLTexture? {
        var w = face.width, h = face.height
        guard w > 0, h > 0, across.isFinite else { return nil }
        if across * 2.2 < Float(w) {
            let small = max(Int((across * 2).rounded(.up)), 8)
            h = max(h * small / w, 1)
            w = small
        }
        if let f = stampFace, f.texture.width == w, f.texture.height == h, f.data == face.data { return f.texture }
        guard let source = CGImageSourceCreateWithData(Data(face.data) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = gray.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // See-through counts as paper.
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        for i in gray.indices { gray[i] = 255 - gray[i] }
        guard let t = gray.withUnsafeBytes({ b in
            uploadedTexture(.r8Unorm, w, h, bytes: b.baseAddress!, bytesPerRow: w)
        }) else { return nil }
        stampFace = (face.data, t)
        return t
    }

    /// The stamp: one undo level opens, the ink dries (wet paint stays
    /// wet), and the rubber's shape goes into the stain, flat (k_stamp).
    /// The press's ink, lean and seed are kept in the document but no
    /// longer change the print.
    /// `opensLevel`: false for a pattern's further copies of one press,
    /// which Undo takes back with the first.
    private func encodeStamp(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?, _ s: StampPress,
                             face: MTLTexture, opensLevel: Bool = true) {
        guard canvasWidth > 0, s.side > 0, s.side.isFinite, s.rotation.isFinite,
              s.center.x.isFinite, s.center.y.isFinite else { return }
        if opensLevel { openUndoLevel() }
        // The turned square, and a little past it for its edge.
        let turned = s.linear.isIdentity ? 0.5 * (abs(cos(s.rotation)) + abs(sin(s.rotation))) : Float(0.71)
        let reach = s.side * turned + 4 * s.refScale + 2
        let rect = PixelRect(x0: max(0, Int((s.center.x - reach).rounded(.down))),
                             y0: max(0, Int((s.center.y - reach).rounded(.down))),
                             x1: min(canvasWidth, Int((s.center.x + reach).rounded(.up))),
                             y1: min(canvasHeight, Int((s.center.y + reach).rounded(.up))))
        encodeDryInk(cb, compute: &compute, saving: rect)
        guard !rect.isEmpty else { return }
        var tiles: [UInt32] = []
        grid.forEachTile(rect) { tiles.append(grid.packed($0)) }
        let enc = compute!
        setUniforms(enc, uniforms())
        // Canvas pixels to face pixels, turned back by the stamp's turn.
        let k = s.side / Float(face.width)
        let c = cos(s.rotation), sn = sin(s.rotation)
        var S = CarnetStampUniforms()
        S.center = s.center
        S.axisX = s.linear.apply(SIMD2<Float>(c, sn)) / k
        S.axisY = s.linear.apply(SIMD2<Float>(-sn, c)) / k
        S.size = SIMD2<Float>(Float(face.width), Float(face.height))
        let density = SIMD3<Float>(-log(max(s.color.x, 0.003)), -log(max(s.color.y, 0.003)), -log(max(s.color.z, 0.003)))
        let lum = 0.2126 * s.color.x + 0.7152 * s.color.y + 0.0722 * s.color.z
        let t = min(max((lum - 0.06) / (0.80 - 0.06), 0), 1)
        S.density = SIMD4<Float>(density.x, density.y, density.z, t * t * (3 - 2 * t))
        // The hand leans a little, a different way each press.
        let lean = s.seed * 37.7
        S.tilt = SIMD2<Float>(cos(lean), sin(lean)) * (0.08 + 0.1 * (s.seed * 13.1).truncatingRemainder(dividingBy: 1))
        S.ink = s.ink
        S.seed = s.seed
        S.refScale = s.refScale
        S.faceScale = Float(face.width) / (s.side / s.refScale)
        enc.setBytes(&S, length: MemoryLayout<CarnetStampUniforms>.stride, index: Int(BUF_STAMP))
        enc.setTexture(face, index: Int(TEX_STAMP_FACE))
        enc.setTexture(stain, index: Int(TEX_STAIN))
        upload(tiles, to: enc, index: Int(BUF_TILES))
        dispatchTileRows(enc, "k_stamp", count: tiles.count)
        grid.forEachTile(rect, margin: 1) { dirty.insert($0) }
    }

    /// A lift taken back: its undo level is undone, which also brings back
    /// the paint the lift dried (and takes away Copy's put-back). Without
    /// one (undo storage ran out), the piece goes back where it came from,
    /// unless Copy already put it there.
    private func encodePieceAbort(_ cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?, piece p: Piece,
                                  now: Double) {
        if p.unsaved || undoStack.isEmpty {
            if !p.copied { encodePlace(cb, compute: &compute, piece: p, at: p.start, torn: false) }
            return
        }
        compute?.endEncoding()
        compute = nil
        undoLast(cb, now: now)
        // Opening the lift's level let go of the oldest; the document,
        // which never recorded the lift, lets go of its oldest too.
        if p.evictedUndo { document.dropOldestUndo() }
    }

    // MARK: - Undo

    // Bytes per pixel and order match the private canvas textures above.
    private var undoLayers: [(texture: MTLTexture, bytes: Int)] {
        [(base, 8), (surf, 8), (oil, 8), (ink, 8), (stain, 8), (lead, 8), (soluble, 2)]
    }

    private func markBlocks(for tiles: [Int]) {
        pendingBlocks.clear()
        let ratio = undoBlockSize / grid.side
        for i in tiles {
            let x = (i % grid.columns) / ratio, y = (i / grid.columns) / ratio
            pendingBlocks.insert(y * blockGrid.columns + x)
        }
    }

    /// Less than 300 MB left before iPadOS would stop the app.
    private static var memoryIsShort: Bool {
        #if os(iOS)
        return os_proc_available_memory() < 300 << 20
        #else
        return false
        #endif
    }

    private func openUndoLevel() {
        // Something new: what was undone can't come back.
        if !redoStack.isEmpty {
            dropRedo()
            document.clearRedo()
        }
        if undoStack.count >= maxUndo { recycle(undoStack.removeFirst()) }
        undoStack.append(UndoLevel(blocks: Array(repeating: nil, count: blockGrid.count)))
    }

    private func saveBlocks(cb: MTLCommandBuffer, compute: inout MTLComputeCommandEncoder?) {
        guard !undoStack.isEmpty else { return }
        let level = undoStack.count - 1
        var blit: MTLBlitCommandEncoder?
        let layers = undoLayers
        for block in pendingBlocks.indices where undoStack[level].blocks[block] == nil {
            if blit == nil {
                compute?.endEncoding()
                compute = nil
                blit = cb.makeBlitCommandEncoder()!
            }
            // Full-size blocks so any spare fits any block, edge blocks included.
            let bytes = layers.reduce(0) { $0 + $1.bytes } * undoBlockSize * undoBlockSize
            guard let buffer = spareBlocks.popLast() ?? device.makeBuffer(length: bytes, options: .storageModePrivate) else {
                // An incomplete snapshot cannot be restored safely.
                undoStack.forEach(recycle)
                undoStack.removeAll()
                dropRedo()
                document.dropOldestUndo(Int.max)
                document.clearRedo()
                break
            }
            undoStack[level].saved.append(block)
            undoStack[level].blocks[block] = buffer
            undoStack[level].bytes += bytes
            transferBlock(block, buffer: buffer, layers: layers, blit: blit!, restore: false)
        }
        blit?.endEncoding()
        // Over budget: let go of the oldest levels, and tell the document,
        // whose undoable events match these levels oldest to newest.
        // Short of memory, they are freed rather than kept as spares.
        var total = undoStack.reduce(0) { $0 + $1.bytes }
        // Redo's copies go first.
        if !redoStack.isEmpty, Self.memoryIsShort || total + redoStack.reduce(0, { $0 + $1.bytes }) > undoBudget {
            dropRedo()
            document.clearRedo()
        }
        while undoStack.count > 1 {
            let short = Self.memoryIsShort
            guard short || total > undoBudget else { break }
            let oldest = undoStack.removeFirst()
            total -= oldest.bytes
            if short { spareBlocks.removeAll() } else { recycle(oldest) }
            document.dropOldestUndo()
        }
    }

    private func blockRegion(_ block: Int) -> (origin: MTLOrigin, size: MTLSize) {
        let x = (block % blockGrid.columns) * undoBlockSize
        let y = (block / blockGrid.columns) * undoBlockSize
        return (MTLOrigin(x: x, y: y, z: 0),
                MTLSize(width: min(undoBlockSize, canvasWidth - x),
                        height: min(undoBlockSize, canvasHeight - y), depth: 1))
    }

    private func transferBlock(_ block: Int, buffer: MTLBuffer, offset start: Int = 0,
                               layers: [(texture: MTLTexture, bytes: Int)],
                               blit: MTLBlitCommandEncoder, restore: Bool) {
        let region = blockRegion(block)
        var offset = start
        for layer in layers {
            let stride = undoBlockSize * layer.bytes
            let bytes = stride * region.size.height
            if restore {
                blit.copy(from: buffer, sourceOffset: offset, sourceBytesPerRow: stride, sourceBytesPerImage: bytes,
                          sourceSize: region.size, to: layer.texture, destinationSlice: 0, destinationLevel: 0,
                          destinationOrigin: region.origin)
            } else {
                blit.copy(from: layer.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: region.origin,
                          sourceSize: region.size, to: buffer, destinationOffset: offset,
                          destinationBytesPerRow: stride, destinationBytesPerImage: bytes)
            }
            offset += bytes
        }
    }

    /// Undo: the newest level's blocks go back as they were. With
    /// `keepRedo` (the user's Undo, not a lift taken back), those blocks
    /// as they are now are kept first, for Redo.
    private func undoLast(_ cb: MTLCommandBuffer, now: Double, keepRedo: Bool = false) {
        guard let level = undoStack.popLast() else { return }
        if keepRedo {
            if let back = copyBlocks(level.saved, cb: cb) {
                redoStack.append(back)
            } else {
                dropRedo()
                document.clearRedo()
            }
        }
        restoreBlocks(of: level, cb: cb, now: now)
        // The restore copies are encoded before these buffers can be reused.
        recycle(level)
    }

    /// Redo: the blocks the latest Undo restored go back to how they were
    /// before it, and an undo level holding them as they are now opens
    /// again (the document has put the event back as undoable).
    private func redoLast(_ cb: MTLCommandBuffer, now: Double) {
        guard let level = redoStack.popLast() else { return }
        if let back = copyBlocks(level.saved, cb: cb) {
            if undoStack.count >= maxUndo { recycle(undoStack.removeFirst()) }
            undoStack.append(back)
        } else {
            // No room to keep Undo in step: none of it is kept.
            undoStack.forEach(recycle)
            undoStack.removeAll()
            document.dropOldestUndo(Int.max)
        }
        restoreBlocks(of: level, cb: cb, now: now)
        recycle(level)
    }

    private func dropRedo() {
        redoStack.forEach(recycle)
        redoStack.removeAll()
    }

    /// A level holding `blocks` of the canvas as they are now; nil when
    /// there is no memory for it.
    private func copyBlocks(_ blocks: [Int], cb: MTLCommandBuffer) -> UndoLevel? {
        var level = UndoLevel(blocks: Array(repeating: nil, count: blockGrid.count))
        let layers = undoLayers
        let bytes = layers.reduce(0) { $0 + $1.bytes } * undoBlockSize * undoBlockSize
        for block in blocks where level.blocks[block] == nil {
            guard let buffer = spareBlocks.popLast() ?? device.makeBuffer(length: bytes, options: .storageModePrivate) else {
                recycle(level)
                return nil
            }
            level.saved.append(block)
            level.blocks[block] = buffer
            level.bytes += bytes
        }
        guard !level.saved.isEmpty, let blit = cb.makeBlitCommandEncoder() else { return level }
        for block in level.saved {
            transferBlock(block, buffer: level.blocks[block]!, layers: layers, blit: blit, restore: false)
        }
        blit.endEncoding()
        return level
    }

    /// Copies a level's blocks back onto the canvas (in an encoder of its
    /// own, after any copy just made of the same blocks).
    private func restoreBlocks(of level: UndoLevel, cb: MTLCommandBuffer, now: Double) {
        guard !level.saved.isEmpty else { return }
        let layers = undoLayers
        let blit = cb.makeBlitCommandEncoder()!
        for block in level.saved {
            transferBlock(block, buffer: level.blocks[block]!, layers: layers, blit: blit, restore: true)
            // Restored blocks may contain wet oil or an earlier ink state.
            // Seed them until fresh feedback arrives and repaint the lighting halo.
            let region = blockRegion(block)
            let rect = PixelRect(x0: region.origin.x, y0: region.origin.y,
                                 x1: region.origin.x + region.size.width, y1: region.origin.y + region.size.height)
            grid.forEachTile(rect) { inkTiles.markFresh($0, now: now); oilTiles.insert($0) }
            grid.forEachTile(rect, margin: 1) { dirty.insert($0) }
        }
        blit.endEncoding()
    }

    // MARK: - Saved canvas

    private func encodeSnapshot(_ cb: MTLCommandBuffer, completion: @escaping (UUID, CanvasSnapshot?) -> Void) {
        let doc = document
        let id = doc.id
        func fail() { DispatchQueue.main.async { completion(id, nil) } }
        guard canvasWidth > 0, replay == nil, !strokes.isActive, !strokes.hasPendingDabs, moveShift == nil,
              piece == nil else {
            fail(); return
        }
        // The blocks that may hold marks, wet paint or pencil.
        let ratio = undoBlockSize / grid.side
        func block(ofTile t: Int) -> Int {
            ((t / grid.columns) / ratio) * blockGrid.columns + (t % grid.columns) / ratio
        }
        var held = Set(contentBlocks.indices)
        for t in inkTiles.candidates { held.insert(block(ofTile: t)) }
        for t in oilTiles.indices { held.insert(block(ofTile: t)) }
        for t in solubleTiles.indices { held.insert(block(ofTile: t)) }
        let blocks = held.sorted()
        let layers = undoLayers
        let layerBytes = layers.reduce(0) { $0 + $1.bytes }
        let blockBytes = layerBytes * undoBlockSize * undoBlockSize
        let coarseRow = CanvasSnapshot.coarseRowBytes(coarseW)
        let coarseBytes = coarseRow * coarseH
        let total = blocks.count * blockBytes + 2 * coarseBytes
        guard layerBytes == Self.undoLayerBytes, total <= maxSnapshotBytes,
              let buffer = device.makeBuffer(length: total, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { fail(); return }
        for (i, b) in blocks.enumerated() {
            transferBlock(b, buffer: buffer, offset: i * blockBytes, layers: layers, blit: blit, restore: false)
        }
        let coarseStart = blocks.count * blockBytes
        for (j, tex) in [cWater!, cField!].enumerated() {
            blit.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: coarseW, height: coarseH, depth: 1), to: buffer,
                      destinationOffset: coarseStart + j * coarseBytes, destinationBytesPerRow: coarseRow,
                      destinationBytesPerImage: coarseBytes)
        }
        blit.endEncoding()
        var snap = CanvasSnapshot(modified: doc.modified.timeIntervalSince1970, eventCount: doc.events.count,
                                  width: canvasWidth, height: canvasHeight, blockSize: undoBlockSize,
                                  layerBytes: layerBytes, coarseW: coarseW, coarseH: coarseH,
                                  surface: surface.rawValue, wet: inkTiles.isActive,
                                  blocks: blocks.map { UInt32($0) },
                                  solubleTiles: solubleTiles.indices.map { UInt32($0) },
                                  oilTiles: oilTiles.indices.map { UInt32($0) }, payload: Data())
        cb.addCompletedHandler { _ in
            // The payload reads the shared buffer in place; it keeps the buffer alive.
            snap.payload = Data(bytesNoCopy: buffer.contents(), count: total, deallocator: .custom { _, _ in
                _ = buffer
            })
            DispatchQueue.main.async { completion(id, snap) }
        }
    }

    /// Copies a saved canvas into the cleared layers (see `open`); false if
    /// it could not be (nothing was copied).
    private func encodeRestore(_ cb: MTLCommandBuffer, _ snap: CanvasSnapshot, now: Double) -> Bool {
        let layers = undoLayers
        let blockBytes = snap.blockBytes
        guard snap.payload.count == snap.expectedPayload, snap.payload.count > 0,
              let buffer = snap.payload.withUnsafeBytes({ raw in
                  device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
              }),
              let blit = cb.makeBlitCommandEncoder() else { return false }
        for (i, b) in snap.blocks.enumerated() where Int(b) < blockGrid.count {
            let block = Int(b)
            transferBlock(block, buffer: buffer, offset: i * blockBytes, layers: layers, blit: blit, restore: true)
            contentBlocks.insert(block)
            if snap.wet {
                // Wet ink resumes drying where it was left.
                let region = blockRegion(block)
                let rect = PixelRect(x0: region.origin.x, y0: region.origin.y,
                                     x1: region.origin.x + region.size.width, y1: region.origin.y + region.size.height)
                grid.forEachTile(rect) { inkTiles.markFresh($0, now: now) }
            }
        }
        let coarseStart = snap.blocks.count * blockBytes
        let coarseRow = CanvasSnapshot.coarseRowBytes(coarseW)
        for (j, tex) in [cWater!, cField!].enumerated() {
            blit.copy(from: buffer, sourceOffset: coarseStart + j * snap.coarseBytes, sourceBytesPerRow: coarseRow,
                      sourceBytesPerImage: snap.coarseBytes, sourceSize: MTLSize(width: coarseW, height: coarseH, depth: 1),
                      to: tex, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        blit.endEncoding()
        for t in snap.solubleTiles where Int(t) < grid.count { solubleTiles.insert(Int(t)) }
        for t in snap.oilTiles where Int(t) < grid.count { oilTiles.insert(Int(t)) }
        return true
    }
}

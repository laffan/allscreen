// CanvasViewController.swift
//
// Full-screen canvas with a bar on top:
//   ‹ (the projects) | ☰ (Paste, Export, Clear), the color groups (a
//   dropdown: see ColorGroupsPanel.swift) and the open/redraw progress
// and a sidebar on the left edge: Move, one icon per tool with the
// selected tool's settings in a tray joined under it (hold one and slide
// up or down to change it; the ink brush's include the dry time and Dry),
// and below them the saved presets (+ saves the current tool). Hold a
// preset to put the presets in order or delete it.
// Every brush marks in black; a layer's marks print in its color
// group's color (see the composite in Kernels.metal).
// Two fingers slide the page on the screen (zoomed in, they move the
// view over it), or twist to turn it; a two-finger tap undoes. Zoom,
// under Move, shows the page at 2x.
// Projects save themselves a moment after each change (DocumentLibrary).

import ImageIO
import MetalKit
import simd
import UIKit
import UniformTypeIdentifiers
#if os(iOS)
import os
#endif

final class CanvasViewController: UIViewController {

    private struct ToolPrefs {
        var radius: Float
        var load: Float
        var water: Float = 0
        var presence: Float = 0.5
        var paintDensity: Float = 0.5
        /// Pencil: a water-soluble lead.
        var soluble = false
        /// Marker: a chisel nib, following the Pencil's lean; otherwise the
        /// nib sits square across the stroke.
        var chisel = false
        /// Pencil: its grade's hardness (PencilGrade), 0 = 8B ... 1 = 6H.
        var hardness: Float = PencilGrade.defaultHardness
        var color: UIColor
    }

    private var renderer: Renderer?
    private var canvasView: CanvasView?

    private static let toolNames: [ToolKind: String] = [.ink: "Ink brush", .pencil: "Pencil", .oil: "Oil",
                                                        .marker: "Marker",
                                                        .imported: "Imported brush"]
    /// The tools, top to bottom in the sidebar. (The sponge was taken out;
    /// the engine keeps it so drawings with its strokes still redraw.)
    private static let toolOrder: [ToolKind] = [.pencil, .ink, .marker, .oil]
    /// The brush palette's buttons, one per tool.
    private var paletteButtons: [ToolKind: UIButton] = [:]
    /// The current tool inverted, picked with a double tap on the Pencil's
    /// barrel: every brush, exactly as it is set, takes marks away instead
    /// of laying them down (k_invert), whatever kind of mark they are.
    /// Choosing a tool goes back to drawing with it.
    private var erasing = false
    /// The brushes imported from Procreate, under the presets: each a tool
    /// button with a stroke of it (ToolArt.preview), all on one sheet of
    /// paper (PaperStrip), in the user's order; and the one the imported
    /// tool paints with.
    private let importedSection = BarView()
    private let importedList = JiggleList(axis: .vertical, inset: .zero)
    private var importedButtons: [String: UIButton] = [:]
    /// Their presets (+ in their settings), under them on a sheet of paper
    /// of their own: each a stroke of its brush at its size and opacity.
    private let importedPresetSection = BarView()
    private let importedPresetList = JiggleList(axis: .vertical, inset: .zero)
    private var importedPresetButtons: [(preset: ImportedBrushes.Preset, button: UIButton)] = []
    private var currentImportedTip: BrushTip?
    /// The Import Brush sheet, while it is up.
    private weak var importSheet: ImportBrushViewController?
    private var lastPencilTap: TimeInterval = 0
    /// What VoiceOver calls a tool while it is inverted.
    private static func eraseName(_ kind: ToolKind) -> String {
        "\(toolNames[kind] ?? "Tool"), inverted to erase"
    }
    // The selected tool's settings, shown under its icon in the sidebar.
    /// An imported brush's name, over its settings.
    private let tipNameLabel = UILabel()
    private let sizeScrub = ScrubControl(title: "Size")
    private let loadScrub = ScrubControl(title: "Load")
    private let densityScrub = ScrubControl(title: "Density")
    /// Pencil: its grade, soft (8B) to hard (6H), in steps of one grade.
    private let gradeScrub = ScrubControl(title: "Grade")
    // Pencil: a water-soluble lead.
    private let solubleButton = UIButton(type: .system)
    // Marker: a chisel nib.
    private let chiselButton = UIButton(type: .system)
    // Ink: how long a typical stroke stays wet, and Dry (everything, now).
    private let dryTimeScrub = ScrubControl(title: "Dry time")
    private let dryButton = UIButton(type: .system)
    private static let dryTimeRange: ClosedRange<Float> = 1...120
    private let toolOptions = UIStackView()
    /// The tray under the selected tool's icon that holds its settings.
    private let toolTray = UIView()
    /// The sidebar's buttons (Move, Cut and the tools, in the order they
    /// were put in) with the tray under the selected tool; hold one to put
    /// them in order.
    private let toolList = JiggleList(axis: .vertical, inset: .zero)
    private var toolColumn: UIStackView { toolList.stack }
    /// Each sidebar button by its name in the saved order.
    private var sidebarButtons: [String: UIButton] = [:]
    /// The pictured buttons (the tools and Cut): each one's height, and
    /// what its picture was last drawn for.
    private var artHeights: [ObjectIdentifier: NSLayoutConstraint] = [:]
    private var artDrawn: [ObjectIdentifier: String] = [:]
    /// The color the presets' pictures were last drawn in.
    private var presetArtColor: SIMD3<Float>?
    /// The selected tool's settings are folded away (by tapping the tool
    /// again, or by using a preset); its presets still show.
    private var optionsCollapsed = false
    /// Each brush's presets: their places in `presets`, top to bottom.
    private var shownPresets: [ToolKind: [Int]] = [:]
    /// Each brush's presets, pictures of it in a column of their own under
    /// it (under its settings while it is selected), whichever tool is in use.
    private var presetLists: [ToolKind: JiggleList] = [:]
    private var presetTrays: [ToolKind: UIView] = [:]
    /// The settings tray's own stack (its margins change as presets join it).
    private let toolTrayStack = UIStackView()
    /// + at the foot of a brush's settings: saves it as a preset.
    private let addPresetButton = UIButton(type: .system)
    // The guide's tray, under the Ruler while a guide shows: its Type.
    private let guideTray = UIView()
    private let guideTypeButton = UIButton(type: .system)
    /// Cut's tray, under the scissors while Cut is on: the shape it
    /// selects (lasso, rectangle, ellipse, polygon) and Invert.
    private let selectTray = UIView()
    private let selectShapeButton = UIButton(type: .system)
    private let selectInvertButton = UIButton(type: .system)
    private static let selectShapeKey = "selectShape"
    // The stamp (see Stampbox): the button, its setting (which stamp,
    // drawn as a small picture of it; it always prints at full ink), and
    // the stamp floating over the page while it is selected.
    private var stampButton = UIButton()
    private let stampScrub = ScrubControl(title: "Stamp")
    private let randomTurnButton = UIButton(type: .system)
    private let tapModeButton = UIButton(type: .system)
    private let stampOverlay = StampOverlay()
    /// The stamp tool: the Pencil and fingers move, turn and print the
    /// stamp instead of drawing. The brush stays selected underneath.
    private var stampMode = false
    /// Text: a tap sets new text there, or edits the text layer under it.
    /// The brush stays selected underneath.
    private var textMode = false
    private var textButton = UIButton()
    /// Text being set (textEditor): the text layer it is (nil: new text,
    /// a layer once Done) and its text as it was.
    private var textEdit: (id: UUID?, was: TextLayer?)?
    /// The text layer whose picture is kept from under the canvas while
    /// its text is set, until its new picture is drawn.
    private var textHidden: UUID?
    private let textEditor = TextEditorOverlay()
    /// Each picture or text layer's latest picture being drawn
    /// (redrawLayerPicture): an older one finishing later is not kept.
    private var pictureRuns: [UUID: Int] = [:]
    /// Picks font files for the font library (Import Font…).
    private let fontImporter = FontImporter()
    /// A brush (not Move, Cut, the stamp, Fill or Text) is in use.
    private var brushActive: Bool { !moveMode && !cutMode && !stampMode && !textMode }
    /// The current paper, for the pencil and ink presets to lie on.
    // The sidebar runs on a rail of its own from the top bar's bottom edge
    // to the bottom of the screen, slid up and down by dragging it; nil
    // offset: centred, as it starts. Nothing else is laid out from it.
    private let sidebarClip = PassThroughView()
    /// Move, Zoom and the rest, over the tools.
    private let viewTray = UIView()
    /// Slides the sidebar, from anywhere on it but a setting.
    private let sidebarPan = UIPanGestureRecognizer()
    private var sidebarArea: UILayoutGuide?
    private var sidebarOffset: CGFloat?
    private var sidebarTop: NSLayoutConstraint?
    /// Hidden, the sidebar is off the screen's left edge (setSidebarHidden).
    private var sidebarHidden = false
    private var sidebarLeading: NSLayoutConstraint?
    private let sidebarToggle = SidebarToggle()
    private var sidebarToggleLeading: NSLayoutConstraint?
    /// Slides the sidebar by a trackpad or a mouse's wheel.
    private let sidebarScroll = UIPanGestureRecognizer()
    private var sidebarDragStart: CGFloat = 0
    private static let sidebarOffsetKey = "SidebarTop"
    /// The brushes used last, in a list from the clock beside the presets' +.
    private var recentBrushes: [ToolPreset] = []
    private let recentBrushButton = UIButton(type: .system)
    // Presets: saved tools, below the tools.
    private var presets: [ToolPreset] = []
    /// Catches a touch outside the lists being put in order.
    private var reorderCatcher: UIControl?
    private var reorderScope: ReorderScope?
    /// While the sidebar is being put in order, where its top is held (it
    /// is neither centred nor kept to its limits meanwhile), how far that
    /// is from where it was, and whether it was slid since.
    private var sidebarHeld: CGFloat?
    private var sidebarShift: CGFloat = 0
    private var reorderSlid = false
    // The active brushes (see ActiveTray): what is in the tray and where it
    // is, the tray, its dock in the sidebar, and the one in hand (nil: the
    // tool in use is the sidebar's own).
    private var active = ActiveSet()
    private var savedActive = ActiveSet()
    /// The saved sets of them (the one in the tray too, as it was when it
    /// was put there).
    private var activeSets: [SavedActiveSet] = []
    private let activeSection = BarView()
    private let activeDock = ActiveDock()
    private let activeTray = ActiveTrayView()
    private let activeLayer = PassThroughView()
    private var activeInHand: UUID?
    private var activeButtons: [UUID: UIButton] = [:]
    private var activeChips: [UIButton] = []
    private var activeX: NSLayoutConstraint?
    private var activeY: NSLayoutConstraint?
    private var activeDocked: [NSLayoutConstraint] = []
    private var dockFollows: NSLayoutConstraint?
    private var dockAway: NSLayoutConstraint?
    private let activeTrayPan = UIPanGestureRecognizer()
    /// Where the tray was as a drag of it began (nil: not being dragged),
    /// whether it is near enough its dock to go in, and whether the drag
    /// slides the sidebar instead.
    private var activeDragStart: CGPoint?
    private var activeNearDock = false
    private var activeSlidesSidebar = false
    /// Pulls a brush out of the sidebar, to the right.
    private let toolPull = UIPanGestureRecognizer()
    private var colorPulls: [UIPanGestureRecognizer] = []
    private var pulling: Pull?
    private let errorLabel = UILabel()

    private let progressLabel = UILabel()
    /// The project's print size ("11 × 17 in · 300 dpi"), at the top of
    /// the menu.
    private var documentInfo = ""
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private var editButtons: [UIButton] = []
    /// Off while a project opens: no undo then.
    private var editsEnabled = true
    /// The top bar's menu: Paste, Export, Clear.
    private var menuButton = UIButton()
    private var docsButton = UIButton()
    private var backgroundButton = UIButton()
    // The top bar and sidebar: the canvas is fitted beside them, not under.
    private weak var topPanel: UIView?
    private weak var sidebarView: UIView?
    private weak var topRowView: UIView?
    private weak var navView: UIView?
    /// Space between the canvas and the bars, and the screen's edges.
    private static let canvasMargin: CGFloat = 15
    private weak var progressStack: UIView?
    // The project's color groups, left to right across the top bar (each
    // its color and its layer's name); tapped, a group's layers.
    private let groupChips = GroupChipBar()
    private let planningPill = PlanningPill()
    /// The layer last open in each group, which its chip names.
    private var lastLayerOfGroup: [UUID: UUID] = [:]
    // At the top bar's right: the color versions kept, and + to keep the
    // colors as they are now.
    private var versionsButton = UIButton()
    private var captureButton = UIButton()
    private weak var versionsList: ColorVersionsViewController?
    private weak var versionsTools: UIView?
    /// A version shown for a moment (its list hovered): the layers and the
    /// chips in its colors, the project's own unchanged.
    private var colorPreview: ColorVersion? {
        didSet {
            guard colorPreview != oldValue else { return }
            applyLayers()
            refreshLayersButton()
        }
    }
    /// The eyedropper over the canvas, while it is up.
    private weak var eyedropperOverlay: EyedropperOverlay?
    private weak var layersPanel: ColorGroupsViewController?
    /// Layer pictures being made or written in the background (exports
    /// and copies read them), and what waits for them.
    private var picturesWriting = 0
    private var afterPicturesWritten: [() -> Void] = []
    // Saved drawings. Each is saved a moment after it changes; `savedAt`
    // is the edit time last written for each.
    private let library = DocumentLibrary()
    private var savedAt: [UUID: Date] = [:]
    // The canvas is saved too, a few seconds after the drawing settles, so
    // it opens without a redraw: the edit time it shows, and whether ink
    // was still wet (then it is saved again once dry).
    private var canvasSavedAt: [UUID: Date] = [:]
    private var canvasSavedWet: Set<UUID> = []
    /// Canvases read back from the GPU but not yet handed to the library,
    /// and what waits for them (opening another drawing waits, so the one
    /// left is on disk before anything reads it).
    private var canvasSaving = 0
    private var canvasRequestedAt: [UUID: Date] = [:]
    private var afterCanvasSaves: [() -> Void] = []
    private static let canvasSaveDelay: TimeInterval = 3
    private var autosaveTimer: Timer?
    /// The grid of projects the app opens to (over the canvas).
    private var browser: ProjectBrowserViewController?
    /// The dimmed screen with a bright hole in it (see NightMode.swift).
    private let nightMode = NightMode()
    /// Runs once the drawing being opened is on the canvas (Export from the grid).
    private var afterOpen: (() -> Void)?
    /// A document is being read from disk.
    private var opening = false
    /// A Photoshop file is being read and turned into a project.
    private var importing = false
    /// The card over everything while a Photoshop file comes in (nil when
    /// none is), from the moment it arrives until it is open.
    private var importProgress: ImportProgressView?
    /// The project made of a Photoshop file is opening (its progress goes
    /// on the card).
    private var importOpening = false
    /// A look for the next file sent from another app is waiting to run.
    private var incomingRetry = false
    /// The project being opened was picked in the grid, which stays up
    /// (with the progress) until the canvas is ready.
    private var revealOnOpen = false

    private var currentTool: ToolKind = .ink
    private var currentSurface: SurfaceKind = .flat
    /// The move tool: the Pencil drags the marks instead of drawing. The
    /// brush selected before stays current underneath.
    private var moveMode = false
    private var moveButton = UIButton()
    /// What it moves, the layer or its color group: under the button while
    /// it is on.
    private let moveTargets = MoveTargetControl()
    private var movesGroup: Bool { moveMode && MoveTarget.chosen == .color }
    /// Zoom, under Move: the page at 2x and back.
    private var zoomButton = UIButton()
    /// The size and level the Zoom button shows.
    private var zoomButtonKey = ""
    /// The page's angle, over the sidebar while it is turned; a tap puts
    /// the page back square at its whole size.
    private let turnLabel = UIButton(configuration: .plain())
    /// The scissors: an outline drawn on the canvas cuts out the marks in
    /// it, which then float to be moved, turned and scaled (as a pasted or
    /// dropped image does) until they are placed.
    private var cutMode = false
    private var cutButton = UIButton()
    private let pieceOverlay = PieceOverlay()
    private let guideOverlay = GuideOverlay()
    /// The rulers and the guides dragged out of them (the sidebar's Guides).
    private let pageRulers = PageRulers()
    /// A pattern layer's tile: its frame on the canvas, and the top bar's
    /// repeat options.
    private let patternZone = PatternZoneOverlay()
    private let patternBar = PatternOptionsBar()
    private var guidesButton = UIButton()
    /// The reference images over the canvas, their sidebar button, and how
    /// strongly they show (under the button while they do).
    private let referenceOverlay = ReferenceOverlay()
    private var referencesButton = UIButton()
    private let referenceScrub = ScrubControl(title: "Opacity")
    /// Reference images deleted, whose pictures are kept while Undo could
    /// bring them back.
    private var droppedReferences: Set<UUID> = []
    private static let guidesShownKey = "pageGuidesShown"
    /// The ruler (the sidebar's Ruler shows and hides it).
    private let rulerOverlay = RulerOverlay()
    private var rulerButton = UIButton()
    /// Pan and turn: off while the ruler shows (two fingers move it).
    private var zoomGestures: [UIGestureRecognizer] = []
    /// A piece floats over the canvas with its frame shown.
    private var placing = false
    /// The picture layer floating in the frame to be moved, turned or
    /// scaled (see PictureLayers): its id, its ink and its own size in
    /// pixels. Its picture is left out from under the canvas meanwhile.
    private var layerTransform: (id: UUID, ink: CGImage, size: SIMD2<Float>)?
    /// A picture layer put down whose picture is being drawn: its piece
    /// stays up until the new picture is under the canvas.
    private var layerPicturePending: UUID?
    /// A picture layer just brought in: Cancel takes it out again.
    private var newPictureLayer: UUID?
    /// The last picture layer's ink read (a large picture takes a moment).
    private var inkCache: (id: UUID, ink: CGImage)?
    /// The canvas's own finger gestures (pan, turn, undo), paused while a
    /// piece is placed.
    private var canvasGestures: [UIGestureRecognizer] = []
    private weak var panGesture: UIPanGestureRecognizer?
    private weak var twistGesture: UIRotationGestureRecognizer?

    // Every brush marks in black (the color group gives the color).
    private var prefs: [ToolKind: ToolPrefs] = [
        // Ink starts at 70% ink and size S2 (see BrushSize). Its one
        // setting, Ink, is kept in `load` (see InkAmount).
        .ink: ToolPrefs(radius: BrushSize.radius(ofIndex: 1, .ink), load: InkAmount.standard, color: .black),
        .pencil: ToolPrefs(radius: BrushSize.radius(ofIndex: 1, .pencil), load: 1.0, color: .black),
        .oil: ToolPrefs(radius: BrushSize.radius(ofIndex: 3, .oil), load: 1.0, color: .black),
        // The marker's `load` is how fresh it is (1 new); the tray shows
        // it as Age (1 - load). It starts a little used.
        .marker: ToolPrefs(radius: BrushSize.radius(ofIndex: 2, .marker), load: 0.85, color: .black),
        // An imported brush: its load is its Opacity.
        .imported: ToolPrefs(radius: BrushSize.radius(ofIndex: 2, .imported), load: 1.0, color: .black),
    ]

    private static func srgb(_ r: Int, _ g: Int, _ b: Int) -> UIColor {
        UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)

        guard let device = MTLCreateSystemDefaultDevice(), let r = Renderer(device: device) else {
            showError("Metal is not available on this device.")
            return
        }
        renderer = r
        let cv = CanvasView(frame: view.bounds, device: device)
        cv.renderer = r
        cv.delegate = r
        cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(cv)
        canvasView = cv
        showBackground(Self.backgroundColor)
        // A double tap on the Pencil's barrel turns the tool around.
        let pencilTap = UIPencilInteraction()
        pencilTap.delegate = self
        cv.addInteraction(pencilTap)
        r.onRedrawProgress = { [weak self] p in self?.redrawProgress(p) }

        // Fingers navigate (the Pencil draws).
        // One or two fingers slide the page (no pinch: the Zoom button
        // zooms). With the move or cut tool one finger drags or cuts
        // instead (see gestureRecognizerShouldBegin).
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.minimumNumberOfTouches = moveMode || cutMode ? 2 : 1
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        panGesture = pan
        // Two-finger tap: undo, as soon as the fingers lift. It requires pan
        // and the twist to fail, so moving never undoes; they fail the
        // moment still fingers lift, so the tap does not wait.
        let undoTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
        undoTap.numberOfTouchesRequired = 2
        undoTap.require(toFail: pan)
        // Three-finger tap: redo. (Not held for the slide, which takes at
        // most two fingers.)
        let redoTap = UITapGestureRecognizer(target: self, action: #selector(threeFingerTapped))
        redoTap.numberOfTouchesRequired = 3
        // Two fingers twisting: the page turns, as a notebook on a desk
        // (it is not zoomed while it turns; see turned(_:)). It runs with
        // the slide, so two fingers turn and slide the page at once.
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(turned(_:)))
        twist.delegate = self
        twistGesture = twist
        undoTap.require(toFail: twist)
        redoTap.require(toFail: twist)
        for g in [pan, twist, undoTap, redoTap] as [UIGestureRecognizer] {
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            // A finger dragging with the move tool ends the move as it lifts,
            // not once these have given up on it.
            g.delaysTouchesEnded = false
            cv.addGestureRecognizer(g)
        }
        canvasGestures = [pan, twist, undoTap, redoTap]
        zoomGestures = [pan, twist]
        cv.onCut = { [weak self] outline in self?.cut(outline) }
        cv.onLayerTap = { [weak self] _ in self?.beginLayerTransform() }
        cv.onBlockedStroke = { [weak self] in self?.warnBlockedStroke() }
        cv.onLayerDrag = { [weak self] phase, p in self?.layerDragged(phase, at: p) }
        pieceOverlay.onBlockedStroke = { [weak self] in self?.warnBlockedStroke() }
        cv.onTextTap = { [weak self] p in self?.textTap(at: p) }
        pieceOverlay.onEditText = { [weak self] in self?.editTextFromFrame() }
        pieceOverlay.onPoseSettled = { [weak self] in self?.resharpenTextInFrame() }
        textEditor.frame = cv.bounds
        textEditor.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textEditor.mapping = { [weak self] c in
            // Text sits in project pixels (as picture layers do).
            guard let self = self, let r = self.renderer, let cv = self.canvasView else { return .zero }
            return r.viewPoint(fromCanvasPoint: c * self.canvasPerProjectPixel, scale: cv.contentScaleFactor)
        }
        textEditor.onDone = { [weak self] t in
            self?.finishText(t)
            self?.takeKeys()
        }
        textEditor.onCancel = { [weak self] in
            self?.cancelText()
            self?.takeKeys()
        }
        textEditor.onOptions = { [weak self] b in self?.showTextOptions(from: b) }
        FontLibrary.shared.registerAll()
        cv.onStroke = { [weak self] in self?.strokeStarted() }
        pieceOverlay.renderer = r
        r.onPieceDone = { [weak self] in self?.pieceEnded() }
        pieceOverlay.frame = cv.bounds
        pieceOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pieceOverlay.isHidden = true
        pieceOverlay.onPlace = { [weak self] in self?.placeTapped() }
        pieceOverlay.onCancel = { [weak self] in self?.finishPlacing(apply: false) }
        pieceOverlay.onCopy = { [weak self] in self?.copyPiece() }
        pieceOverlay.onCut = { [weak self] in self?.cutPiece() }
        pieceOverlay.onRemove = { [weak self] in self?.removePiece() }
        pieceOverlay.onTear = { [weak self] in self?.toggleTearing() }
        pieceOverlay.onFill = { [weak self] in self?.fillSelection() }
        pieceOverlay.onFlip = { [weak self] vertical in self?.flipPiece(vertical: vertical) }
        pieceOverlay.onInvert = { [weak self] in self?.invertSelection() }
        pieceOverlay.onNewLayer = { [weak self] cut in self?.pieceToNewLayer(cut: cut) }
        pieceOverlay.onGuide = { [weak self] in self?.createGuide() }
        pieceOverlay.onUndo = { [weak self] in self?.undoTapped() }
        pieceOverlay.onRedo = { [weak self] in self?.redoTapped() }
        guideOverlay.renderer = r
        guideOverlay.frame = cv.bounds
        guideOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        guideOverlay.onEdit = { [weak self] in self?.editGuide() }
        guideOverlay.onRelease = { [weak self] in self?.renderer?.releaseGuide() }
        guideOverlay.onDelete = { [weak self] in self?.deleteGuide() }
        r.onGuideChanged = { [weak self] in
            self?.guideOverlay.refresh()
            // A guide kept while the app was away is out of date now.
            self?.dropKeptGuide()
        }
        r.onPatternChanged = { [weak self] in self?.updatePatternControls() }
        // The Zoom button's sizes: the screen's density, the zoom level
        // chosen last, and each page's print size.
        r.screenPixelsPerInch = Self.screenPointsPerInch * Float(cv.contentScaleFactor)
        r.zoomLevel = Float(Self.savedZoomLevel)
        r.printDensity = { [weak self] doc in
            guard let self, let s = self.library.stack(ofLayer: doc.id), s.width > 0 else { return nil }
            return s.resolution * Float(doc.canvasSize.width) / Float(s.width)
        }
        r.onViewChanged = { [weak self] in
            if Thread.isMainThread {
                self?.guideOverlay.refresh()
                self?.pageRulers.refresh()
                self?.referenceOverlay.refresh()
                self?.patternZone.refresh()
                self?.updateViewControls()
                self?.updateStampSide()
                self?.textEditor.refresh()
                self?.canvasView?.refreshSelectionOutline()
            } else {
                DispatchQueue.main.async {
                    self?.guideOverlay.refresh()
                    self?.pageRulers.refresh()
                    self?.referenceOverlay.refresh()
                    self?.patternZone.refresh()
                    self?.updateViewControls()
                    self?.updateStampSide()
                    self?.textEditor.refresh()
                    self?.canvasView?.refreshSelectionOutline()
                }
            }
        }
        rulerOverlay.frame = cv.bounds
        rulerOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        rulerOverlay.install(on: cv, undoTap: undoTap)
        rulerOverlay.onShownChanged = { [weak self] _ in
            self?.updateCanvasGestures()
            self?.placeTray()
            self?.updateToolPalette()
        }
        rulerOverlay.onKindChanged = { [weak self] _ in
            self?.updateGuideType()
            self?.updateToolPalette()
        }
        cv.strokeSnap = { [weak self] p in self?.rulerOverlay.snap(startingAt: p) }
        rulerOverlay.pencilDown = { [weak self] in self?.canvasView?.pencilDown ?? false }
        // Two fingers on the stamp turn the stamp, not the guide.
        // (Nor do fingers on a reference image.)
        rulerOverlay.yieldsTouch = { [weak self] t in
            guard let self = self else { return false }
            return self.stampOverlay.claims(t) || self.referenceOverlay.claims(t)
        }
        // One thing in hand at a time.
        rulerOverlay.onPointPicked = { [weak self] in self?.referenceOverlay.pick(nil) }
        stampOverlay.frame = cv.bounds
        stampOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stampOverlay.onPrint = { [weak self] p, angle in self?.printStamp(at: p, angle: angle) }
        stampOverlay.onResize = { [weak self] side in self?.resizeStamp(to: side) }
        stampOverlay.sizeText = { [weak self] in self?.stampSizeText() ?? "" }
        stampOverlay.comesToPencil = { [weak self] p in self?.stampComes(to: p) ?? false }
        // In tap mode a tap on a page guide's line prints (guides are only
        // dragged), one on the rulers or the straight edge doesn't. With a
        // reference image or a curve's point picked, a finger's tap lets go
        // of that first.
        stampOverlay.leavesTap = { [weak self] p in
            guard let self = self else { return true }
            return self.referenceOverlay.selected != nil || self.rulerOverlay.hasPickedPoint || self.pageRulers.isOnRulers(p)
                || (self.rulerOverlay.isShown && self.rulerOverlay.isOnGuide(p))
        }
        // Under the piece's frame, which takes every touch while it is up.
        pageRulers.frame = cv.bounds
        pageRulers.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageRulers.isHidden = !UserDefaults.standard.bool(forKey: Self.guidesShownKey)
        pageRulers.toView = { [weak self] p in
            guard let self = self, let r = self.renderer, let cv = self.canvasView else { return .zero }
            return r.viewPoint(fromCanvasPoint: p * self.canvasPerProjectPixel, scale: cv.contentScaleFactor)
        }
        pageRulers.toPage = { [weak self] p in
            guard let self = self, let r = self.renderer, let cv = self.canvasView else { return .zero }
            return r.canvasPoint(fromViewPoint: p, scale: cv.contentScaleFactor) / self.canvasPerProjectPixel
        }
        pageRulers.onGuidesChanged = { [weak self] guides in self?.saveGuides(guides) }
        pageRulers.onRemoveAsked = { [weak self] i in self?.askToRemoveGuide(i) }
        // A finger on a guide drags it before the page slides.
        let guideDrag = pageRulers.install(on: cv)
        panGesture?.require(toFail: guideDrag)
        // A pattern layer's tile: a finger on one of its handles sizes it.
        patternZone.frame = cv.bounds
        patternZone.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        patternZone.isHidden = true
        patternZone.toView = { [weak self] p in
            guard let r = self?.renderer, let cv = self?.canvasView else { return .zero }
            return r.viewPoint(fromCanvasPoint: p, scale: cv.contentScaleFactor)
        }
        patternZone.toCanvas = { [weak self] p in
            guard let r = self?.renderer, let cv = self?.canvasView else { return .zero }
            return r.canvasPoint(fromViewPoint: p, scale: cv.contentScaleFactor)
        }
        patternZone.onChange = { [weak self] tile, slide in self?.patternTileDragged(tile, slide: slide, done: false) }
        patternZone.onCommit = { [weak self] tile, slide in self?.patternTileDragged(tile, slide: slide, done: true) }
        // One finger outside the tile moves it, with its design, where it
        // would slide the page: a brush is the tool, and the Pencil is
        // not drawing.
        patternZone.movesFromOutside = { [weak self] in
            guard let self = self else { return false }
            return !self.moveMode && !self.cutMode && !self.textMode && !self.stampMode && !self.placing
                && self.canvasView?.isDrawing != true
        }
        // The rulers, a guide and the straight edge take a finger first.
        patternZone.yields = { [weak self] p in
            guard let self = self else { return false }
            return self.pageRulers.claims(p) || (self.rulerOverlay.isShown && self.rulerOverlay.isOnGuide(p))
                || self.referenceOverlay.isOnPicked(p)
        }
        let tileDrag = patternZone.install(on: cv)
        panGesture?.require(toFail: tileDrag)
        // A handle of the tile is taken before a guide under it.
        guideDrag.require(toFail: tileDrag)
        // The reference images, under all the rest.
        referenceOverlay.frame = cv.bounds
        referenceOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        referenceOverlay.toView = pageRulers.toView
        referenceOverlay.toPage = pageRulers.toPage
        referenceOverlay.load = { [weak self] id, done in self?.library.readReference(id, then: done) }
        referenceOverlay.onChange = { [weak self] before, after in self?.changeReferences(from: before, to: after) }
        referenceOverlay.yields = { [weak self] t in
            guard let self = self, let cv = self.canvasView else { return false }
            let p = t.location(in: cv)
            return self.pageRulers.claims(p) || (self.rulerOverlay.isShown && self.rulerOverlay.isOnGuide(p))
                || self.rulerOverlay.hasPickedPoint
                || (self.stampMode && (self.stampOverlay.claims(t) || self.stampOverlay.tapsPage(t)))
        }
        referenceOverlay.install(on: cv)
        cv.yieldsTouch = { [weak self] t in self?.referenceOverlay.claims(t) ?? false }
        cv.addSubview(referenceOverlay)
        cv.addSubview(patternZone)
        cv.addSubview(pageRulers)
        cv.addSubview(guideOverlay)
        cv.addSubview(rulerOverlay)
        cv.addSubview(stampOverlay)
        cv.addSubview(pieceOverlay)
        cv.addSubview(textEditor)
        // Images dragged in from another app float to be placed.
        cv.addInteraction(UIDropInteraction(delegate: self))

        // Before any stroke: the engine asks here for an imported brush's
        // shape and grain.
        Renderer.tipImages = { ImportedBrushes.shared.images($0) }
        buildImportedSection()
        buildPanel()
        // The tools as they were last used.
        if let saved = ToolSettings.load() {
            for t in saved.tools { setPrefs(from: t) }
            savedToolSettings = saved
            currentImportedTip = saved.importedBrush.flatMap { ImportedBrushes.shared.tip($0) }
            // (An imported brush deleted since is not there to select.)
            let last = ToolKind(rawValue: saved.current) ?? .ink
            selectTool(prefs[last] == nil || (last == .imported && currentImportedTip == nil) ? .ink : last)
        } else {
            selectTool(.ink)
        }
        if let e = r.setupError { showError(e) }

        // Open to the grid of projects; the canvas waits underneath.
        showBrowser(animated: false)
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.autosave() }
        let center = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(appWillPause), name: name, object: nil)
        }
        // Photoshop files sent from other apps, including one that
        // launched Floodfill.
        center.addObserver(self, selector: #selector(incomingFileArrived), name: IncomingFiles.arrived, object: nil)
        center.addObserver(self, selector: #selector(incomingFileCopying), name: IncomingFiles.copying, object: nil)
        DispatchQueue.main.async { [weak self] in self?.incomingFileArrived() }
    }

    override func viewDidLayoutSubviews() {
        if let r = renderer, let cv = canvasView {
            r.screenPixelsPerInch = Self.screenPointsPerInch * Float(cv.contentScaleFactor)
        }
        super.viewDidLayoutSubviews()
        // The bar's buttons and color first: the canvas is placed from
        // where they are now, not where they were last time.
        topPanel?.layoutIfNeeded()
        updateCanvasInsets()
        // Centred, or kept in sight after a turn or resize.
        layoutSidebar()
        layoutActiveTray()
    }

    // MARK: - Background

    /// The dark grey round the page (sRGB 0...1).
    private static let backgroundColor = SIMD3<Float>(0.17, 0.17, 0.18)

    /// The color round the page (sRGB 0...1): the page canvas's gutter
    /// (and the view's own, under it).
    private func showBackground(_ rgb: SIMD3<Float>) {
        view.backgroundColor = UIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
        renderer?.gutterColor = SIMD4<Float>(rgb.x, rgb.y, rgb.z, 1)
        canvasView?.clearColor = MTLClearColor(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z), alpha: 1)
    }

    /// Fits the canvas below the top bar's buttons and right of the
    /// sidebar's icons, as far from them as they are from the screen's
    /// top and left edges, and a margin from the bottom and right edges,
    /// so all four of its edges show.
    private func updateCanvasInsets() {
        guard let r = renderer, let cv = canvasView, let row = topRowView, toolColumn.window != nil else { return }
        let m = Self.canvasMargin
        let buttons = row.convert(row.bounds, to: cv)
        // The page starts at the sidebar column's right edge (the tools'
        // tips stop just short of it). A fixed figure: where the sidebar
        // has slid to changes nothing here.
        let top = max(buttons.maxY + buttons.minY, m)
        let left = max(Self.sidebarWidth, m)
        // The rulers, when shown, sit at the area's top left; the page fits
        // inside them.
        let rule = pageRulers.isHidden ? 0 : PageRulers.thickness
        pageRulers.origin = CGPoint(x: left, y: top)
        r.setDisplayInsets(top: top + rule, left: left + rule, bottom: m, right: m, scale: cv.contentScaleFactor)
        pageRulers.refresh()
        referenceOverlay.clear = UIEdgeInsets(top: top + rule, left: left + rule, bottom: m, right: m)
        placeSidebarToggle()
        r.cornerRadius = 0
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        takeKeys()
    }

    /// First responder again (after text is typed, or the canvas comes back):
    /// for Paste (Command-V) and the keys that place a piece, and so the
    /// system's three-finger undo and redo stay off (see
    /// editingInteractionConfiguration) and the canvas's three-finger tap redoes.
    private func takeKeys() {
        guard presentedViewController == nil, !textEditor.isEditing else { return }
        becomeFirstResponder()
    }

    // MARK: - Panel

    private func buildPanel() {
        let panel = BarView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.layer.cornerRadius = 14
        panel.clipsToBounds = true
        view.addSubview(panel)

        // Back to the projects, the background pattern, and a menu of
        // Paste, Export and Clear, joined in one piece.
        docsButton = makeSegment("chevron.backward", label: "Projects")
        docsButton.addTarget(self, action: #selector(documentsTapped), for: .touchUpInside)
        backgroundButton = makeSegment("squareshape.split.3x3", label: "Background Pattern")
        backgroundButton.addAction(UIAction { [weak self] _ in self?.showBackgroundPattern() }, for: .touchUpInside)
        menuButton = makeSegment("line.3.horizontal", label: "Menu")
        menuButton.showsMenuAsPrimaryAction = true
        // Built as it opens, so Paste shows whether there is an image.
        menuButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in done(self?.menuItems() ?? []) },
        ])
        let nav = UIStackView(arrangedSubviews: [docsButton, backgroundButton, menuButton])
        nav.axis = .horizontal
        nav.spacing = 1
        // The hairlines between the pieces are the gutter showing through.
        nav.backgroundColor = UIColor(white: 0.17, alpha: 1)
        nav.layer.cornerRadius = 10
        nav.layer.cornerCurve = .continuous
        nav.clipsToBounds = true

        progressLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        // Opening a project (reading it, then redrawing its strokes).
        progressBar.isHidden = true
        preferWidth(progressBar, 120, minimum: 60)
        let progress = UIStackView(arrangedSubviews: [progressLabel, progressBar])
        progress.axis = .vertical
        progress.spacing = 3
        progress.alignment = .leading
        progressStack = progress
        progress.isHidden = true
        // The color groups, left to right across the bar: tap one for its
        // layers, hold its name for its menu or to drag it to another
        // place; tap its swatch for the color picker, or hold it and slide
        // down for a color at once.
        groupChips.isHidden = true
        groupChips.onTap = { [weak self] id, chip in self?.groupChipTapped(id, from: chip) }
        groupChips.onColor = { [weak self] id, swatch in self?.pickColor(of: id, from: swatch) }
        groupChips.onHoldColor = { [weak self] id, swatch, press in self?.holdColor(of: id, swatch: swatch, press: press) }
        // A layer dragged out of a group's panel onto another group's chip
        // goes to the top of that group.
        groupChips.acceptsLayer = { [weak self] layer, group in
            guard let s = self?.currentStack, let node = s.node(layer), !node.isFolder else { return false }
            return s.group(of: layer)?.id != group
        }
        groupChips.onDropLayer = { [weak self] layer, group in
            self?.layerAction(.moveLayer(layer, LayerSlot(folder: group, index: 0), clipped: false))
        }
        groupChips.onMove = { [weak self] id, gap in self?.moveGroup(id, toGap: gap) }
        groupChips.onDuplicate = { [weak self] id in self?.layerAction(.duplicateGroup(id)) }
        groupChips.onDelete = { [weak self] id in self?.confirmDeleteGroup(id) }
        groupChips.onAdd = { [weak self] in self?.layerAction(.newGroup) }
        groupChips.unassignedMenu = { [weak self] in self?.unassignedMenu() ?? [] }
        groupChips.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        groupChips.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        // The planning layer, before the groups: its color (tap it to set
        // its color and opacity), its name, Plan (tap it to draw on the
        // layer), and its eye.
        planningPill.isHidden = true
        planningPill.onOpen = { [weak self] in self?.openPlanning() }
        planningPill.onColor = { [weak self] swatch in
            guard let self = self, !self.opening, let id = self.planningGroupID() else { return }
            self.pickColor(of: id, from: swatch)
        }
        planningPill.onHoldColor = { [weak self] swatch, press in
            guard let self = self, let id = self.planningGroupID() else { return }
            self.holdColor(of: id, swatch: swatch, press: press)
        }
        planningPill.onEye = { [weak self] in
            guard let self = self, !self.opening, let id = self.planningGroupID() else { return }
            self.layerAction(.toggleHidden(id))
        }

        // A pattern layer: how its tile repeats.
        patternBar.isHidden = true
        patternBar.onChange = { [weak self] mode, count in self?.setPatternRepeat(mode, count: count) }

        // On the right: the color versions (hover one to see it, tap to
        // take it), then + to keep the colors as they are now; joined.
        versionsButton = makeSegment("swatchpalette", label: "Color versions", fixedWidth: false)
        if versionsButton.configuration?.image == nil || UIImage(systemName: "swatchpalette") == nil {
            versionsButton.configuration?.image = UIImage(systemName: "paintpalette")
        }
        versionsButton.configuration?.imagePadding = 6
        versionsButton.accessibilityHint = "Shows the color versions kept. Hover one to see it; tap to use it"
        versionsButton.addAction(UIAction { [weak self] _ in self?.showColorVersions() }, for: .touchUpInside)
        captureButton = makeSegment("plus", label: "Keep color version")
        captureButton.accessibilityHint = "Keeps the colors as they are now, to come back to"
        captureButton.addAction(UIAction { [weak self] _ in self?.captureColorVersion() }, for: .touchUpInside)
        let versions = UIStackView(arrangedSubviews: [versionsButton, captureButton])
        versions.axis = .horizontal
        versions.spacing = 1
        versions.backgroundColor = UIColor(white: 0.17, alpha: 1)
        versions.layer.cornerRadius = 10
        versions.layer.cornerCurve = .continuous
        versions.clipsToBounds = true
        versions.isHidden = true
        versionsTools = versions

        let row = UIStackView(arrangedSubviews: [nav, planningPill, groupChips, patternBar, progress, versions])
        row.axis = .horizontal
        row.spacing = 16
        row.setCustomSpacing(GroupChipBar.spacing, after: planningPill)
        row.alignment = .center
        let topRow = LayoutReportingView(frame: .zero)
        topRowView = topRow
        row.translatesAutoresizingMaskIntoConstraints = false
        topRow.addSubview(row)
        let snug = topRow.heightAnchor.constraint(equalToConstant: 0)
        snug.priority = UILayoutPriority(1)
        NSLayoutConstraint.activate([
            row.centerYAnchor.constraint(equalTo: topRow.centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topRow.topAnchor),
            row.bottomAnchor.constraint(lessThanOrEqualTo: topRow.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: topRow.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: topRow.trailingAnchor),
            groupChips.heightAnchor.constraint(equalToConstant: GroupChipBar.height),
            snug,
        ])
        editButtons = [dryButton, docsButton, backgroundButton, menuButton, captureButton]

        let stack = UIStackView(arrangedSubviews: [topRow])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(stack)

        let g = panelLayoutGuide()
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            panel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 12),
            panel.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -14),
        ])

        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        view.addSubview(errorLabel)
        NSLayoutConstraint.activate([
            errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8),
        ])

        // A swatch pulled down: its color goes to the active brushes.
        let pull = UIPanGestureRecognizer(target: self, action: #selector(colorPulled(_:)))
        pull.maximumNumberOfTouches = 1
        pull.delegate = self
        groupChips.addGestureRecognizer(pull)
        colorPulls = [pull]

        topPanel = panel
        buildToolPalette(below: panel)
        navView = nav
        updateDryTimeControl()
    }

    /// A stroke began on the page: its brush is the most recent (not an
    /// eraser's or the solvent's).
    private func strokeStarted() {
        // Something new: what Undo took back can't come back.
        redoSteps.removeAll()
        guard !erasing, brushActive, let brush = preset(of: currentTool) else { return }
        // (The recent brushes are kept as presets are, which can't say which
        // imported brush it was.)
        guard currentTool != .imported else { return }
        let brushes = Recents.adding(brush, to: recentBrushes)
        if brushes != recentBrushes {
            recentBrushes = brushes
            Recents.saveBrushes(brushes)
        }
    }

    /// The recent brushes button's height, under the presets.
    private static let recentBrushRowHeight: CGFloat = 32

    /// The brushes used last, newest first, each its tool's picture with
    /// its settings under it; tap one to take it up again, or its + to
    /// keep it as a preset.
    @objc private func recentBrushesTapped() {
        guard !recentBrushes.isEmpty else {
            showMessage("No recent brushes", "The brushes you paint with show here, the last used first.")
            return
        }
        let reach: CGFloat = 120
        let rows: [RecentBrushesViewController.Row] = recentBrushes.map { b in
            let kind = b.kind
            let pick = ToolArt.pick(kind, width: markWidth(radius: b.radius))
            let image = ToolArt.strip(ToolArt.name(kind, index: pick.index), width: reach, tipInset: Self.tipIn,
                                      color: toolArtColor,
                                      flipped: false, scale: pick.scale, look: ToolArt.Look.of(b))
            return RecentBrushesViewController.Row(image: image, title: Self.toolNames[kind] ?? "Tool",
                                                   summary: b.summary,
                                                   color: b.uiColor,
                                                   saved: presets.contains(b))
        }
        let list = RecentBrushesViewController(rows: rows)
        list.onPick = { [weak self] i in
            guard let self = self, i < self.recentBrushes.count else { return }
            self.applyPreset(self.recentBrushes[i])
        }
        list.onAdd = { [weak self] i in
            guard let self = self, i < self.recentBrushes.count else { return }
            let b = self.recentBrushes[i]
            guard !self.presets.contains(b) else { return }
            self.presets.append(b)
            ToolPreset.save(self.presets)
            self.rebuildPresets()
            self.placeTray()
        }
        list.modalPresentationStyle = .popover
        if let pop = list.popoverPresentationController {
            pop.sourceView = recentBrushButton
            pop.sourceRect = recentBrushButton.bounds
            pop.permittedArrowDirections = [.left]
        }
        present(list, animated: true)
    }

    /// The menu: Paste Image, Import Brush (the sheet where Procreate
    /// brushes are tried and given a picture), Import Font, Export (Colors,
    /// for the print shop, first), Clear Layer (it can't be undone) and
    /// Night Mode.
    private func menuItems() -> [UIMenuElement] {
        let exportMenu = UIMenu(title: "Export", image: UIImage(systemName: "square.and.arrow.up"),
                                children: ExportFormat.menu.map { item in
            UIAction(title: item.title) { [weak self] _ in
                guard let self = self else { return }
                self.export(item.format, from: self.menuButton)
            }
        })
        let clear = UIAction(title: "Clear Layer", image: UIImage(systemName: "trash"),
                             attributes: openPictureLayer == nil ? .destructive : [.destructive, .disabled]) { [weak self] _ in
            self?.clearTapped()
        }
        clear.subtitle = "This can't be undone."
        let paste = UIAction(title: referenceOverlay.isShown ? "Paste Reference Image" : "Paste Image", image: UIImage(systemName: "doc.on.clipboard"),
                             attributes: UIPasteboard.general.hasImages && editsEnabled ? [] : .disabled) { [weak self] _ in
            self?.placeImage()
        }
        let fonts = UIAction(title: "Import Font…", image: UIImage(systemName: "textformat")) { [weak self] _ in
            self?.askImportFont()
        }
        let importBrush = UIAction(title: "Import Brush…", image: UIImage(systemName: "paintbrush.pointed")) { [weak self] _ in
            self?.showImportBrushSheet()
        }
        var items: [UIMenuElement] = [paste, importBrush, fonts, exportMenu, clear,
                                      UIMenu(options: .displayInline, children: [nightModeItem()])]
        // Turned with two fingers: back square in one tap.
        if let r = renderer, r.viewTurn != 0 {
            items.insert(UIAction(title: "Straighten Page", image: UIImage(systemName: "rotate.left")) { [weak self] _ in
                guard let r = self?.renderer else { return }
                r.viewTurn = 0
                self?.saveTurn()
            }, at: 0)
        }
        // The print size, first; chosen, Crop.
        if !documentInfo.isEmpty {
            let crop = UIAction(title: documentInfo, image: UIImage(systemName: "crop"),
                                attributes: editsEnabled ? [] : .disabled) { [weak self] _ in self?.startCrop() }
            crop.subtitle = "Crop…"
            items.insert(UIMenu(options: .displayInline, children: [crop]), at: 0)
        }
        return items
    }

    /// Night Mode, checked while it is on.
    private func nightModeItem() -> UIMenuElement {
        let on = nightMode.isOn
        return UIAction(title: "Night Mode", image: UIImage(systemName: on ? "moon.fill" : "moon"),
                        state: on ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.nightMode.toggle(over: self.view) { [weak self] in
                guard let self = self else { return [] }
                let grounds: [UIView?] = [self.canvasView, self.browser?.view]
                return grounds.compactMap { $0 }
            }
        }
    }

    /// One piece of the joined buttons at the top left: an icon.
    private func makeSegment(_ symbol: String, label: String, fixedWidth: Bool = true) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.image = UIImage(systemName: symbol) ?? UIImage(systemName: "square")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        config.baseBackgroundColor = UIColor(white: 0.3, alpha: 1)
        config.baseForegroundColor = .white
        config.cornerStyle = .fixed
        config.background.cornerRadius = 0
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        let b = UIButton(configuration: config)
        b.accessibilityLabel = label
        b.largeContentTitle = label
        b.showsLargeContentViewer = true
        // (Or at least that wide, with a count beside its icon.)
        if fixedWidth {
            b.widthAnchor.constraint(equalToConstant: 50).isActive = true
        } else {
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
        }
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return b
    }

    /// Sidebar on the left edge, centred below the panel: Move, then a
    /// column of tool icons with the selected tool's settings in a tray
    /// joined to the bottom of its icon, and the presets.
    private func buildToolPalette(below panel: UIView) {
        let palette = makeSidebarPanel()

        toolColumn.axis = .vertical
        toolColumn.spacing = 16
        toolColumn.alignment = .center
        toolList.translatesAutoresizingMaskIntoConstraints = false
        // The scissors and the ruler first, unless they were put elsewhere.
        // Move and Zoom sit over them, in a tray of their own (see below).
        let moveB = makeSidebarIcon("arrow.up.and.down.and.arrow.left.and.right", label: "Move")
        moveB.accessibilityHint = "Drag with the Pencil or a finger to move the layer, or its color group, on the paper"
        moveB.addAction(UIAction { [weak self] _ in self?.selectMove() }, for: .touchUpInside)
        moveButton = moveB
        Self.squareOffCorners(moveB)
        moveTargets.isHidden = true
        moveTargets.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth - 4).isActive = true
        moveTargets.onChange = { [weak self] _ in
            guard let self = self else { return }
            // A layer floating in its frame would be dragged by itself.
            self.finishPlacing(apply: true)
            self.canvasView?.moveDragsGroup = self.movesGroup
        }
        let zoomB = makeSidebarIcon("plus.magnifyingglass", label: "Zoom")
        zoomB.accessibilityHint = "Shows the page at its print size, the whole page, or zoomed. Hold to choose the zoom"
        zoomB.addAction(UIAction { [weak self] _ in self?.nextViewSize() }, for: .touchUpInside)
        // Held: the zoom level (the menu; a tap is the action above).
        zoomB.showsMenuAsPrimaryAction = false
        zoomButton = zoomB
        Self.squareOffCorners(zoomB)
        let guidesB = makeSidebarIcon("squareshape.split.2x2.dotted", label: "Guides")
        if guidesB.configuration?.image == nil {
            guidesB.configuration?.image = UIImage(systemName: "rectangle.split.3x3")
        }
        guidesB.accessibilityHint = "Shows or hides the rulers and guides. Drag out of a ruler to make a guide"
        guidesB.addAction(UIAction { [weak self] _ in self?.toggleGuides() }, for: .touchUpInside)
        guidesButton = guidesB
        Self.squareOffCorners(guidesB)
        let referencesB = makeSidebarIcon("photo.on.rectangle", label: "Reference images")
        referencesB.accessibilityHint = "Shows or hides the reference images. While they show, images dragged or pasted in join them"
        referencesB.addAction(UIAction { [weak self] _ in self?.toggleReferences() }, for: .touchUpInside)
        referencesButton = referencesB
        Self.squareOffCorners(referencesB)
        referenceScrub.value = ReferenceImages.usualOpacity
        referenceScrub.accessibilityLabel = "Reference images' opacity"
        referenceScrub.isHidden = true
        referenceScrub.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth - 4).isActive = true
        referenceScrub.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.referenceOverlay.opacity = self.referenceScrub.value
        }, for: .valueChanged)
        referenceScrub.addAction(UIAction { [weak self] _ in self?.saveReferenceOpacity() }, for: .editingDidEnd)
        let cutB = makeArtButton(label: "Cut")
        cutB.accessibilityHint = "Draw around marks to cut them out, then move, turn or scale them"
        cutB.addAction(UIAction { [weak self] _ in self?.selectCut() }, for: .touchUpInside)
        cutButton = cutB
        sidebarButtons["cut"] = cutB
        let rulerB = makeArtButton(label: "Ruler")
        rulerB.accessibilityHint = "Shows or hides the guide (a ruler, circle, square or curve): one finger moves the ruler or shapes the others, two move and turn it"
        rulerB.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.rulerOverlay.setShown(!self.rulerOverlay.isShown)
        }, for: .touchUpInside)
        rulerButton = rulerB
        sidebarButtons["ruler"] = rulerB
        // The stamp: tap to take it up, and again (or with no stamps yet)
        // to open the Stampbox, where stamps are made.
        let stampB = makeArtButton(label: "Stamp")
        stampB.accessibilityHint = "Tap to stamp; tap again to make and choose stamps"
        stampB.addAction(UIAction { [weak self] _ in self?.stampButtonTapped() }, for: .touchUpInside)
        stampButton = stampB
        sidebarButtons["stamp"] = stampB
        // Text: tap the canvas to set text, or text to edit it.
        let textB = makeArtButton(label: "Text")
        textB.accessibilityHint = "Then tap the canvas to set text there, or tap text to edit it"
        textB.addAction(UIAction { [weak self] _ in self?.selectText() }, for: .touchUpInside)
        textButton = textB
        sidebarButtons["text"] = textB
        // Icons only; the name is the button's accessibility label.
        for kind in Self.toolOrder {
            // A picture of the tool, at its size, its tip in its color.
            let b = makeArtButton(label: Self.toolNames[kind] ?? "Tool")
            b.accessibilityHint = "Tap again to show or hide its settings; hold to put the tools in order."
            b.addAction(UIAction { [weak self] _ in self?.toolButtonTapped(kind) }, for: .touchUpInside)
            b.accessibilityCustomActions = [activeAction { [weak self] in self?.activeCopy(of: kind) }]
            paletteButtons[kind] = b
            sidebarButtons[Self.sidebarID(kind)] = b
        }
        // In the saved order; any button it doesn't name goes at the end
        // (Move and Zoom, in orders saved while they were among the tools,
        // are left out).
        var order = ToolSettings.load()?.order ?? []
        order = order.filter { sidebarButtons[$0] != nil }
        // The ruler came later: under Cut in an order saved before it.
        if !order.isEmpty, !order.contains("ruler") {
            order.insert("ruler", at: order.firstIndex(of: "cut").map { $0 + 1 } ?? order.count)
        }
        let defaults = ["cut", "ruler"] + Self.toolOrder.map { Self.sidebarID($0) } + ["text", "stamp"]
        for id in defaults where !order.contains(id) { order.append(id) }
        for id in Array(NSOrderedSet(array: order)) as? [String] ?? defaults {
            if let b = sidebarButtons[id] { toolColumn.addArrangedSubview(b) }
        }
        // Hold any of them to put them in order (no delete badges): the
        // settings are put away meanwhile, and a tool's presets go with it.
        toolList.deletable = false
        toolList.isMovable = { [weak self] v in
            guard let self = self else { return false }
            return v !== self.toolTray && v !== self.guideTray && v !== self.selectTray
                && !self.presetTrays.values.contains { $0 === v }
        }
        toolList.onHold = { [weak self] v in
            guard let self = self else { return }
            self.beginReorder(self.toolList, at: v)
        }
        toolList.onMove = { [weak self] _, _ in self?.saveToolSettings() }

        // The selected tool's settings: hold one and slide up or down.
        sizeScrub.addTarget(self, action: #selector(sizeChanged), for: .valueChanged)
        loadScrub.addTarget(self, action: #selector(loadChanged), for: .valueChanged)
        densityScrub.addTarget(self, action: #selector(densityChanged), for: .valueChanged)
        gradeScrub.addTarget(self, action: #selector(gradeChanged), for: .valueChanged)
        // Slide up for harder, down for softer; one grade every 14 points.
        gradeScrub.format = { PencilGrade.name(of: $0) }
        gradeScrub.snap = { PencilGrade.snapped($0) }
        gradeScrub.step = 1 / Float(PencilGrade.names.count - 1)
        gradeScrub.travel = CGFloat(PencilGrade.names.count - 1) * 14
        gradeScrub.accessibilityLabel = "Pencil grade"
        gradeScrub.accessibilityHint = "Slide up for a harder, lighter lead, down for a softer, darker one."
        configureSizeScrub(for: currentTool)
        // An imported brush keeps its sliders as they are left.
        sizeScrub.addTarget(self, action: #selector(importedSlidersSet), for: .editingDidEnd)
        loadScrub.addTarget(self, action: #selector(importedSlidersSet), for: .editingDidEnd)
        // Dry time: how long a typical ink stroke stays wet (1 s to 2 min,
        // on a log scale), set when the finger lifts. Dry dries everything
        // now, paint included.
        dryTimeScrub.format = { [weak self] v in self?.dryTimeText(self?.dryTime(forSlider: v) ?? 0) ?? "" }
        dryTimeScrub.addTarget(self, action: #selector(dryTimeChanged), for: .editingDidEnd)
        buildSmallButton(dryButton, title: "Dry", image: "sun.max.fill")
        dryButton.accessibilityLabel = "Dry"
        dryButton.accessibilityHint = "Dries all ink and paint now."
        dryButton.addTarget(self, action: #selector(dryTapped), for: .touchUpInside)
        buildSmallButton(solubleButton, title: "Soluble", image: nil)
        solubleButton.accessibilityLabel = "Water soluble"
        solubleButton.accessibilityHint = "Water dissolves the pencil's marks, like a watercolor pencil."
        solubleButton.addAction(UIAction { [weak self] _ in self?.toggleSoluble() }, for: .touchUpInside)
        buildSmallButton(chiselButton, title: "Chisel", image: nil)
        chiselButton.accessibilityLabel = "Chisel nib"
        chiselButton.accessibilityHint = "A chisel nib, its broad edge across the way the Pencil leans: lines broad or thin by direction, with slanted ends. Off, the nib sits square across the stroke."
        chiselButton.addAction(UIAction { [weak self] _ in self?.toggleChisel() }, for: .touchUpInside)
        buildStampOptions()
        tipNameLabel.numberOfLines = 4
        tipNameLabel.textAlignment = .center
        tipNameLabel.textColor = .white
        tipNameLabel.isHidden = true
        // The tray is as wide as the tool's button, less a sliver each side.
        for v in [tipNameLabel, sizeScrub, gradeScrub, loadScrub, densityScrub,
                  solubleButton, chiselButton, dryTimeScrub, dryButton, stampScrub, randomTurnButton,
                  tapModeButton] as [UIView] {
            v.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth - 4).isActive = true
            toolOptions.addArrangedSubview(v)
        }
        toolOptions.axis = .vertical
        toolOptions.spacing = 2
        toolOptions.alignment = .center
        // + at the foot of a brush's settings saves it as a preset.
        var addConfig = UIButton.Configuration.plain()
        addConfig.image = UIImage(systemName: "plus")
        addConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        addPresetButton.configuration = addConfig
        addPresetButton.accessibilityLabel = "Save preset"
        addPresetButton.addAction(UIAction { [weak self] _ in self?.savePreset() }, for: .touchUpInside)
        addPresetButton.translatesAutoresizingMaskIntoConstraints = false
        addPresetButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
        addPresetButton.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth - 4).isActive = true
        toolOptions.addArrangedSubview(addPresetButton)
        // Each brush's presets, under its picture: tap one to use it (the
        // settings fold away), hold one to put them in order or delete them.
        for kind in Self.toolOrder { buildPresetTray(kind) }
        let trayStack = toolTrayStack
        trayStack.addArrangedSubview(toolOptions)
        trayStack.axis = .vertical
        trayStack.spacing = 2
        // The top tucks under the tool's picture (see placeTray).
        trayStack.layoutMargins = UIEdgeInsets(top: 6 + Self.trayTuck, left: 0, bottom: 6, right: 0)
        trayStack.isLayoutMarginsRelativeArrangement = true
        trayStack.translatesAutoresizingMaskIntoConstraints = false
        toolTray.backgroundColor = BarView.fill
        // A rounded box whose top tucks under the tool's picture.
        toolTray.layer.cornerRadius = Self.toolCorner
        toolTray.layer.cornerCurve = .continuous
        toolTray.overrideUserInterfaceStyle = .dark
        toolTray.clipsToBounds = true
        toolTray.addSubview(trayStack)
        NSLayoutConstraint.activate([
            toolTray.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth),
            trayStack.topAnchor.constraint(equalTo: toolTray.topAnchor),
            trayStack.bottomAnchor.constraint(equalTo: toolTray.bottomAnchor),
            trayStack.leadingAnchor.constraint(equalTo: toolTray.leadingAnchor, constant: 2),
            trayStack.trailingAnchor.constraint(equalTo: toolTray.trailingAnchor, constant: -2),
        ])
        buildGuideTray()
        buildSelectTray()

        // Over the tools: Move, Zoom and the brushes used last.
        let viewPanel = makeSidebarPanel()
        recentBrushButton.setImage(UIImage(systemName: "clock.arrow.circlepath",
                                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
                                   for: .normal)
        recentBrushButton.tintColor = UIColor(white: 0.62, alpha: 1)
        recentBrushButton.accessibilityLabel = "Recent brushes"
        recentBrushButton.addTarget(self, action: #selector(recentBrushesTapped), for: .touchUpInside)
        recentBrushButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            recentBrushButton.widthAnchor.constraint(equalToConstant: 36),
            recentBrushButton.heightAnchor.constraint(equalToConstant: Self.recentBrushRowHeight),
        ])
        // Move, Zoom, Guides and the recent brushes in a tray of their own, as the
        // brush settings are, so they show over a light page or background.
        // The tray comes out of the screen's left edge.
        let viewTrayStack = UIStackView(arrangedSubviews: [moveB, moveTargets, zoomB, guidesButton, referencesButton, referenceScrub,
                                                           recentBrushButton])
        viewTrayStack.axis = .vertical
        viewTrayStack.alignment = .center
        viewTrayStack.spacing = 8
        // What Move moves, and the opacity, belong to the button over them.
        viewTrayStack.setCustomSpacing(4, after: moveB)
        viewTrayStack.setCustomSpacing(2, after: referencesButton)
        viewTrayStack.layoutMargins = UIEdgeInsets(top: 6, left: 0, bottom: 4, right: 0)
        viewTrayStack.isLayoutMarginsRelativeArrangement = true
        viewTrayStack.translatesAutoresizingMaskIntoConstraints = false
        viewTray.backgroundColor = BarView.fill
        viewTray.layer.cornerRadius = Self.toolCorner
        viewTray.layer.cornerCurve = .continuous
        viewTray.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        viewTray.overrideUserInterfaceStyle = .dark
        viewTray.translatesAutoresizingMaskIntoConstraints = false
        viewTray.addSubview(viewTrayStack)
        NSLayoutConstraint.activate([
            viewTrayStack.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth),
            viewTrayStack.topAnchor.constraint(equalTo: viewTray.topAnchor),
            viewTrayStack.bottomAnchor.constraint(equalTo: viewTray.bottomAnchor),
            // Its buttons stay in the middle of the column.
            viewTrayStack.leadingAnchor.constraint(equalTo: viewTray.leadingAnchor,
                                                   constant: (Self.sidebarWidth - Self.toolButtonWidth) / 2),
            viewTrayStack.trailingAnchor.constraint(equalTo: viewTray.trailingAnchor),
        ])
        viewPanel.contentView.addSubview(viewTray)
        palette.contentView.addSubview(toolList)
        buildActiveTray()

        // The sections, one above the other, centred top to bottom in the
        // space between the top bar and the bottom of the screen. When they
        // are taller than that space, dragging any of them slides them all.
        // Move and Zoom at the top, then the active brushes, the tools, and
        // the imported brushes and their presets.
        let sidebar = UIStackView(arrangedSubviews: [viewPanel, activeSection, palette, importedSection, importedPresetSection])
        sidebar.axis = .vertical
        sidebar.spacing = 8
        sidebar.setCustomSpacing(4, after: viewPanel)
        sidebar.setCustomSpacing(4, after: activeSection)
        sidebar.setCustomSpacing(4, after: importedSection)
        sidebar.setCustomSpacing(4, after: importedPresetSection)
        sidebar.alignment = .leading
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        // Clipped at the top bar's bottom edge, so what slides up goes out
        // of sight under it.
        sidebarClip.clipsToBounds = true
        sidebarClip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sidebarClip)
        sidebarClip.addSubview(sidebar)
        sidebarView = sidebar
        // A finger or the Pencil slides it, from any part of it (a tap
        // still picks a tool, and a hold puts them in order).
        sidebarPan.addTarget(self, action: #selector(sidebarDragged(_:)))
        sidebarPan.delegate = self
        sidebar.addGestureRecognizer(sidebarPan)
        // To the right, off a brush: the brush comes out instead.
        sidebar.addGestureRecognizer(toolPull)
        sidebarPan.require(toFail: toolPull)
        // A trackpad's or mouse's scrolling, anywhere over the column (no
        // touches: see gestureRecognizer(_:shouldReceive:)).
        sidebarScroll.addTarget(self, action: #selector(sidebarScrolled(_:)))
        sidebarScroll.allowedScrollTypesMask = .all
        sidebarScroll.delegate = self
        view.addGestureRecognizer(sidebarScroll)
        // The page's angle rides just above the sidebar's top, but never
        // under the top bar (over Move, if the sidebar has slid that high).
        var turnConfig = UIButton.Configuration.plain()
        turnConfig.baseForegroundColor = UIColor(white: 0.3, alpha: 1)
        turnConfig.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        turnConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            return a
        }
        turnLabel.configuration = turnConfig
        turnLabel.accessibilityLabel = "Page angle"
        turnLabel.accessibilityHint = "Puts the page back square, at its whole size"
        turnLabel.addAction(UIAction { [weak self] _ in self?.squareUpView() }, for: .touchUpInside)
        turnLabel.isHidden = true
        turnLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(turnLabel)
        let area = UILayoutGuide()
        view.addLayoutGuide(area)
        sidebarArea = area

        // The sidebar's top: where it was dragged to, or centred (see
        // layoutSidebar). Not required, so it can never pull on anything.
        let top = sidebar.topAnchor.constraint(equalTo: sidebarClip.topAnchor, constant: 12)
        top.priority = UILayoutPriority(999)
        sidebarTop = top
        let leading = sidebarClip.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        sidebarLeading = leading
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            area.topAnchor.constraint(equalTo: panel.bottomAnchor, constant: 12),
            area.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -12),
            sidebarClip.topAnchor.constraint(equalTo: panel.bottomAnchor),
            sidebarClip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            leading,
            // Room for a tool picked up to grow a little.
            sidebarClip.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 12),
            sidebar.leadingAnchor.constraint(equalTo: sidebarClip.leadingAnchor),
            top,
            {
                let c = turnLabel.bottomAnchor.constraint(equalTo: sidebar.topAnchor, constant: -2)
                c.priority = .defaultHigh
                return c
            }(),
            turnLabel.topAnchor.constraint(greaterThanOrEqualTo: panel.bottomAnchor, constant: 2),
            {
                let c = turnLabel.centerXAnchor.constraint(equalTo: toolList.centerXAnchor)
                c.priority = .defaultHigh
                return c
            }(),
            // It stays when the sidebar is hidden.
            turnLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 4),

            toolList.topAnchor.constraint(equalTo: palette.contentView.topAnchor, constant: 8),
            toolList.bottomAnchor.constraint(equalTo: palette.contentView.bottomAnchor, constant: -8),
            // From the screen's edge: the pictures run off it.
            toolList.leadingAnchor.constraint(equalTo: palette.contentView.leadingAnchor),
            toolList.trailingAnchor.constraint(equalTo: palette.contentView.trailingAnchor),
            toolList.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            viewPanel.widthAnchor.constraint(equalTo: palette.widthAnchor),
            activeSection.widthAnchor.constraint(equalTo: palette.widthAnchor),
            importedSection.widthAnchor.constraint(equalTo: palette.widthAnchor),
            importedPresetSection.widthAnchor.constraint(equalTo: palette.widthAnchor),
            viewTray.topAnchor.constraint(equalTo: viewPanel.contentView.topAnchor, constant: 4),
            viewTray.bottomAnchor.constraint(equalTo: viewPanel.contentView.bottomAnchor, constant: -4),
            viewTray.leadingAnchor.constraint(equalTo: viewPanel.contentView.leadingAnchor),
        ])
        presets = ToolPreset.load()
        rebuildPresets()
        rebuildImportedButtons()
        layActiveLayer(below: panel)
        buildSidebarToggle()
        if let saved = UserDefaults.standard.object(forKey: Self.sidebarOffsetKey) as? Double {
            sidebarOffset = CGFloat(saved)
        }
    }

    private static func sidebarID(_ kind: ToolKind) -> String { "tool.\(kind.rawValue)" }

    /// The sidebar's buttons top to bottom, by name.
    private var sidebarOrder: [String] {
        toolColumn.arrangedSubviews.compactMap { v in sidebarButtons.first(where: { $0.value === v })?.key }
    }

    // MARK: - Hiding the sidebar

    private static let sidebarHiddenKey = "sidebarHidden"
    /// How far left the sidebar goes to be out of sight.
    private static let sidebarAway: CGFloat = sidebarWidth + 4

    /// The arrow that hides the sidebar, over the page's left edge.
    private func buildSidebarToggle() {
        guard let area = sidebarArea else { return }
        sidebarToggle.translatesAutoresizingMaskIntoConstraints = false
        sidebarToggle.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.setSidebarHidden(!self.sidebarHidden)
        }, for: .touchUpInside)
        // Under the active brushes' tray, when that lies there.
        view.insertSubview(sidebarToggle, belowSubview: activeLayer)
        let x = sidebarToggle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: sidebarToggleX)
        sidebarToggleLeading = x
        NSLayoutConstraint.activate([x, sidebarToggle.centerYAnchor.constraint(equalTo: area.centerYAnchor)])
        // As it was left.
        guard UserDefaults.standard.bool(forKey: Self.sidebarHiddenKey) else { return }
        sidebarHidden = true
        placeSidebar()
        showSidebarParts()
        sidebarToggle.turn(true)
    }

    private var sidebarToggleX: CGFloat {
        // (Clear of the ruler along the page's edge, while it shows.)
        sidebarHidden ? 6 : Self.sidebarWidth - 4 + (pageRulers.isHidden ? 0 : PageRulers.thickness)
    }

    /// Slides the sidebar off the screen's left edge, or back. The page
    /// stays where it is.
    private func setSidebarHidden(_ hide: Bool) {
        guard hide != sidebarHidden else { return }
        endReorder()
        view.layoutIfNeeded()
        sidebarHidden = hide
        UserDefaults.standard.set(hide, forKey: Self.sidebarHiddenKey)
        if !hide { showSidebarParts() }
        UIView.animate(withDuration: 0.32, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut], animations: {
            if !hide { self.sidebarToggle.turn(false) }
            self.placeSidebar()
            self.layoutActiveTray()
            self.view.layoutIfNeeded()
        }, completion: { _ in
            // (Unless it was brought back meanwhile.)
            guard hide, self.sidebarHidden else { return }
            self.showSidebarParts()
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.sidebarToggle.turn(true)
            }
        })
        UIAccessibility.post(notification: .layoutChanged, argument: sidebarToggle)
    }

    private func placeSidebar() {
        sidebarLeading?.constant = sidebarHidden ? -Self.sidebarAway : 0
        placeSidebarToggle()
    }

    private func placeSidebarToggle() {
        guard let x = sidebarToggleLeading, x.constant != sidebarToggleX else { return }
        x.constant = sidebarToggleX
    }

    /// Off the screen, nothing in it (nor the tray, in its dock) is there
    /// for a touch or VoiceOver.
    private func showSidebarParts() {
        sidebarClip.isHidden = sidebarHidden
        activeTray.isHidden = sidebarHidden && active.docked
    }

    /// Two fingers on a trackpad, or a mouse's wheel, over the sidebar
    /// slide it, and it glides on a little as they stop.
    @objc private func sidebarScrolled(_ g: UIPanGestureRecognizer) {
        sidebarDragged(g)
        guard g.state == .ended, sidebarHeld == nil, let top = sidebarTop else { return }
        let on = clampedSidebarOffset(top.constant + g.velocity(in: sidebarClip).y * 0.12)
        guard abs(on - top.constant) > 1 else { return }
        sidebarOffset = on
        UserDefaults.standard.set(Double(on), forKey: Self.sidebarOffsetKey)
        UIView.animate(withDuration: 0.4, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            self.layoutSidebar()
            self.view.layoutIfNeeded()
        }
    }

    /// Whether the pointer is over the sidebar's column, and nothing lies
    /// over that (the projects, a tray).
    private func pointsAtSidebar(_ g: UIGestureRecognizer) -> Bool {
        let p = g.location(in: view)
        guard !sidebarHidden, sidebarClip.frame.contains(p), let hit = view.hitTest(p, with: nil) else { return false }
        let mine: [UIView?] = [sidebarClip, activeTray, turnLabel, reorderCatcher, canvasView]
        return mine.contains { $0.map { hit.isDescendant(of: $0) } ?? false }
    }

    // MARK: - Sliding the sidebar

    /// Puts the sidebar's top where it was dragged to, or, before it was
    /// moved, where the tools and presets are centred in the space under
    /// the top bar.
    private func layoutSidebar() {
        guard let top = sidebarTop, let area = sidebarArea, let sidebar = sidebarView,
              sidebarClip.bounds.height > 0 else { return }
        // Being put in order: it stays where it is (see beginReorder).
        if let held = sidebarHeld {
            if abs(top.constant - held) > 0.5 { top.constant = held }
            return
        }
        // As tall as what is in it now.
        sidebarClip.layoutIfNeeded()
        let areaTop = area.layoutFrame.minY - sidebarClip.frame.minY
        let want: CGFloat
        if let o = sidebarOffset {
            want = clampedSidebarOffset(o)
        } else {
            // Centred; when taller than the space, from its top.
            let content = sidebar.bounds.height
            var y = areaTop + max(0, (area.layoutFrame.height - content) / 2)
            // High enough to show an imported brush's settings, as they are
            // low down the column, but no higher: its picture is over them.
            if toolTray.isDescendant(of: importedSection) {
                let foot = toolTray.convert(toolTray.bounds, to: sidebar).maxY + Self.paperMargin
                y = min(y, area.layoutFrame.maxY - sidebarClip.frame.minY - foot)
            } else if active.docked && toolTray.isDescendant(of: activeTray) {
                let foot = activeDock.convert(activeDock.bounds, to: sidebar).maxY
                y = min(y, area.layoutFrame.maxY - sidebarClip.frame.minY - foot)
            }
            want = clampedSidebarOffset(y)
        }
        if abs(top.constant - want) > 0.5 { top.constant = want }
    }

    /// The sidebar goes down as far as keeps the tools' foot above the bottom
    /// of its space (or to its top, when it is taller than that down to
    /// there), and up as far as leaves the last of the tools under the top
    /// bar, or shows the sidebar's foot at the bottom of the space,
    /// whichever is higher up.
    private func clampedSidebarOffset(_ offset: CGFloat) -> CGFloat {
        guard let sidebar = sidebarView, let area = sidebarArea, sidebarClip.bounds.height > 0 else { return offset }
        let foot = toolList.convert(toolList.bounds, to: sidebar).maxY
        let areaTop = area.layoutFrame.minY - sidebarClip.frame.minY
        let areaBottom = area.layoutFrame.maxY - sidebarClip.frame.minY
        let lo = min(areaTop - foot + 64, areaBottom - sidebar.bounds.height)
        let hi = max(areaTop, areaBottom - foot - 6)
        return min(max(offset, lo), hi)
    }

    @objc private func sidebarDragged(_ g: UIPanGestureRecognizer) {
        guard let top = sidebarTop else { return }
        switch g.state {
        case .began:
            // Being put in order itself, it stays so while it is slid.
            if reorderScope == .tray { endReorder() }
            sidebarDragStart = top.constant
        case .changed:
            let from = sidebarDragStart
            let y = from + g.translation(in: sidebarClip).y
            let within = clampedSidebarOffset(y)
            if sidebarHeld != nil {
                // Held a little past its limits, it is not thrown back to
                // them: it can only be slid their way.
                sidebarHeld = y < from ? max(y, min(within, from)) : min(y, max(within, from))
                reorderSlid = true
            } else {
                sidebarOffset = within
            }
            layoutSidebar()
        case .ended, .cancelled:
            if sidebarHeld == nil, let o = sidebarOffset { UserDefaults.standard.set(Double(o), forKey: Self.sidebarOffsetKey) }
        default:
            break
        }
    }

    /// Whether a touch may slide the sidebar: not on a setting, which it
    /// slides instead, nor a resting palm.
    private func slidesSidebar(_ touch: UITouch) -> Bool {
        var v = touch.view
        while let u = v, u !== sidebarView {
            if u is ScrubControl { return false }
            v = u.superview
        }
        return touch.majorRadius - touch.majorRadiusTolerance < 55
    }

    /// A tool button's width; the settings tray under it is as wide.
    private static let toolButtonWidth: CGFloat = 56
    /// The sidebar's column, from the screen's edge (the page starts at
    /// twice its centre, see updateCanvasInsets).
    private static let sidebarWidth: CGFloat = 80
    /// Where a tool's tip sits from the column's right edge: the selected
    /// tool is pulled out a little further than the rest.
    private static let tipOut: CGFloat = 4
    private static let tipIn: CGFloat = 10
    /// The same for the imported brushes' strokes, short of the torn edge of
    /// the paper they are on. (The selected one's mark ends 4 points past
    /// its stroke, in line with the settings under it.)
    private static let strokeOut: CGFloat = 16
    private static let strokeIn: CGFloat = 22
    /// The paper left above and under them, its torn edges in it.
    private static let paperMargin: CGFloat = 16
    /// How far the settings tray's top tucks under its tool's picture.
    private static let trayTuck: CGFloat = 12

    /// A button showing a picture (a tool, the knife), as wide as the
    /// column; its height follows the picture (see refreshToolArt).
    private func makeArtButton(label: String, width: CGFloat? = nil) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        config.background.backgroundColor = .clear
        let b = UIButton(configuration: config)
        b.accessibilityLabel = label
        b.largeContentTitle = label
        b.showsLargeContentViewer = true
        b.widthAnchor.constraint(equalToConstant: width ?? Self.sidebarWidth).isActive = true
        let h = b.heightAnchor.constraint(equalToConstant: 30)
        h.isActive = true
        artHeights[ObjectIdentifier(b)] = h
        return b
    }

    /// Draws each pictured button for what it shows now: the tool's size
    /// picture whose tip is as wide as its mark (drawn a little larger or
    /// smaller to match, see ToolArt.pick), its tip in its color (not the
    /// marker's) as its settings have it (ToolArt.Look), turned round while
    /// its other end is in use, and pulled out when selected. Only the
    /// ones that changed are drawn again.
    /// What the tools' pictures are painted in: the color of the open
    /// layer's color group. Every brush lays black ink and the group
    /// gives it its color, so the pictures show the color it will print
    /// in (black with no layer open).
    private var toolArtColor: SIMD3<Float> { renderer?.inkColor ?? SIMD3<Float>(0, 0, 0) }

    private func refreshToolArt() {
        let artColor = toolArtColor
        if let shown = presetArtColor, shown != artColor { rebuildPresets() }
        var items: [(UIButton, String, SIMD3<Float>?, Bool, Bool, CGFloat, ToolArt.Look?)] = []
        for kind in Self.toolOrder {
            guard let b = paletteButtons[kind], let p = prefs[kind] else { continue }
            let pick = ToolArt.pick(kind, width: markWidth(radius: p.radius))
            let on = brushActive && activeInHand == nil && kind == currentTool
            let flipped = on && erasing
            items.append((b, ToolArt.name(kind, index: pick.index),
                          artColor,
                          flipped, on, pick.scale, look(kind, p)))
        }
        items.append((cutButton, "tool-cut", nil, false, cutMode, 1, nil))
        items.append((rulerButton, rulerOverlay.kind.artName, nil, false, rulerOverlay.isShown, 1, nil))
        items.append((stampButton, "tool-stamp", nil, false, stampMode, 1, nil))
        items.append((textButton, "tool-text", nil, false, textMode, 1, nil))
        func steps(_ c: SIMD3<Float>) -> String {
            "\(Int((c.x * 63).rounded())),\(Int((c.y * 63).rounded())),\(Int((c.z * 63).rounded()))"
        }
        for (b, name, color, flipped, on, scale, look) in items {
            let c = color.map(steps) ?? "-"
            let key = "\(name) \(c) \(flipped) \(on) \(Int((scale * 100).rounded())) \(look?.key ?? "-")"
            let id = ObjectIdentifier(b)
            guard artHeights[id] != nil, artDrawn[id] != key,
                  let image = ToolArt.strip(name, width: Self.sidebarWidth, tipInset: on ? Self.tipOut : Self.tipIn,
                                            color: color, flipped: flipped, scale: scale, look: look) else { continue }
            artDrawn[id] = key
            b.configuration?.image = image.withRenderingMode(.alwaysOriginal)
            artHeights[id]?.constant = image.size.height
        }
        // The imported brushes: a stroke of each, on their sheet of paper, in
        // the color it will print in.
        let paint = Self.legibleOnPaper(artColor)
        for (id, b) in importedButtons {
            let on = brushActive && activeInHand == nil && currentTool == .imported && currentImportedTip?.id == id
            let key = "preview \(steps(paint)) \(on && erasing) \(on)", button = ObjectIdentifier(b)
            guard artHeights[button] != nil, artDrawn[button] != key else { continue }
            let image = ToolArt.preview(id, name: ImportedBrushes.shared.tip(id)?.name ?? "", width: Self.sidebarWidth,
                                        inset: on ? Self.strokeOut : Self.strokeIn, color: paint,
                                        selected: on, inverted: on && erasing)
            artDrawn[button] = key
            b.configuration?.image = image.withRenderingMode(.alwaysOriginal)
            artHeights[button]?.constant = image.size.height
        }
        // Their presets: the same at each one's size and opacity, the one
        // the brush in use is set to marked as it is.
        let inHand = brushActive && activeInHand == nil && currentTool == .imported ? currentImportedTip.map {
            ImportedBrushes.Preset(brush: $0.id, size: sizeScrub.value, opacity: loadScrub.value)
        } : nil
        for (preset, b) in importedPresetButtons {
            let on = preset == inHand
            let key = "preset \(steps(paint)) \(on && erasing) \(on)", button = ObjectIdentifier(b)
            guard artHeights[button] != nil, artDrawn[button] != key,
                  let e = ImportedBrushes.shared.entry(preset.brush) else { continue }
            let mark = markWidth(radius: BrushTip.diameter(slider: preset.size, settings: e.settings) / 2)
            let image = ToolArt.preview(preset.brush, name: "\(Self.percent(preset.size)) \(e.tip.name)", width: Self.sidebarWidth,
                                        inset: on ? Self.strokeOut : Self.strokeIn, color: paint,
                                        selected: on, inverted: on && erasing, mark: mark,
                                        opacity: CGFloat(BrushTip.opacityLoad(slider: preset.opacity, settings: e.settings)))
            artDrawn[button] = key
            b.configuration?.image = image.withRenderingMode(.alwaysOriginal)
            artHeights[button]?.constant = image.size.height
        }
        refreshActiveArt()
    }

    /// `color`, darkened as far as it takes to show on white paper (sRGB,
    /// 0...1).
    private static func legibleOnPaper(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let light = 0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z
        return light > 0.7 ? color * (0.7 / light) : color
    }

    /// What a tool's picture shows of these settings (see ToolArt.Look).
    private func look(_ kind: ToolKind, _ p: ToolPrefs) -> ToolArt.Look? {
        ToolArt.Look.of(kind, load: kind == .ink ? InkAmount.load(p.load) : p.load,
                        water: kind == .ink ? InkAmount.water(p.load) : p.water, density: p.paintDensity,
                        hardness: p.hardness, soluble: p.soluble)
    }

    /// A brush's mark across, in points on screen (its radius is in screen
    /// pixels on an unzoomed canvas).
    private func markWidth(radius: Float) -> CGFloat {
        let scale = view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 2
        return CGFloat(radius) * 2 / scale
    }

    private static let toolCorner: CGFloat = 10

    /// Rounds a sidebar button with a mask of its own (SidebarButton), so
    /// the corners that meet the settings tray can be squared off (see
    /// updateToolPalette); the button's own background stays square.
    private static func squareOffCorners(_ b: UIButton) {
        b.configuration?.cornerStyle = .fixed
        b.configuration?.background.cornerRadius = 0
        (b as? SidebarButton)?.corner = toolCorner
    }

    /// What is being put in order: everything in the sidebar at once (the
    /// tray of active brushes too, while it is docked there), or a tray over
    /// the canvas by itself.
    private enum ReorderScope { case sidebar, tray }

    /// An item of one of the lists was held. Every list of its scope
    /// jiggles, each to be put in order within itself. The settings are put
    /// away first, which moves what lies under them: the sidebar (or the
    /// tray) shifts by as much the other way, so the item stays under the
    /// finger, and stays put until they are done. A touch anywhere else
    /// ends it: a clear layer just under that part of the screen catches it.
    private func beginReorder(_ list: JiggleList, at item: UIView) {
        endReorder()
        let scope: ReorderScope = list.isDescendant(of: activeTray) && !active.docked ? .tray : .sidebar
        func height() -> CGFloat { item.convert(CGPoint(x: item.bounds.midX, y: item.bounds.midY), to: view).y }
        view.layoutIfNeeded()
        let before = height()
        reorderScope = scope
        reorderSlid = false
        if scope == .sidebar { sidebarHeld = sidebarTop?.constant }
        putSettingsAway(scope)
        view.layoutIfNeeded()
        let moved = before - height()
        if scope == .sidebar {
            sidebarShift = moved
            sidebarHeld = sidebarHeld.map { $0 + moved }
            layoutSidebar()
        } else {
            activeY?.constant += moved
        }
        view.layoutIfNeeded()
        for l in reorderLists(scope) { l.setEditing(true) }
        let catcher = reorderCatcher ?? {
            let c = UIControl()
            c.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            c.addAction(UIAction { [weak self] _ in self?.endReorder() }, for: .touchDown)
            return c
        }()
        reorderCatcher = catcher
        catcher.frame = view.bounds
        view.insertSubview(catcher, belowSubview: scope == .tray ? activeLayer : sidebarClip)
    }

    private func endReorder() {
        guard let scope = reorderScope else { return }
        for list in reorderLists(scope) { list.setEditing(false) }
        reorderScope = nil
        reorderCatcher?.removeFromSuperview()
        // Slid meanwhile, the sidebar stays there; else it goes back as the
        // settings do.
        if let held = sidebarHeld, reorderSlid {
            sidebarOffset = held - sidebarShift
            UserDefaults.standard.set(Double(held - sidebarShift), forKey: Self.sidebarOffsetKey)
        }
        sidebarHeld = nil
        sidebarShift = 0
        placeTray()
        updateToolPalette()
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded()
        }
    }

    private func reorderLists(_ scope: ReorderScope) -> [JiggleList] {
        let tray = [activeTray.brushList, activeTray.colorList]
        guard scope == .sidebar else { return tray }
        return [toolList, importedList, importedPresetList] + Self.toolOrder.compactMap { presetLists[$0] }
            + (active.docked ? tray : [])
    }

    /// One section of the left sidebar (no tray: its icons sit on the gutter).
    private func makeSidebarPanel() -> BarView {
        let p = BarView()
        p.translatesAutoresizingMaskIntoConstraints = false
        return p
    }

    /// An icon button in the sidebar, the size of a tool's.
    private func makeSidebarIcon(_ symbol: String, label: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2)
        let b = SidebarButton(configuration: config)
        b.accessibilityLabel = label
        b.largeContentTitle = label
        b.showsLargeContentViewer = true
        b.widthAnchor.constraint(equalToConstant: 56).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return b
    }

    // MARK: - The stamp

    /// The stamp's settings: which stamp (a small picture of it; slide to
    /// go through them), random rotation, each press turned some other
    /// way, and tap mode, a tap on the page printing it there. It always
    /// prints with a full pad of ink.
    private func buildStampOptions() {
        stampScrub.picture = { [weak self] v in self?.stampThumbnail(forValue: v) }
        stampScrub.format = { [weak self] v in
            guard let self = self else { return "" }
            let n = StampStore.shared.ids.count
            return n == 0 ? "None" : "\(self.stampIndex(forValue: v) + 1) of \(n)"
        }
        // The picture alone, a little larger; a tap opens the Stampbox.
        stampScrub.showsTitle = false
        stampScrub.pictureSide = 44
        stampScrub.onTap = { [weak self] in self?.openStampbox() }
        stampScrub.accessibilityHint = "Slide up or down to choose a stamp. Tap to make and edit stamps."
        stampScrub.addTarget(self, action: #selector(stampScrubChanged), for: .valueChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(stampsChanged),
                                               name: StampStore.didChange, object: nil)
        refreshStampScrub()
        buildSmallButton(randomTurnButton, title: "Random", image: nil)
        randomTurnButton.accessibilityLabel = "Random rotation"
        randomTurnButton.accessibilityHint = "Turns each print at random. The stamp's own rotation control goes away meanwhile."
        randomTurnButton.addAction(UIAction { [weak self] _ in
            StampStore.shared.randomTurn.toggle()
            self?.updateRandomTurn()
            UISelectionFeedbackGenerator().selectionChanged()
        }, for: .touchUpInside)
        updateRandomTurn()
        buildSmallButton(tapModeButton, title: "Tap", image: nil)
        tapModeButton.accessibilityLabel = "Tap mode"
        tapModeButton.accessibilityHint = "A single tap on the page moves the stamp there and prints it."
        tapModeButton.addAction(UIAction { [weak self] _ in
            StampStore.shared.tapMode.toggle()
            self?.updateTapMode()
            UISelectionFeedbackGenerator().selectionChanged()
        }, for: .touchUpInside)
        updateTapMode()
    }

    private func updateTapMode() {
        let on = StampStore.shared.tapMode
        stampOverlay.tapMode = on
        tapModeButton.configuration?.image = SidebarIcons.tapMode(on: on)
        tapModeButton.configuration?.baseForegroundColor = on ? UIColor.tintColor : UIColor.secondaryLabel
        tapModeButton.accessibilityValue = on ? "On" : "Off"
    }

    private func updateRandomTurn() {
        let on = StampStore.shared.randomTurn
        stampOverlay.randomTurn = on
        randomTurnButton.configuration?.image = SidebarIcons.randomTurn(on: on)
        randomTurnButton.configuration?.baseForegroundColor = on ? UIColor.tintColor : UIColor.secondaryLabel
        randomTurnButton.accessibilityValue = on ? "On" : "Off"
    }

    @objc private func stampsChanged() { refreshStampScrub() }

    private func refreshStampScrub() {
        let ids = StampStore.shared.ids
        let n = ids.count
        if n > 1 {
            let last = Float(n - 1)
            stampScrub.snap = { ($0 * last).rounded() / last }
            stampScrub.step = 1 / last
        } else {
            stampScrub.snap = { _ in 0 }
            stampScrub.step = 1
        }
        stampScrub.travel = CGFloat(max(n - 1, 1)) * 24
        let i = StampStore.shared.selected.flatMap { ids.firstIndex(of: $0) } ?? 0
        stampScrub.value = n > 1 ? Float(i) / Float(n - 1) : 0
    }

    private func stampIndex(forValue v: Float) -> Int {
        let n = StampStore.shared.ids.count
        return n > 1 ? min(max(Int((v * Float(n - 1)).rounded()), 0), n - 1) : 0
    }

    private func stampThumbnail(forValue v: Float) -> UIImage? {
        let ids = StampStore.shared.ids
        guard !ids.isEmpty else { return UIImage(systemName: "square.dashed") }
        return StampStore.shared.thumbnail(ids[stampIndex(forValue: v)])
    }

    @objc private func stampScrubChanged() {
        let ids = StampStore.shared.ids
        guard !ids.isEmpty else { return }
        let id = ids[stampIndex(forValue: stampScrub.value)]
        if id != StampStore.shared.selected { StampStore.shared.selected = id }
    }

    /// The stamp's button: the first tap takes the stamp up (with no stamps
    /// yet, the Stampbox opens to make one); a tap while it is in hand
    /// folds its settings away or brings them back. A tap on the stamp's
    /// picture in its settings opens the Stampbox.
    private func stampButtonTapped() {
        if StampStore.shared.ids.isEmpty {
            openStampbox()
        } else if stampMode {
            // As a brush: its settings fold away and come back.
            optionsCollapsed.toggle()
            placeTray()
        } else {
            selectStamp()
        }
    }

    private func openStampbox() {
        let box = StampboxViewController()
        box.onUse = { [weak self] _ in self?.selectStamp() }
        present(box, animated: true)
    }

    private func selectStamp() {
        setMode(move: false, cut: false, stamp: true)
        optionsCollapsed = false
        refreshStampScrub()
        showOptions(for: nil)
        updateStampSide()
        placeTray()
        updateToolPalette()
    }

    /// Whether the Pencil down at `p`, away from the stamp, brings the stamp
    /// there: only on the page, and not as it closes a color picker.
    private func stampComes(to p: CGPoint) -> Bool {
        guard let r = renderer, let cv = canvasView, presentedViewController == nil else { return false }
        return r.isInsideFrame(viewPoint: p, scale: cv.contentScaleFactor)
    }

    /// The stamp shows on screen as wide as it prints on the page.
    private func updateStampSide() {
        guard stampMode, let per = referencePerPoint() else { return }
        stampOverlay.side = CGFloat(StampStore.shared.side) / per
    }

    /// Reference pixels (the stamp's measure) to a point on screen.
    private func referencePerPoint() -> CGFloat? {
        guard let r = renderer, let cv = canvasView, r.document.scale > 0 else { return nil }
        let s = cv.contentScaleFactor
        let c = CGPoint(x: cv.bounds.midX, y: cv.bounds.midY)
        let a = r.canvasPoint(fromViewPoint: c, scale: s)
        let b = r.canvasPoint(fromViewPoint: CGPoint(x: c.x + 100, y: c.y), scale: s)
        let perPoint = CGFloat(simd_length(b - a)) / 100 / CGFloat(r.document.scale)
        return perPoint > 0 ? perPoint : nil
    }

    /// The stamp pinched, or a corner of it dragged, to `side` points
    /// across: kept within its sizes, and held at the usual one.
    private func resizeStamp(to side: CGFloat) {
        guard let per = referencePerPoint(), side.isFinite else { return }
        let sizes = StampStore.printSides
        var v = min(max(Float(side * per), sizes.lowerBound), sizes.upperBound)
        if abs(v / StampStore.printSide - 1) < 0.02 { v = StampStore.printSide }
        StampStore.shared.side = v
        stampOverlay.side = CGFloat(v) / per
    }

    /// The size the stamp prints at: "2.67 in".
    private func stampSizeText() -> String {
        let px = Int((StampStore.shared.side * (renderer?.document.scale ?? 1)).rounded())
        guard let s = currentStack, s.resolution > 0 else { return "\(px) px" }
        // The document is drawn at canvas pixels, which a small canvas
        // memory can make fewer than the project's.
        let project = Int((Float(px) / Float(max(canvasPerProjectPixel, 0.0001))).rounded())
        return PrintSize.length(project, dpi: s.resolution, units: s.printUnits) + " " + s.printUnits.symbol
    }

    /// A tap on the stamp: it prints there, in black, at full ink.
    private func printStamp(at p: CGPoint, angle: CGFloat) {
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, !placing,
              let id = StampStore.shared.selected, let face = StampStore.shared.face(id) else { return }
        guard r.isInsideFrame(viewPoint: p, scale: cv.contentScaleFactor) else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        let k = r.document.scale
        let c = r.canvasPoint(fromViewPoint: p, scale: cv.contentScaleFactor)
        // The screen's turn on the page.
        let x = r.canvasDirection(fromViewVector: SIMD2<Float>(1, 0))
        r.printStamp(StampPrint(face: face, center: c / k, side: StampStore.shared.side,
                                rotation: Float(angle) + atan2(x.y, x.x), color: SIMD3<Float>(0, 0, 0),
                                ink: 1, seed: Float.random(in: 0.001..<1)))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// The guide's tray, under the Ruler while a guide shows: its Type, a
    /// menu of the ruler, circle, square and curve.
    private func buildGuideTray() {
        buildSmallButton(guideTypeButton, title: nil, image: nil)
        guideTypeButton.showsMenuAsPrimaryAction = true
        guideTypeButton.accessibilityLabel = "Guide Type"
        guideTypeButton.translatesAutoresizingMaskIntoConstraints = false
        guideTray.backgroundColor = BarView.fill
        guideTray.layer.cornerRadius = Self.toolCorner
        guideTray.layer.cornerCurve = .continuous
        guideTray.overrideUserInterfaceStyle = .dark
        guideTray.addSubview(guideTypeButton)
        NSLayoutConstraint.activate([
            guideTray.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth),
            guideTypeButton.topAnchor.constraint(equalTo: guideTray.topAnchor, constant: 6 + Self.trayTuck),
            guideTypeButton.bottomAnchor.constraint(equalTo: guideTray.bottomAnchor, constant: -6),
            guideTypeButton.leadingAnchor.constraint(equalTo: guideTray.leadingAnchor, constant: 2),
            guideTypeButton.trailingAnchor.constraint(equalTo: guideTray.trailingAnchor, constant: -2),
        ])
        updateGuideType()
    }

    /// Cut's tray: Shape (a menu) over Invert.
    private func buildSelectTray() {
        buildSmallButton(selectShapeButton, title: nil, image: nil)
        selectShapeButton.showsMenuAsPrimaryAction = true
        selectShapeButton.accessibilityLabel = "Selection Shape"
        buildSmallButton(selectInvertButton, title: "Invert", image: "circle.rectangle.filled.pattern.diagonalline")
        if UIImage(systemName: "circle.rectangle.filled.pattern.diagonalline") == nil {
            selectInvertButton.configuration?.image = UIImage(systemName: "rectangle.on.rectangle.slash")
        }
        selectInvertButton.accessibilityLabel = "Invert Selection"
        selectInvertButton.addAction(UIAction { [weak self] _ in self?.invertFromTray() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [selectShapeButton, selectInvertButton])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        selectTray.backgroundColor = BarView.fill
        selectTray.layer.cornerRadius = Self.toolCorner
        selectTray.layer.cornerCurve = .continuous
        selectTray.overrideUserInterfaceStyle = .dark
        selectTray.addSubview(stack)
        NSLayoutConstraint.activate([
            selectTray.widthAnchor.constraint(equalToConstant: Self.toolButtonWidth),
            stack.topAnchor.constraint(equalTo: selectTray.topAnchor, constant: 6 + Self.trayTuck),
            stack.bottomAnchor.constraint(equalTo: selectTray.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: selectTray.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: selectTray.trailingAnchor, constant: -2),
        ])
        let saved = CanvasView.SelectShape(rawValue: UserDefaults.standard.integer(forKey: Self.selectShapeKey)) ?? .lasso
        canvasView?.selectShape = saved
        updateSelectShape()
    }

    private func updateSelectShape() {
        let shape = canvasView?.selectShape ?? .lasso
        selectShapeButton.configuration?.title = shape.shortName
        selectShapeButton.configuration?.image = UIImage(systemName: shape.symbol) ?? UIImage(systemName: "lasso")
        selectShapeButton.accessibilityValue = shape.name
        selectShapeButton.menu = UIMenu(title: "Selection Shape", children: CanvasView.SelectShape.allCases.map { k in
            UIAction(title: k.name, image: UIImage(systemName: k.symbol), state: k == shape ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.canvasView?.selectShape = k
                UserDefaults.standard.set(k.rawValue, forKey: Self.selectShapeKey)
                self.updateSelectShape()
            }
        })
    }

    /// Invert in Cut's tray: a selection floating is inverted (see
    /// invertSelection); with none, the whole layer is selected (the
    /// inverse of nothing).
    private func invertFromTray() {
        guard let r = renderer, editsEnabled, canvasShowing else { return }
        if placing {
            if r.pieceIsCut { invertSelection() }
            return
        }
        guard cutMode, !(canvasView?.lassoBlocked ?? false) else { return }
        canvasView?.clearLasso()
        // An image layer becomes a drawing layer first, as for the lasso.
        if openPictureLayer?.image != nil {
            askRasterizeImageLayer { [weak self] done in if done { self?.invertFromTray() } }
            return
        }
        guard openPictureLayer == nil else { return }
        let w = Float(r.canvasWidth), h = Float(r.canvasHeight)
        let page: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(w, 0), SIMD2(w, h), SIMD2(0, h)]
        r.beginLift(canvasOutline: page, keepsEmpty: true) { [weak self] found in
            guard let self = self, found, !self.placing else { return }
            self.startPlacing()
        }
    }

    private func updateGuideType() {
        let kind = rulerOverlay.kind
        guideTypeButton.configuration?.title = kind.name
        guideTypeButton.configuration?.image = UIImage(systemName: kind.symbol)
        guideTypeButton.accessibilityValue = kind.name
        rulerButton.accessibilityLabel = kind.name
        guideTypeButton.menu = UIMenu(title: "Guide Type", children: GuideKind.allCases.map { k in
            UIAction(title: k.name, image: UIImage(systemName: k.symbol), state: k == kind ? .on : .off) { [weak self] _ in
                self?.rulerOverlay.setKind(k)
            }
        })
    }

    /// A settings button: a small icon over a caption.
    private func buildSmallButton(_ b: UIButton, title: String?, image: String?) {
        var config = UIButton.Configuration.plain()
        config.imagePlacement = .top
        config.imagePadding = 2
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = UIFont.preferredFont(forTextStyle: .caption2)
            return a
        }
        config.titleAlignment = .center
        config.title = title
        config.image = image.flatMap { UIImage(systemName: $0) }
        b.configuration = config
    }

    /// The pencil's water-soluble toggle: a drop, checked when on.
    private func updateSolubleOption() {
        let on = prefs[.pencil]?.soluble ?? false
        solubleButton.configuration?.image = SidebarIcons.soluble(on: on)
        solubleButton.configuration?.baseForegroundColor = on ? UIColor.tintColor : UIColor.secondaryLabel
        solubleButton.accessibilityValue = on ? "On" : "Off"
    }

    /// The marker's chisel toggle: a chisel's face, checked when on.
    private func updateChiselOption() {
        let on = prefs[.marker]?.chisel ?? false
        chiselButton.configuration?.image = SidebarIcons.chisel(on: on)
        chiselButton.configuration?.baseForegroundColor = on ? UIColor.tintColor : UIColor.secondaryLabel
        chiselButton.accessibilityValue = on ? "On" : "Off"
    }

    private func toggleChisel() {
        guard var p = prefs[.marker] else { return }
        p.chisel.toggle()
        prefs[.marker] = p
        updateChiselOption()
        pushTool()
    }

    private func toggleSoluble() {
        guard var p = prefs[.pencil] else { return }
        p.soluble.toggle()
        prefs[.pencil] = p
        updateSolubleOption()
        pushTool()
    }

    // MARK: - Presets

    /// A tool's current settings as a preset.
    private func preset(of kind: ToolKind) -> ToolPreset? {
        guard let p = prefs[kind] else { return nil }
        return ToolPreset(tool: kind.rawValue, radius: p.radius, load: p.load, water: p.water,
                          presence: p.presence, paintDensity: p.paintDensity,
                          color: ToolPreset.components(of: p.color),
                          soluble: kind == .pencil ? p.soluble : nil,
                          hardness: kind == .pencil ? p.hardness : nil,
                          chisel: kind == .marker ? p.chisel : nil)
    }

    private func savePreset() {
        if brushActive, currentTool == .imported {
            saveImportedPreset()
            return
        }
        guard brushActive, let preset = preset(of: currentTool) else { return }
        guard !presets.contains(preset) else { return }
        presets.append(preset)
        ToolPreset.save(presets)
        rebuildPresets()
        placeTray()
    }

    /// Takes up a preset (or a recent brush): its brush with its settings,
    /// which fold away under the brush's picture, leaving its presets.
    private func applyPreset(_ preset: ToolPreset) {
        guard prefs[preset.kind] != nil else { return }
        setPrefs(from: preset)
        optionsCollapsed = true
        selectTool(preset.kind)
    }

    private func setPrefs(from preset: ToolPreset) {
        let kind = preset.kind
        guard var p = prefs[kind] else { return }
        // One of the six sizes (an older preset takes the nearest).
        p.radius = BrushSize.snapped(preset.radius, kind)
        p.load = preset.load
        p.water = preset.water
        p.presence = preset.presence
        p.paintDensity = preset.paintDensity
        if kind == .marker { p.chisel = preset.chisel ?? false }
        if kind == .pencil {
            p.soluble = preset.soluble ?? false
            p.hardness = PencilGrade.snapped(preset.hardness ?? PencilGrade.defaultHardness)
        }
        p.color = preset.uiColor
        prefs[kind] = p
    }

    // Each tool's settings and the selected tool, kept across drawings and
    // launches; written when they have changed (checked with the autosave).
    private var savedToolSettings: ToolSettings?

    private func saveToolSettings() {
        let settings = ToolSettings(current: currentTool.rawValue,
                                    tools: (Self.toolOrder + [.imported]).compactMap { preset(of: $0) },
                                    order: sidebarOrder, importedBrush: currentImportedTip?.id)
        saveActive()
        guard settings != savedToolSettings else { return }
        settings.save()
        savedToolSettings = settings
    }

    /// A brush's tray of presets, under its picture (see placeTray).
    private func buildPresetTray(_ kind: ToolKind) {
        let list = JiggleList(axis: .vertical, inset: .zero)
        list.stack.spacing = 6
        list.stack.alignment = .fill
        // A preset's badge goes by its tip (the rest runs off the screen).
        list.badgeAnchor = { $0.subviews.last ?? $0 }
        list.onMove = { [weak self] from, to in
            guard let self = self, let shown = self.shownPresets[kind], from < shown.count, to < shown.count else { return }
            self.presets.insert(self.presets.remove(at: shown[from]), at: shown[to])
            ToolPreset.save(self.presets)
            self.rebuildPresets()
        }
        list.onDelete = { [weak self] i in
            guard let self = self, let shown = self.shownPresets[kind], i < shown.count else { return }
            self.presets.remove(at: shown[i])
            ToolPreset.save(self.presets)
            self.rebuildPresets()
            self.placeTray()
        }
        list.onHold = { [weak self, weak list] v in
            if let list = list { self?.beginReorder(list, at: v) }
        }
        // No tray: the pictures lie across the column as the tools do.
        let column = UIView()
        list.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(list)
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            list.topAnchor.constraint(equalTo: column.topAnchor),
            list.bottomAnchor.constraint(equalTo: column.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: column.trailingAnchor),
        ])
        presetLists[kind] = list
        presetTrays[kind] = column
    }

    /// Each brush's presets, under its picture: each is the brush's
    /// picture as it would look with those settings (the size whose tip is
    /// as wide as its mark, the tip in its color), lying across the column
    /// as the tools do.
    private func rebuildPresets() {
        let artColor = toolArtColor
        presetArtColor = artColor
        for kind in Self.toolOrder {
            let shown = presets.indices.filter { presets[$0].kind == kind }
            shownPresets[kind] = shown
            let rows: [UIView] = shown.map { i in
                let preset = presets[i]
                var config = UIButton.Configuration.plain()
                let pick = ToolArt.pick(kind, width: markWidth(radius: preset.radius))
                config.image = ToolArt.strip(ToolArt.name(kind, index: pick.index), width: Self.sidebarWidth,
                                             tipInset: Self.tipIn,
                                             color: artColor,
                                             flipped: false, scale: pick.scale, look: ToolArt.Look.of(preset))?
                    .withRenderingMode(.alwaysOriginal)
                config.contentInsets = .zero
                config.background.backgroundColor = .clear
                let height = config.image?.size.height ?? 30
                let b = UIButton(configuration: config)
                b.accessibilityLabel = "\(Self.toolNames[kind] ?? "Tool") preset, size \(BrushSize.name(ofRadius: preset.radius, kind))"
                b.accessibilityHint = "Hold to put the presets in order or delete them."
                b.addAction(UIAction { [weak self] _ in self?.applyPreset(preset) }, for: .touchUpInside)
                b.accessibilityCustomActions = [activeAction { ActiveBrush(preset: preset) }]
                let row = UIView()
                b.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(b)
                NSLayoutConstraint.activate([
                    b.topAnchor.constraint(equalTo: row.topAnchor),
                    b.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    b.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                    b.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                    b.heightAnchor.constraint(equalToConstant: height),
                ])
                // Where the badge goes while they jiggle: by the tip.
                let tip = UIView()
                tip.isUserInteractionEnabled = false
                tip.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(tip)
                NSLayoutConstraint.activate([
                    tip.topAnchor.constraint(equalTo: row.topAnchor),
                    tip.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    tip.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                    tip.widthAnchor.constraint(equalToConstant: 44),
                ])
                return row
            }
            presetLists[kind]?.setItems(rows)
        }
        // Centred anew for the trays' heights (see layoutSidebar).
        view.setNeedsLayout()
    }

    // MARK: - Layout helpers

    /// Preferred width that may shrink (to `minimum`) when the panel is
    /// narrow, and below it rather than break the layout when it must.
    /// The area the panel may use. On iPadOS 26 a resizable window puts its
    /// close, minimise and full-screen buttons in the top-left corner, over
    /// the app. The corner-adapted safe area is inset sideways around them,
    /// so the panel starts to their right instead of under them. Builds made
    /// with an older SDK run in compatibility mode, where the system keeps
    /// those buttons in a bar above the app and the plain safe area is enough.
    private func panelLayoutGuide() -> UILayoutGuide {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return view.layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))
        }
        #endif
        return view.safeAreaLayoutGuide
    }

    private func preferWidth(_ v: UIView, _ width: CGFloat, minimum: CGFloat) {
        let c = v.widthAnchor.constraint(equalToConstant: width)
        c.priority = .defaultHigh
        c.isActive = true
        let m = v.widthAnchor.constraint(greaterThanOrEqualToConstant: minimum)
        m.priority = UILayoutPriority(999)
        m.isActive = true
    }

    private func showError(_ message: String) {
        if errorLabel.superview == nil {
            errorLabel.frame = view.bounds.insetBy(dx: 40, dy: 40)
            errorLabel.textColor = .systemRed
            errorLabel.numberOfLines = 0
            view.addSubview(errorLabel)
        }
        errorLabel.text = message
        errorLabel.isHidden = false
    }

    // MARK: - Tool state

    /// `active`: the active brush this takes up (nil: the sidebar's own).
    private func selectTool(_ kind: ToolKind, active: UUID? = nil) {
        activeInHand = active
        currentTool = kind
        erasing = false
        setMode(move: false, cut: false)
        rebuildPresets()
        placeTray()
        updateToolPalette()
        if kind == .imported { takeImportedSliders() }
        guard let p = prefs[kind] else { return }
        configureSizeScrub(for: kind)
        loadScrub.title = kind == .oil ? "Paint" : kind == .ink ? "Ink"
            : kind == .marker ? "Age" : kind == .imported ? "Opacity" : "Load"
        loadScrub.accessibilityHint = kind == .ink
            ? "Slide up for a full, wet brush, down for a drier one whose hairs show."
            : kind == .marker ? "Slide up for an older marker, whose line streaks, down for a fresh one." : nil
        if kind == .imported, let e = currentImportedTip.flatMap({ ImportedBrushes.shared.entry($0.id) }) {
            sizeScrub.value = e.sizeSlider
            loadScrub.value = e.opacitySlider
        } else {
            sizeScrub.value = BrushSize.value(ofRadius: p.radius, kind)
            loadScrub.value = kind == .marker ? 1 - p.load : p.load
        }
        densityScrub.value = p.paintDensity
        gradeScrub.value = p.hardness
        showOptions(for: kind)
        pushTool()
    }

    /// The settings the tray shows: the brush's (nil: the stamp's).
    private func showOptions(for kind: ToolKind?) {
        let brush = kind != nil
        showTipName(kind == .imported)
        sizeScrub.isHidden = !brush
        gradeScrub.isHidden = kind != .pencil
        loadScrub.isHidden = !brush || kind == .pencil
        densityScrub.isHidden = kind != .oil
        solubleButton.isHidden = kind != .pencil
        updateSolubleOption()
        chiselButton.isHidden = kind != .marker
        updateChiselOption()
        dryTimeScrub.isHidden = kind != .ink
        dryButton.isHidden = kind != .ink
        stampScrub.isHidden = brush
        randomTurnButton.isHidden = brush
        tapModeButton.isHidden = brush
        addPresetButton.isHidden = !brush
        addPresetButton.accessibilityHint = kind == .imported
            ? "Saves the brush with its size and opacity; its presets show under the imported brushes."
            : "Saves the brush and its settings; its presets show under its picture."
    }

    /// The imported brush's name at the head of its settings, in type small
    /// enough for its longest word to fit across the tray.
    private func showTipName(_ show: Bool) {
        let name = currentImportedTip?.name ?? ""
        tipNameLabel.isHidden = !show || name.isEmpty
        guard !tipNameLabel.isHidden else { return }
        let room = Self.toolButtonWidth - 8
        let words = name.split(separator: " ").map(String.init)
        var size: CGFloat = 12
        func font(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }
        while size > 8, words.contains(where: { ($0 as NSString).size(withAttributes: [.font: font(size)]).width > room }) {
            size -= 0.5
        }
        tipNameLabel.font = font(size)
        tipNameLabel.text = name
    }

    /// The move tool: the brush stays selected underneath, its settings
    /// put away until a brush is chosen again.
    /// Move: the open layer's drawing (or picture, or text) moves with a
    /// drag, or its color group does (MoveTarget). No brush is selected meanwhile; Move again goes back to the
    /// brush.
    private func selectMove() {
        if moveMode {
            selectTool(currentTool, active: activeInHand)
            return
        }
        setMode(move: true, cut: false)
        placeTray()
        updateToolPalette()
    }

    /// The move tool on a picture or text layer: the drag floats the layer
    /// (as its transform frame does) and puts it down where it is left.
    /// The layer is floated in the background, so the drag is caught up
    /// with once it is.
    private var layerDrag: (start: CGPoint, now: CGPoint, ended: Bool, pose: Renderer.PiecePose?)?

    private func layerDragged(_ phase: CanvasView.LayerDrag, at p: CGPoint) {
        // (One touch moves the one or the other, to its end.)
        if phase == .began { dragsGroup = movesGroup }
        if dragsGroup {
            groupDragged(phase, at: p)
            return
        }
        switch phase {
        case .began:
            layerDrag = (p, p, false, nil)
            if layerTransform != nil {
                applyLayerDrag()
            } else {
                floatForLayerDrag()
            }
        case .moved:
            layerDrag?.now = p
            applyLayerDrag()
        case .ended:
            layerDrag?.now = p
            layerDrag?.ended = true
            applyLayerDrag()
        case .cancelled:
            let back = layerDrag?.start ?? p
            layerDrag?.now = back
            layerDrag?.ended = true
            applyLayerDrag()
        }
    }

    /// Floats the open picture or text layer for the move tool's drag.
    /// Just put down (Move chosen while its frame was up), its picture is
    /// still being drawn: it floats once that is done, and the drag so far
    /// is caught up with.
    private func floatForLayerDrag(tries: Int = 40) {
        guard layerDrag != nil, layerTransform == nil, let r = renderer else { return }
        if layerPicturePending != nil || (r.isPlacing && r.pieceIsLayer) {
            guard tries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.floatForLayerDrag(tries: tries - 1)
            }
            return
        }
        beginLayerTransform { [weak self] in self?.applyLayerDrag() }
    }

    private func applyLayerDrag() {
        guard var d = layerDrag, layerTransform != nil, let r = renderer, r.pieceIsLayer,
              let cv = canvasView else { return }
        if d.pose == nil {
            d.pose = r.piecePose
            r.notePieceEdit()
        }
        guard let start = d.pose else { return }
        let k = cv.contentScaleFactor
        var pose = start
        pose.center = start.center + r.canvasPoint(fromViewPoint: d.now, scale: k)
            - r.canvasPoint(fromViewPoint: d.start, scale: k)
        r.setPiecePose(pose)
        pieceOverlay.pieceChanged()
        layerDrag = d
        if d.ended {
            layerDrag = nil
            finishPlacing(apply: true)
        }
    }

    // MARK: - Moving a color group

    /// The move tool's Color: the drag moves every layer of the open
    /// layer's color group, hidden ones too, so that they stay in register
    /// with one another. `layer`: the open one. `waiting`: for a picture
    /// put down to settle.
    private var groupDrag: (layer: UUID, start: CGPoint, now: CGPoint, ended: Bool, waiting: Bool)?
    private var dragsGroup = false

    private func groupDragged(_ phase: CanvasView.LayerDrag, at p: CGPoint) {
        switch phase {
        case .began:
            finishPlacing(apply: true)
            groupDrag = renderer.map { ($0.latestDocument.id, p, p, false, false) }
        case .moved:
            groupDrag?.now = p
            applyGroupDrag()
        case .ended:
            groupDrag?.now = p
            groupDrag?.ended = true
            applyGroupDrag()
        case .cancelled:
            groupDrag = nil
            renderer?.cancelMove()
        }
    }

    /// The layers of the open layer's color group that a drag moves: all
    /// but a radial pattern, whose copies turn about the page's middle.
    private func layersToMove() -> [UUID] {
        guard let r = renderer, let s = currentStack else { return [] }
        guard let g = s.group(of: r.latestDocument.id) else { return [r.latestDocument.id] }
        return LayerStack.layers(of: g).filter { $0.radial != true }.map(\.id)
    }

    private func applyGroupDrag(tries: Int = 40) {
        guard let d = groupDrag, !d.waiting, let r = renderer, let cv = canvasView else { return }
        // Another layer opened meanwhile: the drag was not for that one.
        guard d.layer == r.latestDocument.id else { groupDrag = nil; return }
        let by = CGPoint(x: d.now.x - d.start.x, y: d.now.y - d.start.y)
        let layers = layersToMove()
        if !r.isMoving {
            // It starts once the touch actually moves.
            guard hypot(by.x, by.y) >= 3 else {
                if d.ended { groupDrag = nil }
                return
            }
            // A picture or text layer just put down is still being drawn
            // where it was left: the drag is caught up with after.
            if (layerPicturePending != nil || (r.isPlacing && r.pieceIsLayer)) && tries > 0 {
                groupDrag?.waiting = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.groupDrag?.waiting = false
                    self?.applyGroupDrag(tries: tries - 1)
                }
                return
            }
            guard !layers.isEmpty, editsEnabled, !opening, !r.hasPendingLoad else {
                if layers.isEmpty { warnBlockedStroke("Radial pattern: moves only as a layer") }
                groupDrag = nil
                return
            }
            r.beginMove(with: Set(layers))
            guard r.isMoving else { groupDrag = nil; return }
        }
        let k = cv.contentScaleFactor
        r.updateMove(viewTranslation: by, scale: k)
        guard d.ended else { return }
        groupDrag = nil
        let open = r.latestDocument.id
        let end = r.endGroupMove(viewTranslation: by, scale: k,
                                 drawing: openPictureLayer == nil && layers.contains(open))
        guard end.by != .zero, let s = currentStack else { return }
        // Kept in the project's pixels (the canvas can be smaller, to fit
        // this iPad).
        let moved = end.by / canvasPerProjectPixel
        moveLayers(layers, by: moved, openDone: true)
        let colors = s.capturedColors(name: "", withPlanning: true)
        redoSteps.removeAll()
        colorUndo.append(ColorStep(project: s.id, target: "move", before: colors, after: colors, at: Date(),
                                   layer: open, session: loadSession, mark: r.latestDocument.lastEditID,
                                   move: GroupMove(layers: layers, by: moved, drawn: end.drawn)))
        if colorUndo.count > 100 { colorUndo.removeFirst() }
    }

    /// Moves layers of the open project by `d` of its pixels. The open
    /// one's drawing moves at once (`openDone`: it has already); a closed
    /// one's keeps how far it went until it opens (LayerNode.shift). An
    /// image or text layer sits elsewhere, and its picture is made there;
    /// so is a pattern's, which fills the page wherever its tile is. Until
    /// they are, the pictures they had show moved.
    private func moveLayers(_ ids: [UUID], by d: SIMD2<Float>, openDone: Bool) {
        guard let r = renderer, var s = currentStack else { return }
        let open = r.latestDocument.id
        let onCanvas = d * canvasPerProjectPixel
        let step = SIMD2<Int>(Int(onCanvas.x.rounded()), Int(onCanvas.y.rounded()))
        for id in ids {
            guard let node = s.node(id), !node.isFolder, node.radial != true else { continue }
            if var place = node.placement {
                let m = place.middle + d
                place.center = [m.x, m.y]
                s.update(id) { $0.placement = place }
                // (One being made where it was is not kept.)
                pictureRuns[id] = (pictureRuns[id] ?? 0) + 1
                r.shiftLayerInk(id, by: step)
                remakeMovedPicture(id)
            } else if id == open {
                if !openDone {
                    let before = r.latestDocument.lastEditID
                    r.slideDrawing(by: onCanvas)
                    remark(from: before, to: r.latestDocument.lastEditID)
                }
                // (As the layers clipped to it see it, until it is taken
                // again.)
                r.shiftLayerInk(id, by: step)
            } else {
                let from = node.shifted
                var to = from + d
                if abs(to.x) < 0.01 && abs(to.y) < 0.01 { to = .zero }
                s.update(id) { $0.shifted = to }
                guard node.pattern == true else { continue }
                patternsMoved[id] = (patternsMoved[id]?.from ?? from, Date())
                r.shiftLayerInk(id, by: step)
                remakeMovedPicture(id)
            }
        }
        s.modified = Date()
        library.writeStack(s)
        layersPanel?.forgetThumbnails()
        applyLayers(thenThumbnail: true)
        // The open drawing is written with the others, not some time on.
        autosave()
        picturesSettled()
    }

    /// The open drawing's latest edit is another one, with nothing done
    /// that Undo takes back: the steps made when it was `before` are still
    /// as new.
    private func remark(from before: Int?, to after: Int?) {
        guard before != after else { return }
        if sessionMark == before { sessionMark = after }
        for i in colorUndo.indices where colorUndo[i].session == loadSession && colorUndo[i].mark == before {
            colorUndo[i].mark = after
        }
    }

    /// Layers whose pictures are to be made where they moved to, one at a
    /// time. What waits for the pictures waits for these (see
    /// picturesSettled).
    private var movedPictures: [UUID] = []
    /// Of those, the pattern layers: where the picture each has now shows
    /// it (LayerNode.shift then), and when it last moved.
    private var patternsMoved: [UUID: (from: SIMD2<Float>, at: Date)] = [:]

    private func remakeMovedPicture(_ id: UUID) {
        if !movedPictures.contains(id) { movedPictures.append(id) }
    }

    /// Makes one of them, from the layer as it is now. Counted in
    /// picturesWriting until it is written.
    private func makeMovedPicture(_ id: UUID) {
        guard let r = renderer, let s = library.stack(ofLayer: id), let node = s.node(id) else {
            patternsMoved[id] = nil
            return
        }
        let size = currentStack?.id == s.id ? r.latestDocument.canvasSize : (width: s.width, height: s.height)
        let kept: (Bool) -> Void = { [weak self] kept in
            if kept { self?.saveScrapThumbnail() }
        }
        if let t = node.text {
            redrawLayerPicture(id, on: size, { w, h, k in TextLayers.ink(t, width: w, height: h, scale: k) }, done: kept)
            return
        }
        picturesWriting += 1
        if node.image != nil {
            readInk(id) { [weak self] ink in
                guard let self = self else { return }
                if let ink = ink, let now = self.library.stack(ofLayer: id)?.node(id), let place = now.placement,
                   let own = now.pictureSize {
                    self.redrawLayerPicture(id, on: size, { w, h, k in
                        PictureLayers.ink(ink, size: own, at: place, width: w, height: h, scale: k)
                    }, done: kept)
                }
                self.pictureWritten()
            }
            return
        }
        let to = node.shifted
        guard let moved = patternsMoved[id], moved.from != to else {
            patternsMoved[id] = nil
            pictureWritten()
            return
        }
        library.movePattern(id, from: moved.from, to: to, page: s.width, width: size.width, height: size.height) { [weak self] made in
            guard let self = self else { return }
            // Opened meanwhile: its picture is made from its drawing.
            guard let r = self.renderer, self.patternsMoved[id] != nil, var s = self.library.stack(ofLayer: id),
                  let now = s.node(id)?.shifted else {
                self.pictureWritten()
                return
            }
            let k = Float(size.width) / Float(max(s.width, 1))
            func onCanvas(_ d: SIMD2<Float>) -> SIMD2<Int> {
                SIMD2<Int>(Int((d.x * k).rounded()), Int((d.y * k).rounded()))
            }
            switch made {
            case .ink(let ink):
                r.keepLayerInk(id, ink, version: moved.at)
                // (Moved on since: shown there until that is made too.)
                r.shiftLayerInk(id, by: onCanvas(now - to))
                self.patternsMoved[id] = now == to ? nil : (to, self.patternsMoved[id]?.at ?? Date())
                self.writeLayerPicture(id, ink, version: moved.at, width: size.width, height: size.height)
                self.saveScrapThumbnail()
            case .radial:
                // Not known for one until now (its project is from before
                // that was kept): it goes back.
                s.update(id) {
                    $0.radial = true
                    $0.shifted = .zero
                }
                self.patternsMoved[id] = nil
                self.library.writeStack(s)
                r.shiftLayerInk(id, by: onCanvas(moved.from - now))
                self.pictureWritten()
                self.saveScrapThumbnail()
            case .unread:
                self.patternsMoved[id] = nil
                self.pictureWritten()
            }
        }
    }

    /// The scissors: as Move, the brush stays selected underneath.
    private func selectCut() {
        setMode(move: false, cut: true)
        placeTray()
        updateToolPalette()
    }

    // MARK: - Fill

    /// Fill in the selection's tray: the selection is placed where it
    /// floats, its outline is filled with ink there, and the selection
    /// stays up, holding the fill (and what was under it), so that it can
    /// be moved, copied and the rest (an empty selection offers only Fill).
    private func fillSelection() {
        guard let r = renderer, let outline = r.pieceOutline(), outline.count >= 3 else { return }
        finishPlacing(apply: true)
        fillPolygon(outline)
        // Lifted a pixel and a half wider than the fill, so its smoothed
        // edge comes away whole when it is moved.
        r.beginLift(canvasOutline: Self.grown(outline, by: 1.5), keepsEmpty: true) { [weak self] found in
            guard let self = self, found, !self.placing else { return }
            self.startPlacing()
        }
    }

    /// A closed outline (canvas pixels) pushed out by `d` along its
    /// corners' normals (mitres held to twice `d`). Repeated points are
    /// dropped first. For a lasso: which side is out is from its winding.
    static func grown(_ outline: [SIMD2<Float>], by d: Float) -> [SIMD2<Float>] {
        var pts: [SIMD2<Float>] = []
        for q in outline where pts.last.map({ simd_distance($0, q) > 1e-3 }) ?? true { pts.append(q) }
        if pts.count > 1, let first = pts.first, let last = pts.last, simd_distance(first, last) <= 1e-3 { pts.removeLast() }
        let n = pts.count
        guard n >= 3, d != 0 else { return outline }
        var area: Float = 0
        for i in 0..<n {
            let a = pts[i], b = pts[(i + 1) % n]
            area += a.x * b.y - b.x * a.y
        }
        // Positive area: the inside is to the left of each edge (as x and y
        // run), so out is to the right.
        let out: Float = area >= 0 ? 1 : -1
        func normal(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
            let e = simd_normalize(b - a)
            return SIMD2(e.y, -e.x) * out
        }
        return (0..<n).map { i in
            let prev = pts[(i + n - 1) % n], cur = pts[i], next = pts[(i + 1) % n]
            let n1 = normal(prev, cur), n2 = normal(cur, next)
            let sum = n1 + n2
            let len = simd_length(sum)
            guard len > 1e-4 else { return cur + n1 * d }
            let m = sum / len
            let k = max(simd_dot(m, n1), 0.5)
            return cur + m * (d / k)
        }
    }

    /// Lays a closed outline (canvas pixels) as flat ink, its edge smoothed.
    private func fillPolygon(_ points: [SIMD2<Float>]) {
        guard let r = renderer, points.count >= 3 else { return }
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }
        let x0 = max(Int(minX.rounded(.down)) - 1, 0), y0 = max(Int(minY.rounded(.down)) - 1, 0)
        let x1 = min(Int(maxX.rounded(.up)) + 1, r.canvasWidth), y1 = min(Int(maxY.rounded(.up)) + 1, r.canvasHeight)
        let w = x1 - x0, h = y1 - y0
        guard w > 0, h > 0 else { return }
        var mask = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = mask.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // Rows top down, as the canvas's.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.beginPath()
            for (i, p) in points.enumerated() {
                let q = CGPoint(x: CGFloat(p.x) - CGFloat(x0), y: CGFloat(p.y) - CGFloat(y0))
                if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) }
            }
            ctx.closePath()
            ctx.fillPath()
            return true
        }
        guard drawn, mask.contains(where: { $0 > 0 }) else { return }
        r.fill(mask: mask, width: w, height: h, origin: SIMD2<Int>(x0, y0))
    }

    /// A tool's button: another tool is selected with its settings showing;
    /// the selected one folds its settings away or brings them back (its
    /// presets stay).
    private func toolButtonTapped(_ kind: ToolKind) {
        if kind == currentTool && brushActive && activeInHand == nil {
            optionsCollapsed.toggle()
            placeTray()
            updateToolPalette()
            return
        }
        optionsCollapsed = false
        selectTool(kind)
    }

    /// The selected tool's settings sit in a tray joined to its picture
    /// (unless they are folded away, Move or Cut is in use, or the tools
    /// are being put in order). Each brush's presets lie under its picture
    /// (under its settings while they show), whatever tool is in use. The guide's tray (its Type)
    /// sits under the Ruler while a guide shows. (The trays come out first:
    /// they may sit above their buttons.)
    private func placeTray() {
        view.setNeedsLayout()
        guard reorderScope == nil else { return keepPresetTrays() }
        toolTray.removeFromSuperview()
        guideTray.removeFromSuperview()
        selectTray.removeFromSuperview()
        for t in presetTrays.values { t.removeFromSuperview() }
        for b in sidebarButtons.values { toolColumn.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        for b in importedButtons.values { importedList.stack.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        for b in activeTray.brushList.items { activeTray.brushList.stack.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        addPresetButton.isEnabled = brushActive
        if rulerOverlay.isShown, let at = toolColumn.arrangedSubviews.firstIndex(of: rulerButton) {
            toolColumn.insertArrangedSubview(guideTray, at: at + 1)
            toolColumn.setCustomSpacing(-Self.trayTuck, after: rulerButton)
            toolColumn.sendSubviewToBack(guideTray)
        }
        if cutMode, let at = toolColumn.arrangedSubviews.firstIndex(of: cutButton) {
            toolColumn.insertArrangedSubview(selectTray, at: at + 1)
            toolColumn.setCustomSpacing(-Self.trayTuck, after: cutButton)
            toolColumn.sendSubviewToBack(selectTray)
        }
        let owner: UIButton?
        if stampMode {
            owner = optionsCollapsed ? nil : stampButton
        } else if brushActive && !optionsCollapsed {
            // An active brush's settings go under it in the tray; an
            // imported brush's under its picture, among the imported
            // brushes.
            owner = activeInHand != nil ? activeInHand.flatMap { activeButtons[$0] }
                : currentTool == .imported ? currentImportedTip.flatMap { importedButtons[$0.id] } : paletteButtons[currentTool]
        } else {
            owner = nil
        }
        if let b = owner, let column = b.superview as? UIStackView, let at = column.arrangedSubviews.firstIndex(of: b) {
            column.insertArrangedSubview(toolTray, at: at + 1)
            // Its top behind the tool's picture, or on the imported brushes'
            // paper (or in the tray), clear of the stroke.
            let onPaper = column !== toolColumn
            toolTrayStack.layoutMargins.top = onPaper ? 8 : 6 + Self.trayTuck
            column.setCustomSpacing(onPaper ? 0 : -Self.trayTuck, after: b)
            column.setCustomSpacing(onPaper ? 6 : UIStackView.spacingUseDefault, after: toolTray)
            column.sendSubviewToBack(toolTray)
        }
        for kind in Self.toolOrder {
            guard let presetsView = presetTrays[kind], let b = paletteButtons[kind],
                  !(shownPresets[kind] ?? []).isEmpty else { continue }
            // Under the settings while they show, else under the picture.
            let above: UIView = owner === b ? toolTray : b
            guard let at = toolColumn.arrangedSubviews.firstIndex(of: above) else { continue }
            toolColumn.insertArrangedSubview(presetsView, at: at + 1)
            toolColumn.setCustomSpacing(6, after: above)
        }
    }

    /// While the sidebar is being put in order the settings are away, and
    /// each brush's presets stay with it (those there are not taken out and
    /// put back: that would stop their jiggling).
    private func keepPresetTrays() {
        for kind in Self.toolOrder {
            guard let tray = presetTrays[kind], let b = paletteButtons[kind] else { continue }
            if (shownPresets[kind] ?? []).isEmpty {
                tray.removeFromSuperview()
            } else if tray.superview !== toolColumn, let at = toolColumn.arrangedSubviews.firstIndex(of: b) {
                toolColumn.insertArrangedSubview(tray, at: at + 1)
            }
            toolColumn.setCustomSpacing(tray.superview === toolColumn ? 6 : UIStackView.spacingUseDefault, after: b)
        }
    }

    /// Takes out the settings that lie in what is being put in order.
    private func putSettingsAway(_ scope: ReorderScope) {
        let inLooseTray = toolTray.isDescendant(of: activeTray) && !active.docked
        if inLooseTray == (scope == .tray) {
            toolTray.removeFromSuperview()
            for b in activeTray.brushList.items { activeTray.brushList.stack.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        }
        guard scope == .sidebar else { return }
        guideTray.removeFromSuperview()
        selectTray.removeFromSuperview()
        for b in sidebarButtons.values { toolColumn.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        for b in importedButtons.values { importedList.stack.setCustomSpacing(UIStackView.spacingUseDefault, after: b) }
        keepPresetTrays()
    }

    /// A piece still floating is placed before the tool changes.
    private func setMode(move: Bool, cut: Bool, stamp: Bool = false, text: Bool = false) {
        finishPlacing(apply: true)
        moveMode = move
        cutMode = cut
        stampMode = stamp
        textMode = text
        canvasView?.moveMode = move
        canvasView?.moveDragsGroup = movesGroup
        moveTargets.isHidden = !move
        pieceOverlay.moveTool = move
        canvasView?.cutMode = cut
        canvasView?.textMode = text
        // The stamp takes the Pencil: it moves and prints the stamp.
        canvasView?.stampMode = stamp
        stampOverlay.setActive(stamp && openPictureLayer == nil)
        // With the move or cut tool one finger drags or cuts, so only two
        // slide the page.
        panGesture?.minimumNumberOfTouches = move || cut || text ? 2 : 1
    }

    // MARK: - Pieces (the scissors, pasted and dropped images)

    /// The scissors' outline lifted: cut out what it holds and float it.
    /// Round nothing, it stays as an empty selection, to be filled.
    private func cut(_ outline: [CGPoint]) {
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, !placing else {
            canvasView?.clearLasso()
            return
        }
        // An image layer is kept as its picture, not as marks: it is made a
        // drawing layer first (asked), and the outline lifts from that.
        if openPictureLayer?.image != nil {
            askRasterizeImageLayer { [weak self] done in
                guard done else { self?.canvasView?.clearLasso(); return }
                self?.cut(outline)
            }
            return
        }
        r.beginLift(viewOutline: outline, scale: cv.contentScaleFactor, keepsEmpty: true) { [weak self] found in
            guard let self = self else { return }
            self.canvasView?.clearLasso()
            if found {
                self.startPlacing()
            } else {
                // The outline could not be used (too small, or off the page).
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
    }

    /// Asks to make the open image layer a drawing layer, so it can be
    /// cut from and drawn on: its picture is drawn onto its (empty)
    /// drawing where it sits, at the canvas's resolution, as Merge Down
    /// draws it, and the picture it kept at its own resolution goes.
    /// `done` gets true once it has.
    private func askRasterizeImageLayer(_ done: @escaping (Bool) -> Void) {
        guard presentedViewController == nil, let node = openPictureLayer, node.image != nil else {
            done(false)
            return
        }
        let alert = UIAlertController(
            title: "Rasterize Image Layer?",
            message: "To select part of \"\(node.name)\", it becomes a drawing layer at the canvas's "
                + "resolution. It can then be cut from and drawn on, but no longer scaled up from the "
                + "original image.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(false) })
        alert.addAction(UIAlertAction(title: "Rasterize", style: .default) { [weak self] _ in
            guard let self = self else { done(false); return }
            self.rasterizeImageLayer(node.id, then: done)
        })
        present(alert, animated: true)
    }

    private func rasterizeImageLayer(_ id: UUID, then done: @escaping (Bool) -> Void) {
        guard let r = renderer, r.latestDocument.id == id, let s = currentStack, let node = s.node(id),
              node.image != nil, let place = node.placement, let own = node.pictureSize else {
            done(false)
            return
        }
        // Where it sits (project pixels) on this canvas.
        let k = canvasPerProjectPixel
        let size = own * place.scale * k, center = place.middle * k
        readInk(id) { [weak self] ink in
            guard let self = self, let r = self.renderer, r.latestDocument.id == id,
                  var stack = self.currentStack, stack.node(id)?.image != nil else { done(false); return }
            guard let ink = ink,
                  r.placePicture(ink, center: center, size: size, rotation: place.rotation) else {
                self.showMessage("Can't Rasterize", "The image could not be drawn onto its layer.")
                done(false)
                return
            }
            stack.update(id) { $0.image = nil }
            stack.modified = Date()
            self.library.writeStack(stack)
            self.library.dropImageOriginal(id)
            if self.inkCache?.id == id { self.inkCache = nil }
            self.updateLayerTapMode()
            self.refreshLayersButton()
            self.applyLayers(thenThumbnail: true)
            done(true)
        }
    }

    /// Brings in an image (the clipboard's when nil) as an image layer of
    /// its own over the open layer, kept at its own resolution (see
    /// PictureLayers), and floats it to be placed: centred on `point`
    /// (canvas view points) when given.
    private func placeImage(_ image: UIImage? = nil, at point: CGPoint? = nil) {
        // While the reference images show, it is one of them.
        if referenceOverlay.isShown {
            if let picture = image ?? UIPasteboard.general.image { addReferences([picture], at: point) }
            return
        }
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, presentedViewController == nil,
              !opening, !cv.isDrawing, !r.isRedrawing, currentStack != nil,
              let picture = image ?? UIPasteboard.general.image else { return }
        finishPlacing(apply: true)
        let scale = cv.contentScaleFactor
        showBusy(0, "Importing")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let kept = PictureLayers.original(picture)
            let ink = kept.flatMap { PictureLayers.ink(original: $0.png) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.showBusy(nil, "")
                guard let kept = kept, let ink = ink else {
                    self.showMessage("Can't Place Image", "This image could not be read.")
                    return
                }
                self.addImageLayer(kept.png, ink: ink, width: kept.width, height: kept.height,
                                   at: point, scale: scale)
            }
        }
    }

    /// A new image layer of `original` over the open layer (in its
    /// group), opened and floated in the frame to be placed.
    private func addImageLayer(_ original: Data, ink: CGImage, width: Int, height: Int, at point: CGPoint?,
                               scale: CGFloat) {
        guard let r = renderer, !opening, editsEnabled, let s = currentStack else { return }
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        let open = r.latestDocument
        let size = open.size, docScale = open.scale
        let name = Self.unusedName("Image", in: s)
        let pixels = SIMD2<Float>(Float(width), Float(height))
        // Upright on the screen, however the page is turned.
        let pose = r.fittedPose(size: pixels, rotation: PageTurn.upright(r.viewTurn), atViewPoint: point, scale: scale)
        // (Canvas pixels; the layer keeps where it sits in project pixels.)
        let k = canvasPerProjectPixel
        // The layer left is kept as ink, to show under the new one at once.
        keepOpenLayerInk()
        // (As finishing a placement may have changed it.)
        guard let stack = currentStack else { return }
        let below = stack.slot(of: open.id) ?? LayerSlot(folder: stack.groups.first?.id, index: 0)
        let doc = r.newDocument(scale: docScale, name: name, size: size)
        let layer = ImageLayer(width: width, height: height,
                               placement: LayerPlacement(center: pose.center / k, scale: pose.scale / k,
                                                         rotation: pose.rotation))
        library.addImageLayer(doc, image: layer, original: original, to: stack.id, at: below)
        savedAt[doc.id] = doc.modified
        inkCache = (doc.id, ink)
        newPictureLayer = doc.id
        afterLoad()
        beginLayerTransform()
    }

    /// The open layer, if it is a picture layer (not painted on).
    private var openPictureLayer: LayerNode? {
        guard let r = renderer, let n = currentStack?.node(r.latestDocument.id), n.isPictureLayer else { return nil }
        return n
    }

    /// The canvas takes a tap instead of a stroke while a picture layer is
    /// open (and the stamp keeps away).
    private func updateLayerTapMode() {
        let picture = openPictureLayer != nil
        canvasView?.layerTapMode = picture
        canvasView?.lassoesPicture = openPictureLayer?.image != nil
        stampOverlay.setActive(stampMode && !picture)
    }

    /// A picture layer's ink (see PictureLayers.ink), read in the
    /// background; `done` runs on the main queue (nil if it can't be read).
    private func readInk(_ id: UUID, done: @escaping (CGImage?) -> Void) {
        if let c = inkCache, c.id == id { done(c.ink); return }
        if let t = library.stack(ofLayer: id)?.node(id)?.text {
            DispatchQueue.global(qos: .userInitiated).async {
                let ink = TextLayers.ink(t)
                DispatchQueue.main.async { [weak self] in
                    if let ink = ink { self?.inkCache = (id, ink) }
                    done(ink)
                }
            }
            return
        }
        guard let node = library.stack(ofLayer: id)?.node(id), node.image != nil else { done(nil); return }
        library.readImageOriginal(id) { data in
            let ink = data.flatMap { PictureLayers.ink(original: $0) }
            DispatchQueue.main.async { [weak self] in
                if let ink = ink { self?.inkCache = (id, ink) }
                done(ink)
            }
        }
    }

    /// The open picture layer floats in the frame, to be moved, turned or
    /// scaled; Done (or a tap off it) puts it down there.
    private func beginLayerTransform(then ready: (() -> Void)? = nil) {
        // (The move tool's own drag floats it: that touch isn't drawing.)
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, !placing, !opening,
              presentedViewController == nil, !cv.isDrawing || cv.isDraggingLayer, !r.isRedrawing, !r.isPlacing,
              layerTransform == nil, layerPicturePending == nil,
              let node = openPictureLayer, let place = node.placement, let size = node.pictureSize else { return }
        let id = node.id
        readInk(id) { [weak self] ink in
            guard let self = self, let r = self.renderer, !self.placing, !r.isPlacing, self.layerTransform == nil,
                  r.latestDocument.id == id, let ink = ink else { return }
            // Project pixels to this canvas's.
            let k = self.canvasPerProjectPixel
            guard r.beginLayerPiece(ink, center: place.middle * k, size: size * place.scale * k,
                                    rotation: place.rotation) else { return }
            self.layerTransform = (id, ink, size)
            self.textSharpAt = 1
            self.startPlacing()
            // Its own picture comes out from under the piece.
            self.applyLayers()
            ready?()
        }
    }

    /// The scale of the floating text's picture, as last set (see
    /// resharpenTextInFrame): 1 as it floats up.
    private var textSharpAt: Float = 1

    /// Text scaled in the frame is set again at its new size once the drag
    /// or pinch ends, so it shows sharp (Done sets it there for good).
    private func resharpenTextInFrame() {
        guard let lt = layerTransform, let r = renderer, let t = currentStack?.node(lt.id)?.text,
              let pl = r.layerPiecePlacement else { return }
        // (The piece is in canvas pixels, the layer in project pixels.)
        let ck = canvasPerProjectPixel
        let k = pl.size.x / max(lt.size.x * ck, 1)
        guard k > 0, abs(k / textSharpAt - 1) > 0.05 else { return }
        textSharpAt = k
        let placed = TextLayers.placed(t, at: LayerPlacement(center: pl.center / ck, scale: k, rotation: pl.rotation))
        let id = lt.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ink = TextLayers.ink(placed)
            DispatchQueue.main.async {
                guard let self = self, let ink = ink, self.layerTransform?.id == id else { return }
                self.renderer?.resharpenLayerPiece(ink)
            }
        }
    }

    /// Done: the picture layer stays where it was left. Its picture is
    /// drawn again from what it keeps (in the background); the piece
    /// stays up until that is under the canvas.
    private func commitLayerTransform() {
        guard let lt = layerTransform, let r = renderer else { return }
        layerTransform = nil
        let isNew = newPictureLayer == lt.id
        newPictureLayer = nil
        guard let pl = r.layerPiecePlacement, var s = library.stack(ofLayer: lt.id),
              let node = s.node(lt.id) else {
            r.cancelPiece()
            applyLayers()
            return
        }
        // Where the piece was left (canvas pixels), as the layer keeps it
        // (project pixels: the canvas can be smaller, to fit this iPad).
        let ck = canvasPerProjectPixel
        let placement = LayerPlacement(center: pl.center / ck, scale: pl.size.x / (max(lt.size.x, 1) * ck),
                                       rotation: pl.rotation)
        layerPicturePending = lt.id
        pieceEnded()
        guard isNew || node.placement != placement else {
            layerPicturePending = nil
            applyLayers { [weak self] in self?.dropPendingLayerPiece() }
            return
        }
        let make: (Int, Int, CGFloat) -> LayerCoverage?
        if let t = node.text {
            // Text is set again at the size the frame left it.
            let placed = TextLayers.placed(t, at: placement)
            s.update(lt.id) { $0.text = placed }
            if inkCache?.id == lt.id { inkCache = nil }
            make = { w, h, k in TextLayers.ink(placed, width: w, height: h, scale: k) }
        } else {
            s.update(lt.id) { $0.placement = placement }
            let ink = lt.ink, size = lt.size
            make = { w, h, k in PictureLayers.ink(ink, size: size, at: placement, width: w, height: h, scale: k) }
        }
        s.modified = Date()
        library.writeStack(s)
        redrawLayerPicture(lt.id, make) { [weak self] _ in
            guard let self = self else { return }
            let waiting = self.layerPicturePending == lt.id
            if waiting { self.layerPicturePending = nil }
            self.applyLayers(thenThumbnail: true) { [weak self] in
                if waiting { self?.dropPendingLayerPiece() }
            }
        }
    }

    /// Draws a picture or text layer's ink in the background (only where
    /// it lies, which is quick) and gives it to the renderer, unless
    /// another has been started for the layer since (or the layer has
    /// gone); its picture file is written after. `make` gets the canvas's
    /// width, height and canvas pixels a project pixel. `done` runs on the
    /// main queue (true: kept).
    /// `on`: the size of the canvas, if not of the open one.
    private func redrawLayerPicture(_ id: UUID, on canvas: (width: Int, height: Int)? = nil,
                                    _ make: @escaping (Int, Int, CGFloat) -> LayerCoverage?,
                                    done: @escaping (Bool) -> Void) {
        guard let r = renderer, let s = library.stack(ofLayer: id) else { done(false); return }
        let run = (pictureRuns[id] ?? 0) + 1
        pictureRuns[id] = run
        let size = canvas ?? r.latestDocument.canvasSize
        let k = CGFloat(size.width) / CGFloat(max(s.width, 1))
        // Being written from here on, for what waits for the pictures.
        picturesWriting += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ink = make(size.width, size.height, k)
            DispatchQueue.main.async {
                guard let self = self, self.pictureRuns[id] == run, let ink = ink,
                      self.library.stack(ofLayer: id) != nil else {
                    self?.pictureWritten()
                    done(false)
                    return
                }
                let version = Date()
                self.renderer?.keepLayerInk(id, ink, version: version)
                self.writeLayerPicture(id, ink, version: version, width: size.width, height: size.height)
                done(true)
            }
        }
    }

    // MARK: - Text

    private func selectText() {
        setMode(move: false, cut: false, text: true)
        placeTray()
        updateToolPalette()
    }

    /// A tap with Text: on a text layer's text, that text is selected (its
    /// layer opened first): it floats in the frame, whose handles move,
    /// scale and turn it, and a second tap on it (a double tap) edits it.
    /// Elsewhere on the page, new text is set there.
    /// When a tap off a layer's frame last put it down (see placeTapped).
    private var layerDeselectedAt: CFTimeInterval = 0

    private func textTap(at viewPoint: CGPoint) {
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, !placing, !opening,
              presentedViewController == nil, !textEditor.isEditing, textEdit == nil,
              let s = currentStack else { return }
        // The same tap that just deselected a text (or picture) layer.
        guard CACurrentMediaTime() - layerDeselectedAt > 0.5 else { return }
        // In project pixels, where text sits.
        let c = r.canvasPoint(fromViewPoint: viewPoint, scale: cv.contentScaleFactor) / canvasPerProjectPixel
        if let id = textLayer(at: c, in: s) {
            if id == r.latestDocument.id {
                beginLayerTransform()
            } else {
                afterOpen = { [weak self] in self?.beginLayerTransform() }
                openDocument(id)
            }
            return
        }
        guard r.isInsideFrame(viewPoint: viewPoint, scale: cv.contentScaleFactor) else { return }
        newText(at: c)
    }

    /// The topmost shown text layer whose text's box holds `c` (canvas pixels).
    private func textLayer(at c: SIMD2<Float>, in s: LayerStack) -> UUID? {
        for id in s.layerIDs where s.isShown(id) {
            guard let t = s.node(id)?.text else { continue }
            let d = c - t.placement.middle
            let co = cos(-t.placement.rotation), si = sin(-t.placement.rotation)
            let q = SIMD2<Float>(co * d.x - si * d.y, si * d.x + co * d.y) / max(t.placement.scale, 0.001)
            let half = t.boxSize / 2 + SIMD2<Float>(repeating: t.size * 0.15)
            if abs(q.x) <= half.x && abs(q.y) <= half.y { return id }
        }
        return nil
    }

    /// The setting new text starts with: the one last used.
    private struct TextStyle: Codable {
        var font: String
        var points: Float
        var lineHeight: Float
        var alignment: Int
        var tracking: Float
    }
    private static let textStyleKey = "FloodfillTextStyle"

    private func saveTextStyle(_ t: TextLayer, dpi: Float) {
        let style = TextStyle(font: t.font, points: TextLayers.points(t.size, dpi: dpi), lineHeight: t.lineHeight,
                              alignment: t.alignment, tracking: t.tracking)
        if let data = try? JSONEncoder().encode(style) { UserDefaults.standard.set(data, forKey: Self.textStyleKey) }
    }

    /// New text at `c` (canvas pixels): typed in the open layer's group's
    /// color, its first line starting there (or centred on it, or ending
    /// there, as it aligns), upright on the screen however the page is
    /// turned. It becomes a layer of its own once Done.
    private func newText(at c: SIMD2<Float>) {
        guard let r = renderer, let s = currentStack else { return }
        let style = UserDefaults.standard.data(forKey: Self.textStyleKey)
            .flatMap { try? JSONDecoder().decode(TextStyle.self, from: $0) }
            ?? TextStyle(font: TextLayers.defaultFont, points: 48, lineHeight: 1.2, alignment: 0, tracking: 0)
        let up = PageTurn.upright(r.viewTurn)
        var t = TextLayer(text: "", font: style.font, size: TextLayers.pixels(points: style.points, dpi: s.resolution),
                          lineHeight: style.lineHeight, alignment: style.alignment, tracking: style.tracking,
                          placement: LayerPlacement(center: c, scale: 1, rotation: up))
        let box = TextLayers.measure(t)
        t.box = [box.x, box.y]
        let ax: Float = t.alignment == 1 ? 0 : t.alignment == 2 ? -1 : 1
        let line = t.size * t.lineHeight
        let middle = c + PageTurn.rotated(SIMD2<Float>(ax * box.x / 2, box.y / 2 - line / 2), by: up)
        t.placement = LayerPlacement(center: middle, scale: 1, rotation: up)
        textEdit = (nil, nil)
        textEditor.page = SIMD2<Float>(Float(s.width), Float(s.height))
        // (From the planning layer it goes to the top group, in its color.)
        let open = r.latestDocument.id
        let home = s.isPlanning(open) ? s.groups.first?.id ?? open : open
        textEditor.begin(t, color: groupColor(of: home, in: s))
    }

    private func groupColor(of id: UUID, in s: LayerStack) -> UIColor {
        let c = s.inkColor(of: id)
        return UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }

    /// Sets the open text layer's text again where it sits; its picture
    /// stays out from under the canvas meanwhile.
    private func editText(_ id: UUID) {
        guard let r = renderer, r.latestDocument.id == id, !placing, !textEditor.isEditing, textEdit == nil,
              let s = currentStack, let t = s.node(id)?.text else { return }
        textEdit = (id, t)
        textHidden = id
        applyLayers()
        textEditor.page = SIMD2<Float>(Float(s.width), Float(s.height))
        textEditor.begin(t, color: groupColor(of: id, in: s))
    }

    /// Edit Text in the frame: the text layer is put down where it was
    /// left, then its text is set.
    private func editTextFromFrame() {
        guard let lt = layerTransform else { return }
        finishPlacing(apply: true)
        if let r = renderer, r.pieceIsLayer {
            layerPicturePending = nil
            r.cancelPiece()
        }
        editText(lt.id)
    }

    /// A text layer's name from its text: its first line.
    private static func textLayerName(_ text: String) -> String {
        let line = text.split(whereSeparator: { $0.isNewline }).first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        guard !line.isEmpty else { return "Text" }
        return line.count > 28 ? String(line.prefix(28)) + "…" : line
    }

    /// Done: new text becomes a layer of its own over the open one (in its
    /// group); edited text is set again; text left empty goes (with its
    /// layer). The text stays on screen until its picture is under it.
    private func finishText(_ t: TextLayer) {
        guard let edit = textEdit, let r = renderer, let s = currentStack else {
            textEdit = nil
            textHidden = nil
            textEditor.end()
            return
        }
        textEdit = nil
        saveTextStyle(t, dpi: s.resolution)
        let empty = t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let id = edit.id {
            if empty {
                textHidden = nil
                textEditor.end()
                deleteLayerRow(id, of: s)
                return
            }
            guard t != edit.was, var changed = library.stack(ofLayer: id), changed.node(id) != nil else {
                showText(id)
                return
            }
            changed.update(id) { n in
                n.text = t
                if n.name == Self.textLayerName(edit.was?.text ?? "") { n.name = Self.textLayerName(t.text) }
            }
            changed.modified = Date()
            library.writeStack(changed)
            if inkCache?.id == id { inkCache = nil }
            refreshLayersButton()
            drawText(id, t)
            return
        }
        guard !empty, !opening else {
            textEditor.end()
            return
        }
        // A layer of its own over the open one, which is kept as ink to
        // show under it at once.
        autosave(force: true, leaving: true)
        let open = r.latestDocument
        let size = open.size, scale = open.scale
        keepOpenLayerInk()
        let below = s.slot(of: open.id) ?? LayerSlot(folder: s.groups.first?.id, index: 0)
        let doc = r.newDocument(scale: scale, name: Self.textLayerName(t.text), size: size)
        library.addTextLayer(doc, text: t, to: s.id, at: below)
        savedAt[doc.id] = doc.modified
        textHidden = doc.id
        afterLoad()
        drawText(doc.id, t)
    }

    private func drawText(_ id: UUID, _ t: TextLayer) {
        redrawLayerPicture(id, { w, h, k in TextLayers.ink(t, width: w, height: h, scale: k) }) { [weak self] _ in
            self?.showText(id)
        }
    }

    /// The text layer's picture shows under the canvas again; the text
    /// set over it goes once it does.
    private func showText(_ id: UUID) {
        // (Unless its text is being set again already.)
        if textHidden == id, textEdit?.id != id { textHidden = nil }
        applyLayers(thenThumbnail: true) { [weak self] in
            guard let self = self, !self.textEditor.isEditing, self.textHidden == nil else { return }
            self.textEditor.end()
            self.showTextFrame()
        }
    }

    /// Cancel: new text goes; edited text stays as it was.
    private func cancelText() {
        let edit = textEdit
        textEdit = nil
        textEditor.end()
        if let id = edit?.id, textHidden == id {
            textHidden = nil
            applyLayers()
        }
    }

    /// Text Options for the text being set, in a popover from `source`.
    private func showTextOptions(from source: UIView) {
        guard presentedViewController == nil, let t = textEditor.text, let s = currentStack else { return }
        let options = TextOptionsViewController(text: t, dpi: s.resolution, units: s.printUnits,
                                                page: SIMD2<Float>(Float(s.width), Float(s.height)))
        options.onChange = { [weak self] t in self?.textEditor.apply(t) }
        let nav = UINavigationController(rootViewController: options)
        nav.modalPresentationStyle = .popover
        nav.preferredContentSize = CGSize(width: 360, height: 470)
        nav.popoverPresentationController?.sourceView = source
        nav.popoverPresentationController?.sourceRect = source.bounds
        present(nav, animated: true)
    }

    /// Import Font…: font files into the app's font library.
    private func askImportFont() {
        guard presentedViewController == nil else { return }
        fontImporter.present(from: self) { [weak self] added, failed in
            self?.reportFonts(added: added, failed: failed)
        }
    }

    /// Says which fonts came in (by family) and which files could not be read.
    private func reportFonts(added: [String], failed: [String]) {
        let families = Array(Set(added.compactMap { UIFont(name: $0, size: 12)?.familyName })).sorted()
        if !failed.isEmpty {
            showMessage("Can't Import Font", "\(failed.joined(separator: ", ")) could not be read as a font.")
        } else if !families.isEmpty {
            showMessage("Font Added", "\(families.joined(separator: ", ")) can be chosen in Text Options, in every project.")
        }
    }

    /// The picture layer's piece goes once its picture shows under the
    /// canvas (unless another has floated since).
    private func dropPendingLayerPiece() {
        guard let r = renderer, r.pieceIsLayer, layerTransform == nil, !placing else { return }
        r.cancelPiece()
    }

    /// Cancel: the picture layer stays where it was (one just brought in
    /// goes again).
    private func cancelLayerTransform() {
        guard let lt = layerTransform else { return }
        layerTransform = nil
        if newPictureLayer == lt.id {
            newPictureLayer = nil
            renderer?.cancelPiece()
            if let s = currentStack { deleteLayerRow(lt.id, of: s) }
            return
        }
        pieceEnded()
        applyLayers { [weak self] in
            guard let r = self?.renderer, r.pieceIsLayer, self?.layerTransform == nil else { return }
            r.cancelPiece()
        }
    }

    private func startPlacing() {
        guard let r = renderer, r.isPlacing, r.pieceIsReady else { return }
        // (The piece's tools come up where the tone tray is.)
        endTone(apply: true)
        placing = true
        updateCanvasGestures()
        guideOverlay.closePanel()
        pieceOverlay.reset()
        let text = layerTransform.flatMap { currentStack?.node($0.id)?.isTextLayer } ?? false
        pieceOverlay.update(cut: r.pieceIsCut, copied: r.pieceIsCopied, tearing: false, guide: r.pieceIsGuide,
                            layer: r.pieceIsLayer, text: r.pieceIsLayer && text)
        pieceOverlay.isHidden = false
        pieceOverlay.refresh()
    }

    /// The canvas's finger gestures: none while a piece floats (its frame
    /// takes the touches), and no pan or turn while the ruler shows.
    private func updateCanvasGestures() {
        // While the crop box is up, its own touches move it: the canvas's
        // gestures would see them too (the box is over the canvas, inside it).
        let free = !placing && cropOverlay == nil
        for g in canvasGestures {
            g.isEnabled = free && !(rulerOverlay.isShown && zoomGestures.contains(where: { $0 === g }))
        }
        rulerOverlay.gesturesAllowed = free
        referenceOverlay.allowsTouches = free
    }

    /// Copy: the cut marks go back and a copy floats in the frame.
    private func copyPiece() {
        guard let r = renderer, placing, !r.isTearing else { return }
        r.copyPiece()
        pieceOverlay.update(cut: r.pieceIsCut, copied: r.pieceIsCopied, tearing: false, guide: r.pieceIsGuide)
    }

    /// Cut: a picture of the cut marks as they float (torn and recolored,
    /// without their copies) goes on the clipboard, where Paste Image
    /// finds it, and the marks come off the page (one step Undo takes
    /// back; after Copy, the copy goes and the original stays).
    private func cutPiece() {
        guard let r = renderer, placing, !r.isTearing, r.pieceIsCut, !r.pieceIsGuide else { return }
        pieceOverlay.isUserInteractionEnabled = false
        r.cutPiece { [weak self] picture in
            guard let self = self else { return }
            self.pieceOverlay.isUserInteractionEnabled = true
            guard let picture = picture else {
                self.showMessage("Can't Cut", "A picture of these marks could not be made.")
                return
            }
            UIPasteboard.general.image = UIImage(cgImage: picture)
            self.pieceEnded()
        }
    }

    /// Tear: the handles go and the Pencil (or a finger) tears the piece;
    /// Finish Tearing brings them back, the piece torn.
    private func toggleTearing() {
        guard let r = renderer, placing else { return }
        if r.isTearing { r.endTearing() } else { r.beginTearing() }
        pieceOverlay.update(cut: r.pieceIsCut, copied: r.pieceIsCopied, tearing: r.isTearing, guide: r.pieceIsGuide)
    }

    /// Remove: the cut marks come off the page (after Copy, the copy goes).
    /// For the guide taken up to be moved, Delete Guide, once confirmed.
    private func removePiece() {
        guard let r = renderer, placing else { return }
        if r.pieceIsGuide {
            let alert = UIAlertController(title: "Delete Guide?", message: Self.deleteGuideMessage,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
                guard let self = self, let r = self.renderer, self.placing, r.pieceIsGuide else { return }
                r.cancelPiece()
                self.pieceEnded()
            })
            present(alert, animated: true)
            return
        }
        r.removePiece()
        pieceEnded()
    }

    private static let deleteGuideMessage =
        "The guide goes without being placed on the drawing. Marks made into it stay off the page (Undo brings them back)."

    /// Delete Guide (the guide's menu), once confirmed: the guide goes and
    /// nothing is placed.
    private func deleteGuide() {
        guard let r = renderer, r.hasGuide else { return }
        let alert = UIAlertController(title: "Delete Guide?", message: Self.deleteGuideMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.renderer?.dropGuide()
        })
        present(alert, animated: true)
    }

    /// Flip Horizontal or Flip Vertical: the floating piece is flipped as
    /// it is seen, about its frame's middle.
    private func flipPiece(vertical: Bool) {
        guard let r = renderer, placing, !r.isTearing else { return }
        r.flipPiece(vertical: vertical)
        pieceOverlay.refresh()
    }

    /// Invert Selection: what was selected is put down where it is, and the
    /// rest of the layer is selected instead (an outline round the page
    /// with the shape cut out of it, joined by a seam that has no width).
    /// Selecting nothing leaves an empty selection, to fill.
    private func invertSelection() {
        guard let r = renderer, placing, !r.isTearing, !r.pieceIsEmpty, let outline = r.pieceOutline(),
              outline.count >= 3 else { return }
        let page = SIMD2<Float>(Float(r.canvasWidth), Float(r.canvasHeight))
        let inverted = Self.inverted(outline, page: page)
        finishPlacing(apply: true)
        r.beginLift(canvasOutline: inverted, keepsEmpty: true) { [weak self] found in
            guard let self = self, found, !self.placing else { return }
            self.startPlacing()
        }
    }

    /// The outline of everything on a page (canvas pixels) but what
    /// `outline` closes round, for a fill with the nonzero rule: a frame a
    /// little past the page and the outline, run the other way round, joined
    /// to it from the frame's corner and back. The inverse of an outline
    /// made this way is the outline inside it. Where a lasso crosses
    /// itself, a part it runs round the other way stays selected.
    static func inverted(_ outline: [SIMD2<Float>], page: SIMD2<Float>) -> [SIMD2<Float>] {
        if let inner = keyholeInside(outline, page: page) { return inner }
        var pts: [SIMD2<Float>] = []
        for q in outline where pts.last.map({ simd_distance($0, q) > 1e-3 }) ?? true { pts.append(q) }
        if pts.count > 1, let a = pts.first, let b = pts.last, simd_distance(a, b) <= 1e-3 { pts.removeLast() }
        guard pts.count >= 3 else { return outline }
        var lo = SIMD2<Float>(0, 0), hi = page
        for q in pts {
            lo = pointwiseMin(lo, q)
            hi = pointwiseMax(hi, q)
        }
        lo -= SIMD2<Float>(2, 2)
        hi += SIMD2<Float>(2, 2)
        // The frame runs with positive area (a.x * b.y - b.x * a.y summed);
        // the shape inside, negative.
        var area: Float = 0
        for i in pts.indices {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            area += a.x * b.y - b.x * a.y
        }
        if area > 0 { pts.reverse() }
        let corner = lo
        let start = pts.indices.min { simd_distance_squared(pts[$0], corner) < simd_distance_squared(pts[$1], corner) } ?? 0
        let ring = Array(pts[start...] + pts[..<start])
        return [corner, SIMD2(hi.x, lo.y), hi, SIMD2(lo.x, hi.y), corner] + ring + [ring[0]]
    }

    /// The shape inside an outline `inverted` made (its frame still square
    /// to the page and round all of it), run its own way round again; nil
    /// for any other.
    private static func keyholeInside(_ o: [SIMD2<Float>], page: SIMD2<Float>) -> [SIMD2<Float>]? {
        guard o.count >= 9 else { return nil }
        func same(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool { simd_distance(a, b) < 0.01 }
        let lo = o[0], hi = o[2]
        guard same(o[4], lo), same(o[1], SIMD2(hi.x, lo.y)), same(o[3], SIMD2(lo.x, hi.y)),
              lo.x <= 0, lo.y <= 0, hi.x >= page.x, hi.y >= page.y, same(o[5], o[o.count - 1]) else { return nil }
        return Array(o[5..<(o.count - 1)].reversed())
    }

    /// Copy to New Layer or Cut to New Layer: the selected marks as they
    /// float (torn and recolored, without their copies) go onto a new
    /// layer just above this one, where they lie, as a placed picture.
    /// Copy leaves them here as they were; Cut takes them off this layer
    /// (one step Undo takes back here). The new layer opens.
    private func pieceToNewLayer(cut: Bool) {
        guard let r = renderer, placing, !r.isTearing, r.pieceIsCut, !r.pieceIsGuide, !r.pieceIsEmpty, !opening,
              currentStack != nil else { return }
        pieceOverlay.isUserInteractionEnabled = false
        r.pieceForNewLayer(cut: cut) { [weak self] made in
            guard let self = self else { return }
            self.pieceOverlay.isUserInteractionEnabled = true
            guard let made = made else {
                self.showMessage(cut ? "Can't Cut to New Layer" : "Can't Copy to New Layer",
                                 "A picture of these marks could not be made.")
                return
            }
            self.pieceEnded()
            self.addLayerAboveOpen(holding: made)
        }
    }

    /// A new drawing layer just above the open one (in its group), holding
    /// a picture placed where `made` says, opened.
    private func addLayerAboveOpen(holding made: (image: PlacedImage, at: Placement)) {
        guard let r = renderer, !opening, currentStack != nil else { return }
        autosave(force: true, leaving: true)
        let open = r.latestDocument
        keepOpenLayerInk()
        guard let stack = currentStack else { return }
        let name = Self.unusedName("Layer", in: stack)
        let doc = r.newDocument(scale: open.scale, name: name, size: open.size) { doc in
            doc.recordImage(made.image, at: made.at, time: 0)
        }
        let slot = stack.slot(of: open.id) ?? LayerSlot(folder: stack.groups.first?.id, index: 0)
        library.addLayer(doc, to: stack.id, at: slot)
        // Cut from a layer with levels or a threshold, it looks as it
        // did there.
        if let tone = stack.node(open.id)?.tone, var s = library.stack(stack.id) {
            s.update(doc.id) { $0.tone = tone }
            library.writeStack(s)
        }
        savedAt[doc.id] = doc.modified
        afterLoad()
    }

    // MARK: Crop

    private var cropOverlay: CropOverlayView?


    /// The page in the canvas view's points, as it is shown now.
    private func pageOnScreen() -> CGRect? {
        guard let r = renderer, let cv = canvasView else { return nil }
        let scale = cv.contentScaleFactor
        let c = r.latestDocument.canvasSize
        let a = r.viewPoint(fromCanvasPoint: SIMD2<Float>(0, 0), scale: scale)
        let b = r.viewPoint(fromCanvasPoint: SIMD2<Float>(Float(c.width), Float(c.height)), scale: scale)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Crop (the print size tapped): the whole page fitted and square to
    /// the screen, with a box over it to cut the project to.
    private func startCrop() {
        guard let r = renderer, let cv = canvasView, cropOverlay == nil, editsEnabled, canvasShowing, !opening,
              presentedViewController == nil, !r.isRedrawing, !r.hasPendingLoad, !cv.isDrawing,
              let s = currentStack else { return }
        if textEditor.isEditing { textEditor.done() }
        finishPlacing(apply: true)
        r.viewTurn = 0
        r.resetView()
        guard let page = pageOnScreen(), page.width > 1, page.height > 1 else { return }
        let overlay = CropOverlayView(frame: cv.bounds, page: page,
                                      pixels: CGSize(width: CGFloat(s.width), height: CGFloat(s.height)))
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let dpi = s.resolution, units = s.printUnits
        overlay.describe = { w, h in PrintSize.describe(width: w, height: h, dpi: dpi, units: units) }
        overlay.pageNow = { [weak self] in self?.pageOnScreen() }
        overlay.onCancel = { [weak self] in self?.endCrop() }
        overlay.onCrop = { [weak self] crop in self?.confirmCrop(crop) }
        overlay.onNew = { [weak self] crop in self?.cropProject(crop, asCopy: true) }
        overlay.onEditSize = { [weak self, weak overlay] crop, at in
            guard let self = self, let overlay = overlay, self.presentedViewController == nil else { return }
            let sheet = CropSizeViewController(width: crop.width, height: crop.height, pageWidth: s.width,
                                               pageHeight: s.height, dpi: dpi, units: units)
            sheet.onSet = { [weak overlay] w, h in overlay?.setSize(width: w, height: h) }
            sheet.modalPresentationStyle = .popover
            sheet.popoverPresentationController?.sourceView = overlay
            sheet.popoverPresentationController?.sourceRect = at
            sheet.popoverPresentationController?.permittedArrowDirections = [.up, .down]
            self.present(sheet, animated: true)
        }
        cv.addSubview(overlay)
        cropOverlay = overlay
        updateCanvasGestures()
        editsEnabled = false
        for b in editButtons { b.isEnabled = false }
    }

    private func endCrop() {
        guard let overlay = cropOverlay else { return }
        overlay.removeFromSuperview()
        cropOverlay = nil
        updateCanvasGestures()
        editsEnabled = true
        for b in editButtons { b.isEnabled = true }
        // Back from the whole page the box was drawn on to the size Zoom
        // chose, turned as the project was left (see saveTurn).
        if let r = renderer, let cv = canvasView {
            r.viewTurn = Float((currentStack?.quarterTurns ?? 0) % 4) * .pi / 2
            r.show(r.viewSize, scale: cv.contentScaleFactor)
            updateViewControls()
        }
    }

    /// Crop, in place: asked first, as it can't be undone.
    private func confirmCrop(_ crop: DocumentLibrary.PageCrop) {
        guard let s = currentStack else { return }
        if crop.x == 0 && crop.y == 0 && crop.width == s.width && crop.height == s.height { endCrop(); return }
        let size = PrintSize.describe(width: crop.width, height: crop.height, dpi: s.resolution, units: s.printUnits)
        let alert = UIAlertController(title: "Crop to \(size)?",
                                      message: "Every layer is cut to the box. This can't be undone; New Copy makes a "
                                        + "cropped copy and keeps this project as it is.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Crop", style: .destructive) { [weak self] _ in
            self?.cropProject(crop, asCopy: false)
        })
        present(alert, animated: true)
    }

    /// Cuts the project (or, `asCopy`, a copy of it, which then opens) to
    /// `crop`, project pixels. Everything is written first; the guide held
    /// over the canvas is released onto the page.
    private func cropProject(_ crop: DocumentLibrary.PageCrop, asCopy: Bool) {
        endCrop()
        guard let r = renderer, !opening, let s = currentStack else { return }
        finishPlacing(apply: true)
        // (They move with the page; the steps to undo hold where they were.)
        showReferences(false)
        r.releaseGuide()
        autosave(force: true)
        let project = s.id, open = r.latestDocument.id
        let name = (library.entry(project)?.name ?? "Project") + " (Cropped)"
        // Nothing else is written or opened meanwhile.
        opening = true
        showBusy(0, "Cropping")
        let failed = { [weak self] in
            guard let self = self else { return }
            self.opening = false
            self.showBusy(nil, "")
            self.showMessage("Can't Crop", "A layer of this project could not be read.")
        }
        // (And the pictures of layers moved are made, for their files are
        // cut.)
        let crops = { [weak self] in
            guard let self = self else { return }
            guard asCopy else {
                self.library.cropProject(project, to: crop) { [weak self] ok in
                    guard let self = self else { return }
                    guard ok else { failed(); return }
                    self.reopenCropped(open)
                }
                return
            }
            self.library.duplicateProject(project, name: name) { [weak self] copy in
                guard let self = self, let copy = copy else { failed(); return }
                self.library.cropProject(copy, to: crop) { [weak self] ok in
                    guard let self = self else { return }
                    guard ok else { failed(); return }
                    self.opening = false
                    self.showBusy(nil, "")
                    self.afterOpen = { [weak self] in self?.applyLayers(thenThumbnail: true) }
                    self.openDocument(copy)
                }
            }
        }
        whenCanvasSaved { [weak self] in self?.whenPicturesWritten(crops) }
    }

    /// The layer that was open, read again from its cropped drawing. What
    /// the canvas holds is of the page before the crop: it is not written,
    /// and no layer's ink kept from before is used.
    private func reopenCropped(_ id: UUID) {
        guard let r = renderer else { return }
        savedAt[id] = .distantFuture
        canvasSavedAt[id] = r.document.modified
        canvasSavedWet.remove(id)
        r.forgetLayerInks(keeping: [])
        inkCache = nil
        afterOpen = { [weak self] in self?.applyLayers(thenThumbnail: true) }
        showBusy(0, "Opening")
        readAndOpen(id)
    }

    // MARK: The guide kept while away

    /// The drawing a guide was last kept beside (see appWillPause).
    private var keptGuideOf: UUID?

    /// The guide is written beside its drawing while the app is away, so
    /// marks made into it are not lost if the app is ended there.
    private func keepGuide() {
        dropKeptGuide()
        guard let r = renderer, let kept = r.keptGuide(), let data = try? PropertyListEncoder().encode(kept) else { return }
        let id = r.document.id
        guard library.contains(id) else { return }
        keptGuideOf = id
        library.writeKeptGuide(data, for: id)
    }

    private func dropKeptGuide() {
        guard let id = keptGuideOf else { return }
        keptGuideOf = nil
        library.writeKeptGuide(nil, for: id)
    }

    /// A guide kept beside the drawing just opened (the app was ended
    /// while away) is held over it again.
    private func restoreKeptGuide() {
        guard let r = renderer else { return }
        let id = r.latestDocument.id
        guard let data = library.keptGuide(for: id),
              let kept = try? PropertyListDecoder().decode(Renderer.KeptGuide.self, from: data) else { return }
        library.writeKeptGuide(nil, for: id)
        r.restoreGuide(kept)
    }

    /// Place, or for the guide taken up to be moved, Release Guide.
    private func placeTapped() {
        guard let r = renderer, placing, !r.isTearing else { return }
        // A tap off a picture or text layer's frame only deselects it: with
        // the Text tool, the next tap sets new text, not this one.
        if layerTransform != nil { layerDeselectedAt = CACurrentMediaTime() }
        if r.pieceIsGuide {
            r.releaseFloatingGuide()
            pieceEnded()
        } else {
            finishPlacing(apply: true)
        }
    }

    /// Places the floating piece (`apply`) or drops it. The guide, taken up
    /// to be moved, is held as the guide again either way.
    private func finishPlacing(apply: Bool) {
        // Levels or a threshold being set are Done too.
        endTone(apply: apply)
        // Text being set is Done first.
        if textEditor.isEditing { textEditor.done() }
        if layerTransform != nil {
            if apply { commitLayerTransform() } else { cancelLayerTransform() }
            return
        }
        // A picture layer's piece still up while its picture is drawn: it
        // goes now (the picture follows). It is never placed on a canvas.
        if let r = renderer, r.pieceIsLayer {
            layerPicturePending = nil
            r.cancelPiece()
        }
        if let r = renderer, r.isPlacing {
            if r.pieceIsGuide {
                r.makeGuide { _ in }
            } else if apply {
                r.commitPiece()
            } else {
                r.cancelPiece()
            }
        }
        pieceEnded()
    }

    /// Create Guide (Done, for the guide taken up to be moved): the floating
    /// piece becomes the guide. Cut marks go back and a picture of them is
    /// made first, so the frame waits for it.
    private func createGuide() {
        guard let r = renderer, placing, !r.isTearing else { return }
        pieceOverlay.isUserInteractionEnabled = false
        r.makeGuide { [weak self] made in
            guard let self = self else { return }
            self.pieceOverlay.isUserInteractionEnabled = true
            if made {
                self.pieceEnded()
                self.guideOverlay.refresh()
            } else if self.renderer?.isPlacing == true {
                self.showMessage("Can't Make Guide", "These marks could not be made into a guide.")
            } else {
                self.pieceEnded()
            }
        }
    }

    /// Edit Guide: the guide floats in the frame again, to be moved, turned,
    /// scaled or torn.
    private func editGuide() {
        guard let r = renderer, let cv = canvasView, editsEnabled, canvasShowing, presentedViewController == nil,
              !cv.isDrawing, !r.isRedrawing else { return }
        finishPlacing(apply: true)
        guard r.editGuide() else { return }
        startPlacing()
    }

    /// The piece is down (or dropped): the frame goes and the canvas's
    /// gestures come back.
    private func pieceEnded() {
        // The renderer dropped a picture layer's piece itself (Undo past
        // its first move): the layer stays where it was, or, just brought
        // in, goes again.
        if let lt = layerTransform, renderer?.pieceIsLayer != true {
            layerTransform = nil
            if newPictureLayer == lt.id {
                newPictureLayer = nil
                if let s = currentStack { deleteLayerRow(lt.id, of: s) }
            } else {
                applyLayers()
            }
        }
        guard placing else { return }
        placing = false
        updateCanvasGestures()
        pieceOverlay.update(cut: false, copied: false, tearing: false)
        pieceOverlay.isHidden = true
        pieceOverlay.isUserInteractionEnabled = true
    }

    /// The canvas is on screen (the grid of drawings is not over it).
    private var canvasShowing: Bool { browser.map { $0.view.isHidden } ?? true }

    /// The image as its pixels stand upright, at most 4096 pixels across
    /// (the renderer scales it down further to suit the canvas).
    private static func uprightImage(_ image: UIImage) -> CGImage? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        guard w >= 1, h >= 1 else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let k = min(1, 4096 / max(w, h))
        let size = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    override var canBecomeFirstResponder: Bool { true }

    // Shift on a hardware keyboard, kept for turning in 45° steps
    // (TurnSnap), for any touch whose event doesn't carry it.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        noteShift(presses, event: event, down: true)
        super.pressesBegan(presses, with: event)
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        noteShift(presses, event: event, down: true)
        super.pressesChanged(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        noteShift(presses, event: event, down: false)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        noteShift(presses, event: event, down: false)
        super.pressesCancelled(presses, with: event)
    }

    private func noteShift(_ presses: Set<UIPress>, event: UIPressesEvent?, down: Bool) {
        if let e = event { TurnSnap.shiftHeld = e.modifierFlags.contains(.shift) }
        for p in presses {
            guard let code = p.key?.keyCode else { continue }
            if code == .keyboardLeftShift || code == .keyboardRightShift { TurnSnap.shiftHeld = down }
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) {
            return editsEnabled && canvasShowing && UIPasteboard.general.hasImages
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        placeImage()
    }

    override var keyCommands: [UIKeyCommand]? {
        // Command-Z undoes and Command-Shift-Z redoes, on the canvas and
        // while a piece floats.
        let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoKey))
        undo.discoverabilityTitle = "Undo"
        let redo = UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoKey))
        redo.discoverabilityTitle = "Redo"
        guard placing else {
            guard canvasShowing, presentedViewController == nil else { return super.keyCommands }
            guard toneTray != nil else {
                guard referenceOverlay.selected != nil else { return (super.keyCommands ?? []) + [undo, redo] }
                // A reference image picked: Delete takes it away.
                let remove = UIKeyCommand(input: "\u{8}", modifierFlags: [], action: #selector(removeReferenceKey))
                remove.discoverabilityTitle = "Delete Reference Image"
                return (super.keyCommands ?? []) + [undo, redo, remove]
            }
            let done = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(placeKey))
            done.discoverabilityTitle = "Done"
            let cancel = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelKey))
            cancel.discoverabilityTitle = "Cancel"
            return (super.keyCommands ?? []) + [done, cancel, undo, redo]
        }
        let place = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(placeKey))
        place.discoverabilityTitle = "Place"
        let cancel = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelKey))
        cancel.discoverabilityTitle = "Cancel"
        guard renderer?.pieceIsCut == true else { return [place, cancel, undo, redo] }
        // Cut marks: Delete removes them, Command-D copies them.
        let remove = UIKeyCommand(input: "\u{8}", modifierFlags: [], action: #selector(removeKey))
        remove.discoverabilityTitle = "Remove"
        let copy = UIKeyCommand(input: "d", modifierFlags: .command, action: #selector(copyKey))
        copy.discoverabilityTitle = "Copy"
        let cut = UIKeyCommand(input: "x", modifierFlags: .command, action: #selector(cutKey))
        cut.discoverabilityTitle = "Cut"
        return [place, cancel, undo, redo, copy, cut, remove]
    }

    @objc private func undoKey() {
        guard placing || (editsEnabled && canvasView?.isDrawing != true) else { return }
        undoTapped()
    }
    @objc private func redoKey() {
        guard placing || (editsEnabled && canvasView?.isDrawing != true) else { return }
        redoTapped()
    }

    @objc private func placeKey() { finishPlacing(apply: true) }
    @objc private func cancelKey() { finishPlacing(apply: false) }
    @objc private func removeKey() { removePiece() }
    @objc private func removeReferenceKey() {
        if let id = referenceOverlay.selected { referenceOverlay.remove(id) }
    }
    @objc private func copyKey() { copyPiece() }
    @objc private func cutKey() { cutPiece() }

    private func pushTool() {
        guard let p = prefs[currentTool] else { return }
        // The ink brush's one setting, Ink, sets its load, water and hairs.
        let ink = currentTool == .ink
        var t = ToolState(kind: currentTool, radius: p.radius, load: ink ? InkAmount.load(p.load) : p.load,
                          water: ink ? InkAmount.water(p.load) : p.water,
                          presence: ink ? InkAmount.presence(p.load) : p.presence, paintDensity: p.paintDensity,
                          color: Self.linear(p.color),
                          soluble: currentTool == .pencil && p.soluble,
                          erase: erasing,
                          hardness: currentTool == .pencil ? p.hardness : nil,
                          chisel: currentTool == .marker && p.chisel, invert: erasing)
        if currentTool == .imported { t.tip = currentImportedTip }
        renderer?.tool = t
        keepActiveBrush()
        // The tool's picture follows its size and color.
        refreshToolArt()
    }

    /// UIColor (any color space) -> linear sRGB, clamped to the sRGB gamut.
    private static func linear(_ c: UIColor) -> SIMD3<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ x: CGFloat) -> Float {
            let v = Float(min(max(x, 0), 1))
            return v <= 0.04045 ? v / 12.92 : Float(pow(Double((v + 0.055) / 1.055), 2.4))
        }
        return SIMD3<Float>(lin(r), lin(g), lin(b))
    }

    // MARK: - Actions

    /// The brush palette fills the current tool's button.
    private func updateToolPalette() {
        let buttons: [(ToolKind?, UIButton)] = paletteButtons.map { ($0.key, $0.value) } +
            [(nil, moveButton), (nil, cutButton), (nil, stampButton), (nil, textButton), (nil, guidesButton),
             (nil, referencesButton)]
        rulerButton.accessibilityTraits = rulerOverlay.isShown ? [.button, .selected] : .button
        for (kind, b) in buttons {
            let on = b === moveButton ? moveMode : b === guidesButton ? !pageRulers.isHidden
                : b === referencesButton ? referenceOverlay.isShown
                : b === cutButton ? cutMode : b === stampButton ? stampMode
                : b === textButton ? textMode
                : (brushActive && activeInHand == nil && kind == currentTool)
            b.accessibilityTraits = on ? [.button, .selected] : .button
            if b === moveButton || b === guidesButton || b === referencesButton {
                // Move, Guides and References have no picture: an icon on a blue fill,
                // rounded by its mask (SidebarButton).
                var config = b.configuration
                config?.background.backgroundColor = .clear
                config?.baseForegroundColor = on ? UIColor.white : UIColor.label
                b.configuration = config
                b.backgroundColor = on ? UIColor.tintColor : UIColor.clear
            }
            if let kind {
                // The selected tool's picture turns round while its other
                // end is in use (see refreshToolArt).
                let reversed = erasing && activeInHand == nil && kind == currentTool
                b.accessibilityLabel = reversed ? Self.eraseName(kind) : Self.toolNames[kind]
                b.largeContentTitle = b.accessibilityLabel
            }
        }
        for (id, b) in importedButtons {
            let on = brushActive && activeInHand == nil && currentTool == .imported && currentImportedTip?.id == id
            let name = ImportedBrushes.shared.tip(id)?.name ?? "Imported brush"
            b.accessibilityTraits = on ? [.button, .selected] : .button
            b.accessibilityLabel = on && erasing ? "\(name), inverted to erase" : name
            b.largeContentTitle = b.accessibilityLabel
        }
        refreshToolArt()
    }

    /// The double tap on the Pencil: inverts the current brush, so the same
    /// brush with the same settings erases, and back. Taps in the move tool
    /// (or any mode that isn't a brush) are ignored, as is the double tap
    /// when the system setting says to ignore it.
    fileprivate func pencilDoubleTapped() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPencilTap > 0.2 else { return }   // one tap, reported twice
        lastPencilTap = now
        guard UIPencilInteraction.preferredTapAction != .ignore,
              brushActive else { return }
        erasing.toggle()
        updateToolPalette()
        pushTool()
    }

    @objc private func sizeChanged() {
        guard var p = prefs[currentTool] else { return }
        if currentTool == .imported, let e = currentImportedTip.flatMap({ ImportedBrushes.shared.entry($0.id) }) {
            p.radius = BrushTip.diameter(slider: sizeScrub.value, settings: e.settings) / 2
            // A dual brush's second brush has a size slider of its own.
            if let s = e.second {
                currentImportedTip?.second?.sizeScale = BrushTip.secondScale(slider: sizeScrub.value, first: e.settings,
                                                                             second: s.settings)
            }
        } else {
            p.radius = BrushSize.radius(ofIndex: BrushSize.index(ofValue: sizeScrub.value), currentTool)
        }
        prefs[currentTool] = p
        pushTool()
    }

    @objc private func loadChanged() {
        guard var p = prefs[currentTool] else { return }
        if currentTool == .imported, let e = currentImportedTip.flatMap({ ImportedBrushes.shared.entry($0.id) }) {
            p.load = BrushTip.opacityLoad(slider: loadScrub.value, settings: e.settings)
        } else {
            // The marker's scrub is its Age.
            p.load = currentTool == .marker ? 1 - loadScrub.value : loadScrub.value
        }
        prefs[currentTool] = p
        pushTool()
    }

    /// The Size control: the six sizes, or for an imported brush
    /// Procreate's slider, 1% to 100% of the way from the brush's smallest
    /// size to its largest.
    private func configureSizeScrub(for kind: ToolKind) {
        if kind == .imported {
            sizeScrub.format = { "\(Int((max($0, 0.01) * 100).rounded()))%" }
            sizeScrub.snap = nil
            sizeScrub.step = 0.01
            sizeScrub.travel = 220
            sizeScrub.accessibilityHint = "Slide up for a larger brush, down for a smaller one, as in Procreate."
        } else {
            // Six sizes, S1 to L2, a step every 24 points of slide.
            sizeScrub.format = { BrushSize.names[BrushSize.index(ofValue: $0)] }
            sizeScrub.snap = { Float(BrushSize.index(ofValue: $0)) / Float(BrushSize.count - 1) }
            sizeScrub.step = 1 / Float(BrushSize.count - 1)
            sizeScrub.travel = CGFloat(BrushSize.count - 1) * 24
            sizeScrub.accessibilityHint = "Slide up for a larger brush, down for a smaller one: S1, S2, M1, M2, L1, L2."
        }
    }

    /// The imported brush in hand draws at its own sliders' size and
    /// opacity (each brush keeps its own, as in Procreate).
    private func takeImportedSliders() {
        guard let tip = currentImportedTip, let e = ImportedBrushes.shared.entry(tip.id),
              var p = prefs[.imported] else { return }
        p.radius = BrushTip.diameter(slider: e.sizeSlider, settings: e.settings) / 2
        p.load = BrushTip.opacityLoad(slider: e.opacitySlider, settings: e.settings)
        if let s = e.second {
            currentImportedTip?.second?.sizeScale = BrushTip.secondScale(slider: e.sizeSlider, first: e.settings,
                                                                         second: s.settings)
        }
        prefs[.imported] = p
    }

    /// A slide of an imported brush's Size or Opacity ended: the brush
    /// keeps them.
    @objc private func importedSlidersSet() {
        guard currentTool == .imported, let tip = currentImportedTip else { return }
        ImportedBrushes.shared.setSliders(tip.id, size: sizeScrub.value, opacity: loadScrub.value)
    }

    @objc private func densityChanged() {
        guard var p = prefs[currentTool] else { return }
        p.paintDensity = densityScrub.value
        prefs[currentTool] = p
        pushTool()
    }

    @objc private func gradeChanged() {
        guard var p = prefs[currentTool], currentTool == .pencil else { return }
        p.hardness = PencilGrade.snapped(gradeScrub.value)
        prefs[currentTool] = p
        pushTool()
    }

    // MARK: - Dry time

    private func dryTime(forSlider v: Float) -> Float {
        let lo = Self.dryTimeRange.lowerBound, hi = Self.dryTimeRange.upperBound
        let s = lo * Float(pow(Double(hi / lo), Double(v)))
        return s < 10 ? (s * 2).rounded() / 2 : s.rounded()
    }

    private func sliderValue(forDryTime s: Float) -> Float {
        let lo = Self.dryTimeRange.lowerBound, hi = Self.dryTimeRange.upperBound
        return Float(log(Double(min(max(s, lo), hi) / lo)) / log(Double(hi / lo)))
    }

    private func dryTimeText(_ s: Float) -> String {
        if s < 10 { return String(format: "%g s", (s * 2).rounded() / 2) }
        if s < 60 { return String(format: "%.0f s", s) }
        let whole = Int(s.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// Shows the document's dry time (the paper's natural one until set).
    private func updateDryTimeControl() {
        let s = renderer?.latestDocument.currentDryTime ?? Renderer.naturalDryTime(paper: currentSurface.texture)
        dryTimeScrub.value = sliderValue(forDryTime: s)
    }

    /// The new dry time applies once the finger lifts.
    @objc private func dryTimeChanged() {
        guard let r = renderer else { return }
        let s = dryTime(forSlider: dryTimeScrub.value)
        let now = r.document.currentDryTime ?? Renderer.naturalDryTime(paper: currentSurface.texture)
        if abs(s - now) > 0.01 {
            r.setDryTime(s)
        }
        updateDryTimeControl()
    }

    // MARK: - Canvas resolution, redraw, documents

    /// Memory the app may still allocate (iPadOS reports it per process).
    private var availableMemory: Int {
        #if os(iOS)
        return Int(os_proc_available_memory())
        #else
        return Int.max
        #endif
    }

    /// Whether a canvas of this size fits the GPU and the app's memory.
    /// Allows a quarter extra for undo snapshots and export.
    private func canvasFits(width: Int, height: Int) -> Bool {
        guard let r = renderer, width <= r.maxTextureSide, height <= r.maxTextureSide else { return false }
        let need = Renderer.canvasBytes(width: width, height: height) * 5 / 4
        return need <= availableMemory + r.canvasBytes
    }

    /// The top bar's print size: "11 × 17 in · 300 dpi" (or cm, as the
    /// project was made).
    private func updateCanvasControls() {
        guard let r = renderer else { return }
        let size = r.latestDocument.canvasSize
        if let s = currentStack {
            documentInfo = PrintSize.describe(width: size.width, height: size.height, dpi: s.resolution,
                                              units: s.printUnits)
        } else {
            documentInfo = "\(size.width) × \(size.height) px"
        }
        browser?.refresh()
    }

    private func afterLoad() {
        squareUpIfNewItem()
        colorUndoLoaded()
        notePatternLayer()
        currentSurface = renderer.flatMap { SurfaceKind(rawValue: $0.latestDocument.currentSurface) } ?? .flat
        updateCanvasControls()
        updateDryTimeControl()
        updateCanvasInsets()
        refreshLayersButton()
        updateLayerTapMode()
        applyLayers()
        showTextFrame()
        loadGuides()
        updatePatternControls()
        restoreKeptGuide()
    }

    // MARK: - Pattern layers

    /// Whether the open layer is a pattern (and a radial one), kept in the
    /// project's list so that it is known while another layer is open.
    private func notePatternLayer() {
        guard let r = renderer, var s = currentStack else { return }
        let id = r.latestDocument.id
        let pattern = r.latestDocument.pattern
        let isPattern = pattern != nil, isRadial = pattern?.mode == .radial
        guard let node = s.node(id), !node.isFolder,
              (node.pattern == true) != isPattern || (node.radial == true) != isRadial else { return }
        s.update(id) {
            $0.pattern = isPattern ? true : nil
            $0.radial = isRadial ? true : nil
        }
        library.writeStack(s)
    }

    /// The open layer's tile and repeat, as the canvas shows them (its
    /// frame and the top bar's options), or none.
    private func updatePatternControls() {
        canvasView?.lassoBlocked = renderer?.tiling != nil
        guard let r = renderer, let t = r.tiling, !opening, !r.isRedrawing, !r.hasPendingLoad else {
            patternZone.tile = nil
            patternZone.isHidden = true
            patternBar.isHidden = true
            return
        }
        patternZone.canvasSize = SIMD2<Float>(Float(r.latestDocument.canvasSize.width),
                                              Float(r.latestDocument.canvasSize.height))
        patternZone.tile = t.rect
        patternZone.mode = t.mode
        patternZone.count = t.count
        patternZone.isHidden = false
        patternBar.show(mode: t.mode, count: t.count)
        patternBar.isHidden = false
    }

    /// The pattern as it stands, with `tile` (canvas pixels) for its tile.
    private func currentPattern(tile: SIMD4<Float>? = nil) -> PatternRepeat? {
        guard let r = renderer, let p = r.latestDocument.currentPattern else { return nil }
        guard let t = tile else { return p }
        var next = p
        next.tile = t / r.latestDocument.scale
        return next
    }

    /// A handle of the tile's frame moved (shown at once), or let go: the
    /// layer is redrawn with the new tile. nil: put back. With a slide,
    /// the frame was dragged whole: its design moves with it (as the move
    /// tool moves the layer).
    private func patternTileDragged(_ tile: SIMD4<Float>?, slide: SIMD2<Float>?, done: Bool) {
        guard let r = renderer else { return }
        guard let t = tile, let next = currentPattern(tile: t) else {
            r.previewPattern(nil)
            return
        }
        if let d = slide {
            if done {
                r.slidePattern(by: d)
            } else {
                r.previewPattern(next, slide: d)
            }
            return
        }
        if done {
            r.setPattern(next)
        } else {
            r.previewPattern(next)
        }
    }

    /// The top bar's repeat options: the layer is redrawn to repeat so.
    private func setPatternRepeat(_ mode: PatternRepeat.Mode, count: Int) {
        guard let r = renderer, !opening, !r.isRedrawing, var p = currentPattern() else {
            updatePatternControls()
            return
        }
        p.mode = mode
        p.count = count
        r.setPattern(p)
        notePatternLayer()
    }

    // MARK: - Rulers and guides

    /// Canvas pixels in one of the project's pixels.
    private var canvasPerProjectPixel: Float {
        guard let r = renderer, let s = currentStack, s.width > 0 else { return 1 }
        return Float(r.latestDocument.canvasSize.width) / Float(s.width)
    }

    /// The open project's guides, units and size, for the rulers.
    private func loadGuides() {
        guard let s = currentStack else {
            pageRulers.guides = []
            return
        }
        pageRulers.guides = s.guides ?? []
        pageRulers.pageSize = SIMD2<Float>(Float(s.width), Float(s.height))
        pageRulers.pixelsPerInch = s.resolution
        pageRulers.units = s.printUnits
        pageRulers.refresh()
    }

    private func saveGuides(_ guides: [PageGuide]) {
        guard var s = currentStack else { return }
        s.guides = guides
        library.writeStack(s)
    }

    /// A guide's marker on its ruler was tapped: remove the guide, once
    /// confirmed.
    private func askToRemoveGuide(_ i: Int) {
        let alert = UIAlertController(title: "Remove Guide?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.pageRulers.endAsking()
        })
        alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in
            self?.pageRulers.removeGuide(at: i)
        })
        present(alert, animated: true)
    }

    /// The sidebar's Guides: the rulers and guides show or hide (the page
    /// makes room for the rulers).
    private func toggleGuides() {
        pageRulers.isHidden.toggle()
        UserDefaults.standard.set(!pageRulers.isHidden, forKey: Self.guidesShownKey)
        updateCanvasInsets()
        updateToolPalette()
    }

    // MARK: - Reference images

    /// The sidebar's Reference Images: they show over the canvas, and what
    /// is dragged or pasted in joins them, until it is tapped again.
    private func toggleReferences() {
        guard currentStack != nil, !opening else { return }
        showReferences(!referenceOverlay.isShown)
    }

    private func showReferences(_ on: Bool) {
        guard on != referenceOverlay.isShown else { return }
        if on, let s = currentStack {
            referenceOverlay.opacity = s.referenceOpacity ?? ReferenceImages.usualOpacity
            referenceScrub.value = referenceOverlay.opacity
            referenceOverlay.set(s.references ?? [])
        }
        referenceOverlay.isShown = on
        referenceScrub.isHidden = !on
        if !on { forgetReferenceSteps() }
        updateToolPalette()
        // (The sidebar is taller or shorter now.)
        view.setNeedsLayout()
    }

    private func saveReferenceOpacity() {
        guard var s = currentStack, s.referenceOpacity != referenceScrub.value else { return }
        s.referenceOpacity = referenceScrub.value
        library.writeStack(s)
    }

    /// Images dropped (at a view point) or pasted while the references
    /// show: added to them, each half the page's size and upright on the
    /// screen, the last one picked.
    private func addReferences(_ pictures: [UIImage], at point: CGPoint?) {
        guard editsEnabled, canvasShowing, !opening, presentedViewController == nil, let cv = canvasView,
              let s = currentStack, !pictures.isEmpty else { return }
        let project = s.id
        let page = SIMD2<Float>(Float(s.width), Float(s.height))
        var middle = page * 0.5
        if let p = referenceOverlay.toPage?(point ?? CGPoint(x: cv.bounds.midX, y: cv.bounds.midY)) {
            middle = point == nil ? simd_clamp(p, SIMD2<Float>(0, 0), page) : p
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let kept = pictures.compactMap { ReferenceImages.kept($0) }
            DispatchQueue.main.async {
                guard let self = self, let r = self.renderer, let s = self.currentStack, s.id == project else { return }
                guard !kept.isEmpty else {
                    self.showMessage("Can't Add Reference", "This image could not be read.")
                    return
                }
                let before = s.references ?? []
                var after = before
                let up = PageTurn.upright(r.viewTurn)
                // Several at once: each a little down and right on the screen.
                let step = PageTurn.rotated(PageTurn.size(page, at: up) * 0.03, by: up)
                for (i, k) in kept.enumerated() {
                    let image = ReferenceImage(id: UUID(), width: k.width, height: k.height,
                                               placement: ReferenceImages.placed(width: k.width, height: k.height, on: page,
                                                                                 at: middle + step * Float(i), rotation: up))
                    self.library.writeReference(image.id, k.data)
                    after.append(image)
                }
                self.changeReferences(from: before, to: after)
                self.referenceOverlay.pick(after.last?.id)
            }
        }
    }

    /// The reference images changed (added, moved, sized, turned or
    /// deleted), as a step to undo.
    private func changeReferences(from before: [ReferenceImage], to after: [ReferenceImage]) {
        guard let r = renderer, let s = currentStack, before != after else { return }
        let colors = s.capturedColors(name: "", withPlanning: true)
        redoSteps.removeAll()
        colorUndo.append(ColorStep(project: s.id, target: "references", before: colors, after: colors, at: Date(),
                                   layer: r.latestDocument.id, session: loadSession,
                                   mark: r.latestDocument.lastEditID, references: (before, after)))
        if colorUndo.count > 100 { colorUndo.removeFirst() }
        keepReferences(after)
    }

    private func keepReferences(_ now: [ReferenceImage]) {
        guard var s = currentStack else { return }
        let ids = Set(now.map(\.id))
        droppedReferences.formUnion((s.references ?? []).map(\.id).filter { !ids.contains($0) })
        s.references = now.isEmpty ? nil : now
        s.modified = Date()
        library.writeStack(s)
        if referenceOverlay.isShown { referenceOverlay.set(now) }
    }

    /// The references hidden, or another project opened: Undo leaves them
    /// alone from now on, and the pictures of those deleted go.
    private func forgetReferenceSteps() {
        colorUndo.removeAll { $0.references != nil }
        redoSteps.removeAll { if case .color(let c) = $0 { return c.references != nil } else { return false } }
        library.deleteReferences(Array(droppedReferences))
        droppedReferences = []
    }

    /// A text layer, once open, shows its frame at once: its handles move,
    /// turn and scale it, and the frame's Edit Text sets its text again.
    /// Put down (Done, or a tap off it), a tap brings the frame back.
    private func showTextFrame() {
        guard let node = openPictureLayer, node.isTextLayer, textEdit == nil, textHidden == nil,
              !textEditor.isEditing, layerTransform == nil else { return }
        // (Not while its color group is what moves.)
        guard !movesGroup else { return }
        beginLayerTransform()
    }

    /// Redraw progress from the renderer. While a drawing opens, reading
    /// it is the first tenth of the bar and redrawing its strokes the rest.
    private func redrawProgress(_ p: Double?) {
        showBusy(p.map { opening ? 0.1 + 0.9 * $0 : $0 }, opening ? "Opening" : "Redrawing")
        if p != nil, !patternBar.isHidden { updatePatternControls() }
        if let p = p, afterOpen != nil { browser?.setBusy(String(format: "Preparing export %.0f%%", (0.1 + 0.9 * p) * 100)) }
        if p == nil {
            let wasOpening = opening
            opening = false
            updateCanvasControls()
            updatePatternControls()
            if wasOpening { finishOpen() }
        }
    }

    private func showBusy(_ p: Double?, _ verb: String) {
        let busy = p != nil
        if busy { finishPlacing(apply: true) }
        for b in editButtons { b.isEnabled = !busy }
        editsEnabled = !busy
        dryTimeScrub.isEnabled = !busy
        progressLabel.text = p.map { String(format: "\(verb) %.0f%%", $0 * 100) }
        progressBar.isHidden = !busy
        progressStack?.isHidden = !busy
        if let p = p { progressBar.setProgress(Float(p), animated: false) }
        groupChips.isEnabled = !busy
        planningPill.isEnabled = !busy
        versionsButton.isEnabled = !busy
        if revealOnOpen, let p = p { browser?.setLoadingProgress(p) }
        if importOpening {
            if let p = p {
                importProgress?.show(.opening, p)
            } else {
                importOpening = false
                hideImportProgress()
            }
        }
    }

    // MARK: - Projects

    @objc private func documentsTapped() {
        guard presentedViewController == nil, !opening else { return }
        finishPlacing(apply: true)
        showBrowser(animated: true)
    }

    /// Shows the grid of projects over the canvas, with the open one as it
    /// is now.
    private func showBrowser(animated: Bool) {
        endReorder()
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        // The open layer's picture is brought up to date, for the grid's exports.
        refreshLayerPicture { [weak self] in self?.browser?.refresh() }
        let b: ProjectBrowserViewController
        if let existing = browser {
            b = existing
        } else {
            b = ProjectBrowserViewController(library: library) { [weak self] in self?.currentStack?.id }
            b.onOpen = { [weak self] id in self?.browserOpen(id) }
            b.onNew = { [weak self] in self?.askNewProject() }
            b.onDuplicate = { [weak self] id in self?.duplicateProject(id) }
            b.onDelete = { [weak self] id in self?.deleteProject(id) }
            b.onExport = { [weak self] id, format, source in self?.exportProject(id, format: format, from: source) }
            b.onImport = { [weak self] in self?.askImportPhotoshop() }
            b.onOpenImage = { [weak self] in self?.askOpenImage() }
            addChild(b)
            b.view.frame = view.bounds
            b.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(b.view)
            b.didMove(toParent: self)
            browser = b
        }
        view.bringSubviewToFront(b.view)
        if let card = importProgress { view.bringSubviewToFront(card) }
        b.endLoading()
        b.refresh()
        b.view.isHidden = false
        b.view.alpha = animated ? 0 : 1
        if animated { UIView.animate(withDuration: 0.2) { b.view.alpha = 1 } }
    }

    private func hideBrowser() {
        guard let b = browser else { return }
        guard !b.view.isHidden else { b.endLoading(); return }
        b.setBusy(nil)
        UIView.animate(withDuration: 0.2, animations: { b.view.alpha = 0 }) { _ in
            if b.view.alpha == 0 {
                b.view.isHidden = true
                b.endLoading()
                self.takeKeys()
            }
        }
    }

    /// Opens a project picked in the grid, at the layer it was left at.
    /// The grid stays up, with the progress, until the canvas shows it.
    private func browserOpen(_ id: UUID) {
        guard let r = renderer, !opening else { return }
        guard layerToOpen(id) != r.latestDocument.id else { hideBrowser(); return }
        revealOnOpen = true
        browser?.beginLoading(id)
        openDocument(id)
        if !opening {
            // It did not start.
            revealOnOpen = false
            browser?.endLoading()
        }
    }

    /// Deletes a project; the open one gives way to an empty canvas
    /// (behind the grid, which stays up).
    private func deleteProject(_ id: UUID) {
        guard let r = renderer else { return }
        let wasOpen = currentStack?.id == id
        let gone = (library.stack(id)?.allLayerIDs ?? []) + [id]
        library.delete(id)
        for g in gone {
            savedAt[g] = nil
            canvasSavedAt[g] = nil
            canvasSavedWet.remove(g)
        }
        if wasOpen && !opening {
            _ = r.newDocument(scale: 1, name: "")
            afterLoad()
        }
        browser?.refresh()
    }

    /// A copy of a project, with all its layers, beside it in the grid.
    private func duplicateProject(_ id: UUID) {
        guard renderer != nil, !opening, let name = library.entry(id)?.name else { return }
        autosave(force: true, leaving: true)
        browser?.setBusy("Duplicating")
        refreshLayerPicture { [weak self] in
            self?.whenCanvasSaved { [weak self] in
                guard let self = self else { return }
                self.library.duplicateProject(id, name: "\(name) copy") { [weak self] copy in
                    self?.browser?.setBusy(nil)
                    self?.browser?.refresh()
                    if copy == nil { self?.showMessage("Could not duplicate", "The project could not be copied.") }
                }
            }
        }
    }

    /// A project has finished opening.
    private func finishOpen() {
        let next = afterOpen
        afterOpen = nil
        let reveal = revealOnOpen
        revealOnOpen = false
        next?()
        browser?.refresh()
        if reveal { hideBrowser() }
        offerAssigning()
    }

    /// Saves the open layer, then reads the chosen one (a project's: the
    /// layer it was left at) and shows it.
    private func openDocument(_ id: UUID) {
        guard renderer != nil, !opening else { return }
        let id = layerToOpen(id)
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        opening = true
        showBusy(0, "Opening")
        // The layer left is kept as ink, to show under or over the next at
        // once (its picture is written in the background), and its canvas
        // saved before this one is read (it may be this one, opened again
        // straight away).
        keepOpenLayerInk()
        whenCanvasSaved { [weak self] in self?.readAndOpen(id) }
    }

    /// The drawing to open for `id`: a project's layer it was left at (or
    /// its top layer); a layer itself.
    private func layerToOpen(_ id: UUID) -> UUID {
        guard let s = library.stack(id) else { return id }
        if let c = s.current, s.layerIDs.contains(c) || s.planningLayer == c { return c }
        return s.layerIDs.first ?? id
    }

    private func readAndOpen(_ id: UUID) {
        guard let r = renderer else { return }
        library.open(id, progress: { [weak self] p in
            guard let self = self, self.opening, !(self.renderer?.isRedrawing ?? false) else { return }
            self.showBusy(0.1 * p, "Opening")
        }, completion: { [weak self] doc, canvas in
            guard let self = self else { return }
            guard let doc = doc else {
                self.opening = false
                self.afterOpen = nil
                self.revealOnOpen = false
                self.browser?.setBusy(nil)
                self.browser?.endLoading()
                self.showBusy(nil, "")
                self.showMessage("Could not open", "The layer could not be read.")
                return
            }
            // Its strokes as saved: nothing new to write until it changes.
            self.savedAt[doc.id] = doc.modified
            if let canvas = canvas {
                self.canvasSavedAt[doc.id] = Date(timeIntervalSince1970: canvas.modified)
                if canvas.wet { self.canvasSavedWet.insert(doc.id) } else { self.canvasSavedWet.remove(doc.id) }
            }
            let c = doc.canvasSize
            if !self.canvasFits(width: c.width, height: c.height) {
                // Too large for this iPad now: fit it to the largest canvas that fits.
                var scale = doc.scale
                while scale > 0.25 {
                    scale *= 0.8
                    let t = StrokeDocument.canvasSize(size: doc.size, scale: scale)
                    if self.canvasFits(width: t.width, height: t.height) { break }
                }
                doc.setScale(scale)
            }
            // The canvas as it was left when it is of these strokes;
            // otherwise the strokes are redrawn. Moved with its color
            // group while it was closed, it is moved as it opens, and kept
            // so.
            let project = self.library.stack(ofLayer: doc.id)
            let node = project?.node(doc.id), slid = node?.shifted ?? .zero
            let k = Float(doc.canvasSize.width) / Float(max(project?.width ?? 1, 1))
            r.open(doc, snapshot: canvas, slid: slid * k)
            if slid != .zero || self.patternsMoved[doc.id] != nil, var s = project {
                // Its picture is made again when it is left.
                doc.modified = Date()
                self.savedAt[doc.id] = doc.modified
                self.library.save(doc)
                s.update(doc.id) { $0.shifted = .zero }
                self.library.writeStack(s)
                if node?.pictureShift != nil {
                    r.shiftLayerInk(doc.id, by: SIMD2<Int>(Int((slid.x * k).rounded()), Int((slid.y * k).rounded())))
                }
                self.patternsMoved[doc.id] = nil
            }
            self.library.setCurrentLayer(doc.id)
            self.afterLoad()
            // An empty drawing has nothing to redraw (no progress follows).
            if doc.isEmpty {
                self.opening = false
                self.showBusy(nil, "")
                self.finishOpen()
            }
        })
    }

    /// Reference pixels (what brush sizes and the paper's grain are
    /// measured in) are 1/150 inch: a project at 300 dpi is drawn at 2.
    static func projectScale(dpi: Float) -> Float { max(dpi / 150, 0.5) }

    /// Floodfill's paper: smooth, with no pattern.
    private static let paperSurface = SurfaceKind.flat.rawValue

    /// New Project: a name, a size in inches or centimetres (the common
    /// US paper sizes to start from) and a resolution (300 dpi unless
    /// changed).
    private func askNewProject() {
        guard renderer != nil, !opening, presentedViewController == nil else { return }
        let sheet = NewProjectViewController(name: library.nextName()) { [weak self] w, h in
            self?.canvasFits(width: w, height: h) ?? false
        }
        sheet.onCreate = { [weak self] spec in self?.createProject(spec) }
        let nav = UINavigationController(rootViewController: sheet)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func createProject(_ spec: NewProjectViewController.Spec) {
        guard let r = renderer, !opening else { return }
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        refreshLayerPicture { [weak self] in
            self?.whenCanvasSaved { [weak self] in
                guard let self = self, !self.opening else { return }
                let k = Self.projectScale(dpi: spec.dpi)
                let size = SIMD2<Float>(Float(spec.width), Float(spec.height)) / k
                let name = spec.name.isEmpty ? self.library.nextName() : spec.name
                let layer = self.library.createProject(name: name, size: size, scale: k, dpi: spec.dpi,
                                                       units: spec.units, surface: Self.paperSurface)
                layer.dryTime = r.document.currentDryTime
                self.savedAt[layer.id] = layer.modified
                r.load(layer)
                self.afterLoad()
                self.hideBrowser()
            }
        }
    }

    /// Writes the open layer if it changed since it was last written.
    /// Skipped mid-stroke and while a layer opens or redraws (its canvas is
    /// not the layer yet). Only a project's layers are written (the empty
    /// canvas behind the grid, with no project open, is not). `force`:
    /// now, whatever is under way. `leaving`: another drawing is about to
    /// be loaded, so the guide is released first and written with this one
    /// (marks made into it are off the page until then).
    private func autosave(force: Bool = false, leaving: Bool = false) {
        if leaving, let r = renderer, r.hasGuide, !opening { r.releaseGuide() }
        saveToolSettings()
        guard let r = renderer, !opening, !r.isRedrawing, !r.hasPendingLoad else { return }
        if !force && canvasView?.isDrawing == true { return }
        let doc = r.document
        let settled = Date().timeIntervalSince(doc.modified) > Self.canvasSaveDelay
        if force || settled { saveCanvas(force: force) }
        guard doc.size.x > 0, doc.modified > (savedAt[doc.id] ?? .distantPast),
              let project = library.stack(ofLayer: doc.id)?.id else { return }
        savedAt[doc.id] = doc.modified
        library.save(doc)
        // A layer's canvas shows every group: it is its project's thumbnail.
        r.thumbnail(maxSide: 512) { [weak self] bytes, w, h in
            guard let self = self, let bytes = bytes else { return }
            self.library.saveThumbnail(project, bgra: bytes, width: w, height: h) { [weak self] in
                self?.browser?.refresh()
            }
        }
        browser?.refresh()
    }

    /// Saves the canvas beside the drawing if it changed since it was last
    /// saved, or was saved wet and the ink has dried. `done` runs on the
    /// main queue once it is written (or nothing needed writing). `force`
    /// (leaving the drawing) saves even while an earlier save is under way
    /// or edits are still queued: the snapshot is taken after them, before
    /// the next drawing replaces the canvas.
    private func saveCanvas(force: Bool = false, done: (() -> Void)? = nil) {
        guard let r = renderer, !opening, !r.isRedrawing, !r.hasPendingLoad,
              force || (canvasSaving == 0 && r.isQuiet && canvasView?.isDrawing != true) else { done?(); return }
        let doc = r.document
        let id = doc.id
        // A save of this version already under way counts as saved.
        let requested = canvasRequestedAt[id]
        let changed = doc.modified != (requested ?? canvasSavedAt[id])
        let dried = canvasSavedWet.contains(id) && !r.isWet && requested == nil
        guard !doc.isEmpty, library.contains(id), changed || dried else { done?(); return }
        canvasSaving += 1
        let version = doc.modified
        canvasRequestedAt[id] = version
        r.snapshot { [weak self] id, snap in
            guard let self = self else { return }
            defer { self.canvasSaveFinished() }
            if self.canvasRequestedAt[id] == version { self.canvasRequestedAt[id] = nil }
            guard let snap = snap, self.library.contains(id) else { done?(); return }
            self.library.saveCanvas(id, snap)
            self.canvasSavedAt[id] = Date(timeIntervalSince1970: snap.modified)
            if snap.wet { self.canvasSavedWet.insert(id) } else { self.canvasSavedWet.remove(id) }
            if let done = done { self.library.afterCanvasWrites(done) }
        }
    }

    private func canvasSaveFinished() {
        canvasSaving = max(canvasSaving - 1, 0)
        guard canvasSaving == 0, !afterCanvasSaves.isEmpty else { return }
        let waiting = afterCanvasSaves
        afterCanvasSaves.removeAll()
        waiting.forEach { $0() }
    }

    /// Runs `f` once every canvas being saved has been handed to the
    /// library (whose reads wait for its writes).
    private func whenCanvasSaved(_ f: @escaping () -> Void) {
        if canvasSaving == 0 { f() } else { afterCanvasSaves.append(f) }
    }

    @objc private func appWillPause() {
        // A Shift let go while away isn't seen.
        TurnSnap.shiftHeld = false
        keepGuide()
        autosave(force: true)
        library.flush()
        // The canvas is read back from the GPU first; finish in the background.
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask(withName: "Save canvas") {
            app.endBackgroundTask(task)
            task = .invalid
        }
        let end = {
            guard task != .invalid else { return }
            app.endBackgroundTask(task)
            task = .invalid
        }
        // A layer's picture too, so the desk can export its scrap.
        refreshLayerPicture { [weak self] in
            guard let self = self else { end(); return }
            self.whenCanvasSaved { [weak self] in
                guard let self = self else { end(); return }
                self.library.afterCanvasWrites(end)
            }
        }
    }

    private func showMessage(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - View navigation

    /// The Zoom button: on to the next size (print size, the whole page,
    /// zoomed), about the middle of the screen.
    private func nextViewSize() {
        guard let cv = canvasView, let r = renderer else { return }
        r.show(r.viewSize.next, scale: cv.contentScaleFactor)
        updateViewControls()
    }

    /// The Zoom button held: how many times its print size Zoom shows the
    /// page (kept until changed), and the page shown so.
    private func setZoomLevel(_ level: Int) {
        guard let cv = canvasView, let r = renderer else { return }
        UserDefaults.standard.set(level, forKey: Self.zoomLevelKey)
        r.zoomLevel = Float(level)
        r.show(.zoom, scale: cv.contentScaleFactor)
        updateViewControls()
    }

    private static let zoomLevelKey = "zoomLevel"
    static let zoomLevels = [2, 3, 4]
    private static var savedZoomLevel: Int {
        let v = UserDefaults.standard.integer(forKey: zoomLevelKey)
        return zoomLevels.contains(v) ? v : 2
    }

    /// Points per inch of this screen, which iOS doesn't give: an iPad
    /// mini's 326 pixels per inch at 2x, the other iPads' 264 at 2x, an
    /// iPhone's about 160 (an estimate).
    static let screenPointsPerInch: Float = {
        var info = utsname()
        uname(&info)
        var model = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { model = simulated }
        let minis: Set<String> = ["iPad2,5", "iPad2,6", "iPad2,7", "iPad4,4", "iPad4,5", "iPad4,6", "iPad4,7",
                                  "iPad4,8", "iPad4,9", "iPad5,1", "iPad5,2", "iPad11,1", "iPad11,2",
                                  "iPad14,1", "iPad14,2", "iPad16,1", "iPad16,2"]
        if minis.contains(model) { return 163 }
        if model.hasPrefix("iPhone") { return 160 }
        return 132
    }()

    /// The Zoom button's picture: a magnifying glass showing the size in
    /// its lens: 1:1 (the print size), a double arrow (the whole page) or
    /// the zoom level (2×, 3×, 4×).
    private static func zoomIcon(_ size: Renderer.ViewSize, level: Int) -> UIImage {
        let side: CGFloat = 26
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            let g = ctx.cgContext
            let c = CGPoint(x: 10.5, y: 10.5), r: CGFloat = 9
            g.setStrokeColor(UIColor.black.cgColor)
            g.setFillColor(UIColor.black.cgColor)
            g.setLineWidth(1.7)
            g.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            g.strokePath()
            g.setLineWidth(3)
            g.setLineCap(.round)
            let out = (r + 1) / 2.squareRoot()
            g.move(to: CGPoint(x: c.x + out, y: c.y + out))
            g.addLine(to: CGPoint(x: side - 2.5, y: side - 2.5))
            g.strokePath()
            switch size {
            case .fit:
                // A double arrow across the lens.
                g.setLineWidth(1.4)
                g.setLineCap(.round)
                g.setLineJoin(.round)
                let w: CGFloat = 5.2, h: CGFloat = 2.6
                g.move(to: CGPoint(x: c.x - w, y: c.y))
                g.addLine(to: CGPoint(x: c.x + w, y: c.y))
                g.move(to: CGPoint(x: c.x - w + h, y: c.y - h))
                g.addLine(to: CGPoint(x: c.x - w, y: c.y))
                g.addLine(to: CGPoint(x: c.x - w + h, y: c.y + h))
                g.move(to: CGPoint(x: c.x + w - h, y: c.y - h))
                g.addLine(to: CGPoint(x: c.x + w, y: c.y))
                g.addLine(to: CGPoint(x: c.x + w - h, y: c.y + h))
                g.strokePath()
            case .actual, .zoom:
                let text = NSAttributedString(string: size == .actual ? "1:1" : "\(level)×", attributes: [
                    .font: UIFont.systemFont(ofSize: size == .actual ? 7 : 8, weight: .heavy),
                    .foregroundColor: UIColor.black,
                ])
                let t = text.size()
                text.draw(at: CGPoint(x: c.x - t.width / 2, y: c.y - t.height / 2))
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// The angle at the top of the sidebar: back to the page square, at
    /// the size Zoom chose, in the middle between the bars.
    private func squareUpView() {
        guard let r = renderer, let cv = canvasView else { return }
        r.viewTurn = 0
        saveTurn()
        r.show(r.viewSize, scale: cv.contentScaleFactor)
        updateViewControls()
    }

    /// Zoom lit while zoomed in; the page's angle shown while it is turned.
    private func updateViewControls() {
        updateZoomButton()
        let t = renderer?.viewTurn ?? 0
        turnLabel.isHidden = t == 0
        if t != 0 {
            let degrees = Int((atan2(sin(t), cos(t)) * 180 / .pi).rounded())
            var config = turnLabel.configuration
            config?.title = "\(degrees)°"
            turnLabel.configuration = config
            turnLabel.accessibilityValue = "\(degrees) degrees"
        }
    }

    /// The size Zoom shows (in its lens), and its menu (held) with the
    /// zoom level ticked; drawn again only when they change.
    private func updateZoomButton() {
        let size = renderer?.viewSize ?? .actual
        let level = Int((renderer?.zoomLevel ?? 2).rounded())
        let key = "\(size.rawValue) \(level)"
        guard key != zoomButtonKey else { return }
        zoomButtonKey = key
        let b = zoomButton
        var config = b.configuration
        config?.image = Self.zoomIcon(size, level: level)
        config?.background.backgroundColor = .clear
        config?.baseForegroundColor = UIColor.label
        b.configuration = config
        b.backgroundColor = .clear
        b.accessibilityTraits = .button
        b.accessibilityValue = size == .actual ? "Print size" : size == .fit ? "Whole page" : "\(level) times print size"
        b.menu = UIMenu(title: "Zoom", children: Self.zoomLevels.map { n in
            UIAction(title: "\(n)×", state: n == level ? .on : .off) { [weak self] _ in self?.setZoomLevel(n) }
        })
    }

    /// The page turns about the point between the two fingers, a step at
    /// a time, while the slide moves it with them.
    @objc private func turned(_ g: UIRotationGestureRecognizer) {
        guard let cv = canvasView, let r = renderer else { return }
        switch g.state {
        case .began, .changed:
            guard canvasView?.isDrawing != true else { g.rotation = 0; return }
            r.turn(by: Float(g.rotation), around: g.location(in: cv), scale: cv.contentScaleFactor)
            g.rotation = 0
        default:
            // Kept between -pi and pi (the same turn, so nothing moves).
            var t = r.viewTurn
            t = atan2(sin(t), cos(t))
            if abs(t) < 1e-4 { t = 0 }
            r.viewTurn = t
            saveTurn()
        }
    }

    /// Opening another project squares the page up again (another layer
    /// of the same project stays turned).
    private var turnedItem: UUID?

    private func squareUpIfNewItem() {
        guard let r = renderer else { return }
        let id = r.latestDocument.id
        let stack = library.stack(ofLayer: id)
        let item = stack?.id ?? id
        // As it was left: a quarter turn shows a landscape page as
        // portrait (and back).
        if item != turnedItem { showReferences(false) }
        if item != turnedItem { r.viewTurn = Float((stack?.quarterTurns ?? 0) % 4) * .pi / 2 }
        turnedItem = item
    }

    /// The page's turn kept with the project, to the nearest quarter, so
    /// it opens as it was left (a page left at 80° opens at 90°, one at
    /// 30° square).
    private func saveTurn() {
        guard let r = renderer, var s = currentStack else { return }
        let quarters = PageTurn.quarters(r.viewTurn)
        guard (s.quarterTurns ?? 0) != quarters else { return }
        s.quarterTurns = quarters == 0 ? nil : quarters
        library.writeStack(s)
        // The grid's thumbnail turns with it.
        browser?.refresh()
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let cv = canvasView else { return }
        // Not while the Pencil draws (a resting hand would drag the page
        // under the stroke).
        if !cv.isDrawing {
            renderer?.pan(by: g.translation(in: cv), scale: cv.contentScaleFactor)
        }
        g.setTranslation(.zero, in: cv)
    }

    /// Undo. While a piece floats, its own latest change goes back (a
    /// move, a tear, its color or copies); with none left, it is dropped
    /// as Cancel drops it.
    @objc private func undoTapped() {
        guard let r = renderer else { return }
        // A color changed (or a color group moved) since the last stroke
        // goes back first.
        if !placing, undoColorStep() { return }
        if !placing, r.latestDocument.canUndo { redoSteps.append(.canvas) }
        r.undo()
        if placing {
            if r.isPlacing {
                pieceOverlay.update(cut: r.pieceIsCut, copied: r.pieceIsCopied, tearing: r.isTearing,
                                    guide: r.pieceIsGuide)
                pieceOverlay.pieceChanged()
            } else {
                pieceEnded()
            }
        }
    }

    @objc private func twoFingerTapped() {
        // Fingers resting on the glass while the Pencil draws are not an undo.
        // Nor is a tap while a drawing opens or redraws, or a crop is chosen.
        guard canvasView?.isDrawing != true, editsEnabled else { return }
        undoTapped()
    }

    /// Redo: what the latest Undo took back comes back (while a piece
    /// floats, its own latest undone change).
    @objc private func redoTapped() {
        guard let r = renderer else { return }
        // In the order Undo took them back: a color step, or the layer's.
        if !placing {
            guard let step = redoSteps.popLast() else { return }
            switch step {
            case .color(var c):
                // The open drawing's part of a move can't come back once
                // something else has been done on it.
                if c.move != nil, r.isRedrawing || r.hasPendingLoad
                    || (c.move?.undone == loadSession && !r.latestDocument.canRedo) {
                    redoSteps.removeAll()
                    return
                }
                apply(&c, back: false)
                c.layer = r.latestDocument.id
                c.session = loadSession
                c.mark = r.latestDocument.lastEditID
                c.at = .distantPast
                colorUndo.append(c)
                UIAccessibility.post(notification: .announcement, argument: "\(c.name) redone")
                return
            case .canvas:
                // Something new was done on the layer since: nothing
                // older comes back either.
                guard r.latestDocument.canRedo else { redoSteps.removeAll(); return }
            }
        }
        r.redo()
        if placing, r.isPlacing {
            pieceOverlay.update(cut: r.pieceIsCut, copied: r.pieceIsCopied, tearing: r.isTearing,
                                guide: r.pieceIsGuide)
            pieceOverlay.pieceChanged()
        }
    }

    @objc private func threeFingerTapped() {
        guard canvasView?.isDrawing != true, editsEnabled else { return }
        redoTapped()
    }

    // The system's own three-finger undo and redo (and its menu) would
    // answer the same touches as the canvas's three-finger tap.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    /// Dry: everything on the page, now.
    @objc private func dryTapped() {
        renderer?.dryAll()
    }

    // MARK: - Clear

    @objc private func clearTapped() { renderer?.clear() }

    // MARK: - Color groups and layers

    /// The project the open layer is in (nil with no project open).
    private var currentStack: LayerStack? {
        renderer.flatMap { library.stack(ofLayer: $0.latestDocument.id) }
    }

    /// The top bar's color groups: each group's color (a version's, while
    /// one is previewed) and the name of the layer it stands for
    /// (`chipLayer`); the color versions kept; and the group's list again
    /// if it is up.
    private func refreshLayersButton() {
        guard let r = renderer, var s = library.stack(ofLayer: r.latestDocument.id) else {
            if !groupChips.isHidden {
                groupChips.isHidden = true
                planningPill.isHidden = true
                versionsTools?.isHidden = true
                view.setNeedsLayout()
            }
            for vc in [layersPanel, versionsList] as [UIViewController?] {
                if let vc = vc, vc.presentingViewController != nil { vc.dismiss(animated: true) }
            }
            return
        }
        if let p = colorPreview { s.applyColors(p) }
        let open = r.latestDocument.id
        let openGroup = s.group(of: open)?.id
        if let g = openGroup, g != open { lastLayerOfGroup[g] = open }
        let chips = s.groups.map { g -> GroupChipBar.Chip in
            let shown = chipLayer(of: g, open: open)
            let c = LayerStack.color(of: g)
            return GroupChipBar.Chip(id: g.id,
                                     color: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1),
                                     title: shown?.name ?? g.name, open: g.id == openGroup,
                                     icon: shown?.kindSymbol)
        }
        let sketch = LayerStack.rgb(s.planning?.color ?? LayerStack.planningColor) ?? SIMD3<Float>(0, 0, 0)
        planningPill.show(color: UIColor(red: CGFloat(sketch.x), green: CGFloat(sketch.y), blue: CGFloat(sketch.z), alpha: 1),
                          hidden: s.planning?.hidden ?? false, open: s.isPlanning(open))
        let paper = s.paper
        groupChips.set(chips, canvas: UIColor(red: CGFloat(paper.x), green: CGFloat(paper.y), blue: CGFloat(paper.z),
                                              alpha: 1),
                       canAdd: s.groups.count < ColorGroups.limit)
        groupChips.setUnassigned(s.unassigned?.count ?? 0)
        let kept = s.colorVersions?.count ?? 0
        versionsButton.configuration?.title = kept > 0 ? "\(kept)" : nil
        versionsButton.accessibilityValue = "\(kept) kept"
        if groupChips.isHidden {
            groupChips.isHidden = false
            planningPill.isHidden = false
            versionsTools?.isHidden = false
            view.setNeedsLayout()
        }
        layersPanel?.reload()
        versionsList?.reload()
    }

    /// A group's layers, top first, those in folders inside it included.
    private func layersIn(_ node: LayerNode) -> [LayerNode] {
        node.children.flatMap { $0.isFolder ? layersIn($0) : [$0] }
    }

    /// The layer a group's chip stands for, and opens when tapped: the
    /// open layer in the open layer's group; in another, the layer edited
    /// last (its drawing's last change; the higher of two changed within a
    /// second of each other, so a project nothing was drawn in since it was
    /// made gives its top layer), else the one last open in it, else its
    /// top layer.
    private func chipLayer(of g: LayerNode, open: UUID) -> LayerNode? {
        let layers = layersIn(g)
        if let o = layers.first(where: { $0.id == open }) { return o }
        var best: (layer: LayerNode, edited: Date)?
        for l in layers {
            guard let edited = library.entry(l.id)?.modified else { continue }
            if best == nil || edited.timeIntervalSince(best!.edited) > 1 { best = (l, edited) }
        }
        return best?.layer
            ?? lastLayerOfGroup[g.id].flatMap { id in layers.first { $0.id == id } }
            ?? layers.first
    }

    /// A group's chip tapped (not its swatch): the open layer's group
    /// shows or hides its list; another group opens the layer its chip
    /// stands for (the one edited last in it), closing a list that is up.
    /// A group with no layers shows its list.
    private func groupChipTapped(_ id: UUID, from chip: UIView) {
        guard let r = renderer, let s = currentStack, let g = s.groups.first(where: { $0.id == id }) else { return }
        let open = r.latestDocument.id
        guard s.group(of: open)?.id != id, let target = chipLayer(of: g, open: open) else {
            showLayersPanel(group: id, from: chip)
            return
        }
        guard !opening else { return }
        if let up = layersPanel, up.presentingViewController != nil, presentedViewController === up {
            up.dismiss(animated: true)
        }
        guard presentedViewController == nil || presentedViewController === layersPanel else { return }
        layerAction(.open(target.id))
    }

    /// A group dragged to another place among them (the gap it was let go
    /// in, counted over the groups as they were).
    private func moveGroup(_ id: UUID, toGap gap: Int) {
        guard let s = currentStack else { return }
        let groups = s.groups
        // Over the list's rows (the groups are its folders).
        let index = gap < groups.count ? (s.rows.firstIndex { $0.id == groups[gap].id } ?? s.rows.count) : s.rows.count
        layerAction(.move(id, LayerSlot(folder: nil, index: index)))
    }

    /// A stroke on a text or image layer, which isn't drawn on: the open
    /// layer's group turns red and says so for a moment, with a warning
    /// tap. The stroke is felt and refused, not lost without a word.
    private var blockedFlash: DispatchWorkItem?
    private weak var blockedBanner: UIView?

    private func warnBlockedStroke(_ refused: String? = nil) {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        let layer = openPictureLayer == nil ? "Pattern layer"
            : openPictureLayer?.isTextLayer == true ? "Text layer" : "Image layer"
        let message = refused ?? (cutMode ? "\(layer): No lasso select" : "\(layer): can't draw here")
        UIAccessibility.post(notification: .announcement, argument: message)
        guard let r = renderer, let g = currentStack?.group(of: r.latestDocument.id),
              let chip = groupChips.chipView(for: g.id) else { return }
        blockedFlash?.cancel()
        blockedBanner?.removeFromSuperview()
        // Over the group's chip: red, a warning sign and what was refused.
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .systemRed
        config.baseForegroundColor = .white
        config.image = UIImage(systemName: "exclamationmark.triangle.fill")
        config.imagePadding = 6
        config.title = message
        config.titleLineBreakMode = .byTruncatingTail
        config.cornerStyle = .fixed
        config.background.cornerRadius = 10
        let banner = UIButton(configuration: config)
        banner.isUserInteractionEnabled = false
        banner.frame = chip.bounds
        banner.alpha = 0
        chip.addSubview(banner)
        blockedBanner = banner
        UIView.animate(withDuration: 0.12) { banner.alpha = 1 }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -6, 6, -4, 4, -2, 0]
        shake.duration = 0.35
        chip.layer.add(shake, forKey: "blocked")
        let restore = DispatchWorkItem { [weak self, weak banner] in
            self?.blockedFlash = nil
            UIView.animate(withDuration: 0.3, animations: { banner?.alpha = 0 },
                           completion: { _ in banner?.removeFromSuperview() })
        }
        blockedFlash = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: restore)
    }

    /// The color picker's eyedropper: a touch on the canvas picks a color
    /// (as shown) for the group or the canvas, into the picker, which stays
    /// open with the panel under it (the canvas's touches pass them by).
    private func startEyedropper(for target: ColorTarget, picker: GroupColorViewController) {
        guard let s = currentStack, let cv = canvasView, eyedropperOverlay == nil else { return }
        let now: SIMD3<Float>
        switch target {
        case .canvas: now = s.paper
        case .group(let id): now = LayerStack.color(of: s.node(id))
        }
        let overlay = EyedropperOverlay(frame: view.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.current = UIColor(red: CGFloat(now.x), green: CGFloat(now.y), blue: CGFloat(now.z), alpha: 1)
        overlay.pick = { [weak self, weak cv, weak overlay] p, done in
            guard let self = self, let cv = cv, let overlay = overlay, let r = self.renderer else { done(nil); return }
            r.pickColor(atViewPoint: overlay.convert(p, to: cv), scale: cv.contentScaleFactor) { c in
                done(c.map { UIColor(red: CGFloat($0.x), green: CGFloat($0.y), blue: CGFloat($0.z), alpha: 1) })
            }
        }
        overlay.magnify = { [weak self, weak cv, weak overlay] p, diameter, done in
            guard let self = self, let cv = cv, let overlay = overlay, let r = self.renderer else { done(nil); return }
            r.magnified(atViewPoint: overlay.convert(p, to: cv), scale: cv.contentScaleFactor, diameter: diameter,
                        zoom: EyedropperMagnifier.zoom, completion: done)
        }
        overlay.onDone = { [weak self, weak picker] color in
            // Into the picker, as if chosen there (the group or canvas
            // follows it live; the picker keeps it as it closes).
            if let c = color { picker?.takePicked(c) }
            self?.setEyedropperPassthrough(nil)
        }
        picker.onClose = { [weak self] in self?.eyedropperOverlay?.cancel() }
        view.addSubview(overlay)
        eyedropperOverlay = overlay
        setEyedropperPassthrough([overlay])
    }

    /// The canvas's touches pass the open popovers by (the panel and its
    /// picker) to the eyedropper, instead of closing them.
    private func setEyedropperPassthrough(_ views: [UIView]?) {
        var vc: UIViewController? = presentedViewController
        while let c = vc {
            // (A group's layers keep the chips live; see showLayersPanel.)
            let chips: [UIView] = c === layersPanel ? [groupChips] : []
            c.popoverPresentationController?.passthroughViews = (views ?? []) + chips
            vc = c.presentedViewController
        }
    }

    /// A color group's layers, under its chip. The chips stay live while
    /// it is up (a layer can be dragged out onto one): tapping its own
    /// chip closes it, another's opens that group's instead.
    private func showLayersPanel(group: UUID, from chip: UIView) {
        if let up = layersPanel, up.presentingViewController != nil, presentedViewController === up {
            let same = up.group == group
            up.dismiss(animated: !same) { [weak self, weak chip] in
                guard !same, let self = self, let chip = chip else { return }
                self.showLayersPanel(group: group, from: chip)
            }
            return
        }
        guard presentedViewController == nil, !opening, currentStack != nil else { return }
        finishPlacing(apply: true)
        let panel = ColorGroupsViewController(stack: { [weak self] in self?.currentStack },
                                              current: { [weak self] in self?.renderer?.latestDocument.id },
                                              group: group)
        panel.groupTitle = { [weak self] id in
            self?.groupChips.chips.first { $0.id == id }?.title ?? "Group"
        }
        panel.thumbnail = { [weak self] id, done in
            guard let self = self else { return }
            self.library.layerThumbnail(id, maxSide: 96, then: done)
        }
        panel.onAction = { [weak self] action in self?.layerAction(action) }
        panel.onEyedropper = { [weak self] target, picker in self?.startEyedropper(for: target, picker: picker) }
        panel.modalPresentationStyle = .popover
        panel.preferredContentSize = CGSize(width: 360, height: 420)
        if let pop = panel.popoverPresentationController {
            pop.sourceView = chip
            pop.sourceRect = chip.bounds
            pop.permittedArrowDirections = .up
            pop.backgroundColor = BarView.fill
            // Touches and drags reach the chips under the popover's dimming.
            pop.passthroughViews = [groupChips]
        }
        layersPanel = panel
        present(panel, animated: true)
    }

    /// The planning layer's group in the open project, made the first time
    /// it is wanted (an empty drawing the size of the others).
    private func planningGroupID() -> UUID? {
        guard let r = renderer, let s = currentStack else { return nil }
        if let p = s.planning { return p.id }
        let open = r.latestDocument
        let doc = StrokeDocument(name: "Planning", size: open.size, scale: open.scale, surface: Self.paperSurface)
        let made = library.addPlanningLayer(doc, to: s.id)
        refreshLayersButton()
        return made?.id
    }

    /// Plan tapped: the planning layer opens to draw on (shown, if its eye
    /// was off).
    private func openPlanning() {
        if let up = layersPanel, presentedViewController === up {
            up.dismiss(animated: false) { [weak self] in
                guard let self = self, self.presentedViewController == nil else { return }
                self.openPlanning()
            }
            return
        }
        guard presentedViewController == nil, !opening, let r = renderer, let id = planningGroupID() else { return }
        finishPlacing(apply: true)
        guard var s = currentStack, let layer = s.planningLayer else { return }
        if s.planning?.hidden == true {
            s.update(id) { $0.hidden = false }
            commitStack(s, relayer: true)
        }
        if r.latestDocument.id != layer { openDocument(layer) }
    }

    /// A swatch in the top bar tapped: the color picker for its group
    /// (nil: the canvas), under it. The group or canvas follows the picker
    /// live; each pick (a drag on the wheel, a swatch, the eyedropper) can
    /// be undone.
    private func pickColor(of group: UUID?, from swatch: UIView) {
        // From a chip while a group's layers are up: those close first.
        if let up = layersPanel, presentedViewController === up {
            up.dismiss(animated: false) { [weak self, weak swatch] in
                guard let self = self, let swatch = swatch, self.presentedViewController == nil else { return }
                self.pickColor(of: group, from: swatch)
            }
            return
        }
        guard presentedViewController == nil, !opening, let s = currentStack else { return }
        finishPlacing(apply: true)
        let start: SIMD3<Float>
        if let g = group {
            guard let node = s.node(g) else { return }
            start = LayerStack.color(of: node)
        } else {
            start = s.paper
        }
        let planning = group.map { s.isPlanning($0) } ?? false
        let picker = GroupColorViewController(color: UIColor(red: CGFloat(start.x), green: CGFloat(start.y),
                                                             blue: CGFloat(start.z), alpha: 1),
                                              title: group == nil ? "Paper" : planning ? "Plan" : "Group Color")
        if planning, let g = group {
            picker.opacity = s.planning?.opacity
            picker.onOpacity = { [weak self] o in self?.layerAction(.setOpacity(g, o)) }
        }
        picker.onChange = { [weak self] rgb in
            if let g = group { self?.layerAction(.setColor(g, rgb, final: false)) }
            else { self?.layerAction(.setCanvasColor(rgb)) }
        }
        picker.onDone = { [weak self] rgb in
            if let g = group { self?.layerAction(.setColor(g, rgb, final: true)) }
            else { self?.layerAction(.setCanvasColor(rgb)) }
        }
        picker.onEyedropper = { [weak self, weak picker] in
            guard let self = self, let picker = picker else { return }
            self.startEyedropper(for: group.map { .group($0) } ?? .canvas, picker: picker)
        }
        picker.modalPresentationStyle = .popover
        if let pop = picker.popoverPresentationController {
            pop.sourceView = swatch
            pop.sourceRect = swatch.bounds
            pop.permittedArrowDirections = .up
            pop.backgroundColor = BarView.fill
        }
        present(picker, animated: true)
    }

    /// The colors open under a swatch held in the top bar.
    private var heldColors: HeldColorField?

    /// A swatch in the top bar held (nil: the canvas's): its colors open
    /// under it, and the group or canvas takes the one the finger slides
    /// to, live, until it lifts.
    private func holdColor(of group: UUID?, swatch: UIView, press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began:
            if let up = layersPanel, presentedViewController === up { up.dismiss(animated: false) }
            else if presentedViewController != nil { return }
            guard heldColors == nil, !opening, let s = currentStack else { return }
            finishPlacing(apply: true)
            let start: SIMD3<Float>
            if let g = group {
                guard let node = s.node(g) else { return }
                start = LayerStack.color(of: node)
            } else {
                start = s.paper
            }
            heldColors = HeldColorField(from: swatch, color: ColorPresets.uiColor([start.x, start.y, start.z]))
        case .changed:
            guard let field = heldColors, field.move(to: press.location(in: nil)), let rgb = field.picked else { return }
            setHeldColor(rgb, of: group, final: false)
        default:
            guard let field = heldColors else { return }
            heldColors = nil
            field.close()
            guard let rgb = field.picked else { return }
            setHeldColor(rgb, of: group, final: true)
            Recents.saveColors(Recents.adding(rgb, to: Recents.loadColors()))
        }
    }

    private func setHeldColor(_ rgb: [Float], of group: UUID?, final: Bool) {
        if let g = group { layerAction(.setColor(g, rgb, final: final)) }
        else { layerAction(.setCanvasColor(rgb)) }
    }

    /// The project's background pattern, under its button: a grid, dots or
    /// isometric rules to draw by, over the layers or under them, on
    /// screen only.
    private func showBackgroundPattern() {
        guard presentedViewController == nil, !opening, let s = currentStack else { return }
        let panel = BackgroundPatternViewController(s.background ?? BackgroundPattern())
        panel.onChange = { [weak self] b in
            guard let self = self, var s = self.currentStack else { return }
            s.background = b.pattern == .none ? nil : b
            self.library.writeStack(s)
            self.renderer?.backgroundPattern = b
        }
        if let pop = panel.popoverPresentationController {
            pop.sourceView = backgroundButton
            pop.sourceRect = backgroundButton.bounds
            pop.permittedArrowDirections = .up
        }
        present(panel, animated: true)
    }

    // MARK: - Color undo

    /// A change of colors (a pick, an eyedropper pick, a version used):
    /// the colors before and after, and where the open layer's history
    /// stood then, so Undo takes colors and strokes back in the order
    /// they were made.
    private struct ColorStep {
        var project: UUID
        /// "canvas", a group's id, or "version": picks of one thing in
        /// quick succession (a drag on the wheel) are one step.
        var target: String
        var before: ColorVersion
        var after: ColorVersion
        var at: Date
        /// The open layer, the load it was made in, and its latest edit.
        var layer: UUID
        var session: Int
        var mark: Int?
        /// A layer's levels and threshold changed (not colors).
        var tone: (layer: UUID, before: LayerTone?, after: LayerTone?)? = nil
        /// The reference images changed (not colors).
        var references: (before: [ReferenceImage], after: [ReferenceImage])? = nil
        /// A color group moved (not colors).
        var move: GroupMove? = nil

        /// What it is called aloud.
        var name: String {
            tone != nil ? "Adjustment" : references != nil ? "Reference image" : move != nil ? "Move" : "Color"
        }
    }

    /// Layers moved together by the move tool, by so many project pixels.
    private struct GroupMove {
        var layers: [UUID]
        var by: SIMD2<Float>
        /// The open layer's drawing took a step of its own for it, in the
        /// session the step is of: Undo takes that back, and with it what
        /// went past the page's edge.
        var drawn: Bool
        /// The session it was undone so in, for Redo to put it back.
        var undone: Int? = nil
    }

    private func applyMove(_ step: inout ColorStep, back: Bool) {
        guard let r = renderer, var m = step.move else { return }
        var done = false
        if back {
            // (Short of memory, its undo may be gone: it is moved back.)
            done = m.drawn && step.session == loadSession && step.layer == r.latestDocument.id
                && r.latestDocument.canUndo
            if done { r.undo() }
            m.undone = done ? loadSession : nil
        } else {
            done = m.undone == loadSession
            if done { r.redo() }
            m.drawn = done
            m.undone = nil
        }
        step.move = m
        moveLayers(m.layers, by: back ? -m.by : m.by, openDone: done)
    }

    /// What a step changed put back (Undo), or made again (Redo).
    private func apply(_ step: inout ColorStep, back: Bool) {
        if step.move != nil {
            applyMove(&step, back: back)
        } else if let t = step.tone {
            keepTone(back ? t.before : t.after, of: t.layer)
        } else if let r = step.references {
            keepReferences(back ? r.before : r.after)
        } else {
            setColors(back ? step.before : step.after)
        }
    }

    private enum RedoStep { case canvas, color(ColorStep) }
    private var colorUndo: [ColorStep] = []
    /// What Redo puts back, newest last: the open layer's edits (the
    /// renderer keeps them) and color steps, in the order Undo took them.
    private var redoSteps: [RedoStep] = []
    /// Each layer opened is a session; the open layer's latest edit as it
    /// opened (edits after that are newer than any earlier color step).
    private var loadSession = 0
    private var sessionMark: Int?
    private var colorUndoProject: UUID?

    /// A layer opened: a new session (and, in another project, no color
    /// steps to undo).
    private func colorUndoLoaded() {
        guard let r = renderer else { return }
        loadSession += 1
        sessionMark = r.latestDocument.lastEditID
        let project = currentStack?.id
        if project != colorUndoProject {
            colorUndo.removeAll()
            redoSteps.removeAll()
            colorUndoProject = project
        }
    }

    /// Whether nothing on the open layer was done since `step`.
    private func isNewest(_ step: ColorStep) -> Bool {
        guard let r = renderer, step.project == currentStack?.id else { return false }
        let now = r.latestDocument.lastEditID
        if step.session == loadSession && step.layer == r.latestDocument.id { return now == step.mark }
        return now == sessionMark
    }

    /// Records a change of colors from `before` to the stack's colors now.
    private func noteColorChange(_ target: String, before: ColorVersion, after s: LayerStack) {
        guard let r = renderer else { return }
        let after = s.capturedColors(name: "", withPlanning: true)
        guard !LayerStack.sameColors(before, after) else { return }
        redoSteps.removeAll()
        if var last = colorUndo.last, last.target == target, target != "version", last.project == s.id,
           Date().timeIntervalSince(last.at) < 0.6, isNewest(last) {
            last.after = after
            last.at = Date()
            colorUndo[colorUndo.count - 1] = last
            return
        }
        colorUndo.append(ColorStep(project: s.id, target: target, before: before, after: after, at: Date(),
                                   layer: r.latestDocument.id, session: loadSession,
                                   mark: r.latestDocument.lastEditID))
        if colorUndo.count > 100 { colorUndo.removeFirst() }
    }

    /// The project's colors set to `v` (an undo or redo of a color step).
    private func setColors(_ v: ColorVersion) {
        guard let r = renderer, var s = currentStack else { return }
        s.applyColors(v)
        s.modified = Date()
        library.writeStack(s)
        r.canvasColor = s.paper
        applyLayers()
        refreshLayersButton()
        recolorTimer?.invalidate()
        recolorTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.saveScrapThumbnail()
        }
    }

    /// Undo: the latest color step, if nothing was drawn since it.
    private func undoColorStep() -> Bool {
        guard var step = colorUndo.last, isNewest(step) else { return false }
        // (Its drawing can't be moved back while it is being redrawn.)
        if step.move != nil, let r = renderer, r.isRedrawing || r.hasPendingLoad { return true }
        colorUndo.removeLast()
        apply(&step, back: true)
        redoSteps.append(.color(step))
        UIAccessibility.post(notification: .announcement, argument: "\(step.name) undone")
        return true
    }

    // MARK: - Levels and threshold

    /// The tray setting a layer's levels or threshold, and what the layer
    /// shows with meanwhile (not kept until Done).
    private weak var toneTray: ToneTray?
    private var tonePreview: (layer: UUID, tone: LayerTone?)?

    /// The contrast menu: the tray for one of them, at the bottom where
    /// the selection's tools show.
    private func startTone(_ kind: ToneKind, of id: UUID) {
        guard let cv = canvasView, editsEnabled, canvasShowing, !opening, presentedViewController == nil else { return }
        finishPlacing(apply: true)
        guard let s = currentStack, let node = s.node(id), !node.isFolder else { return }
        let tray = ToneTray(kind: kind, layer: node.name, tone: node.tone)
        tray.onChange = { [weak self] tone in
            self?.tonePreview = (id, tone)
            self?.applyLayers()
        }
        tray.onDone = { [weak self] in self?.endTone(apply: true) }
        tray.onCancel = { [weak self] in self?.endTone(apply: false) }
        view.insertSubview(tray, aboveSubview: cv)
        let wide = tray.widthAnchor.constraint(equalToConstant: 500)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            tray.centerXAnchor.constraint(equalTo: cv.centerXAnchor),
            tray.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            tray.widthAnchor.constraint(lessThanOrEqualTo: cv.widthAnchor, constant: -32),
            wide,
        ])
        toneTray = tray
        // (A threshold takes effect as it opens.)
        tonePreview = (id, tray.tone.trimmed)
        applyLayers()
        // How much of the layer holds each tone, from its picture as it
        // is now (drawn since: written first).
        keepOpenLayerInk()
        let w = s.width, h = s.height, k = min(1, 2048 / Double(max(w, h, 1)))
        whenPicturesWritten { [weak self, weak tray] in
            self?.library.readLayerInks([id], width: max(1, Int(Double(w) * k)), height: max(1, Int(Double(h) * k))) { inks in
                let bytes = inks[id]?.bytes ?? []
                DispatchQueue.global(qos: .userInitiated).async {
                    let counts = LayerTone.histogram(bytes)
                    DispatchQueue.main.async { tray?.histogram = counts }
                }
            }
        }
    }

    /// The tray goes: what it set is kept (and can be undone), or the
    /// layer shows as it did before.
    private func endTone(apply: Bool) {
        guard let tray = toneTray else { return }
        toneTray = nil
        tray.removeFromSuperview()
        let preview = tonePreview
        tonePreview = nil
        if apply, let p = preview { changeTone(p.tone, of: p.layer) }
        applyLayers()
    }

    /// A layer's levels and threshold changed, as a step to undo.
    private func changeTone(_ tone: LayerTone?, of id: UUID) {
        guard let r = renderer, let s = currentStack, let node = s.node(id), node.tone != tone else { return }
        let colors = s.capturedColors(name: "", withPlanning: true)
        redoSteps.removeAll()
        colorUndo.append(ColorStep(project: s.id, target: "tone", before: colors, after: colors, at: Date(),
                                   layer: r.latestDocument.id, session: loadSession,
                                   mark: r.latestDocument.lastEditID, tone: (id, node.tone, tone)))
        if colorUndo.count > 100 { colorUndo.removeFirst() }
        keepTone(tone, of: id)
    }

    /// Keeps a layer's levels and threshold.
    private func keepTone(_ tone: LayerTone?, of id: UUID) {
        guard var s = currentStack, s.node(id) != nil else { return }
        s.update(id) { $0.tone = tone }
        commitStack(s, relayer: true)
        layersPanel?.forgetThumbnails()
    }

    // MARK: - Color versions

    /// + : the colors as they are now (every group's and the canvas's),
    /// kept as a new version.
    private func captureColorVersion() {
        guard editsEnabled, var s = currentStack else { return }
        var names = Set((s.colorVersions ?? []).map { $0.name })
        names.insert("")
        var n = (s.colorVersions?.count ?? 0) + 1
        while names.contains("Version \(n)") { n += 1 }
        s.colorVersions = (s.colorVersions ?? []) + [s.capturedColors(name: "Version \(n)")]
        library.writeStack(s)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "Kept as Version \(n)")
        // The list button pulses, to show where it went.
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1, 1.12, 1]
        pulse.duration = 0.3
        versionsButton.layer.add(pulse, forKey: "kept")
        refreshLayersButton()
    }

    /// The versions kept, newest first, under their button.
    private func showColorVersions() {
        guard presentedViewController == nil, !opening, currentStack != nil else { return }
        finishPlacing(apply: true)
        let list = ColorVersionsViewController(rows: { [weak self] in self?.colorVersionRows() ?? [] })
        list.onPreview = { [weak self] id in
            guard let self = self else { return }
            self.colorPreview = id.flatMap { id in self.currentStack?.colorVersions?.first { $0.id == id } }
        }
        // Chosen: the project takes its colors, and the list closes.
        list.onApply = { [weak self, weak list] id in
            self?.applyColorVersion(id)
            list?.dismiss(animated: true)
        }
        list.onRename = { [weak self] id, name in
            self?.changeColorVersions { vs in
                if let i = vs.firstIndex(where: { $0.id == id }) { vs[i].name = name }
            }
        }
        list.onReplace = { [weak self] id in
            guard let self = self, let s = self.currentStack else { return }
            self.changeColorVersions { vs in
                if let i = vs.firstIndex(where: { $0.id == id }) {
                    var now = s.capturedColors(name: vs[i].name)
                    now.id = id
                    vs[i] = now
                }
            }
        }
        list.onDelete = { [weak self] id in
            self?.changeColorVersions { vs in vs.removeAll { $0.id == id } }
        }
        list.onClose = { [weak self] in self?.colorPreview = nil }
        list.modalPresentationStyle = .popover
        if let pop = list.popoverPresentationController {
            pop.sourceView = versionsButton
            pop.sourceRect = versionsButton.bounds
            pop.permittedArrowDirections = .up
            pop.backgroundColor = BarView.fill
        }
        versionsList = list
        present(list, animated: true)
    }

    /// The versions as the list shows them: newest first, each group's
    /// color left to right as the chips are (a group added since keeps
    /// its own color, as it does when the version is used).
    private func colorVersionRows() -> [ColorVersionsViewController.Row] {
        guard let s = currentStack else { return [] }
        return (s.colorVersions ?? []).reversed().map { v in
            var t = s
            t.applyColors(v)
            return ColorVersionsViewController.Row(id: v.id, name: v.name, created: v.created,
                                                   colors: t.groups.map { LayerStack.color(of: $0) },
                                                   canvas: t.paper)
        }
    }

    private func changeColorVersions(_ change: (inout [ColorVersion]) -> Void) {
        guard var s = currentStack else { return }
        var vs = s.colorVersions ?? []
        change(&vs)
        s.colorVersions = vs.isEmpty ? nil : vs
        library.writeStack(s)
        refreshLayersButton()
    }

    /// A version tapped: the project takes its colors.
    private func applyColorVersion(_ id: UUID) {
        guard let r = renderer, var s = currentStack, let v = s.colorVersions?.first(where: { $0.id == id }) else { return }
        let before = s.capturedColors(name: "", withPlanning: true)
        s.applyColors(v)
        noteColorChange("version", before: before, after: s)
        s.modified = Date()
        library.writeStack(s)
        colorPreview = nil
        r.canvasColor = s.paper
        applyLayers(thenThumbnail: true)
        refreshLayersButton()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// Lays the other layers under and over the canvas, each in its
    /// group's color, and gives the canvas the open layer's color and
    /// the project's canvas color. The renderer keeps each layer's ink,
    /// so this is a few draws on the GPU; ink it does not have yet (a
    /// project just opened) is read from the layers' pictures in the
    /// background and laid once it is. `done` runs once the layers are
    /// laid; `thenThumbnail` saves the project's thumbnail then.
    private func applyLayers(thenThumbnail: Bool = false, then done: (() -> Void)? = nil) {
        guard let r = renderer else { done?(); return }
        let doc = r.latestDocument
        guard var s = library.stack(ofLayer: doc.id) else {
            r.showLayersAlone()
            r.inkColor = SIMD3<Float>(0, 0, 0)
            r.canvasColor = SIMD3<Float>(1, 1, 1)
            r.backgroundPattern = BackgroundPattern()
            refreshToolArt()
            done?()
            return
        }
        // A version previewed: shown in its colors (not kept).
        if let p = colorPreview { s.applyColors(p) }
        // Levels or a threshold being set: shown with it.
        if let p = tonePreview { s.update(p.layer) { $0.tone = p.tone } }
        r.inkColor = s.inkColor(of: doc.id)
        r.canvasColor = s.paper
        r.printPixelsPerMM = s.resolution * canvasPerProjectPixel / 25.4
        r.backgroundPattern = s.background ?? BackgroundPattern()
        refreshToolArt()
        // Bottom first: every layer, its group (in printOrder, the planning
        // layer over them all), whether the group shows, and its opacity
        // in the group.
        let groups = s.printOrder + s.planningOrder
        var order: [(id: UUID, group: Int, shown: Bool, opacity: Float)] = []
        for (gi, g) in groups.enumerated() {
            for l in g.layers { order.append((l.id, gi, g.shown, l.opacity)) }
        }
        let at = order.firstIndex { $0.id == doc.id } ?? order.count
        // An open picture layer is not drawn live: its picture goes under
        // the (empty) canvas, unless it floats in the frame.
        let ownPicture = s.node(doc.id)?.isPictureLayer == true && layerTransform?.id != doc.id
            && layerPicturePending != doc.id && textHidden != doc.id
        // Clipping layers are masks: the layers clipped to them show only
        // where they have ink, and they don't show themselves, but at 30%
        // while open (the clipped layers then follow each change to it);
        // a layer clipped to a hidden one shows nowhere. The open layer,
        // if clipped, shows faintly where its clipping layer has no ink.
        let clips = s.clipBases
        let openMask = clips.values.contains(doc.id) ? doc.id : nil
        let openClip = clips[doc.id].flatMap { s.isShown($0) ? (layer: doc.id, base: $0) : nil }
        let below = order[..<(ownPicture ? min(at + 1, order.count) : at)]
            .filter { $0.shown && !(s.isClippedAway($0.id, clips: clips) && $0.id != doc.id) }
        let above = order[min(at + 1, order.count)...].filter { $0.shown && !s.isClippedAway($0.id, clips: clips) }
        // Next to one another in a group: one run, gathered as ink over ink.
        func runs(_ layers: [(id: UUID, group: Int, shown: Bool, opacity: Float)]) -> [LayerRun] {
            var out: [LayerRun] = []
            var last = -1
            for l in layers {
                if l.group == last, !out.isEmpty {
                    out[out.count - 1].layers.append((l.id, l.opacity))
                } else {
                    let g = groups[l.group]
                    out.append(LayerRun(color: g.color, opacity: g.opacity, layers: [(l.id, l.opacity)]))
                    last = l.group
                }
            }
            return out
        }
        let open = at < order.count ? order[at] : nil
        let opacity = open.map { $0.shown ? $0.opacity * groups[$0.group].opacity : 0 } ?? 0
        r.forgetLayerInks(keeping: Set(s.allLayerIDs))
        var tones: [UUID: [Float]] = [:]
        var shifts: [UUID: SIMD2<Int>] = [:]
        let perPixel = canvasPerProjectPixel
        for id in s.allLayerIDs {
            tones[id] = s.node(id)?.tone?.table()
            if id != doc.id, let d = s.node(id)?.pictureShift {
                shifts[id] = SIMD2<Int>(Int((d.x * perPixel).rounded()), Int((d.y * perPixel).rounded()))
            }
        }
        r.showLayers(under: runs(below), over: runs(above), opacity: opacity * (openMask != nil ? 0.3 : 1),
                     clips: clips, openClip: openClip, openMask: openMask, tones: tones, shifts: shifts)
        // Ink not kept yet, or older than the layer's picture.
        let missing = (below + above).map { $0.id }.filter { id in
            guard let kept = r.layerInkVersion(id) else { return true }
            return kept < (s.pictureOf[id] ?? .distantPast)
        }
        // (The layers are laid at the next refresh.)
        func finish() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                done?()
                if thenThumbnail { self?.saveScrapThumbnail() }
            }
        }
        guard !missing.isEmpty else { finish(); return }
        let size = doc.canvasSize
        let versions = s.pictureOf
        let project = s.id
        library.readLayerInks(missing, width: size.width, height: size.height) { [weak self] inks in
            guard let self = self, let r = self.renderer,
                  self.library.stack(ofLayer: r.latestDocument.id)?.id == project,
                  r.latestDocument.canvasSize == size else { done?(); return }
            for (id, ink) in inks { r.keepLayerInk(id, ink, version: versions[id] ?? .distantPast) }
            finish()
        }
    }

    /// The grid's picture of the project, as the canvas shows it now (a
    /// few frames on, once the layers are laid down again).
    private func saveScrapThumbnail() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            // Not of a version only previewed.
            guard let self = self, let r = self.renderer, !r.hasPendingLoad, self.colorPreview == nil,
                  self.tonePreview == nil,
                  let s = self.library.stack(ofLayer: r.document.id) else { return }
            let id = s.id
            r.thumbnail(maxSide: 512) { [weak self] bytes, w, h in
                guard let self = self, let bytes = bytes else { return }
                self.library.saveThumbnail(id, bgra: bytes, width: w, height: h) { [weak self] in
                    self?.browser?.refresh()
                }
            }
        }
    }

    /// Writes the open layer's picture (see keepOpenLayerInk), then `done`
    /// (main queue) once every layer picture being written is.
    private func refreshLayerPicture(then done: @escaping () -> Void) {
        keepOpenLayerInk()
        whenPicturesWritten(done)
    }

    /// Before the open layer is left (or its picture read): its ink is
    /// kept by the renderer, to lie under or over the next layer at once,
    /// and its picture (black, alpha its ink) written in the background,
    /// if its strokes changed since either was.
    private func keepOpenLayerInk() {
        guard let r = renderer, !r.isRedrawing, !r.hasPendingLoad else { return }
        let doc = r.document
        guard let s = library.stack(ofLayer: doc.id), library.contains(doc.id) else { return }
        // A picture layer's picture is drawn from what it keeps, not from
        // its (empty) drawing.
        if s.node(doc.id)?.isPictureLayer == true { return }
        let id = doc.id, version = doc.modified, size = doc.canvasSize
        let pictureStale = (s.pictureOf[id] ?? .distantPast) < version
        let inkStale = (r.layerInkVersion(id) ?? .distantPast) < version
        guard pictureStale else {
            if inkStale { r.takeLayerInk(id, version: version) }
            return
        }
        picturesWriting += 1
        r.takeLayerInk(id, version: version) { [weak self] ink in
            guard let self = self else { return }
            guard let ink = ink else { self.pictureWritten(); return }
            self.writeLayerPicture(id, ink, version: version, width: size.width, height: size.height)
        }
    }

    /// Writes a layer's picture of `ink` (on a width x height canvas),
    /// made in the background, unless a newer one has been written since.
    /// The caller has counted it in picturesWriting.
    private func writeLayerPicture(_ id: UUID, _ ink: LayerCoverage, version: Date, width: Int, height: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let png = ink.isEmpty ? nil : LayerPictures.png(ink, width: width, height: height)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let s = self.library.stack(ofLayer: id), (s.pictureOf[id] ?? .distantPast) < version,
                      png != nil || ink.isEmpty else {
                    self.pictureWritten()
                    return
                }
                let written = { [weak self] in
                    self?.layersPanel?.forgetThumbnails()
                    self?.pictureWritten()
                }
                if let png = png {
                    self.library.saveLayerPicture(id, png: png, of: version, then: written)
                } else {
                    self.library.clearLayerPicture(id, of: version, then: written)
                }
            }
        }
    }

    private func pictureWritten() {
        picturesWriting = max(picturesWriting - 1, 0)
        picturesSettled()
    }

    /// With no picture being made or written: on to the next of the layers
    /// moved (each from the files the ones before left), or with none left
    /// to what waited for them all.
    private func picturesSettled() {
        while picturesWriting == 0, !movedPictures.isEmpty { makeMovedPicture(movedPictures.removeFirst()) }
        guard picturesWriting == 0, !afterPicturesWritten.isEmpty else { return }
        let waiting = afterPicturesWritten
        afterPicturesWritten.removeAll()
        waiting.forEach { $0() }
    }

    /// Runs `f` once every layer picture being made has been written.
    private func whenPicturesWritten(_ f: @escaping () -> Void) {
        if picturesWriting == 0 && movedPictures.isEmpty { f() } else { afterPicturesWritten.append(f) }
    }

    /// Waits for the color picker to settle before the other groups are
    /// laid down again in their new colors.
    private var recolorTimer: Timer?

    private func layerAction(_ action: GroupAction) {
        guard let r = renderer, var s = currentStack else { return }
        let open = r.latestDocument.id
        switch action {
        case .open(let id):
            // A picture layer, once open, floats when the canvas is tapped.
            guard id != open, !opening else { return }
            openDocument(id)
        case .mergeDown(let id):
            mergeDown(id)
        case .newLayer(let group):
            addLayer(in: group)
        case .newPatternLayer(let group):
            addLayer(in: group, pattern: true)
        case .newGroup:
            guard s.groups.count < ColorGroups.limit else { return }
            addLayer(in: nil)
        case .duplicateGroup(let id):
            closeLayersPanel { [weak self] in self?.duplicateGroup(id) }
        case .rename(let id, let name):
            library.renameRow(id, of: s.id, to: name)
            if r.latestDocument.id == id { r.latestDocument.name = name }
            refreshLayersButton()
        case .toggleHidden(let id):
            s.update(id) { $0.hidden.toggle() }
            commitStack(s, relayer: true)
        case .adjust(let id, let kind):
            // The list goes, so that the layer and the tray can be seen.
            closeLayersPanel { [weak self] in self?.startTone(kind, of: id) }
        case .clearTone(let id):
            changeTone(nil, of: id)
        case .setColor(let id, let rgb, let final):
            let before = s.capturedColors(name: "", withPlanning: true)
            s.update(id) { $0.color = rgb }
            noteColorChange(id.uuidString, before: before, after: s)
            s.modified = Date()
            library.writeStack(s)
            if s.group(of: open)?.id == id { r.inkColor = LayerStack.rgb(rgb) ?? r.inkColor }
            refreshLayersButton()
            // Laid again on the GPU from the ink it keeps: live as the
            // color is picked; the thumbnail once it settles.
            applyLayers()
            recolorTimer?.invalidate()
            recolorTimer = Timer.scheduledTimer(withTimeInterval: final ? 0 : 0.35, repeats: false) { [weak self] _ in
                self?.saveScrapThumbnail()
            }
        case .setOpacity(let id, let value):
            let before = s.capturedColors(name: "", withPlanning: true)
            s.update(id) { $0.opacity = min(max(value, 0), 1) }
            noteColorChange(id.uuidString + ".opacity", before: before, after: s)
            s.modified = Date()
            library.writeStack(s)
            applyLayers()
            recolorTimer?.invalidate()
            recolorTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
                self?.saveScrapThumbnail()
            }
        case .setCanvasColor(let rgb):
            let before = s.capturedColors(name: "", withPlanning: true)
            s.canvasColor = rgb
            noteColorChange("canvas", before: before, after: s)
            s.modified = Date()
            library.writeStack(s)
            r.canvasColor = s.paper
            refreshLayersButton()
            recolorTimer?.invalidate()
            recolorTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
                self?.saveScrapThumbnail()
            }
        case .move(let id, let slot):
            s.move(id, to: slot)
            commitStack(s, relayer: true)
        case .moveLayer(let id, let slot, let clipped):
            s.move(id, to: slot)
            s.update(id) { $0.clipped = clipped ? true : nil }
            commitStack(s, relayer: true)
        case .setClipping(let id, let on):
            // A clipping layer is clipped by nothing itself.
            s.update(id) { n in
                n.clipping = on ? true : nil
                if on { n.clipped = nil }
            }
            commitStack(s, relayer: true)
        case .setClipped(let id, let on):
            s.update(id) { $0.clipped = on ? true : nil }
            commitStack(s, relayer: true)
        case .delete(let id):
            deleteLayerRow(id, of: s)
        }
    }

    /// Keeps a changed list of layers; `relayer` when what shows under or
    /// over the canvas may have changed.
    private func commitStack(_ changed: LayerStack, relayer: Bool) {
        var s = changed
        s.tidyClips()
        s.modified = Date()
        library.writeStack(s)
        refreshLayersButton()
        if relayer { applyLayers(thenThumbnail: true) }
    }

    /// "Layer 4", "Color 2": the first number no row has.
    private static func unusedName(_ base: String, in s: LayerStack) -> String {
        var names = Set<String>()
        func walk(_ rows: [LayerNode]) { for r in rows { names.insert(r.name); walk(r.children) } }
        walk(s.rows)
        var n = 1
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// A new, empty layer, opened: at the top of `group`, or (nil) in a
    /// new color group of its own at the top of the list.
    private func addLayer(in group: UUID?, pattern: Bool = false) {
        guard let r = renderer, !opening, let s = currentStack else { return }
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        let open = r.latestDocument
        let size = open.size, scale = open.scale
        let name = Self.unusedName(pattern ? "Pattern" : "Layer", in: s)
        // The layer left is kept as ink, to show under the new one at once.
        keepOpenLayerInk()
        // (As finishing a placement may have changed it.)
        guard var stack = currentStack else { return }
        let doc = r.newDocument(scale: scale, name: name, size: size)
        // A pattern layer: a tile in the middle to start, repeated in a grid.
        if pattern { doc.pattern = PatternRepeat.starting(size: doc.size) }
        let slot: LayerSlot
        if let g = group, stack.node(g)?.isFolder == true {
            slot = LayerSlot(folder: g, index: 0)
        } else {
            let used = stack.groups.compactMap { $0.color }
            let g = LayerNode(id: UUID(), name: Self.unusedName("Color", in: stack), isFolder: true,
                              color: ColorGroups.nextColor(after: used))
            stack.insert(g, at: LayerSlot(folder: nil, index: 0))
            library.writeStack(stack)
            slot = LayerSlot(folder: g.id, index: 0)
        }
        library.addLayer(doc, to: stack.id, at: slot)
        savedAt[doc.id] = doc.modified
        afterLoad()
    }

    /// Duplicate, in a color group's menu: a copy of the group and its
    /// layers, in the same color, goes just above it (left of its chip).
    /// The open layer stays open.
    private func duplicateGroup(_ id: UUID) {
        guard let r = renderer, !opening, let now = currentStack, now.groups.contains(where: { $0.id == id })
        else { return }
        guard now.groups.count < ColorGroups.limit else {
            showMessage("Can't Duplicate", "A project has at most \(ColorGroups.limit) color groups.")
            return
        }
        finishPlacing(apply: true)
        // (As finishing a placement may have changed it.)
        guard let s = currentStack, let group = s.node(id) else { return }
        // Its files are copied, so the open layer's are brought up to date
        // first (with a guide's marks, if it is in the group).
        autosave(force: true, leaving: s.group(of: r.latestDocument.id)?.id == id)
        let project = s.id
        let name = ColorGroups.isDefaultName(group.name) ? Self.unusedName("Color", in: s) : "\(group.name) copy"
        // Nothing else is written or opened meanwhile.
        opening = true
        showBusy(0, "Duplicating")
        refreshLayerPicture { [weak self] in
            self?.whenCanvasSaved { [weak self] in
                self?.library.duplicateGroup(id, of: project, name: name) { [weak self] copy in
                    guard let self = self else { return }
                    self.opening = false
                    self.showBusy(nil, "")
                    guard copy != nil else {
                        self.showMessage("Could not duplicate", "The color group could not be copied.")
                        return
                    }
                    self.refreshLayersButton()
                    self.applyLayers(thenThumbnail: true)
                }
            }
        }
    }

    /// Delete, in the menu of a color group's chip: asked first.
    private func confirmDeleteGroup(_ id: UUID) {
        closeLayersPanel { [weak self] in
            let alert = UIAlertController(title: "Delete this color group and its layers?",
                                          message: "This can't be undone.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
                self?.layerAction(.delete(id))
            })
            self?.present(alert, animated: true)
        }
    }

    /// Runs `f` once a group's layers, if they are up, have closed.
    private func closeLayersPanel(then f: @escaping () -> Void) {
        guard let up = layersPanel, presentedViewController === up else { f(); return }
        up.dismiss(animated: true, completion: f)
    }

    /// Merge Down (confirmed in the list): the layer's ink is drawn onto
    /// the drawing layer under it (LayerStack.mergeTarget) as a placed
    /// picture, at the canvas's resolution, and the layer goes. A picture
    /// layer is drawn where it sits; a drawing layer from its picture. The
    /// layer under it opens; Undo there takes the marks back off it.
    private func mergeDown(_ id: UUID) {
        guard renderer != nil, !opening else { return }
        // A picture layer being moved is put down first (where it is left).
        finishPlacing(apply: true)
        guard let r = renderer, let s = currentStack, let node = s.node(id), !node.isFolder,
              let target = s.mergeTarget(of: id) else { return }
        let canvas = SIMD2<Float>(Float(s.width), Float(s.height))
        let size: SIMD2<Float>, place: LayerPlacement
        if let p = node.placement, let own = node.pictureSize {
            size = own * p.scale
            place = p
        } else {
            size = canvas
            place = LayerPlacement(center: canvas * 0.5, scale: 1, rotation: 0)
        }
        let picture = node.isPictureLayer
        let project = s.id
        // Its levels and threshold are made into the marks drawn, unless
        // the layer below has the same (it shows them through its own).
        let tone = node.tone == s.node(target)?.tone ? nil : node.tone
        func drop() {
            guard library.stack(project)?.node(id) != nil else { return }
            canvasSavedAt[id] = nil
            canvasSavedWet.remove(id)
            if inkCache?.id == id { inkCache = nil }
            library.deleteRow(id, of: project)
            refreshLayersButton()
            applyLayers(thenThumbnail: true)
        }
        func draw(_ ink: CGImage?) {
            guard let r = renderer, r.latestDocument.id == target else { return }
            // Project pixels to the canvas's below.
            let k = canvasPerProjectPixel
            if let ink = ink.map({ tone == nil ? $0 : LayerPictures.toned($0, tone) }), !r.placePicture(ink, center: place.middle * k, size: size * k, rotation: place.rotation) {
                showMessage("Can't Merge Down", "The layer could not be drawn onto the one below.")
                return
            }
            drop()
        }
        let merge = { [weak self] in
            guard let self = self else { return }
            if picture {
                self.readInk(id) { ink in draw(ink) }
            } else {
                // Its picture, written as it was left (an empty layer has
                // none), once it is.
                self.whenPicturesWritten { [weak self] in
                    self?.library.readLayerPictures([id]) { pictures in
                        DispatchQueue.main.async { draw(pictures[id]) }
                    }
                }
            }
        }
        if r.latestDocument.id == target {
            merge()
        } else {
            afterOpen = merge
            openDocument(target)
        }
    }

    /// Deletes a layer, or a group and all its layers. The project keeps
    /// a layer; when the open one goes, its neighbour opens.
    private func deleteLayerRow(_ id: UUID, of s: LayerStack) {
        guard let r = renderer, !opening, let node = s.node(id) else { return }
        let open = r.latestDocument.id
        let gone = Set(s.layerIDs.filter { $0 == id || (node.isFolder && s.isInside($0, id)) })
        let all = s.layerIDs
        let left = all.filter { !gone.contains($0) }
        guard !left.isEmpty else {
            showMessage("Can't delete", "A project keeps at least one layer.")
            return
        }
        for g in gone {
            canvasSavedAt[g] = nil
            canvasSavedWet.remove(g)
        }
        guard gone.contains(open) else {
            library.deleteRow(id, of: s.id)
            refreshLayersButton()
            applyLayers(thenThumbnail: true)
            return
        }
        // The layer below the open one, or else the one above.
        let i = all.firstIndex(of: open) ?? 0
        let next = all[(i + 1)...].first { !gone.contains($0) } ?? all[..<i].last { !gone.contains($0) } ?? left[0]
        // Not written again on the way to the next layer.
        savedAt[open] = .distantFuture
        library.deleteRow(id, of: s.id)
        openDocument(next)
    }

    // MARK: - Unassigned (a Photoshop file's layers in no group)

    /// The menu of Unassigned, beside +: each layer or folder in no group,
    /// to move into a group, make a group of, or delete; and the step
    /// that assigns them all at once.
    private func unassignedMenu() -> [UIMenuElement] {
        guard let s = currentStack, let items = s.unassigned, !items.isEmpty else { return [] }
        let groups = s.groups
        let room = s.groups.count < ColorGroups.limit
        let entries = items.map { item -> UIMenuElement in
            let moves = groups.map { g -> UIMenuElement in
                UIAction(title: g.name, image: Self.swatch(LayerStack.color(of: g))) { [weak self] _ in
                    self?.assignUnassigned(item.id, to: .group(g.id))
                }
            }
            let make = UIAction(title: "New Color Group", image: UIImage(systemName: "plus.square.on.square"),
                                attributes: room ? [] : .disabled) { [weak self] _ in
                self?.assignUnassigned(item.id, to: .newGroup)
            }
            let delete = UIAction(title: "Delete…", image: UIImage(systemName: "trash"), attributes: .destructive) {
                [weak self] _ in self?.confirmDeleteUnassigned(item)
            }
            return UIMenu(title: item.name.isEmpty ? "Untitled" : item.name, subtitle: Self.unassignedDetail(item),
                          image: UIImage(systemName: item.isFolder ? "folder" : "square"),
                          children: [UIMenu(title: "Move to Group", options: .displayInline, children: moves),
                                     make, delete])
        }
        let all = UIAction(title: "Assign to Groups…", image: UIImage(systemName: "checklist")) { [weak self] _ in
            self?.showAssigning()
        }
        return [UIMenu(title: "In no color group: kept, not shown or printed", options: .displayInline,
                       children: entries),
                UIMenu(options: .displayInline, children: [all])]
    }

    /// "Layer", "Folder · 3 layers".
    private static func unassignedDetail(_ item: LayerNode) -> String {
        guard item.isFolder else { return "Layer" }
        let n = LayerStack.layers(of: item).count
        return n == 1 ? "Folder · 1 layer" : "Folder · \(n) layers"
    }

    /// A round swatch of a color, for menus.
    private static func swatch(_ c: SIMD3<Float>) -> UIImage {
        let color = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        return UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
            let ring = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 18, height: 18))
            color.setFill()
            ring.fill()
            UIColor(white: 0.5, alpha: 0.6).setStroke()
            ring.lineWidth = 1
            ring.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Puts an unassigned item in a group, or makes a group of it.
    private func assignUnassigned(_ id: UUID, to choice: AssignLayersViewController.Choice) {
        guard var s = currentStack else { return }
        guard apply(choice, to: id, in: &s) else { return }
        commitStack(s, relayer: true)
    }

    /// One item's choice, on a list: false when nothing changed.
    private func apply(_ choice: AssignLayersViewController.Choice, to id: UUID, in s: inout LayerStack) -> Bool {
        switch choice {
        case .none:
            return false
        case .group(let g):
            return s.assign(id, toGroup: g)
        case .newGroup:
            let color = ColorGroups.nextColor(after: s.groups.compactMap { $0.color })
            return s.makeGroup(of: id, color: color)
        }
    }

    private func confirmDeleteUnassigned(_ item: LayerNode) {
        let name = item.name.isEmpty ? "Untitled" : item.name
        let alert = UIAlertController(title: "Delete \u{201C}\(name)\u{201D}?",
                                      message: item.isFolder ? "The folder and its layers are deleted." : nil,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self = self, let s = self.currentStack else { return }
            self.library.deleteUnassigned(item.id, of: s.id)
            self.refreshLayersButton()
        })
        present(alert, animated: true)
    }

    /// The first time a project from a Photoshop file with hex-named
    /// groups opens (with anything in no group): the step that assigns
    /// them. Shown once; what is left stays under Unassigned.
    private func offerAssigning() {
        guard currentStack?.assignPending == true else { return }
        // Once the grid has gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, self.currentStack?.assignPending == true, !self.opening,
                  self.presentedViewController == nil, self.browser?.view.isHidden != false else { return }
            self.showAssigning()
        }
    }

    /// Every unassigned item with a picture of its ink and a choice of
    /// group; Done applies the choices, Later leaves them all unassigned.
    private func showAssigning() {
        guard var s = currentStack, let items = s.unassigned, !items.isEmpty, presentedViewController == nil else {
            return
        }
        if s.assignPending == true {
            // Shown once, however it is closed.
            s.assignPending = nil
            library.writeStack(s)
        }
        let groups = s.groups.map { g -> AssignLayersViewController.Group in
            let c = LayerStack.color(of: g)
            return .init(id: g.id, name: g.name,
                         color: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
        }
        let rows = items.map { AssignLayersViewController.Item(id: $0.id, name: $0.name.isEmpty ? "Untitled" : $0.name,
                                                              detail: Self.unassignedDetail($0), folder: $0.isFolder) }
        let vc = AssignLayersViewController(items: rows, groups: groups,
                                            room: ColorGroups.limit - s.groups.count)
        vc.onDone = { [weak self] choices in
            guard let self = self, var s = self.currentStack else { return }
            var changed = false
            for item in rows {
                if let c = choices[item.id], self.apply(c, to: item.id, in: &s) { changed = true }
            }
            if changed { self.commitStack(s, relayer: true) }
        }
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
        // Pictures of each item's ink, as they are read.
        let w = s.width, h = s.height
        let k = min(1, 160 / Double(max(w, h, 1)))
        let tw = max(1, Int(Double(w) * k)), th = max(1, Int(Double(h) * k))
        let layers = items.map { (id: $0.id, layers: LayerStack.layers(of: $0)) }
        library.readLayerPictures(layers.flatMap { $0.layers.map(\.id) }) { pictures in
            var images: [UUID: UIImage] = [:]
            for item in layers {
                let shown = item.layers.compactMap { l in pictures[l.id].map { (image: $0, opacity: l.opacity) } }
                let px = LayerPictures.flatten(shown, width: tw, height: th)
                if let cg = LayerPictures.image(premultiplied: px, width: tw, height: th) {
                    images[item.id] = UIImage(cgImage: cg)
                }
            }
            DispatchQueue.main.async { [weak vc] in vc?.setPictures(images) }
        }
    }

    // MARK: - Active brushes

    /// The tray of active brushes (ActiveTray.swift): its dock is a section
    /// of the sidebar, and the tray itself lies in a layer over the
    /// sidebar and the canvas, so it can be dragged from one to the other.
    private func buildActiveTray() {
        active = ActiveSet.load()
        activeSets = SavedActiveSet.load()
        savedActive = active
        activeSection.translatesAutoresizingMaskIntoConstraints = false
        activeDock.translatesAutoresizingMaskIntoConstraints = false
        activeSection.contentView.addSubview(activeDock)
        activeTray.more.addTarget(self, action: #selector(activeSetsTapped), for: .touchUpInside)
        activeDock.addAction(UIAction { [weak self] _ in self?.dockActiveTray() }, for: .touchUpInside)
        let brushes = activeTray.brushList, colors = activeTray.colorList
        brushes.isMovable = { [weak self] v in v !== self?.toolTray }
        brushes.onHold = { [weak self, weak brushes] v in
            if let list = brushes { self?.beginReorder(list, at: v) }
        }
        brushes.onMove = { [weak self] from, to in
            guard let self = self, from < self.active.brushes.count, to < self.active.brushes.count else { return }
            self.active.brushes.insert(self.active.brushes.remove(at: from), at: to)
            self.saveActive()
        }
        brushes.onDelete = { [weak self] i in
            guard let self = self, i < self.active.brushes.count else { return }
            self.removeActive(self.active.brushes[i].id)
        }
        colors.onHold = { [weak self, weak colors] v in
            if let list = colors { self?.beginReorder(list, at: v) }
        }
        colors.onMove = { [weak self] from, to in
            guard let self = self, from < self.active.colors.count, to < self.active.colors.count else { return }
            self.active.colors.insert(self.active.colors.remove(at: from), at: to)
            self.activeChips.insert(self.activeChips.remove(at: from), at: to)
            self.saveActive()
        }
        colors.onDelete = { [weak self] i in
            guard let self = self, i < self.active.colors.count else { return }
            self.active.colors.remove(at: i)
            self.rebuildActive()
        }
        activeTrayPan.addTarget(self, action: #selector(activeTrayDragged(_:)))
        activeTrayPan.maximumNumberOfTouches = 1
        activeTrayPan.delegate = self
        activeTray.addGestureRecognizer(activeTrayPan)
        toolPull.addTarget(self, action: #selector(toolPulled(_:)))
        toolPull.maximumNumberOfTouches = 1
        toolPull.delegate = self
    }

    /// Once the sidebar is in place: the layer the tray lies in, from the
    /// top bar's bottom edge, over the sidebar.
    private func layActiveLayer(below panel: UIView) {
        activeLayer.clipsToBounds = true
        activeLayer.translatesAutoresizingMaskIntoConstraints = false
        activeTray.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activeLayer)
        activeLayer.addSubview(activeTray)
        let x = activeTray.leadingAnchor.constraint(equalTo: activeLayer.leadingAnchor)
        let y = activeTray.topAnchor.constraint(equalTo: activeLayer.topAnchor)
        activeX = x
        activeY = y
        activeDocked = [activeTray.leadingAnchor.constraint(equalTo: activeDock.leadingAnchor),
                        activeTray.topAnchor.constraint(equalTo: activeDock.topAnchor)]
        dockFollows = activeDock.heightAnchor.constraint(equalTo: activeTray.heightAnchor)
        dockAway = activeDock.heightAnchor.constraint(equalToConstant: ActiveDock.awayHeight)
        NSLayoutConstraint.activate([
            activeLayer.topAnchor.constraint(equalTo: panel.bottomAnchor),
            activeLayer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            activeLayer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            activeLayer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // Centred in the sidebar's column, as the settings are.
            activeDock.widthAnchor.constraint(equalToConstant: ActiveTrayView.width),
            activeDock.centerXAnchor.constraint(equalTo: activeSection.contentView.centerXAnchor),
            activeDock.topAnchor.constraint(equalTo: activeSection.contentView.topAnchor, constant: 4),
            activeDock.bottomAnchor.constraint(equalTo: activeSection.contentView.bottomAnchor, constant: -4),
        ])
        x.constant = CGFloat(active.x)
        y.constant = CGFloat(active.y)
        activeTray.floats = !active.docked
        placeActiveTray(docked: active.docked, dockOpen: false)
        rebuildActive()
    }

    private func saveActive() {
        guard active != savedActive else { return }
        active.save()
        savedActive = active
    }

    /// Lays the tray's brushes and colors out again (a brush that stays
    /// keeps its button).
    private func rebuildActive() {
        // A brush deleted since takes its place in the tray with it.
        let imported = Set(ImportedBrushes.shared.all().map(\.id))
        active.brushes.removeAll { a in
            if let i = a.imported { return !imported.contains(i.brush) }
            return !Self.toolOrder.contains(a.preset.kind)
        }
        for (id, b) in activeButtons where !active.brushes.contains(where: { $0.id == id }) {
            artHeights[ObjectIdentifier(b)] = nil
            artDrawn[ObjectIdentifier(b)] = nil
            activeButtons[id] = nil
            if activeInHand == id { activeInHand = nil }
        }
        let buttons = active.brushes.map { a -> UIButton in
            if let b = activeButtons[a.id] { return b }
            let b = makeActiveButton(a.id)
            activeButtons[a.id] = b
            return b
        }
        let list = activeTray.brushList
        let shown = list.items.filter { $0 !== toolTray }
        if shown.count != buttons.count || zip(shown, buttons).contains(where: { $0 !== $1 }) { list.setItems(buttons) }
        activeChips = []
        for (i, rgb) in active.colors.enumerated() {
            let b = ActiveTrayView.chip(rgb)
            b.accessibilityLabel = "Active color \(i + 1)"
            b.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Remove") { [weak self] _ in
                guard let self = self, let i = self.active.colors.firstIndex(of: rgb) else { return false }
                self.active.colors.remove(at: i)
                self.rebuildActive()
                return true
            }]
            b.addAction(UIAction { [weak self] _ in
                self?.endReorder()
                self?.applyActiveColor(rgb)
            }, for: .touchUpInside)
            activeChips.append(b)
        }
        activeTray.colorList.setItems(activeChips)
        activeTray.showParts(brushes: !buttons.isEmpty, colors: !activeChips.isEmpty)
        // Emptied by hand, it is no longer the set it was: that stays in
        // the list as it was when it was last put in the tray (or saved).
        if active.isEmpty { active.saved = nil }
        // Emptied over the canvas, it goes back to where it is filled.
        if active.isEmpty && !active.docked { dockActiveTray(showing: false) }
        saveActive()
        placeTray()
        updateToolPalette()
        view.setNeedsLayout()
    }

    private func makeActiveButton(_ id: UUID) -> UIButton {
        let b = makeArtButton(label: "Active brush", width: ActiveTrayView.width)
        b.configuration?.cornerStyle = .fixed
        b.configuration?.background.cornerRadius = 0
        b.accessibilityHint = "Tap again to show or hide its settings; hold to put the tray in order or take a brush out."
        b.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Remove") { [weak self] _ in
            self?.removeActive(id)
            return true
        }]
        b.addAction(UIAction { [weak self] _ in self?.activeButtonTapped(id) }, for: .touchUpInside)
        return b
    }

    /// Draws the tray's brushes for what they are now (called with the
    /// sidebar's own pictures, see refreshToolArt).
    private func refreshActiveArt() {
        for a in active.brushes {
            guard let b = activeButtons[a.id] else { continue }
            let on = brushActive && activeInHand == a.id
            b.accessibilityTraits = on ? [.button, .selected] : .button
            let id = ObjectIdentifier(b), color = activeColor(a)
            let c = color.map { "\(Int(($0.x * 63).rounded())),\(Int(($0.y * 63).rounded())),\(Int(($0.z * 63).rounded()))" } ?? "-"
            let key = "\(a.preset) \(a.imported.map { "\($0)" } ?? "") \(c) \(on) \(on && erasing)"
            guard artHeights[id] != nil, artDrawn[id] != key,
                  let image = activePicture(a, width: ActiveTrayView.width, inset: on ? 5 : 11, on: on) else { continue }
            artDrawn[id] = key
            b.configuration?.image = image.withRenderingMode(.alwaysOriginal)
            b.configuration?.background.backgroundColor = on ? UIColor.systemBlue.withAlphaComponent(0.3) : UIColor.clear
            artHeights[id]?.constant = image.size.height
            b.accessibilityLabel = "Active \(activeName(a))"
            b.largeContentTitle = b.accessibilityLabel
        }
        for (rgb, chip) in zip(active.colors, activeChips) { ActiveTrayView.ring(chip, on: isColorInUse(rgb)) }
    }

    private func activeName(_ a: ActiveBrush) -> String {
        if let i = a.imported {
            return "\(ImportedBrushes.shared.tip(i.brush)?.name ?? "brush"), size \(Self.percent(i.size)), opacity \(Self.percent(i.opacity))"
        }
        return "\(Self.toolNames[a.preset.kind] ?? "brush"), \(a.preset.summary)"
    }

    /// A brush's picture as the sidebar draws it, its tip (or its stroke's
    /// end) `inset` points from the right; an imported brush's stroke is on
    /// a slip of paper.
    private func activePicture(_ a: ActiveBrush, width: CGFloat, inset: CGFloat, on: Bool) -> UIImage? {
        let color = activeColor(a)
        if let i = a.imported {
            guard let e = ImportedBrushes.shared.entry(i.brush) else { return nil }
            let mark = markWidth(radius: BrushTip.diameter(slider: i.size, settings: e.settings) / 2)
            let stroke = ToolArt.preview(i.brush, name: e.tip.name, width: width, inset: inset + 2,
                                         color: Self.legibleOnPaper(color ?? .zero), selected: false,
                                         inverted: on && erasing, mark: mark,
                                         opacity: CGFloat(BrushTip.opacityLoad(slider: i.opacity, settings: e.settings)))
            return ActiveTrayView.onPaper(stroke)
        }
        let kind = a.preset.kind
        let pick = ToolArt.pick(kind, width: markWidth(radius: a.preset.radius))
        return ToolArt.strip(ToolArt.name(kind, index: pick.index), width: width, tipInset: inset, color: color,
                             flipped: on && erasing, scale: pick.scale, look: ToolArt.Look.of(a.preset))
    }

    /// A tool as it is set now, to go in the tray.
    private func activeCopy(of kind: ToolKind) -> ActiveBrush? {
        guard kind != .imported else { return currentImportedTip.flatMap { activeCopy(ofImported: $0.id) } }
        return preset(of: kind).map { ActiveBrush(preset: $0) }
    }

    private func activeCopy(ofImported id: String) -> ActiveBrush? {
        guard let e = ImportedBrushes.shared.entry(id), var p = preset(of: .imported) else { return nil }
        let inHand = currentTool == .imported && currentImportedTip?.id == id
        let sliders = ImportedBrushes.Preset(brush: id, size: inHand ? sizeScrub.value : e.sizeSlider,
                                             opacity: inHand ? loadScrub.value : e.opacitySlider)
        // (These two follow from the sliders and the brush.)
        p.radius = 0
        p.load = 0
        return ActiveBrush(preset: p, imported: sliders)
    }

    /// The active brush in hand keeps up with its settings.
    private func keepActiveBrush() {
        guard let id = activeInHand, let i = active.brushes.firstIndex(where: { $0.id == id }),
              active.brushes[i].preset.kind == currentTool, var now = activeCopy(of: currentTool),
              now.imported?.brush == active.brushes[i].imported?.brush else { return }
        now.id = id
        if now != active.brushes[i] { active.brushes[i] = now }
    }

    private func activeButtonTapped(_ id: UUID) {
        endReorder()
        if activeInHand == id && brushActive {
            // As a tool: its settings fold away and come back.
            optionsCollapsed.toggle()
            placeTray()
            updateToolPalette()
            return
        }
        guard let a = active.brushes.first(where: { $0.id == id }), prefs[a.preset.kind] != nil else { return }
        optionsCollapsed = true
        if let i = a.imported {
            guard let tip = ImportedBrushes.shared.tip(i.brush) else { return }
            ImportedBrushes.shared.setSliders(i.brush, size: i.size, opacity: i.opacity)
            currentImportedTip = tip
            prefs[.imported]?.color = a.preset.uiColor
            selectTool(.imported, active: id)
            prepareImported(i.brush)
        } else {
            setPrefs(from: a.preset)
            selectTool(a.preset.kind, active: id)
        }
    }

    /// Out of the tray; in hand, it goes on as the tool it is.
    private func removeActive(_ id: UUID) {
        guard let i = active.brushes.firstIndex(where: { $0.id == id }) else { return }
        active.brushes.remove(at: i)
        rebuildActive()
        // (While they jiggle, the tray closes up when that ends.)
        springLayout()
    }

    /// Adds a brush to the tray; its button there, or that of the same
    /// brush if it has it already. Nil if the tray is full.
    private func addActive(_ brush: ActiveBrush) -> UIView? {
        if let there = active.brushes.first(where: { $0.matches(brush) }) { return activeButtons[there.id] }
        guard active.brushes.count < ActiveSet.limit else {
            BriefNote.show("The active tray holds \(ActiveSet.limit) brushes. Hold one to take it out", in: view)
            return nil
        }
        active.brushes.append(brush)
        rebuildActive()
        return activeButtons[brush.id]
    }

    private func addActive(color rgb: [Float]) -> UIView? {
        if let i = active.colors.firstIndex(where: { ActiveSet.same($0, rgb) }) { return activeChips[i] }
        guard active.colors.count < ActiveSet.limit else {
            BriefNote.show("The active tray holds \(ActiveSet.limit) colors. Hold one to take it out", in: view)
            return nil
        }
        active.colors.append(rgb)
        rebuildActive()
        return activeChips.last
    }

    /// For VoiceOver, which can't pull one out.
    private func activeAction(_ brush: @escaping () -> ActiveBrush?) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: "Add to Active Brushes") { [weak self] _ in
            guard let self = self, let a = brush(), self.addActive(a) != nil else { return false }
            self.springLayout()
            return true
        }
    }

    // MARK: Sets of them

    /// The dots at the tray's foot: the set in the tray and the saved ones.
    @objc private func activeSetsTapped() {
        guard presentedViewController == nil else { return }
        endReorder()
        keepActiveBrush()
        let list = ActiveSetsViewController { [weak self] in
            self?.shownActiveSets() ?? .init(tray: .init(id: nil, brushes: [], colors: [], label: ""), isSaved: false, others: [])
        }
        list.onSave = { [weak self] in self?.saveActiveSet() }
        list.onNew = { [weak self] in self?.fillActiveTray(from: nil) }
        list.onUse = { [weak self] id in
            guard let self = self, let set = self.activeSets.first(where: { $0.id == id }) else { return }
            self.fillActiveTray(from: set)
        }
        list.onDelete = { [weak self] id in
            guard let self = self else { return }
            self.activeSets.removeAll { $0.id == id }
            SavedActiveSet.save(self.activeSets)
        }
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .popover
        if let pop = nav.popoverPresentationController {
            pop.sourceView = activeTray.more
            pop.sourceRect = activeTray.more.bounds
            // (The tray may float at the right of the screen.)
            pop.permittedArrowDirections = [.left, .right]
        }
        present(nav, animated: true)
    }

    private func shownActiveSets() -> ActiveSetsViewController.Shown {
        func row(_ id: UUID?, _ brushes: [ActiveBrush], _ colors: [[Float]]) -> ActiveSetsViewController.Row {
            // (An imported brush deleted since has no picture.)
            let there = brushes.compactMap { b in
                activePicture(b, width: 92, inset: 6, on: false).map { (name: activeName(b), image: ActiveTrayView.upright($0)) }
            }
            var label = there.map { $0.name }
            if !colors.isEmpty { label.append(colors.count == 1 ? "1 color" : "\(colors.count) colors") }
            return .init(id: id, brushes: there.map { $0.image }, colors: colors, label: label.joined(separator: "; "))
        }
        return .init(tray: row(active.saved, active.brushes, active.colors), isSaved: active.saved != nil && !active.isEmpty,
                     others: activeSets.filter { $0.id != active.saved }.map { row($0.id, $0.brushes, $0.colors) }.filter { !$0.isEmpty })
    }

    /// Saves what is in the tray as a set, the newest first.
    private func saveActiveSet() {
        guard active.saved == nil, !active.isEmpty else { return }
        let set = SavedActiveSet(brushes: active.brushes, colors: active.colors)
        activeSets.insert(set, at: 0)
        SavedActiveSet.save(activeSets)
        active.saved = set.id
        saveActive()
    }

    /// Puts a saved set in the tray, or empties it for a new one. The set
    /// that was there, if it is a saved one, is kept as it is now.
    private func fillActiveTray(from set: SavedActiveSet?) {
        endReorder()
        keepActiveBrush()
        if let id = active.saved {
            let now = SavedActiveSet(id: id, brushes: active.brushes, colors: active.colors)
            let at = activeSets.firstIndex { $0.id == id }
            if let at {
                activeSets[at] = now
            } else {
                activeSets.insert(now, at: 0)
            }
            SavedActiveSet.save(activeSets)
        }
        // A new one is filled from the sidebar.
        if set == nil && !active.docked { dockActiveTray() }
        active.brushes = set?.brushes ?? []
        active.colors = set?.colors ?? []
        active.saved = set?.id
        rebuildActive()
        springLayout()
    }

    // MARK: Pulling brushes and colors out

    /// What is being pulled: a brush to the right out of the sidebar, or a
    /// color down out of the top bar. It slides along stiffly at first;
    /// past `pullOut` it is out, follows the finger, and goes into the tray
    /// when let go.
    private struct Pull {
        var brush: ActiveBrush?
        var color: [Float]?
        var picture: UIView
        var home: CGPoint
        /// The button it is pulled from, empty until it is out.
        var source: UIView?
        var out = false
    }
    private static let pullOut: CGFloat = 44

    /// The brush under a point of the sidebar, and its picture's button.
    private func pullable(at p: CGPoint) -> (brush: ActiveBrush, view: UIView)? {
        guard let sidebar = sidebarView else { return nil }
        func on(_ v: UIView) -> Bool { v.window != nil && v.convert(v.bounds, to: sidebar).contains(p) }
        for (kind, b) in paletteButtons where on(b) { return activeCopy(of: kind).map { ($0, b) } }
        for kind in Self.toolOrder {
            guard let list = presetLists[kind], let shown = shownPresets[kind], on(list) else { continue }
            for (row, i) in zip(list.items, shown) where on(row) && i < presets.count {
                return (ActiveBrush(preset: presets[i]), row)
            }
        }
        for (id, b) in importedButtons where on(b) { return activeCopy(ofImported: id).map { ($0, b) } }
        for (preset, b) in importedPresetButtons where on(b) {
            guard var a = activeCopy(ofImported: preset.brush) else { return nil }
            a.imported = preset
            return (a, b)
        }
        return nil
    }

    @objc private func toolPulled(_ g: UIPanGestureRecognizer) {
        guard g.state == .began else { return pullMoved(g) }
        let t = g.translation(in: sidebarView), p = g.location(in: sidebarView)
        guard pulling == nil, let (brush, button) = pullable(at: CGPoint(x: p.x - t.x, y: p.y - t.y)) else { return }
        let home = button.convert(button.bounds, to: activeLayer)
        // The whole of the tool, most of it off the screen until it is
        // pulled out; an imported brush's slip of paper as it is.
        let whole = brush.imported == nil ? max(home.width, 190) : home.width
        let inHand = brushActive && activeInHand == nil && paletteButtons[currentTool] === button
        guard let image = activePicture(brush, width: whole, inset: inHand ? Self.tipOut : Self.tipIn, on: false) else { return }
        let picture = UIImageView(image: image)
        picture.frame = CGRect(x: home.maxX - image.size.width, y: home.midY - image.size.height / 2,
                               width: image.size.width, height: image.size.height)
        activeLayer.addSubview(picture)
        button.alpha = 0
        pulling = Pull(brush: brush, picture: picture, home: picture.center, source: button)
        lend(shadowTo: picture)
        UISelectionFeedbackGenerator().selectionChanged()
        pullMoved(g)
    }

    /// A color's drop comes away from its swatch.
    @objc private func colorPulled(_ g: UIPanGestureRecognizer) {
        guard g.state == .began else { return pullMoved(g) }
        guard pulling == nil, let (rgb, swatch) = pullableColor(g) else { return }
        let side = ActiveTrayView.chipSide
        let drop = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        drop.center = swatch.convert(CGPoint(x: swatch.bounds.midX, y: swatch.bounds.midY), to: view)
        drop.backgroundColor = ColorPresets.uiColor(rgb)
        drop.layer.cornerRadius = side / 2
        drop.layer.borderWidth = 1.5
        drop.layer.borderColor = UIColor(white: 1, alpha: 0.7).cgColor
        drop.isUserInteractionEnabled = false
        view.addSubview(drop)
        pulling = Pull(color: rgb, picture: drop, home: drop.center)
        lend(shadowTo: drop)
        UISelectionFeedbackGenerator().selectionChanged()
        pullMoved(g)
    }

    private func lend(shadowTo v: UIView) {
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.35
        v.layer.shadowRadius = 5
        v.layer.shadowOffset = CGSize(width: 0, height: 3)
    }

    private func pullMoved(_ g: UIPanGestureRecognizer) {
        guard var p = pulling else { return }
        let down = p.color != nil
        let t = g.translation(in: view), v = g.velocity(in: view)
        let along = down ? t.y : t.x
        switch g.state {
        case .began, .changed:
            // Pushed most of the way back in, it is in again.
            let out = along > (p.out ? Self.pullOut * 0.5 : Self.pullOut)
            if out != p.out {
                p.out = out
                pulling = p
                UIImpactFeedbackGenerator(style: out ? .medium : .light).impactOccurred()
                UIView.animate(withDuration: 0.2) { p.source?.alpha = out ? 1 : 0 }
            }
            let stiff = max(along, 0) * 0.7
            let to = out ? CGPoint(x: p.home.x + t.x, y: p.home.y + t.y)
                : down ? CGPoint(x: p.home.x, y: p.home.y + stiff) : CGPoint(x: p.home.x + stiff, y: p.home.y)
            UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
                p.picture.center = to
                p.picture.transform = out && down ? CGAffineTransform(scaleX: 1.25, y: 1.25) : .identity
            }
        case .ended:
            pulling = nil
            // A quick swipe counts too, however short.
            let speed = down ? v.y : v.x
            let out = p.out ? speed > -500 : along > 12 && speed > 350
            guard out else { return putBack(p) }
            UIView.animate(withDuration: 0.2) { p.source?.alpha = 1 }
            let had = active
            var target: UIView?
            if let brush = p.brush {
                target = addActive(brush)
            } else if let rgb = p.color {
                target = addActive(color: rgb)
            }
            if let target { land(p.picture, on: target, new: active != had) } else { putBack(p) }
        default:
            pulling = nil
            putBack(p)
        }
    }

    private func putBack(_ p: Pull) {
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            p.picture.center = p.home
            p.picture.transform = .identity
            if p.color != nil { p.picture.alpha = 0 }
        }, completion: { _ in
            p.source?.alpha = 1
            p.picture.removeFromSuperview()
        })
    }

    /// The tray makes room, and the picture flies into its place there.
    private func land(_ picture: UIView, on target: UIView, new: Bool) {
        if new { target.alpha = 0 }
        springLayout()
        let space: UIView = picture.superview ?? view
        let to = target.convert(target.bounds, to: space)
        let isBrush = picture is UIImageView
        // A brush lands with its tip on the tray's, the rest of it off the
        // tray's left edge.
        let scale = isBrush ? 0.85 : to.width / max(picture.bounds.width, 1)
        let center = isBrush ? CGPoint(x: to.maxX - picture.bounds.width * scale / 2, y: to.midY)
            : CGPoint(x: to.midX, y: to.midY)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            picture.center = center
            picture.transform = CGAffineTransform(scaleX: scale, y: scale)
        }, completion: { _ in
            UIView.animate(withDuration: 0.14, animations: {
                picture.alpha = 0
                target.alpha = 1
            }, completion: { _ in picture.removeFromSuperview() })
            self.activeTray.nudge()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        })
        // The dock may be off the screen, with the sidebar slid up or
        // hidden.
        let y = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: view).y
        guard let area = sidebarArea?.layoutFrame,
              (sidebarHidden && active.docked) || y < area.minY || y > area.maxY else { return }
        BriefNote.show(new ? "Added to the active brushes in the sidebar" : "Already in the active brushes in the sidebar", in: view)
    }

    // MARK: Moving the tray

    /// Over its dock (which it follows as the sidebar slides), or loose at
    /// activeX, activeY. The dock is as tall as the tray while it is there,
    /// or open for it.
    private func placeActiveTray(docked: Bool, dockOpen: Bool) {
        let loose = [activeX, activeY].compactMap { $0 }
        NSLayoutConstraint.deactivate(docked ? loose : activeDocked)
        NSLayoutConstraint.activate(docked ? activeDocked : loose)
        let open = docked || dockOpen
        // (The one goes before the other comes.)
        if open { dockAway?.isActive = false } else { dockFollows?.isActive = false }
        if open { dockFollows?.isActive = true } else { dockAway?.isActive = true }
        activeDock.look = docked ? .taken : dockOpen ? .open : .away
        activeTray.grip.accessibilityHint = docked ? "Drag it out over the canvas" : "Drag it back to the sidebar to dock it"
        activeTray.grip.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: docked ? "Move Over Canvas" : "Dock in Sidebar") { [weak self] _ in
                guard let self = self else { return false }
                if self.active.docked { self.floatActiveTray(at: CGPoint(x: Self.sidebarWidth + 24, y: 60)) } else { self.dockActiveTray() }
                return true
            },
        ]
        view.setNeedsLayout()
    }

    /// Where the tray can float: on the screen, clear of the sidebar (or,
    /// with that hidden, of the button that brings it back); one
    /// taller than the screen, anywhere from its top to its foot.
    private func clampedActivePlace(_ p: CGPoint) -> CGPoint {
        let room = activeLayer.bounds.size, size = activeTray.bounds.size, m: CGFloat = 8
        guard room.width > 0, room.height > 0 else { return p }
        let left = sidebarToggleX + SidebarToggle.size.width + m
        let slack = room.height - size.height - m
        return CGPoint(x: min(max(p.x, left), max(left, room.width - size.width - m)),
                       y: min(max(p.y, min(m, slack)), max(m, slack)))
    }

    /// Keeps a floating tray on the screen after a turn or resize, or as its
    /// settings open. Its own place is remembered for when there is room.
    private func layoutActiveTray() {
        guard !active.docked, activeDragStart == nil, reorderScope != .tray, let x = activeX, let y = activeY else { return }
        activeLayer.layoutIfNeeded()
        let p = clampedActivePlace(CGPoint(x: active.x, y: active.y))
        if abs(x.constant - p.x) > 0.5 { x.constant = p.x }
        if abs(y.constant - p.y) > 0.5 { y.constant = p.y }
    }

    /// Everything to its new place at once, springing.
    private func springLayout() {
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded()
        }
    }

    /// Dragged by its grip or any part of it but a setting. In its dock, a
    /// drag up or down (off the grip) slides the sidebar, as it does on the
    /// tools round it. Near the sidebar the dock opens, and takes the tray
    /// when it is let go there.
    @objc private func activeTrayDragged(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: activeLayer), v = g.velocity(in: activeLayer)
        if g.state == .began {
            let onGrip = !activeTray.grip.isHidden && g.location(in: activeTray).y - t.y < ActiveTrayView.gripHeight + 4
            activeSlidesSidebar = active.docked && (active.isEmpty || !onGrip && (v.x <= 0 || abs(v.y) > abs(v.x)))
        }
        if activeSlidesSidebar { return sidebarDragged(g) }
        guard let x = activeX, let y = activeY else { return }
        switch g.state {
        case .began:
            let from = activeTray.convert(CGPoint.zero, to: activeLayer)
            activeDragStart = from
            activeNearDock = active.docked
            x.constant = from.x + t.x
            y.constant = from.y + t.y
            placeActiveTray(docked: false, dockOpen: active.docked)
            activeTray.lift(true)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed:
            guard let from = activeDragStart else { return }
            x.constant = from.x + t.x
            y.constant = from.y + t.y
            // (With the sidebar hidden, right at the screen's edge.)
            let near = x.constant < (sidebarHidden ? 16 : Self.sidebarWidth * 0.6)
            guard near != activeNearDock else { return }
            activeNearDock = near
            if near { setSidebarHidden(false) }
            activeLayer.layoutIfNeeded()
            placeActiveTray(docked: false, dockOpen: near)
            UIImpactFeedbackGenerator(style: near ? .medium : .light).impactOccurred()
            springLayout()
        default:
            guard activeDragStart != nil else { return }
            activeDragStart = nil
            activeTray.lift(false)
            if activeNearDock {
                dockActiveTray()
            } else {
                // It carries on a little the way it was going.
                floatActiveTray(at: CGPoint(x: x.constant + v.x * 0.06, y: y.constant + v.y * 0.06))
            }
        }
    }

    /// `showing`: the sidebar comes back for it, if it is hidden.
    private func dockActiveTray(showing: Bool = true) {
        endReorder()
        if showing { setSidebarHidden(false) }
        activeDragStart = nil
        active.docked = true
        activeTray.floats = false
        placeActiveTray(docked: true, dockOpen: true)
        showSidebarParts()
        saveActive()
        showDock()
        springLayout()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func floatActiveTray(at p: CGPoint) {
        // (In the sidebar it was being put in order with the rest.)
        if active.docked { endReorder() }
        let q = clampedActivePlace(p)
        active.docked = false
        active.x = Double(q.x)
        active.y = Double(q.y)
        activeX?.constant = q.x
        activeY?.constant = q.y
        activeTray.floats = true
        placeActiveTray(docked: false, dockOpen: false)
        saveActive()
        springLayout()
    }

    /// Slides the sidebar just far enough to show the dock, when it is off
    /// the screen as the tray goes back to it.
    private func showDock() {
        guard let sidebar = sidebarView, let area = sidebarArea, let top = sidebarTop, sidebarHeld == nil,
              sidebarClip.bounds.height > 0 else { return }
        let dock = activeDock.convert(activeDock.bounds, to: sidebar)
        let height = activeTray.bounds.height
        // Still centred, with room for all of it: nothing is off the screen.
        if sidebarOffset == nil, sidebar.bounds.height - dock.height + height <= area.layoutFrame.height { return }
        let areaTop = area.layoutFrame.minY - sidebarClip.frame.minY
        let areaBottom = area.layoutFrame.maxY - sidebarClip.frame.minY
        var want = min(top.constant, areaBottom - dock.minY - height)
        want = max(want, areaTop - dock.minY)
        guard abs(want - top.constant) > 1 else { return }
        sidebarOffset = want
        UserDefaults.standard.set(Double(want), forKey: Self.sidebarOffsetKey)
    }

    /// Every brush takes its layer's color (see toolArtColor).
    private func activeColor(_ a: ActiveBrush) -> SIMD3<Float>? { toolArtColor }

    private func isColorInUse(_ rgb: [Float]) -> Bool {
        let c = toolArtColor
        return ActiveSet.same(rgb, [c.x, c.y, c.z])
    }

    /// A color in the tray tapped: the open layer's color group takes it
    /// (what the brush draws is in that color; Undo takes it back).
    private func applyActiveColor(_ rgb: [Float]) {
        guard editsEnabled, !opening, let r = renderer, let g = currentStack?.group(of: r.latestDocument.id) else { return }
        finishPlacing(apply: true)
        layerAction(.setColor(g.id, rgb, final: true))
    }

    /// The color under the finger as it is pulled down: a group's swatch in
    /// the top bar, or the canvas's.
    private func pullableColor(_ g: UIPanGestureRecognizer) -> (rgb: [Float], view: UIView)? {
        let t = g.translation(in: groupChips), p = g.location(in: groupChips)
        return groupChips.swatch(at: CGPoint(x: p.x - t.x, y: p.y - t.y)).map {
            (ToolPreset.components(of: $0.backgroundColor ?? .black), $0)
        }
    }

    private func prepareImported(_ id: String) { renderer?.prepareTip(id) }

    // MARK: - Imported brushes

    /// The imported brushes under the presets: hold one to put them in
    /// order or delete one (the tray is put away meanwhile).
    private func buildImportedSection() {
        // One sheet of paper behind them all, and behind the settings;
        // another, torn from further down, behind their presets.
        lay(importedList, on: PaperStrip(), in: importedSection)
        lay(importedPresetList, on: PaperStrip(from: 234), in: importedPresetSection)
        importedList.isMovable = { [weak self] v in v !== self?.toolTray }
        importedList.onHold = { [weak self] v in
            guard let self = self else { return }
            self.beginReorder(self.importedList, at: v)
        }
        importedList.onMove = { [weak self] _, _ in
            guard let self = self else { return }
            ImportedBrushes.shared.setOrder(self.importedList.items.compactMap { v in
                self.importedButtons.first { $0.value === v }?.key
            })
        }
        importedList.onDelete = { [weak self] i in
            guard let self = self else { return }
            // The list has taken the picture away; the brush goes only if
            // the user says so (else its picture comes back).
            let ids = ImportedBrushes.shared.all().map(\.id)
            let shown = Set(self.importedList.items.compactMap { v in self.importedButtons.first { $0.value === v }?.key })
            guard let id = ids.first(where: { !shown.contains($0) }) ?? (i < ids.count ? ids[i] : nil) else { return }
            self.askDeleteBrush(id)
        }
        importedPresetList.onMove = { [weak self] from, to in
            guard let self = self, from < self.importedPresetButtons.count, to < self.importedPresetButtons.count else { return }
            self.importedPresetButtons.insert(self.importedPresetButtons.remove(at: from), at: to)
            ImportedBrushes.shared.setPresetOrder(self.importedPresetButtons.map(\.preset))
        }
        importedPresetList.onDelete = { [weak self] i in
            guard let self = self, i < self.importedPresetButtons.count else { return }
            ImportedBrushes.shared.deletePreset(self.importedPresetButtons[i].preset)
            self.rebuildImportedPresets()
        }
        importedPresetList.onHold = { [weak self] v in
            guard let self = self else { return }
            self.beginReorder(self.importedPresetList, at: v)
        }
        importedSection.isHidden = true
        importedPresetSection.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(importedBrushesChanged(_:)),
                                               name: ImportedBrushes.didChange, object: nil)
    }

    /// A list of strokes on a sheet of paper that fills its section.
    private func lay(_ list: JiggleList, on paper: PaperStrip, in section: BarView) {
        list.stack.spacing = 0
        list.stack.alignment = .center
        section.translatesAutoresizingMaskIntoConstraints = false
        for v in [paper, list] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            section.contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            paper.topAnchor.constraint(equalTo: section.contentView.topAnchor),
            paper.bottomAnchor.constraint(equalTo: section.contentView.bottomAnchor),
            paper.leadingAnchor.constraint(equalTo: section.contentView.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo: section.contentView.trailingAnchor),
            list.topAnchor.constraint(equalTo: section.contentView.topAnchor, constant: Self.paperMargin),
            list.bottomAnchor.constraint(equalTo: section.contentView.bottomAnchor, constant: -Self.paperMargin),
            list.leadingAnchor.constraint(equalTo: section.contentView.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: section.contentView.trailingAnchor),
            list.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
        ])
    }

    /// A button for each imported brush, in their order (those there are
    /// kept); the section shows only when there are any.
    private func rebuildImportedButtons() {
        let tips = ImportedBrushes.shared.all()
        var kept: [String: UIButton] = [:]
        var buttons: [UIButton] = []
        for tip in tips {
            let b = importedButtons[tip.id] ?? {
                let b = makeArtButton(label: tip.name)
                // Square, so the stroke runs off the screen's edge.
                b.configuration?.cornerStyle = .fixed
                b.configuration?.background.cornerRadius = 0
                b.accessibilityHint = "Tap again to show or hide its settings; hold to put the brushes in order or delete one."
                let id = tip.id
                b.addAction(UIAction { [weak self] _ in self?.importedButtonTapped(id) }, for: .touchUpInside)
                b.accessibilityCustomActions = [activeAction { [weak self] in self?.activeCopy(ofImported: id) }]
                return b
            }()
            // (A picture the list took away and the user kept.)
            b.transform = .identity
            b.alpha = 1
            kept[tip.id] = b
            buttons.append(b)
        }
        for (id, b) in importedButtons where kept[id] == nil {
            artHeights[ObjectIdentifier(b)] = nil
            artDrawn[ObjectIdentifier(b)] = nil
        }
        importedButtons = kept
        let shown = importedList.items.filter { $0 !== toolTray }
        if shown.count != buttons.count || zip(shown, buttons).contains(where: { $0 !== $1 }) {
            importedList.setItems(buttons)
        }
        importedSection.isHidden = buttons.isEmpty
        rebuildImportedPresets()
        placeTray()
        updateToolPalette()
    }

    /// A button for each preset of the imported brushes, in their order
    /// (drawn by refreshToolArt); their sheet shows only when there are any.
    private func rebuildImportedPresets() {
        for (_, b) in importedPresetButtons {
            artHeights[ObjectIdentifier(b)] = nil
            artDrawn[ObjectIdentifier(b)] = nil
        }
        importedPresetButtons = ImportedBrushes.shared.presets().map { preset in
            let name = ImportedBrushes.shared.tip(preset.brush)?.name ?? ""
            let b = makeArtButton(label: "\(name) preset, size \(Self.percent(preset.size)), opacity \(Self.percent(preset.opacity))")
            b.configuration?.cornerStyle = .fixed
            b.configuration?.background.cornerRadius = 0
            b.accessibilityHint = "Hold to put the presets in order or delete them."
            b.addAction(UIAction { [weak self] _ in self?.applyImportedPreset(preset) }, for: .touchUpInside)
            return (preset, b)
        }
        importedPresetList.setItems(importedPresetButtons.map(\.button))
        importedPresetSection.isHidden = importedPresetButtons.isEmpty
        refreshToolArt()
        view.setNeedsLayout()
    }

    private static func percent(_ v: Float) -> String { "\(Int((v * 100).rounded()))%" }

    /// + in an imported brush's settings: the brush with its Size and
    /// Opacity, among the presets under the imported brushes.
    private func saveImportedPreset() {
        guard let tip = currentImportedTip else { return }
        let preset = ImportedBrushes.Preset(brush: tip.id, size: sizeScrub.value, opacity: loadScrub.value)
        let added = ImportedBrushes.shared.addPreset(preset)
        if added { rebuildImportedPresets() }
        // Its place may be off the screen, below a long list of brushes.
        view.layoutIfNeeded()
        guard let b = importedPresetButtons.first(where: { $0.preset == preset })?.button, let area = sidebarArea,
              !area.layoutFrame.contains(CGPoint(x: area.layoutFrame.midX, y: b.convert(b.bounds, to: view).midY)) else { return }
        BriefNote.show(added ? "Preset saved under the imported brushes" : "Already saved under the imported brushes", in: view)
    }

    /// Takes up a preset: its brush, with its sliders as the preset has
    /// them and its settings folded away.
    private func applyImportedPreset(_ preset: ImportedBrushes.Preset) {
        ImportedBrushes.shared.setSliders(preset.brush, size: preset.size, opacity: preset.opacity)
        selectImported(preset.brush, showingSettings: false)
    }

    private func importedButtonTapped(_ id: String) {
        if brushActive && activeInHand == nil && currentTool == .imported && currentImportedTip?.id == id {
            optionsCollapsed.toggle()
            placeTray()
            updateToolPalette()
            return
        }
        selectImported(id)
    }

    /// Takes up an imported brush, its settings showing (folded away for a
    /// preset).
    private func selectImported(_ id: String, showingSettings: Bool = true) {
        guard let tip = ImportedBrushes.shared.tip(id) else { return }
        currentImportedTip = tip
        optionsCollapsed = !showingSettings
        selectTool(.imported)
        renderer?.prepareTip(id)
    }

    /// Brushes were imported or deleted, or found their images (those under
    /// "ids"): they are read again, and the one in hand follows. Strokes
    /// already drawn stay as they were drawn.
    @objc private func importedBrushesChanged(_ note: Notification) {
        for id in note.userInfo?["ids"] as? [String] ?? [] {
            renderer?.forgetTip(id)
        }
        if let tip = currentImportedTip {
            currentImportedTip = ImportedBrushes.shared.all().contains { $0.id == tip.id } ? ImportedBrushes.shared.tip(tip.id) : nil
            if currentTool == .imported {
                if currentImportedTip == nil {
                    selectTool(.ink)
                } else {
                    showTipName(!tipNameLabel.isHidden)
                    pushTool()
                }
            }
        }
        rebuildImportedButtons()
        rebuildActive()
    }

    private func askDeleteBrush(_ id: String) {
        guard let tip = ImportedBrushes.shared.tip(id), presentedViewController == nil else {
            rebuildImportedButtons()
            return
        }
        let presets = ImportedBrushes.shared.presets().contains { $0.brush == id }
        let alert = UIAlertController(title: "Delete “\(tip.name)”?",
                                      message: "Drawings made with it redraw its strokes with a plain round tip."
                                          + (presets ? " Its presets are deleted too." : ""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.rebuildImportedButtons() })
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in ImportedBrushes.shared.delete(id) })
        present(alert, animated: true)
    }

    /// The Import Brush sheet (the menu, or brush files sent from another
    /// app: `urls`, the app's own copies, are added to it, up already or
    /// not). `names`: the files' own names.
    private func showImportBrushSheet(adding urls: [URL] = [], names: [String]? = nil) {
        if let sheet = importSheet, sheet.presentingViewController != nil {
            sheet.add(urls, names: names, removeAfter: true)
            return
        }
        guard presentedViewController == nil else {
            for u in urls { try? FileManager.default.removeItem(at: u) }
            return
        }
        // Every brush lays black ink; the layer's color group colors it.
        let color = prefs[.imported]?.color ?? .black
        let ink = renderer?.inkColor
        let sheet = ImportBrushViewController(store: .shared,
                                              preparePaper: { r in if let ink { r.inkColor = ink } }) { [weak self] tip, radius, load in
            var t = ToolState(kind: .imported, radius: radius, load: load, color: Self.linear(color))
            if let p = self?.prefs[.imported] {
                t = ToolState(kind: .imported, radius: radius, load: load, water: p.water, presence: p.presence,
                              paintDensity: p.paintDensity, color: Self.linear(p.color))
            }
            t.tip = tip
            return t
        }
        sheet.preferredContentSize = ImportBrushViewController.size(in: view.bounds.size)
        sheet.onImported = { [weak self] ids in self?.brushesImported(ids) }
        importSheet = sheet
        present(sheet, animated: true)
        sheet.add(urls, names: names, removeAfter: true)
    }

    /// The sheet imported these: the first is taken up.
    private func brushesImported(_ ids: [String]) {
        rebuildImportedButtons()
        guard let first = ids.first, let tip = ImportedBrushes.shared.tip(first) else { return }
        selectImported(first)
        let lacking = ids.contains { ImportBrushViewController.lacking(ImportedBrushes.shared.entry($0)) != nil }
        BriefNote.show((ids.count == 1 ? "Imported “\(tip.name)”" : "Imported \(ids.count) brushes")
                       + (lacking ? "\nSome textures are missing: add the texture library in Import Brush" : ""), in: view)
    }

    // MARK: - Importing Photoshop files

    private func askImportPhotoshop() {
        guard presentedViewController == nil, !opening else { return }
        var types = [UTType("com.adobe.photoshop-image"), UTType(filenameExtension: "psd"),
                     UTType(filenameExtension: "psb")].compactMap { $0 }
        if types.isEmpty { types = [.image] }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    /// Imports the files other apps have sent, one at a time, once
    /// nothing else is opening or importing. The card with the progress
    /// shows from the moment one arrives, while it is still copied in.
    @objc private func incomingFileArrived() {
        guard let first = IncomingFiles.pending.first else {
            // Another window took it: its card here is over.
            if !importing { hideImportProgress() }
            return
        }
        guard first.ready else {
            // Its copy tells when it is in (`IncomingFiles.arrived` again).
            if !importing { showImportProgress(first.name, .copying, first.copied) }
            return
        }
        // (Nor while a message is up: the next file waits for it to be read;
        // nor, unless it is a brush for it, while the Import Brush sheet is.)
        let brush = first.ext == "brush" || first.ext == "brushset"
        guard renderer != nil, !opening, !importing, !(presentedViewController is UIAlertController),
              importSheet?.finishing != true, brush || importSheet?.presentingViewController == nil else {
            if !importing { showImportProgress(first.name, .waiting, 0) }
            guard !incomingRetry else { return }
            incomingRetry = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.incomingRetry = false
                self?.incomingFileArrived()
            }
            return
        }
        guard let item = IncomingFiles.take() else { return }
        Self.removeInboxCopy(item.original)
        let shown = item.ext.isEmpty ? item.name : "\(item.name).\(item.ext)"
        // Procreate brushes go to the Import Brush sheet, to be tried there.
        if brush {
            hideImportProgress()
            if let sheet = importSheet, sheet.presentingViewController != nil, item.copy == nil {
                let alert = UIAlertController(title: "Could not add the brush",
                                              message: "Floodfill could not read “\(shown)”." + (item.failure.map { " \($0)" } ?? ""),
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                sheet.present(alert, animated: true)
            } else if let copy = item.copy {
                if importSheet?.presentingViewController == nil, presentedViewController != nil { dismiss(animated: false) }
                showImportBrushSheet(adding: [copy], names: [shown])
            }
            if item.copy != nil || importSheet?.presentingViewController != nil {
                DispatchQueue.main.async { [weak self] in self?.incomingFileArrived() }
                return
            }
        }
        // A menu or sheet left open would stand in the way of a message or
        // of opening it.
        if presentedViewController != nil { dismiss(animated: false) }
        guard let copy = item.copy else {
            hideImportProgress()
            showMessage("Could not import", "Floodfill could not read “\(shown)”."
                        + (item.failure.map { " \($0)" } ?? ""))
            incomingFileArrived()
            return
        }
        // Known by its first bytes, not its name.
        guard IncomingFiles.isPhotoshop(copy) else {
            try? FileManager.default.removeItem(at: copy)
            hideImportProgress()
            showMessage("Could not import", "“\(shown)” is not a Photoshop file or a Procreate brush. Floodfill opens Photoshop files (.psd) and Procreate brushes (.brush, .brushset) from other apps.")
            incomingFileArrived()
            return
        }
        importPhotoshop(at: copy, name: item.name, removeAfter: true)
    }

    /// A file from another app is being copied in: its share on the card.
    @objc private func incomingFileCopying() {
        guard !importing, let first = IncomingFiles.pending.first, !first.ready else { return }
        showImportProgress(first.name, .copying, first.copied)
    }

    /// Shows the import card (made for `name` if it is not up, or is up
    /// for another file) at `step`, `share` of the way through it.
    private func showImportProgress(_ name: String, _ step: ImportProgressView.Step, _ share: Double) {
        if let card = importProgress, card.name != name {
            card.removeFromSuperview()
            importProgress = nil
        }
        let card: ImportProgressView
        if let existing = importProgress {
            card = existing
        } else {
            card = ImportProgressView(name: name)
            card.frame = view.bounds
            card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            card.alpha = 0
            view.addSubview(card)
            UIView.animate(withDuration: 0.15) { card.alpha = 1 }
            importProgress = card
        }
        view.bringSubviewToFront(card)
        card.show(step, share)
    }

    private func hideImportProgress() {
        guard let card = importProgress else { return }
        importProgress = nil
        UIView.animate(withDuration: 0.2, animations: { card.alpha = 0 }) { _ in card.removeFromSuperview() }
    }

    /// iPadOS hands Floodfill a copy of a shared file in Documents/Inbox;
    /// once read, the copy is not needed.
    private static func removeInboxCopy(_ url: URL) {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        // Resolved, so /private/var and /var compare alike.
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path
        guard url.resolvingSymlinksInPath().path.hasPrefix(inbox + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Open Image

    /// The Files picker open for Open Image (not Import PSD).
    fileprivate weak var imagePicker: UIDocumentPickerViewController?

    private func askOpenImage() {
        guard presentedViewController == nil, !opening, !importing else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        imagePicker = picker
        present(picker, animated: true)
    }

    /// Open Image: a new project the image's size, at its resolution (300
    /// dpi when it gives none), or smaller when it doesn't fit this iPad,
    /// holding it as an image layer that fills the page; then opened.
    fileprivate func openImage(at url: URL) {
        guard renderer != nil, !opening, !importing else { return }
        importing = true
        let name = url.deletingPathExtension().lastPathComponent
        browser?.setBusy("Reading \(name)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if access { url.stopAccessingSecurityScopedResource() }
            Self.removeInboxCopy(url)
            var dpi: Float = 0
            if let d = data, let source = CGImageSourceCreateWithData(d as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
                dpi = Float((props[kCGImagePropertyDPIWidth as String] as? Double) ?? 0)
            }
            let kept = data.flatMap { UIImage(data: $0) }.flatMap { PictureLayers.original($0) }
            let ink = kept.flatMap { PictureLayers.ink(original: $0.png) }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.importing = false
                self.browser?.setBusy(nil)
                guard let kept = kept, let ink = ink else {
                    self.showMessage("Can't Open Image", "This image could not be read.")
                    return
                }
                self.createImageProject(name: name, original: kept.png, ink: ink, width: kept.width,
                                        height: kept.height, dpi: dpi >= 36 ? dpi : 300)
            }
        }
    }

    private func createImageProject(name: String, original: Data, ink: CGImage, width: Int, height: Int,
                                    dpi: Float) {
        guard let r = renderer, !opening else { return }
        finishPlacing(apply: true)
        autosave(force: true, leaving: true)
        refreshLayerPicture { [weak self] in
            self?.whenCanvasSaved { [weak self] in
                guard let self = self, !self.opening else { return }
                // At its own size when it fits this iPad; smaller when it
                // doesn't (as an imported Photoshop file).
                let reference = Self.projectScale(dpi: dpi)
                let pixels = SIMD2<Float>(Float(width), Float(height))
                let size = pixels / reference
                var scale = reference
                while scale > 0.25 {
                    let c = StrokeDocument.canvasSize(size: size, scale: scale)
                    if self.canvasFits(width: c.width, height: c.height) { break }
                    scale *= 0.8
                }
                let c = StrokeDocument.canvasSize(size: size, scale: scale)
                let canvas = SIMD2<Float>(Float(c.width), Float(c.height))
                let fill = min(canvas.x / pixels.x, canvas.y / pixels.y)
                let image = ImageLayer(width: width, height: height,
                                       placement: LayerPlacement(center: canvas * 0.5, scale: fill, rotation: 0))
                let layer = self.library.createImageProject(
                    name: name.isEmpty ? self.library.nextName() : name, size: size, scale: scale, dpi: dpi,
                    units: .inches, surface: Self.paperSurface, image: image, original: original)
                layer.dryTime = r.document.currentDryTime
                self.savedAt[layer.id] = layer.modified
                self.inkCache = (layer.id, ink)
                r.load(layer)
                self.afterLoad()
                self.hideBrowser()
            }
        }
    }

    /// Reads a Photoshop file and makes a layered scrap of it, then opens it.
    /// `name`: the scrap's name (the file's own, by default); `removeAfter`:
    /// the file is Floodfill’s own copy, deleted once read.
    fileprivate func importPhotoshop(at url: URL, name: String? = nil, removeAfter: Bool = false) {
        guard renderer != nil, !opening, !importing else {
            if removeAfter { try? FileManager.default.removeItem(at: url) }
            return
        }
        importing = true
        let name = name ?? url.deletingPathExtension().lastPathComponent
        showImportProgress(name, .reading, 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            let result = Result {
                try PSDFile.read(try Data(contentsOf: url, options: .mappedIfSafe)) { share in
                    DispatchQueue.main.async { self?.importProgress?.show(.reading, share) }
                }
            }
            if access { url.stopAccessingSecurityScopedResource() }
            if removeAfter { try? FileManager.default.removeItem(at: url) }
            Self.removeInboxCopy(url)
            DispatchQueue.main.async { self?.finishImport(result, name: name) }
        }
    }

    private func finishImport(_ result: Result<PSDPicture, Error>, name: String) {
        let picture: PSDPicture
        switch result {
        case .success(let p):
            picture = p
        case .failure(let error):
            importing = false
            hideImportProgress()
            var reason = "The file could not be read."
            if case PSDFile.Failure.unreadable(let why)? = error as? PSDFile.Failure, !why.isEmpty { reason = why }
            if case PSDFile.Failure.tooLarge? = error as? PSDFile.Failure {
                reason = "The picture is larger than Floodfill can open."
            }
            showMessage("Could not import", reason)
            return
        }
        // At its own size when it fits this iPad; smaller when it doesn't.
        // At the file's resolution (300 dpi when it gives none); brushes
        // are sized as in a new project at that resolution.
        let dpi: Float = picture.resolution > 0 ? picture.resolution : 300
        let reference = Self.projectScale(dpi: dpi)
        let size = SIMD2<Float>(Float(picture.width), Float(picture.height)) / reference
        var scale = reference
        while scale > 0.25 {
            let c = StrokeDocument.canvasSize(size: size, scale: scale)
            if canvasFits(width: c.width, height: c.height) { break }
            scale *= 0.8
        }
        let hadBlendModes = picture.hadBlendModes
        importProgress?.show(.layers, 0)
        library.importPicture(picture, name: name.isEmpty ? library.nextName() : name, reference: reference,
                              scale: scale, surface: Self.paperSurface, dpi: dpi, memory: availableMemory,
                              progress: { [weak self] p in
            self?.importProgress?.show(.layers, p)
        }, completion: { [weak self] id, merged in
            guard let self = self else { return }
            self.importing = false
            self.browser?.refresh()
            guard let id = id else {
                self.hideImportProgress()
                self.showMessage("Could not import", "The file holds no layers Floodfill can read.")
                return
            }
            // Its opening goes on the card too, which goes once it is open.
            self.importOpening = true
            self.browserOpen(id)
            if !self.opening {
                self.importOpening = false
                self.hideImportProgress()
            }
            var notes: [String] = []
            if merged > 0 {
                notes.append("The file has more than \(ColorGroups.limit) groups; the last \(merged + 1) were merged into one color group.")
            }
            if hadBlendModes {
                notes.append("Some layers use a blend mode other than Normal. Floodfill shows and exports them as Normal.")
            }
            if !notes.isEmpty { self.showMessage("Imported", notes.joined(separator: "\n\n")) }
        })
    }

    // MARK: - Export

    /// Exports the open project (see exportProject).
    private func export(_ format: ExportFormat, from source: UIView) {
        finishPlacing(apply: true)
        guard let id = currentStack?.id else { return }
        exportProject(id, format: format, from: source)
    }

    /// Exports a project from its layers' pictures (the open layer's
    /// brought up to date first), without opening it: see ProjectExport.
    private func exportProject(_ id: UUID, format: ExportFormat, from source: UIView) {
        guard !opening else { return }
        menuButton.isEnabled = false
        browser?.setBusy("Preparing export")
        let done: ([URL]?) -> Void = { [weak self, weak source] urls in
            guard let self = self else { return }
            self.menuButton.isEnabled = true
            self.browser?.setBusy(nil)
            guard let urls = urls, !urls.isEmpty else { self.showExportFailure(); return }
            self.share(urls, from: source ?? self.view)
        }
        autosave(force: true)
        refreshLayerPicture { [weak self] in
            guard let self = self, let s = self.library.stack(id) else { done(nil); return }
            let name = self.library.entry(id)?.name ?? "Floodfill"
            self.library.readLayerPictures(s.layerIDs) { pictures in
                let urls = ProjectExport.write(s, name: name, pictures: pictures, format: format)
                DispatchQueue.main.async { done(urls) }
            }
        }
    }

    /// Offers exported files to share or save.
    private func share(_ urls: [URL], from source: UIView) {
        let share = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        share.popoverPresentationController?.sourceView = source
        share.popoverPresentationController?.sourceRect = source.bounds
        present(share, animated: true)
    }

    private func showExportFailure() {
        let alert = UIAlertController(title: "Export failed", message: "The image could not be written.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

extension CanvasViewController: UIPencilInteractionDelegate {
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        pencilDoubleTapped()
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        pencilDoubleTapped()
    }
}

/// Canvas settings, shown as a popover under the Canvas button: a tab per
/// kind of setting (background, scale), each with its own page of controls.
/// The controls belong to the canvas view controller; this only lays them
/// out. Add a tab by passing another (title, page).
extension CanvasViewController: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.canLoadObjects(ofClass: UIImage.self)
            || session.hasItemsConforming(toTypeIdentifiers: FontLibrary.types.map { $0.identifier })
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: editsEnabled && canvasShowing && presentedViewController == nil ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        // Font files go into the font library.
        let fontTypes = FontLibrary.types.map { $0.identifier }
        let fonts = session.items.compactMap { item -> (NSItemProvider, String)? in
            let p = item.itemProvider
            guard let type = p.registeredTypeIdentifiers.first(where: { t in
                fontTypes.contains(t) || (UTType(t)?.conforms(to: .font) ?? false)
            }) else { return nil }
            return (p, type)
        }
        if !fonts.isEmpty {
            var added: [String] = [], failed: [String] = [], left = fonts.count
            for (p, type) in fonts {
                let name = (p.suggestedName ?? "Font") + "." + (UTType(type)?.preferredFilenameExtension ?? "otf")
                _ = p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    DispatchQueue.main.async {
                        let names = data.map { FontLibrary.shared.importFont(data: $0, name: name) } ?? []
                        if names.isEmpty { failed.append(name) } else { added += names }
                        left -= 1
                        if left == 0 { self.reportFonts(added: added, failed: failed) }
                    }
                }
            }
            return
        }
        let point = session.location(in: interaction.view ?? view)
        // Delivered on the main queue.
        _ = session.loadObjects(ofClass: UIImage.self) { [weak self] items in
            let images = items.compactMap { $0 as? UIImage }
            guard let self = self, let image = images.first else { return }
            if self.referenceOverlay.isShown {
                self.addReferences(images, at: point)
            } else {
                self.placeImage(image, at: point)
            }
        }
    }
}

extension CanvasViewController: UIGestureRecognizerDelegate {
    // A resting palm is not a finger: skip contacts far broader than a
    // fingertip.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // (Only scrolling, which comes with no touch.)
        if g === sidebarScroll { return false }
        if g === sidebarPan || g === toolPull || g === activeTrayPan || isColorPull(g) { return slidesSidebar(touch) }
        // The stamp's own touches (on it, or the Pencil) are the stamp's.
        if stampMode && stampOverlay.claims(touch) { return false }
        // So are a reference image's, once it is picked.
        if referenceOverlay.claims(touch) { return false }
        // A palm resting while the Pencil draws does not slide the page.
        guard g === panGesture else { return true }
        return touch.majorRadius - touch.majorRadiusTolerance < 55
    }

    private func isColorPull(_ g: UIGestureRecognizer) -> Bool { colorPulls.contains { $0 === g } }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        // A brush comes out of the sidebar to the right, a color out of the
        // top bar downwards; any other way, the drag is something else.
        if let pan = g as? UIPanGestureRecognizer, g === toolPull || isColorPull(g) {
            guard canvasView?.isDrawing != true, reorderScope == nil, pulling == nil else { return false }
            let v = pan.velocity(in: view)
            if g === toolPull {
                let t = pan.translation(in: sidebarView), p = pan.location(in: sidebarView)
                return v.x > abs(v.y) * 1.2 && pullable(at: CGPoint(x: p.x - t.x, y: p.y - t.y)) != nil
            }
            return v.y > abs(v.x) && pullableColor(pan) != nil
        }
        if g === activeTrayPan { return canvasView?.isDrawing != true }
        if g === sidebarScroll { return canvasView?.isDrawing != true && pointsAtSidebar(g) }
        if g === panGesture {
            // One finger slides the page except with the move or cut tool,
            // where it drags or cuts (setMode asks for two there); two
            // fingers always slide it. Never while the Pencil draws or drags.
            guard canvasView?.isDrawing != true, renderer?.isMoving != true else { return false }
            return g.numberOfTouches >= 2 || (!moveMode && !cutMode)
        }
        // The page doesn't turn, nor the sidebar slide, while the Pencil draws.
        if g === twistGesture || g === sidebarPan { return canvasView?.isDrawing != true }
        return true
    }

    // Two fingers turn and slide the page at once.
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === panGesture && other === twistGesture) || (g === twistGesture && other === panGesture)
    }
}

/// A sidebar button (Move, Cut, a tool), rounded by a mask on its layer
/// so nothing the button styles itself with can square it off; with
/// `squareBottom` only its top corners are round (it meets the tray).
final class SidebarButton: UIButton {
    var corner: CGFloat = 10 { didSet { setNeedsLayout() } }
    var squareBottom = false { didSet { if squareBottom != oldValue { setNeedsLayout() } } }
    private let shape = CAShapeLayer()

    override func layoutSubviews() {
        super.layoutSubviews()
        let corners: UIRectCorner = squareBottom ? [.topLeft, .topRight] : .allCorners
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = UIBezierPath(roundedRect: bounds, byRoundingCorners: corners,
                                  cornerRadii: CGSize(width: corner, height: corner)).cgPath
        CATransaction.commit()
        if layer.mask !== shape { layer.mask = shape }
    }
}

/// A view that takes no touches itself, only its subviews do (the space
/// the sidebar slides in, over the canvas).
/// A view that says when it has laid out its subviews.
final class LayoutReportingView: UIView {
    var onLayout: (() -> Void)?
    /// Touches that land on the view itself (not on one of its subviews)
    /// go through to what lies under it.
    var passesTouches = false

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return passesTouches && hit === self ? nil : hit
    }
}

final class PassThroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// A group of the top bar's or sidebar's controls, with no tray of its
/// own: the controls sit on the gutter around the canvas, in their dark
/// appearance. Subviews go in `contentView` (itself). `fill` is the
/// color of the trays that remain (the selected tool's settings, the
/// color wheel).
final class BarView: UIView {
    static let fill = UIColor(white: 0.25, alpha: 0.97)

    var contentView: UIView { self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

extension CanvasViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if controller === imagePicker {
            imagePicker = nil
            openImage(at: url)
        } else {
            importPhotoshop(at: url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if controller === imagePicker { imagePicker = nil }
    }
}

/// A card over everything while a Photoshop file comes in: its name, the
/// step it is at and one bar for the whole import (copying the file in,
/// reading it, making its layers, opening it). The bar never goes back.
/// It takes the touches under it meanwhile.
final class ImportProgressView: UIView {
    enum Step {
        case copying, waiting, reading, layers, opening

        /// The part of the bar the step fills.
        var range: ClosedRange<Double> {
            switch self {
            case .copying: return 0...0.1
            case .waiting: return 0.1...0.1
            case .reading: return 0.1...0.4
            case .layers: return 0.4...0.9
            case .opening: return 0.9...1
            }
        }

        var title: String {
            switch self {
            case .copying: return "Copying the file"
            case .waiting: return "Waiting to import"
            case .reading: return "Reading its layers"
            case .layers: return "Making the layers"
            case .opening: return "Opening"
            }
        }
    }

    private(set) var step: Step = .copying
    /// The file's name, as shown.
    let name: String
    private let card = UIView()
    private let nameLabel = UILabel()
    private let stepLabel = UILabel()
    private let percentLabel = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private var shown: Double = 0

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0, alpha: 0.45)
        card.backgroundColor = UIColor(white: 0.13, alpha: 0.96)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        nameLabel.text = "Importing “\(name)”"
        nameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingMiddle
        stepLabel.font = .systemFont(ofSize: 15)
        stepLabel.textColor = UIColor(white: 0.75, alpha: 1)
        percentLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        percentLabel.textColor = UIColor(white: 0.75, alpha: 1)
        percentLabel.textAlignment = .right
        bar.progressTintColor = .white
        bar.trackTintColor = UIColor(white: 1, alpha: 0.2)
        let line = UIStackView(arrangedSubviews: [stepLabel, percentLabel])
        line.spacing = 12
        let stack = UIStackView(arrangedSubviews: [nameLabel, line, bar])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 360),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        show(.copying, 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// At `step`, `share` (0...1) of the way through it.
    func show(_ step: Step, _ share: Double) {
        self.step = step
        let r = step.range
        shown = max(shown, r.lowerBound + (r.upperBound - r.lowerBound) * min(max(share, 0), 1))
        stepLabel.text = step.title
        percentLabel.text = String(format: "%.0f%%", shown * 100)
        bar.setProgress(Float(shown), animated: false)
        accessibilityLabel = "\(nameLabel.text ?? ""), \(step.title)"
        accessibilityValue = percentLabel.text
    }
}

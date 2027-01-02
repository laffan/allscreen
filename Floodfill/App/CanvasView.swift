// CanvasView.swift
//
// The Metal view that receives Apple Pencil input. Finger touches are
// ignored for drawing (palm rejection for free) but drag with the move tool
// and draw the scissors' outline, as does a mouse; in the Simulator,
// mouse/finger input is accepted so the app can be clicked through.
//
// PieceOverlay, below, is the frame and handles around a cut-out or pasted
// piece while it is moved, turned and scaled into place. GuideOverlay is
// the menu button that rides a guide's corner, and its menu. RulerBand
// is the ruler's strip (the guides themselves are in Guides.swift).

import MetalKit
import UIKit

/// Turning with Shift held on a hardware keyboard: in 45° steps only.
/// Shift is read from the gesture's or touch's event, and from the key
/// presses the canvas's controller sees (CanvasViewController.pressesBegan),
/// in case an event doesn't carry it.
enum TurnSnap {
    static let step = CGFloat.pi / 4
    /// Shift is down (kept by the controller from key presses).
    static var shiftHeld = false

    static func shift(_ g: UIGestureRecognizer?) -> Bool {
        shiftHeld || (g?.modifierFlags.contains(.shift) ?? false)
    }

    static func shift(_ e: UIEvent?) -> Bool {
        shiftHeld || (e?.modifierFlags.contains(.shift) ?? false)
    }

    /// `a` (radians) on the nearest 45° step.
    static func stepped(_ a: CGFloat) -> CGFloat { (a / step).rounded() * step }

    /// `a` held at each 45° within 3°, or (Shift) on the nearest step.
    static func held(_ a: CGFloat, shift: Bool) -> CGFloat {
        let near = stepped(a)
        return shift || abs(a - near) < 3 * .pi / 180 ? near : a
    }
}

final class CanvasView: MTKView {
    // The system's three-finger undo and redo (and its menu) would answer
    // the canvas's own three-finger tap (redo).
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    weak var renderer: Renderer?
    private var activeTouch: UITouch?
    /// Touchdown samples held back while Apple Pencil still reports a
    /// placeholder force for them (see feed(_:)).
    private var heldSamples: [StylusSample] = []
    private var strokeStarted = false
    /// The same for an imported brush, whose marks show the force from the
    /// first one on; nil for the other tools.
    private var forces: TouchdownForces?
    /// This Pencil sends its force (the last touch that could tell).
    private static var pencilSendsForce = true
    /// How the stroke ended, while a tap waits for its forces, and what
    /// draws it if they don't come.
    private var tapEnd: (sample: StylusSample, estimated: Bool)?
    private var tapWait: DispatchWorkItem?
    /// The stroke being held has come near the page. A stroke may start off
    /// the page: its samples are held until it nears the page, then it
    /// starts from its first one (so it arrives as wide, loaded and aged as
    /// it would be there); one that never nears the page leaves nothing.
    private var strokeNearPage = false
    /// How far off the page (points) a held stroke counts as near it: past
    /// the widest brush's half width.
    private static let nearPageMargin: CGFloat = 48

    private func nearPage(_ t: UITouch) -> Bool {
        guard let r = renderer else { return true }
        return r.isInsideFrame(viewPoint: t.location(in: self), scale: contentScaleFactor, margin: Self.nearPageMargin)
    }

    /// True while the Pencil is down on the canvas (a move-tool touch that
    /// has not moved yet does not count; see Renderer.isMoving).
    var isDrawing: Bool { activeTouch != nil && moveStart == nil }
    /// The Pencil itself is down on the canvas, whatever it is doing there
    /// (`isDrawing` counts a finger that draws, cuts or drags).
    var pencilDown: Bool { activeTouch?.type == .pencil }
    /// The move tool's touch is dragging a picture or text layer, or a
    /// color group (it draws nothing: the layer floats and follows it).
    var isDraggingLayer: Bool { activeTouch != nil && layerDragging }

    /// The Pencil marks nothing here (the scratch paper, while the move,
    /// cut or stamp tool is in use).
    var drawingDisabled = false
    /// A finger draws as the Pencil does (the Import Brush sheet's paper,
    /// to try a brush without one).
    var fingerDraws = false
    /// No recognizer on a view that holds this one may take its touches (the
    /// Import Brush sheet's paper: the sheet's pull-down pan took a stroke and
    /// dragged the sheet).
    var keepsTouches = false
    /// Laid out (its size may have changed).
    var onLayout: (() -> Void)?

    /// The move tool: the Pencil, one finger or a mouse drags the marks
    /// across the paper instead of drawing.
    var moveMode = false
    /// Where a move-tool drag started (view points), until it ends.
    private var moveStart: CGPoint?

    /// The scissors: the Pencil, one finger or a mouse draws a closed
    /// outline; `onCut` gets it (view points) when the touch lifts.
    var cutMode = false { didSet { if !cutMode { clearLasso() } } }
    /// The shape the scissors select (Cut's tray): a freehand lasso, a
    /// rectangle or an ellipse dragged corner to corner, or a polygon tapped
    /// corner by corner (closed by tapping its first corner, or by tapping
    /// its last one again).
    enum SelectShape: Int, CaseIterable {
        case lasso, rectangle, ellipse, polygon
        var name: String { ["Lasso", "Rectangle", "Ellipse", "Polygon"][rawValue] }
        /// The name shown on the tray button, short enough not to wrap in the sidebar.
        var shortName: String { ["Lasso", "Rect", "Ellipse", "Polygon"][rawValue] }
        var symbol: String { ["lasso", "rectangle.dashed", "circle.dashed", "pentagon"][rawValue] }
    }
    var selectShape: SelectShape = .lasso { didSet { clearLasso() } }
    /// Where a rectangle or ellipse began (view points), while dragged.
    private var shapeStart: CGPoint?
    /// A polygon's corners so far, between taps (canvas pixels, so they
    /// stay on the page if it is slid or zoomed between taps).
    private var polygonCorners: [SIMD2<Float>]?
    private var polygon: [CGPoint]? {
        get { polygonCorners.map { $0.map(viewOf) } }
        set { polygonCorners = newValue.map { $0.map(canvasOf) } }
    }
    private func canvasOf(_ p: CGPoint) -> SIMD2<Float> {
        renderer?.canvasPoint(fromViewPoint: p, scale: contentScaleFactor) ?? SIMD2<Float>(Float(p.x), Float(p.y))
    }
    private func viewOf(_ c: SIMD2<Float>) -> CGPoint {
        renderer?.viewPoint(fromCanvasPoint: c, scale: contentScaleFactor) ?? CGPoint(x: CGFloat(c.x), y: CGFloat(c.y))
    }

    /// The page moved under a polygon being tapped out: its outline follows.
    func refreshSelectionOutline() {
        guard activeTouch == nil, let corners = polygon else { return }
        showOutline(corners, open: true)
    }
    /// The polygon's last corner and when it was put down (a second tap
    /// there closes it).
    private var polygonLastTap: (CGPoint, TimeInterval)?
    /// A tap within this of the polygon's first corner closes it (points).
    private static let polygonCloseReach: CGFloat = 22
    /// The open layer takes no lasso (a pattern layer): a touch in Cut
    /// says so (onBlockedStroke) instead.
    var lassoBlocked = false
    /// The open picture layer can be lassoed (an image layer, which turns
    /// into a drawing layer first): in Cut, the scissors draw over it as
    /// over any layer instead of taking a tap.
    var lassoesPicture = false
    /// The stamp: the Pencil moves and prints the stamp (StampOverlay),
    /// and draws nothing here.
    var stampMode = false
    /// A picture layer (an image layer) is open: it is not painted on. A
    /// tap of the Pencil, a finger or a mouse goes to `onLayerTap` (view
    /// points), whatever the tool, and draws nothing.
    var layerTapMode = false
    var onLayerTap: ((CGPoint) -> Void)?
    /// In `layerTapMode`: the Pencil (or a pointer) moved on as if to draw,
    /// which the layer can't take. Once a touch.
    var onBlockedStroke: (() -> Void)?
    private var blockedReported = false
    /// The move tool on a picture or text layer: the drag moves the layer
    /// (view points), not the marks.
    enum LayerDrag { case began, moved, ended, cancelled }
    var onLayerDrag: ((LayerDrag, CGPoint) -> Void)?
    /// The move tool's drag goes there whatever layer is open (it moves
    /// the layer's whole color group).
    var moveDragsGroup = false
    private var layerDragging = false
    /// The Text tool: a tap goes to `onTextTap` (view points), to set new
    /// text there or edit the text under it, and draws nothing.
    var textMode = false
    var onTextTap: ((CGPoint) -> Void)?
    private var tapStart: CGPoint?
    var onCut: (([CGPoint]) -> Void)?
    /// A stroke has begun on this canvas (the tool as it is now made it).
    var onStroke: (() -> Void)?
    private var lasso: [CGPoint]?
    /// The ruler: given where a stroke starts (view points), the edge it
    /// runs along, as a function putting each point on it; nil for none.
    var strokeSnap: ((CGPoint) -> ((CGPoint) -> CGPoint)?)?
    private var snapToEdge: ((CGPoint) -> CGPoint)?
    private let lassoLayer = CAShapeLayer()
    private let lassoShade = CAShapeLayer()

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        isMultipleTouchEnabled = true
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        preferredFramesPerSecond = 120
        enableSetNeedsDisplay = false
        isPaused = false
        autoResizeDrawable = true
        clearColor = MTLClearColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        // The outline being drawn: white dashes over a dark line, so it
        // shows on any marks.
        lassoShade.strokeColor = UIColor(white: 0, alpha: 0.45).cgColor
        lassoShade.fillColor = UIColor(white: 1, alpha: 0.08).cgColor
        lassoShade.lineWidth = 3
        lassoShade.lineJoin = .round
        lassoLayer.strokeColor = UIColor.white.cgColor
        lassoLayer.fillColor = nil
        lassoLayer.lineWidth = 1.5
        lassoLayer.lineDashPattern = [6, 4]
        lassoLayer.lineJoin = .round
        layer.addSublayer(lassoShade)
        layer.addSublayer(lassoLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    /// Takes the scissors' outline off the screen.
    func clearLasso() {
        lasso = nil
        shapeStart = nil
        polygon = nil
        polygonLastTap = nil
        lassoLayer.path = nil
        lassoShade.path = nil
    }

    /// Shows `pts` as the outline being drawn (closed unless `open`).
    private func showOutline(_ pts: [CGPoint], open: Bool = false) {
        let path = CGMutablePath()
        path.addLines(between: pts)
        if !open { path.closeSubpath() }
        // A polygon's first corner, ringed: tapped, it closes the shape.
        if open, let first = pts.first {
            let r: CGFloat = 6
            path.addEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: 2 * r, height: 2 * r))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lassoLayer.path = path
        lassoShade.path = path
        CATransaction.commit()
    }

    /// A rectangle's or ellipse's outline from corner `a` to corner `b`
    /// (view points), the ellipse as 72 points.
    static func shapeOutline(_ shape: SelectShape, from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        if shape == .ellipse {
            let c = CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2), rx = (x1 - x0) / 2, ry = (y1 - y0) / 2
            return (0..<72).map { i in
                let t = CGFloat(i) / 72 * 2 * .pi
                return CGPoint(x: c.x + rx * cos(t), y: c.y + ry * sin(t))
            }
        }
        return [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)]
    }

    /// A closed outline is used if it encloses something (not a tap or a line).
    private func finishOutline(_ pts: [CGPoint]) {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        if pts.count >= 3, let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max(),
           x1 - x0 >= 4, y1 - y0 >= 4 {
            lasso = pts
            showOutline(pts)
            onCut?(pts)
        } else {
            clearLasso()
        }
    }

    private func addLassoPoint(_ p: CGPoint) {
        guard var pts = lasso else { return }
        if let last = pts.last, hypot(p.x - last.x, p.y - last.y) < 1 { return }
        pts.append(p)
        lasso = pts
        let path = CGMutablePath()
        path.addLines(between: pts)
        path.closeSubpath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lassoLayer.path = path
        lassoShade.path = path
        CATransaction.commit()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// A touch that would draw: the Pencil, or a mouse or trackpad (in the
    /// simulator, anything).
    static func draws(_ t: UITouch) -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return t.type == .pencil || t.type == .indirectPointer
        #endif
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if keepsTouches, isBelow(g) { return false }
        return super.gestureRecognizerShouldBegin(g)
    }

    /// Whether a touch is a reference image's, picked up over the canvas.
    var yieldsTouch: ((UITouch) -> Bool)?

    private func accepts(_ t: UITouch) -> Bool {
        if drawingDisabled || yieldsTouch?(t) == true { return false }
        if layerTapMode || textMode { return t.type == .pencil || t.type == .direct || t.type == .indirectPointer }
        if stampMode { return false }
        #if targetEnvironment(simulator)
        return true
        #else
        // The move tool also takes a finger, or a mouse or trackpad click
        // (an indirect pointer, as the app supports indirect input).
        return t.type == .pencil || (fingerDraws && t.type == .direct)
            || ((moveMode || cutMode) && (t.type == .direct || t.type == .indirectPointer))
        #endif
    }

    private func sample(_ t: UITouch) -> StylusSample {
        let raw = t.preciseLocation(in: self)
        let p = snapToEdge?(raw) ?? raw
        let canvas = renderer?.canvasPoint(fromViewPoint: p, scale: contentScaleFactor) ?? SIMD2<Float>(0, 0)
        var force: Float = 0.35
        if t.maximumPossibleForce > 0 && (t.type == .pencil || t.force > 0) {
            force = Float(t.force / t.maximumPossibleForce)
        }
        var altitude = Float.pi / 2
        var azimuth = SIMD2<Float>(0.7071, 0.7071)
        if t.type == .pencil {
            altitude = Float(t.altitudeAngle)
            let v = t.azimuthUnitVector(in: self)
            azimuth = SIMD2<Float>(Float(v.dx), Float(v.dy))
            // On the page, which may be turned on screen.
            if let r = renderer { azimuth = r.canvasDirection(fromViewVector: azimuth) }
        }
        return StylusSample(position: canvas, force: force, altitude: altitude,
                            azimuth: azimuth, timestamp: t.timestamp)
    }

    /// Apple Pencil's first samples in a stroke carry an estimated force
    /// (often a flat placeholder near a third of maximum) until the real
    /// value arrives a few samples later. Starting the stroke on that guess
    /// lays a heavy first dab, so the start is held until a measured force
    /// comes in and the held samples take that force.
    private func forceIsEstimated(_ t: UITouch) -> Bool {
        t.type == .pencil && t.estimatedPropertiesExpectingUpdates.contains(.force)
    }

    private func feed(_ t: UITouch) {
        let s = sample(t)
        if forces != nil {
            feedImported(s, t)
            return
        }
        if strokeStarted {
            renderer?.strokeMoved(s)
            return
        }
        heldSamples.append(s)
        if !strokeNearPage {
            strokeNearPage = nearPage(t)
            guard strokeNearPage else { return }
        }
        // Never hold more than about 40 ms of input at 240 Hz (once near
        // the page).
        if !forceIsEstimated(t) || heldSamples.count >= 10 {
            startHeldStroke(force: forceIsEstimated(t) ? nil : s.force)
        }
    }

    // An imported brush draws with the forces read (TouchdownForces).

    private func feedImported(_ s: StylusSample, _ t: UITouch) {
        let estimated = forceIsEstimated(t)
        if strokeStarted {
            if let f = forces?.follow(s, estimated: estimated) { renderer?.strokeMoved(f) }
            return
        }
        forces?.hold(s, estimated: estimated, update: t.estimationUpdateIndex?.intValue)
        if !strokeNearPage { strokeNearPage = nearPage(t) }
        if strokeNearPage && forces?.isReady == true { startImported() }
    }

    private func startImported() {
        guard !strokeStarted, let samples = forces?.release(), let first = samples.first else { return }
        strokeStarted = true
        renderer?.strokeBegan(first)
        onStroke?()
        for s in samples.dropFirst() { renderer?.strokeMoved(s) }
    }

    /// The Pencil lifted. A tap may be over before any force has come:
    /// then its mark waits for it, a tenth of a second at most.
    private func endImported(_ last: StylusSample, _ t: UITouch) {
        tapEnd = (last, forceIsEstimated(t))
        guard !strokeStarted, forces?.isWaiting == true else {
            finishTap()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.finishTap() }
        tapWait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    /// Ends the stroke, starting it first if it is a tap still held.
    private func finishTap() {
        guard let end = tapEnd else { return }
        tapEnd = nil
        startImported()
        renderer?.strokeEnded(forces?.follow(end.sample, estimated: end.estimated))
        forgetForces()
    }

    private func forgetForces() {
        if let f = forces, f.hasRead || f.gaveUp { Self.pencilSendsForce = f.hasRead }
        forces = nil
        tapWait?.cancel()
        tapWait = nil
        tapEnd = nil
    }

    /// The Pencil's own readings, for samples delivered before they came.
    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        super.touchesEstimatedPropertiesUpdated(touches)
        guard forces != nil else { return }
        let read = touches.filter { !forceIsEstimated($0) && $0.maximumPossibleForce > 0 }
            .compactMap { t in t.estimationUpdateIndex.map { ($0.intValue, Float(t.force / t.maximumPossibleForce)) } }
        for (update, force) in read.sorted(by: { $0.0 < $1.0 }) { forces?.read(force, update: update) }
        if tapEnd != nil {
            // (All of them: a tap marks with the hardest.)
            if forces?.isWaiting == false { finishTap() }
        } else if !strokeStarted, strokeNearPage, forces?.isReady == true {
            startImported()
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { finishTap() }
    }

    private func startHeldStroke(force: Float?) {
        guard !strokeStarted, !heldSamples.isEmpty else { return }
        var held = heldSamples
        heldSamples.removeAll()
        if let f = force {
            for i in held.indices { held[i].force = f }
        }
        strokeStarted = true
        renderer?.strokeBegan(held[0])
        onStroke?()
        for s in held.dropFirst() { renderer?.strokeMoved(s) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let t = touches.first(where: { accepts($0) }) else { return }
        // A tap off the page (slid or zoomed past it) sets nothing there; a
        // stroke may start off it (see strokeNearPage).
        if (layerTapMode || textMode) && !moveMode && !cutMode, let r = renderer,
           !r.isInsideFrame(viewPoint: t.location(in: self), scale: contentScaleFactor) { return }
        finishTap()
        activeTouch = t
        if moveMode && (layerTapMode || moveDragsGroup) {
            layerDragging = true
            onLayerDrag?(.began, t.location(in: self))
            return
        }
        if (layerTapMode && !(cutMode && lassoesPicture)) || textMode {
            tapStart = t.location(in: self)
            blockedReported = false
            return
        }
        if moveMode {
            // The preview starts once the touch actually moves.
            moveStart = t.location(in: self)
            return
        }
        if cutMode {
            if lassoBlocked {
                activeTouch = nil
                onBlockedStroke?()
                return
            }
            let p = t.location(in: self)
            switch selectShape {
            case .lasso:
                lasso = []
                addLassoPoint(p)
            case .rectangle, .ellipse:
                lasso = []
                shapeStart = p
            case .polygon:
                // Each touch moves the next corner; it is put down as it lifts.
                if polygon == nil { polygon = [] }
                lasso = []
                showOutline((polygon ?? []) + [p], open: true)
            }
            return
        }
        strokeStarted = false
        heldSamples.removeAll()
        strokeNearPage = false
        forces = renderer?.tool.kind == .imported
            ? TouchdownForces(trusting: t.type == .pencil && !Self.pencilSendsForce) : nil
        snapToEdge = strokeSnap?(t.preciseLocation(in: self))
        let all = event?.coalescedTouches(for: t) ?? [t]
        for touch in all { feed(touch) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        if layerDragging {
            onLayerDrag?(.moved, t.location(in: self))
            return
        }
        if let start = tapStart {
            // A stroke, not a tap, on a layer that isn't drawn on (a finger
            // never draws, so it isn't told).
            let p = t.location(in: self)
            if layerTapMode, !textMode, !blockedReported, Self.draws(t),
               hypot(p.x - start.x, p.y - start.y) >= 12 {
                blockedReported = true
                onBlockedStroke?()
            }
            return
        }
        if let start = moveStart {
            let p = t.location(in: self)
            let shift = CGPoint(x: p.x - start.x, y: p.y - start.y)
            if renderer?.isMoving != true {
                guard hypot(shift.x, shift.y) >= 3 else { return }
                renderer?.beginMove()
            }
            renderer?.updateMove(viewTranslation: shift, scale: contentScaleFactor)
            return
        }
        if lasso != nil {
            let p = t.location(in: self)
            if let a = shapeStart {
                showOutline(Self.shapeOutline(selectShape, from: a, to: p))
            } else if let corners = polygon {
                showOutline(corners + [p], open: true)
            } else {
                for touch in event?.coalescedTouches(for: t) ?? [t] { addLassoPoint(touch.location(in: self)) }
            }
            return
        }
        // Apple Pencil reports at 240 Hz; UIKit batches the extra samples
        // into coalesced touches delivered with each 120 Hz event.
        let all = event?.coalescedTouches(for: t) ?? [t]
        for touch in all { feed(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        if layerDragging {
            layerDragging = false
            activeTouch = nil
            onLayerDrag?(.ended, t.location(in: self))
            return
        }
        if let start = tapStart {
            let p = t.location(in: self)
            tapStart = nil
            activeTouch = nil
            if hypot(p.x - start.x, p.y - start.y) < 12 {
                if textMode { onTextTap?(start) } else { onLayerTap?(start) }
            }
            return
        }
        if let start = moveStart {
            let p = t.location(in: self)
            if renderer?.isMoving == true {
                renderer?.endMove(viewTranslation: CGPoint(x: p.x - start.x, y: p.y - start.y),
                                  scale: contentScaleFactor)
            }
            moveStart = nil
            activeTouch = nil
            return
        }
        if lasso != nil {
            let p = t.location(in: self)
            activeTouch = nil
            if let a = shapeStart {
                shapeStart = nil
                finishOutline(Self.shapeOutline(selectShape, from: a, to: p))
                return
            }
            if var corners = polygon {
                let now = t.timestamp
                // Its first corner tapped, or its last one tapped again: closed.
                let closesFirst = corners.count >= 3 && corners.first.map {
                    hypot(p.x - $0.x, p.y - $0.y) <= Self.polygonCloseReach } == true
                let closesLast = corners.count >= 3 && polygonLastTap.map {
                    hypot(p.x - $0.0.x, p.y - $0.0.y) <= Self.polygonCloseReach && now - $0.1 < 0.5 } == true
                if closesFirst || closesLast {
                    polygon = nil
                    polygonLastTap = nil
                    finishOutline(corners)
                    return
                }
                if corners.last.map({ hypot(p.x - $0.x, p.y - $0.y) >= 2 }) ?? true { corners.append(p) }
                polygon = corners
                polygonLastTap = (p, now)
                lasso = nil
                showOutline(corners, open: true)
                return
            }
            addLassoPoint(p)
            finishOutline(lasso ?? [])
            return
        }
        let all = event?.coalescedTouches(for: t) ?? [t]
        for touch in all.dropLast() { feed(touch) }
        let last = sample(t)
        if !strokeStarted && !strokeNearPage && !nearPage(t) {
            // It never came near the page: nothing to draw or keep.
            heldSamples.removeAll()
            forgetForces()
            activeTouch = nil
            snapToEdge = nil
            return
        }
        if forces != nil {
            endImported(last, t)
            activeTouch = nil
            snapToEdge = nil
            return
        }
        // A stroke still held here began and ended within the estimate.
        if !strokeStarted { startHeldStroke(force: forceIsEstimated(t) ? nil : last.force) }
        renderer?.strokeEnded(last)
        activeTouch = nil
        snapToEdge = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        if layerDragging {
            layerDragging = false
            activeTouch = nil
            onLayerDrag?(.cancelled, t.location(in: self))
            return
        }
        if tapStart != nil {
            tapStart = nil
            activeTouch = nil
            return
        }
        if moveStart != nil {
            renderer?.cancelMove()
            moveStart = nil
            activeTouch = nil
            return
        }
        if lasso != nil {
            activeTouch = nil
            // A polygon keeps the corners it has (the page was slid or zoomed).
            if let corners = polygon {
                lasso = nil
                showOutline(corners, open: true)
            } else {
                clearLasso()
            }
            return
        }
        if strokeStarted { renderer?.strokeEnded(nil) }
        heldSamples.removeAll()
        forgetForces()
        strokeStarted = false
        activeTouch = nil
        snapToEdge = nil
    }
}

/// The frame around a piece being placed (marks cut out with the scissors,
/// or a pasted image), over the canvas view. Drag inside it, or anywhere
/// outside it off its handles, to move it; drag a corner to scale it, drag
/// the knob above it to turn it, or pinch and twist with two fingers. The
/// bar in the middle of each side crops: drag it in to cut that side away,
/// or out past the piece for room round it (the copies spread); cut marks outside the crop stay where they
/// were when the piece is placed. Off each corner, past the scale handle,
/// stands a repeat handle: drag it out to lay copies of the piece in a
/// grid that way (back in to take them away). Each copy has a blue dot in
/// its middle: drag it to reshape the grid. In Skew (the panel over the
/// tools) the whole grid leans and spreads so that copy goes where it is
/// dragged; in Distort each dragged copy stays where it is put and the
/// grid bends smoothly between them, the piece and the corner copies
/// holding still unless dragged. Once placed, the copies are marks like
/// any others. A two-finger tap undoes the latest change to the piece.
///
/// The tools sit in a tray at the bottom, as icons: Cancel, Copy, Cut,
/// Tear, Fill, Guide, Remove and Place. Its handle (tap it, or drag it
/// down and up) puts the tray away and brings it back. Fill fills the
/// selection's outline with ink; Tear puts the frame's
/// handles away while the Pencil or a finger tears the piece, until it is
/// pressed again. A tap outside the piece, or Place, puts it down;
/// Cancel drops it (cut marks go back where they were).
final class PieceOverlay: UIView, UIGestureRecognizerDelegate {
    weak var renderer: Renderer?
    var onPlace: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCopy: (() -> Void)?
    /// Cut was pressed: the cut marks go to the clipboard and off the page.
    var onCut: (() -> Void)?
    var onRemove: (() -> Void)?
    /// Tear was pressed (to start or to finish tearing).
    var onTear: (() -> Void)?
    /// Fill was pressed: the selection's outline filled with ink.
    var onFill: (() -> Void)?
    /// Flip Horizontal (false) or Flip Vertical (true) was pressed.
    var onFlip: ((Bool) -> Void)?
    /// Invert Selection was pressed: the rest of the layer is selected
    /// instead.
    var onInvert: (() -> Void)?
    /// Copy to New Layer (false) or Cut to New Layer (true) was chosen.
    var onNewLayer: ((Bool) -> Void)?
    /// Create Guide (or, for a guide being moved, Done) was pressed, or,
    /// for a guide, the canvas outside the frame was tapped.
    var onGuide: (() -> Void)?
    /// Two fingers tapped: undo.
    var onUndo: (() -> Void)?
    /// Three fingers tapped: redo.
    var onRedo: (() -> Void)?
    /// Edit Text was pressed (a text layer in the frame), or the text in
    /// the frame was tapped twice.
    var onEditText: (() -> Void)?
    /// A drag or pinch of the frame ended (to set text scaled in it again,
    /// sharp at its new size).
    var onPoseSettled: (() -> Void)?
    /// A layer's frame (a picture or text layer): the Pencil dragged from
    /// outside it, off its handles, as if to draw. The layer can't be drawn
    /// on, so nothing moves (a finger dragged there still moves it).
    var onBlockedStroke: (() -> Void)?
    /// The move tool is chosen: any drag off the handles moves the layer,
    /// the Pencil's too.
    var moveTool = false
    /// The one-finger drag, and whether its touch would draw.
    private var dragGesture: UIPanGestureRecognizer?
    private var dragDraws = false

    private let tray = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let handleArea = UIView()
    private let grabber = UIView()
    private let bar = UIStackView()
    private var trayHidden = false
    private static let handleHeight: CGFloat = 22

    private let cancelButton = PieceOverlay.iconButton("xmark", label: "Cancel")
    private let copyButton = PieceOverlay.iconButton("doc.on.doc", label: "Copy")
    private let cutButton = PieceOverlay.iconButton("scissors", label: "Cut")
    private let tearButton = PieceOverlay.iconButton(nil, label: "Tear", image: PieceOverlay.curledTearIcon())
    private let fillButton = PieceOverlay.iconButton(nil, label: "Fill",
                                                      image: UIImage(named: "fill-bucket")?.withRenderingMode(.alwaysTemplate))
    private let guideButton = PieceOverlay.iconButton(nil, label: "Create Guide", image: PieceOverlay.dashedGridIcon())
    // (SF Symbols 6 names first, then the names before it.)
    private let flipHButton = PieceOverlay.iconButton(nil, label: "Flip Horizontal", image: PieceOverlay.symbol([
        "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right",
        "arrow.left.and.right.righttriangle.left.righttriangle.right", "arrow.left.and.right"]))
    private let flipVButton = PieceOverlay.iconButton(nil, label: "Flip Vertical", image: PieceOverlay.symbol([
        "arrow.trianglehead.up.and.down.righttriangle.up.righttriangle.down",
        "arrow.up.and.down.righttriangle.up.righttriangle.down", "arrow.up.and.down"]))
    private let invertButton = PieceOverlay.iconButton(nil, label: "Invert Selection", image: PieceOverlay.invertIcon())
    private let newLayerButton = PieceOverlay.iconButton("square.stack.3d.up", label: "To New Layer")
    private let removeButton = PieceOverlay.iconButton("trash", label: "Remove")
    private let placeButton = PieceOverlay.iconButton("checkmark", label: "Place", filled: true)
    private let editTextButton = PieceOverlay.iconButton("character.cursor.ibeam", label: "Edit Text")
    /// The piece is the guide, taken up to be moved (Edit Guide).
    private var editingGuide = false
    /// The piece is a selection round nothing: its outline, Fill and Cancel.
    private var emptySelection = false
    /// The piece is a picture layer being moved, turned or scaled: Cancel
    /// and Done alone, no crop, copies or tearing.
    private var editingLayer = false
    /// Faint lines between Remove and the tools, and between the tools and
    /// Cancel and Place.
    private let leftDivider = PieceOverlay.divider()
    private let rightDivider = PieceOverlay.divider()

    /// Over the tray: the sliders of Tear, or the grid of copies'
    /// Transform, Skew and Distort, one at a time.
    private enum Panel { case tear, grid }
    private var panelKind: Panel?
    private let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    /// The panel's width: the Tear page's, and the copies'
    /// (their row of controls is wider).
    private var panelWidth: NSLayoutConstraint?
    private static let pagePanelWidth: CGFloat = 470
    private static let gridPanelWidth: CGFloat = 900
    private var panelPages: [Panel: UIView] = [:]
    private let sizeSlider = UISlider()
    private let scaleSlider = UISlider()
    private let sizeValue = UILabel()
    private let scaleValue = UILabel()
    /// Transform, Skew or Distort, for dragging the copies' dots.
    private let modeControl = UISegmentedControl(items: ["Transform", "Skew", "Distort"])
    private static let modes: [PieceGrid.Mode] = [.transform, .skew, .distort]
    private let copiesLabel = UILabel()
    private let straightenButton = PieceOverlay.resetButton("Straighten") {}
    /// Each copy turned at random, and sized at random up or down by
    /// Scale's amount (the scrub beside it): toggles under Randomize
    /// instances.
    private let rotateToggle = PieceOverlay.toggleButton("Rotate", symbol: "arrow.triangle.2.circlepath")
    private let scaleToggle = PieceOverlay.toggleButton("Scale", symbol: "arrow.up.left.and.arrow.down.right")
    private let scaleAmountControl = ScrubControl(title: "Scale amount")

    /// The tear tool is on: touches tear the piece instead of moving it.
    private(set) var tearing = false
    private var tearTouch: UITouch?
    private var gestures: [UIGestureRecognizer] = []

    private let frameLayer = CAShapeLayer()
    private let frameShade = CAShapeLayer()
    /// Everything but the floating selection (or picture, or text) is
    /// shaded a little, so it stands out from the rest of the canvas.
    private let dimLayer = CAShapeLayer()
    static let dimAlpha: CGFloat = 0.3
    private let gridLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let repeatLayer = CAShapeLayer()
    /// Lines between the copies' middles, and the blue dot of the copy
    /// hovered over (or being dragged).
    private let meshLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()
    /// Red rings round the copies dragged in Distort, and the X on one
    /// hovered over (a tap there lets it go back to the grid).
    private let pinLayer = CAShapeLayer()
    /// Where the Pencil or pointer hovers (view points), if it does.
    private var hoverPoint: CGPoint?
    /// The piece's corners in view points (clockwise from its top left),
    /// the grid of copies' outer corners (the same with no copies), and
    /// the outline round all the copies.
    private var corners: [CGPoint] = []
    private var outer: [CGPoint] = []
    private var outline: CGPath?
    private var copies: [Renderer.PieceCopyOnScreen] = []
    /// The copies' dots (not the piece's own), in view points.
    private var dots: [(column: Int, row: Int, at: CGPoint)] = []
    private var knob: CGPoint?
    private var repeatHandles: [CGPoint] = []
    /// The crop handles, at the middle of each side (top, right, bottom,
    /// left), in view points.
    private var cropHandles: [CGPoint] = []
    private enum Grab { case move, scale, turn, repeats(corner: Int), copy(column: Int, row: Int), crop(side: Int) }
    /// Text is in the frame (a text layer): a double tap on it edits it.
    private var textFrame = false
    private let textDoubleTap = UITapGestureRecognizer()
    private var startCrop: SIMD4<Float>?
    private var grab: Grab?
    private var grabStart = CGPoint.zero
    private var startPose: Renderer.PiecePose?
    private var startGrid: PieceGrid?
    /// A dragged copy's offset off the grid when the drag began (Distort).
    private var startOffset = SIMD2<Float>(0, 0)
    private var twoFingerStart: (pose: Renderer.PiecePose, centroid: CGPoint)?
    private let pinch = UIPinchGestureRecognizer()
    private let twist = UIRotationGestureRecognizer()
    private let undoTap = UITapGestureRecognizer()
    private let redoTap = UITapGestureRecognizer()
    private static let knobDistance: CGFloat = 32
    private static let grabRadius: CGFloat = 28
    /// How far a repeat handle stands off its corner (view points).
    private static let repeatDistance: CGFloat = 30
    /// New copies' spacing, as a share of the piece's width and height.
    private static let usualGap = SIMD2<Float>(0.1, 0.1)
    /// A copy's dot: its radius, and how near a touch takes it (view points).
    private static let dotRadius: CGFloat = 6
    private static let dotReach: CGFloat = 20

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        frameShade.strokeColor = UIColor(white: 0, alpha: 0.45).cgColor
        frameShade.fillColor = nil
        frameShade.lineWidth = 3
        frameLayer.strokeColor = UIColor.white.cgColor
        frameLayer.fillColor = nil
        frameLayer.lineWidth = 1.5
        gridLayer.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
        gridLayer.fillColor = nil
        gridLayer.lineWidth = 1
        gridLayer.lineDashPattern = [5, 4]
        gridLayer.shadowColor = UIColor.black.cgColor
        gridLayer.shadowOpacity = 0.5
        gridLayer.shadowRadius = 1
        gridLayer.shadowOffset = .zero
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = UIColor.tintColor.cgColor
        handleLayer.lineWidth = 2
        repeatLayer.fillColor = UIColor.white.cgColor
        repeatLayer.strokeColor = UIColor.tintColor.cgColor
        repeatLayer.lineWidth = 1.5
        meshLayer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor
        meshLayer.fillColor = nil
        meshLayer.lineWidth = 1
        dotLayer.fillColor = UIColor.systemBlue.cgColor
        dotLayer.strokeColor = UIColor.white.cgColor
        dotLayer.lineWidth = 1.5
        dotLayer.shadowColor = UIColor.black.cgColor
        dotLayer.shadowOpacity = 0.35
        dotLayer.shadowRadius = 1.5
        dotLayer.shadowOffset = .zero
        pinLayer.strokeColor = UIColor.systemRed.cgColor
        pinLayer.fillColor = nil
        pinLayer.lineWidth = 2
        pinLayer.lineCap = .round
        pinLayer.shadowColor = UIColor.black.cgColor
        pinLayer.shadowOpacity = 0.35
        pinLayer.shadowRadius = 1.5
        pinLayer.shadowOffset = .zero
        dimLayer.fillColor = UIColor(white: 0, alpha: Self.dimAlpha).cgColor
        dimLayer.fillRule = .evenOdd
        dimLayer.strokeColor = nil
        layer.addSublayer(dimLayer)
        for l in [frameShade, frameLayer, gridLayer, meshLayer, handleLayer, repeatLayer, dotLayer, pinLayer] {
            layer.addSublayer(l)
        }
        // The Pencil or a pointer hovering shows the copy's dot under it.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        addGestureRecognizer(hover)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.maximumNumberOfTouches = 1
        pinch.addTarget(self, action: #selector(twoFingers(_:)))
        twist.addTarget(self, action: #selector(twoFingers(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        // Text in the frame, tapped twice: Edit Text.
        textDoubleTap.addTarget(self, action: #selector(textDoubleTapped))
        textDoubleTap.numberOfTapsRequired = 2
        undoTap.addTarget(self, action: #selector(twoFingerTapped))
        undoTap.numberOfTouchesRequired = 2
        undoTap.require(toFail: pinch)
        undoTap.require(toFail: twist)
        redoTap.addTarget(self, action: #selector(threeFingerTapped))
        redoTap.numberOfTouchesRequired = 3
        redoTap.require(toFail: pinch)
        redoTap.require(toFail: twist)
        let touchTypes = [UITouch.TouchType.direct, .pencil, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        for g in [drag, pinch, twist, tap, textDoubleTap, undoTap, redoTap] as [UIGestureRecognizer] {
            g.delegate = self
            g.allowedTouchTypes = touchTypes
            addGestureRecognizer(g)
        }
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        redoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        gestures = [drag, pinch, twist, tap, undoTap, redoTap]
        dragGesture = drag

        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        guideButton.addAction(UIAction { [weak self] _ in self?.onGuide?() }, for: .touchUpInside)
        placeButton.addAction(UIAction { [weak self] _ in self?.onPlace?() }, for: .touchUpInside)
        copyButton.addAction(UIAction { [weak self] _ in self?.onCopy?() }, for: .touchUpInside)
        cutButton.addAction(UIAction { [weak self] _ in self?.onCut?() }, for: .touchUpInside)
        removeButton.addAction(UIAction { [weak self] _ in self?.onRemove?() }, for: .touchUpInside)
        tearButton.addAction(UIAction { [weak self] _ in self?.onTear?() }, for: .touchUpInside)
        fillButton.addAction(UIAction { [weak self] _ in self?.onFill?() }, for: .touchUpInside)
        flipHButton.addAction(UIAction { [weak self] _ in self?.onFlip?(false) }, for: .touchUpInside)
        flipVButton.addAction(UIAction { [weak self] _ in self?.onFlip?(true) }, for: .touchUpInside)
        invertButton.addAction(UIAction { [weak self] _ in self?.onInvert?() }, for: .touchUpInside)
        newLayerButton.showsMenuAsPrimaryAction = true
        newLayerButton.menu = UIMenu(children: [
            UIAction(title: "Copy to New Layer", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.onNewLayer?(false)
            },
            UIAction(title: "Cut to New Layer", image: UIImage(systemName: "scissors")) { [weak self] _ in
                self?.onNewLayer?(true)
            },
        ])
        editTextButton.addAction(UIAction { [weak self] _ in self?.onEditText?() }, for: .touchUpInside)
        buildTray()
        buildPanel()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private var viewScale: CGFloat { (superview ?? self).contentScaleFactor }

    // MARK: The tray

    /// A closed outline's edges, but for those it runs along both ways (the
    /// seam an inverted selection's outline has, from the page's corner to
    /// the shape inside it).
    static func addOutline(_ points: [SIMD2<Float>], to path: CGMutablePath, _ view: (SIMD2<Float>) -> CGPoint) {
        let n = points.count
        guard n >= 2 else { return }
        func key(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> [Int] {
            [Int((a.x * 100).rounded()), Int((a.y * 100).rounded()), Int((b.x * 100).rounded()), Int((b.y * 100).rounded())]
        }
        var edges = Set<[Int]>()
        for i in 0..<n { edges.insert(key(points[i], points[(i + 1) % n])) }
        var open = false
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % n]
            if a == b || edges.contains(key(b, a)) { open = false; continue }
            if !open { path.move(to: view(a)) }
            path.addLine(to: view(b))
            open = true
        }
    }

    /// The first of `names` this system has, as the tray's symbols are drawn.
    private static func symbol(_ names: [String]) -> UIImage? {
        let c = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        for n in names { if let i = UIImage(systemName: n, withConfiguration: c) { return i } }
        return nil
    }

    /// Invert Selection's icon: a sheet with a round hole, everything but
    /// the shape.
    private static func invertIcon() -> UIImage {
        let image = UIGraphicsImageRenderer(size: iconSize).image { _ in
            UIColor.black.setFill()
            let sheet = UIBezierPath(roundedRect: CGRect(x: 3, y: 4, width: 18, height: 16), cornerRadius: 2.5)
            sheet.append(UIBezierPath(ovalIn: CGRect(x: 7, y: 7, width: 10, height: 10)))
            sheet.usesEvenOddFillRule = true
            sheet.fill()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    static func iconButton(_ symbol: String?, label: String, image: UIImage? = nil,
                           filled: Bool = false) -> UIButton {
        var c = filled ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        c.image = image ?? symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        }
        c.cornerStyle = .capsule
        c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        let b = UIButton(configuration: c)
        b.accessibilityLabel = label
        b.toolTip = label
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return b
    }

    /// The custom icons' canvas: drawn about 19 points across, as large
    /// as the symbols beside them (17 point, medium).
    private static let iconSize = CGSize(width: 24, height: 24)

    /// Tear's icon: a sheet whose top edge is torn, its torn corner
    /// curling forward.
    private static func curledTearIcon() -> UIImage {
        // Drawn on a 22-point layout, then enlarged about its middle to
        // fill the icon canvas.
        let grow = CGAffineTransform(translationX: 12, y: 12).scaledBy(x: 1.35, y: 1.35)
            .translatedBy(x: -11, y: -12.2)
        let image = UIGraphicsImageRenderer(size: iconSize).image { _ in
            UIColor.black.setStroke()
            // The sheet: straight sides and bottom, a jagged top that
            // stops short of the right side, where the corner curls.
            let sheet = UIBezierPath()
            sheet.move(to: CGPoint(x: 13.5, y: 6.2))
            let teeth: [CGPoint] = [CGPoint(x: 11.6, y: 8.4), CGPoint(x: 9.7, y: 5.6), CGPoint(x: 7.8, y: 8.2),
                                    CGPoint(x: 5.9, y: 5.4), CGPoint(x: 4, y: 7.6)]
            for t in teeth { sheet.addLine(to: t) }
            sheet.addLine(to: CGPoint(x: 4, y: 19))
            sheet.addLine(to: CGPoint(x: 18, y: 19))
            sheet.addLine(to: CGPoint(x: 18, y: 11))
            sheet.apply(grow)
            sheet.lineWidth = 1.8
            sheet.lineJoinStyle = .round
            sheet.lineCapStyle = .round
            sheet.stroke()
            // The curl: the torn corner rolled over towards the viewer.
            let curl = UIBezierPath()
            curl.move(to: CGPoint(x: 13.5, y: 6.2))
            curl.addCurve(to: CGPoint(x: 18, y: 11), controlPoint1: CGPoint(x: 13.2, y: 10.4),
                          controlPoint2: CGPoint(x: 15.4, y: 11.6))
            curl.addCurve(to: CGPoint(x: 13.5, y: 6.2), controlPoint1: CGPoint(x: 18.4, y: 8.2),
                          controlPoint2: CGPoint(x: 16.6, y: 5.4))
            curl.apply(grow)
            curl.lineWidth = 1.6
            curl.lineJoinStyle = .round
            curl.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// Create Guide's icon: a square grid drawn in dashes.
    private static func dashedGridIcon() -> UIImage {
        let image = UIGraphicsImageRenderer(size: iconSize).image { _ in
            UIColor.black.setStroke()
            let lo: CGFloat = 2.5, hi: CGFloat = 21.5, step = (hi - lo) / 3
            let grid = UIBezierPath()
            for i in 0...3 {
                let v = lo + step * CGFloat(i)
                grid.move(to: CGPoint(x: v, y: lo)); grid.addLine(to: CGPoint(x: v, y: hi))
                grid.move(to: CGPoint(x: lo, y: v)); grid.addLine(to: CGPoint(x: hi, y: v))
            }
            grid.lineWidth = 1.6
            grid.lineCapStyle = .butt
            // Two dashes to a cell's side, one centred on each crossing.
            let dash = step / 2 * 0.72
            grid.setLineDash([dash, step / 2 - dash], count: 2, phase: dash / 2)
            grid.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    static func divider() -> UIView {
        let v = UIView()
        v.backgroundColor = .separator
        v.isAccessibilityElement = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return v
    }

    /// A tool button lit (its panel open, or tearing) or not. A plain
    /// button's background must be clear, not nil: nil fills it with the
    /// tint color, hiding a tint-colored icon.
    private static func setLit(_ b: UIButton, _ lit: Bool) {
        b.configuration?.baseForegroundColor = lit ? .white : .tintColor
        b.configuration?.background.backgroundColor = lit ? .tintColor : .clear
    }

    private func buildTray() {
        tray.layer.cornerRadius = 20
        tray.clipsToBounds = true
        tray.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tray)
        handleArea.translatesAutoresizingMaskIntoConstraints = false
        handleArea.accessibilityLabel = "Hide tools"
        handleArea.isAccessibilityElement = true
        handleArea.accessibilityTraits = .button
        grabber.backgroundColor = .tertiaryLabel
        grabber.layer.cornerRadius = 2.5
        grabber.translatesAutoresizingMaskIntoConstraints = false
        handleArea.addSubview(grabber)
        // Remove at the far left and Cancel and Place at the far right,
        // each set off by a divider.
        for v in [removeButton, leftDivider, copyButton, cutButton, newLayerButton, tearButton, flipHButton, flipVButton,
                  invertButton, fillButton, guideButton, editTextButton, rightDivider, cancelButton, placeButton] {
            bar.addArrangedSubview(v)
        }
        bar.setCustomSpacing(10, after: removeButton)
        bar.setCustomSpacing(10, after: leftDivider)
        bar.setCustomSpacing(10, after: guideButton)
        bar.setCustomSpacing(10, after: editTextButton)
        bar.setCustomSpacing(10, after: rightDivider)
        bar.axis = .horizontal
        bar.spacing = 4
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false
        tray.contentView.addSubview(handleArea)
        tray.contentView.addSubview(bar)
        NSLayoutConstraint.activate([
            tray.centerXAnchor.constraint(equalTo: centerXAnchor),
            tray.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -16),
            handleArea.topAnchor.constraint(equalTo: tray.contentView.topAnchor),
            handleArea.leadingAnchor.constraint(equalTo: tray.contentView.leadingAnchor),
            handleArea.trailingAnchor.constraint(equalTo: tray.contentView.trailingAnchor),
            handleArea.heightAnchor.constraint(equalToConstant: Self.handleHeight),
            grabber.centerXAnchor.constraint(equalTo: handleArea.centerXAnchor),
            grabber.centerYAnchor.constraint(equalTo: handleArea.centerYAnchor, constant: 2),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),
            bar.topAnchor.constraint(equalTo: handleArea.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: tray.contentView.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: tray.contentView.trailingAnchor, constant: -10),
            bar.bottomAnchor.constraint(equalTo: tray.contentView.bottomAnchor, constant: -8),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapped))
        let pull = UIPanGestureRecognizer(target: self, action: #selector(handlePulled(_:)))
        handleArea.addGestureRecognizer(tap)
        handleArea.addGestureRecognizer(pull)
    }

    @objc private func handleTapped() {
        setTrayHidden(!trayHidden, animated: true)
    }

    /// Drag the handle down to put the tray away, up to bring it back.
    @objc private func handlePulled(_ g: UIPanGestureRecognizer) {
        let down = trayHeightBelowHandle
        switch g.state {
        case .changed:
            let base: CGFloat = trayHidden ? down : 0
            let y = min(max(base + g.translation(in: self).y, 0), down)
            tray.transform = CGAffineTransform(translationX: 0, y: y)
            panel.alpha = 1 - y / max(down, 1)
        case .ended, .cancelled:
            let base: CGFloat = trayHidden ? down : 0
            let y = base + g.translation(in: self).y + g.velocity(in: self).y * 0.15
            setTrayHidden(y > down / 2, animated: true)
        default:
            break
        }
    }

    private var trayHeightBelowHandle: CGFloat { max(tray.bounds.height - Self.handleHeight, 0) }

    private func setTrayHidden(_ hidden: Bool, animated: Bool) {
        trayHidden = hidden
        handleArea.accessibilityLabel = hidden ? "Show tools" : "Hide tools"
        let apply = {
            self.tray.transform = hidden ? CGAffineTransform(translationX: 0, y: self.trayHeightBelowHandle) : .identity
            self.panel.alpha = hidden ? 0 : 1
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut],
                           animations: apply)
        } else {
            apply()
        }
        panel.isUserInteractionEnabled = !hidden
    }

    // MARK: The panel over the tray

    private func buildPanel() {
        panel.layer.cornerRadius = 14
        panel.clipsToBounds = true
        panel.isHidden = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)

        // Tear: Size, how wide the tear is at a medium press (4 to 60
        // points); Scale, how large its wander and fibres are (a quarter to
        // four times the usual, evenly by ratio). Each pull keeps the scale
        // it began with.
        sizeSlider.minimumValue = 4
        sizeSlider.maximumValue = 60
        sizeSlider.value = renderer?.tearSize ?? 12
        scaleSlider.minimumValue = -2
        scaleSlider.maximumValue = 2
        scaleSlider.value = log2(renderer?.tearScale ?? 1)
        sizeSlider.accessibilityLabel = "Tear size"
        scaleSlider.accessibilityLabel = "Tear scale"
        sizeSlider.addAction(UIAction { [weak self] _ in self?.tearSlid() }, for: .valueChanged)
        scaleSlider.addAction(UIAction { [weak self] _ in self?.tearSlid() }, for: .valueChanged)
        let tearTitle = UILabel()
        tearTitle.text = "Tear"
        tearTitle.font = .preferredFont(forTextStyle: .headline)
        tearTitle.textAlignment = .center
        panelPages[.tear] = Self.column([tearTitle,
                                         Self.side([Self.cell("Size", sizeSlider, sizeValue),
                                                    Self.cell("Scale", scaleSlider, scaleValue)])])
        showTearValues()

        // The grid of copies, in sections, each named over its buttons.
        // Transform grid: Transform, Skew or Distort for dragging their
        // dots and Straighten (the grid square again), how many there are
        // under them. Randomize instances: Rotate, and Scale with its
        // amount (slide up or down on it). Then No Copies.
        modeControl.selectedSegmentIndex = 0
        modeControl.accessibilityLabel = "Reshape copies"
        modeControl.addAction(UIAction { [weak self] _ in self?.modeChosen() }, for: .valueChanged)
        straightenButton.addAction(UIAction { [weak self] _ in self?.straighten() }, for: .touchUpInside)
        rotateToggle.accessibilityHint = "Turns each copy at random."
        scaleToggle.accessibilityHint = "Makes each copy larger or smaller at random, by up to the amount beside it."
        for t in [rotateToggle, scaleToggle] {
            t.addAction(UIAction { [weak self] _ in self?.jitterToggled() }, for: .primaryActionTriggered)
        }
        scaleAmountControl.showsTitle = false
        scaleAmountControl.travel = 180
        scaleAmountControl.step = 0.05 / PieceGrid.maxScaleAmount
        scaleAmountControl.format = { String(format: "%.0f%%", Double($0 * PieceGrid.maxScaleAmount * 100)) }
        scaleAmountControl.layer.borderWidth = 1
        scaleAmountControl.layer.borderColor = UIColor.separator.cgColor
        scaleAmountControl.accessibilityHint = "How much larger or smaller Scale makes a copy at most. Touch and slide up or down to change."
        scaleAmountControl.addAction(UIAction { [weak self] _ in self?.renderer?.notePieceEdit() }, for: .touchDown)
        scaleAmountControl.addAction(UIAction { [weak self] _ in self?.scaleAmountSlid() }, for: .valueChanged)
        NSLayoutConstraint.activate([
            scaleAmountControl.widthAnchor.constraint(equalToConstant: 50),
            scaleAmountControl.heightAnchor.constraint(equalToConstant: 30),
        ])
        copiesLabel.font = .preferredFont(forTextStyle: .footnote)
        copiesLabel.textColor = .secondaryLabel
        let gridButtons = Self.buttonRow([modeControl, straightenButton], spacing: 10)
        let scaleGroup = Self.buttonRow([scaleToggle, scaleAmountControl], spacing: 4)
        let randomButtons = Self.buttonRow([rotateToggle, scaleGroup], spacing: 12)
        let noCopies = Self.resetButton("No Copies") { [weak self] in self?.reset(.grid) }
        noCopies.setContentCompressionResistancePriority(UILayoutPriority(998), for: .horizontal)
        let copiesRow = UIStackView(arrangedSubviews: [
            Self.section("Transform grid", gridButtons, below: copiesLabel),
            Self.sectionDivider(),
            Self.section("Randomize instances", randomButtons, below: nil),
            UIView(),
            Self.section(nil, noCopies, below: nil),
        ])
        copiesRow.alignment = .top
        copiesRow.spacing = 16
        panelPages[.grid] = Self.column([copiesRow])

        for page in panelPages.values {
            page.translatesAutoresizingMaskIntoConstraints = false
            page.isHidden = true
            panel.contentView.addSubview(page)
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 14),
                page.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -14),
                page.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 10),
                page.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -10),
            ])
        }
        // As wide as the page showing wants (see showPanel); wider still if
        // its controls need it.
        let width = panel.widthAnchor.constraint(equalToConstant: Self.pagePanelWidth)
        width.priority = UILayoutPriority(999)
        panelWidth = width
        NSLayoutConstraint.activate([
            width,
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            panel.bottomAnchor.constraint(equalTo: tray.topAnchor, constant: -10),
            panel.centerXAnchor.constraint(equalTo: tray.centerXAnchor),
        ])
    }

    /// Buttons side by side that keep their whole width in the copies'
    /// wider panel (see showPanel): spacers between sections give way.
    /// Below the panel's width, so the row, hidden, never widens the other
    /// pages.
    private static func buttonRow(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.alignment = .center
        row.spacing = spacing
        for v in views { v.setContentCompressionResistancePriority(UILayoutPriority(998), for: .horizontal) }
        return row
    }

    /// One of the copies' sections: its name over its buttons, and a note
    /// under them (the grid's size). With no name, a blank line keeps its
    /// buttons in line with the others'.
    private static func section(_ name: String?, _ buttons: UIView, below: UIView?) -> UIStackView {
        let label = UILabel()
        label.text = name ?? " "
        label.font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
        label.textColor = .secondaryLabel
        label.isAccessibilityElement = name != nil
        label.accessibilityTraits = .header
        var views: [UIView] = [label, buttons]
        if let b = below { views.append(b) }
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .vertical
        s.alignment = .leading
        s.spacing = 6
        return s
    }

    /// A thin upright line between sections.
    private static func sectionDivider() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 1),
            line.heightAnchor.constraint(equalToConstant: 62),
        ])
        return line
    }

    private static func row(_ name: String, _ slider: UISlider, _ value: UILabel?) -> UIStackView {
        let label = UILabel()
        label.text = name
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.widthAnchor.constraint(equalToConstant: 66).isActive = true
        var views: [UIView] = [label, slider]
        if let v = value {
            v.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            v.textAlignment = .right
            v.widthAnchor.constraint(equalToConstant: 52).isActive = true
            views.append(v)
        }
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = 10
        row.alignment = .center
        return row
    }

    /// One of two or more sliders laid side by side: its name and value
    /// (or swatch) above it.
    private static func cell(_ name: String, _ slider: UISlider, _ value: UIView?) -> UIStackView {
        let label = UILabel()
        label.text = name
        label.font = .preferredFont(forTextStyle: .subheadline)
        var top: [UIView] = [label, UIView()]
        if let v = value {
            if let l = v as? UILabel {
                l.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
                l.textAlignment = .right
            }
            top.append(v)
        }
        let heading = UIStackView(arrangedSubviews: top)
        heading.alignment = .center
        let c = UIStackView(arrangedSubviews: [heading, slider])
        c.axis = .vertical
        c.spacing = 2
        return c
    }

    private static func side(_ cells: [UIView]) -> UIStackView {
        let s = UIStackView(arrangedSubviews: cells)
        s.axis = .horizontal
        s.distribution = .fillEqually
        s.spacing = 18
        return s
    }

    private static func column(_ rows: [UIView]) -> UIStackView {
        let c = UIStackView(arrangedSubviews: rows)
        c.axis = .vertical
        c.spacing = 6
        return c
    }

    /// A button that stays on or off: tinted while on.
    private static func toggleButton(_ title: String, symbol: String) -> UIButton {
        var c = UIButton.Configuration.gray()
        c.title = title
        c.image = UIImage(systemName: symbol)
        c.imagePadding = 4
        c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        c.cornerStyle = .capsule
        c.buttonSize = .small
        c.titleLineBreakMode = .byClipping
        let b = UIButton(configuration: c)
        b.changesSelectionAsPrimaryAction = true
        b.configurationUpdateHandler = { button in
            var c = button.configuration
            c?.baseBackgroundColor = button.isSelected ? .tintColor : nil
            c?.baseForegroundColor = button.isSelected ? .white : nil
            button.configuration = c
        }
        b.titleLabel?.numberOfLines = 1
        return b
    }

    static func resetButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var c = UIButton.Configuration.gray()
        c.title = title
        c.cornerStyle = .capsule
        c.buttonSize = .small
        // One line, never wrapped.
        c.titleLineBreakMode = .byClipping
        let b = UIButton(configuration: c, primaryAction: UIAction { _ in action() })
        b.titleLabel?.numberOfLines = 1
        return b
    }

    /// The panel that shows: the tear's while tearing, else Transform,
    /// Skew and Distort while there are copies.
    private func showPanel() {
        var kind: Panel?
        if tearing {
            kind = .tear
        } else if editingGuide || editingLayer {
            kind = nil
        } else if renderer?.pieceStyle?.grid != nil {
            kind = .grid
        }
        panelKind = kind
        panelWidth?.constant = kind == .grid ? Self.gridPanelWidth : Self.pagePanelWidth
        for (k, page) in panelPages { page.isHidden = k != kind }
        panel.isHidden = kind == nil
        showStyle()
        Self.setLit(tearButton, tearing)
    }

    private func tearSlid() {
        renderer?.tearSize = sizeSlider.value.rounded()
        renderer?.tearScale = exp2(scaleSlider.value)
        showTearValues()
    }

    private func showTearValues() {
        sizeValue.text = "\(Int(sizeSlider.value.rounded())) pt"
        scaleValue.text = String(format: "%.2g×", Double(exp2(scaleSlider.value)))
    }

    /// No Copies.
    private func reset(_ kind: Panel) {
        guard let r = renderer, var style = r.pieceStyle else { return }
        r.notePieceEdit()
        switch kind {
        case .grid: style.grid = nil
        case .tear: return
        }
        r.setPieceStyle(style)
        showPanel()
        refresh()
    }

    /// Transform, Skew or Distort chosen. Leaving Distort, the whole grid
    /// leans through the first copy dragged there (the others go back on
    /// the grid); Distort starts from the grid as it leans.
    private func modeChosen() {
        guard let r = renderer, var style = r.pieceStyle, var g = style.grid else { return }
        let i = modeControl.selectedSegmentIndex
        let mode = Self.modes.indices.contains(i) ? Self.modes[i] : .transform
        guard mode != g.mode else { return }
        r.notePieceEdit()
        if mode == .distort {
            g.mode = .distort
        } else {
            g = g.skewedFromFirstPin(size: SIMD2<Float>(1, 1))
            g.mode = mode
        }
        style.grid = g
        r.setPieceStyle(style)
        showPanel()
        refresh()
    }

    /// Rotate or Scale turned on or off: the copies turned or sized at
    /// random (each keeps its turn and size while the grid changes). The
    /// first time one goes on, the grid gets its seed.
    private func jitterToggled() {
        guard let r = renderer, var style = r.pieceStyle, var g = style.grid else { return }
        r.notePieceEdit()
        g.rotates = rotateToggle.isSelected
        g.scales = scaleToggle.isSelected
        g.tinting = false
        Self.seed(&g)
        style.grid = g
        r.setPieceStyle(style)
        showPanel()
        refresh()
    }

    /// The grid's seed, the first time its copies are turned or sized.
    private static func seed(_ g: inout PieceGrid) {
        if (g.rotates || g.scales) && g.seed == 0 { g.seed = UInt32.random(in: 1..<PieceGrid.seedLimit) }
    }

    /// Scale's amount slid: Scale goes on with it.
    private func scaleAmountSlid() {
        guard let r = renderer, var style = r.pieceStyle, var g = style.grid else { return }
        g.scaleAmount = (scaleAmountControl.value * PieceGrid.maxScaleAmount * 100).rounded() / 100
        g.scales = true
        Self.seed(&g)
        style.grid = g
        r.setPieceStyle(style)
        showStyle()
        refresh()
    }

    /// Straighten: the copies back on a square grid, as first laid.
    private func straighten() {
        guard let r = renderer, var style = r.pieceStyle, var g = style.grid, g.isShaped else { return }
        r.notePieceEdit()
        g.skewX = .zero
        g.skewY = .zero
        g.pins = []
        style.grid = g
        r.setPieceStyle(style)
        showPanel()
        refresh()
    }

    /// The controls as the piece's repeats stand.
    private func showStyle() {
        guard let style = renderer?.pieceStyle else { return }
        if let g = style.grid {
            modeControl.selectedSegmentIndex = Self.modes.firstIndex(of: g.mode) ?? 0
            copiesLabel.text = "\(g.columns.count) × \(g.rows.count) grid"
            copiesLabel.accessibilityLabel = "\(g.columns.count) columns by \(g.rows.count) rows"
            straightenButton.isEnabled = g.isShaped
            rotateToggle.isSelected = g.rotates
            scaleToggle.isSelected = g.scales
            if !scaleAmountControl.isTracking {
                scaleAmountControl.value = g.clampedScaleAmount / PieceGrid.maxScaleAmount
            }
            scaleAmountControl.alpha = g.scales ? 1 : 0.55
        }
    }

    // MARK: State from the controller

    /// Copy and Remove show for cut marks, not a pasted image; Copy is used
    /// once (after it, the frame holds the copy). While tearing, Copy,
    /// Remove, Guide and Place wait.
    ///
    /// Fill shows for a selection (`cut`), not a pasted image or a guide.
    ///
    /// For the guide taken up to be moved (`guide`), Cancel, Copy and
    /// Fill go; Remove deletes the guide, Guide (filled) holds it again (as
    /// a tap outside the frame does) and Place releases it onto the page.
    ///
    /// A selection round nothing (the renderer's pieceIsEmpty) shows its
    /// outline alone, and only Fill and Cancel can be used until it is
    /// filled; the rest wait, dimmed. A tap outside drops it.
    func update(cut: Bool, copied: Bool, tearing: Bool, guide: Bool = false, layer: Bool = false, text: Bool = false) {
        editingGuide = guide
        editingLayer = layer
        textFrame = layer && text
        let empty = renderer?.pieceIsEmpty ?? false
        emptySelection = empty
        cancelButton.isHidden = guide
        tearButton.isHidden = layer
        guideButton.isHidden = layer
        editTextButton.isHidden = !(layer && text)
        rightDivider.isHidden = layer && !text
        copyButton.isHidden = !cut || guide
        cutButton.isHidden = !cut || guide
        cutButton.isEnabled = !tearing
        removeButton.isHidden = !cut && !guide
        leftDivider.isHidden = removeButton.isHidden
        fillButton.isHidden = !cut || guide
        // Flips for anything but a layer; Invert and To New Layer for a
        // selection.
        flipHButton.isHidden = layer
        flipVButton.isHidden = layer
        invertButton.isHidden = !cut || guide
        newLayerButton.isHidden = !cut || guide
        flipHButton.isEnabled = !tearing && !empty
        flipVButton.isEnabled = !tearing && !empty
        invertButton.isEnabled = !tearing && !empty
        newLayerButton.isEnabled = !tearing && !empty
        copyButton.isEnabled = !copied && !tearing && !empty
        removeButton.isEnabled = !tearing && !empty
        guideButton.isEnabled = !tearing && !empty
        placeButton.isEnabled = !tearing && !empty
        fillButton.isEnabled = !tearing
        cutButton.isEnabled = !tearing && !empty
        tearButton.isEnabled = !empty
        copyButton.accessibilityLabel = copied ? "Copied" : "Copy"
        copyButton.configuration?.image = UIImage(systemName: copied ? "doc.on.doc.fill" : "doc.on.doc",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 17,
                                                                                                 weight: .medium))
        removeButton.accessibilityLabel = guide ? "Delete Guide" : "Remove"
        removeButton.toolTip = removeButton.accessibilityLabel
        removeButton.configuration?.baseForegroundColor = .systemRed
        guideButton.accessibilityLabel = guide ? "Done" : "Create Guide"
        guideButton.toolTip = guideButton.accessibilityLabel
        placeButton.accessibilityLabel = guide ? "Release Guide" : layer ? "Done" : "Place"
        placeButton.toolTip = placeButton.accessibilityLabel
        tearButton.accessibilityLabel = tearing ? "Finish Tearing" : "Tear"
        tearButton.toolTip = tearButton.accessibilityLabel
        if tearing != self.tearing {
            self.tearing = tearing
            if !tearing { endTear() }
            for g in gestures { g.isEnabled = !tearing }
            if tearing {
                // The renderer's values (kept while the app runs).
                sizeSlider.value = renderer?.tearSize ?? sizeSlider.value
                scaleSlider.value = log2(renderer?.tearScale ?? 1)
                showTearValues()
            }
        }
        showPanel()
        refresh()
    }

    /// A new piece floats: the tray comes out with nothing chosen.
    func reset() {
        setTrayHidden(false, animated: false)
        showPanel()
    }

    // MARK: Tearing

    // Touches stop here: none reach the canvas view to draw or cut. While
    // tearing, one touch at a time (the Pencil or a finger) tears.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard tearing, tearTouch == nil, let t = touches.first(where: { t in
            !(t.view is UIControl) && t.view?.isDescendant(of: panel) != true &&
                t.view?.isDescendant(of: tray) != true
        }) else { return }
        tearTouch = t
        tear(t, event: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = tearTouch, touches.contains(t) else { return }
        tear(t, event: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = tearTouch, touches.contains(t) else { return }
        tear(t, event: event)
        endTear()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = tearTouch, touches.contains(t) else { return }
        endTear()
    }

    private func tear(_ t: UITouch, event: UIEvent?) {
        for touch in event?.coalescedTouches(for: t) ?? [t] {
            // The Pencil's force; a finger tears at a medium press.
            var force: Float = 0.5
            if touch.type == .pencil, touch.maximumPossibleForce > 0 {
                force = Float(touch.force / touch.maximumPossibleForce)
            }
            renderer?.tearMoved(toViewPoint: touch.preciseLocation(in: self), force: force,
                                time: touch.timestamp, scale: viewScale)
        }
    }

    private func endTear() {
        guard tearTouch != nil else { return }
        tearTouch = nil
        renderer?.tearEnded()
    }

    // MARK: The frame

    override func layoutSubviews() {
        super.layoutSubviews()
        if trayHidden { tray.transform = CGAffineTransform(translationX: 0, y: trayHeightBelowHandle) }
        refresh()
    }

    /// Redraws the frame where the piece now sits.
    func refresh() {
        corners = renderer?.pieceCorners(scale: viewScale) ?? []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard corners.count == 4 else {
            knob = nil
            cropHandles = []
            outer = []
            outline = nil
            copies = []
            dots = []
            repeatHandles = []
            for l in [frameLayer, frameShade, gridLayer, handleLayer, repeatLayer, meshLayer, dotLayer, pinLayer,
                      dimLayer] { l.path = nil }
            return
        }
        copies = renderer?.pieceCopies(scale: viewScale) ?? []
        outer = gridCorners()
        outline = copiesOutline()
        dimLayer.path = dimPath()
        // The knob stands off the middle of the top edge, away from the centre.
        let mid = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
        let c = center(of: corners)
        var n = CGPoint(x: mid.x - c.x, y: mid.y - c.y)
        let len = hypot(n.x, n.y)
        n = len > 0.01 ? CGPoint(x: n.x / len, y: n.y / len) : CGPoint(x: 0, y: -1)
        let k = CGPoint(x: mid.x + n.x * Self.knobDistance, y: mid.y + n.y * Self.knobDistance)
        knob = k
        let frame = CGMutablePath()
        frame.addLines(between: corners)
        frame.closeSubpath()
        frame.move(to: mid)
        frame.addLine(to: k)
        frameLayer.path = frame
        frameShade.path = frame
        // The copies' outer edge, dashed.
        gridLayer.path = copies.count > 1 ? outline : nil
        // A selection round nothing: its outline, dashed, and no handles
        // (nothing to move until it is filled).
        if emptySelection {
            let lasso = CGMutablePath()
            if let r = renderer, let points = r.pieceOutline(), points.count >= 3 {
                Self.addOutline(points, to: lasso) { r.viewPoint(fromCanvasPoint: $0, scale: self.viewScale) }
            }
            frameLayer.path = lasso
            frameShade.path = lasso
            frameLayer.lineDashPattern = [6, 4]
            gridLayer.path = nil
            knob = nil
            handleLayer.path = nil
            repeatLayer.path = nil
            meshLayer.path = nil
            dotLayer.path = nil
            pinLayer.path = nil
            repeatHandles = []
            cropHandles = []
            dots = []
            return
        }
        // While tearing, the frame alone, dashed, and no handles.
        if tearing {
            let torn = CGMutablePath()
            torn.addLines(between: corners)
            torn.closeSubpath()
            frameLayer.path = torn
            frameShade.path = torn
            frameLayer.lineDashPattern = [6, 4]
            handleLayer.path = nil
            repeatLayer.path = nil
            meshLayer.path = nil
            dotLayer.path = nil
            pinLayer.path = nil
            repeatHandles = []
            cropHandles = []
            dots = []
            return
        }
        frameLayer.lineDashPattern = nil
        let handles = CGMutablePath()
        for p in corners { handles.addEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)) }
        handles.addEllipse(in: CGRect(x: k.x - 7, y: k.y - 7, width: 14, height: 14))
        // The crop handles: a short bar along the middle of each side.
        cropHandles = []
        if renderer?.pieceCanCrop == true {
            for i in 0..<4 {
                let a = corners[i], b = corners[(i + 1) % 4]
                let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let len = hypot(b.x - a.x, b.y - a.y)
                guard len > 1 else { continue }
                let u = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
                let half = min(10, len / 4)
                let bar = CGMutablePath()
                bar.addRoundedRect(in: CGRect(x: -half, y: -3, width: 2 * half, height: 6), cornerWidth: 3, cornerHeight: 3,
                                   transform: CGAffineTransform(a: u.x, b: u.y, c: -u.y, d: u.x, tx: m.x, ty: m.y))
                handles.addPath(bar)
                cropHandles.append(m)
            }
            if cropHandles.count != 4 { cropHandles = [] }
        }
        handleLayer.path = handles
        // The repeat handles: off the copies' outer corners, away from the
        // middle (the guide being moved has none, nor copies; nor has a
        // picture layer).
        guard !editingGuide && !editingLayer else {
            repeatHandles = []
            repeatLayer.path = nil
            meshLayer.path = nil
            dotLayer.path = nil
            pinLayer.path = nil
            dots = []
            return
        }
        let oc = center(of: outer)
        repeatHandles = outer.map { p in
            var d = CGPoint(x: p.x - oc.x, y: p.y - oc.y)
            let l = hypot(d.x, d.y)
            d = l > 0.01 ? CGPoint(x: d.x / l, y: d.y / l) : CGPoint(x: 0, y: -1)
            return CGPoint(x: p.x + d.x * Self.repeatDistance, y: p.y + d.y * Self.repeatDistance)
        }
        // Each drawn as a small square holding a 2 x 2 grid.
        let r = CGMutablePath()
        for p in repeatHandles {
            let box = CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)
            r.addRoundedRect(in: box, cornerWidth: 3, cornerHeight: 3)
            r.move(to: CGPoint(x: box.midX, y: box.minY + 3))
            r.addLine(to: CGPoint(x: box.midX, y: box.maxY - 3))
            r.move(to: CGPoint(x: box.minX + 3, y: box.midY))
            r.addLine(to: CGPoint(x: box.maxX - 3, y: box.midY))
        }
        repeatLayer.path = r
        drawDots()
    }

    /// Thin lines joining each copy's middle to its neighbours across and
    /// down (the grid as it is shaped); the blue dot of the copy hovered
    /// over or being dragged (the dots are there to grab all the same);
    /// and a red ring round each copy dragged in Distort, with an X while
    /// it is hovered over. The piece's own middle has no dot: dragging
    /// inside it moves everything.
    private func drawDots() {
        guard copies.count > 1, let g = renderer?.pieceStyle?.grid else {
            dots = []
            meshLayer.path = nil
            dotLayer.path = nil
            pinLayer.path = nil
            return
        }
        var at: [Int: CGPoint] = [:]
        let cols = g.columns.count
        func key(_ i: Int, _ j: Int) -> Int { (j - g.rows.lowerBound) * cols + (i - g.columns.lowerBound) }
        for k in copies { at[key(k.column, k.row)] = k.centre }
        let mesh = CGMutablePath()
        for k in copies {
            if g.columns.contains(k.column + 1), let e = at[key(k.column + 1, k.row)] {
                mesh.move(to: k.centre)
                mesh.addLine(to: e)
            }
            if g.rows.contains(k.row + 1), let e = at[key(k.column, k.row + 1)] {
                mesh.move(to: k.centre)
                mesh.addLine(to: e)
            }
        }
        meshLayer.path = mesh
        dots = copies.filter { $0.column != 0 || $0.row != 0 }.map { ($0.column, $0.row, $0.centre) }
        let pinned = Set(g.livePins.map { key($0.column, $0.row) })
        // The copy being dragged, and the one hovered over: its dot if
        // the hover is near one, else the copy it is over.
        var dragging: Int?
        if case .copy(let i, let j)? = grab { dragging = key(i, j) }
        var hoverDot: Int?, hoverCopy: Int?
        if let h = hoverPoint {
            if let d = dot(near: h) { hoverDot = key(d.column, d.row) }
            hoverCopy = hoverDot ?? copies.first(where: { k in
                (k.column != 0 || k.row != 0) && k.corners.count == 4 && Self.quad(k.corners).contains(h)
            }).map { key($0.column, $0.row) }
        }
        let d = CGMutablePath(), rings = CGMutablePath()
        let r = Self.dotRadius
        for dot in dots {
            let k = key(dot.column, dot.row)
            let ring = CGRect(x: dot.at.x - r - 3, y: dot.at.y - r - 3, width: 2 * r + 6, height: 2 * r + 6)
            if pinned.contains(k) {
                rings.addEllipse(in: ring)
                if k == hoverDot, k != dragging {
                    // An X: a tap lets this copy go back.
                    let x = r * 0.75
                    rings.move(to: CGPoint(x: dot.at.x - x, y: dot.at.y - x))
                    rings.addLine(to: CGPoint(x: dot.at.x + x, y: dot.at.y + x))
                    rings.move(to: CGPoint(x: dot.at.x + x, y: dot.at.y - x))
                    rings.addLine(to: CGPoint(x: dot.at.x - x, y: dot.at.y + x))
                    continue
                }
            }
            if k == hoverCopy || k == dragging {
                d.addEllipse(in: CGRect(x: dot.at.x - r, y: dot.at.y - r, width: 2 * r, height: 2 * r))
            }
        }
        dotLayer.path = d
        pinLayer.path = rings
    }

    private static func quad(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: pts)
        path.closeSubpath()
        return path
    }

    /// The copy's dot nearest `p`, if it is within reach.
    private func dot(near p: CGPoint) -> (column: Int, row: Int, at: CGPoint)? {
        guard let d = dots.min(by: { hypot(p.x - $0.at.x, p.y - $0.at.y) < hypot(p.x - $1.at.x, p.y - $1.at.y) }),
              hypot(p.x - d.at.x, p.y - d.at.y) <= Self.dotReach else { return nil }
        return d
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: hoverPoint = g.location(in: self)
        default: hoverPoint = nil
        }
        refresh()
    }

    /// A copy dragged in Distort, let go: it goes back where the grid
    /// puts it (a step Undo takes back).
    private func unpin(column i: Int, row j: Int) -> Bool {
        guard let r = renderer, var style = r.pieceStyle, var g = style.grid, g.mode == .distort,
              let k = g.pins.firstIndex(where: { $0.column == i && $0.row == j }) else { return false }
        r.notePieceEdit()
        g.pins.remove(at: k)
        style.grid = g
        r.setPieceStyle(style)
        refresh()
        return true
    }

    /// The piece's axes on screen: a step across and down its width and height.
    private var axes: (x: CGPoint, y: CGPoint)? {
        guard corners.count == 4 else { return nil }
        return (CGPoint(x: corners[1].x - corners[0].x, y: corners[1].y - corners[0].y),
                CGPoint(x: corners[3].x - corners[0].x, y: corners[3].y - corners[0].y))
    }

    private func copy(_ i: Int, _ j: Int) -> Renderer.PieceCopyOnScreen? {
        copies.first { $0.column == i && $0.row == j }
    }

    /// The grid of copies' outer corners on screen: the corner copies'
    /// own outer corners (the piece's corners with no copies).
    private func gridCorners() -> [CGPoint] {
        guard copies.count > 1, let g = renderer?.pieceStyle?.grid,
              let tl = copy(g.columns.lowerBound, g.rows.lowerBound), let tr = copy(g.columns.upperBound, g.rows.lowerBound),
              let br = copy(g.columns.upperBound, g.rows.upperBound), let bl = copy(g.columns.lowerBound, g.rows.upperBound)
        else { return corners }
        return [tl.corners[0], tr.corners[1], br.corners[2], bl.corners[3]]
    }

    /// The outline round the copies: along the outer edges of the copies
    /// on the grid's edge, clockwise from the top left.
    /// The shade's shape: the whole view, less what floats (the cut's own
    /// outline, or each copy's frame, or the piece's frame), even-odd.
    private func dimPath() -> CGPath {
        let path = CGMutablePath()
        path.addRect(bounds.insetBy(dx: -2, dy: -2))
        if copies.count > 1 {
            for c in copies where c.corners.count == 4 {
                path.addLines(between: c.corners)
                path.closeSubpath()
            }
        } else if let r = renderer, let points = r.pieceOutline(), points.count >= 3 {
            let shown = points.map { r.viewPoint(fromCanvasPoint: $0, scale: viewScale) }
            path.addLines(between: shown)
            path.closeSubpath()
        } else if corners.count == 4 {
            path.addLines(between: corners)
            path.closeSubpath()
        }
        return path
    }

    private func copiesOutline() -> CGPath? {
        let path = CGMutablePath()
        guard copies.count > 1, let g = renderer?.pieceStyle?.grid else {
            guard corners.count == 4 else { return nil }
            path.addLines(between: corners)
            path.closeSubpath()
            return path
        }
        var pts: [CGPoint] = []
        for i in g.columns { if let k = copy(i, g.rows.lowerBound) { pts += [k.corners[0], k.corners[1]] } }
        for j in g.rows { if let k = copy(g.columns.upperBound, j) { pts += [k.corners[1], k.corners[2]] } }
        for i in g.columns.reversed() { if let k = copy(i, g.rows.upperBound) { pts += [k.corners[2], k.corners[3]] } }
        for j in g.rows.reversed() { if let k = copy(g.columns.lowerBound, j) { pts += [k.corners[3], k.corners[0]] } }
        guard pts.count >= 3 else { return nil }
        path.addLines(between: pts)
        path.closeSubpath()
        return path
    }

    private func center(of pts: [CGPoint]) -> CGPoint {
        CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    /// Inside the piece, one of its copies, or the outline round them.
    private func isInside(_ p: CGPoint) -> Bool {
        if outline?.contains(p) == true { return true }
        for k in copies where k.corners.count == 4 {
            let path = CGMutablePath()
            path.addLines(between: k.corners)
            path.closeSubpath()
            if path.contains(p) { return true }
        }
        return false
    }

    private func grabKind(at p: CGPoint) -> Grab? {
        // The nearest of the knob, the corners and the crop handles.
        var best: (Grab, CGFloat)?
        func consider(_ g: Grab, _ q: CGPoint, _ reach: CGFloat) {
            let d = hypot(p.x - q.x, p.y - q.y)
            if d <= reach, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (g, d) }
        }
        if let k = knob { consider(.turn, k, Self.grabRadius) }
        for q in corners { consider(.scale, q, Self.grabRadius) }
        for (i, q) in cropHandles.enumerated() { consider(.crop(side: i), q, 22) }
        if let b = best { return b.0 }
        if let i = repeatHandles.indices.min(by: { a, b in
            hypot(p.x - repeatHandles[a].x, p.y - repeatHandles[a].y) <
                hypot(p.x - repeatHandles[b].x, p.y - repeatHandles[b].y)
        }), hypot(p.x - repeatHandles[i].x, p.y - repeatHandles[i].y) <= 24 {
            return .repeats(corner: i)
        }
        if let d = dot(near: p) { return .copy(column: d.column, row: d.row) }
        return isInside(p) ? .move : nil
    }

    private func canvasPoint(_ p: CGPoint) -> SIMD2<Float> {
        renderer?.canvasPoint(fromViewPoint: p, scale: viewScale) ?? SIMD2<Float>(0, 0)
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let r = renderer else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            // Where the touch went down, not where the drag was recognised.
            let t = g.translation(in: self)
            grabStart = CGPoint(x: p.x - t.x, y: p.y - t.y)
            // Anywhere off the handles moves it, outside it too (a small
            // piece is hard to take hold of between its handles). A tap
            // outside still places it (see tapped). For a layer, the
            // Pencil outside is a stroke the layer can't take.
            let at = grabKind(at: grabStart)
            if at == nil, editingLayer, dragDraws, !moveTool {
                grab = nil
                onBlockedStroke?()
                return
            }
            grab = at ?? .move
            startPose = r.piecePose
            startGrid = r.pieceStyle?.grid
            startCrop = r.pieceFrame
            if case .copy(let i, let j)? = grab { startOffset = r.pieceCopyOffset(column: i, row: j) }
            if grab != nil { r.notePieceEdit() }
        case .changed:
            guard let kind = grab, let start = startPose else { return }
            var pose = start
            // Scaled and turned about the frame's middle (the crop's).
            let pivot = boxCenter(start)
            let c = r.viewPoint(fromCanvasPoint: pivot, scale: viewScale)
            switch kind {
            case .move:
                pose.center = start.center + canvasPoint(p) - canvasPoint(grabStart)
            case .scale:
                let d0 = max(hypot(grabStart.x - c.x, grabStart.y - c.y), 1)
                pose.scale = start.scale * Float(hypot(p.x - c.x, p.y - c.y) / d0)
                pose = posed(pose, boxAt: pivot)
            case .turn:
                let a0 = atan2(grabStart.y - c.y, grabStart.x - c.x), a1 = atan2(p.y - c.y, p.x - c.x)
                pose.rotation = start.rotation + Float(a1 - a0)
                // Shift: on the page's 45° steps.
                if TurnSnap.shift(g) { pose.rotation = Float(TurnSnap.stepped(CGFloat(pose.rotation))) }
                pose = posed(pose, boxAt: pivot)
            case .crop(let side):
                dragCrop(side: side, by: CGPoint(x: p.x - grabStart.x, y: p.y - grabStart.y))
                return
            case .repeats(let corner):
                dragRepeats(corner: corner, by: CGPoint(x: p.x - grabStart.x, y: p.y - grabStart.y))
                return
            case .copy(let i, let j):
                dragCopy(column: i, row: j, by: CGPoint(x: p.x - grabStart.x, y: p.y - grabStart.y))
                return
            }
            r.setPiecePose(pose)
            refresh()
        default:
            let wasCopy: Bool
            if case .copy? = grab { wasCopy = true } else { wasCopy = false }
            let posed = grab != nil
            grab = nil
            startPose = nil
            startGrid = nil
            startCrop = nil
            if wasCopy { refresh() }
            if posed { onPoseSettled?() }
        }
    }

    /// A crop handle dragged by `d` (view points): that side of the crop
    /// moves in or out (no further out than the piece goes), the piece
    /// staying where it is. With copies, they close up or spread to the
    /// new size.
    private func dragCrop(side: Int, by d: CGPoint) {
        guard let r = renderer, let start = startCrop, let full = r.pieceFullSize,
              let move = r.pieceLocal(fromViewMove: d, at: grabStart, scale: viewScale) else { return }
        var c = start
        let least: Float = 8
        // In to crop it, out past it (up to twice its size each way) for
        // room round it.
        let far = full * 2
        switch side {
        case 0: c.y = min(max(start.y + move.y, -far.y), c.w - least)
        case 1: c.z = max(min(start.z + move.x, full.x + far.x), c.x + least)
        case 2: c.w = max(min(start.w + move.y, full.y + far.y), c.y + least)
        default: c.x = min(max(start.x + move.x, -far.x), c.z - least)
        }
        if r.setPieceCrop(c) { refresh() }
    }

    /// Where the frame's middle (the crop's) lands at `pose` (canvas pixels).
    private func boxCenter(_ pose: Renderer.PiecePose) -> SIMD2<Float> {
        pose.apply(renderer?.pieceBoxShift ?? .zero)
    }

    /// `pose` moved so the frame's middle lands at `m`.
    private func posed(_ pose: Renderer.PiecePose, boxAt m: SIMD2<Float>) -> Renderer.PiecePose {
        var out = pose
        out.center = m - (boxCenter(pose) - pose.center)
        return out
    }

    /// A copy's dot dragged by `d` (view points). Transform: the grid's
    /// spacing across and down grows or shrinks so that copy follows the
    /// touch as near as it can, the grid staying as it leans. Skew: the whole grid
    /// leans and spreads so that copy follows the touch, the piece staying
    /// put. Distort: the copy follows the touch and stays where it is
    /// left, and the grid bends smoothly between it, the other dragged
    /// copies, the piece and the corner copies.
    private func dragCopy(column i: Int, row j: Int, by d: CGPoint) {
        guard let r = renderer, var style = r.pieceStyle, var g = startGrid,
              let share = r.pieceShare(fromViewMove: d, at: grabStart, scale: viewScale) else { return }
        switch g.mode {
        case .transform:
            g.stretch(column: i, row: j, by: share)
        case .skew:
            g.lean(column: i, row: j, by: share)
        case .distort:
            let offset = startOffset + share
            if let k = g.pins.firstIndex(where: { $0.column == i && $0.row == j }) {
                g.pins[k].offset = offset
            } else {
                g.pins.append(PieceGrid.Pin(column: i, row: j, offset: offset))
            }
        }
        style.grid = g
        r.setPieceStyle(style)
        refresh()
    }

    /// A repeat handle dragged by `d` (view points): copies are added
    /// (or taken away) that way, one for each step of the grid the handle
    /// has gone, across and down (along the grid as it leans).
    private func dragRepeats(corner: Int, by d: CGPoint) {
        guard let r = renderer, var style = r.pieceStyle, let a = axes else { return }
        let start = startGrid ?? PieceGrid(columns: 0...0, rows: 0...0, gap: Self.usualGap)
        // The grid's steps on screen: across (one column) and down (one row).
        let st = start.steps(size: SIMD2<Float>(1, 1))
        let across = CGPoint(x: a.x.x * CGFloat(st.x.x) + a.y.x * CGFloat(st.x.y),
                             y: a.x.y * CGFloat(st.x.x) + a.y.y * CGFloat(st.x.y))
        let downStep = CGPoint(x: a.x.x * CGFloat(st.y.x) + a.y.x * CGFloat(st.y.y),
                               y: a.x.y * CGFloat(st.y.x) + a.y.y * CGFloat(st.y.y))
        let det = across.x * downStep.y - across.y * downStep.x
        guard abs(det) > 1 else { return }
        // The move in steps across and down.
        let along = (d.x * downStep.y - d.y * downStep.x) / det
        let down = (across.x * d.y - across.y * d.x) / det
        // Top left, top right, bottom right, bottom left: which way each grows.
        let right = corner == 1 || corner == 2, below = corner == 2 || corner == 3
        var grid = start
        let nx = Int(along.rounded()), ny = Int(down.rounded())
        if right {
            grid.columns = start.columns.lowerBound...max(start.columns.upperBound + nx, 0)
        } else {
            grid.columns = min(start.columns.lowerBound + nx, 0)...start.columns.upperBound
        }
        if below {
            grid.rows = start.rows.lowerBound...max(start.rows.upperBound + ny, 0)
        } else {
            grid.rows = min(start.rows.lowerBound + ny, 0)...start.rows.upperBound
        }
        guard grid.count <= PieceGrid.maxCopies else { return }
        // Copies taken away take their pins with them.
        grid.pins = grid.pins.filter { grid.columns.contains($0.column) && grid.rows.contains($0.row) }
        let next: PieceGrid? = grid.count > 1 ? grid : nil
        guard next != style.grid else { return }
        style.grid = next
        r.setPieceStyle(style)
        showPanel()
        refresh()
    }

    @objc private func twoFingers(_ g: UIGestureRecognizer) {
        guard let r = renderer else { return }
        let active: (UIGestureRecognizer) -> Bool = { $0.state == .began || $0.state == .changed }
        guard active(pinch) || active(twist) else {
            if twoFingerStart != nil {
                twoFingerStart = nil
                onPoseSettled?()
            }
            return
        }
        let centroid = g.location(in: self)
        if twoFingerStart == nil, let pose = r.piecePose {
            twoFingerStart = (pose, centroid)
            r.notePieceEdit()
            // Each gesture counts from here.
            pinch.scale = 1
            twist.rotation = 0
        }
        guard let start = twoFingerStart else { return }
        var pose = start.pose
        pose.scale = start.pose.scale * Float(pinch.scale)
        pose.rotation = start.pose.rotation + Float(twist.rotation)
        if TurnSnap.shift(twist) || TurnSnap.shift(g) {
            pose.rotation = Float(TurnSnap.stepped(CGFloat(pose.rotation)))
        }
        // About the frame's middle (the crop's), carried with the fingers.
        pose = posed(pose, boxAt: boxCenter(start.pose) + canvasPoint(centroid) - canvasPoint(start.centroid))
        r.setPiecePose(pose)
        refresh()
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        let kind = grabKind(at: p)
        // A tap on a copy dragged in Distort (its red ring) lets it go.
        if case .copy(let i, let j)? = kind { _ = unpin(column: i, row: j); return }
        if kind == nil { if editingGuide { onGuide?() } else { onPlace?() } }
    }

    @objc private func twoFingerTapped() {
        onUndo?()
    }

    @objc private func threeFingerTapped() {
        onRedo?()
    }

    /// After Undo: the frame, panel and sliders as the piece now stands.
    func pieceChanged() {
        showPanel()
        refresh()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === pinch && other === twist) || (g === twist && other === pinch)
    }

    // A selection round nothing is not moved, scaled or turned: only a tap
    // (outside, to drop it) and the undo and redo taps.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if emptySelection, g === dragGesture || g === pinch || g === twist { return false }
        if g === textDoubleTap {
            guard textFrame, case .move? = grabKind(at: g.location(in: self)) else { return false }
            return true
        }
        return super.gestureRecognizerShouldBegin(g)
    }

    @objc private func textDoubleTapped() {
        guard textFrame else { return }
        onEditText?()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // The tray and panel take their own touches.
        if let v = touch.view, v.isDescendant(of: tray) || v.isDescendant(of: panel) { return false }
        let takes = !(touch.view is UIControl) && !(touch.view?.superview is UIControl)
        if takes, g === dragGesture { dragDraws = CanvasView.draws(touch) }
        return takes
    }
}

/// The guide's menu: a button at the guide's top right corner and, when it
/// is tapped, a panel with the guide's tint (none, or a hue), its opacity,
/// Edit Guide, Delete Guide and Release Guide. Everywhere else, touches go through to the
/// canvas, which is drawn on as usual under the guide.
final class GuideOverlay: UIView {
    weak var renderer: Renderer?
    var onEdit: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Delete Guide was pressed (the app asks first).
    var onDelete: (() -> Void)?

    private let menuButton = UIButton(type: .system)
    private let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let noTint = UIButton(type: .system)
    private let hues = HueStrip()
    private let opacity = UISlider()
    private let opacityValue = UILabel()
    private var corners: [CGPoint] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        var menu = UIButton.Configuration.filled()
        menu.image = UIImage(systemName: "line.3.horizontal")
        menu.cornerStyle = .capsule
        menuButton.configuration = menu
        menuButton.accessibilityLabel = "Guide"
        menuButton.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        menuButton.addAction(UIAction { [weak self] _ in self?.togglePanel() }, for: .touchUpInside)
        addSubview(menuButton)
        buildPanel()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func buildPanel() {
        panel.layer.cornerRadius = 14
        panel.clipsToBounds = true
        panel.isHidden = true

        var none = UIButton.Configuration.gray()
        none.title = "None"
        none.cornerStyle = .capsule
        noTint.configuration = none
        noTint.addAction(UIAction { [weak self] _ in self?.setTint(nil) }, for: .touchUpInside)
        hues.accessibilityLabel = "Tint"
        hues.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.setTint(self.hues.hue)
        }, for: .valueChanged)
        let tintLabel = Self.label("Tint")
        let tintRow = UIStackView(arrangedSubviews: [tintLabel, noTint, hues])
        tintRow.spacing = 10
        tintRow.alignment = .center
        hues.heightAnchor.constraint(equalToConstant: 28).isActive = true

        opacity.minimumValue = 0.05
        opacity.maximumValue = 1
        opacity.accessibilityLabel = "Guide opacity"
        opacity.addAction(UIAction { [weak self] _ in self?.opacitySlid() }, for: .valueChanged)
        opacityValue.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        opacityValue.textAlignment = .right
        opacityValue.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let opacityRow = UIStackView(arrangedSubviews: [Self.label("Opacity"), opacity, opacityValue])
        opacityRow.spacing = 10
        opacityRow.alignment = .center

        var edit = UIButton.Configuration.gray()
        edit.title = "Edit Guide"
        edit.cornerStyle = .capsule
        let editButton = UIButton(configuration: edit)
        editButton.addAction(UIAction { [weak self] _ in self?.closePanel(); self?.onEdit?() }, for: .touchUpInside)
        var release = UIButton.Configuration.filled()
        release.title = "Release Guide"
        release.cornerStyle = .capsule
        let releaseButton = UIButton(configuration: release)
        releaseButton.addAction(UIAction { [weak self] _ in self?.closePanel(); self?.onRelease?() },
                                for: .touchUpInside)
        var delete = UIButton.Configuration.gray()
        delete.title = "Delete Guide"
        delete.cornerStyle = .capsule
        delete.baseForegroundColor = .systemRed
        let deleteButton = UIButton(configuration: delete)
        deleteButton.addAction(UIAction { [weak self] _ in self?.closePanel(); self?.onDelete?() },
                               for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [deleteButton, releaseButton])
        buttons.spacing = 12
        buttons.distribution = .fillEqually
        // What each does with the marks.
        let note = UILabel()
        note.text = "Release puts the guide on the page where it is. Delete removes it and leaves nothing behind."
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.numberOfLines = 0

        let column = UIStackView(arrangedSubviews: [tintRow, opacityRow, editButton, buttons, note])
        column.axis = .vertical
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -14),
            column.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -12),
        ])
        addSubview(panel)
    }

    private static func label(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.widthAnchor.constraint(equalToConstant: 60).isActive = true
        return l
    }

    private func setTint(_ hue: CGFloat?) {
        if let h = hue {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            UIColor(hue: h, saturation: 1, brightness: 1, alpha: 1).getRed(&r, green: &g, blue: &b, alpha: nil)
            renderer?.guideTint = SIMD3<Float>(Float(r), Float(g), Float(b))
        } else {
            renderer?.guideTint = nil
        }
        showValues()
    }

    private func opacitySlid() {
        renderer?.guideOpacity = opacity.value
        showValues()
    }

    private func showValues() {
        let tinted = renderer?.guideTint != nil
        hues.showsThumb = tinted
        noTint.configuration?.baseForegroundColor = tinted ? nil : .white
        noTint.configuration?.baseBackgroundColor = tinted ? nil : .tintColor
        opacityValue.text = "\(Int((opacity.value * 100).rounded()))%"
    }

    private func togglePanel() {
        if panel.isHidden {
            opacity.value = renderer?.guideOpacity ?? opacity.value
            if let t = renderer?.guideTint {
                var h: CGFloat = 0
                UIColor(red: CGFloat(t.x), green: CGFloat(t.y), blue: CGFloat(t.z), alpha: 1)
                    .getHue(&h, saturation: nil, brightness: nil, alpha: nil)
                hues.hue = h
            }
            showValues()
            panel.isHidden = false
            layoutPanel()
        } else {
            closePanel()
        }
    }

    func closePanel() {
        panel.isHidden = true
    }

    // Only the button and the open panel take touches; a touch anywhere
    // else closes the panel and goes on to the canvas.
    override func point(inside p: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden else { return false }
        if !menuButton.isHidden, menuButton.frame.insetBy(dx: -6, dy: -6).contains(p) { return true }
        if !panel.isHidden {
            if panel.frame.contains(p) { return true }
            DispatchQueue.main.async { [weak self] in self?.closePanel() }
        }
        return false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }

    /// Moves the button (and the panel with it) to where the guide now sits
    /// on screen; hides them when there is no guide.
    func refresh() {
        corners = renderer?.guideCorners(scale: (superview ?? self).contentScaleFactor) ?? []
        guard corners.count == 4 else {
            menuButton.isHidden = true
            closePanel()
            return
        }
        menuButton.isHidden = false
        // Off the top right corner, away from the centre, kept on screen.
        let c = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        let k = corners[1]
        var n = CGPoint(x: k.x - c.x, y: k.y - c.y)
        let len = hypot(n.x, n.y)
        n = len > 0.01 ? CGPoint(x: n.x / len, y: n.y / len) : CGPoint(x: 0.7, y: -0.7)
        let half = menuButton.bounds.width / 2
        let area = bounds.inset(by: safeAreaInsets).insetBy(dx: half + 8, dy: half + 8)
        var at = CGPoint(x: k.x + n.x * 26, y: k.y + n.y * 26)
        if area.width > 0, area.height > 0 {
            at.x = min(max(at.x, area.minX), area.maxX)
            at.y = min(max(at.y, area.minY), area.maxY)
        }
        menuButton.center = at
        if !panel.isHidden { layoutPanel() }
    }

    /// The panel hangs below the button (above it near the bottom), inside
    /// the screen.
    private func layoutPanel() {
        let size = panel.systemLayoutSizeFitting(CGSize(width: 340, height: UIView.layoutFittingCompressedSize.height),
                                                 withHorizontalFittingPriority: .required,
                                                 verticalFittingPriority: .fittingSizeLevel)
        let area = bounds.inset(by: safeAreaInsets).insetBy(dx: 12, dy: 12)
        let b = menuButton.frame
        var origin = CGPoint(x: b.maxX - size.width, y: b.maxY + 8)
        if origin.y + size.height > area.maxY { origin.y = b.minY - 8 - size.height }
        origin.x = min(max(origin.x, area.minX), max(area.minX, area.maxX - size.width))
        origin.y = min(max(origin.y, area.minY), max(area.minY, area.maxY - size.height))
        panel.frame = CGRect(origin: origin, size: size)
    }
}

/// A strip of every hue, left to right; dragging along it picks one.
final class HueStrip: UIControl {
    var hue: CGFloat = 0 { didSet { setNeedsLayout() } }
    var showsThumb = false { didSet { thumb.isHidden = !showsThumb } }
    private let strip = CAGradientLayer()
    private let thumb = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.startPoint = CGPoint(x: 0, y: 0.5)
        strip.endPoint = CGPoint(x: 1, y: 0.5)
        strip.colors = (0...6).map { UIColor(hue: CGFloat($0) / 6, saturation: 1, brightness: 1, alpha: 1).cgColor }
        strip.cornerRadius = 6
        layer.addSublayer(strip)
        thumb.borderColor = UIColor.white.cgColor
        thumb.borderWidth = 3
        thumb.shadowOpacity = 0.4
        thumb.shadowRadius = 2
        thumb.shadowOffset = .zero
        thumb.isHidden = true
        layer.addSublayer(thumb)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.frame = bounds.insetBy(dx: 0, dy: 4)
        let d = bounds.height
        thumb.frame = CGRect(x: hue * bounds.width - d / 2, y: 0, width: d, height: d)
        thumb.cornerRadius = d / 2
        thumb.backgroundColor = UIColor(hue: hue, saturation: 1, brightness: 1, alpha: 1).cgColor
        CATransaction.commit()
    }

    private func pick(_ t: UITouch) {
        hue = min(max(t.location(in: self).x / max(bounds.width, 1), 0), 0.999)
        showsThumb = true
        setNeedsLayout()
        sendActions(for: .valueChanged)
    }

    override func beginTracking(_ t: UITouch, with event: UIEvent?) -> Bool {
        pick(t)
        return true
    }

    override func continueTracking(_ t: UITouch, with event: UIEvent?) -> Bool {
        pick(t)
        return true
    }
}

/// The ruler's strip, drawn lying flat (RulerOverlay turns it): a pale
/// blue fill, a blue outline, sixteenth-inch ticks along both edges and
/// the inches numbered down the middle, out both ways from 0.
final class RulerBand: UIView {
    static let ink = UIColor(red: 0.16, green: 0.45, blue: 0.85, alpha: 1)
    static let fill = UIColor(red: 0.62, green: 0.82, blue: 1.0, alpha: 0.32)
    var pointsPerInch: CGFloat = 132 { didSet { setNeedsDisplay() } }
    /// Where 0 sits, from the strip's middle along it (points).
    var zeroOffset: CGFloat = 0 { didSet { if zeroOffset != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let b = bounds
        g.setFillColor(Self.fill.cgColor)
        g.fill(b)
        g.setStrokeColor(Self.ink.cgColor)
        g.setLineWidth(1)
        g.stroke(b.insetBy(dx: 0.5, dy: 0.5))

        let zero = b.midX + zeroOffset
        let step = pointsPerInch / 16
        let first = Int(((rect.minX - 2 - zero) / step).rounded(.down))
        let last = Int(((rect.maxX + 2 - zero) / step).rounded(.up))
        guard last >= first else { return }
        let ticks = CGMutablePath()
        for i in first...last {
            let x = (zero + CGFloat(i) * step).rounded() + 0.25
            let k = abs(i)
            let len: CGFloat = k % 16 == 0 ? 24 : k % 8 == 0 ? 17 : k % 4 == 0 ? 12 : k % 2 == 0 ? 8 : 5
            ticks.move(to: CGPoint(x: x, y: b.minY))
            ticks.addLine(to: CGPoint(x: x, y: b.minY + len))
            ticks.move(to: CGPoint(x: x, y: b.maxY))
            ticks.addLine(to: CGPoint(x: x, y: b.maxY - len))
        }
        g.addPath(ticks)
        g.setLineWidth(0.75)
        g.strokePath()
        // 0: a line across the strip.
        if zero >= rect.minX - 1, zero <= rect.maxX + 1 {
            g.move(to: CGPoint(x: zero, y: b.minY))
            g.addLine(to: CGPoint(x: zero, y: b.maxY))
            g.setLineWidth(1.25)
            g.strokePath()
        }
        let font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Self.ink]
        for i in Int((CGFloat(first) / 16).rounded(.down))...Int((CGFloat(last) / 16).rounded(.up)) {
            let x = zero + CGFloat(i) * pointsPerInch
            let text = "\(abs(i))" as NSString
            let size = text.size(withAttributes: attrs)
            // Beside its tick (0's number sits right of its line).
            let at = CGPoint(x: i == 0 ? x + 4 : x - size.width / 2, y: b.midY - size.height / 2)
            guard at.x + size.width >= rect.minX, at.x <= rect.maxX else { continue }
            text.draw(at: at, withAttributes: attrs)
        }
    }
}

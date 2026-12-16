// PatternLayers.swift
//
// Pattern layers (PatternRepeat): the tile's frame over the canvas, whose
// handles size it, and the top bar's repeat options while one is open.
// What is drawn anywhere on the pattern is drawn into the tile, and the
// tile repeats over the whole canvas (Renderer.setPattern).

import UIKit

/// The tile's frame on the canvas: a dashed outline with eight handles
/// (its corners and the middles of its sides). A finger (or the pointer)
/// on a handle sizes the tile; one dragged from outside the tile moves it
/// (while a brush is the tool, when one finger would slide the page). The
/// Pencil draws as anywhere else.
final class PatternZoneOverlay: UIView, UIGestureRecognizerDelegate {
    /// Canvas pixels to view points, and back.
    var toView: ((SIMD2<Float>) -> CGPoint)?
    var toCanvas: ((CGPoint) -> SIMD2<Float>)?
    var canvasSize = SIMD2<Float>(0, 0)
    /// The tile, canvas pixels (x, y, width, height); nil: no frame.
    var tile: SIMD4<Float>? {
        didSet {
            handleDrag.isEnabled = tile != nil && !isHidden
            setNeedsDisplay()
        }
    }
    /// How the tile repeats: Mirror shows the lines it is mirrored about,
    /// Radial its turned copies and the middle they turn about.
    var mode: PatternRepeat.Mode = .grid { didSet { if mode != oldValue { setNeedsDisplay() } } }
    var count = 6 { didSet { if count != oldValue { setNeedsDisplay() } } }
    /// The tile as a handle is dragged, and where it is let go (nil: the
    /// drag was cancelled, the tile stays as it was).
    var onChange: ((SIMD4<Float>) -> Void)?
    var onCommit: ((SIMD4<Float>?) -> Void)?
    /// Whether a finger outside the tile moves it now (the controller says:
    /// a brush is the tool).
    var movesFromOutside: (() -> Bool)?
    /// Whether something else takes a finger there first (a ruler, a guide,
    /// the straight edge), view points.
    var yields: ((CGPoint) -> Bool)?

    private let handleDrag = UIPanGestureRecognizer()
    /// The handle held (which sides it moves, -1, 0 or 1 along each axis;
    /// none: the whole tile moves), where it was taken (canvas pixels) and
    /// the tile then.
    private var dragging: (sides: SIMD2<Float>, start: SIMD2<Float>, was: SIMD4<Float>)?
    /// Whether the drag's touch is a finger (not the pointer).
    private var fingerDown = false
    private static let grab: CGFloat = 26
    private static let dot: CGFloat = 7

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        handleDrag.addTarget(self, action: #selector(dragged(_:)))
        handleDrag.maximumNumberOfTouches = 1
        handleDrag.delegate = self
        handleDrag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                        NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        handleDrag.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// On the canvas view, so a handle is taken before the page slides.
    func install(on view: UIView) -> UIGestureRecognizer {
        view.addGestureRecognizer(handleDrag)
        return handleDrag
    }

    override var isHidden: Bool {
        didSet {
            handleDrag.isEnabled = tile != nil && !isHidden
            if isHidden { dragging = nil }
        }
    }

    // The frame takes no touches of its own: the canvas under it is drawn on.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    func refresh() { setNeedsDisplay() }

    private func handles(of t: SIMD4<Float>) -> [(sides: SIMD2<Float>, at: CGPoint)] {
        guard let toView = toView else { return [] }
        var out: [(SIMD2<Float>, CGPoint)] = []
        for sy in -1...1 {
            for sx in -1...1 where sx != 0 || sy != 0 {
                let c = SIMD2<Float>(t.x + t.z * Float(sx + 1) * 0.5, t.y + t.w * Float(sy + 1) * 0.5)
                out.append((SIMD2(Float(sx), Float(sy)), toView(c)))
            }
        }
        return out
    }

    private func handle(near p: CGPoint) -> SIMD2<Float>? {
        guard let t = tile else { return nil }
        var best: (SIMD2<Float>, CGFloat)?
        for h in handles(of: t) {
            let d = hypot(h.at.x - p.x, h.at.y - p.y)
            if d < Self.grab, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (h.sides, d) }
        }
        return best?.0
    }

    /// What a finger at `p` (view points) takes: a handle's sides, zero for
    /// the whole tile (from outside it), or nothing.
    private func grip(at p: CGPoint) -> SIMD2<Float>? {
        if let sides = handle(near: p) { return sides }
        // A finger only: the pointer draws there, as the Pencil does.
        guard fingerDown, let t = tile, let toCanvas = toCanvas, movesFromOutside?() == true,
              yields?(p) != true else { return nil }
        let q = toCanvas(p)
        let inside = q.x >= t.x && q.x <= t.x + t.z && q.y >= t.y && q.y <= t.y + t.w
        return inside ? nil : .zero
    }

    // A resting palm is not a finger (as for the page's slide).
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        fingerDown = touch.type == .direct
        return touch.majorRadius - touch.majorRadiusTolerance < 55
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === handleDrag else { return super.gestureRecognizerShouldBegin(g) }
        guard !isHidden else { return false }
        let t = handleDrag.translation(in: self)
        let p = handleDrag.location(in: self)
        return grip(at: CGPoint(x: p.x - t.x, y: p.y - t.y)) != nil
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let toCanvas = toCanvas else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            guard let was = tile, let sides = grip(at: start) else { return }
            dragging = (sides, toCanvas(start), was)
        case .changed:
            guard let d = dragging else { return }
            let next = moved(d, to: toCanvas(p))
            tile = next
            onChange?(next)
        case .ended:
            guard let d = dragging else { return }
            dragging = nil
            let next = moved(d, to: toCanvas(p))
            tile = next
            onCommit?(next)
        default:
            guard let d = dragging else { return }
            dragging = nil
            tile = d.was
            onCommit?(nil)
        }
    }

    /// The tile as the drag `d` has it with the finger at `q` (canvas
    /// pixels): sized by a handle, or moved whole.
    private func moved(_ d: (sides: SIMD2<Float>, start: SIMD2<Float>, was: SIMD4<Float>),
                       to q: SIMD2<Float>) -> SIMD4<Float> {
        let by = q - d.start
        guard d.sides == .zero else { return sized(d.was, sides: d.sides, by: by) }
        // Whole: kept on the canvas, its size as it was.
        let w = d.was
        let x = min(max(w.x + by.x, 0), max(canvasSize.x - w.z, 0)).rounded()
        let y = min(max(w.y + by.y, 0), max(canvasSize.y - w.w, 0)).rounded()
        return SIMD4(x, y, w.z, w.w)
    }

    /// The tile with the sides a handle holds moved by `d` (canvas
    /// pixels): kept on the canvas, never smaller than PatternRepeat.minSide.
    private func sized(_ was: SIMD4<Float>, sides: SIMD2<Float>, by d: SIMD2<Float>) -> SIMD4<Float> {
        var x0 = was.x, y0 = was.y, x1 = was.x + was.z, y1 = was.y + was.w
        let least = PatternRepeat.minSide
        if sides.x < 0 { x0 = min(max(x0 + d.x, 0), x1 - least) }
        if sides.x > 0 { x1 = max(min(x1 + d.x, canvasSize.x), x0 + least) }
        if sides.y < 0 { y0 = min(max(y0 + d.y, 0), y1 - least) }
        if sides.y > 0 { y1 = max(min(y1 + d.y, canvasSize.y), y0 + least) }
        x0 = x0.rounded(); y0 = y0.rounded()
        return SIMD4(x0, y0, (x1 - x0).rounded(), (y1 - y0).rounded())
    }

    /// The lines a Mirror pattern is mirrored about (every side of every
    /// copy), or a Radial one's turned copies and its middle: dotted, under
    /// the tile's frame. Canvas pixels, as the composite has them
    /// (PatternTiling): the copies turn about the canvas's middle.
    private func drawRepeatGuides(_ t: SIMD4<Float>, _ toView: (SIMD2<Float>) -> CGPoint) {
        let path = UIBezierPath()
        let size = canvasSize
        switch mode {
        case .mirror:
            guard t.z >= 1, t.w >= 1, size.x > 0, size.y > 0 else { return }
            // x = x0 + k w down the canvas, y = y0 + k h across it; the
            // tile's own sides are its frame.
            var x = t.x - t.z * (t.x / t.z).rounded(.down)
            while x <= size.x {
                if abs(x - t.x) > 0.5 && abs(x - (t.x + t.z)) > 0.5 {
                    path.move(to: toView(SIMD2(x, 0)))
                    path.addLine(to: toView(SIMD2(x, size.y)))
                }
                x += t.z
            }
            var y = t.y - t.w * (t.y / t.w).rounded(.down)
            while y <= size.y {
                if abs(y - t.y) > 0.5 && abs(y - (t.y + t.w)) > 0.5 {
                    path.move(to: toView(SIMD2(0, y)))
                    path.addLine(to: toView(SIMD2(size.x, y)))
                }
                y += t.w
            }
        case .radial:
            let n = max(count, 1)
            let c = size * 0.5
            let corners = [SIMD2(t.x, t.y), SIMD2(t.x + t.z, t.y), SIMD2(t.x + t.z, t.y + t.w), SIMD2(t.x, t.y + t.w)]
            // Each copy's frame: the tile turned k / n of the way round.
            for k in 1..<max(n, 1) {
                let m = PatternLinear.turn(2 * Float.pi * Float(k) / Float(n))
                let turned = corners.map { toView(m.apply($0 - c) + c) }
                path.move(to: turned[0])
                for q in turned.dropFirst() { path.addLine(to: q) }
                path.close()
            }
            // The middle they turn about: a small cross.
            let mid = toView(c)
            let arm: CGFloat = 9
            path.move(to: CGPoint(x: mid.x - arm, y: mid.y))
            path.addLine(to: CGPoint(x: mid.x + arm, y: mid.y))
            path.move(to: CGPoint(x: mid.x, y: mid.y - arm))
            path.addLine(to: CGPoint(x: mid.x, y: mid.y + arm))
        default:
            return
        }
        UIColor(white: 0, alpha: 0.3).setStroke()
        path.lineWidth = 2.5
        path.stroke()
        UIColor(white: 1, alpha: 0.8).setStroke()
        path.lineWidth = 1
        path.setLineDash([2, 3], count: 2, phase: 0)
        path.stroke()
    }

    override func draw(_ rect: CGRect) {
        guard let t = tile, let toView = toView else { return }
        drawRepeatGuides(t, toView)
        let corners = [SIMD2(t.x, t.y), SIMD2(t.x + t.z, t.y), SIMD2(t.x + t.z, t.y + t.w), SIMD2(t.x, t.y + t.w)]
            .map(toView)
        let outline = UIBezierPath()
        outline.move(to: corners[0])
        for c in corners.dropFirst() { outline.addLine(to: c) }
        outline.close()
        // A dark band under a light dash, to read on any colour.
        UIColor(white: 0, alpha: 0.45).setStroke()
        outline.lineWidth = 3
        outline.stroke()
        UIColor.white.setStroke()
        outline.lineWidth = 1.5
        outline.setLineDash([6, 4], count: 2, phase: 0)
        outline.stroke()
        for h in handles(of: t) {
            let r = Self.dot
            let dot = UIBezierPath(ovalIn: CGRect(x: h.at.x - r, y: h.at.y - r, width: 2 * r, height: 2 * r))
            UIColor.white.setFill()
            dot.fill()
            UIColor.systemBlue.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
    }
}

/// The top bar's options while a pattern layer is open: how its tile
/// repeats (a menu, on a button shaded as the colour groups' one), and for
/// Radial how many copies go round the page's middle (fewer, a menu of
/// counts, more: joined as the Projects and Menu buttons are).
final class PatternOptionsBar: UIStackView {
    var onChange: ((PatternRepeat.Mode, Int) -> Void)?

    private let modeButton = UIButton(configuration: .gray())
    private let fewer = UIButton(configuration: .gray())
    private let countButton = UIButton(configuration: .gray())
    private let more = UIButton(configuration: .gray())
    private let copies = UIStackView()
    private var mode = PatternRepeat.Mode.grid
    private var count = 6

    private static let shade = UIColor(white: 0.3, alpha: 1)
    static let height: CGFloat = 40

    init() {
        super.init(frame: .zero)
        axis = .horizontal
        spacing = 16
        alignment = .center

        var config = UIButton.Configuration.gray()
        config.image = UIImage(systemName: "square.grid.3x3")
        config.imagePadding = 8
        config.baseBackgroundColor = Self.shade
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 12)
        modeButton.configuration = config
        modeButton.showsMenuAsPrimaryAction = true
        modeButton.accessibilityLabel = "Repeat"
        modeButton.heightAnchor.constraint(equalToConstant: Self.height).isActive = true

        for (b, symbol, label) in [(fewer, "minus", "Fewer copies"), (more, "plus", "More copies")] {
            var c = Self.segment()
            c.image = UIImage(systemName: symbol)
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            b.configuration = c
            b.accessibilityLabel = label
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        }
        fewer.addAction(UIAction { [weak self] _ in self?.step(-1) }, for: .touchUpInside)
        more.addAction(UIAction { [weak self] _ in self?.step(1) }, for: .touchUpInside)
        var c = Self.segment()
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a
            a.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            return a
        }
        countButton.configuration = c
        countButton.showsMenuAsPrimaryAction = true
        countButton.heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        copies.addArrangedSubview(fewer)
        copies.addArrangedSubview(countButton)
        copies.addArrangedSubview(more)
        copies.axis = .horizontal
        copies.spacing = 1
        // The hairlines between the pieces are the gutter showing through.
        copies.backgroundColor = UIColor(white: 0.17, alpha: 1)
        copies.layer.cornerRadius = 10
        copies.layer.cornerCurve = .continuous
        copies.clipsToBounds = true

        addArrangedSubview(modeButton)
        addArrangedSubview(copies)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A square-cornered piece of a joined row (see makeSegment).
    private static func segment() -> UIButton.Configuration {
        var c = UIButton.Configuration.gray()
        c.baseBackgroundColor = shade
        c.baseForegroundColor = .white
        c.cornerStyle = .fixed
        c.background.cornerRadius = 0
        c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        return c
    }

    func show(mode: PatternRepeat.Mode, count: Int) {
        self.mode = mode
        self.count = count
        layOut()
    }

    private func layOut() {
        var config = modeButton.configuration
        config?.title = mode.title
        modeButton.configuration = config
        modeButton.accessibilityValue = mode.title
        modeButton.menu = UIMenu(title: "Repeat", children: PatternRepeat.Mode.allCases.map { m in
            UIAction(title: m.title, state: m == mode ? .on : .off) { [weak self] _ in self?.choose(mode: m) }
        })
        var c = countButton.configuration
        c?.title = "\(count) copies"
        countButton.configuration = c
        countButton.accessibilityLabel = "Copies"
        countButton.accessibilityValue = "\(count)"
        countButton.menu = UIMenu(title: "Copies", children: PatternRepeat.counts.map { n in
            UIAction(title: "\(n)", state: n == count ? .on : .off) { [weak self] _ in self?.choose(count: n) }
        })
        fewer.isEnabled = count > PatternRepeat.counts.lowerBound
        more.isEnabled = count < PatternRepeat.counts.upperBound
        copies.isHidden = mode != .radial
    }

    private func step(_ by: Int) {
        choose(count: min(max(count + by, PatternRepeat.counts.lowerBound), PatternRepeat.counts.upperBound))
    }

    private func choose(mode m: PatternRepeat.Mode) {
        guard m != mode else { return }
        mode = m
        layOut()
        onChange?(mode, count)
    }

    private func choose(count n: Int) {
        guard n != count else { return }
        count = n
        layOut()
        onChange?(mode, count)
    }
}

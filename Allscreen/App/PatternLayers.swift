// PatternLayers.swift
//
// Pattern layers (PatternRepeat): the tile's frame over the canvas, whose
// handles size it, and the top bar's repeat options while one is open.
// What is drawn anywhere on the pattern is drawn into the tile, and the
// tile repeats over the whole canvas (Renderer.setPattern).

import UIKit

/// The tile's frame on the canvas: a dashed outline with eight handles
/// (its corners and the middles of its sides). A finger (or the pointer)
/// on a handle sizes the tile; the Pencil draws as anywhere else.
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
    /// The tile as a handle is dragged, and where it is let go (nil: the
    /// drag was cancelled, the tile stays as it was).
    var onChange: ((SIMD4<Float>) -> Void)?
    var onCommit: ((SIMD4<Float>?) -> Void)?

    private let handleDrag = UIPanGestureRecognizer()
    /// The handle held (which sides it moves, -1, 0 or 1 along each axis),
    /// where it was taken (canvas pixels) and the tile then.
    private var dragging: (sides: SIMD2<Float>, start: SIMD2<Float>, was: SIMD4<Float>)?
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

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === handleDrag else { return super.gestureRecognizerShouldBegin(g) }
        guard !isHidden else { return false }
        let t = handleDrag.translation(in: self)
        let p = handleDrag.location(in: self)
        return handle(near: CGPoint(x: p.x - t.x, y: p.y - t.y)) != nil
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let toCanvas = toCanvas else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let t = g.translation(in: self)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            guard let was = tile, let sides = handle(near: start) else { return }
            dragging = (sides, toCanvas(start), was)
        case .changed:
            guard let d = dragging else { return }
            let next = sized(d.was, sides: d.sides, by: toCanvas(p) - d.start)
            tile = next
            onChange?(next)
        case .ended:
            guard let d = dragging else { return }
            dragging = nil
            let next = sized(d.was, sides: d.sides, by: toCanvas(p) - d.start)
            tile = next
            onCommit?(next)
        default:
            guard let d = dragging else { return }
            dragging = nil
            tile = d.was
            onCommit?(nil)
        }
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

    override func draw(_ rect: CGRect) {
        guard let t = tile, let toView = toView else { return }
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
/// repeats, and for Radial how many copies go round the page's middle.
final class PatternOptionsBar: UIStackView {
    var onChange: ((PatternRepeat.Mode, Int) -> Void)?

    private let modes = UISegmentedControl(items: PatternRepeat.Mode.allCases.map { $0.title })
    private let copies = UIStepper()
    private let copiesLabel = UILabel()

    init() {
        super.init(frame: .zero)
        axis = .horizontal
        spacing = 8
        alignment = .center
        modes.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        modes.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        copies.minimumValue = Double(PatternRepeat.counts.lowerBound)
        copies.maximumValue = Double(PatternRepeat.counts.upperBound)
        copies.addAction(UIAction { [weak self] _ in self?.changed() }, for: .valueChanged)
        copiesLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        copiesLabel.textColor = .secondaryLabel
        addArrangedSubview(modes)
        addArrangedSubview(copiesLabel)
        addArrangedSubview(copies)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(mode: PatternRepeat.Mode, count: Int) {
        modes.selectedSegmentIndex = mode.rawValue
        copies.value = Double(count)
        layOut(mode: mode, count: count)
    }

    private func layOut(mode: PatternRepeat.Mode, count: Int) {
        copiesLabel.text = "\(count) copies"
        copiesLabel.isHidden = mode != .radial
        copies.isHidden = mode != .radial
    }

    private func changed() {
        let mode = PatternRepeat.Mode(rawValue: modes.selectedSegmentIndex) ?? .grid
        let count = Int(copies.value)
        layOut(mode: mode, count: count)
        onChange?(mode, count)
    }
}

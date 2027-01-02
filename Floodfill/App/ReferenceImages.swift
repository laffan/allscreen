// ReferenceImages.swift
//
// Reference images: pictures to look at or trace while drawing, in a
// layer of their own over the canvas. They belong to the project, not to
// a color group: nothing of them is drawn on the canvas, printed or
// exported. The layer is hidden but while the sidebar's Reference Images
// is on. The Pencil draws through them; a finger picks one up.

import UIKit

/// A picture kept for reference (its file: <id>.reference), and where it
/// sits, in project pixels.
struct ReferenceImage: Codable, Equatable {
    var id: UUID
    /// The picture's own size, in its pixels.
    var width: Int
    var height: Int
    var placement: LayerPlacement

    var size: SIMD2<Float> { SIMD2<Float>(Float(max(width, 1)), Float(max(height, 1))) }
}

enum ReferenceImages {
    /// How strongly they show in a project that hasn't said.
    static let usualOpacity: Float = 0.5
    /// The longest side they are kept at: they are only looked at.
    private static let longest: CGFloat = 2400

    /// The picture as it is kept: upright, no larger than `longest`, a
    /// JPEG, or a PNG when some of it is clear.
    static func kept(_ image: UIImage) -> (data: Data, width: Int, height: Int)? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        guard w >= 1, h >= 1 else { return nil }
        let k = min(1, longest / max(w, h))
        let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
        var opaque = false
        if let info = image.cgImage?.alphaInfo {
            opaque = info == .none || info == .noneSkipFirst || info == .noneSkipLast
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = opaque ? drawn.jpegData(compressionQuality: 0.9) : drawn.pngData() else { return nil }
        return (data, Int(size.width), Int(size.height))
    }

    /// Where a new one goes: half the page's size, its middle at `center`,
    /// turned `rotation` (upright on the screen: PageTurn.upright).
    static func placed(width: Int, height: Int, on page: SIMD2<Float>, at center: SIMD2<Float>,
                       rotation: Float) -> LayerPlacement {
        let room = PageTurn.size(page, at: rotation)
        let k = 0.5 * min(room.x / Float(max(width, 1)), room.y / Float(max(height, 1)))
        return LayerPlacement(center: center, scale: max(k, 1e-4), rotation: rotation)
    }
}

/// The reference images over the canvas, and the frame of the one picked:
/// drag it to move it, a corner to size it (always evenly), the knob to
/// turn it, or two fingers for all three; the small trash can beside it
/// takes it away. It takes no touches itself: its gestures are on the
/// canvas view (`install`), which leaves alone the touches it `claims`.
final class ReferenceOverlay: UIView, UIGestureRecognizerDelegate {
    /// Project pixels to view points, and back.
    var toView: ((SIMD2<Float>) -> CGPoint)?
    var toPage: ((CGPoint) -> SIMD2<Float>)?
    /// One was moved, sized, turned or deleted: them all before and after.
    var onChange: (([ReferenceImage], [ReferenceImage]) -> Void)?
    /// Reads a picture (the main queue gets it).
    var load: ((UUID, @escaping (UIImage?) -> Void) -> Void)?
    /// Whether a touch is something else's (a guide, the ruler, the stamp).
    var yields: (UITouch) -> Bool = { _ in false }
    /// The space the bars leave, where the trash can can be reached.
    var clear = UIEdgeInsets.zero { didSet { if clear != oldValue { refresh() } } }

    /// Bottom first.
    private(set) var images: [ReferenceImage] = []
    private(set) var selected: UUID?
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            isHidden = !isShown
            if !isShown { pick(nil) }
            for g in gestures { g.isEnabled = isShown && allowsTouches }
            refresh()
        }
    }
    /// Off while a piece floats or the crop box is up.
    var allowsTouches = true {
        didSet {
            guard allowsTouches != oldValue else { return }
            if !allowsTouches { pick(nil) }
            for g in gestures { g.isEnabled = isShown && allowsTouches }
        }
    }
    /// How strongly the images show (their frame always shows in full).
    var opacity: Float = ReferenceImages.usualOpacity { didSet { board.alpha = CGFloat(opacity) } }

    private let board = UIView()
    private var views: [UUID: UIImageView] = [:]
    private let hint = UILabel()
    private let frameLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let trash = UIImageView()
    private let amount = UILabel()

    private let tap = UITapGestureRecognizer()
    private let drag = UIPanGestureRecognizer()
    private let twoMove = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let twist = UIRotationGestureRecognizer()
    private var gestures: [UIGestureRecognizer] { [tap, drag, twoMove, pinch, twist] }

    private enum Hold {
        /// From the finger to the image's middle.
        case move(CGPoint)
        /// The scale and the finger's distance from the middle as it began.
        case size(Float, CGFloat)
        /// The turn and the finger's direction from the middle as it began.
        case turn(CGFloat, CGFloat)
    }
    private var hold: Hold?
    /// The images as they were before the gesture going on.
    private var before: [ReferenceImage]?
    /// The turn two fingers make, before it is held at 45° steps.
    private var twisted: CGFloat?
    /// The touches claimed that are still down: a second finger anywhere
    /// joins one on the image.
    private var held: [UITouch] = []
    private static let knobGap: CGFloat = 30
    private static let trashSide: CGFloat = 32
    /// An image's longest side stays between these, in project pixels.
    private static let sides: ClosedRange<Float> = 60...60_000

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isHidden = true
        board.alpha = CGFloat(opacity)
        addSubview(board)
        hint.text = "Drag or paste images here to use as references"
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.textColor = .white
        hint.textAlignment = .center
        hint.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
        hint.layer.cornerRadius = 10
        hint.clipsToBounds = true
        addSubview(hint)
        frameLayer.fillColor = nil
        frameLayer.strokeColor = UIColor.tintColor.cgColor
        frameLayer.lineWidth = 1.5
        layer.addSublayer(frameLayer)
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = UIColor.tintColor.cgColor
        handleLayer.lineWidth = 1.5
        layer.addSublayer(handleLayer)
        trash.image = UIImage(systemName: "trash",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        trash.contentMode = .center
        trash.tintColor = .white
        trash.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
        trash.layer.cornerRadius = Self.trashSide / 2
        trash.clipsToBounds = true
        trash.bounds = CGRect(x: 0, y: 0, width: Self.trashSide, height: Self.trashSide)
        trash.isHidden = true
        addSubview(trash)
        amount.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        amount.textColor = .white
        amount.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
        amount.textAlignment = .center
        amount.layer.cornerRadius = 8
        amount.clipsToBounds = true
        amount.isHidden = true
        addSubview(amount)

        let direct = NSNumber(value: UITouch.TouchType.direct.rawValue)
        let any = [direct, NSNumber(value: UITouch.TouchType.pencil.rawValue),
                   NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        tap.allowedTouchTypes = any
        tap.addTarget(self, action: #selector(tapped(_:)))
        drag.maximumNumberOfTouches = 1
        drag.allowedTouchTypes = any
        drag.addTarget(self, action: #selector(dragged(_:)))
        twoMove.minimumNumberOfTouches = 2
        twoMove.maximumNumberOfTouches = 2
        for g in [twoMove, pinch, twist] as [UIGestureRecognizer] {
            g.allowedTouchTypes = [direct]
            g.addTarget(self, action: #selector(twoFingers(_:)))
        }
        for g in gestures {
            g.delegate = self
            g.isEnabled = false
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func install(on view: UIView) {
        for g in gestures { view.addGestureRecognizer(g) }
    }

    // MARK: The images

    /// The project's images, as they are now.
    func set(_ now: [ReferenceImage]) {
        images = now
        let ids = Set(now.map { $0.id })
        for (id, v) in views where !ids.contains(id) {
            v.removeFromSuperview()
            views[id] = nil
        }
        for r in now {
            let v: UIImageView
            if let made = views[r.id] {
                v = made
            } else {
                v = UIImageView()
                v.contentMode = .scaleToFill
                // (Shown much smaller than it is kept.)
                v.layer.minificationFilter = .trilinear
                v.backgroundColor = UIColor(white: 0.5, alpha: 0.3)
                v.isAccessibilityElement = true
                v.accessibilityLabel = "Reference image"
                let id = r.id
                v.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: "Select") { [weak self] _ in self?.pick(id); return true },
                    UIAccessibilityCustomAction(name: "Delete") { [weak self] _ in self?.remove(id); return true },
                ]
                views[r.id] = v
                load?(r.id) { [weak v] image in
                    v?.image = image
                    if image != nil { v?.backgroundColor = .clear }
                }
            }
            // In their order, the last on top.
            board.addSubview(v)
        }
        if let s = selected, !ids.contains(s) { selected = nil }
        refresh()
    }

    func pick(_ id: UUID?) {
        selected = id.flatMap { id in images.contains { $0.id == id } ? id : nil }
        hold = nil
        twisted = nil
        before = nil
        amount.isHidden = true
        refresh()
    }

    func remove(_ id: UUID) {
        let was = images
        guard let i = images.firstIndex(where: { $0.id == id }) else { return }
        var now = images
        now.remove(at: i)
        pick(nil)
        set(now)
        onChange?(was, now)
    }

    // MARK: Geometry

    override func layoutSubviews() {
        super.layoutSubviews()
        board.frame = bounds
        refresh()
    }

    /// View points to a project pixel, and the page's turn on the screen.
    private func pageScale() -> (k: CGFloat, turn: CGFloat)? {
        guard let map = toView else { return nil }
        let o = map(SIMD2<Float>(0, 0)), x = map(SIMD2<Float>(1000, 0))
        let k = hypot(x.x - o.x, x.y - o.y) / 1000
        return k > 1e-9 ? (k, atan2(x.y - o.y, x.x - o.x)) : nil
    }

    /// An image on the screen: its middle, its size and its turn.
    private func box(_ r: ReferenceImage) -> (center: CGPoint, size: CGSize, turn: CGFloat)? {
        guard let p = pageScale(), let map = toView else { return nil }
        let s = r.size * r.placement.scale
        return (map(r.placement.middle), CGSize(width: CGFloat(s.x) * p.k, height: CGFloat(s.y) * p.k),
                p.turn + CGFloat(r.placement.rotation))
    }

    /// Where (x, y) from a box's middle, along its own sides, is.
    private static func point(_ b: (center: CGPoint, size: CGSize, turn: CGFloat), _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: b.center.x + x * cos(b.turn) - y * sin(b.turn), y: b.center.y + x * sin(b.turn) + y * cos(b.turn))
    }

    private static func corners(_ b: (center: CGPoint, size: CGSize, turn: CGFloat)) -> [CGPoint] {
        let x = b.size.width / 2, y = b.size.height / 2
        return [point(b, -x, -y), point(b, x, -y), point(b, x, y), point(b, -x, y)]
    }

    private static func knob(_ b: (center: CGPoint, size: CGSize, turn: CGFloat)) -> CGPoint {
        point(b, 0, -b.size.height / 2 - knobGap)
    }

    /// Everything where the page is now.
    func refresh() {
        guard isShown else { return }
        hint.isHidden = !images.isEmpty
        if !hint.isHidden {
            let s = hint.sizeThatFits(CGSize(width: max(bounds.width - 80, 40), height: 60))
            hint.bounds = CGRect(x: 0, y: 0, width: s.width + 28, height: s.height + 16)
            hint.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for r in images {
            guard let v = views[r.id], let b = box(r) else { continue }
            v.transform = .identity
            v.bounds = CGRect(origin: .zero, size: b.size)
            v.center = b.center
            v.transform = CGAffineTransform(rotationAngle: b.turn)
        }
        guard let r = images.first(where: { $0.id == selected }), let b = box(r) else {
            frameLayer.path = nil
            handleLayer.path = nil
            trash.isHidden = true
            return
        }
        let c = Self.corners(b), k = Self.knob(b)
        let frame = UIBezierPath()
        frame.move(to: c[0])
        for p in c.dropFirst() { frame.addLine(to: p) }
        frame.close()
        frame.move(to: Self.point(b, 0, -b.size.height / 2))
        frame.addLine(to: k)
        frameLayer.path = frame.cgPath
        let handles = UIBezierPath(ovalIn: CGRect(x: k.x - 8, y: k.y - 8, width: 16, height: 16))
        for p in c { handles.append(UIBezierPath(ovalIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))) }
        handleLayer.path = handles.cgPath
        // Beside its top right corner, in reach wherever that is.
        let at = Self.point(b, b.size.width / 2 + 28, -b.size.height / 2 + 4)
        let room = bounds.inset(by: clear).insetBy(dx: Self.trashSide / 2 + 6, dy: Self.trashSide / 2 + 6)
        trash.center = room.width > 0 && room.height > 0
            ? CGPoint(x: min(max(at.x, room.minX), room.maxX), y: min(max(at.y, room.minY), room.maxY)) : at
        trash.isHidden = false
        amount.center = CGPoint(x: k.x, y: k.y - 32)
    }

    // MARK: Whose touch it is

    private func isOn(_ r: ReferenceImage, _ p: CGPoint, slop: CGFloat = 0) -> Bool {
        guard let b = box(r) else { return false }
        let dx = p.x - b.center.x, dy = p.y - b.center.y
        let x = dx * cos(b.turn) + dy * sin(b.turn), y = -dx * sin(b.turn) + dy * cos(b.turn)
        return abs(x) <= b.size.width / 2 + slop && abs(y) <= b.size.height / 2 + slop
    }

    private var picked: ReferenceImage? { isShown && allowsTouches ? images.first { $0.id == selected } : nil }

    private func isOnTrash(_ p: CGPoint) -> Bool {
        !trash.isHidden && hypot(p.x - trash.center.x, p.y - trash.center.y) <= 24
    }

    private func isOnKnob(_ p: CGPoint, reach: CGFloat = 24) -> Bool {
        guard let r = picked, let b = box(r) else { return false }
        let k = Self.knob(b)
        return hypot(p.x - k.x, p.y - k.y) <= reach
    }

    /// On a corner's handle, but not in the image's middle (a small one's
    /// corners reach right across it).
    private func isOnCorner(_ p: CGPoint, reach: CGFloat = 24) -> Bool {
        guard let r = picked, let b = box(r) else { return false }
        let out = hypot(p.x - b.center.x, p.y - b.center.y) > hypot(b.size.width, b.size.height) * 0.3
        return out && Self.corners(b).contains { hypot(p.x - $0.x, p.y - $0.y) <= reach }
    }

    /// Whether a finger at `p` is on the image picked.
    func isOnPicked(_ p: CGPoint) -> Bool {
        guard let r = picked else { return false }
        return isOn(r, p, slop: 8) || isOnTrash(p) || isOnKnob(p) || isOnCorner(p)
    }

    /// The picked image's own touches: a finger on it or its handles, or
    /// anywhere while another finger holds it; the Pencil on its handles
    /// only, as elsewhere it draws. The canvas leaves these alone.
    func claims(_ touch: UITouch) -> Bool {
        guard picked != nil else { return false }
        held.removeAll { $0.phase == .ended || $0.phase == .cancelled }
        if held.contains(where: { $0 === touch }) { return true }
        let p = touch.location(in: self)
        guard !yields(touch) else { return false }
        let mine: Bool
        if touch.type == .pencil {
            mine = isOnTrash(p) || isOnKnob(p, reach: 14) || isOnCorner(p, reach: 14)
        } else {
            mine = isOnPicked(p) || (touch.type == .direct && held.contains { $0.type == .direct })
        }
        if mine { held.append(touch) }
        return mine
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isShown, allowsTouches else { return false }
        if claims(touch) { return true }
        // A finger's tap picks an image, or with one picked lets go of it.
        guard g === tap, touch.type != .pencil, !yields(touch) else { return false }
        let p = touch.location(in: self)
        return selected != nil || images.contains { isOn($0, p) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let mine: [UIGestureRecognizer] = [drag, twoMove, pinch, twist]
        return mine.contains { $0 === g } && mine.contains { $0 === other }
    }

    // MARK: Gestures

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if let id = selected, isOnTrash(p) { remove(id); return }
        if isOnKnob(p) || isOnCorner(p) { return }
        // The topmost there; the one picked already is let go of.
        let hit = images.last { isOn($0, p) }?.id
        pick(hit == selected ? nil : hit)
    }

    private func change(_ edit: (inout ReferenceImage) -> Void) {
        guard let i = images.firstIndex(where: { $0.id == selected }) else { return }
        if before == nil { before = images }
        edit(&images[i])
        let longest = max(images[i].size.x, images[i].size.y)
        images[i].placement.scale = min(max(images[i].placement.scale, Self.sides.lowerBound / longest),
                                        Self.sides.upperBound / longest)
        refresh()
    }

    /// The gesture is over: what it changed is kept, as one step.
    private func finish() {
        hold = nil
        twisted = nil
        amount.isHidden = true
        guard let was = before else { return }
        before = nil
        if was != images { onChange?(was, images) }
    }

    private func show(_ text: String) {
        amount.text = text
        amount.sizeToFit()
        amount.bounds.size = CGSize(width: amount.bounds.width + 16, height: amount.bounds.height + 8)
        amount.isHidden = false
    }

    private func showTurn() {
        guard let r = picked else { return }
        let degrees = Int((CGFloat(r.placement.rotation) * 180 / .pi).rounded()) % 360
        show("\(degrees < 0 ? degrees + 360 : degrees)°")
    }

    private func isGoing(_ g: UIGestureRecognizer) -> Bool { g.state == .began || g.state == .changed }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            guard let r = picked, let b = box(r) else { return }
            // Where the finger came down, before the drag was sure.
            let t = g.translation(in: self)
            let down = CGPoint(x: p.x - t.x, y: p.y - t.y)
            if isOnKnob(down) {
                hold = .turn(CGFloat(r.placement.rotation), atan2(down.y - b.center.y, down.x - b.center.x))
            } else if isOnCorner(down) {
                hold = .size(r.placement.scale, max(hypot(down.x - b.center.x, down.y - b.center.y), 1))
            } else {
                hold = .move(CGPoint(x: b.center.x - down.x, y: b.center.y - down.y))
            }
            follow(p, g)
        case .changed:
            follow(p, g)
        case .ended:
            follow(p, g)
            finish()
        default:
            hold = nil
            if !isGoing(twoMove), !isGoing(pinch), !isGoing(twist) { finish() }
        }
    }

    private func follow(_ p: CGPoint, _ g: UIPanGestureRecognizer) {
        guard let h = hold, let r = picked, let b = box(r) else { return }
        switch h {
        case .move(let off):
            guard let page = toPage?(CGPoint(x: p.x + off.x, y: p.y + off.y)) else { return }
            change { $0.placement.center = [page.x, page.y] }
        case .size(let from, let reach):
            change { $0.placement.scale = from * Float(hypot(p.x - b.center.x, p.y - b.center.y) / reach) }
        case .turn(let from, let was):
            let now = TurnSnap.held(from + atan2(p.y - b.center.y, p.x - b.center.x) - was, shift: TurnSnap.shift(g))
            change { $0.placement.rotation = Float(now) }
            showTurn()
        }
    }

    /// Two fingers move, size and turn the image about the point between
    /// them, each by how much it changed since the last time.
    @objc private func twoFingers(_ g: UIGestureRecognizer) {
        guard isGoing(twoMove) || isGoing(pinch) || isGoing(twist) else {
            if !isGoing(drag) { finish() }
            return
        }
        if isGoing(drag) {
            // A second finger: the one-finger drag gives way.
            drag.isEnabled = false
            drag.isEnabled = true
            hold = nil
        }
        guard let r = picked, let b = box(r), let toPage = toPage else { return }
        let two = g.numberOfTouches >= 2
        func moved(_ view: CGPoint) {
            let page = toPage(view)
            change { $0.placement.center = [page.x, page.y] }
        }
        let pivot = g.location(in: self)
        if g === twoMove {
            let t = twoMove.translation(in: self)
            twoMove.setTranslation(.zero, in: self)
            if two { moved(CGPoint(x: b.center.x + t.x, y: b.center.y + t.y)) }
        } else if g === pinch {
            let was = r.placement.scale, by = max(pinch.scale, 0.01)
            pinch.scale = 1
            guard two else { return }
            change { $0.placement.scale = was * Float(by) }
            // (As far as it could be sized.)
            let k = CGFloat((picked?.placement.scale ?? was) / max(was, 1e-9))
            moved(CGPoint(x: pivot.x + (b.center.x - pivot.x) * k, y: pivot.y + (b.center.y - pivot.y) * k))
        } else if g === twist {
            let by = twist.rotation
            twist.rotation = 0
            guard two else { return }
            let was = CGFloat(r.placement.rotation)
            let free = (twisted ?? was) + by
            twisted = free
            let now = TurnSnap.held(free, shift: TurnSnap.shift(g))
            let d = now - was, x = b.center.x - pivot.x, y = b.center.y - pivot.y
            change { $0.placement.rotation = Float(now) }
            moved(CGPoint(x: pivot.x + x * cos(d) - y * sin(d), y: pivot.y + x * sin(d) + y * cos(d)))
            showTurn()
        }
    }
}

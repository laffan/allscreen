// NightMode.swift
//
// Night Mode (in the top bar's menu): everything on the screen is dimmed
// but for one hole, which keeps its normal brightness, until it is turned
// off again. Two handles in the shade are all there is to it: the bar
// under the hole moves it, the arc at its lower right corner sizes it.

import UIKit

/// The shade, on or off. It is a window of its own over the app's, so
/// what the app puts up (popovers, menus, sheets) is dimmed too, and every
/// touch but one on a handle goes through to the app as if it weren't there.
final class NightMode {
    private var window: NightWindow?
    var isOn: Bool { window != nil }

    /// Turns the shade on or off over `view`, the app's own. Its handles
    /// take a touch only over one of `grounds` (the canvas and the like),
    /// and not on a control there: whatever else is under them comes first.
    func toggle(over view: UIView, grounds: @escaping () -> [UIView]) {
        if let w = window {
            window = nil
            w.isUserInteractionEnabled = false
            UIView.animate(withDuration: 0.25, animations: { w.alpha = 0 }, completion: { _ in w.isHidden = true })
            return
        }
        guard let app = view.window, let scene = app.windowScene else { return }
        let w = NightWindow(windowScene: scene)
        w.app = app
        w.appView = view
        w.grounds = grounds
        w.rootViewController = NightViewController()
        // Over alerts too, and the keyboard as far as iPadOS allows it.
        w.windowLevel = UIWindow.Level(rawValue: 10_000_001)
        w.isOpaque = false
        w.alpha = 0
        w.isHidden = false
        window = w
        UIView.animate(withDuration: 0.25) { w.alpha = 1 }
    }
}

private final class NightWindow: UIWindow {
    weak var app: UIWindow?
    weak var appView: UIView?
    var grounds: () -> [UIView] = { [] }

    // The app's window keeps the keyboard (Paste, Undo) when a handle is
    // touched.
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let handle = super.hitTest(point, with: event) as? NightHandle, !isTaken(point, with: event) else { return nil }
        return handle
    }

    /// Whether something of the app's under a handle wants the touch.
    private func isTaken(_ point: CGPoint, with event: UIEvent?) -> Bool {
        guard let app = app, let appView = appView else { return false }
        // A popover, a menu or an alert lies outside the app's own views.
        if let root = app.rootViewController?.view, let hit = app.hitTest(convert(point, to: app), with: event),
           !hit.isDescendant(of: root) { return true }
        guard let hit = appView.hitTest(convert(point, to: appView), with: event), hit !== appView else { return false }
        guard let ground = grounds().first(where: { hit.isDescendant(of: $0) }) else { return true }
        var v: UIView? = hit
        while let u = v, u !== ground {
            if u is UIControl { return true }
            v = u.superview
        }
        return false
    }
}

private final class NightViewController: UIViewController {
    override func loadView() { view = NightView() }
    // As the app's own.
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

/// Where the hole is (points of the window).
enum NightHole {
    static let corner: CGFloat = 20
    static let smallest = CGSize(width: 120, height: 120)
    /// Kept in the shade right of the hole and under it, for the handles.
    static let margin = CGSize(width: 16, height: 32)

    /// The hole before it has been moved: the middle of the screen.
    static func standard(in bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: bounds.width * 0.2, dy: bounds.height * 0.2)
    }

    /// `hole` slid by `d`, and made smaller only when it is larger than
    /// the screen has room for.
    static func moved(_ hole: CGRect, by d: CGSize, in bounds: CGRect) -> CGRect {
        let w = min(max(hole.width, smallest.width), max(bounds.width - margin.width, smallest.width))
        let h = min(max(hole.height, smallest.height), max(bounds.height - margin.height, smallest.height))
        return CGRect(x: max(min(hole.minX + d.width, bounds.maxX - margin.width - w), bounds.minX),
                      y: max(min(hole.minY + d.height, bounds.maxY - margin.height - h), bounds.minY),
                      width: w, height: h)
    }

    /// `hole` with its lower right corner pulled by `d`; its upper left
    /// corner stays.
    static func sized(_ hole: CGRect, by d: CGSize, in bounds: CGRect) -> CGRect {
        let w = min(hole.width + d.width, bounds.maxX - margin.width - hole.minX)
        let h = min(hole.height + d.height, bounds.maxY - margin.height - hole.minY)
        return CGRect(x: hole.minX, y: hole.minY, width: max(w, smallest.width), height: max(h, smallest.height))
    }

    // Kept between launches, so it comes back where it was left.
    private static let key = "NightModeHole"

    static var saved: CGRect? {
        get {
            guard let v = UserDefaults.standard.array(forKey: key) as? [Double], v.count == 4 else { return nil }
            return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
        }
        set {
            guard let r = newValue else { return }
            UserDefaults.standard.set([Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)], forKey: key)
        }
    }
}

private final class NightView: UIView {
    /// How dark the shade is (0 clear, 1 black).
    private static let darkness: CGFloat = 0.65

    private let shade = CAShapeLayer()
    private let mover = NightHandle(.move)
    private let sizer = NightHandle(.size)
    /// Where it was last put; shown fitted to the window as it is now.
    private var hole: CGRect?
    private var shown = CGRect.zero
    /// The hole as a drag began.
    private var held = CGRect.zero

    init() {
        super.init(frame: .zero)
        isOpaque = false
        shade.fillRule = .evenOdd
        shade.fillColor = UIColor(white: 0, alpha: Self.darkness).cgColor
        layer.addSublayer(shade)
        for h in [mover, sizer] {
            addSubview(h)
            h.onBegan = { [weak self] in
                guard let self = self else { return }
                self.held = self.shown
            }
            h.onEnded = { [weak self] in NightHole.saved = self?.shown }
        }
        mover.onDrag = { [weak self] d in
            guard let self = self else { return }
            self.put(NightHole.moved(self.held, by: d, in: self.bounds))
        }
        sizer.onDrag = { [weak self] d in
            guard let self = self else { return }
            self.put(NightHole.sized(self.held, by: d, in: self.bounds))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func put(_ r: CGRect) {
        hole = r
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        shown = NightHole.moved(hole ?? NightHole.saved ?? NightHole.standard(in: bounds), by: .zero, in: bounds)
        let path = UIBezierPath(rect: bounds)
        path.append(UIBezierPath(roundedRect: shown, cornerRadius: NightHole.corner))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        shade.path = path.cgPath
        CATransaction.commit()
        mover.frame = CGRect(x: shown.midX - NightHandle.moverSize.width / 2, y: shown.maxY + 1,
                             width: NightHandle.moverSize.width, height: NightHandle.moverSize.height)
        sizer.frame = CGRect(x: shown.maxX - NightHole.corner, y: shown.maxY - NightHole.corner,
                             width: NightHandle.sizerSide, height: NightHandle.sizerSide)
    }
}

/// A handle of the hole, in the shade outside it, so a stroke in the hole
/// never lands on one: a short bar, or an arc round the hole's corner.
private final class NightHandle: UIView {
    enum Kind { case move, size }
    /// Larger than they look, for a finger.
    static let moverSize = CGSize(width: 100, height: 31)
    /// From the middle of the hole's corner arc.
    static let sizerSide: CGFloat = 52

    var onBegan: (() -> Void)?
    /// How far it has been dragged since it was taken.
    var onDrag: ((CGSize) -> Void)?
    var onEnded: (() -> Void)?

    private let kind: Kind
    private let mark = CAShapeLayer()
    private var touch: UITouch?
    private var from = CGPoint.zero
    private static let quiet: Float = 0.45

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        let path = UIBezierPath()
        switch kind {
        case .move:
            let middle = CGPoint(x: Self.moverSize.width / 2, y: 12)
            path.move(to: CGPoint(x: middle.x - 28, y: middle.y))
            path.addLine(to: CGPoint(x: middle.x + 28, y: middle.y))
        case .size:
            path.append(UIBezierPath(arcCenter: .zero, radius: NightHole.corner + 9, startAngle: .pi * 0.06,
                                     endAngle: .pi * 0.44, clockwise: true))
        }
        mark.path = path.cgPath
        mark.fillColor = nil
        mark.strokeColor = UIColor.white.cgColor
        mark.lineWidth = 5
        mark.lineCap = .round
        mark.opacity = Self.quiet
        layer.addSublayer(mark)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard bounds.contains(point) else { return false }
        return kind == .move || hypot(point.x, point.y) >= NightHole.corner + 1
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // (Not a resting palm: a contact far broader than a fingertip.)
        guard touch == nil, let t = touches.first, t.majorRadius - t.majorRadiusTolerance < 55 else { return }
        touch = t
        from = t.location(in: window)
        mark.opacity = 1
        onBegan?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touch, touches.contains(t) else { return }
        let p = t.location(in: window)
        onDrag?(CGSize(width: p.x - from.x, height: p.y - from.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }

    private func release(_ touches: Set<UITouch>) {
        guard let t = touch, touches.contains(t) else { return }
        touch = nil
        mark.opacity = Self.quiet
        onEnded?()
    }
}

// Guides.swift
//
// The guides drawn over the canvas in screen space, in the ruler's pale
// blue: a ruler, a circle stencil, a square stencil and a curve. One shows
// at a time (the sidebar's Ruler shows or hides it; its tray's Type picks
// which). Two fingers move and turn any of them (holding at each 45°). One
// finger moves the ruler by its strip, sizes the circle or square by its
// rim, and drags the curve's points; three slide the ruler's markings.
// A finger held on a curve point picks it: two stems come out of it, which
// turn and stretch the curve there together, or one by itself once that
// one's knob is held (GuideCurve, in GuideGeometry.swift, has the shape).
// Pencil strokes that start on or near a guide's edge run along that edge;
// strokes started inside a stencil's hole stay inside it, as a mask. The
// guides take no touches themselves: their gestures sit on the canvas view
// (`install`).
//
// PoseSteadier, at the end, keeps a guide (or the stamp) where it was
// when two fingers lift: lifting nudges the fingers, and the last few
// hundredths of a second before they leave are dropped.

import UIKit

/// The kinds of guide.
enum GuideKind: Int, CaseIterable {
    case ruler, circle, square, curve

    var name: String { ["Ruler", "Circle", "Square", "Curve"][rawValue] }
    var symbol: String {
        ["ruler", "circle", "square", "point.topleft.down.curvedto.point.bottomright.up"][rawValue]
    }
    /// The sidebar's picture (the curve has none of its own yet: the
    /// ruler's stands in).
    var artName: String {
        switch self {
        case .ruler, .curve: return "tool-ruler"
        case .circle: return "tool-circle"
        case .square: return "tool-square"
        }
    }
}

final class RulerOverlay: UIView {
    /// The guide is shown or hidden (the sidebar's Ruler).
    var onShownChanged: ((Bool) -> Void)?
    /// Its kind changed (the sidebar's picture follows it).
    var onKindChanged: ((GuideKind) -> Void)?
    private(set) var isShown = false
    private(set) var kind: GuideKind = GuideKind(rawValue: UserDefaults.standard.integer(forKey: RulerOverlay.kindKey)) ?? .ruler
    private static let kindKey = "guideKind"

    /// Across the ruler, in points (about three quarters of an inch).
    static let thickness: CGFloat = 96
    /// A stroke starting this far outside an edge still runs along it.
    static let snapReach: CGFloat = 28
    /// The stencils' plastic round their holes, in points.
    static let rim: CGFloat = 44
    /// Half the curve's band across (its edges are this far each side).
    static let curveHalf: CGFloat = 24
    /// A finger this near a curve point, or a stem's knob, picks it up.
    private static let pointReach: CGFloat = 26
    /// A stem is drawn this much longer than it is, so that the shortest
    /// one's knob is still clear of its point.
    private static let stemLead: CGFloat = 52
    /// The button that puts a loose stem back in line: how far from its
    /// point, its size, and how near a finger presses it.
    private static let rejoinAt: CGFloat = 28
    private static let rejoinRadius: CGFloat = 9
    private static let rejoinReach: CGFloat = 22
    private static let smallest: CGFloat = 20

    private let band = RulerBand()
    /// The circle, square and curve: shape layers on a view of no size at
    /// the guide's centre, turned with it.
    private let stencil = UIView()
    private let fillLayer = CAShapeLayer()
    private let edgeLayer = CAShapeLayer()
    private let tickLayer = CAShapeLayer()
    private let spineLayer = CAShapeLayer()
    /// The picked curve point's stems and their knobs, and the point itself.
    private let stemLayer = CAShapeLayer()
    private let knobLayer = CAShapeLayer()
    private let pointLayer = CAShapeLayer()
    private let pickedLayer = CAShapeLayer()
    private let rejoinIcons: [GuideCurve.Side: UIImageView] = [.back: UIImageView(), .ahead: UIImageView()]
    private let infoLabel = UILabel()

    /// Where the guide's middle sits and which way it runs (view points,
    /// radians); nil until first laid out.
    private var guideCenter: CGPoint?
    private var angle: CGFloat = 0
    /// The circle's hole, from its middle (points).
    private var radius: CGFloat = 1.25 * RulerOverlay.pointsPerInch
    /// Half the square's hole each way (points; it can be oblong).
    private var halfSize = CGSize(width: 1.25 * RulerOverlay.pointsPerInch, height: 1.25 * RulerOverlay.pointsPerInch)
    /// The curve, about the guide's middle, unturned.
    private var curve = GuideCurve([
        CGPoint(x: -1.4 * RulerOverlay.pointsPerInch, y: 0.35 * RulerOverlay.pointsPerInch),
        CGPoint(x: -0.1 * RulerOverlay.pointsPerInch, y: -0.45 * RulerOverlay.pointsPerInch),
        CGPoint(x: 1.3 * RulerOverlay.pointsPerInch, y: 0.3 * RulerOverlay.pointsPerInch),
    ])
    /// The curve point whose stems are out.
    private var picked: Int?
    /// What a finger can take hold of on the curve.
    private enum CurvePart: Equatable {
        case point(Int)
        /// The knob at the end of one of the picked point's stems.
        case knob(GuideCurve.Side)
        /// The button at the foot of a loose stem.
        case rejoin(GuideCurve.Side)
    }

    private var gestures: [UIGestureRecognizer] = []
    private let move = UIPanGestureRecognizer()
    private let twist = UIRotationGestureRecognizer()
    private let slide = UIPanGestureRecognizer()
    /// Three fingers slide the ruler's markings along it.
    private let values = UIPanGestureRecognizer()
    /// A finger held on a curve point or a stem's knob.
    private let press = UILongPressGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private var twoFingerStart: (center: CGPoint, angle: CGFloat, centroid: CGPoint, rotation: CGFloat)?
    /// One of the two fingers lifted mid-move: when it comes back the
    /// move starts afresh from where the guide is.
    private var twoFingerDipped = false
    private var steadier = PoseSteadier()
    /// The ruler where the finger dragging it took hold: its middle and its 0.
    private var dragStart: (center: CGPoint, zero: CGFloat)?
    private var valuesStart: CGFloat?
    /// Where the finger that `slide` follows came down (view points).
    private var slideFrom = CGPoint.zero
    /// How far those fingers have slid, for when they lift (as `steadier`).
    private var slideSteadier = PoseSteadier()
    /// The ruler before the first finger moved it. Three fingers rarely land
    /// at once: what the first of them did in that moment is undone.
    private var untouched: (center: CGPoint, angle: CGFloat, zero: CGFloat, time: CFTimeInterval)?
    private var editStart: (center: CGPoint, radius: CGFloat, half: CGSize, finger: CGPoint, sides: CGPoint,
                            part: CurvePart?, anchor: CGPoint)?
    private lazy var gate = RulerGestureGate(ruler: self)
    /// Off while a piece floats in its frame (its overlay takes touches).
    var gesturesAllowed = true { didSet { updateGestures() } }
    /// Touches the guide leaves to something over it (the stamp).
    var yieldsTouch: ((UITouch) -> Bool)?
    /// The Pencil is on the canvas: the hand resting beside it drags nothing.
    var pencilDown: (() -> Bool)?
    /// A curve point was picked.
    var onPointPicked: (() -> Void)?
    /// Is a curve point picked? (A finger's tap elsewhere lets go of it.)
    var hasPickedPoint: Bool { isShown && kind == .curve && picked != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
        band.pointsPerInch = Self.pointsPerInch
        addSubview(band)
        stencil.isUserInteractionEnabled = false
        stencil.bounds = .zero
        addSubview(stencil)
        fillLayer.fillColor = RulerBand.fill.cgColor
        fillLayer.fillRule = .evenOdd
        fillLayer.strokeColor = nil
        edgeLayer.fillColor = nil
        edgeLayer.strokeColor = RulerBand.ink.cgColor
        edgeLayer.lineWidth = 1
        tickLayer.fillColor = nil
        tickLayer.strokeColor = RulerBand.ink.cgColor
        tickLayer.lineWidth = 0.75
        spineLayer.fillColor = nil
        spineLayer.strokeColor = RulerBand.ink.withAlphaComponent(0.55).cgColor
        spineLayer.lineWidth = 1
        spineLayer.lineDashPattern = [4, 4]
        pointLayer.fillColor = UIColor.white.withAlphaComponent(0.9).cgColor
        pointLayer.strokeColor = RulerBand.ink.cgColor
        pointLayer.lineWidth = 1.5
        stemLayer.fillColor = nil
        stemLayer.strokeColor = RulerBand.ink.cgColor
        stemLayer.lineWidth = 1.5
        knobLayer.fillColor = UIColor.white.withAlphaComponent(0.9).cgColor
        knobLayer.strokeColor = RulerBand.ink.cgColor
        knobLayer.lineWidth = 1.5
        pickedLayer.fillColor = RulerBand.ink.cgColor
        pickedLayer.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        pickedLayer.lineWidth = 1.5
        for l in [fillLayer, edgeLayer, tickLayer, spineLayer, stemLayer, knobLayer, pointLayer, pickedLayer] {
            l.frame = .zero
            l.contentsScale = UIScreen.main.scale
            stencil.layer.addSublayer(l)
        }
        for icon in rejoinIcons.values {
            icon.image = UIImage(systemName: "arrow.counterclockwise",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
            icon.tintColor = RulerBand.ink.withAlphaComponent(0.8)
            icon.contentMode = .center
            icon.backgroundColor = UIColor.white.withAlphaComponent(0.85)
            icon.bounds = CGRect(x: 0, y: 0, width: 2 * Self.rejoinRadius, height: 2 * Self.rejoinRadius)
            icon.layer.cornerRadius = Self.rejoinRadius
            icon.layer.borderWidth = 0.75
            icon.layer.borderColor = RulerBand.ink.withAlphaComponent(0.5).cgColor
            icon.alpha = 0
            stencil.addSubview(icon)
        }
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        infoLabel.textColor = RulerBand.ink
        infoLabel.backgroundColor = UIColor(white: 1, alpha: 0.85)
        infoLabel.textAlignment = .center
        infoLabel.layer.cornerRadius = 8
        infoLabel.clipsToBounds = true
        infoLabel.isHidden = true
        addSubview(infoLabel)
        updateShape()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Puts the guide's gestures on `view` (the canvas view); `undoTap`
    /// (the two-finger tap) waits for the two-finger move to fail.
    func install(on view: UIView, undoTap: UIGestureRecognizer?) {
        move.minimumNumberOfTouches = 2
        move.maximumNumberOfTouches = 2
        move.addTarget(self, action: #selector(twoFingers(_:)))
        twist.addTarget(self, action: #selector(twoFingers(_:)))
        slide.maximumNumberOfTouches = 1
        slide.addTarget(self, action: #selector(slid(_:)))
        values.minimumNumberOfTouches = 3
        values.maximumNumberOfTouches = 3
        values.addTarget(self, action: #selector(slidValues(_:)))
        // (Sooner than Carnet's eyedropper, which a held finger starts too.)
        press.minimumPressDuration = 0.4
        press.addTarget(self, action: #selector(pressed(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
        tap.addTarget(self, action: #selector(tapped(_:)))
        tap.require(toFail: doubleTap)
        gestures = [move, twist, slide, values, press, doubleTap, tap]
        for g in gestures {
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            g.delegate = gate
            view.addGestureRecognizer(g)
        }
        undoTap?.require(toFail: move)
        updateGestures()
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        isHidden = !shown
        if !shown { pick(nil, animated: false) }
        updateGestures()
        if shown { layoutGuide() }
        onShownChanged?(shown)
    }

    func setKind(_ k: GuideKind) {
        guard k != kind else { return }
        pick(nil, animated: false)
        kind = k
        UserDefaults.standard.set(k.rawValue, forKey: Self.kindKey)
        infoLabel.isHidden = true
        updateShape()
        layoutGuide()
        onKindChanged?(k)
    }

    private func updateGestures() {
        for g in gestures { g.isEnabled = isShown && gesturesAllowed }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutGuide()
    }

    private var axis: CGPoint { CGPoint(x: cos(angle), y: sin(angle)) }
    private var normal: CGPoint { CGPoint(x: -sin(angle), y: cos(angle)) }

    private func layoutGuide() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let c = clamped(guideCenter ?? CGPoint(x: bounds.midX, y: bounds.midY))
        guideCenter = c
        band.isHidden = kind != .ruler
        stencil.isHidden = kind == .ruler
        if kind == .ruler {
            // Long enough to cross the screen from anywhere on it, at any angle.
            let length = ceil(2 * hypot(bounds.width, bounds.height))
            let size = CGSize(width: length, height: Self.thickness)
            if band.bounds.size != size {
                band.transform = .identity
                band.bounds = CGRect(origin: .zero, size: size)
                band.setNeedsDisplay()
            }
            band.center = c
            band.transform = CGAffineTransform(rotationAngle: angle)
        } else {
            stencil.center = c
            stencil.transform = CGAffineTransform(rotationAngle: angle)
            // (Upright, however the curve is turned.)
            for icon in rejoinIcons.values { icon.transform = CGAffineTransform(rotationAngle: -angle) }
        }
        infoLabel.sizeToFit()
        infoLabel.bounds.size = CGSize(width: infoLabel.bounds.width + 16, height: infoLabel.bounds.height + 8)
        infoLabel.center = kind == .curve ? toView(curve.line[curve.line.count / 2]) : c
    }

    /// The middle stays on screen.
    private func clamped(_ p: CGPoint) -> CGPoint {
        let r = middleArea
        guard r.width > 0, r.height > 0 else { return p }
        return CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    private var middleArea: CGRect { bounds.insetBy(dx: 20, dy: 20) }

    // MARK: Guide space

    /// A view point about the guide's middle, unturned.
    private func toLocal(_ p: CGPoint) -> CGPoint {
        guard let c = guideCenter else { return p }
        let d = CGPoint(x: p.x - c.x, y: p.y - c.y)
        return CGPoint(x: d.x * cos(angle) + d.y * sin(angle), y: -d.x * sin(angle) + d.y * cos(angle))
    }

    private func toView(_ q: CGPoint) -> CGPoint {
        let c = guideCenter ?? .zero
        return CGPoint(x: c.x + q.x * cos(angle) - q.y * sin(angle), y: c.y + q.x * sin(angle) + q.y * cos(angle))
    }

    /// A view vector (a finger's travel) in guide space.
    private func localVector(_ v: CGPoint) -> CGPoint {
        CGPoint(x: v.x * cos(angle) + v.y * sin(angle), y: -v.x * sin(angle) + v.y * cos(angle))
    }

    // MARK: Shapes

    /// Draws the stencil for its kind and size (the ruler draws itself).
    private func updateShape() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        spineLayer.path = nil
        pointLayer.path = nil
        switch kind {
        case .ruler:
            fillLayer.path = nil
            edgeLayer.path = nil
            tickLayer.path = nil
        case .circle:
            let r = radius, o = radius + Self.rim
            let fill = CGMutablePath()
            fill.addEllipse(in: CGRect(x: -o, y: -o, width: 2 * o, height: 2 * o))
            fill.addEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            fillLayer.fillRule = .evenOdd
            fillLayer.path = fill
            edgeLayer.path = fill
            // Every 5° round the hole; longer at 15° and the quarters.
            let ticks = CGMutablePath()
            for i in 0..<72 {
                let a = CGFloat(i) * .pi / 36
                let len: CGFloat = i % 18 == 0 ? 16 : i % 3 == 0 ? 10 : 5
                let u = CGPoint(x: cos(a), y: sin(a))
                ticks.move(to: CGPoint(x: u.x * r, y: u.y * r))
                ticks.addLine(to: CGPoint(x: u.x * (r + len), y: u.y * (r + len)))
            }
            addCross(to: ticks)
            tickLayer.path = ticks
        case .square:
            let w = halfSize.width, h = halfSize.height, m = Self.rim
            let fill = CGMutablePath()
            fill.addRoundedRect(in: CGRect(x: -w - m, y: -h - m, width: 2 * (w + m), height: 2 * (h + m)),
                                cornerWidth: 10, cornerHeight: 10)
            fill.addRect(CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h))
            fillLayer.fillRule = .evenOdd
            fillLayer.path = fill
            edgeLayer.path = fill
            // Sixteenths along each side of the hole, from its corners.
            let ticks = CGMutablePath()
            let step = Self.pointsPerInch / 16
            func run(from a: CGPoint, along u: CGPoint, out n: CGPoint, length: CGFloat) {
                var i = 0
                while CGFloat(i) * step <= length + 0.01 {
                    let len: CGFloat = i % 16 == 0 ? 16 : i % 8 == 0 ? 12 : i % 4 == 0 ? 8 : i % 2 == 0 ? 6 : 3.5
                    let p = CGPoint(x: a.x + u.x * CGFloat(i) * step, y: a.y + u.y * CGFloat(i) * step)
                    ticks.move(to: p)
                    ticks.addLine(to: CGPoint(x: p.x + n.x * len, y: p.y + n.y * len))
                    i += 1
                }
            }
            run(from: CGPoint(x: -w, y: -h), along: CGPoint(x: 1, y: 0), out: CGPoint(x: 0, y: -1), length: 2 * w)
            run(from: CGPoint(x: -w, y: h), along: CGPoint(x: 1, y: 0), out: CGPoint(x: 0, y: 1), length: 2 * w)
            run(from: CGPoint(x: -w, y: -h), along: CGPoint(x: 0, y: 1), out: CGPoint(x: -1, y: 0), length: 2 * h)
            run(from: CGPoint(x: w, y: -h), along: CGPoint(x: 0, y: 1), out: CGPoint(x: 1, y: 0), length: 2 * h)
            addCross(to: ticks)
            tickLayer.path = ticks
        case .curve:
            let line = CGMutablePath()
            line.addLines(between: curve.line)
            // The band: the curve drawn wide, its outline made one shape.
            let outline = line.copy(strokingWithWidth: 2 * Self.curveHalf, lineCap: .round, lineJoin: .round,
                                    miterLimit: 10).normalized()
            fillLayer.fillRule = .nonZero
            fillLayer.path = outline
            edgeLayer.path = outline
            tickLayer.path = nil
            spineLayer.path = line
            let dots = CGMutablePath()
            for (i, p) in curve.points.enumerated() where i != picked { Self.addDot(to: dots, at: p.at, radius: 7) }
            pointLayer.path = dots
        }
        updateStems()
    }

    private static func addDot(to path: CGMutablePath, at p: CGPoint, radius r: CGFloat) {
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    }

    /// Where a stem's knob is drawn.
    private func knob(_ side: GuideCurve.Side, at i: Int) -> CGPoint? {
        guard let s = curve.stem(side, at: i) else { return nil }
        let p = curve.points[i].at, l = s.length + Self.stemLead
        return CGPoint(x: p.x + cos(s.angle) * l, y: p.y + sin(s.angle) * l)
    }

    private func rejoinButton(_ side: GuideCurve.Side, at i: Int) -> CGPoint? {
        guard curve.isLoose(side, at: i), let s = curve.stem(side, at: i) else { return nil }
        let p = curve.points[i].at
        return CGPoint(x: p.x + cos(s.angle) * Self.rejoinAt, y: p.y + sin(s.angle) * Self.rejoinAt)
    }

    /// A curve point's stems and knobs: all the way `out`, or drawn in
    /// under its dot.
    private func stemPaths(of i: Int, out: Bool) -> (stems: CGPath, knobs: CGPath) {
        let stems = CGMutablePath(), knobs = CGMutablePath()
        let p = curve.points[i].at
        for side in GuideCurve.Side.allCases {
            guard let k = knob(side, at: i) else { continue }
            stems.move(to: p)
            stems.addLine(to: out ? k : p)
            Self.addDot(to: knobs, at: out ? k : p, radius: out ? 7 : 1)
        }
        return (stems, knobs)
    }

    /// Draws the picked point and its stems (none with no point picked).
    private func updateStems() {
        let i = kind == .curve ? picked : nil
        let paths = i.map { stemPaths(of: $0, out: true) }
        stemLayer.path = paths?.stems
        knobLayer.path = paths?.knobs
        let dot = CGMutablePath()
        if let i = i { Self.addDot(to: dot, at: curve.points[i].at, radius: 8) }
        pickedLayer.path = dot
        for (side, icon) in rejoinIcons {
            let at = i.flatMap { rejoinButton(side, at: $0) }
            if let at = at { icon.center = at }
            icon.alpha = at == nil ? 0 : 1
        }
    }

    /// Picks a curve point, whose stems come out of it, or none: those of
    /// the one picked go back in.
    private func pick(_ i: Int?, animated: Bool = true) {
        guard i != picked else { return }
        let old = picked
        picked = i
        updateShape()
        if animated, kind == .curve {
            // (Model values are set already: these only show the way there.)
            func animate(_ layer: CAShapeLayer, from: CGPath, to: CGPath) {
                let a = CABasicAnimation(keyPath: "path")
                a.fromValue = from
                a.toValue = to
                a.duration = 0.18
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(a, forKey: "stems")
            }
            if let i = i {
                let from = stemPaths(of: i, out: false), to = stemPaths(of: i, out: true)
                animate(stemLayer, from: from.stems, to: to.stems)
                animate(knobLayer, from: from.knobs, to: to.knobs)
            } else if let old = old {
                let from = stemPaths(of: old, out: true), to = stemPaths(of: old, out: false)
                animate(stemLayer, from: from.stems, to: to.stems)
                animate(knobLayer, from: from.knobs, to: to.knobs)
            }
        } else {
            stemLayer.removeAnimation(forKey: "stems")
            knobLayer.removeAnimation(forKey: "stems")
        }
        if i != nil { onPointPicked?() }
    }

    /// A small cross at the middle, to line the hole up by.
    private func addCross(to path: CGMutablePath) {
        path.move(to: CGPoint(x: -7, y: 0))
        path.addLine(to: CGPoint(x: 7, y: 0))
        path.move(to: CGPoint(x: 0, y: -7))
        path.addLine(to: CGPoint(x: 0, y: 7))
    }

    // MARK: Where things are

    /// Is `p` (view points) on the guide itself: the ruler's strip, a
    /// stencil's rim, the curve's band (or the stems out of it)?
    func isOnGuide(_ p: CGPoint, slop: CGFloat = 8) -> Bool {
        guard isShown, guideCenter != nil else { return false }
        let q = toLocal(p)
        switch kind {
        case .ruler:
            return abs(q.y) <= Self.thickness / 2 + slop
        case .circle:
            let d = hypot(q.x, q.y)
            return d >= radius - slop && d <= radius + Self.rim + slop
        case .square:
            let w = halfSize.width, h = halfSize.height, m = Self.rim
            let inOuter = abs(q.x) <= w + m + slop && abs(q.y) <= h + m + slop
            let inHole = abs(q.x) < w - slop && abs(q.y) < h - slop
            return inOuter && !inHole
        case .curve:
            return curvePart(at: q) != nil || isOnBand(q, slop: slop)
        }
    }

    /// For a stroke starting at `p`: a function putting each later point
    /// where the guide lets it go (along an edge, or held inside a hole),
    /// or nil when the stroke starts away from the guide.
    func snap(startingAt p: CGPoint) -> ((CGPoint) -> CGPoint)? {
        guard isShown, let c = guideCenter else { return nil }
        let q = toLocal(p)
        let reach = Self.snapReach
        // Guide space at the stroke's start (the guide holds still while
        // the Pencil draws).
        let cosA = cos(angle), sinA = sin(angle)
        let local: (CGPoint) -> CGPoint = { v in
            let d = CGPoint(x: v.x - c.x, y: v.y - c.y)
            return CGPoint(x: d.x * cosA + d.y * sinA, y: -d.x * sinA + d.y * cosA)
        }
        let view: (CGPoint) -> CGPoint = { l in
            CGPoint(x: c.x + l.x * cosA - l.y * sinA, y: c.y + l.x * sinA + l.y * cosA)
        }
        switch kind {
        case .ruler:
            guard abs(q.y) <= Self.thickness / 2 + reach else { return nil }
            let e = q.y >= 0 ? Self.thickness / 2 : -Self.thickness / 2
            return { v in view(CGPoint(x: local(v).x, y: e)) }
        case .circle:
            let r = radius, d = hypot(q.x, q.y)
            if d <= r - reach {
                // Inside the hole: kept inside it.
                return { v in
                    let l = local(v), dl = hypot(l.x, l.y)
                    return dl <= r ? v : view(CGPoint(x: l.x * r / dl, y: l.y * r / dl))
                }
            }
            guard d <= r + Self.rim + reach else { return nil }
            // On the rim or near the hole's edge: round the edge.
            return { v in
                let l = local(v), dl = hypot(l.x, l.y)
                guard dl > 1e-3 else { return view(CGPoint(x: r, y: 0)) }
                return view(CGPoint(x: l.x * r / dl, y: l.y * r / dl))
            }
        case .square:
            let w = halfSize.width, h = halfSize.height
            if abs(q.x) <= w - reach && abs(q.y) <= h - reach {
                return { v in
                    let l = local(v)
                    return view(CGPoint(x: min(max(l.x, -w), w), y: min(max(l.y, -h), h)))
                }
            }
            guard abs(q.x) <= w + Self.rim + reach, abs(q.y) <= h + Self.rim + reach else { return nil }
            // Round the hole's edge, corners and all: each point goes to
            // the nearest place on it.
            return { v in
                let l = local(v)
                if abs(l.x) < w && abs(l.y) < h {
                    return view(w - abs(l.x) < h - abs(l.y)
                                ? CGPoint(x: l.x < 0 ? -w : w, y: l.y)
                                : CGPoint(x: l.x, y: l.y < 0 ? -h : h))
                }
                return view(CGPoint(x: min(max(l.x, -w), w), y: min(max(l.y, -h), h)))
            }
        case .curve:
            guard let s = curve.nearest(to: q), abs(s.offset) <= Self.curveHalf + reach else { return nil }
            let side: CGFloat = s.offset >= 0 ? 1 : -1
            var step = s.step
            // Along that edge, keeping to the part of the curve it is on
            // (where the curve comes back near itself, it doesn't jump).
            return { [weak self] v in
                guard let e = self?.curve.edge(from: local(v), side: side, half: Self.curveHalf, near: step) else { return v }
                step = e.step
                return view(e.point)
            }
        }
    }

    /// Is `q` (guide space) on the curve's band?
    private func isOnBand(_ q: CGPoint, slop: CGFloat = 8) -> Bool {
        (curve.nearest(to: q)?.distance ?? .greatestFiniteMagnitude) <= Self.curveHalf + slop
    }

    /// What a finger at `q` (guide space) takes hold of on the curve, if
    /// anything: of the picked point, its stems' knobs and their buttons,
    /// the one most under it; then any other point.
    private func curvePart(at q: CGPoint) -> CurvePart? {
        var best: (part: CurvePart, d: CGFloat)?
        func offer(_ part: CurvePart, at p: CGPoint?, reach: CGFloat) {
            guard let p = p else { return }
            let d = hypot(q.x - p.x, q.y - p.y) / reach
            if d <= 1, d < (best?.d ?? .greatestFiniteMagnitude) { best = (part, d) }
        }
        if let i = picked {
            offer(.point(i), at: curve.points[i].at, reach: Self.pointReach)
            for side in GuideCurve.Side.allCases {
                offer(.knob(side), at: knob(side, at: i), reach: Self.pointReach)
                offer(.rejoin(side), at: rejoinButton(side, at: i), reach: Self.rejoinReach)
            }
            if let b = best { return b.part }
        }
        for (i, p) in curve.points.enumerated() { offer(.point(i), at: p.at, reach: Self.pointReach) }
        return best?.part
    }

    /// Does a finger resting here hold the guide (so it is not picking a
    /// colour off the canvas)? The ruler's strip, and the curve's points
    /// and stems.
    func holdsFinger(_ touch: UITouch) -> Bool {
        guard isShown, gesturesAllowed, guideCenter != nil else { return false }
        let p = touch.location(in: self)
        switch kind {
        case .ruler: return isOnGuide(p)
        case .curve: return curvePart(at: toLocal(p)) != nil
        case .circle, .square: return false
        }
    }

    // MARK: Gestures

    private func isActive(_ g: UIGestureRecognizer) -> Bool { g.state == .began || g.state == .changed }

    /// Ends gestures under way; what they did so far stays.
    private func cancel(_ gs: [UIGestureRecognizer]) {
        for g in gs where isActive(g) {
            g.isEnabled = false
            g.isEnabled = true
        }
    }

    fileprivate func receives(_ touch: UITouch, for g: UIGestureRecognizer) -> Bool {
        // A palm resting beside the Pencil is not a finger: skip contacts
        // far broader than a fingertip.
        guard touch.majorRadius - touch.majorRadiusTolerance < 55, !(yieldsTouch?(touch) ?? false) else { return false }
        // Only where a double tap does something: a tap anywhere else need
        // not wait to see whether a second one comes.
        guard g === doubleTap else { return true }
        let p = touch.location(in: self)
        switch kind {
        case .ruler: return isOnGuide(p)
        case .circle, .square: return false
        case .curve: return canRemovePoint(at: toLocal(p))
        }
    }

    private func canRemovePoint(at q: CGPoint) -> Bool {
        guard curve.points.count > 2, case .point = curvePart(at: q) else { return false }
        return true
    }

    fileprivate func together(_ g: UIGestureRecognizer, _ other: UIGestureRecognizer) -> Bool {
        func are(_ a: UIGestureRecognizer, _ b: UIGestureRecognizer) -> Bool {
            (g === a && other === b) || (g === b && other === a)
        }
        if are(move, twist) { return true }
        // The ruler's fingers land one after another: more of them take over
        // from the ones that have begun to move it.
        return kind == .ruler && (are(slide, move) || are(slide, twist) || are(values, slide) || are(values, move) || are(values, twist))
    }

    /// Where the finger of a one-finger gesture came down (view points).
    private func start(of g: UIGestureRecognizer, in v: UIView) -> CGPoint {
        let p = convert(g.location(in: v), from: v)
        guard let t = (g as? UIPanGestureRecognizer)?.translation(in: v) else { return p }
        return CGPoint(x: p.x - t.x, y: p.y - t.y)
    }

    /// One finger acts only on the guide: the ruler's strip, a stencil's
    /// rim, a curve point or a picked one's stems (a tap on the curve's band
    /// adds a point; a double tap on one takes it away). With a curve point
    /// picked, a tap anywhere but on it or its stems lets go of it.
    fileprivate func shouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard pencilDown?() != true else { return false }
        if g === values { return kind == .ruler }
        if g === move || g === twist { return !isActive(values) }
        guard let v = g.view else { return false }
        let p = start(of: g, in: v)
        if g === slide { slideFrom = p }
        switch kind {
        case .ruler:
            return (g === slide || g === doubleTap) && isOnGuide(p)
        case .circle, .square:
            return g === slide && isOnGuide(p)
        case .curve:
            let q = toLocal(p), part = curvePart(at: q)
            if g === doubleTap { return canRemovePoint(at: q) }
            if g === tap {
                switch part {
                case .rejoin: return true
                case .knob: return false
                case .point(let i): return picked != nil && i != picked
                case nil: return picked != nil || isOnBand(q)
                }
            }
            // Dragged or held.
            switch part {
            case .point, .knob: return true
            case .rejoin, nil: return false
            }
        }
    }

    @objc private func twoFingers(_ g: UIGestureRecognizer) {
        // (Three fingers have taken over from two.)
        guard let v = move.view, !isActive(values) else { return }
        guard isActive(move) || isActive(twist) else {
            // Lifted: back to where the guide stood just before the
            // fingers left (lifting nudges them).
            if twoFingerStart != nil, let pose = steadier.settled() {
                guideCenter = pose.center
                angle = pose.angle
                layoutGuide()
            }
            twoFingerStart = nil
            twoFingerDipped = false
            steadier.reset()
            infoLabel.isHidden = true
            return
        }
        // Only while both fingers are down: with one lifted, the other
        // alone would pull the guide toward it. (Nor while the Pencil draws
        // along it.)
        let source: UIGestureRecognizer = isActive(move) ? move : twist
        guard source.numberOfTouches >= 2, !isActive(twist) || twist.numberOfTouches >= 2, pencilDown?() != true else {
            twoFingerDipped = true
            return
        }
        if twoFingerStart == nil {
            if isActive(slide) {
                // A second finger joined the one dragging the ruler.
                dragStart = nil
                cancel([slide])
            } else {
                noteUntouched()
            }
        }
        let centroid = convert(source.location(in: v), from: v)
        if twoFingerStart == nil || twoFingerDipped, let c = guideCenter {
            twoFingerStart = (c, angle, centroid, twist.rotation)
            twoFingerDipped = false
        }
        guard let start = twoFingerStart else { return }
        // Turned about the fingers, holding at each 45° within 3° (with
        // Shift, only in 45° steps).
        let a = TurnSnap.held(start.angle + (twist.rotation - start.rotation),
                              shift: TurnSnap.shift(twist) || TurnSnap.shift(g))
        let turn = a - start.angle
        let d = CGPoint(x: start.center.x - start.centroid.x, y: start.center.y - start.centroid.y)
        let rd = CGPoint(x: d.x * cos(turn) - d.y * sin(turn), y: d.x * sin(turn) + d.y * cos(turn))
        angle = a
        guideCenter = clamped(CGPoint(x: centroid.x + rd.x, y: centroid.y + rd.y))
        steadier.record(center: guideCenter ?? centroid, angle: angle)
        var degrees = Int((a * 180 / .pi).rounded()) % (kind == .ruler ? 180 : 360)
        if degrees < 0 { degrees += kind == .ruler ? 180 : 360 }
        infoLabel.text = "\(degrees)°"
        infoLabel.isHidden = false
        layoutGuide()
    }

    @objc private func slid(_ g: UIPanGestureRecognizer) {
        guard let v = g.view else { return }
        switch kind {
        case .ruler:
            dragRuler(g, in: v)
        case .circle, .square, .curve:
            let t = g.translation(in: v)
            switch g.state {
            case .began:
                beginEdit(at: slideFrom)
            case .changed, .ended:
                edit(by: t, done: g.state == .ended)
            default:
                endEdit()
            }
        }
    }

    private func noteUntouched() {
        guard kind == .ruler, let c = guideCenter else { return }
        untouched = (c, angle, band.zeroOffset, CACurrentMediaTime())
    }

    /// One finger on the strip moves the ruler, its markings with it.
    private func dragRuler(_ g: UIPanGestureRecognizer, in v: UIView) {
        switch g.state {
        case .began, .changed:
            if g.state == .began { noteUntouched() }
            // The ruler holds still while the Pencil draws along it, and goes
            // on from there.
            guard pencilDown?() != true, let c = guideCenter else {
                dragStart = nil
                return
            }
            if dragStart == nil {
                dragStart = (c, band.zeroOffset)
                g.setTranslation(.zero, in: v)
                slideSteadier.reset()
            }
            let t = g.translation(in: v)
            slideSteadier.record(center: t, angle: 0)
            moveRuler(by: t)
        case .ended:
            if dragStart != nil, let t = slideSteadier.settled()?.center { moveRuler(by: t) }
            dragStart = nil
        default:
            dragStart = nil
        }
    }

    /// The ruler's middle stays on screen; as its strip runs on past the
    /// screen both ways, a finger pulling it along slides the markings then,
    /// which looks the same.
    private func moveRuler(by t: CGPoint) {
        guard let s = dragStart else { return }
        let free = CGPoint(x: s.center.x + t.x, y: s.center.y + t.y)
        let c = RulerStrip.middle(near: free, axis: axis, in: middleArea)
        guideCenter = c
        setZero(s.zero - (c.x - free.x) * axis.x - (c.y - free.y) * axis.y)
        layoutGuide()
    }

    private func setZero(_ zero: CGFloat) {
        let limit = band.bounds.width / 2 - 40
        band.zeroOffset = min(max(zero, -limit), limit)
    }

    /// Three fingers, anywhere, slide the ruler's markings along it.
    @objc private func slidValues(_ g: UIPanGestureRecognizer) {
        guard let v = g.view else { return }
        func slide(by t: CGPoint) {
            guard let zero = valuesStart else { return }
            setZero(zero + t.x * axis.x + t.y * axis.y)
        }
        // Lifted, all or one (the two left would pull the markings along):
        // back to where they were just before.
        func settle() {
            if let t = slideSteadier.settled()?.center { slide(by: t) }
            valuesStart = nil
        }
        switch g.state {
        case .began, .changed:
            if g.state == .began {
                valuesStart = nil
                takeOver()
            }
            guard g.numberOfTouches >= 3, pencilDown?() != true else {
                if valuesStart != nil { settle() }
                return
            }
            if valuesStart == nil {
                valuesStart = band.zeroOffset
                g.setTranslation(.zero, in: v)
                slideSteadier.reset()
            }
            let t = g.translation(in: v)
            slideSteadier.record(center: t, angle: 0)
            slide(by: t)
        case .ended:
            if valuesStart != nil { settle() }
        default:
            valuesStart = nil
        }
    }

    /// Three fingers are down: one or two of them may have begun to move the
    /// ruler, before the last came down.
    private func takeOver() {
        if let u = untouched, CACurrentMediaTime() - u.time < 0.4, [move, twist, slide].contains(where: { isActive($0) }) {
            guideCenter = u.center
            angle = u.angle
            band.zeroOffset = u.zero
            layoutGuide()
        }
        untouched = nil
        twoFingerStart = nil
        twoFingerDipped = false
        steadier.reset()
        dragStart = nil
        infoLabel.isHidden = true
        cancel([move, twist, slide])
    }

    /// A finger held on a curve point picks it, and on a stem's knob frees
    /// that stem from the other; going on to drag moves what it holds.
    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        guard kind == .curve, let v = g.view else { return }
        let p = convert(g.location(in: v), from: v)
        switch g.state {
        case .began:
            guard let part = curvePart(at: toLocal(p)) else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            switch part {
            case .point(let i): pick(i)
            case .knob(let side):
                if let i = picked { curve.loosen(side, at: i) }
                updateShape()
            case .rejoin: return
            }
            beginEdit(at: p)
        case .changed, .ended:
            guard let s = editStart else { return }
            let from = toView(s.finger)
            edit(by: CGPoint(x: p.x - from.x, y: p.y - from.y), done: g.state == .ended)
        default:
            endEdit()
        }
    }

    /// One finger on a stencil's rim sizes it (the circle about its middle;
    /// the square from the side or corner held, the opposite side staying
    /// put); on a curve point, moves the point; on a stem's knob, turns and
    /// stretches the stem. `p`: where the finger came down.
    private func beginEdit(at p: CGPoint) {
        guard let c = guideCenter else { return }
        let q = toLocal(p)
        let w = halfSize.width, h = halfSize.height
        // Which sides the finger holds: those it is within the rim of.
        let grab = Self.rim * 0.5
        let sides = CGPoint(x: abs(q.x) >= w - grab ? (q.x < 0 ? -1 : 1) : 0,
                            y: abs(q.y) >= h - grab ? (q.y < 0 ? -1 : 1) : 0)
        let part = kind == .curve ? curvePart(at: q) : nil
        var anchor = CGPoint.zero
        switch part {
        case .point(let i): anchor = curve.points[i].at
        case .knob(let side): anchor = picked.flatMap { knob(side, at: $0) } ?? .zero
        case .rejoin, nil: break
        }
        editStart = (c, radius, halfSize, q, sides, part, anchor)
    }

    private func endEdit() {
        editStart = nil
        infoLabel.isHidden = true
    }

    /// The finger has gone `t` (view points) from where it came down.
    private func edit(by t: CGPoint, done: Bool) {
        guard let s = editStart else { return }
        let d = localVector(t)
        let largest = max(bounds.width, bounds.height)
        switch kind {
        case .circle:
            let q = CGPoint(x: s.finger.x + d.x, y: s.finger.y + d.y)
            let grow = hypot(q.x, q.y) - hypot(s.finger.x, s.finger.y)
            radius = min(max(s.radius + grow, Self.smallest), largest)
            showInfo(String(format: "⌀ %.2f in", 2 * radius / Self.pointsPerInch))
        case .square:
            let dw = s.sides.x * d.x, dh = s.sides.y * d.y
            let w2 = min(max(2 * s.half.width + dw, 2 * Self.smallest), 2 * largest)
            let h2 = min(max(2 * s.half.height + dh, 2 * Self.smallest), 2 * largest)
            halfSize = CGSize(width: w2 / 2, height: h2 / 2)
            // The opposite side holds still: the middle moves half as far.
            let shift = CGPoint(x: s.sides.x * (w2 - 2 * s.half.width) / 2,
                                y: s.sides.y * (h2 - 2 * s.half.height) / 2)
            guideCenter = CGPoint(x: s.center.x + shift.x * cos(angle) - shift.y * sin(angle),
                                  y: s.center.y + shift.x * sin(angle) + shift.y * cos(angle))
            showInfo(String(format: "%.2f × %.2f in", w2 / Self.pointsPerInch, h2 / Self.pointsPerInch))
        case .curve:
            let to = CGPoint(x: s.anchor.x + d.x, y: s.anchor.y + d.y)
            switch s.part {
            case .point(let i) where i < curve.points.count:
                curve.move(i, to: to)
            case .knob(let side):
                guard let i = picked else { break }
                let p = curve.points[i].at
                let out = CGPoint(x: to.x - p.x, y: to.y - p.y), l = hypot(out.x, out.y)
                // (Over the point itself there is no way to turn it.)
                if l > 4 { curve.turn(side, at: i, angle: atan2(out.y, out.x), length: l - Self.stemLead) }
            default:
                break
            }
        case .ruler:
            break
        }
        updateShape()
        layoutGuide()
        if done { endEdit() }
    }

    private func showInfo(_ text: String) {
        infoLabel.text = text
        infoLabel.isHidden = false
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard let v = g.view, let c = guideCenter else { return }
        switch kind {
        case .ruler:
            // 0 at the middle of the screen, where the ruler crosses it.
            let m = CGPoint(x: bounds.midX - c.x, y: bounds.midY - c.y)
            band.zeroOffset = m.x * axis.x + m.y * axis.y
        case .curve:
            // A point taken away (two always stay).
            let q = toLocal(convert(g.location(in: v), from: v))
            guard canRemovePoint(at: q), case .point(let i) = curvePart(at: q) else { return }
            if picked == i { pick(nil, animated: false) }
            curve.remove(i)
            if let p = picked, p > i { picked = p - 1 }
            updateShape()
        case .circle, .square:
            break
        }
    }

    /// A tap on the curve's band adds a point there, on the curve. While a
    /// point is picked, one on the button at a loose stem's foot puts the
    /// stem back in line, and one elsewhere lets go of the point.
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard kind == .curve, let v = g.view else { return }
        let q = toLocal(convert(g.location(in: v), from: v))
        if let i = picked {
            if case .rejoin(let side) = curvePart(at: q) {
                curve.rejoin(side, at: i)
                updateShape()
            } else {
                pick(nil)
            }
            return
        }
        guard let place = curve.nearest(to: q) else { return }
        curve.insert(at: place)
        updateShape()
    }

    // MARK: Inches

    /// Points on screen to the inch: 163 on an iPad mini, 132 on the other
    /// iPads (their screens have 326 and 264 pixels to the inch, at two
    /// pixels a point).
    static let pointsPerInch: CGFloat = {
        var model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if model.isEmpty {
            var info = utsname()
            uname(&info)
            model = withUnsafeBytes(of: &info.machine) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
        }
        let minis: Set<String> = ["iPad2,5", "iPad2,6", "iPad2,7", "iPad4,4", "iPad4,5", "iPad4,6",
                                  "iPad4,7", "iPad4,8", "iPad4,9", "iPad5,1", "iPad5,2", "iPad11,1",
                                  "iPad11,2", "iPad14,1", "iPad14,2", "iPad16,1", "iPad16,2"]
        return minis.contains(model) ? 163 : 132
    }()
}

/// The guide's gestures' delegate (the guide, a view, can't be: UIView has
/// its own gestureRecognizerShouldBegin).
private final class RulerGestureGate: NSObject, UIGestureRecognizerDelegate {
    weak var ruler: RulerOverlay?
    init(ruler: RulerOverlay) { self.ruler = ruler }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        ruler?.together(g, other) ?? false
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        ruler?.shouldBegin(g) ?? false
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        ruler?.receives(touch, for: g) ?? true
    }
}

/// Where a thing moved by two fingers (a guide, the stamp) stood over the
/// last moments, so that when the fingers lift it can stay where it was
/// just before: fingers leaving the glass roll and slip a little, and
/// that last nudge is not meant.
struct PoseSteadier {
    private var history: [(time: CFTimeInterval, center: CGPoint, angle: CGFloat)] = []
    /// How long before lifting counts as the lift itself.
    static let window: CFTimeInterval = 0.08

    mutating func reset() { history.removeAll() }

    mutating func record(center: CGPoint, angle: CGFloat) {
        let now = CACurrentMediaTime()
        history.append((now, center, angle))
        // Keep the last quarter second, and the pose before it.
        if let old = history.lastIndex(where: { now - $0.time > 0.25 }), old > 0 {
            history.removeFirst(old)
        }
    }

    /// The pose from just before the fingers lifted, when the last moments
    /// moved it only a little (more than that was meant: a flick); nil to
    /// keep it where it is.
    func settled() -> (center: CGPoint, angle: CGFloat)? {
        guard let last = history.last else { return nil }
        let now = CACurrentMediaTime()
        guard let before = history.last(where: { now - $0.time >= Self.window }) else {
            // All of it within the lift: back to where it started.
            guard let first = history.first else { return nil }
            return (first.center, first.angle)
        }
        let moved = hypot(last.center.x - before.center.x, last.center.y - before.center.y)
        let turned = abs(last.angle - before.angle)
        guard moved < 12, turned < 3 * .pi / 180 else { return nil }
        return (before.center, before.angle)
    }
}

// PageGuides.swift
//
// Guides: the sidebar's Guides button shows rulers along the top and left
// of the canvas, counting in the project's units (inches or centimetres),
// and the guides dragged out of them: straight lines across the page,
// kept with the project. Drag out of the top ruler for a guide across
// the page, out of the left one for a guide down it; a new guide dropped
// back on a ruler, or off the page, is not made. Each guide has a marker
// on the ruler it crosses: drag the marker (or the guide itself, with a
// finger or a pointer) to move it, tap the marker to remove it (once
// confirmed). A guide moved off the page stops at its edge. The guides
// hide with the rulers. The Pencil is never taken by a guide: it draws
// through them.
//
// The rulers follow the page as it slides, zooms and turns: each ruler
// counts along whichever of the page's edges runs most nearly along it.

import UIKit

/// A guide: a line down the page (at x = position) or across it (at
/// y = position), in project pixels from the page's left or top edge.
struct PageGuide: Codable, Equatable {
    var vertical: Bool
    var position: Float
}

final class PageRulers: UIView, UIGestureRecognizerDelegate {
    static let thickness: CGFloat = 20

    var guides: [PageGuide] = [] { didSet { if guides != oldValue { setNeedsDisplay() } } }
    /// A guide was made, moved or removed (when the drag ends).
    var onGuidesChanged: (([PageGuide]) -> Void)?
    /// A guide's marker was tapped: the controller asks whether to remove
    /// it (removeGuide(at:), or endAsking() to keep it).
    var onRemoveAsked: ((Int) -> Void)?
    /// Project pixels -> view points, and back; nil before a project is open.
    var toView: ((SIMD2<Float>) -> CGPoint)?
    var toPage: ((CGPoint) -> SIMD2<Float>)?
    /// The page's size in project pixels.
    var pageSize = SIMD2<Float>(1, 1)
    /// Project pixels in an inch, and the units the rulers count in.
    var pixelsPerInch: Float = 300 { didSet { setNeedsDisplay() } }
    var units: PrintUnits = .inches { didSet { setNeedsDisplay() } }
    /// The rulers' corner: the top left of the canvas's area (view points).
    var origin: CGPoint = .zero { didSet { if origin != oldValue { setNeedsDisplay() } } }

    /// The guide being dragged (an index into `guides`), and whether it is
    /// new (made from a ruler).
    private var dragging: Int?
    private var creating = false
    /// Where along the dragged guide the finger is (project pixels across
    /// it): its distances to the nearest edges or guides are shown there.
    private var dragAcross: Float?
    /// The guide whose removal is being asked about.
    private var asking: Int?
    private let valueLabel = UILabel()
    /// On the canvas view: a finger near a guide drags it.
    private let guideDrag = UIPanGestureRecognizer()
    /// On the rulers: a drag makes a guide, or moves one by its marker.
    private let rulerDrag = UIPanGestureRecognizer()
    /// On the rulers: a tap on a marker asks to remove its guide.
    private let markerTap = UITapGestureRecognizer()

    private static let guideColor = UIColor(red: 0.0, green: 0.78, blue: 1.0, alpha: 0.95)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.backgroundColor = UIColor(white: 0.15, alpha: 0.9)
        valueLabel.textAlignment = .center
        valueLabel.layer.cornerRadius = 5
        valueLabel.clipsToBounds = true
        valueLabel.isHidden = true
        addSubview(valueLabel)
        rulerDrag.addTarget(self, action: #selector(rulerDragged(_:)))
        rulerDrag.maximumNumberOfTouches = 1
        addGestureRecognizer(rulerDrag)
        markerTap.addTarget(self, action: #selector(markerTapped(_:)))
        markerTap.delegate = self
        addGestureRecognizer(markerTap)
        guideDrag.addTarget(self, action: #selector(guideDragged(_:)))
        guideDrag.maximumNumberOfTouches = 1
        guideDrag.delegate = self
        // Fingers and pointers only: the Pencil draws through a guide.
        guideDrag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                       NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Puts the finger's guide drag on the canvas view. The canvas's own
    /// slide waits for it to fail (`require(toFail:)` there).
    func install(on view: UIView) -> UIGestureRecognizer {
        view.addGestureRecognizer(guideDrag)
        return guideDrag
    }

    override var isHidden: Bool {
        didSet {
            guideDrag.isEnabled = !isHidden
            if isHidden { valueLabel.isHidden = true; dragging = nil; creating = false }
        }
    }

    // MARK: Layout

    private var topBand: CGRect {
        CGRect(x: origin.x, y: origin.y, width: max(bounds.maxX - origin.x, 0), height: Self.thickness)
    }

    private var leftBand: CGRect {
        CGRect(x: origin.x, y: origin.y, width: Self.thickness, height: max(bounds.maxY - origin.y, 0))
    }

    // Only the rulers take touches; the canvas is drawn on under the rest.
    override func point(inside p: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden else { return false }
        return topBand.contains(p) || leftBand.contains(p)
    }

    func refresh() { setNeedsDisplay() }

    /// Whether a finger at `p` (view points) is the rulers' or a guide's.
    func claims(_ p: CGPoint) -> Bool {
        guard !isHidden else { return false }
        return topBand.contains(p) || leftBand.contains(p) || guide(near: p) != nil
    }

    /// Whether `p` (view points) is on the rulers themselves.
    func isOnRulers(_ p: CGPoint) -> Bool { !isHidden && (topBand.contains(p) || leftBand.contains(p)) }

    // MARK: Geometry

    /// The view's affine map of the page: where project pixel 0 lands and
    /// how far one pixel along x and along y goes (view points).
    private func frameOfPage() -> (o: CGPoint, ex: CGVector, ey: CGVector)? {
        guard let map = toView else { return nil }
        let o = map(SIMD2<Float>(0, 0)), x = map(SIMD2<Float>(1000, 0)), y = map(SIMD2<Float>(0, 1000))
        let ex = CGVector(dx: (x.x - o.x) / 1000, dy: (x.y - o.y) / 1000)
        let ey = CGVector(dx: (y.x - o.x) / 1000, dy: (y.y - o.y) / 1000)
        guard hypot(ex.dx, ex.dy) > 1e-9, hypot(ey.dx, ey.dy) > 1e-9 else { return nil }
        return (o, ex, ey)
    }

    /// Whether the top ruler counts along the page's x (its lines x = v
    /// cross it), else along its y.
    private func topCountsX(_ f: (o: CGPoint, ex: CGVector, ey: CGVector)) -> Bool {
        abs(f.ex.dx) >= abs(f.ey.dx)
    }

    /// Where the page's line {vertical ? x : y} = v crosses the line on
    /// screen `horizontal ? y = c : x = c`: the screen coordinate along it.
    private func crossing(_ v: CGFloat, vertical: Bool, screenHorizontal: Bool, at c: CGFloat,
                          _ f: (o: CGPoint, ex: CGVector, ey: CGVector)) -> CGFloat? {
        // The line: o + v * along + t * across.
        let along = vertical ? f.ex : f.ey, across = vertical ? f.ey : f.ex
        if screenHorizontal {
            guard abs(across.dy) > 1e-9 else { return nil }
            let t = (c - f.o.y - v * along.dy) / across.dy
            return f.o.x + v * along.dx + t * across.dx
        } else {
            guard abs(across.dx) > 1e-9 else { return nil }
            let t = (c - f.o.x - v * along.dx) / across.dx
            return f.o.y + v * along.dy + t * across.dy
        }
    }

    /// The guide's line on screen, far past the view's edges both ways.
    private func line(of g: PageGuide, _ f: (o: CGPoint, ex: CGVector, ey: CGVector)) -> (CGPoint, CGPoint) {
        let v = CGFloat(g.position), far: CGFloat = 1e6
        let along = g.vertical ? f.ex : f.ey, across = g.vertical ? f.ey : f.ex
        let base = CGPoint(x: f.o.x + v * along.dx, y: f.o.y + v * along.dy)
        let a = CGPoint(x: base.x - far * across.dx, y: base.y - far * across.dy)
        let b = CGPoint(x: base.x + far * across.dx, y: base.y + far * across.dy)
        return (a, b)
    }

    private static func distance(_ p: CGPoint, toLine a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        return abs((p.x - a.x) * dy - (p.y - a.y) * dx) / len
    }

    /// The guide nearest `p` within reach (view points), if any.
    private func guide(near p: CGPoint, reach: CGFloat = 12) -> Int? {
        guard let f = frameOfPage() else { return nil }
        var best: (Int, CGFloat)?
        for (i, g) in guides.enumerated() {
            let (a, b) = line(of: g, f)
            let d = Self.distance(p, toLine: a, b)
            if d <= reach, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (i, d) }
        }
        return best?.0
    }

    /// Where guide `g` meets the ruler it crosses: its marker's middle
    /// (view points) and whether that is the top ruler; nil when that part
    /// of the ruler is not on screen. A guide crosses the ruler whose ticks
    /// are lines like it (the top one counts along x, unless the page is
    /// turned a quarter or more).
    private func marker(of g: PageGuide, _ f: (o: CGPoint, ex: CGVector, ey: CGVector)) -> (at: CGPoint, top: Bool)? {
        let v = CGFloat(g.position)
        if g.vertical == topCountsX(f) {
            let band = topBand
            guard let x = crossing(v, vertical: g.vertical, screenHorizontal: true, at: band.midY, f),
                  x >= band.minX + Self.thickness, x <= band.maxX else { return nil }
            return (CGPoint(x: x, y: band.midY), true)
        }
        let band = leftBand
        guard let y = crossing(v, vertical: g.vertical, screenHorizontal: false, at: band.midX, f),
              y >= band.minY + Self.thickness, y <= band.maxY else { return nil }
        return (CGPoint(x: band.midX, y: y), false)
    }

    /// The guide whose marker is under `p` (view points), if any.
    private func markerIndex(at p: CGPoint, reach: CGFloat = 11) -> Int? {
        guard let f = frameOfPage(), topBand.contains(p) || leftBand.contains(p) else { return nil }
        var best: (Int, CGFloat)?
        for (i, g) in guides.enumerated() {
            guard let m = marker(of: g, f) else { continue }
            guard m.top ? topBand.contains(p) : leftBand.contains(p) else { continue }
            let d = m.top ? abs(p.x - m.at.x) : abs(p.y - m.at.y)
            if d <= reach, d < (best?.1 ?? .greatestFiniteMagnitude) { best = (i, d) }
        }
        return best?.0
    }

    /// A marker: a tab across its ruler pointing at the page, along the guide.
    private func markerPath(at m: CGPoint, top: Bool) -> UIBezierPath {
        let half: CGFloat = 5, t = Self.thickness, tip: CGFloat = 5
        let path = UIBezierPath()
        if top {
            let y0 = m.y - t / 2 + 2, y1 = m.y + t / 2
            path.move(to: CGPoint(x: m.x - half, y: y0))
            path.addLine(to: CGPoint(x: m.x + half, y: y0))
            path.addLine(to: CGPoint(x: m.x + half, y: y1 - tip))
            path.addLine(to: CGPoint(x: m.x, y: y1))
            path.addLine(to: CGPoint(x: m.x - half, y: y1 - tip))
        } else {
            let x0 = m.x - t / 2 + 2, x1 = m.x + t / 2
            path.move(to: CGPoint(x: x0, y: m.y - half))
            path.addLine(to: CGPoint(x: x0, y: m.y + half))
            path.addLine(to: CGPoint(x: x1 - tip, y: m.y + half))
            path.addLine(to: CGPoint(x: x1, y: m.y))
            path.addLine(to: CGPoint(x: x1 - tip, y: m.y - half))
        }
        path.close()
        return path
    }

    /// The guide asked about goes.
    func removeGuide(at i: Int) {
        asking = nil
        guard i >= 0, i < guides.count else { setNeedsDisplay(); return }
        guides.remove(at: i)
        setNeedsDisplay()
        onGuidesChanged?(guides)
    }

    /// The guide asked about stays.
    func endAsking() {
        asking = nil
        setNeedsDisplay()
    }

    // MARK: Drawing

    /// Project pixels in one of the rulers' units.
    private var unitPixels: CGFloat { CGFloat(pixelsPerInch / units.perInch) }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let f = frameOfPage() else { return }
        // The guides, under the rulers.
        ctx.setLineWidth(1)
        ctx.setStrokeColor(Self.guideColor.cgColor)
        for (i, g) in guides.enumerated() {
            let (a, b) = line(of: g, f)
            ctx.setLineDash(phase: 0, lengths: i == dragging || i == asking ? [6, 4] : [])
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
        drawSpans(ctx)
        let fill = UIColor(white: 0.2, alpha: 0.94)
        ctx.setFillColor(fill.cgColor)
        ctx.fill(topBand)
        ctx.fill(leftBand)
        let countsX = topCountsX(f)
        drawTicks(ctx, f, band: topBand, screenHorizontal: true, vertical: countsX)
        drawTicks(ctx, f, band: leftBand.insetBy(dx: 0, dy: 0), screenHorizontal: false, vertical: !countsX)
        // Each guide's marker on its ruler (white while held or asked about).
        for (i, g) in guides.enumerated() {
            guard let m = marker(of: g, f) else { continue }
            let path = markerPath(at: m.at, top: m.top)
            (i == dragging || i == asking ? UIColor.white : Self.guideColor).setFill()
            path.fill()
            UIColor(white: 0, alpha: 0.5).setStroke()
            path.lineWidth = 0.75
            path.stroke()
        }
        // The corner square, over both.
        ctx.setFillColor(UIColor(white: 0.16, alpha: 1).cgColor)
        ctx.fill(CGRect(x: origin.x, y: origin.y, width: Self.thickness, height: Self.thickness))
        ctx.setStrokeColor(UIColor(white: 0.45, alpha: 1).cgColor)
        ctx.setLineWidth(0.5)
        ctx.stroke(topBand.insetBy(dx: 0.25, dy: 0.25))
        ctx.stroke(leftBand.insetBy(dx: 0.25, dy: 0.25))
    }

    /// While a guide on the page is dragged: how far it is from the nearest
    /// edge or guide on its axis on each side, as a measured line across
    /// to each at the finger, labelled in the rulers' units.
    private func drawSpans(_ ctx: CGContext) {
        guard let i = dragging, i < guides.count, let across0 = dragAcross, let map = toView else { return }
        let g = guides[i]
        let pos = g.position
        let size = g.vertical ? pageSize.x : pageSize.y
        guard pos >= 0, pos <= size else { return }
        let acrossSize = g.vertical ? pageSize.y : pageSize.x
        let across = min(max(across0, 0), acrossSize)
        let others = guides.enumerated().filter { $0.offset != i && $0.element.vertical == g.vertical }
            .map { $0.element.position }
        let stops = [0, size] + others
        let lower = stops.filter { $0 <= pos }.max()
        let upper = stops.filter { $0 >= pos }.min()
        func point(_ v: Float) -> CGPoint { map(g.vertical ? SIMD2<Float>(v, across) : SIMD2<Float>(across, v)) }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: UIColor.white]
        for n in [lower, upper].compactMap({ $0 }) where abs(n - pos) >= 0.5 {
            let a = point(n), b = point(pos)
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len >= 1 else { continue }
            let d = CGVector(dx: (b.x - a.x) / len, dy: (b.y - a.y) / len)
            let perp = CGVector(dx: -d.dy, dy: d.dx)
            ctx.setStrokeColor(Self.guideColor.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: a)
            ctx.addLine(to: b)
            // End ticks across the line.
            for e in [a, b] {
                ctx.move(to: CGPoint(x: e.x - 5 * perp.dx, y: e.y - 5 * perp.dy))
                ctx.addLine(to: CGPoint(x: e.x + 5 * perp.dx, y: e.y + 5 * perp.dy))
            }
            ctx.strokePath()
            let text = describe(pixels: CGFloat(abs(pos - n))) as NSString
            let ts = text.size(withAttributes: attrs)
            let box = CGSize(width: ts.width + 10, height: ts.height + 4)
            var mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            // Beside a span too short to hold it.
            if len < box.width + 8 {
                let off = box.height / 2 + 8
                mid = CGPoint(x: mid.x + off * perp.dx, y: mid.y + off * perp.dy)
            }
            let r = CGRect(x: mid.x - box.width / 2, y: mid.y - box.height / 2, width: box.width, height: box.height)
            UIColor(white: 0.15, alpha: 0.9).setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 5).fill()
            text.draw(at: CGPoint(x: r.minX + 5, y: r.minY + 2), withAttributes: attrs)
        }
    }

    /// A ruler's ticks: whole units numbered, and as many halves, quarters
    /// and eighths (or millimetres) as there is room for.
    private func drawTicks(_ ctx: CGContext, _ f: (o: CGPoint, ex: CGVector, ey: CGVector), band: CGRect,
                           screenHorizontal: Bool, vertical: Bool) {
        let mid = screenHorizontal ? band.midY : band.midX
        guard let c0 = crossing(0, vertical: vertical, screenHorizontal: screenHorizontal, at: mid, f),
              let c1 = crossing(unitPixels, vertical: vertical, screenHorizontal: screenHorizontal, at: mid, f)
        else { return }
        let perUnit = c1 - c0          // screen points per unit (signed)
        guard abs(perUnit) > 1e-3 else { return }
        // Numbered every `step` units, so labels stay at least 36 pt apart.
        var step: CGFloat = 1
        for s in [1, 2, 5, 10, 20, 50, 100, 200, 500] as [CGFloat] where abs(perUnit) * s >= 36 {
            step = s
            break
        }
        if abs(perUnit) * 500 < 36 { step = 1000 }
        let divisions: [CGFloat] = units == .inches ? [2, 4, 8, 16] : [2, 10]
        var minor: CGFloat = step
        if step == 1 {
            for d in divisions where abs(perUnit) / d >= 6 { minor = 1 / d }
        } else if abs(perUnit) * step / 5 >= 6 {
            minor = step / 5
        }
        let lo = screenHorizontal ? band.minX + Self.thickness : band.minY + Self.thickness
        let hi = screenHorizontal ? band.maxX : band.maxY
        // The units on screen between lo and hi.
        var u0 = (lo - c0) / perUnit, u1 = (hi - c0) / perUnit
        if u0 > u1 { swap(&u0, &u1) }
        let first = (u0 / minor).rounded(.down), last = (u1 / minor).rounded(.up)
        guard last - first < 4000 else { return }
        let tickColor = UIColor(white: 0.78, alpha: 1)
        ctx.setStrokeColor(tickColor.cgColor)
        ctx.setLineWidth(0.75)
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                    .foregroundColor: tickColor]
        var i = first
        while i <= last {
            let u = i * minor
            let s = c0 + u * perUnit
            if s >= lo - 0.5 && s <= hi + 0.5 {
                let whole = abs(u / step - (u / step).rounded()) < 1e-4
                let half = !whole && abs(u * 2 - (u * 2).rounded()) < 1e-4
                let len: CGFloat = whole ? Self.thickness : half ? Self.thickness * 0.5 : Self.thickness * 0.3
                if screenHorizontal {
                    ctx.move(to: CGPoint(x: s, y: band.maxY))
                    ctx.addLine(to: CGPoint(x: s, y: band.maxY - len))
                } else {
                    ctx.move(to: CGPoint(x: band.maxX, y: s))
                    ctx.addLine(to: CGPoint(x: band.maxX - len, y: s))
                }
                ctx.strokePath()
                if whole {
                    let text = Self.format(u) as NSString
                    if screenHorizontal {
                        text.draw(at: CGPoint(x: s + 2, y: band.minY + 1), withAttributes: attrs)
                    } else {
                        // Down the left ruler, turned to read from below.
                        ctx.saveGState()
                        ctx.translateBy(x: band.minX + 1, y: s - 2)
                        ctx.rotate(by: -.pi / 2)
                        text.draw(at: .zero, withAttributes: attrs)
                        ctx.restoreGState()
                    }
                }
            }
            i += 1
        }
    }

    private static func format(_ u: CGFloat) -> String {
        let r = u.rounded()
        return abs(u - r) < 1e-4 ? String(Int(r)) : String(format: "%.1f", u)
    }

    /// "3.25 in", "8.2 cm": a guide's place.
    private func describe(_ g: PageGuide) -> String { describe(pixels: CGFloat(g.position)) }

    /// A length of `pixels` project pixels in the rulers' units.
    private func describe(pixels: CGFloat) -> String {
        let u = pixels / unitPixels
        return String(format: units == .inches ? "%.3g in" : "%.3g cm", u)
    }

    // MARK: Dragging

    // UIView's own (for the rulers' drag) and, as their delegate, the
    // canvas's guide drag, which begins only on a guide, and the tap,
    // only on a marker.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === markerTap { return !isHidden && dragging == nil && markerIndex(at: markerTap.location(in: self)) != nil }
        guard g === guideDrag else { return super.gestureRecognizerShouldBegin(g) }
        guard !isHidden else { return false }
        let t = guideDrag.translation(in: self)
        let p = guideDrag.location(in: self)
        return guide(near: CGPoint(x: p.x - t.x, y: p.y - t.y)) != nil
    }

    /// From a ruler: a guide's marker moves it; anywhere else on the
    /// ruler, a new guide, parallel to that ruler.
    @objc private func rulerDragged(_ g: UIPanGestureRecognizer) {
        guard let f = frameOfPage() else { return }
        let p = g.location(in: self)
        if g.state == .began {
            let t = g.translation(in: self)
            let start = CGPoint(x: p.x - t.x, y: p.y - t.y)
            if let i = markerIndex(at: start) {
                dragging = i
                creating = false
                follow(g, at: p)
                return
            }
            let countsX = topCountsX(f)
            // The top ruler's guides run along it: the page's lines that
            // cross the left ruler; and the other way round.
            let fromTop = topBand.contains(start) && !leftBand.contains(start)
                || (topBand.contains(start) && leftBand.contains(start) && abs(t.y) >= abs(t.x))
            let vertical = fromTop ? !countsX : countsX
            guides.append(PageGuide(vertical: vertical, position: 0))
            dragging = guides.count - 1
            creating = true
        }
        follow(g, at: p)
    }

    /// A tap on a marker: ask whether its guide goes.
    @objc private func markerTapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let i = markerIndex(at: g.location(in: self)) else { return }
        asking = i
        setNeedsDisplay()
        onRemoveAsked?(i)
    }

    /// A finger on a guide: it moves.
    @objc private func guideDragged(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: self)
        if g.state == .began {
            let t = g.translation(in: self)
            dragging = guide(near: CGPoint(x: p.x - t.x, y: p.y - t.y))
            creating = false
        }
        follow(g, at: p)
    }

    private func follow(_ g: UIPanGestureRecognizer, at p: CGPoint) {
        guard let i = dragging, i < guides.count, let toPage = toPage else { return }
        switch g.state {
        case .began, .changed:
            let q = toPage(p)
            guides[i].position = guides[i].vertical ? q.x : q.y
            dragAcross = guides[i].vertical ? q.y : q.x
            valueLabel.text = describe(guides[i])
            valueLabel.sizeToFit()
            // Beside the finger, but below the top ruler, not over it.
            let y = max(p.y - 30, origin.y + Self.thickness + 6)
            valueLabel.frame = CGRect(x: p.x + 14, y: y, width: valueLabel.bounds.width + 12, height: 20)
            valueLabel.isHidden = false
            setNeedsDisplay()
        default:
            dragging = nil
            dragAcross = nil
            valueLabel.isHidden = true
            let size = guides[i].vertical ? pageSize.x : pageSize.y
            if creating {
                // A new guide dropped back on a ruler, or off the page, is
                // not made.
                if topBand.contains(p) || leftBand.contains(p) || guides[i].position < 0 || guides[i].position > size {
                    guides.remove(at: i)
                }
            } else {
                // One moved stays on the page (only its marker's tap removes it).
                guides[i].position = min(max(guides[i].position, 0), size)
            }
            creating = false
            setNeedsDisplay()
            onGuidesChanged?(guides)
        }
    }
}

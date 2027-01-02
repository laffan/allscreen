// GuideGeometry.swift
//
// The guides' geometry that needs no screen: the curve through its points,
// with the two stems that shape it at each (GuideCurve), and where the
// ruler's middle goes as a finger drags it (RulerStrip). Guides.swift
// draws and drags them; harness/guide_test checks them on any computer.

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The guide's curve: points joined by cubic Béziers. Each point has a stem
/// toward the point before it and one toward the point after (the first and
/// last have only the one), ending at the Bézier's control points. Until
/// its stems are turned by hand a point has none of its own: they follow
/// the points around it, and the curve is then a centripetal Catmull–Rom
/// spline (it passes through each point and never loops between them).
struct GuideCurve {
    /// Which of a point's stems: toward the point before it, or after.
    enum Side: CaseIterable {
        case back, ahead
        var other: Side { self == .back ? .ahead : .back }
    }

    struct Stem {
        /// Which way it runs from its point, in radians.
        var angle: CGFloat
        var length: CGFloat
        /// Turned apart from the point's other stem: how long it was when
        /// it came loose (nil while the two turn together).
        var freed: CGFloat?

        init(angle: CGFloat, length: CGFloat) {
            self.angle = angle
            self.length = length
        }

        init(_ v: CGPoint) { self.init(angle: atan2(v.y, v.x), length: hypot(v.x, v.y)) }

        var end: CGPoint { CGPoint(x: cos(angle) * length, y: sin(angle) * length) }

        mutating func scale(by k: CGFloat) {
            length *= k
            freed = freed.map { $0 * k }
        }
    }

    struct Point {
        var at: CGPoint
        /// Nil: they follow the points around.
        var back: Stem?
        var ahead: Stem?

        init(_ at: CGPoint) { self.at = at }

        subscript(side: Side) -> Stem? {
            get { side == .back ? back : ahead }
            set { if side == .back { back = newValue } else { ahead = newValue } }
        }
    }

    /// The nearest place on the curve to somewhere.
    struct Place {
        var point: CGPoint
        /// The curve's normal there.
        var normal: CGPoint
        /// The step of `line` it lies on, and how far along the step.
        var step: Int
        var along: CGFloat
        /// How far off the curve the somewhere is: + toward the normal.
        var offset: CGFloat
        var distance: CGFloat
        /// It is the tip of a corner.
        var atCorner: Bool
    }

    private(set) var points: [Point]
    /// The curve as a line of short steps.
    private(set) var line: [CGPoint] = []
    /// For each place on `line`: the pair of points it lies between (by the
    /// first), and how far along that Bézier.
    private var marks: [(span: Int, t: CGFloat)] = []
    /// The places on `line` where the curve turns a corner.
    private var corners: Set<Int> = []

    init(_ at: [CGPoint]) {
        points = at.map { Point($0) }
        rebuild()
    }

    // MARK: Stems

    /// The first point has nothing before it, the last nothing after.
    func has(_ side: Side, at i: Int) -> Bool {
        side == .back ? i > 0 : i < points.count - 1
    }

    /// A point's stem, set by hand or not.
    func stem(_ side: Side, at i: Int) -> Stem? {
        guard has(side, at: i) else { return nil }
        return points[i][side] ?? automatic(side, at: i)
    }

    /// Does this stem turn apart from the point's other one?
    func isLoose(_ side: Side, at i: Int) -> Bool {
        has(side, at: i) && has(side.other, at: i) && points[i][side]?.freed != nil
    }

    /// The stem of a centripetal Catmull–Rom spline, as a Bézier's control.
    private func automatic(_ side: Side, at i: Int) -> Stem {
        let p = points[i].at
        // Past the ends, the point beside the end mirrored.
        let prev = i > 0 ? points[i - 1].at : CGPoint(x: 2 * p.x - points[i + 1].at.x, y: 2 * p.y - points[i + 1].at.y)
        let next = i < points.count - 1 ? points[i + 1].at : CGPoint(x: 2 * p.x - prev.x, y: 2 * p.y - prev.y)
        // The spline's knots are apart by the square roots of the distances.
        let a = max(sqrt(hypot(p.x - prev.x, p.y - prev.y)), 1e-3)
        let b = max(sqrt(hypot(next.x - p.x, next.y - p.y)), 1e-3)
        let t = CGPoint(x: a * a * (next.x - p.x) + b * b * (p.x - prev.x),
                        y: a * a * (next.y - p.y) + b * b * (p.y - prev.y))
        let k = side == .ahead ? 1 / (3 * a * (a + b)) : -1 / (3 * b * (a + b))
        return Stem(CGPoint(x: t.x * k, y: t.y * k))
    }

    /// The point's stems become its own, as they stand.
    private mutating func keepStems(at i: Int) {
        for side in Side.allCases where points[i][side] == nil { points[i][side] = stem(side, at: i) }
    }

    /// Turns and lengthens a stem. The point's other one turns with it, in
    /// line with it and as long as it was, unless either has come loose.
    mutating func turn(_ side: Side, at i: Int, angle: CGFloat, length: CGFloat) {
        guard has(side, at: i) else { return }
        keepStems(at: i)
        points[i][side]?.angle = angle
        points[i][side]?.length = max(length, 0)
        if has(side.other, at: i), !isLoose(side, at: i), !isLoose(side.other, at: i) {
            points[i][side.other]?.angle = angle + .pi
        }
        rebuild()
    }

    /// From now on this stem turns by itself.
    mutating func loosen(_ side: Side, at i: Int) {
        guard has(side, at: i), has(side.other, at: i), !isLoose(side, at: i) else { return }
        keepStems(at: i)
        let length = points[i][side]?.length
        points[i][side]?.freed = length
    }

    /// A loose stem goes back in line with the other, as long as it was when
    /// it came loose, and the two turn together again.
    mutating func rejoin(_ side: Side, at i: Int) {
        guard isLoose(side, at: i), let length = points[i][side]?.freed, let other = stem(side.other, at: i) else { return }
        points[i][side] = Stem(angle: other.angle + .pi, length: length)
        points[i][side.other]?.freed = nil
        rebuild()
    }

    // MARK: Points

    mutating func move(_ i: Int, to p: CGPoint) {
        points[i].at = p
        rebuild()
    }

    mutating func remove(_ i: Int) {
        guard points.count > 2 else { return }
        points.remove(at: i)
        rebuild()
    }

    /// A new point on the curve; returns which it is. Beside a stem set by
    /// hand, the curve keeps its shape.
    @discardableResult
    mutating func insert(at place: Place) -> Int? {
        guard place.step < marks.count - 1 else { return nil }
        let m = marks[place.step], n = marks[place.step + 1]
        let i = m.span
        let t = m.t + ((n.span == i ? n.t : 1) - m.t) * place.along
        var new = Point(place.point)
        if points[i].ahead != nil || points[i + 1].back != nil {
            let (p0, p1, p2, p3) = controls(i)
            func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            let a = mix(p0, p1), b = mix(p1, p2), c = mix(p2, p3)
            let d = mix(a, b), e = mix(b, c)
            new.at = mix(d, e)
            new.back = Stem(CGPoint(x: d.x - new.at.x, y: d.y - new.at.y))
            new.ahead = Stem(CGPoint(x: e.x - new.at.x, y: e.y - new.at.y))
            points[i].ahead?.scale(by: t)
            points[i + 1].back?.scale(by: 1 - t)
        }
        points.insert(new, at: i + 1)
        rebuild()
        return i + 1
    }

    // MARK: The line

    /// The Bézier between a point and the next.
    private func controls(_ i: Int) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
        let p = points[i].at, q = points[i + 1].at
        let a = stem(.ahead, at: i)?.end ?? .zero, b = stem(.back, at: i + 1)?.end ?? .zero
        return (p, CGPoint(x: p.x + a.x, y: p.y + a.y), CGPoint(x: q.x + b.x, y: q.y + b.y), q)
    }

    private mutating func rebuild() {
        line.removeAll()
        marks.removeAll()
        corners.removeAll()
        guard points.count >= 2 else { return }
        var joins: [Int] = []
        for i in 0..<(points.count - 1) {
            let (p0, p1, p2, p3) = controls(i)
            let chord = hypot(p3.x - p0.x, p3.y - p0.y)
            let round = hypot(p1.x - p0.x, p1.y - p0.y) + hypot(p2.x - p1.x, p2.y - p1.y) + hypot(p3.x - p2.x, p3.y - p2.y)
            let steps = min(max(8, Int((chord + round) / 12)), 600)
            if i > 0 { joins.append(line.count) }
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps), u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                line.append(CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                                    y: a * p0.y + b * p1.y + c * p2.y + d * p3.y))
                marks.append((i, t))
            }
        }
        line.append(points[points.count - 1].at)
        marks.append((points.count - 2, 1))
        for j in joins {
            let a = direction(j - 1), b = direction(j)
            if abs(atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)) > 0.2 { corners.insert(j) }
        }
    }

    /// Which way a step of the line runs.
    private func direction(_ j: Int) -> CGPoint { Self.unit(from: line[max(j, 0)], to: line[min(j + 1, line.count - 1)]) }

    private static func unit(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let l = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
        return CGPoint(x: (b.x - a.x) / l, y: (b.y - a.y) / l)
    }

    /// The nearest place on the curve to `q`. `near`: search only the steps
    /// about this one.
    func nearest(to q: CGPoint, near: Int? = nil) -> Place? {
        guard line.count >= 2 else { return nil }
        let last = line.count - 2
        let range = near.map { max(0, $0 - 24)...min(last, $0 + 24) } ?? 0...last
        var best: (d: CGFloat, j: Int, t: CGFloat) = (.greatestFiniteMagnitude, 0, 0)
        for j in range {
            let a = line[j], b = line[j + 1]
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let len2 = max(ab.x * ab.x + ab.y * ab.y, 1e-6)
            let t = min(max(((q.x - a.x) * ab.x + (q.y - a.y) * ab.y) / len2, 0), 1)
            let d = hypot(q.x - a.x - ab.x * t, q.y - a.y - ab.y * t)
            if d < best.d { best = (d, j, t) }
        }
        let j = best.j, t = best.t
        let corner = t <= 0 && corners.contains(j) ? j : t >= 1 && corners.contains(j + 1) ? j + 1 : nil
        // The way the curve runs at the two ends of the step, blended along
        // it, so the edges run smoothly (but not round a corner: up to its
        // tip the edges are straight, and at the tip it is halfway).
        func run(_ i: Int) -> CGPoint {
            if corners.contains(i) { return direction(j) }
            return Self.unit(from: line[max(i - 1, 0)], to: line[min(i + 1, line.count - 1)])
        }
        let ta = corner.map { direction($0 - 1) } ?? run(j), tb = corner.map { direction($0) } ?? run(j + 1)
        let w = corner == nil ? t : 0.5
        var tn = CGPoint(x: ta.x + (tb.x - ta.x) * w, y: ta.y + (tb.y - ta.y) * w)
        let l = hypot(tn.x, tn.y)
        tn = l > 1e-3 ? CGPoint(x: tn.x / l, y: tn.y / l) : ta
        let n = CGPoint(x: -tn.y, y: tn.x)
        let a = line[j], b = line[j + 1]
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        return Place(point: p, normal: n, step: j, along: t, offset: (q.x - p.x) * n.x + (q.y - p.y) * n.y,
                     distance: best.d, atCorner: corner != nil)
    }

    /// Where `q` goes along the edge `half` to one side of the curve (`side`
    /// 1 toward its normal, -1 the other way), and the step it is beside.
    /// `near` as in `nearest`.
    func edge(from q: CGPoint, side: CGFloat, half: CGFloat, near: Int) -> (point: CGPoint, step: Int)? {
        guard let e = nearest(to: q, near: near) else { return nil }
        var way = CGPoint(x: e.normal.x * side, y: e.normal.y * side)
        // Round the outside of a corner.
        if e.atCorner, e.offset * side > 0, e.distance > 0.01 {
            way = CGPoint(x: (q.x - e.point.x) / e.distance, y: (q.y - e.point.y) / e.distance)
        }
        var r = CGPoint(x: e.point.x + way.x * half, y: e.point.y + way.y * half)
        // In the crook of a corner the edges cross: out of the band, to
        // where they meet.
        for _ in 0..<12 {
            guard let n = nearest(to: r, near: e.step), n.distance < half - 0.5, n.distance > 0.01 else { break }
            r = CGPoint(x: n.point.x + (r.x - n.point.x) / n.distance * half,
                        y: n.point.y + (r.y - n.point.y) / n.distance * half)
        }
        return (r, e.step)
    }
}

/// The ruler's strip, which runs on past the screen both ways.
enum RulerStrip {
    /// A finger has carried the ruler's middle to `free`, perhaps off the
    /// screen: where on the same strip (running along `axis`) to keep the
    /// middle, inside `area`. When the strip misses `area` altogether it is
    /// held at the nearest corner.
    static func middle(near free: CGPoint, axis: CGPoint, in area: CGRect) -> CGPoint {
        // How far along the strip it crosses into the area, and out.
        var from = -CGFloat.greatestFiniteMagnitude, to = CGFloat.greatestFiniteMagnitude
        for (p, u, lo, hi) in [(free.x, axis.x, area.minX, area.maxX), (free.y, axis.y, area.minY, area.maxY)] {
            if abs(u) < 1e-6 {
                if p < lo || p > hi { from = .greatestFiniteMagnitude }
            } else {
                from = max(from, min((lo - p) / u, (hi - p) / u))
                to = min(to, max((lo - p) / u, (hi - p) / u))
            }
        }
        if from <= to {
            let s = min(max(0, from), to)
            return CGPoint(x: free.x + axis.x * s, y: free.y + axis.y * s)
        }
        func off(_ c: CGPoint) -> CGFloat { abs((c.y - free.y) * axis.x - (c.x - free.x) * axis.y) }
        let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                       CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
        let nearest = corners.map(off).min() ?? 0
        // (A level or upright strip is as near to a whole edge: there, the
        // place beside `free`.)
        let beside = CGPoint(x: min(max(free.x, area.minX), area.maxX), y: min(max(free.y, area.minY), area.maxY))
        return off(beside) < nearest + 0.01 ? beside : corners.min { off($0) < off($1) } ?? beside
    }
}

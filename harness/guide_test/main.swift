// Checks the guides' geometry (GuideGeometry.swift): the curve untouched is
// the centripetal Catmull–Rom spline through its points, its stems turn
// together or apart and go back in line, a point added beside them keeps
// the curve's shape, strokes keep to the band's edges round corners too, and
// the ruler's middle stays on screen without the strip moving.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    if !ok { failures += 1; print("FAIL " + what) }
}
func apart(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

// A fixed sequence, so a failure comes back.
var seed: UInt64 = 7
func random(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return lo + (hi - lo) * CGFloat(seed >> 33) / CGFloat(UInt64(1) << 31)
}

/// The spline by its definition (Barry and Goldman's pyramid).
func centripetal(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
    func knot(_ ti: CGFloat, _ a: CGPoint, _ b: CGPoint) -> CGFloat { ti + max(sqrt(apart(a, b)), 1e-3) }
    func mix(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat, _ u: CGFloat) -> CGPoint {
        let w = (u - ta) / (tb - ta)
        return CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
    }
    let t1 = knot(0, p0, p1), t2 = knot(t1, p1, p2), t3 = knot(t2, p2, p3)
    let u = t1 + (t2 - t1) * t
    let a1 = mix(p0, p1, 0, t1, u), a2 = mix(p1, p2, t1, t2, u), a3 = mix(p2, p3, t2, t3, u)
    return mix(mix(a1, a2, 0, t2, u), mix(a2, a3, t1, t3, u), t1, t2, u)
}

/// How far a place is off a curve.
func off(_ p: CGPoint, _ c: GuideCurve) -> CGFloat { c.nearest(to: p)?.distance ?? .infinity }

// 1. Untouched, the curve is the spline.
for round in 0..<200 {
    let n = 2 + round % 5
    let pts = (0..<n).map { _ in CGPoint(x: random(-400, 400), y: random(-300, 300)) }
    let c = GuideCurve(pts)
    func at(_ i: Int) -> CGPoint {
        if i < 0 { return CGPoint(x: 2 * pts[0].x - pts[1].x, y: 2 * pts[0].y - pts[1].y) }
        if i >= n { return CGPoint(x: 2 * pts[n - 1].x - pts[n - 2].x, y: 2 * pts[n - 1].y - pts[n - 2].y) }
        return pts[i]
    }
    var worst: CGFloat = 0
    for i in 0..<(n - 1) {
        for s in 0...20 {
            worst = max(worst, off(centripetal(at(i - 1), at(i), at(i + 1), at(i + 2), CGFloat(s) / 20), c))
        }
    }
    // (The line cuts inside the curve a little between its steps.)
    check(worst < 1, "spline \(round): \(worst) off")
    for p in pts { check(off(p, c) < 0.01, "spline \(round) misses a point") }
}

// 2. Stems: together, apart, back in line.
let three = [CGPoint(x: -180, y: 40), CGPoint(x: -10, y: -60), CGPoint(x: 170, y: 40)]
do {
    var c = GuideCurve(three)
    check(!c.has(.back, at: 0) && c.has(.ahead, at: 0) && c.has(.back, at: 2) && !c.has(.ahead, at: 2), "ends have one stem")
    let b0 = c.stem(.back, at: 1)!, a0 = c.stem(.ahead, at: 1)!
    func inLine(_ c: GuideCurve, _ i: Int) -> Bool {
        let b = c.stem(.back, at: i)!.angle, a = c.stem(.ahead, at: i)!.angle
        return cos(b - a) < -0.99999
    }
    check(inLine(c, 1), "untouched stems are in line")
    c.turn(.ahead, at: 1, angle: 1, length: 90)
    check(inLine(c, 1) && abs(c.stem(.back, at: 1)!.length - b0.length) < 1e-9 && c.stem(.ahead, at: 1)!.length == 90,
          "the two turn together, each its own length")
    check(!c.isLoose(.ahead, at: 1) && !c.isLoose(.back, at: 1), "not loose")
    c.loosen(.back, at: 1)
    c.turn(.back, at: 1, angle: -2, length: 30)
    check(c.stem(.ahead, at: 1)!.angle == 1 && c.stem(.back, at: 1)!.angle == -2, "a loose stem turns alone")
    c.turn(.ahead, at: 1, angle: 0.5, length: 70)
    check(c.stem(.back, at: 1)!.angle == -2 && c.stem(.back, at: 1)!.length == 30, "and holds still for the other")
    check(c.isLoose(.back, at: 1) && !c.isLoose(.ahead, at: 1), "one is loose")
    c.rejoin(.back, at: 1)
    check(inLine(c, 1) && abs(c.stem(.back, at: 1)!.length - b0.length) < 1e-9 && c.stem(.ahead, at: 1)!.angle == 0.5,
          "back in line, as long as it was")
    check(!c.isLoose(.back, at: 1) && !c.isLoose(.ahead, at: 1), "rejoined")
    c.loosen(.ahead, at: 0)
    check(!c.isLoose(.ahead, at: 0), "an end's only stem has nothing to come loose from")
    _ = a0
    // Stems go with their point, and stay as the points around move.
    let kept = c.stem(.ahead, at: 1)!
    c.move(1, to: CGPoint(x: 30, y: 10))
    c.move(0, to: CGPoint(x: -300, y: -90))
    check(c.stem(.ahead, at: 1)!.angle == kept.angle && c.stem(.ahead, at: 1)!.length == kept.length, "stems are kept")
    // Down to two points, and no further.
    c.remove(0)
    check(c.points.count == 2 && !c.has(.back, at: 0), "a point taken away")
    c.remove(0)
    check(c.points.count == 2, "two always stay")
}

// 3. A point added beside stems set by hand keeps the shape.
for round in 0..<60 {
    var c = GuideCurve(three)
    c.turn(.ahead, at: 1, angle: random(-3, 3), length: random(0, 200))
    c.loosen(.back, at: 1)
    c.turn(.back, at: 1, angle: random(-3, 3), length: random(0, 200))
    // (So that no stem is left to follow the points around it.)
    c.turn(.ahead, at: 0, angle: random(-3, 3), length: 80)
    c.turn(.back, at: 2, angle: random(-3, 3), length: 80)
    let before = c
    let step = Int(random(0, CGFloat(c.line.count - 1)))
    let a = c.line[step], b = c.line[step + 1]
    guard let place = c.nearest(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)) else { check(false, "no place"); continue }
    let i = c.insert(at: place)
    check(i == 1 || i == 2, "inserted between")
    check(c.points.count == 4, "one more point")
    let worst = max(before.line.map { off($0, c) }.max() ?? 0, c.line.map { off($0, before) }.max() ?? 0)
    check(worst < 1, "insert \(round): shape moved \(worst)")
}

// 4. Strokes along the band's edges.
let half: CGFloat = 24
func trace(_ c: GuideCurve, side: CGFloat, wobble: CGFloat, _ name: String, jump: CGFloat = 12) {
    // A hand following the edge, `wobble` points either side of it.
    var step = 0, last: CGPoint?, worstOff: CGFloat = 0, worstJump: CGFloat = 0
    for j in 0..<(c.line.count - 1) {
        for k in 0..<4 {
            let a = c.line[j], b = c.line[j + 1], w = CGFloat(k) / 4
            let l = max(apart(a, b), 1e-6)
            let n = CGPoint(x: -(b.y - a.y) / l, y: (b.x - a.x) / l)
            let d = half + wobble * sin(CGFloat(j) * 0.7)
            let q = CGPoint(x: a.x + (b.x - a.x) * w + n.x * d * side, y: a.y + (b.y - a.y) * w + n.y * d * side)
            guard let e = c.edge(from: q, side: side, half: half, near: step) else { check(false, name); return }
            step = e.step
            worstOff = max(worstOff, abs(off(e.point, c) - half))
            if let p = last { worstJump = max(worstJump, apart(p, e.point)) }
            last = e.point
        }
    }
    check(worstOff < 1, "\(name): \(worstOff) off the edge")
    check(worstJump < jump, "\(name): jumps \(worstJump)")
}
do {
    let c = GuideCurve(three)
    for side in [CGFloat(1), -1] { trace(c, side: side, wobble: 6, "smooth, side \(side)") }
    // A right angle: two straight lines.
    var v = GuideCurve([CGPoint(x: -200, y: 0), .zero, CGPoint(x: 0, y: 200)])
    v.loosen(.back, at: 1)
    v.turn(.back, at: 1, angle: .pi, length: 60)
    v.turn(.ahead, at: 1, angle: .pi / 2, length: 60)
    v.turn(.ahead, at: 0, angle: 0, length: 60)
    v.turn(.back, at: 2, angle: -.pi / 2, length: 60)
    // Inside, the edges meet at (-24, 24); a hand straying into the band
    // there keeps to where they meet.
    for q in [CGPoint(x: -24, y: 24), CGPoint(x: -10, y: 12), CGPoint(x: -14, y: 10)] {
        let near = v.nearest(to: q)!.step
        let side: CGFloat = v.nearest(to: CGPoint(x: -24, y: 24))!.offset > 0 ? 1 : -1
        let e = v.edge(from: q, side: side, half: half, near: near)!
        check(apart(e.point, CGPoint(x: -24, y: 24)) < 1.5 || abs(off(e.point, v) - half) < 0.6, "crook from \(q): \(e.point)")
    }
    // Outside, round the tip: an arc.
    let outside: CGFloat = v.nearest(to: CGPoint(x: 20, y: -20))!.offset > 0 ? 1 : -1
    for i in 0...9 {
        let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / 18
        let q = CGPoint(x: 40 * cos(a), y: 40 * sin(a))
        let e = v.edge(from: q, side: outside, half: half, near: v.nearest(to: q)!.step)!
        check(apart(e.point, CGPoint(x: 24 * cos(a), y: 24 * sin(a))) < 0.5, "round the tip at \(i): \(e.point)")
    }
}

// 5. The ruler's middle.
let area = CGRect(x: 20, y: 20, width: 1154, height: 794)
for round in 0..<500 {
    let a = random(-3.2, 3.2), axis = CGPoint(x: cos(a), y: sin(a))
    let free = CGPoint(x: random(-900, 2100), y: random(-700, 1500))
    let c = RulerStrip.middle(near: free, axis: axis, in: area)
    check(area.insetBy(dx: -0.01, dy: -0.01).contains(c), "middle \(round) off screen: \(c)")
    func across(_ p: CGPoint) -> CGFloat { (p.y - free.y) * axis.x - (p.x - free.x) * axis.y }
    // Does the strip's line cross the area?
    let sides = [CGPoint(x: 20, y: 20), CGPoint(x: 1174, y: 20), CGPoint(x: 20, y: 814), CGPoint(x: 1174, y: 814)].map(across)
    if sides.min()! < 0 && sides.max()! > 0 {
        check(abs(across(c)) < 0.01, "middle \(round): the strip moved \(across(c))")
    }
    if area.contains(free) { check(apart(c, free) < 0.01, "middle \(round) moved on screen") }
    // A little further on, it is a little further on (across the strip).
    let more = CGPoint(x: free.x + 1, y: free.y - 1)
    let d = RulerStrip.middle(near: more, axis: axis, in: area)
    check(abs((d.y - c.y) * axis.x - (d.x - c.x) * axis.y) < 1.5, "middle \(round): the strip jumps")
}
check(apart(RulerStrip.middle(near: CGPoint(x: 400, y: -90), axis: CGPoint(x: 1, y: 0), in: area), CGPoint(x: 400, y: 20)) < 0.01, "a level strip held at the top")

print(failures == 0 ? "guide_test: all passed" : "guide_test: \(failures) failed")
exit(failures == 0 ? 0 : 1)

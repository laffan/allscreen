// PatternRepeat.swift
//
// Floodfill's pattern layers: what is drawn in a tile repeats across the
// whole canvas. The composite shows each pixel from the tile
// (carnet::patternSource in CarnetCore.h), so the canvas outside it holds
// no marks of its own. A stroke made anywhere on the pattern is drawn
// into the tile (and across the tile's edges, where it crosses them), so
// drawing on any copy draws on all of them and the copies meet without a
// seam. Pure Swift (no UIKit / Metal): the harness's strokegen builds it.

import Foundation

public struct PatternRepeat: Equatable {
    public enum Mode: Int, CaseIterable {
        /// Copies side by side, in rows and columns (CARNET_REPEAT_GRID).
        case grid = 0
        /// Each row offset by half a tile, as bricks are laid.
        case brick = 1
        /// Each column offset by half a tile (a half drop).
        case drop = 2
        /// Each copy the mirror image of its neighbours.
        case mirror = 3
        /// Copies turned about the page's middle, `count` of them.
        case radial = 4

        public var title: String {
            switch self {
            case .grid: return "Grid"
            case .brick: return "Brick"
            case .drop: return "Half Drop"
            case .mirror: return "Mirror"
            case .radial: return "Radial"
            }
        }
    }

    public var mode: Mode
    /// The tile where the document's history starts, in reference pixels
    /// (x, y, width, height). The move tool slides it with the marks: see
    /// StrokeDocument.patternShift.
    public var tile: SIMD4<Float>
    /// Radial: how many copies go round.
    public var count: Int

    public static let counts = 2...24
    /// The smallest tile side, in canvas pixels.
    public static let minSide: Float = 16

    public init(mode: Mode = .grid, tile: SIMD4<Float>, count: Int = 6) {
        self.mode = mode
        self.tile = tile
        self.count = min(max(count, Self.counts.lowerBound), Self.counts.upperBound)
    }

    /// A first tile for a page of `size` reference pixels: a square a
    /// quarter of the page's shorter side, in the middle (above it for a
    /// radial pattern, so the copies go round the middle).
    public static func starting(size: SIMD2<Float>) -> PatternRepeat {
        let side = (min(size.x, size.y) * 0.25).rounded()
        let x = ((size.x - side) * 0.5).rounded(), y = ((size.y - side) * 0.5).rounded()
        return PatternRepeat(mode: .grid, tile: SIMD4(x, y, side, side))
    }
}

/// A 2 x 2 linear map: a turn, a mirror or neither.
public struct PatternLinear: Equatable {
    public var a: Float, b: Float, c: Float, d: Float   // [a b; c d]
    public static let identity = PatternLinear(a: 1, b: 0, c: 0, d: 1)
    public static func turn(_ angle: Float) -> PatternLinear {
        let co = cos(angle), si = sin(angle)
        return PatternLinear(a: co, b: -si, c: si, d: co)
    }
    public func apply(_ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(a * v.x + b * v.y, c * v.x + d * v.y)
    }
    public var isIdentity: Bool { self == .identity }
    /// Mirrors (rather than turns).
    public var flips: Bool { a * d - b * c < 0 }
}

/// One image of a mark: p goes to linear(p) + offset.
public struct PatternImage {
    public var linear: PatternLinear
    public var offset: SIMD2<Float>
    public func apply(_ p: SIMD2<Float>) -> SIMD2<Float> { linear.apply(p) + offset }
}

/// A pattern in canvas pixels, as the composite reads it
/// (CarnetUniforms.patternRect, patternParams).
public struct PatternTiling: Equatable {
    public var mode: PatternRepeat.Mode
    /// The tile, in whole canvas pixels.
    public var x0: Float, y0: Float, w: Float, h: Float
    public var count: Int
    /// Radial: the middle the copies turn about.
    public var centre: SIMD2<Float>

    /// `pattern` on a canvas `scale` canvas pixels to the reference pixel,
    /// slid by `shift` reference pixels (the moves since the history began).
    public init(_ pattern: PatternRepeat, scale: Float, shift: SIMD2<Float>, canvas: SIMD2<Float>) {
        mode = pattern.mode
        let t = pattern.tile * scale
        x0 = (t.x + shift.x * scale).rounded()
        y0 = (t.y + shift.y * scale).rounded()
        w = max(t.z.rounded(), PatternRepeat.minSide)
        h = max(t.w.rounded(), PatternRepeat.minSide)
        count = pattern.count
        centre = canvas * 0.5
    }

    /// Half a tile, in whole pixels: the brick's and the half drop's offset.
    public var halfW: Float { (w * 0.5).rounded(.down) }
    public var halfH: Float { (h * 0.5).rounded(.down) }

    public var rect: SIMD4<Float> { SIMD4(x0, y0, w, h) }
    public var params: SIMD4<Float> { SIMD4(Float(mode.rawValue), Float(count), centre.x, centre.y) }

    /// The repeat's two steps (grid, brick, half drop).
    private var steps: (SIMD2<Float>, SIMD2<Float>) {
        switch mode {
        case .brick: return (SIMD2(w, 0), SIMD2(halfW, h))
        case .drop: return (SIMD2(w, halfH), SIMD2(0, h))
        default: return (SIMD2(w, 0), SIMD2(0, h))
        }
    }

    /// The point of the tile that shows at p (as carnet::patternSource):
    /// every repeat but the radial one.
    public func source(_ p: SIMD2<Float>) -> SIMD2<Float> {
        var q = p - SIMD2(x0, y0)
        switch mode {
        case .brick:
            let row = (q.y / h).rounded(.down)
            q.x -= row * halfW
        case .drop:
            let col = (q.x / w).rounded(.down)
            q.y -= col * halfH
        default: break
        }
        if mode == .mirror {
            func fold(_ v: Float, _ s: Float) -> Float {
                let m = v - 2 * s * (v / (2 * s)).rounded(.down)
                return m >= s ? 2 * s - m : m
            }
            q = SIMD2(fold(q.x, w), fold(q.y, h))
        } else {
            q.x -= w * (q.x / w).rounded(.down)
            q.y -= h * (q.y / h).rounded(.down)
        }
        return q + SIMD2(x0, y0)
    }

    /// Whether a square of half side `reach` about p reaches the tile.
    private func reaches(_ p: SIMD2<Float>, _ reach: Float) -> Bool {
        p.x + reach > x0 && p.x - reach < x0 + w && p.y + reach > y0 && p.y - reach < y0 + h
    }

    /// Where a mark at p, `reach` canvas pixels across from its middle at
    /// most, is drawn so that it shows on every copy: each image of it that
    /// reaches the tile (the tile shows nothing else). At most `limit`.
    public func images(of p: SIMD2<Float>, reach: Float, limit: Int = 64) -> [PatternImage] {
        var out: [PatternImage] = []
        let r = max(reach, 0)
        switch mode {
        case .grid, .brick, .drop:
            let (a, b) = steps
            let t0 = source(p) - p
            let n = min(Int((r / max(min(w, h), 1)).rounded(.up)) + 2, 6)
            for j in -n...n {
                for i in -n...n {
                    let t = t0 + Float(i) * a + Float(j) * b
                    if reaches(p + t, r) { out.append(PatternImage(linear: .identity, offset: t)) }
                    if out.count >= limit { return out }
                }
            }
        case .mirror:
            // Along each axis: u -> u + 2kw, or mirrored, -u + 2kw (about x0).
            func axis(_ v: Float, _ o: Float, _ s: Float) -> [(flip: Bool, to: Float)] {
                let u = v - o
                var found: [(Bool, Float)] = []
                for flip in [false, true] {
                    let su = flip ? -u : u
                    let k0 = Int(((-r - su) / (2 * s)).rounded(.down))
                    let k1 = Int(((s + r - su) / (2 * s)).rounded(.up))
                    for k in k0...k1 {
                        let to = su + 2 * s * Float(k)
                        if to + r > 0 && to - r < s { found.append((flip, to + o)) }
                    }
                }
                return found
            }
            for (fy, ty) in axis(p.y, y0, h) {
                for (fx, tx) in axis(p.x, x0, w) {
                    let m = PatternLinear(a: fx ? -1 : 1, b: 0, c: 0, d: fy ? -1 : 1)
                    out.append(PatternImage(linear: m, offset: SIMD2(tx, ty) - m.apply(p)))
                    if out.count >= limit { return out }
                }
            }
        case .radial:
            for k in 0..<max(count, 1) {
                let m = PatternLinear.turn(2 * Float.pi * Float(k) / Float(max(count, 1)))
                let img = PatternImage(linear: m, offset: centre - m.apply(centre))
                if reaches(img.apply(p), r) { out.append(img) }
            }
        }
        return out
    }

    /// The canvas rectangles (x0, y0, x1, y1) that show `part` of the tile
    /// (x0, y0, x1, y1, canvas pixels), within a canvas of `size`: where a
    /// change in the tile shows.
    public func copies(of part: SIMD4<Float>, size: SIMD2<Float>) -> [SIMD4<Float>] {
        // Only the tile is shown.
        let p = SIMD4(max(part.x, x0), max(part.y, y0), min(part.z, x0 + w), min(part.w, y0 + h))
        guard p.z > p.x, p.w > p.y else { return [] }
        var out: [SIMD4<Float>] = []
        func add(_ r: SIMD4<Float>) {
            let c = SIMD4(max(r.x, 0), max(r.y, 0), min(r.z, size.x), min(r.w, size.y))
            if c.z > c.x && c.w > c.y { out.append(c) }
        }
        switch mode {
        case .grid, .brick:
            let j0 = Int(((0 - p.w) / h).rounded(.down)) - 1, j1 = Int(((size.y - p.y) / h).rounded(.up)) + 1
            for j in j0...j1 {
                let dy = Float(j) * h, sx = mode == .brick ? Float(j) * halfW : 0
                let i0 = Int(((0 - p.z - sx) / w).rounded(.down)) - 1
                let i1 = Int(((size.x - p.x - sx) / w).rounded(.up)) + 1
                for i in i0...i1 {
                    let dx = Float(i) * w + sx
                    add(SIMD4(p.x + dx, p.y + dy, p.z + dx, p.w + dy))
                }
            }
        case .drop:
            let i0 = Int(((0 - p.z) / w).rounded(.down)) - 1, i1 = Int(((size.x - p.x) / w).rounded(.up)) + 1
            for i in i0...i1 {
                let dx = Float(i) * w, sy = Float(i) * halfH
                let j0 = Int(((0 - p.w - sy) / h).rounded(.down)) - 1
                let j1 = Int(((size.y - p.y - sy) / h).rounded(.up)) + 1
                for j in j0...j1 {
                    let dy = Float(j) * h + sy
                    add(SIMD4(p.x + dx, p.y + dy, p.z + dx, p.w + dy))
                }
            }
        case .mirror:
            func spans(_ lo: Float, _ hi: Float, _ o: Float, _ s: Float, _ extent: Float) -> [(Float, Float)] {
                let u0 = lo - o, u1 = hi - o
                var found: [(Float, Float)] = []
                let k0 = Int(((-o - s) / (2 * s)).rounded(.down)) - 1
                let k1 = Int(((extent - o + s) / (2 * s)).rounded(.up)) + 1
                for k in k0...k1 {
                    let shift = 2 * s * Float(k)
                    found.append((u0 + shift + o, u1 + shift + o))
                    found.append((-u1 + shift + o, -u0 + shift + o))
                }
                return found
            }
            let xs = spans(p.x, p.z, x0, w, size.x), ys = spans(p.y, p.w, y0, h, size.y)
            for y in ys { for x in xs { add(SIMD4(x.0, y.0, x.1, y.1)) } }
        case .radial:
            for k in 0..<max(count, 1) {
                let m = PatternLinear.turn(2 * Float.pi * Float(k) / Float(max(count, 1)))
                let corners = [SIMD2(p.x, p.y), SIMD2(p.z, p.y), SIMD2(p.x, p.w), SIMD2(p.z, p.w)]
                    .map { m.apply($0 - centre) + centre }
                let xs = corners.map(\.x), ys = corners.map(\.y)
                add(SIMD4(xs.min()!.rounded(.down) - 1, ys.min()!.rounded(.down) - 1,
                          xs.max()!.rounded(.up) + 1, ys.max()!.rounded(.up) + 1))
            }
        }
        return out
    }

    /// The move tool slides a pattern's marks and its tile together, so
    /// the whole pattern slides by `d` (canvas pixels). The same pattern
    /// comes of a slide by `d` less any whole step of the repeat: the
    /// smallest such slide that keeps the tile on a canvas of `size` (so
    /// no marks go past its edge). Radial patterns slide as they are.
    public func reduced(_ d: SIMD2<Float>, size: SIMD2<Float>) -> SIMD2<Float> {
        let (a, b): (SIMD2<Float>, SIMD2<Float>)
        switch mode {
        case .radial: return d
        case .mirror: (a, b) = (SIMD2(2 * w, 0), SIMD2(0, 2 * h))
        default: (a, b) = steps
        }
        // Undo the steps nearest d first.
        var base = d
        let j = (base.y / b.y).rounded()
        base -= j * b
        if a.y != 0 {
            // Half drop: a carries some y.
            let i = (base.x / a.x).rounded()
            base -= i * a
            let j2 = (base.y / b.y).rounded()
            base -= j2 * b
        } else {
            let i = (base.x / a.x).rounded()
            base -= i * a
        }
        var best: SIMD2<Float>?
        var bestFits = false
        for jj in -1...1 {
            for ii in -1...1 {
                let c = base + Float(ii) * a + Float(jj) * b
                let fits = x0 + c.x >= 0 && y0 + c.y >= 0 && x0 + c.x + w <= size.x && y0 + c.y + h <= size.y
                let len = c.x * c.x + c.y * c.y
                if let b0 = best {
                    let blen = b0.x * b0.x + b0.y * b0.y
                    if (fits && !bestFits) || (fits == bestFits && len < blen) { best = c; bestFits = fits }
                } else {
                    best = c; bestFits = fits
                }
            }
        }
        return (best ?? base).rounded(.toNearestOrAwayFromZero)
    }
}

extension PatternTiling {
    /// What a move by `d` comes to, in whole pixels: `reduced`, but none
    /// for none (a tile that hangs off the canvas stays where it is).
    public func slide(by d: SIMD2<Float>, size: SIMD2<Float>) -> SIMD2<Float> {
        let whole = d.rounded(.toNearestOrAwayFromZero)
        return whole == .zero ? .zero : reduced(whole, size: size)
    }

    /// A pattern's ink as it shows on a canvas of `width` x `height`
    /// pixels (rows top down, this its tile), once its marks and its tile
    /// slide by `d` whole pixels: each pixel from the tile, which is all
    /// in the picture. Not for a radial pattern, whose copies can lie over
    /// one another in the tile.
    public func slid(_ ink: [UInt8], by d: SIMD2<Float>, width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0, ink.count >= width * height else { return ink }
        var to = self
        to.x0 += d.x
        to.y0 += d.y
        var out = [UInt8](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { o in
            ink.withUnsafeBufferPointer { i in
                // (Each row writes its own pixels.)
                let rows = SlidRows(from: i.baseAddress!, into: o.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    for x in 0..<width {
                        let s = to.source(SIMD2(Float(x) + 0.5, Float(y) + 0.5)) - d
                        let sx = Int(s.x.rounded(.down)), sy = Int(s.y.rounded(.down))
                        guard sx >= 0, sy >= 0, sx < width, sy < height else { continue }
                        rows.into[y * width + x] = rows.from[sy * width + sx]
                    }
                }
            }
        }
        return out
    }

    private struct SlidRows: @unchecked Sendable {
        let from: UnsafePointer<UInt8>
        let into: UnsafeMutablePointer<UInt8>
        init(from: UnsafePointer<UInt8>, into: UnsafeMutablePointer<UInt8>) {
            self.from = from
            self.into = into
        }
    }
}

extension PatternImage {
    /// The dab drawn as this image of it: moved, and its direction and the
    /// pencil's lean turned or mirrored with it. (An imported brush's tip
    /// may sit at an angle of its own: `turn` takes that along.)
    public func apply(to d: Dab) -> Dab {
        var o = d
        o.pos = apply(d.pos)
        o.dir = linear.apply(d.dir)
        o.azimuth = linear.apply(d.azimuth)
        if !linear.isIdentity {
            o.turn = atan2(linear.c, linear.a) + (linear.flips ? Dab.mirrored : 0)
        }
        return o
    }

    fileprivate var key: SIMD4<Int32> {
        SIMD4(Int32((offset.x * 4).rounded()), Int32((offset.y * 4).rounded()),
              Int32((linear.a * 1000).rounded()), Int32((linear.c * 1000).rounded()))
    }
}

extension PatternTiling {
    /// A stroke's dabs as a pattern draws them: each dab's images that
    /// reach the tile (`reach`: how far a dab's marks go from it). Each
    /// image's dabs stay together, in order, so a brush does not jump
    /// between copies from one dab to the next.
    public func dabs(_ dabs: [Dab], reach: (Dab) -> Float) -> [Dab] {
        var runs: [(key: SIMD4<Int32>, dabs: [Dab])] = []
        for d in dabs {
            for img in images(of: d.pos, reach: reach(d)) {
                let k = img.key
                if let i = runs.firstIndex(where: { $0.key == k }) {
                    runs[i].dabs.append(img.apply(to: d))
                } else {
                    runs.append((k, [img.apply(to: d)]))
                }
            }
        }
        return runs.flatMap { $0.dabs }
    }
}

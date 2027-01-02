// ProjectFiles.swift
//
// A project's pictures as ink: every layer is black, its alpha the share
// of the paper its marks cover (its coverage); a color group prints its
// layers in its one color. This file turns pictures into coverage and
// back (Photoshop files in, exports out) and maps a Photoshop file's
// layers onto color groups. Plain Swift on byte arrays, without Apple's
// frameworks, so it can be built and tested anywhere (harness/projectfiles).
//
// Pixels are 8-bit RGBA, rows top to bottom; "straight" means color not
// multiplied by alpha, "premultiplied" means it is.

import Foundation

/// The page as it is turned on the screen (radians, clockwise), to the
/// nearest quarter: which way up a project is. Its thumbnail shows it that
/// way, and new text and images come in upright for it.
enum PageTurn {
    /// The quarter turns nearest `turn`, 0...3.
    static func quarters(_ turn: Float) -> Int {
        guard turn.isFinite else { return 0 }
        let t = atan2(sin(turn), cos(turn))
        return (Int((t / (.pi / 2)).rounded()) % 4 + 4) % 4
    }

    /// The turn on the page that is upright on the screen with the page
    /// turned `turn`: the nearest quarter, turned back.
    static func upright(_ turn: Float) -> Float {
        switch quarters(turn) {
        case 1: return -.pi / 2
        case 2: return .pi
        case 3: return .pi / 2
        default: return 0
        }
    }

    /// `v` turned by `rotation`.
    static func rotated(_ v: SIMD2<Float>, by rotation: Float) -> SIMD2<Float> {
        let c = cos(rotation), s = sin(rotation)
        return SIMD2<Float>(c * v.x - s * v.y, s * v.x + c * v.y)
    }

    /// A page's (or picture's) width and height as something turned
    /// `rotation` on it has them: changed over when it lies on its side.
    static func size(_ page: SIMD2<Float>, at rotation: Float) -> SIMD2<Float> {
        quarters(rotation) % 2 == 1 ? SIMD2<Float>(page.y, page.x) : page
    }

    /// The middle of a box `width` wide, turned `rotation`, moved along
    /// its own width to start at the page's edge (`middle` elsewhere on
    /// the page). Nil unless it is square to the page.
    static func fromEdge(_ middle: SIMD2<Float>, width: Float, rotation: Float,
                         page: SIMD2<Float>) -> SIMD2<Float>? {
        let q = quarters(rotation)
        guard abs(sin(rotation - Float(q) * .pi / 2)) < 1e-4 else { return nil }
        switch q {
        case 1: return SIMD2<Float>(middle.x, width / 2)
        case 2: return SIMD2<Float>(page.x - width / 2, middle.y)
        case 3: return SIMD2<Float>(middle.x, page.y - width / 2)
        default: return SIMD2<Float>(width / 2, middle.y)
        }
    }
}

/// A Photoshop file's layers as read (PSDFile.read), top first.
struct PSDPicture {
    struct Row {
        var name: String
        var hidden: Bool
        var opacity: Float
        /// Nil for a layer.
        var folder: Folder?
        /// A layer's pixels: straight RGBA at its place in the picture
        /// (nil when it is empty).
        var pixels: Pixels?
    }

    struct Folder {
        var expanded: Bool
        var rows: [Row]
    }

    struct Pixels {
        var left: Int
        var top: Int
        var width: Int
        var height: Int
        var rgba: [UInt8]
    }

    var width: Int
    var height: Int
    var rows: [Row]
    /// Some layer used a blend mode other than Normal (shown as Normal).
    var hadBlendModes: Bool
    /// Pixels per inch, 0 when the file gives none.
    var resolution: Float = 0
}

/// The most color groups a project has (screens to burn).
enum ColorGroups {
    static let limit = 5
    /// The colors new groups start with, in turn (sRGB 0...1): black,
    /// then a red, a blue, a yellow and a green, as a first set of inks.
    static let starting: [[Float]] = [
        [0.11, 0.11, 0.12], [0.86, 0.22, 0.18], [0.15, 0.35, 0.75], [0.98, 0.78, 0.12], [0.16, 0.6, 0.38],
    ]

    static func defaultName(_ index: Int) -> String { "Color \(index + 1)" }

    /// A color as a Photoshop group's name: "#RRGGBB" (sRGB, uppercase).
    static func hex(_ c: SIMD3<Float>) -> String {
        func two(_ v: Float) -> String {
            let b = Int(max(0, min(255, (v * 255).rounded())))
            let d = Array("0123456789ABCDEF")
            return String([d[b / 16], d[b % 16]])
        }
        return "#" + two(c.x) + two(c.y) + two(c.z)
    }

    /// A group's folder name in an export: its color in hex, then its own
    /// name when it has one of its own ("#D8382E Shadows"), so both come
    /// back on import.
    static func exportName(_ name: String, color: SIMD3<Float>) -> String {
        let own = name.trimmingCharacters(in: .whitespaces)
        let plain = own.isEmpty || isDefaultName(own) || parseHex(own)?.rest.isEmpty == true
        return plain ? hex(color) : hex(color) + " " + own
    }

    /// "Color 3" and the like.
    static func isDefaultName(_ name: String) -> Bool {
        guard name.hasPrefix("Color ") else { return false }
        let n = name.dropFirst(6)
        return !n.isEmpty && n.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A folder name that starts with a hex color ("#RRGGBB", then nothing
    /// or a space and the rest of the name): the color (sRGB 0...1) and the
    /// rest, trimmed. Nil for any other name.
    static func parseHex(_ name: String) -> (color: SIMD3<Float>, rest: String)? {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("#") else { return nil }
        let digits = Array(t.dropFirst().prefix(6))
        guard digits.count == 6 else { return nil }
        var v: [Float] = []
        for i in stride(from: 0, to: 6, by: 2) {
            guard let b = UInt8(String(digits[i...(i + 1)]), radix: 16) else { return nil }
            v.append(Float(b) / 255)
        }
        let after = t.dropFirst(7)
        if let first = after.first, !first.isWhitespace { return nil }
        return (SIMD3<Float>(v[0], v[1], v[2]), after.trimmingCharacters(in: .whitespaces))
    }

    /// A color for a new group: the first starting color no group has.
    static func nextColor(after used: [[Float]]) -> [Float] {
        func near(_ a: [Float], _ b: [Float]) -> Bool {
            a.count >= 3 && b.count >= 3 && abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2]) < 0.05
        }
        return starting.first { s in !used.contains { near($0, s) } } ?? starting[used.count % starting.count]
    }
}

/// Inches or centimetres, for a project's print size.
enum PrintUnits: String, Codable, CaseIterable {
    case inches = "in"
    case centimeters = "cm"

    var perInch: Float { self == .inches ? 1 : 2.54 }
    var symbol: String { rawValue }
}

enum PrintSize {
    /// "11 × 17 in · 300 dpi".
    static func describe(width: Int, height: Int, dpi: Float, units: PrintUnits) -> String {
        guard dpi > 0 else { return "\(width) × \(height) px" }
        return "\(length(width, dpi: dpi, units: units)) × \(length(height, dpi: dpi, units: units)) "
            + "\(units.symbol) · \(Int(dpi.rounded())) dpi"
    }

    /// Pixels as a length: "8.5", "11", "21.59" (two decimals at most).
    static func length(_ px: Int, dpi: Float, units: PrintUnits) -> String {
        let hundredths = Int((Float(px) / dpi * units.perInch * 100).rounded())
        var s = "\(hundredths / 100)"
        let frac = hundredths % 100
        if frac != 0 { s += frac % 10 == 0 ? ".\(frac / 10)" : (frac < 10 ? ".0\(frac)" : ".\(frac)") }
        return s
    }

    /// Pixels for a length at a resolution.
    static func pixels(_ length: Float, _ units: PrintUnits, dpi: Float) -> Int {
        max(1, Int((length / units.perInch * dpi).rounded()))
    }

    /// Paper sizes common in US print shops, portrait (inches).
    static let presets: [(name: String, width: Float, height: Float)] = [
        ("Half Letter", 5.5, 8.5), ("Letter", 8.5, 11), ("Legal", 8.5, 14), ("Tabloid", 11, 17),
        ("12 × 18", 12, 18), ("18 × 24", 18, 24), ("24 × 36", 24, 36),
    ]
}

/// A layer's levels, curve and threshold: how its ink is shown and
/// printed, over what is drawn or kept (nothing of which changes). They
/// work on tones, as on a grayscale picture of the layer: 0 (black) is
/// solid ink and 1 (white) bare paper. They are made one after another,
/// levels, then the curve, then the threshold; nil is none of that one.
/// Where the layer has no ink it stays bare, whatever they say.
struct LayerTone: Codable, Equatable {
    /// Tones at `black` and darker print solid, at `white` and lighter not
    /// at all; `gamma` sets the midtones between (over 1: lighter).
    struct Levels: Codable, Equatable {
        var black: Float = 0
        var gamma: Float = 1
        var white: Float = 1
        static let gammas: ClosedRange<Float> = 0.1...9.99
        /// How near one another black and white can be.
        static let gap: Float = 2.0 / 255

        func tone(_ t: Float) -> Float {
            let w = max(white, black + Levels.gap)
            let x = min(max((t - black) / (w - black), 0), 1)
            return gamma == 1 ? x : pow(x, 1 / min(max(gamma, Levels.gammas.lowerBound), Levels.gammas.upperBound))
        }
    }

    /// A point of the curve: the tone `x` becomes `y`.
    struct Point: Codable, Equatable {
        var x: Float
        var y: Float
    }

    var levels: Levels?
    /// The curve's points, left to right (two at least). Past the first
    /// and last it is level.
    var curve: [Point]?
    /// Tones darker than this print solid, the rest not at all.
    var threshold: Float?

    static let straight = [Point(x: 0, y: 0), Point(x: 1, y: 1)]
    static let usualThreshold: Float = 128.0 / 255

    /// It changes nothing: nothing to keep.
    var isNeutral: Bool {
        (levels == nil || levels == Levels()) && (curve == nil || curve == LayerTone.straight) && threshold == nil
    }

    /// Without the parts that change nothing (nil when none is left).
    var trimmed: LayerTone? {
        var t = self
        if t.levels == Levels() { t.levels = nil }
        if t.curve == LayerTone.straight { t.curve = nil }
        return t.isNeutral ? nil : t
    }

    func tone(_ t: Float) -> Float {
        var v = min(max(t, 0), 1)
        if let l = levels { v = l.tone(v) }
        if let c = curve { v = LayerTone.value(of: c, at: v) }
        if let h = threshold { v = v < h ? 0 : 1 }
        return v
    }

    /// The ink printed for each amount drawn, 0...255 (both 0...1).
    func table() -> [Float] {
        var out = (0..<256).map { 1 - tone(Float(255 - $0) / 255) }
        out[0] = 0
        return out
    }

    /// The same in whole bytes, for pictures.
    func bytes() -> [UInt8] { table().map { Coverage.byte($0) } }

    /// A curve through `points` at `x`: smooth, and never past a point's
    /// own height between it and the next (a monotone cubic, so a curve
    /// that only rises doesn't dip), in 0...1.
    static func value(of points: [Point], at x: Float) -> Float {
        let p = points.sorted { $0.x < $1.x }
        guard let first = p.first, let last = p.last else { return x }
        if p.count == 1 || x <= first.x { return min(max(first.y, 0), 1) }
        if x >= last.x { return min(max(last.y, 0), 1) }
        let n = p.count
        // Each stretch's slope, and the slope at each point (Fritsch and
        // Carlson's, by the harmonic mean).
        var d = [Float](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { d[i] = (p[i + 1].y - p[i].y) / max(p[i + 1].x - p[i].x, 1e-5) }
        var m = [Float](repeating: 0, count: n)
        if n == 2 {
            m[0] = d[0]
            m[1] = d[0]
        } else {
            for i in 1..<(n - 1) where d[i - 1] * d[i] > 0 {
                let a = max(p[i].x - p[i - 1].x, 1e-5), b = max(p[i + 1].x - p[i].x, 1e-5)
                m[i] = (a + b) * 3 / ((2 * b + a) / d[i - 1] + (b + 2 * a) / d[i])
            }
            func end(_ h0: Float, _ h1: Float, _ d0: Float, _ d1: Float) -> Float {
                let s = ((2 * h0 + h1) * d0 - h0 * d1) / (h0 + h1)
                if s * d0 <= 0 { return 0 }
                return d0 * d1 < 0 && abs(s) > 3 * abs(d0) ? 3 * d0 : s
            }
            m[0] = end(max(p[1].x - p[0].x, 1e-5), max(p[2].x - p[1].x, 1e-5), d[0], d[1])
            m[n - 1] = end(max(p[n - 1].x - p[n - 2].x, 1e-5), max(p[n - 2].x - p[n - 3].x, 1e-5), d[n - 2], d[n - 3])
        }
        var i = 0
        while i < n - 2 && x > p[i + 1].x { i += 1 }
        let h = max(p[i + 1].x - p[i].x, 1e-5)
        let t = (x - p[i].x) / h, t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * p[i].y + (t3 - 2 * t2 + t) * h * m[i]
            + (3 * t2 - 2 * t3) * p[i + 1].y + (t3 - t2) * h * m[i + 1]
        return min(max(y, 0), 1)
    }

    /// How many pixels hold each tone, 0 (solid ink) to 255: those with no
    /// ink at all are left out.
    static func histogram(_ coverage: [UInt8]) -> [Int] {
        var out = [Int](repeating: 0, count: 256)
        coverage.withUnsafeBufferPointer { b in
            for c in b where c != 0 { out[255 - Int(c)] += 1 }
        }
        return out
    }
}

/// How the screen print's films are separated, each a color group's,
/// bottom (printed first) to top:
///   subtractive  each film leaves out what the groups above it print, so
///                every color prints on bare paper (knockout);
///   additive     each film also holds what the groups above it print, so
///                each color builds on the ones printed before it (the
///                top group's film is its own);
///   unchanged    each film is its group's own ink (overprint).
enum Separation: Equatable {
    case subtractive
    case additive
    case unchanged
}

enum Coverage {
    /// Whether every pixel is opaque (straight or premultiplied RGBA).
    static func isOpaque(_ rgba: [UInt8]) -> Bool {
        var i = 3
        while i < rgba.count {
            if rgba[i] != 255 { return false }
            i += 4
        }
        return true
    }

    /// A picture's ink, 0...255 a pixel, from straight RGBA. Pictures with
    /// transparency (marks on a clear layer) cover where they are opaque,
    /// whatever their color; opaque ones (a scan, a flattened drawing)
    /// where they are dark: white is bare paper, the darkest channel
    /// sets the ink, as ImageExport.whiteToAlpha reads ink off white.
    static func coverage(straight rgba: [UInt8], opaque: Bool) -> [UInt8] {
        let n = rgba.count / 4
        var out = [UInt8](repeating: 0, count: n)
        for p in 0..<n {
            let i = p * 4
            if opaque {
                out[p] = 255 - min(rgba[i], rgba[i + 1], rgba[i + 2])
            } else {
                out[p] = rgba[i + 3]
            }
        }
        return out
    }

    /// Straight RGBA of a color (sRGB 0...1), its alpha the coverage:
    /// black for a layer's own picture, a group's color for export.
    static func rgba(_ coverage: [UInt8], color: SIMD3<Float> = SIMD3<Float>(0, 0, 0)) -> [UInt8] {
        let r = byte(color.x), g = byte(color.y), b = byte(color.z)
        var out = [UInt8](repeating: 0, count: coverage.count * 4)
        for (p, a) in coverage.enumerated() where a > 0 {
            out[p * 4] = r
            out[p * 4 + 1] = g
            out[p * 4 + 2] = b
            out[p * 4 + 3] = a
        }
        return out
    }

    /// The color of the marks, the pixels' mean weighted by how much ink
    /// each holds (nil when there is none).
    static func meanColor(straight rgba: [UInt8], opaque: Bool) -> SIMD3<Float>? {
        var sum = SIMD3<Double>(0, 0, 0), weight = 0.0
        let n = rgba.count / 4
        for p in 0..<n {
            let i = p * 4
            let w: Double = opaque ? Double(255 - min(rgba[i], rgba[i + 1], rgba[i + 2])) : Double(rgba[i + 3])
            // Faint pixels (anti-aliasing, paper) say little of the ink.
            guard w > 96 else { continue }
            sum += SIMD3<Double>(Double(rgba[i]), Double(rgba[i + 1]), Double(rgba[i + 2])) * w
            weight += w
        }
        guard weight > 0 else { return nil }
        let m = sum / (weight * 255)
        return SIMD3<Float>(Float(m.x), Float(m.y), Float(m.z))
    }

    /// The color of a picture that is one opaque color all over (a
    /// canvas or background layer), or nil.
    static func uniformColor(straight rgba: [UInt8]) -> SIMD3<Float>? {
        guard rgba.count >= 4 else { return nil }
        let r0 = Int(rgba[0]), g0 = Int(rgba[1]), b0 = Int(rgba[2])
        var i = 0
        while i < rgba.count {
            if rgba[i + 3] != 255 || abs(Int(rgba[i]) - r0) > 3 || abs(Int(rgba[i + 1]) - g0) > 3
                || abs(Int(rgba[i + 2]) - b0) > 3 { return nil }
            i += 4
        }
        return SIMD3<Float>(Float(r0), Float(g0), Float(b0)) / 255
    }

    /// Layers' coverages laid one over another (each at an opacity), as
    /// ink over ink: 1 - (1 - a)(1 - b).
    static func combine(_ layers: [(coverage: [UInt8], opacity: Float)], count: Int) -> [UInt8] {
        var acc = [UInt8](repeating: 0, count: count)
        for l in layers { accumulate(&acc, l.coverage, opacity: l.opacity) }
        return acc
    }

    /// One more layer's coverage laid over `acc` (in place, so a group's
    /// layers can be read one at a time).
    static func accumulate(_ acc: inout [UInt8], _ coverage: [UInt8], opacity: Float) {
        guard opacity > 0, coverage.count >= acc.count else { return }
        let k = Int((min(opacity, 1) * 255).rounded())
        acc.withUnsafeMutableBufferPointer { out in
            coverage.withUnsafeBufferPointer { cov in
                for p in 0..<out.count where cov[p] != 0 {
                    let a = (Int(cov[p]) * k + 127) / 255
                    let o = Int(out[p])
                    out[p] = UInt8(o + a - (o * a + 127) / 255)
                }
            }
        }
    }

    /// The print as it will look: the canvas color (nil: clear), then
    /// each group's ink, bottom first. Premultiplied RGBA.
    static func composite(_ groups: [(coverage: [UInt8], color: SIMD3<Float>, opacity: Float)],
                          canvas: SIMD3<Float>?, count: Int) -> [UInt8] {
        let layers = groups.filter { $0.opacity > 0 && $0.coverage.count >= count }
        let colors = layers.map { $0.color }
        let ks = layers.map { min($0.opacity, 1) / 255 }
        let c0 = canvas ?? SIMD3<Float>(0, 0, 0), a0: Float = canvas == nil ? 0 : 1
        var out = [UInt8](repeating: 0, count: count * 4)
        out.withUnsafeMutableBufferPointer { o in
            for p in 0..<count {
                var c = c0, a = a0
                for (i, l) in layers.enumerated() {
                    let v = l.coverage[p]
                    guard v != 0 else { continue }
                    let t = Float(v) * ks[i]
                    c = colors[i] * t + c * (1 - t)
                    a = t + a * (1 - t)
                }
                o[p * 4] = byte(c.x)
                o[p * 4 + 1] = byte(c.y)
                o[p * 4 + 2] = byte(c.z)
                o[p * 4 + 3] = byte(a)
            }
        }
        return out
    }

    /// A screen's film: black ink where the group prints, white elsewhere
    /// (opaque grey RGBA; anti-aliased edges stay grey).
    /// The films' coverages from the shown groups' own (bottom first, as
    /// printed), separated as `mode` says (Separation).
    static func separations(_ groups: [[UInt8]], mode: Separation) -> [[UInt8]] {
        guard mode != .unchanged, let n = groups.first?.count else { return groups }
        var out = groups
        // What the groups above leave bare, 0...255, from the top down.
        var bare = [Int](repeating: 255, count: n)
        for g in groups.indices.reversed() {
            let own = groups[g]
            guard own.count == n else { continue }
            var film = [UInt8](repeating: 0, count: n)
            for p in 0..<n {
                let a = Int(own[p]), free = bare[p]
                switch mode {
                case .subtractive:
                    // Only where nothing above prints.
                    film[p] = UInt8((a * free + 127) / 255)
                default:
                    // Everywhere it or anything above prints.
                    film[p] = UInt8(255 - ((255 - a) * free + 127) / 255)
                }
                bare[p] = (free * (255 - a) + 127) / 255
            }
            out[g] = film
        }
        return out
    }

    /// A layer's coverage through its levels, curve and threshold, in
    /// place (nil: as it is).
    static func tone(_ coverage: inout [UInt8], _ tone: LayerTone?) {
        guard let t = tone, !t.isNeutral else { return }
        let map = t.bytes()
        coverage.withUnsafeMutableBufferPointer { b in
            for p in b.indices where b[p] != 0 { b[p] = map[Int(b[p])] }
        }
    }

    /// A clipped layer's coverage where its clipping layer's (`mask`)
    /// has any: the product, in place.
    static func clip(_ coverage: inout [UInt8], by mask: [UInt8]) {
        guard mask.count >= coverage.count else { return }
        for p in coverage.indices where coverage[p] != 0 {
            coverage[p] = UInt8((Int(coverage[p]) * Int(mask[p]) + 127) / 255)
        }
    }

    static func film(_ coverage: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: coverage.count * 4)
        for (p, a) in coverage.enumerated() where a > 0 {
            let v = 255 - a
            out[p * 4] = v
            out[p * 4 + 1] = v
            out[p * 4 + 2] = v
        }
        return out
    }

    /// A layer's pixels at their place in the whole picture (what lies
    /// outside is cut off), as coverage.
    static func placed(_ p: PSDPicture.Pixels, coverage c: [UInt8], width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        let x0 = max(p.left, 0), y0 = max(p.top, 0)
        let x1 = min(p.left + p.width, width), y1 = min(p.top + p.height, height)
        guard x1 > x0, y1 > y0 else { return out }
        for y in y0..<y1 {
            let src = (y - p.top) * p.width + (x0 - p.left)
            let dst = y * width + x0
            for x in 0..<(x1 - x0) { out[dst + x] = c[src + x] }
        }
        return out
    }

    static func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
}

/// A Photoshop file mapped onto color groups. A plain opaque bottom
/// layer ("Canvas", or any one color) is the canvas color. Each layer's
/// pixels become coverage: see Coverage.coverage.
///
/// A file whose folders at the top level are named with hex colors
/// ("#D8382E", or "#D8382E Shadows", as Floodfill exports them) has those
/// folders as its groups, in exactly those colors (the first five; the
/// rest, and every other folder and every layer outside a folder, are
/// left unassigned, to be put in a group when the project first opens or
/// later from the Unassigned button).
///
/// Any other file: the folders at the top level become groups (folders
/// inside them are flattened into their layers, in order); layers at the
/// top level are gathered, each run of them between folders, into a
/// group of their own; past five groups, the lowest are merged into the
/// fifth. A group takes the color of its marks.
struct PSDImportPlan {
    struct Layer {
        var name: String
        var hidden: Bool
        var opacity: Float
        /// Coverage at the layer's place (nil: empty).
        var pixels: PSDPicture.Pixels?
    }

    struct Group {
        var name: String
        var hidden: Bool
        var opacity: Float
        var expanded: Bool
        var color: SIMD3<Float>
        var layers: [Layer]
    }

    /// In no group: a folder (its layers, flattened) or a layer alone.
    struct Unassigned {
        var name: String
        var isFolder: Bool
        var hidden: Bool
        var opacity: Float
        /// A folder's layers; a layer alone: itself.
        var layers: [Layer]
    }

    var groups: [Group]
    /// Top first; only a file with hex-named groups has any.
    var unassigned: [Unassigned] = []
    var canvas: SIMD3<Float>?
    /// How many groups past the limit were merged into the last one.
    var merged: Int
    /// The file names its groups with hex colors.
    var hexNamed = false

    /// Every layer, the groups' then the unassigned, in the order each
    /// is listed.
    var allLayers: [Layer] { groups.flatMap { $0.layers } + unassigned.flatMap { $0.layers } }

    init(_ picture: PSDPicture) {
        var rows = picture.rows
        // The canvas: a bottom layer of one opaque color.
        var canvas: SIMD3<Float>?
        if let last = rows.last, last.folder == nil, let px = last.pixels,
           px.left <= 0, px.top <= 0, px.left + px.width >= picture.width, px.top + px.height >= picture.height,
           let c = Coverage.uniformColor(straight: Self.cropped(px, width: picture.width, height: picture.height)) {
            canvas = c
            rows.removeLast()
        }
        self.canvas = canvas

        // Raw groups: (name, hidden, opacity, expanded, layers with their straight pixels).
        typealias Raw = (name: String, hidden: Bool, opacity: Float, expanded: Bool,
                         layers: [(name: String, hidden: Bool, opacity: Float, pixels: PSDPicture.Pixels?)])
        var raw: [Raw] = []
        var loose: Raw?
        func flatten(_ rows: [PSDPicture.Row], hidden: Bool, opacity: Float)
            -> [(name: String, hidden: Bool, opacity: Float, pixels: PSDPicture.Pixels?)] {
            rows.flatMap { r -> [(name: String, hidden: Bool, opacity: Float, pixels: PSDPicture.Pixels?)] in
                if let f = r.folder {
                    return flatten(f.rows, hidden: hidden || r.hidden, opacity: opacity * r.opacity)
                }
                return [(r.name, hidden || r.hidden, opacity * r.opacity, r.pixels)]
            }
        }
        // Hex-named groups: those folders, in their colors; the rest unassigned.
        if rows.contains(where: { $0.folder != nil && ColorGroups.parseHex($0.name) != nil }) {
            hexNamed = true
            self.merged = 0
            var groups: [Group] = []
            for r in rows {
                if let f = r.folder, let hex = ColorGroups.parseHex(r.name), groups.count < ColorGroups.limit {
                    let name = hex.rest.isEmpty ? ColorGroups.defaultName(groups.count) : hex.rest
                    groups.append(Group(name: name, hidden: r.hidden, opacity: r.opacity, expanded: f.expanded,
                                        color: hex.color,
                                        layers: flatten(f.rows, hidden: false, opacity: 1).map(Self.layer)))
                } else if let f = r.folder {
                    unassigned.append(Unassigned(name: r.name, isFolder: true, hidden: r.hidden, opacity: r.opacity,
                                                 layers: flatten(f.rows, hidden: false, opacity: 1).map(Self.layer)))
                } else {
                    unassigned.append(Unassigned(name: r.name, isFolder: false, hidden: r.hidden, opacity: r.opacity,
                                                 layers: [Self.layer((r.name, false, 1, r.pixels))]))
                }
            }
            self.groups = groups
            return
        }
        for r in rows {
            if let f = r.folder {
                if let l = loose { raw.append(l); loose = nil }
                raw.append((r.name, r.hidden, r.opacity, f.expanded, flatten(f.rows, hidden: false, opacity: 1)))
            } else {
                if loose == nil { loose = (r.name, false, 1, true, []) }
                loose?.layers.append((r.name, r.hidden, r.opacity, r.pixels))
            }
        }
        if let l = loose { raw.append(l) }
        // Never more than the limit: the lowest are merged into the last kept.
        var merged = 0
        if raw.count > ColorGroups.limit {
            let extra = raw[ColorGroups.limit...]
            merged = extra.count
            raw = Array(raw[..<ColorGroups.limit])
            for e in extra {
                raw[raw.count - 1].layers += e.layers.map { l in
                    (l.name, l.hidden || e.hidden, l.opacity * e.opacity, l.pixels)
                }
            }
        }
        self.merged = merged

        var used: [[Float]] = []
        groups = raw.enumerated().map { gi, g in
            var mean = SIMD3<Double>(0, 0, 0), weight = 0.0
            let layers = g.layers.map { l -> Layer in
                guard let px = l.pixels else { return Layer(name: l.name, hidden: l.hidden, opacity: l.opacity, pixels: nil) }
                let opaque = Coverage.isOpaque(px.rgba)
                let cov = Coverage.coverage(straight: px.rgba, opaque: opaque)
                if let c = Coverage.meanColor(straight: px.rgba, opaque: opaque) {
                    let w = Double(cov.reduce(0) { $0 + Int($1) }) + 1
                    mean += SIMD3<Double>(Double(c.x), Double(c.y), Double(c.z)) * w
                    weight += w
                }
                var out = px
                out.rgba = cov
                return Layer(name: l.name, hidden: l.hidden, opacity: l.opacity, pixels: out)
            }
            var color: SIMD3<Float>
            if weight > 0 {
                let m = mean / weight
                color = SIMD3<Float>(Float(m.x), Float(m.y), Float(m.z))
            } else {
                let c = ColorGroups.nextColor(after: used)
                color = SIMD3<Float>(c[0], c[1], c[2])
            }
            used.append([color.x, color.y, color.z])
            let name = g.name.isEmpty ? ColorGroups.defaultName(gi) : g.name
            return Group(name: name, hidden: g.hidden, opacity: g.opacity, expanded: g.expanded, color: color,
                         layers: layers)
        }
    }

    /// A layer of a file with hex-named groups: its pixels as coverage.
    private static func layer(_ l: (name: String, hidden: Bool, opacity: Float, pixels: PSDPicture.Pixels?)) -> Layer {
        guard var px = l.pixels else { return Layer(name: l.name, hidden: l.hidden, opacity: l.opacity, pixels: nil) }
        px.rgba = Coverage.coverage(straight: px.rgba, opaque: Coverage.isOpaque(px.rgba))
        return Layer(name: l.name, hidden: l.hidden, opacity: l.opacity, pixels: px)
    }

    /// A layer's straight RGBA inside the whole picture.
    private static func cropped(_ p: PSDPicture.Pixels, width: Int, height: Int) -> [UInt8] {
        let x0 = max(p.left, 0), y0 = max(p.top, 0)
        let x1 = min(p.left + p.width, width), y1 = min(p.top + p.height, height)
        guard x1 > x0, y1 > y0 else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity((x1 - x0) * (y1 - y0) * 4)
        for y in y0..<y1 {
            let src = ((y - p.top) * p.width + (x0 - p.left)) * 4
            out += p.rgba[src..<(src + (x1 - x0) * 4)]
        }
        return out
    }
}

/// A flood fill: the region a tap would fill on the open layer's ink. No tool
/// uses it now (Fill is the selection's); kept, with its tests, for a fill
/// of a closed shape.
enum FloodFill {
    struct Region: Equatable {
        /// How much of each pixel to cover (0 or 255), `width` x `height`,
        /// rows top down, its top left at canvas pixel (x, y).
        var mask: [UInt8]
        var x: Int
        var y: Int
        var width: Int
        var height: Int
    }

    /// The pixels reachable from `seed` (4-connected) through pixels the
    /// ink covers less than `threshold`, then grown by `grow` pixels so the
    /// fill tucks under the soft edge of the lines round it. Nil when the
    /// seed is outside the canvas or on ink.
    static func region(coverage: [UInt8], width: Int, height: Int, seed: (x: Int, y: Int),
                       threshold: UInt8 = 128, grow: Int = 2) -> Region? {
        guard width > 0, height > 0, coverage.count >= width * height,
              seed.x >= 0, seed.y >= 0, seed.x < width, seed.y < height,
              coverage[seed.y * width + seed.x] < threshold else { return nil }
        var filled = [Bool](repeating: false, count: width * height)
        var x0 = seed.x, x1 = seed.x, y0 = seed.y, y1 = seed.y
        coverage.withUnsafeBufferPointer { cov in
            filled.withUnsafeMutableBufferPointer { fill in
                func open(_ i: Int) -> Bool { !fill[i] && cov[i] < threshold }
                // Scanlines: fill a run, then look for runs above and below it.
                var stack: [(Int, Int)] = [(seed.x, seed.y)]
                while let (sx, sy) = stack.popLast() {
                    let row = sy * width
                    guard open(row + sx) else { continue }
                    var l = sx, r = sx
                    while l > 0, open(row + l - 1) { l -= 1 }
                    while r < width - 1, open(row + r + 1) { r += 1 }
                    for x in l...r { fill[row + x] = true }
                    x0 = min(x0, l); x1 = max(x1, r); y0 = min(y0, sy); y1 = max(y1, sy)
                    for ny in [sy - 1, sy + 1] where ny >= 0 && ny < height {
                        let nrow = ny * width
                        var x = l
                        while x <= r {
                            if open(nrow + x) {
                                stack.append((x, ny))
                                while x <= r, open(nrow + x) { x += 1 }
                            }
                            x += 1
                        }
                    }
                }
            }
        }
        // The bounds, grown, then the region grown within them (a square
        // reach, across then down).
        let g = max(grow, 0)
        let bx0 = max(x0 - g, 0), by0 = max(y0 - g, 0)
        let bx1 = min(x1 + g, width - 1), by1 = min(y1 + g, height - 1)
        let w = bx1 - bx0 + 1, h = by1 - by0 + 1
        var mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let src = (by0 + y) * width + bx0
            for x in 0..<w where filled[src + x] { mask[y * w + x] = 255 }
        }
        if g > 0 {
            var across = mask
            for y in 0..<h {
                var last = -g - 1
                for x in 0..<w { if mask[y * w + x] != 0 { last = x }; if x - last <= g { across[y * w + x] = 255 } }
                last = w + g + 1
                for x in stride(from: w - 1, through: 0, by: -1) {
                    if mask[y * w + x] != 0 { last = x }
                    if last - x <= g { across[y * w + x] = 255 }
                }
            }
            mask = across
            for x in 0..<w {
                var last = -g - 1
                for y in 0..<h { if across[y * w + x] != 0 { last = y }; if y - last <= g { mask[y * w + x] = 255 } }
                last = h + g + 1
                for y in stride(from: h - 1, through: 0, by: -1) {
                    if across[y * w + x] != 0 { last = y }
                    if last - y <= g { mask[y * w + x] = 255 }
                }
            }
        }
        return Region(mask: mask, x: bx0, y: by0, width: w, height: h)
    }
}

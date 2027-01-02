// Tests ProjectFiles.swift (coverage, composites, the Photoshop import's
// color groups, print sizes) on any platform. Run: make projectfiles
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
func px(_ w: Int, _ h: Int, _ rgba: [UInt8], left: Int = 0, top: Int = 0) -> PSDPicture.Pixels {
    PSDPicture.Pixels(left: left, top: top, width: w, height: h,
                      rgba: Array((0..<(w * h)).flatMap { _ in rgba }))
}
func layer(_ name: String, _ p: PSDPicture.Pixels?, hidden: Bool = false) -> PSDPicture.Row {
    PSDPicture.Row(name: name, hidden: hidden, opacity: 1, folder: nil, pixels: p)
}
func folder(_ name: String, _ rows: [PSDPicture.Row], opacity: Float = 1) -> PSDPicture.Row {
    PSDPicture.Row(name: name, hidden: false, opacity: opacity, folder: PSDPicture.Folder(expanded: true, rows: rows), pixels: nil)
}

// Coverage: a clear layer's alpha; an opaque layer's darkness.
check(Coverage.coverage(straight: [200, 10, 10, 128], opaque: false) == [128], "clear layer covers by alpha")
check(Coverage.coverage(straight: [255, 255, 255, 255, 0, 0, 0, 255, 255, 0, 0, 255], opaque: true) == [0, 255, 255],
      "opaque layer covers by darkness")
check(Coverage.isOpaque([1, 2, 3, 255]) && !Coverage.isOpaque([1, 2, 3, 254]), "opacity test")
check(Coverage.rgba([0, 200]) == [0, 0, 0, 0, 0, 0, 0, 200], "black ink picture")
check(Coverage.combine([([128], 1), ([128], 1)], count: 1) == [192], "ink over ink")
check(Coverage.film([255, 0]) == [0, 0, 0, 255, 255, 255, 255, 255], "film is black where it prints")

// Separations, bottom first: a lower group everywhere, an upper one at
// pixel 1 fully and pixel 2 half.
let lower: [UInt8] = [255, 255, 255, 0], upper: [UInt8] = [0, 255, 128, 0]
let knock = Coverage.separations([lower, upper], mode: .subtractive)
check(knock[1] == upper, "subtractive: the top film is its own")
check(knock[0] == [255, 0, 127, 0], "subtractive: the lower film leaves out what prints above")
let build = Coverage.separations([lower, upper], mode: .additive)
check(build[1] == upper, "additive: the top film is its own")
check(build[0] == [255, 255, 255, 0], "additive: the lower film holds what prints above")
let build2 = Coverage.separations([[0, 0, 0, 0], upper], mode: .additive)
check(build2[0] == upper, "additive: an empty lower group still prints under the upper")
check(Coverage.separations([lower, upper], mode: .unchanged) == [lower, upper], "unchanged: each its own")
let three = Coverage.separations([[255], [255], [255]], mode: .subtractive)
check(three == [[0], [0], [255]], "subtractive: only the top prints where all three would")

// Composite: white canvas, then a red group fully, then half a blue.
let comp = Coverage.composite([([255, 255], SIMD3(1, 0, 0), 1), ([0, 255], SIMD3(0, 0, 1), 0.5)],
                              canvas: SIMD3(1, 1, 1), count: 2)
check(Array(comp[0..<4]) == [255, 0, 0, 255], "red over white")
check(Array(comp[4..<8]) == [128, 0, 128, 255], "half blue over red")
let clear = Coverage.composite([([128], SIMD3(0, 0, 0), 1)], canvas: nil, count: 1)
check(clear == [0, 0, 0, 128], "no canvas: premultiplied ink alone")

// A layer's levels, curve and threshold. Coverage 255 is black (tone 0).
do {
    check(LayerTone().isNeutral && LayerTone().trimmed == nil, "nothing set changes nothing")
    check(LayerTone().bytes() == (0...255).map { UInt8($0) }, "the identity, exactly")
    check(LayerTone(levels: LayerTone.Levels(), curve: LayerTone.straight).trimmed == nil, "neutral parts are dropped")
    // Levels: tones at the black point and darker are solid, at the white
    // point and lighter gone; halfway between, half.
    let l = LayerTone(levels: LayerTone.Levels(black: 51.0 / 255, gamma: 1, white: 153.0 / 255)).bytes()
    check(l[255] == 255 && l[204] == 255 && l[102] == 0 && l[1] == 0 && l[0] == 0, "levels: the ends")
    check(l[153] == 128 || l[153] == 127, "levels: halfway \(l[153])")
    let light = LayerTone(levels: LayerTone.Levels(black: 0, gamma: 2, white: 1)).bytes()
    check(light[128] < 90 && light[255] == 255 && light[0] == 0, "gamma over 1 lightens: \(light[128])")
    let dark = LayerTone(levels: LayerTone.Levels(black: 0, gamma: 0.5, white: 1)).bytes()
    check(dark[128] > 180, "gamma under 1 darkens: \(dark[128])")
    let crossed = LayerTone.Levels(black: 0.8, gamma: 1, white: 0.2)
    check(crossed.tone(0.9) == 1 && crossed.tone(0.5) == 0, "crossed ends stay finite")
    // Threshold: darker than it is solid, the rest bare.
    let h = LayerTone(threshold: LayerTone.usualThreshold).bytes()
    check(Set(h) == [0, 255] && h[127] == 0 && h[128] == 255, "threshold splits at 128: \(h[127]) \(h[128])")
    let all = LayerTone(threshold: 1).bytes()
    check(all[0] == 0 && all[1] == 255, "threshold at the top: every mark solid, bare paper bare")
    // A curve goes through its points, and rises all the way when they do.
    let pts = [LayerTone.Point(x: 0, y: 0), LayerTone.Point(x: 0.2, y: 0.05), LayerTone.Point(x: 0.25, y: 0.7),
               LayerTone.Point(x: 1, y: 1)]
    for p in pts { check(abs(LayerTone.value(of: pts, at: p.x) - p.y) < 1e-4, "through \(p)") }
    let ys = (0...500).map { LayerTone.value(of: pts, at: Float($0) / 500) }
    check(zip(ys, ys.dropFirst()).allSatisfy { $0 <= $1 + 1e-5 }, "a rising curve never dips")
    check(ys.allSatisfy { $0 >= 0 && $0 <= 1 }, "and stays in range")
    check(abs(LayerTone.value(of: LayerTone.straight, at: 0.37) - 0.37) < 1e-5, "straight")
    let bump = [LayerTone.Point(x: 0, y: 0), LayerTone.Point(x: 0.5, y: 1), LayerTone.Point(x: 1, y: 0)]
    check((0...100).allSatisfy { LayerTone.value(of: bump, at: Float($0) / 100) <= 1 }, "a hump stops at its top")
    let inverted = LayerTone(curve: [LayerTone.Point(x: 0, y: 1), LayerTone.Point(x: 1, y: 0)]).bytes()
    check(inverted[255] == 0 && inverted[0] == 0 && inverted[1] > 250, "inverted: bare paper still stays bare")
    // One after another: the threshold works on what the levels leave.
    let both = LayerTone(levels: LayerTone.Levels(black: 0.5, gamma: 1, white: 1), threshold: 0.5).bytes()
    check(both[255 - 180] == 255 && both[255 - 200] == 0, "levels, then the threshold")
    var c: [UInt8] = [0, 100, 200]
    Coverage.tone(&c, nil)
    check(c == [0, 100, 200], "no tone")
    Coverage.tone(&c, LayerTone(threshold: LayerTone.usualThreshold))
    check(c == [0, 0, 255], "coverage through the threshold: \(c)")
    let hist = LayerTone.histogram([0, 0, 255, 255, 1, 128])
    check(hist[0] == 2 && hist[254] == 1 && hist[127] == 1 && hist.reduce(0, +) == 4, "histogram of tones, bare paper left out")
    // Kept and read back; a layer saved before there were any has none.
    let kept = LayerTone(levels: LayerTone.Levels(black: 0.1, gamma: 1.4, white: 0.9), curve: pts, threshold: 0.3)
    let back = (try? JSONEncoder().encode(kept)).flatMap { try? JSONDecoder().decode(LayerTone.self, from: $0) }
    check(back == kept, "kept and read back")
}

// Import: folders become groups, loose runs a group each, past five
// merged into the fifth; a plain bottom layer is the canvas.
let red = px(2, 2, [220, 30, 30, 255]), redSome = px(1, 1, [220, 30, 30, 200], left: 1, top: 1)
let cream = px(2, 2, [250, 240, 220, 255])
let pic = PSDPicture(width: 2, height: 2, rows: [
    folder("Red", [layer("a", redSome), folder("inner", [layer("b", redSome)], opacity: 0.5)]),
    layer("loose 1", redSome), layer("loose 2", nil),
    folder("B", [layer("c", redSome)]), folder("C", []), folder("D", [layer("d", nil)]),
    folder("E", [layer("e", redSome)]),
    layer("Canvas", cream),
], hadBlendModes: false)
let plan = PSDImportPlan(pic)
check(plan.groups.map(\.name) == ["Red", "loose 1", "B", "C", "D"], "groups: \(plan.groups.map(\.name))")
check(plan.merged == 1, "one group merged")
check(plan.groups[4].layers.map(\.name) == ["d", "e"], "E's layers merged into D")
check(plan.groups[0].layers.map(\.name) == ["a", "b"] && plan.groups[0].layers[1].opacity == 0.5,
      "inner folder flattened with its opacity")
check(plan.groups[1].layers.count == 2, "loose run is one group")
if let c = plan.canvas { check(abs(c.x - 250 / 255) < 0.01 && abs(c.z - 220 / 255) < 0.01, "canvas color") } else {
    check(false, "canvas found")
}
let g0 = plan.groups[0].color
check(abs(g0.x - 220 / 255) < 0.02 && abs(g0.y - 30 / 255) < 0.02, "group takes its marks' color: \(g0)")
check(plan.groups[0].layers[0].pixels?.rgba == [200], "layer pixels become coverage")
check(plan.groups[3].layers.isEmpty, "empty folder stays a group")
// An opaque scan in a group: covered by darkness, colored black.
let scan = PSDPicture(width: 2, height: 1, rows: [layer("scan", px(2, 1, [255, 255, 255, 255]))], hadBlendModes: false)
let scanPlan = PSDImportPlan(scan)
check(scanPlan.canvas != nil && scanPlan.groups.isEmpty, "a plain white file is canvas only")
let ink = PSDPicture(width: 2, height: 1, rows: [layer("scan", PSDPicture.Pixels(left: 0, top: 0, width: 2, height: 1,
    rgba: [255, 255, 255, 255, 20, 20, 20, 255]))], hadBlendModes: false)
let inkPlan = PSDImportPlan(ink)
check(inkPlan.groups.count == 1 && inkPlan.groups[0].layers[0].pixels?.rgba == [0, 235], "opaque scan by darkness")
check(inkPlan.groups[0].color.x < 0.1, "scan ink is dark")

// Hex-named groups: names written and read back.
check(ColorGroups.hex(SIMD3(216 / 255, 56 / 255, 46 / 255)) == "#D8382E", ColorGroups.hex(SIMD3(216 / 255, 56 / 255, 46 / 255)))
check(ColorGroups.exportName("Color 2", color: SIMD3(1, 0, 0)) == "#FF0000", "a default name: the hex alone")
check(ColorGroups.exportName("Shadows", color: SIMD3(0, 0, 1)) == "#0000FF Shadows", "an own name follows the hex")
check(ColorGroups.exportName("#00FF00", color: SIMD3(0, 0, 1)) == "#0000FF", "an old hex name is replaced")
if let h = ColorGroups.parseHex(" #d8382e Shadows ") {
    check(abs(h.color.x - 216 / 255) < 0.001 && abs(h.color.z - 46 / 255) < 0.001 && h.rest == "Shadows", "hex parsed")
} else { check(false, "hex with a name parses") }
check(ColorGroups.parseHex("#D8382E")?.rest == "", "hex alone parses")
for bad in ["D8382E", "#D8382", "#D8382EX", "#GG0000", "Red", "# D8382E", ""] {
    check(ColorGroups.parseHex(bad) == nil, "not a hex name: \(bad)")
}
// A file with hex-named folders: those are the groups, in their colors;
// other folders and loose layers are unassigned; past five, the rest too.
let hexPic = PSDPicture(width: 2, height: 2, rows: [
    layer("sketch", redSome),
    folder("#FF0000", [layer("a", redSome), folder("inner", [layer("b", redSome)], opacity: 0.5)]),
    folder("Notes", [layer("n", redSome)]),
    folder("#0000FF Sky", [layer("c", nil)]),
    folder("#000001", []), folder("#000002", []), folder("#000003", []), folder("#000004", [layer("x", nil)]),
    layer("Canvas", cream),
], hadBlendModes: false)
let hexPlan = PSDImportPlan(hexPic)
check(hexPlan.hexNamed && hexPlan.merged == 0, "hex mode, nothing merged")
check(hexPlan.groups.map(\.name) == ["Color 1", "Sky", "Color 3", "Color 4", "Color 5"], "hex groups: \(hexPlan.groups.map(\.name))")
check(hexPlan.groups[0].color == SIMD3(1, 0, 0) && hexPlan.groups[1].color == SIMD3(0, 0, 1), "exact hex colors")
check(hexPlan.groups[0].layers.map(\.name) == ["a", "b"] && hexPlan.groups[0].layers[1].opacity == 0.5, "flattened")
check(hexPlan.groups[0].layers[0].pixels?.rgba == [200], "hex group pixels become coverage")
check(hexPlan.unassigned.map(\.name) == ["sketch", "Notes", "#000004"], "unassigned: \(hexPlan.unassigned.map(\.name))")
check(hexPlan.unassigned.map(\.isFolder) == [false, true, true], "loose layer vs folders")
check(hexPlan.unassigned[0].layers.first?.pixels?.rgba == [200], "unassigned pixels become coverage")
check(hexPlan.canvas != nil, "canvas still found")
check(hexPlan.allLayers.map(\.name) == ["a", "b", "c", "sketch", "n", "x"], "all layers: \(hexPlan.allLayers.map(\.name))")
// A plain file is never hex-named, and has nothing unassigned.
check(!plan.hexNamed && plan.unassigned.isEmpty, "legacy plan unchanged")

// Placing a layer's coverage in the whole picture.
check(Coverage.placed(PSDPicture.Pixels(left: 1, top: 0, width: 2, height: 1, rgba: [9, 8]), coverage: [9, 8],
                      width: 2, height: 1) == [0, 9], "placed and cut off")

// Print sizes.
check(PrintSize.describe(width: 2550, height: 3300, dpi: 300, units: .inches) == "8.5 × 11 in · 300 dpi",
      PrintSize.describe(width: 2550, height: 3300, dpi: 300, units: .inches))
check(PrintSize.length(2550, dpi: 300, units: .centimeters) == "21.59", PrintSize.length(2550, dpi: 300, units: .centimeters))
check(PrintSize.length(2559, dpi: 300, units: .inches) == "8.53", "two decimals")
check(PrintSize.length(2401, dpi: 300, units: .inches) == "8", "rounds to hundredths: \(PrintSize.length(2401, dpi: 300, units: .inches))")
check(PrintSize.pixels(21.59, .centimeters, dpi: 300) == 2550, "cm to pixels")
check(ColorGroups.nextColor(after: [ColorGroups.starting[0]]) == ColorGroups.starting[1], "next color")

// Fill: a ring of ink 10 x 10, its inside filled and grown by 1 under the
// ring; outside the ring the rest of the canvas; on the ink, nothing.
do {
    let w = 14, h = 12
    var cov = [UInt8](repeating: 0, count: w * h)
    for y in 1...10 { for x in 2...11 where y == 1 || y == 10 || x == 2 || x == 11 { cov[y * w + x] = 255 } }
    let inside = FloodFill.region(coverage: cov, width: w, height: h, seed: (6, 5), grow: 1)
    check(inside.map { ($0.x, $0.y, $0.width, $0.height) } ?? (0, 0, 0, 0) == (2, 1, 10, 10), "fill inside the ring: its bounds")
    check(inside?.mask.allSatisfy { $0 == 255 } == true, "grown to the ring's middle")
    let tight = FloodFill.region(coverage: cov, width: w, height: h, seed: (6, 5), grow: 0)
    check(tight?.mask.filter { $0 == 255 }.count == 64, "8 x 8 inside")
    let outside = FloodFill.region(coverage: cov, width: w, height: h, seed: (0, 0), grow: 0)
    check(outside?.mask.filter { $0 == 255 }.count == w * h - 100, "outside: all but the ring and its inside")
    check(FloodFill.region(coverage: cov, width: w, height: h, seed: (2, 5)) == nil, "on ink: nothing")
    // A gap in the ring lets the fill out.
    cov[1 * w + 6] = 0
    let leak = FloodFill.region(coverage: cov, width: w, height: h, seed: (6, 5), grow: 0)
    check(leak?.mask.filter { $0 == 255 }.count == w * h - 35, "a gap: the fill runs out (all but the 35 ink pixels left of the ring)")
}

// The page turned on the screen: new text and images come in upright.
do {
    let quarter = Float.pi / 2, degree = Float.pi / 180
    check([0, 30, 44, 46, 90, 134, 136, 180, -180, 226, 270, -90, -44, 360, 450].map { PageTurn.quarters($0 * degree) }
        == [0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 0, 0, 1], "the nearest quarter")
    for q in 0..<4 {
        let turn = Float(q) * quarter + 10 * degree, up = PageTurn.upright(turn)
        // Its own right, on the page and then on the screen: right again.
        let seen = PageTurn.rotated(PageTurn.rotated(SIMD2<Float>(1, 0), by: up), by: Float(q) * quarter)
        check(abs(seen.x - 1) < 1e-5 && abs(seen.y) < 1e-5, "upright at \(q) quarters: \(seen)")
        check(abs(up) <= Float.pi, "a turn of at most half")
    }
    let page = SIMD2<Float>(3300, 5100), middle = SIMD2<Float>(1000, 2000)
    check(PageTurn.size(page, at: -quarter) == SIMD2<Float>(5100, 3300), "on its side")
    check(PageTurn.size(page, at: .pi) == page, "upside down, as wide")
    // A box as wide as the page along its own width has its middle halfway.
    for r in [0, quarter, .pi, -quarter] as [Float] {
        let wide = PageTurn.size(page, at: r).x
        let c = PageTurn.fromEdge(middle, width: wide, rotation: r, page: page)
        let side = PageTurn.quarters(r) % 2 == 1
        check(c == (side ? SIMD2<Float>(middle.x, 2550) : SIMD2<Float>(1650, middle.y)), "across the page at \(r)")
        // A narrower one starts where its lines do.
        let n = PageTurn.fromEdge(middle, width: 1000, rotation: r, page: page) ?? middle
        let start = n + PageTurn.rotated(SIMD2<Float>(-500, 0), by: r)
        let edge: Float = r == 0 ? start.x : r == quarter ? start.y : r == .pi ? page.x - start.x : page.y - start.y
        check(abs(edge) < 0.01, "starts at the page's edge at \(r): \(start)")
    }
    check(PageTurn.fromEdge(middle, width: 1000, rotation: 0.3, page: page) == nil, "askew: left alone")
}

if failures == 0 { print("projectfiles: OK") } else { print("projectfiles: \(failures) failed"); exit(1) }

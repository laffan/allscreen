// Exercise command ordering, sparse snapshots and ping-pong textures through
// the same Renderer used on iPad. Compare the composited RGBA pixels exactly.
import AppKit
import ImageIO
import MetalKit

guard let device = MTLCreateSystemDefaultDevice(), device.readWriteTextureSupport == .tier2 else {
    print("Offscreen renderer execution skipped: this host has no tier-2 Metal device.")
    exit(0)
}
let queue = device.makeCommandQueue()!
let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
let renderer = Renderer(device: device, commandQueue: queue, library: library)!
precondition(renderer.setupError == nil, renderer.setupError ?? "")
let view = MTKView(frame: .zero, device: device)
// Every stroke the same brush: pictures of a stroke drawn twice must agree.
renderer.newSeed = { 0.37 }
view.isPaused = true
view.autoResizeDrawable = false
let width = 151, height = 77  // partial 16px tiles and partial 64px undo blocks
view.drawableSize = CGSize(width: width, height: height)
// Stylus timestamps share the renderer's clock (strokes are recorded in
// document time for redraws).
var clock = CACurrentMediaTime()
renderer.wallClock = { clock }

/// The composited canvas, RGBA, at its current size (a redraw in progress
/// is run to completion first).
func image(after seconds: Double = 0) -> [UInt8] {
    clock += seconds
    renderer.draw(in: view, at: clock)
    while renderer.isRedrawing { renderer.draw(in: view, at: clock) }
    // Flowing ink recomposites at 30 Hz; show the latest state before reading.
    if renderer.hasDeferredComposite { renderer.draw(in: view, at: clock) }
    let w = renderer.canvasWidth, h = renderer.canvasHeight
    let rowBytes = (w * 4 + 255) / 256 * 256
    let pixels = device.makeBuffer(length: rowBytes * h, options: .storageModeShared)!
    let cb = queue.makeCommandBuffer()!
    let blit = cb.makeBlitCommandEncoder()!
    blit.copy(from: renderer.display, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: w, height: h, depth: 1), to: pixels, destinationOffset: 0,
              destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
    blit.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    precondition(cb.status == .completed, "Metal readback failed")
    let p = pixels.contents().assumingMemoryBound(to: UInt8.self)
    var data: [UInt8] = []
    for y in 0..<h { data += UnsafeBufferPointer(start: p + y * rowBytes, count: w * 4) }
    return data
}

/// Mean absolute difference per channel (0...255), b averaged 2 x 2 first
/// when it is twice the size of a.
func meanDifference(_ a: [UInt8], _ b: [UInt8], downsample: Int = 1) -> Double {
    let bw = width * downsample
    var sum = 0.0
    for y in 0..<height {
        for x in 0..<width {
            for c in 0..<3 {
                var v = 0.0
                for j in 0..<downsample {
                    for i in 0..<downsample { v += Double(b[4 * ((y * downsample + j) * bw + x * downsample + i) + c]) }
                }
                sum += abs(Double(a[4 * (y * width + x) + c]) - v / Double(downsample * downsample))
            }
        }
    }
    return sum / Double(width * height * 3)
}

/// The same picture: the composite dithers wet paint afresh each frame, so
/// a level or two either way is the same.
func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    let most = zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    if most > 2 { print("largest difference \(most) levels") }
    return a.count == b.count && most <= 2
}

func stroke(_ tool: ToolKind, _ a: SIMD2<Float>, _ b: SIMD2<Float>) {
    renderer.tool = ToolState(kind: tool, radius: tool == .pencil ? 5 : 9, load: 1,
                              water: 0.8, color: SIMD3(0.02, 0.08, 0.25))
    func point(_ i: Int) -> StylusSample {
        StylusSample(position: a + (b - a) * Float(i) / 24, force: 0.45, altitude: 1.4,
                     azimuth: SIMD2(1, 0), timestamp: clock - Double(24 - i) / 240)
    }
    renderer.strokeBegan(point(0))
    for i in 1..<24 { renderer.strokeMoved(point(i)) }
    renderer.strokeEnded(point(24))
}

func first() { stroke(.pencil, SIMD2(12, 6), SIMD2(105, 54)) }
func second() { stroke(.pencil, SIMD2(115, 4), SIMD2(10, 71)) }

let paper = image()
first()
let a = image()
precondition(a != paper, "first stroke produced no mark")
renderer.clear()
first()
second()
let both = image()
precondition(both != a && both != paper)
renderer.undo()
precondition(image() == a, "undo B failed to preserve A from the same frame")
renderer.undo()
precondition(image() == paper, "second undo failed to restore paper")

stroke(.ink, SIMD2(22, 33), SIMD2(149, 60))
let atLift = image()
let wet = image(after: 1.0 / 60)
precondition(wet != atLift, "wet stroke did not move after lift")
second()
_ = image()
for _ in 0..<5 { _ = image(after: 1.0 / 60) }
renderer.undo()
precondition(same(image(), wet), "undo lost wet ink or its dry stain")

stroke(.oil, SIMD2(140, 42), SIMD2(73, 55))
let mixed = image()
renderer.dryAll()
precondition(image() != mixed, "Dry failed to bake mixed wet media")
renderer.undo()
precondition(same(image(), mixed), "undo Dry failed to restore mixed media")
renderer.undo()
precondition(same(image(), wet), "undo oil failed to restore the underlying wash")

// The paper changes under the marks and can change back.
renderer.dryAll()
let dried = image()
renderer.setSurface(.graph)
let graphMarks = image()
// The canvas shows the print, the marks alone, whatever the paper.
precondition(same(graphMarks, dried), "the paper shows through the print")
renderer.setSurface(.flat)
precondition(image() == dried, "switching the paper back changed the marks")
renderer.setSurface(.graph)
renderer.clear()
let graph = image()
precondition(same(graph, paper) && graph != graphMarks, "clear left marks")
first()
renderer.clear()
precondition(image() == graph, "clear must follow queued drawing")
renderer.undo()
precondition(image(after: 1.0 / 30) == graph, "stale feedback revived a cleared stroke")
// Deliver a large graphite scribble before a single refresh. Only the last
// segment reaches the bottom-right region, after the former 4096-dab cap.
renderer.tool = ToolState(kind: .pencil, radius: 1.2, load: 1, color: SIMD3(repeating: 0))
func burstPoint(_ x: Float, _ y: Float, _ tick: Int) -> StylusSample {
    StylusSample(position: SIMD2(x, y), force: 0.62, altitude: 1.5,
                 azimuth: SIMD2(1, 0), timestamp: clock + Double(tick) / 240)
}
renderer.strokeBegan(burstPoint(8, 9, 0))
for i in 1...40 {
    renderer.strokeMoved(burstPoint(i.isMultiple(of: 2) ? 8 : 100, 9, i))
}
renderer.strokeEnded(burstPoint(148, 73, 41))
let burst = image(after: 41.0 / 240)
var tailVisible = false
for y in 67..<75 {
    for x in 134..<149 {
        let i = 4 * (y * width + x)
        if Int(graph[i]) - Int(burst[i]) > 40 { tailVisible = true }
    }
}
precondition(tailVisible, "batched GPU input lost the end of a long pencil stroke")
// Redraw from the recorded strokes: at the same size the drawing comes
// back (timing differs from the live frames, so not bit for bit); at twice
// the size it matches after a 2 x 2 average.
renderer.clear()
let blankFlat = image()
stroke(.pencil, SIMD2(12, 6), SIMD2(105, 54))
stroke(.ink, SIMD2(22, 33), SIMD2(149, 60))
stroke(.oil, SIMD2(140, 42), SIMD2(73, 55))
for _ in 0..<900 { _ = image(after: 1.0 / 60) }
let drawn = image()
precondition(meanDifference(blankFlat, drawn) > 2, "the drawing for the redraw check is missing")
renderer.load(renderer.document)
for _ in 0..<900 { _ = image(after: 1.0 / 60) }    // anything still wet dries as before
let redrawn = image()
let sameSize = meanDifference(drawn, redrawn)
precondition(renderer.canvasWidth == width && sameSize < 6, "redraw at the same size differs by \(sameSize)")
renderer.document.setScale(2)
renderer.load(renderer.document)
for _ in 0..<900 { _ = image(after: 1.0 / 60) }
let doubled = image()
precondition(renderer.canvasWidth == 2 * width && renderer.canvasHeight == 2 * height, "resize did not double the canvas")
let twice = meanDifference(drawn, doubled, downsample: 2)
precondition(twice < 10, "redraw at twice the size differs by \(twice) after averaging")
print("Redraw: \(String(format: "%.2f", sameSize)) levels at the same size, \(String(format: "%.2f", twice)) at 2x (averaged)")
_ = renderer.newDocument(scale: 1, name: "Check")
_ = image()
precondition(renderer.canvasWidth == width, "a new 1x document restores the screen-sized canvas")

// Export: the empty canvas is fully transparent; a pencil mark is not.
func exported(transparent: Bool) -> Data? {
    var result: Data?
    var done = false
    renderer.export(transparent: transparent) { result = $0; done = true }
    _ = image()
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return result
}
func alphaRange(_ png: Data) -> (min: UInt8, max: UInt8) {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                              bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = ctx.data else { preconditionFailure("exported PNG did not decode") }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let p = data.assumingMemoryBound(to: UInt8.self)
    var lo: UInt8 = 255, hi: UInt8 = 0
    for i in 0..<(img.width * img.height) { lo = min(lo, p[4 * i + 3]); hi = max(hi, p[4 * i + 3]) }
    return (lo, hi)
}
renderer.clear()
guard let blank = exported(transparent: true) else { preconditionFailure("PNG export failed") }
precondition(alphaRange(blank).max == 0, "transparent export of an empty canvas is not transparent")
precondition(exported(transparent: false) != nil, "JPEG export failed")
first()
guard let marked = exported(transparent: true) else { preconditionFailure("PNG export failed") }
precondition(alphaRange(marked).max > 200, "pencil missing from the transparent export")
renderer.clear()

// Imported brushes: each stroke builds up afresh (its amounts tagged with
// its own serial), two in the same frame included; undo and a redraw
// bring them back. A round tip at half opacity, no images.
renderer.setSurface(.flat)
renderer.clear()
let plain = image()
let halfTip = BrushTip(id: "check", name: "Check", spacing: 0.1, opacity: 0.5)
func tipStroke(_ a: SIMD2<Float>, _ b: SIMD2<Float>, tip: BrushTip = halfTip, force: Float = 0.8) {
    var t = ToolState(kind: .imported, radius: 9, load: 1, water: 0, color: SIMD3(0.02, 0.02, 0.03))
    t.tip = tip
    renderer.tool = t
    func point(_ i: Int) -> StylusSample {
        StylusSample(position: a + (b - a) * Float(i) / 24, force: force, altitude: 1.4,
                     azimuth: SIMD2(1, 0), timestamp: clock - Double(24 - i) / 240)
    }
    renderer.strokeBegan(point(0))
    for i in 1..<24 { renderer.strokeMoved(point(i)) }
    renderer.strokeEnded(point(24))
}
func red(_ img: [UInt8], _ x: Int, _ y: Int) -> Int { Int(img[4 * (y * width + x)]) }
tipStroke(SIMD2(10, 38), SIMD2(140, 38))
let across = image()
precondition(red(plain, 75, 38) - red(across, 75, 38) > 40, "the imported stroke left no mark")
// Back over itself, the same stroke stays at its opacity.
tipStroke(SIMD2(75, 8), SIMD2(75, 70))
let crossed = image()
precondition(red(across, 75, 38) - red(crossed, 75, 38) > 20, "a second imported stroke did not build over the first")
precondition(abs(red(crossed, 75, 20) - red(across, 40, 38)) <= 3, "the second stroke alone is not as dark as the first")
renderer.undo()
precondition(image() == across, "undo of the second imported stroke changed the first")
renderer.clear()
tipStroke(SIMD2(10, 38), SIMD2(140, 38))
tipStroke(SIMD2(75, 8), SIMD2(75, 70))
let sameFrame = image()
precondition(abs(red(sameFrame, 75, 38) - red(crossed, 75, 38)) <= 3, "two imported strokes in one frame did not each build afresh")
renderer.load(renderer.document)
for _ in 0..<120 { _ = image(after: 1.0 / 60) }
let tipRedrawn = image()
let tipDiff = meanDifference(sameFrame, tipRedrawn)
precondition(tipDiff < 1, "imported strokes redrawn differ by \(tipDiff)")
renderer.clear()

// A fully covered first pass obliterates all information about the
// background. An equal Difference mask should reveal it exactly.
tipStroke(SIMD2(75, 8), SIMD2(75, 70))
let underMask = image()
let solid = BrushTip(id: "solid", settings: ["plotSpacing": .number(0.001)],
                     hasShape: false, hasGrain: false)
var cutout = solid
cutout.pair(with: solid, settings: ["dualBlendMode": .number(6)])
tipStroke(SIMD2(10, 38), SIMD2(140, 38), tip: cutout)
let masked = image()
precondition(abs(red(underMask, 75, 38) - red(masked, 75, 38)) <= 2,
             "Difference lost the previous stroke under a saturated tip")
renderer.undo()
precondition(same(image(), underMask), "dual brush undo did not restore the original")

// Dilution should lighten the result without changing which tip wins
// the Difference blend. Exercise both texture serials across strokes.
renderer.clear()
let wash: [String: BrushSetting] = ["dualBlendMode": .number(6), "renderingRecursiveMixing": .flag(true),
    "dynamicsMix": .number(1), "dynamicsPressureMix": .number(0.3), "plotSpacing": .number(0.001)]
var wetTip = BrushTip(id: "wash", settings: wash, hasShape: false, hasGrain: false)
var weak = solid
weak.maxTransfer = true
weak.opacity = 0.1
wetTip.pair(with: weak, settings: wash)
tipStroke(SIMD2(10, 20), SIMD2(140, 20), tip: wetTip, force: 0.04)
tipStroke(SIMD2(10, 55), SIMD2(140, 55), tip: wetTip, force: 0.45)
let twoLoads = image()
precondition(red(twoLoads, 75, 20) - red(twoLoads, 75, 55) > 55, "wet coverage lost pressure response")
renderer.load(renderer.document)
// The load first clears the display. finishReplay schedules the
// final composite for the following frame.
_ = image()
let wetReplay = image(after: 1.0 / 60)
precondition(meanDifference(twoLoads, wetReplay) < 1, "wet dual stroke changed on replay")
print("Dual brush background, undo, dilution and replay passed")

print("Offscreen renderer passed on \(device.name): same-frame strokes, two undos, drying wet ink and oil, paper changes under existing marks, a long input burst, redraws at 1x and 2x, export, and imported strokes building up, undone and redrawn.")

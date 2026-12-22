// Your own brush files drawn by the iPad's renderer, offscreen, on a
// Metal-capable Mac: one PNG a brush, Procreate's own preview of it over
// the app's stroke at about the same size and path, to set side by side.
//
//   [TIP_STROKE=points.json] [TIP_LEAN=1] [TIP_SIZE=1] [TIP_GLAZE=1] [TIP_DRAG=k]
//   [TIP_SAVED=1] use the imported sliders for every brush in a set
//   tip_preview <default.metallib> <Procreate's images> <out folder> a.brush ...
//
// The images are only read; the brushes are kept in a folder of their own
// that is removed at the end. What it writes is for looking at here: it is
// drawn with Procreate's images, so don't commit it.
import AppKit
import ImageIO
import MetalKit

let args = CommandLine.arguments
guard args.count > 4, let device = MTLCreateSystemDefaultDevice(), device.readWriteTextureSupport == .tier2 else {
    print("Usage: tip_preview <default.metallib> <library> <out> a.brush ... (on a tier-2 Metal device)")
    exit(0)
}
let queue = device.makeCommandQueue()!
let shaders = try device.makeLibrary(URL: URL(fileURLWithPath: args[1]))
let work = FileManager.default.temporaryDirectory.appendingPathComponent("carnet-tip-preview-\(UUID().uuidString)")
let store = ImportedBrushes(folder: work, library: URL(fileURLWithPath: args[2], isDirectory: true))
let out = URL(fileURLWithPath: args[3], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
Renderer.tipImages = { store.images($0) }

let renderer = Renderer(device: device, commandQueue: queue, library: shaders)!
precondition(renderer.setupError == nil, renderer.setupError ?? "")
let view = MTKView(frame: .zero, device: device)
view.isPaused = true
view.autoResizeDrawable = false
// Procreate's previews are 1060 x 324 at 264 ppi, as this canvas is.
let comparison = ProcessInfo.processInfo.environment["TIP_COMPARE"]
let benchNames = ProcessInfo.processInfo.environment["TIP_BENCH"]
let small = comparison == nil && benchNames == nil
let width = small ? 1060 : 2732, height = small ? 324 : 2048
view.drawableSize = CGSize(width: width, height: height)
var clock = CACurrentMediaTime()

func canvas() -> CGImage {
    renderer.draw(in: view, at: clock)
    while renderer.isRedrawing { renderer.draw(in: view, at: clock) }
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
    let data = Data(bytes: pixels.contents(), count: rowBytes * h)
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

// TIP_STROKE: a JSON list of Procreate's preview stroke's points ({x, y,
// t, p}, in its points: drawn at 2x, from the bottom; the Pencil upright),
// read from your own copy of the app; without it, an S of about the same
// shape.
struct PreviewPoint: Decodable { var x, y, t, p: Double }
let previewStroke: [PreviewPoint]? = ProcessInfo.processInfo.environment["TIP_STROKE"].flatMap {
    try? JSONDecoder().decode([PreviewPoint].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
}

func stroke(_ tip: BrushTip, radius: Float, lean: Float?, load: Float) {
    var t = ToolState(kind: .imported, radius: radius, load: load, water: 0, color: SIMD3(0.005, 0.005, 0.006))
    t.tip = tip
    renderer.tool = t
    if let pts = previewStroke, pts.count > 1 {
        let t0 = clock
        func sample(_ q: PreviewPoint) -> StylusSample {
            StylusSample(position: SIMD2(Float(2 * q.x), Float(height) - Float(2 * q.y)), force: Float(q.p),
                         altitude: lean == nil ? .pi / 2 : 1.0,
                         azimuth: lean.map { SIMD2(cos($0), sin($0)) } ?? .zero, timestamp: t0 + q.t)
        }
        renderer.strokeBegan(sample(pts[0]))
        for q in pts.dropFirst().dropLast() { renderer.strokeMoved(sample(q)) }
        renderer.strokeEnded(sample(pts[pts.count - 1]))
        clock = t0 + pts[pts.count - 1].t + 1
        return
    }
    let n = 160
    func point(_ i: Int) -> StylusSample {
        let u = Float(i) / Float(n)
        // Procreate's preview: an S from the left, pressed hardest midway.
        let p = SIMD2<Float>(90 + 880 * u, Float(height) / 2 - 45 * sin(2 * .pi * u))
        return StylusSample(position: p, force: 0.15 + 0.85 * sin(.pi * u), altitude: 0.9,
                            azimuth: SIMD2(0.5, 0.866), timestamp: clock - Double(n - i) / 240)
    }
    renderer.strokeBegan(point(0))
    for i in 1..<n { renderer.strokeMoved(point(i)) }
    renderer.strokeEnded(point(n))
}

// Recreate the reference layout with scripted Pencil input. These are
// estimates, independent of the position and pressure of the user's hand.
func compare(_ mode: String) throws {
    let files = Array(args.dropFirst(4))
    let series = mode == "series"
    let wash = mode == "wash"
    let pressure = mode == "pressure" || wash || series
    let sizes = ProcessInfo.processInfo.environment["TIP_SIZES"]?.split(separator: ",").compactMap { Float($0) }
    guard (series || (pressure ? files.count == 1 : (mode == "crosses" && files.count == 3))),
          sizes == nil || sizes?.count == files.count else {
        print("TIP_COMPARE expects crosses (three brushes), wash or pressure (one) or series (one or more). TIP_SIZES supplies one size per file.")
        exit(2)
    }
    func save(_ name: String) {
        let url = out.appendingPathComponent(name + ".png")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, canvas(), nil)
        precondition(CGImageDestinationFinalize(destination))
        print("Rendered", url.lastPathComponent)
    }
    renderer.newSeed = { StrokeEngine.seed(for: .imported) }
    _ = canvas()
    renderer.clear()
    _ = canvas()
    for (index, file) in files.enumerated() {
        var brush = try store.import(URL(fileURLWithPath: file))[0]
        let entry = store.entry(brush.id)!
        precondition(!entry.lacksShape && !entry.lacksGrain, "Incomplete source library")
        let slider: Float = sizes?[index] ?? (wash ? 0.20 : series ? entry.sizeSlider : [0.29, 0.20, 0.196][index])
        if let sub = entry.second {
            brush.second?.sizeScale = BrushTip.secondScale(slider: slider, first: entry.settings, second: sub.settings)
        }
        let size = BrushTip.diameter(slider: slider, settings: entry.settings)
        var tool = ToolState(kind: .imported, radius: size / 2, load: 1, color: .zero)
        tool.tip = brush
        renderer.tool = tool
        func line(_ y: Float, _ force: Float, _ speed: Float, vertical: Bool = false) {
            let distance: Float = vertical ? (index == 1 ? 370 : 450) : 2030
            let n = Int(distance * 240 / speed)
            let start = clock + 1
            func sample(_ i: Int) -> StylusSample {
                let u = Float(i) / Float(n)
                let xy = vertical ? SIMD2<Float>(700 + 18*u, y + distance*(u - 0.5))
                                  : SIMD2<Float>(380 + distance*u, y + 13*sin(.pi*2*u))
                let p = force * (0.35 + 0.65 * min(1, u * 6)) * (1 + 0.12 * sin(.pi * 2 * u))
                let a: Float = 0.85 + 0.035 * sin(u * 5)
                return StylusSample(position: xy, force: p, altitude: 0.9, azimuth: SIMD2(cos(a), sin(a)),
                                    timestamp: start + Double(u * distance / speed))
            }
            renderer.strokeBegan(sample(0))
            for i in 1..<n {
                let point = sample(i)
                renderer.strokeMoved(point)
                // Deliver coalesced input in bursts to exercise accumulation
                // across dispatches as well as between the two brushes.
                if (series || wash) && i % 8 == 0 {
                    clock = point.timestamp
                    renderer.draw(in: view, at: clock)
                }
            }
            renderer.strokeEnded(sample(n))
            clock = sample(n).timestamp
            _ = canvas()
        }
        if series {
            renderer.clear()
            _ = canvas()
            for row in 0..<4 {
                line(Float(385 + 390 * row), [0.03, 0.095, 0.215, 0.55][row], [900, 1800, 3000, 4800][row])
            }
            save(URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent)
        } else if wash {
            // Classic Watercolor Wash demos at 20% size and full opacity.
            // Leave room for the uncorrected wash at the same settings.
            line(410, 0.04, 900)
            line(950, 0.15, 2200)
            line(1640, 0.55, 4800)
        } else if pressure {
            for row in 0..<4 {
                line(Float(365 + 344 * row), [0.03, 0.12, 0.18, 0.50][row], [1200, 2000, 3500, 4800][row])
            }
        } else {
            let y: Float = [620, 1170, 1700][index]
            let force: Float = [0.28, 0.48, 0.36][index]
            let speed: Float = [3500, 4200, 3500][index]
            line(y, force, speed)
            line(y, force, speed * 0.62, vertical: true)
        }
    }
    if !series { save(mode) }
}

// Two 240 Hz stylus samples per refresh. Wait for the GPU after each
// frame so the times represent this stroke, without queued work.
func benchmark(_ tip: BrushTip, entry e: ImportedBrushes.Entry) {
    renderer.offscreen = true
    renderer.newSeed = { StrokeEngine.seed(for: .imported) }
    var gpu: [Double] = [], cpu: [Double] = []
    var buffer: MTLCommandBuffer?
    renderer.willCommit = { buffer = $0 }
    func frame(_ measured: Bool) {
        buffer = nil
        let start = CACurrentMediaTime()
        renderer.draw(in: view, at: clock)
        let elapsed = 1000 * (CACurrentMediaTime() - start)
        guard let cb = buffer else { return }
        cb.waitUntilCompleted()
        precondition(cb.status == .completed)
        if measured {
            gpu.append(1000 * (cb.gpuEndTime - cb.gpuStartTime))
            cpu.append(elapsed)
        }
    }
    renderer.prepareTip(tip.id)
    frame(false)
    for slider in [e.sizeSlider, max(e.sizeSlider, 0.75)] {
        var brush = tip
        if let second = e.second {
            brush.second?.sizeScale = BrushTip.secondScale(slider: slider, first: e.settings, second: second.settings)
        }
        let diameter = BrushTip.diameter(slider: slider, settings: e.settings)
        var tool = ToolState(kind: .imported, radius: diameter / 2,
                             load: BrushTip.opacityLoad(slider: e.opacitySlider, settings: e.settings), color: .zero)
        tool.tip = brush
        renderer.tool = tool
        gpu = []
        cpu = []
        for pass in 0..<4 {
            renderer.clear()
            clock += 0.5
            frame(false)
            let start = clock
            let samples = 80
            func sample(_ i: Int) -> StylusSample {
                let u = Float(i) / Float(samples)
                return StylusSample(position: SIMD2(320 + u * 2048, 1024 + 180 * sin(2 * Float.pi * u)),
                                    force: 0.22 + 0.44 * sin(Float.pi * u), altitude: 1,
                                    azimuth: SIMD2(0.6, 0.8), timestamp: start + Double(i) / 240)
            }
            renderer.strokeBegan(sample(0))
            for i in stride(from: 2, through: samples, by: 2) {
                renderer.strokeMoved(sample(i - 1))
                if i == samples { renderer.strokeEnded(sample(i)) } else { renderer.strokeMoved(sample(i)) }
                clock = start + Double(i) / 240
                frame(pass != 0)
            }
        }
        func p95(_ times: [Double]) -> Double { times.sorted()[times.count * 95 / 100] }
        precondition(!gpu.isEmpty)
        print(String(format: "%@ %.0f px, %d frames, GPU mean %.3f p95 %.3f ms, CPU mean %.3f p95 %.3f ms",
                     tip.name, diameter, gpu.count, gpu.reduce(0,+) / Double(gpu.count), p95(gpu),
                     cpu.reduce(0,+) / Double(cpu.count), p95(cpu)))
    }
    renderer.willCommit = nil
    renderer.forgetTip(tip.id)
}

if let names = benchNames {
    let requested = Set(names.split(separator: ",").map(String.init))
    var found = Set<String>()
    for file in args.dropFirst(4) {
        for tip in try store.import(URL(fileURLWithPath: file), staged: true) where requested.contains(tip.name) {
            try store.prepare(tip.id)
            benchmark(tip, entry: store.entry(tip.id)!)
            found.insert(tip.name)
        }
    }
    try? FileManager.default.removeItem(at: work)
    precondition(found == requested, "Unmatched brushes: \(requested.subtracting(found))")
    exit(0)
}

if let comparison {
    try compare(comparison)
    try? FileManager.default.removeItem(at: work)
    exit(0)
}

// Use the sheet's path even for large sets. Keep one brush's images
// resident at a time and use the same seed across comparison runs.
renderer.newSeed = { StrokeEngine.seed(for: .imported) }
for file in args.dropFirst(4) {
    let tips = try store.import(URL(fileURLWithPath: file), staged: true)
    for tip in tips {
        try store.prepare(tip.id)
        defer { renderer.forgetTip(tip.id) }
        autoreleasepool { preview(tip) }
    }
}
try? FileManager.default.removeItem(at: work)

func preview(_ tip: BrushTip) {
    let e = store.entry(tip.id)!
    // The preview's tip: Procreate's Size slider at previewSize
    // (BrushTip.diameter). No one rule fits every preview (Meander's
    // is 61 px, this 71; Platypus's is between this and 530 x
    // previewSize). TIP_SIZE: a share of it, to fit by eye.
    let scale = Float(ProcessInfo.processInfo.environment["TIP_SIZE"] ?? "") ?? 1
    // Some brushsets store zero for previewSize, including broad washes.
    // The sheet uses the paint sliders, which are a better fallback.
    let saved = ProcessInfo.processInfo.environment["TIP_SAVED"] == "1"
    let preview = Float(e.settings["previewSize"]?.number ?? 0)
    let slider = saved || preview <= 0 ? e.sizeSlider : preview
    let load = saved ? BrushTip.opacityLoad(slider: e.opacitySlider, settings: e.settings) : 1
    let size = BrushTip.diameter(slider: slider, settings: e.settings) * scale
    _ = canvas()
    renderer.clear()
    _ = canvas()
    clock += 5
    let t0 = CACurrentMediaTime()
    // Procreate leans the Pencil for its preview (previewTiltEnabled):
    // previewTiltAngleOffset round from the canvas's up, anticlockwise
    // as the canvas is drawn (Platypus's bar lies so, about 57° from
    // the stroke). TIP_LEAN=1: the other way.
    let sign: Float = ProcessInfo.processInfo.environment["TIP_LEAN"] == "1" ? 1 : -1
    let lean = e.settings["previewTiltEnabled"] == .flag(true)
        ? sign * Float(e.settings["previewTiltAngleOffset"]?.number ?? 0) - .pi / 2 : nil
    // TIP_GLAZE=1: the rendering modes' glaze read the other way.
    var drawn = tip
    if let sub = e.second {
        drawn.second?.sizeScale = BrushTip.secondScale(slider: slider, first: e.settings, second: sub.settings)
    }
    if ProcessInfo.processInfo.environment["TIP_GLAZE"] == "1" { drawn.maxTransfer.toggle() }
    // TIP_DRAG: a Moving grain dragged that share as far.
    if let k = ProcessInfo.processInfo.environment["TIP_DRAG"].flatMap(Float.init) { drawn.grainMovement *= k }
    stroke(drawn, radius: max(size / 2, saved ? 0.5 : 2), lean: lean, load: load)
    let image = canvas()
    let ms = (CACurrentMediaTime() - t0) * 1000
    let c = CGContext(data: nil, width: width, height: height * 2 + 8, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: width, height: height * 2 + 8))
    c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    if let s = CGImageSourceCreateWithURL(store.thumbnailURL(tip.id) as CFURL, nil),
       let thumb = CGImageSourceCreateImageAtIndex(s, 0, nil) {
        // White on clear: its alpha as black paint.
        let r = CGRect(x: 0, y: height + 8, width: width, height: height)
        c.saveGState()
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.draw(thumb, in: r)
        c.setBlendMode(.sourceIn)
        c.setFillColor(gray: 0, alpha: 1)
        c.fill(r)
        c.endTransparencyLayer()
        c.restoreGState()
    }
    let url = out.appendingPathComponent(tip.name.replacingOccurrences(of: "/", with: "-") + ".png")
    let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil)
    _ = CGImageDestinationFinalize(d)
    print(String(format: "%@: tip %.0f px, spacing %.1f%%, drawn in %.0f ms%@", tip.name, size, tip.spacing * 100, ms,
                 e.lacksShape || e.lacksGrain ? " (an image not found)" : ""))
}

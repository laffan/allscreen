// Your own brush files drawn by the iPad's renderer, offscreen, on a
// Metal-capable Mac: one PNG a brush, Procreate's own preview of it over
// the app's stroke at about the same size and path, to set side by side.
//
//   [TIP_STROKE=points.json] [TIP_LEAN=1] [TIP_SIZE=1] [TIP_GLAZE=1] [TIP_DRAG=k]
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
let width = comparison == nil ? 1060 : 2732, height = comparison == nil ? 324 : 2048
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

func stroke(_ tip: BrushTip, radius: Float, lean: Float?) {
    var t = ToolState(kind: .imported, radius: radius, load: 1, water: 0, color: SIMD3(0.005, 0.005, 0.006))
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
    let pressure = mode == "pressure" || series
    let sizes = ProcessInfo.processInfo.environment["TIP_SIZES"]?.split(separator: ",").compactMap { Float($0) }
    guard (series || (pressure ? files.count == 1 : (mode == "crosses" && files.count == 3))),
          sizes == nil || sizes?.count == files.count else {
        print("TIP_COMPARE expects crosses (three brushes), pressure (one) or series (one or more). TIP_SIZES supplies one size per file.")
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
        let slider: Float = sizes?[index] ?? (series ? entry.sizeSlider : [0.29, 0.20, 0.196][index])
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
                if series && i % 8 == 0 {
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

if let comparison {
    try compare(comparison)
    try? FileManager.default.removeItem(at: work)
    exit(0)
}

for file in args.dropFirst(4) {
    for tip in (try? store.import(URL(fileURLWithPath: file))) ?? [] {
        let e = store.entry(tip.id)!
        // The preview's tip: Procreate's Size slider at previewSize
        // (BrushTip.diameter). No one rule fits every preview (Meander's
        // is 61 px, this 71; Platypus's is between this and 530 x
        // previewSize). TIP_SIZE: a share of it, to fit by eye.
        let scale = Float(ProcessInfo.processInfo.environment["TIP_SIZE"] ?? "") ?? 1
        let slider = Float(e.settings["previewSize"]?.number ?? 0.3)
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
        stroke(drawn, radius: max(size / 2, 2), lean: lean)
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
}
try? FileManager.default.removeItem(at: work)

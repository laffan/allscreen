// Your own brush files drawn by the iPad's renderer, offscreen, on a
// Metal-capable Mac: one PNG a brush, Procreate's own preview of it over
// the app's stroke at about the same size and path, to set side by side.
//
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
let width = 1060, height = 324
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
    let data = Data(bytes: pixels.contents(), count: rowBytes * h)
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

func stroke(_ tip: BrushTip, radius: Float) {
    var t = ToolState(kind: .imported, radius: radius, load: 1, water: 0, color: SIMD3(0.005, 0.005, 0.006))
    t.tip = tip
    renderer.tool = t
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

for file in args.dropFirst(4) {
    for tip in (try? store.import(URL(fileURLWithPath: file))) ?? [] {
        let e = store.entry(tip.id)!
        // The preview's tip: about 530 px across at previewSize 1.
        let size = Float(e.settings["previewSize"]?.number ?? 0.3) * 530
        _ = canvas()
        renderer.clear()
        _ = canvas()
        clock += 5
        let t0 = CACurrentMediaTime()
        stroke(tip, radius: max(size / 2, 2))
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

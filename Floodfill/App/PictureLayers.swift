//
// PictureLayers.swift
//
// Image layers: a picture brought in (pasted, dropped or imported) keeps
// a layer of its own, like a Photoshop smart object. The picture is kept
// as it came, at its own resolution (<layer id>.image), with where it
// sits on the canvas; the layer's picture (<layer id>.layer.png, black
// with alpha its ink, as every layer's) is drawn from it each time it
// moves, so moving, turning and scaling it never wears it down. It is
// not painted on; Merge Down draws it into the drawing layer under it,
// at the canvas's resolution, and from then on it is part of that layer.
//

import UIKit
import ImageIO

/// Where a picture layer sits on the canvas.
struct LayerPlacement: Codable, Equatable {
    /// Its middle, canvas pixels (x right, y down).
    var center: [Float]
    /// Canvas pixels per pixel of its picture.
    var scale: Float
    /// Radians, clockwise on the canvas.
    var rotation: Float = 0

    var middle: SIMD2<Float> { SIMD2<Float>(center.count > 0 ? center[0] : 0, center.count > 1 ? center[1] : 0) }

    init(center: SIMD2<Float>, scale: Float, rotation: Float) {
        self.center = [center.x, center.y]
        self.scale = scale
        self.rotation = rotation
    }
}

/// An image layer: the size of the picture it keeps (upright, in its own
/// pixels) and where it sits.
struct ImageLayer: Codable, Equatable {
    var width: Int
    var height: Int
    var placement: LayerPlacement

    var size: SIMD2<Float> { SIMD2<Float>(Float(width), Float(height)) }
}

extension LayerNode {
    /// A layer drawn from a picture or text of its own (not painted on).
    var isPictureLayer: Bool { image != nil || text != nil }

    /// Where a picture or text layer sits (nil for any other row).
    var placement: LayerPlacement? {
        get { image?.placement ?? text?.placement }
        set {
            guard let p = newValue else { return }
            image?.placement = p
            text?.placement = p
        }
    }

    /// The size of a picture layer's own picture, in its pixels (a text
    /// layer's: its ink picture's, canvas pixels at scale 1).
    var pictureSize: SIMD2<Float>? { image?.size ?? text.map { TextLayers.pictureSize($0) } }
}

extension LayerStack {
    /// The layer Merge Down draws `id` into: the next row under it in its
    /// folder, if that is a layer one can paint on.
    func mergeTarget(of id: UUID) -> UUID? {
        guard let s = slot(of: id) else { return nil }
        let siblings = rows(in: s.folder)
        guard s.index + 1 < siblings.count else { return nil }
        let below = siblings[s.index + 1]
        return below.isFolder || below.isPictureLayer ? nil : below.id
    }
}

enum PictureLayers {
    /// The most pixels a kept picture is read at to draw its layer (a
    /// larger one is read smaller; its file stays as it is). 16 million
    /// is 4000 x 4000, far past what a layer shows of it at a sensible
    /// size, and keeps the working copy to 64 MB.
    static let maxSourcePixels = 16_000_000

    /// The picture as kept for an image layer: upright, as a PNG (the
    /// pixels exactly as they came), read at no more than maxSourcePixels.
    static func original(_ image: UIImage) -> (png: Data, width: Int, height: Int)? {
        let w = Double(image.size.width * image.scale), h = Double(image.size.height * image.scale)
        guard w >= 1, h >= 1 else { return nil }
        let k = min(1, (Double(maxSourcePixels) / (w * h)).squareRoot())
        let cg: CGImage?
        if image.imageOrientation == .up, k >= 1, let own = image.cgImage {
            cg = own
        } else {
            let size = CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            cg = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }.cgImage
        }
        guard let picture = cg, let png = LayerPictures.png(picture) else { return nil }
        return (png, picture.width, picture.height)
    }

    /// A kept picture's ink, as a picture of its own (black, alpha the
    /// ink), at its own resolution (up to maxSourcePixels). An opaque
    /// picture (a scan, a photo) inks where it is dark, one with
    /// transparency where it is opaque, as Photoshop files' layers do
    /// (see Coverage.coverage).
    static func ink(original data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        let w0 = props?[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        let h0 = props?[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        let image: CGImage?
        if w0 > 0, h0 > 0, w0 * h0 > maxSourcePixels {
            let k = (Double(maxSourcePixels) / Double(w0 * h0)).squareRoot()
            let side = Int(Double(max(w0, h0)) * k)
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                kCGImageSourceThumbnailMaxPixelSize as String: side,
            ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let picture = image else { return nil }
        let w = picture.width, h = picture.height
        var px = LayerPictures.pixels(picture, width: w, height: h)
        guard px.count == w * h * 4 else { return nil }
        let opaque = Coverage.isOpaque(px)
        // In place: premultiplied black, alpha the ink. Opaque pixels are
        // the same premultiplied or not.
        px.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i + 3 < b.count {
                let a = opaque ? 255 - min(b[i], b[i + 1], b[i + 2]) : b[i + 3]
                b[i] = 0
                b[i + 1] = 0
                b[i + 2] = 0
                b[i + 3] = a
                i += 4
            }
        }
        return LayerPictures.image(premultiplied: px, width: w, height: h)
    }

    /// The layer's picture (a PNG: black, alpha its ink) on a width x
    /// height canvas: `ink` (of any resolution) drawn `size` of its own
    /// pixels across, where `placement` puts it. The renderer puts a
    /// piece's pixel q (from its middle) at center + R(rotation) q scale,
    /// y down; so does this.
    static func picture(ink: CGImage, size: SIMD2<Float>, at placement: LayerPlacement,
                        width: Int, height: Int) -> Data? {
        guard width > 0, height > 0, size.x > 0, size.y > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // Canvas pixels, y down.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        drawPlaced(ink, size: size, at: placement, in: ctx)
        guard let out = ctx.makeImage() else { return nil }
        return LayerPictures.png(out)
    }

    /// The layer's ink on a width x height canvas (`scale` canvas pixels a
    /// project pixel), drawn only where the picture lies.
    static func ink(_ ink: CGImage, size: SIMD2<Float>, at placement: LayerPlacement, width: Int, height: Int,
                    scale: CGFloat = 1) -> LayerCoverage {
        guard size.x > 0, size.y > 0 else { return LayerCoverage() }
        let bounds = LayerPictures.turnedBox(center: placement.middle, size: size * placement.scale,
                                             rotation: placement.rotation)
        return LayerPictures.ink(width: width, height: height, scale: scale, bounds: bounds) { ctx in
            drawPlaced(ink, size: size, at: placement, in: ctx)
        }
    }

    /// Draws `ink`, `size` of its own pixels across, where `placement`
    /// puts it (a context in project pixels, y down).
    private static func drawPlaced(_ ink: CGImage, size: SIMD2<Float>, at placement: LayerPlacement,
                                   in ctx: CGContext) {
        let c = placement.middle
        ctx.translateBy(x: CGFloat(c.x), y: CGFloat(c.y))
        ctx.rotate(by: CGFloat(placement.rotation))
        // Flipped once more: Quartz draws a picture's top at the top of
        // its rectangle, y up.
        ctx.scaleBy(x: CGFloat(placement.scale), y: -CGFloat(placement.scale))
        ctx.draw(ink, in: CGRect(x: -CGFloat(size.x) / 2, y: -CGFloat(size.y) / 2,
                                 width: CGFloat(size.x), height: CGFloat(size.y)))
    }
}

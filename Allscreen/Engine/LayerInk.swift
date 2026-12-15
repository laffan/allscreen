// LayerInk.swift
//
// Allscreen: a project's other layers as the canvas shows them under and
// over the open one. Each layer's ink is kept by the renderer on the GPU
// (coverage, cropped to where it has any), so laying them again in new
// colours, without a layer or with one more is a few draws, not a read
// and a flatten of every picture (see Renderer.showLayers).

import Foundation

/// A layer's ink: how much of each canvas pixel it covers (0...255, rows
/// top down), over the `width` x `height` pixels from (x, y): the smallest
/// rectangle holding all of it. Empty when it has none.
struct LayerCoverage {
    var x = 0
    var y = 0
    var width = 0
    var height = 0
    var bytes: [UInt8] = []

    var isEmpty: Bool { width <= 0 || height <= 0 || bytes.count < width * height }

    init() {}

    init(x: Int, y: Int, width: Int, height: Int, bytes: [UInt8]) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// The ink of a whole `width` x `height` plane (rows `stride` bytes
    /// apart) whose top left is at canvas pixel (x, y), cropped to where
    /// it has any.
    init(cropping plane: UnsafeRawBufferPointer, width: Int, height: Int, stride: Int, x: Int = 0, y: Int = 0) {
        guard width > 0, height > 0, stride >= width, plane.count >= stride * (height - 1) + width,
              let base = plane.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        var r = [Int32](repeating: 0, count: 4)
        guard allscreen_ink_bounds(base, Int32(width), Int32(height), Int32(stride), &r) != 0 else { return }
        let x0 = Int(r[0]), y0 = Int(r[1]), w = Int(r[2]) - x0, h = Int(r[3]) - y0
        var out = [UInt8](repeating: 0, count: w * h)
        out.withUnsafeMutableBytes { o in
            for row in 0..<h {
                memcpy(o.baseAddress! + row * w, base + (y0 + row) * stride + x0, w)
            }
        }
        // Fields set here, not by self.init(...): an initializer that
        // delegates must do so on every path, the early returns included.
        self.x = x + x0
        self.y = y + y0
        self.width = w
        self.height = h
        self.bytes = out
    }
}

/// Layers of one colour group lying next to one another under (or over)
/// the open layer, bottom first, each at its opacity: they gather as ink
/// over ink, then lie in the group's colour at the group's opacity.
struct LayerRun {
    var color: SIMD3<Float>
    var opacity: Float
    var layers: [(id: UUID, opacity: Float)]
}

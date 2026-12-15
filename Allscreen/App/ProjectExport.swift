// ProjectExport.swift
//
// Writes a project's exports from its layers' pictures (each black, its
// alpha the layer's ink; see LayeredScrap.swift), at the project's size
// and resolution, into temporary files to share:
//   JPEG      the print: the canvas colour and every shown group's ink
//   PNG       the same with no canvas: the inks alone, transparent
//   Photoshop the canvas colour as the bottom layer ("Canvas"), then each
//             colour group as a folder of its layers, every layer's pixels
//             in its group's colour (so Allscreen reads the colours back)
//   Screen print, for the print shop: a film per shown colour group,
//             black where it prints and white elsewhere, as one PNG per
//             group or one Photoshop file with a layer per group.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ProjectExport {
    /// The files written, or nil if any failed. Runs on any queue.
    static func write(_ s: LayerStack, name: String, pictures: [UUID: CGImage], format: ExportFormat) -> [URL]? {
        let w = s.width, h = s.height
        guard w > 0, h > 0 else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Export \(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        let base = fileName(name)
        let dpi = s.resolution
        func save(_ data: Data?, _ file: String) -> URL? {
            guard let data = data else { return nil }
            let url = folder.appendingPathComponent(file)
            return (try? data.write(to: url, options: .atomic)) == nil ? nil : url
        }
        switch format {
        case .jpeg, .png:
            let jpeg = format == .jpeg
            let px = LayerPictures.composite(s, pictures: pictures, width: w, height: h, canvas: jpeg)
            guard let image = LayerPictures.image(premultiplied: px, width: w, height: h) else { return nil }
            let data = encode(image, type: jpeg ? UTType.jpeg : UTType.png, dpi: dpi)
            return save(data, "\(base).\(format.fileExtension)").map { [$0] }
        case .psd:
            return save(psd(s, pictures: pictures), "\(base).psd").map { [$0] }
        case .films:
            var urls: [URL] = []
            let groups = LayerPictures.groupCoverages(s, pictures: pictures, width: w, height: h)
            for (i, g) in groups.reversed().enumerated() {
                guard let image = gray(Coverage.film(g.coverage), width: w, height: h) else { return nil }
                let file = "\(base) \(i + 1) \(fileName(g.group.name)).png"
                guard let url = save(encode(image, type: UTType.png, dpi: dpi), file) else { return nil }
                urls.append(url)
            }
            return urls
        case .filmsPSD:
            let groups = LayerPictures.groupCoverages(s, pictures: pictures, width: w, height: h)
            // Top first, as Photoshop lists them; every film opaque, so the
            // top one shows: hide the others to see each.
            var rows: [PSDFile.OutRow] = []
            var top: [UInt8]?
            for g in groups.reversed() {
                let film = Coverage.film(g.coverage)
                if top == nil { top = film }
                guard let image = LayerPictures.image(straight: film, width: w, height: h) else { return nil }
                rows.append(PSDFile.OutRow(name: g.group.name, hidden: false, opacity: 1, expanded: true,
                                           picture: image, rows: nil))
            }
            let composite = top ?? [UInt8](repeating: 255, count: w * h * 4)
            return save(PSDFile.write(width: w, height: h, rows: rows, composite: composite, resolution: dpi),
                        "\(base) screens.psd").map { [$0] }
        }
    }

    /// The project as a Photoshop file: see the top of this file.
    static func psd(_ s: LayerStack, pictures: [UUID: CGImage]) -> Data? {
        let w = s.width, h = s.height
        func tinted(_ id: UUID, _ color: SIMD3<Float>) -> CGImage? {
            guard let p = pictures[id] else { return nil }
            let rgba = Coverage.rgba(LayerPictures.coverage(p, width: w, height: h), color: color)
            return LayerPictures.image(straight: rgba, width: w, height: h)
        }
        func rows(_ nodes: [LayerNode], color: SIMD3<Float>) -> [PSDFile.OutRow] {
            nodes.map { n in
                PSDFile.OutRow(name: n.name, hidden: n.hidden, opacity: n.opacity, expanded: n.expanded,
                               picture: n.isFolder ? nil : tinted(n.id, color),
                               rows: n.isFolder ? rows(n.children, color: color) : nil)
            }
        }
        var out = s.rows.map { r -> PSDFile.OutRow in
            let color = LayerStack.color(of: r.isFolder ? r : nil)
            return PSDFile.OutRow(name: r.name, hidden: r.hidden, opacity: r.opacity, expanded: r.expanded,
                                  picture: r.isFolder ? nil : tinted(r.id, color),
                                  rows: r.isFolder ? rows(r.children, color: color) : nil)
        }
        // The canvas: one opaque colour under everything.
        let c = s.paper
        let paper = Coverage.rgba([UInt8](repeating: 255, count: w * h), color: c)
        if let image = LayerPictures.image(straight: paper, width: w, height: h) {
            out.append(PSDFile.OutRow(name: "Canvas", hidden: false, opacity: 1, expanded: true, picture: image,
                                      rows: nil))
        }
        let composite = LayerPictures.composite(s, pictures: pictures, width: w, height: h)
        return PSDFile.write(width: w, height: h, rows: out, composite: composite, resolution: s.resolution)
    }

    /// An opaque grey picture of RGBA bytes (a film), as 8-bit grey.
    private static func gray(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        var g = [UInt8](repeating: 0, count: width * height)
        for p in 0..<g.count { g[p] = rgba[p * 4] }
        guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// A JPEG or PNG of a picture that says its resolution, so it opens
    /// at its print size.
    static func encode(_ image: CGImage, type: UTType, dpi: Float) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil)
        else { return nil }
        var props: [String: Any] = [
            kCGImagePropertyDPIWidth as String: Double(dpi),
            kCGImagePropertyDPIHeight as String: Double(dpi),
        ]
        if type == UTType.jpeg { props[kCGImageDestinationLossyCompressionQuality as String] = 0.92 }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A name safe for a file.
    private static func fileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let clean = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "Allscreen" : clean
    }
}

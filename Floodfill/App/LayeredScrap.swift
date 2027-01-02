// LayeredScrap.swift
//
// A project: its color groups, each a folder of layers, listed top
// first as Photoshop's Layers panel lists them. Every brush marks in
// black; a group's layers print in the group's one color, over the
// project's canvas color. At most five groups (five screens).
// Each layer is a drawing of its own (strokes, canvas, hidden from the
// projects grid); the project itself is an empty drawing that the grid
// shows, with a thumbnail of all the layers. Only the open layer is on
// the canvas; the others are pictures (each layer's transparent export:
// black, its alpha the marks' coverage, kept beside it as
// <layer id>.layer.png), written into exports. On screen the renderer
// keeps each one's ink and lays it under and over the open layer in its
// group's color (LayerInk.swift, Renderer.showLayers).
//
// PSDFile below turns a .psd into rows of layers and back, through
// PSDCodec.c.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One row of a layered scrap's list: a layer (its marks are the drawing
/// `id`) or a folder of rows.
struct LayerNode: Codable, Equatable {
    var id: UUID
    var name: String
    var isFolder: Bool
    var hidden: Bool = false
    /// 0...1. A folder's opacity applies to everything in it.
    var opacity: Float = 1
    /// A folder's rows show in the list.
    var expanded: Bool = true
    /// A folder's rows, top first.
    var children: [LayerNode] = []
    /// A color group (a folder at the top level): the color its layers
    /// print in, sRGB 0...1.
    var color: [Float]? = nil
    /// An image layer: the picture it keeps and where it sits (see
    /// PictureLayers); nil for a layer painted on.
    var image: ImageLayer? = nil
    /// A text layer's text and setting (TextLayers): its picture is set
    /// from them, and it is not painted on.
    var text: TextLayer? = nil
    /// A clipping layer (a mask): the layers clipped to it show only where
    /// it has ink (see LayerStack.clipBases), and its own ink doesn't
    /// print while any are.
    var clipping: Bool? = nil
    /// Clipped to the clipping layer under it (directly, or under the
    /// layers clipped to it), in its folder.
    var clipped: Bool? = nil
    /// A pattern layer (its drawing repeats a tile; the drawing keeps the
    /// repeat, this is for showing it without opening the layer).
    var pattern: Bool? = nil
    /// The layer's levels and threshold (nil: none). Its drawing
    /// and picture stay as they were made; these are laid over them on
    /// screen and in exports.
    var tone: LayerTone? = nil
    /// A drawing layer that went with its color group while it was closed
    /// (the move tool's Color): how far, in project pixels (x, y). Made
    /// into its drawing as it opens; nil: not at all. What went past the
    /// page's edge is still there until then.
    var shift: [Float]? = nil
    /// A pattern layer whose copies turn about the page's middle: it stays
    /// where it is when its color group moves.
    var radial: Bool? = nil
}

extension LayerNode {
    /// `shift`, zero for none.
    var shifted: SIMD2<Float> {
        get { shift.flatMap { $0.count == 2 ? SIMD2<Float>($0[0], $0[1]) : nil } ?? .zero }
        set { shift = newValue == .zero ? nil : [newValue.x, newValue.y] }
    }

    /// How far its picture is to be shown from where it was made, nil for
    /// not at all. (A pattern's fills the page: it is made again as the
    /// layer moves, so it needs none.)
    var pictureShift: SIMD2<Float>? { shift == nil || pattern == true ? nil : shifted }

    /// The symbol for the kind of layer it is, shown beside its name in
    /// the top bar: text, image, pattern, clipping (a mask) or clipped;
    /// nil for a plain drawing layer.
    var kindSymbol: String? {
        if text != nil { return "textformat" }
        if image != nil { return "photo" }
        if pattern == true { return "square.grid.3x3" }
        if clipping == true { return "square.on.square" }
        if clipped == true { return "arrow.turn.left.down" }
        return nil
    }

    /// The row and all it holds under new ids; `ids` gets each one's new
    /// id by its old one.
    func copied(_ ids: inout [UUID: UUID]) -> LayerNode {
        var n = self
        n.id = UUID()
        ids[id] = n.id
        n.children = children.map { $0.copied(&ids) }
        return n
    }
}

/// Where a row sits: in a folder (nil: at the top level), at an index of
/// its rows (top first).
struct LayerSlot: Equatable {
    var folder: UUID?
    var index: Int
}

/// A layered scrap's layers (<scrap id>.layers, JSON).
/// A color version of a project: every group's color and the canvas's,
/// captured to come back to (the colors bar at the top right).
struct ColorVersion: Codable, Equatable {
    var id: UUID
    var name: String
    var created: Date
    /// Each group's color (sRGB 0...1), by the group's id (uuidString).
    var colors: [String: [Float]]
    /// The canvas color (sRGB 0...1).
    var canvas: [Float]
}

struct LayerStack: Codable {
    /// The scrap: the desk's entry (name, size, the thumbnail of every layer).
    var id: UUID
    /// Pixels of the picture (the PSD's size), at the scrap's scale 1.
    var width: Int
    var height: Int
    /// Top first.
    var rows: [LayerNode]
    /// The layer last open, which the scrap opens to.
    var current: UUID?
    var modified: Date
    /// Each layer's drawing as its picture was last written (the drawing's
    /// modified date then): a picture older than its drawing is written
    /// again once the layer is open.
    var pictureOf: [UUID: Date] = [:]
    /// The canvas color under every group, sRGB 0...1 (nil: white).
    var canvasColor: [Float]? = nil
    /// The background pattern, over the layers or under them, on screen
    /// only (nil: none).
    var background: BackgroundPattern? = nil
    /// Pixels per inch (nil: 300), and the units its size was given in
    /// ("in" or "cm").
    var dpi: Float? = nil
    var units: String? = nil
    /// The guides dragged out of the rulers (PageGuides), nil: none yet.
    var guides: [PageGuide]? = nil
    /// Color versions captured (oldest first), nil: none yet.
    var colorVersions: [ColorVersion]? = nil
    /// Quarter turns clockwise the page was left turned on the screen
    /// (1: a landscape page shown upright as portrait), nil: none. The
    /// pixels are not turned; the page opens turned so.
    var quarterTurns: Int? = nil
    /// From a Photoshop file with hex-named groups: its folders not named
    /// with a hex color (each a folder of its layers) and its layers
    /// outside every folder, top first. Kept, but neither shown nor
    /// printed, until put in a group (Unassigned, beside + in the groups
    /// bar). Nil: none.
    var unassigned: [LayerNode]? = nil
    /// The step that puts the unassigned in groups is still to show (the
    /// first time the project opens after its import).
    var assignPending: Bool? = nil
    /// The planning layer, to sketch on before inking: a color group of
    /// its own, holding one layer, kept apart from `rows`. It lies over
    /// every group on screen and is in no export, film or color version,
    /// nor counted among the groups (nil: none yet; see `planningGroup`).
    var planning: LayerNode? = nil
    /// The reference images, bottom first, and how strongly they show
    /// (ReferenceImages.swift): on screen only, while they are asked for.
    /// Nil: none, and the usual.
    var references: [ReferenceImage]? = nil
    var referenceOpacity: Float? = nil

    // MARK: The planning layer

    /// Non-photo blue, the pencil color printers' cameras didn't see
    /// (#A4DDED), and how strongly planning marks show to start with.
    static let planningColor: [Float] = [164.0 / 255, 221.0 / 255, 237.0 / 255]
    static let planningOpacity: Float = 0.5

    /// A planning layer as it starts, its drawing `layer`.
    static func planningGroup(layer: UUID) -> LayerNode {
        LayerNode(id: UUID(), name: "Planning", isFolder: true, opacity: planningOpacity,
                  children: [LayerNode(id: layer, name: "Planning", isFolder: false)], color: planningColor)
    }

    /// The planning layer's drawing.
    var planningLayer: UUID? { planning?.children.first?.id }

    /// Whether `id` is the planning layer's (its drawing, or its group).
    func isPlanning(_ id: UUID) -> Bool { planning.map { $0.id == id || $0.children.contains { $0.id == id } } ?? false }

    // MARK: Clipping

    /// Each clipped layer and the clipping layer clipping it: a layer
    /// marked clipped, directly over a clipping layer in its folder or
    /// over other layers clipped to one. One marked clipped over anything
    /// else is not clipped. A clipped layer hidden with its clipping layer
    /// is shown by neither (see isClippedAway).
    var clipBases: [UUID: UUID] {
        var out: [UUID: UUID] = [:]
        func walk(_ rows: [LayerNode]) {
            // Bottom up (rows are top first).
            var base: UUID?
            for n in rows.reversed() {
                if n.isFolder {
                    walk(n.children)
                    base = nil
                } else if n.clipped == true, let b = base {
                    out[n.id] = b
                } else {
                    base = n.clipping == true ? n.id : nil
                }
            }
        }
        walk(rows)
        return out
    }

    /// A clipped layer whose clipping layer is hidden: it shows nowhere.
    func isClippedAway(_ id: UUID, clips: [UUID: UUID]) -> Bool {
        guard let b = clips[id] else { return false }
        return !isShown(b)
    }

    /// Clears `clipped` where it no longer clips (the layer was moved off
    /// its clipping layer, or that layer was released).
    mutating func tidyClips() {
        let clips = clipBases
        func walk(_ rows: inout [LayerNode]) {
            for i in rows.indices {
                if rows[i].isFolder { walk(&rows[i].children); continue }
                if rows[i].clipped == true, clips[rows[i].id] == nil { rows[i].clipped = nil }
                if rows[i].clipping == false { rows[i].clipping = nil }
            }
        }
        walk(&rows)
    }

    // MARK: Reading the tree

    /// Every layer (not folders), top first.
    var layerIDs: [UUID] {
        var out: [UUID] = []
        func walk(_ rows: [LayerNode]) {
            for r in rows {
                if r.isFolder { walk(r.children) } else { out.append(r.id) }
            }
        }
        walk(rows)
        return out
    }

    /// Every layer kept, the planning layer and the unassigned's too (top
    /// first, those last): the files that are the project's.
    var allLayerIDs: [UUID] {
        var out = layerIDs
        func walk(_ rows: [LayerNode]) {
            for r in rows {
                if r.isFolder { walk(r.children) } else { out.append(r.id) }
            }
        }
        walk(planning?.children ?? [])
        walk(unassigned ?? [])
        return out
    }

    /// A row, or the planning layer's group or drawing.
    func node(_ id: UUID) -> LayerNode? {
        func find(_ rows: [LayerNode]) -> LayerNode? {
            for r in rows {
                if r.id == id { return r }
                if let f = find(r.children) { return f }
            }
            return nil
        }
        return find(rows) ?? find(planning.map { [$0] } ?? [])
    }

    /// The rows of a folder (nil: the top level).
    func rows(in folder: UUID?) -> [LayerNode] {
        guard let folder = folder else { return rows }
        return node(folder)?.children ?? []
    }

    func slot(of id: UUID) -> LayerSlot? {
        func find(_ rows: [LayerNode], _ folder: UUID?) -> LayerSlot? {
            for (i, r) in rows.enumerated() {
                if r.id == id { return LayerSlot(folder: folder, index: i) }
                if let s = find(r.children, r.id) { return s }
            }
            return nil
        }
        return find(rows, nil)
    }

    /// Whether `id` is `folder` or inside it, however deep.
    func isInside(_ id: UUID, _ folder: UUID) -> Bool {
        guard let f = node(folder) else { return false }
        if f.id == id { return true }
        func has(_ rows: [LayerNode]) -> Bool { rows.contains { $0.id == id || has($0.children) } }
        return has(f.children)
    }

    /// The folders `id` is in, outermost first.
    func folders(holding id: UUID) -> [LayerNode] {
        var path: [LayerNode] = []
        func walk(_ rows: [LayerNode]) -> Bool {
            for r in rows {
                if r.id == id { return true }
                if r.isFolder {
                    path.append(r)
                    if walk(r.children) { return true }
                    path.removeLast()
                }
            }
            return false
        }
        if walk(rows) { return path }
        path = []
        return walk(planning.map { [$0] } ?? []) ? path : []
    }

    /// Shown: the row and every folder it is in have their eyes on.
    func isShown(_ id: UUID) -> Bool {
        guard let n = node(id), !n.hidden else { return false }
        return !folders(holding: id).contains { $0.hidden }
    }

    /// The opacity it is shown at: its own times its folders'.
    func shownOpacity(_ id: UUID) -> Float {
        let own = node(id)?.opacity ?? 1
        return folders(holding: id).reduce(own) { $0 * $1.opacity }
    }

    /// Every folder, top first, with how deep it sits (for Move Into).
    var folderList: [(node: LayerNode, depth: Int)] {
        var out: [(LayerNode, Int)] = []
        func walk(_ rows: [LayerNode], _ depth: Int) {
            for r in rows where r.isFolder {
                out.append((r, depth))
                walk(r.children, depth + 1)
            }
        }
        walk(rows, 0)
        return out.map { (node: $0.0, depth: $0.1) }
    }

    /// The list as shown: rows top first with their depth, a closed
    /// folder's rows left out.
    var listed: [(node: LayerNode, depth: Int)] {
        var out: [(LayerNode, Int)] = []
        func walk(_ rows: [LayerNode], _ depth: Int) {
            for r in rows {
                out.append((r, depth))
                if r.isFolder && r.expanded { walk(r.children, depth + 1) }
            }
        }
        walk(rows, 0)
        return out.map { (node: $0.0, depth: $0.1) }
    }

    /// The layers in the order they are laid down (bottom first), each
    /// shown or not and at what opacity.
    var paintOrder: [(id: UUID, shown: Bool, opacity: Float)] {
        var out: [(UUID, Bool, Float)] = []
        func walk(_ rows: [LayerNode], shown: Bool, opacity: Float) {
            for r in rows.reversed() {
                let s = shown && !r.hidden, o = opacity * r.opacity
                if r.isFolder { walk(r.children, shown: s, opacity: o) } else { out.append((r.id, s, o)) }
            }
        }
        walk(rows, shown: true, opacity: 1)
        return out.map { (id: $0.0, shown: $0.1, opacity: $0.2) }
    }

    // MARK: Changing the tree

    mutating func update(_ id: UUID, _ change: (inout LayerNode) -> Void) {
        func walk(_ rows: inout [LayerNode]) -> Bool {
            for i in rows.indices {
                if rows[i].id == id { change(&rows[i]); return true }
                if walk(&rows[i].children) { return true }
            }
            return false
        }
        if walk(&rows) { return }
        if var p = planning.map({ [$0] }), walk(&p) { planning = p[0] }
    }

    /// Takes a row (and, for a folder, all it holds) out of the list.
    @discardableResult
    mutating func remove(_ id: UUID) -> LayerNode? {
        func walk(_ rows: inout [LayerNode]) -> LayerNode? {
            if let i = rows.firstIndex(where: { $0.id == id }) { return rows.remove(at: i) }
            for i in rows.indices {
                if let r = walk(&rows[i].children) { return r }
            }
            return nil
        }
        return walk(&rows)
    }

    /// Puts a row in a folder (nil: the top level) at `index` (clamped).
    mutating func insert(_ node: LayerNode, at slot: LayerSlot) {
        guard let folder = slot.folder else {
            rows.insert(node, at: min(max(slot.index, 0), rows.count))
            return
        }
        update(folder) { f in f.children.insert(node, at: min(max(slot.index, 0), f.children.count)) }
    }

    /// Moves a row to a slot. A folder never goes inside itself.
    mutating func move(_ id: UUID, to slot: LayerSlot) {
        if let f = slot.folder, isInside(f, id) { return }
        guard let from = self.slot(of: id), let n = remove(id) else { return }
        var to = slot
        // Taken out above its new place in the same folder: one up.
        if from.folder == to.folder && from.index < to.index { to.index -= 1 }
        insert(n, at: to)
    }

    /// Up (towards the top of the list) or down among the rows of its folder.
    mutating func shift(_ id: UUID, up: Bool) {
        guard let s = slot(of: id) else { return }
        let count = rows(in: s.folder).count
        let target = up ? s.index - 1 : s.index + 1
        guard target >= 0, target < count, let n = remove(id) else { return }
        insert(n, at: LayerSlot(folder: s.folder, index: target))
    }

    /// Out of its folder, just above the folder.
    mutating func moveOut(_ id: UUID) {
        guard let s = slot(of: id), let folder = s.folder, let fs = slot(of: folder), let n = remove(id) else { return }
        insert(n, at: fs)
    }

    /// Into a folder, at the top of its rows.
    mutating func moveInto(_ id: UUID, folder: UUID) {
        guard id != folder, !isInside(folder, id), node(folder)?.isFolder == true, let n = remove(id) else { return }
        insert(n, at: LayerSlot(folder: folder, index: 0))
    }

    // MARK: Unassigned

    /// An unassigned item, by its id.
    func unassignedItem(_ id: UUID) -> LayerNode? { unassigned?.first { $0.id == id } }

    /// Takes an unassigned item out of the list.
    @discardableResult
    mutating func takeUnassigned(_ id: UUID) -> LayerNode? {
        guard let i = unassigned?.firstIndex(where: { $0.id == id }) else { return nil }
        let n = unassigned?.remove(at: i)
        if unassigned?.isEmpty == true { unassigned = nil }
        return n
    }

    /// An item's layers, ready to go in a group: a folder's in order, each
    /// hidden with it and at its opacity times the folder's.
    static func layers(of n: LayerNode) -> [LayerNode] {
        guard n.isFolder else { return [n] }
        return n.children.flatMap { c -> [LayerNode] in
            layers(of: c).map { l in
                var l = l
                l.hidden = l.hidden || n.hidden
                l.opacity *= n.opacity
                l.clipped = nil
                l.clipping = nil
                return l
            }
        }
    }

    /// Puts an unassigned item's layers at the top of a color group.
    /// False (nothing changed) when either is gone.
    @discardableResult
    mutating func assign(_ id: UUID, toGroup group: UUID) -> Bool {
        guard groups.contains(where: { $0.id == group }), let n = takeUnassigned(id) else { return false }
        update(group) { g in g.children.insert(contentsOf: Self.layers(of: n), at: 0) }
        return true
    }

    /// Makes an unassigned item a color group of its own, at the top, in
    /// `color`: a folder keeps its name, a layer gets a group named as
    /// groups are. False when there are already as many groups as can be.
    @discardableResult
    mutating func makeGroup(of id: UUID, color: [Float]) -> Bool {
        guard groups.count < ColorGroups.limit, let n = takeUnassigned(id) else { return false }
        let name = n.isFolder && !n.name.isEmpty ? n.name : ColorGroups.defaultName(groups.count)
        rows.insert(LayerNode(id: UUID(), name: name, isFolder: true, children: Self.layers(of: n), color: color),
                    at: 0)
        return true
    }
}

// MARK: - Pictures

/// The layers' pictures, flattened on the CPU (CoreGraphics), in sRGB with
/// premultiplied alpha, as Photoshop combines normal layers.
enum LayerPictures {
    /// RGBA bytes, `width` x `height`, rows top to bottom, premultiplied:
    /// each picture stretched over the whole, at its opacity, bottom first.
    static func flatten(_ pictures: [(image: CGImage, opacity: Float)], width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(width, 0) * max(height, 0) * 4)
        guard width > 0, height > 0, !pictures.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return bytes
        }
        bytes.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            for p in pictures where p.opacity > 0 {
                ctx.setAlpha(CGFloat(min(p.opacity, 1)))
                ctx.draw(p.image, in: rect)
            }
        }
        return bytes
    }

    /// A picture of premultiplied RGBA bytes.
    static func image(premultiplied bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A picture of straight-alpha RGBA bytes (as PSDCodec gives them).
    static func image(straight bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        var p = bytes
        premultiply(&p)
        return image(premultiplied: p, width: width, height: height)
    }

    static func premultiply(_ px: inout [UInt8]) {
        px.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i + 3 < b.count {
                let a = UInt32(b[i + 3])
                if a < 255 {
                    b[i] = UInt8((UInt32(b[i]) * a + 127) / 255)
                    b[i + 1] = UInt8((UInt32(b[i + 1]) * a + 127) / 255)
                    b[i + 2] = UInt8((UInt32(b[i + 2]) * a + 127) / 255)
                }
                i += 4
            }
        }
    }

    static func unpremultiply(_ px: inout [UInt8]) {
        px.withUnsafeMutableBufferPointer { b in
            var i = 0
            while i + 3 < b.count {
                let a = UInt32(b[i + 3])
                if a == 0 {
                    b[i] = 0; b[i + 1] = 0; b[i + 2] = 0
                } else if a < 255 {
                    b[i] = UInt8(min(255, (UInt32(b[i]) * 255 + a / 2) / a))
                    b[i + 1] = UInt8(min(255, (UInt32(b[i + 1]) * 255 + a / 2) / a))
                    b[i + 2] = UInt8(min(255, (UInt32(b[i + 2]) * 255 + a / 2) / a))
                }
                i += 4
            }
        }
    }

    /// The picture's pixels at `width` x `height`, premultiplied.
    static func pixels(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        flatten([(image, 1)], width: width, height: height)
    }

    /// `image`, lying at (`x`, `y`) (from the top left) in a whole of
    /// `width` x `height`, drawn into a whole of `outWidth` x `outHeight`
    /// (transparent elsewhere), to stretch over the whole as the layers'
    /// pictures do.
    static func placed(_ image: CGImage, x: Int, y: Int, inWidth width: Int, height: Int,
                       scaledTo outWidth: Int, _ outHeight: Int) -> CGImage? {
        guard width > 0, height > 0, outWidth > 0, outHeight > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let kx = Double(outWidth) / Double(width), ky = Double(outHeight) / Double(height)
        ctx.interpolationQuality = .high
        // The context's y runs up from the bottom.
        ctx.draw(image, in: CGRect(x: Double(x) * kx, y: Double(height - y - image.height) * ky,
                                   width: Double(image.width) * kx, height: Double(image.height) * ky))
        return ctx.makeImage()
    }

    /// A PNG of a picture.
    static func png(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1,
                                                          nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A picture laid on white, at most `maxSide` pixels on its long edge.
    static func thumbnail(_ image: CGImage, maxSide: Int) -> CGImage? {
        let k = min(1, Double(maxSide) / Double(max(image.width, image.height, 1)))
        let w = max(1, Int(Double(image.width) * k)), h = max(1, Int(Double(image.height) * k))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A JPEG of a picture laid on white.
    static func jpeg(_ image: CGImage, maxSide: Int) -> Data? {
        guard let flat = thumbnail(image, maxSide: maxSide) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1,
                                                          nil) else { return nil }
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality as String: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A picture read from a file (PNG or any format ImageIO reads).
    /// Decoded now, so a file written over later can't change it.
    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, decodeNow)
    }

    static func read(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, decodeNow)
    }

    private static var decodeNow: CFDictionary {
        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    }
}

// MARK: - PSD files

/// A Photoshop file as Floodfill takes it in: rows of layers, top first.
enum PSDFile {
    enum Failure: Error {
        case unreadable(String)
        case tooLarge
    }

    /// Told the share of a file read so far, on the reading thread.
    private final class ReadProgress {
        let report: (Double) -> Void
        init(_ report: @escaping (Double) -> Void) { self.report = report }
    }

    /// Reads a .psd or .psb. A file without layers comes in as one layer
    /// of its merged picture (the merged picture of a file with layers is
    /// not decoded). `progress` is told the share of the file read so
    /// far (0...1), on the reading thread, after each layer.
    static func read(_ data: Data, progress: ((Double) -> Void)? = nil) throws -> PSDPicture {
        var doc = PSDDocument()
        var error = [CChar](repeating: 0, count: 256)
        let box = progress.map { Unmanaged.passRetained(ReadProgress($0)) }
        defer { box?.release() }
        var options = PSDReadOptions()
        options.skipMergedWithLayers = 1
        if let box = box {
            options.context = box.toOpaque()
            options.progress = { context, share in
                guard let context = context else { return }
                Unmanaged<ReadProgress>.fromOpaque(context).takeUnretainedValue().report(share)
            }
        }
        let ok: Int32 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return psd_read_with(base, raw.count, &options, &doc, &error, error.count)
        }
        guard ok != 0 else { throw Failure.unreadable(String(cString: error)) }
        defer { psd_free(&doc) }
        let width = Int(doc.width), height = Int(doc.height)
        guard width > 0, height > 0, width <= 30000, height <= 30000 else { throw Failure.tooLarge }

        // File order is bottom first; a folder's end marker comes below
        // its rows and its record above them. Read top first: the record
        // opens a folder, its end marker closes it.
        var stack: [(name: String, hidden: Bool, opacity: Float, expanded: Bool, rows: [PSDPicture.Row])] = []
        var top: [PSDPicture.Row] = []
        var blends = false
        func add(_ row: PSDPicture.Row) {
            if stack.isEmpty { top.append(row) } else { stack[stack.count - 1].rows.append(row) }
        }
        func close() {
            let f = stack.removeLast()
            add(PSDPicture.Row(name: f.name, hidden: f.hidden, opacity: f.opacity,
                               folder: PSDPicture.Folder(expanded: f.expanded, rows: f.rows), pixels: nil))
        }
        let count = Int(doc.layerCount)
        for i in stride(from: count - 1, through: 0, by: -1) {
            let l = doc.layers[i]
            let name = l.name.map { String(cString: $0) } ?? ""
            let opacity = Float(l.opacity) / 255
            switch Int(l.kind) {
            case Int(PSD_LAYER_FOLDER_OPEN), Int(PSD_LAYER_FOLDER_CLOSED):
                stack.append((name, l.hidden != 0, opacity, Int(l.kind) == Int(PSD_LAYER_FOLDER_OPEN), []))
            case Int(PSD_LAYER_FOLDER_END):
                if !stack.isEmpty { close() }
            default:
                if l.blend != 0x6E6F_726D { blends = true }
                var pixels: PSDPicture.Pixels?
                if let rgba = l.rgba, l.width > 0, l.height > 0 {
                    let n = Int(l.width) * Int(l.height) * 4
                    pixels = PSDPicture.Pixels(left: Int(l.left), top: Int(l.top), width: Int(l.width),
                                               height: Int(l.height), rgba: Array(UnsafeBufferPointer(start: rgba, count: n)))
                    // Copied: the reader's own pixels go now, so a large file
                    // isn't held twice.
                    free(rgba)
                    doc.layers[i].rgba = nil
                }
                add(PSDPicture.Row(name: name, hidden: l.hidden != 0, opacity: opacity, folder: nil, pixels: pixels))
            }
        }
        while !stack.isEmpty { close() }
        if top.isEmpty, let composite = doc.composite {
            let n = width * height * 4
            let px = PSDPicture.Pixels(left: 0, top: 0, width: width, height: height,
                                       rgba: Array(UnsafeBufferPointer(start: composite, count: n)))
            top = [PSDPicture.Row(name: "Background", hidden: false, opacity: 1, folder: nil, pixels: px)]
        }
        guard !top.isEmpty else { throw Failure.unreadable("The file holds no picture that can be read.") }
        return PSDPicture(width: width, height: height, rows: top, hadBlendModes: blends, resolution: doc.resolution)
    }

    /// A layer's pixels as a picture as large as the whole, at its place
    /// (what is outside the whole is cut off). Nil when nothing is left.
    static func canvasPicture(_ p: PSDPicture.Pixels, width: Int, height: Int) -> CGImage? {
        let x0 = max(p.left, 0), y0 = max(p.top, 0)
        let x1 = min(p.left + p.width, width), y1 = min(p.top + p.height, height)
        guard x1 > x0, y1 > y0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in y0..<y1 {
            let src = ((y - p.top) * p.width + (x0 - p.left)) * 4
            let dst = (y * width + x0) * 4
            let n = (x1 - x0) * 4
            bytes.replaceSubrange(dst..<(dst + n), with: p.rgba[src..<(src + n)])
        }
        return LayerPictures.image(straight: bytes, width: width, height: height)
    }

    /// The part of a layer inside the whole, as its own picture, and its
    /// place: (picture, left, top). Nil when nothing is inside.
    static func croppedPicture(_ p: PSDPicture.Pixels, width: Int, height: Int) -> (CGImage, Int, Int)? {
        let x0 = max(p.left, 0), y0 = max(p.top, 0)
        let x1 = min(p.left + p.width, width), y1 = min(p.top + p.height, height)
        guard x1 > x0, y1 > y0 else { return nil }
        let w = x1 - x0, h = y1 - y0
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        var any = false
        for y in 0..<h {
            let src = ((y + y0 - p.top) * p.width + (x0 - p.left)) * 4
            bytes.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: p.rgba[src..<(src + w * 4)])
        }
        for i in stride(from: 3, to: bytes.count, by: 4) where bytes[i] != 0 { any = true; break }
        guard any, let image = LayerPictures.image(straight: bytes, width: w, height: h) else { return nil }
        return (image, x0, y0)
    }

    /// A row of a layered scrap as written: a layer's picture (any size,
    /// stretched over the whole; nil: empty) or a folder's rows.
    struct OutRow {
        var name: String
        var hidden: Bool
        var opacity: Float
        var expanded: Bool
        var picture: CGImage?
        /// Nil for a layer.
        var rows: [OutRow]?
        /// A layer clipped to the one under it (a clipping mask).
        var clipped = false
        /// A mask: written at fill opacity 0, so its own pixels don't show
        /// while the layers clipped to it show only where they lie.
        var maskOnly = false
    }

    /// Writes an 8-bit RGB .psd, `width` x `height`: the rows (top first)
    /// as layers and folders, and `composite` (premultiplied RGBA, the
    /// visible layers flattened) as its merged picture.
    static func write(width: Int, height: Int, rows: [OutRow], composite: [UInt8], resolution: Float = 0) -> Data? {
        guard width > 0, height > 0, composite.count >= width * height * 4 else { return nil }
        // File order: bottom first; a folder's end marker, its rows, its record.
        var layers: [PSDLayer] = []
        func cString(_ s: String) -> UnsafeMutablePointer<CChar>? { strdup(s) }
        func emit(_ rows: [OutRow]) {
            for r in rows.reversed() {
                var l = PSDLayer()
                l.name = cString(r.name)
                l.opacity = UInt8(max(0, min(255, (r.opacity * 255).rounded())))
                l.hidden = r.hidden ? 1 : 0
                l.blend = 0x6E6F_726D
                if let children = r.rows {
                    var end = PSDLayer()
                    end.name = cString("</Layer group>")
                    end.kind = UInt8(PSD_LAYER_FOLDER_END)
                    end.opacity = 255
                    end.blend = 0x6E6F_726D
                    layers.append(end)
                    emit(children)
                    l.kind = UInt8(r.expanded ? PSD_LAYER_FOLDER_OPEN : PSD_LAYER_FOLDER_CLOSED)
                    l.blend = 0x7061_7373   // 'pass': a folder passes its layers through
                } else {
                    l.kind = UInt8(PSD_LAYER_PIXELS)
                    l.clipping = r.clipped ? 1 : 0
                    l.maskOnly = r.maskOnly ? 1 : 0
                    if let image = r.picture {
                        var px = LayerPictures.pixels(image, width: width, height: height)
                        LayerPictures.unpremultiply(&px)
                        // Only the part that holds anything.
                        if let box = opaqueBox(px, width: width, height: height) {
                            // malloc'd, as psd_free frees it; copied row by row.
                            let m = malloc(box.w * box.h * 4)!.assumingMemoryBound(to: UInt8.self)
                            px.withUnsafeBufferPointer { src in
                                for y in 0..<box.h {
                                    let from = ((box.y + y) * width + box.x) * 4
                                    (m + y * box.w * 4).update(from: src.baseAddress! + from, count: box.w * 4)
                                }
                            }
                            l.rgba = m
                            l.left = Int32(box.x)
                            l.top = Int32(box.y)
                            l.width = Int32(box.w)
                            l.height = Int32(box.h)
                        }
                    }
                }
                layers.append(l)
            }
        }
        emit(rows)
        var doc = PSDDocument()
        doc.width = Int32(width)
        doc.height = Int32(height)
        doc.layerCount = Int32(layers.count)
        let list = malloc(max(layers.count, 1) * MemoryLayout<PSDLayer>.stride)!.assumingMemoryBound(to: PSDLayer.self)
        for (i, l) in layers.enumerated() { (list + i).initialize(to: l) }
        doc.layers = list
        var straight = composite
        LayerPictures.unpremultiply(&straight)
        let merged = malloc(width * height * 4)!.assumingMemoryBound(to: UInt8.self)
        straight.withUnsafeBufferPointer { merged.update(from: $0.baseAddress!, count: width * height * 4) }
        doc.composite = merged
        doc.resolution = resolution
        defer { psd_free(&doc) }
        var length = 0
        guard let bytes = psd_write(&doc, &length) else { return nil }
        defer { psd_free_bytes(bytes) }
        return Data(bytes: bytes, count: length)
    }

    /// The smallest box holding every pixel that isn't clear.
    private static func opaqueBox(_ px: [UInt8], width: Int, height: Int) -> (x: Int, y: Int, w: Int, h: Int)? {
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        px.withUnsafeBufferPointer { b in
            for y in 0..<height {
                var row = y * width * 4 + 3
                for x in 0..<width {
                    if b[row] != 0 {
                        if x < x0 { x0 = x }
                        if x > x1 { x1 = x }
                        if y < y0 { y0 = y }
                        y1 = y
                    }
                    row += 4
                }
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        return (x0, y0, x1 - x0 + 1, y1 - y0 + 1)
    }
}

// MARK: - Color groups

extension LayerStack {
    /// Pixels per inch.
    var resolution: Float { dpi ?? 300 }
    var printUnits: PrintUnits { units.flatMap { PrintUnits(rawValue: $0) } ?? .inches }
    /// The canvas color, sRGB 0...1.
    var paper: SIMD3<Float> { Self.rgb(canvasColor) ?? SIMD3<Float>(1, 1, 1) }

    /// The color groups: the folders at the top level, top first.
    var groups: [LayerNode] { rows.filter { $0.isFolder } }

    /// The group a layer (or a group) is in: a color group, or the
    /// planning layer's.
    func group(of id: UUID) -> LayerNode? {
        if let g = rows.first(where: { $0.id == id && $0.isFolder }) { return g }
        if let p = planning, p.id == id { return p }
        return folders(holding: id).first
    }

    /// A group's color, sRGB 0...1 (black when it has none).
    static func color(of group: LayerNode?) -> SIMD3<Float> {
        rgb(group?.color) ?? SIMD3<Float>(0, 0, 0)
    }

    /// The color a layer prints in: its group's.
    func inkColor(of id: UUID) -> SIMD3<Float> { Self.color(of: group(of: id)) }

    // MARK: Color versions

    /// Every group's color and the canvas's as they are now. For Undo
    /// (not for a version kept), the planning layer's color and opacity
    /// with them, as four numbers.
    func capturedColors(name: String, withPlanning: Bool = false) -> ColorVersion {
        var colors: [String: [Float]] = [:]
        for g in groups {
            let c = Self.color(of: g)
            colors[g.id.uuidString] = [c.x, c.y, c.z]
        }
        if withPlanning, let p = planning {
            let c = Self.color(of: p)
            colors[p.id.uuidString] = [c.x, c.y, c.z, p.opacity]
        }
        let p = paper
        return ColorVersion(id: UUID(), name: name, created: Date(), colors: colors, canvas: [p.x, p.y, p.z])
    }

    /// The colors of `v`: each group it has takes its color (groups made
    /// since keep theirs), and the canvas its color.
    /// Whether `a` and `b` hold the same colors (names and dates aside).
    static func sameColors(_ a: ColorVersion, _ b: ColorVersion) -> Bool {
        a.colors == b.colors && a.canvas == b.canvas
    }

    mutating func applyColors(_ v: ColorVersion) {
        for g in groups {
            if let c = v.colors[g.id.uuidString], c.count == 3 { update(g.id) { $0.color = c } }
        }
        if let p = planning, let c = v.colors[p.id.uuidString], c.count == 4 {
            planning?.color = Array(c[0..<3])
            planning?.opacity = c[3]
        }
        if v.canvas.count == 3 { canvasColor = v.canvas }
    }

    static func rgb(_ c: [Float]?) -> SIMD3<Float>? {
        guard let c = c, c.count >= 3 else { return nil }
        return SIMD3<Float>(c[0], c[1], c[2])
    }

    /// The groups bottom first, as they print: each shown or not, at its
    /// opacity, with its layers bottom first (shown ones, each at its
    /// own opacity times any folder's inside the group). A layer at the
    /// top level outside any group prints in black, as a group of its own.
    var printOrder: [PrintGroup] { rows.reversed().map { Self.printGroup($0) } }

    /// The planning layer as it is laid on screen, over what `printOrder`
    /// gives (none: no planning layer). It isn't in printOrder, which is
    /// what is printed and exported.
    var planningOrder: [PrintGroup] { planning.map { [Self.printGroup($0)] } ?? [] }

    typealias PrintGroup = (group: LayerNode, color: SIMD3<Float>, shown: Bool, opacity: Float,
                            layers: [(id: UUID, opacity: Float)])

    private static func printGroup(_ r: LayerNode) -> PrintGroup {
        var layers: [(id: UUID, opacity: Float)] = []
        func walk(_ rows: [LayerNode], opacity: Float) {
            for n in rows.reversed() where !n.hidden {
                if n.isFolder { walk(n.children, opacity: opacity * n.opacity) } else {
                    layers.append((n.id, opacity * n.opacity))
                }
            }
        }
        if r.isFolder { walk(r.children, opacity: 1) } else if !r.hidden { layers.append((r.id, r.opacity)) }
        return (group: r, color: Self.color(of: r.isFolder ? r : nil), shown: !r.hidden,
                opacity: r.isFolder ? r.opacity : 1, layers: layers)
    }
}

extension LayerPictures {
    /// A picture of ink (black, alpha the ink) through a layer's levels and
    /// threshold (nil: as it is).
    static func toned(_ image: CGImage, _ tone: LayerTone?) -> CGImage {
        guard let t = tone, !t.isNeutral else { return image }
        var c = coverage(image, width: image.width, height: image.height)
        Coverage.tone(&c, t)
        return Self.image(straight: Coverage.rgba(c), width: image.width, height: image.height) ?? image
    }

    /// A picture of the whole page, moved by `share` of its size (nil: as
    /// it is); what goes past its edge is left out.
    static func slid(_ image: CGImage, by share: SIMD2<Double>?) -> CGImage {
        guard let d = share else { return image }
        let x = Int((d.x * Double(image.width)).rounded()), y = Int((d.y * Double(image.height)).rounded())
        guard x != 0 || y != 0 else { return image }
        return placed(image, x: x, y: y, inWidth: image.width, height: image.height,
                      scaledTo: image.width, image.height) ?? image
    }

    /// A picture's ink (its alpha), stretched over width x height.
    static func coverage(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: max(width, 0) * max(height, 0))
        guard width > 0, height > 0 else { return out }
        // Drawn straight into alpha alone; through RGBA if that is refused.
        let drawn: Bool = out.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if drawn { return out }
        let px = pixels(image, width: width, height: height)
        for p in 0..<out.count { out[p] = px[p * 4 + 3] }
        return out
    }

    /// Each group's ink, bottom first: its shown layers' pictures laid one
    /// over another. Hidden groups are left out unless `hidden`.
    static func groupCoverages(_ s: LayerStack, pictures: [UUID: CGImage], width: Int, height: Int,
                               hidden: Bool = false)
        -> [(group: LayerNode, color: SIMD3<Float>, opacity: Float, coverage: [UInt8])] {
        let clips = s.clipBases
        return s.printOrder.compactMap { g in
            guard g.shown || hidden else { return nil }
            var acc = [UInt8](repeating: 0, count: width * height)
            // Bottom first, so a clipping layer comes before the layers
            // clipped to it, which show only where it has ink. A clipping
            // layer is a mask: its own ink doesn't print.
            var bases: [UUID: [UInt8]] = [:]
            let clipping = Set(clips.values)
            for l in g.layers {
                guard let image = pictures[l.id], !s.isClippedAway(l.id, clips: clips) else { continue }
                autoreleasepool {
                    var c = coverage(image, width: width, height: height)
                    Coverage.tone(&c, s.node(l.id)?.tone)
                    if let b = clips[l.id] {
                        guard let mask = bases[b] else { return }
                        Coverage.clip(&c, by: mask)
                    }
                    if clipping.contains(l.id) {
                        bases[l.id] = c
                        return
                    }
                    Coverage.accumulate(&acc, c, opacity: l.opacity)
                }
            }
            return (g.group, g.color, g.opacity, acc)
        }
    }

    /// The print as it will look, premultiplied RGBA: the canvas color
    /// (left clear when `canvas` is false), then every shown group's ink
    /// in its color.
    static func composite(_ s: LayerStack, pictures: [UUID: CGImage], width: Int, height: Int,
                          canvas: Bool = true) -> [UInt8] {
        let groups = groupCoverages(s, pictures: pictures, width: width, height: height)
        return Coverage.composite(groups.map { ($0.coverage, $0.color, $0.opacity) },
                                  canvas: canvas ? s.paper : nil, count: width * height)
    }

}

// MARK: - A layer's ink, as the canvas shows it

extension LayerPictures {
    /// A layer's ink from its picture file, stretched over width x height
    /// canvas pixels, cropped to where it has any (none: no file yet).
    static func ink(file: URL, width: Int, height: Int) -> LayerCoverage {
        guard width > 0, height > 0, FileManager.default.fileExists(atPath: file.path) else { return LayerCoverage() }
        return autoreleasepool {
            guard let image = read(file) else { return LayerCoverage() }
            let plane = coverage(image, width: width, height: height)
            return plane.withUnsafeBytes { LayerCoverage(cropping: $0, width: width, height: height, stride: width) }
        }
    }

    /// The ink `draw` lays (black, in project pixels, y down) on a width x
    /// height canvas at `scale` canvas pixels a project pixel, drawn only
    /// within `bounds` (project pixels, where it can fall) and cropped to
    /// where it has any.
    static func ink(width: Int, height: Int, scale k: CGFloat, bounds: CGRect,
                    _ draw: (CGContext) -> Void) -> LayerCoverage {
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let b = CGRect(x: bounds.minX * k, y: bounds.minY * k, width: bounds.width * k, height: bounds.height * k)
            .insetBy(dx: -2, dy: -2).integral.intersection(canvas)
        guard !b.isNull, b.width >= 1, b.height >= 1 else { return LayerCoverage() }
        let x0 = Int(b.minX), y0 = Int(b.minY), w = Int(b.width), h = Int(b.height)
        func setUp(_ ctx: CGContext) {
            // Canvas pixels from (x0, y0), y down, then project pixels.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -CGFloat(x0), y: -CGFloat(y0))
            ctx.scaleBy(x: k, y: k)
            ctx.interpolationQuality = .high
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)
        }
        var plane = [UInt8](repeating: 0, count: w * h)
        // Straight into alpha alone; through RGBA if that is refused.
        let drawn: Bool = plane.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            setUp(ctx)
            draw(ctx)
            return true
        }
        if !drawn {
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            let ok: Bool = rgba.withUnsafeMutableBytes { p in
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                setUp(ctx)
                draw(ctx)
                return true
            }
            guard ok else { return LayerCoverage() }
            rgba.withUnsafeBytes { s in
                plane.withUnsafeMutableBytes { d in
                    for i in 0..<(w * h) { d[i] = s[i * 4 + 3] }
                }
            }
        }
        return plane.withUnsafeBytes { LayerCoverage(cropping: $0, width: w, height: h, stride: w, x: x0, y: y0) }
    }

    /// Where a box `size` across, turned by `rotation` about its middle at
    /// `center`, reaches (the same units).
    static func turnedBox(center: SIMD2<Float>, size: SIMD2<Float>, rotation: Float) -> CGRect {
        let c = cos(rotation), s = sin(rotation)
        let hx = size.x / 2, hy = size.y / 2
        let ex = abs(c) * hx + abs(s) * hy, ey = abs(s) * hx + abs(c) * hy
        return CGRect(x: CGFloat(center.x - ex), y: CGFloat(center.y - ey), width: CGFloat(2 * ex), height: CGFloat(2 * ey))
    }

    /// A layer's picture (a PNG: black, alpha its ink) of `ink` on a width
    /// x height canvas.
    static func png(_ ink: LayerCoverage, width: Int, height: Int) -> Data? {
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        if !ink.isEmpty {
            ink.bytes.withUnsafeBufferPointer { src in
                rgba.withUnsafeMutableBufferPointer { dst in
                    floodfill_ink_to_rgba(src.baseAddress, Int32(ink.width), Int32(ink.height), Int32(ink.x), Int32(ink.y),
                                          dst.baseAddress, Int32(width), Int32(height))
                }
            }
        }
        return image(premultiplied: rgba, width: width, height: height).flatMap { png($0) }
    }
}

// MARK: - Export formats

/// What Export writes: for the print shop, the films (Colors: a
/// black-and-white PNG per shown color group, separated as `Separation`
/// says); the print as a transparent PNG or a JPEG (on the canvas color);
/// or a Photoshop file of the groups and their layers.
enum ExportFormat: Equatable {
    case colors(Separation)
    case png
    case psd
    case jpeg

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png, .colors: return "png"
        case .psd: return "psd"
        }
    }

    /// The Export menu, in its order (Colors (subtractive) the default).
    static let menu: [(title: String, format: ExportFormat)] = [
        ("Colors (subtractive)", .colors(.subtractive)),
        ("Colors (additive)", .colors(.additive)),
        ("Colors (unchanged)", .colors(.unchanged)),
        ("PNG (transparent)", .png),
        ("PSD", .psd),
        ("JPG", .jpeg),
    ]
}

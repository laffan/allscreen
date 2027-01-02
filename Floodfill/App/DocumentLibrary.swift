// DocumentLibrary.swift
//
// Saved projects (ProjectBrowser.swift shows them). A project is a
// layered drawing (see LayeredScrap.swift): an empty drawing the grid
// shows, <id>.layers (JSON: its color groups and their layers, its
// canvas color and resolution), and a drawing for each layer, hidden
// from the grid, each with its picture, <layer id>.layer.png. Every
// drawing (the project's own and each layer) is four files in
// Application Support/Drawings, named by its id:
//   <id>.carnet the recorded strokes (StrokeDocument.encoded; the
//               extension is the engine's, shared with Carnet)
//   <id>.json   name, canvas size and last edit, so the list opens
//               without reading the strokes
//   <id>.jpg    a thumbnail of the canvas
//   <id>.canvas the canvas as it was left (CanvasSnapshot, LZFSE), so the
//               drawing opens without being redrawn
// Writes go through one background queue, in order, atomically; saved
// canvases through a second one, so compressing them never holds up the
// strokes.

import Compression
import ImageIO
import UIKit

final class DocumentLibrary {

    struct Entry: Codable {
        var id: UUID
        var name: String
        var width: Int
        var height: Int
        var modified: Date
        /// When the drawing was first saved (nil for drawings saved before
        /// this was kept).
        var created: Date? = nil
    }

    /// Projects' layers (see LayeredScrap.swift).
    private(set) var stacks: [LayerStack] = []
    /// The projects, most recently changed first.
    private(set) var projects: [Entry] = []

    private let folder: URL
    private let queue = DispatchQueue(label: "io.natelaffan.floodfillstudio.documents", qos: .utility)
    private let canvasQueue = DispatchQueue(label: "io.natelaffan.floodfillstudio.documents.canvas", qos: .utility)
    private(set) var entries: [Entry] = []

    init() {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        folder = base.appendingPathComponent("Drawings", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reload()
        sweepReferences()
    }

    private func url(_ id: UUID, _ ext: String) -> URL {
        folder.appendingPathComponent("\(id.uuidString).\(ext)")
    }

    /// A guide kept beside a drawing while the app is away (see
    /// Renderer.KeptGuide), written at once; nil removes it.
    func writeKeptGuide(_ data: Data?, for id: UUID) {
        let target = url(id, "guide")
        if let d = data {
            try? d.write(to: target, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: target)
        }
    }

    func keptGuide(for id: UUID) -> Data? {
        try? Data(contentsOf: url(id, "guide"))
    }

    /// Reads the list from disk, most recently edited first.
    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        entries = files.filter { $0.pathExtension == "json" }.compactMap { f in
            guard let data = try? Data(contentsOf: f), let e = try? decoder.decode(Entry.self, from: data),
                  FileManager.default.fileExists(atPath: url(e.id, "carnet").path) else { return nil }
            return e
        }
        entries.sort { $0.modified > $1.modified }
        let present = Set(entries.map(\.id))
        stacks = files.filter { $0.pathExtension == "layers" }.compactMap { f in
            guard let data = try? Data(contentsOf: f), let s = try? decoder.decode(LayerStack.self, from: data),
                  present.contains(s.id) else { return nil }
            return s
        }
        rebuildItems()
    }

    private func rebuildItems() {
        let ids = Set(stacks.map(\.id))
        projects = entries.filter { ids.contains($0.id) }.sorted { $0.modified > $1.modified }
    }

    func entry(_ id: UUID) -> Entry? { entries.first { $0.id == id } }

    func stack(_ id: UUID) -> LayerStack? { stacks.first { $0.id == id } }

    /// The project a drawing is a layer of, its planning layer included
    /// (nil for any other drawing).
    func stack(ofLayer id: UUID) -> LayerStack? { stacks.first { $0.layerIDs.contains(id) || $0.planningLayer == id } }

    /// Keeps a project's groups and layers (main thread; written in the background).
    func writeStack(_ s: LayerStack) {
        if let i = stacks.firstIndex(where: { $0.id == s.id }) { stacks[i] = s } else { stacks.append(s) }
        rebuildItems()
        let target = url(s.id, "layers")
        queue.async {
            if let data = try? JSONEncoder().encode(s) { try? data.write(to: target, options: .atomic) }
        }
    }

    private func layerPictureURL(_ id: UUID) -> URL { url(id, "layer.png") }

    /// A layer's picture: its marks alone, as a transparent export (nil
    /// when it has none yet: an empty layer). Reads the file.
    func layerPicture(_ id: UUID) -> CGImage? {
        Self.readPicture(layerPictureURL(id)).map { LayerPictures.slid($0, by: pictureShift(id)) }
    }

    /// How far a layer's picture shows from where it was made, as a share
    /// of the page (LayerNode.pictureShift).
    private func pictureShift(_ id: UUID) -> SIMD2<Double>? {
        guard let s = stack(ofLayer: id), s.width > 0, s.height > 0, let d = s.node(id)?.pictureShift else { return nil }
        return SIMD2<Double>(Double(d.x) / Double(s.width), Double(d.y) / Double(s.height))
    }

    /// A picture file, if there is one (no error is logged when not).
    private static func readPicture(_ file: URL) -> CGImage? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return LayerPictures.read(file)
    }

    /// Reads layers' pictures once the writes queued so far are done, and
    /// hands them (by layer; a layer with none is left out) to `work`, on
    /// a background queue.
    func readLayerPictures(_ ids: [UUID], then work: @escaping ([UUID: CGImage]) -> Void) {
        let files = ids.map { ($0, layerPictureURL($0), pictureShift($0)) }
        queue.async {
            var out: [UUID: CGImage] = [:]
            for (id, file, shift) in files {
                if let image = Self.readPicture(file) { out[id] = LayerPictures.slid(image, by: shift) }
            }
            DispatchQueue.global(qos: .userInitiated).async { work(out) }
        }
    }

    /// Layers' ink (see LayerInk.swift) read from their pictures, each
    /// stretched over a width x height canvas, once the writes queued so
    /// far are done: a few at a time, in the background. A layer with no
    /// picture has none; one moved with its color group is where its
    /// picture was made (LayerNode.pictureShift). `work` runs on the main
    /// queue.
    func readLayerInks(_ ids: [UUID], width: Int, height: Int, then work: @escaping ([UUID: LayerCoverage]) -> Void) {
        let files = ids.map { ($0, layerPictureURL($0)) }
        queue.async {
            DispatchQueue.global(qos: .userInitiated).async {
                let read = InksRead()
                // Each picture is decoded whole (4 bytes a pixel): a few at once.
                let workers = min(3, files.count)
                DispatchQueue.concurrentPerform(iterations: workers) { k in
                    var i = k
                    while i < files.count {
                        read.add(files[i].0, LayerPictures.ink(file: files[i].1, width: width, height: height))
                        i += workers
                    }
                }
                let out = read.inks
                DispatchQueue.main.async { work(out) }
            }
        }
    }

    /// Ink read by several threads at once.
    private final class InksRead: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var inks: [UUID: LayerCoverage] = [:]
        func add(_ id: UUID, _ ink: LayerCoverage) {
            lock.lock()
            inks[id] = ink
            lock.unlock()
        }
    }

    /// What becomes of a closed pattern layer's picture as it moves with
    /// its color group.
    enum PatternMove {
        case ink(LayerCoverage)
        /// Its copies turn about the page's middle: it can't go along.
        case radial
        /// Its drawing could not be read.
        case unread
    }

    /// A closed pattern layer's ink on a width x height canvas, once it
    /// has gone from `a` to `b` (project pixels, of which the page is
    /// `page` across: LayerNode.shift before and after). Its picture, as
    /// it is at `a`, holds the whole tile, which each pixel is taken from.
    /// In the background, after the writes queued so far; `work` runs on
    /// the main queue.
    func movePattern(_ id: UUID, from a: SIMD2<Float>, to b: SIMD2<Float>, page: Int, width: Int, height: Int,
                     then work: @escaping (PatternMove) -> Void) {
        let drawing = url(id, "carnet"), picture = layerPictureURL(id)
        func moved() -> PatternMove {
            guard let data = try? Data(contentsOf: drawing), let doc = try? StrokeDocument.decode(data),
                  let pattern = doc.pattern, doc.size.x > 0, page > 0 else { return .unread }
            if pattern.mode == .radial { return .radial }
            guard let image = Self.readPicture(picture) else { return .ink(LayerCoverage()) }
            let size = SIMD2<Float>(Float(width), Float(height)), k = size.x / Float(page)
            var tiling = PatternTiling(pattern, scale: doc.canvasSize.width == width ? doc.scale : size.x / doc.size.x,
                                       shift: doc.patternShift, canvas: size)
            // (As StrokeDocument.slide will move its tile when it opens.)
            let was = tiling.slide(by: a * k, size: size), now = tiling.slide(by: b * k, size: size)
            tiling.x0 += was.x
            tiling.y0 += was.y
            let ink = tiling.slid(LayerPictures.coverage(image, width: width, height: height), by: now - was,
                                  width: width, height: height)
            return .ink(ink.withUnsafeBytes { LayerCoverage(cropping: $0, width: width, height: height, stride: width) })
        }
        queue.async {
            DispatchQueue.global(qos: .userInitiated).async {
                let made = autoreleasepool { moved() }
                DispatchQueue.main.async { work(made) }
            }
        }
    }

    /// A small picture of a layer's marks on white (the layers list), on
    /// the main queue; nil when it has none yet.
    func layerThumbnail(_ id: UUID, maxSide: Int, then done: @escaping (UIImage?) -> Void) {
        let file = layerPictureURL(id)
        let tone = stack(ofLayer: id)?.node(id)?.tone
        let shift = pictureShift(id)
        queue.async {
            DispatchQueue.global(qos: .utility).async {
                // Read small (ImageIO scales it as it decodes), then laid on white.
                var small: CGImage?
                if FileManager.default.fileExists(atPath: file.path),
                   let source = CGImageSourceCreateWithURL(file as CFURL, nil) {
                    small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways as String: true,
                        // (Larger for a threshold and the like, which would
                        // lose thin lines already blurred small.)
                        kCGImageSourceThumbnailMaxPixelSize as String: tone == nil ? maxSide : maxSide * 4,
                    ] as CFDictionary)
                }
                let thumb = small.flatMap {
                    LayerPictures.thumbnail(LayerPictures.toned(LayerPictures.slid($0, by: shift), tone), maxSide: maxSide)
                }
                DispatchQueue.main.async { done(thumb.map { UIImage(cgImage: $0) }) }
            }
        }
    }

    /// Keeps a layer's picture (a PNG of its transparent export) as of the
    /// drawing's version `of` (its modified date). `done` runs on the main
    /// queue once it is written.
    func saveLayerPicture(_ id: UUID, png: Data, of version: Date, then done: (() -> Void)? = nil) {
        guard var s = stack(ofLayer: id) else { return }
        s.pictureOf[id] = version
        writeStack(s)
        let target = layerPictureURL(id)
        queue.async {
            try? png.write(to: target, options: .atomic)
            if let done = done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// A layer's picture is none (its drawing is empty) as of `version`:
    /// its file goes. `done` runs on the main queue once it has.
    func clearLayerPicture(_ id: UUID, of version: Date, then done: (() -> Void)? = nil) {
        guard var s = stack(ofLayer: id) else { return }
        s.pictureOf[id] = version
        writeStack(s)
        let target = layerPictureURL(id)
        queue.async {
            try? FileManager.default.removeItem(at: target)
            if let done = done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// Whether a layer's picture is older than its drawing.
    func layerPictureIsStale(_ id: UUID) -> Bool {
        guard let s = stack(ofLayer: id), let e = entry(id) else { return false }
        guard let at = s.pictureOf[id] else { return true }
        return e.modified > at
    }

    /// Saves a thumbnail already encoded as JPEG.
    func saveThumbnail(_ id: UUID, jpeg: Data, then done: (() -> Void)? = nil) {
        let target = url(id, "jpg")
        queue.async {
            try? jpeg.write(to: target, options: .atomic)
            DispatchQueue.main.async {
                self.thumbnailWritten[id] = Date()
                done?()
            }
        }
    }

    /// When each thumbnail was last written (this run; main thread), so a
    /// thumbnail kept for showing is read again once it is newer, even
    /// when its project's date has not moved (a cropped copy's).
    private(set) var thumbnailWritten: [UUID: Date] = [:]

    /// A new, empty layer of a layered scrap, its drawing saved: `doc`
    /// (made by the renderer, of the scrap's size) goes in `slot`.
    func addLayer(_ doc: StrokeDocument, to stackID: UUID, at slot: LayerSlot) {
        guard var s = stack(stackID) else { return }
        s.insert(LayerNode(id: doc.id, name: doc.name, isFolder: false), at: slot)
        s.current = doc.id
        s.modified = Date()
        save(doc)
        writeStack(s)
    }

    /// Gives a project its planning layer, its drawing `doc` (empty, of the
    /// project's size), if it has none. Returns its group.
    @discardableResult
    func addPlanningLayer(_ doc: StrokeDocument, to stackID: UUID) -> LayerNode? {
        guard var s = stack(stackID) else { return nil }
        if let p = s.planning { return p }
        let p = LayerStack.planningGroup(layer: doc.id)
        s.planning = p
        s.modified = Date()
        save(doc)
        writeStack(s)
        return p
    }

    /// An image layer (see PictureLayers): its drawing (empty: it is not
    /// painted on) and the picture it keeps, `original`, in `slot`.
    func addImageLayer(_ doc: StrokeDocument, image: ImageLayer, original: Data, to stackID: UUID,
                       at slot: LayerSlot) {
        guard var s = stack(stackID) else { return }
        s.insert(LayerNode(id: doc.id, name: doc.name, isFolder: false, image: image), at: slot)
        s.current = doc.id
        s.modified = Date()
        save(doc)
        writeStack(s)
        let target = url(doc.id, "image")
        queue.async { try? original.write(to: target, options: .atomic) }
    }

    /// Deletes the picture an image layer kept (once it is a drawing
    /// layer: see LayerNode.image).
    func dropImageOriginal(_ id: UUID) {
        let original = url(id, "image")
        queue.async { try? FileManager.default.removeItem(at: original) }
    }

    /// Adds a text layer (see TextLayers) to a project at `slot`, open.
    /// Its picture is drawn by the caller.
    func addTextLayer(_ doc: StrokeDocument, text: TextLayer, to stackID: UUID, at slot: LayerSlot) {
        guard var s = stack(stackID) else { return }
        s.insert(LayerNode(id: doc.id, name: doc.name, isFolder: false, text: text), at: slot)
        s.current = doc.id
        s.modified = Date()
        save(doc)
        writeStack(s)
    }

    /// The picture an image layer keeps, read once the writes queued so far
    /// are done; `then` runs on a background queue.
    func readImageOriginal(_ id: UUID, then work: @escaping (Data?) -> Void) {
        let file = url(id, "image")
        queue.async {
            let data = try? Data(contentsOf: file)
            DispatchQueue.global(qos: .userInitiated).async { work(data) }
        }
    }

    // MARK: Reference images

    /// Keeps a reference image's picture (ReferenceImages.kept); the
    /// caller puts the image in its project.
    func writeReference(_ id: UUID, _ data: Data) {
        let file = url(id, "reference")
        queue.async { try? data.write(to: file, options: .atomic) }
    }

    /// A reference image's picture, read once the writes queued so far are
    /// done; `done` runs on the main queue.
    func readReference(_ id: UUID, then done: @escaping (UIImage?) -> Void) {
        let file = url(id, "reference")
        queue.async {
            let data = try? Data(contentsOf: file)
            DispatchQueue.global(qos: .userInitiated).async {
                let image = data.flatMap { UIImage(data: $0) }
                let ready = image?.preparingForDisplay() ?? image
                DispatchQueue.main.async { done(ready) }
            }
        }
    }

    /// Deletes the pictures of reference images no project has any more.
    func deleteReferences(_ ids: [UUID]) {
        let kept = Set(stacks.flatMap { ($0.references ?? []).map(\.id) })
        let files = ids.filter { !kept.contains($0) }.map { url($0, "reference") }
        guard !files.isEmpty else { return }
        queue.async { for f in files { try? FileManager.default.removeItem(at: f) } }
    }

    /// The pictures left of reference images deleted when the app was
    /// ended before it let go of them (deleting one can be undone until
    /// then). Not when a project's file can't be read: they may be its.
    private func sweepReferences() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard files.filter({ $0.pathExtension == "layers" }).count == stacks.count else { return }
        deleteReferences(files.filter { $0.pathExtension == "reference" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    /// Takes a row out of a layered scrap: a layer's drawing and picture,
    /// or a folder with all it holds. The scrap keeps at least one layer
    /// (the caller checks).
    func deleteRow(_ id: UUID, of stackID: UUID) {
        guard var s = stack(stackID), let n = s.remove(id) else { return }
        var gone: [UUID] = []
        func walk(_ r: LayerNode) {
            if r.isFolder { r.children.forEach(walk) } else { gone.append(r.id) }
        }
        walk(n)
        for g in gone { s.pictureOf[g] = nil }
        if let c = s.current, gone.contains(c) { s.current = nil }
        s.modified = Date()
        writeStack(s)
        for g in gone { deleteLayerFiles(g) }
    }

    /// Deletes an unassigned item of a project (a layer, or a folder and
    /// its layers) with its files.
    func deleteUnassigned(_ id: UUID, of stackID: UUID) {
        guard var s = stack(stackID), let n = s.takeUnassigned(id) else { return }
        let gone = LayerStack.layers(of: n).map(\.id)
        for g in gone { s.pictureOf[g] = nil }
        s.modified = Date()
        writeStack(s)
        for g in gone { deleteLayerFiles(g) }
    }

    private func deleteLayerFiles(_ id: UUID) {
        delete(id)
        let picture = layerPictureURL(id), original = url(id, "image")
        queue.async {
            try? FileManager.default.removeItem(at: picture)
            try? FileManager.default.removeItem(at: original)
        }
    }

    /// Renames a row; a layer's drawing takes the name too.
    func renameRow(_ id: UUID, of stackID: UUID, to name: String) {
        guard var s = stack(stackID) else { return }
        s.update(id) { $0.name = name }
        writeStack(s)
        if entry(id) != nil { rename(id, to: name) }
    }

    /// Makes a project of a Photoshop file's picture (see PSDImportPlan:
    /// its folders become color groups), `name`, `reference` picture
    /// pixels to a reference pixel (brushes and paper are sized in those),
    /// drawn at `scale` canvas pixels per reference pixel (`reference`
    /// itself, or less when the picture is too large for the iPad), on
    /// paper `surface`, `dpi` picture pixels per inch: each
    /// layer a drawing of its ink placed as an image (so its marks can be
    /// painted over and moved like a pasted picture's), with its picture
    /// as it came. Main thread; the pictures are made and written in the
    /// background, several layers at once as far as `memory` (bytes the
    /// app may still take) allows. `progress` (0...1) and `completion`
    /// (the project's id, nil if it could not be made, and how many groups
    /// were merged to keep to the limit) run on the main queue.
    func importPicture(_ picture: PSDPicture, name: String, reference: Float, scale: Float, surface: Int,
                       dpi: Float, memory: Int, progress: @escaping (Double) -> Void,
                       completion: @escaping (UUID?, Int) -> Void) {
        let width = picture.width, height = picture.height
        let size = SIMD2<Float>(Float(width), Float(height)) / reference
        let folder = self.folder
        DispatchQueue.global(qos: .userInitiated).async {
            let plan = PSDImportPlan(picture)
            // Every layer in one list (the groups', then the unassigned's),
            // made in any order.
            let leaves = plan.allLayers
            // The grid's thumbnail is made from a small picture of each.
            let k = min(1, 512 / Double(max(width, height)))
            let tw = max(1, Int(Double(width) * k)), th = max(1, Int(Double(height) * k))
            var made = [(doc: StrokeDocument, small: CGImage?)?](repeating: nil, count: leaves.count)
            let lock = NSLock()
            var next = 0, done = 0
            let workers = Self.importWorkers(width: width, height: height, layers: leaves.count, memory: memory)
            DispatchQueue.concurrentPerform(iterations: workers) { _ in
                while true {
                    lock.lock()
                    let i = next
                    next += 1
                    lock.unlock()
                    guard i < leaves.count else { return }
                    let l = leaves[i]
                    let doc = StrokeDocument(name: l.name.isEmpty ? "Layer" : l.name, size: size, scale: scale,
                                             surface: surface)
                    var small: CGImage?
                    if let px = l.pixels {
                        autoreleasepool {
                            // Its marks: the part inside the whole, placed.
                            var ink = px
                            ink.rgba = Coverage.rgba(px.rgba)
                            let crop = PSDFile.croppedPicture(ink, width: width, height: height)
                            let cropPNG = crop.flatMap { LayerPictures.png($0.0) }
                            // Its picture: black ink over the whole (the same PNG
                            // when the layer covers it all).
                            let covers = crop.map { $0.1 == 0 && $0.2 == 0 && $0.0.width == width && $0.0.height == height }
                            var wholePNG = covers == true ? cropPNG : nil
                            if covers != true {
                                let whole = Coverage.placed(px, coverage: px.rgba, width: width, height: height)
                                wholePNG = LayerPictures.image(straight: Coverage.rgba(whole), width: width, height: height)
                                    .flatMap { LayerPictures.png($0) }
                            }
                            if let png = wholePNG {
                                try? png.write(to: folder.appendingPathComponent("\(doc.id.uuidString).layer.png"),
                                               options: .atomic)
                            }
                            if let (part, x, y) = crop, let png = cropPNG {
                                let placed = PlacedImage(data: [UInt8](png), width: part.width, height: part.height)
                                let center = SIMD2<Float>(Float(x) + Float(part.width) / 2,
                                                          Float(y) + Float(part.height) / 2) / reference
                                doc.recordImage(placed, at: Placement(center: center, scale: 1 / reference, rotation: 0),
                                                time: 0)
                                small = LayerPictures.placed(part, x: x, y: y, inWidth: width, height: height,
                                                             scaledTo: tw, th)
                            }
                        }
                    }
                    lock.lock()
                    made[i] = (doc, small)
                    done += 1
                    let share = Double(done) / Double(max(leaves.count, 1))
                    lock.unlock()
                    DispatchQueue.main.async { progress(share * 0.9) }
                }
            }
            var docs = made.compactMap { $0?.doc }
            var cursor = 0
            func nodes(_ layers: [PSDImportPlan.Layer]) -> [LayerNode] {
                layers.map { l -> LayerNode in
                    let doc = made[cursor]?.doc ?? StrokeDocument(name: "Layer", size: size, scale: scale, surface: surface)
                    if made[cursor] == nil { docs.append(doc) }
                    cursor += 1
                    return LayerNode(id: doc.id, name: doc.name, isFolder: false, hidden: l.hidden, opacity: l.opacity)
                }
            }
            var rows: [LayerNode] = plan.groups.map { g in
                LayerNode(id: UUID(), name: g.name, isFolder: true, hidden: g.hidden, opacity: g.opacity,
                          expanded: g.expanded, children: nodes(g.layers), color: [g.color.x, g.color.y, g.color.z])
            }
            // In no group: a folder stays a folder of its layers; a layer
            // alone stays one (its own hidden and opacity).
            let unassigned: [LayerNode] = plan.unassigned.map { u in
                let layers = nodes(u.layers)
                guard u.isFolder else {
                    var n = layers[0]
                    n.hidden = u.hidden
                    n.opacity = u.opacity
                    return n
                }
                return LayerNode(id: UUID(), name: u.name, isFolder: true, hidden: u.hidden, opacity: u.opacity,
                                 expanded: true, children: layers)
            }
            // A file of canvas alone: one empty group to draw in.
            if rows.isEmpty {
                let doc = StrokeDocument(name: "Layer 1", size: size, scale: scale, surface: surface)
                docs.append(doc)
                rows = [LayerNode(id: UUID(), name: ColorGroups.defaultName(0), isFolder: true,
                                  children: [LayerNode(id: doc.id, name: doc.name, isFolder: false)],
                                  color: ColorGroups.starting[0])]
            }
            let canvas: [Float] = plan.canvas.map { [$0.x, $0.y, $0.z] } ?? [1, 1, 1]
            // The grid's thumbnail: every group shown in its color.
            // As large as the canvas (the picture's size, or less when it
            // was too large).
            let c = StrokeDocument.canvasSize(size: size, scale: scale)
            var probe = LayerStack(id: UUID(), width: c.width, height: c.height, rows: rows, current: nil,
                                   modified: Date())
            probe.canvasColor = canvas
            if !unassigned.isEmpty {
                probe.unassigned = unassigned
                probe.assignPending = true
            }
            var pictures: [UUID: CGImage] = [:]
            for m in made { if let m = m, let small = m.small { pictures[m.doc.id] = small } }
            let thumb = LayerPictures.image(premultiplied: LayerPictures.composite(probe, pictures: pictures,
                                                                                    width: tw, height: th),
                                            width: tw, height: th).flatMap { LayerPictures.jpeg($0, maxSide: 512) }
            DispatchQueue.main.async {
                let project = StrokeDocument(name: name, size: size, scale: scale, surface: surface)
                probe.id = project.id
                probe.dpi = dpi * scale / reference
                probe.units = PrintUnits.inches.rawValue
                for d in docs {
                    self.save(d)
                    probe.pictureOf[d.id] = d.modified
                }
                // The top layer that holds anything opens first.
                let filled = probe.layerIDs.first { id in docs.first { $0.id == id }?.isEmpty == false }
                probe.current = filled ?? probe.layerIDs.first
                self.save(project)
                self.writeStack(probe)
                if let thumb = thumb { self.saveThumbnail(project.id, jpeg: thumb) }
                progress(1)
                completion(project.id, plan.merged)
            }
        }
    }

    /// How many layers of a picture to make at once: one per core, as far
    /// as `memory` allows (each takes about three copies of the whole
    /// picture while its pictures are made), and at least one.
    static func importWorkers(width: Int, height: Int, layers: Int, memory: Int) -> Int {
        let each = max(width * height * 4 * 3, 1)
        let spare = max(memory - (600 << 20), 0) / 2
        let cores = max(ProcessInfo.processInfo.activeProcessorCount, 1)
        return max(1, min(cores, layers, spare / each))
    }

    /// Remembers the layer a project was last open at.
    func setCurrentLayer(_ id: UUID) {
        guard var s = stack(ofLayer: id), s.current != id else { return }
        s.current = id
        writeStack(s)
    }

    func contains(_ id: UUID) -> Bool { entries.contains { $0.id == id } }

    /// Bytes of the drawing's strokes on disk.
    func fileSize(_ id: UUID) -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url(id, "carnet").path)
        return (attrs?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Bytes on disk of everything kept for a drawing (its strokes,
    /// details, thumbnail and saved canvas), and for a project its layers'
    /// and its cover too).
    func bytesOnDisk(_ id: UUID) -> Int {
        func size(_ u: URL) -> Int {
            let attrs = try? FileManager.default.attributesOfItem(atPath: u.path)
            return (attrs?[.size] as? NSNumber)?.intValue ?? 0
        }
        let own = ["carnet", "json", "jpg", "canvas"].reduce(0) { $0 + size(url(id, $1)) }
        if let s = stack(id) {
            return own + size(url(id, "layers"))
                + (s.references ?? []).reduce(0) { $0 + size(url($1.id, "reference")) }
                + s.allLayerIDs.reduce(0) { $0 + bytesOnDisk($1) + size(layerPictureURL($1)) }
        }
        return own
    }

    /// When a drawing's files were last written (its strokes), or nil.
    func strokesWritten(_ id: UUID) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url(id, "carnet").path)
        return attrs?[.modificationDate] as? Date
    }

    func thumbnail(_ id: UUID) -> UIImage? {
        UIImage(contentsOfFile: url(id, "jpg").path)
    }

    /// Saves the document's strokes and details. Call on the main thread:
    /// the strokes are encoded now, written in the background.
    func save(_ doc: StrokeDocument) {
        let size = doc.canvasSize
        // A drawing already listed keeps the date it was first saved (none
        // for one saved before that was kept); a new one starts now.
        let created: Date? = entries.first(where: { $0.id == doc.id }).map { $0.created } ?? Date()
        let entry = Entry(id: doc.id, name: doc.name, width: size.width, height: size.height, modified: doc.modified,
                          created: created)
        let data = doc.encoded()
        if let i = entries.firstIndex(where: { $0.id == doc.id }) { entries.remove(at: i) }
        entries.insert(entry, at: 0)
        entries.sort { $0.modified > $1.modified }
        if var s = stack(ofLayer: doc.id) {
            // A layer's change is its scrap's.
            if doc.modified > s.modified {
                s.modified = doc.modified
                writeStack(s)
            }
            if let i = entries.firstIndex(where: { $0.id == s.id }), doc.modified > entries[i].modified {
                entries[i].modified = doc.modified
                let scrap = entries[i], target = url(s.id, "json")
                entries.sort { $0.modified > $1.modified }
                rebuildItems()
                queue.async {
                    if let info = try? JSONEncoder().encode(scrap) { try? info.write(to: target, options: .atomic) }
                }
            }
        } else {
            rebuildItems()
        }
        let strokesURL = url(doc.id, "carnet"), infoURL = url(doc.id, "json")
        queue.async {
            try? data.write(to: strokesURL, options: .atomic)
            if let info = try? JSONEncoder().encode(entry) { try? info.write(to: infoURL, options: .atomic) }
        }
    }

    /// Saves a thumbnail from BGRA bytes (Renderer.thumbnail).
    func saveThumbnail(_ id: UUID, bgra: Data, width: Int, height: Int, then done: (() -> Void)? = nil) {
        let target = url(id, "jpg")
        queue.async {
            guard let image = Self.image(bgra: bgra, width: width, height: height),
                  let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else { return }
            try? jpeg.write(to: target, options: .atomic)
            DispatchQueue.main.async {
                self.thumbnailWritten[id] = Date()
                done?()
            }
        }
    }

    private static func image(bgra: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bgra.count >= width * height * 4,
              let provider = CGDataProvider(data: bgra as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// Saves the canvas as it stands (Renderer.snapshot) beside its strokes.
    /// The canvas is compressed as it is written, a few megabytes at a
    /// time, so a large one is never held twice.
    func saveCanvas(_ id: UUID, _ snapshot: CanvasSnapshot) {
        let target = url(id, "canvas")
        canvasQueue.async {
            let files = FileManager.default
            let partial = target.deletingPathExtension().appendingPathExtension("canvas-partial")
            files.createFile(atPath: partial.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: partial) else { return }
            var written = false
            do {
                let filter = try OutputFilter(.compress, using: .lzfse, bufferCapacity: 1 << 20) { chunk in
                    if let chunk = chunk { try handle.write(contentsOf: chunk) }
                }
                try filter.write(snapshot.header())
                let payload = snapshot.payload
                let piece = 8 << 20
                var at = payload.startIndex
                while at < payload.endIndex {
                    let next = min(at + piece, payload.endIndex)
                    try filter.write(payload[at..<next])
                    at = next
                }
                try filter.finalize()
                written = true
            } catch {}
            try? handle.close()
            guard written else { try? files.removeItem(at: partial); return }
            if files.fileExists(atPath: target.path) {
                if (try? files.replaceItemAt(target, withItemAt: partial)) == nil { try? files.removeItem(at: partial) }
            } else if (try? files.moveItem(at: partial, to: target)) == nil {
                try? files.removeItem(at: partial)
            }
        }
    }

    /// Runs `done` on the main queue once the canvases queued so far are written.
    func afterCanvasWrites(_ done: @escaping () -> Void) {
        canvasQueue.async { DispatchQueue.main.async(execute: done) }
    }

    /// The saved canvas, if there is one and it can be read (background).
    private func readCanvas(_ id: UUID) -> CanvasSnapshot? {
        guard let packed = try? Data(contentsOf: url(id, "canvas"), options: .mappedIfSafe) else { return nil }
        // Decompressed as a stream (as it is written); NSData's one-shot
        // form is kept for canvases it wrote.
        if let raw = Self.decompress(packed), let snap = CanvasSnapshot.decode(raw) { return snap }
        guard let raw = try? (packed as NSData).decompressed(using: .lzfse) else { return nil }
        return CanvasSnapshot.decode(raw as Data)
    }

    private static func decompress(_ packed: Data) -> Data? {
        var at = packed.startIndex
        guard let filter = try? InputFilter(.decompress, using: .lzfse, bufferCapacity: 1 << 20, readingFrom: { length in
            let end = min(at + length, packed.endIndex)
            defer { at = end }
            return end > at ? packed[at..<end] : nil
        }) else { return nil }
        var out = Data()
        do {
            while let page = try filter.readData(ofLength: 8 << 20) { out.append(page) }
        } catch { return nil }
        return out.isEmpty ? nil : out
    }

    /// Reads a drawing's strokes, and its saved canvas, in the background.
    /// `progress` gets the share read (0...1) on the main queue;
    /// `completion` the document, or nil if it could not be read, and the
    /// canvas if one was saved (Renderer.open checks it is of these strokes).
    func open(_ id: UUID, progress: @escaping (Double) -> Void,
              completion: @escaping (StrokeDocument?, CanvasSnapshot?) -> Void) {
        let source = url(id, "carnet")
        let name = entries.first { $0.id == id }?.name
        queue.async {
            // A canvas being written for this drawing lands first.
            self.canvasQueue.sync {}
            var data = Data()
            if let handle = try? FileHandle(forReadingFrom: source) {
                let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
                let total = max((attrs?[.size] as? NSNumber)?.intValue ?? 1, 1)
                let chunk = 1 << 20
                while let part = try? handle.read(upToCount: chunk), !part.isEmpty {
                    data.append(part)
                    let share = Double(data.count) / Double(total)
                    DispatchQueue.main.async { progress(min(share, 1)) }
                }
                try? handle.close()
            }
            let doc = try? StrokeDocument.decode(data)
            // The file's name is its id (a duplicated project's layers
            // carry their originals' ids inside).
            doc?.id = id
            if let doc = doc, let name = name { doc.name = name }
            let canvas = doc == nil ? nil : self.readCanvas(id)
            DispatchQueue.main.async { completion(doc, canvas) }
        }
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].name = name
        let entry = entries[i]
        rebuildItems()
        let infoURL = url(id, "json")
        queue.async {
            if let info = try? JSONEncoder().encode(entry) { try? info.write(to: infoURL, options: .atomic) }
        }
    }

    func delete(_ id: UUID) {
        if let s = stack(id) {
            stacks.removeAll { $0.id == id }
            let file = url(id, "layers")
            queue.async { try? FileManager.default.removeItem(at: file) }
            for l in s.allLayerIDs { deleteLayerFiles(l) }
            deleteReferences((s.references ?? []).map(\.id))
        }
        entries.removeAll { $0.id == id }
        rebuildItems()
        let urls = ["carnet", "json", "jpg"].map { url(id, $0) }
        let canvas = url(id, "canvas")
        queue.async { for u in urls { try? FileManager.default.removeItem(at: u) } }
        canvasQueue.async { try? FileManager.default.removeItem(at: canvas) }
    }

    /// "Project N" (or another word), one more than the highest N in use
    /// among the projects.
    func nextName(_ word: String = "Project") -> String {
        let prefix = word + " "
        let names = projects.map(\.name)
        let used = names.compactMap { name -> Int? in
            guard name.hasPrefix(prefix) else { return nil }
            return Int(name.dropFirst(prefix.count))
        }
        return "\(prefix)\((used.max() ?? 0) + 1)"
    }

    /// A new project, `size` reference pixels at `scale` canvas pixels
    /// each, with one color group holding one empty layer (main thread).
    /// Returns the layer to open.
    func createProject(name: String, size: SIMD2<Float>, scale: Float, dpi: Float, units: PrintUnits,
                       surface: Int) -> StrokeDocument {
        let project = StrokeDocument(name: name, size: size, scale: scale, surface: surface)
        let layer = StrokeDocument(name: "Layer 1", size: size, scale: scale, surface: surface)
        let c = project.canvasSize
        let group = LayerNode(id: UUID(), name: ColorGroups.defaultName(0), isFolder: true,
                              children: [LayerNode(id: layer.id, name: layer.name, isFolder: false)],
                              color: ColorGroups.starting[0])
        var s = LayerStack(id: project.id, width: c.width, height: c.height, rows: [group], current: layer.id,
                           modified: Date())
        s.dpi = dpi
        s.units = units.rawValue
        s.canvasColor = [1, 1, 1]
        save(project)
        save(layer)
        writeStack(s)
        return layer
    }

    /// Open Image: a new project, `size` reference pixels at `scale`
    /// canvas pixels each, with one color group holding one image layer,
    /// `image` (the picture it keeps, `original`), filling the page
    /// (main thread). Returns the layer to open.
    func createImageProject(name: String, size: SIMD2<Float>, scale: Float, dpi: Float, units: PrintUnits,
                            surface: Int, image: ImageLayer, original: Data) -> StrokeDocument {
        let project = StrokeDocument(name: name, size: size, scale: scale, surface: surface)
        let layer = StrokeDocument(name: "Image 1", size: size, scale: scale, surface: surface)
        let c = project.canvasSize
        let group = LayerNode(id: UUID(), name: ColorGroups.defaultName(0), isFolder: true,
                              children: [LayerNode(id: layer.id, name: layer.name, isFolder: false, image: image)],
                              color: ColorGroups.starting[0])
        var s = LayerStack(id: project.id, width: c.width, height: c.height, rows: [group], current: layer.id,
                           modified: Date())
        s.dpi = dpi
        s.units = units.rawValue
        s.canvasColor = [1, 1, 1]
        save(project)
        save(layer)
        writeStack(s)
        let target = url(layer.id, "image")
        queue.async { try? original.write(to: target, options: .atomic) }
        return layer
    }

    /// Copies a project and all its layers under new ids, named `name`;
    /// `done` gets the copy's id on the main queue (nil if it failed).
    func duplicateProject(_ id: UUID, name: String, then done: @escaping (UUID?) -> Void) {
        guard var s = stack(id), let e = entry(id) else { done(nil); return }
        var map: [UUID: UUID] = [id: UUID()]
        s.rows = s.rows.map { $0.copied(&map) }
        s.unassigned = s.unassigned?.map { $0.copied(&map) }
        s.planning = s.planning?.copied(&map)
        s.references = s.references?.map { r in
            var r = r
            let to = UUID()
            map[r.id] = to
            r.id = to
            return r
        }
        s.id = map[id]!
        s.current = s.current.flatMap { map[$0] }
        s.pictureOf = Dictionary(uniqueKeysWithValues: s.pictureOf.compactMap { k, v in map[k].map { ($0, v) } })
        s.modified = Date()
        let names = Dictionary(uniqueKeysWithValues: map.keys.compactMap { k in self.entry(k).map { (k, $0.name) } })
        copyDrawings(map) { ok in
            guard ok else { done(nil); return }
            for (from, to) in map {
                self.listCopy(of: from, as: to) { copy in
                    if from == id { copy.name = name; copy.modified = Date() } else { copy.name = names[from] ?? copy.name }
                }
            }
            _ = e
            self.writeStack(s)
            done(s.id)
        }
    }

    /// Copies a color group of a project and its layers under new ids, the
    /// copy named `name`, just above the group and in its color. `done`
    /// gets the copy's id on the main queue (nil if it failed, or the
    /// project has as many groups as can be: nothing is changed then).
    func duplicateGroup(_ id: UUID, of stackID: UUID, name: String, then done: @escaping (UUID?) -> Void) {
        guard let group = stack(stackID)?.groups.first(where: { $0.id == id }) else { done(nil); return }
        var map: [UUID: UUID] = [:]
        var copy = group.copied(&map)
        copy.name = name
        let ids = map, made = copy
        copyDrawings(ids) { ok in
            guard ok else { done(nil); return }
            // The project as it is by now.
            guard var s = self.stack(stackID), s.groups.count < ColorGroups.limit, let slot = s.slot(of: id) else {
                for to in ids.values { self.deleteLayerFiles(to) }
                done(nil)
                return
            }
            for (from, to) in ids {
                self.listCopy(of: from, as: to)
                s.pictureOf[to] = s.pictureOf[from]
            }
            s.insert(made, at: slot)
            s.modified = Date()
            self.writeStack(s)
            done(made.id)
        }
    }

    /// Copies the files of drawings to new ids (by the old ones; a folder's
    /// id has none), once the writes asked for so far are done. The copies'
    /// strokes still have the old ids inside: a drawing's id is its file's
    /// name. `done` runs on the main queue: false when a drawing could not
    /// be copied, and no copies are left then.
    private func copyDrawings(_ ids: [UUID: UUID], then done: @escaping (Bool) -> Void) {
        let folder = self.folder
        queue.async {
            self.canvasQueue.sync {}
            let fm = FileManager.default
            var ok = true
            var made: [URL] = []
            for (from, to) in ids {
                for ext in ["carnet", "jpg", "canvas", "layer.png", "image", "reference"] {
                    let a = folder.appendingPathComponent("\(from.uuidString).\(ext)")
                    let b = folder.appendingPathComponent("\(to.uuidString).\(ext)")
                    guard fm.fileExists(atPath: a.path) else { continue }
                    do { try fm.copyItem(at: a, to: b); made.append(b) } catch { if ext == "carnet" { ok = false } }
                }
            }
            if !ok { for f in made { try? fm.removeItem(at: f) } }
            DispatchQueue.main.async { done(ok) }
        }
    }

    /// Lists a copied drawing, with the details of the one it was copied
    /// from as `change` leaves them. (Not a folder: it has no drawing.)
    private func listCopy(of from: UUID, as to: UUID, change: (inout Entry) -> Void = { _ in }) {
        guard var copy = entry(from) else { return }
        copy.id = to
        change(&copy)
        entries.append(copy)
        let info = url(to, "json"), made = copy
        queue.async {
            if let data = try? JSONEncoder().encode(made) { try? data.write(to: info, options: .atomic) }
        }
    }

    /// A crop of a project's page: x, y, width, height in project pixels.
    struct PageCrop {
        var x: Int
        var y: Int
        var width: Int
        var height: Int
    }

    /// Crop: the project shows only `crop` of its page from now on. Each
    /// layer's drawing shows that part of its page at the same scale and
    /// paper (StrokeDocument.trimmed) and its picture is cut to it;
    /// picture and text layers and the ruler guides keep their place on
    /// the page (guides off it go); the canvases kept beside the drawings
    /// go (each is redrawn as it opens). It can't be undone. Queued after
    /// the writes asked for so far. `done` (main queue) gets false when a
    /// drawing could not be read, and nothing is changed then.
    func cropProject(_ id: UUID, to crop: PageCrop, then done: @escaping (Bool) -> Void) {
        guard let s0 = stack(id), crop.width > 0, crop.height > 0, crop.x >= 0, crop.y >= 0,
              crop.x + crop.width <= s0.width, crop.y + crop.height <= s0.height else { done(false); return }
        let ids = s0.allLayerIDs
        let pageW = s0.width, pageH = s0.height
        let folder = self.folder
        // Layers moved with their color group are cut where they are now.
        let shifts = ids.map { s0.node($0)?.shifted ?? .zero }
        let pictureShifts = ids.map { pictureShift($0) }
        queue.async {
            self.canvasQueue.sync {}
            let fm = FileManager.default
            func file(_ l: UUID, _ ext: String) -> URL { folder.appendingPathComponent("\(l.uuidString).\(ext)") }
            var docs: [StrokeDocument] = []
            for (i, l) in ids.enumerated() {
                guard let data = try? Data(contentsOf: file(l, "carnet")),
                      let doc = try? StrokeDocument.decode(data) else {
                    DispatchQueue.main.async { done(false) }
                    return
                }
                // The file's name is its id (a copied layer carries its
                // original's inside, and would be saved over it).
                doc.id = l
                // Project pixels per reference pixel of this drawing.
                let k = Float(pageW) / max(doc.size.x, 1)
                if shifts[i] != .zero { doc.slide(by: shifts[i] / k * doc.scale) }
                docs.append(doc.trimmed(origin: SIMD2<Float>(Float(crop.x), Float(crop.y)) / k,
                                        size: SIMD2<Float>(Float(crop.width), Float(crop.height)) / k))
            }
            // The layers' pictures, cut to the crop (one that can't be is
            // dropped, and drawn again as its layer opens).
            var cut = Set<UUID>()
            for (i, l) in ids.enumerated() {
                let f = file(l, "layer.png")
                guard fm.fileExists(atPath: f.path) else { continue }
                if let picture = LayerPictures.read(f).map({ LayerPictures.slid($0, by: pictureShifts[i]) }) {
                    let sx = CGFloat(picture.width) / CGFloat(pageW), sy = CGFloat(picture.height) / CGFloat(pageH)
                    let r = CGRect(x: CGFloat(crop.x) * sx, y: CGFloat(crop.y) * sy,
                                   width: CGFloat(crop.width) * sx, height: CGFloat(crop.height) * sy).integral
                    if let part = picture.cropping(to: r), let png = LayerPictures.png(part),
                       (try? png.write(to: f, options: .atomic)) != nil {
                        cut.insert(l)
                        continue
                    }
                }
                try? fm.removeItem(at: f)
            }
            for l in ids { try? fm.removeItem(at: file(l, "canvas")) }
            DispatchQueue.main.async {
                guard var s = self.stack(id) else { done(false); return }
                s.width = crop.width
                s.height = crop.height
                let shift = SIMD2<Float>(Float(crop.x), Float(crop.y))
                func walk(_ rows: inout [LayerNode]) {
                    for i in rows.indices {
                        if var p = rows[i].placement {
                            let m = p.middle - shift
                            p.center = [m.x, m.y]
                            rows[i].placement = p
                        }
                        // (Made into its drawing and its picture above.)
                        rows[i].shift = nil
                        walk(&rows[i].children)
                    }
                }
                walk(&s.rows)
                if var u = s.unassigned { walk(&u); s.unassigned = u }
                if let p = s.planning {
                    var group = [p]
                    walk(&group)
                    s.planning = group[0]
                }
                // (The reference images stay whole, where they lie.)
                s.references = s.references?.map { r in
                    var r = r
                    let m = r.placement.middle - shift
                    r.placement.center = [m.x, m.y]
                    return r
                }
                s.guides = s.guides?.compactMap { g in
                    var g = g
                    g.position -= g.vertical ? shift.x : shift.y
                    let side = Float(g.vertical ? crop.width : crop.height)
                    return g.position >= 0 && g.position <= side ? g : nil
                }
                for d in docs { s.pictureOf[d.id] = cut.contains(d.id) ? d.modified : nil }
                s.modified = Date()
                self.writeStack(s)
                for d in docs { self.save(d) }
                if let i = self.entries.firstIndex(where: { $0.id == id }) {
                    self.entries[i].width = crop.width
                    self.entries[i].height = crop.height
                    self.entries[i].modified = s.modified
                    // The grid's list, with the new shape.
                    self.rebuildItems()
                    let entry = self.entries[i], target = self.url(id, "json")
                    self.queue.async {
                        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: target, options: .atomic) }
                    }
                }
                done(true)
            }
        }
    }

    /// Waits for every queued write (when the app is about to be suspended).
    func flush() {
        queue.sync {}
        canvasQueue.sync {}
    }
}

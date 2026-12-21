// ImportedBrushes.swift
//
// The library of brushes imported from Procreate: reading .brush and
// .brushset files (BrushCodec.c), keeping each brush in a folder of its
// own, and finding the images of Procreate's own that its built-in brushes
// only name. No UIKit, so the harness tests it on a Mac (library_test).
//
// On disk, in Application Support:
//   Brushes/<uuid>/brush.json      the tip, and the settings as read
//   Brushes/<uuid>/shape.*         the shape image, if there is one
//   Brushes/<uuid>/grain.*         the grain image, if there is one
//   Brushes/<uuid>/shape2.*, grain2.*  a dual brush's second brush's
//   Brushes/<uuid>/thumbnail.png   Procreate's own picture of it
//   Brushes/order.json             the sidebar's order
//   Brushes/libraries.json         where each texture library came from
//   ProcreateLibrary/<folder>/...  Procreate's images, as the user added
//                                  them (Add Texture Library...)
//
// A brush is added first to the Import Brush sheet (`staged`), where it is
// tried and given a picture (`art`, a TipArt); only those the sheet then
// imports are among the sidebar's brushes (`all`), the rest are deleted.
//
// The app holds none of Procreate's images itself: they are its maker's.

import CoreGraphics
import Foundation
import ImageIO

final class ImportedBrushes: @unchecked Sendable {
    static let shared: ImportedBrushes = {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return ImportedBrushes(folder: base.appendingPathComponent("Brushes", isDirectory: true),
                               library: base.appendingPathComponent("ProcreateLibrary", isDirectory: true))
    }()

    /// Posted on the main queue when the brushes change; the ids of those
    /// whose images did are under "ids".
    static let didChange = Notification.Name("ImportedBrushesDidChange")

    enum Failure: LocalizedError {
        case noBrushes
        case noImages
        case noRoom(needed: Int64)

        var errorDescription: String? {
            switch self {
            case .noBrushes: return "The file holds no Procreate brush."
            case .noImages: return "The folder holds no images."
            case .noRoom(let needed):
                return "The library needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) of free space."
            }
        }
    }

    /// A brush as its folder keeps it.
    struct Entry: Codable {
        var tip: BrushTip
        /// Every setting the file held, so a later version can read more.
        var settings: [String: BrushSetting]
        /// The file it came from.
        var source: String
        /// Procreate draws two brushes at once.
        var dual: Bool
        /// A dual brush's second brush (nil: one brush, or a dual brush
        /// imported before its second was read: imported again, it has it).
        var second: Second?
        /// Its images' file names in its folder, nil for none.
        var shape: String?
        var grain: String?
        /// Its Size and Opacity sliders (0...1, as Procreate's) as last set
        /// here; nil: where the file left them (BrushTip.startingSliders).
        var size: Float?
        var opacity: Float?
        /// Added in the Import Brush sheet and not imported yet (nil: imported).
        var staged: Bool?
        /// Its picture in the sidebar: a TipArt's name (nil: none chosen;
        /// brushes imported before there were pictures show the first).
        var art: String?
        var isStaged: Bool { staged == true }
        var sizeSlider: Float { size ?? BrushTip.startingSliders(settings).size }
        var opacitySlider: Float { opacity ?? BrushTip.startingSliders(settings).opacity }
        /// It names an image of Procreate's that has not been found.
        var lacksShape: Bool {
            (shape == nil && BrushTip.named("bundledShapePath", in: settings) != nil) || second?.lacksShape == true
        }
        var lacksGrain: Bool {
            (grain == nil && BrushTip.named("bundledGrainPath", in: settings) != nil) || second?.lacksGrain == true
        }
    }

    /// A dual brush's second brush (its file's Sub01): its settings and
    /// its images' file names in the first's folder.
    struct Second: Codable, Equatable {
        var settings: [String: BrushSetting]
        var shape: String?
        var grain: String?
        var lacksShape: Bool { shape == nil && BrushTip.named("bundledShapePath", in: settings) != nil }
        var lacksGrain: Bool { grain == nil && BrushTip.named("bundledGrainPath", in: settings) != nil }
    }

    /// The tip `e` draws with: its settings as this version reads them,
    /// paired with its second brush's, that at the size its Size slider
    /// gives it.
    static func tip(_ id: String, _ e: Entry) -> BrushTip {
        var tip = BrushTip(id: id, settings: e.settings, hasShape: e.shape != nil, hasGrain: e.grain != nil)
        if let s = e.second {
            tip.pair(with: BrushTip(id: id, settings: s.settings, hasShape: s.shape != nil, hasGrain: s.grain != nil),
                     settings: e.settings)
            tip.second?.sizeScale = BrushTip.secondScale(slider: e.sizeSlider, first: e.settings, second: s.settings)
        }
        return tip
    }

    let folder: URL
    let library: URL
    private let fm = FileManager.default
    /// Guards what follows: strokes are redrawn on queues of their own.
    private let lock = NSRecursiveLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    /// The library's files by name (lowercased), as paths from `library`.
    private var libraryFiles: [String: [String]]?

    init(folder: URL, library: URL) {
        self.folder = folder
        self.library = library
        load()
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - The brushes

    /// The imported brushes, in the sidebar's order.
    func all() -> [BrushTip] { locked { order.compactMap { id in entries[id].flatMap { $0.isStaged ? nil : $0.tip } } } }
    /// The brushes added in the Import Brush sheet and not imported yet,
    /// in the order they were added.
    func staged() -> [BrushTip] { locked { order.compactMap { id in entries[id].flatMap { $0.isStaged ? $0.tip : nil } } } }
    func tip(_ id: String) -> BrushTip? { locked { entries[id]?.tip } }
    func entry(_ id: String) -> Entry? { locked { entries[id] } }

    func thumbnailURL(_ id: String) -> URL { place(id).appendingPathComponent("thumbnail.png") }

    func delete(_ id: String) {
        locked {
            guard entries.removeValue(forKey: id) != nil else { return }
            order.removeAll { $0 == id }
            saveOrder()
            try? fm.removeItem(at: place(id))
        }
        changed([id])
    }

    /// Keeps a brush's Size and Opacity sliders (nil: as they were).
    func setSliders(_ id: String, size: Float? = nil, opacity: Float? = nil) {
        locked {
            guard var e = entries[id] else { return }
            if let v = size { e.size = min(max(v, 0.01), 1) }
            if let v = opacity { e.opacity = min(max(v, 0), 1) }
            if let s = e.second {
                let scale = BrushTip.secondScale(slider: e.sizeSlider, first: e.settings, second: s.settings)
                e.tip.second?.sizeScale = scale
            }
            entries[id] = e
            try? save(e)
        }
    }

    /// Gives a brush its picture in the sidebar (a TipArt's name).
    func setArt(_ id: String, _ art: String?) {
        locked {
            guard var e = entries[id] else { return }
            e.art = art
            entries[id] = e
            try? save(e)
        }
        changed([])
    }

    /// The Import Brush sheet's Import: the staged brushes in `keep` are
    /// imported, after those there are; the other staged brushes are
    /// deleted. Returns the ids imported, in order.
    @discardableResult
    func importStaged(keeping keep: Set<String>) -> [String] {
        var gone: [String] = []
        let kept: [String] = locked {
            var kept: [String] = []
            for id in order {
                guard var e = entries[id], e.isStaged else { continue }
                if keep.contains(id) {
                    e.staged = nil
                    entries[id] = e
                    try? save(e)
                    kept.append(id)
                } else {
                    entries.removeValue(forKey: id)
                    try? fm.removeItem(at: place(id))
                    gone.append(id)
                }
            }
            order.removeAll { entries[$0] == nil }
            saveOrder()
            return kept
        }
        changed(gone)
        return kept
    }

    /// The imported brushes in this order (as the sidebar's list was put).
    func setOrder(_ ids: [String]) {
        locked {
            let known = ids.filter { entries[$0] != nil }
            order = known + order.filter { !known.contains($0) }
            saveOrder()
        }
    }

    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        locked {
            guard var e = entries[id] else { return }
            e.tip.name = name
            e.tip.second?.name = name
            entries[id] = e
            try? save(e)
        }
        changed([])
    }

    /// Adds the brushes a .brush or .brushset file holds, after those there
    /// are: `staged`, to the Import Brush sheet. A brush already here (the
    /// same settings and images) is not added again; it is among those
    /// returned (imported already, or staged: see `entry`).
    func `import`(_ url: URL, source: String? = nil, staged: Bool = false) throws -> [BrushTip] {
        let data = try Self.reading(url) { try Data(contentsOf: $0, options: .mappedIfSafe) }
        let tips = try self.import(data, source: source ?? url.lastPathComponent, staged: staged)
        changed(tips.map(\.id))
        return tips
    }

    private func `import`(_ data: Data, source: String, staged: Bool) throws -> [BrushTip] {
        var list: UnsafeMutablePointer<brush_file>?
        let count = data.withUnsafeBytes { b in
            brush_read_all(b.bindMemory(to: UInt8.self).baseAddress, b.count, &list)
        }
        defer { brush_free_all(list, count) }
        guard let list = list, count > 0 else { throw Failure.noBrushes }
        var tips: [BrushTip] = []
        for i in 0..<Int(count) {
            let b = list[i]
            func bytes(_ p: UnsafeMutablePointer<UInt8>?, _ n: Int) -> Data? {
                guard let p = p, n > 0 else { return nil }
                return Data(bytes: p, count: n)
            }
            let second = b.second_count > 0
                ? SecondData(settings: Self.settings(b.second_values, b.second_count),
                             shape: bytes(b.second_shape, b.second_shape_len),
                             grain: bytes(b.second_grain, b.second_grain_len)) : nil
            tips.append(try add(settings: Self.settings(b.values, b.count), shape: bytes(b.shape, b.shape_len),
                                grain: bytes(b.grain, b.grain_len), thumbnail: bytes(b.thumb, b.thumb_len),
                                dual: b.dual != 0, second: second, source: source, staged: staged))
        }
        return tips
    }

    /// A second brush as its file holds it.
    private struct SecondData {
        var settings: [String: BrushSetting]
        var shape: Data?
        var grain: Data?
    }

    private static func settings(_ values: UnsafeMutablePointer<brush_value>?, _ count: Int32) -> [String: BrushSetting] {
        var out: [String: BrushSetting] = [:]
        guard let values = values else { return out }
        for k in 0..<Int(count) {
            var v = values[k]
            let key = withUnsafeBytes(of: &v.key) { string($0) }
            switch Int(v.kind) {
            // JSON holds no infinities; nor does any setting mean one.
            case Int(BRUSH_VALUE_NUMBER): if v.number.isFinite { out[key] = .number(v.number) }
            case Int(BRUSH_VALUE_BOOL): out[key] = .flag(v.number != 0)
            default: out[key] = .text(withUnsafeBytes(of: &v.text) { string($0) })
            }
        }
        return out
    }

    /// A C string in a fixed array.
    private static func string(_ b: UnsafeRawBufferPointer) -> String {
        String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
    }

    // Earlier imports omitted pressure curve objects. Reimporting the same
    // file fills those in without losing its id, chosen sliders or name.
    private func matches(_ old: [String: BrushSetting], _ new: [String: BrushSetting]) -> Bool {
        if old == new { return true }
        return old.count < new.count && old.allSatisfy { new[$0.key] == $0.value }
            && new.allSatisfy { key, value in
                if old[key] != nil { return true }
                if case .text(let points) = value { return key.hasPrefix("dynamicsPressure") && points.hasPrefix("{") }
                return false
            }
    }

    private func add(settings: [String: BrushSetting], shape: Data?, grain: Data?, thumbnail: Data?,
                     dual: Bool, second: SecondData?, source: String, staged: Bool) throws -> BrushTip {
        try locked {
            if var same = order.compactMap({ entries[$0] }).first(where: { e in
                guard matches(e.settings, settings), shape == nil || own(e, e.shape) == shape,
                      grain == nil || own(e, e.grain) == grain else { return false }
                guard let sub = e.second else { return true }
                guard let second else { return false }
                return matches(sub.settings, second.settings)
                    && (second.shape == nil || own(e, sub.shape) == second.shape)
                    && (second.grain == nil || own(e, sub.grain) == second.grain)
            }) {
                if same.settings == settings && same.second?.settings == second?.settings {
                    return findImages(for: same.tip.id) ?? same.tip
                }
                let name = same.tip.name
                if same.second == nil, let s = second { try keepSecond(s, in: &same) }
                same.settings = settings
                if let s = second { same.second?.settings = s.settings }
                same.tip = Self.tip(same.tip.id, same)
                same.tip.name = name
                same.tip.second?.name = name
                try save(same)
                entries[same.tip.id] = same
                return findImages(for: same.tip.id) ?? same.tip
            }
            let id = UUID().uuidString
            let at = place(id)
            try fm.createDirectory(at: at, withIntermediateDirectories: true)
            do {
                var e = Entry(tip: BrushTip(id: id, settings: settings, hasShape: shape != nil, hasGrain: grain != nil),
                              settings: settings, source: source, dual: dual)
                if staged { e.staged = true }
                if let d = shape { try d.write(to: at.appendingPathComponent("shape.png")); e.shape = "shape.png" }
                if let d = grain { try d.write(to: at.appendingPathComponent("grain.png")); e.grain = "grain.png" }
                if let d = thumbnail { try d.write(to: at.appendingPathComponent("thumbnail.png")) }
                if let s = second { try keepSecond(s, in: &e) }
                try save(e)
                entries[id] = e
            } catch {
                try? fm.removeItem(at: at)
                throw error
            }
            order.append(id)
            saveOrder()
            return findImages(for: id) ?? entries[id]!.tip
        }
    }

    /// Keeps a second brush's images in `e`'s folder, and it with `e`.
    private func keepSecond(_ s: SecondData, in e: inout Entry) throws {
        let at = place(e.tip.id)
        var kept = Second(settings: s.settings)
        if let d = s.shape { try d.write(to: at.appendingPathComponent("shape2.png")); kept.shape = "shape2.png" }
        if let d = s.grain { try d.write(to: at.appendingPathComponent("grain2.png")); kept.grain = "grain2.png" }
        e.second = kept
        e.tip = Self.tip(e.tip.id, e)
    }

    private func own(_ e: Entry, _ file: String?) -> Data? {
        file.flatMap { try? Data(contentsOf: place(e.tip.id).appendingPathComponent($0)) }
    }

    // MARK: - Images

    /// The longest side kept of each image: the tip is drawn at most a few
    /// hundred pixels across; a grain repeats over the page at its own size.
    static let shapeSide = 1024
    static let grainSide = 2048

    /// The images as the engine samples them (Renderer.tipImages); a dual
    /// brush's second brush's by its own id (the first's, BrushTip.secondSuffix).
    func images(_ id: String) -> (shape: TipImage?, grain: TipImage?) {
        let isSecond = id.hasSuffix(BrushTip.secondSuffix)
        let first = isSecond ? String(id.dropLast(BrushTip.secondSuffix.count)) : id
        guard let e = entry(first) else { return (nil, nil) }
        let at = place(first)
        guard let tip = isSecond ? e.tip.second : e.tip else { return (nil, nil) }
        let shape = isSecond ? e.second?.shape : e.shape, grain = isSecond ? e.second?.grain : e.grain
        // Where an image is clear there is no paint: black, or white when
        // its dark is the paint.
        return (shape.flatMap { Self.decode(at.appendingPathComponent($0), side: Self.shapeSide,
                                            clear: tip.shapeInvert ? 1 : 0) },
                grain.flatMap { Self.decode(at.appendingPathComponent($0), side: Self.grainSide,
                                            clear: tip.grainInvert ? 1 : 0) })
    }

    /// An image's grey, a byte a pixel, over a ground of `clear`, no longer
    /// than `side` either way.
    static func decode(_ url: URL, side: Int, clear: CGFloat) -> TipImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0
        else { return nil }
        let scale = min(1, Double(side) / Double(max(image.width, image.height)))
        let w = max(Int((Double(image.width) * scale).rounded()), 1)
        let h = max(Int((Double(image.height) * scale).rounded()), 1)
        // The image's own grey numbers are how much paint passes: drawn in
        // its own space when that is a grey one, so none are shifted.
        let grey = image.colorSpace.flatMap { $0.model == .monochrome ? $0 : nil } ?? CGColorSpaceCreateDeviceGray()
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: grey, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            let whole = CGRect(x: 0, y: 0, width: w, height: h)
            c.setFillColor(gray: clear, alpha: 1)
            c.fill(whole)
            c.interpolationQuality = .high
            c.draw(image, in: whole)
            return true
        }
        return drawn ? TipImage(width: w, height: h, pixels: pixels, sourceWidth: image.width) : nil
    }

    // MARK: - Procreate's library

    /// Whether the user has added Procreate's images.
    var hasLibrary: Bool { locked { !files().isEmpty } }

    /// A texture library: a folder of images the user added.
    struct Library: Equatable {
        var name: String
        var images: Int
        /// Where it was copied from can be found again (Reconnect copies
        /// it afresh without asking where it is).
        var hasSource: Bool
    }

    /// The texture libraries added, by name.
    func libraries() -> [Library] {
        locked {
            var counts: [String: Int] = [:]
            for paths in files().values {
                for path in paths {
                    guard let top = path.split(separator: "/").first.map(String.init) else { continue }
                    counts[top, default: 0] += 1
                }
            }
            let folders = ((try? fm.contentsOfDirectory(atPath: library.path)) ?? []).filter { name in
                var dir: ObjCBool = false
                return !name.hasPrefix(".")
                    && fm.fileExists(atPath: library.appendingPathComponent(name).path, isDirectory: &dir) && dir.boolValue
            }
            let known = sources()
            return folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map {
                Library(name: $0, images: counts[$0] ?? 0, hasSource: known[$0] != nil)
            }
        }
    }

    /// Takes a texture library away. Brushes keep the images they found
    /// in it (each holds its own copies); those that lack one go on
    /// lacking it.
    func removeLibrary(_ name: String) {
        guard !name.isEmpty, !name.contains("/"), name != "." && name != ".." else { return }
        locked {
            try? fm.removeItem(at: library.appendingPathComponent(name, isDirectory: true))
            libraryFiles = nil
            var known = sources()
            known[name] = nil
            saveSources(known)
        }
        changed([])
    }

    /// The folder `name` was copied from, if it can still be found.
    func source(of name: String) -> URL? {
        guard let data = locked({ sources()[name] }) else { return nil }
        return Self.resolve(bookmark: data)
    }

    /// Copies the images in `picked` (a folder the user chose) into the
    /// library, in a folder of its name (or `name`: a library connected
    /// again), then gives the brushes that named them theirs. Returns how
    /// many images it took. Off the main thread: Procreate's library is
    /// several hundred megabytes.
    @discardableResult
    func addLibrary(_ picked: URL, as name: String? = nil, progress: (Double) -> Void = { _ in }) throws -> Int {
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        let name = name ?? picked.lastPathComponent
        let root = picked.standardizedFileURL.path
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var found: [(url: URL, path: String, size: Int64)] = []
        let walk = fm.enumerator(at: picked, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        while let url = walk?.nextObject() as? URL {
            guard Self.imageTypes.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(root + "/") else { continue }
            found.append((url, String(path.dropFirst(root.count + 1)), Int64(v.fileSize ?? 0)))
        }
        guard !found.isEmpty else { throw Failure.noImages }
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        // The user has it already and can add it again: not backed up.
        var kept = library
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? kept.setResourceValues(values)
        let total = found.reduce(Int64(0)) { $0 + $1.size }
        if let free = Self.freeSpace(at: library), free > 0, free < total + (200 << 20) {
            throw Failure.noRoom(needed: total + (200 << 20))
        }
        let into = library.appendingPathComponent(name, isDirectory: true)
        var done: Int64 = 0
        for f in found {
            try autoreleasepool {
                let to = into.appendingPathComponent(f.path)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Beside it first, so an image half copied is never found.
                let part = to.appendingPathExtension("part")
                try? fm.removeItem(at: part)
                try Self.reading(f.url) { try fm.copyItem(at: $0, to: part) }
                try? fm.removeItem(at: to)
                try fm.moveItem(at: part, to: to)
            }
            done += f.size
            progress(total > 0 ? Double(done) / Double(total) : 1)
        }
        if let mark = Self.bookmark(picked) {
            locked {
                var known = sources()
                known[name] = mark
                saveSources(known)
            }
        }
        findAllImages()
        changed([])
        return found.count
    }

    // Where each library came from, as bookmarks (by its name).
    private var sourcesFile: URL { folder.appendingPathComponent("libraries.json") }

    private func sources() -> [String: Data] {
        (try? Data(contentsOf: sourcesFile)).flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }

    private func saveSources(_ s: [String: Data]) {
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(s).write(to: sourcesFile, options: .atomic)
    }

    #if os(Linux)
    // The harness's type-check: Linux's Foundation keeps no bookmarks and
    // tells no free space for important use.
    private static func bookmark(_ url: URL) -> Data? { nil }
    private static func resolve(bookmark: Data) -> URL? { nil }
    private static func freeSpace(at url: URL) -> Int64? { nil }
    #else
    /// The room there is for what the user asked to keep.
    private static func freeSpace(at url: URL) -> Int64? {
        try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    /// A folder the user chose, kept so it can be opened again later (the
    /// document picker's folders can be, while they are where they were).
    private static func bookmark(_ url: URL) -> Data? {
        try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolve(bookmark: Data) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        return url
    }
    #endif

    /// Looks again for the images brushes name and lack.
    func findAllImages() {
        let found: [String] = locked {
            libraryFiles = nil
            return order.filter { findImages(for: $0) != nil }
        }
        if !found.isEmpty { changed(found) }
    }

    static let imageTypes: Set<String> = ["png", "jpg", "jpeg"]

    /// Finds what `id` lacks in the library and keeps it with the brush;
    /// its tip, if that gave it an image.
    private func findImages(for id: String) -> BrushTip? {
        guard var e = entries[id] else { return nil }
        var found = false
        func take(_ key: String, _ name: String, from settings: [String: BrushSetting]) -> String? {
            guard let path = BrushTip.named(key, in: settings), let from = resolve(path) else { return nil }
            let file = "\(name).\(from.pathExtension.lowercased())"
            let to = place(id).appendingPathComponent(file)
            try? fm.removeItem(at: to)
            guard (try? fm.copyItem(at: from, to: to)) != nil else { return nil }
            found = true
            return file
        }
        if e.shape == nil { e.shape = take("bundledShapePath", "shape", from: e.settings) }
        if e.grain == nil { e.grain = take("bundledGrainPath", "grain", from: e.settings) }
        if var s = e.second {
            if s.shape == nil { s.shape = take("bundledShapePath", "shape2", from: s.settings) }
            if s.grain == nil { s.grain = take("bundledGrainPath", "grain2", from: s.settings) }
            e.second = s
        }
        guard found else { return nil }
        let name = e.tip.name   // it may have been renamed
        e.tip = Self.tip(id, e)
        e.tip.name = name
        e.tip.second?.name = name
        guard (try? save(e)) != nil else { return nil }
        entries[id] = e
        return e.tip
    }

    /// The library's file for the path a brush names. Procreate's newer
    /// brushes name a folder too ("Procreate_Library/Platypus_Shape.png"),
    /// its older ones the file alone ("Brush-Preset-Hard.png"), and a few
    /// leave the extension off; a file of the whole path comes before one
    /// of the name alone (two folders share some names), and the nearest
    /// to the top after that.
    func resolve(_ path: String) -> URL? {
        locked {
            let want = path.lowercased()
            let name = (want as NSString).lastPathComponent
            guard !name.isEmpty else { return nil }
            let stem = (name as NSString).deletingPathExtension
            let all = files()
            var list = all[name] ?? []
            if list.isEmpty { list = Self.imageTypes.sorted().flatMap { all["\(stem).\($0)"] ?? [] } }
            let whole = list.filter { "/\($0.lowercased())".hasSuffix("/" + want) }
            func depth(_ p: String) -> Int { p.filter { $0 == "/" }.count }
            let best = (whole.isEmpty ? list : whole).min { (depth($0), $0) < (depth($1), $1) }
            return best.map { library.appendingPathComponent($0) }
        }
    }

    private func files() -> [String: [String]] {
        if let f = libraryFiles { return f }
        var out: [String: [String]] = [:]
        // Paths from the library: no URL to compare with its root, which
        // may be written two ways (/var and /private/var).
        for path in (fm.enumerator(atPath: library.path)?.compactMap { $0 as? String } ?? []) {
            let name = (path as NSString).lastPathComponent
            guard !name.hasPrefix("."), Self.imageTypes.contains((name as NSString).pathExtension.lowercased()) else { continue }
            out[name.lowercased(), default: []].append(path)
        }
        libraryFiles = out
        return out
    }

    // MARK: - On disk

    private func place(_ id: String) -> URL { folder.appendingPathComponent(id, isDirectory: true) }
    private var orderFile: URL { folder.appendingPathComponent("order.json") }

    private func load() {
        let decoder = JSONDecoder()
        for id in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let data = try? Data(contentsOf: place(id).appendingPathComponent("brush.json")),
                  var e = try? decoder.decode(Entry.self, from: data), e.tip.id == id else { continue }
            // Read afresh, as this version takes the settings.
            let name = e.tip.name
            e.tip = Self.tip(id, e)
            e.tip.name = name
            e.tip.second?.name = name
            entries[id] = e
        }
        let saved = (try? Data(contentsOf: orderFile)).flatMap { try? decoder.decode([String].self, from: $0) } ?? []
        order = saved.filter { entries[$0] != nil }
        order += entries.keys.filter { !order.contains($0) }.sorted()
    }

    private func save(_ e: Entry) throws {
        try JSONEncoder().encode(e).write(to: place(e.tip.id).appendingPathComponent("brush.json"), options: .atomic)
    }

    private func saveOrder() {
        try? JSONEncoder().encode(order).write(to: orderFile, options: .atomic)
    }

    private func changed(_ ids: [String]) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["ids": ids])
        }
    }

    /// Reads a file that may be another app's, or in iCloud and not on the
    /// device yet (coordinating the read brings it down).
    private static func reading<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        #if BRUSH_HARNESS
        // Local fixtures only. Command-line tests can run without a file
        // coordination service or an iCloud session.
        return try body(url)
        #else
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { at in
            result = Result { try body(at) }
        }
        if let e = problem { throw e }
        return try result!.get()
        #endif
    }
}

// AllscreenApp.swift

import SwiftUI

@main
struct AllscreenApp: App {
    var body: some Scene {
        WindowGroup {
            CanvasContainer()
                .ignoresSafeArea()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                // A Photoshop file or a Procreate brush sent to Allscreen
                // (share sheet, Files).
                .onOpenURL { IncomingFiles.receive($0) }
                // In the window already open: iPadOS would make another for
                // each file, starting at the desk.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
    }
}

/// Hosts the UIKit canvas controller (UIKit gives direct access to
/// coalesced Apple Pencil touches).
struct CanvasContainer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> CanvasViewController {
        CanvasViewController()
    }

    func updateUIViewController(_ controller: CanvasViewController, context: Context) {}
}

/// Files handed to Allscreen by other apps, kept until the canvas controller
/// is ready for them (a file can arrive at launch, before it exists).
///
/// Each is taken in at once, while the URL iPadOS handed over is still
/// good, to a private file with a plain name (its own name, whatever
/// characters it holds, is kept apart for the import), so nothing later
/// depends on the shared file's name or on it still being in the Inbox.
/// A file iPadOS put in the app's Inbox is moved (on the same volume, so
/// at once); any other is copied in the background a piece at a time,
/// telling `copying` how far it has got.
enum IncomingFiles {
    static let arrived = Notification.Name("AllscreenIncomingFileArrived")
    /// Posted on the main queue as a file is copied in; the first pending
    /// item's `copied` says how far.
    static let copying = Notification.Name("AllscreenIncomingFileCopying")

    struct Item {
        let id: UUID
        /// The file's own name, without its extension.
        let name: String
        /// Its extension, lowercased ("" if it has none).
        let ext: String
        /// The private copy, or nil when it could not be made (or is not
        /// made yet).
        var copy: URL?
        /// What went wrong copying it.
        var failure: String?
        /// The URL iPadOS handed over (its Inbox copy is removed once read).
        let original: URL
        /// Taken in (or failed): ready to import.
        var ready: Bool
        /// The share copied so far (0...1).
        var copied: Double
    }

    private(set) static var pending: [Item] = []

    static func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let item = Item(id: UUID(), name: url.deletingPathExtension().lastPathComponent,
                        ext: url.pathExtension.lowercased(), copy: nil, failure: nil, original: url,
                        ready: false, copied: 0)
        pending.append(item)
        NotificationCenter.default.post(name: arrived, object: nil)
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Incoming", isDirectory: true)
        var target = folder.appendingPathComponent(UUID().uuidString)
        if !item.ext.isEmpty { target.appendPathExtension(item.ext) }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            finish(item.id, copy: nil, failure: error.localizedDescription)
            return
        }
        if isInInbox(url), (try? fm.moveItem(at: url, to: target)) != nil {
            finish(item.id, copy: target, failure: nil)
            return
        }
        // Kept open until the copy is done.
        let access = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async { [target] in
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            var last = Date.distantPast
            let failure = copy(url, to: target) { share in
                // A few times a second is enough for the bar.
                let now = Date()
                guard now.timeIntervalSince(last) > 0.05 else { return }
                last = now
                DispatchQueue.main.async { update(item.id, copied: share) }
            }
            DispatchQueue.main.async { finish(item.id, copy: failure == nil ? target : nil, failure: failure) }
        }
    }

    static func take() -> Item? {
        guard let first = pending.first, first.ready else { return nil }
        return pending.removeFirst()
    }

    private static func update(_ id: UUID, copied: Double) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[i].copied = copied
        NotificationCenter.default.post(name: copying, object: nil)
    }

    private static func finish(_ id: UUID, copy: URL?, failure: String?) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[i].copy = copy
        pending[i].failure = failure
        pending[i].copied = 1
        pending[i].ready = true
        NotificationCenter.default.post(name: arrived, object: nil)
    }

    /// Whether iPadOS put the file in the app's Documents/Inbox (the app's
    /// own copy, which it may move).
    static func isInInbox(_ url: URL) -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        // Resolved, so /private/var and /var compare alike.
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path
        return url.resolvingSymlinksInPath().path.hasPrefix(inbox + "/")
    }

    /// Copies `source` to `target` in pieces of 8 MB, telling `progress`
    /// the share done after each. Nil, or what went wrong (the partial
    /// copy is removed).
    static func copy(_ source: URL, to target: URL, progress: (Double) -> Void) -> String? {
        let fm = FileManager.default
        let total = ((try? fm.attributesOfItem(atPath: source.path))?[.size] as? NSNumber)?.int64Value ?? 0
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard fm.createFile(atPath: target.path, contents: nil) else {
                return "The file could not be copied."
            }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            var done: Int64 = 0
            while true {
                let chunk: Data? = try autoreleasepool { try input.read(upToCount: 8 << 20) }
                guard let chunk = chunk, !chunk.isEmpty else { break }
                try output.write(contentsOf: chunk)
                done += Int64(chunk.count)
                if total > 0 { progress(min(Double(done) / Double(total), 1)) }
            }
            return nil
        } catch {
            try? fm.removeItem(at: target)
            return error.localizedDescription
        }
    }

    /// Whether the file starts as a Photoshop file does ("8BPS"), whatever
    /// its name says.
    static func isPhotoshop(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 4)) == Data("8BPS".utf8)
    }
}

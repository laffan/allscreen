// The imported brushes' library (App/ImportedBrushes.swift), on a Mac:
// files in, images found, kept, read back and deleted, in a folder of its
// own. Uses the samples brush_test/make_samples.py writes and a small
// made-up library; with LIBRARY=<Procreate's images> and BRUSHES=<files>,
// also whether each of your own brushes finds the images it names.
//
//   library_test <samples folder> [a.brush ...]
import CoreGraphics
import Foundation
import ImageIO

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   \(what)" : "FAIL \(what)")
    if !ok { failures += 1 }
}

let fm = FileManager.default
let args = CommandLine.arguments
let samples = URL(fileURLWithPath: args[1], isDirectory: true)
let work = fm.temporaryDirectory.appendingPathComponent("carnet-library-test-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: work) }

/// A grey PNG or JPEG (by `url`'s extension), `pixels` row by row.
func write(_ pixels: [UInt8], _ w: Int, _ h: Int, to url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var p = pixels
    let image = p.withUnsafeMutableBytes { b in
        CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
    }
    let type = url.pathExtension == "png" ? "public.png" : "public.jpeg"
    let d = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, nil)
    check(CGImageDestinationFinalize(d), "wrote \(url.lastPathComponent)")
}

let brushes = work.appendingPathComponent("Brushes", isDirectory: true)
let kept = work.appendingPathComponent("ProcreateLibrary", isDirectory: true)
let store = ImportedBrushes(folder: brushes, library: kept)
check(store.all().isEmpty && !store.hasLibrary, "starts empty")

// A library as Procreate's lies: a folder of the newer brushes' images,
// the older ones' beside it, and one name in two folders.
let mine = work.appendingPathComponent("Mine", isDirectory: true)
let ramp = (0..<64).map { UInt8($0 * 4) }
try write(ramp, 8, 8, to: mine.appendingPathComponent("Procreate_Library/Platypus_Shape.png"))
try write(ramp, 8, 8, to: mine.appendingPathComponent("Procreate_Library/X.png"))
try write(ramp, 8, 8, to: mine.appendingPathComponent("Other/Deep/Twice.png"))
try write(ramp, 8, 8, to: mine.appendingPathComponent("Animation_Library/Twice.png"))
try write([UInt8](repeating: 128, count: 64), 8, 8, to: mine.appendingPathComponent("Dry-Wash.jpg"))
try Data("not an image".utf8).write(to: mine.appendingPathComponent("notes.txt"))

// Brushes first, the library after: they gain their images then.
let set = try store.import(samples.appendingPathComponent("sample.brushset"))
let dual = try store.import(samples.appendingPathComponent("sample.brush"))
check(set.count >= 2 && dual.count == 1, "a .brushset's brushes and a .brush's")
check(store.all().map(\.id) == (set + dual).map(\.id), "kept in order")
check(try store.import(samples.appendingPathComponent("sample.brush")).map(\.id) == dual.map(\.id)
      && store.all().count == set.count + 1, "the same file again adds nothing")
let naming = store.all().filter { store.entry($0.id)!.lacksShape || store.entry($0.id)!.lacksGrain }
check(!naming.isEmpty, "a brush that names Procreate's images lacks them")

let n = try store.addLibrary(mine)
check(n == 5 && store.hasLibrary, "the library's images taken, and nothing else")
func path(_ u: URL?) -> String { u.map { String($0.path.components(separatedBy: "ProcreateLibrary/").last!) } ?? "none" }
check(path(store.resolve("Procreate_Library/Platypus_Shape.png")) == "Mine/Procreate_Library/Platypus_Shape.png", "an image by its path")
check(path(store.resolve("procreate_library/PLATYPUS_shape.PNG")) == "Mine/Procreate_Library/Platypus_Shape.png", "whatever its case")
check(path(store.resolve("Elsewhere/Platypus_Shape.png")) == "Mine/Procreate_Library/Platypus_Shape.png", "by its name alone")
check(path(store.resolve("Dry-Wash")) == "Mine/Dry-Wash.jpg" && path(store.resolve("Dry-Wash.png")) == "Mine/Dry-Wash.jpg",
      "without its extension, or with another")
check(path(store.resolve("Other/Deep/Twice.png")) == "Mine/Other/Deep/Twice.png"
      && path(store.resolve("Twice.png")) == "Mine/Animation_Library/Twice.png", "one of two with its name, by its folder")
check(store.resolve("Nothing.png") == nil && store.resolve("") == nil, "or not at all")
for t in naming {
    let e = store.entry(t.id)!
    check(!e.lacksShape && !e.lacksGrain, "\(t.name) gained what it named")
    check(store.tip(t.id)!.hasShape == (e.shape != nil) && store.tip(t.id)!.hasGrain == (e.grain != nil), "and its tip says so")
}

// Images as the engine has them.
let grey = ImportedBrushes.decode(mine.appendingPathComponent("Procreate_Library/Platypus_Shape.png"), side: 1024, clear: 0)
check(grey?.pixels == ramp && grey?.sourceWidth == 8, "an image's greys as they are")
let small = ImportedBrushes.decode(mine.appendingPathComponent("Procreate_Library/Platypus_Shape.png"), side: 4, clear: 0)
check(small?.width == 4 && small?.height == 4 && small?.sourceWidth == 8, "made smaller, it remembers its width")

// Kept, renamed, read again, deleted.
let one = store.all()[0]
store.rename(one.id, to: "  Mine ")
let again = ImportedBrushes(folder: brushes, library: kept)
check(again.all().map(\.id) == store.all().map(\.id) && again.tip(one.id)?.name == "Mine", "there when opened again, in order, renamed")
again.delete(one.id)
check(again.tip(one.id) == nil && !fm.fileExists(atPath: brushes.appendingPathComponent(one.id).path)
      && again.images(one.id).shape == nil, "deleted: its folder and images gone")
do {
    let bad = work.appendingPathComponent("bad.brush")
    try Data(repeating: 7, count: 500).write(to: bad)
    _ = try store.import(bad)
    check(false, "a file that is no brush is refused")
} catch { check(error is ImportedBrushes.Failure, "a file that is no brush is refused") }

// An older import lacks nested curves. Re-import upgrades both tips in
// place and preserves the id used by recorded strokes.
let old = try again.import(samples.appendingPathComponent("before-curves.brush"))[0]
again.rename(old.id, to: "Custom")
again.setSliders(old.id, size: 0.27, opacity: 0.66)
let updated = try again.import(samples.appendingPathComponent("with-curves.brush"))[0]
let loaded = ImportedBrushes(folder: brushes, library: kept).entry(old.id)
check(updated.id == old.id && loaded?.tip.name == "Custom" && loaded?.sizeSlider == 0.27
      && loaded?.opacitySlider == 0.66, "upgrading keeps the brush and sliders")
check(loaded?.tip.dynamics?.overall.value(0.25) == 0.5 && loaded?.tip.second?.dynamics?.sizeInput(0.25) == 0.5,
      "both tips gain pressure curves")

// The Import Brush sheet: brushes wait there (staged), out of the
// sidebar's, until Import keeps the checked ones, each with its picture,
// and deletes the rest; Cancel deletes them all.
let sheetFolder = work.appendingPathComponent("Sheet", isDirectory: true)
let sheet = ImportedBrushes(folder: sheetFolder, library: kept)
let waiting = try sheet.import(samples.appendingPathComponent("sample.brushset"), staged: true)
check(waiting.count >= 2 && sheet.all().isEmpty && sheet.staged().map(\.id) == waiting.map(\.id),
      "added to the sheet, not imported")
sheet.setArt(waiting[0].id, "quill")
let took = sheet.importStaged(keeping: [waiting[0].id])
check(took == [waiting[0].id] && sheet.all().map(\.id) == took && sheet.staged().isEmpty, "Import keeps the checked")
check(waiting.dropFirst().allSatisfy { sheet.entry($0.id) == nil
        && !fm.fileExists(atPath: sheetFolder.appendingPathComponent($0.id).path) }, "and deletes the rest")
let reopened = ImportedBrushes(folder: sheetFolder, library: kept)
check(reopened.entry(took[0])?.art == "quill" && reopened.entry(took[0])?.isStaged == false
      && reopened.all().map(\.id) == took, "imported with its picture, there when opened again")
let twice = try reopened.import(samples.appendingPathComponent("sample.brushset"), staged: true)
check(twice.contains { $0.id == took[0] } && reopened.staged().count == waiting.count - 1,
      "one imported already is not added to the sheet again")
reopened.importStaged(keeping: [])
check(reopened.staged().isEmpty && reopened.all().map(\.id) == took, "Cancel deletes the sheet's brushes")
let later = try reopened.import(samples.appendingPathComponent("sample.brush"))
reopened.setOrder([later[0].id, took[0]])
check(ImportedBrushes(folder: sheetFolder, library: kept).all().map(\.id) == [later[0].id, took[0]],
      "put in order, and kept so")

// The texture libraries: listed, and removed (brushes keep what they found).
check(store.libraries().map(\.name) == ["Mine"] && store.libraries().first?.images == 5, "a library listed, its images counted")
store.removeLibrary("Mine")
check(store.libraries().isEmpty && !store.hasLibrary && store.resolve("Platypus_Shape.png") == nil, "removed")
check(naming.allSatisfy { store.entry($0.id).map { !$0.lacksShape && !$0.lacksGrain } ?? true },
      "brushes keep the images they found in it")

// Your own, with the real library (read where it is, never copied here).
if let real = ProcessInfo.processInfo.environment["LIBRARY"], !real.isEmpty, args.count > 2 {
    let own = ImportedBrushes(folder: work.appendingPathComponent("Own"), library: URL(fileURLWithPath: real, isDirectory: true))
    var lacking = 0, count = 0
    for file in args.dropFirst(2) {
        for t in (try? own.import(URL(fileURLWithPath: file))) ?? [] {
            count += 1
            let e = own.entry(t.id)!, im = own.images(t.id)
            var whole = !e.lacksShape && !e.lacksGrain && t.hasShape == (im.shape != nil) && t.hasGrain == (im.grain != nil)
            // A dual brush's second brush, and its images by its own id.
            var dual = ""
            if let s = t.second {
                let im2 = own.images(s.id)
                whole = whole && e.second != nil && s.hasShape == (im2.shape != nil) && s.hasGrain == (im2.grain != nil)
                dual = "; second brush (mode \(Int(t.dualMode) - 1)): shape \(im2.shape.map { "\($0.width)" } ?? "none"), "
                    + "grain \(im2.grain.map { "\($0.width)" } ?? "none")"
            }
            if !whole { lacking += 1 }
            if args.count < 12 || !whole {
                print("     \(t.name): shape \(im.shape.map { "\($0.width)" } ?? "none"), grain \(im.grain.map { "\($0.width) (of \($0.sourceWidth))" } ?? "none")"
                      + dual + (whole ? "" : "  LACKS \(e.settings["bundledShapePath"] as Any) \(e.settings["bundledGrainPath"] as Any)"))
            }
        }
    }
    check(count > 0 && lacking == 0, "\(count) of your brushes: every image they name found and read")
}
print(failures == 0 ? "Library checks passed" : "\(failures) failed")
try? fm.removeItem(at: work)
exit(failures == 0 ? 0 : 1)

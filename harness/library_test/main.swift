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
// sidebar's, until Import keeps the checked ones and deletes the rest;
// Cancel deletes them all. A brush added by itself starts checked, a set's
// don't.
let sheetFolder = work.appendingPathComponent("Sheet", isDirectory: true)
let sheet = ImportedBrushes(folder: sheetFolder, library: kept)
let waiting = try sheet.import(samples.appendingPathComponent("sample.brushset"), staged: true)
check(waiting.count >= 2 && sheet.all().isEmpty && sheet.staged().map(\.id) == waiting.map(\.id),
      "added to the sheet, not imported")
check(waiting.allSatisfy { sheet.entry($0.id)?.isChecked == false }, "a set's brushes start unchecked")
let alone = try sheet.import(samples.appendingPathComponent("with-curves.brush"), staged: true)[0].id
check(sheet.entry(alone)?.isChecked == true, "a brush added by itself starts checked")
sheet.setChecked(alone, false)
check(ImportedBrushes(folder: sheetFolder, library: kept).entry(alone)?.isChecked == false, "until it is unchecked, and that is kept")
sheet.delete(alone)
sheet.setChecked(waiting[0].id, true)
check(sheet.entry(waiting[0].id)?.isChecked == true, "one of a set checked")
let took = try sheet.importStaged(keeping: [waiting[0].id])
check(took == [waiting[0].id] && sheet.all().map(\.id) == took && sheet.staged().isEmpty, "Import keeps the checked")
check(waiting.dropFirst().allSatisfy { sheet.entry($0.id) == nil
        && !fm.fileExists(atPath: sheetFolder.appendingPathComponent($0.id).path) }, "and deletes the rest")
let reopened = ImportedBrushes(folder: sheetFolder, library: kept)
check(reopened.entry(took[0])?.isStaged == false && reopened.all().map(\.id) == took, "imported, there when opened again")
// Earlier versions kept the name of a tip's picture with each brush.
let entryFile = sheetFolder.appendingPathComponent(took[0]).appendingPathComponent("brush.json")
var earlier = try JSONSerialization.jsonObject(with: Data(contentsOf: entryFile)) as! [String: Any]
earlier["art"] = "quill"
try JSONSerialization.data(withJSONObject: earlier).write(to: entryFile)
check(ImportedBrushes(folder: sheetFolder, library: kept).all().map(\.id) == took, "a brush given a tip's picture before still opens")
let twice = try reopened.import(samples.appendingPathComponent("sample.brushset"), staged: true)
check(twice.contains { $0.id == took[0] } && reopened.staged().count == waiting.count - 1,
      "one imported already is not added to the sheet again")
try reopened.importStaged(keeping: [])
check(reopened.staged().isEmpty && reopened.all().map(\.id) == took, "Cancel deletes the sheet's brushes")
let later = try reopened.import(samples.appendingPathComponent("sample.brush"))
reopened.setOrder([later[0].id, took[0]])
check(ImportedBrushes(folder: sheetFolder, library: kept).all().map(\.id) == [later[0].id, took[0]],
      "put in order, and kept so")

// Indexed sets use the manifest, keep only one archive until needed, and
// never let a named preset replace a brush's own image.
let setFolder = work.appendingPathComponent("Sets")
let setSheet = ImportedBrushes(folder: setFolder, library: kept)
let setURL = samples.appendingPathComponent("ordered.brushset")
let staged = try setSheet.import(setURL, staged: true)
let stagedIDs = staged.map(\.id)
func setFile(_ id: String, _ filename: String) -> Data? {
    try? Data(contentsOf: setFolder.appendingPathComponent(id).appendingPathComponent(filename))
}
func archives() -> [String] {
    ((try? fm.contentsOfDirectory(atPath: setFolder.path)) ?? []).filter { $0.hasSuffix(".brushset") }
}
check(staged.map(\.name) == ["Double", "Dot", "Dot"] && Set(stagedIDs).count == 3,
      "manifest order, no repeated or missing ID, unlisted namesake appended")
guard staged.count == 3 else { exit(1) }
let a = stagedIDs[0], b = stagedIDs[1], c = stagedIDs[2]
check(stagedIDs.allSatisfy { setSheet.entry($0)?.section == "Pens" && setSheet.entry($0)?.setName == "Inks" },
      "folder dividers supply section labels")
check(archives().count == 1 && setFile(a, "thumbnail.png") == Data("PREVIEW".utf8)
      && stagedIDs.allSatisfy { setFile($0, "grain.png") == nil } && setFile(a, "shape2.png") == nil,
      "a thumbnail now, embedded textures later")
check(setFile(b, "shape.png") != nil && setSheet.entry(a)?.lacksGrain == false, "embedded and named parts coexist")
setSheet.setSliders(a, size: 0.21, opacity: 0.72)
setSheet.setChecked(b, false)
let resumed = ImportedBrushes(folder: setFolder, library: kept)
check(resumed.staged().map(\.id) == stagedIDs && resumed.entry(b)?.checked == false, "staged order and explicit uncheck survive restart")
check(try resumed.import(setURL, staged: true).map(\.id) == stagedIDs && archives().count == 1,
      "re-adding a pending set does not duplicate it or its archive")
try resumed.prepare(a)
check(setFile(a, "shape.png") == Data("PRIMARY".utf8) && setFile(a, "grain.png") == Data("PRIMARY GRAIN".utf8)
      && setFile(a, "shape2.png") == Data("SECOND".utf8) && setFile(a, "grain2.png") == Data("SECOND GRAIN".utf8)
      && setFile(b, "grain.png") == nil && setFile(c, "grain.png") == nil, "trying a dual brush extracts exactly its own four images")
let selectedSet = try resumed.importStaged(keeping: [c, a])
let permanent = ImportedBrushes(folder: setFolder, library: kept)
check(selectedSet == [a, c] && permanent.all().map(\.id) == selectedSet && archives().isEmpty
      && setFile(c, "grain.png") == Data("DOT-C".utf8) && setFile(b, "brush.json") == nil,
      "import extracts untried selections, removes unchecked folders and releases the archive")
check(permanent.entry(a)?.sizeSlider == 0.21
      && permanent.entry(a)?.opacitySlider == 0.72 && permanent.entry(a)?.pending == nil,
      "a kept brush retains its sliders without depending on the set")
let repeated = try permanent.import(setURL, staged: true)
check(repeated.map(\.id).first == a && repeated.map(\.id).last == c && permanent.staged().count == 1,
      "adding a set again only stages the unimported member")
try permanent.importStaged(keeping: [])
check(archives().isEmpty && permanent.all().map(\.id) == selectedSet, "cancel releases the archive and leaves prior imports alone")
// Taken off the sheet's list: one brush, then the rest of its set.
let listFolder = work.appendingPathComponent("List")
let list = ImportedBrushes(folder: listFolder, library: kept)
let listed = try list.import(setURL, staged: true).map(\.id)
func listFiles() -> Set<String> { Set((try? fm.contentsOfDirectory(atPath: listFolder.path)) ?? []) }
list.delete(listed[1])
check(list.staged().map(\.id) == [listed[0], listed[2]] && !listFiles().contains(listed[1])
      && listFiles().contains { $0.hasSuffix(".brushset") } && fm.fileExists(atPath: setURL.path),
      "a brush removed from the list: its set is still there to read the others from, and its file stays")
try list.prepare(listed[2])
list.delete([listed[2], listed[0], "nothing"])
check(list.staged().isEmpty && listFiles().isDisjoint(with: listed) && !listFiles().contains { $0.hasSuffix(".brushset") }
      && ImportedBrushes(folder: listFolder, library: kept).staged().isEmpty, "the set removed: its copy goes with it")
let corrupt = try permanent.import(samples.appendingPathComponent("bad-image.brushset"), staged: true)
do {
    try permanent.importStaged(keeping: [corrupt[0].id])
    check(false, "a damaged texture is rejected")
} catch {
    check(permanent.staged().count == 2 && permanent.all().map(\.id) == selectedSet, "failed extraction leaves the selection editable")
}
let recovered = try permanent.importStaged(keeping: [corrupt[1].id])
check(recovered == [corrupt[1].id] && archives().isEmpty, "skip damaged member and import the other brush")

// Presets: a brush with a size and an opacity, kept in the user's order.
typealias Preset = ImportedBrushes.Preset
let held = permanent.all().map(\.id)
let fine = Preset(brush: held[0], size: 0.1, opacity: 1), faint = Preset(brush: held[0], size: 0.3, opacity: 0.4)
let other = Preset(brush: held[1], size: 0, opacity: 2)
check(other.size == 0.01 && other.opacity == 1, "a preset keeps to the sliders' range")
check(permanent.addPreset(fine) && permanent.addPreset(faint) && permanent.addPreset(other)
      && permanent.presets() == [fine, faint, other], "presets kept in the order they were saved")
check(!permanent.addPreset(Preset(brush: held[0], size: 0.102, opacity: 0.998)) && permanent.presets().count == 3,
      "one that reads the same in percent is there already")
check(!permanent.addPreset(Preset(brush: "nothing", size: 0.5, opacity: 1)), "none for a brush that isn't there")
permanent.setPresetOrder([other, fine, faint])
func presetsReopened() -> [Preset] { ImportedBrushes(folder: permanent.folder, library: permanent.library).presets() }
check(permanent.presets() == [other, fine, faint] && presetsReopened() == permanent.presets(), "put in order, and there when reopened")
permanent.deletePreset(fine)
check(permanent.presets() == [other, faint] && presetsReopened() == [other, faint], "one deleted")
permanent.delete(held[0])
check(permanent.presets() == [other] && presetsReopened() == [other], "a brush deleted takes its presets with it")

// The texture libraries: listed, and removed (brushes keep what they found).
check(store.libraries().map(\.name) == ["Mine"] && store.libraries().first?.images == 5, "a library listed, its images counted")
store.removeLibrary("Mine")
check(store.libraries().isEmpty && !store.hasLibrary && store.resolve("Platypus_Shape.png") == nil, "removed")
check(naming.allSatisfy { store.entry($0.id).map { !$0.lacksShape && !$0.lacksGrain } ?? true },
      "brushes keep the images they found in it")

// Your own, with the real library (read where it is, never copied here).
if let real = ProcessInfo.processInfo.environment["LIBRARY"], !real.isEmpty, args.count > 2 {
    let realFolder = URL(fileURLWithPath: real, isDirectory: true)
    let own = ImportedBrushes(folder: work.appendingPathComponent("Own"), library: work.appendingPathComponent("NoLibrary"))
    var lacking = 0, count = 0
    var unique = Set<String>()
    let started = Date()
    for file in args.dropFirst(2) {
        let url = URL(fileURLWithPath: file)
        let tips = try own.import(url, staged: true)
        let entries = tips.compactMap { own.entry($0.id) }
        let sections = Set(entries.compactMap(\.section))
        let pending = entries.filter { $0.pending != nil }
        let duals = entries.filter { $0.second != nil }
        unique.formUnion(tips.map(\.id))
        print("     \(url.lastPathComponent) — \(tips.count) brushes, \(sections.count) sections, \(duals.count) dual, \(pending.count) deferred")
        if let first = tips.first, let last = tips.last { print("     \(first.name) … \(last.name)") }
    }
    print(String(format: "     Staged in %.2f seconds", Date().timeIntervalSince(started)))
    check(own.all().isEmpty && unique == Set(own.staged().map(\.id)), "all files staged together")
    // Start without a library. Connecting it later must fill only missing
    // presets and leave the embedded images deferred until trial or import.
    let missing = own.staged().filter { tip in
        guard let e = own.entry(tip.id) else { return true }
        return e.lacksShape || e.lacksGrain
    }
    let reopened = ImportedBrushes(folder: own.folder, library: realFolder)
    reopened.findAllImages()
    check(reopened.staged().allSatisfy {
        reopened.entry($0.id)?.pending?.archive == own.entry($0.id)?.pending?.archive
    }, "library resolves \(missing.count) brushes needing presets without unpacking the sets")
    check(reopened.staged().map(\.id) == own.staged().map(\.id), "staged sets survive reopening")
    let previewed = reopened.staged().filter { $0.second != nil }.prefix(1)
    for tip in previewed { try reopened.prepare(tip.id) }
    let selected = try reopened.importStaged(keeping: unique)
    check(selected.count == unique.count && reopened.staged().isEmpty, "every selected brush made permanent")
    let saved = ImportedBrushes(folder: own.folder, library: own.library)
    check(saved.all().map(\.id) == selected, "import order survives reopening")
    for t in saved.all() {
        autoreleasepool {
            count += 1
            let e = saved.entry(t.id)!, im = saved.images(t.id)
            var whole = !e.lacksShape && !e.lacksGrain && t.hasShape == (im.shape != nil) && t.hasGrain == (im.grain != nil)
            // A dual brush's second brush, and its images by its own id.
            var dual = ""
            if let s = t.second {
                let im2 = saved.images(s.id)
                whole = whole && e.second != nil && s.hasShape == (im2.shape != nil) && s.hasGrain == (im2.grain != nil)
                dual = "; second brush (mode \(Int(t.dualMode) - 1)): shape \(im2.shape.map { "\($0.width)" } ?? "none"), "
                    + "grain \(im2.grain.map { "\($0.width)" } ?? "none")"
            }
            if !whole { lacking += 1 }
            if selected.count < 12 || !whole {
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

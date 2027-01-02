//
// TextLayers.swift
//
// Text layers: a layer drawn from text set in a font, at a size, with a
// line height, alignment, letter spacing and (if wrapped) a width. Like
// an image layer (PictureLayers) it is not painted on and keeps where it
// sits; its picture (<layer id>.layer.png, black with alpha its ink) is
// set again from the text each time it changes or moves, so it stays as
// sharp as the font at any size. Scaling it in the frame changes its type
// size (and wrap width), not its pixels.
//
// Fonts brought in (Import Font…, or a font file dropped on the canvas)
// go in the app's font library, kept for every project and registered
// for the app each launch (FontLibrary).
//

import UIKit
import CoreText
import UniformTypeIdentifiers

/// A text layer's text and how it is set. Sizes are canvas pixels.
struct TextLayer: Codable, Equatable {
    var text: String
    /// The font's PostScript name (as UIFont(name:size:) takes it).
    var font: String
    /// The type size (the em), canvas pixels.
    var size: Float
    /// Line spacing, a multiple of the type size.
    var lineHeight: Float = 1.2
    /// 0 left, 1 centre, 2 right, 3 justified (see TextLayers.textAlignment).
    var alignment: Int = 0
    /// Letter spacing, thousandths of the type size (Photoshop's tracking).
    var tracking: Float = 0
    /// The width lines wrap at, canvas pixels; nil: lines break only at returns.
    var wrap: Float? = nil
    /// The set text's box (width, height), canvas pixels, as last measured
    /// (TextLayers.measure).
    var box: [Float] = [1, 1]
    /// Where the box's middle sits; its scale is 1 once placed (a scale in
    /// the frame goes into the size).
    var placement: LayerPlacement

    var boxSize: SIMD2<Float> { SIMD2<Float>(box.count > 0 ? box[0] : 1, box.count > 1 ? box[1] : 1) }
}

extension LayerNode {
    var isTextLayer: Bool { text != nil }
}

enum TextLayers {
    /// The default face for new text: one every iPad has.
    static let defaultFont = "Helvetica-Bold"

    /// The space round a text's box in its ink picture, for glyphs that
    /// reach past their lines (swashes, accents over capitals).
    static func pad(_ t: TextLayer) -> Float { (t.size * 0.35).rounded(.up) }

    /// The size of a text layer's ink picture, canvas pixels at scale 1.
    static func pictureSize(_ t: TextLayer) -> SIMD2<Float> {
        t.boxSize + SIMD2<Float>(repeating: 2 * pad(t))
    }

    static func uiFont(_ name: String, size: CGFloat) -> UIFont {
        UIFont(name: name, size: size) ?? UIFont(name: defaultFont, size: size) ?? UIFont.boldSystemFont(ofSize: size)
    }

    /// 0 left, 1 center, 2 right, 3 justified (both sides; a paragraph's
    /// last line left, as in Photoshop's Justify Last Left). Justified text
    /// only spreads where lines wrap.
    static func textAlignment(_ a: Int) -> NSTextAlignment {
        switch a {
        case 1: return .center
        case 2: return .right
        case 3: return .justified
        default: return .left
        }
    }

    /// The text set as a string of attributes, its sizes `k` times canvas
    /// pixels (1 to draw its picture; view points per canvas pixel to
    /// show it on screen).
    static func attributes(_ t: TextLayer, k: CGFloat = 1, color: UIColor = .black) -> [NSAttributedString.Key: Any] {
        let size = CGFloat(t.size) * k
        let p = NSMutableParagraphStyle()
        p.alignment = textAlignment(t.alignment)
        let line = size * CGFloat(t.lineHeight)
        p.minimumLineHeight = line
        p.maximumLineHeight = line
        p.lineBreakMode = .byWordWrapping
        return [.font: uiFont(t.font, size: size), .paragraphStyle: p, .foregroundColor: color,
                .kern: CGFloat(t.tracking) / 1000 * size]
    }

    static func attributed(_ t: TextLayer, k: CGFloat = 1, color: UIColor = .black) -> NSAttributedString {
        // An empty text still has a line, for the caret and the box.
        NSAttributedString(string: t.text.isEmpty ? " " : t.text, attributes: attributes(t, k: k, color: color))
    }

    /// The widest unwrapped text is set (canvas pixels): far wider than
    /// any page, and finite, so laying it out never meets an infinite width.
    static let widestLine: Float = 1_000_000

    /// The width text is set in: the wrap width, or as wide as it comes.
    static func layoutWidth(_ t: TextLayer) -> CGFloat {
        CGFloat(wrapWidth(t) ?? widestLine)
    }

    /// The wrap width as text is set at it: at least the type size, at
    /// most widestLine (nil: unwrapped).
    static func wrapWidth(_ t: TextLayer) -> Float? {
        t.wrap.map { w in w.isFinite ? min(max(w, t.size), widestLine) : widestLine }
    }

    /// The set text's box, canvas pixels: the wrap width (or the longest
    /// line) by the lines' height.
    static func measure(_ t: TextLayer) -> SIMD2<Float> {
        var text = t.text.isEmpty ? " " : t.text
        // A last empty line counts.
        if text.hasSuffix("\n") { text += " " }
        let s = NSAttributedString(string: text, attributes: attributes(t))
        let r = s.boundingRect(with: CGSize(width: layoutWidth(t), height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin], context: nil)
        let w = wrapWidth(t) ?? Float(r.width.rounded(.up))
        let h = max(Float(r.height.rounded(.up)), t.size * t.lineHeight)
        // (Never infinite or not a number, whatever the layout said.)
        func sane(_ v: Float) -> Float { v.isFinite ? min(max(v, 1), widestLine * 10) : 1 }
        return SIMD2<Float>(sane(w), sane(h))
    }

    /// `t` with its box measured again (after its text or setting changed),
    /// kept so `anchor` stays put: the box's top left, top middle or top
    /// right as the text aligns, turned with it.
    static func remeasured(_ t: TextLayer) -> TextLayer {
        var out = t
        let old = t.boxSize, new = measure(t)
        out.box = [new.x, new.y]
        // The anchor, from the middle, unturned: (ax * w/2, -h/2).
        let ax: Float = t.alignment == 1 ? 0 : t.alignment == 2 ? 1 : -1
        let d = SIMD2<Float>(ax * (old.x - new.x) / 2, (new.y - old.y) / 2) * t.placement.scale
        let c = cos(t.placement.rotation), s = sin(t.placement.rotation)
        let turned = SIMD2<Float>(c * d.x - s * d.y, s * d.x + c * d.y)
        out.placement = LayerPlacement(center: t.placement.middle + turned, scale: t.placement.scale,
                                       rotation: t.placement.rotation)
        return out
    }

    /// The page's width along a text's lines: its height, for text on its
    /// side.
    static func pageWidth(_ page: SIMD2<Float>, for t: TextLayer) -> Float {
        PageTurn.size(page, at: t.placement.rotation).x
    }

    /// `t` wrapped at the page's width along its lines (`page`, canvas
    /// pixels): set again with its box across the page when it is square
    /// to it (else with its anchor kept, as remeasured keeps it).
    static func wrapped(_ t: TextLayer, page: SIMD2<Float>) -> TextLayer {
        let k = max(t.placement.scale, 0.001)
        var out = t
        out.wrap = max(pageWidth(page, for: t) / k, t.size)
        out = remeasured(out)
        let r = t.placement.rotation
        if let c = PageTurn.fromEdge(out.placement.middle, width: out.boxSize.x * k, rotation: r, page: page) {
            out.placement = LayerPlacement(center: c, scale: out.placement.scale, rotation: r)
        }
        return out
    }

    /// `t` wrapped at `width` (canvas pixels of its own, before its
    /// scale), as a side of its box is dragged: the other side and the
    /// top stay put.
    static func rewrapped(_ t: TextLayer, width: Float, keepingLeft: Bool) -> TextLayer {
        var out = t
        out.wrap = min(max(width.isFinite ? width : t.boxSize.x, t.size), widestLine)
        let old = t.boxSize, new = measure(out)
        out.box = [new.x, new.y]
        let sx: Float = keepingLeft ? 1 : -1
        let d = SIMD2<Float>(sx * (new.x - old.x) / 2, (new.y - old.y) / 2) * t.placement.scale
        let c = cos(t.placement.rotation), s = sin(t.placement.rotation)
        let turned = SIMD2<Float>(c * d.x - s * d.y, s * d.x + c * d.y)
        out.placement = LayerPlacement(center: t.placement.middle + turned, scale: t.placement.scale,
                                       rotation: t.placement.rotation)
        return out
    }

    /// Unwrapped text run on past twice the page's width (a paragraph or
    /// two pasted in): it wraps at the page's width (`wrapped`).
    static func runsOffPage(_ t: TextLayer, page: SIMD2<Float>) -> Bool {
        let width = pageWidth(page, for: t)
        return width > 0 && t.wrap == nil && t.boxSize.x * t.placement.scale > 2 * width
    }

    /// `t` placed as the frame left it: `placement`'s scale goes into the
    /// type size, letter spacing stays a share of it, and the wrap width
    /// scales too.
    static func placed(_ t: TextLayer, at placement: LayerPlacement) -> TextLayer {
        var out = t
        let k = max(placement.scale, 0.001)
        out.size = t.size * k
        out.wrap = t.wrap.map { $0 * k }
        let box = measure(out)
        out.box = [box.x, box.y]
        out.placement = LayerPlacement(center: placement.middle, scale: 1, rotation: placement.rotation)
        return out
    }

    /// A text's ink as a picture of its own (black, alpha the ink), one
    /// pixel per canvas pixel (fewer past 16 megapixels), the size of
    /// pictureSize: what floats in the frame while it is moved.
    static func ink(_ t: TextLayer) -> CGImage? {
        let full = pictureSize(t)
        // At most maxSourcePixels in all, and no side longer than a texture's.
        let k = min(1, (Float(PictureLayers.maxSourcePixels) / max(full.x * full.y, 1)).squareRoot(),
                    16384 / max(full.x, full.y, 1))
        let w = max(1, Int((full.x * k).rounded(.up))), h = max(1, Int((full.y * k).rounded(.up)))
        guard let ctx = context(width: w, height: h) else { return nil }
        ctx.scaleBy(x: CGFloat(k), y: CGFloat(k))
        let pad = CGFloat(pad(t))
        draw(t, in: ctx, origin: CGPoint(x: pad, y: pad))
        return ctx.makeImage()
    }

    /// The layer's picture (a PNG: black, alpha its ink) on a width x
    /// height canvas: the text set where its placement puts it.
    static func picture(_ t: TextLayer, width: Int, height: Int) -> Data? {
        guard let ctx = context(width: width, height: height) else { return nil }
        drawPlaced(t, in: ctx)
        guard let out = ctx.makeImage() else { return nil }
        return LayerPictures.png(out)
    }

    /// The layer's ink on a width x height canvas (`scale` canvas pixels a
    /// project pixel), set only round the text, which is quick.
    static func ink(_ t: TextLayer, width: Int, height: Int, scale: CGFloat = 1) -> LayerCoverage {
        // Its picture's box, with room for glyphs reaching further still.
        let reach = pictureSize(t) + SIMD2<Float>(repeating: 2 * pad(t))
        let bounds = LayerPictures.turnedBox(center: t.placement.middle, size: reach * t.placement.scale,
                                             rotation: t.placement.rotation)
        return LayerPictures.ink(width: width, height: height, scale: scale, bounds: bounds) { ctx in
            drawPlaced(t, in: ctx)
        }
    }

    /// Sets the text where its placement puts it (a context in project
    /// pixels, y down).
    private static func drawPlaced(_ t: TextLayer, in ctx: CGContext) {
        let c = t.placement.middle
        ctx.translateBy(x: CGFloat(c.x), y: CGFloat(c.y))
        ctx.rotate(by: CGFloat(t.placement.rotation))
        ctx.scaleBy(x: CGFloat(t.placement.scale), y: CGFloat(t.placement.scale))
        let b = t.boxSize
        draw(t, in: ctx, origin: CGPoint(x: -CGFloat(b.x) / 2, y: -CGFloat(b.y) / 2))
    }

    /// A clear width x height picture to draw into, y down (as UIKit draws).
    private static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        return ctx
    }

    /// Sets the text in black with its box's top left at `origin`, as a
    /// UITextView with no insets lays it out (TextEditorOverlay).
    private static func draw(_ t: TextLayer, in ctx: CGContext, origin: CGPoint) {
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        let s = NSAttributedString(string: t.text, attributes: attributes(t))
        let b = t.boxSize
        let width = wrapWidth(t).map { CGFloat($0) } ?? CGFloat(b.x) + 1
        s.draw(with: CGRect(x: origin.x, y: origin.y, width: width, height: CGFloat(b.y) * 4 + 1),
               options: [.usesLineFragmentOrigin], context: nil)
    }

    /// Type size in points (1/72 inch) at the project's resolution, and back.
    static func points(_ px: Float, dpi: Float) -> Float { px * 72 / max(dpi, 1) }
    static func pixels(points: Float, dpi: Float) -> Float { points * max(dpi, 1) / 72 }
}

// MARK: - The font library

/// Fonts brought into the app (TrueType, OpenType, collections), kept in
/// Application Support/Fonts for every project and registered for the
/// app (not the system) each launch. Faces the system has are always
/// there besides.
final class FontLibrary {
    static let shared = FontLibrary()

    static let didChange = Notification.Name("FontLibraryDidChange")

    /// The kinds of file Import Font… and a drop take.
    static var types: [UTType] {
        [UTType.font, UTType("public.truetype-ttf-font"), UTType("public.opentype-font"),
         UTType("public.truetype-collection-font"), UTType(filenameExtension: "otf"),
         UTType(filenameExtension: "ttf"), UTType(filenameExtension: "ttc")].compactMap { $0 }
    }

    private let folder: URL
    /// Each kept file's faces' PostScript names.
    private var faces: [String: [String]] = [:]
    private var registered = false

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        folder = base.appendingPathComponent("Fonts", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Registers the kept fonts (once a launch).
    func registerAll() {
        guard !registered else { return }
        registered = true
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.first != "." {
            register(f)
        }
    }

    @discardableResult
    private func register(_ url: URL) -> [String] {
        var error: Unmanaged<CFError>?
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        let names = Self.postScriptNames(url)
        faces[url.lastPathComponent] = names
        return names
    }

    private static func postScriptNames(_ url: URL) -> [String] {
        guard let all = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return [] }
        return all.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }

    /// Keeps and registers a font file (copied in; the original is left
    /// as it is). Returns its faces' PostScript names (none: not a font).
    func importFont(at url: URL) -> [String] {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return importFont(data: data, name: url.lastPathComponent)
    }

    /// Keeps and registers a font from its bytes (a drop), named `name`.
    func importFont(data: Data, name: String) -> [String] {
        registerAll()
        // Already here (the same file): nothing more to keep.
        for (file, names) in faces where !names.isEmpty {
            if let kept = try? Data(contentsOf: folder.appendingPathComponent(file)), kept == data { return names }
        }
        let base = (name as NSString).deletingPathExtension
        var ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { ext = "otf" }
        var target = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        guard (try? data.write(to: target, options: .atomic)) != nil else { return [] }
        let names = register(target)
        if names.isEmpty {
            try? FileManager.default.removeItem(at: target)
            faces[target.lastPathComponent] = nil
            return []
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return names
    }

    /// The imported fonts' families, by name.
    var importedFamilies: [String] {
        registerAll()
        var out = Set<String>()
        for names in faces.values {
            for n in names { if let f = UIFont(name: n, size: 12)?.familyName { out.insert(f) } }
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The system's families (less any imported), by name.
    var systemFamilies: [String] {
        let imported = Set(importedFamilies)
        return UIFont.familyNames.filter { !imported.contains($0) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Takes an imported family out of the library (its files go). Text
    /// set in it keeps its picture; set again, it falls back to Helvetica.
    func remove(family: String) {
        for (file, names) in faces where names.contains(where: { UIFont(name: $0, size: 12)?.familyName == family }) {
            let url = folder.appendingPathComponent(file)
            var error: Unmanaged<CFError>?
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, &error)
            try? FileManager.default.removeItem(at: url)
            faces[file] = nil
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// A family's faces' PostScript names, regular first.
    static func faces(of family: String) -> [String] {
        UIFont.fontNames(forFamilyName: family).sorted { a, b in
            let wa = weight(a), wb = weight(b)
            if wa != wb { return wa < wb }
            return a < b
        }
    }

    /// A face's style as it reads ("Bold Italic"), from the font's own name.
    static func styleName(_ postScript: String) -> String {
        guard UIFont(name: postScript, size: 12) != nil else { return postScript }
        let ct = CTFontCreateWithName(postScript as CFString, 12, nil)
        if let s = CTFontCopyName(ct, kCTFontStyleNameKey) as String?, !s.isEmpty { return s }
        return postScript
    }

    /// Orders a family's faces: upright before italic, light to heavy.
    private static func weight(_ postScript: String) -> Float {
        guard let f = UIFont(name: postScript, size: 12) else { return 0 }
        let traits = f.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let w = (traits?[.weight] as? NSNumber)?.floatValue ?? 0
        let italic = f.fontDescriptor.symbolicTraits.contains(.traitItalic)
        return w + (italic ? 10 : 0)
    }

    /// The face of `family` nearest the regular one.
    static func regularFace(of family: String) -> String? {
        let all = faces(of: family)
        return all.min { abs(weight($0)) < abs(weight($1)) } ?? all.first
    }
}

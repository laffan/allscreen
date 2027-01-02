// CropOverlayView.swift
//
// Crop (from the print size at the top right): a box over the page, at
// first round all of it. Drag inside the box to move it, a corner or an
// edge to size it; it stays on the page. Its size shows above it, in the
// project's units and in pixels; tap it to type the size (CropSizeViewController),
// which the box takes exactly, about its middle. Cancel, Crop (this project) and New Copy
// (a cropped copy, this project kept as it is) sit under the box, or
// inside it when there is no room. Finger or Pencil.
//
// Adapted from Carnet's Replay Crop box.

import UIKit

final class CropOverlayView: UIView {
    var onCrop: ((DocumentLibrary.PageCrop) -> Void)?
    var onNew: ((DocumentLibrary.PageCrop) -> Void)?
    var onCancel: (() -> Void)?
    /// The size label was tapped: the box now (project pixels) and the
    /// label's frame in this view, to show the size's fields from.
    var onEditSize: ((DocumentLibrary.PageCrop, CGRect) -> Void)?
    /// The size as the top bar gives it, for project pixels.
    var describe: ((Int, Int) -> String)? { didSet { layoutBox() } }
    /// The page in this view's points again (after the view changes size).
    var pageNow: (() -> CGRect?)?

    /// The page in this view's points, and its size in project pixels.
    private var page: CGRect
    private let pixels: CGSize
    /// The box in this view's points.
    private(set) var box: CGRect

    private let shades = (0..<4).map { _ in UIView(frame: .zero) }
    private let border = UIView(frame: .zero)
    private let handles = (0..<8).map { _ in UIView(frame: .zero) }
    private let buttons: UIStackView
    private let sizeLabel = UILabel()
    private var lastSize = CGSize.zero
    /// A size typed in (project pixels), kept exactly until the box is
    /// dragged again (the box in points can't always say it).
    private var exact: DocumentLibrary.PageCrop?

    // Which edges a drag moves (left, top, right, bottom); all: it moves.
    private var dragEdges: (Bool, Bool, Bool, Bool)?
    private var dragStart = CGPoint.zero
    private var boxStart = CGRect.zero
    private let handleReach: CGFloat = 28
    private let minimumSide: CGFloat = 24

    init(frame: CGRect, page: CGRect, pixels: CGSize) {
        self.page = page
        self.pixels = pixels
        box = page
        var cancel = UIButton.Configuration.gray()
        cancel.title = "Cancel"
        var crop = UIButton.Configuration.filled()
        crop.title = "Crop"
        var copy = UIButton.Configuration.gray()
        copy.title = "New Copy"
        let cancelButton = UIButton(configuration: cancel)
        let cropButton = UIButton(configuration: crop)
        let copyButton = UIButton(configuration: copy)
        buttons = UIStackView(arrangedSubviews: [cancelButton, copyButton, cropButton])
        super.init(frame: frame)
        backgroundColor = .clear
        for v in shades {
            v.backgroundColor = UIColor(white: 0, alpha: 0.5)
            v.isUserInteractionEnabled = false
            addSubview(v)
        }
        border.layer.borderWidth = 2
        border.layer.borderColor = UIColor(white: 1, alpha: 0.95).cgColor
        border.isUserInteractionEnabled = false
        addSubview(border)
        for h in handles {
            h.backgroundColor = .white
            h.layer.borderWidth = 1
            h.layer.borderColor = UIColor(white: 0.2, alpha: 1).cgColor
            h.layer.cornerRadius = 3
            h.isUserInteractionEnabled = false
            addSubview(h)
        }
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        sizeLabel.textColor = .white
        sizeLabel.backgroundColor = UIColor(white: 0, alpha: 0.55)
        sizeLabel.layer.cornerRadius = 6
        sizeLabel.clipsToBounds = true
        sizeLabel.textAlignment = .center
        sizeLabel.isUserInteractionEnabled = true
        sizeLabel.accessibilityTraits = .button
        sizeLabel.accessibilityHint = "Type the crop's width and height."
        sizeLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sizeTapped)))
        addSubview(sizeLabel)
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        cropButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.onCrop?(self.crop)
        }, for: .touchUpInside)
        copyButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.onNew?(self.crop)
        }, for: .touchUpInside)
        buttons.axis = .horizontal
        buttons.spacing = 10
        buttons.alignment = .center
        addSubview(buttons)
        isMultipleTouchEnabled = false
        lastSize = frame.size
        layoutBox()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The box in project pixels, whole and on the page.
    var crop: DocumentLibrary.PageCrop {
        if let e = exact { return e }
        let sx = pixels.width / max(page.width, 1), sy = pixels.height / max(page.height, 1)
        let w = Int(pixels.width), h = Int(pixels.height)
        let x0 = min(max(Int(((box.minX - page.minX) * sx).rounded()), 0), w - 1)
        let y0 = min(max(Int(((box.minY - page.minY) * sy).rounded()), 0), h - 1)
        let x1 = min(max(Int(((box.maxX - page.minX) * sx).rounded()), x0 + 1), w)
        let y1 = min(max(Int(((box.maxY - page.minY) * sy).rounded()), y0 + 1), h)
        return DocumentLibrary.PageCrop(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    @objc private func sizeTapped() {
        onEditSize?(crop, sizeLabel.frame)
    }

    /// The box at `width` x `height` project pixels exactly (no larger
    /// than the page), about its middle as it is, kept on the page.
    func setSize(width: Int, height: Int) {
        let c = crop
        let pw = Int(pixels.width), ph = Int(pixels.height)
        let w = min(max(width, 1), pw), h = min(max(height, 1), ph)
        let cx = Double(c.x) + Double(c.width) / 2, cy = Double(c.y) + Double(c.height) / 2
        let x = min(max(Int((cx - Double(w) / 2).rounded()), 0), pw - w)
        let y = min(max(Int((cy - Double(h) / 2).rounded()), 0), ph - h)
        let next = DocumentLibrary.PageCrop(x: x, y: y, width: w, height: h)
        exact = next
        box = rect(of: next)
        layoutBox()
    }

    /// A crop's place in this view's points.
    private func rect(of c: DocumentLibrary.PageCrop) -> CGRect {
        let kx = page.width / max(pixels.width, 1), ky = page.height / max(pixels.height, 1)
        return CGRect(x: page.minX + CGFloat(c.x) * kx, y: page.minY + CGFloat(c.y) * ky,
                      width: CGFloat(c.width) * kx, height: CGFloat(c.height) * ky)
    }

    /// The box is round the whole page.
    var isWholePage: Bool {
        let c = crop
        return c.x == 0 && c.y == 0 && c.width == Int(pixels.width) && c.height == Int(pixels.height)
    }

    private func layoutBox() {
        let r = box
        let b = bounds
        shades[0].frame = CGRect(x: b.minX, y: b.minY, width: b.width, height: max(r.minY - b.minY, 0))
        shades[1].frame = CGRect(x: b.minX, y: r.maxY, width: b.width, height: max(b.maxY - r.maxY, 0))
        shades[2].frame = CGRect(x: b.minX, y: r.minY, width: max(r.minX - b.minX, 0), height: r.height)
        shades[3].frame = CGRect(x: r.maxX, y: r.minY, width: max(b.maxX - r.maxX, 0), height: r.height)
        border.frame = r
        let xs = [r.minX, r.midX, r.maxX], ys = [r.minY, r.midY, r.maxY]
        var i = 0
        for (yi, y) in ys.enumerated() {
            for (xi, x) in xs.enumerated() where !(xi == 1 && yi == 1) {
                handles[i].frame = CGRect(x: x - 8, y: y - 8, width: 16, height: 16)
                i += 1
            }
        }
        let c = crop
        let px = "\(c.width) × \(c.height) px"
        let text = NSMutableAttributedString(string: describe.map { "  \($0(c.width, c.height))  ·  \(px)  " }
                                                ?? "  \(px)  ")
        // A pencil: tap to type the size.
        if let pencil = UIImage(systemName: "pencil")?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            let a = NSTextAttachment(image: pencil)
            a.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
            text.append(NSAttributedString(attachment: a))
            text.append(NSAttributedString(string: "  "))
        }
        sizeLabel.attributedText = text
        let label = sizeLabel.sizeThatFits(CGSize(width: b.width - 16, height: 24))
        let labelSize = CGSize(width: min(label.width, b.width - 16), height: 24)
        let above = r.minY - 10 - labelSize.height >= b.minY + safeAreaInsets.top
        let ly = above ? r.minY - 10 - labelSize.height : r.minY + 10
        let lx = min(max(r.midX - labelSize.width / 2, b.minX + 8), b.maxX - labelSize.width - 8)
        sizeLabel.frame = CGRect(x: lx, y: ly, width: labelSize.width, height: labelSize.height)
        let size = buttons.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bottom = b.maxY - safeAreaInsets.bottom
        let below = r.maxY + 12 + size.height <= bottom
        let y = below ? r.maxY + 12 : max(r.maxY - size.height - 12, b.minY + 8)
        let x = min(max(r.midX - size.width / 2, b.minX + 8), b.maxX - size.width - 8)
        buttons.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The view changed size (the iPad turned): the page is where it is
        // now, and the box keeps its place on it.
        if bounds.size != lastSize, let now = pageNow?(), now.width > 0, now.height > 0 {
            let old = page
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: now.minX + (p.x - old.minX) / max(old.width, 1) * now.width,
                        y: now.minY + (p.y - old.minY) / max(old.height, 1) * now.height)
            }
            let a = map(box.origin), z = map(CGPoint(x: box.maxX, y: box.maxY))
            page = now
            box = exact.map { rect(of: $0) } ?? CGRect(x: a.x, y: a.y, width: z.x - a.x, height: z.y - a.y)
        }
        lastSize = bounds.size
        layoutBox()
    }

    // MARK: Dragging

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        let r = box
        let nearL = abs(p.x - r.minX) < handleReach, nearR = abs(p.x - r.maxX) < handleReach
        let nearT = abs(p.y - r.minY) < handleReach, nearB = abs(p.y - r.maxY) < handleReach
        let withinX = p.x > r.minX - handleReach && p.x < r.maxX + handleReach
        let withinY = p.y > r.minY - handleReach && p.y < r.maxY + handleReach
        if withinX && withinY && (nearL || nearR || nearT || nearB) {
            dragEdges = (nearL && withinY, nearT && withinX, nearR && withinY, nearB && withinX)
        } else if r.contains(p) {
            dragEdges = (true, true, true, true)
        } else {
            dragEdges = nil
        }
        dragStart = p
        boxStart = r
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first, let e = dragEdges else { return }
        let p = t.location(in: self)
        let dx = p.x - dragStart.x, dy = p.y - dragStart.y
        var r = boxStart
        let limit = page
        if e.0 && e.1 && e.2 && e.3 {
            r.origin.x = min(max(r.minX + dx, limit.minX), limit.maxX - r.width)
            r.origin.y = min(max(r.minY + dy, limit.minY), limit.maxY - r.height)
        } else {
            let side = min(minimumSide, limit.width, limit.height)
            var minX = boxStart.minX, minY = boxStart.minY, maxX = boxStart.maxX, maxY = boxStart.maxY
            if e.0 { minX = min(max(minX + dx, limit.minX), maxX - side) }
            if e.2 { maxX = max(min(maxX + dx, limit.maxX), minX + side) }
            if e.1 { minY = min(max(minY + dy, limit.minY), maxY - side) }
            if e.3 { maxY = max(min(maxY + dy, limit.maxY), minY + side) }
            r = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        box = r
        exact = nil
        layoutBox()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { dragEdges = nil }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { dragEdges = nil }
}

/// The crop's size typed in (Crop's size label tapped): width and height in
/// inches, centimetres or pixels, set with Set Size or Return. The box takes
/// it exactly, no larger than the page.
final class CropSizeViewController: UIViewController, UITextFieldDelegate {
    var onSet: ((Int, Int) -> Void)?

    private let dpi: Float
    private let pageWidth: Int, pageHeight: Int
    private var width: Int, height: Int
    /// 0: inches, 1: centimetres, 2: pixels.
    private let unitsControl = UISegmentedControl(items: ["in", "cm", "px"])
    private var shownUnits = 0
    private let widthField = UITextField()
    private let heightField = UITextField()
    private let note = UILabel()

    init(width: Int, height: Int, pageWidth: Int, pageHeight: Int, dpi: Float, units: PrintUnits) {
        self.width = width
        self.height = height
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.dpi = dpi > 0 ? dpi : 300
        super.init(nibName: nil, bundle: nil)
        shownUnits = units == .centimeters ? 1 : 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Crop Size"
        title.font = .preferredFont(forTextStyle: .headline)
        unitsControl.selectedSegmentIndex = shownUnits
        unitsControl.addAction(UIAction { [weak self] _ in self?.unitsChanged() }, for: .valueChanged)
        func row(_ name: String, _ field: UITextField) -> UIStackView {
            let label = UILabel()
            label.text = name
            label.widthAnchor.constraint(equalToConstant: 60).isActive = true
            field.borderStyle = .roundedRect
            field.keyboardType = .decimalPad
            field.textAlignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
            field.clearButtonMode = .whileEditing
            field.delegate = self
            field.accessibilityLabel = name
            let r = UIStackView(arrangedSubviews: [label, field])
            r.spacing = 8
            r.alignment = .center
            return r
        }
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.numberOfLines = 0
        var set = UIButton.Configuration.filled()
        set.title = "Set Size"
        let setButton = UIButton(configuration: set)
        setButton.addAction(UIAction { [weak self] _ in self?.apply() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, unitsControl, row("Width", widthField),
                                                   row("Height", heightField), note, setButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        fill()
        preferredContentSize = CGSize(width: 300, height: 290)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        widthField.becomeFirstResponder()
    }

    /// A length as the fields show it: whole pixels, or inches or
    /// centimetres to two decimals.
    private func text(_ px: Int) -> String {
        shownUnits == 2 ? "\(px)" : PrintSize.length(px, dpi: dpi, units: shownUnits == 1 ? .centimeters : .inches)
    }

    /// Pixels for what a field holds (nil: not a length above zero).
    private func pixels(_ s: String?) -> Int? {
        let t = (s ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Float(t), v > 0, v.isFinite else { return nil }
        if shownUnits == 2 { return max(1, Int(v.rounded())) }
        return PrintSize.pixels(v, shownUnits == 1 ? .centimeters : .inches, dpi: dpi)
    }

    private func fill() {
        widthField.text = text(width)
        heightField.text = text(height)
        let u = shownUnits == 2 ? "px" : (shownUnits == 1 ? "cm" : "in")
        note.text = "The page is \(text(pageWidth)) × \(text(pageHeight)) \(u). The box keeps its middle."
        note.textColor = .secondaryLabel
    }

    private func unitsChanged() {
        // What was typed, in the units it was typed in.
        if let w = pixels(widthField.text) { width = w }
        if let h = pixels(heightField.text) { height = h }
        shownUnits = unitsControl.selectedSegmentIndex
        fill()
    }

    private func apply() {
        guard let w = pixels(widthField.text), let h = pixels(heightField.text) else {
            note.text = "Type a width and a height above zero."
            note.textColor = .systemRed
            return
        }
        let set = onSet
        dismiss(animated: true) { set?(min(w, self.pageWidth), min(h, self.pageHeight)) }
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        if field === widthField { heightField.becomeFirstResponder() } else { apply() }
        return false
    }
}

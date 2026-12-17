//
// TextEditing.swift
//
// Setting text on the canvas: the text being typed shows where it sits,
// turned and sized as the canvas shows it (TextEditorOverlay), with Text
// Options (font, size, line height, letter spacing, alignment, wrapping)
// in a popover (TextOptionsViewController) and the font library's list
// (FontListViewController), where fonts are imported.
//

import UIKit
import UniformTypeIdentifiers

// MARK: - The text being set

/// Over the canvas while text is set: a text view where the text sits on
/// the canvas, at the canvas's zoom and turn, in its group's color,
/// outlined; a bar with Text Options, Cancel and Done. A tap off the text
/// is Done. While its lines wrap, handles on the box's sides drag the
/// width they wrap at.
final class TextEditorOverlay: UIView, UITextViewDelegate {
    /// Done (or a tap off the text): the text as set.
    var onDone: ((TextLayer) -> Void)?
    var onCancel: (() -> Void)?
    /// Text Options was pressed (the button, to anchor a popover).
    var onOptions: ((UIView) -> Void)?
    /// A canvas point (canvas pixels) where the canvas view shows it.
    var mapping: ((SIMD2<Float>) -> CGPoint)?
    /// The page's width, canvas pixels: text typed or pasted on past
    /// twice it wraps at it (TextLayers.runsOffPage).
    var pageWidth: Float = 0

    /// The text as set so far (nil when not setting text).
    private(set) var text: TextLayer?
    private var color = UIColor.black
    /// View points per canvas pixel, as last laid out.
    private var k: CGFloat = 1
    private let box = UIView()
    private let textView = UITextView(usingTextLayoutManager: false)
    private let outline = CAShapeLayer()
    private let tray = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let optionsButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    /// The box's left and right sides while lines wrap: dragged, the
    /// width they wrap at.
    private let wrapHandles = [UIView(), UIView()]
    /// The text as a wrap handle's drag began.
    private var wrapDragStart: TextLayer?
    /// Done was pressed: the text stays on screen, still, until its
    /// picture is under it (end()).
    private var frozen = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = .clear

        outline.fillColor = nil
        outline.strokeColor = UIColor.systemBlue.cgColor
        outline.lineWidth = 1
        outline.lineDashPattern = [5, 4]
        box.layer.addSublayer(outline)
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = false
        textView.textContainer.heightTracksTextView = false
        textView.isScrollEnabled = false
        textView.clipsToBounds = false
        textView.autocorrectionType = .no
        textView.smartQuotesType = .yes
        textView.delegate = self
        box.addSubview(textView)
        addSubview(box)
        for (i, handle) in wrapHandles.enumerated() {
            handle.frame = CGRect(x: 0, y: 0, width: 36, height: 52)
            handle.isHidden = true
            handle.tag = i
            let pill = UIView(frame: CGRect(x: 13, y: 12, width: 10, height: 28))
            pill.backgroundColor = .white
            pill.layer.cornerRadius = 5
            pill.layer.borderColor = UIColor.systemBlue.cgColor
            pill.layer.borderWidth = 1.5
            pill.isUserInteractionEnabled = false
            handle.addSubview(pill)
            handle.isAccessibilityElement = true
            handle.accessibilityLabel = i == 0 ? "Wrap width, left side" : "Wrap width, right side"
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(wrapHandleDragged(_:))))
            addSubview(handle)
        }

        func setUp(_ b: UIButton, symbol: String?, title: String?, label: String, filled: Bool = false) {
            var c = filled ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            if let s = symbol {
                c.image = UIImage(systemName: s, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
            }
            c.title = title
            c.cornerStyle = .capsule
            c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
            b.configuration = c
            b.accessibilityLabel = label
            b.toolTip = label
        }
        setUp(optionsButton, symbol: "textformat.size", title: "Text Options", label: "Text Options")
        setUp(cancelButton, symbol: "xmark", title: nil, label: "Cancel")
        setUp(doneButton, symbol: "checkmark", title: nil, label: "Done", filled: true)
        optionsButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.onOptions?(self.optionsButton)
        }, for: .touchUpInside)
        cancelButton.addAction(UIAction { [weak self] _ in self?.cancel() }, for: .touchUpInside)
        doneButton.addAction(UIAction { [weak self] _ in self?.done() }, for: .touchUpInside)
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let bar = UIStackView(arrangedSubviews: [optionsButton, divider, cancelButton, doneButton])
        bar.axis = .horizontal
        bar.spacing = 8
        bar.alignment = .center
        bar.setCustomSpacing(12, after: optionsButton)
        bar.setCustomSpacing(12, after: divider)
        bar.translatesAutoresizingMaskIntoConstraints = false
        tray.layer.cornerRadius = 22
        tray.clipsToBounds = true
        tray.translatesAutoresizingMaskIntoConstraints = false
        tray.contentView.addSubview(bar)
        addSubview(tray)
        NSLayoutConstraint.activate([
            tray.centerXAnchor.constraint(equalTo: centerXAnchor),
            tray.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 64),
            bar.topAnchor.constraint(equalTo: tray.contentView.topAnchor, constant: 6),
            bar.bottomAnchor.constraint(equalTo: tray.contentView.bottomAnchor, constant: -6),
            bar.leadingAnchor.constraint(equalTo: tray.contentView.leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: tray.contentView.trailingAnchor, constant: -10),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOff(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    var isEditing: Bool { text != nil && !frozen }

    /// Starts setting `t`, typed in `color`.
    func begin(_ t: TextLayer, color: UIColor) {
        text = TextLayers.remeasured(t)
        self.color = color
        frozen = false
        isHidden = false
        isUserInteractionEnabled = true
        tray.isHidden = false
        outline.isHidden = false
        textView.isEditable = true
        textView.attributedText = NSAttributedString(string: t.text, attributes: attributes())
        textView.typingAttributes = attributes()
        refresh()
        textView.becomeFirstResponder()
        // The caret at the end.
        let end = textView.endOfDocument
        textView.selectedTextRange = textView.textRange(from: end, to: end)
    }

    /// The setting changed (Text Options): the text is set again in it,
    /// its anchor kept.
    func apply(_ t: TextLayer) {
        guard var now = text else { return }
        let typed = now.text
        now = t
        now.text = typed
        text = TextLayers.remeasured(now)
        let selection = textView.selectedRange
        textView.textStorage.setAttributes(attributes(), range: NSRange(location: 0, length: textView.textStorage.length))
        textView.typingAttributes = attributes()
        textView.selectedRange = selection
        refresh()
    }

    /// Lays the text out again where the canvas now shows it (zoomed,
    /// slid or turned).
    func refresh() {
        guard let t = text, let map = mapping else { return }
        let c = t.placement.middle
        let o = map(c), ex = map(c + SIMD2<Float>(1, 0))
        let dx = ex.x - o.x, dy = ex.y - o.y
        let newK = max(hypot(dx, dy), 0.0001)
        let angle = atan2(dy, dx) + CGFloat(t.placement.rotation)
        if abs(newK - k) > 1e-6 {
            k = newK
            textView.textStorage.setAttributes(attributes(), range: NSRange(location: 0, length: textView.textStorage.length))
            textView.typingAttributes = attributes()
        }
        let b = t.boxSize
        let scale = CGFloat(t.placement.scale) * k
        let w = CGFloat(b.x) * scale, h = CGFloat(b.y) * scale
        box.transform = .identity
        box.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        box.center = o
        box.transform = CGAffineTransform(rotationAngle: angle)
        // Lines are set as wide as the box (as the picture is), with room
        // for the caret past a line's end.
        textView.frame = CGRect(x: 0, y: 0, width: w + 2, height: h)
        textView.textContainer.size = CGSize(width: t.wrap == nil ? w + 0.5 : w, height: .greatestFiniteMagnitude)
        outline.path = UIBezierPath(rect: box.bounds.insetBy(dx: -4, dy: -4)).cgPath
        outline.frame = box.bounds
        for (i, handle) in wrapHandles.enumerated() {
            handle.isHidden = t.wrap == nil || frozen
            handle.transform = .identity
            handle.center = box.convert(CGPoint(x: i == 0 ? -4 : w + 4, y: h / 2), to: self)
            handle.transform = CGAffineTransform(rotationAngle: angle)
        }
    }

    /// A wrap handle dragged: lines wrap at the box's new width, its
    /// other side and its top staying put.
    @objc private func wrapHandleDragged(_ g: UIPanGestureRecognizer) {
        guard isEditing, let handle = g.view else { return }
        switch g.state {
        case .began:
            wrapDragStart = text
        case .changed, .ended:
            guard let start = wrapDragStart, start.wrap != nil, var now = text else { return }
            let scale = max(k * CGFloat(start.placement.scale), 0.0001)
            // The drag along the box's width, in the text's own pixels.
            let d = g.translation(in: self)
            let angle = atan2(box.transform.b, box.transform.a)
            let along = Float((d.x * cos(angle) + d.y * sin(angle)) / scale)
            let left = handle.tag == 0
            let typed = now.text
            now = TextLayers.rewrapped(start, width: start.boxSize.x + (left ? -along : along), keepingLeft: !left)
            now.text = typed
            text = now
            refresh()
            if g.state == .ended { wrapDragStart = nil }
        default:
            wrapDragStart = nil
        }
    }

    private func attributes() -> [NSAttributedString.Key: Any] {
        guard let t = text else { return [:] }
        return TextLayers.attributes(t, k: k * CGFloat(t.placement.scale), color: color)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard var t = text else { return }
        // (Text already that wide, its wrapping turned off, stays so.)
        let wasOff = TextLayers.runsOffPage(t, pageWidth: pageWidth)
        t.text = textView.text ?? ""
        t = TextLayers.remeasured(t)
        // A paragraph or two pasted in wraps at the page's width.
        if !wasOff, TextLayers.runsOffPage(t, pageWidth: pageWidth) { t = TextLayers.wrapped(t, pageWidth: pageWidth) }
        text = t
        refresh()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool {
        !frozen
    }

    @objc private func tappedOff(_ g: UITapGestureRecognizer) {
        guard isEditing else { return }
        let p = g.location(in: box)
        if box.bounds.insetBy(dx: -12, dy: -12).contains(p) { return }
        if tray.frame.contains(g.location(in: self)) { return }
        if wrapHandles.contains(where: { !$0.isHidden && $0.frame.contains(g.location(in: self)) }) { return }
        done()
    }

    /// Only the text, its outline and the bar take touches while editing;
    /// off them, a tap is Done (the canvas gets nothing).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled else { return nil }
        return super.hitTest(point, with: event) ?? self
    }

    /// Done: the text as typed goes to onDone (also when the canvas
    /// moves on to something else).
    func done() {
        guard isEditing, var t = text else { return }
        t.text = textView.text ?? ""
        freeze()
        onDone?(TextLayers.remeasured(t))
    }

    private func cancel() {
        guard isEditing else { return }
        onCancel?()
    }

    /// Still on screen, not editable, until end().
    private func freeze() {
        frozen = true
        textView.resignFirstResponder()
        textView.isEditable = false
        textView.selectedRange = NSRange(location: 0, length: 0)
        tray.isHidden = true
        outline.isHidden = true
        for handle in wrapHandles { handle.isHidden = true }
        isUserInteractionEnabled = false
    }

    /// Takes the text away (its picture now shows, or it was cancelled).
    func end() {
        if !frozen { textView.resignFirstResponder() }
        text = nil
        frozen = false
        isHidden = true
        wrapDragStart = nil
        for handle in wrapHandles { handle.isHidden = true }
        textView.attributedText = nil
    }
}

// MARK: - Text Options

/// Font, size, line height, letter spacing, alignment and wrapping for
/// the text being set; each change goes to `onChange` as it is made.
final class TextOptionsViewController: UITableViewController {
    var onChange: ((TextLayer) -> Void)?
    private var text: TextLayer
    private let dpi: Float
    private let units: PrintUnits
    /// The page's width, canvas pixels: what Wrap Lines wraps at first.
    private let pageWidth: Float

    private let sizeField = UITextField()
    private let sizeStepper = UIStepper()
    private let lineSlider = UISlider()
    private let lineLabel = UILabel()
    private let trackSlider = UISlider()
    private let trackLabel = UILabel()
    private let alignControl = UISegmentedControl(items: [
        UIImage(systemName: "text.alignleft") ?? UIImage(),
        UIImage(systemName: "text.aligncenter") ?? UIImage(),
        UIImage(systemName: "text.alignright") ?? UIImage(),
        UIImage(systemName: "text.justify") ?? UIImage(),
    ])
    private let wrapSwitch = UISwitch()
    private let widthField = UITextField()

    init(text: TextLayer, dpi: Float, units: PrintUnits, pageWidth: Float) {
        self.text = text
        self.dpi = dpi
        self.units = units
        self.pageWidth = pageWidth
        super.init(style: .insetGrouped)
        title = "Text Options"
        preferredContentSize = CGSize(width: 360, height: 470)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.keyboardDismissMode = .onDrag

        sizeField.keyboardType = .decimalPad
        sizeField.textAlignment = .right
        sizeField.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        sizeField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        sizeField.addAction(UIAction { [weak self] _ in self?.sizeTyped() }, for: .editingDidEnd)
        sizeField.addAction(UIAction { [weak self] _ in self?.sizeTyped() }, for: .editingDidEndOnExit)
        sizeStepper.minimumValue = 1
        sizeStepper.maximumValue = 2000
        sizeStepper.stepValue = 1
        sizeStepper.autorepeat = true
        sizeStepper.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.setPoints(Float(self.sizeStepper.value))
        }, for: .valueChanged)

        lineSlider.minimumValue = 0.6
        lineSlider.maximumValue = 3
        lineSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.text.lineHeight = (self.lineSlider.value * 20).rounded() / 20
            self.changed()
        }, for: .valueChanged)
        trackSlider.minimumValue = -200
        trackSlider.maximumValue = 800
        trackSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.text.tracking = (self.trackSlider.value / 10).rounded() * 10
            self.changed()
        }, for: .valueChanged)
        for l in [lineLabel, trackLabel] {
            l.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
            l.textColor = .secondaryLabel
            l.textAlignment = .right
            l.widthAnchor.constraint(equalToConstant: 54).isActive = true
        }
        alignControl.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.text.alignment = self.alignControl.selectedSegmentIndex
            self.changed()
            self.updateWrapNote()
        }, for: .valueChanged)
        wrapSwitch.addAction(UIAction { [weak self] _ in self?.wrapToggled() }, for: .valueChanged)
        widthField.keyboardType = .decimalPad
        widthField.textAlignment = .right
        widthField.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        widthField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        widthField.addAction(UIAction { [weak self] _ in self?.widthTyped() }, for: .editingDidEnd)
        widthField.addAction(UIAction { [weak self] _ in self?.widthTyped() }, for: .editingDidEndOnExit)
        showValues()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    private func changed() {
        showValues()
        onChange?(text)
    }

    private func showValues() {
        let pt = TextLayers.points(text.size, dpi: dpi)
        sizeField.text = Self.number(pt)
        sizeStepper.value = Double(pt.rounded())
        lineSlider.value = text.lineHeight
        lineLabel.text = String(format: "%.2f×", text.lineHeight)
        trackSlider.value = text.tracking
        trackLabel.text = "\(Int(text.tracking))"
        alignControl.selectedSegmentIndex = text.alignment
        wrapSwitch.isOn = text.wrap != nil
        widthField.text = text.wrap.map { Self.number($0 / dpi * units.perInch) }
    }

    private static func number(_ v: Float) -> String {
        guard v.isFinite, abs(v) < 1e9 else { return "" }
        let r = (v * 100).rounded() / 100
        return r == r.rounded() ? "\(Int(r))" : String(format: "%g", r)
    }

    private static func parse(_ s: String?) -> Float? {
        guard let s = s?.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces),
              let v = Float(s), v.isFinite, v > 0 else { return nil }
        return v
    }

    private func setPoints(_ pt: Float) {
        text.size = TextLayers.pixels(points: min(max(pt, 1), 2000), dpi: dpi)
        changed()
    }

    private func sizeTyped() {
        if let v = Self.parse(sizeField.text) { setPoints(v) } else { showValues() }
    }

    private func wrapToggled() {
        if wrapSwitch.isOn {
            // As wide as the page, the box across it; its sides' handles
            // (or Width) change that.
            text = TextLayers.wrapped(text, pageWidth: pageWidth > 0 ? pageWidth : text.boxSize.x)
        } else {
            text.wrap = nil
        }
        changed()
        // The Width row comes and goes (the switch's own row stays).
        let width = IndexPath(row: 1, section: 2)
        let shown = tableView.numberOfRows(inSection: 2) == 2
        if text.wrap != nil, !shown {
            tableView.insertRows(at: [width], with: .automatic)
        } else if text.wrap == nil, shown {
            tableView.deleteRows(at: [width], with: .automatic)
        }
        updateWrapNote()
    }

    private func widthTyped() {
        if let v = Self.parse(widthField.text) {
            text.wrap = min(max(v / units.perInch * dpi, text.size), TextLayers.widestLine)
            changed()
        } else {
            showValues()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 2
        case 1: return 4
        default: return text.wrap == nil ? 1 : 2
        }
    }

    /// Justified with no wrapping spreads nothing: the Wrapping section says so.
    private var wrapNote: String? {
        text.alignment == 3 && text.wrap == nil ? "Justified lines spread only where they wrap." : nil
    }

    private func updateWrapNote() {
        tableView.beginUpdates()
        tableView.footerView(forSection: 2)?.textLabel?.text = wrapNote ?? " "
        tableView.footerView(forSection: 2)?.setNeedsLayout()
        tableView.endUpdates()
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        // (Always a footer for Wrapping, so its text can change in place.)
        section == 2 ? (wrapNote ?? " ") : nil
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["Font", "Type", "Wrapping"][section]
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.selectionStyle = .none
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            let family = UIFont(name: text.font, size: 17)?.familyName ?? text.font
            cell.textLabel?.text = "Family"
            cell.detailTextLabel?.text = family
            cell.detailTextLabel?.font = TextLayers.uiFont(text.font, size: 17)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (0, 1):
            cell.textLabel?.text = "Style"
            cell.detailTextLabel?.text = FontLibrary.styleName(text.font)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (1, 0):
            cell.textLabel?.text = "Size (pt)"
            cell.accessoryView = Self.row([sizeField, sizeStepper])
        case (1, 1):
            cell.textLabel?.text = "Line Height"
            cell.accessoryView = Self.row([lineSlider, lineLabel], width: 200)
        case (1, 2):
            cell.textLabel?.text = "Spacing"
            cell.accessoryView = Self.row([trackSlider, trackLabel], width: 200)
        case (1, 3):
            cell.textLabel?.text = "Align"
            cell.accessoryView = Self.row([alignControl])
        case (2, 0):
            cell.textLabel?.text = "Wrap Lines"
            cell.accessoryView = wrapSwitch
        default:
            cell.textLabel?.text = "Width (\(units.symbol))"
            cell.accessoryView = Self.row([widthField])
        }
        return cell
    }

    private static func row(_ views: [UIView], width: CGFloat? = nil) -> UIView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = .horizontal
        s.spacing = 8
        s.alignment = .center
        let fit = s.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        s.frame = CGRect(x: 0, y: 0, width: width ?? fit.width, height: max(fit.height, 32))
        return s
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else { return }
        if indexPath.row == 0 {
            let list = FontListViewController(current: text.font)
            list.onPick = { [weak self] face in
                guard let self = self else { return }
                self.text.font = face
                self.changed()
                self.navigationController?.popViewController(animated: true)
            }
            navigationController?.pushViewController(list, animated: true)
        } else {
            let family = UIFont(name: text.font, size: 17)?.familyName ?? ""
            let list = FontFacesViewController(family: family, current: text.font)
            list.onPick = { [weak self] face in
                guard let self = self else { return }
                self.text.font = face
                self.changed()
                self.navigationController?.popViewController(animated: true)
            }
            navigationController?.pushViewController(list, animated: true)
        }
    }
}

// MARK: - Fonts

/// The font library's families, imported ones first (each can be removed),
/// then the system's; each name shown in its own face. Import Font… at
/// the top brings in font files.
final class FontListViewController: UITableViewController, UIDocumentPickerDelegate {
    /// A family was chosen: its regular face's PostScript name.
    var onPick: ((String) -> Void)?
    private let current: String
    private var imported: [String] = []
    private var system: [String] = []

    init(current: String) {
        self.current = current
        super.init(style: .insetGrouped)
        title = "Fonts"
        preferredContentSize = CGSize(width: 360, height: 470)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Import…", style: .plain, target: self,
                                                            action: #selector(importTapped))
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
                                               name: FontLibrary.didChange, object: nil)
        reload()
    }

    @objc private func libraryChanged() {
        reload()
    }

    private func reload() {
        imported = FontLibrary.shared.importedFamilies
        system = FontLibrary.shared.systemFamilies
        tableView.reloadData()
    }

    @objc private func importTapped() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: FontLibrary.types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var failed: [String] = []
        for url in urls where FontLibrary.shared.importFont(at: url).isEmpty {
            failed.append(url.lastPathComponent)
        }
        reload()
        if !failed.isEmpty {
            let alert = UIAlertController(title: "Can't Import Font",
                                          message: "\(failed.joined(separator: ", ")) could not be read as a font.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? max(imported.count, 1) : system.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Imported" : "On This iPad"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? "Fonts imported here, or dropped on the canvas, can be used in every project." : nil
    }

    private func family(at indexPath: IndexPath) -> String? {
        if indexPath.section == 0 { return imported.indices.contains(indexPath.row) ? imported[indexPath.row] : nil }
        return system[indexPath.row]
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        guard let family = family(at: indexPath) else {
            cell.textLabel?.text = "None yet"
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }
        cell.textLabel?.text = family
        if let face = FontLibrary.regularFace(of: family) {
            cell.textLabel?.font = TextLayers.uiFont(face, size: 19)
        }
        let currentFamily = UIFont(name: current, size: 12)?.familyName
        cell.accessoryType = family == currentFamily ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let family = family(at: indexPath), let face = FontLibrary.regularFace(of: family) else { return }
        onPick?(face)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 0, let family = family(at: indexPath) else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, done in
            FontLibrary.shared.remove(family: family)
            self?.reload()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }
}

/// A family's faces (Regular, Bold, Italic…), each shown in itself.
final class FontFacesViewController: UITableViewController {
    var onPick: ((String) -> Void)?
    private let faces: [String]
    private let current: String

    init(family: String, current: String) {
        faces = FontLibrary.faces(of: family)
        self.current = current
        super.init(style: .insetGrouped)
        title = family.isEmpty ? "Style" : family
        preferredContentSize = CGSize(width: 360, height: 470)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { faces.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        let face = faces[indexPath.row]
        cell.textLabel?.text = FontLibrary.styleName(face)
        cell.textLabel?.font = TextLayers.uiFont(face, size: 19)
        cell.accessoryType = face == current ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onPick?(faces[indexPath.row])
    }
}

/// Picks font files and brings them into the font library (Import Font…).
final class FontImporter: NSObject, UIDocumentPickerDelegate {
    /// The faces brought in (PostScript names) and the files that weren't fonts.
    private var done: (([String], [String]) -> Void)?

    func present(from host: UIViewController, done: @escaping ([String], [String]) -> Void) {
        self.done = done
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: FontLibrary.types, asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        host.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var added: [String] = [], failed: [String] = []
        for url in urls {
            let names = FontLibrary.shared.importFont(at: url)
            if names.isEmpty { failed.append(url.lastPathComponent) } else { added += names }
        }
        let report = done
        done = nil
        report?(added, failed)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        done = nil
    }
}

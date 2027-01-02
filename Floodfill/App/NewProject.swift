// NewProject.swift
//
// The New Project sheet: a name, a size in inches or centimetres (typed,
// or one of the common US paper sizes, portrait or landscape) and the
// resolution, 300 dpi unless Change DPI sets another. Sizes too large
// for this iPad at that resolution are greyed out.

import UIKit

final class NewProjectViewController: UIViewController, UITextFieldDelegate {

    /// What to make: its name, its size in pixels and its resolution, and
    /// the units the size was given in.
    struct Spec {
        var name: String
        var width: Int
        var height: Int
        var dpi: Float
        var units: PrintUnits
    }

    var onCreate: ((Spec) -> Void)?

    private let fits: (Int, Int) -> Bool
    private let nameField = UITextField()
    private let unitsControl = UISegmentedControl(items: ["Inches", "Centimetres"])
    private let orientation = UISegmentedControl(items: ["Portrait", "Landscape"])
    private let widthField = UITextField()
    private let heightField = UITextField()
    private let pixelsLabel = UILabel()
    private let warning = UILabel()
    private let dpiButton = UIButton(type: .system)
    private let presetStack = UIStackView()
    private var presetButtons: [UIButton] = []
    private var dpi: Float = 300
    private static let unitsKey = "NewProjectUnits"
    /// Width and height in inches, as last set (the fields show them in
    /// the units chosen).
    private var inches = SIMD2<Float>(8.5, 11)

    init(name: String, fits: @escaping (Int, Int) -> Bool) {
        self.fits = fits
        super.init(nibName: nil, bundle: nil)
        nameField.text = name
        preferredContentSize = CGSize(width: 520, height: 600)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var units: PrintUnits { unitsControl.selectedSegmentIndex == 1 ? .centimeters : .inches }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "New Project"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Create", style: .done, target: self,
                                                            action: #selector(create))

        nameField.borderStyle = .roundedRect
        nameField.placeholder = "Name"
        nameField.clearButtonMode = .whileEditing
        nameField.autocapitalizationType = .sentences
        nameField.returnKeyType = .done
        nameField.delegate = self

        unitsControl.selectedSegmentIndex = UserDefaults.standard.string(forKey: Self.unitsKey) == "cm" ? 1 : 0
        unitsControl.addAction(UIAction { [weak self] _ in self?.unitsChanged() }, for: .valueChanged)
        orientation.selectedSegmentIndex = 0
        orientation.addAction(UIAction { [weak self] _ in self?.orientationChanged() }, for: .valueChanged)

        for f in [widthField, heightField] {
            f.borderStyle = .roundedRect
            f.keyboardType = .decimalPad
            f.textAlignment = .right
            f.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
            f.addAction(UIAction { [weak self] _ in self?.sizeTyped() }, for: .editingChanged)
            f.widthAnchor.constraint(equalToConstant: 110).isActive = true
        }
        widthField.accessibilityLabel = "Width"
        heightField.accessibilityLabel = "Height"
        let times = UILabel()
        times.text = "×"
        let sizeRow = UIStackView(arrangedSubviews: [widthField, times, heightField, UIView()])
        sizeRow.spacing = 10
        sizeRow.alignment = .center

        // The common sizes, a button each (portrait; Landscape turns them).
        presetStack.axis = .vertical
        presetStack.spacing = 8
        var row: UIStackView?
        for (i, p) in PrintSize.presets.enumerated() {
            if i % 4 == 0 {
                let r = UIStackView()
                r.spacing = 8
                r.distribution = .fillEqually
                presetStack.addArrangedSubview(r)
                row = r
            }
            var c = UIButton.Configuration.gray()
            c.title = p.name
            c.titleLineBreakMode = .byTruncatingTail
            let b = UIButton(configuration: c)
            b.addAction(UIAction { [weak self] _ in self?.choosePreset(i) }, for: .touchUpInside)
            presetButtons.append(b)
            row?.addArrangedSubview(b)
        }
        if let last = presetStack.arrangedSubviews.last as? UIStackView {
            while last.arrangedSubviews.count < 4 { last.addArrangedSubview(UIView()) }
        }

        pixelsLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        pixelsLabel.textColor = .secondaryLabel
        dpiButton.addAction(UIAction { [weak self] _ in self?.changeDPI() }, for: .touchUpInside)
        dpiButton.titleLabel?.font = .systemFont(ofSize: 13)
        let dpiRow = UIStackView(arrangedSubviews: [pixelsLabel, UIView(), dpiButton])
        dpiRow.alignment = .center
        warning.font = .systemFont(ofSize: 13)
        warning.textColor = .systemOrange
        warning.numberOfLines = 0
        warning.isHidden = true

        let form = UIStackView(arrangedSubviews: [
            caption("Name"), nameField,
            caption("Size"), unitsControl, presetStack, orientation, sizeRow, dpiRow, warning,
        ])
        form.axis = .vertical
        form.spacing = 10
        form.setCustomSpacing(20, after: nameField)
        form.setCustomSpacing(14, after: presetStack)
        form.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(form)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            form.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            form.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            form.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
        showSize()
    }

    private func caption(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text.uppercased()
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor = .secondaryLabel
        return l
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    // MARK: Size

    private func format(_ inchesValue: Float) -> String {
        let v = inchesValue * units.perInch
        let r = (v * 100).rounded() / 100
        if r == r.rounded() { return String(Int(r)) }
        var s = String(format: "%.2f", r)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }

    private func showSize() {
        widthField.text = format(inches.x)
        heightField.text = format(inches.y)
        update()
    }

    private func unitsChanged() {
        UserDefaults.standard.set(units.rawValue, forKey: Self.unitsKey)
        showSize()
    }

    private func orientationChanged() {
        let landscape = orientation.selectedSegmentIndex == 1
        if (inches.x > inches.y) != landscape { inches = SIMD2<Float>(inches.y, inches.x) }
        showSize()
    }

    private func choosePreset(_ i: Int) {
        let p = PrintSize.presets[i]
        let landscape = orientation.selectedSegmentIndex == 1
        inches = landscape ? SIMD2<Float>(p.height, p.width) : SIMD2<Float>(p.width, p.height)
        showSize()
    }

    private func sizeTyped() {
        func value(_ f: UITextField) -> Float? {
            Float((f.text ?? "").replacingOccurrences(of: ",", with: ".")).flatMap { $0 > 0 ? $0 : nil }
        }
        if let w = value(widthField) { inches.x = w / units.perInch }
        if let h = value(heightField) { inches.y = h / units.perInch }
        if inches.x != inches.y {
            orientation.selectedSegmentIndex = inches.x > inches.y ? 1 : 0
        }
        update()
    }

    private var pixels: (width: Int, height: Int) {
        (PrintSize.pixels(inches.x, .inches, dpi: dpi), PrintSize.pixels(inches.y, .inches, dpi: dpi))
    }

    /// The pixel size, the resolution link, which presets fit, and Create.
    private func update() {
        let px = pixels
        pixelsLabel.text = "\(px.width) × \(px.height) px"
        dpiButton.setTitle("\(Int(dpi.rounded())) dpi · Change DPI", for: .normal)
        let landscape = orientation.selectedSegmentIndex == 1
        for (i, p) in PrintSize.presets.enumerated() {
            let w = PrintSize.pixels(landscape ? p.height : p.width, .inches, dpi: dpi)
            let h = PrintSize.pixels(landscape ? p.width : p.height, .inches, dpi: dpi)
            presetButtons[i].isEnabled = fits(w, h)
            let selected = abs(inches.x - (landscape ? p.height : p.width)) < 0.01
                && abs(inches.y - (landscape ? p.width : p.height)) < 0.01
            var c = presetButtons[i].configuration
            c?.baseBackgroundColor = selected ? .tintColor : nil
            c?.baseForegroundColor = selected ? .white : nil
            presetButtons[i].configuration = c
        }
        let ok = fits(px.width, px.height)
        warning.isHidden = ok
        warning.text = "Too large for this iPad at \(Int(dpi.rounded())) dpi. Choose a smaller size, or a lower resolution with Change DPI."
        navigationItem.rightBarButtonItem?.isEnabled = ok
    }

    private func changeDPI() {
        let alert = UIAlertController(title: "Resolution", message: "Pixels per inch. 300 suits most screen printing.",
                                      preferredStyle: .alert)
        alert.addTextField { [weak self] f in
            f.text = "\(Int((self?.dpi ?? 300).rounded()))"
            f.keyboardType = .numberPad
        }
        for preset: Float in [150, 300, 600] {
            alert.addAction(UIAlertAction(title: "\(Int(preset)) dpi", style: .default) { [weak self] _ in
                self?.dpi = preset
                self?.update()
            })
        }
        alert.addAction(UIAlertAction(title: "Use Typed Value", style: .default) { [weak self, weak alert] _ in
            guard let text = alert?.textFields?.first?.text, let v = Float(text), v >= 36, v <= 2400 else { return }
            self?.dpi = v
            self?.update()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func create() {
        let px = pixels
        guard fits(px.width, px.height) else { return }
        let spec = Spec(name: nameField.text?.trimmingCharacters(in: .whitespaces) ?? "", width: px.width,
                        height: px.height, dpi: dpi, units: units)
        dismiss(animated: true) { [weak self] in self?.onCreate?(spec) }
    }
}

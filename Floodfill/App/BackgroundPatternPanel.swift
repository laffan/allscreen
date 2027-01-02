// BackgroundPatternPanel.swift
//
// The background pattern's settings, under its button in the top bar: the
// Pattern tab of Carnet's canvas settings (none, grid, dot or isometric,
// its spacing and its opacity), by itself, and a checkbox for whether it
// lies over the layers or under them.

import UIKit

final class BackgroundPatternViewController: UIViewController {
    /// Every change, as it is made.
    var onChange: ((BackgroundPattern) -> Void)?

    private var background: BackgroundPattern
    private static let kinds: [(title: String, pattern: SurfaceKind.Pattern)] = [
        ("None", .none), ("Grid", .grid), ("Dot", .dot), ("Isometric", .isometric),
    ]
    private let kindControl = UISegmentedControl(items: BackgroundPatternViewController.kinds.map { $0.title })
    private let spacingSlider = UISlider()
    private let spacingLabel = UILabel()
    private let opacitySlider = UISlider()
    private let opacityLabel = UILabel()
    private let overlayBox = UIButton(configuration: .plain())
    private let stack = UIStackView()
    private static let width: CGFloat = 400

    init(_ background: BackgroundPattern) {
        self.background = background
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        overrideUserInterfaceStyle = .dark
        popoverPresentationController?.backgroundColor = BarView.fill
        preferredContentSize = CGSize(width: Self.width, height: 160)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func row(_ name: String, _ slider: UISlider, _ value: UILabel) -> UIStackView {
        let caption = UILabel()
        caption.text = name
        caption.font = .systemFont(ofSize: 13)
        caption.textColor = .secondaryLabel
        caption.widthAnchor.constraint(equalToConstant: 58).isActive = true
        value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        value.textAlignment = .right
        value.widthAnchor.constraint(equalToConstant: 48).isActive = true
        slider.accessibilityLabel = name
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        let r = UIStackView(arrangedSubviews: [caption, slider, value])
        r.spacing = 10
        r.alignment = .center
        return r
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BarView.fill
        kindControl.accessibilityLabel = "Background pattern"
        kindControl.selectedSegmentIndex = Self.kinds.firstIndex { $0.pattern == background.pattern } ?? 0
        kindControl.addTarget(self, action: #selector(changed), for: .valueChanged)
        spacingSlider.minimumValue = 0
        spacingSlider.maximumValue = Float(SurfaceKind.maxSpacing)
        spacingSlider.value = Float(background.spacing)
        opacitySlider.minimumValue = 0
        opacitySlider.maximumValue = 100
        opacitySlider.value = Float(background.opacity)
        overlayBox.contentHorizontalAlignment = .leading
        overlayBox.configuration?.title = "Overlay"
        overlayBox.configuration?.imagePadding = 8
        overlayBox.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        overlayBox.configuration?.baseForegroundColor = .label
        overlayBox.accessibilityHint = "On: the pattern shows over the layers. Off: under them"
        overlayBox.addAction(UIAction { [weak self] _ in self?.toggleOverlay() }, for: .touchUpInside)
        for v in [kindControl, row("Spacing", spacingSlider, spacingLabel),
                  row("Opacity", opacitySlider, opacityLabel), overlayBox] as [UIView] { stack.addArrangedSubview(v) }
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: g.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
        ])
        refresh()
    }

    /// The amounts beside their sliders, and the checkbox (dimmed with no
    /// pattern).
    private func refresh() {
        spacingLabel.text = String(format: "%.2g×", background.spacingScale)
        opacityLabel.text = "\(background.opacity)%"
        let on = background.pattern != .none
        for s in [spacingSlider, opacitySlider] { s.isEnabled = on }
        for l in [spacingLabel, opacityLabel] { l.alpha = on ? 1 : 0.4 }
        overlayBox.configuration?.image = UIImage(systemName: background.overlay ? "checkmark.square.fill" : "square")
        overlayBox.accessibilityValue = background.overlay ? "On" : "Off"
        overlayBox.isEnabled = on
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let fit = stack.systemLayoutSizeFitting(CGSize(width: Self.width - 32,
                                                       height: UIView.layoutFittingCompressedSize.height),
                                                withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        preferredContentSize = CGSize(width: Self.width, height: ceil(fit.height) + 32)
    }

    @objc private func changed() {
        var next = background
        next.pattern = Self.kinds[max(kindControl.selectedSegmentIndex, 0)].pattern
        next.spacing = Int(spacingSlider.value.rounded())
        next.opacity = Int(opacitySlider.value.rounded())
        take(next)
    }

    private func toggleOverlay() {
        var next = background
        next.overlay.toggle()
        take(next)
    }

    private func take(_ next: BackgroundPattern) {
        guard next != background else { return }
        background = next
        refresh()
        onChange?(next)
    }
}

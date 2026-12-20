// ImportedPanel.swift
//
// The sidebar's menu of imported brushes: those imported from Procreate
// (ImportedBrushes), and the items that bring in more. The chosen brush's
// settings tray sits under its button while it is in use, as a tool's sits
// under its picture.

import UIKit

final class ImportedPanel: UIView {
    var onSelect: ((String) -> Void)?
    var onImport: (() -> Void)?
    var onAddLibrary: (() -> Void)?
    var onDelete: ((String) -> Void)?

    private let button = UIButton(type: .system)
    private let stack = UIStackView()
    private let store: ImportedBrushes
    private let width: CGFloat
    /// The brush in hand (shown on the button), and whether it is in use.
    private var current: String?
    private var active = false
    private static let thumbnails = NSCache<NSString, UIImage>()

    /// `column`: the sidebar's width. `width`: the button's, as a tool
    /// tray's.
    init(store: ImportedBrushes, column: CGFloat, width: CGFloat, corner: CGFloat) {
        self.store = store
        self.width = width
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        translatesAutoresizingMaskIntoConstraints = false
        button.layer.cornerRadius = corner
        button.layer.cornerCurve = .continuous
        button.clipsToBounds = true
        button.showsMenuAsPrimaryAction = true
        // Made afresh each time it opens: brushes come and go.
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.items() ?? []) }])
        button.showsLargeContentViewer = true
        stack.addArrangedSubview(button)
        stack.axis = .vertical
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: column),
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        show(nil, active: false, erasing: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The button shows `tip`, named (nil: just the import symbol), lit
    /// while in use.
    func show(_ tip: BrushTip?, active: Bool, erasing: Bool) {
        current = tip?.id
        self.active = active
        var config = UIButton.Configuration.plain()
        if let tip = tip {
            config.attributedTitle = AttributedString(tip.name, attributes: AttributeContainer([
                .font: UIFont.systemFont(ofSize: 10, weight: .medium),
            ]))
        }
        config.titleLineBreakMode = .byTruncatingTail
        config.titleAlignment = .center
        config.image = tip.flatMap { Self.thumbnail($0.id, store, width: width - 8) }
            ?? UIImage(systemName: "square.and.arrow.down",
                       withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        config.imagePlacement = .top
        config.imagePadding = 3
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 3, bottom: 6, trailing: 3)
        config.background.backgroundColor = .clear
        config.baseForegroundColor = active ? .white : .label
        button.configuration = config
        button.backgroundColor = active ? .tintColor : BarView.fill
        button.accessibilityLabel = tip.map { "Imported brush, \($0.name)" + (active && erasing ? ", inverted to erase" : "") }
            ?? "Imported brushes"
        button.accessibilityHint = "Shows the imported brushes, and imports more."
        button.accessibilityTraits = active ? [.button, .selected] : .button
        button.largeContentTitle = tip?.name ?? "Imported brushes"
    }

    /// The settings tray under the button, its top tucked behind it (take
    /// it out with removeFromSuperview).
    func place(_ tray: UIView, tuck: CGFloat) {
        stack.addArrangedSubview(tray)
        stack.setCustomSpacing(-tuck, after: button)
        stack.sendSubviewToBack(tray)
    }

    /// What is drawn otherwise than Procreate would for want of its images,
    /// or nil.
    static func lacking(_ e: ImportedBrushes.Entry?) -> String? {
        guard let e = e else { return nil }
        switch (e.lacksShape, e.lacksGrain) {
        case (true, true): return "Shape and grain images not found"
        case (true, false): return "Shape image not found: a round tip"
        case (false, true): return "Grain image not found: a plain grain"
        case (false, false): return nil
        }
    }

    private func items() -> [UIMenuElement] {
        let tips = store.all()
        let brushes = tips.map { tip -> UIAction in
            let a = UIAction(title: tip.name, image: Self.thumbnail(tip.id, store, width: 66)) { [weak self] _ in
                self?.onSelect?(tip.id)
            }
            a.subtitle = Self.lacking(store.entry(tip.id))
            a.state = tip.id == current ? .on : .off
            return a
        }
        var add: [UIMenuElement] = [
            UIAction(title: "Import Brush…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.onImport?()
            },
            UIAction(title: "Add Texture Library…", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                self?.onAddLibrary?()
            },
        ]
        if !tips.isEmpty {
            add.append(UIMenu(title: "Delete", image: UIImage(systemName: "trash"), children: tips.map { tip in
                UIAction(title: tip.name, attributes: .destructive) { [weak self] _ in self?.onDelete?(tip.id) }
            }))
        }
        return [UIMenu(title: tips.isEmpty ? "No brushes yet" : "", options: .displayInline, children: brushes),
                UIMenu(title: "", options: .displayInline, children: add)]
    }

    /// Procreate's picture of the brush (white on clear, so it takes the
    /// button's or the menu's colour), `width` points across.
    private static func thumbnail(_ id: String, _ store: ImportedBrushes, width: CGFloat) -> UIImage? {
        let key = "\(id) \(Int(width))" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let whole = UIImage(contentsOfFile: store.thumbnailURL(id).path), whole.size.width > 0 else { return nil }
        let size = CGSize(width: width, height: max((width * whole.size.height / whole.size.width).rounded(), 8))
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            whole.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
        thumbnails.setObject(image, forKey: key)
        return image
    }
}

/// A line at the top of the screen that goes away by itself: something was
/// done that needs no answer.
final class BriefNote: UIView {
    static func show(_ text: String, in view: UIView) {
        for old in view.subviews where old is BriefNote { old.removeFromSuperview() }
        let note = BriefNote(text)
        view.addSubview(note)
        NSLayoutConstraint.activate([
            note.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            note.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 76),
            note.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
        note.alpha = 0
        UIView.animate(withDuration: 0.2) { note.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: text)
        // Long enough to read it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2 + Double(text.count) * 0.03) { [weak note] in
            UIView.animate(withDuration: 0.3, animations: { note?.alpha = 0 }) { _ in note?.removeFromSuperview() }
        }
    }

    private init(_ text: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.13, alpha: 0.96)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

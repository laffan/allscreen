import UIKit

// The active brushes: the brushes (and colors) in hand for the work going on,
// pulled out of the sidebar into a tray. Between a tool and a preset: a
// preset is kept as it was saved, but an active brush keeps up with its
// settings as they are changed while it is in use, and there can be several
// of one tool. The tray lies in the sidebar over the tools (its dock) or
// floats over the canvas, where it was dragged. CanvasViewController fills
// it and moves it.

/// A brush in the tray: a tool with its settings, or an imported brush with
/// its size and opacity.
struct ActiveBrush: Codable, Equatable {
    var id = UUID()
    /// The tool and its settings (of an imported brush, only its color
    /// counts: the rest is in `imported`).
    var preset: ToolPreset
    var imported: ImportedBrushes.Preset?

    /// The same brush with the same settings.
    func matches(_ other: ActiveBrush) -> Bool {
        preset == other.preset && imported == other.imported
    }
}

/// What is in the tray and where it is, kept across launches.
struct ActiveSet: Codable, Equatable {
    /// How many brushes, and how many colors, the tray holds: more than
    /// this and it stands taller than the screen.
    static let limit = 10

    var brushes: [ActiveBrush] = []
    /// sRGB 0...1, r g b.
    var colors: [[Float]] = []
    var docked = true
    /// Where it floats: its upper left corner, under the top bar.
    var x: Double = 0
    var y: Double = 0
    /// The saved set this is (see ActiveSets), nil if it was never saved.
    var saved: UUID?

    var isEmpty: Bool { brushes.isEmpty && colors.isEmpty }

    private static let file = "ActiveBrushes.json"

    static func load() -> ActiveSet {
        guard let url = ToolPreset.settingsFile(file), let data = try? Data(contentsOf: url),
              let set = try? JSONDecoder().decode(ActiveSet.self, from: data) else { return ActiveSet() }
        return set
    }

    func save() {
        guard let url = ToolPreset.settingsFile(Self.file), let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Two colors no eye would tell apart.
    static func same(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1.5 / 255 }
    }
}

/// The tray: a grip along its top, the active brushes under it, then the
/// colors, and three dots along its foot. Hold any of the brushes and
/// colors to put them in order or take them out (JiggleList). Empty, it is
/// a dashed outline over the dots.
final class ActiveTrayView: UIView {
    static let width: CGFloat = 64
    static let gripHeight: CGFloat = 20
    static let chipSide: CGFloat = 28
    private static let corner: CGFloat = 14

    let brushList = JiggleList(axis: .vertical, inset: UIEdgeInsets(top: 0, left: 0, bottom: 4, right: 0))
    let colorList = JiggleList(axis: .vertical, inset: UIEdgeInsets(top: 10, left: 0, bottom: 6, right: 0))
    /// Taken by VoiceOver for the tray as a whole.
    let grip = UIView()
    /// Three dots along its foot, as slight as the grip: the sets of active
    /// brushes (see ActiveSets).
    let more = MoreButton(type: .custom)

    private let box = UIView()
    private let bar = UIView()
    private let line = UIView()
    private let hint = UIStackView()
    private let outline = CAShapeLayer()
    private var isEmpty = true
    private var lifted = false
    /// Off the sidebar, over the canvas: it casts a shadow there.
    var floats = false { didSet { showDepth() } }

    init() {
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 3)

        box.layer.cornerRadius = Self.corner
        box.layer.cornerCurve = .continuous
        // The brushes run off its left edge, as the tools do off the
        // screen's.
        box.clipsToBounds = true
        outline.fillColor = nil
        outline.strokeColor = UIColor(white: 0.5, alpha: 0.8).cgColor
        outline.lineWidth = 1.5
        outline.lineDashPattern = [5, 4]
        box.layer.addSublayer(outline)

        bar.backgroundColor = UIColor(white: 1, alpha: 0.35)
        bar.layer.cornerRadius = 2.5
        bar.isUserInteractionEnabled = false
        grip.isAccessibilityElement = true
        grip.accessibilityLabel = "Active brushes"
        grip.addSubview(bar)

        brushList.stack.alignment = .center
        brushList.stack.spacing = 4
        colorList.stack.alignment = .center
        colorList.stack.spacing = 10
        line.backgroundColor = UIColor(white: 1, alpha: 0.14)

        let arrow = UIImageView(image: UIImage(systemName: "tray.and.arrow.down",
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)))
        arrow.tintColor = UIColor(white: 0.55, alpha: 1)
        hint.addArrangedSubview(arrow)
        hint.axis = .vertical
        hint.alignment = .center
        hint.isLayoutMarginsRelativeArrangement = true
        hint.layoutMargins = UIEdgeInsets(top: 12, left: 0, bottom: 4, right: 0)
        hint.isAccessibilityElement = true
        hint.accessibilityLabel = "Active brushes, empty"
        hint.accessibilityHint = "Pull a brush to the right out of the sidebar, or a color down, to keep it here"

        more.setImage(UIImage(systemName: "ellipsis",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)), for: .normal)
        more.tintColor = UIColor(white: 0.55, alpha: 1)
        more.accessibilityLabel = "Sets of active brushes"

        let content = UIStackView(arrangedSubviews: [grip, brushList, line, colorList, hint, more])
        content.axis = .vertical
        for v in [box, bar, content] as [UIView] { v.translatesAutoresizingMaskIntoConstraints = false }
        // (Short of required, so the stack can close them up when hidden.)
        let gripTall = grip.heightAnchor.constraint(equalToConstant: Self.gripHeight)
        let lineTall = line.heightAnchor.constraint(equalToConstant: 1)
        gripTall.priority = UILayoutPriority(999)
        lineTall.priority = UILayoutPriority(999)
        addSubview(box)
        box.addSubview(content)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: box.topAnchor),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            gripTall,
            more.heightAnchor.constraint(equalToConstant: Self.gripHeight),
            bar.widthAnchor.constraint(equalToConstant: 26),
            bar.heightAnchor.constraint(equalToConstant: 5),
            bar.centerXAnchor.constraint(equalTo: grip.centerXAnchor),
            bar.centerYAnchor.constraint(equalTo: grip.centerYAnchor),
            lineTall,
        ])
        showParts(brushes: false, colors: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Which of its parts show, for what is in it.
    func showParts(brushes: Bool, colors: Bool) {
        isEmpty = !brushes && !colors
        grip.isHidden = isEmpty
        brushList.isHidden = !brushes
        line.isHidden = !(brushes && colors)
        colorList.isHidden = !colors
        hint.isHidden = !isEmpty
        outline.isHidden = !isEmpty
        box.backgroundColor = isEmpty ? UIColor.clear : BarView.fill
        showDepth()
    }

    /// Picked up, to be put somewhere else.
    func lift(_ on: Bool) {
        lifted = on
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = on ? CGAffineTransform(scaleX: 1.05, y: 1.05) : .identity
        }
        showDepth()
    }

    /// The dots, easier to hit than they look.
    final class MoreButton: UIButton {
        override func point(inside p: CGPoint, with event: UIEvent?) -> Bool {
            bounds.inset(by: UIEdgeInsets(top: -4, left: 0, bottom: 0, right: 0)).contains(p)
        }
    }

    /// Something landed in it.
    func nudge() {
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 1.06, 0.985, 1]
        a.keyTimes = [0, 0.35, 0.7, 1]
        a.duration = 0.32
        layer.add(a, forKey: "nudge")
    }

    private func showDepth() {
        layer.shadowOpacity = isEmpty ? 0 : lifted ? 0.45 : floats ? 0.28 : 0
        layer.shadowRadius = lifted ? 14 : 7
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        box.layoutIfNeeded()
        outline.path = UIBezierPath(roundedRect: box.bounds.insetBy(dx: 1, dy: 1), cornerRadius: Self.corner - 1).cgPath
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.corner).cgPath
    }

    /// A round button of a color.
    static func chip(_ rgb: [Float]) -> UIButton {
        let b = UIButton(type: .custom)
        b.backgroundColor = ColorPresets.uiColor(rgb)
        b.layer.cornerRadius = chipSide / 2
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: chipSide).isActive = true
        b.heightAnchor.constraint(equalToConstant: chipSide).isActive = true
        ring(b, on: false)
        return b
    }

    /// The chip of the color in use has a white ring.
    static func ring(_ chip: UIButton, on: Bool) {
        chip.layer.borderWidth = on ? 3 : 1
        chip.layer.borderColor = UIColor(white: 1, alpha: on ? 0.95 : 0.35).cgColor
        chip.accessibilityTraits = on ? [.button, .selected] : .button
    }

    /// A brush's picture turned a quarter, its tip up.
    static func upright(_ picture: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let size = CGSize(width: picture.size.height, height: picture.size.width)
        return UIGraphicsImageRenderer(size: size, format: format).image { c in
            c.cgContext.translateBy(x: 0, y: size.height)
            c.cgContext.rotate(by: -.pi / 2)
            picture.draw(at: .zero)
        }
    }

    /// An imported brush's stroke (see ToolArt.preview) on a slip of the
    /// paper the imported brushes lie on.
    static func onPaper(_ stroke: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        return UIGraphicsImageRenderer(size: stroke.size, format: format).image { _ in
            let slip = CGRect(x: -12, y: 2, width: stroke.size.width + 12 - 4, height: stroke.size.height - 4)
            UIColor(white: 0.96, alpha: 1).setFill()
            UIBezierPath(roundedRect: slip, cornerRadius: 6).fill()
            stroke.draw(at: .zero)
        }
    }
}

/// The tray's place in the sidebar. Under the tray it shows nothing; with
/// the tray over the canvas it is a slim dashed box, tapped to bring the
/// tray back; and it opens to the tray's size as the tray is dragged near.
final class ActiveDock: UIControl {
    static let awayHeight: CGFloat = 34
    enum Look { case taken, away, open }
    var look = Look.taken { didSet { if look != oldValue { show() } } }

    private let outline = CAShapeLayer()
    private let icon = UIImageView(image: UIImage(systemName: "tray.and.arrow.down",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)))

    init() {
        super.init(frame: .zero)
        outline.lineWidth = 1.5
        outline.lineDashPattern = [5, 4]
        layer.addSublayer(outline)
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        accessibilityLabel = "Dock active brushes"
        accessibilityHint = "Puts the tray of active brushes back in the sidebar"
        accessibilityTraits = .button
        show()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func show() {
        isEnabled = look == .away
        isAccessibilityElement = look == .away
        outline.isHidden = look == .taken
        let color = look == .open ? UIColor.systemBlue : UIColor(white: 0.5, alpha: 0.8)
        outline.strokeColor = color.cgColor
        outline.fillColor = look == .open ? UIColor.systemBlue.withAlphaComponent(0.14).cgColor : nil
        icon.tintColor = color
        icon.isHidden = look == .taken
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        outline.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 12).cgPath
    }
}

import UIKit

// Sets of active brushes: what is in the tray (ActiveTray.swift), kept to be
// put back later. One set is in the tray at a time. A set that was saved
// goes on being saved while it is in the tray: its brushes keep up with
// their settings, and what is added or taken out is added to or taken out
// of the set. (Emptied altogether, the tray lets go of the set, which stays
// as it was.) The jar in the sidebar opens the list of them.

/// A saved set: its brushes and colors, as they were when it was last in
/// the tray.
struct SavedActiveSet: Codable, Equatable {
    var id = UUID()
    var brushes: [ActiveBrush]
    /// sRGB 0...1, r g b.
    var colors: [[Float]]

    private static let file = "ActiveBrushSets.json"

    static func load() -> [SavedActiveSet] {
        guard let url = ToolPreset.settingsFile(file), let data = try? Data(contentsOf: url),
              let sets = try? JSONDecoder().decode([SavedActiveSet].self, from: data) else { return [] }
        return sets
    }

    static func save(_ sets: [SavedActiveSet]) {
        guard let url = ToolPreset.settingsFile(file), let data = try? JSONEncoder().encode(sets) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// The button's picture, a glass jar with its lid on (drawn here, as
    /// the system's symbols have none).
    static let jar: UIImage = {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 22)).image { _ in
            let jar = UIBezierPath(roundedRect: CGRect(x: 4.4, y: 1.4, width: 11.2, height: 3.4), cornerRadius: 1.2)
            // Its neck, shoulders and sides.
            jar.move(to: CGPoint(x: 5.8, y: 4.8))
            jar.addLine(to: CGPoint(x: 5.8, y: 6))
            jar.addCurve(to: CGPoint(x: 3.2, y: 10), controlPoint1: CGPoint(x: 5.8, y: 7.4), controlPoint2: CGPoint(x: 3.2, y: 7.8))
            jar.addLine(to: CGPoint(x: 3.2, y: 17.4))
            jar.addCurve(to: CGPoint(x: 6.2, y: 20.4), controlPoint1: CGPoint(x: 3.2, y: 19), controlPoint2: CGPoint(x: 4.6, y: 20.4))
            jar.addLine(to: CGPoint(x: 13.8, y: 20.4))
            jar.addCurve(to: CGPoint(x: 16.8, y: 17.4), controlPoint1: CGPoint(x: 15.4, y: 20.4), controlPoint2: CGPoint(x: 16.8, y: 19))
            jar.addLine(to: CGPoint(x: 16.8, y: 10))
            jar.addCurve(to: CGPoint(x: 14.2, y: 6), controlPoint1: CGPoint(x: 16.8, y: 7.8), controlPoint2: CGPoint(x: 14.2, y: 7.4))
            jar.addLine(to: CGPoint(x: 14.2, y: 4.8))
            // The light on the glass.
            jar.move(to: CGPoint(x: 6.4, y: 11.2))
            jar.addLine(to: CGPoint(x: 6.4, y: 15))
            jar.lineWidth = 1.5
            jar.lineCapStyle = .round
            jar.lineJoinStyle = .round
            UIColor.black.setStroke()
            jar.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()
}

/// The list the jar opens: the set in the tray at the top, with a button
/// that saves it, and under it the other saved sets, each with a circle to
/// check to put it in the tray. The sets have no names: each is its
/// brushes, standing in a row with their tips up. Swipe one to delete it.
final class ActiveSetsViewController: UITableViewController {
    /// A set as the list shows it.
    struct Row {
        var id: UUID?
        /// The brushes' pictures, tips up.
        var brushes: [UIImage]
        var colors: [[Float]]
        /// What VoiceOver says for them.
        var label: String

        var isEmpty: Bool { brushes.isEmpty && colors.isEmpty }
    }

    struct Shown {
        var tray: Row
        /// The tray's set is among the saved ones.
        var isSaved: Bool
        var others: [Row]
    }

    /// What there is to show now.
    private let look: () -> Shown
    var onSave: (() -> Void)?
    /// An empty tray, for a new set.
    var onNew: (() -> Void)?
    var onActivate: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private var shown: Shown
    private static let width: CGFloat = 380
    private static let rowHeight: CGFloat = 84

    init(look: @escaping () -> Shown) {
        self.look = look
        shown = look()
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Active Brushes"
        tableView.rowHeight = Self.rowHeight
        let new = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.newTapped() })
        new.accessibilityLabel = "New set"
        navigationItem.rightBarButtonItem = new
        showState()
    }

    private func showState() {
        navigationItem.rightBarButtonItem?.isEnabled = !shown.tray.isEmpty
        let height = 200 + CGFloat(1 + shown.others.count) * Self.rowHeight
        let size = CGSize(width: Self.width, height: min(height, 600))
        preferredContentSize = size
        navigationController?.preferredContentSize = size
    }

    /// Lays both parts of the list out again.
    private func refresh() {
        shown = look()
        showState()
        tableView.reloadSections(IndexSet(integersIn: 0...1), with: .fade)
    }

    // MARK: What its buttons do

    private func newTapped() {
        beforeLeavingTray { [weak self] in
            self?.onNew?()
            self?.refresh()
        }
    }

    private func activate(_ id: UUID) {
        beforeLeavingTray { [weak self] in
            guard let self = self else { return }
            // Its circle shows checked for a moment before it goes up.
            if let i = self.shown.others.firstIndex(where: { $0.id == id }),
               let cell = self.tableView.cellForRow(at: IndexPath(row: i, section: 1)) as? ActiveSetCell {
                cell.check.isSelected = true
            }
            self.view.isUserInteractionEnabled = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.view.isUserInteractionEnabled = true
                self?.onActivate?(id)
                self?.refresh()
            }
        }
    }

    /// A set that was never saved is lost when another takes its place, so
    /// this asks first.
    private func beforeLeavingTray(_ go: @escaping () -> Void) {
        guard !shown.isSaved, !shown.tray.isEmpty else { return go() }
        let alert = UIAlertController(title: "Save the Brushes in the Tray?",
                                      message: "They are not saved, and will be taken out of the tray.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            self?.onSave?()
            self?.refresh()
            go()
        })
        alert.addAction(UIAlertAction(title: "Don't Save", style: .destructive) { _ in go() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: The list

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : shown.others.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "In the tray" : "Saved"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        return shown.others.isEmpty ? "Other sets you save are kept here." : "Check a set to put it in the tray. Swipe it left to delete it."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            return ActiveSetCell(tray: shown.tray, isSaved: shown.isSaved) { [weak self] in
                self?.onSave?()
                self?.refresh()
            }
        }
        let row = shown.others[indexPath.row]
        return ActiveSetCell(saved: row) { [weak self] in
            if let id = row.id { self?.activate(id) }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard indexPath.section == 1, let id = shown.others[indexPath.row].id else { return }
        activate(id)
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1, let id = shown.others[indexPath.row].id else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            guard let self = self else { return done(false) }
            self.onDelete?(id)
            self.shown = self.look()
            self.showState()
            done(true)
            self.tableView.reloadSections(IndexSet(integer: 1), with: .automatic)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}

/// A row of that list: a set's brushes, with the button that saves it or
/// the circle that puts it in the tray.
private final class ActiveSetCell: UITableViewCell {
    let check = UIButton(type: .custom)

    /// The set in the tray.
    init(tray row: ActiveSetsViewController.Row, isSaved: Bool, onSave: @escaping () -> Void) {
        super.init(style: .default, reuseIdentifier: nil)
        var config = UIButton.Configuration.tinted()
        config.title = isSaved ? "Saved" : "Save"
        config.image = isSaved ? UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)) : nil
        config.imagePadding = 4
        config.buttonSize = .small
        config.cornerStyle = .capsule
        let save = UIButton(type: .system)
        save.configuration = config
        save.isEnabled = !isSaved && !row.isEmpty
        save.setContentCompressionResistancePriority(.required, for: .horizontal)
        save.setContentHuggingPriority(.required, for: .horizontal)
        save.addAction(UIAction { _ in onSave() }, for: .touchUpInside)
        if row.isEmpty {
            let words = UILabel()
            words.text = "Empty. Pull brushes out of the sidebar to the right to fill it."
            words.font = .systemFont(ofSize: 13)
            words.textColor = .secondaryLabel
            words.numberOfLines = 0
            fill(words, leading: nil, trailing: save)
        } else {
            fill(StandingBrushes(row), leading: nil, trailing: save)
        }
    }

    /// A saved set, not in the tray.
    init(saved row: ActiveSetsViewController.Row, onCheck: @escaping () -> Void) {
        super.init(style: .default, reuseIdentifier: nil)
        let size = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        check.setImage(UIImage(systemName: "circle", withConfiguration: size), for: .normal)
        check.setImage(UIImage(systemName: "checkmark.circle.fill", withConfiguration: size), for: .selected)
        check.tintColor = .systemBlue
        check.accessibilityLabel = "Put in the tray"
        check.accessibilityValue = row.label
        check.widthAnchor.constraint(equalToConstant: 44).isActive = true
        check.addAction(UIAction { _ in onCheck() }, for: .touchUpInside)
        fill(StandingBrushes(row), leading: check, trailing: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `middle` from the top of the row to its foot (the brushes' handles
    /// run off it), between the two.
    private func fill(_ middle: UIView, leading: UIView?, trailing: UIView?) {
        selectionStyle = .none
        contentView.clipsToBounds = true
        for v in [middle, leading, trailing].compactMap({ $0 }) {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        var fixed = [
            middle.topAnchor.constraint(equalTo: contentView.topAnchor),
            middle.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ]
        if let leading {
            fixed += [
                leading.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
                leading.topAnchor.constraint(equalTo: contentView.topAnchor),
                leading.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                middle.leadingAnchor.constraint(equalTo: leading.trailingAnchor, constant: 4),
            ]
        } else {
            fixed.append(middle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16))
        }
        if let trailing {
            fixed += [
                trailing.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
                trailing.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                middle.trailingAnchor.constraint(equalTo: trailing.leadingAnchor, constant: -10),
            ]
        } else {
            fixed.append(middle.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14))
        }
        NSLayoutConstraint.activate(fixed)
    }
}

/// A set's brushes side by side, tips up, their handles running off its
/// foot; then its colors, in columns of three. All of them always fit: the
/// more there are, the smaller the brushes.
private final class StandingBrushes: UIView {
    private let brushes: [UIImageView]
    private let dots: [UIView]
    private static let dot: CGFloat = 14
    private static let gap: CGFloat = 6

    init(_ row: ActiveSetsViewController.Row) {
        brushes = row.brushes.map { UIImageView(image: $0) }
        dots = row.colors.map { rgb in
            let d = UIView()
            d.backgroundColor = ColorPresets.uiColor(rgb)
            d.layer.cornerRadius = Self.dot / 2
            d.layer.borderWidth = 0.5
            d.layer.borderColor = UIColor.systemGray.cgColor
            return d
        }
        super.init(frame: .zero)
        clipsToBounds = true
        for v in brushes { addSubview(v) }
        for v in dots { addSubview(v) }
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = row.label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let columns = CGFloat((dots.count + 2) / 3)
        let forDots = columns > 0 ? columns * (Self.dot + 5) + 8 : 0
        let wide = brushes.reduce(CGFloat(0)) { $0 + ($1.image?.size.width ?? 0) }
        let room = bounds.width - forDots - CGFloat(max(brushes.count - 1, 0)) * Self.gap
        let scale = wide > 0 ? min(0.8, max(room, 1) / wide) : 1
        var x: CGFloat = 0
        for v in brushes {
            let size = v.image?.size ?? .zero
            v.frame = CGRect(x: x, y: bounds.height - size.height * scale, width: size.width * scale, height: size.height * scale)
            x += size.width * scale + Self.gap
        }
        if !brushes.isEmpty { x += 8 }
        let step = Self.dot + 5
        for (i, v) in dots.enumerated() {
            let inColumn = min(dots.count - i / 3 * 3, 3)
            let top = (bounds.height - CGFloat(inColumn) * step + 5) / 2
            v.frame = CGRect(x: x + CGFloat(i / 3) * step, y: top + CGFloat(i % 3) * step, width: Self.dot, height: Self.dot)
        }
    }
}

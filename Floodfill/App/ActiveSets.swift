import UIKit

// Sets of active brushes: what is in the tray (ActiveTray.swift), kept to be
// put back later. One set is in the tray at a time. A set that was saved
// goes on being saved while it is in the tray: its brushes keep up with
// their settings, and what is added or taken out is added to or taken out
// of the set. (Emptied altogether, the tray lets go of the set, which stays
// as it was.) The dots at the tray's foot open the list
// of them.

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
}

/// The list of them: the set in the tray at the top, with Save, and under
/// it the other saved sets, each with Use, which puts it in the tray. The
/// sets have no names: each is its brushes, standing in a row with their
/// tips up. Swipe a saved one to delete it.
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
    var onUse: ((UUID) -> Void)?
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
        tableView.allowsSelection = false
        let new = UIBarButtonItem(primaryAction: UIAction(title: "New") { [weak self] _ in self?.newTapped() })
        new.accessibilityLabel = "New set"
        navigationItem.rightBarButtonItem = new
        showState()
    }

    private func showState() {
        navigationItem.rightBarButtonItem?.isEnabled = !shown.tray.isEmpty
        let height = (shown.others.isEmpty ? 120 : 175) + CGFloat(1 + shown.others.count) * Self.rowHeight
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

    /// The list closes, and the tray shows what became of it.
    private func newTapped() {
        beforeLeavingTray { [weak self] in
            self?.onNew?()
            self?.dismiss(animated: true)
        }
    }

    private func use(_ id: UUID) {
        beforeLeavingTray { [weak self] in
            self?.onUse?(id)
            self?.dismiss(animated: true)
        }
    }

    /// A set that was never saved is lost when another takes its place, so
    /// this asks first.
    private func beforeLeavingTray(_ go: @escaping () -> Void) {
        guard !shown.isSaved, !shown.tray.isEmpty else { return go() }
        let alert = UIAlertController(title: "Save the Current Brushes?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            self?.onSave?()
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
        section == 0 ? "Current" : shown.others.isEmpty ? nil : "Saved"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            return ActiveSetCell(shown.tray, button: shown.isSaved ? "Saved" : "Save", isEnabled: !shown.isSaved) { [weak self] in
                self?.onSave?()
                self?.refresh()
            }
        }
        let row = shown.others[indexPath.row]
        return ActiveSetCell(row, button: "Use", isEnabled: true) { [weak self] in
            if let id = row.id { self?.use(id) }
        }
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

/// A row of that list: a set's brushes, and its button.
private final class ActiveSetCell: UITableViewCell {
    init(_ row: ActiveSetsViewController.Row, button title: String, isEnabled: Bool, onTap: @escaping () -> Void) {
        super.init(style: .default, reuseIdentifier: nil)
        // Solid, blue or (nothing to do) grey: a disabled button's own look
        // is see-through.
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = isEnabled ? .systemBlue : .systemGray4
        config.baseForegroundColor = isEnabled ? .white : .secondaryLabel
        config.title = title
        config.buttonSize = .small
        config.cornerStyle = .capsule
        let button = UIButton(type: .system)
        button.configuration = config
        button.isUserInteractionEnabled = isEnabled
        if !isEnabled { button.accessibilityTraits.insert(.notEnabled) }
        button.isHidden = row.isEmpty
        button.accessibilityValue = row.label
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)

        let middle: UIView
        if row.isEmpty {
            let words = UILabel()
            words.text = "Empty"
            words.font = .systemFont(ofSize: 15)
            words.textColor = .tertiaryLabel
            middle = words
        } else {
            middle = StandingBrushes(row)
        }
        // The brushes from the top of the row to its foot: their handles
        // run off it.
        contentView.clipsToBounds = true
        for v in [middle, button] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            middle.topAnchor.constraint(equalTo: contentView.topAnchor),
            middle.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            middle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            middle.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -10),
            button.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            button.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            // The same for each, so the brushes have the same room.
            button.widthAnchor.constraint(equalToConstant: 68),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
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

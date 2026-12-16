// ColorGroupsPanel.swift
//
// The colour groups dropdown (from the top bar): each group a section,
// its name with an eye and a menu at the left and its colour dot at the
// right (tap the dot for the colour picker), its layers under it, top
// first. Tap a layer to open it; drag one to move it, within its group
// or into another; swipe or hold one to rename or delete it. Under the
// groups: New Color Group (at most five) and the canvas colour.

import UIKit

/// What the panel asks the canvas to do.
enum GroupAction {
    case open(UUID)
    /// A new layer at the top of a group.
    case newLayer(group: UUID)
    /// A new pattern layer (PatternRepeat) at the top of a group.
    case newPatternLayer(group: UUID)
    /// A new group (with a layer) at the top of the list.
    case newGroup
    case rename(UUID, String)
    case toggleHidden(UUID)
    /// A group's colour (sRGB 0...1); `final` once the picker closes.
    case setColor(UUID, [Float], final: Bool)
    case setCanvasColor([Float])
    /// A layer to a place in a group.
    case move(UUID, LayerSlot)
    /// A group up or down the list.
    case shiftGroup(UUID, up: Bool)
    case delete(UUID)
    /// A layer drawn onto the drawing layer under it, then gone.
    case mergeDown(UUID)
}

final class ColorGroupsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate,
    UITableViewDragDelegate, UITableViewDropDelegate {

    var onAction: ((GroupAction) -> Void)?
    /// A layer's picture, small (on white).
    var thumbnail: ((UUID, @escaping (UIImage?) -> Void) -> Void)?

    private let stack: () -> LayerStack?
    private let current: () -> UUID?
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let newGroupButton = UIButton(configuration: .gray())
    private let canvasDot = ColorDot()
    private var thumbs: [UUID: UIImage] = [:]
    private var asked: Set<UUID> = []
    /// The groups as shown, top first.
    private var groups: [LayerNode] = []

    init(stack: @escaping () -> LayerStack?, current: @escaping () -> UUID?) {
        self.stack = stack
        self.current = current
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = BarView.fill.withAlphaComponent(1)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.dragDelegate = self
        table.dropDelegate = self
        table.dragInteractionEnabled = true
        table.register(GroupLayerCell.self, forCellReuseIdentifier: "layer")
        table.rowHeight = 52
        table.sectionHeaderHeight = 44
        table.translatesAutoresizingMaskIntoConstraints = false

        var c = UIButton.Configuration.gray()
        c.title = "New Colour Group"
        c.image = UIImage(systemName: "plus")
        c.imagePadding = 6
        newGroupButton.configuration = c
        newGroupButton.addAction(UIAction { [weak self] _ in self?.onAction?(.newGroup) }, for: .touchUpInside)

        let canvasLabel = UILabel()
        canvasLabel.text = "Canvas"
        canvasLabel.font = .systemFont(ofSize: 15, weight: .medium)
        canvasDot.accessibilityLabel = "Canvas colour"
        canvasDot.addAction(UIAction { [weak self] _ in self?.pickCanvasColor() }, for: .touchUpInside)
        let canvasRow = UIStackView(arrangedSubviews: [canvasLabel, UIView(), canvasDot])
        canvasRow.alignment = .center
        canvasRow.isLayoutMarginsRelativeArrangement = true
        canvasRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 14)
        canvasRow.backgroundColor = UIColor(white: 1, alpha: 0.06)
        canvasRow.layer.cornerRadius = 10

        let foot = UIStackView(arrangedSubviews: [newGroupButton, canvasRow])
        foot.axis = .vertical
        foot.spacing = 10
        foot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        view.addSubview(foot)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            foot.topAnchor.constraint(equalTo: table.bottomAnchor, constant: 6),
            foot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            foot.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            foot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            canvasDot.widthAnchor.constraint(equalToConstant: 30),
            canvasDot.heightAnchor.constraint(equalToConstant: 30),
        ])
        reload()
    }

    /// The list again, as the project now is.
    func reload() {
        guard isViewLoaded else { return }
        let s = stack()
        groups = s?.rows ?? []
        let count = s?.groups.count ?? 0
        newGroupButton.isEnabled = count < ColorGroups.limit
        var c = newGroupButton.configuration
        c?.subtitle = count < ColorGroups.limit ? nil : "\(ColorGroups.limit) of \(ColorGroups.limit): the most a project has"
        newGroupButton.configuration = c
        canvasDot.color = s?.paper ?? SIMD3<Float>(1, 1, 1)
        table.reloadData()
    }

    /// Layers' pictures changed: their thumbnails are read again.
    func forgetThumbnails() {
        thumbs.removeAll()
        asked.removeAll()
        if isViewLoaded { table.reloadData() }
    }

    private func layers(_ section: Int) -> [LayerNode] {
        guard section < groups.count else { return [] }
        let g = groups[section]
        guard g.isFolder else { return [g] }
        // Folders inside a group (from a Photoshop file) are listed flat.
        var out: [LayerNode] = []
        func walk(_ rows: [LayerNode]) { for r in rows { if r.isFolder { walk(r.children) } else { out.append(r) } } }
        walk(g.children)
        return out
    }

    // MARK: Table

    func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { layers(section).count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "layer", for: indexPath) as! GroupLayerCell
        let l = layers(indexPath.section)[indexPath.row]
        let id = l.id
        cell.show(name: l.name, hidden: l.hidden, open: id == current(), picture: thumbs[id])
        cell.onEye = { [weak self] in self?.onAction?(.toggleHidden(id)) }
        if thumbs[id] == nil, !asked.contains(id) {
            asked.insert(id)
            thumbnail?(id) { [weak self] image in
                guard let self = self, let image = image else { return }
                self.thumbs[id] = image
                if let path = self.indexPath(of: id), let c = self.table.cellForRow(at: path) as? GroupLayerCell {
                    c.picture = image
                }
            }
        }
        return cell
    }

    private func indexPath(of id: UUID) -> IndexPath? {
        for s in 0..<groups.count {
            if let r = layers(s).firstIndex(where: { $0.id == id }) { return IndexPath(row: r, section: s) }
        }
        return nil
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section < groups.count else { return nil }
        let g = groups[section]
        let id = g.id
        let header = GroupHeaderView()
        header.show(hidden: g.hidden, color: LayerStack.color(of: g.isFolder ? g : nil))
        header.onEye = { [weak self] in self?.onAction?(.toggleHidden(id)) }
        header.onColor = { [weak self, weak header] in
            guard let self = self, let header = header else { return }
            self.pickColor(of: id, from: header.dot)
        }
        let last = groups.count - 1
        header.menu.menu = UIMenu(children: [
            UIAction(title: "New Layer", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.onAction?(.newLayer(group: id))
            },
            UIAction(title: "New Pattern Layer", image: UIImage(systemName: "square.grid.3x3")) { [weak self] _ in
                self?.onAction?(.newPatternLayer(group: id))
            },
            UIAction(title: "Move Up", image: UIImage(systemName: "arrow.up"),
                     attributes: section == 0 ? .disabled : []) { [weak self] _ in
                self?.onAction?(.shiftGroup(id, up: true))
            },
            UIAction(title: "Move Down", image: UIImage(systemName: "arrow.down"),
                     attributes: section == last ? .disabled : []) { [weak self] _ in
                self?.onAction?(.shiftGroup(id, up: false))
            },
            UIAction(title: "Delete Group", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmDelete(id, "Delete this colour group and its layers?")
            },
        ])
        return header
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let l = layers(indexPath.section)[indexPath.row]
        onAction?(.open(l.id))
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let l = layers(indexPath.section)[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.onAction?(.delete(l.id))
            done(true)
        }
        let rename = UIContextualAction(style: .normal, title: "Rename") { [weak self] _, _, done in
            self?.rename(l.id, l.name)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        let l = layers(indexPath.section)[indexPath.row]
        let mergeable = stack()?.mergeTarget(of: l.id) != nil
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Rename…", image: UIImage(systemName: "pencil")) { _ in self?.rename(l.id, l.name) },
                UIAction(title: "Merge Down", image: UIImage(systemName: "arrow.down.to.line"),
                         attributes: mergeable ? [] : .disabled) { _ in self?.confirmMerge(l.id, l.name) },
                UIAction(title: "Delete Layer", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.onAction?(.delete(l.id))
                },
            ])
        }
    }

    // MARK: Moving layers

    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession,
                   at indexPath: IndexPath) -> [UIDragItem] {
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = layers(indexPath.section)[indexPath.row].id
        return [item]
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession,
                   withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard session.localDragSession != nil else { return UITableViewDropProposal(operation: .forbidden) }
        return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {}

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    func tableView(_ tableView: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
        let id = layers(from.section)[from.row].id
        guard to.section < groups.count, groups[to.section].isFolder else { reload(); return }
        // Index among the group's own rows (the list is the group's layers).
        var target = to.row
        if from.section == to.section && from.row < to.row { target += 1 }
        onAction?(.move(id, LayerSlot(folder: groups[to.section].id, index: target)))
    }

    // MARK: Colours, names

    private func pickColor(of group: UUID, from source: UIView) {
        guard let g = stack()?.node(group) else { return }
        let start = LayerStack.color(of: g)
        let picker = GroupColorViewController(color: UIColor(red: CGFloat(start.x), green: CGFloat(start.y),
                                                             blue: CGFloat(start.z), alpha: 1),
                                              title: "Group Colour")
        picker.onChange = { [weak self] rgb in self?.onAction?(.setColor(group, rgb, final: false)) }
        picker.onDone = { [weak self] rgb in self?.onAction?(.setColor(group, rgb, final: true)) }
        presentPicker(picker, from: source)
    }

    private func pickCanvasColor() {
        let c = stack()?.paper ?? SIMD3<Float>(1, 1, 1)
        let picker = GroupColorViewController(color: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z),
                                                             alpha: 1), title: "Canvas")
        picker.onChange = { [weak self] rgb in
            self?.onAction?(.setCanvasColor(rgb))
            self?.canvasDot.color = SIMD3<Float>(rgb[0], rgb[1], rgb[2])
        }
        picker.onDone = { [weak self] rgb in self?.onAction?(.setCanvasColor(rgb)) }
        presentPicker(picker, from: canvasDot)
    }

    private func presentPicker(_ picker: GroupColorViewController, from source: UIView) {
        guard presentedViewController == nil else { return }
        picker.modalPresentationStyle = .popover
        if let pop = picker.popoverPresentationController {
            pop.sourceView = source
            pop.sourceRect = source.bounds
            pop.permittedArrowDirections = [.left, .right, .up]
            pop.backgroundColor = BarView.fill
        }
        present(picker, animated: true)
    }

    private func rename(_ id: UUID, _ name: String) {
        let alert = UIAlertController(title: "Rename", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = name
            f.clearButtonMode = .whileEditing
            f.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !text.isEmpty else { return }
            self?.onAction?(.rename(id, text))
        })
        present(alert, animated: true)
    }

    private func confirmMerge(_ id: UUID, _ name: String) {
        let alert = UIAlertController(title: "Merge “\(name)” Down?",
                                      message: "It is drawn onto the layer below at the canvas's resolution, and removed.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Merge", style: .default) { [weak self] _ in
            self?.onAction?(.mergeDown(id))
        })
        present(alert, animated: true)
    }

    private func confirmDelete(_ id: UUID, _ question: String) {
        let alert = UIAlertController(title: question, message: "This can't be undone.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.onAction?(.delete(id))
        })
        present(alert, animated: true)
    }
}

/// A round colour swatch that is a button.
final class ColorDot: UIControl {
    var color = SIMD3<Float>(0, 0, 0) {
        didSet { dot.backgroundColor = UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z),
                                               alpha: 1) }
    }
    private let dot = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dot.isUserInteractionEnabled = false
        dot.layer.borderWidth = 2
        dot.layer.borderColor = UIColor(white: 0.85, alpha: 1).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)
        NSLayoutConstraint.activate([
            dot.centerXAnchor.constraint(equalTo: centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalTo: widthAnchor, constant: -4),
            dot.heightAnchor.constraint(equalTo: dot.widthAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        color = SIMD3<Float>(0, 0, 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        dot.layer.cornerRadius = dot.bounds.width / 2
    }

    override var isHighlighted: Bool { didSet { dot.alpha = isHighlighted ? 0.6 : 1 } }
}

/// A group's heading: eye, its colour, menu. Its name (Colour 1, ...)
/// is kept for Photoshop files, not shown: the colour says which it is.
private final class GroupHeaderView: UIView {
    var onEye: (() -> Void)?
    var onColor: (() -> Void)?
    let dot = ColorDot()
    let menu = UIButton(type: .system)
    private let eye = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        eye.addAction(UIAction { [weak self] _ in self?.onEye?() }, for: .touchUpInside)
        dot.addAction(UIAction { [weak self] _ in self?.onColor?() }, for: .touchUpInside)
        dot.accessibilityLabel = "Group colour"
        menu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menu.showsMenuAsPrimaryAction = true
        menu.accessibilityLabel = "Group"
        let row = UIStackView(arrangedSubviews: [eye, dot, menu, UIView()])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            dot.widthAnchor.constraint(equalToConstant: 30),
            dot.heightAnchor.constraint(equalToConstant: 30),
            eye.widthAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(hidden: Bool, color: SIMD3<Float>) {
        dot.alpha = hidden ? 0.45 : 1
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye"), for: .normal)
        eye.accessibilityLabel = hidden ? "Show group" : "Hide group"
        dot.color = color
    }
}

/// A layer: its picture, its name, its eye; the open one marked.
private final class GroupLayerCell: UITableViewCell {
    var onEye: (() -> Void)?
    var picture: UIImage? { didSet { thumb.image = picture } }
    private let thumb = UIImageView()
    private let label = UILabel()
    private let eye = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = UIColor(white: 1, alpha: 0.06)
        thumb.contentMode = .scaleAspectFit
        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = 4
        thumb.clipsToBounds = true
        label.font = .systemFont(ofSize: 15)
        eye.addAction(UIAction { [weak self] _ in self?.onEye?() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [thumb, label, UIView(), eye])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 40),
            thumb.heightAnchor.constraint(equalToConstant: 40),
            eye.widthAnchor.constraint(equalToConstant: 32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(name: String, hidden: Bool, open: Bool, picture: UIImage?) {
        label.text = name
        label.font = .systemFont(ofSize: 15, weight: open ? .semibold : .regular)
        label.alpha = hidden ? 0.45 : 1
        thumb.image = picture
        thumb.alpha = hidden ? 0.45 : 1
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye"), for: .normal)
        eye.accessibilityLabel = hidden ? "Show layer" : "Hide layer"
        backgroundColor = open ? UIColor.tintColor.withAlphaComponent(0.35) : UIColor(white: 1, alpha: 0.06)
        accessibilityTraits = open ? [.button, .selected] : .button
    }
}

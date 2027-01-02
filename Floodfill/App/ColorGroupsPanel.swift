// ColorGroupsPanel.swift
//
// The color groups dropdown (from the top bar): each group a section,
// a rule between them. A group's heading has a drag handle (in line with
// its layers' pictures) and an eye at the left, and a + menu (New Layer,
// New Pattern Layer) and its color dot at the right, in line with the
// canvas's dot (tap a dot for the color picker); hold the heading to
// duplicate or delete the group. Its layers are under it, top first. Tap
// a layer to open it; drag one to move it, within its group or into
// another; swipe or hold one to rename or delete it. Hold one for Make
// Clipping Layer:
// the layers clipped to it are indented over it (its name underlined);
// drag a layer onto it, or pull one right at the top of its clipped
// layers, to clip it, and pull one left to release it. Under the groups:
// the canvas color and New Color Group (at most five).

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
    /// A copy of a group and its layers, just above it.
    case duplicateGroup(UUID)
    case rename(UUID, String)
    case toggleHidden(UUID)
    /// A layer's levels, curve or threshold, to be set in the tray.
    case adjust(UUID, ToneKind)
    /// All of a layer's levels, curve and threshold taken off it.
    case clearTone(UUID)
    /// A group's color (sRGB 0...1); `final` once the picker closes.
    case setColor(UUID, [Float], final: Bool)
    /// The planning layer's opacity, 0...1.
    case setOpacity(UUID, Float)
    case setCanvasColor([Float])
    /// A layer to a place in a group, or a group to a place in the list.
    case move(UUID, LayerSlot)
    /// A layer to a place in a group, clipped there to the clipping layer
    /// under it or not.
    case moveLayer(UUID, LayerSlot, clipped: Bool)
    /// Make Clipping Layer (true) or Release Clipping Layer.
    case setClipping(UUID, Bool)
    /// Clip to Layer Below (true) or Release from Clipping Layer.
    case setClipped(UUID, Bool)
    case delete(UUID)
    /// A layer drawn onto the drawing layer under it, then gone.
    case mergeDown(UUID)
}

/// Whose color a picker sets.
enum ColorTarget: Equatable {
    case group(UUID)
    case canvas
}

final class ColorGroupsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate,
    UITableViewDragDelegate, UITableViewDropDelegate {

    var onAction: ((GroupAction) -> Void)?
    /// A color picker's eyedropper: the canvas is picked from for a group
    /// or the canvas, the panel and the picker staying open.
    var onEyedropper: ((ColorTarget, GroupColorViewController) -> Void)?
    /// A layer's picture, small (on white).
    var thumbnail: ((UUID, @escaping (UIImage?) -> Void) -> Void)?

    /// What the top bar calls each group (its chip's layer name), for
    /// Move to Group.
    var groupTitle: ((UUID) -> String)?

    private let stack: () -> LayerStack?
    private let current: () -> UUID?
    /// The one group shown (its chip in the top bar was tapped); nil: all.
    private let onlyGroup: UUID?
    /// The group it shows (nil: all).
    var group: UUID? { onlyGroup }
    private let table = UITableView(frame: .zero, style: .grouped)
    private let newGroupButton = UIButton(configuration: .gray())
    private let canvasDot = ColorDot()
    private var thumbs: [UUID: UIImage] = [:]
    private var asked: Set<UUID> = []
    /// The groups as shown, top first.
    private var groups: [LayerNode] = []
    /// A group being dragged by its handle: its heading's picture, under
    /// the finger, and where it would go.
    private var groupDrag: (id: UUID, from: Int, ghost: UIView, grab: CGFloat, gap: Int)?
    /// Where a dragged group would go: a line between groups.
    private let dropLine = UIView()
    /// Each clipped layer's clipping layer, as the list was last read.
    private var clips: [UUID: UUID] = [:]
    /// A dragged layer: where the finger started and is now, across the
    /// list (pulled right or left to clip or release it).
    private var layerDragX: (start: CGFloat, now: CGFloat)?

    init(stack: @escaping () -> LayerStack?, current: @escaping () -> UUID?, group: UUID? = nil) {
        self.stack = stack
        self.current = current
        onlyGroup = group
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
        table.sectionHeaderHeight = PanelStyle.headerHeight
        table.sectionFooterHeight = 6
        table.sectionHeaderTopPadding = 0
        table.separatorStyle = .none
        // No grouped-style gap above the first group.
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 4))
        table.translatesAutoresizingMaskIntoConstraints = false
        dropLine.backgroundColor = .tintColor
        dropLine.layer.cornerRadius = 1
        dropLine.isHidden = true
        table.addSubview(dropLine)

        var c = UIButton.Configuration.gray()
        c.title = "New Color Group"
        c.image = UIImage(systemName: "plus")
        c.imagePadding = 6
        c.cornerStyle = .fixed
        c.background.cornerRadius = PanelStyle.radius
        newGroupButton.configuration = c
        newGroupButton.addAction(UIAction { [weak self] _ in self?.onAction?(.newGroup) }, for: .touchUpInside)

        // The canvas, under every group: a rule over it, its dot in line
        // with the groups' dots.
        let rule = PanelStyle.rule()
        let canvasLabel = UILabel()
        canvasLabel.text = "Paper"
        canvasLabel.font = .systemFont(ofSize: 15, weight: .medium)
        canvasDot.accessibilityLabel = "Paper color"
        canvasDot.addAction(UIAction { [weak self] _ in self?.pickCanvasColor() }, for: .touchUpInside)
        let canvasRow = UIStackView(arrangedSubviews: [canvasLabel, UIView(), canvasDot])
        canvasRow.alignment = .center
        canvasRow.heightAnchor.constraint(equalToConstant: PanelStyle.headerHeight).isActive = true

        // One group's panel: new groups, its color and the canvas color
        // are all in the top bar.
        newGroupButton.isHidden = onlyGroup != nil
        rule.isHidden = onlyGroup != nil
        canvasRow.isHidden = onlyGroup != nil
        let foot = UIStackView(arrangedSubviews: [rule, canvasRow, newGroupButton])
        foot.axis = .vertical
        foot.spacing = 4
        foot.setCustomSpacing(10, after: canvasRow)
        foot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        view.addSubview(foot)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            foot.topAnchor.constraint(equalTo: table.bottomAnchor),
            foot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PanelStyle.margin),
            foot.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PanelStyle.margin),
            foot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            canvasDot.widthAnchor.constraint(equalToConstant: PanelStyle.dot),
            canvasDot.heightAnchor.constraint(equalToConstant: PanelStyle.dot),
        ])
        reload()
    }

    /// The list again, as the project now is.
    func reload() {
        guard isViewLoaded else { return }
        let s = stack()
        groups = s?.rows ?? []
        if let only = onlyGroup {
            groups = groups.filter { $0.id == only }
            // Its group gone (deleted, or merged away): nothing to show.
            if groups.isEmpty, presentingViewController != nil {
                dismiss(animated: true)
                return
            }
            // As tall as its layers, up to the usual height.
            let rows = CGFloat(groups.first.map { layers(of: $0).count } ?? 0)
            let height = 4 + PanelStyle.headerHeight + rows * table.rowHeight + 6 + 16
            preferredContentSize = CGSize(width: 360, height: min(max(height, 140), 520))
        }
        clips = s?.clipBases ?? [:]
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
        return layers(of: groups[section])
    }

    private func layers(of g: LayerNode) -> [LayerNode] {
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
        cell.show(name: l.name, hidden: l.hidden, open: id == current(), picture: thumbs[id],
                  clipped: clips[id] != nil, clipping: l.clipping == true)
        cell.onEye = { [weak self] in self?.onAction?(.toggleHidden(id)) }
        cell.showTone(l.tone, adjust: { [weak self] kind in self?.onAction?(.adjust(id, kind)) },
                      clear: { [weak self] in self?.onAction?(.clearTone(id)) })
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
        header.groupID = id
        header.show(hidden: g.hidden, color: LayerStack.color(of: g.isFolder ? g : nil), ruled: section > 0)
        // Alone, a group is moved, and its color picked, by its chip in
        // the top bar.
        header.showsHandle = onlyGroup == nil
        header.showsColor = onlyGroup == nil
        header.onEye = { [weak self] in self?.onAction?(.toggleHidden(id)) }
        header.onColor = { [weak self, weak header] in
            guard let self = self, let header = header else { return }
            self.pickColor(of: id, from: header.dot)
        }
        header.onDrag = { [weak self, weak header] press in
            guard let self = self, let header = header else { return }
            self.dragGroup(id, header: header, press: press)
        }
        header.add.menu = UIMenu(children: [
            UIAction(title: "New Layer", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.onAction?(.newLayer(group: id))
            },
            UIAction(title: "New Pattern Layer", image: UIImage(systemName: "square.grid.3x3")) { [weak self] _ in
                self?.onAction?(.newPatternLayer(group: id))
            },
        ])
        header.onDuplicate = { [weak self] in self?.onAction?(.duplicateGroup(id)) }
        header.onDelete = { [weak self] in self?.confirmDelete(id, "Delete this color group and its layers?") }
        return header
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? { UIView() }

    // MARK: Moving groups

    /// A group's heading dragged by its handle: its picture follows the
    /// finger and a line shows where it would go; let go, it goes there.
    private func dragGroup(_ id: UUID, header: UIView, press: UILongPressGestureRecognizer) {
        let y = press.location(in: table).y
        switch press.state {
        case .began:
            guard groupDrag == nil, let from = groups.firstIndex(where: { $0.id == id }),
                  let ghost = header.snapshotView(afterScreenUpdates: false) else { return }
            table.isScrollEnabled = false
            ghost.frame = header.convert(header.bounds, to: table)
            ghost.backgroundColor = view.backgroundColor
            ghost.layer.cornerRadius = PanelStyle.radius
            ghost.layer.shadowColor = UIColor.black.cgColor
            ghost.layer.shadowOpacity = 0.4
            ghost.layer.shadowRadius = 8
            ghost.layer.shadowOffset = CGSize(width: 0, height: 3)
            table.addSubview(ghost)
            header.alpha = 0.35
            groupDrag = (id, from, ghost, y - ghost.center.y, from)
            moveGroupDrag(to: y)
        case .changed:
            moveGroupDrag(to: y)
        case .ended:
            guard let d = groupDrag else { return }
            endGroupDrag()
            // Its own place (just above or under itself) changes nothing.
            if d.gap != d.from && d.gap != d.from + 1 {
                onAction?(.move(d.id, LayerSlot(folder: nil, index: d.gap)))
            } else {
                header.alpha = 1
            }
        default:
            endGroupDrag()
            header.alpha = 1
        }
    }

    private func moveGroupDrag(to y: CGFloat) {
        guard var d = groupDrag, !groups.isEmpty else { return }
        d.ghost.center.y = y - d.grab
        // The gap whose groups' middles are above and under the finger.
        var gap = 0
        for s in 0..<groups.count where y > table.rect(forSection: s).midY { gap = s + 1 }
        d.gap = gap
        groupDrag = d
        let lineY = gap < groups.count ? table.rect(forSection: gap).minY : table.rect(forSection: groups.count - 1).maxY
        let inset = PanelStyle.margin
        dropLine.frame = CGRect(x: inset, y: lineY - 1, width: table.bounds.width - 2 * inset, height: 2)
        dropLine.isHidden = gap == d.from || gap == d.from + 1
        table.bringSubviewToFront(dropLine)
    }

    private func endGroupDrag() {
        groupDrag?.ghost.removeFromSuperview()
        groupDrag = nil
        dropLine.isHidden = true
        table.isScrollEnabled = true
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
        let rows = layers(indexPath.section)
        let l = rows[indexPath.row]
        let mergeable = stack()?.mergeTarget(of: l.id) != nil
        let clipping = l.clipping == true
        let clipped = clips[l.id] != nil
        // The layer under it clips, or is clipped: this one can join it.
        let under = indexPath.row + 1 < rows.count ? rows[indexPath.row + 1] : nil
        let canClip = !clipping && !clipped && under.map { $0.clipping == true || clips[$0.id] != nil } == true
        // Into another group, at its top (one group shows at a time).
        let others = (stack()?.groups ?? []).filter { g in !layers(of: g).contains { $0.id == l.id } }
            .map { (node: $0, title: groupTitle?($0.id) ?? "Group") }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var clip: [UIMenuElement] = [
                UIAction(title: clipping ? "Release Clipping Layer" : "Make Clipping Layer",
                         image: UIImage(systemName: "square.on.square")) { _ in
                    self?.onAction?(.setClipping(l.id, !clipping))
                },
            ]
            if clipped {
                clip.append(UIAction(title: "Release from Clipping Layer",
                                     image: UIImage(systemName: "arrow.uturn.up")) { _ in
                    self?.onAction?(.setClipped(l.id, false))
                })
            } else if canClip {
                clip.append(UIAction(title: "Clip to Layer Below",
                                     image: UIImage(systemName: "arrow.turn.left.down")) { _ in
                    self?.onAction?(.setClipped(l.id, true))
                })
            }
            let move = others.map { g -> UIAction in
                let c = LayerStack.color(of: g.node)
                let dot = UIImage(systemName: "circle.fill")?.withTintColor(
                    UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1),
                    renderingMode: .alwaysOriginal)
                return UIAction(title: g.title, image: dot) { _ in
                    self?.onAction?(.moveLayer(l.id, LayerSlot(folder: g.node.id, index: 0), clipped: false))
                }
            }
            var items: [UIMenuElement] = [
                UIAction(title: "Rename…", image: UIImage(systemName: "pencil")) { _ in self?.rename(l.id, l.name) },
            ]
            if !move.isEmpty {
                items.append(UIMenu(title: "Move to Group", image: UIImage(systemName: "arrow.right.circle"),
                                    children: move))
            }
            return UIMenu(children: items + [
                UIMenu(title: "", options: .displayInline, children: clip),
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
        let x = session.location(in: tableView).x
        layerDragX = (x, x)
        return [item]
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession,
                   withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        guard session.localDragSession != nil else { return UITableViewDropProposal(operation: .forbidden) }
        layerDragX?.now = session.location(in: tableView).x
        return UITableViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    /// Whether a layer let go between `above` and `below` (rows of its
    /// new group, without it) is clipped there. Over a clipping layer or
    /// a clipped one, it joins that clip; between two clipped layers it
    /// is clipped; at the top of them, pulled right it is clipped, pulled
    /// left it is not, otherwise it stays as it was. Anywhere else it is
    /// not clipped.
    private func clipsWhenDropped(_ id: UUID, above: LayerNode?, below: LayerNode?) -> Bool {
        guard let below = below, below.clipping == true || clips[below.id] != nil else { return false }
        if let above = above, clips[above.id] != nil, above.id != id { return true }
        let pull = layerDragX.map { $0.now - $0.start } ?? 0
        if pull >= GroupLayerCell.clipIndent { return true }
        if pull <= -GroupLayerCell.clipIndent { return false }
        return clips[id] != nil
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {}

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    func tableView(_ tableView: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
        let id = layers(from.section)[from.row].id
        defer { layerDragX = nil }
        guard to.section < groups.count, groups[to.section].isFolder else { reload(); return }
        // Index among the group's own rows (the list is the group's layers).
        var target = to.row
        if from.section == to.section && from.row < to.row { target += 1 }
        // Its new neighbours: the group's rows without it.
        let rest = layers(to.section).filter { $0.id != id }
        let above = to.row > 0 && to.row - 1 < rest.count ? rest[to.row - 1] : nil
        let below = to.row < rest.count ? rest[to.row] : nil
        let clipped = clipsWhenDropped(id, above: above, below: below)
        onAction?(.moveLayer(id, LayerSlot(folder: groups[to.section].id, index: target), clipped: clipped))
    }

    // MARK: Colors, names

    private func pickColor(of group: UUID, from source: UIView) {
        guard let g = stack()?.node(group) else { return }
        let start = LayerStack.color(of: g)
        let picker = GroupColorViewController(color: UIColor(red: CGFloat(start.x), green: CGFloat(start.y),
                                                             blue: CGFloat(start.z), alpha: 1),
                                              title: "Group Color")
        picker.onChange = { [weak self] rgb in self?.onAction?(.setColor(group, rgb, final: false)) }
        picker.onDone = { [weak self] rgb in self?.onAction?(.setColor(group, rgb, final: true)) }
        picker.onEyedropper = { [weak self, weak picker] in
            guard let self = self, let picker = picker else { return }
            self.onEyedropper?(.group(group), picker)
        }
        presentPicker(picker, from: source)
    }

    private func pickCanvasColor() {
        let c = stack()?.paper ?? SIMD3<Float>(1, 1, 1)
        let picker = GroupColorViewController(color: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z),
                                                             alpha: 1), title: "Paper")
        picker.onChange = { [weak self] rgb in
            self?.onAction?(.setCanvasColor(rgb))
            self?.canvasDot.color = SIMD3<Float>(rgb[0], rgb[1], rgb[2])
        }
        picker.onDone = { [weak self] rgb in self?.onAction?(.setCanvasColor(rgb)) }
        picker.onEyedropper = { [weak self, weak picker] in
            guard let self = self, let picker = picker else { return }
            self.onEyedropper?(.canvas, picker)
        }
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

/// A round color swatch that is a button.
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

/// The panel's measures, shared so its rows line up: content 16 points in
/// from each side, one corner radius (the open layer's highlight, the
/// canvas row's and buttons'), the thumbnails' radius inside it.
enum PanelStyle {
    static let margin: CGFloat = 16
    static let radius: CGFloat = 10
    /// A layer's picture sits 4 points inside its row's highlight.
    static let thumbRadius: CGFloat = 6
    static let dot: CGFloat = 30
    static let headerHeight: CGFloat = 48

    /// A hairline between groups.
    static func rule() -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor(white: 1, alpha: 0.16)
        v.heightAnchor.constraint(equalToConstant: 1 / max(UIScreen.main.scale, 1)).isActive = true
        return v
    }
}

/// A group's heading: a drag handle and an eye at the left; a + menu and
/// its color at the right. Its name (Color 1, ...) is kept for
/// Photoshop files, not shown: the color says which it is. A rule over
/// it parts it from the group above.
private final class GroupHeaderView: UIView, UIContextMenuInteractionDelegate {
    /// The group it heads.
    var groupID: UUID?
    var onEye: (() -> Void)?
    var onColor: (() -> Void)?
    /// The handle held and dragged.
    var onDrag: ((UILongPressGestureRecognizer) -> Void)?
    /// Duplicate Group and Delete Group (held heading).
    var onDuplicate: (() -> Void)?
    var onDelete: (() -> Void)?
    let dot = ColorDot()
    let add = UIButton(type: .system)
    private let eye = UIButton(type: .system)
    private let handle = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
    private let rule = PanelStyle.rule()

    override init(frame: CGRect) {
        super.init(frame: frame)
        eye.addAction(UIAction { [weak self] _ in self?.onEye?() }, for: .touchUpInside)
        dot.addAction(UIAction { [weak self] _ in self?.onColor?() }, for: .touchUpInside)
        dot.accessibilityLabel = "Group color"
        add.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17,
                                                                                               weight: .medium)),
                     for: .normal)
        add.showsMenuAsPrimaryAction = true
        add.accessibilityLabel = "New layer"
        handle.tintColor = .secondaryLabel
        handle.contentMode = .center
        handle.isUserInteractionEnabled = true
        handle.isAccessibilityElement = true
        handle.accessibilityLabel = "Move group"
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePressed(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        handle.addGestureRecognizer(press)
        let row = UIStackView(arrangedSubviews: [handle, eye, UIView(), add, dot])
        row.spacing = 6
        row.setCustomSpacing(10, after: add)
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)
        NSLayoutConstraint.activate([
            // The handle as wide as a layer's picture, so it sits over them.
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PanelStyle.margin),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PanelStyle.margin),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            handle.widthAnchor.constraint(equalToConstant: GroupLayerCell.thumbSide),
            handle.heightAnchor.constraint(equalToConstant: 40),
            eye.widthAnchor.constraint(equalToConstant: 32),
            add.widthAnchor.constraint(equalToConstant: 32),
            add.heightAnchor.constraint(equalToConstant: 32),
            dot.widthAnchor.constraint(equalToConstant: PanelStyle.dot),
            dot.heightAnchor.constraint(equalToConstant: PanelStyle.dot),
            rule.topAnchor.constraint(equalTo: topAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PanelStyle.margin),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PanelStyle.margin),
        ])
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func handlePressed(_ g: UILongPressGestureRecognizer) { onDrag?(g) }

    /// The color dot (hidden when the group is shown alone).
    var showsColor: Bool {
        get { !dot.isHidden }
        set { dot.isHidden = !newValue }
    }

    /// The drag handle (hidden when the group is shown alone).
    var showsHandle: Bool {
        get { handle.alpha > 0 }
        set { handle.alpha = newValue ? 1 : 0; handle.isUserInteractionEnabled = newValue }
    }

    func show(hidden: Bool, color: SIMD3<Float>, ruled: Bool) {
        dot.alpha = hidden ? 0.45 : 1
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye"), for: .normal)
        eye.accessibilityLabel = hidden ? "Show group" : "Hide group"
        dot.color = color
        rule.isHidden = !ruled
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        // Not from the handle (it drags) or the buttons.
        guard !handle.frame.insetBy(dx: -4, dy: -4).contains(convert(location, to: handle.superview)) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Duplicate Group", image: UIImage(systemName: "plus.square.on.square")) { _ in
                    self?.onDuplicate?()
                },
                UIAction(title: "Delete Group", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.onDelete?()
                },
            ])
        }
    }
}

/// A layer: its picture, its name, its eye (in line with the groups'
/// dots); the open one on a highlight whose corners match its picture's.
private final class GroupLayerCell: UITableViewCell {
    static let thumbSide: CGFloat = 40
    /// How far a clipped layer is indented (its mark and the gap after).
    static let clipIndent: CGFloat = 24
    var onEye: (() -> Void)?
    var picture: UIImage? { didSet { thumb.image = picture } }
    private let well = UIView()
    private let thumb = UIImageView()
    /// A clipped layer's mark: an arrow down to its clipping layer.
    private let clipMark = UIImageView(image: UIImage(systemName: "arrow.turn.left.down"))
    private let label = UILabel()
    /// The layer's levels, curve and threshold: a menu of them.
    private let contrast = UIButton(type: .system)
    private let eye = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        well.layer.cornerRadius = PanelStyle.radius
        well.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(well)
        thumb.contentMode = .scaleAspectFit
        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = PanelStyle.thumbRadius
        thumb.clipsToBounds = true
        label.font = .systemFont(ofSize: 15)
        eye.addAction(UIAction { [weak self] _ in self?.onEye?() }, for: .touchUpInside)
        clipMark.tintColor = .secondaryLabel
        clipMark.contentMode = .center
        clipMark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        clipMark.isHidden = true
        contrast.setImage(UIImage(systemName: "circle.lefthalf.filled"), for: .normal)
        contrast.accessibilityLabel = "Contrast"
        contrast.showsMenuAsPrimaryAction = true
        let row = UIStackView(arrangedSubviews: [clipMark, thumb, label, UIView(), contrast, eye])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        // The highlight 4 points round the picture (so its corners are the
        // picture's, grown by 4) and out to the eye's side.
        let pad: CGFloat = PanelStyle.radius - PanelStyle.thumbRadius
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: PanelStyle.margin),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -PanelStyle.margin),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: Self.thumbSide),
            thumb.heightAnchor.constraint(equalToConstant: Self.thumbSide),
            clipMark.widthAnchor.constraint(equalToConstant: Self.clipIndent - row.spacing),
            contrast.widthAnchor.constraint(equalToConstant: PanelStyle.dot),
            contrast.heightAnchor.constraint(equalToConstant: Self.thumbSide),
            eye.widthAnchor.constraint(equalToConstant: PanelStyle.dot),
            well.leadingAnchor.constraint(equalTo: thumb.leadingAnchor, constant: -pad),
            well.trailingAnchor.constraint(equalTo: eye.trailingAnchor, constant: pad),
            well.topAnchor.constraint(equalTo: thumb.topAnchor, constant: -pad),
            well.bottomAnchor.constraint(equalTo: thumb.bottomAnchor, constant: pad),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        if highlighted { well.backgroundColor = UIColor(white: 1, alpha: 0.12) } else { showWell() }
    }

    private var open = false

    private func showWell() {
        well.backgroundColor = open ? UIColor.tintColor.withAlphaComponent(0.35) : .clear
    }

    /// The contrast button: lit when the layer has any of these, each of
    /// those checked in its menu, with one more to take them all off.
    func showTone(_ tone: LayerTone?, adjust: @escaping (ToneKind) -> Void, clear: @escaping () -> Void) {
        contrast.tintColor = tone == nil ? .secondaryLabel : .tintColor
        contrast.accessibilityValue = tone == nil ? nil
            : ToneKind.allCases.filter { $0.isSet(in: tone) }.map(\.title).joined(separator: ", ")
        var items: [UIMenuElement] = ToneKind.allCases.map { kind in
            UIAction(title: kind.title, image: UIImage(systemName: kind.symbol),
                     state: kind.isSet(in: tone) ? .on : .off) { _ in adjust(kind) }
        }
        if tone != nil {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Remove All", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in clear() },
            ]))
        }
        contrast.menu = UIMenu(children: items)
    }

    /// `clipped`: indented, with its mark; `clipping`: its name underlined.
    func show(name: String, hidden: Bool, open: Bool, picture: UIImage?, clipped: Bool = false,
              clipping: Bool = false) {
        self.open = open
        let font = UIFont.systemFont(ofSize: 15, weight: open ? .semibold : .regular)
        label.font = font
        label.attributedText = NSAttributedString(string: name, attributes: [
            .font: font,
            .underlineStyle: clipping ? NSUnderlineStyle.single.rawValue : 0,
        ])
        clipMark.isHidden = !clipped
        accessibilityValue = clipped ? "Clipped" : clipping ? "Clipping layer" : nil
        label.alpha = hidden ? 0.45 : 1
        thumb.image = picture
        thumb.alpha = hidden ? 0.45 : 1
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye"), for: .normal)
        eye.accessibilityLabel = hidden ? "Show layer" : "Hide layer"
        showWell()
        accessibilityTraits = open ? [.button, .selected] : .button
    }
}

// MARK: - The top bar's color groups

/// The color groups, left to right (top of the list first) across the top
/// bar, then the canvas, then +. Each group's chip has its color as a
/// swatch filling its left end (tapped: the color picker; held: a field of
/// colors, to slide down into) and the name of its layer at hand (tapped:
/// its layers; held: a menu, Duplicate and Delete, or it is dragged to
/// another place among them). The canvas chip, tapped or held, picks the
/// canvas color. + makes a new group.
final class GroupChipBar: UIView, UIEditMenuInteractionDelegate {
    struct Chip: Equatable {
        var id: UUID
        var color: UIColor
        var title: String
        /// The open layer's group.
        var open: Bool
        /// The layer's kind, as a symbol beside its name (nil: none).
        var icon: String? = nil
    }

    /// A group's name tapped: its chip, to point a popover at (the open
    /// group's opens its list; another group's opens the layer it shows).
    var onTap: ((UUID, UIView) -> Void)?
    /// A swatch tapped: the group's (nil: the canvas's), and the swatch.
    var onColor: ((UUID?, UIView) -> Void)?
    /// A swatch held (or anywhere on the canvas's chip), for as long as the
    /// touch lasts: the group's (nil: the canvas's), the swatch, the hold.
    var onHoldColor: ((UUID?, UIView, UILongPressGestureRecognizer) -> Void)?
    /// A group dropped into a new place: the gap among the groups (as they
    /// were) it goes into, 0 before the first.
    var onMove: ((UUID, Int) -> Void)?
    /// Duplicate and Delete, in the menu of a group held.
    var onDuplicate: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onAdd: (() -> Void)?
    /// The menu of Unassigned (beside +), made as it opens: the layers
    /// and folders of a Photoshop file that are in no group.
    var unassignedMenu: (() -> [UIMenuElement])?
    /// A layer dragged out of a group's panel onto a group's chip: whether
    /// the group takes it (not its own), and the drop.
    var acceptsLayer: ((UUID, UUID) -> Bool)?
    var onDropLayer: ((UUID, UUID) -> Void)?
    var isEnabled = true {
        didSet {
            alpha = isEnabled ? 1 : 0.5
            isUserInteractionEnabled = isEnabled
        }
    }

    static let height: CGFloat = 40
    static let maxChipWidth: CGFloat = 195
    static let canvasChipWidth: CGFloat = 112
    static let spacing: CGFloat = 8

    private(set) var chips: [Chip] = []
    private var views: [GroupChipView] = []
    private let canvasChip = GroupChipView(canvas: true)
    private let add = UIButton(configuration: .gray())
    private let unassigned = UIButton(configuration: .gray())
    private var unassignedCount = 0
    static let unassignedWidth: CGFloat = 132
    /// The chip held; `moved` once the finger has gone far enough to drag it.
    private var drag: (id: UUID, from: Int, to: Int, ghost: UIView, grab: CGFloat, moved: Bool)?
    private var pending: (chips: [Chip], canvas: UIColor)?
    private lazy var groupMenu = UIEditMenuInteraction(delegate: self)
    /// The menu about to open under a chip held still.
    private var menuDue: DispatchWorkItem?
    /// How long after a chip lifts its menu opens, so a drag begun at once
    /// doesn't flash it, and how far the finger goes before it is a drag.
    private static let menuDelay: TimeInterval = 0.15
    private static let dragSlop: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config = UIButton.Configuration.gray()
        config.image = UIImage(systemName: "plus")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        config.baseBackgroundColor = UIColor(white: 0.3, alpha: 1)
        config.baseForegroundColor = .white
        add.configuration = config
        add.accessibilityLabel = "New color group"
        add.addAction(UIAction { [weak self] _ in self?.onAdd?() }, for: .touchUpInside)
        var u = UIButton.Configuration.gray()
        u.image = UIImage(systemName: "tray")
        u.imagePadding = 5
        u.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        u.baseBackgroundColor = UIColor(white: 0.3, alpha: 1)
        u.baseForegroundColor = .white
        u.titleLineBreakMode = .byTruncatingTail
        unassigned.configuration = u
        unassigned.isHidden = true
        unassigned.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            done(self?.unassignedMenu?() ?? [])
        }])
        unassigned.showsMenuAsPrimaryAction = true
        canvasChip.onColor = { [weak self] in
            guard let self = self else { return }
            self.onColor?(nil, self.canvasChip.swatchView)
        }
        canvasChip.onHoldColor = { [weak self] press in
            guard let self = self else { return }
            self.onHoldColor?(nil, self.canvasChip.swatchView, press)
        }
        addSubview(canvasChip)
        addSubview(add)
        addSubview(unassigned)
        addInteraction(groupMenu)
    }

    /// How many unassigned layers and folders there are (0: the button
    /// is hidden).
    func setUnassigned(_ count: Int) {
        guard count != unassignedCount else { return }
        unassignedCount = count
        unassigned.isHidden = count == 0
        var c = unassigned.configuration
        c?.attributedTitle = AttributedString("Unassigned \(count)", attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
        ]))
        unassigned.configuration = c
        unassigned.accessibilityLabel = "Unassigned"
        unassigned.accessibilityValue = count == 1 ? "1 item" : "\(count) items"
        unassigned.accessibilityHint = "Layers and folders from a Photoshop file that are in no color group"
        setNeedsLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: Self.height) }

    /// The groups to show (top first), the canvas color, and whether
    /// another group may be added.
    func set(_ new: [Chip], canvas: UIColor, canAdd: Bool) {
        add.isEnabled = canAdd
        add.accessibilityHint = canAdd ? nil : "A project has at most \(ColorGroups.limit) color groups"
        // Not while one is being dragged: shown once it is let go.
        guard drag == nil else { pending = (new, canvas); return }
        canvasChip.show(GroupChipBar.Chip(id: UUID(), color: canvas, title: "Paper", open: false))
        guard new != chips else { return }
        chips = new
        while views.count < chips.count {
            let v = GroupChipView(canvas: false)
            v.onTap = { [weak self, weak v] in
                guard let self = self, let v = v, let id = v.groupID else { return }
                self.onTap?(id, v)
            }
            v.onColor = { [weak self, weak v] in
                guard let self = self, let v = v, let id = v.groupID else { return }
                self.onColor?(id, v.swatchView)
            }
            v.onHoldColor = { [weak self, weak v] press in
                guard let self = self, let v = v, let id = v.groupID else { return }
                self.onHoldColor?(id, v.swatchView, press)
            }
            v.onPress = { [weak self, weak v] press in
                guard let self = self, let v = v else { return }
                self.dragged(v, press: press)
            }
            v.acceptsLayer = { [weak self, weak v] layer in
                guard let self = self, let id = v?.groupID else { return false }
                return self.acceptsLayer?(layer, id) ?? false
            }
            v.onDropLayer = { [weak self, weak v] layer in
                guard let self = self, let id = v?.groupID else { return }
                self.onDropLayer?(layer, id)
            }
            v.onDuplicate = { [weak self, weak v] in
                guard let self = self, let id = v?.groupID else { return }
                self.onDuplicate?(id)
            }
            v.onDelete = { [weak self, weak v] in
                guard let self = self, let id = v?.groupID else { return }
                self.onDelete?(id)
            }
            v.onShift = { [weak self, weak v] by in
                guard let self = self, let id = v?.groupID, let i = self.chips.firstIndex(where: { $0.id == id })
                else { return false }
                let to = i + by
                guard to >= 0, to < self.chips.count else { return false }
                self.onMove?(id, by > 0 ? to + 1 : to)
                return true
            }
            insertSubview(v, belowSubview: canvasChip)
            views.append(v)
        }
        while views.count > chips.count { views.removeLast().removeFromSuperview() }
        for (v, c) in zip(views, chips) { v.show(c) }
        setNeedsLayout()
    }

    /// The swatch under a point: a group's, or the canvas's.
    func swatch(at p: CGPoint) -> UIView? {
        (views + [canvasChip]).map(\.swatchView).first { $0.convert($0.bounds, to: self).insetBy(dx: -4, dy: -4).contains(p) }
    }

    /// A group's chip (to point a popover at, or flash).
    func chipView(for id: UUID) -> UIView? { views.first { $0.groupID == id } }

    private var chipWidth: CGFloat {
        let n = CGFloat(max(chips.count, 1))
        let extra = unassignedCount > 0 ? Self.unassignedWidth + Self.spacing : 0
        let room = bounds.width - Self.height - Self.canvasChipWidth - Self.spacing * (n + 1) - extra
        return max(56, min(Self.maxChipWidth, floor(room / n)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = chipWidth
        let y = (bounds.height - Self.height) / 2
        // The order shown: the one being dragged in the gap it is over.
        var order = Array(views.indices)
        if let d = drag, d.from < order.count {
            order.remove(at: d.from)
            order.insert(d.from, at: min(d.to, order.count))
        }
        var x: CGFloat = 0
        for i in order {
            views[i].frame = CGRect(x: x, y: y, width: w, height: Self.height)
            x += w + Self.spacing
        }
        canvasChip.frame = CGRect(x: x, y: y, width: Self.canvasChipWidth, height: Self.height)
        x += Self.canvasChipWidth + Self.spacing
        add.frame = CGRect(x: x, y: y, width: Self.height, height: Self.height)
        x += Self.height + Self.spacing
        unassigned.frame = CGRect(x: x, y: y, width: Self.unassignedWidth, height: Self.height)
    }

    /// Its name held: the chip lifts, and its menu opens under it. Dragged from
    /// there, the menu closes, a picture of the chip follows the finger and
    /// the others make room where it would go; let go, it goes there.
    private func dragged(_ v: GroupChipView, press: UILongPressGestureRecognizer) {
        let x = press.location(in: self).x
        switch press.state {
        case .began:
            guard drag == nil, let id = v.groupID, let from = chips.firstIndex(where: { $0.id == id }),
                  let ghost = v.snapshotView(afterScreenUpdates: false) else { return }
            ghost.frame = v.frame
            ghost.layer.shadowColor = UIColor.black.cgColor
            ghost.layer.shadowOpacity = 0.45
            ghost.layer.shadowRadius = 8
            ghost.layer.shadowOffset = CGSize(width: 0, height: 3)
            ghost.transform = CGAffineTransform(scaleX: 1.05, y: 1.05)
            addSubview(ghost)
            v.alpha = 0
            drag = (id, from, from, ghost, x - v.center.x, false)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let due = DispatchWorkItem { [weak self] in self?.openMenu(of: id) }
            menuDue = due
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.menuDelay, execute: due)
        case .changed:
            guard var d = drag else { return }
            if !d.moved {
                guard abs(x - d.grab - d.ghost.center.x) > Self.dragSlop else { return }
                d.moved = true
                drag = d
                menuDue?.cancel()
                menuDue = nil
                groupMenu.dismissMenu()
            }
            let w = chipWidth + Self.spacing
            let middle = max(chipWidth / 2, min(x - d.grab, CGFloat(chips.count - 1) * w + chipWidth / 2))
            d.ghost.center.x = middle
            let to = max(0, min(chips.count - 1, Int(((middle - chipWidth / 2) / w).rounded())))
            if to != d.to {
                d.to = to
                drag = d
                UISelectionFeedbackGenerator().selectionChanged()
                setNeedsLayout()
                UIView.animate(withDuration: 0.18) { self.layoutIfNeeded() }
            } else {
                drag = d
            }
        case .ended:
            guard let d = drag else { return }
            // Into its new place at once (the groups' list follows).
            if d.to != d.from {
                chips.insert(chips.remove(at: d.from), at: d.to)
                views.insert(views.remove(at: d.from), at: d.to)
            }
            finishDrag()
            if d.to != d.from { onMove?(d.id, d.to > d.from ? d.to + 1 : d.to) }
            // Let go in place before its menu was up: it opens now.
            if menuDue != nil { openMenu(of: d.id) }
        default:
            menuDue?.cancel()
            menuDue = nil
            finishDrag()
        }
    }

    // MARK: A group's menu

    private func openMenu(of id: UUID) {
        menuDue?.cancel()
        menuDue = nil
        guard let v = views.first(where: { $0.groupID == id }) else { return }
        let menu = UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: v.frame.midX, y: v.frame.midY))
        // Under the chip, pointing up at it.
        menu.preferredArrowDirection = .up
        groupMenu.presentEditMenu(with: menu)
    }

    /// The group's chip under a point.
    private func groupChip(at p: CGPoint) -> GroupChipView? { views.first { $0.frame.contains(p) } }

    /// (Asked for a chip held, and for a secondary click anywhere on the bar.)
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        // An empty menu isn't shown: off the groups' chips, or once dragged.
        guard drag?.moved != true, let id = groupChip(at: configuration.sourcePoint)?.groupID else {
            return UIMenu(children: [])
        }
        return UIMenu(children: [
            UIAction(title: "Duplicate") { [weak self] _ in self?.onDuplicate?(id) },
            UIAction(title: "Delete", attributes: .destructive) { [weak self] _ in self?.onDelete?(id) },
        ])
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        groupChip(at: configuration.sourcePoint)?.frame ?? .null
    }

    private func finishDrag() {
        guard let d = drag else { return }
        drag = nil
        let target = views.first { $0.groupID == d.id }
        setNeedsLayout()
        UIView.animate(withDuration: 0.18, animations: {
            self.layoutIfNeeded()
            if let t = target { d.ghost.transform = .identity; d.ghost.frame = t.frame }
        }, completion: { _ in
            d.ghost.removeFromSuperview()
            target?.alpha = 1
        })
        if let p = pending {
            pending = nil
            set(p.chips, canvas: p.canvas, canAdd: add.isEnabled)
        }
    }
}

/// The planning layer's pill, between the menu and the first color group:
/// its color, its name (Plan) and an eye. The name, tapped, opens the
/// planning layer to draw on; the color, its color and opacity (held, a
/// field of colors, as a group's). The eye shows and hides the layer.
final class PlanningPill: UIView {
    /// The name tapped.
    var onOpen: (() -> Void)?
    /// The color tapped, with the swatch to point a popover at.
    var onColor: ((UIView) -> Void)?
    var onHoldColor: ((UIView, UILongPressGestureRecognizer) -> Void)?
    var onEye: (() -> Void)?
    var isEnabled = true {
        didSet {
            alpha = isEnabled ? 1 : 0.5
            isUserInteractionEnabled = isEnabled
        }
    }
    static let eyeWidth: CGFloat = 38

    let swatch = UIControl()
    private let name = UIControl()
    private let eye = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true
        let edge = UIView()
        edge.backgroundColor = UIColor(white: 1, alpha: 0.18)
        edge.isUserInteractionEnabled = false
        // As the groups' chips have theirs.
        let label = UILabel()
        label.text = "Plan"
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.addSubview(label)
        for v in [swatch, edge, name, eye] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: GroupChipBar.height),
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor),
            swatch.topAnchor.constraint(equalTo: topAnchor),
            swatch.bottomAnchor.constraint(equalTo: bottomAnchor),
            swatch.widthAnchor.constraint(equalToConstant: GroupChipView.swatchWidth),
            edge.leadingAnchor.constraint(equalTo: swatch.trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 1 / max(UIScreen.main.scale, 1)),
            name.leadingAnchor.constraint(equalTo: edge.trailingAnchor),
            name.topAnchor.constraint(equalTo: topAnchor),
            name.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(equalTo: name.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: name.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            eye.leadingAnchor.constraint(equalTo: name.trailingAnchor),
            eye.topAnchor.constraint(equalTo: topAnchor),
            eye.bottomAnchor.constraint(equalTo: bottomAnchor),
            eye.trailingAnchor.constraint(equalTo: trailingAnchor),
            eye.widthAnchor.constraint(equalToConstant: Self.eyeWidth),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 12
        swatch.addGestureRecognizer(press)
        tap.require(toFail: press)
        swatch.addGestureRecognizer(tap)
        swatch.isAccessibilityElement = true
        swatch.accessibilityTraits = .button
        swatch.accessibilityLabel = "Planning layer's color"
        swatch.accessibilityHint = "Opens the color picker, with its opacity"
        name.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
        name.isAccessibilityElement = true
        name.accessibilityTraits = .button
        name.accessibilityLabel = "Plan"
        name.accessibilityHint = "Opens the planning layer to draw on"
        eye.addAction(UIAction { [weak self] _ in self?.onEye?() }, for: .touchUpInside)
        show(color: .white, hidden: false, open: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Its color, whether its eye is off, and whether it is the layer
    /// being drawn on (lighter and outlined then, as a group's chip).
    func show(color: UIColor, hidden: Bool, open: Bool) {
        swatch.backgroundColor = color
        name.accessibilityValue = open ? "Open" : nil
        backgroundColor = UIColor(white: open ? 0.42 : 0.3, alpha: 1)
        layer.borderWidth = open ? 1.5 : 0
        layer.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
        eye.setImage(UIImage(systemName: hidden ? "eye.slash" : "eye",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
        eye.tintColor = UIColor(white: 1, alpha: hidden ? 0.45 : 0.95)
        eye.accessibilityLabel = hidden ? "Show planning layer" : "Hide planning layer"
    }

    @objc private func tapped() { onColor?(swatch) }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) { onHoldColor?(swatch, g) }
}

/// One chip in the top bar: a swatch of its color filling its left end,
/// and its layer's name (or "Paper"); the open layer's group lighter and
/// outlined.
private final class GroupChipView: UIView, UIDropInteractionDelegate {
    var groupID: UUID?
    /// A layer dragged over it: whether its group takes it; the drop.
    var acceptsLayer: ((UUID) -> Bool)?
    var onDropLayer: ((UUID) -> Void)?
    private var open = false
    private var dropTarget = false {
        didSet {
            guard dropTarget != oldValue else { return }
            UIView.animate(withDuration: 0.15) { self.showState() }
        }
    }
    /// The name tapped (a group's chip).
    var onTap: (() -> Void)?
    /// The swatch tapped (anywhere on the canvas's chip).
    var onColor: (() -> Void)?
    /// The swatch held (anywhere on the canvas's chip).
    var onHoldColor: ((UILongPressGestureRecognizer) -> Void)?
    /// The name held (a group's chip).
    var onPress: ((UILongPressGestureRecognizer) -> Void)?
    /// Whether the hold under way began on the swatch.
    private var holdsColor = false
    /// Moved left (-1) or right (+1) by VoiceOver; false if it can't be.
    var onShift: ((Int) -> Bool)?
    /// Its menu's items, for VoiceOver.
    var onDuplicate: (() -> Void)?
    var onDelete: (() -> Void)?
    let swatchView = UIView()
    private let label = UILabel()
    private let kind = UIImageView()
    private let isCanvas: Bool
    static let swatchWidth: CGFloat = 40

    init(canvas: Bool) {
        isCanvas = canvas
        super.init(frame: .zero)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundColor = UIColor(white: 0.3, alpha: 1)
        swatchView.isUserInteractionEnabled = false
        // A hairline between the swatch and the name, so a dark color
        // still shows its edge.
        let edge = UIView()
        edge.backgroundColor = UIColor(white: 1, alpha: 0.18)
        edge.isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        kind.tintColor = UIColor(white: 1, alpha: 0.75)
        kind.contentMode = .center
        kind.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        kind.isHidden = true
        kind.setContentCompressionResistancePriority(.required, for: .horizontal)
        kind.setContentHuggingPriority(.required, for: .horizontal)
        let name = UIStackView(arrangedSubviews: [kind, label])
        name.spacing = 5
        name.alignment = .center
        name.isUserInteractionEnabled = false
        for v in [swatchView, edge, name] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            swatchView.leadingAnchor.constraint(equalTo: leadingAnchor),
            swatchView.topAnchor.constraint(equalTo: topAnchor),
            swatchView.bottomAnchor.constraint(equalTo: bottomAnchor),
            swatchView.widthAnchor.constraint(equalToConstant: Self.swatchWidth),
            edge.leadingAnchor.constraint(equalTo: swatchView.trailingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 1 / max(UIScreen.main.scale, 1)),
            name.leadingAnchor.constraint(equalTo: swatchView.trailingAnchor, constant: 10),
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // Tap to open; hold the swatch for its colors, the name for its
        // menu or to drag it (the tap waits for the hold to fail).
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 12
        addGestureRecognizer(press)
        tap.require(toFail: press)
        addGestureRecognizer(tap)
        // A layer from a group's panel can be dropped on a group's chip.
        if !canvas { addInteraction(UIDropInteraction(delegate: self)) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        if canvas {
            accessibilityLabel = "Paper color"
            accessibilityHint = "Opens the color picker"
        } else {
            accessibilityHint = "Shows the group's layers. Hold the name for its menu, or hold and drag to put the groups in another order"
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Change Color") { [weak self] _ in
                    self?.onColor?()
                    return true
                },
                UIAccessibilityCustomAction(name: "Move Left") { [weak self] _ in self?.onShift?(-1) ?? false },
                UIAccessibilityCustomAction(name: "Move Right") { [weak self] _ in self?.onShift?(1) ?? false },
                UIAccessibilityCustomAction(name: "Duplicate") { [weak self] _ in
                    self?.onDuplicate?()
                    return true
                },
                UIAccessibilityCustomAction(name: "Delete") { [weak self] _ in
                    self?.onDelete?()
                    return true
                },
            ]
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ c: GroupChipBar.Chip) {
        if !isCanvas { groupID = c.id }
        swatchView.backgroundColor = c.color
        label.text = c.title
        kind.image = c.icon.flatMap { UIImage(systemName: $0) }
        kind.isHidden = kind.image == nil
        open = c.open
        showState()
        if !isCanvas {
            let what: String? = c.icon.map {
                switch $0 {
                case "textformat": return "text layer"
                case "photo": return "image layer"
                case "square.grid.3x3": return "pattern layer"
                case "square.on.square": return "clipping layer"
                default: return "clipped layer"
                }
            }
            accessibilityLabel = "Color group, \(c.title)" + (what.map { ", \($0)" } ?? "")
            accessibilityValue = c.open ? "Open" : nil
            accessibilityHint = (c.open ? "Shows the group's layers" : "Opens this layer, the one edited last in the group")
                + ". Hold the name for its menu, or hold and drag to put the groups in another order"
        }
    }

    /// Lighter and outlined when open; lit in the tint while a
    /// layer dragged over it would drop into it.
    private func showState() {
        if dropTarget {
            backgroundColor = UIColor.tintColor.withAlphaComponent(0.45)
            layer.borderWidth = 2
            layer.borderColor = UIColor.tintColor.cgColor
        } else {
            backgroundColor = UIColor(white: open ? 0.42 : 0.3, alpha: 1)
            layer.borderWidth = open ? 1.5 : 0
            layer.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
        }
    }

    // MARK: Dropping a layer

    /// The layer a drag from the panel carries (a layer's id, in-app).
    private func layer(in session: UIDropSession) -> UUID? {
        guard session.localDragSession != nil, session.items.count == 1 else { return nil }
        return session.items.first?.localObject as? UUID
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        layer(in: session) != nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        guard let id = layer(in: session), acceptsLayer?(id) == true else {
            dropTarget = false
            return UIDropProposal(operation: .forbidden)
        }
        dropTarget = true
        return UIDropProposal(operation: .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        dropTarget = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
        dropTarget = false
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        dropTarget = false
        guard let id = layer(in: session) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onDropLayer?(id)
    }

    /// The swatch, a little past it for the finger (the canvas's chip:
    /// all of it), picks the color.
    private func isOnColor(_ g: UIGestureRecognizer) -> Bool {
        isCanvas || g.location(in: self).x < Self.swatchWidth + 4
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if isOnColor(g) {
            onColor?()
        } else {
            onTap?()
        }
    }

    @objc private func pressed(_ g: UILongPressGestureRecognizer) {
        if g.state == .began { holdsColor = isOnColor(g) }
        if holdsColor { onHoldColor?(g) } else { onPress?(g) }
    }
}

// MARK: - Color versions

/// The color versions captured, newest first: each its colors (the
/// groups', left to right, then the canvas) and its name. Hovered (or
/// pressed), the project shows in its colors until the pointer leaves;
/// tapped, the project takes them. Swiped: Delete, Rename; held: Rename,
/// Replace, Delete.
final class ColorVersionsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    struct Row: Equatable {
        var id: UUID
        var name: String
        var created: Date
        /// The groups' colors (sRGB 0...1), as the chips are, and the canvas.
        var colors: [SIMD3<Float>]
        var canvas: SIMD3<Float>
    }

    /// A version shown for a moment (nil: the project's own colors again).
    var onPreview: ((UUID?) -> Void)?
    var onApply: ((UUID) -> Void)?
    var onRename: ((UUID, String) -> Void)?
    var onReplace: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onClose: (() -> Void)?

    private let rows: () -> [Row]
    private var shown: [Row] = []
    private let table = UITableView(frame: .zero, style: .plain)
    private let empty = UILabel()
    /// The row the pointer is over, and the one pressed.
    private var hovered: UUID?
    private var pressed: UUID?
    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 56

    init(rows: @escaping () -> [Row]) {
        self.rows = rows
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
        table.rowHeight = Self.rowHeight
        table.separatorStyle = .none
        table.register(ColorVersionCell.self, forCellReuseIdentifier: "version")
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 6))
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 6))
        empty.text = "No color versions yet.\nTap + to keep the colors as they are now."
        empty.numberOfLines = 0
        empty.textAlignment = .center
        empty.font = .systemFont(ofSize: 15)
        empty.textColor = .secondaryLabel
        for v in [table, empty] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            empty.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            empty.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
        shown = rows()
        table.reloadData()
        layOut()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        hovered = nil
        pressed = nil
        onPreview?(nil)
        onClose?()
    }

    /// The list again, only if the versions changed: a preview changes
    /// the project's colors shown, not the list, and rebuilding the rows
    /// then would cut the hover or the press short.
    func reload() {
        guard isViewLoaded else { return }
        let now = rows()
        guard now != shown else { return }
        shown = now
        table.reloadData()
        layOut()
    }

    private func layOut() {
        empty.isHidden = !shown.isEmpty
        let h = shown.isEmpty ? 120 : CGFloat(shown.count) * Self.rowHeight + 12
        preferredContentSize = CGSize(width: Self.width, height: min(max(h, 120), 460))
    }

    /// The version shown: the one pressed, or else the one hovered.
    private func preview() {
        onPreview?(pressed ?? hovered)
    }

    // MARK: Table

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "version", for: indexPath) as! ColorVersionCell
        let r = shown[indexPath.row]
        cell.show(r)
        cell.onHover = { [weak self] on in
            guard let self = self else { return }
            if on { self.hovered = r.id } else if self.hovered == r.id { self.hovered = nil }
            self.preview()
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < shown.count else { return }
        pressed = shown[indexPath.row].id
        preview()
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        // A moment later: a tap's selection comes after it, and takes the
        // colors without their going back first.
        let id = indexPath.row < shown.count ? shown[indexPath.row].id : nil
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.pressed == id else { return }
            self.pressed = nil
            self.preview()
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard indexPath.row < shown.count else { return }
        pressed = nil
        hovered = nil
        onApply?(shown[indexPath.row].id)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.row < shown.count else { return nil }
        let r = shown[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.onDelete?(r.id)
            done(true)
        }
        let rename = UIContextualAction(style: .normal, title: "Rename") { [weak self] _, _, done in
            self?.askRename(r)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete, rename])
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.row < shown.count else { return nil }
        let r = shown[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { _ in self?.askRename(r) },
                UIAction(title: "Replace with Current Colors",
                         image: UIImage(systemName: "arrow.triangle.2.circlepath")) { _ in self?.onReplace?(r.id) },
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.onDelete?(r.id)
                },
            ])
        }
    }

    private func askRename(_ r: Row) {
        let alert = UIAlertController(title: "Rename Version", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = r.name
            f.clearButtonMode = .whileEditing
            f.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return }
            self?.onRename?(r.id, name)
        })
        present(alert, animated: true)
    }
}

/// A color version in the list: a swatch for each group's color and the
/// canvas's, its name and when it was captured; shaded while hovered or
/// pressed.
private final class ColorVersionCell: UITableViewCell {
    var onHover: ((Bool) -> Void)?
    private let shade = UIView()
    private let swatches = UIStackView()
    private let name = UILabel()
    private let when = UILabel()
    private var hovering = false
    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        shade.layer.cornerRadius = PanelStyle.radius
        shade.layer.cornerCurve = .continuous
        shade.isUserInteractionEnabled = false
        swatches.spacing = 3
        swatches.alignment = .center
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.textColor = .label
        when.font = .systemFont(ofSize: 12)
        when.textColor = .secondaryLabel
        let text = UIStackView(arrangedSubviews: [name, when])
        text.axis = .vertical
        text.spacing = 1
        let row = UIStackView(arrangedSubviews: [swatches, text])
        row.spacing = 12
        row.alignment = .center
        for v in [shade, row] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            shade.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            shade.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            shade.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            shade.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -18),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        contentView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        accessibilityTraits = .button
        accessibilityHint = "Gives the project these colors"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ r: ColorVersionsViewController.Row) {
        for v in swatches.arrangedSubviews { v.removeFromSuperview() }
        func swatch(_ c: SIMD3<Float>, canvas: Bool) -> UIView {
            let s = UIView()
            s.backgroundColor = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            s.layer.cornerRadius = canvas ? 4 : 11
            s.layer.borderWidth = 1
            s.layer.borderColor = UIColor(white: 1, alpha: 0.35).cgColor
            s.widthAnchor.constraint(equalToConstant: 22).isActive = true
            s.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return s
        }
        for c in r.colors { swatches.addArrangedSubview(swatch(c, canvas: false)) }
        if let last = swatches.arrangedSubviews.last { swatches.setCustomSpacing(8, after: last) }
        swatches.addArrangedSubview(swatch(r.canvas, canvas: true))
        name.text = r.name
        when.text = Self.dateFormat.string(from: r.created)
        accessibilityLabel = r.name
        accessibilityValue = when.text
        hovering = false
        updateShade()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if hovering { onHover?(false) }
        hovering = false
        onHover = nil
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        updateShade()
    }

    private func updateShade() {
        shade.backgroundColor = isHighlighted ? UIColor(white: 1, alpha: 0.18)
            : hovering ? UIColor(white: 1, alpha: 0.1) : .clear
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        let on: Bool
        switch g.state {
        case .began, .changed: on = true
        default: on = false
        }
        guard on != hovering else { return }
        hovering = on
        updateShade()
        onHover?(on)
    }
}

// MARK: - Assigning a Photoshop file's layers to groups

/// Shown the first time a project from a Photoshop file with hex-named
/// groups opens, and from Unassigned: each of the file's layers and
/// folders that is in no group, with a picture of its ink and a choice
/// of group (one of the project's, a new group of its own, or none: kept
/// under Unassigned, not shown or printed). Done applies the choices;
/// Later leaves everything unassigned.
final class AssignLayersViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    struct Item {
        var id: UUID
        var name: String
        var detail: String
        var folder: Bool
    }

    struct Group {
        var id: UUID
        var name: String
        var color: UIColor
    }

    enum Choice: Equatable {
        case none
        case group(UUID)
        case newGroup
    }

    /// The choices made (only those that put something in a group).
    var onDone: (([UUID: Choice]) -> Void)?

    private let items: [Item]
    private let groups: [Group]
    /// How many new groups may still be made.
    private let room: Int
    private var choices: [UUID: Choice] = [:]
    private var pictures: [UUID: UIImage] = [:]
    private let table = UITableView(frame: .zero, style: .insetGrouped)

    init(items: [Item], groups: [Group], room: Int) {
        self.items = items
        self.groups = groups
        self.room = max(room, 0)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        title = "Assign to Color Groups"
        view.backgroundColor = BarView.fill.withAlphaComponent(1)
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Later", style: .plain, target: self,
                                                           action: #selector(later))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Done", style: .done, target: self,
                                                            action: #selector(done))
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 76
        table.allowsSelection = false
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        preferredContentSize = CGSize(width: 540, height: min(220 + CGFloat(items.count) * 76, 640))
    }

    /// Pictures of the items' ink, as they are read.
    func setPictures(_ images: [UUID: UIImage]) {
        pictures.merge(images) { $1 }
        guard isViewLoaded else { return }
        for cell in table.visibleCells {
            if let c = cell as? AssignCell, let id = c.itemID { c.picture.image = pictures[id] }
        }
    }

    @objc private func later() { dismiss(animated: true) }

    @objc private func done() {
        let chosen = choices.filter { $0.value != .none }
        dismiss(animated: true)
        if !chosen.isEmpty { onDone?(chosen) }
    }

    // MARK: Table

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "This file's groups are named with hex colors. These layers and folders are in none of them: "
            + "choose a group for each, or leave it unassigned (kept under Unassigned, beside +, "
            + "but not shown or printed)."
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = (tableView.dequeueReusableCell(withIdentifier: "assign") as? AssignCell) ?? AssignCell()
        let item = items[indexPath.row]
        cell.itemID = item.id
        cell.name.text = item.name
        cell.detail.text = item.detail
        cell.picture.image = pictures[item.id]
        cell.kind.image = UIImage(systemName: item.folder ? "folder" : "square")
        show(choices[item.id] ?? .none, on: cell.choice)
        cell.choice.menu = menu(for: item.id)
        return cell
    }

    private var newGroupsChosen: Int { choices.values.filter { $0 == .newGroup }.count }

    /// The choices for one item, the one made checked.
    private func menu(for id: UUID) -> UIMenu {
        let now = choices[id] ?? .none
        func pick(_ c: Choice) -> UIActionHandler {
            { [weak self] _ in
                guard let self = self else { return }
                self.choices[id] = c
                self.table.reloadData()
            }
        }
        var actions: [UIMenuElement] = [
            UIAction(title: "Unassigned", image: UIImage(systemName: "tray"), state: now == .none ? .on : .off,
                     handler: pick(.none)),
        ]
        actions += groups.map { g in
            UIAction(title: g.name, image: Self.swatch(g.color), state: now == .group(g.id) ? .on : .off,
                     handler: pick(.group(g.id)))
        }
        let canMake = now == .newGroup || newGroupsChosen < room
        actions.append(UIAction(title: "New Color Group", image: UIImage(systemName: "plus.square.on.square"),
                                attributes: canMake ? [] : .disabled, state: now == .newGroup ? .on : .off,
                                handler: pick(.newGroup)))
        return UIMenu(children: actions)
    }

    private func show(_ c: Choice, on button: UIButton) {
        var config = button.configuration ?? UIButton.Configuration.gray()
        switch c {
        case .none:
            config.title = "Unassigned"
            config.image = UIImage(systemName: "tray")
        case .group(let g):
            let group = groups.first { $0.id == g }
            config.title = group?.name ?? "Group"
            config.image = group.map { Self.swatch($0.color) }
        case .newGroup:
            config.title = "New Group"
            config.image = UIImage(systemName: "plus.square.on.square")
        }
        button.configuration = config
        button.accessibilityValue = config.title
    }

    private static func swatch(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { _ in
            let ring = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 16, height: 16))
            color.setFill()
            ring.fill()
            UIColor(white: 0.5, alpha: 0.6).setStroke()
            ring.lineWidth = 1
            ring.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// A row of the assigning step: the ink's picture on white, the name and
/// kind, and the group chosen (a pull-down).
private final class AssignCell: UITableViewCell {
    var itemID: UUID?
    let picture = UIImageView()
    let kind = UIImageView()
    let name = UILabel()
    let detail = UILabel()
    let choice = UIButton(configuration: .gray())

    init() {
        super.init(style: .default, reuseIdentifier: "assign")
        backgroundColor = UIColor(white: 1, alpha: 0.06)
        picture.backgroundColor = .white
        picture.contentMode = .scaleAspectFit
        picture.layer.cornerRadius = 4
        picture.clipsToBounds = true
        kind.tintColor = .secondaryLabel
        kind.contentMode = .scaleAspectFit
        name.font = .systemFont(ofSize: 16, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabel
        var c = UIButton.Configuration.gray()
        c.imagePadding = 6
        c.titleLineBreakMode = .byTruncatingTail
        choice.configuration = c
        choice.showsMenuAsPrimaryAction = true
        choice.accessibilityLabel = "Group"
        let text = UIStackView(arrangedSubviews: [name, detail])
        text.axis = .vertical
        text.spacing = 2
        let title = UIStackView(arrangedSubviews: [kind, text])
        title.spacing = 6
        title.alignment = .center
        for v in [picture, title, choice] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            picture.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            picture.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            picture.widthAnchor.constraint(equalToConstant: 60),
            picture.heightAnchor.constraint(equalToConstant: 60),
            kind.widthAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 12),
            title.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            choice.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 10),
            choice.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            choice.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            choice.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
        ])
        choice.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

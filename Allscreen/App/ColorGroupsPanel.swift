// ColorGroupsPanel.swift
//
// The color groups dropdown (from the top bar): each group a section,
// a rule between them. A group's heading has a drag handle (in line with
// its layers' pictures) and an eye at the left, and a + menu (New Layer,
// New Pattern Layer) and its color dot at the right, in line with the
// canvas's dot (tap a dot for the color picker); hold the heading to
// delete the group. Its layers are under it, top first. Tap a layer to
// open it; drag one to move it, within its group or into another; swipe
// or hold one to rename or delete it. Hold one for Make Clipping Layer:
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
    case rename(UUID, String)
    case toggleHidden(UUID)
    /// A group's color (sRGB 0...1); `final` once the picker closes.
    case setColor(UUID, [Float], final: Bool)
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
    /// The color picker's eyedropper: the panel goes, and a touch on the
    /// canvas picks the color for a group or the canvas.
    case eyedropper(ColorTarget)
}

/// Whose color a picker sets.
enum ColorTarget: Equatable {
    case group(UUID)
    case canvas
}

final class ColorGroupsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate,
    UITableViewDragDelegate, UITableViewDropDelegate {

    var onAction: ((GroupAction) -> Void)?
    /// A layer's picture, small (on white).
    var thumbnail: ((UUID, @escaping (UIImage?) -> Void) -> Void)?

    private let stack: () -> LayerStack?
    private let current: () -> UUID?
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
        canvasLabel.text = "Canvas"
        canvasLabel.font = .systemFont(ofSize: 15, weight: .medium)
        canvasDot.accessibilityLabel = "Canvas color"
        canvasDot.addAction(UIAction { [weak self] _ in self?.pickCanvasColor() }, for: .touchUpInside)
        let canvasRow = UIStackView(arrangedSubviews: [canvasLabel, UIView(), canvasDot])
        canvasRow.alignment = .center
        canvasRow.heightAnchor.constraint(equalToConstant: PanelStyle.headerHeight).isActive = true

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
        cell.show(name: l.name, hidden: l.hidden, open: id == current(), picture: thumbs[id],
                  clipped: clips[id] != nil, clipping: l.clipping == true)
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
        header.groupID = id
        header.show(hidden: g.hidden, color: LayerStack.color(of: g.isFolder ? g : nil), ruled: section > 0)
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
            return UIMenu(children: [
                UIAction(title: "Rename…", image: UIImage(systemName: "pencil")) { _ in self?.rename(l.id, l.name) },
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
        picker.onEyedropper = { [weak self] in self?.onAction?(.eyedropper(.group(group))) }
        presentPicker(picker, from: source)
    }

    /// Opens the color picker again for `target` (after the eyedropper),
    /// from its dot.
    func reopenPicker(_ target: ColorTarget) {
        guard isViewLoaded, presentedViewController == nil else { return }
        switch target {
        case .canvas:
            pickCanvasColor()
        case .group(let id):
            guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
            table.scrollToRow(at: IndexPath(row: NSNotFound, section: i), at: .top, animated: false)
            table.layoutIfNeeded()
            func find(_ v: UIView) -> GroupHeaderView? {
                if let h = v as? GroupHeaderView, h.groupID == id { return h }
                for sub in v.subviews { if let h = find(sub) { return h } }
                return nil
            }
            guard let header = find(table) else { return }
            pickColor(of: id, from: header.dot)
        }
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
        picker.onEyedropper = { [weak self] in self?.onAction?(.eyedropper(.canvas)) }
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
    /// Delete Group (held heading).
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
        let row = UIStackView(arrangedSubviews: [clipMark, thumb, label, UIView(), eye])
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

// ImportBrushSheet.swift
//
// Import Brush (the menu at the top left): a sheet where Procreate brushes
// are added and tried before any is imported.
//
//   Left, to add and choose: Add Texture Library, with the libraries added
//   (each can be connected again or removed); Add Brushes, with the brushes
//   added so far, each with Procreate's picture of it and a check circle.
//   Choosing one tries it; its trash button, or its set's, takes it off the
//   list.
//   Right, a square to try it: dot paper with a light tooth to draw on
//   with the brush, its Size and Opacity on the right.
//   At the foot, Import and Cancel. Import imports the checked brushes and
//   drops the rest; Cancel drops them all (asking first). The files they
//   came from, and the libraries, stay as they are either way.
//
// The brushes wait as ImportedBrushes' staged brushes, so the paper draws
// them as the canvas will, and they are still here if the app is closed
// while the sheet is up.

import Metal
import UIKit
import UniformTypeIdentifiers

final class ImportBrushViewController: UIViewController, UIDocumentPickerDelegate, UIGestureRecognizerDelegate,
                                        UITableViewDataSource, UITableViewDelegate {
    /// The brushes imported (their ids, in order), once the sheet is gone.
    var onImported: (([String]) -> Void)?

    private let store: ImportedBrushes
    /// The tool an imported brush would draw with at this radius and load
    /// (the app's color, as the canvas would have it).
    private let makeTool: (_ tip: BrushTip, _ radius: Float, _ load: Float) -> ToolState
    /// Readies the paper's renderer as the canvas's is (the app's own).
    private let preparePaper: ((Renderer) -> Void)?

    private var checked: Set<String> = []
    private var selected: String?
    /// Brush files being read, and the library being copied (its name and
    /// how far).
    private var reading = 0
    private var copying: (name: String, share: Double)?
    private enum Picking { case brushes, library(again: String?) }
    private var picking = Picking.brushes

    // The sidebar.
    private let sidebar = UIView()
    private let addLibraryButton = UIButton(configuration: .gray())
    private let libraryRows = UIStackView()
    private let libraryNote = UILabel()
    private let copyRow = UIStackView()
    private let copyLabel = UILabel()
    private let copyBar = ThinBar()
    private let addBrushesButton = UIButton(configuration: .gray())
    private let table = UITableView(frame: .zero, style: .plain)
    private let controls = UITableViewCell(style: .default, reuseIdentifier: nil)
    private var sections: [(title: String?, brushes: [BrushTip])] = []
    private(set) var finishing = false
    private let brushNote = UILabel()
    // The square.
    private let stage = UIView()
    private let paperFrame = UIView()
    private var paper: CanvasView?
    private var renderer: Renderer?
    private let paperHint = UILabel()
    /// Nothing drawn on the paper since it was made or cleared.
    private var paperEmpty = true { didSet { paperHint.isHidden = !paperEmpty } }
    private let sizeSlider = VerticalSlider(title: "Size")
    private let opacitySlider = VerticalSlider(title: "Opacity")
    private let clearButton = UIButton(configuration: .plain())
    /// One for the paper and each slider (claimTouches).
    private var touchClaims: [UIGestureRecognizer] = []
    // The foot.
    private let status = UILabel()
    private let cancelButton = UIButton(configuration: .gray())
    private let importButton = UIButton(configuration: .filled())

    static let sidebarWidth: CGFloat = 300
    static let footHeight: CGFloat = 64
    private static let sliderWidth: CGFloat = 70
    /// The paper: white, a light tooth, a 5 mm dot grid (the scratch
    /// paper's).
    private static let paperKind = SurfaceKind(grain: 24, pattern: .dot, spacing: SurfaceKind.usualSpacing,
                                               hue: 0, tint: 0, dark: false)

    init(store: ImportedBrushes, preparePaper: ((Renderer) -> Void)? = nil,
         makeTool: @escaping (_ tip: BrushTip, _ radius: Float, _ load: Float) -> ToolState) {
        self.store = store
        self.preparePaper = preparePaper
        self.makeTool = makeTool
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        // Only Import or Cancel closes it.
        isModalInPresentation = true
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// The sheet's size in a window of `bounds`: the square as large as
    /// fits beside the sidebar and above the foot, from 360 to 720 points.
    static func size(in bounds: CGSize) -> CGSize {
        let side = min(max(min(bounds.height - footHeight - 96, bounds.width - sidebarWidth - 48), 360), 720)
        return CGSize(width: sidebarWidth + side, height: side + footHeight)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)
        buildSidebar()
        buildStage()
        buildFoot()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged(_:)),
                                               name: ImportedBrushes.didChange, object: nil)
        // The brushes left here when the app last closed with the sheet up.
        let waiting = store.staged()
        checked = Set(waiting.map(\.id).filter { store.entry($0)?.isChecked == true })
        reload()
        if let first = waiting.first { select(first.id) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPaper()
    }

    // MARK: - Building

    private func buildSidebar() {
        sidebar.backgroundColor = UIColor(white: 0.18, alpha: 1)
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sidebar)

        style(addLibraryButton, "Add Texture Library", symbol: "folder.badge.plus")
        addLibraryButton.accessibilityHint = "Adds a folder of Procreate's images, which its own brushes name for their shape and grain."
        addLibraryButton.addAction(UIAction { [weak self] _ in self?.pickLibrary(again: nil) }, for: .touchUpInside)
        style(addBrushesButton, "Add Brushes", symbol: "plus")
        addBrushesButton.accessibilityHint = "Adds Procreate brushes (.brush or .brushset files) to try here before importing them."
        addBrushesButton.addAction(UIAction { [weak self] _ in self?.pickBrushes() }, for: .touchUpInside)
        libraryRows.axis = .vertical
        libraryRows.spacing = 2
        for (label, text) in [(libraryNote, "Embedded textures load automatically. If a brush needs a Procreate preset, add your texture library here."),
                              (brushNote, "Add .brush or .brushset files to try them. Check the brushes to keep, then tap Import.")] {
            label.text = text
            label.numberOfLines = 0
            label.font = .systemFont(ofSize: 13)
            label.textColor = UIColor(white: 0.62, alpha: 1)
        }
        copyLabel.font = .systemFont(ofSize: 13, weight: .medium)
        copyLabel.textColor = UIColor(white: 0.85, alpha: 1)
        copyLabel.numberOfLines = 2
        copyBar.translatesAutoresizingMaskIntoConstraints = false
        copyBar.heightAnchor.constraint(equalToConstant: 3).isActive = true
        copyRow.axis = .vertical
        copyRow.spacing = 6
        copyRow.addArrangedSubview(copyLabel)
        copyRow.addArrangedSubview(copyBar)
        copyRow.isHidden = true

        let column = UIStackView(arrangedSubviews: [addLibraryButton, libraryRows, copyRow, libraryNote,
                                                    addBrushesButton, brushNote])
        column.axis = .vertical
        column.spacing = 10
        column.setCustomSpacing(28, after: libraryNote)
        column.translatesAutoresizingMaskIntoConstraints = false
        // Keep the controls and brushes on one scroll surface. A large
        // set only creates rows and decodes thumbnails as they come into view.
        controls.selectionStyle = .none
        controls.backgroundColor = .clear
        controls.contentView.addSubview(column)
        table.translatesAutoresizingMaskIntoConstraints = false
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 92
        table.dataSource = self
        table.delegate = self
        table.register(BrushRow.self, forCellReuseIdentifier: "Brush")
        table.register(SetHeader.self, forHeaderFooterViewReuseIdentifier: "Set")
        table.estimatedSectionHeaderHeight = 40
        sidebar.addSubview(table)
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: view.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            table.topAnchor.constraint(equalTo: sidebar.topAnchor),
            table.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            column.topAnchor.constraint(equalTo: controls.contentView.topAnchor, constant: 18),
            column.bottomAnchor.constraint(equalTo: controls.contentView.bottomAnchor, constant: -10),
            column.leadingAnchor.constraint(equalTo: controls.contentView.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: controls.contentView.trailingAnchor, constant: -14),
        ])
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count + 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : sections[section - 1].brushes.count
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 || sections[section - 1].title == nil ? 0 : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section > 0, let title = sections[section - 1].title else { return nil }
        let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "Set") as? SetHeader
        let ids = sections[section - 1].brushes.map(\.id)
        header?.show(title)
        header?.onRemove = { [weak self] in self?.askRemoveSet(ids) }
        return header
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        guard path.section > 0 else { return controls }
        let row = tableView.dequeueReusableCell(withIdentifier: "Brush", for: path) as! BrushRow
        let tip = sections[path.section - 1].brushes[path.row]
        let id = tip.id
        let e = store.entry(id)
        row.show(name: tip.name, thumbnail: Self.thumbnail(id, store, width: 120), lacking: Self.lacking(e))
        row.isChecked = checked.contains(id)
        row.isChosen = id == selected
        row.onCheck = { [weak self] in self?.toggleCheck(id) }
        row.onChoose = { [weak self] in self?.select(id) }
        row.onRemove = { [weak self] in self?.remove([id]) }
        return row
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: false)
        if path.section > 0 { select(sections[path.section - 1].brushes[path.row].id) }
    }

    private func refreshRows() {
        let rows = (table.indexPathsForVisibleRows ?? []).filter { $0.section > 0 }
        if !rows.isEmpty { table.reconfigureRows(at: rows) }
        showTrial()
        showFoot(store.staged())
    }

    private func buildStage() {
        stage.backgroundColor = UIColor(white: 0.13, alpha: 1)
        stage.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stage)

        paperFrame.translatesAutoresizingMaskIntoConstraints = false
        paperFrame.backgroundColor = UIColor(white: 0.96, alpha: 1)
        paperFrame.layer.cornerRadius = 4
        paperFrame.clipsToBounds = true
        stage.addSubview(paperFrame)
        if let device = MTLCreateSystemDefaultDevice(), let r = Renderer(device: device) {
            r.show(.fit, scale: 1)
            let pv = CanvasView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), device: device)
            pv.renderer = r
            pv.delegate = r
            // Not drawn until it has its canvas (layoutPaper).
            pv.isPaused = true
            pv.fingerDraws = true
            pv.onStroke = { [weak self] in self?.paperEmpty = false }
            pv.onLayout = { [weak self] in self?.layoutPaper() }
            pv.accessibilityLabel = "Paper to try the brush on"
            pv.accessibilityHint = "Draw on it with the Pencil or a finger."
            pv.frame = paperFrame.bounds
            pv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            paperFrame.addSubview(pv)
            pv.keepsTouches = true
            claimTouches(of: pv)
            paper = pv
            renderer = r
        }
        paperHint.numberOfLines = 0
        paperHint.textAlignment = .center
        paperHint.font = .systemFont(ofSize: 15, weight: .medium)
        paperHint.textColor = UIColor(white: 0.45, alpha: 1)
        paperHint.isUserInteractionEnabled = false
        paperHint.translatesAutoresizingMaskIntoConstraints = false
        paperFrame.addSubview(paperHint)

        // Size and Opacity, as Procreate's sliders: 1% to 100%, 0% to 100%.
        sizeSlider.minimum = 0.01
        sizeSlider.accessibilityHint = "Slide up for a larger brush, down for a smaller one, as in Procreate."
        opacitySlider.accessibilityHint = "Slide up for more opaque paint, down for less."
        for s in [sizeSlider, opacitySlider] {
            claimTouches(of: s)
            s.addTarget(self, action: #selector(slid), for: .valueChanged)
            s.addTarget(self, action: #selector(slidingEnded), for: .editingDidEnd)
            s.translatesAutoresizingMaskIntoConstraints = false
        }
        clearButton.configuration?.image = UIImage(systemName: "trash")
        clearButton.configuration?.baseForegroundColor = UIColor(white: 0.85, alpha: 1)
        clearButton.accessibilityLabel = "Clear the paper"
        clearButton.addAction(UIAction { [weak self] _ in self?.clearPaper() }, for: .touchUpInside)
        let sliders = UIStackView(arrangedSubviews: [clearButton, sizeSlider, opacitySlider])
        sliders.axis = .vertical
        sliders.alignment = .center
        sliders.spacing = 14
        sliders.distribution = .fill
        sliders.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(sliders)

        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: view.topAnchor),
            stage.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            stage.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            paperFrame.topAnchor.constraint(equalTo: stage.topAnchor, constant: 12),
            paperFrame.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -12),
            paperFrame.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 12),
            paperFrame.trailingAnchor.constraint(equalTo: sliders.leadingAnchor, constant: -6),
            paperHint.centerXAnchor.constraint(equalTo: paperFrame.centerXAnchor),
            paperHint.centerYAnchor.constraint(equalTo: paperFrame.centerYAnchor),
            paperHint.widthAnchor.constraint(lessThanOrEqualTo: paperFrame.widthAnchor, constant: -48),

            sliders.topAnchor.constraint(equalTo: stage.topAnchor, constant: 12),
            sliders.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -16),
            sliders.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -8),
            sliders.widthAnchor.constraint(equalToConstant: Self.sliderWidth - 14),
            sizeSlider.heightAnchor.constraint(equalTo: opacitySlider.heightAnchor),
            sizeSlider.widthAnchor.constraint(equalTo: sliders.widthAnchor),
            opacitySlider.widthAnchor.constraint(equalTo: sliders.widthAnchor),
        ])
    }

    private func buildFoot() {
        let foot = UIView()
        foot.backgroundColor = UIColor(white: 0.1, alpha: 1)
        foot.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(foot)
        status.font = .systemFont(ofSize: 13)
        status.textColor = UIColor(white: 0.7, alpha: 1)
        status.numberOfLines = 2
        status.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.configuration?.title = "Cancel"
        cancelButton.addAction(UIAction { [weak self] _ in self?.cancelTapped() }, for: .touchUpInside)
        importButton.configuration?.title = "Import"
        importButton.addAction(UIAction { [weak self] _ in self?.importTapped() }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [cancelButton, importButton])
        buttons.axis = .horizontal
        buttons.spacing = 12
        buttons.translatesAutoresizingMaskIntoConstraints = false
        foot.addSubview(status)
        foot.addSubview(buttons)
        NSLayoutConstraint.activate([
            foot.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            foot.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Self.footHeight),
            sidebar.bottomAnchor.constraint(equalTo: foot.topAnchor),
            stage.bottomAnchor.constraint(equalTo: foot.topAnchor),
            status.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 18),
            status.centerYAnchor.constraint(equalTo: buttons.centerYAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -16),
            buttons.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -18),
            buttons.topAnchor.constraint(equalTo: foot.topAnchor, constant: 13),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
            importButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
        ])
    }

    private func style(_ b: UIButton, _ title: String, symbol: String) {
        b.configuration?.title = title
        b.configuration?.image = UIImage(systemName: symbol)
        b.configuration?.imagePadding = 8
        b.configuration?.baseForegroundColor = .white
        b.contentHorizontalAlignment = .leading
    }

    // MARK: - Showing what there is

    /// The libraries and the brushes as they are now, the sliders for the
    /// brush being tried, and the foot.
    private func reload() {
        let libraries = store.libraries()
        for v in libraryRows.arrangedSubviews { v.removeFromSuperview() }
        for lib in libraries {
            let row = LibraryRow(lib)
            row.onReconnect = { [weak self] in self?.reconnect(lib) }
            row.onRemove = { [weak self] in self?.askRemove(lib) }
            row.enabled = copying == nil
            libraryRows.addArrangedSubview(row)
        }
        libraryRows.isHidden = libraries.isEmpty
        libraryNote.isHidden = !libraries.isEmpty
        showCopying()
        addLibraryButton.isEnabled = copying == nil
        addBrushesButton.isEnabled = reading == 0
        addBrushesButton.configuration?.showsActivityIndicator = reading > 0

        let brushes = store.staged()
        let ids = Set(brushes.map(\.id))
        checked.formIntersection(ids)
        if let s = selected, !ids.contains(s) { selected = nil }
        sections.removeAll(keepingCapacity: true)
        for tip in brushes {
            let e = store.entry(tip.id)
            let parts = [e?.setName, e?.section].compactMap { $0 }.filter { !$0.isEmpty }
            let title = parts.isEmpty ? nil : parts.joined(separator: " · ")
            if sections.isEmpty || sections.last?.title != title { sections.append((title, [])) }
            sections[sections.count - 1].brushes.append(tip)
        }
        brushNote.isHidden = !brushes.isEmpty
        table.reloadData()
        showTrial()
        showFoot(brushes)
    }

    private func showCopying() {
        guard let c = copying else {
            copyRow.isHidden = true
            return
        }
        copyRow.isHidden = false
        copyLabel.text = "Copying “\(c.name)”, \(Int((c.share * 100).rounded()))%"
        copyBar.progress = CGFloat(c.share)
    }

    /// The sliders and the paper for the brush being tried.
    private func showTrial() {
        let entry = selected.flatMap { store.entry($0) }
        sizeSlider.isEnabled = entry != nil
        opacitySlider.isEnabled = entry != nil
        if let e = entry {
            sizeSlider.value = e.sizeSlider
            opacitySlider.value = e.opacitySlider
        }
        paper?.drawingDisabled = entry == nil
        paperHint.text = entry == nil
            ? "Add a brush, then choose it to try it here."
            : "Try “\(entry?.tip.name ?? "")” here with the Pencil or a finger."
    }

    private func showFoot(_ brushes: [BrushTip]) {
        let keep = brushes.filter { checked.contains($0.id) }
        let busy = reading > 0 || copying != nil
        importButton.isEnabled = !keep.isEmpty && !busy
        cancelButton.isEnabled = !busy
        if brushes.isEmpty {
            status.text = reading > 0 ? "Reading the brushes…" : "Add brushes to try them."
        } else if keep.isEmpty {
            status.text = "Check the brushes to import."
        } else {
            status.text = "Imports \(keep.count) of \(brushes.count) brush\(brushes.count == 1 ? "" : "es")."
        }
        importButton.configuration?.title = keep.count > 1 ? "Import \(keep.count)" : "Import"
    }

    @objc private func storeChanged(_ note: Notification) {
        guard !finishing else { return }
        // Adding a library while trying a brush replaces fallback textures
        // immediately, including on the preview paper.
        let changed = note.userInfo?["ids"] as? [String] ?? []
        if let id = selected, changed.contains(id) {
            renderer?.forgetTip(id)
            pushTool()
        }
        reload()
    }

    // MARK: - The brushes

    /// Adds the brushes in these files to the sheet (`removeAfter`: the
    /// files are the app's own copies). `names`: the files' own names.
    func add(_ urls: [URL], names: [String]? = nil, removeAfter: Bool) {
        guard !urls.isEmpty else { return }
        reading += 1
        if isViewLoaded { reload() }
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var added: [BrushTip] = [], already: [String] = [], failed: [String] = []
            for (i, url) in urls.enumerated() {
                let name = names?[i] ?? url.lastPathComponent
                do {
                    for tip in try store.import(url, source: name, staged: true) {
                        if store.entry(tip.id)?.isStaged == true { added.append(tip) } else { already.append(tip.name) }
                    }
                } catch {
                    failed.append("“\(name)”: \(error.localizedDescription)")
                }
                if removeAfter { try? FileManager.default.removeItem(at: url) }
            }
            DispatchQueue.main.async { self?.finishAdding(added, already: already, failed: failed) }
        }
    }

    private func finishAdding(_ added: [BrushTip], already: [String], failed: [String]) {
        reading -= 1
        checked.formUnion(added.map(\.id).filter { store.entry($0)?.isChecked == true })
        reload()
        if let first = added.first, selected == nil || !added.contains(where: { $0.id == selected }) {
            select(first.id)
            if let section = sections.firstIndex(where: { $0.brushes.contains { $0.id == first.id } }),
               let index = sections[section].brushes.firstIndex(where: { $0.id == first.id }) {
                table.scrollToRow(at: IndexPath(row: index, section: section + 1), at: .none, animated: false)
            }
        }
        var lines: [String] = []
        if !already.isEmpty {
            lines.append("Imported already: " + already.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
                         + (already.count > 4 ? " and \(already.count - 4) more" : "") + ".")
        }
        lines += failed.prefix(4)
        if failed.count > 4 { lines.append("and \(failed.count - 4) more could not be read.") }
        guard !lines.isEmpty else { return }
        let alert = UIAlertController(title: failed.isEmpty ? "Already imported" : "Could not add every brush",
                                      message: lines.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    /// Tries a brush: the paper draws with it, the sliders show its.
    private func select(_ id: String) {
        guard store.entry(id) != nil else { return }
        do {
            try store.prepare(id)
        } catch {
            showBrushError(error)
            return
        }
        // Trying every brush in a large set must not keep hundreds of
        // full-size Metal textures alive in the paper renderer.
        if let previous = selected, previous != id { renderer?.forgetTip(previous) }
        selected = id
        renderer?.prepareTip(id)
        refreshRows()
        pushTool()
    }

    private func toggleCheck(_ id: String) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
        store.setChecked(id, checked.contains(id))
        refreshRows()
    }

    /// Takes brushes off the list; the file they came from stays as it is.
    /// If the one being tried goes, the next one is tried.
    private func remove(_ ids: Set<String>) {
        guard !finishing else { return }
        let list = sections.flatMap { $0.brushes.map(\.id) }
        var next: String?
        if let s = selected, ids.contains(s), let at = list.firstIndex(of: s) {
            next = list[at...].first { !ids.contains($0) } ?? list[..<at].last { !ids.contains($0) }
        }
        for id in ids { renderer?.forgetTip(id) }
        store.delete(list.filter(ids.contains))
        reload()
        if let next { select(next) }
    }

    /// Removes a set (asking first: many of its brushes may have been tried
    /// and checked), or just the section of it under one header.
    private func askRemoveSet(_ ids: [String]) {
        guard presentedViewController == nil, !finishing, let e = ids.first.flatMap({ store.entry($0) }) else { return }
        let name = e.setName ?? "this set"
        let whole = store.staged().map(\.id).filter { store.entry($0)?.setName == e.setName }
        let alert = UIAlertController(title: "Remove “\(name)”?",
                                      message: "Its brushes leave this list. The file they came from stays as it is.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let section = e.section, !section.isEmpty, whole.count > ids.count {
            alert.addAction(UIAlertAction(title: "Remove Only “\(section)” (\(ids.count))", style: .destructive) { [weak self] _ in
                self?.remove(Set(ids))
            })
        }
        alert.addAction(UIAlertAction(title: whole.count == 1 ? "Remove 1 Brush" : "Remove All \(whole.count) Brushes",
                                      style: .destructive) { [weak self] _ in
            self?.remove(Set(whole))
        })
        present(alert, animated: true)
    }

    /// The paper's tool: the brush being tried, at its sliders.
    private func pushTool() {
        guard let id = selected, let e = store.entry(id), let r = renderer else { return }
        var tip = ImportedBrushes.tip(id, e)
        tip.name = e.tip.name
        let size = sizeSlider.value, opacity = opacitySlider.value
        if let s = e.second {
            tip.second?.sizeScale = BrushTip.secondScale(slider: size, first: e.settings, second: s.settings)
        }
        r.tool = makeTool(tip, BrushTip.diameter(slider: size, settings: e.settings) / 2,
                          BrushTip.opacityLoad(slider: opacity, settings: e.settings))
    }

    @objc private func slid() { pushTool() }

    @objc private func slidingEnded() {
        guard let id = selected else { return }
        store.setSliders(id, size: sizeSlider.value, opacity: opacitySlider.value)
    }

    // MARK: - The paper

    /// The paper's canvas, a canvas pixel to a screen pixel, made again
    /// when the sheet's size changes (what was drawn goes).
    private func layoutPaper() {
        guard let pv = paper, let r = renderer, view.window != nil else { return }
        let b = pv.bounds
        guard b.width > 0, b.height > 0 else { return }
        let scale = pv.contentScaleFactor
        let size = SIMD2<Float>(Float((b.width * scale).rounded()), Float((b.height * scale).rounded()))
        let have = r.latestDocument.size
        if abs(have.x - size.x) > 0.5 || abs(have.y - size.y) > 0.5 {
            _ = r.newDocument(scale: 1, name: "Try a brush", size: size)
            r.setSurface(Self.paperKind)
            preparePaper?(r)
            pushTool()
            paperEmpty = true
        }
        r.setDisplayInsets(top: 0, left: 0, bottom: 0, right: 0, scale: scale)
        pv.isPaused = false
    }

    private func clearPaper() {
        renderer?.clear()
        paperEmpty = true
    }

    /// Keeps the sheet from taking `v`'s touches. A form sheet has a pull-down
    /// pan on a view that holds the sheet's, which took a stroke on the paper
    /// (or a slider's drag) as soon as it moved, and dragged the sheet; the
    /// sheet can't be dismissed (isModalInPresentation) but still follows the
    /// drag. This recognizer begins at touch down (a long press of no length)
    /// and makes every recognizer above `v` wait for it to fail, so they fail
    /// once it begins. It leaves `v` its touches (cancelsTouchesInView off).
    /// The paper and the sliders also refuse those recognizers outright
    /// (gestureRecognizerShouldBegin), as a UISlider keeps a scroll view's pan
    /// off its thumb.
    private func claimTouches(of v: UIView) {
        let g = UILongPressGestureRecognizer(target: nil, action: nil)
        g.minimumPressDuration = 0
        g.cancelsTouchesInView = false
        g.delaysTouchesBegan = false
        g.delaysTouchesEnded = false
        g.delegate = self
        v.addGestureRecognizer(g)
        touchClaims.append(g)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard touchClaims.contains(where: { $0 === g }), let v = g.view else { return false }
        return v.isBelow(other)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Not with the sheet's; with anything on the view itself.
        guard touchClaims.contains(where: { $0 === g }), let v = g.view else { return false }
        return !v.isBelow(other)
    }

    // MARK: - Libraries

    private func pickLibrary(again name: String?) {
        guard presentedViewController == nil, copying == nil else { return }
        picking = .library(again: name)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    /// Copies the library afresh from where it came from, or, if that
    /// can't be found, from a folder the user chooses.
    private func reconnect(_ lib: ImportedBrushes.Library) {
        guard copying == nil else { return }
        if let source = store.source(of: lib.name) {
            copyLibrary(source, as: lib.name, askIfMissing: true)
        } else {
            pickLibrary(again: lib.name)
        }
    }

    private func askRemove(_ lib: ImportedBrushes.Library) {
        guard presentedViewController == nil, copying == nil else { return }
        let alert = UIAlertController(title: "Remove “\(lib.name)”?",
                                      message: "Brushes keep the textures they have already found in it. Brushes added after it is removed won't find its images.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in
            self?.store.removeLibrary(lib.name)
        })
        present(alert, animated: true)
    }

    private func copyLibrary(_ folder: URL, as name: String?, askIfMissing: Bool = false) {
        let shownName = name ?? folder.lastPathComponent
        copying = (shownName, 0)
        reload()
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var shown = Date.distantPast
            let result = Result {
                try store.addLibrary(folder, as: name) { share in
                    let now = Date()
                    guard now.timeIntervalSince(shown) > 0.1 else { return }
                    shown = now
                    DispatchQueue.main.async {
                        guard let self, self.copying != nil else { return }
                        self.copying?.share = share
                        self.showCopying()
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.copying = nil
                self.reload()
                switch result {
                case .success:
                    break
                case .failure(let error):
                    // Where it came from has gone: ask where it is now.
                    if askIfMissing, let name {
                        self.pickLibrary(again: name)
                    } else {
                        let alert = UIAlertController(title: "Could not add the library",
                                                      message: error.localizedDescription, preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default))
                        self.present(alert, animated: true)
                    }
                }
            }
        }
    }

    // MARK: - Picking files

    private func pickBrushes() {
        guard presentedViewController == nil else { return }
        picking = .brushes
        // Info.plist also imports Procreate's types on iPads without it.
        let types = ["brush", "brushset"].compactMap { UTType(filenameExtension: $0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        switch picking {
        case .brushes:
            add(urls, removeAfter: true)
        case .library(let again):
            if let folder = urls.first { copyLibrary(folder, as: again) }
        }
    }

    // MARK: - Import and Cancel

    private func importTapped() {
        guard importButton.isEnabled else { return }
        finish(keeping: checked)
    }

    private func showBrushError(_ error: Error) {
        let alert = UIAlertController(title: "Could not read brush", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func finish(keeping keep: Set<String>) {
        guard !finishing else { return }
        finishing = true
        view.isUserInteractionEnabled = false
        status.text = keep.isEmpty ? "Discarding brushes…" : "Importing brushes…"
        importButton.configuration?.showsActivityIndicator = true
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try store.importStaged(keeping: keep) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let ids):
                    let done = self.onImported
                    self.closePaper()
                    self.dismiss(animated: true) { if !ids.isEmpty { done?(ids) } }
                case .failure(let error):
                    self.finishing = false
                    self.view.isUserInteractionEnabled = true
                    self.importButton.configuration?.showsActivityIndicator = false
                    self.reload()
                    self.showBrushError(error)
                }
            }
        }
    }

    private func cancelTapped() {
        guard cancelButton.isEnabled else { return }
        let waiting = store.staged()
        guard !waiting.isEmpty else {
            dismiss(animated: true)
            return
        }
        let alert = UIAlertController(title: waiting.count == 1 ? "Discard the brush added?" : "Discard the \(waiting.count) brushes added?",
                                      message: "None of them is imported. Texture libraries stay as they are.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        alert.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.finish(keeping: [])
        })
        present(alert, animated: true)
    }

    private func closePaper() {
        paper?.isPaused = true
        paper?.drawingDisabled = true
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self, let window = self.view.window else { return }
            self.preferredContentSize = Self.size(in: window.bounds.size)
        }
    }

    // MARK: - Shared with the sidebar

    /// What an imported brush lacks of the images it names (nil: none).
    static func lacking(_ e: ImportedBrushes.Entry?) -> String? {
        guard let e = e else { return nil }
        switch (e.lacksShape, e.lacksGrain) {
        case (true, true): return "Shape and grain images not found"
        case (true, false): return "Shape image not found: a round tip"
        case (false, true): return "Grain image not found: a plain grain"
        case (false, false): return nil
        }
    }

    private static let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        return cache
    }()

    /// Procreate's picture of the brush (white on clear, so it takes its
    /// view's color), `width` points across.
    static func thumbnail(_ id: String, _ store: ImportedBrushes, width: CGFloat) -> UIImage? {
        let key = "\(id) \(Int(width))" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let whole = UIImage(contentsOfFile: store.thumbnailURL(id).path), whole.size.width > 0 else { return nil }
        let size = CGSize(width: width, height: min(max((width * whole.size.height / whole.size.width).rounded(), 8), width))
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            whole.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysTemplate)
        thumbnails.setObject(image, forKey: key)
        return image
    }
}

/// A texture library in the sheet: its name and how many images, with
/// Reconnect and Remove.
private final class LibraryRow: UIView {
    var onReconnect: (() -> Void)?
    var onRemove: (() -> Void)?
    var enabled = true { didSet { for b in [reconnect, remove] { b.isEnabled = enabled } } }
    private let reconnect = UIButton(configuration: .plain())
    private let remove = UIButton(configuration: .plain())

    init(_ lib: ImportedBrushes.Library) {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.24, alpha: 1)
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        let name = UILabel()
        name.text = lib.name
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.textColor = .white
        name.lineBreakMode = .byTruncatingMiddle
        let count = UILabel()
        count.text = "\(lib.images) image\(lib.images == 1 ? "" : "s")"
        count.font = .systemFont(ofSize: 12)
        count.textColor = UIColor(white: 0.62, alpha: 1)
        let text = UIStackView(arrangedSubviews: [name, count])
        text.axis = .vertical
        text.spacing = 1
        reconnect.configuration?.image = UIImage(systemName: "arrow.triangle.2.circlepath")
        reconnect.accessibilityLabel = "Reconnect “\(lib.name)”"
        reconnect.accessibilityHint = lib.hasSource ? "Copies its images again from the folder it came from."
            : "Choose its folder again, to copy its images afresh."
        reconnect.addAction(UIAction { [weak self] _ in self?.onReconnect?() }, for: .touchUpInside)
        remove.configuration?.image = UIImage(systemName: "trash")
        remove.configuration?.baseForegroundColor = .systemRed
        remove.accessibilityLabel = "Remove “\(lib.name)”"
        remove.addAction(UIAction { [weak self] _ in self?.onRemove?() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [text, reconnect, remove])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A set's name over its brushes in the sheet, with Remove.
private final class SetHeader: UITableViewHeaderFooterView {
    var onRemove: (() -> Void)?
    private let title = UILabel()
    private let remove = UIButton(configuration: .plain())

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = UIColor(white: 0.18, alpha: 1)
        backgroundConfiguration = background
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = UIColor(white: 0.75, alpha: 1)
        title.numberOfLines = 2
        title.accessibilityTraits = .header
        styleRemove(remove) { [weak self] in self?.onRemove?() }
        let row = UIStackView(arrangedSubviews: [title, remove])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            bottom,
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ name: String) {
        title.text = name
        remove.accessibilityLabel = "Remove “\(name)”"
    }
}

/// A trash button that takes something off the sheet's list.
private func styleRemove(_ b: UIButton, _ action: @escaping () -> Void) {
    b.configuration?.image = UIImage(systemName: "trash")
    b.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .regular)
    b.configuration?.baseForegroundColor = UIColor(white: 0.6, alpha: 1)
    b.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
    b.setContentHuggingPriority(.required, for: .horizontal)
    b.setContentCompressionResistancePriority(.required, for: .horizontal)
    b.addAction(UIAction { _ in action() }, for: .touchUpInside)
}

/// A brush added in the sheet: its check circle, Procreate's picture of it,
/// its name, its tip (or that it has none) and what images it lacks, and
/// Remove. Tapping it (not its buttons) tries it.
private final class BrushRow: UITableViewCell {
    var onCheck: (() -> Void)?
    var onChoose: (() -> Void)?
    var onRemove: (() -> Void)?
    var isChecked = false { didSet { showCheck() } }
    var isChosen = false { didSet { row.backgroundColor = isChosen ? UIColor(white: 0.32, alpha: 1) : .clear } }
    private let row = UIStackView()
    private let check = UIButton(configuration: .plain())
    private let remove = UIButton(configuration: .plain())
    private let text = ActivatingStack()
    private let picture = UIImageView()
    private let title = UILabel()
    private let warn = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        row.layer.cornerRadius = 8
        row.layer.cornerCurve = .continuous
        check.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
        check.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        check.addAction(UIAction { [weak self] _ in self?.onCheck?() }, for: .touchUpInside)
        check.setContentHuggingPriority(.required, for: .horizontal)
        picture.tintColor = .white
        picture.contentMode = .scaleAspectFit
        picture.translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 15, weight: .medium)
        title.textColor = .white
        title.numberOfLines = 0
        warn.numberOfLines = 0
        warn.font = .systemFont(ofSize: 12)
        warn.textColor = .systemYellow
        text.axis = .vertical
        text.alignment = .leading
        text.spacing = 3
        for view in [title, picture, warn] { text.addArrangedSubview(view) }
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        row.addArrangedSubview(check)
        row.addArrangedSubview(text)
        styleRemove(remove) { [weak self] in self?.onRemove?() }
        row.addArrangedSubview(remove)
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            picture.widthAnchor.constraint(lessThanOrEqualToConstant: 160),
            picture.heightAnchor.constraint(lessThanOrEqualToConstant: 36),
        ])
        // VoiceOver: the circle, then the brush (activating it tries it).
        text.isAccessibilityElement = true
        text.accessibilityHint = "Tries the brush on the paper."
        text.onActivate = { [weak self] in self?.onChoose?() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(name: String, thumbnail: UIImage?, lacking: String?) {
        title.text = name
        picture.image = thumbnail
        picture.isHidden = thumbnail == nil
        warn.text = lacking
        warn.isHidden = lacking == nil
        remove.accessibilityLabel = "Remove “\(name)”"
        text.accessibilityLabel = name
        text.accessibilityValue = lacking
    }

    private func showCheck() {
        check.configuration?.image = UIImage(systemName: isChecked ? "checkmark.circle.fill" : "circle")
        check.configuration?.baseForegroundColor = isChecked ? .systemBlue : UIColor(white: 0.6, alpha: 1)
        check.accessibilityLabel = isChecked ? "Import" : "Don't import"
        check.accessibilityTraits = isChecked ? [.button, .selected] : .button
    }
}

/// A thin bar filled from the left to `progress` (0...1).
private final class ThinBar: UIView {
    var progress: CGFloat = 0 { didSet { setNeedsLayout() } }
    private let fill = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 1, alpha: 0.2)
        layer.cornerRadius = 1.5
        clipsToBounds = true
        fill.backgroundColor = .white
        addSubview(fill)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * min(max(progress, 0), 1), height: bounds.height)
    }
}

/// A stack VoiceOver reads as one thing, which does something when activated.
private final class ActivatingStack: UIStackView {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return onActivate != nil
    }
}

/// An upright slider, as Procreate's beside its canvas: its name and value
/// above a track filled from the foot to the value. A touch on the track
/// sets it; sliding moves it. valueChanged as it moves, editingDidEnd
/// when the touch lifts.
final class VerticalSlider: UIControl {
    var value: Float = 0.5 { didSet { value = min(max(value, minimum), 1); show() } }
    var minimum: Float = 0
    var format: (Float) -> String = { "\(Int((max($0, 0) * 100).rounded()))%" }
    private let title = UILabel()
    private let valueLabel = UILabel()
    private let track = UIView()
    private let fill = UIView()
    private let knob = UIView()
    private static let trackWidth: CGFloat = 26
    private static let top: CGFloat = 40

    init(title text: String) {
        super.init(frame: .zero)
        title.text = text
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = UIColor(white: 0.85, alpha: 1)
        title.textAlignment = .center
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = UIColor(white: 0.7, alpha: 1)
        valueLabel.textAlignment = .center
        track.backgroundColor = UIColor(white: 0.26, alpha: 1)
        track.layer.cornerRadius = Self.trackWidth / 2
        track.clipsToBounds = true
        fill.backgroundColor = UIColor(white: 0.55, alpha: 1)
        knob.backgroundColor = .white
        knob.layer.cornerRadius = 2
        for v in [title, valueLabel, track] { addSubview(v) }
        track.addSubview(fill)
        track.addSubview(knob)
        for v in [title, valueLabel, track, fill, knob] { v.isUserInteractionEnabled = false }
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .adjustable
        show()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.4 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        title.frame = CGRect(x: 0, y: 0, width: w, height: 16)
        valueLabel.frame = CGRect(x: 0, y: 17, width: w, height: 16)
        track.frame = CGRect(x: (w - Self.trackWidth) / 2, y: Self.top, width: Self.trackWidth,
                             height: max(bounds.height - Self.top, Self.trackWidth))
        let h = track.bounds.height
        let y = h * CGFloat(1 - value)
        fill.frame = CGRect(x: 0, y: y, width: Self.trackWidth, height: h - y)
        knob.frame = CGRect(x: 4, y: min(max(y - 2, 2), h - 6), width: Self.trackWidth - 8, height: 4)
    }

    private func show() {
        valueLabel.text = format(value)
        accessibilityValue = valueLabel.text
        setNeedsLayout()
    }

    private func set(_ t: UITouch) {
        let p = t.location(in: track)
        let h = max(track.bounds.height, 1)
        value = Float(1 - p.y / h)
        sendActions(for: .valueChanged)
    }

    override func beginTracking(_ t: UITouch, with e: UIEvent?) -> Bool {
        set(t)
        return true
    }

    override func continueTracking(_ t: UITouch, with e: UIEvent?) -> Bool {
        set(t)
        return true
    }

    override func endTracking(_ t: UITouch?, with e: UIEvent?) { sendActions(for: .editingDidEnd) }
    override func cancelTracking(with e: UIEvent?) { sendActions(for: .editingDidEnd) }

    /// A drag along the slider is the slider's, not the sheet's.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        isBelow(g) ? false : super.gestureRecognizerShouldBegin(g)
    }

    override func accessibilityIncrement() {
        value += 0.05
        sendActions(for: .valueChanged)
        sendActions(for: .editingDidEnd)
    }

    override func accessibilityDecrement() {
        value -= 0.05
        sendActions(for: .valueChanged)
        sendActions(for: .editingDidEnd)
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

extension UIView {
    /// Whether `g` is on a view that holds this one, short of the window: a
    /// sheet's pull-down pan, say, which should not take this view's touches.
    func isBelow(_ g: UIGestureRecognizer) -> Bool {
        guard let v = g.view, v !== self, !(v is UIWindow) else { return false }
        return isDescendant(of: v)
    }
}

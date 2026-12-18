// ProjectBrowser.swift
//
// The projects, as the app opens: a grid of thumbnails, most recently
// changed first, each with its name and print size. Tap one to open it;
// hold it for Rename, Duplicate, Export (Colors, for the print shop, first) and
// Delete. A large + at the top right: New File, Import PSD, Open Image.

import UIKit

final class ProjectBrowserViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDelegateFlowLayout {

    var onOpen: ((UUID) -> Void)?
    var onNew: (() -> Void)?
    var onDuplicate: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onExport: ((UUID, ExportFormat, UIView) -> Void)?
    var onImport: (() -> Void)?
    var onOpenImage: (() -> Void)?

    private let library: DocumentLibrary
    /// The project open on the canvas, if any.
    private let current: () -> UUID?
    private var projects: [DocumentLibrary.Entry] = []
    private let grid: UICollectionView
    private let empty = UIStackView()
    private let busyView = UIView()
    private let busyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// The project being opened, and how far it has got.
    private var loading: UUID?
    private var loadingProgress: Double = 0
    private var thumbs: [UUID: (Date, UIImage)] = [:]

    init(library: DocumentLibrary, current: @escaping () -> UUID?) {
        self.library = library
        self.current = current
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 24
        layout.minimumLineSpacing = 28
        layout.sectionInset = UIEdgeInsets(top: 20, left: 28, bottom: 40, right: 28)
        grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)

        // New: a large plain +, gray, glowing yellow while pointed at (as
        // Carnet's), its menu the ways to start a project.
        var newConfig = UIButton.Configuration.plain()
        newConfig.image = UIImage(systemName: "plus",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .bold))
        newConfig.baseForegroundColor = Self.newGray
        newConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        newConfig.background.backgroundColor = .clear
        let newButton = UIButton(configuration: newConfig)
        newButton.layer.shadowColor = Self.newGlow.cgColor
        newButton.layer.shadowOffset = .zero
        newButton.layer.shadowRadius = 10
        newButton.layer.shadowOpacity = 0
        newButton.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(newHovered(_:))))
        newButton.menu = UIMenu(children: [
            UIAction(title: "New File", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                self?.onNew?()
            },
            UIAction(title: "Import PSD", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.onImport?()
            },
            UIAction(title: "Open Image", image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.onOpenImage?()
            },
        ])
        newButton.showsMenuAsPrimaryAction = true
        newButton.accessibilityLabel = "New file, import PSD or open image"
        let bar = UIStackView(arrangedSubviews: [UIView(), newButton])
        bar.spacing = 12
        bar.alignment = .center
        bar.translatesAutoresizingMaskIntoConstraints = false

        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.alwaysBounceVertical = true
        grid.register(ProjectCell.self, forCellWithReuseIdentifier: "project")
        grid.translatesAutoresizingMaskIntoConstraints = false

        let emptyLabel = UILabel()
        emptyLabel.text = "No projects yet"
        emptyLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        let emptyNote = UILabel()
        emptyNote.text = "+ starts a new file, imports a PSD (its folders become color groups) or opens an image."
        emptyNote.font = .systemFont(ofSize: 15)
        emptyNote.textColor = .secondaryLabel
        emptyNote.numberOfLines = 0
        emptyNote.textAlignment = .center
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 8
        empty.addArrangedSubview(emptyLabel)
        empty.addArrangedSubview(emptyNote)
        empty.translatesAutoresizingMaskIntoConstraints = false

        busyView.backgroundColor = UIColor(white: 0, alpha: 0.55)
        busyView.isHidden = true
        busyView.translatesAutoresizingMaskIntoConstraints = false
        busyLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        let busyStack = UIStackView(arrangedSubviews: [spinner, busyLabel])
        busyStack.spacing = 10
        busyStack.translatesAutoresizingMaskIntoConstraints = false
        busyView.addSubview(busyStack)

        for v in [bar, grid, empty, busyView] as [UIView] { view.addSubview(v) }
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: g.topAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 28),
            bar.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -24),
            grid.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 0),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            busyView.topAnchor.constraint(equalTo: view.topAnchor),
            busyView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            busyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            busyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            busyStack.centerXAnchor.constraint(equalTo: busyView.centerXAnchor),
            busyStack.centerYAnchor.constraint(equalTo: busyView.centerYAnchor),
        ])
        refresh()
    }

    private static let newGray = UIColor(white: 0.5, alpha: 1)
    private static let newGlow = UIColor(red: 1, green: 0.82, blue: 0.3, alpha: 1)

    @objc private func newHovered(_ g: UIHoverGestureRecognizer) {
        guard let b = g.view as? UIButton else { return }
        let on = g.state == .began || g.state == .changed
        b.configuration?.baseForegroundColor = on ? Self.newGlow : Self.newGray
        b.layer.shadowOpacity = on ? 0.9 : 0
    }

    /// The grid again, as the library now is.
    func refresh() {
        guard isViewLoaded else { return }
        projects = library.projects
        empty.isHidden = !projects.isEmpty
        grid.reloadData()
    }

    /// A message over the grid while something takes a while (nil: none).
    func setBusy(_ message: String?) {
        guard isViewLoaded else { return }
        busyView.isHidden = message == nil
        busyLabel.text = message
        if message == nil { spinner.stopAnimating() } else { spinner.startAnimating() }
        view.bringSubviewToFront(busyView)
    }

    /// A project is being opened: its card shows the progress.
    func beginLoading(_ id: UUID) {
        loading = id
        loadingProgress = 0
        updateLoading()
    }

    func setLoadingProgress(_ p: Double) {
        loadingProgress = p
        updateLoading()
    }

    func endLoading() {
        loading = nil
        updateLoading()
    }

    private func updateLoading() {
        guard isViewLoaded else { return }
        for case let cell as ProjectCell in grid.visibleCells {
            guard let path = grid.indexPath(for: cell), path.item < projects.count else { continue }
            let id = projects[path.item].id
            cell.progress = id == loading ? loadingProgress : nil
        }
    }

    /// `image` shown turned clockwise by quarter turns.
    static func turned(_ image: UIImage?, quarters: Int) -> UIImage? {
        guard let image = image, quarters != 0, let cg = image.cgImage else { return image }
        let o: UIImage.Orientation = quarters == 1 ? .right : quarters == 2 ? .down : .left
        return UIImage(cgImage: cg, scale: image.scale, orientation: o)
    }

    /// A project's thumbnail, read again once the project or the
    /// thumbnail itself is newer than the one kept.
    private func thumbnail(_ e: DocumentLibrary.Entry) -> UIImage? {
        let stamp = max(e.modified, library.thumbnailWritten[e.id] ?? .distantPast)
        if let t = thumbs[e.id], t.0 >= stamp { return t.1 }
        guard let image = library.thumbnail(e.id) else { return nil }
        thumbs[e.id] = (stamp, image)
        return image
    }

    // MARK: Grid

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        projects.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "project", for: indexPath) as! ProjectCell
        let e = projects[indexPath.item]
        var detail = "\(e.width) × \(e.height) px"
        let stack = library.stack(e.id)
        if let s = stack {
            detail = PrintSize.describe(width: s.width, height: s.height, dpi: s.resolution, units: s.printUnits)
        }
        // Turned as the project was left on the canvas (a quarter turn
        // shows a landscape page as portrait); the picture itself is not.
        let turns = ((stack?.quarterTurns ?? 0) % 4 + 4) % 4
        var aspect = e.height > 0 ? CGFloat(e.width) / CGFloat(e.height) : 0.77
        if turns % 2 == 1 { aspect = 1 / max(aspect, 0.01) }
        cell.show(name: e.name, detail: detail, picture: Self.turned(thumbnail(e), quarters: turns),
                  aspect: aspect, open: e.id == current())
        cell.progress = e.id == loading ? loadingProgress : nil
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.width - 56
        let columns = max(2, Int((width + 24) / (220 + 24)))
        let side = floor((width - CGFloat(columns - 1) * 24) / CGFloat(columns))
        return CGSize(width: side, height: side + 52)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in self?.grid.collectionViewLayout.invalidateLayout() }, completion: nil)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard loading == nil, indexPath.item < projects.count else { return }
        onOpen?(projects[indexPath.item].id)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let path = indexPaths.first, path.item < projects.count else { return nil }
        let e = projects[path.item]
        let id = e.id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self = self else { return nil }
            let source: () -> UIView = { [weak self] in self?.grid.cellForItem(at: path) ?? self?.view ?? UIView() }
            func export(_ title: String, _ f: ExportFormat) -> UIAction {
                UIAction(title: title) { [weak self] _ in self?.onExport?(id, f, source()) }
            }
            let exportMenu = UIMenu(title: "Export", image: UIImage(systemName: "square.and.arrow.up"),
                                    children: ExportFormat.menu.map { export($0.title, $0.format) })
            return UIMenu(children: [
                UIAction(title: "Rename…", image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.rename(id, e.name)
                },
                UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    self?.onDuplicate?(id)
                },
                exportMenu,
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDelete(id, e.name)
                },
            ])
        }
    }

    private func rename(_ id: UUID, _ name: String) {
        let alert = UIAlertController(title: "Rename Project", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.text = name
            f.clearButtonMode = .whileEditing
            f.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let self = self, !text.isEmpty else { return }
            self.library.rename(id, to: text)
            self.refresh()
        })
        present(alert, animated: true)
    }

    private func confirmDelete(_ id: UUID, _ name: String) {
        let alert = UIAlertController(title: "Delete “\(name)”?", message: "Its layers are deleted with it. This can't be undone.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.thumbs[id] = nil
            self?.onDelete?(id)
        })
        present(alert, animated: true)
    }
}

/// A project in the grid: its thumbnail in a frame of its shape, its name
/// and print size under it; a bar while it opens.
private final class ProjectCell: UICollectionViewCell {
    private let frameView = UIView()
    private let picture = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private var shapeConstraints: [NSLayoutConstraint] = []

    var progress: Double? {
        didSet {
            bar.isHidden = progress == nil
            bar.progress = Float(progress ?? 0)
            picture.alpha = progress == nil ? 1 : 0.5
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.backgroundColor = .white
        picture.layer.cornerRadius = 4
        picture.layer.borderWidth = 1
        picture.layer.borderColor = UIColor(white: 1, alpha: 0.15).cgColor
        picture.translatesAutoresizingMaskIntoConstraints = false
        frameView.translatesAutoresizingMaskIntoConstraints = false
        frameView.addSubview(picture)
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        name.textAlignment = .center
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabel
        detail.textAlignment = .center
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        let labels = UIStackView(arrangedSubviews: [name, detail])
        labels.axis = .vertical
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(frameView)
        contentView.addSubview(labels)
        contentView.addSubview(bar)
        NSLayoutConstraint.activate([
            frameView.topAnchor.constraint(equalTo: contentView.topAnchor),
            frameView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            frameView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            frameView.heightAnchor.constraint(equalTo: frameView.widthAnchor),
            picture.centerXAnchor.constraint(equalTo: frameView.centerXAnchor),
            picture.bottomAnchor.constraint(equalTo: frameView.bottomAnchor),
            picture.widthAnchor.constraint(lessThanOrEqualTo: frameView.widthAnchor),
            picture.heightAnchor.constraint(lessThanOrEqualTo: frameView.heightAnchor),
            labels.topAnchor.constraint(equalTo: frameView.bottomAnchor, constant: 8),
            labels.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            labels.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bar.leadingAnchor.constraint(equalTo: picture.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -12),
            bar.centerYAnchor.constraint(equalTo: picture.centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(name text: String, detail info: String, picture image: UIImage?, aspect: CGFloat, open: Bool) {
        name.text = text
        detail.text = info
        picture.image = image
        picture.layer.borderColor = (open ? UIColor.tintColor : UIColor(white: 1, alpha: 0.15)).cgColor
        picture.layer.borderWidth = open ? 2 : 1
        NSLayoutConstraint.deactivate(shapeConstraints)
        // As large as fits the square frame, in the project's shape.
        let a = max(min(aspect, 4), 0.25)
        let c = picture.widthAnchor.constraint(equalTo: picture.heightAnchor, multiplier: a)
        let fill = a >= 1 ? picture.widthAnchor.constraint(equalTo: frameView.widthAnchor)
            : picture.heightAnchor.constraint(equalTo: frameView.heightAnchor)
        fill.priority = .defaultHigh
        shapeConstraints = [c, fill]
        NSLayoutConstraint.activate(shapeConstraints)
        accessibilityLabel = text
        accessibilityValue = info
    }
}

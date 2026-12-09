import AonsokuKit
import AppKit
import UniformTypeIdentifiers

/// The Mac window's sidebar, laid out as the iPad's: Search and Home (and
/// Discovery while a Companion Server is set up), the Library categories in
/// the user's order, All Playlists and the playlists, and at the bottom the
/// account, with the library sync's progress above it while it runs.
///
/// Clicking a row selects its section; clicking the selected one returns it
/// to its root. Library categories move by dragging; the Library header's
/// Edit hides and shows them. Songs dragged onto a playlist are added to it.
final class MacSidebarController: NSViewController {
    static let widths: ClosedRange<CGFloat> = 200...320
    static let idealWidth: CGFloat = 230
    private static let categoryType = NSPasteboard.PasteboardType("github.realtvop.aonsoku.sidebar-category")
    private static let songsType = NSPasteboard.PasteboardType(UTType.aonsokuSongs.identifier)

    private let context: AppContext
    private let outlineView = MacSidebarOutlineView()
    private let scrollView = NSScrollView()
    private let footer: MacSidebarFooter
    private var nodes: [MacSidebarNode] = []
    private var isEditing = false
    private var isApplyingSelection = false
    private var contextMenuOwner: MacPlaylistMenu?
    /// The section selected when the click that is going on began.
    private var sectionAtMouseDown: SidebarSection?
    private var wasCompanionConfigured: Bool?
    private var artworkRequests: [ObjectIdentifier: ArtworkRequest] = [:]

    init(context: AppContext) {
        self.context = context
        footer = MacSidebarFooter(context: context)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.idealWidth, height: 600))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.indentationPerLevel = 0
        outlineView.autoresizesOutlineColumn = false
        outlineView.backgroundColor = .clear
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.registerForDraggedTypes([Self.categoryType, Self.songsType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
        outlineView.onMouseDown = { [weak self] in
            guard let self else { return }
            self.sectionAtMouseDown = peek { self.context.router.section }
        }

        scrollView.documentView = outlineView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        view.addSubview(footer)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let context = context
        observe { [weak self] in
            guard let self else { return }
            let nodes = self.buildNodes()
            DispatchQueue.main.async { [weak self] in self?.apply(nodes) }
        }
        observe { [weak self] in
            let section = context.router.section
            DispatchQueue.main.async { [weak self] in self?.select(section) }
        }
        observe { [weak self] in
            let isConfigured = context.companion.isConfigured
            DispatchQueue.main.async { [weak self] in self?.companionChanged(isConfigured) }
        }
        observe { [weak self] in
            guard let self else { return }
            let content = context.settings.settings.content
            let section = context.router.section
            DispatchQueue.main.async { [weak self] in self?.leaveHiddenCategory(section, content: content) }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        MacTopStrip.apply(to: view)
    }

    // MARK: Rows

    private func buildNodes() -> [MacSidebarNode] {
        let t = context.t
        let content = context.settings.settings.content
        var nodes = [
            MacSidebarNode(.section(.search), t("sidebar.miniSearch"), symbol: "magnifyingglass"),
            MacSidebarNode(.section(.home), t("sidebar.home"), symbol: "house.fill"),
        ]
        if context.companion.isConfigured {
            nodes.append(MacSidebarNode(.section(.discovery), t("companion.title"), symbol: CompanionSymbols.discovery))
        }
        let library = MacSidebarNode(.libraryHeader, t("sidebar.library"))
        if isEditing {
            library.children = content.libraryCategories.map { category in
                let node = MacSidebarNode(.editCategory(category), t(category.titleKey), symbol: category.symbol)
                node.isShown = !content.isHidden(category)
                return node
            }
        } else {
            library.children = content.visibleLibraryCategories.map {
                MacSidebarNode(.section($0.section), t($0.titleKey), symbol: $0.symbol)
            }
        }
        library.doneTitle = t("native.mac.sidebar.done")
        nodes.append(library)
        let playlists = MacSidebarNode(.playlistsHeader, t("sidebar.playlists"))
        var rows = [
            MacSidebarNode(.section(.playlists), t("native.mac.sidebar.allPlaylists"), symbol: "square.grid.2x2"),
        ]
        let all = [Playlist.favoritesSummary(favorites: context.favorites, t: t)] + context.playlists.playlists
        for playlist in all {
            let node = MacSidebarNode(.section(.playlist(id: playlist.id)), playlist.displayName(t))
            node.playlist = playlist
            rows.append(node)
        }
        rows.append(MacSidebarNode(.createPlaylist, t("options.playlist.create"), symbol: "plus"))
        playlists.children = rows
        nodes.append(playlists)
        return nodes
    }

    private func apply(_ nodes: [MacSidebarNode]) {
        self.nodes = nodes
        isApplyingSelection = true
        outlineView.reloadData()
        outlineView.expandItem(nil, expandChildren: true)
        isApplyingSelection = false
        select(peek { context.router.section })
    }

    private func node(_ kind: MacSidebarNode.Kind) -> MacSidebarNode? {
        for node in nodes {
            if node.kind == kind { return node }
            if let child = node.children.first(where: { $0.kind == kind }) { return child }
        }
        return nil
    }

    private func select(_ section: SidebarSection) {
        guard let node = node(.section(section)) else {
            isApplyingSelection = true
            outlineView.deselectAll(nil)
            isApplyingSelection = false
            return
        }
        let row = outlineView.row(forItem: node)
        guard row >= 0, outlineView.selectedRow != row else { return }
        isApplyingSelection = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isApplyingSelection = false
        outlineView.scrollRowToVisible(row)
    }

    @objc private func rowClicked() {
        let row = outlineView.clickedRow
        let previous = sectionAtMouseDown
        sectionAtMouseDown = nil
        guard row >= 0, let node = outlineView.item(atRow: row) as? MacSidebarNode else { return }
        switch node.kind {
        case .createPlaylist:
            context.router.present(.createPlaylist(songs: []))
        case let .section(section) where section == previous:
            // The selected row again: back to the section's root.
            context.router.popToRoot()
        default:
            break
        }
    }

    // MARK: Followed changes

    /// Discovery leaves with its server. Not initially: the server is
    /// unknown until the first check.
    private func companionChanged(_ isConfigured: Bool) {
        // Links to Discovery select its row while there is one.
        context.router.showsDiscoverySection = isConfigured
        defer { wasCompanionConfigured = isConfigured }
        guard wasCompanionConfigured == true, !isConfigured,
              peek({ context.router.section }) == .discovery else { return }
        context.router.select(section: .home)
    }

    /// The selected page is a category the user hid. It changes once
    /// editing ends, not while the user is still choosing.
    private func leaveHiddenCategory(_ section: SidebarSection, content: ContentSettings) {
        guard !isEditing, let category = LibraryCategory.allCases.first(where: { $0.section == section }),
              content.isHidden(category) else { return }
        context.router.select(section: content.visibleLibraryCategories.first?.section ?? .home)
    }

    private func setEditing(_ editing: Bool) {
        guard isEditing != editing else { return }
        isEditing = editing
        apply(peek { buildNodes() })
        if !editing {
            let router = context.router
            leaveHiddenCategory(peek { router.section }, content: peek { context.settings.settings.content })
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        setEditing(false)
    }

    // MARK: Library order

    private func moveCategory(_ category: LibraryCategory, to destination: Int) {
        let settings = context.settings
        let content = peek { settings.settings.content }
        if isEditing {
            var order = content.libraryCategories
            Self.move(category, in: &order, to: destination)
            settings.update { $0.content.setLibraryOrder(order) }
        } else {
            var visible = content.visibleLibraryCategories
            Self.move(category, in: &visible, to: destination)
            // Hidden categories keep their places.
            var moved = visible.makeIterator()
            let order = content.libraryCategories.compactMap { content.isHidden($0) ? $0 : moved.next() }
            settings.update { $0.content.setLibraryOrder(order) }
        }
    }

    private static func move(_ category: LibraryCategory, in list: inout [LibraryCategory], to destination: Int) {
        guard let source = list.firstIndex(of: category) else { return }
        list.remove(at: source)
        let index = destination > source ? destination - 1 : destination
        list.insert(category, at: min(max(index, 0), list.count))
    }

    fileprivate func toggleShown(_ category: LibraryCategory) {
        let settings = context.settings
        let isShown = peek { !settings.settings.content.isHidden(category) }
        settings.update { $0.content.setHidden(isShown, for: category) }
    }

    // MARK: Playlist drops

    /// Adds the songs, saying which were already in the playlist, as Add
    /// to Playlist does.
    private func drop(_ ids: [String], on playlist: Playlist) {
        let context = context
        if playlist.isFavorites {
            Task { await context.favorites.setFavorite(songIds: ids, isFavorite: true) }
            return
        }
        Task {
            let toasts = context.toasts
            do {
                let skipped = Set(try await context.playlists.add(songIds: ids, to: playlist.id))
                let name = ["name": playlist.name]
                if skipped.isSuperset(of: ids) {
                    toasts.show(.key("native.playlist.alreadyAdded", name), style: .info, systemImage: "checkmark.circle")
                } else if !skipped.isEmpty {
                    toasts.success("native.playlist.addedSkipped", name)
                } else {
                    toasts.success("native.playlist.added", name)
                }
            } catch {
                toasts.show(error: error, fallbackKey: "native.playlist.addFailed")
            }
        }
    }

    private func accepts(_ playlist: Playlist) -> Bool {
        playlist.isFavorites || playlist.isOwned(by: peek { context.session.account?.username })
    }

    // MARK: Artwork

    fileprivate func loadArtwork(for playlist: Playlist, into cell: MacSidebarCell) {
        artworkRequests[ObjectIdentifier(cell)]?.cancel()
        artworkRequests[ObjectIdentifier(cell)] = nil
        if playlist.isFavorites {
            cell.setArtwork(MacSidebarArtwork.favorites)
            return
        }
        cell.setArtwork(MacSidebarArtwork.placeholder)
        guard let coverArt = playlist.coverArt else { return }
        let loader = ArtworkLoader(artwork: context.artwork)
        artworkRequests[ObjectIdentifier(cell)] = loader.load(id: coverArt, size: .small) { [weak cell] image in
            cell?.setArtwork(image ?? MacSidebarArtwork.placeholder)
        }
    }
}

// MARK: - Outline

extension MacSidebarController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? MacSidebarNode else { return nodes.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? MacSidebarNode else { return nodes[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? MacSidebarNode)?.isHeader == true
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? MacSidebarNode)?.isHeader == true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? MacSidebarNode, case .section = node.kind else { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        MacSidebarRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? MacSidebarNode else { return nil }
        switch node.kind {
        case .libraryHeader, .playlistsHeader:
            let cell = reuse(MacSidebarHeaderCell.self) { MacSidebarHeaderCell() }
            cell.configure(node, showsDone: node.kind == .libraryHeader && isEditing) { [weak self] in
                self?.setEditing(false)
            }
            return cell
        case let .editCategory(category):
            let cell = reuse(MacSidebarEditCell.self) { MacSidebarEditCell() }
            cell.configure(node) { [weak self] in self?.toggleShown(category) }
            return cell
        case .section, .createPlaylist:
            let cell = reuse(MacSidebarCell.self) { MacSidebarCell() }
            if let playlist = node.playlist {
                cell.configure(title: node.title, symbol: nil)
                loadArtwork(for: playlist, into: cell)
            } else {
                artworkRequests[ObjectIdentifier(cell)]?.cancel()
                artworkRequests[ObjectIdentifier(cell)] = nil
                cell.configure(title: node.title, symbol: node.symbol)
            }
            return cell
        }
    }

    private func reuse<Cell: NSView>(_ type: Cell.Type, make: () -> Cell) -> Cell {
        let identifier = NSUserInterfaceItemIdentifier(String(describing: type))
        if let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? Cell { return cell }
        let cell = make()
        cell.identifier = identifier
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingSelection, let node = outlineView.item(atRow: outlineView.selectedRow) as? MacSidebarNode,
              case let .section(section) = node.kind else { return }
        let router = context.router
        if peek({ router.section }) != section { router.select(section: section) }
    }

    // MARK: Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let category = (item as? MacSidebarNode)?.category else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(category.rawValue, forType: Self.categoryType)
        return pasteboardItem
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: any NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        let pasteboard = info.draggingPasteboard
        let target = item as? MacSidebarNode
        if pasteboard.availableType(from: [Self.categoryType]) != nil {
            guard let library = node(.libraryHeader) else { return [] }
            if target === library, index != NSOutlineViewDropOnItemIndex { return .move }
            // Onto a category: in front of it.
            if let target, target.category != nil, let position = library.children.firstIndex(of: target) {
                outlineView.setDropItem(library, dropChildIndex: position)
                return .move
            }
            return []
        }
        if pasteboard.availableType(from: [Self.songsType]) != nil {
            guard let playlist = target?.playlist, index == NSOutlineViewDropOnItemIndex, accepts(playlist)
            else { return [] }
            return .copy
        }
        return []
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: any NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        let pasteboard = info.draggingPasteboard
        if let raw = pasteboard.string(forType: Self.categoryType), let category = LibraryCategory(rawValue: raw) {
            moveCategory(category, to: index)
            return true
        }
        guard let playlist = (item as? MacSidebarNode)?.playlist, accepts(playlist),
              let data = pasteboard.data(forType: Self.songsType),
              let transfer = try? JSONDecoder().decode(MacSongTransfer.self, from: data),
              !transfer.songIds.isEmpty
        else { return false }
        drop(transfer.songIds, on: playlist)
        return true
    }
}

// MARK: - Context menus

extension MacSidebarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        contextMenuOwner = nil
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? MacSidebarNode else { return }
        if node.kind == .libraryHeader, !isEditing {
            let item = NSMenuItem(
                title: peek { context.t("native.mac.sidebar.edit") },
                action: #selector(beginEditing),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
        } else if let playlist = node.playlist {
            let owner = MacPlaylistMenu(context: context, playlist: playlist)
            owner.fill(menu)
            contextMenuOwner = owner
        }
    }

    @objc private func beginEditing() {
        setEditing(true)
    }
}

// MARK: - Model

/// A row of the sidebar. Rows are rebuilt as the stores change; a row
/// equals the one it replaces, so the outline keeps its place.
final class MacSidebarNode: NSObject {
    enum Kind: Hashable {
        case section(SidebarSection)
        case libraryHeader
        case playlistsHeader
        case editCategory(LibraryCategory)
        case createPlaylist
    }

    let kind: Kind
    let title: String
    let symbol: String?
    var playlist: Playlist?
    var children: [MacSidebarNode] = []
    var isShown = true
    var doneTitle = ""

    init(_ kind: Kind, _ title: String, symbol: String? = nil) {
        self.kind = kind
        self.title = title
        self.symbol = symbol
    }

    var isHeader: Bool { kind == .libraryHeader || kind == .playlistsHeader }

    /// The library category the row moves.
    var category: LibraryCategory? {
        switch kind {
        case let .editCategory(category): category
        case let .section(section): LibraryCategory.allCases.first { $0.section == section }
        default: nil
        }
    }

    override func isEqual(_ object: Any?) -> Bool {
        (object as? MacSidebarNode)?.kind == kind
    }

    override var hash: Int { kind.hashValue }
}

extension LibraryCategory {
    var section: SidebarSection {
        switch self {
        case .artists: .artists
        case .songs: .songs
        case .albums: .albums
        case .genres: .genres
        case .radios: .radios
        case .downloads: .downloads
        }
    }
}

// MARK: - Views

/// Remembers the section selected as a click begins, so a click on the
/// selected row can return it to its root.
final class MacSidebarOutlineView: NSOutlineView {
    var onMouseDown: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}

/// Keeps the gray selection of a sidebar that does not have the keyboard,
/// as the iPad's.
private final class MacSidebarRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

/// A section's symbol, or a playlist's cover, and its name.
final class MacSidebarCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        addSubview(icon)
        addSubview(label)
        imageView = icon
        textField = label
        let side = Layout.sidebarArtworkSize
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: side),
            icon.heightAnchor.constraint(equalToConstant: side),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, symbol: String?) {
        label.stringValue = title
        icon.layer?.cornerRadius = 0
        if let symbol {
            icon.imageScaling = .scaleNone
            // As a SwiftUI sidebar draws a label's symbol.
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(textStyle: .body, scale: .large))
            icon.contentTintColor = .theme(.primary)
        }
    }

    func setArtwork(_ image: NSImage) {
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = nil
        icon.image = image === MacSidebarArtwork.favorites || image === MacSidebarArtwork.placeholder
            ? image : MacSidebarArtwork.boxed(image)
        icon.layer?.cornerRadius = Layout.artworkRadius(side: Layout.sidebarArtworkSize)
        icon.layer?.masksToBounds = true
    }
}

/// The Library and Playlists headings; Library's has Done while editing.
private final class MacSidebarHeaderCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let done = NSButton(title: "", target: nil, action: nil)
    private var onDone: (() -> Void)?

    init() {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        done.translatesAutoresizingMaskIntoConstraints = false
        done.bezelStyle = .inline
        done.isBordered = false
        done.controlSize = .small
        done.contentTintColor = .controlAccentColor
        done.target = self
        done.action = #selector(doneClicked)
        addSubview(label)
        addSubview(done)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            done.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ node: MacSidebarNode, showsDone: Bool, onDone: @escaping () -> Void) {
        label.stringValue = node.title
        done.title = node.doneTitle
        done.isHidden = !showsDone
        self.onDone = onDone
    }

    @objc private func doneClicked() {
        onDone?()
    }
}

/// A Library category while editing: a checkmark for the ones the sidebar
/// shows, its symbol and name, and the handle that drags it.
private final class MacSidebarEditCell: NSTableCellView {
    private let check = NSButton(title: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let handle = NSImageView()
    private var onToggle: (() -> Void)?

    init() {
        super.init(frame: .zero)
        check.isBordered = false
        check.imagePosition = .imageOnly
        check.target = self
        check.action = #selector(toggle)
        icon.contentTintColor = .theme(.primary)
        handle.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        handle.contentTintColor = .theme(.mutedForeground)
        handle.setAccessibilityElement(false)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        icon.setAccessibilityElement(false)
        let stack = NSStackView(views: [check, icon, label, NSView(), handle])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ node: MacSidebarNode, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        label.stringValue = node.title
        icon.image = node.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(textStyle: .body, scale: .large))
        let config = NSImage.SymbolConfiguration(textStyle: .title3)
        check.image = NSImage(
            systemSymbolName: node.isShown ? "checkmark.circle.fill" : "circle",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(config)
        check.contentTintColor = node.isShown ? .theme(.primary) : .theme(.mutedForeground)
        check.setAccessibilityLabel(node.title)
        check.setAccessibilityRole(.checkBox)
        check.setAccessibilityValue(node.isShown ? 1 : 0)
    }

    @objc private func toggle() {
        onToggle?()
    }
}

/// The library sync's progress while it runs, and the account.
private final class MacSidebarFooter: NSView {
    private let syncLabel = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()
    private let syncStack: NSStackView
    private let account: MacAccountBar

    init(context: AppContext) {
        account = MacAccountBar(context: context)
        syncStack = NSStackView(views: [syncLabel, progress])
        super.init(frame: .zero)
        syncLabel.font = .text(.caption)
        syncLabel.textColor = .secondaryLabelColor
        syncLabel.lineBreakMode = .byTruncatingTail
        progress.style = .bar
        progress.controlSize = .small
        progress.minValue = 0
        progress.maxValue = 1
        syncStack.orientation = .vertical
        syncStack.alignment = .leading
        syncStack.spacing = 6
        syncStack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        syncStack.setAccessibilityElement(true)
        syncStack.setAccessibilityRole(.progressIndicator)
        let stack = NSStackView(views: [syncStack, account])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            syncStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progress.widthAnchor.constraint(equalTo: syncStack.widthAnchor, constant: -32),
            account.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        let sync = context.sync
        let t = context.t
        observe { [weak self] in
            guard let self else { return }
            let text = sync.isSyncing ? SyncPhaseText.text(sync.phase, t, operation: sync.operation) : nil
            self.syncStack.isHidden = text == nil
            self.syncLabel.stringValue = text ?? ""
            self.syncStack.setAccessibilityLabel(text)
            if let fraction = sync.phase.fraction {
                self.progress.stopAnimation(nil)
                self.progress.isIndeterminate = false
                self.progress.doubleValue = fraction
            } else {
                self.progress.isIndeterminate = true
                if text != nil { self.progress.startAnimation(nil) } else { self.progress.stopAnimation(nil) }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// The favorites tile and the placeholder of a playlist without a cover.
@MainActor
enum MacSidebarArtwork {
    /// A playlist's cover in its square box: whole and centered with its own
    /// corners, the box's fill around a cover that is not square.
    static func boxed(_ image: NSImage) -> NSImage {
        let side = Layout.sidebarArtworkSize
        let radius = Layout.artworkRadius(side: side)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.tertiarySystemFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            let frame = ArtworkFit.frame(of: image.size, in: rect)
            let corner = ArtworkFit.cornerRadius(radius, for: frame)
            NSBezierPath(roundedRect: frame, xRadius: corner, yRadius: corner).addClip()
            image.draw(in: frame)
            return true
        }
    }

    static let favorites: NSImage = {
        let side = Layout.sidebarArtworkSize
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let path = NSBezierPath(
                roundedRect: rect,
                xRadius: Layout.artworkRadius(side: side),
                yRadius: Layout.artworkRadius(side: side)
            )
            path.addClip()
            NSGradient(
                starting: NSColor(red: 0.93, green: 0.28, blue: 0.44, alpha: 1),
                ending: NSColor(red: 0.74, green: 0.14, blue: 0.30, alpha: 1)
            )?.draw(in: rect, angle: -45)
            let config = NSImage.SymbolConfiguration(pointSize: side * 0.46, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let heart = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let size = heart.size
                heart.draw(in: NSRect(
                    x: (side - size.width) / 2, y: (side - size.height) / 2,
                    width: size.width, height: size.height
                ))
            }
            return true
        }
    }()

    static let placeholder: NSImage = {
        let side = Layout.sidebarArtworkSize
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.theme(.muted).setFill()
            NSBezierPath(rect: rect).fill()
            let config = NSImage.SymbolConfiguration(pointSize: side * 0.42, weight: .medium)
                .applying(.init(paletteColors: [.theme(.mutedForeground)]))
            if let symbol = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let size = symbol.size
                symbol.draw(in: NSRect(
                    x: (side - size.width) / 2, y: (side - size.height) / 2,
                    width: size.width, height: size.height
                ))
            }
            return true
        }
    }()
}

/// The 52-point strip above both columns: their pages start below it and
/// scroll beneath it, in a window and in full screen alike.
@MainActor
enum MacTopStrip {
    static func apply(to view: NSView) {
        var insets = view.additionalSafeAreaInsets
        let inherited = max(0, view.safeAreaInsets.top - insets.top)
        // The unified toolbar can report an inset taller than the strip.
        let target = MacToolbarLayout.height - inherited
        guard abs(insets.top - target) > 0.5 else { return }
        insets.top = target
        view.additionalSafeAreaInsets = insets
    }
}

import AonsokuKit
import AppKit
import QuartzCore

/// The full player's queue on a Mac, laid out like the iPad's: beside the
/// playback column in a wide window, under the playing song and the Shuffle
/// and Repeat buttons in a narrow one. The rows are one AppKit table with
/// the listening history, the songs the user queued (both with Clear) and
/// the rest of the album or playlist: a click selects, a double-click or
/// Return plays (a history song plays next, a queue row is jumped to),
/// Delete removes, rows drag to a new place in their section and a
/// right-click opens the song's menu, or Play, Add to Playlist and Remove
/// for several rows. It opens at what plays next and goes back there as
/// songs change until the user scrolls it or selects rows.
///
/// The table stays alive while hidden. Queue changes reach it on a later
/// turn of the main queue, never inside one of its own callbacks, and wait
/// while a drag or a menu runs.
final class MacQueuePanel: NSView {
    private let context: AppContext
    private let menus: MacSongMenu
    private let modeButtons: MacRevealView
    private let shuffle: MacQueueModeToggle
    private let repeatToggle: MacQueueModeToggle
    private let list = MacRevealView()
    private let fade = MacEdgeFadeView()
    private let scrollView = MacQueueScrollView()
    private let table = MacQueueTable()
    private var model = QueueListModel.empty
    private var pendingModel: QueueListModel?
    private var place = QueueListPlace()
    private var selection: Set<QueueListRowID> = []
    private var isDragging = false
    private var isMenuOpen = false
    private var isApplying = false
    private var positionTask: Task<Void, Never>?
    private var modelToken: ObservationToken?

    /// The compact layout's panel: the playing song's row and the mode
    /// buttons above the list, Repeat and Shuffle noted after it.
    var showsCurrentTrack = true {
        didSet {
            guard showsCurrentTrack != oldValue else { return }
            observeModel()
            needsLayout = true
        }
    }

    /// The height of the playing song's row (`max(64, metadata)`).
    var currentHeaderHeight: CGFloat = 64 {
        didSet { if currentHeaderHeight != oldValue { needsLayout = true } }
    }

    /// The queue page shows.
    private(set) var isActive = false

    init(context: AppContext) {
        self.context = context
        menus = MacSongMenu(context: context)
        modeButtons = MacRevealView()
        let player = context.player
        shuffle = MacQueueModeToggle(symbol: "shuffle") { player.toggleShuffle() }
        repeatToggle = MacQueueModeToggle(symbol: "repeat") { player.cycleRepeat() }
        super.init(frame: .zero)
        wantsLayer = true
        modeButtons.addSubview(shuffle)
        modeButtons.addSubview(repeatToggle)
        addSubview(modeButtons)
        addSubview(list)
        list.addSubview(fade)
        fade.top = 10
        fade.bottom = 28
        fade.addSubview(scrollView)
        scrollView.documentView = table
        scrollView.onUserScroll = { [weak self] in self?.place.isScrolled = true }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onReturn = { [weak self] in self?.playSelection() }
        table.onDelete = { [weak self] in self?.removeSelection() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        observeModes()
        observeModel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: Showing

    /// Shows the page or hides it. Each opening starts afresh at what plays
    /// next, with nothing selected.
    func setActive(_ active: Bool, animated: Bool) {
        let wasActive = isActive
        isActive = active
        if active, !wasActive { prepareForPresentation() }
        if showsCurrentTrack {
            modeButtons.reveal(active, animated: animated)
            list.reveal(active, animated: animated)
        } else {
            modeButtons.reveal(false, animated: false)
            list.reveal(true, animated: false)
        }
    }

    /// Goes back to what plays next before the page shows, so its first
    /// frame is already there.
    func prepareForPresentation() {
        place = QueueListPlace()
        selection = []
        applyPendingModel()
        table.deselectAll(nil)
        scrollView.alphaValue = 0
        position(force: true)
    }

    // MARK: Model

    private func observeModes() {
        let player = context.player
        let t = context.t
        observe { [weak self] in
            let isShuffle = player.isShuffleActive
            let repeatMode = player.repeatMode
            guard let self else { return }
            shuffle.update(
                title: t("shortcuts.playback.shuffle"), symbol: "shuffle", isOn: isShuffle,
                hint: t(isShuffle ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable")
            )
            let repeatHint = switch repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
            repeatToggle.update(
                title: t("shortcuts.playback.repeat"), symbol: repeatMode == .one ? "repeat.1" : "repeat",
                isOn: repeatMode != .off, hint: t(repeatHint)
            )
            needsLayout = true
        }
    }

    private func observeModel() {
        let player = context.player
        let history = context.history
        let showsModeNotes = showsCurrentTrack
        modelToken = MacObservation.start { [weak self] in
            let model = QueueListModel(
                queue: player.queue, history: history.songs, repeatMode: player.repeatMode,
                isShuffleActive: player.isShuffleActive, showsModeNotes: showsModeNotes
            )
            self?.modelChanged(model)
        }
    }

    private func modelChanged(_ new: QueueListModel) {
        pendingModel = new
        // Never inside the table's own callbacks or while it tracks a drag
        // or a menu: AppKit reports that as a reentrant operation.
        DispatchQueue.main.async { [weak self] in self?.applyPendingModel() }
    }

    private var isBusy: Bool { isDragging || isMenuOpen || isApplying }

    private func applyPendingModel() {
        guard let new = pendingModel, !isBusy else { return }
        pendingModel = nil
        isApplying = true
        defer { isApplying = false }
        let currentChanged = new.currentId != model.currentId
        model = new
        table.reloadData()
        let kept = currentChanged ? model.keptSelection(selection) : selection.filter { model.index(of: $0) != nil }
        selection = kept
        table.selectRowIndexes(IndexSet(kept.compactMap { model.index(of: $0) }), byExtendingSelection: false)
        if currentChanged || !place.isPositioned { position(force: false) }
    }

    /// Puts the opening anchor at the top, unless the user keeps a place.
    private func position(force: Bool) {
        positionTask?.cancel()
        positionTask = Task { [weak self] in
            // Once the table has laid out its rows for this change.
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            let follows = force || place.followsPlayback(hasSelection: !selection.isEmpty)
            if follows, let index = model.openingIndex {
                table.layoutSubtreeIfNeeded()
                let top = table.rect(ofRow: index).minY
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: top))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                place.notePositioned()
            }
            scrollView.alphaValue = 1
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        var top: CGFloat = 0
        if showsCurrentTrack {
            // The playing song's row, drawn by the player above this panel.
            top = currentHeaderHeight + 16
            let toggleHeight = max(shuffle.fittingSize.height, repeatToggle.fittingSize.height)
            let rowHeight = toggleHeight + 8 + 12
            modeButtons.isHidden = false
            modeButtons.frame = CGRect(x: 0, y: top, width: bounds.width, height: rowHeight)
            let widths = [shuffle.fittingSize.width, repeatToggle.fittingSize.width]
            let total = widths.reduce(0, +) + 10
            var x = (bounds.width - total) / 2
            for (toggle, width) in zip([shuffle, repeatToggle], widths) {
                toggle.frame = CGRect(x: x, y: 10, width: width, height: toggleHeight)
                x += width + 10
            }
            top += rowHeight
        } else {
            modeButtons.isHidden = true
        }
        list.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        fade.frame = list.bounds
        let width = scrollView.contentView.bounds.width
        if table.tableColumns.first?.width != width {
            table.tableColumns.first?.width = width
        }
        let viewport = scrollView.contentView.bounds.height
        if viewport != lastViewport {
            lastViewport = viewport
            if let index = model.items.firstIndex(of: .endSpacer) {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            }
        }
    }

    private var lastViewport: CGFloat = 0

    // MARK: Actions

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard row >= 0, let choice = model.row(at: row).map({ model.resolve([$0.id]) })?.first else { return }
        play(choice)
    }

    private func playSelection() {
        guard let first = model.resolve(selection).first else { return }
        play(first)
    }

    private func play(_ choice: QueueListChoice) {
        let song = switch choice {
        case let .history(_, song): song
        case let .entry(entry): entry.song
        }
        guard !context.player.refuseUnavailable(song.id) else { return }
        // What plays next is now somewhere else, so the list goes there
        // even when it was scrolled.
        place.isJumping = true
        let player = context.player
        switch choice {
        case let .history(_, song): player.playFromHistory(song)
        case let .entry(entry): player.play(entry: entry)
        }
    }

    private func removeSelection() {
        remove(selection)
    }

    /// Removes queued rows from the queue and history rows from the history.
    private func remove(_ ids: Set<QueueListRowID>) {
        let choices = model.resolve(ids)
        let entries = choices.compactMap { choice -> QueueEntry? in
            if case let .entry(entry) = choice { return entry }
            return nil
        }
        let historyIndexes = choices.compactMap { choice -> Int? in
            if case let .history(index, _) = choice { return index }
            return nil
        }
        let player = context.player
        let history = context.history
        selection = []
        table.deselectAll(nil)
        DispatchQueue.main.async {
            if !entries.isEmpty { player.remove(entries: entries) }
            for index in historyIndexes.sorted(by: >) { history.remove(at: index) }
        }
    }

    fileprivate func clear(_ section: QueueListSectionKind) {
        let player = context.player
        let history = context.history
        DispatchQueue.main.async {
            switch section {
            case .history: history.clear()
            case .user: player.remove(entries: peek { player.queue.userQueue })
            case .context: break
            }
        }
    }
}

/// An observation held by its token alone, so that a new one replaces the
/// last: the views' own `observe` keeps every token for their lifetime.
enum MacObservation {
    @MainActor
    static func start(_ apply: @escaping @MainActor () -> Void) -> ObservationToken {
        observe(apply)
    }
}

// MARK: - Table

extension MacQueuePanel: NSTableViewDataSource, NSTableViewDelegate {
    private static let rowHeight: CGFloat = 56

    func numberOfRows(in tableView: NSTableView) -> Int {
        model.items.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard model.items.indices.contains(row) else { return 1 }
        switch model.items[row] {
        case .song: return Self.rowHeight
        case let .header(kind):
            return headerSpacing(at: row) + MacQueueHeaderCell.height(hasSubtitle: kind == .context && model.sourceName != nil)
        case .openingAnchor: return 1
        case .note: return 32
        case .endSpacer:
            return max(model.endSpacerHeight(viewport: scrollView.contentView.bounds.height, rowHeight: Self.rowHeight), 1)
        }
    }

    /// The gap between sections, as the SwiftUI player's sidebar list had
    /// above a header that follows rows.
    private func headerSpacing(at row: Int) -> CGFloat {
        guard row > 0, model.items.indices.contains(row - 1) else { return 0 }
        switch model.items[row - 1] {
        case .song, .note: return 13
        default: return 0
        }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = model.items[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        model.row(at: row) != nil
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = tableView.makeView(withIdentifier: MacQueueRowView.identifier, owner: nil) as? MacQueueRowView
            ?? MacQueueRowView()
        view.identifier = MacQueueRowView.identifier
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = context.t
        switch model.items[row] {
        case let .song(item):
            let cell = tableView.makeView(withIdentifier: MacQueueSongCell.identifier, owner: nil) as? MacQueueSongCell
                ?? MacQueueSongCell(context: context)
            cell.configure(item.song, isMovable: item.isMovable)
            return cell
        case let .header(kind):
            let cell = tableView.makeView(withIdentifier: MacQueueHeaderCell.identifier, owner: nil) as? MacQueueHeaderCell
                ?? MacQueueHeaderCell()
            let subtitle = kind == .context ? model.sourceName.map { t("fullscreen.queueFromSource", ["source": $0]) } : nil
            cell.configure(
                title: t(kind.titleKey), subtitle: subtitle,
                clear: kind.hasClear ? t("generic.clear") : nil,
                topSpacing: headerSpacing(at: row)
            ) { [weak self] in self?.clear(kind) }
            return cell
        case let .note(note):
            let cell = tableView.makeView(withIdentifier: MacQueueNoteCell.identifier, owner: nil) as? MacQueueNoteCell
                ?? MacQueueNoteCell()
            cell.configure(title: t(note.titleKey), symbol: note.symbol, isEmpty: note == .empty)
            return cell
        case .openingAnchor, .endSpacer:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else { return }
        selection = Set(table.selectedRowIndexes.compactMap { model.row(at: $0)?.id })
    }

    // MARK: Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let item = model.row(at: row), item.isMovable else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(String(row), forType: MacQueueTable.rowType)
        return pasteboardItem
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet
    ) {
        isDragging = true
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        isDragging = false
        DispatchQueue.main.async { [weak self] in self?.applyPendingModel() }
    }

    private func draggedRows(_ info: NSDraggingInfo) -> [Int] {
        (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: MacQueueTable.rowType).flatMap(Int.init)
        }
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView, dropOperation == .above,
              let first = draggedRows(info).first, let section = model.row(at: first)?.section,
              model.acceptsDrop(of: section, at: row) else { return [] }
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
        row: Int, dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let move = model.move(rows: draggedRows(info), to: row) else { return false }
        let player = context.player
        // Applied after the drop returns, outside the table's callback.
        DispatchQueue.main.async {
            player.move(in: move.tier, from: move.source, to: move.destination)
        }
        return true
    }
}

// MARK: - Menu

extension MacQueuePanel: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        guard clicked >= 0, let clickedRow = model.row(at: clicked) else { return }
        // A right-click on a selected row acts on the selection.
        let ids: Set<QueueListRowID> = selection.contains(clickedRow.id) ? selection : [clickedRow.id]
        let choices = model.resolve(ids)
        let t = context.t
        let history = context.history
        let router = context.router
        var sections: [[NSMenuItem]] = []
        if choices.count == 1, let choice = choices.first {
            let play = MacMenuItem(t("options.play"), symbol: "play") { [weak self] in self?.play(choice) }
            switch choice {
            case let .history(index, song):
                sections.append([
                    play,
                    MacMenuItem(t("native.mac.queue.removeFromHistory"), symbol: "minus.circle") {
                        DispatchQueue.main.async { history.remove(at: index) }
                    },
                ])
                sections += menus.songItems(song)
            case let .entry(entry):
                sections.append([play])
                sections += menus.songItems(entry.song, menuContext: .queue(entry))
            }
        } else if let first = choices.first {
            var items: [NSMenuItem] = [
                MacMenuItem(t("options.play"), symbol: "play") { [weak self] in self?.play(first) },
            ]
            // Companion previews are not library songs.
            if !choices.contains(where: \.song.isCompanionPreview) {
                let songs = choices.map(\.song)
                items.append(MacMenuItem(t("options.playlist.add"), symbol: "text.badge.plus") {
                    router.present(.addToPlaylist(songs))
                })
            }
            if choices.contains(where: \.isEntry) {
                items.append(MacMenuItem(t("options.removeFromQueue"), symbol: "minus.circle") { [weak self] in
                    self?.remove(ids)
                })
            }
            if choices.contains(where: { !$0.isEntry }) {
                items.append(MacMenuItem(t("native.mac.queue.removeFromHistory"), symbol: "minus.circle") { [weak self] in
                    self?.remove(ids)
                })
            }
            sections.append(items)
            if !choices.contains(where: \.song.isCompanionPreview) {
                sections.append([menus.skipInShuffleItem(choices.map(\.song))])
            }
        }
        for section in sections where !section.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            section.forEach(menu.addItem)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        DispatchQueue.main.async { [weak self] in self?.applyPendingModel() }
    }
}

// MARK: - Views

/// The queue's scroll view, which notes the user's scrolling.
private final class MacQueueScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        autohidesScrollers = true
        // Posted for the user's scrolling only, not for the list's own.
        observer = NotificationCenter.default.addObserver(
            forName: NSScrollView.didLiveScrollNotification, object: self, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onUserScroll?() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        MainActor.assumeIsolated {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        super.scrollWheel(with: event)
    }
}

/// The table: Return plays and Delete removes.
private final class MacQueueTable: NSTableView {
    static let rowType = NSPasteboard.PasteboardType("top.realtvop.aonsoku.queue-row")
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("song"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        backgroundColor = .clear
        intercellSpacing = .zero
        style = .plain
        selectionHighlightStyle = .regular
        allowsMultipleSelection = true
        allowsEmptySelection = true
        floatsGroupRows = false
        usesAlternatingRowBackgroundColors = false
        gridStyleMask = []
        focusRingType = .none
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        registerForDraggedTypes([Self.rowType])
        setDraggingSourceOperationMask(.move, forLocal: true)
        draggingDestinationFeedbackStyle = .regular
        appearance = NSAppearance(named: .darkAqua)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            onReturn?()
        case 51, 117:
            onDelete?()
        default:
            super.keyDown(with: event)
        }
    }
}

/// A row that draws no group-row background.
private final class MacQueueRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("queue-row")

    override func drawBackground(in dirtyRect: NSRect) {}
}

/// A queue row with the iPad's look: cover, title and artist, the length,
/// and a handle on rows that move.
private final class MacQueueSongCell: NSTableCellView {
    /// Where the artwork and the headers' text start, as in the sidebar
    /// list of the SwiftUI player.
    static let leading: CGFloat = 24
    static let identifier = NSUserInterfaceItemIdentifier("queue-song")
    private let context: AppContext
    private let artwork: MacSongArtworkView
    private let title = MacLabel.make(font: PlatformFont.text(.body))
    private let explicit = MacSymbolView()
    private let heart = MacSymbolView()
    private let artist = MacLabel.make(font: PlatformFont.text(.subheadline))
    private let duration = MacLabel.make(font: MacLabel.digits(.subheadline, weight: .regular))
    private let handle = MacSymbolView()
    private var song: Song?
    private var isFavorite = false
    private var favoriteToken: ObservationToken?

    init(context: AppContext) {
        self.context = context
        artwork = MacSongArtworkView(context: context)
        super.init(frame: .zero)
        identifier = Self.identifier
        explicit.image = MacSymbol.image("e.square.fill", size: PlatformFont.text(.caption).pointSize)
        heart.image = MacSymbol.image("heart.fill", size: 8)
        handle.image = MacSymbol.image("line.3.horizontal", size: PlatformFont.text(.body).pointSize)
        for view in [artwork, title, explicit, heart, artist, duration, handle] { addSubview(view) }
        duration.alignment = .right
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func configure(_ song: Song, isMovable: Bool) {
        self.song = song
        artwork.show(song)
        title.stringValue = song.title
        explicit.isHidden = song.explicitStatus != .explicit
        artist.stringValue = song.artistLine
        duration.stringValue = song.duration > 0 ? Formatters.clock(TimeInterval(song.duration)) : ""
        duration.isHidden = song.duration <= 0
        handle.isHidden = !isMovable
        let favorites = context.favorites
        let player = context.player
        let id = song.id
        favoriteToken = MacObservation.start { [weak self] in
            let isFavorite = favorites.isFavorite(.song, id: id)
            let isAvailable = player.isSongAvailable(id)
            guard let self, self.song?.id == id else { return }
            self.isFavorite = isFavorite
            // A song that cannot start now is dimmed.
            for view in [artwork, title, explicit, heart, artist, duration] as [NSView] {
                view.alphaValue = isAvailable ? 1 : 0.5
            }
            heart.isHidden = !isFavorite
            needsLayout = true
        }
        let t = context.t
        explicit.setAccessibilityLabel(t("native.explicit"))
        heart.setAccessibilityLabel(t("table.columns.favorite"))
        setAccessibilityLabel([song.title, song.artistLine].joined(separator: ", "))
        needsLayout = true
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    /// White on the player's colors; the selection's own color on an
    /// emphasized selection.
    private func applyColors() {
        let emphasized = backgroundStyle == .emphasized
        let primary = emphasized ? NSColor.labelColor : NSColor.white
        title.textColor = primary
        artist.textColor = emphasized ? .labelColor : .white.withAlphaComponent(0.6)
        duration.textColor = emphasized ? .labelColor : .white.withAlphaComponent(0.5)
        explicit.contentTintColor = emphasized ? .labelColor : .white.withAlphaComponent(0.55)
        heart.contentTintColor = emphasized ? .labelColor : .systemRed
        handle.contentTintColor = emphasized ? .labelColor : .white.withAlphaComponent(0.4)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        // Artwork 24pt in, handles ending 22pt in, as the headers line up.
        var x: CGFloat = MacQueueSongCell.leading
        artwork.frame = CGRect(x: x, y: (height - 44) / 2, width: 44, height: 44)
        x += 44 + 12
        var trailing = bounds.width - 22
        if !handle.isHidden {
            let size = handle.intrinsicContentSize
            handle.frame = CGRect(x: trailing - size.width, y: (height - size.height) / 2, width: size.width, height: size.height)
            trailing -= size.width + 12
        }
        if !duration.isHidden {
            let size = duration.intrinsicContentSize
            duration.frame = CGRect(x: trailing - size.width, y: (height - size.height) / 2, width: size.width, height: size.height)
            trailing -= size.width + 12
        } else {
            trailing -= 8
        }
        let titleHeight = title.intrinsicContentSize.height
        let artistHeight = artist.intrinsicContentSize.height
        let top = (height - titleHeight - 1 - artistHeight) / 2
        var marks: [NSImageView] = []
        if !explicit.isHidden { marks.append(explicit) }
        if !heart.isHidden { marks.append(heart) }
        let marksWidth = marks.reduce(0) { $0 + $1.intrinsicContentSize.width + 4 }
        let titleWidth = min(title.intrinsicContentSize.width, max(trailing - x - marksWidth, 0))
        title.frame = CGRect(x: x, y: top, width: titleWidth, height: titleHeight)
        var markX = title.frame.maxX + 4
        for mark in marks {
            let size = mark.intrinsicContentSize
            mark.frame = CGRect(x: markX, y: top + (titleHeight - size.height) / 2, width: size.width, height: size.height)
            markX += size.width + 4
        }
        artist.frame = CGRect(x: x, y: top + titleHeight + 1, width: max(trailing - x, 0), height: artistHeight)
    }
}

/// A section's title, perhaps its source, and Clear.
private final class MacQueueHeaderCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("queue-header")
    private static let titleFont = PlatformFont.display(.inline)
    private static let subtitleFont = PlatformFont.text(.footnote)
    private let title = MacLabel.make(font: titleFont, color: .white)
    private let subtitle = MacLabel.make(font: subtitleFont, color: .white.withAlphaComponent(0.6))
    private let clear = MacTextButton()
    private var topSpacing: CGFloat = 0

    static func height(hasSubtitle: Bool) -> CGFloat {
        // A single line without the heading font's line gap, as SwiftUI sets it.
        let titleHeight = ceil(titleFont.ascender - titleFont.descender)
        let subtitleHeight = ceil(subtitleFont.ascender - subtitleFont.descender + subtitleFont.leading)
        return 8 + titleHeight + (hasSubtitle ? 1 + subtitleHeight : 0) + 8
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.setAccessibilityRole(.staticText)
        for view in [title, subtitle, clear] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func configure(title: String, subtitle: String?, clear: String?, topSpacing: CGFloat, onClear: @escaping () -> Void) {
        self.topSpacing = topSpacing
        self.title.stringValue = title
        self.subtitle.stringValue = subtitle ?? ""
        self.subtitle.isHidden = subtitle == nil
        self.clear.isHidden = clear == nil
        self.clear.setTitle(clear ?? "", font: PlatformFont.text(.subheadline, weight: .semibold),
                            color: .white.withAlphaComponent(0.7))
        self.clear.onPress = onClear
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let leading = MacQueueSongCell.leading
        let trailing = bounds.width - 22
        let clearSize = clear.isHidden ? .zero : clear.intrinsicContentSize
        let titleHeight = title.intrinsicContentSize.height
        let textWidth = max(trailing - leading - clearSize.width - 8, 0)
        let top = topSpacing + 8
        title.frame = CGRect(x: leading, y: top, width: textWidth, height: titleHeight)
        if !subtitle.isHidden {
            subtitle.frame = CGRect(x: leading, y: top + titleHeight + 1, width: textWidth, height: subtitle.intrinsicContentSize.height)
        }
        // On the title's baseline.
        let baseline = top + title.font!.ascender
        let clearFont = PlatformFont.text(.subheadline, weight: .semibold)
        clear.frame = CGRect(
            x: trailing - clearSize.width, y: baseline - clearFont.ascender,
            width: clearSize.width, height: clearSize.height
        )
    }
}

/// The queue's end, or Repeat and Shuffle.
private final class MacQueueNoteCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("queue-note")
    private let icon = MacSymbolView()
    private let label = MacLabel.make(font: PlatformFont.text(.footnote))

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        addSubview(icon)
        addSubview(label)
        icon.contentTintColor = .white.withAlphaComponent(0.5)
        label.textColor = .white.withAlphaComponent(0.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func configure(title: String, symbol: String?, isEmpty: Bool) {
        label.stringValue = title
        label.font = PlatformFont.text(.footnote, weight: isEmpty ? .regular : .medium)
        icon.image = symbol.flatMap { MacSymbol.image($0, size: PlatformFont.text(.footnote).pointSize, weight: .medium) }
        icon.isHidden = symbol == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let labelSize = label.intrinsicContentSize
        let iconSize = icon.isHidden ? .zero : icon.intrinsicContentSize
        let spacing: CGFloat = icon.isHidden ? 0 : 6
        let total = iconSize.width + spacing + labelSize.width
        var x = max((bounds.width - total) / 2, 0)
        if !icon.isHidden {
            icon.frame = CGRect(x: x, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
            x += iconSize.width + spacing
        }
        label.frame = CGRect(
            x: x, y: (bounds.height - labelSize.height) / 2,
            width: min(labelSize.width, bounds.width - x), height: labelSize.height
        )
    }
}

/// A borderless text button that dims while pressed.
final class MacTextButton: NSView {
    private let label = MacLabel.make(font: .systemFont(ofSize: 13))
    private var isPressed = false
    var onPress: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { label.intrinsicContentSize }

    func setTitle(_ title: String, font: NSFont, color: NSColor) {
        label.stringValue = title
        label.font = font
        label.textColor = color
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        label.frame = bounds
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        setPressed(true)
        var inside = true
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp { stop.pointee = true } else { setPressed(inside) }
        }
        setPressed(false)
        if inside { onPress?() }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        layer?.animate("opacity", to: Float(pressed ? 0.55 : 1), .spring(PlayerMotion.press))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { label.stringValue }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// Shuffle or Repeat as a capsule toggle at the top of what plays next:
/// black on white while on.
final class MacQueueModeToggle: NSView {
    private let icon = MacSymbolView()
    private let label = MacLabel.make(font: PlatformFont.text(.subheadline, weight: .semibold))
    private let capsule = CALayer()
    private let action: () -> Void
    private var isOn = false
    private var symbol = ""
    private var isPressed = false

    init(symbol: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(capsule)
        capsule.cornerCurve = .continuous
        addSubview(icon)
        addSubview(label)
        apply(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func update(title: String, symbol: String, isOn: Bool, hint: String) {
        label.stringValue = title
        if symbol != self.symbol {
            let image = MacSymbol.image(symbol, size: PlatformFont.text(.subheadline).pointSize, weight: .semibold)
            if !self.symbol.isEmpty, let image, !MacAnimation.reduceMotion {
                icon.setSymbolImage(image, contentTransition: .replace)
            } else {
                icon.image = image
            }
            self.symbol = symbol
        }
        toolTip = hint
        setAccessibilityHelp(hint)
        let changed = isOn != self.isOn
        self.isOn = isOn
        apply(animated: changed)
        invalidateIntrinsicContentSize()
    }

    override var fittingSize: NSSize {
        let labelSize = label.intrinsicContentSize
        let iconSize = icon.intrinsicContentSize
        let width = max(iconSize.width + 6 + labelSize.width + 32, 120)
        return NSSize(width: width, height: max(labelSize.height, iconSize.height) + 16)
    }

    override func layout() {
        super.layout()
        CALayer.performWithoutAnimation {
            capsule.frame = bounds
            capsule.cornerRadius = bounds.height / 2
        }
        let labelSize = label.intrinsicContentSize
        let iconSize = icon.intrinsicContentSize
        let total = iconSize.width + 6 + labelSize.width
        let x = (bounds.width - total) / 2
        icon.frame = CGRect(x: x, y: (bounds.height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
        label.frame = CGRect(x: x + iconSize.width + 6, y: (bounds.height - labelSize.height) / 2, width: labelSize.width, height: labelSize.height)
    }

    private func apply(animated: Bool) {
        let timing: MacAnimation = animated ? .easeInOut(0.25) : .none
        capsule.animate(
            "backgroundColor", to: NSColor.white.withAlphaComponent(isOn ? 0.92 : 0.12).cgColor, timing
        )
        let foreground: NSColor = isOn ? .black : .white
        label.textColor = foreground
        icon.contentTintColor = foreground
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        setPressed(true)
        var inside = true
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if event.type == .leftMouseUp { stop.pointee = true } else { setPressed(inside) }
        }
        setPressed(false)
        if inside { action() }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed, let layer else { return }
        isPressed = pressed
        layer.animate("transform", to: NSValue(caTransform3D: layer.transform(scale: pressed ? 0.95 : 1)), .spring(PlayerMotion.press))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityLabel() -> String? { label.stringValue }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

/// A song's small cover (`SongArtwork`) with a Companion preview's badge.
final class MacSongArtworkView: NSView {
    private let context: AppContext
    private let image = CALayer()
    private let placeholder = NSImageView()
    private let badge = CALayer()
    private let badgeSymbol = CALayer()
    private let badgeMask = CALayer()
    private var request: ArtworkRequest?
    private var coverId: String?
    private var imageSize: CGSize?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        image.contentsGravity = .resizeAspect
        image.masksToBounds = true
        image.cornerCurve = .continuous
        layer?.addSublayer(image)
        placeholder.imageScaling = .scaleNone
        addSubview(placeholder)
        badgeSymbol.mask = badgeMask
        badgeMask.contentsGravity = .resizeAspect
        badgeMask.contents = MacSymbol.image(CompanionSymbols.discovery, size: 64, weight: .semibold)
        badge.addSublayer(badgeSymbol)
        layer?.addSublayer(badge)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(_ song: Song) {
        let id = song.coverArtId(peek { context.trackCovers.policy })
        CALayer.performWithoutAnimation { badge.isHidden = !song.isCompanionPreview }
        guard id != coverId || request == nil else { return }
        coverId = id
        request?.cancel()
        setImage(nil)
        request = ArtworkLoader(artwork: context.artwork).load(id: id, size: .small) { [weak self] image in
            self?.setImage(image)
        }
    }

    private func setImage(_ platformImage: NSImage?) {
        let scale = window?.backingScaleFactor ?? 2
        CALayer.performWithoutAnimation {
            image.contents = platformImage.map { $0.layerContents(forContentsScale: $0.recommendedLayerContentsScale(scale)) }
        }
        imageSize = platformImage?.size
        needsLayout = true
        placeholder.isHidden = platformImage != nil
    }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        layer?.cornerRadius = Layout.artworkRadius(side: side)
        placeholder.image = MacSymbol.image("music.note", size: max(side * 0.3, 10), weight: .medium)
        placeholder.frame = bounds
        let diameter = min(max(side * 0.24, 14), 32)
        let padding = min(max(side * 0.04, 2), 10)
        CALayer.performWithoutAnimation {
            // A cover that is not square sits whole in the middle of the fill.
            let box = layer?.bounds ?? bounds
            let frame = ArtworkFit.frame(of: imageSize ?? box.size, in: box)
            image.frame = frame
            image.cornerRadius = ArtworkFit.cornerRadius(layer?.cornerRadius ?? 0, for: frame)
            badge.frame = CGRect(
                x: bounds.maxX - padding - diameter, y: bounds.maxY - padding - diameter,
                width: diameter, height: diameter
            )
            badge.cornerRadius = diameter / 2
            badgeSymbol.frame = badge.bounds
            badgeMask.frame = CGRect(
                x: diameter * 0.24, y: diameter * 0.24, width: diameter * 0.52, height: diameter * 0.52
            )
        }
    }

    private func applyColors() {
        CALayer.performWithoutAnimation {
            layer?.backgroundColor = resolved(.tertiarySystemFill)
            layer?.borderColor = resolved(.labelColor.withAlphaComponent(0.08))
            badge.backgroundColor = resolved(.theme(.primary))
            badgeSymbol.backgroundColor = resolved(.theme(.primaryForeground))
        }
        placeholder.contentTintColor = .tertiaryLabelColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }
}

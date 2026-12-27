import AonsokuKit
import UIKit

/// What played and what plays next, like the web queue, in one native
/// table: the listening history, then (compact) the playing song's row with
/// the cover's place, then the upcoming songs under a pinned header with
/// Shuffle and Repeat. Rows play on tap, move by dragging and leave with a
/// swipe. Released near the playing song, the list settles on it.
final class QueuePanelView: UIView, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private enum Row: Equatable {
        case history(index: Int, song: Song)
        case current
        case anchor
        case entry(QueueEntry, tier: QueueTier)
        case continueHeader
        case note(QueueListNote)
        case endSpacer

        var id: String {
            switch self {
            case let .history(index, _): "h\(index)"
            case .current: "current"
            case .anchor: "anchor"
            case let .entry(entry, _): "e\(entry.id)"
            case .continueHeader: "continue"
            case let .note(note): "n\(note.titleKey)"
            case .endSpacer: "end"
            }
        }
    }

    private enum Header: Equatable {
        case history
        case upcoming(title: String, subtitle: String?, clears: Bool, showsModes: Bool)
        case continuation(subtitle: String?)
    }

    private struct Section: Equatable {
        var header: Header?
        var rows: [Row]
    }

    private let context: AppContext
    private let fill: NowPlayingFillSource
    let tableView = UITableView(frame: .zero, style: .plain)
    private let historyPadding = UIView()
    private let fade = EdgeFadeMask(top: 24, bottom: 28)
    private var sections: [Section] = []
    private var currentSection: Int?
    private var snap = QueueSnapAnimation()
    private var pendingSnap: DispatchWorkItem?
    private var awaitingSettlement = false
    private var releasedAt: CFTimeInterval = 0
    private var movedAway = false
    private var sentFeedback = false
    private var settleLink: PlayerFrameLink!
    private var lastCurrentId: String?
    private var reorderState: ReorderState?
    private var pendingRebuild = false
    private lazy var reorderGesture: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleReorder(_:)))
        gesture.minimumPressDuration = 0
        gesture.allowableMovement = .greatestFiniteMagnitude
        gesture.delegate = self
        return gesture
    }()
    private var autoScrollLink: CADisplayLink?
    private var lastAutoScrollTimestamp: CFTimeInterval = 0
    struct RowsPresentation: Equatable {
        var offset: CGFloat
        var opacity: CGFloat
    }

    /// The compact page spring supplies the same presentation for existing
    /// and newly created rows, without moving the table or its artwork slot.
    var pageRowsPresentation: RowsPresentation? {
        didSet {
            if pageRowsPresentation != oldValue { updateRowPresentation() }
        }
    }

    private var rowsPresentation: RowsPresentation {
        pageRowsPresentation ?? RowsPresentation(offset: 0, opacity: !showsCurrentTrack || isActive ? 1 : 0)
    }

    /// The compact layout shows the playing song's row; the wide one rests
    /// on a row above the upcoming songs.
    var showsCurrentTrack = true {
        didSet {
            guard showsCurrentTrack != oldValue else { return }
            updateTopFade()
            updateRowPresentation()
            rebuild()
        }
    }

    /// The playing song's row keeps a place for the cover before its
    /// metadata; the low layout has the cover beside the queue instead.
    var keepsCurrentArtworkSlot = true {
        didSet {
            guard keepsCurrentArtworkSlot != oldValue else { return }
            updateTopFade()
            tableView.reloadData()
        }
    }

    /// Without the cover in it the row looks the same at rest as the title
    /// row that takes its place on the other pages, so it stays unfaded.
    private func updateTopFade() {
        fade.top = showsCurrentTrack ? (keepsCurrentArtworkSlot ? 24 : 8) : 0
        fade.update(bounds: bounds)
    }

    /// The queue page shows: snapping and row reveals run.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if !isActive {
                cancelSnap()
            } else {
                prepareForPresentation()
            }
            updateRowPresentation()
        }
    }

    /// The playing song's row, at least as tall as the cover's 64 points.
    var currentHeaderHeight: CGFloat = 64 {
        didSet {
            guard currentHeaderHeight != oldValue else { return }
            tableView.reloadData()
            if isPinned { prepareForPresentation() }
        }
    }

    /// The compact metadata in the playing song's row, owned by Now Playing.
    var currentMetadata: UIView? {
        didSet { tableView.reloadData() }
    }

    var onShowCover: (() -> Void)?
    /// The cover's place or the viewport moved.
    var onGeometryChange: (() -> Void)?

    init(context: AppContext, fill: NowPlayingFillSource) {
        self.context = context
        self.fill = fill
        super.init(frame: .zero)
        isOpaque = false
        clipsToBounds = true
        tableView.backgroundColor = .clear
        tableView.clipsToBounds = false
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.alwaysBounceVertical = true
        tableView.sectionHeaderTopPadding = 0
        tableView.estimatedRowHeight = 56
        tableView.estimatedSectionHeaderHeight = 60
        tableView.sectionHeaderHeight = UITableView.automaticDimension
        tableView.sectionFooterHeight = 0
        tableView.dataSource = self
        tableView.delegate = self
        tableView.addGestureRecognizer(reorderGesture)
        tableView.panGestureRecognizer.require(toFail: reorderGesture)
        if #available(iOS 26, *) {
            tableView.topEdgeEffect.isHidden = true
            tableView.bottomEdgeEffect.isHidden = true
        }
        tableView.register(QueueSongCell.self, forCellReuseIdentifier: "song")
        tableView.register(QueueCurrentCell.self, forCellReuseIdentifier: "current")
        tableView.register(QueueTextCell.self, forCellReuseIdentifier: "text")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "spacer")
        tableView.register(QueueHeaderView.self, forHeaderFooterViewReuseIdentifier: "header")
        tableView.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        historyPadding.backgroundColor = .clear
        addSubview(tableView)
        fade.apply(to: self)
        settleLink = PlayerFrameLink(view: tableView) { [weak self] in self?.watchSettlement() }
        observe { [weak self] in self?.rebuild() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let resized = tableView.frame.size != bounds.size
        tableView.frame = bounds.offsetBy(dx: 0, dy: rowsPresentation.offset)
        fade.update(bounds: bounds)
        if resized {
            tableView.reloadData()
            tableView.layoutIfNeeded()
            updateHistoryPadding()
        }
        onGeometryChange?()
    }

    // MARK: Model

    private func rebuild() {
        guard reorderState == nil else {
            pendingRebuild = true
            return
        }
        pendingRebuild = false
        let player = context.player
        let t = context.t
        let queue = player.queue
        let history = context.history.songs
        let repeatMode = player.repeatMode
        let shuffle = player.isShuffleActive
        let sourceSubtitle = queue.sourceName.map { t("fullscreen.queueFromSource", ["source": $0]) }
        let hasManual = !queue.userQueue.isEmpty
        let separateContinue = !showsCurrentTrack && hasManual && !queue.upNext.isEmpty

        var sections: [Section] = []
        if !history.isEmpty {
            // Oldest first, ending right above what plays now.
            let rows = history.enumerated().reversed().map { Row.history(index: $0.offset, song: $0.element) }
            sections.append(Section(header: .history, rows: rows))
        }
        sections.append(Section(header: nil, rows: [showsCurrentTrack ? .current : .anchor]))
        var upcoming: [Row] = queue.userQueue.map { .entry($0, tier: .user) }
        if !separateContinue, !queue.upNext.isEmpty {
            if hasManual { upcoming.append(.continueHeader) }
            upcoming += queue.upNext.map { .entry($0, tier: .context) }
        }
        if queue.remainingCount == 0 { upcoming.append(.note(.empty)) }
        if showsCurrentTrack, repeatMode != .off { upcoming.append(.note(.repeating(one: repeatMode == .one))) }
        if showsCurrentTrack, shuffle { upcoming.append(.note(.shuffling)) }
        if !separateContinue { upcoming.append(.endSpacer) }
        sections.append(Section(
            header: .upcoming(
                title: t(hasManual ? "fullscreen.queue" : "fullscreen.queueContinue"),
                subtitle: hasManual ? nil : sourceSubtitle, clears: hasManual, showsModes: showsCurrentTrack
            ),
            rows: upcoming
        ))
        if separateContinue {
            sections.append(Section(
                header: .continuation(subtitle: sourceSubtitle),
                rows: queue.upNext.map { .entry($0, tier: .context) } + [.endSpacer]
            ))
        }
        _ = context.favorites.revision
        let currentId = queue.current?.id
        apply(sections)
        if currentId != lastCurrentId {
            lastCurrentId = currentId
            // The playing song moved on: the list goes with it while it
            // rested there.
            if snap.rest == .current, !tableView.isTracking, !tableView.isDecelerating { prepareForPresentation() }
        }
    }

    private func apply(_ next: [Section]) {
        guard next != sections else { return }
        let previous = sections
        sections = next
        currentSection = next.firstIndex { $0.rows.contains(.current) || $0.rows.contains(.anchor) }
        // Rows that only left keep their place and slide out; anything else
        // reloads in place.
        if previous.count == next.count, zip(previous, next).allSatisfy({ $0.header == $1.header }) {
            var deletions: [IndexPath] = []
            var onlyRemovals = true
            for (section, pair) in zip(previous, next).enumerated() {
                let old = pair.0.rows.map(\.id)
                let new = pair.1.rows.map(\.id)
                guard old != new else { continue }
                let kept = old.filter { new.contains($0) }
                if kept != new {
                    onlyRemovals = false
                    break
                }
                for (row, id) in old.enumerated() where !new.contains(id) {
                    deletions.append(IndexPath(row: row, section: section))
                }
            }
            if onlyRemovals, !deletions.isEmpty, window != nil {
                tableView.performBatchUpdates {
                    tableView.deleteRows(at: deletions, with: .fade)
                } completion: { [weak self] _ in self?.afterUpdate() }
                reconfigureVisibleRows()
                return
            }
        }
        tableView.reloadData()
        afterUpdate()
    }

    private func reconfigureVisibleRows() {
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard let cell = tableView.cellForRow(at: indexPath) else { continue }
            configure(cell, at: indexPath)
        }
    }

    private func afterUpdate() {
        tableView.layoutIfNeeded()
        updateHistoryPadding()
        onGeometryChange?()
    }

    private func row(at indexPath: IndexPath) -> Row? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].rows.indices.contains(indexPath.row) else { return nil }
        return sections[indexPath.section].rows[indexPath.row]
    }

    private var remainingCount: Int { peek { context.player.queue.remainingCount } }

    // MARK: Geometry

    /// The playing song's row (compact) or the resting row above the
    /// upcoming songs (wide), in the table's content.
    private var anchorRect: CGRect? {
        guard let currentSection else { return nil }
        let rect = tableView.rectForRow(at: IndexPath(row: 0, section: currentSection))
        guard !rect.isEmpty else { return nil }
        return showsCurrentTrack ? rect.insetBy(dx: 0, dy: 8) : rect
    }

    private var restingInset: CGFloat { showsCurrentTrack ? 8 : 0 }

    private var anchors: QueueScrollAnchors? {
        guard let anchorRect else { return nil }
        return QueueScrollAnchors(
            header: anchorRect, viewportHeight: tableView.bounds.height,
            contentHeight: tableView.contentSize.height,
            topInset: tableView.adjustedContentInset.top, bottomInset: tableView.adjustedContentInset.bottom,
            hasHistory: sections.first?.header == .history, appliedHistoryPadding: historyPadding.frame.height,
            restingInset: restingInset, hasUpcomingAnchor: showsCurrentTrack
        )
    }

    /// The playing song's row in the viewport, from the table's top left.
    var currentRowFrame: CGRect? {
        guard showsCurrentTrack, let anchorRect else { return nil }
        return anchorRect.offsetBy(dx: -tableView.bounds.minX, dy: -tableView.bounds.minY)
    }

    /// Whether any of the playing song's row shows.
    var isCurrentRowVisible: Bool {
        guard let frame = currentRowFrame else { return false }
        return frame.intersects(CGRect(origin: .zero, size: tableView.bounds.size))
    }

    /// The playing song's row rests at the top of the list.
    var isPinned: Bool {
        guard let frame = currentRowFrame else { return false }
        return abs(frame.minY - tableView.adjustedContentInset.top - restingInset) <= 1
            && !tableView.isDragging && !tableView.isDecelerating && !snap.isAnimating
    }

    /// Back to the playing song at the top, at once, so the first frame
    /// that shows the queue is already there.
    func prepareForPresentation() {
        cancelSnap()
        tableView.layoutIfNeeded()
        updateHistoryPadding()
        guard let anchorRect else { return }
        let target = anchorRect.minY - restingInset - tableView.adjustedContentInset.top
        let maximum = max(
            tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height,
            -tableView.adjustedContentInset.top
        )
        tableView.setContentOffset(CGPoint(x: 0, y: min(max(target, -tableView.adjustedContentInset.top), maximum)), animated: false)
        snap.rest = .current
        onGeometryChange?()
    }

    /// Room above a short history, so the playing song can rest below the
    /// viewport while the history shows.
    private func updateHistoryPadding() {
        guard !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating, !snap.isAnimating else { return }
        let padding = anchors?.historyPadding ?? 0
        guard abs(padding - historyPadding.frame.height) > 0.5 else { return }
        let wasPinned = abs(tableView.contentOffset.y - (anchors?.current ?? 0)) < 1
        historyPadding.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: padding)
        tableView.tableHeaderView = padding > 0 ? historyPadding : nil
        tableView.layoutIfNeeded()
        // Space added above the resting row keeps it where it was.
        if wasPinned { prepareForPresentation() }
    }

    // MARK: Snapping

    @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
        guard isActive else { return }
        switch pan.state {
        case .began:
            cancelSnap()
            awaitingSettlement = false
            movedAway = false
            sentFeedback = false
        case .changed:
            guard let anchors else { return }
            let offset = tableView.contentOffset.y
            let distance = abs(anchors.nearest(to: offset) - offset)
            if distance > 18 { movedAway = true }
            if movedAway, distance < 6 { feedback() }
        case .ended:
            releasedAt = CACurrentMediaTime()
            awaitingSettlement = true
            settleLink.isEnabled = true
            // A slow release settles at once; a fling keeps its momentum and
            // is considered once it stops.
            if abs(pan.velocity(in: tableView).y) < 650 {
                let work = DispatchWorkItem { [weak self] in
                    self?.awaitingSettlement = false
                    self?.snapIfClose()
                }
                pendingSnap = work
                DispatchQueue.main.async(execute: work)
            }
        case .cancelled, .failed:
            pendingSnap?.cancel()
            awaitingSettlement = false
        default:
            break
        }
    }

    private func watchSettlement() {
        guard awaitingSettlement, isActive else {
            settleLink.isEnabled = snap.isAnimating
            if snap.isAnimating { advanceSnap() }
            return
        }
        if tableView.isTracking || tableView.isDragging || tableView.isDecelerating {
            releasedAt = CACurrentMediaTime()
        } else if CACurrentMediaTime() - releasedAt > 0.08 {
            awaitingSettlement = false
            snapIfClose()
        }
        if snap.isAnimating { advanceSnap() }
    }

    private func snapIfClose() {
        guard isActive, !tableView.isTracking, !snap.isAnimating, let anchors else { return }
        let offset = tableView.contentOffset.y
        guard let target = anchors.snapTarget(for: offset, from: snap.rest), abs(target - offset) > 0.75 else {
            snap.rest = anchors.rest(at: offset)
            updateHistoryPadding()
            return
        }
        snap.rest = anchors.rest(at: target)
        // Stop native deceleration before taking the offset over.
        tableView.setContentOffset(tableView.contentOffset, animated: false)
        if UIAccessibility.isReduceMotionEnabled {
            tableView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        } else {
            snap.start(from: offset, to: target)
            settleLink.isEnabled = true
        }
        feedback()
    }

    private func advanceSnap() {
        guard !tableView.isTracking, !tableView.isDragging else { return cancelSnap() }
        let (offset, finished) = snap.offset()
        tableView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        if finished {
            snap.cancel()
            updateHistoryPadding()
            onGeometryChange?()
        }
    }

    private func cancelSnap() {
        pendingSnap?.cancel()
        pendingSnap = nil
        snap.cancel()
        awaitingSettlement = false
        settleLink.isEnabled = false
    }

    private func feedback() {
        guard !sentFeedback else { return }
        sentFeedback = true
        context.haptic(.selection)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        onGeometryChange?()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onGeometryChange?()
    }

    // MARK: Reveal

    private func updateRowPresentation() {
        let presentation = rowsPresentation
        UIView.performWithoutAnimation {
            // Move the rendered table contents before the viewport clips
            // them. UIKit still lays out and reuses cells at their own positions.
            tableView.frame = bounds.offsetBy(dx: 0, dy: presentation.offset)
            for cell in tableView.visibleCells {
                if let current = cell as? QueueCurrentCell {
                    current.compensateForTableOffset(presentation.offset)
                } else {
                    apply(presentation, to: cell.contentView)
                }
            }
            for section in sections.indices {
                tableView.headerView(forSection: section)?.alpha = presentation.opacity
            }
        }
    }

    private func apply(_ presentation: RowsPresentation, to view: UIView) {
        view.alpha = presentation.opacity
        view.isUserInteractionEnabled = isActive
        view.accessibilityElementsHidden = !isActive
    }

    struct DepartureSnapshot {
        let view: UIView
        let frame: CGRect
        let tracksArtwork: Bool
    }

    /// Captures the whole visible queue list for a Wide <-> Compact rotation
    /// crossfade before `showsCurrentTrack` rebuilds the table.
    func snapshotForRotation() -> UIView? {
        guard reorderState == nil, !bounds.isEmpty else { return nil }
        return resizableSnapshotView(from: bounds, afterScreenUpdates: false, withCapInsets: .zero)
    }

    /// Captures the leaving queue before it hides: when pinned at the current
    /// track, only the upcoming rows below it (which follow the expanding cover
    /// down); otherwise the whole visible list so unpinned exits still fade.
    func snapshotForDeparture(hidingCurrentMetadata: () -> Void) -> DepartureSnapshot? {
        guard reorderState == nil, !bounds.isEmpty else { return nil }
        if isPinned, let row = currentRowFrame {
            let top = row.maxY + 8
            let frame = CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(bounds.maxY - top, 0))
            guard !frame.isEmpty,
                  let snapshot = resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
            else { return nil }
            return DepartureSnapshot(view: snapshot, frame: frame, tracksArtwork: true)
        }
        let needsUpdate = isCurrentRowVisible
        if needsUpdate { hidingCurrentMetadata() }
        guard let snapshot = resizableSnapshotView(from: bounds, afterScreenUpdates: needsUpdate, withCapInsets: .zero)
        else { return nil }
        return DepartureSnapshot(view: snapshot, frame: bounds, tracksArtwork: false)
    }

    // MARK: Data source

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let row = row(at: indexPath) else { return UITableViewCell() }
        let identifier = switch row {
        case .history, .entry: "song"
        case .current: "current"
        case .continueHeader, .note: "text"
        case .anchor, .endSpacer: "spacer"
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: identifier, for: indexPath)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        configure(cell, at: indexPath)
        return cell
    }

    private func configure(_ cell: UITableViewCell, at indexPath: IndexPath) {
        guard let row = row(at: indexPath) else { return }
        switch row {
        case let .history(_, song):
            (cell as? QueueSongCell)?.configure(song: song, movable: false, context: context)
            apply(rowsPresentation, to: cell.contentView)
        case let .entry(entry, _):
            (cell as? QueueSongCell)?.configure(song: entry.song, movable: true, context: context)
            apply(rowsPresentation, to: cell.contentView)
        case .current:
            if let cell = cell as? QueueCurrentCell {
                cell.compensateForTableOffset(rowsPresentation.offset)
                cell.configure(
                    metadata: currentMetadata, height: currentHeaderHeight,
                    keepsArtworkSlot: keepsCurrentArtworkSlot,
                    label: context.t("fullscreen.playing")
                ) { [weak self] in self?.onShowCover?() }
            }
        case .continueHeader:
            let subtitle = peek { context.player.queue.sourceName }
                .map { context.t("fullscreen.queueFromSource", ["source": $0]) }
            (cell as? QueueTextCell)?.configureHeader(title: context.t("fullscreen.queueContinue"), subtitle: subtitle)
            apply(rowsPresentation, to: cell.contentView)
        case let .note(note):
            (cell as? QueueTextCell)?.configureNote(title: context.t(note.titleKey), symbol: note.symbol)
            apply(rowsPresentation, to: cell.contentView)
        case .anchor, .endSpacer:
            cell.isAccessibilityElement = false
            cell.accessibilityElementsHidden = true
        }
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let row = row(at: indexPath) else { return 0 }
        switch row {
        case .history, .entry: return 56
        case .current: return currentHeaderHeight + 16
        case .anchor: return 1
        case .endSpacer:
            let header = showsCurrentTrack ? currentHeaderHeight + 16 + 80 : 20
            return max(tableView.bounds.height - header - CGFloat(remainingCount) * 56, 0)
        case .continueHeader, .note: return UITableView.automaticDimension
        }
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let kind = sections[section].header,
              let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "header") as? QueueHeaderView
        else { return nil }
        let t = context.t
        let player = context.player
        let fadesBelow = !showsCurrentTrack
        switch kind {
        case .history:
            let history = context.history
            header.configure(
                fill: fill, title: t("fullscreen.queueHistory"), subtitle: nil,
                clear: (t("generic.clear"), { history.clear() }), modes: nil, fadesBelow: fadesBelow
            )
        case let .upcoming(title, subtitle, clears, showsModes):
            header.configure(
                fill: fill, title: title, subtitle: subtitle,
                clear: clears ? (t("generic.clear"), {
                    player.remove(entries: peek { player.queue.userQueue })
                }) : nil,
                modes: showsModes ? context : nil, fadesBelow: fadesBelow
            )
        case let .continuation(subtitle):
            header.configure(
                fill: fill, title: t("fullscreen.queueContinue"), subtitle: subtitle, clear: nil, modes: nil,
                fadesBelow: fadesBelow
            )
        }
        header.alpha = rowsPresentation.opacity
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        sections[section].header == nil ? 0 : UITableView.automaticDimension
    }

    // MARK: Actions

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard let row = row(at: indexPath) else { return }
        switch row {
        case let .history(_, song): context.player.playFromHistory(song)
        case let .entry(entry, _):
            guard !context.player.refuseUnavailable(entry.song.id) else { return }
            context.player.play(entry: entry)
        default: break
        }
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard pageRowsPresentation == nil else { return false }
        return switch row(at: indexPath) {
        case .history, .entry: true
        default: false
        }
    }

    func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard case let .entry(entry, _) = row(at: indexPath) else { return nil }
        let context = context
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: PlayerMenus.song(entry.song, place: .queue(entry), context: context))
        }
    }

    func tableView(
        _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard case let .entry(entry, _) = row(at: indexPath) else { return nil }
        let player = context.player
        let remove = UIContextualAction(style: .destructive, title: context.t("options.removeFromQueue")) { _, _, done in
            player.remove(entries: [entry])
            done(true)
        }
        remove.image = UIImage(systemName: "minus.circle")
        return UISwipeActionsConfiguration(actions: [remove])
    }

    func tableView(
        _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        UISwipeActionsConfiguration(actions: [])
    }

    // MARK: Moving

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.alpha = reorderState?.currentIndexPath == indexPath ? 0 : 1
    }

    /// The rows of `tier` in a section, with their index paths.
    private func tierRows(_ tier: QueueTier, in section: Int) -> [Int] {
        sections[section].rows.indices.filter {
            if case let .entry(_, rowTier) = sections[section].rows[$0] { return rowTier == tier }
            return false
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === reorderGesture else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        guard pageRowsPresentation == nil, reorderState == nil,
              !tableView.isDragging, !tableView.isDecelerating else { return false }
        let point = gestureRecognizer.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point),
              case .entry = row(at: indexPath),
              let cell = tableView.cellForRow(at: indexPath) as? QueueSongCell
        else { return false }
        return cell.isPointInHandle(gestureRecognizer.location(in: cell))
    }

    @objc private func handleReorder(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            beginReorder(gesture)
        case .changed:
            guard let state = reorderState else { return }
            let halfHeight = state.floatingView.bounds.height / 2
            let rawY = gesture.location(in: self).y - state.touchOffsetY
            let clampedY = min(max(rawY, halfHeight), max(bounds.height - halfHeight, halfHeight))
            state.floatingView.center.y = clampedY
            updateReorderTarget()
        case .ended, .cancelled, .failed:
            endReorder()
        default:
            break
        }
    }

    private func beginReorder(_ gesture: UILongPressGestureRecognizer) {
        let pointInTable = gesture.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: pointInTable),
              case let .entry(_, tier) = row(at: indexPath),
              let cell = tableView.cellForRow(at: indexPath)
        else { return }
        let rows = tierRows(tier, in: indexPath.section)
        guard let minRow = rows.first, let maxRow = rows.last else { return }

        let floatingView = makeFloatingRowView(for: cell)
        addSubview(floatingView)
        cell.alpha = 0

        let touchY = gesture.location(in: self).y
        reorderState = ReorderState(
            tier: tier,
            section: indexPath.section,
            initialIndexPath: indexPath,
            currentIndexPath: indexPath,
            minRow: minRow,
            maxRow: maxRow,
            floatingView: floatingView,
            touchOffsetY: touchY - floatingView.center.y
        )

        UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            floatingView.transform = CGAffineTransform(scaleX: 1.015, y: 1.015)
        }
        context.haptic(.selection)
        startAutoScroll()
    }

    private func makeFloatingRowView(for cell: UITableViewCell) -> UIView {
        let cellFrame = convert(cell.frame, from: tableView)
        let container = UIView(frame: cellFrame)
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = 0.28
        container.layer.shadowRadius = 14
        container.layer.shadowOffset = CGSize(width: 0, height: 6)

        let chrome = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        chrome.frame = container.bounds
        chrome.layer.cornerRadius = 10
        chrome.layer.cornerCurve = .continuous
        chrome.clipsToBounds = true

        let tint = UIView(frame: chrome.bounds)
        tint.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        chrome.contentView.addSubview(tint)

        if let snapshot = cell.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = chrome.bounds
            chrome.contentView.addSubview(snapshot)
        }

        container.addSubview(chrome)
        return container
    }

    private func updateReorderTarget() {
        guard let state = reorderState else { return }
        let centerInTable = tableView.convert(state.floatingView.center, from: self)
        let targetRow: Int
        if let hit = tableView.indexPathForRow(at: centerInTable) {
            if hit.section < state.section {
                targetRow = state.minRow
            } else if hit.section > state.section {
                targetRow = state.maxRow
            } else {
                targetRow = min(max(hit.row, state.minRow), state.maxRow)
            }
        } else {
            let firstRect = tableView.rectForRow(at: IndexPath(row: state.minRow, section: state.section))
            let lastRect = tableView.rectForRow(at: IndexPath(row: state.maxRow, section: state.section))
            if centerInTable.y < firstRect.minY {
                targetRow = state.minRow
            } else if centerInTable.y > lastRect.maxY {
                targetRow = state.maxRow
            } else {
                return
            }
        }

        guard targetRow != state.currentIndexPath.row else { return }
        let destination = IndexPath(row: targetRow, section: state.section)
        var moved = sections[state.section].rows
        moved.insert(moved.remove(at: state.currentIndexPath.row), at: destination.row)
        sections[state.section].rows = moved
        tableView.moveRow(at: state.currentIndexPath, to: destination)
        reorderState?.currentIndexPath = destination
        tableView.cellForRow(at: destination)?.alpha = 0
        context.haptic(.selection)
    }

    private func endReorder() {
        stopAutoScroll()
        guard let state = reorderState else { return }
        reorderState = nil

        if state.currentIndexPath != state.initialIndexPath {
            let from = state.initialIndexPath.row - state.minRow
            let to = state.currentIndexPath.row - state.minRow
            // As `Array.move(fromOffsets:toOffset:)` takes it.
            context.player.move(in: state.tier, from: IndexSet(integer: from), to: to > from ? to + 1 : to)
        }

        let targetRect = convert(tableView.rectForRow(at: state.currentIndexPath), from: tableView)
        UIView.animate(
            withDuration: 0.16,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseOut],
            animations: {
                state.floatingView.transform = .identity
                state.floatingView.center = CGPoint(x: targetRect.midX, y: targetRect.midY)
                state.floatingView.layer.shadowOpacity = 0
            },
            completion: { [weak self] _ in
                self?.tableView.cellForRow(at: state.currentIndexPath)?.alpha = 1
                state.floatingView.removeFromSuperview()
                if self?.pendingRebuild == true {
                    self?.rebuild()
                }
            }
        )
    }

    private func startAutoScroll() {
        stopAutoScroll()
        lastAutoScrollTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(autoScrollStep(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollLink = link
    }

    private func stopAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
    }

    @objc private func autoScrollStep(_ link: CADisplayLink) {
        guard let state = reorderState else {
            stopAutoScroll()
            return
        }
        let dt = min(max(link.timestamp - lastAutoScrollTimestamp, 0), 0.05)
        lastAutoScrollTimestamp = link.timestamp

        let edgeZone: CGFloat = 56
        let maxSpeed: CGFloat = 480
        let y = state.floatingView.center.y
        var velocity: CGFloat = 0
        if y < edgeZone {
            velocity = -maxSpeed * (1 - max(y, 0) / edgeZone)
        } else if y > bounds.height - edgeZone {
            velocity = maxSpeed * (1 - max(bounds.height - y, 0) / edgeZone)
        }
        guard velocity != 0 else { return }

        let minOffset = -tableView.adjustedContentInset.top
        let maxOffset = max(minOffset, tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
        let nextOffset = min(max(tableView.contentOffset.y + velocity * CGFloat(dt), minOffset), maxOffset)
        guard nextOffset != tableView.contentOffset.y else { return }
        tableView.contentOffset.y = nextOffset
        updateReorderTarget()
    }

    private struct ReorderState {
        let tier: QueueTier
        let section: Int
        let initialIndexPath: IndexPath
        var currentIndexPath: IndexPath
        let minRow: Int
        let maxRow: Int
        let floatingView: UIView
        let touchOffsetY: CGFloat
    }
}

/// The compact queue's 380ms ease to an anchor, driven a frame at a time so
/// the cover and the metadata keep step with the rows.
private struct QueueSnapAnimation {
    var rest: QueueScrollAnchors.Rest = .current
    private var start: CGFloat = 0
    private var target: CGFloat = 0
    private var startedAt: CFTimeInterval?

    var isAnimating: Bool { startedAt != nil }

    mutating func start(from offset: CGFloat, to target: CGFloat) {
        start = offset
        self.target = target
        startedAt = CACurrentMediaTime()
    }

    func offset() -> (CGFloat, Bool) {
        guard let startedAt else { return (target, true) }
        let progress = CGFloat((CACurrentMediaTime() - startedAt) / 0.38)
        let eased = QueueScrollAnchors.easedProgress(progress)
        return (start + (target - start) * eased, progress >= 1)
    }

    mutating func cancel() {
        startedAt = nil
    }
}

// MARK: - Cells

/// A queue row: the cover, the title with the explicit and favorite marks,
/// the artist, and a handle on rows that move.
private final class QueueSongCell: UITableViewCell {
    private var cover: PlayerCoverView?
    private let title = UILabel()
    private let explicit = UIImageView(image: UIImage(systemName: "e.square.fill"))
    private let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
    private let subtitle = UILabel()
    private let handle = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
    private var songId: String?
    private var token: ObservationToken?
    private weak var favorites: FavoritesStore?
    private weak var player: PlayerStore?
    /// A song that cannot start now is dimmed.
    private var isAvailable = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        title.font = PlatformFont.text(.body)
        title.textColor = .white
        title.adjustsFontForContentSizeCategory = true
        contentView.addSubview(title)
        explicit.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: PlatformFont.text(.caption))
        explicit.tintColor = .secondaryLabel
        contentView.addSubview(explicit)
        heart.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 8)
        heart.tintColor = .systemRed
        contentView.addSubview(heart)
        subtitle.font = PlatformFont.text(.subheadline)
        subtitle.textColor = UIColor.white.withAlphaComponent(0.6)
        subtitle.adjustsFontForContentSizeCategory = true
        contentView.addSubview(subtitle)
        handle.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        handle.contentMode = .center
        handle.tintColor = UIColor.white.withAlphaComponent(0.4)
        contentView.addSubview(handle)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        updateAlpha()
    }

    private func updateAlpha() {
        for view in contentView.subviews {
            view.alpha = (isHighlighted ? 0.6 : 1) * (isAvailable || view === handle ? 1 : 0.5)
        }
    }

    func configure(song: Song, movable: Bool, context: AppContext) {
        if cover == nil {
            let cover = PlayerCoverView(loader: ArtworkLoader(artwork: context.artwork), size: .small)
            cover.clipsToBounds = true
            cover.layer.cornerRadius = PlayerArtworkGeometry.cornerRadius(side: 44)
            cover.layer.cornerCurve = .continuous
            contentView.addSubview(cover)
            self.cover = cover
        }
        cover?.content = .song(song, context: context)
        title.text = song.title
        explicit.isHidden = song.explicitStatus != .explicit
        subtitle.text = song.artistLine
        handle.isHidden = !movable
        accessibilityLabel = "\(song.title), \(song.artistLine)"
        songId = song.id
        favorites = context.favorites
        player = context.player
        token?.cancel()
        token = observe { [weak self] in
            guard let self, let songId = self.songId, let favorites = self.favorites else { return }
            self.heart.isHidden = !favorites.isFavorite(.song, id: songId)
            self.isAvailable = self.player?.isSongAvailable(songId) ?? true
            self.updateAlpha()
            self.setNeedsLayout()
        }
        setNeedsLayout()
    }

    func isPointInHandle(_ point: CGPoint) -> Bool {
        !handle.isHidden && point.x >= bounds.width - 48
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let coverFrame = CGRect(x: 0, y: (bounds.height - 44) / 2, width: 44, height: 44)
        cover?.frame = coverFrame
        let handleSide: CGFloat = handle.isHidden ? 0 : 22
        handle.frame = CGRect(x: bounds.width - handleSide, y: (bounds.height - 22) / 2, width: handleSide, height: 22)
        let textX = coverFrame.maxX + 12
        let textWidth = max(bounds.width - textX - (handle.isHidden ? 0 : handleSide + 8), 0)
        let titleHeight = ceil(title.font.lineHeight)
        let subtitleHeight = ceil(subtitle.font.lineHeight)
        let top = (bounds.height - titleHeight - 1 - subtitleHeight) / 2
        var marks: CGFloat = 0
        if !explicit.isHidden { marks += 4 + ceil(explicit.intrinsicContentSize.width) }
        if !heart.isHidden { marks += 4 + ceil(heart.intrinsicContentSize.width) }
        let titleWidth = min(ceil(title.intrinsicContentSize.width), max(textWidth - marks, 0))
        title.frame = CGRect(x: textX, y: top, width: titleWidth, height: titleHeight)
        var x = title.frame.maxX
        for mark in [explicit, heart] where !mark.isHidden {
            let size = mark.intrinsicContentSize
            mark.frame = CGRect(x: x + 4, y: title.frame.midY - size.height / 2, width: size.width, height: size.height)
            x = mark.frame.maxX
        }
        subtitle.frame = CGRect(x: textX, y: title.frame.maxY + 1, width: textWidth, height: subtitleHeight)
    }
}

/// The playing song's row: the cover's place, which goes back to the
/// cover page, and the compact metadata Now Playing hands it.
private final class QueueCurrentCell: UITableViewCell {
    private let coverButton = UIButton()
    private var action: (() -> Void)?
    private var height: CGFloat = 64
    private var keepsArtworkSlot = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        clipsToBounds = false
        coverButton.addAction(UIAction { [weak self] _ in self?.action?() }, for: .primaryActionTriggered)
        contentView.addSubview(coverButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        metadata: UIView?, height: CGFloat, keepsArtworkSlot: Bool, label: String, action: @escaping () -> Void
    ) {
        self.action = action
        self.height = height
        self.keepsArtworkSlot = keepsArtworkSlot
        coverButton.isHidden = !keepsArtworkSlot
        coverButton.accessibilityLabel = label
        if let metadata, metadata.superview !== contentView {
            contentView.addSubview(metadata)
        }
        setNeedsLayout()
    }

    /// The current track's labels and actions keep their place while the
    /// list below them travels. The shared artwork uses this same fixed slot.
    func compensateForTableOffset(_ offset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DMakeTranslation(0, -offset, 0)
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let top = (bounds.height - height) / 2
        coverButton.frame = CGRect(x: 0, y: top + (height - 64) / 2, width: 64, height: 64)
        for view in contentView.subviews where view !== coverButton {
            // Bounds and center only: the metadata's reveal owns its transform.
            let x = keepsArtworkSlot ? coverButton.frame.maxX + 14 : 0
            let frame = CGRect(x: x, y: top, width: max(bounds.width - x, 0), height: height)
            view.bounds = CGRect(origin: .zero, size: frame.size)
            view.center = CGPoint(x: frame.midX, y: frame.midY)
        }
    }
}

/// An inline section title or a note after the rows.
private final class QueueTextCell: UITableViewCell {
    private let header = QueueTitleView()
    private let note = UILabel()
    private var isHeader = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        header.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(header)
        note.font = PlatformFont.text(.footnote, weight: .medium)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = UIColor.white.withAlphaComponent(0.5)
        note.textAlignment = .center
        note.numberOfLines = 0
        note.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(note)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            header.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            header.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            note.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            note.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            note.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            note.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configureHeader(title: String, subtitle: String?) {
        header.isHidden = false
        note.isHidden = true
        header.configure(title: title, subtitle: subtitle, clear: nil)
        setPriorities(header: true)
    }

    func configureNote(title: String, symbol: String?) {
        header.isHidden = true
        note.isHidden = false
        let text = NSMutableAttributedString()
        if let symbol, let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: note.font)) {
            text.append(NSAttributedString(attachment: NSTextAttachment(
                image: image.withTintColor(UIColor.white.withAlphaComponent(0.5), renderingMode: .alwaysOriginal)
            )))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: title))
        note.attributedText = text
        setPriorities(header: false)
    }

    private func setPriorities(header isHeader: Bool) {
        self.isHeader = isHeader
        for constraint in contentView.constraints {
            let item = constraint.firstItem as? UIView
            constraint.priority = item === (isHeader ? note : header) ? .defaultLow : .required - 1
        }
    }
}

/// A section's title, the source under it, and Clear.
private final class QueueTitleView: UIView {
    private let title = UILabel()
    private let subtitle = UILabel()
    private let clearButton = UIButton(type: .system)
    private var clearAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = PlatformFont.display(.inline)
        title.textColor = .white
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header
        subtitle.font = PlatformFont.text(.footnote)
        subtitle.textColor = UIColor.white.withAlphaComponent(0.6)
        subtitle.adjustsFontForContentSizeCategory = true
        clearButton.titleLabel?.font = PlatformFont.text(.subheadline, weight: .semibold)
        clearButton.setTitleColor(UIColor.white.withAlphaComponent(0.7), for: .normal)
        clearButton.setTitleColor(UIColor.white.withAlphaComponent(0.7 * 0.6), for: .highlighted)
        clearButton.isPointerInteractionEnabled = true
        clearButton.addAction(UIAction { [weak self] _ in self?.clearAction?() }, for: .primaryActionTriggered)
        let texts = UIStackView(arrangedSubviews: [title, subtitle])
        texts.axis = .vertical
        texts.spacing = 1
        texts.alignment = .leading
        let row = UIStackView(arrangedSubviews: [texts, clearButton])
        row.axis = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        clearButton.setContentHuggingPriority(.required, for: .horizontal)
        clearButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            clearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            clearButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, subtitle: String?, clear: (String, () -> Void)?) {
        self.title.text = title
        self.subtitle.text = subtitle
        self.subtitle.isHidden = subtitle == nil
        clearButton.isHidden = clear == nil
        clearButton.setTitle(clear?.0, for: .normal)
        clearAction = clear?.1
    }
}

/// A pinned section header over the full player's own color, so rows
/// scroll under it: in the compact queue, Shuffle and Repeat over the
/// upcoming songs' title. The wide queue's fill fades over its last 18
/// points, so rows fade in as they leave it.
private final class QueueHeaderView: UITableViewHeaderFooterView {
    private var fillView: NowPlayingBackgroundView?
    private let fillFade = CAGradientLayer()
    private let stack = UIStackView()
    private let modes = UIStackView()
    private let titleView = QueueTitleView()
    private var bottomConstraint: NSLayoutConstraint!
    private var modeContext: AppContext?
    private var modeButtons: [QueueModeToggle] = []
    private var fadesBelow = false

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = .clear
        backgroundConfiguration = background
        modes.axis = .horizontal
        modes.spacing = 10
        modes.alignment = .center
        let modesRow = UIStackView(arrangedSubviews: [modes])
        modesRow.axis = .vertical
        modesRow.alignment = .center
        modesRow.isLayoutMarginsRelativeArrangement = true
        modesRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        stack.axis = .vertical
        stack.spacing = 12
        stack.addArrangedSubview(modesRow)
        stack.addArrangedSubview(titleView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        bottomConstraint = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            bottomConstraint,
        ])
        contentView.preservesSuperviewLayoutMargins = false
        contentView.directionalLayoutMargins = .zero
        fillFade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        fill: NowPlayingFillSource, title: String, subtitle: String?, clear: (String, () -> Void)?,
        modes context: AppContext?, fadesBelow: Bool
    ) {
        if fillView == nil {
            let view = NowPlayingBackgroundView(fill: fill)
            insertSubview(view, at: 0)
            fillView = view
        }
        self.fadesBelow = fadesBelow
        fillView?.layer.mask = fadesBelow ? fillFade : nil
        bottomConstraint.constant = fadesBelow ? -18 : -10
        titleView.configure(title: title, subtitle: subtitle, clear: clear)
        modes.superview?.isHidden = context == nil
        if let context, modeContext == nil {
            modeContext = context
            modeButtons = [QueueModeToggle(context: context, mode: .shuffle), QueueModeToggle(context: context, mode: .repeat)]
            modeButtons.forEach(modes.addArrangedSubview)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The fill stays inside the header's bounds: headers draw above
        // cells, so any overhang would cover the neighboring rows' covers.
        fillView?.frame = bounds
        let height = max(bounds.height, 1)
        let locations: [NSNumber] = [0, NSNumber(value: Double(max(1 - 18 / height, 0))), 1]
        if UIView.inheritedAnimationDuration > 0 {
            fillFade.animateMatchingView(layer, keyPath: "bounds", to: CGRect(origin: .zero, size: bounds.size))
            fillFade.animateMatchingView(
                layer, keyPath: "position", to: CGPoint(x: bounds.midX, y: bounds.midY)
            )
            fillFade.animateMatchingView(layer, keyPath: "locations", to: locations)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillFade.frame = bounds
        fillFade.locations = locations
        CATransaction.commit()
    }
}

/// Shuffle or Repeat as a capsule toggle at the top of what plays next.
private final class QueueModeToggle: UIButton {
    private let context: AppContext
    private let mode: PlayerModeButton.Mode

    init(context: AppContext, mode: PlayerModeButton.Mode) {
        self.context = context
        self.mode = mode
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        configuration.imagePadding = 6
        configuration.background.cornerRadius = 100
        configuration.cornerStyle = .capsule
        self.configuration = configuration
        widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        isPointerInteractionEnabled = true
        addAction(UIAction { [weak self] _ in self?.toggle() }, for: .primaryActionTriggered)
        configurationUpdateHandler = { [weak self] button in self?.update(button) }
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var isOn = false
    private var symbol = "shuffle"

    private func toggle() {
        context.haptic(.selection)
        switch mode {
        case .shuffle: context.player.toggleShuffle()
        case .repeat: context.player.cycleRepeat()
        }
    }

    private func follow() {
        let player = context.player
        let t = context.t
        let hint: String
        switch mode {
        case .shuffle:
            isOn = player.isShuffleActive
            symbol = "shuffle"
            hint = t(isOn ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable")
        case .repeat:
            isOn = player.repeatMode != .off
            symbol = player.repeatMode == .one ? "repeat.1" : "repeat"
            let key = switch player.repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
            hint = t(key)
        }
        accessibilityHint = hint
        toolTip = hint
        accessibilityTraits = isOn ? [.button, .selected] : .button
        let title = t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat")
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            var configuration = self.configuration ?? .plain()
            var attributes = AttributeContainer()
            attributes.font = PlatformFont.text(.subheadline, weight: .semibold)
            configuration.attributedTitle = AttributedString(title, attributes: attributes)
            configuration.image = UIImage(
                systemName: self.symbol,
                withConfiguration: UIImage.SymbolConfiguration(font: PlatformFont.text(.subheadline, weight: .semibold))
            )
            self.configuration = configuration
            self.setNeedsUpdateConfiguration()
            self.layoutIfNeeded()
        }
    }

    private func update(_ button: UIButton) {
        guard var configuration = button.configuration else { return }
        configuration.baseForegroundColor = isOn ? .black : .white
        configuration.background.backgroundColor = UIColor.white.withAlphaComponent(isOn ? 0.92 : 0.12)
        button.configuration = configuration
        let scale: CGFloat = button.isHighlighted ? 0.97 : 1
        UIView.animate(PlayerMotion.press) { button.transform = CGAffineTransform(scaleX: scale, y: scale) }
    }
}

import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// The full player's queue on a Mac, laid out like the iPad's: beside the
/// playback column in a wide window, under the playing song and the Shuffle
/// and Repeat buttons in a narrow one. The rows are a Mac list: a click
/// selects, a double-click or Return plays, Delete removes, rows drag to a new
/// place in their section and a right-click opens the song's menu. The list
/// opens at what plays next, with the listening history above it, and goes
/// back there as songs change until the user scrolls it or selects rows.
struct QueuePanel<CurrentMetadata: View>: View {
    var isActive = true
    var showsCurrentTrack = true
    var currentHeaderHeight: CGFloat = 64
    var metadataEntranceDelay: Double = 0
    var onShowCover: () -> Void = {}
    @ViewBuilder let currentMetadata: CurrentMetadata

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(Localizer.self) private var t

    /// A hidden list still takes every change of the queue, which AppKit
    /// reports as a reentrant table operation, so it only exists while shown.
    @State private var isListMounted = false

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                if showsCurrentTrack {
                    currentTrack
                    QueueModeButtons()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .modifier(PlayerPageContent(isVisible: isActive))
                }
                ZStack {
                    if isListMounted {
                        MacQueueList(showsModeNotes: showsCurrentTrack)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The wide layout reveals the whole panel in one animation.
                .modifier(PlayerPageContent(isVisible: !showsCurrentTrack || isActive))
            }
            .task(id: isActive) {
                if isActive {
                    isListMounted = true
                } else if isListMounted {
                    // Through the closing animation.
                    try? await Task.sleep(for: .milliseconds(400))
                    if !Task.isCancelled { isListMounted = false }
                }
            }
        }
    }

    /// The playing song above the list. Its cover is the player's own, which
    /// moves to the header slot this row lines up with.
    private var currentTrack: some View {
        HStack(spacing: 14) {
            Button(action: onShowCover) {
                Color.clear
                    .frame(width: 64, height: 64)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t("fullscreen.playing"))
            currentMetadata
                .modifier(PlayerPageContent(
                    isVisible: isActive,
                    riseDistance: presentation.panel == nil ? 64 : 0,
                    isMetadata: true,
                    entranceDelay: metadataEntranceDelay
                ))
        }
        .frame(height: currentHeaderHeight)
        .padding(.vertical, 8)
    }
}

// MARK: - List

/// A row of the queue list, as its selection tag.
private enum MacQueueRowID: Hashable {
    /// Index in the listening history, most recent first.
    case history(Int)
    /// A `QueueEntry.id`.
    case entry(String)
}

/// The listening history, the songs the user queued and the rest of the album
/// or playlist. The player decides whether a choice asks before replacing
/// songs the user queued.
private struct MacQueueList: View {
    /// Repeat-all and shuffle notes are shown in the narrow layout.
    let showsModeNotes: Bool

    @Environment(PlayerStore.self) private var player
    @Environment(ListeningHistoryStore.self) private var history
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    @State private var selection: Set<MacQueueRowID> = []
    @State private var viewportHeight: CGFloat = 0
    @State private var isPositioned = false
    @State private var place = MacQueueListPlace()

    private let openingAnchor = "mac-queue-opening"

    var body: some View {
        WithPerceptionTracking {
            let queue = player.queue
            let isRepeatOne = player.repeatMode == .one
            let returnSong = isRepeatOne ? queue.repeatOneReturnSong : nil
            let visibleSongCount = isRepeatOne
                ? queue.userQueue.count + (returnSong == nil ? 0 : 1)
                : queue.remainingCount
            ScrollViewReader { proxy in
                WithPerceptionTracking {
                    List(selection: $selection) {
                        historySection
                        // The list opens with this row, and so the queue's
                        // first header, at its top.
                        spacer(height: 1)
                            .id(openingAnchor)
                        if !queue.userQueue.isEmpty {
                            userSection(queue)
                        }
                        if !isRepeatOne, !queue.upNext.isEmpty || queue.userQueue.isEmpty {
                            contextSection(queue)
                        }
                        if let returnSong {
                            MacQueueSongRow(song: returnSong)
                                .selectionDisabled()
                        }
                        notes(for: queue)
                        // A short queue still needs a viewport of content
                        // after the anchor to open at it.
                        spacer(height: endSpacerHeight(visibleSongCount: visibleSongCount))
                    }
                    .listStyle(.sidebar)
                    .alternatingRowBackgrounds(.disabled)
                    .environment(\.defaultMinListRowHeight, 0)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.hidden)
                    .contextMenu(forSelectionType: MacQueueRowID.self) { ids in
                        WithPerceptionTracking {
                            menu(for: ids)
                        }
                    } primaryAction: { ids in
                        play(ids)
                    }
                    .onDeleteCommand {
                        remove(selection)
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { viewportHeight = $0 }
                    .background(LegacyScrollObserver(configure: { place.attach($0) }))
                    .task(id: queue.current?.id) {
                        // Once the table has laid out its rows, which it has
                        // not when the list appears: scrolling or changing the
                        // selection while it updates them is a reentrant table
                        // operation, and scrolling earlier does nothing.
                        try? await Task.sleep(for: .milliseconds(150))
                        guard !Task.isCancelled else { return }
                        let selected = keepSelectedEntries()
                        guard !isPositioned || place.followsPlayback(hasSelection: !selected.isEmpty) else { return }
                        proxy.scrollTo(openingAnchor, anchor: .top)
                        isPositioned = true
                        place.notePositioned()
                    }
                }
            }
            .opacity(isPositioned ? 1 : 0)
            .mask(EdgeFade(top: 10, bottom: 28))
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var historySection: some View {
        if !history.songs.isEmpty {
            Section {
                // Oldest first, ending right above what plays now.
                ForEach(Array(history.songs.enumerated().reversed()), id: \.offset) { index, song in
                    MacQueueSongRow(song: song)
                        .tag(MacQueueRowID.history(index))
                }
            } header: {
                header(t("fullscreen.queueHistory")) {
                    Button(t("generic.clear")) { history.clear() }
                }
            }
        }
    }

    private func userSection(_ queue: PlayerQueue) -> some View {
        Section {
            rows(queue.userQueue, tier: .user)
        } header: {
            header(t("fullscreen.queue")) {
                Button(t("generic.clear")) {
                    player.remove(entries: queue.userQueue)
                }
            }
        }
    }

    private func contextSection(_ queue: PlayerQueue) -> some View {
        Section {
            rows(queue.upNext, tier: .context)
        } header: {
            header(
                t("fullscreen.queueContinue"),
                subtitle: queue.sourceName.map { t("fullscreen.queueFromSource", ["source": $0]) }
            ) { EmptyView() }
        }
    }

    private func rows(_ entries: [QueueEntry], tier: QueueTier) -> some View {
        ForEach(entries) { entry in
            MacQueueSongRow(song: entry.song, isMovable: true)
                .tag(MacQueueRowID.entry(entry.id))
        }
        .onMove { source, destination in
            player.move(in: tier, from: source, to: destination)
        }
    }

    private func header<Actions: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        QueueSectionHeader(title: title, subtitle: subtitle, actions: actions)
            .textCase(nil)
            // Line up with the rows: artwork starts 10pt in, and the handles end 22pt in.
            .padding(.leading, 10)
            .padding(.trailing, 22)
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private func notes(for queue: PlayerQueue) -> some View {
        let repeatMode = player.repeatMode
        if repeatMode != .one, queue.remainingCount == 0 {
            note {
                Text(t("fullscreen.emptyQueue"))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
            }
        }
        if repeatMode == .one || (showsModeNotes && repeatMode == .all) {
            note {
                QueueModeNote(
                    title: t("fullscreen.queueRepeating"),
                    systemImage: repeatMode == .one ? "repeat.1" : "repeat"
                )
            }
        }
        if repeatMode != .one, showsModeNotes, player.isShuffleActive {
            note {
                QueueModeNote(title: t("fullscreen.queueShuffling"), systemImage: "shuffle")
            }
        }
    }

    private func note<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(minHeight: 32)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }

    private func spacer(height: CGFloat) -> some View {
        Color.clear
            .frame(height: height)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .selectionDisabled()
            .accessibilityHidden(true)
    }

    private func endSpacerHeight(visibleSongCount: Int) -> CGFloat {
        let rowsHeight = CGFloat(visibleSongCount) * MacQueueSongRow.height
        return max(viewportHeight - 44 - rowsHeight, 0)
    }

    // MARK: Rows and actions

    private enum Resolved {
        case history(index: Int, song: Song)
        case entry(QueueEntry)

        var song: Song {
            switch self {
            case let .history(_, song): song
            case let .entry(entry): entry.song
            }
        }
    }

    /// The rows of `ids` that still exist, in the order the list shows them.
    private func resolve(_ ids: Set<MacQueueRowID>) -> [Resolved] {
        var rows: [Resolved] = []
        for (index, song) in history.songs.enumerated().reversed() where ids.contains(.history(index)) {
            rows.append(.history(index: index, song: song))
        }
        for entry in selectableQueueEntries where ids.contains(.entry(entry.id)) {
            rows.append(.entry(entry))
        }
        return rows
    }

    /// Plays the first chosen row: a queue row is jumped to, a history song
    /// plays next.
    private func play(_ ids: Set<MacQueueRowID>) {
        guard let first = resolve(ids).first else { return }
        play(first)
    }

    private func play(_ row: Resolved) {
        // What plays next is now somewhere else, so the list goes there
        // even when it was scrolled.
        place.isJumping = true
        switch row {
        case let .history(_, song):
            player.playFromHistory(song)
        case let .entry(entry):
            player.play(entry: entry)
        }
    }

    /// A new song moves the history's indexes and takes its own row out of
    /// the queue: only the queue rows still there stay selected.
    private func keepSelectedEntries() -> Set<MacQueueRowID> {
        let entries = Set(selectableQueueEntries.map { MacQueueRowID.entry($0.id) })
        let kept = selection.intersection(entries)
        if kept != selection { selection = kept }
        return kept
    }

    private var selectableQueueEntries: [QueueEntry] {
        let queue = player.queue
        return player.repeatMode == .one ? queue.userQueue : queue.userQueue + queue.upNext
    }

    /// Removes queued rows from the queue and history rows from the history.
    private func remove(_ ids: Set<MacQueueRowID>) {
        let rows = resolve(ids)
        let entries = rows.compactMap { row -> QueueEntry? in
            if case let .entry(entry) = row { return entry }
            return nil
        }
        let historyIndexes = rows.compactMap { row -> Int? in
            if case let .history(index, _) = row { return index }
            return nil
        }
        if !entries.isEmpty { player.remove(entries: entries) }
        for index in historyIndexes.sorted(by: >) {
            history.remove(at: index)
        }
        selection = []
    }

    @ViewBuilder
    private func menu(for ids: Set<MacQueueRowID>) -> some View {
        let rows = resolve(ids)
        if rows.count == 1, let row = rows.first {
            switch row {
            case let .history(index, song):
                Button(t("options.play")) { play(row) }
                Button(t("native.mac.queue.removeFromHistory"), role: .destructive) {
                    history.remove(at: index)
                }
                SongMenuItems(song: song)
            case let .entry(entry):
                Button(t("options.play")) { play(row) }
                SongMenuItems(song: entry.song, context: .queue(entry))
            }
        } else if !rows.isEmpty {
            Button(t("options.play")) { play(ids) }
            Button(t("options.playlist.add")) {
                router.present(.addToPlaylist(rows.map(\.song)))
            }
            if rows.contains(where: { if case .entry = $0 { true } else { false } }) {
                Button(t("options.removeFromQueue"), role: .destructive) { remove(ids) }
            }
            if rows.contains(where: { if case .history = $0 { true } else { false } }) {
                Button(t("native.mac.queue.removeFromHistory"), role: .destructive) { remove(ids) }
            }
        }
    }
}

/// Whether the queue list goes back to what plays next when the song changes:
/// not once the user has scrolled it or selected rows, which keep their place
/// as they do in other Mac lists, unless a row of it was played.
@MainActor
private final class MacQueueListPlace: NSObject {
    /// A row of the list was played.
    var isJumping = false
    private weak var scrollView: NSScrollView?
    private var isScrolled = false

    func attach(_ view: NSScrollView) {
        guard view !== scrollView else { return }
        let notifications = NotificationCenter.default
        let name = NSScrollView.didLiveScrollNotification
        notifications.removeObserver(self, name: name, object: nil)
        scrollView = view
        // Posted for the user's scrolling only, not for the list's own.
        notifications.addObserver(self, selector: #selector(userScrolled(_:)), name: name, object: view)
    }

    @objc private func userScrolled(_ notification: Notification) {
        isScrolled = true
    }

    func followsPlayback(hasSelection: Bool) -> Bool {
        isJumping || !(isScrolled || hasSelection)
    }

    func notePositioned() {
        isScrolled = false
        isJumping = false
    }
}

/// A queue row with the iPad's look: cover, title and artist, and a handle on
/// rows that move.
private struct MacQueueSongRow: View {
    static let height: CGFloat = 56

    let song: Song
    var isMovable = false
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                SongArtwork(song: song, cornerRadius: 5)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(song.title)
                            .lineLimit(1)
                        if song.explicitStatus == .explicit {
                            ExplicitBadge()
                        }
                        FavoriteMark(songId: song.id, color: backgroundProminence == .increased ? .primary : .red)
                    }
                    .foregroundStyle(foreground(opacity: 1))
                    Text(song.artistLine)
                        .font(.subheadline)
                        .foregroundStyle(foreground(opacity: 0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Formatters.clock(TimeInterval(song.duration)))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(foreground(opacity: 0.5))
                    .lineLimit(1)
                    .accessibilityHidden(true)
                if isMovable {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(foreground(opacity: 0.4))
                        .accessibilityHidden(true)
                }
            }
            .frame(height: Self.height)
            .contentShape(.rect)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .combine)
        }
    }

    private func foreground(opacity: Double) -> AnyShapeStyle {
        backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.white.opacity(opacity))
    }
}

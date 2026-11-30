import AonsokuKit
import Perception
import SwiftUI

/// The full player's queue on a Mac, laid out like the iPad's: beside the
/// playback column in a wide window, under the playing song and the Shuffle
/// and Repeat buttons in a narrow one. The rows are a Mac list: a click
/// selects, a double-click or Return plays, Delete removes, rows drag to a new
/// place in their section and a right-click opens the song's menu. The list
/// opens at what plays next, with the listening history above it.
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
    /// Repeat and Shuffle as notes after the rows.
    let showsModeNotes: Bool

    @Environment(PlayerStore.self) private var player
    @Environment(ListeningHistoryStore.self) private var history
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    @State private var selection: Set<MacQueueRowID> = []
    @State private var viewportHeight: CGFloat = 0
    @State private var isPositioned = false

    private let openingAnchor = "mac-queue-opening"

    var body: some View {
        WithPerceptionTracking {
            let queue = player.queue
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
                        if !queue.upNext.isEmpty || queue.userQueue.isEmpty {
                            contextSection(queue)
                        }
                        notes(for: queue)
                        // A short queue still needs a viewport of content
                        // after the anchor to open at it.
                        spacer(height: endSpacerHeight(for: queue))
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
                    .task(id: queue.current?.id) {
                        // Once the table has laid out its rows, which it has
                        // not when the list appears: scrolling or changing the
                        // selection while it updates them is a reentrant table
                        // operation, and scrolling earlier does nothing.
                        try? await Task.sleep(for: .milliseconds(150))
                        guard !Task.isCancelled else { return }
                        selection = []
                        proxy.scrollTo(openingAnchor, anchor: .top)
                        isPositioned = true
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
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private func notes(for queue: PlayerQueue) -> some View {
        if queue.remainingCount == 0 {
            note {
                Text(t("fullscreen.emptyQueue"))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
            }
        }
        if showsModeNotes, player.repeatMode != .off {
            note {
                QueueModeNote(
                    title: t("fullscreen.queueRepeating"),
                    systemImage: player.repeatMode == .one ? "repeat.1" : "repeat"
                )
            }
        }
        if showsModeNotes, player.isShuffleActive {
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

    private func endSpacerHeight(for queue: PlayerQueue) -> CGFloat {
        let rowsHeight = CGFloat(queue.remainingCount) * MacQueueSongRow.height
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
        let queue = player.queue
        var rows: [Resolved] = []
        for (index, song) in history.songs.enumerated().reversed() where ids.contains(.history(index)) {
            rows.append(.history(index: index, song: song))
        }
        for entry in queue.userQueue + queue.upNext where ids.contains(.entry(entry.id)) {
            rows.append(.entry(entry))
        }
        return rows
    }

    /// Plays the first chosen row: a queue row is jumped to, a history song
    /// plays next.
    private func play(_ ids: Set<MacQueueRowID>) {
        guard let first = resolve(ids).first else { return }
        switch first {
        case let .history(_, song):
            player.playFromHistory(song)
        case let .entry(entry):
            player.play(entry: entry)
        }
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
                Button(t("options.play")) { player.playFromHistory(song) }
                Button(t("native.mac.queue.removeFromHistory"), role: .destructive) {
                    history.remove(at: index)
                }
                SongMenuItems(song: song)
            case let .entry(entry):
                Button(t("options.play")) { player.play(entry: entry) }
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
                    }
                    .foregroundStyle(foreground(opacity: 1))
                    Text(song.artistLine)
                        .font(.subheadline)
                        .foregroundStyle(foreground(opacity: 0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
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

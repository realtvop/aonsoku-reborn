import AonsokuKit
import Perception
import SwiftUI

/// The songs of a page as a table, in place of the rows iOS has. A column's
/// header sorts by it, a click selects, a double-click or Return plays, a
/// right-click opens the menu for the selection, and rows drag onto the
/// sidebar's playlists.
struct SongCollectionView<Empty: View>: View {
    let collection: PagedCollection<Song>
    let query: SongListQuery
    let pageTitle: String
    let order: (_ sort: SongSort, _ ascending: Bool) -> Void
    /// The toolbar has Play and Shuffle.
    let playback: LibraryPlayback
    let play: (_ index: Int) -> Void
    @ViewBuilder let empty: Empty

    @State private var rowsCache = MacSongRows()
    @State private var selection = Set<SongRowTag>()
    @State private var hover = MacSongRowHover()
    /// The widths and visibility of the columns, kept across pages and launches.
    @AppStorage("mac.songs.columns") private var columns = MacSongColumns()

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            VStack(spacing: 0) {
                // Away from the toolbar's edge, the table stays below it and
                // below a page's bar, with its header.
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
                table
            }
            .padSidebarPageHeading(pageTitle, trailingItems: 3, keepsTitle: true)
            .pagedStates(collection) { empty }
            // Rows go by their position, so they are other songs now.
            .appOnChange(of: query) { selection = [] }
        }
    }

    private var table: some View {
        let rows = rowsCache.rows(of: collection)
        return Table(of: MacSongRow.self, selection: $selection, sortOrder: sortOrder, columnCustomization: $columns.customization) {
            titleColumns
            detailColumns
        } rows: {
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(MacSongTransfer(songs: [row.song]))
            }
            // The player bar's room: a section with no rows, only a header.
            Section {
                ForEach([MacSongRow](), content: TableRow.init)
            } header: {
                MacPlayerBarRoom(color: theme.palette.page)
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.enabled)
        .scrollContentBackground(.hidden)
        .ignoresSafeArea(.container, edges: .bottom)
        .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
            SongSelectionMenuItems(songs: songs(at: tags)) { playFirst(of: tags) }
        } primaryAction: { tags in
            playFirst(of: tags)
        }
        // A content margin, not padding, so the table and the toolbar's
        // blur (its scroll edge) span the page.
        .contentMargins(.horizontal, AppMetrics.macSongListInset, for: .scrollContent)
    }

    // MARK: Columns

    @TableColumnBuilder<MacSongRow, MacSongOrder>
    private var titleColumns: some TableColumnContent<MacSongRow, MacSongOrder> {
        TableColumn(t("table.columns.title"), sortUsing: MacSongOrder(.title)) { row in
            songCell(row.song, MacSongTitleCell(song: row.song, tag: row.id, hover: hover, isSelected: selection.contains(row.id)) {
                collection.loadMoreIfNeeded(currentItem: row.song)
            })
            .macSongRowHover(row.id, hover)
        }
        .width(min: 100, ideal: 260)
        .customizationID("title")
        .disabledCustomizationBehavior(.visibility)

        TableColumn("") { row in
            songCell(row.song, MacSongBadgeCell(song: row.song))
                .macSongRowHover(row.id, hover, alignment: .center)
        }
        .width(18)
        .customizationID("badge")

        TableColumn(t("table.columns.duration"), sortUsing: MacSongOrder(.duration)) { row in
            songCell(row.song, MacSongNumberCell(text: Formatters.clock(TimeInterval(row.song.duration))))
                .macSongRowHover(row.id, hover, alignment: .trailing)
        }
        .width(min: 52, ideal: 56, max: 100)
        .alignment(.trailing)
        .customizationID("duration")
    }

    @TableColumnBuilder<MacSongRow, MacSongOrder>
    private var detailColumns: some TableColumnContent<MacSongRow, MacSongOrder> {
        TableColumn(t("table.columns.artist"), sortUsing: MacSongOrder(.artist)) { row in
            songCell(row.song, MacSongTextCell(text: row.song.artistLine))
                .macSongRowHover(row.id, hover)
        }
        .width(min: 70, ideal: 150)
        .customizationID("artist")

        TableColumn(t("table.columns.album"), sortUsing: MacSongOrder(.album)) { row in
            songCell(row.song, MacSongTextCell(text: row.song.album))
                .macSongRowHover(row.id, hover)
        }
        .width(min: 70, ideal: 170)
        .customizationID("album")

        TableColumn(t("table.columns.genres"), sortUsing: MacSongOrder(.genre)) { row in
            songCell(row.song, MacSongTextCell(text: row.song.genre))
                .macSongRowHover(row.id, hover)
        }
        .width(min: 46, ideal: 90)
        .customizationID("genres")

        // A heart for a header, as Apple Music has, keeps the column as narrow
        // as its hearts. A text heart, since the header's menu of columns shows
        // a symbol image as a blank item.
        TableColumn(
            Text(verbatim: "♡").accessibilityLabel(t("table.columns.favorite")),
            sortUsing: MacSongOrder(.favorite)
        ) { row in
            songCell(row.song, MacSongFavoriteCell(song: row.song, isSelected: selection.contains(row.id)))
                .macSongRowHover(row.id, hover, alignment: .center)
        }
        .width(min: 28, ideal: 32, max: 60)
        .alignment(.center)
        .customizationID("favorite")

        TableColumn(t("table.columns.plays"), sortUsing: MacSongOrder(.playCount)) { row in
            songCell(row.song, MacSongNumberCell(text: row.song.playCount.map(String.init)))
                .macSongRowHover(row.id, hover, alignment: .trailing)
        }
        .width(min: 40, ideal: 48, max: 100)
        .alignment(.trailing)
        .customizationID("plays")
    }

    /// A cell of `song`'s row, dimmed while the song cannot start.
    private func songCell(_ song: Song, _ content: some View) -> some View {
        cell(content.modifier(MacSongAvailability(songId: song.id)))
    }

    /// A cell that reads the app's stores, with the window's environment given
    /// again. AppKit hosts the cells, and a table built in the update that signs
    /// in (the page was the one open before signing out) gets cells without it,
    /// where the first store they read stops the app.
    private func cell(_ content: some View) -> some View {
        content
            .appEnvironment(app, router: router)
            .environment(\.themeContext, theme)
            .tint(theme.palette.primary)
    }

    /// The header of the column the list goes by. Clicking one asks the page
    /// for its order.
    private var sortOrder: Binding<[MacSongOrder]> {
        Binding(
            get: { [MacSongOrder(query.sort, ascending: query.ascending)] },
            set: { orders in
                guard let first = orders.first else { return }
                order(first.sort, first.order == .forward)
            }
        )
    }

    // MARK: Selection

    private func songs(at tags: Set<SongRowTag>) -> [Song] {
        tags.map(\.position).sorted().compactMap { position in
            collection.items.indices.contains(position) ? collection.items[position] : nil
        }
    }

    private func playFirst(of tags: Set<SongRowTag>) {
        guard let first = tags.map(\.position).min(), collection.items.indices.contains(first) else { return }
        play(first)
    }
}

// MARK: - Rows

/// The column settings as text, for @AppStorage.
private struct MacSongColumns: RawRepresentable {
    var customization = TableColumnCustomization<MacSongRow>()

    init() {}

    init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let value = try? JSONDecoder().decode(TableColumnCustomization<MacSongRow>.self, from: data) else { return nil }
        customization = value
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(customization) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A song in the table at its position.
private struct MacSongRow: Identifiable {
    let position: Int
    let song: Song

    var id: SongRowTag { SongRowTag(position: position) }
}

/// Keeps the rows of a page's list until the list changes.
@MainActor
private final class MacSongRows {
    private weak var collection: PagedCollection<Song>?
    private var revision = -1
    private var value: [MacSongRow] = []

    init() {}

    func rows(of collection: PagedCollection<Song>) -> [MacSongRow] {
        let revision = collection.revision
        if collection !== self.collection || revision != self.revision {
            self.collection = collection
            self.revision = revision
            value = collection.items.enumerated().map { MacSongRow(position: $0.offset, song: $0.element) }
        }
        return value
    }
}

/// The row under the pointer, which shows its menu button. Every cell of a row
/// reports the pointer, so this counts the row's cells under it, and a row
/// the pointer left keeps it a moment, as the pointer crosses the gaps
/// between the cells.
@MainActor
@Perceptible
private final class MacSongRowHover {
    private(set) var row: SongRowTag?

    @PerceptionIgnored private var cells = 0
    @PerceptionIgnored private var leaving: Task<Void, Never>?

    init() {}

    func pointer(isInside: Bool, cellOf tag: SongRowTag) {
        if isInside {
            leaving?.cancel()
            if row == tag {
                cells += 1
            } else {
                row = tag
                cells = 1
            }
        } else if row == tag {
            cells -= 1
            guard cells <= 0 else { return }
            leaving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                self?.row = nil
            }
        }
    }
}

private extension View {
    /// Fills the cell's column and reports the pointer over it, so that
    /// pointing anywhere on a row shows the row's menu button.
    func macSongRowHover(_ tag: SongRowTag, _ hover: MacSongRowHover, alignment: Alignment = .leading) -> some View {
        ZStack(alignment: alignment) {
            Color.clear
            self
        }
        .contentShape(.rect)
        .onHover { hover.pointer(isInside: $0, cellOf: tag) }
    }
}

/// The player bar's room at the table's end. AppKit passes no clicks on to
/// content in a bottom inset, so the room is part of the table: a section's
/// header, which keeps its height as the list changes where a row of its own
/// would lend it to another row. Its page color hides the separator that the
/// table draws under every row.
private struct MacPlayerBarRoom: View {
    let color: Color

    /// What the inset table adds around the header: the gap above a section,
    /// the header's padding and the margin at the table's end.
    private static let tableSpacing: CGFloat = 20 + 2 * 4 + 10

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: MacPlayerBarPlacement.pageRoom - Self.tableSpacing)
            .background {
                // Past the header's padding, over its separator.
                color.padding([.horizontal, .bottom], -20)
            }
            .accessibilityHidden(true)
    }
}

/// The order behind a column's header. The list comes sorted, so this compares
/// positions.
private struct MacSongOrder: SortComparator {
    let sort: SongSort
    var order: SortOrder

    init(_ sort: SongSort, ascending: Bool? = nil) {
        self.sort = sort
        order = (ascending ?? sort.startsAscending) ? .forward : .reverse
    }

    func compare(_ lhs: MacSongRow, _ rhs: MacSongRow) -> ComparisonResult {
        if lhs.position == rhs.position { return .orderedSame }
        return lhs.position < rhs.position ? .orderedAscending : .orderedDescending
    }
}

// MARK: - Cells

private struct MacSongAvailability: ViewModifier {
    let songId: String

    @Environment(PlayerStore.self) private var player

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.opacity(player.isSongAvailable(songId) ? 1 : 0.5)
        }
    }
}

/// The title, with the song's menu at the column's end while the pointer is
/// on the row, as other lists show it.
private struct MacSongTitleCell: View {
    let song: Song
    let tag: SongRowTag
    let hover: MacSongRowHover
    let isSelected: Bool
    let loadMore: () -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @Environment(\.backgroundProminence) private var backgroundProminence

    var body: some View {
        WithPerceptionTracking {
            let isCurrent = player.currentSong?.id == song.id
            HStack(spacing: 6) {
                Text(song.title)
                    .foregroundStyle(isCurrent ? accentStyle : AnyShapeStyle(.primary))
                    .lineLimit(1)
                if song.explicitStatus == .explicit {
                    ExplicitBadge()
                }
                Spacer(minLength: 4)
                // At the column's end, so the title keeps its place in every row.
                if isCurrent {
                    NowPlayingIndicator(isPlaying: player.isPlaying, size: 13)
                        .foregroundStyle(accentStyle)
                }
                menu(for: song)
                    .opacity(hover.row == tag ? 1 : 0)
            }
            .onAppear { loadMore() }
        }
    }

    private func menu(for song: Song) -> some View {
        let label = t("playlist.buttons.options", ["name": song.title])
        return Menu {
            SongMenuItems(song: song)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(menuStyle)
                .frame(width: 20, height: 18)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        // A borderless button would tint the dots, on a selected row too.
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .help(label)
    }

    private var usesSelectedForeground: Bool {
        isSelected || backgroundProminence == .increased
    }

    /// The accent color would not show on a selected row.
    private var accentStyle: AnyShapeStyle {
        usesSelectedForeground ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.tint)
    }

    private var menuStyle: AnyShapeStyle {
        usesSelectedForeground ? AnyShapeStyle(Color.primary) : AnyShapeStyle(theme.palette.mutedForeground)
    }
}

/// Whether the song is on this Mac.
private struct MacSongBadgeCell: View {
    let song: Song

    var body: some View {
        SongCacheBadge(songId: song.id)
            .frame(maxWidth: .infinity)
    }
}

private struct MacSongTextCell: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .lineLimit(1)
        }
    }
}

private struct MacSongNumberCell: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

/// A favorite's heart. Pointing at the cell shows one to click for other songs.
private struct MacSongFavoriteCell: View {
    let song: Song
    let isSelected: Bool

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t
    @Environment(\.backgroundProminence) private var backgroundProminence
    @State private var isHovered = false

    var body: some View {
        WithPerceptionTracking {
            let isFavorite = favorites.isFavorite(.song, id: song.id)
            let label = t(isFavorite ? "options.unlike" : "options.like")
            Button {
                Task { await favorites.toggle(.song, id: song.id) }
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(style(isFavorite: isFavorite))
                    .opacity(isFavorite || isHovered ? 1 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityLabel(label)
            .help(label)
        }
    }

    private func style(isFavorite: Bool) -> AnyShapeStyle {
        if isSelected || backgroundProminence == .increased { return AnyShapeStyle(Color.primary) }
        guard isFavorite else { return AnyShapeStyle(.secondary) }
        // Red, as the player's and the detail headers' hearts and the web.
        return AnyShapeStyle(Color.red)
    }
}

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
            .refreshable { await collection.refresh() }
            // Rows go by their position, so they are other songs now.
            .appOnChange(of: query) { selection = [] }
        }
    }

    private var table: some View {
        let rows = rowsCache.rows(of: collection)
        return Table(of: MacSongRow.self, selection: $selection, sortOrder: sortOrder) {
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
        // The system's stripes would replace the theme's page color.
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .ignoresSafeArea(.container, edges: .bottom)
        .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
            SongSelectionMenuItems(songs: songs(at: tags)) { playFirst(of: tags) }
        } primaryAction: { tags in
            playFirst(of: tags)
        }
        .padding(.horizontal, AppMetrics.macSongListInset)
    }

    // MARK: Columns

    @TableColumnBuilder<MacSongRow, MacSongOrder>
    private var titleColumns: some TableColumnContent<MacSongRow, MacSongOrder> {
        TableColumn(t("table.columns.title"), sortUsing: MacSongOrder(.title)) { row in
            cell(MacSongTitleCell(song: row.song, isSelected: selection.contains(row.id)) {
                collection.loadMoreIfNeeded(currentItem: row.song)
            })
        }
        .width(min: 100, ideal: 260)

        TableColumn("") { row in
            cell(MacSongBadgeCell(song: row.song))
        }
        .width(18)

        TableColumn(t("table.columns.duration"), sortUsing: MacSongOrder(.duration)) { row in
            MacSongNumberCell(text: Formatters.clock(TimeInterval(row.song.duration)))
        }
        .width(min: 52, ideal: 56, max: 100)
        .alignment(.trailing)
    }

    @TableColumnBuilder<MacSongRow, MacSongOrder>
    private var detailColumns: some TableColumnContent<MacSongRow, MacSongOrder> {
        TableColumn(t("table.columns.artist"), sortUsing: MacSongOrder(.artist)) { row in
            MacSongTextCell(text: row.song.artistLine)
        }
        .width(min: 70, ideal: 150)

        TableColumn(t("table.columns.album"), sortUsing: MacSongOrder(.album)) { row in
            MacSongTextCell(text: row.song.album)
        }
        .width(min: 70, ideal: 170)

        TableColumn(t("table.columns.genres"), sortUsing: MacSongOrder(.genre)) { row in
            MacSongTextCell(text: row.song.genre)
        }
        .width(min: 46, ideal: 90)

        // A heart for a header, as Apple Music has, keeps the column as narrow
        // as its hearts.
        TableColumn(
            Text(Image(systemName: "heart")).accessibilityLabel(t("table.columns.favorite")),
            sortUsing: MacSongOrder(.favorite)
        ) { row in
            cell(MacSongFavoriteCell(song: row.song, isSelected: selection.contains(row.id)))
        }
        .width(min: 28, ideal: 32, max: 60)
        .alignment(.center)

        TableColumn(t("table.columns.plays"), sortUsing: MacSongOrder(.playCount)) { row in
            MacSongNumberCell(text: row.song.playCount.map(String.init))
        }
        .width(min: 40, ideal: 48, max: 100)
        .alignment(.trailing)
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

/// The title, with the song's menu at the column's end.
private struct MacSongTitleCell: View {
    let song: Song
    let isSelected: Bool
    let loadMore: () -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.backgroundProminence) private var backgroundProminence

    /// A row as high as a selectable list's song row. The inset table pads
    /// each row by 4 points above and below its cells.
    private static let height = AppMetrics.selectableSongArtwork + 2 * AppMetrics.macSongRowContentInset - 2 * 4

    var body: some View {
        WithPerceptionTracking {
            let isCurrent = player.currentSong?.id == song.id
            HStack(spacing: 6) {
                if isCurrent {
                    NowPlayingIndicator(isPlaying: player.isPlaying, size: 13)
                        .foregroundStyle(accentStyle)
                }
                Text(song.title)
                    .foregroundStyle(isCurrent ? accentStyle : AnyShapeStyle(.primary))
                    .lineLimit(1)
                if song.explicitStatus == .explicit {
                    ExplicitBadge()
                }
                Spacer(minLength: 4)
                menu(for: song)
            }
            .frame(minHeight: Self.height)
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
                .foregroundStyle(accentStyle)
                .frame(width: 20, height: 18)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .help(label)
    }

    /// The accent color would not show on a selected row.
    private var accentStyle: AnyShapeStyle {
        isSelected || backgroundProminence == .increased ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.tint)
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
        return AnyShapeStyle(.tint)
    }
}

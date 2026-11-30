#if !os(macOS)
import AonsokuKit
import Perception
import SwiftUI

/// The songs of a page as rows, with the artist and the album in columns
/// where there is room for them. A list by name is grouped by letter. A Mac
/// has a table of the same name instead.
struct SongCollectionView<Empty: View>: View {
    let collection: PagedCollection<Song>
    let query: SongListQuery
    let pageTitle: String
    /// Asks for another order, which a table's headers do.
    let order: (_ sort: SongSort, _ ascending: Bool) -> Void
    /// A phone has Play and Shuffle above the rows.
    let playback: LibraryPlayback
    let play: (_ index: Int) -> Void
    @ViewBuilder let empty: Empty

    @State private var rowsCache = LetteredRowsCache<Song>()
    @State private var width: CGFloat = 0

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The least width with columns for the artist and the album.
    private let columnsWidth: CGFloat = 640

    var body: some View {
        WithPerceptionTracking {
            let rows = rowsCache.rows(of: collection, by: query.letterName)
            AppList {
                if !collection.isEmpty, sizeClass != .regular {
                    PlayShuffleButtons {
                        playback.play()
                    } shuffle: {
                        playback.shuffle()
                    }
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
                }
                ForEach(rows.rows) { row in
                    WithPerceptionTracking {
                        switch row {
                        case let .letter(letter):
                            LetterHeadingRow(letter: letter)
                        case let .items(songs, isFirst, isLast):
                            // A letter's group needs no lines around it.
                            songRow(
                                songs[songs.startIndex],
                                at: songs.startIndex,
                                isFirst: isFirst && rows.letters.isEmpty,
                                isLast: isLast && rows.letters.isEmpty
                            )
                        }
                    }
                }
                if collection.phase == .loadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .themedRow(plain: true)
                }
            }
            .padSidebarPageHeading(pageTitle, trailingItems: 3, keepsTitle: true)
            .listStyle(.plain)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .letterIndex(rows)
            .pagedStates(collection) { empty }
            .refreshable { await collection.refresh() }
        }
    }

    private func songRow(_ song: Song, at position: Int, isFirst: Bool, isLast: Bool) -> some View {
        SongRow(
            song: song,
            layout: layout,
            marksFavorite: query.scope != .favorites,
            isFirst: isFirst,
            isLast: isLast
        ) { play(position) }
            .onAppear { collection.loadMoreIfNeeded(currentItem: song) }
            .themedRow(plain: true)
    }

    private var layout: SongRowLayout {
        guard sizeClass == .regular, width >= columnsWidth else { return .stacked }
        return .columns(artistWidth: (width * 0.22).rounded())
    }
}
#endif

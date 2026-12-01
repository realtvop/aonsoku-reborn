import AonsokuKit
import Perception
import SwiftUI

/// The albums of a page as tiles or rows. On iOS a list by name is grouped by
/// letter.
struct AlbumCollectionView<Empty: View>: View {
    let collection: PagedCollection<Album>
    let query: AlbumListQuery
    let layout: CollectionLayout
    let pageTitle: String
    /// The groups of buttons beside the title.
    var trailingItems = 3
    /// A phone has Play and Shuffle above the albums.
    let playback: LibraryPlayback
    @ViewBuilder let empty: Empty

    @State private var rowsCache = LetteredRowsCache<Album>()
    @State private var width: CGFloat = 0

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let columns = layout == .grid ? gridColumns : 1
            let rows = rowsCache.rows(of: collection, by: query.letterName, columns: columns)
            Group {
                switch layout {
                case .grid: grid(rows, columns: columns)
                case .list: list(rows)
                }
            }
            .letterIndex(rows)
            .pagedStates(collection) { empty }
            .refreshable { await collection.refresh() }
        }
    }

    // MARK: Grid

    private func grid(_ rows: LetteredRows<Album>, columns: Int) -> some View {
        AppPageScroll {
            VStack(spacing: 0) {
                if showsPlayButtons {
                    playButtons
                        .padding(.bottom, 16)
                }
                if rows.letters.isEmpty {
                    AlbumGrid(collection: collection, caption: query.caption, minimumWidth: tileWidth)
                } else if columns > 0 {
                    LetteredTileGrid(rows: rows, columns: columns) { album in
                        AlbumTile(album: album, caption: query.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .padSidebarPageHeading(pageTitle, trailingItems: trailingItems, keepsTitle: true)
    }

    /// The least width of a tile.
    private var tileWidth: CGFloat {
        sizeClass == .regular ? 180 : 150
    }

    /// How many tiles fit beside the index; none until the width is known.
    private var gridColumns: Int {
        guard width > 0 else { return 0 }
        let margin = Layout.margin(sizeClass)
        let spacing = LetteredTileGrid<Album, AlbumTile>.spacing
        let room = width - margin - max(margin, LetterIndexBar.width)
        return max(2, Int((room + spacing) / (tileWidth + spacing)))
    }

    // MARK: List

    private func list(_ rows: LetteredRows<Album>) -> some View {
        AppList {
            if showsPlayButtons {
                playButtons
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
            }
            ForEach(rows.rows) { row in
                WithPerceptionTracking {
                    switch row {
                    case let .letter(letter):
                        LetterHeadingRow(letter: letter)
                    case let .items(albums, _, _):
                        albumRow(albums[albums.startIndex])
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
        .padSidebarPageHeading(pageTitle, trailingItems: trailingItems, keepsTitle: true)
        .listStyle(.plain)
    }

    private func albumRow(_ album: Album) -> some View {
        AlbumRow(album: album, caption: query.caption)
            .onAppear { collection.loadMoreIfNeeded(currentItem: album) }
            .themedRow(plain: true)
    }

    // MARK: Playback

    private var showsPlayButtons: Bool {
        !collection.isEmpty && sizeClass != .regular
    }

    private var playButtons: some View {
        PlayShuffleButtons {
            playback.play()
        } shuffle: {
            playback.shuffle()
        }
    }
}

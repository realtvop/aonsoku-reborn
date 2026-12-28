import AonsokuKit
import Perception
import SwiftUI

// MARK: - Layout

enum Layout {
    /// Leading and trailing page margin in scrolling pages: the web's 1rem
    /// on a phone, which also lines up with the large title.
    static func margin(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? 32 : 16
    }

    /// The least width of a cover in a grid, which makes two columns on a
    /// phone, as on the web. A Mac window can be narrower than an iPad's
    /// page, where 180 would leave two covers half again as wide; at 160 it
    /// keeps three, and five as wide as before in the default window.
    static func tileWidth(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        #if os(macOS)
        160
        #else
        sizeClass == .regular ? 180 : 150
        #endif
    }

    static func shelfTileWidth(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? 180 : 160
    }

    /// Whether the songs of a playlist the user may edit move by dragging
    /// them on its page, as on a Mac. On touch screens (iPhone and iPad) the
    /// Edit playlist form puts them in order instead.
    static var movesPlaylistSongsInPlace: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    static let shelfSpacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 28
    /// The corner radius of a cover `side` points across, the one rule for
    /// every cover: a thumbnail is as round as a 48-point row's (5 points),
    /// so the mini player and the player bar no longer look rounder than the
    /// rows; a large cover keeps at least the 6 points of a 160-point tile
    /// and grows with it.
    nonisolated static func artworkRadius(side: CGFloat) -> CGFloat {
        min(side * 5 / 48, max(6, side * 6 / 160))
    }
    static let sidebarArtworkSize: CGFloat = 24
}

extension View {
    /// Applies the page margin for the current size class.
    func pageMargins() -> some View {
        modifier(PageMarginsModifier())
    }

    /// List row insets as tight as the web's mobile rows: `vertical` above
    /// and below and the page margins at the sides, less `trailingInset` for
    /// a row whose trailing button brings its own padding. iOS 26's default
    /// row insets make rows half again as tall.
    func compactRowInsets(vertical: CGFloat = AppMetrics.rowVerticalInset, trailingInset: CGFloat = 0) -> some View {
        modifier(CompactRowInsetsModifier(vertical: vertical, trailingInset: trailingInset))
    }

    /// Compact insets, except in a selectable Mac list, where the row takes the
    /// song rows' leading edge so covers and titles line up with the songs.
    @ViewBuilder
    func albumListRowInsets(vertical: CGFloat, selectable: Bool) -> some View {
        #if os(macOS)
        if selectable {
            listRowInsets(EdgeInsets(
                top: vertical,
                leading: AppMetrics.macSongRowContentInset,
                bottom: vertical,
                trailing: AppMetrics.macSongRowContentInset
            ))
        } else {
            compactRowInsets(vertical: vertical)
        }
        #else
        compactRowInsets(vertical: vertical)
        #endif
    }
}

private struct CompactRowInsetsModifier: ViewModifier {
    let vertical: CGFloat
    let trailingInset: CGFloat

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.appListHorizontalInset) private var listInset
    @Environment(\.letterIndexInset) private var letterIndexInset

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let margin = Layout.margin(sizeClass) - listInset
            let trailing = margin - trailingInset + letterIndexInset
            content.listRowInsets(EdgeInsets(top: vertical, leading: margin, bottom: vertical, trailing: trailing))
        }
    }
}

private struct PageMarginsModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.appListHorizontalInset) private var listInset

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.padding(.horizontal, Layout.margin(sizeClass) - listInset)
        }
    }
}

/// Shrinks tiles slightly while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WithPerceptionTracking {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(duration: 0.25), value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// Immediate press feedback without moving a row or changing its layout.
struct TouchFeedbackStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WithPerceptionTracking {
            configuration.label
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

extension ButtonStyle where Self == TouchFeedbackStyle {
    static var touchFeedback: TouchFeedbackStyle { TouchFeedbackStyle() }
}

// MARK: - Headers

/// A title and its disclosure chevron, centered vertically without extra height.
/// The caller supplies the font for both the title and the symbol.
struct TitleDisclosureLabel<Title: View>: View {
    @ViewBuilder let title: Title

    var body: some View {
        WithPerceptionTracking {
            HStack(alignment: .center, spacing: 6) {
                title
                Image(systemName: "chevron.forward")
                    .imageScale(.small)
                    .themeForeground(.mutedForeground)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
    }
}

/// A shelf title in Poppins. With a route, the title and chevron link to
/// the full list at the title's intrinsic height.
struct SectionHeader: View {
    let title: String
    var route: AppRoute?
    /// An optional spoken destination hint for the title link.
    var moreTitle: String?

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let route {
                    AppNavigationLink(route: route) {
                        TitleDisclosureLabel {
                            heading
                        }
                        .displayFont(.section)
                        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.touchFeedback)
                    .hoverEffect(.highlight)
                    .accessibilityHint(moreTitle ?? t("generic.seeMore"))
                } else {
                    heading
                        .displayFont(.section)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var heading: some View {
        // Concrete colors keep plain list headers from dimming the title.
        Text(title)
            .foregroundStyle(Color.primary)
            .lineLimit(1)
    }
}

// MARK: - Tiles

/// A link to a page. It pushes through the router: on a Mac so the toolbar
/// sees its history, on iOS because UIKit stacks follow the router's paths.
/// An iOS link also tells the artwork zoom that the page opens from it.
struct AppNavigationLink<Label: View>: View {
    let route: AppRoute
    @ViewBuilder let label: () -> Label

    @Environment(Router.self) private var router

    var body: some View {
        Button(action: open, label: label)
    }

    private func open() {
        #if os(iOS)
        NavigationSignposts.beginTransition("Push")
        DetailZoom.noteLinkPush(route)
        #endif
        router.navigate(to: route)
    }
}

extension View {
    /// The button style of a link that is a whole list row: the list's own
    /// row on iOS, a plain row on a Mac, where a list draws buttons bordered.
    @ViewBuilder
    func appRowLinkStyle() -> some View {
        #if os(macOS)
        buttonStyle(.plain)
        #else
        self
        #endif
    }

    /// The label of a link that is a whole list row: on iOS, in the primary
    /// color with the disclosure chevron a `NavigationLink` row has.
    @ViewBuilder
    func appRowLinkLabel() -> some View {
        #if os(iOS)
        HStack(spacing: 8) {
            foregroundStyle(Color.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        #else
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        #endif
    }
}

/// A form row opening a page, with its disclosure chevron. On a Mac it is
/// drawn as a row of the form rather than as a push button.
struct AppFormLink<Label: View>: View {
    let route: AppRoute
    @ViewBuilder let label: () -> Label

    var body: some View {
        #if os(macOS)
        AppNavigationLink(route: route) {
            HStack(spacing: 8) {
                label()
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .themeForeground(.mutedForeground)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #else
        AppNavigationLink(route: route) {
            label().appRowLinkLabel()
        }
        #endif
    }
}

/// Tile text sizes. iOS text styles render about 2pt smaller on macOS, so the
/// Mac uses one step up for titles and captions.
extension Font {
    static var tileTitle: Font {
        #if os(macOS)
            .body.weight(.semibold)
        #else
            .subheadline.weight(.semibold)
        #endif
    }

    static var tileCaption: Font {
        #if os(macOS)
            .callout
        #else
            .caption
        #endif
    }
}

/// An album cover with its title and artist, linking to the album.
struct AlbumTile: View {
    enum Caption {
        case artist
        case year
    }

    let album: Album
    var caption: Caption = .artist

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppNavigationLink(route: .album(album)) {
                VStack(alignment: .leading, spacing: 8) {
                    ArtworkImage(id: album.coverArt)
                        .detailZoomSource(.album(album.id))
                        .appHoverPlayButton(label: t("options.play")) {
                            Task { await player.playAlbum(id: album.id) }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(album.name)
                                .lineLimit(1)
                            #if os(macOS)
                                .help(album.name)
                            #endif
                            if album.explicitStatus == .explicit {
                                ExplicitBadge()
                            }
                        }
                        .font(.tileTitle)
                        .foregroundStyle(Color.primary)
                        HStack(spacing: 4) {
                            Text(captionText)
                                .lineLimit(1)
                            AlbumCacheBadge(albumId: album.id)
                        }
                        .font(.tileCaption)
                        .themeForeground(.mutedForeground)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressable)
            .contextMenu {
                AlbumMenuItems(album: album)
            }
        }
    }

    private var captionText: String { caption.text(for: album) }
}

extension AlbumTile.Caption {
    func text(for album: Album) -> String {
        switch self {
        case .artist: album.artistLine
        case .year: album.year.map(String.init) ?? album.artistLine
        }
    }
}

/// An album in a list: cover, title, and its artist or year.
struct AlbumRow: View {
    let album: Album
    var caption: AlbumTile.Caption = .artist
    /// Says that it is an album, among results of every kind.
    var namesKind = false

    @Environment(Localizer.self) private var t
    @Environment(\.appRowsSelectable) private var rowsSelectable

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork()
            AppNavigationLink(route: .album(album)) {
                HStack(spacing: 12) {
                    ArtworkImage(id: album.coverArt, size: .small)
                        .detailZoomSource(.album(album.id))
                        .frame(width: artworkSize, height: artworkSize)
                        .frame(width: rowsSelectable ? AppMetrics.selectableSongArtwork : artworkSize, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(album.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            if album.explicitStatus == .explicit {
                                ExplicitBadge()
                            }
                        }
                        HStack(spacing: 4) {
                            Text(captionText)
                                .lineLimit(1)
                            AlbumCacheBadge(albumId: album.id)
                        }
                        .font(.footnote)
                        .themeForeground(.mutedForeground)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            #if os(macOS)
            .buttonStyle(.plain)
            #endif
            .listRowSeparator(.hidden)
            .albumListRowInsets(vertical: 4, selectable: rowsSelectable)
            .contextMenu {
                AlbumMenuItems(album: album)
            }
        }
    }

    private var captionText: String {
        let text = caption.text(for: album)
        return namesKind ? "\(t("album.headline")) · \(text)" : text
    }
}

/// A playlist cover with its name and length, linking to the playlist.
struct PlaylistTile: View {
    let playlist: Playlist

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppNavigationLink(route: .playlist(id: playlist.id)) {
                VStack(alignment: .leading, spacing: 8) {
                    PlaylistArtwork(
                        playlistId: playlist.id,
                        coverArt: playlist.coverArt
                    )
                        .detailZoomSource(.playlist(playlist.id))
                        .appHoverPlayButton(
                            label: t("options.play"),
                            isEnabled: playlist.songCount > 0
                        ) {
                            Task { await player.playPlaylist(id: playlist.id) }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.displayName(t))
                            .font(.tileTitle)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        #if os(macOS)
                            .help(playlist.displayName(t))
                        #endif
                        HStack(spacing: 4) {
                            Text(t("playlist.songCount", count: playlist.songCount))
                                .lineLimit(1)
                            PlaylistCacheBadge(playlistId: playlist.id)
                        }
                        .font(.tileCaption)
                        .themeForeground(.mutedForeground)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressable)
            .contextMenu {
                PlaylistMenuItems(playlist: playlist)
            }
        }
    }
}

/// A round artist portrait with the name under it.
struct ArtistTile: View {
    let artist: Artist

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppNavigationLink(route: .artist(id: artist.id, name: artist.name)) {
                VStack(spacing: 8) {
                    ArtworkImage(id: artist.coverArt, isCircular: true, placeholder: "music.mic")
                        .appHoverPlayButton(label: t("options.play")) {
                            Task { await player.playArtist(id: artist.id, name: artist.name) }
                        }
                    Text(artist.name)
                        .font(.tileTitle)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressable)
            .contextMenu {
                ArtistMenuItems(artist: artist)
            }
        }
    }
}

// MARK: - Collections

/// A horizontal row of albums that snaps to tile edges.
struct AlbumShelf: View {
    let albums: [Album]
    var caption: AlbumTile.Caption = .artist
    var tileWidth: CGFloat?

    var body: some View {
        WithPerceptionTracking {
            Shelf(items: albums, tileWidth: tileWidth) { album in
                WithPerceptionTracking {
                    AlbumTile(album: album, caption: caption)
                }
            }
        }
    }
}

/// A horizontal, snapping row of tiles. Without a fixed tile width, it fits
/// roughly three tiles on a phone and five and a half on a wide iPad window.
struct Shelf<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    /// Tenths of the width each tile takes on a phone.
    var compactSpan = 3
    var tileWidth: CGFloat?
    @ViewBuilder let tile: (Item) -> Tile

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.appListHorizontalInset) private var listInset

    var body: some View {
        WithPerceptionTracking {
            let isRegular = sizeClass == .regular
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Layout.shelfSpacing) {
                    ForEach(items) { item in
                        WithPerceptionTracking {
                            if let tileWidth {
                                tile(item)
                                    .frame(width: tileWidth)
                                    .appShelfCoverTile()
                            } else {
                                tile(item)
                                    .appContainerRelativeFrame(
                                        .horizontal,
                                        count: isRegular ? 11 : 10,
                                        span: isRegular ? 2 : compactSpan,
                                        spacing: Layout.shelfSpacing
                                    )
                                    .appShelfCoverTile()
                            }
                        }
                    }
                }
                .appScrollTargetLayout()
            }
            .appShelfSnapping()
            .scrollIndicators(.never)
            .appScrollClipDisabled()
            .appHorizontalScrollMargins(Layout.margin(sizeClass) - listInset)
            .appShelfPaging()
        }
    }
}

/// A grid of albums that loads the next page as it scrolls.
struct AlbumGrid: View {
    let collection: PagedCollection<Album>
    var caption: AlbumTile.Caption = .artist

    var body: some View {
        WithPerceptionTracking {
            TileGrid {
                WithPerceptionTracking {
                    ForEach(collection.items) { album in
                        WithPerceptionTracking {
                            AlbumTile(album: album, caption: caption)
                                .onAppear { collection.loadMoreIfNeeded(currentItem: album) }
                        }
                    }
                }
            }
            if collection.phase == .loadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding()
            }
        }
    }
}

/// An adaptive grid with the page margins, for tiles.
struct TileGrid<Content: View>: View {
    /// The least width of a tile; nil for that of covers.
    var minimumWidth: CGFloat?
    @ViewBuilder let content: Content

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let width = minimumWidth ?? Layout.tileWidth(sizeClass)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: width), spacing: 16, alignment: .top)],
                alignment: .leading,
                spacing: 24
            ) {
                content
            }
            .pageMargins()
        }
    }
}

// MARK: - Songs

/// What a song row shows before the title.
enum SongRowLeading: Equatable {
    case artwork
    case number(Int?)
    case none
}

/// What a song row shows under the title.
enum SongRowSubtitle: Equatable {
    case artist
    /// The album and year, for an artist's songs.
    case album
    case none
}

/// Where a song row has the artist.
enum SongRowLayout: Equatable {
    /// Under the title, as its subtitle.
    case stacked
    /// Beside the title, in a column as wide as given, with the album in
    /// another. For lists wide enough.
    case columns(artistWidth: CGFloat)
    #if os(macOS)
    case macPlaylist(MacPlaylistColumns)
    #endif
}

/// A song in a list, like the web's mobile song rows: cover or number,
/// title and artist, its download state, length and a menu. On iOS, separators
/// start at the title, with full-width list boundaries, and swipe actions
/// queue or manage downloads. In a selectable Mac list, a click selects
/// the row, and hovering reveals play and menu buttons.
struct SongRow: View {
    let song: Song
    var leading: SongRowLeading = .artwork
    var subtitle: SongRowSubtitle = .artist
    var layout = SongRowLayout.stacked
    var showsDuration = true
    /// Shows a heart on a favorite song.
    var marksFavorite = true
    var context: SongMenuContext = .standard
    var isFirst = false
    var isLast = false
    var isSelected = false
    var isListRow = true
    /// The row also moves within its list (`onMove`).
    var isMovable = false
    /// What the row is on a source's page, which adds its actions there and
    /// Add to Library.
    var source: CompanionSong?
    let play: () -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(CompanionStore.self) private var companion
    @Environment(DownloadsStore.self) private var downloads
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    #if os(macOS)
    @Environment(\.backgroundProminence) private var backgroundProminence
    #endif
    @Environment(\.displayScale) private var displayScale
    @Environment(\.appRowsSelectable) private var rowsSelectable
    @State private var isHovered = false

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            ZStack(alignment: .trailing) {
                activation

                if let addItem {
                    CompanionAddButton(item: addItem)
                        .padding(.trailing, AppMetrics.iconButton)
                }
                let optionsLabel = t("playlist.buttons.options", ["name": song.title])
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(metadataStyle)
                        .frame(width: 28, height: 28)
                        #if os(macOS)
                        .contentShape(Circle())
                        #endif
                }
                .appButtonMenu()
                #if os(macOS)
                // A borderless button draws the symbol in the accent color, which
                // a selected row's highlight hides, and answers clicks on the
                // symbol alone.
                .buttonStyle(.plain)
                #else
                .buttonStyle(.borderless)
                #endif
                .menuIndicator(.hidden)
                .opacity(showsMenuButton ? 1 : 0)
                .contentShape([.interaction, .hoverEffect], Circle())
                .hoverEffect(.highlight)
                .frame(width: AppMetrics.iconButton, height: AppMetrics.iconButton)
                .accessibilityLabel(optionsLabel)
                .help(optionsLabel)
            }
            #if os(macOS)
            .listRowSeparator(.hidden)
            .padding(.vertical, AppMetrics.macSongRowContentInset)
            .overlay(alignment: .bottom) {
                if rowsSelectable, !isLast, !usesSelectedForeground {
                    rowSeparator
                        .padding(.leading, separatorLeadingInset)
                }
            }
            .listRowInsets(AppMetrics.macSongRowInsets)
            #else
            .overlay(alignment: .top) {
                WithPerceptionTracking {
                    if isFirst {
                        rowSeparator
                    }
                }
            }
            .overlay(alignment: .bottom) {
                WithPerceptionTracking {
                    if isLast {
                        rowSeparator
                    }
                }
            }
            .listRowSeparator(isLast ? .hidden : .visible, edges: .bottom)
            .listRowSeparator(isFirst ? .hidden : .automatic, edges: .top)
            .listRowSeparatorTint(theme.palette.border)
            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            .compactRowInsets(vertical: 0, trailingInset: 8)
            #endif
            .modifier(RowContextMenu(isEnabled: !rowsSelectable) {
                menuItems
            })
            .appSwipeActions(edge: .leading, allowsFullSwipe: true) {
                if source?.isPlayable != false {
                    EnqueueSwipeActions(songs: [song])
                }
            }
            .appSwipeActions(edge: .trailing, allowsFullSwipe: false) {
                if case let .playlist(id, index) = context {
                    // The row stays until the removal is confirmed.
                    Button {
                        router.playlistSongRemoval = PlaylistSongRemoval(
                            playlistId: id,
                            index: index,
                            songId: song.id
                        )
                    } label: {
                        Label(t("options.playlist.removeSong"), systemImage: "minus.circle")
                    }
                    .tint(.red)
                    SongDownloadSwipeAction(song: song, removeTint: .orange)
                } else if let source, song.isCompanionPreview {
                    CompanionAddSwipeAction(result: source.result)
                } else {
                    SongDownloadSwipeAction(song: song)
                }
            }
            // Only a library song can go to a playlist.
            .appDraggableSongs(movesInList: isMovable) { song.isCompanionPreview ? [] : [song] }
            .onHover { isHovered = $0 }
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if let source {
            CompanionResultMenuItems(result: source.result, context: context)
        } else {
            SongMenuItems(song: song, context: context)
        }
    }

    private var addItem: CompanionAddItem? {
        source.flatMap { companion.addItem(for: $0.result) }
    }

    /// The room its buttons take at the end.
    private var buttonsWidth: CGFloat {
        AppMetrics.iconButton * (addItem == nil ? 1 : 2) + 4
    }

    /// Plays on a tap, unless the list selects its rows and plays them itself.
    @ViewBuilder
    private var activation: some View {
        if rowsSelectable {
            rowContent
                .padding(.trailing, buttonsWidth)
                .frame(minHeight: AppMetrics.selectableSongArtwork)
                .contentShape(.rect)
        } else {
            #if os(macOS)
            let leadingInset: CGFloat = 8
            let verticalInset: CGFloat = 0
            #else
            let listInset: CGFloat = 4
            let leadingInset = isListRow ? listInset : 8
            let verticalInset = isListRow ? listInset : 0
            #endif
            Button(action: play) {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                rowContent
                    .padding(.leading, leadingInset)
                    .padding(.trailing, buttonsWidth)
                    .frame(minHeight: AppMetrics.rowHeight)
                    #if os(macOS)
                    .background { hoverHighlight }
                    #endif
                    .contentShape(.interaction, shape)
                    // Keep the vertical row padding inside the hover shape so
                    // the highlight reaches the separators on both edges.
                    .padding(.vertical, verticalInset)
                    .contentShape(.hoverEffect, shape)
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .padding(.leading, -leadingInset)
        }
    }

    private var rowContent: some View {
        columns
            .opacity(source?.isPlayable == false || !player.isSongAvailable(song.id) ? 0.5 : 1)
    }

    @ViewBuilder
    private var columns: some View {
        switch layout {
        case .stacked:
            HStack(spacing: 12) {
                markedLeadingView
                titles
                Spacer(minLength: 4)
                SongCacheBadge(songId: song.id)
                if showsDuration { duration }
            }
        case let .columns(artistWidth):
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    markedLeadingView
                    titles
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                column(song.artistLine)
                    .frame(width: artistWidth, alignment: .leading)
                column(song.album)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Keeps its place in every row, with a badge or without.
                ZStack { SongCacheBadge(songId: song.id) }
                    .frame(width: 16)
                if showsDuration {
                    duration.frame(minWidth: 36, alignment: .trailing)
                }
            }
        #if os(macOS)
        case let .macPlaylist(columns):
            MacPlaylistColumnsRow(columns: columns) {
                HStack(spacing: 12) {
                    markedLeadingView
                    titles
                }
            } cell: { column in
                Text(playlistColumnText(column))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(metadataStyle)
                    .lineLimit(1)
            } status: {
                SongCacheBadge(songId: song.id)
            }
        #endif
        }
    }

    #if os(macOS)
    private func playlistColumnText(_ column: MacPlaylistColumn) -> String {
        switch column {
        case .artist: song.artistLine
        case .album: song.album
        case .plays: song.playCount?.formatted() ?? "–"
        case .quality: Formatters.quality(of: song) ?? "–"
        case .duration: Formatters.clock(TimeInterval(song.duration))
        }
    }
    #endif

    private func column(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(metadataStyle)
            .lineLimit(1)
    }

    private var duration: some View {
        Text(Formatters.clock(TimeInterval(song.duration)))
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(metadataStyle)
    }

    /// The play button a pointer over a Mac song row shows.
    private var showsHoverPlay: Bool {
        #if os(macOS)
        isHovered && !isCurrent
        #else
        rowsSelectable && isHovered && !isCurrent
        #endif
    }

    /// A Mac shows the menu button under the pointer only, as Apple Music
    /// does; a right click opens the same menu.
    private var showsMenuButton: Bool {
        #if os(macOS)
        isHovered
        #else
        !rowsSelectable || isHovered
        #endif
    }

    #if os(macOS)
    /// The web's row hover, around the cover and over the row's insets, for
    /// rows outside a list, which draws its own selection.
    @ViewBuilder
    private var hoverHighlight: some View {
        if isHovered {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .themeFill(.accent)
                .padding(.vertical, -AppMetrics.macSongRowContentInset)
        }
    }
    #endif

    private var hoverPlayButton: some View {
        Button(action: play) {
            Image(systemName: "play.fill")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(t("options.play"))
        .accessibilityLabel(t("options.play"))
    }

    private var rowSeparator: some View {
        Rectangle()
            .fill(theme.palette.border)
            .frame(height: 1 / displayScale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    #if os(macOS)
    private var separatorLeadingInset: CGFloat {
        switch leading {
        case .artwork: AppMetrics.selectableSongArtwork + 12
        case .number: 26 + 12
        case .none: 0
        }
    }
    #endif

    private var isCurrent: Bool {
        guard let id = player.currentSong?.id else { return false }
        // It can still play from its source after the library got it.
        return id == song.id || (source?.result.previewSong?.id == id)
    }

    private var usesSelectedForeground: Bool {
        #if os(macOS)
        isSelected || backgroundProminence == .increased
        #else
        false
        #endif
    }

    private var metadataStyle: AnyShapeStyle {
        usesSelectedForeground ? AnyShapeStyle(Color.primary) : AnyShapeStyle(theme.palette.mutedForeground)
    }

    private var playbackStyle: AnyShapeStyle {
        usesSelectedForeground ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.tint)
    }

    private var titleStyle: AnyShapeStyle {
        if usesSelectedForeground { return AnyShapeStyle(Color.primary) }
        return isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary)
    }

    private var subtitleText: String? {
        #if os(macOS)
        if case let .macPlaylist(columns) = layout {
            return columns.subtitle(album: song.album, artist: song.artistLine)
        }
        #endif
        guard layout == .stacked else { return nil }
        switch subtitle {
        case .artist:
            return song.artistLine
        case .album:
            let parts = [song.album, song.year.map(String.init) ?? ""].filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .none:
            return nil
        }
    }

    /// The iOS list inset leaves space for the heart beside the cover or number.
    private var marksFavoriteInMargin: Bool {
        #if os(macOS)
        false
        #else
        isListRow
        #endif
    }

    private var markedLeadingView: some View {
        leadingView.overlay(alignment: .leading) {
            if marksFavorite && marksFavoriteInMargin {
                FavoriteMark(songId: song.id)
                    .offset(x: -13)
            }
        }
    }

    @ViewBuilder
    private var leadingView: some View {
        switch leading {
        case .artwork:
            let size = rowsSelectable ? AppMetrics.selectableSongArtwork : AppMetrics.rowArtwork()
            SongArtwork(song: song)
                .frame(width: size, height: size)
                .overlay {
                    WithPerceptionTracking {
                        if isCurrent {
                            ArtworkShape()
                                .fill(.black.opacity(0.4))
                            NowPlayingIndicator(isPlaying: player.isPlaying, size: 18)
                                .foregroundStyle(.white)
                        } else if showsHoverPlay {
                            ArtworkShape()
                                .fill(.black.opacity(0.35))
                            hoverPlayButton
                                .foregroundStyle(.white)
                        }
                    }
                }
        case let .number(number):
            Group {
                if isCurrent {
                    NowPlayingIndicator(isPlaying: player.isPlaying)
                        .foregroundStyle(playbackStyle)
                } else if showsHoverPlay {
                    hoverPlayButton
                        .foregroundStyle(playbackStyle)
                } else {
                    Text(number.map(String.init) ?? "")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(metadataStyle)
                }
            }
            .frame(minWidth: 26)
        case .none:
            EmptyView()
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(song.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(titleStyle)
                    .lineLimit(1)
                if song.explicitStatus == .explicit {
                    ExplicitBadge()
                }
                if marksFavorite && !marksFavoriteInMargin {
                    FavoriteMark(songId: song.id, color: usesSelectedForeground ? .primary : .red)
                }
            }
            if let subtitleText {
                Text(subtitleText)
                    .font(.footnote)
                    .foregroundStyle(metadataStyle)
                    .lineLimit(1)
            }
        }
        // The separator starts under the title, as in Apple Music.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

/// A small red heart on a favorite song, as the player's.
struct FavoriteMark: View {
    let songId: String
    var color: Color = .red

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if favorites.isFavorite(.song, id: songId) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(color)
                    .accessibilityLabel(t("table.columns.favorite"))
            }
        }
    }
}

/// A row's own context menu, which a Mac list that selects its rows
/// replaces with the menu for its selection.
private struct RowContextMenu<Items: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu { items() }
        } else {
            content
        }
    }
}

/// Tags a song row in a selectable list by its position, since a list can
/// hold a song more than once.
struct SongRowTag: Hashable {
    let position: Int
}

/// A song's cover, or its album's when the setting asks for it and the
/// album is not set to track covers. A Companion preview's cover carries
/// `CompanionPreviewBadge`.
struct SongArtwork: View {
    let song: Song
    var size: ArtworkSize = .small
    /// Nil follows `Layout.artworkRadius(side:)`.
    var cornerRadius: CGFloat?

    @Environment(AlbumTrackCoverStore.self) private var trackCovers

    var body: some View {
        WithPerceptionTracking {
            ArtworkImage(
                id: song.coverArtId(trackCovers.policy),
                size: size,
                cornerRadius: cornerRadius
            )
            // Every player surface draws a song's cover here, the shared
            // player artwork and the queue rows included.
            .overlay {
                if song.isCompanionPreview {
                    CompanionPreviewBadge(songId: song.id)
                }
            }
        }
    }
}

/// The web's equalizer on the song that is playing: four bars bouncing
/// from the bottom, still while paused or with Reduce Motion.
struct NowPlayingIndicator: View {
    let isPlaying: Bool
    var size: CGFloat = 16

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each bar's height in the web icon's 24-point box, the scales its
    /// keyframes move between and its delay.
    private static let bars: [(height: CGFloat, from: CGFloat, to: CGFloat, delay: Double)] = [
        (14, 0.4, 0.8, 0),
        (20, 0.9, 0.4, 0.07),
        (18, 0.7, 1, 0.14),
        (12, 0.6, 1, 0.07),
    ]
    private static let period = 0.6

    var body: some View {
        WithPerceptionTracking {
            let isAnimating = isPlaying && !reduceMotion
            TimelineView(.animation(paused: !isAnimating)) { context in
                Canvas { canvas, canvasSize in
                    let unit = canvasSize.width / 24
                    let time = context.date.timeIntervalSinceReferenceDate
                    for (index, bar) in Self.bars.enumerated() {
                        var scale = bar.from
                        if isAnimating {
                            let phase = ((time - bar.delay) / Self.period).truncatingRemainder(dividingBy: 1)
                            let eased = (1 - cos(2 * .pi * phase)) / 2
                            scale = bar.from + (bar.to - bar.from) * eased
                        }
                        let height = bar.height * unit * scale
                        let rect = CGRect(
                            x: (1 + 6 * CGFloat(index)) * unit,
                            y: canvasSize.height - 2 * unit - height,
                            width: 4 * unit,
                            height: height
                        )
                        canvas.fill(Path(roundedRect: rect, cornerRadius: unit), with: .foreground)
                    }
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }
}

/// The "E" mark on explicit songs and albums.
struct ExplicitBadge: View {
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Image(systemName: "e.square.fill")
                .font(.caption)
                .foregroundStyle(style)
                .accessibilityLabel(t("native.explicit"))
        }
    }
}

/// Play Next is first so a full leading swipe runs it. A partial swipe offers both actions.
struct EnqueueSwipeActions: View {
    let songs: [Song]

    @Environment(PlayerStore.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button {
                player.enqueue(songs, position: .next, announcingWith: toasts)
            } label: {
                Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
            }
            .tint(.indigo)
            Button {
                player.enqueue(songs, position: .last, announcingWith: toasts)
            } label: {
                Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
            }
            .tint(.orange)
        }
    }
}

/// Download or remove download, for a song row's trailing swipe.
struct SongDownloadSwipeAction: View {
    let song: Song
    var removeTint: Color = .red

    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            switch downloads.state(ofSong: song.id) {
            case .cached(.explicit, _), .downloading:
                // Not a destructive role: the row stays in the list while
                // only its offline copy is removed.
                Button {
                    Task { await downloads.remove(songIds: [song.id]) }
                } label: {
                    Label(t("options.removeDownload"), systemImage: "trash")
                }
                .tint(removeTint)
            default:
                Button {
                    Task { await downloads.download(songs: [song]) }
                } label: {
                    Label(t("options.download"), systemImage: "arrow.down.circle")
                }
                .tint(.blue)
            }
        }
    }
}

enum QueueSymbol {
    static let playNext = "text.line.first.and.arrowtriangle.forward"
    static let playLast = "text.line.last.and.arrowtriangle.forward"
}

extension PlayerStore {
    /// Queues `songs` and confirms it with a short toast.
    func enqueue(
        _ songs: [Song],
        position: QueueInsertPosition,
        announcingWith toasts: ToastCenter
    ) {
        enqueue(songs, position: position)
        switch position {
        case .next:
            toasts.show(.key("options.playNext"), style: .success, systemImage: QueueSymbol.playNext)
        case .last:
            toasts.show(.key("options.addLast"), style: .success, systemImage: QueueSymbol.playLast)
        }
    }
}

// MARK: - Download state

/// A song's offline state: downloaded, saved by a smart rule, downloading,
/// or kept after the server removed it. Songs only in the playback cache
/// show nothing.
struct SongCacheBadge: View {
    let songId: String

    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            Group {
                switch downloads.state(ofSong: songId) {
                case .notCached:
                    EmptyView()
                case let .downloading(progress):
                    ProgressRing(progress: progress)
                        .accessibilityLabel(t("offline.badge.downloading"))
                case let .cached(source, removedFromServer):
                    if removedFromServer {
                        Image(systemName: "exclamationmark.icloud")
                            .accessibilityLabel(t("offline.badge.orphan"))
                    } else if source == .explicit {
                        Image(systemName: "arrow.down.circle.fill")
                            .accessibilityLabel(t("offline.badge.downloaded"))
                    } else if source == .smart {
                        Image(systemName: "arrow.down.circle.dotted")
                            .accessibilityLabel(t("offline.badge.smart"))
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

struct AlbumCacheBadge: View {
    let albumId: String
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)

    @Environment(DownloadsStore.self) private var downloads

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            CollectionCacheIndicator(state: downloads.state(ofAlbum: albumId), style: style)
        }
    }
}

struct PlaylistCacheBadge: View {
    let playlistId: String

    @Environment(DownloadsStore.self) private var downloads

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            CollectionCacheIndicator(state: downloads.state(ofPlaylist: playlistId))
        }
    }
}

private struct CollectionCacheIndicator: View {
    let state: CollectionCacheState
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                switch state {
                case .notCached:
                    EmptyView()
                case let .downloading(completed, total):
                    ProgressRing(progress: total > 0 ? Double(completed) / Double(total) : nil)
                        .accessibilityLabel(t("offline.badge.downloading"))
                case .cached:
                    Image(systemName: "arrow.down.circle.fill")
                        .accessibilityLabel(t("offline.badge.downloaded"))
                }
            }
            .font(.caption)
            .foregroundStyle(style)
        }
    }
}

/// A small circular progress indicator; spins when the progress is unknown.
struct ProgressRing: View {
    let progress: Double?
    var diameter: CGFloat = 13
    #if os(macOS)
    @Environment(\.backgroundProminence) private var backgroundProminence
    #endif

    var body: some View {
        WithPerceptionTracking {
            if let progress {
                ZStack {
                    Circle()
                        .stroke(.quaternary, lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(min(progress, 1), 0.03))
                        .stroke(progressStyle, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.3), value: progress)
                }
                .frame(width: diameter, height: diameter)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: diameter, height: diameter)
            }
        }
    }

    private var progressStyle: AnyShapeStyle {
        #if os(macOS)
        if backgroundProminence == .increased { return AnyShapeStyle(.primary) }
        #endif
        return AnyShapeStyle(.tint)
    }
}

// MARK: - Page states

/// A page's first load.
struct LoadingStateView: View {
    var body: some View {
        WithPerceptionTracking {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 80)
        }
    }
}

/// A failed load, with a retry button. Offline, it says so instead of
/// showing the network error.
struct ErrorStateView: View {
    let message: String?
    let retry: () -> Void

    @Environment(NetworkMonitor.self) private var network
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppUnavailableView {
                if network.isOnline {
                    Label(t("native.error.title"), systemImage: "exclamationmark.triangle")
                } else {
                    Label(t("offline.disconnected"), systemImage: "wifi.slash")
                }
            } description: {
                if let message, network.isOnline {
                    Text(message)
                }
            } actions: {
                Button(t("native.generic.retry"), action: retry)
                    .appGlassButtonStyle()
            }
        }
    }
}

/// Nothing to show, with an optional action.
struct EmptyStateView<Actions: View>: View {
    let title: String
    let systemImage: String
    var description: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        WithPerceptionTracking {
            AppUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let description {
                    Text(description)
                }
            } actions: {
                actions
            }
        }
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(title: String, systemImage: String, description: String? = nil) {
        self.init(title: title, systemImage: systemImage, description: description) {
            EmptyView()
        }
    }
}

extension View {
    /// Shows a paged list's first load, failure or emptiness over it. The
    /// list stays in place underneath, so the title, search field and pull
    /// to refresh keep working.
    func pagedStates<Item: Identifiable & Sendable, Empty: View>(
        _ collection: PagedCollection<Item>,
        @ViewBuilder empty: () -> Empty
    ) -> some View {
        overlay {
            PagedStates(collection: collection, empty: empty())
        }
    }
}

private struct PagedStates<Item: Identifiable & Sendable, Empty: View>: View {
    let collection: PagedCollection<Item>
    let empty: Empty

    var body: some View {
        WithPerceptionTracking {
            if collection.isEmpty {
                switch collection.phase {
                case .idle, .loading, .loadingMore:
                    LoadingStateView()
                case let .failed(message):
                    ErrorStateView(message: message) { collection.retry() }
                case .loaded:
                    empty
                }
            }
        }
    }
}

extension View {
    /// `pagedStates` for a list that loads all at once: shows the first
    /// load, a failure or emptiness over the list.
    func loadStates<Empty: View>(
        _ phase: LoadPhase,
        isEmpty: Bool,
        retry: @escaping () -> Void,
        @ViewBuilder empty: () -> Empty
    ) -> some View {
        overlay {
            LoadStates(phase: phase, isEmpty: isEmpty, retry: retry, empty: empty())
        }
    }
}

private struct LoadStates<Empty: View>: View {
    let phase: LoadPhase
    let isEmpty: Bool
    let retry: () -> Void
    let empty: Empty

    var body: some View {
        WithPerceptionTracking {
            if isEmpty {
                switch phase {
                case .idle, .loading:
                    LoadingStateView()
                case let .failed(message):
                    ErrorStateView(message: message, retry: retry)
                case .loaded:
                    empty
                }
            }
        }
    }
}

/// A capsule over the content that says the app is offline, or that the
/// server does not answer.
struct OfflineBanner: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if !network.canReachServer {
                Label(t(network.isOnline ? "offline.disconnected" : "offline.mode"), systemImage: "wifi.slash")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .appGlass(in: .capsule)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

extension View {
    /// Shows the offline capsule under the navigation bar while offline;
    /// the page scrolls beneath it.
    func offlineBanner() -> some View {
        modifier(OfflineBannerModifier())
    }
}

private struct OfflineBannerModifier: ViewModifier {
    @Environment(NetworkMonitor.self) private var network

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .appBannerInset {
                    OfflineBanner()
                        .frame(maxWidth: .infinity)
                }
                .animation(.smooth, value: network.canReachServer)
        }
    }
}

// MARK: - Play buttons

/// The web's action row, centered: Shuffle, the long primary Play and any
/// `trailing` actions, such as the favorite heart. Only Play sits on Liquid
/// Glass; the others are bare symbols in the accent color.
struct PlayShuffleButtons<Trailing: View>: View {
    var canPlay = true
    /// False for a single song, which has nothing to shuffle.
    var canShuffle = true
    /// Centered on a phone; leading beside an iPad header.
    var alignment: Alignment = .center
    let play: () -> Void
    let shuffle: () -> Void
    @ViewBuilder var trailing: Trailing

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 20) {
                ActionIconButton(systemImage: "shuffle", label: t("shortcuts.playback.shuffle"), action: shuffle)
                    .disabled(!canShuffle)
                PlayButton(label: t("options.play"), action: play)
                    .disabled(!canPlay)
                trailing
            }
            .frame(maxWidth: .infinity, alignment: alignment)
        }
    }
}

extension PlayShuffleButtons where Trailing == ActionSpacer {
    /// Without a trailing action, a space as wide as Shuffle keeps Play in
    /// the middle.
    init(
        canShuffle: Bool = true,
        alignment: Alignment = .center,
        play: @escaping () -> Void,
        shuffle: @escaping () -> Void
    ) {
        self.init(canShuffle: canShuffle, alignment: alignment, play: play, shuffle: shuffle) {
            ActionSpacer()
        }
    }
}

/// An empty slot the size of an `ActionIconButton`.
struct ActionSpacer: View {
    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
        }
    }
}

/// The long Play capsule in the theme's primary color, on Liquid Glass.
/// Themes with a light primary get a dark label.
struct PlayButton: View {
    let label: String
    let action: () -> Void

    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                Label(label, systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.palette.primaryForeground)
                    .lineLimit(1)
                    .frame(minWidth: 112, minHeight: 30)
            }
            .appGlassButtonStyle(prominent: true)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .contentShape(.hoverEffect, Capsule())
            .hoverEffect(.lift)
        }
    }
}

/// A bare symbol beside Play, for Shuffle, the heart or a download: the
/// accent color unless `foreground` says otherwise, dimmed while disabled.
struct ActionIconButton: View {
    let systemImage: String
    let label: String
    var foreground: AnyShapeStyle = AnyShapeStyle(.tint)
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(foreground)
                    .frame(width: 48, height: 48)
                    .contentShape([.interaction, .hoverEffect], Circle())
                    .appSymbolTransition()
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .opacity(isEnabled ? 1 : 0.4)
            .accessibilityLabel(label)
            .help(label)
        }
    }
}

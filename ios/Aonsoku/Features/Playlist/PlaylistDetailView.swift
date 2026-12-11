import AonsokuKit
import Perception
import SwiftUI

/// A playlist, laid out like the web's playlist page: the cover, name and
/// description over a band of the cover's color, Shuffle, Play and the
/// download button, then the songs in playlist order and their total
/// length. On iOS and iPadOS, a row swipe offers song removal. On a Mac and
/// at regular iPad width, the songs of the user's own playlist move by
/// dragging them, and each drop is saved.
struct PlaylistDetailView: View {
    let playlistId: String

    @State private var detail: PlaylistDetail?
    @State private var phase = LoadPhase.idle
    @State private var loadedKey: ReloadKey?
    @State private var palette: ArtworkPalette?
    @State private var isDescriptionExpanded = false
    @State private var headerHeight: CGFloat = 360
    @State private var selection = Set<SongRowTag>()
    /// Favorite songs Delete is about to unlike, until the user confirms.
    @State private var pendingUnlike: [String]?
    /// Where each song was when the playlist was read. With the song's ID it
    /// keys its row, which keeps it as the row moves; a song can repeat.
    @State private var rowKeys: [Int] = []
    /// A dragged order waiting for the save in flight.
    @State private var pendingOrder: [Song]?
    /// While dragged orders are saved, the songs in the order the server
    /// last took, which a failed save brings back.
    @State private var savedOrder: [Song]?
    /// Dragged orders are being saved, so a reload keeps the page's order.
    @State private var isSavingOrder = false
    #if os(macOS)
    @AppStorage("mac.playlist.columns.v1") private var storedSongColumns = Data()
    @State private var songListWidth: CGFloat = 0
    @State private var resizingColumn: (column: MacPlaylistColumn, width: CGFloat)?
    #endif

    @Environment(AppModel.self) private var app
    @Environment(FavoritesStore.self) private var favorites
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(NetworkMonitor.self) private var network
    @Environment(PlayerStore.self) private var player
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(Router.self) private var router
    @Environment(SessionStore.self) private var session
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.locale) private var locale

    /// A finished sync or an edit to any playlist reloads the page.
    private struct ReloadKey: Equatable {
        var library: Int
        var playlists: Int
        var favorites: Int
    }

    private var isFavorites: Bool {
        playlistId == Playlist.favoritesID
    }

    private var reloadKey: ReloadKey {
        ReloadKey(
            library: sync.revision,
            playlists: playlists.revision,
            favorites: isFavorites ? favorites.revision : 0
        )
    }

    /// The loaded playlist, or the one in the playlist list while it loads.
    private var playlist: Playlist? {
        if let detail { return detail.playlist }
        if isFavorites { return Playlist.favoritesSummary(favorites: favorites, t: t) }
        return playlists.playlists.first { $0.id == playlistId }
    }

    private var displayTitle: String {
        playlist?.displayName(t) ?? ""
    }

    private var songs: [Song] {
        detail?.songs ?? []
    }

    private var isOwned: Bool {
        playlist?.isOwned(by: session.account?.username) ?? false
    }

    private var isEditable: Bool {
        !isFavorites && isOwned
    }

    /// The page shows the playlist in its own order, so on a wide page the
    /// user's own songs move by dragging them.
    private var movesSongsInPlace: Bool {
        isEditable && songs.count > 1 && Layout.movesPlaylistSongsInPlace
    }

    private var moveAction: ((IndexSet, Int) -> Void)? {
        guard movesSongsInPlace else { return nil }
        return { offsets, destination in
            moveSongs(from: offsets, to: destination)
        }
    }

    private var rows: [PlaylistSongRowItem] {
        let songs = songs
        let keys = rowKeys.count == songs.count ? rowKeys : Array(songs.indices)
        return songs.indices.map { index in
            PlaylistSongRowItem(
                position: index,
                id: .init(key: keys[index], songId: songs[index].id),
                song: songs[index]
            )
        }
    }

    /// Empty playlists show the placeholder, as on the web.
    private var coverArt: String? {
        guard let playlist, playlist.songCount > 0 || !songs.isEmpty else { return nil }
        return playlist.coverArt
    }

    private var margin: CGFloat {
        Layout.margin(sizeClass)
    }

    var body: some View {
        WithPerceptionTracking {
            AppList(selection: $selection) {
                if let playlist {
                    header(playlist)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            headerHeight = height
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    if sizeClass != .regular {
                        playButtons(playlist)
                            .listRowInsets(EdgeInsets(top: 8, leading: margin, bottom: 12, trailing: margin))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    songRows(playlist)
                    footer
                }
            }
            .appSelectableListStyle()
            #if os(macOS)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                songListWidth = max(0, width.rounded() - 2 * AppMetrics.macSongListInset)
            }
            #endif
            .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
                SongSelectionMenuItems(
                    songs: selectedSongs(tags),
                    context: singleContext(tags),
                    playlistRemoval: removal(tags)
                ) { playFirst(of: tags) }
            } primaryAction: { tags in
                playFirst(of: tags)
            }
            .appDeleteCommand(perform: deleteSelectionAction)
            .alert(
                t("playlist.form.removeSong.title", count: pendingUnlike?.count ?? 1),
                isPresented: isConfirmingUnlike,
                presenting: pendingUnlike
            ) { ids in
                Button(t("options.unlike"), role: .destructive) {
                    pendingUnlike = nil
                    selection.removeAll()
                    Task { await favorites.setFavorite(songIds: ids, isFavorite: false) }
                }
                Button(t("generic.cancel"), role: .cancel) {}
            }
            .overlay {
                WithPerceptionTracking {
                    if playlist == nil {
                        if case let .failed(message) = phase {
                            ErrorStateView(message: message) {
                                Task { await refreshIfNeeded() }
                            }
                        } else {
                            LoadingStateView()
                        }
                    }
                }
            }
            .artworkPalette(isFavorites ? nil : coverArt, into: $palette)
            .detailBand(effectivePalette, headerHeight: headerHeight)
            .themedBackground()
            .padPageTitle(playlist.map { $0.displayName(t) })
            .scrollRevealedTitle(
                displayTitle,
                threshold: sizeClass == .regular ? 200 : 290,
                headerIsDark: theme.palette.isDark
            )
            .appPageAction {
                WithPerceptionTracking {
                    Menu {
                        if let playlist {
                            PlaylistMenuItems(playlist: playlist, isDetailPage: true)
                        }
                    } label: {
                        Label(
                            t("playlist.buttons.options", ["name": displayTitle]),
                            systemImage: "ellipsis"
                        )
                    }
                    .disabled(playlist == nil)
                }
            }
            .offlineBanner()
            .task(id: reloadKey) {
                await refreshIfNeeded()
            }
            .appRefreshable {
                if isFavorites {
                    await favorites.load()
                }
                await load()
            }
        }
    }

    private var effectivePalette: ArtworkPalette? {
        if isFavorites { return PlaylistArtwork.favoritesPalette }
        return palette ?? coverArt.flatMap { app.artwork.immediatePalette(for: $0) }
    }

    private var deleteSelectionAction: (() -> Void)? {
        guard !selection.isEmpty else { return nil }
        if isEditable {
            guard removal(selection) != nil else { return nil }
            return { router.playlistSongRemoval = removal(selection) }
        }
        // Asks first, as removing songs from a playlist does.
        if isFavorites {
            return { pendingUnlike = selectedSongs(selection).map(\.id) }
        }
        return nil
    }

    private var isConfirmingUnlike: Binding<Bool> {
        Binding(
            get: { pendingUnlike != nil },
            set: { if !$0 { pendingUnlike = nil } }
        )
    }

    // MARK: - Header

    private func header(_ playlist: Playlist) -> some View {
        DetailHeader(
            kind: t("playlist.headline"),
            title: playlist.displayName(t),
            metadata: metadata(playlist),
            palette: effectivePalette,
            drawsBand: false
        ) {
            PlaylistArtwork(
                playlistId: playlistId,
                coverArt: coverArt,
                size: .large
            )
            .detailZoomDestination(.playlist(playlistId))
        } subtitle: {
            description(playlist)
        } actions: {
            playButtons(playlist)
        }
    }

    /// The owner of a shared playlist, its length and whether it is
    /// public, like the web's header badges.
    private func metadata(_ playlist: Playlist) -> [MetadataItem] {
        var items: [MetadataItem] = []
        if let owner = playlist.owner, !owner.isEmpty, !isOwned {
            items.append(MetadataItem(text: owner))
        }
        let count = songs.isEmpty ? playlist.songCount : songs.count
        if count > 0 {
            items.append(MetadataItem(text: t("playlist.songCount", count: count)))
        }
        let duration = songs.isEmpty ? playlist.duration : songs.reduce(0) { $0 + $1.duration }
        if duration > 0 {
            items.append(MetadataItem(text: Formatters.totalDuration(duration, locale: locale)))
        }
        if playlist.isPublic {
            items.append(MetadataItem(text: t("playlist.form.labels.isPublic")))
        }
        return items
    }

    private func playButtons(_ playlist: Playlist) -> some View {
        PlayShuffleButtons(
            canShuffle: songs.count > 1,
            alignment: sizeClass == .regular ? .leading : .center
        ) {
            play(playlist, shuffle: false)
        } shuffle: {
            play(playlist, shuffle: true)
        } trailing: {
            PlaylistDownloadButton(playlistId: playlist.id)
        }
        .disabled(songs.isEmpty)
    }

    /// The comment in two lines at first; a tap shows all of it.
    @ViewBuilder
    private func description(_ playlist: Playlist) -> some View {
        let text = playlist.comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty {
            Text(RichText.linkified(text))
                .font(.subheadline)
                .opacity(0.8)
                .lineLimit(isDescriptionExpanded ? nil : 2)
                .contentShape(.rect)
                .onTapGesture {
                    withAnimation(.smooth) {
                        isDescriptionExpanded.toggle()
                    }
                }
        }
    }

    private func selectedSongs(_ tags: Set<SongRowTag>) -> [Song] {
        tags.map(\.position).sorted().compactMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    private func singleContext(_ tags: Set<SongRowTag>) -> SongMenuContext {
        guard isEditable, tags.count == 1, let index = tags.first?.position else { return .standard }
        return .playlist(id: playlistId, index: index)
    }

    /// The selected positions to remove, in the user's own playlist, with
    /// the song shown at each. Positions past the list are left out.
    private func removal(_ tags: Set<SongRowTag>) -> PlaylistSongRemoval? {
        guard isEditable else { return nil }
        let entries = tags.map(\.position).sorted()
            .filter { songs.indices.contains($0) }
            .map { PlaylistEntry(index: $0, songId: songs[$0].id) }
        guard !entries.isEmpty else { return nil }
        return PlaylistSongRemoval(playlistId: playlistId, entries: entries)
    }

    private func playFirst(of tags: Set<SongRowTag>) {
        guard let playlist,
              let first = tags.map(\.position).filter({ songs.indices.contains($0) }).min()
        else { return }
        play(playlist, startingAt: first, shuffle: false)
    }

    private func play(_ playlist: Playlist, startingAt index: Int? = nil, shuffle: Bool) {
        guard !songs.isEmpty else { return }
        player.play(
            songs,
            startingAt: index,
            shuffle: shuffle,
            source: isFavorites ? nil : .playlist(playlist.id),
            sourceName: playlist.displayName(t)
        )
    }

    // MARK: - Songs

    #if os(macOS)
    private var songColumnPreferences: MacPlaylistColumnPreferences {
        (try? JSONDecoder().decode(MacPlaylistColumnPreferences.self, from: storedSongColumns)) ?? .init()
    }

    private var songColumns: MacPlaylistColumns {
        var preferences = songColumnPreferences
        if let resizingColumn {
            preferences.widths[resizingColumn.column] = resizingColumn.width
        }
        return MacPlaylistColumns(width: songListWidth, preferences: preferences)
    }

    private func saveSongColumnPreferences(_ preferences: MacPlaylistColumnPreferences) {
        if let encoded = try? JSONEncoder().encode(preferences) {
            storedSongColumns = encoded
        }
    }

    private func resizeSongColumn(_ column: MacPlaylistColumn, to width: CGFloat?, commit: Bool) {
        guard let width else {
            if resizingColumn?.column == column { resizingColumn = nil }
            return
        }
        let adjustedWidth = songColumns.resizedWidth(width, for: column)
        if commit {
            var preferences = songColumnPreferences
            preferences.widths[column] = adjustedWidth
            saveSongColumnPreferences(preferences)
            resizingColumn = nil
        } else {
            resizingColumn = (column, adjustedWidth)
        }
    }

    private func songColumnHeader(_ columns: MacPlaylistColumns) -> some View {
        MacPlaylistColumnsRow(columns: columns) {
            Text(t("table.columns.title"))
                .lineLimit(1)
                .padding(.leading, AppMetrics.selectableSongArtwork + 12)
        } cell: { column in
            let title = t(column.labelKey)
            MacPlaylistColumnHeading(
                title: title,
                resizeLabel: t("native.mac.playlist.resizeColumn", ["column": title]),
                alignment: column.alignment,
                isResizing: resizingColumn?.column == column
            ) { width in
                resizeSongColumn(column, to: width, commit: true)
            }
        } status: {
            Color.clear
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .padding(.trailing, AppMetrics.iconButton + 4)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.vertical, AppMetrics.macSongRowContentInset)
        .overlay {
            WithPerceptionTracking {
                MacPlaylistHeaderMouseArea(
                    columns: columns,
                    isActive: isSongColumnHeaderActive,
                    titles: Dictionary(uniqueKeysWithValues: MacPlaylistColumn.allCases.map { ($0, t($0.labelKey)) }),
                    resetTitle: t("native.mac.playlist.resetColumns"),
                    resize: resizeSongColumn,
                    setVisibility: setSongColumnVisibility,
                    reset: resetSongColumns
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            }
        }
        .listRowInsets(AppMetrics.macSongRowInsets)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .selectionDisabled()
        .accessibilityAddTraits(.isHeader)
    }

    private var isSongColumnHeaderActive: Bool {
        guard router.topLayer == .root, router.sheet == nil else { return false }
        if let route = router.sectionPaths[router.section]?.last {
            return route == .playlist(id: playlistId)
        }
        return router.section == .playlist(id: playlistId)
    }

    private func setSongColumnVisibility(_ column: MacPlaylistColumn, visible: Bool) {
        var preferences = songColumnPreferences
        preferences.visibility[column] = visible
        saveSongColumnPreferences(preferences)
    }

    private func resetSongColumns() {
        storedSongColumns = Data()
        resizingColumn = nil
    }
    #endif

    @ViewBuilder
    private func songRows(_ playlist: Playlist) -> some View {
        if !songs.isEmpty {
            #if os(macOS)
            let columns = songColumns
            songColumnHeader(columns)
            let layout = SongRowLayout.macPlaylist(columns)
            let showsDuration = true
            #else
            let layout = SongRowLayout.stacked
            let showsDuration = sizeClass == .regular
            #endif
            let isMovable = movesSongsInPlace
            ForEach(rows) { row in
                WithPerceptionTracking {
                    let index = row.position
                    let tag = SongRowTag(position: index)
                    SongRow(
                        song: row.song,
                        layout: layout,
                        showsDuration: showsDuration,
                        marksFavorite: !isFavorites,
                        context: isEditable ? .playlist(id: playlist.id, index: index) : .standard,
                        isFirst: index == 0,
                        isLast: index == songs.count - 1,
                        isSelected: selection.contains(tag),
                        isMovable: isMovable
                    ) {
                        play(playlist, startingAt: index, shuffle: false)
                    }
                    .listRowBackground(Color.clear)
                    .tag(tag)
                }
            }
            .onMove(perform: moveAction)
        } else {
            Group {
                if detail == nil {
                    if case let .failed(message) = phase {
                        ErrorStateView(message: message) {
                            Task { await refreshIfNeeded() }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                } else if !isFavorites, playlist.songCount > 0, !network.isOnline {
                    EmptyStateView(
                        title: t("album.detail.songsUnavailableTitle"),
                        systemImage: "icloud.slash",
                        description: t("album.detail.songsUnavailable")
                    )
                } else if isFavorites {
                    EmptyStateView(
                        title: t("favorites.noSongs"),
                        systemImage: "heart"
                    )
                } else {
                    EmptyStateView(
                        title: t("native.songs.empty"),
                        systemImage: "music.note.list",
                        description: t("playlist.noSongList")
                    )
                }
            }
            .frame(minHeight: 220)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// "24 songs, 1 hr 32 min".
    @ViewBuilder
    private var footer: some View {
        if !songs.isEmpty {
            let duration = songs.reduce(0) { $0 + $1.duration }
            Text("\(t("playlist.songCount", count: songs.count)), \(Formatters.totalDuration(duration, locale: locale))")
                .font(.footnote)
                .themeForeground(.mutedForeground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .compactRowInsets(vertical: 0)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    // MARK: - Moving songs

    /// Moves the dropped rows at once and saves the new order. A selection
    /// holds positions, so it follows its songs to their new ones.
    private func moveSongs(from offsets: IndexSet, to destination: Int) {
        guard var moved = detail else { return }
        let songs = moved.songs
        guard !offsets.isEmpty,
              offsets.allSatisfy({ songs.indices.contains($0) }),
              (0...songs.count).contains(destination)
        else { return }
        // The position each row comes from.
        var origins = Array(songs.indices)
        origins.move(fromOffsets: offsets, toOffset: destination)
        guard origins != Array(songs.indices) else { return }
        let keys = rowKeys.count == songs.count ? rowKeys : Array(songs.indices)
        moved.songs = origins.map { songs[$0] }
        rowKeys = origins.map { keys[$0] }
        detail = moved
        if !selection.isEmpty {
            let selected = Set(selection.map(\.position))
            selection = Set(origins.indices.filter { selected.contains(origins[$0]) }.map(SongRowTag.init))
        }
        // A song moved beside the same song leaves the order as it was.
        if moved.songs.map(\.id) != songs.map(\.id) {
            saveOrder(moved.songs, replacing: songs)
        }
    }

    /// Saves one order at a time: drops made while a save is in flight only
    /// move the rows, and the latest order is sent once it ends.
    private func saveOrder(_ order: [Song], replacing previous: [Song]) {
        pendingOrder = order
        guard !isSavingOrder else { return }
        isSavingOrder = true
        savedOrder = previous
        Task { await savePendingOrders() }
    }

    private func savePendingOrders() async {
        let id = playlistId
        var failure: Error?
        while let order = pendingOrder {
            pendingOrder = nil
            do {
                try await playlists.saveDraggedOrder(id: id, songIds: order.map(\.id))
                savedOrder = order
            } catch {
                failure = error
                break
            }
        }
        if let failure {
            if failure is PlaylistChangedError {
                toasts.show(.key("playlist.form.changed"), style: .error)
            } else {
                toasts.show(.key("playlist.reorder.toast.error"), style: .error)
            }
            // Takes back the moves the server did not take, those dropped
            // during the save too, before the server's playlist arrives.
            if let savedOrder, var reverted = detail {
                reverted.songs = savedOrder
                show(reverted)
            }
        }
        pendingOrder = nil
        savedOrder = nil
        isSavingOrder = false
        // Bumps `revision`: the page reads the playlist from the server
        // again, which keeps the rows when it holds the saved order.
        await playlists.finishDraggedOrder(id: id, saved: failure == nil)
    }

    // MARK: - Loading

    /// Loads once per library sync and playlist edit, so returning to the
    /// page does not reload it.
    private func refreshIfNeeded() async {
        let key = reloadKey
        guard loadedKey != key else { return }
        guard await load() else { return }
        loadedKey = key
    }

    /// Shows the local copy at once, then the server's. Returns whether the
    /// page has a playlist to show.
    @discardableResult
    private func load() async -> Bool {
        let repository = app.repository
        if detail == nil, let cached = await repository.cachedPlaylist(id: playlistId) {
            show(cached)
        }
        if detail == nil {
            phase = .loading
        }
        do {
            let loaded = try await repository.playlist(id: playlistId)
            guard !Task.isCancelled else { return false }
            // The server may not have the dragged order yet. The end of the
            // save reads the playlist again.
            if !isSavingOrder {
                show(loaded)
            }
            phase = .loaded
            return true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            guard detail != nil else {
                phase = .failed(network.isOnline ? error.localizedDescription : t("offline.disconnected"))
                return false
            }
            // The local copy stays.
            phase = .loaded
            return true
        }
    }

    /// Shows `loaded`. Rows keep their keys while the songs keep their
    /// order. Otherwise positions select other songs, which Delete would
    /// then remove, so the selection clears.
    private func show(_ loaded: PlaylistDetail) {
        let ids = loaded.songs.map(\.id)
        if detail?.songs.map(\.id) != ids || rowKeys.count != ids.count {
            selection.removeAll()
            rowKeys = Array(ids.indices)
        }
        detail = loaded
    }
}

/// A song at its position on the page. Its ID is where it was read and the
/// song's, so the row stays the same as it moves.
private struct PlaylistSongRowItem: Identifiable {
    struct ID: Hashable {
        let key: Int
        let songId: String
    }

    let position: Int
    let id: ID
    let song: Song
}

import AonsokuKit
import Perception
import SwiftUI

/// Where a song menu appears, which adds the items that only make sense
/// there.
enum SongMenuContext: Equatable {
    case standard
    /// On the album's own page, which hides "Go to album".
    case album
    /// In a playlist the user owns; `index` is the song's position in it.
    case playlist(id: String, index: Int)
    /// In the play queue.
    case queue(QueueEntry)
    /// The current song's playback menu.
    case nowPlaying
}

/// The actions for one song, for menus and context menus. A Companion
/// preview is not a library song: it has the queue and playback actions, Add
/// to Library, and its album, artist and page at the source (no favorite,
/// playlist, info or download).
struct SongMenuItems: View {
    let song: Song
    var context: SongMenuContext = .standard

    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadsStore.self) private var downloads
    @Environment(ShuffleExclusionStore.self) private var shuffleExclusions
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                if !song.isCompanionPreview {
                    ControlGroup {
                        FavoriteButton(kind: .song, id: song.id)
                        Button {
                            router.present(.addToPlaylist([song]))
                        } label: {
                            Label(t("options.playlist.add"), systemImage: "text.badge.plus")
                        }
                    }
                }
                menuSections
            }
            .mediaMenuAppearance()
        }
    }

    @ViewBuilder
    private var menuSections: some View {
        if case let .queue(entry) = context {
            Section {
                Button(role: .destructive) {
                    player.remove(entries: [entry])
                } label: {
                    Label(t("options.removeFromQueue"), systemImage: "minus.circle")
                }
            }
        } else if context != .nowPlaying {
            Section {
                Button {
                    player.enqueue([song], position: .next, announcingWith: toasts)
                } label: {
                    Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
                }
                if !player.queue.userQueue.isEmpty {
                    Button {
                        player.enqueue([song], position: .last, announcingWith: toasts)
                    } label: {
                        Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                    }
                }
            }
        }
        if case let .playlist(id, index) = context {
            Section {
                Button(role: .destructive) {
                    router.playlistSongRemoval = PlaylistSongRemoval(playlistId: id, index: index, songId: song.id)
                } label: {
                    Label(t("options.playlist.removeSong"), systemImage: "text.badge.minus")
                }
            }
        }
        if context == .nowPlaying {
            Section {
                PlaybackMenuItems()
            }
        }
        if !song.isCompanionPreview {
            libraryActions
        } else {
            if let item = CompanionAddItem(preview: song) {
                Section {
                    CompanionAddMenuItem(item: item)
                }
            }
            Section {
                pageLinks
                if let provider = CompanionPreviewSong.provider(of: song.id) {
                    CompanionSourceLink(provider: provider, page: CompanionPreviewSong.webPage(of: song.id))
                }
            }
        }
    }

    /// To the song's album and artist: a preview's are at its source.
    @ViewBuilder
    private var pageLinks: some View {
        if context != .album, let albumId = song.albumId {
            Button {
                router.navigate(to: .album(id: albumId, preview: nil))
            } label: {
                Label(t("options.goto.album"), systemImage: "square.stack")
            }
        }
        if let artistId = song.artistId {
            Button {
                router.navigate(to: .artist(id: artistId, name: song.artist))
            } label: {
                Label(t("options.goto.artist"), systemImage: "music.mic")
            }
        }
    }

    @ViewBuilder
    private var libraryActions: some View {
        Section {
            pageLinks
            Button {
                router.present(.songInfo(song))
            } label: {
                Label(t("options.info"), systemImage: "info.circle")
            }
        }
        Section {
            // A song of a marked album is skipped whatever its own mark.
            let albumMarked = song.albumId.map { shuffleExclusions.isMarked(.album, id: $0) } ?? false
            Toggle(isOn: albumMarked ? .constant(true) : skipsInShuffle) {
                Label(t("options.skipInShuffle"), systemImage: "forward.end")
            }
            .disabled(albumMarked)
        }
        Section {
            songDownloadButton
        }
    }

    private var skipsInShuffle: Binding<Bool> {
        Binding(
            get: { shuffleExclusions.isMarked(.song, id: song.id) },
            set: { shuffleExclusions.set(.song, ids: [song.id], enabled: $0) }
        )
    }

    @ViewBuilder
    private var songDownloadButton: some View {
        let _ = downloads.revision
        switch downloads.state(ofSong: song.id) {
        case .cached(.explicit, _), .downloading:
            Button(role: .destructive) {
                Task { await downloads.remove(songIds: [song.id]) }
            } label: {
                Label(t("options.removeDownload"), systemImage: "trash")
            }
        default:
            Button {
                Task { await downloads.download(songs: [song]) }
            } label: {
                Label(t("options.download"), systemImage: "arrow.down.circle")
            }
        }
    }

}

/// The actions for the songs selected in a Mac list, or the one
/// right-clicked: Play first, since a click there only selects, then the
/// song's own menu for one song, or what applies to all of them for several.
struct SongSelectionMenuItems: View {
    let songs: [Song]
    /// The menu context when one song is selected.
    var context: SongMenuContext = .standard
    /// The selected positions in the user's own playlist, which can be
    /// removed from it.
    var playlistRemoval: PlaylistSongRemoval?
    let play: () -> Void

    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(FavoritesStore.self) private var favorites
    @Environment(DownloadsStore.self) private var downloads
    @Environment(ShuffleExclusionStore.self) private var shuffleExclusions
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if songs.count == 1, let song = songs.first {
                Button(action: play) {
                    Label(t("options.play"), systemImage: "play")
                }
                SongMenuItems(song: song, context: context)
            } else if !songs.isEmpty {
                severalSongs
                    .mediaMenuAppearance()
            }
        }
    }

    @ViewBuilder
    private var severalSongs: some View {
        Section {
            Button(action: play) {
                Label(t("options.play"), systemImage: "play")
            }
            Button {
                player.enqueue(songs, position: .next, announcingWith: toasts)
            } label: {
                Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
            }
            if !player.queue.userQueue.isEmpty {
                Button {
                    player.enqueue(songs, position: .last, announcingWith: toasts)
                } label: {
                    Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                }
            }
        }
        Section {
            Button {
                router.present(.addToPlaylist(songs))
            } label: {
                Label(t("options.playlist.add"), systemImage: "text.badge.plus")
            }
            let allFavorite = songs.allSatisfy { favorites.isFavorite(.song, id: $0.id) }
            Button {
                let ids = songs.map(\.id)
                Task { await favorites.setFavorite(songIds: ids, isFavorite: !allFavorite) }
            } label: {
                Label(
                    t(allFavorite ? "options.unlike" : "options.like"),
                    systemImage: allFavorite ? "heart.slash" : "heart"
                )
            }
        }
        Section {
            let _ = downloads.revision
            let states = songs.map { downloads.state(ofSong: $0.id) }
            if states.contains(where: { if case .cached(.explicit, _) = $0 { false } else { true } }) {
                Button {
                    Task { await downloads.download(songs: songs) }
                } label: {
                    Label(t("options.download"), systemImage: "arrow.down.circle")
                }
            }
            if states.contains(where: { if case .cached(.explicit, _) = $0 { true } else { false } }) {
                Button(role: .destructive) {
                    let ids = songs.map(\.id)
                    Task { await downloads.remove(songIds: ids) }
                } label: {
                    Label(t("options.removeDownload"), systemImage: "trash")
                }
            }
        }
        let libraryIds = songs.filter { !$0.isCompanionPreview }.map(\.id)
        if !libraryIds.isEmpty {
            Section {
                // Checked when every song is marked; choosing it then
                // unmarks them all, otherwise marks them all.
                Toggle(isOn: Binding(
                    get: { libraryIds.allSatisfy { shuffleExclusions.isMarked(.song, id: $0) } },
                    set: { shuffleExclusions.set(.song, ids: libraryIds, enabled: $0) }
                )) {
                    Label(t("options.skipInShuffle"), systemImage: "forward.end")
                }
            }
        }
        if let playlistRemoval {
            Section {
                Button(role: .destructive) {
                    router.playlistSongRemoval = playlistRemoval
                } label: {
                    Label(t("options.playlist.removeSong"), systemImage: "text.badge.minus")
                }
            }
        }
    }
}

/// Playback-specific actions shared by the song and radio menus.
private struct PlaybackMenuItems: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            SleepTimerMenu {
                Label(t("player.sleepTimer.title"), systemImage: "moon.zzz")
            }
            if player.currentSong != nil {
                Button {
                    router.present(.lyricsSettings)
                } label: {
                    Label(t("fullscreen.selectLyrics"), systemImage: "quote.bubble")
                }
            }
        }
    }
}

extension View {
    /// Menu controls use system colors, independently of the player's white
    /// foreground and the app's themed control tint. Destructive roles stay red.
    func mediaMenuAppearance() -> some View {
        foregroundStyle(.primary)
            .tint(nil)
            .symbolRenderingMode(.monochrome)
            .buttonStyle(.automatic)
    }
}

/// The actions for an album.
struct AlbumMenuItems: View {
    let album: Album
    var showsArtistLink = true
    var isDetailPage = false

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(PinnedHomeStore.self) private var pinned
    @Environment(AlbumTrackCoverStore.self) private var trackCovers
    @Environment(ShuffleExclusionStore.self) private var shuffleExclusions
    @Environment(DownloadsStore.self) private var downloads
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                ControlGroup {
                    PinButton(itemId: album.id, kind: .album)
                    collectionDownloadButton
                }
                Section {
                    if !isDetailPage {
                        Button {
                            Task { await player.playAlbum(id: album.id) }
                        } label: {
                            Label(t("options.play"), systemImage: "play")
                        }
                        Button {
                            Task { await player.playAlbum(id: album.id, shuffle: true) }
                        } label: {
                            Label(t("shortcuts.playback.shuffle"), systemImage: "shuffle")
                        }
                    }
                    Button {
                        withSongs { player.enqueue($0, position: .next, announcingWith: toasts) }
                    } label: {
                        Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
                    }
                    if !player.queue.userQueue.isEmpty {
                        Button {
                            withSongs { player.enqueue($0, position: .last, announcingWith: toasts) }
                        } label: {
                            Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                        }
                    }
                }
                Section {
                    Button {
                        withSongs { router.present(.addToPlaylist($0)) }
                    } label: {
                        Label(t("options.playlist.add"), systemImage: "text.badge.plus")
                    }
                    if !isDetailPage {
                        FavoriteButton(kind: .album, id: album.id)
                    }
                }
                if !isDetailPage, showsArtistLink, let artistId = album.artistId {
                    Button {
                        router.navigate(to: .artist(id: artistId, name: album.artist))
                    } label: {
                        Label(t("options.goto.artist"), systemImage: "music.mic")
                    }
                }
                Section {
                    if trackCovers.policy.useAlbumCover {
                        Toggle(isOn: usesTrackCovers) {
                            Label(t("options.alwaysUseTrackCovers"), systemImage: "photo.on.rectangle")
                        }
                    }
                    Toggle(isOn: skipsInShuffle) {
                        Label(t("options.skipInShuffle"), systemImage: "forward.end")
                    }
                }
            }
            .mediaMenuAppearance()
        }
    }

    /// Whether the album's songs keep their own covers while songs use
    /// album covers.
    private var usesTrackCovers: Binding<Bool> {
        Binding(
            get: { trackCovers.usesTrackCovers(albumId: album.id) },
            set: { trackCovers.setUsesTrackCovers($0, albumId: album.id) }
        )
    }

    private var skipsInShuffle: Binding<Bool> {
        Binding(
            get: { shuffleExclusions.isMarked(.album, id: album.id) },
            set: { shuffleExclusions.set(.album, ids: [album.id], enabled: $0) }
        )
    }

    @ViewBuilder
    private var collectionDownloadButton: some View {
        let _ = downloads.revision
        switch downloads.state(ofAlbum: album.id) {
        case .notCached:
            Button {
                Task { await downloads.download(albumId: album.id) }
            } label: {
                Label(t("options.download"), systemImage: "arrow.down.circle")
            }
        case .downloading, .cached:
            Button(role: .destructive) {
                Task { await downloads.remove(albumId: album.id) }
            } label: {
                Label(t("options.removeDownload"), systemImage: "trash")
            }
        }
    }

    private func withSongs(_ action: @escaping ([Song]) -> Void) {
        Task {
            do {
                action(try await app.repository.album(id: album.id).songs)
            } catch {
                toasts.show(error: error)
            }
        }
    }
}

/// The actions for a playlist. Editing and deleting are offered only for the
/// user's own playlists. Where the playlist's page does not move its songs by
/// dragging, the Edit playlist form also puts them in order.
struct PlaylistMenuItems: View {
    let playlist: Playlist
    var isDetailPage = false

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadsStore.self) private var downloads
    @Environment(SessionStore.self) private var session
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                ControlGroup {
                    PinButton(itemId: playlist.id, kind: .playlist)
                    collectionDownloadButton
                }
                Section {
                    if !isDetailPage {
                        Button {
                            Task { await player.playPlaylist(id: playlist.id) }
                        } label: {
                            Label(t("options.play"), systemImage: "play")
                        }
                        Button {
                            Task { await player.playPlaylist(id: playlist.id, shuffle: true) }
                        } label: {
                            Label(t("shortcuts.playback.shuffle"), systemImage: "shuffle")
                        }
                    }
                    Button {
                        Task { await playlist.enqueueSongs(position: .next, app: app) }
                    } label: {
                        Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
                    }
                    if !player.queue.userQueue.isEmpty {
                        Button {
                            Task { await playlist.enqueueSongs(position: .last, app: app) }
                        } label: {
                            Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                        }
                    }
                }
                if playlist.isEditable(by: session.account?.username) {
                    Section {
                        Button {
                            router.present(.editPlaylist(
                                playlist, editsOrder: !Layout.movesPlaylistSongsInPlace
                            ))
                        } label: {
                            Label(t("options.playlist.edit"), systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            router.playlistPendingDeletion = playlist
                        } label: {
                            Label(t("options.playlist.delete"), systemImage: "trash")
                        }
                    }
                }
            }
            .mediaMenuAppearance()
        }
    }

    @ViewBuilder
    private var collectionDownloadButton: some View {
        let _ = downloads.revision
        switch downloads.state(ofPlaylist: playlist.id) {
        case .notCached:
            Button {
                Task { await downloads.download(playlistId: playlist.id) }
            } label: {
                Label(t("options.download"), systemImage: "arrow.down.circle")
            }
        case .downloading, .cached:
            Button(role: .destructive) {
                Task { await downloads.remove(playlistId: playlist.id) }
            } label: {
                Label(t("options.removeDownload"), systemImage: "trash")
            }
        }
    }
}

/// The actions for an artist.
struct ArtistMenuItems: View {
    let artist: Artist
    var isDetailPage = false

    @Environment(AppModel.self) private var app
    @Environment(PlayerStore.self) private var player
    @Environment(DownloadsStore.self) private var downloads
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                ControlGroup {
                    FavoriteButton(kind: .artist, id: artist.id)
                    Button {
                        Task { await downloads.download(artistId: artist.id) }
                    } label: {
                        Label(t("options.download"), systemImage: "arrow.down.circle")
                    }
                }
                Section {
                    if !isDetailPage {
                        Button {
                            Task { await player.playArtist(id: artist.id, name: artist.name) }
                        } label: {
                            Label(t("options.play"), systemImage: "play")
                        }
                        Button {
                            Task { await player.playArtist(id: artist.id, name: artist.name, shuffle: true) }
                        } label: {
                            Label(t("shortcuts.playback.shuffle"), systemImage: "shuffle")
                        }
                    }
                    Button {
                        withSongs { player.enqueue($0, position: .next, announcingWith: toasts) }
                    } label: {
                        Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
                    }
                    if !player.queue.userQueue.isEmpty {
                        Button {
                            withSongs { player.enqueue($0, position: .last, announcingWith: toasts) }
                        } label: {
                            Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                        }
                    }
                }
            }
            .mediaMenuAppearance()
        }
    }

    /// Every song by the artist, newest first, like the web
    /// `getArtistAllSongs`.
    private func withSongs(_ action: @escaping ([Song]) -> Void) {
        let query = SongListQuery(
            scope: .artist(id: artist.id, name: artist.name),
            sort: .recentlyAdded,
            ascending: false
        )
        Task {
            do {
                action(try await app.repository.songs(query, offset: 0, limit: 10_000).items)
            } catch {
                toasts.show(error: error)
            }
        }
    }
}

/// Like or Unlike.
struct FavoriteButton: View {
    let kind: FavoriteKind
    let id: String

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isFavorite = favorites.isFavorite(kind, id: id)
            Button {
                Task { await favorites.toggle(kind, id: id) }
            } label: {
                Label(
                    t(isFavorite ? "options.unlike" : "options.like"),
                    systemImage: isFavorite ? "heart.slash" : "heart"
                )
            }
        }
    }
}

/// Pin to or unpin from Home.
struct PinButton: View {
    let itemId: String
    let kind: PinnedItem.Kind

    @Environment(PinnedHomeStore.self) private var pinned
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isPinned = pinned.isPinned(itemId, kind: kind)
            Button {
                pinned.toggle(itemId, kind: kind)
            } label: {
                Label(t(isPinned ? "options.unpin" : "options.pin"), systemImage: isPinned ? "pin.slash" : "pin")
            }
        }
    }
}

extension Playlist {
    @MainActor
    func enqueueSongs(position: QueueInsertPosition, app: AppModel) async {
        do {
            let songs = try await app.repository.playlist(id: id).songs
            app.player.enqueue(songs, position: position, announcingWith: app.toasts)
        } catch {
            app.toasts.show(error: error)
        }
    }

    /// Whether `username` may edit the playlist. Playlists without an owner
    /// are treated as editable, as the web does.
    func isOwned(by username: String?) -> Bool {
        guard let owner, !owner.isEmpty else { return true }
        return owner == username
    }
}

import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// The router's SwiftUI side: the views its routes and sheets show, and the
// bindings SwiftUI stacks read. `Router` itself knows no views.

// MARK: - Destinations

extension View {
    #if os(macOS)
    /// Registers the shared routes on a navigation stack. (iOS stacks are
    /// UIKit's and make their pages with `RouteView`.)
    func appDestinations(in tab: AppTab = .home) -> some View {
        navigationDestination(for: AppRoute.self) { route in
            RouteView(route: route)
                .padPlayerBarInset()
                .appStackPage()
                .environment(\.padPageDestination, PadPageDestination(tab: tab, route: route))
                .environment(\.macTopBar, MacTopBar(hidesTitle: route.isAlbum))
        }
    }
    #endif

    /// Presents the global sheet and the confirmation dialogs when `layer`
    /// is the topmost one. On iOS, UIKit presents them (`GlobalPresenter`).
    @ViewBuilder
    func globalPresentations(_ layer: Router.Layer) -> some View {
        #if os(iOS)
        self
        #else
        modifier(GlobalPresentationsModifier(layer: layer))
        #endif
    }
}

struct RouteView: View {
    let route: AppRoute

    var body: some View {
        WithPerceptionTracking {
            switch route {
            case let .album(id, preview):
                AlbumDetailView(albumId: id, preview: preview)
            case let .artist(id, name):
                ArtistDetailView(artistId: id, name: name)
            case let .playlist(id):
                PlaylistDetailView(playlistId: id)
            case let .albums(query):
                AlbumsListView(query: query)
            case let .songs(query):
                SongsListView(query: query)
            case .artists:
                ArtistsListView()
            case .playlists:
                PlaylistsListView()
            case .genres:
                GenresView()
            case .radios:
                RadiosView()
            case .downloads:
                DownloadsView()
            case .companion:
                CompanionView()
            case let .companionPage(page):
                CompanionToolPage(page: page)
            case let .companionFolder(path, reveal):
                CompanionToolPage(page: .files, folder: path, reveal: reveal)
            case .companionGeneral:
                CompanionGeneralView()
            case .companionConnection:
                CompanionConnectionView()
            case let .companionRun(id):
                CompanionRunView(runId: id)
            case let .companionFeed(provider, feed, cursor):
                CompanionFeedView(more: CompanionSectionMore(cursor: cursor, feed: feed, provider: provider))
            case let .companionItem(provider, kind, externalId):
                CompanionItemView(provider: provider, kind: kind, externalId: externalId)
            case .companionServerSettings:
                CompanionServerSettingsView()
            case .companionPlugins:
                CompanionPluginsView()
            case let .companionPlugin(id):
                CompanionPluginDetailView(pluginId: id)
            case let .companionWorkflow(source, file):
                CompanionWorkflowView(source: source, file: file)
            }
        }
    }
}

#if os(macOS)
private struct GlobalPresentationsModifier: ViewModifier {
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    let layer: Router.Layer

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .sheet(item: sheet) { sheet in
                    WithPerceptionTracking {
                        GlobalSheetView(sheet: sheet)
                    }
                }
                .alert(t("queue.replacementConfirmation.title"), isPresented: isAskingReplacement) {
                    Button(t("queue.replacementConfirmation.replace"), role: .destructive) {
                        player.resolveReplacement(.replace)
                    }
                    // Companion previews only play as the list they came from.
                    if player.pendingReplacement?.allowsPlayNext != false {
                        Button(t("queue.replacementConfirmation.playNext")) {
                            player.resolveReplacement(.playNext)
                        }
                    }
                    Button(t("generic.cancel"), role: .cancel) {
                        player.resolveReplacement(.cancel)
                    }
                } message: {
                    Text(t("queue.replacementConfirmation.description"))
                }
                .alert(
                    t("playlist.form.delete.title"),
                    isPresented: isConfirmingDeletion,
                    presenting: router.playlistPendingDeletion
                ) { playlist in
                    Button(t("options.playlist.delete"), role: .destructive) {
                        delete(playlist)
                    }
                    Button(t("generic.cancel"), role: .cancel) {}
                } message: { _ in
                    Text(t("playlist.form.delete.description"))
                }
                .alert(
                    t("playlist.form.removeSong.title", count: router.playlistSongRemoval?.entries.count ?? 1),
                    isPresented: isConfirmingSongRemoval,
                    presenting: router.playlistSongRemoval
                ) { removal in
                    Button(t("options.playlist.removeSong"), role: .destructive) {
                        remove(removal)
                    }
                    Button(t("generic.cancel"), role: .cancel) {}
                } message: { _ in
                    Text(t("playlist.form.removeSong.description"))
                }
        }
    }

    private func remove(_ removal: PlaylistSongRemoval) {
        router.playlistSongRemoval = nil
        let isSingle = removal.entries.count == 1
        Task {
            do {
                try await playlists.remove(removal.entries, from: removal.playlistId)
                toasts.success(
                    isSingle
                        ? "playlist.form.removeSong.toast.success_one"
                        : "playlist.form.removeSong.toast.success_other"
                )
            } catch is PlaylistChangedError {
                toasts.show(.key("playlist.form.changed"), style: .error)
            } catch {
                toasts.show(
                    error: error,
                    fallbackKey: isSingle
                        ? "playlist.form.removeSong.toast.error_one"
                        : "playlist.form.removeSong.toast.error_other"
                )
            }
        }
    }

    private func delete(_ playlist: Playlist) {
        router.playlistPendingDeletion = nil
        Task {
            do {
                try await playlists.delete(playlist.id)
                router.dismissRoutes { $0 == .playlist(id: playlist.id) }
                toasts.success("playlist.form.delete.toast.success")
            } catch {
                toasts.show(error: error, fallbackKey: "playlist.form.delete.toast.error")
            }
        }
    }

    private var isTop: Bool { router.topLayer == layer }

    private var sheet: Binding<GlobalSheet?> {
        Binding(
            get: { isTop ? router.sheet : nil },
            set: { if isTop { router.sheet = $0 } }
        )
    }

    private var isConfirmingDeletion: Binding<Bool> {
        Binding(
            get: { isTop && router.sheet == nil && router.playlistPendingDeletion != nil },
            set: { if !$0, isTop { router.playlistPendingDeletion = nil } }
        )
    }

    private var isConfirmingSongRemoval: Binding<Bool> {
        Binding(
            get: { isTop && router.sheet == nil && router.playlistSongRemoval != nil },
            set: { if !$0, isTop { router.playlistSongRemoval = nil } }
        )
    }

    private var isAskingReplacement: Binding<Bool> {
        Binding(
            get: { isTop && router.sheet == nil && player.pendingReplacement != nil },
            // The buttons resolve the request; dismissal alone keeps it.
            set: { _ in }
        )
    }
}
#endif

struct GlobalSheetView: View {
    let sheet: GlobalSheet

    var body: some View {
        WithPerceptionTracking {
            switch sheet {
            case let .songInfo(song):
                SongInfoView(song: song)
            case let .addToPlaylist(songs):
                AddToPlaylistView(songs: songs)
            case let .createPlaylist(songs):
                PlaylistEditorView(mode: .create(songs: songs))
            case let .editPlaylist(playlist):
                PlaylistEditorView(mode: .edit(playlist))
            case let .reorderPlaylist(playlist):
                PlaylistOrderEditorView(playlist: playlist)
            case let .radioEditor(station):
                RadioEditorView(station: station)
            case .devices:
                DevicesView()
            case .lyricsSettings:
                LyricsSettingsView()
            }
        }
    }
}

// MARK: - Bindings

extension Router {
    /// The stack of `section`, for the stack that shows it. SwiftUI also
    /// empties the path of a stack it takes down, which must not count as
    /// popping the selected section's.
    func sectionPath(for section: SidebarSection) -> Binding<[AppRoute]> {
        Binding(
            get: { self.sectionPaths[section] ?? [] },
            set: { path in
                guard section == self.section else { return }
                self.setSectionPath(path, for: section)
            }
        )
    }
}

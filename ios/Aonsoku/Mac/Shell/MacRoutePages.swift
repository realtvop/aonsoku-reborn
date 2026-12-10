import AonsokuCoreGenerated
import AonsokuKit
import AppKit
import SwiftUI

/// One page of a section's stack: a section's root page or a route, still
/// the shared SwiftUI page, on the page color. Its top bar carries what the
/// page puts in the window's toolbar.
final class MacPage: NSViewController {
    /// Nil for the section's root page.
    let route: AppRoute?
    let topBar: MacTopBar
    private let host: NSHostingController<AnyView>

    init(route: AppRoute?, section: SidebarSection, shell: MacShellEnvironment) {
        self.route = route
        // An album's name stays in its header.
        var isAlbum = false
        if case .album = route { isAlbum = true }
        let topBar = MacTopBar(showsBack: route != nil, hidesTitle: isAlbum)
        self.topBar = topBar
        let page = MacPage.content(route: route, section: section, context: shell.context)
            .padPlayerBarInset()
            .appStackPage()
            .environment(\.padPageDestination, route.map { PadPageDestination(tab: .home, route: $0) })
        host = NSHostingController(rootView: AnyView(shell.hosted(page, topBar: topBar)))
        host.sceneBridgingOptions = []
        host.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacThemeColorView()
        view.color = .theme(.page)
        self.view = view
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.width, .height]
        view.addSubview(host.view)
    }

    // MARK: Pages

    @ViewBuilder
    private static func content(route: AppRoute?, section: SidebarSection, context: AppContext) -> some View {
        if let route {
            routePage(route)
        } else {
            rootPage(section, preferences: context.services.preferences)
        }
    }

    /// The page a section opens on.
    @ViewBuilder
    private static func rootPage(_ section: SidebarSection, preferences: PreferencesService) -> some View {
        switch section {
        case .home: HomeView()
        case .search: SearchView()
        case .albums: AlbumsListView(query: AlbumListPreference.load(preferences))
        case .artists: ArtistsListView()
        case .songs: SongsListView(query: SongListPreference.load(preferences))
        case .genres: GenresView()
        case .radios: RadiosView()
        case .downloads: DownloadsView()
        case .discovery: CompanionView()
        case .playlists: PlaylistsListView()
        case let .playlist(id): PlaylistDetailView(playlistId: id)
        }
    }

    @ViewBuilder
    private static func routePage(_ route: AppRoute) -> some View {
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

/// What the shell shares: the app environment, the player's presentation
/// and the iPad chrome the shared pages read.
@MainActor
struct MacShellEnvironment {
    let context: AppContext
    let presentation: NowPlayingState
    let chrome: PadNavigationChromeState

    func hosted<Content: View>(_ content: Content, topBar: MacTopBar? = nil) -> some View {
        HostedRoot(
            content: content
                .environment(\.macTopBar, topBar)
                .environment(chrome)
                .environment(\.horizontalSizeClass, .regular),
            context: context
        )
    }
}

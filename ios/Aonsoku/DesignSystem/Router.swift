import AonsokuCoreGenerated
import AonsokuKit
import Foundation
import Perception

enum AppTab: Hashable {
    case home
    case library
    case search
    case artists
    case songs
    case albums
    case genres
    case radios
    case downloads
    /// The Companion Server's pages, a tab between Home and Library while
    /// one is set up.
    case discovery
    case playlist(id: String)

    var isSidebarOnly: Bool {
        self != .home && self != .library && self != .search && self != .discovery
    }

    func sidebarRoute(preferences: PreferencesService) -> AppRoute? {
        switch self {
        case .home, .library, .search: nil
        case .artists: .artists
        case .songs: .songs(SongListPreference.load(preferences))
        case .albums: .albums(AlbumListPreference.load(preferences))
        case .genres: .genres
        case .radios: .radios
        case .downloads: .downloads
        case .discovery: .companion
        case let .playlist(id): .playlist(id: id)
        }
    }
}

/// How the signed-in interface keeps its navigation stacks.
enum NavigationStyle {
    /// One stack per tab, with Now Playing and the account sheet presented
    /// over them (iOS).
    case tabs
    /// One stack per sidebar section, with Now Playing presented over them
    /// and Settings in a window of its own (macOS).
    case sidebar
}

/// A destination in the Mac sidebar. Each section keeps a stack of its own.
enum SidebarSection: Hashable {
    case home
    case search
    case albums
    case artists
    case songs
    case genres
    case radios
    case downloads
    /// The Companion Server's pages, a tab between Home and Library while
    /// one is set up.
    case discovery
    /// The page of every playlist, first in the sidebar's playlist list.
    case playlists
    /// One of the user's playlists, from the sidebar's playlist list.
    case playlist(id: String)

    /// A stable text form, for restoring the selection.
    var storageKey: String {
        switch self {
        case .home: "home"
        case .search: "search"
        case .albums: "albums"
        case .artists: "artists"
        case .songs: "songs"
        case .genres: "genres"
        case .radios: "radios"
        case .downloads: "downloads"
        case .discovery: "discovery"
        case .playlists: "playlists"
        case let .playlist(id): "playlist:\(id)"
        }
    }

    init?(storageKey: String) {
        let parts = storageKey.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "home": self = .home
        case "search": self = .search
        case "albums": self = .albums
        case "artists": self = .artists
        case "songs": self = .songs
        case "favorites": self = .playlist(id: Playlist.favoritesID)
        case "genres": self = .genres
        case "radios": self = .radios
        case "downloads": self = .downloads
        case "discovery": self = .discovery
        case "playlists": self = .playlists
        case "playlist" where parts.count == 2: self = .playlist(id: parts[1])
        default: return nil
        }
    }
}

/// Pushed destinations, shared by every tab's navigation stack.
enum AppRoute: Hashable {
    /// `preview` fills the header while the album loads.
    case album(id: String, preview: Album?)
    case artist(id: String, name: String)
    case playlist(id: String)
    case albums(AlbumListQuery)
    case songs(SongListQuery)
    case artists
    case playlists
    case genres
    case radios
    case downloads
    /// Discovery: the Companion Server's browse and search page, or the form
    /// that connects one while none is set up.
    case companion
    /// Discovery's Runs, Files or Settings page, opened from its toolbar
    /// (never `.discover`, which is `.companion` itself).
    case companionPage(CompanionPage)
    /// A folder below the music folder in Files, pushed over the folder
    /// above it so Back and the swipe back open the parent. `reveal` is the
    /// entry to bring into view once it lists.
    case companionFolder(path: String, reveal: String?)
    /// Discovery's settings pages once a server is set up: whether it answers
    /// and what it offers, and the address and token that reach it.
    case companionGeneral
    case companionConnection
    case companionRun(id: String)
    /// A section's See all in Explore, from its `more`.
    case companionFeed(provider: String, feed: String, cursor: String)
    /// A provider's album, artist or playlist page in Explore.
    case companionItem(provider: String, kind: CompanionLookupKind, externalId: String)
    /// The settings saved on the Companion Server.
    case companionServerSettings
    case companionPlugins
    case companionPlugin(id: String)
    /// A workflow file on the Companion Server, with its YAML.
    case companionWorkflow(source: CompanionWorkflowSource, file: String)

    static func album(_ album: Album) -> AppRoute {
        .album(id: album.id, preview: album)
    }

    /// The sidebar category a link to this route selects instead of pushing.
    /// Playlist links push like album links, so they keep the native Back
    /// button, the swipe back and the artwork zoom from their tile.
    var sidebarDestination: AppTab? {
        switch self {
        case .artists: .artists
        case .genres: .genres
        case .radios: .radios
        case .downloads: .downloads
        case .companion: .discovery
        default: nil
        }
    }

    /// Whether both routes show the same page, whatever preview they carry.
    func showsSamePage(as other: AppRoute) -> Bool {
        switch (self, other) {
        case let (.album(id, _), .album(otherId, _)): id == otherId
        case let (.artist(id, _), .artist(otherId, _)): id == otherId
        default: self == other
        }
    }

    /// Pages of the Companion Server this device uses, its connection
    /// included, which close when the device leaves it. Discovery itself
    /// stays: it is then the form that connects one again.
    var needsCompanionServer: Bool {
        switch self {
        case .companionPage, .companionFolder, .companionGeneral, .companionConnection, .companionRun,
             .companionServerSettings, .companionPlugins, .companionPlugin, .companionWorkflow, .companionFeed,
             .companionItem:
            true
        default: false
        }
    }
}

/// The pages of Discovery, the Companion Server's hub: its browse and
/// search root, and the pages its toolbar opens.
enum CompanionPage: String, CaseIterable, Identifiable {
    case discover
    case runs
    case files
    /// The connection, what the server offers, and its administration.
    case settings

    var id: String { rawValue }

    /// The route of a toolbar page; nil for Discover, the root itself.
    var route: AppRoute? {
        self == .discover ? nil : .companionPage(self)
    }
}

/// Sheets any screen can present. They appear over whatever is on top,
/// including Now Playing.
enum GlobalSheet: Identifiable {
    case songInfo(Song)
    case addToPlaylist([Song])
    case createPlaylist(songs: [Song])
    /// `editsOrder`: the form also puts the songs in order, where the
    /// presenting page does not move them by dragging
    /// (`Layout.movesPlaylistSongsInPlace`).
    case editPlaylist(Playlist, editsOrder: Bool)
    case radioEditor(RadioStation?)
    /// Cross-device playback: this device, devices to control and playback
    /// to continue here.
    case devices
    /// Lyrics choice, offset and visibility for the playing song.
    case lyricsSettings

    var id: String {
        switch self {
        case let .songInfo(song): "songInfo:\(song.id)"
        case let .addToPlaylist(songs): "addToPlaylist:\(songs.map(\.id).joined(separator: ","))"
        case .createPlaylist: "createPlaylist"
        case let .editPlaylist(playlist, _): "editPlaylist:\(playlist.id)"
        case let .radioEditor(station): "radioEditor:\(station?.id ?? "new")"
        case .devices: "devices"
        case .lyricsSettings: "lyricsSettings"
        }
    }
}

/// Pages of the account sheet's settings.
enum SettingsPage: Hashable {
    case general
    case server
    case appearance
    case language
    case playback
    case lyrics
    case storage
    case cacheManager
    case crossDevice
    case about
}

/// Playlist entries waiting for the user to confirm removing them.
struct PlaylistSongRemoval: Equatable {
    let playlistId: String
    /// Positions in the playlist, which may hold a song more than once,
    /// with the song seen at each, so a playlist changed meanwhile is left
    /// alone.
    let entries: [PlaylistEntry]
}

extension PlaylistSongRemoval {
    init(playlistId: String, index: Int, songId: String) {
        self.init(playlistId: playlistId, entries: [PlaylistEntry(index: index, songId: songId)])
    }
}

/// Navigation and presentation state for the signed-in interface. It knows
/// nothing of the views that show it: iOS stacks follow `paths` (and report
/// the pops they make themselves with `popPath(of:toDepth:)`), and the
/// SwiftUI helpers live in `RouterSwiftUI.swift`.
@MainActor
@Perceptible
final class Router {
    let style: NavigationStyle

    init(style: NavigationStyle = .tabs) {
        self.style = style
    }

    /// What is presented over the tabs. Sheets and alerts attach to the
    /// topmost layer, because a view that already presents cannot present
    /// again.
    enum Layer {
        case root
        case account
        case nowPlaying
    }

    var selectedTab: AppTab = .home
    private(set) var lastLibraryTab: AppTab = .albums
    var paths: [AppTab: [AppRoute]] = [:]
    /// The destinations available in the current regular-width iPad sidebar.
    var sidebarDestinations: Set<AppTab> = []
    var isSidebarShown = false
    private var sidebarReturnOrigins: [SidebarReturnOrigin] = []
    /// Settings pages pushed in the account sheet.
    var accountPath: [SettingsPage] = []
    var isNowPlayingPresented = false
    var isAccountPresented = false
    var sheet: GlobalSheet?
    /// The search field's text.
    var searchText = ""
    /// The last search's results, which Search shows again when it opens.
    @PerceptionIgnored var lastSearch: (query: String, results: SearchResults)?
    /// Counts searches submitted with Return, which skip the typing pause.
    private(set) var searchSubmissions = 0
    /// Counts requests to put the cursor in the search field (Find).
    private(set) var searchFocusRequests = 0
    @PerceptionIgnored private var takenSearchFocusRequests = 0
    /// Counts requests to put the cursor in the toolbar's field of the page
    /// on top (Find on Discovery, macOS).
    private(set) var filterFocusRequests = 0

    // Sidebar navigation (`style == .sidebar`).
    var section: SidebarSection = .home
    private(set) var sectionPaths: [SidebarSection: [AppRoute]] = [:]
    /// The pages Back left in each section, the next one last, for Forward.
    private(set) var sectionForwardPaths: [SidebarSection: [AppRoute]] = [:]
    #if os(macOS)
    @PerceptionIgnored weak var sidebarPushObserver: (any MacSidebarPushObserver)?
    #endif
    /// The sidebar lists Discovery, as it does while a Companion Server is
    /// set up.
    @PerceptionIgnored var showsDiscoverySection = false
    /// The settings page a Settings window shows when opened for a specific page.
    var settingsPage: SettingsPage?
    /// Incremented each time `openSettings(_:)` targets a specific page.
    private(set) var settingsNavigationID = 0
    /// Opens Settings in a window of its own instead of the account sheet.
    @PerceptionIgnored var settingsWindowOpener: (() -> Void)?
    /// Opens the macOS About window instead of the Settings window.
    @PerceptionIgnored var aboutWindowOpener: (() -> Void)?
    /// A playlist waiting for the user to confirm its deletion.
    var playlistPendingDeletion: Playlist?
    var playlistSongRemoval: PlaylistSongRemoval?

    var topLayer: Layer {
        if isNowPlayingPresented { return .nowPlaying }
        if isAccountPresented { return .account }
        return .root
    }

    func path(for tab: AppTab) -> [AppRoute] {
        paths[tab, default: []]
    }

    /// Takes `tab`'s stack back to its page `depth` pages above the root:
    /// the stack's Back button, its menu, a key or the swipe back went there.
    func popPath(of tab: AppTab, toDepth depth: Int) {
        let previous = path(for: tab)
        guard depth < previous.count else { return }
        paths[tab] = Array(previous.prefix(max(depth, 0)))
    }

    /// Puts back the pages `popPath(of:toDepth:)` took off `tab`'s stack for
    /// a swipe back that was cancelled after all.
    func restorePath(of tab: AppTab, to path: [AppRoute]) {
        let current = self.path(for: tab)
        guard current.count < path.count, path.starts(with: current) else { return }
        paths[tab] = path
    }

    var currentPath: [AppRoute] { path(for: selectedTab) }

    /// Native shells whose stacks follow the paths at once, each kept while
    /// it returns true.
    @PerceptionIgnored private var pathFollowers: [() -> Bool] = []

    /// Registers a native shell (iOS) whose stacks follow the paths when
    /// `followPathsNow()` asks, in the turn of the tap that changed them,
    /// before the shell's observers run. `follow` returns false once the
    /// shell is gone.
    func addPathFollower(_ follow: @escaping () -> Bool) {
        pathFollowers.append(follow)
    }

    /// Has the stacks push or pop for the paths now: a link's push and a
    /// Back button's pop start with the tap.
    func followPathsNow() {
        let followers = pathFollowers
        pathFollowers = followers.filter { $0() }
    }

    /// Opens `route` on the selected tab or section, closing what is presented
    /// over it. The album or artist of a Companion preview opens at its source.
    func navigate(to route: AppRoute, sidebarDestination: AppTab? = nil) {
        let route = route.atSource
        // A sheet is not Equatable: writing nil again would wake its observers.
        if sheet != nil { sheet = nil }
        isAccountPresented = false
        isNowPlayingPresented = false
        switch style {
        case .tabs:
            if openSidebarDestination(sidebarDestination ?? route.sidebarDestination, from: selectedTab) { return }
            paths[selectedTab, default: []].append(route)
            followPathsNow()
        case .sidebar:
            let path = sectionPaths[section] ?? []
            // The page on top is only uncovered: pushed again, Back would
            // show it twice.
            if let top = path.last, top.showsSamePage(as: route) { return }
            setSectionPath(path + [route], for: section)
        }
    }

    /// The Discovery page on top of the current stack: Discover unless one
    /// of the pages its toolbar opens is there. Setting it opens Discovery at
    /// that page, as `openCompanion(_:)` does.
    var companionPage: CompanionPage {
        get {
            let path = style == .sidebar ? sectionPaths[section] ?? [] : currentPath
            switch path.last {
            case let .companionPage(page): return page
            case .companionFolder: return .files
            default: return .discover
            }
        }
        set { openCompanion(newValue) }
    }

    /// Opens Discovery with `page` pushed on its root (nothing for
    /// Discover), closing what is presented over it: its sidebar tab or
    /// section where the sidebar lists it, otherwise its page on the
    /// selected tab or section, uncovered when that stack already holds it.
    /// This is how a device that has no Companion Server yet reaches the
    /// form that connects one, which is then Discovery's root: such a
    /// device opens `.discover`.
    func openCompanion(_ page: CompanionPage) {
        let pages = page.route.map { [$0] } ?? []
        sheet = nil
        isAccountPresented = false
        isNowPlayingPresented = false
        switch style {
        case .tabs:
            if sidebarDestinations.contains(.discovery) {
                if selectedTab != .discovery {
                    _ = openSidebarDestination(.discovery, from: selectedTab)
                }
                setPath(pages, for: .discovery)
            } else if let index = currentPath.lastIndex(of: .companion) {
                setPath(Array(currentPath[...index]) + pages, for: selectedTab)
            } else {
                setPath(currentPath + [.companion] + pages, for: selectedTab)
            }
        case .sidebar:
            let path = sectionPaths[section] ?? []
            if showsDiscoverySection {
                // Selecting the selected section returns it to its root.
                select(section: .discovery)
                setSectionPath(pages, for: .discovery)
            } else if let index = path.lastIndex(of: .companion) {
                // The sidebar lists Discovery while a server is set up, so
                // without it the root is the form that connects one.
                setSectionPath(Array(path[...index]), for: section)
            } else {
                navigate(to: .companion)
            }
        }
    }

    /// Opens `folder` of the music folder in Files, on the stack that holds
    /// Files: a page for each folder down to it over Files' own, keeping
    /// the pages of the folders already open on the way, so Back always
    /// opens the parent. A new page for `folder` brings `reveal` into view.
    func openCompanionFolder(_ folder: String, revealing reveal: String? = nil) {
        let path = style == .sidebar ? sectionPaths[section] ?? [] : currentPath
        guard let root = path.lastIndex(of: .companionPage(.files)) else { return }
        let open = Array(path[(root + 1)...])
        var chain: [AppRoute] = []
        var current = ""
        let segments = folder.split(separator: "/")
        for (index, segment) in segments.enumerated() {
            current = current.isEmpty ? String(segment) : "\(current)/\(segment)"
            if index < open.count, case let .companionFolder(openPath, _) = open[index], openPath == current {
                chain.append(open[index])
            } else {
                chain.append(.companionFolder(path: current, reveal: index == segments.count - 1 ? reveal : nil))
            }
        }
        let next = Array(path[...root]) + chain
        switch style {
        case .tabs:
            guard next != currentPath else { return }
            paths[selectedTab] = next
            followPathsNow()
        case .sidebar:
            setSectionPath(next, for: section)
        }
    }

    /// Replaces `tab`'s stack, for a change no link or Back button made.
    private func setPath(_ path: [AppRoute], for tab: AppTab) {
        guard path != self.path(for: tab) else { return }
        paths[tab] = path
    }

    private struct SidebarReturnOrigin {
        let tab: AppTab
        var path: [AppRoute]
    }

    private func openSidebarDestination(_ destination: AppTab?, from tab: AppTab) -> Bool {
        guard let destination, sidebarDestinations.contains(destination), selectedTab == tab else { return false }
        if destination == tab { return currentPath.isEmpty }
        sidebarReturnOrigins.append(SidebarReturnOrigin(tab: tab, path: currentPath))
        paths.removeValue(forKey: destination)
        activate(destination)
        return true
    }

    func canReturnFromSidebarTab(_ tab: AppTab) -> Bool {
        selectedTab == tab && sidebarDestinations.contains(tab) && currentPath.isEmpty && !sidebarReturnOrigins.isEmpty
    }

    func returnToSidebarOrigin() {
        guard canReturnFromSidebarTab(selectedTab), let origin = sidebarReturnOrigins.popLast() else { return }
        paths[origin.tab] = origin.path
        activate(origin.tab)
    }

    // MARK: Sidebar

    /// Sets `section`'s stack, as a link or the stack itself does.
    func setSectionPath(_ path: [AppRoute], for section: SidebarSection) {
        let previous = sectionPaths[section] ?? []
        guard path != previous else { return }
        #if os(macOS)
        if path.count > previous.count, path.starts(with: previous) {
            sidebarPushObserver?.sidebarWillPush(in: section, from: previous)
        }
        #endif
        sectionPaths[section] = path
        // Opening another page, or a pop the stack made itself, starts a new
        // history, as in a browser.
        if sectionForwardPaths[section] != nil { sectionForwardPaths[section] = nil }
    }

    var canGoBack: Bool { !(sectionPaths[section] ?? []).isEmpty }

    func goBack() {
        guard var path = sectionPaths[section], let route = path.popLast() else { return }
        let forward = sectionForwardPaths[section] ?? []
        sectionPaths[section] = path
        sectionForwardPaths[section] = forward + [route]
    }

    var canGoForward: Bool { !(sectionForwardPaths[section] ?? []).isEmpty }

    /// Opens the page Back left, again.
    func goForward() {
        guard var forward = sectionForwardPaths[section], let route = forward.popLast() else { return }
        setSectionPath((sectionPaths[section] ?? []) + [route], for: section)
        sectionForwardPaths[section] = forward
    }

    /// Selects `section` at its root, as the iPad's sidebar does: the pages
    /// of the section left and of the one selected are closed. (SwiftUI closes
    /// them too when a sidebar's selection changes, a moment later, so a page
    /// cannot be pushed along with it.) Selecting the selected one returns it
    /// to its root.
    func select(section: SidebarSection) {
        guard section != self.section else { return popToRoot() }
        sectionPaths[self.section] = nil
        sectionPaths[section] = nil
        sectionForwardPaths[self.section] = nil
        sectionForwardPaths[section] = nil
        self.section = section
    }

    /// Returns the selected section to its root page.
    func popToRoot() {
        guard canGoBack else { return }
        sectionPaths[section] = []
        sectionForwardPaths[section] = nil
    }

    // MARK: Search

    /// Searches for the field's text at once.
    func submitSearch() {
        searchSubmissions += 1
    }

    /// Opens Search and asks for the cursor in its field (Find). On
    /// Discovery's root the cursor goes to its own search field instead.
    func focusSearch() {
        sheet = nil
        isNowPlayingPresented = false
        if style == .sidebar, section == .discovery, (sectionPaths[.discovery] ?? []).isEmpty {
            filterFocusRequests += 1
            return
        }
        select(section: .search)
        searchFocusRequests += 1
    }

    /// True once per request, for the field that takes the cursor.
    func takeSearchFocusRequest() -> Bool {
        guard takenSearchFocusRequests != searchFocusRequests else { return false }
        takenSearchFocusRequests = searchFocusRequests
        return true
    }

    func presentNowPlaying() {
        sheet = nil
        isAccountPresented = false
        isNowPlayingPresented = true
    }

    func present(_ sheet: GlobalSheet) {
        self.sheet = sheet
    }

    /// Opens the account sheet, or the Settings / About window, at `page` when given.
    func openSettings(_ page: SettingsPage? = nil) {
        sheet = nil
        if page == .about, let aboutWindowOpener {
            aboutWindowOpener()
            return
        }
        if let settingsWindowOpener {
            if let page {
                settingsPage = page
                settingsNavigationID += 1
            }
            settingsWindowOpener()
            return
        }
        isNowPlayingPresented = false
        accountPath = page.map { [$0] } ?? []
        isAccountPresented = true
    }

    /// Pops every tab back to before the first route matching `isRemoved`,
    /// after the item it shows was deleted.
    func dismissRoutes(where isRemoved: (AppRoute) -> Bool) {
        for (tab, path) in paths {
            if case let .playlist(id) = tab, isRemoved(.playlist(id: id)) {
                paths.removeValue(forKey: tab)
                continue
            }
            if let index = path.firstIndex(where: isRemoved) {
                paths[tab] = Array(path[..<index])
            }
        }
        // An origin may have been saved before a playlist or a page in its path was deleted.
        sidebarReturnOrigins.removeAll { origin in
            if case let .playlist(id) = origin.tab { return isRemoved(.playlist(id: id)) }
            return false
        }
        for index in sidebarReturnOrigins.indices {
            let path = sidebarReturnOrigins[index].path
            if let removed = path.firstIndex(where: isRemoved) {
                sidebarReturnOrigins[index].path = Array(path[..<removed])
            }
        }
        if case let .playlist(id) = selectedTab, isRemoved(.playlist(id: id)) {
            paths.removeValue(forKey: selectedTab)
            select(.home)
        }
        for (key, path) in sectionPaths {
            if let index = path.firstIndex(where: isRemoved) {
                sectionPaths[key] = Array(path[..<index])
                sectionForwardPaths[key] = nil
            }
        }
        // Forward stops before a removed page; the next page is last.
        for (key, forward) in sectionForwardPaths {
            if let index = forward.lastIndex(where: isRemoved) {
                sectionForwardPaths[key] = Array(forward[(index + 1)...])
            }
        }
    }

    /// Selecting the selected tab again returns it to its root.
    func select(_ tab: AppTab, resetPaths: Bool = false) {
        if !sidebarReturnOrigins.isEmpty { sidebarReturnOrigins.removeAll() }
        if resetPaths {
            paths.removeValue(forKey: selectedTab)
            paths.removeValue(forKey: tab)
        } else if tab == selectedTab {
            paths.removeValue(forKey: tab)
        }
        activate(tab)
    }

    private func activate(_ tab: AppTab) {
        if LibraryCategory.allCases.contains(where: { $0.tab == tab }), lastLibraryTab != tab {
            lastLibraryTab = tab
        }
        if selectedTab != tab { selectedTab = tab }
    }

    /// Keep the sidebar destination and its detail pages visible in compact Library.
    /// `hasDiscoveryTab`: the compact tab bar lists Discovery, which then stays.
    func adaptSelectionForCompact(preferences: PreferencesService, hasDiscoveryTab: Bool) {
        if !sidebarReturnOrigins.isEmpty { sidebarReturnOrigins.removeAll() }
        let oldTab = selectedTab
        if hasDiscoveryTab, oldTab == .discovery { return }
        guard let route = oldTab.sidebarRoute(preferences: preferences) else { return }
        paths[.library] = [route] + path(for: oldTab)
        paths.removeValue(forKey: oldTab)
        selectedTab = .library
    }

    /// Clears everything on sign-out.
    func reset() {
        sheet = nil
        playlistPendingDeletion = nil
        playlistSongRemoval = nil
        isNowPlayingPresented = false
        isAccountPresented = false
        paths.removeAll()
        sidebarReturnOrigins.removeAll()
        accountPath.removeAll()
        selectedTab = .home
        lastLibraryTab = .albums
        searchText = ""
        lastSearch = nil
        sectionPaths.removeAll()
        sectionForwardPaths.removeAll()
        section = .home
    }
}

// MARK: - Titles

extension AlbumListFilter {
    func pageTitle(_ t: Localizer) -> String {
        switch self {
        case let .byGenre(genre): genre
        case .discography: t("album.list.filter.discography")
        default: t("sidebar.albums")
        }
    }

    func title(_ t: Localizer) -> String {
        switch self {
        case .alphabeticalByName: t("album.list.filter.name")
        case .alphabeticalByArtist: t("album.list.filter.artist")
        case .recentlyAdded: t("album.list.filter.recentlyAdded")
        case .recentlyPlayed: t("album.list.filter.recentlyPlayed")
        case .mostPlayed: t("album.list.filter.mostPlayed")
        case .random: t("album.list.filter.random")
        case .favorites: t("album.list.filter.favorites")
        case .byYear: t("album.list.filter.releaseYear")
        case let .byGenre(genre): genre
        case .discography: t("album.list.filter.discography")
        case let .search(query): query
        }
    }
}

extension SongListQuery {
    func pageTitle(_ t: Localizer) -> String {
        switch scope {
        case .all, .album: t("sidebar.songs")
        case .favorites: t("favorites.headline")
        case let .artist(_, name): t("songs.list.byArtist", ["artist": name])
        case let .genre(genre): genre
        }
    }
}

extension AppRoute {
    /// The source's own page for the album or artist ID of a Companion
    /// preview; any other route as it is.
    var atSource: AppRoute {
        switch self {
        case let .album(id, _), let .artist(id, _):
            guard let page = CompanionPreviewSong.itemPage(of: id) else { return self }
            return .companionItem(provider: page.provider, kind: page.kind, externalId: page.externalId)
        default:
            return self
        }
    }
}

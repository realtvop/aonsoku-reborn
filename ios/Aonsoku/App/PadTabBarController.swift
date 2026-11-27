import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Native tab bar and sidebar for iPad on iOS 26 and later.
@available(iOS 26, *)
struct PadTabBarController: UIViewControllerRepresentable {
    let app: AppModel
    let router: Router
    let presentation: PlayerPresentationState
    let padChrome: PadNavigationChromeState
    let selectedTab: AppTab
    let isCompact: Bool
    let usesPadBar: Bool
    let windowState: TabWindowState
    let categories: [LibraryCategory]
    let playlists: [Playlist]
    let language: AppLanguage

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.mode = .tabSidebar
        controller.sidebar.delegate = context.coordinator
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.update(controller, from: self)
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate, UITabBarController.Sidebar.Delegate {
        private var configuration: PadTabBarController
        private var tabs: [AppTab: UITab] = [:]
        private var hosts: [AppTab: UIHostingController<PadHostedContent<AppTabStack>>] = [:]
        private let libraryGroup = Coordinator.makeGroup("section.library")
        private let playlistsGroup = Coordinator.makeGroup("section.playlists")
        private var accessory: UITabAccessory?
        private var isSynchronizing = false

        private var t: Localizer { configuration.app.localizer }
        private var router: Router { configuration.router }

        init(_ configuration: PadTabBarController) {
            self.configuration = configuration
        }

        func update(_ controller: UITabBarController, from configuration: PadTabBarController) {
            let languageChanged = self.configuration.language != configuration.language
            self.configuration = configuration
            isSynchronizing = true
            defer { isSynchronizing = false }

            if controller.tabs.isEmpty {
                let home = tab(.home, identifier: "home", title: t("sidebar.home"), symbol: "house.fill")
                let library = tab(
                    .library, identifier: "library", title: t("sidebar.library"), symbol: "books.vertical.fill"
                )
                let search = UISearchTab { [weak self] _ in
                    self?.host(for: .search) ?? UIViewController()
                }
                search.automaticallyActivatesSearch = false
                search.title = t("sidebar.miniSearch")
                search.userInfo = AppTab.search
                tabs[.search] = search
                controller.compactTabIdentifiers = [home.identifier, library.identifier, search.identifier]
                controller.tabs = [home, library, libraryGroup, playlistsGroup, search]
            }
            updateSidebarItems(languageChanged: languageChanged)
            updateAccessory(in: controller)
            synchronizeSelection(in: controller, from: configuration.selectedTab)
            publishSidebarStateAfterUpdate(in: controller)
        }

        private static func makeGroup(_ identifier: String) -> UITabGroup {
            // UIKit requires a controller for root groups, even for section-only groups.
            let group = UITabGroup(title: "", image: nil, identifier: identifier, children: []) { _ in
                UIViewController()
            }
            group.preferredPlacement = .sidebarOnly
            group.sidebarAppearance = .rootSection
            group.isSidebarDestination = false
            return group
        }

        private func updateSidebarItems(languageChanged: Bool) {
            if languageChanged {
                tabs[.home]?.title = t("sidebar.home")
                tabs[.library]?.title = t("sidebar.library")
                tabs[.search]?.title = t("sidebar.miniSearch")
            }

            let categories = configuration.categories.map { category in
                tab(category.tab, identifier: category.rawValue, title: t(category.titleKey), symbol: category.symbol)
            }
            let playlists = configuration.playlists.map { playlist in
                tab(
                    .playlist(id: playlist.id), identifier: "playlist:\(playlist.id)",
                    title: playlist.name, symbol: "music.note.list"
                )
            }
            if libraryGroup.title.isEmpty || languageChanged {
                libraryGroup.title = t("sidebar.library")
                playlistsGroup.title = t("sidebar.playlists")
                playlistsGroup.sidebarActions = [
                    UIAction(title: t("options.playlist.create"), image: UIImage(systemName: "plus")) {
                        [weak self] _ in self?.router.present(.createPlaylist(songs: []))
                    }
                ]
            }
            if libraryGroup.children != categories { libraryGroup.children = categories }
            if playlistsGroup.children != playlists {
                let removed = Set(playlistsGroup.children).subtracting(playlists)
                playlistsGroup.children = playlists
                for tab in removed {
                    guard let page = tab.userInfo as? AppTab else { continue }
                    tabs.removeValue(forKey: page)
                    hosts.removeValue(forKey: page)
                }
            }
        }

        private func tab(_ page: AppTab, identifier: String, title: String, symbol: String) -> UITab {
            if let tab = tabs[page] {
                if tab.title != title { tab.title = title }
                return tab
            }
            let tab = UITab(title: title, image: UIImage(systemName: symbol), identifier: identifier) {
                [weak self] _ in self?.host(for: page) ?? UIViewController()
            }
            tab.userInfo = page
            tab.preferredPlacement = page.isSidebarOnly ? .sidebarOnly : .fixed
            tabs[page] = tab
            return tab
        }

        private func host(for page: AppTab) -> UIHostingController<PadHostedContent<AppTabStack>> {
            if let host = hosts[page] { return host }
            let host = makeHost(AppTabStack(tab: page, windowState: configuration.windowState))
            hosts[page] = host
            return host
        }

        private func makeHost<Content: View>(_ content: Content) -> UIHostingController<PadHostedContent<Content>> {
            UIHostingController(rootView: PadHostedContent(
                content: content, app: configuration.app, router: router,
                presentation: configuration.presentation, padChrome: configuration.padChrome,
                windowState: configuration.windowState
            ))
        }

        private func updateAccessory(in controller: UITabBarController) {
            let usesPadBar = configuration.usesPadBar
            let behavior: UITabBarController.MinimizeBehavior = usesPadBar ? .never : .onScrollDown
            if controller.tabBarMinimizeBehavior != behavior { controller.tabBarMinimizeBehavior = behavior }
            if usesPadBar {
                if controller.bottomAccessory != nil { controller.bottomAccessory = nil }
                return
            }
            if accessory == nil {
                let host = makeHost(PlayerAccessorySlot(publishes: true, usesUIKitPlacement: true))
                host.sizingOptions = .intrinsicContentSize
                controller.addChild(host)
                host.view.backgroundColor = .clear
                host.view.isUserInteractionEnabled = false
                accessory = UITabAccessory(contentView: host.view)
                controller.bottomAccessory = accessory
                host.didMove(toParent: controller)
            } else if controller.bottomAccessory !== accessory {
                controller.bottomAccessory = accessory
            }
        }

        private func isCompact(in controller: UITabBarController) -> Bool {
            configuration.isCompact || controller.traitCollection.horizontalSizeClass == .compact
        }

        private func isSidebarShown(in controller: UITabBarController) -> Bool {
            !isCompact(in: controller) && !controller.sidebar.isHidden
        }

        private func visibleSelection(_ selection: AppTab, in controller: UITabBarController) -> AppTab {
            if isCompact(in: controller) && selection.isSidebarOnly { return .library }
            if selection == .library && isSidebarShown(in: controller) {
                let last = router.lastLibraryTab
                if let tab = tabs[last], libraryGroup.children.contains(tab) { return last }
                return .albums
            }
            if let tab = tabs[selection], controller.tab(forIdentifier: tab.identifier) === tab {
                return selection
            }
            return .home
        }

        private func synchronizeSelection(in controller: UITabBarController, from selection: AppTab) {
            let showSidebar = isSidebarShown(in: controller)
            let page = visibleSelection(selection, in: controller)
            let library = tabs[.library]
            if !showSidebar, library?.isHidden == true { library?.isHidden = false }
            if controller.selectedTab !== tabs[page] { controller.selectedTab = tabs[page] }
            // Select a visible Library category before removing the standalone row.
            if showSidebar, library?.isHidden == false { library?.isHidden = true }
        }

        private func publishSidebarStateAfterUpdate(in controller: UITabBarController) {
            let selection = configuration.selectedTab
            let needsSelection = !isCompact(in: controller) && visibleSelection(selection, in: controller) != selection
            guard needsSelection || configuration.padChrome.isSidebarShown != isSidebarShown(in: controller) else {
                return
            }
            // UIKit is already synchronized. Publish to SwiftUI after its update pass.
            Task { @MainActor [weak self, weak controller] in
                guard let self, let controller else { return }
                publishSidebarState(in: controller)
                if router.selectedTab == selection, !isCompact(in: controller) {
                    publishSelection(from: selection, in: controller)
                }
            }
        }

        private func publishSidebarState(in controller: UITabBarController) {
            let shown = isSidebarShown(in: controller)
            if configuration.padChrome.isSidebarShown != shown { configuration.padChrome.isSidebarShown = shown }
        }

        private func publishSelection(from selection: AppTab, in controller: UITabBarController) {
            let page = visibleSelection(selection, in: controller)
            guard page != selection else { return }
            if case let .playlist(id) = selection, page == .home {
                router.dismissRoutes { $0 == .playlist(id: id) }
            } else {
                router.select(page)
            }
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
            animator: any UITabBarController.Sidebar.Animating
        ) {
            guard !isSynchronizing else { return }
            isSynchronizing = true
            defer { isSynchronizing = false }
            let selection = router.selectedTab
            synchronizeSelection(in: tabBarController, from: selection)
            publishSidebarState(in: tabBarController)
            // MainTabView transfers the path when entering compact width.
            if !isCompact(in: tabBarController) { publishSelection(from: selection, in: tabBarController) }
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            guard !isSynchronizing, let page = tab.userInfo as? AppTab else { return true }
            if tabBarController.selectedTab === tab, router.selectedTab == page {
                router.select(page)
                return false
            }
            return true
        }

        func tabBarController(
            _ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?
        ) {
            guard !isSynchronizing, let page = selectedTab.userInfo as? AppTab else { return }
            // UIKit can update its traits before SwiftUI transfers the sidebar stack.
            guard !isCompact(in: tabBarController) || !router.selectedTab.isSidebarOnly else { return }
            router.select(page)
        }

        private func playlist(for tab: UITab) -> Playlist? {
            guard case let .playlist(id)? = tab.userInfo as? AppTab else { return nil }
            return configuration.playlists.first { $0.id == id }
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebar: UITabBarController.Sidebar,
            contextMenuConfigurationFor tab: UITab
        ) -> UIContextMenuConfiguration? {
            guard let playlist = playlist(for: tab) else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                self?.playlistMenu(for: playlist)
            }
        }

        private func playlistMenu(for playlist: Playlist) -> UIMenu {
            let app = configuration.app
            let playback: [UIAction] = [
                UIAction(title: t("options.play"), image: UIImage(systemName: "play")) { _ in
                    Task { await app.player.playPlaylist(id: playlist.id) }
                },
                UIAction(title: t("shortcuts.playback.shuffle"), image: UIImage(systemName: "shuffle")) { _ in
                    Task { await app.player.playPlaylist(id: playlist.id, shuffle: true) }
                },
                UIAction(title: t("options.playNext"), image: UIImage(systemName: QueueSymbol.playNext)) { _ in
                    Task { await playlist.enqueueSongs(position: .next, app: app) }
                },
                UIAction(title: t("options.addLast"), image: UIImage(systemName: QueueSymbol.playLast)) { _ in
                    Task { await playlist.enqueueSongs(position: .last, app: app) }
                }
            ]
            var sections = [UIMenu(options: .displayInline, children: playback)]
            if playlist.isOwned(by: app.session.account?.username) {
                let edit = UIAction(title: t("options.playlist.edit"), image: UIImage(systemName: "pencil")) {
                    [weak self] _ in self?.router.present(.editPlaylist(playlist))
                }
                let delete = UIAction(
                    title: t("options.playlist.delete"), image: UIImage(systemName: "trash"), attributes: .destructive
                ) { [weak self] _ in self?.router.playlistPendingDeletion = playlist }
                sections.append(UIMenu(options: .displayInline, children: [edit, delete]))
            }
            return UIMenu(children: sections)
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebar: UITabBarController.Sidebar,
            trailingSwipeActionsConfigurationFor tab: UITab
        ) -> UISwipeActionsConfiguration? {
            guard let playlist = playlist(for: tab),
                  playlist.isOwned(by: configuration.app.session.account?.username) else { return nil }
            let delete = UIContextualAction(style: .destructive, title: t("options.playlist.delete")) {
                [weak self] _, _, complete in
                self?.router.playlistPendingDeletion = playlist
                complete(true)
            }
            delete.image = UIImage(systemName: "trash")
            let edit = UIContextualAction(style: .normal, title: t("options.playlist.edit")) {
                [weak self] _, _, complete in
                self?.router.present(.editPlaylist(playlist))
                complete(true)
            }
            edit.image = UIImage(systemName: "pencil")
            let actions = UISwipeActionsConfiguration(actions: [delete, edit])
            actions.performsFirstActionWithFullSwipe = false
            return actions
        }
    }
}

/// UIKit hosting starts a new SwiftUI tree, including for the accessory.
private struct PadHostedContent<Content: View>: View {
    let content: Content
    let app: AppModel
    let router: Router
    let presentation: PlayerPresentationState
    let padChrome: PadNavigationChromeState
    let windowState: TabWindowState

    var body: some View {
        WithPerceptionTracking {
            content
                .themeRoot()
                .appEnvironment(app, router: router)
                .environment(presentation)
                .environment(padChrome)
                // A standalone hosting controller defaults to a background scene phase.
                .environment(\.scenePhase, windowState.scenePhase)
        }
    }
}

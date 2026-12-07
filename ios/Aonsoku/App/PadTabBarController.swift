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
    let currentPageTitle: String?
    let isCompact: Bool
    let homeScrollOffset: CGFloat
    let usesPadBar: Bool
    let windowState: TabWindowState
    /// The Library categories' order and visibility, which the sidebar's
    /// Edit changes.
    let libraryLayout: ContentSettings
    let playlists: [Playlist]
    let language: AppLanguage

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = AdaptivePadTabBarController()
        controller.mode = .tabSidebar
        controller.sidebar.preferredLayout = .overlap
        controller.view.backgroundColor = .clear
        controller.sidebar.delegate = context.coordinator
        controller.delegate = context.coordinator
        controller.onHorizontalSizeClassChange = { [weak coordinator = context.coordinator] controller in
            coordinator?.handleHorizontalSizeClassChange(in: controller)
        }
        controller.onContentColumnChange = { [weak coordinator = context.coordinator] controller, column in
            coordinator?.applyContentColumn(column, in: controller)
        }
        controller.onContentColumnTransitionComplete = { [weak coordinator = context.coordinator] controller in
            coordinator?.handleContentColumnTransitionComplete(in: controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.update(controller, from: self)
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate, UITabBarController.Sidebar.Delegate,
        TabPathObserver, NavigationPopObserving {
        private var configuration: PadTabBarController
        private var tabs: [AppTab: UITab] = [:]
        private typealias TabHost = (container: UIViewController, content: UIViewController)
        private var hosts: [AppTab: TabHost] = [:]
        private let libraryGroup: UITabGroup = {
            let group = Coordinator.makeGroup("section.library")
            // The sidebar's Edit arranges the categories and hides them.
            group.allowsReordering = true
            return group
        }()
        private let playlistsGroup = Coordinator.makeGroup("section.playlists")
        /// The Library layout the sidebar shows. Saving an edit updates it
        /// before SwiftUI passes the new settings back.
        private var libraryLayout: ContentSettings
        private var appliedLibraryLayout: ContentSettings?
        /// Categories the layout shows once the open sidebar is no longer dimmed.
        private var deferredCategories: [UITab] = []
        /// UIKit owns the categories' order and visibility while the user edits the sidebar.
        private var isEditingSidebar = false
        private var loadingPlaylistCovers: Set<String> = []
        private var lastSidebarTab: UITab?
        private let currentPageContainer = TabHostContainerController()
        private var currentPageHost: AppTab?
        private lazy var currentPageTab: UITab = {
            let tab = UITab(title: "", image: nil, identifier: "current-page") { [currentPageContainer] _ in
                currentPageContainer
            }
            tab.preferredPlacement = .fixed
            tab.isHidden = true
            return tab
        }()
        private var accessory: UITabAccessory?
        private var accessoryMarker: PlayerAccessoryMarkerView?
        private var sidebarBottomBarHost: UIHostingController<PadHostedContent<SidebarAccountBar>>?
        private var transformedChromeViews: [WeakViewBox] = []
        private var appliedHomeScrollOffset: CGFloat = 0
        /// When Home's root last came on screen in top-bar mode.
        private var homeTopBarSince: CFTimeInterval?
        private var pendingSyncTask: Task<Void, Never>?
        private var pendingCurrentPageRestoreTask: Task<Void, Never>?
        private var isForcingCurrentPageRestore = false
        private var isSynchronizing = false
        /// What SwiftUI last gave while a switch was under way, applied once
        /// the switch is done.
        private var deferredConfiguration: PadTabBarController?
        /// A pop the stack made itself, as with its Back button, which the
        /// router learns of only once it is done: where the stack went back to.
        private var stackPop: StackPop?
        private var sidebarTitleBand: ClosedRange<CGFloat>?
        private weak var observedNavigationBar: UINavigationBar?
        private var navigationBarObservations: [NSKeyValueObservation] = []
        private weak var liftedLibraryBar: UINavigationBar?
        private var liftedContentControllers: [WeakControllerBox] = []
        /// The stack and the page the Library toolbar was last placed for.
        private weak var toolbarNavigation: UINavigationController?
        private weak var toolbarTopController: UIViewController?
        /// The push or pop the Library toolbar moves along with.
        private var followedToolbarTransition: ObjectIdentifier?
        /// A finished transition, which the stack can still report while the
        /// Library toolbar settles where it ended.
        private var settlingToolbarTransition: ObjectIdentifier?
        private var pendingLibraryToolbarTask: Task<Void, Never>?
        private weak var controller: UITabBarController?
        private var sidebarToggleObserver: NSObjectProtocol?

        private struct WeakViewBox {
            weak var view: UIView?
        }

        private struct WeakControllerBox {
            weak var controller: UIViewController?
        }

        private struct StackPop {
            weak var navigation: UINavigationController?
            let tab: AppTab
            /// The pages left above the stack's root.
            let depth: Int
            /// The stack's pages until UIKit applies the pop, which it can
            /// leave until its current transaction commits.
            var pendingCount: Int? = nil
        }

        private var t: Localizer { configuration.app.localizer }
        private var router: Router { configuration.router }

        init(_ configuration: PadTabBarController) {
            self.configuration = configuration
            libraryLayout = configuration.libraryLayout
            super.init()
            sidebarToggleObserver = NotificationCenter.default.addObserver(
                forName: .togglePadSidebar,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.toggleSidebar()
                }
            }
        }

        deinit {
            if let sidebarToggleObserver {
                NotificationCenter.default.removeObserver(sidebarToggleObserver)
            }
        }

        private func toggleSidebar() {
            guard let controller, !isCompact(in: controller) else { return }
            controller.sidebar.isHidden.toggle()
        }

        func update(_ controller: UITabBarController, from configuration: PadTabBarController) {
            self.controller = controller
            guard !isSynchronizing else {
                // UIKit laid SwiftUI out in the middle of a switch, as the pop
                // the Back button starts can: update once the switch is done.
                deferUpdate(controller, from: configuration)
                return
            }
            deferredConfiguration = nil
            let languageChanged = self.configuration.language != configuration.language
            let previousPlaylists = self.configuration.playlists
            if configuration.libraryLayout != self.configuration.libraryLayout {
                libraryLayout = configuration.libraryLayout
            }
            self.configuration = configuration
            if router.tabPathObserver !== self { router.tabPathObserver = self }
            if NavigationPops.observer !== self {
                NavigationPops.observer = self
                NavigationPops.installIfNeeded()
            }
            isSynchronizing = true
            defer { isSynchronizing = false }

            if controller.tabs.isEmpty {
                currentPageContainer.view.backgroundColor = .clear
                currentPageContainer.onLayoutChange = { [weak self] in
                    (self?.controller as? AdaptivePadTabBarController)?.scheduleContentColumnUpdate()
                }
                let home = tab(.home, identifier: "home", title: t("sidebar.home"), symbol: "house.fill")
                let library = tab(
                    .library, identifier: "library", title: t("sidebar.library"), symbol: "books.vertical.fill"
                )
                let search = UISearchTab { [weak self] _ in
                    self?.host(for: .search).container ?? UIViewController()
                }
                search.automaticallyActivatesSearch = false
                search.title = t("sidebar.miniSearch")
                search.userInfo = AppTab.search
                tabs[.search] = search
                controller.compactTabIdentifiers = [home.identifier, library.identifier, search.identifier]
                controller.tabs = [search, home, library, libraryGroup, playlistsGroup, currentPageTab]

                let accountHost = makeHost(SidebarAccountBar())
                accountHost.sizingOptions = .intrinsicContentSize
                accountHost.safeAreaRegions = []
                accountHost.view.backgroundColor = .clear
                let bottomBar = SidebarAccountBottomBar(content: accountHost.view)
                bottomBar.onTintAdjustmentChange = { [weak self] in self?.showDeferredCategories() }
                controller.sidebar.bottomBarView = bottomBar
                sidebarBottomBarHost = accountHost
            }
            updateSidebarItems(languageChanged: languageChanged)
            refreshChangedPlaylistCovers(in: controller.sidebar, previous: previousPlaylists)
            updateAccessory(in: controller)
            updateHomeChrome(in: controller)
            synchronizeSelection(
                in: controller, from: configuration.selectedTab,
                currentPageTitle: currentPageTitle(for: configuration.selectedTab)
            )
            updateLibraryToolbar(in: controller)
            publishSidebarStateAfterUpdate(in: controller)
            Task { @MainActor [weak self, weak controller] in
                guard let self, let controller else { return }
                self.updateLibraryToolbar(in: controller)
            }
        }

        /// Keeps the newest configuration for after the switch under way, which
        /// a nested update would undo halfway, as it did the Back button's.
        private func deferUpdate(_ controller: UITabBarController, from configuration: PadTabBarController) {
            let isScheduled = deferredConfiguration != nil
            deferredConfiguration = configuration
            guard !isScheduled else { return }
            Task { @MainActor [weak self, weak controller] in
                guard let self, let controller, let configuration = self.deferredConfiguration else { return }
                self.deferredConfiguration = nil
                self.update(controller, from: configuration)
            }
        }

        private static func makeGroup(_ identifier: String) -> UITabGroup {
            // UIKit requires a controller for root groups, even for section-only groups.
            let group = UITabGroup(title: "", image: nil, identifier: identifier, children: []) { _ in
                UIViewController()
            }
            group.preferredPlacement = .sidebarOnly
            group.sidebarAppearance = .rootSection
            group.isSidebarDestination = false
            let navigation = UINavigationController()
            navigation.setNavigationBarHidden(true, animated: false)
            group.managingNavigationController = navigation
            return group
        }

        private func updateSidebarItems(languageChanged: Bool) {
            if languageChanged {
                tabs[.home]?.title = t("sidebar.home")
                tabs[.library]?.title = t("sidebar.library")
                tabs[.search]?.title = t("sidebar.miniSearch")
            }

            // Every category stays a child. The layout hides and orders them.
            let categories = LibraryCategory.allCases.map { category in
                let item = tab(category.tab, identifier: category.rawValue, title: t(category.titleKey), symbol: category.symbol)
                if !item.allowsHiding {
                    item.allowsHiding = true
                    item.isHiddenByDefault = ContentSettings().isHidden(category)
                }
                return item
            }
            let playlists = configuration.playlists.map { playlist in
                tab(
                    .playlist(id: playlist.id), identifier: "playlist:\(playlist.id)",
                    title: playlist.name, symbol: playlist.isFavorites ? "heart.fill" : "music.note.list"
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
            applyLibraryLayout()
            if playlistsGroup.children != playlists {
                let removed = Set(playlistsGroup.children).subtracting(playlists)
                playlistsGroup.children = playlists
                for tab in removed {
                    guard let page = tab.userInfo as? AppTab else { continue }
                    if currentPageHost == page { restoreCurrentPageHost() }
                    if lastSidebarTab === tab { lastSidebarTab = nil }
                    tabs.removeValue(forKey: page)
                    hosts.removeValue(forKey: page)
                }
            }
        }

        /// Shows the saved order and visibility of the Library categories.
        /// UIKit owns them while the user edits the sidebar.
        private func applyLibraryLayout() {
            showDeferredCategories()
            guard !isEditingSidebar, appliedLibraryLayout != libraryLayout else { return }
            let previous = appliedLibraryLayout
            appliedLibraryLayout = libraryLayout
            let order = libraryLayout.libraryCategories.map(\.rawValue)
            if libraryGroup.displayOrderIdentifiers != order { libraryGroup.displayOrderIdentifiers = order }
            for category in LibraryCategory.allCases {
                let hidden = libraryLayout.isHidden(category)
                // Leave a top bar projection's suppression to synchronizeSelection.
                guard previous?.isHidden(category) != hidden, let tab = tabs[category.tab] else { continue }
                deferredCategories.removeAll { $0 === tab }
                if !hidden, isSidebarDimmed {
                    deferredCategories.append(tab)
                } else if tab.isHidden != hidden {
                    tab.isHidden = hidden
                }
            }
        }

        /// A sheet over the open sidebar dims it, for example Settings opened
        /// from its account bar. A row UIKit adds then never gets the
        /// sidebar's monochrome icon and text, so a category shown meanwhile
        /// waits for the sheet to close.
        private var isSidebarDimmed: Bool {
            guard let controller, !controller.sidebar.isHidden,
                  let bar = controller.sidebar.bottomBarView, bar.window != nil else { return false }
            return bar.tintAdjustmentMode == .dimmed
        }

        private func showDeferredCategories() {
            guard !deferredCategories.isEmpty, !isEditingSidebar, !isSidebarDimmed else { return }
            let shown = deferredCategories
            deferredCategories = []
            for tab in shown where tab.isHidden && !isUserHidden(tab) { tab.isHidden = false }
        }

        /// Saves the layout the user arranged in the sidebar. Reordering also
        /// works by dragging outside editing, when only the order changes.
        private func saveLibraryLayout(includingVisibility: Bool) {
            guard !isEditingSidebar else { return }
            let order = libraryGroup.displayOrder.compactMap { LibraryCategory(rawValue: $0.identifier) }
            let hidden = LibraryCategory.allCases.filter { tabs[$0.tab]?.isHidden == true }
            let arrange = { (content: inout ContentSettings) in
                content.setLibraryOrder(order)
                guard includingVisibility else { return }
                for category in LibraryCategory.allCases {
                    content.setHidden(hidden.contains(category), for: category)
                }
            }
            var layout = libraryLayout
            arrange(&layout)
            appliedLibraryLayout = layout
            guard layout != libraryLayout else { return }
            libraryLayout = layout
            configuration.app.settings.update { arrange(&$0.content) }
        }

        private func isUserHidden(_ tab: UITab) -> Bool {
            guard let page = tab.userInfo as? AppTab, let category = LibraryCategory(page) else { return false }
            return libraryLayout.isHidden(category)
        }

        private func tab(_ page: AppTab, identifier: String, title: String, symbol: String) -> UITab {
            if let tab = tabs[page] {
                if tab.title != title { tab.title = title }
                return tab
            }
            let tab = UITab(title: title, image: UIImage(systemName: symbol), identifier: identifier) {
                [weak self] _ in self?.host(for: page).container ?? UIViewController()
            }
            tab.userInfo = page
            tab.preferredPlacement = page.isSidebarOnly ? .sidebarOnly : .fixed
            tabs[page] = tab
            return tab
        }

        private func host(for page: AppTab) -> TabHost {
            if let host = hosts[page] { return host }
            let container = TabHostContainerController()
            container.view.backgroundColor = .clear
            container.onLayoutChange = { [weak self] in
                (self?.controller as? AdaptivePadTabBarController)?.scheduleContentColumnUpdate()
            }
            let content = makeHost(AppTabStack(tab: page, windowState: configuration.windowState))
            content.view.backgroundColor = .clear
            hosts[page] = (container, content)
            mount(content, in: container)
            return (container, content)
        }

        /// Each UITab needs its own controller. Move the existing SwiftUI host
        /// between those containers so its NavigationStack and Back gesture survive.
        private func mount(_ content: UIViewController, in container: UIViewController) {
            if content.parent != nil {
                content.willMove(toParent: nil)
                content.view.removeFromSuperview()
                content.removeFromParent()
            }
            container.addChild(content)
            let view: UIView = content.view
            view.translatesAutoresizingMaskIntoConstraints = false
            container.view.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.view.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor)
            ])
            content.didMove(toParent: container)
        }

        private func restoreCurrentPageHost() {
            pendingCurrentPageRestoreTask?.cancel()
            pendingCurrentPageRestoreTask = nil
            if let page = currentPageHost, let host = hosts[page] {
                mount(host.content, in: host.container)
            }
            currentPageHost = nil
        }

        private func makeHost<Content: View>(_ content: Content) -> UIHostingController<PadHostedContent<Content>> {
            UIHostingController(rootView: PadHostedContent(
                content: content, app: configuration.app, router: router,
                presentation: configuration.presentation, padChrome: configuration.padChrome,
                windowState: configuration.windowState
            ))
        }

        private func updateAccessory(in controller: UITabBarController) {
            let usesPadBar = !isCompact(in: controller)
            let behavior: UITabBarController.MinimizeBehavior = usesPadBar ? .never : .onScrollDown
            if controller.tabBarMinimizeBehavior != behavior { controller.tabBarMinimizeBehavior = behavior }
            if usesPadBar {
                accessoryMarker?.update(isInline: nil, isEnabled: false) { _ in }
                if controller.bottomAccessory != nil { controller.bottomAccessory = nil }
                return
            }
            let presentation = configuration.presentation
            let onChange: (PlayerAccessoryLayout) -> Void = { [weak presentation] layout in
                presentation?.accessory = layout
            }
            if let accessoryMarker, let accessory {
                accessoryMarker.update(isInline: nil, isEnabled: true, onChange: onChange)
                if controller.bottomAccessory !== accessory {
                    controller.bottomAccessory = accessory
                }
            } else {
                let previous = presentation.accessory?.style == .mini ? presentation.accessory : nil
                let marker = PlayerAccessoryMarkerView(
                    isInline: nil, isEnabled: true, previousLayout: previous, onChange: onChange
                )
                marker.backgroundColor = .clear
                let accessory = UITabAccessory(contentView: marker)
                accessoryMarker = marker
                self.accessory = accessory
                controller.bottomAccessory = accessory
            }
        }

        private func isCompact(in controller: UITabBarController) -> Bool {
            let sizeClass = controller.traitCollection.horizontalSizeClass
            if sizeClass != .unspecified { return sizeClass == .compact }
            return configuration.isCompact || !configuration.usesPadBar
        }

        private func isSidebarShown(in controller: UITabBarController) -> Bool {
            !isCompact(in: controller) && !controller.sidebar.isHidden
        }

        private func updateHomeChrome(in controller: UITabBarController, animated: Bool = false) {
            if controller.isTabBarHidden {
                controller.setTabBarHidden(false, animated: false)
            }

            let isHomeTopBar = !isSidebarShown(in: controller) && !isCompact(in: controller)
                && configuration.selectedTab == .home && router.selectedTab == .home
                && router.currentPath.isEmpty
            let offset: CGFloat = isHomeTopBar
                ? min(max(configuration.homeScrollOffset, 0), PadNavigationChromeState.homeScrollCollapseDistance)
                : 0
            if !isHomeTopBar {
                homeTopBarSince = nil
            } else if homeTopBarSince == nil {
                homeTopBarSince = CACurrentMediaTime()
            }
            let shouldAnimateRestore = animated || (!isHomeTopBar && appliedHomeScrollOffset > 0)
            // Coming back to a scrolled Home root moves the bars away again
            // rather than letting them vanish in one frame.
            let returns = homeTopBarSince.map { CACurrentMediaTime() - $0 < 0.6 } ?? false
            let shouldAnimateCollapse = animated || (returns && offset - appliedHomeScrollOffset > 24)

            let targets = offset > 0 ? homeChromeViews(in: controller) : []
            for box in transformedChromeViews {
                guard let previous = box.view else { continue }
                if offset == 0 || !targets.contains(where: { $0 === previous }) {
                    resetChromeView(previous, animated: shouldAnimateRestore)
                }
            }

            if offset > 0 {
                let progress = min(max(offset / 64, 0), 1)
                let alpha = max(0, 1 - progress)
                let transform = CGAffineTransform(translationX: 0, y: -offset)
                for view in targets {
                    view.isUserInteractionEnabled = progress < 0.85
                }
                let collapse = {
                    for view in targets {
                        view.transform = transform
                        view.alpha = alpha
                    }
                }
                if shouldAnimateCollapse {
                    UIView.animate(
                        withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                        animations: collapse
                    )
                } else {
                    collapse()
                }
                transformedChromeViews = targets.map { WeakViewBox(view: $0) }
            } else {
                transformedChromeViews.removeAll()
            }
            appliedHomeScrollOffset = offset
        }

        private func homeChromeViews(in controller: UITabBarController) -> [UIView] {
            var seen = Set<ObjectIdentifier>()
            var result: [UIView] = []
            func appendUnique(_ view: UIView?) {
                guard let view, seen.insert(ObjectIdentifier(view)).inserted else { return }
                result.append(view)
            }

            appendUnique(navigationBar(in: hosts[.home]?.content.viewIfLoaded))
            if !controller.tabBar.isHidden, controller.tabBar.superview != nil {
                appendUnique(controller.tabBar)
            }

            let childViews = Set(controller.children.compactMap { $0.viewIfLoaded }.map(ObjectIdentifier.init))
            let accessoryViewId = accessory.map { ObjectIdentifier($0.contentView) }
            for subview in controller.view.subviews {
                let id = ObjectIdentifier(subview)
                guard !childViews.contains(id), id != accessoryViewId,
                      !subview.isHidden,
                      subview.bounds.height > 0, subview.bounds.height <= 120,
                      subview.center.y <= 140 else { continue }
                appendUnique(subview)
            }
            return result
        }

        private func resetChromeView(_ view: UIView, animated: Bool) {
            view.isUserInteractionEnabled = true
            guard view.transform != .identity || view.alpha != 1 else { return }
            if animated {
                UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    view.transform = .identity
                    view.alpha = 1
                }
            } else {
                view.transform = .identity
                view.alpha = 1
            }
        }

        private func navigationBar(in view: UIView?) -> UINavigationBar? {
            guard let view else { return nil }
            if let bar = view as? UINavigationBar { return bar }
            return view.subviews.lazy.compactMap { self.navigationBar(in: $0) }.first
        }

        private func navigationController(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let nav = controller as? UINavigationController { return nav }
            return controller.children.lazy.compactMap { self.navigationController(in: $0) }.first
        }

        private func visibleSelection(_ selection: AppTab, in controller: UITabBarController) -> AppTab {
            if isCompact(in: controller) && selection.isSidebarOnly { return .library }
            if let category = LibraryCategory(selection), libraryLayout.isHidden(category) {
                // The user hid this category. The open sidebar shows another one instead.
                guard isSidebarShown(in: controller) else { return .library }
                return libraryLayout.sidebarTab(preferring: router.lastLibraryTab) ?? .library
            }
            if let tab = tabs[selection], controller.tab(forIdentifier: tab.identifier) === tab {
                return selection
            }
            return .home
        }

        /// A link or `navigate(to:)` changed `tab`'s stack. Switching between
        /// the tab and the page's title tab before SwiftUI pushes or pops the
        /// page moves the stack between containers while no transition runs,
        /// and the top bar changes along with the transition, not after it.
        func tabPathDidChange(_ tab: AppTab, to path: [AppRoute]) {
            // The router knows again where the stack goes.
            if stackPop?.tab == tab { stackPop = nil }
            guard let controller, !isSynchronizing, tab == router.selectedTab, tab == configuration.selectedTab,
                  !isCompact(in: controller), !isSidebarShown(in: controller),
                  visibleSelection(tab, in: controller) == tab,
                  let nav = navigationController(in: hosts[tab]?.content),
                  nav.transitionCoordinator == nil,
                  // A stack that already shows `path` popped itself, as a swipe back does.
                  nav.viewControllers.count != path.count + 1
            else { return }
            isSynchronizing = true
            isForcingCurrentPageRestore = true
            defer {
                isForcingCurrentPageRestore = false
                isSynchronizing = false
            }
            synchronizeSelection(in: controller, from: tab, currentPageTitle: path.last.map(pageTitle(for:)))
        }

        /// The title tab's title, as MainTabView gives it.
        private func pageTitle(for route: AppRoute) -> String {
            configuration.padChrome.pageTitle(for: route)
                ?? route.padPageTitle(t, playlists: configuration.playlists)
        }

        /// The title tab's title for the page `depth` pages above the root of
        /// a stack that shows `path`; none for the root itself.
        private func pageTitle(atDepth depth: Int, in path: [AppRoute]) -> String? {
            depth > 0 && depth <= path.count ? pageTitle(for: path[depth - 1]) : nil
        }

        /// The title tab's title: the router's page, or the page the stack went
        /// back to while the router has yet to learn of a pop it made itself.
        private func currentPageTitle(for selection: AppTab) -> String? {
            guard let pop = stackPop else { return configuration.currentPageTitle }
            let path = router.path(for: pop.tab)
            guard pop.tab == selection, pop.depth < path.count, let nav = pop.navigation,
                  nav === navigationController(in: hosts[pop.tab]?.content),
                  // Popped, or about to: UIKit lays SwiftUI out as it applies the pop.
                  nav.viewControllers.count == pop.depth + 1 || nav.viewControllers.count == pop.pendingCount
            else {
                stackPop = nil
                return configuration.currentPageTitle
            }
            return pageTitle(atDepth: pop.depth, in: path)
        }

        private func synchronizeSelection(
            in controller: UITabBarController, from selection: AppTab, currentPageTitle: String?
        ) {
            let compact = isCompact(in: controller)
            let showSidebar = isSidebarShown(in: controller)
            let page = visibleSelection(selection, in: controller)
            let library = tabs[.library]
            if !showSidebar, library?.isHidden == true { library?.isHidden = false }

            let selectedTab: UITab?
            if !showSidebar, !compact, page == selection, page == configuration.selectedTab,
               let title = currentPageTitle {
                pendingCurrentPageRestoreTask?.cancel()
                pendingCurrentPageRestoreTask = nil
                if currentPageTab.title != title { currentPageTab.title = title }
                if currentPageTab.isHidden { currentPageTab.isHidden = false }
                if currentPageHost != page {
                    restoreCurrentPageHost()
                    mount(host(for: page).content, in: currentPageContainer)
                    currentPageHost = page
                }
                selectedTab = currentPageTab
            } else if !showSidebar, !compact, !isForcingCurrentPageRestore, currentPageHost == page,
                      let nav = navigationController(in: hosts[page]?.content),
                      nav.transitionCoordinator != nil || nav.viewControllers.count > 1 {
                waitForCurrentPagePop(in: nav, controller: controller)
                selectedTab = currentPageTab
            } else {
                restoreCurrentPageHost()
                // UIKit keeps a selected hidden tab's content, but reveal Library
                // before selecting it to guarantee it can be reached from a Back action.
                if page == .library, controller.selectedTab !== library { library?.isHidden = false }
                selectedTab = tabs[page]
            }
            let previousSidebarTab = lastSidebarTab
            if let selectedTab, (selectedTab.userInfo as? AppTab)?.isSidebarOnly == true {
                // The sidebar's checkmarks show hidden tabs while the user edits it.
                if selectedTab.isHidden, !isEditingSidebar, !isUserHidden(selectedTab) {
                    selectedTab.isHidden = false
                }
                lastSidebarTab = selectedTab
            }
            if controller.selectedTab !== selectedTab {
                controller.selectedTab = selectedTab
                (controller as? AdaptivePadTabBarController)?.scheduleContentColumnUpdate()
            }
            if selectedTab !== currentPageTab, !currentPageTab.isHidden { currentPageTab.isHidden = true }
            if showSidebar, library?.isHidden == false { library?.isHidden = true }
            if !compact, !isEditingSidebar, let previousSidebarTab, previousSidebarTab !== selectedTab {
                // UIKit remembers the last sidebar-only selection in the top bar.
                // Suppress that projection until a new sidebar tab takes its place.
                let hide = isUserHidden(previousSidebarTab) || (!showSidebar && lastSidebarTab === previousSidebarTab)
                if previousSidebarTab.isHidden != hide { previousSidebarTab.isHidden = hide }
            }
        }

        /// Wait for the hosted navigation stack's pop transition (such as a zoom
        /// dismissal) to finish before reparenting the host back to its root tab.
        private func waitForCurrentPagePop(in nav: UINavigationController, controller: UITabBarController) {
            if let coordinator = nav.transitionCoordinator {
                pendingCurrentPageRestoreTask?.cancel()
                pendingCurrentPageRestoreTask = nil
                coordinator.animate(alongsideTransition: nil) { [weak self, weak controller] _ in
                    Task { @MainActor [weak self, weak controller] in
                        guard let self, let controller else { return }
                        self.scheduleSynchronize(in: controller)
                    }
                }
                return
            }
            guard pendingCurrentPageRestoreTask == nil else { return }
            pendingCurrentPageRestoreTask = Task { @MainActor [weak self, weak nav, weak controller] in
                defer { self?.pendingCurrentPageRestoreTask = nil }
                // Give the separately hosted NavigationStack a few frames to start
                // popping before falling back to a direct restore.
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled, let self, let controller else { return }
                    guard let nav else {
                        self.scheduleSynchronize(in: controller)
                        return
                    }
                    if let coordinator = nav.transitionCoordinator {
                        coordinator.animate(alongsideTransition: nil) { [weak self, weak controller] _ in
                            Task { @MainActor [weak self, weak controller] in
                                guard let self, let controller else { return }
                                self.scheduleSynchronize(in: controller)
                            }
                        }
                        return
                    }
                    if nav.viewControllers.count <= 1 {
                        self.scheduleSynchronize(in: controller)
                        return
                    }
                }
                guard !Task.isCancelled, let self, let controller else { return }
                self.forceRestoreCurrentPage(in: controller)
            }
        }

        private func forceRestoreCurrentPage(in controller: UITabBarController) {
            isForcingCurrentPageRestore = true
            defer { isForcingCurrentPageRestore = false }
            synchronizeFromUIKit(in: controller, animatedHomeChrome: false)
        }

        // MARK: Pops the stack makes itself

        /// The tab whose stack `nav` is, while that stack shows with the top bar.
        private func topBarTab(of nav: UINavigationController, in controller: UITabBarController) -> AppTab? {
            let tab = router.selectedTab
            guard tab == configuration.selectedTab, !isCompact(in: controller), !isSidebarShown(in: controller),
                  visibleSelection(tab, in: controller) == tab,
                  navigationController(in: hosts[tab]?.content) === nav
            else { return nil }
            return tab
        }

        /// The Back button, its menu or a key is about to pop the stack, which
        /// SwiftUI reports to the router only once the pop is done. Switching
        /// tabs now moves the stack while no transition runs, as
        /// `tabPathDidChange` does for the router's own pops.
        func navigationController(_ nav: UINavigationController, willPopTo index: Int) {
            guard let controller, !isSynchronizing, let tab = topBarTab(of: nav, in: controller),
                  nav.transitionCoordinator == nil,
                  // A pop the router asked for has already moved the stack.
                  nav.viewControllers.count == router.path(for: tab).count + 1,
                  !gestureMovesPage(in: nav)
            else { return }
            let path = router.path(for: tab)
            let depth = min(max(index, 0), path.count)
            stackPop = StackPop(navigation: nav, tab: tab, depth: depth, pendingCount: nav.viewControllers.count)
            isSynchronizing = true
            isForcingCurrentPageRestore = true
            defer {
                isForcingCurrentPageRestore = false
                isSynchronizing = false
            }
            synchronizeSelection(in: controller, from: tab, currentPageTitle: pageTitle(atDepth: depth, in: path))
        }

        func navigationControllerDidStartPop(_ nav: UINavigationController) {
            guard let controller else { return }
            if let pop = stackPop, pop.navigation === nav {
                if nav.viewControllers.count == pop.depth + 1 {
                    stackPop?.pendingCount = nil
                    if let coordinator = nav.transitionCoordinator {
                        // A pop that is cancelled shows where the stack stays.
                        coordinator.animate(alongsideTransition: nil) { [weak self, weak nav, weak controller] context in
                            guard context.isCancelled, let self, let controller else { return }
                            if stackPop?.navigation === nav { stackPop = nil }
                            scheduleSynchronize(in: controller)
                        }
                    }
                } else if nav.viewControllers.count == pop.pendingCount {
                    confirmPendingPop(in: nav, controller: controller)
                } else {
                    // The stack went elsewhere after all.
                    stackPop = nil
                    scheduleSynchronize(in: controller)
                }
            }
            // The Library toolbar moves along with the pop, following a swipe back.
            let page = (controller.selectedTab?.userInfo as? AppTab) ?? currentPageHost
            if let page, navigationController(in: hosts[page]?.content) === nav {
                updateLibraryToolbar(in: controller)
            }
            guard let tab = topBarTab(of: nav, in: controller), currentPageHost == tab,
                  let coordinator = nav.transitionCoordinator, coordinator.isInteractive
            else { return }
            // A swipe back retitles the title tab once the finger lets the page go.
            let depth = nav.viewControllers.count - 1
            coordinator.notifyWhenInteractionChanges { [weak self, weak nav, weak controller] context in
                guard !context.isCancelled, let self, let nav, let controller else { return }
                swipeBackWillFinish(in: nav, at: depth, controller: controller)
            }
        }

        /// UIKit can apply a pop only once its current transaction commits. The
        /// title tab keeps the page the stack goes back to meanwhile, and shows
        /// the stack's page again if it never pops.
        private func confirmPendingPop(in nav: UINavigationController, controller: UITabBarController) {
            Task { @MainActor [weak self, weak nav, weak controller] in
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(16))
                    guard let self, let nav, let pop = self.stackPop, pop.navigation === nav,
                          let pendingCount = pop.pendingCount
                    else { return }
                    if nav.viewControllers.count == pop.depth + 1 {
                        self.stackPop?.pendingCount = nil
                        return
                    }
                    if nav.viewControllers.count != pendingCount { break }
                }
                guard let self, let controller, let pop = self.stackPop, pop.navigation === nav,
                      pop.pendingCount != nil
                else { return }
                self.stackPop = nil
                self.scheduleSynchronize(in: controller)
            }
        }

        /// A swipe back passed the point where it finishes: the title tab shows
        /// the page it goes back to. Going back to the root still moves the
        /// stack once the pop is done, since moving it now would cut it short.
        private func swipeBackWillFinish(in nav: UINavigationController, at depth: Int, controller: UITabBarController) {
            guard depth > 0, !isSynchronizing, let tab = topBarTab(of: nav, in: controller), currentPageHost == tab,
                  nav.viewControllers.count == depth + 1
            else { return }
            let path = router.path(for: tab)
            // The router already knows.
            guard depth < path.count else { return }
            stackPop = StackPop(navigation: nav, tab: tab, depth: depth)
            isSynchronizing = true
            defer { isSynchronizing = false }
            synchronizeSelection(in: controller, from: tab, currentPageTitle: pageTitle(atDepth: depth, in: path))
        }

        /// Whether a gesture drives the pop, as the swipe back or the zoom back
        /// into the artwork does, rather than the Back button, a key or
        /// VoiceOver. Moving the stack would cancel the gesture's touches.
        /// Any gesture in the page that goes counts. Elsewhere only a gesture
        /// that moves something, a pan or a pinch as the zoom back has, does:
        /// the views around the page follow the touch that taps the Back button
        /// too (the button's glass, its menu, SwiftUI's host and the window),
        /// and the bar never counts. The top bar goes back as soon as the
        /// button is tapped.
        private func gestureMovesPage(in nav: UINavigationController) -> Bool {
            func isActive(_ recognizer: UIGestureRecognizer) -> Bool {
                recognizer.state == .began || recognizer.state == .changed
            }
            /// A gesture in the page itself, which the Back button's touch never reaches.
            func movesPage(_ recognizer: UIGestureRecognizer) -> Bool {
                !(recognizer is UIHoverGestureRecognizer) && isActive(recognizer)
            }
            /// A gesture around the page, which can see the Back button's touch.
            func carriesPage(_ recognizer: UIGestureRecognizer) -> Bool {
                (recognizer is UIPanGestureRecognizer || recognizer is UIPinchGestureRecognizer
                    || recognizer is UIRotationGestureRecognizer) && isActive(recognizer)
            }
            let popGestures = [nav.interactivePopGestureRecognizer, nav.interactiveContentPopGestureRecognizer]
            if popGestures.contains(where: { $0.map(isActive) == true }) { return true }
            guard let view = nav.viewIfLoaded else { return false }
            // Before the pop, the page on top is the one that goes.
            let page = nav.topViewController?.viewIfLoaded
            func inPage(_ view: UIView) -> Bool {
                view.gestureRecognizers?.contains(where: movesPage) == true || view.subviews.contains(where: inPage)
            }
            if let page, inPage(page) { return true }
            func besidePage(_ view: UIView) -> Bool {
                guard view !== page, !(view is UINavigationBar) else { return false }
                return view.gestureRecognizers?.contains(where: carriesPage) == true
                    || view.subviews.contains(where: besidePage)
            }
            var around: UIView? = view
            while let current = around {
                if current.gestureRecognizers?.contains(where: carriesPage) == true { return true }
                around = current.superview
            }
            return view.subviews.contains(where: besidePage)
        }

        private func publishSidebarStateAfterUpdate(in controller: UITabBarController) {
            let selection = configuration.selectedTab
            let regular = !isCompact(in: controller)
            let needsSelection = regular && visibleSelection(selection, in: controller) != selection
            guard needsSelection || configuration.padChrome.isPadRegular != regular
                || configuration.padChrome.isSidebarShown != isSidebarShown(in: controller) else {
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
            let regular = !isCompact(in: controller)
            if configuration.padChrome.isPadRegular != regular { configuration.padChrome.isPadRegular = regular }
            let shown = isSidebarShown(in: controller)
            if configuration.padChrome.isSidebarShown != shown { configuration.padChrome.isSidebarShown = shown }
            if router.isSidebarShown != shown { router.isSidebarShown = shown }
            if shown || !regular, configuration.padChrome.homeScrollOffset != 0 {
                configuration.padChrome.homeScrollOffset = 0
            }
        }

        private func publishSelection(from selection: AppTab, in controller: UITabBarController) {
            let page = visibleSelection(selection, in: controller)
            guard page != selection else { return }
            if case let .playlist(id) = selection, page == .home {
                router.dismissRoutes { $0 == .playlist(id: id) }
            } else {
                router.select(page, resetPaths: !isCompact(in: controller))
            }
        }

        func handleHorizontalSizeClassChange(in controller: UITabBarController) {
            scheduleSynchronize(in: controller, animatedHomeChrome: true)
        }

        func handleContentColumnTransitionComplete(in controller: UITabBarController) {
            configuration.padChrome.sidebarLayoutRevision &+= 1
            if let page = (controller.selectedTab?.userInfo as? AppTab) ?? currentPageHost,
               let host = hosts[page]?.content {
                observeNavigationBar(in: host, controller: controller)
            }
        }

        func applyContentColumn(_ column: CGRect?, in controller: UITabBarController) {
            let page = (controller.selectedTab?.userInfo as? AppTab) ?? currentPageHost
            guard let page, let host = hosts[page]?.content, let container = host.parent?.view,
                  let window = controller.view.window, container.window === window else { return }
            observeNavigationBar(in: host, controller: controller)
            let native = container.convert(container.safeAreaLayoutGuide.layoutFrame, to: window)
            // Keep the host full-bleed and adjust only the content column's
            // horizontal safe area. Each page inside `NavigationStack` owns
            // its player bar clearance via `padPlayerBarInset()`, while the
            // overlay slot stays anchored at the window's bottom safe area.
            var insets = host.additionalSafeAreaInsets
            let left = column.map { max(0, $0.minX - native.minX) } ?? 0
            let right = column.map { max(0, native.maxX - $0.maxX) } ?? 0
            guard abs(insets.left - left) > 0.25 || abs(insets.right - right) > 0.25 else { return }
            insets.left = left
            insets.right = right
            host.additionalSafeAreaInsets = insets
        }

        private func observeNavigationBar(in host: UIViewController, controller: UITabBarController) {
            let bar = navigationBar(in: host.viewIfLoaded)
            if bar !== observedNavigationBar {
                observedNavigationBar = bar
                navigationBarObservations = bar.map { bar in
                    [
                        bar.observe(\.bounds, options: [.new]) { [weak self, weak controller] _, _ in
                            Task { @MainActor [weak self, weak controller] in
                                guard let self, let controller else { return }
                                self.updateSidebarTitleBand(in: controller)
                                self.updateLibraryToolbar(in: controller)
                            }
                        },
                        bar.observe(\.center, options: [.new]) { [weak self, weak controller] _, _ in
                            Task { @MainActor [weak self, weak controller] in
                                guard let self, let controller else { return }
                                self.updateSidebarTitleBand(in: controller)
                                self.updateLibraryToolbar(in: controller)
                            }
                        }
                    ]
                } ?? []
            }
            updateSidebarTitleBand(in: controller)
            updateLibraryToolbar(in: controller)
        }

        /// Lifts a top-bar Library list's navigation bar into the tab bar's row
        /// and gives the list the space below it. Both follow the stack itself:
        /// they move with its push or pop, not when the router changes the path.
        private func updateLibraryToolbar(in controller: UITabBarController, waitsForStack: Bool = true) {
            let page = (controller.selectedTab?.userInfo as? AppTab) ?? currentPageHost
            let host = page.flatMap { hosts[$0]?.content }
            let nav = navigationController(in: host)
            let isTopBar = !isCompact(in: controller) && controller.sidebar.isHidden
            if waitsForStack, isTopBar, let page, let nav, stackLags(nav, behind: page) {
                // SwiftUI has yet to push or pop what the router changed: the
                // page on screen keeps the bar and the space until it goes.
                waitForLibraryToolbarTransition(of: page, in: nav, controller: controller)
                return
            }
            pendingLibraryToolbarTask?.cancel()
            pendingLibraryToolbarTask = nil
            var bar: UINavigationBar?
            var lift: CGFloat = 0
            var reclaimedTopVC: UIViewController?
            var reclaim: CGFloat = 0
            if isTopBar,
               let page, let nav, isLibraryList(in: page, at: nav.viewControllers.count - 1),
               let window = controller.view.window, let host,
               let candidate = navigationBar(in: host.viewIfLoaded),
               !candidate.isHidden, candidate.bounds.height > 0,
               let parent = candidate.superview, candidate.window === window {
                let safeTop = window.safeAreaLayoutGuide.layoutFrame.minY
                let tabBar = controller.tabBar
                let tabFrame = tabBar.convert(tabBar.bounds, to: window)
                let guideTop = controller.view.convert(controller.contentLayoutGuide.layoutFrame, to: window).minY
                // The tab bar property can refer to the bottom bar while UIKit hosts
                // its floating top tabs in the content guide's reserved top band.
                let tabMidY = !tabBar.isHidden && tabFrame.height > 0 && (safeTop...safeTop + 60).contains(tabFrame.midY)
                    ? tabFrame.midY
                    : guideTop > safeTop + 20 ? (safeTop + guideTop) / 2 : safeTop + 28
                let barCenterY = parent.convert(candidate.center, to: window).y
                lift = max(0, barCenterY - tabMidY)
                if lift > 0 {
                    bar = candidate
                    let tabBandBottom = guideTop > safeTop + 20
                        ? guideTop
                        : (!tabBar.isHidden && tabFrame.height > 0 && (safeTop...safeTop + 60).contains(tabFrame.midY)
                            ? tabFrame.maxY
                            : safeTop + 56)
                    let barLayoutBottom = barCenterY + candidate.bounds.height / 2
                    reclaim = max(0, barLayoutBottom - tabBandBottom)
                    if reclaim > 0 {
                        reclaimedTopVC = navigationController(for: candidate, in: host)?.topViewController
                    }
                }
            }
            let target = (bar: bar, lift: lift, previous: liftedLibraryBar)
            let top = nav?.topViewController
            let pageChanged = nav != nil && nav === toolbarNavigation && top !== toolbarTopController
            toolbarNavigation = nav
            toolbarTopController = top
            if let nav, let coordinator = nav.transitionCoordinator,
               ObjectIdentifier(coordinator as AnyObject) != settlingToolbarTransition {
                let transition = ObjectIdentifier(coordinator as AnyObject)
                if followedToolbarTransition != transition {
                    followedToolbarTransition = transition
                    let queued = coordinator.animate(alongsideTransition: { [weak self] _ in
                        self?.liftLibraryBar(target.bar, by: target.lift, replacing: target.previous)
                    }, completion: { [weak self, weak nav, weak controller] _ in
                        guard let self, followedToolbarTransition == transition else { return }
                        followedToolbarTransition = nil
                        // Settle where the stack ended, also after a cancelled swipe back,
                        // whose model values are still those of the page it left for.
                        toolbarTopController = nav?.topViewController
                        settlingToolbarTransition = transition
                        if let controller { updateLibraryToolbar(in: controller) }
                        settlingToolbarTransition = nil
                    })
                    if !queued {
                        followedToolbarTransition = nil
                        liftLibraryBar(target.bar, by: target.lift, replacing: target.previous)
                    }
                }
            } else if pageChanged {
                // The stack changed pages without a transition to follow, as
                // when it pushes or pops without animation.
                UIView.animate(
                    withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
                ) { [weak self] in
                    self?.liftLibraryBar(target.bar, by: target.lift, replacing: target.previous)
                }
            } else {
                liftLibraryBar(target.bar, by: target.lift, replacing: target.previous)
            }
            liftedLibraryBar = bar
            reclaimLibraryToolbarSpace(for: reclaimedTopVC, reclaim: reclaim, isTopBar: isTopBar)
        }

        private func liftLibraryBar(_ bar: UINavigationBar?, by lift: CGFloat, replacing previous: UINavigationBar?) {
            if let previous, previous !== bar,
               !transformedChromeViews.contains(where: { $0.view === previous }) {
                previous.transform = .identity
            }
            if let bar {
                let transform = CGAffineTransform(translationX: 0, y: -lift)
                if bar.transform != transform { bar.transform = transform }
            }
        }

        /// Whether the router changed `page`'s path and its stack has yet to
        /// push or pop the pages.
        private func stackLags(_ nav: UINavigationController, behind page: AppTab) -> Bool {
            nav.transitionCoordinator == nil && nav.viewControllers.count != router.path(for: page).count + 1
        }

        /// Waits a few frames for the push or pop the router asked for, then
        /// places the Library toolbar along with it, or on its own if none starts.
        private func waitForLibraryToolbarTransition(
            of page: AppTab, in nav: UINavigationController, controller: UITabBarController
        ) {
            guard pendingLibraryToolbarTask == nil else { return }
            pendingLibraryToolbarTask = Task { @MainActor [weak self, weak nav, weak controller] in
                for attempt in 0..<20 {
                    if attempt > 0 { try? await Task.sleep(for: .milliseconds(16)) }
                    guard !Task.isCancelled, let self else { return }
                    guard let nav, stackLags(nav, behind: page) else { break }
                }
                guard !Task.isCancelled, let self, let controller else { return }
                pendingLibraryToolbarTask = nil
                updateLibraryToolbar(in: controller, waitsForStack: false)
            }
        }

        private func navigationController(for bar: UINavigationBar, in controller: UIViewController) -> UINavigationController? {
            if let nav = controller as? UINavigationController, nav.navigationBar === bar {
                return nav
            }
            return controller.children.lazy.compactMap { self.navigationController(for: bar, in: $0) }.first
        }

        private func reclaimLibraryToolbarSpace(
            for target: UIViewController?, reclaim: CGFloat, isTopBar: Bool
        ) {
            if let target, reclaim > 0 {
                let targetInset = -reclaim
                if abs(target.additionalSafeAreaInsets.top - targetInset) > 0.25 {
                    target.additionalSafeAreaInsets.top = targetInset
                }
                if !liftedContentControllers.contains(where: { $0.controller === target }) {
                    liftedContentControllers.append(WeakControllerBox(controller: target))
                }
            }
            liftedContentControllers.removeAll { box in
                guard let vc = box.controller else { return true }
                if vc === target, reclaim > 0 { return false }
                let shouldReset = !isTopBar
                    || vc.navigationController == nil
                    || (vc.viewIfLoaded?.window != nil && vc.navigationController?.topViewController === vc)
                guard shouldReset else { return false }
                if abs(vc.additionalSafeAreaInsets.top) > 0.25 {
                    vc.additionalSafeAreaInsets.top = 0
                }
                return true
            }
        }

        /// Whether the page at `index` of `page`'s stack, 0 being the tab's own
        /// root, is a Library list. The index, not the path's last route, names
        /// the page: the path changes before a push or pop, and after a swipe back.
        private func isLibraryList(in page: AppTab, at index: Int) -> Bool {
            guard index > 0 else { return LibraryCategory(page) != nil }
            let path = router.path(for: page)
            guard index <= path.count else { return false }
            switch path[index - 1] {
            case .albums, .songs, .artists, .playlists, .genres, .radios, .downloads: return true
            case .album, .artist, .playlist: return false
            }
        }

        private func updateSidebarTitleBand(in controller: UITabBarController) {
            guard !controller.sidebar.isHidden,
                  let page = (controller.selectedTab?.userInfo as? AppTab) ?? currentPageHost,
                  let host = hosts[page]?.content,
                  let window = controller.view.window,
                  let bar = navigationBar(in: host.viewIfLoaded) else { return }
            let frame = bar.convert(bar.bounds, to: window)
            let safeTop = window.safeAreaLayoutGuide.layoutFrame.minY
            guard frame.height > 0 else { return }
            let minY = frame.minY > safeTop + 20 ? safeTop : frame.minY
            let band = minY...(minY + frame.height)
            guard sidebarTitleBand != band else { return }
            sidebarTitleBand = band
            Task { @MainActor [weak self] in
                guard let self, sidebarTitleBand == band else { return }
                configuration.padChrome.sidebarTitleBand = band
            }
        }

        private func scheduleSynchronize(in controller: UITabBarController, animatedHomeChrome: Bool = false) {
            pendingSyncTask?.cancel()
            pendingSyncTask = Task { @MainActor [weak self, weak controller] in
                guard let self, let controller, !Task.isCancelled else { return }
                self.pendingSyncTask = nil
                self.synchronizeFromUIKit(in: controller, animatedHomeChrome: animatedHomeChrome)
            }
        }

        private func synchronizeFromUIKit(in controller: UITabBarController, animatedHomeChrome: Bool) {
            guard !isSynchronizing else { return }
            isSynchronizing = true
            defer { isSynchronizing = false }
            let compact = isCompact(in: controller)
            if !compact, isSidebarShown(in: controller), router.selectedTab == .library, router.currentPath.isEmpty,
               let category = libraryLayout.sidebarTab(preferring: router.lastLibraryTab) {
                router.select(category, resetPaths: true)
            }
            let selection = router.selectedTab
            updateAccessory(in: controller)
            updateHomeChrome(in: controller, animated: animatedHomeChrome)
            synchronizeSelection(in: controller, from: selection, currentPageTitle: currentPageTitle(for: selection))
            publishSidebarState(in: controller)
            updateLibraryToolbar(in: controller)
            // MainTabView transfers the path when entering compact width.
            if !compact { publishSelection(from: selection, in: controller) }
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
            animator: any UITabBarController.Sidebar.Animating
        ) {
            (tabBarController as? AdaptivePadTabBarController)?.trackContentColumn(with: animator) { [weak self, weak tabBarController] in
                guard let self else { return }
                self.configuration.padChrome.sidebarLayoutRevision &+= 1
                if let tabBarController,
                   let page = (tabBarController.selectedTab?.userInfo as? AppTab) ?? self.currentPageHost,
                   let host = self.hosts[page]?.content {
                    self.observeNavigationBar(in: host, controller: tabBarController)
                }
            }
            guard !isSynchronizing else { return }
            if !isCompact(in: tabBarController), sidebar.isHidden {
                // Reveal top-bar tabs synchronously before UIKit lays out the
                // collapsing floating tab bar, avoiding mid-transition clipping.
                isSynchronizing = true
                synchronizeSelection(
                    in: tabBarController, from: router.selectedTab,
                    currentPageTitle: currentPageTitle(for: router.selectedTab)
                )
                isSynchronizing = false
            }
            updateHomeChrome(in: tabBarController, animated: true)
            scheduleSynchronize(in: tabBarController, animatedHomeChrome: true)
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            guard !isSynchronizing else { return true }
            if tab === currentPageTab { return false }
            if let page = tab.userInfo as? AppTab, router.selectedTab == page {
                router.select(page, resetPaths: !isCompact(in: tabBarController))
                if tabBarController.selectedTab === currentPageTab, currentPageHost == page {
                    // The title tab shows this tab's pages. Return the stack
                    // to the tab, which UIKit selects while the stack pops.
                    restoreCurrentPageHost()
                    return true
                }
                return false
            }
            return true
        }

        func tabBarController(
            _ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?
        ) {
            (tabBarController as? AdaptivePadTabBarController)?.scheduleContentColumnUpdate()
            guard !isSynchronizing, let page = selectedTab.userInfo as? AppTab else { return }
            if currentPageHost != nil, selectedTab !== currentPageTab { restoreCurrentPageHost() }
            // UIKit can update its traits before SwiftUI transfers the sidebar stack.
            guard !isCompact(in: tabBarController) || !router.selectedTab.isSidebarOnly else { return }
            if previousTab === currentPageTab, page == router.selectedTab { return }
            router.select(page, resetPaths: !isCompact(in: tabBarController))
        }

        func tabBarControllerWillBeginEditing(_ tabBarController: UITabBarController) {
            isEditingSidebar = true
            deferredCategories = []
            // Edit the saved layout, not a top bar projection's suppression.
            for category in LibraryCategory.allCases {
                guard let tab = tabs[category.tab] else { continue }
                let hidden = libraryLayout.isHidden(category)
                if tab.isHidden != hidden { tab.isHidden = hidden }
            }
        }

        func tabBarControllerDidEndEditing(_ tabBarController: UITabBarController) {
            isEditingSidebar = false
            saveLibraryLayout(includingVisibility: true)
            // A category the user hid can't stay selected.
            scheduleSynchronize(in: tabBarController)
        }

        func tabBarController(_ tabBarController: UITabBarController, visibilityDidChangeFor tabs: [UITab]) {
            saveLibraryLayout(includingVisibility: true)
            scheduleSynchronize(in: tabBarController)
        }

        func tabBarController(_ tabBarController: UITabBarController, displayOrderDidChangeFor group: UITabGroup) {
            guard group === libraryGroup else { return }
            saveLibraryLayout(includingVisibility: false)
        }

        func tabBarController(
            _ tabBarController: UITabBarController, displayedViewControllersFor tab: UITab,
            proposedViewControllers: [UIViewController]
        ) -> [UIViewController] {
            // Section headers supply no page. Each child owns its own SwiftUI stack.
            if tab === libraryGroup || tab === playlistsGroup { return [] }
            return proposedViewControllers
        }

        private func playlist(for tab: UITab) -> Playlist? {
            guard case let .playlist(id)? = tab.userInfo as? AppTab else { return nil }
            return configuration.playlists.first { $0.id == id }
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebar: UITabBarController.Sidebar,
            itemFor request: UITabSidebarItem.Request
        ) -> UITabSidebarItem {
            let item = UITabSidebarItem(request: request)
            configurePlaylistCover(for: item)
            return item
        }

        func tabBarController(
            _ tabBarController: UITabBarController, sidebar: UITabBarController.Sidebar,
            update item: UITabSidebarItem
        ) {
            configurePlaylistCover(for: item)
        }

        private func configurePlaylistCover(for item: UITabSidebarItem) {
            guard case .tab(let tab) = item.content, let playlist = playlist(for: tab) else { return }
            var content = item.defaultContentConfiguration()
            let size = CGSize(width: Layout.sidebarArtworkSize, height: Layout.sidebarArtworkSize)
            content.imageProperties.reservedLayoutSize = size
            content.imageProperties.maximumSize = size
            if playlist.isFavorites {
                content.image = PlaylistArtwork.favoritesSidebarImage
                content.imageProperties.cornerRadius = Layout.artworkRadius(side: Layout.sidebarArtworkSize)
            } else if let id = playlist.coverArt {
                let artwork = configuration.app.artwork
                if let image = artwork.cachedImage(for: id, size: .small) {
                    content.image = image.withRenderingMode(.alwaysOriginal)
                    content.imageProperties.cornerRadius = Layout.artworkRadius(side: Layout.sidebarArtworkSize)
                } else {
                    loadPlaylistCover(id, artwork: artwork)
                }
            }
            item.contentConfiguration = content
        }

        private func loadPlaylistCover(_ id: String, artwork: ArtworkProvider) {
            guard loadingPlaylistCovers.insert(id).inserted else { return }
            Task { [weak self] in
                let image = await artwork.image(for: id, size: .small)
                guard let self else { return }
                loadingPlaylistCovers.remove(id)
                guard image != nil, let sidebar = controller?.sidebar else { return }
                for playlist in configuration.playlists where playlist.coverArt == id {
                    if let tab = tabs[.playlist(id: playlist.id)] {
                        sidebar.reconfigureItem(for: tab)
                    }
                }
            }
        }

        private func refreshChangedPlaylistCovers(in sidebar: UITabBarController.Sidebar, previous: [Playlist]) {
            let playlists = configuration.playlists
            guard previous != playlists else { return }
            let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for playlist in playlists {
                guard let old = previousByID[playlist.id], old.coverArt != playlist.coverArt,
                      let tab = tabs[.playlist(id: playlist.id)] else { continue }
                sidebar.reconfigureItem(for: tab)
            }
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
            var playback: [UIAction] = [
                UIAction(title: t("options.play"), image: UIImage(systemName: "play")) { _ in
                    Task { await app.player.playPlaylist(id: playlist.id) }
                },
                UIAction(title: t("shortcuts.playback.shuffle"), image: UIImage(systemName: "shuffle")) { _ in
                    Task { await app.player.playPlaylist(id: playlist.id, shuffle: true) }
                },
                UIAction(title: t("options.playNext"), image: UIImage(systemName: QueueSymbol.playNext)) { _ in
                    Task { await playlist.enqueueSongs(position: .next, app: app) }
                }
            ]
            if !app.player.queue.userQueue.isEmpty {
                playback.append(
                    UIAction(title: t("options.addLast"), image: UIImage(systemName: QueueSymbol.playLast)) { _ in
                        Task { await playlist.enqueueSongs(position: .last, app: app) }
                    }
                )
            }
            var sections = [UIMenu(options: .displayInline, children: playback)]
            if playlist.isEditable(by: app.session.account?.username) {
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
                  playlist.isEditable(by: configuration.app.session.account?.username) else { return nil }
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
                .environment(windowState)
        }
    }
}

/// The sidebar positions this view at its bottom edge, including any overlap with the window's safe area.
@available(iOS 26, *)
private final class SidebarAccountBottomBar: UIView {
    private let content: UIView
    private let edgeInteraction = UIScrollEdgeElementContainerInteraction()
    /// Called when a presentation starts or stops dimming the sidebar.
    var onTintAdjustmentChange: (() -> Void)?

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)

        edgeInteraction.edge = .bottom
        addInteraction(edgeInteraction)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        onTintAdjustmentChange?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        // UIKit doesn't expose the sidebar's collection view. Search only inside its glass container.
        var container = superview
        while let view = container, !(view is UIVisualEffectView) {
            container = view.superview
        }
        let list = container.flatMap { sidebarList(in: $0) }
        guard list !== edgeInteraction.scrollView else { return }
        list?.bottomEdgeEffect.style = .soft
        list?.bottomEdgeEffect.isHidden = false
        edgeInteraction.scrollView = list
    }

    private func sidebarList(in view: UIView) -> UICollectionView? {
        if view === self { return nil }
        if let list = view as? UICollectionView { return list }
        return view.subviews.lazy.compactMap { self.sidebarList(in: $0) }.first
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        invalidateIntrinsicContentSize()
        superview?.setNeedsLayout()
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize,
        withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
        verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
        var size = content.systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: horizontalFittingPriority,
            verticalFittingPriority: verticalFittingPriority
        )
        // UIKit reserves this full height in the sidebar's scroll insets.
        size.height += safeAreaInsets.bottom
        return size
    }
}

@available(iOS 26, *)
private final class ContentColumnMarkerView: UIView {
    var onLayoutChange: (() -> Void)?
    private var lastFrame: CGRect?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard frame != lastFrame else { return }
        lastFrame = frame
        onLayoutChange?()
    }
}

@available(iOS 26, *)
private final class TabHostContainerController: UIViewController {
    var onLayoutChange: (() -> Void)?
    private var lastBounds: CGRect?

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        onLayoutChange?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds != lastBounds else { return }
        lastBounds = view.bounds
        onLayoutChange?()
    }
}

@available(iOS 26, *)
private final class AdaptivePadTabBarController: UITabBarController {
    var onHorizontalSizeClassChange: ((UITabBarController) -> Void)?
    var onContentColumnChange: ((UITabBarController, CGRect?) -> Void)?
    var onContentColumnTransitionComplete: ((UITabBarController) -> Void)?

    private let contentColumnMarker = ContentColumnMarkerView()
    private var contentColumnLink: UIUpdateLink?
    private var sidebarTransition = 0
    private var isTransitioningSize = false
    private var pendingContentColumnTask: Task<Void, Never>?
    private var hasAppliedContentColumn = false
    private var sceneObservers: [NSObjectProtocol] = []
    private var pageScrollPosition: PageScrollPosition?
    private var pageScrollOffsetObservation: NSKeyValueObservation?
    private var isRestoringPageScroll = false

    private struct PageScrollPosition {
        weak var scrollView: UIScrollView?
        let offset: CGFloat
        let viewportTop: CGFloat
    }

    init() {
        super.init(nibName: nil, bundle: nil)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: AdaptivePadTabBarController, _) in
            controller.onHorizontalSizeClassChange?(controller)
        }
        for name in [UIScene.willDeactivateNotification, UIScene.willEnterForegroundNotification,
                     UIScene.didActivateNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let window = self.viewIfLoaded?.window,
                          let scene = window.windowScene, notification.object as? UIScene === scene else { return }
                    self.sceneChanged(name, in: window)
                }
            }
            sceneObservers.append(observer)
        }
    }

    deinit {
        sceneObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        contentColumnMarker.isUserInteractionEnabled = false
        contentColumnMarker.translatesAutoresizingMaskIntoConstraints = false
        contentColumnMarker.onLayoutChange = { [weak self] in
            self?.scheduleContentColumnUpdate()
        }
        view.addSubview(contentColumnMarker)
        NSLayoutConstraint.activate([
            contentColumnMarker.leftAnchor.constraint(equalTo: contentLayoutGuide.leftAnchor),
            contentColumnMarker.rightAnchor.constraint(equalTo: contentLayoutGuide.rightAnchor),
            contentColumnMarker.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            contentColumnMarker.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateContentColumn()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateContentColumn()
        scheduleContentColumnUpdate()
    }

    override func viewWillTransition(
        to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        isTransitioningSize = true
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.updateContentColumn()
        }, completion: { [weak self] _ in
            guard let self else { return }
            self.isTransitioningSize = false
            if self.contentColumnLink != nil {
                self.sidebarTransition &+= 1
                self.contentColumnLink?.isEnabled = false
                self.contentColumnLink = nil
            }
            self.updateContentColumn()
            self.scheduleContentColumnUpdate()
            self.onContentColumnTransitionComplete?(self)
        })
    }

    func scheduleContentColumnUpdate() {
        guard pendingContentColumnTask == nil else { return }
        pendingContentColumnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.pendingContentColumnTask = nil
            self.updateContentColumn()
        }
    }

    private func sceneChanged(_ name: Notification.Name, in window: UIWindow) {
        switch name {
        case UIScene.willDeactivateNotification:
            pageScrollOffsetObservation = nil
            pageScrollPosition = nil
            guard let page = selectedViewController?.viewIfLoaded,
                  let scroll = verticalPageScroll(in: page) else { return }
            pageScrollPosition = PageScrollPosition(
                scrollView: scroll, offset: scroll.contentOffset.y, viewportTop: scroll.convert(scroll.bounds, to: window).minY
            )
            // The switcher can capture the page during background layout.
            // Correct UIKit's inset adjustment as it happens, before that capture.
            pageScrollOffsetObservation = scroll.observe(\.contentOffset) { [weak self, weak window] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.restorePageScroll(in: window)
                }
            }
        case UIScene.willEnterForegroundNotification:
            restorePageScroll(in: window)
        case UIScene.didActivateNotification:
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.viewIfLoaded?.window === window,
                      window.windowScene?.activationState == .foregroundActive else { return }
                self.updateContentColumn()
                if self.pageScrollPosition != nil {
                    self.pageScrollOffsetObservation = nil
                    self.view.layoutIfNeeded()
                    self.restorePageScroll(in: window)
                    self.pageScrollPosition = nil
                }
            }
        default:
            break
        }
    }

    private func verticalPageScroll(in view: UIView) -> UIScrollView? {
        guard view.window != nil, !view.isHidden, view.alpha > 0 else { return nil }
        if let scroll = view as? UIScrollView {
            let insets = scroll.adjustedContentInset
            let height = scroll.contentSize.height + insets.top + insets.bottom
            return scroll.isScrollEnabled && scroll.isUserInteractionEnabled && height > scroll.bounds.height ? scroll : nil
        }
        // Traverse the selected tab from front to back. Don't descend into
        // scroll views, so horizontal shelves can't replace the page scroll.
        return view.subviews.reversed().lazy.compactMap { self.verticalPageScroll(in: $0) }.first
    }

    private func restorePageScroll(in window: UIWindow) {
        guard !isRestoringPageScroll, let position = pageScrollPosition, let scroll = position.scrollView,
              scroll.window === window, let page = selectedViewController?.viewIfLoaded,
              verticalPageScroll(in: page) === scroll, !scroll.isTracking, !scroll.isDragging else { return }
        // UIKit compensates for temporary safe-area changes on backgrounding.
        // Keep the same content point in the window when the scene returns.
        let viewportTop = scroll.convert(scroll.bounds, to: window).minY
        let insets = scroll.adjustedContentInset
        let minimum = -insets.top
        let maximum = max(minimum, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
        let offset = min(maximum, max(minimum, position.offset + viewportTop - position.viewportTop))
        guard abs(scroll.contentOffset.y - offset) > 0.25 else { return }
        isRestoringPageScroll = true
        defer { isRestoringPageScroll = false }
        UIView.performWithoutAnimation {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
        }
    }

    func trackContentColumn(with animator: any Sidebar.Animating, completion: @escaping () -> Void) {
        sidebarTransition &+= 1
        let transition = sidebarTransition
        if contentColumnLink == nil, !UIAccessibility.isReduceMotionEnabled {
            let updateLink = UIUpdateLink(view: contentColumnMarker) { [weak self] _, _ in
                self?.updateContentColumn()
            }
            updateLink.isEnabled = true
            contentColumnLink = updateLink
        }
        animator.addCompletion { [weak self] in
            guard let self, sidebarTransition == transition else { return }
            contentColumnLink?.isEnabled = false
            contentColumnLink = nil
            updateContentColumn()
            scheduleContentColumnUpdate()
            // A floating sidebar may leave the slot's own geometry unchanged.
            Task { @MainActor in completion() }
        }
    }

    private func updateContentColumn() {
        guard let window = view.window else { return }
        if hasAppliedContentColumn, window.windowScene?.activationState != .foregroundActive {
            return
        }
        hasAppliedContentColumn = true
        guard traitCollection.horizontalSizeClass == .regular else {
            onContentColumnChange?(self, nil)
            return
        }
        // A view pinned to the guide exposes its onscreen frame while UIKit animates.
        let guideFrame = (contentColumnLink != nil && !isTransitioningSize)
            ? contentColumnMarker.layer.presentation()?.frame ?? contentColumnMarker.frame
            : sidebar.isHidden ? nil : contentLayoutGuide.layoutFrame
        if let guideFrame, guideFrame.isEmpty { return }
        onContentColumnChange?(self, padContentColumn(in: window, guideFrame: guideFrame))
    }
}

@available(iOS 26, *)
extension UITabBarController {
    var padSidebarFloatsOverContent: Bool { view.bounds.height > view.bounds.width }

    func padContentColumn(in window: UIWindow, guideFrame: CGRect?) -> CGRect {
        let viewport = view.convert(view.bounds, to: window)
        let fullColumn = viewport.intersection(window.safeAreaLayoutGuide.layoutFrame)
        // UIKit's guide excludes the sidebar's footprint even when it floats.
        guard !padSidebarFloatsOverContent, let guideFrame else { return fullColumn }
        let column = view.convert(guideFrame, to: window).intersection(fullColumn)
        return column.isEmpty ? fullColumn : column
    }
}

/// Hears of the pops a navigation stack starts, before and as they begin.
/// SwiftUI tells the router of a pop the stack makes itself, as with its
/// Back button or the swipe back, only once the pop is done.
@MainActor
private protocol NavigationPopObserving: AnyObject {
    /// The stack is about to go back to its page at `index`, 0 being the root.
    func navigationController(_ navigationController: UINavigationController, willPopTo index: Int)
    /// The stack started a pop, with a transition coordinator if it animates.
    func navigationControllerDidStartPop(_ navigationController: UINavigationController)
}

@MainActor
private enum NavigationPops {
    static weak var observer: (any NavigationPopObserving)?
    private static var isInstalled = false

    static func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        exchange(
            #selector(UINavigationController.popViewController(animated:)),
            #selector(UINavigationController.aonsoku_popViewController(animated:))
        )
        exchange(
            #selector(UINavigationController.popToViewController(_:animated:)),
            #selector(UINavigationController.aonsoku_popToViewController(_:animated:))
        )
    }

    private static func exchange(_ original: Selector, _ replacement: Selector) {
        let type: AnyClass = UINavigationController.self
        guard let originalMethod = class_getInstanceMethod(type, original),
              let replacementMethod = class_getInstanceMethod(type, replacement)
        else { return }
        if class_addMethod(
            type, original, method_getImplementation(replacementMethod), method_getTypeEncoding(replacementMethod)
        ) {
            class_replaceMethod(
                type, replacement, method_getImplementation(originalMethod), method_getTypeEncoding(originalMethod)
            )
        } else {
            method_exchangeImplementations(originalMethod, replacementMethod)
        }
    }
}

extension UINavigationController {
    /// Exchanged with `popViewController(animated:)`, so calling it runs the
    /// original. The Back button, keys and the swipe back pop this way.
    @objc fileprivate dynamic func aonsoku_popViewController(animated: Bool) -> UIViewController? {
        let observer = NavigationPops.observer
        if viewControllers.count > 1 {
            observer?.navigationController(self, willPopTo: viewControllers.count - 2)
        }
        let popped = aonsoku_popViewController(animated: animated)
        observer?.navigationControllerDidStartPop(self)
        return popped
    }

    /// Exchanged with `popToViewController(_:animated:)`, which the Back
    /// button's menu uses.
    @objc fileprivate dynamic func aonsoku_popToViewController(
        _ viewController: UIViewController, animated: Bool
    ) -> [UIViewController]? {
        let observer = NavigationPops.observer
        if let index = viewControllers.firstIndex(where: { $0 === viewController }),
           index < viewControllers.count - 1 {
            observer?.navigationController(self, willPopTo: index)
        }
        let popped = aonsoku_popToViewController(viewController, animated: animated)
        observer?.navigationControllerDidStartPop(self)
        return popped
    }
}

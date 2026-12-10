import AonsokuKit
import UIKit

/// The shell before iOS 26 on an iPad in a regular window: a split view
/// whose sidebar selects the tab and whose detail shows that tab's stack,
/// with the iPad bar floating over it. In portrait the sidebar floats over
/// the page.
final class LegacySplitShell: NSObject, LegacyShell, UISplitViewControllerDelegate, RouteStackShell {
    var controller: UIViewController { split }
    var onNeedsUpdate: (() -> Void)?

    private let environment: ShellEnvironment
    private let split = LegacySplitViewController(style: .doubleColumn)
    private let sidebar: LegacySidebarController
    private var stacks: [AppTab: RouteStackController] = [:]
    private var configuration: LegacyShellConfiguration?
    private var toggleObserver: NSObjectProtocol?

    private var router: Router { environment.router }
    private var padChrome: PadNavigationChromeState { environment.padChrome }

    init(environment: ShellEnvironment) {
        self.environment = environment
        sidebar = LegacySidebarController(environment: environment)
        super.init()
        sidebar.onSelect = { [weak self] tab in self?.select(tab) }
        let sidebarNavigation = UINavigationController(rootViewController: sidebar)
        sidebarNavigation.navigationBar.prefersLargeTitles = true
        split.setViewController(sidebarNavigation, for: .primary)
        split.preferredDisplayMode = .automatic
        split.preferredSplitBehavior = .automatic
        split.delegate = self
        split.view.backgroundColor = .theme(.page)
        toggleObserver = NotificationCenter.default.addObserver(
            forName: .togglePadSidebar, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.toggleSidebar() }
        }
        // The sidebar shows from the start in a wide enough window.
        split.onLayout = { [weak self] split in
            self?.publishSidebar(shown: split.displayMode != .secondaryOnly)
        }
    }

    deinit {
        if let toggleObserver { NotificationCenter.default.removeObserver(toggleObserver) }
    }

    func update(from configuration: LegacyShellConfiguration) {
        self.configuration = configuration
        sidebar.update(from: configuration)
        let selected = stack(for: configuration.selectedTab)
        if split.viewController(for: .secondary) !== selected {
            // A tab shows from its root page, as the router reset its path.
            // The split view puts its sidebar button in the stack's bar.
            selected.follow(router.path(for: selected.appTab), animated: false)
            split.setViewController(selected, for: .secondary)
        }
        for stack in stacks.values {
            stack.follow(router.path(for: stack.appTab), animated: true)
            stack.setStatusBarBlurHidden(false)
            stack.updatePlayerSlot(
                .padBar, isActive: stack === selected, isSidebarShown: padChrome.isSidebarShown,
                sidebarLayoutRevision: configuration.sidebarLayoutRevision,
                hasBottomInset: configuration.hasBottomInset
            )
        }
    }

    private func stack(for tab: AppTab) -> RouteStackController {
        if let stack = stacks[tab] { return stack }
        let stack = RouteStackController(tab: tab, environment: environment)
        stack.shell = self
        stack.follow(router.path(for: tab), animated: false)
        stacks[tab] = stack
        return stack
    }

    private func select(_ tab: AppTab) {
        router.select(tab, resetPaths: true)
        // A sidebar floating over the page steps aside for it.
        if split.displayMode == .oneOverSecondary { split.hide(.primary) }
    }

    private func toggleSidebar() {
        if padChrome.isSidebarShown {
            split.hide(.primary)
        } else {
            split.show(.primary)
        }
    }

    private func publishSidebar(shown: Bool) {
        if padChrome.isSidebarShown != shown { padChrome.isSidebarShown = shown }
        if router.isSidebarShown != shown { router.isSidebarShown = shown }
    }

    // MARK: UISplitViewControllerDelegate

    func splitViewController(
        _ svc: UISplitViewController, willChangeTo displayMode: UISplitViewController.DisplayMode
    ) {
        publishSidebar(shown: displayMode != .secondaryOnly)
        // The iPad bar measures its column again once the sidebar settles.
        let padChrome = padChrome
        if let coordinator = svc.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in padChrome.sidebarLayoutRevision &+= 1 }
        } else {
            DispatchQueue.main.async { padChrome.sidebarLayoutRevision &+= 1 }
        }
    }

    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        // A compact window gets the tab shell; until then it shows the page.
        .secondary
    }

    // MARK: RouteStackShell

    func stack(_ stack: RouteStackController, shouldTakeOverPopTo index: Int) -> Bool { false }

    func stackDidStartPop(_ stack: RouteStackController) {}

    func stackDidSettle(_ stack: RouteStackController) {
        DispatchQueue.main.async { [weak self] in self?.onNeedsUpdate?() }
    }
}

/// Reports its layout, which shows whether the sidebar is up.
private final class LegacySplitViewController: UISplitViewController {
    var onLayout: ((UISplitViewController) -> Void)?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?(self)
    }
}

// MARK: - Sidebar

/// The split view's sidebar: Search, Home and Discovery, the Library
/// categories and the playlists, with the account at the bottom. Edit
/// arranges the Library categories and hides them, like the UIKit sidebar on
/// iOS 26.
private final class LegacySidebarController: UIViewController, UICollectionViewDelegate {
    var onSelect: ((AppTab) -> Void)?

    nonisolated private enum Section: Hashable {
        case main
        case library
        case playlists
    }

    nonisolated private enum Destination: Hashable {
        case search
        case home
        case discovery
    }

    nonisolated private enum Item: Hashable {
        case destination(Destination)
        case category(LibraryCategory)
        case playlist(String)
    }

    private let environment: ShellEnvironment
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private let accountBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private var accountHost: UIViewController?
    private var configuration: LegacyShellConfiguration?
    private var playlists: [String: Playlist] = [:]
    private var loadingCovers: Set<String> = []

    private var context: AppContext { environment.context }
    private var content: ContentSettings { configuration?.libraryLayout ?? ContentSettings() }

    init(environment: ShellEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "Aonsoku"
        navigationItem.rightBarButtonItem = editButtonItem
        view.backgroundColor = .theme(.page)

        var list = UICollectionLayoutListConfiguration(appearance: .sidebar)
        list.backgroundColor = .theme(.page)
        list.headerMode = .supplementary
        let layout = UICollectionViewCompositionalLayout { section, environment in
            var configuration = list
            configuration.headerMode = section == 0 ? .none : .supplementary
            return NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .theme(.page)
        collectionView.delegate = self
        // Rows aren't selected while editing; a tap shows or hides a category.
        collectionView.allowsSelectionDuringEditing = true
        view.addSubview(collectionView)
        configureDataSource()

        let host = environment.makeHost(SidebarAccountBar())
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        accountBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(accountBar)
        addChild(host)
        accountBar.contentView.addSubview(host.view)
        host.didMove(toParent: self)
        accountHost = host
        NSLayoutConstraint.activate([
            accountBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            accountBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            accountBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.topAnchor.constraint(equalTo: accountBar.contentView.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: accountBar.contentView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: accountBar.contentView.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        if let configuration { apply(configuration, animated: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = accountHost?.view.frame.height ?? 0
        if collectionView.contentInset.bottom != inset {
            collectionView.contentInset.bottom = inset
            collectionView.verticalScrollIndicatorInsets.bottom = inset
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isEditing { setEditing(false, animated: false) }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        guard isViewLoaded else { return }
        collectionView.isEditing = editing
        if let configuration { apply(configuration, animated: animated) }
        if !editing { leaveHiddenCategory() }
    }

    func update(from configuration: LegacyShellConfiguration) {
        let previous = self.configuration
        self.configuration = configuration
        playlists = Dictionary(configuration.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard isViewLoaded else { return }
        if let previous, previous.language != configuration.language {
            // Titles and headers change with the language.
            apply(configuration, animated: false, reloading: true)
        }
        apply(configuration, animated: previous != nil)
        if !isEditing { leaveHiddenCategory() }
    }

    /// The selected page is a category the user hid. It changes once
    /// editing ends, not while the user is still choosing.
    private func leaveHiddenCategory() {
        guard let configuration, let category = LibraryCategory(configuration.selectedTab),
              content.isHidden(category) else { return }
        let router = context.router
        router.select(content.sidebarTab(preferring: router.lastLibraryTab) ?? .library, resetPaths: true)
    }

    // MARK: Data

    private func configureDataSource() {
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            self?.configure(cell, for: item)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] view, _, indexPath in
            self?.configureHeader(view, at: indexPath)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, indexPath, item in
            view.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: item)
        }
        dataSource.supplementaryViewProvider = { view, _, indexPath in
            view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
        dataSource.reorderingHandlers.canReorderItem = { [weak self] item in
            guard let self, isEditing, case .category = item else { return false }
            return true
        }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let order = transaction.finalSnapshot.itemIdentifiers(inSection: .library).compactMap { item in
                if case let .category(category) = item { return category }
                return nil
            }
            context.settings.update { $0.content.setLibraryOrder(order) }
        }
    }

    private func apply(_ configuration: LegacyShellConfiguration, animated: Bool, reloading: Bool = false) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.main, .library, .playlists])
        var main: [Item] = [.destination(.search), .destination(.home)]
        if configuration.showsDiscovery { main.append(.destination(.discovery)) }
        snapshot.appendItems(main, toSection: .main)
        let categories = isEditing ? content.libraryCategories : content.visibleLibraryCategories
        snapshot.appendItems(categories.map(Item.category), toSection: .library)
        snapshot.appendItems(configuration.playlists.map { .playlist($0.id) }, toSection: .playlists)
        if reloading {
            dataSource.applySnapshotUsingReloadData(snapshot)
        } else {
            // Covers, names and checkmarks change without the items changing.
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)
        }
        updateSelection()
    }

    private func updateSelection() {
        guard let configuration else { return }
        let selected: Item? = switch configuration.selectedTab {
        case let .playlist(id): .playlist(id)
        case .home: .destination(.home)
        case .search: .destination(.search)
        case .discovery: .destination(.discovery)
        default: LibraryCategory(configuration.selectedTab).map(Item.category)
        }
        let indexPath = isEditing ? nil : selected.flatMap { dataSource.indexPath(for: $0) }
        if collectionView.indexPathsForSelectedItems?.first != indexPath {
            collectionView.indexPathsForSelectedItems?.forEach { collectionView.deselectItem(at: $0, animated: false) }
            if let indexPath { collectionView.selectItem(at: indexPath, animated: false, scrollPosition: []) }
        }
    }

    private func configure(_ cell: UICollectionViewListCell, for item: Item) {
        let t = context.t
        var content = cell.defaultContentConfiguration()
        var accessories: [UICellAccessory] = []
        switch item {
        case let .destination(destination):
            switch destination {
            case .search:
                content.text = t("sidebar.miniSearch")
                content.image = UIImage(systemName: "magnifyingglass")
            case .home:
                content.text = t("sidebar.home")
                content.image = UIImage(systemName: "house.fill")
            case .discovery:
                content.text = t("companion.title")
                content.image = UIImage(systemName: CompanionSymbols.discovery)
            }
        case let .category(category):
            content.text = t(category.titleKey)
            content.image = UIImage(systemName: category.symbol)
            if isEditing {
                // A checkmark for the categories the sidebar shows.
                let shown = !self.content.isHidden(category)
                let check = UIImageView(image: UIImage(
                    systemName: shown ? "checkmark.circle.fill" : "circle",
                    withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)
                ))
                check.tintColor = shown ? view.tintColor : .theme(.mutedForeground)
                accessories.append(.customView(configuration: .init(
                    customView: check, placement: .leading(displayed: .always)
                )))
                accessories.append(.reorder(displayed: .whenEditing))
                cell.accessibilityTraits = shown ? [.button, .selected] : .button
            }
        case let .playlist(id):
            guard let playlist = playlists[id] else { break }
            content.text = playlist.displayName(t)
            configureCover(of: playlist, in: &content)
        }
        cell.contentConfiguration = content
        cell.accessories = accessories
    }

    private func configureCover(of playlist: Playlist, in content: inout UIListContentConfiguration) {
        let side = Layout.sidebarArtworkSize
        let size = CGSize(width: side, height: side)
        content.imageProperties.reservedLayoutSize = size
        content.imageProperties.maximumSize = size
        content.imageProperties.cornerRadius = Layout.artworkRadius(side: side)
        if playlist.isFavorites {
            content.image = PlaylistArtwork.favoritesSidebarImage
        } else if let id = playlist.coverArt {
            let artwork = context.artwork
            if let image = artwork.cachedImage(for: id, size: .small) {
                content.image = image.withRenderingMode(.alwaysOriginal)
            } else {
                content.image = UIImage(systemName: "music.note.list")
                loadCover(id, artwork: artwork)
            }
        } else {
            content.image = UIImage(systemName: "music.note.list")
        }
    }

    private func loadCover(_ id: String, artwork: ArtworkProvider) {
        guard loadingCovers.insert(id).inserted else { return }
        Task { [weak self] in
            let image = await artwork.image(for: id, size: .small)
            guard let self else { return }
            loadingCovers.remove(id)
            guard image != nil else { return }
            var snapshot = dataSource.snapshot()
            let items = playlists.values.filter { $0.coverArt == id }.map { Item.playlist($0.id) }
                .filter { snapshot.indexOfItem($0) != nil }
            guard !items.isEmpty else { return }
            snapshot.reconfigureItems(items)
            await dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func configureHeader(_ view: UICollectionViewListCell, at indexPath: IndexPath) {
        let t = context.t
        var content = UIListContentConfiguration.sidebarHeader()
        let section = dataSource.sectionIdentifier(for: indexPath.section)
        content.text = section == .playlists ? t("sidebar.playlists") : t("sidebar.library")
        view.contentConfiguration = content
        guard section == .playlists else {
            view.accessories = []
            return
        }
        let create = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "plus")) {
            [weak self] _ in self?.context.router.present(.createPlaylist(songs: []))
        })
        create.accessibilityLabel = t("options.playlist.create")
        view.accessories = [.customView(configuration: .init(
            customView: create, placement: .trailing(displayed: .always)
        ))]
    }

    // MARK: UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        if isEditing {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard case let .category(category) = item else { return }
            let hidden = !content.isHidden(category)
            context.settings.update { $0.content.setHidden(hidden, for: category) }
            return
        }
        switch item {
        case .destination(.search): onSelect?(.search)
        case .destination(.home): onSelect?(.home)
        case .destination(.discovery): onSelect?(.discovery)
        case let .category(category): onSelect?(category.tab)
        case let .playlist(id): onSelect?(.playlist(id: id))
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard isEditing else { return true }
        if case .category = dataSource.itemIdentifier(for: indexPath) { return true }
        return false
    }

    func collectionView(
        _ collectionView: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
        atCurrentIndexPath currentIndexPath: IndexPath, toProposedIndexPath proposedIndexPath: IndexPath
    ) -> IndexPath {
        // Categories move only among themselves.
        guard proposedIndexPath.section != originalIndexPath.section else { return proposedIndexPath }
        let count = collectionView.numberOfItems(inSection: originalIndexPath.section)
        let item = proposedIndexPath.section < originalIndexPath.section ? 0 : max(count - 1, 0)
        return IndexPath(item: item, section: originalIndexPath.section)
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, let indexPath = indexPaths.first,
              case let .playlist(id) = dataSource.itemIdentifier(for: indexPath),
              let playlist = playlists[id] else { return nil }
        let context = context
        // The sidebar's own column is compact; the window's width decides
        // whether the playlist's page moves its songs by dragging.
        let movesSongsInPlace = (view.window ?? view).traitCollection.horizontalSizeClass == .regular
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu.sidebarPlaylist(
                playlist, context: context, pinsAndDownloads: true, movesSongsInPlace: movesSongsInPlace
            )
        }
    }
}

import AonsokuKit
import Perception
import SwiftUI
import UIKit

@MainActor
@Perceptible
final class PadNavigationChromeState {
    static let homeScrollCollapseDistance: CGFloat = 80

    var isPadRegular: Bool = false
    var isSidebarShown: Bool = false
    var hasDockedSidebar = false
    var revealedSongQueueActions: UUID?
    var sidebarLayoutRevision = 0
    var sidebarTitleBand: ClosedRange<CGFloat>?
    var libraryToolbarLift: CGFloat = 0
    var homeScrollOffset: CGFloat = 0
    private var pageTitles: [AppRoute: String] = [:]

    var isTopBarMode: Bool { isPadRegular && !isSidebarShown }
    var hidesPageTitleBar: Bool { isPadRegular }

    func pageTitle(for route: AppRoute) -> String? {
        pageTitles[route]
    }

    func reportPageTitle(_ title: String, for route: AppRoute) {
        if pageTitles[route] != title { pageTitles[route] = title }
    }
}

struct PadPageDestination {
    let tab: AppTab
    let route: AppRoute
}

extension EnvironmentValues {
    @Entry var padPageDestination: PadPageDestination?
}

private struct PadPageTitleModifier: ViewModifier {
    let title: String?
    @Environment(\.padPageDestination) private var destination
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(Router.self) private var router: Router?
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .onAppear { report(title) }
            .appOnChange(of: title) { _, title in report(title) }
            .appOnChange(of: sizeClass) { report(title) }
    }

    private func report(_ title: String?) {
        guard UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular,
              let destination, let router, router.selectedTab == destination.tab,
              router.currentPath.last == destination.route,
              let title, !title.isEmpty else { return }
        chrome?.reportPageTitle(title, for: destination.route)
    }
}

extension AppRoute {
    func padPageTitle(_ t: Localizer, playlists: [Playlist]) -> String {
        switch self {
        case let .album(_, preview): preview?.name ?? t("album.headline")
        case let .artist(_, name): name.isEmpty ? t("artist.headline") : name
        case let .playlist(id):
            id == Playlist.favoritesID
                ? t("native.favorites.playlistTitle")
                : playlists.first { $0.id == id }?.name ?? t("playlist.headline")
        case let .albums(query): query.filter.pageTitle(t)
        case let .songs(query): query.pageTitle(t)
        case .artists: t("sidebar.artists")
        case .playlists: t("sidebar.playlists")
        case .genres: t("table.columns.genres")
        case .radios: t("sidebar.radios")
        case .downloads: t("offline.badge.downloaded")
        }
    }
}

extension View {
    func padNavigationChromeHost(_ chrome: PadNavigationChromeState) -> some View {
        modifier(PadNavigationChromeHost(chrome: chrome))
    }

    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(PadTransparentNavigationChrome(suppressesTitle: suppressesTitle))
    }

    func padListNavigationChrome(
        _ title: String, displayMode: AppTitleDisplayMode = .large
    ) -> some View {
        modifier(PadListNavigationChrome(title: title, displayMode: displayMode))
    }

    /// The page's large title, beside `trailingItems` groups of buttons. It
    /// scrolls away with the page. `keepsTitle` then leaves a small one in the
    /// middle of the bar, where the rows below fade out.
    func padSidebarPageHeading(_ title: String, trailingItems: Int = 1, keepsTitle: Bool = false) -> some View {
        modifier(PadSidebarPageHeading(title: title, trailingItems: trailingItems, keepsTitle: keepsTitle))
    }

    func padPageTitle(_ title: String?) -> some View {
        modifier(PadPageTitleModifier(title: title))
    }
}

private struct PadNavigationChromeHost: ViewModifier {
    let chrome: PadNavigationChromeState
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .environment(chrome)
            .appOnChange(of: sizeClass, initial: true) { _, sizeClass in
                guard UIDevice.current.userInterfaceIdiom == .pad else { return }
                // The UIKit tab controller publishes its own layout on iOS 26.
                if #available(iOS 26, *) { return }
                let isPadRegular = sizeClass == .regular
                chrome.isPadRegular = isPadRegular
                if !isPadRegular {
                    if chrome.isSidebarShown { chrome.isSidebarShown = false }
                    if chrome.homeScrollOffset != 0 { chrome.homeScrollOffset = 0 }
                }
            }
    }
}

private struct PadListNavigationChrome: ViewModifier {
    let title: String
    let displayMode: AppTitleDisplayMode
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            content
                .navigationTitle(title)
                .appTitleDisplayMode(isPadRegular ? .inline : displayMode)
                .toolbar(.visible, for: .navigationBar)
                .padTransparentNavigationChrome(suppressesTitle: isPadRegular)
        }
    }
}

private struct PadSidebarPageHeading: ViewModifier {
    let title: String
    let trailingItems: Int
    let keepsTitle: Bool
    @Environment(\.pinnedTopBarHeight) private var pinnedBarHeight
    @Environment(\.themeContext) private var theme
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(Router.self) private var router: Router?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var scrollDistance: CGFloat = 0

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular {
                let showsHeading = chrome?.isSidebarShown == true
                let band = showsHeading ? chrome?.sidebarTitleBand : nil
                content
                    .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                        min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), 120)
                    } action: { _, distance in
                        scrollDistance = distance
                    }
                    .overlay(alignment: .topLeading) {
                        if showsHeading {
                            heading(band: band)
                        }
                    }
            } else {
                content
            }
        }
    }

    private func heading(band: ClosedRange<CGFloat>?) -> some View {
        WithPerceptionTracking {
            let hasBackButton = router.map {
                !$0.currentPath.isEmpty || $0.canReturnFromSidebarTab($0.selectedTab)
            } ?? false
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                let height = band.map { $0.upperBound - $0.lowerBound } ?? 54
                let top = band.map { $0.lowerBound - frame.minY } ?? -height - pinnedBarHeight
                let leadingInset = max(0, geometry.safeAreaInsets.leading - frame.minX)
                let trailingPadding = 72 + CGFloat(trailingItems - 1) * 56
                ZStack(alignment: .topLeading) {
                    if keepsTitle, scrollDistance > 0 {
                        fade
                            .frame(height: frame.minY + top + height + pinnedBarHeight)
                            .padding(.leading, leadingInset)
                            .offset(y: -frame.minY)
                            .opacity(min(1, scrollDistance / height))
                    }
                    if scrollDistance < height {
                        Text(title)
                            .displayFont(.largeTitle)
                            .lineLimit(2)
                            .minimumScaleFactor(0.5)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: height, alignment: .leading)
                            .pageMargins()
                            .padding(.leading, leadingInset + (hasBackButton ? 52 : 0))
                            .padding(.trailing, trailingPadding)
                            .offset(y: -scrollDistance)
                            .frame(height: height, alignment: .topLeading)
                            .clipped()
                            .offset(y: top)
                            .accessibilityAddTraits(.isHeader)
                    } else if keepsTitle {
                        Text(title)
                            .displayFont(.inline)
                            .lineLimit(1)
                            .padding(.horizontal, trailingPadding)
                            .frame(maxWidth: .infinity)
                            .padding(.leading, leadingInset)
                            .frame(height: height)
                            .offset(y: top)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// Stands in for the top edge effect, which is off beside the sidebar,
    /// behind the small title and the bar below it.
    private var fade: some View {
        let page = ThemeColor.page.color(in: theme.palette)
        return LinearGradient(
            stops: [
                Gradient.Stop(color: page.opacity(0.95), location: 0),
                Gradient.Stop(color: page.opacity(0.85), location: 0.6),
                Gradient.Stop(color: page.opacity(0), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .accessibilityHidden(true)
    }
}

private struct PadTransparentNavigationChrome: ViewModifier {
    let suppressesTitle: Bool
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            let isSidebarMode = isPadRegular && chrome?.isSidebarShown == true
            content
                .appSoftScrollEdgeEffect(for: .top, isEnabled: isPadRegular && !isSidebarMode)
                .appHideScrollEdgeEffects(for: .top, isHidden: isSidebarMode)
                .appHideNavigationBarBackground(isPadRegular)
                .appHideNavigationTitle(isPadRegular && suppressesTitle)
        }
    }
}

struct PadSidebarStatusBarBlur: View {
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            if chrome?.isPadRegular == true, chrome?.isSidebarShown == true {
                GeometryReader { geometry in
                    let leading = max(0, geometry.safeAreaInsets.leading - geometry.frame(in: .global).minX)
                    let topOrigin = geometry.frame(in: .global).minY
                    let fallbackTop = geometry.safeAreaInsets.top
                    let pageColor = ThemeColor.page.color(in: theme.palette)
                    Group {
                        if #available(iOS 26, *) {
                            PadStatusBarScrollEdgeOverlay(
                                leadingInset: leading,
                                fallbackStatusBarHeight: fallbackTop,
                                pageColor: UIColor(pageColor)
                            )
                        } else if fallbackTop > 0 {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [pageColor.opacity(0.85), pageColor.opacity(0)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(height: fallbackTop)
                                .padding(.leading, leading)
                        }
                    }
                    .frame(
                        width: geometry.size.width,
                        height: max(fallbackTop, 44) + 48,
                        alignment: .top
                    )
                    .offset(y: -topOrigin)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

@available(iOS 26, *)
private struct PadStatusBarScrollEdgeOverlay: UIViewRepresentable {
    let leadingInset: CGFloat
    let fallbackStatusBarHeight: CGFloat
    let pageColor: UIColor

    func makeUIView(context: Context) -> PadStatusBarEdgeEffectView {
        PadStatusBarEdgeEffectView()
    }

    func updateUIView(_ view: PadStatusBarEdgeEffectView, context: Context) {
        view.update(
            leadingInset: leadingInset,
            fallbackStatusBarHeight: fallbackStatusBarHeight,
            pageColor: pageColor
        )
    }
}

@available(iOS 26, *)
private final class PadStatusBarEdgeEffectView: UIView {
    private let effectContainer = UIView()
    private let scrollView = UIScrollView()
    private let edgeContainer = UIView()
    private let edgeAnchorLabel = UILabel()
    private let edgeInteraction = UIScrollEdgeElementContainerInteraction()
    private let tintLayer = CAGradientLayer()
    private let maskLayer = CAGradientLayer()

    private var leadingInset: CGFloat = 0
    private var fallbackStatusBarHeight: CGFloat = 0
    private var pageColor: UIColor = .clear

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = false

        effectContainer.isUserInteractionEnabled = false
        effectContainer.backgroundColor = .clear
        effectContainer.clipsToBounds = true
        addSubview(effectContainer)

        scrollView.isUserInteractionEnabled = false
        scrollView.backgroundColor = .clear
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.topEdgeEffect.style = .soft
        scrollView.topEdgeEffect.isHidden = false
        scrollView.bottomEdgeEffect.isHidden = true
        scrollView.leftEdgeEffect.isHidden = true
        scrollView.rightEdgeEffect.isHidden = true
        effectContainer.addSubview(scrollView)

        edgeContainer.isUserInteractionEnabled = false
        edgeContainer.backgroundColor = .clear
        edgeAnchorLabel.text = " "
        edgeAnchorLabel.font = .systemFont(ofSize: 12)
        edgeAnchorLabel.textColor = UIColor.label.withAlphaComponent(0.01)
        edgeAnchorLabel.isAccessibilityElement = false
        edgeContainer.addSubview(edgeAnchorLabel)

        edgeInteraction.edge = .top
        edgeInteraction.scrollView = scrollView
        edgeContainer.addInteraction(edgeInteraction)
        effectContainer.addSubview(edgeContainer)

        tintLayer.startPoint = CGPoint(x: 0.5, y: 0)
        tintLayer.endPoint = CGPoint(x: 0.5, y: 1)
        tintLayer.locations = [0, 0.55, 1]
        effectContainer.layer.addSublayer(tintLayer)

        maskLayer.startPoint = CGPoint(x: 0.5, y: 0)
        maskLayer.endPoint = CGPoint(x: 0.5, y: 1)
        maskLayer.colors = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor
        ]
        maskLayer.locations = [0, 0.55, 1]
        effectContainer.layer.mask = maskLayer

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PadStatusBarEdgeEffectView, _) in
            view.updateTintColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(leadingInset: CGFloat, fallbackStatusBarHeight: CGFloat, pageColor: UIColor) {
        let layoutChanged = abs(self.leadingInset - leadingInset) > 0.25
            || abs(self.fallbackStatusBarHeight - fallbackStatusBarHeight) > 0.25
        let colorChanged = !self.pageColor.isEqual(pageColor)
        self.leadingInset = leadingInset
        self.fallbackStatusBarHeight = fallbackStatusBarHeight
        self.pageColor = pageColor
        if colorChanged { updateTintColors() }
        if layoutChanged { setNeedsLayout() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let statusBarHeight = resolvedStatusBarHeight()
        let x = min(max(0, leadingInset), bounds.width)
        let width = max(0, bounds.width - x)
        let hasEffect = statusBarHeight > 0 && width > 0

        effectContainer.isHidden = !hasEffect
        guard hasEffect else { return }

        let containerFrame = CGRect(x: x, y: 0, width: width, height: statusBarHeight)
        if effectContainer.frame != containerFrame {
            effectContainer.frame = containerFrame
        }

        // Size the internal scroll view taller than the status bar so UIKit activates
        // its soft top edge effect, while effectContainer + maskLayer strictly confine
        // rendering to 0...statusBarHeight with a smooth bottom fade.
        let scrollHeight = statusBarHeight + 44
        let scrollFrame = CGRect(x: 0, y: 0, width: width, height: scrollHeight)
        if scrollView.frame != scrollFrame {
            scrollView.frame = scrollFrame
        }
        if scrollView.contentInset != .zero {
            scrollView.contentInset = .zero
        }
        let targetContentSize = CGSize(width: width, height: scrollHeight + 200)
        if scrollView.contentSize != targetContentSize {
            scrollView.contentSize = targetContentSize
        }
        let targetOffset = CGPoint(x: 0, y: 100)
        if scrollView.contentOffset != targetOffset {
            scrollView.contentOffset = targetOffset
        }

        let anchorHeight = max(1, statusBarHeight * 0.35)
        let barFrame = CGRect(x: 0, y: 0, width: width, height: anchorHeight)
        if edgeContainer.frame != barFrame {
            edgeContainer.frame = barFrame
        }
        let labelFrame = CGRect(x: 0, y: 0, width: width, height: anchorHeight)
        if edgeAnchorLabel.frame != labelFrame {
            edgeAnchorLabel.frame = labelFrame
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.frame = effectContainer.bounds
        maskLayer.frame = effectContainer.bounds
        CATransaction.commit()
    }

    private func resolvedStatusBarHeight() -> CGFloat {
        guard let window else { return max(0, fallbackStatusBarHeight) }
        let safeTop = window.convert(window.safeAreaLayoutGuide.layoutFrame, to: self).minY
        return max(0, safeTop)
    }

    private func updateTintColors() {
        let resolved = pageColor.resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintLayer.colors = [
            resolved.withAlphaComponent(0.4).cgColor,
            resolved.withAlphaComponent(0.15).cgColor,
            resolved.withAlphaComponent(0).cgColor
        ]
        CATransaction.commit()
    }
}

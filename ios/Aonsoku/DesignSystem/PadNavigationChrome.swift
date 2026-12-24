import AonsokuKit
import Perception
import SwiftUI
import UIKit

@MainActor
@Perceptible
final class PadNavigationChromeState {
    var isPadRegular: Bool = false
    var isSidebarShown: Bool = false
    var sidebarLayoutRevision = 0
    var titleSafeEdges: ClosedRange<CGFloat>?
    var sidebarTitleBand: ClosedRange<CGFloat>?
    private var pageTitles: [AppRoute: String] = [:]

    var isTopBarMode: Bool { isPadRegular && !isSidebarShown }
    var usesSoftTopEdge: Bool {
        if #available(iOS 26, macOS 26, *) {
            return !isPadRegular || isTopBarMode
        }
        return false
    }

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

/// Each stack measures its own bar, including while switching tabs.
@MainActor
@Perceptible
final class ScrollingRootHeader {
    var compactTitleBand: ClosedRange<CGFloat>?
}

extension EnvironmentValues {
    @Entry var scrollingRootHeader: ScrollingRootHeader?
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
        case .companion: t("companion.title")
        case let .companionPage(page): t("companion.tabs.\(page.rawValue)")
        case let .companionFolder(path, _): path.split(separator: "/").last.map(String.init) ?? t("companion.tabs.files")
        case .companionGeneral: t("companion.settings.sections.general")
        case .companionConnection: t("companion.settings.sections.connection")
        case .companionRun: t("companion.tabs.runs")
        case .companionFeed, .companionItem: t("companion.tabs.discover")
        case .companionServerSettings: t("companion.admin.title")
        case .companionPlugins, .companionPlugin: t("companion.plugins.title")
        case .companionWorkflow: t("companion.workflows.title")
        }
    }
}

extension View {
    /// Blurs the status bar over a page that scrolls under it. In a shell
    /// stack the stack draws the blur (`StatusBarBlurView`) and each page
    /// takes `appStatusBarScrollEdges()`.
    func appStatusBarBlur() -> some View {
        modifier(AppStatusBarBlurModifier(drawsBlur: true))
    }

    /// The top scroll edge of a shell page: soft in compact windows and under the iPad's top bar,
    /// otherwise hidden beneath the stack's status bar blur.
    func appStatusBarScrollEdges() -> some View {
        modifier(AppStatusBarBlurModifier(drawsBlur: false))
    }

    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(PadTransparentNavigationChrome(suppressesTitle: suppressesTitle))
    }

    func padListNavigationChrome(
        _ title: String, displayMode: AppTitleDisplayMode = .large,
        navigationBarVisibility: Visibility = .visible
    ) -> some View {
        modifier(PadListNavigationChrome(
            title: title, displayMode: displayMode, navigationBarVisibility: navigationBarVisibility
        ))
    }

    /// The page's large title, beside `trailingItems` groups of buttons. It
    /// scrolls away with the page. `keepsTitle` then leaves a small one in the
    /// middle of the bar, where the rows below fade out.
    func padSidebarPageHeading(
        _ title: String, trailingItems: Int = 1, keepsTitle: Bool = false
    ) -> some View {
        modifier(PadSidebarPageHeading(
            title: title, trailingItems: trailingItems, keepsTitle: keepsTitle
        ))
    }

    func padPageTitle(_ title: String?) -> some View {
        modifier(PadPageTitleModifier(title: title))
    }
}

private struct PadListNavigationChrome: ViewModifier {
    let title: String
    let displayMode: AppTitleDisplayMode
    let navigationBarVisibility: Visibility
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(\.padPageDestination) private var destination

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            content
                .navigationTitle(title)
                .appTitleDisplayMode(isPadRegular || destination != nil ? .inline : displayMode)
                .toolbar(navigationBarVisibility, for: .navigationBar)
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
    @Environment(\.padPageDestination) private var destination
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scrollingRootHeader) private var scrollingRootHeader
    @State private var scrollDistance: CGFloat = 0

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            // Keep the root scroll observer mounted while an iPad window resizes.
            if scrollingRootHeader != nil || (UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular) {
                let compactRoot = scrollingRootHeader != nil && chrome?.isPadRegular == false
                let showsHeading = compactRoot || chrome?.isSidebarShown == true
                let band = compactRoot ? scrollingRootHeader?.compactTitleBand : chrome?.sidebarTitleBand
                let showsAvatar = scrollingRootHeader != nil && (compactRoot || chrome?.isSidebarShown != true)
                content
                    .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                        min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), 120)
                    } action: { _, distance in
                        scrollDistance = distance
                    }
                    .toolbar {
                        if showsAvatar, scrollDistance < 44 {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                // Keep UIKit's trailing placement, including window controls.
                                AccountButton()
                                    .offset(y: -scrollDistance)
                                    .frame(width: 44, height: 44)
                                    .clipped()
                            }
                            .appHideSharedBackground()
                        }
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
            let usesInlineTitle = destination != nil || router.map {
                $0.canReturnFromSidebarTab($0.selectedTab)
            } == true
            let edges = chrome?.titleSafeEdges
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                let height = band.map { $0.upperBound - $0.lowerBound } ?? 54
                let top = band.map { $0.lowerBound - frame.minY } ?? -height - pinnedBarHeight
                // Poppins' visible capitals sit low beside the native buttons.
                let titleOffset: CGFloat = band != nil ? -6 : 0
                let leadingInset = max(0, geometry.safeAreaInsets.leading - frame.minX)
                // The sidebar or the page frame may already clear the window controls.
                let left = max(0, (edges?.lowerBound ?? frame.minX) - frame.minX)
                let right = max(0, frame.maxX - (edges?.upperBound ?? frame.maxX))
                let rtl = layoutDirection == .rightToLeft
                let titleLeading = max(leadingInset, rtl ? right : left)
                let trailingPadding = max(72 + CGFloat(trailingItems - 1) * 56, rtl ? left : right)
                ZStack(alignment: .topLeading) {
                    if usesInlineTitle || keepsTitle, scrollDistance > 0 {
                        fade
                            .frame(height: frame.minY + top + height + pinnedBarHeight)
                            .padding(.leading, leadingInset)
                            .offset(y: -frame.minY)
                            .opacity(min(1, scrollDistance / height))
                    }
                    if !usesInlineTitle, scrollDistance < height {
                        Text(title)
                            .displayFont(.largeTitle)
                            .lineLimit(2)
                            .minimumScaleFactor(0.5)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: height, alignment: .leading)
                            .pageMargins()
                            .padding(.leading, titleLeading)
                            .padding(.trailing, trailingPadding)
                            .offset(y: -scrollDistance)
                            .frame(height: height, alignment: .topLeading)
                            .clipped()
                            .offset(y: top + titleOffset)
                            .accessibilityAddTraits(.isHeader)
                    } else if usesInlineTitle || keepsTitle {
                        Text(title)
                            .displayFont(.inline)
                            .lineLimit(1)
                            .padding(.horizontal, max(trailingPadding, titleLeading - leadingInset))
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

    /// Keeps the small title and the bar below it legible over scrolling rows.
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
            content
                .appHideNavigationBarBackground()
                .appHideNavigationTitle(isPadRegular && suppressesTitle)
        }
    }
}

private struct AppStatusBarBlurModifier: ViewModifier {
    let drawsBlur: Bool
    @Environment(\.scrollingRootHeader) private var scrollingRootHeader
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            // Home and Library only need the window blur when the stack hides it.
            let stackHidesBlur = chrome?.usesSoftTopEdge == true
            let usesTopBarBlur = stackHidesBlur && scrollingRootHeader == nil
            let needsWindowBlur = scrollingRootHeader != nil ? stackHidesBlur : drawsBlur && !usesTopBarBlur
            content
                .appHideScrollEdgeEffects(for: .top, isHidden: !usesTopBarBlur)
                .appSoftScrollEdgeEffect(for: .top, isEnabled: usesTopBarBlur)
                .overlay(alignment: .top) {
                    if needsWindowBlur {
                        StatusBarBlur()
                    }
                }
        }
    }
}

/// `appTopBarsBlur()`: a blur from the window's top down past the page's
/// top bars, where the system's soft scroll edge does not draw one.
struct TopBarsBlurModifier: ViewModifier {
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let systemDrawsBlur = chrome?.usesSoftTopEdge == true
            content
                .overlay(alignment: .top) {
                    if !systemDrawsBlur {
                        TopBarsBlur()
                    }
                }
        }
    }
}

private struct TopBarsBlur: View {
    /// How far below the bars the blur fades out.
    private static let fade: CGFloat = 28

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let leading = max(0, geometry.safeAreaInsets.leading - frame.minX)
            // The bars end where the page's safe area does.
            let band = max(0, frame.minY + geometry.safeAreaInsets.top) + Self.fade
            StatusBarBlurOverlay(leadingInset: leading, bandHeight: band, fadeLength: Self.fade * 2)
                .frame(width: geometry.size.width, height: band)
                .offset(y: -frame.minY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct StatusBarBlur: View {
    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let leading = max(0, geometry.safeAreaInsets.leading - frame.minX)
            StatusBarBlurOverlay(leadingInset: leading)
                .frame(width: geometry.size.width, height: geometry.safeAreaInsets.top + 48)
                .offset(y: -frame.minY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct StatusBarBlurOverlay: UIViewRepresentable {
    let leadingInset: CGFloat
    var bandHeight: CGFloat?
    var fadeLength: CGFloat?

    func makeUIView(context: Context) -> StatusBarBlurView {
        StatusBarBlurView()
    }

    func updateUIView(_ view: StatusBarBlurView, context: Context) {
        view.leadingInset = leadingInset
        view.bandHeight = bandHeight
        view.fadeLength = fadeLength
        view.setNeedsLayout()
    }
}

/// A soft blur under the status bar, from `leadingInset` to the trailing
/// edge. It covers the window's top safe area wherever it is placed, or the
/// top `bandHeight` points of the window, fading out over its last
/// `fadeLength`.
final class StatusBarBlurView: UIView {
    private let effectView: UIView
    private let fadeMask = UIView()
    private let gradient = CAGradientLayer()
    var leadingInset: CGFloat = 0
    var bandHeight: CGFloat?
    var fadeLength: CGFloat?

    init() {
        if #available(iOS 26, *) {
            effectView = StatusBarScrollEdgeEffectView()
        } else {
            effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        effectView.isHidden = true
        effectView.clipsToBounds = true
        addSubview(effectView)

        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        gradient.locations = [0, 0.55, 1]
        fadeMask.layer.addSublayer(gradient)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        let x = min(max(0, leadingInset), bounds.width)
        // The window defines the blur band. A navigation bar can add its own inset.
        let height = bandHeight ?? window?.safeAreaInsets.top ?? 0
        guard let window, height > 0, x < bounds.width else {
            effectView.isHidden = true
            return
        }

        let windowTop = window.convert(window.bounds.origin, to: self).y
        let frame = CGRect(x: x, y: windowTop, width: bounds.width - x, height: height)
        if #available(iOS 26, *), let edge = effectView as? StatusBarScrollEdgeEffectView {
            // A taller band anchors the edge down to where its fade starts.
            edge.anchorHeight = fadeLength.map { max(1, height - $0) }
        }
        if effectView.frame != frame { effectView.frame = frame }
        if fadeMask.frame != effectView.bounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let fadeLength, height > 0 {
                let start = NSNumber(value: Double(max(0, (height - fadeLength) / height)))
                gradient.locations = [0, start, 1]
            }
            fadeMask.frame = effectView.bounds
            gradient.frame = fadeMask.bounds
            // UIVisualEffectView copies its mask, so reapply it after a resize.
            effectView.mask = nil
            effectView.mask = fadeMask
            CATransaction.commit()
        }
        effectView.isHidden = false
    }
}

@available(iOS 26, *)
private final class StatusBarScrollEdgeEffectView: UIView {
    private let scrollView = UIScrollView()
    private let edgeContainer = UIView()
    private let edgeAnchorLabel = UILabel()
    private let edgeInteraction = UIScrollEdgeElementContainerInteraction()
    /// The height of the edge's element container; a third of the status
    /// bar when nil.
    var anchorHeight: CGFloat? {
        didSet { if anchorHeight != oldValue { setNeedsLayout() } }
    }

    init() {
        super.init(frame: .zero)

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
        addSubview(scrollView)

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
        addSubview(edgeContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let statusBarHeight = bounds.height
        let width = bounds.width

        // UIKit activates the edge effect on a taller, already-scrolled view.
        // The blur view clips it to the status bar.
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

        let anchorHeight = self.anchorHeight ?? max(1, statusBarHeight * 0.35)
        let barFrame = CGRect(x: 0, y: 0, width: width, height: anchorHeight)
        if edgeContainer.frame != barFrame {
            edgeContainer.frame = barFrame
        }
        let labelFrame = CGRect(x: 0, y: 0, width: width, height: anchorHeight)
        if edgeAnchorLabel.frame != labelFrame {
            edgeAnchorLabel.frame = labelFrame
        }
    }
}

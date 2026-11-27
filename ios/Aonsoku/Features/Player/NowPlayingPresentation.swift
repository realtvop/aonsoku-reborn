import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Presentation state shared by the full-width player and its drag handle.
@MainActor
@Perceptible
final class PlayerPresentationState {
    static func panelAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .linear(duration: 0.15) : .spring(duration: 0.32, bounce: 0)
    }

    var dragOffset: CGFloat = 0
    var isExpanded = false
    var panel: PlayerPanel?
    var usesWideLayout = false
    var isWidePanelOpen: Bool { usesWideLayout && panel != nil }
    var artworkLocation: PlayerArtworkLocation {
        if usesWideLayout { return .wideCover }
        if panel == nil { return .cover }
        return panel == .queue ? .queue : .header
    }
    var artworkFrames: [PlayerArtworkLocation: PlayerArtworkFrame] = [:]
    var sliderFrames: [PlayerSliderRegion: CGRect] = [:]
    var arePlaybackControlsVisible = true
    var queueOwnsScrollGestures = false
    var queueHeaderFrame: CGRect?
    var queueHeaderOwner: UUID?
    var queueViewportFrame: CGRect?
    var queueGestureViewportFrame: CGRect?
    var isQueueHeaderPinned = false
    var isQueueHeaderVisible = true
    var pinnedQueueHeaderDismissFrame: CGRect? {
        guard queueOwnsScrollGestures, isQueueHeaderPinned,
              let viewport = queueGestureViewportFrame, let header = queueHeaderFrame else { return nil }
        return CGRect(
            x: viewport.minX, y: viewport.minY + header.minY - 8,
            width: viewport.width, height: header.height + 16
        ).intersection(viewport)
    }
    @PerceptionIgnored var prepareQueueForPresentation: (() -> Void)?
    var accessory: PlayerAccessoryLayout?
}

enum PlayerPanel: Hashable {
    case lyrics
    case queue
}

nonisolated enum PlayerArtworkLocation: Hashable {
    case cover
    case wideCover
    case header
    case queue

    static let coordinateSpace = "nowPlayingArtwork"
    static let containerCoordinateSpace = "playerContainer"
    static let wideCoordinateSpace = "wideNowPlayingArtwork"
}

/// The mini player in the tab bar accessory (iPhone and narrow iPad
/// windows), or the iPad's floating bar in regular width.
nonisolated enum PlayerAccessoryStyle: Hashable {
    case mini
    case bar
}

nonisolated struct PlayerAccessoryLayout: Equatable {
    var frame: CGRect
    var compactProgress: CGFloat
    var style: PlayerAccessoryStyle = .mini
    /// A sidebar floats over the iPad bar's place; the bar steps aside.
    var isCovered = false
}

/// The system accessory supplies layout only. The presentation container
/// owns the sole glass surface, both control layouts, and the artwork.
/// While the iPad bar owns the layout, it stays silent.
@available(iOS 26, *)
struct PlayerAccessorySlot: View {
    var publishes = true
    var usesUIKitPlacement = false

    @Environment(PlayerPresentationState.self) private var presentation

    var body: some View {
        if usesUIKitPlacement {
            slot(isInline: nil)
        } else {
            SwiftUIPlayerAccessoryPlacement { isInline in
                slot(isInline: isInline)
            }
        }
    }

    private func slot(isInline: Bool?) -> some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: 36)
                .background {
                    WithPerceptionTracking {
                        PlayerAccessoryLayoutReader(
                            isInline: isInline,
                            isEnabled: publishes,
                            // Interpolate minimization only from this accessory's own
                            // frames, never from the iPad bar's.
                            previousLayout: presentation.accessory?.style == .mini
                                ? presentation.accessory : nil
                        ) { layout in
                            presentation.accessory = layout
                        }
                    }
                }
                // Native accessory hosts are recycled while changing placement.
                // Keep the last destination until a new positive frame replaces it.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Only a SwiftUI tab accessory supplies this environment value.
@available(iOS 26, *)
private struct SwiftUIPlayerAccessoryPlacement<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let content: (Bool) -> Content

    var body: some View {
        content(placement == .inline)
    }
}

/// Keep native accessory placement/minimization without leaving a second
/// glass pill underneath the moving player. Scope this to the public
/// bottomAccessory.contentView's immediate host, never the tab bar itself.
@available(iOS 26, *)
private struct PlayerAccessoryLayoutReader: UIViewRepresentable {
    /// SwiftUI supplies the placement for its TabView. UIKit supplies a view trait.
    var isInline: Bool?
    var isEnabled: Bool
    var previousLayout: PlayerAccessoryLayout?
    var onChange: (PlayerAccessoryLayout) -> Void

    func makeUIView(context: Context) -> PlayerAccessoryMarkerView {
        PlayerAccessoryMarkerView(
            isInline: isInline, isEnabled: isEnabled,
            previousLayout: previousLayout, onChange: onChange
        )
    }

    func updateUIView(_ view: PlayerAccessoryMarkerView, context: Context) {
        view.update(isInline: isInline, isEnabled: isEnabled, onChange: onChange)
        view.suppressAccessoryGlass()
    }

    static func dismantleUIView(_ view: PlayerAccessoryMarkerView, coordinator: ()) {
        view.stopObserving()
    }
}

@available(iOS 26, *)
final class PlayerAccessoryMarkerView: UIView {
    private var isInline: Bool
    private var swiftUIPlacement: Bool?
    private var isEnabled: Bool
    private var onChange: (PlayerAccessoryLayout) -> Void
    private var updateLink: UIUpdateLink?
    private weak var accessoryContent: UIView?
    private var lastLayout: PlayerAccessoryLayout?
    /// Report the next frame even if it equals the last one, because the
    /// iPad bar replaced the shared layout while this marker was silent.
    private var needsReport = false
    private var startWidth: CGFloat = 0
    private var startProgress: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 36)
    }

    init(
        isInline: Bool?, isEnabled: Bool, previousLayout: PlayerAccessoryLayout?,
        onChange: @escaping (PlayerAccessoryLayout) -> Void
    ) {
        self.isInline = isInline ?? false
        swiftUIPlacement = isInline
        self.isEnabled = isEnabled
        self.onChange = onChange
        lastLayout = previousLayout
        startWidth = previousLayout?.frame.width ?? 0
        startProgress = previousLayout?.compactProgress ?? (self.isInline ? 1 : 0)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    func update(
        isInline: Bool?, isEnabled: Bool,
        onChange: @escaping (PlayerAccessoryLayout) -> Void
    ) {
        self.onChange = onChange
        if self.isEnabled != isEnabled {
            self.isEnabled = isEnabled
            needsReport = isEnabled
            if !isEnabled {
                lastLayout = nil
            }
        }
        swiftUIPlacement = isInline
        updatePlacement()
    }

    private func updatePlacement() {
        let isInline = swiftUIPlacement ?? (traitCollection.tabAccessoryEnvironment == .inline)
        guard self.isInline != isInline else { return }
        startWidth = lastLayout?.frame.width ?? bounds.width
        startProgress = lastLayout?.compactProgress ?? (self.isInline ? 1 : 0)
        self.isInline = isInline
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        suppressAccessoryGlass()
        // Observe UIKit's existing updates; never drive an idle display loop
        // or run a second spring with a different clock from the tab bar.
        let link = UIUpdateLink(view: self) { [weak self] _, _ in
            self?.reportPresentationLayout()
        }
        link.isEnabled = true
        updateLink = link
    }

    func stopObserving() {
        updateLink?.isEnabled = false
        updateLink = nil
        accessoryContent = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        suppressAccessoryGlass()
    }

    private func reportPresentationLayout() {
        guard isEnabled, let window, let accessoryContent,
              isDescendant(of: accessoryContent), !bounds.isEmpty else { return }
        updatePlacement()
        // Walk each ancestor's presentation transform. The layout-only
        // accessory is hidden, so its own presentation layer can be nil
        // while an ancestor is still animating its bounds or position.
        var frame = layer.presentation()?.bounds ?? bounds
        var current: CALayer? = layer
        while let model = current, model !== window.layer {
            let visible = model.presentation() ?? model
            frame = visible.convert(frame, to: visible.superlayer)
            current = model.superlayer
        }
        guard current != nil,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return }
        let targetWidth = convert(bounds, to: window).width
        guard targetWidth.isFinite else { return }
        let targetProgress: CGFloat = isInline ? 1 : 0
        var progress = lastLayout?.compactProgress ?? targetProgress
        let distance = targetWidth - startWidth
        if lastLayout != nil, abs(distance) > 1 {
            let fraction = min(max((frame.width - startWidth) / distance, 0), 1)
            progress = startProgress + (targetProgress - startProgress) * fraction
        }
        let layout = PlayerAccessoryLayout(frame: frame, compactProgress: progress)
        guard needsReport || layout != lastLayout else { return }
        needsReport = false
        lastLayout = layout
        onChange(layout)
    }

    func suppressAccessoryGlass() {
        guard let root = window?.rootViewController else { return }
        suppressAccessoryGlass(in: root)
    }

    private func suppressAccessoryGlass(in controller: UIViewController) {
        if let tabs = controller as? UITabBarController,
           let content = tabs.bottomAccessory?.contentView,
           isDescendant(of: content),
           let host = content.superview,
           host !== tabs.view,
           !tabs.tabBar.isDescendant(of: host) {
            host.isHidden = true
            accessoryContent = content
            // Do not restore this during marker recycling: the native
            // accessory remains layout-only for its entire lifetime.
            return
        }
        for child in controller.children {
            suppressAccessoryGlass(in: child)
        }
    }
}

nonisolated struct PlayerArtworkFrame: Equatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var shadowRadius: CGFloat

    func interpolated(to other: Self, progress: CGFloat) -> Self {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        return Self(
            rect: CGRect(
                x: mix(rect.minX, other.rect.minX),
                y: mix(rect.minY, other.rect.minY),
                width: mix(rect.width, other.rect.width),
                height: mix(rect.height, other.rect.height)
            ),
            cornerRadius: mix(cornerRadius, other.cornerRadius),
            shadowRadius: mix(shadowRadius, other.shadowRadius)
        )
    }
}

/// Layout only: the image itself lives once, above the tabs and player.
/// Expanded layouts report coordinates before their presentation transforms.
/// The compact destination follows the native accessory's presentation frame.
struct PlayerArtworkSlot: View {
    let location: PlayerArtworkLocation
    var cornerRadius: CGFloat = 8
    var shadowRadius: CGFloat = 0

    @Environment(PlayerPresentationState.self) private var presentation

    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(location == .wideCover
                        ? PlayerArtworkLocation.wideCoordinateSpace : PlayerArtworkLocation.coordinateSpace))
                } action: { rect in
                    guard rect.width > 0, rect.height > 0 else { return }
                    presentation.artworkFrames[location] = PlayerArtworkFrame(
                        rect: rect, cornerRadius: cornerRadius, shadowRadius: shadowRadius
                    )
                }
                .accessibilityHidden(true)
        }
    }
}

/// One persistent container owns the mini player, full player, background,
/// and artwork. Only the committed release morphs it back into the pill.
private struct NowPlayingPresentation: ViewModifier {
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presentation: PlayerPresentationState
    @State private var viewportCornerRadius: CGFloat = 0
    @State private var palette: ArtworkPalette?
    @State private var isExpanded = false
    @State private var artworkTransition: ArtworkTransition?
    @State private var transitionProgress: CGFloat = 0

    private struct ArtworkTransition {
        let id = UUID()
        let frame: PlayerArtworkFrame?
        let compactFrame: PlayerArtworkFrame
        let viewport: CGRect
        let dragOffset: CGFloat
        let hidesArtwork: Bool
    }

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .allowsHitTesting(!router.isNowPlayingPresented)
                .accessibilityHidden(router.isNowPlayingPresented)
                .overlay {
                    WithPerceptionTracking {
                        GeometryReader { proxy in
                            WithPerceptionTracking {
                                let insets = proxy.safeAreaInsets
                                let width = proxy.size.width + insets.leading + insets.trailing
                                let height = proxy.size.height + insets.top + insets.bottom
                                let full = CGRect(x: 0, y: 0, width: width, height: height)
                                let accessory = accessoryFrame(in: proxy)
                                let usesBar = presentation.accessory?.style == .bar
                                // The iPad bar's slot reports the whole capsule; the
                                // native accessory reports the mini player's content.
                                let pill = usesBar ? accessory : accessory.insetBy(dx: 0, dy: -6)
                                // A sidebar floating over the page takes the bar's place:
                                // the bar drops below the window until the sidebar closes.
                                let barOffset = isExpanded ? 0 : coveredBarOffset(in: proxy)
                                let surface = isExpanded
                                    ? full.offsetBy(dx: 0, dy: presentation.dragOffset) : pill
                                let radius = isExpanded
                                    ? expandedRadius : pill.height / 2
                                let shape = PlayerSurfaceShape(frame: surface, cornerRadius: radius)
                                ZStack(alignment: .topLeading) {
                                    ZStack(alignment: .topLeading) {
                                        NowPlayingBackground()
                                            .frame(width: width, height: height)
                                        NowPlayingView()
                                            .padding(insets)
                                            .frame(width: width, height: height)
                                            .coordinateSpace(name: PlayerArtworkLocation.coordinateSpace)
                                            // Animate the host, never its layout probes or the
                                            // native List. Otherwise their intermediate frames
                                            // become new artwork destinations mid-transition.
                                            .transaction { $0.animation = nil }
                                            .modifier(PlayerContentOffset(
                                                x: surface.midX - full.midX,
                                                y: surface.minY
                                            ))
                                            .allowsHitTesting(router.isNowPlayingPresented)
                                            .accessibilityHidden(!router.isNowPlayingPresented)
                                    }
                                    // Flatten the opaque pinned headers with the page before
                                    // fading toward the glass. Independent alpha exposes a
                                    // solid rectangle where a header overlaps the backdrop.
                                    .compositingGroup()
                                    .modifier(LateFadeOpacity(
                                        progress: expandedContentOpacity(viewportHeight: height),
                                        fadeStart: 0.3
                                    ))
                                    sharedArtwork(in: proxy)
                                }
                                .modifier(WidePlaybackMotion(offset: widePlaybackOffset(in: proxy)))
                                .animation(
                                    WideNowPlayingLayout.slideAnimation(reduceMotion: reduceMotion),
                                    value: presentation.isWidePanelOpen
                                )
                                .environment(\.nowPlayingPalette, palette)
                                .frame(width: width, height: height, alignment: .topLeading)
                                .coordinateSpace(name: PlayerArtworkLocation.containerCoordinateSpace)
                                .clipShape(shape)
                                .background {
                                    WithPerceptionTracking {
                                        accessoryGlass(
                                            surfaceSize: surface.size, accessorySize: accessory.size,
                                            cornerRadius: radius, usesBar: usesBar
                                        )
                                            .position(x: surface.midX, y: surface.midY)
                                            .offset(y: barOffset)
                                            .clipShape(PlayerSurfaceShape(
                                                frame: isExpanded || artworkTransition != nil
                                                    ? surface : full.insetBy(dx: -100, dy: -100),
                                                cornerRadius: isExpanded || artworkTransition != nil ? radius : 0
                                            ))
                                            .allowsHitTesting(!router.isNowPlayingPresented)
                                            .accessibilityHidden(router.isNowPlayingPresented || barOffset > 0)
                                    }
                                }
                                .modifier(LegacyPlayerTransitionCompletion(
                                    progress: transitionProgress, revision: artworkTransition?.id,
                                    completion: finishTransition
                                ))
                                .contentShape(shape)
                                // The shape stays where the bar was; let the sidebar and page
                                // beneath it take those touches.
                                .allowsHitTesting(barOffset == 0)
                                .opacity(router.isNowPlayingPresented || presentation.accessory != nil ? 1 : 0)
                                .playerDismissGesture(
                                    presentation: presentation,
                                    isEnabled: router.isNowPlayingPresented && router.sheet == nil
                                ) { dismiss in
                                    if dismiss {
                                        // Keep the finger's final offset until the source
                                        // geometry has been captured by transition().
                                        router.isNowPlayingPresented = false
                                    } else {
                                        withAnimation(presentationAnimation) { presentation.dragOffset = 0 }
                                    }
                                }
                                .background(alignment: .topLeading) {
                                    WithPerceptionTracking {
                                        PlayerViewportCornerReader { viewportCornerRadius = $0 }
                                            .frame(width: width, height: height)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .offset(x: -insets.leading, y: -insets.top)
                                .appOnChange(of: router.isNowPlayingPresented, initial: true) { _, expanded in
                                    transition(to: expanded, in: proxy)
                                }
                                .appOnChange(of: presentation.artworkLocation) {
                                    if artworkTransition != nil {
                                        transition(to: router.isNowPlayingPresented, in: proxy, force: true)
                                    }
                                }
                                .appOnChange(of: presentation.isWidePanelOpen) {
                                    if artworkTransition != nil && router.isNowPlayingPresented {
                                        transition(to: true, in: proxy, force: true)
                                    }
                                }
                            }
                        }
                        .ignoresSafeArea(.keyboard)
                    }
                }
                .environment(presentation)
                .artworkPalette(coverArtId, into: $palette)
        }
    }

    @ViewBuilder
    private func accessoryGlass(
        surfaceSize: CGSize, accessorySize: CGSize, cornerRadius: CGFloat, usesBar: Bool
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let backdrop = Color.clear.frame(width: surfaceSize.width, height: surfaceSize.height)
        let controls = Group {
            if usesBar {
                PadPlayerBar(layout: PadPlayerBarLayout(width: accessorySize.width))
                    .frame(width: accessorySize.width, height: accessorySize.height)
            } else {
                MiniPlayer(compactProgress: presentation.accessory?.compactProgress ?? 0)
                    .frame(width: accessorySize.width, height: accessorySize.height)
                    .padding(.top, 6)
            }
        }
        .offset(y: isExpanded ? 8 : 0)
        .scaleEffect(isExpanded ? 0.94 : 1.0)
        .opacity(isExpanded ? 0 : 1)

        if usesBar {
            // Keep the glass out of the control hierarchy so showing a menu
            // only lifts its source, leaving the capsule in place.
            backdrop
                .appGlass(in: shape)
                .allowsHitTesting(false)
                .overlay(alignment: .top) { controls }
        } else {
            // The mini player's foreground adapts to its interactive glass.
            backdrop
                .overlay(alignment: .top) { controls }
                .appInteractiveGlass(in: shape)
        }
    }

    private func transition(to expanded: Bool, in proxy: GeometryProxy, force: Bool = false) {
        guard force || expanded != isExpanded else { return }
        if expanded, presentation.panel == .queue {
            presentation.prepareQueueForPresentation?()
        }
        let frame = expandedArtworkFrame(in: proxy)
        let viewport = expandedArtworkViewport(in: proxy)
        let snapshot = ArtworkTransition(
            frame: frame, compactFrame: compactArtworkFrame(in: proxy),
            viewport: viewport, dragOffset: presentation.dragOffset,
            hidesArtwork: !expanded && presentation.artworkLocation == .queue
                && (!presentation.isQueueHeaderVisible
                    || frame.map { !$0.rect.intersects(viewport) } == true)
        )
        let changes = {
            artworkTransition = snapshot
            isExpanded = expanded
            presentation.isExpanded = expanded
            presentation.dragOffset = 0
            transitionProgress += 1
        }
        if #available(iOS 17, *) {
            withAnimation(presentationAnimation, completionCriteria: .logicallyComplete, changes) {
                finishTransition(snapshot.id)
            }
        } else {
            withAnimation(presentationAnimation, changes)
        }
    }

    private func finishTransition(_ revision: UUID) {
        // An interrupted opening/closing owns a newer pair of endpoints.
        guard artworkTransition?.id == revision else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { artworkTransition = nil }
    }

    private var coverArtId: String? {
        player.currentSong?.coverArtId(preferAlbum: settings.settings.playback.useAlbumCoverForSongs)
    }

    private var expandedRadius: CGFloat {
        viewportCornerRadius > 0 ? viewportCornerRadius : 32
    }

    private var presentationAnimation: Animation {
        PlayerPresentationState.panelAnimation(reduceMotion: reduceMotion)
    }

    private func expandedContentOpacity(viewportHeight: CGFloat) -> Double {
        guard isExpanded else { return 0 }
        return Double(1 - min(presentation.dragOffset / max(viewportHeight, 1), 1))
    }

    private func accessoryFrame(in proxy: GeometryProxy) -> CGRect {
        let origin = proxy.frame(in: .global).origin
        return presentation.accessory?.frame.offsetBy(
            dx: proxy.safeAreaInsets.leading - origin.x,
            dy: proxy.safeAreaInsets.top - origin.y
        ) ?? CGRect(x: 20, y: proxy.size.height - 100, width: max(proxy.size.width - 40, 0), height: 36)
    }

    /// How far the iPad bar drops to leave the window while a sidebar
    /// floats over its place, or zero.
    private func coveredBarOffset(in proxy: GeometryProxy) -> CGFloat {
        guard let accessory = presentation.accessory,
              accessory.style == .bar, accessory.isCovered else { return 0 }
        let height = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
        return max(height - accessoryFrame(in: proxy).minY + 16, 0)
    }

    private func sharedArtwork(in proxy: GeometryProxy) -> some View {
        SharedArtworkLayer(
            geometry: artworkFrame(in: proxy),
            appliesWideOffset: isExpanded && presentation.artworkLocation == .wideCover,
            viewport: artworkViewport(in: proxy),
            opacity: artworkOpacity
        )
        .animation(presentationAnimation, value: presentation.artworkLocation)
        .animation(presentationAnimation, value: presentation.artworkFrames[.cover])
        .animation(presentationAnimation, value: presentation.artworkFrames[.wideCover])
        .animation(presentationAnimation, value: presentation.artworkFrames[.header])
    }

    private func widePlaybackOffset(in proxy: GeometryProxy) -> CGFloat {
        WideNowPlayingLayout(width: proxy.size.width).playbackOffset(isSplit: presentation.isWidePanelOpen)
    }

    private var artworkOpacity: Double {
        if let artworkTransition { return artworkTransition.hidesArtwork ? 0 : 1 }
        guard isExpanded else { return 0 }
        return presentation.artworkLocation == .queue && isExpanded
            && presentation.queueHeaderFrame != nil && !presentation.isQueueHeaderVisible ? 0 : 1
    }

    private func artworkViewport(in proxy: GeometryProxy) -> CGRect {
        if isExpanded, let artworkTransition {
            return artworkTransition.viewport.offsetBy(
                dx: 0, dy: presentation.dragOffset - artworkTransition.dragOffset
            )
        }
        return isExpanded ? expandedArtworkViewport(in: proxy) : fullArtworkViewport(in: proxy)
    }

    private func expandedArtworkViewport(in proxy: GeometryProxy) -> CGRect {
        if presentation.artworkLocation == .queue,
           let viewport = presentation.queueViewportFrame {
            // The cover starts at the List's leading edge, but its shadow
            // extends into the horizontal page margin. Only the vertical
            // scroll bounds should clip it away from the playback controls.
            let surface = fullArtworkViewport(in: proxy)
            return CGRect(
                x: surface.minX, y: viewport.minY + presentation.dragOffset,
                width: surface.width, height: viewport.height
            )
        }
        return fullArtworkViewport(in: proxy)
    }

    private func fullArtworkViewport(in proxy: GeometryProxy) -> CGRect {
        let insets = proxy.safeAreaInsets
        return CGRect(
            x: 0, y: 0,
            width: proxy.size.width + insets.leading + insets.trailing,
            height: proxy.size.height + insets.top + insets.bottom
        )
    }

    private func artworkFrame(in proxy: GeometryProxy) -> PlayerArtworkFrame? {
        if isExpanded {
            if let artworkTransition, var frame = artworkTransition.frame {
                frame.rect = frame.rect.offsetBy(
                    dx: 0, dy: presentation.dragOffset - artworkTransition.dragOffset
                )
                return frame
            }
            return expandedArtworkFrame(in: proxy)
        }
        return artworkTransition?.compactFrame ?? compactArtworkFrame(in: proxy)
    }

    private func compactArtworkFrame(in proxy: GeometryProxy) -> PlayerArtworkFrame {
        let accessory = accessoryFrame(in: proxy)
        if presentation.accessory?.style == .bar {
            // Collapsing while a sidebar covers the bar, the cover follows the
            // bar below the window.
            return PlayerArtworkFrame(
                rect: PadPlayerBarLayout(width: accessory.width).artworkFrame(in: accessory)
                    .offsetBy(dx: 0, dy: coveredBarOffset(in: proxy)),
                cornerRadius: PadPlayerBarLayout.artworkCornerRadius,
                shadowRadius: 0
            )
        }
        let progress = presentation.accessory?.compactProgress ?? 0
        let side: CGFloat = 30 - 6 * progress
        return PlayerArtworkFrame(
            rect: CGRect(x: accessory.minX + 20 - 6 * progress,
                         y: accessory.midY - side / 2, width: side, height: side),
            cornerRadius: 4.5 - progress,
            shadowRadius: 0
        )
    }

    private func expandedArtworkFrame(in proxy: GeometryProxy) -> PlayerArtworkFrame? {
        if presentation.artworkLocation == .wideCover {
            guard var frame = presentation.artworkFrames[.wideCover] else { return nil }
            let insets = proxy.safeAreaInsets
            let layout = WideNowPlayingLayout(width: proxy.size.width)
            frame.rect = frame.rect.offsetBy(
                dx: insets.leading + layout.centeredPlaybackLeading,
                dy: insets.top + presentation.dragOffset
            )
            return frame
        }
        if presentation.artworkLocation == .queue,
           let header = presentation.queueHeaderFrame,
           let viewport = presentation.queueViewportFrame {
            return PlayerArtworkFrame(
                rect: CGRect(
                    x: viewport.minX + header.minX,
                    y: viewport.minY + header.midY - 32 + presentation.dragOffset,
                    width: 64, height: 64
                ),
                cornerRadius: 8,
                shadowRadius: 10
            )
        }
        guard var expanded = presentation.artworkFrames[
                  presentation.artworkLocation == .queue ? .header : presentation.artworkLocation
              ] else {
            return nil
        }
        // During a pan the cover stays attached to the expanded surface.
        // Only committing dismissal changes its destination to the pill.
        expanded.rect = expanded.rect.offsetBy(dx: 0, dy: presentation.dragOffset)
        return expanded
    }
}

/// Renders the shared cover art using a single animatable placement so frame,
/// position, corner radius, shadow, and wide-layout offset interpolate together
/// without hitching or jumping at transition boundaries.
private struct SharedArtworkLayer: View {
    let geometry: PlayerArtworkFrame?
    let appliesWideOffset: Bool
    let viewport: CGRect
    let opacity: Double
    @Environment(\.widePlaybackOffset) private var widePlaybackOffset

    var body: some View {
        let baseRect = geometry?.rect ?? .zero
        let resolvedRect = appliesWideOffset
            ? baseRect.offsetBy(dx: widePlaybackOffset, dy: 0) : baseRect
        PlayerArtwork(cornerRadius: 0, size: .large)
            .modifier(PlayerArtworkPlacement(
                rect: resolvedRect,
                cornerRadius: geometry?.cornerRadius ?? 0,
                shadowRadius: geometry?.shadowRadius ?? 0
            ))
            // Keep one animatable mask throughout the transition. Replacing
            // Rectangle/EdgeFade branches invalidates the artwork's render
            // subtree; omitting the mask lets queue scrolling paint over the
            // transport controls. This mask follows the same geometry clock.
            .clipShape(PlayerSurfaceShape(frame: viewport, cornerRadius: 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .opacity(opacity)
            .animation(nil, value: opacity)
    }
}

nonisolated private struct PlayerArtworkPlacement: ViewModifier, Animatable {
    var rect: CGRect
    var cornerRadius: CGFloat
    var shadowRadius: CGFloat

    var animatableData: AnimatablePair<CGRect.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(rect.animatableData, AnimatablePair(cornerRadius, shadowRadius)) }
        set {
            rect.animatableData = newValue.first
            cornerRadius = newValue.second.first
            shadowRadius = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: max(rect.width, 0), height: max(rect.height, 0))
            .clipShape(RoundedRectangle(cornerRadius: max(cornerRadius, 0), style: .continuous))
            .shadow(
                color: .black.opacity(0.35),
                radius: max(shadowRadius, 0),
                y: max(shadowRadius, 0) / 2
            )
            .position(x: rect.midX, y: rect.midY)
    }
}

/// Moves the fullscreen content in lockstep with `PlayerSurfaceShape` without
/// re-animating `NowPlayingView`'s internal layout probes or `List`.
nonisolated private struct PlayerContentOffset: ViewModifier, Animatable {
    var x: CGFloat
    var y: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set {
            x = newValue.first
            y = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content.offset(x: x, y: y)
    }
}

/// Keeps the expanded player opaque through most of a drag or collapse,
/// fading only in the final stretch as it docks into the bar.
nonisolated private struct LateFadeOpacity: ViewModifier, Animatable {
    var progress: Double
    var fadeStart: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let opacity = fadeStart > 0 ? min(max(progress / fadeStart, 0), 1) : progress
        content.opacity(opacity)
    }
}

/// The same mask encloses the background, both control layouts, and cover.
/// Its bounds stay full-width during a pan and morph only after release.
nonisolated private struct PlayerSurfaceShape: Shape {
    var frame: CGRect
    var cornerRadius: CGFloat

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { AnimatablePair(frame.animatableData, cornerRadius) }
        set {
            frame.animatableData = newValue.first
            cornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let effectiveRadius = frame.minY <= 0 ? 0 : cornerRadius
        return RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous).path(in: frame)
    }
}

/// A stationary, full-viewport probe, so dragging the player cannot change
/// its baseline. UIKit resolves screen/window corners without device tables
/// or private display properties, and invalidates layout when they change.
private struct PlayerViewportCornerReader: UIViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> CornerView {
        CornerView(onChange: onChange)
    }

    func updateUIView(_ view: CornerView, context: Context) {
        view.onChange = onChange
    }

    final class CornerView: UIView {
        var onChange: (CGFloat) -> Void
        private var lastRadius: CGFloat?

        init(onChange: @escaping (CGFloat) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            if #available(iOS 26, *) {
                cornerConfiguration = .uniformCorners(radius: .containerConcentric())
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, !bounds.isEmpty else { return }
            let radius: CGFloat
            if #available(iOS 26, *) { radius = effectiveRadius(corner: .allCorners) }
            else { radius = 0 } // Older systems use the existing 0...32pt dismissal mask.
            guard radius != lastRadius else { return }
            lastRadius = radius
            // Do not mutate SwiftUI state from UIKit's layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.lastRadius == radius else { return }
                self.onChange(radius)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }
    }
}

extension View {
    func nowPlayingPresentation(_ presentation: PlayerPresentationState) -> some View {
        modifier(NowPlayingPresentation(presentation: presentation))
    }
}

/// iOS 16 has no withAnimation completion callback. Observe the actual animation
/// endpoint instead of guessing a delay, preserving interruption/revision guards.
nonisolated private struct LegacyPlayerTransitionCompletion: AnimatableModifier {
    let target: CGFloat
    let revision: UUID?
    let completion: @MainActor (UUID) -> Void
    var animatableData: CGFloat {
        didSet {
            guard animatableData == target, let revision else { return }
            if #available(iOS 17, *) { return }
            let completion = completion
            DispatchQueue.main.async { completion(revision) }
        }
    }

    init(progress: CGFloat, revision: UUID?, completion: @escaping @MainActor (UUID) -> Void) {
        target = progress
        animatableData = progress
        self.revision = revision
        self.completion = completion
    }

    func body(content: Content) -> some View { content }
}

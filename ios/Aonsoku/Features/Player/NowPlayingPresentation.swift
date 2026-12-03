import AonsokuKit
import Perception
import SwiftUI
#if os(iOS)
import UIKit
#endif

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

enum PlayerPanel: String, Hashable {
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

nonisolated struct PlayerArtworkFrame: Equatable, Animatable {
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

/// Presents the compact bar and the full-window player over the active page.
private struct NowPlayingPresentation: ViewModifier {
    #if os(iOS)
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let presentation: PlayerPresentationState
    @AppStorage("player.landscapePanel") private var storedLandscapePanel = ""
    @State private var hasOpened = false
    @State private var palette: ArtworkPalette?
    @State private var isExpanded = false
    @State private var barHover: PlayerBarHover = .none
    @State private var artworkTransition: ArtworkTransition?
    #if os(iOS)
    @State private var viewportCornerRadius: CGFloat = 0
    @State private var playerWindowGeometry: PlayerWindowGeometry?
    @State private var transitionProgress: CGFloat = 0
    @State private var isPadBarMenuPresented = false
    #endif

    private struct ArtworkTransition {
        let id = UUID()
        let accessory: PlayerAccessoryLayout
        let hidesArtwork: Bool
    }

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .allowsHitTesting(!blocksPageInteraction)
                .accessibilityHidden(blocksPageInteraction)
                .overlay {
                    WithPerceptionTracking {
                        GeometryReader { proxy in
                            WithPerceptionTracking {
                                let insets = proxy.safeAreaInsets
                                let viewport = playerViewport(in: proxy)
                                let full = CGRect(origin: .zero, size: viewport.size)
                                let isLandscape = viewport.contentSize.width > viewport.contentSize.height
                                let landscapePanel = isLandscape && isExpanded && !player.isRadio
                                    ? (presentation.panel?.rawValue ?? "") : nil
                                Group {
                                    #if os(macOS)
                                    slidingPlayer(in: proxy, full: full)
                                    #else
                                    morphingPlayer(in: proxy, full: full)
                                    #endif
                                }
                                .environment(\.nowPlayingPalette, palette)
                                #if os(iOS)
                                .opacity(router.isNowPlayingPresented || presentation.accessory != nil ? 1 : 0)
                                .appOnChange(of: canShowPadBarMenu) { _, canShow in
                                    if !canShow { isPadBarMenuPresented = false }
                                }
                                .appOnChange(of: viewport.usesWindowGeometry) { _, usesWindowGeometry in
                                    if let window = playerWindowGeometry {
                                        NativeLogger.shared.debug(
                                            "usingWindowGeometry=\(usesWindowGeometry) "
                                                + "proxySize=\(proxy.size) windowBounds=\(window.size) "
                                                + "sceneLandscape=\(window.orientation.isLandscape)",
                                            source: "NowPlayingLayout"
                                        )
                                    }
                                }
                                #endif
                                .offset(x: -insets.leading, y: -insets.top)
                                .appOnChange(of: router.isNowPlayingPresented, initial: true) { _, expanded in
                                    if expanded && !hasOpened {
                                        hasOpened = true
                                        if isLandscape && !player.isRadio && presentation.panel == nil {
                                            presentation.panel = PlayerPanel(rawValue: storedLandscapePanel)
                                        }
                                    }
                                    transition(to: expanded, in: proxy)
                                }
                                .appOnChange(of: landscapePanel) { _, panel in
                                    if let panel { storedLandscapePanel = panel }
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

    private var blocksPageInteraction: Bool {
        #if os(iOS)
        return router.isNowPlayingPresented || (isPadBarMenuPresented && canShowPadBarMenu)
        #else
        return router.isNowPlayingPresented
        #endif
    }

    #if os(macOS)
    private func slidingPlayer(in proxy: GeometryProxy, full: CGRect) -> some View {
        let accessory = artworkTransition?.accessory ?? compactLayout(in: proxy)
        let pill = accessory.frame
        let pillRadius = pill.height / 2
        let isPresented = router.isNowPlayingPresented
        let showsBar = presentation.accessory != nil
        let surface = isExpanded || reduceMotion ? full : full.offsetBy(dx: 0, dy: full.height)
        return ZStack(alignment: .topLeading) {
            accessoryGlass(surfaceSize: pill.size, accessory: accessory, cornerRadius: pillRadius)
                .scaleEffect(isExpanded && !reduceMotion ? 0.96 : 1)
                .offset(y: isExpanded && !reduceMotion ? 8 : 0)
                .opacity(showsBar && !isExpanded ? 1 : 0)
                .position(x: pill.midX, y: pill.midY)
                .contentShape(PlayerSurfaceShape(frame: pill, cornerRadius: pillRadius))
                .allowsHitTesting(showsBar && !isPresented)
                .accessibilityHidden(!showsBar || isPresented)

            ZStack(alignment: .topLeading) {
                NowPlayingBackground()
                    .frame(width: full.width, height: full.height)
                expandedPage(in: proxy, full: full)
                    .compositingGroup()
                    .modifier(MacExpandedContentTransition(
                        progress: isExpanded ? 1 : 0,
                        reduceMotion: reduceMotion
                    ))
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .clipShape(PlayerSurfaceShape(frame: surface, cornerRadius: 0))
            .opacity(reduceMotion ? (isExpanded ? 1 : 0) : 1)
            .allowsHitTesting(isPresented)
            .accessibilityHidden(!isPresented)

            sharedArtwork(in: proxy, accessory: accessory, expanded: isExpanded)
        }
        .modifier(WidePlaybackMotion(offset: widePlaybackOffset(in: proxy)))
        .animation(
            WideNowPlayingLayout.slideAnimation(reduceMotion: reduceMotion),
            value: presentation.isWidePanelOpen
        )
        .frame(width: full.width, height: full.height, alignment: .topLeading)
        .coordinateSpace(name: PlayerArtworkLocation.containerCoordinateSpace)
    }
    #else
    private func morphingPlayer(in proxy: GeometryProxy, full: CGRect) -> some View {
        let accessory = artworkTransition?.accessory ?? compactLayout(in: proxy)
        // The iPad bar's slot reports the whole capsule; the native accessory
        // reports the mini player's content.
        let pill = accessory.style == .bar ? accessory.frame : accessory.frame.insetBy(dx: 0, dy: -6)
        let isBarCovered = !isExpanded && accessory.isCovered
        let surface = isExpanded ? full.offsetBy(dx: 0, dy: presentation.dragOffset) : pill
        let radius = isExpanded ? expandedRadius : pill.height / 2
        let shape = PlayerSurfaceShape(frame: surface, cornerRadius: radius)
        let showsPadBarMenu = isPadBarMenuPresented && canShowPadBarMenu
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                NowPlayingBackground()
                    .frame(width: full.width, height: full.height)
                expandedPage(in: proxy, full: full)
                    .modifier(PlayerContentOffset(x: surface.midX - full.midX, y: surface.minY))
                    .allowsHitTesting(router.isNowPlayingPresented)
                    .accessibilityHidden(!router.isNowPlayingPresented)
            }
            // Flatten the opaque pinned headers with the page before fading
            // toward the glass, so the headers cannot show as solid rectangles.
            .compositingGroup()
            .modifier(LateFadeOpacity(progress: expandedContentOpacity(viewportHeight: full.height), fadeStart: 0.3))
            sharedArtwork(in: proxy, accessory: accessory, expanded: isExpanded)
        }
        .modifier(WidePlaybackMotion(offset: widePlaybackOffset(in: proxy)))
        .animation(nil, value: playerViewport(in: proxy).contentSize)
        .animation(nil, value: presentation.usesWideLayout)
        .frame(width: full.width, height: full.height, alignment: .topLeading)
        .coordinateSpace(name: PlayerArtworkLocation.containerCoordinateSpace)
        .clipShape(shape)
        .background {
            WithPerceptionTracking {
                accessoryGlass(surfaceSize: surface.size, accessory: accessory, cornerRadius: radius)
                    .position(x: surface.midX, y: surface.midY)
                    .clipShape(PlayerSurfaceShape(
                        frame: isExpanded || artworkTransition != nil ? surface : full.insetBy(dx: -100, dy: -100),
                        cornerRadius: isExpanded || artworkTransition != nil ? radius : 0
                    ))
                    .allowsHitTesting(!router.isNowPlayingPresented)
                    .accessibilityHidden(router.isNowPlayingPresented || isBarCovered)
            }
        }
        .modifier(PlayerSurfaceMenu(
            frame: surface, viewportSize: full.size, cornerRadius: radius,
            menu: surfaceMenu(for: accessory), app: app, router: router
        ))
        .modifier(LegacyPlayerTransitionCompletion(
            progress: transitionProgress, revision: artworkTransition?.id,
            completion: finishTransition
        ))
        .contentShape(shape)
        // Let the sidebar and page receive touches while the bar is covered.
        .allowsHitTesting(!isBarCovered && !showsPadBarMenu)
        .accessibilityHidden(showsPadBarMenu)
        .playerDismissGesture(
            presentation: presentation,
            isEnabled: router.isNowPlayingPresented && router.sheet == nil
        ) { dismiss in
            if dismiss {
                // Keep the final drag offset until transition() captures the source geometry.
                router.isNowPlayingPresented = false
            } else {
                withAnimation(presentationAnimation) { presentation.dragOffset = 0 }
            }
        }
        .background(alignment: .topLeading) {
            PlayerViewportCornerReader(
                onChange: { viewportCornerRadius = $0 },
                onWindowGeometryChange: { playerWindowGeometry = $0 }
            )
                .frame(width: full.width, height: full.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlayPreferenceValue(PadPlayerMoreAnchor.self) { anchor in
            if showsPadBarMenu, let anchor {
                GeometryReader { geometry in
                    PadPlayerMoreMenu(
                        viewportWidth: geometry.size.width,
                        barTop: pill.minY,
                        buttonCenterX: geometry[anchor].midX,
                        insets: playerViewport(in: proxy).insets
                    ) {
                        isPadBarMenuPresented = false
                    }
                }
            }
        }
    }

    private var canShowPadBarMenu: Bool {
        guard let accessory = presentation.accessory else { return false }
        return accessory.style == .bar && !accessory.isCovered && !isExpanded
            && artworkTransition == nil && !router.isNowPlayingPresented && router.sheet == nil
            && player.hasMedia && scenePhase == .active
    }

    private func surfaceMenu(for accessory: PlayerAccessoryLayout) -> PlayerSurfaceMenu.Items? {
        guard presentation.accessory != nil, !router.isNowPlayingPresented,
              !isExpanded, artworkTransition == nil, !accessory.isCovered else { return nil }
        if accessory.style == .bar { return player.hasMedia ? .nowPlaying : nil }
        return player.currentSong.map { .song($0) }
    }
    #endif

    private func expandedPage(in proxy: GeometryProxy, full: CGRect) -> some View {
        NowPlayingView()
            .playerMarqueeVisible(router.isNowPlayingPresented)
            .padding(playerViewport(in: proxy).insets)
            .frame(width: full.width, height: full.height)
            .coordinateSpace(name: PlayerArtworkLocation.coordinateSpace)
            // Keep intermediate layout frames from becoming artwork destinations.
            .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private func accessoryGlass(
        surfaceSize: CGSize, accessory: PlayerAccessoryLayout, cornerRadius: CGFloat
    ) -> some View {
        let accessorySize = accessory.frame.size
        let usesBar = accessory.style == .bar
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let backdrop = Color.clear.frame(width: surfaceSize.width, height: surfaceSize.height)
        let controls = Group {
            if usesBar {
                let scale = PadPlayerBarLayout.scale
                let layout = PadPlayerBarLayout(width: accessorySize.width / scale)
                Group {
                    #if os(macOS)
                    PadPlayerBar(layout: layout, allowsHover: allowsBarHover(accessory), hover: $barHover)
                    #else
                    PadPlayerBar(layout: layout) {
                        if canShowPadBarMenu { isPadBarMenuPresented = true }
                    }
                    #endif
                }
                .frame(width: layout.width, height: PadPlayerBarLayout.height)
                .scaleEffect(scale)
                .frame(width: accessorySize.width, height: accessorySize.height)
            } else {
                MiniPlayer(compactProgress: accessory.compactProgress)
                    .frame(width: accessorySize.width, height: accessorySize.height)
                    .padding(.top, 6)
            }
        }
        .playerMarqueeVisible(!router.isNowPlayingPresented && !accessory.isCovered)
        #if os(iOS)
        .offset(y: isExpanded ? 8 : 0)
        .scaleEffect(isExpanded ? 0.94 : 1.0)
        .opacity(isExpanded ? 0 : 1)
        #endif

        if usesBar {
            // The More button has its own menu and keeps the capsule in place.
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

    private func transition(to expanded: Bool, in proxy: GeometryProxy) {
        guard expanded != isExpanded else { return }
        if expanded, presentation.panel == .queue {
            presentation.prepareQueueForPresentation?()
        }
        #if os(macOS)
        let snapshot = ArtworkTransition(
            accessory: compactLayout(in: proxy), hidesArtwork: false
        )
        let changes = {
            artworkTransition = snapshot
            isExpanded = expanded
            presentation.isExpanded = expanded
        }
        withAnimation(presentationAnimation, completionCriteria: .logicallyComplete, changes) {
            finishTransition(snapshot.id)
        }
        #else
        let hidesArtwork = !expanded && presentation.artworkLocation == .queue
            && (!presentation.isQueueHeaderVisible
                || expandedArtworkFrame(in: proxy).map {
                    !$0.rect.intersects(expandedArtworkViewport(in: proxy))
                } == true)
        let snapshot = ArtworkTransition(
            accessory: compactLayout(in: proxy), hidesArtwork: hidesArtwork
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
        #endif
    }

    private func finishTransition(_ revision: UUID) {
        // An interrupted opening/closing owns a newer accessory snapshot.
        guard artworkTransition?.id == revision else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { artworkTransition = nil }
    }

    #if os(iOS)

    private var expandedRadius: CGFloat {
        viewportCornerRadius > 0 ? viewportCornerRadius : 32
    }

    private func expandedContentOpacity(viewportHeight: CGFloat) -> Double {
        guard isExpanded else { return 0 }
        return Double(1 - min(presentation.dragOffset / max(viewportHeight, 1), 1))
    }
    #endif

    private var coverArtId: String? {
        player.currentSong?.coverArtId(preferAlbum: settings.settings.playback.useAlbumCoverForSongs)
    }

    private var presentationAnimation: Animation {
        PlayerPresentationState.panelAnimation(reduceMotion: reduceMotion)
    }

    private func compactLayout(in proxy: GeometryProxy) -> PlayerAccessoryLayout {
        guard var accessory = presentation.accessory else {
            return PlayerAccessoryLayout(
                frame: CGRect(x: 20, y: proxy.size.height - 100, width: max(proxy.size.width - 40, 0), height: 36),
                compactProgress: 0
            )
        }
        let origin = proxy.frame(in: .global).origin
        accessory.frame = accessory.frame.offsetBy(
            dx: proxy.safeAreaInsets.leading - origin.x,
            dy: proxy.safeAreaInsets.top - origin.y
        )
        // Move the entire capsule, including its artwork and mask, out of the
        // window while a floating iPad sidebar covers its slot.
        if accessory.isCovered {
            let bottom = fullArtworkViewport(in: proxy).maxY + 16
            accessory.frame.origin.y = max(accessory.frame.minY, bottom)
        }
        return accessory
    }

    private func sharedArtwork(
        in proxy: GeometryProxy, accessory: PlayerAccessoryLayout, expanded: Bool
    ) -> some View {
        let expandedFrame = expanded ? expandedArtworkFrame(in: proxy) : nil
        let geometry = expandedFrame ?? compactArtworkFrame(in: accessory)
        let location = presentation.artworkLocation
        #if os(macOS)
        let visible = expanded ? expandedFrame != nil : presentation.accessory != nil
        #else
        let visible = isArtworkVisible
        let isOpeningQueue = expanded && artworkTransition != nil && location == .queue
        #endif
        let allowsHover = !expanded && allowsBarHover(accessory)
        let hidesForScrubber = allowsHover && barHover == .scrubber
        return PlayerArtwork(cornerRadius: 0, size: .large)
            .overlay {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(.black.opacity(0.3))
                        .overlay {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: proxy.size.width * 0.45, weight: .semibold))
                                .rotationEffect(.degrees(90))
                                .foregroundStyle(.white)
                        }
                }
                .opacity(allowsHover && barHover == .artwork ? 1 : 0)
            }
            #if os(iOS)
            .background {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    PlayerArtworkPointerRegion(isEnabled: allowsHover) { isHovered in
                        barHover = isHovered ? .artwork : .none
                    }
                }
            }
            #endif
            .blur(radius: hidesForScrubber && !reduceMotion ? 3 : 0)
            .opacity(hidesForScrubber ? 0 : 1)
            .animation(PlayerBarHover.animation(reduceMotion: reduceMotion), value: barHover)
            .opacity(visible ? 1 : 0)
            .animation(nil, value: visible)
            .modifier(PlayerArtworkPlacement(
                frame: geometry,
                wideSlideFraction: expandedFrame != nil && location == .wideCover ? 1 : 0
            ))
            // Keep one animatable mask throughout the transition. Replacing
            // Rectangle/EdgeFade branches invalidates the artwork's render
            // subtree; omitting the mask lets queue scrolling paint over the
            // transport controls. This mask follows the same geometry clock.
            .clipShape(PlayerSurfaceShape(
                frame: expanded ? expandedArtworkViewport(in: proxy) : fullArtworkViewport(in: proxy),
                cornerRadius: 0
            ))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .appOnChange(of: allowsHover) {
                if !allowsHover { barHover = .none }
            }
            .animation(presentationAnimation, value: presentation.artworkLocation)
            .animation(presentationAnimation, value: presentation.artworkFrames[.cover])
            .animation(presentationAnimation, value: presentation.artworkFrames[.wideCover])
            .animation(presentationAnimation, value: presentation.artworkFrames[.header])
            #if os(iOS)
            // Opening directly to the queue can reset its native List after the
            // transition starts. Once settled, the artwork follows scrolling directly.
            .animation(presentationAnimation, value: isOpeningQueue ? presentation.queueHeaderFrame : nil)
            .animation(presentationAnimation, value: isOpeningQueue ? presentation.queueViewportFrame : nil)
            #endif
    }

    private func allowsBarHover(_ accessory: PlayerAccessoryLayout) -> Bool {
        guard artworkTransition == nil else { return false }
        return player.hasMedia && presentation.accessory != nil && !accessory.isCovered
            && !router.isNowPlayingPresented && !isExpanded
    }

    private func widePlaybackOffset(in proxy: GeometryProxy) -> CGFloat {
        WideNowPlayingLayout(width: playerViewport(in: proxy).contentSize.width)
            .playbackOffset(isSplit: presentation.isWidePanelOpen)
    }

    #if os(iOS)
    private var isArtworkVisible: Bool {
        if let artworkTransition { return !artworkTransition.hidesArtwork }
        return !isExpanded || presentation.artworkLocation != .queue
            || presentation.queueHeaderFrame == nil || presentation.isQueueHeaderVisible
    }
    #endif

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
        CGRect(origin: .zero, size: playerViewport(in: proxy).size)
    }

    private func playerViewport(in proxy: GeometryProxy) -> PlayerViewport {
        let insets = proxy.safeAreaInsets
        let size = CGSize(
            width: proxy.size.width + insets.leading + insets.trailing,
            height: proxy.size.height + insets.top + insets.bottom
        )
        #if os(iOS)
        // UIKit can keep the actual window landscape while the overlay receives
        // a portrait-sized proposal during scene restoration.
        if let window = playerWindowGeometry,
           size.width <= 0 || size.height <= 0 || (size.width > size.height) != (window.size.width > window.size.height) {
            return PlayerViewport(size: window.size, insets: window.insets, usesWindowGeometry: true)
        }
        #endif
        return PlayerViewport(size: size, insets: insets)
    }

    private func compactArtworkFrame(in accessory: PlayerAccessoryLayout) -> PlayerArtworkFrame {
        if accessory.style == .bar {
            return PlayerArtworkFrame(
                rect: PadPlayerBarLayout.artworkFrame(in: accessory.frame),
                cornerRadius: PadPlayerBarLayout.artworkCornerRadius * PadPlayerBarLayout.scale,
                shadowRadius: 0
            )
        }
        let layout = MiniPlayerLayout(compactProgress: accessory.compactProgress)
        return PlayerArtworkFrame(
            rect: layout.artworkFrame(in: accessory.frame),
            cornerRadius: MiniPlayerLayout.artworkCornerRadius,
            shadowRadius: 0
        )
    }

    private func expandedArtworkFrame(in proxy: GeometryProxy) -> PlayerArtworkFrame? {
        if presentation.artworkLocation == .wideCover {
            guard var frame = presentation.artworkFrames[.wideCover] else { return nil }
            let viewport = playerViewport(in: proxy)
            let layout = WideNowPlayingLayout(width: viewport.contentSize.width)
            frame.rect = frame.rect.offsetBy(
                dx: viewport.insets.leading + layout.centeredPlaybackLeading,
                dy: viewport.insets.top + presentation.dragOffset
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

/// The cover uses the same presentation transaction as the surface mask.
/// Resolve its entire rectangle before laying out the image on each frame.
nonisolated private struct PlayerArtworkPlacement: ViewModifier, Animatable {
    var frame: PlayerArtworkFrame
    var wideSlideFraction: CGFloat

    var animatableData: AnimatablePair<PlayerArtworkFrame.AnimatableData, CGFloat> {
        get { AnimatablePair(frame.animatableData, wideSlideFraction) }
        set {
            frame.animatableData = newValue.first
            wideSlideFraction = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: max(frame.rect.width, 0), height: max(frame.rect.height, 0))
            .clipShape(RoundedRectangle(cornerRadius: max(frame.cornerRadius, 0), style: .continuous))
            .shadow(
                color: .black.opacity(0.35),
                radius: max(frame.shadowRadius, 0),
                y: max(frame.shadowRadius, 0) / 2
            )
            .modifier(WidePlaybackSlide(fraction: wideSlideFraction))
            .position(x: frame.rect.midX, y: frame.rect.midY)
            .transaction { $0.animation = nil }
    }
}

#if os(iOS)
/// Give UIKit a capsule-sized menu source containing the glass, controls, and
/// shared artwork. Keep their viewport coordinates and restore the layout
/// outside the menu so the full-screen player can use the same view tree.
nonisolated private struct PlayerSurfaceMenu: ViewModifier, Animatable {
    enum Items {
        case song(Song)
        case nowPlaying
    }

    var frame: CGRect
    let viewportSize: CGSize
    var cornerRadius: CGFloat
    let menu: Items?
    let app: AppModel
    let router: Router

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { AnimatablePair(frame.animatableData, cornerRadius) }
        set {
            frame.animatableData = newValue.first
            cornerRadius = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let radius = frame.minY <= 0 ? 0 : max(cornerRadius, 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .offset(x: -frame.minX, y: -frame.minY)
            .frame(width: max(frame.width, 0), height: max(frame.height, 0), alignment: .topLeading)
            .contentShape([.interaction, .contextMenuPreview], shape)
            .contextMenu {
                if let menu {
                    switch menu {
                    case .song(let song): SongMenuItems(song: song)
                    case .nowPlaying: NowPlayingMenuItems()
                    }
                }
            } preview: {
                if menu != nil {
                    // UIKit hosts the custom preview outside the player view tree.
                    PlayerMenuPreview().appEnvironment(app, router: router)
                }
            }
            .offset(x: frame.minX, y: frame.minY)
            .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
    }
}

private struct PlayerMenuPreview: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                PlayerArtwork(cornerRadius: 8, size: .large)
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(NowPlayingText.title(player, t))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let subtitle = NowPlayingText.subtitle(player, t) {
                        metadata(subtitle)
                    }
                    if let album = player.currentSong?.album, !album.isEmpty {
                        metadata(album)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(width: 272)
            .background(Color(uiColor: .secondarySystemBackground))
        }
    }

    private func metadata(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// The shared artwork does not receive hits. Observe pointer and Pencil
/// hover in its window and use the artwork's own bounds as the region.
private struct PlayerArtworkPointerRegion: UIViewRepresentable {
    let isEnabled: Bool
    let onChange: (Bool) -> Void

    func makeUIView(context: Context) -> RegionView { RegionView() }

    func updateUIView(_ view: RegionView, context: Context) {
        view.onChange = isEnabled ? onChange : nil
        if !isEnabled { view.isHovered = false }
        view.hover.isEnabled = isEnabled
    }

    static func dismantleUIView(_ view: RegionView, coordinator: ()) {
        view.onChange = nil
        view.hover.view?.removeGestureRecognizer(view.hover)
    }

    final class RegionView: UIView, UIGestureRecognizerDelegate {
        var onChange: ((Bool) -> Void)?
        var isHovered = false
        lazy var hover: UIHoverGestureRecognizer = {
            let gesture = UIHoverGestureRecognizer(target: self, action: #selector(pointerMoved(_:)))
            gesture.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            return gesture
        }()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard hover.view !== window else { return }
            hover.view?.removeGestureRecognizer(hover)
            window?.addGestureRecognizer(hover)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        @objc private func pointerMoved(_ gesture: UIHoverGestureRecognizer) {
            guard let onChange else { return }
            let isActive = gesture.state == .began || gesture.state == .changed
            let isInside = isActive && bounds.contains(gesture.location(in: self))
            guard isInside != isHovered else { return }
            isHovered = isInside
            onChange(isInside)
        }
    }
}
#endif

#if os(macOS)
/// Animates the expanded player's content in and out on macOS without
/// re-animating `NowPlayingView`'s internal layout probes or AppKit lists.
nonisolated private struct MacExpandedContentTransition: ViewModifier, Animatable {
    var progress: CGFloat
    var reduceMotion: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(max(progress, 0), 1)
        let opacity = reduceMotion
            ? Double(clamped)
            : Double(min(max((clamped - 0.15) / 0.85, 0), 1))
        let offsetY: CGFloat = reduceMotion ? 0 : (1 - clamped) * 44
        let scale: CGFloat = reduceMotion ? 1 : 0.96 + 0.04 * clamped
        content
            .scaleEffect(scale, anchor: .center)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}
#endif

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

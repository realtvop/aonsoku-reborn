import AonsokuKit
import Perception
import SwiftUI
#if os(iOS)
import UIKit
#endif

enum PlayerBarHover {
    case none
    case artwork
    case scrubber

    static func animation(reduceMotion: Bool) -> Animation {
        .easeInOut(duration: reduceMotion ? 0.12 : 0.2)
    }
}

// MARK: - Layout

/// Geometry of the iPad's floating player bar. The bar and the presentation
/// host share these numbers, so the persistent cover lands exactly on the
/// bar's thumbnail without measuring a view that is scaled while expanded.
nonisolated struct PadPlayerBarLayout: Equatable {
    static let height: CGFloat = 68
    static let topPadding: CGFloat = 16
    static let horizontalPadding: CGFloat = 16
    static let clusterSpacing: CGFloat = 14
    #if os(macOS)
    static let scale: CGFloat = 0.85
    static let artworkSide: CGFloat = 40
    #else
    static let scale: CGFloat = 1
    static let artworkSide: CGFloat = 48
    #endif
    static let artworkCornerRadius: CGFloat = 10
    static let actionWidth: CGFloat = 40
    static let actionSpacing: CGFloat = 2
    static let transportSpacing: CGFloat = 2
    static let modeButtonWidth: CGFloat = 36
    static let skipButtonWidth: CGFloat = 44
    static let playButtonWidth: CGFloat = 52

    static func bottomPadding(hasBottomInset: Bool) -> CGFloat {
        hasBottomInset ? 4 : 12
    }

    static func reservedHeight(hasBottomInset: Bool) -> CGFloat {
        reservedHeight(bottomPadding: bottomPadding(hasBottomInset: hasBottomInset))
    }

    static func reservedHeight(bottomPadding: CGFloat) -> CGFloat {
        height + topPadding + bottomPadding
    }

    var width: CGFloat

    /// Give the bar more of the content column while the sidebar is docked.
    static func width(inColumn column: CGFloat, isSidebarDocked: Bool) -> CGFloat {
        let fraction: CGFloat = isSidebarDocked ? 0.85 : 0.64
        let minimum: CGFloat = isSidebarDocked ? 660 : 600
        let preferred = min(max(column * fraction, minimum), 900)
        return max(min(preferred, column - 32), 0)
    }

    /// Shuffle and Repeat beside the transport.
    var showsModeButtons: Bool { width >= 560 }
    /// Favorite and Devices join More, Lyrics and Queue.
    var showsSecondaryActions: Bool { width >= 660 }
    /// Shuffle 36, Previous 44, Play 52, Next 44, Repeat 36, with 2pt spacing.
    var transportWidth: CGFloat {
        let core = Self.skipButtonWidth * 2 + Self.playButtonWidth + Self.transportSpacing * 2
        guard showsModeButtons else { return core }
        return core + (Self.modeButtonWidth + Self.transportSpacing) * 2
    }

    /// The thumbnail inside a bar placed at `bar`.
    static func artworkFrame(in bar: CGRect) -> CGRect {
        let layout = Self(width: bar.width / scale)
        let leading = (horizontalPadding + layout.transportWidth + clusterSpacing) * scale
        let side = artworkSide * scale
        return CGRect(
            x: bar.minX + leading,
            y: bar.midY - side / 2,
            width: side,
            height: side
        )
    }
}

// MARK: - Bar

/// The player on iPad, floating over the page as in Apple Music: Shuffle,
/// the transport and Repeat; the song's artwork and metadata; then
/// Favorite, More, Lyrics, Queue and Devices. Play is a plain primary-colored
/// Play/Pause symbol and active modes carry the web player's dot.
/// Tapping the song opens Now Playing; Lyrics and Queue open it on that page.
struct PadPlayerBar: View {
    let layout: PadPlayerBarLayout
    #if os(macOS)
    let allowsHover: Bool
    @Binding var hover: PlayerBarHover
    @State private var pointerLocation: CGPoint?
    @State private var isScrubbing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 14

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(PlayerPresentationState.self) private var presentation

    private var trackSwipe = PlayerTrackSwipe()

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 0) {
                transport
                    .frame(width: layout.transportWidth)
                    .padding(.trailing, PadPlayerBarLayout.clusterSpacing)
                #if os(macOS)
                macTrackControls
                    .padding(.trailing, PadPlayerBarLayout.actionSpacing)
                panelActions
                #else
                track
                    .padding(.trailing, PadPlayerBarLayout.clusterSpacing)
                HStack(spacing: PadPlayerBarLayout.actionSpacing) {
                    trackActions
                    panelActions
                }
                #endif
            }
            .padding(.horizontal, PadPlayerBarLayout.horizontalPadding)
            .frame(height: PadPlayerBarLayout.height)
            .foregroundStyle(.primary)
            .accessibilityElement(children: .contain)
        }
    }

    #if os(macOS)
    private var canScrub: Bool {
        player.currentSong != nil && !player.isRadio && player.clock.duration > 0
    }

    private var macTrackControls: some View {
        let showsScrubber = allowsHover && canScrub && hover == .scrubber
        return HStack(spacing: PadPlayerBarLayout.clusterSpacing) {
            track
            trackActions
        }
        .blur(radius: showsScrubber && !reduceMotion ? 3 : 0)
        .opacity(showsScrubber ? 0 : 1)
        .allowsHitTesting(!showsScrubber)
        .accessibilityHidden(showsScrubber)
        .overlay(alignment: .bottom) {
            if canScrub {
                MacMiniPlayerProgress(isExpanded: showsScrubber, isScrubbing: $isScrubbing)
                    .id(player.currentSong?.id)
                    .id(player.target)
            }
        }
        .contentShape(.rect)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointerLocation = location
            case .ended: pointerLocation = nil
            }
            updateHover()
        }
        .onChange(of: isScrubbing) { updateHover() }
        .onChange(of: canScrub) { updateHover() }
        .onChange(of: allowsHover) {
            if !allowsHover { pointerLocation = nil }
            updateHover()
        }
        .animation(PlayerBarHover.animation(reduceMotion: reduceMotion), value: showsScrubber)
    }

    private func updateHover() {
        guard allowsHover else {
            hover = .none
            return
        }
        if isScrubbing && canScrub { return }
        guard let pointerLocation else {
            hover = .none
            return
        }
        let height = PadPlayerBarLayout.height
        let artworkSide = PadPlayerBarLayout.artworkSide
        let artwork = CGRect(x: 0, y: (height - artworkSide) / 2, width: artworkSide, height: artworkSide)
        if canScrub && hover == .scrubber {
            return
        }
        if player.hasMedia && artwork.contains(pointerLocation) {
            hover = .artwork
        } else if canScrub && pointerLocation.y >= height - 13 {
            hover = .scrubber
        } else {
            hover = .none
        }
    }
    #endif

    // MARK: Transport

    private var transport: some View {
        HStack(spacing: PadPlayerBarLayout.transportSpacing) {
            if layout.showsModeButtons {
                PlaybackModeButton(
                    mode: .shuffle,
                    width: PadPlayerBarLayout.modeButtonWidth,
                    symbolSize: 13,
                    dotSize: 3.5,
                    dotOffsetY: -7.5
                )
                    .buttonStyle(PadBarButtonStyle())
            }
            PadBarButton(
                symbol: "backward.fill", label: t("player.tooltips.previous"),
                width: PadPlayerBarLayout.skipButtonWidth, size: 19
            ) {
                player.previous()
            }
            playButton
            PadBarButton(
                symbol: "forward.fill", label: t("player.tooltips.next"),
                width: PadPlayerBarLayout.skipButtonWidth, size: 19
            ) {
                player.next()
            }
            if layout.showsModeButtons {
                PlaybackModeButton(
                    mode: .repeat,
                    width: PadPlayerBarLayout.modeButtonWidth,
                    symbolSize: 13,
                    dotSize: 3.5,
                    dotOffsetY: -7.5
                )
                    .buttonStyle(PadBarButtonStyle())
            }
        }
        .disabled(!player.hasMedia)
    }

    private var playButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.primary)
                .contentTransition(.identity)
                // The play triangle's visual center sits right of its frame's.
                .offset(x: player.isPlaying ? 0 : 2)
                .animation(nil, value: player.isPlaying)
                .frame(width: PadPlayerBarLayout.playButtonWidth, height: 52)
                .contentShape([.interaction, .hoverEffect], Circle())
        }
        .buttonStyle(PadBarButtonStyle(pressedScale: 0.9))
        .hoverEffect(.highlight)
        .overlay(alignment: .topTrailing) {
            WithPerceptionTracking {
                PlayerBufferingIndicator()
                    .offset(x: -1, y: 1)
            }
        }
        .accessibilityLabel(t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
        .help(t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
    }

    // MARK: Song

    private var track: some View {
        let songArea = HStack(spacing: 12) {
            Color.clear
                .frame(width: PadPlayerBarLayout.artworkSide, height: PadPlayerBarLayout.artworkSide)
            trackSwipe.titles(height: PadPlayerBarLayout.height, metadata: metadata)
        }
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture {
            openNowPlaying()
        }

        return trackSwipe.attach(to: songArea)
        #if os(macOS)
            .contextMenu {
                WithPerceptionTracking {
                    if player.hasMedia {
                        NowPlayingMenuItems()
                    }
                }
            }
        #endif
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                openNowPlaying()
            }
            .accessibilityAction(named: t("fullscreen.switchButton")) {
                openNowPlaying()
            }
    }

    private func metadata(_ metadata: PlayerTrackMetadata, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MarqueeText(text: metadata.title, respectsReduceMotion: false, isActive: isActive)
                .font(.system(size: min(titleSize, 19), weight: .semibold))
            subtitle(metadata.subtitle, isActive: isActive)
                .font(.system(size: min(subtitleSize, 17)))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The artist, the controlled device, or Radio; a moon while the sleep
    /// timer runs.
    private func subtitle(_ subtitle: PlayerTrackMetadata.Subtitle?, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            if player.sleepTimer.isActive {
                Image(systemName: "moon.zzz.fill")
                    .accessibilityLabel(t("player.sleepTimer.title"))
            }
            switch subtitle {
            case .device(let deviceName):
                Image(systemName: "hifispeaker.fill")
                    .accessibilityHidden(true)
                MarqueeText(text: deviceName, respectsReduceMotion: false, isActive: isActive, layerColor: .secondary)
            case .text(let text):
                MarqueeText(text: text, respectsReduceMotion: false, isActive: isActive, layerColor: .secondary)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: Actions

    private var trackActions: some View {
        HStack(spacing: PadPlayerBarLayout.actionSpacing) {
            if layout.showsSecondaryActions, let song = player.currentSong {
                PadFavoriteButton(songId: song.id)
            }
            moreMenu
        }
    }

    private var panelActions: some View {
        HStack(spacing: PadPlayerBarLayout.actionSpacing) {
            PadBarButton(symbol: "quote.bubble", label: t("fullscreen.lyrics")) {
                open(.lyrics)
            }
            .disabled(!player.hasMedia || player.isRadio)
            PadBarButton(symbol: "list.bullet", label: t("fullscreen.queue")) {
                open(.queue)
            }
            .disabled(!player.hasMedia || player.isRadio)
            if layout.showsSecondaryActions || player.target.isRemote {
                devicesButton
            }
        }
    }

    @ViewBuilder
    private var moreMenu: some View {
        let optionsLabel = t("playlist.buttons.options", ["name": NowPlayingText.title(player, t)])
        #if os(macOS)
        Menu {
            NowPlayingMenuItems()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PadPlayerBarLayout.actionWidth, height: 44)
                .contentShape([.interaction, .hoverEffect], Circle())
        }
        .appButtonMenu()
        .buttonStyle(PadBarButtonStyle())
        .hoverEffect(.highlight)
        .disabled(!player.hasMedia)
        .accessibilityLabel(optionsLabel)
        .help(optionsLabel)
        #else
        PadBarMoreMenuButton(label: optionsLabel, isEnabled: player.hasMedia)
            .frame(width: PadPlayerBarLayout.actionWidth, height: 44)
        #endif
    }

    private var devicesButton: some View {
        let isRemote = player.target.isRemote
        return PadBarButton(
            symbol: isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod",
            label: t("settings.crossDevice.title"),
            size: 16,
            foreground: isRemote ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)
        ) {
            router.present(.devices)
        }
    }

    private func openNowPlaying() {
        guard player.hasMedia else { return }
        router.presentNowPlaying()
    }

    /// Opens Now Playing on lyrics or the queue, like the full player's
    /// page buttons. The queue first returns to the current song.
    private func open(_ panel: PlayerPanel) {
        guard player.hasMedia else { return }
        if panel == .queue { presentation.prepareQueueForPresentation?() }
        presentation.panel = panel
        router.presentNowPlaying()
    }
}

// MARK: - Pieces

/// The current song's heart: red and filled while it is a favorite.
private struct PadFavoriteButton: View {
    let songId: String

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isFavorite = favorites.isFavorite(.song, id: songId)
            Button {
                Task { await favorites.toggle(.song, id: songId) }
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                    .appSymbolTransition()
                    .appSymbolBounce(value: isFavorite)
                    .frame(width: PadPlayerBarLayout.actionWidth, height: 44)
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .buttonStyle(PadBarButtonStyle())
            .hoverEffect(.highlight)
            .haptic(.lightImpact, trigger: isFavorite)
            .accessibilityLabel(t(isFavorite ? "options.unlike" : "options.like"))
            .help(t(isFavorite ? "options.unlike" : "options.like"))
        }
    }
}

private struct PadBarButton: View {
    let symbol: String
    let label: String
    var width: CGFloat = PadPlayerBarLayout.actionWidth
    var size: CGFloat = 17
    var foreground = AnyShapeStyle(.primary)
    let action: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(foreground)
                    .frame(width: width, height: 44)
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .buttonStyle(PadBarButtonStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(label)
            .help(label)
        }
    }
}

/// Dims and shrinks a little while pressed; dims further while disabled.
private struct PadBarButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.88

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.35)
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

#if os(iOS)
/// UIKit-backed More button whose menu source sits just above the floating
/// iPad player bar so the pull-down menu opens clear of the capsule while the
/// visible button inside the bar keeps its tap target, hover highlight,
/// pressed feedback, tooltip, and VoiceOver frame.
private struct PadBarMoreMenuButton: View {
    let label: String
    let isEnabled: Bool

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t

    var body: some View {
        PadBarMoreMenuRepresentable(
            label: label,
            isEnabled: isEnabled,
            buildMenuElements: buildMenuElements
        )
    }

    private func buildMenuElements() -> [UIMenuElement] {
        if let song = player.currentSong {
            let isFavorite = favorites.isFavorite(.song, id: song.id)
            let favoriteAction = UIAction(
                title: t(isFavorite ? "options.unlike" : "options.like"),
                image: UIImage(systemName: isFavorite ? "heart.slash" : "heart")
            ) { _ in
                Task { await favorites.toggle(.song, id: song.id) }
            }
            let addToPlaylistAction = UIAction(
                title: t("options.playlist.add"),
                image: UIImage(systemName: "text.badge.plus")
            ) { _ in
                router.present(.addToPlaylist([song]))
            }
            let controlGroup = UIMenu(
                options: .displayInline,
                preferredElementSize: .medium,
                children: [favoriteAction, addToPlaylistAction]
            )

            let selectLyricsAction = UIAction(
                title: t("fullscreen.selectLyrics"),
                image: UIImage(systemName: "quote.bubble")
            ) { _ in
                router.present(.lyricsSettings)
            }
            let playbackSection = UIMenu(
                options: .displayInline,
                children: [sleepTimerMenu(), selectLyricsAction]
            )

            var infoActions: [UIMenuElement] = []
            if let albumId = song.albumId {
                infoActions.append(UIAction(
                    title: t("options.goto.album"),
                    image: UIImage(systemName: "square.stack")
                ) { _ in
                    router.navigate(to: .album(id: albumId, preview: nil))
                })
            }
            if let artistId = song.artistId {
                infoActions.append(UIAction(
                    title: t("options.goto.artist"),
                    image: UIImage(systemName: "music.mic")
                ) { _ in
                    router.navigate(to: .artist(id: artistId, name: song.artist))
                })
            }
            infoActions.append(UIAction(
                title: t("options.info"),
                image: UIImage(systemName: "info.circle")
            ) { _ in
                router.present(.songInfo(song))
            })
            let infoSection = UIMenu(options: .displayInline, children: infoActions)

            let downloadAction: UIAction
            switch downloads.state(ofSong: song.id) {
            case .cached(.explicit, _), .downloading:
                downloadAction = UIAction(
                    title: t("options.removeDownload"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { _ in
                    Task { await downloads.remove(songIds: [song.id]) }
                }
            default:
                downloadAction = UIAction(
                    title: t("options.download"),
                    image: UIImage(systemName: "arrow.down.circle")
                ) { _ in
                    Task { await downloads.download(songs: [song]) }
                }
            }
            let downloadSection = UIMenu(options: .displayInline, children: [downloadAction])

            return [controlGroup, playbackSection, infoSection, downloadSection]
        }

        return [UIMenu(options: .displayInline, children: [sleepTimerMenu()])]
    }

    private func sleepTimerMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        if player.sleepTimer.isActive {
            children.append(UIAction(
                title: t("player.sleepTimer.cancel"),
                image: UIImage(systemName: "xmark.circle"),
                attributes: .destructive
            ) { _ in
                player.cancelSleepTimer()
            })
        }

        var presetActions: [UIMenuElement] = SleepTimerState.presetMinutes.map { minutes in
            UIAction(title: t("player.sleepTimer.minutes", ["count": String(minutes)])) { _ in
                player.setSleepTimer(minutes: minutes)
            }
        }
        presetActions.append(UIAction(
            title: t("player.sleepTimer.endOfTrack"),
            state: player.sleepTimer == .endOfTrack ? .on : .off
        ) { _ in
            player.setSleepTimerEndOfTrack()
        })
        children.append(UIMenu(
            title: t("player.sleepTimer.title"),
            options: .displayInline,
            children: presetActions
        ))

        return UIMenu(
            title: t("player.sleepTimer.title"),
            image: UIImage(systemName: "moon.zzz"),
            children: children
        )
    }
}

private struct PadBarMoreMenuRepresentable: UIViewRepresentable {
    let label: String
    let isEnabled: Bool
    let buildMenuElements: () -> [UIMenuElement]

    func makeUIView(context: Context) -> PadBarMoreButtonView {
        let view = PadBarMoreButtonView()
        view.update(label: label, isEnabled: isEnabled, buildMenuElements: buildMenuElements)
        return view
    }

    func updateUIView(_ view: PadBarMoreButtonView, context: Context) {
        view.update(label: label, isEnabled: isEnabled, buildMenuElements: buildMenuElements)
    }
}

private final class PadBarMoreButtonView: UIView, UIPointerInteractionDelegate {
    private let iconView: UIImageView = {
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        let image = UIImage(systemName: "ellipsis", withConfiguration: symbolConfig)
        let view = UIImageView(image: image)
        view.tintColor = .label
        view.contentMode = .center
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }()

    private let anchorButton = AnchorMenuButton(type: .custom)
    private let toolTipInteraction = UIToolTipInteraction()
    private var buildMenuElements: (() -> [UIMenuElement])?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        backgroundColor = .clear
        isAccessibilityElement = false

        addSubview(iconView)
        addSubview(anchorButton)

        anchorButton.showsMenuAsPrimaryAction = true
        anchorButton.backgroundColor = .clear
        anchorButton.isOpaque = false
        anchorButton.isPointerInteractionEnabled = false
        anchorButton.isAccessibilityElement = true
        anchorButton.accessibilityTraits = .button
        anchorButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.buildMenuElements?() ?? [])
            }
        ])
        anchorButton.onInteractionChange = { [weak self] in
            self?.updateAppearance(animated: true)
        }

        addInteraction(UIPointerInteraction(delegate: self))
        addInteraction(toolTipInteraction)
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { nil }

    func update(label: String, isEnabled: Bool, buildMenuElements: @escaping () -> [UIMenuElement]) {
        self.buildMenuElements = buildMenuElements
        toolTipInteraction.defaultToolTip = label
        anchorButton.toolTip = label
        anchorButton.accessibilityLabel = label
        let enabledChanged = anchorButton.isEnabled != isEnabled
        anchorButton.isEnabled = isEnabled
        if enabledChanged {
            updateAppearance(animated: false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.bounds = CGRect(origin: .zero, size: bounds.size)
        iconView.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let menuClearance: CGFloat = 12
        let anchorHeight: CGFloat = 4
        let topEdgeOfBar = -(PadPlayerBarLayout.height - bounds.height) / 2
        let anchorMaxY = topEdgeOfBar - menuClearance
        anchorButton.frame = CGRect(
            x: 0,
            y: anchorMaxY - anchorHeight,
            width: bounds.width,
            height: anchorHeight
        )
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01,
              anchorButton.isEnabled, bounds.contains(point) else {
            return nil
        }
        return anchorButton
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        regionFor request: UIPointerRegionRequest,
        defaultRegion: UIPointerRegion
    ) -> UIPointerRegion? {
        anchorButton.isEnabled ? UIPointerRegion(rect: bounds, identifier: nil) : nil
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        let side = min(bounds.width, bounds.height)
        let circleRect = CGRect(
            x: bounds.midX - side / 2,
            y: bounds.midY - side / 2,
            width: side,
            height: side
        )
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(ovalIn: circleRect)
        let preview = UITargetedPreview(view: iconView, parameters: parameters)
        return UIPointerStyle(effect: .highlight(preview))
    }

    private func updateAppearance(animated: Bool) {
        let isPressed = anchorButton.isHighlighted || anchorButton.isMenuOpen
        let targetAlpha: CGFloat = anchorButton.isEnabled ? (isPressed ? 0.55 : 1) : 0.35
        let targetTransform = isPressed
            ? CGAffineTransform(scaleX: 0.88, y: 0.88)
            : .identity

        let apply = {
            self.iconView.alpha = targetAlpha
            self.iconView.transform = targetTransform
        }
        if animated {
            UIView.animate(
                withDuration: 0.25,
                delay: 0,
                usingSpringWithDamping: 1,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction],
                animations: apply
            )
        } else {
            apply()
        }
    }

    private final class AnchorMenuButton: UIButton {
        var onInteractionChange: (() -> Void)?
        private(set) var isMenuOpen = false

        override var isHighlighted: Bool {
            didSet {
                if oldValue != isHighlighted {
                    onInteractionChange?()
                }
            }
        }

        override var accessibilityFrame: CGRect {
            get {
                guard let superview else { return super.accessibilityFrame }
                return UIAccessibility.convertToScreenCoordinates(superview.bounds, in: superview)
            }
            set { super.accessibilityFrame = newValue }
        }

        override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
            CGPoint(x: bounds.midX, y: bounds.maxY)
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            guard let superview else { return super.point(inside: point, with: event) }
            return superview.bounds.contains(convert(point, to: superview))
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            isMenuOpen = true
            onInteractionChange?()
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            isMenuOpen = false
            onInteractionChange?()
        }
    }
}
#endif

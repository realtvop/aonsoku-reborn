import AonsokuKit
import Perception
import SwiftUI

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
                .appSymbolTransition()
                // The play triangle's visual center sits right of its frame's.
                .offset(x: player.isPlaying ? 0 : 2)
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

    private var moreMenu: some View {
        let buttonHeight: CGFloat = 44
        let menuClearance: CGFloat = 12
        let topInset = AppMetrics.menusGrowFromSource
            ? PadPlayerBarLayout.height + 2 * menuClearance : 0
        let optionsLabel = t("playlist.buttons.options", ["name": NowPlayingText.title(player, t)])
        return Menu {
            NowPlayingMenuItems()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PadPlayerBarLayout.actionWidth, height: buttonHeight)
                // Put the menu source's center above the bar while the icon stays centered in it.
                .padding(.top, topInset)
                .contentShape(.contextMenuPreview, Rectangle())
        }
        .appButtonMenu()
        .buttonStyle(PadBarButtonStyle())
        .contentShape(.hoverEffect, Circle().offset(y: topInset / 2))
        .hoverEffect(.highlight)
        .disabled(!player.hasMedia)
        .accessibilityLabel(optionsLabel)
        .help(optionsLabel)
        .frame(height: buttonHeight, alignment: .bottom)
        .contentShape(.interaction, Rectangle())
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

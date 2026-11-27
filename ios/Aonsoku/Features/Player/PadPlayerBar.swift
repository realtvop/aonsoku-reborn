import AonsokuKit
import Perception
import SwiftUI
import UIKit

// MARK: - Layout

/// Geometry of the iPad's floating player bar. The bar and the presentation
/// host share these numbers, so the persistent cover lands exactly on the
/// bar's thumbnail without measuring a view that is scaled while expanded.
nonisolated struct PadPlayerBarLayout: Equatable {
    static let height: CGFloat = 60
    static let horizontalPadding: CGFloat = 10
    static let clusterSpacing: CGFloat = 12
    static let artworkSide: CGFloat = 40
    static let artworkCornerRadius: CGFloat = 8
    static let actionWidth: CGFloat = 40

    var width: CGFloat

    /// About two thirds of the content column, 600–900pt, leaving a margin
    /// on both sides in narrow windows.
    static func width(inColumn column: CGFloat) -> CGFloat {
        let preferred = min(max(column * 0.64, 600), 900)
        return max(min(preferred, column - 32), 0)
    }

    /// Shuffle and Repeat beside the transport.
    var showsModeButtons: Bool { width >= 560 }
    /// Favorite and Devices join More, Lyrics and Queue.
    var showsSecondaryActions: Bool { width >= 640 }
    /// Shuffle 40, Previous 44, Play 48, Next 44, Repeat 40.
    var transportWidth: CGFloat { showsModeButtons ? 216 : 136 }

    /// The thumbnail inside a bar placed at `bar`.
    func artworkFrame(in bar: CGRect) -> CGRect {
        CGRect(
            x: bar.minX + Self.horizontalPadding + transportWidth + Self.clusterSpacing,
            y: bar.midY - Self.artworkSide / 2,
            width: Self.artworkSide,
            height: Self.artworkSide
        )
    }
}

// MARK: - Slot

/// Layout only, like the native bottom accessory on iPhone: reserves room
/// under a tab's navigation stack and reports where the bar floats, centered
/// in the part of that column a sidebar leaves free. The presentation host
/// draws the bar, its glass and cover.
struct PadPlayerBarSlot: View {
    let isActive: Bool
    var bottomPadding: CGFloat = 4
    /// Whether the split view's sidebar shows, before iOS 26. Nil reads the
    /// iOS 26 tab view's sidebar from UIKit instead.
    var splitSidebarShown: Bool?

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var column = CGRect.zero
    @State private var tabSidebarShown = false

    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: PadPlayerBarLayout.height)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGRect.self) { proxy in
                    // A sidebar beside the page can extend the page beneath
                    // it and inset its safe area rather than resize it. Aonsoku
                    // has no right-to-left localization: leading is the left.
                    let frame = proxy.frame(in: .global)
                    let insets = proxy.safeAreaInsets
                    return CGRect(
                        x: frame.minX + insets.leading, y: frame.minY,
                        width: max(frame.width - insets.leading - insets.trailing, 0),
                        height: frame.height
                    )
                } action: { rect in
                    column = rect
                    publish()
                }
                .background {
                    if splitSidebarShown == nil, #available(iOS 26, *) {
                        TabSidebarReader { tabSidebarShown = $0 }
                    }
                }
                .appOnChange(of: isActive, initial: true) { publish() }
                .appOnChange(of: isSidebarShown) { publish() }
                .padding(.top, 8)
                .padding(.bottom, bottomPadding)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var isSidebarShown: Bool { splitSidebarShown ?? tabSidebarShown }

    private func publish() {
        guard isActive, column.width > 0, column.height > 0 else { return }
        let width = PadPlayerBarLayout.width(inColumn: column.width)
        let layout = PlayerAccessoryLayout(
            frame: CGRect(
                x: column.midX - width / 2, y: column.minY,
                width: width, height: column.height
            ),
            compactProgress: 0,
            style: .bar,
            // A sidebar floating over the page leaves the column where it
            // was, from the window's leading edge; one beside the page does not.
            isCovered: isSidebarShown && column.minX < 1
        )
        let previous = presentation.accessory
        guard previous != layout else { return }
        if previous?.style == .bar, previous?.isCovered != layout.isCovered, !reduceMotion {
            withAnimation(.spring(duration: 0.35, bounce: 0)) { presentation.accessory = layout }
        } else {
            presentation.accessory = layout
        }
    }
}

/// Whether the iOS 26 tab view's sidebar shows. UIKit announces no change
/// to it, so a passive update link reads it on frames the window renders
/// anyway, such as the sidebar's own slide; it never drives a display loop.
@available(iOS 26, *)
private struct TabSidebarReader: UIViewRepresentable {
    var onChange: (Bool) -> Void

    func makeUIView(context: Context) -> ReaderView { ReaderView(onChange: onChange) }

    func updateUIView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    static func dismantleUIView(_ view: ReaderView, coordinator: ()) { view.stop() }

    final class ReaderView: UIView {
        var onChange: (Bool) -> Void
        private weak var tabs: UITabBarController?
        private var link: UIUpdateLink?
        private var isShown = false

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard window != nil else { return }
            tabs = sequence(first: self as UIResponder, next: \.next)
                .lazy.compactMap { $0 as? UITabBarController }.first
            guard tabs != nil else { return }
            let link = UIUpdateLink(view: self) { [weak self] _, _ in self?.read() }
            link.isEnabled = true
            self.link = link
            // Report outside the SwiftUI update that inserted this view.
            DispatchQueue.main.async { [weak self] in self?.read() }
        }

        func stop() {
            link?.isEnabled = false
            link = nil
        }

        private func read() {
            guard let tabs else { return }
            let shown = !tabs.sidebar.isHidden
            guard shown != isShown else { return }
            isShown = shown
            onChange(shown)
        }
    }
}

// MARK: - Bar

/// The player on iPad, floating over the page as in Apple Music: Shuffle,
/// the transport and Repeat; the song with a thin progress line; then
/// Favorite, More, Lyrics, Queue and Devices. Play is Aonsoku's own
/// primary-colored circle and active modes carry the web player's dot.
/// Tapping the song opens Now Playing; Lyrics and Queue open it on that page.
struct PadPlayerBar: View {
    let layout: PadPlayerBarLayout

    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var subtitleSize: CGFloat = 12

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: PadPlayerBarLayout.clusterSpacing) {
                transport
                    .frame(width: layout.transportWidth)
                track
                actions
            }
            .padding(.horizontal, PadPlayerBarLayout.horizontalPadding)
            .frame(height: PadPlayerBarLayout.height)
            .foregroundStyle(.primary)
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Transport

    private var transport: some View {
        HStack(spacing: 0) {
            if layout.showsModeButtons {
                PadModeButton(mode: .shuffle)
            }
            PadBarButton(
                symbol: "backward.fill", label: t("player.tooltips.previous"),
                width: 44, size: 19
            ) {
                player.previous()
            }
            playButton
            PadBarButton(
                symbol: "forward.fill", label: t("player.tooltips.next"),
                width: 44, size: 19
            ) {
                player.next()
            }
            if layout.showsModeButtons {
                PadModeButton(mode: .repeat)
            }
        }
        .disabled(!player.hasMedia)
    }

    private var playButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(theme.palette.primaryForeground)
                .appSymbolTransition()
                // The play triangle's visual center sits right of its frame's.
                .offset(x: player.isPlaying ? 0 : 1.5)
                .frame(width: 40, height: 40)
                .background(theme.palette.primary, in: .circle)
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(PadBarButtonStyle(pressedScale: 0.9))
        .hoverEffect(.lift)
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
        HStack(spacing: 10) {
            PlayerArtwork(cornerRadius: PadPlayerBarLayout.artworkCornerRadius, size: .small)
                .frame(width: PadPlayerBarLayout.artworkSide, height: PadPlayerBarLayout.artworkSide)
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(text: NowPlayingText.title(player, t), respectsReduceMotion: false)
                    .font(.system(size: min(titleSize, 17), weight: .semibold))
                subtitle
                    .font(.system(size: min(subtitleSize, 15)))
                    .foregroundStyle(.secondary)
                if player.hasMedia, !player.isRadio {
                    PadPlayerProgress()
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .hoverEffect(.highlight)
        .onTapGesture {
            openNowPlaying()
        }
        .contextMenu {
            WithPerceptionTracking {
                if let song = player.currentSong {
                    SongMenuItems(song: song)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            openNowPlaying()
        }
        .accessibilityAction(named: t("fullscreen.switchButton")) {
            openNowPlaying()
        }
    }

    /// The artist, the controlled device, or Radio; a moon while the sleep
    /// timer runs.
    private var subtitle: some View {
        HStack(spacing: 4) {
            if player.sleepTimer.isActive {
                Image(systemName: "moon.zzz.fill")
                    .accessibilityLabel(t("player.sleepTimer.title"))
            }
            if case let .remote(_, deviceName) = player.target {
                Image(systemName: "hifispeaker.fill")
                    .accessibilityHidden(true)
                MarqueeText(text: deviceName, respectsReduceMotion: false)
            } else if let text = NowPlayingText.subtitle(player, t) {
                MarqueeText(text: text, respectsReduceMotion: false)
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 0) {
            if layout.showsSecondaryActions, let song = player.currentSong {
                PadFavoriteButton(songId: song.id)
            }
            moreMenu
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
        Menu {
            NowPlayingMenuItems()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PadPlayerBarLayout.actionWidth, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(PadBarButtonStyle())
        .hoverEffect(.highlight)
        .disabled(!player.hasMedia)
        .accessibilityLabel(t("playlist.buttons.options", ["name": NowPlayingText.title(player, t)]))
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

/// A thin line under the song, in the theme's primary color.
private struct PadPlayerProgress: View {
    @Environment(PlayerStore.self) private var player
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            TimelineView(.animation(minimumInterval: 0.25, paused: player.clock.rate == 0)) { _ in
                WithPerceptionTracking {
                    let progress = min(max(player.clock.progress(), 0), 1)
                    Capsule()
                        .fill(.quaternary)
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule()
                                    .fill(theme.palette.primary)
                                    .frame(width: max(proxy.size.width * progress, 3))
                            }
                        }
                        .frame(height: 3)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Shuffle or Repeat: secondary while off, the primary color with a dot
/// beneath while on, as in the web player.
private struct PadModeButton: View {
    enum Mode { case shuffle, `repeat` }

    let mode: Mode

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @State private var feedback = 0

    var body: some View {
        WithPerceptionTracking {
            Button {
                feedback += 1
                switch mode {
                case .shuffle: player.toggleShuffle()
                case .repeat: player.cycleRepeat()
                }
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(theme.palette.primary) : AnyShapeStyle(.secondary))
                    .appSymbolTransition()
                    .frame(width: 40, height: 44)
                    .overlay(alignment: .bottom) {
                        Circle()
                            .fill(theme.palette.primary)
                            .frame(width: 4, height: 4)
                            .offset(y: -6)
                            .opacity(isOn ? 1 : 0)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(PadBarButtonStyle())
            .hoverEffect(.highlight)
            .disabled(player.isRadio)
            .animation(.smooth(duration: 0.2), value: isOn)
            .haptic(.selection, trigger: feedback)
            .accessibilityLabel(t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat"))
            .accessibilityHint(t(hintKey))
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(t(hintKey))
        }
    }

    private var isOn: Bool {
        switch mode {
        case .shuffle: player.isShuffleActive
        case .repeat: player.repeatMode != .off
        }
    }

    private var symbol: String {
        switch mode {
        case .shuffle: "shuffle"
        case .repeat: player.repeatMode == .one ? "repeat.1" : "repeat"
        }
    }

    private var hintKey: String {
        switch mode {
        case .shuffle:
            player.isShuffleActive ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable"
        case .repeat:
            switch player.repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
        }
    }
}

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
                    .contentShape(.rect)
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
                    .contentShape(.rect)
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

import AonsokuKit
import Perception
import SwiftUI
import UIKit

// MARK: - Layout

/// Geometry of the iPad's floating player bar. The bar and the presentation
/// host share these numbers, so the persistent cover lands exactly on the
/// bar's thumbnail without measuring a view that is scaled while expanded.
nonisolated struct PadPlayerBarLayout: Equatable {
    static let height: CGFloat = 68
    static let topPadding: CGFloat = 16
    static let horizontalPadding: CGFloat = 16
    static let clusterSpacing: CGFloat = 14
    static let artworkSide: CGFloat = 48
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

/// Layout only, like the native bottom accessory on iPhone: reports where the
/// bar floats, centered in the part of that column a sidebar leaves free. Each
/// page inside `NavigationStack` reserves its clearance via `padPlayerBarInset()`;
/// the presentation host draws the bar, its glass and cover.
struct PadPlayerBarSlot: View {
    let isActive: Bool
    var bottomPadding: CGFloat = 4

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(PadNavigationChromeState.self) private var padChrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measurement = PadPlayerColumnProbe.Measurement()

    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: PadPlayerBarLayout.height)
                .frame(maxWidth: .infinity)
                .background {
                    PadPlayerColumnProbe(
                        isActive: isActive, isSidebarShown: padChrome.isSidebarShown,
                        sidebarLayoutRevision: padChrome.sidebarLayoutRevision
                    ) { next in
                        measurement = next
                        publish()
                    }
                }
                .appOnChange(of: isActive, initial: true) { publish() }
                .padding(.top, PadPlayerBarLayout.topPadding)
                .padding(.bottom, bottomPadding)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func publish() {
        let column = measurement.column
        guard isActive, column.width > 0, column.height > 0 else { return }
        let width = PadPlayerBarLayout.width(
            inColumn: column.width,
            isSidebarDocked: measurement.isSidebarDocked
        )
        let layout = PlayerAccessoryLayout(
            frame: CGRect(
                x: column.midX - width / 2, y: column.minY,
                width: width, height: column.height
            ),
            compactProgress: 0,
            style: .bar,
            isCovered: measurement.isCovered
        )
        let previous = presentation.accessory
        guard previous != layout else { return }
        let shouldAnimate = previous?.style == .bar && !reduceMotion && (
            previous?.isCovered != layout.isCovered
                || abs((previous?.frame.midX ?? 0) - layout.frame.midX) > 1
                || abs((previous?.frame.width ?? 0) - layout.frame.width) > 1
        )
        if shouldAnimate {
            withAnimation(.spring(duration: 0.35, bounce: 0)) { presentation.accessory = layout }
        } else {
            presentation.accessory = layout
        }
    }
}

extension View {
    /// Reserves bottom clearance for the floating `PadPlayerBar` on each page
    /// inside `NavigationStack` while keeping backgrounds full-bleed.
    func padPlayerBarInset() -> some View {
        modifier(PadPlayerBarInsetModifier())
    }
}

private struct PadPlayerBarInsetModifier: ViewModifier {
    @Environment(PadNavigationChromeState.self) private var padChrome: PadNavigationChromeState?
    @Environment(TabWindowState.self) private var windowState: TabWindowState?

    @ViewBuilder
    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom != .pad {
            content
        } else {
            WithPerceptionTracking {
                let height = padChrome?.isPadRegular == true
                    ? PadPlayerBarLayout.reservedHeight(hasBottomInset: windowState?.hasBottomInset ?? true)
                    : 0
                if #available(iOS 26, *) {
                    content.safeAreaBar(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                } else {
                    content.safeAreaInset(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func spacer(height: CGFloat) -> some View {
        if height > 0 {
            Color.clear
                .frame(height: height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Measures the main content column in window coordinates so `PadPlayerBar`
/// stays centered inside the column even when UIKit tiles a sidebar beside it.
private struct PadPlayerColumnProbe: UIViewRepresentable {
    struct Measurement: Equatable {
        var column: CGRect = .zero
        var isSidebarDocked: Bool = false
        var isCovered: Bool = false
    }

    let isActive: Bool
    let isSidebarShown: Bool
    let sidebarLayoutRevision: Int
    let onChange: (Measurement) -> Void

    func makeUIView(context: Context) -> ProbeView {
        ProbeView(isActive: isActive, isSidebarShown: isSidebarShown, onChange: onChange)
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.update(
            isActive: isActive, isSidebarShown: isSidebarShown,
            sidebarLayoutRevision: sidebarLayoutRevision, onChange: onChange
        )
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.invalidate()
    }

    final class ProbeView: UIView {
        private var isActive: Bool
        private var isSidebarShown: Bool
        private var sidebarLayoutRevision = 0
        private var onChange: (Measurement) -> Void
        private var lastMeasurement: Measurement?
        private var measurePending = false

        init(isActive: Bool, isSidebarShown: Bool, onChange: @escaping (Measurement) -> Void) {
            self.isActive = isActive
            self.isSidebarShown = isSidebarShown
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        func invalidate() {
            isActive = false
            onChange = { _ in }
            lastMeasurement = nil
        }

        func update(
            isActive: Bool, isSidebarShown: Bool, sidebarLayoutRevision: Int,
            onChange: @escaping (Measurement) -> Void
        ) {
            let activeChanged = self.isActive != isActive
            let sidebarChanged = self.isSidebarShown != isSidebarShown
                || self.sidebarLayoutRevision != sidebarLayoutRevision
            self.isActive = isActive
            self.isSidebarShown = isSidebarShown
            self.sidebarLayoutRevision = sidebarLayoutRevision
            self.onChange = onChange
            if !isActive {
                lastMeasurement = nil
                return
            }
            if activeChanged || sidebarChanged {
                enqueueMeasure()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            enqueueMeasure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            enqueueMeasure()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            enqueueMeasure()
        }

        private func enqueueMeasure() {
            guard isActive, window != nil, !measurePending else { return }
            measurePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.measurePending = false
                self.measure()
            }
        }

        private func measure() {
            guard isActive, let window else { return }
            let slotInWindow = convert(bounds, to: window)
            guard slotInWindow.width > 0, slotInWindow.height > 0 else { return }

            let tabs = sequence(first: self as UIResponder, next: \.next)
                .lazy.compactMap { $0 as? UITabBarController }.first

            let columnInWindow: CGRect
            let isDocked: Bool
            let isCovered: Bool
            if #available(iOS 26, *), let tabs {
                guard tabs.traitCollection.horizontalSizeClass == .regular else { return }
                let sidebarShown = !tabs.sidebar.isHidden
                let fullColumn = tabs.padContentColumn(in: window, guideFrame: nil)
                columnInWindow = tabs.padContentColumn(
                    in: window, guideFrame: sidebarShown ? tabs.contentLayoutGuide.layoutFrame : nil
                )
                isDocked = sidebarShown && columnInWindow.width < fullColumn.width - 1
                isCovered = sidebarShown && tabs.padSidebarFloatsOverContent
            } else {
                columnInWindow = convert(safeAreaLayoutGuide.layoutFrame, to: window)
                isDocked = isSidebarShown && columnInWindow.minX >= 1
                isCovered = isSidebarShown && !isDocked
            }
            guard !columnInWindow.isEmpty else { return }

            let next = Measurement(
                column: CGRect(
                    x: columnInWindow.minX, y: slotInWindow.minY,
                    width: columnInWindow.width, height: slotInWindow.height
                ),
                isSidebarDocked: isDocked,
                isCovered: isCovered
            )
            guard next != lastMeasurement else { return }
            lastMeasurement = next
            onChange(next)
        }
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

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var subtitleSize: CGFloat = 14

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(PlayerPresentationState.self) private var presentation

    private var trackSwipe = PlayerTrackSwipe()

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
                MarqueeText(text: deviceName, respectsReduceMotion: false, isActive: isActive)
            case .text(let text):
                MarqueeText(text: text, respectsReduceMotion: false, isActive: isActive)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: PadPlayerBarLayout.actionSpacing) {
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
        let buttonHeight: CGFloat = 44
        let topInset = (PadPlayerBarLayout.height - buttonHeight) / 2 + 8
        let optionsLabel = t("playlist.buttons.options", ["name": NowPlayingText.title(player, t)])
        return Menu {
            NowPlayingMenuItems()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: PadPlayerBarLayout.actionWidth, height: buttonHeight)
                // Give the system menu a source above the bar without moving the icon.
                .padding(.top, topInset)
                .contentShape(.contextMenuPreview, Rectangle())
        }
        .buttonStyle(PadBarButtonStyle())
        .contentShape(.hoverEffect, Circle().offset(y: topInset / 2))
        .hoverEffect(.highlight)
        .disabled(!player.hasMedia)
        .accessibilityLabel(optionsLabel)
        .help(optionsLabel)
        .frame(height: buttonHeight, alignment: .bottom)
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

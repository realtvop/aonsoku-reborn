import AonsokuKit
import AppKit
import QuartzCore

/// The floating lyrics window's content over the player's color: the line
/// being sung or the full lyrics, the cover and the playback controls,
/// placed by `MacFloatingLyricsLayout` for the window's size. Dragging it
/// anywhere without a control moves the window; Close and Open Now Playing
/// show while the pointer is over it.
final class MacFloatingLyricsView: NSView {
    private let context: AppContext
    private let tracker: FloatingLyricsTracker
    /// Holds everything, so that it can fade from one layout to the next.
    private let content = MacPlayerContainerView()
    private let artwork: MacPlayerArtworkView
    private let primary = MacMarqueeLabel(font: .systemFont(ofSize: 16, weight: .semibold), color: .white)
    private let secondary = MacMarqueeLabel(font: .systemFont(ofSize: 12, weight: .medium), color: .white)
    private let caption = MacMarqueeLabel(font: .systemFont(ofSize: 12, weight: .medium), color: .white)
    private let heart: MacHeartButton
    private let scrubber: MacScrubberView
    private let transport: MacFloatingTransport
    private let volume: MacVolumeView
    private let closeButton = MacFloatingWindowButton(symbol: "xmark")
    private let openButton = MacFloatingWindowButton(symbol: "arrow.up.left.and.arrow.down.right")
    /// Made for the first layout that scrolls the full lyrics.
    private var lyrics: MacLyricsPanel?
    private var shownLayout: MacFloatingLyricsLayout?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var hasSong = false
    private var hasHeart = false
    /// The song and its artist, which the layouts with full lyrics show.
    private var heading = (title: "", artist: "")

    var onClose: (() -> Void)?

    /// Whether the window shows: nothing follows playback otherwise.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            tracker.isActive = isActive
            isHovered = false
            applyFill(tracker.fill, animated: false)
            showTexts(animated: false)
            updateActivity()
            needsLayout = true
        }
    }

    init(context: AppContext) {
        self.context = context
        tracker = FloatingLyricsTracker(context: context, followsRemotePlayback: true)
        artwork = MacPlayerArtworkView(context: context)
        heart = MacHeartButton(context: context, size: 16, tint: .white)
        scrubber = MacScrubberView(context: context)
        transport = MacFloatingTransport(context: context)
        volume = MacVolumeView(context: context)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = MacFloatingLyricsLayout.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        addSubview(content)
        for view in [
            artwork, primary, secondary, caption, heart, scrubber, transport, volume, closeButton, openButton,
        ] as [NSView] { content.addSubview(view) }
        secondary.alphaValue = 0.75
        caption.alphaValue = 0.6
        // A line is there for a few seconds only, so it moves off sooner
        // than a title does.
        primary.pause = 1
        primary.speed = 48
        secondary.pause = 1
        secondary.speed = 48
        heart.feedback = .touch
        closeButton.onPress = { [weak self] in self?.onClose?() }
        openButton.onPress = { [weak self] in self?.openNowPlaying() }
        tracker.onTextChange = { [weak self] _ in self?.showTexts(animated: true) }
        tracker.onFillChange = { [weak self] fill in self?.applyFill(fill, animated: true) }

        let player = context.player
        let t = context.t
        observe { [weak self] in
            let song = player.currentSong
            let title = PlayerTitles.title(player, t)
            let artist = song?.artistLine ?? PlayerTitles.subtitle(player, t) ?? ""
            let hasHeart = PlayerHeartSlot(song, context: context) != nil
            guard let self else { return }
            closeButton.setLabel(t("native.floatingLyrics.hide"))
            openButton.setLabel(t("native.floatingLyrics.openNowPlaying"))
            hasSong = song != nil
            self.hasHeart = hasHeart
            heading = (title, artist)
            showTexts(animated: false)
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: Content

    /// The line, its translation or the next line, and the song; the song
    /// alone beside the full lyrics.
    private func showTexts(animated: Bool) {
        let text = tracker.text
        let showsHeading = shownLayout?.style.showsAllLyrics == true || !isActive
        let lines = shownLayout?.textLines ?? 2
        let top = showsHeading ? heading.title : text.primary
        var middle = ""
        var bottom = showsHeading ? heading.artist : text.caption
        if !showsHeading {
            if lines >= 3 {
                middle = text.translation ?? text.next ?? ""
            } else if let translation = text.translation {
                bottom = translation
            }
        }
        let texts = [(primary, top), (secondary, middle), (caption, bottom)]
        guard texts.contains(where: { $0.0.text != $0.1 }) else { return }
        for (label, text) in texts where label.text != text {
            if animated { fade(label) }
            label.text = text
        }
        layoutTexts()
    }

    private func fade(_ view: NSView, duration: Double = 0.25) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        view.layer?.add(transition, forKey: "fade")
    }

    private func applyFill(_ fill: RGBColor, animated: Bool) {
        let timing: MacAnimation = !animated ? .none
            : MacAnimation.reduceMotion ? .linear(PlayerMotion.reducedDuration)
            : .spring(NowPlayingFill.transition)
        layer?.animate("backgroundColor", to: NSColor(fill).cgColor, timing)
    }

    private func updateActivity() {
        let layout = shownLayout
        scrubber.isActive = isActive && layout?.scrubber != nil
        lyrics?.isActive = isActive && layout?.lyrics != nil && hasSong
        for label in [primary, secondary, caption] { label.isActive = isActive }
    }

    private func openNowPlaying() {
        MacAppDelegate.shared.showMainWindow()
        NSApp.activate()
        if peek({ context.player.hasMedia }) { context.router.presentNowPlaying() }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        content.frame = bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let layout = MacFloatingLyricsLayout(size: bounds.size, isHovered: isHovered)
        let previous = shownLayout
        shownLayout = layout
        if let previous, previous.style != layout.style { fade(content, duration: 0.2) }

        if let cover = layout.cover {
            artwork.frame = bounds
            artwork.place(
                frame: cover, cornerRadius: PlayerArtworkGeometry.cornerRadius(side: cover.width), shadowRadius: 0
            )
        }
        artwork.setVisible(layout.cover != nil)
        if layout.lyrics != nil, lyrics == nil {
            let panel = MacLyricsPanel(context: context)
            // Choosing lyrics is a sheet of the main window.
            panel.willSelectLyrics = { MacAppDelegate.shared.showMainWindow() }
            content.addSubview(panel, positioned: .below, relativeTo: artwork)
            lyrics = panel
        }
        transport.showsModeButtons = layout.showsModeButtons
        transport.sideInset = layout.style == .strip ? 0 : nil
        place(lyrics, at: hasSong ? layout.lyrics : nil)
        place(heart, at: hasHeart ? layout.heart : nil)
        place(scrubber, at: layout.scrubber)
        place(transport, at: layout.transport)
        place(volume, at: layout.volume)
        closeButton.frame = layout.closeButton
        openButton.frame = layout.openButton
        for button in [closeButton, openButton] { button.isHidden = !isHovered }

        primary.font = .systemFont(ofSize: layout.primarySize(forHeading: layout.style.showsAllLyrics), weight: .semibold)
        for label in [secondary, caption] { label.font = .systemFont(ofSize: layout.secondarySize, weight: .medium) }
        showTexts(animated: false)
        layoutTexts()
        updateActivity()
    }

    private func place(_ view: NSView?, at frame: CGRect?) {
        view?.isHidden = frame == nil
        if let frame { view?.frame = frame }
    }

    /// Stacks the texts there are in the middle of their place.
    private func layoutTexts() {
        guard let area = shownLayout?.texts else { return }
        let gap: CGFloat = 2
        let labels = [primary, secondary, caption]
        let shown = labels.filter { !$0.text.isEmpty }
        let height = shown.reduce(0) { $0 + $1.lineHeight } + gap * CGFloat(max(shown.count - 1, 0))
        var y = (area.midY - height / 2).rounded()
        for label in labels {
            label.isHidden = label.text.isEmpty
            guard !label.isHidden else { continue }
            label.frame = CGRect(x: area.minX, y: y, width: area.width, height: label.lineHeight)
            y += label.lineHeight + gap
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        // The shadow follows the rounded content.
        DispatchQueue.main.async { [weak self] in self?.window?.invalidateShadow() }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // Other apps are in front most of the time.
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        fade(content, duration: 0.15)
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let t = context.t
        let menu = NSMenu()
        menu.addItem(MacMenuItem(t("native.floatingLyrics.openNowPlaying"), symbol: "macwindow") { [weak self] in
            self?.openNowPlaying()
        })
        menu.addItem(MacMenuItem(t("native.floatingLyrics.hide"), symbol: "xmark") { [weak self] in
            self?.onClose?()
        })
        return menu
    }
}

private extension MacFloatingLyricsLayout {
    /// The song's title beside the full lyrics keeps one size.
    func primarySize(forHeading isHeading: Bool) -> CGFloat {
        isHeading ? 15 : primarySize
    }
}

// MARK: - Pieces

/// Previous, Play/Pause and Next, between Shuffle and Repeat where there is
/// room, as small as the window's row for them.
final class MacFloatingTransport: NSView {
    private let shuffle = MacModeButton(mode: .shuffle, symbolSize: 13, dotSize: 3, dotOffsetY: -3)
    private let repeatButton = MacModeButton(mode: .repeat, symbolSize: 13, dotSize: 3, dotOffsetY: -3)
    private let previous = MacPlayerButton()
    private let play = MacPlayerButton()
    private let next = MacPlayerButton()
    private static let gap: CGFloat = 4
    private var isPlaying = false
    private var symbolHeight: CGFloat = 0

    var showsModeButtons = false {
        didSet { if showsModeButtons != oldValue { needsLayout = true } }
    }

    /// The space before the first button; nil centers the buttons.
    var sideInset: CGFloat? {
        didSet { if sideInset != oldValue { needsLayout = true } }
    }

    static func width(height: CGFloat, showsModeButtons: Bool) -> CGFloat {
        let count: CGFloat = showsModeButtons ? 5 : 3
        return count * height + (count - 1) * gap
    }

    init(context: AppContext) {
        super.init(frame: .zero)
        wantsLayer = true
        for button in [shuffle, previous, play, next, repeatButton] {
            button.feedback = .circle
            button.tint = .white
            addSubview(button)
        }
        for button in [shuffle, repeatButton] { button.offColor = .white.withAlphaComponent(0.6) }
        let player = context.player
        let t = context.t
        previous.onPress = { player.previous() }
        play.onPress = { player.togglePlayPause() }
        next.onPress = { player.next() }
        shuffle.onPress = { player.toggleShuffle() }
        repeatButton.onPress = { player.cycleRepeat() }
        observe { [weak self] in
            let isPlaying = player.isPlaying
            let hasMedia = player.hasMedia
            let isRadio = player.isRadio
            let isShuffle = player.isShuffleActive
            let repeatMode = player.repeatMode
            guard let self else { return }
            if isPlaying != self.isPlaying {
                self.isPlaying = isPlaying
                setPlaySymbol(transition: true)
            }
            play.setLabel(t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
            previous.setLabel(t("player.tooltips.previous"))
            next.setLabel(t("player.tooltips.next"))
            shuffle.update(isOn: isShuffle, repeatMode: repeatMode, t: t)
            repeatButton.update(isOn: repeatMode != .off, repeatMode: repeatMode, t: t)
            for button in [previous, play, next] { button.isEnabled = hasMedia }
            for button in [shuffle, repeatButton] { button.isEnabled = hasMedia && !isRadio }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private func setPlaySymbol(transition: Bool) {
        guard symbolHeight > 0 else { return }
        play.setSymbol(
            isPlaying ? "pause.fill" : "play.fill", size: (symbolHeight * 0.6).rounded(), weight: .regular,
            transition: transition
        )
    }

    override func layout() {
        super.layout()
        let side = bounds.height
        if side > 0, side != symbolHeight {
            symbolHeight = side
            setPlaySymbol(transition: false)
            previous.setSymbol("backward.fill", size: (side * 0.42).rounded(), weight: .regular)
            next.setSymbol("forward.fill", size: (side * 0.42).rounded(), weight: .regular)
        }
        shuffle.isHidden = !showsModeButtons
        repeatButton.isHidden = !showsModeButtons
        let buttons = showsModeButtons ? [shuffle, previous, play, next, repeatButton] : [previous, play, next]
        let width = Self.width(height: side, showsModeButtons: showsModeButtons)
        var x = sideInset ?? ((bounds.width - width) / 2).rounded()
        for button in buttons {
            button.frame = CGRect(x: x, y: 0, width: side, height: side)
            x += side + Self.gap
        }
    }
}

/// Close or Open Now Playing: a symbol on a dark circle, readable over the
/// cover.
private final class MacFloatingWindowButton: MacPlayerButton {
    private let circle = CALayer()

    init(symbol: String) {
        super.init(symbol: symbol, size: 9, weight: .bold)
        feedback = .touch
        tint = .white
        circle.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        layer?.insertSublayer(circle, at: 0)
    }

    override func layout() {
        super.layout()
        CALayer.performWithoutAnimation {
            circle.frame = bounds
            circle.cornerRadius = min(bounds.width, bounds.height) / 2
        }
    }
}

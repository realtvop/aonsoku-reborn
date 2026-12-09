import AonsokuKit
import AppKit
import AVKit
import QuartzCore

/// Now Playing on a Mac, modeled on Apple Music: the cover over its own
/// colors, shrinking while paused, the song with Favorite and More, the
/// scrubber, transport and volume, and a bar for lyrics, AirPlay, Aonsoku
/// devices and the queue. Lyrics and the queue move the cover into a compact
/// header; a landscape window at least 900 points wide opens them beside it.
///
/// It lays out the slots the player's one cover moves between and reports
/// them (`slot(_:)`); `MacPlayerView` places the cover and moves the
/// playback column while it slides aside. There is no handle: the toolbar's
/// chevron, Esc and ⌃⌘I close it.
final class MacNowPlayingView: NSView {
    /// The space between the toolbar and the status capsules, the lyrics,
    /// the queue and the compact header: what is left of the iPad handle's
    /// 44 points under the SwiftUI player's 32-point title bar once the
    /// 52-point toolbar takes its place.
    private static let topSpace: CGFloat = 24

    private let context: AppContext
    private let state: NowPlayingState
    private let capsules: MacStatusCapsules
    private let playback = MacPlaybackColumn()
    private let coverTitle: MacNowPlayingTitleRow
    private let scrubber: MacScrubberView
    private let transport: MacTransport
    private let volume: MacVolumeView
    private let lyricsButton: MacPanelButton
    private let queueButton: MacPanelButton
    private let devicesButton: MacPlayerButton
    private let routePicker = LabeledRoutePickerView()
    private let headerButton = MacPlayerButton()
    private let headerMetadata = MacRevealView()
    private let headerTitle: MacNowPlayingTitleRow
    private let queueMetadata = MacRevealView()
    private let queueTitle: MacNowPlayingTitleRow
    private let lyricsReveal = MacRevealView()
    private let lyrics: MacLyricsPanel
    private let queueReveal = MacRevealView()
    private let queue: MacQueuePanel
    private let content = MacClipView()

    private var usesWideLayout = false
    private var panel: NowPlayingPanel?
    private var isPresented = false
    private var isExpanded = false
    private var isRadio = false
    private var isRemote = false
    private var hasMedia = false
    private var lyricsControlsHidden = false
    private var panelsEnteringFromCover = false
    private var compact: NowPlayingCompactLayout?
    /// The compact cover page's cover, in the web player's group.
    private var compactCover: CGRect?
    private var wideCover: CGRect?
    /// The page the compact controls were last laid out for, to move them
    /// between the cover page's group and the foot of the other pages.
    private var compactControlsPanel: NowPlayingPanel??
    private var lyricsTask: Task<Void, Never>?
    private var loadedLyricsSong: String??

    /// The cover's slots changed place.
    var onSlotsChange: (() -> Void)?

    init(context: AppContext, state: NowPlayingState) {
        self.context = context
        self.state = state
        capsules = MacStatusCapsules(context: context)
        coverTitle = MacNowPlayingTitleRow(context: context, isCompact: false)
        headerTitle = MacNowPlayingTitleRow(context: context, isCompact: true)
        queueTitle = MacNowPlayingTitleRow(context: context, isCompact: true)
        scrubber = MacScrubberView(context: context)
        transport = MacTransport(context: context)
        volume = MacVolumeView(context: context)
        lyricsButton = MacPanelButton(symbol: "quote.bubble")
        queueButton = MacPanelButton(symbol: "list.bullet")
        devicesButton = MacPlayerButton()
        lyrics = MacLyricsPanel(context: context)
        queue = MacQueuePanel(context: context)
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)

        addSubview(content)
        content.addSubview(lyricsReveal)
        lyricsReveal.addSubview(lyrics)
        content.addSubview(queueReveal)
        queueReveal.addSubview(queue)
        content.addSubview(headerMetadata)
        headerMetadata.addSubview(headerTitle)
        content.addSubview(queueMetadata)
        queueMetadata.addSubview(queueTitle)
        content.addSubview(headerButton)
        addSubview(playback)
        for view in [capsules, coverTitle, scrubber, transport, volume] as [NSView] { playback.addSubview(view) }
        for view in [lyricsButton, routePicker, devicesButton, queueButton] as [NSView] { addSubview(view) }

        routePicker.isRoutePickerButtonBordered = false
        routePicker.setRoutePickerButtonColor(.white.withAlphaComponent(0.65), for: .normal)
        routePicker.setRoutePickerButtonColor(.white, for: .active)
        devicesButton.feedback = .dim(scale: 0.88)
        headerButton.feedback = .dim(scale: 1)
        lyricsReveal.reveal(false, animated: false)
        headerMetadata.reveal(false, animated: false)
        queueMetadata.reveal(false, animated: false)
        wire()
        observeStores()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: Actions

    private func wire() {
        let router = context.router
        lyricsButton.onPress = { [weak self] in self?.toggle(.lyrics) }
        queueButton.onPress = { [weak self] in self?.toggle(.queue) }
        devicesButton.onPress = { router.present(.devices) }
        headerButton.onPress = { [weak self] in self?.select(nil) }
        lyrics.onControlsHiddenChange = { [weak self] hidden in
            guard let self, !usesWideLayout else { return }
            setControlsHidden(hidden)
        }
        state.prepareQueueForPresentation = { [weak self] in self?.queue.prepareForPresentation() }
    }

    private func toggle(_ target: NowPlayingPanel) {
        select(panel == target ? nil : target)
    }

    private func select(_ panel: NowPlayingPanel?) {
        panelsEnteringFromCover = self.panel == nil && panel != nil
        lyricsControlsHidden = false
        state.select(panel)
    }

    private func setControlsHidden(_ hidden: Bool) {
        guard hidden != lyricsControlsHidden else { return }
        lyricsControlsHidden = hidden
        needsLayout = true
    }

    // MARK: State

    private func observeStores() {
        let player = context.player
        let router = context.router
        let state = state
        let t = context.t
        observe { [weak self] in
            let panel = state.panel
            let isPresented = router.isNowPlayingPresented
            let isExpanded = state.isExpanded
            let hasMedia = player.hasMedia
            let isRadio = player.isRadio
            let isRemote = player.target.isRemote
            let songId = player.currentSong?.id
            guard let self else { return }
            let panelChanged = panel != self.panel
            let wasPresented = self.isPresented
            self.panel = panel
            self.isPresented = isPresented
            self.isExpanded = isExpanded
            self.hasMedia = hasMedia
            self.isRadio = isRadio
            self.isRemote = isRemote
            if panelChanged || wasPresented != isPresented { lyricsControlsHidden = false }
            lyricsButton.setLabel(t("fullscreen.lyrics"))
            queueButton.setLabel(t("fullscreen.queue"))
            lyricsButton.isEnabled = !isRadio
            queueButton.isEnabled = !isRadio
            lyricsButton.setOn(panel == .lyrics, animated: !panelChanged || isPresented)
            queueButton.setOn(panel == .queue, animated: !panelChanged || isPresented)
            devicesButton.setSymbol(
                isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod",
                size: PlatformFont.text(.title3).pointSize, weight: .medium
            )
            devicesButton.tint = isRemote ? .theme(.primary) : .white.withAlphaComponent(0.7)
            devicesButton.setLabel(t("settings.crossDevice.title"))
            routePicker.label = t("native.player.airplay")
            routePicker.isHidden = isRemote
            headerButton.setLabel(t("fullscreen.playing"))
            if panelChanged { revealPages(animated: true) }
            setActivity()
            loadLyrics(songId: songId, isPresented: isPresented)
            needsLayout = true
        }
        observe { [weak self] in
            let hasMedia = player.hasMedia
            let isRadio = player.isRadio
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if !hasMedia, peek({ router.isNowPlayingPresented }) { router.isNowPlayingPresented = false }
                if isRadio, peek({ state.panel }) != nil { select(nil) }
            }
        }
        observe { [weak self] in
            _ = player.currentSong?.id
            self?.lyricsControlsHidden = false
            self?.needsLayout = true
        }
    }

    /// The lyrics of what plays, while the player is open.
    private func loadLyrics(songId: String?, isPresented: Bool) {
        guard isPresented else {
            loadedLyricsSong = nil
            return
        }
        guard loadedLyricsSong != .some(songId) else { return }
        loadedLyricsSong = .some(songId)
        lyricsTask?.cancel()
        let lyrics = context.lyrics
        let player = context.player
        lyricsTask = Task {
            await lyrics.load(for: peek { player.currentSong })
        }
    }

    /// The pages follow the player: lyrics follow the song only while they
    /// show, the queue goes back to what plays next as it opens, and the
    /// marquees move only on the open player.
    private func setActivity() {
        lyrics.isActive = panel == .lyrics && isPresented
        queue.setActive(panel == .queue && isPresented, animated: true)
        scrubber.isActive = isPresented
        coverTitle.isMarqueeActive = isPresented
        headerTitle.isMarqueeActive = isPresented && panel == .lyrics
        queueTitle.isMarqueeActive = isPresented && panel == .queue
    }

    private func revealPages(animated: Bool) {
        let fromCover = panelsEnteringFromCover
        let delay = fromCover ? PlayerRevealTiming.metadataEntranceDelay : 0
        let metadataRise = panel == nil ? PlayerRevealTiming.coverMetadataRise : 0
        if usesWideLayout {
            lyricsReveal.reveal(panel == .lyrics, rise: 0, slide: PlayerRevealTiming.wideSlide, animated: animated)
            queueReveal.reveal(panel == .queue, rise: 0, slide: PlayerRevealTiming.wideSlide, animated: animated)
            headerMetadata.reveal(false, animated: false)
            queueMetadata.reveal(false, animated: false)
        } else {
            lyricsReveal.reveal(panel == .lyrics, rise: PlayerRevealTiming.panelRise, animated: animated)
            queueReveal.reveal(true, animated: false)
            headerMetadata.reveal(
                panel == .lyrics, rise: metadataRise, isMetadata: true, entranceDelay: delay, animated: animated
            )
            queueMetadata.reveal(
                panel == .queue, rise: metadataRise, isMetadata: true, entranceDelay: delay, animated: animated
            )
        }
    }

    // MARK: Layout

    /// The player's content size without the toolbar, and whether it takes
    /// the wide layout.
    private var contentInsetTop: CGFloat { safeAreaInsets.top }

    override func layout() {
        super.layout()
        let top = contentInsetTop
        let size = CGSize(width: bounds.width, height: max(bounds.height - top, 0))
        let wide = NowPlayingMetrics.usesWideLayout(size: size)
        if wide != usesWideLayout {
            usesWideLayout = wide
            lyricsControlsHidden = false
            queue.showsCurrentTrack = !wide
            // The wide queue always shows its list; the compact one only
            // while it is the page.
            queue.setActive(panel == .queue && isPresented, animated: false)
            revealPages(animated: false)
        }
        if state.usesWideLayout != wide {
            let state = state
            DispatchQueue.main.async { state.usesWideLayout = wide }
        }
        if wide {
            layoutWide(top: top, size: size)
        } else {
            layoutCompact(top: top, size: size)
        }
        onSlotsChange?()
    }

    private func layoutCompact(top: CGFloat, size: CGSize) {
        wideCover = nil
        let width = min(size.width, NowPlayingMetrics.compactMaxWidth)
        let left = (size.width - width) / 2
        let inset = NowPlayingMetrics.playbackInset
        var y = top + Self.topSpace
        playback.frame = bounds
        playback.layer?.transform = CATransform3DIdentity
        let capsulesSize = capsules.fittingSize
        capsules.isHidden = capsulesSize.height == 0
        if capsulesSize.height > 0 {
            capsules.frame = CGRect(x: left, y: y + 4, width: width, height: capsulesSize.height)
            y += 4 + capsulesSize.height
        }
        let groupTop = capsules.isHidden ? top : y

        // The footer, from the bottom up; it collapses while lyrics scroll.
        let hidesFooter = panel == .lyrics && lyricsControlsHidden
        var bottom = bounds.height
        let footerViews: [NSView] = [coverTitle, scrubber, transport, volume, lyricsButton, routePicker, devicesButton, queueButton]
        for view in footerViews { view.isHidden = hidesFooter }
        coverTitle.isHidden = hidesFooter || panel != nil
        // Remote playback has no local output to pick; its place stays.
        routePicker.isHidden = hidesFooter || isRemote
        let controlsWidth = width - inset * 2
        transport.showsModeButtons = false
        let shownBefore = [scrubber, transport, volume].map(\.frame.minY)
        var barY = bounds.height
        if !hidesFooter {
            bottom -= 10
            barY = bottom - 44
            let barLeft = left + 44
            let barWidth = width - 88
            let buttons: [NSView] = [lyricsButton, routePicker, devicesButton, queueButton]
            let spacing = (barWidth - 44 * 4) / 3
            for (index, button) in buttons.enumerated() {
                button.frame = CGRect(x: barLeft + CGFloat(index) * (44 + spacing), y: barY, width: 44, height: 44)
            }
            // The lyrics and queue pages keep the controls above the footer.
            bottom = barY - 18
            volume.frame = CGRect(x: left + inset, y: bottom - MacCapsuleSlider.height, width: controlsWidth, height: MacCapsuleSlider.height)
            bottom = volume.frame.minY
            let transportHeight = transport.height + NowPlayingMetrics.transportPadding * 2
            transport.frame = CGRect(
                x: left + inset, y: bottom - transportHeight + NowPlayingMetrics.transportPadding,
                width: controlsWidth, height: transport.height
            )
            bottom -= transportHeight
            scrubber.frame = CGRect(x: left + inset, y: bottom - MacScrubberView.height, width: controlsWidth, height: MacScrubberView.height)
            bottom = scrubber.frame.minY
            if panel == nil {
                bottom -= 8 + 6 + coverTitle.height
            }
        }

        // The cover page groups the cover, the song and the controls as the
        // web player does, in the middle of the space over the footer.
        let group = MacCoverGroup(
            area: CGRect(x: left + inset, y: groupTop, width: controlsWidth, height: max(barY - groupTop, 0)),
            titleHeight: coverTitle.height, transportHeight: transport.height
        )
        compactCover = group.cover
        if panel == nil {
            coverTitle.frame = group.title
            scrubber.frame = group.scrubber
            transport.frame = group.transport
            volume.frame = group.volume
        }
        moveCompactControls(from: shownBefore)

        // The content between them.
        content.frame = CGRect(x: left, y: y, width: width, height: max(bottom - y, 0))
        let bounds = content.bounds
        let metadataHeight = headerTitle.height
        let layout = NowPlayingCompactLayout(bounds: bounds, titleHeight: 0, headerMetadataHeight: metadataHeight)
        compact = layout
        headerButton.frame = layout.headerArtwork
        headerButton.isHidden = panel == nil
        headerMetadata.frame = layout.headerMetadata
        headerTitle.frame = headerMetadata.bounds
        queueMetadata.frame = layout.headerMetadata
        queueTitle.frame = queueMetadata.bounds
        lyricsReveal.frame = CGRect(x: 0, y: metadataHeight + 16, width: bounds.width, height: max(bounds.height - metadataHeight - 16, 0))
        lyrics.frame = lyricsReveal.bounds
        queueReveal.frame = CGRect(x: inset, y: 0, width: max(bounds.width - inset * 2, 0), height: bounds.height)
        queue.currentHeaderHeight = max(NowPlayingMetrics.headerArtworkSide, metadataHeight)
        queue.frame = queueReveal.bounds
    }

    /// The compact controls go between the cover page's group and the foot of
    /// the lyrics and queue pages on the presentation spring, as the cover
    /// flies; their frames are already where they land, so clicks reach them.
    private func moveCompactControls(from shownBefore: [CGFloat]) {
        let views = [scrubber, transport, volume]
        let previous = compactControlsPanel
        compactControlsPanel = .some(panel)
        let animates = previous.map { $0 != panel } == true && isPresented && isExpanded
            && window?.inLiveResize != true && !MacAnimation.reduceMotion
        for (view, before) in zip(views, shownBefore) {
            // Another layout pass that leaves the frame alone lets a move run on.
            guard let layer = view.layer, abs(before - view.frame.minY) > 0.5 else { continue }
            guard animates else {
                layer.removeAnimation(forKey: "compactControls")
                continue
            }
            let shownOffset = layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? 0
            let distance = before + shownOffset - view.frame.minY
            let spring = PlayerMotion.presentation
            let animation = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
            animation.keyPath = "transform.translation.y"
            animation.fromValue = distance
            animation.toValue = 0
            animation.duration = animation.settlingDuration
            layer.add(animation, forKey: "compactControls")
        }
    }

    private func layoutWide(top: CGFloat, size: CGSize) {
        compact = nil
        compactCover = nil
        compactControlsPanel = nil
        let columns = NowPlayingColumns(width: size.width)
        let inset = NowPlayingMetrics.playbackInset
        let panelTop = top + Self.topSpace
        let columnBottom = bounds.height - NowPlayingMetrics.wideFooterHeight
        for view in [coverTitle, scrubber, transport, volume, lyricsButton, routePicker, devicesButton, queueButton] as [NSView] {
            view.isHidden = false
        }
        routePicker.isHidden = isRemote
        headerButton.isHidden = true
        let column = CGRect(
            x: columns.centeredPlaybackLeading, y: top,
            width: columns.playbackWidth, height: max(columnBottom - top, 0)
        )
        playback.frame = column
        let width = column.width
        var groupTop: CGFloat = 0
        let capsulesSize = capsules.fittingSize
        capsules.isHidden = capsulesSize.height == 0
        if capsulesSize.height > 0 {
            capsules.frame = CGRect(x: 0, y: Self.topSpace + 4, width: width, height: capsulesSize.height)
            groupTop = capsules.frame.maxY
        }
        // The cover, the song and the controls as one group, as the web
        // player has them, in the middle of the column.
        transport.showsModeButtons = true
        coverTitle.isHidden = false
        let group = MacCoverGroup(
            area: CGRect(x: inset, y: groupTop, width: max(width - inset * 2, 0), height: max(column.height - groupTop, 0)),
            titleHeight: coverTitle.height, transportHeight: transport.height
        )
        coverTitle.frame = group.title
        scrubber.frame = group.scrubber
        transport.frame = group.transport
        volume.frame = group.volume
        wideCover = group.cover.offsetBy(dx: column.minX, dy: column.minY)

        let panelHeight = max(size.height - Self.topSpace - NowPlayingMetrics.wideFooterHeight, 0)
        content.frame = CGRect(x: 0, y: panelTop, width: size.width, height: panelHeight)
        let panelFrame = CGRect(x: columns.panelCenterX - columns.panelWidth / 2, y: 0, width: columns.panelWidth, height: panelHeight)
        lyricsReveal.frame = panelFrame
        lyrics.frame = lyricsReveal.bounds
        // The wide queue's list starts the iPad handle's height under the
        // panel's top, where the SwiftUI player's list started.
        let queueTop = NowPlayingMetrics.grabberHeight
        queueReveal.frame = CGRect(
            x: panelFrame.minX + NowPlayingMetrics.widePanelInset, y: panelFrame.minY + queueTop,
            width: max(panelFrame.width - NowPlayingMetrics.widePanelInset * 2, 0),
            height: max(panelFrame.height - queueTop, 0)
        )
        queue.frame = queueReveal.bounds

        // The footer lines up with the split columns' content.
        let footerY = bounds.height - NowPlayingMetrics.wideFooterHeight + (NowPlayingMetrics.wideFooterHeight - 44) / 2
        var x = columns.outerMargin + inset
        for button in [routePicker, devicesButton] as [NSView] {
            button.frame = CGRect(x: x, y: footerY, width: 44, height: 44)
            x += 44 + 8
        }
        var trailing = size.width - columns.outerMargin - NowPlayingMetrics.widePanelInset
        for button in [queueButton, lyricsButton] {
            trailing -= 44
            button.frame = CGRect(x: trailing, y: footerY, width: 44, height: 44)
            trailing -= 8
        }
    }

    /// Where a toast's bottom edge centers over the open player: above its
    /// controls, never over the transport or the sliders.
    var toastBase: CGPoint {
        let margin: CGFloat = 12
        if usesWideLayout {
            let column = playback.frame
            let offset = panel != nil ? wideSplitOffset : 0
            return CGPoint(x: column.midX + offset, y: column.minY + coverTitle.frame.minY - margin)
        }
        guard !scrubber.isHidden else { return CGPoint(x: content.frame.midX, y: bounds.maxY - 16) }
        let top = coverTitle.isHidden ? scrubber.frame.minY : coverTitle.frame.minY
        return CGPoint(x: content.frame.midX, y: top - margin)
    }

    /// Moves the playback column aside for lyrics or the queue.
    func setWideOffset(_ offset: CGFloat) {
        guard usesWideLayout, let layer = playback.layer else { return }
        CALayer.performWithoutAnimation {
            layer.transform = CATransform3DMakeTranslation(offset, 0, 0)
        }
    }

    /// The wide column's offset beside an open panel.
    var wideSplitOffset: CGFloat {
        NowPlayingColumns(width: bounds.width).playbackOffset(isSplit: true)
    }

    // MARK: Slots

    /// Where the cover goes in `slot`, in this view's coordinates, before it
    /// shrinks while paused; the wide cover without the column's offset.
    func slot(_ slot: NowPlayingArtworkSlot) -> CGRect? {
        switch slot {
        case .wideCover:
            return wideCover
        case .cover:
            return compactCover
        case .header, .queue:
            return compact.map { content.convert($0.headerArtwork, to: self) }
        }
    }

    // MARK: Accessibility

    override func accessibilityPerformCancel() -> Bool {
        context.router.isNowPlayingPresented = false
        return true
    }
}

/// The playback column: moved aside as a whole in the wide layout.
private final class MacPlaybackColumn: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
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
}

/// A flipped view that clips what it holds.
final class MacClipView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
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
}

// MARK: - Title row

/// The song's title and artist with Favorite and More. The compact header's
/// copy is drawn at 17/20 of its size.
final class MacNowPlayingTitleRow: NSView {
    private let context: AppContext
    private let isCompact: Bool
    private let texts = MacPlayerContainerView()
    private let title: MacMarqueeLabel
    private let artist: MacArtistLine
    private let favorite = MacPlayerButton()
    private let more = MacPlayerButton(symbol: "ellipsis", size: 22)
    private let menus: MacSongMenu
    private var showsFavorite = false
    private var isFavorite = false

    var isMarqueeActive = false {
        didSet {
            title.isActive = isMarqueeActive
            artist.isMarqueeActive = isMarqueeActive
        }
    }

    init(context: AppContext, isCompact: Bool) {
        self.context = context
        self.isCompact = isCompact
        title = MacMarqueeLabel(font: PlatformFont.display(.player), color: .white)
        artist = MacArtistLine(context: context)
        menus = MacSongMenu(context: context)
        super.init(frame: .zero)
        wantsLayer = true
        texts.wantsLayer = true
        addSubview(texts)
        texts.addSubview(title)
        texts.addSubview(artist)
        addSubview(favorite)
        addSubview(more)
        title.setAccessibilityRole(.staticText)
        more.tint = .white
        let player = context.player
        let favorites = context.favorites
        let t = context.t
        more.onPress = { [weak self] in
            guard let self else { return }
            more.popUpMenuBelow(menus.nowPlayingMenu())
        }
        favorite.onPress = {
            guard let song = peek({ player.currentSong }) else { return }
            Task { await favorites.toggle(.song, id: song.id) }
        }
        observe { [weak self] in
            let text = PlayerTitles.title(player, t)
            let song = player.currentSong
            let hasMedia = player.hasMedia
            let isFavorite = song.map { favorites.isFavorite(.song, id: $0.id) } ?? false
            let options = PlayerTitles.optionsLabel(player, t)
            guard let self else { return }
            title.text = text
            // A Companion preview is not a library song: it has no favorite.
            showsFavorite = song.map { !$0.isCompanionPreview } ?? false
            favorite.isHidden = !showsFavorite
            setFavorite(isFavorite)
            more.isEnabled = hasMedia
            more.setLabel(options)
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The row's height: the title over the artist, or the buttons.
    var height: CGFloat {
        max(title.lineHeight + 2 + artist.lineHeight, 44)
    }

    private func setFavorite(_ isFavorite: Bool) {
        let changed = isFavorite != self.isFavorite
        self.isFavorite = isFavorite
        favorite.setSymbol(isFavorite ? "heart.fill" : "heart", size: 22, transition: changed)
        favorite.tint = isFavorite ? .systemRed : .white
        favorite.setLabel(context.t(isFavorite ? "options.unlike" : "options.like"))
        if changed, !MacAnimation.reduceMotion {
            favorite.imageView.addSymbolEffect(.bounce, options: .nonRepeating)
        }
    }

    override func layout() {
        super.layout()
        var trailing = bounds.width
        more.frame = CGRect(x: trailing - 44, y: (bounds.height - 44) / 2, width: 44, height: 44)
        trailing -= 44
        if showsFavorite {
            trailing -= 4 + 44
            favorite.frame = CGRect(x: trailing, y: (bounds.height - 44) / 2, width: 44, height: 44)
        }
        let textHeight = title.lineHeight + 2 + artist.lineHeight
        let textWidth = max(trailing - 12, 0)
        // The compact copy keeps the full size's layout and draws smaller.
        let scale = isCompact ? PlayerRevealTiming.compactTitleScale : 1
        texts.frame = CGRect(x: 0, y: (bounds.height - textHeight) / 2, width: textWidth, height: textHeight)
        title.frame = CGRect(x: 0, y: 0, width: textWidth / scale, height: title.lineHeight)
        artist.frame = CGRect(x: 0, y: title.lineHeight + 2, width: textWidth / scale, height: artist.lineHeight)
        if let layer = texts.layer {
            CALayer.performWithoutAnimation {
                layer.transform = layer.transform(scale: scale, about: CGPoint(x: 0, y: 0.5))
            }
        }
    }
}

/// The artist line, opening a menu that goes to the artist or the album.
private final class MacArtistLine: NSView {
    private let context: AppContext
    private let label: MacMarqueeLabel
    private let highlight = CALayer()
    private var hasMenu = false
    private var trackingArea: NSTrackingArea?

    var isMarqueeActive = false {
        didSet { label.isActive = isMarqueeActive }
    }

    var lineHeight: CGFloat { label.lineHeight }

    init(context: AppContext) {
        self.context = context
        label = MacMarqueeLabel(font: PlatformFont.text(.body), color: .white.withAlphaComponent(0.65))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(highlight)
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        highlight.cornerRadius = 6
        highlight.cornerCurve = .continuous
        highlight.opacity = 0
        addSubview(label)
        let player = context.player
        let t = context.t
        observe { [weak self] in
            let subtitle = PlayerTitles.subtitle(player, t) ?? ""
            let song = player.currentSong
            guard let self else { return }
            label.text = subtitle
            hasMenu = song.map { $0.artistId != nil || $0.albumId != nil } ?? false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        label.frame = bounds
        CALayer.performWithoutAnimation {
            highlight.frame = bounds.insetBy(dx: -4, dy: -2)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard hasMenu else { return }
        highlight.animate("opacity", to: Float(1), .easeOut(0.15))
    }

    override func mouseExited(with event: NSEvent) {
        highlight.animate("opacity", to: Float(0), .easeOut(0.15))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard hasMenu, let song = peek({ context.player.currentSong }) else { return }
        let router = context.router
        let t = context.t
        let menu = NSMenu()
        if let artistId = song.artistId {
            menu.addItem(MacMenuItem(t("options.goto.artist"), symbol: "music.mic") {
                router.navigate(to: .artist(id: artistId, name: song.artist))
            })
        }
        if let albumId = song.albumId {
            menu.addItem(MacMenuItem(t("options.goto.album"), symbol: "square.stack") {
                router.navigate(to: .album(id: albumId, preview: nil))
            })
        }
        popUpMenuBelow(menu)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { hasMenu ? .menuButton : .staticText }
    override func accessibilityLabel() -> String? { label.text }
    override func accessibilityPerformPress() -> Bool {
        guard hasMenu, let event = NSApp.currentEvent else { return false }
        mouseDown(with: event)
        return true
    }
}

// MARK: - Cover page

/// The cover page grouped as the web player has it: the cover, the song 16
/// points below, then the controls (28 above the scrubber, 20 between rows,
/// a transport row at least 56 tall, 28 below the volume), one group in the
/// middle of `area`. Extra height goes above and below the group, and a
/// short window shrinks the cover, never the gaps. The cover is as wide as
/// the controls at most, and stays 12 points clear of the area's top.
private struct MacCoverGroup {
    static let titleGap: CGFloat = 16
    static let controlsGap: CGFloat = 28
    static let rowGap: CGFloat = 20
    static let bottomPadding: CGFloat = 28
    static let transportRow: CGFloat = 56
    static let topClearance: CGFloat = 12

    let cover: CGRect
    let title: CGRect
    let scrubber: CGRect
    let transport: CGRect
    let volume: CGRect

    init(area: CGRect, titleHeight: CGFloat, transportHeight: CGFloat) {
        let row = max(Self.transportRow, transportHeight)
        let controls = Self.titleGap + titleHeight + Self.controlsGap + MacScrubberView.height + Self.rowGap
            + row + Self.rowGap + MacCapsuleSlider.height + Self.bottomPadding
        let room = area.height - Self.topClearance
        let side = max(min(area.width, room - controls), 0)
        let height = side + controls
        var y = area.minY + Self.topClearance + max((room - height) / 2, 0)
        cover = CGRect(x: area.midX - side / 2, y: y, width: side, height: side)
        y += side + Self.titleGap
        title = CGRect(x: area.minX, y: y, width: area.width, height: titleHeight)
        y += titleHeight + Self.controlsGap
        scrubber = CGRect(x: area.minX, y: y, width: area.width, height: MacScrubberView.height)
        y += MacScrubberView.height + Self.rowGap
        transport = CGRect(x: area.minX, y: y + (row - transportHeight) / 2, width: area.width, height: transportHeight)
        y += row + Self.rowGap
        volume = CGRect(x: area.minX, y: y, width: area.width, height: MacCapsuleSlider.height)
    }
}

// MARK: - Pieces

/// Lyrics or the queue: black on a white circle while its page shows.
private final class MacPanelButton: MacPlayerButton {
    private let circle = CALayer()
    private var isOn = false

    init(symbol: String) {
        super.init(symbol: symbol, size: PlatformFont.text(.title3).pointSize, weight: .medium)
        feedback = .dim(scale: 0.9)
        circle.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        circle.opacity = 0
        layer?.insertSublayer(circle, at: 0)
        tint = .white.withAlphaComponent(0.7)
    }

    func setOn(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        circle.animate("opacity", to: Float(on ? 1 : 0), animated ? .easeInOut(PlayerMotion.toggleDuration) : .none)
        tint = on ? .black : .white.withAlphaComponent(0.7)
    }

    override func isAccessibilitySelected() -> Bool { isOn }

    override func layout() {
        super.layout()
        CALayer.performWithoutAnimation {
            circle.frame = bounds
            circle.cornerRadius = min(bounds.width, bounds.height) / 2
        }
    }
}

/// Previous, Play/Pause and Next as large symbols that light a circle while
/// pressed, with Shuffle and Repeat at the ends in the wide layout.
private final class MacTransport: NSView {
    private let context: AppContext
    private let shuffle = MacModeButton(mode: .shuffle)
    private let repeatButton = MacModeButton(mode: .repeat)
    private let previous: MacPlayerButton
    private let play: MacPlayerButton
    private let next: MacPlayerButton
    private static let scale = NowPlayingMetrics.transportScale
    private var isPlayingShown: Bool?
    private var isRadio = false

    var showsModeButtons = false {
        didSet { if showsModeButtons != oldValue { needsLayout = true } }
    }

    var height: CGFloat { max(42 * Self.scale * 1.9, 44) }

    init(context: AppContext) {
        self.context = context
        previous = MacPlayerButton(symbol: "backward.fill", size: 28 * Self.scale, weight: .regular)
        play = MacPlayerButton()
        next = MacPlayerButton(symbol: "forward.fill", size: 28 * Self.scale, weight: .regular)
        super.init(frame: .zero)
        wantsLayer = true
        for button in [previous, play, next] {
            button.feedback = .circle
            button.tint = .white
            addSubview(button)
        }
        for mode in [shuffle, repeatButton] {
            mode.feedback = .circle
            addSubview(mode)
        }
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
            self.isRadio = isRadio
            if isPlayingShown != isPlaying {
                isPlayingShown = isPlaying
                play.setSymbol(isPlaying ? "pause.fill" : "play.fill", size: 42 * Self.scale, weight: .regular)
            }
            play.setLabel(t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
            previous.setLabel(t("player.tooltips.previous"))
            next.setLabel(t("player.tooltips.next"))
            shuffle.update(isOn: isShuffle, repeatMode: repeatMode, t: t)
            repeatButton.update(isOn: repeatMode != .off, repeatMode: repeatMode, t: t)
            for button in [previous, play, next, shuffle, repeatButton] {
                button.isEnabled = hasMedia
                button.disabledAlpha = 0.4
            }
            for mode in [shuffle, repeatButton] {
                mode.isEnabled = hasMedia && !isRadio
                mode.disabledAlpha = hasMedia ? 0.35 : 0.4
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let skip = max(28 * Self.scale * 1.9, 44)
        let main = max(42 * Self.scale * 1.9, 44)
        let mode: CGFloat = 44
        shuffle.isHidden = !showsModeButtons
        repeatButton.isHidden = !showsModeButtons
        // Spacers share what is left between the buttons, as in an HStack.
        var items: [(NSView, CGFloat)] = [(previous, skip), (play, main), (next, skip)]
        if showsModeButtons { items = [(shuffle, mode)] + items + [(repeatButton, mode)] }
        let fixed = items.reduce(0) { $0 + $1.1 }
        let spacers = CGFloat(showsModeButtons ? 4 : 4)
        let gap = max((bounds.width - fixed) / spacers, 0)
        var x: CGFloat = showsModeButtons ? 0 : gap
        for (index, (view, width)) in items.enumerated() {
            view.frame = CGRect(x: x, y: (bounds.height - width) / 2, width: width, height: width)
            x += width
            if showsModeButtons ? index < items.count - 1 : true { x += gap }
        }
    }
}

/// Remote control and the sleep timer, when they apply.
private final class MacStatusCapsules: NSView {
    private let context: AppContext
    private let remote = MacGlassView()
    private let remoteIcon = MacSymbolView()
    private let remoteLabel = MacLabel.make(font: PlatformFont.text(.footnote, weight: .semibold), color: .white)
    private let exit = MacTextButton()
    private let sleep = MacGlassView()
    private let sleepIcon = MacSymbolView()
    private let sleepLabel = MacLabel.make(font: MacLabel.digits(.footnote, weight: .semibold), color: .white)
    private let sleepButton = MacPlayerButton()
    private let menus: MacSongMenu
    private var showsRemote = false
    private var showsSleep = false
    private var timer: SleepTimerState = .off
    private lazy var ticker = MacTicker(interval: 1) { [weak self] in self?.updateSleepText() }

    init(context: AppContext) {
        self.context = context
        menus = MacSongMenu(context: context)
        super.init(frame: .zero)
        wantsLayer = true
        let font = PlatformFont.text(.footnote, weight: .semibold)
        remoteIcon.image = MacSymbol.image("hifispeaker.fill", size: font.pointSize, weight: .semibold)
        remoteIcon.contentTintColor = .white
        sleepIcon.image = MacSymbol.image("moon.zzz.fill", size: font.pointSize, weight: .semibold)
        sleepIcon.contentTintColor = .white
        addSubview(remote)
        addSubview(sleep)
        for view in [remoteIcon, remoteLabel, exit] as [NSView] { remote.contentView.addSubview(view) }
        for view in [sleepIcon, sleepLabel, sleepButton] as [NSView] { sleep.contentView.addSubview(view) }
        sleepButton.feedback = .dim(scale: 1)
        sleepButton.onPress = { [weak self] in
            guard let self else { return }
            sleepButton.popUpMenuBelow(menus.sleepTimerMenu())
        }
        let player = context.player
        let coordination = context.coordination
        let t = context.t
        exit.onPress = { coordination.stopControlling() }
        observe { [weak self] in
            let target = player.target
            let timer = player.sleepTimer
            guard let self else { return }
            if case let .remote(_, name) = target {
                showsRemote = true
                remoteLabel.stringValue = t("settings.crossDevice.playback.controllingDevice", ["name": name])
            } else {
                showsRemote = false
            }
            exit.setTitle(
                t("settings.crossDevice.playback.exitControl"), font: PlatformFont.text(.footnote, weight: .semibold),
                color: .theme(.primary)
            )
            self.timer = timer
            showsSleep = timer.isActive
            sleepButton.setLabel(t("player.sleepTimer.title"))
            ticker.setRunning(showsSleep)
            updateSleepText()
            remote.isHidden = !showsRemote
            sleep.isHidden = !showsSleep
            superview?.needsLayout = true
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private func updateSleepText() {
        let t = context.t
        switch timer {
        case .off:
            sleepLabel.stringValue = ""
        case .endOfTrack:
            sleepLabel.stringValue = t("player.sleepTimer.endOfTrack")
        case let .countdown(endsAt):
            sleepLabel.stringValue = t(
                "player.sleepTimer.remaining", ["time": Formatters.clock(max(endsAt.timeIntervalSinceNow, 0))]
            )
        }
        needsLayout = true
    }

    private var capsuleHeight: CGFloat {
        ceil(remoteLabel.intrinsicContentSize.height) + 14
    }

    override var fittingSize: NSSize {
        guard showsRemote || showsSleep else { return .zero }
        return NSSize(width: NSView.noIntrinsicMetric, height: capsuleHeight)
    }

    private func remoteWidth(maximum: CGFloat) -> CGFloat {
        let content = remoteIcon.intrinsicContentSize.width + 6 + remoteLabel.intrinsicContentSize.width
            + 10 + exit.intrinsicContentSize.width
        return min(content + 24, maximum)
    }

    private var sleepWidth: CGFloat {
        sleepIcon.intrinsicContentSize.width + 6 + sleepLabel.intrinsicContentSize.width + 24
    }

    override func layout() {
        super.layout()
        let height = capsuleHeight
        var widths: [(MacGlassView, CGFloat)] = []
        if showsRemote { widths.append((remote, remoteWidth(maximum: bounds.width - (showsSleep ? sleepWidth + 8 : 0)))) }
        if showsSleep { widths.append((sleep, sleepWidth)) }
        let total = widths.reduce(0) { $0 + $1.1 } + CGFloat(max(widths.count - 1, 0)) * 8
        var x = (bounds.width - total) / 2
        for (view, width) in widths {
            view.frame = CGRect(x: x, y: 0, width: width, height: height)
            view.cornerRadius = height / 2
            x += width + 8
        }
        layoutRemote(height: height)
        layoutSleep(height: height)
    }

    private func layoutRemote(height: CGFloat) {
        let icon = remoteIcon.intrinsicContentSize
        let exitSize = exit.intrinsicContentSize
        remoteIcon.frame = CGRect(x: 12, y: (height - icon.height) / 2, width: icon.width, height: icon.height)
        let labelWidth = max(remote.bounds.width - 24 - icon.width - 6 - 10 - exitSize.width, 0)
        let labelHeight = remoteLabel.intrinsicContentSize.height
        remoteLabel.frame = CGRect(x: remoteIcon.frame.maxX + 6, y: (height - labelHeight) / 2, width: labelWidth, height: labelHeight)
        exit.frame = CGRect(x: remoteLabel.frame.maxX + 10, y: (height - exitSize.height) / 2, width: exitSize.width, height: exitSize.height)
    }

    private func layoutSleep(height: CGFloat) {
        let icon = sleepIcon.intrinsicContentSize
        let label = sleepLabel.intrinsicContentSize
        sleepIcon.frame = CGRect(x: 12, y: (height - icon.height) / 2, width: icon.width, height: icon.height)
        sleepLabel.frame = CGRect(x: sleepIcon.frame.maxX + 6, y: (height - label.height) / 2, width: label.width, height: label.height)
        sleepButton.frame = sleep.contentView.bounds
    }
}

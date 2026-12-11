import AonsokuKit
import AppKit
import AVKit
import QuartzCore

/// Now Playing on a Mac, laid out in every window as the web player's
/// desktop layout: the cover over its own colors, shrinking while paused,
/// the song with Favorite and More, the scrubber, transport and volume as one
/// group in a playback column, lyrics or the queue in a side panel, and two
/// Liquid Glass capsules in the bottom corners: AirPlay and Aonsoku devices
/// on the left, lyrics and the queue on the right.
///
/// It lays out the cover's slot and reports it (`slot(_:)`); `MacPlayerView`
/// places the cover and slides the playback column aside for the panel.
/// There is no handle: the toolbar's chevron, Esc and ⌃⌘I close it.
final class MacNowPlayingView: NSView {
    /// The space between the toolbar and the status capsules and the side
    /// panel: what is left of the iPad handle's 44 points under the SwiftUI
    /// player's 32-point title bar once the 52-point toolbar takes its place.
    private static let topSpace: CGFloat = 24
    /// The corner capsules: their inset from the window's edges, their
    /// height, and the space around the buttons inside them, so the
    /// capsules and the lit circles are concentric with the window.
    private static let capsuleInset: CGFloat = 12
    private static let capsuleHeight: CGFloat = 44
    private static let capsulePadding: CGFloat = 4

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
    private let outputGlass = MacGlassView()
    private let panelGlass = MacGlassView()
    private let lyrics: MacLyricsPanel
    private let queue: MacQueuePanel
    private let sidePanel: MacSidePanel

    private var panel: NowPlayingPanel?
    private var isPresented = false
    private var isExpanded = false
    private var isRadio = false
    private var isRemote = false
    private var hasMedia = false
    private var cover: CGRect?
    /// The playback column's frame sits where it rests, beside the panel or
    /// in the middle, so clicks reach what shows; while it slides, its
    /// layer covers the way from where it shows.
    private var columnRestOffset: CGFloat = 0
    private var columnShownOffset: CGFloat = 0
    private var lyricsTask: Task<Void, Never>?
    private var loadedLyricsSong: String??

    /// The cover's slot changed place.
    var onSlotsChange: (() -> Void)?

    init(context: AppContext, state: NowPlayingState) {
        self.context = context
        self.state = state
        capsules = MacStatusCapsules(context: context)
        coverTitle = MacNowPlayingTitleRow(context: context)
        scrubber = MacScrubberView(context: context)
        transport = MacTransport(context: context)
        volume = MacVolumeView(context: context)
        lyricsButton = MacPanelButton(symbol: "quote.bubble")
        queueButton = MacPanelButton(symbol: "list.bullet")
        devicesButton = MacPlayerButton()
        lyrics = MacLyricsPanel(context: context)
        queue = MacQueuePanel(context: context)
        sidePanel = MacSidePanel(lyrics: lyrics, queue: queue)
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        // Every window takes the side-by-side layout, whose queue lists
        // what plays next without the playing song.
        state.usesWideLayout = true
        queue.showsCurrentTrack = false
        transport.showsModeButtons = true

        addSubview(sidePanel)
        addSubview(playback)
        for view in [capsules, coverTitle, scrubber, transport, volume] as [NSView] { playback.addSubview(view) }
        addSubview(outputGlass)
        addSubview(panelGlass)
        for view in [routePicker, devicesButton] as [NSView] { outputGlass.contentView.addSubview(view) }
        for view in [lyricsButton, queueButton] { panelGlass.contentView.addSubview(view) }

        routePicker.isRoutePickerButtonBordered = false
        routePicker.setRoutePickerButtonColor(.white.withAlphaComponent(0.65), for: .normal)
        routePicker.setRoutePickerButtonColor(.white, for: .active)
        devicesButton.feedback = .touch
        sidePanel.show(nil, animated: false)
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
        state.prepareQueueForPresentation = { [weak self] in self?.queue.prepareForPresentation() }
    }

    private func toggle(_ target: NowPlayingPanel) {
        state.select(panel == target ? nil : target)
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
            self.panel = panel
            self.isPresented = isPresented
            self.isExpanded = isExpanded
            self.hasMedia = hasMedia
            self.isRadio = isRadio
            self.isRemote = isRemote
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
            routePicker.label = t("native.mac.player.airPlay")
            routePicker.isHidden = isRemote
            if panelChanged { sidePanel.show(panel, animated: true) }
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
                if isRadio, peek({ state.panel }) != nil { state.select(nil) }
            }
        }
        observe { [weak self] in
            _ = player.currentSong?.id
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
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let top = safeAreaInsets.top
        let columns = MacDeskColumns(width: bounds.width)
        let columnBottom = bounds.height - NowPlayingMetrics.wideFooterHeight

        // The playback column stands in the middle, or beside the panel;
        // `MacPlayerView` slides it between them. The status capsules go at
        // its top and the group in the middle of the rest, over the footer.
        let column = CGRect(
            x: columns.playbackLeft, y: top,
            width: columns.playbackWidth, height: max(columnBottom - top, 0)
        )
        columnRestOffset = panel != nil ? columns.splitOffset : 0
        playback.frame = column.offsetBy(dx: columnRestOffset, dy: 0)
        applyColumnOffset()
        var groupTop: CGFloat = 0
        let capsulesSize = capsules.fittingSize
        capsules.isHidden = capsulesSize.height == 0
        if capsulesSize.height > 0 {
            capsules.frame = CGRect(x: 0, y: Self.topSpace + 4, width: column.width, height: capsulesSize.height)
            groupTop = capsules.frame.maxY
        }
        let groupWidth = min(column.width, MacCoverGroup.maxWidth)
        let group = MacCoverGroup(
            area: CGRect(
                x: (column.width - groupWidth) / 2, y: groupTop,
                width: groupWidth, height: max(column.height - groupTop, 0)
            ),
            titleHeight: coverTitle.height, transportHeight: transport.height
        )
        coverTitle.frame = group.title
        scrubber.frame = group.scrubber
        transport.frame = group.transport
        volume.frame = group.volume
        cover = group.cover.offsetBy(dx: column.minX, dy: column.minY)

        // The side panel's place, kept while it is closed.
        let panelTop = top + Self.topSpace
        sidePanel.frame = CGRect(
            x: columns.panelLeft, y: panelTop,
            width: columns.panelWidth, height: max(columnBottom - panelTop, 0)
        )

        // The capsules sit in the bottom corners, in the footer's band.
        let outputs = ([routePicker, devicesButton] as [NSView]).filter { !$0.isHidden }
        placeCapsule(outputGlass, buttons: outputs, leading: true)
        placeCapsule(panelGlass, buttons: [lyricsButton, queueButton], leading: false)
        onSlotsChange?()
    }

    /// Lays `buttons` in a row of circles inside `glass`, a capsule in the
    /// bottom-leading or bottom-trailing corner.
    private func placeCapsule(_ glass: MacGlassView, buttons: [NSView], leading: Bool) {
        let pad = Self.capsulePadding
        let side = Self.capsuleHeight - pad * 2
        let width = CGFloat(buttons.count) * side + pad * 2
        let x = leading ? Self.capsuleInset : bounds.width - Self.capsuleInset - width
        glass.isHidden = buttons.isEmpty
        glass.frame = CGRect(
            x: x, y: bounds.height - Self.capsuleInset - Self.capsuleHeight,
            width: width, height: Self.capsuleHeight
        )
        glass.cornerRadius = Self.capsuleHeight / 2
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: pad + CGFloat(index) * side, y: pad, width: side, height: side)
        }
    }

    /// Where a toast's bottom edge centers over the open player: above the
    /// song and the controls, never over the transport or the sliders.
    var toastBase: CGPoint {
        let column = playback.frame
        return CGPoint(x: column.midX, y: column.minY + coverTitle.frame.minY - 12)
    }

    /// Shows the playback column `offset` from the middle of the window.
    func setWideOffset(_ offset: CGFloat) {
        columnShownOffset = offset
        applyColumnOffset()
    }

    private func applyColumnOffset() {
        guard let layer = playback.layer else { return }
        CALayer.performWithoutAnimation {
            layer.transform = CATransform3DMakeTranslation(columnShownOffset - columnRestOffset, 0, 0)
        }
    }

    /// The playback column's offset beside an open panel: to the middle of
    /// the window's left half.
    var wideSplitOffset: CGFloat {
        MacDeskColumns(width: bounds.width).splitOffset
    }

    // MARK: Slots

    /// Where the cover goes, in this view's coordinates, before it shrinks
    /// while paused and without the column's offset. Every page keeps it in
    /// the playback column.
    func slot(_ slot: NowPlayingArtworkSlot) -> CGRect? {
        cover
    }

    // MARK: Events

    override var mouseDownCanMoveWindow: Bool {
        isInToolbarStrip(event: nil)
    }

    override func mouseDown(with event: NSEvent) {
        if isInToolbarStrip(event: event) { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        if isInToolbarStrip(event: event) { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if isInToolbarStrip(event: event) { super.mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    private func isInToolbarStrip(event: NSEvent?) -> Bool {
        let location = event?.locationInWindow ?? window?.mouseLocationOutsideOfEventStream
        guard let location else { return false }
        return convert(location, from: nil).y <= MacToolbarLayout.height
    }

    // MARK: Accessibility

    override func accessibilityPerformCancel() -> Bool {
        context.router.isNowPlayingPresented = false
        return true
    }
}

/// The web player's desktop columns (`wide-layout.ts`): the playback column,
/// at most 500 points, stands in the middle of the window and slides to the
/// middle of its left half for the side panel, which fills the right half
/// from 16 points past the middle to 92.5% of the window, at least 40 points
/// from its edge.
private struct MacDeskColumns {
    let playbackWidth: CGFloat
    let playbackLeft: CGFloat
    let panelLeft: CGFloat
    let panelWidth: CGFloat
    let splitOffset: CGFloat

    init(width: CGFloat) {
        let margin: CGFloat = 40
        let gap: CGFloat = 32
        playbackWidth = min(500, max(width - 2 * margin - gap, 0) * 0.44)
        playbackLeft = (width - playbackWidth) / 2
        panelLeft = width / 2 + gap / 2
        panelWidth = max(min(width - margin, width * 0.925) - panelLeft, 0)
        splitOffset = -width / 4
    }
}

/// The playback column: moved aside as a whole for the side panel.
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

/// The song's title and artist with Favorite and More.
final class MacNowPlayingTitleRow: NSView {
    private let context: AppContext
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

    init(context: AppContext) {
        self.context = context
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
        favorite.feedback = .touch
        more.feedback = .touch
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
        texts.frame = CGRect(x: 0, y: (bounds.height - textHeight) / 2, width: textWidth, height: textHeight)
        title.frame = CGRect(x: 0, y: 0, width: textWidth, height: title.lineHeight)
        artist.frame = CGRect(x: 0, y: title.lineHeight + 2, width: textWidth, height: artist.lineHeight)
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

// MARK: - Playback group

/// The playback column's content grouped as the web player's: the cover, the
/// song 16 points below, then the controls (28 above the scrubber, 20 between
/// rows, a transport row at least 56 tall, 28 below the volume), one group in
/// the middle of `area`. Extra height goes above and below the group, and a
/// short window shrinks the cover, never the gaps. The cover is as wide as
/// the controls at most, and stays 12 points clear of the area's top.
private struct MacCoverGroup {
    /// The web's content width: the group is at most this wide.
    static let maxWidth: CGFloat = 480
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

// MARK: - Side panel

/// Lyrics or the queue beside the playback column, as the web player's
/// desktop panel: its place stays while it is closed and it fades in and out
/// there; lyrics and the queue swap inside it, the outgoing page sliding 20
/// points left as it fades and the incoming one coming from 20 points right
/// once it has gone (`AnimatePresence` in `wait` mode). A closed panel and a
/// hidden page keep their state but take no clicks and are hidden from
/// VoiceOver.
private final class MacSidePanel: NSView {
    static let fadeDuration = 0.24
    static let swapDuration = 0.2
    static let swapSlide: CGFloat = 20

    private let lyricsPage = MacSidePanelPage()
    private let queuePage = MacSidePanelPage()
    private var panel: NowPlayingPanel?

    init(lyrics: NSView, queue: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        for (page, content) in [(lyricsPage, lyrics), (queuePage, queue)] {
            page.addSubview(content)
            addSubview(page)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func show(_ panel: NowPlayingPanel?, animated: Bool) {
        let previous = self.panel
        self.panel = panel
        let reduceMotion = MacAnimation.reduceMotion
        let fade: MacAnimation = !animated ? .none
            : reduceMotion ? .linear(PlayerMotion.reducedDuration) : .easeInOut(Self.fadeDuration)
        layer?.animate("opacity", to: Float(panel != nil ? 1 : 0), fade)
        // Between lyrics and the queue the incoming page waits for the other.
        let waits = previous != nil && panel != nil
        for (page, kind) in [(lyricsPage, NowPlayingPanel.lyrics), (queuePage, .queue)] {
            page.show(panel == kind, delay: waits ? Self.swapDuration : 0, animated: animated)
        }
    }

    override func layout() {
        super.layout()
        lyricsPage.frame = bounds
        // The queue's list starts the iPad handle's height under the panel's
        // top, where the SwiftUI player's list started.
        let top = NowPlayingMetrics.grabberHeight
        let inset = NowPlayingMetrics.widePanelInset
        queuePage.frame = CGRect(
            x: inset, y: top, width: max(bounds.width - inset * 2, 0), height: max(bounds.height - top, 0)
        )
        for page in [lyricsPage, queuePage] {
            page.subviews.first?.frame = page.bounds
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard panel != nil else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        panel != nil ? super.accessibilityChildren() : []
    }
}

/// Lyrics or the queue in the side panel.
private final class MacSidePanelPage: NSView {
    private var isShown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Comes in from the right after `delay`, or leaves to the left.
    func show(_ shown: Bool, delay: Double, animated: Bool) {
        guard let layer, shown != isShown || !animated else { return }
        isShown = shown
        guard animated else {
            layer.animate(opacity: shown ? 1 : 0, .none)
            return
        }
        let reduceMotion = MacAnimation.reduceMotion
        let slide = reduceMotion ? 0 : MacSidePanel.swapSlide
        let timing: MacAnimation = reduceMotion
            ? .linear(PlayerMotion.reducedDuration)
            : .curve(0.4, 0, 0.2, 1, duration: MacSidePanel.swapDuration, delay: shown ? delay : 0)
        // A page that has gone comes back from the right; one still on its
        // way out turns back from where it is.
        let returns = shown && (layer.presentation() ?? layer).opacity < 0.01
        let transform = { (x: CGFloat) in NSValue(caTransform3D: layer.transform(offset: CGPoint(x: x, y: 0))) }
        layer.animate("transform", to: transform(shown ? 0 : -slide), timing, from: returns ? transform(slide) : nil)
        layer.animate("opacity", to: Float(shown ? 1 : 0), timing, from: returns ? Float(0) : nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isShown else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        isShown ? super.accessibilityChildren() : []
    }
}

// MARK: - Pieces

/// Lyrics or the queue: black on a white circle while its page shows.
private final class MacPanelButton: MacPlayerButton {
    private let circle = CALayer()
    private var isOn = false

    init(symbol: String) {
        super.init(symbol: symbol, size: PlatformFont.text(.title3).pointSize, weight: .medium)
        feedback = .touch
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
        // The SwiftUI capsule was a plain menu button's label.
        sleepButton.feedback = .plain
        sleepButton.pressTarget = sleep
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

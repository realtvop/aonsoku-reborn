import AonsokuKit
import AppKit
import QuartzCore

/// The floating player bar's controls, after the iPad's `PadPlayerBar`:
/// Shuffle, the transport and Repeat; the song's artwork slot and metadata;
/// then Favorite and More, Lyrics, Queue and Devices (fewer in narrow bars).
/// Play is a plain Play/Pause symbol and active modes carry the web
/// player's dot. A click on the song opens Now Playing, and Lyrics and Queue
/// open it on that page. A thin progress line runs under the song and its
/// actions and turns into a scrubber under the pointer.
///
/// It draws the iPad's layout at `PlayerBarLayout.scale`, so the glass and
/// everything in it shrink together. The cover is not drawn here: the
/// player's one `MacPlayerArtworkView` sits over the slot, and `overlay`,
/// which the player puts above the cover, holds the progress line and the
/// blur behind its expanded scrubber.
final class MacPlayerBarView: NSView {
    private let context: AppContext
    private let state: NowPlayingState
    private let menus: MacSongMenu
    private static let scale = PlayerBarLayout.scale

    private let shuffle: MacModeButton
    private let previous: MacPlayerButton
    private let play: MacPlayerButton
    private let next: MacPlayerButton
    private let repeatButton: MacModeButton
    private let trackControls = NSView()
    private let songArea: MacBarSongArea
    private let favorite: MacPlayerButton
    private let more: MacPlayerButton
    private let lyrics: MacPlayerButton
    private let queue: MacPlayerButton
    private let devices: MacPlayerButton
    private let progress: MacMiniProgressView
    /// The progress line and its blur, laid out in this view's coordinates;
    /// the player keeps it on the bar's frame, above the cover.
    let overlay: MacBarOverlayView
    private var trackingArea: NSTrackingArea?

    private var layoutWidth = PlayerBarLayout(width: 0)
    private var hasMedia = false
    private var canScrub = false
    private var showsFavorite = false
    private var isRemote = false
    private var isFavorite = false
    private var isPlayingShown: Bool?
    private var pointer: CGPoint?
    private var isScrubbing = false
    private(set) var hover: PlayerBarHoverTarget = .none

    /// The pointer moved onto the cover or the scrubber, or off them.
    var onHoverChange: ((PlayerBarHoverTarget) -> Void)?

    /// Hover and the moving parts only while the bar shows and nothing
    /// covers it.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            songArea.setMarqueeActive(isActive)
            progress.isActive = isActive
            if !isActive { pointer = nil }
            updateHover(animated: false)
        }
    }

    init(context: AppContext, state: NowPlayingState) {
        self.context = context
        self.state = state
        menus = MacSongMenu(context: context)
        let s = Self.scale
        shuffle = MacModeButton(mode: .shuffle, symbolSize: 13 * s, dotSize: 3.5 * s, dotOffsetY: -7.5 * s)
        repeatButton = MacModeButton(mode: .repeat, symbolSize: 13 * s, dotSize: 3.5 * s, dotOffsetY: -7.5 * s)
        previous = MacPlayerButton(symbol: "backward.fill", size: 19 * s)
        play = MacPlayerButton()
        next = MacPlayerButton(symbol: "forward.fill", size: 19 * s)
        songArea = MacBarSongArea(context: context, scale: s)
        favorite = MacPlayerButton(symbol: "heart", size: 17 * s)
        more = MacPlayerButton(symbol: "ellipsis", size: 17 * s)
        lyrics = MacPlayerButton(symbol: "quote.bubble", size: 17 * s)
        queue = MacPlayerButton(symbol: "list.bullet", size: 17 * s)
        devices = MacPlayerButton(symbol: "hifispeaker.and.homepod", size: 16 * s)
        progress = MacMiniProgressView(context: context, scale: s)
        overlay = MacBarOverlayView(progress: progress, scale: s)
        super.init(frame: .zero)
        wantsLayer = true
        trackControls.wantsLayer = true
        play.feedback = .dim(scale: 0.9)
        for mode in [shuffle, repeatButton] { mode.offColor = .secondaryLabelColor }
        for view in [shuffle, previous, play, next, repeatButton] { addSubview(view) }
        addSubview(trackControls)
        trackControls.addSubview(songArea)
        trackControls.addSubview(favorite)
        trackControls.addSubview(more)
        for view in [lyrics, queue, devices] { addSubview(view) }
        setAccessibilityElement(false)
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
        let player = context.player
        let router = context.router
        let favorites = context.favorites
        shuffle.onPress = { player.toggleShuffle() }
        repeatButton.onPress = { player.cycleRepeat() }
        previous.onPress = { player.previous() }
        play.onPress = { player.togglePlayPause() }
        next.onPress = { player.next() }
        favorite.onPress = {
            guard let song = peek({ player.currentSong }) else { return }
            Task { await favorites.toggle(.song, id: song.id) }
        }
        more.onPress = { [weak self] in
            guard let self else { return }
            more.popUpMenuBelow(menus.nowPlayingMenu())
        }
        lyrics.onPress = { [weak self] in self?.open(.lyrics) }
        queue.onPress = { [weak self] in self?.open(.queue) }
        devices.onPress = { router.present(.devices) }
        songArea.onOpen = { [weak self] in self?.openNowPlaying() }
        songArea.menuProvider = { [weak self] in
            guard let self, peek({ player.hasMedia }) else { return nil }
            return menus.nowPlayingMenu()
        }
        progress.onScrubbingChange = { [weak self] scrubbing in
            self?.isScrubbing = scrubbing
            self?.updateHover(animated: true)
        }
    }

    private func openNowPlaying() {
        let player = context.player
        guard peek({ player.hasMedia }) else { return }
        context.router.presentNowPlaying()
    }

    /// Opens Now Playing on lyrics or the queue, like the full player's page
    /// buttons. The queue first returns to the current song.
    private func open(_ panel: NowPlayingPanel) {
        let player = context.player
        guard peek({ player.hasMedia }) else { return }
        if panel == .queue { state.prepareQueueForPresentation?() }
        state.panel = panel
        context.router.presentNowPlaying()
    }

    // MARK: State

    private func observeStores() {
        let player = context.player
        let favorites = context.favorites
        let t = context.t
        observe { [weak self] in
            let hasMedia = player.hasMedia
            let isPlaying = player.isPlaying
            let isRadio = player.isRadio
            let song = player.currentSong
            let isRemote = player.target.isRemote
            let isShuffle = player.isShuffleActive
            let repeatMode = player.repeatMode
            let duration = player.clock.duration
            let isFavorite = song.map { favorites.isFavorite(.song, id: $0.id) } ?? false
            let optionsLabel = PlayerTitles.optionsLabel(player, t)
            guard let self else { return }
            self.hasMedia = hasMedia
            canScrub = song != nil && !isRadio && duration > 0
            showsFavorite = song.map { !$0.isCompanionPreview } ?? false
            self.isRemote = isRemote
            setPlaying(isPlaying)
            shuffle.update(isOn: isShuffle, repeatMode: repeatMode, t: t)
            repeatButton.update(isOn: repeatMode != .off, repeatMode: repeatMode, t: t)
            for button in [previous, play, next] { button.isEnabled = hasMedia }
            shuffle.isEnabled = hasMedia && !isRadio
            repeatButton.isEnabled = hasMedia && !isRadio
            previous.setLabel(t("player.tooltips.previous"))
            next.setLabel(t("player.tooltips.next"))
            setFavorite(isFavorite)
            more.isEnabled = hasMedia
            more.setLabel(optionsLabel)
            lyrics.isEnabled = hasMedia && !isRadio
            queue.isEnabled = hasMedia && !isRadio
            lyrics.setLabel(t("fullscreen.lyrics"))
            queue.setLabel(t("fullscreen.queue"))
            devices.setSymbol(isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod", size: 16 * Self.scale)
            devices.tint = isRemote ? .theme(.primary) : .labelColor
            devices.setLabel(t("settings.crossDevice.title"))
            progress.isHidden = !canScrub
            songArea.setAccessibilityTitles(open: t("fullscreen.switchButton"))
            needsLayout = true
            updateHover(animated: true)
        }
        observe { [weak self] in
            _ = player.currentSong?.id
            _ = player.target
            self?.progress.reset()
        }
    }

    private func setPlaying(_ isPlaying: Bool) {
        guard isPlayingShown != isPlaying else { return }
        isPlayingShown = isPlaying
        play.setSymbol(isPlaying ? "pause.fill" : "play.fill", size: 34 * Self.scale, weight: .bold)
        play.setLabel(context.t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
        needsLayout = true
    }

    private func setFavorite(_ isFavorite: Bool) {
        let changed = isFavorite != self.isFavorite
        self.isFavorite = isFavorite
        favorite.setSymbol(isFavorite ? "heart.fill" : "heart", size: 17 * Self.scale, transition: changed)
        favorite.tint = isFavorite ? .systemRed : .labelColor
        favorite.setLabel(context.t(isFavorite ? "options.unlike" : "options.like"))
        if changed, !MacAnimation.reduceMotion {
            favorite.imageView.addSymbolEffect(.bounce, options: .nonRepeating)
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let s = Self.scale
        let layout = PlayerBarLayout(frameWidth: bounds.width)
        layoutWidth = layout
        let height = PlayerBarLayout.height
        let buttonY = (height - PlayerBarLayout.buttonHeight) / 2 * s
        let buttonHeight = PlayerBarLayout.buttonHeight * s

        // Transport.
        var x = PlayerBarLayout.horizontalPadding
        shuffle.isHidden = !layout.showsModeButtons
        repeatButton.isHidden = !layout.showsModeButtons
        func place(_ view: NSView, width: CGFloat) {
            view.frame = CGRect(x: x * s, y: buttonY, width: width * s, height: buttonHeight)
            x += width + PlayerBarLayout.transportSpacing
        }
        if layout.showsModeButtons { place(shuffle, width: PlayerBarLayout.modeButtonWidth) }
        place(previous, width: PlayerBarLayout.skipButtonWidth)
        place(play, width: PlayerBarLayout.playButtonWidth)
        place(next, width: PlayerBarLayout.skipButtonWidth)
        if layout.showsModeButtons { place(repeatButton, width: PlayerBarLayout.modeButtonWidth) }
        // The play triangle's visual center sits right of its frame's.
        if isPlayingShown == false { play.frame.origin.x += 2 * s }

        // Panel actions, from the trailing edge.
        var trailing = layout.width - PlayerBarLayout.horizontalPadding
        let showsDevices = layout.showsSecondaryActions || isRemote
        devices.isHidden = !showsDevices
        func placeTrailing(_ view: NSView) {
            trailing -= PlayerBarLayout.actionWidth
            view.frame = CGRect(x: trailing * s, y: buttonY, width: PlayerBarLayout.actionWidth * s, height: buttonHeight)
            trailing -= PlayerBarLayout.actionSpacing
        }
        if showsDevices { placeTrailing(devices) }
        placeTrailing(queue)
        placeTrailing(lyrics)

        // The song and its actions.
        let controlsLeading = layout.songLeading
        let controlsFrame = CGRect(x: controlsLeading, y: 0, width: max(trailing - controlsLeading, 0), height: height)
        trackControls.frame = scaled(controlsFrame)
        var actionsTrailing = controlsFrame.width
        func placeAction(_ view: NSView) {
            actionsTrailing -= PlayerBarLayout.actionWidth
            view.frame = CGRect(
                x: actionsTrailing * s, y: buttonY, width: PlayerBarLayout.actionWidth * s, height: buttonHeight
            )
            actionsTrailing -= PlayerBarLayout.actionSpacing
        }
        placeAction(more)
        let showsFavorite = layout.showsSecondaryActions && showsFavorite
        favorite.isHidden = !showsFavorite
        if showsFavorite { placeAction(favorite) }
        let songWidth = max(actionsTrailing + PlayerBarLayout.actionSpacing - PlayerBarLayout.clusterSpacing, 0)
        songArea.frame = CGRect(x: 0, y: 0, width: songWidth * s, height: height * s)

        // The overlay shares this view's coordinates: the blur covers the
        // song, its actions and the cover's slot, the progress line runs
        // along their bottom.
        overlay.blur.frame = trackControls.frame
        let progressHeight = MacMiniProgressView.height(isExpanded: true, scale: s)
        progress.frame = CGRect(
            x: trackControls.frame.minX, y: bounds.height - progressHeight,
            width: trackControls.frame.width, height: progressHeight
        )
        updateTrackingAreas()
    }

    private func scaled(_ rect: CGRect) -> CGRect {
        let s = Self.scale
        return CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
    }

    /// The bar's cover slot, in this view's coordinates.
    var artworkFrame: CGRect {
        PlayerBarLayout.artworkFrame(in: bounds)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        guard !trackControls.frame.isEmpty else { return }
        let area = NSTrackingArea(
            rect: trackControls.frame,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(event) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event) }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        updateHover(animated: true)
    }

    private func pointerMoved(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let local = CGPoint(x: point.x - trackControls.frame.minX, y: point.y - trackControls.frame.minY)
        pointer = trackControls.bounds.contains(local)
            ? CGPoint(x: local.x / Self.scale, y: local.y / Self.scale)
            : nil
        updateHover(animated: true)
    }

    private func updateHover(animated: Bool) {
        let target: PlayerBarHoverTarget
        if !isActive {
            target = .none
        } else if isScrubbing, canScrub {
            target = .scrubber
        } else {
            target = PlayerBarHoverTarget.resolve(
                point: pointer, height: PlayerBarLayout.height,
                hasMedia: hasMedia, canScrub: canScrub, current: hover
            )
        }
        guard target != hover else { return }
        hover = target
        let showsScrubber = target == .scrubber
        // As the web bar: the song dims and blurs behind the times.
        let fade = PlayerBarHoverTarget.timing(animated: animated)
        trackControls.layer?.animate(
            "opacity", to: showsScrubber ? PlayerBarHoverTarget.dimmedOpacity : Float(1), fade
        )
        overlay.blur.setVisible(showsScrubber, fade)
        progress.setExpanded(showsScrubber, animated: animated)
        songArea.isInteractive = !showsScrubber
        onHoverChange?(target)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // While the scrubber shows, the song and its actions take no clicks.
        if hover == .scrubber, let hit, hit.isDescendant(of: trackControls) { return nil }
        return hit
    }
}

// MARK: - Overlay

extension PlayerBarHoverTarget {
    /// The web bar's 150ms ease-out; Reduce Motion switches at once.
    @MainActor static func timing(animated: Bool) -> MacAnimation {
        animated && !MacAnimation.reduceMotion ? .easeOut(duration) : .none
    }
}

/// What the bar draws above the player's cover: the blur behind the
/// expanded scrubber, then the progress line with its times. The player
/// keeps it on the bar's frame with the bar's motion; the bar lays out its
/// content in its own coordinates. Only the scrubber takes clicks.
final class MacBarOverlayView: NSView {
    let blur: MacBarBlurView
    private let progress: MacMiniProgressView

    init(progress: MacMiniProgressView, scale: CGFloat) {
        self.progress = progress
        blur = MacBarBlurView(scale: scale)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(blur)
        addSubview(progress)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === progress ? hit : nil
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { progress.isHidden ? [] : [progress] }
}

/// The web bar's progressive blur behind the expanded scrubber: four
/// backdrop blurs over the song and the cover, each stronger one masked to
/// start lower, so they soften from none near the top to most behind the
/// times and the scrubber. Built-in `CIGaussianBlur` background filters,
/// since Core Animation renders filters outside the app and drops any it
/// cannot send there. They stay attached at their radius, and the hover
/// fades the layers in and out: a layer at no opacity is not drawn, and a
/// filter added or removed changes how what it covers is drawn.
final class MacBarBlurView: NSView {
    /// Each blur's radius, in the bar's layout units, and where its mask
    /// ramps from clear to full, as fractions of the bar's height.
    private static let bands: [(radius: CGFloat, clear: CGFloat, full: CGFloat)] = [
        (0.75, 0.10, 0.30),
        (1.5, 0.25, 0.45),
        (3, 0.40, 0.62),
        (6, 0.55, 0.82),
    ]

    private let blurs: [CALayer]
    private let masks: [CAGradientLayer]

    init(scale: CGFloat) {
        var blurs: [CALayer] = []
        var masks: [CAGradientLayer] = []
        for band in Self.bands {
            let blur = CALayer()
            if let filter = CIFilter(name: "CIGaussianBlur") {
                filter.name = "blur"
                filter.setValue(band.radius * scale, forKey: kCIInputRadiusKey)
                blur.backgroundFilters = [filter]
            }
            blur.opacity = 0
            let mask = CAGradientLayer()
            mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
            mask.locations = [NSNumber(value: Double(band.clear)), NSNumber(value: Double(band.full))]
            blur.mask = mask
            blurs.append(blur)
            masks.append(mask)
        }
        self.blurs = blurs
        self.masks = masks
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        for blur in blurs { layer?.addSublayer(blur) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    override func layout() {
        super.layout()
        CALayer.performWithoutAnimation {
            for (blur, mask) in zip(blurs, masks) {
                blur.frame = bounds
                mask.frame = blur.bounds
                // The masks run down from the top, whichever way the layers
                // draw.
                let top: CGFloat = blur.contentsAreFlipped() ? 0 : 1
                mask.startPoint = CGPoint(x: 0.5, y: top)
                mask.endPoint = CGPoint(x: 0.5, y: 1 - top)
            }
        }
    }

    /// Fades the blur in behind the scrubber, or out.
    func setVisible(_ visible: Bool, _ timing: MacAnimation) {
        for blur in blurs {
            blur.animate("opacity", to: Float(visible ? 1 : 0), timing)
        }
    }
}

// MARK: - Song area

/// The cover's slot and the song's title and subtitle. A click opens Now
/// Playing; a horizontal drag pages to the next song in the queue or back
/// to the previous one in the history (`PlayerTrackSwipe`); the right-click
/// menu is the song's.
final class MacBarSongArea: NSView {
    private let context: AppContext
    private let scale: CGFloat
    private let titles = NSView()
    private let current: MacBarTitles
    private let neighbors: [MacBarTitles]
    private var swipe: Swipe?
    private var settleTask: Task<Void, Never>?
    private var swipeOffset: CGFloat = 0
    private var openLabel = ""

    var onOpen: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var isInteractive = true

    private struct Swipe {
        var previous: QueueEntry?
        var next: QueueEntry?
    }

    private static let trackSpacing: CGFloat = 32

    init(context: AppContext, scale: CGFloat) {
        self.context = context
        self.scale = scale
        current = MacBarTitles(context: context, scale: scale, isLive: true)
        neighbors = [MacBarTitles(context: context, scale: scale, isLive: false),
                     MacBarTitles(context: context, scale: scale, isLive: false)]
        super.init(frame: .zero)
        wantsLayer = true
        titles.wantsLayer = true
        titles.layer?.masksToBounds = true
        addSubview(titles)
        titles.addSubview(current)
        for neighbor in neighbors {
            neighbor.isHidden = true
            titles.addSubview(neighbor)
        }
        let player = context.player
        observe { [weak self] in
            _ = player.currentSong?.id
            guard let self, self.settleTask == nil, self.swipe != nil else { return }
            self.resetSwipe(animated: false)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func setMarqueeActive(_ active: Bool) {
        current.isMarqueeActive = active && swipe == nil
    }

    func setAccessibilityTitles(open: String) {
        openLabel = open
    }

    override func layout() {
        super.layout()
        let leading = (PlayerBarLayout.artworkSide + PlayerBarLayout.songSpacing) * scale
        let width = max(bounds.width - leading - PlayerBarLayout.songTrailing * scale, 0)
        titles.frame = CGRect(x: leading, y: 0, width: width, height: bounds.height)
        layoutTitles()
    }

    private func layoutTitles() {
        let width = titles.bounds.width
        let stride = width + Self.trackSpacing
        // The swipe moves them with a transform.
        current.frame = CGRect(x: 0, y: 0, width: width, height: titles.bounds.height)
        neighbors[0].frame = current.frame.offsetBy(dx: -stride, dy: 0)
        neighbors[1].frame = current.frame.offsetBy(dx: stride, dy: 0)
    }

    // MARK: Clicks and the swipe

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isInteractive else { return nil }
        return menuProvider?()
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, settleTask == nil, let window else { return }
        let start = event.locationInWindow
        var isDragging = false
        var samples: [(time: TimeInterval, x: CGFloat)] = [(event.timestamp, start.x)]
        var lastTranslation = CGSize.zero
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let translation = CGSize(
                width: event.locationInWindow.x - start.x,
                height: -(event.locationInWindow.y - start.y)
            )
            lastTranslation = translation
            samples.append((event.timestamp, event.locationInWindow.x))
            if samples.count > 6 { samples.removeFirst() }
            if event.type == .leftMouseUp {
                stop.pointee = true
                return
            }
            if !isDragging, hypot(translation.width, translation.height) >= 8,
               abs(translation.width) > abs(translation.height) {
                isDragging = true
            }
            if isDragging { dragChanged(translation.width) }
        }
        if isDragging {
            let velocity: CGFloat
            if let first = samples.first, let last = samples.last, last.time > first.time {
                velocity = (last.x - first.x) / CGFloat(last.time - first.time)
            } else {
                velocity = 0
            }
            dragEnded(translation: lastTranslation.width, predicted: lastTranslation.width + velocity * 0.25)
        } else if bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            onOpen?()
        }
    }

    private var swipeThreshold: CGFloat {
        min(max(titles.bounds.width * 0.24, 36), 72)
    }

    private func dragChanged(_ translation: CGFloat) {
        if swipe == nil { beginSwipe() }
        guard let swipe else { return }
        let destination = translation < 0 ? swipe.next : swipe.previous
        let width = max(titles.bounds.width, 1) + Self.trackSpacing
        let limited = min(max(translation, -width), width)
        setOffset(destination == nil ? limited * 0.12 : limited, timing: .none)
    }

    private func dragEnded(translation: CGFloat, predicted: CGFloat) {
        guard let swipe else { return }
        let isNext = translation < 0
        guard let destination = isNext ? swipe.next : swipe.previous else {
            resetSwipe(animated: true)
            return
        }
        let distance = abs(translation)
        let commits = distance >= swipeThreshold
            || (distance >= 12 && abs(predicted) >= max(titles.bounds.width * 0.65, 60))
        guard commits else {
            resetSwipe(animated: true)
            return
        }
        let width = max(titles.bounds.width, 1) + Self.trackSpacing
        setOffset(isNext ? -width : width, timing: .spring(PlayerSpring(duration: 0.24, bounce: 0.05)))
        let player = context.player
        let target = destination.song.id
        settleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(0.24))
                if peek({ player.currentSong?.id }) != target {
                    try await Task.sleep(for: .seconds(0.6))
                }
            } catch {
                return
            }
            self?.resetSwipe(animated: false)
            self?.settleTask = nil
        }
        if isNext {
            player.next()
        } else {
            player.play(entry: destination)
        }
    }

    private func beginSwipe() {
        let player = context.player
        let (queue, repeatMode, isShuffle) = peek { (player.queue, player.repeatMode, player.isShuffleActive) }
        let repeatAll = repeatMode == .all && !isShuffle ? queue.history.first : nil
        let swipe = Swipe(
            previous: queue.history.last,
            next: queue.userQueue.first ?? queue.upNext.first ?? repeatAll
        )
        self.swipe = swipe
        current.isMarqueeActive = false
        neighbors[0].show(entry: swipe.previous)
        neighbors[1].show(entry: swipe.next)
    }

    private func resetSwipe(animated: Bool) {
        setOffset(0, timing: animated ? .spring(PlayerSpring(duration: 0.22, bounce: 0.08)) : .none)
        swipe = nil
        current.isMarqueeActive = true
        if !animated {
            for neighbor in neighbors { neighbor.isHidden = true }
        }
    }

    private func setOffset(_ offset: CGFloat, timing: MacAnimation) {
        swipeOffset = offset
        // The pages move together inside the clipped titles.
        for view in [current] + neighbors {
            view.layer?.animate(
                "transform", to: NSValue(caTransform3D: CATransform3DMakeTranslation(offset, 0, 0)), timing
            )
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        let player = context.player
        let t = context.t
        return peek {
            [PlayerTitles.title(player, t), PlayerTitles.barSubtitle(player, t)?.text]
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    override func accessibilityChildren() -> [Any]? { [] }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: openLabel) { [weak self] in
            self?.onOpen?()
            return true
        }]
    }
}

/// The bar's title over its subtitle: the artist, the controlled device or
/// Radio, with a moon while the sleep timer runs. The live copy follows the
/// player; the swipe's neighbors show a queued song.
final class MacBarTitles: NSView {
    /// SwiftUI blends text on glass with what lies behind it, which leaves
    /// it darker in light and brighter in dark than the plain label colors;
    /// these are what it usually comes to.
    private static let titleColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white.withAlphaComponent(0.85) : .black.withAlphaComponent(0.85)
    }
    private static let subtitleColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .white.withAlphaComponent(0.56) : .black.withAlphaComponent(0.52)
    }

    private let context: AppContext
    private let scale: CGFloat
    private let title: MacMarqueeLabel
    private let subtitle: MacMarqueeLabel
    private let moon = MacSymbolView()
    private let speaker = MacSymbolView()
    private var showsMoon = false
    private var showsSpeaker = false

    var isMarqueeActive = true {
        didSet {
            title.isActive = isMarqueeActive
            subtitle.isActive = isMarqueeActive
        }
    }

    init(context: AppContext, scale: CGFloat, isLive: Bool) {
        self.context = context
        self.scale = scale
        title = MacMarqueeLabel(font: .systemFont(ofSize: 16 * scale, weight: .semibold), color: Self.titleColor)
        subtitle = MacMarqueeLabel(font: .systemFont(ofSize: 14 * scale), color: Self.subtitleColor)
        super.init(frame: .zero)
        wantsLayer = true
        title.respectsReduceMotion = false
        subtitle.respectsReduceMotion = false
        for image in [moon, speaker] {
            image.contentTintColor = Self.subtitleColor
            image.imageScaling = .scaleNone
            addSubview(image)
        }
        moon.image = MacSymbol.image("moon.zzz.fill", size: 14 * scale)
        speaker.image = MacSymbol.image("hifispeaker.fill", size: 14 * scale)
        addSubview(title)
        addSubview(subtitle)
        guard isLive else { return }
        let player = context.player
        let t = context.t
        observe { [weak self] in
            let text = PlayerTitles.title(player, t)
            let sub = PlayerTitles.barSubtitle(player, t)
            let sleeping = player.sleepTimer.isActive
            guard let self else { return }
            title.text = text
            subtitle.text = sub?.text ?? ""
            showsMoon = sleeping
            if case .device = sub { showsSpeaker = true } else { showsSpeaker = false }
            moon.setAccessibilityLabel(t("player.sleepTimer.title"))
            needsLayout = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A neighbor's titles, or nothing to page to.
    func show(entry: QueueEntry?) {
        isHidden = entry == nil
        guard let entry else { return }
        title.text = entry.song.title
        subtitle.text = PlayerTitles.subtitle(of: entry.song)
        showsMoon = false
        showsSpeaker = false
        isMarqueeActive = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let titleHeight = title.lineHeight
        // Without a subtitle, as when nothing is loaded, the title centers.
        let hasSubtitle = !subtitle.text.isEmpty || showsMoon || showsSpeaker
        let subtitleHeight = hasSubtitle ? subtitle.lineHeight : 0
        let spacing = 2 * scale
        let top = (bounds.height - titleHeight - spacing - subtitleHeight) / 2
        title.frame = CGRect(x: 0, y: top, width: bounds.width, height: titleHeight)
        var x: CGFloat = 0
        let y = top + titleHeight + spacing
        moon.isHidden = !showsMoon
        speaker.isHidden = !showsSpeaker
        for (image, shows) in [(moon, showsMoon), (speaker, showsSpeaker)] where shows {
            let size = image.intrinsicContentSize
            image.frame = CGRect(x: x, y: y + (subtitleHeight - size.height) / 2, width: size.width, height: size.height)
            x += size.width + 4 * scale
        }
        subtitle.frame = CGRect(x: x, y: y, width: max(bounds.width - x, 0), height: subtitleHeight)
    }
}

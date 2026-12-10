import AonsokuKit
import CoreImage
import UIKit

/// Where Now Playing wants the one cover, in its own coordinates before the
/// presentation moves it.
struct NowPlayingArtworkTarget: Equatable {
    var frame: CGRect
    var shadow: CGFloat
    /// The queue's viewport, which clips the cover vertically while it
    /// follows the queue's current-track row.
    var clip: CGRect?
    /// The current-track row has scrolled out of the queue.
    var isOffscreen = false
    /// The wide playback column's slide, already in `frame`. The cover's
    /// own moves are measured without it, so it never trails the column.
    var slide: CGFloat = 0
}

/// Now Playing's pages, modeled on Apple Music: the cover over its own
/// colors, shrinking while paused, the song with Favorite and More, the
/// scrubber, transport and volume, and a bar for lyrics, AirPlay, Aonsoku
/// devices and the queue. Lyrics and the queue move the cover into a compact
/// header; on a wide iPad they open beside the playback column, which slides
/// aside. The cover itself is the container's: this view only says where it
/// goes (`artworkTarget`).
final class NowPlayingContentView: UIView {
    private let context: AppContext
    private let state: NowPlayingState
    let lyricsPanel: LyricsPanelView
    let queuePanel: QueuePanelView

    private let grabber = UIButton(type: .custom)
    private let grabberCapsule = UIView()
    private let column = NowPlayingColumnView()
    private let statusRow: NowPlayingStatusRow
    private let coverSwipeArea = UIView()
    private let coverTitle: NowPlayingTitleRow
    private let headerTitle: NowPlayingTitleRow
    private let queueTitle: NowPlayingTitleRow
    private let movingMetadata = NowPlayingMovingMetadataView()
    private let headerArtworkButton = UIButton(type: .custom)
    private let controls = UIView()
    private let scrubber: PlaybackScrubberView
    private let transport: TransportControlsView
    private let volume: PlayerVolumeView
    private let panels = UIView()
    private let departingQueue = UIView()
    private let bottomBar = UIView()
    private let lyricsButton: NowPlayingPanelButton
    private let queueButton: NowPlayingPanelButton
    private let routeButton = AudioRouteButton()
    private let devicesButton: PlayerSymbolButton

    private var shownPanel: NowPlayingPanel?
    private var hasShownPanel = false
    private var usesWideLayout = false
    private var hasLaidOut = false
    private var lyricsControlsHidden = false
    private var isPaused = false
    private var lastHasMedia: Bool?
    private var lastIsRadio: Bool?
    private var lastSongId: String?
    private var coverRect: CGRect = .zero
    private var displayedArtworkBottom: CGFloat = 0
    private var pageMetadataHandoff: PageMetadataHandoff?
    private var queuePageMotion: QueuePageMotion?
    private var metadataHeight: CGFloat = 64
    private var columns = NowPlayingColumns(width: 0)
    private var slide = PlayerSpringValue([0], spring: PlayerMotion.wideSlide, epsilon: 0.05)
    private var slideLink: PlayerFrameLink!
    private var lastSlideFrame: CFTimeInterval = 0
    private var lyricsTask: Task<Void, Never>?
    private var lyricsSongId: String??

    /// The safe area of the viewport the player covers.
    var contentInsets: UIEdgeInsets = .zero {
        didSet { if contentInsets != oldValue { setNeedsLayout() } }
    }

    /// The router presents Now Playing: lyrics follow, the queue settles and
    /// the lyrics load.
    var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            lyricsControlsHidden = false
            finishPageMetadataHandoff()
            finishQueuePageMotion()
            applyPanelState(animated: window != nil)
            updateLyricsLoad()
            setNeedsLayout()
        }
    }

    /// The player finished opening: its controls take touches.
    var isExpanded = false {
        didSet { if isExpanded != oldValue { updateFooterInteraction() } }
    }

    var onDismiss: (() -> Void)?
    /// The cover's place moved: with the spring to move it along, or nil
    /// to follow at once.
    var onArtworkChange: ((PlayerSpring?) -> Void)?

    init(context: AppContext, state: NowPlayingState, fill: NowPlayingFillSource) {
        self.context = context
        self.state = state
        let t = context.t
        lyricsPanel = LyricsPanelView(context: context)
        queuePanel = QueuePanelView(context: context, fill: fill)
        statusRow = NowPlayingStatusRow(context: context)
        coverTitle = NowPlayingTitleRow(context: context, isCompact: false)
        headerTitle = NowPlayingTitleRow(context: context, isCompact: true)
        queueTitle = NowPlayingTitleRow(context: context, isCompact: true)
        scrubber = PlaybackScrubberView(context: context)
        transport = TransportControlsView(
            context: context, scale: NowPlayingMetrics.transportScale, showsModeButtons: false
        )
        volume = PlayerVolumeView(context: context)
        lyricsButton = NowPlayingPanelButton(symbol: "quote.bubble", label: t("fullscreen.lyrics"))
        queueButton = NowPlayingPanelButton(symbol: "list.bullet", label: t("fullscreen.queue"))
        devicesButton = PlayerSymbolButton(
            symbol: "hifispeaker.and.homepod",
            configuration: UIImage.SymbolConfiguration(font: PlatformFont.text(.title3, weight: .medium)),
            look: .feedback, tint: UIColor.white.withAlphaComponent(0.7)
        )
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        tintColor = .theme(.primary)

        grabber.accessibilityLabel = t("fullscreen.switchButton")
        grabber.toolTip = grabber.accessibilityLabel
        grabber.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .primaryActionTriggered)
        grabberCapsule.backgroundColor = UIColor.white.withAlphaComponent(0.35)
        grabberCapsule.layer.cornerRadius = 2.5
        grabberCapsule.isUserInteractionEnabled = false
        grabber.addSubview(grabberCapsule)
        grabber.addInteraction(UIPointerInteraction(delegate: GrabberPointer.shared))

        headerArtworkButton.accessibilityLabel = t("fullscreen.playing")
        headerArtworkButton.addAction(UIAction { [weak self] _ in self?.selectPanel(nil) }, for: .primaryActionTriggered)

        panels.clipsToBounds = true
        panels.addSubview(lyricsPanel)
        panels.addSubview(queuePanel)
        lyricsPanel.onControlsHidden = { [weak self] hidden in self?.setLyricsControlsHidden(hidden) }
        queuePanel.currentMetadata = queueTitle
        queuePanel.onShowCover = { [weak self] in self?.selectPanel(nil) }
        queuePanel.onGeometryChange = { [weak self] in
            guard let self, self.shownPanel == .queue else { return }
            self.onArtworkChange?(nil)
        }
        state.prepareQueueForPresentation = { [weak self] in self?.queuePanel.prepareForPresentation() }

        controls.addSubview(scrubber)
        controls.addSubview(transport)
        controls.addSubview(volume)
        coverSwipeArea.backgroundColor = .clear
        column.addSubview(statusRow)
        column.addSubview(coverSwipeArea)
        column.addSubview(coverTitle)
        column.addSubview(controls)
        coverTitle.attachSwipe(to: column) { [weak self] point in
            guard let self, self.isExpanded, self.isCoverTitleShown, !self.isFooterHidden else { return false }
            return self.coverSwipeArea.frame.contains(point)
        }

        lyricsButton.addAction(UIAction { [weak self] _ in self?.toggle(.lyrics) }, for: .primaryActionTriggered)
        queueButton.addAction(UIAction { [weak self] _ in self?.toggle(.queue) }, for: .primaryActionTriggered)
        let router = context.router
        devicesButton.accessibilityLabel = t("settings.crossDevice.title")
        devicesButton.toolTip = devicesButton.accessibilityLabel
        devicesButton.addAction(UIAction { _ in router.present(.devices) }, for: .primaryActionTriggered)
        for view: UIView in [lyricsButton, routeButton, devicesButton, queueButton] {
            bottomBar.addSubview(view)
        }

        departingQueue.clipsToBounds = true
        departingQueue.isUserInteractionEnabled = false
        departingQueue.accessibilityElementsHidden = true
        for view: UIView in [panels, departingQueue, headerArtworkButton, headerTitle, column, movingMetadata, bottomBar, grabber] {
            addSubview(view)
        }

        slideLink = PlayerFrameLink(view: self) { [weak self] in self?.advanceSlide() }
        statusRow.onChange = { [weak self] in self?.setNeedsLayout() }
        observe { [weak self] in self?.followPlayer() }
        observe { [weak self] in self?.followPanel() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        lyricsTask?.cancel()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { slideLink.isEnabled = false }
    }

    override func accessibilityPerformEscape() -> Bool {
        onDismiss?()
        return true
    }

    // MARK: Stores

    private func followPlayer() {
        let player = context.player
        let hasMedia = player.hasMedia
        let isRadio = player.isRadio
        let songId = player.currentSong?.id
        let paused = !player.isPlaying && hasMedia
        let isRemote = player.target.isRemote
        lyricsButton.isEnabled = !isRadio
        queueButton.isEnabled = !isRadio
        routeButton.isHidden = isRemote
        devicesButton.setSymbol(isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod")
        devicesButton.symbolView.tintColor = isRemote ? .theme(.primary) : UIColor.white.withAlphaComponent(0.7)

        let router = context.router
        // Nothing left to play closes the player.
        if lastHasMedia == true, !hasMedia { router.isNowPlayingPresented = false }
        lastHasMedia = hasMedia
        // A station has neither lyrics nor a queue.
        if lastIsRadio == false, isRadio { selectPanel(nil, animatesSlide: false) }
        lastIsRadio = isRadio
        if songId != lastSongId {
            lastSongId = songId
            finishPageMetadataHandoff()
            setLyricsControlsHidden(false)
            updateLyricsLoad()
        }
        if paused != isPaused {
            if hasLaidOut, pageMetadataHandoff == nil, queuePageMotion == nil { onArtworkChange?(PlayerMotion.pausedCover) }
            isPaused = paused
            if hasLaidOut { onArtworkChange?(nil) }
        }
        setNeedsLayout()
    }

    /// Shows the selected page at once, before the player opens on it.
    func showSelectedPanel() {
        followPanel(animated: false)
    }

    private func followPanel(animated: Bool? = nil) {
        let panel = state.panel
        guard !hasShownPanel || panel != shownPanel else { return }
        let previous = shownPanel
        let animated = animated ?? (hasShownPanel && window != nil)
        hasShownPanel = true
        shownPanel = panel
        lyricsControlsHidden = false
        lyricsButton.setOn(panel == .lyrics, animated: animated)
        queueButton.setOn(panel == .queue, animated: animated)
        if usesWideLayout, (previous == nil) != (panel == nil) {
            let target = columns.playbackOffset(isSplit: panel != nil)
            if animated, isPresented, !UIAccessibility.isReduceMotionEnabled, !suppressesSlide {
                slide.retarget([Double(target)])
                lastSlideFrame = CACurrentMediaTime()
                slideLink.isEnabled = true
            } else {
                slide.snap(to: [Double(target)])
            }
        }
        suppressesSlide = false
        // Ask for the cover's move before the layout changes its place, so
        // the move starts where the cover is. The wide cover keeps its slot
        // in the playback column: it moves only with the column's slide, on
        // the same spring and frames.
        if animated, isExpanded, !usesWideLayout {
            beginQueuePageMotion(from: previous)
            if previous == nil || panel == nil || pageMetadataHandoff != nil {
                beginPageMetadataHandoff(from: previous)
            }
            onArtworkChange?(PlayerMotion.presentation)
        } else {
            finishPageMetadataHandoff()
            finishQueuePageMotion()
        }
        applyPanelState(animated: animated)
        setNeedsLayout()
        layoutIfNeeded()
        onArtworkChange?(nil)
    }

    /// The next page change closes the wide panel without sliding.
    private var suppressesSlide = false

    /// Shows `panel`; the wide playback column slides unless a station
    /// closed the panel.
    private func selectPanel(_ panel: NowPlayingPanel?, animatesSlide: Bool = true) {
        lyricsControlsHidden = false
        guard peek({ state.panel }) != panel else { return }
        suppressesSlide = !animatesSlide
        state.select(panel)
    }

    private func toggle(_ panel: NowPlayingPanel) {
        selectPanel(state.panel == panel ? nil : panel)
    }

    private func setLyricsControlsHidden(_ hidden: Bool) {
        guard hidden != lyricsControlsHidden else { return }
        lyricsControlsHidden = hidden
        setNeedsLayout()
    }

    /// Loads the playing song's lyrics while the player shows.
    private func updateLyricsLoad() {
        let song = peek { context.player.currentSong }
        let wanted: String?? = isPresented ? .some(song?.id) : nil
        guard wanted != lyricsSongId else { return }
        lyricsSongId = wanted
        lyricsTask?.cancel()
        guard isPresented else { return }
        let lyrics = context.lyrics
        lyricsTask = Task { await lyrics.load(for: song) }
    }

    // MARK: Pages

    private var isFooterHidden: Bool {
        !usesWideLayout && shownPanel == .lyrics && lyricsControlsHidden
    }

    private enum QueuePageMotion {
        case entering(from: QueuePanelView.RowsPresentation, reduceMotion: Bool)
        case leaving(snapshot: UIView, artworkBottom: CGFloat)
    }

    private func beginQueuePageMotion(from previous: NowPlayingPanel?) {
        let continuation: QueuePanelView.RowsPresentation?
        if case let .leaving(snapshot, _) = queuePageMotion {
            continuation = .init(offset: snapshot.frame.minY, opacity: snapshot.alpha)
        } else {
            continuation = nil
        }
        finishQueuePageMotion()
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if shownPanel == .queue {
            let rise = previous == nil ? min(80, bounds.height * 0.08) : min(44, bounds.height * 0.045)
            var start = continuation ?? .init(offset: rise, opacity: 0)
            if reduceMotion { start.offset = 0 }
            queuePageMotion = .entering(from: start, reduceMotion: reduceMotion)
            queuePanel.pageRowsPresentation = start
        } else if previous == .queue, shownPanel == nil, !reduceMotion,
                  let capture = queuePanel.snapshotUpcomingRows() {
            // The live table can hide immediately, including any History.
            departingQueue.frame = queuePanel.convert(capture.frame, to: self)
            capture.view.frame = departingQueue.bounds
            departingQueue.addSubview(capture.view)
            queuePageMotion = .leaving(snapshot: capture.view, artworkBottom: displayedArtworkBottom)
        }
    }

    private func updateQueuePageMotion(artwork: CGRect, progress: CGFloat?) {
        displayedArtworkBottom = artwork.maxY
        guard let motion = queuePageMotion else { return }
        guard let progress, progress < 1 else {
            finishQueuePageMotion()
            return
        }
        switch motion {
        case let .entering(from, reduceMotion):
            let travel = pagePhase(progress, in: 0.54...1)
            let fade = reduceMotion ? progress : pagePhase(progress, in: 0.68...0.98)
            queuePanel.pageRowsPresentation = .init(
                offset: playerMix(from.offset, 0, travel), opacity: playerMix(from.opacity, 1, fade)
            )
        case let .leaving(snapshot, artworkBottom):
            let offset = max(artwork.maxY - artworkBottom, 0)
            snapshot.center = CGPoint(x: departingQueue.bounds.midX, y: departingQueue.bounds.midY + offset)
            snapshot.alpha = 1 - pagePhase(progress, in: 0.18...0.82)
        }
    }

    private func finishQueuePageMotion() {
        if case let .leaving(snapshot, _) = queuePageMotion { snapshot.removeFromSuperview() }
        queuePageMotion = nil
        queuePanel.pageRowsPresentation = nil
    }

    private func pagePhase(_ progress: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        let fraction = min(max((progress - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        return fraction * fraction * (3 - 2 * fraction)
    }

    /// Reveals the selected panel. The artwork clock owns the metadata
    /// during a handoff to or from the cover page.
    private func applyPanelState(animated: Bool) {
        let panel = shownPanel
        let compact = !usesWideLayout
        lyricsPanel.isCompact = compact
        lyricsPanel.isActive = panel == .lyrics && isPresented
        // A scrolling table can keep drawing rows while they are being recycled.
        queuePanel.isHidden = panel != .queue
        queuePanel.showsCurrentTrack = compact
        queuePanel.isActive = panel == .queue && isPresented
        panels.isUserInteractionEnabled = panel != nil
        panels.accessibilityElementsHidden = panel == nil
        headerArtworkButton.isHidden = !(compact && panel == .lyrics)

        let rise = compact ? PlayerRevealTiming.panelRise : 0
        let slide = compact ? 0 : PlayerRevealTiming.wideSlide
        PlayerContentReveal.apply(
            to: lyricsPanel, visible: panel == .lyrics, rise: rise, slide: slide, animated: animated
        )
        PlayerContentReveal.apply(
            to: queuePanel, visible: compact || panel == .queue, rise: 0, slide: slide,
            animated: animated && panel == .queue
        )
        // The compact table stays mounted for row reveals. Only Queue owns its touches.
        queuePanel.isUserInteractionEnabled = panel == .queue
        queuePanel.accessibilityElementsHidden = panel != .queue
        applyMetadataState(animated: animated)
        updateFooterInteraction()
    }

    private var isCoverTitleShown: Bool { usesWideLayout || shownPanel == nil }
    private var isHeaderTitleShown: Bool { !usesWideLayout && shownPanel == .lyrics }
    private var isQueueTitleShown: Bool { !usesWideLayout && shownPanel == .queue && isPresented }

    private func applyMetadataState(animated: Bool) {
        // Keep an outgoing marquee in motion until the handoff has faded it out.
        coverTitle.isMarqueeActive = isCoverTitleShown || (pageMetadataHandoff?.coverAlpha ?? 0) > 0
        coverTitle.accessibilityElementsHidden = !isCoverTitleShown
        headerTitle.isMarqueeActive = isHeaderTitleShown || (pageMetadataHandoff?.headerAlpha ?? 0) > 0
        queueTitle.isMarqueeActive = isQueueTitleShown || (pageMetadataHandoff?.queueAlpha ?? 0) > 0
        if pageMetadataHandoff != nil {
            headerTitle.isUserInteractionEnabled = isHeaderTitleShown
            headerTitle.accessibilityElementsHidden = !isHeaderTitleShown
            queueTitle.isUserInteractionEnabled = isQueueTitleShown
            queueTitle.accessibilityElementsHidden = !isQueueTitleShown
        } else {
            coverTitle.alpha = isCoverTitleShown ? 1 : 0
            PlayerContentReveal.apply(
                to: headerTitle, visible: isHeaderTitleShown, isMetadata: true, rise: 0,
                entranceDelay: 0, animated: animated
            )
            PlayerContentReveal.apply(
                to: queueTitle, visible: isQueueTitleShown, isMetadata: true, rise: 0,
                entranceDelay: 0, animated: animated
            )
        }
    }

    private struct PageMetadataHandoff {
        let coverAlpha: CGFloat
        let headerAlpha: CGFloat
        let queueAlpha: CGFloat
        let textFrame: CGRect?
        let blur: CGFloat
        let reduceMotion: Bool
    }

    private func titleRow(for panel: NowPlayingPanel?) -> NowPlayingTitleRow {
        switch panel {
        case .lyrics: headerTitle
        case .queue: queueTitle
        case nil: coverTitle
        }
    }

    private func beginPageMetadataHandoff(from previous: NowPlayingPanel?) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let interrupted = pageMetadataHandoff != nil
        let source = titleRow(for: previous)
        if reduceMotion {
            resetMovingMetadata()
        } else if movingMetadata.isHidden, previous != .queue || queuePanel.isCurrentRowVisible,
                  let frame = source.textFrame(in: self), let image = source.textImage() {
            movingMetadata.show(image, in: frame)
        }
        if !movingMetadata.isHidden {
            // The live rows keep their actual action buttons in place.
            for row in [coverTitle, headerTitle, queueTitle] { row.setTextOpacity(0) }
        }
        func takeOpacity(of view: UIView) -> CGFloat {
            if !interrupted {
                let alpha = view.layer.presentation().map { CGFloat($0.opacity) } ?? view.alpha
                view.layer.removeAllAnimations()
                view.alpha = alpha
            }
            return view.alpha
        }
        pageMetadataHandoff = PageMetadataHandoff(
            coverAlpha: takeOpacity(of: coverTitle), headerAlpha: takeOpacity(of: headerTitle),
            queueAlpha: takeOpacity(of: queueTitle), textFrame: movingMetadata.isHidden ? nil : movingMetadata.frame,
            blur: movingMetadata.blur, reduceMotion: reduceMotion
        )
    }

    /// One text image travels into the new row on the artwork spring. The
    /// real text takes over at rest, and actions fade in their own slots.
    func updatePageTransition(artwork: CGRect, progress: CGFloat?) {
        updateQueuePageMotion(artwork: artwork, progress: progress)
        guard let handoff = pageMetadataHandoff else { return }
        guard let progress, progress < 1 else {
            finishPageMetadataHandoff()
            return
        }
        func phase(_ range: ClosedRange<CGFloat>) -> CGFloat {
            handoff.reduceMotion ? progress : pagePhase(progress, in: range)
        }
        let coverFade = phase(isCoverTitleShown ? 0.68...0.96 : 0.28...0.86)
        coverTitle.alpha = playerMix(handoff.coverAlpha, isCoverTitleShown ? 1 : 0, coverFade)
        func compactOpacity(from: CGFloat, visible: Bool) -> CGFloat {
            let fade = phase(visible ? 0.60...0.95 : 0...0.52)
            return playerMix(from, visible ? 1 : 0, fade)
        }
        headerTitle.alpha = compactOpacity(from: handoff.headerAlpha, visible: isHeaderTitleShown)
        queueTitle.alpha = compactOpacity(from: handoff.queueAlpha, visible: isQueueTitleShown)

        let destination = titleRow(for: shownPanel)
        guard let from = handoff.textFrame, !movingMetadata.isHidden else { return }
        if shownPanel == .queue, queuePanel.currentRowFrame != nil, !queuePanel.isCurrentRowVisible {
            resetMovingMetadata()
            return
        }
        let target = destination.textFrame(in: self) ?? (shownPanel == .queue ? headerTitle.textFrame(in: self) : nil)
        guard let to = target else { return }
        var frame = playerMix(from, to, progress)
        // Round the cover's lower corner on the way to its side.
        let overlap = min(max((artwork.maxY - frame.minY) / max(frame.height, 1), 0), 1)
        let clearance = max(artwork.maxX + 14 - frame.minX, 0)
        let pathWeight = min(progress * 8, (1 - progress) * 8, 1)
        let cornerOffset = clearance * overlap * pathWeight
        frame.origin.x += cornerOffset
        frame.size.width = max(frame.width - cornerOffset, 0)
        let landing = phase(0.91...1)
        let blur = max(handoff.blur * (1 - progress), sin(progress * .pi) * 0.9)
        movingMetadata.place(frame, blur: blur, opacity: 1 - landing)
        destination.setTextOpacity(landing)
    }

    private func finishPageMetadataHandoff() {
        guard pageMetadataHandoff != nil else { return }
        pageMetadataHandoff = nil
        resetMovingMetadata()
        applyMetadataState(animated: false)
    }

    private func resetMovingMetadata() {
        movingMetadata.reset()
        for row in [coverTitle, headerTitle, queueTitle] { row.setTextOpacity(1) }
    }

    /// The footer takes touches once the player is open, and stays mounted
    /// but out of reach while lyrics hide it.
    private func updateFooterInteraction() {
        let hidden = isFooterHidden
        let enabled = !hidden && isExpanded
        controls.isUserInteractionEnabled = enabled
        bottomBar.isUserInteractionEnabled = enabled
        statusRow.isUserInteractionEnabled = isExpanded
        coverSwipeArea.isUserInteractionEnabled = enabled && isCoverTitleShown
        coverTitle.isUserInteractionEnabled = enabled && isCoverTitleShown
        controls.accessibilityElementsHidden = hidden || !isExpanded
        bottomBar.accessibilityElementsHidden = hidden || !isExpanded
        controls.alpha = hidden ? 0 : 1
        bottomBar.alpha = hidden ? 0 : 1
    }

    // MARK: Wide slide

    private func advanceSlide() {
        let now = CACurrentMediaTime()
        let elapsed = min(now - lastSlideFrame, 1.0 / 30)
        lastSlideFrame = now
        slide.advance(elapsed)
        applySlide()
        if slide.isSettled { slideLink.isEnabled = false }
        onArtworkChange?(nil)
    }

    private var slideOffset: CGFloat { usesWideLayout ? CGFloat(slide.value[0]) : 0 }

    private func applySlide() {
        column.transform = slideOffset == 0 ? .identity : CGAffineTransform(translationX: slideOffset, y: 0)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let content = bounds.inset(by: contentInsets)
        let wide = NowPlayingMetrics.usesWideLayout(
            size: content.size, isRegularWidth: traitCollection.horizontalSizeClass == .regular
        )
        let resizedColumns = NowPlayingColumns(width: content.width)
        if wide != usesWideLayout || !hasLaidOut {
            usesWideLayout = wide
            finishPageMetadataHandoff()
            finishQueuePageMotion()
            if state.usesWideLayout != wide { state.usesWideLayout = wide }
            lyricsControlsHidden = false
            columns = resizedColumns
            slide.snap(to: [Double(columns.playbackOffset(isSplit: wide && shownPanel != nil))])
            slideLink.isEnabled = false
            transport.showsModeButtons = wide
            applyPanelState(animated: false)
        } else if wide, resizedColumns != columns {
            // A resize within the wide layout puts the column at once.
            columns = resizedColumns
            slide.snap(to: [Double(columns.playbackOffset(isSplit: shownPanel != nil))])
            slideLink.isEnabled = false
        }
        hasLaidOut = true
        column.transform = .identity
        column.frame = bounds
        if wide {
            layoutWide(in: content)
        } else {
            layoutCompact(in: content)
        }
        applySlide()
        updateFooterInteraction()
        onArtworkChange?(nil)
    }

    private func controlsHeight(width: CGFloat) -> CGFloat {
        scrubber.sizeThatFits(CGSize(width: width, height: 0)).height
            + transport.sizeThatFits(CGSize(width: width, height: 0)).height
            + NowPlayingMetrics.transportPadding * 2
            + volume.sizeThatFits(CGSize(width: width, height: 0)).height
    }

    private func layoutControls(in frame: CGRect) {
        controls.frame = frame
        let width = frame.width
        let scrubberHeight = scrubber.sizeThatFits(CGSize(width: width, height: 0)).height
        let transportHeight = transport.sizeThatFits(CGSize(width: width, height: 0)).height
        let volumeHeight = volume.sizeThatFits(CGSize(width: width, height: 0)).height
        scrubber.frame = CGRect(x: 0, y: 0, width: width, height: scrubberHeight)
        transport.frame = CGRect(
            x: 0, y: scrubberHeight + NowPlayingMetrics.transportPadding, width: width, height: transportHeight
        )
        volume.frame = CGRect(
            x: 0, y: transport.frame.maxY + NowPlayingMetrics.transportPadding, width: width, height: volumeHeight
        )
    }

    /// Bounds and center only, so the view's reveal keeps its transform.
    private func place(_ view: UIView, _ frame: CGRect) {
        view.bounds = CGRect(origin: .zero, size: frame.size)
        view.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    private func layoutStatus(in column: CGRect, top: CGFloat) -> CGFloat {
        let height = statusRow.preferredHeight
        place(statusRow, CGRect(x: column.minX, y: top + 4, width: column.width, height: height))
        return statusRow.isShown ? top + 4 + height : top
    }

    private func layoutCompact(in content: CGRect) {
        let width = min(content.width, NowPlayingMetrics.compactMaxWidth)
        let area = CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: content.height)
        let inset = NowPlayingMetrics.playbackInset
        layoutGrabber(CGRect(x: area.minX, y: area.minY, width: area.width, height: NowPlayingMetrics.grabberHeight))
        let top = layoutStatus(in: area, top: area.minY + NowPlayingMetrics.grabberHeight)

        // The footer: page buttons at the bottom, the controls above them and
        // the cover page's title above those.
        let barHeight: CGFloat = 18 + 44 + 10
        bottomBar.frame = CGRect(x: area.minX, y: area.maxY - barHeight, width: area.width, height: barHeight)
        // The outer glyphs line up with the controls' edges; the middle
        // buttons share the space between them.
        let buttons = [lyricsButton, routeButton, devicesButton, queueButton] as [UIView]
        let first = Self.footerButtonX(glyphLeading: inset, glyph: lyricsButton.glyphWidth)
        let last = Self.footerButtonX(glyphTrailing: area.width - inset, glyph: queueButton.glyphWidth)
        let step = max(last - first, 0) / CGFloat(buttons.count - 1)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: first + CGFloat(index) * step, y: 18, width: 44, height: 44)
        }
        let controlsWidth = max(area.width - inset * 2, 0)
        let controlsHeight = controlsHeight(width: controlsWidth)
        let controlsFrame = CGRect(
            x: area.minX + inset, y: bottomBar.frame.minY - controlsHeight, width: controlsWidth, height: controlsHeight
        )
        layoutControls(in: controlsFrame)
        let titleHeight = coverTitle.preferredHeight
        let titleFrame = CGRect(
            x: area.minX + inset, y: controlsFrame.minY - 8 - 6 - titleHeight, width: controlsWidth, height: titleHeight
        )
        place(coverTitle, titleFrame)

        let footerTop: CGFloat = if isFooterHidden {
            area.maxY
        } else if shownPanel == nil {
            titleFrame.minY
        } else {
            controlsFrame.minY
        }
        let contentArea = CGRect(x: area.minX, y: top, width: area.width, height: max(footerTop - top, 0))
        metadataHeight = headerTitle.preferredHeight
        let layout = NowPlayingCompactLayout(
            bounds: contentArea, titleHeight: 0, headerMetadataHeight: metadataHeight
        )
        coverRect = layout.cover
        coverSwipeArea.frame = coverRect.union(titleFrame)
        headerArtworkButton.frame = layout.headerArtwork
        place(headerTitle, layout.headerMetadata)
        panels.frame = contentArea
        let panelBounds = CGRect(origin: .zero, size: contentArea.size)
        place(lyricsPanel, panelBounds.inset(by: UIEdgeInsets(top: metadataHeight + 16, left: 0, bottom: 0, right: 0)))
        place(queuePanel, panelBounds.insetBy(dx: inset, dy: 0))
        queuePanel.currentHeaderHeight = max(NowPlayingMetrics.headerArtworkSide, metadataHeight)
    }

    private func layoutWide(in content: CGRect) {
        let grabberHeight = NowPlayingMetrics.grabberHeight
        let footerHeight = NowPlayingMetrics.wideFooterHeight
        layoutGrabber(CGRect(x: content.minX, y: content.minY, width: content.width, height: grabberHeight))
        let playback = CGRect(
            x: content.minX + columns.centeredPlaybackLeading, y: content.minY + grabberHeight,
            width: columns.playbackWidth, height: max(content.height - grabberHeight - footerHeight, 0)
        )
        let inset = NowPlayingMetrics.playbackInset
        let top = layoutStatus(in: playback, top: playback.minY)
        let innerWidth = max(playback.width - inset * 2, 0)
        let controlsHeight = controlsHeight(width: innerWidth)
        let controlsFrame = CGRect(
            x: playback.minX + inset, y: playback.maxY - controlsHeight, width: innerWidth, height: controlsHeight
        )
        layoutControls(in: controlsFrame)
        let titleHeight = coverTitle.preferredHeight
        let titleFrame = CGRect(
            x: playback.minX + inset, y: controlsFrame.minY - 8 - 6 - titleHeight, width: innerWidth, height: titleHeight
        )
        place(coverTitle, titleFrame)
        let coverArea = CGRect(
            x: playback.minX + inset, y: top + 12, width: innerWidth, height: max(titleFrame.minY - top - 24, 0)
        )
        let side = max(min(coverArea.width, coverArea.height), 0)
        coverRect = CGRect(x: coverArea.midX - side / 2, y: coverArea.midY - side / 2, width: side, height: side)
        coverSwipeArea.frame = coverRect.union(titleFrame)
        let panelFrame = CGRect(
            x: content.minX + columns.panelCenterX - columns.panelWidth / 2, y: playback.minY,
            width: columns.panelWidth, height: playback.height
        )
        panels.frame = panelFrame
        let panelBounds = CGRect(origin: .zero, size: panelFrame.size)
        place(lyricsPanel, panelBounds)
        place(queuePanel, panelBounds.insetBy(dx: NowPlayingMetrics.widePanelInset, dy: 0))

        // Both groups sit the same distance in from the window's sides: the
        // first glyph on the left lines up with the split playback column's
        // title and controls, the last glyph on the right mirrors it.
        bottomBar.frame = CGRect(
            x: content.minX, y: content.maxY - footerHeight, width: content.width, height: footerHeight
        )
        let edge = columns.outerMargin + inset
        let y = (footerHeight - 44) / 2
        let leading = Self.footerButtonX(glyphLeading: edge, glyph: Self.routeGlyphWidth)
        let trailing = Self.footerButtonX(glyphTrailing: content.width - edge, glyph: queueButton.glyphWidth)
        routeButton.frame = CGRect(x: leading, y: y, width: 44, height: 44)
        devicesButton.frame = CGRect(x: leading + 52, y: y, width: 44, height: 44)
        queueButton.frame = CGRect(x: trailing, y: y, width: 44, height: 44)
        lyricsButton.frame = CGRect(x: trailing - 52, y: y, width: 44, height: 44)
        headerArtworkButton.frame = .zero
        place(headerTitle, .zero)
    }

    /// A 44-point footer button whose centered glyph starts at `glyphLeading`.
    private static func footerButtonX(glyphLeading: CGFloat, glyph: CGFloat) -> CGFloat {
        glyphLeading - (44 - glyph) / 2
    }

    /// A 44-point footer button whose centered glyph ends at `glyphTrailing`.
    private static func footerButtonX(glyphTrailing: CGFloat, glyph: CGFloat) -> CGFloat {
        glyphTrailing - (44 + glyph) / 2
    }

    /// The AirPlay picker draws its own glyph; the matching symbol at the
    /// footer's size stands in for its width.
    private static let routeGlyphWidth: CGFloat = UIImage(
        systemName: "airplayaudio",
        withConfiguration: UIImage.SymbolConfiguration(font: PlatformFont.text(.title3, weight: .medium))
    )?.size.width ?? 24

    private func layoutGrabber(_ frame: CGRect) {
        grabber.frame = frame
        grabberCapsule.frame = CGRect(x: frame.width / 2 - 19, y: frame.height / 2 - 2.5, width: 38, height: 5)
    }

    // MARK: Geometry for the container

    /// Where the cover goes on the selected page, in this view's
    /// coordinates.
    func artworkTarget() -> NowPlayingArtworkTarget {
        if usesWideLayout {
            let rect = PlayerArtworkGeometry.paused(coverRect, isPaused: isPaused)
            return NowPlayingArtworkTarget(
                frame: rect.offsetBy(dx: slideOffset, dy: 0), shadow: NowPlayingMetrics.coverShadow,
                slide: slideOffset
            )
        }
        switch shownPanel {
        case nil:
            return NowPlayingArtworkTarget(
                frame: PlayerArtworkGeometry.paused(coverRect, isPaused: isPaused),
                shadow: NowPlayingMetrics.coverShadow
            )
        case .lyrics:
            return NowPlayingArtworkTarget(frame: headerArtworkButton.frame, shadow: NowPlayingMetrics.headerShadow)
        case .queue:
            let viewport = queuePanel.convert(queuePanel.bounds, to: self)
            let side = NowPlayingMetrics.headerArtworkSide
            let row = queuePanel.currentRowFrame ?? CGRect(
                x: 0, y: 8, width: viewport.width, height: max(side, metadataHeight)
            )
            let frame = CGRect(x: viewport.minX + row.minX, y: viewport.minY + row.midY - side / 2, width: side, height: side)
            return NowPlayingArtworkTarget(
                frame: frame, shadow: NowPlayingMetrics.headerShadow,
                clip: CGRect(x: bounds.minX, y: viewport.minY, width: bounds.width, height: viewport.height),
                isOffscreen: queuePanel.currentRowFrame != nil && !queuePanel.isCurrentRowVisible
            )
        }
    }

    /// The progress and volume sliders' touch areas, which the dismiss pan
    /// leaves alone while the footer shows.
    func sliderFrames() -> [CGRect] {
        guard !isFooterHidden else { return [] }
        var frames = [volume.convert(volume.bounds, to: self)]
        let scrubberFrame = scrubber.touchFrame
        if !scrubberFrame.isEmpty { frames.append(scrubber.convert(scrubberFrame, to: self)) }
        return frames
    }

    /// The top of the open player's progress bar and transport, which
    /// toasts stay above; nil while lyrics hide them.
    func toastLimit() -> CGFloat? {
        guard !isFooterHidden else { return nil }
        return convert(controls.bounds, from: controls).minY
    }

    /// While the queue shows, a pan on its list belongs to the list except
    /// on the current-track row settled at its top anchor.
    var queueOwnsScrolling: Bool { shownPanel == .queue && isPresented }

    /// The queue's current-track row, settled at the top, where a downward
    /// pan dismisses the player.
    func pinnedQueueHeaderDismissFrame() -> CGRect? {
        guard queueOwnsScrolling, queuePanel.isPinned, let row = queuePanel.currentRowFrame else { return nil }
        let viewport = queuePanel.convert(queuePanel.bounds, to: self)
        let viewportRow = CGRect(x: 0, y: viewport.minY, width: bounds.width, height: viewport.height)
        return CGRect(
            x: 0, y: viewport.minY + row.minY - 8, width: bounds.width, height: row.height + 16
        ).intersection(viewportRow)
    }
}

/// The grabber's pointer highlight around its capsule.
private final class GrabberPointer: NSObject, UIPointerInteractionDelegate {
    static let shared = GrabberPointer()

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let view = interaction.view else { return nil }
        let rect = CGRect(x: view.bounds.midX - 29, y: view.bounds.midY - 10.5, width: 58, height: 21)
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: rect, cornerRadius: 10.5)
        return UIPointerStyle(effect: .highlight(UITargetedPreview(view: view, parameters: parameters)))
    }
}

// MARK: - Title row

/// The playback column over the whole view: only its controls take
/// touches, so the lyrics and queue beneath it scroll and take taps.
private final class NowPlayingColumnView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The text's sharp and blurred renderings, prepared once for a page move.
/// Resizing the viewport crops long labels without stretching their glyphs.
private final class NowPlayingMovingMetadataView: UIView {
    private static let filterContext = CIContext(options: [.cacheIntermediates: false])
    private let sharp = UIImageView()
    private let soft = UIImageView()
    private(set) var blur: CGFloat = 0

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isHidden = true
        addSubview(sharp)
        addSubview(soft)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ image: UIImage, in frame: CGRect) {
        sharp.image = image
        if let source = CIImage(image: image) {
            let softened = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: image.scale * 3])
            if let rendered = Self.filterContext.createCGImage(softened, from: source.extent) {
                soft.image = UIImage(cgImage: rendered, scale: image.scale, orientation: .up)
            }
        }
        isHidden = false
        place(frame, blur: 0, opacity: 1)
    }

    func place(_ frame: CGRect, blur: CGFloat, opacity: CGFloat) {
        guard let image = sharp.image else { return }
        self.frame = frame
        self.blur = blur
        alpha = opacity
        let imageWidth = image.size.width * frame.height / image.size.height
        sharp.frame = CGRect(x: 0, y: 0, width: imageWidth, height: frame.height)
        soft.frame = sharp.frame
        sharp.alpha = soft.image == nil ? 1 : 1 - blur
        soft.alpha = blur
    }

    func reset() {
        isHidden = true
        sharp.image = nil
        soft.image = nil
        blur = 0
    }
}

/// The song's title over its artist, which opens a menu to the artist or
/// album, with Favorite and More beside them. The compact row (lyrics
/// header, queue row) is the same row at 17/20 of its size.
final class NowPlayingTitleRow: UIView, UIGestureRecognizerDelegate {
    private struct SwipeDestination {
        let entry: QueueEntry
        let title: String
        let subtitle: String
    }

    private struct SwipeContext {
        let currentTitle: String
        let currentSubtitle: String
        let previous: SwipeDestination?
        let next: SwipeDestination?

        func destination(isNext: Bool) -> SwipeDestination? { isNext ? next : previous }
    }

    private let context: AppContext
    private let isCompact: Bool
    private let textClip = UIView()
    private let previousPage = SwipePageView()
    private let nextPage = SwipePageView()
    private let texts = UIView()
    private let title = MarqueeLabel()
    private let artistButton = UIButton(type: .custom)
    private let artist = MarqueeLabel()
    private let favorite: PlayerFavoriteButton
    private let more = UIButton(type: .custom)
    private let moreSymbol = UIImageView()
    private var showsFavorite = false
    private var swipe: SwipeContext?
    private var swipeOffset: CGFloat = 0
    private var swipeArmed: Bool?
    private var settleTask: Task<Void, Never>?
    private var lastSongId: String?
    private var swipeTextWidth: CGFloat = 0
    private let trackSpacing: CGFloat = 32
    private var swipeRegion: ((CGPoint) -> Bool)?

    private lazy var swipePan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    var isMarqueeActive = true {
        didSet { updateMarqueeActivity() }
    }

    init(context: AppContext, isCompact: Bool) {
        self.context = context
        self.isCompact = isCompact
        favorite = PlayerFavoriteButton(context: context, pointSize: 22, look: .feedback, tint: .white)
        super.init(frame: .zero)
        title.font = PlatformFont.display(.player)
        title.textColor = .white
        title.accessibilityTraits = .header
        artist.font = PlatformFont.text(.body)
        artist.textColor = UIColor.white.withAlphaComponent(0.65)
        artist.isUserInteractionEnabled = false
        artistButton.addSubview(artist)
        artistButton.showsMenuAsPrimaryAction = true
        artistButton.isPointerInteractionEnabled = true
        texts.addSubview(title)
        texts.addSubview(artistButton)
        texts.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        if isCompact {
            addSubview(texts)
        } else {
            textClip.clipsToBounds = true
            addSubview(textClip)
            previousPage.accessibilityElementsHidden = true
            nextPage.accessibilityElementsHidden = true
            textClip.addSubview(previousPage)
            textClip.addSubview(texts)
            textClip.addSubview(nextPage)
        }
        addSubview(favorite)
        moreSymbol.image = UIImage(
            systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        )
        moreSymbol.tintColor = .white
        moreSymbol.contentMode = .center
        moreSymbol.isUserInteractionEnabled = false
        more.addSubview(moreSymbol)
        more.showsMenuAsPrimaryAction = true
        more.isPointerInteractionEnabled = true
        more.pointerStyleProvider = { button, _, _ in
            UIPointerStyle(effect: .highlight(UITargetedPreview(view: button)), shape: .roundedRect(button.bounds, radius: 22))
        }
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { return completion([]) }
            completion(PlayerMenus.nowPlaying(context: self.context))
        }])
        more.configurationUpdateHandler = { [weak self] button in
            self?.moreSymbol.alpha = button.isHighlighted ? 0.6 : (button.isEnabled ? 1 : 0.35)
        }
        addSubview(more)
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func attachSwipe(to host: UIView, region: @escaping (CGPoint) -> Bool) {
        guard !isCompact else { return }
        swipeRegion = region
        host.addGestureRecognizer(swipePan)
    }

    func setTextOpacity(_ opacity: CGFloat) {
        (isCompact ? texts : textClip).alpha = opacity
    }

    func textFrame(in view: UIView) -> CGRect? {
        guard window != nil else { return nil }
        layoutIfNeeded()
        guard !texts.bounds.isEmpty else { return nil }
        return texts.convert(texts.bounds, to: view)
    }

    func textImage() -> UIImage? {
        guard alpha > 0, !texts.bounds.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(traitCollection.displayScale, 1)
        return UIGraphicsImageRenderer(bounds: texts.bounds, format: format).image { renderer in
            (texts.layer.presentation() ?? texts.layer).render(in: renderer.cgContext)
        }
    }

    private func updateMarqueeActivity() {
        let active = isMarqueeActive && swipe == nil
        title.isActive = active
        artist.isActive = active
    }

    private func follow() {
        let player = context.player
        let t = context.t
        let song = player.currentSong
        if !isCompact {
            let songId = song?.id
            if songId != lastSongId {
                lastSongId = songId
                if settleTask == nil, swipe != nil { resetSwipe(animated: false) }
            }
        }
        title.text = PlayerTitles.title(player, t)
        artist.text = PlayerTitles.subtitle(player, t) ?? ""
        artistButton.accessibilityLabel = artist.text
        if let song, song.artistId != nil || song.albumId != nil {
            let context = context
            artistButton.menu = UIMenu(children: PlayerMenus.artist(song, context: context))
            artistButton.isEnabled = true
        } else {
            artistButton.menu = nil
            artistButton.isEnabled = false
        }
        // A Companion preview is not a library song: it has no favorite.
        showsFavorite = song.map { !$0.isCompanionPreview } ?? false
        favorite.isHidden = !showsFavorite
        favorite.songID = showsFavorite ? song?.id : nil
        more.isEnabled = player.hasMedia
        let options = PlayerTitles.optionsLabel(player, t)
        more.accessibilityLabel = options
        more.toolTip = options
        setNeedsLayout()
    }

    /// The row's height at its full size; the compact row keeps it.
    var preferredHeight: CGFloat {
        max(44, ceil(title.font.lineHeight) + 2 + ceil(artist.font.lineHeight))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            title.font = PlatformFont.display(.player)
            artist.font = PlatformFont.text(.body)
            if !isCompact {
                previousPage.updateFonts()
                nextPage.updateFonts()
            }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = bounds
        var trailing = bounds.width
        more.frame = CGRect(x: trailing - 44, y: bounds.midY - 22, width: 44, height: 44)
        moreSymbol.frame = more.bounds
        trailing -= 44
        if showsFavorite {
            favorite.frame = CGRect(x: trailing - 4 - 44, y: bounds.midY - 22, width: 44, height: 44)
            trailing = favorite.frame.minX
        }
        let textWidth = max(trailing - 12, 0)
        let titleHeight = ceil(title.font.lineHeight)
        let artistHeight = ceil(artist.font.lineHeight)
        let textHeight = titleHeight + 2 + artistHeight
        let scale = isCompact ? PlayerRevealTiming.compactTitleScale : 1
        texts.transform = .identity
        texts.bounds = CGRect(x: 0, y: 0, width: textWidth, height: textHeight)
        if isCompact {
            texts.center = CGPoint(x: 0, y: bounds.midY)
        } else {
            swipeTextWidth = textWidth
            let leadingOverflow = NowPlayingMetrics.playbackInset
            textClip.frame = CGRect(
                x: -leadingOverflow, y: 0, width: textWidth + leadingOverflow, height: bounds.height
            )
            layoutSwipePages(leadingOverflow: leadingOverflow)
        }
        texts.transform = CGAffineTransform(scaleX: scale, y: scale)
        title.frame = CGRect(x: 0, y: 0, width: textWidth, height: titleHeight)
        // The marquee has no intrinsic width: its text's width, up to the room.
        let artistWidth = ceil(artist.sizeThatFits(CGSize(width: textWidth, height: artistHeight)).width)
        artistButton.frame = CGRect(x: 0, y: titleHeight + 2, width: max(artistWidth, 1), height: artistHeight)
        artist.frame = artistButton.bounds
    }

    private func layoutSwipePages(leadingOverflow: CGFloat = NowPlayingMetrics.playbackInset) {
        let width = swipeTextWidth
        let stride = width + trackSpacing
        let x = leadingOverflow + swipeOffset
        texts.center = CGPoint(x: x, y: bounds.midY)
        previousPage.frame = CGRect(x: x - stride, y: 0, width: width, height: bounds.height)
        nextPage.frame = CGRect(x: x + stride, y: 0, width: width, height: bounds.height)
    }

    private func makeSwipeContext() -> SwipeContext {
        peek {
            let player = context.player
            let t = context.t
            let queue = player.queue
            let next = queue.userQueue.first ?? queue.upNext.first
                ?? (player.repeatMode == .all && !player.isShuffleActive ? queue.history.first : nil)
            return SwipeContext(
                currentTitle: PlayerTitles.title(player, t),
                currentSubtitle: PlayerTitles.subtitle(player, t) ?? "",
                previous: queue.history.last.map(destination),
                next: next.map(destination)
            )
        }
    }

    private func destination(_ entry: QueueEntry) -> SwipeDestination {
        SwipeDestination(
            entry: entry,
            title: entry.song.title,
            subtitle: PlayerTitles.subtitle(of: entry.song)
        )
    }

    private var swipeThreshold: CGFloat {
        min(max(swipeTextWidth * 0.24, 36), 72)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === swipePan, settleTask == nil, swipeTextWidth > 0 else { return false }
        if let swipeRegion, let host = swipePan.view {
            let location = swipePan.location(in: host)
            let translation = swipePan.translation(in: host)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            guard swipeRegion(start) else { return false }
        }
        let velocity = swipePan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: self)
        switch pan.state {
        case .began, .changed:
            guard settleTask == nil else { return }
            if swipe == nil {
                let context = makeSwipeContext()
                swipe = context
                previousPage.show(title: context.previous?.title, subtitle: context.previous?.subtitle)
                nextPage.show(title: context.next?.title, subtitle: context.next?.subtitle)
                updateMarqueeActivity()
            }
            guard let swipe else { return }
            let isNext = translation.x < 0
            let width = max(swipeTextWidth, 1) + trackSpacing
            let limited = min(max(translation.x, -width), width)
            swipeOffset = swipe.destination(isNext: isNext) == nil ? limited * 0.12 : limited
            layoutSwipePages()
            let crossed = abs(translation.x) >= swipeThreshold && swipe.destination(isNext: isNext) != nil
            if crossed {
                if swipeArmed != isNext {
                    swipeArmed = isNext
                    context.haptic(.selection)
                }
            } else {
                swipeArmed = nil
            }
        case .ended:
            guard settleTask == nil, let swipe else { return resetSwipe(animated: true) }
            let isNext = translation.x < 0
            guard let destination = swipe.destination(isNext: isNext) else { return resetSwipe(animated: true) }
            let distance = abs(translation.x)
            let velocity = pan.velocity(in: self).x
            let projected = abs(translation.x + velocity * 0.25)
            let commits = distance >= swipeThreshold
                || (distance >= 12 && projected >= max(swipeTextWidth * 0.65, 60))
            guard commits else { return resetSwipe(animated: true) }
            if swipeArmed != isNext { context.haptic(.selection) }
            swipeArmed = nil
            settle(on: destination, isNext: isNext)
        default:
            if settleTask == nil { resetSwipe(animated: true) }
        }
    }

    private func settle(on destination: SwipeDestination, isNext: Bool) {
        let width = max(swipeTextWidth, 1) + trackSpacing
        swipeOffset = isNext ? -width : width
        UIView.animate(PlayerSpring(duration: 0.24, bounce: 0.05)) { self.layoutSwipePages() }
        let target = destination.entry.song.id
        let player = context.player
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            if peek({ player.currentSong?.id }) != target {
                try? await Task.sleep(for: .milliseconds(600))
            }
            guard !Task.isCancelled, let self else { return }
            self.settleTask = nil
            self.resetSwipe(animated: false)
        }
        if isNext {
            player.next()
        } else {
            player.play(entry: destination.entry)
        }
    }

    private func resetSwipe(animated: Bool) {
        swipeArmed = nil
        swipeOffset = 0
        swipe = nil
        if animated {
            UIView.animate(PlayerSpring(duration: 0.22, bounce: 0.08)) { self.layoutSwipePages() }
        } else {
            textClip.layer.removeAllAnimations()
            [texts, previousPage, nextPage].forEach { $0.layer.removeAllAnimations() }
            layoutSwipePages()
        }
        follow()
        updateMarqueeActivity()
    }

    private final class SwipePageView: UIView {
        private let title = MarqueeLabel()
        private let artist = MarqueeLabel()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            title.textColor = .white
            artist.textColor = UIColor.white.withAlphaComponent(0.65)
            for label in [title, artist] {
                label.respectsReduceMotion = false
                label.isActive = false
                addSubview(label)
            }
            updateFonts()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        func updateFonts() {
            title.font = PlatformFont.display(.player)
            artist.font = PlatformFont.text(.body)
            setNeedsLayout()
        }

        func show(title: String?, subtitle: String?) {
            isHidden = title == nil
            guard let title else { return }
            self.title.text = title
            self.artist.text = subtitle ?? ""
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let titleHeight = ceil(title.font.lineHeight)
            let artistHeight = ceil(artist.font.lineHeight)
            let textHeight = titleHeight + 2 + artistHeight
            let y = (bounds.height - textHeight) / 2
            title.frame = CGRect(x: 0, y: y, width: bounds.width, height: titleHeight)
            artist.frame = CGRect(x: 0, y: y + titleHeight + 2, width: bounds.width, height: artistHeight)
        }
    }
}

// MARK: - Status

/// Which device is being controlled, with a way back to this one, and the
/// sleep timer's time left with its menu.
final class NowPlayingStatusRow: UIView {
    private let context: AppContext
    private let remote = PlayerGlass.make()
    private let remoteIcon = UIImageView(image: UIImage(systemName: "hifispeaker.fill"))
    private let remoteLabel = UILabel()
    private let exitButton = UIButton(type: .system)
    private let sleep = PlayerGlass.make()
    private let sleepButton = UIButton(type: .custom)
    private let sleepIcon = UIImageView(image: UIImage(systemName: "moon.zzz.fill"))
    private let sleepLabel = UILabel()
    private var timer: Timer?
    private var showsRemote = false
    private var showsSleep = false

    private(set) var isShown = false
    var onChange: (() -> Void)?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        let font = PlatformFont.text(.footnote, weight: .semibold)
        for label in [remoteLabel, sleepLabel] {
            label.font = font
            label.textColor = .white
            label.adjustsFontForContentSizeCategory = true
        }
        sleepLabel.font = UIFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
        for icon in [remoteIcon, sleepIcon] {
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font)
            icon.tintColor = .white
            icon.contentMode = .center
        }
        exitButton.titleLabel?.font = font
        exitButton.setTitle(context.t("settings.crossDevice.playback.exitControl"), for: .normal)
        let coordination = context.coordination
        exitButton.addAction(UIAction { _ in coordination.stopControlling() }, for: .primaryActionTriggered)
        remote.contentView.addSubview(remoteIcon)
        remote.contentView.addSubview(remoteLabel)
        remote.contentView.addSubview(exitButton)
        sleep.contentView.addSubview(sleepButton)
        sleepButton.addSubview(sleepIcon)
        sleepButton.addSubview(sleepLabel)
        sleepButton.showsMenuAsPrimaryAction = true
        sleepButton.isPointerInteractionEnabled = true
        sleepButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            completion(PlayerMenus.sleepTimerItems(context: context, showsPresetTitle: true))
        }])
        sleepIcon.isUserInteractionEnabled = false
        sleepLabel.isUserInteractionEnabled = false
        addSubview(remote)
        addSubview(sleep)
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        timer?.invalidate()
    }

    var preferredHeight: CGFloat {
        ceil(remoteLabel.font.lineHeight) + 14
    }

    private func follow() {
        let player = context.player
        let t = context.t
        let target = player.target
        let sleepTimer = player.sleepTimer
        if case let .remote(_, deviceName) = target {
            remoteLabel.text = t("settings.crossDevice.playback.controllingDevice", ["name": deviceName])
            showsRemote = true
        } else {
            showsRemote = false
        }
        showsSleep = sleepTimer.isActive
        updateSleepText()
        if case .countdown = sleepTimer {
            if timer == nil {
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateSleepText() }
                }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
        let shown = showsRemote || showsSleep
        let changed = shown != isShown
        isShown = shown
        remote.isHidden = !showsRemote
        sleep.isHidden = !showsSleep
        if changed {
            alpha = shown ? 0 : 1
            transform = shown ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
            UIView.animatePlayer {
                self.alpha = shown ? 1 : 0
                self.transform = shown ? .identity : CGAffineTransform(scaleX: 0.9, y: 0.9)
            }
        }
        setNeedsLayout()
        onChange?()
    }

    private func updateSleepText() {
        let t = context.t
        switch peek({ context.player.sleepTimer }) {
        case .off: sleepLabel.text = nil
        case .endOfTrack: sleepLabel.text = t("player.sleepTimer.endOfTrack")
        case let .countdown(endsAt):
            sleepLabel.text = t(
                "player.sleepTimer.remaining", ["time": Formatters.clock(max(endsAt.timeIntervalSinceNow, 0))]
            )
        }
        sleepButton.accessibilityLabel = sleepLabel.text
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = preferredHeight
        var widths: [CGFloat] = []
        if showsRemote {
            let iconWidth = remoteIcon.intrinsicContentSize.width
            let labelWidth = ceil(remoteLabel.intrinsicContentSize.width)
            let exitWidth = ceil(exitButton.intrinsicContentSize.width)
            let maximum = bounds.width - (showsSleep ? 160 : 0) - 24
            let fitted = min(labelWidth, max(maximum - iconWidth - 6 - 10 - exitWidth - 24, 40))
            let width = 12 + iconWidth + 6 + fitted + 10 + exitWidth + 12
            remoteIcon.frame = CGRect(x: 12, y: 0, width: iconWidth, height: height)
            remoteLabel.frame = CGRect(x: remoteIcon.frame.maxX + 6, y: 0, width: fitted, height: height)
            exitButton.frame = CGRect(x: remoteLabel.frame.maxX + 10, y: 0, width: exitWidth, height: height)
            widths.append(width)
        }
        if showsSleep {
            let iconWidth = sleepIcon.intrinsicContentSize.width
            let labelWidth = ceil(sleepLabel.intrinsicContentSize.width)
            let width = 12 + iconWidth + 6 + labelWidth + 12
            sleepIcon.frame = CGRect(x: 12, y: 0, width: iconWidth, height: height)
            sleepLabel.frame = CGRect(x: sleepIcon.frame.maxX + 6, y: 0, width: labelWidth, height: height)
            widths.append(width)
        }
        let total = widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * 8
        var x = (bounds.width - total) / 2
        if showsRemote {
            remote.frame = CGRect(x: x, y: 0, width: widths[0], height: height)
            PlayerGlass.setCornerRadius(height / 2, of: remote)
            x = remote.frame.maxX + 8
        }
        if showsSleep {
            sleep.frame = CGRect(x: x, y: 0, width: widths.last ?? 0, height: height)
            PlayerGlass.setCornerRadius(height / 2, of: sleep)
            sleepButton.frame = sleep.bounds
        }
    }
}

// MARK: - Page buttons

/// Lyrics or Queue at the bottom of the player: black on a white circle
/// while its page shows.
final class NowPlayingPanelButton: UIButton {
    private let circle = UIView()
    private let symbol = UIImageView()
    private var isOn = false

    init(symbol name: String, label: String) {
        super.init(frame: .zero)
        circle.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        circle.alpha = 0
        circle.isUserInteractionEnabled = false
        addSubview(circle)
        symbol.image = UIImage(
            systemName: name,
            withConfiguration: UIImage.SymbolConfiguration(font: PlatformFont.text(.title3, weight: .medium))
        )
        symbol.contentMode = .center
        symbol.tintColor = UIColor.white.withAlphaComponent(0.7)
        symbol.isUserInteractionEnabled = false
        addSubview(symbol)
        accessibilityLabel = label
        toolTip = label
        isPointerInteractionEnabled = true
        pointerStyleProvider = { button, _, _ in
            UIPointerStyle(effect: .highlight(UITargetedPreview(view: button)), shape: .roundedRect(button.bounds, radius: 22))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The width of the symbol the button centers.
    var glyphWidth: CGFloat { symbol.image?.size.width ?? 24 }

    override var isHighlighted: Bool {
        didSet { symbol.alpha = isHighlighted ? 0.6 : (isEnabled ? 1 : 0.35) }
    }

    override var isEnabled: Bool {
        didSet { symbol.alpha = isEnabled ? 1 : 0.35 }
    }

    func setOn(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        accessibilityTraits = on ? [.button, .selected] : .button
        let apply = {
            self.circle.alpha = on ? 1 : 0
            self.symbol.tintColor = on ? .black : UIColor.white.withAlphaComponent(0.7)
        }
        if animated {
            UIView.animate(
                withDuration: PlayerMotion.toggleDuration, delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: apply
            )
        } else {
            apply()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        circle.frame = bounds
        circle.layer.cornerRadius = bounds.width / 2
        symbol.frame = bounds
    }
}

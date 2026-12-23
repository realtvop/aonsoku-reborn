import AonsokuKit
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
/// aside. In a low, wide window (an iPhone on its side, a flat iPad window)
/// the cover fills the left and everything else changes beside it: the title
/// row moves between the controls and the top, over lyrics or the queue. The
/// cover itself is the container's: this view only says where it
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
    private let headerArtworkButton = UIButton(type: .custom)
    private let controls = UIView()
    private let scrubber: PlaybackScrubberView
    private let transport: TransportControlsView
    private let volume: PlayerVolumeView
    private let panels = UIView()
    private let departingQueue = UIView()
    private let rotationDepartingQueue = UIView()
    private let bottomBar = UIView()
    private let lyricsButton: NowPlayingPanelButton
    private let queueButton: NowPlayingPanelButton
    private let routeButton = AudioRouteButton()
    private let devicesButton: PlayerSymbolButton

    private var shownPanel: NowPlayingPanel?
    private var hasShownPanel = false
    private var usesWideLayout = false
    private var usesLowLayout = false
    private var hasLaidOut = false
    private var lyricsControlsHidden = false
    private var didAutoHideLyricsFooter = false
    private var isPaused = false
    private var lastHasMedia: Bool?
    private var lastIsRadio: Bool?
    private var lastSongId: String?
    private var coverRect: CGRect = .zero
    private var displayedArtworkBottom: CGFloat = 0
    private var compactTransition: CompactPageTransition?
    private var lowTransition: LowPageTransition?
    private let departingQueueMask = CAGradientLayer()
    private var rotationTransition: RotationTransition?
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
            didAutoHideLyricsFooter = false
            finishCompactPageTransition()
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
        lyricsPanel.onPlaybackScroll = { [weak self] in self?.lyricsDidFollowPlayback() }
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
            guard let self, self.isExpanded, self.isCoverTitleShown else { return false }
            // The low layout's title stays while lyrics hide the footer, and
            // its cover and title have the controls beside and below them.
            if self.usesLowLayout, self.coverTitle.frame.contains(point) { return true }
            return (self.usesLowLayout || !self.isFooterHidden) && self.coverSwipeArea.frame.contains(point)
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
        departingQueueMask.colors = [
            UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor,
        ]
        departingQueue.layer.mask = departingQueueMask
        rotationDepartingQueue.clipsToBounds = true
        rotationDepartingQueue.isUserInteractionEnabled = false
        rotationDepartingQueue.accessibilityElementsHidden = true
        rotationDepartingQueue.isHidden = true
        for view: UIView in [
            panels, departingQueue, rotationDepartingQueue, headerArtworkButton, headerTitle, column, bottomBar, grabber,
        ] {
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
            finishCompactPageTransition()
            setLyricsControlsHidden(false)
            updateLyricsLoad()
        }
        if paused != isPaused {
            if hasLaidOut, !isChangingPage { onArtworkChange?(PlayerMotion.pausedCover) }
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
        didAutoHideLyricsFooter = false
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
            beginCompactPageTransition(from: previous)
            onArtworkChange?(PlayerMotion.pageTransition)
        } else {
            finishCompactPageTransition()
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

    private func lyricsDidFollowPlayback() {
        guard canHideLyricsFooter, !didAutoHideLyricsFooter, peek({ context.player.isPlaying }) else { return }
        didAutoHideLyricsFooter = true
        setLyricsControlsHidden(true)
    }

    private func setLyricsControlsHidden(_ hidden: Bool) {
        guard canHideLyricsFooter, hidden != lyricsControlsHidden else { return }
        lyricsControlsHidden = hidden
        setNeedsLayout()
        guard window != nil else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        UIView.animate(
            withDuration: reduceMotion ? 0.14 : 0.28,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, reduceMotion ? .curveLinear : .curveEaseOut]
        ) {
            if reduceMotion {
                self.updateFooterInteraction()
            } else {
                self.layoutIfNeeded()
            }
        }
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

    private var canHideLyricsFooter: Bool {
        isPresented && shownPanel == .lyrics && !usesWideLayout && (usesLowLayout || bounds.height > bounds.width)
    }

    /// The low layout shows lyrics and the queue in the controls' place.
    private var areControlsReplaced: Bool { usesLowLayout && shownPanel != nil }

    private var isFooterHidden: Bool { canHideLyricsFooter && lyricsControlsHidden }

    func lyricsOwnsFooterRecovery(in scroll: UIScrollView) -> Bool {
        isFooterHidden && scroll.isDescendant(of: lyricsPanel)
    }

    /// A page change is running on the cover's clock.
    private var isChangingPage: Bool { compactTransition != nil || lowTransition != nil }

    private struct CompactPageTransition {
        let from: NowPlayingPanel?
        let to: NowPlayingPanel?
        let fromCoverAlpha: CGFloat
        let fromCoverOffset: CGFloat
        let fromHeaderAlpha: CGFloat
        let fromHeaderOffset: CGFloat
        let fromQueueAlpha: CGFloat
        let fromQueueOffset: CGFloat
        let fromLyricsAlpha: CGFloat
        let fromLyricsOffset: CGFloat
        let fromQueueRows: QueuePanelView.RowsPresentation?
        let departingSnapshot: UIView?
        let tracksArtwork: Bool
        let startArtworkBottom: CGFloat
        let keepsHeaderInPlace: Bool
        let reduceMotion: Bool
    }

    private func beginCompactPageTransition(from previous: NowPlayingPanel?) {
        if usesLowLayout { return beginLowPageTransition(from: previous) }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        func liveState(of view: UIView) -> (alpha: CGFloat, offset: CGFloat) {
            if compactTransition != nil {
                return (view.alpha, view.transform.ty)
            }
            let presentation = view.layer.presentation()
            let alpha = presentation.map { CGFloat($0.opacity) } ?? view.alpha
            let offset = presentation.map { $0.affineTransform().ty } ?? view.transform.ty
            view.layer.removeAllAnimations()
            view.alpha = alpha
            view.transform = offset == 0 ? .identity : CGAffineTransform(translationX: 0, y: offset)
            return (alpha, offset)
        }

        let coverState = liveState(of: coverTitle)
        let headerState = liveState(of: headerTitle)
        let queueState = liveState(of: queueTitle)
        let lyricsState = liveState(of: lyricsPanel)

        var continuationRows: QueuePanelView.RowsPresentation?
        if let existing = compactTransition?.departingSnapshot {
            continuationRows = .init(offset: existing.frame.minY, opacity: existing.alpha)
        } else if shownPanel == .queue, previous == .queue {
            continuationRows = queuePanel.pageRowsPresentation
        }
        clearDepartingQueue()

        var capture: QueuePanelView.DepartureSnapshot?
        let wasQueuePinned = queuePanel.isPinned
        if previous == .queue, shownPanel != .queue {
            capture = queuePanel.snapshotForDeparture { [weak self] in
                self?.queueTitle.setPagePresentation(offset: 0, opacity: 0)
            }
            // Restore queueTitle's live opacity if snapshot hid it.
            queueTitle.setPagePresentation(offset: queueState.offset, opacity: queueState.alpha)
        }

        var departingSnapshot: UIView?
        var tracksArtwork = false
        if let capture {
            let containerFrame = queuePanel.convert(capture.frame, to: self)
            departingQueue.frame = containerFrame
            departingQueue.isHidden = false
            updateDepartingQueueMask(topFade: capture.tracksArtwork ? 0 : 24, bottomFade: 28)
            capture.view.frame = departingQueue.bounds
            departingQueue.addSubview(capture.view)
            departingSnapshot = capture.view
            tracksArtwork = capture.tracksArtwork
        }

        let defaultQueueOffset: CGFloat = previous == nil ? 18 : 14
        let fromQueueRows: QueuePanelView.RowsPresentation? = shownPanel == .queue
            ? .init(
                offset: reduceMotion ? 0 : (continuationRows?.offset ?? defaultQueueOffset),
                opacity: continuationRows?.opacity ?? 0
            )
            : nil
        if let fromQueueRows {
            queuePanel.pageRowsPresentation = fromQueueRows
        }

        let keepsHeaderInPlace: Bool = {
            if previous == .lyrics, shownPanel == .queue { return true }
            if previous == .queue, shownPanel == .lyrics { return wasQueuePinned }
            return false
        }()

        let startBottom = displayedArtworkBottom > 0 ? displayedArtworkBottom : artworkTarget().frame.maxY
        compactTransition = CompactPageTransition(
            from: previous,
            to: shownPanel,
            fromCoverAlpha: coverState.alpha,
            fromCoverOffset: coverState.offset,
            fromHeaderAlpha: headerState.alpha,
            fromHeaderOffset: headerState.offset,
            fromQueueAlpha: queueState.alpha,
            fromQueueOffset: queueState.offset,
            fromLyricsAlpha: lyricsState.alpha,
            fromLyricsOffset: lyricsState.offset,
            fromQueueRows: fromQueueRows,
            departingSnapshot: departingSnapshot,
            tracksArtwork: tracksArtwork,
            startArtworkBottom: startBottom,
            keepsHeaderInPlace: keepsHeaderInPlace,
            reduceMotion: reduceMotion
        )
    }

    private func updateDepartingQueueMask(topFade: CGFloat, bottomFade: CGFloat) {
        let bounds = departingQueue.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        departingQueueMask.frame = bounds
        let height = max(bounds.height, 1)
        let topStop = Double(min(topFade / height, 0.45))
        let bottomStop = Double(max(1 - bottomFade / height, 0.55))
        departingQueueMask.locations = [0, NSNumber(value: topStop), NSNumber(value: bottomStop), 1]
        CATransaction.commit()
    }

    private func clearDepartingQueue() {
        departingQueue.subviews.forEach { $0.removeFromSuperview() }
        departingQueue.isHidden = true
    }

    private func finishCompactPageTransition() {
        guard isChangingPage else { return }
        compactTransition = nil
        lowTransition = nil
        clearDepartingQueue()
        queuePanel.pageRowsPresentation = nil
        for row in [coverTitle, headerTitle, queueTitle] { row.setPagePresentation(offset: 0, opacity: 1) }
        applyPanelState(animated: false)
    }

    private func pagePhase(_ progress: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        let fraction = min(max((progress - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        return fraction * fraction * (3 - 2 * fraction)
    }

    private func springWindow(_ progress: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        min(max((progress - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    /// Reveals the selected panel. During compact page switches, `compactTransition`
    /// owns titles, lyrics and queue row presentation on the artwork clock.
    private func applyPanelState(animated: Bool) {
        let panel = shownPanel
        let compact = !usesWideLayout
        lyricsPanel.isActive = panel == .lyrics && isPresented
        // A scrolling table can keep drawing rows while they are being recycled.
        queuePanel.isHidden = panel != .queue
        queuePanel.showsCurrentTrack = compact
        queuePanel.keepsCurrentArtworkSlot = !usesLowLayout
        queueTitle.isFullSize = usesLowLayout
        queuePanel.isActive = panel == .queue && isPresented
        panels.isUserInteractionEnabled = panel != nil
        panels.accessibilityElementsHidden = panel == nil
        headerArtworkButton.isHidden = !(compact && !usesLowLayout && panel == .lyrics)

        if !isChangingPage, rotationTransition?.didSwitchLayout != true {
            let rise = compact ? PlayerRevealTiming.panelRise : 0
            let slide = compact ? 0 : PlayerRevealTiming.wideSlide
            PlayerContentReveal.apply(
                to: lyricsPanel, visible: panel == .lyrics, rise: rise, slide: slide, animated: animated
            )
            PlayerContentReveal.apply(
                to: queuePanel, visible: compact || panel == .queue, rise: 0, slide: slide,
                animated: animated && panel == .queue
            )
        } else if !isChangingPage {
            lyricsPanel.transform = .identity
            lyricsPanel.alpha = panel == .lyrics ? 1 : 0
            lyricsPanel.isUserInteractionEnabled = panel == .lyrics
            lyricsPanel.accessibilityElementsHidden = panel != .lyrics
            queuePanel.transform = .identity
            // `rotationTransition` owns `queuePanel.alpha` when switching Wide <-> Compact on Queue.
            if panel != .queue { queuePanel.alpha = 0 }
        } else {
            lyricsPanel.isUserInteractionEnabled = panel == .lyrics
            lyricsPanel.accessibilityElementsHidden = panel != .lyrics
        }
        // The compact table stays mounted for row reveals. Only Queue owns its touches.
        queuePanel.isUserInteractionEnabled = panel == .queue
        queuePanel.accessibilityElementsHidden = panel != .queue
        applyMetadataState(animated: animated)
        updateFooterInteraction()
    }

    /// The low layout keeps the title row over lyrics too. Over the queue it
    /// is the list's own row once the page change ends.
    private var isCoverTitleShown: Bool {
        usesWideLayout || shownPanel == nil || (usesLowLayout && shownPanel == .lyrics)
    }
    private var isHeaderTitleShown: Bool { !usesWideLayout && !usesLowLayout && shownPanel == .lyrics }
    private var isQueueTitleShown: Bool { !usesWideLayout && shownPanel == .queue && isPresented }

    /// The title row the selected page shows.
    private var shownTitle: NowPlayingTitleRow {
        if isCoverTitleShown { return coverTitle }
        return shownPanel == .lyrics ? headerTitle : queueTitle
    }

    private struct RotationTransition {
        let panel: NowPlayingPanel?
        var didSwitchLayout = false
        var outgoingTitle: NowPlayingTitleRow?
        var incomingTitle: NowPlayingTitleRow?
        var departingQueueSnapshot: UIView?
    }

    func beginRotationTransition(to size: CGSize) {
        finishCompactPageTransition()
        finishRotationTransition()
        let panel = shownPanel
        let likelyLow = NowPlayingMetrics.usesLowLayout(size: size)
        let likelyWide = !likelyLow && NowPlayingMetrics.usesWideLayout(
            size: size, isRegularWidth: traitCollection.horizontalSizeClass == .regular || size.width >= 680
        )
        var snapshot: UIView?
        if isExpanded, panel == .queue, likelyWide != usesWideLayout || likelyLow != usesLowLayout {
            if let captured = queuePanel.snapshotForRotation() {
                rotationDepartingQueue.frame = panels.convert(queuePanel.frame, to: self)
                captured.frame = rotationDepartingQueue.bounds
                rotationDepartingQueue.addSubview(captured)
                rotationDepartingQueue.alpha = 1
                rotationDepartingQueue.isHidden = false
                snapshot = captured
            }
        }
        rotationTransition = RotationTransition(panel: panel, departingQueueSnapshot: snapshot)
    }

    func animateRotationTransition(with coordinator: UIViewControllerTransitionCoordinator) {
        guard let rotation = rotationTransition else { return }
        guard rotation.didSwitchLayout, rotation.panel != nil else {
            clearRotationQueueSnapshot()
            return
        }
        let switchesQueue = rotation.panel == .queue
        if coordinator.isAnimated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animateKeyframes(
                withDuration: coordinator.transitionDuration, delay: 0, options: [.calculationModeLinear]
            ) {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.22) {
                    rotation.outgoingTitle?.alpha = 0
                    self.rotationDepartingQueue.alpha = 0
                }
                if switchesQueue {
                    UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.24) {
                        self.queuePanel.alpha = 0
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.24, relativeDuration: 0.28) {
                        self.queuePanel.alpha = 1
                    }
                }
                UIView.addKeyframe(withRelativeStartTime: 0.32, relativeDuration: 0.33) {
                    rotation.incomingTitle?.alpha = 1
                }
            }
        } else {
            rotation.outgoingTitle?.alpha = 0
            rotationDepartingQueue.alpha = 0
            if switchesQueue { queuePanel.alpha = 1 }
            rotation.incomingTitle?.alpha = 1
        }
    }

    func finishRotationTransition() {
        guard rotationTransition != nil else { return }
        rotationTransition = nil
        clearRotationQueueSnapshot()
        queuePanel.alpha = 1
        applyMetadataState(animated: false)
    }

    private func clearRotationQueueSnapshot() {
        rotationDepartingQueue.subviews.forEach { $0.removeFromSuperview() }
        rotationDepartingQueue.isHidden = true
        rotationDepartingQueue.alpha = 1
    }

    private func applyMetadataState(animated: Bool) {
        // Keep an outgoing marquee in motion while its row is still visible.
        coverTitle.isMarqueeActive = isCoverTitleShown || coverTitle.alpha > 0.01
        coverTitle.accessibilityElementsHidden = !isCoverTitleShown
        headerTitle.isMarqueeActive = isHeaderTitleShown || headerTitle.alpha > 0.01
        queueTitle.isMarqueeActive = isQueueTitleShown || queueTitle.alpha > 0.01
        if isChangingPage || rotationTransition?.didSwitchLayout == true {
            coverTitle.isUserInteractionEnabled = isCoverTitleShown
            headerTitle.isUserInteractionEnabled = isHeaderTitleShown
            headerTitle.accessibilityElementsHidden = !isHeaderTitleShown
            queueTitle.isUserInteractionEnabled = isQueueTitleShown
            queueTitle.accessibilityElementsHidden = !isQueueTitleShown
        } else {
            coverTitle.setPagePresentation(offset: 0, opacity: isCoverTitleShown ? 1 : 0)
            coverTitle.isUserInteractionEnabled = isCoverTitleShown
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

    /// Drives the compact cover/lyrics/queue transition on the artwork spring,
    /// keeping the unified title rows (text + actions), cover, and panels
    /// synchronized with zero overlap or detached buttons.
    func updatePageTransition(artwork: CGRect, progress: CGFloat?) {
        displayedArtworkBottom = artwork.maxY
        if let lowTransition { return updateLowPageTransition(lowTransition, progress: progress) }
        guard let transition = compactTransition else { return }
        guard let progress, progress < 1 else {
            finishCompactPageTransition()
            return
        }
        func phase(_ range: ClosedRange<CGFloat>) -> CGFloat {
            transition.reduceMotion ? progress : pagePhase(progress, in: range)
        }

        // 1. Metadata rows (title + artist + favorite + more move & fade as one).
        // Cover <-> Panel transitions are exact mirrors of each other:
        // coverTitle always rides beneath the cover's bottom edge (`artwork.maxY`),
        // fading out over the first half when shrinking and fading in over the
        // second half when expanding; compact header titles fade in/out in place.
        switch (transition.from, transition.to) {
        case (nil, .lyrics), (nil, .queue):
            let out = phase(0.00...0.56)
            let artworkTravel = artwork.maxY - transition.startArtworkBottom
            let coverOffset = transition.reduceMotion ? 0 : transition.fromCoverOffset + artworkTravel
            coverTitle.setPagePresentation(offset: coverOffset, opacity: transition.fromCoverAlpha * (1 - out))

            let incoming = transition.to == .lyrics ? headerTitle : queueTitle
            let otherCompact = transition.to == .lyrics ? queueTitle : headerTitle
            let fromAlpha = transition.to == .lyrics ? transition.fromHeaderAlpha : transition.fromQueueAlpha
            let fadeIn = phase(fromAlpha > 0.05 ? 0.00...0.80 : 0.60...0.96)
            incoming.setPagePresentation(offset: 0, opacity: playerMix(fromAlpha, 1, fadeIn))
            let otherAlpha = transition.to == .lyrics ? transition.fromQueueAlpha : transition.fromHeaderAlpha
            otherCompact.setPagePresentation(offset: 0, opacity: otherAlpha * (1 - phase(0.00...0.40)))

        case (.lyrics, nil), (.queue, nil):
            let outgoing = transition.from == .lyrics ? headerTitle : queueTitle
            let otherCompact = transition.from == .lyrics ? queueTitle : headerTitle
            let fromAlpha = transition.from == .lyrics ? transition.fromHeaderAlpha : transition.fromQueueAlpha
            let fromOffset = transition.from == .lyrics ? transition.fromHeaderOffset : transition.fromQueueOffset
            let out = phase(0.00...0.40)
            outgoing.setPagePresentation(offset: fromOffset, opacity: fromAlpha * (1 - out))
            let otherAlpha = transition.from == .lyrics ? transition.fromQueueAlpha : transition.fromHeaderAlpha
            otherCompact.setPagePresentation(offset: 0, opacity: otherAlpha * (1 - out))

            let fadeIn = phase(transition.fromCoverAlpha > 0.05 ? 0.00...0.85 : 0.44...0.96)
            let targetCoverBottom = PlayerArtworkGeometry.paused(coverRect, isPaused: isPaused).maxY
            let coverOffset = transition.reduceMotion ? 0 : (artwork.maxY - targetCoverBottom)
            coverTitle.setPagePresentation(
                offset: coverOffset, opacity: playerMix(transition.fromCoverAlpha, 1, fadeIn)
            )

        case (.lyrics, .queue), (.queue, .lyrics):
            let coverOut = phase(0.00...0.40)
            coverTitle.setPagePresentation(
                offset: transition.fromCoverOffset, opacity: transition.fromCoverAlpha * (1 - coverOut)
            )
            let outgoing = transition.from == .lyrics ? headerTitle : queueTitle
            let incoming = transition.to == .lyrics ? headerTitle : queueTitle
            let fromOutAlpha = transition.from == .lyrics ? transition.fromHeaderAlpha : transition.fromQueueAlpha
            let fromInAlpha = transition.to == .lyrics ? transition.fromHeaderAlpha : transition.fromQueueAlpha
            if transition.keepsHeaderInPlace {
                let steadyAlpha = playerMix(max(fromOutAlpha, fromInAlpha), 1, phase(0.00...0.45))
                incoming.setPagePresentation(offset: 0, opacity: steadyAlpha)
                outgoing.setPagePresentation(offset: 0, opacity: 0)
            } else {
                let out = phase(0.00...0.38)
                outgoing.setPagePresentation(offset: 0, opacity: fromOutAlpha * (1 - out))
                let fadeIn = phase(fromInAlpha > 0.05 ? 0.00...0.80 : 0.50...0.92)
                incoming.setPagePresentation(offset: 0, opacity: playerMix(fromInAlpha, 1, fadeIn))
            }

        default:
            break
        }

        // 2. Lyrics panel (follows the spring curve smoothly without smoothstep whip).
        if transition.to == .lyrics {
            let travel = transition.reduceMotion ? progress : springWindow(progress, in: 0.20...1.0)
            let fade = transition.reduceMotion ? progress : phase(transition.from == nil ? 0.36...0.90 : 0.25...0.85)
            let rise: CGFloat = transition.from == nil ? 18 : 14
            let startOffset = transition.fromLyricsOffset != 0 ? transition.fromLyricsOffset : rise
            let offset = transition.reduceMotion ? 0 : playerMix(startOffset, 0, travel)
            lyricsPanel.transform = offset == 0 ? .identity : CGAffineTransform(translationX: 0, y: offset)
            lyricsPanel.alpha = playerMix(transition.fromLyricsAlpha, 1, fade)
        } else if transition.from == .lyrics {
            let travel = transition.reduceMotion ? progress : springWindow(progress, in: 0.00...0.70)
            let out = phase(0.00...0.52)
            let drift: CGFloat = transition.reduceMotion ? 0 : (transition.to == nil ? 18 : 14) * travel
            lyricsPanel.transform = drift == 0 ? .identity : CGAffineTransform(translationX: 0, y: transition.fromLyricsOffset + drift)
            lyricsPanel.alpha = transition.fromLyricsAlpha * (1 - out)
        } else {
            lyricsPanel.transform = .identity
            lyricsPanel.alpha = 0
        }

        // 3. Queue panel (glides smoothly on the spring curve when entering;
        //    pushed down beneath the expanding cover when leaving).
        if transition.to == .queue, let fromRows = transition.fromQueueRows {
            let travel = transition.reduceMotion ? progress : springWindow(progress, in: 0.22...1.0)
            let fade = transition.reduceMotion ? progress : phase(transition.from == nil ? 0.38...0.92 : 0.25...0.85)
            queuePanel.pageRowsPresentation = .init(
                offset: transition.reduceMotion ? 0 : playerMix(fromRows.offset, 0, travel),
                opacity: playerMix(fromRows.opacity, 1, fade)
            )
        } else {
            queuePanel.pageRowsPresentation = nil
        }

        if let snapshot = transition.departingSnapshot {
            if transition.tracksArtwork {
                let offset = transition.reduceMotion
                    ? 0 : max(artwork.maxY - transition.startArtworkBottom, 0) + 28 * progress
                snapshot.center = CGPoint(x: departingQueue.bounds.midX, y: departingQueue.bounds.midY + offset)
                snapshot.alpha = 1 - phase(0.06...0.64)
            } else {
                let out = phase(0.00...0.50)
                let offset = transition.reduceMotion ? 0 : 18 * springWindow(progress, in: 0.00...0.65)
                snapshot.center = CGPoint(x: departingQueue.bounds.midX, y: departingQueue.bounds.midY + offset)
                snapshot.alpha = 1 - out
            }
        }
        coverTitle.isMarqueeActive = isCoverTitleShown || coverTitle.alpha > 0.01
        headerTitle.isMarqueeActive = isHeaderTitleShown || headerTitle.alpha > 0.01
        queueTitle.isMarqueeActive = isQueueTitleShown || queueTitle.alpha > 0.01
    }

    // MARK: Low layout pages

    /// A page change beside the low layout's cover. The title row travels
    /// between its place over the controls and the top of the column, where
    /// the queue's own row takes over once it has arrived.
    private struct LowPageTransition {
        let to: NowPlayingPanel?
        /// Where the title row was, or nil if it had scrolled out of the queue.
        let fromTitleY: CGFloat?
        let fromTitleAlpha: CGFloat
        let fromControlsAlpha: CGFloat
        let fromLyricsAlpha: CGFloat
        let fromLyricsOffset: CGFloat
        let fromQueueRows: QueuePanelView.RowsPresentation?
        let departingSnapshot: UIView?
        let reduceMotion: Bool
    }

    private func beginLowPageTransition(from previous: NowPlayingPanel?) {
        let isInterrupting = lowTransition != nil
        let controlsAlpha = controls.layer.presentation().map { CGFloat($0.opacity) } ?? controls.alpha
        let lyricsAlpha = isInterrupting || previous == .lyrics ? lyricsPanel.alpha : 0
        let lyricsOffset = isInterrupting ? lyricsPanel.transform.ty : 0

        var titleY: CGFloat? = coverTitle.center.y + coverTitle.transform.ty
        var titleAlpha = coverTitle.alpha
        if !isInterrupting, previous == .queue {
            titleY = queuePanel.isCurrentRowVisible
                ? queuePanel.currentRowFrame.map { queuePanel.convert($0, to: self).midY } : nil
            titleAlpha = titleY == nil ? 0 : 1
        }

        var continuationRows: QueuePanelView.RowsPresentation?
        if let snapshot = lowTransition?.departingSnapshot {
            continuationRows = .init(offset: snapshot.frame.minY, opacity: snapshot.alpha)
        }
        clearDepartingQueue()
        var departingSnapshot: UIView?
        if previous == .queue, shownPanel != .queue,
           let capture = queuePanel.snapshotForDeparture(hidingCurrentMetadata: { [weak self] in
               self?.queueTitle.setPagePresentation(offset: 0, opacity: 0)
           }) {
            departingQueue.frame = queuePanel.convert(capture.frame, to: self)
            departingQueue.isHidden = false
            updateDepartingQueueMask(topFade: capture.tracksArtwork ? 0 : 8, bottomFade: 28)
            capture.view.frame = departingQueue.bounds
            departingQueue.addSubview(capture.view)
            departingSnapshot = capture.view
        }

        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        lowTransition = LowPageTransition(
            to: shownPanel, fromTitleY: titleY, fromTitleAlpha: titleAlpha,
            fromControlsAlpha: controlsAlpha, fromLyricsAlpha: lyricsAlpha, fromLyricsOffset: lyricsOffset,
            fromQueueRows: shownPanel == .queue
                ? .init(offset: reduceMotion ? 0 : continuationRows?.offset ?? 18, opacity: continuationRows?.opacity ?? 0)
                : nil,
            departingSnapshot: departingSnapshot, reduceMotion: reduceMotion
        )
        controls.layer.removeAllAnimations()
        lyricsPanel.layer.removeAllAnimations()
    }

    private func updateLowPageTransition(_ transition: LowPageTransition, progress: CGFloat?) {
        guard let progress, progress < 1 else {
            finishCompactPageTransition()
            return
        }
        let reduceMotion = transition.reduceMotion
        func phase(_ range: ClosedRange<CGFloat>) -> CGFloat {
            reduceMotion ? progress : pagePhase(progress, in: range)
        }

        // The title row travels opaque; from out of view it fades in.
        let travel = transition.fromTitleY.map { $0 - coverTitle.center.y } ?? 0
        if reduceMotion {
            let from = abs(travel) > 1 ? 0 : transition.fromTitleAlpha
            coverTitle.setPagePresentation(offset: 0, opacity: playerMix(from, 1, progress))
        } else {
            coverTitle.setPagePresentation(
                offset: travel * (1 - progress), opacity: playerMix(transition.fromTitleAlpha, 1, phase(0.00...0.50))
            )
        }
        queueTitle.setPagePresentation(offset: 0, opacity: 0)
        coverTitle.isMarqueeActive = true

        controls.alpha = transition.to == nil
            ? playerMix(transition.fromControlsAlpha, 1, phase(0.34...0.92))
            : transition.fromControlsAlpha * (1 - phase(0.00...0.45))

        if transition.to == .lyrics {
            let start = transition.fromLyricsOffset != 0 ? transition.fromLyricsOffset : 18
            let offset = reduceMotion ? 0 : playerMix(start, 0, springWindow(progress, in: 0.20...1.0))
            lyricsPanel.transform = CGAffineTransform(translationX: 0, y: offset)
            lyricsPanel.alpha = playerMix(transition.fromLyricsAlpha, 1, phase(0.30...0.88))
        } else {
            let drift = reduceMotion ? 0 : 18 * springWindow(progress, in: 0.00...0.70)
            lyricsPanel.transform = CGAffineTransform(translationX: 0, y: transition.fromLyricsOffset + drift)
            lyricsPanel.alpha = transition.fromLyricsAlpha * (1 - phase(0.00...0.50))
        }

        queuePanel.pageRowsPresentation = transition.fromQueueRows.map {
            .init(
                offset: reduceMotion ? 0 : playerMix($0.offset, 0, springWindow(progress, in: 0.22...1.0)),
                opacity: playerMix($0.opacity, 1, phase(0.30...0.90))
            )
        }
        if let snapshot = transition.departingSnapshot {
            let offset = reduceMotion ? 0 : 18 * springWindow(progress, in: 0.00...0.65)
            snapshot.center = CGPoint(x: departingQueue.bounds.midX, y: departingQueue.bounds.midY + offset)
            snapshot.alpha = 1 - phase(0.00...0.50)
        }
    }

    /// The footer takes touches once the player is open, and stays mounted
    /// but out of reach while lyrics hide it.
    private func updateFooterInteraction() {
        let hidden = isFooterHidden
        let enabled = !hidden && isExpanded
        let controlsEnabled = enabled && !areControlsReplaced
        controls.isUserInteractionEnabled = controlsEnabled
        bottomBar.isUserInteractionEnabled = enabled
        statusRow.isUserInteractionEnabled = isExpanded
        let titleEnabled = (enabled || (usesLowLayout && isExpanded)) && isCoverTitleShown
        coverSwipeArea.isUserInteractionEnabled = titleEnabled
        coverTitle.isUserInteractionEnabled = titleEnabled
        controls.accessibilityElementsHidden = !controlsEnabled
        bottomBar.accessibilityElementsHidden = hidden || !isExpanded
        if lowTransition == nil { controls.alpha = hidden || areControlsReplaced ? 0 : 1 }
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
        let low = NowPlayingMetrics.usesLowLayout(size: bounds.size)
        let wide = !low && NowPlayingMetrics.usesWideLayout(
            size: content.size, isRegularWidth: traitCollection.horizontalSizeClass == .regular
        )
        lyricsPanel.baseSize = low
            ? LyricsMetrics.lowBaseSize(windowHeight: Double(bounds.height)) : LyricsMetrics.baseSize(isCompact: !wide)
        let resizedColumns = NowPlayingColumns(width: content.width)
        let switchesLayout = wide != usesWideLayout || low != usesLowLayout
        let switchedLayout = switchesLayout && hasLaidOut
        if switchesLayout || !hasLaidOut {
            finishCompactPageTransition()
            let previousTitle = shownTitle
            usesWideLayout = wide
            usesLowLayout = low
            if state.usesWideLayout != wide { state.usesWideLayout = wide }
            if state.usesLowLayout != low { state.usesLowLayout = low }
            lyricsControlsHidden = false
            columns = resizedColumns
            slide.snap(to: [Double(columns.playbackOffset(isSplit: wide && shownPanel != nil))])
            slideLink.isEnabled = false
            transport.showsModeButtons = wide
            if switchedLayout, rotationTransition != nil, shownPanel != nil {
                rotationTransition?.didSwitchLayout = true
                // Leaving the queue's own row, `queueTitle` is captured inside
                // `rotationDepartingQueue` so it fades out cleanly instead of
                // vanishing when `rebuild()` drops `QueueCurrentCell`.
                let nextTitle = shownTitle
                let outgoing = previousTitle === queueTitle || previousTitle === nextTitle ? nil : previousTitle
                let incoming = previousTitle === nextTitle && nextTitle !== queueTitle ? nil : nextTitle
                rotationTransition?.outgoingTitle = outgoing
                rotationTransition?.incomingTitle = incoming
                UIView.performWithoutAnimation {
                    outgoing?.setPagePresentation(offset: 0, opacity: 1)
                    incoming?.setPagePresentation(offset: 0, opacity: 0)
                    if shownPanel == .queue { queuePanel.alpha = 0 }
                }
            }
            applyPanelState(animated: false)
        } else if wide, resizedColumns != columns {
            // A resize within the wide layout puts the column at once.
            columns = resizedColumns
            slide.snap(to: [Double(columns.playbackOffset(isSplit: shownPanel != nil))])
            slideLink.isEnabled = false
        }
        if !canHideLyricsFooter { lyricsControlsHidden = false }
        hasLaidOut = true
        let snapBoundsForRotation = rotationTransition != nil
        if snapBoundsForRotation {
            UIView.performWithoutAnimation {
                column.transform = .identity
                column.frame = bounds
            }
        } else {
            column.transform = .identity
            column.frame = bounds
        }
        if low {
            layoutLow(snapBounds: snapBoundsForRotation)
        } else if wide {
            layoutWide(in: content, snapBounds: snapBoundsForRotation)
        } else {
            layoutCompact(in: content, snapBounds: snapBoundsForRotation)
        }
        if snapBoundsForRotation {
            UIView.performWithoutAnimation {
                self.controls.layoutIfNeeded()
                self.coverTitle.layoutIfNeeded()
                self.headerTitle.layoutIfNeeded()
                self.panels.layoutIfNeeded()
                self.bottomBar.layoutIfNeeded()
                if switchedLayout, !wide, self.shownPanel == .queue {
                    self.queuePanel.prepareForPresentation()
                }
            }
        } else if switchedLayout, !wide, shownPanel == .queue {
            queuePanel.layoutIfNeeded()
            queuePanel.prepareForPresentation()
        }
        applySlide()
        if isFooterHidden, !UIAccessibility.isReduceMotionEnabled {
            if usesLowLayout {
                bottomBar.center.y += bounds.maxY - bottomBar.center.y + bottomBar.bounds.height / 2
            } else {
                let drop = controls.bounds.height + bottomBar.bounds.height + contentInsets.bottom
                controls.center.y += drop
                bottomBar.center.y += drop
            }
        }
        updateFooterInteraction()
        onArtworkChange?(nil)
    }

    private func controlsHeight(width: CGFloat, transportPadding: CGFloat) -> CGFloat {
        scrubber.sizeThatFits(CGSize(width: width, height: 0)).height
            + transport.sizeThatFits(CGSize(width: width, height: 0)).height
            + transportPadding * 2
            + volume.sizeThatFits(CGSize(width: width, height: 0)).height
    }

    private func layoutControls(
        in frame: CGRect, transportPadding: CGFloat, showsVolume: Bool = true, snapBounds: Bool
    ) {
        let layoutInternal = {
            self.controls.bounds = CGRect(origin: .zero, size: frame.size)
            let width = frame.width
            let scrubberHeight = self.scrubber.sizeThatFits(CGSize(width: width, height: 0)).height
            let transportHeight = self.transport.sizeThatFits(CGSize(width: width, height: 0)).height
            let volumeHeight = showsVolume ? self.volume.sizeThatFits(CGSize(width: width, height: 0)).height : 0
            self.volume.isHidden = !showsVolume
            self.scrubber.frame = CGRect(x: 0, y: 0, width: width, height: scrubberHeight)
            self.transport.frame = CGRect(
                x: 0, y: scrubberHeight + transportPadding, width: width, height: transportHeight
            )
            self.volume.frame = CGRect(
                x: 0, y: self.transport.frame.maxY + transportPadding,
                width: width, height: volumeHeight
            )
        }
        if snapBounds {
            UIView.performWithoutAnimation(layoutInternal)
            controls.center = CGPoint(x: frame.midX, y: frame.midY)
        } else {
            layoutInternal()
            controls.center = CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    private func place(_ view: UIView, _ frame: CGRect, snapBounds: Bool = false) {
        if snapBounds {
            UIView.performWithoutAnimation {
                view.bounds = CGRect(origin: .zero, size: frame.size)
            }
        } else {
            view.bounds = CGRect(origin: .zero, size: frame.size)
        }
        view.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    private func layoutStatus(in column: CGRect, top: CGFloat, snapBounds: Bool) -> CGFloat {
        let height = statusRow.preferredHeight
        place(statusRow, CGRect(x: column.minX, y: top + 4, width: column.width, height: height), snapBounds: snapBounds)
        return statusRow.isShown ? top + 4 + height : top
    }

    private func layoutCompact(in content: CGRect, snapBounds: Bool) {
        let width = NowPlayingMetrics.compactWidth(for: content.width)
        let area = CGRect(x: content.midX - width / 2, y: content.minY, width: width, height: content.height)
        let inset = NowPlayingMetrics.playbackInset
        layoutGrabber(CGRect(x: area.minX, y: area.minY, width: area.width, height: NowPlayingMetrics.grabberHeight))
        let top = layoutStatus(in: area, top: area.minY + NowPlayingMetrics.grabberHeight, snapBounds: snapBounds)

        let controlsWidth = max(area.width - inset * 2, 0)
        let titleHeight = coverTitle.preferredHeight
        let standard = NowPlayingCompactLayout.ControlSpacing.standard
        let baseFooterHeight = standard.barTop + 44 + standard.barBottom
            + controlsHeight(width: controlsWidth, transportPadding: standard.transportPadding)
            + standard.titleGap + titleHeight
        let spacing = NowPlayingCompactLayout.ControlSpacing.compact(
            contentSize: content.size,
            isRegularWidth: traitCollection.horizontalSizeClass == .regular,
            coverWidth: controlsWidth,
            baseFooterHeight: baseFooterHeight,
            topInset: top - content.minY
        )

        // The footer: page buttons at the bottom, the controls above them and
        // the cover page's title above those.
        let barHeight = spacing.barTop + 44 + spacing.barBottom
        let barFrame = CGRect(x: area.minX, y: area.maxY - barHeight, width: area.width, height: barHeight)
        place(bottomBar, barFrame, snapBounds: snapBounds)
        layoutPageButtons(width: area.width, top: spacing.barTop, snapBounds: snapBounds)
        let controlsHeight = controlsHeight(width: controlsWidth, transportPadding: spacing.transportPadding)
        let controlsFrame = CGRect(
            x: area.minX + inset, y: barFrame.minY - controlsHeight, width: controlsWidth, height: controlsHeight
        )
        layoutControls(in: controlsFrame, transportPadding: spacing.transportPadding, snapBounds: snapBounds)
        let titleFrame = CGRect(
            x: area.minX + inset, y: controlsFrame.minY - spacing.titleGap - titleHeight,
            width: controlsWidth, height: titleHeight
        )
        place(coverTitle, titleFrame, snapBounds: snapBounds)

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
        place(headerTitle, layout.headerMetadata, snapBounds: snapBounds)
        place(panels, contentArea, snapBounds: snapBounds)
        let panelBounds = CGRect(origin: .zero, size: contentArea.size)
        place(
            lyricsPanel,
            panelBounds.inset(by: UIEdgeInsets(top: metadataHeight + 16, left: 0, bottom: 0, right: 0)),
            snapBounds: snapBounds
        )
        place(queuePanel, panelBounds.insetBy(dx: inset, dy: 0), snapBounds: snapBounds)
        queuePanel.currentHeaderHeight = max(NowPlayingMetrics.headerArtworkSide, metadataHeight)
    }

    /// The page buttons in a bar `width` wide: the outer glyphs line up with
    /// the controls' edges; the middle buttons share the space between them.
    private func layoutPageButtons(width: CGFloat, top: CGFloat, snapBounds: Bool) {
        let inset = NowPlayingMetrics.playbackInset
        let buttons = [lyricsButton, routeButton, devicesButton, queueButton] as [UIView]
        let first = Self.footerButtonX(glyphLeading: inset, glyph: lyricsButton.glyphWidth)
        let last = Self.footerButtonX(glyphTrailing: width - inset, glyph: queueButton.glyphWidth)
        let step = max(last - first, 0) / CGFloat(buttons.count - 1)
        for (index, button) in buttons.enumerated() {
            place(button, CGRect(x: first + CGFloat(index) * step, y: top, width: 44, height: 44), snapBounds: snapBounds)
        }
    }

    /// The low layout covers the whole window, so its grabber is centered on
    /// it; only the cover and the column keep clear of the safe area.
    private func layoutLow(snapBounds: Bool) {
        let layout = NowPlayingLowLayout(
            size: bounds.size, top: contentInsets.top, left: contentInsets.left,
            bottom: contentInsets.bottom, right: contentInsets.right
        )
        let column = layout.column
        let inset = NowPlayingMetrics.playbackInset
        layoutGrabber(CGRect(
            x: bounds.midX - 80, y: contentInsets.top, width: 160, height: NowPlayingLowLayout.grabberHeight
        ))
        let top = layoutStatus(in: column, top: column.minY, snapBounds: snapBounds)

        // The bar reaches past the column by the inset its glyphs keep.
        let barFrame = CGRect(
            x: column.minX - inset, y: layout.barTop, width: column.width + inset * 2,
            height: NowPlayingLowLayout.barButtonSide
        )
        place(bottomBar, barFrame, snapBounds: snapBounds)
        layoutPageButtons(width: barFrame.width, top: 0, snapBounds: snapBounds)

        let fitting = CGSize(width: column.width, height: 0)
        let titleHeight = coverTitle.preferredHeight
        let playbackHeight = scrubber.sizeThatFits(fitting).height + transport.sizeThatFits(fitting).height
        let volumeHeight = volume.sizeThatFits(fitting).height
        let places = layout.controls(
            top: top, titleHeight: titleHeight, playbackHeight: playbackHeight, volumeHeight: volumeHeight
        )
        let controlsHeight = playbackHeight + places.transportPadding * 2 + (places.showsVolume ? volumeHeight : 0)
        layoutControls(
            in: CGRect(x: column.minX, y: places.top, width: column.width, height: controlsHeight),
            transportPadding: places.transportPadding, showsVolume: places.showsVolume, snapBounds: snapBounds
        )

        // Over lyrics and the queue the title row rests where the queue's
        // own row does, 8 points into the list.
        let titleFrame = CGRect(
            x: column.minX, y: shownPanel == nil ? places.titleTop : top + 8, width: column.width, height: titleHeight
        )
        place(coverTitle, titleFrame, snapBounds: snapBounds)
        place(headerTitle, CGRect(origin: titleFrame.origin, size: titleFrame.size), snapBounds: snapBounds)
        metadataHeight = titleHeight
        coverRect = layout.cover
        coverSwipeArea.frame = layout.cover
        headerArtworkButton.frame = .zero

        let bottom = isFooterHidden ? bounds.maxY : layout.barTop
        let panelFrame = CGRect(
            x: barFrame.minX, y: top, width: barFrame.width, height: max(bottom - top, 0)
        )
        place(panels, panelFrame, snapBounds: snapBounds)
        // The lyrics' own padding puts their text under the title.
        let lyricsWidth = column.width + 40
        let padding = LyricsMetrics.horizontalPadding(width: Double(lyricsWidth), base: lyricsPanel.baseSize)
        let lyricsTop = 8 + titleHeight + 4
        place(
            lyricsPanel,
            CGRect(
                x: inset - CGFloat(padding), y: lyricsTop,
                width: column.width + CGFloat(padding) * 2, height: max(panelFrame.height - lyricsTop, 0)
            ),
            snapBounds: snapBounds
        )
        place(
            queuePanel, CGRect(x: inset, y: 0, width: column.width, height: panelFrame.height), snapBounds: snapBounds
        )
        queuePanel.currentHeaderHeight = titleHeight
    }

    private func layoutWide(in content: CGRect, snapBounds: Bool) {
        let grabberHeight = NowPlayingMetrics.grabberHeight
        let footerHeight = NowPlayingMetrics.wideFooterHeight
        layoutGrabber(CGRect(x: content.minX, y: content.minY, width: content.width, height: grabberHeight))
        let playback = CGRect(
            x: content.minX + columns.centeredPlaybackLeading, y: content.minY + grabberHeight,
            width: columns.playbackWidth, height: max(content.height - grabberHeight - footerHeight, 0)
        )
        let inset = NowPlayingMetrics.playbackInset
        let top = layoutStatus(in: playback, top: playback.minY, snapBounds: snapBounds)
        let innerWidth = max(playback.width - inset * 2, 0)
        let controlsHeight = controlsHeight(width: innerWidth, transportPadding: NowPlayingMetrics.transportPadding)
        let controlsFrame = CGRect(
            x: playback.minX + inset, y: playback.maxY - controlsHeight, width: innerWidth, height: controlsHeight
        )
        layoutControls(in: controlsFrame, transportPadding: NowPlayingMetrics.transportPadding, snapBounds: snapBounds)
        let titleHeight = coverTitle.preferredHeight
        let titleFrame = CGRect(
            x: playback.minX + inset, y: controlsFrame.minY - 8 - 6 - titleHeight, width: innerWidth, height: titleHeight
        )
        place(coverTitle, titleFrame, snapBounds: snapBounds)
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
        place(panels, panelFrame, snapBounds: snapBounds)
        let panelBounds = CGRect(origin: .zero, size: panelFrame.size)
        place(lyricsPanel, panelBounds, snapBounds: snapBounds)
        place(queuePanel, panelBounds.insetBy(dx: NowPlayingMetrics.widePanelInset, dy: 0), snapBounds: snapBounds)

        // Both groups sit the same distance in from the window's sides: the
        // first glyph on the left lines up with the split playback column's
        // title and controls, the last glyph on the right mirrors it.
        let barFrame = CGRect(
            x: content.minX, y: content.maxY - footerHeight, width: content.width, height: footerHeight
        )
        place(bottomBar, barFrame, snapBounds: snapBounds)
        let edge = columns.outerMargin + inset
        let y = (footerHeight - 44) / 2
        let leading = Self.footerButtonX(glyphLeading: edge, glyph: Self.routeGlyphWidth)
        let trailing = Self.footerButtonX(glyphTrailing: content.width - edge, glyph: queueButton.glyphWidth)
        place(routeButton, CGRect(x: leading, y: y, width: 44, height: 44), snapBounds: snapBounds)
        place(devicesButton, CGRect(x: leading + 52, y: y, width: 44, height: 44), snapBounds: snapBounds)
        place(queueButton, CGRect(x: trailing, y: y, width: 44, height: 44), snapBounds: snapBounds)
        place(lyricsButton, CGRect(x: trailing - 52, y: y, width: 44, height: 44), snapBounds: snapBounds)
        headerArtworkButton.frame = .zero
        place(headerTitle, .zero, snapBounds: snapBounds)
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
        if usesLowLayout {
            return NowPlayingArtworkTarget(
                frame: PlayerArtworkGeometry.paused(coverRect, isPaused: isPaused),
                shadow: NowPlayingMetrics.coverShadow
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
            // Keep headroom above the resting header cover so its top shadow
            // is never sliced off, tightening back to the viewport top once scrolled.
            let scrollUp = max(viewport.minY + 8 - frame.minY, 0)
            let topHeadroom = max(16 - scrollUp * 2, 0)
            return NowPlayingArtworkTarget(
                frame: frame, shadow: NowPlayingMetrics.headerShadow,
                clip: CGRect(
                    x: bounds.minX, y: viewport.minY - topHeadroom,
                    width: bounds.width, height: viewport.height + topHeadroom
                ),
                isOffscreen: queuePanel.currentRowFrame != nil && !queuePanel.isCurrentRowVisible
            )
        }
    }

    /// The progress and volume sliders' touch areas, which the dismiss pan
    /// leaves alone while the footer shows.
    func sliderFrames() -> [CGRect] {
        guard !isFooterHidden, !areControlsReplaced else { return [] }
        var frames = volume.isHidden ? [] : [volume.convert(volume.bounds, to: self)]
        let scrubberFrame = scrubber.touchFrame
        if !scrubberFrame.isEmpty { frames.append(scrubber.convert(scrubberFrame, to: self)) }
        return frames
    }

    /// The top of the open player's progress bar and transport, which
    /// toasts stay above; nil while lyrics hide them.
    func toastLimit() -> CGFloat? {
        guard !isFooterHidden else { return nil }
        if areControlsReplaced { return convert(bottomBar.bounds, from: bottomBar).minY }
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

    /// The compact row at the title row's own size, as the low layout's
    /// queue shows it.
    var isFullSize = false {
        didSet { if isFullSize != oldValue { setNeedsLayout() } }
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
        textClip.clipsToBounds = !isCompact
        addSubview(textClip)
        if !isCompact {
            previousPage.accessibilityElementsHidden = true
            nextPage.accessibilityElementsHidden = true
            textClip.addSubview(previousPage)
        }
        textClip.addSubview(texts)
        if !isCompact { textClip.addSubview(nextPage) }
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

    func setPagePresentation(offset: CGFloat, opacity: CGFloat) {
        transform = offset == 0 ? .identity : CGAffineTransform(translationX: 0, y: offset)
        alpha = opacity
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
        let scale = isCompact && !isFullSize ? PlayerRevealTiming.compactTitleScale : 1
        texts.transform = .identity
        texts.bounds = CGRect(x: 0, y: 0, width: textWidth, height: textHeight)
        let leadingOverflow = isCompact ? 0 : NowPlayingMetrics.playbackInset
        let clipWidth = textWidth + leadingOverflow
        textClip.bounds = CGRect(x: 0, y: 0, width: clipWidth, height: bounds.height)
        textClip.center = CGPoint(x: clipWidth / 2 - leadingOverflow, y: bounds.midY)
        if isCompact {
            texts.center = CGPoint(x: 0, y: textClip.bounds.midY)
        } else {
            swipeTextWidth = textWidth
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

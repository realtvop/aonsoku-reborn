import AonsokuKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The player above the shell: one persistent container that owns the
/// collapsed player (the mini player in the tab bar's accessory, or the
/// iPad's floating bar), Now Playing, their shared background, the one
/// Liquid Glass surface and the one cover. `Router.isNowPlayingPresented`
/// decides whether the player is open; this controller animates the surface
/// between the dock (`NowPlayingState.dock`) and the whole viewport.
///
/// Opening and closing move one masked surface, its background and pages and
/// the cover together along the presentation spring. Each frame mixes the
/// geometry captured when the transition began with the live target, so a
/// late measurement (the accessory minimizing, the queue settling, a pan
/// released mid-way) retargets the motion instead of restarting it; that is
/// why the clock is a display link and not a property animator. A newer
/// transition replaces the older one and its completion.
final class NowPlayingContainerController: UIViewController, UIGestureRecognizerDelegate,
    UIContextMenuInteractionDelegate {
    private let context: AppContext
    private let state: NowPlayingState
    private var router: Router { context.router }

    private let fill: NowPlayingFillSource
    private let stage = UIView()
    private let glass: UIVisualEffectView
    private var glassIsInteractive = true
    private let mini: MiniPlayerView
    private let bar: PadPlayerBarView
    private let surface = UIView()
    private let surfaceMask = UIView()
    private let fadeGroup = UIView()
    private let background: NowPlayingBackgroundView
    private let content: NowPlayingContentView
    private let artworkClip = UIView()
    private let artwork: PlayerArtworkView
    private let cornerProbe = PlayerCornerProbe()
    private var dismissPan: UIPanGestureRecognizer!
    private var press: PlayerPressRecognizer!
    private var sceneObserver: NSObjectProtocol?
    private var hover: UIHoverGestureRecognizer!
    private var frameLink: PlayerFrameLink!

    private var isPresented = false
    private var isExpanded = false
    private var dragOffset: CGFloat = 0
    private var growth: CGFloat = 0
    private var displayed: Geometry?
    private var lastDock: PlayerDockLayout?
    private var windowGeometry: (size: CGSize, insets: UIEdgeInsets)?
    private var isRotating = false
    private var isApplyingRotationLayout = false
    private var didPlaceRotationArtwork = false
    private var rotationArtworkFrom: ArtworkGeometry?

    /// Opening, closing, or a cancelled pan returning.
    private var transition: Transition?
    private let transitionClock = PlayerTransitionClock()
    /// The cover moving between places in the open player.
    private var artworkFrom: (artwork: ArtworkGeometry, clip: CGRect)?
    private let artworkClock = PlayerTransitionClock()
    /// The iPad bar moving to a new place.
    private var dockFrom: CGRect?
    private let dockClock = PlayerTransitionClock()

    private struct Transition {
        let from: Geometry
        /// A queue cover already out of view stays hidden until it docks.
        let hidesArtwork: Bool
        /// The dock captured when the transition began.
        let dock: PlayerDockLayout
    }

    init(context: AppContext, state: NowPlayingState) {
        self.context = context
        self.state = state
        fill = NowPlayingFillSource(context: context)
        glass = PlayerGlass.make(interactive: true)
        mini = MiniPlayerView(context: context)
        bar = PadPlayerBarView(context: context)
        background = NowPlayingBackgroundView(fill: fill)
        content = NowPlayingContentView(context: context, state: state, fill: fill)
        artwork = PlayerArtworkView(loader: ArtworkLoader(artwork: context.artwork))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
    }

    override func loadView() {
        let view = PassThroughView()
        view.owner = self
        self.view = view
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        cornerProbe.onChange = { [weak self] in self?.applyGeometry() }
        view.addSubview(cornerProbe)
        view.addSubview(stage)

        stage.addSubview(glass)
        glass.contentView.addSubview(mini)
        glass.contentView.addSubview(bar)
        mini.onOpen = { [weak self] in self?.open(nil) }
        bar.onOpen = { [weak self] in self?.open(nil) }
        bar.onOpenPanel = { [weak self] panel in self?.open(panel) }

        surfaceMask.backgroundColor = .black
        surfaceMask.layer.cornerCurve = .continuous
        surface.mask = surfaceMask
        surface.overrideUserInterfaceStyle = .dark
        surface.isUserInteractionEnabled = false
        stage.addSubview(surface)
        surface.addSubview(fadeGroup)
        fadeGroup.addSubview(background)
        fadeGroup.addSubview(content)
        artworkClip.clipsToBounds = true
        artworkClip.isUserInteractionEnabled = false
        surface.addSubview(artworkClip)
        artworkClip.addSubview(artwork)

        content.onDismiss = { [weak self] in self?.router.isNowPlayingPresented = false }
        content.onArtworkChange = { [weak self] spring in self?.artworkMoved(spring) }

        frameLink = PlayerFrameLink(view: view) { [weak self] in self?.tick() }

        dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        dismissPan.maximumNumberOfTouches = 1
        dismissPan.delegate = self
        dismissPan.isEnabled = false
        surface.addGestureRecognizer(dismissPan)

        press = PlayerPressRecognizer()
        press.accepts = { [weak self] _ in self?.acceptsPress ?? false }
        press.began = { [weak self] in self?.pressBegan() }
        press.moved = { [weak self] translation in self?.pressMoved(translation) }
        press.ended = { [weak self] translation, velocity in self?.pressEnded(translation, velocity) }
        press.cancelled = { [weak self] in self?.pressReleased() }
        glass.addGestureRecognizer(press)
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let scene = note.object as? UIScene, scene === self.view.window?.windowScene else { return }
                self.sceneWillDeactivate()
            }
        }

        if AppDevice.isPad {
            hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))
            hover.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
            ]
            hover.cancelsTouchesInView = false
            glass.addGestureRecognizer(hover)
        }
        glass.addInteraction(UIContextMenuInteraction(delegate: self))

        observe { [weak self] in self?.followDock() }
        observe { [weak self] in self?.followPresentation() }
        observe { [weak self] in self?.followPlayer() }
        observe { [weak self] in self?.followLandscapePanel() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        noteWindowGeometry()
        let viewport = viewport
        cornerProbe.frame = view.bounds
        stage.bounds = view.bounds
        stage.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        surface.frame = view.bounds
        fadeGroup.frame = view.bounds
        background.frame = viewport.rect
        content.bounds = CGRect(origin: .zero, size: viewport.rect.size)
        content.center = CGPoint(x: viewport.rect.midX, y: viewport.rect.midY)
        content.contentInsets = viewport.insets
        content.layoutIfNeeded()
        applyGeometry()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        artworkFrom = nil
        artworkClock.cancel()
        guard isExpanded, transition == nil else {
            isRotating = true
            coordinator.animate(alongsideTransition: { _ in
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            }, completion: { _ in
                self.isRotating = false
                self.noteWindowGeometry()
                self.applyGeometry()
            })
            return
        }
        isRotating = true
        didPlaceRotationArtwork = false
        let wasArtworkHidden = artworkClip.isHidden
        rotationArtworkFrom = displayed?.artwork
        content.beginRotationTransition(to: size)
        coordinator.animate(alongsideTransition: { _ in
            self.isApplyingRotationLayout = true
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
            self.isApplyingRotationLayout = false
            let revealsArtwork = wasArtworkHidden && !self.artworkClip.isHidden
            if revealsArtwork, coordinator.isAnimated, !UIAccessibility.isReduceMotionEnabled {
                UIView.performWithoutAnimation { self.artworkClip.alpha = 0 }
                UIView.animateKeyframes(
                    withDuration: coordinator.transitionDuration, delay: 0, options: [.calculationModeLinear]
                ) {
                    UIView.addKeyframe(withRelativeStartTime: 0.22, relativeDuration: 0.30) {
                        self.artworkClip.alpha = 1
                    }
                }
            } else {
                self.artworkClip.alpha = 1
            }
            self.content.animateRotationTransition(with: coordinator)
        }, completion: { _ in
            self.isRotating = false
            self.isApplyingRotationLayout = false
            self.didPlaceRotationArtwork = false
            self.rotationArtworkFrom = nil
            self.artworkClip.alpha = 1
            UIView.performWithoutAnimation { self.artwork.transform = .identity }
            self.content.finishRotationTransition()
            self.noteWindowGeometry()
            self.applyGeometry()
        })
    }

    // MARK: Viewport

    /// The viewport the player covers. On iPad, UIKit can briefly report a
    /// portrait-sized container while the window is landscape during scene
    /// restoration; the window's last active bounds and safe area win then.
    private var viewport: (rect: CGRect, insets: UIEdgeInsets) {
        let bounds = view.bounds
        if AppDevice.isPad, !isRotating, let window = windowGeometry,
           bounds.isEmpty || (bounds.width > bounds.height) != (window.size.width > window.size.height) {
            return (CGRect(origin: .zero, size: window.size), window.insets)
        }
        return (bounds, view.safeAreaInsets)
    }

    private func noteWindowGeometry() {
        guard !isRotating, AppDevice.isPad, let window = view.window, let scene = window.windowScene,
              !window.bounds.isEmpty,
              windowGeometry == nil || scene.activationState == .foregroundActive else { return }
        windowGeometry = (window.bounds.size, window.safeAreaInsets)
    }

    // MARK: Stores

    private func followDock() {
        guard let dock = state.dock else { return }
        let previous = lastDock
        lastDock = dock
        if let previous, previous.style == .bar, dock.style == .bar, !UIAccessibility.isReduceMotionEnabled,
           previous.isCovered != dock.isCovered
            || abs(previous.frame.midX - dock.frame.midX) > 1
            || abs(previous.frame.width - dock.frame.width) > 1 {
            dockFrom = displayedDockFrame(previous)
            dockClock.begin(spring: PlayerSpring(duration: 0.35), reduceMotion: false) {}
            frameLink.isEnabled = true
        }
        updateDockStyle(dock.style)
        updateCompactInteraction()
        applyGeometry()
    }

    private func followPresentation() {
        let presented = router.isNowPlayingPresented
        let sheet = router.sheet
        dismissPan.isEnabled = presented && sheet == nil
        guard presented != isPresented else { return }
        isPresented = presented
        if presented {
            let size = viewport.rect.size
            state.willOpen(isLandscape: size.width > size.height, isRadio: peek { context.player.isRadio })
            // The page the player opens on is in place before it moves.
            content.showSelectedPanel()
        }
        content.isPresented = presented
        surface.isUserInteractionEnabled = presented
        content.accessibilityElementsHidden = !presented
        updateCompactInteraction()
        setNeedsStatusBarAppearanceUpdate()
        setExpanded(presented)
    }

    private func followPlayer() {
        artwork.cover.content = .current(context: context)
        _ = context.player.hasMedia
        updateCompactInteraction()
    }

    /// The page an open landscape player shows is kept for the first
    /// opening after launch.
    private func followLandscapePanel() {
        _ = state.panel
        let expanded = state.isExpanded
        let size = viewport.rect.size
        state.noteLandscapePanel(isLandscape: size.width > size.height && expanded, isRadio: peek { context.player.isRadio })
    }

    private func open(_ panel: NowPlayingPanel?) {
        guard peek({ context.player.hasMedia }), !peek({ router.isNowPlayingPresented }) else { return }
        if let panel { state.select(panel) }
        router.presentNowPlaying()
    }

    private var isDockCovered: Bool { lastDock?.isCovered == true }

    /// The collapsed player's controls, menu and marquee work while it shows.
    private func updateCompactInteraction() {
        let compact = !isPresented && !isDockCovered
        glass.isUserInteractionEnabled = compact
        glass.accessibilityElementsHidden = !compact
        mini.pager.isMarqueeVisible = compact
        bar.pager.isMarqueeVisible = compact
        stage.alpha = isPresented || lastDock != nil ? 1 : 0
        if !allowsHover { artwork.setHovered(false) }
    }

    private func updateDockStyle(_ style: PlayerDockStyle) {
        mini.isHidden = style != .mini
        bar.isHidden = style != .bar
        // The mini player's glass reacts to touches; the bar's stays still
        // under its own buttons.
        let interactive = style == .mini
        guard interactive != glassIsInteractive else { return }
        glassIsInteractive = interactive
        if #available(iOS 26, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            glass.effect = effect
        }
    }

    // MARK: Transitions

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        if expanded, state.panel == .queue { state.prepareQueueForPresentation?() }
        content.layoutIfNeeded()
        let from = displayed ?? geometry(expanded: isExpanded, dock: currentDock())
        let target = content.artworkTarget()
        let hidesArtwork = !expanded && state.artworkSlot == .queue
            && (target.isOffscreen || target.clip.map { !target.frame.intersects($0) } == true)
        transition = Transition(from: from, hidesArtwork: hidesArtwork, dock: currentDock())
        isExpanded = expanded
        state.isExpanded = expanded
        content.isExpanded = expanded
        dragOffset = 0
        artworkFrom = nil
        artworkClock.cancel()
        // A press that opened the player never leaves the bar grown.
        setGrowth(0, spring: PlayerMotion.presentation)
        transitionClock.begin(
            spring: PlayerMotion.presentation, reduceMotion: UIAccessibility.isReduceMotionEnabled
        ) { [weak self] in self?.updateLandscapeAccess() }
        frameLink.isEnabled = true
        applyGeometry()
    }

    /// A pan let go short of dismissing: the open player returns.
    private func restoreExpanded() {
        guard isExpanded, let displayed else { return }
        transition = Transition(from: displayed, hidesArtwork: false, dock: currentDock())
        dragOffset = 0
        transitionClock.begin(
            spring: PlayerMotion.presentation, reduceMotion: UIAccessibility.isReduceMotionEnabled
        ) { [weak self] in self?.updateLandscapeAccess() }
        frameLink.isEnabled = true
        applyGeometry()
    }

    /// An iPhone may turn once the open player has settled over the shell,
    /// and turns back once the player has docked again. The clock calls this
    /// in the middle of a frame, so the window hears about it after it.
    private func updateLandscapeAccess() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.transitionClock.isRunning else { return }
            (self.view.window?.windowScene?.delegate as? SceneDelegate)?.allowsLandscape = self.isExpanded
        }
    }

    private func artworkMoved(_ spring: PlayerSpring?) {
        if let spring, isExpanded, transition == nil, let displayed {
            artworkFrom = (displayed.artwork, displayed.artworkClip)
            artworkClock.begin(spring: spring, reduceMotion: UIAccessibility.isReduceMotionEnabled) {}
            frameLink.isEnabled = true
            return
        }
        applyGeometry()
    }

    private func tick() {
        applyGeometry()
        if !transitionClock.isRunning, !artworkClock.isRunning, !dockClock.isRunning {
            frameLink.isEnabled = false
        }
    }

    // MARK: Geometry

    private struct ArtworkGeometry: Equatable {
        var frame: CGRect
        var radius: CGFloat
        var shadow: CGFloat
        /// The wide playback column's slide, already in `frame`.
        var slide: CGFloat = 0

        static func mix(_ from: Self, _ to: Self, _ progress: CGFloat) -> Self {
            Self(
                frame: playerMix(from.frame, to.frame, progress),
                radius: playerMix(from.radius, to.radius, progress),
                shadow: playerMix(from.shadow, to.shadow, progress),
                slide: playerMix(from.slide, to.slide, progress)
            )
        }

        /// The cover's own move inside the open player (paused shrink, a new
        /// page's place), mixed relative to the playback column and then
        /// carried by its current slide, so the cover never trails it.
        static func follow(_ from: Self, _ to: Self, _ progress: CGFloat) -> Self {
            var mixed = mix(from.unslid, to.unslid, progress)
            mixed.frame = mixed.frame.offsetBy(dx: to.slide, dy: 0)
            mixed.slide = to.slide
            return mixed
        }

        private var unslid: Self {
            Self(frame: frame.offsetBy(dx: -slide, dy: 0), radius: radius, shadow: shadow)
        }
    }

    private struct Geometry: Equatable {
        var surface: CGRect
        var radius: CGFloat
        var contentOffset: CGPoint
        /// 1 open and still, 0 docked; the background and pages fade over
        /// its last 30%.
        var fade: CGFloat
        /// 0 shows the collapsed controls, 1 hides them.
        var compactHidden: CGFloat
        var artwork: ArtworkGeometry
        var artworkClip: CGRect
        var pill: CGRect
        var dock: PlayerDockLayout

        static func mix(_ from: Self, _ to: Self, _ progress: CGFloat) -> Self {
            Self(
                surface: playerMix(from.surface, to.surface, progress),
                radius: playerMix(from.radius, to.radius, progress),
                contentOffset: CGPoint(
                    x: playerMix(from.contentOffset.x, to.contentOffset.x, progress),
                    y: playerMix(from.contentOffset.y, to.contentOffset.y, progress)
                ),
                fade: playerMix(from.fade, to.fade, progress),
                compactHidden: playerMix(from.compactHidden, to.compactHidden, progress),
                artwork: .mix(from.artwork, to.artwork, progress),
                artworkClip: playerMix(from.artworkClip, to.artworkClip, progress),
                pill: playerMix(from.pill, to.pill, progress),
                dock: to.dock
            )
        }
    }

    /// The dock in this view's coordinates; a covered iPad bar drops below
    /// the window, and a moving bar springs along.
    private func currentDock() -> PlayerDockLayout {
        let full = viewport.rect
        guard var dock = lastDock else {
            return PlayerDockLayout(
                frame: CGRect(x: 20, y: full.height - 100, width: max(full.width - 40, 0), height: 36),
                compactProgress: 0, style: .mini
            )
        }
        dock.frame = displayedDockFrame(dock)
        if dockClock.isRunning, let dockFrom {
            dock.frame = playerMix(dockFrom, dock.frame, dockClock.progress())
        }
        return dock
    }

    private func displayedDockFrame(_ dock: PlayerDockLayout) -> CGRect {
        var frame = view.convert(dock.frame, from: nil)
        if dock.isCovered {
            frame.origin.y = max(frame.minY, viewport.rect.maxY + 16)
        }
        return frame
    }

    private func pill(for dock: PlayerDockLayout) -> CGRect {
        dock.style == .bar ? dock.frame : dock.frame.insetBy(dx: 0, dy: -6)
    }

    private func expandedRadius(offset: CGFloat) -> CGFloat {
        if cornerProbe.radius > 0 { return cornerProbe.radius }
        return 32 * min(max(offset / 96, 0), 1)
    }

    private func compactArtwork(_ dock: PlayerDockLayout) -> ArtworkGeometry {
        let rect = dock.style == .bar
            ? PlayerBarLayout.artworkFrame(in: dock.frame)
            : MiniPlayerView.artworkFrame(in: dock.frame, compactProgress: dock.compactProgress)
        return ArtworkGeometry(frame: rect, radius: PlayerArtworkGeometry.cornerRadius(side: rect.width), shadow: 0)
    }

    private func geometry(expanded: Bool, dock: PlayerDockLayout) -> Geometry {
        let full = viewport.rect
        let pill = pill(for: dock)
        guard expanded else {
            return Geometry(
                surface: pill, radius: pill.height / 2,
                contentOffset: CGPoint(x: pill.midX - full.midX, y: pill.minY - full.minY),
                fade: 0, compactHidden: 0, artwork: compactArtwork(dock), artworkClip: full,
                pill: pill, dock: dock
            )
        }
        let surface = full.offsetBy(dx: 0, dy: dragOffset)
        let target = content.artworkTarget()
        let origin = CGPoint(x: full.minX, y: full.minY + dragOffset)
        let frame = target.frame.offsetBy(dx: origin.x, dy: origin.y)
        let clip = target.clip.map { $0.offsetBy(dx: origin.x, dy: origin.y) } ?? full
        return Geometry(
            surface: surface, radius: expandedRadius(offset: dragOffset),
            contentOffset: CGPoint(x: 0, y: dragOffset),
            fade: 1 - min(dragOffset / max(full.height, 1), 1), compactHidden: 1,
            artwork: ArtworkGeometry(
                frame: frame, radius: PlayerArtworkGeometry.cornerRadius(side: frame.width), shadow: target.shadow,
                slide: target.slide
            ),
            artworkClip: clip, pill: pill, dock: dock
        )
    }

    /// Lays everything out for this frame: the surface and its mask, the
    /// glass and collapsed controls, the pages' offset and fade, the cover
    /// and its clip.
    private func applyGeometry() {
        guard isViewLoaded else { return }
        if isRotating, !isApplyingRotationLayout, transition == nil, dragOffset == 0 {
            return
        }
        let full = viewport.rect
        var geometry: Geometry
        var artworkVisible = true
        var artworkProgress: CGFloat?
        if let transition {
            let progress = transitionClock.progress()
            if transitionClock.isRunning {
                geometry = .mix(transition.from, self.geometry(expanded: isExpanded, dock: transition.dock), progress)
                artworkVisible = !transition.hidesArtwork
            } else {
                self.transition = nil
                geometry = self.geometry(expanded: isExpanded, dock: currentDock())
            }
        } else {
            geometry = self.geometry(expanded: isExpanded, dock: currentDock())
        }
        if transition == nil, isExpanded {
            if let artworkFrom, artworkClock.isRunning {
                let progress = artworkClock.progress()
                geometry.artwork = .follow(artworkFrom.artwork, geometry.artwork, progress)
                geometry.artworkClip = playerMix(artworkFrom.clip, geometry.artworkClip, progress)
                artworkProgress = progress
            } else {
                artworkFrom = nil
            }
            artworkVisible = !(state.artworkSlot == .queue && content.artworkTarget().isOffscreen)
        }
        displayed = geometry

        let animatesWithUIKit = isApplyingRotationLayout && UIView.inheritedAnimationDuration > 0
            && transition == nil && dragOffset == 0
        if !animatesWithUIKit {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        let needsSurfaceMask = !isExpanded || transition != nil || dragOffset > 0
        if needsSurfaceMask {
            if surface.mask !== surfaceMask { surface.mask = surfaceMask }
        } else if surface.mask != nil {
            surface.mask = nil
        }
        // A surface that reaches the top of the viewport has square corners.
        let radius = geometry.surface.minY <= full.minY + 0.5 ? 0 : geometry.radius
        if needsSurfaceMask {
            surfaceMask.frame = geometry.surface
            surfaceMask.layer.cornerRadius = max(radius, 0)
        }

        glass.frame = geometry.surface
        PlayerGlass.setCornerRadius(radius, of: glass)
        layoutCompactControls(geometry)

        content.transform = CGAffineTransform(translationX: geometry.contentOffset.x, y: geometry.contentOffset.y)
        fadeGroup.alpha = min(max(geometry.fade / 0.3, 0), 1)
        content.updatePageTransition(
            artwork: geometry.artwork.frame.offsetBy(
                dx: -full.minX - geometry.contentOffset.x, dy: -full.minY - geometry.contentOffset.y
            ),
            progress: artworkProgress
        )

        if animatesWithUIKit, let from = rotationArtworkFrom, !UIAccessibility.isReduceMotionEnabled {
            let to = geometry.artwork
            let fromSide = max(from.frame.width, 1)
            let toSide = max(to.frame.width, 1)
            let maxSide = max(fromSide, toSide)
            let startScale = fromSide / maxSide
            let endScale = toSide / maxSide
            UIView.performWithoutAnimation {
                self.artworkClip.frame = full
                self.artwork.transform = .identity
                self.artwork.place(
                    CGRect(x: from.frame.midX - maxSide / 2, y: from.frame.midY - maxSide / 2, width: maxSide, height: maxSide),
                    cornerRadius: from.radius * (maxSide / fromSide),
                    shadowRadius: from.shadow * (maxSide / fromSide)
                )
                self.artwork.layoutIfNeeded()
                self.artwork.transform = startScale == 1 ? .identity : CGAffineTransform(scaleX: startScale, y: startScale)
            }
            artwork.transform = endScale == 1 ? .identity : CGAffineTransform(scaleX: endScale, y: endScale)
            artwork.place(
                CGRect(x: to.frame.midX - maxSide / 2, y: to.frame.midY - maxSide / 2, width: maxSide, height: maxSide),
                cornerRadius: to.radius * (maxSide / toSide),
                shadowRadius: to.shadow * (maxSide / toSide)
            )
            rotationArtworkFrom = nil
            didPlaceRotationArtwork = true
        } else if isApplyingRotationLayout, didPlaceRotationArtwork {
            // Artwork is already animating on its uniform scale transform for this rotation.
        } else {
            artworkClip.frame = geometry.artworkClip
            artwork.place(
                geometry.artwork.frame.offsetBy(dx: -geometry.artworkClip.minX, dy: -geometry.artworkClip.minY),
                cornerRadius: geometry.artwork.radius, shadowRadius: geometry.artwork.shadow
            )
        }
        artworkClip.isHidden = !artworkVisible || stage.alpha == 0
        if !animatesWithUIKit {
            CATransaction.commit()
        }
        applyGrowth(pill: geometry.pill)
        updateToastPlacement()
    }

    /// Toasts rest above the collapsed player, or above the open player's
    /// controls, at their settled places.
    private func updateToastPlacement() {
        guard let scene = view.window?.windowScene else { return }
        let viewport = viewport
        let limit: CGFloat?
        if isPresented {
            let bottom = content.toastLimit() ?? (viewport.rect.height - viewport.insets.bottom)
            limit = view.convert(CGPoint(x: 0, y: viewport.rect.minY + bottom), to: nil).y
        } else if lastDock != nil, !isDockCovered {
            limit = view.convert(CGPoint(x: 0, y: pill(for: currentDock()).minY), to: nil).y
        } else {
            limit = nil
        }
        scene.toastPlacement.limit = limit
    }

    private func layoutCompactControls(_ geometry: Geometry) {
        let dock = geometry.dock
        let hidden = geometry.compactHidden
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let size = dock.frame.size
        let top: CGFloat = dock.style == .mini ? 6 : 0
        let frame = CGRect(x: (geometry.surface.width - size.width) / 2, y: top, width: size.width, height: size.height)
        let controls: UIView = dock.style == .mini ? mini : bar
        mini.compactProgress = dock.compactProgress
        controls.transform = .identity
        controls.frame = frame
        let scale = reduceMotion ? 1 : 1 - 0.06 * hidden
        controls.transform = CGAffineTransform(translationX: 0, y: reduceMotion ? 0 : 8 * hidden)
            .scaledBy(x: scale, y: scale)
        controls.alpha = 1 - hidden
    }

    // MARK: Press

    private var acceptsPress: Bool {
        guard !isPresented, !isExpanded, transition == nil, lastDock != nil, !isDockCovered,
              peek({ router.sheet }) == nil,
              view.window?.rootViewController?.presentedViewController == nil else { return false }
        return true
    }

    private var pressStart: CFTimeInterval?
    private var pressOpened = false
    private var pressOpenTime: CFTimeInterval?
    private var pressRelease: DispatchWorkItem?

    private static let pressGrowth: CGFloat = 10
    private static let pressOpenDistance: CGFloat = 40
    private static let pressMinimumHold: Double = 0.18
    /// A player a press opened this recently closes again if the window
    /// stops being active: the press was the system's swipe.
    private static let pressResignWindow: Double = 0.6
    private static let pressSpring = PlayerSpring(duration: 0.18, bounce: 0.2)
    private static let releaseSpring = PlayerSpring(duration: 0.3, bounce: 0.35)

    private func pressBegan() {
        pressRelease?.cancel()
        pressStart = CACurrentMediaTime()
        pressOpened = false
        setGrowth(Self.pressGrowth, spring: Self.pressSpring)
    }

    private func pressMoved(_ translation: CGSize) {
        // A pull from the bottom edge may be the system's home or Control
        // Center swipe: it opens only when the finger lets go.
        guard pressStart != nil, !pressOpened, !press.beganInSystemGestureZone,
              Self.pull(translation) >= Self.pressOpenDistance else { return }
        pressOpened = true
        openFromPress()
        pressReleased()
    }

    private func pressEnded(_ translation: CGSize, _ velocity: CGSize) {
        if pressStart != nil, !pressOpened, Self.flicks(translation: translation, velocity: velocity) {
            openFromPress()
        }
        pressReleased()
    }

    private func openFromPress() {
        guard view.window?.windowScene?.activationState == .foregroundActive else { return }
        pressOpenTime = CACurrentMediaTime()
        open(nil)
    }

    /// The system took the touch (home, app switcher, Control Center): the
    /// press stops, and a player it has just opened closes.
    private func sceneWillDeactivate() {
        press.cancelTracking()
        defer { pressOpenTime = nil }
        guard let opened = pressOpenTime, CACurrentMediaTime() - opened < Self.pressResignWindow,
              peek({ router.isNowPlayingPresented }) else { return }
        router.isNowPlayingPresented = false
    }

    /// A quick tap keeps its growth for 180ms, so the press still shows.
    private func pressReleased() {
        guard let start = pressStart else { return }
        pressStart = nil
        let remaining = Self.pressMinimumHold - (CACurrentMediaTime() - start)
        guard remaining > 0 else {
            setGrowth(0, spring: Self.releaseSpring)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            // A newer press owns the growth now.
            guard let self, self.pressStart == nil else { return }
            self.setGrowth(0, spring: Self.releaseSpring)
        }
        pressRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private static func pull(_ translation: CGSize) -> CGFloat {
        abs(translation.height) > abs(translation.width) ? max(-translation.height, 0) : 0
    }

    /// An upward flick, projected the way a drag's end is predicted.
    private static func flicks(translation: CGSize, velocity: CGSize) -> Bool {
        let up = -translation.height
        guard up > 12, abs(translation.height) > abs(translation.width) else { return false }
        return up - velocity.height * 0.2 > 120
    }

    private func setGrowth(_ growth: CGFloat, spring: PlayerSpring) {
        let growth = UIAccessibility.isReduceMotionEnabled ? 0 : growth
        guard growth != self.growth else { return }
        self.growth = growth
        let pill = displayed?.pill ?? .zero
        UIView.animate(spring) { self.applyGrowth(pill: pill) }
    }

    /// The press grows the glass, controls and cover as one, about the pill.
    private func applyGrowth(pill: CGRect) {
        let scale = isExpanded || pill.width <= 0 ? 1 : 1 + growth / pill.width
        guard scale != 1 else {
            if stage.transform != .identity { stage.transform = .identity }
            return
        }
        let center = CGPoint(x: stage.bounds.midX, y: stage.bounds.midY)
        let anchor = CGPoint(x: pill.midX, y: pill.midY)
        let transform = CGAffineTransform(translationX: anchor.x - center.x, y: anchor.y - center.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: center.x - anchor.x, y: center.y - anchor.y)
        if stage.transform != transform { stage.transform = transform }
    }

    // MARK: Hover

    private var allowsHover: Bool {
        AppDevice.isPad && lastDock?.style == .bar && !isDockCovered && !isPresented && !isExpanded
            && transition == nil && peek { context.player.hasMedia }
    }

    @objc private func hoverChanged(_ gesture: UIHoverGestureRecognizer) {
        let active = gesture.state == .began || gesture.state == .changed
        guard active, allowsHover, let artworkFrame = displayed?.artwork.frame else {
            artwork.setHovered(false)
            return
        }
        artwork.setHovered(artworkFrame.contains(gesture.location(in: stage)))
    }

    // MARK: Context menu

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let dock = lastDock, !isPresented, !isExpanded, transition == nil, !dock.isCovered else { return nil }
        let context = context
        let items: [UIMenuElement]
        if dock.style == .bar {
            guard peek({ context.player.hasMedia }) else { return nil }
            items = PlayerMenus.nowPlaying(context: context)
        } else {
            guard let song = peek({ context.player.currentSong }) else { return nil }
            items = PlayerMenus.song(song, place: .nowPlaying, context: context)
        }
        press.cancelTracking()
        return UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: { PlayerMenuPreviewController(context: context) },
            actionProvider: { _ in UIMenu(children: items) }
        )
    }

    /// The whole capsule lifts: its glass, controls and cover.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        capsulePreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        capsulePreview()
    }

    private func capsulePreview() -> UITargetedPreview? {
        guard let pill = displayed?.pill, !pill.isEmpty else { return nil }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2)
        parameters.backgroundColor = .clear
        return UITargetedPreview(view: stage, parameters: parameters)
    }

    // MARK: Dismiss pan

    private weak var touchedScroll: UIScrollView?
    private var touchedScrollOffset: CGPoint?
    private var lyricsOwnsFooterRecoveryAtTouch = false
    private var pinnedHeaderAtTouch: CGRect?

    private func startLocation(_ pan: UIPanGestureRecognizer) -> CGPoint {
        let location = pan.location(in: content)
        let translation = pan.translation(in: content)
        return CGPoint(x: location.x - translation.x, y: location.y - translation.y)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gesture === dismissPan else { return true }
        var view = touch.view
        touchedScroll = nil
        while let current = view {
            if let scroll = current as? UIScrollView {
                touchedScroll = scroll
                break
            }
            view = current.superview
        }
        touchedScrollOffset = touchedScroll?.contentOffset
        lyricsOwnsFooterRecoveryAtTouch = touchedScroll.map { content.lyricsOwnsFooterRecovery(in: $0) } ?? false
        pinnedHeaderAtTouch = content.pinnedQueueHeaderDismissFrame()
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === dismissPan, let pan = gesture as? UIPanGestureRecognizer else { return true }
        let start = startLocation(pan)
        if content.sliderFrames().contains(where: { $0.contains(start) }) { return false }
        let velocity = pan.velocity(in: view)
        guard velocity.y > abs(velocity.x) else { return false }
        if lyricsOwnsFooterRecoveryAtTouch { return false }
        if touchedScroll != nil, content.queueOwnsScrolling {
            return pinnedHeaderAtTouch?.contains(start) == true
        }
        if let scroll = touchedScroll, scroll.contentOffset.y > -scroll.adjustedContentInset.top + 1 {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gesture === dismissPan && other.view is UIScrollView
    }

    @objc private func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            // The list or lyrics under the finger stop scrolling and stay put.
            if let scroll = touchedScroll {
                scroll.panGestureRecognizer.isEnabled = false
                scroll.panGestureRecognizer.isEnabled = true
                if let offset = touchedScrollOffset { scroll.setContentOffset(offset, animated: false) }
            }
            transition = nil
            transitionClock.cancel()
            dragOffset = max(pan.translation(in: view).y, 0)
            applyGeometry()
        case .changed:
            dragOffset = max(pan.translation(in: view).y, 0)
            applyGeometry()
        case .ended:
            let distance = dragOffset
            if distance > 100 || (distance > 12 && pan.velocity(in: view).y > 500) {
                // The offset stays until the transition captures it.
                router.isNowPlayingPresented = false
            } else {
                restoreExpanded()
            }
        case .cancelled, .failed:
            restoreExpanded()
        default:
            break
        }
    }

    // MARK: Hit testing

    /// Touches reach the player only where it is: the whole window while
    /// open, the capsule while docked. Elsewhere they pass to the shell.
    fileprivate func accepts(_ point: CGPoint) -> Bool {
        if isPresented { return true }
        guard let pill = displayed?.pill, lastDock != nil, !isDockCovered else { return false }
        let reach = Self.pressGrowth + 6
        return pill.insetBy(dx: -reach, dy: -reach).contains(point)
    }

    private final class PassThroughView: UIView {
        weak var owner: NowPlayingContainerController?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let hit = super.hitTest(point, with: event), let owner, owner.accepts(point) else { return nil }
            return hit
        }
    }
}

/// A stationary probe the size of the viewport: on iOS 26 it resolves the
/// window's corner radius through the public concentric corner API, so the
/// open player's corners match the screen's while it slides. Earlier
/// systems report 0 and the mask grows its own corners instead.
private final class PlayerCornerProbe: UIView {
    private(set) var radius: CGFloat = 0
    var onChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        if #available(iOS 26, *) {
            cornerConfiguration = .uniformCorners(radius: .containerConcentric())
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, !bounds.isEmpty else { return }
        let radius: CGFloat
        if #available(iOS 26, *) {
            radius = effectiveRadius(corner: .allCorners)
        } else {
            radius = 0
        }
        guard radius != self.radius else { return }
        self.radius = radius
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}

/// Reports one touch on the collapsed player from the moment it lands,
/// without ever recognizing, so it never delays, cancels or prevents the
/// buttons, taps and menus beneath it.
final class PlayerPressRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var accepts: (UITouch) -> Bool = { _ in false }
    var began: () -> Void = {}
    var moved: (CGSize) -> Void = { _ in }
    var ended: (CGSize, CGSize) -> Void = { _, _ in }
    var cancelled: () -> Void = {}

    private weak var tracked: UITouch?
    private var start: CGPoint = .zero
    /// The tracked touch landed where the system's bottom-edge swipes start:
    /// the bottom safe area (at least 20pt) and 12pt above it.
    private(set) var beganInSystemGestureZone = false
    private var last: (point: CGPoint, time: TimeInterval) = (.zero, 0)
    private var velocity: CGSize = .zero

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    func cancelTracking() {
        guard tracked != nil else { return }
        tracked = nil
        cancelled()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil else { return }
        guard let touch = touches.first, accepts(touch) else {
            state = .failed
            return
        }
        tracked = touch
        start = touch.location(in: nil)
        if let window = touch.window {
            let zone = max(window.safeAreaInsets.bottom, 20) + 12
            beganInSystemGestureZone = start.y > window.bounds.maxY - zone
        } else {
            beganInSystemGestureZone = false
        }
        last = (start, touch.timestamp)
        velocity = .zero
        began()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        sample(touch)
        moved(translation(of: touch))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else {
            if tracked == nil { state = .failed }
            return
        }
        sample(touch)
        tracked = nil
        ended(translation(of: touch), velocity)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = tracked, touches.contains(touch) { cancelTracking() }
        if tracked == nil { state = .failed }
    }

    override func reset() {
        super.reset()
        cancelTracking()
    }

    private func translation(of touch: UITouch) -> CGSize {
        let point = touch.location(in: nil)
        return CGSize(width: point.x - start.x, height: point.y - start.y)
    }

    private func sample(_ touch: UITouch) {
        let point = touch.location(in: nil)
        let elapsed = touch.timestamp - last.time
        if elapsed > 0 {
            velocity = CGSize(
                width: (point.x - last.point.x) / elapsed, height: (point.y - last.point.y) / elapsed
            )
        }
        last = (point, touch.timestamp)
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }
}

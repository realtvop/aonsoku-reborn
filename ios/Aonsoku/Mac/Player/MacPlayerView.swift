import AonsokuKit
import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// The Mac player over both columns of the window: the floating bar on
/// Liquid Glass, and Now Playing, which slides up over the whole window
/// while the bar recedes, and back down as it closes; Reduce Motion
/// crossfades. One cover moves between the bar and the player's slots.
///
/// Clicks reach it only on the bar, or anywhere while Now Playing covers
/// the window; elsewhere they pass to the pages beneath. While closed it
/// takes no drops, so drags reach the sidebar; while open it absorbs drops
/// and mouse events so drags and clicks never pass through. It also
/// presents the global sheets and alerts of the window and of Now Playing.
final class MacPlayerView: NSView {
    private static let blockedDragTypes: [NSPasteboard.PasteboardType] = [
        NSPasteboard.PasteboardType(UTType.aonsokuSongs.identifier),
        NSPasteboard.PasteboardType("top.realtvop.aonsoku.queue-row"),
        .fileURL,
        .URL,
        .string,
        .rtf,
        NSPasteboard.PasteboardType(UTType.item.identifier),
        NSPasteboard.PasteboardType(UTType.data.identifier),
    ]

    /// Reports whether the open player fully covers the window (`true` once
    /// its opening transition settles, and `false` as soon as closing starts).
    var onWindowCoveredChange: ((Bool) -> Void)?
    /// Part of the toolbar left above the surface, or its opacity during a crossfade.
    var onToolbarExposureChange: ((CGFloat, CGFloat) -> Void)?

    private let context: AppContext
    private let state: NowPlayingState
    private let barGlass = MacGlassView()
    private let bar: MacPlayerBarView
    private let surface = MacClipView()
    /// The part of the window the surface has risen over.
    private let surfaceMask = CALayer()
    private let fill = CALayer()
    private let closeGlass = MacGlassView()
    private let closeButton = MacPlayerButton(symbol: "chevron.down", size: 13)
    private let nowPlaying: MacNowPlayingView
    private let artwork: MacPlayerArtworkView
    private let presentations: MacPresentationsHost

    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var laidOutSize: CGSize?
    private var laidOutDock: CGRect?
    private var progress = MacMotion([0], spring: PlayerMotion.presentation, epsilon: 0.0005)
    private var cover = MacMotion([], spring: PlayerMotion.presentation, epsilon: 0.05)
    private var wide = MacMotion([0], spring: PlayerMotion.wideSlide, epsilon: 0.05)
    private var reducesMotion = false

    private var isPresented = false
    private var isExpanded = false
    private var isWindowCovered = false
    private var hasMedia = false
    private var isPaused = false
    private var isRadio = false
    private var dock: PlayerDockLayout?
    private var slot: NowPlayingArtworkSlot = .cover
    private var isWidePanelOpen = false
    private var palette: ArtworkPalette?
    private var paletteTask: Task<Void, Never>?

    init(shell: MacShellEnvironment) {
        context = shell.context
        state = shell.presentation
        bar = MacPlayerBarView(context: context, state: state)
        nowPlaying = MacNowPlayingView(context: context, state: state)
        artwork = MacPlayerArtworkView(context: context)
        presentations = MacPresentationsHost(rootView: AnyView(shell.hosted(
            Color.clear
                .globalPresentations(.root)
                .background { Color.clear.globalPresentations(.nowPlaying) }
        )))
        super.init(frame: .zero)
        wantsLayer = true
        presentations.sceneBridgingOptions = []
        presentations.sizingOptions = []
        addSubview(presentations)
        addSubview(barGlass)
        bar.autoresizingMask = [.width, .height]
        barGlass.contentView.addSubview(bar)
        addSubview(surface)
        surfaceMask.backgroundColor = NSColor.black.cgColor
        surface.layer?.mask = surfaceMask
        surface.isHidden = true
        surface.layer?.addSublayer(fill)
        surface.addSubview(nowPlaying)
        closeGlass.appearance = NSAppearance(named: .darkAqua)
        let side: CGFloat = 36
        // Leave room for the three window controls.
        closeGlass.frame = CGRect(x: 92, y: (MacToolbarLayout.height - side) / 2, width: side, height: side)
        closeGlass.cornerRadius = side / 2
        closeButton.frame = closeGlass.bounds
        closeGlass.contentView.addSubview(closeButton)
        surface.addSubview(closeGlass)
        closeButton.onPress = { [router = context.router] in router.isNowPlayingPresented = false }
        let t = context.t
        observe { [weak self] in self?.closeButton.setLabel(t("native.mac.player.hideNowPlaying")) }
        addSubview(artwork)
        // The progress line and the scrubber's blur, above the cover.
        addSubview(bar.overlay)
        bar.onHoverChange = { [weak self] target in self?.artwork.setHover(target, animated: true) }
        nowPlaying.onSlotsChange = { [weak self] in self?.slotsChanged() }
        observeStores()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: State

    private func observeStores() {
        let router = context.router
        let player = context.player
        let state = state
        observe { [weak self] in
            let isPresented = router.isNowPlayingPresented
            self?.presentedChanged(isPresented)
        }
        observe { [weak self] in
            let dock = state.dock
            guard let self, dock != self.dock else { return }
            self.dock = dock
            needsLayout = true
            updateBar()
        }
        observe { [weak self] in
            let slot = state.artworkSlot
            let isWidePanelOpen = state.isWidePanelOpen
            let panel = state.panel
            guard let self else { return }
            _ = panel
            let landscape = isLandscape
            state.noteLandscapePanel(isLandscape: landscape, isRadio: isRadio)
            if slot != self.slot {
                self.slot = slot
                moveCover(.transition)
            }
            if isWidePanelOpen != self.isWidePanelOpen {
                self.isWidePanelOpen = isWidePanelOpen
                moveWide(animated: true)
            }
        }
        observe { [weak self] in
            let hasMedia = player.hasMedia
            let isPaused = hasMedia && !player.isPlaying
            let isRadio = player.isRadio
            guard let self else { return }
            self.hasMedia = hasMedia
            self.isRadio = isRadio
            if isPaused != self.isPaused {
                self.isPaused = isPaused
                moveCover(.pause)
            }
        }
        let artworkStore = context.artwork
        let trackCovers = context.trackCovers
        observe { [weak self] in
            let coverId = player.currentSong?.coverArtId(trackCovers.policy)
            guard let self else { return }
            paletteTask?.cancel()
            guard let coverId else {
                setPalette(nil)
                return
            }
            paletteTask = Task { [weak self] in
                let palette = await artworkStore.palette(for: coverId)
                guard !Task.isCancelled else { return }
                self?.setPalette(palette)
            }
        }
        let settings = context.settings
        observe { [weak self] in
            let appearance = settings.settings.appearance
            self?.applyFill(appearance, animated: false)
        }
    }

    /// Every Mac window takes the side-by-side layout, so the first opening
    /// after launch shows the page the player last showed, whatever the
    /// window's shape.
    private var isLandscape: Bool { true }

    private func presentedChanged(_ presented: Bool) {
        isPresented = presented
        if presented {
            registerForDraggedTypes(Self.blockedDragTypes)
        } else {
            unregisterDraggedTypes()
            setWindowCovered(false)
        }
        guard presented != isExpanded else { return }
        if presented {
            // The first opening in landscape shows the page it last showed.
            state.willOpen(isLandscape: isLandscape, isRadio: isRadio)
            if state.panel == .queue { state.prepareQueueForPresentation?() }
        }
        isExpanded = presented
        state.isExpanded = presented
        publishToastBase()
        state.noteLandscapePanel(isLandscape: isLandscape, isRadio: isRadio)
        reducesMotion = MacAnimation.reduceMotion
        progress.move(to: [presented ? 1 : 0], linear: reducesMotion ? PlayerMotion.reducedDuration : nil)
        moveCover(.transition)
        updateBar()
        start()
    }

    private func setPalette(_ palette: ArtworkPalette?) {
        guard palette != self.palette else { return }
        self.palette = palette
        applyFill(peek { context.settings.settings.appearance }, animated: true)
    }

    /// The cover's color over the dark theme, at the chosen intensity.
    private func applyFill(_ appearance: AppearanceSettings, animated: Bool) {
        let color = NSColor(NowPlayingFill.color(palette: palette, appearance: appearance)).cgColor
        let timing: MacAnimation = !animated ? .none
            : MacAnimation.reduceMotion ? .linear(PlayerMotion.reducedDuration)
            : .spring(NowPlayingFill.transition, delay: 0)
        fill.animate("backgroundColor", to: color, timing)
    }

    // MARK: Bar

    /// Hover, the marquee and the progress line run while the bar shows and
    /// nothing covers it.
    private func updateBar() {
        let settled = progress.isSettled && progress.value.first == 0
        bar.isActive = dock.map { !$0.isCovered } == true && !isPresented && !isExpanded && settled
    }

    // MARK: Motion

    private enum CoverChange {
        /// Opening, closing or a new page: the presentation's spring.
        case transition
        /// Pausing or playing: the cover's own slower spring.
        case pause
        /// The window or the layout changed.
        case layout
    }

    /// The cover's place: the bar's slot, or the open player's.
    private func coverTarget() -> [Double]? {
        var rect: CGRect
        var shadow: CGFloat = 0
        var fraction: Double = 0
        if isExpanded {
            guard let slotRect = nowPlaying.slot(slot) else { return nil }
            rect = slotRect
            switch slot {
            case .cover, .wideCover:
                rect = PlayerArtworkGeometry.paused(rect, isPaused: isPaused)
                shadow = NowPlayingMetrics.coverShadow
                fraction = slot == .wideCover ? 1 : 0
            case .header, .queue:
                shadow = NowPlayingMetrics.headerShadow
            }
        } else {
            guard let dock else { return nil }
            // On whole pixels: the bar's 0.85 scale leaves its slot between
            // them, and the cover then moved by part of a pixel whenever the
            // scrubber's dim or blur had it drawn offscreen, on the pixel grid.
            rect = backingAlignedRect(
                PlayerBarLayout.artworkFrame(in: barFrame(dock)), options: .alignAllEdgesNearest
            )
        }
        return [
            rect.minX, rect.minY, rect.width, rect.height,
            Layout.artworkRadius(side: rect.width), shadow, fraction,
        ]
    }

    private func moveCover(_ change: CoverChange) {
        guard let target = coverTarget() else {
            artwork.setVisible(false)
            return
        }
        artwork.setVisible(true)
        if cover.value.count != target.count {
            cover.snap(to: target)
        } else {
            let reduceMotion = MacAnimation.reduceMotion
            switch change {
            case .transition:
                cover.move(
                    to: target, spring: PlayerMotion.presentation,
                    linear: reduceMotion ? PlayerMotion.reducedDuration : nil
                )
            case .pause:
                cover.move(to: target, spring: PlayerMotion.pausedCover)
            case .layout:
                // The bar's cover follows the window and the sidebar at once,
                // and so does the open player's while the window resizes.
                if cover.isSettled, !isExpanded || window?.inLiveResize == true {
                    cover.snap(to: target)
                } else {
                    cover.move(
                        to: target, spring: PlayerMotion.presentation,
                        linear: reduceMotion ? PlayerMotion.reducedDuration : nil
                    )
                }
            }
        }
        start()
    }

    private func moveWide(animated: Bool) {
        let target = [Double(isWidePanelOpen ? nowPlaying.wideSplitOffset : 0)]
        if animated, !MacAnimation.reduceMotion {
            wide.move(to: target, spring: PlayerMotion.wideSlide)
        } else if !animated, !wide.isSettled {
            wide.move(to: target)
        } else {
            wide.snap(to: target)
        }
        start()
    }

    private func slotsChanged() {
        moveCover(.layout)
        moveWide(animated: false)
        publishToastBase()
    }

    /// Toasts sit above the bar, centered over the detail column, or above
    /// the open player's controls.
    private func publishToastBase() {
        guard let window else { return }
        var base: CGPoint?
        if isPresented {
            base = nowPlaying.toastBase
        } else if let dock, !dock.isCovered {
            base = CGPoint(x: dock.frame.midX, y: dock.frame.minY - 12)
        }
        window.toastBase = base.map { convert($0, to: nil) }
    }

    private var isSettled: Bool {
        progress.isSettled && cover.isSettled && wide.isSettled
    }

    private func start() {
        guard !isSettled else {
            stop()
            apply()
            return
        }
        guard link == nil, window != nil else {
            apply()
            return
        }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
        apply()
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrame, 0), 1.0 / 20)
        lastFrame = now
        progress.advance(dt)
        cover.advance(dt)
        wide.advance(dt)
        apply()
        if isSettled {
            stop()
            updateBar()
        }
    }

    /// Draws the current frame of every motion.
    private func apply() {
        let p = progress.value.first ?? 0
        let reduceMotion = reducesMotion
        let width = bounds.width
        let height = bounds.height
        // The surface shows the part of the window it has risen over; its
        // content stays in place. Only layers move: a view moved every frame
        // would have AppKit lay the window out again every frame.
        let rise = reduceMotion ? 0 : CGFloat(1 - p) * height
        // Closed, it draws nothing and takes no part in the window's events.
        let hidden = p <= 0 && progress.isSettled
        if surface.isHidden != hidden { surface.isHidden = hidden }
        let offset = CGFloat(wide.value.first ?? 0)
        nowPlaying.setWideOffset(offset)
        CALayer.performWithoutAnimation {
            surfaceMask.frame = CGRect(x: 0, y: rise, width: width, height: max(height - rise, 0))
            let reveal = reduceMotion ? 1 : 1 - min(max(rise / MacToolbarLayout.height, 0), 1)
            if let layer = closeGlass.layer {
                layer.transform = layer.transform(
                    offset: CGPoint(x: 0, y: 5 * (1 - reveal)), scale: 0.84 + 0.16 * reveal
                )
                layer.opacity = Float(reveal)
            }
            fill.frame = CGRect(x: 0, y: 0, width: width, height: height)
            surface.layer?.opacity = reduceMotion ? Float(p) : 1
            onToolbarExposureChange?(reduceMotion ? MacToolbarLayout.height : rise, reduceMotion ? 1 - p : 1)
            let content = PlayerMotion.ExpandedContent(progress: p, reduceMotion: reduceMotion)
            if let layer = nowPlaying.layer {
                layer.transform = layer.transform(offset: CGPoint(x: 0, y: content.offsetY), scale: content.scale)
                layer.opacity = Float(content.opacity)
            }
            let recede = PlayerMotion.RecedingBar(progress: p, reduceMotion: reduceMotion)
            // The bar's overlay, above the cover, moves with the glass.
            for layer in [barGlass.layer, bar.overlay.layer].compactMap({ $0 }) {
                layer.transform = layer.transform(offset: CGPoint(x: 0, y: recede.offsetY), scale: recede.scale)
                layer.opacity = dock == nil ? 0 : Float(recede.opacity)
            }
        }
        let values = cover.value
        if values.count == 7 {
            let frame = CGRect(
                x: values[0] + Double(offset) * values[6], y: values[1], width: values[2], height: values[3]
            )
            artwork.place(frame: frame, cornerRadius: values[4], shadowRadius: values[5])
        }
        let covered = isPresented && isExpanded && progress.isSettled && p >= 1
        setWindowCovered(covered)
    }

    private func setWindowCovered(_ covered: Bool) {
        guard covered != isWindowCovered else { return }
        isWindowCovered = covered
        onWindowCoveredChange?(covered)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        // AppKit asks again whenever the window's layout changes; only a new
        // size or a moved bar changes what is here.
        let size = bounds.size
        guard size != laidOutSize || dock?.frame != laidOutDock else { return }
        laidOutSize = size
        laidOutDock = dock?.frame
        presentations.frame = bounds
        artwork.frame = bounds
        surface.frame = bounds
        nowPlaying.frame = bounds
        if let dock {
            barGlass.isHidden = false
            let frame = barFrame(dock)
            barGlass.frame = frame
            barGlass.cornerRadius = frame.height / 2
            bar.overlay.isHidden = false
            bar.overlay.frame = frame
        } else {
            barGlass.isHidden = true
            bar.overlay.isHidden = true
        }
        nowPlaying.layoutSubtreeIfNeeded()
        slotsChanged()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { window?.toastBase = nil }
    }

    /// The bar on whole pixels, as its cover: the bar lays its song out on
    /// whole pixels from there, so the scrubber's dim and blur, which draw
    /// the song offscreen on the pixel grid, do not move its text.
    private func barFrame(_ dock: PlayerDockLayout) -> CGRect {
        backingAlignedRect(dock.frame, options: .alignAllEdgesNearest)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // Another display's pixel grid: the bar and its cover line up with it
        // again.
        laidOutSize = nil
        needsLayout = true
        moveCover(.layout)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { start() }
        publishToastBase()
    }

    // MARK: Events

    override var mouseDownCanMoveWindow: Bool {
        !isPresented || isInToolbarStrip(event: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if isPresented {
            if closeGlass.frame.contains(local) { return closeButton }
            return surface.hitTest(local) ?? self
        }
        // While it closes, the sliding player takes no clicks.
        guard let dock, !dock.isCovered, !barGlass.isHidden, barGlass.frame.contains(local) else { return nil }
        return bar.overlay.hitTest(local) ?? barGlass.hitTest(local)
    }

    override func mouseDown(with event: NSEvent) {
        if !isPresented || isInToolbarStrip(event: event) { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        if !isPresented || isInToolbarStrip(event: event) { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if !isPresented || isInToolbarStrip(event: event) { super.mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if !isPresented { super.rightMouseDown(with: event) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if !isPresented { super.rightMouseDragged(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !isPresented { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if !isPresented { super.otherMouseDown(with: event) }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if !isPresented { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if !isPresented { super.otherMouseUp(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if !isPresented { super.scrollWheel(with: event) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    private func isInToolbarStrip(event: NSEvent?) -> Bool {
        let location = event?.locationInWindow ?? window?.mouseLocationOutsideOfEventStream
        guard let location else { return false }
        return convert(location, from: nil).y <= MacToolbarLayout.height
    }

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        if isPresented { return [closeButton, nowPlaying] }
        return dock == nil ? [] : [bar, bar.overlay]
    }
}

/// The global sheets and alerts, hosted without taking clicks or space.
private final class MacPresentationsHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// A value that moves to its target on a spring, or linearly over a set
/// time where Reduce Motion asks for it.
private struct MacMotion {
    private(set) var value: [Double]
    private(set) var target: [Double]
    private var spring: PlayerSpringValue
    private var tween: (from: [Double], elapsed: Double, duration: Double)?

    init(_ value: [Double], spring: PlayerSpring, epsilon: Double) {
        self.value = value
        target = value
        self.spring = PlayerSpringValue(value, spring: spring, epsilon: epsilon)
    }

    var isSettled: Bool { tween == nil && spring.isSettled }

    /// Heads for `newTarget` from where the value is now, keeping its speed.
    mutating func move(to newTarget: [Double], spring newSpring: PlayerSpring? = nil, linear duration: Double? = nil) {
        guard newTarget.count == value.count else {
            snap(to: newTarget)
            return
        }
        target = newTarget
        if let duration {
            tween = (value, 0, duration)
            spring.snap(to: newTarget)
        } else {
            if tween != nil {
                tween = nil
                spring.snap(to: value)
            }
            spring.retarget(newTarget, spring: newSpring)
        }
    }

    mutating func snap(to newValue: [Double]) {
        value = newValue
        target = newValue
        tween = nil
        spring.snap(to: newValue)
    }

    mutating func advance(_ dt: Double) {
        if var tween {
            tween.elapsed += dt
            let fraction = min(tween.elapsed / max(tween.duration, 0.001), 1)
            value = zip(tween.from, target).map { $0 + ($1 - $0) * fraction }
            self.tween = fraction >= 1 ? nil : tween
            return
        }
        spring.advance(dt)
        value = spring.value
    }
}

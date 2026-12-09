import AonsokuKit
import AppKit
import QuartzCore

// The playing song's lyrics on a Mac. Synced lyrics follow the song with the
// web player's Apple Music Like Lyrics motion: `LyricsMotionEngine` decides
// where every line is and how it looks, `LyricsFollower` feeds it the clock
// and the scroll view, and this file draws the lines as layers in an
// AppKit scroll view, on the display link while the page shows. A click on a
// line plays from it; scrolling by hand holds the following back for a
// moment.

// MARK: - Text

/// One block of lyrics text measured and drawn at one width: the wrapping
/// the line keeps at every size, since emphasis only scales the drawing.
@MainActor
struct MacLyricsText {
    let text: String
    let font: NSFont
    let width: CGFloat
    var lineSpacing: CGFloat = 0
    var color: NSColor = .white

    private var attributed: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: color,
        ])
    }

    var height: CGFloat {
        guard width > 0, !text.isEmpty else { return 0 }
        let rect = attributed.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.height)
    }

    /// The text drawn at `width` and its height.
    func image() -> NSImage {
        let string = attributed
        return NSImage(size: NSSize(width: max(width, 1), height: max(height, 1)), flipped: true) { rect in
            string.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            return true
        }
    }
}

// MARK: - Panel

/// The lyrics page: synced or plain lyrics, or what stands in for them while
/// they load, when there are none and when they are turned off.
final class MacLyricsPanel: NSView {
    private let context: AppContext
    private var content: NSView?
    private var shownState: LyricsLoadState?
    private var showsTranslation = false

    /// The page shows: synced lyrics follow the song only then.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            (content as? MacSyncedLyricsView)?.isActive = isActive
            (content as? MacPlainLyricsView)?.isActive = isActive
        }
    }

    /// Scrolling by hand down hides the compact player's controls, and up
    /// or a click shows them.
    var onControlsHiddenChange: ((Bool) -> Void)?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        wantsLayer = true
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
        click.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(click)
        let lyrics = context.lyrics
        let settings = context.settings
        let player = context.player
        observe { [weak self] in
            let state = lyrics.state
            let showsTranslation = settings.settings.lyrics.showTranslation
            let isPreview = player.currentSong?.isCompanionPreview == true
            self?.show(state, showsTranslation: showsTranslation, isPreview: isPreview)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    @objc private func clicked() {
        if isActive { onControlsHiddenChange?(false) }
    }

    private func show(_ state: LyricsLoadState, showsTranslation: Bool, isPreview: Bool) {
        if state == shownState, let synced = content as? MacSyncedLyricsView {
            synced.showsTranslation = showsTranslation
            self.showsTranslation = showsTranslation
            return
        }
        guard state != shownState || showsTranslation != self.showsTranslation else { return }
        shownState = state
        self.showsTranslation = showsTranslation
        content?.removeFromSuperview()
        let t = context.t
        let view: NSView
        switch state {
        case .idle, .loading:
            view = MacLyricsMessage(text: t("fullscreen.loadingLyrics"), symbol: nil, showsProgress: true, button: nil)
        case .unavailable:
            view = MacLyricsMessage(
                text: t("fullscreen.noLyrics"), symbol: "quote.bubble", showsProgress: false,
                // A Companion preview has no lyrics to choose.
                button: isPreview ? nil : selectButton()
            )
        case .disabled:
            view = MacLyricsMessage(
                text: t("lyrics.customSelect.lyricsDisabled"), symbol: "eye.slash", showsProgress: false,
                button: selectButton()
            )
        case let .loaded(lyrics):
            if lyrics.isSynced {
                let synced = MacSyncedLyricsView(context: context, lyrics: lyrics, showsTranslation: showsTranslation)
                synced.onControlsHiddenChange = { [weak self] in self?.onControlsHiddenChange?($0) }
                synced.isActive = isActive
                view = synced
            } else {
                let plain = MacPlainLyricsView(context: context, lyrics: lyrics, showsTranslation: showsTranslation)
                plain.onControlsHiddenChange = { [weak self] in self?.onControlsHiddenChange?($0) }
                plain.isActive = isActive
                view = plain
            }
        }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        content = view
    }

    private func selectButton() -> NSButton {
        let router = context.router
        let button = MacClosureButton(title: context.t("fullscreen.selectLyrics")) {
            router.present(.lyricsSettings)
        }
        if #available(macOS 26, *) {
            button.bezelStyle = .glass
        } else {
            button.bezelStyle = .push
        }
        return button
    }
}

/// A push button that runs a closure.
final class MacClosureButton: NSButton {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(run)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}

/// A symbol, a line of text and perhaps a button, centered.
private final class MacLyricsMessage: NSView {
    private let symbol: NSImageView?
    private let spinner: NSProgressIndicator?
    private let label: NSTextField
    private let button: NSButton?

    init(text: String, symbol: String?, showsProgress: Bool, button: NSButton?) {
        self.symbol = symbol.map {
            let view = MacSymbolView()
            view.image = MacSymbol.image($0, size: PlatformFont.text(.largeTitle).pointSize)
            view.contentTintColor = .white.withAlphaComponent(0.5)
            return view
        }
        spinner = showsProgress ? {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .regular
            spinner.appearance = NSAppearance(named: .darkAqua)
            spinner.startAnimation(nil)
            return spinner
        }() : nil
        label = MacLabel.make(font: PlatformFont.text(.headline), color: .white.withAlphaComponent(0.7), lines: 0)
        label.alignment = .center
        label.stringValue = text
        self.button = button
        super.init(frame: .zero)
        for view in [self.symbol, spinner, label, button].compactMap({ $0 as NSView? }) { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = max(bounds.width - 64, 0)
        let views: [NSView] = [symbol, spinner, label, button].compactMap { $0 }
        let sizes = views.map { view -> CGSize in
            if view === label { return label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)) }
            return view.fittingSize
        }
        let total = sizes.reduce(0) { $0 + $1.height } + CGFloat(max(views.count - 1, 0)) * 14
        var y = (bounds.height - total) / 2
        for (view, size) in zip(views, sizes) {
            let w = min(size.width, width)
            view.frame = CGRect(x: (bounds.width - w) / 2, y: y, width: w, height: size.height)
            y += size.height + 14
        }
    }
}

// MARK: - Scroll view

/// A scroll view that tells hand scrolling from following: a trackpad
/// gesture and its momentum, a dragged scroller, or a wheel that has turned
/// in the last moment.
final class MacLyricsScrollView: NSScrollView, LyricsScrollSurface {
    var onUserScrollChange: ((Bool) -> Void)?
    var onScroll: ((_ old: CGFloat, _ new: CGFloat) -> Void)?
    private(set) var isUserScrolling = false
    private var wheelEnd: Task<Void, Never>?
    private var lastOffset: CGFloat = 0
    private var observers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        verticalScrollElasticity = .allowed
        contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setUserScrolling(true) }
        })
        observers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setUserScrolling(false) }
        })
        observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.boundsChanged() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        MainActor.assumeIsolated { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    override func scrollWheel(with event: NSEvent) {
        // A wheel without phases sends no live scroll notifications.
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            setUserScrolling(true)
            wheelEnd?.cancel()
            wheelEnd = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.setUserScrolling(false)
            }
        }
        super.scrollWheel(with: event)
    }

    private func setUserScrolling(_ scrolling: Bool) {
        guard scrolling != isUserScrolling else { return }
        isUserScrolling = scrolling
        onUserScrollChange?(scrolling)
    }

    private func boundsChanged() {
        let offset = lyricsOffset
        defer { lastOffset = offset }
        guard offset != lastOffset else { return }
        onScroll?(lastOffset, offset)
    }

    var lyricsOffset: CGFloat { contentView.bounds.origin.y }

    var lyricsMaximumOffset: CGFloat {
        max((documentView?.frame.height ?? 0) - contentView.bounds.height, 0)
    }

    func scrollLyrics(to offset: CGFloat) {
        let target = min(max(offset, 0), lyricsMaximumOffset)
        guard abs(contentView.bounds.origin.y - target) > 0.01 else { return }
        contentView.scroll(to: NSPoint(x: 0, y: target))
        reflectScrolledClipView(contentView)
    }
}

/// The scroll view's content, from the top.
private final class MacFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Fades the content out at the top and bottom edges (`EdgeFade`).
final class MacEdgeFadeView: NSView {
    private let fade = CAGradientLayer()
    var top: CGFloat = 36 {
        didSet { needsLayout = true }
    }

    var bottom: CGFloat = 36 {
        didSet { needsLayout = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fade.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let height = max(bounds.height, 1)
        CALayer.performWithoutAnimation {
            fade.frame = layer?.bounds ?? bounds
            // The gradient's unit square starts at the top in flipped
            // geometry and at the bottom otherwise.
            let flipped = layer?.contentsAreFlipped() ?? true
            fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
            fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
            fade.locations = [
                0, NSNumber(value: Double(min(top / height, 0.5))),
                NSNumber(value: Double(1 - min(bottom / height, 0.5))), 1,
            ]
        }
        subviews.forEach { $0.frame = bounds }
    }
}

// MARK: - Synced lyrics

/// The synced lyrics, each line a layer the engine moves every frame.
final class MacSyncedLyricsView: NSView {
    private let context: AppContext
    private let lyrics: SongLyrics
    private let fadeView = MacEdgeFadeView()
    private let scrollView = MacLyricsScrollView()
    private let canvas = MacLyricsCanvas()
    private let content = CALayer()
    private var lines: [MacLyricLineLayer] = []
    private let dots = CALayer()
    private let dotLayers = [CALayer(), CALayer(), CALayer()]
    private let credit = CALayer()
    private var follower: LyricsFollower
    private var metrics: LyricsLineMetrics?
    private var measuredWidth: CGFloat = 0
    private var link: CADisplayLink?
    private var travel = LyricsFooterTravel()
    private var observers: [NSObjectProtocol] = []
    private var occlusionObserver: NSObjectProtocol?
    private var reduceMotion = MacAnimation.reduceMotion
    private var trackingArea: NSTrackingArea?
    /// The mouse over the lyrics, in window coordinates.
    private var pointer: NSPoint?
    /// The lines that show the hover box: the one under the mouse and the
    /// one its button holds down.
    private var hoveredIndex: Int?
    private var pressedIndex: Int?

    var showsTranslation: Bool {
        didSet { if showsTranslation != oldValue { remeasure(force: true) } }
    }

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            travel.reset()
            updateRunning()
            // Hidden lyrics hear no mouse: wait for the next move.
            if !isActive { pointer = nil }
            updateHover()
        }
    }

    var onControlsHiddenChange: ((Bool) -> Void)?

    init(context: AppContext, lyrics: SongLyrics, showsTranslation: Bool) {
        self.context = context
        self.lyrics = lyrics
        self.showsTranslation = showsTranslation
        let player = context.player
        let store = context.lyrics
        follower = LyricsFollower(
            lyrics: lyrics,
            position: { player.clock.position() + store.selection.offset },
            samplePosition: { player.samplePlaybackPosition() + store.selection.offset }
        )
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(fadeView)
        fadeView.addSubview(scrollView)
        scrollView.documentView = canvas
        canvas.wantsLayer = true
        canvas.layer?.addSublayer(content)
        content.anchorPoint = .zero
        content.opacity = 0
        for line in lyrics.lines {
            let layer = MacLyricLineLayer(line: line)
            lines.append(layer)
            content.addSublayer(layer)
        }
        dots.anchorPoint = .zero
        for dot in dotLayers {
            dot.backgroundColor = NSColor.white.cgColor
            dots.addSublayer(dot)
        }
        content.addSublayer(dots)
        credit.anchorPoint = .zero
        credit.contentsGravity = .topLeft
        content.addSublayer(credit)
        canvas.lines = { [weak self] in self?.lines ?? [] }
        canvas.contentOffset = { [weak self] in self?.content.position.y ?? 0 }
        canvas.onClick = { [weak self] index in self?.play(from: index) }
        canvas.onPressChange = { [weak self] index in self?.pressChanged(index) }

        follower.scroll = scrollView
        follower.setReducedMotion(reduceMotion)
        follower.onUpdate = { [weak self] layoutChanged, moved in
            self?.apply(layoutChanged: layoutChanged, moved: moved)
        }
        scrollView.onUserScrollChange = { [weak self] scrolling in
            guard let self else { return }
            follower.scrollPhaseChanged(isUserDriven: scrolling)
            if !scrolling { travel.reset() }
        }
        scrollView.onScroll = { [weak self] old, new in
            guard let self else { return }
            if pointer != nil { updateHover() }
            guard isActive, scrollView.isUserScrolling,
                  let hides = travel.scrolled(from: old, to: new) else { return }
            onControlsHiddenChange?(hides)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: NSWorkspace.shared, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reduceMotionChanged() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        MainActor.assumeIsolated {
            link?.invalidate()
            observers.forEach(NotificationCenter.default.removeObserver)
            if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        }
    }

    override var isFlipped: Bool { true }

    private func reduceMotionChanged() {
        let value = MacAnimation.reduceMotion
        guard value != reduceMotion else { return }
        reduceMotion = value
        follower.setReducedMotion(value)
    }

    // MARK: Running

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunning() }
            }
        } else {
            pointer = nil
            setHover(hovered: nil, pressed: nil)
        }
        updateRunning()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateRunning()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateRunning()
    }

    private var isOnScreen: Bool {
        guard let window else { return false }
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor
    }

    private func updateRunning() {
        let runs = isActive && isOnScreen
        let wasRunning = follower.isRunning
        follower.setActive(runs)
        if runs {
            if link == nil {
                let link = displayLink(target: self, selector: #selector(step))
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            link?.isPaused = false
            if wasRunning { follower.prepareForForeground() }
        } else {
            link?.isPaused = true
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        follower.tick()
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        fadeView.frame = bounds
        // A parent lays out before its subviews: size the scroll view now,
        // or the first layout measures an empty viewport and nothing lays
        // the lines out until the next resize.
        fadeView.layoutSubtreeIfNeeded()
        remeasure(force: false)
    }

    private func remeasure(force: Bool) {
        let size = scrollView.contentView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let metrics = LyricsLineMetrics.desktop(size: size)
        let changed = force || metrics != self.metrics || size.width != measuredWidth
        self.metrics = metrics
        measuredWidth = size.width
        if changed {
            for (index, line) in lines.enumerated() {
                let height = line.render(metrics: metrics, width: size.width, showsTranslation: showsTranslation,
                                         scale: window?.backingScaleFactor ?? 2)
                follower.setHeight(height, at: index)
            }
            renderCredit(metrics: metrics, width: size.width)
            layoutDots(metrics: metrics)
        }
        follower.setViewport(size, dotsHeight: metrics.dotsHeight)
        updateCanvasSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        remeasure(force: true)
    }

    private func renderCredit(metrics: LyricsLineMetrics, width: CGFloat) {
        let t = context.t
        let source = t("settings.audio.lyrics.source.\(lyrics.source.rawValue)")
        let text = [lyrics.credit, source].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let layout = MacLyricsText(
            text: text, font: PlatformFont.text(.footnote, weight: .medium),
            width: max(width - metrics.horizontal * 2, 1), color: .white.withAlphaComponent(0.45)
        )
        let image = layout.image()
        let scale = window?.backingScaleFactor ?? 2
        CALayer.performWithoutAnimation {
            credit.contents = image.layerContents(forContentsScale: scale)
            credit.contentsScale = scale
            credit.bounds = CGRect(origin: .zero, size: image.size)
        }
    }

    private func layoutDots(metrics: LyricsLineMetrics) {
        let diameter = metrics.dotDiameter
        let spacing = metrics.dotSpacing
        let padding = CGFloat(metrics.base) * 0.75
        let width = padding * 2 + diameter * 3 + spacing * 2
        let height = CGFloat(metrics.dotsHeight)
        CALayer.performWithoutAnimation {
            dots.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            for (index, dot) in dotLayers.enumerated() {
                dot.frame = CGRect(
                    x: padding + CGFloat(index) * (diameter + spacing), y: (height - diameter) / 2,
                    width: diameter, height: diameter
                )
                dot.cornerRadius = diameter / 2
            }
        }
    }

    private func updateCanvasSize() {
        let viewport = scrollView.contentView.bounds.size
        // Until the first layout the content only has to exist.
        let height = max(follower.contentHeight, viewport.height)
        let size = NSSize(width: viewport.width, height: height)
        if canvas.frame.size != size { canvas.setFrameSize(size) }
        follower.applyPendingOffset()
    }

    // MARK: Frames

    private func apply(layoutChanged: Bool, moved: [Int]) {
        let engine = follower.engine
        CALayer.performWithoutAnimation {
            if layoutChanged {
                for index in lines.indices { place(index, engine: engine, full: true) }
                credit.position = CGPoint(x: metrics?.horizontal ?? 0, y: follower.creditTop + 12)
            } else {
                for index in moved where lines.indices.contains(index) { place(index, engine: engine, full: false) }
            }
            let state = engine.dots
            dots.isHidden = !state.isVisible
            if state.isVisible {
                dots.position = CGPoint(x: 0, y: state.top)
                dots.transform = dots.transform(scale: CGFloat(state.scale))
                for (index, dot) in dotLayers.enumerated() {
                    dot.opacity = Float(state.opacities.indices.contains(index) ? state.opacities[index] : 0)
                }
            }
            content.position = CGPoint(x: 0, y: follower.offsetCorrection)
            content.opacity = follower.isReady ? 1 : 0
        }
        if layoutChanged { updateCanvasSize() }
        // The lines spring past a mouse that stays put.
        if pointer != nil { updateHover() }
    }

    private func place(_ index: Int, engine: LyricsMotionEngine, full: Bool) {
        let line = lines[index]
        if full {
            line.position = CGPoint(x: 0, y: CGFloat(engine.naturalTops[index]))
            line.setAppearance(engine.appearances[index], reduceMotion: reduceMotion)
        }
        line.transform = line.transform(
            offset: CGPoint(x: 0, y: CGFloat(engine.offsets[index])),
            scale: CGFloat(engine.scales[index]),
            about: CGPoint(x: 0, y: 0.5)
        )
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointerMoved(to: nil) }

    private func pointerMoved(to location: NSPoint?) {
        pointer = location
        updateHover()
    }

    /// The line the mouse button holds down, or nil once it is released.
    private func pressChanged(_ index: Int?) {
        if index == nil, let window {
            // The mouse may have left while the button was held.
            let location = window.mouseLocationOutsideOfEventStream
            pointer = visibleRect.contains(convert(location, from: nil)) ? location : nil
        }
        setHover(hovered: hoveredIndex, pressed: index)
        updateHover()
    }

    /// The web player's box goes behind the line under the mouse, read again
    /// as the mouse moves and as the lines scroll or spring under it; only a
    /// line whose state changes touches its layer.
    private func updateHover() {
        var index: Int?
        if let pointer, isActive, follower.isReady {
            let clip = scrollView.contentView
            if clip.bounds.contains(clip.convert(pointer, from: nil)) {
                index = canvas.index(at: canvas.convert(pointer, from: nil))
            }
        }
        setHover(hovered: index, pressed: pressedIndex)
    }

    private func setHover(hovered: Int?, pressed: Int?) {
        guard hovered != hoveredIndex || pressed != pressedIndex else { return }
        let changed = Set([hoveredIndex, pressedIndex, hovered, pressed].compactMap { $0 })
        hoveredIndex = hovered
        pressedIndex = pressed
        for index in changed where lines.indices.contains(index) {
            lines[index].setHover(index == pressed ? .pressed : index == hovered ? .hovered : .hidden)
        }
    }

    // MARK: Clicks

    private func play(from index: Int) {
        guard lyrics.lines.indices.contains(index) else { return }
        let line = lyrics.lines[index]
        let player = context.player
        let offset = peek { context.lyrics.selection.offset }
        follower.noteSeek()
        player.seek(to: max(line.start - offset, 0))
        if !peek({ player.isPlaying }) { player.resume() }
    }
}

/// The lines' canvas: clicks on a line play from it, and VoiceOver reads the
/// lines as buttons.
private final class MacLyricsCanvas: NSView {
    var lines: () -> [MacLyricLineLayer] = { [] }
    /// The lines' layer is moved down by this while the scroll catches up.
    var contentOffset: () -> CGFloat = { 0 }
    var onClick: ((Int) -> Void)?
    /// The line the mouse button holds down, then nil once it is released.
    var onPressChange: ((Int?) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The line at `point` in the canvas.
    func index(at point: CGPoint) -> Int? {
        let local = CGPoint(x: point.x, y: point.y - contentOffset())
        return lines().firstIndex { $0.frame.contains(local) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point), let window else { return }
        onPressChange?(index)
        window.trackEvents(matching: [.leftMouseUp], timeout: .infinity, mode: .eventTracking) { _, stop in
            stop.pointee = true
        }
        onPressChange?(nil)
        let end = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if self.index(at: end) == index { onClick?(index) }
    }

    override func accessibilityChildren() -> [Any]? {
        lines().enumerated().map { index, line in
            let element = MacLyricsLineElement.make(
                label: line.accessibilityText, parent: self,
                frame: convert(line.frame.offsetBy(dx: 0, dy: contentOffset()), to: nil)
            )
            element.setAccessibilitySelected(line.isActive)
            element.press = { [weak self] in self?.onClick?(index) }
            return element
        }
    }
}

/// An accessibility element for a drawn line.
private final class MacLyricsLineElement: NSAccessibilityElement {
    var press: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }
}

private extension MacLyricsLineElement {
    static func make(label: String, parent: NSView, frame: CGRect) -> MacLyricsLineElement {
        let element = MacLyricsLineElement()
        element.setAccessibilityRole(.button)
        element.setAccessibilityLabel(label)
        element.setAccessibilityParent(parent)
        if let window = parent.window {
            element.setAccessibilityFrame(window.convertToScreen(frame))
        }
        return element
    }
}

/// One line: romanization above the original above the translation, in the
/// web player's hierarchy. Emphasis belongs to the original alone: it is
/// measured at its focused size and only drawn smaller. The texts blur
/// together in their own layer, so the web's hover box behind them, a
/// sibling that moves and scales with the line, stays sharp.
private final class MacLyricLineLayer: CALayer {
    private var line: LyricLine?
    private var reduceMotion = false
    private let text = CALayer()
    private let romanization = CALayer()
    private let original = CALayer()
    private let translation = CALayer()
    private var appearance: LyricsLineAppearance?
    /// Made the first time the line is hovered.
    private var box: CALayer?
    private var boxCorner: CGFloat = 0
    private var hover = LyricsHoverBox.State.hidden

    init(line: LyricLine) {
        self.line = line
        super.init()
        anchorPoint = .zero
        masksToBounds = false
        text.anchorPoint = .zero
        text.masksToBounds = false
        addSublayer(text)
        for layer in [romanization, original, translation] {
            layer.anchorPoint = .zero
            text.addSublayer(layer)
        }
        romanization.opacity = 0.3
        translation.opacity = 0.3
        original.opacity = 0.2
    }

    override init(layer: Any) {
        line = (layer as? MacLyricLineLayer)?.line
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var isActive: Bool { appearance?.isActive ?? false }

    var accessibilityText: String {
        guard let line else { return "" }
        return [line.romanization, line.text.isEmpty ? "♪" : line.text, line.translation]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Draws the texts for `width` and returns the line's height.
    func render(metrics: LyricsLineMetrics, width: CGFloat, showsTranslation: Bool, scale: CGFloat) -> CGFloat {
        guard let line else { return 0 }
        let textWidth = max(1, width - metrics.horizontal * 2)
        let main = NSFont.systemFont(ofSize: metrics.main, weight: .semibold)
        let sub = NSFont.systemFont(ofSize: metrics.sub)
        let texts: [(CALayer, MacLyricsText?)] = [
            (romanization, line.romanization.flatMap { $0.isEmpty ? nil : $0 }.map {
                MacLyricsText(text: $0, font: sub, width: textWidth, lineSpacing: metrics.subLineSpacing)
            }),
            (original, MacLyricsText(text: line.text.isEmpty ? "♪" : line.text, font: main, width: textWidth)),
            (translation, (showsTranslation ? line.translation : nil).flatMap { $0.isEmpty ? nil : $0 }.map {
                MacLyricsText(text: $0, font: sub, width: textWidth, lineSpacing: metrics.subLineSpacing)
            }),
        ]
        var y = metrics.vertical
        CALayer.performWithoutAnimation {
            for (layer, text) in texts {
                guard let text else {
                    layer.isHidden = true
                    continue
                }
                let height = text.height
                layer.isHidden = false
                layer.contents = text.image().layerContents(forContentsScale: scale)
                layer.contentsScale = scale
                let keepsTransform = layer.transform
                layer.transform = CATransform3DIdentity
                layer.bounds = CGRect(x: 0, y: 0, width: textWidth, height: height)
                layer.position = CGPoint(x: metrics.horizontal, y: y)
                layer.transform = keepsTransform
                y += height
            }
            bounds = CGRect(x: 0, y: 0, width: width, height: y + metrics.vertical)
            text.bounds = bounds
            boxCorner = LyricsHoverBox.cornerRadius(base: metrics.base)
            if let box {
                box.frame = bounds
                box.cornerRadius = boxCorner
            }
            if let appearance {
                original.transform = original.transform(
                    scale: Self.scale(appearance, reduce: reduceMotion), about: CGPoint(x: 0, y: 0.5)
                )
            }
        }
        return y + metrics.vertical
    }

    private static func scale(_ appearance: LyricsLineAppearance, reduce: Bool) -> CGFloat {
        appearance.isActive || reduce ? 1 : CGFloat(LyricsMetrics.inactiveMainScale)
    }

    /// The current line is full size and bright; the others are smaller,
    /// dim and blurred by their distance.
    func setAppearance(_ new: LyricsLineAppearance, reduceMotion: Bool) {
        let old = appearance
        guard new != old || reduceMotion != self.reduceMotion else { return }
        let motionChanged = reduceMotion != self.reduceMotion
        self.reduceMotion = reduceMotion
        appearance = new
        let animated = old != nil
        if old?.isActive != new.isActive || !animated || motionChanged {
            let scale = Self.scale(new, reduce: reduceMotion)
            original.animate(
                "transform",
                to: NSValue(caTransform3D: original.transform(scale: scale, about: CGPoint(x: 0, y: 0.5))),
                animated && !reduceMotion ? .curve(0.16, 1, 0.3, 1, duration: 0.42) : .none
            )
            original.animate(
                "opacity", to: Float(new.isActive ? 0.85 : 0.2),
                !animated ? .none : reduceMotion ? .linear(PlayerMotion.reducedDuration) : .easeOut(0.3, delay: 0.1)
            )
        }
        if old?.blur != new.blur {
            text.animateBlur(to: CGFloat(new.blur), animated && !reduceMotion ? .easeOut(0.2) : .none)
        }
    }

    /// Fades the box behind the texts to the hover or press white over
    /// 0.25s, as the web's `background-color` transition, from whatever
    /// shows now.
    func setHover(_ state: LyricsHoverBox.State) {
        guard state != hover else { return }
        hover = state
        let box = box ?? makeBox()
        let curve = LyricsHoverBox.fadeCurve
        box.animate(
            "backgroundColor", to: CGColor(gray: 1, alpha: LyricsHoverBox.alpha(state)),
            .curve(curve.x1, curve.y1, curve.x2, curve.y2, duration: LyricsHoverBox.fadeDuration)
        )
    }

    private func makeBox() -> CALayer {
        let box = CALayer()
        CALayer.performWithoutAnimation {
            box.frame = bounds
            box.cornerRadius = boxCorner
            box.backgroundColor = CGColor(gray: 1, alpha: 0)
            insertSublayer(box, at: 0)
        }
        self.box = box
        return box
    }
}

// MARK: - Plain lyrics

/// Lyrics without timing: every line, with its translation, selectable, and
/// the credit at the end.
final class MacPlainLyricsView: NSView {
    private let fadeView = MacEdgeFadeView()
    private let scrollView = MacLyricsScrollView()
    private let textView = NSTextView()
    private var travel = LyricsFooterTravel()

    var isActive = false {
        didSet { if isActive != oldValue { travel.reset() } }
    }

    var onControlsHiddenChange: ((Bool) -> Void)?

    init(context: AppContext, lyrics: SongLyrics, showsTranslation: Bool) {
        super.init(frame: .zero)
        addSubview(fadeView)
        fadeView.addSubview(scrollView)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 28, height: 40)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.selectedTextAttributes = [.backgroundColor: NSColor.white.withAlphaComponent(0.25)]
        scrollView.documentView = textView
        textView.textStorage?.setAttributedString(Self.text(lyrics, showsTranslation: showsTranslation, t: context.t))
        scrollView.onUserScrollChange = { [weak self] scrolling in
            if !scrolling { self?.travel.reset() }
        }
        scrollView.onScroll = { [weak self] old, new in
            guard let self, isActive, scrollView.isUserScrolling,
                  let hides = travel.scrolled(from: old, to: new) else { return }
            onControlsHiddenChange?(hides)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        fadeView.frame = bounds
        // Sizes the scroll view before reading its width (see the synced view).
        fadeView.layoutSubtreeIfNeeded()
        let width = scrollView.contentView.bounds.width
        if textView.frame.width != width {
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
    }

    private static func text(_ lyrics: SongLyrics, showsTranslation: Bool, t: Localizer) -> NSAttributedString {
        let color = NSColor.white.withAlphaComponent(0.88)
        let result = NSMutableAttributedString()
        func paragraph(spacingAfter: CGFloat, before: CGFloat = 0) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacingAfter
            style.paragraphSpacingBefore = before
            return style
        }
        for line in lyrics.lines {
            let translation = showsTranslation ? line.translation.flatMap { $0.isEmpty ? nil : $0 } : nil
            result.append(NSAttributedString(string: line.text + "\n", attributes: [
                .font: PlatformFont.text(.title3, weight: .semibold),
                .foregroundColor: color,
                .paragraphStyle: paragraph(spacingAfter: translation == nil ? 16 : 4),
            ]))
            if let translation {
                result.append(NSAttributedString(string: translation + "\n", attributes: [
                    .font: PlatformFont.text(.body, weight: .medium),
                    .foregroundColor: color.withAlphaComponent(0.88 * 0.75),
                    .paragraphStyle: paragraph(spacingAfter: 16),
                ]))
            }
        }
        let source = t("settings.audio.lyrics.source.\(lyrics.source.rawValue)")
        let credit = [lyrics.credit, source].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        result.append(NSAttributedString(string: credit, attributes: [
            .font: PlatformFont.text(.footnote, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.45),
            .paragraphStyle: paragraph(spacingAfter: 0, before: 12),
        ]))
        return result
    }
}

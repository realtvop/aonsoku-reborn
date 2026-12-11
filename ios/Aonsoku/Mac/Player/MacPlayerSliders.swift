import AonsokuKit
import AppKit
import QuartzCore

// The player's bars on a Mac, with the iPad's look and rules: the full
// player's scrubber and volume, which widen under the pointer, and the
// floating bar's thin progress line, which turns into a scrubber on hover.
// Scrubbers seek on release.

// MARK: - Ticker

/// Calls `tick` every `interval` while running, also while a menu or a
/// drag tracks the mouse.
@MainActor
final class MacTicker {
    private var timer: Timer?
    private let interval: TimeInterval
    private let tick: @MainActor () -> Void

    init(interval: TimeInterval, tick: @escaping @MainActor () -> Void) {
        self.interval = interval
        self.tick = tick
    }

    var isRunning: Bool { timer != nil }

    func setRunning(_ running: Bool) {
        guard running != isRunning else { return }
        if running {
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    deinit {
        MainActor.assumeIsolated { timer?.invalidate() }
    }
}

// MARK: - Buffering

/// The web player's buffering sign over the part of a track still to play
/// (`BufferingStripeModel`): it shows once this device has waited 800ms
/// while meant to play, and stands still under Reduce Motion.
final class MacBufferingStripesView: NSView {
    /// 0...1 already played, which keeps the track's own color.
    var progress: Double = 0 {
        didSet { if progress != oldValue { needsLayout = true } }
    }

    /// False hides the stripes, as while the track is dragged.
    var isAllowed = true {
        didSet { if isAllowed != oldValue { updateShown() } }
    }

    private let bands = CALayer()
    private let light = CAShapeLayer()
    private let dark = CAShapeLayer()
    private let remaining = CALayer()
    private var isBuffering = false
    private var hasWaited = false
    private var waitTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.opacity = 0
        light.fillColor = NSColor.white.withAlphaComponent(BufferingStripeModel.lightAlpha).cgColor
        dark.fillColor = NSColor.black.withAlphaComponent(BufferingStripeModel.darkAlpha).cgColor
        bands.addSublayer(dark)
        bands.addSublayer(light)
        layer?.addSublayer(bands)
        remaining.backgroundColor = NSColor.black.cgColor
        bands.mask = remaining
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Whether this device waits for audio while meant to play.
    func setBuffering(_ buffering: Bool) {
        guard buffering != isBuffering else { return }
        isBuffering = buffering
        waitTask?.cancel()
        hasWaited = false
        updateShown()
        guard buffering else { return }
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BufferingStripeModel.delay))
            guard !Task.isCancelled, let self else { return }
            hasWaited = true
            updateShown()
        }
    }

    private func updateShown() {
        let shown = hasWaited && isBuffering && isAllowed
        layer?.animate("opacity", to: Float(shown ? 1 : 0), .easeInOut(0.25))
        if shown { startMoving() } else { bands.removeAnimation(forKey: "move") }
    }

    override func layout() {
        super.layout()
        let size = bounds.size
        let period = BufferingStripeModel.period
        CALayer.performWithoutAnimation {
            bands.frame = CGRect(x: -period, y: 0, width: size.width + period, height: size.height)
            let paths = BufferingStripeModel.bands(
                size: CGSize(width: size.width + period * 2, height: size.height), phase: 0
            )
            light.path = Self.path(paths.light)
            dark.path = Self.path(paths.dark)
            let played = size.width * CGFloat(min(max(progress, 0), 1))
            remaining.frame = CGRect(x: period + played, y: 0, width: max(size.width - played, 0), height: size.height)
        }
    }

    private func startMoving() {
        guard !MacAnimation.reduceMotion, bands.animation(forKey: "move") == nil else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = 0
        animation.toValue = BufferingStripeModel.period
        animation.duration = BufferingStripeModel.cycle
        animation.repeatCount = .infinity
        bands.add(animation, forKey: "move")
        // The mask stays where the track is.
        let still = CABasicAnimation(keyPath: "transform.translation.x")
        still.fromValue = 0
        still.toValue = -BufferingStripeModel.period
        still.duration = BufferingStripeModel.cycle
        still.repeatCount = .infinity
        remaining.add(still, forKey: "move")
    }

    private static func path(_ polygons: [[CGPoint]]) -> CGPath {
        let path = CGMutablePath()
        for polygon in polygons {
            path.addLines(between: polygon)
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Capsule slider

/// The bar under the scrubber and the volume: filled up to `value`, thicker
/// and brighter under the pointer. A click moves it there, a drag follows.
final class MacCapsuleSlider: NSView {
    static let height: CGFloat = 24
    static let thickness: CGFloat = 7
    private static let enlargedThickness: CGFloat = 11

    /// 0...1.
    var value: Double = 0 {
        didSet { if value != oldValue { layoutBars(animated: false) } }
    }

    var isEnabled = true {
        didSet { if isEnabled != oldValue { layoutBars(animated: true) } }
    }

    var onChange: ((Double) -> Void)?
    var onEnd: (() -> Void)?
    /// Called as the pointer comes and goes, for regions that track it.
    var onHoverChange: ((Bool) -> Void)?

    let buffering: MacBufferingStripesView?
    private let track = CALayer()
    private let fill = CALayer()
    private var isHovered = false
    private var isDragging = false
    private var trackingArea: NSTrackingArea?

    init(showsBuffering: Bool = false) {
        buffering = showsBuffering ? MacBufferingStripesView() : nil
        super.init(frame: .zero)
        wantsLayer = true
        track.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        track.masksToBounds = true
        track.cornerCurve = .continuous
        layer?.addSublayer(track)
        track.addSublayer(fill)
        if let buffering { addSubview(buffering) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    var isLarge: Bool { isEnabled && (isHovered || isDragging) }

    override func layout() {
        super.layout()
        layoutBars(animated: false)
    }

    private func layoutBars(animated: Bool) {
        let thickness = isLarge ? Self.enlargedThickness : Self.thickness
        let frame = CGRect(x: 0, y: (bounds.height - thickness) / 2, width: bounds.width, height: thickness)
        let timing: MacAnimation = animated && !MacAnimation.reduceMotion ? .spring(PlayerSpring(duration: 0.2)) : .none
        track.animate("bounds", to: NSValue(rect: CGRect(origin: .zero, size: frame.size)), timing)
        track.animate("position", to: NSValue(point: CGPoint(
            x: frame.minX + frame.width * track.anchorPoint.x, y: frame.minY + frame.height * track.anchorPoint.y
        )), timing)
        track.animate("cornerRadius", to: thickness / 2, timing)
        let width = frame.width * CGFloat(min(max(value, 0), 1))
        fill.animate("bounds", to: NSValue(rect: CGRect(x: 0, y: 0, width: width, height: thickness)), timing)
        fill.animate("position", to: NSValue(point: CGPoint(
            x: width * fill.anchorPoint.x, y: thickness * fill.anchorPoint.y
        )), timing)
        fill.backgroundColor = NSColor.white.withAlphaComponent(isLarge ? 1 : 0.8).cgColor
        if let buffering {
            buffering.frame = frame
            buffering.layer?.cornerRadius = thickness / 2
            buffering.layer?.masksToBounds = true
            buffering.progress = value
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        onHoverChange?(hovered)
        layoutBars(animated: true)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        isDragging = true
        buffering?.isAllowed = false
        layoutBars(animated: true)
        report(event)
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            report(event)
            if event.type == .leftMouseUp { stop.pointee = true }
        }
        isDragging = false
        buffering?.isAllowed = true
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        isHovered = bounds.contains(point)
        layoutBars(animated: true)
        onEnd?()
    }

    private func report(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onChange?(min(max(Double(point.x / max(bounds.width, 1)), 0), 1))
    }
}

// MARK: - Scrubber

/// The position in the song: a bar to drag, the time played and the time
/// left, and the audio quality between them. Radio shows that it is live.
final class MacScrubberView: NSView {
    private let context: AppContext
    private let slider = MacCapsuleSlider(showsBuffering: true)
    private let elapsed = MacLabel.make(font: MacLabel.digits(.caption, weight: .semibold), color: .white.withAlphaComponent(0.6))
    private let remaining = MacLabel.make(font: MacLabel.digits(.caption, weight: .semibold), color: .white.withAlphaComponent(0.6))
    private let quality = MacLabel.make(font: PlatformFont.text(.caption2, weight: .semibold), color: .white.withAlphaComponent(0.6))
    private let qualityBackground = MacFillView()
    private let liveTrack = MacFillView()
    private let liveDot = MacFillView()
    private let liveLabel = MacLabel.make(font: PlatformFont.text(.caption, weight: .semibold), color: .white.withAlphaComponent(0.6))
    private var dragProgress: Double?
    private var pending: PendingSeek?
    private var isRadio = false
    private lazy var ticker = MacTicker(interval: 0.1) { [weak self] in self?.refresh() }

    /// Whether the player shows; a hidden scrubber does not tick.
    var isActive = false {
        didSet { if isActive != oldValue { updateTicking() } }
    }

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        wantsLayer = true
        for view in [slider, elapsed, remaining, qualityBackground, quality, liveTrack, liveDot, liveLabel] {
            addSubview(view)
        }
        elapsed.alignment = .left
        remaining.alignment = .right
        quality.alignment = .center
        qualityBackground.fill = .white.withAlphaComponent(0.12)
        liveTrack.fill = .white.withAlphaComponent(0.28)
        liveDot.fill = .systemRed
        slider.onChange = { [weak self] progress in
            self?.dragProgress = progress
            self?.refresh()
        }
        slider.onEnd = { [weak self] in self?.endDrag() }
        let player = context.player
        observe { [weak self] in
            let clock = player.clock
            let song = player.currentSong
            let isRadio = player.isRadio
            let buffering = BufferingStripeModel.isBuffering(player)
            let station = player.radio?.current?.name
            _ = station
            self?.apply(clock: clock, song: song, isRadio: isRadio, buffering: buffering)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    static let height: CGFloat = MacCapsuleSlider.height + 20

    private func apply(clock: PlaybackClock, song: Song?, isRadio: Bool, buffering: Bool) {
        self.isRadio = isRadio
        let t = context.t
        liveLabel.stringValue = t("radios.label").uppercased()
        let text = song.flatMap { Formatters.quality(of: $0) }
        quality.stringValue = text ?? ""
        quality.isHidden = text == nil || isRadio
        qualityBackground.isHidden = quality.isHidden
        slider.isHidden = isRadio
        elapsed.isHidden = isRadio
        remaining.isHidden = isRadio
        liveTrack.isHidden = !isRadio
        liveDot.isHidden = !isRadio
        liveLabel.isHidden = !isRadio
        slider.isEnabled = clock.duration > 0
        slider.buffering?.setBuffering(buffering)
        updateTicking()
        refresh()
        needsLayout = true
    }

    private func updateTicking() {
        let rate = peek { context.player.clock.rate }
        ticker.setRunning(isActive && !isRadio && rate != 0 && dragProgress == nil)
    }

    private func refresh() {
        let (clock, isPlaying, songID) = peek {
            (context.player.clock, context.player.isPlaying, context.player.currentSong?.id)
        }
        if pending?.follow(clock, isPlaying: isPlaying, songID: songID) == false { pending = nil }
        let position = PlaybackDisplay.position(clock: clock, dragProgress: dragProgress, pending: pending)
        let times = PlaybackDisplay.times(position: position, duration: clock.duration)
        slider.value = PlaybackDisplay.progress(position: position, duration: clock.duration)
        elapsed.stringValue = Formatters.clock(times.elapsed)
        remaining.stringValue = "-\(Formatters.clock(times.remaining))"
    }

    private func endDrag() {
        let duration = peek { context.player.clock.duration }
        if let dragProgress, duration > 0 {
            seek(to: dragProgress * duration)
        }
        dragProgress = nil
        updateTicking()
        refresh()
    }

    private func seek(to position: TimeInterval) {
        pending = PendingSeek(position: position, songID: peek { context.player.currentSong?.id })
        context.player.seek(to: position)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        slider.frame = CGRect(x: 0, y: 0, width: width, height: MacCapsuleSlider.height)
        let rowY = MacCapsuleSlider.height
        let labelHeight = elapsed.intrinsicContentSize.height
        let labelY = rowY + (20 - labelHeight) / 2
        elapsed.frame = CGRect(x: 0, y: labelY, width: width / 2, height: labelHeight)
        remaining.frame = CGRect(x: width / 2, y: labelY, width: width / 2, height: labelHeight)
        let qualitySize = quality.intrinsicContentSize
        let badge = CGRect(
            x: (width - qualitySize.width - 12) / 2, y: rowY + (20 - qualitySize.height - 4) / 2,
            width: qualitySize.width + 12, height: qualitySize.height + 4
        )
        qualityBackground.frame = badge
        qualityBackground.layer?.cornerRadius = badge.height / 2
        quality.frame = badge.insetBy(dx: 6, dy: 2)
        let thickness = MacCapsuleSlider.thickness
        liveTrack.frame = CGRect(x: 0, y: (MacCapsuleSlider.height - thickness) / 2, width: width, height: thickness)
        liveTrack.layer?.cornerRadius = thickness / 2
        let liveSize = liveLabel.intrinsicContentSize
        let liveWidth = 7 + 6 + liveSize.width
        liveDot.frame = CGRect(x: (width - liveWidth) / 2, y: rowY + 6.5, width: 7, height: 7)
        liveDot.layer?.cornerRadius = 3.5
        liveLabel.frame = CGRect(x: liveDot.frame.maxX + 6, y: rowY + (20 - liveSize.height) / 2, width: liveSize.width, height: liveSize.height)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { !isRadio }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { context.t("player.tooltips.progress") }
    override func accessibilityValue() -> Any? {
        let clock = peek { context.player.clock }
        return "\(Formatters.clock(clock.position())) / \(Formatters.clock(clock.duration))"
    }

    override func accessibilityPerformIncrement() -> Bool { step(by: PlaybackDisplay.accessibilityStep) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -PlaybackDisplay.accessibilityStep) }

    private func step(by seconds: TimeInterval) -> Bool {
        let clock = peek { context.player.clock }
        guard clock.duration > 0 else { return false }
        seek(to: min(max(clock.position() + seconds, 0), clock.duration))
        return true
    }
}

// MARK: - Volume

/// The app's volume, or the controlled device's.
final class MacVolumeView: NSView {
    private let context: AppContext
    private let slider = MacCapsuleSlider()
    private let low = MacSymbolView()
    private let high = MacSymbolView()
    private var dragValue: Double?
    private var lastSent: Double?
    private var isEditing = false
    private var settleTask: Task<Void, Never>?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        wantsLayer = true
        let size = PlatformFont.text(.footnote).pointSize
        low.image = MacSymbol.image("speaker.fill", size: size)
        high.image = MacSymbol.image("speaker.wave.3.fill", size: size)
        for image in [low, high] {
            image.contentTintColor = .white.withAlphaComponent(0.6)
            image.setAccessibilityElement(false)
            addSubview(image)
        }
        addSubview(slider)
        slider.onChange = { [weak self] value in self?.dragged(to: value) }
        slider.onEnd = { [weak self] in self?.endDrag() }
        let player = context.player
        observe { [weak self] in
            let volume = player.volume
            guard let self, self.dragValue == nil else { return }
            self.slider.value = volume
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private func dragged(to value: Double) {
        isEditing = true
        settleTask?.cancel()
        dragValue = value
        slider.value = value
        // A drag sends no remote command for every movement; the trailing
        // update sends the exact value.
        let current = peek { context.player.volume }
        if VolumeSendPolicy.shouldSend(value, lastSent: lastSent, current: current) {
            send(value)
        }
    }

    private func endDrag() {
        isEditing = false
        settle()
    }

    private func settle() {
        settleTask?.cancel()
        guard let value = dragValue else { return }
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(VolumeSendPolicy.trailingDelay))
            guard !Task.isCancelled, let self else { return }
            if lastSent != value { send(value) }
            // The chosen value stays through a remote device's delayed echo.
            try? await Task.sleep(for: .seconds(VolumeSendPolicy.echoHold))
            guard !Task.isCancelled else { return }
            dragValue = nil
            lastSent = nil
            slider.value = peek { context.player.volume }
        }
    }

    private func send(_ value: Double) {
        lastSent = value
        context.player.setVolume(value)
    }

    override func layout() {
        super.layout()
        let lowSize = low.intrinsicContentSize
        let highSize = high.intrinsicContentSize
        low.frame = CGRect(x: 0, y: (bounds.height - lowSize.height) / 2, width: lowSize.width, height: lowSize.height)
        high.frame = CGRect(
            x: bounds.width - highSize.width, y: (bounds.height - highSize.height) / 2,
            width: highSize.width, height: highSize.height
        )
        slider.frame = CGRect(
            x: low.frame.maxX + 12, y: (bounds.height - MacCapsuleSlider.height) / 2,
            width: max(high.frame.minX - 12 - low.frame.maxX - 12, 0), height: MacCapsuleSlider.height
        )
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { context.t("native.player.volume") }
    override func accessibilityValue() -> Any? {
        let value = dragValue ?? peek { context.player.volume }
        return "\(Int((value * 100).rounded()))%"
    }

    override func accessibilityPerformIncrement() -> Bool { step(by: VolumeSendPolicy.accessibilityStep) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -VolumeSendPolicy.accessibilityStep) }

    private func step(by amount: Double) -> Bool {
        let value = min(max((dragValue ?? peek { context.player.volume }) + amount, 0), 1)
        dragValue = value
        slider.value = value
        send(value)
        settle()
        return true
    }
}

// MARK: - Mini progress

/// The floating bar's thin progress line under the song, on the selected
/// device's clock. Expanded, it is a scrubber with the time played and the
/// time left above it; a click or a drag seeks on release.
final class MacMiniProgressView: NSView {
    private let context: AppContext
    private let scale: CGFloat
    private let times = NSView()
    private let elapsed: NSTextField
    private let remaining: NSTextField
    private let track = MacFillView()
    private let fill = MacFillView()
    private var dragProgress: Double?
    private var pending: PendingSeek?
    private lazy var ticker = MacTicker(interval: 0.1) { [weak self] in self?.refresh() }

    /// The scrubber with its times, rather than the thin line.
    private(set) var isExpanded = false
    /// The bar shows and Now Playing does not cover it.
    var isActive = false {
        didSet { if isActive != oldValue { updateTicking() } }
    }

    /// A drag on the scrubber began or ended.
    var onScrubbingChange: ((Bool) -> Void)?

    /// `scale` is the bar's: the line, the scrubber and the times shrink
    /// with it.
    init(context: AppContext, scale: CGFloat = 1) {
        self.context = context
        self.scale = scale
        elapsed = MacLabel.make(font: Self.font(scale: scale))
        remaining = MacLabel.make(font: Self.font(scale: scale))
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(times)
        times.wantsLayer = true
        times.addSubview(elapsed)
        times.addSubview(remaining)
        remaining.alignment = .right
        times.layer?.opacity = 0
        addSubview(track)
        track.addSubview(fill)
        track.wantsLayer = true
        track.layer?.masksToBounds = true
        applyColors()
        let player = context.player
        observe { [weak self] in
            let clock = player.clock
            _ = player.currentSong?.id
            _ = player.target
            self?.clockChanged(clock)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The line's room under the cover, or the expanded scrubber's with
    /// its times.
    static func height(isExpanded: Bool, scale: CGFloat = 1) -> CGFloat {
        let below = (PlayerBarLayout.height - PlayerBarLayout.artworkSide) / 2 * scale
        return isExpanded ? PlayerBarLayout.scrubberHeight * scale + timesHeight(scale: scale) : below
    }

    private static func font(scale: CGFloat) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: PlatformFont.text(.caption).pointSize * scale, weight: .medium)
    }

    private static func timesHeight(scale: CGFloat) -> CGFloat {
        ceil(font(scale: scale).boundingRectForFont.height)
    }

    private var scrubberHeight: CGFloat { PlayerBarLayout.scrubberHeight * scale }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        let reduceMotion = MacAnimation.reduceMotion
        let timing: MacAnimation = animated
            ? .easeInOut(PlayerBarHoverTarget.duration(reduceMotion: reduceMotion))
            : .none
        times.layer?.animate("opacity", to: Float(expanded ? 1 : 0), timing)
        layoutTrack(timing: timing)
    }

    private func clockChanged(_ clock: PlaybackClock) {
        updateTicking()
        refresh()
    }

    private func updateTicking() {
        let rate = peek { context.player.clock.rate }
        ticker.setRunning(isActive && rate != 0 && dragProgress == nil)
    }

    private func refresh() {
        let (clock, isPlaying, songID) = peek {
            (context.player.clock, context.player.isPlaying, context.player.currentSong?.id)
        }
        if pending?.follow(clock, isPlaying: isPlaying, songID: songID) == false { pending = nil }
        let position = PlaybackDisplay.position(clock: clock, dragProgress: dragProgress, pending: pending)
        let values = PlaybackDisplay.times(position: position, duration: clock.duration)
        elapsed.stringValue = Formatters.clock(values.elapsed)
        remaining.stringValue = "\u{2212}\(Formatters.clock(values.remaining))"
        progress = PlaybackDisplay.progress(position: position, duration: clock.duration)
        layoutFill(timing: .none)
    }

    private var progress: Double = 0

    override func layout() {
        super.layout()
        let height = Self.timesHeight(scale: scale)
        times.frame = CGRect(x: 0, y: bounds.height - scrubberHeight - height, width: bounds.width, height: height)
        elapsed.frame = CGRect(x: 0, y: 0, width: bounds.width / 2, height: height)
        remaining.frame = CGRect(x: bounds.width / 2, y: 0, width: bounds.width / 2, height: height)
        layoutTrack(timing: .none)
    }

    /// The track: 2 points centered in the line's room, or 8 in the
    /// scrubber's 24 at the bottom, at the bar's scale.
    private func trackFrame(expanded: Bool) -> CGRect {
        let room = expanded ? scrubberHeight : Self.height(isExpanded: false, scale: scale)
        let thickness: CGFloat = (expanded ? 8 : 2) * scale
        return CGRect(x: 0, y: bounds.height - room + (room - thickness) / 2, width: bounds.width, height: thickness)
    }

    /// Expanding or collapsing moves everything together, as the SwiftUI
    /// bar's implicit animation did: the track's place, thickness and corner,
    /// the played part's thickness, and both colors.
    private func layoutTrack(timing: MacAnimation) {
        guard let layer = track.layer else { return }
        let frame = trackFrame(expanded: isExpanded)
        move(track, to: frame, timing)
        if case .none = timing {
            // A layout pass leaves a running change to finish.
            CALayer.performWithoutAnimation { layer.cornerRadius = frame.height / 2 }
        } else {
            layer.animate("cornerRadius", to: frame.height / 2, timing)
        }
        applyColors(timing)
        layoutFill(timing: timing)
    }

    private func layoutFill(timing: MacAnimation) {
        let size = trackFrame(expanded: isExpanded).size
        move(fill, to: CGRect(x: 0, y: 0, width: size.width * CGFloat(progress), height: size.height), timing)
    }

    /// Puts `view` at `frame`, moving its layer there over `timing` from
    /// where it shows now. Without a timing it only sets the frame, which
    /// leaves a running move to finish.
    private func move(_ view: NSView, to frame: CGRect, _ timing: MacAnimation) {
        guard case .none = timing else {
            guard let layer = view.layer else {
                view.frame = frame
                return
            }
            let shown = layer.presentation() ?? layer
            let position = shown.position
            let bounds = shown.bounds
            view.frame = frame
            layer.animate("position", to: NSValue(point: layer.position), timing, from: NSValue(point: position))
            layer.animate("bounds", to: NSValue(rect: layer.bounds), timing, from: NSValue(rect: bounds))
            return
        }
        view.frame = frame
    }

    private func applyColors(_ timing: MacAnimation = .none) {
        track.setFill(.labelColor.withAlphaComponent(isExpanded ? 0.22 : 0.16), timing)
        fill.setFill(.labelColor.withAlphaComponent(isExpanded ? 0.9 : 0.65), timing)
        elapsed.textColor = .labelColor
        remaining.textColor = .labelColor
    }

    // MARK: Scrubbing

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isExpanded else { return nil }
        let local = convert(point, from: superview)
        let area = CGRect(x: 0, y: bounds.height - scrubberHeight, width: bounds.width, height: scrubberHeight)
        return area.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isExpanded, let window else { return }
        let duration = peek { context.player.clock.duration }
        guard duration > 0 else { return }
        onScrubbingChange?(true)
        report(event)
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            report(event)
            if event.type == .leftMouseUp { stop.pointee = true }
        }
        if let dragProgress {
            pending = PendingSeek(
                position: dragProgress * duration, songID: peek { context.player.currentSong?.id }
            )
            context.player.seek(to: dragProgress * duration)
        }
        dragProgress = nil
        onScrubbingChange?(false)
        updateTicking()
        refresh()
    }

    private func report(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        dragProgress = min(max(Double(point.x / max(bounds.width, 1)), 0), 1)
        updateTicking()
        refresh()
    }

    /// A new song or device starts afresh.
    func reset() {
        dragProgress = nil
        pending = nil
        refresh()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { context.t("player.tooltips.progress") }
    override func accessibilityValue() -> Any? {
        let clock = peek { context.player.clock }
        return "\(Formatters.clock(clock.position())) / \(Formatters.clock(clock.duration))"
    }

    override func accessibilityPerformIncrement() -> Bool { step(by: PlaybackDisplay.accessibilityStep) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -PlaybackDisplay.accessibilityStep) }

    private func step(by seconds: TimeInterval) -> Bool {
        let clock = peek { context.player.clock }
        guard clock.duration > 0 else { return false }
        let position = min(max(clock.position() + seconds, 0), clock.duration)
        pending = PendingSeek(position: position, songID: peek { context.player.currentSong?.id })
        context.player.seek(to: position)
        return true
    }
}

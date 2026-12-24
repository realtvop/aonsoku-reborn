import AVKit
import AonsokuKit
import SliderControl
import UIKit

// The player's buttons and sliders: the transport, Shuffle and Repeat, the
// heart, the route picker, and the progress and volume sliders from the
// SliderControl package.

// MARK: - Buttons

/// A symbol button with one of the player's press looks. It reports its
/// own frame for hit testing only; the symbol is drawn by an image view so
/// a press can dim and shrink it without moving the button.
class PlayerSymbolButton: UIButton {
    enum Look {
        /// The transport: a faint circle lights behind the symbol and it
        /// shrinks to 86%.
        case transport
        /// Dims to 60% while pressed.
        case feedback
        /// The iPad bar: dims to 55% and shrinks while pressed, 35% while
        /// disabled.
        case bar(pressedScale: CGFloat)
    }

    let symbolView = UIImageView()
    private let pressCircle = UIView()
    private let look: Look
    private var symbolConfiguration: UIImage.SymbolConfiguration
    private(set) var symbolName: String?
    /// The disabled look of the transport, which dims as a group.
    var disabledAlpha: CGFloat = 1
    /// Moves the symbol off the button's center, as the play triangle's
    /// visual center sits right of its frame's.
    var symbolOffset: CGPoint = .zero {
        didSet { if symbolOffset != oldValue { setNeedsLayout() } }
    }

    init(symbol: String?, configuration: UIImage.SymbolConfiguration, look: Look, tint: UIColor = .white) {
        self.look = look
        self.symbolConfiguration = configuration
        super.init(frame: .zero)
        backgroundColor = .clear
        pressCircle.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        pressCircle.alpha = 0
        pressCircle.isUserInteractionEnabled = false
        if case .transport = look { addSubview(pressCircle) }
        symbolView.contentMode = .center
        symbolView.tintColor = tint
        symbolView.isUserInteractionEnabled = false
        addSubview(symbolView)
        setSymbol(symbol)
        isPointerInteractionEnabled = true
        pointerStyleProvider = { button, _, _ in
            let side = min(button.bounds.width, button.bounds.height)
            let circle = CGRect(
                x: button.bounds.midX - side / 2, y: button.bounds.midY - side / 2, width: side, height: side
            )
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(ovalIn: circle)
            return UIPointerStyle(effect: .highlight(UITargetedPreview(view: button, parameters: parameters)))
        }
        updateLook(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setSymbol(_ name: String?, configuration: UIImage.SymbolConfiguration? = nil) {
        if let configuration { symbolConfiguration = configuration }
        guard name != symbolName || configuration != nil else { return }
        symbolName = name
        symbolView.image = name.flatMap { UIImage(systemName: $0, withConfiguration: self.symbolConfiguration) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        symbolView.bounds = bounds
        symbolView.center = CGPoint(x: bounds.midX + symbolOffset.x, y: bounds.midY + symbolOffset.y)
        let side = min(bounds.width, bounds.height)
        pressCircle.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        pressCircle.center = CGPoint(x: bounds.midX, y: bounds.midY)
        pressCircle.layer.cornerRadius = side / 2
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { updateLook(animated: true) } }
    }

    override var isEnabled: Bool {
        didSet { if isEnabled != oldValue { updateLook(animated: false) } }
    }

    func updateLook(animated: Bool) {
        let pressed = isHighlighted
        let apply: () -> Void
        switch look {
        case .transport:
            apply = {
                self.pressCircle.alpha = pressed ? 1 : 0
                let scale: CGFloat = pressed ? 0.86 : 1
                self.symbolView.transform = CGAffineTransform(scaleX: scale, y: scale)
                self.pressCircle.transform = self.symbolView.transform
                self.alpha = self.isEnabled ? 1 : self.disabledAlpha
            }
        case .feedback:
            apply = { self.symbolView.alpha = pressed ? 0.6 : (self.isEnabled ? 1 : 0.35) }
        case let .bar(pressedScale):
            apply = {
                self.symbolView.alpha = self.isEnabled ? (pressed ? 0.55 : 1) : 0.35
                let scale = pressed ? pressedScale : 1
                self.symbolView.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
        if animated, case .feedback = look {
            apply()
        } else if animated {
            UIView.animate(PlayerMotion.press, animations: apply)
        } else {
            apply()
        }
    }
}

/// The current song's heart: red and filled while it is a favorite, a
/// light tap of feedback when it changes. A source's song that is not in the
/// library has Add to Library here (`PlayerHeartSlot`).
final class PlayerFavoriteButton: PlayerSymbolButton {
    private let context: AppContext
    private let tintWhenOff: UIColor
    private let ring = PlayerProgressRing()
    private let ringDiameter: CGFloat
    private var shownSongId: String?
    private var isFavorite = false

    init(context: AppContext, pointSize: CGFloat, look: Look, tint: UIColor) {
        self.context = context
        tintWhenOff = tint
        ringDiameter = pointSize
        super.init(
            symbol: "heart",
            configuration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold),
            look: look, tint: tint
        )
        layer.addSublayer(ring)
        addAction(UIAction { [weak self] _ in self?.press() }, for: .primaryActionTriggered)
        observe { [weak self] in self?.follow() }
    }

    private func follow() {
        let songId = context.player.currentSong?.id
        guard let slot = PlayerHeartSlot(context.player.currentSong, context: context) else { return }
        let changed = songId == shownSongId && slot.isFavorite != isFavorite
        shownSongId = songId
        isFavorite = slot.isFavorite
        setSymbol(slot.symbol)
        // Its alpha belongs to the press look, so the color dims it.
        symbolView.tintColor = slot.isDimmed ? tintWhenOff.withAlphaComponent(0.5) : slot.tint ?? tintWhenOff
        ring.show(slot.progress, color: tintWhenOff.resolvedColor(with: traitCollection).cgColor)
        let label = slot.label(context.t)
        accessibilityLabel = label
        toolTip = label
        // A press while it is being added offers to stop it.
        if slot.stop == nil {
            menu = nil
        } else if menu == nil {
            menu = UIMenu(children: [UIAction(
                title: context.t("companion.add.cancel"), image: UIImage(systemName: "stop.circle"),
                attributes: .destructive
            ) { [weak self] _ in self?.slot?.stop?() }])
        }
        showsMenuAsPrimaryAction = menu != nil
        if changed {
            context.haptic(.lightImpact)
            if #available(iOS 17, *) {
                symbolView.addSymbolEffect(.bounce)
            }
        }
    }

    private var slot: PlayerHeartSlot? {
        peek { PlayerHeartSlot(context.player.currentSong, context: context) }
    }

    private func press() {
        peek { slot?.press(context) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.place(at: CGPoint(x: bounds.midX, y: bounds.midY), diameter: ringDiameter)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        ring.show(slot?.progress, color: tintWhenOff.resolvedColor(with: traitCollection).cgColor)
    }
}

/// Shuffle or Repeat: secondary while off, the theme's primary color with a
/// dot beneath while on, as in the web player.
final class PlayerModeButton: UIButton {
    enum Mode { case shuffle, `repeat` }

    private let context: AppContext
    private let mode: Mode
    private let icon = UIImageView()
    private let dot = UIView()
    private let symbolSize: CGFloat
    private let dotSize: CGFloat
    private let dotOffsetY: CGFloat
    private let offColor: UIColor
    private var isOn: Bool?
    private var symbol: String?

    init(
        context: AppContext, mode: Mode, symbolSize: CGFloat = 15, dotSize: CGFloat = 4,
        dotOffsetY: CGFloat = -6, offColor: UIColor = .secondaryLabel
    ) {
        self.context = context
        self.mode = mode
        self.symbolSize = symbolSize
        self.dotSize = dotSize
        self.dotOffsetY = dotOffsetY
        self.offColor = offColor
        super.init(frame: .zero)
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        dot.backgroundColor = .theme(.primary)
        dot.isUserInteractionEnabled = false
        dot.alpha = 0
        addSubview(dot)
        isPointerInteractionEnabled = true
        addAction(UIAction { [weak self] _ in self?.tap() }, for: .primaryActionTriggered)
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = bounds
        dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        dot.layer.cornerRadius = dotSize / 2
        dot.center = CGPoint(x: bounds.midX, y: bounds.maxY - dotSize / 2 + dotOffsetY)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let pressed = isHighlighted
            UIView.animate(PlayerMotion.press) {
                self.icon.alpha = pressed ? 0.55 : 1
                self.icon.transform = pressed ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity
            }
        }
    }

    private func tap() {
        context.haptic(.selection)
        switch mode {
        case .shuffle: context.player.toggleShuffle()
        case .repeat: context.player.cycleRepeat()
        }
    }

    private func follow() {
        let player = context.player
        let on: Bool
        let name: String
        let hintKey: String
        switch mode {
        case .shuffle:
            on = player.isShuffleActive
            name = "shuffle"
            hintKey = on ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable"
        case .repeat:
            on = player.repeatMode != .off
            name = player.repeatMode == .one ? "repeat.1" : "repeat"
            hintKey = switch player.repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
        }
        let isRadio = player.isRadio
        isEnabled = !isRadio
        alpha = isRadio ? 0.35 : 1
        let t = context.t
        accessibilityLabel = t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat")
        accessibilityHint = t(hintKey)
        toolTip = t(hintKey)
        accessibilityTraits = on ? [.button, .selected] : .button
        let animated = isOn != nil && (isOn != on || symbol != name) && window != nil
        isOn = on
        symbol = name
        let apply = {
            self.icon.image = UIImage(
                systemName: name,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: self.symbolSize, weight: .semibold)
            )
            self.icon.tintColor = on ? .theme(.primary) : self.offColor
            self.dot.alpha = on ? 1 : 0
        }
        if animated {
            UIView.transition(
                with: self, duration: PlayerMotion.toggleDuration,
                options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        } else {
            apply()
        }
    }
}

/// Previous, Play/Pause and Next as large white symbols that light a circle
/// while pressed, with Shuffle and Repeat at the ends in the wide layout.
final class TransportControlsView: UIView {
    private let context: AppContext
    private let scale: CGFloat
    private let previousButton: PlayerSymbolButton
    private let playButton: PlayerSymbolButton
    private let nextButton: PlayerSymbolButton
    private let shuffle: PlayerModeButton
    private let repeatButton: PlayerModeButton

    /// Shuffle and Repeat at the ends, as the wide layout has them.
    var showsModeButtons: Bool {
        didSet {
            guard showsModeButtons != oldValue else { return }
            shuffle.isHidden = !showsModeButtons
            repeatButton.isHidden = !showsModeButtons
            setNeedsLayout()
        }
    }

    init(context: AppContext, scale: CGFloat, showsModeButtons: Bool) {
        self.context = context
        self.scale = scale
        self.showsModeButtons = showsModeButtons
        let t = context.t
        previousButton = Self.button(symbol: "backward.fill", size: 28 * scale)
        playButton = Self.button(symbol: "play.fill", size: 42 * scale)
        nextButton = Self.button(symbol: "forward.fill", size: 28 * scale)
        shuffle = PlayerModeButton(context: context, mode: .shuffle)
        repeatButton = PlayerModeButton(context: context, mode: .repeat)
        super.init(frame: .zero)
        for view: UIView in [shuffle, previousButton, playButton, nextButton, repeatButton] {
            addSubview(view)
        }
        shuffle.isHidden = !showsModeButtons
        repeatButton.isHidden = !showsModeButtons
        previousButton.accessibilityLabel = t("player.tooltips.previous")
        previousButton.toolTip = previousButton.accessibilityLabel
        nextButton.accessibilityLabel = t("player.tooltips.next")
        nextButton.toolTip = nextButton.accessibilityLabel
        let player = context.player
        previousButton.addAction(UIAction { _ in player.previous() }, for: .primaryActionTriggered)
        playButton.addAction(UIAction { _ in player.togglePlayPause() }, for: .primaryActionTriggered)
        nextButton.addAction(UIAction { _ in player.next() }, for: .primaryActionTriggered)
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func button(symbol: String, size: CGFloat) -> PlayerSymbolButton {
        let button = PlayerSymbolButton(
            symbol: symbol, configuration: UIImage.SymbolConfiguration(pointSize: size), look: .transport
        )
        button.disabledAlpha = 1
        return button
    }

    private var largeSide: CGFloat { max(42 * scale * 1.9, 44) }
    private var smallSide: CGFloat { max(28 * scale * 1.9, 44) }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: largeSide)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: largeSide)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Equal space around the buttons, as SwiftUI's spacers give it.
        var items: [(UIView, CGFloat)] = []
        if showsModeButtons { items.append((shuffle, 44)) }
        items += [(previousButton, smallSide), (playButton, largeSide), (nextButton, smallSide)]
        if showsModeButtons { items.append((repeatButton, 44)) }
        let total = items.reduce(0) { $0 + $1.1 }
        let gaps: CGFloat = 4
        let gap = max((bounds.width - total) / gaps, 0)
        var x: CGFloat = showsModeButtons ? 0 : gap
        for (view, side) in items {
            let height = view is PlayerModeButton ? 44 : side
            view.frame = CGRect(x: x, y: bounds.midY - height / 2, width: side, height: height)
            x += side + gap
        }
    }

    private func follow() {
        let player = context.player
        let isPlaying = player.isPlaying
        playButton.setSymbol(isPlaying ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = context.t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play")
        playButton.toolTip = playButton.accessibilityLabel
        let hasMedia = player.hasMedia
        for button in [previousButton, playButton, nextButton] { button.isEnabled = hasMedia }
        let alpha: CGFloat = hasMedia ? 1 : 0.4
        for button in [previousButton, playButton, nextButton] { button.alpha = alpha }
    }
}

/// The system AirPlay and Bluetooth route picker in white.
final class AudioRouteButton: UIView {
    private let picker = AVRoutePickerView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.tintColor = UIColor.white.withAlphaComponent(0.65)
        picker.activeTintColor = .white
        picker.prioritizesVideoDevices = false
        picker.backgroundColor = .clear
        addSubview(picker)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picker.frame = bounds
    }
}

// MARK: - Sliders

/// Slider haptics at the ends of the track, only when playback haptics are
/// on.
nonisolated final class PlayerSliderFeedback: SliderFeedbackGenerator {
    private let isEnabled: @MainActor () -> Bool
    private let generator: UIImpactFeedbackGenerator

    @MainActor
    init(settings: SettingsStore) {
        isEnabled = { peek { settings.settings.playback.hapticFeedback } }
        generator = UIImpactFeedbackGenerator(style: .light)
    }

    func preapre() {
        MainActor.assumeIsolated { if isEnabled() { generator.prepare() } }
    }

    func generateMinimumValueFeedback() {
        MainActor.assumeIsolated { if isEnabled() { generator.impactOccurred(intensity: 0.75) } }
    }

    func generateMaximumValueFeedback() {
        MainActor.assumeIsolated { if isEnabled() { generator.impactOccurred(intensity: 1) } }
    }
}

extension SliderControl {
    /// The full player's white track and fill.
    func applyPlayerColors() {
        defaultTrackColor = UIColor.white.withAlphaComponent(0.22)
        enlargedTrackColor = UIColor.white.withAlphaComponent(0.22)
        defaultProgressColor = UIColor.white.withAlphaComponent(0.8)
        enlargedProgressColor = .white
    }
}

/// The position in the song: a bar to drag, the time played and the time
/// left, and the audio quality between them. It seeks when the finger
/// lifts. Radio shows that it is live.
final class PlaybackScrubberView: UIView {
    private let context: AppContext
    private let control = ProgressSliderControl()
    private let quality = QualityBadge()
    private let stripes = BufferingStripesView()
    private let live = UIView()
    private let liveBar = UIView()
    private let liveLabel = UILabel()
    private let liveDot = UIView()
    private var dragProgress: Double?
    private var pendingSeek: PendingSeek?
    private var timer: Timer?
    private var bufferingTask: Task<Void, Never>?
    private var hasWaited = false
    private var isRadio = false
    private var lastPosition: TimeInterval = 0
    private var lastDuration: TimeInterval = 0

    /// The frame that takes the slider's touches, for the dismiss pan.
    var touchFrame: CGRect { isRadio ? .zero : bounds }

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        control.slider.applyPlayerColors()
        control.slider.feedbackGenerator = PlayerSliderFeedback(settings: context.settings)
        control.centerAccessoryView = quality
        control.slider.addTarget(self, action: #selector(editingBegan), for: .editingDidBegin)
        control.slider.addTarget(self, action: #selector(valueChanged), for: .valueChanged)
        control.slider.addTarget(self, action: #selector(editingEnded), for: .editingDidEnd)
        addSubview(control)
        stripes.isUserInteractionEnabled = false
        stripes.translatesAutoresizingMaskIntoConstraints = false
        control.slider.addSubview(stripes)
        // The slider lays out its track after this view, so a frame set here
        // would keep the track's previous width.
        let track = control.slider.trackLayoutGuide
        NSLayoutConstraint.activate([
            stripes.topAnchor.constraint(equalTo: track.topAnchor),
            stripes.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            stripes.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            stripes.trailingAnchor.constraint(equalTo: track.trailingAnchor),
        ])

        live.isHidden = true
        liveBar.backgroundColor = UIColor.white.withAlphaComponent(0.8)
        liveBar.alpha = 0.35
        liveBar.layer.cornerRadius = 3.5
        live.addSubview(liveBar)
        liveDot.backgroundColor = .systemRed
        liveDot.layer.cornerRadius = 3.5
        live.addSubview(liveDot)
        liveLabel.font = PlatformFont.text(.caption, weight: .semibold)
        liveLabel.textColor = UIColor.white.withAlphaComponent(0.6)
        liveLabel.adjustsFontForContentSizeCategory = true
        live.addSubview(liveLabel)
        addSubview(live)

        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        observe { [weak self] in self?.follow() }
        observe { [weak self] in self?.followBuffering() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        timer?.invalidate()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        if isRadio {
            return CGSize(width: size.width, height: 24 + 6 + ceil(liveLabel.font.lineHeight))
        }
        let height = control.systemLayoutSizeFitting(
            CGSize(width: size.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height
        return CGSize(width: size.width, height: max(height, 44))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        control.frame = bounds
        live.frame = bounds
        liveBar.frame = CGRect(x: 0, y: 12 - 3.5, width: bounds.width, height: 7)
        let labelSize = liveLabel.sizeThatFits(CGSize(width: bounds.width, height: 100))
        let rowWidth = 7 + 6 + labelSize.width
        let rowY = 24 + 6
        liveDot.frame = CGRect(
            x: bounds.midX - rowWidth / 2, y: CGFloat(rowY) + (labelSize.height - 7) / 2, width: 7, height: 7
        )
        liveLabel.frame = CGRect(
            x: liveDot.frame.maxX + 6, y: CGFloat(rowY), width: labelSize.width, height: labelSize.height
        )
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateTimer()
    }

    private var currentProgress: Double {
        PlaybackDisplay.progress(position: lastPosition, duration: lastDuration)
    }

    private func follow() {
        let player = context.player
        let radio = player.isRadio
        // Tracks the clock, which refresh() only peeks at.
        _ = player.clock
        let song = player.currentSong
        if radio != isRadio {
            isRadio = radio
            control.isHidden = radio
            live.isHidden = !radio
            invalidateIntrinsicContentSize()
            superview?.setNeedsLayout()
        }
        liveLabel.text = context.t("radios.label").uppercased()
        let text = song.flatMap { Formatters.quality(of: $0) }
        quality.text = text
        refresh()
        updateTimer()
    }

    private func followBuffering() {
        let buffering = BufferingStripeModel.isBuffering(context.player)
        bufferingTask?.cancel()
        hasWaited = false
        updateStripes()
        guard buffering else { return }
        bufferingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(BufferingStripeModel.delay * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.hasWaited = true
            self.updateStripes()
        }
    }

    private func updateStripes() {
        let shown = hasWaited && BufferingStripeModel.isBuffering(peek { context.player }) && dragProgress == nil
        stripes.setShown(shown)
    }

    /// Ten times a second while the song plays and nothing is dragged.
    private func updateTimer() {
        let playing = peek { context.player.clock.rate != 0 } && !isRadio
        let wanted = window != nil && playing && dragProgress == nil
        if wanted, timer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wanted {
            timer?.invalidate()
            timer = nil
        }
    }

    private func refresh() {
        guard !isRadio else { return }
        let (clock, isPlaying, songID) = peek {
            (context.player.clock, context.player.isPlaying, context.player.currentSong?.id)
        }
        if pendingSeek?.follow(clock, isPlaying: isPlaying, songID: songID) == false {
            pendingSeek = nil
        }
        let position = PlaybackDisplay.position(clock: clock, dragProgress: dragProgress, pending: pendingSeek)
        lastPosition = position
        lastDuration = clock.duration
        let times = PlaybackDisplay.times(position: position, duration: clock.duration)
        control.leadingText = Formatters.clock(times.elapsed)
        control.trailingText = "-\(Formatters.clock(times.remaining))"
        control.slider.isEnabled = clock.duration > 0
        if dragProgress == nil {
            control.slider.value = Float(PlaybackDisplay.progress(position: position, duration: clock.duration))
        }
        stripes.progress = currentProgress
        accessibilityLabel = context.t("player.tooltips.progress")
        accessibilityValue = "\(Formatters.clock(position)) / \(Formatters.clock(clock.duration))"
    }

    @objc private func editingBegan() {
        dragProgress = Double(control.slider.value)
        updateStripes()
        updateTimer()
    }

    @objc private func valueChanged() {
        // The control repeats its last value after the drag ends; only a
        // drag in progress moves the position.
        guard dragProgress != nil else { return }
        dragProgress = Double(control.slider.value)
        refresh()
    }

    @objc private func editingEnded() {
        let duration = peek { context.player.clock.duration }
        if let dragProgress, duration > 0 {
            seek(to: dragProgress * duration)
        }
        dragProgress = nil
        updateStripes()
        updateTimer()
        refresh()
    }

    private func seek(to position: TimeInterval) {
        pendingSeek = PendingSeek(position: position, songID: peek { context.player.currentSong?.id })
        context.player.seek(to: position)
    }

    override func accessibilityIncrement() { step(PlaybackDisplay.accessibilityStep) }
    override func accessibilityDecrement() { step(-PlaybackDisplay.accessibilityStep) }

    private func step(_ seconds: TimeInterval) {
        let duration = peek { context.player.clock.duration }
        guard duration > 0 else { return }
        seek(to: min(max(lastPosition + seconds, 0), duration))
        refresh()
    }
}

/// The audio quality between the scrubber's times.
private final class QualityBadge: UIView {
    private let label = UILabel()

    var text: String? {
        didSet {
            label.text = text
            isHidden = text == nil
            invalidateIntrinsicContentSize()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.12)
        label.font = PlatformFont.text(.caption2, weight: .semibold)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor.white.withAlphaComponent(0.6)
        label.numberOfLines = 1
        addSubview(label)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        let size = label.intrinsicContentSize
        return CGSize(width: ceil(size.width) + 12, height: ceil(size.height) + 4)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 2)
        layer.cornerRadius = bounds.height / 2
    }
}

/// The web player's buffering sign over the part of the track still to
/// play: light and dark bands at 45° moving toward the end, still under
/// Reduce Motion.
final class BufferingStripesView: UIView {
    private let clip = UIView()
    private let bands = CALayer()
    private let light = CAShapeLayer()
    private let dark = CAShapeLayer()
    private var isShown = false

    var progress: Double = 0 {
        didSet { if progress != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        clip.clipsToBounds = true
        addSubview(clip)
        light.fillColor = UIColor.white.withAlphaComponent(BufferingStripeModel.lightAlpha).cgColor
        dark.fillColor = UIColor.black.withAlphaComponent(BufferingStripeModel.darkAlpha).cgColor
        bands.addSublayer(dark)
        bands.addSublayer(light)
        clip.layer.addSublayer(bands)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown { startMoving() }
        UIView.animate(
            withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]
        ) {
            self.alpha = shown ? 1 : 0
        } completion: { _ in
            if !self.isShown { self.bands.removeAllAnimations() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let remaining = bounds.width * CGFloat(1 - min(max(progress, 0), 1))
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        clip.frame = CGRect(
            x: isRightToLeft ? 0 : bounds.width - remaining, y: 0, width: remaining, height: bounds.height
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let period = BufferingStripeModel.period
        let size = CGSize(width: bounds.width + period * 2, height: bounds.height)
        bands.frame = CGRect(
            x: -clip.frame.minX - period, y: 0, width: size.width, height: size.height
        )
        bands.transform = isRightToLeft ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        let paths = BufferingStripeModel.bands(size: size, phase: 0)
        light.path = path(paths.light)
        dark.path = path(paths.dark)
        CATransaction.commit()
        if isShown, bands.animation(forKey: "phase") == nil { startMoving() }
    }

    private func startMoving() {
        bands.removeAnimation(forKey: "phase")
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let animation = CABasicAnimation(keyPath: "sublayerTransform.translation.x")
        animation.fromValue = 0
        animation.toValue = BufferingStripeModel.period
        animation.duration = BufferingStripeModel.cycle
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        bands.add(animation, forKey: "phase")
    }

    private func path(_ polygons: [[CGPoint]]) -> CGPath {
        let path = CGMutablePath()
        for polygon in polygons where !polygon.isEmpty {
            path.addLines(between: polygon)
            path.closeSubpath()
        }
        return path
    }
}

/// The output volume, or the controlled device's. A drag sends whole-percent
/// steps, then the exact value 100ms after it stops, and keeps showing its
/// value through a remote device's delayed echo.
final class PlayerVolumeView: UIView {
    private static let volumeEaseDuration: CFTimeInterval = 0.18

    private let context: AppContext
    private let control = VolumeSliderControl()
    private var dragValue: Double?
    private var lastSentValue: Double?
    private var isEditing = false
    private var trailing: Task<Void, Never>?
    private var volumeEase: (start: CFTimeInterval, from: Float, to: Float)?
    private var volumeLink: PlayerFrameLink?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        control.slider.applyPlayerColors()
        control.slider.feedbackGenerator = PlayerSliderFeedback(settings: context.settings)
        control.slider.onEditingChanged = { [weak self] editing in self?.editingChanged(editing) }
        control.slider.addTarget(self, action: #selector(valueChanged), for: .valueChanged)
        addSubview(control)
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = context.t("native.player.volume")
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: 24)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        control.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if let volumeEase { control.slider.value = volumeEase.to }
            stopVolumeEase()
            volumeLink?.invalidate()
            volumeLink = nil
        }
    }

    private var shownValue: Double {
        dragValue ?? peek { context.player.volume }
    }

    private func follow() {
        let volume = context.player.volume
        let animate = context.router.isNowPlayingPresented && !context.player.target.isRemote
        accessibilityValue = (dragValue ?? volume).formatted(.percent.precision(.fractionLength(0)))
        guard !isEditing, dragValue == nil else { return }
        let from = control.slider.value
        let to = Float(volume)
        guard animate, window != nil, !UIAccessibility.isReduceMotionEnabled, from != to else {
            stopVolumeEase()
            control.slider.value = to
            return
        }
        guard volumeEase?.to != to else { return }
        volumeEase = (CACurrentMediaTime(), from, to)
        if volumeLink == nil {
            volumeLink = PlayerFrameLink(view: self) { [weak self] in self?.advanceVolumeEase() }
        }
        volumeLink?.isEnabled = true
    }

    private func advanceVolumeEase() {
        guard let ease = volumeEase else { return }
        let elapsed = CACurrentMediaTime() - ease.start
        if elapsed >= Self.volumeEaseDuration || UIAccessibility.isReduceMotionEnabled {
            control.slider.value = ease.to
            stopVolumeEase()
        } else {
            let remaining = Float(1 - elapsed / Self.volumeEaseDuration)
            let progress = 1 - remaining * remaining * remaining
            control.slider.value = ease.from + (ease.to - ease.from) * progress
        }
        control.slider.layoutIfNeeded()
    }

    private func stopVolumeEase() {
        volumeEase = nil
        volumeLink?.isEnabled = false
    }

    private func editingChanged(_ editing: Bool) {
        isEditing = editing
        if editing {
            trailing?.cancel()
            stopVolumeEase()
            if peek({ context.player.target.isRemote }) {
                dragValue = Double(control.slider.value)
            } else {
                dragValue = nil
                lastSentValue = nil
            }
        } else if dragValue != nil {
            scheduleTrailing()
        } else {
            DispatchQueue.main.async { [weak self] in self?.follow() }
        }
    }

    @objc private func valueChanged() {
        let value = Double(control.slider.value)
        guard isEditing || dragValue != nil else { return }
        dragValue = value
        accessibilityValue = value.formatted(.percent.precision(.fractionLength(0)))
        if VolumeSendPolicy.shouldSend(value, lastSent: lastSentValue, current: peek { context.player.volume }) {
            send(value)
        }
        if !isEditing { scheduleTrailing() }
    }

    /// Sends the exact value once the slider rests. A remote target also
    /// needs time to report its new volume.
    private func scheduleTrailing() {
        trailing?.cancel()
        guard dragValue != nil else { return }
        let target = peek { context.player.target }
        trailing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(VolumeSendPolicy.trailingDelay))
            guard !Task.isCancelled, let self, let value = self.dragValue else { return }
            if self.context.player.target == target {
                if self.lastSentValue != value { self.send(value) }
                if target.isRemote {
                    try? await Task.sleep(for: .seconds(VolumeSendPolicy.echoHold))
                    guard !Task.isCancelled else { return }
                }
            }
            self.dragValue = nil
            self.lastSentValue = nil
            self.follow()
        }
    }

    private func send(_ value: Double) {
        lastSentValue = value
        context.player.setVolume(value)
    }

    override func accessibilityIncrement() { step(VolumeSendPolicy.accessibilityStep) }
    override func accessibilityDecrement() { step(-VolumeSendPolicy.accessibilityStep) }

    private func step(_ amount: Double) {
        let value = min(max(shownValue + amount, 0), 1)
        stopVolumeEase()
        dragValue = value
        control.slider.value = Float(value)
        send(value)
        scheduleTrailing()
    }
}

// MARK: - Glass

@MainActor
enum PlayerGlass {
    /// Liquid Glass from iOS 26, the regular material before.
    static func make(interactive: Bool = false) -> UIVisualEffectView {
        if #available(iOS 26, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = interactive
            return UIVisualEffectView(effect: effect)
        }
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        view.clipsToBounds = true
        return view
    }

    /// Rounds `view`'s corners the way its effect needs.
    static func setCornerRadius(_ radius: CGFloat, of view: UIVisualEffectView) {
        if #available(iOS 26, *) {
            view.cornerConfiguration = .uniformCorners(radius: .fixed(Double(max(radius, 0))))
        } else {
            view.layer.cornerRadius = max(radius, 0)
            view.layer.cornerCurve = .continuous
        }
    }
}

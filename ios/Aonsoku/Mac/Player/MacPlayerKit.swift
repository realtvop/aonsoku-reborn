import AonsokuKit
import AppKit
import QuartzCore

// The AppKit player's building blocks: Core Animation timing after the
// shared `PlayerMotion` springs, symbol buttons, the glass pill and labels.

// MARK: - Animation

/// How a layer property moves to a new value.
enum MacAnimation {
    case none
    case spring(PlayerSpring, delay: Double = 0)
    case easeOut(Double, delay: Double = 0)
    case easeInOut(Double, delay: Double = 0)
    case linear(Double)
    /// A cubic Bézier timing curve, as SwiftUI's `timingCurve`.
    case curve(Float, Float, Float, Float, duration: Double, delay: Double = 0)

    init(_ timing: PlayerRevealTiming) {
        switch timing {
        case let .spring(spring, delay): self = .spring(spring, delay: delay)
        case let .easeOut(duration): self = .easeOut(duration, delay: 0)
        case let .easeInOut(duration, delay): self = .easeInOut(duration, delay: delay)
        case let .linear(duration): self = .linear(duration)
        }
    }

    /// The presentation spring, or Reduce Motion's short linear fade.
    static func presentation(reduceMotion: Bool) -> MacAnimation {
        reduceMotion ? .linear(PlayerMotion.reducedDuration) : .spring(PlayerMotion.presentation)
    }

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    fileprivate func animation(for keyPath: String) -> CABasicAnimation? {
        switch self {
        case .none:
            return nil
        case let .spring(spring, delay):
            let animation = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
            animation.keyPath = keyPath
            animation.duration = animation.settlingDuration
            return Self.delayed(animation, by: delay)
        case let .easeOut(duration, delay):
            return Self.basic(keyPath, duration, .easeOut, delay: delay)
        case let .easeInOut(duration, delay):
            return Self.basic(keyPath, duration, .easeInEaseOut, delay: delay)
        case let .linear(duration):
            return Self.basic(keyPath, duration, .linear, delay: 0)
        case let .curve(x1, y1, x2, y2, duration, delay):
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: x1, y1, x2, y2)
            return Self.delayed(animation, by: delay)
        }
    }

    private static func basic(
        _ keyPath: String, _ duration: Double, _ name: CAMediaTimingFunctionName, delay: Double
    ) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: name)
        return delayed(animation, by: delay)
    }

    private static func delayed(_ animation: CABasicAnimation, by delay: Double) -> CABasicAnimation {
        guard delay > 0 else { return animation }
        animation.beginTime = CACurrentMediaTime() + delay
        animation.fillMode = .backwards
        return animation
    }
}

extension CALayer {
    /// Sets `keyPath` to `value`, animating from what shows now or `from`.
    func animate(_ keyPath: String, to value: Any?, _ timing: MacAnimation, from start: Any? = nil) {
        let from = start ?? presentation()?.value(forKeyPath: keyPath) ?? self.value(forKeyPath: keyPath)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setValue(value, forKeyPath: keyPath)
        CATransaction.commit()
        guard let animation = timing.animation(for: keyPath) else {
            removeAnimation(forKey: keyPath)
            return
        }
        animation.fromValue = from
        animation.toValue = value
        add(animation, forKey: keyPath)
    }

    /// Blurs the layer by `radius`, animating from the blur that shows now.
    /// The filter is there only while the layer is blurred or unblurs: an
    /// idle Core Image filter still renders the layer offscreen every frame.
    /// The view drawing the layer sets `layerUsesCoreImageFilters`.
    func animateBlur(to radius: CGFloat, _ timing: MacAnimation) {
        let current = (presentation() ?? self).value(forKeyPath: "filters.blur.inputRadius") as? CGFloat
        if radius <= 0, (current ?? 0) <= 0 {
            removeAnimation(forKey: "filters.blur.inputRadius")
            if filters != nil { CALayer.performWithoutAnimation { filters = nil } }
            return
        }
        if current == nil {
            let filter = CIFilter(name: "CIGaussianBlur") ?? CIFilter()
            filter.name = "blur"
            filter.setValue(0, forKey: kCIInputRadiusKey)
            CALayer.performWithoutAnimation { filters = [filter] }
        }
        CATransaction.begin()
        if radius <= 0 {
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, animation(forKey: "filters.blur.inputRadius") == nil,
                      (value(forKeyPath: "filters.blur.inputRadius") as? CGFloat ?? 0) <= 0 else { return }
                CALayer.performWithoutAnimation { self.filters = nil }
            }
        }
        animate("filters.blur.inputRadius", to: radius, timing)
        CATransaction.commit()
    }

    /// Sets properties without the implicit animation.
    static func performWithoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    /// A transform that moves by `offset` and scales by `scale` about
    /// `unitPoint` of the layer's bounds, whatever its anchor point.
    func transform(offset: CGPoint = .zero, scale: CGFloat = 1, about unitPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CATransform3D {
        let pivot = CGPoint(
            x: (unitPoint.x - anchorPoint.x) * bounds.width,
            y: (unitPoint.y - anchorPoint.y) * bounds.height
        )
        var transform = CATransform3DMakeTranslation(offset.x + pivot.x, offset.y + pivot.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -pivot.x, -pivot.y, 0)
    }

    /// Animates a move by `offset`, a scale about `unitPoint` and the opacity.
    func animate(
        offset: CGPoint = .zero, scale: CGFloat = 1, about unitPoint: CGPoint = CGPoint(x: 0.5, y: 0.5),
        opacity: Float, _ timing: MacAnimation
    ) {
        animate("transform", to: NSValue(caTransform3D: transform(offset: offset, scale: scale, about: unitPoint)), timing)
        animate("opacity", to: opacity, timing)
    }
}

extension NSView {
    /// The view's color resolved in its own appearance.
    func resolved(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }
}

// MARK: - Symbols

enum MacSymbol {
    static func image(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

// MARK: - Buttons

/// A symbol that acts as a button, pressed as the SwiftUI button it stands
/// for was: dimming and shrinking a little like the iPad bar's buttons,
/// lighting a white circle like the full player's transport, or dimming at
/// once like the full player's other buttons. It dims further while
/// disabled.
class MacPlayerButton: NSView {
    enum Feedback {
        /// Dims to 55% and shrinks to `scale` on a spring while pressed.
        case dim(scale: CGFloat)
        /// A white circle lights behind it and it shrinks to 86%.
        case circle
        /// Drops to 60% at once while pressed and stays still, as SwiftUI's
        /// `.touchFeedback` style.
        case touch
        /// Drops to 75% at once while pressed, as a plain SwiftUI button on a
        /// Mac.
        case plain
    }

    var onPress: (() -> Void)?
    var feedback: Feedback = .dim(scale: 0.88)
    /// What shows the press, when the button lies over the view it stands
    /// for; the button itself otherwise.
    weak var pressTarget: NSView?
    var disabledAlpha: CGFloat = 0.35
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            updateLook(animated: false)
        }
    }

    let imageView = NSImageView()
    private let highlight = CALayer()
    private var isPressed = false
    private var label = ""

    init(symbol: String? = nil, size: CGFloat = 17, weight: NSFont.Weight = .semibold) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(highlight)
        highlight.opacity = 0
        imageView.imageScaling = .scaleNone
        imageView.contentTintColor = .labelColor
        imageView.setAccessibilityElement(false)
        addSubview(imageView)
        if let symbol { setSymbol(symbol, size: size, weight: weight) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func setSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold, transition: Bool = false) {
        guard let image = MacSymbol.image(name, size: size, weight: weight) else { return }
        if transition, imageView.image != nil, !MacAnimation.reduceMotion {
            imageView.setSymbolImage(image, contentTransition: .replace)
        } else {
            imageView.image = image
        }
    }

    var tint: NSColor? {
        get { imageView.contentTintColor }
        set { imageView.contentTintColor = newValue }
    }

    /// The tooltip and what VoiceOver reads.
    func setLabel(_ label: String) {
        self.label = label
        toolTip = label
    }

    override func layout() {
        super.layout()
        imageView.frame = bounds
        let side = min(bounds.width, bounds.height)
        CALayer.performWithoutAnimation {
            highlight.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            highlight.cornerRadius = side / 2
            highlight.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        }
    }

    // MARK: Tracking

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        setPressed(true)
        var isInside = true
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            let point = convert(event.locationInWindow, from: nil)
            isInside = bounds.contains(point)
            if event.type == .leftMouseUp {
                stop.pointee = true
            } else {
                setPressed(isInside)
            }
        }
        setPressed(false)
        if isInside { onPress?() }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        updateLook(animated: true)
    }

    private func updateLook(animated: Bool) {
        guard let layer = (pressTarget ?? self).layer else { return }
        var timing: MacAnimation = animated ? .spring(PlayerMotion.press) : .none
        var scale: CGFloat = 1
        var opacity: Float = isEnabled ? 1 : Float(disabledAlpha)
        switch feedback {
        case let .dim(pressedScale):
            if isPressed {
                scale = pressedScale
                opacity = 0.55
            }
        case .circle:
            if isPressed { scale = 0.86 }
            highlight.animate("opacity", to: Float(isPressed ? 1 : 0), timing)
        case .touch:
            timing = .none
            if isPressed { opacity = 0.6 }
        case .plain:
            timing = .none
            if isPressed { opacity = 0.75 }
        }
        layer.animate("transform", to: NSValue(caTransform3D: layer.transform(scale: scale)), timing)
        layer.animate("opacity", to: opacity, timing)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { label }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onPress?()
        return true
    }
}

/// The current song's heart: red and filled while it is a favorite. A
/// source's song that is not in the library has Add to Library here
/// (`PlayerHeartSlot`).
final class MacHeartButton: MacPlayerButton {
    private let context: AppContext
    private let symbolSize: CGFloat
    private let tintWhenOff: NSColor
    private let ring = PlayerProgressRing()
    private var shownSongId: String?
    private var isFavorite = false

    init(context: AppContext, size: CGFloat, tint: NSColor = .labelColor) {
        self.context = context
        symbolSize = size
        tintWhenOff = tint
        super.init(symbol: "heart", size: size)
        layer?.addSublayer(ring)
        onPress = { [weak self] in self?.press() }
        observe { [weak self] in self?.follow() }
    }

    private var slot: PlayerHeartSlot? {
        peek { PlayerHeartSlot(context.player.currentSong, context: context) }
    }

    private func follow() {
        let songId = context.player.currentSong?.id
        guard let slot = PlayerHeartSlot(context.player.currentSong, context: context) else { return }
        let changed = songId == shownSongId && slot.isFavorite != isFavorite
        shownSongId = songId
        isFavorite = slot.isFavorite
        if let symbol = slot.symbol { setSymbol(symbol, size: symbolSize, transition: changed) }
        imageView.isHidden = slot.symbol == nil
        imageView.alphaValue = slot.isDimmed ? 0.5 : 1
        tint = slot.tint ?? tintWhenOff
        showRing(slot)
        setLabel(slot.label(context.t))
        if changed, !MacAnimation.reduceMotion {
            imageView.addSymbolEffect(.bounce, options: .nonRepeating)
        }
    }

    private func showRing(_ slot: PlayerHeartSlot?) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.show(slot?.progress, color: tintWhenOff.cgColor)
        }
    }

    private func press() {
        guard let slot else { return }
        // A press while it is being added offers to stop it.
        guard slot.stop != nil else { return peek { slot.press(context) } }
        let menu = NSMenu()
        menu.addItem(MacMenuItem(context.t("companion.add.cancel"), symbol: "stop.circle") { [weak self] in
            self?.slot?.stop?()
        })
        popUpMenuBelow(menu)
    }

    override func layout() {
        super.layout()
        ring.place(at: CGPoint(x: bounds.midX, y: bounds.midY), diameter: symbolSize)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showRing(slot)
    }
}

/// Shuffle or Repeat: secondary while off, the theme's primary color with a
/// dot beneath while on, as in the web player.
final class MacModeButton: MacPlayerButton {
    enum Mode { case shuffle, `repeat` }

    let mode: Mode
    var offColor: NSColor = .secondaryLabelColor
    private let dot = CALayer()
    private let dotSize: CGFloat
    private let dotOffsetY: CGFloat
    private let symbolSize: CGFloat
    private var isOn = false
    private var symbol = ""

    init(mode: Mode, symbolSize: CGFloat = 15, dotSize: CGFloat = 4, dotOffsetY: CGFloat = -6) {
        self.mode = mode
        self.dotSize = dotSize
        self.dotOffsetY = dotOffsetY
        self.symbolSize = symbolSize
        super.init()
        layer?.addSublayer(dot)
        dot.opacity = 0
    }

    func update(isOn: Bool, repeatMode: AudioRepeatMode, t: Localizer) {
        let symbol = switch mode {
        case .shuffle: "shuffle"
        case .repeat: repeatMode == .one ? "repeat.1" : "repeat"
        }
        if symbol != self.symbol {
            setSymbol(symbol, size: symbolSize, weight: .semibold, transition: !self.symbol.isEmpty)
            self.symbol = symbol
        }
        let hint = switch mode {
        case .shuffle:
            isOn ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable"
        case .repeat:
            switch repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
        }
        toolTip = t(hint)
        setAccessibilityHelp(t(hint))
        modeTitle = t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat")
        let changed = isOn != self.isOn
        self.isOn = isOn
        applyColors(animated: changed)
    }

    private var modeTitle = ""
    override func accessibilityLabel() -> String? { modeTitle }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isOn }

    private func applyColors(animated: Bool) {
        let primary = NSColor.theme(.primary)
        tint = isOn ? primary : offColor
        dot.backgroundColor = resolved(primary)
        dot.animate("opacity", to: Float(isOn ? 1 : 0), animated ? .linear(PlayerMotion.toggleDuration) : .none)
    }

    override func layout() {
        super.layout()
        CALayer.performWithoutAnimation {
            dot.frame = CGRect(
                x: (bounds.width - dotSize) / 2,
                y: bounds.height - dotSize + dotOffsetY,
                width: dotSize, height: dotSize
            )
            dot.cornerRadius = dotSize / 2
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(animated: false)
    }
}

// MARK: - Glass

/// The collapsed player's pill: Liquid Glass on macOS 26, a material on 15.
/// `contentView` goes inside it.
final class MacGlassView: NSView {
    private let background: NSView
    let contentView = NSView()

    override init(frame: NSRect) {
        if #available(macOS 26, *) {
            background = NSGlassEffectView()
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .withinWindow
            material.state = .active
            background = material
        }
        super.init(frame: frame)
        wantsLayer = true
        addSubview(background)
        if #available(macOS 26, *), let glass = background as? NSGlassEffectView {
            glass.contentView = contentView
        } else {
            background.addSubview(contentView)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    var cornerRadius: CGFloat = 0 {
        didSet { needsLayout = true }
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        contentView.frame = background.bounds
        if #available(macOS 26, *), let glass = background as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
        } else {
            background.wantsLayer = true
            background.layer?.cornerRadius = cornerRadius
            background.layer?.cornerCurve = .continuous
            background.layer?.masksToBounds = true
        }
    }
}

// MARK: - Labels

enum MacLabel {
    static func make(font: NSFont, color: NSColor = .labelColor, lines: Int = 1) -> NSTextField {
        let label = MacTextLabel(labelWithString: "")
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.isSelectable = false
        label.drawsBackground = false
        label.isBordered = false
        return label
    }

    /// A monospaced-digit system font.
    static func digits(_ style: AppTextStyle, weight: NSFont.Weight) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: PlatformFont.text(style).pointSize, weight: weight)
    }
}

/// A label that draws its text edge to edge, as SwiftUI's `Text`.
/// `NSTextField` pads its text by 2pt on each side but leaves that out of
/// its intrinsic width, so a label framed at that width would cut its text
/// short, and its text would start 2pt in.
final class MacTextLabel: NSTextField {
    override class var cellClass: AnyClass? {
        get { MacTextLabelCell.self }
        set {}
    }
}

private final class MacTextLabelCell: NSTextFieldCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        attributedStringValue.draw(
            with: cellFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil
        )
    }
}

/// A symbol drawn at its own size, as SwiftUI's `Image(systemName:)`. An
/// `NSImageView`'s intrinsic size is the symbol's alignment rectangle, a
/// few points shorter than the image, which it would scale the image down
/// into.
final class MacSymbolView: NSImageView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleNone
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        image?.size ?? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

/// A plain view whose layer draws one color, resolved in the view's
/// appearance.
class MacFillView: NSView {
    var fill: NSColor? {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.map(resolved)
    }

    /// Changes the fill over `timing`, from the color that shows now.
    func setFill(_ color: NSColor?, _ timing: MacAnimation) {
        fill = color
        guard case .none = timing else {
            layer?.animate("backgroundColor", to: color.map(resolved), timing)
            return
        }
    }
}

/// A flipped container that passes the mouse through where it has no
/// subview that takes it.
class MacPlayerContainerView: NSView {
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

// MARK: - Page reveals

/// Content of the full player's pages that comes and goes with its page
/// (`PlayerRevealTiming`): incoming content waits for the outgoing, then
/// floats up while fading in; outgoing content fades. Hidden content keeps
/// its state but takes no clicks and is hidden from VoiceOver.
class MacRevealView: NSView {
    private(set) var isRevealed = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Shows or hides the content: it rises `rise` and slides in `slide`
    /// from the trailing side as it comes, and goes back there as it leaves.
    func reveal(
        _ visible: Bool, rise: CGFloat = PlayerRevealTiming.panelRise, slide: CGFloat = 0,
        isMetadata: Bool = false, entranceDelay: Double = PlayerRevealTiming.entranceDelay, animated: Bool = true
    ) {
        isRevealed = visible
        let reduceMotion = MacAnimation.reduceMotion
        let timing: MacAnimation = animated
            ? MacAnimation(PlayerRevealTiming.timing(
                isVisible: visible, isMetadata: isMetadata, entranceDelay: entranceDelay, reduceMotion: reduceMotion
            ))
            : .none
        let offset = PlayerRevealTiming.offset(progress: visible ? 1 : 0, rise: rise, slide: slide, reduceMotion: reduceMotion)
        layer?.animate(offset: offset, opacity: visible ? 1 : 0, timing)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isRevealed else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        isRevealed ? super.accessibilityChildren() : []
    }
}

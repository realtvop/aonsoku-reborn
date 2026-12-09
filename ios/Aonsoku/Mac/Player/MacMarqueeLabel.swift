import AppKit
import QuartzCore

/// One line of player metadata that, when it does not fit, scrolls sideways
/// after a pause and starts over, as long titles do in Apple Music. The text
/// is drawn once into an image (`MacMarqueeTrackView`) that Core Animation
/// moves inside a fixed edge fade. Only text that is visible, in a window on
/// screen, moves; otherwise it shows truncated.
final class MacMarqueeLabel: NSView {
    var text = "" {
        didSet { if text != oldValue { textChanged() } }
    }

    var font: NSFont {
        didSet { if font != oldValue { textChanged() } }
    }

    var textColor: NSColor = .labelColor {
        didSet { if textColor != oldValue { textChanged() } }
    }

    /// Whether the system's Reduce Motion stops the scrolling.
    var respectsReduceMotion = true {
        didSet { needsLayout = true }
    }

    /// Whether the label's player shows it: hidden pages never scroll.
    var isActive = true {
        didSet { if isActive != oldValue { needsLayout = true } }
    }

    /// Space between the end of the text and its repeat, points per second
    /// and seconds at rest before each pass.
    var gap: CGFloat = 48
    var speed: CGFloat = 32
    var pause: Double = 2.5
    private let leadFade: CGFloat = 8
    private let trailFade: CGFloat = 20

    private let staticLabel: NSTextField
    private let marquee = MacMarqueeTrackView()
    private var textWidth: CGFloat = 0
    private var renderedKey: String?
    private var occlusionObserver: NSObjectProtocol?

    init(font: NSFont, color: NSColor = .labelColor) {
        self.font = font
        textColor = color
        staticLabel = MacLabel.make(font: font, color: color)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(staticLabel)
        marquee.isHidden = true
        addSubview(marquee)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: staticLabel.intrinsicContentSize.height)
    }

    /// The text's height at its font.
    var lineHeight: CGFloat { ceil(staticLabel.intrinsicContentSize.height) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityLabel() -> String? { text }

    private func textChanged() {
        staticLabel.stringValue = text
        staticLabel.font = font
        staticLabel.textColor = textColor
        textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        renderedKey = nil
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let labelHeight = lineHeight
        staticLabel.frame = CGRect(x: 0, y: (height - labelHeight) / 2, width: bounds.width, height: labelHeight)
        updateMarquee()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateMarquee() }
            }
        }
        updateMarquee()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderedKey = nil
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderedKey = nil
        needsLayout = true
    }

    private var scrolls: Bool {
        let allowed = !respectsReduceMotion || !MacAnimation.reduceMotion
        return allowed && bounds.width > 0 && textWidth > bounds.width + 0.5
    }

    private func updateMarquee() {
        let isOnScreen = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        let shows = scrolls && isActive && isOnScreen
        staticLabel.isHidden = shows
        marquee.isHidden = !shows
        guard shows else {
            marquee.stop()
            return
        }
        renderIfNeeded()
        let lead = min(leadFade, bounds.width / 4)
        let trail = min(trailFade, bounds.width / 4)
        marquee.frame = CGRect(x: -lead, y: 0, width: bounds.width + lead, height: bounds.height)
        marquee.configure(gap: gap, speed: speed, pause: pause, leadingFade: lead, trailingFade: trail)
    }

    private func renderIfNeeded() {
        let key = "\(text)|\(font.fontName)|\(font.pointSize)|\(effectiveAppearance.name.rawValue)|\(textColor)"
        guard key != renderedKey else { return }
        renderedKey = key
        var color = textColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = textColor.usingColorSpace(.sRGB) ?? textColor
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = NSSize(width: max(textWidth, 1), height: lineHeight)
        let image = MacTextImage.render(NSAttributedString(string: text, attributes: attributes), size: size)
        marquee.setImage(image, size: size)
    }
}

/// Draws attributed text into an image.
enum MacTextImage {
    static func render(_ string: NSAttributedString, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            string.draw(with: rect, options: [.usesLineFragmentOrigin])
            return true
        }
    }
}

/// Two copies of the text's image on a track that slides left by one copy
/// and a gap after a pause, forever, behind a mask that fades both edges.
final class MacMarqueeTrackView: NSView {
    private let track = NSView()
    private let copies = [NSImageView(), NSImageView()]
    private let fade = CAGradientLayer()
    private var imageSize = CGSize.zero
    private var motion: (gap: CGFloat, speed: CGFloat, pause: Double, lead: CGFloat, trail: CGFloat)?
    private static let animationKey = "marquee"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.wantsLayer = true
        addSubview(track)
        for copy in copies {
            copy.imageScaling = .scaleNone
            track.addSubview(copy)
        }
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let clear = CGColor(gray: 0, alpha: 0)
        let opaque = CGColor(gray: 0, alpha: 1)
        fade.colors = [clear, opaque, opaque, clear]
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func setImage(_ image: NSImage?, size: CGSize) {
        imageSize = image == nil ? .zero : size
        for copy in copies { copy.image = image }
        stop()
        needsLayout = true
    }

    func configure(gap: CGFloat, speed: CGFloat, pause: Double, leadingFade: CGFloat, trailingFade: CGFloat) {
        let changed = motion.map {
            $0.gap != gap || $0.speed != speed || $0.pause != pause || $0.lead != leadingFade || $0.trail != trailingFade
        } ?? true
        motion = (gap, speed, pause, leadingFade, trailingFade)
        if changed { stop() }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func stop() {
        track.layer?.removeAnimation(forKey: Self.animationKey)
    }

    override func layout() {
        super.layout()
        guard let motion, bounds.width > 0 else { return }
        track.frame = bounds
        CALayer.performWithoutAnimation {
            fade.frame = layer?.bounds ?? bounds
            fade.locations = [
                0, NSNumber(value: Double(motion.lead / bounds.width)),
                NSNumber(value: Double(1 - motion.trail / bounds.width)), 1,
            ]
        }
        let stride = imageSize.width + motion.gap
        for (index, copy) in copies.enumerated() {
            copy.frame = CGRect(
                origin: CGPoint(x: motion.lead + CGFloat(index) * stride, y: (bounds.height - imageSize.height) / 2),
                size: imageSize
            )
        }
        guard let trackLayer = track.layer, trackLayer.animation(forKey: Self.animationKey) == nil,
              imageSize.width > 0, motion.speed > 0 else { return }
        let distance = imageSize.width + motion.gap
        let duration = motion.pause + Double(distance / motion.speed)
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, 0, -distance]
        animation.keyTimes = [0, NSNumber(value: motion.pause / duration), 1]
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.calculationMode = .linear
        trackLayer.add(animation, forKey: Self.animationKey)
    }
}

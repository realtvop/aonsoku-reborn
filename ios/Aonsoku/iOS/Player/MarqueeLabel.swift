import UIKit

/// One line of text that, when it does not fit, scrolls sideways after a
/// pause and starts over, like long titles in Apple Music's Now Playing. The
/// text that scrolls fades at both ends; the leading fade sits left of the
/// label's frame, so text at rest is never faded there. A superview that
/// clips must leave `leadingOverflow` points of room on the left.
final class MarqueeLabel: UIView {
    static let leadingOverflow: CGFloat = 8

    var text = "" {
        didSet { if text != oldValue { invalidate() } }
    }

    var font: UIFont = .preferredFont(forTextStyle: .body) {
        didSet { if font != oldValue { invalidate() } }
    }

    var textColor: UIColor = .label {
        didSet { labels.forEach { $0.textColor = textColor } }
    }

    /// Whether the system Reduce Motion setting stops the scrolling.
    var respectsReduceMotion = true {
        didSet { if respectsReduceMotion != oldValue { invalidate() } }
    }

    /// Pages beside the current one stay at their start.
    var isActive = true {
        didSet { if isActive != oldValue { restartScrolling() } }
    }

    /// Space between the end of the text and its repeat.
    var gap: CGFloat = 48
    /// Points per second.
    var speed: CGFloat = 32
    /// Seconds at rest before each pass.
    var pause: Double = 2.5

    private let trailingFade: CGFloat = 20
    private let staticLabel = UILabel()
    private let clip = UIView()
    private let track = UIView()
    private let first = UILabel()
    private let second = UILabel()
    private let fade = CAGradientLayer()
    private var labels: [UILabel] { [staticLabel, first, second] }
    private var textWidth: CGFloat = 0
    private var scrolls = false
    private var animatedDistance: CGFloat?
    private var observers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        for label in labels {
            label.numberOfLines = 1
            label.textColor = textColor
            label.adjustsFontForContentSizeCategory = false
        }
        staticLabel.lineBreakMode = .byTruncatingTail
        addSubview(staticLabel)
        clip.layer.mask = fade
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        clip.isHidden = true
        track.addSubview(first)
        track.addSubview(second)
        clip.addSubview(track)
        addSubview(clip)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartScrolling() }
        })
        invalidate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: ceil(font.lineHeight))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: min(textWidth, size.width), height: ceil(font.lineHeight))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutText()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restartScrolling()
    }

    private func invalidate() {
        for label in labels {
            label.text = text
            label.font = font
        }
        accessibilityLabel = text
        textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        layoutText()
    }

    private func layoutText() {
        let width = bounds.width
        let height = bounds.height
        let allowsScrolling = !respectsReduceMotion || !UIAccessibility.isReduceMotionEnabled
        let scrolls = allowsScrolling && width > 0 && textWidth > width + 0.5
        staticLabel.frame = bounds
        staticLabel.isHidden = scrolls
        clip.isHidden = !scrolls
        let changed = scrolls != self.scrolls
        self.scrolls = scrolls
        if scrolls {
            let lead = min(Self.leadingOverflow, width / 4)
            let trail = min(trailingFade, width / 4)
            let clipWidth = width + lead
            clip.frame = CGRect(x: -lead, y: 0, width: clipWidth, height: height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = clip.bounds
            fade.locations = [0, NSNumber(value: Double(lead / clipWidth)),
                              NSNumber(value: Double(1 - trail / clipWidth)), 1]
            CATransaction.commit()
            let lineHeight = ceil(font.lineHeight)
            let y = (height - lineHeight) / 2
            track.bounds = CGRect(x: 0, y: 0, width: textWidth * 2 + gap, height: height)
            track.center = CGPoint(x: lead + track.bounds.width / 2, y: height / 2)
            first.frame = CGRect(x: 0, y: y, width: textWidth, height: lineHeight)
            second.frame = CGRect(x: textWidth + gap, y: y, width: textWidth, height: lineHeight)
        }
        if changed || animatedDistance != (scrolls ? textWidth + gap : nil) {
            restartScrolling()
        }
    }

    private func restartScrolling() {
        track.layer.removeAnimation(forKey: "marquee")
        animatedDistance = nil
        guard scrolls, isActive, window != nil else { return }
        let distance = textWidth + gap
        let duration = Double(distance / max(speed, 1))
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, 0, -distance]
        animation.keyTimes = [0, NSNumber(value: pause / (pause + duration)), 1]
        animation.duration = pause + duration
        animation.repeatCount = .infinity
        animation.calculationMode = .linear
        animation.isRemovedOnCompletion = false
        track.layer.add(animation, forKey: "marquee")
        animatedDistance = distance
    }
}

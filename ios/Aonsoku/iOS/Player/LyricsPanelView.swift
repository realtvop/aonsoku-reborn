import AonsokuKit
import SwiftUI
import UIKit

/// The playing song's lyrics. Synced lyrics follow the song with the web
/// player's Apple Music-like motion (`LyricsFollower` over
/// `LyricsMotionEngine`); a tap on a line plays from it and scrolling by hand
/// holds the following back for a moment. Plain lyrics scroll and select.
/// Scrolling down by hand in the compact layout asks to hide the player's
/// controls, scrolling back up or tapping shows them.
final class LyricsPanelView: UIView {
    private let context: AppContext
    private var content: UIView?
    private var shown: LyricsLoadState?
    private var shownTranslation: Bool?

    /// 31.2pt lines in the compact layout, 40pt in the wide one.
    var isCompact = true {
        didSet { if isCompact != oldValue { (content as? SyncedLyricsView)?.isCompact = isCompact } }
    }

    /// The page shows: synced lyrics follow the song.
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            (content as? SyncedLyricsView)?.isActive = isActive
            (content as? PlainLyricsView)?.isActive = isActive
        }
    }

    var onControlsHidden: ((Bool) -> Void)?

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        addGestureRecognizer(tap)
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        content?.frame = bounds
    }

    @objc private func tapped() {
        if isActive { onControlsHidden?(false) }
    }

    private func follow() {
        let state = context.lyrics.state
        let translation = context.settings.settings.lyrics.showTranslation
        let isPreview = context.player.currentSong?.isCompanionPreview == true
        guard state != shown || translation != shownTranslation else { return }
        shown = state
        shownTranslation = translation
        let t = context.t
        let next: UIView
        switch state {
        case .idle, .loading:
            next = LyricsMessageView(text: t("fullscreen.loadingLyrics"), systemImage: nil, showsSpinner: true)
        case .unavailable:
            next = LyricsMessageView(
                text: t("fullscreen.noLyrics"), systemImage: "quote.bubble",
                action: isPreview ? nil : settingsAction()
            )
        case .disabled:
            next = LyricsMessageView(
                text: t("lyrics.customSelect.lyricsDisabled"), systemImage: "eye.slash", action: settingsAction()
            )
        case let .loaded(lyrics):
            if lyrics.isSynced {
                let view = SyncedLyricsView(context: context, lyrics: lyrics, showsTranslation: translation)
                view.isCompact = isCompact
                view.onControlsHidden = { [weak self] in self?.onControlsHidden?($0) }
                view.isActive = isActive
                next = view
            } else {
                let view = PlainLyricsView(context: context, lyrics: lyrics, showsTranslation: translation)
                view.onControlsHidden = { [weak self] in self?.onControlsHidden?($0) }
                view.isActive = isActive
                next = view
            }
        }
        content?.removeFromSuperview()
        content = next
        next.frame = bounds
        addSubview(next)
    }

    private func settingsAction() -> (String, () -> Void) {
        let router = context.router
        return (context.t("fullscreen.selectLyrics"), { router.present(.lyricsSettings) })
    }
}

// MARK: - Messages

/// Loading, no lyrics or lyrics turned off: a symbol, the message and a
/// way to choose lyrics.
private final class LyricsMessageView: UIView {
    private let stack = UIStackView()

    init(text: String, systemImage: String?, showsSpinner: Bool = false, action: (String, () -> Void)? = nil) {
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        if showsSpinner {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = .white
            spinner.startAnimating()
            stack.addArrangedSubview(spinner)
        }
        if let systemImage {
            let image = UIImageView(image: UIImage(
                systemName: systemImage,
                withConfiguration: UIImage.SymbolConfiguration(font: PlatformFont.text(.largeTitle))
            ))
            image.tintColor = UIColor.white.withAlphaComponent(0.5)
            stack.addArrangedSubview(image)
        }
        let label = UILabel()
        label.text = text
        label.font = PlatformFont.text(.headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor.white.withAlphaComponent(0.7)
        label.textAlignment = .center
        label.numberOfLines = 0
        stack.addArrangedSubview(label)
        if let action {
            var configuration: UIButton.Configuration
            if #available(iOS 26, *) {
                configuration = .glass()
            } else {
                configuration = .gray()
            }
            configuration.title = action.0
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action.1() })
            stack.addArrangedSubview(button)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

// MARK: - Edge fade

/// Fades a view's content out at its top and bottom edges.
final class EdgeFadeMask {
    private let gradient = CAGradientLayer()
    private weak var hostView: UIView?
    var top: CGFloat
    var bottom: CGFloat

    init(top: CGFloat = 36, bottom: CGFloat = 36) {
        self.top = top
        self.bottom = bottom
        gradient.colors = [
            UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor,
        ]
    }

    func apply(to view: UIView) {
        hostView = view
        view.layer.mask = gradient
        update(bounds: view.bounds)
    }

    func update(bounds: CGRect) {
        let height = max(bounds.height, 1)
        let locations: [NSNumber] = [
            0, NSNumber(value: Double(min(top / height, 0.5))),
            NSNumber(value: Double(max(1 - bottom / height, 0.5))), 1,
        ]
        if let hostLayer = hostView?.layer, UIView.inheritedAnimationDuration > 0 {
            gradient.animateMatchingView(hostLayer, keyPath: "bounds", to: CGRect(origin: .zero, size: bounds.size))
            gradient.animateMatchingView(
                hostLayer, keyPath: "position", to: CGPoint(x: bounds.midX, y: bounds.midY)
            )
            gradient.animateMatchingView(hostLayer, keyPath: "locations", to: locations)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        gradient.locations = locations
        CATransaction.commit()
    }
}

/// Hides the player's controls after the user scrolls lyrics down 20 points
/// and shows them after 20 points up or at the top; following and resizing
/// do not count.
@MainActor
private struct LyricsFooterTracker {
    private var travel = LyricsFooterTravel()
    private var lastOffset: CGFloat = 0
    private var lastViewport: CGFloat = 0
    private var lastContent: CGFloat = 0
    var isUserScrolling = false {
        didSet { if !isUserScrolling { travel.reset() } }
    }

    mutating func scrolled(_ scroll: UIScrollView, isActive: Bool) -> Bool? {
        let offset = min(max(scroll.appOffsetY, 0), scroll.appMaximumOffsetY)
        let viewport = scroll.bounds.height
        let content = scroll.contentSize.height
        defer {
            lastOffset = offset
            lastViewport = viewport
            lastContent = content
        }
        guard isActive, isUserScrolling, abs(viewport - lastViewport) < 0.5, abs(content - lastContent) < 0.5 else {
            travel.reset()
            return nil
        }
        return travel.scrolled(from: lastOffset, to: offset)
    }
}

// MARK: - Plain

/// Unsynced lyrics: selectable text, each line over its translation.
private final class PlainLyricsView: UIView, UITextViewDelegate {
    private let textView = UITextView()
    private let fade = EdgeFadeMask()
    private var tracker = LyricsFooterTracker()
    var isActive = false
    var onControlsHidden: ((Bool) -> Void)?

    init(context: AppContext, lyrics: SongLyrics, showsTranslation: Bool) {
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .clear
        textView.showsVerticalScrollIndicator = false
        textView.textContainerInset = UIEdgeInsets(top: 40, left: 28, bottom: 40, right: 28)
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.delegate = self
        textView.attributedText = Self.text(lyrics, showsTranslation: showsTranslation, t: context.t)
        addSubview(textView)
        fade.apply(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func text(_ lyrics: SongLyrics, showsTranslation: Bool, t: Localizer) -> NSAttributedString {
        let color = UIColor.white.withAlphaComponent(0.88)
        let result = NSMutableAttributedString()
        let lineStyle = NSMutableParagraphStyle()
        lineStyle.paragraphSpacing = 4
        let blockStyle = NSMutableParagraphStyle()
        blockStyle.paragraphSpacing = 16
        for (index, line) in lyrics.lines.enumerated() {
            let translation = showsTranslation ? line.translation.flatMap { $0.isEmpty ? nil : $0 } : nil
            if index > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(NSAttributedString(string: line.text, attributes: [
                .font: PlatformFont.text(.title3, weight: .semibold), .foregroundColor: color,
                .paragraphStyle: translation == nil ? blockStyle : lineStyle,
            ]))
            if let translation {
                result.append(NSAttributedString(string: "\n" + translation, attributes: [
                    .font: PlatformFont.text(.body, weight: .medium),
                    .foregroundColor: color.withAlphaComponent(0.88 * 0.75), .paragraphStyle: blockStyle,
                ]))
            }
        }
        let credit = LyricsCreditText.text(lyrics, t: t)
        if !credit.isEmpty {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = 12
            result.append(NSAttributedString(string: "\n" + credit, attributes: [
                .font: PlatformFont.text(.footnote, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.45), .paragraphStyle: style,
            ]))
        }
        return result
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
        fade.update(bounds: bounds)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        tracker.isUserScrolling = true
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { tracker.isUserScrolling = false }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        tracker.isUserScrolling = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if let hidden = tracker.scrolled(scrollView, isActive: isActive) { onControlsHidden?(hidden) }
    }
}

/// Who wrote the lyrics, when known, and where they came from.
enum LyricsCreditText {
    @MainActor
    static func text(_ lyrics: SongLyrics, t: Localizer) -> String {
        let source = t("settings.audio.lyrics.source.\(lyrics.source.rawValue)")
        return [lyrics.credit, source].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// MARK: - Synced

/// Synced lyrics in a native scroll view: every line is placed by the
/// engine's natural layout and moved by its springs through transforms
/// only, so motion never feeds back into measurement.
private final class SyncedLyricsView: UIView, UIScrollViewDelegate, LyricsScrollSurface {
    private let context: AppContext
    private let lyrics: SongLyrics
    private let showsTranslation: Bool
    private let scroll = LyricsScrollView()
    private let canvas = UIView()
    private let fade = EdgeFadeMask()
    private var lines: [LyricLineView] = []
    private let dots = LyricsDotsView()
    private let credit = UILabel()
    private var follower: LyricsFollower!
    private var link: PlayerFrameLink?
    private var metrics: LyricsLineMetrics?
    private var measuredWidth: CGFloat = 0
    private var tracker = LyricsFooterTracker()
    private var isInBackground = UIApplication.shared.applicationState == .background
    private var observers: [NSObjectProtocol] = []
    /// The line under the pointer or the Apple Pencil, which shows the box.
    private weak var hoveredLine: LyricLineView?

    var onControlsHidden: ((Bool) -> Void)?

    var isCompact = true {
        didSet { if isCompact != oldValue { remeasure() } }
    }

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            updateRunning()
            if !isActive { setHoveredLine(nil) }
        }
    }

    init(context: AppContext, lyrics: SongLyrics, showsTranslation: Bool) {
        self.context = context
        self.lyrics = lyrics
        self.showsTranslation = showsTranslation
        super.init(frame: .zero)
        let player = context.player
        let store = context.lyrics
        follower = LyricsFollower(
            lyrics: lyrics,
            position: { peek { player.clock.position() + store.selection.offset } },
            samplePosition: { peek { player.samplePlaybackPosition() + store.selection.offset } }
        )
        follower.scroll = self
        follower.setReducedMotion(UIAccessibility.isReduceMotionEnabled)
        follower.onUpdate = { [weak self] layoutChanged, moved in self?.apply(layoutChanged: layoutChanged, moved: moved) }

        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        addSubview(scroll)
        canvas.alpha = 0
        scroll.addSubview(canvas)
        for (index, line) in lyrics.lines.enumerated() {
            let view = LyricLineView(line: line, showsTranslation: showsTranslation)
            // A bare control never sends `.primaryActionTriggered`: a tap ends inside.
            view.addAction(UIAction { [weak self] _ in self?.seek(to: index) }, for: .touchUpInside)
            canvas.addSubview(view)
            lines.append(view)
        }
        canvas.addSubview(dots)
        credit.text = LyricsCreditText.text(lyrics, t: context.t)
        credit.font = PlatformFont.text(.footnote, weight: .medium)
        credit.textColor = UIColor.white.withAlphaComponent(0.45)
        credit.numberOfLines = 0
        canvas.addSubview(credit)
        fade.apply(to: self)
        if AppDevice.isPad {
            // The pointer and, from iPadOS 16.1, the Apple Pencil hover.
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))
            hover.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue),
            ]
            hover.cancelsTouchesInView = false
            addGestureRecognizer(hover)
        }

        link = makeLink()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.sceneChanged(note, background: true) }
        })
        observers.append(center.addObserver(
            forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.sceneChanged(note, background: false) }
        })
        observers.append(center.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.follower.setReducedMotion(UIAccessibility.isReduceMotionEnabled)
            }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            link?.invalidate()
            link = nil
            setHoveredLine(nil)
        } else if link == nil {
            // Back in a window: follow again.
            link = makeLink()
            updateRunning()
        }
    }

    private func makeLink() -> PlayerFrameLink {
        PlayerFrameLink(view: scroll) { [weak self] in self?.follower.tick() }
    }

    private func sceneChanged(_ note: Notification, background: Bool) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        isInBackground = background
        updateRunning()
        // Back in front: jump to a fresh sample of the playback position.
        if !background, isActive { follower.prepareForForeground() }
    }

    private func updateRunning() {
        let running = isActive && !isInBackground
        follower.setActive(running)
        link?.isEnabled = running
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        fade.update(bounds: bounds)
        if bounds.width != measuredWidth { remeasure() }
        follower.setViewport(bounds.size, dotsHeight: metrics?.dotsHeight ?? 0)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            remeasure()
        }
    }

    /// Measures every line at the focused size for the view's width.
    private func remeasure() {
        let width = bounds.width
        guard width > 0 else { return }
        measuredWidth = width
        let typeScale = UIFontMetrics(forTextStyle: .title1).scaledValue(for: 1)
        let metrics = LyricsLineMetrics(
            size: bounds.size, base: LyricsMetrics.baseSize(isCompact: isCompact) * Double(typeScale)
        )
        self.metrics = metrics
        for (index, line) in lines.enumerated() {
            let height = line.configure(metrics: metrics, width: width)
            follower.setHeight(height, at: index)
        }
        dots.configure(metrics: metrics)
        follower.setViewport(bounds.size, dotsHeight: metrics.dotsHeight)
    }

    private func apply(layoutChanged: Bool, moved: [Int]) {
        let engine = follower.engine
        if layoutChanged {
            let height = max(follower.contentHeight, bounds.height)
            // The canvas may be translated by the offset correction.
            canvas.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: height)
            canvas.center = CGPoint(x: bounds.width / 2, y: height / 2)
            scroll.contentSize = CGSize(width: bounds.width, height: height)
            for index in lines.indices {
                lines[index].place(
                    top: CGFloat(engine.naturalTops[index]), offset: CGFloat(engine.offsets[index]),
                    scale: CGFloat(engine.scales[index])
                )
                lines[index].setAppearance(engine.appearances[index])
            }
            if let metrics {
                let size = credit.sizeThatFits(CGSize(width: bounds.width - metrics.horizontal * 2, height: .greatestFiniteMagnitude))
                credit.frame = CGRect(
                    x: metrics.horizontal, y: follower.creditTop + 12,
                    width: bounds.width - metrics.horizontal * 2, height: size.height
                )
            }
            canvas.alpha = follower.isReady ? 1 : 0
        } else {
            for index in moved {
                lines[index].place(
                    top: nil, offset: CGFloat(engine.offsets[index]), scale: CGFloat(engine.scales[index])
                )
            }
        }
        dots.apply(engine.dots)
        let correction = follower.offsetCorrection
        canvas.transform = correction == 0 ? .identity : CGAffineTransform(translationX: 0, y: correction)
    }

    // MARK: Scroll surface

    var lyricsOffset: CGFloat { scroll.appOffsetY }
    var lyricsMaximumOffset: CGFloat { scroll.appMaximumOffsetY }

    func scrollLyrics(to offset: CGFloat) {
        scroll.appScroll(toOffsetY: offset)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        tracker.isUserScrolling = true
        follower.scrollPhaseChanged(isUserDriven: true)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard !decelerate else { return }
        tracker.isUserScrolling = false
        follower.scrollPhaseChanged(isUserDriven: false)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        tracker.isUserScrolling = false
        follower.scrollPhaseChanged(isUserDriven: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if let hidden = tracker.scrolled(scrollView, isActive: isActive) { onControlsHidden?(hidden) }
        // The lines move away from a pointer that stays put.
        setHoveredLine(nil)
        // A layout pass may have made room for an offset the engine asked for.
        follower.applyPendingOffset()
    }

    // MARK: Hover

    /// The web player's box behind the line under the pointer: it follows
    /// the pointer and the Apple Pencil, and goes when they leave or the
    /// lyrics scroll, until the next move.
    @objc private func hoverChanged(_ gesture: UIHoverGestureRecognizer) {
        let hovers = (gesture.state == .began || gesture.state == .changed) && isActive
        // A line's labels and box take no touches: the hit is the line.
        setHoveredLine(hovers ? scroll.hitTest(gesture.location(in: scroll), with: nil) as? LyricLineView : nil)
    }

    private func setHoveredLine(_ line: LyricLineView?) {
        guard line !== hoveredLine else { return }
        hoveredLine?.isHovered = false
        hoveredLine = line
        line?.isHovered = true
    }

    // MARK: Seeking

    private func seek(to index: Int) {
        let player = context.player
        let offset = peek { context.lyrics.selection.offset }
        follower.noteSeek()
        context.haptic(.selection)
        player.seek(to: max(lyrics.lines[index].start - offset, 0))
        if !peek({ player.isPlaying }) { player.resume() }
    }
}

/// The synced lyrics' scroll view: a drag that starts on a line scrolls even
/// after the line took the touch, as a SwiftUI button in a scroll view does.
private final class LyricsScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// One line: the romanization above the original above the translation, as
/// the web player stacks them. Emphasis belongs to the original alone. The
/// labels sit in a SwiftUI host whose gaussian blur is the line's blur, the
/// only per-view blur iOS offers. Under the pointer or the Apple Pencil, and
/// while pressed, the web's hover box fills the padded line behind the host,
/// outside its blur and press dimming.
private final class LyricLineView: UIControl {
    private let host = UIView()
    private let blur: UIHostingController<LyricBlurView>
    private var blurRadius: CGFloat = 0
    /// Made the first time the line is hovered.
    private var box: UIView?
    private var boxCorner: CGFloat = 0
    private var boxState = LyricsHoverBox.State.hidden
    private let romanization = UILabel()
    private let original = UILabel()
    private let translation = UILabel()
    private let romanizationText: String?
    private let originalText: String
    private let translationText: String?
    private var size: CGSize = .zero
    private var top: CGFloat = 0
    private var appearance: LyricsLineAppearance?

    init(line: LyricLine, showsTranslation: Bool) {
        originalText = line.text.isEmpty ? "♪" : line.text
        romanizationText = line.romanization.flatMap { $0.isEmpty ? nil : $0 }
        translationText = showsTranslation ? line.translation.flatMap { $0.isEmpty ? nil : $0 } : nil
        blur = UIHostingController(rootView: LyricBlurView(content: host, size: .zero, radius: 0, animates: false))
        super.init(frame: .zero)
        layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        host.isUserInteractionEnabled = false
        host.backgroundColor = .clear
        if #available(iOS 16.4, *) { blur.safeAreaRegions = [] }
        blur.view.backgroundColor = .clear
        blur.view.isUserInteractionEnabled = false
        addSubview(blur.view)
        for label in [romanization, original, translation] {
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.textColor = .white
            label.isUserInteractionEnabled = false
            host.addSubview(label)
        }
        romanization.alpha = 0.3
        translation.alpha = 0.3
        romanization.isHidden = romanizationText == nil
        translation.isHidden = translationText == nil
        original.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = [romanizationText, originalText, translationText].compactMap { $0 }.joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// How long a quick tap's press shows: the scroll view holds a touch back
    /// for a moment, so a tap that ends first begins and ends at once.
    private static let quickTapPress: CFTimeInterval = 0.1
    private var pressedAt: CFTimeInterval = 0
    private var isEndingTouch = false
    private var pressRelease: DispatchWorkItem?
    /// What holds the line down: a pointer's button, or a finger or the
    /// Pencil's tip.
    private enum Press { case none, touch, pointer }
    private var pressIsPointer = false
    private var press = Press.none

    /// The pointer or the Apple Pencil hovers over the line.
    var isHovered = false {
        didSet { if isHovered != oldValue { updateBox() } }
    }

    /// Pressed by a finger or the Pencil, the whole line (its romanization,
    /// original and translation, blur included) dims to 0.6 at once, as the
    /// SwiftUI player's touch-feedback button did, and the web's box shows
    /// behind it at once; a pointer's click lightens the hover box instead
    /// of dimming, as the web's `:active`. The box fades out after the
    /// press. A drag that scrolls, or the finger leaving, cancels the press
    /// at once and does not seek.
    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { pressChanged() } }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        pressIsPointer = touches.first?.type == .indirectPointer
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        isEndingTouch = true
        defer { isEndingTouch = false }
        super.touchesEnded(touches, with: event)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            isHighlighted = false
            isHovered = false
        }
    }

    private func pressChanged() {
        pressRelease?.cancel()
        pressRelease = nil
        if isHighlighted {
            pressedAt = CACurrentMediaTime()
            setPressed(true)
            return
        }
        // Only a tap keeps showing its press; a cancelled one ends now.
        let remaining = isEndingTouch && window != nil
            ? Self.quickTapPress - (CACurrentMediaTime() - pressedAt) : 0
        guard remaining > 0 else {
            setPressed(false)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            // A newer press owns the line now.
            guard let self, !self.isHighlighted else { return }
            self.setPressed(false)
        }
        pressRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func setPressed(_ pressed: Bool) {
        let press: Press = !pressed ? .none : pressIsPointer ? .pointer : .touch
        // The host holds everything the line draws but the box.
        UIView.performWithoutAnimation { blur.view.alpha = press == .touch ? 0.6 : 1 }
        guard press != self.press else { return }
        self.press = press
        // A touch shows the box at once, as the dim, so a quick tap's short
        // press shows it too.
        updateBox(animated: press != .touch)
    }

    /// Fades the box to the hover or press white over 0.25s, as the web's
    /// `background-color` transition, from whatever shows now. One box per
    /// line: a press wins over hover, and a touch leaves nothing behind once
    /// it ends, unlike a phone browser's sticky `:hover`.
    private func updateBox(animated: Bool = true) {
        let state: LyricsHoverBox.State = switch press {
        case .pointer: .pressed
        case .touch: .hovered
        case .none: isHovered ? .hovered : .hidden
        }
        guard state != boxState else { return }
        boxState = state
        let box = box ?? makeBox()
        let color = UIColor(white: 1, alpha: LyricsHoverBox.alpha(state))
        let shown = box.layer.presentation()?.backgroundColor ?? box.layer.backgroundColor
        UIView.performWithoutAnimation { box.backgroundColor = color }
        box.layer.removeAnimation(forKey: "hover")
        guard animated, window != nil else { return }
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = shown
        fade.toValue = color.cgColor
        fade.duration = LyricsHoverBox.fadeDuration
        let curve = LyricsHoverBox.fadeCurve
        fade.timingFunction = CAMediaTimingFunction(controlPoints: curve.x1, curve.y1, curve.x2, curve.y2)
        box.layer.add(fade, forKey: "hover")
    }

    private func makeBox() -> UIView {
        let box = UIView(frame: bounds)
        box.isUserInteractionEnabled = false
        box.backgroundColor = UIColor(white: 1, alpha: 0)
        box.layer.cornerRadius = boxCorner
        box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        insertSubview(box, at: 0)
        self.box = box
        return box
    }

    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchUpInside)
        return true
    }

    /// Lays the text out at `width` and returns the line's height, padding
    /// included, at the focused size.
    func configure(metrics: LyricsLineMetrics, width: CGFloat) -> CGFloat {
        let textWidth = max(1, width - metrics.horizontal * 2)
        var y = metrics.vertical
        func layout(_ label: UILabel, _ text: String?, font: UIFont, lineSpacing: CGFloat) {
            guard let text else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineSpacing = lineSpacing
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: font, .paragraphStyle: paragraph,
            ])
            let height = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
            let frame = CGRect(x: metrics.horizontal, y: y, width: textWidth, height: height)
            label.bounds = CGRect(origin: .zero, size: frame.size)
            label.center = CGPoint(
                x: frame.minX + frame.width * label.layer.anchorPoint.x,
                y: frame.minY + frame.height * label.layer.anchorPoint.y
            )
            y += height
        }
        let sub = UIFont.systemFont(ofSize: metrics.sub)
        layout(romanization, romanizationText, font: sub, lineSpacing: metrics.subLineSpacing)
        layout(original, originalText, font: .systemFont(ofSize: metrics.main, weight: .semibold), lineSpacing: 0)
        layout(translation, translationText, font: sub, lineSpacing: metrics.subLineSpacing)
        size = CGSize(width: width, height: y + metrics.vertical)
        bounds = CGRect(origin: .zero, size: size)
        blur.view.frame = bounds
        boxCorner = LyricsHoverBox.cornerRadius(base: metrics.base)
        if let box {
            box.frame = bounds
            box.layer.cornerRadius = boxCorner
        }
        updateBlur(animated: false)
        center = CGPoint(x: 0, y: top + size.height / 2)
        return size.height
    }

    /// The engine's natural top, spring offset and scale; the scale is about
    /// the leading edge.
    func place(top: CGFloat?, offset: CGFloat, scale: CGFloat) {
        if let top, top != self.top {
            self.top = top
            center = CGPoint(x: 0, y: top + size.height / 2)
        }
        transform = CGAffineTransform(translationX: 0, y: offset).scaledBy(x: scale, y: scale)
    }

    private func updateBlur(animated: Bool) {
        blur.rootView = LyricBlurView(content: host, size: size, radius: blurRadius, animates: animated)
    }

    func setAppearance(_ appearance: LyricsLineAppearance) {
        guard appearance != self.appearance else { return }
        let previous = self.appearance
        self.appearance = appearance
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        accessibilityTraits = appearance.isActive ? [.button, .selected] : .button

        // Blur.
        let radius = CGFloat(appearance.blur)
        if radius != blurRadius {
            blurRadius = radius
            updateBlur(animated: previous != nil && !reduceMotion)
        }

        // Emphasis of the original.
        guard previous?.isActive != appearance.isActive else { return }
        let active = appearance.isActive
        let scale = active || reduceMotion ? 1 : CGFloat(LyricsMetrics.inactiveMainScale)
        let alpha: CGFloat = active ? 0.85 : 0.2
        guard previous != nil else {
            original.transform = CGAffineTransform(scaleX: scale, y: scale)
            original.alpha = alpha
            return
        }
        if reduceMotion {
            original.transform = .identity
            UIView.animate(withDuration: 0.15, delay: 0, options: [.curveLinear, .beginFromCurrentState]) {
                self.original.alpha = alpha
            }
            return
        }
        let scaleAnimator = UIViewPropertyAnimator(
            duration: 0.42,
            timingParameters: UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.16, y: 1), controlPoint2: CGPoint(x: 0.3, y: 1)
            )
        )
        scaleAnimator.addAnimations { self.original.transform = CGAffineTransform(scaleX: scale, y: scale) }
        scaleAnimator.startAnimation()
        UIView.animate(withDuration: 0.3, delay: 0.1, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.original.alpha = alpha
        }
    }
}

/// A lyric line's labels at their laid-out size, blurred: the blur eases
/// over 0.2s, as the SwiftUI player did.
private struct LyricBlurView: View {
    let content: UIView
    let size: CGSize
    let radius: CGFloat
    let animates: Bool

    var body: some View {
        LyricBlurContent(view: content)
            .frame(width: size.width, height: size.height)
            .blur(radius: radius)
            .animation(animates ? .easeOut(duration: 0.2) : nil, value: radius)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

private struct LyricBlurContent: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// The three dots shown while a long instrumental plays.
private final class LyricsDotsView: UIView {
    private let circles = (0..<3).map { _ in UIView() }
    private var metrics: LyricsLineMetrics?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        for circle in circles {
            circle.backgroundColor = .white
            addSubview(circle)
        }
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(metrics: LyricsLineMetrics) {
        self.metrics = metrics
        let diameter = metrics.dotDiameter
        let spacing = metrics.dotSpacing
        let padding = CGFloat(metrics.base) * 0.75
        let width = padding * 2 + diameter * 3 + spacing * 2
        let height = CGFloat(metrics.dotsHeight)
        transform = .identity
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for (index, circle) in circles.enumerated() {
            circle.frame = CGRect(
                x: padding + CGFloat(index) * (diameter + spacing), y: (height - diameter) / 2,
                width: diameter, height: diameter
            )
            circle.layer.cornerRadius = diameter / 2
        }
    }

    func apply(_ state: LyricsDotsState) {
        isHidden = !state.isVisible
        guard state.isVisible else { return }
        center = CGPoint(x: bounds.width / 2, y: CGFloat(state.top) + bounds.height / 2)
        let scale = CGFloat(state.scale)
        transform = CGAffineTransform(scaleX: max(scale, 0.0001), y: max(scale, 0.0001))
        for (index, circle) in circles.enumerated() {
            circle.alpha = CGFloat(state.opacities[index])
        }
    }
}

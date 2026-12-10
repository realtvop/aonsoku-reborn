import AonsokuKit
import UIKit

/// The song's title and second line in the collapsed player, with the
/// neighboring songs beside it for paging: dragging left shows the next
/// queued song, right the previous one in the history, and a committed swipe
/// plays it. The cover and the controls stay where they are. The pages are
/// clipped on the right; on the left they may overflow by `leadingOverflow`
/// into the space beside the cover.
final class PlayerTrackPager: UIView, UIGestureRecognizerDelegate {
    struct Style {
        var titleFont: UIFont
        var subtitleFont: UIFont
        var spacing: CGFloat
        var subtitleColor: UIColor
        /// The iPad bar shows a moon before the second line while the sleep
        /// timer runs.
        var showsSleepTimer = false
    }

    private struct Metadata: Equatable {
        enum Subtitle: Equatable {
            case device(String)
            case text(String)
        }

        var title: String
        var subtitle: Subtitle?
    }

    private struct Destination {
        let entry: QueueEntry
        let metadata: Metadata
    }

    private struct SwipeContext {
        let current: Metadata
        let previous: Destination?
        let next: Destination?

        func destination(isNext: Bool) -> Destination? { isNext ? next : previous }
    }

    private let context: AppContext
    private let clip = UIView()
    private let current: PageView
    private let previousPage: PageView
    private let nextPage: PageView
    private var swipe: SwipeContext?
    private var offset: CGFloat = 0
    private var armed: Bool?
    private var settleTask: Task<Void, Never>?
    private var lastSongId: String?
    private let trackSpacing: CGFloat = 32

    var leadingOverflow: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    var style: Style {
        didSet { [current, previousPage, nextPage].forEach { $0.style = style } }
    }

    /// The marquee runs only while the collapsed player shows.
    var isMarqueeVisible = true {
        didSet { if isMarqueeVisible != oldValue { updateActivity() } }
    }

    private(set) lazy var pan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    init(context: AppContext, style: Style) {
        self.context = context
        self.style = style
        current = PageView(style: style)
        previousPage = PageView(style: style)
        nextPage = PageView(style: style)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clip.clipsToBounds = true
        addSubview(clip)
        for page in [previousPage, current, nextPage] { clip.addSubview(page) }
        previousPage.accessibilityElementsHidden = true
        nextPage.accessibilityElementsHidden = true
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Adds the paging pan to `host`, the area a swipe starts in.
    func attach(to host: UIView) {
        host.addGestureRecognizer(pan)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = CGRect(
            x: -leadingOverflow, y: 0, width: bounds.width + leadingOverflow, height: bounds.height
        )
        layoutPages()
    }

    private func layoutPages() {
        let width = bounds.width
        let stride = width + trackSpacing
        let origin = leadingOverflow
        current.frame = CGRect(x: origin + offset, y: 0, width: width, height: bounds.height)
        previousPage.frame = current.frame.offsetBy(dx: -stride, dy: 0)
        nextPage.frame = current.frame.offsetBy(dx: stride, dy: 0)
    }

    private func follow() {
        let player = context.player
        let songId = player.currentSong?.id
        let metadata = currentMetadata()
        let sleeping = player.sleepTimer.isActive
        if songId != lastSongId {
            lastSongId = songId
            if settleTask == nil, swipe != nil { reset(animated: false) }
        }
        current.show(metadata, sleeping: style.showsSleepTimer && sleeping)
        accessibilityLabel = metadata.title
        updateActivity()
    }

    private func updateActivity() {
        current.isActive = isMarqueeVisible && swipe == nil
        previousPage.isActive = false
        nextPage.isActive = false
    }

    private func currentMetadata() -> Metadata {
        let player = context.player
        let t = context.t
        let subtitle: Metadata.Subtitle? = switch PlayerTitles.barSubtitle(player, t) {
        case let .device(name): .device(name)
        case let .text(text): .text(text)
        case nil: nil
        }
        return Metadata(title: PlayerTitles.title(player, t), subtitle: subtitle)
    }

    private func makeSwipeContext() -> SwipeContext {
        peek {
            let player = context.player
            let queue = player.queue
            let next = queue.userQueue.first ?? queue.upNext.first
                ?? (player.repeatMode == .all && !player.isShuffleActive ? queue.history.first : nil)
            return SwipeContext(
                current: currentMetadata(),
                previous: queue.history.last.map(destination),
                next: next.map(destination)
            )
        }
    }

    private func destination(_ entry: QueueEntry) -> Destination {
        Destination(
            entry: entry,
            metadata: Metadata(title: entry.song.title, subtitle: .text(PlayerTitles.subtitle(of: entry.song)))
        )
    }

    // MARK: Swiping

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan, settleTask == nil else { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    private var swipeThreshold: CGFloat {
        min(max(bounds.width * 0.24, 36), 72)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: self)
        switch pan.state {
        case .began, .changed:
            guard settleTask == nil else { return }
            if swipe == nil {
                let context = makeSwipeContext()
                swipe = context
                current.show(context.current, sleeping: current.isSleeping)
                previousPage.show(context.previous?.metadata, sleeping: false)
                nextPage.show(context.next?.metadata, sleeping: false)
                updateActivity()
            }
            guard let swipe else { return }
            let isNext = translation.x < 0
            let width = max(bounds.width, 1) + trackSpacing
            let limited = min(max(translation.x, -width), width)
            offset = swipe.destination(isNext: isNext) == nil ? limited * 0.12 : limited
            layoutPages()
            let crossed = abs(translation.x) >= swipeThreshold && swipe.destination(isNext: isNext) != nil
            if crossed {
                if armed != isNext {
                    armed = isNext
                    context.haptic(.selection)
                }
            } else {
                armed = nil
            }
        case .ended:
            guard settleTask == nil, let swipe else { return reset(animated: true) }
            let isNext = translation.x < 0
            guard let destination = swipe.destination(isNext: isNext) else { return reset(animated: true) }
            let distance = abs(translation.x)
            let velocity = pan.velocity(in: self).x
            // SwiftUI's predicted end: where the finger would stop.
            let projected = abs(translation.x + velocity * 0.25)
            let commits = distance >= swipeThreshold
                || (distance >= 12 && projected >= max(bounds.width * 0.65, 60))
            guard commits else { return reset(animated: true) }
            if armed != isNext { context.haptic(.selection) }
            armed = nil
            settle(on: destination, isNext: isNext)
        default:
            if settleTask == nil { reset(animated: true) }
        }
    }

    private func settle(on destination: Destination, isNext: Bool) {
        let width = max(bounds.width, 1) + trackSpacing
        offset = isNext ? -width : width
        UIView.animate(PlayerSpring(duration: 0.24, bounce: 0.05)) { self.layoutPages() }
        let target = destination.entry.song.id
        let player = context.player
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            if peek({ player.currentSong?.id }) != target {
                try? await Task.sleep(for: .milliseconds(600))
            }
            guard !Task.isCancelled, let self else { return }
            self.settleTask = nil
            self.reset(animated: false)
        }
        if isNext {
            player.next()
        } else {
            player.play(entry: destination.entry)
        }
    }

    private func reset(animated: Bool) {
        armed = nil
        offset = 0
        swipe = nil
        if animated {
            UIView.animate(PlayerSpring(duration: 0.22, bounce: 0.08)) { self.layoutPages() }
        } else {
            layer.removeAllAnimations()
            [current, previousPage, nextPage].forEach { $0.layer.removeAllAnimations() }
            layoutPages()
        }
        follow()
    }

    // MARK: Page

    /// A title over a second line, each scrolling when it does not fit.
    private final class PageView: UIView {
        private let title = MarqueeLabel()
        private let subtitle = MarqueeLabel()
        private let icons = UIImageView()
        private let moon = UIImageView(image: UIImage(systemName: "moon.zzz.fill"))
        private(set) var isSleeping = false
        private var metadata: Metadata?

        var style: Style {
            didSet { applyStyle() }
        }

        var isActive = false {
            didSet {
                title.isActive = isActive
                subtitle.isActive = isActive
            }
        }

        init(style: Style) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            for label in [title, subtitle] {
                label.respectsReduceMotion = false
                label.isActive = false
                addSubview(label)
            }
            icons.contentMode = .scaleAspectFit
            addSubview(icons)
            moon.contentMode = .scaleAspectFit
            addSubview(moon)
            applyStyle()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        private func applyStyle() {
            title.font = style.titleFont
            title.textColor = .label
            subtitle.font = style.subtitleFont
            subtitle.textColor = style.subtitleColor
            icons.tintColor = style.subtitleColor
            moon.tintColor = style.subtitleColor
            let configuration = UIImage.SymbolConfiguration(font: style.subtitleFont)
            icons.preferredSymbolConfiguration = configuration
            moon.preferredSymbolConfiguration = configuration
            setNeedsLayout()
        }

        func show(_ metadata: Metadata?, sleeping: Bool) {
            isHidden = metadata == nil
            guard let metadata else { return }
            self.metadata = metadata
            isSleeping = sleeping
            title.text = metadata.title
            switch metadata.subtitle {
            case let .device(name):
                subtitle.text = name
                icons.image = UIImage(systemName: "hifispeaker.fill")
                icons.isHidden = false
                subtitle.isHidden = false
            case let .text(text):
                subtitle.text = text
                icons.isHidden = true
                subtitle.isHidden = false
            case nil:
                subtitle.text = ""
                icons.isHidden = true
                subtitle.isHidden = true
            }
            moon.isHidden = !sleeping
            isAccessibilityElement = true
            accessibilityLabel = [metadata.title, subtitle.isHidden ? nil : subtitle.text]
                .compactMap { $0 }.joined(separator: ", ")
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let titleHeight = ceil(style.titleFont.lineHeight)
            let subtitleHeight = subtitle.isHidden ? 0 : ceil(style.subtitleFont.lineHeight)
            let spacing = subtitle.isHidden ? 0 : style.spacing
            let total = titleHeight + spacing + subtitleHeight
            var y = (bounds.height - total) / 2
            title.frame = CGRect(x: 0, y: y, width: bounds.width, height: titleHeight)
            y += titleHeight + spacing
            var x: CGFloat = 0
            let iconSide = subtitleHeight
            if !moon.isHidden {
                moon.frame = CGRect(x: x, y: y, width: iconSide, height: subtitleHeight)
                x += iconSide + 4
            }
            if !icons.isHidden {
                icons.frame = CGRect(x: x, y: y, width: iconSide, height: subtitleHeight)
                x += iconSide + 4
            }
            subtitle.frame = CGRect(x: x, y: y, width: max(bounds.width - x, 0), height: subtitleHeight)
        }
    }
}

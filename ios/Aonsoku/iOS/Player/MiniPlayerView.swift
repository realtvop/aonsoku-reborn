import AonsokuKit
import UIKit

/// The mini player's controls in the tab bar accessory, as in Apple Music:
/// room for the cover, the song, Play/Pause and Next. A tap opens Now
/// Playing; a horizontal swipe pages through the queue. As the tab bar
/// minimizes (`compactProgress` toward 1) everything shrinks with the
/// accessory and Next leaves, without switching layouts.
final class MiniPlayerView: UIView {
    /// The content's height inside the accessory.
    static let contentHeight: CGFloat = 36

    /// The cover's place in an accessory frame.
    static func artworkFrame(in accessory: CGRect, compactProgress: CGFloat) -> CGRect {
        let side = artworkSide(compactProgress)
        return CGRect(
            x: accessory.minX + leadingPadding(compactProgress), y: accessory.midY - side / 2,
            width: side, height: side
        )
    }

    private static func artworkSide(_ progress: CGFloat) -> CGFloat { 30 - 6 * progress }
    private static func leadingPadding(_ progress: CGFloat) -> CGFloat { 20 - 6 * progress }

    private let context: AppContext
    let pager: PlayerTrackPager
    private let playButton: PlayerSymbolButton
    private let nextButton: PlayerSymbolButton
    private var appliedProgress: CGFloat = -1

    var compactProgress: CGFloat = 0 {
        didSet {
            guard compactProgress != oldValue else { return }
            setNeedsLayout()
        }
    }

    var onOpen: (() -> Void)?

    init(context: AppContext) {
        self.context = context
        pager = PlayerTrackPager(context: context, style: Self.style(progress: 0))
        pager.leadingOverflow = 16
        playButton = PlayerSymbolButton(
            symbol: "play.fill", configuration: UIImage.SymbolConfiguration(pointSize: 24),
            look: .feedback, tint: .label
        )
        nextButton = PlayerSymbolButton(
            symbol: "forward.fill",
            configuration: UIImage.SymbolConfiguration(pointSize: Self.scaled(24, .title3)),
            look: .feedback, tint: .label
        )
        super.init(frame: .zero)
        addSubview(pager)
        addSubview(playButton)
        addSubview(nextButton)
        let player = context.player
        playButton.addAction(UIAction { _ in player.togglePlayPause() }, for: .primaryActionTriggered)
        nextButton.addAction(UIAction { _ in player.next() }, for: .primaryActionTriggered)
        nextButton.accessibilityLabel = context.t("player.tooltips.next")
        pager.attach(to: self)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: context.t("fullscreen.switchButton")) { [weak self] _ in
                self?.onOpen?()
                return true
            },
        ]
        observe { [weak self] in self?.follow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func scaled(_ size: CGFloat, _ style: UIFont.TextStyle) -> CGFloat {
        UIFontMetrics(forTextStyle: style).scaledValue(for: size)
    }

    private static func mix(_ expanded: CGFloat, _ compact: CGFloat, _ progress: CGFloat) -> CGFloat {
        expanded + (compact - expanded) * progress
    }

    private static func style(progress: CGFloat) -> PlayerTrackPager.Style {
        PlayerTrackPager.Style(
            titleFont: .systemFont(
                ofSize: mix(scaled(13, .footnote), scaled(12, .caption1), progress), weight: .semibold
            ),
            subtitleFont: .systemFont(ofSize: mix(scaled(12, .caption1), scaled(11, .caption2), progress)),
            spacing: mix(1, 0, progress),
            subtitleColor: .label
        )
    }

    @objc private func tapped() {
        onOpen?()
    }

    private func follow() {
        let isPlaying = context.player.isPlaying
        playButton.setSymbol(isPlaying ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = context.t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            appliedProgress = -1
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let progress = min(max(compactProgress, 0), 1)
        if progress != appliedProgress {
            appliedProgress = progress
            pager.style = Self.style(progress: progress)
            playButton.setSymbol(
                playButton.symbolName,
                configuration: UIImage.SymbolConfiguration(
                    pointSize: Self.mix(Self.scaled(24, .title3), Self.scaled(21, .body), progress)
                )
            )
        }
        let height = bounds.height
        let leading = Self.leadingPadding(progress)
        let trailing = Self.mix(7, 3, progress)
        let spacing = Self.mix(10, 7, progress)
        let side = Self.artworkSide(progress)
        let nextWidth = Self.mix(44, 0, progress)
        let controlSpacing = Self.mix(10, 0, progress)
        let controlsWidth = 44 + controlSpacing + nextWidth
        let controlsX = bounds.width - trailing - controlsWidth
        playButton.frame = CGRect(x: controlsX, y: (height - 44) / 2, width: 44, height: 44)
        nextButton.frame = CGRect(
            x: playButton.frame.maxX + controlSpacing, y: (height - 44) / 2, width: 44, height: 44
        )
        nextButton.alpha = 1 - progress
        nextButton.isUserInteractionEnabled = progress == 0
        nextButton.accessibilityElementsHidden = progress > 0
        nextButton.isAccessibilityElement = progress == 0
        let pagerX = leading + side + spacing
        let pagerHeight = Self.mix(32, 28, progress)
        pager.frame = CGRect(
            x: pagerX, y: (height - pagerHeight) / 2,
            width: max(controlsX - 4 - pagerX, 0), height: pagerHeight
        )
        // Next folds away to the right as it leaves.
        nextButton.layer.mask = nil
        if progress > 0 {
            let mask = CALayer()
            mask.backgroundColor = UIColor.black.cgColor
            mask.frame = CGRect(x: 0, y: 0, width: nextWidth, height: 44)
            nextButton.layer.mask = mask
        }
    }
}

import AonsokuKit
import UIKit

/// The iPad's floating player bar, after Apple Music's: Shuffle, the
/// transport and Repeat; room for the cover, then the song; then Favorite,
/// More, Lyrics, Queue and Devices. Narrow bars drop Shuffle, Repeat,
/// Favorite and Devices (`PlayerBarLayout`). Play is a plain primary-colored
/// symbol and active modes carry the web player's dot. A tap on the song
/// opens Now Playing; Lyrics and Queue open it on their page.
final class PadPlayerBarView: UIView {
    private let context: AppContext
    private let shuffle: PlayerModeButton
    private let repeatButton: PlayerModeButton
    private let previousButton: PlayerSymbolButton
    private let playButton: PlayerSymbolButton
    private let nextButton: PlayerSymbolButton
    private let songArea = UIView()
    let pager: PlayerTrackPager
    private let favorite: PlayerFavoriteButton
    private let more: PadPlayerMoreMenuButton
    private let lyricsButton: PlayerSymbolButton
    private let queueButton: PlayerSymbolButton
    private let devicesButton: PlayerSymbolButton
    private var showsFavorite = false
    private var showsDevices = false
    private var isPlaying = false

    var onOpen: (() -> Void)?
    var onOpenPanel: ((NowPlayingPanel) -> Void)?

    init(context: AppContext) {
        self.context = context
        let t = context.t
        shuffle = PlayerModeButton(
            context: context, mode: .shuffle, symbolSize: 13, dotSize: 3.5, dotOffsetY: -7.5
        )
        repeatButton = PlayerModeButton(
            context: context, mode: .repeat, symbolSize: 13, dotSize: 3.5, dotOffsetY: -7.5
        )
        previousButton = Self.barButton("backward.fill", size: 19)
        playButton = PlayerSymbolButton(
            symbol: "play.fill", configuration: UIImage.SymbolConfiguration(pointSize: 34, weight: .bold),
            look: .bar(pressedScale: 0.9), tint: .label
        )
        nextButton = Self.barButton("forward.fill", size: 19)
        pager = PlayerTrackPager(context: context, style: PlayerTrackPager.Style(
            titleFont: .systemFont(
                ofSize: min(UIFontMetrics(forTextStyle: .body).scaledValue(for: 16), 19), weight: .semibold
            ),
            subtitleFont: .systemFont(ofSize: min(UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 14), 17)),
            spacing: 2,
            subtitleColor: .secondaryLabel,
            showsSleepTimer: true
        ))
        favorite = PlayerFavoriteButton(context: context, pointSize: 17, look: .bar(pressedScale: 0.88), tint: .label)
        favorite.tintColorWhenOff = .label
        more = PadPlayerMoreMenuButton()
        lyricsButton = Self.barButton("quote.bubble", size: 17)
        queueButton = Self.barButton("list.bullet", size: 17)
        devicesButton = Self.barButton("hifispeaker.and.homepod", size: 16)
        super.init(frame: .zero)

        for view: UIView in [
            shuffle, previousButton, playButton, nextButton, repeatButton, songArea, pager,
            favorite, more, lyricsButton, queueButton, devicesButton,
        ] {
            addSubview(view)
        }
        let player = context.player
        let router = context.router
        previousButton.addAction(UIAction { _ in player.previous() }, for: .primaryActionTriggered)
        playButton.addAction(UIAction { _ in player.togglePlayPause() }, for: .primaryActionTriggered)
        nextButton.addAction(UIAction { _ in player.next() }, for: .primaryActionTriggered)
        lyricsButton.addAction(UIAction { [weak self] _ in self?.onOpenPanel?(.lyrics) }, for: .primaryActionTriggered)
        queueButton.addAction(UIAction { [weak self] _ in self?.onOpenPanel?(.queue) }, for: .primaryActionTriggered)
        devicesButton.addAction(UIAction { _ in router.present(.devices) }, for: .primaryActionTriggered)
        label(previousButton, t("player.tooltips.previous"))
        label(nextButton, t("player.tooltips.next"))
        label(lyricsButton, t("fullscreen.lyrics"))
        label(queueButton, t("fullscreen.queue"))
        label(devicesButton, t("settings.crossDevice.title"))
        more.menuElements = { [context] in PlayerMenus.padMore(context: context) }

        songArea.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        pager.attach(to: songArea)
        songArea.isAccessibilityElement = true
        songArea.accessibilityTraits = .button
        songArea.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: t("fullscreen.switchButton")) { [weak self] _ in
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

    private static func barButton(_ symbol: String, size: CGFloat) -> PlayerSymbolButton {
        PlayerSymbolButton(
            symbol: symbol, configuration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold),
            look: .bar(pressedScale: 0.88), tint: .label
        )
    }

    private func label(_ button: UIButton, _ text: String) {
        button.accessibilityLabel = text
        button.toolTip = text
    }

    @objc private func tapped() {
        onOpen?()
    }

    override func accessibilityActivate() -> Bool {
        onOpen?()
        return true
    }

    private func follow() {
        let player = context.player
        let t = context.t
        let hasMedia = player.hasMedia
        let isRadio = player.isRadio
        let song = player.currentSong
        isPlaying = player.isPlaying
        playButton.setSymbol(isPlaying ? "pause.fill" : "play.fill")
        label(playButton, t(isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
        for button in [previousButton, playButton, nextButton, shuffle, repeatButton] as [UIButton] {
            button.isEnabled = hasMedia && (button !== shuffle && button !== repeatButton || !isRadio)
        }
        lyricsButton.isEnabled = hasMedia && !isRadio
        queueButton.isEnabled = hasMedia && !isRadio
        more.isEnabled = hasMedia
        more.updateAppearance(animated: false)
        let optionsLabel = PlayerTitles.optionsLabel(player, t)
        more.accessibilityLabel = optionsLabel
        more.toolTip = optionsLabel
        favorite.songID = song.flatMap { $0.isCompanionPreview ? nil : $0.id }
        showsFavorite = song.map { !$0.isCompanionPreview } ?? false
        let isRemote = player.target.isRemote
        showsDevices = isRemote
        devicesButton.setSymbol(isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod")
        devicesButton.symbolView.tintColor = isRemote ? .theme(.primary) : .label
        songArea.accessibilityLabel = PlayerTitles.title(player, t)
        songArea.accessibilityValue = PlayerTitles.barSubtitle(player, t)?.text
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = PlayerBarLayout(width: bounds.width)
        let height = bounds.height
        let buttonY = (height - PlayerBarLayout.buttonHeight) / 2
        var x = PlayerBarLayout.horizontalPadding
        let spacing = PlayerBarLayout.transportSpacing
        shuffle.isHidden = !layout.showsModeButtons
        repeatButton.isHidden = !layout.showsModeButtons
        if layout.showsModeButtons {
            shuffle.frame = CGRect(x: x, y: buttonY, width: PlayerBarLayout.modeButtonWidth, height: 44)
            x = shuffle.frame.maxX + spacing
        }
        previousButton.frame = CGRect(x: x, y: buttonY, width: PlayerBarLayout.skipButtonWidth, height: 44)
        x = previousButton.frame.maxX + spacing
        playButton.frame = CGRect(
            x: x, y: (height - 52) / 2, width: PlayerBarLayout.playButtonWidth, height: 52
        )
        // The play triangle's visual center sits right of its frame's.
        playButton.symbolOffset = CGPoint(x: isPlaying ? 0 : 2, y: 0)
        x = playButton.frame.maxX + spacing
        nextButton.frame = CGRect(x: x, y: buttonY, width: PlayerBarLayout.skipButtonWidth, height: 44)
        x = nextButton.frame.maxX + spacing
        if layout.showsModeButtons {
            repeatButton.frame = CGRect(x: x, y: buttonY, width: PlayerBarLayout.modeButtonWidth, height: 44)
        }

        // Actions from the trailing edge.
        var trailing = bounds.width - PlayerBarLayout.horizontalPadding
        let actionWidth = PlayerBarLayout.actionWidth
        let actionSpacing = PlayerBarLayout.actionSpacing
        func placeAction(_ view: UIView, visible: Bool) {
            view.isHidden = !visible
            guard visible else { return }
            view.frame = CGRect(x: trailing - actionWidth, y: buttonY, width: actionWidth, height: 44)
            trailing = view.frame.minX - actionSpacing
        }
        placeAction(devicesButton, visible: layout.showsSecondaryActions || showsDevices)
        placeAction(queueButton, visible: true)
        placeAction(lyricsButton, visible: true)
        placeAction(more, visible: true)
        placeAction(favorite, visible: layout.showsSecondaryActions && showsFavorite)
        trailing += actionSpacing

        let songLeading = layout.songLeading
        let songTrailing = trailing - PlayerBarLayout.clusterSpacing
        songArea.frame = CGRect(x: songLeading, y: 0, width: max(songTrailing - songLeading, 0), height: height)
        let pagerX = songLeading + PlayerBarLayout.artworkSide + PlayerBarLayout.songSpacing
        pager.frame = CGRect(
            x: pagerX, y: 0, width: max(songTrailing - PlayerBarLayout.songTrailing - pagerX, 0), height: height
        )
    }
}

/// The iPad bar's More button. It opens the system menu, Liquid Glass on
/// iPadOS 26, from a point just above the bar's capsule instead of from the
/// button itself, so the menu grows above the bar rather than over it and
/// the bar's glass stays where it is.
final class PadPlayerMoreMenuButton: UIButton {
    var menuElements: (() -> [UIMenuElement])?

    private let icon: UIImageView = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        let view = UIImageView(image: UIImage(systemName: "ellipsis", withConfiguration: configuration))
        view.tintColor = .label
        view.contentMode = .center
        view.isUserInteractionEnabled = false
        return view
    }()

    private var isMenuOpen = false

    /// How far above the capsule's top edge the menu starts.
    private static let menuClearance: CGFloat = 12

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        addSubview(icon)
        showsMenuAsPrimaryAction = true
        menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.menuElements?() ?? [])
            },
        ])
        isPointerInteractionEnabled = true
        pointerStyleProvider = { button, _, _ in
            let side = min(button.bounds.width, button.bounds.height)
            let circle = CGRect(
                x: button.bounds.midX - side / 2, y: button.bounds.midY - side / 2,
                width: side, height: side
            )
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(ovalIn: circle)
            return UIPointerStyle(effect: .highlight(UITargetedPreview(view: button, parameters: parameters)))
        }
        updateAppearance(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = bounds
    }

    override var isHighlighted: Bool {
        didSet {
            if oldValue != isHighlighted { updateAppearance(animated: true) }
        }
    }

    func updateAppearance(animated: Bool) {
        let isPressed = isHighlighted || isMenuOpen
        let alpha: CGFloat = isEnabled ? (isPressed ? 0.55 : 1) : 0.35
        let transform = isPressed ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity
        let apply = {
            self.icon.alpha = alpha
            self.icon.transform = transform
        }
        guard animated else { return apply() }
        UIView.animate(PlayerMotion.press, animations: apply)
    }

    // MARK: Menu placement

    /// The point above the capsule, in this button's coordinates. The button
    /// is centered vertically in the bar.
    private var menuAnchor: CGPoint {
        let barTop = bounds.midY - PlayerBarLayout.height / 2
        return CGPoint(x: bounds.midX, y: barTop - Self.menuClearance)
    }

    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        menuAnchor
    }

    /// The menu grows out of, and shrinks back into, this preview: a clear
    /// sliver above the capsule, so neither the button nor the bar's glass is
    /// lifted into the menu.
    private func anchorPreview() -> UITargetedPreview {
        let sliver = UIView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: 1))
        sliver.backgroundColor = .clear
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = UIBezierPath()
        let anchor = menuAnchor
        return UITargetedPreview(
            view: sliver,
            parameters: parameters,
            target: UIPreviewTarget(container: self, center: CGPoint(x: anchor.x, y: anchor.y - 0.5))
        )
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        anchorPreview()
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        anchorPreview()
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        isMenuOpen = true
        updateAppearance(animated: true)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        isMenuOpen = false
        updateAppearance(animated: true)
    }
}

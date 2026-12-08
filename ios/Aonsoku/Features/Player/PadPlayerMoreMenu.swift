#if os(iOS)
import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// The iPad bar's More button. It opens the system menu, Liquid Glass on
/// iPadOS 26, from a point just above the bar's capsule instead of from the
/// button itself, so the menu grows above the bar rather than over it and the
/// bar's glass stays where it is.
struct PadPlayerMoreButton: View {
    let label: String
    let isEnabled: Bool

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t

    var body: some View {
        PadPlayerMoreButtonRepresentable(
            label: label,
            isEnabled: isEnabled,
            menuElements: menuElements
        )
        .frame(width: PadPlayerBarLayout.actionWidth, height: 44)
    }

    private func menuElements() -> [UIMenuElement] {
        // A Companion preview has no library actions and no lyrics.
        guard let song = player.currentSong, !song.isCompanionPreview else {
            return [UIMenu(options: .displayInline, children: [sleepTimerMenu()])]
        }

        let isFavorite = favorites.isFavorite(.song, id: song.id)
        let quickActions = UIMenu(
            options: .displayInline,
            preferredElementSize: .medium,
            children: [
                UIAction(
                    title: t(isFavorite ? "options.unlike" : "options.like"),
                    image: UIImage(systemName: isFavorite ? "heart.slash" : "heart")
                ) { _ in
                    Task { await favorites.toggle(.song, id: song.id) }
                },
                UIAction(
                    title: t("options.playlist.add"),
                    image: UIImage(systemName: "text.badge.plus")
                ) { _ in
                    router.present(.addToPlaylist([song]))
                },
            ]
        )

        let playback = UIMenu(options: .displayInline, children: [
            sleepTimerMenu(),
            UIAction(
                title: t("fullscreen.selectLyrics"),
                image: UIImage(systemName: "quote.bubble")
            ) { _ in
                router.present(.lyricsSettings)
            },
        ])

        var details: [UIMenuElement] = []
        if let albumId = song.albumId {
            details.append(UIAction(
                title: t("options.goto.album"),
                image: UIImage(systemName: "square.stack")
            ) { _ in
                router.navigate(to: .album(id: albumId, preview: nil))
            })
        }
        if let artistId = song.artistId {
            details.append(UIAction(
                title: t("options.goto.artist"),
                image: UIImage(systemName: "music.mic")
            ) { _ in
                router.navigate(to: .artist(id: artistId, name: song.artist))
            })
        }
        details.append(UIAction(
            title: t("options.info"),
            image: UIImage(systemName: "info.circle")
        ) { _ in
            router.present(.songInfo(song))
        })

        let download: UIAction
        switch downloads.state(ofSong: song.id) {
        case .cached(.explicit, _), .downloading:
            download = UIAction(
                title: t("options.removeDownload"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                Task { await downloads.remove(songIds: [song.id]) }
            }
        default:
            download = UIAction(
                title: t("options.download"),
                image: UIImage(systemName: "arrow.down.circle")
            ) { _ in
                Task { await downloads.download(songs: [song]) }
            }
        }

        return [
            quickActions,
            playback,
            UIMenu(options: .displayInline, children: details),
            UIMenu(options: .displayInline, children: [download]),
        ]
    }

    private func sleepTimerMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        if player.sleepTimer.isActive {
            children.append(UIAction(
                title: t("player.sleepTimer.cancel"),
                image: UIImage(systemName: "xmark.circle"),
                attributes: .destructive
            ) { _ in
                player.cancelSleepTimer()
            })
        }
        var presets: [UIMenuElement] = SleepTimerState.presetMinutes.map { minutes in
            UIAction(title: t("player.sleepTimer.minutes", ["count": String(minutes)])) { _ in
                player.setSleepTimer(minutes: minutes)
            }
        }
        presets.append(UIAction(
            title: t("player.sleepTimer.endOfTrack"),
            state: player.sleepTimer == .endOfTrack ? .on : .off
        ) { _ in
            player.setSleepTimerEndOfTrack()
        })
        children.append(UIMenu(
            title: t("player.sleepTimer.title"),
            options: .displayInline,
            children: presets
        ))
        return UIMenu(
            title: t("player.sleepTimer.title"),
            image: UIImage(systemName: "moon.zzz"),
            children: children
        )
    }
}

private struct PadPlayerMoreButtonRepresentable: UIViewRepresentable {
    let label: String
    let isEnabled: Bool
    let menuElements: () -> [UIMenuElement]

    func makeUIView(context: Context) -> PadPlayerMoreUIButton {
        let button = PadPlayerMoreUIButton()
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        update(button)
        return button
    }

    func updateUIView(_ button: PadPlayerMoreUIButton, context: Context) {
        update(button)
    }

    private func update(_ button: PadPlayerMoreUIButton) {
        button.menuElements = menuElements
        button.toolTip = label
        button.accessibilityLabel = label
        if button.isEnabled != isEnabled {
            button.isEnabled = isEnabled
            button.updateAppearance(animated: false)
        }
    }
}

final class PadPlayerMoreUIButton: UIButton {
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

    required init?(coder: NSCoder) { nil }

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
        UIView.animate(
            withDuration: 0.25, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction], animations: apply
        )
    }

    // MARK: Menu placement

    /// The point above the capsule, in this button's coordinates. The button
    /// is centered vertically in the bar.
    private var menuAnchor: CGPoint {
        let barTop = bounds.midY - PadPlayerBarLayout.height / 2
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
#endif

import AonsokuKit
import UIKit

/// The player's menus in UIKit, with the items and order of the SwiftUI
/// `SongMenuItems` (in its `.nowPlaying` context) and `SleepTimerMenu`. A
/// Companion preview keeps only its queue and playback items.
@MainActor
enum PlayerMenus {
    enum SongPlace {
        /// The current song's playback menu.
        case nowPlaying
        /// A row of the queue.
        case queue(QueueEntry)
    }

    /// The actions for `song`.
    static func song(_ song: Song, place: SongPlace, context: AppContext) -> [UIMenuElement] {
        let t = context.t
        let player = context.player
        var sections: [UIMenuElement] = []
        if !song.isCompanionPreview {
            sections.append(UIMenu(
                options: .displayInline, preferredElementSize: .medium,
                children: [favorite(song, context: context), addToPlaylist(song, context: context)]
            ))
        }
        switch place {
        case let .queue(entry):
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: t("options.removeFromQueue"), image: UIImage(systemName: "minus.circle"),
                    attributes: .destructive
                ) { _ in player.remove(entries: [entry]) },
            ]))
        case .nowPlaying:
            sections.append(UIMenu(options: .displayInline, children: playbackItems(context: context)))
        }
        if !song.isCompanionPreview {
            sections += libraryItems(song, context: context)
        }
        return sections
    }

    /// The playing song's menu, or the sleep timer while a station plays.
    static func nowPlaying(context: AppContext) -> [UIMenuElement] {
        guard let song = peek({ context.player.currentSong }) else {
            return [UIMenu(options: .displayInline, children: playbackItems(context: context))]
        }
        return Self.song(song, place: .nowPlaying, context: context)
    }

    /// The iPad bar's More menu: Like and Add to Playlist, the sleep timer
    /// and lyrics, the album, artist and details, and the download. A
    /// preview has the sleep timer alone.
    static func padMore(context: AppContext) -> [UIMenuElement] {
        guard let song = peek({ context.player.currentSong }), !song.isCompanionPreview else {
            return [UIMenu(options: .displayInline, children: [sleepTimer(context: context)])]
        }
        return [
            UIMenu(
                options: .displayInline, preferredElementSize: .medium,
                children: [favorite(song, context: context), addToPlaylist(song, context: context)]
            ),
            UIMenu(options: .displayInline, children: playbackItems(context: context)),
        ] + libraryItems(song, context: context)
    }

    /// The artist line's menu: to the artist or the album.
    static func artist(_ song: Song, context: AppContext) -> [UIMenuElement] {
        let t = context.t
        let router = context.router
        var items: [UIMenuElement] = []
        if let artistId = song.artistId {
            items.append(UIAction(title: t("options.goto.artist"), image: UIImage(systemName: "music.mic")) { _ in
                router.navigate(to: .artist(id: artistId, name: song.artist))
            })
        }
        if let albumId = song.albumId {
            items.append(UIAction(title: t("options.goto.album"), image: UIImage(systemName: "square.stack")) { _ in
                router.navigate(to: .album(id: albumId, preview: nil))
            })
        }
        return items
    }

    /// Pauses after some minutes or at the end of the song.
    static func sleepTimer(context: AppContext) -> UIMenu {
        let t = context.t
        return UIMenu(
            title: t("player.sleepTimer.title"), image: UIImage(systemName: "moon.zzz"),
            children: sleepTimerItems(context: context, showsPresetTitle: true)
        )
    }

    static func sleepTimerItems(context: AppContext, showsPresetTitle: Bool) -> [UIMenuElement] {
        let t = context.t
        let player = context.player
        let state = peek { player.sleepTimer }
        var children: [UIMenuElement] = []
        if state.isActive {
            children.append(UIAction(
                title: t("player.sleepTimer.cancel"), image: UIImage(systemName: "xmark.circle"),
                attributes: .destructive
            ) { _ in player.cancelSleepTimer() })
        }
        var presets: [UIMenuElement] = SleepTimerState.presetMinutes.map { minutes in
            UIAction(title: t("player.sleepTimer.minutes", ["count": String(minutes)])) { _ in
                player.setSleepTimer(minutes: minutes)
            }
        }
        presets.append(UIAction(
            title: t("player.sleepTimer.endOfTrack"), state: state == .endOfTrack ? .on : .off
        ) { _ in player.setSleepTimerEndOfTrack() })
        children.append(UIMenu(
            title: showsPresetTitle ? t("player.sleepTimer.title") : "", options: .displayInline,
            children: presets
        ))
        return children
    }

    // MARK: Pieces

    private static func playbackItems(context: AppContext) -> [UIMenuElement] {
        var items: [UIMenuElement] = [sleepTimer(context: context)]
        if let song = peek({ context.player.currentSong }), !song.isCompanionPreview {
            let router = context.router
            items.append(UIAction(
                title: context.t("fullscreen.selectLyrics"),
                subtitle: peek { PlayerTitles.lyricsSource(of: song, context.lyrics, context.t) },
                image: UIImage(systemName: "quote.bubble")
            ) { _ in router.present(.lyricsSettings) })
        }
        return items
    }

    private static func favorite(_ song: Song, context: AppContext) -> UIAction {
        let favorites = context.favorites
        let isFavorite = peek { favorites.isFavorite(.song, id: song.id) }
        return UIAction(
            title: context.t(isFavorite ? "options.unlike" : "options.like"),
            image: UIImage(systemName: isFavorite ? "heart.slash" : "heart")
        ) { _ in
            Task { await favorites.toggle(.song, id: song.id) }
        }
    }

    private static func addToPlaylist(_ song: Song, context: AppContext) -> UIAction {
        let router = context.router
        return UIAction(
            title: context.t("options.playlist.add"), image: UIImage(systemName: "text.badge.plus")
        ) { _ in router.present(.addToPlaylist([song])) }
    }

    private static func libraryItems(_ song: Song, context: AppContext) -> [UIMenuElement] {
        let t = context.t
        let router = context.router
        var details: [UIMenuElement] = []
        if let albumId = song.albumId {
            details.append(UIAction(title: t("options.goto.album"), image: UIImage(systemName: "square.stack")) { _ in
                router.navigate(to: .album(id: albumId, preview: nil))
            })
        }
        if let artistId = song.artistId {
            details.append(UIAction(title: t("options.goto.artist"), image: UIImage(systemName: "music.mic")) { _ in
                router.navigate(to: .artist(id: artistId, name: song.artist))
            })
        }
        details.append(UIAction(title: t("options.info"), image: UIImage(systemName: "info.circle")) { _ in
            router.present(.songInfo(song))
        })
        let downloads = context.downloads
        let download: UIAction
        switch peek({ downloads.state(ofSong: song.id) }) {
        case .cached(.explicit, _), .downloading:
            download = UIAction(
                title: t("options.removeDownload"), image: UIImage(systemName: "trash"), attributes: .destructive
            ) { _ in
                Task { await downloads.remove(songIds: [song.id]) }
            }
        default:
            download = UIAction(title: t("options.download"), image: UIImage(systemName: "arrow.down.circle")) { _ in
                Task { await downloads.download(songs: [song]) }
            }
        }
        return [
            UIMenu(options: .displayInline, children: details),
            UIMenu(options: .displayInline, children: [skipInShuffle(song, context: context)]),
            UIMenu(options: .displayInline, children: [download]),
        ]
    }

    /// Checked when the song is marked; a song of a marked album shows it
    /// checked and disabled.
    private static func skipInShuffle(_ song: Song, context: AppContext) -> UIAction {
        let exclusions = context.shuffleExclusions
        let songMarked = peek({ exclusions.isMarked(.song, id: song.id) })
        let albumMarked = song.albumId.map { id in peek({ exclusions.isMarked(.album, id: id) }) } ?? false
        return UIAction(
            title: context.t("options.skipInShuffle"), image: UIImage(systemName: "forward.end"),
            attributes: albumMarked ? .disabled : [], state: songMarked || albumMarked ? .on : .off
        ) { _ in
            exclusions.set(.song, ids: [song.id], enabled: !songMarked)
        }
    }
}

/// Holds the collapsed player's controls and opens the song's menu on a long
/// press. A `UIControl` presents the system's compact menu, which follows the
/// finger that opened it: it can slide onto an item and let go there. A plain
/// `UIContextMenuInteraction` presents the modal menu with a preview instead.
final class PlayerMenuHost: UIControl {
    /// The menu's items; nil keeps the menu closed.
    var menuElements: () -> [UIMenuElement]? = { nil }
    var onMenuVisibilityChange: (Bool) -> Void = { _ in }

    private var pressX: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        isContextMenuInteractionEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Above the capsule, which this view fills, over the finger.
    private var menuAnchor: CGPoint {
        CGPoint(x: pressX, y: bounds.minY - PlayerMenuAnchor.clearance)
    }

    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        menuAnchor
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let elements = menuElements() else { return nil }
        pressX = location.x
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: elements)
        }
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        PlayerMenuAnchor.preview(in: self, at: menuAnchor)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        PlayerMenuAnchor.preview(in: self, at: menuAnchor)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        onMenuVisibilityChange(true)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onMenuVisibilityChange(false)
    }
}

/// Where the collapsed player's menus start.
@MainActor
enum PlayerMenuAnchor {
    /// How far above the capsule's top edge a menu starts.
    static let clearance: CGFloat = 12

    /// A menu grows out of, and shrinks back into, this preview: a clear
    /// sliver above the capsule, so neither the controls nor the glass is
    /// lifted into the menu.
    static func preview(in container: UIView, at anchor: CGPoint, width: CGFloat = 44) -> UITargetedPreview {
        let sliver = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 1))
        sliver.backgroundColor = .clear
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = UIBezierPath()
        return UITargetedPreview(
            view: sliver,
            parameters: parameters,
            target: UIPreviewTarget(container: container, center: CGPoint(x: anchor.x, y: anchor.y - 0.5))
        )
    }
}

extension PlayerCoverContent {
    /// What plays now.
    @MainActor
    static func current(context: AppContext) -> PlayerCoverContent {
        let player = context.player
        if let song = player.currentSong {
            return .song(coverArtId: song.coverArtId(context.trackCovers.policy), isPreview: song.isCompanionPreview)
        }
        if player.isRadio {
            return .radio(name: player.radio?.current?.name ?? "")
        }
        return .empty
    }

    /// A queue row's song.
    @MainActor
    static func song(_ song: Song, context: AppContext) -> PlayerCoverContent {
        .song(coverArtId: song.coverArtId(context.trackCovers.policy), isPreview: song.isCompanionPreview)
    }
}

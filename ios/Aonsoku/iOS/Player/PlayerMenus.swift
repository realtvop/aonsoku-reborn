import AonsokuKit
import UIKit

/// The player's menus in UIKit: a queue row's has the items and order of the
/// SwiftUI `SongMenuItems`, the current song's its own order. A Companion
/// preview keeps only its queue and playback items and Add to Library.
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
        switch place {
        case .nowPlaying: currentSong(song, context: context)
        case let .queue(entry): queued(entry, song: song, context: context)
        }
    }

    /// Like, Download and Add to Playlist, then the playback items, then the
    /// details, album and artist. The system puts the first section nearest
    /// the button, so a menu that opens upward shows all of this reversed.
    private static func currentSong(_ song: Song, context: AppContext) -> [UIMenuElement] {
        let playback = UIMenu(options: .displayInline, children: playbackItems(context: context))
        guard !song.isCompanionPreview else {
            return [playback] + sourceItems(song, context: context)
        }
        return [
            UIMenu(options: .displayInline, preferredElementSize: .medium, children: [
                favorite(song, context: context),
                download(song, context: context),
                addToPlaylist(song, context: context),
            ]),
            playback,
            UIMenu(options: .displayInline, children: [info(song, context: context)] + pageLinks(song, context: context)),
        ]
    }

    private static func queued(_ entry: QueueEntry, song: Song, context: AppContext) -> [UIMenuElement] {
        let player = context.player
        let remove = UIMenu(options: .displayInline, children: [
            UIAction(
                title: context.t("options.removeFromQueue"), image: UIImage(systemName: "minus.circle"),
                attributes: .destructive
            ) { _ in player.remove(entries: [entry]) },
        ])
        guard !song.isCompanionPreview else {
            return [remove] + sourceItems(song, context: context)
        }
        return [
            UIMenu(
                options: .displayInline, preferredElementSize: .medium,
                children: [favorite(song, context: context), addToPlaylist(song, context: context)]
            ),
            remove,
            UIMenu(options: .displayInline, children: pageLinks(song, context: context) + [info(song, context: context)]),
            UIMenu(options: .displayInline, children: [skipInShuffle(song, context: context)]),
            UIMenu(options: .displayInline, children: [download(song, context: context)]),
        ]
    }

    /// What a preview of a source's song has in the place of the library's
    /// items: Add to Library, and its album, artist and page at the source.
    private static func sourceItems(_ song: Song, context: AppContext) -> [UIMenuElement] {
        var links = pageLinks(song, context: context)
        if let page = CompanionPreviewSong.webPage(of: song.id),
           let provider = CompanionPreviewSong.provider(of: song.id) {
            let name = peek { context.companion.capabilities?.providerName(provider) } ?? provider
            links.append(UIAction(
                title: context.t("companion.explore.openIn", ["name": name]), image: UIImage(systemName: "safari")
            ) { _ in UIApplication.shared.open(page) })
        }
        return addToLibrary(song, context: context) + [UIMenu(options: .displayInline, children: links)]
    }

    /// To the song's album and artist, each with its name as the subtitle: a
    /// preview's are at its source.
    private static func pageLinks(_ song: Song, context: AppContext) -> [UIMenuElement] {
        let t = context.t
        let router = context.router
        var links: [UIMenuElement] = []
        if let albumId = song.albumId {
            links.append(UIAction(
                title: t("options.goto.album"), subtitle: song.album, image: UIImage(systemName: "square.stack")
            ) { _ in
                router.navigate(to: .album(id: albumId, preview: nil))
            })
        }
        if let artistId = song.artistId {
            links.append(UIAction(
                title: t("options.goto.artist"), subtitle: song.artist, image: UIImage(systemName: "music.mic")
            ) { _ in
                router.navigate(to: .artist(id: artistId, name: song.artist))
            })
        }
        return links
    }

    /// Add to Library, for a preview of a source's song.
    private static func addToLibrary(_ song: Song, context: AppContext) -> [UIMenuElement] {
        guard let item = peek({ CompanionAddAction.preview(song, context: context)?.menuItem }) else { return [] }
        return [UIMenu(options: .displayInline, children: [
            UIAction(
                title: item.title, image: UIImage(systemName: item.symbol),
                attributes: item.isEnabled ? [] : .disabled
            ) { _ in item.perform() },
        ])]
    }

    /// The playing song's menu, or the sleep timer while a station plays.
    static func nowPlaying(context: AppContext) -> [UIMenuElement] {
        guard let song = peek({ context.player.currentSong }) else {
            return [UIMenu(options: .displayInline, children: playbackItems(context: context))]
        }
        return Self.song(song, place: .nowPlaying, context: context)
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

    /// The sleep timer and, while a song plays, whether shuffle skips it
    /// (library songs only), its lyrics settings and the floating lyrics.
    private static func playbackItems(context: AppContext) -> [UIMenuElement] {
        var items: [UIMenuElement] = [sleepTimer(context: context)]
        if let song = peek({ context.player.currentSong }) {
            let router = context.router
            if !song.isCompanionPreview {
                items.append(skipInShuffle(song, context: context))
            }
            items.append(UIAction(
                title: context.t("fullscreen.selectLyrics"),
                subtitle: peek { PlayerTitles.lyricsSource(of: song, context.lyrics, context.t) },
                image: UIImage(systemName: "quote.bubble")
            ) { _ in router.present(.lyricsSettings) })
            if FloatingLyricsController.isSupported {
                let floatingLyrics = AppDelegate.shared.floatingLyrics
                items.append(UIAction(
                    title: context.t("native.floatingLyrics.title"), image: UIImage(systemName: "pip"),
                    state: peek { floatingLyrics.isOpen } ? .on : .off
                ) { _ in floatingLyrics.toggle() })
            }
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

    private static func info(_ song: Song, context: AppContext) -> UIAction {
        let router = context.router
        return UIAction(title: context.t("options.info"), image: UIImage(systemName: "info.circle")) { _ in
            router.present(.songInfo(song))
        }
    }

    private static func download(_ song: Song, context: AppContext) -> UIAction {
        let t = context.t
        let downloads = context.downloads
        switch peek({ downloads.state(ofSong: song.id) }) {
        case .cached(.explicit, _), .downloading:
            return UIAction(
                title: t("options.removeDownload"), image: UIImage(systemName: "trash"), attributes: .destructive
            ) { _ in
                Task { await downloads.remove(songIds: [song.id]) }
            }
        default:
            return UIAction(title: t("options.download"), image: UIImage(systemName: "arrow.down.circle")) { _ in
                Task { await downloads.download(songs: [song]) }
            }
        }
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

/// The compact card a collapsed player's context menu shows: the cover and
/// the song's title, artist and album.
final class PlayerMenuPreviewController: UIViewController {
    private let context: AppContext

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let player = context.player
        let t = context.t
        let view = UIView()
        view.backgroundColor = .secondarySystemBackground
        let cover = PlayerCoverView(loader: ArtworkLoader(artwork: context.artwork), size: .large)
        cover.content = PlayerCoverContent.current(context: context)
        cover.layer.cornerRadius = PlayerArtworkGeometry.cornerRadius(side: 72)
        cover.layer.cornerCurve = .continuous
        cover.clipsToBounds = true
        cover.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = peek { PlayerTitles.title(player, t) }
        title.font = PlatformFont.text(.subheadline, weight: .semibold)
        title.numberOfLines = 2
        var lines: [UIView] = [title]
        for text in [peek { PlayerTitles.subtitle(player, t) }, peek { player.currentSong?.album }] {
            guard let text, !text.isEmpty else { continue }
            let label = UILabel()
            label.text = text
            label.font = PlatformFont.text(.footnote)
            label.textColor = .secondaryLabel
            label.numberOfLines = 1
            lines.append(label)
        }
        let stack = UIStackView(arrangedSubviews: lines)
        stack.axis = .vertical
        stack.spacing = 3
        stack.alignment = .leading
        let row = UIStackView(arrangedSubviews: [cover, stack])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(row)
        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 72),
            cover.heightAnchor.constraint(equalToConstant: 72),
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        self.view = view
        let size = view.systemLayoutSizeFitting(
            CGSize(width: 272, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        preferredContentSize = CGSize(width: 272, height: ceil(size.height))
    }
}

extension PlayerCoverContent {
    /// What plays now.
    @MainActor
    static func current(context: AppContext) -> PlayerCoverContent {
        let player = context.player
        if let song = player.currentSong {
            return .song(coverArtId: song.coverArtId(context.trackCovers.policy), previewId: song.isCompanionPreview ? song.id : nil)
        }
        if player.isRadio {
            return .radio(name: player.radio?.current?.name ?? "")
        }
        return .empty
    }

    /// A queue row's song.
    @MainActor
    static func song(_ song: Song, context: AppContext) -> PlayerCoverContent {
        .song(coverArtId: song.coverArtId(context.trackCovers.policy), previewId: song.isCompanionPreview ? song.id : nil)
    }
}

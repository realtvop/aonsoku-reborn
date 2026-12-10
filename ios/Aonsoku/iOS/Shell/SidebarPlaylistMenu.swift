import AonsokuKit
import UIKit

extension UIMenu {
    /// A sidebar playlist's context menu: play, shuffle and queue it, and
    /// edit, reorder or delete it when the user may. `pinsAndDownloads` adds the row
    /// `PlaylistMenuItems` starts with: pin to Home and download. Edit order
    /// is left out when `movesSongsInPlace`: the playlist's page moves its
    /// songs by dragging, as at regular width.
    static func sidebarPlaylist(
        _ playlist: Playlist,
        context: AppContext,
        pinsAndDownloads: Bool = false,
        movesSongsInPlace: Bool
    ) -> UIMenu {
        let app = context.app
        let router = context.router
        let t = context.t
        var playback: [UIAction] = [
            UIAction(title: t("options.play"), image: UIImage(systemName: "play")) { _ in
                Task { await app.player.playPlaylist(id: playlist.id) }
            },
            UIAction(title: t("shortcuts.playback.shuffle"), image: UIImage(systemName: "shuffle")) { _ in
                Task { await app.player.playPlaylist(id: playlist.id, shuffle: true) }
            },
            UIAction(title: t("options.playNext"), image: UIImage(systemName: QueueSymbol.playNext)) { _ in
                Task { await playlist.enqueueSongs(position: .next, app: app) }
            }
        ]
        if !app.player.queue.userQueue.isEmpty {
            playback.append(
                UIAction(title: t("options.addLast"), image: UIImage(systemName: QueueSymbol.playLast)) { _ in
                    Task { await playlist.enqueueSongs(position: .last, app: app) }
                }
            )
        }
        var sections = [UIMenu(options: .displayInline, children: playback)]
        if pinsAndDownloads {
            sections.insert(pinAndDownload(playlist, context: context), at: 0)
        }
        if playlist.isEditable(by: app.session.account?.username) {
            let edit = UIAction(title: t("options.playlist.edit"), image: UIImage(systemName: "pencil")) { _ in
                router.present(.editPlaylist(playlist))
            }
            let delete = UIAction(
                title: t("options.playlist.delete"), image: UIImage(systemName: "trash"), attributes: .destructive
            ) { _ in router.playlistPendingDeletion = playlist }
            var editing = [edit]
            if playlist.songCount >= 2, !movesSongsInPlace {
                editing.append(UIAction(
                    title: t("options.playlist.reorder"), image: UIImage(systemName: "arrow.up.arrow.down")
                ) { _ in router.present(.reorderPlaylist(playlist)) })
            }
            sections.append(UIMenu(options: .displayInline, children: editing + [delete]))
        }
        return UIMenu(children: sections)
    }

    private static func pinAndDownload(_ playlist: Playlist, context: AppContext) -> UIMenu {
        let t = context.t
        let pinned = context.pinned
        let downloads = context.downloads
        let isPinned = pinned.isPinned(playlist.id, kind: .playlist)
        let pin = UIAction(
            title: t(isPinned ? "options.unpin" : "options.pin"),
            image: UIImage(systemName: isPinned ? "pin.slash" : "pin")
        ) { _ in pinned.toggle(playlist.id, kind: .playlist) }
        let download: UIAction = switch downloads.state(ofPlaylist: playlist.id) {
        case .notCached:
            UIAction(title: t("options.download"), image: UIImage(systemName: "arrow.down.circle")) { _ in
                Task { await downloads.download(playlistId: playlist.id) }
            }
        case .downloading, .cached:
            UIAction(
                title: t("options.removeDownload"), image: UIImage(systemName: "trash"), attributes: .destructive
            ) { _ in
                Task { await downloads.remove(playlistId: playlist.id) }
            }
        }
        let row = UIMenu(options: .displayInline, children: [pin, download])
        row.preferredElementSize = .medium
        return row
    }
}

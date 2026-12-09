import AonsokuKit
import AppKit

/// A playlist's actions in a sidebar row's context menu, as
/// `PlaylistMenuItems` lists them: pin and download, play, shuffle, play
/// next and add last, and edit and delete for the owner.
@MainActor
final class MacPlaylistMenu: NSObject {
    private let context: AppContext
    private let playlist: Playlist

    init(context: AppContext, playlist: Playlist) {
        self.context = context
        self.playlist = playlist
    }

    /// Adds the items to `menu`, which keeps this object alive.
    func fill(_ menu: NSMenu) {
        let t = context.t
        let id = playlist.id
        peek {
            let isPinned = context.pinned.isPinned(id, kind: .playlist)
            menu.addItem(item(
                t(isPinned ? "options.unpin" : "options.pin"),
                symbol: isPinned ? "pin.slash" : "pin",
                #selector(togglePin)
            ))
            _ = context.downloads.revision
            switch context.downloads.state(ofPlaylist: id) {
            case .notCached:
                menu.addItem(item(t("options.download"), symbol: "arrow.down.circle", #selector(download)))
            case .downloading, .cached:
                menu.addItem(item(t("options.removeDownload"), symbol: "trash", #selector(removeDownload)))
            }
            menu.addItem(.separator())
            menu.addItem(item(t("options.play"), symbol: "play", #selector(play)))
            menu.addItem(item(t("shortcuts.playback.shuffle"), symbol: "shuffle", #selector(shuffle)))
            menu.addItem(item(t("options.playNext"), symbol: QueueSymbol.playNext, #selector(playNext)))
            if !context.player.queue.userQueue.isEmpty {
                menu.addItem(item(t("options.addLast"), symbol: QueueSymbol.playLast, #selector(addLast)))
            }
            if playlist.isEditable(by: context.session.account?.username) {
                menu.addItem(.separator())
                menu.addItem(item(t("options.playlist.edit"), symbol: "pencil", #selector(edit)))
                menu.addItem(item(t("options.playlist.delete"), symbol: "trash", #selector(delete)))
            }
        }
        // The items' target is weak.
        menu.items.first?.representedObject = self
    }

    private func item(_ title: String, symbol: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    @objc private func togglePin() {
        context.pinned.toggle(playlist.id, kind: .playlist)
    }

    @objc private func download() {
        let downloads = context.downloads
        let id = playlist.id
        Task { await downloads.download(playlistId: id) }
    }

    @objc private func removeDownload() {
        let downloads = context.downloads
        let id = playlist.id
        Task { await downloads.remove(playlistId: id) }
    }

    @objc private func play() {
        let player = context.player
        let id = playlist.id
        Task { await player.playPlaylist(id: id) }
    }

    @objc private func shuffle() {
        let player = context.player
        let id = playlist.id
        Task { await player.playPlaylist(id: id, shuffle: true) }
    }

    @objc private func playNext() {
        let app = context.app
        let playlist = playlist
        Task { await playlist.enqueueSongs(position: .next, app: app) }
    }

    @objc private func addLast() {
        let app = context.app
        let playlist = playlist
        Task { await playlist.enqueueSongs(position: .last, app: app) }
    }

    @objc private func edit() {
        context.router.present(.editPlaylist(playlist))
    }

    @objc private func delete() {
        context.router.playlistPendingDeletion = playlist
    }
}

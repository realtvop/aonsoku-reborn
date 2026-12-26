import AonsokuKit
import AppKit

/// A menu item that runs a closure. The item is its own target, which the
/// menu keeps alive.
final class MacMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, state: NSControl.StateValue = .off, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.state = state
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() {
        handler()
    }
}

/// The song menus of the AppKit player, as `SongMenuItems` and
/// `SleepTimerMenuItems` list them. A Companion preview has its queue and
/// playback actions, Add to Library, and its links to the source.
@MainActor
struct MacSongMenu {
    let context: AppContext

    private var t: Localizer { context.t }

    /// What plays: the song's menu with the sleep timer and lyrics, or the
    /// sleep timer alone for a station.
    func nowPlayingMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let song = peek({ context.player.currentSong }) {
            add(songItems(song, menuContext: .nowPlaying), to: menu)
        } else {
            add([playbackItems()], to: menu)
        }
        return menu
    }

    /// One song's actions, in sections.
    func songItems(_ song: Song, menuContext: SongMenuContext = .standard) -> [[NSMenuItem]] {
        peek {
            var sections: [[NSMenuItem]] = []
            let player = context.player
            let router = context.router
            if !song.isCompanionPreview {
                let favorites = context.favorites
                let isFavorite = favorites.isFavorite(.song, id: song.id)
                sections.append([
                    MacMenuItem(t(isFavorite ? "options.unlike" : "options.like"), symbol: isFavorite ? "heart.slash" : "heart") {
                        Task { await favorites.toggle(.song, id: song.id) }
                    },
                    MacMenuItem(t("options.playlist.add"), symbol: "text.badge.plus") {
                        router.present(.addToPlaylist([song]))
                    },
                ])
            }
            if case let .queue(entry) = menuContext {
                sections.append([
                    MacMenuItem(t("options.removeFromQueue"), symbol: "minus.circle") {
                        player.remove(entries: [entry])
                    },
                ])
            } else if menuContext != .nowPlaying {
                sections.append(enqueueItems([song]))
            }
            if case let .playlist(id, index) = menuContext {
                sections.append([
                    MacMenuItem(t("options.playlist.removeSong"), symbol: "text.badge.minus") {
                        router.playlistSongRemoval = PlaylistSongRemoval(playlistId: id, index: index, songId: song.id)
                    },
                ])
            }
            if menuContext == .nowPlaying {
                sections.append(playbackItems())
            }
            var links: [NSMenuItem] = []
            if menuContext != .album, let albumId = song.albumId {
                links.append(MacMenuItem(t("options.goto.album"), symbol: "square.stack") {
                    router.navigate(to: .album(id: albumId, preview: nil))
                })
            }
            if let artistId = song.artistId {
                links.append(MacMenuItem(t("options.goto.artist"), symbol: "music.mic") {
                    router.navigate(to: .artist(id: artistId, name: song.artist))
                })
            }
            if !song.isCompanionPreview {
                links.append(MacMenuItem(t("options.info"), symbol: "info.circle") {
                    router.present(.songInfo(song))
                })
                sections.append(links)
                sections.append([skipInShuffleItem(song)])
                sections.append([downloadItem(song)])
            } else {
                if let add = CompanionAddAction.preview(song, context: context)?.menuItem {
                    let item = MacMenuItem(add.title, symbol: add.symbol, handler: add.perform)
                    if !add.isEnabled {
                        item.action = nil
                        item.isEnabled = false
                    }
                    sections.append([item])
                }
                if let page = CompanionPreviewSong.webPage(of: song.id),
                   let provider = CompanionPreviewSong.provider(of: song.id) {
                    let name = context.companion.capabilities?.providerName(provider) ?? provider
                    links.append(MacMenuItem(t("companion.explore.openIn", ["name": name]), symbol: "safari") {
                        NSWorkspace.shared.open(page)
                    })
                }
                if !links.isEmpty { sections.append(links) }
            }
            return sections
        }
    }

    /// Checked when the song is marked; a song of a marked album shows it
    /// checked and disabled.
    private func skipInShuffleItem(_ song: Song) -> NSMenuItem {
        let exclusions = context.shuffleExclusions
        let songMarked = exclusions.isMarked(.song, id: song.id)
        let albumMarked = song.albumId.map { exclusions.isMarked(.album, id: $0) } ?? false
        let item = MacMenuItem(
            t("options.skipInShuffle"), symbol: "forward.end", state: songMarked || albumMarked ? .on : .off
        ) {
            exclusions.set(.song, ids: [song.id], enabled: !songMarked)
        }
        if albumMarked {
            // Without an action the item stays disabled in menus that
            // enable their items automatically.
            item.action = nil
            item.isEnabled = false
        }
        return item
    }

    /// One check item for several songs: checked when every one is marked;
    /// choosing it then unmarks them all, otherwise marks them all.
    func skipInShuffleItem(_ songs: [Song]) -> NSMenuItem {
        let exclusions = context.shuffleExclusions
        let ids = songs.map(\.id)
        let allMarked = peek { ids.allSatisfy { exclusions.isMarked(.song, id: $0) } }
        return MacMenuItem(t("options.skipInShuffle"), symbol: "forward.end", state: allMarked ? .on : .off) {
            exclusions.set(.song, ids: ids, enabled: !allMarked)
        }
    }

    /// Play Next, and Add to Queue while the user has queued songs.
    func enqueueItems(_ songs: [Song]) -> [NSMenuItem] {
        let player = context.player
        let toasts = context.toasts
        var items: [NSMenuItem] = [
            MacMenuItem(t("options.playNext"), symbol: QueueSymbol.playNext) {
                player.enqueue(songs, position: .next, announcingWith: toasts)
            },
        ]
        if !peek({ player.queue.userQueue.isEmpty }) {
            items.append(MacMenuItem(t("options.addLast"), symbol: QueueSymbol.playLast) {
                player.enqueue(songs, position: .last, announcingWith: toasts)
            })
        }
        return items
    }

    private func downloadItem(_ song: Song) -> NSMenuItem {
        let downloads = context.downloads
        _ = downloads.revision
        switch downloads.state(ofSong: song.id) {
        case .cached(.explicit, _), .downloading:
            return MacMenuItem(t("options.removeDownload"), symbol: "trash") {
                Task { await downloads.remove(songIds: [song.id]) }
            }
        default:
            return MacMenuItem(t("options.download"), symbol: "arrow.down.circle") {
                Task { await downloads.download(songs: [song]) }
            }
        }
    }

    /// The sleep timer, and for a song choosing its lyrics and the floating
    /// lyrics.
    private func playbackItems() -> [NSMenuItem] {
        let sleep = NSMenuItem(title: t("player.sleepTimer.title"), action: nil, keyEquivalent: "")
        sleep.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)
        sleep.submenu = sleepTimerMenu()
        var items = [sleep]
        let router = context.router
        if let song = peek({ context.player.currentSong }) {
            let lyrics = MacMenuItem(t("fullscreen.selectLyrics"), symbol: "quote.bubble") {
                router.present(.lyricsSettings)
            }
            lyrics.subtitle = peek { PlayerTitles.lyricsSource(of: song, context.lyrics, t) }
            items.append(lyrics)
            if let floatingLyrics = MacAppDelegate.shared.floatingLyrics {
                items.append(MacMenuItem(
                    t("native.floatingLyrics.title"), symbol: "pip", state: peek { floatingLyrics.isOpen } ? .on : .off
                ) { floatingLyrics.toggle() })
            }
        }
        return items
    }

    /// Pauses after a number of minutes or at the end of the song.
    func sleepTimerMenu(showsTitle: Bool = true) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let player = context.player
        let timer = peek { player.sleepTimer }
        if timer.isActive {
            menu.addItem(MacMenuItem(t("player.sleepTimer.cancel"), symbol: "xmark.circle") {
                player.cancelSleepTimer()
            })
            menu.addItem(.separator())
        }
        if showsTitle {
            menu.addItem(.sectionHeader(title: t("player.sleepTimer.title")))
        }
        for minutes in SleepTimerState.presetMinutes {
            menu.addItem(MacMenuItem(t("player.sleepTimer.minutes", ["count": String(minutes)])) {
                player.setSleepTimer(minutes: minutes)
            })
        }
        menu.addItem(MacMenuItem(t("player.sleepTimer.endOfTrack"), state: timer == .endOfTrack ? .on : .off) {
            player.setSleepTimerEndOfTrack()
        })
        return menu
    }

    private func add(_ sections: [[NSMenuItem]], to menu: NSMenu) {
        for section in sections where !section.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            section.forEach(menu.addItem)
        }
    }

    func menu(_ sections: [[NSMenuItem]]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        add(sections, to: menu)
        return menu
    }
}

extension NSView {
    /// Opens `menu` under the view, as a pull-down button does.
    func popUpMenuBelow(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 4 : -4), in: self)
    }
}

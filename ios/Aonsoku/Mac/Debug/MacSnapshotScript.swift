#if DEBUG
import AonsokuKit
import AppKit

/// The scenes a snapshot run walks through, in order. `--snapshot-scenes`
/// picks some of them; steps that only prepare state do not capture.
enum MacSnapshotScript {
    static let scenes: [MacSnapshotDriver.Scene] = [
        .init(name: "login", settle: .milliseconds(800)) { _ in },
        .init(name: "migration", captures: false) { driver in
            // Offered when `AONSOKU_DESKTOP_DATA` names a desktop app's data.
            let migration = driver.app.desktopMigration
            guard migration.isPresented else { return }
            await migration.migrate()
            driver.note("migration \(migration.phase)")
            try? await Task.sleep(for: .seconds(1))
            driver.capture("migration")
            migration.close()
        },
        .init(name: "signin", captures: false) { driver in
            await driver.signInIfNeeded()
            await driver.waitForSync()
        },
        .init(name: "home", settle: .seconds(3)) { driver in
            await driver.select(.home)
            driver.noteLayout()
        },
        .init(name: "home-scrolled") { driver in
            driver.scrollPage(to: 30)
        },
        .init(name: "home-scrolled-away") { driver in
            driver.scrollPage(to: 300)
        },
        // The pointer over the featured card brings out its paging buttons.
        // Next shows the second album; back twice crosses the seam to the
        // last, and forward twice crosses it again to the second. The pointer
        // goes back to where it was.
        .init(name: "home-paging", captures: false) { driver in
            driver.scrollPage(to: 0)
            try? await Task.sleep(for: .seconds(1))
            guard let window = driver.mainWindow else { return driver.note("no window") }
            let pointer = NSEvent.mouseLocation
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                window.convertPoint(toScreen: NSPoint(x: x, y: window.frame.height - y))
            }
            driver.movePointer(to: point(700, 180))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("home-paging")
            let previous = CGPoint(x: 252, y: 185), next = CGPoint(x: 1259, y: 185)
            for (label, steps) in [("next", [next]), ("wrap", [previous, previous]), ("seam", [next, next])] {
                for step in steps {
                    driver.movePointer(to: point(step.x, step.y))
                    driver.click(at: step)
                    try? await Task.sleep(for: .seconds(1.5))
                }
                driver.notePath()
                driver.capture("home-paging-\(label)")
            }
            driver.movePointer(to: pointer)
            try? await Task.sleep(for: .milliseconds(500))
        },
        .init(name: "albums") { driver in
            await driver.select(.albums)
        },
        .init(name: "artists") { driver in
            await driver.select(.artists)
        },
        .init(name: "songs") { driver in
            await driver.select(.songs)
            try? await Task.sleep(for: .seconds(1))
            // Space plays and pauses here, so no field may have the keyboard.
            driver.noteFirstResponder()
        },
        // A song playing from the album shows the indicator in the Songs table.
        .init(name: "songs-playing", settle: .seconds(2)) { driver in
            driver.app.player.setVolume(0)
            await driver.app.player.playAlbum(id: "al1")
            _ = await driver.waitUntil(timeout: .seconds(10)) { driver.app.player.isPlaying }
            await driver.select(.songs)
            try? await Task.sleep(for: .seconds(1))
            // Filtering brings the playing song (First Light) to the top.
            guard let field = driver.textField() else { return driver.note("no filter field") }
            driver.mainWindow?.makeFirstResponder(field)
            driver.typeText("First Light")
            driver.noteFirstResponder()
        },
        // Pointing at a row shows its menu button, which other rows hide.
        // The pointer goes back to where it was.
        .init(name: "songs-hover", captures: false) { driver in
            await driver.select(.songs)
            try? await Task.sleep(for: .seconds(1))
            guard let table = driver.pageTable(), table.numberOfRows > 3, let window = table.window else {
                return driver.note("no songs")
            }
            let pointer = NSEvent.mouseLocation
            func screenPoint(column: Int, fromEnd inset: CGFloat? = nil) -> NSPoint {
                let cell = table.frameOfCell(atColumn: column, row: 2)
                let point = NSPoint(x: inset.map { cell.maxX - $0 } ?? cell.midX, y: cell.midY)
                return window.convertPoint(toScreen: table.convert(point, to: nil))
            }
            // The third song's album, then its menu button.
            driver.movePointer(to: screenPoint(column: 4))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("songs-hover")
            driver.movePointer(to: screenPoint(column: 0, fromEnd: 10))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("songs-hover-menu")
            // Selected, the row draws it in the selection's foreground.
            let responder = window.firstResponder
            window.makeFirstResponder(table)
            table.selectRowIndexes([2], byExtendingSelection: false)
            try? await Task.sleep(for: .milliseconds(500))
            driver.capture("songs-hover-selected")
            table.deselectAll(nil)
            window.makeFirstResponder(responder)
            driver.movePointer(to: pointer)
            try? await Task.sleep(for: .milliseconds(500))
        },
        // The header's menu chooses the table's columns.
        .init(name: "songs-columns", captures: false) { driver in
            guard let header = driver.pageTable()?.headerView, let window = header.window else {
                return driver.note("no table header")
            }
            let frame = header.convert(header.bounds, to: nil)
            await driver.noteContextMenu("songs-header", at: CGPoint(x: frame.midX, y: window.frame.height - frame.midY))
        },
        .init(name: "songs-filter", settle: .seconds(2)) { driver in
            guard let field = driver.textField() else { return driver.note("no filter field") }
            driver.mainWindow?.makeFirstResponder(field)
            driver.typeText("glass")
            driver.noteFirstResponder()
        },
        .init(name: "songs-filter-cleared", captures: false) { driver in
            driver.note("filter '\(driver.textField()?.stringValue ?? "-")'")
            driver.press("\u{1B}", keyCode: 53)
            try? await Task.sleep(for: .milliseconds(500))
            driver.note("filter after escape '\(driver.textField()?.stringValue ?? "-")'")
            driver.mainWindow?.makeFirstResponder(nil)
        },
        .init(name: "playlists") { driver in
            await driver.select(.playlists)
        },
        // The pointer over a playlist's cover brings out its play button, but
        // not over Empty Crate's, which has nothing to play.
        .init(name: "playlists-hover", captures: false) { driver in
            driver.hover(at: CGPoint(x: 955, y: 150))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("playlists-hover-empty")
            driver.hover(at: CGPoint(x: 755, y: 150))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("playlists-hover")
            driver.hover(at: CGPoint(x: 640, y: 4))
            try? await Task.sleep(for: .milliseconds(500))
        },
        .init(name: "playlist") { driver in
            await driver.select(.playlist(id: "pl1"))
        },
        .init(name: "favorites") { driver in
            await driver.select(.playlist(id: Playlist.favoritesID))
        },
        // Delete asks before it unlikes the selected favorites.
        .init(name: "favorites-delete") { driver in
            guard let table = driver.pageScrollView()?.documentView as? NSTableView else {
                return driver.note("no favorites list")
            }
            driver.mainWindow?.makeFirstResponder(table)
            table.selectAll(nil)
            try? await Task.sleep(for: .milliseconds(500))
            let favorites = driver.app.favorites
            let count = favorites.songIds.count
            driver.press("\u{7F}", keyCode: 51)
            try? await Task.sleep(for: .seconds(1))
            driver.note("delete: favorites \(count) -> \(favorites.songIds.count)")
            driver.noteWindowOrder()
        },
        // Cancel keeps them; Unlike unlikes them. The server may be shared,
        // so they are liked again afterwards.
        .init(name: "favorites-unlike", captures: false) { driver in
            let favorites = driver.app.favorites
            let liked = favorites.songIds
            driver.sheetButton(titled: driver.app.localizer("generic.cancel"))?.performClick(nil)
            try? await Task.sleep(for: .seconds(1))
            driver.note("cancel: favorites \(favorites.songIds.count)")
            driver.press("\u{7F}", keyCode: 51)
            try? await Task.sleep(for: .seconds(1))
            guard let unlike = driver.sheetButton(titled: driver.app.localizer("options.unlike")) else {
                return driver.note("no unlike button")
            }
            unlike.performClick(nil)
            _ = await driver.waitUntil(timeout: .seconds(3)) { favorites.songIds.count < liked.count }
            driver.note("unlike: favorites \(liked.count) -> \(favorites.songIds.count)")
            try? await Task.sleep(for: .seconds(2))
            driver.capture("favorites-unliked")
            await favorites.setFavorite(songIds: Array(liked), isFavorite: true)
            driver.note("liked again: favorites \(favorites.songIds.count)")
        },
        // The list layouts start their rows at the page's margin, as the
        // Artists list does.
        .init(name: "albums-list") { driver in
            UserDefaults.standard.set(CollectionLayout.list.rawValue, forKey: AlbumListPreference.layoutKey)
            await driver.select(.albums)
        },
        .init(name: "playlists-list") { driver in
            UserDefaults.standard.set(CollectionLayout.list.rawValue, forKey: "library.playlists.layout.v1")
            await driver.select(.playlists)
        },
        .init(name: "list-layouts-reset", captures: false) { _ in
            UserDefaults.standard.removeObject(forKey: AlbumListPreference.layoutKey)
            UserDefaults.standard.removeObject(forKey: "library.playlists.layout.v1")
        },
        .init(name: "genres") { driver in
            await driver.select(.genres)
        },
        .init(name: "search-empty") { driver in
            driver.router.focusSearch()
            try? await Task.sleep(for: .seconds(1))
            driver.noteFirstResponder()
        },
        .init(name: "search", settle: .seconds(2)) { driver in
            await driver.select(.search)
            driver.router.searchText = "glass"
        },
        // Another search drops the selection: rows go by position, so the
        // selected row would be another song.
        .init(name: "search-new-query", settle: .seconds(1)) { driver in
            guard let table = driver.pageTable(), table.numberOfRows > 5 else { return driver.note("no results") }
            // The third song: the player bar's room and three songs follow it.
            let row = table.numberOfRows - 5
            table.selectRowIndexes([row], byExtendingSelection: false)
            try? await Task.sleep(for: .milliseconds(500))
            driver.note("selected row \(row) of \(table.numberOfRows)")
            driver.capture("search-selected")
            driver.router.searchText = "light"
            try? await Task.sleep(for: .seconds(2))
            let selected = driver.pageTable()?.selectedRowIndexes.count ?? -1
            driver.note("search '\(driver.router.searchText)': \(selected) selected rows")
        },
        // Esc empties the field, as it does the toolbar's filter fields.
        .init(name: "search-cleared") { driver in
            driver.router.focusSearch()
            _ = await driver.waitUntil(timeout: .seconds(3)) { driver.mainWindow?.firstResponder is NSText }
            driver.note("search '\(driver.router.searchText)'")
            driver.press("\u{1B}", keyCode: 53)
            try? await Task.sleep(for: .milliseconds(800))
            driver.note("search after escape '\(driver.router.searchText)'")
            driver.noteFirstResponder()
        },
        // The field keeps the cursor when the results replace the genres.
        .init(name: "search-typing", captures: false) { driver in
            driver.router.focusSearch()
            _ = await driver.waitUntil(timeout: .seconds(3)) { driver.mainWindow?.firstResponder is NSText }
            driver.typeText("gla")
            try? await Task.sleep(for: .seconds(2))
            driver.typeText("ss")
            try? await Task.sleep(for: .milliseconds(300))
            driver.note("typed '\(driver.router.searchText)'")
            driver.noteFirstResponder()
            driver.router.searchText = ""
            driver.mainWindow?.makeFirstResponder(nil)
        },
        // Down Arrow in the field selects the first song and moves the keyboard into the results.
        .init(name: "search-down", settle: .seconds(1)) { driver in
            await driver.select(.search)
            driver.router.focusSearch()
            _ = await driver.waitUntil(timeout: .seconds(3)) { driver.mainWindow?.firstResponder is NSText }
            driver.typeText("glass")
            try? await Task.sleep(for: .seconds(2))
            driver.press("\u{F701}", keyCode: 125)
            try? await Task.sleep(for: .milliseconds(500))
            driver.note("down: \(driver.pageTable()?.selectedRowIndexes.count ?? -1) selected rows")
            driver.noteFirstResponder()
            driver.press("\r", keyCode: 36)
            try? await Task.sleep(for: .seconds(2))
            driver.note("return: first responder after play")
            driver.noteFirstResponder()
        },
        // Selected again, Search shows the results for the field's text at
        // once, not the genres and then a spinner. Captured 150 ms in.
        .init(name: "search-return", settle: .zero) { driver in
            await driver.select(.search)
            driver.router.searchText = "glass"
            try? await Task.sleep(for: .seconds(2))
            await driver.select(.home)
            driver.router.select(section: .search)
            try? await Task.sleep(for: .milliseconds(150))
            driver.note("search return after 150 ms: \(driver.searchResultRows())")
        },
        .init(name: "search-returned", captures: false) { driver in
            var rows: [String] = []
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(100))
                rows.append(driver.searchResultRows())
            }
            driver.note("search return, every 100 ms after: \(rows)")
            driver.router.searchText = ""
        },
        // Results of every kind, scrolled in a small window: the captions
        // move with their rows, and none stays pinned over the others.
        .init(name: "search-scrolled", settle: .seconds(1)) { driver in
            await driver.select(.search)
            driver.resizeMainWindow(to: CGSize(width: 860, height: 560))
            driver.router.searchText = "blue"
            try? await Task.sleep(for: .seconds(2))
            driver.scrollPage(to: 120)
        },
        .init(name: "search-scrolled-restore", captures: false) { driver in
            driver.router.searchText = ""
            driver.resizeMainWindow(to: driver.options.size)
        },
        .init(name: "album") { driver in
            driver.router.searchText = ""
            await driver.select(.albums)
            driver.router.navigate(to: .album(id: "al7", preview: nil))
        },
        .init(name: "album-end") { driver in
            // The shelves load after the tracks, so wait before scrolling to the end.
            try? await Task.sleep(for: .seconds(1))
            driver.scrollPage(to: 100_000)
            try? await Task.sleep(for: .seconds(1))
            driver.scrollPage(to: 100_000)
        },
        // The toolbar's blur: a titled page shows it scrolled or with the
        // pointer over the toolbar, an untitled one only with the pointer,
        // Home never.
        .init(name: "toolbar-blur", captures: false) { driver in
            // Posted pointer moves reach no tracking area, so the toolbar's
            // strip hears of the pointer directly.
            @MainActor func pointer(overToolbar: Bool) async {
                func strip(under view: NSView) -> NSView? {
                    if NSStringFromClass(type(of: view)).hasSuffix("MacToolbarHoverStrip") { return view }
                    return view.subviews.lazy.compactMap(strip(under:)).first
                }
                guard let window = driver.mainWindow, let content = window.contentView,
                      let strip = strip(under: content),
                      let event = NSEvent.enterExitEvent(
                          with: overToolbar ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [],
                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                          context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
                      ) else { return driver.note("no toolbar strip") }
                if overToolbar { strip.mouseEntered(with: event) } else { strip.mouseExited(with: event) }
                try? await Task.sleep(for: .milliseconds(700))
            }
            driver.router.searchText = ""
            await driver.select(.albums)
            driver.scrollPage(to: 0)
            await pointer(overToolbar: false)
            driver.capture("toolbar-albums")
            await pointer(overToolbar: true)
            driver.capture("toolbar-albums-hover")
            driver.scrollPage(to: 200)
            try? await Task.sleep(for: .milliseconds(500))
            driver.capture("toolbar-albums-scrolled-hover")
            await pointer(overToolbar: false)
            driver.capture("toolbar-albums-scrolled")
            driver.router.navigate(to: .album(id: "al7", preview: nil))
            try? await Task.sleep(for: .seconds(2))
            driver.scrollPage(to: 300)
            try? await Task.sleep(for: .milliseconds(500))
            driver.capture("toolbar-album-scrolled")
            await pointer(overToolbar: true)
            driver.capture("toolbar-album-scrolled-hover")
            await pointer(overToolbar: false)
            await driver.select(.home)
            try? await Task.sleep(for: .seconds(1))
            driver.scrollPage(to: 300)
            await pointer(overToolbar: true)
            driver.capture("toolbar-home-scrolled-hover")
            await pointer(overToolbar: false)
        },
        .init(name: "artist") { driver in
            driver.router.navigate(to: .artist(id: "ar4", name: "Delta Static"))
            driver.notePath()
        },
        // The pointer over the first popular song brings out its highlight,
        // play button and menu button, which go again when it leaves.
        .init(name: "artist-hover", captures: false) { driver in
            driver.hover(at: CGPoint(x: 450, y: 545))
            try? await Task.sleep(for: .seconds(1))
            driver.capture("artist-hover")
            driver.hover(at: CGPoint(x: 640, y: 4))
            try? await Task.sleep(for: .milliseconds(500))
        },
        .init(name: "back") { driver in
            driver.notePath()
            driver.router.goBack()
            driver.notePath()
        },
        .init(name: "forward") { driver in
            // ⌘], as a key press.
            driver.press("]", keyCode: 30, modifiers: .command)
            try? await Task.sleep(for: .milliseconds(300))
            driver.notePath()
        },
        // Clicking the selected sidebar row returns its section to its root.
        // Dragging it moves the category and stays on the page.
        .init(name: "sidebar-reclick") { driver in
            await driver.select(.albums)
            driver.router.navigate(to: .album(id: "al7", preview: nil))
            try? await Task.sleep(for: .seconds(1))
            guard let sidebar = driver.sidebarTable() else { return driver.note("no sidebar") }
            let settings = driver.app.settings
            let order = settings.settings.content.libraryCategories
            await driver.drag(row: sidebar.selectedRow, of: sidebar, by: 80)
            try? await Task.sleep(for: .seconds(1))
            let moved = settings.settings.content.libraryCategories
            driver.note("drag: \(order.map(\.rawValue)) -> \(moved.map(\.rawValue))")
            settings.update { $0.content.setLibraryOrder(order) }
            try? await Task.sleep(for: .milliseconds(500))
            driver.notePath()
            // A Control-click is a right-click.
            driver.click(row: sidebar.selectedRow, of: sidebar, modifiers: .control)
            try? await Task.sleep(for: .seconds(1))
            driver.notePath()
            driver.click(row: sidebar.selectedRow, of: sidebar)
            try? await Task.sleep(for: .seconds(1))
            driver.notePath()
        },
        .init(name: "toast-over-sheet", settle: .milliseconds(900)) { driver in
            driver.router.present(.songInfo(Song(id: "so1", title: "Sheet", album: "", artist: "")))
            try? await Task.sleep(for: .seconds(1))
            driver.note("sheet presented")
            driver.app.toasts.show(.key("options.playNext"), style: .success)
            try? await Task.sleep(for: .milliseconds(300))
            driver.noteWindowOrder()
        },
        .init(name: "dismiss-sheet", captures: false) { driver in
            driver.router.sheet = nil
        },
        .init(name: "sheets", captures: false) { driver in
            let song = Song(id: "so1", title: "Sheet", album: "", artist: "")
            let sheets: [(String, GlobalSheet)] = [
                ("add-to-playlist", .addToPlaylist([song])), ("playlist-editor", .createPlaylist(songs: [song])),
                ("radio-editor", .radioEditor(nil)), ("devices", .devices), ("lyrics-settings", .lyricsSettings),
            ]
            for (name, sheet) in sheets {
                driver.router.present(sheet)
                try? await Task.sleep(for: .seconds(1))
                driver.noteWindowOrder()
                driver.capture("sheet-\(name)")
                driver.router.sheet = nil
                try? await Task.sleep(for: .seconds(1))
            }
        },
        // Playback: the fake server streams silence, and the app volume
        // goes to 0 before anything plays all the same.
        .init(name: "player", settle: .seconds(2)) { driver in
            driver.app.player.setVolume(0)
            await driver.select(.albums)
            await driver.app.player.playAlbum(id: "al1")
            _ = await driver.waitUntil(timeout: .seconds(10)) { driver.app.player.isPlaying }
            try? await Task.sleep(for: .seconds(3))
            driver.notePlayer()
            driver.noteLayout()
        },
        // A right-click on the bar's song opens the menu of its More button.
        .init(name: "bar-menu", captures: false) { driver in
            guard let bar = driver.presentation.dock?.frame else { return driver.note("no bar") }
            await driver.noteContextMenu("bar-song", at: CGPoint(x: bar.midX, y: bar.midY))
        },
        .init(name: "player-page-end") { driver in
            driver.scrollPage(to: 100_000)
        },
        .init(name: "small-window", settle: .seconds(2)) { driver in
            driver.resizeMainWindow(to: CGSize(width: 860, height: 560))
            try? await Task.sleep(for: .seconds(1))
            driver.noteLayout()
        },
        .init(name: "small-now-playing", settle: .seconds(2)) { driver in
            driver.router.presentNowPlaying()
        },
        .init(name: "restore-window", captures: false) { driver in
            driver.router.isNowPlayingPresented = false
            driver.resizeMainWindow(to: driver.options.size)
        },
        // Clicks beside the bar reach the page; its cover opens Now Playing,
        // which Esc closes. Windows of an inactive app may ignore the clicks,
        // so this needs `--snapshot-activate`.
        .init(name: "clicks", captures: false) { driver in
            await driver.select(.songs)
            try? await Task.sleep(for: .seconds(2))
            guard let bar = driver.presentation.dock?.frame else { return driver.note("no bar") }
            let table = driver.pageScrollView()?.documentView as? NSTableView
            driver.click(at: CGPoint(x: bar.minX - 20, y: bar.midY))
            try? await Task.sleep(for: .seconds(1))
            driver.note("click beside the bar: selected row \(table?.selectedRow ?? -1)")
            driver.noteFirstResponder()
            driver.click(at: CGPoint(x: bar.midX, y: bar.midY))
            let opened = await driver.waitUntil(timeout: .seconds(3)) { driver.router.isNowPlayingPresented }
            driver.note("click on the bar: now playing \(opened)")
            try? await Task.sleep(for: .seconds(1))
            driver.press("\u{1B}", keyCode: 53)
            try? await Task.sleep(for: .seconds(1))
            driver.note("escape: now playing \(driver.router.isNowPlayingPresented)")
            // The page's list takes the keyboard back.
            driver.noteFirstResponder()
            driver.router.isNowPlayingPresented = false
        },
        .init(name: "now-playing", settle: .seconds(2)) { driver in
            driver.router.presentNowPlaying()
            try? await Task.sleep(for: .seconds(1))
            driver.noteLayout()
        },
        .init(name: "now-playing-lyrics", settle: .seconds(3)) { driver in
            driver.presentation.panel = .lyrics
            try? await Task.sleep(for: .seconds(3))
            driver.note("lyrics \(driver.app.lyrics.state)".prefix(160).description)
        },
        .init(name: "now-playing-queue", settle: .seconds(2)) { driver in
            if let songs = try? await driver.app.repository.songs(ids: ["so20", "so31"]) {
                driver.app.player.enqueue(songs, position: .last)
            }
            driver.presentation.select(.queue)
            try? await Task.sleep(for: .seconds(1))
            driver.notePlayer()
        },
        .init(name: "queue-history", settle: .seconds(2)) { driver in
            // The song played past ten seconds, so skipping records it.
            driver.app.player.next()
            _ = await driver.waitUntil(timeout: .seconds(5)) { !driver.app.history.songs.isEmpty }
            driver.note("history \(driver.app.history.songs.map(\.title))")
        },
        // A queue the user scrolled keeps its place and its selected rows
        // when the song changes.
        .init(name: "queue-browsing") { driver in
            if let songs = try? await driver.app.repository.songs(ids: queueBrowsingSongs) {
                driver.app.player.enqueue(songs, position: .last)
            }
            try? await Task.sleep(for: .seconds(1))
            guard let table = driver.queueTable(), let scroll = table.enclosingScrollView else {
                return driver.note("no queue list")
            }
            noteQueue(table, driver, "opened")
            driver.scrollWheel(scroll, by: 400)
            try? await Task.sleep(for: .milliseconds(500))
            let visible = table.rows(in: table.visibleRect)
            let last = visible.location + visible.length - 1
            table.selectRowIndexes([last - 3, last - 2], byExtendingSelection: false)
            try? await Task.sleep(for: .milliseconds(500))
            noteQueue(table, driver, "before next")
            driver.capture("queue-browsed")
            driver.app.player.next()
            try? await Task.sleep(for: .seconds(1))
            noteQueue(table, driver, "after next")
        },
        // Playing one of its rows puts it back at what plays next.
        .init(name: "queue-jump", captures: false) { driver in
            guard let table = driver.queueTable() else { return driver.note("no queue list") }
            let responder = driver.mainWindow?.firstResponder
            driver.mainWindow?.makeFirstResponder(table)
            let visible = table.rows(in: table.visibleRect)
            table.selectRowIndexes([visible.location + visible.length - 5], byExtendingSelection: false)
            try? await Task.sleep(for: .milliseconds(500))
            noteQueue(table, driver, "before return")
            driver.press("\r", keyCode: 36)
            try? await Task.sleep(for: .seconds(1))
            noteQueue(table, driver, "after return")
            driver.capture("queue-jump")
            let player = driver.app.player
            player.remove(entries: player.queue.userQueue.filter { queueBrowsingSongs.contains($0.song.id) })
            driver.mainWindow?.makeFirstResponder(responder)
        },
        .init(name: "now-playing-closed", settle: .seconds(2)) { driver in
            driver.router.isNowPlayingPresented = false
        },
        // Frame pacing of the player: opening and closing, its pages, and a
        // resize while it is open, plus a frame of opening and of closing.
        .init(name: "player-motion", captures: false) { driver in
            guard let window = driver.mainWindow, let view = window.contentView else { return }
            let monitor = MacFrameMonitor()
            let router = driver.router
            let presentation = driver.presentation
            @MainActor func measure(_ name: String, _ run: @MainActor () async -> Void) async {
                monitor.start(in: view)
                await run()
                driver.note("motion \(name): \(monitor.stop())")
            }
            await measure("idle bar") { try? await Task.sleep(for: .seconds(1)) }
            await measure("open and close") {
                for _ in 0..<3 {
                    router.presentNowPlaying()
                    try? await Task.sleep(for: .milliseconds(900))
                    router.isNowPlayingPresented = false
                    try? await Task.sleep(for: .milliseconds(900))
                }
            }
            // A frame of each flight, which captures as it happens.
            router.presentNowPlaying()
            try? await Task.sleep(for: .milliseconds(120))
            driver.capture("now-playing-opening")
            try? await Task.sleep(for: .seconds(1))
            router.isNowPlayingPresented = false
            try? await Task.sleep(for: .milliseconds(120))
            driver.capture("now-playing-closing")
            try? await Task.sleep(for: .seconds(1))
            router.presentNowPlaying()
            presentation.panel = nil
            try? await Task.sleep(for: .seconds(1))
            await measure("idle cover") { try? await Task.sleep(for: .seconds(1)) }
            await measure("pages") {
                for panel in [NowPlayingPanel.lyrics, .queue, .lyrics, nil] {
                    presentation.panel = panel
                    try? await Task.sleep(for: .milliseconds(900))
                }
            }
            presentation.panel = .lyrics
            try? await Task.sleep(for: .seconds(1))
            await measure("idle lyrics") { try? await Task.sleep(for: .seconds(2)) }
            await measure("resize") {
                let start = driver.options.size
                for step in 0...30 {
                    let f = CGFloat(step <= 15 ? step : 30 - step) / 15
                    driver.resizeMainWindow(to: CGSize(width: start.width - 420 * f, height: start.height - 260 * f))
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
            presentation.panel = nil
            router.isNowPlayingPresented = false
            try? await Task.sleep(for: .seconds(1))
        },
        // Keys: Space and Command-arrows play, pause and skip, except while
        // a text field is being edited.
        .init(name: "keys", captures: false) { driver in
            guard let window = driver.mainWindow else { return }
            let right = "\u{F703}"
            window.makeFirstResponder(nil)
            let wasPlaying = driver.app.player.isPlaying
            driver.press(" ", keyCode: 49)
            try? await Task.sleep(for: .milliseconds(800))
            driver.note("space: playing \(wasPlaying) -> \(driver.app.player.isPlaying)")
            driver.press(" ", keyCode: 49)
            try? await Task.sleep(for: .milliseconds(800))
            driver.note("space again: playing \(driver.app.player.isPlaying)")
            let player = driver.app.player
            let position = Int(player.clock.position())
            driver.press(right, keyCode: 124, modifiers: [.command, .option, .numericPad, .function])
            try? await Task.sleep(for: .milliseconds(800))
            driver.note("option-cmd-right: position \(position) -> \(Int(player.clock.position()))")
            let before = player.currentSong?.title ?? "-"
            driver.press(right, keyCode: 124, modifiers: [.command, .numericPad, .function])
            _ = await driver.waitUntil(timeout: .seconds(3)) { player.currentSong?.title != before }
            driver.note("cmd-right: \(before) -> \(player.currentSong?.title ?? "-")")
            // Down only: the app volume stays at 0.
            driver.press("\u{F701}", keyCode: 125, modifiers: [.command, .numericPad, .function])
            try? await Task.sleep(for: .milliseconds(300))
            driver.note("cmd-down: volume \(player.volume)")
            driver.router.focusSearch()
            _ = await driver.waitUntil(timeout: .seconds(3)) { window.firstResponder is NSText }
            driver.noteFirstResponder()
            let playing = driver.app.player.isPlaying
            let song = driver.app.player.currentSong?.title ?? "-"
            driver.press("a", keyCode: 0)
            driver.press(" ", keyCode: 49)
            driver.press("b", keyCode: 11)
            driver.press(right, keyCode: 124, modifiers: [.command, .numericPad, .function])
            try? await Task.sleep(for: .milliseconds(800))
            driver.note(
                "typing: text '\(driver.router.searchText)' playing \(playing) -> \(driver.app.player.isPlaying) "
                    + "song \(song) -> \(driver.app.player.currentSong?.title ?? "-")"
            )
            driver.router.searchText = ""
            window.makeFirstResponder(nil)
            await driver.select(.albums)
        },
        .init(name: "dock-menu", captures: false) { driver in
            let menu = MacAppDelegate.shared.applicationDockMenu(NSApp)
            let items = menu?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.isEnabled ? "" : " (disabled)") } ?? []
            driver.note("dock menu: \(items)")
        },
        .init(name: "settings", settle: .seconds(2)) { driver in
            driver.router.openSettings(.appearance)
            try? await Task.sleep(for: .seconds(2))
            driver.noteWindows("windows with settings")
        },
        .init(name: "close-settings", captures: false) { driver in
            for window in NSApp.windows where window.isVisible && window.identifier?.rawValue.hasPrefix(MacWindowID.main) != true {
                window.performClose(nil)
            }
        },
        .init(name: "debug-window", settle: .seconds(3)) { driver in
            driver.performMenuItem(titled: driver.app.localizer("native.mac.menu.debug"))
            try? await Task.sleep(for: .seconds(1))
            driver.noteWindows("windows with debug")
        },
        .init(name: "close-debug", captures: false) { driver in
            for window in NSApp.windows where window.isVisible && window.identifier?.rawValue.hasPrefix(MacWindowID.main) != true {
                window.performClose(nil)
            }
        },
        .init(name: "menus-language", captures: false) { driver in
            let previous = driver.app.settings.settings.languageCode
            driver.app.settings.update { $0.languageCode = "de" }
            try? await Task.sleep(for: .seconds(1))
            driver.dumpMenus(to: "menus-de.txt")
            driver.app.settings.update { $0.languageCode = previous }
            try? await Task.sleep(for: .milliseconds(500))
        },
        // Closing the window keeps the app and playback; the Dock brings
        // the window back.
        .init(name: "close-reopen", settle: .seconds(2)) { driver in
            let isMain = { (window: NSWindow) in window.identifier?.rawValue.hasPrefix(MacWindowID.main) == true }
            NSApp.windows.first { isMain($0) && $0.isVisible }?.performClose(nil)
            try? await Task.sleep(for: .seconds(2))
            driver.noteWindows("after close (playing \(driver.app.player.isPlaying))")
            let handled = MacAppDelegate.shared.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
            _ = await driver.waitUntil(timeout: .seconds(5)) { NSApp.windows.contains { isMain($0) && $0.isVisible } }
            driver.noteWindows("after reopen (default handling \(handled), section \(driver.router.section.storageKey))")
            try? await Task.sleep(for: .seconds(1))
            driver.noteLayout()
        },
        .init(name: "player-paused") { driver in
            driver.app.player.pause()
            driver.app.player.seek(to: 14)
            driver.app.player.toggleShuffle()
            driver.app.player.cycleRepeat()
            try? await Task.sleep(for: .milliseconds(600))
            driver.notePlayer()
        },
        .init(name: "radio", settle: .seconds(3)) { driver in
            await driver.app.radios.load()
            driver.app.player.playRadio(driver.app.radios.stations, index: 0)
            _ = await driver.waitUntil(timeout: .seconds(10)) { driver.app.player.isRadio }
            driver.notePlayer()
        },
        .init(name: "radio-menu", captures: false) { driver in
            guard let bar = driver.presentation.dock?.frame else { return driver.note("no bar") }
            await driver.noteContextMenu("bar-radio", at: CGPoint(x: bar.midX, y: bar.midY))
        },
        .init(name: "stop-radio", captures: false) { driver in
            driver.app.player.pause()
            await driver.app.player.playAlbum(id: "al7", startingAt: 2)
            _ = await driver.waitUntil(timeout: .seconds(10)) { driver.app.player.isPlaying }
            driver.app.player.pause()
        },
        // Go to Current Song opens the album of the song playing now once,
        // however often it is chosen, and over Now Playing only closes the
        // player. ⌘L does so before the View menu was opened since.
        .init(name: "current-song", settle: .seconds(2)) { driver in
            let player = driver.app.player
            player.setVolume(0)
            await player.playAlbum(id: "al1")
            _ = await driver.waitUntil(timeout: .seconds(10)) { player.currentSong?.albumId == "al1" }
            await driver.select(.albums)
            driver.press("l", keyCode: 37, modifiers: .command)
            try? await Task.sleep(for: .milliseconds(500))
            driver.performMenuItem(titled: driver.app.localizer("native.mac.menu.goToCurrentSong"))
            try? await Task.sleep(for: .milliseconds(500))
            driver.notePath()
            driver.router.presentNowPlaying()
            try? await Task.sleep(for: .seconds(1))
            driver.press("l", keyCode: 37, modifiers: .command)
            try? await Task.sleep(for: .milliseconds(500))
            driver.note("now playing \(driver.router.isNowPlayingPresented)")
            driver.notePath()
            await player.playAlbum(id: "al7")
            _ = await driver.waitUntil(timeout: .seconds(10)) { player.currentSong?.albumId == "al7" }
            driver.press("l", keyCode: 37, modifiers: .command)
            try? await Task.sleep(for: .milliseconds(500))
            driver.notePath()
            player.pause()
        },
    ]

    /// Songs queued to make the queue longer than its window.
    private static let queueBrowsingSongs = (40..<48).map { "so\($0)" }

    private static func noteQueue(_ table: NSTableView, _ driver: MacSnapshotDriver, _ label: String) {
        let offset = Int(table.enclosingScrollView?.contentView.bounds.minY ?? -1)
        let visible = table.rows(in: table.visibleRect)
        driver.note(
            "queue \(label): offset \(offset) selected \(Array(table.selectedRowIndexes)) "
                + "rows \(visible.location)..<\(visible.location + visible.length) of \(table.numberOfRows) "
                + "song \(driver.app.player.currentSong?.title ?? "-")"
        )
    }
}

private extension MacSnapshotDriver {
    /// What the Search page shows: "genres" without a results list (the
    /// sidebar's is narrow), "spinner" for an empty one, or its row count.
    func searchResultRows() -> String {
        guard let table = pageTable(), table.frame.width > 400 else { return "genres" }
        return table.numberOfRows == 0 ? "spinner" : "\(table.numberOfRows) rows"
    }
}
#endif

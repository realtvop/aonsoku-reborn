import AonsokuKit
import AppKit
import Observation
import Perception
import SwiftUI

/// What the menu bar's titles and enablement depend on, mirrored from the
/// stores. SwiftUI rebuilds `Commands` when an observed object changes, but
/// not when a Perceptible store read inside a menu does, so this reads the
/// stores under `withObservationTracking` and publishes a new snapshot after
/// each change.
@MainActor
final class MacCommandState: ObservableObject {
    struct Snapshot: Equatable {
        var hasMedia = false
        var isPlaying = false
        var isRadio = false
        var isShuffleActive = false
        var repeatMode = AudioRepeatMode.off
        var canSeek = false
        /// A library song is current: a Companion preview has no favorite.
        var canLike = false
        var albumId: String?
        var isFavorite = false
        var sleepTimer = SleepTimerState.off
        var canGoBack = false
        var canGoForward = false
        var isNowPlayingPresented = false
        var panel: PlayerPanel?
        var isSignedIn = false
        var isSyncing = false
        var isOnline = false
        /// Retitles the menus when the language changes.
        var language = ""
    }

    @Published private(set) var snapshot = Snapshot()

    private let app: AppModel
    private let router: Router
    private let presentation: PlayerPresentationState

    init(app: AppModel, router: Router, presentation: PlayerPresentationState) {
        self.app = app
        self.router = router
        self.presentation = presentation
        observe()
    }

    private func observe() {
        // Perceptible stores use Observation itself on macOS 14 and later.
        let next = withObservationTracking {
            read()
        } onChange: {
            // Called before the change lands; read it on the next turn.
            Task { @MainActor in self.observe() }
        }
        if next != snapshot { snapshot = next }
    }

    private func read() -> Snapshot {
        let player = app.player
        let song = player.currentSong
        return Snapshot(
            hasMedia: player.hasMedia,
            isPlaying: player.isPlaying,
            isRadio: player.isRadio,
            isShuffleActive: player.isShuffleActive,
            repeatMode: player.repeatMode,
            canSeek: player.hasMedia && !player.isRadio && player.clock.duration > 0,
            canLike: song.map { !$0.isCompanionPreview } ?? false,
            albumId: song?.albumId,
            isFavorite: song.map { app.favorites.isFavorite(.song, id: $0.id) } ?? false,
            sleepTimer: player.sleepTimer,
            canGoBack: router.canGoBack,
            canGoForward: router.canGoForward,
            isNowPlayingPresented: router.isNowPlayingPresented,
            panel: presentation.panel,
            isSignedIn: app.session.isSignedIn,
            isSyncing: app.sync.isSyncing,
            isOnline: app.network.isOnline,
            language: app.localizer.language.code
        )
    }
}

/// The menu bar: File, Edit, View, Playback, Library and Help commands with
/// their shortcuts, titled through the Localizer, enabled from
/// `MacCommandState`. Space plays and pauses except while typing
/// (`MacKeyRouting`).
struct MacCommands: Commands {
    let app: AppModel
    let router: Router
    let presentation: PlayerPresentationState
    @ObservedObject var state: MacCommandState

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        let now = state.snapshot
        let t = app.localizer
        CommandGroup(replacing: .appInfo) {
            Button(t("native.mac.menu.about")) {
                openWindow(id: MacWindowID.about)
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(t("native.mac.menu.newPlaylist")) {
                router.present(.createPlaylist(songs: []))
            }
            .keyboardShortcut("n")
            .disabled(!now.isSignedIn)
        }
        CommandGroup(after: .textEditing) {
            Button(t("sidebar.search")) {
                router.focusSearch()
            }
            .keyboardShortcut("f")
            .disabled(!now.isSignedIn)
        }
        CommandGroup(before: .sidebar) {
            viewItems(now, t)
        }
        CommandMenu(t("shortcuts.playback.label")) {
            playbackItems(now, t)
        }
        CommandMenu(t("sidebar.library")) {
            Button(t("settings.storage.sync.syncNow")) {
                app.sync.syncNow()
            }
            .keyboardShortcut("r")
            .disabled(!now.isSignedIn || now.isSyncing || !now.isOnline)
            if now.isSyncing {
                Button(t("settings.storage.sync.cancel")) {
                    app.sync.cancel()
                }
            }
        }
        // The main window's item. SwiftUI lists it only beside other windows'
        // items, and About and Native Player Debug… have theirs in the
        // Aonsoku and Help menus instead.
        CommandGroup(replacing: .singleWindowList) {
            Button(AppInfo.name) {
                openWindow(id: MacWindowID.main)
            }
        }
        CommandGroup(replacing: .help) {
            Button(t("native.mac.menu.website")) {
                openURL(AppInfo.repositoryURL)
            }
            Divider()
            Button(t("native.mac.menu.debug")) {
                openWindow(id: MacWindowID.debug)
            }
        }
    }

    // MARK: View

    /// Now Playing and its panels, the current song's album, Back and Forward.
    @ViewBuilder
    private func viewItems(_ now: MacCommandState.Snapshot, _ t: Localizer) -> some View {
        Button(t(now.isNowPlayingPresented ? "native.mac.player.hideNowPlaying" : "native.mac.player.showNowPlaying")) {
            if now.isNowPlayingPresented {
                router.isNowPlayingPresented = false
            } else {
                router.presentNowPlaying()
            }
        }
        .keyboardShortcut("i", modifiers: [.command, .control])
        .disabled(!now.hasMedia && !now.isNowPlayingPresented)
        Toggle(t("fullscreen.lyrics"), isOn: panelBinding(.lyrics, now))
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(!now.hasMedia || now.isRadio)
        Toggle(t("fullscreen.queue"), isOn: panelBinding(.queue, now))
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(!now.hasMedia || now.isRadio)
        Button(t("native.mac.menu.goToCurrentSong")) {
            MacNavigationShortcut.currentSong.perform(router, player: app.player)
        }
        .keyboardShortcut(MacNavigationShortcut.currentSong.key)
        .disabled(now.albumId == nil)
        Divider()
        Button(t("navigation.back")) {
            MacNavigationShortcut.back.perform(router, player: app.player)
        }
        .keyboardShortcut(MacNavigationShortcut.back.key)
        .disabled(!now.canGoBack || now.isNowPlayingPresented)
        Button(t("native.mac.navigation.forward")) {
            MacNavigationShortcut.forward.perform(router, player: app.player)
        }
        .keyboardShortcut(MacNavigationShortcut.forward.key)
        .disabled(!now.canGoForward || now.isNowPlayingPresented)
    }

    /// On while Now Playing shows `target`; switching it off returns to the
    /// cover.
    private func panelBinding(_ target: PlayerPanel, _ now: MacCommandState.Snapshot) -> Binding<Bool> {
        Binding(
            get: { now.isNowPlayingPresented && now.panel == target },
            set: { isOn in
                guard isOn else {
                    presentation.panel = nil
                    return
                }
                if target == .queue { presentation.prepareQueueForPresentation?() }
                presentation.panel = target
                router.presentNowPlaying()
            }
        )
    }

    // MARK: Playback

    /// Play and pause, next and previous, seeking, volume, shuffle and
    /// repeat, the like and the sleep timer, for whatever device the player
    /// controls.
    @ViewBuilder
    private func playbackItems(_ now: MacCommandState.Snapshot, _ t: Localizer) -> some View {
        let player = app.player
        shortcutItem(.playPause, t(now.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"), isEnabled: now.hasMedia)
        shortcutItem(.next, t("player.tooltips.next"), isEnabled: now.hasMedia)
        shortcutItem(.previous, t("player.tooltips.previous"), isEnabled: now.hasMedia)
        Divider()
        shortcutItem(.seekForward, t("native.mac.menu.seekForward"), isEnabled: now.canSeek)
        shortcutItem(.seekBackward, t("native.mac.menu.seekBackward"), isEnabled: now.canSeek)
        Divider()
        shortcutItem(.volumeUp, t("native.mac.menu.increaseVolume"), isEnabled: true)
        shortcutItem(.volumeDown, t("native.mac.menu.decreaseVolume"), isEnabled: true)
        Divider()
        Toggle(t("shortcuts.playback.shuffle"), isOn: Binding(
            get: { now.isShuffleActive },
            set: { _ in player.toggleShuffle() }
        ))
        .disabled(!now.hasMedia || now.isRadio)
        Picker(t("shortcuts.playback.repeat"), selection: Binding(
            get: { now.repeatMode },
            set: { player.setRepeatMode($0) }
        )) {
            Text(t("native.mac.menu.repeatOff")).tag(AudioRepeatMode.off)
            Text(t("native.mac.menu.repeatAll")).tag(AudioRepeatMode.all)
            Text(t("native.mac.menu.repeatOne")).tag(AudioRepeatMode.one)
        }
        .disabled(!now.hasMedia || now.isRadio)
        Divider()
        Button(t(now.isFavorite ? "options.unlike" : "options.like")) {
            Task { await player.toggleFavoriteCurrent() }
        }
        .disabled(!now.canLike)
        Menu(t("native.mac.menu.sleepTimer")) {
            ForEach(SleepTimerState.presetMinutes, id: \.self) { minutes in
                Button(t("native.mac.menu.sleepTimerMinutes", ["count": String(minutes)])) {
                    player.setSleepTimer(minutes: minutes)
                }
            }
            Toggle(t("native.mac.menu.sleepTimerEndOfSong"), isOn: Binding(
                get: { now.sleepTimer == .endOfTrack },
                set: { $0 ? player.setSleepTimerEndOfTrack() : player.cancelSleepTimer() }
            ))
            if now.sleepTimer.isActive {
                Divider()
                Button(t("native.mac.menu.sleepTimerCancel")) {
                    player.cancelSleepTimer()
                }
            }
        }
        .disabled(!now.hasMedia)
    }

    private func shortcutItem(_ shortcut: MacPlaybackShortcut, _ title: String, isEnabled: Bool) -> some View {
        Button(title) {
            shortcut.perform(app.player)
        }
        .keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        .disabled(!isEnabled)
    }
}

/// The Playback menu's keys. `MacKeyRouting` matches key presses against
/// them too, so they act at once whatever state the menu bar last showed,
/// and give way to a text field being edited.
enum MacPlaybackShortcut: CaseIterable {
    case playPause, next, previous, seekForward, seekBackward, volumeUp, volumeDown

    var key: KeyEquivalent {
        switch self {
        case .playPause: .space
        case .next, .seekForward: .rightArrow
        case .previous, .seekBackward: .leftArrow
        case .volumeUp: .upArrow
        case .volumeDown: .downArrow
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .playPause: []
        case .next, .previous, .volumeUp, .volumeDown: .command
        case .seekForward, .seekBackward: [.command, .option]
        }
    }

    private var keyCode: UInt16 {
        switch self {
        case .playPause: 49
        case .next, .seekForward: 124
        case .previous, .seekBackward: 123
        case .volumeUp: 126
        case .volumeDown: 125
        }
    }

    private var eventModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.option) { flags.insert(.option) }
        return flags
    }

    /// The shortcut a key press is, ignoring the flags arrow keys carry.
    static func matching(_ event: NSEvent) -> MacPlaybackShortcut? {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return allCases.first { $0.keyCode == event.keyCode && $0.eventModifiers == flags }
    }

    @MainActor
    func canPerform(_ player: PlayerStore) -> Bool {
        switch self {
        case .playPause, .next, .previous: player.hasMedia
        case .seekForward, .seekBackward: player.hasMedia && !player.isRadio && player.clock.duration > 0
        case .volumeUp, .volumeDown: true
        }
    }

    @MainActor
    func perform(_ player: PlayerStore) {
        switch self {
        case .playPause: player.togglePlayPause()
        case .next: player.next()
        case .previous: player.previous()
        case .seekForward: seek(player, by: 10)
        case .seekBackward: seek(player, by: -10)
        case .volumeUp: player.setVolume(min(player.volume + 0.1, 1))
        case .volumeDown: player.setVolume(max(player.volume - 0.1, 0))
        }
    }

    @MainActor
    private func seek(_ player: PlayerStore, by seconds: TimeInterval) {
        let clock = player.clock
        player.seek(to: min(max(clock.position() + seconds, 0), clock.duration))
    }
}

/// The View menu's Go to Current Song, Back and Forward keys, which
/// `MacKeyRouting` performs too: the menu's items keep the state it showed
/// when it last opened.
enum MacNavigationShortcut: CaseIterable {
    case currentSong, back, forward

    var key: KeyEquivalent {
        switch self {
        case .currentSong: "l"
        case .back: "["
        case .forward: "]"
        }
    }

    static func matching(_ event: NSEvent) -> MacNavigationShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .command else { return nil }
        return allCases.first { event.charactersIgnoringModifiers == String($0.key.character) }
    }

    @MainActor
    func canPerform(_ router: Router, player: PlayerStore) -> Bool {
        switch self {
        case .currentSong: player.currentSong?.albumId != nil
        case .back: !router.isNowPlayingPresented && router.canGoBack
        case .forward: !router.isNowPlayingPresented && router.canGoForward
        }
    }

    @MainActor
    func perform(_ router: Router, player: PlayerStore) {
        switch self {
        case .currentSong:
            guard let albumId = player.currentSong?.albumId else { return }
            router.navigate(to: .album(id: albumId, preview: nil))
        case .back: router.goBack()
        case .forward: router.goForward()
        }
    }
}

// MARK: - Keys shared with text editing

/// Routes the Playback shortcuts: while a text field is being edited, the
/// keys they share with text editing (Space, and Command with an arrow for
/// line, document and word moves) go to the text, past the menus' key
/// equivalents. Otherwise the shortcut acts on the player at once. Sheets
/// and panels keep Space for their own buttons. Esc closes Now Playing, ⌘L
/// opens the playing song's album, and ⌘[ and ⌘] go back and forward in the
/// main window.
@MainActor
enum MacKeyRouting {
    private static var monitor: Any?

    static func install(player: PlayerStore, router: Router) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Local monitors run on the main thread, which owns the event.
            nonisolated(unsafe) let keyEvent = event
            let consumed = MainActor.assumeIsolated {
                closesNowPlaying(keyEvent, router: router)
                    || navigates(keyEvent, router: router, player: player)
                    || route(keyEvent, player: player)
            }
            return consumed ? nil : event
        }
    }

    /// Esc in the main window, unless a text field or a sheet uses it.
    private static func closesNowPlaying(_ event: NSEvent, router: Router) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.keyCode == 53, flags.isEmpty, router.isNowPlayingPresented,
              let window = event.window,
              window.identifier?.rawValue.hasPrefix(MacWindowID.main) == true,
              window.attachedSheet == nil, !(window.firstResponder is NSText)
        else { return false }
        router.isNowPlayingPresented = false
        return true
    }

    /// Go to Current Song, Back and Forward in the main window, unless a
    /// sheet covers it. A key that cannot act there goes no further either,
    /// past a stale menu item.
    private static func navigates(_ event: NSEvent, router: Router, player: PlayerStore) -> Bool {
        guard let shortcut = MacNavigationShortcut.matching(event), let window = event.window,
              window.identifier?.rawValue.hasPrefix(MacWindowID.main) == true, window.attachedSheet == nil
        else { return false }
        if shortcut.canPerform(router, player: player) { shortcut.perform(router, player: player) }
        return true
    }

    /// True when the event was delivered here and must go no further.
    private static func route(_ event: NSEvent, player: PlayerStore) -> Bool {
        guard let shortcut = MacPlaybackShortcut.matching(event) else { return false }
        if let window = event.window {
            if window.firstResponder is NSText {
                window.sendEvent(event)
                return true
            }
            let isModal = window.sheetParent != nil || window.attachedSheet != nil || window is NSPanel
            if shortcut == .playPause, isModal || !player.hasMedia {
                window.sendEvent(event)
                return true
            }
        }
        guard shortcut.canPerform(player) else { return false }
        shortcut.perform(player)
        return true
    }
}

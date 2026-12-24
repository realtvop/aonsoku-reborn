import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Songs

/// A source's song in a list: the library's own copy when it has one,
/// otherwise the preview that plays from the source.
struct CompanionSong: Identifiable {
    /// Its place in the list, which can hold the same song twice.
    let id: Int
    let result: CompanionDiscoveryResult
    let song: Song
    /// False for a song the source cannot play before it is added.
    let isPlayable: Bool
}

extension CompanionStore {
    /// The song a result plays at once: the library's file, or the preview.
    func song(for result: CompanionDiscoveryResult) -> Song? {
        librarySong(for: result) ?? result.previewSong
    }

    /// The songs of a list. An album's tracks take what they leave out from
    /// `album`, the item of their page.
    func songs(_ results: [CompanionDiscoveryResult], of album: CompanionDiscoveryResult? = nil) -> [CompanionSong] {
        results.enumerated().map { index, result in
            if let song = librarySong(for: result) {
                return CompanionSong(id: index, result: result, song: song, isPlayable: true)
            }
            return CompanionSong(
                id: index, result: result, song: result.sourceSong(of: album),
                isPlayable: result.supportsInstantPreview
            )
        }
    }

    /// The queue a page's results make, named `sourceName`.
    func previews(_ results: [CompanionDiscoveryResult], sourceName: String?) -> CompanionPreviewList {
        CompanionPreviewList(songs: results.compactMap { song(for: $0) }, sourceName: sourceName)
    }

    /// What Add to Library adds for a result; nil when nothing can add it.
    func addItem(for result: CompanionDiscoveryResult) -> CompanionAddItem? {
        guard capabilities?.canDownload(result) == true else { return nil }
        return CompanionAddItem(result)
    }

    /// Why the server cannot add to the library; nil when it can.
    func addUnavailableReason(_ t: Localizer) -> String? {
        if canAddToLibrary { return nil }
        guard isConnected, let capabilities else { return t("companion.unreachable") }
        if capabilities.auth.authenticated == false { return t("companion.unauthorized") }
        guard let acquisition = capabilities.modules.acquisition else { return t("companion.add.unsupported") }
        return t("companion.add.unavailable", ["reason": acquisition.reason ?? "—"])
    }
}

// MARK: - Add to library

/// An Add to Library action in each of its states.
@MainActor
struct CompanionAddAction {
    let item: CompanionAddItem
    let companion: CompanionStore
    let router: Router
    let toasts: ToastCenter
    let t: Localizer

    /// Add to Library for the source's song a preview plays, in the player's
    /// menus and in the place of its heart; nil for any other song.
    static func preview(_ song: Song, context: AppContext) -> CompanionAddAction? {
        guard let item = CompanionAddItem(preview: song) else { return nil }
        return CompanionAddAction(
            item: item, companion: context.companion, router: context.router, toasts: context.toasts, t: context.t
        )
    }

    var state: CompanionAddState { companion.addState(of: item) }

    func label(_ state: CompanionAddState) -> String {
        switch state {
        case .add: return t("companion.add.add")
        case .working: return t("companion.add.working")
        case .ready: return t("companion.discover.inLibrary")
        case .attention: return t("companion.add.attention")
        case let .failed(message):
            let label = t("companion.add.retry")
            return message.isEmpty ? label : "\(label) (\(message))"
        }
    }

    /// Adds it, tries again, or opens the run that needs the user. Where the
    /// server cannot add, it says why.
    func perform() {
        switch state {
        case .add, .failed:
            if let reason = companion.addUnavailableReason(t) {
                return toasts.show(.text(reason), duration: .seconds(4))
            }
            run { try await companion.addToLibrary(item) }
        case let .attention(runId):
            if let runId { router.navigate(to: .companionRun(id: runId)) }
        case .working, .ready:
            break
        }
    }

    /// What it shows and does as a menu item.
    var menuItem: (title: String, symbol: String, isEnabled: Bool, perform: () -> Void) {
        let state = state
        if case .working = state { return (t("companion.add.cancel"), "stop.circle", true, stop) }
        return (label(state), Self.symbol(state), state != .ready, perform)
    }

    private static func symbol(_ state: CompanionAddState) -> String {
        switch state {
        case .add, .working: "plus.circle"
        case .ready: "checkmark"
        case .attention: "exclamationmark.triangle"
        case .failed: "arrow.clockwise"
        }
    }

    func stop() {
        run { try await companion.stopAdding(item) }
    }

    private func run(_ task: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await task()
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}

/// Adds a source's item to the library with one press and shows how far it
/// is; while it works, a press offers to stop it.
struct CompanionAddButton: View {
    let item: CompanionAddItem
    /// The size of its symbol: a row's, or a page header's.
    var symbolSize: CGFloat = 15
    var side: CGFloat = AppMetrics.iconButton

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let action = CompanionAddAction(item: item, companion: companion, router: router, toasts: toasts, t: t)
            let state = action.state
            Group {
                switch state {
                case let .working(progress):
                    Menu {
                        Button(t("companion.add.cancel"), systemImage: "stop.circle", role: .destructive) {
                            action.stop()
                        }
                    } label: {
                        // A ring without a number turns, so that it looks alive.
                        ProgressRing(progress: progress.flatMap { $0 > 0.05 && $0 < 1 ? $0 : nil }, diameter: symbolSize)
                            .frame(width: side, height: side)
                            .contentShape(Circle())
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                case .ready:
                    symbol("checkmark", style: AnyShapeStyle(.green))
                case .add:
                    button("plus", style: AnyShapeStyle(.tint), action)
                        .opacity(companion.canAddToLibrary ? 1 : 0.5)
                case .attention:
                    button("exclamationmark.triangle", style: AnyShapeStyle(.orange), action)
                case .failed:
                    button("arrow.clockwise", style: AnyShapeStyle(.red), action)
                }
            }
            .accessibilityLabel(action.label(state))
            .help(action.label(state))
        }
    }

    private func button(_ name: String, style: AnyShapeStyle, _ action: CompanionAddAction) -> some View {
        Button {
            action.perform()
        } label: {
            symbol(name, style: style)
        }
        .buttonStyle(.touchFeedback)
        .hoverEffect(.highlight)
    }

    private func symbol(_ name: String, style: AnyShapeStyle) -> some View {
        Image(systemName: name)
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(style)
            .frame(width: side, height: side)
            .contentShape([.interaction, .hoverEffect], Circle())
            .appSymbolTransition()
    }
}

/// Add to Library in a menu, in each of its states.
struct CompanionAddMenuItem: View {
    let item: CompanionAddItem

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let action = CompanionAddAction(item: item, companion: companion, router: router, toasts: toasts, t: t)
            let menuItem = action.menuItem
            Button(action: menuItem.perform) {
                Label(menuItem.title, systemImage: menuItem.symbol)
            }
            .disabled(!menuItem.isEnabled)
        }
    }
}

// MARK: - Menus

/// The actions of a source's item: Play Next and Last for `songs`, Add to
/// Library, its form with options, its album, its artist and its page at the
/// source.
struct CompanionItemMenuItems: View {
    let result: CompanionDiscoveryResult
    /// What it plays; none for one whose songs are not known here.
    var songs: [Song] = []
    var context: SongMenuContext = .standard

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.companionDownload) private var download

    var body: some View {
        WithPerceptionTracking {
            let capabilities = companion.capabilities
            if !songs.isEmpty {
                Section {
                    Button {
                        player.enqueue(songs, position: .next, announcingWith: toasts)
                    } label: {
                        Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
                    }
                    if !player.queue.userQueue.isEmpty {
                        Button {
                            player.enqueue(songs, position: .last, announcingWith: toasts)
                        } label: {
                            Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                        }
                    }
                }
            }
            Section {
                if let item = companion.addItem(for: result) {
                    CompanionAddMenuItem(item: item)
                }
                if let download, capabilities?.canDownload(result) == true {
                    Button {
                        download(result)
                    } label: {
                        Label(t("companion.add.options"), systemImage: "slider.horizontal.3")
                    }
                }
            }
            Section {
                if context != .album, let route = capabilities?.albumRoute(for: result) {
                    Button {
                        router.navigate(to: route)
                    } label: {
                        Label(t("options.goto.album"), systemImage: "square.stack")
                    }
                }
                if let route = capabilities?.artistRoute(for: result) {
                    Button {
                        router.navigate(to: route)
                    } label: {
                        Label(t("options.goto.artist"), systemImage: "music.mic")
                    }
                }
                CompanionSourceLink(provider: result.provider, page: result.sourceLink)
            }
        }
    }

    /// Whether the menu has anything in it.
    @MainActor
    static func hasItems(_ result: CompanionDiscoveryResult, companion: CompanionStore) -> Bool {
        let capabilities = companion.capabilities
        return result.sourceLink != nil || companion.song(for: result) != nil
            || capabilities?.canDownload(result) == true || capabilities?.artistRoute(for: result) != nil
    }
}

/// "Open in <source>".
struct CompanionSourceLink: View {
    let provider: String
    let page: URL?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if let page {
                let name = companion.capabilities?.providerName(provider) ?? provider
                Link(destination: page) {
                    Label(t("companion.explore.openIn", ["name": name]), systemImage: "safari")
                }
            }
        }
    }
}

/// The menu of any result: a song's own menu when the library has it.
struct CompanionResultMenuItems: View {
    let result: CompanionDiscoveryResult
    var context: SongMenuContext = .standard

    @Environment(CompanionStore.self) private var companion

    var body: some View {
        WithPerceptionTracking {
            if let song = companion.librarySong(for: result) {
                SongMenuItems(song: song, context: context)
                Section {
                    CompanionSourceLink(provider: result.provider, page: result.sourceLink)
                }
            } else {
                CompanionItemMenuItems(result: result, songs: result.previewSong.map { [$0] } ?? [], context: context)
            }
        }
    }
}

/// The menu of the rows selected in a Mac list of a source's songs.
struct CompanionSelectionMenuItems: View {
    let songs: [CompanionSong]
    var context: SongMenuContext = .standard
    let play: () -> Void

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if !songs.isEmpty {
                Button(action: play) {
                    Label(t("options.play"), systemImage: "play")
                }
                if songs.count == 1 {
                    CompanionResultMenuItems(result: songs[0].result, context: context)
                } else {
                    severalSongs
                }
            }
        }
    }

    @ViewBuilder
    private var severalSongs: some View {
        let playable = songs.filter(\.isPlayable).map(\.song)
        if !playable.isEmpty {
            Button {
                player.enqueue(playable, position: .next, announcingWith: toasts)
            } label: {
                Label(t("options.playNext"), systemImage: QueueSymbol.playNext)
            }
            if !player.queue.userQueue.isEmpty {
                Button {
                    player.enqueue(playable, position: .last, announcingWith: toasts)
                } label: {
                    Label(t("options.addLast"), systemImage: QueueSymbol.playLast)
                }
            }
        }
        let missing = songs.filter { $0.song.isCompanionPreview }
            .compactMap { companion.addItem(for: $0.result) }
            .filter { companion.addState(of: $0) == .add }
        if !missing.isEmpty {
            Section {
                Button {
                    if let reason = companion.addUnavailableReason(t) {
                        return toasts.show(.text(reason), duration: .seconds(4))
                    }
                    Task {
                        do {
                            for item in missing { try await companion.addToLibrary(item) }
                        } catch {
                            toasts.show(companion: error, t)
                        }
                    }
                } label: {
                    Label(t("companion.add.add"), systemImage: "plus.circle")
                }
            }
        }
    }
}

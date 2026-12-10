import AonsokuKit

/// What a UIKit or AppKit controller needs from the app: the app model, its
/// stores and the router. Controllers take one in their initializer instead
/// of reading the SwiftUI environment.
@MainActor
struct AppContext {
    let app: AppModel
    let router: Router

    /// `t("key")` reads like the web `t("key")`.
    var t: Localizer { app.localizer }

    var services: AppServices { app.services }
    var repository: LibraryRepository { app.repository }
    var artwork: ArtworkProvider { app.artwork }
    var network: NetworkMonitor { app.network }
    var toasts: ToastCenter { app.toasts }
    var localizer: Localizer { app.localizer }
    var settings: SettingsStore { app.settings }
    var session: SessionStore { app.session }
    var sync: LibrarySyncStore { app.sync }
    var home: HomeStore { app.home }
    var pinned: PinnedHomeStore { app.pinned }
    var trackCovers: AlbumTrackCoverStore { app.trackCovers }
    var shuffleExclusions: ShuffleExclusionStore { app.shuffleExclusions }
    var favorites: FavoritesStore { app.favorites }
    var playlists: PlaylistsStore { app.playlists }
    var radios: RadioStore { app.radios }
    var history: ListeningHistoryStore { app.history }
    var player: PlayerStore { app.player }
    var lyrics: LyricsStore { app.lyrics }
    var downloads: DownloadsStore { app.downloads }
    var coordination: CoordinationStore { app.coordination }
    var desktopMigration: DesktopMigrationStore { app.desktopMigration }
    var companion: CompanionStore { app.companion }
    var companionStation: CompanionStationStore { app.companionStation }
}

extension Localizer {
    /// `t("key")` reads like the web `t("key")`.
    func callAsFunction(_ key: String, _ args: [String: String] = [:]) -> String {
        t(key, args)
    }

    func callAsFunction(_ key: String, count: Int, _ args: [String: String] = [:]) -> String {
        t(key, count: count, args)
    }
}

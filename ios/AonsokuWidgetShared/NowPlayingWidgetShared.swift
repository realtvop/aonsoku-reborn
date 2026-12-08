import AppIntents
import Foundation

/// What the iOS app and its widget extension share through the App Group:
/// the last song the app played, whether it is playing and the widget's
/// strings in the app's own language. Compiled into both targets.
nonisolated enum NowPlayingWidgetShared {
    static let appGroup = "group.github.realtvop.aonsoku"
    /// Interactive widget (iOS 17+), configured by an App Intent.
    static let kind = "NowPlayingWidget"
    /// Information-only widget for iOS 16.
    static let legacyKind = "NowPlayingWidgetLegacy"

    static var containerURL: URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroup
        )
    }

    static var snapshotURL: URL? {
        containerURL?.appendingPathComponent("now-playing-widget.json")
    }

    static var artworkURL: URL? {
        containerURL?.appendingPathComponent("now-playing-artwork.jpg")
    }
}

/// The song the widget shows. The app writes it on every song or
/// play/pause change; the widget only reads it.
nonisolated struct NowPlayingWidgetSnapshot: Codable, Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var isPlaying: Bool
    /// Identifies the artwork file the app last wrote, so an unchanged
    /// cover is not written again.
    var artworkKey: String?
    var hasArtwork: Bool
    /// The full-screen player's background for this song: the dark theme's
    /// background mixed with the cover's color at the user's intensity.
    /// nil before the cover's colors are known.
    var background: NowPlayingWidgetColor?
    var updatedAt: Date
    var strings: NowPlayingWidgetStrings

    static let empty = NowPlayingWidgetSnapshot(
        title: nil,
        artist: nil,
        album: nil,
        isPlaying: false,
        artworkKey: nil,
        hasArtwork: false,
        background: nil,
        updatedAt: .distantPast,
        strings: .english
    )

    var hasSong: Bool { !(title ?? "").isEmpty }

    static func load() -> NowPlayingWidgetSnapshot? {
        guard let url = NowPlayingWidgetShared.snapshotURL,
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(NowPlayingWidgetSnapshot.self, from: data)
    }

    func save() {
        guard let url = NowPlayingWidgetShared.snapshotURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// An sRGB color, 0...1 per component.
nonisolated struct NowPlayingWidgetColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
}

/// Widget text in the language the app uses. The extension cannot load the
/// app's translation files, so the app writes the strings it needs.
nonisolated struct NowPlayingWidgetStrings: Codable, Equatable, Sendable {
    var nowPlaying: String
    var recentlyPlayed: String
    var play: String
    var pause: String
    var emptyTitle: String
    var emptyMessage: String
    var widgetName: String
    var widgetDescription: String

    static let english = NowPlayingWidgetStrings(
        nowPlaying: "Now Playing",
        recentlyPlayed: "Recently Played",
        play: "Play",
        pause: "Pause",
        emptyTitle: "Aonsoku",
        emptyMessage: "Open Aonsoku to start playing",
        widgetName: "Now Playing",
        widgetDescription: "Shows the song you played last and plays or pauses it."
    )
}

/// Plays or pauses Aonsoku from the widget. As an audio playback intent it
/// runs in the app's process, which the system starts in the background if
/// needed, so the app never comes to the front.
/// `NowPlayingWidgetControl` is defined once per target: the app's version
/// drives the player, the extension's is never called.
@available(iOS 17.0, *)
nonisolated struct ToggleNowPlayingIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult {
        await NowPlayingWidgetControl.togglePlayback()
        return .result()
    }
}

/// The widget's configuration intent. It has no options; the app donates it
/// whenever it starts playing so the Smart Stack learns when to show the
/// widget.
@available(iOS 17.0, *)
nonisolated struct NowPlayingWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Now Playing"
    static let isDiscoverable = false

    init() {}
}

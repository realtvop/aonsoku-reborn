import AonsokuKit

/// What the player says it plays: the song, the station, or that nothing
/// plays. Shared by the collapsed and the full player and the Dock menu.
@MainActor
enum PlayerTitles {
    static func title(_ player: PlayerStore, _ t: Localizer) -> String {
        if let song = player.currentSong {
            return song.title
        }
        if player.isRadio, let station = player.radio?.current {
            return station.name
        }
        return t("player.noSongPlaying")
    }

    /// The song's artist, or Radio for a station.
    static func subtitle(_ player: PlayerStore, _ t: Localizer) -> String? {
        if let song = player.currentSong {
            return subtitle(of: song)
        }
        if player.isRadio {
            return t("radios.label")
        }
        return nil
    }

    /// The artist, then on a Mac the album, as Apple Music shows them.
    nonisolated static func subtitle(of song: Song) -> String {
        #if os(macOS)
        if !song.album.isEmpty {
            return "\(song.artistLine) — \(song.album)"
        }
        #endif
        return song.artistLine
    }

    /// The collapsed player's second line: the controlled device while one
    /// is, else the subtitle.
    static func barSubtitle(_ player: PlayerStore, _ t: Localizer) -> PlayerBarSubtitle? {
        if case let .remote(_, deviceName) = player.target {
            return .device(deviceName)
        }
        return subtitle(player, t).map(PlayerBarSubtitle.text)
    }

    /// Where the lyrics shown for `song` come from, or nil while none are
    /// loaded: the store keeps another song's lyrics until the player opens.
    static func lyricsSource(of song: Song, _ lyrics: LyricsStore, _ t: Localizer) -> String? {
        guard lyrics.songId == song.id, let source = lyrics.state.lyrics?.source else { return nil }
        return t("settings.audio.lyrics.source.\(source.rawValue)")
    }

    /// The label of a song's More button.
    static func optionsLabel(_ player: PlayerStore, _ t: Localizer) -> String {
        t("playlist.buttons.options", ["name": title(player, t)])
    }
}

/// The collapsed player's second line.
nonisolated enum PlayerBarSubtitle: Hashable, Sendable {
    /// Another device plays; a speaker precedes its name.
    case device(String)
    case text(String)

    var text: String {
        switch self {
        case let .device(name): name
        case let .text(text): text
        }
    }
}

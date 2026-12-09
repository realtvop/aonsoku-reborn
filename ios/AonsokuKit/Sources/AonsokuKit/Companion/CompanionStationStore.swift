import AonsokuCoreGenerated
import Foundation
import Perception

/// A Companion station playing on this device: a provider station or
/// Discovery Station, as on the web (`src/companion/station-playback.ts`).
/// Its tracks are previews in the playing list; when three or fewer of them
/// are left after the current song, the next ones are fetched with what was
/// played and skipped since the last call, and appended. Playing anything
/// else ends it. It lives in memory only.
@MainActor
@Perceptible
public final class CompanionStationStore {
    public enum Spec: Equatable, Sendable {
        case station(CompanionStationRef)
        case discovery(CompanionStationSeeds)
    }

    public enum StartError: Error, Equatable {
        /// The server sent nothing that plays.
        case nothingToPlay
    }

    /// The station playing, by name.
    public private(set) var name: String?
    public private(set) var isStarting = false

    static let refillAt = 3
    private static let page: Int64 = 8
    /// Leaving a track before this much of it counts as a skip.
    private static let skipSeconds: TimeInterval = 30

    private struct Active {
        let spec: Spec
        let name: String
        var sessionId: String?
        var tracks: [String: CompanionStationRef] = [:]
        /// A station song has been current: the station really started.
        var started = false
        var fetching = false
        var exhausted = 0
        var history: [CompanionStationRef] = []
        var feedback: [CompanionStationFeedback] = []
    }

    @PerceptionIgnored private var active: Active?
    @PerceptionIgnored private var generation = 0
    /// The current song, and when it became current (system uptime).
    @PerceptionIgnored private var previous: (id: String?, since: TimeInterval, duration: TimeInterval) = (nil, 0, 0)
    @PerceptionIgnored private let companion: CompanionStore
    @PerceptionIgnored private let player: PlayerStore

    public init(companion: CompanionStore, player: PlayerStore) {
        self.companion = companion
        self.player = player
        player.onQueueChange = { [weak self] in self?.queueChanged() }
    }

    /// Fetches a station's first tracks and plays them as a new queue, with
    /// the usual replacement confirmation.
    public func start(_ spec: Spec, name: String, exclude: [CompanionSongRef] = []) async throws {
        isStarting = true
        defer { isStarting = false }
        let next = try await companion.stationNext(payload(for: spec, exclude: exclude))
        var station = Active(spec: spec, name: name, sessionId: next.sessionId)
        let songs = Self.songs(of: next.tracks, into: &station)
        guard !songs.isEmpty else { throw StartError.nothingToPlay }
        generation += 1
        active = station
        self.name = name
        player.playCompanionPreviews(songs, startingAt: 0, sourceName: name)
    }

    /// Discovery Station's seeds and the songs the listener has, from this
    /// device's library; set by `AppModel`.
    @PerceptionIgnored public var librarySeeds: (@MainActor () async -> (CompanionStationSeeds, [CompanionSongRef]))?

    /// Starts Discovery Station from the library's seeds.
    public func startDiscovery(name: String) async throws {
        guard let (seeds, exclude) = await librarySeeds?(),
              !seeds.artists.isEmpty || !seeds.tracks.isEmpty else {
            throw StartError.nothingToPlay
        }
        try await start(.discovery(seeds), name: name, exclude: exclude)
    }

    /// Seeds from favourite songs: their most frequent artists (twelve of
    /// the thirty most frequent, at random), four of them and the current
    /// song as track seeds, and all of them as what the listener has.
    public static func seeds(favorites: [Song], current: [Song]) -> (CompanionStationSeeds, [CompanionSongRef]) {
        var counts: [String: Int] = [:]
        for song in favorites where !song.artist.isEmpty { counts[song.artist, default: 0] += 1 }
        let artists = counts.sorted { $0.value > $1.value }.prefix(30).map(\.key).shuffled().prefix(12)
        let ref = { (song: Song) in CompanionSongRef(artist: song.artist.isEmpty ? nil : song.artist, title: song.title) }
        let tracks = (current + favorites.shuffled().prefix(4)).map(ref)
        return (
            CompanionStationSeeds(artists: artists.map { CompanionStationArtist(rpcName: $0) }, tracks: tracks),
            favorites.prefix(500).map(ref)
        )
    }

    public func stop() {
        generation += 1
        active = nil
        name = nil
    }

    private func payload(
        for spec: Spec,
        sessionId: String? = nil,
        history: [CompanionStationRef] = [],
        feedback: [CompanionStationFeedback] = [],
        exclude: [CompanionSongRef] = []
    ) -> CompanionStationNextPayload {
        let station: CompanionStationRef?
        let seeds: CompanionStationSeeds?
        switch spec {
        case let .station(ref): (station, seeds) = (ref, nil)
        case let .discovery(value): (station, seeds) = (nil, value)
        }
        return CompanionStationNextPayload(
            exclude: exclude, feedback: feedback, history: history, limit: Self.page,
            seeds: seeds, sessionId: sessionId, station: station
        )
    }

    private static func songs(of tracks: [CompanionDiscoveryResult], into station: inout Active) -> [Song] {
        tracks.compactMap { track in
            guard track.type == .track, track.supportsInstantPreview, let path = track.previewPath else { return nil }
            let song = CompanionPreviewSong.song(
                mediaPath: path, title: track.title, artist: track.artist, album: track.album,
                duration: track.durationSec, artworkPath: track.artworkUrl
            )
            guard station.tracks[song.id] == nil else { return nil }
            station.tracks[song.id] = CompanionStationRef(externalId: track.externalId, provider: track.provider)
            return song
        }
    }

    private func queueChanged() {
        guard let outlook = player.localQueueOutlook else { return }
        let current = outlook.currentSongId
        let now = ProcessInfo.processInfo.systemUptime
        let left = previous
        if left.id != current {
            previous = (current, now, TimeInterval(player.localSong?.duration ?? 0))
        }
        guard var station = active else { return }

        // How long the song that ended was current: a short one was skipped.
        if let id = left.id, id != current, let track = station.tracks[id] {
            station.history.append(track)
            let threshold = left.duration > 0 ? min(Self.skipSeconds, left.duration / 2) : Self.skipSeconds
            if now - left.since < threshold {
                station.feedback.append(.init(externalId: track.externalId, provider: track.provider, signal: .skip))
            }
        }
        guard let current else {
            active = station
            return
        }
        guard station.tracks[current] != nil else {
            // Something else plays: the station has ended. Until one of its
            // songs played (a replacement still being confirmed), it waits.
            if station.started { stop() } else { active = station }
            return
        }
        station.started = true
        let remaining = outlook.upcomingIds.filter { station.tracks[$0] != nil }.count
        let needsMore = remaining <= Self.refillAt && !station.fetching && station.exhausted < 2
        if needsMore { station.fetching = true }
        active = station
        if needsMore { Task { await refill() } }
    }

    private func refill() async {
        guard var station = active else { return }
        let generation = generation
        let history = station.history
        let feedback = station.feedback
        station.history = []
        station.feedback = []
        active = station
        do {
            let next = try await companion.stationNext(
                payload(for: station.spec, sessionId: station.sessionId, history: history, feedback: feedback)
            )
            guard generation == self.generation, var current = active else { return }
            current.sessionId = next.sessionId
            let songs = Self.songs(of: next.tracks, into: &current)
            current.exhausted = songs.isEmpty ? current.exhausted + 1 : 0
            current.fetching = false
            active = current
            player.appendCompanionPreviews(songs)
        } catch {
            // Sent again with the next refill.
            guard generation == self.generation, var current = active else { return }
            current.history = history + current.history
            current.feedback = feedback + current.feedback
            current.fetching = false
            active = current
        }
    }
}

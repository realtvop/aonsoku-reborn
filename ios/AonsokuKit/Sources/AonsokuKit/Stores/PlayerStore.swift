import AonsokuCoreGenerated
import Foundation
import Perception

/// Playback position sampled at a moment, so views can interpolate it with
/// `TimelineView` instead of observing every progress event.
public struct PlaybackClock: Hashable, Sendable {
    /// Seconds into the song when sampled.
    public var position: TimeInterval
    /// Seconds; 0 when unknown (live radio).
    public var duration: TimeInterval
    /// 1 while playing, 0 while paused or buffering.
    public var rate: Double
    /// `ProcessInfo.systemUptime` of the sample.
    public var sampledAt: TimeInterval

    public init(
        position: TimeInterval,
        duration: TimeInterval,
        rate: Double,
        sampledAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.position = position
        self.duration = duration
        self.rate = rate
        self.sampledAt = sampledAt
    }

    public static let zero = PlaybackClock(position: 0, duration: 0, rate: 0, sampledAt: 0)

    /// The position at `uptime`, clamped to the duration when known.
    public func position(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime)
        -> TimeInterval
    {
        let elapsed = max(0, uptime - sampledAt) * rate
        let value = max(0, position + elapsed)
        return duration > 0 ? min(value, duration) : value
    }

    /// 0...1 at `uptime`; 0 when the duration is unknown.
    public func progress(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        guard duration > 0 else { return 0 }
        return position(at: uptime) / duration
    }
}

struct PlaybackDisplaySnapshot: Codable, Equatable {
    let accountKey: String
    let song: QueueSong
    let position: Double
    let duration: Double
    let contextSongs: [QueueSong]
    let contextIndex: Int
    let source: AudioQueueSource?
    let sourceName: String?
    let userQueue: [QueueSong]
    let inUserQueue: Bool
    let shuffle: Bool
    let repeatMode: AudioRepeatMode

    var queue: AudioQueueSnapshot {
        AudioQueueSnapshot(
            contextSongs: contextSongs, currentIndex: contextIndex, sourceId: source, sourceName: sourceName,
            userQueue: userQueue, originalContextSongs: [], originalUserSongs: [], shuffleHistory: [],
            shuffleStartHistory: [], playedUserQueueHistory: [], isInUserQueue: inUserQueue,
            isShuffleActive: shuffle, loopState: repeatMode, isPlaying: false, currentTime: position,
            duration: duration, currentSongId: song.id, isRestored: true
        )
    }
}

/// What a controlled device is playing, as projected from its coordination
/// snapshots.
public struct RemoteNowPlaying: Hashable, Sendable {
    public var deviceId: String
    public var deviceName: String
    public var song: Song?
    public var queue: PlayerQueue
    public var isPlaying: Bool
    public var clock: PlaybackClock
    public var isShuffleActive: Bool
    public var repeatMode: AudioRepeatMode
    /// 0...1, when the device reports it.
    public var volume: Double?

    public init(
        deviceId: String,
        deviceName: String,
        song: Song? = nil,
        queue: PlayerQueue = .empty,
        isPlaying: Bool = false,
        clock: PlaybackClock = .zero,
        isShuffleActive: Bool = false,
        repeatMode: AudioRepeatMode = .off,
        volume: Double? = nil
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.song = song
        self.queue = queue
        self.isPlaying = isPlaying
        self.clock = clock
        self.isShuffleActive = isShuffleActive
        self.repeatMode = repeatMode
        self.volume = volume
    }
}

/// Remote playback the player controls instead of local audio.
/// `CoordinationStore` implements it.
@MainActor
public protocol RemotePlaybackSource: AnyObject {
    /// The controlled device's playback; nil while playing locally.
    var remoteNowPlaying: RemoteNowPlaying? { get }
    /// Sends a command to the controlled device and waits for its
    /// acknowledgement.
    func send(_ command: CoordinationRemoteCommand) async throws
}

/// The player for the UI: local playback through `AudioService`, or the
/// controlled device while `remote` reports one. Every property reflects the
/// current target, so views do not branch on local versus remote.
///
/// Mirrors the web player store (`src/store/player/`): context and user
/// queues, shuffle and repeat, queue replacement confirmation, radio, sleep
/// timer, ReplayGain and the system volume.
@MainActor
@Perceptible
public final class PlayerStore {
    // MARK: Local state

    /// The local song; read `currentSong` for the remote-aware value.
    public private(set) var localSong: Song?
    /// The local radio station, when radio is playing.
    public private(set) var radio: RadioPlayback?
    /// Playback intent, including automatic loading and buffering.
    public private(set) var localIsPlaying = false
    public private(set) var isBuffering = false
    public private(set) var localClock = PlaybackClock.zero
    public private(set) var localQueue = PlayerQueue.empty
    public private(set) var localShuffle = false
    public private(set) var localRepeatMode = AudioRepeatMode.off
    /// System output volume, 0...1.
    public private(set) var localVolume: Double = 1
    public private(set) var sleepTimer = SleepTimerState.off
    /// The last playback error, cleared when playback resumes.
    public private(set) var errorMessage: String?
    /// A play request waiting for the user to confirm replacing the songs
    /// they queued. The UI shows a dialog and calls `resolveReplacement`.
    public private(set) var pendingReplacement: QueueReplacementRequest?
    /// Counts selections that started playing here or on the controlled
    /// device (a song, album, playlist, artist or station), so the UI can
    /// open Now Playing when `PlaybackSettings.autoOpenNowPlaying` is on.
    /// Queue navigation and resuming do not count.
    public private(set) var playbackStarts = 0

    @PerceptionIgnored public weak var remote: (any RemotePlaybackSource)?
    /// Toggles the current song's favorite (lock screen Like and the player
    /// heart). Set by the app model.
    @PerceptionIgnored public weak var favorites: FavoritesStore?

    @PerceptionIgnored public let audio: AudioService
    @PerceptionIgnored public let repository: LibraryRepository
    @PerceptionIgnored public let settings: SettingsStore
    @PerceptionIgnored public let authentication: AuthenticationService
    @PerceptionIgnored private let playbackSnapshot: @Sendable () -> AudioPlaybackSnapshot
    @PerceptionIgnored private var localPlaybackState: AudioPlaybackSnapshot.State = .idle
    @PerceptionIgnored private var audioSubscription: UUID?
    @PerceptionIgnored private var songCache: [String: Song] = [:]
    @PerceptionIgnored private var lastProgressSample = 0.0
    @PerceptionIgnored private var lastSnapshot: AudioQueueSnapshot?
    @PerceptionIgnored private var refreshGeneration = 0
    @PerceptionIgnored private var selectionGeneration = 0
    /// Song ids whose repository lookup is running, so overlapping queue
    /// refreshes do not look up the same song twice.
    @PerceptionIgnored private var enrichingSongIds = Set<String>()
    /// Bumped only by `clearAll()`: a lookup that started under an earlier
    /// value belongs to the previous account and must not touch the cache.
    @PerceptionIgnored private var enrichmentGeneration = 0

    @PerceptionIgnored var corePlayback: (@Sendable () async throws -> PlaybackClient)?
    @PerceptionIgnored var coreQueue: (@Sendable () async throws -> QueueClient)?
    @PerceptionIgnored private var coreObservations: [Task<Void, Never>] = []
    @PerceptionIgnored private var coreCommand: Task<Void, Never>?
    @PerceptionIgnored private var coreCommands: [UUID: Task<Void, Never>] = [:]
    @PerceptionIgnored private var corePlaybackState: PlaybackState?
    @PerceptionIgnored private var coreQueueRevision = 0
    @PerceptionIgnored private var coreQueueState: QueueAddToUserQueueSuccessState?
    @PerceptionIgnored var displayPreferences: PreferencesService?
    @PerceptionIgnored private(set) var displayAccountKey: String?
    @PerceptionIgnored private var displaySnapshot: PlaybackDisplaySnapshot?
    static let displayCacheKey = "playback.display.v1"

    public init(
        audio: AudioService,
        repository: LibraryRepository,
        settings: SettingsStore,
        authentication: AuthenticationService
    ) {
        self.audio = audio
        self.repository = repository
        self.settings = settings
        self.authentication = authentication
        self.playbackSnapshot = { audio.playbackSnapshot() }
    }

    init(
        audio: AudioService,
        repository: LibraryRepository,
        settings: SettingsStore,
        authentication: AuthenticationService,
        playbackSnapshot: @escaping @Sendable () -> AudioPlaybackSnapshot
    ) {
        self.audio = audio
        self.repository = repository
        self.settings = settings
        self.authentication = authentication
        self.playbackSnapshot = playbackSnapshot
    }

    deinit {
        coreObservations.forEach { $0.cancel() }
        coreCommands.values.forEach { $0.cancel() }
        if let audioSubscription { audio.unsubscribe(audioSubscription) }
    }

    // MARK: Target-aware state

    public var remoteNowPlaying: RemoteNowPlaying? { remote?.remoteNowPlaying }

    public var target: PlaybackTarget {
        guard let remote = remoteNowPlaying else { return .local }
        return .remote(deviceId: remote.deviceId, deviceName: remote.deviceName)
    }

    public var currentSong: Song? { remoteNowPlaying.map(\.song) ?? localSong }
    public var isPlaying: Bool { remoteNowPlaying?.isPlaying ?? localIsPlaying }
    public var clock: PlaybackClock { remoteNowPlaying?.clock ?? localClock }

    /// Reads the audible position directly when placing a newly visible playback view.
    public func samplePlaybackPosition() -> TimeInterval {
        if let remote = remoteNowPlaying { return remote.clock.position() }
        if corePlayback == nil || radio != nil { updateLocalClock(force: true) }
        return localClock.position()
    }

    public var queue: PlayerQueue { remoteNowPlaying?.queue ?? localQueue }
    public var isShuffleActive: Bool { remoteNowPlaying?.isShuffleActive ?? localShuffle }
    public var repeatMode: AudioRepeatMode { remoteNowPlaying?.repeatMode ?? localRepeatMode }
    public var volume: Double { remoteNowPlaying.map { $0.volume ?? 1 } ?? localVolume }

    /// Something is loaded: a song, a radio station or remote playback.
    public var hasMedia: Bool {
        remoteNowPlaying != nil || localSong != nil || radio != nil
    }

    /// Radio has no queue, seeking, shuffle or repeat.
    public var isRadio: Bool { remoteNowPlaying == nil && radio != nil }

    // MARK: Lifecycle

    /// Subscribes to `AudioService` and adopts the restored queue. Call once
    /// after sign-in.
    public func start() {
        if audioSubscription == nil {
            audioSubscription = audio.subscribe { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.corePlayback == nil || self.radio != nil else { return }
                    self.handle(event)
                }
            }
        } else if corePlayback == nil {
            return
        }
        if let corePlayback, let coreQueue {
            startCoreObservation(playback: corePlayback, queue: coreQueue)
            return
        }

        localVolume = Double(audio.systemVolume)
        let remaining = audio.sleepTimerRemaining
        if remaining > 0 {
            sleepTimer = .countdown(endsAt: Date().addingTimeInterval(remaining))
        }
        refreshFromAudio(enrich: true)
    }

    /// Stops playback and clears the queue and its saved state (sign-out).
    public func clearAll() {
        refreshGeneration += 1
        selectionGeneration += 1
        enrichmentGeneration += 1
        enrichingSongIds.removeAll()
        if corePlayback != nil {
            clearDisplayCache()
            if !coreObservations.isEmpty {
                runCore { playback, _ in try await playback.clear() }
            }
            corePlaybackState = nil
            coreQueueState = nil
        }
        if corePlayback == nil || radio != nil {
            audio.stop()
            audio.cancelSleepTimer()
            audio.clear()
        }
        songCache = [:]
        lastSnapshot = nil
        localSong = nil
        radio = nil
        localPlaybackState = .idle
        localIsPlaying = false
        isBuffering = false
        localClock = .zero
        localQueue = .empty
        localShuffle = false
        localRepeatMode = .off
        localVolume = Double(audio.systemVolume)
        sleepTimer = .off
        errorMessage = nil
        pendingReplacement = nil
        lastProgressSample = 0
        if corePlayback == nil { audio.setLikeActive(false) }
    }

    // MARK: Starting playback

    /// Plays `songs` from `index`, replacing the context queue. When songs
    /// the user queued would be lost while playing, sets
    /// `pendingReplacement` instead, unless `confirmed` is true.
    public func play(
        _ songs: [Song],
        startingAt index: Int? = nil,
        shuffle: Bool = false,
        source: QueueSource? = nil,
        sourceName: String? = nil,
        confirmed: Bool = false
    ) {
        selectionGeneration += 1
        guard !songs.isEmpty else { return }
        let requestedIndex = index ?? (shuffle ? randomShuffleStartIndex(for: songs) : 0)
        let clampedIndex = min(max(requestedIndex, 0), songs.count - 1)

        if !shuffle,
            isSameContext(
                songs: songs,
                index: clampedIndex,
                source: source
            )
        {
            resume()
            return
        }

        if !confirmed, shouldConfirmReplacement {
            pendingReplacement = QueueReplacementRequest(
                content: .songs(
                    songs,
                    index: clampedIndex,
                    shuffle: shuffle,
                    source: source,
                    sourceName: sourceName
                ),
                targetDeviceId: target.remoteDeviceId
            )
            return
        }

        if target.isRemote {
            sendRemotePlayback(
                songs: songs,
                index: clampedIndex,
                shuffle: shuffle,
                source: source
            )
            playbackStarts += 1
            return
        }

        startLocalPlayback(
            songs: songs,
            index: clampedIndex,
            shuffle: shuffle,
            source: source,
            sourceName: sourceName
        )
    }

    /// Plays one song on its own (search results, song links).
    public func play(song: Song, sourceName: String? = nil, confirmed: Bool = false) {
        selectionGeneration += 1
        if !confirmed, isSameContext(songs: [song], index: 0, source: nil) {
            resume()
            return
        }
        if !confirmed, shouldConfirmReplacement {
            pendingReplacement = QueueReplacementRequest(
                content: .song(song, sourceName: sourceName),
                targetDeviceId: target.remoteDeviceId
            )
            return
        }
        play(
            [song],
            sourceName: sourceName,
            confirmed: true
        )
    }

    /// Loads the album and plays it.
    public func playAlbum(id: String, startingAt index: Int? = nil, shuffle: Bool = false) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        do {
            let detail = try await repository.album(id: id)
            guard generation == selectionGeneration else { return }
            play(
                detail.songs,
                startingAt: index,
                shuffle: shuffle,
                source: .album(id),
                sourceName: detail.album.name
            )
        } catch {
            guard generation == selectionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func playPlaylist(id: String, startingAt index: Int? = nil, shuffle: Bool = false) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        do {
            let detail = try await repository.playlist(id: id)
            guard generation == selectionGeneration else { return }
            play(
                detail.songs,
                startingAt: index,
                shuffle: shuffle,
                source: id == Playlist.favoritesID ? nil : .playlist(id),
                sourceName: detail.playlist.name
            )
        } catch {
            guard generation == selectionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Plays every song by the artist (web artist play button).
    public func playArtist(id: String, name: String, shuffle: Bool = false) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        do {
            let page = try await repository.songs(
                SongListQuery(
                    scope: .artist(id: id, name: name),
                    sort: .recentlyAdded,
                    ascending: false
                ),
                offset: 0,
                limit: 10_000
            )
            guard generation == selectionGeneration else { return }
            play(
                page.items,
                shuffle: shuffle,
                source: .artist(id),
                sourceName: name
            )
        } catch {
            guard generation == selectionGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Plays `stations[index]`. Next and previous move between stations.
    public func playRadio(_ stations: [RadioStation], index: Int) {
        selectionGeneration += 1
        loadRadio(stations, index: index, countStart: true)
    }

    private func loadRadio(
        _ stations: [RadioStation],
        index: Int,
        countStart: Bool,
        autoplay: Bool = true
    ) {
        guard !stations.isEmpty else { return }
        let wrappedIndex = ((index % stations.count) + stations.count) % stations.count
        let station = stations[wrappedIndex]
        let request = AudioLoadRequest(
            source: .radio(url: station.streamUrl, radioId: station.id),
            metadata: AudioMetadata(title: station.name),
            autoplay: autoplay,
            requestId: "radio:\(station.id)"
        )
        radio = RadioPlayback(stations: stations, index: wrappedIndex)
        localSong = nil
        localQueue = .empty
        localShuffle = false
        localRepeatMode = .off
        errorMessage = nil
        if countStart { playbackStarts += 1 }
        let generation = selectionGeneration
        if runCore({ playback, _ in try await playback.stop() }, after: { [weak self] in
            guard let self, generation == selectionGeneration, radio?.current?.id == station.id else { return }
            self.loadNativeRadio(request)
        }) { return }
        loadNativeRadio(request)
    }

    private func loadNativeRadio(_ request: AudioLoadRequest) {
        audio.load(request) { [weak self] result in
            guard case .failure(let error) = result else { return }
            Task { @MainActor [weak self] in
                self?.errorMessage = error.message
            }
        }
    }

    /// Answers `pendingReplacement`.
    public func resolveReplacement(_ choice: QueueReplacementChoice) {
        guard let request = pendingReplacement else { return }
        pendingReplacement = nil
        guard request.targetDeviceId == target.remoteDeviceId else { return }

        switch choice {
        case .cancel:
            return
        case .replace:
            if target.isRemote {
                let commands: [CoordinationRemoteCommand]
                switch request.content {
                case .song(let song, _):
                    commands = remotePlaybackCommands(
                        songs: [song],
                        index: 0,
                        shuffle: false,
                        source: nil
                    )
                case .songs(let songs, let index, let shuffle, let source, _):
                    commands = remotePlaybackCommands(
                        songs: songs,
                        index: index,
                        shuffle: shuffle,
                        source: source
                    )
                }
                sendRemoteSequence([.clearQueue] + commands)
                playbackStarts += 1
                return
            } else {
                if !runCore({ _, queue in
                    let state = try await queue.getState()
                    _ = try await queue.removeFromUserQueue(.init(indices: state.userQueue.indices.map(Int64.init)))
                }) {
                    audio.clearUserQueue()
                }
            }
            switch request.content {
            case .song(let song, let sourceName):
                play(song: song, sourceName: sourceName, confirmed: true)
            case .songs(let songs, let index, let shuffle, let source, let sourceName):
                play(
                    songs,
                    startingAt: index,
                    shuffle: shuffle,
                    source: source,
                    sourceName: sourceName,
                    confirmed: true
                )
            }
        case .playNext:
            let songs = request.playNextSongs()
            guard !songs.isEmpty else { return }
            enqueueAndAdvance(songs, autoplay: true)
        }
    }

    /// Play Next (`.next`) or Add to Queue (`.last`).
    public func enqueue(_ songs: [Song], position: QueueInsertPosition) {
        guard !songs.isEmpty else { return }
        if !hasMedia {
            play(songs, confirmed: true)
            return
        }
        if target.isRemote {
            let ids = songs.map(\.id)
            sendRemote(
                position == .next
                    ? .addToQueueNext(songIds: ids)
                    : .addToQueueLast(songIds: ids))
            return
        }
        let converted = queueSongs(from: songs)
        guard !converted.isEmpty else { return }
        if runCore({ _, queue in
            _ = try await queue.addToUserQueue(.init(position: position == .next ? .next : .last, songs: converted.map(\.coreSong)))
        }) { return }
        audio.addToUserQueue(songs: converted, position: position.rawValue)
    }

    var usesCoreForDebug: Bool {
        corePlayback != nil && coreQueue != nil && (radio == nil || remoteNowPlaying != nil)
    }

    func coreDebugSnapshot() -> AudioDebugSnapshot {
        let remote = remoteNowPlaying
        let playback = remote == nil ? corePlaybackState : nil
        let buffer = remote == nil ? audio.coreAudioPlayer?.debugBuffer() : nil
        let status = playback?.status.rawValue ?? (remote == nil
            ? (localSong == nil ? "idle" : "paused")
            : (isPlaying ? (clock.rate > 0 ? "playing" : "buffering") : "paused"))
        let queue = queue
        let current = queue.current
        let context = queue.history + (current.flatMap { $0.tier == .context ? [$0] : nil } ?? []) + queue.upNext
        let userQueue = (current.flatMap { $0.tier == .user ? [$0] : nil } ?? []) + queue.userQueue
        func item(_ entry: QueueEntry) -> QueueItemInfo {
            .init(id: entry.song.id, title: entry.song.title, artist: entry.song.artist,
                  duration: Double(entry.song.duration), isCurrent: entry == current)
        }
        let sourceKind: String? = switch playback?.sourceMode {
        case .localFile: "native-file"
        case .remoteStream: "stream"
        default: nil
        }
        return AudioDebugSnapshot(
            title: currentSong?.title, artist: currentSong?.artist, album: currentSong?.album,
            isPlaying: isPlaying, status: status, currentTime: clock.position(), duration: clock.duration,
            bufferedTime: buffer?.end ?? playback?.bufferedSec ?? 0,
            sourceKind: buffer?.sourceKind ?? sourceKind,
            bufferEmpty: buffer?.isEmpty ?? true, likelyToKeepUp: buffer?.likelyToKeepUp ?? false,
            recoveryState: buffer?.recovering == true ? "retrying stream" : "idle",
            repeatMode: repeatMode.rawValue, shuffleEnabled: isShuffleActive,
            queueIndex: current?.tier == .context ? current?.index ?? 0 : queue.history.last?.index ?? 0,
            queueItemCount: context.count, queue: context.map(item), userQueue: userQueue.map(item)
        )
    }

    // MARK: Transport

    public func togglePlayPause() {
        if target.isRemote {
            sendRemote(.togglePlayPause)
        } else if radio == nil, runCore({ playback, _ in try await playback.togglePlayPause() }) {
            return
        } else if localIsPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func resume() {
        if target.isRemote { sendRemote(.play) }
        else if radio != nil || !runCore({ playback, _ in try await playback.play(.init(songId: nil)) }) { audio.play() }
    }

    public func pause() {
        if target.isRemote { sendRemote(.pause) }
        else if radio != nil || !runCore({ playback, _ in try await playback.pause() }) { audio.pause() }
    }

    public func next() {
        selectionGeneration += 1
        if target.isRemote {
            sendRemote(.next)
        } else if let radio {
            loadRadio(radio.stations, index: radio.index + 1, countStart: false)
        } else {
            if !runCore({ playback, _ in try await playback.next() }) { audio.skipToNext() }
        }
    }
    /// Restarts the song after three seconds, otherwise goes back.
    public func previous() {
        selectionGeneration += 1
        if target.isRemote {
            sendRemote(.previous)
        } else if let radio {
            loadRadio(radio.stations, index: radio.index - 1, countStart: false)
        } else {
            if !runCore({ playback, _ in try await playback.previous() }) { audio.skipToPrevious() }
        }
    }

    public func seek(to seconds: TimeInterval) {
        let value = max(0, seconds)
        if target.isRemote {
            sendRemote(.seek(seconds: value))
        } else if !isRadio {
            if !runCore({ playback, _ in try await playback.seek(.init(positionSec: value)) }) { audio.seek(to: value) }
        }
    }

    public func toggleShuffle() {
        if target.isRemote {
            sendRemote(.setShuffle(!isShuffleActive))
        } else if !isRadio {
            setLocalShuffle(!localShuffle)
        }
    }
    /// Off, all, one, off.
    public func cycleRepeat() {
        setRepeatMode(repeatMode.next)
    }

    /// Sets one repeat mode, as a menu of the three modes does; setting the
    /// mode already in effect does nothing.
    public func setRepeatMode(_ mode: AudioRepeatMode) {
        guard mode != repeatMode else { return }
        if target.isRemote {
            sendRemote(.setRepeat(CoordinationRepeatMode(rawValue: mode.rawValue) ?? .off))
        } else if !isRadio {
            if !runCore({ _, queue in _ = try await queue.setLoopState(.init(loopState: .init(rawValue: mode.rawValue) ?? .off)) }) { audio.setRepeatMode(mode) }
        }
    }
    /// The system volume on iOS, the app's own volume on macOS (both 0...1),
    /// or the controlled device's volume.
    public func setVolume(_ volume: Double) {
        let clamped = max(0, min(1, volume))
        if target.isRemote {
            sendRemote(.setVolume(clamped))
        } else {
            if radio == nil, !PlatformAudio.controlsSystemVolume,
               runCore({ playback, _ in try await playback.setVolume(.init(volume: clamped)) }) { return }
            audio.setSystemVolume(clamped) { [weak self] result in
                guard case .failure(let error) = result else { return }
                Task { @MainActor [weak self] in
                    self?.errorMessage = error.message
                }
            }
        }
    }

    // MARK: Queue

    /// Jumps to a queue row.
    public func play(entry: QueueEntry) {
        selectionGeneration += 1
        if target.isRemote {
            let contextCurrent = queue.current.flatMap {
                $0.tier == .context ? $0 : nil
            }
            let entries = entry.tier == .context
                ? queue.history + Array(contextCurrent.map { [$0] } ?? []) + queue.upNext
                : queue.userQueue
            let ids = entries.map(\.song.id)
            guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
            sendRemote(.playAtIndex(songIds: ids, index: index))
            return
        }
        if runCore({ playback, _ in
            try await playback.playAtIndex(.init(index: Int64(entry.index), tier: entry.tier == .context ? .context : .user))
        }) { return }
        switch entry.tier {
        case .context:
            audio.playAtIndex(entry.index)
        case .user:
            guard let snapshot = lastSnapshot else { return }
            if snapshot.isInUserQueue {
                let between = Array(1..<max(1, entry.index))
                if !between.isEmpty { audio.removeFromUserQueue(indices: between) }
            } else if entry.index > 0 {
                audio.removeFromUserQueue(indices: Array(0..<entry.index))
            }
            audio.skipToNext()
        }
    }

    /// Selects a history song without changing the current playback intent.
    public func playFromHistory(_ song: Song) {
        selectionGeneration += 1
        enqueueAndAdvance([song])
    }

    public func remove(entries: [QueueEntry]) {
        guard !entries.isEmpty else { return }
        if target.isRemote {
            sendRemote(.removeFromQueue(songIds: entries.map(\.song.id)))
            return
        }
        if runCore({ _, queue in
            try await Self.removeCoreEntries(entries, queue: queue)
        }) { return }
        guard let snapshot = lastSnapshot else { return }
        let userIndices = entries.filter { $0.tier == .user }.map(\.index)
        if !userIndices.isEmpty { audio.removeFromUserQueue(indices: userIndices) }

        let contextIndices = Set(entries.filter { $0.tier == .context }.map(\.index))
        guard !contextIndices.isEmpty else { return }
        let retainedEntries = snapshot.contextSongs.enumerated().filter {
            !contextIndices.contains($0.offset) || $0.offset == snapshot.currentIndex
        }
        let retained = retainedEntries.map(\.element)
        guard !retained.isEmpty else { return }
        let currentIndex = retainedEntries.firstIndex {
            $0.offset == snapshot.currentIndex
        } ?? 0
        audio.updateContextQueue(songs: retained, currentIndex: currentIndex)
    }

    /// Reorders rows within one tier, using `List.onMove` offsets relative
    /// to that tier's rows as shown.
    public func move(in tier: QueueTier, from source: IndexSet, to destination: Int) {
        guard !source.isEmpty else { return }
        if target.isRemote {
            guard source.count == 1, let from = source.first else { return }
            let entries = tier == .context ? queue.upNext : queue.userQueue
            guard entries.indices.contains(from) else { return }
            let adjusted = destination > from ? destination - 1 : destination
            guard entries.indices.contains(max(0, min(adjusted, entries.count - 1))) else { return }
            let to = max(0, min(adjusted, entries.count - 1))
            sendRemote(
                .reorderQueue(
                    from: flattenedRemoteQueueIndex(for: entries[from]),
                    to: flattenedRemoteQueueIndex(for: entries[to])
                ))
            return
        }
        if coreQueue != nil {
            moveCoreEntries(in: tier, from: source, to: destination)
            return
        }
        guard let snapshot = lastSnapshot else { return }
        switch tier {
        case .context:
            var upcoming = Array(snapshot.contextSongs.dropFirst(snapshot.currentIndex + 1))
            reorder(&upcoming, from: source, to: destination)
            let retained = Array(snapshot.contextSongs.prefix(snapshot.currentIndex + 1))
            audio.updateContextQueue(
                songs: retained + upcoming,
                currentIndex: snapshot.currentIndex
            )
        case .user:
            let hiddenCurrent = snapshot.isInUserQueue ? 1 : 0
            var visible = Array(snapshot.userQueue.dropFirst(hiddenCurrent))
            reorder(&visible, from: source, to: destination)
            if snapshot.isInUserQueue {
                let indices = Array(1..<snapshot.userQueue.count)
                if !indices.isEmpty { audio.removeFromUserQueue(indices: indices) }
                if !visible.isEmpty { audio.addToUserQueue(songs: visible, position: "last") }
            } else {
                audio.clearUserQueue()
                if !visible.isEmpty { audio.addToUserQueue(songs: visible, position: "last") }
            }
        }
    }

    private func flattenedRemoteQueueIndex(for entry: QueueEntry) -> Int {
        let contextPlayedCount = queue.history.count
            + (queue.current?.tier == .context ? 1 : 0)
        let fullUserCount = queue.userQueue.count
            + (queue.current?.tier == .user ? 1 : 0)
        switch entry.tier {
        case .user:
            return contextPlayedCount + entry.index
        case .context:
            return entry.index + fullUserCount
        }
    }

    /// Clears the songs the user queued and the rest of the context queue,
    /// keeping the current song.
    public func clearQueue() {
        if target.isRemote {
            sendRemote(.clearQueue)
            return
        }
        if runCore({ playback, queue in try await Self.clearCoreUpcoming(playback, queue) }) { return }
        guard let snapshot = lastSnapshot, let currentId = snapshot.currentSongId else {
            audio.clearUserQueue()
            return
        }
        if snapshot.isInUserQueue, let current = snapshot.userQueue.first {
            audio.clearUserQueue()
            audio.setContextQueue(
                songs: [current],
                currentIndex: 0,
                autoplay: snapshot.isPlaying,
                startTime: snapshot.currentTime,
                repeatMode: snapshot.loopState
            )
        } else {
            audio.clearUserQueue()
            let kept = Array(snapshot.contextSongs.prefix(snapshot.currentIndex + 1))
            let index = kept.firstIndex { $0.id == currentId } ?? max(0, kept.count - 1)
            if !kept.isEmpty { audio.updateContextQueue(songs: kept, currentIndex: index) }
        }
    }

    // MARK: Sleep timer

    public func setSleepTimer(minutes: Int) {
        let seconds = Double(max(0, min(minutes, Int(Int32.max)))) * 60
        guard seconds > 0 else {
            cancelSleepTimer()
            return
        }
        if radio == nil, runCore({ playback, _ in
            try await playback.setSleepTimer(.init(timer: .duration(durationMs: Int64(seconds * 1000))))
        }) { return }
        sleepTimer = .countdown(endsAt: Date().addingTimeInterval(seconds))
        audio.setSleepTimer(seconds: seconds, mode: "duration")
    }

    public func setSleepTimerEndOfTrack() {
        if radio == nil, runCore({ playback, _ in try await playback.setSleepTimer(.init(timer: .endOfTrack)) }) { return }
        sleepTimer = .endOfTrack
        audio.setSleepTimer(seconds: 0, mode: "endOfTrack")
    }

    public func cancelSleepTimer() {
        if radio == nil, runCore({ playback, _ in try await playback.clearSleepTimer() }) { return }
        sleepTimer = .off
        audio.cancelSleepTimer()
    }

    // MARK: Favorites

    public func toggleFavoriteCurrent() async {
        guard let song = currentSong, let favorites else { return }
        await favorites.toggle(.song, id: song.id)
        audio.setLikeActive(favorites.isFavorite(.song, id: song.id))
    }

    // MARK: Audio adaptation

    private var shouldConfirmReplacement: Bool {
        isPlaying && !queue.userQueue.isEmpty
    }

    private func handle(_ event: AudioServiceEvent) {
        switch event {
        case .playbackStateChanged(let state, _):
            localPlaybackState = state
            localIsPlaying = state == .playing || state == .loading
            isBuffering = state == .loading
            updateLocalClock(force: true)
            // Initial queue loads have no separate queue-content event.
            // Adopt both automatic and paused loads so the displayed song
            // follows the authoritative queue before any later queue edit.
            if (state == .loading || state == .paused), radio == nil {
                refreshFromAudio(enrich: true)
            }
            if state == .playing { errorMessage = nil }
        case .progress:
            updateLocalClock()
        case .playbackClockChanged, .durationChanged, .routeChanged:
            updateLocalClock(force: true)
        case .bufferingChanged(let buffering, _):
            isBuffering = buffering
            updateLocalClock(force: true)
        case .ended:
            localPlaybackState = .ended
            localIsPlaying = false
            isBuffering = false
            localClock = PlaybackClock(
                position: localClock.position(),
                duration: localClock.duration,
                rate: 0
            )
        case .error(_, let message, _):
            errorMessage = message
            isBuffering = false
        case .queueStateChanged, .queueContentsChanged:
            refreshFromAudio(enrich: true)
        case .systemVolumeChanged(let value):
            localVolume = Double(value)
        case .sleepTimerFired:
            sleepTimer = .off
        case .remoteCommand(let command, _):
            if command.lowercased().contains("like") {
                Task { @MainActor [weak self] in await self?.toggleFavoriteCurrent() }
            }
        case .interruptionChanged, .downloadProgress,
            .downloadCompleted, .downloadFailed, .streamCacheCompleted,
            .bufferComplete, .recoveryAttempt:
            break
        }
    }

    private func updateLocalClock(force: Bool = false) {
        guard let clock = audio.presentationClock() else { return }
        let now = clock.sampledAt
        guard force || localClock.rate != clock.rate || localClock.duration != clock.duration
            || now - lastProgressSample >= 2
            || abs(localClock.position(at: now) - clock.position(at: now)) >= 0.25 else { return }
        lastProgressSample = now
        localClock = clock
    }

    private func refreshFromAudio(enrich: Bool) {
        refreshGeneration += 1
        let generation = refreshGeneration
        Task { @MainActor [weak self] in
            guard let self, generation == self.refreshGeneration else { return }
            // The native snapshot already reads on the main thread. Adopt it
            // in the same actor turn so newer events cannot be overwritten
            // while a detached reader waits to return to the main actor.
            let playback = self.playbackSnapshot()
            self.adopt(playback, enrich: enrich)
        }
    }

    private func adopt(_ playback: AudioPlaybackSnapshot, enrich: Bool) {
        localPlaybackState = playback.state
        localIsPlaying = playback.state == .playing || playback.state == .loading
        isBuffering = playback.state == .loading
        localClock = audio.presentationClock() ?? PlaybackClock(
            position: playback.currentTime,
            duration: playback.duration,
            rate: localPlaybackState == .playing && !isBuffering ? 1 : 0
        )
        guard let snapshot = playback.queue else {
            lastSnapshot = nil
            if radio == nil {
                localSong = nil
                localQueue = .empty
                localShuffle = false
                localRepeatMode = .off
            }
            return
        }

        lastSnapshot = snapshot
        radio = nil
        localShuffle = snapshot.isShuffleActive
        localRepeatMode = snapshot.loopState
        localQueue = Self.playerQueue(from: snapshot, songs: songCache)
        localSong = currentQueueSong(in: snapshot).map(song(from:))
        if let localSong, let favorites {
            audio.setLikeActive(favorites.isFavorite(.song, id: localSong.id))
        } else {
            audio.setLikeActive(false)
        }
        if enrich {
            enrichSongs(in: snapshot)
        }
    }

    /// Looks up the queue's songs that are neither cached nor already being
    /// looked up. Results from before the last `clearAll()` are dropped.
    private func enrichSongs(in snapshot: AudioQueueSnapshot) {
        let all = snapshot.contextSongs + snapshot.userQueue + snapshot.playedUserQueueHistory
        var seen = Set<String>()
        let ids = all.map(\.id).filter {
            songCache[$0] == nil
                && !enrichingSongIds.contains($0)
                && seen.insert($0).inserted
        }
        guard !ids.isEmpty else { return }
        enrichingSongIds.formUnion(ids)
        let generation = enrichmentGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let songs: [Song]
            do {
                songs = try await repository.songs(ids: ids)
            } catch {
                // The queue's compact song values remain usable offline.
                if generation == enrichmentGeneration {
                    enrichingSongIds.subtract(ids)
                }
                return
            }
            guard generation == enrichmentGeneration else { return }
            enrichingSongIds.subtract(ids)
            for song in songs { songCache[song.id] = song }
            guard let current = lastSnapshot else { return }
            localQueue = Self.playerQueue(from: current, songs: songCache)
            if corePlayback != nil {
                localSong = corePlaybackState?.currentSong.map { song(from: QueueSong(core: $0)) }
            } else {
                localSong = currentQueueSong(in: current).map(song(from:))
            }
        }
    }

    static func playerQueue(
        from snapshot: AudioQueueSnapshot,
        songs: [String: Song] = [:]
    ) -> PlayerQueue {
        func value(_ item: QueueSong) -> Song {
            songs[item.id]
                ?? Song(
                    id: item.id,
                    title: item.title,
                    album: item.album,
                    albumId: item.albumId,
                    artist: item.artist,
                    artistId: item.artistId,
                    coverArt: item.coverArtId,
                    duration: Int(item.duration.rounded()),
                    replayGain: item.replayGain.map {
                        ReplayGainInfo(
                            trackGain: $0.trackGain,
                            trackPeak: $0.trackPeak,
                            albumGain: $0.albumGain,
                            albumPeak: $0.albumPeak
                        )
                    }
                )
        }

        let contextIndex = min(
            max(snapshot.currentIndex, 0), max(0, snapshot.contextSongs.count - 1))
        let historyEnd = min(
            snapshot.contextSongs.count,
            contextIndex + (snapshot.isInUserQueue ? 1 : 0)
        )
        let history = snapshot.contextSongs.prefix(historyEnd).enumerated().map {
            QueueEntry(song: value($0.element), tier: .context, index: $0.offset)
        }
        let current: QueueEntry? =
            if snapshot.isInUserQueue,
                let song = snapshot.userQueue.first
            {
                QueueEntry(song: value(song), tier: .user, index: 0)
            } else if snapshot.contextSongs.indices.contains(contextIndex) {
                QueueEntry(
                    song: value(snapshot.contextSongs[contextIndex]),
                    tier: .context,
                    index: contextIndex
                )
            } else {
                nil
            }
        let hiddenUserCount = snapshot.isInUserQueue ? 1 : 0
        let userQueue = snapshot.userQueue.dropFirst(hiddenUserCount).enumerated().map {
            QueueEntry(
                song: value($0.element),
                tier: .user,
                index: $0.offset + hiddenUserCount
            )
        }
        let upNext = snapshot.contextSongs.dropFirst(contextIndex + 1).enumerated().map {
            QueueEntry(
                song: value($0.element),
                tier: .context,
                index: $0.offset + contextIndex + 1
            )
        }
        let source = snapshot.sourceId.flatMap {
            QueueSource(encoded: "\($0.type):\($0.id)")
        }
        return PlayerQueue(
            history: history,
            current: current,
            userQueue: userQueue,
            upNext: upNext,
            source: source,
            sourceName: snapshot.sourceName
        )
    }

    private func currentQueueSong(in snapshot: AudioQueueSnapshot) -> QueueSong? {
        if snapshot.isInUserQueue { return snapshot.userQueue.first }
        guard snapshot.contextSongs.indices.contains(snapshot.currentIndex) else { return nil }
        return snapshot.contextSongs[snapshot.currentIndex]
    }

    private func song(from item: QueueSong) -> Song {
        songCache[item.id] ?? Self.playerQueueSong(item)
    }

    private static func playerQueueSong(_ item: QueueSong) -> Song {
        Song(
            id: item.id,
            title: item.title,
            album: item.album,
            albumId: item.albumId,
            artist: item.artist,
            artistId: item.artistId,
            coverArt: item.coverArtId,
            duration: Int(item.duration.rounded()),
            replayGain: item.replayGain.map {
                ReplayGainInfo(
                    trackGain: $0.trackGain,
                    trackPeak: $0.trackPeak,
                    albumGain: $0.albumGain,
                    albumPeak: $0.albumPeak
                )
            }
        )
    }

    private func queueSongs(from songs: [Song]) -> [QueueSong] {
        songs.compactMap(queueSong(from:))
    }

    private func queueSong(from song: Song) -> QueueSong? {
        guard !song.id.isEmpty else { return nil }
        songCache[song.id] = song
        return QueueSong(
            song: song, useAlbumCover: settings.settings.playback.useAlbumCoverForSongs
        )
    }

    private func startLocalPlayback(
        songs: [Song],
        index: Int,
        shuffle: Bool,
        source: QueueSource?,
        sourceName: String?
    ) {
        let converted = songs.enumerated().compactMap { offset, song in
            queueSong(from: song).map { (offset, $0) }
        }
        let original = converted.map(\.1)
        guard let convertedIndex = converted.firstIndex(where: { $0.0 == index }) else {
            errorMessage = "Unable to build a stream URL for this song."
            return
        }

        if corePlayback != nil {
            errorMessage = nil
            let nativeSource = source.map { AudioQueueSource(type: $0.kind.rawValue, id: $0.id) }
            startCorePlayback(songs: original, index: convertedIndex, shuffle: shuffle, source: nativeSource, name: sourceName)
            playbackStarts += 1
            return
        }

        var queue = original
        var queueIndex = convertedIndex
        if shuffle {
            let ordered: [QueueSong]
            if localRepeatMode == .all {
                ordered = Array(original[convertedIndex...]) + Array(original[..<convertedIndex])
            } else {
                ordered = Array(original[convertedIndex...])
            }
            if let first = ordered.first {
                queue = [first] + ordered.dropFirst().shuffled()
                queueIndex = 0
            }
        }
        let nativeSource = source.map { AudioQueueSource(type: $0.kind.rawValue, id: $0.id) }
        radio = nil
        errorMessage = nil
        audio.setContextQueue(
            songs: queue,
            currentIndex: queueIndex,
            sourceId: nativeSource,
            sourceName: sourceName,
            autoplay: true,
            repeatMode: localRepeatMode
        )
        if shuffle { audio.markAsShuffled(originalSongs: original) }
        playbackStarts += 1
    }

    private func randomShuffleStartIndex(for songs: [Song]) -> Int {
        let history = target.isRemote ? [] : (lastSnapshot?.shuffleStartHistory ?? [])
        return NativeShuffleEngine().pickRandomStartIndex(
            count: songs.count,
            startHistory: history,
            getId: { songs[$0].id }
        )
    }

    private func isSameContext(songs: [Song], index: Int, source: QueueSource?) -> Bool {
        guard !isShuffleActive,
            queue.current?.tier == .context,
            queue.current?.song.id == songs[index].id,
            queue.source == source
        else { return false }
        let active = ([queue.current].compactMap { $0 } + queue.upNext).map(\.song.id)
        return active == Array(songs[index...]).map(\.id)
    }

    private func sendRemotePlayback(
        songs: [Song],
        index: Int,
        shuffle: Bool,
        source: QueueSource?
    ) {
        sendRemoteSequence(
            remotePlaybackCommands(
                songs: songs,
                index: index,
                shuffle: shuffle,
                source: source
            ))
    }

    private func remotePlaybackCommands(
        songs: [Song],
        index: Int,
        shuffle: Bool,
        source: QueueSource?
    ) -> [CoordinationRemoteCommand] {
        let command: CoordinationRemoteCommand
        switch source?.kind {
        case .album:
            command = .playAlbum(albumId: source?.id ?? "", index: index, shuffle: shuffle)
        case .playlist:
            command = .playPlaylist(playlistId: source?.id ?? "", index: index, shuffle: shuffle)
        default:
            command = .playAtIndex(songIds: songs.map(\.id), index: index)
        }
        return shuffle && source?.kind != .album && source?.kind != .playlist
            ? [command, .setShuffle(true)]
            : [command]
    }

    private func sendRemote(_ command: CoordinationRemoteCommand) {
        sendRemoteSequence([command])
    }

    private func sendRemoteSequence(_ commands: [CoordinationRemoteCommand]) {
        guard let remote else { return }
        Task { @MainActor [weak self, weak remote] in
            guard let self, let remote else { return }
            do {
                for command in commands { try await remote.send(command) }
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func enqueueAndAdvance(_ songs: [Song], autoplay: Bool? = nil) {
        if target.isRemote {
            var commands: [CoordinationRemoteCommand] = [
                .addToQueueNext(songIds: songs.map(\.id)),
                .next,
            ]
            if autoplay == true, !isPlaying { commands.append(.play) }
            sendRemoteSequence(commands)
            return
        }
        let converted = queueSongs(from: songs)
        guard !converted.isEmpty else { return }
        if runCore({ playback, queue in
            _ = try await queue.addToUserQueue(.init(position: .next, songs: converted.map(\.coreSong)))
            try await playback.next()
            if autoplay == true { try await playback.play(.init(songId: nil)) }
        }) { return }
        audio.addToUserQueue(songs: converted, position: "next")
        audio.skipToNext(autoplay: autoplay)
    }

    private func reorder<Element>(
        _ values: inout [Element],
        from source: IndexSet,
        to destination: Int
    ) {
        let valid = source.filter { values.indices.contains($0) }.sorted()
        guard !valid.isEmpty else { return }
        let moved = valid.map { values[$0] }
        for index in valid.reversed() { values.remove(at: index) }
        let removedBefore = valid.filter { $0 < destination }.count
        let insertion = min(max(0, destination - removedBefore), values.count)
        values.insert(contentsOf: moved, at: insertion)
    }
}

extension PlayerStore {
    func scopeDisplay(to accountKey: String) {
        displayAccountKey = accountKey
    }

    /// Hydrates the mini-player before the account's Core runtime is ready.
    func restoreCached(accountKey: String) {
        scopeDisplay(to: accountKey)
        guard let snapshot = displayPreferences?.getJSON(Self.displayCacheKey, as: PlaybackDisplaySnapshot.self) else {
            return
        }
        guard snapshot.accountKey == accountKey else {
            clearDisplayCache()
            return
        }
        displaySnapshot = snapshot
        localSong = song(from: snapshot.song)
        localQueue = Self.playerQueue(from: snapshot.queue)
        localClock = PlaybackClock(position: snapshot.position, duration: snapshot.duration, rate: 0)
        localIsPlaying = false
        isBuffering = false
        localShuffle = snapshot.shuffle
        localRepeatMode = snapshot.repeatMode
    }

    private func clearDisplayCache() {
        displaySnapshot = nil
        displayPreferences?.remove(Self.displayCacheKey)
    }

    private func persistDisplay() {
        guard let displayAccountKey, let displayPreferences, let playback = corePlaybackState else { return }
        guard let song = playback.currentSong else {
            if displaySnapshot != nil || displayPreferences.getString(Self.displayCacheKey) != nil {
                clearDisplayCache()
            }
            return
        }
        // The queue and playback streams can arrive in either order.
        guard let queue = coreQueueState, queue.currentSongId == song.id else { return }
        let snapshot = PlaybackDisplaySnapshot(
            accountKey: displayAccountKey, song: QueueSong(core: song, displayOnly: true),
            position: playback.clockAnchor?.baseTimeSec ?? playback.positionSec, duration: playback.durationSec,
            contextSongs: queue.contextQueue.songs.map { QueueSong(core: $0, displayOnly: true) },
            contextIndex: Int(queue.contextQueue.currentIndex),
            source: queue.contextQueue.sourceId.map(AudioQueueSource.init(core:)),
            sourceName: queue.contextQueue.sourceName,
            userQueue: queue.userQueue.map { QueueSong(core: $0, displayOnly: true) },
            inUserQueue: queue.isInUserQueue, shuffle: queue.isShuffleActive,
            repeatMode: .init(rawValue: queue.loopState.rawValue) ?? .off
        )
        guard snapshot != displaySnapshot else { return }
        do {
            try displayPreferences.setJSON(snapshot, for: Self.displayCacheKey)
            displaySnapshot = snapshot
        } catch {
            // This mirror can be rebuilt from the next Core update.
        }
    }

    private func startCoreObservation(
        playback: @escaping @Sendable () async throws -> PlaybackClient,
        queue: @escaping @Sendable () async throws -> QueueClient
    ) {
        guard coreObservations.isEmpty else { return }
        runCore { [audio, settings = settings.settings.replayGain] playback, _ in
            let restored = try await playback.restorePersistedState()
            if restored.currentSong == nil, let legacy = audio.legacyPlaybackForCore(),
               let queue = legacy.queueForCore {
                try await playback.importLegacyQueue(.init(positionSec: max(0, legacy.currentTime), queue: queue))
                try Task.checkCancellation()
                try audio.clearImportedPlaybackState()
            }
            try await playback.setReplayGainConfig(settings.coreSettings)
        }
        // The first live value should include the local restore, including a
        // genuine idle state when there is no Core checkpoint.
        let restore = coreCommand
        coreObservations = [
            Task { [weak self] in
                do {
                    await restore?.value
                    try Task.checkCancellation()
                    let client = try await queue()
                    for try await state in client.watchState() {
                        guard !Task.isCancelled, let self else { break }
                        if coreQueueState != state {
                            coreQueueRevision += 1
                            coreQueueState = state
                            NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: audio)
                        }
                        projectCorePlayback()
                    }
                } catch {
                    if !Task.isCancelled { self?.errorMessage = error.localizedDescription }
                }
            },
            Task { [weak self] in
                do {
                    await restore?.value
                    try Task.checkCancellation()
                    let client = try await playback()
                    for try await state in client.watchState() {
                        guard !Task.isCancelled, let self else { break }
                        let previous = corePlaybackState
                        corePlaybackState = state
                        projectCorePlayback()
                        if previous?.status != state.status || previous?.currentSong?.id != state.currentSong?.id {
                            NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: audio)
                        }
                    }
                } catch {
                    if !Task.isCancelled { self?.errorMessage = error.localizedDescription }
                }
            },
        ]
    }

    func stopCoreObservation() {
        coreObservations.forEach { $0.cancel() }
        coreObservations.removeAll()
        coreCommands.values.forEach { $0.cancel() }
        coreCommands.removeAll()
        coreCommand = nil
        displayAccountKey = nil
    }

    @discardableResult
    private func runCore(
        _ action: @escaping @MainActor (PlaybackClient, QueueClient) async throws -> Void,
        after: (@MainActor () -> Void)? = nil
    ) -> Bool {
        guard let corePlayback, let coreQueue else { return false }
        let previous = coreCommand
        let generation = enrichmentGeneration
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.coreCommands[id] = nil }
            await previous?.value
            guard !Task.isCancelled, self?.enrichmentGeneration == generation else { return }
            do {
                let playback = try await corePlayback()
                let queue = try await coreQueue()
                guard !Task.isCancelled, self?.enrichmentGeneration == generation else { return }
                try await action(playback, queue)
                guard !Task.isCancelled, self?.enrichmentGeneration == generation else { return }
                after?()
            } catch {
                if !Task.isCancelled, self?.enrichmentGeneration == generation {
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
        coreCommands[id] = task
        coreCommand = task
        return true
    }

    private func projectCorePlayback() {
        persistDisplay()
        guard radio == nil else { return }
        let previousSongID = localSong?.id
        if let playback = corePlaybackState {
            localIsPlaying = [.playing, .loading, .buffering].contains(playback.status)
            isBuffering = [.loading, .buffering].contains(playback.status)
            let anchor = playback.clockAnchor
            let now = ProcessInfo.processInfo.systemUptime
            let stamp = anchor.flatMap { Double($0.anchorMonotonicMs) }.map { $0 / 1000 } ?? now
            let rate = playback.status == .playing ? anchor?.rate ?? 1 : 0
            let latency = max(0, anchor?.outputLatencyMs ?? 0) / 1000
            localClock = PlaybackClock(
                position: (anchor?.baseTimeSec ?? playback.positionSec) - latency * rate,
                duration: playback.durationSec,
                rate: rate,
                sampledAt: min(now, stamp)
            )
            localVolume = PlatformAudio.controlsSystemVolume ? Double(audio.systemVolume) : playback.volume
            errorMessage = playback.errorMessage
            switch playback.sleepTimer {
            case .inactive: sleepTimer = .off
            case .endOfTrack: sleepTimer = .endOfTrack
            case .duration(let endsAt):
                if let milliseconds = Double(endsAt) {
                    sleepTimer = .countdown(endsAt: Date(timeIntervalSince1970: milliseconds / 1000))
                }
            }
            localSong = playback.currentSong.map { song(from: QueueSong(core: $0)) }
        }
        guard let queue = coreQueueState else {
            if corePlaybackState != nil, localSong == nil || localSong?.id != previousSongID {
                localQueue = .empty
                localShuffle = false
                localRepeatMode = .off
            }
            return
        }
        let context = queue.contextQueue
        let snapshot = AudioQueueSnapshot(
            contextSongs: context.songs.map(QueueSong.init(core:)),
            currentIndex: Int(context.currentIndex),
            sourceId: context.sourceId.map(AudioQueueSource.init(core:)),
            sourceName: context.sourceName,
            userQueue: queue.userQueue.map(QueueSong.init(core:)),
            originalContextSongs: queue.originalContextSongs.map(QueueSong.init(core:)),
            originalUserSongs: queue.originalUserSongs.map(QueueSong.init(core:)),
            shuffleHistory: queue.shuffleHistory,
            shuffleStartHistory: queue.shuffleStartHistory,
            playedUserQueueHistory: queue.playedUserQueueHistory.map(QueueSong.init(core:)),
            isInUserQueue: queue.isInUserQueue,
            isShuffleActive: queue.isShuffleActive,
            loopState: .init(rawValue: queue.loopState.rawValue) ?? .off,
            isPlaying: localIsPlaying, currentTime: localClock.position(),
            duration: localClock.duration, currentSongId: queue.currentSongId, isRestored: queue.isRestored
        )
        let queueChanged = lastSnapshot.map {
            Self.playerQueue(from: $0, songs: songCache) != Self.playerQueue(from: snapshot, songs: songCache)
        } ?? true
        lastSnapshot = snapshot
        localQueue = Self.playerQueue(from: snapshot, songs: songCache)
        localShuffle = snapshot.isShuffleActive
        localRepeatMode = snapshot.loopState
        if queueChanged { enrichSongs(in: snapshot) }
    }

    func setCoreReplayGain(_ settings: ReplayGainSettings) {
        runCore { playback, _ in try await playback.setReplayGainConfig(settings.coreSettings) }
    }

    private func setLocalShuffle(_ enabled: Bool) {
        if !runCore({ _, queue in _ = try await queue.setShuffle(.init(active: enabled)) }) {
            audio.setShuffle(enabled)
        }
    }

    private func startCorePlayback(songs: [QueueSong], index: Int, shuffle: Bool, source: AudioQueueSource?, name: String?) {
        runCore { playback, queue in
            self.beginCoreSongPlayback()
            try await Self.playCoreQueue(
                songs.map(\.coreSong), index: Int64(index), shuffle: shuffle,
                source: source?.coreSource, name: name, playback: playback, queue: queue
            )
        }
    }

    @discardableResult
    func beginCoreSongPlayback() -> (@MainActor () -> Void)? {
        guard let previous = radio else { return nil }
        let wasPlaying = localIsPlaying
        let generation = selectionGeneration
        radio = nil
        audio.stopRadioForCorePlayback()
        projectCorePlayback()
        return { [weak self] in
            guard let self, selectionGeneration == generation, radio == nil else { return }
            loadRadio(previous.stations, index: previous.index, countStart: false, autoplay: wasPlaying)
        }
    }

    private static func playCoreQueue(
        _ songs: [AonsokuCoreGenerated.QueueSong], index: Int64, shuffle: Bool,
        source: AonsokuCoreGenerated.QueueSourceId?, name: String? = nil,
        playback: PlaybackClient, queue: QueueClient
    ) async throws {
        _ = try await queue.setContextQueue(.init(currentIndex: index, songs: songs, sourceId: source, sourceName: name))
        try await playback.playAtIndex(.init(index: index))
        if shuffle { _ = try await queue.setShuffle(.init(active: true)) }
    }

    private static func removeCoreEntries(_ entries: [QueueEntry], queue: QueueClient) async throws {
        let state = try await queue.getState()
        let context = state.contextQueue
        let user = entries.filter { $0.tier == .user && state.userQueue.indices.contains($0.index) &&
            state.userQueue[$0.index].id == $0.song.id }
        if !user.isEmpty { _ = try await queue.removeFromUserQueue(.init(indices: user.map { Int64($0.index) })) }
        let contextIndices = Set(entries.filter { $0.tier == .context && context.songs.indices.contains($0.index) &&
            context.songs[$0.index].id == $0.song.id }.map(\.index))
        guard !contextIndices.isEmpty else { return }
        let retained = context.songs.enumerated().filter { $0.offset == context.currentIndex || !contextIndices.contains($0.offset) }
        let index = retained.firstIndex { $0.offset == context.currentIndex } ?? 0
        _ = try await queue.updateContextQueue(.init(currentIndex: Int64(index), songs: retained.map(\.element)))
    }

    private func moveCoreEntries(in tier: QueueTier, from source: IndexSet, to destination: Int) {
        let expected = coreQueueState
        runCore { _, queue in
            let state = try await queue.getState()
            let offset = tier == .user ? (state.isInUserQueue ? 1 : 0) : Int(state.contextQueue.currentIndex) + 1
            let songs = tier == .user ? state.userQueue : state.contextQueue.songs
            let expectedSongs = tier == .user ? expected?.userQueue : expected?.contextQueue.songs
            guard songs == expectedSongs, destination >= 0, source.allSatisfy({ songs.indices.contains($0 + offset) }) else { return }
            var original = Array(songs.indices.dropFirst(offset))
            var wanted = original
            self.reorder(&wanted, from: source, to: destination)
            for (index, item) in wanted.enumerated() where original[index] != item {
                guard let from = original.firstIndex(of: item) else { continue }
                if tier == .context {
                    _ = try await queue.reorderContextQueue(.init(fromIndex: Int64(offset + from), toIndex: Int64(offset + index)))
                } else {
                    _ = try await queue.reorderUserQueue(.init(fromIndex: Int64(offset + from), toIndex: Int64(offset + index)))
                }
                original.insert(original.remove(at: from), at: index)
            }
        }
    }

    private static func clearCoreUpcoming(_ playback: PlaybackClient, _ queue: QueueClient) async throws {
        let state = try await queue.getState()
        if state.isInUserQueue, let current = state.userQueue.first {
            _ = try await queue.setContextQueue(.init(currentIndex: 0, songs: [current]))
        } else {
            _ = try await queue.removeFromUserQueue(.init(indices: state.userQueue.indices.map(Int64.init)))
            let context = state.contextQueue
            let retained = Array(context.songs.prefix(Int(context.currentIndex) + 1))
            if !retained.isEmpty {
                _ = try await queue.updateContextQueue(.init(currentIndex: context.currentIndex, songs: retained))
            }
        }
    }

    func executeCoreRemote(_ command: RemoteCommand, playback: PlaybackClient) async throws {
        guard let coreQueue else { throw CoreHostFailure(.other) }
        let queue = try await coreQueue()
        try Task.checkCancellation()
        switch command {
        case .play:
            beginCoreSongPlayback()
            try await playback.play(.init(songId: nil))
        case .pause: try await playback.pause()
        case .togglePlayPause:
            beginCoreSongPlayback()
            try await playback.togglePlayPause()
        case .next:
            beginCoreSongPlayback()
            try await playback.next()
        case .previous:
            beginCoreSongPlayback()
            try await playback.previous()
        case .seek(let seconds): try await playback.seek(.init(positionSec: seconds))
        case .setVolume(let volume):
            if PlatformAudio.controlsSystemVolume {
                audio.setSystemVolume(max(0, min(1, volume))) { _ in }
            } else {
                try await playback.setVolume(.init(volume: volume))
            }
        case .setShuffle(let enabled): _ = try await queue.setShuffle(.init(active: enabled))
        case .setRepeat(let mode): _ = try await queue.setLoopState(.init(loopState: .init(rawValue: mode.rawValue) ?? .off))
        case .toggleLike:
            if let localSong, let favorites { await favorites.toggle(.song, id: localSong.id) }
        case .playSong(let id):
            try await playCoreSelection(ids: [id], index: 0, playback: playback, queue: queue)
        case .playAlbum(let id, let index, let shuffle):
            let album = try await repository.album(id: id)
            try Task.checkCancellation()
            beginCoreSongPlayback()
            try await Self.playCoreQueue(queueSongs(from: album.songs).map(\.coreSong),
                index: index ?? 0, shuffle: shuffle ?? false, source: .album(id: id), playback: playback, queue: queue)
        case .playPlaylist(let index, let id, let shuffle):
            let playlist = try await repository.playlist(id: id)
            try Task.checkCancellation()
            beginCoreSongPlayback()
            try await Self.playCoreQueue(queueSongs(from: playlist.songs).map(\.coreSong),
                index: index ?? 0, shuffle: shuffle ?? false, source: .playlist(id: id), playback: playback, queue: queue)
        case .playAtIndex(let index, let ids):
            let state = try await queue.getState()
            try Task.checkCancellation()
            if ids == state.contextQueue.songs.map(\.id) {
                beginCoreSongPlayback()
                try await playback.playAtIndex(.init(index: index, tier: .context))
            } else if ids == state.userQueue.dropFirst(state.isInUserQueue ? 1 : 0).map(\.id) {
                beginCoreSongPlayback()
                try await playback.playAtIndex(.init(index: index + (state.isInUserQueue ? 1 : 0), tier: .user))
            } else {
                try await playCoreSelection(ids: ids, index: index, playback: playback, queue: queue)
            }
        case .addToQueueNext(let ids), .addToQueueLast(let ids):
            let songs = try await coreSongs(ids: ids)
            let position: QueueAddToUserQueuePayloadPosition
            if case .addToQueueNext = command { position = .next } else { position = .last }
            _ = try await queue.addToUserQueue(.init(position: position, songs: songs))
        case .removeFromQueue(let ids):
            let selected = Set(ids)
            let entries = localQueue.userQueue + localQueue.upNext + localQueue.history
            try await Self.removeCoreEntries(entries.filter { selected.contains($0.song.id) }, queue: queue)
        case .reorderQueue(let from, let to):
            let entries = localQueue.history + (localQueue.current.map { $0.tier == .context ? [$0] : [] } ?? [])
                + localQueue.userQueue + localQueue.upNext
            guard entries.indices.contains(Int(from)), entries.indices.contains(Int(to)),
                  entries[Int(from)].tier == entries[Int(to)].tier else { throw CoreHostFailure(.other) }
            let source = Int64(entries[Int(from)].index)
            let destination = Int64(entries[Int(to)].index)
            if entries[Int(from)].tier == .context {
                _ = try await queue.reorderContextQueue(.init(fromIndex: source, toIndex: destination))
            } else {
                _ = try await queue.reorderUserQueue(.init(fromIndex: source, toIndex: destination))
            }
        case .clearQueue: try await Self.clearCoreUpcoming(playback, queue)
        }
    }

    private func playCoreSelection(ids: [String], index: Int64, playback: PlaybackClient, queue: QueueClient) async throws {
        let songs = try await coreSongs(ids: ids)
        beginCoreSongPlayback()
        try await Self.playCoreQueue(songs, index: index, shuffle: false, source: nil,
                                    playback: playback, queue: queue)
    }

    func coreSongs(ids: [String]) async throws -> [AonsokuCoreGenerated.QueueSong] {
        let missing = Set(ids).filter { songCache[$0] == nil }
        let resolved = try await repository.songs(ids: Array(missing))
        try Task.checkCancellation()
        for song in resolved { songCache[song.id] = song }
        return try ids.map {
            guard let song = songCache[$0] else { throw CoreHostFailure(.other) }
            return QueueSong(song: song, useAlbumCover: settings.settings.playback.useAlbumCoverForSongs).coreSong
        }
    }
}

extension QueueSong {
    var coreSong: AonsokuCoreGenerated.QueueSong {
        .init(album: album, albumId: albumId, artist: artist, artistId: artistId, coverArtId: coverArtId,
              duration: duration, id: id, replayGain: replayGain.map {
                  .init(albumGain: $0.albumGain, albumPeak: $0.albumPeak, trackGain: $0.trackGain, trackPeak: $0.trackPeak)
              }, streamUrl: streamUrl, title: title)
    }

    init(core song: AonsokuCoreGenerated.QueueSong) {
        self.init(core: song, displayOnly: false)
    }

    init(core song: AonsokuCoreGenerated.QueueSong, displayOnly: Bool) {
        self.init(id: song.id, title: song.title, artist: song.artist, artistId: song.artistId, album: song.album,
                  albumId: song.albumId, duration: song.duration, coverArtId: song.coverArtId,
                  streamUrl: displayOnly ? LibraryMediaReference(songID: song.id).urlString : song.streamUrl,
                  replayGain: song.replayGain.map {
                      .init(trackGain: $0.trackGain, trackPeak: $0.trackPeak, albumGain: $0.albumGain, albumPeak: $0.albumPeak)
                  })
    }
}

extension AudioQueueSource {
    var coreSource: AonsokuCoreGenerated.QueueSourceId? {
        switch type {
        case "album": .album(id: id)
        case "playlist": .playlist(id: id)
        case "artist": .artist(id: id)
        case "genre": .genre(id: id)
        case "radio": .radio(id: id)
        default: nil
        }
    }

    init(core: AonsokuCoreGenerated.QueueSourceId) {
        switch core {
        case .album(let id): self.init(type: "album", id: id)
        case .playlist(let id): self.init(type: "playlist", id: id)
        case .artist(let id): self.init(type: "artist", id: id)
        case .genre(let id): self.init(type: "genre", id: id)
        case .radio(let id): self.init(type: "radio", id: id)
        }
    }
}

private extension ReplayGainSettings {
    var coreSettings: AonsokuCoreGenerated.ReplayGainSettings {
        .init(defaultGainDb: defaultGain, mode: enabled ? (mode == .album ? .album : .track) : .off, preAmpDb: preAmp)
    }
}

extension PlayerStore {
    func coreCarPlaySnapshot(offset: Int, limit: Int) -> CarPlayPlaybackSnapshot {
        let current = localQueue.current
        let entries = (current.map { [$0] } ?? []) + localQueue.userQueue + localQueue.upNext
        return CarPlayPlaybackSnapshot(
            title: localSong?.title, isPlaying: localIsPlaying, currentTime: localClock.position(),
            isRemote: target.isRemote, shuffle: localShuffle, repeatMode: localRepeatMode.rawValue,
            queueOffset: max(0, offset), queueTotal: entries.count,
            queue: entries.dropFirst(max(0, offset)).prefix(max(1, limit)).map {
                CarPlayQueueEntry(id: $0.song.id, title: $0.song.title, artist: $0.song.artist ?? "",
                    isCurrent: $0 == current, index: $0.index, isUserQueue: $0.tier == .user, revision: coreQueueRevision)
            }
        )
    }

    func performCoreCarPlay(_ command: CarPlayPlaybackCommand, completion: @escaping (Result<Void, Error>) -> Void) {
        guard !target.isRemote else { completion(.failure(CarPlayError.remotePlayback)); return }
        if radio != nil {
            switch command {
            case .play: resume()
            case .pause: pause()
            case .next: next()
            case .previous: previous()
            default: completion(.failure(CarPlayError.unavailable)); return
            }
            completion(.success(()))
            return
        }
        guard let coreQueue, let corePlayback else { completion(.failure(CarPlayError.unavailable)); return }
        audio.cancelCarPlayRequests()
        Task {
            do {
                let playback = try await corePlayback()
                let queue = try await coreQueue()
                switch command {
                case .play: try await playback.play(.init(songId: nil))
                case .pause: try await playback.pause()
                case .next: try await playback.next()
                case .previous: try await playback.previous()
                case .shuffle(let enabled): _ = try await queue.setShuffle(.init(active: enabled))
                case .repeatMode(let mode): _ = try await queue.setLoopState(.init(loopState: .init(rawValue: mode) ?? .off))
                case .queueEntry(let entry):
                    let state = try await queue.getState()
                    let songs = entry.isUserQueue ? state.userQueue : state.contextQueue.songs
                    guard entry.revision == coreQueueRevision, songs.indices.contains(entry.index),
                          songs[entry.index].id == entry.id else { throw CarPlayError.staleSelection }
                    try await playback.playAtIndex(.init(index: Int64(entry.index), tier: entry.isUserQueue ? .user : .context))
                }
                completion(.success(()))
            } catch { completion(.failure(error)) }
        }
    }

    func playCoreCarPlayLibrary(_ songs: [QueueSong], index: Int, source: AudioQueueSource?, name: String) async throws {
        guard !target.isRemote, let corePlayback, let coreQueue else { throw CarPlayError.unavailable }
        let playback = try await corePlayback()
        let queue = try await coreQueue()
        try Task.checkCancellation()
        beginCoreSongPlayback()
        try await Self.playCoreQueue(songs.map(\.coreSong), index: Int64(index), shuffle: false,
                                    source: source?.coreSource, name: name, playback: playback, queue: queue)
    }
}


private extension PlaybackPersistState {
    var queueForCore: QueueExportHandoffStateSuccess? {
        guard isInUserQueue ? !userQueue.isEmpty : contextSongs.indices.contains(currentIndex) else { return nil }
        return .init(contextQueue: .init(currentIndex: Int64(currentIndex), songs: contextSongs.map(\.coreSong),
                sourceId: sourceId.flatMap { AudioQueueSource(type: $0.type, id: $0.id).coreSource },
                sourceName: sourceName),
            isInUserQueue: isInUserQueue, isShuffleActive: isShuffleActive, loopState: .init(rawValue: loopState) ?? .off,
            originalContextSongs: originalContextSongs.map(\.coreSong), originalUserSongs: originalUserSongs.map(\.coreSong),
            playedUserQueueHistory: playedUserQueueHistory.map(\.coreSong), shuffleHistory: shuffleHistory,
            shuffleStartHistory: shuffleStartHistory, userQueue: userQueue.map(\.coreSong))
    }
}

import AonsokuCoreGenerated

@MainActor
public final class HostSystemMediaAdapter: HostSystemMediaService {
    private lazy var system = makeSession()
    private var hasPublished = false
    private let audio: AudioService?
    private let makeSession: @MainActor @Sendable () -> any SystemMediaSession

    public nonisolated init() {
        audio = nil
        makeSession = { PlatformSystemMedia.makeSession(isCore: true) }
    }

    nonisolated init(audio: AudioService) {
        self.audio = audio
        makeSession = { PlatformSystemMedia.makeSession(isCore: true) }
    }

    init(session: any SystemMediaSession) {
        audio = nil
        makeSession = { session }
    }

    public func publishNowPlaying(_ payload: HostNowPlayingInfo) {
        hasPublished = true
        if let audio {
            audio.publishCoreNowPlaying(payload, on: system)
        } else {
            system.publish(
                .init(
                    title: payload.title, artist: payload.artist, album: payload.album,
                    duration: payload.durationSec, elapsed: payload.positionSec,
                    rate: payload.isPlaying ? payload.playbackRate : 0, artwork: nil
                ),
                state: payload.isPlaying ? .playing : .paused
            )
        }
        system.setTransportAvailability(
            play: payload.canPlay, pause: payload.canPause, next: payload.canNext,
            previous: payload.canPrevious, seek: payload.canSeek
        )
    }

    public func clear() {
        guard hasPublished else { return }
        hasPublished = false
        if let audio { audio.clearCoreNowPlaying() } else { system.publish(nil, state: .stopped) }
    }

    func shutdown() { clear() }

    public func commands(
        emit: @escaping @Sendable ([HostSystemMediaCommand]) async throws -> Void
    ) async throws {
        let (stream, continuation) = AsyncThrowingStream<HostSystemMediaCommand, Error>
            .makeStream(bufferingPolicy: .bufferingOldest(32))
        let observation = system.startReceivingCoreCommands { command in
            let translated: HostSystemMediaCommand
            switch command {
            case .play: translated = .play
            case .pause: translated = .pause
            case .togglePlayPause: translated = .togglePlayPause
            case .nextTrack: translated = .next
            case .previousTrack: translated = .previous
            case .changePlaybackPosition(let time) where time.isFinite: translated = .seek(positionSec: time)
            case .stop: translated = .stop
            case .toggleLike, .changePlaybackPosition: return .failed
            }
            if case .enqueued = continuation.yield(translated) { return .success }
            return .failed
        }
        defer {
            observation.cancel()
            continuation.finish()
        }
        do {
            for try await command in stream { try await emit([command]) }
        } catch {
            throw HostSystemMediaCommandsError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }
}

/// Projects a controlled device on the same MediaPlayer command coordinator as local audio.
@MainActor
final class RemoteSystemMediaProjection {
    private var observation: ObservationToken?
    private let session: any SystemMediaSession
    private var deviceId: String?

    init(session: any SystemMediaSession = PlatformSystemMedia.makeSession(isCore: true, overridesPlayback: true)) {
        self.session = session
    }

    func update(
        _ remote: RemoteNowPlaying?,
        send: @escaping @MainActor @Sendable (String, CoordinationRemoteCommand) async -> Void
    ) {
        guard let remote else {
            guard deviceId != nil else { return }
            deviceId = nil
            session.publish(nil, state: .stopped)
            observation?.cancel()
            observation = nil
            return
        }
        if deviceId != remote.deviceId {
            let id = remote.deviceId
            deviceId = id
            observation = session.startReceivingCoreCommands { command in
                let remoteCommand: CoordinationRemoteCommand
                switch command {
                case .play: remoteCommand = .play
                case .pause: remoteCommand = .pause
                case .togglePlayPause: remoteCommand = .togglePlayPause
                case .nextTrack: remoteCommand = .next
                case .previousTrack: remoteCommand = .previous
                case .changePlaybackPosition(let seconds) where seconds.isFinite: remoteCommand = .seek(seconds: seconds)
                case .changePlaybackPosition, .stop, .toggleLike: return .failed
                }
                Task { @MainActor in await send(id, remoteCommand) }
                return .success
            }
        }
        let song = remote.song ?? remote.queue.current?.song
        session.setTransportAvailability(play: true, pause: true, next: true, previous: true, seek: remote.clock.duration > 0)
        session.publish(
            .init(title: song?.title ?? remote.deviceName, artist: song?.artist, album: song?.album,
                  duration: remote.clock.duration, elapsed: remote.clock.position(),
                  rate: remote.isPlaying ? remote.clock.rate : 0, artwork: nil),
            state: remote.isPlaying ? .playing : .paused
        )
    }
}

import AonsokuCoreGenerated

@MainActor
public final class HostSystemMediaAdapter: HostSystemMediaService {
    private lazy var system = makeSession()
    private var hasPublished = false
    private let makeSession: @MainActor @Sendable () -> any SystemMediaSession

    public nonisolated init() {
        makeSession = { PlatformSystemMedia.makeSession(isCore: true) }
    }

    init(session: any SystemMediaSession) {
        makeSession = { session }
    }

    public func publishNowPlaying(_ payload: HostNowPlayingInfo) {
        hasPublished = true
        system.publish(
            .init(
                title: payload.title, artist: payload.artist, album: payload.album,
                duration: payload.durationSec, elapsed: payload.positionSec,
                rate: payload.isPlaying ? payload.playbackRate : 0, artwork: nil
            ),
            state: payload.isPlaying ? .playing : .paused
        )
        system.setTransportAvailability(
            play: payload.canPlay, pause: payload.canPause, next: payload.canNext,
            previous: payload.canPrevious, seek: payload.canSeek
        )
    }

    public func clear() {
        guard hasPublished else { return }
        hasPublished = false
        system.publish(nil, state: .stopped)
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

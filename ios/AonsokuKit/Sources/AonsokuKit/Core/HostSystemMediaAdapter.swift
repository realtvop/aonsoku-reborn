import AonsokuCoreGenerated
import Foundation

@MainActor
public final class HostSystemMediaAdapter: HostSystemMediaService {
    private lazy var system = makeSession()
    private var hasPublished = false
    private lazy var artworkProjection = SystemMediaArtworkProjection(session: system)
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
            artworkProjection.publish(
                .init(
                    title: payload.title, artist: payload.artist, album: payload.album,
                    duration: payload.durationSec, elapsed: payload.positionSec,
                    rate: payload.isPlaying ? payload.playbackRate : 0, artwork: nil
                ),
                state: payload.isPlaying ? .playing : .paused,
                artworkURL: payload.artworkUrl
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
        if let audio { audio.clearCoreNowPlaying() } else { artworkProjection.clear() }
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
    private lazy var artworkProjection = SystemMediaArtworkProjection(session: session)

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
            artworkProjection.clear()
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
        artworkProjection.publish(
            .init(title: song?.title ?? remote.deviceName, artist: song?.artist, album: song?.album,
                  duration: remote.clock.duration, elapsed: remote.clock.position(),
                  rate: remote.isPlaying ? remote.clock.rate : 0, artwork: nil),
            state: remote.isPlaying ? .playing : .paused,
            artworkURL: song?.coverArt.flatMap { coverId -> String? in
                guard !coverId.isEmpty else { return nil }
                var url = URLComponents()
                url.scheme = "aonsoku-media"
                url.host = "getCoverArt"
                url.queryItems = [URLQueryItem(name: "id", value: coverId)]
                return url.string
            }
        )
    }
}


struct NowPlayingArtworkSource: Equatable, Sendable {
    let url: String
    let coverArtId: String?

    static func coverArtId(in url: String?) -> String? {
        guard let url, let components = URLComponents(string: url),
              components.scheme == "aonsoku-media", components.host == "getCoverArt",
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
              !id.isEmpty else { return nil }
        return id
    }
}

/// Static artwork for projections that have their own system session. Local
/// AudioService playback uses its existing immersive artwork pipeline.
@MainActor
private final class SystemMediaArtworkProjection {
    private let session: any SystemMediaSession
    private var info: SystemNowPlayingInfo?
    private var state: SystemPlaybackState = .stopped
    private var source: String?
    private var sampledAt = 0.0
    private var task: Task<Void, Never>?

    init(session: any SystemMediaSession) { self.session = session }

    deinit { task?.cancel() }

    func publish(_ info: SystemNowPlayingInfo, state: SystemPlaybackState, artworkURL: String?) {
        var info = info
        if source == artworkURL {
            info.artwork = self.info?.artwork
        } else {
            source = artworkURL
            task?.cancel()
            task = artworkURL.map { loadArtwork($0) }
        }
        self.info = info
        self.state = state
        sampledAt = ProcessInfo.processInfo.systemUptime
        session.publish(info, state: state)
    }

    func clear() {
        task?.cancel()
        task = nil
        source = nil
        info = nil
        session.publish(nil, state: .stopped)
    }

    private func loadArtwork(_ urlString: String) -> Task<Void, Never> {
        Task.detached { [weak self] in
            do {
                let data: Data
                if let id = NowPlayingArtworkSource.coverArtId(in: urlString), CompanionPreviewSong.isPreviewId(id) {
                    guard let preview = await CompanionPreviewArtwork.shared.data(for: id) else { return }
                    data = preview
                } else if let id = NowPlayingArtworkSource.coverArtId(in: urlString) {
                    let cache = ImageCacheManager(db: DatabaseManager.shared.dbPool)
                    if let cached = cache.readCoverImage(coverArtId: id) {
                        data = cached.data
                    } else {
                        let url = try await cache.downloadCoverImage(coverArtId: id, size: "800")
                        data = try Data(contentsOf: url)
                    }
                } else if let url = URL(string: urlString), ["https", "http"].contains(url.scheme) {
                    (data, _) = try await NetworkService.shared.client(for: .artwork).data(from: url)
                } else {
                    return
                }
                guard !Task.isCancelled, let image = LockScreenArtworkRenderer.decode(data) else { return }
                await self?.publishArtwork(PlatformImage.make(cgImage: image))
            } catch {
                guard !Task.isCancelled else { return }
                NativeLogger.shared.warn("System media artwork failed: \(type(of: error))", source: "CoreMedia")
            }
        }
    }

    private func publishArtwork(_ image: PlatformImage) {
        guard !Task.isCancelled, var info else { return }
        info.artwork = image
        self.info = info
        if state == .playing, info.rate > 0 {
            info.elapsed += max(0, ProcessInfo.processInfo.systemUptime - sampledAt) * info.rate
            if let duration = info.duration, duration > 0 { info.elapsed = min(info.elapsed, duration) }
        }
        session.publish(info, state: state)
    }
}

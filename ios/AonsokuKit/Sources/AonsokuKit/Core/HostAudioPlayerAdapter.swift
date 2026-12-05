import AonsokuCoreGenerated
import AVFoundation
import Foundation

public protocol CoreAudioPlayerBackend: Sendable {
    func load(_ request: HostAudioLoadRequest) async throws
    func preloadNext(_ source: HostAudioSource) async throws
    func play() async throws
    func pause() async throws
    func seek(_ request: HostAudioSeekRequest) async throws
    func stop() async throws
    func setGain(_ request: HostAudioGainRequest) async throws
    func events() async -> AsyncThrowingStream<HostAudioPlayerEvent, Error>
}

public struct HostAudioPlayerAdapter: HostAudioPlayerService {
    private let backend: any CoreAudioPlayerBackend

    public init(backend: any CoreAudioPlayerBackend) { self.backend = backend }

    public func events(emit: @escaping @Sendable ([HostAudioPlayerEvent]) async throws -> Void) async throws {
        do {
            for try await event in await backend.events() { try await emit([event]) }
        } catch { throw HostAudioPlayerEventsError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func load(_ payload: HostAudioLoadRequest) async throws {
        do { try await backend.load(payload) }
        catch { throw HostAudioPlayerLoadError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func preloadNext(_ payload: HostAudioSource) async throws {
        do { try await backend.preloadNext(payload) }
        catch { throw HostAudioPlayerPreloadNextError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func play() async throws {
        do { try await backend.play() }
        catch { throw HostAudioPlayerPlayError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func pause() async throws {
        do { try await backend.pause() }
        catch { throw HostAudioPlayerPauseError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func seek(_ payload: HostAudioSeekRequest) async throws {
        do { try await backend.seek(payload) }
        catch { throw HostAudioPlayerSeekError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func stop() async throws {
        do { try await backend.stop() }
        catch { throw HostAudioPlayerStopError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func setGain(_ payload: HostAudioGainRequest) async throws {
        do { try await backend.setGain(payload) }
        catch { throw HostAudioPlayerSetGainError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }
}

/// A separate player owned by the opt-in core bridge. A caller can inject an
/// existing player executor when it transfers playback ownership to the core.
@MainActor
final class PlatformCoreAudioPlayer: CoreAudioPlayerBackend {
    private lazy var player = AVPlayer()
    private lazy var session = PlatformAudio.makeSession()
    private var playerObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var endObserver: ObservationToken?
    private var preload: (source: HostAudioSource, item: AVPlayerItem)?
    private var preloadTask: Task<Void, Never>?
    private var sessionActive = false
    private var streams: [UUID: AsyncThrowingStream<HostAudioPlayerEvent, Error>.Continuation] = [:]

    nonisolated init() {}

    func load(_ request: HostAudioLoadRequest) async throws {
        let item = if let preload, preload.source == request.source { preload.item }
            else { try makeItem(request.source) }
        clearPreload()
        player.pause()
        player.replaceCurrentItem(with: item)
        observe(item)
        if request.startTimeSec > 0 {
            try await seek(.init(positionSec: request.startTimeSec))
        }
        try Task.checkCancellation()
        guard player.currentItem === item else { throw CancellationError() }
        if request.autoplay { try play() }
        publish()
    }

    func preloadNext(_ source: HostAudioSource) throws {
        guard preload?.source != source else { return }
        let item = try makeItem(source)
        clearPreload()
        preload = (source, item)
        preloadTask = Task { _ = try? await item.asset.load(.isPlayable) }
    }

    func play() throws {
        guard player.currentItem != nil else { throw CoreHostFailure(.other) }
        if !sessionActive {
            try session.configure()
            try session.activate()
            sessionActive = true
        }
        player.play()
        publish()
    }

    func pause() {
        player.pause()
        publish()
    }

    func seek(_ request: HostAudioSeekRequest) async throws {
        guard let item = player.currentItem, request.positionSec.isFinite else { throw CoreHostFailure(.other) }
        await player.seek(to: CMTime(seconds: max(0, request.positionSec), preferredTimescale: 1_000))
        guard player.currentItem === item else { throw CancellationError() }
        publish()
    }

    func stop() {
        player.pause()
        itemObserver = nil
        endObserver = nil
        player.replaceCurrentItem(with: nil)
        clearPreload()
        if sessionActive {
            session.deactivate()
            sessionActive = false
        }
        publish()
    }

    func setGain(_ request: HostAudioGainRequest) {
        player.volume = Float(max(0, min(1, request.linearGain)))
    }

    func events() -> AsyncThrowingStream<HostAudioPlayerEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<HostAudioPlayerEvent, Error>
            .makeStream(bufferingPolicy: .bufferingNewest(64))
        let id = UUID()
        streams[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.streams[id] = nil }
        }
        return stream
    }

    private func observe(_ item: AVPlayerItem) {
        if playerObserver == nil {
            playerObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.publish() }
            }
        }
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.publish() }
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item else { return }
                self.emit(.ended)
            }
        }
        endObserver = ObservationToken { NotificationCenter.default.removeObserver(observer) }
    }

    private func publish() {
        guard let item = player.currentItem else {
            emit(.stateChanged(durationSec: nil, status: .idle))
            return
        }
        if item.status == .failed {
            emit(.error(kind: CoreHostFailure.kind(for: item.error ?? CoreHostFailure(.other)), message: "Audio playback failed"))
            return
        }
        let status: HostAudioPlaybackStatus = switch player.timeControlStatus {
        case .playing: .playing
        case .waitingToPlayAtSpecifiedRate: .buffering
        case .paused: item.status == .readyToPlay ? .paused : .loading
        @unknown default: .loading
        }
        let duration = item.duration.seconds
        emit(.stateChanged(durationSec: duration.isFinite ? duration : nil, status: status))
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        emit(.clockAnchor(anchor: .init(
            anchorMonotonicMs: String(DispatchTime.now().uptimeNanoseconds / 1_000_000),
            baseTimeSec: max(0, position), isPlaying: status == .playing,
            outputLatencyMs: session.airPlayOutputLatency * 1_000, rate: Double(player.rate)
        )))
    }

    private func emit(_ event: HostAudioPlayerEvent) {
        for stream in streams.values { stream.yield(event) }
    }

    private func clearPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preload = nil
    }

    private func makeItem(_ source: HostAudioSource) throws -> AVPlayerItem {
        let url: URL
        if source.urlOrPath.hasPrefix("/") {
            url = URL(fileURLWithPath: source.urlOrPath)
        } else {
            let request = try CoreHostFailure.request(url: source.urlOrPath, schemes: ["http", "https"], headers: [:])
            guard let remoteURL = request.url else { throw CoreHostFailure(.other) }
            url = remoteURL
        }
        // The core's Subsonic source authenticates through its signed URL.
        guard source.headers.isEmpty else { throw CoreHostFailure(.other) }
        return AVPlayerItem(url: url)
    }
}

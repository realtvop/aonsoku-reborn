import AonsokuCoreGenerated
import AVFoundation
import Foundation

public protocol CoreAudioPlayerBackend: Sendable {
    func load(_ request: HostAudioLoadRequest) async throws
    func preloadNext(_ request: HostAudioPreloadRequest) async throws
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
        catch {
            let kind = CoreHostFailure.kind(for: error)
            if kind != .cancelled {
                NativeLogger.shared.warn("Load failed generation=\(payload.loadGeneration) kind=\(kind.rawValue)", source: "CoreAudio")
            }
            throw HostAudioPlayerLoadError.hostError(kind: kind)
        }
    }

    public func preloadNext(_ payload: HostAudioPreloadRequest) async throws {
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

    func shutdown() async {
        if let executor = backend as? PlatformCoreAudioPlayer {
            await executor.shutdown()
        } else if let executor = backend as? AudioServiceCoreBackend {
            await executor.shutdown()
        }
    }
}

/// A separate player owned by the opt-in core bridge. A caller can inject an
/// existing player executor when it transfers playback ownership to the core.
@MainActor
final class PlatformCoreAudioPlayer: CoreAudioPlayerBackend {
    private lazy var player = AVPlayer()
    private lazy var session = injectedSession ?? PlatformAudio.makeSession()
    private let injectedSession: (any PlaybackAudioSession)?
    private weak var audio: AudioService?
    private let requiresTailscale: @Sendable (URL) -> Bool
    private var playerObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var endObserver: ObservationToken?
    private var failureObserver: ObservationToken?
    private var clockObserver: Any?
    private var loadGeneration: Int64?
    private var preload: (request: HostAudioPreloadRequest, item: AVPlayerItem)?
    private var preloadTask: Task<Void, Never>?
    private var legacyFile: (url: URL, request: HostAudioLoadRequest)?
    private var recoveringLegacyFile = false
    private var wantsPlayback = false
    private var sessionActive = false
    private var endOfStreamTracker = QueueEndOfStreamTracker()
    private var waitingCheckTimer: DispatchSourceTimer?
    private var endedGeneration: Int64?
    private var loggedErrorGeneration: Int64?
    private var sourceKind: String?
    private var streams: [UUID: AsyncThrowingStream<HostAudioPlayerEvent, Error>.Continuation] = [:]

    nonisolated init(requiresTailscale: @escaping @Sendable (URL) -> Bool = { TailscaleRouting.shared.requiresTailscale($0) }) {
        self.requiresTailscale = requiresTailscale
        injectedSession = nil
    }

    init(audio: AudioService, session: any PlaybackAudioSession) {
        self.audio = audio
        injectedSession = session
        requiresTailscale = { TailscaleRouting.shared.requiresTailscale($0) }
    }

    func load(_ request: HostAudioLoadRequest) async throws {
        NativeLogger.shared.debug("Load generation=\(request.loadGeneration) autoplay=\(request.autoplay)", source: "CoreAudio")
        try await load(request, allowLegacy: true)
    }

    private func load(_ request: HostAudioLoadRequest, allowLegacy: Bool) async throws {
        let prepared = preload.flatMap {
            $0.request.loadGeneration == loadGeneration && $0.request.source == request.source ? $0.item : nil
        }
        clearPreload()
        legacyFile = nil
        recoveringLegacyFile = false
        wantsPlayback = request.autoplay
        let generation = request.loadGeneration
        if allowLegacy, let cached = audio?.legacyCorePlayerItem(request.source) {
            install(cached.item, generation: generation, isLocal: true)
            do {
                try await finishLoading(cached.item, request: request)
                legacyFile = (cached.url, request)
                observe(cached.item, generation: generation)
                if wantsPlayback { try play() }
                publish()
                return
            } catch {
                try Task.checkCancellation()
                guard isCurrent(cached.item, generation: generation) else { throw CancellationError() }
                // A ready file may have failed for a reason unrelated to the file, such as audio focus.
                guard legacyFile == nil else { throw error }
                audio?.rejectLegacyCoreFile(cached.url)
            }
        }
        let item = try prepared ?? makeItem(request.source)
        install(item, generation: generation, isLocal: request.source.urlOrPath.hasPrefix("/"))
        observe(item, generation: generation)
        // A paused load must be ready before handoff can commit.
        if !request.autoplay || request.startTimeSec > 0 {
            try await finishLoading(item, request: request)
        }
        try Task.checkCancellation()
        guard isCurrent(item, generation: generation) else { throw CancellationError() }
        if wantsPlayback { try play() }
        publish()
    }

    private func install(_ item: AVPlayerItem, generation: Int64, isLocal: Bool) {
        sourceKind = isLocal ? "native-file" : "stream"
        loggedErrorGeneration = nil
        clearObservers()
        endedGeneration = nil
        loadGeneration = generation
        player.pause()
        player.replaceCurrentItem(with: item)
    }

    private func finishLoading(_ item: AVPlayerItem, request: HostAudioLoadRequest) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        func checkItem() throws {
            try Task.checkCancellation()
            guard isCurrent(item, generation: request.loadGeneration) else { throw CancellationError() }
            if item.status == .failed { throw item.error ?? CoreHostFailure(.other) }
            if ContinuousClock.now >= deadline { throw CoreHostFailure(.timeout) }
        }

        try checkItem()
        while item.status != .readyToPlay {
            try await Task.sleep(for: .milliseconds(25))
            try checkItem()
        }
        guard request.startTimeSec > 0 else { return }
        let time = CMTime(seconds: request.startTimeSec, preferredTimescale: 1_000)
        var finished: Bool?
        let seek = Task { finished = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
        defer {
            if finished == nil {
                seek.cancel()
                // The seek belongs to this item even if another load replaced it.
                if player.currentItem !== item || isCurrent(item, generation: request.loadGeneration) {
                    item.cancelPendingSeeks()
                }
            }
        }
        while finished == nil {
            try await Task.sleep(for: .milliseconds(25))
            try checkItem()
        }
        guard finished == true else { throw CoreHostFailure(.other) }
    }

    func preloadNext(_ request: HostAudioPreloadRequest) throws {
        guard request.loadGeneration == loadGeneration, preload?.request != request else { return }
        clearPreload()
        guard let source = request.source else { return }
        let item = try makeItem(source)
        preload = (request, item)
        preloadTask = Task { _ = try? await item.asset.load(.isPlayable) }
    }

    func play() throws {
        guard player.currentItem != nil else { throw CoreHostFailure(.other) }
        if !sessionActive {
            try session.configure()
            try session.activate()
            sessionActive = true
        }
        wantsPlayback = true
        NativeLogger.shared.debug("Play", source: "CoreAudio")
        player.play()
        publish()
    }

    func pause() {
        NativeLogger.shared.debug("Pause", source: "CoreAudio")
        wantsPlayback = false
        stopWaitingChecks()
        endOfStreamTracker.reset()
        player.pause()
        publish()
    }

    func seek(_ request: HostAudioSeekRequest) async throws {
        guard let item = player.currentItem, request.positionSec.isFinite else { throw CoreHostFailure(.other) }
        let generation = loadGeneration
        NativeLogger.shared.debug("Seek seconds=\(request.positionSec)", source: "CoreAudio")
        stopWaitingChecks()
        endOfStreamTracker.reset()
        await player.seek(to: CMTime(seconds: max(0, request.positionSec), preferredTimescale: 1_000))
        guard player.currentItem === item, loadGeneration == generation else { throw CancellationError() }
        // Repeat-one replays the same load by seeking to the start, so the
        // item may reach its end again and must be able to report it.
        endedGeneration = nil
        if let generation, player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            startWaitingChecks(item: item, generation: generation)
        }
        publish()
    }

    func stop() {
        wantsPlayback = false
        legacyFile = nil
        recoveringLegacyFile = false
        endedGeneration = nil
        player.pause()
        clearObservers()
        player.replaceCurrentItem(with: nil)
        clearPreload()
        if sessionActive {
            session.deactivate()
            sessionActive = false
        }
        publish()
        loadGeneration = nil
    }

    func shutdown() {
        stop()
        for stream in streams.values { stream.finish() }
        streams.removeAll()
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
        publish { continuation.yield($0) }
        return stream
    }

    private func observe(_ item: AVPlayerItem, generation: Int64) {
        playerObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor in
                guard let self, let item, self.isCurrent(item, generation: generation) else { return }
                if self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    self.startWaitingChecks(item: item, generation: generation)
                } else {
                    self.stopWaitingChecks()
                    self.endOfStreamTracker.reset()
                }
                self.publish()
            }
        }
        itemObserver = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor in
                guard let self, let item, self.isCurrent(item, generation: generation) else { return }
                self.publish()
            }
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.isCurrent(item, generation: generation) else { return }
                self.emitEndedOnce(generation: generation)
            }
        }
        endObserver = ObservationToken { NotificationCenter.default.removeObserver(observer) }
        let failure = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self, weak item] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, let item, self.isCurrent(item, generation: generation) else { return }
                if !self.recoverLegacyFile(item, generation: generation) {
                    self.emit(.error(kind: CoreHostFailure.kind(for: error ?? CoreHostFailure(.other)), loadGeneration: generation))
                }
            }
        }
        failureObserver = ObservationToken { NotificationCenter.default.removeObserver(failure) }
        clockObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 1_000), queue: .main
        ) { [weak self, weak item] time in
            Task { @MainActor in
                guard let self, let item, self.isCurrent(item, generation: generation),
                      self.player.timeControlStatus == .playing else { return }
                if let event = self.clockEvent(position: time.seconds, playing: true, generation: generation) {
                    self.emit(event)
                }
            }
        }
    }

    private func isCurrent(_ item: AVPlayerItem, generation: Int64) -> Bool {
        player.currentItem === item && loadGeneration == generation
    }

    private func clearObservers() {
        stopWaitingChecks()
        endOfStreamTracker.reset()
        playerObserver = nil
        itemObserver = nil
        endObserver = nil
        failureObserver = nil
        if let clockObserver {
            player.removeTimeObserver(clockObserver)
            self.clockObserver = nil
        }
    }

    private func startWaitingChecks(item: AVPlayerItem, generation: Int64) {
        stopWaitingChecks()
        NativeLogger.shared.debug(
            "Waiting generation=\(generation) position=\(player.currentTime().seconds) " +
                "duration=\(item.duration.seconds) bufferedEnd=\(Self.bufferedEnd(for: item)) " +
                "empty=\(item.isPlaybackBufferEmpty) keepUp=\(item.isPlaybackLikelyToKeepUp)",
            source: "CoreAudio"
        )
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self, weak item] in
            Task { @MainActor in
                guard let self else { return }
                guard let item,
                      self.isCurrent(item, generation: generation),
                      self.wantsPlayback,
                      self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                    self.stopWaitingChecks()
                    self.endOfStreamTracker.reset()
                    return
                }
                let duration = item.duration.seconds
                let position = self.player.currentTime().seconds
                let bufferedEnd = Self.bufferedEnd(for: item)
                // At the end of a stream AVPlayer can keep waiting with
                // isPlaybackBufferEmpty still false, so nothing loaded ahead
                // of the playhead counts as an empty buffer too.
                let nothingAhead = position.isFinite && bufferedEnd - position < 0.5
                if Self.shouldFinishStalledTail(
                    tracker: &self.endOfStreamTracker,
                    isWaiting: true,
                    bufferIsEmpty: item.isPlaybackBufferEmpty || nothingAhead,
                    position: position,
                    duration: duration,
                    bufferedEnd: bufferedEnd
                ) {
                    NativeLogger.shared.info("Finished stalled tail generation=\(generation)", source: "CoreAudio")
                    self.emitEndedOnce(generation: generation)
                }
            }
        }
        waitingCheckTimer = timer
        timer.resume()
    }

    private func stopWaitingChecks() {
        waitingCheckTimer?.cancel()
        waitingCheckTimer = nil
    }

    private func emitEndedOnce(generation: Int64) {
        guard endedGeneration != generation else { return }
        endedGeneration = generation
        stopWaitingChecks()
        endOfStreamTracker.reset()
        emit(.ended(loadGeneration: generation))
    }

    nonisolated static func shouldFinishStalledTail(
        tracker: inout QueueEndOfStreamTracker,
        now: Date = Date(),
        isWaiting: Bool,
        bufferIsEmpty: Bool,
        position: Double,
        duration: Double,
        bufferedEnd: Double
    ) -> Bool {
        guard isWaiting else {
            tracker.reset()
            return false
        }
        if bufferIsEmpty, QueueEndOfStreamPolicy.hasExhaustedReportedTail(
            position: position,
            metadataDuration: duration,
            bufferedEnd: bufferedEnd
        ) {
            tracker.reset()
            return true
        }
        // A playhead held within a second of the duration for seconds has
        // nothing left worth waiting for, whatever AVPlayer reports about
        // its buffer: the loaded ranges can run past the last decodable
        // sample, so neither the empty flag nor the ranges settle it.
        return tracker.shouldAdvanceQueue(
            now: now,
            isQueueActive: true,
            isWaiting: true,
            bufferIsEmpty: true,
            position: position,
            duration: duration
        )
    }

    func debugBuffer() -> (end: Double, sourceKind: String?, isEmpty: Bool, likelyToKeepUp: Bool, recovering: Bool)? {
        guard let item = player.currentItem else { return nil }
        return (Self.bufferedEnd(for: item), sourceKind, item.isPlaybackBufferEmpty,
                item.isPlaybackLikelyToKeepUp, recoveringLegacyFile)
    }

    private static func bufferedEnd(for item: AVPlayerItem) -> Double {
        item.loadedTimeRanges.reduce(0) { maxEnd, value in
            let range = value.timeRangeValue
            let end = range.start.seconds + range.duration.seconds
            guard end.isFinite, end > maxEnd else { return maxEnd }
            return end
        }
    }

    private func publish(to destination: ((HostAudioPlayerEvent) -> Void)? = nil) {
        guard let generation = loadGeneration else { return }
        let emit = destination ?? self.emit
        guard let item = player.currentItem else {
            emit(.stateChanged(durationSec: nil, loadGeneration: generation, status: .idle))
            return
        }
        if item.status == .failed {
            if recoverLegacyFile(item, generation: generation) { return }
            emit(.error(kind: CoreHostFailure.kind(for: item.error ?? CoreHostFailure(.other)), loadGeneration: generation))
            return
        }
        let status: HostAudioPlaybackStatus = switch player.timeControlStatus {
        case .playing: .playing
        case .waitingToPlayAtSpecifiedRate: .buffering
        case .paused where wantsPlayback: .loading
        case .paused: item.status == .readyToPlay ? .paused : .loading
        @unknown default: .loading
        }
        let duration = item.duration.seconds
        emit(.stateChanged(durationSec: duration.isFinite ? duration : nil, loadGeneration: generation, status: status))
        if let event = clockEvent(position: player.currentTime().seconds, playing: status == .playing, generation: generation) {
            emit(event)
        }
    }

    private func recoverLegacyFile(_ item: AVPlayerItem, generation: Int64) -> Bool {
        guard let legacyFile else { return false }
        if recoveringLegacyFile { return true }
        recoveringLegacyFile = true
        audio?.rejectLegacyCoreFile(legacyFile.url)
        Task { [weak self, weak item] in
            guard let self, let item, isCurrent(item, generation: generation) else { return }
            let position = player.currentTime().seconds
            let request = HostAudioLoadRequest(
                autoplay: wantsPlayback, loadGeneration: generation, source: legacyFile.request.source,
                startTimeSec: position.isFinite ? max(0, position) : legacyFile.request.startTimeSec
            )
            do { try await load(request, allowLegacy: false) }
            catch {
                guard loadGeneration == generation else { return }
                emit(.error(kind: CoreHostFailure.kind(for: error), loadGeneration: generation))
            }
        }
        return true
    }

    private func clockEvent(position: Double, playing: Bool, generation: Int64) -> HostAudioPlayerEvent? {
        guard position.isFinite else { return nil }
        return .clockAnchor(anchor: .init(
            anchorMonotonicMs: String(DispatchTime.now().uptimeNanoseconds / 1_000_000),
            baseTimeSec: max(0, position), isPlaying: playing,
            outputLatencyMs: session.airPlayOutputLatency * 1_000, rate: Double(player.rate)
        ), loadGeneration: generation)
    }

    private func emit(_ event: HostAudioPlayerEvent) {
        if case .error(let kind, let generation) = event, loggedErrorGeneration != generation {
            loggedErrorGeneration = generation
            NativeLogger.shared.warn("Player failed generation=\(generation) kind=\(kind.rawValue)", source: "CoreAudio")
        }
        for stream in streams.values { stream.yield(event) }
    }

    private func clearPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preload = nil
    }

    func makeItem(_ source: HostAudioSource) throws -> AVPlayerItem {
        if let audio { return try audio.corePlayerItem(source) }
        // Subsonic authenticates through the signed URL.
        guard source.headers.isEmpty else { throw CoreHostFailure(.other) }
        if source.urlOrPath.hasPrefix("/") {
            return AVPlayerItem(url: URL(fileURLWithPath: source.urlOrPath))
        }
        let request = try CoreHostFailure.request(url: source.urlOrPath, schemes: ["http", "https"], headers: [:])
        guard let url = request.url else { throw CoreHostFailure(.other) }
        if requiresTailscale(url), let item = StreamingResourceLoader.makePlayerItem(for: url) { return item }
        return AVPlayerItem(url: url)
    }
}

/// Creates the AudioService-backed executor on its first host call.
@MainActor
final class AudioServiceCoreBackend: CoreAudioPlayerBackend {
    private let audio: AudioService
    private lazy var executor = audio.corePlayerBackend()
    private var used = false

    nonisolated init(audio: AudioService) { self.audio = audio }

    func load(_ request: HostAudioLoadRequest) async throws {
        used = true
        try await executor.load(request)
    }
    func preloadNext(_ request: HostAudioPreloadRequest) throws {
        if used { try executor.preloadNext(request) }
    }
    func play() throws { try executor.play() }
    func pause() { if used { executor.pause() } }
    func seek(_ request: HostAudioSeekRequest) async throws { try await executor.seek(request) }
    func stop() { if used { executor.stop() } }
    func setGain(_ request: HostAudioGainRequest) { executor.setGain(request) }
    func events() -> AsyncThrowingStream<HostAudioPlayerEvent, Error> { executor.events() }
    func shutdown() { if used { executor.shutdown() } }
}

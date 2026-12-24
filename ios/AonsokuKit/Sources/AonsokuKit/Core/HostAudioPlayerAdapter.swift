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
    private var tailTask: Task<Void, Never>?
    private var lastTimeControlStatus: AVPlayer.TimeControlStatus?
    private var seeksInFlight = 0
    private var endedGeneration: Int64?
    private var loggedErrorGeneration: Int64?
    private var sourceKind: String?
    private var source: HostAudioSource?
    /// Where the item's own zero falls in the song. Not zero only for a
    /// transcode the server was asked to start partway through.
    private var itemOffset = 0.0
    private var interruptionObserver: ObservationToken?
    private var interruptedStream = false
    private var pausedAt: ContinuousClock.Instant?
    private var starvation: (since: ContinuousClock.Instant, bufferedEnd: Double)?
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
        source = request.source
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
        var current = item
        if !request.autoplay || request.startTimeSec > 0 {
            do { try await finishLoading(item, request: request) }
            catch is UnseekableStream {
                current = try await loadTranscode(from: request, replacing: item)
            }
        }
        try Task.checkCancellation()
        guard isCurrent(current, generation: generation) else { throw CancellationError() }
        if wantsPlayback { try play() }
        publish()
    }

    /// The server cannot seek in this transcode, so ask it for one that starts
    /// at the position instead.
    private func loadTranscode(
        from request: HostAudioLoadRequest, replacing item: AVPlayerItem
    ) async throws -> AVPlayerItem {
        guard let url = await transcodeOffsetURL(for: request.source, startingAt: request.startTimeSec) else {
            throw CoreHostFailure(.other)
        }
        try Task.checkCancellation()
        guard isCurrent(item, generation: request.loadGeneration) else { throw CancellationError() }
        let offset = request.startTimeSec.rounded(.down)
        NativeLogger.shared.info(
            "Unseekable stream, transcoding from seconds=\(offset) generation=\(request.loadGeneration)",
            source: "CoreAudio"
        )
        let replacement = try makeItem(HostAudioSource(
            headers: request.source.headers, mimeType: request.source.mimeType,
            songId: request.source.songId, urlOrPath: url
        ))
        install(replacement, generation: request.loadGeneration, isLocal: false, offset: offset)
        observe(replacement, generation: request.loadGeneration)
        try await finishLoading(replacement, request: HostAudioLoadRequest(
            autoplay: request.autoplay, loadGeneration: request.loadGeneration,
            source: request.source, startTimeSec: 0
        ))
        return replacement
    }

    /// Null when the source is not a Subsonic stream, or its server cannot
    /// start a transcode partway through (it would play from the beginning).
    private func transcodeOffsetURL(for source: HostAudioSource, startingAt seconds: Double) async -> String? {
        guard let stream = TranscodeOffset.streamURL(source.urlOrPath, startingAt: seconds),
              let extensions = TranscodeOffset.extensionsURL(source.urlOrPath),
              let (data, _) = try? await NetworkService.shared.client(for: .subsonic).data(from: extensions),
              TranscodeOffset.isSupported(by: data) else { return nil }
        return stream
    }

    private func install(_ item: AVPlayerItem, generation: Int64, isLocal: Bool, offset: Double = 0) {
        sourceKind = isLocal ? "native-file" : "stream"
        itemOffset = offset
        interruptedStream = false
        pausedAt = nil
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
        let finished = try await seek(
            item, to: request.startTimeSec, tolerance: .zero, generation: request.loadGeneration, deadline: deadline
        )
        // AVPlayer lists no seekable range for a response the server will not
        // continue from the middle, and its clock there proves nothing.
        if isUnseekableStream(item) { throw UnseekableStream() }
        guard finished else { throw CoreHostFailure(.other) }
    }

    /// Seeks `item`, giving up at `deadline`: a stream whose connection is gone
    /// may never complete a seek.
    private func seek(
        _ item: AVPlayerItem, to seconds: Double, tolerance: CMTime, generation: Int64,
        deadline: ContinuousClock.Instant
    ) async throws -> Bool {
        seeksInFlight += 1
        defer { seeksInFlight -= 1 }
        let time = CMTime(seconds: seconds, preferredTimescale: 1_000)
        var finished: Bool?
        let seek = Task { finished = await player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) }
        defer {
            if finished == nil {
                seek.cancel()
                // The seek belongs to this item even if another load replaced it.
                if player.currentItem !== item || isCurrent(item, generation: generation) {
                    item.cancelPendingSeeks()
                }
            }
        }
        while finished == nil {
            try await Task.sleep(for: .milliseconds(25))
            try Task.checkCancellation()
            guard isCurrent(item, generation: generation) else { throw CancellationError() }
            if item.status == .failed { throw item.error ?? CoreHostFailure(.other) }
            if finished == nil, ContinuousClock.now >= deadline { throw CoreHostFailure(.timeout) }
        }
        return finished == true
    }

    private func isUnseekableStream(_ item: AVPlayerItem) -> Bool {
        sourceKind == "stream" && item.status == .readyToPlay && item.seekableTimeRanges.isEmpty
    }

    /// Whether playing the item on may stall or continue from the wrong place.
    /// The media server can drop a stream's buffer and connection during an
    /// interruption or a long pause, and an unseekable one only starts over.
    private func cannotResume(_ item: AVPlayerItem) -> Bool {
        guard sourceKind == "stream" else { return false }
        if interruptedStream || item.status == .failed { return true }
        guard let pausedAt else { return false }
        return isUnseekableStream(item) && pausedAt.duration(to: .now) > .seconds(30)
    }

    private func observeInterruptions() {
        guard interruptionObserver == nil else { return }
        interruptionObserver = session.observeInterruptions { [weak self] event in
            guard case .began = event else { return }
            Task { @MainActor in
                guard let self else { return }
                // The system deactivated the session, so the next play takes it again.
                self.sessionActive = false
                self.interruptedStream = self.sourceKind == "stream" && self.player.currentItem != nil
            }
        }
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
        guard let item = player.currentItem else { throw CoreHostFailure(.other) }
        if cannotResume(item) {
            // The core loads the song again at its position.
            NativeLogger.shared.info("Stream cannot resume, needs a reload", source: "CoreAudio")
            throw CoreHostFailure(.other)
        }
        observeInterruptions()
        if !sessionActive {
            try session.configure()
            try session.activate()
            sessionActive = true
        }
        wantsPlayback = true
        pausedAt = nil
        NativeLogger.shared.debug("Play", source: "CoreAudio")
        player.play()
        publish()
    }

    func pause() {
        NativeLogger.shared.debug("Pause", source: "CoreAudio")
        wantsPlayback = false
        if pausedAt == nil { pausedAt = .now }
        stopWaitingChecks()
        endOfStreamTracker.reset()
        player.pause()
        publish()
    }

    func seek(_ request: HostAudioSeekRequest) async throws {
        guard let item = player.currentItem, let generation = loadGeneration, request.positionSec.isFinite else {
            throw CoreHostFailure(.other)
        }
        let target = max(0, request.positionSec) - itemOffset
        if target < 0 || cannotResume(item) { throw CoreHostFailure(.other) }
        if isUnseekableStream(item), !Self.isLoaded(target, in: item) {
            // Out of this response's reach. The core loads the song again there,
            // unless its server could only start it from the beginning.
            if let source, await transcodeOffsetURL(for: source, startingAt: request.positionSec) != nil {
                throw CoreHostFailure(.other)
            }
            guard isCurrent(item, generation: generation) else { throw CancellationError() }
            publish()
            return
        }
        NativeLogger.shared.debug("Seek seconds=\(request.positionSec)", source: "CoreAudio")
        stopWaitingChecks()
        endOfStreamTracker.reset()
        _ = try await seek(
            item, to: target, tolerance: .positiveInfinity, generation: generation,
            deadline: ContinuousClock.now + .seconds(10)
        )
        guard isCurrent(item, generation: generation) else { throw CancellationError() }
        // Repeat-one replays the same load by seeking to the start, so the
        // item may reach its end again and must be able to report it.
        endedGeneration = nil
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            startWaitingChecks(item: item, generation: generation)
        }
        publish()
    }

    func stop() {
        wantsPlayback = false
        legacyFile = nil
        recoveringLegacyFile = false
        source = nil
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
                let status = self.player.timeControlStatus
                let wasPlaying = self.lastTimeControlStatus == .playing
                self.lastTimeControlStatus = status
                if status == .waitingToPlayAtSpecifiedRate {
                    // Already playing out the tail, which is not buffering.
                    if self.tailTask != nil { return }
                    if wasPlaying, self.playOutTail(item: item, generation: generation) { return }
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
        lastTimeControlStatus = nil
        playerObserver = nil
        itemObserver = nil
        endObserver = nil
        failureObserver = nil
        if let clockObserver {
            player.removeTimeObserver(clockObserver)
            self.clockObserver = nil
        }
    }

    /// A stream shorter than its estimated length leaves AVPlayer waiting at
    /// the end for data that never comes, instead of reporting the end. When
    /// playback runs dry there, ends the song once the audio left would have
    /// played, without reporting the wait as buffering. False when the
    /// playhead is not at the end, or a seek rather than playback led there.
    private func playOutTail(item: AVPlayerItem, generation: Int64) -> Bool {
        guard wantsPlayback, seeksInFlight == 0, endedGeneration != generation,
              let left = tailLeft(in: item) else { return false }
        stopWaitingChecks()
        NativeLogger.shared.debug(
            "Playing out tail generation=\(generation) position=\(player.currentTime().seconds) " +
                "duration=\(item.duration.seconds) bufferedEnd=\(Self.bufferedEnd(for: item))",
            source: "CoreAudio"
        )
        tailTask = Task { [weak self, weak item] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled, let self else { return }
            self.tailTask = nil
            guard let item, self.isCurrent(item, generation: generation), self.wantsPlayback,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            if self.tailLeft(in: item) != nil {
                NativeLogger.shared.info("Finished stalled tail generation=\(generation)", source: "CoreAudio")
                self.emitEndedOnce(generation: generation)
            } else {
                // More audio arrived after all, so this is ordinary buffering.
                self.startWaitingChecks(item: item, generation: generation)
                self.publish()
            }
        }
        return true
    }

    /// Seconds of audio left at the end of the stream, at most the policy's
    /// tolerance. Nil when the playhead is not there.
    private func tailLeft(in item: AVPlayerItem) -> Double? {
        let position = player.currentTime().seconds
        let duration = item.duration.seconds
        let bufferedEnd = Self.bufferedEnd(for: item)
        guard QueueEndOfStreamPolicy.hasExhaustedReportedTail(
            position: position, metadataDuration: duration, bufferedEnd: bufferedEnd
        ) else { return nil }
        return max(0, max(duration, bufferedEnd) - position)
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
                } else if self.isStarved(bufferedEnd: bufferedEnd) {
                    NativeLogger.shared.warn("Stream stopped arriving generation=\(generation)", source: "CoreAudio")
                    self.stopWaitingChecks()
                    self.emit(.error(kind: .network, loadGeneration: generation))
                }
            }
        }
        waitingCheckTimer = timer
        timer.resume()
    }

    private func stopWaitingChecks() {
        waitingCheckTimer?.cancel()
        waitingCheckTimer = nil
        tailTask?.cancel()
        tailTask = nil
        starvation = nil
    }

    /// Whether a waiting stream has received nothing for 20 seconds. AVPlayer
    /// waits forever on a connection it cannot pick up again.
    private func isStarved(bufferedEnd: Double) -> Bool {
        guard sourceKind == "stream" else { return false }
        guard let starvation, starvation.bufferedEnd == bufferedEnd else {
            self.starvation = (.now, bufferedEnd)
            return false
        }
        return starvation.since.duration(to: .now) > .seconds(20)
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
        return (Self.bufferedEnd(for: item) + itemOffset, sourceKind, item.isPlaybackBufferEmpty,
                item.isPlaybackLikelyToKeepUp, recoveringLegacyFile)
    }

    private static func isLoaded(_ seconds: Double, in item: AVPlayerItem) -> Bool {
        item.loadedTimeRanges.contains { value in
            let range = value.timeRangeValue
            return seconds >= range.start.seconds && seconds < range.end.seconds
        }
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
        emit(.stateChanged(durationSec: duration.isFinite ? duration + itemOffset : nil, loadGeneration: generation, status: status))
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
            baseTimeSec: max(0, position + itemOffset), isPlaying: playing,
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
            return .forPlayback(URL(fileURLWithPath: source.urlOrPath))
        }
        let request = try CoreHostFailure.request(url: source.urlOrPath, schemes: ["http", "https"], headers: [:])
        guard let url = request.url else { throw CoreHostFailure(.other) }
        if requiresTailscale(url), let item = StreamingResourceLoader.makePlayerItem(for: url) { return item }
        return AVPlayerItem(url: url)
    }
}

/// The stream cannot be positioned; see `PlatformCoreAudioPlayer.loadTranscode`.
private struct UnseekableStream: Error {}

/// The OpenSubsonic `transcodeOffset` extension: a transcode that starts partway
/// through the song.
enum TranscodeOffset {
    static func streamURL(_ url: String, startingAt seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, var components = components(of: url) else { return nil }
        // The estimate covers the whole song. AVPlayer stalls when a shorter
        // response closes before the length it was promised.
        // The encoded items keep a "+" in the credentials escaped.
        components.percentEncodedQueryItems = (components.percentEncodedQueryItems ?? [])
            .filter { $0.name != "timeOffset" && $0.name != "estimateContentLength" }
            + [URLQueryItem(name: "timeOffset", value: String(Int(seconds)))]
        return components.string
    }

    static func extensionsURL(_ url: String) -> URL? {
        guard var components = components(of: url) else { return nil }
        let name = components.path.hasSuffix(".view") ? "getOpenSubsonicExtensions.view" : "getOpenSubsonicExtensions"
        components.path = components.path.split(separator: "/", omittingEmptySubsequences: false)
            .dropLast().joined(separator: "/") + "/" + name
        components.percentEncodedQueryItems = (components.percentEncodedQueryItems ?? []).filter {
            ["u", "p", "t", "s", "apiKey", "v", "c", "f"].contains($0.name)
        }
        return components.url
    }

    static func isSupported(by response: Data) -> Bool {
        struct Reply: Decodable {
            struct Body: Decodable {
                struct Extension: Decodable { let name: String }
                let openSubsonicExtensions: [Extension]?
            }
            let body: Body
            enum CodingKeys: String, CodingKey { case body = "subsonic-response" }
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: response)
        return reply?.body.openSubsonicExtensions?.contains { $0.name == "transcodeOffset" } == true
    }

    private static func components(of url: String) -> URLComponents? {
        guard let components = URLComponents(string: url),
              components.path.hasSuffix("/rest/stream") || components.path.hasSuffix("/rest/stream.view") else {
            return nil
        }
        return components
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

import Foundation
import OSLog

/// A compact, player-only snapshot for Apple Continuity Handoff.
///
/// This is deliberately separate from the coordination service's playback
/// handoff state. It copies local player state into another Apple app instance
/// and never changes the source device's playback ownership.
public struct AppleHandoffPlayerState: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let songId: String
    public let progressSeconds: Double
    public let durationSeconds: Double
    public let contextQueue: [String]
    public let contextIndex: Int
    public let userQueue: [String]
    public let inUserQueue: Bool
    public let restorePrevious: [String]
    public let shuffle: Bool
    public let repeatMode: AudioRepeatMode
    public let sourceId: String?
    public let sourceName: String?
    public let sourceWasPlaying: Bool
    public let sampledAt: TimeInterval
    public let queueWasReduced: Bool

    public init(
        version: Int = currentVersion,
        songId: String,
        progressSeconds: Double,
        durationSeconds: Double,
        contextQueue: [String],
        contextIndex: Int,
        userQueue: [String],
        inUserQueue: Bool,
        restorePrevious: [String],
        shuffle: Bool,
        repeatMode: AudioRepeatMode,
        sourceId: String?,
        sourceName: String?,
        sourceWasPlaying: Bool,
        sampledAt: TimeInterval,
        queueWasReduced: Bool = false
    ) {
        self.version = version
        self.songId = songId
        self.progressSeconds = max(0, progressSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.contextQueue = contextQueue
        self.contextIndex = max(0, contextIndex)
        self.userQueue = userQueue
        self.inUserQueue = inUserQueue
        self.restorePrevious = restorePrevious
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        self.sourceId = sourceId
        self.sourceName = sourceName
        self.sourceWasPlaying = sourceWasPlaying
        self.sampledAt = sampledAt
        self.queueWasReduced = queueWasReduced
    }

    public func reducedForActivity() -> Self {
        Self(
            version: version,
            songId: songId,
            progressSeconds: progressSeconds,
            durationSeconds: durationSeconds,
            contextQueue: [songId],
            contextIndex: 0,
            userQueue: [],
            inUserQueue: false,
            restorePrevious: [],
            shuffle: false,
            repeatMode: repeatMode,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: sourceWasPlaying,
            sampledAt: sampledAt,
            queueWasReduced: true
        )
    }
}

/// Publishes and receives the Apple Continuity player activity.
@MainActor
public final class AppleHandoffService {
    public static let activityType = "com.realtvop.aonsoku.player"
    private static let payloadKey = "aonsoku.appleHandoff.player.v1"
    // A 2.8 KiB payload is a useful target for short queues, but it cannot
    // carry 1,000 random 128-bit IDs. The v2 binary format uses this extended
    // cap for exact queue restoration and still reduces oversized states.
    private static let maxPayloadBytes = 20_000
    private let logger = Logger(subsystem: "github.realtvop.aonsoku", category: "AppleHandoff")

    public var exportState: (@MainActor () async throws -> AppleHandoffPlayerState?)?
    public var importState: (@MainActor (AppleHandoffPlayerState) async throws -> Void)?
    public var onRestored: @MainActor () -> Void = {}
    public var isReady: @MainActor () -> Bool = { true }

    private var activity: NSUserActivity?
    private var observer: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var isRefreshing = false
    private var lastPublishedData: Data?
    private var pendingState: AppleHandoffPlayerState?
    private var pendingOpenPlayer = false
    private var isApplyingPendingState = false

    public init() {}

    public func start() {
        logger.info("service start isReady=\(self.isReady(), privacy: .public) hasPending=\(self.pendingState != nil, privacy: .public) pendingOpenPlayer=\(self.pendingOpenPlayer, privacy: .public)")
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .aonsokuAudioStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refresh()
            }
        }
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                await self.applyPendingState()
                await self.refresh()
            }
        }
        Task { @MainActor [weak self] in
            await self?.applyPendingState()
            await self?.refresh()
        }
    }

    public func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        activity?.resignCurrent()
        activity = nil
        refreshGeneration += 1
        isRefreshing = false
        lastPublishedData = nil
    }

    public func receive(_ userActivity: NSUserActivity, opensPlayer: Bool = false) async -> Bool {
        logger.info("receive begin opensPlayer=\(opensPlayer, privacy: .public) isReady=\(self.isReady(), privacy: .public) hasImport=\(self.importState != nil, privacy: .public)")
        guard userActivity.activityType == Self.activityType else {
            logger.debug("ignored activity type=\(userActivity.activityType, privacy: .public)")
            return false
        }
        guard let value = userActivity.userInfo?[Self.payloadKey] else {
            logger.error("received activity without player payload")
            return false
        }
        let data: Data?
        if let value = value as? Data {
            data = value
        } else if let value = value as? NSData {
            data = Data(referencing: value)
        } else {
            data = nil
        }
        guard let data else {
            logger.error("received player payload with unsupported type=\(String(describing: type(of: value)), privacy: .public)")
            return false
        }
        guard let state = try? AppleHandoffPlayerState(compactData: data) else {
            logger.error("failed to decode player payload bytes=\(data.count, privacy: .public)")
            return false
        }
        guard state.version == AppleHandoffPlayerState.currentVersion,
              !state.songId.isEmpty,
              importState != nil else {
            logger.error("rejected player payload version=\(state.version, privacy: .public) hasSong=\(!state.songId.isEmpty, privacy: .public)")
            return false
        }
        logger.info("received player activity bytes=\(data.count, privacy: .public) pending=true")
        pendingState = state
        pendingOpenPlayer = pendingOpenPlayer || opensPlayer
        logger.info("receive accepted pendingOpenPlayer=\(self.pendingOpenPlayer, privacy: .public) songQueueCount=\(state.contextQueue.count, privacy: .public) userQueueCount=\(state.userQueue.count, privacy: .public) reduced=\(state.queueWasReduced, privacy: .public)")
        await applyPendingState()
        return true
    }

    private func applyPendingState() async {
        guard !isApplyingPendingState else {
            logger.debug("applyPendingState skipped because an import is already running")
            return
        }
        guard let state = pendingState, let importState else {
            logger.debug("applyPendingState skipped hasState=\(self.pendingState != nil, privacy: .public) hasImport=\(self.importState != nil, privacy: .public)")
            return
        }
        guard isReady() else {
            logger.info("applyPendingState deferred appNotReady pendingOpenPlayer=\(self.pendingOpenPlayer, privacy: .public)")
            return
        }
        do {
            isApplyingPendingState = true
            defer { isApplyingPendingState = false }
            logger.info("applyPendingState import begin progress=\(state.progressSeconds, privacy: .public) duration=\(state.durationSeconds, privacy: .public)")
            try await importState(state)
            pendingState = nil
            let opensPlayer = pendingOpenPlayer
            pendingOpenPlayer = false
            logger.info("applyPendingState import success opensPlayer=\(opensPlayer, privacy: .public)")
            if opensPlayer {
                logger.info("applyPendingState invoking onRestored")
                onRestored()
            }
        } catch {
            logger.error("applyPendingState import failed, will retry")
        }
    }

    private func refresh() async {
        guard !isRefreshing else {
            logger.debug("refresh skipped because another export is in flight")
            return
        }
        guard let exportState else {
            logger.debug("refresh skipped because exportState is unset")
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        refreshGeneration += 1
        let generation = refreshGeneration
        let state: AppleHandoffPlayerState?
        do {
            state = try await exportState()
        } catch {
            logger.error("refresh export failed error=\(String(describing: error), privacy: .public)")
            return
        }
        guard generation == refreshGeneration else { return }
        guard let state else {
            logger.info("refresh export returned nil, resigning activity")
            activity?.resignCurrent()
            activity = nil
            lastPublishedData = nil
            return
        }

        let fullData = encode(state)
        let fullBytes = fullData.count
        guard let payload = state.activityPayload(
            maxBytes: Self.maxPayloadBytes,
            fullData: fullData
        ) else {
            logger.error("refresh payload too large fullBytes=\(fullBytes, privacy: .public) budget=\(Self.maxPayloadBytes, privacy: .public)")
            return
        }
        let published = payload.state
        let data = payload.data

        if activity != nil, data == lastPublishedData {
            logger.debug("refresh skipped unchanged activity bytes=\(data.count, privacy: .public)")
            return
        }

        let wasCurrent = activity != nil
        let next = activity ?? NSUserActivity(activityType: Self.activityType)
        next.isEligibleForHandoff = true
        next.title = "Aonsoku"
        next.userInfo = [Self.payloadKey: data]
        activity = next
        lastPublishedData = data
        logger.info("refresh \(wasCurrent ? "updated" : "publishing", privacy: .public) activity bytes=\(data.count, privacy: .public) fullBytes=\(fullBytes, privacy: .public) reduced=\(published.queueWasReduced, privacy: .public) song=\(published.songId, privacy: .public) context=\(published.contextQueue.count, privacy: .public) user=\(published.userQueue.count, privacy: .public) eligible=\(next.isEligibleForHandoff, privacy: .public)")
        guard !wasCurrent else { return }
        next.becomeCurrent()
        logger.info("refresh became current activity type=\(next.activityType, privacy: .public)")
        _ = published
    }

    private func encode(_ state: AppleHandoffPlayerState) -> Data {
        state.compactData()
    }
}

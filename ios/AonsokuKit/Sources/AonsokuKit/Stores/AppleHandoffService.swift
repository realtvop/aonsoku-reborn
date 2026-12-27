import Foundation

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
    private static let maxPayloadBytes = 48 * 1024

    public var exportState: (@MainActor () async throws -> AppleHandoffPlayerState?)?
    public var importState: (@MainActor (AppleHandoffPlayerState) async throws -> Void)?
    public var isReady: @MainActor () -> Bool = { true }

    private var activity: NSUserActivity?
    private var observer: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var pendingState: AppleHandoffPlayerState?

    public init() {}

    public func start() {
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
    }

    public func receive(_ userActivity: NSUserActivity) async -> Bool {
        guard userActivity.activityType == Self.activityType,
              let data = userActivity.userInfo?[Self.payloadKey] as? Data,
              let state = try? JSONDecoder().decode(AppleHandoffPlayerState.self, from: data),
              state.version == AppleHandoffPlayerState.currentVersion,
              !state.songId.isEmpty,
              importState != nil else { return false }
        pendingState = state
        await applyPendingState()
        return true
    }

    private func applyPendingState() async {
        guard isReady(), let state = pendingState, let importState else { return }
        do {
            try await importState(state)
            pendingState = nil
        } catch {
            // Keep the activity for a later retry after account/core startup.
        }
    }

    private func refresh() async {
        guard let exportState else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        let state: AppleHandoffPlayerState?
        do {
            state = try await exportState()
        } catch {
            return
        }
        guard generation == refreshGeneration else { return }
        guard let state else {
            activity?.resignCurrent()
            activity = nil
            return
        }

        var published = state
        var data = encode(state)
        if data.count > Self.maxPayloadBytes {
            published = state.reducedForActivity()
            data = encode(published)
        }
        guard data.count <= Self.maxPayloadBytes else { return }

        let next = activity ?? NSUserActivity(activityType: Self.activityType)
        next.isEligibleForHandoff = true
        next.title = "Aonsoku"
        next.userInfo = [Self.payloadKey: data]
        activity = next
        next.becomeCurrent()
        _ = published
    }

    private func encode(_ state: AppleHandoffPlayerState) -> Data {
        (try? JSONEncoder().encode(state)) ?? Data()
    }
}

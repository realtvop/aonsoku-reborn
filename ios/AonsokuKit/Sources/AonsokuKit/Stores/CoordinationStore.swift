import AonsokuCoreGenerated
import Foundation
import Perception

/// A device and its last playback, as listed in the device sheet
/// (web `use-device-playback-models.ts`).
public struct DevicePlaybackSummary: Identifiable, Equatable, Sendable {
    public var device: CoordinationDevice
    public var snapshot: CoordinationDeviceSnapshot?
    /// The snapshot's song, once resolved from the library.
    public var song: Song?
    public var isOnline: Bool
    public var isThisDevice: Bool
    /// Online, playing a song, not controlling another device and not
    /// already controlled.
    public var canBeControlled: Bool
    /// Playback can move here: online, or offline less than eight hours.
    public var canContinueHere: Bool

    public init(
        device: CoordinationDevice,
        snapshot: CoordinationDeviceSnapshot? = nil,
        song: Song? = nil,
        isOnline: Bool = false,
        isThisDevice: Bool = false,
        canBeControlled: Bool = false,
        canContinueHere: Bool = false
    ) {
        self.device = device
        self.snapshot = snapshot
        self.song = song
        self.isOnline = isOnline
        self.isThisDevice = isThisDevice
        self.canBeControlled = canBeControlled
        self.canContinueHere = canContinueHere
    }

    public var id: String { device.id }
}

/// Devices grouped as in the web device panel.
public struct DeviceGroups: Equatable, Sendable {
    public var thisDevice: DevicePlaybackSummary?
    /// Online devices playing a song.
    public var live: [DevicePlaybackSummary]
    /// Offline devices whose snapshot is less than eight hours old.
    public var offlineSnapshots: [DevicePlaybackSummary]
    /// Everything else, including devices controlling another device.
    public var hidden: [DevicePlaybackSummary]

    public init(
        thisDevice: DevicePlaybackSummary? = nil,
        live: [DevicePlaybackSummary] = [],
        offlineSnapshots: [DevicePlaybackSummary] = [],
        hidden: [DevicePlaybackSummary] = []
    ) {
        self.thisDevice = thisDevice
        self.live = live
        self.offlineSnapshots = offlineSnapshots
        self.hidden = hidden
    }

    public static let offlineExpiry: TimeInterval = 8 * 60 * 60
}

/// Progress of moving playback to this device.
public enum HandoffStatus: Equatable, Sendable {
    case idle
    case inProgress(deviceName: String)
    case failed(code: String)
}

/// Cross-device state for the UI: connection, devices, remote control and
/// handoff. While controlling a device it is the player's
/// `RemotePlaybackSource`.
@MainActor
@Perceptible
public final class CoordinationStore: RemotePlaybackSource {
    public private(set) var state = CoordinationState()
    public private(set) var groups = DeviceGroups()
    public private(set) var handoffStatus = HandoffStatus.idle
    public private(set) var remoteNowPlaying: RemoteNowPlaying? {
        didSet {
            guard coreCoordination != nil, oldValue != remoteNowPlaying else { return }
            remoteSystemMedia.update(remoteNowPlaying) { [weak self] id, command in
                guard let self, remoteNowPlaying?.deviceId == id else { return }
                do { try await send(command) }
                catch { if !Task.isCancelled { toasts?.show(error: error) } }
            }
        }
    }

    @PerceptionIgnored public let service: CoordinationService
    @PerceptionIgnored public let repository: LibraryRepository
    @PerceptionIgnored public weak var toasts: ToastCenter?
    @PerceptionIgnored var coreCoordination: (@Sendable () async throws -> CoordinationClient)?
    @PerceptionIgnored var corePlayback: (@Sendable () async throws -> PlaybackClient)?
    @PerceptionIgnored var coreSession: (@Sendable () async throws -> SessionClient)?
    @PerceptionIgnored var importLegacyConfig: (@MainActor (AccountScope) async throws -> CoordinationConnectInput?)?
    @PerceptionIgnored private var coreConfigKey: String?
    @PerceptionIgnored private var coreControlTask: Task<Void, Never>?
    @PerceptionIgnored private var coreSnapshotTask: Task<Void, Never>?
    @PerceptionIgnored private var coreSnapshotRevision = 0
    @PerceptionIgnored private var coreClient: CoordinationClient?
    @PerceptionIgnored weak var player: PlayerStore?
    @PerceptionIgnored var preferences: PreferencesService?
    @PerceptionIgnored private var coreTasks: [Task<Void, Never>] = []
    @PerceptionIgnored private var coreConnectionTask: Task<Void, Never>?
    @PerceptionIgnored private var coreInput: CoordinationConnectInput?
    @PerceptionIgnored private var transactionId: String?
    @PerceptionIgnored private var rollbackSnapshot: PlaybackSnapshot?
    @PerceptionIgnored private var preparedSongs: [AonsokuCoreGenerated.QueueSong]?
    @PerceptionIgnored private var restoreRadio: (@MainActor () -> Void)?
    @PerceptionIgnored private lazy var remoteSystemMedia = RemoteSystemMediaProjection()


    @PerceptionIgnored private var observation: CoordinationObservation?
    @PerceptionIgnored private var songCache: [String: Song] = [:]
    @PerceptionIgnored private var rebuildGeneration = 0
    @PerceptionIgnored private var observationGeneration = 0

    public init(service: CoordinationService, repository: LibraryRepository) {
        self.service = service
        self.repository = repository
    }

    deinit {
        coreTasks.forEach { $0.cancel() }
        coreConnectionTask?.cancel()
        coreControlTask?.cancel()
        coreSnapshotTask?.cancel()
    }

    public var isRegistered: Bool { state.isRegistered }
    public var controlledDeviceId: String? { state.controlledDeviceId }

    /// Observes the service and connects when this device is registered.
    /// Call after sign-in.
    public func start() {
        guard observation == nil, coreTasks.isEmpty else { return }
        if let coreCoordination, let corePlayback {
            startCore(coordination: coreCoordination, playback: corePlayback)
            return
        }
        observationGeneration += 1
        let generation = observationGeneration
        observation = service.observe { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self,
                      self.observation != nil,
                      self.observationGeneration == generation else { return }
                self.handle(event)
            }
        }
        service.start()
    }

    /// Stops observing and disconnects (sign-out).
    public func stop() {
        observationGeneration += 1
        coreTasks.forEach { $0.cancel() }
        coreTasks.removeAll()
        coreConnectionTask?.cancel()
        coreConnectionTask = nil
        coreControlTask?.cancel()
        coreControlTask = nil
        coreSnapshotTask?.cancel()
        coreSnapshotTask = nil
        if let client = coreClient {
            coreConnectionTask = Task { try? await client.disconnect() }
        }
        coreClient = nil
        coreConfigKey = nil
        clearCoreHandoff()
        coreInput = nil
        observation?.cancel()
        observation = nil
        if coreCoordination == nil, controlledDeviceId != nil {
            service.endControlSession()
        }
        rebuildGeneration += 1
        songCache.removeAll()
        state = CoordinationState()
        groups = DeviceGroups()
        handoffStatus = .idle
        remoteNowPlaying = nil
        if coreCoordination == nil { service.disconnect() }
    }

    // MARK: Connection

    /// Registers this device with the coordination server and connects.
    public func connect(serverUrl: String, identityUrl: String, deviceName: String) async throws {
        if let coreCoordination {
            let input = CoordinationConnectInput(deviceName: deviceName, identityUrl: identityUrl,
                                                 platform: PlatformDevice.coordinationPlatform, serverUrl: serverUrl)
            let generation = observationGeneration
            let client = try await coreCoordination()
            let key = try await coordinationConfigKey()
            guard generation == observationGeneration else { throw CancellationError() }
            coreInput = input
            coreConfigKey = key
            try await client.connect(input)
            guard generation == observationGeneration else { throw CancellationError() }
            if let key { try preferences?.setJSON(input, for: key) }
            state.config = .init(serverUrl: serverUrl, identityUrl: identityUrl)
            return
        }
        let config = CoordinationConfig(serverUrl: serverUrl, identityUrl: identityUrl)
        service.saveConfig(config)
        try await service.connect(config: config, deviceName: deviceName)
    }

    public func disconnect() {
        stopControlling(showToast: false)
        // A handoff cannot finish once the connection is gone.
        handoffStatus = .idle
        if let coreCoordination {
            coreConnectionTask?.cancel()
            let id = transactionId
            coreConnectionTask = Task {
                guard let client = try? await coreCoordination(), !Task.isCancelled else { return }
                if let id { try? await client.cancelHandoff(.init(transactionId: id)) }
                try? await client.disconnect()
            }
            return
        }
        service.disconnect()
    }

    public func reconnect() async {
        if let coreCoordination, let coreInput {
            await coreConnectionTask?.value
            try? await coreCoordination().connect(coreInput)
            return
        }
        if coreCoordination == nil { await service.reconnect() }
    }
    /// Unregisters this device and clears its tokens.
    public func forgetDevice() async {
        stopControlling(showToast: false)
        if let coreCoordination {
            do {
                try await coreCoordination().forgetDevice()
                forgetCoreConfig()
            } catch { toasts?.show(error: error) }
            return
        }
        await service.forgetCurrentDevice()
    }
    /// Deletes the coordination account and all its devices.
    public func deleteAccount() async throws {
        stopControlling(showToast: false)
        if let coreCoordination {
            try await coreCoordination().deleteAccount()
            forgetCoreConfig()
            return
        }
        try await service.deleteAccount()
    }

    // MARK: Devices

    public func refreshDevices() async throws {
        if let coreCoordination {
            try await coreCoordination().refreshDevices()
            state.lastSyncAt = Date()
            return
        }
        try await service.refreshDevices()
        service.requestSnapshots()
    }

    public func rename(deviceId: String, name: String) async throws {
        if let coreCoordination {
            try await coreCoordination().renameDevice(.init(deviceId: deviceId, rpcName: name))
            return
        }
        try await service.renameDevice(id: deviceId, name: name)
    }

    public func revoke(deviceId: String) async throws {
        if let coreCoordination {
            try await coreCoordination().revokeDevice(.init(deviceId: deviceId))
            if deviceId == state.deviceId { forgetCoreConfig() }
            return
        }
        try await service.revokeDevice(id: deviceId)
    }

    // MARK: Remote control

    /// Controls `deviceId`; the player then projects its playback.
    public func control(deviceId: String) {
        guard deviceId != state.deviceId,
              let device = state.devices.first(where: { $0.id == deviceId }),
              device.revokedAt == nil,
              state.deviceSnapshots[deviceId]?.isOnline == true else { return }
        if coreCoordination != nil {
            var next = state
            next.controlledDeviceId = deviceId
            apply(next)
            sendCoreControl(deviceId)
        } else {
            if controlledDeviceId != nil { service.endControlSession() }
            service.beginControlSession(targetDeviceId: deviceId)
            service.requestSnapshots()
        }
        toasts?.success(
            "settings.crossDevice.toast.remoteControlSuccess",
            ["name": device.name]
        )
    }

    public func stopControlling() {
        stopControlling(showToast: true)
    }

    public func send(_ command: CoordinationRemoteCommand) async throws {
        if let coreCoordination {
            guard let id = controlledDeviceId, let snapshot = state.deviceSnapshots[id], snapshot.isOnline else {
                throw CoordinationError(code: "not_connected", reason: "The controlled device is offline")
            }
            await coreControlTask?.value
            try Task.checkCancellation()
            guard controlledDeviceId == id else { throw CancellationError() }
            try await coreCoordination().sendCommand(.init(command: command.coreCommand,
                expectedGeneration: Int64(snapshot.generation), targetDeviceId: id))
            return
        }
        let result = try await service.sendActiveControlCommand(command)
        try Self.requireSuccessfulCommand(result)
    }

    static func requireSuccessfulCommand(_ result: CoordinationCommandResult) throws {
        guard case let .error(code, reason) = result else { return }
        throw CoordinationError(code: code, reason: reason)
    }

    // MARK: Handoff

    /// Moves `deviceId`'s playback to this device.
    public func continueHere(from deviceId: String) async {
        let deviceName = state.devices.first(where: { $0.id == deviceId })?.name ?? ""
        handoffStatus = .inProgress(deviceName: deviceName)
        toasts?.show(.key("settings.crossDevice.toast.preparingRelay"))
        do {
            if let coreCoordination {
                guard let snapshot = state.deviceSnapshots[deviceId] else {
                    throw CoordinationError(code: "not_found", reason: "No playback snapshot")
                }
                try await coreCoordination().requestHandoff(.init(expectedGeneration: Int64(snapshot.generation),
                    expectedSnapshotRevision: Int64(snapshot.snapshotRevision), sourceDeviceId: deviceId))
            } else {
                try service.requestHandoffCandidateFromCache(sourceDeviceId: deviceId)
            }
        } catch {
            let code = (error as? CoordinationError)?.code ?? error.localizedDescription
            handoffStatus = .failed(code: code)
            toasts?.show(
                .key("settings.crossDevice.toast.relayFailed", ["code": code]),
                style: .error
            )
        }
    }

    // MARK: - Projection

    func handle(_ event: CoordinationEvent) {
        switch event {
        case let .stateChanged(state):
            apply(state)
        case .handoffCommitted:
            handoffStatus = .idle
            toasts?.success("settings.crossDevice.toast.relaySuccess")
        case let .handoffFailed(_, code):
            handoffStatus = .failed(code: code)
            toasts?.show(
                .key("settings.crossDevice.toast.relayFailed", ["code": code]),
                style: .error
            )
        case let .sessionSuperseded(_, transferredToDevice):
            let deviceName = transferredToDevice.flatMap { id in
                state.devices.first(where: { $0.id == id })?.name
            } ?? ""
            toasts?.show(
                .key(
                    "settings.crossDevice.toast.sessionSuperseded",
                    ["deviceName": deviceName]
                )
            )
        case .remoteCommandExecuted, .capabilityDisabled, .error:
            break
        }
    }

    private func apply(_ newState: CoordinationState) {
        state = newState
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let ids = Set(newState.deviceSnapshots.values.map(\.snapshot.songId))
            .union(newState.deviceSnapshots.values.flatMap(\.snapshot.contextQueue))
            .union(newState.deviceSnapshots.values.flatMap(\.snapshot.userQueue))
        rebuildGroups(state: newState, generation: generation)

        let unresolved = ids.filter { songCache[$0] == nil }
        guard !unresolved.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let songs = (try? await repository.songs(ids: Array(unresolved))) ?? []
            guard rebuildGeneration == generation else { return }
            for song in songs { songCache[song.id] = song }
            rebuildGroups(state: state, generation: generation)
        }
    }

    private func rebuildGroups(state: CoordinationState, generation: Int) {
        guard generation == rebuildGeneration else { return }
        var devices = state.devices
        if let deviceId = state.deviceId,
           !devices.contains(where: { $0.id == deviceId }) {
            devices.insert(CoordinationDevice(
                id: deviceId,
                name: "This device",
                platform: PlatformDevice.coordinationPlatform
            ), at: 0)
        }

        var result = DeviceGroups()
        let now = Date().timeIntervalSince1970
        for device in devices {
            let snapshot = state.deviceSnapshots[device.id]
            let isThisDevice = device.id == state.deviceId
            let isOnline = snapshot?.isOnline ?? false
            let hasSong = !(snapshot?.snapshot.songId.isEmpty ?? true)
            let isFreshOffline = snapshot.map {
                !$0.isOnline && now - $0.lastConfirmedAt < DeviceGroups.offlineExpiry
            } ?? false
            let isControllingOthers = device.isControlling
            let summary = DevicePlaybackSummary(
                device: device,
                snapshot: snapshot,
                song: snapshot.flatMap { songCache[$0.snapshot.songId] },
                isOnline: isOnline,
                isThisDevice: isThisDevice,
                canBeControlled: !isThisDevice && isOnline && hasSong
                    && !isControllingOthers && state.controlledDeviceId != device.id,
                canContinueHere: !isThisDevice && hasSong && !isControllingOthers
                    && (isOnline || isFreshOffline)
            )
            if isThisDevice {
                result.thisDevice = summary
            } else if isControllingOthers {
                result.hidden.append(summary)
            } else if isOnline && hasSong {
                result.live.append(summary)
            } else if hasSong && isFreshOffline {
                result.offlineSnapshots.append(summary)
            } else {
                result.hidden.append(summary)
            }
        }
        groups = result
        rebuildRemoteProjection(state: state)
    }

    private func rebuildRemoteProjection(state: CoordinationState) {
        guard let deviceId = state.controlledDeviceId else {
            remoteNowPlaying = nil
            return
        }
        let device = state.devices.first(where: { $0.id == deviceId })
        guard let device, !device.isRevoked,
              let projection = state.deviceSnapshots[deviceId], projection.isOnline else {
            stopControlling(showToast: true)
            return
        }

        let snapshot = projection.snapshot
        let uptime = ProcessInfo.processInfo.systemUptime
        let elapsedSinceSample = max(0, Date().timeIntervalSince1970 - snapshot.sampledAt)
        let sampledAt = max(0, uptime - elapsedSinceSample)
        remoteNowPlaying = RemoteNowPlaying(
            deviceId: deviceId,
            deviceName: device.name,
            song: songCache[snapshot.songId],
            queue: playerQueue(from: snapshot),
            isPlaying: snapshot.isPlaying,
            clock: PlaybackClock(
                position: snapshot.progressSeconds,
                duration: snapshot.durationSeconds,
                // A device that waits for audio stands still until it reports.
                rate: snapshot.isPlaying && !snapshot.isWaiting ? 1 : 0,
                sampledAt: sampledAt
            ),
            isShuffleActive: snapshot.shuffle,
            repeatMode: AudioRepeatMode(rawValue: snapshot.repeatMode.rawValue) ?? .off,
            volume: snapshot.volume
        )
    }

    private func playerQueue(from snapshot: CoordinationPlaybackSnapshot) -> PlayerQueue {
        func entry(_ id: String, tier: QueueTier, index: Int) -> QueueEntry {
            QueueEntry(
                song: songCache[id] ?? Song(id: id, title: id),
                tier: tier,
                index: index
            )
        }
        let contextIndex = min(
            max(snapshot.contextIndex ?? 0, 0),
            max(0, snapshot.contextQueue.count - 1)
        )
        let historyEnd = min(
            snapshot.contextQueue.count,
            contextIndex + (snapshot.inUserQueue ? 1 : 0)
        )
        let history = snapshot.contextQueue.prefix(historyEnd).enumerated().map {
            entry($0.element, tier: .context, index: $0.offset)
        }
        let current: QueueEntry? = if snapshot.inUserQueue,
                                      let id = snapshot.userQueue.first {
            entry(id, tier: .user, index: 0)
        } else if snapshot.contextQueue.indices.contains(contextIndex) {
            entry(snapshot.contextQueue[contextIndex], tier: .context, index: contextIndex)
        } else {
            nil
        }
        let hiddenUserCount = snapshot.inUserQueue ? 1 : 0
        let userQueue = snapshot.userQueue.dropFirst(hiddenUserCount).enumerated().map {
            entry($0.element, tier: .user, index: $0.offset + hiddenUserCount)
        }
        let upNext = snapshot.contextQueue.dropFirst(contextIndex + 1).enumerated().map {
            entry($0.element, tier: .context, index: $0.offset + contextIndex + 1)
        }
        return PlayerQueue(
            history: history,
            current: current,
            userQueue: userQueue,
            upNext: upNext,
            source: QueueSource(encoded: snapshot.sourceId),
            sourceName: snapshot.sourceName
        )
    }

    private func stopControlling(showToast: Bool) {
        guard controlledDeviceId != nil || remoteNowPlaying != nil else { return }
        state.controlledDeviceId = nil
        if coreCoordination == nil { service.endControlSession() } else { sendCoreControl(nil) }
        remoteNowPlaying = nil
        if showToast {
            toasts?.show(.key("settings.crossDevice.toast.exitRemoteControl"))
        }
    }
}

extension CoordinationStore {
    private func startCore(
        coordination: @escaping @Sendable () async throws -> CoordinationClient,
        playback: @escaping @Sendable () async throws -> PlaybackClient
    ) {
        observationGeneration += 1
        coreTasks = [
            Task { [weak self] in
                do {
                    let client = try await coordination()
                    for try await value in client.watchState() {
                        guard !Task.isCancelled, let self else { break }
                        applyCoreCoordination(value)
                    }
                } catch {
                    if !Task.isCancelled { self?.toasts?.show(error: error) }
                }
            },
            Task { [weak self] in
                do {
                    let coordination = try await coordination()
                    let playback = try await playback()
                    let events = coordination.watchEvents()
                    if let self { try await self.restoreCoreCoordination(on: coordination) }
                    for try await event in events {
                        guard !Task.isCancelled, let self else { break }
                        await handleCoreEvent(event, coordination: coordination, playback: playback)
                    }
                } catch {
                    if !Task.isCancelled { self?.toasts?.show(error: error) }
                }
            },
            Task { [weak self] in
                do {
                    let coordination = try await coordination()
                    let playback = try await playback()
                    for try await value in playback.watchState() {
                        guard !Task.isCancelled, let self else { break }
                        await updateCoreSnapshot(
                            coordination: coordination, playback: playback, hasSong: value.currentSong != nil
                        )
                    }
                } catch {
                    if !Task.isCancelled { self?.toasts?.show(error: error) }
                }
            },
        ]
    }

    private func applyCoreCoordination(_ value: AonsokuCoreGenerated.CoordinationState) {
        let devices = value.devices.map {
            CoordinationDevice(id: $0.id, name: $0.rpcName, platform: $0.platform, clientVersion: $0.clientVersion,
                capabilities: Int($0.capabilities), createdAt: $0.createdAt, lastOnlineAt: $0.lastOnlineAt,
                revokedAt: $0.revokedAt, historySyncCursor: Int($0.historySyncCursor),
                legacyHistoryImported: $0.legacyHistoryImported, isControlling: $0.isControlling ?? false)
        }
        let projections = value.deviceSnapshots.mapValues {
            CoordinationDeviceSnapshot(deviceId: $0.deviceId, snapshot: .init(core: $0.snapshot),
                isOnline: $0.isOnline, generation: Int($0.generation), snapshotRevision: Int($0.snapshotRevision),
                serverTime: Date().timeIntervalSince1970, lastConfirmedAt: $0.lastConfirmedAt)
        }
        let previous = state
        let config = coreInput.flatMap { input in
            input.identityUrl.map { CoordinationConfig(serverUrl: input.serverUrl, identityUrl: $0) }
        }
        let connected = value.connectionState == .connected
        apply(.init(connectionState: .init(rawValue: value.connectionState.rawValue) ?? .disconnected,
            config: config, deviceId: value.deviceId, accountId: value.accountId, devices: devices,
            deviceSnapshots: projections, controlledDeviceId: connected ? previous.controlledDeviceId : nil,
            lastSyncAt: devices != previous.devices ? Date() : previous.lastSyncAt,
            lastError: value.lastError.map { CoordinationError(code: $0.rawValue, reason: $0.rawValue) }))
        if connected, !previous.isConnected, let corePlayback, let coreCoordination {
            coreSnapshotTask?.cancel()
            coreSnapshotTask = Task { [weak self] in
                guard let self, let playback = try? await corePlayback(),
                      let coordination = try? await coreCoordination() else { return }
                await updateCoreSnapshot(coordination: coordination, playback: playback)
            }
        }
    }

    private func updateCoreSnapshot(
        coordination: CoordinationClient, playback: PlaybackClient, hasSong: Bool? = nil
    ) async {
        guard !Task.isCancelled else { return }
        coreSnapshotRevision += 1
        let revision = coreSnapshotRevision
        if hasSong == false || player?.radio != nil {
            try? await coordination.withdrawSnapshot()
            return
        }
        guard state.isConnected, transactionId == nil else { return }
        do {
            let snapshot = try await playback.exportHandoffSnapshot()
            // The connection and playback observers can overlap while exporting.
            guard revision == coreSnapshotRevision, !Task.isCancelled, transactionId == nil else { return }
            if let snapshot, player?.radio == nil {
                try await coordination.publishSnapshot(snapshot)
            } else if hasSong == nil || player?.radio != nil {
                try await coordination.withdrawSnapshot()
            }
        } catch {
            // A handoff or reconnect can reject a concurrent publication.
        }
    }

    private func handleCoreEvent(_ event: AonsokuCoreGenerated.CoordinationEvent,
                                 coordination: CoordinationClient, playback: PlaybackClient) async {
        switch event {
        case .remoteCommand(let command, let messageId, _):
            var succeeded = false
            do {
                guard let player else { throw CoreHostFailure(.other) }
                try await player.executeCoreRemote(command, playback: playback)
                succeeded = true
            } catch {}
            if !Task.isCancelled {
                try? await coordination.acknowledgeCommand(.init(messageId: messageId, succeeded: succeeded))
            }
        case .handoffPrepared(_, let role, let snapshot, let id):
            transactionId = id
            do {
                rollbackSnapshot = try await playback.exportHandoffSnapshot()
                if role == .source {
                    try await playback.pause()
                    guard let relinquished = try await playback.exportHandoffSnapshot() else { throw CoreHostFailure(.other) }
                    try await coordination.relinquish(.init(snapshot: relinquished, transactionId: id))
                } else {
                    guard let player else { throw CoreHostFailure(.other) }
                    let songs = try await player.coreSongs(ids: snapshot.songIds)
                    try Task.checkCancellation()
                    restoreRadio = player.beginCoreSongPlayback()
                    preparedSongs = songs
                    try await playback.applyHandoffSnapshot(.init(prepare: true, snapshot: snapshot, songs: songs))
                    try Task.checkCancellation()
                    guard transactionId == id else { return }
                    try await coordination.targetReady(.init(autoplay: snapshot.isPlaying, transactionId: id))
                }
            } catch {
                if !Task.isCancelled {
                    if preparedSongs != nil { await rollbackCoreHandoff(id: id, playback: playback) }
                    try? await coordination.cancelHandoff(.init(transactionId: id))
                }
            }
        case .handoffCommitted(let autoplay, let generation, let snapshot, let id):
            do {
                guard let player else { throw CoreHostFailure(.other) }
                if transactionId == nil {
                    transactionId = id
                    rollbackSnapshot = try await playback.exportHandoffSnapshot()
                }
                guard transactionId == id else { return }
                let songs: [AonsokuCoreGenerated.QueueSong]
                if let preparedSongs, Set(snapshot.songIds).isSubset(of: Set(preparedSongs.map(\.id))) {
                    songs = preparedSongs
                } else {
                    songs = try await player.coreSongs(ids: snapshot.songIds)
                }
                try Task.checkCancellation()
                let previousRadio = player.beginCoreSongPlayback()
                if let previousRadio { restoreRadio = previousRadio }
                preparedSongs = songs
                try await playback.applyCommittedHandoffSnapshot(.init(autoplay: autoplay, generation: generation,
                    snapshot: snapshot, songs: songs))
                stopControlling(showToast: false)
                handle(.handoffCommitted(transactionId: id, snapshot: .init(core: snapshot), newGeneration: Int(generation)))
            } catch {
                if !Task.isCancelled {
                    await rollbackCoreHandoff(id: id, playback: playback)
                    handle(.handoffFailed(transactionId: id, code: error.localizedDescription))
                }
            }
            clearCoreHandoff()
        case .handoffFailed(let code, let snapshot, let id):
            if let activeId = id ?? transactionId {
                await rollbackCoreHandoff(id: activeId, playback: playback, fallback: snapshot)
            }
            guard !Task.isCancelled else { return }
            handle(.handoffFailed(transactionId: id, code: code.rawValue))
        case .sessionSuperseded(let generation, let device):
            clearCoreHandoff()
            handle(.sessionSuperseded(supersededGeneration: Int(generation), transferredToDevice: device))
        case .deviceRevoked:
            clearCoreHandoff()
            forgetCoreConfig()
            stopControlling(showToast: false)
        }
    }

    private func rollbackCoreHandoff(id: String, playback: PlaybackClient, fallback: PlaybackSnapshot? = nil) async {
        guard transactionId == id, !Task.isCancelled else { return }
        let snapshot = rollbackSnapshot ?? (preparedSongs == nil ? fallback : nil)
        let restoreRadio = self.restoreRadio
        let reset = preparedSongs != nil
        clearCoreHandoff()
        do {
            if let snapshot, restoreRadio == nil, let player {
                let songs = try await player.coreSongs(ids: snapshot.songIds)
                try await playback.applyHandoffSnapshot(.init(snapshot: snapshot, songs: songs))
            } else if reset {
                try await playback.clear()
            }
        } catch {
            guard reset, (try? await playback.clear()) != nil else { return }
        }
        if !Task.isCancelled { restoreRadio?() }
    }

    private func coreAccount() async throws -> AccountScope? {
        guard let coreSession, case .signedIn(let session) = try await coreSession().getState() else { return nil }
        return session.account
    }

    private func coordinationConfigKey() async throws -> String? {
        try await coreAccount().map(Self.configKey(for:))
    }

    private static func configKey(for account: AccountScope) throws -> String {
        let data = try JSONEncoder().encode([account.primaryServerUrl, account.username])
        return "coordination.core-config.v1." + data.base64EncodedString()
    }

    private func restoreCoreCoordination(on client: CoordinationClient) async throws {
        let account = try await coreAccount()
        try Task.checkCancellation()
        coreClient = client
        guard let account, coreInput == nil else { return }
        let key = try Self.configKey(for: account)
        let input: CoordinationConnectInput?
        if let saved = preferences?.getJSON(key, as: CoordinationConnectInput.self) {
            input = saved
        } else {
            input = try await importLegacyConfig?(account)
            if let input { try preferences?.setJSON(input, for: key) }
        }
        try Task.checkCancellation()
        if let input, coreInput == nil {
            coreConfigKey = key
            coreInput = input
            try await client.connect(input)
        }
    }

    private func forgetCoreConfig() {
        if let coreConfigKey { preferences?.remove(coreConfigKey) }
        coreInput = nil
        state.config = nil
    }

    private func sendCoreControl(_ deviceId: String?) {
        guard let coreClient else { return }
        let previous = coreControlTask
        let generation = observationGeneration
        coreControlTask = Task { [weak self] in
            await previous?.value
            guard self?.observationGeneration == generation, !Task.isCancelled else { return }
            do {
                try await coreClient.controlDevice(.init(targetDeviceId: deviceId))
            } catch {
                if deviceId != nil, self?.controlledDeviceId == deviceId {
                    self?.stopControlling(showToast: false)
                    self?.toasts?.show(error: error)
                }
            }
        }
    }

    private func clearCoreHandoff() {
        transactionId = nil
        rollbackSnapshot = nil
        preparedSongs = nil
        restoreRadio = nil
    }
}

private extension PlaybackSnapshot {
    var songIds: [String] { Array(Set([songId] + contextQueue + userQueue + restorePrevious)).sorted() }
}

private extension CoordinationPlaybackSnapshot {
    init(core: PlaybackSnapshot) {
        self.init(sessionId: core.sessionId, logicalPlaybackSessionId: core.logicalPlaybackSessionId,
            mediaKind: core.mediaKind.rawValue, songId: core.songId, progressSeconds: core.progressSeconds,
            durationSeconds: core.durationSeconds, isPlaying: core.isPlaying,
            isWaiting: core.isPlaying && core.isWaiting == true, sampledAt: core.sampledAt,
            contextQueue: core.contextQueue, contextIndex: core.contextIndex.map(Int.init), sourceId: core.sourceId,
            sourceName: core.sourceName, userQueue: core.userQueue, inUserQueue: core.inUserQueue,
            restorePrevious: core.restorePrevious, shuffle: core.shuffle,
            repeatMode: .init(rawValue: core.rpcRepeat.rawValue) ?? .off, volume: core.volume,
            accumulatedPlaySeconds: core.accumulatedPlaySeconds, historyWritten: core.historyWritten,
            nowPlayingSent: core.nowPlayingSent, scrobbleSent: core.scrobbleSent)
    }
}

private extension CoordinationRemoteCommand {
    var coreCommand: RemoteCommand {
        switch self {
        case .play: .play
        case .pause: .pause
        case .togglePlayPause: .togglePlayPause
        case .next: .next
        case .previous: .previous
        case .seek(let seconds): .seek(seconds: seconds)
        case .setVolume(let volume): .setVolume(volume: volume)
        case .setShuffle(let enabled): .setShuffle(enabled: enabled)
        case .setRepeat(let mode): .setRepeat(mode: .init(rawValue: mode.rawValue) ?? .off)
        case .toggleLike: .toggleLike
        case .playSong(let id): .playSong(songId: id)
        case .playAlbum(let id, let index, let shuffle): .playAlbum(albumId: id, index: index.map(Int64.init), shuffle: shuffle)
        case .playPlaylist(let id, let index, let shuffle): .playPlaylist(index: index.map(Int64.init), playlistId: id, shuffle: shuffle)
        case .addToQueueNext(let ids): .addToQueueNext(songIds: ids)
        case .addToQueueLast(let ids): .addToQueueLast(songIds: ids)
        case .removeFromQueue(let ids): .removeFromQueue(songIds: ids)
        case .reorderQueue(let from, let to): .reorderQueue(from: Int64(from), to: Int64(to))
        case .clearQueue: .clearQueue
        case .playAtIndex(let ids, let index): .playAtIndex(index: Int64(index), songIds: ids)
        }
    }
}

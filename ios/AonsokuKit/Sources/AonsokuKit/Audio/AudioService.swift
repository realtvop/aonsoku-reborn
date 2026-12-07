import AonsokuCoreGenerated
import AVFoundation
import Foundation

public final class AudioService: NSObject, @unchecked Sendable {
    public typealias EventHandler = @Sendable (AudioServiceEvent) -> Void
    typealias PlayerFactory = (AVPlayerItem) -> AVPlayer
    typealias PlayerItemFactory = (URL) -> AVPlayerItem

    private struct PreparedQueueItem {
        let song: QueueSong
        let url: URL
        let kind: String
        let item: AVPlayerItem
    }

    private struct PlaybackSeek {
        let id = UUID()
        let time: CMTime
        let positionBeforeReload: Double?
        let completion: (() -> Void)?
    }

    private struct QueueStartSeek {
        let id = UUID()
        let time: CMTime
        let completion: @Sendable (Bool) -> Void
    }

    private let audioSession: PlaybackAudioSession
    let usesCorePlayback: Bool
    @MainActor weak var corePlayerStore: PlayerStore?
    @MainActor weak var coreAudioPlayer: PlatformCoreAudioPlayer?
    private var coreNowPlaying: HostNowPlayingInfo?
    private weak var coreMediaSession: (any SystemMediaSession)?
    private let volumeControl: OutputVolumeControlling
    let carPlayLibrary: CarPlayLibraryProvider
    private let carPlaySelectionLock = NSLock()
    private var carPlayGeneration = 0
    private var carPlaySelectionGeneration: Int {
        get { carPlaySelectionLock.lock(); defer { carPlaySelectionLock.unlock() }; return carPlayGeneration }
        set { carPlaySelectionLock.lock(); defer { carPlaySelectionLock.unlock() }; carPlayGeneration = newValue }
    }
    private var carPlaySelectionTask: Task<Void, Never>?
    private var carPlaySelectionTimeout: DispatchWorkItem?
    private var carPlaySelectionCompletion: ((Result<Void, Error>) -> Void)?
    private var queueRevision = 0
    private let databaseManager: DatabaseManager
    private let queueEngine: NativeQueueEngine
    private let sourceResolver: NativeSourceResolver
    private let storage: StorageLayout
    private let downloadManager: NativeDownloadManager
    private let scrobbleBuffer: NativeScrobbleBuffer
    private let scrobbleSubmitter: NativeScrobbleSubmitter
    private let recoveryController: PlaybackRecoveryController
    private let playerFactory: PlayerFactory
    private let playerItemFactory: PlayerItemFactory
    private let stateQueue = DispatchQueue(
        label: "com.aonsoku.AudioService.state",
        qos: .userInitiated
    )
    private let remoteCommandQueue = DispatchQueue(
        label: "com.aonsoku.AudioService.remote-commands",
        qos: .userInitiated
    )
    private let remoteCommandGenerationLock = NSLock()
    private let listenerQueue = DispatchQueue(
        label: "com.aonsoku.AudioService.listeners"
    )
    private let persistence: PlaybackStatePersistence

    private var listeners: [UUID: EventHandler] = [:]
    private var stateListeners: [UUID: @Sendable (AudioPlaybackSnapshot) -> Void] = [:]
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var preparedQueueItem: PreparedQueueItem?
    private var currentQueueSong: QueueSong?
    private var lastSuggestedAlbum: String?
    private var preloadRevision = 0
    private var transitionStateSuppressionGeneration: Int?
    private var transitionLoadingWorkItem: DispatchWorkItem?
    private var isHandlingQueueEnd = false
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var pendingItemSeek: (() -> Void)?
    private var playbackSeek: PlaybackSeek?
    private var queueStartSeek: QueueStartSeek?
    private var timeControlObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var likelyToKeepUpObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var interruptionObservation: ObservationToken?
    private var routeObservation: ObservationToken?
    private var coverImageCachedObserver: NSObjectProtocol?
    private var interruptionResumePolicy = AudioInterruptionResumePolicy()
    private var bufferMismatchFirstSeen: Date?
    private var endOfStreamTracker = QueueEndOfStreamTracker()
    /// The periodic time observer follows the item's clock, which stands
    /// still while the player waits for data, so a wait looks for the end of
    /// the stream on a timer of its own. Main thread only.
    private var waitingCheckTimer: DispatchSourceTimer?
    private var isSeeking = false
    private let systemMedia: SystemMediaSession
    private var commandObservation: ObservationToken?
    /// What the system's Now Playing surface shows; nil while nothing is
    /// published. Main thread only.
    private var nowPlaying: SystemNowPlayingInfo?
    private let replayGainLock = NSLock()
    private var replayGainConfig: AudioReplayGainConfig?
    private var currentReplayGain: AudioReplayGain?
    private var metadata = AudioMetadata()
    private let artworkGeneration = LockScreenArtworkGeneration()
    private let artworkPreparationQueue = DispatchQueue(label: "com.aonsoku.artwork-preparation", qos: .utility)
    private var artworkPublishedStages: [String: Int] = [:]
    private let dynamicCoverRegistry = DynamicCoverRegistry<LockScreenArtworkAsset>()
    private var publishedArtworkSource: NowPlayingArtworkSource?
    private var artworkResourceObservers: [NSObjectProtocol] = []
    private var nowPlayingRevision = 0
    private var artworkTask: Task<Void, Never>?
    private let artworkClient: HTTPClient
    private var playbackState: AudioPlaybackSnapshot.State = .idle
    /// Remains true while an automatic load or recovery waits for audio.
    private var wantsPlayback = false
    /// Whether this device waits for audio, as the last buffering event or
    /// state change said. The app's clock stands still meanwhile, and so does
    /// the one Now Playing shows. Main thread only.
    private(set) var isWaitingForAudio = false
    private var currentRequestId: String?
    private var currentSource: AudioSource?
    private var currentSourceURL: URL?
    private var currentSourceKind: String?
    private var playbackGeneration = 0
    private var isRecoveryReload = false
    private var loadedDuration: Double?
    private var isQueueActive = false
    private var savedRestoreTime: Double?
    private var pausedResumePosition: CMTime?
    private var remoteProjection: AudioRemotePlaybackProjection?
    private var preparedHandoffBefore: (PlaybackPersistState, Bool)?
    private var handoffGeneration = 0
    private var backgroundCacheSongIds = Set<String>()
    private var cacheRepairAttemptedSongIds = Set<String>()
    private weak var rejectedCachedPlayerItem: AVPlayerItem?
    private var sleepTimer: Timer?
    private var sleepTimerEndDate: Date?
    private var sleepTimerMode = "duration"
    private var isInForeground = true
    private var started = false
    private var pendingRemoteCommands: [(
        command: AudioCommand,
        generation: Int,
        completion: (Bool) -> Void
    )] = []
    private var isExecutingRemoteCommand = false
    private var remoteCommandGeneration = 0

    public override convenience init() {
        self.init(databaseManager: .shared)
    }

    convenience init(usesCorePlayback: Bool) {
        self.init(databaseManager: .shared, usesCorePlayback: usesCorePlayback)
    }

    init(
        databaseManager: DatabaseManager,
        storage: StorageLayout = .current,
        queueEngine: NativeQueueEngine = NativeQueueEngine(),
        sourceResolver: NativeSourceResolver? = nil,
        downloadManager: NativeDownloadManager? = nil,
        scrobbleBuffer: NativeScrobbleBuffer = NativeScrobbleBuffer(),
        scrobbleSubmitter: NativeScrobbleSubmitter = NativeScrobbleSubmitter(),
        recoveryController: PlaybackRecoveryController = PlaybackRecoveryController(),
        playerItemFactory: @escaping PlayerItemFactory = { AVPlayerItem(url: $0) },
        playerFactory: @escaping PlayerFactory = { AVQueuePlayer(items: [$0]) },
        artworkClient: HTTPClient = NetworkService.shared.client(),
        audioSession: PlaybackAudioSession = PlatformAudio.makeSession(),
        volumeControl: OutputVolumeControlling = PlatformAudio.makeVolumeControl(),
        systemMedia: SystemMediaSession = PlatformSystemMedia.makeSession(),
        carPlayLibrary: CarPlayLibraryProvider? = nil,
        usesCorePlayback: Bool = false
    ) {
        let sourceResolver = sourceResolver ?? NativeSourceResolver(storage: storage)
        self.audioSession = audioSession
        self.usesCorePlayback = usesCorePlayback
        self.volumeControl = volumeControl
        self.systemMedia = systemMedia
        self.carPlayLibrary = carPlayLibrary ?? CarPlayLibraryProvider(db: databaseManager.dbPool,
            credentials: { KeychainManager.retrieve() }, cacheDirectories: sourceResolver.cacheDirectories,
            requiresCore: usesCorePlayback)
        self.databaseManager = databaseManager
        self.storage = storage
        self.queueEngine = queueEngine
        self.sourceResolver = sourceResolver
        self.downloadManager = downloadManager ?? NativeDownloadManager(storage: storage)
        self.scrobbleBuffer = scrobbleBuffer
        self.scrobbleSubmitter = scrobbleSubmitter
        self.recoveryController = recoveryController
        self.playerFactory = playerFactory
        self.playerItemFactory = playerItemFactory
        self.artworkClient = artworkClient
        self.persistence = PlaybackStatePersistence(
            repository: PlaybackStateRepository(db: databaseManager.dbPool)
        )
        super.init()
        queueEngine.delegate = self
        self.downloadManager.delegate = self
        recoveryController.delegate = self
    }

    deinit {
        artworkResourceObservers.forEach(NotificationCenter.default.removeObserver)
        teardown(deactivateSession: false)
    }

    /// - Parameter volumeHostView: iOS hosts the hidden system volume slider in
    ///   this view. macOS has no such slider and ignores it.
    public func start(volumeHostView: PlatformView? = nil) {
        if artworkResourceObservers.isEmpty {
            for name in [LockScreenArtworkSettings.changed, LockScreenArtworkModelManager.ready,
                         LockScreenArtworkDemand.changed, LockScreenArtworkRequests.changed,
                         LockScreenArtworkMotionPolicy.resourcesChanged,
                         SystemApplicationLifecycle.didBecomeActiveNotification] {
                artworkResourceObservers.append(NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: .main) { [weak self] _ in
                        guard let self else { return }
                        if !LockScreenArtworkSettings.shared.value.immersiveEnabled || !LockScreenArtworkMotionPolicy.shared.allowsPlayback,
                           var info = self.nowPlaying, !info.animatedArtwork.isEmpty {
                            info.animatedArtwork = [:]
                            self.applyNowPlayingPlaybackFields(to: &info)
                            self.publishNowPlaying(info)
                        }
                        self.updateNowPlayingInfo()
                    })
            }
        }
        dispatchMain { [weak self] in
            guard let self else { return }
            self.volumeControl.setHostView(volumeHostView)
            guard !self.started else { return }
            self.started = true
            self.downloadManager.restoreDownloads()
            do {
                try self.configureAudioSession()
            } catch {
                self.emitError(
                    code: "audio_session_failed",
                    message: error.localizedDescription
                )
            }
            if !self.usesCorePlayback {
                self.restorePlaybackState()
                self.setupPersistence()
            }
            self.registerAudioSessionObservers()
            self.registerRemoteCommands()
            self.observeSystemVolume()
            self.scrobbleSubmitter.submitPending(buffer: self.scrobbleBuffer)
        }
    }

    public func shutdown() {
        artworkResourceObservers.forEach(NotificationCenter.default.removeObserver)
        artworkResourceObservers.removeAll()
        dispatchMain { [weak self] in
            self?.cancelCarPlayRequests()
            self?.teardown(deactivateSession: true)
        }
    }

    private func teardown(deactivateSession: Bool) {
        started = false
        // An asynchronous save may start while the player is taken apart
        // below, after its item is removed and before the player is gone, and
        // would then read position zero over the one just saved. An explicit
        // shutdown saves now, before returning, and nothing saves after it.
        // A deinit cannot wait on the persistence queue, and has nothing left
        // to read the state from.
        if deactivateSession {
            persistence.finish()
        } else {
            persistence.flushNow()
        }
        persistence.stopProgressTracking()
        recoveryController.stopProgressMonitoring()
        unregisterRemoteCommands()
        removeAudioSessionObservers()
        volumeControl.stopObserving()
        sleepTimer?.invalidate()
        sleepTimer = nil
        clearPlayer(deactivateSession: deactivateSession)
        if deactivateSession { clearNowPlayingInfo() }
    }

    public func applicationDidEnterBackground() {
        isInForeground = false
        persistence.flushNow(wait: true)
        recoveryController.setBackground(true)
        scrobbleSubmitter.submitPending(buffer: scrobbleBuffer)
    }

    /// Saves the playback state and sends pending scrobbles while the app
    /// keeps running and drawing, as a Mac app does when another app comes
    /// to the front. Unlike entering the background, playback, recovery and
    /// the published state carry on as they are.
    public func applicationDidResignActive() {
        persistence.flushNow()
        scrobbleSubmitter.submitPending(buffer: scrobbleBuffer)
    }

    /// The machine is about to sleep and may never wake (a flat battery), so
    /// the playback state is written to disk before this returns and pending
    /// scrobbles are sent while the connection still works. Playback itself
    /// is not touched: the system stops the output, and `connectionMayHaveChanged()`
    /// deals with what sleep broke when the machine wakes.
    public func applicationWillSleep() {
        persistence.flushNow(wait: true)
        scrobbleSubmitter.submitPending(buffer: scrobbleBuffer)
    }

    /// The machine woke or the network moved to another interface, so the
    /// connections opened before may be dead without anything having failed
    /// yet. Stream recovery that is waiting for its backoff, or has an
    /// attempt under way, tries again at once, and scrobbles that could not
    /// be sent are retried. A stream that is playing normally, local files
    /// and playback that already failed are left alone: only the user's play
    /// starts the latter again.
    public func connectionMayHaveChanged() {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.recoveryController.connectionMayHaveChanged(
                generation: self.playbackGeneration
            )
            self.scrobbleSubmitter.submitPending(buffer: self.scrobbleBuffer)
        }
    }

    public func applicationWillEnterForeground() {
        isInForeground = true
        recoveryController.setBackground(false)
        start()
        dispatchMain { [weak self] in
            guard let self else { return }
            do {
                try self.configureAudioSession()
            } catch {
                self.emitError(
                    code: "audio_session_failed",
                    message: error.localizedDescription
                )
            }
            self.emitCurrentPlaybackState()
            self.emitProgress()
            self.emit(.systemVolumeChanged(self.volumeControl.volume))
            self.scrobbleSubmitter.submitPending(buffer: self.scrobbleBuffer)
        }
    }

    public func applicationWillTerminate() {
        persistence.flushNow(wait: true)
        shutdown()
    }

    @discardableResult
    public func handleEventsForBackgroundURLSession(
        identifier: String,
        completionHandler: @escaping () -> Void
    ) -> Bool {
        downloadManager.handleEvents(
            forBackgroundSession: identifier,
            completionHandler: completionHandler
        )
    }

    @discardableResult
    public func subscribe(_ handler: @escaping EventHandler) -> UUID {
        let token = UUID()
        listenerQueue.sync { listeners[token] = handler }
        return token
    }

    public func unsubscribe(_ token: UUID) {
        listenerQueue.sync { listeners[token] = nil }
    }

    public func observeState(
        _ handler: @escaping @Sendable (AudioPlaybackSnapshot) -> Void
    ) -> AudioStateSubscription {
        let token = UUID()
        listenerQueue.sync { stateListeners[token] = handler }
        dispatchMain { [weak self] in
            guard let self else { return }
            handler(self.playbackSnapshot())
        }
        return AudioStateSubscription { [weak self] in
            self?.listenerQueue.sync {
                self?.stateListeners[token] = nil
            }
        }
    }

    public func stateUpdates() -> AsyncStream<AudioPlaybackSnapshot> {
        AsyncStream { continuation in
            let subscription = observeState { snapshot in
                continuation.yield(snapshot)
            }
            continuation.onTermination = { _ in subscription.cancel() }
        }
    }

    public func load(_ request: AudioLoadRequest, completion: @escaping (Result<Void, AudioServiceError>) -> Void) {
        dispatchMain { [weak self] in
            guard let self else { return }
            do {
                let resolved = try self.resolve(request.source)
                try self.configureAudioSession()
                if request.autoplay { try self.activateAudioSession() }

                self.isQueueActive = false
                self.currentQueueSong = nil
                self.currentRequestId = request.requestId
                self.currentSource = request.source
                self.currentSourceURL = resolved.url
                self.currentSourceKind = resolved.kind
                self.metadata = request.metadata
                self.loadedDuration = request.metadata.duration
                self.installPlayer(
                    url: resolved.url,
                    kind: self.currentSourceKind,
                    songId: Self.songId(request.source),
                    queueSong: nil,
                    autoplay: request.autoplay
                )
                self.applyReplayGain(nil)
                // A paused load is watched once play() is called; without
                // progress it would be "recovered" into playing by itself.
                if request.autoplay {
                    self.recoveryController.startProgressMonitoring(
                        generation: self.playbackGeneration,
                        sourceKind: self.recoverySourceKind(),
                        currentTime: self.player?.currentTime() ?? .zero
                    )
                }
                self.emitPlaybackState(request.autoplay ? .loading : .paused, force: true)

                let startPlayback = { [weak self] in
                    guard let self else { return }
                    if request.autoplay, self.wantsPlayback {
                        self.player?.play()
                        self.persistence.startProgressTracking()
                    }
                    completion(.success(()))
                }
                if request.startTime > 0, let player = self.player {
                    self.seekWhenReady(
                        to: self.makeTime(request.startTime),
                        on: player,
                        generation: self.playbackGeneration
                    ) { finished in
                        if finished {
                            startPlayback()
                        } else {
                            self.emitPlaybackState(.failed, force: true)
                            completion(.failure(AudioServiceError(
                                code: "load_failed",
                                message: "Cannot seek to the requested start position."
                            )))
                        }
                    }
                } else {
                    startPlayback()
                }
            } catch let error as AudioServiceError {
                self.emitPlaybackState(.failed, force: true)
                self.emitError(code: error.code, message: error.message, requestId: request.requestId)
                completion(.failure(error))
            } catch {
                let serviceError = AudioServiceError(
                    code: "load_failed",
                    message: error.localizedDescription
                )
                self.emitPlaybackState(.failed, force: true)
                self.emitError(code: serviceError.code, message: serviceError.message, requestId: request.requestId)
                completion(.failure(serviceError))
            }
        }
    }

    public func play(completion: ((Result<Void, AudioServiceError>) -> Void)? = nil) {
        dispatchMain { [weak self] in
            guard let self else { return }
            do {
                try self.activateAudioSession()
                if self.playbackSeek != nil || self.queueStartSeek != nil {
                    self.wantsPlayback = true
                    self.emitPlaybackState(.loading)
                    completion?(.success(()))
                    return
                }
                let resumePosition = self.pausedResumePosition
                    ?? self.recoveryController.resumePosition
                    ?? self.makeTime(self.currentTime)
                let isResuming = self.pausedResumePosition != nil
                    || self.recoveryController.state == .gaveUp
                switch self.recoveryController.state {
                case .level1, .level2:
                    // Keep the saved resume position while an existing
                    // recovery is replacing/seeking the item.
                    completion?(.success(()))
                    return
                case .gaveUp:
                    self.recoveryController.reset()
                    self.isRecoveryReload = false
                case .idle:
                    break
                }
                self.wantsPlayback = true
                self.pausedResumePosition = nil
                let streamBufferWasLost = isResuming && self.currentSourceKind == "stream"
                    && (self.playerItem?.isPlaybackBufferEmpty == true
                        || self.playerItem?.loadedTimeRanges.isEmpty == true
                        || !self.isPositionWithinLoadedRanges(resumePosition.seconds))
                let resumePositionWasLost = isResuming && self.currentSourceKind != "radio"
                    && abs(self.currentTime - resumePosition.seconds) > 0.5
                let needsReload = self.player != nil
                    && (self.playerItem?.status == .failed
                        || streamBufferWasLost || resumePositionWasLost)
                if needsReload {
                    // Do not play an unusable item before its saved-position
                    // reload, or wait for another stall/status notification.
                    self.player?.pause()
                } else if self.player == nil,
                   self.isQueueActive,
                   let song = self.queueEngine.currentSong {
                    let resume = self.savedRestoreTime
                    self.queueEngine.clearRestoredFlag()
                    self.loadQueueSong(song, autoplay: true, startTime: resume)
                    completion?(.success(()))
                    return
                } else if self.isAtEnd, !isResuming {
                    self.player?.seek(to: .zero) { [weak self] _ in
                        self?.dispatchMain {
                            guard let self, self.wantsPlayback else { return }
                            self.player?.play()
                        }
                    }
                } else {
                    self.player?.play()
                }
                self.recoveryController.startProgressMonitoring(
                    generation: self.playbackGeneration,
                    sourceKind: self.recoverySourceKind(),
                    currentTime: needsReload
                        ? resumePosition
                        : (self.player?.currentTime() ?? .zero)
                )
                if needsReload {
                    self.recoveryController.triggerRecovery(
                        currentTime: resumePosition,
                        generation: self.playbackGeneration,
                        sourceKind: self.recoverySourceKind(),
                        requiresReload: true
                    )
                    self.emitPlaybackState(.loading, force: true)
                }
                if self.player != nil, self.player?.timeControlStatus != .playing {
                    self.emitPlaybackState(.loading, force: true)
                }
                self.persistence.startProgressTracking()
                completion?(.success(()))
            } catch {
                let serviceError = AudioServiceError(
                    code: "audio_session_failed",
                    message: error.localizedDescription
                )
                self.emitPlaybackState(.failed, force: true)
                self.emitError(code: serviceError.code, message: serviceError.message)
                completion?(.failure(serviceError))
            }
        }
    }

    public func pause() {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.wantsPlayback = false
            self.pausedResumePosition = self.recoveryController.resumePosition
                ?? self.makeTime(self.currentTime)
            self.cancelTransitionStateSuppression()
            self.recoveryController.reportUserPause()
            self.isRecoveryReload = false
            self.isSeeking = self.playbackSeek != nil
            self.bufferMismatchFirstSeen = nil
            self.endOfStreamTracker.reset()
            self.player?.pause()
            self.scrobbleBuffer.pauseTracking()
            self.persistence.flushNow()
            self.emitPlaybackState(.paused)
        }
    }

    public func stop() {
        cancelCarPlaySelection()
        dispatchMain { [weak self] in
            guard let self else { return }
            self.cancelPlaybackSeek()
            if self.queueStartSeek != nil {
                self.queueStartSeek = nil
                self.pendingItemSeek = nil
            }
            self.pausedResumePosition = nil
            self.cancelTransitionStateSuppression()
            self.player?.pause()
            self.recoveryController.reportUserPause()
            self.scrobbleBuffer.pauseTracking()
            if let player = self.player {
                self.isSeeking = true
                player.seek(to: .zero) { [weak self] _ in
                    guard let self else { return }
                    self.isSeeking = false
                    self.persistence.updateProgress(0)
                    self.emitProgress()
                    self.updateNowPlayingPlaybackInfo()
                }
            }
            self.persistence.flushNow()
            self.emitPlaybackState(.stopped, force: true)
            self.audioSession.deactivate()
        }
    }

    @MainActor
    func stopRadioForCorePlayback() {
        guard currentSourceKind == "radio" else { return }
        clearPlayer(deactivateSession: true)
        cancelSleepTimer()
        currentSource = nil
        currentSourceURL = nil
        currentSourceKind = nil
        metadata = AudioMetadata()
        loadedDuration = nil
        systemMedia.publish(nil, state: .stopped)
        emitPlaybackState(.stopped, force: true)
    }

    public func seek(to seconds: Double, completion: (() -> Void)? = nil) {
        dispatchMain { [weak self] in
            guard let self else { return }
            guard seconds.isFinite, let player = self.player, player.currentItem != nil else {
                completion?()
                return
            }
            let time = self.makeTime(seconds)
            if let startSeek = self.queueStartSeek {
                let seek = QueueStartSeek(time: time) { [weak self] finished in
                    startSeek.completion(finished)
                    if finished, let self {
                        if self.pausedResumePosition != nil {
                            self.pausedResumePosition = self.makeTime(self.currentTime)
                        }
                        self.publishSeekPosition()
                    }
                    completion?()
                }
                self.queueStartSeek = seek
                self.seekToQueueStartPosition(seek, on: player)
            } else {
                self.startPlaybackSeek(to: time, on: player, completion: completion)
            }
        }
    }

    private func startPlaybackSeek(
        to time: CMTime,
        on player: AVPlayer,
        replacingItem replacement: AVPlayerItem? = nil,
        completion: (() -> Void)? = nil
    ) {
        let positionBeforeReload = replacement == nil ? playbackSeek?.positionBeforeReload : currentTime
        cancelPlaybackSeek()
        let seek = PlaybackSeek(time: time, positionBeforeReload: positionBeforeReload, completion: completion)
        playbackSeek = seek
        recoveryController.stopProgressMonitoring()
        recoveryController.reportUserSeek()
        isRecoveryReload = false
        isSeeking = true
        bufferMismatchFirstSeen = nil
        endOfStreamTracker.reset()

        if let replacement {
            player.pause()
            invalidateNextItemPreload(removeFromQueue: true)
            removePlayerObservers()
            guard replaceCurrentItem(replacement, on: player) else {
                finishPlaybackSeek(id: seek.id, on: player, finished: false)
                return
            }
            playerItem = replacement
            observe(item: replacement, player: player, generation: playbackGeneration)
            scheduleNextItemPreload()
        }

        emit(.playbackClockChanged)
        let id = seek.id
        seekWhenReady(to: time, on: player, generation: playbackGeneration, isCurrent: { [weak self] in
            self?.playbackSeek?.id == id
        }) { [weak self, weak player] finished in
            guard let player else { return }
            self?.finishPlaybackSeek(id: id, on: player, finished: finished)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak player] in
            guard let self, let player, self.playbackSeek?.id == id else { return }
            player.currentItem?.cancelPendingSeeks()
            self.finishPlaybackSeek(id: id, on: player, finished: false)
        }
    }

    private func finishPlaybackSeek(id: UUID, on player: AVPlayer, finished: Bool) {
        guard let seek = playbackSeek, seek.id == id else { return }
        playbackSeek = nil
        pendingItemSeek = nil
        isSeeking = false
        let actualTime = currentTime
        let reloadMissedTarget = seek.positionBeforeReload != nil
            && (!finished || abs(actualTime - seek.time.seconds) > 0.5)
        if reloadMissedTarget {
            if wantsPlayback {
                isRecoveryReload = true
                recoveryController.triggerRecovery(
                    currentTime: seek.time,
                    generation: playbackGeneration,
                    sourceKind: recoverySourceKind(),
                    requiresReload: true
                )
            } else {
                pausedResumePosition = seek.time
            }
        } else {
            if pausedResumePosition != nil { pausedResumePosition = makeTime(actualTime) }
            if wantsPlayback {
                player.play()
                recoveryController.startProgressMonitoring(
                    generation: playbackGeneration,
                    sourceKind: recoverySourceKind(),
                    currentTime: player.currentTime()
                )
                persistence.startProgressTracking()
            }
        }
        publishSeekPosition()
        seek.completion?()
    }

    private func publishSeekPosition() {
        persistence.updateProgress(currentTime)
        persistence.flushNow()
        emit(.playbackClockChanged)
        emitProgress()
        updateNowPlayingPlaybackInfo()
    }

    private func cancelPlaybackSeek() {
        guard let seek = playbackSeek else { return }
        playbackSeek = nil
        pendingItemSeek = nil
        isSeeking = false
        if let completion = seek.completion { DispatchQueue.main.async(execute: completion) }
    }

    public func setRepeatMode(_ mode: AudioRepeatMode) {
        stateQueue.async { [weak self] in
            self?.setRepeatModeOnStateQueue(mode)
        }
    }

    public func setShuffle(_ enabled: Bool) {
        stateQueue.async { [weak self] in
            self?.setShuffleOnStateQueue(enabled)
        }
    }

    /// Applies a repeat mode on `stateQueue`; the public method and the
    /// remote `.setRepeat` command share it. A change is published, because
    /// a paused player has no progress or playback event to carry the new
    /// mode to `PlayerStore`, state listeners or the coordination snapshot.
    /// Setting the mode already in effect changes nothing and is not
    /// published.
    private func setRepeatModeOnStateQueue(_ mode: AudioRepeatMode) {
        let state = LoopState(rawValue: mode.rawValue) ?? .off
        guard queueEngine.loopState != state else { return }
        queueEngine.setLoopState(state)
        publishQueueChange(reason: "repeat")
        dispatchMain { [weak self] in self?.scheduleNextItemPreload() }
    }

    /// Applies shuffle on `stateQueue`; the public method and the remote
    /// `.setShuffle` command share it. The queue engine reports every
    /// change it makes (reordering or clearing the flag), which publishes it.
    private func setShuffleOnStateQueue(_ enabled: Bool) {
        queueEngine.setShuffleActive(enabled)
        persistence.markStateDirty()
    }

    public func markAsShuffled(originalSongs: [QueueSong]) {
        stateQueue.async { [weak self] in
            self?.queueEngine.markAsShuffled(originalSongs: originalSongs)
            self?.persistence.markStateDirty()
        }
    }

    public func setQueue(items: [(AudioSource, AudioMetadata)], index: Int) {
        let songs = items.enumerated().map { itemIndex, item in
            Self.queueSong(
                source: item.0,
                metadata: item.1,
                fallbackId: "queue-\(itemIndex)"
            )
        }
        setContextQueue(songs: songs, currentIndex: index, autoplay: false)
    }

    public func setContextQueue(
        songs: [QueueSong],
        currentIndex: Int,
        sourceId: AudioQueueSource? = nil,
        sourceName: String? = nil,
        autoplay: Bool = true,
        startTime: Double? = nil,
        repeatMode: AudioRepeatMode? = nil
    ) {
        cancelCarPlaySelection()
        stateQueue.async { [weak self] in
            guard let self, !songs.isEmpty else { return }
            self.isQueueActive = true
            self.queueEngine.setContextQueue(
                songs: songs,
                currentIndex: currentIndex,
                autoplay: autoplay,
                startTime: startTime,
                sourceId: sourceId.map { QueueSourceId(type: $0.type, id: $0.id) },
                sourceName: sourceName
            )
            if let repeatMode {
                self.queueEngine.setLoopState(
                    LoopState(rawValue: repeatMode.rawValue) ?? .off
                )
            }
            self.persistence.markStateDirty()
        }
    }

    public func updateContextQueue(songs: [QueueSong], currentIndex: Int) {
        stateQueue.async { [weak self] in
            self?.queueEngine.updateContextQueue(
                songs: songs,
                currentIndex: currentIndex
            )
            self?.persistence.markStateDirty()
        }
    }

    public func reorderContextQueue(from: Int, to: Int) {
        stateQueue.async { [weak self] in
            self?.queueEngine.reorderContextQueue(fromIndex: from, toIndex: to)
            self?.persistence.markStateDirty()
        }
    }

    public func addToUserQueue(songs: [QueueSong], position: String) {
        stateQueue.async { [weak self] in
            self?.addToUserQueueOnStateQueue(songs: songs, position: position)
        }
    }

    /// Adds songs to the user queue. Runs on `stateQueue`; the public
    /// method and the remote `.addToQueue` command share it.
    ///
    /// While a queue is active the songs are appended. While nothing is
    /// queued there is no snapshot to append to (`fullState()` is nil, so
    /// the songs would be invisible), so the songs become the queue: the
    /// first one is current in the user tier and is loaded paused, the way
    /// restore and handoff preparation load a song, and the new queue is
    /// published. The repeat mode survives; the rest of the engine state is
    /// replaced, as `setContextQueue` replaces it.
    private func addToUserQueueOnStateQueue(songs: [QueueSong], position: String) {
        guard !isQueueActive, let first = songs.first else {
            queueEngine.addToUserQueue(songs: songs, position: position)
            persistence.markStateDirty()
            return
        }
        var state = PlaybackPersistState(from: queueEngine, currentTime: 0)
        state.contextSongs = []
        state.currentIndex = 0
        state.userQueue = songs
        state.originalContextSongs = []
        state.originalUserSongs = []
        state.isShuffleActive = false
        state.shuffleHistory = []
        state.shuffleStartHistory = []
        state.isInUserQueue = true
        state.playedUserQueueHistory = []
        state.sourceId = nil
        state.sourceName = nil
        queueEngine.restoreState(from: state)
        queueEngine.clearRestoredFlag()
        isQueueActive = true
        loadQueueSong(first, autoplay: false, startTime: nil)
        publishQueueChange(reason: "queue-edit")
    }

    public func removeFromUserQueue(indices: [Int]) {
        stateQueue.async { [weak self] in
            self?.queueEngine.removeFromUserQueue(indices: indices)
            self?.persistence.markStateDirty()
        }
    }

    public func clearUserQueue() {
        stateQueue.async { [weak self] in
            self?.queueEngine.clearUserQueue()
            self?.persistence.markStateDirty()
        }
    }

    public func playAtIndex(_ index: Int, startTime: Double? = nil) {
        stateQueue.async { [weak self] in
            self?.queueEngine.playAtIndex(index, startTime: startTime)
        }
    }

    public func skipToNext() {
        skipToNext(autoplay: nil)
    }

    func skipToNext(autoplay: Bool?) {
        cancelCarPlaySelection()
        stateQueue.async { [weak self] in self?.queueEngine.skipToNext(autoplay: autoplay) }
    }

    public func skipToPrevious() {
        cancelCarPlaySelection()
        dispatchMain { [weak self] in
            guard let self else { return }
            let position = self.previousTrackPosition
            self.stateQueue.async { [weak self] in
                self?.queueEngine.skipToPrevious(currentTime: position)
            }
        }
    }

    public func updateMetadata(_ metadata: AudioMetadata) {
        dispatchMain { [weak self] in
            self?.metadata = metadata
            self?.loadedDuration = metadata.duration
            self?.updateNowPlayingInfo()
        }
    }

    public func updateRemotePlaybackState(_ projection: AudioRemotePlaybackProjection) {
        cancelCarPlaySelection()
        dispatchMain { [weak self] in
            self?.remoteProjection = projection
            self?.updateNowPlayingInfo()
        }
    }

    public func clearRemotePlaybackState() {
        dispatchMain { [weak self] in
            self?.remoteProjection = nil
            self?.updateNowPlayingInfo()
        }
    }

    public func clear() {
        cancelCarPlaySelection()
        invalidateRemoteCommands()
        stateQueue.sync {
            queueEngine.clearAll()
            isQueueActive = false
            handoffGeneration += 1
            preparedHandoffBefore = nil
        }
        dispatchMain { [weak self] in
            guard let self else { return }
            self.clearPlayer(deactivateSession: true)
            self.scrobbleSubmitter.invalidate()
            self.scrobbleBuffer.clear()
            try? self.persistence.repository.clear()
            self.currentSource = nil
            self.currentSourceURL = nil
            self.currentSourceKind = nil
            self.currentQueueSong = nil
            self.remoteProjection = nil
            self.lastSuggestedAlbum = nil
            self.metadata = AudioMetadata()
            self.loadedDuration = nil
            self.playbackState = .idle
            self.emitPlaybackState(.idle, force: true)
            self.clearNowPlayingInfo()
        }
    }

    public func fullState() -> AudioQueueSnapshot? {
        stateQueue.sync {
            guard isQueueActive else { return nil }
            return makeQueueSnapshot()
        }
    }

    public func playbackSnapshot() -> AudioPlaybackSnapshot {
        dispatchMainSync {
            let queue = fullState()
            return AudioPlaybackSnapshot(
                state: playbackState,
                currentTime: currentTime,
                duration: duration,
                bufferedTime: bufferedTime,
                metadata: remoteProjection?.metadata ?? metadata,
                queue: queue
            )
        }
    }

    func debugSnapshot() -> AudioDebugSnapshot {
        dispatchMainSync {
            let queue = fullState()
            let context = queue?.contextSongs ?? []
            let currentId = queue?.currentSongId
            let recoveryState: String
            switch recoveryController.state {
            case .idle: recoveryState = "idle"
            case .level1(let attempt): recoveryState = "level1 (attempt \(attempt))"
            case .level2(let attempt): recoveryState = "level2 (attempt \(attempt))"
            case .gaveUp: recoveryState = "gaveUp"
            }
            let displayMetadata = remoteProjection?.metadata ?? metadata
            return AudioDebugSnapshot(
                title: displayMetadata.title,
                artist: displayMetadata.artist,
                album: displayMetadata.album,
                isPlaying: playbackState == .playing,
                status: playbackState.rawValue,
                currentTime: currentTime,
                duration: duration,
                bufferedTime: bufferedTime,
                sourceKind: currentSourceKind,
                bufferEmpty: playerItem?.isPlaybackBufferEmpty ?? true,
                likelyToKeepUp: playerItem?.isPlaybackLikelyToKeepUp ?? false,
                recoveryState: recoveryState,
                repeatMode: queue?.loopState.rawValue ?? "off",
                shuffleEnabled: queue?.isShuffleActive ?? false,
                queueIndex: queue?.currentIndex ?? 0,
                queueItemCount: context.count,
                queue: context.map {
                    QueueItemInfo(
                        id: $0.id,
                        title: $0.title,
                        artist: $0.artist,
                        duration: $0.duration,
                        isCurrent: $0.id == currentId
                    )
                },
                userQueue: (queue?.userQueue ?? []).map {
                    QueueItemInfo(
                        id: $0.id,
                        title: $0.title,
                        artist: $0.artist,
                        duration: $0.duration,
                        isCurrent: $0.id == currentId
                    )
                }
            )
        }
    }

    public func pauseAndGetFullState() -> AudioQueueSnapshot? {
        dispatchMainSync {
            pause()
        }
        return fullState()
    }

    public func execute(_ command: AudioCommand) -> Bool {
        switch command {
        case .play:
            play()
        case .pause:
            pause()
        case .togglePlayPause:
            dispatchMain { [weak self] in
                guard let self else { return }
                if self.wantsPlayback { self.pause() } else { self.play() }
            }
        case .stop:
            stop()
        case .previous:
            skipToPrevious()
        case .next:
            skipToNext()
        case .seek(let seconds):
            seek(to: seconds)
        case .setShuffle(let enabled):
            setShuffle(enabled)
        case .setRepeat(let mode):
            setRepeatMode(mode)
        case .setVolume(let value):
            setSystemVolume(value) { _ in }
        case .playSong(let id):
            playSongIds([id], index: 0)
        case .playAlbum(let id, let index, let shuffle):
            playAlbum(id: id, index: index, shuffle: shuffle)
        case .playPlaylist(let id, let index, let shuffle):
            playPlaylist(id: id, index: index, shuffle: shuffle)
        case .playAtIndex(let songIds, let index):
            playSongIds(songIds, index: index)
        case .addToQueue(let songIds, let position):
            addSongIds(songIds, position: position)
        case .removeFromQueue(let songIds):
            stateQueue.async { [weak self] in
                guard let self else { return }
                self.queueEngine.removeSongIds(songIds)
                self.persistence.markStateDirty()
            }
        case .reorderQueue(let from, let to):
            stateQueue.async { [weak self] in
                guard let self else { return }
                self.queueEngine.reorderFlattenedQueue(fromIndex: from, toIndex: to)
                self.persistence.markStateDirty()
            }
        case .clearQueue:
            clearUserQueue()
        case .toggleLike:
            toggleLike()
        }
        return true
    }

    /// Serializes coordination commands and completes only after each command
    /// has reached the queue, player, database or system-volume boundary.
    func executeRemote(
        _ command: AudioCommand,
        completion: @escaping (Bool) -> Void
    ) -> Bool {
        let generation = remoteCommandGenerationLock.withLock {
            remoteCommandGeneration
        }
        remoteCommandQueue.async { [weak self] in
            guard let self else {
                completion(false)
                return
            }
            self.pendingRemoteCommands.append((command, generation, completion))
            self.executeNextRemoteCommand()
        }
        return true
    }

    private func executeNextRemoteCommand() {
        guard !isExecutingRemoteCommand, !pendingRemoteCommands.isEmpty else {
            return
        }
        isExecutingRemoteCommand = true
        let pending = pendingRemoteCommands.removeFirst()
        guard isRemoteCommandCurrent(pending.generation) else {
            pending.completion(false)
            isExecutingRemoteCommand = false
            executeNextRemoteCommand()
            return
        }
        performRemoteCommand(
            pending.command,
            generation: pending.generation
        ) { [weak self] succeeded in
            guard let self else {
                pending.completion(false)
                return
            }
            self.remoteCommandQueue.async {
                pending.completion(
                    succeeded && self.isRemoteCommandCurrent(pending.generation)
                )
                self.isExecutingRemoteCommand = false
                self.executeNextRemoteCommand()
            }
        }
    }

    private func performRemoteCommand(
        _ command: AudioCommand,
        generation: Int,
        completion: @escaping (Bool) -> Void
    ) {
        switch command {
        case .play:
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.play { result in
                    if case .success = result { completion(true) }
                    else { completion(false) }
                }
            }
        case .pause:
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.pause()
                completion(true)
            }
        case .togglePlayPause:
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                if self.wantsPlayback {
                    self.pause()
                    completion(true)
                } else {
                    self.play { result in
                        if case .success = result { completion(true) }
                        else { completion(false) }
                    }
                }
            }
        case .stop:
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.stop()
                completion(true)
            }
        case .previous:
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                let position = self.previousTrackPosition
                self.stateQueue.async {
                    guard self.isRemoteCommandCurrent(generation) else {
                        completion(false)
                        return
                    }
                    self.queueEngine.skipToPrevious(currentTime: position)
                    completion(true)
                }
            }
        case .next:
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.queueEngine.skipToNext()
                completion(true)
            }
        case .seek(let seconds):
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.seek(to: seconds) { completion(true) }
            }
        case .setShuffle(let enabled):
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.setShuffleOnStateQueue(enabled)
                completion(true)
            }
        case .setRepeat(let mode):
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.setRepeatModeOnStateQueue(mode)
                completion(true)
            }
        case .setVolume(let value):
            dispatchMain {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.setSystemVolume(value) { result in
                    if case .success = result { completion(true) }
                    else { completion(false) }
                }
            }
        case .playSong(let id):
            resolveRemoteSongs(
                ids: [id],
                index: 0,
                generation: generation,
                completion: completion
            )
        case .playAtIndex(let songIds, let index):
            resolveRemoteSongs(
                ids: songIds,
                index: index,
                generation: generation,
                completion: completion
            )
        case .playAlbum(let id, let index, let shuffle):
            guard let result = try? AlbumRepository(
                db: databaseManager.dbPool
            ).getWithSongs(id) else {
                completion(false)
                return
            }
            applyRemoteQueue(
                songs: result.songs.map(\.queueSong),
                index: index,
                sourceId: QueueSourceId(type: "album", id: id),
                sourceName: result.album.name,
                shuffle: shuffle,
                generation: generation,
                completion: completion
            )
        case .playPlaylist(let id, let index, let shuffle):
            guard let detail = try? PlaylistRepository(
                db: databaseManager.dbPool
            ).getDetailById(id),
                  let data = detail.entriesJson.data(using: .utf8),
                  let entries = try? JSONDecoder().decode(
                      [PlaylistEntryIdentifier].self,
                      from: data
                  ) else {
                completion(false)
                return
            }
            let songs = resolveSongs(ids: entries.map(\.id)).map(\.queueSong)
            guard songs.count == entries.count else {
                completion(false)
                return
            }
            applyRemoteQueue(
                songs: songs,
                index: index,
                sourceId: QueueSourceId(type: "playlist", id: id),
                sourceName: detail.name,
                shuffle: shuffle,
                generation: generation,
                completion: completion
            )
        case .addToQueue(let songIds, let position):
            let songs = resolveSongs(ids: songIds).map(\.queueSong)
            guard songs.count == songIds.count else {
                completion(false)
                return
            }
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                if !songs.isEmpty {
                    self.addToUserQueueOnStateQueue(songs: songs, position: position)
                }
                completion(true)
            }
        case .removeFromQueue(let songIds):
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                if self.queueEngine.removeSongIds(songIds) {
                    self.persistence.markStateDirty()
                }
                completion(true)
            }
        case .reorderQueue(let from, let to):
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                let succeeded = from == to || self.queueEngine.reorderFlattenedQueue(
                    fromIndex: from,
                    toIndex: to
                )
                if succeeded && from != to { self.persistence.markStateDirty() }
                completion(succeeded)
            }
        case .clearQueue:
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                self.queueEngine.clearUserQueue()
                self.persistence.markStateDirty()
                completion(true)
            }
        case .toggleLike:
            stateQueue.async {
                guard self.isRemoteCommandCurrent(generation) else {
                    completion(false)
                    return
                }
                guard let song = self.queueEngine.currentSong,
                      let record = try? SongRepository(
                          db: self.databaseManager.dbPool
                      ).getById(song.id) else {
                    completion(false)
                    return
                }
                let next = record.starredAt == nil
                    ? Int(Date().timeIntervalSince1970)
                    : nil
                do {
                    try SongRepository(
                        db: self.databaseManager.dbPool
                    ).updateStarred(
                        ids: [song.id],
                        starred: next.map(String.init),
                        starredAt: next
                    )
                    self.setLikeActive(next != nil)
                    completion(true)
                } catch {
                    completion(false)
                }
            }
        }
    }

    public func prepareHandoff(
        _ snapshot: AudioHandoffSnapshot,
        autoplay: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        let generation = stateQueue.sync { () -> Int in
            handoffGeneration += 1
            return handoffGeneration
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { completion(false); return }
            do {
                let ids = Self.orderedUnique(
                    snapshot.contextQueue + snapshot.userQueue +
                        snapshot.restorePrevious + [snapshot.songId]
                )
                let records = try SongRepository(
                    db: self.databaseManager.dbPool
                ).getByIds(ids: ids)
                let byId = Dictionary(
                    uniqueKeysWithValues: records.map { ($0.id, $0.queueSong) }
                )
                guard ids.allSatisfy({ byId[$0] != nil }) else {
                    completion(false)
                    return
                }
                let context = snapshot.contextQueue.compactMap { byId[$0] }
                let user = snapshot.userQueue.compactMap { byId[$0] }
                let history = snapshot.restorePrevious.compactMap { byId[$0] }
                let current = snapshot.inUserQueue
                    ? user.first
                    : context[safe: snapshot.contextIndex]
                guard current?.id == snapshot.songId else {
                    completion(false)
                    return
                }
                self.stateQueue.async {
                    guard generation == self.handoffGeneration else {
                        completion(false)
                        return
                    }
                    if !autoplay, self.preparedHandoffBefore == nil {
                        self.preparedHandoffBefore = (
                            PlaybackPersistState(
                                from: self.queueEngine,
                                currentTime: self.currentTime
                            ),
                            self.player?.timeControlStatus == .playing
                        )
                    }
                    var state = PlaybackPersistState(
                        from: self.queueEngine,
                        currentTime: snapshot.progressSeconds
                    )
                    state.contextSongs = context
                    state.currentIndex = snapshot.contextIndex
                    state.userQueue = user
                    state.originalContextSongs = context
                    state.originalUserSongs = user
                    state.playedUserQueueHistory = history
                    state.isInUserQueue = snapshot.inUserQueue
                    state.isShuffleActive = snapshot.shuffle
                    state.loopState = snapshot.repeatMode.rawValue
                    state.sourceId = snapshot.sourceId.map {
                        QueueSourceId(type: $0.type, id: $0.id)
                    }
                    state.sourceName = snapshot.sourceName
                    self.queueEngine.restoreState(from: state)
                    self.isQueueActive = true
                    if let current {
                        self.loadQueueSong(
                            current,
                            autoplay: autoplay,
                            startTime: snapshot.progressSeconds
                        )
                    }
                    if autoplay, let volume = snapshot.volume {
                        self.setSystemVolume(volume) { _ in }
                    }
                    if autoplay { self.preparedHandoffBefore = nil }
                    self.persistence.markStateDirty()
                    completion(true)
                }
            } catch {
                NativeLogger.shared.warn(
                    "Failed to prepare handoff: \(error.localizedDescription)",
                    source: "AudioService"
                )
                completion(false)
            }
        }
    }

    public func rollbackHandoff() {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.handoffGeneration += 1
            guard let (state, autoplay) = self.preparedHandoffBefore else { return }
            self.preparedHandoffBefore = nil
            self.queueEngine.restoreState(from: state)
            self.isQueueActive = true
            if let song = self.queueEngine.currentSong {
                self.loadQueueSong(
                    song,
                    autoplay: autoplay,
                    startTime: state.currentTime
                )
            }
        }
    }

    func resolveSongs(ids: [String]) -> [SongRecord] {
        (try? SongRepository(db: databaseManager.dbPool).getByIds(ids: ids)) ?? []
    }

    func scrobbleEntries() -> [ScrobbleEntry] {
        scrobbleBuffer.getEntries()
    }

    public func clearScrobbleEntries() {
        scrobbleBuffer.clear()
    }

    public func downloadAudioFile(songId: String, maxBitRate: Int?, format: String?) {
        downloadAudioFile(
            songId: songId,
            requestId: UUID().uuidString,
            maxBitRate: maxBitRate,
            format: format
        )
    }

    public func downloadAudioFile(
        songId: String,
        requestId: String,
        maxBitRate: Int?,
        format: String?
    ) {
        downloadManager.download(
            songId: songId,
            requestId: requestId,
            maxBitRate: maxBitRate,
            format: format
        )
    }

    public func cancelDownload(songId: String?) {
        if let songId { downloadManager.cancel(songId: songId) }
        else { downloadManager.cancelAll() }
    }

    /// Where this service keeps its files.
    var storageLayout: StorageLayout { storage }

    public func storeAudioFile(
        songId: String,
        data: Data,
        contentType: String
    ) throws -> CachedAudioFile {
        let directory = try AudioCacheUtils.cacheDirectoryURL(createIfNeeded: true, layout: storage)
        let cacheId = AudioCacheUtils.cacheId(for: songId)
        let ext = AudioCacheUtils.fileExtension(for: contentType)
        let fileName = "\(cacheId).\(ext)"
        let fileURL = directory.appendingPathComponent(fileName)
        try data.write(to: fileURL, options: .atomic)
        let modified = Date().timeIntervalSince1970 * 1000
        let metadata = NativeCachedAudioFileMetadata(
            songId: songId,
            fileName: fileName,
            contentType: contentType,
            lastModifiedAt: modified
        )
        let metadataURL = directory.appendingPathComponent("\(cacheId).json")
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        return cachedFile(
            songId: songId,
            fileURL: fileURL,
            contentType: contentType,
            lastModifiedAt: modified
        )
    }

    /// The directories downloaded audio is resolved, deleted and cleared in.
    /// Only directories this app created: on a Mac never the Electron app's
    /// `Application Support/Aonsoku/AudioCache` and never `~/Documents`.
    private func audioCacheDirectories() throws -> [URL] {
        storage.audioManagedDirectories
    }

    public func resolveAudioFile(songId: String) throws -> CachedAudioFile? {
        let cacheId = AudioCacheUtils.cacheId(for: songId)
        for directory in try audioCacheDirectories() {
            let metadataURL = directory.appendingPathComponent("\(cacheId).json")
            guard let data = try? Data(contentsOf: metadataURL),
                  let stored = try? JSONDecoder().decode(
                      NativeCachedAudioFileMetadata.self,
                      from: data
                  ),
                  stored.songId == songId else { continue }
            let fileURL = directory.appendingPathComponent(stored.fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                continue
            }
            return cachedFile(
                songId: songId,
                fileURL: fileURL,
                contentType: stored.contentType,
                lastModifiedAt: stored.lastModifiedAt
            )
        }
        return nil
    }

    public func deleteAudioFile(songId: String) throws -> Bool {
        let cacheId = AudioCacheUtils.cacheId(for: songId)
        let prefix = "\(cacheId)."
        var deleted = false
        for directory in try audioCacheDirectories() {
            guard FileManager.default.fileExists(atPath: directory.path) else {
                continue
            }
            let files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
            for file in files where file.lastPathComponent.hasPrefix(prefix) {
                try FileManager.default.removeItem(at: file)
                deleted = true
            }
        }
        return deleted
    }

    public func clearAudioFiles() throws -> Int {
        var count = 0
        for directory in try audioCacheDirectories() {
            guard FileManager.default.fileExists(atPath: directory.path) else {
                continue
            }
            let files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
            count += files.filter { $0.pathExtension.lowercased() != "json" }.count
            for file in files { try FileManager.default.removeItem(at: file) }
        }
        return count
    }

    public func setSystemVolume(
        _ value: Double,
        completion: @escaping (Result<Float, AudioServiceError>) -> Void
    ) {
        dispatchMain { [weak self] in
            guard let self else { return }
            let clamped = Float(max(0, min(1, value)))
            self.volumeControl.set(clamped) { result in
                switch result {
                case .success(let actual):
                    // Where the app owns the volume, the player follows it.
                    self.applyCurrentReplayGain()
                    self.emit(.systemVolumeChanged(actual))
                    completion(.success(actual))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    public var systemVolume: Float { volumeControl.volume }

    /// Applies ReplayGain to every following load and the current song;
    /// nil turns it off.
    public func setReplayGain(_ config: AudioReplayGainConfig?) {
        replayGainLock.withLock { replayGainConfig = config }
        dispatchMain { [weak self] in self?.applyCurrentReplayGain() }
    }

    public func setVolumeHUDEnabled(_ enabled: Bool) {
        dispatchMain { [weak self] in
            self?.volumeControl.setHUDEnabled(enabled)
        }
    }

    public func setLikeActive(_ active: Bool) {
        dispatchMain { [weak self] in
            self?.systemMedia.setLikeActive(active)
        }
    }

    public func setSleepTimer(seconds: Double, mode: String) {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.sleepTimer?.invalidate()
            self.sleepTimerMode = mode
            if mode == "endOfTrack" {
                self.sleepTimerEndDate = nil
                self.sleepTimer = nil
                self.invalidateNextItemPreload(removeFromQueue: true)
            } else {
                self.sleepTimerEndDate = Date().addingTimeInterval(seconds)
                self.sleepTimer = Timer.scheduledTimer(
                    withTimeInterval: seconds,
                    repeats: false
                ) { [weak self] _ in self?.fireSleepTimer(reason: "duration") }
            }
        }
    }

    public func cancelSleepTimer() {
        dispatchMain { [weak self] in
            self?.sleepTimer?.invalidate()
            self?.sleepTimer = nil
            self?.sleepTimerEndDate = nil
            self?.sleepTimerMode = "duration"
            self?.scheduleNextItemPreload()
        }
    }

    public var sleepTimerRemaining: Double {
        sleepTimerEndDate.map { max(0, $0.timeIntervalSinceNow) } ?? 0
    }

    /// Installs the requested item while retaining the long-lived player.
    /// Returns true when an already-buffering AVQueuePlayer item was adopted,
    /// so callers can preserve the visible playing state across the boundary.
    @discardableResult
    private func installPlayer(
        url: URL,
        kind: String?,
        songId: String?,
        queueSong: QueueSong?,
        autoplay: Bool,
        startSeek: QueueStartSeek? = nil
    ) -> Bool {
        let resolvedKind = kind ?? "stream"
        let prepared = queueSong.flatMap { song -> PreparedQueueItem? in
            guard let preparedQueueItem,
                  preparedQueueItem.song == song,
                  preparedQueueItem.url == url,
                  preparedQueueItem.kind == resolvedKind,
                  let queuePlayer = player as? AVQueuePlayer,
                  queuePlayer.items().contains(where: { $0 === preparedQueueItem.item }) else {
                return nil
            }
            return preparedQueueItem
        }
        let isSeamlessTransition = prepared != nil

        beginPlayerItemTransition()
        queueStartSeek = startSeek
        savedRestoreTime = nil
        wantsPlayback = autoplay
        currentSourceURL = url
        currentSourceKind = kind
        if kind == "stream", let songId { startBackgroundCache(songId: songId) }

        let item: AVPlayerItem
        if let prepared,
           let queuePlayer = player as? AVQueuePlayer {
            if !autoplay { queuePlayer.pause() }
            item = prepared.item
            preparedQueueItem = nil
            if queuePlayer.currentItem !== item {
                queuePlayer.advanceToNextItem()
            }
        } else {
            invalidateNextItemPreload(removeFromQueue: false)
            item = makePlayerItem(url: url, kind: kind)
            if let player {
                player.pause()
                if !replaceCurrentItem(item, on: player) {
                    self.player = nil
                }
            }
        }

        let activePlayer: AVPlayer
        if let player {
            activePlayer = player
        } else {
            activePlayer = playerFactory(item)
            self.player = activePlayer
        }
        if let queuePlayer = activePlayer as? AVQueuePlayer {
            // Keep the current item available for repeat-one, queue
            // exhaustion and fallback handling until a next item is staged.
            queuePlayer.actionAtItemEnd = .pause
        }
        playerItem = item
        if isSeamlessTransition, autoplay {
            transitionStateSuppressionGeneration = playbackGeneration
        }
        observe(item: item, player: activePlayer, generation: playbackGeneration)
        updateNowPlayingInfo()
        return isSeamlessTransition
    }

    @MainActor
    func corePlayerBackend() -> PlatformCoreAudioPlayer {
        let executor = PlatformCoreAudioPlayer(audio: self, session: audioSession)
        coreAudioPlayer = executor
        return executor
    }

    @MainActor
    func corePlayerItem(_ source: HostAudioSource) throws -> AVPlayerItem {
        guard source.headers.isEmpty else { throw CoreHostFailure(.other) }
        if source.urlOrPath.hasPrefix("/") {
            return makePlayerItem(url: URL(fileURLWithPath: source.urlOrPath), kind: "native-file")
        }
        let request = try CoreHostFailure.request(url: source.urlOrPath, schemes: ["http", "https"], headers: [:])
        guard let url = request.url else { throw CoreHostFailure(.other) }
        return makePlayerItem(url: url, kind: "stream")
    }

    @MainActor
    func legacyCorePlayerItem(_ source: HostAudioSource) -> (url: URL, item: AVPlayerItem)? {
        guard !source.urlOrPath.hasPrefix("/"),
              let url = sourceResolver.cachedFile(songId: source.songId) else { return nil }
        return (url, makePlayerItem(url: url, kind: "native-file"))
    }

    @MainActor
    func rejectLegacyCoreFile(_ url: URL) {
        sourceResolver.rejectCachedFile(at: url)
    }

    private func makePlayerItem(url: URL, kind: String?) -> AVPlayerItem {
        let item: AVPlayerItem
        if TailscaleRouting.shared.requiresTailscale(url),
           let routed = StreamingResourceLoader.makePlayerItem(for: url) {
            item = routed
        } else {
            item = playerItemFactory(url)
        }
        item.preferredForwardBufferDuration = kind == "radio"
            ? 0
            : .greatestFiniteMagnitude
        return item
    }

    private func replaceCurrentItem(
        _ item: AVPlayerItem,
        on player: AVPlayer
    ) -> Bool {
        guard let queuePlayer = player as? AVQueuePlayer else {
            player.replaceCurrentItem(with: item)
            return true
        }
        queuePlayer.removeAllItems()
        guard queuePlayer.canInsert(item, after: nil) else { return false }
        queuePlayer.insert(item, after: nil)
        return true
    }

    private func beginPlayerItemTransition() {
        cancelPlaybackSeek()
        playbackGeneration += 1
        pausedResumePosition = nil
        cacheRepairAttemptedSongIds.removeAll()
        rejectedCachedPlayerItem = nil
        bufferMismatchFirstSeen = nil
        endOfStreamTracker.reset()
        isSeeking = false
        isRecoveryReload = false
        cancelTransitionStateSuppression()
        removePlayerObservers()
        persistence.stopProgressTracking()
        recoveryController.stopProgressMonitoring()
        recoveryController.reset()
    }

    // An unready item can throw an Objective-C exception on a completion-handler
    // seek. Wait for readyToPlay using the item's existing status observation
    // and discard pending work when its item or recovery attempt changes.
    private func seekWhenReady(
        to time: CMTime,
        on player: AVPlayer,
        generation: Int,
        isCurrent: @escaping () -> Bool = { true },
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard let item = player.currentItem else {
            completion(false)
            return
        }
        pendingItemSeek = { [weak self, weak player, weak item] in
            guard let self else { return }
            guard let player, let item,
                  player === self.player,
                  item === self.playerItem,
                  item === player.currentItem,
                  generation == self.playbackGeneration,
                  isCurrent() else {
                self.pendingItemSeek = nil
                return
            }
            switch item.status {
            case .unknown:
                return
            case .failed:
                self.pendingItemSeek = nil
                completion(false)
            case .readyToPlay:
                self.pendingItemSeek = nil
                player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) {
                    [weak self, weak player, weak item] finished in
                    self?.dispatchMain {
                        guard let self, let player, let item,
                              player === self.player,
                              item === self.playerItem,
                              item === player.currentItem,
                              generation == self.playbackGeneration,
                              isCurrent() else { return }
                        completion(finished)
                    }
                }
            @unknown default:
                break
            }
        }
        pendingItemSeek?()
    }

    private func seekToQueueStartPosition(_ seek: QueueStartSeek, on player: AVPlayer) {
        guard queueStartSeek?.id == seek.id else { return }
        let id = seek.id
        seekWhenReady(to: seek.time, on: player, generation: playbackGeneration, isCurrent: { [weak self] in
            self?.queueStartSeek?.id == id
        }) { [weak self] finished in
            self?.queueStartSeek = nil
            seek.completion(finished)
        }
    }

    private func observe(
        item: AVPlayerItem,
        player: AVPlayer,
        generation: Int
    ) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) {
            [weak self, weak item] _, _ in
            guard let self,
                  let item,
                  item === self.playerItem,
                  generation == self.playbackGeneration else { return }
            DispatchQueue.main.async {
                guard item === self.playerItem,
                      generation == self.playbackGeneration else { return }
                if self.recoverTruncatedCachedItem(item: item, player: player, generation: generation) {
                    return
                }
                self.pendingItemSeek?()
                switch item.status {
                case .readyToPlay:
                    self.emitDuration()
                    if player.timeControlStatus == .playing {
                        self.emitPlaybackState(.playing)
                    }
                case .failed:
                    guard self.recoveryController.isMonitoringProgress else { return }
                    if self.finishExhaustedQueueTail(player: player, item: item) { return }
                    self.recoveryController.triggerRecovery(
                        currentTime: self.queueStartSeek?.time ?? player.currentTime(),
                        generation: generation,
                        sourceKind: self.recoverySourceKind(),
                        requiresReload: true
                    )
                default:
                    break
                }
            }
        }
        timeControlObservation = player.observe(
            \.timeControlStatus,
            options: [.initial, .new]
        ) { [weak self, weak player] _, _ in
            guard let self,
                  let player,
                  player === self.player,
                  generation == self.playbackGeneration else { return }
            DispatchQueue.main.async {
                guard player === self.player,
                      item === self.playerItem,
                      generation == self.playbackGeneration else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.cancelTransitionStateSuppression()
                    self.endOfStreamTracker.reset()
                    self.scrobbleBuffer.resumeTracking()
                    self.donatePlayingAlbum()
                    self.emit(.bufferingChanged(false, requestId: self.currentRequestId))
                    self.emitPlaybackState(.playing)
                case .paused:
                    self.scrobbleBuffer.pauseTracking()
                    if self.transitionStateSuppressionGeneration != generation,
                       self.playbackState != .ended,
                       self.playbackState != .stopped,
                       self.playbackState != .failed {
                        self.emitPlaybackState(self.wantsPlayback ? .loading : .paused)
                    }
                case .waitingToPlayAtSpecifiedRate:
                    self.handleWaitingToPlay(
                        player: player,
                        item: item,
                        generation: generation
                    )
                    self.startWaitingChecks(
                        player: player,
                        item: item,
                        generation: generation
                    )
                @unknown default:
                    break
                }
            }
        }
        durationObservation = item.observe(\.duration, options: [.new]) {
            [weak self, weak item] _, _ in
            DispatchQueue.main.async {
                guard let self,
                      let item,
                      item === self.playerItem,
                      generation == self.playbackGeneration else { return }
                if self.recoverTruncatedCachedItem(item: item, player: player, generation: generation) {
                    return
                }
                self.emitDuration()
            }
        }
        bufferEmptyObservation = item.observe(
            \.isPlaybackBufferEmpty,
            options: [.new]
        ) { [weak self, weak item, weak player] _, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async {
                guard let self,
                      let item,
                      let player,
                      item === self.playerItem,
                      player === self.player,
                      generation == self.playbackGeneration else { return }
                switch player.timeControlStatus {
                case .waitingToPlayAtSpecifiedRate:
                    self.handleStall(player: player, generation: generation)
                case .playing:
                    self.handleGhostPlayback(
                        player: player,
                        item: item,
                        generation: generation
                    )
                default:
                    break
                }
            }
        }
        likelyToKeepUpObservation = item.observe(
            \.isPlaybackLikelyToKeepUp,
            options: [.new]
        ) { [weak self] _, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async {
                self?.recoveryController.reportLikelyToKeepUp(
                    generation: generation
                )
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            guard generation == self.playbackGeneration, item === self.playerItem else { return }
            guard !self.isSeeking, !self.isRecoveryReload, self.queueStartSeek == nil else { return }
            self.persistence.updateProgress(self.currentTime)
            let bufferEmpty = item.isPlaybackBufferEmpty
            if !bufferEmpty {
                self.endOfStreamTracker.reset()
                if self.recoveryController.isMonitoringProgress,
                   player.timeControlStatus == .playing {
                    self.recoveryController.reportProgress(
                        at: player.currentTime(),
                        generation: generation
                    )
                }
                self.checkBufferPositionCoherence(
                    player: player,
                    item: item,
                    generation: generation
                )
            } else {
                if player.timeControlStatus == .playing {
                    self.handleGhostPlayback(
                        player: player,
                        item: item,
                        generation: generation
                    )
                }
                self.checkEndOfStreamFallback(player: player)
            }
            self.emitProgress()
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self,
                  generation == self.playbackGeneration,
                  item === self.playerItem else { return }
            if self.recoverTruncatedCachedItem(item: item, player: player, generation: generation) {
                return
            }
            self.handleEnded()
        }
        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
                as? Error
            guard let self, generation == self.playbackGeneration,
                  item === self.playerItem,
                  self.recoveryController.isMonitoringProgress else { return }
            if self.finishExhaustedQueueTail(player: player, item: item) { return }
            NativeLogger.shared.warn(
                "Playback ended with error: \(error?.localizedDescription ?? "unknown")",
                source: "AudioService"
            )
            self.recoveryController.triggerRecovery(
                currentTime: player.currentTime(),
                generation: generation,
                sourceKind: self.recoverySourceKind(),
                requiresReload: true
            )
        }
        stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self, weak player] _ in
            guard let self,
                  let player,
                  generation == self.playbackGeneration else { return }
            self.handleStall(player: player, generation: generation)
        }
    }

    private func handleWaitingToPlay(
        player: AVPlayer,
        item: AVPlayerItem,
        generation: Int
    ) {
        guard transitionStateSuppressionGeneration == generation else {
            emit(.bufferingChanged(true, requestId: currentRequestId))
            emitPlaybackState(.loading)
            return
        }

        transitionLoadingWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak player, weak item] in
            guard let self,
                  let player,
                  let item,
                  generation == self.playbackGeneration,
                  player === self.player,
                  item === self.playerItem,
                  player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                return
            }
            self.transitionStateSuppressionGeneration = nil
            self.transitionLoadingWorkItem = nil
            self.emit(.bufferingChanged(true, requestId: self.currentRequestId))
            self.emitPlaybackState(.loading)
        }
        transitionLoadingWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(350),
            execute: workItem
        )
    }

    private func cancelTransitionStateSuppression() {
        transitionLoadingWorkItem?.cancel()
        transitionLoadingWorkItem = nil
        transitionStateSuppressionGeneration = nil
    }

    private func clearPlayer(deactivateSession: Bool) {
        wantsPlayback = false
        preloadRevision += 1
        preparedQueueItem = nil
        currentQueueSong = nil
        isHandlingQueueEnd = false
        beginPlayerItemTransition()
        player?.pause()
        if let queuePlayer = player as? AVQueuePlayer {
            queuePlayer.removeAllItems()
        } else {
            player?.replaceCurrentItem(with: nil)
        }
        player = nil
        playerItem = nil
        if deactivateSession { audioSession.deactivate() }
    }

    private func removePlayerObservers() {
        stopWaitingChecks()
        queueStartSeek = nil
        pendingItemSeek = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation?.invalidate()
        durationObservation?.invalidate()
        timeControlObservation?.invalidate()
        bufferEmptyObservation?.invalidate()
        likelyToKeepUpObservation?.invalidate()
        statusObservation = nil
        durationObservation = nil
        timeControlObservation = nil
        bufferEmptyObservation = nil
        likelyToKeepUpObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failedObserver { NotificationCenter.default.removeObserver(failedObserver) }
        if let stalledObserver { NotificationCenter.default.removeObserver(stalledObserver) }
        endObserver = nil
        failedObserver = nil
        stalledObserver = nil
    }

    private func scheduleNextItemPreload() {
        preloadRevision += 1
        let revision = preloadRevision
        guard isQueueActive,
              sleepTimerMode != "endOfTrack",
              let currentQueueSong,
              let queuePlayer = player as? AVQueuePlayer,
              queuePlayer.currentItem === playerItem else {
            invalidateNextItemPreload(removeFromQueue: true)
            return
        }

        stateQueue.async { [weak self] in
            guard let self,
                  self.queueEngine.currentSong == currentQueueSong,
                  let nextSong = self.queueEngine.nextSongForAutomaticAdvance,
                  let resolved = self.sourceResolver.resolveSource(for: nextSong) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, revision == self.preloadRevision else { return }
                    self.invalidateNextItemPreload(removeFromQueue: true)
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      revision == self.preloadRevision,
                      self.isQueueActive,
                      self.currentQueueSong == currentQueueSong,
                      self.sleepTimerMode != "endOfTrack",
                      let queuePlayer = self.player as? AVQueuePlayer,
                      queuePlayer.currentItem === self.playerItem else { return }

                let kind = resolved.kind
                if let prepared = self.preparedQueueItem,
                   prepared.song == nextSong,
                   prepared.url == resolved.url,
                   prepared.kind == kind,
                   queuePlayer.items().contains(where: { $0 === prepared.item }) {
                    return
                }

                self.invalidateNextItemPreload(removeFromQueue: true)
                let item = self.makePlayerItem(url: resolved.url, kind: kind)
                guard queuePlayer.canInsert(item, after: self.playerItem) else {
                    return
                }
                queuePlayer.insert(item, after: self.playerItem)
                queuePlayer.actionAtItemEnd = .advance
                self.preparedQueueItem = PreparedQueueItem(
                    song: nextSong,
                    url: resolved.url,
                    kind: kind,
                    item: item
                )
            }
        }
    }

    private func invalidateNextItemPreload(removeFromQueue: Bool) {
        preloadRevision += 1
        (player as? AVQueuePlayer)?.actionAtItemEnd = .pause
        guard let preparedQueueItem else { return }
        if removeFromQueue,
           let queuePlayer = player as? AVQueuePlayer,
           queuePlayer.currentItem !== preparedQueueItem.item,
           queuePlayer.items().contains(where: { $0 === preparedQueueItem.item }) {
            queuePlayer.remove(preparedQueueItem.item)
        }
        if (player as? AVQueuePlayer)?.currentItem !== preparedQueueItem.item {
            self.preparedQueueItem = nil
        }
    }

    private func handleEnded() {
        guard !isHandlingQueueEnd else { return }
        isHandlingQueueEnd = true
        recoveryController.stopProgressMonitoring()
        recoveryController.reset()
        endOfStreamTracker.reset()
        if sleepTimerMode == "endOfTrack" {
            isHandlingQueueEnd = false
            fireSleepTimer(reason: "endOfTrack")
            return
        }
        if isQueueActive {
            stateQueue.async { [weak self] in self?.queueEngine.handleEnded() }
        } else {
            isHandlingQueueEnd = false
            player?.pause()
            player?.seek(to: .zero) { [weak self] _ in
                guard let self else { return }
                self.persistence.updateProgress(0)
                self.persistence.flushNow()
                self.emitProgress()
                self.updateNowPlayingPlaybackInfo()
            }
            emitPlaybackState(.ended, force: true)
            emit(.ended(reason: "finished", requestId: currentRequestId))
        }
    }

    private func loadQueueSong(
        _ song: QueueSong,
        autoplay autoplayPreference: Bool?,
        startTime: Double?
    ) {
        guard let resolved = sourceResolver.resolveSource(for: song) else {
            dispatchMain { [weak self] in self?.isHandlingQueueEnd = false }
            emitError(
                code: "invalid_source",
                message: "Cannot resolve audio source for song: \(song.id)"
            )
            return
        }
        dispatchMain { [weak self] in
            guard let self else { return }
            let autoplay = autoplayPreference ?? self.wantsPlayback
            do {
                try self.configureAudioSession()
                if autoplay { try self.activateAudioSession() }
                if let entry = self.scrobbleBuffer.stopTracking() {
                    self.scrobbleSubmitter.submitIfEligible(
                        entry: entry,
                        songDurationSeconds: self.scrobbleBuffer.lastEntryDuration ?? 0
                    )
                }
                self.currentSource = resolved.kind == "native-file"
                    ? .nativeFile(uri: resolved.url.absoluteString, songId: song.id)
                    : .stream(url: resolved.url.absoluteString, songId: song.id)
                self.currentSourceURL = resolved.url
                self.currentSourceKind = resolved.kind
                self.currentQueueSong = song
                self.metadata = AudioMetadata(
                    title: song.title,
                    artist: song.artist,
                    album: song.album,
                    duration: song.duration,
                    artworkUrl: song.coverArtId.map {
                        "aonsoku-media://getCoverArt?id=\($0)&size=800"
                    },
                    coverArtId: song.coverArtId
                )
                self.loadedDuration = song.duration
                let begin = { [weak self] in
                    guard let self else { return }
                    if self.wantsPlayback {
                        self.pausedResumePosition = nil
                        if !self.recoveryController.isMonitoringProgress {
                            self.recoveryController.startProgressMonitoring(
                                generation: self.playbackGeneration,
                                sourceKind: self.recoverySourceKind(),
                                currentTime: self.makeTime(self.currentTime)
                            )
                        }
                        self.player?.play()
                        self.scrobbleBuffer.startTracking(
                            songId: song.id,
                            duration: song.duration
                        )
                        self.scrobbleSubmitter.sendNowPlaying(songId: song.id)
                        self.persistence.startProgressTracking()
                    }
                    self.isHandlingQueueEnd = false
                    self.scheduleNextItemPreload()
                }
                let startSeek = startTime.flatMap { seconds -> QueueStartSeek? in
                    guard seconds.isFinite, seconds > 0 else { return nil }
                    return QueueStartSeek(time: self.makeTime(seconds)) { [weak self] finished in
                        if finished {
                            begin()
                            self?.emitProgress()
                            self?.updateNowPlayingPlaybackInfo()
                        } else {
                            self?.isHandlingQueueEnd = false
                            self?.emitPlaybackState(.failed, force: true)
                            self?.emitError(
                                code: "load_failed",
                                message: "Cannot seek to the saved queue position."
                            )
                        }
                    }
                }
                let usedPreloadedItem = self.installPlayer(
                    url: resolved.url,
                    kind: resolved.kind,
                    songId: song.id,
                    queueSong: song,
                    autoplay: autoplay,
                    startSeek: startSeek
                )
                self.applyReplayGain(song.replayGain)
                // A paused load is watched once play() is called; without
                // progress it would be "recovered" into playing by itself.
                if autoplay {
                    self.recoveryController.startProgressMonitoring(
                        generation: self.playbackGeneration,
                        sourceKind: self.recoverySourceKind(),
                        currentTime: self.makeTime(self.currentTime)
                    )
                }
                if !usedPreloadedItem || !autoplay {
                    self.emitPlaybackState(autoplay ? .loading : .paused, force: true)
                }
                if let startSeek, let player = self.player {
                    self.seekToQueueStartPosition(startSeek, on: player)
                } else {
                    begin()
                }
            } catch {
                self.isHandlingQueueEnd = false
                self.emitPlaybackState(.failed, force: true)
                self.emitError(
                    code: "audio_session_failed",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func applyReplayGain(_ tags: AudioReplayGain?) {
        let scale = replayGainLock.withLock {
            currentReplayGain = tags
            return replayGainConfig?.volumeScale(for: tags) ?? 1
        }
        applyReplayGainScale(scale)
    }

    private func applyCurrentReplayGain() {
        let scale = replayGainLock.withLock {
            replayGainConfig?.volumeScale(for: currentReplayGain) ?? 1
        }
        applyReplayGainScale(scale)
    }

    private func applyReplayGainScale(_ scale: Double) {
        // iOS output follows the system volume, so its gain is 1. Where the
        // app owns the volume (macOS) the player scales by it as well.
        player?.volume = Float(
            max(0, min(scale, Double(Float.greatestFiniteMagnitude)))
        ) * volumeControl.playerGain
    }

    private func makeQueueSnapshot() -> AudioQueueSnapshot {
        AudioQueueSnapshot(
            contextSongs: queueEngine.contextSongs,
            currentIndex: queueEngine.currentIndex,
            sourceId: queueEngine.sourceId.map {
                AudioQueueSource(type: $0.type, id: $0.id)
            },
            sourceName: queueEngine.sourceName,
            userQueue: queueEngine.userQueue,
            originalContextSongs: queueEngine.originalContextSongs,
            originalUserSongs: queueEngine.originalUserSongs,
            shuffleHistory: queueEngine.shuffleHistory,
            shuffleStartHistory: queueEngine.shuffleStartHistory,
            playedUserQueueHistory: queueEngine.playedUserQueueHistory,
            isInUserQueue: queueEngine.isInUserQueue,
            isShuffleActive: queueEngine.isShuffleActive,
            loopState: AudioRepeatMode(rawValue: queueEngine.loopState.rawValue) ?? .off,
            // The intent, as this device's own controls show it: a song that
            // waits for audio it means to play counts as playing. A device
            // controlling this one would otherwise show Play, and its toggle
            // would pause this one instead of starting it.
            isPlaying: playbackState == .playing || playbackState == .loading,
            currentTime: currentTime,
            duration: duration,
            currentSongId: queueEngine.currentSong?.id,
            isRestored: queueEngine.isRestored
        )
    }

    private func restorePlaybackState() {
        if let state = persistence.repository.load() {
            guard !state.contextSongs.isEmpty else { return }
            restorePlaybackState(state)
            return
        }

        guard let migrated = migrateFromLegacyQueueState(),
              !migrated.contextSongs.isEmpty else { return }
        do {
            try persistence.repository.save(migrated)
        } catch {
            NativeLogger.shared.warn(
                "Failed to persist migrated queue state: \(error.localizedDescription)",
                source: "AudioService"
            )
            return
        }
        try? databaseManager.dbPool.write { db in
            try db.execute(sql: "DELETE FROM queueState WHERE key = 'current'")
        }
        restorePlaybackState(migrated)
    }

    private func restorePlaybackState(_ state: PlaybackPersistState) {
        let song = stateQueue.sync {
            queueEngine.restoreState(from: state)
            isQueueActive = true
            savedRestoreTime = state.currentTime > 0 ? state.currentTime : nil
            return queueEngine.currentSong
        }
        if let song {
            metadata = AudioMetadata(
                title: song.title,
                artist: song.artist,
                album: song.album,
                duration: song.duration,
                artworkUrl: song.coverArtId.map {
                    "aonsoku-media://getCoverArt?id=\($0)&size=800"
                },
                coverArtId: song.coverArtId
            )
            loadedDuration = song.duration
        }
        playbackState = .paused
        emit(.queueContentsChanged(reason: "restore"))
        publishStateUpdate()
        NotificationCenter.default.post(
            name: .aonsokuAudioStateDidChange,
            object: self
        )
    }

    /// Takes over the queue another app left on this device, paused where it
    /// was, as a relaunch would restore it. Does nothing once a queue is
    /// active here.
    @discardableResult
    func adoptPlaybackState(_ state: PlaybackPersistState) -> Bool {
        guard !state.contextSongs.isEmpty, !stateQueue.sync(execute: { isQueueActive }) else {
            return false
        }
        do {
            try persistence.repository.save(state)
        } catch {
            NativeLogger.shared.warn(
                "Failed to save the adopted queue: \(error.localizedDescription)",
                source: "AudioService"
            )
            return false
        }
        if !usesCorePlayback { restorePlaybackState(state) }
        return true
    }

    func legacyPlaybackForCore() -> PlaybackPersistState? {
        guard usesCorePlayback else { return nil }
        return persistence.repository.load() ?? migrateFromLegacyQueueState()
    }

    func clearImportedPlaybackState() throws {
        try databaseManager.dbPool.write { db in
            try db.execute(sql: "DELETE FROM playbackState WHERE key = 'current'")
            try db.execute(sql: "DELETE FROM queueState WHERE key = 'current'")
        }
    }

    private func migrateFromLegacyQueueState() -> PlaybackPersistState? {
        guard let json = try? databaseManager.dbPool.read({ db in
            try String.fetchOne(
                db,
                sql: "SELECT stateJson FROM queueState WHERE key = 'current'"
            )
        }) else {
            return nil
        }
        return PlaybackPersistState(webQueue: Data(json.utf8))
    }

    private func setupPersistence() {
        persistence.setStateProvider { [weak self] in
            guard let self, self.isQueueActive else { return nil }
            return self.stateQueue.sync {
                PlaybackPersistState(
                    from: self.queueEngine,
                    currentTime: self.currentTime
                )
            }
        }
    }

    private func playSongIds(_ ids: [String], index: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let songs = self.resolveSongs(ids: ids).map(\.queueSong)
            guard !songs.isEmpty else { return }
            self.setContextQueue(songs: songs, currentIndex: index)
        }
    }

    private func resolveRemoteSongs(
        ids: [String],
        index: Int,
        generation: Int,
        completion: @escaping (Bool) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                completion(false)
                return
            }
            let songs = self.resolveSongs(ids: ids).map(\.queueSong)
            guard songs.count == ids.count else {
                completion(false)
                return
            }
            self.applyRemoteQueue(
                songs: songs,
                index: index,
                sourceId: nil,
                sourceName: nil,
                shuffle: false,
                generation: generation,
                completion: completion
            )
        }
    }

    private func applyRemoteQueue(
        songs: [QueueSong],
        index: Int,
        sourceId: QueueSourceId?,
        sourceName: String?,
        shuffle: Bool,
        generation: Int,
        completion: @escaping (Bool) -> Void
    ) {
        stateQueue.async { [weak self] in
            guard let self,
                  self.isRemoteCommandCurrent(generation),
                  songs.indices.contains(index) else {
                completion(false)
                return
            }
            self.isQueueActive = true
            self.queueEngine.setContextQueue(
                songs: songs,
                currentIndex: index,
                autoplay: true,
                startTime: nil,
                sourceId: sourceId,
                sourceName: sourceName
            )
            if shuffle { self.queueEngine.setShuffleActive(true) }
            self.persistence.markStateDirty()
            completion(true)
        }
    }

    private func playAlbum(id: String, index: Int, shuffle: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self,
                  let result = try? AlbumRepository(
                      db: self.databaseManager.dbPool
                  ).getWithSongs(id),
                  !result.songs.isEmpty else { return }
            self.setContextQueue(
                songs: result.songs.map(\.queueSong),
                currentIndex: index,
                sourceId: AudioQueueSource(type: "album", id: id),
                sourceName: result.album.name
            )
            if shuffle { self.setShuffle(true) }
        }
    }

    @MainActor
    public func playSuggestedAlbum(identifier: String?, shuffle: Bool) async -> Bool {
        guard SiriAlbumSuggestions.isAvailable,
              let identifier, let credentials = KeychainManager.retrieve(),
              let id = SiriAlbumSuggestions.albumID(for: identifier, credentials: credentials),
              remoteProjection == nil else { return false }

        let selection = await Task.detached { [databaseManager] () -> (String, [QueueSong])? in
            let preferences = PreferencesManager(db: databaseManager.dbPool)
            let settings = preferences.getString(SettingsStore.storageKey)?.data(using: .utf8)
                .flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
            let useAlbumCover = settings?.playback.useAlbumCoverForSongs ?? false
            if let cached = try? AlbumRepository(db: databaseManager.dbPool).getWithSongs(id),
               !cached.songs.isEmpty {
                return (cached.album.name, cached.songs.map { $0.toQueueSong(useAlbumCoverForSongs: useAlbumCover) })
            }
            guard SiriAlbumSuggestions.matchesCurrentAccount(credentials),
                  let detail = try? await LiveSubsonicAPI().album(id: id) else { return nil }
            let songs = detail.songs.filter { !$0.id.isEmpty }.map {
                QueueSong(song: $0, useAlbumCover: useAlbumCover)
            }
            return (detail.album.name, songs)
        }.value
        guard let (name, songs) = selection, !songs.isEmpty,
              SiriAlbumSuggestions.matchesCurrentAccount(credentials),
              remoteProjection == nil else { return false }

        setContextQueue(
            songs: shuffle ? songs.shuffled() : songs, currentIndex: 0,
            sourceId: AudioQueueSource(type: "album", id: id), sourceName: name
        )
        if shuffle { markAsShuffled(originalSongs: songs) }
        return true
    }

    private func playPlaylist(id: String, index: Int, shuffle: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self,
                  let detail = try? PlaylistRepository(
                      db: self.databaseManager.dbPool
                  ).getDetailById(id),
                  let data = detail.entriesJson.data(using: .utf8),
                  let entries = try? JSONDecoder().decode(
                      [PlaylistEntryIdentifier].self,
                      from: data
                  ) else { return }
            let ids = entries.map(\.id)
            let songs = self.resolveSongs(ids: ids).map(\.queueSong)
            self.setContextQueue(
                songs: songs,
                currentIndex: index,
                sourceId: AudioQueueSource(type: "playlist", id: id),
                sourceName: detail.name
            )
            if shuffle { self.setShuffle(true) }
        }
    }

    private func addSongIds(_ ids: [String], position: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let songs = self.resolveSongs(ids: ids).map(\.queueSong)
            self.addToUserQueue(songs: songs, position: position)
        }
    }

    private func toggleLike() {
        stateQueue.async { [weak self] in
            guard let self, let song = self.queueEngine.currentSong else { return }
            let repository = SongRepository(db: self.databaseManager.dbPool)
            guard let record = try? repository.getById(song.id) else { return }
            let next = record.starredAt == nil
                ? Int(Date().timeIntervalSince1970)
                : nil
            try? repository.updateStarred(
                ids: [song.id],
                starred: next.map(String.init),
                starredAt: next
            )
            self.setLikeActive(next != nil)
        }
    }

    private func configureAudioSession() throws {
        try audioSession.configure()
    }

    private func activateAudioSession() throws {
        try audioSession.activate()
    }

    private func registerAudioSessionObservers() {
        interruptionObservation = audioSession.observeInterruptions {
            [weak self] event in self?.handleInterruption(event)
        }
        routeObservation = audioSession.observeRouteChanges { [weak self] change in
            self?.handleRouteChange(change)
        }
        coverImageCachedObserver = NotificationCenter.default.addObserver(
            forName: .aonsokuCoverImageCached,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleCoverImageCached(notification)
        }
    }

    private func removeAudioSessionObservers() {
        interruptionObservation?.cancel()
        routeObservation?.cancel()
        if let coverImageCachedObserver {
            NotificationCenter.default.removeObserver(coverImageCachedObserver)
        }
        interruptionObservation = nil
        routeObservation = nil
        coverImageCachedObserver = nil
    }

    private func handleInterruption(_ event: AudioInterruptionEvent) {
        switch event {
        case .began:
            interruptionResumePolicy.interruptionBegan(
                wasPlaying: player?.timeControlStatus == .playing
            )
            emit(.interruptionChanged(type: "began", shouldResume: nil))
            pause()
        case .ended(let shouldResume):
            emit(.interruptionChanged(type: "ended", shouldResume: shouldResume))
            if interruptionResumePolicy.interruptionEnded(
                shouldResume: shouldResume
            ) {
                play()
            }
        }
    }

    private func handleRouteChange(_ change: AudioRouteChange) {
        // iOS pauses AVPlayer by itself when the output it used goes away.
        // Elsewhere it keeps playing through the next device, so pause here,
        // whether or not the app is in the foreground.
        if change.reason == .oldDeviceUnavailable,
           audioSession.pausesWhenOutputDisappears,
           wantsPlayback {
            pause()
        }
        if change.leftAirPlay, let player, let playerItem, player.currentItem === playerItem,
           let url = currentSourceURL, currentSourceKind != "radio", playbackState != .ended,
           playbackState != .stopped, playbackState != .failed {
            // An AirPlay item can retain a seekable range that starts partway
            // through the song. A fresh item opens the source on the local route.
            let time = queueStartSeek?.time
                ?? playbackSeek?.time
                ?? pausedResumePosition
                ?? makeTime(currentTime)
            let localItem = makePlayerItem(url: url, kind: currentSourceKind)
            startPlaybackSeek(to: time, on: player, replacingItem: localItem)
        }
        guard isInForeground else { return }
        emit(.routeChanged(reason: change.reason.rawValue))
        emitCurrentPlaybackState()
        emitProgress()
    }

    private func emitCurrentPlaybackState() {
        guard let player else {
            emit(.bufferingChanged(false, requestId: currentRequestId))
            emitPlaybackState(.idle, force: true)
            return
        }
        switch player.timeControlStatus {
        case .playing:
            emit(.bufferingChanged(false, requestId: currentRequestId))
            emitPlaybackState(.playing, force: true)
        case .paused:
            emit(.bufferingChanged(wantsPlayback, requestId: currentRequestId))
            emitPlaybackState(wantsPlayback ? .loading : .paused, force: true)
        case .waitingToPlayAtSpecifiedRate:
            emit(.bufferingChanged(true, requestId: currentRequestId))
            emitPlaybackState(.loading, force: true)
        @unknown default:
            emit(.bufferingChanged(false, requestId: currentRequestId))
        }
    }

    private func registerRemoteCommands() {
        // One registration at a time, or every command would run twice.
        commandObservation?.cancel()
        commandObservation = systemMedia.startReceivingCommands { [weak self] command in
            guard let self else { return .failed }
            return self.handleSystemMediaCommand(command)
        }
    }

    private func unregisterRemoteCommands() {
        commandObservation?.cancel()
        commandObservation = nil
    }

    /// A media key, Control Center, the Lock Screen or headphones. While
    /// another device is controlled the command goes to that device.
    private func handleSystemMediaCommand(
        _ command: SystemMediaCommand
    ) -> SystemMediaCommandResult {
        switch command {
        case .play:
            routeRemoteOrLocal(command: ["type": "play"], local: .play)
        case .stop:
            .failed
        case .pause:
            routeRemoteOrLocal(command: ["type": "pause"], local: .pause)
        case .togglePlayPause:
            routeRemoteOrLocal(
                command: ["type": "toggle_play_pause"],
                local: .togglePlayPause
            )
        case .nextTrack:
            routeRemoteOrLocal(command: ["type": "next"], local: .next)
        case .previousTrack:
            routeRemoteOrLocal(command: ["type": "previous"], local: .previous)
        case let .changePlaybackPosition(seconds):
            routeRemoteOrLocal(
                command: ["type": "seek", "seconds": seconds],
                local: .seek(seconds)
            )
        case .toggleLike:
            routeRemoteOrLocal(
                command: ["type": "toggle_like"],
                local: .toggleLike
            )
        }
    }

    private func routeRemoteOrLocal(
        command: [String: Any],
        local: AudioCommand
    ) -> SystemMediaCommandResult {
        // The system may call from any thread; the projection and the
        // coordination socket belong to the main one.
        dispatchMainSync { () -> SystemMediaCommandResult in
            if let projection = remoteProjection {
                guard let targetDeviceId = projection.targetDeviceId,
                      CoordinationService.shared.sendCommandFromActive(
                          targetDeviceId: targetDeviceId,
                          expectedGeneration: projection.expectedGeneration,
                          command: command
                      ) else {
                    return .failed
                }
                return .success
            }
            _ = execute(local)
            return .success
        }
    }

    private func observeSystemVolume() {
        volumeControl.startObserving { [weak self] volume in
            self?.emit(.systemVolumeChanged(volume))
        }
    }

    /// Publishes the song, or the controlled device's while another device is
    /// controlled. Called whenever what the song is may have changed; the
    /// artwork follows once it is at hand.
    @MainActor
    func publishCoreNowPlaying(_ payload: HostNowPlayingInfo, on session: any SystemMediaSession) {
        let previous = coreNowPlaying
        let changedSession = coreMediaSession !== session
        coreNowPlaying = payload
        coreMediaSession = session
        if changedSession || previous?.songId != payload.songId || previous?.artworkUrl != payload.artworkUrl ||
            previous?.title != payload.title || previous?.artist != payload.artist || previous?.album != payload.album {
            updateNowPlayingInfo()
        } else {
            updateNowPlayingPlaybackInfo()
        }
    }

    @MainActor
    func clearCoreNowPlaying() {
        guard coreNowPlaying != nil else { return }
        clearNowPlayingInfo()
        coreNowPlaying = nil
        coreMediaSession = nil
    }

    private var displayedMetadata: AudioMetadata {
        if let remoteProjection { return remoteProjection.metadata }
        if let coreNowPlaying {
            return AudioMetadata(title: coreNowPlaying.title, artist: coreNowPlaying.artist,
                album: coreNowPlaying.album, duration: coreNowPlaying.durationSec, artworkUrl: coreNowPlaying.artworkUrl,
                coverArtId: NowPlayingArtworkSource.coverArtId(in: coreNowPlaying.artworkUrl))
        }
        return metadata
    }

    private func updateNowPlayingInfo() {
        nowPlayingRevision += 1
        let revision = nowPlayingRevision
        artworkGeneration.update(revision)
        artworkPublishedStages.removeAll()
        let coverArtId = currentNowPlayingCoverArtId()
        dynamicCoverRegistry.begin(coverArtId: coverArtId)
        LockScreenArtworkDemand.shared.setCurrentCover(coverArtId)
        artworkTask?.cancel()
        artworkTask = nil

        guard hasNowPlayingContent() else {
            // An entry without a song would be a blank card, and on a Mac the
            // app would still be what the media keys address.
            publishedArtworkSource = nil
            publishNowPlaying(nil)
            return
        }
        // The same cover stays up while it is prepared again.
        let artworkSource = displayedMetadata.artworkUrl.map { NowPlayingArtworkSource(url: $0, coverArtId: coverArtId) }
        let keepsArtwork = publishedArtworkSource == artworkSource
        if !keepsArtwork { publishedArtworkSource = nil }
        var info = SystemNowPlayingInfo(
            title: displayedMetadata.title,
            artist: displayedMetadata.artist,
            album: displayedMetadata.album,
            duration: nil,
            elapsed: 0,
            rate: 0,
            artwork: keepsArtwork ? nowPlaying?.artwork : nil,
            animatedArtwork: keepsArtwork ? nowPlaying?.animatedArtwork ?? [:] : [:]
        )
        applyNowPlayingPlaybackFields(to: &info)
        publishNowPlaying(info)

        if let artworkSource { loadNowPlayingArtwork(artworkSource, revision: revision) }
    }

    /// Whether there is a song to show: the loaded one, the one a restored
    /// queue is paused on (it has its metadata but no player yet), or the one
    /// the controlled device plays.
    private func hasNowPlayingContent() -> Bool {
        let displayed = displayedMetadata
        let hasText = [displayed.title, displayed.artist, displayed.album]
            .contains { !($0 ?? "").isEmpty }
        return hasText || (remoteProjection == nil && player != nil)
    }

    /// Brings the entry's position, duration and state up to date after a
    /// state change, a seek or the end of a song. It never creates an entry:
    /// the song's own update does, and a card with only a position is blank.
    private func updateNowPlayingPlaybackInfo() {
        dispatchMain { [weak self] in
            guard let self, var info = self.nowPlaying else { return }
            self.applyNowPlayingPlaybackFields(to: &info)
            self.publishNowPlaying(info)
        }
    }

    private func handleCoverImageCached(_ notification: Notification) {
        guard let cachedCoverArtId = notification.userInfo?[
            ImageCacheNotification.coverArtIdKey
        ] as? String,
              cachedCoverArtId == currentNowPlayingCoverArtId(),
              displayedMetadata.artworkUrl != nil,
              nowPlaying != nil else {
            return
        }
        updateNowPlayingInfo()
    }

    private func currentNowPlayingCoverArtId() -> String? {
        if let coverArtId = displayedMetadata.coverArtId, !coverArtId.isEmpty {
            return coverArtId
        }
        return NowPlayingArtworkSource.coverArtId(in: displayedMetadata.artworkUrl)
    }

    private func loadNowPlayingArtwork(_ source: NowPlayingArtworkSource, revision: Int) {
        let coverArtId = source.coverArtId
        let needsOriginal = LockScreenArtworkSettings.shared.value.immersiveEnabled || LockScreenArtworkDemand.shared.requested
        let cache = ImageCacheManager(db: databaseManager.dbPool, storage: storage)
        let publication = coverArtId.map { cache.publicationToken(for: $0) }
        let client = artworkClient
        artworkTask = Task.detached { [weak self] in
            guard let self else { return }
            func publish(_ data: Data, original: Bool) {
                guard !Task.isCancelled, let image = LockScreenArtworkRenderer.decode(data) else { return }
                self.publishNowPlayingArtwork(image, data: data, source: source,
                    revision: revision, originalReady: original)
            }
            if let id = coverArtId, let cached = cache.readCoverImage(coverArtId: id) {
                publish(cached.data, original: CoverImageQuality.isOriginal(cached.quality))
                if !needsOriginal || CoverImageQuality.isOriginal(cached.quality) { return }
            }
            do {
                let size = needsOriginal ? "original" : "800"
                if let id = coverArtId, let publication {
                    _ = try await cache.downloadCoverImage(coverArtId: id, size: size, expectedPublication: publication)
                    if let cached = cache.readCoverImage(coverArtId: id) {
                        publish(cached.data, original: CoverImageQuality.isOriginal(cached.quality))
                    }
                } else if let url = URL(string: source.url), ["https", "http"].contains(url.scheme) {
                    let (data, _) = try await client.data(from: needsOriginal ? CoverImageQuality.unrestrictedURL(url) : url)
                    publish(data, original: needsOriginal)
                }
            } catch {
                NativeLogger.shared.warn("Artwork load failed: \(error.localizedDescription)", source: "NowPlayingArtwork")
            }
        }
    }

    private func logNowPlayingArtworkDiagnostics(_ phase: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let info = self.nowPlaying
            NativeLogger.shared.info(
                "diagnostics phase=\(phase) \(PlatformApplication.artworkDiagnostics) "
                    + "supported=\((self.coreMediaSession ?? self.systemMedia).supportedAnimatedArtwork) "
                    + "lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled) "
                    + "thermal=\(ProcessInfo.processInfo.thermalState.rawValue) "
                    + "revision=\(self.nowPlayingRevision) staticInstalled=\(info?.artwork != nil) "
                    + "tallInstalled=\(info?.animatedArtwork[.tall] != nil) squareInstalled=\(info?.animatedArtwork[.square] != nil)",
                source: "NowPlayingArtwork"
            )
        }
    }

    private func publishNowPlayingArtwork(
        _ image: CGImage, data: Data, source: NowPlayingArtworkSource, revision: Int, originalReady: Bool
    ) {
        let sourceDimensions = CoverImageQuality.dimensions(data)
        let staticImage = PlatformImage.make(cgImage: image)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.nowPlayingRevision == revision,
                var info = self.nowPlaying
            else { return }
            info.artwork = staticImage
            if !originalReady { info.animatedArtwork = [:] }
            self.publishedArtworkSource = source
            // The entry went out before the artwork was at hand. Bring its
            // position and state up to date as well, or the system would jump
            // back to where the song was when the entry was published.
            self.applyNowPlayingPlaybackFields(to: &info)
            self.publishNowPlaying(info)
            self.logNowPlayingArtworkDiagnostics("ordinary-published")
            for format in ["1:1", "3:4"] {
                LockScreenArtworkDiagnostics.shared.update(format,
                    ["sourceQuality": originalReady ? "originalReady" : "waitingForOriginal",
                     "sourcePixels": "\(sourceDimensions?.width ?? image.width)×\(sourceDimensions?.height ?? image.height)",
                     "decodedPixels": "\(image.width)×\(image.height) (max 1200px)"])
            }
            guard originalReady else { return }

            let options = LockScreenArtworkSettings.shared.value
            guard options.immersiveEnabled || LockScreenArtworkDemand.shared.requested else { return }
            var variants: [(LockScreenArtworkFormat, SystemAnimatedArtwork.Shape?)] =
                (self.coreMediaSession ?? self.systemMedia).supportedAnimatedArtwork.map { ($0 == .tall ? .tall : .square, $0) }
            if variants.isEmpty && LockScreenArtworkDemand.shared.requested { variants = [(.square, nil)] }
            if !options.immersiveEnabled, let preferred = variants.first { variants = [preferred] }
            let observations = variants.map { format, shape in
                (format, shape, LockScreenArtworkRequests.shared.target(portrait: !format.isSquare))
            }
            let budget = LockScreenArtworkRequests.budgetBytes
            let locked = options.immersiveEnabled
            self.artworkPreparationQueue.async { [weak self] in
                guard let self, let sourceSize = LockScreenArtworkResolution.sourceSize(data) else { return }
                let current = { [artworkGeneration = self.artworkGeneration] in artworkGeneration.contains(revision) }
                LockScreenArtworkStore.shared.restoreCached(data: data, shouldContinue: current) { assets in
                    DispatchQueue.main.async {
                        guard self.nowPlayingRevision == revision else { return }
                        for asset in assets {
                            let shape = observations.first { $0.0.label == asset.format.label }?.1
                            self.deliverImmersiveArtwork(asset, shape: shape, revision: revision)
                        }
                    }
                    // Cache restoration/publication is independent of generation policy.
                    guard LockScreenArtworkMotionPolicy.shared.allowsStaticGeneration else { return }
                    // A fullscreen consumer accepts existing files of any size/aspect.
                    // Only the lock-screen producer may request an upgraded format.
                    if !locked && assets.contains(where: { !$0.motion }) && (assets.contains(where: { $0.motion && $0.backend != "camera" }) || !LockScreenArtworkDemand.shared.dynamicRequested) { return }
                    let existing = !locked ? assets.max(by: { ($0.motion ? 1 : 0) < ($1.motion ? 1 : 0) }) : nil
                    let jobs = existing.map { asset in [(asset.format, observations.first { $0.0.label == asset.format.label }?.1, (size: CGSize(width: asset.format.width, height: asset.format.height), origin: "reused-existing-video"))] } ?? observations
                    for (format, shape, target) in jobs {
                        guard current() else { continue }
                        guard let plan = LockScreenArtworkResolution.plan(source: sourceSize,
                            target: target.size, portrait: !format.isSquare, budgetBytes: budget) else {
                            LockScreenArtworkDiagnostics.shared.update(format.label,
                                ["resolutionReason": "resource-or-hardware-unavailable", "outputPixels": "unavailable", "targetOrigin": target.origin])
                            continue
                        }
                        guard let decoded = LockScreenArtworkRenderer.decode(data, maxPixelSize: plan.decodeLimit) else {
                            LockScreenArtworkDiagnostics.shared.update(format.label, ["resolutionReason": "source-decode-failed"])
                            continue
                        }
                        LockScreenArtworkDiagnostics.shared.update(format.label,
                            ["targetOrigin": target.origin, "targetPixels": "\(target.size.width)×\(target.size.height)",
                             "outputPixels": "\(plan.format.width)×\(plan.format.height)", "resolutionReason": plan.reason,
                             "decodedPixels": "\(decoded.width)×\(decoded.height)", "algorithm": "minimal-extension-v2"])
                        self.prepareImmersiveArtwork(decoded, data: data, format: plan.format, shape: shape, revision: revision, existing: assets, allowLegacyReuse: !locked, consumerMotion: !locked || format.label == observations.first?.0.label)
                    }
                }
            }
        }
    }

    private func deliverImmersiveArtwork(
        _ asset: LockScreenArtworkAsset, shape: SystemAnimatedArtwork.Shape?, revision: Int
    ) {
        guard nowPlayingRevision == revision else { return }
        let stage = asset.motion ? (asset.backend == "camera" ? 1 : 2) : 0
        dynamicCoverRegistry.publish(asset, format: asset.format.consumerFormat, rank: stage)
        NotificationCenter.default.post(name: .aonsokuDynamicArtworkChanged, object: self)
        let options = LockScreenArtworkSettings.shared.value
        guard options.immersiveEnabled, !asset.motion || (options.dynamicEnabled && LockScreenArtworkMotionPolicy.shared.allowsPlayback), let shape else { return }
        let stageKey = "\(revision)-\(asset.format.label)"
        guard stage >= (artworkPublishedStages[stageKey] ?? -1) else { return }
        artworkPublishedStages[stageKey] = stage
        guard var info = nowPlaying else { return }
        info.animatedArtwork[shape] = SystemAnimatedArtwork(
            id: asset.id,
            preview: PlatformImage.make(cgImage: asset.preview),
            onPreviewRequest: { size in
                NativeLogger.shared.info(
                    "\(asset.format.label) preview requested revision=\(revision) size=\(size)",
                    source: "NowPlayingArtwork")
                DispatchQueue.main.async {
                    LockScreenArtworkRequests.shared.record(format: asset.format, size: size, kind: "preview")
                }
            },
            requestVideo: { size, completion in
                let started = Date()
                DispatchQueue.main.async {
                    LockScreenArtworkRequests.shared.record(format: asset.format, size: size, kind: "video")
                }
                NativeLogger.shared.info(
                    "\(asset.format.label) video requested revision=\(revision) size=\(size)",
                    source: "NowPlayingArtwork")
                asset.requestVideo { url in
                    if url == nil {
                        NativeLogger.shared.warn(
                            "\(asset.format.label) video unavailable; using system fallback",
                            source: "NowPlayingArtwork")
                    }
                    let bytes =
                        url.flatMap {
                            try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        } ?? 0
                    NativeLogger.shared.info(
                        "\(asset.format.label) video returned revision=\(revision) local=\(url?.isFileURL ?? false) bytes=\(bytes) elapsedMs=\(Int(Date().timeIntervalSince(started) * 1000))",
                        source: "NowPlayingArtwork")
                    LockScreenArtworkDiagnostics.shared.update(asset.format.label,
                        ["systemVideo": url == nil ? "unavailable" : "delivered",
                         "systemBackend": asset.backend, "bytes": "\(bytes)",
                         "requestMs": "\(Int(Date().timeIntervalSince(started) * 1000)) ms"])
                    completion(url)
                }
            }
        )
        LockScreenArtworkDiagnostics.shared.update(asset.format.label,
            ["publishedRevision": "\(revision)", "publishedBackend": asset.backend,
             "publishedMode": asset.motion ? "motion" : "static",
             "publishedReason": asset.analysisReason ?? "disk-cache",
             "motionAmplitude": "\(asset.parameters.amplitude)×",
             "motionSpeed": "\(asset.parameters.speed)×",
             "loopDuration": "\(asset.motion ? asset.parameters.duration : 2) s",
             "asset": String(asset.id.prefix(45))])
        applyNowPlayingPlaybackFields(to: &info)
        publishNowPlaying(info)
        NativeLogger.shared.info(
            "\(asset.format.label) artwork published revision=\(revision)",
            source: "NowPlayingArtwork")
        NativeLogger.shared.info("backend=\(asset.backend) motion=\(asset.motion) analysis=\(asset.analysisReason ?? "cached")", source: "NowPlayingArtwork")
        logNowPlayingArtworkDiagnostics("\(asset.format.label)-published")
    }

    private func prepareImmersiveArtwork(
        _ image: CGImage, data: Data, format: LockScreenArtworkFormat, shape: SystemAnimatedArtwork.Shape?, revision: Int, existing: [LockScreenArtworkAsset], allowLegacyReuse: Bool, consumerMotion: Bool
    ) {
        let prepared: (LockScreenArtworkAsset?) -> Void = { [weak self] asset in
            guard let asset else { return }
            DispatchQueue.main.async { self?.deliverImmersiveArtwork(asset, shape: shape, revision: revision) }
        }
            let reusableDepth = allowLegacyReuse ? existing.first(where: { $0.motion && $0.backend != "camera" && $0.format.label == format.label }) : nil
            let options = LockScreenArtworkSettings.shared.value
            let policy = LockScreenArtworkMotionPolicy.shared
            let target = policy.effectiveTier ?? LockScreenArtworkTier.automatic(memory: ProcessInfo.processInfo.physicalMemory)
            var tier = target
            if ((options.immersiveEnabled && options.dynamicEnabled) || (consumerMotion && LockScreenArtworkDemand.shared.dynamicRequested)) && !LockScreenArtworkStore.shared.hasReadyVideo(data: data, format: format, backend: target.backend),
                let available = LockScreenArtworkModelManager.shared.availableTier(upTo: target) {
                tier = available
            }
            let motion = ((options.immersiveEnabled && options.dynamicEnabled) || (consumerMotion && LockScreenArtworkDemand.shared.dynamicRequested)) && policy.allowsPlayback
            let backend = tier.backend
            LockScreenArtworkDiagnostics.shared.update(format.label,
                ["targetTier": target.rawValue, "selectedTier": tier.rawValue,
                 "policy": policy.generationReason])
            if motion && reusableDepth == nil && policy.allowsGeneration
                && LockScreenArtworkModelManager.shared.modelURL(target) == nil
                && !LockScreenArtworkStore.shared.hasReadyVideo(data: data, format: format, backend: target.backend) {
                LockScreenArtworkModelManager.shared.request(target, automatic: true)
            }
            let current = { [artworkGeneration] in artworkGeneration.contains(revision) }
            let motionCurrent = { current() && ((LockScreenArtworkSettings.shared.value.immersiveEnabled && LockScreenArtworkSettings.shared.value.dynamicEnabled) || (consumerMotion && LockScreenArtworkDemand.shared.dynamicRequested)) }
            let store = LockScreenArtworkStore.shared
            let afterStatic: (LockScreenArtworkAsset?) -> Void = { staticAsset in
                prepared(staticAsset)
                if let reusableDepth {
                    reusableDepth.retainedStaticAsset = staticAsset
                    prepared(reusableDepth); return
                }
                guard motion, motionCurrent() else { return }
                let prepareDepth = {
                    store.prepare(data: data, source: image, format: format,
                        motion: true, backend: backend, shouldContinue: motionCurrent) { depthAsset in
                        guard let depthAsset, depthAsset.motion, depthAsset.backend != "camera" else { return }
                        depthAsset.retainedStaticAsset = staticAsset
                        prepared(depthAsset)
                        store.retireCameraVideo(for: depthAsset)
                    }
                }
                if store.hasReadyVideo(data: data, format: format, backend: backend) {
                    prepareDepth()
                    return
                }
                let afterCamera: (LockScreenArtworkAsset?) -> Void = { cameraAsset in
                    cameraAsset?.retainedStaticAsset = staticAsset
                    prepared(cameraAsset)
                    guard motionCurrent() else { return }
                    prepareDepth()
                }
                if let cachedCamera = existing.first(where: { $0.motion && $0.backend == "camera" && $0.format == format }) { afterCamera(cachedCamera) }
                else { store.prepare(data: data, source: image, format: format, motion: true, backend: "camera", shouldContinue: motionCurrent, completion: afterCamera) }
            }
            if let cachedStatic = existing.first(where: { !$0.motion && $0.format == format }) { afterStatic(cachedStatic) }
            else { store.prepare(data: data, source: image, format: format, shouldContinue: current, completion: afterStatic) }
    }

    private func clearNowPlayingInfo() {
        artworkGeneration.update(nowPlayingRevision + 1)
        dynamicCoverRegistry.begin(coverArtId: nil)
        LockScreenArtworkDemand.shared.setCurrentCover(nil)
        publishedArtworkSource = nil
        nowPlayingRevision += 1
        artworkTask?.cancel()
        artworkTask = nil
        publishNowPlaying(nil)
    }

    /// Hands the entry to the system and remembers what it was told. Main
    /// thread only.
    private func publishNowPlaying(_ info: SystemNowPlayingInfo?) {
        // Nothing was published, so there is nothing to withdraw.
        if info == nil, nowPlaying == nil { return }
        nowPlaying = info
        (coreMediaSession ?? systemMedia).publish(
            info,
            state: info == nil ? .stopped : systemPlaybackState()
        )
    }

    /// What the system is told about playback: the controlled device's while
    /// another one is controlled, otherwise this device's intent, so an
    /// automatic load or recovery still reads as playing.
    private func systemPlaybackState() -> SystemPlaybackState {
        if let projection = remoteProjection {
            return projection.isPlaying ? .playing : .paused
        }
        if let coreNowPlaying { return coreNowPlaying.isPlaying ? .playing : .paused }
        return wantsPlayback ? .playing : .paused
    }

    private func applyNowPlayingPlaybackFields(
        to info: inout SystemNowPlayingInfo
    ) {
        if let projection = remoteProjection {
            info.duration = projection.duration > 0 ? projection.duration : nil
            info.elapsed = projection.position
            info.rate = projection.isPlaying && !projection.isWaiting ? 1 : 0
            return
        }

        if let coreNowPlaying {
            info.duration = coreNowPlaying.durationSec > 0 ? coreNowPlaying.durationSec : nil
            info.elapsed = coreNowPlaying.positionSec
            info.rate = coreNowPlaying.isPlaying ? coreNowPlaying.playbackRate : 0
            return
        }
        info.duration = duration > 0 ? duration : nil
        info.elapsed = currentTime
        info.rate = player?.timeControlStatus == .playing && !isWaitingForAudio ? 1 : 0
    }

    private func emitPlaybackState(
        _ state: AudioPlaybackSnapshot.State,
        force: Bool = false
    ) {
        switch state {
        case .playing:
            wantsPlayback = true
        case .idle, .paused, .stopped, .ended, .failed:
            wantsPlayback = false
        case .loading:
            break
        }
        if !force && playbackState == state { return }
        playbackState = state
        emit(.playbackStateChanged(state, requestId: currentRequestId))
        updateNowPlayingPlaybackInfo()
        publishStateUpdate()
        NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: self)
    }

    private func donatePlayingAlbum() {
        guard SiriAlbumSuggestions.isAvailable, remoteProjection == nil else { return }
        guard let song = currentQueueSong, let albumID = song.albumId, !albumID.isEmpty else {
            lastSuggestedAlbum = nil
            return
        }
        guard lastSuggestedAlbum != albumID, let credentials = KeychainManager.retrieve() else { return }
        lastSuggestedAlbum = albumID
        let startedAt = Date()
        Task.detached(priority: .utility) { [databaseManager, storage] in
            await SiriAlbumSuggestions.donate(
                song: song, startedAt: startedAt, credentials: credentials, db: databaseManager, storage: storage
            )
        }
    }

    private func emitProgress() {
        emit(.progress(
            currentTime: currentTime,
            duration: duration,
            bufferedTime: bufferedTime,
            requestId: currentRequestId
        ))
        publishStateUpdate()
    }

    private func emitDuration() {
        guard duration > 0 else { return }
        emit(.durationChanged(duration, requestId: currentRequestId))
    }

    private func emitError(
        code: String,
        message: String,
        requestId: String? = nil
    ) {
        NativeLogger.shared.error("[\(code)] \(message)", source: "AudioService")
        emit(.error(
            code: code,
            message: message,
            requestId: requestId ?? currentRequestId
        ))
    }

    private func emit(_ event: AudioServiceEvent) {
        switch event {
        case let .bufferingChanged(isBuffering, _):
            noteWaitingForAudio(isBuffering, republishes: true)
        case let .playbackStateChanged(state, _):
            // The state change republishes the entry itself.
            noteWaitingForAudio(state == .loading, republishes: false)
        default:
            break
        }
        let handlers = listenerQueue.sync { Array(listeners.values) }
        for handler in handlers { handler(event) }
    }

    /// Keeps the Now Playing clock in step with the app's, which stands still
    /// while this device waits for audio, as `PlayerStore` counts it, and runs
    /// on from the current position after. A recovery's stall changes no state
    /// while the player may still report playing, so a buffering event
    /// republishes the entry, when that starts or stops its clock, and
    /// tells coordination, so that a device controlling this one does too.
    private func noteWaitingForAudio(_ isWaiting: Bool, republishes: Bool) {
        dispatchMain { [weak self] in
            guard let self, self.isWaitingForAudio != isWaiting else { return }
            self.isWaitingForAudio = isWaiting
            guard republishes else { return }
            NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: self)
            guard var info = self.nowPlaying else { return }
            let rate = info.rate
            self.applyNowPlayingPlaybackFields(to: &info)
            if info.rate != rate { self.publishNowPlaying(info) }
        }
    }

    private func publishStateUpdate() {
        dispatchMain { [weak self] in
            guard let self else { return }
            let snapshot = self.playbackSnapshot()
            let handlers = self.listenerQueue.sync {
                Array(self.stateListeners.values)
            }
            for handler in handlers { handler(snapshot) }
        }
    }

    /// Persists the queue and tells event subscribers, state listeners and
    /// `.aonsokuAudioStateDidChange` observers that its contents or modes
    /// changed. The queue engine delegate uses it for every content change.
    private func publishQueueChange(reason: String) {
        queueRevision += 1
        persistence.markStateDirty()
        emit(.queueContentsChanged(reason: reason))
        publishStateUpdate()
        NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: self)
    }

    private var currentTime: Double {
        // A freshly installed item reports zero while it seeks to the queue's
        // start position. Publish that position from the first loading update.
        if let seek = queueStartSeek { return seek.time.seconds }
        if let position = playbackSeek?.positionBeforeReload { return position }
        // A reload replaces the player's item, and a player reports the time
        // of the item it holds: zero until the saved position is sought. The
        // song has not moved, so keep reporting (and saving) where recovery
        // is about to seek to. A Mac recovers the moment it wakes, which makes
        // sleeping or quitting in this window an ordinary thing to do.
        if isRecoveryReload,
           let resume = recoveryController.resumePosition?.seconds,
           resume.isFinite, resume >= 0 {
            return resume
        }
        guard let player else { return savedRestoreTime ?? 0 }
        let seconds = player.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    private var previousTrackPosition: Double {
        // A new or recovering item can report zero while it seeks to the song's position.
        queueStartSeek?.time.seconds
            ?? playbackSeek?.time.seconds
            ?? pausedResumePosition?.seconds
            ?? currentTime
    }

    /// The in-app scrubber and lyrics follow the audible output. The media
    /// position used for seeks, persistence and handoff stays on the item timeline.
    func presentationClock() -> PlaybackClock? {
        guard let player else {
            guard isQueueActive else { return nil }
            return PlaybackClock(position: currentTime, duration: duration, rate: 0)
        }
        let rate = player.timeControlStatus == .playing && queueStartSeek == nil && !isSeeking && !isRecoveryReload
            ? Double(player.rate) : 0
        let latency = rate > 0 ? audioSession.airPlayOutputLatency : 0
        let delay = latency.isFinite && latency > 0 ? latency * rate : 0
        return PlaybackClock(position: currentTime - delay, duration: duration, rate: rate)
    }

    private var duration: Double {
        let itemDuration = playerItem?.duration.seconds ?? 0
        if itemDuration.isFinite, itemDuration > 0 { return itemDuration }
        return loadedDuration ?? 0
    }

    private var bufferedTime: Double {
        playerItem?.loadedTimeRanges.compactMap { range -> Double? in
            guard let value = range.timeRangeValue as CMTimeRange? else { return nil }
            let end = value.start.seconds + value.duration.seconds
            return end.isFinite ? end : nil
        }.max() ?? 0
    }

    private var isAtEnd: Bool {
        duration > 0 && currentTime >= duration - 0.25
    }

    private var isPlayerAtEnd: Bool {
        guard let item = playerItem,
              item.duration.isValid,
              !item.duration.isIndefinite,
              item.duration.seconds > 0 else { return false }
        let current = player?.currentTime().seconds ?? 0
        return item.duration.seconds - current < 1.0
    }

    private func isPositionWithinLoadedRanges(_ positionSeconds: Double) -> Bool {
        guard let item = playerItem, !item.loadedTimeRanges.isEmpty else { return true }
        return item.loadedTimeRanges.contains { range in
            let timeRange = range.timeRangeValue
            let start = timeRange.start.seconds
            let end = start + timeRange.duration.seconds
            return positionSeconds >= start && positionSeconds < end + 1.0
        }
    }

    private func handleStall(player: AVPlayer, generation: Int) {
        guard generation == playbackGeneration,
              player === self.player,
              recoveryController.isMonitoringProgress,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        if let item = playerItem,
           finishExhaustedQueueTail(player: player, item: item) { return }

        recoveryController.triggerRecovery(
            currentTime: player.currentTime(),
            generation: generation,
            sourceKind: recoverySourceKind()
        )
    }

    private func handleGhostPlayback(
        player: AVPlayer,
        item: AVPlayerItem,
        generation: Int
    ) {
        guard generation == playbackGeneration,
              player === self.player,
              item === playerItem,
              recoveryController.isMonitoringProgress,
              currentSourceKind != "radio",
              item.isPlaybackBufferEmpty else { return }
        if finishExhaustedQueueTail(player: player, item: item) { return }
        guard !isPlayerAtEnd else { return }

        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let positionIsBuffered = item.loadedTimeRanges.contains { range in
            let timeRange = range.timeRangeValue
            let start = timeRange.start.seconds
            let end = start + timeRange.duration.seconds
            return position >= start && position < end
        }
        guard !positionIsBuffered else { return }

        recoveryController.triggerRecovery(
            currentTime: player.currentTime(),
            generation: generation,
            sourceKind: recoverySourceKind()
        )
    }

    private func checkEndOfStreamFallback(player: AVPlayer) {
        if let item = playerItem,
           finishExhaustedQueueTail(player: player, item: item) { return }
        if let item = playerItem,
           recoverTruncatedCachedItem(item: item, player: player, generation: playbackGeneration) {
            return
        }
        let shouldEnd = endOfStreamTracker.shouldAdvanceQueue(
            now: Date(),
            isQueueActive: isQueueActive,
            isWaiting: player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            bufferIsEmpty: playerItem?.isPlaybackBufferEmpty ?? false,
            position: player.currentTime().seconds,
            duration: duration
        )
        guard shouldEnd else { return }
        NativeLogger.shared.info(
            "End of stream detected after prolonged empty-buffer stall.",
            source: "AudioService"
        )
        handleEnded()
    }

    /// Looks for the end of the stream once a second while the player waits
    /// for data with an empty buffer, as the periodic time observer does while
    /// the clock runs. Stops once the player plays, pauses or holds another
    /// item. Each wait starts it afresh, so it always watches the latest item;
    /// the tracker keeps how long the stall has lasted.
    private func startWaitingChecks(player: AVPlayer, item: AVPlayerItem, generation: Int) {
        stopWaitingChecks()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self, weak player, weak item] in
            guard let self else { return }
            guard let player,
                  let item,
                  generation == self.playbackGeneration,
                  player === self.player,
                  item === self.playerItem,
                  player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                self.stopWaitingChecks()
                return
            }
            guard !self.isSeeking,
                  !self.isRecoveryReload,
                  self.queueStartSeek == nil,
                  item.isPlaybackBufferEmpty else { return }
            self.checkEndOfStreamFallback(player: player)
        }
        waitingCheckTimer = timer
        timer.resume()
    }

    private func stopWaitingChecks() {
        waitingCheckTimer?.cancel()
        waitingCheckTimer = nil
    }

    private func finishExhaustedQueueTail(player: AVPlayer, item: AVPlayerItem) -> Bool {
        guard isQueueActive, wantsPlayback,
              recoveryController.isMonitoringProgress,
              currentSourceKind != "radio",
              player === self.player, item === playerItem,
              !isSeeking, !isRecoveryReload,
              QueueEndOfStreamPolicy.hasExhaustedReportedTail(
                position: player.currentTime().seconds,
                metadataDuration: loadedDuration ?? metadata.duration ?? 0,
                bufferedEnd: bufferedTime
              ) else { return false }
        NativeLogger.shared.info(
            "Reported track duration and loaded buffer exhausted; finishing without recovery.",
            source: "AudioService"
        )
        handleEnded()
        return true
    }

    private func checkBufferPositionCoherence(
        player: AVPlayer,
        item: AVPlayerItem,
        generation: Int
    ) {
        guard !isSeeking, !isRecoveryReload else {
            bufferMismatchFirstSeen = nil
            return
        }
        guard currentSourceKind != "radio" else { return }
        guard !isPlayerAtEnd else {
            bufferMismatchFirstSeen = nil
            return
        }
        guard player.timeControlStatus == .playing, !item.isPlaybackBufferEmpty else {
            bufferMismatchFirstSeen = nil
            return
        }

        let position = player.currentTime().seconds
        guard position.isFinite, position > 5 else {
            bufferMismatchFirstSeen = nil
            return
        }
        guard !isPositionWithinLoadedRanges(position) else {
            bufferMismatchFirstSeen = nil
            return
        }

        if let firstSeen = bufferMismatchFirstSeen {
            guard Date().timeIntervalSince(firstSeen) >= 1.5 else { return }
            bufferMismatchFirstSeen = nil
            handleBufferPositionMismatch(player: player, generation: generation)
        } else {
            bufferMismatchFirstSeen = Date()
        }
    }

    private func handleBufferPositionMismatch(player: AVPlayer, generation: Int) {
        guard generation == playbackGeneration,
              player === self.player,
              recoveryController.isMonitoringProgress else { return }
        if let item = playerItem,
           finishExhaustedQueueTail(player: player, item: item) { return }

        // Loaded ranges describe available media, not the end of the song.
        // Keep the current position even when the mismatch is near the tail.
        NativeLogger.shared.warn(
            "Playback position is outside loaded ranges; recovering at the current position.",
            source: "AudioService"
        )
        recoveryController.triggerRecovery(
            currentTime: player.currentTime(),
            generation: generation,
            sourceKind: recoverySourceKind(),
            requiresReload: true
        )
    }

    private func resolve(_ source: AudioSource) throws -> (url: URL, kind: String) {
        switch source {
        case .nativeFile(let uri, let songId):
            guard let url = URL(string: uri), url.isFileURL else {
                throw AudioServiceError(
                    code: "invalid_source",
                    message: "Native audio source must be a file URL."
                )
            }
            if sourceResolver.isUsableCachedFile(at: url) {
                return (url, "native-file")
            }
            if let songId,
               let resolved = sourceResolver.resolveSource(for: QueueSong(
                   id: songId, title: "", artist: "", album: "", duration: 0,
                   streamUrl: LibraryMediaReference(songID: songId).urlString,
                   cachedFileUri: uri
               )) {
                return resolved
            }
            throw AudioServiceError(
                code: "invalid_source",
                message: "Native audio source is unavailable or unusable."
            )
        case .blob(let url, _), .radio(let url, _):
            guard let resolved = URL(string: url) else {
                throw AudioServiceError(code: "invalid_source", message: "Invalid audio URL.")
            }
            return (resolved, Self.sourceKind(source))
        case .stream(let rawURL, let songId):
            if let songId,
               let resolved = sourceResolver.resolveSource(
                   for: QueueSong(
                       id: songId,
                       title: "",
                       artist: "",
                       album: "",
                       duration: 0,
                       streamUrl: rawURL
                   )
               ) {
                return resolved
            }
            guard let url = URL(string: rawURL) else {
                throw AudioServiceError(code: "invalid_source", message: "Invalid stream URL.")
            }
            return (url, "stream")
        }
    }

    private func startBackgroundCache(songId: String) {
        guard sourceResolver.cachedFile(songId: songId) == nil else { return }
        guard backgroundCacheSongIds.insert(songId).inserted else { return }
        downloadManager.download(songId: songId)
    }

    private func cachedItemIsTruncated(_ item: AVPlayerItem) -> Bool {
        guard currentSourceKind == "native-file" else { return false }
        let expected = loadedDuration ?? metadata.duration ?? 0
        let actual = item.duration.seconds
        // Unknown/zero server durations cannot establish completeness. Allow
        // normal metadata rounding and small encoder/container differences.
        return expected.isFinite && expected > 0 && actual.isFinite && actual > 0
            && expected - actual > max(2, expected * 0.01)
    }

    private func rejectCurrentCachedFile() {
        guard currentSourceKind == "native-file", let url = currentSourceURL else { return }
        // The repair download may already have replaced this path while the
        // rejected player item is still waiting for its scheduled reload.
        if let item = playerItem, rejectedCachedPlayerItem === item { return }
        rejectedCachedPlayerItem = playerItem
        sourceResolver.rejectCachedFile(at: url)
        NativeLogger.shared.warn(
            "Rejecting unusable audio cache; recovery will resolve another source.",
            source: "AudioService"
        )
        if let songId = currentQueueSong?.id ?? currentSource.flatMap(Self.songId),
           sourceResolver.cachedFile(songId: songId) == nil,
           cacheRepairAttemptedSongIds.insert(songId).inserted {
            startBackgroundCache(songId: songId)
        }
    }

    private func recoverTruncatedCachedItem(
        item: AVPlayerItem,
        player: AVPlayer,
        generation: Int
    ) -> Bool {
        guard generation == playbackGeneration,
              item === playerItem, player === self.player,
              recoveryController.isMonitoringProgress,
              cachedItemIsTruncated(item) else { return false }
        // Multiple status/end callbacks for the rejected item must neither
        // consume another retry nor advance the logical queue.
        if rejectedCachedPlayerItem === item { return true }
        let position = queueStartSeek?.time ?? recoveryController.resumePosition ?? item.currentTime()
        player.pause()
        pendingItemSeek = nil
        isRecoveryReload = false
        rejectCurrentCachedFile()
        if case .level2 = recoveryController.state {
            recoveryController.reloadDidComplete(success: false, generation: generation)
        } else {
            recoveryController.triggerRecovery(
                currentTime: position, generation: generation,
                sourceKind: .nativeFile, requiresReload: true
            )
        }
        return true
    }

    private func recoverStreamAfterCacheComplete(songId: String) {
        guard isQueueActive,
              queueEngine.currentSong?.id == songId,
              let player,
              let playerItem,
              recoveryController.isMonitoringProgress,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              playerItem.isPlaybackBufferEmpty else { return }
        // Cache completion says nothing about the stream's playback position.
        // Reload through the resolver, which can now use the completed file.
        recoveryController.triggerRecovery(
            currentTime: player.currentTime(),
            generation: playbackGeneration,
            sourceKind: recoverySourceKind(),
            requiresReload: true
        )
    }

    private func recoverySourceKind() -> RecoverySourceKind {
        switch currentSourceKind {
        case "radio": return .radio
        case "native-file": return .nativeFile
        default: return .stream
        }
    }

    private func cachedFile(
        songId: String,
        fileURL: URL,
        contentType: String?,
        lastModifiedAt: Double?
    ) -> CachedAudioFile {
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: fileURL.path
        )
        return CachedAudioFile(
            songId: songId,
            uri: fileURL.absoluteString,
            contentType: contentType,
            sizeBytes: (attributes?[.size] as? NSNumber)?.int64Value,
            lastModifiedAt: lastModifiedAt
        )
    }

    private func fireSleepTimer(reason: String) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndDate = nil
        sleepTimerMode = "duration"
        player?.pause()
        recoveryController.reportUserPause()
        emitPlaybackState(.paused)
        emit(.sleepTimerFired(reason: reason))
    }

    private func makeTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: max(0, seconds), preferredTimescale: 600)
    }

    private func dispatchMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() }
        else { DispatchQueue.main.async(execute: work) }
    }

    private func dispatchMainSync<Result>(_ work: () -> Result) -> Result {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func invalidateRemoteCommands() {
        remoteCommandGenerationLock.withLock {
            remoteCommandGeneration += 1
        }
        remoteCommandQueue.async { [weak self] in
            guard let self else { return }
            let pending = self.pendingRemoteCommands
            self.pendingRemoteCommands.removeAll()
            for command in pending { command.completion(false) }
        }
    }

    private func isRemoteCommandCurrent(_ generation: Int) -> Bool {
        remoteCommandGenerationLock.withLock {
            remoteCommandGeneration == generation
        }
    }

    private static func sourceKind(_ source: AudioSource) -> String {
        switch source {
        case .radio: return "radio"
        case .nativeFile: return "native-file"
        case .stream, .blob: return "stream"
        }
    }

    private static func songId(_ source: AudioSource) -> String? {
        switch source {
        case .stream(_, let songId),
             .blob(_, let songId),
             .nativeFile(_, let songId):
            return songId
        case .radio(_, let radioId):
            return radioId
        }
    }

    private static func queueSong(
        source: AudioSource,
        metadata: AudioMetadata,
        fallbackId: String
    ) -> QueueSong {
        let sourceURL: String
        let id: String
        switch source {
        case .stream(let url, let songId), .blob(let url, let songId):
            sourceURL = url
            id = songId ?? fallbackId
        case .nativeFile(let uri, let songId):
            sourceURL = uri
            id = songId ?? fallbackId
        case .radio(let url, let radioId):
            sourceURL = url
            id = radioId ?? fallbackId
        }
        return QueueSong(
            id: id,
            title: metadata.title ?? "",
            artist: metadata.artist ?? "",
            album: metadata.album ?? "",
            duration: metadata.duration ?? 0,
            coverArtId: metadata.coverArtId,
            streamUrl: sourceURL
        )
    }
}

extension AudioService: NativeQueueEngineDelegate {
    func queueEngine(
        _ engine: NativeQueueEngine,
        loadSong song: QueueSong,
        autoplay: Bool?,
        startTime: Double?
    ) {
        queueRevision += 1
        CarPlayLibraryProvider.recordPlayed(songId: song.id, database: databaseManager.dbPool)
        loadQueueSong(song, autoplay: autoplay, startTime: startTime)
    }

    func queueEngine(
        _ engine: NativeQueueEngine,
        didAdvanceTo index: Int,
        songId: String,
        reason: QueueAdvanceReason
    ) {
        persistence.markStateDirty()
        emit(.queueStateChanged(
            index: index,
            songId: songId,
            reason: reason.rawValue,
            isInUserQueue: engine.isInUserQueue
        ))
        publishStateUpdate()
        NotificationCenter.default.post(name: .aonsokuAudioStateDidChange, object: self)
    }

    func queueEngine(
        _ engine: NativeQueueEngine,
        didChangeContents reason: String
    ) {
        publishQueueChange(reason: reason)
        dispatchMain { [weak self] in self?.scheduleNextItemPreload() }
    }

    func queueEngineDidExhaustQueue(_ engine: NativeQueueEngine) {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.isHandlingQueueEnd = false
            self.invalidateNextItemPreload(removeFromQueue: true)
            if let entry = self.scrobbleBuffer.stopTracking() {
                self.scrobbleSubmitter.submitIfEligible(
                    entry: entry,
                    songDurationSeconds: self.scrobbleBuffer.lastEntryDuration ?? 0
                )
            }
            self.player?.pause()
            self.player?.seek(to: .zero) { [weak self] _ in
                guard let self else { return }
                self.persistence.updateProgress(0)
                self.persistence.flushNow()
                self.emitProgress()
                self.updateNowPlayingPlaybackInfo()
            }
            self.emitPlaybackState(.ended, force: true)
            self.emit(.ended(reason: "finished", requestId: self.currentRequestId))
        }
    }

    func queueEngine(
        _ engine: NativeQueueEngine,
        seekToStart song: QueueSong
    ) {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.isHandlingQueueEnd = false
            if self.player == nil {
                guard self.isQueueActive else { return }
                self.savedRestoreTime = nil
                self.pausedResumePosition = nil
                self.publishSeekPosition()
            } else {
                self.seek(to: 0)
            }
        }
    }
}

extension AudioService: PlaybackRecoveryDelegate {
    func recoverySeek(
        _ controller: PlaybackRecoveryController,
        to time: CMTime,
        generation: Int
    ) {
        guard generation == playbackGeneration, let player else { return }
        let revision = controller.revision
        guard controller.isCurrentAttempt(generation: generation, revision: revision) else { return }
        if let item = playerItem,
           finishExhaustedQueueTail(player: player, item: item) { return }
        if case .level1(let attempt) = controller.state {
            emit(.recoveryAttempt(level: 1, attempt: attempt, maxAttempts: 3))
        }
        seekWhenReady(
            to: time,
            on: player,
            generation: generation,
            isCurrent: { controller.isCurrentAttempt(generation: generation, revision: revision) }
        ) { [weak self, weak player] finished in
            guard finished,
                  let self,
                  let player,
                  generation == self.playbackGeneration,
                  controller.isCurrentAttempt(generation: generation, revision: revision) else { return }
            player.play()
        }
    }

    func recoveryReload(
        _ controller: PlaybackRecoveryController,
        generation: Int,
        savedPosition: CMTime
    ) {
        let revision = controller.revision
        guard generation == playbackGeneration,
              controller.isCurrentAttempt(generation: generation, revision: revision) else { return }
        if let player, let item = playerItem,
           finishExhaustedQueueTail(player: player, item: item) { return }
        var retryingLocalItem = false
        if case .level2(let attempt) = controller.state {
            emit(.recoveryAttempt(level: 2, attempt: attempt, maxAttempts: 2))
            retryingLocalItem = attempt > 1
        }

        if currentSourceKind == "native-file",
           let item = playerItem,
           item.status == .failed || cachedItemIsTruncated(item)
                || retryingLocalItem {
            // Retry a stalled local item once, then stop resolving that same
            // file. A failed or demonstrably short item is rejected at once.
            rejectCurrentCachedFile()
        }
        let queueSong = isQueueActive
            ? stateQueue.sync(execute: { queueEngine.currentSong })
            : nil
        let source = currentSource

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.sourceResolver.invalidateCredentialsCache()
            let resolved: (url: URL, kind: String)?
            if let song = queueSong {
                resolved = self.sourceResolver.resolveSource(for: song)
            } else if let source,
                      let source = try? self.resolve(source) {
                resolved = source
            } else {
                resolved = nil
            }
            DispatchQueue.main.async {
                guard generation == self.playbackGeneration,
                      controller.isCurrentAttempt(generation: generation, revision: revision) else { return }
                guard let resolved, let player = self.player else {
                    controller.reloadDidComplete(
                        success: false,
                        generation: generation
                    )
                    return
                }
                self.isRecoveryReload = true
                self.invalidateNextItemPreload(removeFromQueue: true)
                self.removePlayerObservers()
                let item = self.makePlayerItem(
                    url: resolved.url,
                    kind: resolved.kind
                )
                guard self.replaceCurrentItem(item, on: player) else {
                    self.isRecoveryReload = false
                    controller.reloadDidComplete(
                        success: false,
                        generation: generation
                    )
                    return
                }
                self.playerItem = item
                self.currentSourceURL = resolved.url
                self.currentSourceKind = resolved.kind
                self.observe(item: item, player: player, generation: generation)
                self.scheduleNextItemPreload()
                self.seekWhenReady(
                    to: savedPosition,
                    on: player,
                    generation: generation,
                    isCurrent: {
                        controller.isCurrentAttempt(generation: generation, revision: revision)
                    }
                ) { [weak self, weak player] finished in
                    guard let self,
                          let player,
                          generation == self.playbackGeneration,
                          item === self.playerItem,
                          controller.isCurrentAttempt(generation: generation, revision: revision) else { return }
                    self.isRecoveryReload = false
                    let rawSavedSeconds = savedPosition.seconds
                    let savedSeconds = rawSavedSeconds.isFinite
                        ? max(0, rawSavedSeconds)
                        : 0
                    let actualSeconds = player.currentTime().seconds
                    let itemDuration = item.duration.seconds
                    let metadataDuration = self.metadata.duration ?? 0
                    let savedPositionIsValid =
                        PlaybackRecoverySeekValidation.acceptsSavedPosition(
                            seekFinished: finished,
                            savedPosition: savedSeconds,
                            actualPosition: actualSeconds,
                            loadedRangeContainsPosition: self
                                .isPositionWithinLoadedRanges(savedSeconds),
                            itemDuration: itemDuration,
                            metadataDuration: metadataDuration
                        )

                    if savedPositionIsValid {
                        player.play()
                        controller.reloadDidComplete(
                            success: true,
                            generation: generation
                        )
                        return
                    }

                    // Retry the saved position instead of restarting the song
                    // or treating an unbuffered seek as the end of the track.
                    controller.reloadDidComplete(success: false, generation: generation)
                }
            }
        }
    }

    func recoveryExhausted(
        _ controller: PlaybackRecoveryController,
        generation: Int
    ) {
        guard generation == playbackGeneration else { return }
        isRecoveryReload = false
        if isQueueActive, stateQueue.sync(execute: { queueEngine.hasNext }) {
            stateQueue.async { [weak self] in self?.queueEngine.skipToNext() }
        } else {
            emitError(
                code: "recovery_failed",
                message: "Playback recovery exhausted all attempts."
            )
            emitPlaybackState(.failed, force: true)
        }
    }

    func recoverySetBuffering(
        _ controller: PlaybackRecoveryController,
        isBuffering: Bool
    ) {
        emit(.bufferingChanged(isBuffering, requestId: currentRequestId))
    }

    func recoveryDidBegin(_ controller: PlaybackRecoveryController) {
        emitPlaybackState(.loading)
        scrobbleBuffer.pauseTracking()
    }

    func recoveryDidSucceed(_ controller: PlaybackRecoveryController) {
        scrobbleBuffer.resumeTracking()
        recoveryController.startProgressMonitoring(
            generation: playbackGeneration,
            sourceKind: recoverySourceKind(),
            currentTime: player?.currentTime() ?? .zero
        )
    }
}

extension AudioService: NativeDownloadManagerDelegate {
    func downloadManager(
        _ manager: NativeDownloadManager,
        didProgress songId: String,
        requestId: String?,
        loaded: Int64,
        total: Int64
    ) {
        dispatchMain { [weak self] in
            guard let self,
                  requestId != nil || !self.backgroundCacheSongIds.contains(songId) else { return }
            self.emit(.downloadProgress(
                songId: songId,
                requestId: requestId,
                loaded: loaded,
                total: total
            ))
        }
    }

    func downloadManager(
        _ manager: NativeDownloadManager,
        didComplete songId: String,
        requestId: String?,
        fileUrl: URL,
        contentType: String,
        sizeBytes: Int64
    ) {
        CarPlayLibraryProvider.recordCached(songId: songId, size: Int(sizeBytes), database: databaseManager.dbPool)
        let file = CachedAudioFile(
            songId: songId,
            uri: fileUrl.absoluteString,
            contentType: contentType,
            sizeBytes: sizeBytes,
            lastModifiedAt: Date().timeIntervalSince1970 * 1000
        )
        dispatchMain { [weak self] in
            guard let self else { return }
            self.sourceResolver.acceptDownloadedFile(at: fileUrl)
            if requestId == nil, self.backgroundCacheSongIds.remove(songId) != nil {
                self.emit(.streamCacheCompleted(songId: songId, file: file))
                self.recoverStreamAfterCacheComplete(songId: songId)
            } else {
                self.emit(.downloadCompleted(
                    songId: songId,
                    requestId: requestId,
                    file: file
                ))
            }
        }
    }

    func downloadManager(
        _ manager: NativeDownloadManager,
        didFail songId: String,
        requestId: String?,
        error: Error
    ) {
        dispatchMain { [weak self] in
            guard let self else { return }
            if requestId == nil, self.backgroundCacheSongIds.remove(songId) != nil {
                NativeLogger.shared.warn(
                    "Background cache failed for \(songId): \(error.localizedDescription)",
                    source: "AudioService"
                )
                return
            }
            self.emit(.downloadFailed(
                songId: songId,
                requestId: requestId,
                message: error.localizedDescription
            ))
        }
    }
}

private struct PlaylistEntryIdentifier: Decodable {
    let id: String
}

private extension SongRecord {
    var queueSong: QueueSong {
        return QueueSong(
            id: id,
            title: title,
            artist: artist ?? "",
            artistId: artistId,
            album: album ?? "",
            albumId: albumId,
            duration: Double(duration),
            coverArtId: coverArt ?? albumId,
            streamUrl: LibraryMediaReference(songID: id).urlString
        )
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

public extension Notification.Name {
    static let aonsokuAudioStateDidChange = Notification.Name(
        "AonsokuAudioServiceStateDidChange"
    )
}

// MARK: - CarPlay transport-independent API

extension AudioService {
    private func cancelCarPlaySelection() {
        if Thread.isMainThread { cancelCarPlayRequests() }
        else { DispatchQueue.main.async { self.cancelCarPlayRequests() } }
    }

    public func carPlaySnapshot(
        queueOffset: Int = 0, queueLimit: Int = 100,
        _ completion: @escaping (CarPlayPlaybackSnapshot) -> Void
    ) {
        precondition(Thread.isMainThread)
        if usesCorePlayback {
            MainActor.assumeIsolated {
                if let corePlayerStore, !corePlayerStore.isRadio {
                    completion(corePlayerStore.coreCarPlaySnapshot(offset: queueOffset, limit: queueLimit))
                    return
                }
                completion(CarPlayPlaybackSnapshot(title: metadata.title, isPlaying: wantsPlayback, currentTime: currentTime,
                    isRemote: false, shuffle: false, repeatMode: "off", queueOffset: 0, queueTotal: 0, queue: []))
            }
            return
        }
        let isPlaying = player?.timeControlStatus == .playing
        let isRemote = remoteProjection != nil
        let currentTime = self.currentTime
        stateQueue.async {
            let engine = self.queueEngine
            let revision = self.queueRevision
            var entries: [CarPlayQueueEntry] = []
            let offset = max(0, queueOffset)
            let limit = max(1, queueLimit)
            let currentCount = !engine.isInUserQueue && engine.currentSong != nil ? 1 : 0
            if offset == 0, !engine.isInUserQueue, let song = engine.currentSong {
                entries.append(CarPlayQueueEntry(id: song.id, title: song.title, artist: song.artist,
                    isCurrent: true, index: engine.currentIndex, isUserQueue: false, revision: revision))
            }
            entries += engine.userQueue.enumerated().dropFirst(max(0, offset - currentCount))
                .prefix(max(0, limit - entries.count)).map { index, song in
                CarPlayQueueEntry(id: song.id, title: song.title, artist: song.artist,
                    isCurrent: engine.isInUserQueue && index == 0, index: index, isUserQueue: true, revision: revision)
            }
            let start = min(engine.currentIndex + 1, engine.contextSongs.count)
            let contextOffset = start + max(0, offset - currentCount - engine.userQueue.count)
            entries += engine.contextSongs.enumerated().dropFirst(contextOffset).prefix(max(0, limit - entries.count)).map { index, song in
                CarPlayQueueEntry(id: song.id, title: song.title, artist: song.artist,
                    isCurrent: false, index: index, isUserQueue: false, revision: revision)
            }
            let snapshot = CarPlayPlaybackSnapshot(title: engine.currentSong?.title,
                isPlaying: isPlaying, currentTime: currentTime, isRemote: isRemote, shuffle: engine.isShuffleActive,
                repeatMode: engine.loopState.rawValue, queueOffset: offset,
                queueTotal: currentCount + engine.userQueue.count + engine.contextSongs.count - start, queue: entries)
            DispatchQueue.main.async { completion(snapshot) }
        }
    }

    public func performCarPlay(_ command: CarPlayPlaybackCommand,
                               completion: @escaping (Result<Void, Error>) -> Void) {
        precondition(Thread.isMainThread)
        if usesCorePlayback {
            MainActor.assumeIsolated {
                guard let corePlayerStore else { completion(.failure(CarPlayError.unavailable)); return }
                corePlayerStore.performCoreCarPlay(command, completion: completion)
            }
            return
        }
        guard remoteProjection == nil else { completion(.failure(CarPlayError.remotePlayback)); return }
        cancelCarPlaySelection()
        stateQueue.async {
            guard self.remoteProjection == nil else {
                DispatchQueue.main.async { completion(.failure(CarPlayError.remotePlayback)) }; return
            }
            switch command {
            case .play: self.play()
            case .pause: self.pause()
            case .next: self.skipToNext()
            case .previous: self.skipToPrevious()
            case .shuffle(let enabled): self.setShuffle(enabled)
            case .repeatMode(let mode): self.setRepeatMode(AudioRepeatMode(rawValue: mode) ?? .off)
            case .queueEntry(let entry):
                let songs = entry.isUserQueue ? self.queueEngine.userQueue : self.queueEngine.contextSongs
                guard entry.revision == self.queueRevision, songs.indices.contains(entry.index),
                      songs[entry.index].id == entry.id else {
                    DispatchQueue.main.async { completion(.failure(CarPlayError.staleSelection)) }; return
                }
                if entry.isUserQueue { self.queueEngine.playUserQueueAtIndex(entry.index) }
                else { self.queueEngine.playAtIndex(entry.index, startTime: nil) }
                self.persistence.markStateDirty()
                self.publishQueueChange(reason: "queue-edit")
            }
            DispatchQueue.main.async { completion(.success(())) }
        }
    }

    public func playCarPlayLibrary(_ route: CarPlayLibraryRoute, pageOffset: Int, pageLimit: Int = 40,
                                    index: Int, expectedId: String, sourceName: String,
                                    completion: @escaping (Result<Void, Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard remoteProjection == nil else { completion(.failure(CarPlayError.remotePlayback)); return }
        cancelCarPlayRequests()
        let generation = carPlaySelectionGeneration
        carPlaySelectionCompletion = completion
        let startedAt = Date()
        NativeLogger.shared.info("CarPlay selection started generation=\(generation)", source: "CarPlay")
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.carPlaySelectionGeneration == generation,
                self.carPlaySelectionCompletion != nil else { return }
            self.carPlaySelectionTask?.cancel()
            self.carPlaySelectionGeneration += 1
            self.finishCarPlaySelection(.failure(CarPlayError.selectionTimedOut))
            NativeLogger.shared.warn("CarPlay selection timed out generation=\(generation)", source: "CarPlay")
        }
        carPlaySelectionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        carPlaySelectionTask = Task { @MainActor in
            do {
                let songs = try await self.carPlayLibrary.selection(route, pageOffset: pageOffset, pageLimit: pageLimit,
                    index: index, expectedId: expectedId)
                try Task.checkCancellation()
                guard self.carPlaySelectionGeneration == generation, self.remoteProjection == nil else {
                    throw CancellationError()
                }
                let queueIndex: Int
                let sourceId: AudioQueueSource?
                switch route {
                case .album(let id): queueIndex = index; sourceId = AudioQueueSource(type: "album", id: id)
                case .playlist(let id): queueIndex = index; sourceId = AudioQueueSource(type: "playlist", id: id)
                default: queueIndex = index - pageOffset; sourceId = nil
                }
                if self.usesCorePlayback {
                    guard let store = self.corePlayerStore else { throw CarPlayError.unavailable }
                    try await store.playCoreCarPlayLibrary(songs, index: queueIndex, source: sourceId, name: sourceName)
                    guard self.carPlaySelectionGeneration == generation else { return }
                    self.finishCarPlaySelection(.success(()))
                    return
                }
                self.stateQueue.async {
                    guard self.carPlaySelectionGeneration == generation, self.remoteProjection == nil else { return }
                    self.isQueueActive = true
                    self.queueEngine.setContextQueue(songs: songs, currentIndex: queueIndex, autoplay: true, startTime: nil,
                        sourceId: sourceId.map { QueueSourceId(type: $0.type, id: $0.id) }, sourceName: sourceName)
                    self.persistence.markStateDirty()
                    DispatchQueue.main.async {
                        guard self.carPlaySelectionGeneration == generation else { return }
                        self.finishCarPlaySelection(.success(()))
                        NativeLogger.shared.info(
                            "CarPlay selection accepted generation=\(generation) elapsed=\(Date().timeIntervalSince(startedAt))",
                            source: "CarPlay")
                    }
                }
            } catch {
                // A superseded task must never complete a newer selection.
                guard self.carPlaySelectionGeneration == generation else { return }
                self.finishCarPlaySelection(.failure(error))
                NativeLogger.shared.warn(
                    "CarPlay selection failed generation=\(generation) elapsed=\(Date().timeIntervalSince(startedAt))",
                    source: "CarPlay")
            }
        }
    }

    private func finishCarPlaySelection(_ result: Result<Void, Error>) {
        precondition(Thread.isMainThread)
        carPlaySelectionTimeout?.cancel()
        carPlaySelectionTimeout = nil
        carPlaySelectionTask = nil
        let completion = carPlaySelectionCompletion
        carPlaySelectionCompletion = nil
        completion?(result)
    }

    public func cancelCarPlayRequests() {
        precondition(Thread.isMainThread)
        carPlaySelectionGeneration += 1
        carPlaySelectionTask?.cancel()
        // Release the CarPlay row immediately, even if a DB read has not returned.
        finishCarPlaySelection(.failure(CancellationError()))
    }
}

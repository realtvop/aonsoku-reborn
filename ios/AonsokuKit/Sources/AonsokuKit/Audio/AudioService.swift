import AonsokuCoreGenerated
import AVFoundation
import Foundation

extension AVPlayerItem {
    /// A transcode's file often carries no length, so AVPlayer guesses one from
    /// the bit rate at its start: the clock then stops short of the audio and
    /// seeks land in the wrong place. Reading a local file through is cheap.
    static func forPlayback(_ url: URL) -> AVPlayerItem {
        AVPlayerItem(asset: AVURLAsset(
            url: url,
            options: url.isFileURL ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
        ))
    }
}

public final class AudioService: NSObject, @unchecked Sendable {
    public typealias EventHandler = @Sendable (AudioServiceEvent) -> Void
    typealias PlayerFactory = (AVPlayerItem) -> AVPlayer
    typealias PlayerItemFactory = (URL) -> AVPlayerItem

    private let audioSession: PlaybackAudioSession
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
    private let databaseManager: DatabaseManager
    /// The album last offered to Siri, so each album is donated once per run.
    @MainActor private var lastSuggestedAlbum: String?
    private let sourceResolver: NativeSourceResolver
    private let storage: StorageLayout
    private let downloadManager: NativeDownloadManager
    private let legacyPlayback: LegacyPlaybackState
    private let recoveryController: PlaybackRecoveryController
    private let playerFactory: PlayerFactory
    private let playerItemFactory: PlayerItemFactory
    private let listenerQueue = DispatchQueue(
        label: "com.aonsoku.AudioService.listeners"
    )

    private var listeners: [UUID: EventHandler] = [:]
    private var stateListeners: [UUID: @Sendable (AudioPlaybackSnapshot) -> Void] = [:]
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var pendingItemSeek: (() -> Void)?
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
    private var pausedResumePosition: CMTime?
    private var sleepTimer: Timer?
    private var sleepTimerEndDate: Date?
    private var sleepTimerMode = "duration"
    private var isInForeground = true
    private var started = false

    public override convenience init() {
        self.init(databaseManager: .shared)
    }

    init(
        databaseManager: DatabaseManager,
        storage: StorageLayout = .current,
        sourceResolver: NativeSourceResolver? = nil,
        downloadManager: NativeDownloadManager? = nil,
        recoveryController: PlaybackRecoveryController = PlaybackRecoveryController(),
        playerItemFactory: @escaping PlayerItemFactory = { .forPlayback($0) },
        playerFactory: @escaping PlayerFactory = { AVQueuePlayer(items: [$0]) },
        artworkClient: HTTPClient = NetworkService.shared.client(),
        audioSession: PlaybackAudioSession = PlatformAudio.makeSession(),
        volumeControl: OutputVolumeControlling = PlatformAudio.makeVolumeControl(),
        systemMedia: SystemMediaSession = PlatformSystemMedia.makeSession(),
        carPlayLibrary: CarPlayLibraryProvider? = nil
    ) {
        let sourceResolver = sourceResolver ?? NativeSourceResolver(storage: storage)
        self.audioSession = audioSession
        self.volumeControl = volumeControl
        self.systemMedia = systemMedia
        self.carPlayLibrary = carPlayLibrary ?? CarPlayLibraryProvider(
            db: databaseManager.dbPool, credentials: { KeychainManager.retrieve() })
        self.databaseManager = databaseManager
        self.storage = storage
        self.sourceResolver = sourceResolver
        self.downloadManager = downloadManager ?? NativeDownloadManager(storage: storage)
        self.recoveryController = recoveryController
        self.playerFactory = playerFactory
        self.playerItemFactory = playerItemFactory
        self.artworkClient = artworkClient
        self.legacyPlayback = LegacyPlaybackState(db: databaseManager.dbPool)
        super.init()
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
            self.registerAudioSessionObservers()
            self.registerRemoteCommands()
            self.observeSystemVolume()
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
        recoveryController.setBackground(true)
    }

    /// The machine woke or the network moved to another interface, so the
    /// connections opened before may be dead without anything having failed
    /// yet. Radio recovery that is waiting for its backoff, or has an
    /// attempt under way, tries again at once. A stream that is playing
    /// normally and playback that already failed are left alone: only the
    /// user's play starts the latter again.
    public func connectionMayHaveChanged() {
        dispatchMain { [weak self] in
            guard let self else { return }
            self.recoveryController.connectionMayHaveChanged(
                generation: self.playbackGeneration
            )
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
        }
    }

    public func applicationWillTerminate() {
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

                self.currentRequestId = request.requestId
                self.currentSource = request.source
                self.currentSourceURL = resolved.url
                self.currentSourceKind = resolved.kind
                self.metadata = request.metadata
                self.loadedDuration = request.metadata.duration
                self.installPlayer(
                    url: resolved.url,
                    kind: resolved.kind,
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
                let resumePosition = self.pausedResumePosition
                    ?? self.recoveryController.resumePosition
                    ?? self.makeTime(self.currentTime)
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
                let needsReload = self.player != nil
                    && self.playerItem?.status == .failed
                if needsReload {
                    // Do not play an unusable item before its saved-position
                    // reload, or wait for another stall/status notification.
                    self.player?.pause()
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
            self.recoveryController.reportUserPause()
            self.isRecoveryReload = false
            self.isSeeking = false
            self.player?.pause()
            self.emitPlaybackState(.paused)
        }
    }

    public func stop() {
        cancelCarPlaySelection()
        dispatchMain { [weak self] in
            guard let self else { return }
            self.pendingItemSeek = nil
            self.pausedResumePosition = nil
            self.player?.pause()
            self.recoveryController.reportUserPause()
            if let player = self.player {
                self.isSeeking = true
                player.seek(to: .zero) { [weak self] _ in
                    guard let self else { return }
                    self.isSeeking = false
                    self.emitProgress()
                    self.updateNowPlayingPlaybackInfo()
                }
            }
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

    public func updateMetadata(_ metadata: AudioMetadata) {
        dispatchMain { [weak self] in
            self?.metadata = metadata
            self?.loadedDuration = metadata.duration
            self?.updateNowPlayingInfo()
        }
    }

    public func clear() {
        cancelCarPlaySelection()
        dispatchMain { [weak self] in
            guard let self else { return }
            self.clearPlayer(deactivateSession: true)
            self.currentSource = nil
            self.currentSourceURL = nil
            self.currentSourceKind = nil
            self.metadata = AudioMetadata()
            self.loadedDuration = nil
            self.playbackState = .idle
            self.emitPlaybackState(.idle, force: true)
            self.clearNowPlayingInfo()
        }
    }

    public func playbackSnapshot() -> AudioPlaybackSnapshot {
        dispatchMainSync {
            AudioPlaybackSnapshot(
                state: playbackState,
                currentTime: currentTime,
                duration: duration,
                bufferedTime: bufferedTime,
                metadata: metadata
            )
        }
    }

    func debugSnapshot() -> AudioDebugSnapshot {
        dispatchMainSync {
            let recoveryState: String
            switch recoveryController.state {
            case .idle: recoveryState = "idle"
            case .level1(let attempt): recoveryState = "level1 (attempt \(attempt))"
            case .level2(let attempt): recoveryState = "level2 (attempt \(attempt))"
            case .gaveUp: recoveryState = "gaveUp"
            }
            let displayMetadata = metadata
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
                repeatMode: "off",
                shuffleEnabled: false,
                queueIndex: 0,
                queueItemCount: 0,
                queue: [],
                userQueue: [],
                isRadio: true
            )
        }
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
        }
    }

    public var sleepTimerRemaining: Double {
        sleepTimerEndDate.map { max(0, $0.timeIntervalSinceNow) } ?? 0
    }

    /// Installs the requested item while retaining the long-lived player.
    private func installPlayer(url: URL, kind: String?, autoplay: Bool) {
        beginPlayerItemTransition()
        wantsPlayback = autoplay
        currentSourceURL = url
        currentSourceKind = kind

        let item = makePlayerItem(url: url, kind: kind)
        if let player {
            player.pause()
            if !replaceCurrentItem(item, on: player) {
                self.player = nil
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
            // Keep the item available for the end-of-stream handling.
            queuePlayer.actionAtItemEnd = .pause
        }
        playerItem = item
        observe(item: item, player: activePlayer, generation: playbackGeneration)
        updateNowPlayingInfo()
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
        // A Companion preview is never cached on the device.
        guard !source.urlOrPath.hasPrefix("/"), !CompanionPreviewSong.isPreviewId(source.songId),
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
        playbackGeneration += 1
        pausedResumePosition = nil
        isSeeking = false
        isRecoveryReload = false
        removePlayerObservers()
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
                self.pendingItemSeek?()
                switch item.status {
                case .readyToPlay:
                    self.emitDuration()
                    if player.timeControlStatus == .playing {
                        self.emitPlaybackState(.playing)
                    }
                case .failed:
                    guard self.recoveryController.isMonitoringProgress else { return }
                    self.recoveryController.triggerRecovery(
                        currentTime: player.currentTime(),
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
                    self.emit(.bufferingChanged(false, requestId: self.currentRequestId))
                    self.emitPlaybackState(.playing)
                case .paused:
                    if self.playbackState != .ended,
                       self.playbackState != .stopped,
                       self.playbackState != .failed {
                        self.emitPlaybackState(self.wantsPlayback ? .loading : .paused)
                    }
                case .waitingToPlayAtSpecifiedRate:
                    self.emit(.bufferingChanged(true, requestId: self.currentRequestId))
                    self.emitPlaybackState(.loading)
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
                if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    self.handleStall(player: player, generation: generation)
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
            guard !self.isSeeking, !self.isRecoveryReload else { return }
            if !item.isPlaybackBufferEmpty,
               self.recoveryController.isMonitoringProgress,
               player.timeControlStatus == .playing {
                self.recoveryController.reportProgress(
                    at: player.currentTime(),
                    generation: generation
                )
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

    private func clearPlayer(deactivateSession: Bool) {
        wantsPlayback = false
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

    private func handleEnded() {
        recoveryController.stopProgressMonitoring()
        recoveryController.reset()
        if sleepTimerMode == "endOfTrack" {
            fireSleepTimer(reason: "endOfTrack")
            return
        }
        player?.pause()
        player?.seek(to: .zero) { [weak self] _ in
            guard let self else { return }
            self.emitProgress()
            self.updateNowPlayingPlaybackInfo()
        }
        emitPlaybackState(.ended, force: true)
        emit(.ended(reason: "finished", requestId: currentRequestId))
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

    /// Takes over the queue another app left on this device, to be imported by
    /// the core once. Does nothing for an empty queue.
    @discardableResult
    func adoptPlaybackState(_ state: PlaybackPersistState) -> Bool {
        guard !state.contextSongs.isEmpty else { return false }
        do {
            try legacyPlayback.save(state)
        } catch {
            NativeLogger.shared.warn(
                "Failed to save the adopted queue: \(error.localizedDescription)",
                source: "AudioService"
            )
            return false
        }
        return true
    }

    /// The queue the native player persisted before the core took over, for the
    /// core's one-time import.
    func legacyPlaybackForCore() -> PlaybackPersistState? {
        legacyPlayback.load()
    }

    func clearImportedPlaybackState() throws {
        try legacyPlayback.clear()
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

    /// A media key, Control Center, the Lock Screen or headphones, while the
    /// native player (radio) owns the system media session. Song playback
    /// receives its commands through the core's system media port.
    private func handleSystemMediaCommand(
        _ command: SystemMediaCommand
    ) -> SystemMediaCommandResult {
        switch command {
        case .play: runLocal { self.play() }
        case .pause: runLocal { self.pause() }
        case .togglePlayPause:
            runLocal { if self.wantsPlayback { self.pause() } else { self.play() } }
        case .stop, .nextTrack, .previousTrack, .changePlaybackPosition, .toggleLike: .failed
        }
    }

    private func runLocal(_ work: () -> Void) -> SystemMediaCommandResult {
        // The system may call from any thread; playback state belongs to the main one.
        dispatchMainSync { () -> SystemMediaCommandResult in
            work()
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

    /// Whether there is something to show: the loaded station or the song
    /// the core or a controlled device plays.
    private func hasNowPlayingContent() -> Bool {
        let displayed = displayedMetadata
        let hasText = [displayed.title, displayed.artist, displayed.album]
            .contains { !($0 ?? "").isEmpty }
        return hasText || player != nil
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
            // A Companion preview's cover comes as bytes from the device's own
            // connection: never a token URL, the cover cache or the immersive
            // lock-screen artwork.
            if let id = coverArtId, CompanionPreviewSong.isPreviewId(id) {
                if let data = await CompanionPreviewArtwork.shared.data(for: id) { publish(data, original: false) }
                return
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
        if let coreNowPlaying { return coreNowPlaying.isPlaying ? .playing : .paused }
        return wantsPlayback ? .playing : .paused
    }

    private func applyNowPlayingPlaybackFields(
        to info: inout SystemNowPlayingInfo
    ) {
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

    /// Offers the album of a song that started playing to Siri, once per
    /// album in a row, so Siri can suggest playing it again.
    @MainActor
    func donateSiriAlbum(for song: QueueSong) {
        guard SiriAlbumSuggestions.isAvailable else { return }
        guard let albumID = song.albumId, !albumID.isEmpty, !CompanionPreviewSong.isPreviewId(albumID) else {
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

    private var currentTime: Double {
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
        guard let player else { return 0 }
        let seconds = player.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    /// The in-app scrubber follows the audible output; nil while the native
    /// player holds nothing (the core owns song playback).
    func presentationClock() -> PlaybackClock? {
        guard let player else { return nil }
        let rate = player.timeControlStatus == .playing && !isSeeking && !isRecoveryReload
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

        recoveryController.triggerRecovery(
            currentTime: player.currentTime(),
            generation: generation,
            sourceKind: recoverySourceKind()
        )
    }

    private func resolve(_ source: AudioSource) throws -> (url: URL, kind: String) {
        switch source {
        case .radio(let url, _):
            guard let resolved = URL(string: url) else {
                throw AudioServiceError(code: "invalid_source", message: "Invalid audio URL.")
            }
            return (resolved, "radio")
        }
    }

    private func recoverySourceKind() -> RecoverySourceKind {
        switch currentSourceKind {
        case "radio": return .radio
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
        if case .level2(let attempt) = controller.state {
            emit(.recoveryAttempt(level: 2, attempt: attempt, maxAttempts: 2))
        }
        let source = currentSource

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let resolved: (url: URL, kind: String)?
            if let source,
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
        emitError(
            code: "recovery_failed",
            message: "Playback recovery exhausted all attempts."
        )
        emitPlaybackState(.failed, force: true)
    }

    func recoverySetBuffering(
        _ controller: PlaybackRecoveryController,
        isBuffering: Bool
    ) {
        emit(.bufferingChanged(isBuffering, requestId: currentRequestId))
    }

    func recoveryDidBegin(_ controller: PlaybackRecoveryController) {
        emitPlaybackState(.loading)
    }

    func recoveryDidSucceed(_ controller: PlaybackRecoveryController) {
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
            guard let self else { return }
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
            self.emit(.downloadCompleted(
                songId: songId,
                requestId: requestId,
                file: file
            ))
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
            self.emit(.downloadFailed(
                songId: songId,
                requestId: requestId,
                message: error.localizedDescription
            ))
        }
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
        MainActor.assumeIsolated {
            if let corePlayerStore, !corePlayerStore.isRadio {
                completion(corePlayerStore.coreCarPlaySnapshot(offset: queueOffset, limit: queueLimit))
                return
            }
            completion(CarPlayPlaybackSnapshot(title: metadata.title, isPlaying: wantsPlayback, currentTime: currentTime,
                isRemote: false, shuffle: false, repeatMode: "off", queueOffset: 0, queueTotal: 0, queue: []))
        }
    }

    /// Whether the song can start now; see `PlayerStore.isSongAvailable`.
    @MainActor
    func canStartCarPlaySong(_ id: String) -> Bool {
        corePlayerStore?.isSongAvailable(id) ?? true
    }

    public func performCarPlay(_ command: CarPlayPlaybackCommand,
                               completion: @escaping (Result<Void, Error>) -> Void) {
        precondition(Thread.isMainThread)
        MainActor.assumeIsolated {
            guard let corePlayerStore else { completion(.failure(CarPlayError.unavailable)); return }
            corePlayerStore.performCoreCarPlay(command, completion: completion)
        }
    }

    public func playCarPlayLibrary(_ route: CarPlayLibraryRoute, pageOffset: Int, pageLimit: Int = 40,
                                    index: Int, expectedId: String, sourceName: String,
                                    completion: @escaping (Result<Void, Error>) -> Void) {
        precondition(Thread.isMainThread)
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
                guard self.carPlaySelectionGeneration == generation else {
                    throw CancellationError()
                }
                let queueIndex: Int
                let sourceId: AudioQueueSource?
                switch route {
                case .album(let id): queueIndex = index; sourceId = AudioQueueSource(type: "album", id: id)
                case .playlist(let id): queueIndex = index; sourceId = AudioQueueSource(type: "playlist", id: id)
                default: queueIndex = index - pageOffset; sourceId = nil
                }
                guard let store = self.corePlayerStore else { throw CarPlayError.unavailable }
                try await store.playCoreCarPlayLibrary(songs, index: queueIndex, source: sourceId, name: sourceName)
                guard self.carPlaySelectionGeneration == generation else { return }
                self.finishCarPlaySelection(.success(()))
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

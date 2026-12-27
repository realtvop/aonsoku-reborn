import AonsokuCoreGenerated
import CryptoKit
import Foundation
import Perception

/// The app's composition root. Creates every store, connects them, and runs
/// the launch, sign-in and sign-out sequences. The SwiftUI app creates one
/// and puts it in the environment.
@MainActor
@Perceptible
public final class AppModel {
    /// `start()` has loaded settings, the language and the session.
    public private(set) var isStarted = false
    /// The signed-in account's stores are running.
    public private(set) var isActive = false
    /// A sign-in that waits for the user to keep or erase the library on
    /// this device. `session.account` is already the new account, but its
    /// stores do not run and the library is untouched until
    /// `confirmAccountSwitch()` or `keepLibraryData()`. `cancelAccountSwitch()`
    /// and `signOut()` drop the request. It survives a relaunch.
    public private(set) var pendingAccountSwitch: AccountSwitchRequest?
    public var isAwaitingAccountDecision: Bool { pendingAccountSwitch != nil }

    @PerceptionIgnored public let services: AppServices
    @PerceptionIgnored public let repository: LibraryRepository
    @PerceptionIgnored public let artwork: ArtworkProvider

    @PerceptionIgnored public let network: NetworkMonitor
    @PerceptionIgnored public let toasts: ToastCenter
    @PerceptionIgnored public let localizer: Localizer
    @PerceptionIgnored public let settings: SettingsStore
    @PerceptionIgnored public let session: SessionStore
    @PerceptionIgnored public let sync: LibrarySyncStore
    @PerceptionIgnored public let home: HomeStore
    @PerceptionIgnored public let pinned: PinnedHomeStore
    @PerceptionIgnored public let trackCovers: AlbumTrackCoverStore
    @PerceptionIgnored public let shuffleExclusions: ShuffleExclusionStore
    @PerceptionIgnored public let favorites: FavoritesStore
    @PerceptionIgnored public let playlists: PlaylistsStore
    @PerceptionIgnored public let radios: RadioStore
    @PerceptionIgnored public let history: ListeningHistoryStore
    @PerceptionIgnored public let player: PlayerStore
    @PerceptionIgnored public let appleHandoff: AppleHandoffService
    @PerceptionIgnored public let lyrics: LyricsStore
    @PerceptionIgnored public let downloads: DownloadsStore
    @PerceptionIgnored public let coordination: CoordinationStore
    @PerceptionIgnored public let desktopMigration: DesktopMigrationStore
    /// The optional Companion Server; its connection belongs to the device.
    @PerceptionIgnored public let companion: CompanionStore
    /// A Companion station playing on this device.
    @PerceptionIgnored public let companionStation: CompanionStationStore

    @PerceptionIgnored private let powerEvents: any SystemPowerEventSource
    @PerceptionIgnored private let reconnectsOnNetworkPathChange: Bool
    @PerceptionIgnored private var powerObservation: ObservationToken?
    @PerceptionIgnored private var accountTransition: Task<Void, Error>?
    @PerceptionIgnored private var activation: Task<Void, Never>?
    @PerceptionIgnored private var smartDownloadsReady = false
    @PerceptionIgnored private var smartDownloadsTask: Task<Void, Never>?
    @PerceptionIgnored private var smartDownloadsGeneration: UInt64 = 0
    @PerceptionIgnored private var smartDownloadsNeedFavoritesReload = false
    @PerceptionIgnored private let favoritesTitleBox: FavoritesTitleBox

    static let libraryOwnerStorageKey = "session.library-owner.v1"
    static let pendingAccountSwitchStorageKey = "session.pending-account-switch.v1"

    public convenience init(services: AppServices = .shared, bundle: Bundle = .main) {
        self.init(
            services: services,
            bundle: bundle,
            network: NetworkMonitor(),
            desktopApp: .current()
        )
    }

    /// - Parameters:
    ///   - desktopApp: the Electron app whose data and downloads can be taken
    ///     over; tests name a scratch one or none, never the user's.
    ///   - powerEvents: where the machine's sleep and wake come from; a Mac
    ///     test host gets none, and iOS suspends the app instead.
    ///   - reconnectsOnNetworkPathChange: whether a network path change checks
    ///     the open connections (see `PlatformPower`).
    init(
        services: AppServices,
        bundle: Bundle,
        network: NetworkMonitor,
        desktopApp: DesktopAppDataReader?,
        powerEvents: any SystemPowerEventSource = PlatformPower.makeSource(),
        reconnectsOnNetworkPathChange: Bool = PlatformPower.reconnectsOnNetworkPathChange
    ) {
        self.services = services
        self.network = network
        self.powerEvents = powerEvents
        self.reconnectsOnNetworkPathChange = reconnectsOnNetworkPathChange
        toasts = ToastCenter()
        let localizer = Localizer(bundle: bundle)
        self.localizer = localizer
        let favoritesTitleBox = FavoritesTitleBox(localizer.t("native.favorites.playlistTitle"))
        self.favoritesTitleBox = favoritesTitleBox
        settings = SettingsStore(preferences: services.preferences)
        session = SessionStore(
            authentication: services.authentication,
            preferences: services.preferences,
            services: services
        )
        let coreLibrary = session.afterCoreStartup(services.coreLibrary)
        let coreSubsonic = session.afterCoreStartup(services.coreSubsonic)
        repository = LibraryRepository(
            connectivity: network.connectivity,
            serverType: { [authentication = services.authentication] in
                authentication.getCredentials()?.serverType
            },
            favoritesPlaylistName: { [favoritesTitleBox] in
                favoritesTitleBox.value
            },
            coreLibrary: coreLibrary,
            coreSubsonic: coreSubsonic,
            coreSyncDate: services.coreLibrarySyncDate,
            onConnectivityFailure: { [weak network] in
                Task { @MainActor in network?.requestFailed() }
            }
        )
        artwork = ArtworkProvider(library: services.library)
        sync = LibrarySyncStore(
            library: services.library,
            settings: settings,
            connectivity: network.connectivity,
            coreSync: services.coreSync,
            coreSyncDate: services.coreLibrarySyncDate,
            coverArtRepository: repository
        )
        home = HomeStore(repository: repository, preferences: services.preferences, coreLibrary: coreLibrary)
        pinned = PinnedHomeStore(preferences: services.preferences, repository: repository)
        trackCovers = AlbumTrackCoverStore(
            settings: settings,
            toasts: toasts,
            coreCoordination: session.afterCoreStartup(services.coreCoordination)
        )
        shuffleExclusions = ShuffleExclusionStore(
            toasts: toasts,
            coreCoordination: session.afterCoreStartup(services.coreCoordination)
        )
        favorites = FavoritesStore(repository: repository)
        playlists = PlaylistsStore(repository: repository)
        radios = RadioStore(repository: repository)
        history = ListeningHistoryStore(
            preferences: services.preferences,
            coreCoordination: session.afterCoreStartup(services.coreCoordination)
        )
        player = PlayerStore(
            audio: services.audio,
            repository: repository,
            settings: settings,
            authentication: services.authentication
        )
        appleHandoff = AppleHandoffService()
        appleHandoff.exportState = { [weak player] in
            try await player?.exportAppleHandoffState()
        }
        appleHandoff.importState = { [weak player] state in
            guard let player else { throw CarPlayError.unavailable }
            try await player.restoreAppleHandoff(state)
        }
        appleHandoff.isReady = { [weak self] in self?.isActive == true }
        lyrics = LyricsStore(
            library: services.library,
            settings: settings,
            preferences: services.preferences
        )
        downloads = DownloadsStore(
            audio: services.audio,
            library: services.library,
            repository: repository,
            settings: settings
        )
        coordination = CoordinationStore(repository: repository)
        desktopMigration = DesktopMigrationStore(
            reader: desktopApp,
            preferences: services.preferences,
            downloads: downloads
        )
        companion = CompanionStore(
            client: session.afterCoreStartup(services.coreCompanion),
            storage: services.coreSecureStorage,
            toasts: toasts
        )
        companionStation = CompanionStationStore(companion: companion, player: player)
        companion.loadLibrarySongs = { [repository] ids in try await repository.songs(ids: ids) }
        companion.libraryArrived = { [weak sync] in sync?.syncArrivals() }
        // Preview covers load with the device's own Companion connection.
        CompanionPreviewArtwork.shared.register { [weak companion] path in
            await companion?.artworkData(path)
        }

        player.corePlayback = session.afterCoreStartup(services.corePlayback)
        player.coreQueue = session.afterCoreStartup(services.coreQueue)
        player.displayPreferences = services.preferences
        services.audio.corePlayerStore = player
        let coreOffline = session.afterCoreStartup(services.coreOffline)
        downloads.coreOffline = coreOffline
        let trackCoverSnapshot = trackCovers.snapshot
        services.audio.carPlayLibrary.useCore(
            repository: repository, offline: coreOffline,
            trackCoverAlbumIds: { trackCoverSnapshot.albumIds }
        )
        player.trackCovers = trackCovers
        player.shuffleExclusions = shuffleExclusions
        player.network = network
        player.downloads = downloads
        network.probe = { [repository] in await repository.isServerReachable() }
        network.onServerChange = { [weak player] in player?.passServerState() }
        sync.trackCovers = trackCovers
        coordination.coreCoordination = session.afterCoreStartup(services.coreCoordination)
        coordination.corePlayback = session.afterCoreStartup(services.corePlayback)
        coordination.coreSession = session.afterCoreStartup(services.coreSession)
        coordination.player = player
        coordination.preferences = services.preferences
        favorites.toasts = toasts
        downloads.favorites = favorites
        downloads.toasts = toasts
        playlists.downloads = downloads
        let desktopLocation = desktopApp?.location
        downloads.desktopLocator = { desktopLocation }
        downloads.onAssetsCleared = { [weak artwork] in
            artwork?.purgeMemory()
        }
        coordination.toasts = toasts
        player.favorites = favorites
        player.toasts = toasts
        player.remote = coordination
        lyrics.serverType = { [weak session] in session?.account?.serverType }
        lyrics.coreLyrics = services.coreLyrics
        lyrics.subsonicLyricsParameters = { [weak session, authentication = services.authentication] in
            authentication.lyricsParameters(activeURL: session?.account?.activeUrl)
        }
        settings.onChange { [weak self] old, new in
            self?.settingsChanged(from: old, to: new)
        }
        history.onLimitChange = { [settings] limit in
            settings.update { $0.history.maxSize = limit }
        }
        shuffleExclusions.onChange = { [weak self] in
            self?.applyShuffleSkip()
        }
        sync.onSyncCompleted { [weak self] in
            self?.librarySyncCompleted()
        }
        desktopMigration.adopt = { [weak self] data in
            guard let self else { throw DesktopMigrationError.storageFailed }
            return try adoptDesktopApp(data)
        }
        desktopMigration.onFinished = { [weak self] in
            self?.scheduleSmartDownloads(refreshFavorites: false)
        }
    }

    // MARK: Lifecycle

    /// Migrates legacy settings, loads settings and the session, and starts
    /// the account's stores when signed in. A sign-in that was waiting for
    /// the user's decision when the app closed is restored as
    /// `pendingAccountSwitch` instead. Calling it again has no effect.
    public func start() {
        guard !isStarted else { return }
        SettingsMigration(preferences: services.preferences).run()
        settings.load()
        let current = settings.settings
        localizer.setLanguage(code: current.languageCode)
        favoritesTitleBox.value = localizer.t("native.favorites.playlistTitle")
        history.setLimit(current.history.maxSize)
        applyReplayGain(current.replayGain)
        network.start()
        observeConnectionChanges()
        session.restore()
        isStarted = true
        restoreCoreAccount()
    }

    /// Signs in. The account's stores start right away when the library on
    /// this device is theirs or empty; otherwise `pendingAccountSwitch` is
    /// set and nothing starts or is erased until the user decides. A sign-in
    /// still waiting for a decision is dropped first, like an active session.
    public func signIn(
        serverUrl: String,
        fallbackUrl: String?,
        username: String,
        password: String
    ) async throws {
        if !isStarted { start() }
        _ = await accountTransition?.result
        try Task.checkCancellation()
        if session.isSignedIn {
            signOut()
        }
        // This also drains a preceding sign-out before a new scope can open.
        try await session.prepareCoreSignIn(username: username,
            hasUnownedLibrary: libraryOwner() == nil && services.library.availability().available)
        try await session.signIn(
            serverUrl: serverUrl,
            fallbackUrl: fallbackUrl,
            username: username,
            password: password
        )
        guard session.account != nil else { return }
        do {
            try admitCoreState(session.coreState)
        } catch {
            session.signOut()
            throw error
        }
    }

    /// Whether anything on this device belongs to an account, whoever is
    /// signed in. Nothing does on the first launch.
    private var hasAccountData: Bool {
        libraryOwner() != nil
            || services.library.availability().available
            || services.preferences.getString("pinned.v1") != nil
            || (try? services.preferences.getPlayHistory(limit: 1))?.isEmpty != true
    }

    /// Takes over the desktop app's account and what goes with it, then starts
    /// the account's stores. Leaves nothing behind when it fails, except for
    /// settings.
    private func adoptDesktopApp(_ data: DesktopAppData) throws -> DesktopMigrationSummary {
        guard !hasAccountData, !session.isSignedIn else {
            throw DesktopMigrationError.storageFailed
        }
        let preferences = services.preferences
        do {
            try session.adopt(
                data.credentials, primaryUrl: data.primaryUrl, fallbackUrl: data.fallbackUrl
            )
            let migration = SettingsMigration(preferences: preferences) { data.documents[$0] }
            settings.update { migration.apply(to: &$0) }
            guard migration.migrateAccountData(historySize: settings.settings.history.maxSize),
                  let account = session.account else {
                throw DesktopMigrationError.storageFailed
            }
            let queue = data.playback.flatMap { state in
                services.audio.adoptPlaybackState(state) ? state : nil
            }
            restoreHome(for: account)
            pinned.load()
            history.load()
            performAccountTransition(reportError: true) { try await $0.session.restoreDesktopCore() }
            session.coreStartup = accountTransition
            return DesktopMigrationSummary(
                username: account.username,
                serverUrl: account.primaryUrl,
                queuedSongs: queue.map { $0.contextSongs.count + $0.userQueue.count } ?? 0,
                playedSongs: history.songs.count,
                pinnedItems: pinned.items.count
            )
        } catch {
            signOut()
            removeAccountPreferences()
            throw error
        }
    }

    /// Erases the library, downloads and other data of the previous owner,
    /// records the pending account as the owner and starts its stores. If
    /// the erase fails the request stays pending and the error is rethrown,
    /// so it can be shown and retried. Does nothing without a request.
    public func confirmAccountSwitch() throws {
        guard let request = pendingAccountSwitch else { return }
        guard accountTransition == nil else { throw AccountSwitchError.decisionPending }
        guard account(for: request) != nil else { return }
        try eraseAccountData()
        performAccountTransition { try await $0.session.resolveCoreSwitch(.erase) }
    }

    /// Keeps the library on this device, records the pending account as its
    /// owner and starts its stores. Only allowed when the owner is unknown
    /// or has the same user name at another address; another user's library
    /// is never adopted, so `.differentAccount` throws
    /// `AccountSwitchError.libraryBelongsToAnotherAccount` and changes
    /// nothing. Does nothing without a request.
    public func keepLibraryData() throws {
        guard let request = pendingAccountSwitch else { return }
        if case .differentAccount = request.reason {
            throw AccountSwitchError.libraryBelongsToAnotherAccount
        }
        guard accountTransition == nil else { throw AccountSwitchError.decisionPending }
        guard account(for: request) != nil else { return }
        performAccountTransition { try await $0.session.resolveCoreSwitch(.keep) }
    }

    /// Signs the pending account out. Nothing is erased and the recorded
    /// owner stays as it was.
    public func cancelAccountSwitch() {
        guard isAwaitingAccountDecision else { return }
        signOut()
    }

    /// A different primary server must pass the same library ownership gate
    /// as sign-in. Matching credentials alone do not establish server identity.
    /// The library stays untouched until the user keeps or erases it.
    public func updateServerUrls(primaryUrl: String, fallbackUrl: String?) async throws {
        _ = await accountTransition?.result
        try Task.checkCancellation()
        guard !isAwaitingAccountDecision else {
            throw AccountSwitchError.decisionPending
        }
        let before = session.account.map(LibraryAccountIdentity.init(account:))
        let owner = libraryOwner()
        try await session.updateServerUrls(primaryUrl: primaryUrl, fallbackUrl: fallbackUrl)
        guard let account = session.account else { return }
        let updated = LibraryAccountIdentity(account: account)
        if let before, before.isSameAccount(as: updated) {
            if owner?.isSameAccount(as: before) == true {
                try recordLibraryOwner(updated)
            }
            return
        }
        deactivateAccountStores()
        LegacyCoordinationRegistration.clearTokens()
        try admitCoreState(session.coreState)
    }

    /// Stops playback and coordination and removes the credentials. The
    /// library and downloads stay on the device, as on the web. Also drops a
    /// pending account switch.
    public func signOut() {
        let clearPlayback = session.isSignedIn && !isAwaitingAccountDecision
        accountTransition?.cancel()
        accountTransition = nil
        session.coreStartup = nil
        clearPendingAccountSwitch()
        deactivateAccountStores()
        session.signOut(clearPlayback: clearPlayback)
    }

    public func waitForAccountTransition() async throws {
        try await accountTransition?.value
        try await session.finishCoreSignOut()
    }

    private func deactivateAccountStores() {
        activation?.cancel()
        activation = nil
        isActive = false
        smartDownloadsTask?.cancel()
        smartDownloadsTask = nil
        smartDownloadsGeneration &+= 1
        smartDownloadsNeedFavoritesReload = false
        smartDownloadsReady = false
        network.forgetServer()
        appleHandoff.stop()
        resetAccountPlayer()
        downloads.stop()
        sync.stop()
        coordination.stop()
        companion.reset()
        companionStation.stop()
        resetAccountStores()
    }

    private func resetAccountPlayer() {
        player.stopCoreObservation()
        player.clearAll()
    }

    /// Listens for the machine sleeping and waking and, where the platform
    /// wants it, for network path changes. Calling it again has no effect;
    /// the observation ends with the model.
    private func observeConnectionChanges() {
        guard powerObservation == nil else { return }
        powerObservation = powerEvents.observe { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }
        if reconnectsOnNetworkPathChange {
            network.onPathChange = { [weak self] in
                self?.connectionMayHaveChanged()
            }
        }
    }

    private func handle(_ event: SystemPowerEvent) {
        switch event {
        case .willSleep:
            break
        case .didWake:
            connectionMayHaveChanged()
        }
    }

    /// The machine woke or the network moved to another interface, so the
    /// stream being played, the coordination socket and an interrupted sync
    /// may be dead without anything having failed yet.
    func connectionMayHaveChanged() {
        services.lifecycle.connectionMayHaveChanged()
        guard isActive else { return }
        sync.resumeAfterConnectionChange()
    }

    /// The scene became active.
    public func didBecomeActive() {
        if #available(iOS 18.1, *), TailscaleSupport.isAvailable {
            Task { await services.tailscale.validateAfterForeground() }
        }
        guard isActive else { return }
        if !network.isServerReachable { network.checkServer() }
        sync.handleForeground()
    }

    /// The system is low on memory.
    public func didReceiveMemoryWarning() {
        artwork.purgeMemory()
    }

    private func activate() {
        guard !isActive else { return }
        isActive = true
        desktopMigration.withdraw()
        smartDownloadsReady = false
        services.library.initialize()
        if let account = session.account {
            restoreHome(for: account)
            player.scopeDisplay(to: Self.playbackDisplayAccountKey(for: account))
        }
        pinned.load()
        trackCovers.start()
        shuffleExclusions.start()
        history.start()
        player.start()
        appleHandoff.start()
        applyShuffleSkip()
        network.checkServer()
        passServerState()
        observePlayback()
        keepCopiesInHistory()
        sync.start()
        coordination.start()
        companion.start()
        activation = Task { [weak self, services] in
            // Reading the web view's data can take long, and the model may go
            // away meanwhile.
            guard !Task.isCancelled, self != nil else { return }
            let importer = LegacyWebDataImporter(
                library: services.library,
                preferences: services.preferences
            )
            if importer.isNeeded {
                _ = await importer.run()
            }
            guard !Task.isCancelled, let self else { return }
            downloads.start()
            await favorites.load()
            guard !Task.isCancelled else { return }
            smartDownloadsReady = true
            scheduleSmartDownloads(refreshFavorites: false)
            await session.refreshUser()
        }
    }

    private static func accountKey(for account: ServerAccount) -> String {
        "\(account.primaryUrl.utf8.count):\(account.primaryUrl)\(account.username)"
    }

    static func playbackDisplayAccountKey(for account: ServerAccount) -> String {
        SHA256.hash(data: Data(accountKey(for: account).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func restoreHome(for account: ServerAccount) {
        let key = Self.accountKey(for: account)
        if !home.isScoped(to: key) { home.restoreCached(accountKey: key) }
    }

    private func restoreCoreAccount() {
        let owner = libraryOwner()
        if let owner, let account = session.account,
           owner.isSameAccount(as: .init(account: account)) {
            coordination.importLegacyConfig = { [services] account in
                guard account == owner.coreAccount else { return nil }
                return try await services.importLegacyCoordination(for: account)
            }
        }
        let pending = session.account.flatMap {
            restoredPendingRequest(for: .init(account: $0), owner: owner)
        }
        if let account = session.account, !session.hasPendingCoreSignOut {
            if let pending {
                pendingAccountSwitch = pending
            } else {
                let next = LibraryAccountIdentity(account: account)
                switch Self.accountSwitchDecision(
                    previous: owner, next: next, hasLibraryData: false, explicitLogin: false
                ) {
                case .adopt:
                    restoreHome(for: account)
                    let key = Self.playbackDisplayAccountKey(for: account)
                    if owner?.isSameAccount(as: next) == true {
                        player.restoreCached(accountKey: key)
                    } else {
                        player.scopeDisplay(to: key)
                    }
                case .confirm(let reason):
                    pendingAccountSwitch = AccountSwitchRequest(
                        reason: reason, serverUrl: next.serverUrl, username: next.username
                    )
                }
            }
        }
        performAccountTransition(reportError: true) {
            try await $0.session.restoreCore(owner: owner, pending: pending)
        }
        session.coreStartup = accountTransition
        if player.displayAccountKey != nil { player.start() }
    }

    // The public launch and alert actions are synchronous. Account stores
    // activate only after the core completes the transition.
    private func performAccountTransition(
        reportError: Bool = false,
        _ operation: @escaping @MainActor (AppModel) async throws -> AonsokuCoreGenerated.SessionState
    ) {
        accountTransition = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    accountTransition = nil
                    session.coreStartup = nil
                }
            }
            do {
                let state = try await operation(self)
                try Task.checkCancellation()
                try admitCoreState(state)
            } catch {
                if reportError, !Task.isCancelled { toasts.show(error: error) }
                throw error
            }
        }
    }

    private func admitCoreState(_ state: AonsokuCoreGenerated.SessionState) throws {
        switch state {
        case .signedOut:
            resetAccountPlayer()
            clearPendingAccountSwitch()
            home.reset()
            if !hasAccountData { desktopMigration.look() }
        case .signedIn:
            guard let account = session.account else { throw SubsonicAPIError.notSignedIn }
            if let key = player.displayAccountKey, key != Self.playbackDisplayAccountKey(for: account) {
                resetAccountPlayer()
            }
            try recordLibraryOwner(.init(account: account))
            clearPendingAccountSwitch()
            activate()
        case let .pendingSwitch(pending):
            resetAccountPlayer()
            let next = LibraryAccountIdentity(
                serverUrl: pending.nextAccount.primaryServerUrl, username: pending.nextAccount.username
            )
            let owner = pending.previousOwner
            let reason: AccountSwitchReason
            if owner.primaryServerUrl == CoreSessionRecord.unknownOwnerServer {
                reason = .unknownOwner
            } else if owner.username == next.username {
                reason = .differentServer(previousServer: owner.primaryServerUrl)
            } else {
                reason = .differentAccount(previousServer: owner.primaryServerUrl, previousUsername: owner.username)
            }
            resetAccountStores()
            LegacyCoordinationRegistration.clearTokens()
            let restored = restoredPendingRequest(for: next, owner: libraryOwner())
            let request = AccountSwitchRequest(id: restored?.id ?? UUID(), reason: reason,
                                               serverUrl: next.serverUrl, username: next.username)
            try services.preferences.setJSON(PendingAccountSwitchRecord(request), for: Self.pendingAccountSwitchStorageKey)
            pendingAccountSwitch = request
        }
    }

    /// What may happen when `next` signs in on a device whose library was
    /// recorded for `previous`. Never erases: the confirm cases wait for the
    /// user. Accounts match by normalized address and user name (see
    /// `LibraryAccountIdentity`).
    ///
    /// - A matching owner, or no owner and no library data: adopt.
    /// - No owner but library data: confirm `.unknownOwner` after an
    ///   explicit sign-in, adopt when restoring at launch.
    /// - The same user name at another server: confirm `.differentServer`.
    /// - Another user name: confirm `.differentAccount`.
    nonisolated static func accountSwitchDecision(
        previous: LibraryAccountIdentity?,
        next: LibraryAccountIdentity,
        hasLibraryData: Bool,
        explicitLogin: Bool
    ) -> AccountSwitchDecision {
        guard let previous else {
            return explicitLogin && hasLibraryData ? .confirm(.unknownOwner) : .adopt
        }
        if previous.isSameAccount(as: next) { return .adopt }
        if previous.isSameUsername(as: next) {
            return .confirm(.differentServer(previousServer: previous.serverUrl))
        }
        return .confirm(
            .differentAccount(
                previousServer: previous.serverUrl,
                previousUsername: previous.username
            )
        )
    }

    /// The request saved before the app closed, when it belongs to the
    /// restored account and the library still has another owner. A marker
    /// for another account, or one whose owner has since been recorded, is
    /// stale.
    private func restoredPendingRequest(
        for identity: LibraryAccountIdentity,
        owner: LibraryAccountIdentity?
    ) -> AccountSwitchRequest? {
        guard let record = services.preferences.getJSON(
            Self.pendingAccountSwitchStorageKey,
            as: PendingAccountSwitchRecord.self
        ),
            let request = record.request,
            record.identity.isSameAccount(as: identity),
            owner?.isSameAccount(as: identity) != true else { return nil }
        return request
    }

    /// The signed-in account that `request` was made for. When the session
    /// no longer has it, the app signs out rather than start anything.
    private func account(for request: AccountSwitchRequest) -> ServerAccount? {
        let requested = LibraryAccountIdentity(
            serverUrl: request.serverUrl,
            username: request.username
        )
        if let account = session.account,
           LibraryAccountIdentity(account: account).isSameAccount(as: requested) {
            return account
        }
        signOut()
        return nil
    }

    private func clearPendingAccountSwitch() {
        pendingAccountSwitch = nil
        services.preferences.remove(Self.pendingAccountSwitchStorageKey)
    }

    private func libraryOwner() -> LibraryAccountIdentity? {
        services.preferences.getJSON(
            Self.libraryOwnerStorageKey,
            as: LibraryAccountIdentity.self
        )
    }

    private func recordLibraryOwner(_ identity: LibraryAccountIdentity) throws {
        try services.preferences.setJSON(identity, for: Self.libraryOwnerStorageKey)
    }

    /// Removes the previous owner's server metadata, playback and history
    /// rows, audio and artwork caches, pins, lyrics selections and
    /// coordination registration, so the process-wide services cannot
    /// expose them to the next account.
    private func eraseAccountData() throws {
        player.clearAll()
        LegacyCoordinationRegistration.clearTokens()
        try services.library.resetAccountData()
        _ = try services.audio.clearAudioFiles()
        removeAccountPreferences()
        artwork.purgeMemory()
    }

    private func removeAccountPreferences() {
        services.preferences.remove("pinned.v1")
        services.preferences.remove(HomeStore.cacheKey)
        services.preferences.remove(LyricsStore.selectionsKey)
        history.erase()
    }

    private func resetAccountStores() {
        home.reset()
        pinned.reset()
        trackCovers.reset()
        shuffleExclusions.reset()
        favorites.reset()
        playlists.reset()
        radios.reset()
        history.reset()
        lyrics.reset()
    }

    // MARK: Connections

    /// Feeds play history from the player, re-registering after each change.
    private func observePlayback() {
        guard isActive else { return }
        let player = player
        withPerceptionTracking {
            _ = player.currentSong
            _ = player.isPlaying
            _ = player.target
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.playbackChanged()
            }
        }
    }

    private func playbackChanged() {
        guard isActive else { return }
        // A source's song is remembered like the library's; a run's file and
        // one of the music folder are not, as they are gone or renamed soon.
        let song = player.currentSong.flatMap { song in
            !song.isCompanionPreview || CompanionPreviewSong.item(of: song.id) != nil ? song : nil
        }
        history.trackPlayback(
            song: song,
            isPlaying: player.isPlaying,
            isRemote: player.target.isRemote
        )
        observePlayback()
    }

    /// Puts the library's own copy in the place of a source's song in the
    /// play history, once the song was added and its copy is known. It is
    /// saved there, as the server lists only its latest requests.
    private func keepCopiesInHistory() {
        guard isActive else { return }
        let copies = withPerceptionTracking {
            companion.libraryCopies(of: history.songs)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.keepCopiesInHistory()
            }
        }
        history.replace(with: copies)
    }

    /// Keeps the core told of the songs whose files it does not know.
    private func passServerState() {
        guard isActive else { return }
        let downloads = downloads
        withPerceptionTracking {
            _ = downloads.revision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.passServerState()
            }
        }
        player.passServerState()
    }

    private func settingsChanged(from old: AppSettings, to new: AppSettings) {
        if old.languageCode != new.languageCode {
            localizer.setLanguage(code: new.languageCode)
            favoritesTitleBox.value = localizer.t("native.favorites.playlistTitle")
        }
        if old.replayGain != new.replayGain {
            applyReplayGain(new.replayGain)
        }
        if old.history.maxSize != new.history.maxSize {
            history.setLimit(new.history.maxSize)
        }
        guard isActive else { return }
        if old.playback.shuffleSkipInPlaylists != new.playback.shuffleSkipInPlaylists {
            applyShuffleSkip()
        }
        if old.cache.assetsQuota != new.cache.assetsQuota || old.cache.lruQuota != new.cache.lruQuota {
            Task { await downloads.enforceQuotas() }
        } else if old.cache.downloadConcurrency != new.cache.downloadConcurrency {
            Task { await downloads.applyPolicy() }
        }
        if old.cache.smartRules != new.cache.smartRules {
            applySmartDownloadsIfReady()
        }
        if old.lyrics != new.lyrics || old.privacy != new.privacy {
            Task { await lyrics.reload() }
        }
    }

    private func librarySyncCompleted() {
        downloads.reloadAfterLibrarySync()
        // Playlists edited elsewhere; the Mac has no pull to refresh.
        if isActive {
            Task { [weak self] in await self?.playlists.reload() }
        }
        scheduleSmartDownloads(refreshFavorites: true)
        NotificationCenter.default.post(name: .aonsokuNativeLibraryChanged, object: nil)
    }

    private func applySmartDownloadsIfReady() {
        scheduleSmartDownloads(refreshFavorites: false)
    }

    private func scheduleSmartDownloads(refreshFavorites: Bool) {
        guard isActive, smartDownloadsReady else { return }
        if refreshFavorites {
            smartDownloadsNeedFavoritesReload = true
        }
        // The desktop app may have the same songs.
        guard !desktopMigration.isRunning else { return }
        smartDownloadsGeneration &+= 1
        let generation = smartDownloadsGeneration
        smartDownloadsTask?.cancel()
        smartDownloadsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if smartDownloadsNeedFavoritesReload {
                await favorites.load()
                guard canApplySmartDownloads(generation: generation) else { return }
                smartDownloadsNeedFavoritesReload = false
            }
            await downloads.applySmartRules()
            guard canApplySmartDownloads(generation: generation) else { return }
            smartDownloadsTask = nil
        }
    }

    private func canApplySmartDownloads(generation: UInt64) -> Bool {
        !Task.isCancelled
            && isActive
            && smartDownloadsReady
            && smartDownloadsGeneration == generation
    }

    /// The core starts each account's queue with nothing skipped.
    private func applyShuffleSkip() {
        guard isActive else { return }
        player.setCoreShuffleSkip()
    }

    private func applyReplayGain(_ replayGain: ReplayGainSettings) {
        if isActive {
            player.setCoreReplayGain(replayGain)
        }
        services.audio.setReplayGain(replayGain.audioConfig)
    }
}

private extension ReplayGainSettings {
    /// What `AudioService` applies; nil while ReplayGain is off.
    var audioConfig: AudioReplayGainConfig? {
        guard enabled else { return nil }
        return AudioReplayGainConfig(
            mode: mode == .album ? .album : .track,
            preAmp: preAmp,
            defaultGain: defaultGain
        )
    }
}

private final class FavoritesTitleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String

    init(_ initial: String) {
        stored = initial
    }

    var value: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

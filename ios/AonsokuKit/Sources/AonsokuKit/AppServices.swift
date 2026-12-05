import AonsokuCoreGenerated
import Foundation

public final class AppServices: @unchecked Sendable {
    public static let shared = AppServices()

    public let audio: AudioService
    public let library: LibraryService
    public let lifecycle: AppLifecycleService
    public let authentication: AuthenticationService
    public let preferences: PreferencesService
    public let coordination: CoordinationService
    public let network: NetworkService

    private let makeBridge: (@Sendable () throws -> CoreRuntimeBridge)?
    private let coreBridgeLock = NSLock()
    private var bridge: CoreRuntimeBridge?
    private var bridgeShutdown: Task<Void, Error>?

    var usesCore: Bool { makeBridge != nil }

    var coreLyrics: (@Sendable () async throws -> LyricsClient)? { coreClient(\.lyrics) }
    var coreLibrary: (@Sendable () async throws -> LibraryClient)? { coreClient(\.library) }
    var coreSubsonic: (@Sendable () async throws -> SubsonicClient)? { coreClient(\.subsonic) }
    var coreSync: (@Sendable () async throws -> SyncClient)? { coreClient(\.sync) }
    var coreCoordination: (@Sendable () async throws -> CoordinationClient)? { coreClient(\.coordination) }
    var coreOffline: (@Sendable () async throws -> OfflineClient)? { coreClient(\.offline) }
    var corePlayback: (@Sendable () async throws -> PlaybackClient)? { coreClient(\.playback) }
    var coreSession: (@Sendable () async throws -> SessionClient)? { coreClient(\.session) }
    var coreQueue: (@Sendable () async throws -> QueueClient)? { coreClient(\.queue) }

    private func coreClient<Client: Sendable>(
        _ keyPath: KeyPath<CoreRpcClient, Client> & Sendable
    ) -> (@Sendable () async throws -> Client)? {
        guard usesCore else { return nil }
        return { try await self.coreBridge().client[keyPath: keyPath] }
    }

    @MainActor
    func importLegacyCoordination(for account: AccountScope) async throws -> CoordinationConnectInput? {
        let migrationKey = "coordination.core-registration-imported.v1"
        guard audio.usesCorePlayback, preferences.getString(migrationKey) == nil,
              let owner = preferences.getJSON(AppModel.libraryOwnerStorageKey, as: LibraryAccountIdentity.self),
              owner.coreAccount == account, let (config, tokens) = coordination.legacyRegistration() else { return nil }
        let server = LibraryAccountIdentity(serverUrl: config.serverUrl, username: account.username).normalizedServer
        let identity = LibraryAccountIdentity(serverUrl: config.identityUrl, username: account.username).normalizedServer
        guard !server.isEmpty, !identity.isEmpty else { return nil }
        var keyParts = [server, account.primaryServerUrl, account.username]
        if identity != account.primaryServerUrl { keyParts.append(identity) }
        let keyData = try JSONSerialization.data(withJSONObject: keyParts, options: [.withoutEscapingSlashes])
        let key = "coordination.registration.v1:" + String(decoding: keyData, as: UTF8.self)
        let storage = try await coreBridge().sessionStorage
        try Task.checkCancellation()
        if try await storage.get(key) == nil {
            let data = try JSONSerialization.data(withJSONObject: [
                "deviceId": tokens.deviceId, "accountId": tokens.accountId, "accessToken": tokens.accessToken,
                "refreshToken": tokens.refreshToken, "expiresAt": tokens.accessTokenExpiresAt,
            ])
            try await storage.set(String(decoding: data, as: UTF8.self), for: key)
        }
        preferences.setString("1", for: migrationKey)
        return .init(clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                     deviceName: ProcessInfo.processInfo.hostName, identityUrl: identity,
                     platform: PlatformDevice.coordinationPlatform, serverUrl: server)
    }

    var coreLibrarySyncDate: (@Sendable () async throws -> Date?)? {
        guard usesCore else { return nil }
        return { try await self.coreBridge().librarySyncDate() }
    }

    /// Creates the shared bridge on first use and waits for any preceding shutdown.
    public func coreBridge() async throws -> CoreRuntimeBridge {
        while true {
            let (bridge, shutdown) = try coreBridgeLock.withLock {
                () throws -> (CoreRuntimeBridge?, Task<Void, Error>?) in
                if let bridgeShutdown { return (nil, bridgeShutdown) }
                if let bridge { return (bridge, nil) }
                guard let makeBridge else { throw CoreRuntimeBridgeError.runtimeNotConfigured }
                let opened = try makeBridge()
                bridge = opened
                return (opened, nil)
            }
            if let bridge { return bridge }
            _ = await shutdown?.result
            try Task.checkCancellation()
        }
    }

    public func shutdownCoreBridge() async throws {
        try await retireCoreBridge()
    }

    func replaceCoreSessionRecord(_ record: CoreSessionRecord, in bridge: CoreRuntimeBridge) async throws {
        try await retireCoreBridge(replacement: (bridge, record))
    }

    private func retireCoreBridge(replacement: (CoreRuntimeBridge, CoreSessionRecord)? = nil) async throws {
        let task = try coreBridgeLock.withLock { () throws -> Task<Void, Error>? in
            if let (expected, _) = replacement, bridge !== expected { throw CancellationError() }
            if let bridgeShutdown { return bridgeShutdown }
            guard let bridge else { return nil }
            self.bridge = nil
            let task = Task {
                defer { self.coreBridgeLock.withLock { self.bridgeShutdown = nil } }
                try await bridge.shutdown()
                if let (_, record) = replacement { try await record.write(to: bridge.sessionStorage) }
            }
            bridgeShutdown = task
            return task
        }
        try await task?.value
    }

    public static func makeCoreBridge(
        host: (any CoreRuntimeBridge.HostServices)? = nil
    ) throws -> CoreRuntimeBridge {
        try CoreRuntimeBridge(host: host)
    }

    public static func makeCoreBridge(
        lyrics: any HostLyricsService, audioBackend: (any CoreAudioPlayerBackend)? = nil
    ) throws -> CoreRuntimeBridge {
        try CoreRuntimeBridge(lyrics: lyrics, audioBackend: audioBackend)
    }

    @available(iOS 18.1, *)
    public var tailscale: TailscaleService { .shared }

    private convenience init() {
        let library = LibraryService()
        let preferences = PreferencesService.shared
        let audio = AudioService(usesCorePlayback: true)
        self.init(audio: audio, library: library, preferences: preferences, makeBridge: {
            let host = try NativeCoreHost.production(
                lyrics: LibraryLyricsHostAdapter(library: library, preferences: preferences), audio: audio
            )
            return try CoreRuntimeBridge(host: host)
        })
    }

    init(
        audio: AudioService,
        library: LibraryService,
        authentication: AuthenticationService = .shared,
        preferences: PreferencesService = .shared,
        coordination: CoordinationService = .shared,
        lifecycleFactory: (AudioService) -> AppLifecycleService = {
            AppLifecycleService(audio: $0)
        },
        makeBridge: (@Sendable () throws -> CoreRuntimeBridge)? = nil
    ) {
        self.audio = audio
        self.library = library
        self.authentication = authentication
        self.preferences = preferences
        self.coordination = coordination
        self.network = .shared
        self.lifecycle = lifecycleFactory(audio)
        self.makeBridge = makeBridge
    }
}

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

    var coreLyrics: (@Sendable () async throws -> LyricsClient)? {
        guard makeBridge != nil else { return nil }
        return { try await self.coreBridge().client.lyrics }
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
        let task = coreBridgeLock.withLock { () -> Task<Void, Error>? in
            if let bridgeShutdown { return bridgeShutdown }
            guard let bridge else { return nil }
            self.bridge = nil
            let task = Task {
                defer { self.coreBridgeLock.withLock { self.bridgeShutdown = nil } }
                try await bridge.shutdown()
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
        self.init(audio: AudioService(), library: library, preferences: preferences, makeBridge: {
            try CoreRuntimeBridge(lyrics: LibraryLyricsHostAdapter(library: library, preferences: preferences))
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

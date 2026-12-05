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
        self.init(audio: AudioService(), library: LibraryService())
    }

    init(
        audio: AudioService,
        library: LibraryService,
        authentication: AuthenticationService = .shared,
        preferences: PreferencesService = .shared,
        coordination: CoordinationService = .shared,
        lifecycleFactory: (AudioService) -> AppLifecycleService = {
            AppLifecycleService(audio: $0)
        }
    ) {
        self.audio = audio
        self.library = library
        self.authentication = authentication
        self.preferences = preferences
        self.coordination = coordination
        self.network = .shared
        self.lifecycle = lifecycleFactory(audio)
    }
}

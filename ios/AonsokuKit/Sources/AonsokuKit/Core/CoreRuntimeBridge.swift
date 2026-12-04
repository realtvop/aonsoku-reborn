import AonsokuCoreGenerated
import EffectRpcSDK
import Foundation
import QuickJSHost

/// Owns a QuickJS runtime and both directions of its RPC connection.
/// Keep the bridge alive for the lifetime of requests issued through its client.
public final class CoreRuntimeBridge: Sendable {
    public typealias HostServices = HostService & HostLyricsService

    public let client: CoreRpcClient
    private let hostServer: HostRpcServer

    public init(host: (any HostServices)? = nil) throws {
        let host = host ?? UnconfiguredCoreHost()
        let url = AonsokuCoreBundle.url
        let source = try String(contentsOf: url, encoding: .utf8)
        let engine = try QuickJSHost()
        let server = HostRpcServer(transport: engine)
        HostRpcDispatcher.register(on: server, host: host, hostLyrics: host)
        let client = CoreRpcClient(client: EffectRpcClient(transport: engine))
        try engine.evalModule(source, filename: url.lastPathComponent)
        self.hostServer = server
        self.client = client
    }
}

/// The opt-in bridge can run pure queue and lyrics parsing without platform ports.
private struct UnconfiguredCoreHost: CoreRuntimeBridge.HostServices {
    func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        throw HostHttpRequestError.lyricsError(message: "Core HTTP is not configured")
    }

    func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? { nil }
    func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? { nil }
    func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] { [] }

    func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {
        throw HostLyricsClearSongDataError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        throw HostLyricsSaveCachedTextError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {
        throw HostLyricsSaveChoiceError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {
        throw HostLyricsSaveStructuredError.lyricsError(message: "Core lyrics storage is not configured")
    }
}

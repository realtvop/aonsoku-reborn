import Foundation

/// The HTTP policies used by existing callers. Routing belongs to the network
/// service and can be selected per request without changing these callers.
public enum HTTPRequestProfile: Sendable, Hashable {
    case standard
    case subsonic
    case artwork
    case core
}

/// A small injectable HTTP boundary. Responses and errors retain URLSession's
/// semantics; authentication and response validation remain with the caller.
public struct HTTPClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport

    public init(transport: @escaping Transport) {
        self.transport = transport
    }

    public init(session: URLSession) {
        self.init { request in try await session.data(for: request) }
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let result = try await transport(request)
        try Task.checkCancellation()
        return result
    }

    public func data(from url: URL) async throws -> (Data, URLResponse) {
        try await data(for: URLRequest(url: url))
    }
}

/// Shared entry point for ordinary HTTP requests. Background downloads,
/// WebSockets and AVPlayer retain their dedicated transport lifecycles.
public final class NetworkService: Sendable {
    @TaskLocal static var diagnosticSource: String?
    @TaskLocal static var coreRequestIdempotent = false
    static let coreBodyLimit = 1024 * 1024
    @TaskLocal static var connectionPreparationChanged: (@Sendable (Bool) -> Void)?
    public typealias Transport = @Sendable (
        URLRequest, HTTPRequestProfile
    ) async throws -> (Data, URLResponse)

    public typealias StreamingSession = @Sendable (URL, URLSessionDelegate, URLSessionConfiguration) async throws -> URLSession

    public static let shared = NetworkService()
    private let transport: Transport
    let makeStreamingSession: StreamingSession

    public convenience init() {
        let subsonicSession = URLSession(configuration: Self.configuration(for: .subsonic))
        let coreSession = URLSession(
            configuration: Self.configuration(for: .core), delegate: CoreHTTPRedirectPolicy(), delegateQueue: nil
        )
        let artworkSession = URLSession(configuration: Self.configuration(for: .artwork))

        self.init(prepareRoute: { url in try await Self.prepareConnection(for: url) }, direct: { request, profile in
            let session: URLSession
            switch profile {
            case .standard: session = .shared
            case .subsonic: session = subsonicSession
            case .artwork: session = artworkSession
            case .core:
                if Self.coreRequestIdempotent {
                    return try await Self.boundedCoreData(for: request, session: coreSession)
                }
                let oneShot = URLSession(configuration: Self.configuration(for: .core))
                defer { oneShot.invalidateAndCancel() }
                return try await Self.boundedCoreData(for: request, session: oneShot)
            }
            return try await session.data(for: request)
        }, tailnet: { request, profile in
            if #available(iOS 18.1, *) { return try await TailscaleService.shared.data(for: request, profile: profile) }
            throw URLError(.unsupportedURL)
        }, fallback: .live)
    }

    init(prepareRoute: @escaping @Sendable (URL) async throws -> Bool,
         direct: @escaping Transport, tailnet: @escaping Transport,
         fallback: ServerURLFallback? = nil) {
        let attempt: Transport = { request, profile in
            guard let url = request.url else { throw URLError(.badURL) }
            let start = ContinuousClock.now
            let requestID = String(UUID().uuidString.prefix(8))
            let source = Self.diagnosticSource ?? "Network"
            let logSuccess = profile != .artwork || Self.diagnosticSource != nil
            var route = "not-sent"
            do {
                if logSuccess {
                    NativeLogger.shared.info("request=\(requestID) preparing \(NetworkDiagnostics.target(url))", source: source)
                }
                let observer = Self.diagnosticSource == nil ? nil : Self.connectionPreparationChanged
                observer?(true)
                let useTailnet: Bool
                do { useTailnet = try await prepareRoute(url) }
                catch {
                    observer?(false)
                    try Task.checkCancellation()
                    if profile == .core { throw Self.coreRouteError(error) }
                    throw error
                }
                observer?(false)
                try Task.checkCancellation()
                route = useTailnet ? "tailscale" : "direct"
                if logSuccess {
                    NativeLogger.shared.info("request=\(requestID) route=\(route) started", source: source)
                }
                let result = try await (useTailnet ? tailnet : direct)(request, profile)
                if logSuccess {
                    Self.logRequest(url: url, route: route, start: start, source: source, requestID: requestID,
                                    result: "HTTP \((result.1 as? HTTPURLResponse)?.statusCode ?? 0)")
                }
                return result
            } catch {
                Self.logRequest(url: url, route: route, start: start, source: source, requestID: requestID,
                                result: NetworkDiagnostics.failure(error, taskCancelled: Task.isCancelled), failed: true)
                throw error
            }
        }
        self.makeStreamingSession = { url, delegate, configuration in
            try await Self.streamingSession(for: url, delegate: delegate, configuration: configuration)
        }
        self.transport = { request, profile in
            let endpoint = request.url?.deletingPathExtension().lastPathComponent
            // Core owns alternate-address decisions, including write retry safety.
            if profile == .core { return try await attempt(request, profile) }
            // Login and address-edit probes must test exactly the entered URL.
            if case .subsonic = profile, endpoint == "ping" {
                return try await attempt(request, profile)
            }
            guard let fallback else { return try await attempt(request, profile) }
            // Resolve the address first; each actual attempt independently gates
            // Tailscale and chooses its transport, including the backup attempt.
            return try await fallback.data(for: request) { actualRequest in
                try await attempt(actualRequest, profile)
            }
        }
    }

    private static func logRequest(url: URL, route: String, start: ContinuousClock.Instant,
                                   source: String, requestID: String, result: String, failed: Bool = false) {
        let duration = start.duration(to: .now).components
        let milliseconds = duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000
        let message = "\(NetworkDiagnostics.endpoint(url)) route=\(route) elapsed=\(milliseconds)ms request=\(requestID) \(NetworkDiagnostics.target(url)) \(result)"
        NativeLogger.shared.log(failed ? .warn : .info, message, source: source)
    }

    public init(transport: @escaping Transport) {
        self.transport = transport
        self.makeStreamingSession = { url, delegate, configuration in
            try await Self.streamingSession(for: url, delegate: delegate, configuration: configuration)
        }
    }

    public init(transport: @escaping Transport, streamingSession: @escaping StreamingSession) {
        self.transport = transport
        self.makeStreamingSession = streamingSession
    }

    public func client(for profile: HTTPRequestProfile = .standard) -> HTTPClient {
        HTTPClient { request in try await self.transport(request, profile) }
    }

    static func coreRouteError(_ error: Error) -> Error {
        guard let readiness = error as? TailscaleReadinessError else { return error }
        if readiness.allowsAlternateAddress { return CoreHostFailure(.connection) }
        switch readiness {
        case .loginRequired: return CoreHostFailure(.loginRequired)
        case .approvalRequired: return CoreHostFailure(.approvalRequired)
        default: return error
        }
    }

    static func boundedCoreData(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        let policy = CoreHTTPRedirectPolicy()
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: policy)
            guard response.expectedContentLength <= coreBodyLimit else {
                bytes.task.cancel()
                throw CoreHostFailure(.other)
            }
            var body = Data()
            for try await byte in bytes {
                guard body.count < coreBodyLimit else {
                    bytes.task.cancel()
                    throw CoreHostFailure(.other)
                }
                body.append(byte)
            }
            return (body, response)
        } catch {
            try Task.checkCancellation()
            if CoreHostFailure.kind(for: error) == .connection && !policy.confirmedBeforeDispatch {
                throw CoreHostFailure(.network)
            }
            throw error
        }
    }

    static func configuration(for profile: HTTPRequestProfile) -> URLSessionConfiguration {
        let configuration: URLSessionConfiguration = profile == .core ? .ephemeral : .default
        switch profile {
        case .standard: break
        case .core:
            configuration.httpShouldUsePipelining = false
            configuration.urlCredentialStorage = nil
            configuration.httpCookieStorage = nil
        case .subsonic:
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 300
        case .artwork:
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 120
        }
        return configuration
    }

    static func streamingSession(
        for url: URL, delegate: URLSessionDelegate, configuration: URLSessionConfiguration = .default
    ) async throws -> URLSession {
        let useTailnet = try await prepareConnection(for: url)
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if #available(iOS 18.1, *), useTailnet {
            return try await TailscaleService.shared.makeSession(for: url, configuration: configuration, delegate: delegate)
        }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Public requests do not wait for Tailscale. Selected private destinations
    /// either obtain a ready transport or fail explicitly; never fall back.
    @discardableResult
    public static func prepareConnection(for url: URL) async throws -> Bool {
        guard #available(iOS 18.1, *), TailscaleRouting.shared.requiresTailscale(url) else { return false }
        try await TailscaleService.shared.ensureReady(for: url)
        return true
    }
}

/// Forward redirect responses to the core before any new request is dispatched.
final class CoreHTTPRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var reachedServer: Bool?

    var confirmedBeforeDispatch: Bool { lock.withLock { reachedServer == false } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock {
            reachedServer = metrics.transactionMetrics.contains { $0.requestStartDate != nil }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

import Foundation

public struct TailscaleStatusSnapshot: Equatable, Sendable {
    public enum State: String, Sendable {
        case disconnected, connecting, needsLogin, needsApproval, connected, failed
    }
    public var state: State = .disconnected
    public var authenticationURL: URL?
    public var hostname: String = ""
    public var addresses: [String] = []
}

/// Owns a separate, persistent tailnet identity for this installation. Subsonic
/// authentication remains independent; node keys never enter app preferences.
@available(iOS 18.1, *)
public actor TailscaleService {
    public static let shared = TailscaleService()
    private var node: EmbeddedTailscaleNode?
    private var starting: Task<EmbeddedTailscaleNode, Error>?
    private var revision: UInt64 = 0
    private var sessions: [String: URLSession] = [:]
    private var routeMonitor: Task<Void, Never>?
    private var routingUpdatedAt: Date?
    private var lastState: TailscaleStatusSnapshot.State = .disconnected
    private var verifiedProxy: EmbeddedTailscaleNode.Proxy?
    private let readiness = TailscaleReadinessGate()

    public func ensureReady(for url: URL) async throws {
        try Task.checkCancellation()
        guard TailscaleRouting.shared.requiresTailscale(url) else { throw CancellationError() }
        if lastState == .connected, verifiedProxy != nil,
           let routingUpdatedAt, Date().timeIntervalSince(routingUpdatedAt) < 2,
           destinationHasRoute(url) { return }
        let generation = revision
        try await readiness.wait(for: url.host ?? "") { [self] in
            try await checkReadiness(for: url, generation: generation)
        }
        try Task.checkCancellation()
        guard generation == revision, TailscaleRouting.shared.requiresTailscale(url) else { throw CancellationError() }
    }

    private func destinationHasRoute(_ url: URL) -> Bool {
        // Hostnames resolve inside tsnet. Literal subnet IPs need an approved
        // prefix, even if the user also listed the address as an explicit host.
        guard TailscaleRoutePolicy.isIP(url) else { return true }
        if TailscaleRoutePolicy().routes(url) { return TailscaleRouting.shared.hasKnownPeer(url) }
        return TailscaleRouting.shared.hasAcceptedSubnetRoute(url)
    }

    private func checkReadiness(for url: URL, generation: UInt64) async throws -> TailscaleReadinessCheck {
        guard generation == revision, TailscaleRouting.shared.requiresTailscale(url) else { throw CancellationError() }
        let snapshot = try await status()
        switch snapshot.state {
        case .needsLogin: throw TailscaleReadinessError.loginRequired
        case .needsApproval: throw TailscaleReadinessError.approvalRequired
        case .connected:
            guard destinationHasRoute(url) else {
                if TailscaleRoutePolicy().routes(url) { return .waiting(.peerUnavailable(url.host ?? "")) }
                if !TailscaleRouting.shared.current.acceptSubnetRoutes { throw TailscaleReadinessError.subnetRoutesDisabled }
                return .waiting(.missingSubnetRoute(url.host ?? ""))
            }
            if verifiedProxy == nil {
                guard let node else { return .waiting(.connectionTimedOut) }
                do {
                    try await node.verifyLoopback()
                    let proxy = try await node.loopback()
                    guard generation == revision else { throw CancellationError() }
                    verifiedProxy = proxy
                } catch is CancellationError { throw CancellationError() }
                catch { throw TailscaleReadinessError.proxyUnavailable(error.localizedDescription) }
            }
            guard generation == revision else { throw CancellationError() }
            return .ready
        default: return .waiting(.connectionTimedOut)
        }
    }

    /// Refresh before selecting a transport so a cold launch can use subnet
    /// addresses without first visiting settings. Failures retain the last map.
    func prepareRouting() async {
        guard !Task.isCancelled, TailscaleRouting.shared.current.enabled else { return }
        if let routingUpdatedAt, Date().timeIntervalSince(routingUpdatedAt) < 2 { return }
        _ = try? await status()
    }

    public func updateRoutingPreferences() async throws {
        NativeLogger.shared.info("Cancelling proxy sessions reason=routingPreferencesChanged revision=\(revision) sessions=\(sessions.count)", source: "Tailscale")
        routingUpdatedAt = nil
        lastState = .connecting
        for session in sessions.values { session.invalidateAndCancel() }
        sessions.removeAll()
        await readiness.cancelAll()
        _ = try await status()
    }

    public func connect(authKey: String? = nil, webAuthentication: Bool = true) async throws -> TailscaleStatusSnapshot {
        if let authKey, !authKey.isEmpty { await stop(reason: "authKeyChanged") }
        let node = try await ensureNode(authKey: authKey)
        if webAuthentication, !(try await node.status()).isRunning {
            try await node.beginWebAuthentication()
        }
        for _ in 0..<20 {
            try Task.checkCancellation()
            let value = try await status()
            if value.state == .connected || value.state == .needsApproval || value.authenticationURL != nil { return value }
            try await Task.sleep(for: .milliseconds(250))
        }
        return try await status()
    }

    public func status() async throws -> TailscaleStatusSnapshot {
        guard TailscaleSupport.isAvailable,
              TailscaleRouting.shared.current.enabled else { return TailscaleStatusSnapshot() }
        let generation = revision
        let node = try await ensureNode()
        let value = try await node.status()
        guard generation == revision else { throw CancellationError() }
        let peers = value.Peer.map { Array($0.values) } ?? []
        TailscaleRouting.shared.updatePeers(peers.flatMap { peer in
            [peer.HostName, peer.DNSName].compactMap { $0 } + (peer.TailscaleIPs ?? [])
        }, subnetRoutes: value.isRunning ? peers.flatMap { $0.PrimaryRoutes ?? [] } : [])
        routingUpdatedAt = Date()
        let state: TailscaleStatusSnapshot.State
        switch value.BackendState {
        case "Running": state = .connected
        case "NeedsLogin": state = .needsLogin
        case "NeedsMachineAuth": state = .needsApproval
        case "Stopped": state = .disconnected
        default: state = .connecting
        }
        lastState = state
        let authURL = value.AuthURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return TailscaleStatusSnapshot(state: state, authenticationURL: authURL,
                                      hostname: value.`Self`?.HostName ?? "", addresses: value.`Self`?.TailscaleIPs ?? [])
    }

    public func cancelAuthentication() async {
        await node?.cancelWebAuthentication()
        await stop(reason: "authenticationCancelled")
    }

    public func stop() async {
        await stop(reason: "explicitStop")
    }

    private func stop(reason: String) async {
        NativeLogger.shared.info("Stopping node reason=\(reason) revision=\(revision) sessions=\(sessions.count)", source: "Tailscale")
        revision &+= 1
        let node = self.node
        let pending = starting
        self.node = nil
        starting = nil
        routeMonitor?.cancel()
        routeMonitor = nil
        routingUpdatedAt = nil
        lastState = .disconnected
        verifiedProxy = nil
        for session in sessions.values { session.invalidateAndCancel() }
        sessions.removeAll()
        TailscaleRouting.shared.updatePeers([])
        pending?.cancel()
        await readiness.cancelAll()
        await node?.stop()
        if let pending, let value = try? await pending.value { await value.stop() }
    }

    public func forgetIdentity() async throws {
        if let node { try? await node.logout() }
        await stop(reason: "forgetIdentity")
        let directory = try Self.stateDirectory()
        try FileManager.default.removeItem(at: directory)
    }

    public func validateAfterForeground() async {
        guard TailscaleRouting.shared.current.enabled else { return }
        do {
            if let node { try await node.verifyLoopback() }
        } catch {
            // The OS can reclaim the loopback listener while suspended. Keep
            // persisted keys, but recreate the node and all proxy sessions.
            NativeLogger.shared.warn("Foreground loopback validation failed \(NetworkDiagnostics.failure(error, taskCancelled: Task.isCancelled))", source: "Tailscale")
            await stop(reason: "foregroundLoopbackValidationFailed")
        }
        routingUpdatedAt = nil
        await prepareRouting()
    }

    func data(for request: URLRequest, profile: HTTPRequestProfile) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        do { try await ensureReady(for: url) }
        catch { throw profile == .core ? NetworkService.coreRouteError(error) : error }
        let generation = revision
        if profile == .core && !NetworkService.coreRequestIdempotent {
            let session: URLSession
            do { session = try await makeSession(for: url, configuration: NetworkService.configuration(for: .core)) }
            catch { throw NetworkService.coreRouteError(error) }
            defer { session.invalidateAndCancel() }
            guard generation == revision else { throw CancellationError() }
            return try await NetworkService.boundedCoreData(for: request, session: session)
        }
        let key = "\(profile):\(url.host ?? "")"
        let session: URLSession
        if let cached = sessions[key] {
            session = cached
        } else {
            session = try await makeSession(
                for: url, configuration: NetworkService.configuration(for: profile),
                delegate: profile == .core ? CoreHTTPRedirectPolicy() : nil
            )
            guard generation == revision else { session.invalidateAndCancel(); throw CancellationError() }
            sessions[key] = session
            NativeLogger.shared.info("Created proxy session revision=\(generation) profile=\(profile) \(NetworkDiagnostics.target(url))", source: "Tailscale")
        }
        if profile == .core {
            return try await NetworkService.boundedCoreData(for: request, session: session)
        }
        return try await session.data(for: request)
    }

    func makeSession(
        for url: URL, configuration: URLSessionConfiguration, delegate: URLSessionDelegate? = nil
    ) async throws -> URLSession {
        try await configureSession(for: url, configuration: configuration)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func configureSession(for url: URL, configuration: URLSessionConfiguration) async throws {
        let generation = revision
        try await ensureReady(for: url)
        guard let proxy = verifiedProxy else { throw URLError(.cannotConnectToHost) }
        try Task.checkCancellation()
        guard generation == revision else { throw CancellationError() }
        try proxy.apply(to: configuration, matching: url.host.map { [$0] } ?? [])
    }

    private func ensureNode(authKey: String? = nil) async throws -> EmbeddedTailscaleNode {
        guard TailscaleSupport.isAvailable else { throw TailscaleUnavailableError() }
        guard TailscaleRouting.shared.current.enabled else { throw URLError(.notConnectedToInternet) }
        if let node {
            try await node.setAcceptSubnetRoutes(TailscaleRouting.shared.current.acceptSubnetRoutes)
            return node
        }
        let generation = revision
        let pending: Task<EmbeddedTailscaleNode, Error>
        if let starting {
            pending = starting
        } else {
            let directory = try Self.stateDirectory()
            pending = Task {
                let node = try EmbeddedTailscaleNode(directory: directory, hostname: "aonsoku-ios", authKey: authKey)
                do {
                    try Task.checkCancellation()
                    try await node.start()
                    try await node.setAcceptSubnetRoutes(TailscaleRouting.shared.current.acceptSubnetRoutes)
                    return node
                } catch {
                    await node.stop()
                    throw error
                }
            }
            starting = pending
        }
        do {
            let value = try await pending.value
            guard generation == revision else { await value.stop(); throw CancellationError() }
            node = value
            starting = nil
            if routeMonitor == nil {
                routeMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        await self?.prepareRouting()
                    }
                }
            }
            return value
        } catch {
            if generation == revision { starting = nil }
            throw error
        }
    }

    private static func stateDirectory() throws -> URL {
        let directory = StorageLayout.current.tailscaleDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return directory
    }
}

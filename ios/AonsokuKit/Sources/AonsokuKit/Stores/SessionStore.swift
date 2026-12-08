import AonsokuCoreGenerated
import Foundation
import Perception

/// The signed-in server, persisted under `session.account.v1`. The Keychain
/// credentials hold the active URL; this keeps the primary and fallback
/// addresses the user entered.
public struct ServerAccount: Codable, Hashable, Sendable {
    public var primaryUrl: String
    public var fallbackUrl: String?
    /// The address that answered at sign-in: primary or fallback.
    public var activeUrl: String
    public var username: String
    /// `navidrome`, `lms`, `subsonic`, ...
    public var serverType: String
    public var protocolVersion: String
    /// `token` or `password`.
    public var authType: String

    public init(
        primaryUrl: String,
        fallbackUrl: String? = nil,
        activeUrl: String,
        username: String,
        serverType: String,
        protocolVersion: String,
        authType: String
    ) {
        self.primaryUrl = primaryUrl
        self.fallbackUrl = fallbackUrl
        self.activeUrl = activeUrl
        self.username = username
        self.serverType = serverType
        self.protocolVersion = protocolVersion
        self.authType = authType
    }

    public var isNavidrome: Bool { serverType.lowercased() == "navidrome" }
    public var isLMS: Bool { serverType.lowercased() == "lms" }
}

public enum SessionState: Hashable, Sendable {
    /// Reading stored credentials at launch.
    case restoring
    case signedOut
    case signedIn(ServerAccount)
}

public enum ServerConnectionState: Equatable, Sendable {
    case unchecked, checking, available, failed(String)
}

public enum ServerCompatibility: Hashable, Sendable {
    case compatible
    case incompatible
    case unknown

    init(protocolVersion: String) {
        let parts = protocolVersion.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else {
            self = .unknown
            return
        }
        let version = parts.compactMap { $0 } + [0, 0, 0]
        self = version.prefix(3).lexicographicallyPrecedes([1, 15, 0])
            ? .incompatible
            : .compatible
    }

    public static func requiresOverride(
        primary: Self,
        fallback: Self?
    ) -> Bool {
        primary == .incompatible
            || (primary == .unknown && fallback == .incompatible)
    }
}

/// Sign-in state. Credentials stay in the Keychain owned by
/// `AuthenticationService`; library data is kept on sign-out (web logout).
@MainActor
@Perceptible
public final class SessionStore {
    public nonisolated static let accountStorageKey = "session.account.v1"
    private static let coreSignOutKey = "session.core-sign-out.v1"
    private static let clearPlaybackOnSignOut = "clearPlayback"

    public private(set) var state: SessionState = .restoring {
        didSet {
            if oldValue != state {
                connectionRevision &+= 1
                serverConnection = .unchecked
            }
        }
    }
    public private(set) var serverConnection = ServerConnectionState.unchecked
    /// The signed-in user's roles, loaded with `getUser` when online.
    public private(set) var user: SubsonicUser?

    @PerceptionIgnored public let authentication: AuthenticationService
    @PerceptionIgnored public let preferences: PreferencesService
    @PerceptionIgnored let services: AppServices
    @PerceptionIgnored private var connectionRevision: UInt64 = 0
    @PerceptionIgnored private var serverURLObserver: NSObjectProtocol?

    @PerceptionIgnored private(set) var coreState: AonsokuCoreGenerated.SessionState = .signedOut
    @PerceptionIgnored var coreStartup: Task<Void, Error>?
    @PerceptionIgnored private var coreSignOut: Task<Void, Error>?
    @PerceptionIgnored private var coreWatch: Task<Void, Never>?
    @PerceptionIgnored private var coreRevision: UInt64 = 0

    init(
        authentication: AuthenticationService = .shared,
        preferences: PreferencesService,
        services: AppServices
    ) {
        self.authentication = authentication
        self.preferences = preferences
        self.services = services
        observeServerURLChanges()
    }

    deinit {
        coreWatch?.cancel()
        if let serverURLObserver { NotificationCenter.default.removeObserver(serverURLObserver) }
    }

    private func observeServerURLChanges() {
        serverURLObserver = NotificationCenter.default.addObserver(
            forName: .serverURLDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, var account = self.account,
                      let credentials = self.authentication.getCredentials(),
                      credentials.username == account.username,
                      [account.primaryUrl, account.fallbackUrl].contains(credentials.serverUrl)
                else { return }
                account.activeUrl = credentials.serverUrl
                self.state = .signedIn(account)
            }
        }
    }

    public var account: ServerAccount? {
        if case let .signedIn(account) = state { return account }
        return nil
    }

    public var isSignedIn: Bool { account != nil }

    /// The fallback address answered at sign-in or after the last change.
    public var isUsingFallback: Bool {
        guard let account, let fallback = account.fallbackUrl, !fallback.isEmpty else {
            return false
        }
        return account.activeUrl == fallback && account.activeUrl != account.primaryUrl
    }

    /// Reads stored credentials and the saved account. Without an account
    /// record (data from the Capacitor app), it is rebuilt from the Keychain
    /// credentials. Never touches the network.
    public func restore() {
        if let saved = preferences.getJSON(Self.accountStorageKey, as: ServerAccount.self) {
            state = .signedIn(saved)
            return
        }

        guard let credentials = authentication.getCredentials() else {
            state = .signedOut
            return
        }
        let account = ServerAccount(
            primaryUrl: credentials.serverUrl,
            fallbackUrl: credentials.fallbackUrl,
            activeUrl: credentials.serverUrl,
            username: credentials.username,
            serverType: credentials.serverType,
            protocolVersion: credentials.protocolVersion,
            authType: credentials.authType
        )
        try? preferences.setJSON(account, for: Self.accountStorageKey)
        state = .signedIn(account)
    }

    /// Signs in, trying the fallback URL when the primary fails, and stores
    /// the credentials. Throws `SubsonicAPIError.authenticationFailed` for
    /// wrong credentials and a connectivity error when no server answered.
    public func signIn(
        serverUrl: String,
        fallbackUrl: String?,
        username: String,
        password: String
    ) async throws {
        let primary = try normalizedServerURL(serverUrl)
        let fallback = try normalizedOptionalServerURL(fallbackUrl)
        try await finishCoreSignOut()
        let revision = beginCoreTransition()
        state = .signedOut
        user = nil
        let bridge = try await services.coreBridge()
        try checkCoreTransition(revision)
        let result = try await coreRequest {
            try await bridge.client.session.signIn(.init(
                fallbackUrl: fallback, password: password, primaryServerUrl: primary, username: username
            ))
        }
        do {
            try await applyCoreState(result, bridge: bridge, revision: revision)
        } catch {
            if revision == coreRevision { signOut() }
            throw error
        }
    }

    /// Signs in with the account another app on this device is signed in to:
    /// its credentials as they are, without asking the server. Changes nothing
    /// when they cannot be stored.
    func adopt(_ credentials: ServerCredentials, primaryUrl: String, fallbackUrl: String?) throws {
        let primary = try normalizedServerURL(primaryUrl)
        let fallback = try normalizedOptionalServerURL(fallbackUrl)
        let active = try normalizedServerURL(credentials.serverUrl)
        let account = ServerAccount(
            primaryUrl: primary,
            fallbackUrl: fallback,
            activeUrl: active,
            username: credentials.username,
            serverType: credentials.serverType,
            protocolVersion: credentials.protocolVersion,
            authType: credentials.authType
        )
        try authentication.storeCredentials(ServerCredentials(
            serverUrl: active,
            username: credentials.username,
            password: credentials.password,
            authType: credentials.authType,
            protocolVersion: credentials.protocolVersion,
            serverType: credentials.serverType,
            fallbackUrl: fallback
        ))
        do {
            try preferences.setJSON(account, for: Self.accountStorageKey)
        } catch {
            authentication.clearCredentials()
            throw error
        }
        user = nil
        state = .signedIn(account)
    }

    /// Whether the server speaks Subsonic 1.15.0 or later, as the web login
    /// checks before saving. A server that does not answer counts as
    /// compatible, so the sign-in itself reports the failure.
    public func isCompatible(serverUrl: String) async -> Bool {
        await compatibility(serverUrl: serverUrl) != .incompatible
    }

    /// The protocol compatibility the server reports to an unauthenticated
    /// probe through the core; `.unknown` when it does not answer.
    public func compatibility(serverUrl: String) async -> ServerCompatibility {
        guard let info = try? await coreRequest({
            try await services.coreBridge().client.subsonic.probeServer(.init(url: serverUrl))
        }) else { return .unknown }
        return ServerCompatibility(protocolVersion: info.protocolVersion)
    }

    /// Reloads `user`; keeps the previous value on failure.
    public func refreshUser() async {
        guard let account else { return }
        if let refreshed = try? await coreRequest({
            try await services.coreBridge().client.subsonic.getUser(.init(username: account.username))
        }) {
            guard self.account == account else { return }
            user = refreshed.mediaValue
        }
    }

    /// Saves new server addresses (web `saveServerUrls`): the primary is
    /// tried first, then the fallback, with the stored credentials, and the
    /// one that answers becomes active. A different primary address of the
    /// same account becomes a pending switch the user resolves. Throws when
    /// neither answers and keeps the previous addresses.
    public func updateServerUrls(primaryUrl: String, fallbackUrl: String?) async throws {
        guard let account else { throw SubsonicAPIError.notSignedIn }
        let primary = try normalizedServerURL(primaryUrl)
        let fallback = try normalizedOptionalServerURL(fallbackUrl)
        let next = LibraryAccountIdentity(serverUrl: primary, username: account.username)
        let revision = coreRevision
        let bridge = try await services.coreBridge()
        try checkCoreTransition(revision)
        let result: AonsokuCoreGenerated.SessionState
        if LibraryAccountIdentity(account: account).isSameAccount(as: next) {
            result = try await coreRequest {
                try await bridge.client.session.updateFallbackUrl(.init(fallbackUrl: fallback))
            }
        } else {
            result = try await coreRequest {
                try await bridge.client.session.changeServer(.init(fallbackUrl: fallback, primaryServerUrl: primary))
            }
        }
        try checkCoreTransition(revision)
        try await applyCoreState(result, bridge: bridge, revision: beginCoreTransition())
    }

    /// Pings the active server for its type and versions; nil when it does
    /// not answer.
    public func serverInfo() async -> ServerInfo? {
        guard let info = try? await coreRequest({ try await services.coreBridge().client.subsonic.ping() }) else { return nil }
        return info.mediaValue
    }

    /// The avatar sheet checks the active server through the same authenticated
    /// transport as browsing. A network path alone is never a successful check.
    public func checkServerConnection() async {
        guard let account else { return }
        connectionRevision &+= 1
        let revision = connectionRevision
        serverConnection = .checking
        do {
            _ = try await coreRequest { try await services.coreBridge().client.subsonic.ping() }
            try Task.checkCancellation()
            guard revision == connectionRevision, self.account == account else { return }
            serverConnection = .available
        } catch {
            guard revision == connectionRevision, self.account == account else { return }
            if Task.isCancelled || error is CancellationError || (error as? SubsonicAPIError) == .cancelled {
                serverConnection = .unchecked
            } else {
                serverConnection = .failed(error.localizedDescription)
            }
        }
    }

    /// Removes credentials and the account record.
    public func signOut() {
        signOut(clearPlayback: false)
    }

    func signOut(clearPlayback: Bool) {
        _ = beginCoreTransition()
        if coreSignOut == nil,
           preferences.getString(Self.coreSignOutKey) == nil || clearPlayback {
            preferences.setString(clearPlayback ? Self.clearPlaybackOnSignOut : "1", for: Self.coreSignOutKey)
        }
        clearNativeSession()
        startCoreSignOut()
    }

    private func startCoreSignOut() {
        guard coreSignOut == nil,
              let pending = preferences.getString(Self.coreSignOutKey) else { return }
        coreSignOut = Task { [weak self, preferences] in
            defer { self?.coreSignOut = nil }
            do {
                let bridge = try await services.coreBridge()
                let client = bridge.client.session
                if pending == Self.clearPlaybackOnSignOut,
                   case .signedIn = try await coreRequest({ try await client.getState() }) {
                    try await bridge.client.playback.clear()
                    try services.audio.clearImportedPlaybackState()
                    preferences.setString("1", for: Self.coreSignOutKey)
                }
                try await coreRequest { try await client.signOut() }
            } catch {
                _ = try? await services.shutdownCoreBridge()
                throw error
            }
            preferences.remove(Self.coreSignOutKey)
            try await services.shutdownCoreBridge()
        }
    }

    private func clearNativeSession() {
        coreState = .signedOut
        authentication.clearCredentials()
        preferences.remove(Self.accountStorageKey)
        user = nil
        state = .signedOut
    }

    func afterCoreStartup<Client: Sendable>(
        _ client: @escaping @Sendable () async throws -> Client
    ) -> @Sendable () async throws -> Client {
        { [weak self] in
            try await self?.coreStartup?.value
            try Task.checkCancellation()
            guard await self?.isSignedIn == true else { throw SubsonicAPIError.notSignedIn }
            return try await client()
        }
    }

    func finishCoreSignOut() async throws {
        if let current = coreSignOut {
            do { try await current.value }
            catch {
                // A failed shutdown after a successful sign-out has no pending work.
                guard preferences.getString(Self.coreSignOutKey) != nil else { throw error }
            }
        }
        try Task.checkCancellation()
        if preferences.getString(Self.coreSignOutKey) != nil {
            clearNativeSession()
            startCoreSignOut()
            try await coreSignOut?.value
        }
    }

    var hasPendingCoreSignOut: Bool {
        preferences.getString(Self.coreSignOutKey) != nil
    }

    func restoreCore(owner: LibraryAccountIdentity?, pending: AccountSwitchRequest?) async throws -> AonsokuCoreGenerated.SessionState {
        try await finishCoreSignOut()
        let revision = beginCoreTransition()
        let bridge = try await services.coreBridge()
        if try await CoreSessionRecord.read(from: bridge.sessionStorage) == nil {
            if account != nil || owner != nil || services.library.availability().available {
                try await bridge.stageLegacyLibrary(at: services.library.databasePath)
            }
            try checkCoreTransition(revision)
            let previous = owner?.coreAccount
            if let account {
                guard let credentials = authentication.getCredentials(),
                      credentials.username == account.username else {
                    throw SubsonicAPIError.invalidResponse("Unable to restore the stored credentials")
                }
                let identity = LibraryAccountIdentity(account: account)
                let pendingOwner = if let previous, previous != identity.coreAccount {
                    previous
                } else if pending?.reason == .unknownOwner {
                    AccountScope(primaryServerUrl: CoreSessionRecord.unknownOwnerServer, username: identity.normalizedUsername)
                } else {
                    nil as AccountScope?
                }
                try await CoreSessionRecord(
                    owner: pendingOwner, credentials: .init(credentials, account: account)
                ).write(to: bridge.sessionStorage)
            } else if let previous {
                try await CoreSessionRecord(owner: previous).write(to: bridge.sessionStorage)
            }
        }
        let result = try await coreRequest { try await bridge.client.session.getState() }
        try await applyCoreState(result, bridge: bridge, revision: revision)
        return result
    }

    func prepareCoreSignIn(username: String, hasUnownedLibrary: Bool) async throws {
        try await finishCoreSignOut()
        let revision = beginCoreTransition()
        let bridge = try await services.coreBridge()
        let record = try await CoreSessionRecord.read(from: bridge.sessionStorage)
        guard record == nil || record?.tag == .signedOut else { return }
        let owner = record?.owner
        guard owner == nil || owner?.primaryServerUrl == CoreSessionRecord.unknownOwnerServer else { return }
        let unknownOwner: AccountScope? = hasUnownedLibrary
            ? .init(primaryServerUrl: CoreSessionRecord.unknownOwnerServer,
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines))
            : nil
        guard owner != unknownOwner else { return }
        _ = try await replaceCoreRecord(.init(owner: unknownOwner), services: services, revision: revision)
    }

    func restoreDesktopCore() async throws -> AonsokuCoreGenerated.SessionState {
        guard let account, let credentials = authentication.getCredentials() else {
            throw SubsonicAPIError.notSignedIn
        }
        let revision = beginCoreTransition()
        let bridge = try await replaceCoreRecord(
            .init(owner: nil, credentials: .init(credentials, account: account)),
            services: services, revision: revision
        )
        let result = try await coreRequest { try await bridge.client.session.getState() }
        try await applyCoreState(result, bridge: bridge, revision: revision)
        return result
    }

    func resolveCoreSwitch(_ decision: SessionResolveAccountSwitchPayloadDecision) async throws -> AonsokuCoreGenerated.SessionState {
        try await finishCoreSignOut()
        let revision = beginCoreTransition()
        let bridge = try await services.coreBridge()
        try checkCoreTransition(revision)
        let result = try await coreRequest {
            try await bridge.client.session.resolveAccountSwitch(.init(decision: decision))
        }
        try await applyCoreState(result, bridge: bridge, revision: revision)
        return result
    }

    private func replaceCoreRecord(
        _ record: CoreSessionRecord, services: AppServices, revision: UInt64
    ) async throws -> CoreRuntimeBridge {
        let bridge = try await services.coreBridge()
        try checkCoreTransition(revision)
        try await services.replaceCoreSessionRecord(record, in: bridge)
        try checkCoreTransition(revision)
        return try await services.coreBridge()
    }

    private func beginCoreTransition() -> UInt64 {
        coreWatch?.cancel()
        coreWatch = nil
        coreRevision &+= 1
        return coreRevision
    }

    private func checkCoreTransition(_ revision: UInt64) throws {
        try Task.checkCancellation()
        guard revision == coreRevision else { throw CancellationError() }
    }

    private func applyCoreState(
        _ result: AonsokuCoreGenerated.SessionState, bridge: CoreRuntimeBridge, revision: UInt64
    ) async throws {
        if case .signedOut = result {
            try checkCoreTransition(revision)
            if account != nil { clearNativeSession() }
            return
        }
        guard let credentials = try await CoreSessionRecord.read(from: bridge.sessionStorage)?.credentials else {
            throw SubsonicAPIError.invalidResponse("Missing core session credentials")
        }
        try checkCoreTransition(revision)
        try saveCoreCredentials(credentials)
        coreState = result
        guard case .signedIn = result else { return }
        // Subsonic requests may promote the fallback route in the core.
        let client = bridge.client.session
        coreWatch = Task { [weak self] in
            do {
                for try await update in client.watchState() {
                    guard let self else { return }
                    try self.checkCoreTransition(revision)
                    guard case .signedIn(let session) = update,
                          self.account?.activeUrl != session.activeUrl else { continue }
                    guard let credentials = try await CoreSessionRecord.read(from: bridge.sessionStorage)?.credentials else {
                        continue
                    }
                    try self.checkCoreTransition(revision)
                    try self.saveCoreCredentials(credentials)
                }
            } catch {
                // A later account operation or launch reconciles the stored credentials.
            }
        }
    }

    private func saveCoreCredentials(_ credentials: CoreSessionRecord.Credentials) throws {
        var updated = credentials.nativeAccount
        // Keep the pre-cutover Home snapshot key for equivalent addresses.
        if let account, LibraryAccountIdentity(account: account).isSameAccount(as: .init(account: updated)) {
            updated.primaryUrl = account.primaryUrl
        }
        if account?.username != updated.username || account?.primaryUrl != updated.primaryUrl { user = nil }
        try save(updated, credentials: credentials.nativeCredentials)
    }

    private func save(_ account: ServerAccount, credentials: ServerCredentials) throws {
        do {
            if authentication.getCredentials() != credentials {
                try authentication.storeCredentials(credentials)
            }
            try preferences.setJSON(account, for: Self.accountStorageKey)
        } catch {
            throw SubsonicAPIError.invalidResponse(error.localizedDescription)
        }
        state = .signedIn(account)
    }

    /// The user's avatar on the server.
    public func avatarURL(size: Int = 300) -> URL? {
        guard let account else { return nil }
        return authentication.avatarURL(username: account.username, size: size)
    }

    private func normalizedServerURL(_ value: String) throws -> String {
        let normalized = normalizeURL(value)
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              components.host != nil else {
            throw SubsonicAPIError.invalidResponse("Invalid server URL")
        }
        return normalized
    }

    private func normalizedOptionalServerURL(_ value: String?) throws -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try normalizedServerURL(value)
    }

    private func normalizeURL(_ value: String) -> String {
        var value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }
}

import AonsokuCoreGenerated
import Foundation

/// The secure session record read by SessionScope. Apple can restore a
/// previously authenticated account using its existing signing secret.
struct CoreSessionRecord: Codable {
    static let key = "session.state.v1"
    // The core supports a same-user keep decision. An empty server is
    // reserved for an unclaimed native library and cannot be signed in to.
    static let unknownOwnerServer = ""

    enum Tag: String, Codable { case signedOut, signedIn, pendingSwitch }

    struct Credentials: Codable {
        let account: AccountScope
        let fallbackUrl: String?
        let activeUrl: String
        let authType: SessionAccountAuthType
        let secret: String
        let server: SubsonicServerInfo

        init(_ native: ServerCredentials, account: ServerAccount) {
            let identity = LibraryAccountIdentity(account: account)
            self.account = identity.coreAccount
            fallbackUrl = account.fallbackUrl.map {
                LibraryAccountIdentity(serverUrl: $0, username: account.username).normalizedServer
            }
            activeUrl = LibraryAccountIdentity(
                serverUrl: native.serverUrl, username: account.username
            ).normalizedServer
            authType = native.authType == "token" ? .token : .password
            secret = native.password
            server = .init(
                openSubsonic: false, protocolVersion: native.protocolVersion, serverType: native.serverType
            )
        }

        var nativeAccount: ServerAccount {
            ServerAccount(
                primaryUrl: account.primaryServerUrl, fallbackUrl: fallbackUrl, activeUrl: activeUrl,
                username: account.username, serverType: server.serverType,
                protocolVersion: server.protocolVersion, authType: authType.rawValue
            )
        }

        var nativeCredentials: ServerCredentials {
            ServerCredentials(
                serverUrl: activeUrl, username: account.username, password: secret,
                authType: authType.rawValue, protocolVersion: server.protocolVersion,
                serverType: server.serverType, fallbackUrl: fallbackUrl
            )
        }

        // The TypeScript schema requires a JSON null for a missing fallback.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(account, forKey: .account)
            try container.encode(fallbackUrl, forKey: .fallbackUrl)
            try container.encode(activeUrl, forKey: .activeUrl)
            try container.encode(authType, forKey: .authType)
            try container.encode(secret, forKey: .secret)
            try container.encode(server, forKey: .server)
        }

        private enum CodingKeys: String, CodingKey {
            case account, fallbackUrl, activeUrl, authType, secret, server
        }
    }

    let tag: Tag
    var owner: AccountScope?
    var credentials: Credentials?

    init(owner: AccountScope?, credentials: Credentials? = nil) {
        self.owner = owner
        self.credentials = credentials
        tag = if credentials == nil { .signedOut } else if owner == nil { .signedIn } else { .pendingSwitch }
    }

    static func read(from storage: any CoreSecureStorage) async throws -> Self? {
        guard let value = try await storage.get(key) else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(value.utf8))
    }

    func write(to storage: any CoreSecureStorage) async throws {
        let value = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        try await storage.set(value, for: Self.key)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tag, forKey: .tag)
        if tag != .signedIn { try container.encode(owner, forKey: .owner) }
        try container.encodeIfPresent(credentials, forKey: .credentials)
    }

    private enum CodingKeys: String, CodingKey {
        case tag = "_tag"
        case owner, credentials
    }
}

extension LibraryAccountIdentity {
    var coreAccount: AccountScope {
        .init(primaryServerUrl: normalizedServer, username: normalizedUsername)
    }
}

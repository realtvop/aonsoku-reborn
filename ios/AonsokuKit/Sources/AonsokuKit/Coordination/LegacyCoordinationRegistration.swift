import Foundation

/// The registration the previous native coordination runtime saved: tokens
/// in the `aonsoku-coordination` keychain service and the server config in
/// UserDefaults. It is only read once, to import into the core, and cleared
/// when the account changes.
enum LegacyCoordinationRegistration {
    struct Tokens: Equatable, Sendable {
        var deviceId: String
        var accountId: String
        var accessToken: String
        var refreshToken: String
        /// Milliseconds since 1970, matching the previous app's stored value.
        var accessTokenExpiresAt: Double
    }

    private static var keychainService: String {
        #if DEBUG
        // A snapshot run never reads or clears the user's own tokens.
        if let suffix = KeychainManager.debugServiceSuffix { return "aonsoku-coordination.\(suffix)" }
        #endif
        return "aonsoku-coordination"
    }
    private static let tokenKeys = [
        "coord_access_token", "coord_refresh_token", "coord_access_token_expires_at",
        "coord_device_id", "coord_account_id", "coord_history_limit",
    ]

    static func load(defaults: UserDefaults = .standard) -> (config: CoordinationConfig, tokens: Tokens)? {
        guard let serverUrl = defaults.string(forKey: "coord_server_url"),
              let identityUrl = defaults.string(forKey: "coord_identity_url"),
              let accessToken = KeychainManager.get("coord_access_token", service: keychainService),
              let refreshToken = KeychainManager.get("coord_refresh_token", service: keychainService),
              let deviceId = KeychainManager.get("coord_device_id", service: keychainService),
              let accountId = KeychainManager.get("coord_account_id", service: keychainService) else {
            return nil
        }
        let expiresAt = KeychainManager.get("coord_access_token_expires_at", service: keychainService)
            .flatMap(Double.init) ?? 0
        return (
            CoordinationConfig(serverUrl: serverUrl, identityUrl: identityUrl),
            Tokens(deviceId: deviceId, accountId: accountId, accessToken: accessToken,
                   refreshToken: refreshToken, accessTokenExpiresAt: expiresAt)
        )
    }

    /// Removes the saved tokens so another account cannot import them. The
    /// saved server config stays.
    static func clearTokens() {
        for key in tokenKeys { KeychainManager.delete(key, service: keychainService) }
    }
}

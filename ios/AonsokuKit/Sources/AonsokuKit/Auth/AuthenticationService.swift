import AonsokuCoreGenerated
import Foundation

public final class AuthenticationService: @unchecked Sendable {
    public static let shared = AuthenticationService()

    private let credentialsProvider: () -> ServerCredentials?
    private let estimateContentLengthProvider: () -> Bool

    init(
        credentialsProvider: @escaping () -> ServerCredentials? = { KeychainManager.retrieve() },
        estimateContentLengthProvider: @escaping () -> Bool = {
            PreferencesService.shared.estimateStreamContentLength
        }
    ) {
        self.credentialsProvider = credentialsProvider
        self.estimateContentLengthProvider = estimateContentLengthProvider
    }

    // MARK: - Credential Management

    /// Store server credentials in the keychain.
    public func storeCredentials(_ credentials: ServerCredentials) throws {
        try KeychainManager.store(credentials)
    }

    /// Retrieve stored server credentials.
    public func getCredentials() -> ServerCredentials? {
        KeychainManager.retrieve()
    }

    /// Check if credentials are stored.
    public func hasCredentials() -> Bool {
        KeychainManager.exists()
    }

    /// Clear stored credentials from the keychain.
    public func clearCredentials() {
        KeychainManager.delete()
    }

    // MARK: - URL Builders

    // Signed URLs are built on the host and never cross the core contract:
    // streams, downloads, cover art and avatars are fetched with them.

    /// `<baseUrl>/rest/<path>` with the Subsonic authentication parameters
    /// and `extraQuery`, preserving any base path in the server URL.
    static func buildURL(
        baseUrl: String,
        path: String,
        credentials: ServerCredentials,
        extraQuery: [String: String]
    ) -> URL? {
        let authParams = SubsonicAuthBuilder.buildQueryParams(
            username: credentials.username,
            password: credentials.password,
            authType: credentials.authType,
            protocolVersion: credentials.protocolVersion
        )
        let cleanBaseUrl = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard var components = URLComponents(string: "\(cleanBaseUrl)/rest/\(cleanPath)") else { return nil }
        var queryItems = components.queryItems ?? []
        queryItems.append(contentsOf: authParams.map { URLQueryItem(name: $0.key, value: $0.value) })
        for (key, value) in extraQuery {
            queryItems.append(URLQueryItem(name: key, value: value))
        }
        components.queryItems = queryItems
        return components.url
    }

    /// Build an authenticated URL for a Subsonic endpoint relative to
    /// `<server>/rest/`, preserving any base path in the stored server URL.
    public func url(path: String, query: [String: String] = [:]) -> URL? {
        guard let credentials = credentialsProvider() else { return nil }
        return Self.buildURL(
            baseUrl: credentials.serverUrl,
            path: path,
            credentials: credentials,
            extraQuery: query
        )
    }

    func lyricsParameters(activeURL: String?) -> SubsonicLyricsParams? {
        guard let credentials = credentialsProvider() else { return nil }
        return SubsonicLyricsParams(
            baseUrl: activeURL ?? credentials.serverUrl,
            query: SubsonicAuthBuilder.buildQueryParams(
                username: credentials.username,
                password: credentials.password,
                authType: credentials.authType,
                protocolVersion: credentials.protocolVersion
            )
        )
    }

    /// Build an authenticated stream URL for a song ID.
    public func streamURL(songId: String) -> URL? {
        url(path: "stream.view", query: [
            "id": songId,
            "estimateContentLength": String(estimateContentLengthProvider()),
        ])
    }

    /// Build an authenticated cover art URL.
    public func coverArtURL(id: String, size: Int = 300) -> URL? {
        url(path: "getCoverArt.view", query: ["id": id, "size": "\(size)"])
    }

    /// Build an authenticated avatar URL.
    public func avatarURL(username: String, size: Int = 300) -> URL? {
        url(path: "getAvatar.view", query: ["username": username, "size": "\(size)"])
    }

    /// Build an authenticated download URL for a song ID.
    public func downloadURL(id: String) -> URL? {
        url(path: "download.view", query: ["id": id])
    }
}

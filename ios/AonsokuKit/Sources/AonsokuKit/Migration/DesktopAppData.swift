import Foundation

public enum DesktopMigrationError: Error, Equatable, Sendable {
    /// The user did not let this app use the desktop app's keychain password.
    case keychainDenied
    /// The desktop app's data is gone or damaged, or the password that opens
    /// it is not in the keychain.
    case unreadable
    /// This app could not save what it read.
    case storageFailed
}

/// What the Electron desktop app (Aonsoku Desktop) has on this Mac that this
/// app takes over when it starts with nothing of its own. Downloads are
/// `DesktopDownloadsImporter`'s.
///
/// Left behind: the desktop app's library and artwork, which sync again, its
/// coordination registration, as each app is a device of its own, scrobbles it
/// has yet to submit, and its volume, which it does not keep.
struct DesktopAppData: Sendable {
    /// The sign-in; its `serverUrl` is the address in use.
    let credentials: ServerCredentials
    let primaryUrl: String
    let fallbackUrl: String?
    /// The renderer's stores by name, each as `{state, version}` JSON.
    let documents: [String: String]
    let playback: PlaybackPersistState?
}

/// Reads `DesktopAppData` from the desktop app's `userData` folder, which is
/// never written to.
///
/// The sign-in and the renderer's stores are encrypted with Electron's
/// `safeStorage`, so reading them takes a password from the keychain that
/// macOS asks the user about. Older versions kept both in plain text, and a
/// file may still hold that until the desktop app next reads it.
struct DesktopAppDataReader: Sendable {
    let location: DesktopDataLocation
    var keychain: ElectronKeychain = .system

    /// The desktop app of this Mac's user; nil on other platforms.
    static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DesktopAppDataReader? {
        guard let location = DesktopDataLocator.defaultLocation(environment: environment) else {
            return nil
        }
        #if DEBUG
        if let password = environment[passwordVariable], !password.isEmpty {
            return DesktopAppDataReader(
                location: location, keychain: .fixed(Data(password.utf8))
            )
        }
        #endif
        return DesktopAppDataReader(location: location)
    }

    /// The debug-only variable that holds the password of a scratch copy of
    /// the desktop app's folder, in place of the keychain's.
    static let passwordVariable = "AONSOKU_DESKTOP_KEY"

    enum SignIn: Equatable, Sendable {
        case plain
        /// Reading takes the keychain's password.
        case encrypted
    }

    /// Whether the desktop app is signed in on this Mac. Reads no password.
    func signIn() -> SignIn? {
        guard let stored = credentialsFile() else { return nil }
        if stored["credentials"] is [String: Any] {
            return Self.encryptedDocuments(in: preferencesFile()) == nil ? .plain : .encrypted
        }
        return Self.encryptedValue(stored, "encryptedCredentials") == nil ? nil : .encrypted
    }

    /// Blocks while macOS asks the user about the password.
    func read() throws -> DesktopAppData {
        guard let stored = credentialsFile() else { throw DesktopMigrationError.unreadable }
        let preferences = preferencesFile()

        let plain = stored["credentials"] as? [String: Any]
        let encrypted = plain == nil ? Self.encryptedValue(stored, "encryptedCredentials") : nil
        let encryptedDocuments = Self.encryptedDocuments(in: preferences)

        // One password opens both.
        let password = try (encrypted ?? encryptedDocuments).flatMap(keychainPassword)
        guard let values = plain ?? encrypted.flatMap({ Self.open($0, with: password) }),
              let credentials = Self.credentials(values) else {
            throw DesktopMigrationError.unreadable
        }
        let documents = preferences["preferences"] as? [String: Any]
            ?? encryptedDocuments.flatMap { Self.open($0, with: password) }
        let stores = (documents ?? [:]).compactMapValues { $0 as? String }
        let addresses = Self.addresses(of: credentials, appStore: stores["app_store"])
        return DesktopAppData(
            credentials: credentials,
            primaryUrl: addresses.primary,
            fallbackUrl: addresses.fallback,
            documents: stores,
            playback: playback(webQueue: preferences["queueState"] as? String)
        )
    }

    // MARK: Files

    private func credentialsFile() -> [String: Any]? {
        file("store/native-credentials.json")
    }

    private func preferencesFile() -> [String: Any] {
        file("store/native-preferences.json") ?? [:]
    }

    private func file(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: location.directory.appendingPathComponent(path)) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The queue of the desktop app's own player or, where it plays through
    /// Chromium instead, the renderer's.
    private func playback(webQueue: String?) -> PlaybackPersistState? {
        let url = location.directory.appendingPathComponent("NativeAudio/playback-state.json")
        return (try? Data(contentsOf: url)).flatMap(PlaybackPersistState.init(desktopPlayer:))
            ?? webQueue.flatMap { PlaybackPersistState(webQueue: Data($0.utf8)) }
    }

    // MARK: Encrypted values

    private static func encryptedValue(_ stored: [String: Any], _ key: String) -> String? {
        guard let value = stored[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    /// The renderer's stores, unless they are there in plain text.
    private static func encryptedDocuments(in preferences: [String: Any]) -> String? {
        preferences["preferences"] is [String: Any]
            ? nil : encryptedValue(preferences, "encryptedPreferences")
    }

    /// The keychain password that opens `value`, or nil when none does. Stops
    /// at the first one the user does not allow.
    private func keychainPassword(opening value: String) throws -> Data? {
        for account in keychain.accounts() {
            do {
                let password = try keychain.password(account)
                if Self.open(value, with: password) != nil { return password }
            } catch ElectronKeychain.Failure.denied {
                throw DesktopMigrationError.keychainDenied
            } catch {
                NativeLogger.shared.warn(
                    "Cannot read a desktop app keychain item: \(error)", source: "Migration"
                )
            }
        }
        return nil
    }

    private static func open(_ value: String, with password: Data?) -> [String: Any]? {
        guard let password,
              let data = ElectronSafeStorage.decrypt(value, password: password) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    // MARK: Account

    /// nil for a sign-in that lacks something this app cannot do without.
    private static func credentials(_ values: [String: Any]) -> ServerCredentials? {
        func text(_ key: String) -> String? {
            guard let value = values[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        guard let serverUrl = text("serverUrl"), let username = text("username"),
              let password = text("password"), let authType = text("authType") else { return nil }
        return ServerCredentials(
            serverUrl: serverUrl,
            username: username,
            password: password,
            authType: authType,
            protocolVersion: text("protocolVersion") ?? SubsonicAuthBuilder.defaultVersion,
            serverType: text("serverType") ?? "subsonic",
            fallbackUrl: text("fallbackUrl")
        )
    }

    /// The addresses the user entered, which the renderer keeps. The
    /// credentials name the one in use and know no primary.
    private static func addresses(
        of credentials: ServerCredentials,
        appStore: String?
    ) -> (primary: String, fallback: String?) {
        func normalized(_ value: Any?) -> String? {
            guard var text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return nil
            }
            while text.hasSuffix("/") { text.removeLast() }
            return text.isEmpty ? nil : text
        }

        let active = normalized(credentials.serverUrl)
        if let root = appStore.flatMap({
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }),
            let data = (root["state"] as? [String: Any])?["data"] as? [String: Any],
            let primary = normalized(data["primaryUrl"]) ?? normalized(data["url"]) {
            let fallback = normalized(data["fallbackUrl"])
            if [primary, fallback].contains(active) {
                return (primary, fallback == primary ? nil : fallback)
            }
        }
        let fallback = normalized(credentials.fallbackUrl)
        return (credentials.serverUrl, fallback == active ? nil : fallback)
    }
}

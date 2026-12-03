import Foundation
import Perception

/// Taking over what the Electron desktop app (Aonsoku Desktop) has on this
/// Mac. Offered while this app has no data of its own: asked at launch until
/// the user answers, and on the login screen after that.
@MainActor
@Perceptible
public final class DesktopMigrationStore {
    public enum Phase: Equatable, Sendable {
        /// The question.
        case offer
        /// Reading the desktop app's data, which waits for the user to allow
        /// its keychain password, and taking it over.
        case copying
        /// The account is in use here and the downloads follow; see
        /// `DownloadsStore.desktopImport`.
        case importingDownloads
        case failed(DesktopMigrationError)
        case finished(DesktopMigrationSummary)
    }

    /// The desktop app is signed in on this Mac and this app has no data.
    public private(set) var isAvailable = false
    /// Whether the question, or what came of it, is on screen.
    public private(set) var isPresented = false
    public private(set) var phase = Phase.offer
    /// Whether macOS is going to ask the user about the keychain password.
    public private(set) var asksForKeychain = false

    public var isRunning: Bool { phase == .copying || phase == .importingDownloads }

    /// Puts the data to use: signs in and starts the account's stores.
    @PerceptionIgnored var adopt: ((DesktopAppData) throws -> DesktopMigrationSummary)?
    /// The migration ended, its downloads included.
    @PerceptionIgnored var onFinished: (() -> Void)?

    @PerceptionIgnored private let reader: DesktopAppDataReader?
    @PerceptionIgnored private let preferences: PreferencesService
    @PerceptionIgnored private let downloads: DownloadsStore

    static let answeredKey = "desktop.migration.answered.v1"

    init(
        reader: DesktopAppDataReader?,
        preferences: PreferencesService,
        downloads: DownloadsStore
    ) {
        self.reader = reader
        self.preferences = preferences
        self.downloads = downloads
    }

    /// Looks for the desktop app's sign-in and asks the user about it unless
    /// they answered before.
    func look() {
        guard let reader, let signIn = reader.signIn() else { return }
        asksForKeychain = signIn == .encrypted
        isAvailable = true
        isPresented = preferences.getString(Self.answeredKey) == nil
    }

    /// An account is in use here, so there is nothing to offer any more.
    func withdraw() {
        isAvailable = false
        if !isRunning { isPresented = false }
    }

    /// Asks again, from the login screen.
    public func present() {
        guard isAvailable, !isRunning else { return }
        phase = .offer
        isPresented = true
    }

    /// Closes the sheet. Closing the question is an answer, closing running
    /// downloads leaves them running.
    public func close() {
        switch phase {
        case .copying: return
        case .offer: preferences.setString("declined", for: Self.answeredKey)
        case .importingDownloads, .failed, .finished: break
        }
        isPresented = false
    }

    public func migrate() async {
        guard let reader, isAvailable, !isRunning else { return }
        phase = .copying
        let summary: DesktopMigrationSummary
        do {
            let data = try await Self.read(reader).get()
            guard let adopt else { throw DesktopMigrationError.storageFailed }
            summary = try adopt(data)
        } catch {
            phase = .failed(error as? DesktopMigrationError ?? .storageFailed)
            return
        }
        preferences.setString("migrated", for: Self.answeredKey)
        phase = .importingDownloads
        await downloads.refreshDesktopDownloads()
        if case let .ready(found) = downloads.desktopImport, !found.isUpToDate {
            await downloads.importDesktopDownloads()
        }
        phase = .finished(summary)
        onFinished?()
    }

    /// Not on one of Swift's own threads, which must not block: macOS asks the
    /// user about the keychain password meanwhile.
    private static func read(
        _ reader: DesktopAppDataReader
    ) async -> Result<DesktopAppData, any Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Result { try reader.read() })
            }
        }
    }
}

/// What a migration brought over, downloads aside.
public struct DesktopMigrationSummary: Equatable, Sendable {
    public let username: String
    public let serverUrl: String
    /// Songs in the queue, the manually added ones included.
    public let queuedSongs: Int
    public let playedSongs: Int
    public let pinnedItems: Int
}

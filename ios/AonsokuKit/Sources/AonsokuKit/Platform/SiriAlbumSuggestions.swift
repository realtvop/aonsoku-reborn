import CryptoKit
import Foundation
#if os(iOS)
import Intents
#endif

enum SiriAlbumSuggestions {
    private static let prefix = "aonsoku-album:"

    static var isAvailable: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// Returns nil for a suggestion belonging to a different signed-in library.
    static func albumID(for identifier: String, credentials: ServerCredentials) -> String? {
        let prefix = identifierPrefix(for: credentials)
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        return String(identifier.dropFirst(prefix.count))
    }

    static func donate(
        song: QueueSong, startedAt: Date, credentials: ServerCredentials,
        db: DatabaseManager, storage: StorageLayout
    ) async {
        #if os(iOS)
        guard let albumID = song.albumId, matchesCurrentAccount(credentials) else { return }
        let album = try? AlbumRepository(db: db.dbPool).getById(albumID)
        let name = album?.name ?? song.album
        guard !name.isEmpty else { return }

        let cache = ImageCacheManager(
            db: db.dbPool, client: NetworkService.shared.client(for: .artwork),
            credentialsProvider: { matchesCurrentAccount(credentials) ? credentials : nil }, storage: storage
        )
        let coverID = album?.coverArt ?? song.coverArtId ?? albumID
        var artwork = cache.readCoverImage(coverArtId: coverID)?.data
        if artwork == nil {
            if let url = try? await cache.downloadCoverImage(coverArtId: coverID, size: "300") {
                artwork = try? Data(contentsOf: url)
            }
            if artwork == nil, let songCoverID = song.coverArtId, songCoverID != coverID {
                artwork = cache.readCoverImage(coverArtId: songCoverID)?.data
            }
        }

        guard !Task.isCancelled, matchesCurrentAccount(credentials) else { return }
        let item = INMediaItem(
            identifier: identifierPrefix(for: credentials) + albumID,
            title: name, type: .album, artwork: artwork.map { INImage(imageData: $0) },
            artist: album?.artist ?? song.artist
        )
        let intent = INPlayMediaIntent(
            mediaItems: nil, mediaContainer: item, playShuffled: nil, playbackRepeatMode: .unknown,
            resumePlayback: nil, playbackQueueLocation: .unknown, playbackSpeed: nil, mediaSearch: nil
        )
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.dateInterval = DateInterval(start: startedAt, duration: 0)
        do {
            try await interaction.donate()
        } catch {
            NativeLogger.shared.warn("Media suggestion donation failed: \(error.localizedDescription)", source: "Siri")
        }
        #endif
    }

    static func matchesCurrentAccount(_ credentials: ServerCredentials) -> Bool {
        guard let current = KeychainManager.retrieve() else { return false }
        return current.serverUrl == credentials.serverUrl && current.username == credentials.username
    }

    private static func identifierPrefix(for credentials: ServerCredentials) -> String {
        let account = "\(credentials.serverUrl)\u{0}\(credentials.username)"
        let digest = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return prefix + digest + ":"
    }
}

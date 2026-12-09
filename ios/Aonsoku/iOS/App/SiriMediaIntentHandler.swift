import AonsokuKit
import Intents

/// Handles SiriKit media intents in-process (iOS 14+), allowing Siri to
/// start/resume playback when the app is not open and to favorite/unfavorite
/// the currently playing song.
final class SiriMediaIntentHandler: NSObject,
    INPlayMediaIntentHandling,
    INUpdateMediaAffinityIntentHandling
{
    static let shared = SiriMediaIntentHandler()

    /// The live app model, set when `AppDelegate` creates it. Siri plays
    /// through its `PlayerStore` and library, the same core queue and
    /// library the UI uses.
    @MainActor weak var app: AppModel?

    // MARK: - INPlayMediaIntentHandling

    func resolveMediaItems(
        for intent: INPlayMediaIntent,
        with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void
    ) {
        if let album = suggestedAlbum(in: intent) {
            completion([.success(with: album)])
            return
        }
        if let existing = intent.mediaItems, !existing.isEmpty {
            completion(INPlayMediaMediaItemResolutionResult.successes(with: existing))
            return
        }

        Task { @MainActor in
            guard let app = self.app else {
                completion([.unsupported()])
                return
            }

            let query = intent.mediaSearch?.mediaName
                ?? intent.mediaSearch?.artistName
                ?? intent.mediaSearch?.albumName

            if let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty
            {
                let songs = (try? await app.repository.search(trimmed, limit: 20).songs) ?? []
                guard !songs.isEmpty else {
                    completion([.unsupported(forReason: .unsupportedMediaType)])
                    return
                }
                let items = songs.prefix(20).map { song in
                    INMediaItem(
                        identifier: "song:\(song.id)",
                        title: song.title,
                        type: .song,
                        artwork: nil,
                        artist: song.artist
                    )
                }
                completion(INPlayMediaMediaItemResolutionResult.successes(with: items))
                return
            }

            // Generic "Play music on Aonsoku" -> resume the queue or fall back.
            let resumeItem = INMediaItem(
                identifier: "resume",
                title: "Aonsoku",
                type: .music,
                artwork: nil
            )
            completion([.success(with: resumeItem)])
        }
    }

    func handle(
        intent: INPlayMediaIntent,
        completion: @escaping (INPlayMediaIntentResponse) -> Void
    ) {
        Task { @MainActor in
            guard let app = self.app else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            let player = app.player
            let shuffle = intent.playShuffled ?? false

            if let album = self.suggestedAlbum(in: intent) {
                let played = await player.playSuggestedAlbum(identifier: album.identifier, shuffle: shuffle)
                completion(INPlayMediaIntentResponse(code: played ? .success : .failure, userActivity: nil))
                return
            }

            // 1. Play resolved songs from a specific search query.
            let songIds = (intent.mediaItems ?? [])
                .compactMap(\.identifier)
                .filter { $0.hasPrefix("song:") }
                .map { String($0.dropFirst("song:".count)) }

            if !songIds.isEmpty,
               let matched = try? await app.repository.songs(ids: songIds),
               !matched.isEmpty
            {
                player.play(matched, shuffle: shuffle, sourceName: "Siri", confirmed: true)
                completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                return
            }

            // 2. Resume the restored playback queue if available.
            if player.queue.current != nil {
                if let requested = intent.playShuffled, requested != player.isShuffleActive {
                    player.toggleShuffle()
                }
                player.resume()
                completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                return
            }

            // 3. No queue: play favorite songs, or the first songs of the library.
            let starred = (try? await app.repository.songs(
                SongListQuery(favoritesOnly: true), offset: 0, limit: 50
            ).items) ?? []
            let fallback = !starred.isEmpty
                ? starred
                : ((try? await app.repository.songs(SongListQuery(), offset: 0, limit: 50).items) ?? [])

            guard !fallback.isEmpty else {
                completion(INPlayMediaIntentResponse(code: .failureUnknownMediaType, userActivity: nil))
                return
            }
            player.play(fallback, shuffle: shuffle, sourceName: "Siri", confirmed: true)
            completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
        }
    }

    // MARK: - INUpdateMediaAffinityIntentHandling

    func resolveAffinityType(
        for intent: INUpdateMediaAffinityIntent,
        with completion: @escaping (INMediaAffinityTypeResolutionResult) -> Void
    ) {
        switch intent.affinityType {
        case .like, .dislike:
            completion(.success(with: intent.affinityType))
        default:
            completion(.needsValue())
        }
    }

    func handle(
        intent: INUpdateMediaAffinityIntent,
        completion: @escaping (INUpdateMediaAffinityIntentResponse) -> Void
    ) {
        Task { @MainActor in
            guard let app = self.app, let songId = app.player.currentSong?.id else {
                completion(INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil))
                return
            }
            let isFavorite = intent.affinityType == .like
            await app.favorites.setFavorite(.song, id: songId, isFavorite: isFavorite)
            app.services.audio.setLikeActive(isFavorite)
            completion(INUpdateMediaAffinityIntentResponse(code: .success, userActivity: nil))
        }
    }

    // MARK: - Helpers

    private func suggestedAlbum(in intent: INPlayMediaIntent) -> INMediaItem? {
        // The system can deliver the album as the container or as a media item.
        if let container = intent.mediaContainer, container.type == .album {
            return container
        }
        return intent.mediaItems?.first { $0.type == .album && $0.identifier != nil }
    }
}

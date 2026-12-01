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

    private let services: AppServices
    /// Weak reference to the live UI `FavoritesStore`, set when `AppModel` is
    /// created so foreground heart state stays in sync with Siri mutations.
    weak var favorites: FavoritesStore?

    init(services: AppServices = .shared) {
        self.services = services
    }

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

        ensureServicesReady { [weak self] in
            guard let self else {
                completion([.unsupported()])
                return
            }

            let query = intent.mediaSearch?.mediaName
                ?? intent.mediaSearch?.artistName
                ?? intent.mediaSearch?.albumName

            if let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty
            {
                if let results = try? self.services.library.search(
                    query: trimmed,
                    artistCount: 1,
                    albumCount: 1,
                    songCount: 20
                ), !results.songs.isEmpty {
                    let items = results.songs.prefix(20).map { song in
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
                completion([.unsupported(forReason: .unsupportedMediaType)])
                return
            }

            // Generic "Play music on Aonsoku" -> resume persisted queue or fallback library.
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
        ensureServicesReady { [weak self] in
            guard let self else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }

            if let album = self.suggestedAlbum(in: intent) {
                Task { @MainActor in
                    let played = await self.services.audio.playSuggestedAlbum(
                        identifier: album.identifier,
                        shuffle: intent.playShuffled ?? false
                    )
                    completion(INPlayMediaIntentResponse(
                        code: played ? .success : .failure, userActivity: nil
                    ))
                }
                return
            }

            // 1. Play resolved songs from a specific search query.
            let songIds = (intent.mediaItems ?? [])
                .compactMap(\.identifier)
                .filter { $0.hasPrefix("song:") }
                .map { String($0.dropFirst("song:".count)) }

            if !songIds.isEmpty,
               let matched = try? self.services.library.songs(ids: songIds),
               !matched.isEmpty
            {
                self.startQueue(
                    from: matched,
                    shuffle: intent.playShuffled ?? false
                )
                completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                return
            }

            // 2. Resume the restored playback queue if available.
            if let snapshot = self.services.audio.fullState(), !snapshot.contextSongs.isEmpty {
                if let shuffle = intent.playShuffled {
                    self.services.audio.setShuffle(shuffle)
                }
                self.services.audio.play { result in
                    switch result {
                    case .success:
                        completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                    case .failure:
                        completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                    }
                }
                return
            }

            // 3. Fallback when no persisted queue exists: play starred songs or first 50 library songs.
            let starred = (try? self.services.library.songs(
                limit: 50,
                filter: LibrarySongFilter(starredOnly: true)
            ).items) ?? []
            let fallback = !starred.isEmpty
                ? starred
                : ((try? self.services.library.songs(limit: 50).items) ?? [])

            guard !fallback.isEmpty else {
                completion(INPlayMediaIntentResponse(code: .failureUnknownMediaType, userActivity: nil))
                return
            }

            self.startQueue(
                from: fallback,
                shuffle: intent.playShuffled ?? false
            )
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
        ensureServicesReady { [weak self] in
            guard let self,
                  let songId = self.services.audio.fullState()?.currentSongId
            else {
                completion(INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil))
                return
            }

            let isFavorite = (intent.affinityType == .like)
            Task { [weak self] in
                guard let self else {
                    completion(INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil))
                    return
                }
                if let favorites = self.favorites {
                    await favorites.setFavorite(.song, id: songId, isFavorite: isFavorite)
                    self.services.audio.setLikeActive(isFavorite)
                    completion(INUpdateMediaAffinityIntentResponse(code: .success, userActivity: nil))
                    return
                }

                do {
                    let api = LiveSubsonicAPI()
                    if isFavorite {
                        try await api.star(.song(songId))
                    } else {
                        try await api.unstar(.song(songId))
                    }
                    try? self.services.library.setStarred(songIds: [songId], starred: isFavorite)
                    self.services.audio.setLikeActive(isFavorite)
                    completion(INUpdateMediaAffinityIntentResponse(code: .success, userActivity: nil))
                } catch {
                    completion(INUpdateMediaAffinityIntentResponse(code: .failure, userActivity: nil))
                }
            }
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

    /// Starts `AudioService` on the main thread so `restorePlaybackState()`
    /// completes before reading `fullState()`, and ensures SQLite is ready.
    private func ensureServicesReady(_ work: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.services.audio.start()
            _ = self.services.library.initialize(startAutomaticSync: false)
            work()
        }
    }

    private func startQueue(from songs: [LibrarySong], shuffle: Bool) {
        let original = songs.map(makeQueueSong)
        let queue = shuffle ? original.shuffled() : original
        services.audio.setContextQueue(
            songs: queue,
            currentIndex: 0,
            sourceName: "Siri",
            autoplay: true
        )
        if shuffle {
            services.audio.markAsShuffled(originalSongs: original)
        }
    }

    private func makeQueueSong(_ song: LibrarySong) -> QueueSong {
        let streamUrl = services.authentication.streamURL(songId: song.id)?.absoluteString ?? ""
        return QueueSong(
            id: song.id,
            title: song.title,
            artist: song.artist ?? "",
            artistId: song.artistId,
            album: song.album ?? "",
            albumId: song.albumId,
            duration: Double(song.duration),
            coverArtId: song.coverArt,
            streamUrl: streamUrl
        )
    }
}

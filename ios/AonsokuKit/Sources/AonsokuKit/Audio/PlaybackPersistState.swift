import Foundation

struct QueueSourceId: Codable, Equatable {
    let type: String
    let id: String
}

struct PlaybackPersistState: Codable {
    var contextSongs: [QueueSong]
    var currentIndex: Int
    var userQueue: [QueueSong]
    var originalContextSongs: [QueueSong]
    var originalUserSongs: [QueueSong]
    var isShuffleActive: Bool
    var shuffleHistory: [String]
    var shuffleStartHistory: [String]
    var loopState: String
    var isInUserQueue: Bool
    var playedUserQueueHistory: [QueueSong]
    var sourceId: QueueSourceId?
    var sourceName: String?
    var currentTime: Double

    init(from engine: NativeQueueEngine, currentTime: Double) {
        self.contextSongs = engine.contextSongs
        self.currentIndex = engine.currentIndex
        self.userQueue = engine.userQueue
        self.originalContextSongs = engine.originalContextSongs
        self.originalUserSongs = engine.originalUserSongs
        self.isShuffleActive = engine.isShuffleActive
        self.shuffleHistory = engine.shuffleHistory
        self.shuffleStartHistory = engine.shuffleStartHistory
        self.loopState = engine.loopState.rawValue
        self.isInUserQueue = engine.isInUserQueue
        self.playedUserQueueHistory = engine.playedUserQueueHistory
        self.sourceId = engine.sourceId
        self.sourceName = engine.sourceName
        self.currentTime = currentTime
    }
}

// MARK: - Queues of the other apps

extension PlaybackPersistState {
    /// The queue as the web player's store keeps it: Subsonic songs and no
    /// position. Nil when it holds no songs.
    init?(webQueue data: Data) {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let context = raw["contextQueue"] as? [String: Any],
              let songs = context["songs"] as? [[String: Any]], !songs.isEmpty else {
            return nil
        }
        let list = { (value: Any?) in
            (value as? [[String: Any]] ?? []).map(QueueSong.init(webSong:))
        }
        self.init(
            raw,
            context: context,
            contextSongs: songs.map(QueueSong.init(webSong:)),
            userQueue: list((raw["userQueue"] as? [String: Any])?["songs"]),
            list: list
        )
    }

    /// The queue and position as the desktop app's player saves them
    /// (`NativeFullState` of the audio contract). Nil when it holds no songs or
    /// is damaged.
    init?(desktopPlayer data: Data) {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let context = raw["contextQueue"] as? [String: Any] else {
            return nil
        }
        let list = { (value: Any?) in
            (value as? [[String: Any]] ?? []).map(QueueSong.init(desktopSong:))
        }
        let songs = list(context["songs"])
        guard !songs.isEmpty, songs.allSatisfy({ !$0.id.isEmpty }) else { return nil }
        self.init(
            raw,
            context: context,
            contextSongs: songs,
            userQueue: list(raw["userQueue"]),
            list: list
        )
        loopState = (raw["loopState"] as? String).flatMap(LoopState.init(rawValue:))?.rawValue
            ?? loopState
        let time = (raw["currentTime"] as? NSNumber)?.doubleValue ?? 0
        let length = currentSong?.duration ?? 0
        // A song left at its end starts over.
        currentTime = time > 0 && (length <= 0 || time < length) ? time : 0
    }

    /// The song this state resumes with.
    private var currentSong: QueueSong? {
        if isInUserQueue { return userQueue.first }
        return contextSongs.indices.contains(currentIndex) ? contextSongs[currentIndex] : nil
    }

    /// What the two formats have in common.
    private init(
        _ raw: [String: Any],
        context: [String: Any],
        contextSongs: [QueueSong],
        userQueue: [QueueSong],
        list: (Any?) -> [QueueSong]
    ) {
        self.contextSongs = contextSongs
        self.userQueue = userQueue
        currentIndex = min(
            max(0, context["currentIndex"] as? Int ?? 0), max(0, contextSongs.count - 1)
        )
        originalContextSongs = list(raw["originalContextSongs"])
        originalUserSongs = list(raw["originalUserSongs"])
        isShuffleActive = raw["isShuffleActive"] as? Bool ?? false
        shuffleHistory = raw["shuffleHistory"] as? [String] ?? []
        shuffleStartHistory = raw["shuffleStartHistory"] as? [String] ?? []
        loopState = LoopState.off.rawValue
        isInUserQueue = !userQueue.isEmpty && (raw["isInUserQueue"] as? Bool ?? false)
        playedUserQueueHistory = list(raw["playedUserQueueHistory"])
        if let source = context["sourceId"] as? [String: Any],
           let type = source["type"] as? String,
           let id = source["id"] as? String {
            sourceId = QueueSourceId(type: type, id: id)
        }
        sourceName = context["sourceName"] as? String
        currentTime = 0
    }
}

private extension QueueSong {
    /// A Subsonic song as the web player queues it.
    init(webSong dictionary: [String: Any]) {
        var song = dictionary
        song["streamUrl"] = LibraryMediaReference(songID: dictionary["id"] as? String ?? "").urlString
        if song["coverArtId"] == nil { song["coverArtId"] = song["coverArt"] as? String }
        self.init(from: song)
    }

    /// A song of the desktop app's queue. The file it names is in that app's
    /// cache; this app looks in its own.
    init(desktopSong dictionary: [String: Any]) {
        var song = dictionary
        song["cachedFileUri"] = nil
        if song["replayGain"] == nil {
            song["replayGain"] = (song["song"] as? [String: Any])?["replayGain"]
        }
        switch URLComponents(string: song["streamUrl"] as? String ?? "")?.scheme?.lowercased() {
        case "aonsoku-media", "http", "https":
            break
        default:
            song["streamUrl"] = LibraryMediaReference(
                songID: dictionary["id"] as? String ?? ""
            ).urlString
        }
        self.init(from: song)
    }
}

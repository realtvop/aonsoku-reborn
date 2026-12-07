import Foundation

public struct QueueSong: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let artistId: String?
    public let album: String
    public let albumId: String?
    public let duration: Double
    public let coverArtId: String?
    /// A logical library reference or an original external audio URL. Resolved
    /// authenticated/proxy URLs belong only to the playback transport.
    public let streamUrl: String
    public let cachedFileUri: String?
    /// Loudness tags for ReplayGain; nil when the server sent none.
    public let replayGain: AudioReplayGain?

    public init(
        id: String,
        title: String,
        artist: String,
        artistId: String? = nil,
        album: String,
        albumId: String? = nil,
        duration: Double,
        coverArtId: String? = nil,
        streamUrl: String,
        cachedFileUri: String? = nil,
        replayGain: AudioReplayGain? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.album = album
        self.albumId = albumId
        self.duration = duration
        self.coverArtId = coverArtId
        self.streamUrl = LibraryMediaReference.canonicalStreamURL(streamUrl, songID: id)
        self.cachedFileUri = cachedFileUri
        self.replayGain = replayGain
    }

    init(song: Song, useAlbumCover: Bool) {
        self.init(
            id: song.id,
            title: song.title,
            artist: song.artistLine,
            artistId: song.artistId,
            album: song.album,
            albumId: song.albumId,
            duration: Double(song.duration),
            coverArtId: useAlbumCover ? (song.albumId ?? song.coverArt) : song.coverArt,
            streamUrl: LibraryMediaReference(songID: song.id).urlString,
            replayGain: song.replayGain.map {
                AudioReplayGain(
                    trackGain: $0.trackGain, trackPeak: $0.trackPeak,
                    albumGain: $0.albumGain, albumPeak: $0.albumPeak
                )
            }
        )
    }

    init(from dict: [String: Any]) {
        self.init(
            id: dict["id"] as? String ?? "",
            title: dict["title"] as? String ?? "",
            artist: dict["artist"] as? String ?? "",
            artistId: dict["artistId"] as? String,
            album: dict["album"] as? String ?? "",
            albumId: dict["albumId"] as? String,
            duration: dict["duration"] as? Double ?? 0,
            coverArtId: dict["coverArtId"] as? String,
            streamUrl: dict["streamUrl"] as? String ?? "",
            cachedFileUri: dict["cachedFileUri"] as? String,
            replayGain: (dict["replayGain"] as? [String: Any]).flatMap(AudioReplayGain.init(from:))
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, artistId, album, albumId, duration, coverArtId
        case streamUrl, cachedFileUri, replayGain
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            title: try values.decode(String.self, forKey: .title),
            artist: try values.decode(String.self, forKey: .artist),
            artistId: try values.decodeIfPresent(String.self, forKey: .artistId),
            album: try values.decode(String.self, forKey: .album),
            albumId: try values.decodeIfPresent(String.self, forKey: .albumId),
            duration: try values.decode(Double.self, forKey: .duration),
            coverArtId: try values.decodeIfPresent(String.self, forKey: .coverArtId),
            streamUrl: try values.decode(String.self, forKey: .streamUrl),
            cachedFileUri: try values.decodeIfPresent(String.self, forKey: .cachedFileUri),
            replayGain: try values.decodeIfPresent(AudioReplayGain.self, forKey: .replayGain)
        )
    }

    func toDict() -> [String: Any] {
        var dict: [String: Any] = [
            "id": id,
            "title": title,
            "artist": artist,
            "album": album,
            "duration": duration,
            "streamUrl": streamUrl,
        ]
        if let artistId = artistId { dict["artistId"] = artistId }
        if let albumId = albumId { dict["albumId"] = albumId }
        if let coverArtId = coverArtId { dict["coverArtId"] = coverArtId }
        if let cachedFileUri = cachedFileUri { dict["cachedFileUri"] = cachedFileUri }
        if let replayGain = replayGain { dict["replayGain"] = replayGain.toDict() }
        return dict
    }
}

import Foundation

/// One listen in the play history: the song as it was when played, so it
/// shows without looking it up, under the web's field names.
struct PlayHistoryEntry {
    var song: Song
    /// A UUID; nil on entries of older versions.
    var eventId: String?
    /// When the listen started; nil likewise.
    var playedAt: Date?

    init(song: Song, startedAt: Date) {
        self.song = song
        eventId = UUID().uuidString.lowercased()
        playedAt = startedAt
    }

    init?(json: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let song = Song(historyObject: object) else { return nil }
        self.song = song
        eventId = object["historyEventId"] as? String
        playedAt = (object["historyPlayedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }

    func json() throws -> String {
        var object = song.historyJSONObject
        object.put(eventId, at: "historyEventId")
        object.put(playedAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }, at: "historyPlayedAt")
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let value = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return value
    }
}

extension Song {
    /// Reads a song saved as `historyJSONObject`.
    init?(historyObject object: [String: Any]) {
        func string(_ key: String) -> String? {
            if let text = object[key] as? String { return text.isEmpty ? nil : text }
            if let number = object[key] as? NSNumber { return number.stringValue }
            return nil
        }
        func number(_ key: String) -> NSNumber? {
            if let number = object[key] as? NSNumber { return number }
            if let text = object[key] as? String, let value = Double(text) { return NSNumber(value: value) }
            return nil
        }
        func int(_ key: String) -> Int? { number(key)?.intValue }
        func date(_ key: String) -> Date? { string(key).flatMap(SubsonicDate.parse) }
        func credit(_ value: [String: Any]) -> ArtistCredit? {
            guard let name = (value["name"] as? String) ?? (value["artist"] as? String), !name.isEmpty else { return nil }
            return ArtistCredit(id: value["id"] as? String, name: name)
        }
        func credits(_ key: String) -> [ArtistCredit] {
            (object[key] as? [[String: Any]] ?? []).compactMap(credit)
        }
        guard let id = string("id") else { return nil }
        let contributors = (object["contributors"] as? [[String: Any]] ?? []).compactMap { value -> Contributor? in
            guard let role = value["role"] as? String, !role.isEmpty,
                  let artist = (value["artist"] as? [String: Any]).flatMap(credit) else { return nil }
            return Contributor(role: role, subRole: value["subRole"] as? String, artist: artist)
        }
        let genres = (object["genres"] as? [[String: Any]] ?? []).compactMap { value -> String? in
            ((value["name"] as? String) ?? (value["value"] as? String)).flatMap { $0.isEmpty ? nil : $0 }
        }
        let gain = object["replayGain"] as? [String: Any]
        func gainValue(_ key: String) -> Double? {
            (gain?[key] as? NSNumber)?.doubleValue ?? (gain?[key] as? String).flatMap(Double.init)
        }
        let replayGain: ReplayGainInfo? = {
            let values = ["trackGain", "trackPeak", "albumGain", "albumPeak", "baseGain", "fallbackGain"].map(gainValue)
            guard values.contains(where: { $0 != nil }) else { return nil }
            return ReplayGainInfo(
                trackGain: values[0], trackPeak: values[1], albumGain: values[2],
                albumPeak: values[3], baseGain: values[4], fallbackGain: values[5]
            )
        }()
        self.init(
            id: id,
            parent: string("parent"),
            title: string("title") ?? "",
            album: string("album") ?? "",
            albumId: string("albumId"),
            artist: string("artist") ?? "",
            artistId: string("artistId"),
            artists: credits("artists"),
            displayArtist: string("displayArtist"),
            albumArtists: credits("albumArtists"),
            displayAlbumArtist: string("displayAlbumArtist"),
            displayComposer: string("displayComposer"),
            contributors: contributors,
            track: int("track"),
            discNumber: int("discNumber"),
            year: int("year"),
            genre: string("genre"),
            genres: genres,
            coverArt: string("coverArt"),
            duration: int("duration") ?? 0,
            bitRate: int("bitRate"),
            bitDepth: int("bitDepth"),
            samplingRate: int("samplingRate"),
            channelCount: int("channelCount"),
            size: number("size")?.int64Value,
            suffix: string("suffix"),
            contentType: string("contentType"),
            path: string("path"),
            playCount: int("playCount"),
            played: date("played"),
            created: date("created"),
            starred: date("starred"),
            userRating: int("userRating"),
            bpm: int("bpm"),
            comment: string("comment"),
            musicBrainzId: string("musicBrainzId"),
            replayGain: replayGain,
            explicitStatus: string("explicitStatus").flatMap(ExplicitStatus.init(rawValue:)),
            mediaType: string("mediaType"),
            sortName: string("sortName")
        )
    }

    /// The Subsonic song shape that `init(historyObject:)` reads.
    fileprivate var historyJSONObject: [String: Any] {
        var object: [String: Any] = [
            "id": id,
            "title": title,
            "album": album,
            "artist": artist,
            "duration": duration,
            "artists": artists.map { $0.historyJSONObject },
            "albumArtists": albumArtists.map { $0.historyJSONObject },
            "contributors": contributors.map { $0.historyJSONObject },
            "genres": genres.map { ["name": $0] },
        ]
        object.put(parent, at: "parent")
        object.put(albumId, at: "albumId")
        object.put(artistId, at: "artistId")
        object.put(displayArtist, at: "displayArtist")
        object.put(displayAlbumArtist, at: "displayAlbumArtist")
        object.put(displayComposer, at: "displayComposer")
        object.put(track, at: "track")
        object.put(discNumber, at: "discNumber")
        object.put(year, at: "year")
        object.put(genre, at: "genre")
        object.put(coverArt, at: "coverArt")
        object.put(bitRate, at: "bitRate")
        object.put(bitDepth, at: "bitDepth")
        object.put(samplingRate, at: "samplingRate")
        object.put(channelCount, at: "channelCount")
        object.put(size, at: "size")
        object.put(suffix, at: "suffix")
        object.put(contentType, at: "contentType")
        object.put(path, at: "path")
        object.put(playCount, at: "playCount")
        object.put(played?.subsonicTimestamp, at: "played")
        object.put(created?.subsonicTimestamp, at: "created")
        object.put(starred?.subsonicTimestamp, at: "starred")
        object.put(userRating, at: "userRating")
        object.put(bpm, at: "bpm")
        object.put(comment, at: "comment")
        object.put(musicBrainzId, at: "musicBrainzId")
        object.put(replayGain?.historyJSONObject, at: "replayGain")
        object.put(explicitStatus?.rawValue, at: "explicitStatus")
        object.put(mediaType, at: "mediaType")
        object.put(sortName, at: "sortName")
        return object
    }
}

private extension ArtistCredit {
    var historyJSONObject: [String: Any] {
        var result: [String: Any] = ["name": name]
        result.put(id, at: "id")
        return result
    }
}

private extension Contributor {
    var historyJSONObject: [String: Any] {
        var result: [String: Any] = [
            "role": role,
            "artist": artist.historyJSONObject,
        ]
        result.put(subRole, at: "subRole")
        return result
    }
}

private extension ReplayGainInfo {
    var historyJSONObject: [String: Any] {
        var result: [String: Any] = [:]
        result.put(trackGain, at: "trackGain")
        result.put(trackPeak, at: "trackPeak")
        result.put(albumGain, at: "albumGain")
        result.put(albumPeak, at: "albumPeak")
        result.put(baseGain, at: "baseGain")
        result.put(fallbackGain, at: "fallbackGain")
        return result
    }
}

private extension Dictionary where Key == String, Value == Any {
    mutating func put<T>(_ value: T?, at key: String) {
        if let value { self[key] = value }
    }
}

private extension Date {
    var subsonicTimestamp: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: self)
    }
}

import AonsokuCoreGenerated
import Foundation

private enum StoredMediaValue {
    static func date(_ value: String?, milliseconds: Int? = nil) -> Date? {
        if let value {
            if let numeric = Double(value) {
                return numericDate(numeric)
            }
            if let parsed = SubsonicDate.parse(value) {
                return parsed
            }
        }
        return milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
    }

    static func genres(_ json: String?, fallback: String?) -> [String] {
        guard let value = jsonValue(json) else {
            return fallback.map { [$0] } ?? []
        }
        if let strings = value as? [String] {
            return strings.filter { !$0.isEmpty }
        }
        let items = (value as? [[String: Any]]) ?? (value as? [String: Any]).map { [$0] } ?? []
        let parsed = items.compactMap { item -> String? in
            for key in ["name", "value"] {
                if let text = item[key] as? String, !text.isEmpty { return text }
            }
            return nil
        }
        return parsed.isEmpty ? (fallback.map { [$0] } ?? []) : parsed
    }

    static func replayGain(_ json: String?) -> ReplayGainInfo? {
        guard let dict = jsonValue(json) as? [String: Any] else { return nil }
        let trackGain = double(dict["trackGain"])
        let trackPeak = double(dict["trackPeak"])
        let albumGain = double(dict["albumGain"])
        let albumPeak = double(dict["albumPeak"])
        let baseGain = double(dict["baseGain"])
        let fallbackGain = double(dict["fallbackGain"])
        guard trackGain != nil || trackPeak != nil || albumGain != nil || albumPeak != nil
            || baseGain != nil || fallbackGain != nil else { return nil }
        return ReplayGainInfo(
            trackGain: trackGain, trackPeak: trackPeak, albumGain: albumGain,
            albumPeak: albumPeak, baseGain: baseGain, fallbackGain: fallbackGain
        )
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func numericDate(_ value: Double) -> Date {
        let seconds = abs(value) >= 100_000_000_000 ? value / 1_000 : value
        return Date(timeIntervalSince1970: seconds)
    }

    private static func jsonValue(_ value: String?) -> Any? {
        guard let value, let data = value.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

extension AonsokuCoreGenerated.LibraryArtist {
    var mediaValue: Artist {
        Artist(
            id: id,
            name: rpcName,
            coverArt: coverArt,
            artistImageUrl: artistImageUrl,
            albumCount: Int(albumCount),
            starred: StoredMediaValue.date(starred, milliseconds: starredAt.map(Int.init)),
            musicBrainzId: musicBrainzId,
            sortName: sortName
        )
    }
}

extension SubsonicArtist {
    var mediaValue: Artist {
        Artist(
            id: id,
            name: rpcName,
            coverArt: coverArt,
            artistImageUrl: artistImageUrl,
            albumCount: Int(albumCount),
            starred: StoredMediaValue.date(starred),
            musicBrainzId: musicBrainzId,
            sortName: sortName
        )
    }
}

extension AonsokuCoreGenerated.LibraryAlbum {
    var mediaValue: Album {
        Album(
            id: id,
            name: rpcName,
            artist: artist,
            artistId: artistId,
            coverArt: coverArt,
            songCount: Int(songCount),
            duration: Int(duration),
            playCount: playCount.map(Int.init),
            created: StoredMediaValue.date(created),
            played: StoredMediaValue.date(played),
            starred: StoredMediaValue.date(starred, milliseconds: starredAt.map(Int.init)),
            year: year.map(Int.init),
            genre: genre,
            genres: genre.map { [$0] } ?? []
        )
    }
}

extension SubsonicAlbum {
    var mediaValue: Album {
        // TODO: Carry OpenSubsonic artist credits, multiple genres, disc titles and explicit status through the album contract.
        Album(
            id: id,
            name: rpcName,
            artist: artist,
            artistId: artistId,
            coverArt: coverArt,
            songCount: Int(songCount),
            duration: Int(duration),
            playCount: playCount.map(Int.init),
            created: StoredMediaValue.date(created),
            played: StoredMediaValue.date(played),
            starred: StoredMediaValue.date(starred),
            year: year.map(Int.init),
            genre: genre,
            genres: genre.map { [$0] } ?? []
        )
    }
}

extension AonsokuCoreGenerated.LibrarySong {
    var mediaValue: Song {
        Song(
            id: id,
            parent: parent,
            title: title,
            album: album ?? "",
            albumId: albumId,
            artist: artist ?? "",
            artistId: artistId,
            track: track.map(Int.init),
            discNumber: discNumber.map(Int.init),
            year: year.map(Int.init),
            genre: genre,
            genres: StoredMediaValue.genres(genresJson, fallback: genre),
            coverArt: coverArt,
            duration: Int(duration),
            bitRate: bitRate.map(Int.init),
            size: size,
            suffix: suffix,
            contentType: contentType,
            path: path,
            playCount: playCount.map(Int.init),
            played: StoredMediaValue.date(played, milliseconds: playedAt.map(Int.init)),
            created: StoredMediaValue.date(created),
            starred: StoredMediaValue.date(starred, milliseconds: starredAt.map(Int.init)),
            bpm: bpm.map(Int.init),
            comment: comment,
            musicBrainzId: musicBrainzId,
            replayGain: StoredMediaValue.replayGain(replayGainJson),
            mediaType: mediaType,
            sortName: sortName
        )
    }
}

extension SubsonicSong {
    var mediaValue: Song {
        Song(
            id: id,
            parent: parent,
            title: title,
            album: album,
            albumId: albumId,
            artist: artist,
            artistId: artistId,
            track: track.map(Int.init),
            discNumber: discNumber.map(Int.init),
            year: year.map(Int.init),
            genre: genre,
            genres: StoredMediaValue.genres(genresJson, fallback: genre),
            coverArt: coverArt,
            duration: Int(duration),
            bitRate: bitRate.map(Int.init),
            size: size,
            suffix: suffix,
            contentType: contentType,
            path: path,
            playCount: playCount.map(Int.init),
            played: StoredMediaValue.date(played, milliseconds: playedAt.map(Int.init)),
            created: StoredMediaValue.date(created),
            starred: StoredMediaValue.date(starred),
            bpm: bpm.map(Int.init),
            comment: comment,
            musicBrainzId: musicBrainzId,
            replayGain: StoredMediaValue.replayGain(replayGainJson),
            mediaType: mediaType,
            sortName: sortName
        )
    }
}

extension AonsokuCoreGenerated.LibraryPlaylist {
    var mediaValue: Playlist {
        Playlist(
            id: id,
            name: rpcName,
            comment: comment,
            owner: owner,
            isPublic: isPublic,
            songCount: Int(songCount),
            duration: Int(duration),
            created: StoredMediaValue.date(created),
            changed: StoredMediaValue.date(changed),
            coverArt: coverArt,
            starred: StoredMediaValue.date(starred, milliseconds: starredAt.map(Int.init))
        )
    }
}

extension SubsonicPlaylist {
    var mediaValue: Playlist {
        Playlist(
            id: id,
            name: rpcName,
            comment: comment,
            owner: owner,
            isPublic: isPublic ?? false,
            songCount: Int(songCount),
            duration: Int(duration),
            created: StoredMediaValue.date(created),
            changed: StoredMediaValue.date(changed),
            coverArt: coverArt,
            starred: StoredMediaValue.date(starred)
        )
    }
}

extension AonsokuCoreGenerated.LibraryGenre {
    var mediaValue: Genre {
        Genre(
            name: value,
            songCount: Int(songCount ?? 0),
            albumCount: Int(albumCount ?? 0)
        )
    }
}

extension SubsonicAlbumDetail {
    var mediaValue: AlbumDetail { AlbumDetail(album: album.mediaValue, songs: songs.map(\.mediaValue)) }
}

extension SubsonicArtistDetail {
    var mediaValue: ArtistDetail { ArtistDetail(artist: artist.mediaValue, albums: albums.map(\.mediaValue)) }
}

extension SubsonicPlaylistDetail {
    var mediaValue: PlaylistDetail { PlaylistDetail(playlist: playlist.mediaValue, songs: songs.map(\.mediaValue)) }
}

extension SubsonicSearchResult {
    var mediaValue: SearchResults {
        SearchResults(artists: artists.map(\.mediaValue), albums: albums.map(\.mediaValue), songs: songs.map(\.mediaValue))
    }
}

extension SubsonicGetUserSuccess {
    var mediaValue: SubsonicUser {
        SubsonicUser(
            username: username, email: email, scrobblingEnabled: scrobblingEnabled,
            adminRole: adminRole, settingsRole: settingsRole, downloadRole: downloadRole,
            uploadRole: uploadRole, playlistRole: playlistRole, coverArtRole: coverArtRole,
            commentRole: commentRole, podcastRole: podcastRole, streamRole: streamRole,
            jukeboxRole: jukeboxRole, shareRole: shareRole
        )
    }
}

extension SubsonicServerInfo {
    var mediaValue: ServerInfo {
        ServerInfo(
            type: serverType, serverVersion: serverVersion,
            protocolVersion: protocolVersion, isOpenSubsonic: openSubsonic
        )
    }
}

extension SubsonicGetScanStatusSuccess {
    var mediaValue: ScanStatus {
        ScanStatus(
            scanning: scanning, count: count.map(Int.init), folderCount: folderCount.map(Int.init),
            lastScan: StoredMediaValue.date(lastScan)
        )
    }
}

extension SubsonicGetAlbumInfoSuccess {
    var mediaValue: AlbumInfo {
        AlbumInfo(
            notes: notes, musicBrainzId: musicBrainzId, lastFmUrl: lastFmUrl,
            smallImageUrl: smallImageUrl, mediumImageUrl: mediumImageUrl, largeImageUrl: largeImageUrl
        )
    }
}

extension SubsonicGetArtistInfoSuccess {
    var mediaValue: ArtistInfo {
        ArtistInfo(
            biography: biography, musicBrainzId: musicBrainzId, lastFmUrl: lastFmUrl,
            smallImageUrl: smallImageUrl, mediumImageUrl: mediumImageUrl, largeImageUrl: largeImageUrl,
            similarArtists: similarArtists.map(\.mediaValue)
        )
    }
}

extension SubsonicGetRadiosSuccessItem {
    var mediaValue: RadioStation {
        RadioStation(id: id, name: rpcName, streamUrl: streamUrl, homePageUrl: homePageUrl)
    }
}

extension SubsonicGetGenresSuccessItem {
    var mediaValue: Genre {
        Genre(name: rpcName, songCount: Int(songCount), albumCount: Int(albumCount))
    }
}

extension StarTarget {
    var coreValue: AonsokuCoreGenerated.StarTarget {
        .init(albumIds: albumIds, artistIds: artistIds, songIds: songIds)
    }
}

import Foundation

/// The letters that group a library list ordered by name.
public enum LibraryIndex {
    /// The group of names that no letter from A to Z stands for, such as
    /// numbers. It comes after Z.
    public static let other = "#"

    /// The letter `name` is listed under: that of its first letter or digit,
    /// spelled in the Latin alphabet when it is from another one (Han
    /// characters by their Mandarin reading).
    public static func letter(for name: String) -> String {
        for character in name where character.isLetter || character.isNumber {
            return cache.letter(for: character)
        }
        return other
    }

    /// The place of the group of `name` among the groups.
    static func rank(of name: String) -> Int {
        let letter = letter(for: name)
        guard letter != other, let code = letter.utf8.first else { return Int.max }
        return Int(code)
    }

    private static let cache = LetterCache()

    /// Transliterating is slow next to sorting, and a library starts its
    /// names with few different characters.
    private final class LetterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var letters: [Character: String] = [:]

        func letter(for character: Character) -> String {
            lock.lock()
            defer { lock.unlock() }
            if let letter = letters[character] { return letter }
            let letter = Self.latinLetter(of: character)
            letters[character] = letter
            return letter
        }

        private static func latinLetter(of character: Character) -> String {
            let latin = String(character).applyingTransform(
                StringTransform(rawValue: "Any-Latin; Latin-ASCII"),
                reverse: false
            )
            guard let first = latin?.first(where: { $0.isLetter }), first.isASCII else {
                return LibraryIndex.other
            }
            return first.uppercased()
        }
    }
}

/// Orders whole lists the way the app shows them: names by their letter in
/// `LibraryIndex` first, so that each letter's group is in one piece, and
/// then the way the user's language sorts them.
enum LibraryOrder {
    static func songs(_ songs: [Song], by sort: SongSort, ascending: Bool) -> [Song] {
        let titles = ranks(songs.map(\.title))
        func title(_ song: Song) -> Int { titles[song.title] ?? 0 }
        func place(_ song: Song) -> Int { (song.discNumber ?? 1) * 10_000 + (song.track ?? 0) }

        switch sort {
        case .title:
            let artists = ranks(songs.map(\.artist))
            return sorted(songs, ascending: ascending) { song in
                [title(song), artists[song.artist] ?? 0]
            }
        case .artist:
            let artists = ranks(songs.map(\.artist))
            let albums = AlbumRanks(songs)
            return sorted(songs, ascending: ascending) { song in
                let album = albums[song]
                return [artists[song.artist] ?? 0, album.name, album.id, place(song), title(song)]
            }
        case .album:
            let albums = AlbumRanks(songs)
            return sorted(songs, ascending: ascending) { song in
                let album = albums[song]
                return [album.name, album.id, place(song), title(song)]
            }
        case .genre:
            let genres = ranks(songs.map { $0.genre ?? "" })
            let artists = ranks(songs.map(\.artist))
            return sorted(songs, ascending: ascending) { song in
                [genres[song.genre ?? ""] ?? 0, artists[song.artist] ?? 0, title(song)]
            }
        case .recentlyAdded:
            return sorted(songs, ascending: ascending) { song in
                [song.created.map { Int($0.timeIntervalSince1970 * 1_000) } ?? Int.min, title(song)]
            }
        case .duration:
            return sorted(songs, ascending: ascending) { [$0.duration, title($0)] }
        case .favorite:
            return sorted(songs, ascending: ascending) { [$0.starred == nil ? 1 : 0, title($0)] }
        case .playCount:
            return sorted(songs, ascending: ascending) { [$0.playCount ?? 0, title($0)] }
        }
    }

    /// Albums by name, or by artist and then name.
    static func albums(_ albums: [Album], byArtist: Bool = false, ascending: Bool) -> [Album] {
        let names = ranks(albums.map(\.name))
        let artists = ranks(albums.map(\.artist))
        return sorted(albums, ascending: ascending) { album in
            let name = names[album.name] ?? 0
            let artist = artists[album.artist] ?? 0
            return byArtist ? [artist, name] : [name, artist]
        }
    }

    static func artists(_ artists: [Artist], ascending: Bool = true) -> [Artist] {
        let names = ranks(artists.map(\.name))
        return sorted(artists, ascending: ascending) { [names[$0.name] ?? 0] }
    }

    /// `items` by their keys, compared in turn. A descending list reverses
    /// the first key alone: its artists go from Z to A, and the albums of
    /// each still from A to Z.
    private static func sorted<Item>(
        _ items: [Item],
        ascending: Bool,
        keys: (Item) -> [Int]
    ) -> [Item] {
        let entries = items.map { item in (item: item, keys: keys(item)) }
        let ordered = entries.sorted { lhs, rhs in
            if lhs.keys[0] != rhs.keys[0] {
                return (lhs.keys[0] < rhs.keys[0]) == ascending
            }
            return lhs.keys.lexicographicallyPrecedes(rhs.keys)
        }
        return ordered.map { entry in entry.item }
    }

    /// Where each of `names` comes among them. Comparing the names once and
    /// their ranks afterwards keeps sorting a large library quick.
    private static func ranks(_ names: [String]) -> [String: Int] {
        let keyed = Set(names).map { name in (name: name, letter: LibraryIndex.rank(of: name)) }
        let ordered = keyed.sorted { lhs, rhs in
            if lhs.letter != rhs.letter { return lhs.letter < rhs.letter }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(ordered.count)
        for (rank, entry) in ordered.enumerated() {
            ranks[entry.name] = rank
        }
        return ranks
    }

    /// Where the songs' albums come: by name, and then by ID, which keeps two
    /// albums of one name apart.
    private struct AlbumRanks {
        private let names: [String: Int]
        private let ids: [String: Int]

        init(_ songs: [Song]) {
            names = LibraryOrder.ranks(songs.map(\.album))
            var ids: [String: Int] = [:]
            for (rank, id) in Set(songs.compactMap(\.albumId)).sorted().enumerated() {
                ids[id] = rank
            }
            self.ids = ids
        }

        subscript(song: Song) -> (name: Int, id: Int) {
            (names[song.album] ?? 0, song.albumId.flatMap { ids[$0] } ?? -1)
        }
    }
}

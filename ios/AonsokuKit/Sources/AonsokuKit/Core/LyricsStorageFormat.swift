import AonsokuCoreGenerated
import Foundation

/// The formats the native lyrics cache table and the lyrics-choice preference
/// keep. The core owns parsing and source selection; these only store what
/// its host ports hand over (see `LibraryLyricsHostAdapter`).
extension LyricsStore {
    struct CachedLyricsEnvelope: Codable, Sendable {
        var version = 1
        var source: LyricsSource
        var raw: String?
        var romaji: String?
        var structured: [SubsonicStructuredLyrics]?
        var credit: String?
        var selectionKey: String?
        var coreTexts: [String: CoreTextCacheEntry]?
        private var synced: Bool?

        init(
            source: LyricsSource,
            raw: String? = nil,
            romaji: String? = nil,
            structured: [SubsonicStructuredLyrics]? = nil,
            credit: String? = nil,
            selectionKey: String? = nil,
            synced: Bool? = nil
        ) {
            self.source = source
            self.raw = raw
            self.romaji = romaji
            self.structured = structured
            self.credit = credit
            self.selectionKey = selectionKey
            self.synced = synced
        }

        var isSynced: Bool {
            structured?.first?.synced ?? synced ?? raw.map(LyricsTimestamps.isSynced) ?? false
        }

        enum CodingKeys: String, CodingKey {
            case version
            case source
            case raw
            case romaji
            case structured
            case credit
            case selectionKey
            case synced
            case coreTexts
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
            source = try values.decode(LyricsSource.self, forKey: .source)
            raw = try values.decodeIfPresent(String.self, forKey: .raw)
            romaji = try values.decodeIfPresent(String.self, forKey: .romaji)
            structured = try values.decodeIfPresent(
                [CachedStructuredLyrics].self,
                forKey: .structured
            )?.map(\.value)
            credit = try values.decodeIfPresent(String.self, forKey: .credit)
            selectionKey = try values.decodeIfPresent(String.self, forKey: .selectionKey)
            synced = try values.decodeIfPresent(Bool.self, forKey: .synced)
            coreTexts = try values.decodeIfPresent([String: CoreTextCacheEntry].self, forKey: .coreTexts)
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(version, forKey: .version)
            try values.encode(source, forKey: .source)
            try values.encodeIfPresent(raw, forKey: .raw)
            try values.encodeIfPresent(romaji, forKey: .romaji)
            try values.encodeIfPresent(
                structured?.map(CachedStructuredLyrics.init),
                forKey: .structured
            )
            try values.encodeIfPresent(credit, forKey: .credit)
            try values.encodeIfPresent(selectionKey, forKey: .selectionKey)
            try values.encodeIfPresent(synced, forKey: .synced)
            try values.encodeIfPresent(coreTexts, forKey: .coreTexts)
        }
    }

    struct CoreTextCacheEntry: Codable, Sendable {
        let songKey: String
        let cacheKey: String
        let text: HostLyricsGetCachedTextSuccess
    }

    struct CachedStructuredLyrics: Codable, Sendable {
        struct Line: Codable, Sendable {
            var start: Int?
            var value: String
        }

        var lang: String
        var synced: Bool
        var offset: Int
        var displayArtist: String?
        var displayTitle: String?
        var lines: [Line]

        init(_ value: SubsonicStructuredLyrics) {
            lang = value.lang
            synced = value.synced
            offset = value.offset
            displayArtist = value.displayArtist
            displayTitle = value.displayTitle
            lines = value.lines.map { Line(start: $0.start, value: $0.value) }
        }

        var value: SubsonicStructuredLyrics {
            SubsonicStructuredLyrics(
                lang: lang,
                synced: synced,
                offset: offset,
                displayArtist: displayArtist,
                displayTitle: displayTitle,
                lines: lines.map { .init(start: $0.start, value: $0.value) }
            )
        }

        enum CodingKeys: String, CodingKey {
            case lang
            case synced
            case offset
            case displayArtist
            case displayTitle
            case lines
            case line
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            lang = try values.decodeIfPresent(String.self, forKey: .lang) ?? "xxx"
            synced = try values.decode(Bool.self, forKey: .synced)
            offset = try values.decodeIfPresent(Int.self, forKey: .offset) ?? 0
            displayArtist = try values.decodeIfPresent(String.self, forKey: .displayArtist)
            displayTitle = try values.decodeIfPresent(String.self, forKey: .displayTitle)
            lines =
                try values.decodeIfPresent([Line].self, forKey: .lines)
                ?? values.decodeIfPresent([Line].self, forKey: .line)
                ?? []
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(lang, forKey: .lang)
            try values.encode(synced, forKey: .synced)
            try values.encode(offset, forKey: .offset)
            try values.encodeIfPresent(displayArtist, forKey: .displayArtist)
            try values.encodeIfPresent(displayTitle, forKey: .displayTitle)
            try values.encode(lines, forKey: .lines)
        }
    }

    struct StoredSelection: Codable {
        var key: String?
        var serverId: String?
        var title: String?
        var artist: String?
        var lyrics: String?
        var romaji: String?
        var disabled: Bool
        var offset: Double
        var changedAt: TimeInterval

        init(selection: CustomLyricsSelection, changedAt: TimeInterval) {
            key = selection.key
            serverId = selection.serverId
            title = selection.title
            artist = selection.artist
            lyrics = selection.lyrics
            romaji = selection.romaji
            disabled = selection.disabled
            offset = selection.offset
            self.changedAt = changedAt
        }

        var selection: CustomLyricsSelection {
            CustomLyricsSelection(
                key: key,
                serverId: serverId,
                title: title,
                artist: artist,
                lyrics: lyrics,
                romaji: romaji,
                disabled: disabled,
                offset: offset
            )
        }

        enum CodingKeys: String, CodingKey {
            case key
            case serverId
            case title
            case artist
            case lyrics
            case romaji
            case disabled
            case offset
            case changedAt = "_changedAt"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            key = try values.decodeIfPresent(String.self, forKey: .key)
            serverId = try values.decodeIfPresent(String.self, forKey: .serverId)
            title = try values.decodeIfPresent(String.self, forKey: .title)
            artist = try values.decodeIfPresent(String.self, forKey: .artist)
            lyrics = try values.decodeIfPresent(String.self, forKey: .lyrics)
            romaji = try values.decodeIfPresent(String.self, forKey: .romaji)
            disabled = try values.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
            offset = try values.decodeIfPresent(Double.self, forKey: .offset) ?? 0
            changedAt = try values.decodeIfPresent(TimeInterval.self, forKey: .changedAt) ?? 0
        }
    }
}

/// Whether stored lyrics text carries LRC timestamps. This only sets the
/// `synced` column of the lyrics cache; the core's Lyrics RPCs decide what is
/// displayed.
enum LyricsTimestamps {
    private static let timestamp = try! NSRegularExpression(pattern: #"^\s*\[\d{1,3}:\d{2}"#)

    static func isSynced(_ content: String) -> Bool {
        content.split(whereSeparator: \.isNewline).prefix(20).contains { line in
            let text = String(line)
            return timestamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}

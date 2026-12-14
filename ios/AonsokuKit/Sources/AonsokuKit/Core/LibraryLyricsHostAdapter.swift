import AonsokuCoreGenerated
import Foundation

/// Uses the native library and preference formats for the core's lyrics storage ports.
public struct LibraryLyricsHostAdapter: HostLyricsService {
    private let library: LibraryService
    private let preferences: PreferencesService

    public init(library: LibraryService, preferences: PreferencesService) {
        self.library = library
        self.preferences = preferences
    }

    public func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? {
        do {
            let key = try TextKey(payload.cacheKey)
            guard let record = try library.lyrics(songId: key.songId) else { return nil }
            let cached = Self.envelope(from: record)
            if let entry = cached.coreTexts?[key.source.rawValue] {
                guard entry.songKey == payload.songKey, entry.cacheKey == payload.cacheKey else { return nil }
                return entry.text
            }
            guard cached.source == key.source, cached.selectionKey == nil, let raw = cached.raw else { return nil }
            return .init(romaji: cached.romaji, value: raw)
        } catch {
            throw HostLyricsGetCachedTextError.lyricsError(message: "Could not read cached lyrics text")
        }
    }

    public func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        do {
            let key = try TextKey(payload.cacheKey)
            try Task.checkCancellation()
            try library.updateLyrics(songId: key.songId) { record in
                var cached = record.map(Self.envelope) ?? .init(source: key.source)
                if cached.source == key.source {
                    cached.raw = nil
                    cached.romaji = nil
                    cached.selectionKey = nil
                }
                var texts = cached.coreTexts ?? [:]
                texts[key.source.rawValue] = .init(songKey: payload.songKey, cacheKey: payload.cacheKey, text: payload.text)
                cached.coreTexts = texts
                return try Self.encode(cached)
            }
        } catch {
            throw HostLyricsSaveCachedTextError.lyricsError(message: "Could not save cached lyrics text")
        }
    }

    public func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] {
        do {
            guard let record = try library.lyrics(songId: payload.songId) else { return [] }
            return Self.envelope(from: record).structured?.map { track in
                .init(lang: track.lang, line: track.lines.map { line in
                    let start = line.start.map { start in
                        Int64(max(0, min(Double(start) + Double(track.offset), 9_007_199_254_740_991)))
                    }
                    return .init(start: start, value: line.value)
                }, synced: track.synced)
            } ?? []
        } catch {
            throw HostLyricsGetStructuredError.lyricsError(message: "Could not read structured lyrics")
        }
    }

    public func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {
        do {
            try Task.checkCancellation()
            try library.updateLyrics(songId: payload.songId) { record in
                var cached = record.map(Self.envelope) ?? .init(source: .navidrome)
                cached.structured = payload.tracks.map { track in
                    SubsonicStructuredLyrics(
                        lang: track.lang, synced: track.synced, offset: 0, displayArtist: nil, displayTitle: nil,
                        lines: track.line.map { .init(start: $0.start.flatMap(Int.init(exactly:)), value: $0.value) }
                    )
                }
                return try Self.encode(cached)
            }
        } catch {
            throw HostLyricsSaveStructuredError.lyricsError(message: "Could not save structured lyrics")
        }
    }

    public func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {
        do {
            try library.updateLyrics(songId: payload.songId) { _ in nil }
        } catch {
            throw HostLyricsClearSongDataError.lyricsError(message: "Could not clear cached lyrics")
        }
    }

    public func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? {
        guard let stored = preferences.lyricsSelections[payload.songKey] else { return nil }
        let selection = stored.selection
        return .init(
            customBody: selection.lyrics.map { .init(romaji: selection.romaji, title: selection.title, value: $0) },
            customKey: selection.key,
            disabled: selection.disabled,
            offsetMs: lyricsMilliseconds(selection.offset),
            updatedAtMs: lyricsMilliseconds(stored.changedAt)
        )
    }

    public func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {
        do {
            try Task.checkCancellation()
            try preferences.updateLyricsSelections { selections in
                if let choice = payload.choice {
                    let previous = selections[payload.songKey]?.selection
                    let metadata = previous?.key == choice.customKey ? previous : nil
                    let selection = CustomLyricsSelection(
                        key: choice.customKey, serverId: metadata?.serverId,
                        title: metadata?.title ?? choice.customBody?.title, artist: metadata?.artist,
                        lyrics: choice.customBody?.value, romaji: choice.customBody?.romaji,
                        disabled: choice.disabled, offset: Double(choice.offsetMs) / 1_000
                    )
                    selections[payload.songKey] = .init(
                        selection: selection, changedAt: Double(choice.updatedAtMs) / 1_000
                    )
                } else {
                    selections.removeValue(forKey: payload.songKey)
                }
                selections.pruneLyricsSelections(limit: max(0, min(Int(payload.maxChoices), CustomLyricsSelection.maxRemembered)))
            }
        } catch {
            throw HostLyricsSaveChoiceError.lyricsError(message: "Could not save lyrics choice")
        }
    }

    private static func envelope(from record: LibraryLyrics) -> LyricsStore.CachedLyricsEnvelope {
        let data = Data(record.content.utf8)
        let decoder = JSONDecoder()
        if let cached = try? decoder.decode(LyricsStore.CachedLyricsEnvelope.self, from: data) {
            return cached
        }
        if let structured = try? decoder.decode([LyricsStore.CachedStructuredLyrics].self, from: data) {
            return .init(source: .navidrome, structured: structured.map(\.value))
        }
        return .init(source: .navidrome, raw: record.content, synced: record.synced)
    }

    private static func encode(_ cached: LyricsStore.CachedLyricsEnvelope) throws -> (String, Bool) {
        let synced = cached.isSynced || cached.coreTexts?.values.contains { LyricsTimestamps.isSynced($0.text.value) } == true
        return (String(decoding: try JSONEncoder().encode(cached), as: UTF8.self), synced)
    }

    /// The core keys text by [source, song ID, artist, duration, custom URL].
    private struct TextKey {
        let source: LyricsSource
        let songId: String

        init(_ cacheKey: String) throws {
            let parts = try JSONDecoder().decode([String?].self, from: Data(cacheKey.utf8))
            guard parts.count == 5, let source = parts[0], let songId = parts[1],
                  let nativeSource = LyricsSource(rawValue: source == "subsonic" ? "navidrome" : source)
            else { throw CocoaError(.coderInvalidValue) }
            self.source = nativeSource
            self.songId = songId
        }
    }
}

func lyricsMilliseconds(_ seconds: Double) -> Int64 {
    let limit = 9_007_199_254_740_991.0
    guard seconds.isFinite else { return 0 }
    return Int64(min(max((seconds * 1_000).rounded(), -limit), limit))
}

extension PreferencesService {
    var lyricsSelections: [String: LyricsStore.StoredSelection] {
        getJSON(LyricsStore.selectionsKey, as: [String: LyricsStore.StoredSelection].self) ?? [:]
    }

    func updateLyricsSelections(_ update: (inout [String: LyricsStore.StoredSelection]) -> Void) throws {
        try updateJSON(LyricsStore.selectionsKey, as: [String: LyricsStore.StoredSelection].self) {
            var selections = $0 ?? [:]
            update(&selections)
            return selections.isEmpty ? nil : selections
        }
    }
}

extension Dictionary where Key == String, Value == LyricsStore.StoredSelection {
    mutating func pruneLyricsSelections(limit: Int) {
        let excess = count - limit
        guard excess > 0 else { return }
        let oldest = sorted {
            if $0.value.changedAt == $1.value.changedAt { return $0.key < $1.key }
            return $0.value.changedAt < $1.value.changedAt
        }.prefix(excess)
        for (key, _) in oldest { removeValue(forKey: key) }
    }
}

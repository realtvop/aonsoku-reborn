import AonsokuCoreGenerated
import Foundation
import Perception

/// Lyrics for the playing song (web `src/service/lyrics.ts`): sources in the
/// configured priority, the custom lyrics server, per-song candidate
/// selection, hiding and timing offset.
///
/// Selections are stored under `lyrics.selections.v1`, keyed by the song key
/// (`[path, artist, title, album].joined("\u{1F}")`), at most 50 songs.
@MainActor
@Perceptible
public final class LyricsStore {
    /// The loading state for `songId`.
    public private(set) var state = LyricsLoadState.idle
    /// The song `state` belongs to.
    public private(set) var songId: String?
    /// The current song's selection; `.init()` when it has none.
    public private(set) var selection = CustomLyricsSelection()

    @PerceptionIgnored public let library: LibraryService
    @PerceptionIgnored public let settings: SettingsStore
    @PerceptionIgnored public let preferences: PreferencesService
    /// The signed-in server type, for the LMS artist rule.
    @PerceptionIgnored public var serverType: @MainActor () -> String? = { nil }

    @PerceptionIgnored var coreLyrics: @Sendable () async throws -> LyricsClient = { throw CoreHostFailure(.other) }
    @PerceptionIgnored var subsonicLyricsParameters: () -> SubsonicLyricsParams? = { nil }
    @PerceptionIgnored private var choiceWrites: [UUID: Task<Void, Never>] = [:]
    @PerceptionIgnored private var lastChoiceWrite: Task<Void, Never>?
    @PerceptionIgnored private var lastChoiceWriteID: UUID?
    @PerceptionIgnored private var choiceRevision = UUID()

    @PerceptionIgnored private var currentSong: Song?
    @PerceptionIgnored private var currentSongKey: String?
    @PerceptionIgnored private var inFlight: [String: InFlightLoad] = [:]
    @PerceptionIgnored private var revision = UUID()
    nonisolated static let selectionsKey = "lyrics.selections.v1"

    public init(
        library: LibraryService,
        settings: SettingsStore,
        preferences: PreferencesService
    ) {
        self.library = library
        self.settings = settings
        self.preferences = preferences
    }

    /// Loads lyrics for `song` unless they are already loaded or loading.
    /// nil clears the state.
    public func load(for song: Song?) async {
        await load(for: song, bypassingMemory: false)
    }

    public func reset() {
        for load in inFlight.values { load.task.cancel() }
        inFlight.removeAll()
        for write in choiceWrites.values { write.cancel() }
        choiceWrites.removeAll()
        lastChoiceWrite = nil
        lastChoiceWriteID = nil
        currentSong = nil
        currentSongKey = nil
        songId = nil
        selection = CustomLyricsSelection()
        state = .idle
        revision = UUID()
    }

    /// Loads again, bypassing the in-memory cache.
    public func reload() async {
        guard let currentSong else { return }
        inFlight[currentSong.id]?.task.cancel()
        inFlight.removeValue(forKey: currentSong.id)
        await load(for: currentSong, bypassingMemory: true)
    }

    /// Removes the stored lyrics for a song while keeping its selection and offset.
    public func clearCache(for song: Song) async throws {
        guard !song.isCompanionPreview else { return }
        let key = Self.songKey(song)
        let existing = inFlight.removeValue(forKey: song.id)
        existing?.task.cancel()
        _ = await existing?.task.value
        let client = try await coreLyrics()
        try await LibraryLyricsHostAdapter(library: library, preferences: preferences)
            .clearSongData(.init(songId: song.id, songKey: key))
        if currentSongKey == key, !selection.disabled { state = .idle }
        try await client.clearNegativeCache()
    }

    /// The line to highlight at a playback position, with the offset applied.
    public func lineIndex(at position: TimeInterval) -> Int? {
        state.lyrics?.lineIndex(at: position + selection.offset)
    }

    /// Searches the custom lyrics server. Empty when it is not configured.
    public func searchCandidates(
        title: String,
        artist: String
    ) async throws -> [CustomLyricsCandidate] {
        let lyricsSettings = settings.settings.lyrics
        guard lyricsSettings.customServerEnabled,
            !lyricsSettings.customServerUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [] }
        let client = try await coreLyrics()
        let settings = coreSettings(lyricsSettings, lrcLibEnabled: false, serverType: nil, sources: [])
        let found = try await client.searchCustom(.init(artist: artist, settings: settings, title: title))
        var candidates: [CustomLyricsCandidate] = []
        for candidate in found {
            let suffix = ":\(candidate.artist):\(candidate.title)"
            let index = candidate.id.hasSuffix(suffix) ? Int(candidate.id.dropLast(suffix.count)) : nil
            let serverId = index.map { $0 >= 0 } == true ? nil : candidate.id
            // The core's parser decides whether the text carries timestamps.
            let parsed = try await client.parse(.init(
                rpcData: .init(structured: [], text: .init(romaji: nil, value: candidate.lyrics)),
                durationMs: 0, showTranslation: false
            ))
            var isSynced = false
            if case .synced = parsed { isSynced = true }
            candidates.append(CustomLyricsCandidate(
                id: candidate.id, serverId: serverId, title: candidate.title, artist: candidate.artist,
                isSynced: isSynced, lyrics: candidate.lyrics, romaji: candidate.romaji
            ))
        }
        return candidates
    }

    /// Uses `candidate` for the current song and reloads.
    public func select(_ candidate: CustomLyricsCandidate) async {
        guard let key = currentSongKey else { return }
        selection = CustomLyricsSelection(
            key: candidate.id,
            serverId: candidate.serverId,
            title: candidate.title,
            artist: candidate.artist,
            lyrics: candidate.lyrics,
            romaji: candidate.romaji,
            disabled: selection.disabled,
            offset: selection.offset
        )
        await persistCurrentSelection()?.value
        if currentSongKey == key { await reload() }
    }

    /// Returns the current song to automatic sources, keeping its offset.
    public func resetSelection() async {
        guard let key = currentSongKey else { return }
        selection = CustomLyricsSelection(
            disabled: selection.disabled,
            offset: selection.offset
        )
        await persistCurrentSelection()?.value
        if currentSongKey == key { await reload() }
    }

    /// Hides or shows lyrics for the current song.
    public func setDisabled(_ disabled: Bool) async {
        guard let key = currentSongKey, selection.disabled != disabled else { return }
        selection.disabled = disabled
        let write = persistCurrentSelection()
        if disabled {
            inFlight[songId ?? ""]?.task.cancel()
            state = .disabled
        }
        await write?.value
        if currentSongKey == key, !selection.disabled {
            await reload()
        }
    }

    /// Seconds added to the playback position, clamped to
    /// `CustomLyricsSelection.offsetRange`.
    public func setOffset(_ offset: Double) {
        guard currentSongKey != nil, offset.isFinite else { return }
        let clamped = min(
            max(offset, CustomLyricsSelection.offsetRange.lowerBound),
            CustomLyricsSelection.offsetRange.upperBound
        )
        let rounded =
            (clamped / CustomLyricsSelection.offsetStep).rounded()
            * CustomLyricsSelection.offsetStep
        let normalized = abs(rounded) < 0.000_001 ? 0 : rounded
        guard selection.offset != normalized else { return }
        selection.offset = normalized
        persistCurrentSelection()
    }

    private func load(for song: Song?, bypassingMemory: Bool) async {
        guard let song else {
            for load in inFlight.values { load.task.cancel() }
            inFlight.removeAll()
            currentSong = nil
            currentSongKey = nil
            songId = nil
            selection = CustomLyricsSelection()
            state = .idle
            revision = UUID()
            return
        }

        // A Companion preview has no lyrics and asks no source for any; with
        // no song key, nothing about it is stored.
        if song.isCompanionPreview {
            for load in inFlight.values { load.task.cancel() }
            inFlight.removeAll()
            currentSong = song
            currentSongKey = nil
            songId = song.id
            selection = CustomLyricsSelection()
            state = .unavailable
            revision = UUID()
            return
        }

        let key = Self.songKey(song)
        if songId == song.id, currentSongKey == key, !bypassingMemory {
            switch state {
            case .loaded, .disabled:
                return
            default:
                break
            }
            if let existing = inFlight[song.id] {
                let result = await existing.task.value
                finish(result, song: song, key: key, token: existing.token)
                return
            }
        }

        if songId != song.id || currentSongKey != key {
            if let previous = songId { inFlight[previous]?.task.cancel() }
        }
        let storedSelection = currentSongKey == key
            ? selection
            : preferences.lyricsSelections[key]?.selection ?? CustomLyricsSelection()
        currentSong = song
        currentSongKey = key
        songId = song.id
        selection = storedSelection
        let loadRevision = UUID()
        revision = loadRevision

        if storedSelection.disabled {
            state = .disabled
            return
        }

        state = .loading
        let token = UUID()
        let lyricsSettings = settings.settings.lyrics
        let privacy = settings.settings.privacy
        let signedInServerType = serverType()
        let params = subsonicLyricsParameters()
        let pendingWrite = lastChoiceWrite
        let task = Task { [weak self] () -> LoadResolution in
            guard let self else { return .unavailable }
            await pendingWrite?.value
            guard !Task.isCancelled else { return .unavailable }
            var selection = preferences.lyricsSelections[key]?.selection ?? .init()
            do {
                let client = try await coreLyrics()
                if bypassingMemory { try await client.clearNegativeCache() }
                let resolved = try await resolveWithCore(
                    client, song: song, selection: selection, lyricsSettings: lyricsSettings,
                    lrcLibEnabled: privacy.lrcLibEnabled, serverType: signedInServerType, subsonic: params
                )
                selection.offset = Double(resolved.offsetMs) / 1_000
                return .core(resolved.lyrics, selection: selection)
            } catch {
                return .unavailable
            }
        }
        inFlight[song.id] = InFlightLoad(token: token, choiceRevision: choiceRevision, task: task)
        let result = await task.value
        guard revision == loadRevision else { return }
        finish(result, song: song, key: key, token: token)
    }

    private func finish(
        _ result: LoadResolution,
        song: Song,
        key: String,
        token: UUID
    ) {
        guard let load = inFlight[song.id], load.token == token else { return }
        inFlight.removeValue(forKey: song.id)
        guard songId == song.id, currentSongKey == key, !selection.disabled else { return }
        switch result {
        case .unavailable:
            state = .unavailable
        case .core(let lyrics, let persistedSelection):
            if load.choiceRevision == choiceRevision {
                selection = persistedSelection
            }
            state = selection.disabled ? .disabled : lyrics.map(LyricsLoadState.loaded) ?? .unavailable
        }
    }

    @discardableResult
    private func persistCurrentSelection() -> Task<Void, Never>? {
        guard let key = currentSongKey, let song = currentSong else { return nil }
        choiceRevision = UUID()
        return enqueueChoiceWrite(coreLyrics, song: song, key: key)
    }

    private func enqueueChoiceWrite(
        _ provider: @escaping @Sendable () async throws -> LyricsClient, song: Song, key: String
    ) -> Task<Void, Never> {
        let id = UUID()
        let previous = lastChoiceWrite
        let selection = selection
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                choiceWrites.removeValue(forKey: id)
                if lastChoiceWriteID == id {
                    lastChoiceWrite = nil
                    lastChoiceWriteID = nil
                }
            }
            do {
                try Task.checkCancellation()
                let client = try await provider()
                try Task.checkCancellation()
                let body = selection.lyrics.map { LyricsDataText(romaji: selection.romaji, title: selection.title, value: $0) }
                try await client.setChoice(.init(
                    choice: selection.isDefault ? nil : .init(
                        customBody: body, customKey: selection.key, disabled: selection.disabled,
                        offsetMs: lyricsMilliseconds(selection.offset)
                    ),
                    song: Self.coreSong(song)
                ))
                try Task.checkCancellation()
                // The RPC stores the choice body. Keep the native display metadata
                // alongside it when the selection still matches that write.
                if let selectedKey = selection.key {
                    try preferences.updateLyricsSelections { entries in
                        guard var stored = entries[key], stored.key == selectedKey,
                              stored.lyrics == selection.lyrics, stored.romaji == selection.romaji
                        else { return }
                        stored.title = selection.title
                        stored.artist = selection.artist
                        stored.serverId = selection.serverId
                        entries[key] = stored
                    }
                }
            } catch {
                if !Task.isCancelled, lastChoiceWriteID == id, currentSongKey == key {
                    self.selection = preferences.lyricsSelections[key]?.selection ?? .init()
                }
            }
        }
        choiceWrites[id] = task
        lastChoiceWriteID = id
        lastChoiceWrite = task
        return task
    }

    private func resolveWithCore(
        _ client: LyricsClient, song: Song, selection: CustomLyricsSelection, lyricsSettings: LyricsSettings,
        lrcLibEnabled: Bool, serverType: String?, subsonic: SubsonicLyricsParams?
    ) async throws -> (lyrics: SongLyrics?, offsetMs: Int64) {
        let query = Self.coreSong(song)
        if selection.disabled { return (nil, lyricsMilliseconds(selection.offset)) }
        if selection.key != nil, let raw = selection.lyrics?.trimmedNonempty {
            let result = try await client.parse(.init(
                rpcData: .init(structured: [], text: .init(romaji: selection.romaji, title: selection.title, value: raw)),
                durationMs: lyricsMilliseconds(query.durationSeconds), showTranslation: lyricsSettings.showTranslation
            ))
            return (Self.renderCore(result, source: .custom), lyricsMilliseconds(selection.offset))
        }

        func load(sources: [LyricsSettingsInputSourcePriorityItem], params: SubsonicLyricsParams?) async throws -> LyricsLoadSuccess {
            try await client.load(.init(
                settings: coreSettings(lyricsSettings, lrcLibEnabled: lrcLibEnabled, serverType: serverType, sources: sources),
                song: query, subsonic: params
            ))
        }

        if selection.key != nil {
            let custom = try await load(sources: [.custom], params: nil)
            return (Self.renderCore(custom.result, source: .custom), custom.offsetMs)
        }

        // The packaged core probes structured Subsonic lyrics before text.
        // Request text sources individually to retain attribution and the native
        // preference for synced text when a higher-priority source returns plain text.
        let structured = try await load(sources: [], params: subsonic)
        if let lyrics = Self.renderCore(structured.result, source: .navidrome) {
            return (lyrics, structured.offsetMs)
        }

        var plain: SongLyrics?
        for source in LyricsSettings.normalizedPriority(lyricsSettings.sourcePriority) {
            try Task.checkCancellation()
            let rpcSource: LyricsSettingsInputSourcePriorityItem
            switch source {
            case .navidrome: rpcSource = .subsonic
            case .lrclib:
                guard lrcLibEnabled else { continue }
                rpcSource = .lrclib
            case .custom:
                guard lyricsSettings.customServerEnabled,
                      lyricsSettings.customServerUrl.trimmedNonempty != nil else { continue }
                rpcSource = .custom
            }
            let loaded = try await load(sources: [rpcSource], params: subsonic)
            guard let lyrics = Self.renderCore(loaded.result, source: source) else { continue }
            if lyrics.isSynced || !lyricsSettings.preferSyncedLyrics {
                return (lyrics, loaded.offsetMs)
            }
            if plain == nil { plain = lyrics }
        }
        return (plain, structured.offsetMs)
    }

    private func coreSettings(
        _ settings: LyricsSettings, lrcLibEnabled: Bool, serverType: String?,
        sources: [LyricsSettingsInputSourcePriorityItem]
    ) -> LyricsSettingsInput {
        LyricsSettingsInput(
            customServerAuth: settings.customServerPassword.trimmedNonempty ?? "",
            customServerUrl: settings.customServerEnabled ? settings.customServerUrl : "",
            lrcLibEnabled: lrcLibEnabled, serverType: serverType,
            showTranslation: settings.showTranslation, sourcePriority: sources
        )
    }

    private static func coreSong(_ song: Song) -> LyricsSongQuery {
        .init(
            album: song.album, artist: song.artist, durationSeconds: Double(song.duration),
            id: song.id, path: song.path ?? "", title: song.title
        )
    }

    private static func renderCore(_ result: LyricsResult, source: LyricsSource) -> SongLyrics? {
        switch result {
        case .synced(_, let lines, let provider):
            guard !lines.isEmpty else { return nil }
            return SongLyrics(lines: lines.enumerated().map { index, line in
                LyricLine(
                    id: index, start: Double(line.startMs) / 1_000, end: Double(line.endMs) / 1_000,
                    text: line.text, translation: line.translation.trimmedNonempty, romanization: line.roman.trimmedNonempty
                )
            }, isSynced: true, source: source, provider: provider)
        case .plain(let lines, let provider, let translations):
            guard !lines.isEmpty else { return nil }
            return SongLyrics(lines: lines.enumerated().map { index, text in
                LyricLine(
                    id: index, text: text,
                    translation: translations.indices.contains(index) ? translations[index].trimmedNonempty : nil
                )
            }, isSynced: false, source: source, provider: provider)
        case .none:
            return nil
        }
    }

    private static func songKey(_ song: Song) -> String {
        [song.path ?? "", song.artist, song.title, song.album].joined(separator: "\u{1F}")
    }
}

extension LyricsStore {
    fileprivate struct InFlightLoad {
        var token: UUID
        var choiceRevision: UUID
        var task: Task<LoadResolution, Never>
    }

    fileprivate enum LoadResolution: Sendable {
        case unavailable
        case core(SongLyrics?, selection: CustomLyricsSelection)
    }
}

extension String {
    fileprivate var trimmedNonempty: String? {
        let value = replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

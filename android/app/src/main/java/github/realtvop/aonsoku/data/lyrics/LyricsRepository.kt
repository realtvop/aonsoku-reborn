package github.realtvop.aonsoku.data.lyrics

import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.plugins.bridge.ServerCredentials
import github.realtvop.aonsoku.plugins.bridge.SubsonicAuthBuilder
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.LyricsClient
import github.realtvop.aonsoku.sdk.generated.LyricsData as CoreLyricsData
import github.realtvop.aonsoku.sdk.generated.LyricsDataText
import github.realtvop.aonsoku.sdk.generated.LyricsLoadPayload
import github.realtvop.aonsoku.sdk.generated.LyricsLoadSuccess
import github.realtvop.aonsoku.sdk.generated.LyricsParsePayload
import github.realtvop.aonsoku.sdk.generated.LyricsResult
import github.realtvop.aonsoku.sdk.generated.LyricsSearchCustomPayload
import github.realtvop.aonsoku.sdk.generated.LyricsSetChoicePayload
import github.realtvop.aonsoku.sdk.generated.LyricsSetChoicePayloadChoice
import github.realtvop.aonsoku.sdk.generated.LyricsSettingsInput
import github.realtvop.aonsoku.sdk.generated.LyricsSettingsInputSourcePriorityItem as CoreSource
import github.realtvop.aonsoku.sdk.generated.LyricsSongQuery
import github.realtvop.aonsoku.sdk.generated.SubsonicLyricsParams
import github.realtvop.aonsoku.settings.AppSettings
import github.realtvop.aonsoku.settings.LyricsSource
import github.realtvop.aonsoku.settings.SettingsRepository
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/** Resolves lyrics in the shared core and keeps Android's native choice and cache formats. */
class LyricsRepository(
    private val admittedClient: () -> LyricsClient?,
    private val owner: () -> Long?,
    private val songs: LibraryRepository,
    private val settings: SettingsRepository,
    private val network: NetworkMonitor,
    private val host: CoreLyricsHostAdapter,
    private val credentials: () -> ServerCredentials?,
    private val lrcLibUrl: String,
) {
    private val operations = Mutex()
    private val active = mutableSetOf<Job>()
    private val _revision = MutableStateFlow(0)

    /** Changes when lyrics that were loaded before may be different now. */
    val revision: StateFlow<Int> = _revision.asStateFlow()

    private fun client(): LyricsClient = admittedClient() ?: throw ApiException.NotSignedIn()

    // Cancel the operation's child scope without canceling the UI or offline worker that called it.
    private suspend fun <T> withAccount(operation: suspend () -> T): T = coroutineScope {
        val job = coroutineContext.job
        val revision = synchronized(active) {
            val revision = owner() ?: throw ApiException.NotSignedIn()
            active.add(job)
            revision
        }
        try {
            operations.withLock {
                if (owner() != revision) throw ApiException.NotSignedIn()
                operation()
            }
        } finally {
            synchronized(active) { active.remove(job) }
        }
    }

    internal suspend fun stopAccount() {
        val jobs = synchronized(active) { active.toList() }
        jobs.forEach { it.cancel() }
        jobs.joinAll()
        host.drain()
    }

    /** Queue entries may lack the file path used in the song's choice key. */
    suspend fun identify(song: Song): LyricsSong {
        // A Companion preview is no library song: nothing to look up.
        val full = if (song.path != null || song.isCompanionPreview) song else runSuspendCatching { songs.localSong(song.id) }.getOrNull() ?: song
        return LyricsSong(
            id = song.id,
            artist = full.artist ?: song.artist.orEmpty(),
            title = full.title.ifEmpty { song.title },
            album = (full.album ?: song.album).orEmpty(),
            durationSeconds = (full.duration.takeIf { it > 0 } ?: song.duration).toDouble(),
            path = full.path.orEmpty(),
        )
    }

    /** The resolved structured tracks or source text; empty when lyrics are turned off. */
    suspend fun load(song: LyricsSong): LyricsData = loadFromCore(song)?.rpcData.toNative()

    internal suspend fun loadForDisplay(song: LyricsSong): Lyrics? = when (val result = loadFromCore(song)?.result) {
        is LyricsResult.Synced -> Lyrics.Synced(
            result.lines.map { LyricLine(it.startMs, it.endMs, it.text, it.translation, it.roman) },
            result.hasRoman,
        )
        is LyricsResult.Plain -> Lyrics.Plain(result.lines, result.translations)
        else -> null
    }

    private suspend fun loadFromCore(song: LyricsSong): LyricsLoadSuccess? {
        // Companion previews stay on the device: no lyrics source is asked, so they show no lyrics.
        if (CompanionPreviewIds.isPreviewId(song.id)) return null
        return runSuspendCatching { withAccount { loadWithCore(song) } }.getOrNull()
    }

    /** The structured lyrics the library keeps for offline playback. */
    suspend fun structured(songId: String): List<StructuredLyrics> = runSuspendCatching {
        withAccount {
            val current = settings.current
            client().load(payload(LyricsSong(songId, "", ""), current, emptyList())).rpcData.toNative().structured
        }
    }.getOrDefault(emptyList())

    private suspend fun loadWithCore(song: LyricsSong): LyricsLoadSuccess? {
        val current = settings.current
        val client = client()
        val order = (current.lyrics.sourcePriority + LyricsSource.entries).distinct().filter {
            it != LyricsSource.Custom || (current.lyrics.customServerEnabled && current.lyrics.customServerUrl.isNotBlank())
        }
        val sources = order.map {
            when (it) {
                LyricsSource.Navidrome -> CoreSource.Subsonic
                LyricsSource.LrcLib -> CoreSource.Lrclib
                LyricsSource.Custom -> CoreSource.Custom
            }
        }
        val request = payload(song, current, sources)
        val loaded = if (current.lyrics.preferSynced) loadPreferSynced(client, request) else client.load(request)
        if (loaded != null && loaded.result != LyricsResult.None) return loaded
        val choice = current.lyrics.selected[song.key]
        // Older cache entries mixed sources in one file. Reuse them offline when
        // LRCLIB is allowed, since its answers cannot be distinguished there.
        if (request.cacheOnly != true || !current.lrcLibEnabled || choice?.disabled == true) return loaded
        val variant = listOf(
            song.durationParam.orEmpty(),
            song.path,
            if (current.lyrics.preferSynced) "synced" else "plain",
            order.joinToString(",") { it.name },
            if (current.lyrics.customServerEnabled) current.lyrics.customServerUrl.trim() else "off",
            choice?.key?.takeIf { it.isNotEmpty() } ?: "auto",
        ).joinToString(":")
        val legacy = host.legacyCachedText(song, variant) ?: return loaded
        val data = CoreLyricsData(emptyList(), LyricsDataText(romaji = legacy.romaji, value = legacy.value))
        val result = client.parse(LyricsParsePayload(data, song.durationMs, request.settings.showTranslation))
        return LyricsLoadSuccess(data, loaded?.offsetMs ?: 0, result)
    }

    private suspend fun loadPreferSynced(client: LyricsClient, request: LyricsLoadPayload): LyricsLoadSuccess? {
        var plain: LyricsLoadSuccess? = null
        for (source in request.settings.sourcePriority) {
            val loaded = client.load(request.copy(settings = request.settings.copy(sourcePriority = listOf(source))))
            if (loaded.rpcData?.structured?.isNotEmpty() == true || loaded.result is LyricsResult.Synced) return loaded
            if (plain == null && loaded.result is LyricsResult.Plain) plain = loaded
        }
        return plain
    }

    suspend fun candidates(title: String, artist: String): List<LyricsCandidate> = runSuspendCatching {
        withAccount {
            val input = coreSettings(settings.current, emptyList(), null)
            if (input.customServerUrl.isEmpty()) return@withAccount emptyList()
            client().searchCustom(LyricsSearchCustomPayload(artist, input, title)).map { candidate ->
                LyricsCandidate(candidate.id, candidate.title, candidate.artist, candidate.lyrics, candidate.romaji)
            }
        }
    }.getOrDefault(emptyList())

    suspend fun choose(
        song: LyricsSong,
        candidate: LyricsCandidate,
        index: Int,
        title: String = "",
        artist: String = "",
    ) = withAccount {
        val lyrics = candidate.lyrics?.trim().orEmpty()
        if (lyrics.isEmpty()) return@withAccount
        val offset = settings.current.lyrics.selected[song.key]?.offset ?: 0.0
        val body = LyricsDataText(candidate.romaji?.trim()?.takeIf { it.isNotEmpty() }, candidate.title, lyrics)
        val key = candidate.key(index)
        client().setChoice(LyricsSetChoicePayload(
            LyricsSetChoicePayloadChoice(body, key, false, (offset * 1_000).roundToLong()),
            song.toCoreQuery(),
        ))
        // The RPC stores the body and choice. These labels are Android display metadata.
        settings.update { current ->
            val entries = current.lyrics.selected
            val saved = entries.getValue(song.key)
            val named = saved.copy(
                title = candidate.title?.takeIf { it.isNotEmpty() } ?: title.ifEmpty { song.title },
                artist = candidate.artist?.takeIf { it.isNotEmpty() } ?: artist.ifEmpty { song.artist },
                album = null,
            )
            current.copy(lyrics = current.lyrics.copy(selected = entries + (song.key to named)))
        }
        _revision.update { it + 1 }
    }

    suspend fun setDisabled(song: LyricsSong, disabled: Boolean) = withAccount {
        val choice = if (disabled) LyricsSetChoicePayloadChoice(null, null, true, 0) else null
        client().setChoice(LyricsSetChoicePayload(choice, song.toCoreQuery()))
        _revision.update { it + 1 }
    }

    /** Shifts the lyrics by [seconds]; positive shows them later. */
    suspend fun setOffset(song: LyricsSong, seconds: Double) = withAccount {
        if (!seconds.isFinite()) return@withAccount
        val offsetMs = (seconds.coerceIn(OFFSET_MIN, OFFSET_MAX) * 10).roundToInt() * 100L
        val existing = host.getChoice(HostLyricsGetChoicePayload(song.key))
        val choice = if (offsetMs == 0L && existing?.customKey == null && existing?.disabled != true) null
        else LyricsSetChoicePayloadChoice(
            existing?.customBody?.let { LyricsDataText(it.romaji, it.title, it.value) },
            existing?.customKey,
            existing?.disabled == true,
            offsetMs,
        )
        client().setChoice(LyricsSetChoicePayload(choice, song.toCoreQuery()))
    }

    /** Forgets cached text and misses while keeping the library's structured lyrics. */
    suspend fun clearCache() = withAccount {
        host.clearCache()
        client().clearNegativeCache()
    }

    internal suspend fun clearAccount() = operations.withLock {
        host.clearAccount()
        admittedClient()?.clearNegativeCache()
        _revision.update { it + 1 }
    }

    private fun payload(song: LyricsSong, current: AppSettings, sources: List<CoreSource>): LyricsLoadPayload {
        val session = credentials() ?: throw ApiException.NotSignedIn()
        val subsonic = SubsonicLyricsParams(session.serverUrl, SubsonicAuthBuilder.buildQueryParams(
            session.username, session.password, session.authType, session.protocolVersion,
        ))
        return LyricsLoadPayload(
            cacheOnly = !network.online,
            includeData = true,
            lrcLibUrl = lrcLibUrl,
            settings = coreSettings(current, sources, session.serverType),
            song = song.toCoreQuery(),
            subsonic = subsonic,
        )
    }

    private fun coreSettings(current: AppSettings, sources: List<CoreSource>, serverType: String?) =
        LyricsSettingsInput(
            customServerAuth = current.lyrics.customServerPassword,
            customServerUrl = current.lyrics.customServerUrl.trim().takeIf { current.lyrics.customServerEnabled }.orEmpty(),
            lrcLibEnabled = current.lrcLibEnabled,
            serverType = serverType,
            showTranslation = current.lyrics.showTranslation,
            sourcePriority = sources,
        )

    private fun LyricsSong.toCoreQuery() = LyricsSongQuery(album, artist, durationSeconds, id, path, title)

    private fun CoreLyricsData?.toNative() = LyricsData(
        structured = this?.structured.orEmpty().map { track ->
            StructuredLyrics(track.lang, track.synced, track.line.map { StructuredLine(it.start, it.value) })
        },
        text = this?.text?.let { LyricsText(it.value, it.romaji, it.title) },
    )

    companion object {
        /** The public LRCLIB lookup the core queries through its host. */
        const val LRCLIB_URL = "https://lrclib.net/api/get"
        const val MAX_CHOICES = 50
        const val OFFSET_MIN = -2.0
        const val OFFSET_MAX = 2.0
        const val OFFSET_STEP = 0.1
    }
}

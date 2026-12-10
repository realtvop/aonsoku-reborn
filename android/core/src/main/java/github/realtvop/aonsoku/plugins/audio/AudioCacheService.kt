package github.realtvop.aonsoku.plugins.audio

import android.content.Context
import github.realtvop.aonsoku.plugins.data.db.AonsokuDatabase
import github.realtvop.aonsoku.plugins.data.db.dao.CacheMetaDao
import github.realtvop.aonsoku.plugins.data.db.entity.CacheMetaEntity
import github.realtvop.aonsoku.plugins.debug.NativeLogger
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.io.File

/** Why an audio file is kept on the device, which decides when it may go. */
enum class AudioCacheSource(val id: String) {
    /** The user asked for it. Only the user removes it. */
    Explicit("explicit"),

    /** A smart-download rule matched it. Removed once no rule matches any more. */
    Smart("smart"),

    /** Kept while listening. The least recently played go when the pool is over its quota. */
    Lru("lru"),
    ;

    companion object {
        /** Rows written before sources existed count as the user's own downloads. */
        fun of(id: String?): AudioCacheSource = entries.firstOrNull { it.id == id } ?: Explicit
    }
}

/** An audio file kept on the device. */
data class CachedAudio(
    val songId: String,
    val source: AudioCacheSource,
    /** The smart-download rules that keep the file. */
    val triggers: List<String> = emptyList(),
    val sizeBytes: Long,
    val cachedAt: Long,
    val lastAccessedAt: Long,
    /** The library no longer lists the song; the file still plays. */
    val removedFromServer: Boolean = false,
)

/** A download that waits for its turn or runs, as the core's Offline domain reports it. */
data class AudioDownload(
    val songId: String,
    val source: AudioCacheSource,
    val loaded: Long = 0,
    /** 0 while the size is not known. */
    val total: Long = 0,
    val started: Boolean = false,
) {
    /** How far the download is, when that can be told. */
    val fraction: Float?
        get() = if (started && total > 0) (loaded.toFloat() / total).coerceIn(0f, 1f) else null
}

/**
 * What the Android app downloaded before the core's Offline domain took over:
 * the audio files in the legacy cache directories and the index that says why
 * each one is kept (rows of type `audio` in the `cacheMeta` table). Nothing
 * downloads into it any more. It stays so that those files remain playable
 * (see `HostAudioPlayerAdapter`), can be listed and removed by the user, and
 * are erased with the account.
 *
 * Downloads the user had asked for that did not finish are written in
 * `pending-downloads.json`; [initializeLegacy] hands them over to be queued
 * again by the core and [finishLegacyPending] forgets them.
 */
class AudioCacheService internal constructor(
    private val index: CacheMetaDao,
    /** Where cached audio is looked for. */
    private val directories: () -> List<File>,
    /** Where an interrupted download left its unfinished file. */
    private val tempDirectory: () -> File,
    /** Remembers the user's downloads that had not succeeded yet. */
    private val pendingFile: () -> File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val now: () -> Long = System::currentTimeMillis,
    private val ownership: android.content.SharedPreferences? = null,
) {
    private val mutex = Mutex()
    private var loaded = false
    private var lruQuota = 0L
    @Volatile private var admittedOwner: String? = null

    fun closeLegacyAdmission() {
        admittedOwner = null
    }

    suspend fun admitLegacyOwner(owner: String, previousOwner: String? = null) {
        withContext(io) {
            val prefs = checkNotNull(ownership)
            val stored = prefs.getString(OWNER_KEY, null)
            if (stored != owner && (stored == null || stored != previousOwner)) {
                clearAll()
            }
            mutex.withLock {
                if (stored != owner) loaded = false
                check(prefs.edit().putString(OWNER_KEY, owner).commit())
                admittedOwner = owner
            }
        }
    }

    internal fun legacyPlaybackFile(songId: String): File? {
        val owner = admittedOwner ?: return null
        val candidate = file(songId) ?: return null
        return candidate.takeIf {
            admittedOwner == owner && it.isFile &&
                runCatching { it.canonicalFile == File(it.parentFile?.canonicalFile, it.name) }.getOrDefault(false)
        }
    }

    private val _cached = MutableStateFlow<Map<String, CachedAudio>>(emptyMap())

    /** The cached audio by song id. Empty until [initializeLegacy] has run. */
    val cached: StateFlow<Map<String, CachedAudio>> = _cached.asStateFlow()

    /**
     * Loads the index and brings it in line with the files: a row without a
     * file goes, and a file without a row (left by an earlier version of the
     * app, which kept its index elsewhere) is adopted as a download of the
     * user, the one kind that is never removed behind their back. Returns the
     * downloads of the user that were still owed.
     */
    suspend fun initializeLegacy(): List<String> = withContext(io) {
        mutex.withLock {
            if (ownership != null && admittedOwner == null) return@withLock emptyList()
            if (!loaded) {
                load()
                loaded = true
            }
            loadPending().filterNot { it in _cached.value }
        }
    }

    /** Forgets the owed downloads once the core has queued them. */
    suspend fun finishLegacyPending() = locked { pendingFile().delete() }

    /** Deletes the cached audio of [songIds]. */
    suspend fun remove(songIds: Collection<String>) = locked {
        evict(songIds.filter { it in _cached.value || file(it) != null })
    }

    /**
     * Empties one pool: the audio kept for [source]. With the user's
     * downloads go the notes of which albums and playlists were downloaded.
     */
    suspend fun clear(source: AudioCacheSource) = locked {
        evict(_cached.value.values.filter { it.source == source }.map { it.songId })
        if (source == AudioCacheSource.Explicit) {
            COLLECTION_TYPES.forEach { index.deleteByType(it) }
        }
    }

    /** Deletes every cached audio file, indexed or not. */
    suspend fun clearAll() = withContext(io) {
        mutex.withLock {
            closeLegacyAdmission()
            ownership?.let { check(it.edit().remove(OWNER_KEY).commit()) }
            pendingFile().delete()
            clearFilesAndIndex()
        }
    }

    private suspend fun clearFilesAndIndex() {
        for (directory in directories()) {
            val parent = checkNotNull(directory.parentFile)
            val entries = checkNotNull(parent.list()) { "Could not inspect the legacy audio root" }
            if (directory.name !in entries) continue
            val quarantine = File(parent, "${directory.name}.quarantine-${java.util.UUID.randomUUID()}")
            if (directory.renameTo(quarantine)) {
                // A failed unlink is safe outside both playback roots.
                unlinkCacheDirectory(quarantine)
            } else {
                check(unlinkCacheDirectory(directory) && !directory.exists()) { "Could not fence legacy audio" }
            }
        }
        index.deleteByType(TYPE_AUDIO)
        COLLECTION_TYPES.forEach { index.deleteByType(it) }
        _cached.value = emptyMap()
        loaded = false
    }

    private fun unlinkCacheDirectory(directory: File): Boolean {
        // Legacy roots are flat. Unlink entries without following directory links.
        if (directory.canonicalFile == File(directory.parentFile?.canonicalFile, directory.name)) {
            directory.listFiles()?.forEach { it.delete() }
        }
        return directory.delete()
    }

    /**
     * Sets how many bytes the audio kept while listening may take (0 for no
     * limit) and removes the least recently played until it fits.
     */
    suspend fun setLruQuota(bytes: Long) = locked {
        lruQuota = bytes.coerceAtLeast(0)
        enforceQuota()
    }

    /**
     * Marks the cached songs in [missing] as gone from the library and
     * clears the mark of all others. The files stay playable either way.
     */
    suspend fun setRemovedFromServer(missing: Set<String>) = locked {
        val changed = _cached.value.values
            .filter { it.removedFromServer != (it.songId in missing) }
            .map { it.copy(removedFromServer = it.songId in missing) }
        if (changed.isEmpty()) return@locked
        index.bulkUpsert(changed.map(::row))
        _cached.update { all -> all + changed.associateBy { it.songId } }
    }

    /** Notes that the album or playlist [id] was downloaded as a whole. */
    suspend fun recordCollection(type: String, id: String) = locked {
        require(type in COLLECTION_TYPES) { "Unknown collection type $type" }
        val time = now()
        index.upsert(
            CacheMetaEntity(
                key = "$type:$id",
                id = id,
                type = type,
                source = AudioCacheSource.Explicit.id,
                sizeBytes = 0,
                cachedAt = time,
                lastAccessedAt = time,
            ),
        )
    }

    /** Drops the note that the album or playlist [id] was downloaded; its songs stay. */
    suspend fun forgetCollection(type: String, id: String) = locked {
        require(type in COLLECTION_TYPES) { "Unknown collection type $type" }
        index.delete("$type:$id")
    }

    /** Whether the album or playlist [id] was downloaded as a whole. */
    suspend fun hasCollection(type: String, id: String): Boolean = locked {
        require(type in COLLECTION_TYPES) { "Unknown collection type $type" }
        index.getByKey("$type:$id") != null
    }

    /** The cached file of [songId], if there is one. */
    fun file(songId: String): File? =
        if (ownership == null || admittedOwner != null) AudioCacheUtils.findFile(directories(), songId) else null

    private fun loadPending(): List<String> = try {
        val file = pendingFile()
        if (!file.exists()) {
            emptyList()
        } else {
            val array = JSONArray(file.readText(Charsets.UTF_8))
            (0 until array.length()).mapNotNull { array.optString(it).takeIf(String::isNotEmpty) }
        }
    } catch (error: Exception) {
        NativeLogger.warn("Cannot read the pending downloads: ${error.message}", "audio-cache")
        emptyList()
    }

    // endregion

    // region Index

    /** Deletes the files and rows of [songIds]; call with the lock held. */
    private suspend fun evict(songIds: List<String>) {
        if (songIds.isEmpty()) return
        val folders = directories()
        for (songId in songIds) AudioCacheUtils.deleteFiles(folders, songId)
        songIds.map(::key).chunked(SQL_VARIABLE_CHUNK).forEach { index.deleteKeys(it) }
        val removed = songIds.toSet()
        _cached.update { it - removed }
    }


    private suspend fun enforceQuota() {
        evict(lruEvictionPlan(_cached.value.values, lruQuota))
    }

    private suspend fun load() {
        val folders = directories()
        val files = LinkedHashMap<String, File>()
        for (directory in folders) {
            directory.listFiles()?.forEach { file ->
                if (!file.isFile || file.extension !in AudioCacheUtils.AUDIO_EXTENSIONS) return@forEach
                val songId = AudioCacheUtils.songId(file.nameWithoutExtension) ?: return@forEach
                files.putIfAbsent(songId, file)
            }
        }
        val rows = index.getByTypeOldestFirst(TYPE_AUDIO)
        val lost = rows.filter { it.id !in files }
        lost.map { it.key }.chunked(SQL_VARIABLE_CHUNK).forEach { index.deleteKeys(it) }

        val entries = LinkedHashMap<String, CachedAudio>()
        for (row in rows) {
            if (row.id in files) entries[row.id] = entry(row)
        }
        val adopted = files.filterKeys { it !in entries }.map { (songId, file) ->
            val written = file.lastModified().takeIf { it > 0 } ?: now()
            CachedAudio(
                songId = songId,
                source = AudioCacheSource.Explicit,
                sizeBytes = file.length(),
                cachedAt = written,
                lastAccessedAt = written,
            )
        }
        if (adopted.isNotEmpty()) {
            NativeLogger.info("Adopted ${adopted.size} audio files that had no index entry", "audio-cache")
            adopted.map(::row).chunked(SQL_VARIABLE_CHUNK).forEach { index.bulkUpsert(it) }
            adopted.forEach { entries[it.songId] = it }
        }
        _cached.value = entries

        // What an interrupted download left behind.
        tempDirectory().listFiles()?.forEach { file ->
            val name = file.name
            if (name.startsWith(TEMP_PREFIX) && name.endsWith(TEMP_SUFFIX)) {
                file.delete()
            }
        }
    }

    private fun entry(row: CacheMetaEntity) = CachedAudio(
        songId = row.id,
        source = AudioCacheSource.of(row.source),
        triggers = row.triggersJson?.let(::parseTriggers).orEmpty(),
        sizeBytes = row.sizeBytes,
        cachedAt = row.cachedAt,
        lastAccessedAt = row.lastAccessedAt,
        removedFromServer = row.removedFromServer == true,
    )

    private fun row(entry: CachedAudio) = CacheMetaEntity(
        key = key(entry.songId),
        id = entry.songId,
        type = TYPE_AUDIO,
        source = entry.source.id,
        triggersJson = entry.triggers.takeIf { it.isNotEmpty() }?.let { JSONArray(it).toString() },
        sizeBytes = entry.sizeBytes,
        cachedAt = entry.cachedAt,
        lastAccessedAt = entry.lastAccessedAt,
        removedFromServer = entry.removedFromServer.takeIf { it },
    )

    private fun parseTriggers(json: String): List<String> = try {
        val array = JSONArray(json)
        (0 until array.length()).mapNotNull { array.optString(it).takeIf(String::isNotEmpty) }
    } catch (_: Exception) {
        emptyList()
    }

    // endregion

    /** Runs [block] alone, off the caller's thread, on a loaded index. */
    private suspend fun <T> locked(block: suspend () -> T): T = withContext(io) {
        mutex.withLock {
            if (!loaded) {
                load()
                loaded = true
            }
            block()
        }
    }

    companion object {
        private const val OWNER_KEY = "owner"
        const val TYPE_AUDIO = "audio"
        const val TYPE_ALBUM = "album"
        const val TYPE_PLAYLIST = "playlist"
        private val COLLECTION_TYPES = listOf(TYPE_ALBUM, TYPE_PLAYLIST)

        /** The unfinished files the legacy downloader wrote to the cache directory. */
        private const val TEMP_PREFIX = "download_"
        private const val TEMP_SUFFIX = ".tmp"

        /** SQLite binds at most 999 variables per statement on older devices. */
        private const val SQL_VARIABLE_CHUNK = 500
        private const val PENDING_FILE_NAME = "pending-downloads.json"

        fun key(songId: String): String = "audio:$songId"

        /**
         * The songs to remove so that the audio kept while listening fits in
         * [quota] bytes: the least recently played first. A quota of 0 means
         * no limit, and downloads of the user or of a rule never count.
         */
        fun lruEvictionPlan(entries: Collection<CachedAudio>, quota: Long): List<String> {
            if (quota <= 0) return emptyList()
            val pool = entries.filter { it.source == AudioCacheSource.Lru }.sortedBy { it.lastAccessedAt }
            var size = pool.sumOf { it.sizeBytes }
            val plan = ArrayList<String>()
            for (entry in pool) {
                if (size <= quota) break
                plan += entry.songId
                size -= entry.sizeBytes
            }
            return plan
        }

        @Volatile
        private var instance: AudioCacheService? = null

        fun getInstance(context: Context): AudioCacheService = instance ?: synchronized(this) {
            instance ?: create(context.applicationContext).also { instance = it }
        }

        private fun create(context: Context): AudioCacheService = AudioCacheService(
            index = AonsokuDatabase.getInstance(context).cacheMetaDao(),
            directories = {
                listOf(
                    AudioCacheUtils.getCacheDirectory(context, createIfNeeded = true),
                    AudioCacheUtils.getSecondaryCacheDirectory(context),
                )
            },
            tempDirectory = { context.cacheDir },
            pendingFile = {
                File(AudioCacheUtils.getCacheDirectory(context, createIfNeeded = true), PENDING_FILE_NAME)
            },
            ownership = context.getSharedPreferences("legacy_audio_owner", Context.MODE_PRIVATE),
        )
    }
}

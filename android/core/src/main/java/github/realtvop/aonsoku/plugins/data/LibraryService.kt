package github.realtvop.aonsoku.plugins.data

import android.content.Context
import android.util.Base64
import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.data.db.AonsokuDatabase
import github.realtvop.aonsoku.plugins.data.db.entity.CacheMetaEntity
import github.realtvop.aonsoku.plugins.data.db.entity.LyricsEntity
import github.realtvop.aonsoku.plugins.data.image.ImageCacheManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

data class LibrarySyncState(
    val phase: String,
    val tier: String?,
    val isSyncing: Boolean,
    val progress: Int,
    val processedItems: Int,
    val totalItems: Int,
)

data class LibraryInitialization(val needsMigration: Boolean)

data class CachedImageFile(
    val id: String,
    val file: File,
    val contentType: String? = null,
    val sizeBytes: Long = file.length(),
    val coverSize: String? = null,
)

/** How many cover and avatar images are cached, and what they weigh. */
data class CoverCacheStats(val count: Int, val sizeBytes: Long)

/**
 * Application-scoped owner of Android's local library and image cache.
 *
 * The service deliberately holds no Activity reference, so every native
 * screen and the playback service share one database. There is no close
 * operation: the process/application owns the service for its
 * lifetime.
 */
class LibraryService private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val database = AonsokuDatabase.getInstance(appContext)
    private val authenticationService = AuthenticationService.getInstance(appContext)
    private val imageCache = ImageCacheManager(
        appContext.cacheDir,
        database.cacheMetaDao(),
    )
    suspend fun initialize(): LibraryInitialization {
        val hasFullSync = withContext(Dispatchers.IO) {
            database.syncStateDao().get("full-sync") != null
        }
        return LibraryInitialization(needsMigration = !hasFullSync)
    }

    /** Account-scoped rows may remain even when a library never synced any songs. */
    suspend fun hasLegacyAccountData(): Boolean = withContext(Dispatchers.IO) {
        database.openHelper.readableDatabase.query(
            "SELECT EXISTS(SELECT 1 FROM song UNION ALL SELECT 1 FROM album UNION ALL " +
                "SELECT 1 FROM artist UNION ALL SELECT 1 FROM playlist UNION ALL " +
                "SELECT 1 FROM playlistDetail UNION ALL SELECT 1 FROM lyrics UNION ALL SELECT 1 FROM cacheMeta)",
        ).use { it.moveToFirst() && it.getInt(0) != 0 }
    }

    /** Drops the synced library (not the audio or cover files) and its sync markers. */
    suspend fun clearLibraryData() = withContext(Dispatchers.IO) {
        database.songDao().deleteAll()
        database.albumDao().deleteAll()
        database.artistDao().deleteAll()
        database.playlistDao().deleteAll()
        database.playlistDao().deleteAllDetails()
        database.genreDao().deleteAll()
        database.lyricsDao().deleteAll()
        database.syncStateDao().deleteAll()
    }

    suspend fun getLyrics(songId: String): LyricsEntity? = withContext(Dispatchers.IO) {
        database.lyricsDao().getBySongId(songId)?.also {
            database.lyricsDao().updateAccessTime(songId, System.currentTimeMillis())
        }
    }

    suspend fun storeLyrics(songId: String, content: String, synced: Boolean) = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        database.lyricsDao().upsert(LyricsEntity(songId, content, synced, now, now))
    }

    suspend fun deleteLyrics(songId: String) = withContext(Dispatchers.IO) {
        database.lyricsDao().deleteBySongId(songId)
    }

    suspend fun storeCoverImage(
        coverArtId: String,
        dataBase64: String,
        contentType: String,
        coverSize: String,
    ): CachedImageFile = withContext(Dispatchers.IO) {
        val data = Base64.decode(dataBase64, Base64.DEFAULT)
        val file = imageCache.storeCoverImage(coverArtId, data, contentType, coverSize)
        CachedImageFile(coverArtId, file, contentType, data.size.toLong(), coverSize)
    }

    suspend fun resolveCoverImage(coverArtId: String): CachedImageFile? = withContext(Dispatchers.IO) {
        imageCache.resolveCoverImage(coverArtId)?.let {
            CachedImageFile(coverArtId, it, sizeBytes = it.length())
        }
    }

    suspend fun getCoverImageSize(coverArtId: String): Pair<Long, String?>? = withContext(Dispatchers.IO) {
        imageCache.getCoverImageSize(coverArtId)
    }

    suspend fun deleteCoverImage(coverArtId: String): Boolean = withContext(Dispatchers.IO) {
        imageCache.deleteCoverImage(coverArtId)
    }

    suspend fun clearCoverImages(): Int = withContext(Dispatchers.IO) {
        imageCache.clearCoverImages()
    }

    suspend fun getCoverCacheStats(): CoverCacheStats = withContext(Dispatchers.IO) {
        CoverCacheStats(
            count = database.cacheMetaDao().coverCount(),
            sizeBytes = database.cacheMetaDao().sizeByType(TYPE_COVER),
        )
    }

    /**
     * Deletes the images that were shown longest ago until the image cache
     * fits in [quotaBytes]; 0 means no limit. Returns how many went.
     */
    suspend fun trimCoverImages(quotaBytes: Long): Int = withContext(Dispatchers.IO) {
        if (quotaBytes <= 0) return@withContext 0
        val covers = database.cacheMetaDao().getByTypeOldestFirst(TYPE_COVER)
        var size = covers.sumOf { it.sizeBytes }
        var removed = 0
        for (cover in covers) {
            if (size <= quotaBytes) break
            imageCache.deleteCoverImage(cover.id)
            size -= cover.sizeBytes
            removed++
        }
        removed
    }

    /** Every row of the cache index: images, audio, and downloaded collections. */
    suspend fun getCacheEntries(): List<CacheMetaEntity> = withContext(Dispatchers.IO) {
        database.cacheMetaDao().getAll()
    }

    suspend fun clearLyrics() = withContext(Dispatchers.IO) { database.lyricsDao().deleteAll() }

    suspend fun downloadCoverImage(coverArtId: String, size: String): CachedImageFile {
        val credentials = authenticationService.getCredentials()
            ?: throw IllegalStateException("No stored credentials")
        return withContext(Dispatchers.IO) {
            val file = imageCache.downloadCoverImage(coverArtId, size, credentials)
            CachedImageFile(coverArtId, file, sizeBytes = file.length(), coverSize = size)
        }
    }

    suspend fun downloadAvatar(username: String, size: String): CachedImageFile {
        val credentials = authenticationService.getCredentials()
            ?: throw IllegalStateException("No stored credentials")
        return withContext(Dispatchers.IO) {
            val file = imageCache.downloadAvatar(username, size, credentials)
            CachedImageFile(username, file, sizeBytes = file.length(), coverSize = size)
        }
    }

    companion object {
        private const val TYPE_COVER = "cover"

        @Volatile
        private var instance: LibraryService? = null

        fun getInstance(context: Context): LibraryService = instance ?: synchronized(this) {
            instance ?: LibraryService(context.applicationContext).also { instance = it }
        }
    }
}

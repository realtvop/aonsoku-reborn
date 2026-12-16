package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.File
import java.security.MessageDigest

/**
 * The bytes of streamed songs, kept as ExoPlayer reads them, so that playing a
 * song again, looping it or seeking back reads the disk instead of the
 * network. It is not the core's offline cache: that one downloads whole files
 * and is listed on the storage page; this one only spares a second request.
 * When the core keeps a played song, the host copies it from here ([openKept]).
 *
 * Entries are keyed by the stream URL without its credentials, hashed, so the
 * key names the server, the account and the song but holds no secret.
 * Companion previews never come here.
 */
@OptIn(UnstableApi::class)
object StreamCache {
    private const val MAX_BYTES = 256L * 1024 * 1024
    private val CREDENTIAL_PARAMETERS = setOf("t", "s", "p")

    @Volatile private var instance: SimpleCache? = null

    private fun cache(context: Context): SimpleCache = instance ?: synchronized(this) {
        instance ?: SimpleCache(
            File(context.cacheDir, "StreamCache"),
            LeastRecentlyUsedCacheEvictor(MAX_BYTES),
            StandaloneDatabaseProvider(context.applicationContext),
        ).also { instance = it }
    }

    /** Reads through the cache from [upstream]; a cache failure falls back to the network. */
    fun dataSourceFactory(context: Context, upstream: DataSource.Factory): DataSource.Factory =
        CacheDataSource.Factory()
            .setCache(cache(context))
            .setUpstreamDataSourceFactory(upstream)
            .setCacheKeyFactory { spec -> key(spec.uri) }
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

    /**
     * Opens the stream at [url] when some of it is kept; the ranges that are
     * not come from the network. Null when none of it is kept. Blocks: call it
     * off the main thread.
     */
    fun openKept(context: Context, url: String, headers: Map<String, String>): KeptStream? {
        val cache = cache(context)
        val uri = Uri.parse(url)
        if (cache.getCachedSpans(key(uri)).isEmpty()) return null
        val upstream = DefaultHttpDataSource.Factory().setDefaultRequestProperties(headers)
        val source = dataSourceFactory(context, upstream).createDataSource()
        return try {
            val length = source.open(DataSpec(uri))
            KeptStream(source, length.takeIf { it != C.LENGTH_UNSET.toLong() && it >= 0 })
        } catch (error: Exception) {
            runCatching { source.close() }
            throw error
        }
    }

    /** A stream read from what is kept, the missing ranges from the network. */
    class KeptStream internal constructor(private val source: DataSource, val length: Long?) : Closeable {
        /** Reads up to [count] bytes into [buffer]; -1 at the end. */
        fun read(buffer: ByteArray, count: Int): Int =
            source.read(buffer, 0, count).let { if (it == C.RESULT_END_OF_INPUT) -1 else it }

        override fun close() = source.close()
    }

    /** Deletes every kept stream. */
    suspend fun clear(context: Context) = withContext(Dispatchers.IO) {
        val cache = cache(context)
        for (key in cache.keys.toList()) runCatching { cache.removeResource(key) }
    }

    private fun key(uri: Uri): String {
        val parameters = uri.queryParameterNames.filterNot { it in CREDENTIAL_PARAMETERS }.sorted()
            .joinToString("&") { name -> uri.getQueryParameters(name).joinToString("&") { "$name=$it" } }
        val plain = "${uri.scheme}://${uri.encodedAuthority}${uri.encodedPath}?$parameters"
        return MessageDigest.getInstance("SHA-256").digest(plain.toByteArray())
            .joinToString("") { "%02x".format(it) }
    }
}

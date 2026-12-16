package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.security.MessageDigest

/**
 * The bytes of streamed songs, kept as ExoPlayer reads them, so that playing a
 * song again, looping it or seeking back reads the disk instead of the
 * network. It is not the core's offline cache: that one downloads whole files
 * and is listed on the storage page; this one only spares a second request.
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

package github.realtvop.aonsoku.data

import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.session.SessionManager
import github.realtvop.aonsoku.sdk.generated.LibraryClient
import github.realtvop.aonsoku.sdk.generated.LibraryGetHomePayload
import github.realtvop.aonsoku.sdk.generated.HomeSnapshot as CoreHomeSnapshot
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** The last successful Home query results, including their random ordering. */
@Serializable
data class HomeSnapshot(
    val accountKey: String,
    val carousel: List<Album>? = null,
    val sections: Map<String, List<Album>> = emptyMap(),
    val carouselUpdatedAt: Long? = null,
)

class HomeCache(
    private val preferences: PreferencesService,
    private val core: (suspend () -> LibraryClient)? = null,
) {
    private val lock = Mutex()
    private var seededAccount: String? = null
    @Volatile private var cached: HomeSnapshot? = null

    fun initial(accountKey: String?): HomeSnapshot? = cached?.takeIf { it.accountKey == accountKey }

    /**
     * Reads the native mirror for the first frame. It never waits for the
     * core: without a mirror, Home loads the core snapshot itself.
     */
    suspend fun prime(accountKey: String) {
        cached = read(accountKey)
    }

    /** The core owns carousel age and writes each independently refreshed section. */
    suspend fun refresh(accountKey: String, manual: Boolean, offline: Boolean): HomeSnapshot = lock.withLock {
        val client = checkNotNull(core)()
        if (seededAccount != accountKey) {
            // Import the legacy mirror once. An existing core snapshot wins.
            read(accountKey)?.let { legacy ->
                client.seedHome(CoreHomeSnapshot(
                    carousel = legacy.carousel.orEmpty().map(Album::toCore),
                    carouselUpdatedAt = legacy.carouselUpdatedAt,
                    sections = legacy.sections.mapKeys { it.key.replaceFirstChar(Char::lowercaseChar) }
                        .mapValues { (_, albums) -> albums.map(Album::toCore) },
                ))
            }
            seededAccount = accountKey
        }
        client.getHome(LibraryGetHomePayload(manual = manual, offline = offline)).let { snapshot ->
            HomeSnapshot(
                accountKey,
                snapshot.carousel.map { it.toModel() }.takeIf { it.isNotEmpty() },
                snapshot.sections.mapValues { (_, albums) -> albums.map { it.toModel() } },
                snapshot.carouselUpdatedAt,
            )
        }
    }

    private val json = Json { ignoreUnknownKeys = true }

    suspend fun read(accountKey: String): HomeSnapshot? {
        val raw = preferences.getAllPreferences()[KEY] ?: return null
        return runCatching { json.decodeFromString(HomeSnapshot.serializer(), raw) }
            .getOrNull()
            ?.takeIf { it.accountKey == accountKey || canonicalKey(it.accountKey) == accountKey }
            ?.copy(accountKey = accountKey)
    }

    suspend fun write(snapshot: HomeSnapshot, isCurrent: () -> Boolean = { true }) = lock.withLock {
        if (isCurrent()) {
            preferences.setPreference(KEY, json.encodeToString(HomeSnapshot.serializer(), snapshot))
            cached = snapshot
        }
    }

    suspend fun clear() = lock.withLock {
        preferences.deletePreference(KEY)
        cached = null
        seededAccount = null
    }

    private fun canonicalKey(key: String): String? {
        val value = key.substringAfter(':', "")
        val length = key.substringBefore(':').toIntOrNull() ?: return null
        if (length !in 1..value.length) return null
        val server = SessionManager.canonicalUrl(value.take(length)) ?: return null
        return "${server.length}:$server${value.drop(length)}"
    }

    private companion object {
        const val KEY = "home.snapshot.v1"
    }
}

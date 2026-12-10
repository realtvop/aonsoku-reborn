package github.realtvop.aonsoku.data.offline

import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.LibraryChange
import github.realtvop.aonsoku.data.AlbumListRequest
import github.realtvop.aonsoku.data.SongMembership
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.image.ArtworkStore
import github.realtvop.aonsoku.data.lyrics.LyricsRepository
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import github.realtvop.aonsoku.plugins.audio.AudioCacheSource
import github.realtvop.aonsoku.plugins.audio.AudioDownload
import github.realtvop.aonsoku.plugins.audio.CachedAudio
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
import github.realtvop.aonsoku.plugins.data.LibraryService
import github.realtvop.aonsoku.plugins.data.db.entity.CacheMetaEntity
import github.realtvop.aonsoku.sdk.generated.DownloadPriority
import github.realtvop.aonsoku.sdk.generated.DownloadStatus
import github.realtvop.aonsoku.sdk.generated.OfflineClient
import github.realtvop.aonsoku.sdk.generated.OfflineEnqueueRequest
import github.realtvop.aonsoku.sdk.generated.OfflineEvictPayload
import github.realtvop.aonsoku.sdk.generated.OfflinePolicy
import github.realtvop.aonsoku.sdk.generated.OfflineStateSnapshot
import github.realtvop.aonsoku.settings.SettingsRepository
import github.realtvop.aonsoku.settings.usesAlbumCover
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicInteger

/** Applies Android download rules and projects core audio, legacy files, and native cover art. */
class OfflineManager(
    private val cache: AudioCacheService,
    private val library: LibraryService,
    private val repository: LibraryRepository,
    private val settings: SettingsRepository,
    /** Albums of the account whose songs keep their own covers. */
    private val trackCoverAlbumIds: StateFlow<Set<String>>,
    private val network: NetworkMonitor,
    private val artwork: ArtworkStore,
    private val lyrics: LyricsRepository,
    private val toaster: Toaster,
    private val strings: () -> Translations,
    private val scope: CoroutineScope,
    private val offline: suspend () -> OfflineClient,
) {
    private var session: Job? = null
    private var coverSyncJob: Job? = null
    private val smartPasses = Channel<Unit>(Channel.CONFLATED)
    private val coverStats = MutableStateFlow(PoolStats())
    private val _coverSync = MutableStateFlow<CoverSyncProgress?>(null)
    private val _pools = MutableStateFlow(CachePools())
    private val _cached = MutableStateFlow<Map<String, CachedAudio>>(emptyMap())
    private val _downloads = MutableStateFlow<Map<String, AudioDownload>>(emptyMap())
    private var coreState: OfflineStateSnapshot? = null
    private var smartTriggers = emptyMap<String, List<String>>()
    private var removedFromServer = emptySet<String>()
    private val mutations = Mutex()

    /** The audio kept on the device, by song id. */
    val cached: StateFlow<Map<String, CachedAudio>> = _cached.asStateFlow()

    /** The downloads that wait or run, by song id. */
    val downloads: StateFlow<Map<String, AudioDownload>> = _downloads.asStateFlow()

    /** Set while the images of the library are downloaded. */
    val coverSync: StateFlow<CoverSyncProgress?> = _coverSync.asStateFlow()

    val pools: StateFlow<CachePools> = _pools.asStateFlow()

    // region Session

    /** Starts keeping the cache in line with the settings; call when a session becomes active. */
    fun start() {
        session?.cancel()
        session = scope.launch {
            val client = offline()
            runSuspendCatching {
                val pending = cache.initializeLegacy()
                for (id in pending) client.enqueue(request(id, DownloadPriority.Explicit))
                cache.finishLegacyPending()
            }
            launch {
                combine(cached, coverStats) { audio, covers -> pools(audio.values, covers) }
                    .collect { _pools.value = it }
            }
            launch { refreshCoverStats() }
            launch {
                client.watchState().collect { project(it) }
            }
            launch {
                cache.cached.collect { project(coreState) }
            }
            launch {
                var appliedQuota: Long? = null
                var appliedBudget: Long? = null
                combine(
                    settings.state.map { it.cache.lruQuota }.distinctUntilChanged(),
                    cache.cached.map { files ->
                        files.values.filter { it.source == AudioCacheSource.Lru }.sumOf { it.sizeBytes }
                    }.distinctUntilChanged(),
                ) { quota, _ -> quota }.collect { quota ->
                    runSuspendCatching {
                        if (quota != appliedQuota) {
                            cache.setLruQuota(quota)
                            appliedQuota = quota
                        }
                        val legacyBytes = cache.cached.value.values
                            .filter { it.source == AudioCacheSource.Lru }.sumOf { it.sizeBytes }
                        val budget = if (quota == 0L) Long.MAX_VALUE else (quota - legacyBytes).coerceAtLeast(0)
                        if (budget != appliedBudget) {
                            client.setPolicy(OfflinePolicy(true, false, budget.toString()))
                            appliedBudget = budget
                        }
                    }
                }
            }
            launch {
                settings.state.map { it.cache.assetsQuota }.distinctUntilChanged().collect { trimCovers() }
            }
            launch {
                settings.state.map { it.cache.smartRules }.distinctUntilChanged().collect { smartPasses.trySend(Unit) }
            }
            launch {
                network.isOnline.collect { online ->
                    if (!online) return@collect
                    // What failed for want of a network gets another chance.
                    runSuspendCatching {
                        mutations.withLock {
                            for (entry in client.getState().downloads) {
                                if (entry.status == DownloadStatus.Failed && entry.priority == DownloadPriority.Explicit) {
                                    client.enqueue(request(entry.songId, entry.priority))
                                }
                            }
                        }
                    }
                    smartPasses.trySend(Unit)
                }
            }
            launch {
                repository.changes.collect { change ->
                    if (change == LibraryChange.Favorites || change == LibraryChange.Playlists) {
                        smartPasses.trySend(Unit)
                    }
                }
            }
            launch {
                for (pass in smartPasses) {
                    // Several changes in a row make one pass.
                    delay(SMART_PASS_DELAY_MS)
                    runSuspendCatching { syncSmartDownloads() }
                }
            }
        }
    }

    /**
     * Ends the session. Everything that was kept belongs to the account that
     * signed out, so it goes with it.
     */
    suspend fun stop() {
        session?.cancelAndJoin()
        session = null
        coverSyncJob?.cancelAndJoin()
        _coverSync.value = null
        coreState = null
        smartTriggers = emptyMap()
        removedFromServer = emptySet()
        _cached.value = emptyMap()
        _downloads.value = emptyMap()
        _pools.value = CachePools()
    }

    suspend fun end() {
        stop()
        cache.clearAll()
        library.clearCoverImages()
        refreshCoverStats()
    }

    /** The library was synchronized: follow up on what that may have changed. */
    fun onLibrarySynced() {
        scope.launch(session ?: return) {
            runSuspendCatching { reconcileRemovedFromServer() }
            smartPasses.trySend(Unit)
            if (settings.current.cache.syncCoverArt) syncCoverArt()
        }
    }

    // endregion

    // region Downloads

    /** Keeps [songs] on the device as downloads of the user; Companion previews are never kept. */
    fun download(songs: List<Song>) {
        val kept = songs.filterNot { it.isCompanionPreview }
        if (kept.isNotEmpty()) request(collection = null) { kept }
    }

    fun downloadAlbum(album: Album) = request(AudioCacheService.TYPE_ALBUM to album.id) {
        album.song?.takeIf { it.isNotEmpty() } ?: repository.albumSongs(album.id).songs
    }

    fun downloadPlaylist(playlist: Playlist) = request(AudioCacheService.TYPE_PLAYLIST to playlist.id) {
        if (playlist.isFavorites) repository.playlistSongs(playlist.id)
        else playlist.entry?.takeIf { it.isNotEmpty() } ?: repository.playlistSongs(playlist.id)
    }

    fun downloadArtist(artist: Artist) = request(collection = null) { repository.artistSongs(artist.id).songs }

    /** Deletes the cached audio of [songIds] and stops their downloads. */
    fun removeDownloads(songIds: Collection<String>) {
        scope.launch(session ?: return) { runSuspendCatching { removeSongs(songIds) } }
    }

    /** Songs were added to the playlist [playlistId]: a download of it takes them in. */
    fun followPlaylistAdditions(playlistId: String, songIds: List<String>) {
        if (songIds.isEmpty()) return
        scope.launch(session ?: return) {
            val downloaded = runSuspendCatching {
                cache.hasCollection(AudioCacheService.TYPE_PLAYLIST, playlistId)
            }.getOrDefault(false)
            if (!downloaded) return@launch
            val added = songIds.toSet()
            // The core saved the edited playlist; its songs are listed offline from the library.
            runSuspendCatching {
                repository.remember(
                    repository.localPlaylistSongs(playlistId).filter { it.id in added }.distinctBy { it.id },
                )
            }
            runSuspendCatching {
                mutations.withLock {
                    val client = offline()
                    for (id in added) {
                        if (cache.cached.value[id]?.source != AudioCacheSource.Explicit) {
                            client.enqueue(request(id, DownloadPriority.Explicit))
                        }
                    }
                }
            }
        }
    }

    /**
     * The playlist [playlistId] was deleted, so it is no longer listed as
     * downloaded. Downloads do not record which collection asked for them, so
     * its songs stay as the user's downloads.
     */
    fun forgetPlaylistDownload(playlistId: String) {
        scope.launch(session ?: return) {
            runSuspendCatching { cache.forgetCollection(AudioCacheService.TYPE_PLAYLIST, playlistId) }
        }
    }

    private fun request(collection: Pair<String, String>?, load: suspend () -> List<Song>) {
        scope.launch(session ?: return) {
            val songs = runSuspendCatching { load() }.getOrDefault(emptyList()).distinctBy { it.id }
            if (songs.isEmpty()) {
                toaster.error(strings().t("toast.server.error"))
                return@launch
            }
            // The songs are listed offline from the library, so they have to be in it.
            runSuspendCatching { repository.remember(songs) }
            val missing = songs.count { cached.value[it.id]?.source != AudioCacheSource.Explicit }
            val queued = runSuspendCatching {
                mutations.withLock {
                    val client = offline()
                    for (song in songs) {
                        if (cache.cached.value[song.id]?.source != AudioCacheSource.Explicit) {
                            client.enqueue(request(song.id, DownloadPriority.Explicit))
                        }
                    }
                    if (collection != null) cache.recordCollection(collection.first, collection.second)
                }
            }
            if (queued.isFailure) {
                toaster.error(strings().t("toast.server.error"))
                return@launch
            }
            when {
                missing == 0 -> toaster.info(strings().t("offline.badge.downloaded"))
                // Queued all the same: the downloads start once the server answers again.
                !network.online -> toaster.error(strings().t("offline.disconnected"))
                else -> toaster.info(strings().plural("settings.storage.sync.downloading", missing))
            }
        }
    }

    private fun project(state: OfflineStateSnapshot?) {
        coreState = state
        val previous = cached.value
        val coreAudio = state?.cachedSongs.orEmpty().associate { row ->
            val source = row.priority.cacheSource()
            val touched = row.lastAccessedAtMs.toLongOrNull() ?: 0
            row.songId to CachedAudio(
                row.songId, source, if (source == AudioCacheSource.Smart) smartTriggers[row.songId].orEmpty() else emptyList(),
                row.sizeBytes.toLongOrNull() ?: 0, previous[row.songId]?.cachedAt ?: touched, touched,
                row.songId in removedFromServer,
            )
        }
        _downloads.value = state?.downloads.orEmpty().filter {
            it.priority.cacheSource() != AudioCacheSource.Lru && it.status in activeDownloads
        }.associate { row ->
            val fraction = state?.progress?.get(row.songId)
            row.songId to AudioDownload(row.songId, row.priority.cacheSource(),
                loaded = ((fraction ?: 0.0) * 1000).toLong(), total = if (fraction == null) 0 else 1000,
                started = row.status == DownloadStatus.Downloading)
        }
        val legacy = cache.cached.value
        _cached.value = legacy + coreAudio.filter { (id, audio) ->
            (legacy[id]?.source?.ordinal ?: Int.MAX_VALUE) >= audio.source.ordinal
        }
        for (song in coreAudio.values) {
            if (song.source == AudioCacheSource.Lru || previous[song.songId]?.source == song.source) continue
            scope.launch(session ?: return) { fetchCompanions(song.songId) }
        }
    }

    private suspend fun fetchCompanions(songId: String) {
        runSuspendCatching { lyrics.structured(songId) }
        val song = runSuspendCatching { repository.localSong(songId) }.getOrNull() ?: return
        val useAlbumCover = settings.current.usesAlbumCover(song.albumId, trackCoverAlbumIds.value)
        val ids = if (useAlbumCover) listOf(song.albumId, song.coverArt) else listOf(song.coverArt, song.albumId)
        runSuspendCatching { artwork.cover(ids.filterNotNull()) }
    }

    private suspend fun removeSongs(songIds: Collection<String>) = mutations.withLock {
        val client = offline()
        for (id in songIds) client.evict(OfflineEvictPayload(id))
        cache.remove(songIds)
        project(client.getState())
    }

    // endregion

    // region Smart downloads

    /**
     * Brings the smart downloads in line with the rules. Switching the rules
     * off lets go of what they kept; otherwise nothing is decided while the
     * server cannot be asked or the connection is metered.
     */
    private suspend fun syncSmartDownloads() {
        val rules = settings.current.cache.smartRules
        if (rules.enabled && (!network.online || network.isMetered.value)) return

        val wanted = linkedMapOf<String, MutableList<String>>()
        var complete = !rules.enabled || settings.current.cache.lastSyncedAt != null
        fun add(ids: List<String>, trigger: String) {
            for (id in ids) {
                val triggers = wanted.getOrPut(id) { mutableListOf() }
                if (trigger !in triggers) triggers.add(trigger)
            }
        }
        suspend fun collection(trigger: String, load: suspend () -> SongMembership) {
            val membership = runSuspendCatching { load() }.getOrNull()
            complete = complete && membership?.complete == true
            if (membership != null) {
                repository.remember(membership.songs)
                add(membership.songs.map { it.id }, trigger)
            }
        }
        if (rules.enabled) {
            if (rules.favoriteSongs || rules.favoriteAlbums || rules.favoriteArtists) {
                if (!repository.refreshFavorites()) complete = false
            }
            if (rules.favoriteSongs) add(repository.localPlaylistSongs(FAVORITES_PLAYLIST_ID).map { it.id }, SmartDownloads.FAVORITE)
            if (rules.favoritePlaylists) {
                if (!repository.refreshSmartPlaylists()) complete = false
                for (id in repository.starredPlaylistIds()) {
                    collection(SmartDownloads.PLAYLIST) { repository.playlistMembership(id) }
                }
            }
            if (rules.favoriteAlbums) {
                var offset = 0
                do {
                    val page = repository.albums(AlbumListRequest(favoritesOnly = true), offset, 100)
                    for (album in page.albums) collection("album") {
                        repository.albumSongs(album.id, resolveComplete = true)
                    }
                    offset += page.albums.size
                    if (page.albums.isEmpty() && offset < page.total) complete = false
                } while (page.albums.isNotEmpty() && offset < page.total)
            }
            if (rules.favoriteArtists) for (artist in repository.artists(favoritesOnly = true)) {
                collection("artist") { repository.artistSongs(artist.id, resolveComplete = true) }
            }
        }
        mutations.withLock {
            if (settings.current.cache.smartRules != rules) return@withLock
            val client = offline()
            val entries = client.getState().downloads.associateBy { it.songId }
            smartTriggers = if (complete) wanted else smartTriggers + wanted
            for (id in wanted.keys) {
                val existing = entries[id]
                if (cache.cached.value[id]?.source == AudioCacheSource.Explicit) continue
                if (existing?.priority == DownloadPriority.Explicit ||
                    (existing?.priority == DownloadPriority.Smart &&
                        (existing.status in activeDownloads || existing.status == DownloadStatus.Completed))) continue
                client.enqueue(request(id, DownloadPriority.Smart))
            }
            if (complete) {
                for (entry in entries.values) {
                    if (entry.priority == DownloadPriority.Smart && entry.songId !in wanted) {
                        client.evict(OfflineEvictPayload(entry.songId))
                    }
                }
                cache.remove(cache.cached.value.values.filter { it.source == AudioCacheSource.Smart && it.songId !in wanted }
                    .map { it.songId })
            }
            project(client.getState())
        }
    }

    /** Marks the cached songs the library no longer lists; see [missingFromLibrary]. */
    private suspend fun reconcileRemovedFromServer() {
        val entries = cached.value
        if (entries.isEmpty() || repository.totalSongCount() == 0) return
        val missing = missingFromLibrary(entries.values, repository.localSongsByIds(entries.keys).keys) ?: return
        removedFromServer = missing
        cache.setRemovedFromServer(missing)
        project(coreState)
    }

    // endregion

    // region Images

    /** Downloads every image of the library that is not cached yet. */
    fun syncCoverArt() {
        val account = session ?: return
        if (coverSyncJob?.isActive == true) return
        // Shown as running from the moment it was asked for.
        _coverSync.value = CoverSyncProgress(0, 0)
        coverSyncJob = scope.launch(account) {
            try {
                downloadCoverArt()
            } finally {
                // Also after a cancellation: what was fetched has to fit the quota.
                withContext(NonCancellable) { trimCovers() }
                _coverSync.value = null
            }
        }
    }

    fun cancelCoverSync() {
        coverSyncJob?.cancel()
    }

    private suspend fun downloadCoverArt() {
        val current = settings.current
        val ids = repository.coverNames(
            useAlbumCoverForSongs = current.useAlbumCoverForSongs,
            includeSongCovers = !current.useAlbumCoverForSongs,
            // Songs of these albums keep their own covers despite the setting.
            songCoverAlbumIds = if (current.useAlbumCoverForSongs) trackCoverAlbumIds.value else emptySet(),
        ).keys
        if (ids.isEmpty()) return
        val quota = current.cache.assetsQuota
        val workers = current.cache.coverArtConcurrency.coerceIn(1, MAX_COVER_WORKERS)
        val processed = AtomicInteger(0)
        var size = library.getCoverCacheStats().sizeBytes
        _coverSync.value = CoverSyncProgress(0, ids.size)

        val queue = Channel<String>(Channel.UNLIMITED)
        ids.forEach { queue.trySend(it) }
        queue.close()
        coroutineScope {
            repeat(workers) {
                launch {
                    for (id in queue) {
                        // Past the quota every new image would push out an older one.
                        val full = quota > 0 && size >= quota
                        if (!full && network.online && library.getCoverImageSize(id) == null) {
                            val file = runSuspendCatching { artwork.cover(listOf(id)) }.getOrNull()
                            if (file != null) size += file.length()
                        }
                        _coverSync.value = CoverSyncProgress(processed.incrementAndGet(), ids.size)
                    }
                }
            }
        }
    }

    private suspend fun trimCovers() {
        runSuspendCatching { library.trimCoverImages(settings.current.cache.assetsQuota) }
        refreshCoverStats()
    }

    /** Counts the cached images again; they change without this class being told. */
    suspend fun refreshCoverStats() {
        runSuspendCatching { library.getCoverCacheStats() }.getOrNull()?.let {
            coverStats.value = PoolStats(it.count, it.sizeBytes)
        }
    }

    // endregion

    // region Storage settings

    suspend fun clearPool(source: AudioCacheSource) {
        runSuspendCatching {
            mutations.withLock {
                val client = offline()
                for (entry in client.getState().downloads) {
                    if (entry.priority.cacheSource() == source) client.evict(OfflineEvictPayload(entry.songId))
                }
                cache.clear(source)
                project(client.getState())
            }
        }
    }

    suspend fun clearCovers() {
        cancelCoverSync()
        runSuspendCatching { library.clearCoverImages() }
        refreshCoverStats()
    }

    /** Empties every pool, the cached lyrics included. */
    suspend fun clearAll() {
        cancelCoverSync()
        runSuspendCatching {
            mutations.withLock {
                val client = offline()
                client.clearCache()
                cache.clearAll()
                project(client.getState())
            }
        }
        runSuspendCatching { library.clearCoverImages() }
        runSuspendCatching { library.clearLyrics() }
        runSuspendCatching { lyrics.clearCache() }
        refreshCoverStats()
    }

    /** Every entry of the cache index with a name to show, newest first. */
    suspend fun items(): List<CachedItem> {
        val audio = cached.value
        val rows = library.getCacheEntries().filter { it.type != AudioCacheService.TYPE_AUDIO } +
            audio.values.map {
                CacheMetaEntity(AudioCacheService.key(it.songId), it.songId, AudioCacheService.TYPE_AUDIO, it.source.id,
                    sizeBytes = it.sizeBytes, cachedAt = it.cachedAt, lastAccessedAt = it.lastAccessedAt)
            }
        val audioIds = rows.filter { it.type == CachedItemType.Audio.id }.map { it.id }
        val albumIds = rows.filter { it.type == CachedItemType.Album.id }.map { it.id }
        val songs = repository.localSongsByIds(audioIds)
        val albums = repository.localAlbumsByIds(albumIds).associateBy { it.id }
        val playlists = repository.localPlaylists()
            .associateBy { it.id }
        val coverNames = if (rows.any { it.type == CachedItemType.Cover.id }) repository.coverNames(
            useAlbumCoverForSongs = true,
            includeSongCovers = false,
            songCoverAlbumIds = trackCoverAlbumIds.value,
        ) else emptyMap()
        return rows.sortedByDescending { it.cachedAt }.mapNotNull { row ->
            val type = CachedItemType.of(row.type) ?: return@mapNotNull null
            var name = row.id
            var subtitle: String? = null
            when (type) {
                CachedItemType.Audio -> songs[row.id]?.let {
                    name = it.title.ifEmpty { row.id }
                    subtitle = it.artist?.takeIf(String::isNotEmpty)
                }
                CachedItemType.Album -> albums[row.id]?.let {
                    name = it.name.ifEmpty { row.id }
                    subtitle = it.artist?.takeIf(String::isNotEmpty)
                }
                CachedItemType.Playlist -> {
                    name = if (row.id == FAVORITES_PLAYLIST_ID) strings().t("favorites.playlistTitle")
                    else playlists[row.id]?.name?.ifEmpty { row.id } ?: row.id
                }
                CachedItemType.Cover -> coverNames[row.id]?.let { name = it }
            }
            CachedItem(
                key = row.key,
                id = row.id,
                type = type,
                source = AudioCacheSource.of(row.source).takeIf { type != CachedItemType.Cover },
                name = name,
                subtitle = subtitle,
                sizeBytes = row.sizeBytes,
                cachedAt = row.cachedAt,
                removedFromServer = audio[row.id]?.removedFromServer == true && type == CachedItemType.Audio,
            )
        }
    }

    /** Removes one entry of the cache index, and what it stands for. */
    suspend fun remove(item: CachedItem) {
        when (item.type) {
            CachedItemType.Audio -> removeSongs(listOf(item.id))
            CachedItemType.Cover -> {
                library.deleteCoverImage(item.id)
                refreshCoverStats()
            }
            CachedItemType.Album, CachedItemType.Playlist -> cache.forgetCollection(item.type.id, item.id)
        }
    }

    // endregion

    private fun pools(audio: Collection<CachedAudio>, covers: PoolStats): CachePools {
        fun pool(source: AudioCacheSource): PoolStats {
            val entries = audio.filter { it.source == source }
            return PoolStats(entries.size, entries.sumOf { it.sizeBytes })
        }
        return CachePools(
            explicit = pool(AudioCacheSource.Explicit),
            smart = pool(AudioCacheSource.Smart),
            lru = pool(AudioCacheSource.Lru),
            covers = covers,
        )
    }

    private fun request(id: String, priority: DownloadPriority) = OfflineEnqueueRequest(null, null, null, priority, id)

    private fun DownloadPriority.cacheSource() = when (this) {
        DownloadPriority.Explicit -> AudioCacheSource.Explicit
        DownloadPriority.Smart -> AudioCacheSource.Smart
        DownloadPriority.Lru, DownloadPriority.Playing -> AudioCacheSource.Lru
    }

    private companion object {
        val activeDownloads = setOf(DownloadStatus.Queued, DownloadStatus.Downloading, DownloadStatus.PausedMetered)
        const val SMART_PASS_DELAY_MS = 1_500L
        const val MAX_COVER_WORKERS = 8
    }
}

package github.realtvop.aonsoku.data

import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.Mutex
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.AlbumInfo
import github.realtvop.aonsoku.data.model.AlbumPage
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.data.model.ArtistInfo
import github.realtvop.aonsoku.data.model.Genre
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.Radio
import github.realtvop.aonsoku.data.model.SearchResult
import github.realtvop.aonsoku.data.model.ServerInfo
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.settings.PinnedHomeItem
import github.realtvop.aonsoku.sdk.generated.AlbumListOptions
import github.realtvop.aonsoku.sdk.generated.AlbumListOptionsType
import github.realtvop.aonsoku.sdk.generated.AlbumQuery
import github.realtvop.aonsoku.sdk.generated.AlbumQuerySort
import github.realtvop.aonsoku.sdk.generated.ArtistQuery
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.GenreQuery
import github.realtvop.aonsoku.sdk.generated.LibraryClient
import github.realtvop.aonsoku.sdk.generated.LibraryCountAlbumsErrorLibraryErrorKind
import github.realtvop.aonsoku.sdk.generated.LibraryDeletePlaylistPayload
import github.realtvop.aonsoku.sdk.generated.LibraryGetHomePayload
import github.realtvop.aonsoku.sdk.generated.LibraryRefreshAlbumPayload
import github.realtvop.aonsoku.sdk.generated.LibraryRefreshArtistPayload
import github.realtvop.aonsoku.sdk.generated.LibraryRefreshHomeSectionPayload
import github.realtvop.aonsoku.sdk.generated.LibraryRefreshHomeSectionPayloadSection
import github.realtvop.aonsoku.sdk.generated.LibraryRefreshPlaylistPayload
import github.realtvop.aonsoku.sdk.generated.LibraryRememberSongsPayload
import github.realtvop.aonsoku.sdk.generated.LibraryReorderPlaylistError
import github.realtvop.aonsoku.sdk.generated.LibraryReorderPlaylistErrorException
import github.realtvop.aonsoku.sdk.generated.LibrarySearch
import github.realtvop.aonsoku.sdk.generated.PlaylistCreate
import github.realtvop.aonsoku.sdk.generated.PlaylistQuery
import github.realtvop.aonsoku.sdk.generated.PlaylistReorder
import github.realtvop.aonsoku.sdk.generated.PlaylistSongsQuery
import github.realtvop.aonsoku.sdk.generated.PlaylistUpdate
import github.realtvop.aonsoku.sdk.generated.SearchOptions
import github.realtvop.aonsoku.sdk.generated.SubsonicGetAlbumInfoPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicGetArtistInfoPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicGetTopSongsPayload
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.SongQuerySort
import github.realtvop.aonsoku.sdk.generated.StarTarget
import github.realtvop.aonsoku.sdk.generated.SubsonicCreateRadioPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicDeleteRadioPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicGetArtistPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicGetRadiosSuccessItem
import github.realtvop.aonsoku.sdk.generated.SubsonicGetSongPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicSetRatingPayload
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.util.Calendar
import kotlin.random.Random

/** Result of a read that may show cached data before the server answers. */
sealed interface Loadable<out T> {
    data object Loading : Loadable<Nothing>

    /** [refreshing] is true while a newer copy is still being fetched. */
    data class Ready<T>(val value: T, val refreshing: Boolean = false) : Loadable<T>

    data class Failed(val notFound: Boolean = false, val offline: Boolean = false) :
        Loadable<Nothing>
}

/** What changed, so screens can decide whether to reload. */
enum class LibraryChange { Favorites, Playlists, Radios, Library }

enum class HomeSection(val apiType: String) {
    RecentlyPlayed("recent"),
    MostPlayed("frequent"),
    RecentlyAdded("newest"),
    Explore("random");

    internal val rpcSection: LibraryRefreshHomeSectionPayloadSection
        get() = LibraryRefreshHomeSectionPayloadSection.valueOf(name)

    internal val snapshotKey: String get() = name.replaceFirstChar(Char::lowercaseChar)
}

/** Album list arguments; [filter] uses the Subsonic/web filter identifiers. */
data class AlbumListRequest(
    val filter: String = AlbumFilters.RECENTLY_ADDED,
    val yearFilter: String = AlbumFilters.YEAR_OLDEST,
    val genre: String? = null,
    val artistId: String? = null,
    val query: String? = null,
    /** Keeps the "random" order stable while paging. */
    val randomSeed: Long = 0,
    val favoritesOnly: Boolean = false,
)

object AlbumFilters {
    const val BY_ARTIST = "alphabeticalByArtist"
    const val BY_GENRE = "byGenre"
    const val STARRED = "starred"
    const val MOST_PLAYED = "frequent"
    const val BY_NAME = "alphabeticalByName"
    const val RANDOM = "random"
    const val RECENTLY_ADDED = "newest"
    const val RECENTLY_PLAYED = "recent"
    const val BY_YEAR = "byYear"
    const val DISCOGRAPHY = "artistDiscography"
    const val SEARCH = "search"

    const val YEAR_OLDEST = "oldest"
    const val YEAR_NEWEST = "newest"

    /** Filters offered in the album filter sheet, in display order. */
    val selectable: List<Pair<String, String>> = listOf(
        BY_ARTIST to "album.list.filter.artist",
        MOST_PLAYED to "album.list.filter.mostPlayed",
        BY_NAME to "album.list.filter.name",
        RANDOM to "album.list.filter.random",
        RECENTLY_ADDED to "album.list.filter.recentlyAdded",
        RECENTLY_PLAYED to "album.list.filter.recentlyPlayed",
        BY_YEAR to "album.list.filter.releaseYear",
    )
}

enum class SongOrder(val key: String, val labelKey: String) {
    LastAdded("lastAdded", "songs.sort.lastAdded"),
    Artist("artist", "songs.sort.artist"),
    Title("title", "songs.sort.title"),
    Album("album", "songs.sort.album"),
    ;

    companion object {
        fun fromKey(key: String): SongOrder = entries.firstOrNull { it.key == key } ?: LastAdded
    }
}

data class SongListRequest(
    val query: String = "",
    val artistId: String? = null,
    val order: SongOrder = SongOrder.LastAdded,
    val ascending: Boolean = false,
    val favoritesOnly: Boolean = false,
)

data class SongPage(val songs: List<Song>, val total: Int, val hasMore: Boolean)

/** Complete membership can be used to remove tracks from a smart download. */
data class SongMembership(val songs: List<Song>, val complete: Boolean)

/** The song the user saw at [index] of a playlist. */
data class PlaylistEntry(val index: Int, val songId: String)

sealed interface PinnedEntry {
    val playedAt: Long

    data class PinnedAlbum(val album: Album, override val playedAt: Long) : PinnedEntry

    data class PinnedPlaylist(val playlist: Playlist, override val playedAt: Long) : PinnedEntry
}

/** Library reads, refreshes and mutations for the admitted core account. */
class LibraryRepository(
    private val core: suspend () -> CoreRpcClient,
    private val hasSynced: () -> Boolean,
    private val network: NetworkMonitor,
    private val favoritePlaylistTitle: () -> String,
) {
    private val _changes = MutableSharedFlow<LibraryChange>(extraBufferCapacity = 16)
    private val _starredOverrides = MutableStateFlow<Map<String, Boolean>>(emptyMap())
    private val favoritesMutex = Mutex()
    private val requestLimit = Semaphore(ALBUM_FETCH_CONCURRENCY)

    val changes: SharedFlow<LibraryChange> = _changes.asSharedFlow()

    /**
     * Star state changed during this session, keyed by song, album, or artist
     * id. Lists keep the objects they loaded, so UI that shows a star reads
     * this first.
     */
    val starredOverrides: StateFlow<Map<String, Boolean>> = _starredOverrides.asStateFlow()

    fun isStarred(id: String, loaded: Boolean): Boolean = _starredOverrides.value[id] ?: loaded

    private val online: Boolean get() = network.online

    fun notifyChanged(change: LibraryChange) {
        _changes.tryEmit(change)
    }

    // region Home

    private suspend fun library() = core().library

    internal fun resetAccount() {
        _starredOverrides.value = emptyMap()
    }

    suspend fun homeAlbums(section: HomeSection, fallbackToLocal: Boolean = true): List<Album> {
        check(online || fallbackToLocal) { "Unable to refresh Home" }
        return library().refreshHomeSection(LibraryRefreshHomeSectionPayload(offline = !online, section = section.rpcSection))
            .map { it.toModel() }
    }

    suspend fun cachedHomeAlbums(section: HomeSection): List<Album> =
        library().refreshHomeSection(LibraryRefreshHomeSectionPayload(offline = true, section = section.rpcSection))
            .map { it.toModel() }

    suspend fun carouselAlbums(fallbackToLocal: Boolean = true): List<Album> {
        val albums = library().getHome(LibraryGetHomePayload(manual = true, offline = !online)).carousel
        check(albums.isNotEmpty() || fallbackToLocal) { "Unable to refresh Home carousel" }
        return albums.map { it.toModel() }
    }

    suspend fun cachedCarouselAlbums(): List<Album> =
        library().getHome(LibraryGetHomePayload(offline = true)).carousel.map { it.toModel() }

    /** Pinned albums and playlists, most recently played first. */
    suspend fun pinnedItems(
        pinned: List<PinnedHomeItem>, localOnly: Boolean = false, refreshFromServer: Boolean = false,
    ): List<PinnedEntry> {
        val items = pinned.distinctBy { it.type to it.id }
        if (items.isEmpty()) return emptyList()
        val localAlbums = localAlbumsByIds(items.filter { it.type == "album" }.map { it.id })
            .associateBy { it.id }

        return coroutineScope {
            items.map { item ->
                async {
                    if (item.type == "album") {
                        val local = localAlbums[item.id]
                        val album = if (online && !localOnly && (refreshFromServer || local == null)) {
                            remote { fetchAlbum(item.id) } ?: local
                        } else local
                        album?.let {
                            PinnedEntry.PinnedAlbum(
                                album = it.copy(song = null),
                                playedAt = parseIsoTimestamp(it.played) ?: 0,
                            )
                        }
                    } else {
                        val playlist = if (item.id == FAVORITES_PLAYLIST_ID) {
                            if (refreshFromServer && !localOnly) refreshFavorites()
                            localFavoritePlaylist()
                        } else {
                            val local = localPlaylist(item.id)
                            if (online && !localOnly && (refreshFromServer || local == null)) {
                                remote { fetchPlaylist(item.id) } ?: local
                            } else local
                        }
                        playlist?.let {
                            val lastPlayed = it.entry.orEmpty()
                                .maxOfOrNull { song -> parseIsoTimestamp(song.played) ?: 0 }
                                ?.takeIf { time -> time > 0 }
                                ?: parseIsoTimestamp(it.changed)
                                ?: parseIsoTimestamp(it.created)
                                ?: 0
                            PinnedEntry.PinnedPlaylist(it.copy(entry = null), lastPlayed)
                        }
                    }
                }
            }.awaitAll().filterNotNull()
        }.sortedWith(
            compareByDescending<PinnedEntry> { it.playedAt }.thenBy {
                when (it) {
                    is PinnedEntry.PinnedAlbum -> it.album.name.lowercase()
                    is PinnedEntry.PinnedPlaylist -> it.playlist.name.lowercase()
                }
            },
        )
    }

    // endregion

    // region Lists

    suspend fun artists(favoritesOnly: Boolean = false): List<Artist> {
        val client = core()
        val local = pages { offset ->
            client.library.queryArtists(ArtistQuery(favoritesOnly = favoritesOnly, limit = PAGE_SIZE, offset = offset))
        }
        if (favoritesOnly || local.isNotEmpty() || !online) return local.map { it.toModel() }
        return remote { client.subsonic.getArtists() }.orEmpty().map { it.toModel() }
            .distinctBy { it.id }.sortedBy { it.name.lowercase() }
    }

    suspend fun albums(request: AlbumListRequest, offset: Int, limit: Int): AlbumPage {
        if (request.filter == AlbumFilters.STARRED) {
            return localAlbums(request.copy(filter = AlbumFilters.RECENTLY_ADDED, favoritesOnly = true), offset, limit)
        }
        if (request.favoritesOnly) return localAlbums(request, offset, limit)
        if (online && library().countAlbums(AlbumQuery()) == 0L) {
            remote { remoteAlbums(request, offset, limit) }?.let { return it }
        }
        return localAlbums(request, offset, limit)
    }

    private suspend fun localAlbums(request: AlbumListRequest, offset: Int, limit: Int): AlbumPage {
        val sort = when {
            request.artistId != null -> AlbumQuerySort.YearNewest
            else -> when (request.filter) {
                AlbumFilters.BY_ARTIST -> AlbumQuerySort.Artist
                AlbumFilters.BY_GENRE, AlbumFilters.BY_NAME, AlbumFilters.SEARCH, AlbumFilters.RANDOM -> AlbumQuerySort.Name
                AlbumFilters.MOST_PLAYED -> AlbumQuerySort.MostPlayed
                AlbumFilters.RECENTLY_PLAYED -> AlbumQuerySort.RecentlyPlayed
                AlbumFilters.BY_YEAR -> if (request.yearFilter == AlbumFilters.YEAR_NEWEST) {
                    AlbumQuerySort.YearNewest
                } else {
                    AlbumQuerySort.YearOldest
                }
                else -> AlbumQuerySort.RecentlyAdded
            }
        }
        val query = AlbumQuery(
            sort = sort, artistId = request.artistId, search = request.query, favoritesOnly = request.favoritesOnly,
            genre = request.genre.orEmpty().takeIf { request.filter == AlbumFilters.BY_GENRE },
        )
        val client = library()
        if (request.artistId != null || request.filter == AlbumFilters.RANDOM) {
            val all = pages { client.queryAlbums(query.copy(limit = PAGE_SIZE, offset = it)) }
            val selected = if (request.artistId != null) all else all.shuffled(Random(request.randomSeed)).drop(offset).take(limit)
            return AlbumPage(selected.map { it.toModel() }, all.size)
        }
        val rows = client.queryAlbums(query.copy(limit = limit.toLong(), offset = offset.toLong()))
        return AlbumPage(rows.map { it.toModel() }, client.countAlbums(query).toInt())
    }

    private suspend fun remoteAlbums(request: AlbumListRequest, offset: Int, limit: Int): AlbumPage {
        request.artistId?.let { artistId ->
            val albums = core().subsonic.getArtist(SubsonicGetArtistPayload(artistId)).albums.map { it.toModel() }
            return AlbumPage(if (offset == 0) albums else emptyList(), albums.size)
        }
        if (request.filter == AlbumFilters.SEARCH) {
            val query = request.query.orEmpty()
            if (query.isBlank()) return AlbumPage(emptyList(), 0)
            val albums = remoteSearch(
                query = query,
                artistCount = 0,
                songCount = 0,
                albumCount = limit,
                albumOffset = offset,
            ).album
            return AlbumPage(albums, offset + albums.size + if (albums.size >= limit) 1 else 0)
        }
        val currentYear = Calendar.getInstance().get(Calendar.YEAR)
        val (fromYear, toYear) = when {
            request.filter != AlbumFilters.BY_YEAR -> null to null
            request.yearFilter == AlbumFilters.YEAR_NEWEST -> currentYear to 1
            else -> 1 to currentYear
        }
        val type = when (request.filter) {
            AlbumFilters.BY_ARTIST -> AlbumListOptionsType.AlphabeticalByArtist
            AlbumFilters.BY_NAME -> AlbumListOptionsType.AlphabeticalByName
            AlbumFilters.BY_GENRE -> AlbumListOptionsType.ByGenre
            AlbumFilters.BY_YEAR -> AlbumListOptionsType.ByYear
            AlbumFilters.MOST_PLAYED -> AlbumListOptionsType.Frequent
            AlbumFilters.RECENTLY_PLAYED -> AlbumListOptionsType.Recent
            AlbumFilters.RANDOM -> AlbumListOptionsType.Random
            else -> AlbumListOptionsType.Newest
        }
        val page = core().subsonic.getAlbumPage(
            AlbumListOptions(
                type = type, size = limit.toLong(), offset = offset.toLong(),
                fromYear = fromYear?.toLong(), toYear = toYear?.toLong(),
                genre = request.genre?.takeIf { type == AlbumListOptionsType.ByGenre },
            ),
        )
        val albums = page.albums.map { it.toModel() }
        val total = page.total.toInt().takeIf { it > 0 } ?: (offset + albums.size + if (albums.size >= limit) 1 else 0)
        return AlbumPage(albums, total)
    }

    suspend fun songs(request: SongListRequest, offset: Int, limit: Int): SongPage {
        val client = library()
        if (!request.favoritesOnly && online && client.countSongs(SongQuery()) == 0L) {
            remote { remoteSongs(request, offset, limit) }?.let { return it }
        }
        val sort = when (request.order) {
            SongOrder.LastAdded -> SongQuerySort.LastAdded
            SongOrder.Artist -> SongQuerySort.Artist
            SongOrder.Title -> SongQuerySort.Title
            SongOrder.Album -> SongQuerySort.Album
        }
        val query = SongQuery(
            sort = sort, ascending = request.ascending, search = request.query,
            favoritesOnly = request.favoritesOnly, artistId = request.artistId,
        )
        if (request.artistId != null) {
            val all = pages { client.querySongs(query.copy(limit = PAGE_SIZE, offset = it)) }
            return SongPage(all.map { it.toModel() }, all.size, false)
        }
        val rows = client.querySongs(query.copy(limit = limit.toLong(), offset = offset.toLong()))
        val total = client.countSongs(query).toInt()
        return SongPage(rows.map { it.toModel() }, total, offset + rows.size < total)
    }

    private suspend fun remoteSongs(request: SongListRequest, offset: Int, limit: Int): SongPage {
        request.artistId?.let { artistId ->
            val songs = sortSongs(remoteArtistSongs(artistId).songs, request.order, request.ascending)
            return SongPage(if (offset == 0) songs else emptyList(), songs.size, false)
        }
        val songs = remoteSearch(
            query = request.query,
            artistCount = 0,
            albumCount = 0,
            songCount = limit,
            songOffset = offset,
        ).song
        return SongPage(
            songs = sortSongs(songs, request.order, request.ascending),
            total = offset + songs.size,
            hasMore = songs.size >= limit,
        )
    }

    private fun sortSongs(songs: List<Song>, order: SongOrder, ascending: Boolean): List<Song> {
        val comparator: Comparator<Song> = when (order) {
            SongOrder.Artist -> compareBy { it.artist.orEmpty().lowercase() }
            SongOrder.Title -> compareBy { it.title.lowercase() }
            SongOrder.Album -> compareBy { it.album.orEmpty().lowercase() }
            SongOrder.LastAdded -> compareBy { parseIsoTimestamp(it.created) ?: 0 }
        }
        return songs.sortedWith(if (ascending) comparator else comparator.reversed())
    }

    suspend fun totalSongCount(): Int = library().countSongs(SongQuery()).toInt()

    /** Prefer local songs for playback, and resolve the full discography when requested. */
    suspend fun artistSongs(artistId: String, resolveComplete: Boolean = false): SongMembership {
        val client = library()
        val local = pages {
            client.querySongs(SongQuery(sort = SongQuerySort.LastAdded, artistId = artistId, limit = PAGE_SIZE, offset = it))
        }.map { it.toModel() }
        if (online && (resolveComplete || local.isEmpty())) {
            remote { remoteArtistSongs(artistId) }?.let {
                return it.copy(songs = it.songs.sortedByDescending { song -> parseIsoTimestamp(song.created) ?: 0 })
            }
        }
        return SongMembership(local, complete = false)
    }

    private suspend fun remoteArtistSongs(artistId: String): SongMembership = coroutineScope {
        val detail = core().subsonic.getArtist(SubsonicGetArtistPayload(artistId))
        val albums = detail.albums.distinctBy { it.id }
        val members = albums.map { album ->
            async {
                requestLimit.withPermit { fetchAlbum(album.id).membership() }
            }
        }.awaitAll()
        SongMembership(
            members.flatMap { it.songs },
            complete = albums.size.toLong() >= detail.artist.albumCount && members.all { it.complete },
        )
    }

    private suspend fun localFavoritePlaylist(): Playlist =
        Playlist.favorites(favoritePlaylistTitle(), localPlaylistSongs(FAVORITES_PLAYLIST_ID))

    suspend fun refreshFavorites(): Boolean =
        online && favoritesMutex.withLock { remote { library().refreshFavorites() } != null }

    internal suspend fun refreshSmartPlaylists(): Boolean =
        online && remote { fetchPlaylists() } != null

    internal suspend fun localPlaylists(): List<Playlist> {
        val client = library()
        return pages { client.queryPlaylists(PlaylistQuery(limit = PAGE_SIZE, offset = it)) }
            .filterNot { it.id == FAVORITES_PLAYLIST_ID }.map { it.toModel() }
    }

    private suspend fun fetchPlaylists(): List<Playlist> =
        library().refreshPlaylists().map { it.toModel() }.distinctBy { it.id }

    fun playlists(): Flow<Loadable<List<Playlist>>> = cachedThenFresh(
        cached = { localPlaylists().takeIf { it.isNotEmpty() } },
        fresh = ::fetchPlaylists,
        acceptEmptyOffline = true,
        empty = emptyList(),
    )

    /** The playlists whose names match, also by pinyin or romaji. */
    suspend fun playlistIds(query: String): Set<String> {
        val client = library()
        // Favorite Songs has a translated name, which the core does not know.
        return pages { client.queryPlaylists(PlaylistQuery(search = query, limit = PAGE_SIZE, offset = it)) }
            .mapTo(mutableSetOf()) { it.id } - FAVORITES_PLAYLIST_ID
    }

    /** The artists whose names match, also by pinyin or romaji. */
    suspend fun artistIds(query: String): Set<String> {
        val client = library()
        return pages { client.queryArtists(ArtistQuery(search = query, limit = PAGE_SIZE, offset = it)) }
            .mapTo(mutableSetOf()) { it.id }
    }

    suspend fun radios(): List<Radio> {
        if (!online) return emptyList()
        return core().subsonic.getRadios().map { Radio(it.id, it.rpcName, it.streamUrl, it.homePageUrl) }
            .distinctBy { it.id }
    }

    suspend fun genres(): List<Genre> {
        val client = core()
        val local = pages { client.library.queryGenres(GenreQuery(limit = PAGE_SIZE, offset = it)) }
        if (local.isNotEmpty() || !online) return local.map { it.toModel() }
        return remote { client.subsonic.getGenres() }.orEmpty()
            .map { Genre(it.rpcName, it.songCount.toInt(), it.albumCount.toInt()) }.sortedBy { it.value.lowercase() }
    }

    suspend fun search(query: String, count: Int): SearchResult {
        val local = library().search(LibrarySearch(query = query, limit = count.toLong()))
        val result = SearchResult(
            artist = local.artists.map { it.toModel() },
            album = local.albums.map { it.toModel() },
            song = local.songs.map { it.toModel() },
        )
        if (!online || (hasSynced() && !result.isEmpty)) return result
        return remote { remoteSearch(query, artistCount = count, albumCount = count, songCount = count) } ?: result
    }

    private suspend fun remoteSearch(
        query: String, artistCount: Int, albumCount: Int, songCount: Int,
        albumOffset: Int = 0, songOffset: Int = 0,
    ): SearchResult {
        val found = core().subsonic.search3(
            SearchOptions(
                query = query, artistCount = artistCount.toLong(), albumCount = albumCount.toLong(),
                songCount = songCount.toLong(), albumOffset = albumOffset.toLong(), songOffset = songOffset.toLong(),
            ),
        )
        return SearchResult(
            artist = found.artists.distinctBy { it.id }.map { it.toModel() },
            album = found.albums.distinctBy { it.id }.map { it.toModel() },
            song = found.songs.distinctBy { it.id }.map { it.toModel() },
        )
    }

    // endregion

    // region Details

    fun album(id: String): Flow<Loadable<Album>> = cachedThenFresh(
        cached = { localAlbum(id)?.takeIf { !it.song.isNullOrEmpty() } },
        fresh = { fetchAlbum(id) },
    )

    /** An album known locally only as a summary (no tracks synced yet). */
    suspend fun localAlbumSummary(id: String): Album? = localAlbum(id)

    internal suspend fun localAlbumsByIds(ids: Collection<String>): List<Album> {
        val client = library()
        return ids.distinct().chunked(PAGE_SIZE.toInt()).flatMap {
            client.queryAlbums(AlbumQuery(ids = it)).map { row -> row.toModel() }
        }
    }

    private suspend fun localAlbum(id: String): Album? {
        val client = library()
        val album = client.queryAlbums(AlbumQuery(ids = listOf(id))).firstOrNull()?.toModel() ?: return null
        val songs = pages {
            client.querySongs(SongQuery(albumId = id, sort = SongQuerySort.AlbumOrder, limit = PAGE_SIZE, offset = it))
        }
        return album.copy(song = songs.map { it.toModel() })
    }

    private suspend fun fetchAlbum(id: String): Album =
        library().refreshAlbum(LibraryRefreshAlbumPayload(id)).let { album ->
            album.album.toModel().copy(song = album.songs.map { it.toModel() })
        }

    private fun Album.membership(): SongMembership {
        val songs = song.orEmpty()
        return SongMembership(songs, complete = songs.distinctBy { it.id }.size == songCount)
    }

    /** Prefer local tracks for playback, and refresh before reconciling smart downloads. */
    suspend fun albumSongs(id: String, resolveComplete: Boolean = false): SongMembership {
        val local = localAlbum(id)?.membership() ?: SongMembership(emptyList(), complete = false)
        if (online && (resolveComplete || local.songs.isEmpty() || !local.complete)) {
            remote { fetchAlbum(id).membership() }?.let {
                if (resolveComplete || it.songs.isNotEmpty()) return it
            }
            return local.copy(complete = false)
        }
        return if (resolveComplete) local.copy(complete = false) else local
    }

    /** Full album (tracks, record labels) from the server when online, else the local copy. */
    suspend fun albumDetails(id: String): Album? {
        if (online) remote { fetchAlbum(id) }?.let { return it }
        return localAlbum(id)
    }

    suspend fun albumInfo(id: String): AlbumInfo? =
        if (online) remote {
            core().subsonic.getAlbumInfo(SubsonicGetAlbumInfoPayload(id)).let {
                AlbumInfo(notes = it.notes, musicBrainzId = it.musicBrainzId, lastFmUrl = it.lastFmUrl)
            }
        } else null

    fun artist(id: String): Flow<Loadable<Artist>> = cachedThenFresh(
        cached = {
            val client = library()
            client.queryArtists(ArtistQuery(ids = listOf(id))).firstOrNull()?.toModel()?.let { artist ->
                val albums = pages {
                    client.queryAlbums(AlbumQuery(sort = AlbumQuerySort.YearNewest, artistId = id, limit = PAGE_SIZE, offset = it))
                }.map { it.toModel() }
                artist.copy(album = albums)
            }
        },
        fresh = {
            library().refreshArtist(LibraryRefreshArtistPayload(id)).let { detail ->
                detail.artist.toModel().copy(album = detail.albums.map { it.toModel() })
            }
        },
    )

    suspend fun artistInfo(id: String): ArtistInfo? =
        if (online) remote {
            core().subsonic.getArtistInfo(SubsonicGetArtistInfoPayload(id)).let { info ->
                ArtistInfo(
                    biography = info.biography, musicBrainzId = info.musicBrainzId, lastFmUrl = info.lastFmUrl,
                    smallImageUrl = info.smallImageUrl, mediumImageUrl = info.mediumImageUrl,
                    largeImageUrl = info.largeImageUrl, similarArtist = info.similarArtists.map { it.toModel() },
                )
            }
        } else null

    suspend fun topSongs(artistName: String): List<Song> =
        if (online) remote {
            core().subsonic.getTopSongs(SubsonicGetTopSongsPayload(artistName)).map { it.toModel() }
        }.orEmpty() else emptyList()

    /** The server's type and version, as the about dialog shows them. */
    suspend fun serverInfo(): ServerInfo = core().subsonic.ping().let {
        ServerInfo(
            status = "ok", version = it.protocolVersion, type = it.serverType,
            serverVersion = it.serverVersion.orEmpty(), openSubsonic = it.openSubsonic,
        )
    }

    fun playlist(id: String): Flow<Loadable<Playlist>> {
        if (id == FAVORITES_PLAYLIST_ID) {
            return cachedThenFresh(
                cached = { localFavoritePlaylist() },
                fresh = {
                    refreshFavorites()
                    localFavoritePlaylist()
                },
                acceptEmptyOffline = true,
                empty = Playlist.favorites(favoritePlaylistTitle()),
            )
        }
        return cachedThenFresh(
            cached = { localPlaylist(id) },
            fresh = { fetchPlaylist(id) },
        )
    }

    private suspend fun fetchPlaylist(id: String): Playlist =
        library().refreshPlaylist(LibraryRefreshPlaylistPayload(id)).let {
            it.playlist.toModel().copy(entry = it.songs.map { song -> song.toModel() })
        }

    private suspend fun localPlaylist(id: String): Playlist? {
        val client = library()
        val summary = client.queryPlaylists(PlaylistQuery(ids = listOf(id))).firstOrNull() ?: return null
        return summary.toModel().copy(entry = localPlaylistSongs(id, client))
    }

    internal suspend fun localPlaylistSongs(id: String): List<Song> = localPlaylistSongs(id, library())

    private suspend fun localPlaylistSongs(id: String, client: LibraryClient): List<Song> =
        pages { client.queryPlaylistSongs(PlaylistSongsQuery(id, PAGE_SIZE, it)) }.map { it.toModel() }

    internal suspend fun playlistMembership(id: String): SongMembership {
        if (online) remote { fetchPlaylist(id) }?.let { playlist ->
            val songs = playlist.entry.orEmpty()
            return SongMembership(songs, complete = songs.size == playlist.songCount)
        }
        return SongMembership(localPlaylistSongs(id), complete = false)
    }

    /** The library's songs of a playlist when it has them all, else the server's. */
    suspend fun playlistSongs(id: String): List<Song> {
        if (id == FAVORITES_PLAYLIST_ID) return localPlaylistSongs(id)
        val local = localPlaylist(id)
        val songs = local?.entry.orEmpty()
        if (!online || (local != null && songs.size == local.songCount)) return songs
        return remote { fetchPlaylist(id).entry } ?: songs
    }

    /** The playlist as the server has it now; it also becomes the local copy. */
    suspend fun freshPlaylist(id: String): Playlist = fetchPlaylist(id)

    /**
     * Saves [songIds] as the order of the playlist [id] in one write. The core
     * writes nothing unless they are the server's songs in another order:
     * the result is false when the playlist changed elsewhere, and its fresh
     * copy (already saved) is shown.
     */
    suspend fun reorderPlaylist(id: String, songIds: List<String>): Boolean {
        val saved = try {
            library().reorderPlaylist(PlaylistReorder(id = id, songIds = songIds))
            true
        } catch (error: LibraryReorderPlaylistErrorException) {
            val kind = (error.error as? LibraryReorderPlaylistError.LibraryError)?.kind
            if (kind != LibraryCountAlbumsErrorLibraryErrorKind.PlaylistChanged) throw error
            false
        }
        notifyChanged(LibraryChange.Playlists)
        return saved
    }

    suspend fun song(id: String): Song? {
        val client = core()
        if (online) {
            remote { client.subsonic.getSong(SubsonicGetSongPayload(id)) }?.let { song ->
                client.library.rememberSongs(LibraryRememberSongsPayload(listOf(song)))
                return song.toModel()
            }
        }
        return localSong(id)
    }

    suspend fun localSong(id: String): Song? =
        library().querySongs(SongQuery(ids = listOf(id))).firstOrNull()?.toModel()

    /** A song to show: the library's copy, or the server's when the library lacks it. */
    suspend fun knownSong(id: String): Song? = localSong(id) ?: if (online) song(id) else null

    internal suspend fun localSongsByIds(ids: Collection<String>): Map<String, Song> {
        val client = library()
        return ids.distinct().chunked(PAGE_SIZE.toInt()).flatMap {
            client.querySongs(SongQuery(ids = it)).map { row -> row.toModel() }
        }.associateBy { it.id }
    }

    suspend fun songsByIds(ids: List<String>): Map<String, Song> {
        val found = localSongsByIds(ids).toMutableMap()
        if (!online) return found
        val client = core()
        val fetched = ids.filterNot { it in found }.distinct().take(MAX_SONG_LOOKUPS)
            .mapNotNull { id -> remote { client.subsonic.getSong(SubsonicGetSongPayload(id)) } }
        if (fetched.isNotEmpty()) client.library.rememberSongs(LibraryRememberSongsPayload(fetched))
        fetched.map { it.toModel() }.associateByTo(found) { it.id }
        return found
    }

    /** Keeps previously unknown songs available offline without replacing richer metadata. */
    suspend fun remember(songs: List<Song>) {
        if (songs.isEmpty()) return
        val client = library()
        songs.chunked(PAGE_SIZE.toInt()).forEach { chunk ->
            client.rememberSongs(LibraryRememberSongsPayload(chunk.map { it.toCore() }))
        }
    }

    // endregion

    // region Mutations

    suspend fun setSongStarred(song: Song, starred: Boolean) {
        setStarred(song.id, starred, StarTarget(songIds = listOf(song.id))) { client ->
            client.library.rememberSongs(LibraryRememberSongsPayload(listOf(song.toCore())))
        }
    }

    suspend fun setAlbumStarred(id: String, starred: Boolean) {
        setStarred(id, starred, StarTarget(albumIds = listOf(id)))
    }

    suspend fun setArtistStarred(id: String, starred: Boolean) {
        setStarred(id, starred, StarTarget(artistIds = listOf(id)))
    }

    private suspend fun setStarred(
        id: String, starred: Boolean, target: StarTarget, prepare: suspend (CoreRpcClient) -> Unit = {},
    ) = favoritesMutex.withLock {
        val client = core()
        val previous = _starredOverrides.value[id]
        _starredOverrides.update { it + (id to starred) }
        try {
            prepare(client)
            if (starred) client.subsonic.star(target) else client.subsonic.unstar(target)
        } catch (error: Exception) {
            _starredOverrides.update { values ->
                if (id !in values) values else if (previous == null) values - id else values + (id to previous)
            }
            throw error
        }
        notifyChanged(LibraryChange.Favorites)
    }

    suspend fun setRating(id: String, rating: Int) {
        core().subsonic.setRating(SubsonicSetRatingPayload(id, rating.toLong()))
        notifyChanged(LibraryChange.Library)
    }

    /**
     * Creates a playlist, then saves its comment and visibility (always sent,
     * so the server's default never applies). Once the server has created it
     * the playlist exists whatever fails next; the result is false when its
     * comment and visibility could not be saved.
     */
    suspend fun createPlaylist(
        name: String,
        comment: String,
        isPublic: Boolean,
        songIds: List<String> = emptyList(),
    ): Boolean {
        val client = library()
        val created = client.createPlaylist(PlaylistCreate(name, songIds))
        try {
            // Some servers answer without the playlist: it is the newest one of that name.
            val id = created ?: remote { newestPlaylistNamed(name) }
            return id != null && remote {
                client.updatePlaylist(
                    PlaylistUpdate(id = id, comment = comment.ifEmpty { null }, isPublic = isPublic),
                )
            } != null
        } finally {
            notifyChanged(LibraryChange.Playlists)
        }
    }

    private suspend fun newestPlaylistNamed(name: String): String? =
        fetchPlaylists().filter { it.name == name }
            .maxByOrNull { parseIsoTimestamp(it.created) ?: 0L }?.id

    suspend fun updatePlaylist(id: String, name: String, comment: String, isPublic: Boolean) =
        updatePlaylist(PlaylistUpdate(id = id, rpcName = name, comment = comment, isPublic = isPublic))

    suspend fun addToPlaylist(id: String, songIds: List<String>) {
        if (songIds.isNotEmpty()) updatePlaylist(PlaylistUpdate(id = id, songIdsToAdd = songIds))
    }

    /**
     * Removes [entries] from the playlist [id] once the server's copy shows
     * they still hold the songs the user saw. When one does not, nothing is
     * removed, the fresh copy (already saved) is shown, and the result is false.
     */
    suspend fun removeFromPlaylist(id: String, entries: List<PlaylistEntry>): Boolean {
        if (entries.isEmpty()) return true
        val songs = library().refreshPlaylist(LibraryRefreshPlaylistPayload(id)).songs
        if (entries.any { songs.getOrNull(it.index)?.id != it.songId }) {
            notifyChanged(LibraryChange.Playlists)
            return false
        }
        updatePlaylist(PlaylistUpdate(id = id, songIndexesToRemove = entries.map { it.index.toLong() }))
        return true
    }

    private suspend fun updatePlaylist(update: PlaylistUpdate) {
        library().updatePlaylist(update)
        notifyChanged(LibraryChange.Playlists)
    }

    suspend fun deletePlaylist(id: String) {
        library().deletePlaylist(LibraryDeletePlaylistPayload(id))
        notifyChanged(LibraryChange.Playlists)
    }

    suspend fun createRadio(name: String, streamUrl: String, homePageUrl: String) {
        core().subsonic.createRadio(SubsonicCreateRadioPayload(homePageUrl, name, streamUrl))
        notifyChanged(LibraryChange.Radios)
    }

    suspend fun updateRadio(radio: Radio) {
        core().subsonic.updateRadio(SubsonicGetRadiosSuccessItem(radio.homePageUrl, radio.id, radio.name, radio.streamUrl))
        notifyChanged(LibraryChange.Radios)
    }

    suspend fun deleteRadio(id: String) {
        core().subsonic.deleteRadio(SubsonicDeleteRadioPayload(id))
        notifyChanged(LibraryChange.Radios)
    }

    internal suspend fun starredPlaylistIds(): List<String> {
        val client = library()
        return pages { client.queryPlaylists(PlaylistQuery(favoritesOnly = true, limit = PAGE_SIZE, offset = it)) }
            .map { it.id }.filterNot { it == FAVORITES_PLAYLIST_ID }
    }

    /**
     * Cover ids of the library with a name for each. [songCoverAlbumIds] adds
     * the songs' own covers of just those albums ("always use track covers").
     */
    internal suspend fun coverNames(
        useAlbumCoverForSongs: Boolean,
        includeSongCovers: Boolean,
        songCoverAlbumIds: Set<String> = emptySet(),
    ): Map<String, String> {
        val client = library()
        val albums = pages { client.queryAlbums(AlbumQuery(limit = PAGE_SIZE, offset = it)) }
        val artists = pages { client.queryArtists(ArtistQuery(limit = PAGE_SIZE, offset = it)) }
        val playlists = localPlaylists()
        return buildMap {
            albums.forEach { album ->
                album.coverArt?.let { putIfAbsent(it, album.rpcName) }
                if (useAlbumCoverForSongs) putIfAbsent(album.id, album.rpcName)
            }
            artists.forEach { artist ->
                artist.coverArt?.let { putIfAbsent(it, artist.rpcName) }
                putIfAbsent(artist.id, artist.rpcName)
            }
            playlists.forEach { playlist -> playlist.coverArt?.let { putIfAbsent(it, playlist.name) } }
            if (includeSongCovers) {
                pages { client.querySongs(SongQuery(limit = PAGE_SIZE, offset = it)) }.forEach { song ->
                    song.coverArt?.let { putIfAbsent(it, song.title) }
                }
            } else {
                songCoverAlbumIds.forEach { albumId ->
                    pages { client.querySongs(SongQuery(albumId = albumId, limit = PAGE_SIZE, offset = it)) }
                        .forEach { song -> song.coverArt?.let { putIfAbsent(it, song.title) } }
                }
            }
            remove("")
        }
    }

    private suspend fun <T> pages(load: suspend (Long) -> List<T>): List<T> = buildList {
        do {
            val page = load(size.toLong())
            addAll(page)
        } while (page.size.toLong() == PAGE_SIZE)
    }

    // endregion

    /**
     * Emits the local copy first (when there is one) and then the server
     * copy. Offline, the local copy is final; a missing local copy fails.
     */
    private fun <T : Any> cachedThenFresh(
        cached: suspend () -> T?,
        fresh: suspend () -> T?,
        acceptEmptyOffline: Boolean = false,
        empty: T? = null,
    ): Flow<Loadable<T>> = flow {
        emit(Loadable.Loading)
        val local = try {
            cached()
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }
        if (!online) {
            emit(
                when {
                    local != null -> Loadable.Ready(local)
                    acceptEmptyOffline && empty != null -> Loadable.Ready(empty)
                    else -> Loadable.Failed(offline = true)
                },
            )
            return@flow
        }
        if (local != null) emit(Loadable.Ready(local, refreshing = true))
        try {
            val remote = fresh()
            emit(
                when {
                    remote != null -> Loadable.Ready(remote)
                    else -> Loadable.Failed(notFound = true)
                },
            )
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            emit(
                when {
                    local != null -> Loadable.Ready(local)
                    acceptEmptyOffline && empty != null && error is ApiException.NetworkUnreachable ->
                        Loadable.Ready(empty)
                    else -> Loadable.Failed(offline = error is ApiException.NetworkUnreachable)
                },
            )
        }
    }

    /** Runs a server read and returns null when it fails for any non-cancel reason. */
    private suspend fun <T> remote(block: suspend () -> T): T? = try {
        block()
    } catch (error: CancellationException) {
        throw error
    } catch (_: Exception) {
        null
    }

    companion object {
        const val HOME_SECTION_SIZE = 16
        const val CAROUSEL_SIZE = 10
        const val ALBUM_PAGE_SIZE = 128
        const val SONG_PAGE_SIZE = 100
        private const val PAGE_SIZE = 200L
        private const val ALBUM_FETCH_CONCURRENCY = 6
        private const val MAX_SONG_LOOKUPS = 50
    }
}

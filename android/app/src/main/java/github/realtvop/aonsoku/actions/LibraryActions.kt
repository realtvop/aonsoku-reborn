package github.realtvop.aonsoku.actions

import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.PlaylistEntry
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.Radio
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.offline.OfflineManager
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.player.QueueSource
import github.realtvop.aonsoku.settings.PinnedHomeItem
import github.realtvop.aonsoku.settings.SettingsRepository
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** The name, comment and visibility of a playlist, as its edit form saves them. */
data class PlaylistSettings(val name: String, val comment: String, val isPublic: Boolean)

/**
 * Library operations shared by menus, cards, and pages: resolving the songs
 * of an album, artist, or playlist and handing them to the player, playlist
 * and radio edits with their toasts (a downloaded playlist follows its
 * edits), and pinning to the home page.
 */
class LibraryActions(
    private val scope: CoroutineScope,
    private val library: LibraryRepository,
    private val player: PlayerController,
    private val offline: OfflineManager,
    private val settings: SettingsRepository,
    private val toaster: Toaster,
    private val strings: () -> Translations,
) {
    // region Playback

    fun playAlbum(album: Album, shuffle: Boolean = false) = withSongs({ albumSongs(album) }) {
        player.playSongs(
            songs = it,
            index = if (shuffle) null else 0,
            shuffle = shuffle,
            source = QueueSource.album(album.id),
            sourceName = album.name,
        )
    }

    fun queueAlbum(album: Album, next: Boolean) = withSongs({ albumSongs(album) }) { enqueue(it, next) }

    /** Plays everything by an artist ("artist radio" in the web app). */
    fun playArtist(id: String, name: String, shuffle: Boolean = false) =
        withSongs({ library.artistSongs(id).songs }) {
            player.playSongs(
                songs = it,
                index = if (shuffle) null else 0,
                shuffle = shuffle,
                sourceName = name,
            )
        }

    fun queueArtist(artist: Artist, next: Boolean) =
        withSongs({ library.artistSongs(artist.id).songs }) { enqueue(it, next) }

    fun playPlaylist(playlist: Playlist, shuffle: Boolean = false) =
        withSongs({ playlistSongs(playlist) }) {
            player.playSongs(
                songs = it,
                index = if (shuffle) null else 0,
                shuffle = shuffle,
                source = QueueSource.playlist(playlist.id),
                sourceName = playlist.name,
            )
        }

    fun queuePlaylist(playlist: Playlist, next: Boolean) =
        withSongs({ playlistSongs(playlist) }) { enqueue(it, next) }

    fun enqueue(songs: List<Song>, next: Boolean) {
        if (next) player.addToQueueNext(songs) else player.addToQueueLast(songs)
    }

    private suspend fun albumSongs(album: Album): List<Song> =
        album.song?.takeIf { it.isNotEmpty() } ?: library.albumSongs(album.id).songs

    private suspend fun playlistSongs(playlist: Playlist): List<Song> =
        if (playlist.isFavorites) library.playlistSongs(playlist.id)
        else playlist.entry?.takeIf { it.isNotEmpty() } ?: library.playlistSongs(playlist.id)

    private fun withSongs(load: suspend () -> List<Song>, use: (List<Song>) -> Unit) {
        scope.launch {
            val songs = try {
                load()
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                emptyList()
            }
            if (songs.isEmpty()) {
                toaster.error(strings().t("toast.server.error"))
            } else {
                use(songs)
            }
        }
    }

    // endregion

    // region Favorites

    fun setAlbumStarred(id: String, starred: Boolean) = mutate(
        failure = { strings().t("toast.server.error") },
    ) { library.setAlbumStarred(id, starred) }

    fun setArtistStarred(id: String, starred: Boolean) = mutate(
        failure = { strings().t("toast.server.error") },
    ) { library.setArtistStarred(id, starred) }

    // endregion

    // region Playlists

    fun addToPlaylist(playlist: Playlist, songIds: List<String>) = mutate(
        success = { strings().t("playlist.form.addSong.toast.success", "name" to playlist.name) },
        failure = { strings().t("playlist.form.addSong.toast.error") },
    ) {
        library.addToPlaylist(playlist.id, songIds)
        offline.followPlaylistAdditions(playlist.id, songIds)
    }

    /** Creates a private playlist named [name] that already contains [songIds]. */
    fun createPlaylistWith(name: String, songIds: List<String>) =
        create(name = name, comment = "", isPublic = false, songIds = songIds)

    /** Adds the songs of [album] to [playlist], or to a new playlist when it is null. */
    fun addAlbumToPlaylist(album: Album, playlist: Playlist?) {
        scope.launch {
            val ids = runSuspendCatching { albumSongs(album) }.getOrDefault(emptyList()).map { it.id }
            if (ids.isEmpty()) {
                toaster.error(strings().t("toast.server.error"))
            } else if (playlist == null) {
                createPlaylistWith(album.name, ids)
            } else {
                addToPlaylist(playlist, ids)
            }
        }
    }

    fun createPlaylist(
        name: String,
        comment: String,
        isPublic: Boolean,
        onDone: () -> Unit = {},
        onFailed: () -> Unit = {},
    ) = create(name, comment, isPublic, emptyList(), onDone, onFailed)

    /**
     * A playlist the server created exists even when its comment and
     * visibility could not be saved afterwards: that is reported, and the
     * form closes all the same, so a retry cannot make a second one.
     */
    private fun create(
        name: String,
        comment: String,
        isPublic: Boolean,
        songIds: List<String>,
        onDone: () -> Unit = {},
        onFailed: () -> Unit = {},
    ) = attempt(
        failure = { strings().t("playlist.form.create.toast.error") },
        onFailed = onFailed,
        block = { library.createPlaylist(name, comment, isPublic, songIds) },
    ) { settingsSaved ->
        if (settingsSaved) {
            toaster.success(strings().t("playlist.form.create.toast.success"))
        } else {
            toaster.error(strings().t("playlist.form.edit.toast.error"))
        }
        onDone()
    }

    /**
     * Saves the edit form of the playlist [id]: its [fields] unless they are
     * null, then the order [songIds] unless it is null. [onFieldsSaved] runs
     * once the fields are saved, so a retry need not send them again.
     * When the playlist changed elsewhere the core writes no order and
     * [onChanged] runs instead of [onDone]. Each outcome shows one toast.
     */
    fun editPlaylist(
        id: String,
        fields: PlaylistSettings?,
        songIds: List<String>?,
        onFieldsSaved: () -> Unit = {},
        onDone: () -> Unit = {},
        onChanged: () -> Unit = {},
        onFailed: () -> Unit = {},
    ) {
        scope.launch {
            if (fields != null) {
                runSuspendCatching {
                    library.updatePlaylist(id, fields.name, fields.comment, fields.isPublic)
                }.getOrElse {
                    toaster.error(strings().t("playlist.form.edit.toast.error"))
                    onFailed()
                    return@launch
                }
                onFieldsSaved()
            }
            if (songIds != null) {
                val saved = runSuspendCatching { library.reorderPlaylist(id, songIds) }.getOrElse {
                    toaster.error(strings().t("playlist.reorder.toast.error"))
                    onFailed()
                    return@launch
                }
                if (!saved) {
                    toaster.error(strings().t("playlist.form.changed"))
                    onChanged()
                    return@launch
                }
            }
            toaster.success(strings().t("playlist.form.edit.toast.success"))
            onDone()
        }
    }

    fun deletePlaylist(id: String, onDone: () -> Unit = {}) = mutate(
        success = { strings().t("playlist.form.delete.toast.success") },
        failure = { strings().t("playlist.form.delete.toast.error") },
        onDone = onDone,
    ) {
        library.deletePlaylist(id)
        unpin(PinnedHomeItem(id, "playlist"))
        offline.forgetPlaylistDownload(id)
    }

    /** Removes [entries] unless the playlist changed elsewhere since the page loaded it. */
    fun removeFromPlaylist(id: String, entries: List<PlaylistEntry>) = attempt(
        failure = { strings().plural("playlist.form.removeSong.toast.error", entries.size) },
        block = { library.removeFromPlaylist(id, entries) },
    ) { removed ->
        if (removed) {
            toaster.success(strings().plural("playlist.form.removeSong.toast.success", entries.size))
        } else {
            toaster.error(strings().t("playlist.form.changed"))
        }
    }

    // endregion

    // region Radios

    fun createRadio(
        name: String,
        streamUrl: String,
        homePageUrl: String,
        onDone: () -> Unit = {},
        onFailed: () -> Unit = {},
    ) = mutate(
        success = { strings().t("radios.form.create.toast.success") },
        failure = { strings().t("radios.form.create.toast.error") },
        onDone = onDone,
        onFailed = onFailed,
    ) { library.createRadio(name, streamUrl, homePageUrl) }

    fun updateRadio(radio: Radio, onDone: () -> Unit = {}, onFailed: () -> Unit = {}) = mutate(
        success = { strings().t("radios.form.edit.toast.success") },
        failure = { strings().t("radios.form.edit.toast.error") },
        onDone = onDone,
        onFailed = onFailed,
    ) { library.updateRadio(radio) }

    fun deleteRadio(id: String, onDone: () -> Unit = {}) = mutate(
        success = { strings().t("radios.form.delete.toast.success") },
        failure = { strings().t("radios.form.delete.toast.error") },
        onDone = onDone,
    ) { library.deleteRadio(id) }

    // endregion

    // region Pinned items

    fun isPinned(item: PinnedHomeItem): Boolean = item in settings.current.pinnedHome

    /** Pins [item] to the home page, or unpins it when it already is. */
    fun togglePin(item: PinnedHomeItem) {
        settings.update { current ->
            val pinned = current.pinnedHome
            current.copy(pinnedHome = if (item in pinned) pinned - item else listOf(item) + pinned)
        }
    }

    private fun unpin(item: PinnedHomeItem) {
        if (item !in settings.current.pinnedHome) return
        settings.update { it.copy(pinnedHome = it.pinnedHome - item) }
    }

    // endregion

    private fun mutate(
        success: (() -> String)? = null,
        failure: () -> String,
        onDone: () -> Unit = {},
        onFailed: () -> Unit = {},
        block: suspend () -> Unit,
    ) {
        scope.launch {
            try {
                block()
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                toaster.error(failure())
                onFailed()
                return@launch
            }
            success?.let { toaster.success(it()) }
            onDone()
        }
    }

    /** Runs [block]; a failure shows [failure] and calls [onFailed], a result goes to [then]. */
    private fun <T> attempt(
        failure: () -> String,
        onFailed: () -> Unit = {},
        block: suspend () -> T,
        then: (T) -> Unit,
    ) {
        scope.launch {
            val result = runSuspendCatching { block() }.getOrElse {
                toaster.error(failure())
                onFailed()
                return@launch
            }
            then(result)
        }
    }
}

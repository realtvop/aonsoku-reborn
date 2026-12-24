package github.realtvop.aonsoku.ui.overlays

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.automirrored.rounded.PlaylistAdd
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Album
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.DownloadDone
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlaylistRemove
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Radio
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalUriHandler
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.PlaylistEntry
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.i18n.LocalStrings
import github.realtvop.aonsoku.i18n.plural
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.sdk.generated.CoordinationShuffleExclusionKind
import github.realtvop.aonsoku.settings.PinnedHomeItem
import github.realtvop.aonsoku.theme.LikedColor
import github.realtvop.aonsoku.ui.companion.CompanionAddAction
import github.realtvop.aonsoku.ui.companion.SourceLinkActions
import github.realtvop.aonsoku.ui.components.ActionDivider
import github.realtvop.aonsoku.ui.components.ActionItem
import github.realtvop.aonsoku.ui.components.ActionSheet
import github.realtvop.aonsoku.ui.components.CheckActionItem
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.SheetHeader
import github.realtvop.aonsoku.ui.components.humanDuration
import github.realtvop.aonsoku.ui.components.rememberCachedAudio
import github.realtvop.aonsoku.ui.components.rememberDownload
import github.realtvop.aonsoku.ui.components.songCoverArt
import github.realtvop.aonsoku.ui.navigation.AlbumRoute
import github.realtvop.aonsoku.ui.navigation.ArtistRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

/** True while nothing was queued manually; "add last" then equals "play next". */
@Composable
private fun rememberUserQueueEmpty(): Boolean {
    val player = LocalAppGraph.current.player
    val flow = remember(player) {
        player.state.map { it.userQueue.isEmpty() }.distinctUntilChanged()
    }
    val empty by flow.collectAsStateWithLifecycle(true)
    return empty
}

@Composable
internal fun rememberStarred(id: String, loaded: Boolean): Boolean {
    val library = LocalAppGraph.current.library
    val overrides by library.starredOverrides.collectAsStateWithLifecycle()
    return overrides[id] ?: loaded
}

@Composable
private fun rememberPinned(item: PinnedHomeItem): Boolean {
    val settings by LocalAppGraph.current.settings.state.collectAsStateWithLifecycle()
    return item in settings.pinnedHome
}

@Composable
fun SongMenuSheet(overlay: Overlay.SongMenu, controller: OverlayController) {
    if (overlay.song.isCompanionPreview) {
        PreviewMenuSheet(overlay, controller)
        return
    }
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    val song = overlay.song
    val playerState by graph.player.state.collectAsStateWithLifecycle()
    val isCurrent = !playerState.isRadio && playerState.current?.id == song.id
    val starredInLibrary = rememberStarred(song.id, song.isStarred)
    val starred = if (isCurrent) playerState.isCurrentStarred else starredInLibrary

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = song.title,
                subtitle = song.artistLabel,
                art = songCoverArt(song),
                kind = CoverKind.Song,
            )
        },
    ) {
        ActionItem(
            icon = if (starred) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
            label = t(if (starred) "options.unlike" else "options.like"),
            iconTint = if (starred) LikedColor else null,
            onClick = { graph.player.setSongStarred(song, !starred) },
        )
        ActionDivider()
        EnqueueActions(listOf(song))
        if (overlay.queueRemove != null) {
            ActionItem(
                icon = Icons.Rounded.PlaylistRemove,
                label = t("options.removeFromQueue"),
                onClick = overlay.queueRemove,
            )
        }
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Add,
            label = t("options.playlist.add"),
            onClick = {
                controller.show(Overlay.AddToPlaylist(song.title, songIds = listOf(song.id)))
            },
        )
        if (overlay.playlistId != null && overlay.playlistIndex != null) {
            ActionItem(
                icon = Icons.Rounded.Delete,
                label = t("options.playlist.removeSong"),
                destructive = true,
                onClick = {
                    controller.show(
                        Overlay.RemoveFromPlaylist(
                            overlay.playlistId,
                            listOf(PlaylistEntry(overlay.playlistIndex, song.id)),
                        ),
                    )
                },
            )
        }
        if (!song.artistId.isNullOrEmpty() || !song.albumId.isNullOrEmpty()) {
            ActionDivider()
            song.artistId?.takeIf { it.isNotEmpty() }?.let { artistId ->
                ActionItem(
                    icon = Icons.Rounded.Person,
                    label = t("options.goto.artist"),
                    onClick = { navigator.open(ArtistRoute(artistId)) },
                )
            }
            song.albumId?.takeIf { it.isNotEmpty() }?.let { albumId ->
                ActionItem(
                    icon = Icons.Rounded.Album,
                    label = t("options.goto.album"),
                    onClick = { navigator.open(AlbumRoute(albumId)) },
                )
            }
        }
        ActionDivider()
        DownloadAction(song)
        ShuffleSkipAction(song)
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Info,
            label = t("options.info"),
            onClick = { controller.show(Overlay.SongInfo(song.id)) },
        )
    }
}

/** A Companion preview: it has no favorite, playlist, download or details, and its links lead to its source. */
@Composable
private fun PreviewMenuSheet(overlay: Overlay.SongMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val song = overlay.song
    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = song.title,
                subtitle = song.artistLabel,
                art = songCoverArt(song),
                kind = CoverKind.Song,
            )
        },
    ) {
        EnqueueActions(listOf(song))
        if (overlay.queueRemove != null) {
            ActionItem(
                icon = Icons.Rounded.PlaylistRemove,
                label = t("options.removeFromQueue"),
                onClick = overlay.queueRemove,
            )
        }
        CompanionAddItem.of(song)?.let { item ->
            ActionDivider()
            CompanionAddAction(item)
        }
        SourceLinkActions(song)
    }
}

/** Play next and last for [songs]. */
@Composable
internal fun EnqueueActions(songs: List<Song>) {
    val player = LocalAppGraph.current.player
    val state by player.state.collectAsStateWithLifecycle()
    ActionItem(
        icon = Icons.AutoMirrored.Rounded.PlaylistPlay,
        label = t("options.playNext"),
        onClick = { player.addToQueueNext(songs) },
    )
    ActionItem(
        icon = Icons.AutoMirrored.Rounded.PlaylistAdd,
        label = t("options.addLast"),
        enabled = state.userQueue.isNotEmpty(),
        onClick = { player.addToQueueLast(songs) },
    )
}

/**
 * Marks [song] "skip when shuffling" or unmarks it. While its album is marked
 * the song is skipped anyway, so the item shows checked and cannot change.
 */
@Composable
internal fun ShuffleSkipAction(song: Song) {
    val exclusions = LocalAppGraph.current.shuffleExclusions
    val songIds by exclusions.songIds.collectAsStateWithLifecycle()
    val albumIds by exclusions.albumIds.collectAsStateWithLifecycle()
    val albumMarked = song.albumId?.let { it.isNotEmpty() && it in albumIds } == true
    val marked = song.id in songIds
    CheckActionItem(
        icon = Icons.Rounded.Shuffle,
        label = t("options.skipInShuffle"),
        checked = marked || albumMarked,
        enabled = !albumMarked,
        onToggle = {
            exclusions.set(CoordinationShuffleExclusionKind.Song, listOf(song.id), !marked)
        },
    )
}

/** Keeps [song] on the device, or lets go of the copy that is there or on its way. */
@Composable
internal fun DownloadAction(song: Song) {
    val offline = LocalAppGraph.current.offline
    val kept = rememberCachedAudio(song.id) != null || rememberDownload(song.id) != null
    if (kept) {
        ActionItem(
            icon = Icons.Rounded.DownloadDone,
            label = t("options.removeDownload"),
            onClick = { offline.removeDownloads(listOf(song.id)) },
        )
    } else {
        ActionItem(
            icon = Icons.Rounded.Download,
            label = t("options.download"),
            onClick = { offline.download(listOf(song)) },
        )
    }
}

@Composable
fun AlbumMenuSheet(overlay: Overlay.AlbumMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val album = overlay.album
    val starred = rememberStarred(album.id, album.isStarred)
    val userQueueEmpty = rememberUserQueueEmpty()
    val pin = PinnedHomeItem(album.id, "album")
    val pinned = rememberPinned(pin)
    val settings by graph.settings.state.collectAsStateWithLifecycle()
    val trackCoverAlbumIds by graph.trackCovers.albumIds.collectAsStateWithLifecycle()
    val shuffleSkipAlbumIds by graph.shuffleExclusions.albumIds.collectAsStateWithLifecycle()

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = album.name,
                subtitle = album.artistLabel,
                art = CoverArt(album.coverArt ?: album.id),
            )
        },
    ) {
        ActionItem(
            icon = if (starred) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
            label = t(
                if (starred) "album.buttons.dislike" else "album.buttons.like",
                "name" to album.name,
            ),
            iconTint = if (starred) LikedColor else null,
            onClick = { graph.actions.setAlbumStarred(album.id, !starred) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistPlay,
            label = t("options.playNext"),
            onClick = { graph.actions.queueAlbum(album, next = true) },
        )
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistAdd,
            label = t("options.addLast"),
            enabled = !userQueueEmpty,
            onClick = { graph.actions.queueAlbum(album, next = false) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Add,
            label = t("options.playlist.add"),
            onClick = { controller.show(Overlay.AddToPlaylist(album.name, album = album)) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Download,
            label = t("options.downloadAlbum"),
            onClick = { graph.offline.downloadAlbum(album) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.PushPin,
            label = t(if (pinned) "options.unpin" else "options.pin"),
            onClick = { graph.actions.togglePin(pin) },
        )
        // Only means something while songs show their album's cover.
        if (settings.useAlbumCoverForSongs) {
            val useTrackCovers = album.id in trackCoverAlbumIds
            CheckActionItem(
                icon = Icons.Rounded.Image,
                label = t("options.alwaysUseTrackCovers"),
                checked = useTrackCovers,
                onToggle = { graph.trackCovers.set(album.id, !useTrackCovers) },
            )
        }
        val skipInShuffle = album.id in shuffleSkipAlbumIds
        CheckActionItem(
            icon = Icons.Rounded.Shuffle,
            label = t("options.skipInShuffle"),
            checked = skipInShuffle,
            onToggle = {
                graph.shuffleExclusions.set(
                    CoordinationShuffleExclusionKind.Album,
                    listOf(album.id),
                    !skipInShuffle,
                )
            },
        )
    }
}

@Composable
fun ArtistMenuSheet(overlay: Overlay.ArtistMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val artist = overlay.artist
    val starred = rememberStarred(artist.id, artist.isStarred)
    val userQueueEmpty = rememberUserQueueEmpty()

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = artist.name,
                subtitle = plural("artist.info.albumsCount", artist.albumCount),
                art = CoverArt(artist.coverArt ?: artist.id),
                kind = CoverKind.Artist,
            )
        },
    ) {
        ActionItem(
            icon = if (starred) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
            label = t(
                if (starred) "album.buttons.dislike" else "album.buttons.like",
                "name" to artist.name,
            ),
            iconTint = if (starred) LikedColor else null,
            onClick = { graph.actions.setArtistStarred(artist.id, !starred) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistPlay,
            label = t("options.playNext"),
            onClick = { graph.actions.queueArtist(artist, next = true) },
        )
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistAdd,
            label = t("options.addLast"),
            enabled = !userQueueEmpty,
            onClick = { graph.actions.queueArtist(artist, next = false) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Download,
            label = t("options.downloadArtist"),
            onClick = { graph.offline.downloadArtist(artist) },
        )
    }
}

@Composable
fun PlaylistMenuSheet(overlay: Overlay.PlaylistMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val strings = LocalStrings.current
    val playlist = overlay.playlist
    val userQueueEmpty = rememberUserQueueEmpty()
    val pin = PinnedHomeItem(playlist.id, "playlist")
    val pinned = rememberPinned(pin)
    val hasSongs = playlist.songCount > 0

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            val details = buildList {
                add(t("playlist.headline"))
                if (hasSongs) add(plural("playlist.songCount", playlist.songCount))
                if (playlist.duration > 0) {
                    add(
                        t(
                            "playlist.duration",
                            "duration" to strings.humanDuration(playlist.duration),
                        ),
                    )
                }
            }
            SheetHeader(
                title = playlist.name,
                subtitle = details.joinToString(" • "),
                art = CoverArt(playlist.coverArt?.takeIf { hasSongs || playlist.isFavorites }),
                kind = CoverKind.Playlist,
            )
        },
    ) {
        if (overlay.showPlay) {
            ActionItem(
                icon = Icons.Rounded.PlayArrow,
                label = t("options.play"),
                enabled = hasSongs,
                onClick = { graph.actions.playPlaylist(playlist) },
            )
        }
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistPlay,
            label = t("options.playNext"),
            enabled = hasSongs,
            onClick = { graph.actions.queuePlaylist(playlist, next = true) },
        )
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.PlaylistAdd,
            label = t("options.addLast"),
            enabled = hasSongs && !userQueueEmpty,
            onClick = { graph.actions.queuePlaylist(playlist, next = false) },
        )
        ActionDivider()
        ActionItem(
            icon = Icons.Rounded.Download,
            label = t("options.downloadPlaylist"),
            enabled = hasSongs,
            onClick = { graph.offline.downloadPlaylist(playlist) },
        )
        ActionItem(
            icon = Icons.Rounded.PushPin,
            label = t(if (pinned) "options.unpin" else "options.pin"),
            onClick = { graph.actions.togglePin(pin) },
        )
        if (playlist.isEditableBy(graph.session.credentials?.username)) {
            ActionDivider()
            ActionItem(
                icon = Icons.Rounded.Edit,
                label = t("options.playlist.edit"),
                onClick = { controller.show(Overlay.PlaylistForm(playlist)) },
            )
            ActionItem(
                icon = Icons.Rounded.Delete,
                label = t("options.playlist.delete"),
                destructive = true,
                onClick = { controller.show(Overlay.DeletePlaylist(playlist, overlay.onDeleted)) },
            )
        }
    }
}

@Composable
fun RadioMenuSheet(overlay: Overlay.RadioMenu, controller: OverlayController) {
    val radio = overlay.radio
    val uriHandler = LocalUriHandler.current

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = radio.name,
                subtitle = radio.streamUrl,
                icon = Icons.Rounded.Radio,
            )
        },
    ) {
        radio.homePageUrl?.takeIf { it.isNotBlank() }?.let { homePage ->
            ActionItem(
                icon = Icons.AutoMirrored.Rounded.OpenInNew,
                label = t("radios.table.homepage"),
                onClick = { runCatching { uriHandler.openUri(homePage) } },
            )
            ActionDivider()
        }
        ActionItem(
            icon = Icons.Rounded.Edit,
            label = t("radios.table.actions.edit"),
            onClick = { controller.show(Overlay.RadioForm(radio)) },
        )
        ActionItem(
            icon = Icons.Rounded.Delete,
            label = t("radios.table.actions.delete"),
            destructive = true,
            onClick = { controller.show(Overlay.DeleteRadio(radio)) },
        )
    }
}

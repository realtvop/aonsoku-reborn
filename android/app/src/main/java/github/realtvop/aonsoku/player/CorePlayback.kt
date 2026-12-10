package github.realtvop.aonsoku.player

import android.os.SystemClock
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.toQueueSong
import github.realtvop.aonsoku.plugins.audio.AudioCommand
import github.realtvop.aonsoku.plugins.audio.AudioPlaybackSnapshot
import github.realtvop.aonsoku.plugins.audio.AudioQueueSnapshot
import github.realtvop.aonsoku.plugins.audio.PlaybackPersistState
import github.realtvop.aonsoku.plugins.audio.QueueSong as NativeSong
import github.realtvop.aonsoku.plugins.audio.QueueSourceId as NativeSource
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Serializes UI, remote and handoff operations that span multiple core RPCs. */
internal class CorePlayback(
    private val client: suspend () -> CoreRpcClient,
    private val library: LibraryRepository,
    /** Whether a song of the album is queued with the album cover. */
    private val useAlbumCover: (albumId: String?) -> Boolean,
    private val rememberedSong: (String) -> Song?,
    private val leaveRadio: suspend () -> Unit,
) {
    private val commands = Mutex()

    suspend fun <T> withClient(action: suspend (CoreRpcClient) -> T): T =
        commands.withLock { action(client()) }

    suspend fun execute(command: AudioCommand) = withClient { rpc ->
        val playback = rpc.playback
        val queue = rpc.queue
        when (command) {
            AudioCommand.Play -> { leaveRadio(); playback.play(PlaybackPlayPayload(null)) }
            AudioCommand.Pause -> playback.pause()
            AudioCommand.TogglePlayPause -> { leaveRadio(); playback.togglePlayPause() }
            AudioCommand.Stop -> playback.stop()
            AudioCommand.Next -> { leaveRadio(); playback.next() }
            AudioCommand.Previous -> { leaveRadio(); playback.previous() }
            is AudioCommand.Seek -> playback.seek(PlaybackSeekPayload(command.positionSeconds))
            is AudioCommand.SetVolume -> error("Local volume is handled by the audio service")
            is AudioCommand.SetShuffle -> queue.setShuffle(QueueSetShufflePayload(command.enabled))
            is AudioCommand.SetRepeat -> queue.setLoopState(QueueSetLoopStatePayload(loopMode(command.mode)))
            is AudioCommand.SetSleepTimer -> playback.setSleepTimer(PlaybackSetSleepTimerPayload(
                if (command.mode == "endOfTrack") SleepTimerInput.EndOfTrack else SleepTimerInput.Duration(
                    (command.seconds * 1000).toLong(),
                ),
            ))
            AudioCommand.CancelSleepTimer -> playback.clearSleepTimer()
            is AudioCommand.SetContextQueue -> {
                val songs = command.songs.let { nativeSongs(it) }
                leaveRadio()
                // The core starts the queue at the selected song: play where it put it.
                val started = queue.setContextQueue(QueueSetContextQueuePayload(
                    currentIndex = command.currentIndex.toLong(), songs = songs,
                    sourceId = command.sourceId?.toCore(), sourceName = command.sourceName,
                    repeatMode = command.repeatMode?.let(::loopMode),
                ))
                playback.playAtIndex(PlaybackPlayAtIndexPayload(started.state.contextQueue.currentIndex, command.startTime))
            }
            is AudioCommand.UpdateContextQueue -> queue.updateContextQueue(QueueUpdateContextQueuePayload(
                command.currentIndex.toLong(), command.songs.let { nativeSongs(it) },
            ))
            is AudioCommand.ReorderContextQueue -> queue.reorderContextQueue(QueueReorderContextQueuePayload(
                command.fromIndex.toLong(), command.toIndex.toLong(),
            ))
            is AudioCommand.ReorderUserQueue -> queue.reorderUserQueue(QueueReorderUserQueuePayload(
                command.fromIndex.toLong(), command.toIndex.toLong(),
            ))
            is AudioCommand.AddToUserQueue -> queue.addToUserQueue(QueueAddToUserQueuePayload(
                if (command.position == "next") QueueAddToUserQueuePayloadPosition.Next else QueueAddToUserQueuePayloadPosition.Last,
                command.songs.let { nativeSongs(it) },
            ))
            is AudioCommand.RemoveFromUserQueue -> queue.removeFromUserQueue(QueueRemoveFromUserQueuePayload(
                command.indices.map(Int::toLong),
            ))
            AudioCommand.ClearUserQueue -> {
                val state = queue.getState()
                val indices = state.userQueue.indices.drop(if (state.isInUserQueue) 1 else 0)
                queue.removeFromUserQueue(QueueRemoveFromUserQueuePayload(indices.map(Int::toLong)))
            }
            is AudioCommand.PlayAtIndex -> {
                leaveRadio()
                playback.playAtIndex(PlaybackPlayAtIndexPayload(command.index.toLong(), command.startTime,
                    PlaybackPlayAtIndexPayloadTier.Context))
            }
            is AudioCommand.PlayUserQueueAt -> {
                leaveRadio()
                playback.playAtIndex(PlaybackPlayAtIndexPayload(command.index.toLong(), tier = PlaybackPlayAtIndexPayloadTier.User))
            }
            AudioCommand.ClearPlayback -> { leaveRadio(); playback.clear() }
            else -> error("Unsupported core playback command: ${command.javaClass.simpleName}")
        }
        Unit
    }

    suspend fun restore(legacy: PlaybackPersistState?, replayGain: ReplayGainSettings): Boolean = withClient { rpc ->
        val restored = rpc.playback.restorePersistedState()
        rpc.playback.setReplayGainConfig(replayGain)
        if (legacy != null && restored.currentSong == null && legacy.sourceId?.type != "radio" &&
            (legacy.contextSongs.isNotEmpty() || legacy.userQueue.isNotEmpty())
        ) {
            rpc.playback.importLegacyQueue(PlaybackImportLegacyQueuePayload(
                legacy.currentTime.coerceAtLeast(0.0),
                QueueExportHandoffStateSuccess(
                    QueueAddToUserQueueSuccessStateContextQueue(
                        legacy.currentIndex.toLong(), legacy.contextSongs.let { nativeSongs(it) }, legacy.sourceId?.toCore(), legacy.sourceName,
                    ),
                    legacy.isInUserQueue, legacy.isShuffleActive, loopMode(legacy.loopState),
                    legacy.originalContextSongs.let { nativeSongs(it) }, legacy.originalUserSongs.let { nativeSongs(it) },
                    legacy.playedUserQueueHistory.let { nativeSongs(it) }, legacy.shuffleHistory,
                    legacy.shuffleStartHistory, legacy.userQueue.let { nativeSongs(it) },
                ),
            ))
        }
        legacy != null
    }

    suspend fun songs(snapshot: PlaybackSnapshot): List<QueueSong> =
        songs((listOf(snapshot.songId) + snapshot.contextQueue + snapshot.userQueue + snapshot.restorePrevious).distinct())

    private suspend fun songs(ids: List<String>): List<QueueSong> {
        val uniqueIds = ids.distinct()
        val local = library.localSongsByIds(uniqueIds.filter { rememberedSong(it) == null })
        val metadataById = uniqueIds.associateWith { id ->
            val metadata = rememberedSong(id) ?: local[id] ?: library.knownSong(id) ?: error("Song unavailable: $id")
            metadata.toQueueSong(useAlbumCover(metadata.albumId)).toCore(metadata.replayGain?.let {
                QueueSongReplayGain(it.albumGain, it.albumPeak, it.trackGain, it.trackPeak)
            })
        }
        return ids.map(metadataById::getValue)
    }

    /**
     * Appends [songs] to the context queue, keeping the current song: a
     * Companion station refilling itself. Nothing happens to an empty queue.
     */
    suspend fun appendToContext(songs: List<NativeSong>) = withClient { rpc ->
        val context = rpc.queue.getState().contextQueue
        if (context.songs.isEmpty() || songs.isEmpty()) return@withClient
        rpc.queue.updateContextQueue(QueueUpdateContextQueuePayload(context.currentIndex, context.songs + nativeSongs(songs)))
    }

    private suspend fun nativeSongs(songs: List<NativeSong>): List<QueueSong> {
        if (songs.isEmpty()) return emptyList()
        // Companion previews are no library songs: they are never looked up.
        val unknown = songs.map { it.id }.filter { rememberedSong(it) == null && !CompanionPreviewIds.isPreviewId(it) }
        val metadata = library.localSongsByIds(unknown.toSet())
        return songs.map { song ->
            song.toCore((rememberedSong(song.id) ?: metadata[song.id])?.replayGain?.let {
                QueueSongReplayGain(it.albumGain, it.albumPeak, it.trackGain, it.trackPeak)
            })
        }
    }

    suspend fun remote(command: RemoteCommand) = withClient { rpc ->
        val playback = rpc.playback
        val queue = rpc.queue
        suspend fun select(songs: List<QueueSong>, index: Long, shuffle: Boolean = false, source: QueueSourceId? = null) {
            require(index in 0 until songs.size.toLong())
            leaveRadio()
            val started = queue.setContextQueue(QueueSetContextQueuePayload(currentIndex = index, songs = songs, sourceId = source))
            playback.playAtIndex(PlaybackPlayAtIndexPayload(started.state.contextQueue.currentIndex))
            if (shuffle) queue.setShuffle(QueueSetShufflePayload(true))
        }
        val state = queue.getState()
        val context = state.contextQueue
        val firstUser = if (state.isInUserQueue) 1 else 0
        when (command) {
            RemoteCommand.Play -> { leaveRadio(); playback.play(PlaybackPlayPayload(null)) }
            RemoteCommand.Pause -> playback.pause()
            RemoteCommand.TogglePlayPause -> { leaveRadio(); playback.togglePlayPause() }
            RemoteCommand.Next -> { leaveRadio(); playback.next() }
            RemoteCommand.Previous -> { leaveRadio(); playback.previous() }
            is RemoteCommand.Seek -> playback.seek(PlaybackSeekPayload(command.seconds))
            is RemoteCommand.SetVolume -> playback.setVolume(PlaybackSetVolumePayload(command.volume))
            is RemoteCommand.SetShuffle -> queue.setShuffle(QueueSetShufflePayload(command.enabled))
            is RemoteCommand.SetRepeat -> queue.setLoopState(QueueSetLoopStatePayload(loopMode(command.mode.name)))
            RemoteCommand.ToggleLike -> {
                val id = requireNotNull(state.currentSongId)
                val song = library.knownSong(id) ?: error("Song unavailable: $id")
                library.setSongStarred(song, !song.isStarred)
            }
            is RemoteCommand.PlaySong -> select(songs(listOf(command.songId)), 0)
            is RemoteCommand.PlayAlbum -> select(nativeSongs(library.albumSongs(command.albumId).songs.map { it.toQueueSong(useAlbumCover(it.albumId)) }),
                command.index ?: 0, command.shuffle == true, QueueSourceId.Album(command.albumId))
            is RemoteCommand.PlayPlaylist -> select(nativeSongs(library.playlistSongs(command.playlistId).map { it.toQueueSong(useAlbumCover(it.albumId)) }),
                command.index ?: 0, command.shuffle == true, QueueSourceId.Playlist(command.playlistId))
            is RemoteCommand.PlayAtIndex -> {
                val contextIds = context.songs.map { it.id }
                val userIds = state.userQueue.map { it.id }
                val index = command.index
                when {
                    command.songIds == contextIds -> {
                        leaveRadio()
                        playback.playAtIndex(PlaybackPlayAtIndexPayload(index, tier = PlaybackPlayAtIndexPayloadTier.Context))
                    }
                    command.songIds == userIds.drop(firstUser) || command.songIds == contextIds + userIds -> {
                        leaveRadio()
                        val userIndex = if (command.songIds == userIds.drop(firstUser)) index + firstUser else index - contextIds.size
                        playback.playAtIndex(PlaybackPlayAtIndexPayload(userIndex, tier = PlaybackPlayAtIndexPayloadTier.User))
                    }
                    else -> select(songs(command.songIds), index)
                }
            }
            is RemoteCommand.AddToQueueNext -> queue.addToUserQueue(QueueAddToUserQueuePayload(
                QueueAddToUserQueuePayloadPosition.Next, songs(command.songIds),
            ))
            is RemoteCommand.AddToQueueLast -> queue.addToUserQueue(QueueAddToUserQueuePayload(
                QueueAddToUserQueuePayloadPosition.Last, songs(command.songIds),
            ))
            is RemoteCommand.RemoveFromQueue -> {
                val ids = command.songIds.toSet()
                val user = state.userQueue.indices.drop(firstUser).filter { state.userQueue[it].id in ids }
                if (user.isNotEmpty()) queue.removeFromUserQueue(QueueRemoveFromUserQueuePayload(user.map(Int::toLong)))
                val kept = context.songs.withIndex().filter { it.index.toLong() == context.currentIndex || it.value.id !in ids }
                queue.updateContextQueue(QueueUpdateContextQueuePayload(
                    kept.indexOfFirst { it.index.toLong() == context.currentIndex }.coerceAtLeast(0).toLong(), kept.map { it.value },
                ))
            }
            is RemoteCommand.ReorderQueue -> {
                val first = context.currentIndex + 1
                val boundary = first + state.userQueue.size - firstUser
                val from = command.from
                val to = command.to
                when {
                    from in first until boundary && to in first until boundary ->
                        queue.reorderUserQueue(QueueReorderUserQueuePayload(from - first + firstUser, to - first + firstUser))
                    from >= boundary && to >= boundary ->
                        queue.reorderContextQueue(QueueReorderContextQueuePayload(from - boundary + first, to - boundary + first))
                    from in 0 until first && to in 0 until first ->
                        queue.reorderContextQueue(QueueReorderContextQueuePayload(from, to))
                    else -> error("Queue entries belong to different tiers")
                }
            }
            RemoteCommand.ClearQueue -> {
                if (state.isInUserQueue && state.userQueue.isNotEmpty()) {
                    queue.setContextQueue(QueueSetContextQueuePayload(currentIndex = 0, songs = state.userQueue.take(1)))
                } else {
                    queue.removeFromUserQueue(QueueRemoveFromUserQueuePayload(state.userQueue.indices.map(Int::toLong)))
                    val retained = context.songs.take((context.currentIndex + 1).toInt())
                    if (retained.isNotEmpty()) queue.updateContextQueue(QueueUpdateContextQueuePayload(context.currentIndex, retained))
                }
            }
        }
        Unit
    }
}

internal fun loopMode(value: String): QueueAddToUserQueueSuccessStateLoopState =
    QueueAddToUserQueueSuccessStateLoopState.entries.firstOrNull { it.name.equals(value, true) }
        ?: QueueAddToUserQueueSuccessStateLoopState.Off

private fun NativeSong.toCore(gain: QueueSongReplayGain?) = QueueSong(
    album, albumId, artist, artistId, coverArtId = coverArtId, duration = duration.takeIf { it.isFinite() } ?: 0.0,
    id = id, replayGain = gain, streamUrl = "aonsoku-media://stream", title = title,
)

private fun NativeSource.toCore(): QueueSourceId? = when (type) {
    "album" -> QueueSourceId.Album(id)
    "playlist" -> QueueSourceId.Playlist(id)
    "artist" -> QueueSourceId.Artist(id)
    "genre" -> QueueSourceId.Genre(id)
    else -> null
}

internal fun QueueSong.toNative() = NativeSong(id, title, artist, artistId, album, albumId, duration, coverArtId, streamUrl, null)

internal fun QueueAddToUserQueueSuccessState.toNative(): AudioQueueSnapshot {
    val context = contextQueue
    val source = when (val id = context.sourceId) {
        is QueueSourceId.Album -> NativeSource("album", id.id)
        is QueueSourceId.Playlist -> NativeSource("playlist", id.id)
        is QueueSourceId.Artist -> NativeSource("artist", id.id)
        is QueueSourceId.Genre -> NativeSource("genre", id.id)
        is QueueSourceId.Radio -> NativeSource("radio", id.id)
        null -> null
    }
    val current = if (isInUserQueue) userQueue.firstOrNull() else context.songs.getOrNull(context.currentIndex.toInt())
    return AudioQueueSnapshot(
        context.songs.map(QueueSong::toNative), context.currentIndex.toInt(), source, context.sourceName,
        userQueue.map(QueueSong::toNative), isInUserQueue, playedUserQueueHistory.map(QueueSong::toNative),
        isShuffleActive, loopState.name.lowercase(), current?.takeIf { it.id == currentSongId }?.toNative(),
    )
}

internal fun PlaybackState.toNative(): AudioPlaybackSnapshot {
    val playing = status == PlaybackStateStatus.Playing
    val buffering = status == PlaybackStateStatus.Buffering || status == PlaybackStateStatus.Loading
    val position = clockAnchor?.let { anchor ->
        val age = (SystemClock.elapsedRealtime() - (anchor.anchorMonotonicMs.toLongOrNull() ?: 0L)).coerceAtLeast(0)
        anchor.baseTimeSec + if (playing && anchor.isPlaying) (age - anchor.outputLatencyMs) * anchor.rate / 1000 else 0.0
    } ?: positionSec
    return AudioPlaybackSnapshot(
        state = status.name.lowercase(), songId = currentSong?.id,
        currentTimeSeconds = position.coerceIn(0.0, durationSec.takeIf { it > 0 } ?: Double.MAX_VALUE),
        durationSeconds = durationSec, bufferedTimeSeconds = bufferedSec, isPlaying = playing,
        isBuffering = buffering, playWhenReady = playing || status == PlaybackStateStatus.Buffering, volume = volume,
    )
}

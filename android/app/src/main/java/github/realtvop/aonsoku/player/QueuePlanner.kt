package github.realtvop.aonsoku.player

import kotlin.random.Random
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID

/**
 * Pure arithmetic the player controller needs before it talks to the core.
 * The queue itself, its shuffle order and its history belong to the core
 * queue RPCs; this only picks where a shuffled start begins and decides
 * whether starting something new must ask first.
 */
object QueuePlanner {
    /**
     * Random start for a shuffled list that avoids recently used starts. Only
     * songs that are not [isSkipped] can start, unless every song is.
     */
    fun pickStartIndex(
        songs: List<QueueSong>,
        startHistory: List<String>,
        isSkipped: (QueueSong) -> Boolean = { false },
    ): Int {
        if (songs.isEmpty()) return 0
        val candidates = songs.indices.filterNot { isSkipped(songs[it]) }.ifEmpty { songs.indices.toList() }
        val recent = startHistory.toSet()
        repeat(minOf(candidates.size, startHistory.size + 10)) {
            val index = candidates[Random.nextInt(candidates.size)]
            if (songs[index].id !in recent) return index
        }
        return candidates.firstOrNull { songs[it].id !in recent } ?: candidates[Random.nextInt(candidates.size)]
    }

    /**
     * Whether a shuffle of a list started from [source] leaves out the songs
     * marked "skip when shuffling" (the core's `shuffleSkipApplies`): never
     * for an album or radio, for a playlist only with [skipInPlaylists], and
     * always for anything else, Favorite Songs (a null source) included.
     */
    fun shuffleSkipApplies(source: QueueSource?, skipInPlaylists: Boolean): Boolean = when (source?.type) {
        "album", "radio" -> false
        "playlist" -> skipInPlaylists || source.id == FAVORITES_PLAYLIST_ID
        else -> true
    }

    fun pushStartHistory(history: List<String>, id: String, queueSize: Int): List<String> =
        (history.filter { it != id } + id).takeLast(maxOf(10, minOf(queueSize / 4, 50)))

    /**
     * Starting something new asks first when it would discard songs the user
     * queued manually. The song playing from the user queue does not count.
     */
    fun shouldConfirmReplacement(
        isPlaying: Boolean,
        userQueueSize: Int,
        isInUserQueue: Boolean,
    ): Boolean {
        val remaining = userQueueSize - if (isInUserQueue) 1 else 0
        return isPlaying && remaining > 0
    }

    /**
     * Songs to enqueue when the user picks "play after this song" instead. A
     * shuffle leaves out the songs that are [isSkipped], unless every song is.
     */
    fun replacementPlayNext(
        songs: List<QueueSong>,
        index: Int,
        shuffle: Boolean,
        isSkipped: (QueueSong) -> Boolean = { false },
    ): List<QueueSong> {
        if (songs.isEmpty()) return emptyList()
        if (shuffle) return songs.filterNot(isSkipped).ifEmpty { songs }.shuffled()
        return songs.drop(index.coerceIn(0, songs.lastIndex))
    }

    /**
     * Result of removing the context song at [removedIndex]: the new list and
     * the index of the current song in it, or null when the last song would
     * be removed.
     */
    fun removeFromContext(
        songs: List<QueueSong>,
        currentIndex: Int,
        isInUserQueue: Boolean,
        removedIndex: Int,
    ): Pair<List<QueueSong>, Int>? {
        if (removedIndex !in songs.indices) return null
        val remaining = songs.toMutableList().apply { removeAt(removedIndex) }
        if (remaining.isEmpty()) return null
        val nextIndex = when {
            isInUserQueue -> currentIndex - if (removedIndex <= currentIndex) 1 else 0
            removedIndex < currentIndex -> currentIndex - 1
            removedIndex == currentIndex -> minOf(currentIndex, remaining.lastIndex)
            else -> currentIndex
        }
        return remaining to nextIndex.coerceAtLeast(0)
    }
}

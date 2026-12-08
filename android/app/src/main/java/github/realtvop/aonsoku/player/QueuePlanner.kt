package github.realtvop.aonsoku.player

import kotlin.random.Random
import github.realtvop.aonsoku.plugins.audio.QueueSong

/**
 * Pure arithmetic the player controller needs before it talks to the core.
 * The queue itself, its shuffle order and its history belong to the core
 * queue RPCs; this only picks where a shuffled start begins and decides
 * whether starting something new must ask first.
 */
object QueuePlanner {
    /** Random start for a shuffled list that avoids recently used starts. */
    fun pickStartIndex(songs: List<QueueSong>, startHistory: List<String>): Int {
        val count = songs.size
        if (count <= 0) return 0
        val recent = startHistory.toSet()
        repeat(minOf(count, startHistory.size + 10)) {
            val index = Random.nextInt(count)
            if (songs[index].id !in recent) return index
        }
        return songs.indexOfFirst { it.id !in recent }.takeIf { it >= 0 } ?: Random.nextInt(count)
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

    /** Songs to enqueue when the user picks "play after this song" instead. */
    fun replacementPlayNext(songs: List<QueueSong>, index: Int, shuffle: Boolean): List<QueueSong> {
        if (songs.isEmpty()) return emptyList()
        if (shuffle) return songs.shuffled()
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

import type { PlaybackSnapshot } from "../coordination/models.ts";
import type { HandoffQueueState, QueueSong, QueueSourceId } from "../queue/models.ts";
import { PlaybackError, type PlaybackEpisodeRecord } from "./models.ts";
import { playbackSong } from "./persistence.ts";

function decodeSourceId(source: string | null): QueueSourceId | null {
  if (!source) return null;
  const separator = source.indexOf(":");
  const type = source.slice(0, separator);
  const id = source.slice(separator + 1);
  switch (type) {
    case "album":
    case "playlist":
    case "artist":
    case "genre":
    case "radio":
      return id ? { _tag: type, id } : null;
    default:
      return null;
  }
}

export function decodeHandoff(snapshot: PlaybackSnapshot, songs: readonly QueueSong[]) {
  const byId = new Map(songs.map((song) => [song.id, playbackSong(song)]));
  const resolve = (id: string) => {
    const song = byId.get(id);
    if (!song || !id.trim() || id.includes("\0")) {
      throw new PlaybackError({ kind: "invalidInput" });
    }
    return song;
  };
  const song = resolve(snapshot.songId);
  const context = snapshot.contextQueue.map(resolve);
  const user = snapshot.userQueue.map(resolve);
  if (!context.length && !snapshot.inUserQueue) context.push(song);
  const index = snapshot.contextIndex ??
    (snapshot.inUserQueue ? 0 : context.findIndex(({ id }) => id === song.id));
  if (
    !Number.isSafeInteger(index) || index < 0 || index >= Math.max(1, context.length) ||
    (snapshot.inUserQueue ? user[0]?.id : context[index]?.id) !== song.id ||
    !snapshot.logicalPlaybackSessionId
  ) {
    throw new PlaybackError({ kind: "invalidInput" });
  }
  const queue: HandoffQueueState = {
    contextQueue: {
      songs: context,
      currentIndex: index,
      sourceId: decodeSourceId(snapshot.sourceId),
      sourceName: snapshot.sourceName,
    },
    userQueue: user,
    originalContextSongs: context,
    originalUserSongs: user,
    shuffleHistory: [],
    shuffleStartHistory: [],
    playedUserQueueHistory: snapshot.restorePrevious.map(resolve),
    isInUserQueue: snapshot.inUserQueue,
    isShuffleActive: snapshot.shuffle,
    loopState: snapshot.repeat,
  };
  return { queue, song };
}

export function handoffEpisode(snapshot: PlaybackSnapshot, nowMs: number): PlaybackEpisodeRecord {
  const elapsedMs = Math.min(nowMs, Math.max(0, snapshot.accumulatedPlaySeconds) * 1000);
  return {
    id: snapshot.logicalPlaybackSessionId,
    startedAtMs: String(Math.trunc(nowMs - elapsedMs)),
    accumulatedPlaySeconds: snapshot.accumulatedPlaySeconds,
    historyWritten: snapshot.historyWritten,
    nowPlayingSent: snapshot.nowPlayingSent,
    scrobbleSent: snapshot.scrobbleSent,
  };
}

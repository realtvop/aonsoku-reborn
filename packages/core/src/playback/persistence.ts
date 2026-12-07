import { Effect, Schema } from "effect";
import { CoreSqlClient, statement } from "../library/sql-client.ts";
import type { HandoffQueueState, QueueSong } from "../queue/models.ts";
import { currentSongOf } from "../queue/queue-engine.ts";
import type { AccountScope } from "../session/account.ts";
import { migratePlaybackSchema } from "./migrations.ts";
import { isPlaybackTimestamp, PlaybackError, PlaybackPersistRecord } from "./models.ts";
import { sanitizePlaybackSeconds } from "./timing.ts";

export const playbackAccountKey = "primaryServerUrl = ? AND username = ?";

export function playbackStorage<A, R>(effect: Effect.Effect<A, unknown, R>) {
  return Effect.mapError(effect, () => new PlaybackError({ kind: "storage" }));
}

export function playbackSong(song: QueueSong): QueueSong {
  // URLs and extraJson can contain signed credentials or platform-private metadata.
  const { id, title, artist, artistId, album, albumId, duration, coverArtId, replayGain } = song;
  return {
    id, title, artist, artistId, album, albumId, coverArtId, streamUrl: "",
    duration: sanitizePlaybackSeconds(duration),
    replayGain: replayGain && {
      trackGain: finiteTag(replayGain.trackGain),
      trackPeak: finiteTag(replayGain.trackPeak),
      albumGain: finiteTag(replayGain.albumGain),
      albumPeak: finiteTag(replayGain.albumPeak),
    },
  };
}

function finiteTag(value: number | null | undefined) {
  return typeof value === "number" && !Number.isFinite(value) ? null : value;
}

export function queueForPlayback(queue: HandoffQueueState, song: QueueSong | null): HandoffQueueState {
  if (!song || currentSongOf(queue)?.id === song.id) return queue;
  // Queue RPCs can select another song while the host is still playing this one.
  // Anchor exported and persisted queues to the audio the listener is hearing.
  const context = queue.contextQueue;
  const index = context.songs.findIndex(({ id }) => id === song.id);
  if (index >= 0) {
    return { ...queue, isInUserQueue: false, contextQueue: { ...context, currentIndex: index } };
  }
  return { ...queue, isInUserQueue: true, userQueue: [song, ...queue.userQueue] };
}

function playbackQueue(queue: HandoffQueueState): HandoffQueueState {
  return {
    ...queue,
    contextQueue: { ...queue.contextQueue, songs: queue.contextQueue.songs.map(playbackSong) },
    userQueue: queue.userQueue.map(playbackSong),
    originalContextSongs: queue.originalContextSongs.map(playbackSong),
    originalUserSongs: queue.originalUserSongs.map(playbackSong),
    playedUserQueueHistory: queue.playedUserQueueHistory.map(playbackSong),
  };
}

const decodeRecord = Schema.decodeUnknownSync(PlaybackPersistRecord);
const recordRow = Schema.Struct({ recordJson: Schema.String });

export function playbackPersistence(sql: CoreSqlClient["Service"], owner: AccountScope) {
  const key = [owner.primaryServerUrl, owner.username] as const;
  return {
    migrate: playbackStorage(migratePlaybackSchema.pipe(Effect.provideService(CoreSqlClient, sql))),
    restore: playbackStorage(sql.query(
      statement(`SELECT recordJson FROM playback_persisted_state WHERE ${playbackAccountKey}`, ...key),
      recordRow,
    ).pipe(Effect.flatMap(([row]) => Effect.try(() => {
      if (!row) return null;
      const record = decodeRecord(JSON.parse(row.recordJson));
      if (!isPlaybackTimestamp(record.savedAtMs) ||
          (record.episode && !isPlaybackTimestamp(record.episode.startedAtMs))) {
        throw new Error("Invalid playback timestamp");
      }
      return record;
    })))),
    clear: playbackStorage(Effect.asVoid(sql.execute(
      statement(`DELETE FROM playback_persisted_state WHERE ${playbackAccountKey}`, ...key),
    ))),
    save: (record: PlaybackPersistRecord) => {
      const json = JSON.stringify({
        ...record,
        queue: playbackQueue(record.queue),
        currentSong: record.currentSong && playbackSong(record.currentSong),
      } satisfies PlaybackPersistRecord);
      return playbackStorage(Effect.asVoid(sql.transaction([
        statement(`INSERT OR IGNORE INTO playback_persisted_state
          (primaryServerUrl, username, recordJson) VALUES (?, ?, ?)`, ...key, json),
        statement(`UPDATE playback_persisted_state SET recordJson = ? WHERE ${playbackAccountKey}`, json, ...key),
      ])));
    },
  };
}

export function erasePlaybackAccount(owner: AccountScope) {
  return Effect.gen(function* () {
    const sql = yield* CoreSqlClient;
    yield* migratePlaybackSchema;
    const key = [owner.primaryServerUrl, owner.username] as const;
    yield* sql.transaction([
      statement(`DELETE FROM playback_persisted_state WHERE ${playbackAccountKey}`, ...key),
      statement(`DELETE FROM playback_scrobble_queue WHERE ${playbackAccountKey}`, ...key),
    ]);
  });
}

import { Clock, Effect, Schema, Semaphore } from "effect";
import { type CoreSqlClient, statement } from "../library/sql-client.ts";
import type { AccountScope } from "../session/account.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { isPlaybackTimestamp, type PlaybackEpisodeRecord, PlaybackError } from "./models.ts";
import { playbackAccountKey, playbackStorage } from "./persistence.ts";

const rowSchema = Schema.Struct({
  episodeId: Schema.String,
  songId: Schema.String,
  startedAtMs: Schema.String,
});

export function playbackId() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export class PlaybackEpisode {
  private segmentStart: bigint | null = null;
  private playedSeconds: number;
  nowPlayingSent: boolean;
  scrobbleSent: boolean;

  constructor(readonly songId: string, private readonly record: PlaybackEpisodeRecord) {
    this.playedSeconds = Math.max(0, record.accumulatedPlaySeconds);
    this.nowPlayingSent = record.nowPlayingSent;
    this.scrobbleSent = record.scrobbleSent;
  }

  get id() {
    return this.record.id;
  }

  setPlaying(playing: boolean, now: bigint) {
    if (playing) {
      this.segmentStart ??= now;
    } else {
      this.playedSeconds = this.total(now);
      this.segmentStart = null;
    }
  }

  snapshot(now: bigint): PlaybackEpisodeRecord {
    return {
      ...this.record,
      accumulatedPlaySeconds: this.total(now),
      nowPlayingSent: this.nowPlayingSent,
      scrobbleSent: this.scrobbleSent,
    };
  }

  private total(now: bigint) {
    const elapsed = this.segmentStart === null ? 0 : Number(now - this.segmentStart) / 1e9;
    return this.playedSeconds + Math.max(0, elapsed);
  }
}

export function makeScrobbleQueue(
  sql: CoreSqlClient["Service"],
  owner: AccountScope,
  subsonic: SubsonicService["Service"],
) {
  return Effect.gen(function* () {
    const gate = yield* Semaphore.make(1);
    const key = [owner.primaryServerUrl, owner.username] as const;
    const pendingWrites = new Map<string, typeof rowSchema.Type>();

    const writePending = Effect.gen(function* () {
      for (const { episodeId, songId, startedAtMs } of pendingWrites.values()) {
        const time = BigInt(startedAtMs);
        yield* playbackStorage(sql.transaction([
          statement(`INSERT OR IGNORE INTO playback_scrobble_queue
            (primaryServerUrl, username, episodeId, songId, startedAtMs) VALUES (?, ?, ?, ?, ?)`,
            ...key, episodeId, songId, time),
          statement(`UPDATE playback_scrobble_queue SET songId = ?, startedAtMs = ?
            WHERE ${playbackAccountKey} AND episodeId = ?`, songId, time, ...key, episodeId),
        ]));
        pendingWrites.delete(episodeId);
      }
    }).pipe(gate.withPermit);

    return {
      finish: (episode: PlaybackEpisode, durationSec: number) => Effect.gen(function* () {
        const now = yield* Clock.monotonicTimeNanos;
        episode.setPlaying(false, now);
        const record = episode.snapshot(now);
        const threshold = durationSec > 0 ? Math.min(durationSec * 0.5, 240) : 240;
        if (!record.scrobbleSent && record.accumulatedPlaySeconds >= threshold) {
          pendingWrites.set(record.id, {
            episodeId: record.id, songId: episode.songId, startedAtMs: record.startedAtMs,
          });
          episode.scrobbleSent = true;
        }
        yield* writePending;
      }),
      sendNowPlaying: (songId: string) => Clock.currentTimeMillis.pipe(
        Effect.flatMap((timeMs) => subsonic.scrobble({ songId, timeMs, submission: false })),
      ),
      flush: (online: () => boolean) => Effect.gen(function* () {
        yield* writePending;
        while (online()) {
          const entries = yield* playbackStorage(sql.query(
            statement(`SELECT episodeId, songId, CAST(startedAtMs AS TEXT) AS startedAtMs
              FROM playback_scrobble_queue WHERE ${playbackAccountKey} ORDER BY rowid LIMIT 64`, ...key),
            rowSchema,
          ));
          if (!entries.length) return;
          for (const entry of entries) {
            if (!online()) return;
            const timeMs = Number(entry.startedAtMs);
            if (!isPlaybackTimestamp(entry.startedAtMs) || !Number.isSafeInteger(timeMs)) {
              return yield* new PlaybackError({ kind: "storage" });
            }
            yield* Effect.uninterruptibleMask((restore) =>
              restore(subsonic.scrobble({ songId: entry.songId, timeMs, submission: true })).pipe(
                Effect.andThen(playbackStorage(sql.execute(statement(
                  `DELETE FROM playback_scrobble_queue WHERE ${playbackAccountKey} AND episodeId = ?`,
                  ...key, entry.episodeId,
                )))),
              ),
            );
          }
        }
      }),
    };
  });
}

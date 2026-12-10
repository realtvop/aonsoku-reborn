import { Clock, Effect, Schema, Semaphore } from "effect";
import { isCompanionPreviewId } from "../companion/preview-song.ts";
import { type CoreSqlClient, statement } from "../library/sql-client.ts";
import type { AccountScope } from "../session/account.ts";
import type { SubsonicError } from "../subsonic/models.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { isPlaybackTimestamp, type PlaybackEpisodeRecord, PlaybackError } from "./models.ts";
import { playbackAccountKey, playbackStorage } from "./persistence.ts";
import { meetsScrobbleThreshold, PlaybackTimeTracker } from "./timing.ts";

const rowSchema = Schema.Struct({
  episodeId: Schema.String,
  songId: Schema.String,
  startedAtMs: Schema.String,
  attempts: Schema.Int,
});
const outcomeRow = Schema.Struct({ outcome: Schema.String });

type Outcome = NonNullable<PlaybackEpisodeRecord["nowPlayingOutcome"]>;

function failedDelivery({ kind, code }: SubsonicError): Outcome {
  if (kind === "connection" || kind === "loginRequired" || kind === "approvalRequired" ||
    (kind === "http" && code === 429)) return "pending";
  if (kind === "timeout" || kind === "network" || kind === "transport" ||
    kind === "invalidResponse" || kind === "storage" ||
    (kind === "http" && (code === 408 || (code ?? 0) >= 500))) return "uncertain";
  return "rejected";
}

export function playbackId() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export class PlaybackEpisode {
  private readonly time: PlaybackTimeTracker<bigint>;
  nowPlayingOutcome: Outcome;
  scrobbleSent: boolean;
  ownership: NonNullable<PlaybackEpisodeRecord["ownership"]>;

  constructor(readonly songId: string, private readonly record: PlaybackEpisodeRecord) {
    this.time = new PlaybackTimeTracker(
      (start, now) => Number(now - start) / 1e9,
      record.accumulatedPlaySeconds,
    );
    // A preview's now playing is settled as never sent, so nothing retries it.
    this.nowPlayingOutcome = record.nowPlayingSent ? "acknowledged"
      : !this.reported ? "rejected" : record.nowPlayingOutcome ?? "pending";
    this.scrobbleSent = record.scrobbleSent;
    this.ownership = record.ownership ?? "local";
  }

  get id() {
    return this.record.id;
  }

  /** Companion previews stay on the device: no now playing, no scrobble. */
  get reported() {
    return !isCompanionPreviewId(this.songId);
  }

  setPlaying(playing: boolean, now: bigint) {
    this.time.setPlaying(playing, now);
  }

  snapshot(now: bigint): PlaybackEpisodeRecord {
    return {
      ...this.record,
      accumulatedPlaySeconds: this.time.total(now),
      nowPlayingSent: this.nowPlayingOutcome === "acknowledged",
      nowPlayingOutcome: this.nowPlayingOutcome,
      scrobbleSent: this.scrobbleSent,
      ownership: this.ownership,
    };
  }
}

export function makeScrobbleQueue(
  sql: CoreSqlClient["Service"],
  owner: AccountScope,
  subsonic: SubsonicService["Service"],
) {
  return Effect.gen(function* () {
    const gate = yield* Semaphore.make(1);
    const flushing = yield* Semaphore.make(1);
    const key = [owner.primaryServerUrl, owner.username] as const;
    const episodeKey = `${playbackAccountKey} AND episodeId = ?`;
    const pendingWrites = new Map<string, { episode: PlaybackEpisode; startedAtMs: string }>();

    const outcomeOf = (id: string) => playbackStorage(sql.query(
      statement(`SELECT outcome FROM playback_scrobble_queue WHERE ${episodeKey}`, ...key, id),
      outcomeRow,
    )).pipe(Effect.map(([row]) => row?.outcome));

    const writePending = Effect.gen(function* () {
      for (const [id, { episode, startedAtMs }] of pendingWrites) {
        if (episode.ownership !== "local") continue;
        yield* playbackStorage(sql.execute(statement(
          `INSERT OR IGNORE INTO playback_scrobble_queue
            (primaryServerUrl, username, episodeId, songId, startedAtMs) VALUES (?, ?, ?, ?, ?)`,
          ...key, id, episode.songId, BigInt(startedAtMs),
        )));
        pendingWrites.delete(id);
      }
    }).pipe(gate.withPermit);

    const sendNowPlaying = (episode: PlaybackEpisode) => Effect.gen(function* () {
      if (episode.nowPlayingOutcome !== "pending" || episode.ownership !== "local" || !episode.reported) return;
      episode.nowPlayingOutcome = "uncertain";
      const result = yield* Effect.result(subsonic.scrobble({
        songId: episode.songId, timeMs: yield* Clock.currentTimeMillis, submission: false,
      }));
      episode.nowPlayingOutcome = result._tag === "Success" ? "acknowledged" : failedDelivery(result.failure);
    });

    const deliver = (entry: typeof rowSchema.Type) => Effect.uninterruptibleMask((restore) =>
      Effect.gen(function* () {
        const { episodeId, songId, startedAtMs } = entry;
        const timeMs = Number(startedAtMs);
        const valid = isPlaybackTimestamp(startedAtMs) && Number.isSafeInteger(timeMs) &&
          !isCompanionPreviewId(songId);
        // An interrupted request or lost acknowledgement must never be replayed.
        const claimed = yield* gate.withPermit(playbackStorage(sql.execute(statement(
          `UPDATE playback_scrobble_queue SET outcome = ?, attempts = attempts + 1
            WHERE ${episodeKey} AND outcome = 'pending'`,
          valid ? "uncertain" : "rejected", ...key, episodeId,
        ))));
        if (!valid || claimed.rowsAffected === 0) return;
        const result = yield* restore(Effect.result(subsonic.scrobble({ songId, timeMs, submission: true })));
        const outcome = result._tag === "Success" ? "acknowledged" : failedDelivery(result.failure);
        const retryAt = outcome === "pending"
          ? (yield* Clock.currentTimeMillis) + Math.min(300_000, 5_000 * 2 ** Math.min(entry.attempts, 6))
          : 0;
        yield* playbackStorage(sql.execute(statement(
          `UPDATE playback_scrobble_queue SET outcome = ?, retryAtMs = ? WHERE ${episodeKey}`,
          outcome, BigInt(retryAt), ...key, episodeId,
        )));
      }),
    );

    return {
      finish: (episode: PlaybackEpisode, durationSec: number) => Effect.gen(function* () {
        const now = yield* Clock.monotonicTimeNanos;
        episode.setPlaying(false, now);
        const record = episode.snapshot(now);
        if (episode.ownership === "local" && episode.reported && !record.scrobbleSent &&
          meetsScrobbleThreshold(record.accumulatedPlaySeconds, durationSec)) {
          pendingWrites.set(record.id, { episode, startedAtMs: record.startedAtMs });
        }
        yield* writePending;
      }),
      reconcileDelivery: (episode: PlaybackEpisode) => Effect.gen(function* () {
        if (!episode.scrobbleSent && (yield* outcomeOf(episode.id)) === "acknowledged")
          episode.scrobbleSent = true;
      }),
      setOwnership: (episode: PlaybackEpisode, ownership: PlaybackEpisode["ownership"]) =>
        gate.withPermit(Effect.uninterruptible(Effect.gen(function* () {
          const outcome = yield* outcomeOf(episode.id);
          if (ownership === "relinquishing" && outcome === "uncertain")
            return yield* new PlaybackError({ kind: "invalidInput" });
          if (outcome === "acknowledged") episode.scrobbleSent = true;
          yield* playbackStorage(sql.execute(statement(
            `UPDATE playback_scrobble_queue SET outcome = ? WHERE ${episodeKey} AND outcome IN ('pending', 'held')`,
            ownership === "local" ? "pending" : ownership === "relinquishing" ? "held" : "transferred",
            ...key, episode.id,
          )));
          episode.ownership = ownership;
          if (ownership === "transferred") pendingWrites.delete(episode.id);
        }))),
      sendNowPlaying,
      flush: (online: () => boolean) => flushing.withPermit(Effect.gen(function* () {
        yield* writePending;
        while (online()) {
          const now = yield* Clock.currentTimeMillis;
          const entries = yield* playbackStorage(sql.query(
            statement(`SELECT episodeId, songId, CAST(startedAtMs AS TEXT) AS startedAtMs, attempts
              FROM playback_scrobble_queue WHERE ${playbackAccountKey} AND outcome = 'pending'
              AND retryAtMs <= ? ORDER BY rowid LIMIT 64`, ...key, BigInt(now)),
            rowSchema,
          ));
          if (!entries.length) return;
          for (const entry of entries) {
            if (!online()) return;
            yield* deliver(entry);
          }
        }
      })),
    };
  });
}

import { encodeSnapshotSource, hasCompanionPreview } from "../coordination/shared.ts";
import {
  Clock, Context, Effect, Fiber, Layer, Queue, Scope,
  Semaphore, Stream, SubscriptionRef,
} from "effect";
import { companionPreviewStreamUrl } from "../companion/companion-service.ts";
import { isCompanionPreviewId } from "../companion/preview-song.ts";
import type { PlaybackSnapshot } from "../coordination/models.ts";
import {
  HostAudioPlayer, type HostAudioPlayerEvent, type HostAudioSource, type HostError,
  HostLifecycle, type HostLifecycleEvent, HostSecureStorage, HostSystemMedia, type HostSystemMediaCommand,
} from "../host/index.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import { OfflineService } from "../offline/index.ts";
import type { HandoffQueueState, QueueActionEffect, QueueSong } from "../queue/models.ts";
import { currentSongOf, type PlayAtIndexOptions, upcomingEntries } from "../queue/queue-engine.ts";
import type { QueueService } from "../queue/queue-service.ts";
import type { AccountScope } from "../session/account.ts";
import { SessionError } from "../session/models.ts";
import { SessionScope } from "../session/session-scope.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { decodeHandoff, handoffEpisode } from "./handoff.ts";
import { MAX_STREAM_RELOADS, streamReloadDelayMs } from "./interruption.ts";
import {
  type CommittedHandoffInput, isPlaybackTimestamp, type PlaybackEpisodeRecord, PlaybackError, type PlaybackSourceMode,
  type PlaybackState, type ReplayGainSettings, type SleepTimerInput,
} from "./models.ts";
import { playbackPersistence, playbackSong, queueForPlayback } from "./persistence.ts";
import {
  calculateReplayGain, clampLinearGain, defaultReplayGain, normalizeReplayGain,
} from "./replay-gain.ts";
import { makeScrobbleQueue, PlaybackEpisode, playbackId } from "./scrobble.ts";

const persistDelayMs = 500;
const maxPersistDelayMs = 5_000;
const checkpointIntervalMs = 15_000;
// How long a song waits for audio before the server is asked whether it is
// still there, and how often after that.
const firstWaitCheckMs = 5_000;
const waitCheckIntervalMs = 15_000;
const idle: PlaybackState = {
  status: "idle", currentSong: null, positionSec: 0, durationSec: 0, bufferedSec: 0,
  volume: 1, effectiveGain: 1, clockAnchor: null, sleepTimer: { _tag: "inactive" },
  sourceMode: "none", errorMessage: null, serverReachable: true, offlineSkips: 0,
};
const invalidInput = new PlaybackError({ kind: "invalidInput" });
const playerError = new PlaybackError({ kind: "player" });
const networkError = new PlaybackError({ kind: "network" });
const cancelled = new PlaybackError({ kind: "cancelled" });

const ignoreFailure = <A, E>(effect: Effect.Effect<A, E>) =>
  effect.pipe(Effect.asVoid, Effect.catch(() => Effect.void));

const positionWithin = (position: number, duration: number) =>
  Math.max(0, Number.isFinite(position) ? Math.min(position, duration > 0 ? duration : position) : 0);

const makePlayback = Effect.gen(function* () {
  const session = yield* SessionScope;
  const player = yield* HostAudioPlayer;
  const media = yield* HostSystemMedia;
  const lifecycle = yield* HostLifecycle;
  // Companion previews stream from the device's connection, not the account's.
  const secure = yield* HostSecureStorage;
  const offline = yield* OfflineService;
  const sql = yield* CoreSqlClient;
  const initialize = yield* Semaphore.make(1);
  let nextLoadGeneration = 0;
  const accounts = new WeakMap<Scope.Scope, Effect.Success<ReturnType<typeof makeAccount>>>();

  function makeAccount(
    scope: Scope.Scope, accountScope: Scope.Scope, owner: AccountScope,
    subsonic: SubsonicService["Service"], queue: QueueService["Service"],
  ) {
    return Effect.gen(function* () {
      const persistence = playbackPersistence(sql, owner);
      yield* persistence.migrate;
      const scrobble = yield* makeScrobbleQueue(sql, owner, subsonic);
      const gate = yield* Semaphore.make(1);
      const state = yield* SubscriptionRef.make(idle);
      const saves = yield* Queue.sliding<void>(1);
      const preloads = yield* Queue.sliding<void>(1);
      const flushes = yield* Queue.sliding<void>(1);
      const nowPlaying = yield* Queue.sliding<PlaybackEpisode>(1);
      const cacheFills = yield* Queue.sliding<string>(32);
      let sessionId = playbackId();
      let generation: number | undefined;
      let loadGeneration: number | null = null;
      let cacheFillGeneration: number | null = null;
      let current = idle;
      let replayGain = defaultReplayGain;
      let episode: PlaybackEpisode | null = null;
      let wantsPlay = false;
      let interrupting = false;
      let sleeping = false;
      let online = false;
      let playingBeforeBuffering = false;
      let closed = false;
      let dirtySinceMs: number | null = null;
      let lastChangeMs = 0;
      let touched = false;
      let anchorReceivedAt: bigint | null = null;
      let timerFiber: Fiber.Fiber<void> | undefined;
      type CacheLease = NonNullable<Effect.Success<ReturnType<typeof offline.acquireCacheLease>>>;
      let activeLease: CacheLease | null = null;
      let preloaded: HostAudioSource | null | undefined = null;
      // Automatic reloads of a broken stream since it last played on, and where
      // the latest one started.
      let streamRetries = 0;
      let streamRetryPositionSec = 0;
      // Set while a broken stream waits to be loaded again: the number of the
      // load that broke. No load is under way then, so `loadGeneration` is null.
      let retryGeneration: number | null = null;
      const retainedLeases = new Set<CacheLease>();
      // False once every address of the server failed to answer. Only songs
      // kept on this device are loaded then.
      let serverReachable = true;
      let hostSongIds: ReadonlySet<string> = new Set();
      let skipAnnounced = false;
      const serverChecks = yield* Queue.sliding<void>(1);
      // Counts the waits for streamed audio: odd while one is under way.
      let audioWait = 0;

      const locked = <A, E>(effect: Effect.Effect<A, E>) =>
        gate.withPermit(Effect.suspend<A, E | PlaybackError, never>(() =>
          closed ? Effect.fail(cancelled) : effect,
        ));
      const canPlay = () => wantsPlay && !interrupting && !sleeping;
      // The intent outlives a failure, so that a returning network can resume,
      // but the player then stands still and offers Play.
      const offersPause = () => canPlay() && current.status !== "failed";
      const update = (patch: Partial<PlaybackState>) => Effect.gen(function* () {
        const now = yield* Clock.monotonicTimeNanos;
        const wasPlaying = current.status === "playing";
        current = { ...current, ...patch };
        if (patch.clockAnchor !== undefined) {
          anchorReceivedAt = patch.clockAnchor ? now : null;
        }
        if (episode) {
          episode.setPlaying(current.status === "playing", now);
          if (!wasPlaying && current.status === "playing" && episode.nowPlayingOutcome === "pending") {
            yield* Queue.offer(nowPlaying, episode);
          }
        }
        const waits = waitsForStream();
        if (waits !== (audioWait % 2 === 1)) {
          audioWait += 1;
          if (waits) yield* Effect.forkIn(watchWait(audioWait), scope);
        }
        touched = true;
        lastChangeMs = Number(now) / 1e6;
        dirtySinceMs ??= lastChangeMs;
        yield* Queue.offer(saves, undefined);
        yield* SubscriptionRef.set(state, current);
      });

      const position = Effect.gen(function* () {
        const anchor = current.clockAnchor;
        if (current.status !== "playing" || !anchor?.isPlaying || anchorReceivedAt === null) {
          return current.positionSec;
        }
        const now = yield* Clock.monotonicTimeNanos;
        const elapsed = Math.max(0, Number(now - anchorReceivedAt) / 1e9);
        return positionWithin(anchor.baseTimeSec + elapsed * anchor.rate, current.durationSec);
      });

      function publishMedia() {
        return Effect.gen(function* () {
          const song = current.currentSong;
          if (!song) return yield* ignoreFailure(media.clear());
          const active = current.status === "playing";
          yield* ignoreFailure(media.publishNowPlaying({
            songId: song.id, title: song.title, artist: song.artist, album: song.album,
            artworkUrl: song.coverArtId ? `aonsoku-media://getCoverArt?id=${encodeURIComponent(song.coverArtId)}&size=800` : null,
            durationSec: current.durationSec,
            positionSec: yield* position, playbackRate: active ? current.clockAnchor?.rate ?? 1 : 0,
            isPlaying: active, canPlay: !offersPause(), canPause: offersPause(),
            canNext: yield* queue.canNextManual,
            canPrevious: true, canSeek: current.durationSec > 0,
          }));
        });
      }

      function change(patch: Partial<PlaybackState>) {
        return update(patch).pipe(Effect.andThen(Effect.suspend(publishMedia)));
      }

      const persist = (force = false) => Effect.gen(function* () {
        if (dirtySinceMs === null && !(force && current.currentSong)) return;
        if (episode) yield* ignoreFailure(scrobble.reconcileDelivery(episode));
        yield* persistence.save({
          queue: queueForPlayback(yield* queue.exportHandoffState, current.currentSong),
          currentSong: current.currentSong,
          positionSec: yield* position,
          savedAtMs: String(yield* Clock.currentTimeMillis),
          volume: current.volume,
          sourceMode: current.sourceMode,
          replayGain,
          sessionId,
          generation,
          episode: episode?.snapshot(yield* Clock.monotonicTimeNanos) ?? null,
        });
        dirtySinceMs = null;
      });

      const saveDue = locked(Effect.gen(function* () {
        if (dirtySinceMs === null) return 0;
        const now = Number(yield* Clock.monotonicTimeNanos) / 1e6;
        // Regular clock anchors should still allow a checkpoint during playback.
        const deadline = Math.min(lastChangeMs + persistDelayMs, dirtySinceMs + maxPersistDelayMs);
        const remaining = Math.ceil(deadline - now);
        if (remaining > 0) return remaining;
        yield* persist();
        return 0;
      }));

      const persistWhenQuiet = Effect.gen(function* () {
        let delay = yield* saveDue;
        while (delay > 0) {
          yield* Effect.sleep(delay);
          delay = yield* saveDue;
        }
      });

      // Null when a Companion preview cannot be played: no usable connection is
      // saved on this device, or it cannot be read.
      function resolve(song: QueueSong, forceRemote = false) {
        return Effect.gen(function* () {
          if (isCompanionPreviewId(song.id)) {
            // Never from the offline cache, never a Subsonic URL. The URL carries
            // the Companion token and exists only in this load or preload request.
            const url = yield* companionPreviewStreamUrl(secure, song.id).pipe(
              Effect.orElseSucceed(() => null),
            );
            if (url === null) return null;
            return {
              mode: "remoteStream", lease: null,
              source: { urlOrPath: url, mimeType: null, headers: {}, songId: song.id },
            } satisfies { mode: PlaybackSourceMode; source: HostAudioSource; lease: null };
          }
          const lease = forceRemote ? null : yield* offline.forAccount(accountScope, owner, subsonic).pipe(
            Effect.flatMap((account) => account.acquireCacheLease(song.id)),
            Effect.orElseSucceed(() => null),
          );
          if (lease) {
            const { localPath, mimeType } = lease.file;
            const existing = [...retainedLeases].find((held) => held.file.localPath === localPath);
            if (existing) yield* lease.release;
            return {
              mode: "localFile", lease: existing ?? lease,
              source: { urlOrPath: localPath, mimeType, headers: {}, songId: song.id },
            } satisfies { mode: PlaybackSourceMode; source: HostAudioSource; lease: CacheLease };
          }
          const url = yield* subsonic.buildStreamUrl(song.id, { format: null, maxBitRate: null })
            .pipe(Effect.mapError(() => networkError));
          return {
            mode: "remoteStream", lease: null,
            source: { urlOrPath: url, mimeType: null, headers: {}, songId: song.id },
          } satisfies { mode: PlaybackSourceMode; source: HostAudioSource; lease: null };
        });
      }

      function releaseObsoleteLeases(active: CacheLease | null, prepared: CacheLease | null = null) {
        return Effect.gen(function* () {
          for (const lease of retainedLeases) {
            if (lease === active || lease === prepared) continue;
            yield* lease.release;
            retainedLeases.delete(lease);
          }
        });
      }

      const stopHost = Effect.gen(function* () {
        if (loadGeneration !== null || retryGeneration !== null || current.status === "failed" ||
            retainedLeases.size > 0) {
          yield* player.stop().pipe(Effect.mapError(() => playerError));
        }
        loadGeneration = null;
        retryGeneration = null;
        yield* releaseObsoleteLeases(null);
        activeLease = null;
        preloaded = null;
      });

      const preload = Effect.uninterruptible(Effect.gen(function* () {
        if (loadGeneration === null || !current.currentSong || current.status === "failed") return;
        const song = yield* queue.peekNextDeterministic;
        const next = song && (serverReachable || !(yield* needsServer(song))) ? yield* resolve(song) : null;
        if (next === null && preloaded === null) return;
        if (next && preloaded?.songId === next.source.songId && preloaded.urlOrPath === next.source.urlOrPath) return;
        const lease = next?.lease ?? null;
        if (lease) retainedLeases.add(lease);
        preloaded = undefined;
        yield* player.preloadNext({ source: next?.source ?? null, loadGeneration });
        yield* releaseObsoleteLeases(activeLease, lease);
        preloaded = next?.source ?? null;
      }));

      function finishEpisode() {
        return Effect.gen(function* () {
          if (!episode) return;
          yield* ignoreFailure(scrobble.finish(episode, current.durationSec));
          yield* Queue.offer(flushes, undefined);
        });
      }

      function startEpisode(songId: string, tracking?: PlaybackEpisodeRecord) {
        return Effect.gen(function* () {
          if (tracking && episode?.id === tracking.id && episode.songId === songId) {
            const local = episode.snapshot(yield* Clock.monotonicTimeNanos);
            episode = new PlaybackEpisode(songId, {
              ...local,
              accumulatedPlaySeconds: Math.max(local.accumulatedPlaySeconds, tracking.accumulatedPlaySeconds),
              historyWritten: local.historyWritten || tracking.historyWritten,
              nowPlayingSent: local.nowPlayingSent || tracking.nowPlayingSent,
              scrobbleSent: local.scrobbleSent || tracking.scrobbleSent,
              ownership: tracking.ownership ?? local.ownership,
            });
            return;
          }
          yield* finishEpisode();
          episode = new PlaybackEpisode(songId, tracking ?? {
            id: playbackId(),
            startedAtMs: String(yield* Clock.currentTimeMillis),
            accumulatedPlaySeconds: 0,
            historyWritten: false,
            nowPlayingSent: false,
            scrobbleSent: false,
          });
        });
      }

      function applyGain(volume: number, settings: ReplayGainSettings, song: QueueSong | null) {
        const effectiveGain = clampLinearGain(volume * calculateReplayGain(settings, song?.replayGain));
        return player.setGain({ linearGain: effectiveGain }).pipe(
          Effect.mapError(() => playerError), Effect.as(effectiveGain),
        );
      }

      function restorePausedSong(
        song: QueueSong, startTime: number, sourceMode: PlaybackSourceMode, volume: number,
        tracking?: PlaybackEpisodeRecord,
      ) {
        return Effect.gen(function* () {
          const selection = playbackSong(song);
          const durationSec = selection.duration;
          wantsPlay = false;
          yield* startEpisode(selection.id, tracking);
          yield* update({
            status: "paused", currentSong: selection, volume, sourceMode,
            positionSec: positionWithin(startTime, durationSec), durationSec, bufferedSec: 0,
            clockAnchor: null, errorMessage: null,
            effectiveGain: clampLinearGain(volume * calculateReplayGain(replayGain, selection.replayGain)),
          });
          yield* ignoreFailure(applyGain(volume, replayGain, selection));
          yield* publishMedia();
        });
      }

      function load(
        song: QueueSong,
        startTime: number,
        autoplay: boolean,
        tracking?: PlaybackEpisodeRecord,
        keepEpisode = false,
        forceRemote = false,
      ): Effect.Effect<void, PlaybackError> {
        return Effect.uninterruptible(Effect.gen(function* () {
          if (!song.id.trim() || song.id.includes("\0")) return yield* invalidInput;
          const selection = playbackSong(song);
          // An unplayable preview fails like unreadable audio: the player shows
          // it and its list stays navigable.
          const resolved = yield* resolve(selection, forceRemote);
          const lease = resolved?.lease ?? null;
          if (lease) retainedLeases.add(lease);
          if (!keepEpisode) {
            streamRetries = 0;
            yield* startEpisode(song.id, tracking);
          }
          wantsPlay = autoplay;
          playingBeforeBuffering = false;
          const durationSec = keepEpisode ? current.durationSec : selection.duration;
          const startTimeSec = positionWithin(startTime, durationSec);
          const effectiveGain = clampLinearGain(current.volume * calculateReplayGain(replayGain, selection.replayGain));
          const loading = {
            status: "loading", currentSong: selection, positionSec: startTimeSec, durationSec, bufferedSec: 0,
            clockAnchor: null, sourceMode: resolved?.mode ?? "remoteStream", errorMessage: null, effectiveGain,
          } satisfies Partial<PlaybackState>;
          const issuedGeneration = ++nextLoadGeneration;
          loadGeneration = issuedGeneration;
          retryGeneration = null;
          yield* update(loading);
          const gain = yield* Effect.result(applyGain(current.volume, replayGain, selection));
          const loadAudio: Effect.Effect<void, HostError | PlaybackError> = resolved
            ? player.load({ source: resolved.source, startTimeSec, autoplay: canPlay(), loadGeneration: issuedGeneration })
            : Effect.fail(networkError);
          const loaded = gain._tag === "Failure" ? gain : yield* Effect.result(loadAudio);
          if (loaded._tag === "Failure") {
            if (keepEpisode && loaded.failure.kind !== "other" && (yield* retryStream(startTimeSec))) return;
            yield* ignoreFailure(stopHost);
            loadGeneration = null;
            if (loaded.failure.kind === "other" && lease && !retainedLeases.has(lease)) {
              yield* ignoreFailure(lease.invalidate);
              return yield* load(song, startTimeSec, autoplay, undefined, true, true);
            }
            yield* change({ status: "failed", errorMessage: "Could not load audio." });
            return yield* playerError;
          }
          yield* releaseObsoleteLeases(lease);
          activeLease = lease;
          preloaded = null;
          if (!canPlay()) yield* update({ status: "paused" });
          yield* publishMedia();
          yield* Queue.offer(preloads, undefined);
        }));
      }

      function waitsForStream() {
        const song = current.currentSong;
        return song !== null && !isCompanionPreviewId(song.id) && canPlay() && loadGeneration !== null &&
          current.sourceMode === "remoteStream" &&
          (current.status === "loading" || current.status === "buffering");
      }

      // Whether only the server has this song's audio. Previews come from the
      // Companion Server instead.
      function needsServer(song: QueueSong) {
        if (isCompanionPreviewId(song.id) || hostSongIds.has(song.id)) return Effect.succeed(false);
        return offline.forAccount(accountScope, owner, subsonic).pipe(
          Effect.flatMap((account) => account.getCachedSong(song.id)),
          Effect.map((file) => file === null),
          Effect.orElseSucceed(() => true),
        );
      }

      // Published by itself: it changes nothing about the song or its position.
      function noteServer(reachable: boolean) {
        return Effect.gen(function* () {
          if (serverReachable === reachable) return false;
          serverReachable = reachable;
          if (reachable) skipAnnounced = false;
          current = { ...current, serverReachable: reachable };
          yield* SubscriptionRef.set(state, current);
          yield* Queue.offer(preloads, undefined);
          return true;
        });
      }

      // A server that is back continues the song that waits for it.
      function applyServer(reachable: boolean) {
        return Effect.gen(function* () {
          const changed = yield* noteServer(reachable);
          if (changed && reachable && current.sourceMode === "remoteStream" &&
              (current.status === "buffering" || current.status === "failed")) {
            streamRetries = 0;
            yield* recover(true);
          }
        });
      }

      function watchWait(wait: number): Effect.Effect<void> {
        return Effect.gen(function* () {
          yield* Effect.sleep(firstWaitCheckMs);
          while (!closed && audioWait === wait) {
            const reachable = yield* subsonic.isReachable();
            yield* ignoreFailure(locked(Effect.gen(function* () {
              if (audioWait !== wait || !waitsForStream()) return;
              yield* noteServer(reachable);
              if (!reachable) yield* leaveUnreachable(yield* position);
            })));
            yield* Effect.sleep(waitCheckIntervalMs);
          }
        });
      }

      // Goes on with the next song in playing order that is kept on this
      // device. False when there is none, or the current song repeats.
      function skipToLocal(): Effect.Effect<boolean, PlaybackError> {
        return Effect.gen(function* () {
          const queued = yield* queue.getState;
          if (queued.loopState === "one") return false;
          for (const { song, index, tier } of upcomingEntries(queued)) {
            if (yield* needsServer(song)) continue;
            yield* queue.playAtIndex({ index, tier }).pipe(Effect.mapError(() => invalidInput));
            if (!skipAnnounced) {
              skipAnnounced = true;
              // Published by the load, together with the song it names.
              current = { ...current, offlineSkips: (current.offlineSkips ?? 0) + 1 };
            }
            yield* load(song, 0, true);
            return true;
          }
          return false;
        });
      }

      // The current song cannot be streamed on. Without another one to play it
      // stays, still meant to play, until the server is back.
      function leaveUnreachable(positionSec: number): Effect.Effect<void, PlaybackError> {
        return Effect.gen(function* () {
          if (yield* skipToLocal()) return;
          loadGeneration = null;
          retryGeneration = null;
          yield* change({
            status: "failed", positionSec, clockAnchor: null, errorMessage: "The server cannot be reached.",
          });
          yield* ignoreFailure(player.pause());
        });
      }

      // Starts a song, or while the server cannot be reached the next one that
      // needs no server.
      function begin(song: QueueSong, startTime: number, autoplay: boolean, keepEpisode = false) {
        return Effect.gen(function* () {
          if (serverReachable || !autoplay || !(yield* needsServer(song))) {
            return yield* load(song, startTime, autoplay, undefined, keepEpisode);
          }
          // It may be back already.
          yield* Queue.offer(serverChecks, undefined);
          wantsPlay = true;
          if (yield* skipToLocal()) return;
          yield* ignoreFailure(stopHost);
          if (!keepEpisode) {
            streamRetries = 0;
            yield* startEpisode(song.id);
          }
          const selection = playbackSong(song);
          const durationSec = keepEpisode ? current.durationSec : selection.duration;
          yield* change({
            status: "failed", currentSong: selection, positionSec: positionWithin(startTime, durationSec),
            durationSec, bufferedSec: 0, clockAnchor: null, sourceMode: "remoteStream",
            errorMessage: "The server cannot be reached.",
          });
        });
      }

      function pausePlayer() {
        return Effect.gen(function* () {
          if (!current.currentSong || current.status === "ended" || current.status === "failed") return;
          const positionSec = yield* position;
          if (loadGeneration !== null || retryGeneration !== null) {
            yield* player.pause().pipe(Effect.mapError(() => playerError));
          }
          yield* change({ status: "paused", positionSec, clockAnchor: null });
        });
      }

      // A host refuses to resume or seek a stream it can no longer place in the
      // song: a transcoded response cannot be continued from the middle once its
      // connection is gone. Load the song again at that position, which prefers
      // a copy cached since then.
      function reloadStream(positionSec: number) {
        return Effect.suspend((): Effect.Effect<void, PlaybackError> => {
          const song = current.currentSong;
          return song && current.sourceMode === "remoteStream"
            ? load(song, positionSec, wantsPlay, undefined, true)
            : Effect.fail(playerError);
        });
      }

      const resumePlayer = Effect.suspend(() => player.play().pipe(
        Effect.catch(() => reloadStream(current.positionSec)),
      ));

      const play = (songId?: string) => Effect.gen(function* () {
        if (episode?.ownership === "preparing" || episode?.ownership === "relinquishing")
          return yield* invalidInput;
        const queueState = yield* queue.getState;
        const selected = currentSongOf(queueState);
        if (songId !== undefined && songId !== selected?.id) {
          const index = queueState.contextQueue.songs.findIndex(({ id }) => id === songId);
          const userIndex = queueState.userQueue.findIndex(({ id }) => id === songId);
          if (index < 0 && userIndex < 0) return yield* invalidInput;
          const { action } = yield* queue.playAtIndex(index >= 0 ? { index } : { index: userIndex, tier: "user" })
            .pipe(Effect.mapError(() => invalidInput));
          interrupting = false;
          return yield* executeAction(action, true);
        }
        const song = selected ?? current.currentSong;
        if (!song) return yield* invalidInput;
        interrupting = false;
        if (song.id !== current.currentSong?.id || current.status === "ended") {
          return yield* begin(song, 0, true);
        }
        if (loadGeneration === null || current.status === "failed") {
          streamRetries = 0;
          return yield* begin(song, current.positionSec, true, true);
        }
        wantsPlay = true;
        if (canPlay()) yield* resumePlayer;
        yield* publishMedia();
      });

      const pause = Effect.gen(function* () {
        wantsPlay = false;
        yield* pausePlayer();
      });

      const togglePlayPause = Effect.suspend(() =>
        wantsPlay && !interrupting && current.status !== "failed" ? pause : play());

      function seek(seconds: number) {
        return Effect.gen(function* () {
          if (!current.currentSong || !Number.isFinite(seconds)) return yield* invalidInput;
          const positionSec = positionWithin(seconds, current.durationSec);
          if (loadGeneration !== null) {
            const sought = yield* Effect.result(player.seek({ positionSec }));
            if (sought._tag === "Failure") return yield* reloadStream(positionSec);
          }
          yield* change({ positionSec, clockAnchor: null });
        });
      }

      const stop = Effect.gen(function* () {
        wantsPlay = false;
        interrupting = false;
        const positionSec = yield* position;
        const stopped = yield* Effect.result(stopHost);
        yield* update({
          positionSec, clockAnchor: null,
          ...(current.currentSong && { status: "paused" }),
        });
        yield* finishEpisode();
        yield* ignoreFailure(persist(true));
        if (stopped._tag === "Failure") return yield* stopped.failure;
        episode = null;
        yield* clearSleepTimer;
        yield* change({
          ...idle, volume: current.volume, effectiveGain: current.volume,
          serverReachable, offlineSkips: current.offlineSkips,
        });
        // Retain the last active checkpoint for restore after an explicit stop.
        dirtySinceMs = null;
      });

      function executeAction(action: QueueActionEffect | null, autoplay: boolean) {
        return Effect.gen(function* () {
          switch (action?._tag) {
            case "loadSong":
              yield* begin(action.song, action.startTime ?? 0, action.autoplay ?? autoplay);
              break;
            case "seekToStart":
              if (current.currentSong?.id === action.song.id) {
                yield* seek(0);
              } else {
                yield* begin(action.song, 0, autoplay);
              }
              break;
            case "exhausted":
              wantsPlay = false;
              yield* pausePlayer();
              yield* finishEpisode();
              if (current.currentSong) yield* change({ status: "ended", clockAnchor: null });
              break;
          }
        });
      }

      const next = queue.next().pipe(
        Effect.mapError(() => invalidInput),
        Effect.flatMap(({ action }) => executeAction(action, wantsPlay)),
      );
      const previous = Effect.gen(function* () {
        const back = (positionSec: number) => queue.previous(positionSec).pipe(Effect.mapError(() => invalidInput));
        let { action } = yield* back(yield* position);
        // Going back passes over songs that cannot be loaded, too.
        while (!serverReachable && wantsPlay && action?._tag === "loadSong" && (yield* needsServer(action.song))) {
          ({ action } = yield* back(0));
        }
        yield* executeAction(action, wantsPlay);
      });

      function playAtIndex(options: PlayAtIndexOptions) {
        return Effect.gen(function* () {
          const { action, state } = yield* queue.playAtIndex(options).pipe(
            Effect.mapError(() => invalidInput),
          );
          if (action) return yield* executeAction(action, true);
          if (options.tier === "user" && options.index === 0 && state.isInUserQueue) {
            return yield* play();
          }
          return yield* invalidInput;
        });
      }

      const clearSleepTimer = Effect.gen(function* () {
        if (timerFiber) yield* Fiber.interrupt(timerFiber);
        timerFiber = undefined;
        if (current.sleepTimer._tag !== "inactive") yield* update({ sleepTimer: { _tag: "inactive" } });
      });

      const fireTimer = Effect.gen(function* () {
        timerFiber = undefined;
        yield* update({ sleepTimer: { _tag: "inactive" } });
        yield* pause;
        yield* persist(true);
      });

      function setSleepTimer(input: SleepTimerInput) {
        return Effect.gen(function* () {
          if (input._tag === "endOfTrack") {
            yield* clearSleepTimer;
            return yield* update({ sleepTimer: input });
          }
          const now = yield* Clock.currentTimeMillis;
          if (!Number.isSafeInteger(input.durationMs) || input.durationMs <= 0 ||
              !Number.isSafeInteger(now + input.durationMs)) return yield* invalidInput;
          yield* clearSleepTimer;
          const deadline = now + input.durationMs;
          yield* update({ sleepTimer: { _tag: "duration", endsAtMs: String(deadline) } });
          const wait = Effect.gen(function* () {
            let remaining = deadline - (yield* Clock.currentTimeMillis);
            while (remaining > 0) {
              yield* Effect.sleep(Math.min(remaining, 2_147_483_647));
              remaining = deadline - (yield* Clock.currentTimeMillis);
            }
            yield* ignoreFailure(locked(fireTimer));
          });
          timerFiber = yield* Effect.forkIn(wait, scope, { startImmediately: true });
        });
      }

      const ended = Effect.gen(function* () {
        const positionSec = current.durationSec || current.positionSec;
        // A streamed song played to its end is kept for later. The player has
        // read all of it by then, so a host that keeps what it streamed fills
        // the cache without a second transfer. Previews are never kept.
        const song = current.currentSong;
        if (song && current.sourceMode === "remoteStream" && !isCompanionPreviewId(song.id) &&
            loadGeneration !== null && cacheFillGeneration !== loadGeneration) {
          cacheFillGeneration = loadGeneration;
          yield* Queue.offer(cacheFills, song.id);
        }
        if (current.sleepTimer._tag === "endOfTrack") {
          wantsPlay = false;
          yield* finishEpisode();
          yield* ignoreFailure(player.pause());
          yield* change({
            status: "ended", positionSec, clockAnchor: null, sleepTimer: { _tag: "inactive" },
          });
          yield* persist(true);
          return;
        }
        const { action } = yield* queue.onTrackEnded.pipe(Effect.mapError(() => invalidInput));
        yield* update({ status: "ended", positionSec, clockAnchor: null });
        if (action?._tag === "seekToStart" && action.song.id === current.currentSong?.id) {
          const loop = player.seek({ positionSec: 0 }).pipe(
            Effect.andThen(player.play()),
            Effect.mapError(() => playerError),
          );
          yield* loop.pipe(
            Effect.tap(() => startEpisode(action.song.id)),
            Effect.andThen(change({ status: "loading", positionSec: 0 })),
            Effect.catch(() => load(action.song, 0, wantsPlay)),
          );
        } else {
          yield* executeAction(action, wantsPlay);
        }
      });

      function handleAudio(event: HostAudioPlayerEvent) {
        return Effect.gen(function* () {
          const song = current.currentSong;
          if (event.loadGeneration !== loadGeneration || !song || current.status === "ended") return;
          switch (event._tag) {
            case "clockAnchor":
              if (!isPlaybackTimestamp(event.anchor.anchorMonotonicMs) ||
                  (event.anchor.isPlaying && !canPlay())) return;
              if (event.anchor.isPlaying && event.anchor.baseTimeSec > streamRetryPositionSec + 10) {
                streamRetries = 0;
              }
              yield* change({
                clockAnchor: event.anchor,
                positionSec: positionWithin(event.anchor.baseTimeSec, current.durationSec),
              });
              break;
            case "stateChanged": {
              if (event.status === "failed") return yield* audioFailure();
              const playRequested = canPlay();
              if (event.status === "ended" || event.status === "idle" ||
                  (!playRequested && event.status === "playing")) return;
              let status = event.status;
              if (status === "paused" && playRequested && (current.status === "loading" ||
                  (current.status === "buffering" && !playingBeforeBuffering))) {
                // Readiness can be reported before the host starts autoplay.
                status = current.status;
              } else if (status === "buffering" && !playRequested) {
                status = "paused";
              }
              if (status === "buffering" && current.status !== "buffering") {
                playingBeforeBuffering = current.status === "playing";
              }
              yield* change({
                status,
                ...(event.sourceIsLocal !== undefined && {
                  sourceMode: event.sourceIsLocal ? "localFile" : "remoteStream",
                }),
                durationSec: Math.max(0, event.durationSec ?? current.durationSec),
                positionSec: yield* position,
                ...(status !== "playing" && { clockAnchor: null }),
                ...(status === "playing" && { errorMessage: null }),
              });
              break;
            }
            case "buffering": {
              if (!canPlay() || current.status === "failed") return;
              const bufferedSec = Math.max(0, event.bufferedSec ?? current.bufferedSec);
              if (event.isBuffering) {
                if (current.status !== "buffering") playingBeforeBuffering = current.status === "playing";
                yield* change({
                  bufferedSec, status: "buffering", positionSec: yield* position, clockAnchor: null,
                });
              } else {
                yield* change({
                  bufferedSec,
                  ...(current.status === "buffering" && playingBeforeBuffering && { status: "playing" }),
                });
              }
              break;
            }
            case "ended":
              if (canPlay() || current.status === "playing") yield* ended;
              break;
            case "error":
              yield* audioFailure(event.kind === "other");
              break;
          }
        });
      }

      function audioFailure(unreadable = true) {
        return Effect.gen(function* () {
          const positionSec = yield* position;
          const song = current.currentSong;
          const lease = activeLease;
          if (unreadable && song && lease) {
            const stopped = yield* Effect.result(stopHost);
            if (stopped._tag === "Success") {
              yield* ignoreFailure(lease.invalidate);
              return yield* load(song, positionSec, wantsPlay, undefined, true, true);
            }
          }
          if (yield* retryStream(positionSec)) return;
          // What the host still reports about this load no longer counts.
          loadGeneration = null;
          yield* change({ status: "failed", positionSec, clockAnchor: null, errorMessage: "Audio playback failed." });
          yield* ignoreFailure(player.pause());
        });
      }

      // Loads a broken stream again after a short wait, during which it reads as
      // buffering. False when it has been tried often enough, or nothing waits
      // for its audio. The host is not told: it keeps its audio session, and
      // with it the right to run in the background.
      function retryStream(positionSec: number) {
        return Effect.gen(function* () {
          if (!current.currentSong || current.sourceMode !== "remoteStream" || !canPlay() ||
              streamRetries >= MAX_STREAM_RELOADS) return false;
          const delayMs = streamReloadDelayMs(streamRetries);
          streamRetries += 1;
          streamRetryPositionSec = positionSec;
          loadGeneration = null;
          const retry = nextLoadGeneration;
          retryGeneration = retry;
          yield* change({ status: "buffering", positionSec, clockAnchor: null });
          // The server is asked meanwhile: loading again is of no use without it.
          // Play, a seek's position and a returning network are all heeded: a
          // load in the meantime takes this one's place, and a pause leaves the
          // loading to the next play.
          const reload = (reachable: boolean) => locked(Effect.gen(function* () {
            if (retryGeneration !== retry || !canPlay() || !current.currentSong) return;
            if (isCompanionPreviewId(current.currentSong.id)) {
              return yield* load(current.currentSong, current.positionSec, true, undefined, true);
            }
            yield* noteServer(reachable);
            if (!reachable) return yield* leaveUnreachable(current.positionSec);
            yield* load(current.currentSong, current.positionSec, true, undefined, true);
          }));
          const server = isCompanionPreviewId(current.currentSong.id) ? Effect.succeed(true) : subsonic.isReachable();
          yield* Effect.forkIn(
            Effect.all([server, Effect.sleep(delayMs)], { concurrency: "unbounded" }).pipe(
              Effect.flatMap(([reachable]) => ignoreFailure(reload(reachable))),
            ),
            scope,
          );
          return true;
        });
      }

      function handleCommand(command: HostSystemMediaCommand) {
        switch (command._tag) {
          case "play": return play();
          case "pause": return pause;
          case "togglePlayPause": return togglePlayPause;
          case "next": return next;
          case "previous": return previous;
          case "stop": return stop;
          case "seek": return seek(command.positionSec);
        }
      }

      function recover(reload: boolean) {
        return Effect.gen(function* () {
          if (!canPlay() || !current.currentSong) return;
          if (reload || loadGeneration === null) {
            yield* load(current.currentSong, yield* position, true, undefined, true);
          } else {
            yield* resumePlayer;
          }
        });
      }

      function handleLifecycle(event: HostLifecycleEvent) {
        return Effect.gen(function* () {
          switch (event._tag) {
            case "appState":
              if (!event.foreground) yield* persist(true);
              break;
            case "networkChanged":
              online = event.online;
              if (!online) {
                yield* noteServer(false);
              } else {
                yield* Queue.offer(flushes, undefined);
                yield* Queue.offer(preloads, undefined);
                if (!serverReachable) {
                  // The song that waits goes on once the server answers.
                  yield* Queue.offer(serverChecks, undefined);
                } else if (current.sourceMode === "remoteStream" &&
                    (current.status === "buffering" || current.status === "failed")) {
                  yield* recover(true);
                }
              }
              break;
            case "audioRouteChanged":
              if (event.outputUnavailable) yield* pause;
              break;
            case "audioInterruption":
              if (event.phase === "began") {
                interrupting = true;
                yield* pausePlayer();
              } else if (event.phase === "lost") {
                interrupting = false;
                yield* pause;
              } else if (interrupting) {
                interrupting = false;
                if (event.shouldResume) yield* recover(false);
                else yield* pause;
              }
              break;
            case "power":
              if (event.event === "sleep") {
                sleeping = true;
                const paused = yield* Effect.result(pausePlayer());
                yield* persist(true);
                if (paused._tag === "Failure") return yield* paused.failure;
              } else if (sleeping) {
                sleeping = false;
                const timer = current.sleepTimer;
                if (timer._tag === "duration" && Number(timer.endsAtMs) <= (yield* Clock.currentTimeMillis)) {
                  yield* clearSleepTimer;
                  yield* pause;
                }
                yield* recover(current.sourceMode === "remoteStream");
              }
              break;
          }
        });
      }

      function startLoop<A, E, E2>(stream: Stream.Stream<A, E>, handle: (value: A) => Effect.Effect<unknown, E2>) {
        return Effect.forkIn(ignoreFailure(Stream.runForEach(stream, (value) => ignoreFailure(handle(value)))), scope, {
          startImmediately: true,
        });
      }

      function observeHost<A, E, E2>(
        subscribe: () => Stream.Stream<A, E>,
        handle: (value: A) => Effect.Effect<unknown, E2>,
        reconnect: Effect.Effect<void, PlaybackError> = Effect.void,
      ) {
        return Effect.forkIn(Effect.gen(function* () {
          let backoff = 250;
          while (!closed) {
            const startedAt = yield* Clock.monotonicTimeNanos;
            yield* Effect.ignoreCause(Stream.runForEach(
              Stream.suspend(subscribe),
              (value) => ignoreFailure(handle(value)),
            ));
            yield* ignoreFailure(reconnect);
            if ((yield* Clock.monotonicTimeNanos) - startedAt >= 10_000_000_000n) backoff = 250;
            yield* Effect.sleep(backoff);
            backoff = Math.min(5_000, backoff * 2);
          }
        }), scope, { startImmediately: true });
      }

      yield* Scope.addFinalizer(scope, Effect.suspend(() => {
        closed = true;
        return gate.withPermit(Effect.gen(function* () {
          if (current.currentSong) {
            current = { ...current, positionSec: yield* position, clockAnchor: null };
            episode?.setPlaying(false, yield* Clock.monotonicTimeNanos);
            yield* ignoreFailure(stopHost);
          }
          yield* finishEpisode();
          yield* ignoreFailure(Effect.interruptible(scrobble.flush(() => online)).pipe(Effect.timeout("5 seconds")));
          yield* persist(true).pipe(Effect.catch(() => Effect.logWarning("Final playback checkpoint failed")));
          if (touched) yield* ignoreFailure(media.clear());
        }));
      }));
      yield* startLoop(Stream.fromQueue(saves), () => persistWhenQuiet);
      yield* startLoop(Stream.fromQueue(preloads), () => locked(preload));
      yield* startLoop(Stream.fromQueue(cacheFills), (songId) => offline.forAccount(accountScope, owner, subsonic).pipe(
        Effect.flatMap((account) => account.fillStreamCache(songId)),
      ));
      yield* startLoop(Stream.fromQueue(serverChecks), () => subsonic.isReachable().pipe(
        Effect.flatMap((reachable) => locked(applyServer(reachable))),
      ));
      yield* startLoop(Stream.fromQueue(flushes), () => scrobble.flush(() => online));
      yield* startLoop(Stream.fromQueue(nowPlaying), (playing) => Effect.suspend(() =>
        playing === episode && current.status === "playing" ? scrobble.sendNowPlaying(playing).pipe(
          Effect.andThen(ignoreFailure(locked(update({})))),
        ) : Effect.void,
      ));
      yield* Effect.forkIn(Effect.forever(Effect.sleep(checkpointIntervalMs).pipe(
        Effect.andThen(ignoreFailure(locked(Effect.gen(function* () {
          if (current.status === "playing") {
            yield* persist(true);
            if (episode?.nowPlayingOutcome === "pending") yield* Queue.offer(nowPlaying, episode);
          }
          if (!serverReachable && current.status === "failed" && canPlay()) {
            yield* Queue.offer(serverChecks, undefined);
          }
          yield* Queue.offer(flushes, undefined);
        })))),
      )), scope);
      yield* observeHost(() => player.events(), (event) => locked(handleAudio(event)));
      yield* observeHost(() => media.commands(), (command) => locked(handleCommand(command)),
        locked(Effect.suspend(() => touched ? publishMedia() : Effect.void)));
      yield* observeHost(() => lifecycle.events(), (event) => locked(handleLifecycle(event)),
        locked(Effect.sync(() => { online = false; })));
      yield* startLoop(queue.watchState, () => locked(Effect.gen(function* () {
        if (!touched) return;
        const selected = currentSongOf(yield* queue.getState);
        if (selected && selected.id === current.currentSong?.id) {
          const song = playbackSong(selected);
          const gain = clampLinearGain(current.volume * calculateReplayGain(replayGain, song.replayGain));
          if (gain !== current.effectiveGain) yield* applyGain(current.volume, replayGain, song);
          yield* change({ currentSong: song, effectiveGain: gain });
        } else {
          yield* change({});
        }
        yield* Queue.offer(preloads, undefined);
      })));

      function applyHandoff(
        snapshot: PlaybackSnapshot, songs: readonly QueueSong[], autoplay: boolean,
        incoming?: number, prepare = false,
      ) {
        return Effect.gen(function* () {
          const decoded = yield* Effect.try({ try: () => decodeHandoff(snapshot, songs), catch: () => invalidInput });
          yield* queue.restoreState(decoded.queue).pipe(Effect.mapError(() => invalidInput));
          if (snapshot.volume !== null) yield* update({ volume: clampLinearGain(snapshot.volume) });
          const tracking: PlaybackEpisodeRecord = {
            ...handoffEpisode(snapshot, yield* Clock.currentTimeMillis),
            ownership: prepare ? "preparing" : "local",
          };
          if (incoming !== undefined) {
            sessionId = snapshot.sessionId;
            generation = incoming;
          }
          yield* load(decoded.song, snapshot.progressSeconds, autoplay, tracking);
        });
      }

      return {
        getState: SubscriptionRef.get(state),
        watchState: SubscriptionRef.changes(state),
        play: (songId?: string) => locked(play(songId)),
        pause: locked(pause),
        togglePlayPause: locked(togglePlayPause),
        seek: (seconds: number) => locked(seek(seconds)),
        next: locked(next),
        previous: locked(previous),
        playAtIndex: (options: PlayAtIndexOptions) => locked(playAtIndex(options)),
        stop: locked(stop),
        clear: locked(Effect.gen(function* () {
          yield* stop;
          yield* queue.clear.pipe(Effect.mapError(() => invalidInput));
          yield* persistence.clear;
          sessionId = playbackId();
          generation = undefined;
          dirtySinceMs = null;
        })),
        setVolume: (value: number) => locked(Effect.gen(function* () {
          if (!Number.isFinite(value)) return yield* invalidInput;
          const volume = clampLinearGain(value);
          const effectiveGain = yield* applyGain(volume, replayGain, current.currentSong);
          yield* change({ volume, effectiveGain });
        })),
        setReplayGainConfig: (settings: ReplayGainSettings) => locked(Effect.gen(function* () {
          const config = normalizeReplayGain(settings);
          const effectiveGain = yield* applyGain(current.volume, config, current.currentSong);
          replayGain = config;
          yield* change({ effectiveGain });
        })),
        setSleepTimer: (input: SleepTimerInput) => locked(setSleepTimer(input)),
        clearSleepTimer: locked(clearSleepTimer),
        setServerReachable: (reachable: boolean, localSongIds: readonly string[]) => locked(Effect.gen(function* () {
          hostSongIds = new Set(localSongIds);
          yield* applyServer(reachable);
        })),
        restorePersistedState: locked(Effect.gen(function* () {
          if (current.currentSong) return current;
          const record = yield* persistence.restore;
          if (!record || (record.episode?.ownership && record.episode.ownership !== "local")) return current;
          sessionId = record.sessionId ?? sessionId;
          generation = record.generation;
          yield* queue.restoreState(record.queue).pipe(Effect.mapError(() => invalidInput));
          const volume = clampLinearGain(record.volume);
          replayGain = normalizeReplayGain(record.replayGain);
          if (record.currentSong) {
            yield* restorePausedSong(record.currentSong, record.positionSec, record.sourceMode, volume,
              record.episode ?? undefined);
          } else {
            yield* update({ volume, effectiveGain: volume });
            yield* applyGain(volume, replayGain, null);
          }
          return current;
        })),
        importLegacyQueue: (saved: HandoffQueueState, positionSec: number) => locked(Effect.gen(function* () {
          if (current.currentSong || (yield* persistence.restore)) return;
          const { state: restored } = yield* queue.restoreState(saved).pipe(Effect.mapError(() => invalidInput));
          const song = currentSongOf(restored);
          if (!song) return yield* invalidInput;
          yield* restorePausedSong(song, positionSec, "remoteStream", current.volume);
          yield* persist(true);
        })),
        exportHandoffSnapshot: locked(Effect.gen(function* () {
          if (!current.currentSong || !episode || episode.ownership === "preparing") return null;
          const queueState = queueForPlayback(yield* queue.exportHandoffState, current.currentSong);
          const context = queueState.contextQueue;
          // Companion previews stay on this device: while the queue holds one,
          // there is nothing to publish or hand off, and hosts withdraw their
          // snapshot. The check reads song IDs only; sources are encoded below.
          const songs = { ...queueState, contextQueue: { ...context, sourceId: null } };
          if (hasCompanionPreview(songs, current.currentSong.id)) return null;
          yield* ignoreFailure(scrobble.reconcileDelivery(episode));
          const tracking = episode.snapshot(yield* Clock.monotonicTimeNanos);
          return {
            sessionId, generation, logicalPlaybackSessionId: tracking.id, mediaKind: "song",
            songId: current.currentSong.id, progressSeconds: yield* position,
            durationSeconds: current.durationSec, isPlaying: wantsPlay && current.status !== "failed",
            isWaiting: wantsPlay && (current.status === "loading" || current.status === "buffering"),
            sampledAt: (yield* Clock.currentTimeMillis) / 1000,
            contextQueue: context.songs.map(({ id }) => id),
            contextIndex: context.songs.length ? context.currentIndex : null,
            sourceId: encodeSnapshotSource(context.sourceId && { type: context.sourceId._tag, id: context.sourceId.id }),
            sourceName: context.sourceName,
            userQueue: queueState.userQueue.map(({ id }) => id),
            inUserQueue: queueState.isInUserQueue,
            restorePrevious: queueState.playedUserQueueHistory.map(({ id }) => id),
            shuffle: queueState.isShuffleActive, repeat: queueState.loopState, volume: current.volume,
            accumulatedPlaySeconds: tracking.accumulatedPlaySeconds,
            historyWritten: tracking.historyWritten, nowPlayingSent: tracking.nowPlayingSent,
            scrobbleSent: tracking.scrobbleSent,
          } satisfies PlaybackSnapshot;
        })),
        applyHandoffSnapshot: (snapshot: PlaybackSnapshot, songs: readonly QueueSong[], prepare = false) =>
          locked(applyHandoff(snapshot, songs, !prepare && snapshot.isPlaying, undefined, prepare)),
        applyCommittedHandoffSnapshot: ({ snapshot, songs, generation: incoming, autoplay }: CommittedHandoffInput) =>
          locked(Effect.gen(function* () {
            if (!Number.isSafeInteger(incoming) || incoming < 1 ||
              (sessionId === snapshot.sessionId && generation !== undefined && incoming < generation))
              return yield* invalidInput;
            if (sessionId === snapshot.sessionId && generation === incoming &&
              episode?.id === snapshot.logicalPlaybackSessionId && loadGeneration !== null &&
              current.status !== "failed") return;
            yield* applyHandoff(snapshot, songs, autoplay, incoming);
            yield* persist(true);
          })),
        setEpisodeOwnership: (snapshot: PlaybackSnapshot, ownership: PlaybackEpisode["ownership"]) =>
          locked(Effect.gen(function* () {
            if (snapshot.sessionId !== sessionId || !episode ||
              episode.id !== snapshot.logicalPlaybackSessionId) return snapshot;
            if (ownership === "relinquishing" && wantsPlay) return yield* invalidInput;
            const tracked = episode;
            yield* scrobble.setOwnership(tracked, ownership);
            const latest = tracked.snapshot(yield* Clock.monotonicTimeNanos);
            if (ownership === "transferred") {
              wantsPlay = false;
              yield* stop;
              sessionId = playbackId();
              generation = undefined;
            } else {
              if (ownership === "local") yield* Queue.offer(flushes, undefined);
              yield* persist(true).pipe(Effect.tapError(() => ownership === "relinquishing"
                ? ignoreFailure(scrobble.setOwnership(tracked, "local"))
                : Effect.void));
            }
            return { ...snapshot, nowPlayingSent: latest.nowPlayingSent, scrobbleSent: latest.scrobbleSent };
          })),
      };
    });
  }

  type AccountPlayback = Effect.Success<ReturnType<typeof makeAccount>>;
  function withAccount<A>(use: (account: AccountPlayback) => Effect.Effect<A, PlaybackError>) {
    return session.withAccount((credentials, accountScope, subsonic, queue) =>
      initialize.withPermit(Effect.gen(function* () {
        const cached = accounts.get(accountScope);
        if (cached) return cached;
        const scope = yield* Scope.fork(accountScope, "sequential");
        return yield* Effect.uninterruptible(Effect.gen(function* () {
          const account = yield* makeAccount(scope, accountScope, credentials.account, subsonic, queue);
          accounts.set(accountScope, account);
          return account;
        }));
      })).pipe(Effect.flatMap(use)),
    ).pipe(Effect.mapError((error) => error instanceof SessionError
      ? new PlaybackError({ kind: error.kind === "notSignedIn" ? "notSignedIn" : "storage" })
      : error));
  }

  return {
    getState: withAccount((account) => account.getState).pipe(
      Effect.catch((error) => error.kind === "notSignedIn" ? Effect.succeed(idle) : Effect.fail(error)),
    ),
    watchState: Stream.callback<PlaybackState, PlaybackError>((updates) =>
      withAccount((account) => Stream.runForEach(account.watchState, (value) =>
        Effect.asVoid(Queue.offer(updates, value)),
      )), { bufferSize: 1, strategy: "sliding" }),
    play: (songId?: string) => withAccount((account) => account.play(songId)),
    pause: withAccount((account) => account.pause),
    togglePlayPause: withAccount((account) => account.togglePlayPause),
    seek: (seconds: number) => withAccount((account) => account.seek(seconds)),
    next: withAccount((account) => account.next),
    previous: withAccount((account) => account.previous),
    playAtIndex: (options: PlayAtIndexOptions) => withAccount((account) => account.playAtIndex(options)),
    stop: withAccount((account) => account.stop),
    clear: withAccount((account) => account.clear),
    setVolume: (volume: number) => withAccount((account) => account.setVolume(volume)),
    setReplayGainConfig: (settings: ReplayGainSettings) => withAccount((account) => account.setReplayGainConfig(settings)),
    setSleepTimer: (input: SleepTimerInput) => withAccount((account) => account.setSleepTimer(input)),
    clearSleepTimer: withAccount((account) => account.clearSleepTimer),
    setServerReachable: (reachable: boolean, localSongIds: readonly string[]) =>
      withAccount((account) => account.setServerReachable(reachable, localSongIds)),
    restorePersistedState: withAccount((account) => account.restorePersistedState),
    importLegacyQueue: (saved: HandoffQueueState, positionSec: number) =>
      withAccount((account) => account.importLegacyQueue(saved, positionSec)),
    exportHandoffSnapshot: withAccount((account) => account.exportHandoffSnapshot),
    applyHandoffSnapshot: (snapshot: PlaybackSnapshot, songs: readonly QueueSong[], prepare?: boolean) =>
      withAccount((account) => account.applyHandoffSnapshot(snapshot, songs, prepare)),
    applyCommittedHandoffSnapshot: (input: CommittedHandoffInput) =>
      withAccount((account) => account.applyCommittedHandoffSnapshot(input)),
    setEpisodeOwnership: (
      scope: Scope.Scope, snapshot: PlaybackSnapshot, ownership: "local" | "relinquishing" | "transferred",
    ) => Effect.suspend(() => accounts.get(scope)?.setEpisodeOwnership(snapshot, ownership) ?? Effect.succeed(snapshot)),
  };
});

export class PlaybackOrchestrator extends Context.Service<
  PlaybackOrchestrator, Effect.Success<typeof makePlayback>
>()("@aonsoku/core/PlaybackOrchestrator") {
  static readonly layer = Layer.effect(PlaybackOrchestrator, makePlayback);
}

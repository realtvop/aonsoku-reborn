import {
  Clock, Context, Effect, Fiber, Layer, Queue, Scope,
  Semaphore, Stream, SubscriptionRef,
} from "effect";
import type { PlaybackSnapshot } from "../coordination/models.ts";
import {
  HostAudioPlayer, type HostAudioPlayerEvent, type HostAudioSource,
  HostLifecycle, type HostLifecycleEvent, HostSystemMedia, type HostSystemMediaCommand,
} from "../host/index.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import { OfflineService } from "../offline/index.ts";
import type { QueueActionEffect, QueueSong } from "../queue/models.ts";
import { currentSongOf, type PlayAtIndexOptions } from "../queue/queue-engine.ts";
import { QueueService } from "../queue/queue-service.ts";
import type { AccountScope } from "../session/account.ts";
import { SessionError } from "../session/models.ts";
import { SessionScope } from "../session/session-scope.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { decodeHandoff, handoffEpisode } from "./handoff.ts";
import {
  isPlaybackTimestamp, type PlaybackEpisodeRecord, PlaybackError, type PlaybackSourceMode,
  type PlaybackState, type ReplayGainSettings, type SleepTimerInput,
} from "./models.ts";
import { playbackPersistence, playbackSong, queueForPlayback } from "./persistence.ts";
import {
  calculateReplayGain, clampLinearGain, defaultReplayGain, normalizeReplayGain,
} from "./replay-gain.ts";
import { makeScrobbleQueue, PlaybackEpisode, playbackId } from "./scrobble.ts";

const persistDelayMs = 500;
const maxPersistDelayMs = 5_000;
const idle: PlaybackState = {
  status: "idle", currentSong: null, positionSec: 0, durationSec: 0, bufferedSec: 0,
  volume: 1, effectiveGain: 1, clockAnchor: null, sleepTimer: { _tag: "inactive" },
  sourceMode: "none", errorMessage: null,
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
  const queue = yield* QueueService;
  const offline = yield* OfflineService;
  const sql = yield* CoreSqlClient;
  const initialize = yield* Semaphore.make(1);
  const accounts = new WeakMap<Scope.Scope, Effect.Success<ReturnType<typeof makeAccount>>>();

  function makeAccount(scope: Scope.Scope, owner: AccountScope, subsonic: SubsonicService["Service"]) {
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
      const sessionId = playbackId();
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
      let preloaded: { songId: string; localPath: string | null } | undefined;

      const locked = <A, E>(effect: Effect.Effect<A, E>) =>
        gate.withPermit(Effect.suspend<A, E | PlaybackError, never>(() =>
          closed ? Effect.fail(cancelled) : effect,
        ));
      const canPlay = () => wantsPlay && !interrupting && !sleeping;
      const update = (patch: Partial<PlaybackState>) => Effect.gen(function* () {
        const now = yield* Clock.monotonicTimeNanos;
        current = { ...current, ...patch };
        if (patch.clockAnchor !== undefined) {
          anchorReceivedAt = patch.clockAnchor ? now : null;
        }
        if (episode) {
          episode.setPlaying(current.status === "playing", now);
          if (current.status === "playing" && !episode.nowPlayingSent) {
            episode.nowPlayingSent = true;
            yield* Queue.offer(nowPlaying, episode);
          }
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
            artworkUrl: null, durationSec: current.durationSec,
            positionSec: yield* position, playbackRate: active ? current.clockAnchor?.rate ?? 1 : 0,
            isPlaying: active, canPlay: !canPlay(), canPause: canPlay(),
            canNext: (yield* queue.peekNextDeterministic) !== null,
            canPrevious: true, canSeek: current.durationSec > 0,
          }));
        });
      }

      function change(patch: Partial<PlaybackState>) {
        return update(patch).pipe(Effect.andThen(Effect.suspend(publishMedia)));
      }

      const persist = Effect.gen(function* () {
        if (dirtySinceMs === null) return;
        yield* persistence.save({
          queue: queueForPlayback(yield* queue.exportHandoffState, current.currentSong),
          currentSong: current.currentSong,
          positionSec: yield* position,
          savedAtMs: String(yield* Clock.currentTimeMillis),
          volume: current.volume,
          sourceMode: current.sourceMode,
          replayGain,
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
        yield* persist;
        return 0;
      }));

      const persistWhenQuiet = Effect.gen(function* () {
        let delay = yield* saveDue;
        while (delay > 0) {
          yield* Effect.sleep(delay);
          delay = yield* saveDue;
        }
      });

      function resolve(song: QueueSong) {
        return Effect.gen(function* () {
          const cached = yield* offline.getCachedSong(song.id).pipe(Effect.orElseSucceed(() => null));
          if (cached?.localPath) {
            return {
              mode: "localFile",
              source: { urlOrPath: cached.localPath, mimeType: cached.mimeType, headers: {}, songId: song.id },
            } satisfies { mode: PlaybackSourceMode; source: HostAudioSource };
          }
          const url = yield* subsonic.buildStreamUrl(song.id, { format: null, maxBitRate: null })
            .pipe(Effect.mapError(() => networkError));
          return {
            mode: "remoteStream",
            source: { urlOrPath: url, mimeType: null, headers: {}, songId: song.id },
          } satisfies { mode: PlaybackSourceMode; source: HostAudioSource };
        });
      }

      const preload = Effect.gen(function* () {
        if (!current.currentSong) return;
        const song = yield* queue.peekNextDeterministic;
        if (!song) {
          preloaded = undefined;
          return;
        }
        const next = yield* resolve(song);
        const localPath = next.mode === "localFile" ? next.source.urlOrPath : null;
        if (preloaded?.songId === song.id && preloaded.localPath === localPath) return;
        yield* player.preloadNext(next.source);
        preloaded = { songId: song.id, localPath };
      });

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

      function load(
        song: QueueSong,
        startTime: number,
        autoplay: boolean,
        tracking?: PlaybackEpisodeRecord,
        keepEpisode = false,
      ) {
        return Effect.gen(function* () {
          if (!song.id.trim() || song.id.includes("\0")) return yield* invalidInput;
          const selection = playbackSong(song);
          const { mode, source } = yield* resolve(selection);
          if (!keepEpisode) yield* startEpisode(song.id, tracking);
          wantsPlay = autoplay;
          playingBeforeBuffering = false;
          const durationSec = keepEpisode ? current.durationSec : selection.duration;
          const startTimeSec = positionWithin(startTime, durationSec);
          const effectiveGain = clampLinearGain(current.volume * calculateReplayGain(replayGain, selection.replayGain));
          const loading = {
            status: "loading", currentSong: selection, positionSec: startTimeSec, durationSec, bufferedSec: 0,
            clockAnchor: null, sourceMode: mode, errorMessage: null, effectiveGain,
          } satisfies Partial<PlaybackState>;
          yield* update(loading);
          yield* applyGain(current.volume, replayGain, selection).pipe(
            Effect.andThen(player.load({ source, startTimeSec, autoplay: canPlay() })),
            Effect.mapError(() => playerError),
            Effect.tapError(() => ignoreFailure(player.stop()).pipe(
              Effect.andThen(change({ status: "failed", errorMessage: "Could not load audio." })),
            )),
          );
          preloaded = undefined;
          if (!canPlay()) yield* update({ status: "paused" });
          yield* publishMedia();
          yield* Queue.offer(preloads, undefined);
        });
      }

      function pausePlayer() {
        return Effect.gen(function* () {
          if (!current.currentSong || current.status === "ended" || current.status === "failed") return;
          const positionSec = yield* position;
          yield* player.pause().pipe(Effect.mapError(() => playerError));
          yield* change({ status: "paused", positionSec, clockAnchor: null });
        });
      }

      const play = (songId?: string) => Effect.gen(function* () {
        const queueState = yield* queue.getState;
        const selected = currentSongOf(queueState);
        if (songId !== undefined && songId !== selected?.id) {
          const index = queueState.contextQueue.songs.findIndex(({ id }) => id === songId);
          const userIndex = queueState.userQueue.findIndex(({ id }) => id === songId);
          if (index < 0 && userIndex < 0) return yield* invalidInput;
          const { action } = yield* queue.playAtIndex(index >= 0 ? { index } : { index: userIndex, tier: "user" })
            .pipe(Effect.mapError(() => invalidInput));
          return yield* executeAction(action, true);
        }
        const song = selected ?? current.currentSong;
        if (!song) return yield* invalidInput;
        if (song.id !== current.currentSong?.id || current.status === "ended") {
          return yield* load(song, 0, true);
        }
        if (current.status === "failed") {
          return yield* load(song, current.positionSec, true, undefined, true);
        }
        wantsPlay = true;
        if (canPlay()) yield* player.play().pipe(Effect.mapError(() => playerError));
        yield* publishMedia();
      });

      const pause = Effect.gen(function* () {
        wantsPlay = false;
        yield* pausePlayer();
      });

      const togglePlayPause = Effect.suspend(() => wantsPlay ? pause : play());

      function seek(seconds: number) {
        return Effect.gen(function* () {
          if (!current.currentSong || !Number.isFinite(seconds)) return yield* invalidInput;
          const positionSec = positionWithin(seconds, current.durationSec);
          yield* player.seek({ positionSec }).pipe(Effect.mapError(() => playerError));
          yield* change({ positionSec, clockAnchor: null });
        });
      }

      const stop = Effect.gen(function* () {
        wantsPlay = false;
        yield* player.stop().pipe(Effect.mapError(() => playerError));
        yield* finishEpisode();
        episode = null;
        preloaded = undefined;
        yield* clearSleepTimer;
        yield* change({ ...idle, volume: current.volume, effectiveGain: current.volume });
      });

      function executeAction(action: QueueActionEffect | null, autoplay: boolean) {
        return Effect.gen(function* () {
          switch (action?._tag) {
            case "loadSong":
              yield* load(action.song, action.startTime ?? 0, action.autoplay ?? autoplay);
              break;
            case "seekToStart":
              if (current.currentSong?.id === action.song.id) {
                yield* seek(0);
              } else {
                yield* load(action.song, 0, autoplay);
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
      const previous = position.pipe(
        Effect.flatMap(queue.previous),
        Effect.mapError(() => invalidInput),
        Effect.flatMap(({ action }) => executeAction(action, wantsPlay)),
      );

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
        if (current.sleepTimer._tag === "endOfTrack") {
          wantsPlay = false;
          yield* finishEpisode();
          yield* ignoreFailure(player.pause());
          yield* change({
            status: "ended", positionSec, clockAnchor: null, sleepTimer: { _tag: "inactive" },
          });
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
          if (!current.currentSong || current.status === "ended") return;
          switch (event._tag) {
            case "clockAnchor":
              if (!isPlaybackTimestamp(event.anchor.anchorMonotonicMs) ||
                  (event.anchor.isPlaying && !canPlay())) return;
              yield* change({
                clockAnchor: event.anchor,
                positionSec: positionWithin(event.anchor.baseTimeSec, current.durationSec),
              });
              break;
            case "stateChanged": {
              if (event.status === "ended" || event.status === "idle" ||
                  (!canPlay() && event.status === "playing")) return;
              const status = !canPlay() && event.status === "buffering" ? "paused" : event.status;
              if (status === "buffering" && current.status !== "buffering") {
                playingBeforeBuffering = current.status === "playing";
              }
              yield* change({
                status,
                durationSec: Math.max(0, event.durationSec ?? current.durationSec),
                positionSec: yield* position,
                ...(status !== "playing" && { clockAnchor: null }),
                ...(status === "failed" && { errorMessage: "Audio playback failed." }),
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
              yield* change({
                status: "failed", positionSec: yield* position, clockAnchor: null, errorMessage: "Audio playback failed.",
              });
              break;
          }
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
          if (reload) {
            yield* load(current.currentSong, yield* position, true, undefined, true);
          } else {
            yield* player.play().pipe(Effect.mapError(() => playerError));
          }
        });
      }

      function handleLifecycle(event: HostLifecycleEvent) {
        return Effect.gen(function* () {
          switch (event._tag) {
            case "appState":
              if (!event.foreground) yield* persist;
              break;
            case "networkChanged":
              online = event.online;
              if (online) {
                yield* Queue.offer(flushes, undefined);
                preloaded = undefined;
                yield* Queue.offer(preloads, undefined);
                if (current.sourceMode === "remoteStream" &&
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
              } else if (interrupting) {
                interrupting = false;
                if (event.shouldResume) yield* recover(false);
                else yield* pause;
              }
              break;
            case "power":
              if (event.event === "sleep") {
                sleeping = true;
                yield* pausePlayer();
                yield* persist;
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

      yield* Scope.addFinalizer(scope, Effect.suspend(() => {
        closed = true;
        return gate.withPermit(Effect.gen(function* () {
          if (current.currentSong) {
            current = { ...current, positionSec: yield* position, clockAnchor: null };
            yield* ignoreFailure(player.stop());
          }
          yield* finishEpisode();
          yield* ignoreFailure(persist);
          if (touched) yield* ignoreFailure(media.clear());
          yield* queue.clear.pipe(Effect.ignore);
        }));
      }));
      yield* startLoop(Stream.fromQueue(saves), () => persistWhenQuiet);
      yield* startLoop(Stream.fromQueue(preloads), () => locked(preload));
      yield* startLoop(Stream.fromQueue(flushes), () => scrobble.flush(() => online));
      yield* startLoop(Stream.fromQueue(nowPlaying), (playing) => Effect.suspend(() =>
        playing === episode ? scrobble.sendNowPlaying(playing.songId) : Effect.void,
      ));
      yield* startLoop(player.events(), (event) => locked(handleAudio(event)));
      yield* startLoop(media.commands(), (command) => locked(handleCommand(command)));
      yield* startLoop(lifecycle.events(), (event) => locked(handleLifecycle(event)));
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
        restorePersistedState: locked(Effect.gen(function* () {
          if (current.currentSong) return current;
          const record = yield* persistence.restore;
          if (!record) return current;
          yield* queue.restoreState(record.queue).pipe(Effect.mapError(() => invalidInput));
          const volume = clampLinearGain(record.volume);
          replayGain = normalizeReplayGain(record.replayGain);
          yield* update({ volume, effectiveGain: volume });
          if (record.currentSong) {
            yield* load(record.currentSong, record.positionSec, false, record.episode ?? undefined);
          } else {
            yield* applyGain(volume, replayGain, null);
          }
          return current;
        })),
        exportHandoffSnapshot: locked(Effect.gen(function* () {
          if (!current.currentSong || !episode) return null;
          const queueState = queueForPlayback(yield* queue.exportHandoffState, current.currentSong);
          const context = queueState.contextQueue;
          const tracking = episode.snapshot(yield* Clock.monotonicTimeNanos);
          return {
            sessionId, logicalPlaybackSessionId: tracking.id, mediaKind: "song",
            songId: current.currentSong.id, progressSeconds: yield* position,
            durationSeconds: current.durationSec, isPlaying: wantsPlay,
            sampledAt: (yield* Clock.currentTimeMillis) / 1000,
            contextQueue: context.songs.map(({ id }) => id),
            contextIndex: context.songs.length ? context.currentIndex : null,
            sourceId: context.sourceId ? `${context.sourceId._tag}:${context.sourceId.id}` : null,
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
        applyHandoffSnapshot: (snapshot: PlaybackSnapshot, songs: readonly QueueSong[]) =>
          locked(Effect.gen(function* () {
            const decoded = yield* Effect.try({ try: () => decodeHandoff(snapshot, songs), catch: () => invalidInput });
            yield* queue.restoreState(decoded.queue).pipe(Effect.mapError(() => invalidInput));
            if (snapshot.volume !== null) yield* update({ volume: clampLinearGain(snapshot.volume) });
            const tracking = handoffEpisode(snapshot, yield* Clock.currentTimeMillis);
            yield* load(decoded.song, snapshot.progressSeconds, snapshot.isPlaying, tracking);
          })),
      };
    });
  }

  type AccountPlayback = Effect.Success<ReturnType<typeof makeAccount>>;
  function withAccount<A>(use: (account: AccountPlayback) => Effect.Effect<A, PlaybackError>) {
    return session.withAccount((credentials, accountScope, subsonic) =>
      initialize.withPermit(Effect.gen(function* () {
        const cached = accounts.get(accountScope);
        if (cached) return cached;
        const scope = yield* Scope.fork(accountScope, "sequential");
        return yield* Effect.uninterruptible(Effect.gen(function* () {
          const account = yield* makeAccount(scope, credentials.account, subsonic);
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
    setVolume: (volume: number) => withAccount((account) => account.setVolume(volume)),
    setReplayGainConfig: (settings: ReplayGainSettings) => withAccount((account) => account.setReplayGainConfig(settings)),
    setSleepTimer: (input: SleepTimerInput) => withAccount((account) => account.setSleepTimer(input)),
    clearSleepTimer: withAccount((account) => account.clearSleepTimer),
    restorePersistedState: withAccount((account) => account.restorePersistedState),
    exportHandoffSnapshot: withAccount((account) => account.exportHandoffSnapshot),
    applyHandoffSnapshot: (snapshot: PlaybackSnapshot, songs: readonly QueueSong[]) =>
      withAccount((account) => account.applyHandoffSnapshot(snapshot, songs)),
  };
});

export class PlaybackOrchestrator extends Context.Service<
  PlaybackOrchestrator, Effect.Success<typeof makePlayback>
>()("@aonsoku/core/PlaybackOrchestrator") {
  static readonly layer = Layer.effect(PlaybackOrchestrator, makePlayback);
}

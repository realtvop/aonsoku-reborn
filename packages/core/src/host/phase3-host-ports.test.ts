import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Deferred, Effect, Layer, Stream } from "effect";
import { Rpc, RpcClient, RpcGroup, RpcServer } from "effect/rpc";
import { expect, it } from "vitest";
import {
  emitKotlin,
  emitSwift,
  validateContract,
} from "../../../rpc-codegen/src/index.ts";
import contract from "../contract.ts";
import { QueueRpcs } from "../queue/rpcs.ts";
import {
  type HostAudioLoadRequest,
  HostAudioPlayer,
  HostAudioPlayerEvent,
  HostAudioPlayerRpcs,
  HostCoreRpcs,
  HostError,
  type HostFileStat,
  HostFileSystem,
  HostFileSystemRpcs,
  HostLifecycle,
  HostLifecycleEvent,
  HostLifecycleRpcs,
  type HostNowPlayingInfo,
  type HostStoragePaths,
  HostSystemMedia,
  HostSystemMediaCommand,
  HostSystemMediaRpcs,
  layerCoreHostBridge,
} from "./index.ts";

const phase3Rpcs = HostFileSystemRpcs.merge(
  HostAudioPlayerRpcs,
  HostSystemMediaRpcs,
  HostLifecycleRpcs,
);

const maxInt64 = "9223372036854775807";
const minInt64 = "-9223372036854775808";
const overflow = "9223372036854775808";
const storagePaths: HostStoragePaths = {
  cacheDir: "/cache",
  downloadsDir: "/downloads",
  tempDir: "/tmp",
  databaseDir: "/database",
};
const file = { path: "/downloads/音楽.flac" };
const missing = { path: "/downloads/missing" };
const fileStat: HostFileStat = {
  exists: true,
  isDirectory: false,
  sizeBytes: "9007199254740993",
  modifiedAtMs: minInt64,
};
const missingStat: HostFileStat = {
  exists: false,
  isDirectory: false,
  sizeBytes: "0",
  modifiedAtMs: null,
};
const load: HostAudioLoadRequest = {
  source: {
    urlOrPath: "https://music.example/song",
    headers: { Range: "bytes=0-" },
    mimeType: "audio/flac",
    songId: "song-1",
  },
  loadGeneration: 5,
  startTimeSec: 3.25,
  autoplay: true,
};
const preload = { loadGeneration: 5, source: { ...load.source, urlOrPath: file.path, mimeType: null } };
const nowPlaying: HostNowPlayingInfo = {
  songId: load.source.songId,
  title: "音楽",
  artist: "Artist",
  album: "Album",
  artworkUrl: null,
  durationSec: 150.5,
  positionSec: 3.25,
  playbackRate: 1,
  isPlaying: true,
  canPlay: false,
  canPause: true,
  canNext: true,
  canPrevious: false,
  canSeek: true,
};
const clockEvent = {
  _tag: "clockAnchor",
  loadGeneration: 5,
  anchor: {
    baseTimeSec: 3.25,
    anchorMonotonicMs: maxInt64,
    rate: 1,
    outputLatencyMs: 25.5,
    isPlaying: true,
  },
} as const satisfies HostAudioPlayerEvent;
const signedError = "https://music.example/rest/stream?token=private-stream-token";
const backendError = { _tag: "error", loadGeneration: 5, kind: "network", message: signedError } as const;
const playerEvents: readonly HostAudioPlayerEvent[] = [
  { _tag: "stateChanged", loadGeneration: 5, status: "loading", durationSec: null },
  { _tag: "stateChanged", loadGeneration: 5, status: "playing", durationSec: 150.5 },
  clockEvent,
  { _tag: "buffering", loadGeneration: 5, isBuffering: true, bufferedSec: 25.75 },
  { _tag: "ended", loadGeneration: 5 },
  { _tag: "error", loadGeneration: 5, kind: "network" },
];
const commands: readonly HostSystemMediaCommand[] = [
  { _tag: "play" },
  { _tag: "pause" },
  { _tag: "togglePlayPause" },
  { _tag: "next" },
  { _tag: "previous" },
  { _tag: "stop" },
  { _tag: "seek", positionSec: 7.25 },
];
const lifecycleEvents: readonly HostLifecycleEvent[] = [
  { _tag: "appState", foreground: false },
  { _tag: "power", event: "sleep" },
  { _tag: "power", event: "wake" },
  { _tag: "networkChanged", online: true, metered: true },
  { _tag: "audioRouteChanged", outputUnavailable: true },
  { _tag: "audioInterruption", phase: "began", shouldResume: false },
  { _tag: "audioInterruption", phase: "ended", shouldResume: true },
  { _tag: "audioInterruption", phase: "lost", shouldResume: false },
];

const testRpcs = RpcGroup.make(
  Rpc.make("Test.exercisePorts", { error: HostError }),
  Rpc.make("Test.playerEvents", {
    success: HostAudioPlayerEvent,
    error: HostError,
    stream: true,
  }),
  Rpc.make("Test.mediaCommands", {
    success: HostSystemMediaCommand,
    error: HostError,
    stream: true,
  }),
  Rpc.make("Test.lifecycleEvents", {
    success: HostLifecycleEvent,
    error: HostError,
    stream: true,
  }),
);

it("round-trips the four host ports and interrupts reverse streams over duplex RPC", async () => {
  const frames: RpcFrame[] = [];
  const receivers = new Map<string, (frame: string) => void>();
  const transport = (side: string, peer: string): RpcFrameTransport => ({
    sendFrame(frame) {
      frames.push(jsonFrameSerialization.decode(frame));
      receivers.get(peer)?.(frame);
    },
    onFrame(receive) {
      receivers.set(side, receive);
      return () => {
        receivers.delete(side);
      };
    },
  });

  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const core = yield* Layer.build(
          layerDuplexProtocol(transport("core", "host"), "core"),
        );
        const host = yield* Layer.build(
          layerDuplexProtocol(transport("host", "core"), "host"),
        );
        const playerClosed = yield* Deferred.make<void>();
        const mediaClosed = yield* Deferred.make<void>();
        const lifecycleClosed = yield* Deferred.make<void>();
        const subscribe = <A>(
          events: readonly A[],
          closed: Deferred.Deferred<void>,
        ) =>
          Stream.fromIterable(events).pipe(
            Stream.concat(Stream.never),
            Stream.ensuring(Deferred.succeed(closed, undefined)),
          );
        const transfer = { fromPath: "/tmp/download", toPath: file.path };
        const move = { fromPath: file.path, toPath: `${file.path}.moved` };
        const invalidSize = { path: "/downloads/invalid-size" };
        const invalidTime = { path: "/downloads/invalid-time" };
        const stats = new Map<string, HostFileStat>([
          [file.path, fileStat],
          [invalidSize.path, { ...fileStat, sizeBytes: overflow }],
          [invalidTime.path, { ...fileStat, modifiedAtMs: "-01" }],
        ]);
        let invalidClock = false;
        let lifecycleFailure = false;
        const hostHandlers = phase3Rpcs.toLayer({
          "HostFileSystem.storagePaths": () => Effect.succeed(storagePaths),
          "HostFileSystem.stat": ({ path }) =>
            Effect.succeed(stats.get(path) ?? missingStat),
          "HostFileSystem.exists": ({ path }) => Effect.succeed(stats.has(path)),
          "HostFileSystem.delete": () => Effect.void,
          "HostFileSystem.atomicMove": () => Effect.void,
          "HostFileSystem.freeBytes": ({ path }) => Effect.succeed(path.slice(1)),
          "HostFileSystem.copyFile": ({ fromPath }) =>
            fromPath === missing.path
              ? Effect.fail(new HostError({ kind: "timeout" }))
              : Effect.void,
          "HostAudioPlayer.load": () => Effect.void,
          "HostAudioPlayer.preloadNext": () => Effect.void,
          "HostAudioPlayer.play": () => Effect.void,
          "HostAudioPlayer.pause": () => Effect.void,
          "HostAudioPlayer.seek": () => Effect.void,
          "HostAudioPlayer.stop": () => Effect.void,
          "HostAudioPlayer.setGain": () => Effect.void,
          "HostAudioPlayer.events": () =>
            invalidClock
              ? Stream.make({
                  ...clockEvent,
                  anchor: { ...clockEvent.anchor, anchorMonotonicMs: overflow },
                }, clockEvent)
              : subscribe([...playerEvents.slice(0, -1), backendError], playerClosed),
          "HostSystemMedia.publishNowPlaying": () => Effect.void,
          "HostSystemMedia.clear": () => Effect.void,
          "HostSystemMedia.commands": () => subscribe(commands, mediaClosed),
          "HostLifecycle.events": () =>
            lifecycleFailure
              ? Stream.fail(new HostError({ kind: "cancelled" }))
              : subscribe(lifecycleEvents, lifecycleClosed),
        });
        const coreHandlers = testRpcs.toLayer({
          "Test.exercisePorts": () =>
            Effect.gen(function* () {
              const fs = yield* HostFileSystem;
              const player = yield* HostAudioPlayer;
              const media = yield* HostSystemMedia;
              expect(yield* fs.storagePaths()).toEqual(storagePaths);
              expect(yield* fs.stat(file)).toEqual(fileStat);
              expect(yield* fs.stat(missing)).toEqual(missingStat);
              expect(yield* fs.exists(file)).toBe(true);
              expect(yield* fs.exists(missing)).toBe(false);
              expect(yield* fs.freeBytes({ path: `/${maxInt64}` })).toBe(maxInt64);
              for (const invalid of [overflow, "-1", "01", "+1", "1e3", "1\n"]) {
                const result = yield* Effect.result(
                  fs.freeBytes({ path: `/${invalid}` }),
                );
                expect(result).toMatchObject({
                  _tag: "Failure",
                  failure: { _tag: "HostError", kind: "other" },
                });
              }
              for (const request of [invalidSize, invalidTime]) {
                expect(yield* Effect.result(fs.stat(request))).toMatchObject({
                  _tag: "Failure",
                  failure: { _tag: "HostError", kind: "other" },
                });
              }
              const failedCopy = { ...transfer, fromPath: missing.path };
              expect(yield* Effect.result(fs.copyFile(failedCopy))).toMatchObject({
                _tag: "Failure",
                failure: { _tag: "HostError", kind: "timeout" },
              });
              yield* fs.copyFile(transfer);
              yield* fs.atomicMove(move);
              yield* fs.delete({ path: move.toPath });
              yield* fs.delete({ path: storagePaths.tempDir, recursive: true });
              yield* player.load(load);
              yield* player.preloadNext(preload);
              yield* player.play();
              yield* player.pause();
              yield* player.seek({ positionSec: 7.25 });
              yield* player.setGain({ linearGain: 0.75 });
              yield* player.stop();
              yield* media.publishNowPlaying(nowPlaying);
              yield* media.clear();
            }),
          "Test.playerEvents": () =>
            Stream.unwrap(Effect.map(HostAudioPlayer, (player) => player.events())),
          "Test.mediaCommands": () =>
            Stream.unwrap(Effect.map(HostSystemMedia, (media) => media.commands())),
          "Test.lifecycleEvents": () =>
            Stream.unwrap(Effect.map(HostLifecycle, (lifecycle) => lifecycle.events())),
        }).pipe(Layer.provide(layerCoreHostBridge));

        yield* RpcServer.make(phase3Rpcs).pipe(
          Effect.provide(hostHandlers),
          Effect.provide(host),
          Effect.forkScoped,
        );
        yield* RpcServer.make(testRpcs, { disableFatalDefects: true }).pipe(
          Effect.provide(coreHandlers),
          Effect.provide(core),
          Effect.forkScoped,
        );
        const client = yield* RpcClient.make(testRpcs).pipe(Effect.provide(host));
        yield* client["Test.exercisePorts"]();
        const requests = frames.flatMap(({ c, m }) =>
          c === 1 && m._tag === "Request" ? [[m.tag, m.payload]] : [],
        );
        expect(requests).toEqual(
          expect.arrayContaining([
            ["HostFileSystem.copyFile", transfer],
            ["HostFileSystem.atomicMove", move],
            ["HostFileSystem.delete", { path: move.toPath }],
            ["HostFileSystem.delete", { path: storagePaths.tempDir, recursive: true }],
            ["HostAudioPlayer.load", load],
            ["HostAudioPlayer.preloadNext", preload],
            ["HostAudioPlayer.seek", { positionSec: 7.25 }],
            ["HostAudioPlayer.setGain", { linearGain: 0.75 }],
            ["HostSystemMedia.publishNowPlaying", nowPlaying],
          ]),
        );

        expect(yield* client["Test.playerEvents"]().pipe(
          Stream.take(playerEvents.length),
          Stream.runCollect,
        )).toEqual(playerEvents);
        expect(yield* client["Test.mediaCommands"]().pipe(
          Stream.take(commands.length),
          Stream.runCollect,
        )).toEqual(commands);
        expect(yield* client["Test.lifecycleEvents"]().pipe(
          Stream.take(lifecycleEvents.length),
          Stream.runCollect,
        )).toEqual(lifecycleEvents);
        yield* Deferred.await(playerClosed);
        yield* Deferred.await(mediaClosed);
        yield* Deferred.await(lifecycleClosed);
        for (const tag of [
          "HostAudioPlayer.events",
          "HostSystemMedia.commands",
          "HostLifecycle.events",
        ]) {
          const request = frames.find(
            ({ c, m }) => c === 1 && m._tag === "Request" && m.tag === tag,
          )?.m;
          if (request?._tag !== "Request") throw new Error(`Missing ${tag}`);
          expect(frames).toContainEqual({
            c: 1,
            m: expect.objectContaining({ _tag: "Interrupt", requestId: request.id }),
          });
        }

        invalidClock = true;
        expect(yield* Stream.runCollect(client["Test.playerEvents"]())).toEqual([clockEvent]);
        expect(JSON.stringify(frames)).not.toContain(signedError);
        lifecycleFailure = true;
        const failedLifecycleStream = yield* client["Test.lifecycleEvents"]().pipe(
          Stream.runCollect,
          Effect.result,
        );
        expect(failedLifecycleStream).toMatchObject({
          _tag: "Failure",
          failure: { _tag: "HostError", kind: "cancelled" },
        });
      }),
    ),
  );
});

it("validates the combined Host contract and emits all four grouped native services", () => {
  const validated = validateContract(
    {
      core: QueueRpcs,
      host: HostCoreRpcs,
      schemas: { host: contract.schemas.host },
    },
    undefined,
    true,
  );
  expect(() => validateContract(contract, undefined, true)).not.toThrow();
  const swift = emitSwift(validated);
  const kotlin = emitKotlin(validated, "github.realtvop.aonsoku.sdk.generated");
  const swiftDispatcher = swift["HostRpcDispatcher.generated.swift"];
  const kotlinDispatcher = kotlin["HostRpcDispatcher.generated.kt"];
  for (const [name, group] of [
    ["HostFileSystem", HostFileSystemRpcs],
    ["HostAudioPlayer", HostAudioPlayerRpcs],
    ["HostSystemMedia", HostSystemMediaRpcs],
    ["HostLifecycle", HostLifecycleRpcs],
  ] as const) {
    const service = validated.host.groups.find(
      (group) => group.name === `${name}Service`,
    );
    expect(service?.rpcs.map(({ tag }) => tag)).toEqual(
      [...group.requests.keys()].sort(),
    );
    expect(swiftDispatcher).toContain(`public protocol ${name}Service: Sendable`);
    expect(kotlinDispatcher).toContain(`interface ${name}Service`);
    for (const tag of group.requests.keys()) {
      const registration = service?.rpcs.find((rpc) => rpc.tag === tag)?.stream
        ? "registerStream"
        : "registerUnary";
      expect(swiftDispatcher).toContain(
        `server.${registration}(\n            tag: "${tag}"`,
      );
      expect(kotlinDispatcher).toContain(
        `server.${registration}(\n            tag = "${tag}"`,
      );
    }
  }
  const swiftModels = swift["HostModels.generated.swift"];
  const kotlinModels = kotlin["HostModels.generated.kt"];
  for (const field of ["sizeBytes", "modifiedAtMs", "anchorMonotonicMs"]) {
    expect(swiftModels).toContain(`${field}: String`);
    expect(kotlinModels).toContain(`${field}: kotlin.String`);
  }
});

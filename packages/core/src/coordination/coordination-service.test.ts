import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Clock, Effect, Fiber, Layer, Queue, Stream } from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { TestClock } from "effect/testing";
import { expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import {
  HostCoreRpcs,
  HostPhase2Rpcs,
  HostHttp,
  type HostHttpResponse,
  HostSecureStorage,
  HostWebSocket,
  type HostWebSocketEvent,
  layerCoreHostBridge,
} from "../host/index.ts";
import phase2Contract from "../library/contract.ts";
import { SessionRpcHandlers, SessionRpcs } from "../session/rpcs.ts";
import { SessionScope } from "../session/session-scope.ts";
import {
  COORDINATION_PROTOCOL_VERSION,
  type CoordinationEvent,
  CoordinationRpcHandlers,
  CoordinationRpcs,
  CoordinationService,
  decodeRemoteCommand,
  encodeRemoteCommand,
  type PlaybackSnapshot,
} from "./index.ts";

const login = {
  primaryServerUrl: "https://music.test/library",
  username: "listener",
  password: "fixture-password",
};
const config = {
  serverUrl: "https://coordination.test",
  deviceName: "Test player",
  platform: "test",
};
const sessionOptions = { eraseAccountData: () => Effect.void };
const peer = "remote-device";

function snapshot(sessionId: string, progressSeconds = 10): PlaybackSnapshot {
  return {
    sessionId,
    logicalPlaybackSessionId: `logical-${sessionId}`,
    mediaKind: "song",
    songId: "song-one",
    progressSeconds,
    durationSeconds: 90,
    isPlaying: true,
    sampledAt: 123,
    contextQueue: ["song-one", "song-two"],
    contextIndex: 0,
    sourceId: null,
    sourceName: null,
    userQueue: [],
    inUserQueue: false,
    restorePrevious: [],
    shuffle: false,
    repeat: "off",
    volume: null,
    accumulatedPlaySeconds: progressSeconds,
    historyWritten: false,
    nowPlayingSent: false,
    scrobbleSent: false,
  };
}

interface WireMessage {
  readonly type: string;
  readonly messageId: string;
}

function response(body: object, status = 200): HostHttpResponse {
  return { status, headers: {}, body: JSON.stringify(body) };
}

function waitFor(check: () => boolean) {
  return Effect.gen(function* () {
    for (let attempt = 0; attempt < 500; attempt++) {
      if (check()) return;
      yield* Effect.yieldNow;
    }
    expect(check()).toBe(true);
  });
}

function mockHost() {
  const stored = new Map<string, string>();
  const requests: string[] = [];
  const managementTokens: string[] = [];
  const sent: WireMessage[] = [];
  const closed: string[] = [];
  const released: string[] = [];
  const attempts: { url: string; started: number }[] = [];
  const options = {
    rejectTicket: false,
    rejectRefresh: false,
    rejectManagement: 0,
    closeBeforeWelcome: false,
  };
  let registration = 0;
  let ticket = 0;
  let rotations = 0;
  let deviceId = "";
  let queue: Queue.Queue<HostWebSocketEvent> | undefined;

  function offer(event: HostWebSocketEvent) {
    return Effect.suspend(() => {
      if (!queue) throw new Error("No active mock socket");
      return Effect.asVoid(Queue.offer(queue, event));
    });
  }

  function message(type: string, fields: object = {}, messageId = type) {
    return offer({
      _tag: "message",
      payload: JSON.stringify({
        version: COORDINATION_PROTOCOL_VERSION,
        type,
        messageId,
        ...fields,
      }),
    });
  }

  const http: HostHttp["Service"] = {
    httpRequest: (request) =>
      Effect.sync(() => {
        const path = new URL(request.url).pathname;
        requests.push(path);
        const payload = request.body === null ? {} : JSON.parse(request.body);
        switch (path) {
          case "/library/rest/ping.view":
            return response({
              "subsonic-response": {
                status: "ok",
                version: "1.16.1",
                type: "navidrome",
              },
            });
          case "/v1/auth/challenge":
            expect(payload).toEqual({
              identityUrl: login.primaryServerUrl,
              username: login.username,
            });
            return response({ challengeId: "challenge" });
          case "/v1/auth/register":
            expect(payload).toMatchObject({
              challengeId: "challenge",
              identityUrl: login.primaryServerUrl,
              username: login.username,
              authMode: "token",
              deviceName: config.deviceName,
              platform: config.platform,
            });
            expect(
              typeof payload.token === "string" && payload.token.length === 32,
            ).toBe(true);
            deviceId = `device-${++registration}`;
            return response({
              deviceId,
              accountId: "account",
              accessToken: "initial-access",
              refreshToken: "initial-refresh",
              expiresIn: 3600,
              historyLimit: 100,
            });
          case "/v1/auth/token": {
            expect(payload.deviceId).toBe(deviceId);
            expect(Boolean(payload.refreshToken)).toBe(true);
            const suffix = ++rotations === 1 ? "" : `-${rotations}`;
            return options.rejectRefresh
              ? response({ code: "authentication_failed" }, 401)
              : response({
                  accessToken: "rotated-access" + suffix,
                  refreshToken: "rotated-refresh" + suffix,
                  expiresIn: 3600,
                });
          }
          case "/v1/auth/ws-ticket":
            expect(Boolean(request.headers.Authorization)).toBe(true);
            if (options.rejectTicket) {
              options.rejectTicket = false;
              return response({}, 401);
            }
            return response({ ticket: `ticket-${++ticket}+=`, expiresIn: 60 });
          case "/v1/devices":
            managementTokens.push(request.headers.Authorization ?? "");
            if (options.rejectManagement > 0) {
              options.rejectManagement -= 1;
              return response({}, 401);
            }
            return response([]);
          default:
            throw new Error("Unexpected mock HTTP route");
        }
      }),
    downloadToFile: () => Stream.empty,
  };

  const secure: HostSecureStorage["Service"] = {
    get: (key) => Effect.sync(() => stored.get(key) ?? null),
    set: (key, value) =>
      Effect.sync(() => {
        stored.set(key, value);
      }),
    delete: (key) =>
      Effect.sync(() => {
        stored.delete(key);
      }),
  };

  const ws: HostWebSocket["Service"] = {
    connect: ({ url }) =>
      Stream.unwrap(
        Effect.gen(function* () {
          attempts.push({ url, started: yield* Clock.currentTimeMillis });
          const connectionId = `socket-${attempts.length}`;
          const events = yield* Queue.unbounded<HostWebSocketEvent>();
          queue = events;
          return Stream.concat(
            Stream.make({
              _tag: "open",
              connectionId,
            } satisfies HostWebSocketEvent),
            Stream.fromQueue(events),
          ).pipe(
            Stream.ensuring(
              Effect.sync(() => {
                released.push(connectionId);
                if (queue === events) queue = undefined;
              }),
            ),
          );
        }),
      ),
    send: ({ payload }) =>
      Effect.gen(function* () {
        const frame: WireMessage = JSON.parse(payload);
        sent.push(frame);
        if (frame.type !== "hello") return;
        if (options.closeBeforeWelcome) {
          yield* offer({ _tag: "closed", code: 1006, reason: "" });
        } else {
          yield* message("welcome", { serverProtocolVersion: 1, deviceId });
        }
      }),
    close: ({ connectionId }) =>
      Effect.sync(() => {
        closed.push(connectionId);
      }),
  };

  const hosts = Layer.mergeAll(
    Layer.succeed(HostHttp, http),
    Layer.succeed(HostWebSocket, ws),
    Layer.succeed(HostSecureStorage, secure),
  );
  const services = CoordinationService.layer.pipe(
    Layer.provideMerge(SessionScope.layer(sessionOptions)),
    Layer.provide(hosts),
  );

  return {
    http,
    secure,
    ws,
    services,
    options,
    stored,
    requests,
    managementTokens,
    attempts,
    sent,
    closed,
    released,
    message,
    frames: (type: string) => sent.filter((frame) => frame.type === type),
    registration: () =>
      [...stored.values()]
        .map((json) => JSON.parse(json) as object)
        .find((record) => "refreshToken" in record),
  };
}

function setup(
  test: (
    mock: ReturnType<typeof mockHost>,
    service: CoordinationService["Service"],
    session: SessionScope["Service"],
  ) => Effect.Effect<void, unknown>,
) {
  const mock = mockHost();
  return Effect.runPromise(
    Effect.gen(function* () {
      const service = yield* CoordinationService;
      const session = yield* SessionScope;
      yield* session.signIn(login);
      yield* test(mock, service, session);
    }).pipe(Effect.provide(mock.services), Effect.provide(TestClock.layer())),
  );
}

function collectEvents(
  service: CoordinationService["Service"],
  output: CoordinationEvent[],
) {
  return Stream.runForEach(service.watchEvents, (event) =>
    Effect.sync(() => {
      output.push(event);
    }),
  ).pipe(
    Effect.forkChild({ startImmediately: true }),
    Effect.tap(() => Effect.yieldNow),
  );
}

it("registers with a challenge, rotates tokens, re-registers after 401, and forgets a revoked device", () =>
  setup((mock, service) =>
    Effect.gen(function* () {
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      expect(mock.requests.slice(1)).toEqual([
        "/v1/auth/challenge",
        "/v1/auth/register",
        "/v1/auth/ws-ticket",
      ]);
      expect(mock.registration()).toMatchObject({ deviceId: "device-1" });
      expect(yield* service.getState).toMatchObject({
        connectionState: "connected",
        deviceId: "device-1",
      });

      yield* service.disconnect;
      mock.options.rejectTicket = true;
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 2);
      expect(mock.requests.slice(-3)).toEqual([
        "/v1/auth/ws-ticket",
        "/v1/auth/token",
        "/v1/auth/ws-ticket",
      ]);
      expect(mock.registration()).toMatchObject({
        deviceId: "device-1",
        refreshToken: "rotated-refresh",
      });

      yield* service.disconnect;
      yield* TestClock.adjust("1 hour");
      mock.options.rejectRefresh = true;
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 3);
      expect(mock.requests.slice(-4)).toEqual([
        "/v1/auth/token",
        "/v1/auth/challenge",
        "/v1/auth/register",
        "/v1/auth/ws-ticket",
      ]);
      expect(mock.registration()).toMatchObject({ deviceId: "device-2" });

      const events: CoordinationEvent[] = [];
      yield* collectEvents(service, events);
      yield* mock.message("error", {
        code: "device_revoked",
        reason: "Server detail",
      });
      yield* waitFor(() =>
        events.some((event) => event._tag === "deviceRevoked"),
      );
      expect(mock.registration()).toBeUndefined();
      expect(events).toContainEqual({
        _tag: "deviceRevoked",
        deviceId: "device-2",
      });
      expect(yield* service.getState).toMatchObject({
        connectionState: "error",
        lastError: "device_revoked",
        deviceId: null,
        accountId: null,
      });
      expect(mock.closed).toEqual(["socket-1", "socket-2", "socket-3"]);
      yield* TestClock.adjust("1 minute");
      expect(mock.attempts).toHaveLength(3);
    }),
  ));

it("refreshes management tokens proactively and retries one 401 while the socket stays open", () =>
  setup((mock, service) =>
    Effect.gen(function* () {
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      yield* TestClock.adjust("1 hour");
      yield* service.refreshDevices;
      expect(mock.requests.slice(-2)).toEqual(["/v1/auth/token", "/v1/devices"]);

      mock.options.rejectManagement = 1;
      yield* service.refreshDevices;
      expect(mock.requests.slice(-3)).toEqual(["/v1/devices", "/v1/auth/token", "/v1/devices"]);
      expect(mock.managementTokens).toEqual([
        "Bearer rotated-access", "Bearer rotated-access", "Bearer rotated-access-2",
      ]);

      mock.options.rejectManagement = 2;
      expect(yield* Effect.flip(service.refreshDevices)).toMatchObject({ code: "authentication_failed" });
      expect(mock.requests.slice(-3)).toEqual(["/v1/devices", "/v1/auth/token", "/v1/devices"]);
      expect(mock.attempts).toHaveLength(1);
      expect((yield* service.getState).connectionState).toBe("connected");
    }),
  ));

it("backs off to 30 seconds, uses fresh tickets, and tears down sockets and retries", () =>
  setup((mock, service, session) =>
    Effect.gen(function* () {
      mock.options.closeBeforeWelcome = true;
      yield* service.connect(config);
      yield* waitFor(() => mock.closed.length === 1);
      for (const delay of [1000, 2000, 4000, 8000, 16000, 30000, 30000]) {
        const previous = mock.attempts.length;
        yield* TestClock.adjust(delay - 1);
        expect(mock.attempts).toHaveLength(previous);
        yield* TestClock.adjust(1);
        yield* waitFor(() => mock.closed.length === previous + 1);
        expect(
          mock.attempts[previous].started - mock.attempts[previous - 1].started,
        ).toBe(delay);
      }
      expect(new Set(mock.attempts.map(({ url }) => url)).size).toBe(8);
      expect(new URL(mock.attempts[0].url).searchParams.get("ticket")).toBe(
        "ticket-1+=",
      );
      expect(yield* service.getState).toMatchObject({
        connectionState: "reconnecting",
      });

      yield* service.disconnect;
      yield* TestClock.adjust("1 minute");
      expect(mock.attempts).toHaveLength(8);
      expect(yield* service.getState).toMatchObject({
        connectionState: "disconnected",
      });

      mock.options.closeBeforeWelcome = false;
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      yield* service.disconnect;
      expect(mock.closed.at(-1)).toBe("socket-9");
      expect(mock.released.at(-1)).toBe("socket-9");
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 2);
      let observedConnected = false;
      const updates = yield* service.watchState.pipe(
        Stream.tap((state) =>
          Effect.sync(() => {
            observedConnected ||= state.connectionState === "connected";
          }),
        ),
        Stream.runCollect,
        Effect.forkChild({ startImmediately: true }),
      );
      yield* waitFor(() => observedConnected);
      yield* session.signOut();
      expect(mock.closed.at(-1)).toBe("socket-10");
      expect(mock.released.at(-1)).toBe("socket-10");
      expect((yield* Fiber.join(updates)).at(-1)?.connectionState).toBe(
        "connected",
      );
      yield* TestClock.adjust("1 minute");
      expect(mock.attempts).toHaveLength(10);
      expect(yield* Effect.flip(service.getState)).toMatchObject({
        code: "not_signed_in",
      });
    }),
  ));

it("coalesces snapshots, routes and deduplicates snake_case commands, and fences superseded sessions", () =>
  setup((mock, service) =>
    Effect.gen(function* () {
      const command = {
        _tag: "playAlbum",
        albumId: "album",
        index: 2,
        shuffle: false,
      } as const;
      const wire = {
        type: "play_album",
        album_id: "album",
        index: 2,
        shuffle: false,
      };
      expect(encodeRemoteCommand(command)).toEqual(wire);
      expect(decodeRemoteCommand(wire)).toEqual(command);
      expect(
        decodeRemoteCommand({
          type: "play_playlist",
          playlist_id: "playlist",
          index: null,
          shuffle: null,
        }),
      ).toEqual({ _tag: "playPlaylist", playlistId: "playlist" });
      expect(
        decodeRemoteCommand({
          type: "add_to_queue_next",
          song_ids: ["song-one"],
        }),
      ).toEqual({ _tag: "addToQueueNext", songIds: ["song-one"] });
      expect(
        decodeRemoteCommand({ type: "play_album", albumId: "album" }),
      ).toBeUndefined();
      expect(decodeRemoteCommand({ ...wire, index: 0.5 })).toBeUndefined();

      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      yield* service.publishSnapshot(snapshot("local"));
      yield* service.publishSnapshot(snapshot("local", 11));
      yield* service.publishSnapshot(snapshot("local", 12));
      expect(mock.frames("snapshot")).toHaveLength(1);
      yield* TestClock.adjust(999);
      expect(mock.frames("snapshot")).toHaveLength(1);
      yield* TestClock.adjust(1);
      expect(mock.frames("snapshot")).toMatchObject([
        { snapshotRevision: 1, snapshot: { progressSeconds: 10 } },
        { snapshotRevision: 2, snapshot: { progressSeconds: 12 } },
      ]);

      const events: CoordinationEvent[] = [];
      yield* collectEvents(service, events);
      yield* mock.message(
        "command",
        { command: wire, expectedGeneration: 1, sourceDeviceId: peer },
        "peer-command",
      );
      yield* mock.message(
        "command",
        { command: wire, expectedGeneration: 1, sourceDeviceId: peer },
        "peer-command",
      );
      yield* waitFor(() => events.length === 1);
      yield* service.acknowledgeCommand("peer-command", true);
      expect(mock.frames("command_ack")).toMatchObject([
        { messageId: "peer-command", result: { status: "ok" } },
      ]);

      yield* mock.message(
        "command",
        { command: wire, expectedGeneration: 1 },
        "peer-command",
      );
      yield* mock.message(
        "command",
        { command: wire, expectedGeneration: 2 },
        "stale-command",
      );
      yield* waitFor(() => mock.frames("command_ack").length === 3);
      expect(mock.frames("command_ack").slice(1)).toMatchObject([
        { messageId: "peer-command", result: { status: "ok" } },
        {
          messageId: "stale-command",
          result: { status: "error", code: "stale_epoch" },
        },
      ]);
      expect(events).toHaveLength(1);

      const outgoing = yield* service
        .sendCommand(peer, 1, command)
        .pipe(Effect.forkChild({ startImmediately: true }));
      yield* waitFor(() => mock.frames("command").length === 1);
      expect(mock.frames("command")).toMatchObject([
        { targetDeviceId: peer, expectedGeneration: 1, command: wire },
      ]);
      yield* mock.message(
        "command_ack",
        { result: { status: "ok" } },
        mock.frames("command")[0].messageId,
      );
      yield* Fiber.join(outgoing);

      yield* mock.message("session_superseded", {
        sessionId: "local",
        supersededGeneration: 2,
        transferredToDevice: peer,
      });
      yield* waitFor(() =>
        events.some((event) => event._tag === "sessionSuperseded"),
      );
      expect(events).toEqual([
        {
          _tag: "remoteCommand",
          messageId: "peer-command",
          sourceDeviceId: peer,
          command,
        },
        {
          _tag: "sessionSuperseded",
          supersededGeneration: 2,
          transferredToDevice: peer,
        },
      ]);
      expect(yield* service.getState).toMatchObject({
        localSnapshot: null,
        snapshotRevision: 0,
      });
      expect(
        yield* Effect.flip(service.publishSnapshot(snapshot("local", 13))),
      ).toMatchObject({ code: "stale_epoch" });
      yield* service.publishSnapshot(snapshot("new"));
      expect(mock.frames("snapshot").at(-1)).toMatchObject({
        generation: 1,
        snapshotRevision: 1,
        sessionId: "new",
      });
    }),
  ));

it("withdraws snapshots, removes peer projections and retries withdrawal across reconnect", () =>
  setup((mock, service) =>
    Effect.gen(function* () {
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      yield* service.publishSnapshot(snapshot("local"));
      yield* mock.message("snapshot_projection", {
        deviceId: peer, sessionId: "peer", generation: 1, snapshotRevision: 1,
        snapshot: snapshot("peer"), isOnline: true, lastConfirmedAt: 123,
      });
      yield* service.watchState.pipe(Stream.filter((state) => peer in state.deviceSnapshots), Stream.runHead);
      yield* mock.message("snapshot_withdrawn", { deviceId: peer });
      yield* service.watchState.pipe(Stream.filter((state) => !(peer in state.deviceSnapshots)), Stream.runHead);

      yield* service.disconnect;
      yield* service.withdrawSnapshot;
      expect((yield* service.getState).localSnapshot).toBeNull();
      expect(mock.frames("withdraw_snapshot")).toHaveLength(0);
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("withdraw_snapshot").length === 1);
      yield* service.disconnect;
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("withdraw_snapshot").length === 2);
      expect(mock.frames("snapshot")).toHaveLength(1);
      expect(mock.frames("withdraw_snapshot")[0].messageId).toBe(mock.frames("withdraw_snapshot")[1].messageId);
      const id = mock.frames("withdraw_snapshot")[0].messageId;
      yield* mock.message("snapshot_withdrawn", { deviceId: (yield* service.getState).deviceId }, id);
      yield* Effect.yieldNow;
      yield* service.publishSnapshot(snapshot("replacement"));
      expect(mock.frames("snapshot").at(-1)).toMatchObject({ sessionId: "replacement" });
    }),
  ));

it("reconciles handoff ownership after the authoritative relinquish deadline", () =>
  setup((mock, service) =>
    Effect.gen(function* () {
      const local = snapshot("local");
      const candidate = snapshot("candidate");
      const events: CoordinationEvent[] = [];
      yield* collectEvents(service, events);
      yield* service.connect(config);
      yield* waitFor(() => mock.frames("request_snapshots").length === 1);
      yield* service.publishSnapshot(local);
      const serverTime = Math.floor((yield* Clock.currentTimeMillis) / 1000);

      yield* service.requestHandoff(peer, 3, 4);
      expect(mock.frames("handoff_candidate_request")).toMatchObject([
        {
          sourceDeviceId: peer,
          expectedGeneration: 3,
          expectedSnapshotRevision: 4,
        },
      ]);
      yield* mock.message("handoff_candidate", {
        sourceDeviceId: peer,
        sessionId: candidate.sessionId,
        transactionId: "commit-txn",
        snapshot: candidate,
        generation: 3,
        snapshotRevision: 4,
        deadline: serverTime + 15,
        serverTime,
      });
      yield* waitFor(() => events.length === 1);
      expect(events[0]).toMatchObject({
        _tag: "handoffPrepared",
        role: "target",
        transactionId: "commit-txn",
        snapshot: candidate,
      });
      expect(yield* service.getState).toMatchObject({
        handoffPhase: "prepare",
        localSnapshot: local,
      });
      yield* service.targetReady("commit-txn");
      expect(mock.frames("target_ready")).toMatchObject([
        {
          transactionId: "commit-txn",
          generation: 3,
          snapshotRevision: 4,
          sourceDeviceId: peer,
          sessionId: candidate.sessionId,
        },
      ]);
      const committed = { ...candidate, progressSeconds: 15, isPlaying: false };
      yield* mock.message("handoff_committed", {
        transactionId: "commit-txn",
        snapshot: committed,
        newGeneration: 4,
      });
      yield* waitFor(() => events.length === 2);
      expect(events[1]).toMatchObject({
        _tag: "handoffCommitted",
        snapshot: { ...committed, generation: 4 },
        newGeneration: 4,
        autoplay: true,
      });
      expect(yield* service.getState).toMatchObject({
        handoffPhase: "committed",
        localSnapshot: committed,
        generation: 4,
      });

      yield* service.publishSnapshot({ ...committed, progressSeconds: 16, isPlaying: true });
      expect(yield* service.getState).toMatchObject({ generation: 4, snapshotRevision: 1 });
      expect(mock.frames("snapshot").at(-1)).toMatchObject({
        sessionId: committed.sessionId, generation: 4, snapshot: { isPlaying: true },
      });

      yield* service.requestHandoff(peer, 5, 1);
      const next = snapshot("next-candidate");
      yield* mock.message("handoff_candidate", {
        sourceDeviceId: peer,
        sessionId: next.sessionId,
        transactionId: "timeout-txn",
        snapshot: next,
        generation: 5,
        snapshotRevision: 1,
        deadline: serverTime + 15,
        serverTime,
      });
      yield* waitFor(() => events.length === 3);
      yield* TestClock.adjust(10_000);
      yield* service.targetReady("timeout-txn", false);
      yield* mock.message("error", {
        requestId: "unrelated-snapshot",
        code: "stale_epoch",
      });
      yield* mock.message("handoff_relinquish_pending", {
        transactionId: "timeout-txn",
        deadline: serverTime + 25,
        serverTime: serverTime + 10,
      });
      yield* TestClock.adjust(14_999);
      expect(events).toHaveLength(3);
      expect(yield* service.getState).toMatchObject({ handoffPhase: "commit" });
      yield* TestClock.adjust(1);
      yield* waitFor(() => mock.frames("handoff_status_request").length === 1);
      expect(events).toHaveLength(3);
      yield* mock.message("handoff_committed", {
        transactionId: "timeout-txn",
        snapshot: next,
        newGeneration: 6,
      });
      yield* waitFor(() => events.length === 4);
      expect(events[3]).toMatchObject({
        _tag: "handoffCommitted",
        transactionId: "timeout-txn",
        autoplay: false,
      });
      expect(yield* service.getState).toMatchObject({
        handoffPhase: "committed",
        localSnapshot: next,
        generation: 6,
      });
    }),
  ));

it("validates the Coordination schema and round-trips state and reverse host calls over duplex RPC", async () => {
  const coreRpcs = SessionRpcs.merge(CoordinationRpcs);
  const contract = validateContract(
    { core: coreRpcs, host: HostCoreRpcs },
    undefined,
    true,
  );
  expect(contract.core.channel).toBe(0);
  expect(contract.core.groups.map((group) => group.name)).toContain(
    "CoordinationClient",
  );
  expect(phase2Contract.core.requests.has("Coordination.watchState")).toBe(
    true,
  );

  const mock = mockHost();
  const frames: RpcFrame[] = [];
  const receivers = new Map<string, (frame: string) => void>();
  function transport(side: string, peer: string): RpcFrameTransport {
    return {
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
    };
  }

  const hostHandlers = HostPhase2Rpcs.toLayer({
    "Host.httpRequest": mock.http.httpRequest,
    "Host.downloadToFile": mock.http.downloadToFile,
    "Host.cancelDownload": () => Effect.void,
    "Host.wsConnect": mock.ws.connect,
    "Host.wsSend": mock.ws.send,
    "Host.wsClose": mock.ws.close,
    "Host.secureGet": ({ key }) => mock.secure.get(key),
    "Host.secureSet": ({ key, value }) => mock.secure.set(key, value),
    "Host.secureDelete": ({ key }) => mock.secure.delete(key),
    "Host.sqlExecute": () =>
      Effect.succeed({ rowsAffected: 0, lastInsertRowId: null }),
    "Host.sqlQuery": () => Effect.succeed({ columns: [], rows: [] }),
    "Host.sqlTransaction": () => Effect.succeed([]),
  });
  const coreHandlers = Layer.merge(
    SessionRpcHandlers,
    CoordinationRpcHandlers.pipe(Layer.provide(CoordinationService.layer)),
  ).pipe(
    Layer.provide(SessionScope.layer(sessionOptions)),
    Layer.provide(layerCoreHostBridge),
  );

  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const core = yield* Layer.build(
          layerDuplexProtocol(transport("core", "host"), "core"),
        );
        const host = yield* Layer.build(
          layerDuplexProtocol(transport("host", "core"), "host"),
        );
        yield* RpcServer.make(HostPhase2Rpcs).pipe(
          Effect.provide(hostHandlers),
          Effect.provide(host),
          Effect.forkScoped,
        );
        yield* RpcServer.make(coreRpcs).pipe(
          Effect.provide(coreHandlers),
          Effect.provide(core),
          Effect.forkScoped,
        );
        const client = yield* RpcClient.make(coreRpcs).pipe(
          Effect.provide(host),
        );
        expect(
          yield* Effect.flip(client["Coordination.getState"]()),
        ).toMatchObject({
          _tag: "CoordinationError",
          code: "not_signed_in",
        });
        yield* client["Session.signIn"](login);
        expect(yield* client["Coordination.getState"]()).toMatchObject({
          connectionState: "disconnected",
        });
        yield* client["Coordination.connect"](config);
        const connected = yield* client["Coordination.watchState"]().pipe(
          Stream.filter((state) => state.connectionState === "connected"),
          Stream.take(1),
          Stream.runCollect,
        );
        expect(connected).toMatchObject([
          { deviceId: "device-1", accountId: "account" },
        ]);
        const local = snapshot("remote-rpc");
        yield* client["Coordination.publishSnapshot"](local);
        expect(yield* client["Coordination.getState"]()).toMatchObject({
          localSnapshot: local,
        });
        yield* client["Coordination.disconnect"]();
        expect(mock.closed).toContain("socket-1");
        expect(frames.some(({ c, m }) => c === 0 && m._tag === "Chunk")).toBe(
          true,
        );
        expect(
          frames.some(
            ({ c, m }) =>
              c === 1 && m._tag === "Request" && m.tag === "Host.wsConnect",
          ),
        ).toBe(true);
        expect(
          frames.some(
            ({ c, m }) =>
              c === 1 && m._tag === "Request" && m.tag === "Host.secureSet",
          ),
        ).toBe(true);
      }),
    ).pipe(Effect.provide(TestClock.layer())),
  );
});

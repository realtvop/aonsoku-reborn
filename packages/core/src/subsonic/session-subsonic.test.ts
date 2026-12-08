import { createHash } from "node:crypto";
import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import {
  Cause,
  Context,
  Deferred,
  Effect,
  Fiber,
  Layer,
  Queue,
  Stream,
} from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { describe, expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import {
  HostPhase2Rpcs,
  HostError,
  HostHttp,
  type HostHttpRequest,
  type HostHttpResponse,
  HostSecureStorage,
} from "../host/index.ts";
import {
  type AccountScope,
  layerSessionSubsonic,
  PENDING_ACCOUNT_SWITCH_KEY,
  SessionRpcs,
  SessionScope,
  sessionSubsonicContract,
} from "../session/index.ts";
import { SESSION_STORAGE_KEY } from "../session/session-scope.ts";
import { authParams, SUBSONIC_SALT, signingSecret } from "./auth.ts";
import { SubsonicError } from "./models.ts";
import { SubsonicRpcs } from "./rpcs.ts";
import { SubsonicService } from "./subsonic-service.ts";

const primary = "https://primary.test/music";
const backup = "https://backup.test/s";
const login = {
  primaryServerUrl: primary,
  fallbackUrl: backup,
  username: "Listener",
  password: "音楽 & 123",
};

const server = {
  version: "1.16.1",
  type: "navidrome",
  openSubsonic: true,
};

function json(
  payload: Readonly<Record<string, unknown>>,
  status = 200,
): HostHttpResponse {
  return {
    status,
    headers: {},
    body: JSON.stringify({ "subsonic-response": payload }),
  };
}

function ok(payload: Readonly<Record<string, unknown>> = {}) {
  return Effect.succeed(json({ status: "ok", ...server, ...payload }));
}

function libraryReply(req: HostHttpRequest, title = "Track") {
  if (req.url.includes("/search3.view?")) {
    const offset = Number(new URL(req.url).searchParams.get("songOffset"));
    const songs = [{ id: "first", title: "Shared track" }, { id: "track", title, duration: 100, size: 4000 }];
    return ok({ searchResult3: { song: songs.slice(offset, offset + 1) } });
  }
  return ok();
}

function failed(code: number) {
  return json({
    ...server,
    status: "failed",
    error: { code, message: "Echoed credential in the request URL" },
  });
}

function endpoint(request: HostHttpRequest): string {
  return new URL(request.url).pathname.split("/").at(-1) ?? "";
}

function mockHost(
  send: (
    request: HostHttpRequest,
  ) => Effect.Effect<HostHttpResponse, HostError> = () => ok(),
  allowWrite: (key: string) => boolean = () => true,
) {
  const values = new Map<string, string>();
  const requests: HostHttpRequest[] = [];
  const erased: AccountScope[] = [];
  const http: HostHttp["Service"] = {
    httpRequest: (request) =>
      Effect.suspend(() => {
        requests.push(request);
        return send(request);
      }),
    downloadToFile: () => Stream.empty,
  };
  const storage: HostSecureStorage["Service"] = {
    get: (key) => Effect.sync(() => values.get(key) ?? null),
    set: (key, value) =>
      Effect.suspend(() => {
        if (!allowWrite(key))
          return Effect.fail(new HostError({ kind: "other" }));
        values.set(key, value);
        return Effect.void;
      }),
    delete: (key) =>
      Effect.sync(() => {
        values.delete(key);
      }),
  };
  const options = {
    eraseAccountData: (owner: AccountScope) =>
      Effect.sync(() => {
        erased.push(owner);
      }),
  };
  const layer = SessionScope.layer(options).pipe(
    Layer.provide(
      Layer.merge(
        Layer.succeed(HostHttp, http),
        Layer.succeed(HostSecureStorage, storage),
      ),
    ),
  );

  return { http, storage, values, requests, erased, options, layer };
}

function runSession<A, E>(
  host: ReturnType<typeof mockHost>,
  effect: Effect.Effect<A, E, SessionScope>,
) {
  return Effect.runPromise(Effect.provide(effect, host.layer));
}

const ping = Effect.flatMap(SubsonicService, (client) => client.ping());

describe("SessionScope", () => {
  it("closes active HTTP work before clearing the session", async () => {
    await Effect.runPromise(
      Effect.gen(function* () {
        const started = yield* Deferred.make<void>();
        let stopped = false;
        let calls = 0;
        const host = mockHost(() =>
          ++calls === 1
            ? ok()
            : Deferred.succeed(started, undefined).pipe(
                Effect.andThen(Effect.never),
                Effect.onInterrupt(() =>
                  Effect.sync(() => {
                    stopped = true;
                  }),
                ),
              ),
        );
        yield* Effect.gen(function* () {
          const session = yield* SessionScope;
          yield* session.signIn(login);
          const inFlight = yield* Effect.forkChild(session.run(ping));
          yield* Deferred.await(started);
          yield* session.signOut();
          expect(stopped).toBe(true);
          const result = yield* Fiber.await(inFlight);
          expect(
            result._tag === "Failure" && Cause.hasInterruptsOnly(result.cause),
          ).toBe(true);
          expect(yield* session.getState).toEqual({ _tag: "signedOut" });
          expect(host.values.get(SESSION_STORAGE_KEY)).not.toContain("secret");
          expect(yield* Effect.flip(session.run(ping))).toMatchObject({
            kind: "notSignedIn",
          });
        }).pipe(Effect.provide(host.layer));
      }),
    );
  });

  it("preserves scheme and username case, notifies watchers, and restores pending ownership", async () => {
    const host = mockHost(libraryReply);
    const nextServer = {
      ...login,
      primaryServerUrl: "http://primary.test:80/music///",
    };
    await runSession(
      host,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        const watch = yield* session.watchState.pipe(
          Stream.toQueue({ capacity: "unbounded" }),
        );
        expect(yield* Queue.take(watch)).toEqual({ _tag: "signedOut" });
        yield* session.signIn({
          ...login,
          primaryServerUrl: "HTTPS://PRIMARY.test:443/music/",
        });
        expect(yield* Queue.take(watch)).toMatchObject({
          _tag: "signedIn",
          session: {
            account: { primaryServerUrl: primary, username: login.username },
          },
        });
        expect(yield* session.signIn(nextServer)).toEqual({
          _tag: "pendingSwitch",
          pendingAccountSwitch: {
            reason: "differentServer",
            previousOwner: {
              primaryServerUrl: primary,
              username: login.username,
            },
            nextAccount: {
              primaryServerUrl: "http://primary.test/music",
              username: login.username,
            },
          },
        });
        expect(yield* Queue.take(watch)).toEqual({ _tag: "signedOut" });
        expect(yield* Queue.take(watch)).toMatchObject({
          _tag: "pendingSwitch",
        });
        expect(host.values.get(PENDING_ACCOUNT_SWITCH_KEY)).toContain(
          "differentServer",
        );
        expect(host.values.get(PENDING_ACCOUNT_SWITCH_KEY)).not.toContain(
          "secret",
        );
        expect(yield* Effect.flip(session.run(ping))).toMatchObject({
          kind: "notSignedIn",
        });
      }).pipe(Effect.scoped),
    );

    await runSession(
      host,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        expect(yield* session.getState).toMatchObject({
          _tag: "pendingSwitch",
        });
        expect(yield* session.resolveAccountSwitch("cancel")).toEqual({
          _tag: "signedOut",
        });
        expect(host.values.has(PENDING_ACCOUNT_SWITCH_KEY)).toBe(false);
        expect(host.erased).toEqual([]);
        expect(yield* session.signIn(login)).toMatchObject({
          _tag: "signedIn",
        });

        yield* session.signIn(nextServer);
        expect(yield* session.resolveAccountSwitch("keep")).toMatchObject({
          _tag: "signedIn",
          session: {
            account: { primaryServerUrl: "http://primary.test/music" },
          },
        });
        expect(host.erased).toEqual([]);

        expect(
          yield* session.signIn({ ...nextServer, username: "listener" }),
        ).toMatchObject({
          _tag: "pendingSwitch",
          pendingAccountSwitch: { reason: "differentAccount" },
        });
        expect(
          yield* Effect.flip(session.resolveAccountSwitch("keep")),
        ).toMatchObject({
          kind: "libraryBelongsToAnotherAccount",
        });
        expect(yield* session.resolveAccountSwitch("erase")).toMatchObject({
          _tag: "signedIn",
          session: { account: { username: "listener" } },
        });
        expect(host.erased).toEqual([
          {
            primaryServerUrl: "http://primary.test/music",
            username: "Listener",
          },
        ]);
        expect(host.values.has(PENDING_ACCOUNT_SWITCH_KEY)).toBe(false);
      }),
    );
  });

  it("keeps the old account admitted when only fallback answers or the primary library differs", async () => {
    const replacement = "https://replacement.test/music";
    let unavailable = true;
    let title = "Different track using the same ID";
    const host = mockHost((req) => {
      if (req.url.startsWith(`${replacement}/other/rest/`)) return libraryReply(req, "Other library");
      if (!req.url.startsWith(replacement)) return libraryReply(req);
      return unavailable ? Effect.fail(new HostError({ kind: "connection" })) : libraryReply(req, title);
    });
    await runSession(host, Effect.gen(function* () {
      const session = yield* SessionScope;
      yield* session.signIn(login);
      const verify = session.canKeepServerData(replacement);
      const keep = session.changeServer(replacement, backup, true);
      host.requests.length = 0;
      expect(yield* verify).toBe(false);
      expect(yield* Effect.flip(keep)).toMatchObject({ kind: "libraryBelongsToAnotherAccount" });
      expect(host.requests.some(({ url }) => url.startsWith(backup))).toBe(false);
      expect(yield* session.getState).toMatchObject({ session: { account: { primaryServerUrl: primary } } });
      yield* session.changeServer(replacement, backup);
      expect(yield* Effect.flip(session.resolveAccountSwitch("keep"))).toMatchObject({
        kind: "libraryBelongsToAnotherAccount",
      });
      yield* session.resolveAccountSwitch("cancel");
      yield* session.signIn(login);
      unavailable = false;
      expect(yield* verify).toBe(false);
      expect(yield* Effect.flip(keep)).toMatchObject({ kind: "libraryBelongsToAnotherAccount" });
      title = "Track";
      expect(yield* verify).toBe(true);
      expect(yield* Effect.flip(session.changeServer(`${replacement}/other`, backup, true))).toMatchObject({
        kind: "libraryBelongsToAnotherAccount",
      });
      yield* keep;
      expect(yield* session.resolveAccountSwitch("keep")).toMatchObject({
        session: { account: { primaryServerUrl: replacement }, activeUrl: replacement },
      });
    }));
  });
});

describe("ServerURLFallback", () => {
  it.each(["connection", "timeout", 502, 503, 504] as const)(
    "retries %s once and switches addresses after a successful read",
    async (failure) => {
      const host = mockHost((request) => {
        if (endpoint(request) === "ping.view") return ok();
        if (request.url.startsWith(primary)) {
          return typeof failure === "string"
            ? Effect.fail(new HostError({ kind: failure }))
            : Effect.succeed({ status: failure, headers: {}, body: "" });
        }
        return ok({ albumList2: { album: [{ id: "a", name: "Album" }] } });
      });
      await runSession(
        host,
        Effect.gen(function* () {
          const session = yield* SessionScope;
          yield* session.signIn(login);
          const albums = yield* session.run(
            Effect.flatMap(SubsonicService, (client) =>
              client.getAlbums({ type: "newest" }),
            ),
          );
          expect(albums).toMatchObject([{ id: "a", name: "Album" }]);
          const attempts = host.requests.slice(1);
          expect(
            attempts.map(({ url, timeoutMs }) => [
              new URL(url).origin,
              timeoutMs,
            ]),
          ).toEqual([
            ["https://primary.test", 10_000],
            ["https://backup.test", 30_000],
          ]);
          expect(attempts[1].url).toContain("/s/rest/getAlbumList2.view?");
          expect(yield* session.getState).toMatchObject({
            _tag: "signedIn",
            session: {
              activeUrl: backup,
              account: { primaryServerUrl: primary },
            },
          });
          yield* session.run(ping);
          expect(host.requests.at(-1)?.url).toContain(
            `${backup}/rest/ping.view?`,
          );
          expect(yield* session.updateFallbackUrl(null)).toMatchObject({
            _tag: "signedIn",
            session: { activeUrl: primary, fallbackUrl: null },
          });
        }),
      );
    },
  );

  it("does not replay possibly dispatched star or scrobble writes", async () => {
    const host = mockHost((request) => {
      switch (endpoint(request)) {
        case "star.view":
          return Effect.succeed({ status: 503, headers: {}, body: "" });
        case "scrobble.view":
          return Effect.fail(new HostError({ kind: "network" }));
        default:
          return ok();
      }
    });
    await runSession(
      host,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        yield* session.signIn(login);
        yield* session.run(
          Effect.gen(function* () {
            const client = yield* SubsonicService;
            expect(
              yield* Effect.flip(client.star({ songIds: ["s1", "s2"] })),
            ).toMatchObject({ kind: "http", code: 503 });
            expect(
              yield* Effect.flip(client.scrobble({ songId: "s2", submission: true, timeMs: 1234 })),
            ).toMatchObject({ kind: "network" });
          }),
        );
        const attempts = host.requests.slice(1);
        expect(attempts.map(endpoint)).toEqual(["star.view", "scrobble.view"]);
        expect(
          attempts.every(
            ({ url, timeoutMs }) =>
              url.startsWith(primary) && timeoutMs === 30_000,
          ),
        ).toBe(true);
        expect(new URL(attempts[0].url).searchParams.getAll("id")).toEqual([
          "s1",
          "s2",
        ]);
      }),
    );
  });

  it.each([40, 401, 403])(
    "does not fail over on authentication error %s",
    async (code) => {
      const host = mockHost((request) =>
        endpoint(request) === "ping.view"
          ? ok()
          : Effect.succeed(code === 40 ? failed(code) : json({}, code)),
      );
      await runSession(
        host,
        Effect.gen(function* () {
          const session = yield* SessionScope;
          yield* session.signIn(login);
          const error = yield* Effect.flip(
            session.run(
              Effect.flatMap(SubsonicService, (client) => client.getGenres()),
            ),
          );
          expect(error).toBeInstanceOf(SubsonicError);
          expect(error).toMatchObject({ kind: "authentication", code });
          expect(JSON.stringify(error)).not.toContain("Echoed credential");
          expect(host.requests).toHaveLength(2);
        }),
      );
    },
  );

  it("preserves caller cancellation without trying the alternate address", async () => {
    await Effect.runPromise(
      Effect.gen(function* () {
        const started = yield* Deferred.make<void>();
        let stopped = false;
        const host = mockHost((request) =>
          endpoint(request) === "ping.view"
            ? ok()
            : Deferred.succeed(started, undefined).pipe(
                Effect.andThen(Effect.never),
                Effect.onInterrupt(() =>
                  Effect.sync(() => {
                    stopped = true;
                  }),
                ),
              ),
        );
        yield* Effect.gen(function* () {
          const session = yield* SessionScope;
          yield* session.signIn(login);
          const inFlight = yield* Effect.forkChild(
            session.run(
              Effect.flatMap(SubsonicService, (client) => client.getGenres()),
            ),
          );
          yield* Deferred.await(started);
          yield* Fiber.interrupt(inFlight);
          expect(stopped).toBe(true);
          expect(host.requests).toHaveLength(2);
          expect(yield* session.getState).toMatchObject({
            _tag: "signedIn",
            session: { activeUrl: primary },
          });
        }).pipe(Effect.provide(host.layer));
      }),
    );
  });
});

it("keeps a failed sign-out retryable until the credential-free state is durable", async () => {
  let failWrite = false;
  const host = mockHost(
    undefined,
    (key) => !failWrite || key !== SESSION_STORAGE_KEY,
  );

  await runSession(
    host,
    Effect.gen(function* () {
      const session = yield* SessionScope;
      yield* session.signIn(login);
      failWrite = true;
      expect(yield* Effect.flip(session.signOut())).toMatchObject({
        kind: "storage",
      });
      expect(yield* Effect.flip(session.getState)).toMatchObject({
        kind: "storage",
      });
      expect(yield* Effect.flip(session.run(ping))).toMatchObject({
        kind: "storage",
      });
      failWrite = false;
      yield* session.signOut();
      expect(yield* session.getState).toEqual({ _tag: "signedOut" });
      expect(
        JSON.parse(host.values.get(SESSION_STORAGE_KEY) ?? "null"),
      ).toEqual({
        _tag: "signedOut",
        owner: { primaryServerUrl: primary, username: login.username },
      });
    }),
  );
  await runSession(
    host,
    Effect.gen(function* () {
      expect(yield* (yield* SessionScope).getState).toEqual({
        _tag: "signedOut",
      });
    }),
  );
});

describe("Subsonic authentication and contract", () => {
  it("matches native UTF-8 signing and negotiates legacy password auth", async () => {
    const token = createHash("md5")
      .update(login.password + SUBSONIC_SALT, "utf8")
      .digest("hex");
    expect(signingSecret(login.password, "token")).toBe(token);
    expect(signingSecret("a".repeat(80), "token")).toBe(
      createHash("md5")
        .update("a".repeat(80) + SUBSONIC_SALT)
        .digest("hex"),
    );
    expect(authParams(login.username, token, "token")).toEqual({
      u: login.username,
      v: "1.16.0",
      c: "Aonsoku",
      f: "json",
      t: token,
      s: SUBSONIC_SALT,
    });
    const host = mockHost((request) => {
      const params = new URL(request.url).searchParams;
      if (params.has("t")) {
        return Effect.succeed(
          json({
            status: "failed",
            version: "1.12.0",
            error: { code: 30 },
          }),
        );
      }
      expect(params.get("v")).toBe("1.12.0");
      expect(params.get("p")).toBe(
        `enc:${Buffer.from(login.password, "utf8").toString("hex")}`,
      );
      return ok({ version: "1.12.0", type: "subsonic", openSubsonic: false });
    });
    await runSession(
      host,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        expect(yield* session.signIn(login)).toMatchObject({
          _tag: "signedIn",
          session: {
            authType: "password",
            server: { protocolVersion: "1.12.0" },
          },
        });
        yield* session.run(ping);
        const [firstStreamUrl, secondStreamUrl] = yield* session.run(
          SubsonicService.use((service) =>
            Effect.all([
              service.buildStreamUrl("7", { format: "mp3", maxBitRate: 320 }),
              service.buildStreamUrl("7", { format: "mp3", maxBitRate: 320 }),
            ]),
          ),
        );
        expect(firstStreamUrl).toBe(secondStreamUrl);
        expect(host.requests).toHaveLength(3);
        expect(host.requests.every(({ url }) => url.startsWith(primary))).toBe(
          true,
        );
        expect(host.values.get(SESSION_STORAGE_KEY)).not.toContain(
          login.password,
        );
      }),
    );
  });

  it("validates all three RPC groups with the native code generator", () => {
    const validated = validateContract(
      { core: SessionRpcs.merge(SubsonicRpcs), host: HostPhase2Rpcs },
      "Phase2",
      true,
    );
    expect(validated.core.groups.map(({ rpcs }) => rpcs.length)).toEqual([
      10, 28,
    ]);
    expect(validated.host.groups.flatMap(({ rpcs }) => rpcs)).toHaveLength(12);
  });

  it("round-trips queries, errors, state updates, and reverse HTTP interruption", async () => {
    const frames: RpcFrame[] = [];
    const receivers = new Map<string, (frame: string) => void>();
    function transport(side: string, peer: string): RpcFrameTransport {
      return {
        sendFrame(frame) {
          frames.push(jsonFrameSerialization.decode(frame));
          receivers.get(peer)?.(frame);
        },
        onFrame(handler) {
          receivers.set(side, handler);
          return () => {
            receivers.delete(side);
          };
        },
      };
    }

    await Effect.runPromise(
      Effect.scoped(
        Effect.gen(function* () {
          const started = yield* Deferred.make<void>();
          const interrupted = yield* Deferred.make<void>();
          const host = mockHost((request) => {
            const query = new URL(request.url).searchParams;
            if (endpoint(request) !== "getAlbum.view") return ok();
            switch (query.get("id")) {
              case "wait":
                return Deferred.succeed(started, undefined).pipe(
                  Effect.andThen(Effect.never),
                  Effect.onInterrupt(() =>
                    Effect.asVoid(Deferred.succeed(interrupted, undefined)),
                  ),
                );
              case "missing":
                return Effect.succeed(failed(70));
              default:
                return ok({
                  album: {
                    id: 7,
                    name: "棚",
                    song: { id: "song", title: "音楽", duration: "172" },
                  },
                });
            }
          });
          const handlers = HostPhase2Rpcs.toLayer({
            "Host.httpRequest": host.http.httpRequest,
            "Host.downloadToFile": host.http.downloadToFile,
            "Host.cancelDownload": () => Effect.void,
            "Host.wsConnect": () => Stream.empty,
            "Host.wsSend": () => Effect.void,
            "Host.wsClose": () => Effect.void,
            "Host.secureGet": ({ key }) => host.storage.get(key),
            "Host.secureSet": ({ key, value }) => host.storage.set(key, value),
            "Host.secureDelete": ({ key }) => host.storage.delete(key),
            "Host.sqlExecute": () =>
              Effect.succeed({ rowsAffected: 0, lastInsertRowId: null }),
            "Host.sqlQuery": () => Effect.succeed({ columns: [], rows: [] }),
            "Host.sqlTransaction": () => Effect.succeed([]),
          });
          const core = yield* Layer.build(
            layerDuplexProtocol(transport("core", "app"), "core"),
          );
          const app = yield* Layer.build(
            layerDuplexProtocol(transport("app", "core"), "host"),
          );

          yield* RpcServer.make(HostPhase2Rpcs).pipe(
            Effect.provide(handlers),
            Effect.provideService(
              RpcServer.Protocol,
              Context.get(app, RpcServer.Protocol),
            ),
            Effect.forkScoped,
          );
          const rpcs = sessionSubsonicContract.core;
          yield* RpcServer.make(rpcs).pipe(
            Effect.provide(layerSessionSubsonic(host.options)),
            Effect.provide(core),
            Effect.forkScoped,
          );
          const rpc = yield* RpcClient.make(rpcs).pipe(Effect.provide(app));

          const watch = yield* rpc["Session.watchState"](undefined, {
            asQueue: true,
          });
          expect(yield* Queue.take(watch)).toEqual({ _tag: "signedOut" });
          const state = yield* rpc["Session.signIn"](login);
          expect(state).toMatchObject({
            _tag: "signedIn",
            session: { authType: "token" },
          });
          expect(yield* Queue.take(watch)).toEqual(state);
          expect(yield* rpc["Subsonic.getAlbum"]({ id: "7" })).toMatchObject({
            album: { id: "7", name: "棚" },
            songs: [{ id: "song", title: "音楽", duration: 172 }],
          });
          const error = yield* Effect.flip(
            rpc["Subsonic.getAlbum"]({ id: "missing" }),
          );
          expect(error).toBeInstanceOf(SubsonicError);
          expect(error).toMatchObject({ kind: "server", code: 70 });
          expect(JSON.stringify(error)).not.toContain("Echoed credential");

          const blocked = yield* Effect.forkChild(
            rpc["Subsonic.getAlbum"]({ id: "wait" }),
          );
          yield* Deferred.await(started);
          yield* rpc["Session.signOut"]();
          yield* Deferred.await(interrupted);
          const exit = yield* Fiber.await(blocked);
          expect(
            exit._tag === "Failure" && Cause.hasInterruptsOnly(exit.cause),
          ).toBe(true);
          expect(yield* Queue.take(watch)).toEqual({ _tag: "signedOut" });
          expect(
            frames.some(({ c, m }) => c === 1 && m._tag === "Interrupt"),
          ).toBe(true);
          expect(
            host.requests.filter(
              (request) =>
                new URL(request.url).searchParams.get("id") === "wait",
            ),
          ).toHaveLength(1);
        }),
      ),
    );
  });
});

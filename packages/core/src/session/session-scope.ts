import {
  Context,
  Effect,
  Exit,
  Fiber,
  Layer,
  Schema,
  Scope,
  Semaphore,
  Stream,
  SubscriptionRef,
} from "effect";
import { HostHttp, HostSecureStorage } from "../host/index.ts";
import { makeQueueService, type QueueService } from "../queue/queue-service.ts";
import { authParams, SubsonicCredentials } from "../subsonic/auth.ts";
import { authenticate, request } from "../subsonic/client.ts";
import { SubsonicError } from "../subsonic/models.ts";
import { serverInfo } from "../subsonic/response.ts";
import { serverURLFallback } from "../subsonic/server-url-fallback.ts";
import { SubsonicService } from "../subsonic/subsonic-service.ts";
import { AccountScope, normalizeServerUrl, sameAccount } from "./account.ts";
import {
  type AccountSwitchDecision,
  PENDING_ACCOUNT_SWITCH_KEY,
  type PendingAccountSwitch,
  SessionError,
  type SessionState,
  type SignInInput,
} from "./models.ts";

export const SESSION_STORAGE_KEY = "session.state.v1";

// Ownership and admissible credentials share a secure-storage value so a
// partial write can never attach one account's library to another account.
const StoredSession = Schema.Union([
  Schema.TaggedStruct("signedOut", { owner: Schema.NullOr(AccountScope) }),
  Schema.TaggedStruct("signedIn", { credentials: SubsonicCredentials }),
  Schema.TaggedStruct("pendingSwitch", {
    owner: AccountScope,
    credentials: SubsonicCredentials,
    keepApproved: Schema.optional(Schema.Boolean),
  }),
]);
type StoredSession = typeof StoredSession.Type;
type StoredPending = Extract<StoredSession, { _tag: "pendingSwitch" }>;
const decodeStored = Schema.decodeUnknownSync(StoredSession);

export interface SessionScopeOptions {
  /** Erase the owner's persisted account data. The adapter must support retries. */
  readonly eraseAccountData: (
    owner: AccountScope,
  ) => Effect.Effect<void, SessionError>;
  readonly keepAccountData?: (
    owner: AccountScope,
    next: AccountScope,
  ) => Effect.Effect<void, SessionError>;
}

interface ActiveSession {
  readonly scope: Scope.Closeable;
  readonly service: SubsonicService["Service"];
  readonly queue: QueueService["Service"];
  credentials: SubsonicCredentials;
}

const signedOut = { _tag: "signedOut" } as const;

function pendingSwitch(record: StoredPending): PendingAccountSwitch {
  const nextAccount = record.credentials.account;
  return {
    reason:
      record.owner.username === nextAccount.username
        ? "differentServer"
        : "differentAccount",
    previousOwner: record.owner,
    nextAccount,
  };
}

function publicState(record: StoredSession): SessionState {
  switch (record._tag) {
    case "signedOut":
      return signedOut;
    case "pendingSwitch":
      return {
        _tag: "pendingSwitch",
        pendingAccountSwitch: pendingSwitch(record),
      };
    case "signedIn": {
      const { account, fallbackUrl, activeUrl, authType, server } =
        record.credentials;
      return {
        _tag: "signedIn",
        session: { account, fallbackUrl, activeUrl, authType, server },
      };
    }
  }
}

function parseFallback(value: string | null | undefined, primary: string) {
  if (!value?.trim()) return Effect.succeed(null);
  const url = normalizeServerUrl(value);
  return url === null
    ? Effect.fail(new SessionError({ kind: "invalidServerUrl" }))
    : Effect.succeed(url === primary ? null : url);
}

// Joiners own caller cancellation, while the session owns teardown of all
// concurrent work, including requests whose callers have not been cancelled.
function runInScope<A, E, R>(
  scope: Scope.Closeable,
  effect: Effect.Effect<A, E, R>,
) {
  return Effect.uninterruptibleMask((restore) =>
    Effect.gen(function* () {
      const fiber = yield* Effect.forkIn(effect, scope);
      return yield* restore(Fiber.join(fiber)).pipe(
        Effect.onInterrupt(() => Fiber.interrupt(fiber)),
      );
    }),
  );
}

function makeSessionScope(options: SessionScopeOptions) {
  return Effect.gen(function* () {
    const http = yield* HostHttp;
    const secureStorage = yield* HostSecureStorage;
    const semaphore = yield* Semaphore.make(1);
    const locked = <A, E, R>(effect: Effect.Effect<A, E, R>) =>
      semaphore.withPermit(Effect.uninterruptible(effect));

    function storage<A>(effect: Effect.Effect<A, unknown>) {
      return Effect.mapError(
        effect,
        () => new SessionError({ kind: "storage" }),
      );
    }

    // Restore on the first account operation. Queue and Lyrics can serve
    // requests even while the host credential store is locked or unavailable.
    let record: StoredSession = { ...signedOut, owner: null };
    let restored = false;
    let stopPending = false;
    let shuttingDown = false;
    const state = yield* SubscriptionRef.make(publicState(record));
    const signedOutQueue = yield* makeQueueService();
    const visibleQueue = yield* SubscriptionRef.make(signedOutQueue);

    let active: ActiveSession | undefined;
    let attempt: Scope.Closeable | undefined;

    function persist(next: StoredSession) {
      return storage(
        secureStorage.set(SESSION_STORAGE_KEY, JSON.stringify(next)),
      );
    }

    function publish(next: StoredSession) {
      return Effect.gen(function* () {
        record = next;
        if (
          next._tag !== "signedOut" ||
          SubscriptionRef.getUnsafe(state)._tag !== "signedOut"
        ) {
          yield* SubscriptionRef.set(state, publicState(next));
        }
        return SubscriptionRef.getUnsafe(state);
      });
    }

    function closeScope(scope: Scope.Closeable | undefined) {
      return scope ? Scope.close(scope, Exit.void) : Effect.void;
    }

    function closeSessions() {
      return Effect.gen(function* () {
        const running = active?.scope;
        const signingIn = attempt;
        active = undefined;
        attempt = undefined;
        if (running) yield* SubscriptionRef.set(visibleQueue, signedOutQueue);
        yield* closeScope(running);
        yield* closeScope(signingIn);
      });
    }

    function stopSession() {
      return Effect.gen(function* () {
        const owner =
          record._tag === "signedIn"
            ? record.credentials.account
            : record.owner;
        const next = { ...signedOut, owner };
        yield* closeSessions();
        stopPending = true;
        yield* persist(next);
        stopPending = false;
        yield* publish(next);
        yield* storage(secureStorage.delete(PENDING_ACCOUNT_SWITCH_KEY));
        return owner;
      });
    }

    function setActiveCredentials(
      current: ActiveSession,
      credentials: SubsonicCredentials,
    ) {
      return Effect.gen(function* () {
        const next = { _tag: "signedIn", credentials } as const;
        yield* persist(next);
        current.credentials = credentials;
        return yield* publish(next);
      });
    }

    function startSession(credentials: SubsonicCredentials, restore = false) {
      return Effect.gen(function* () {
        const scope = yield* Scope.make();
        return yield* Effect.gen(function* () {
          const routing = {
            credentials: () => current.credentials,
            activate: (
              url: string,
              original: SubsonicCredentials,
            ): Effect.Effect<void, SubsonicError> => Effect.suspend(() =>
              active !== current ? Effect.void : semaphore.withPermit(
                Effect.gen(function* () {
                  if (active !== current || current.credentials !== original)
                    return;
                  yield* setActiveCredentials(current, {
                    ...original,
                    activeUrl: url,
                  });
                }),
              ).pipe(
                Effect.mapError(() => new SubsonicError({ kind: "storage" })),
              ),
            ),
          };
          const context = yield* Layer.buildWithScope(
            SubsonicService.layer(routing),
            scope,
          ).pipe(Effect.provideService(HostHttp, http));
          const current: ActiveSession = {
            scope,
            service: Context.get(context, SubsonicService),
            queue: yield* makeQueueService().pipe(Effect.provideService(Scope.Scope, scope)),
            credentials,
          };
          yield* Scope.addFinalizer(scope, Effect.ignore(current.queue.clear));
          if (!restore) yield* persist({ _tag: "signedIn", credentials });
          yield* Effect.ignore(signedOutQueue.clear);
          active = current;
          yield* SubscriptionRef.set(visibleQueue, current.queue);
          return yield* publish({ _tag: "signedIn", credentials });
        }).pipe(
          Effect.onExit((exit) =>
            Exit.isFailure(exit) ? closeScope(scope) : Effect.void,
          ),
        );
      });
    }

    function completeKeep(pending: StoredPending) {
      return Effect.gen(function* () {
        if (options.keepAccountData) {
          yield* options.keepAccountData(pending.owner, pending.credentials.account);
        }
        yield* storage(secureStorage.delete(PENDING_ACCOUNT_SWITCH_KEY));
        return yield* startSession(pending.credentials);
      });
    }

    const restore = Effect.gen(function* () {
      if (shuttingDown) return yield* new SessionError({ kind: "notSignedIn" });
      if (!restored) {
        const saved = yield* storage(secureStorage.get(SESSION_STORAGE_KEY));
        const next =
          saved === null
            ? { ...signedOut, owner: null }
            : yield* Effect.try({
                try: () => decodeStored(JSON.parse(saved)),
                catch: () => new SessionError({ kind: "storage" }),
              });
        if (next._tag === "signedIn") yield* startSession(next.credentials, true);
        else yield* publish(next);
        restored = true;
      }
      if (record._tag === "pendingSwitch" && record.keepApproved) {
        yield* completeKeep(record);
      }
    });
    const ready = Effect.andThen(
      restore,
      Effect.suspend(() =>
        stopPending
          ? Effect.fail(new SessionError({ kind: "storage" }))
          : Effect.void,
      ),
    );

    const shutdown = locked(Effect.gen(function* () {
      shuttingDown = true;
      yield* closeSessions();
      yield* Effect.ignore(signedOutQueue.clear);
      yield* SubscriptionRef.set(state, signedOut);
    }));
    yield* Effect.addFinalizer(() => shutdown);
    const restoreQueue = Effect.ignore(ready);

    return {
      getState: locked(Effect.andThen(ready, SubscriptionRef.get(state))),
      watchState: Stream.unwrap(
        Effect.as(locked(ready), SubscriptionRef.changes(state)),
      ),
      signIn: (input: SignInInput) =>
        Effect.gen(function* () {
          const username = input.username.trim();
          if (!username)
            return yield* new SessionError({ kind: "invalidAccount" });
          const primaryServerUrl = normalizeServerUrl(input.primaryServerUrl);
          if (!primaryServerUrl)
            return yield* new SessionError({ kind: "invalidServerUrl" });
          const account = { primaryServerUrl, username };
          const fallbackUrl = yield* parseFallback(
            input.fallbackUrl,
            primaryServerUrl,
          );

          return yield* Effect.acquireUseRelease(
            locked(
              Effect.gen(function* () {
                yield* restore;
                yield* stopSession();
                attempt = yield* Scope.make();
                return attempt;
              }),
            ),
            (scope) =>
              runInScope(
                scope,
                authenticate(http, account, fallbackUrl, input.password),
              ).pipe(
                Effect.flatMap((credentials) =>
                  locked(
                    Effect.gen(function* () {
                      if (attempt !== scope) return yield* Effect.interrupt;
                      if (record._tag !== "signedOut")
                        return yield* Effect.interrupt;
                      const owner = record.owner;
                      if (!owner || sameAccount(owner, account))
                        return yield* startSession(credentials);
                      const next = {
                        _tag: "pendingSwitch",
                        owner,
                        credentials,
                      } as const;
                      yield* storage(
                        secureStorage.set(
                          PENDING_ACCOUNT_SWITCH_KEY,
                          JSON.stringify(pendingSwitch(next)),
                        ),
                      );
                      yield* persist(next);
                      return yield* publish(next);
                    }),
                  ),
                ),
              ),
            (scope) =>
              locked(
                Effect.gen(function* () {
                  if (attempt !== scope) return;
                  attempt = undefined;
                  yield* closeScope(scope);
                }),
              ),
          );
        }),
      resolveAccountSwitch: (decision: AccountSwitchDecision) =>
        locked(
          Effect.gen(function* () {
            yield* restore;
            if (stopPending && decision !== "cancel") yield* ready;
            if (record._tag !== "pendingSwitch")
              return yield* SubscriptionRef.get(state);
            if (decision === "cancel") {
              yield* stopSession();
              return signedOut;
            }
            if (
              decision === "keep" &&
              pendingSwitch(record).reason === "differentAccount"
            ) {
              return yield* new SessionError({
                kind: "libraryBelongsToAnotherAccount",
              });
            }
            yield* closeSessions();
            if (decision === "keep") {
              // Secure storage and SQLite commit separately. Record the approved
              // decision first so a later launch can repeat an interrupted move.
              const approved = { ...record, keepApproved: true };
              yield* persist(approved);
              record = approved;
              return yield* completeKeep(approved);
            }
            yield* options.eraseAccountData(record.owner);
            yield* storage(secureStorage.delete(PENDING_ACCOUNT_SWITCH_KEY));
            return yield* startSession(record.credentials);
          }),
        ),
      updateFallbackUrl: (value: string | null) =>
        Effect.gen(function* () {
          const current = yield* locked(Effect.gen(function* () {
            yield* ready;
            if (record._tag === "pendingSwitch") {
              return yield* new SessionError({ kind: "decisionPending" });
            }
            if (!active)
              return yield* new SessionError({ kind: "notSignedIn" });
            return active;
          }));
          const previous = current.credentials;
          const { account, secret, authType, server } = previous;
          const fallbackUrl = yield* parseFallback(value, account.primaryServerUrl);
          const signed = authParams(account.username, secret, authType, server.protocolVersion);
          const route = yield* runInScope(current.scope, serverURLFallback(
            { ...account, fallbackUrl, activeUrl: account.primaryServerUrl },
            true,
            (url, timeoutMs) => request(http, url, "ping", signed, [], timeoutMs),
          )).pipe(Effect.mapError(() => new SessionError({ kind: "invalidServerUrl" })));
          return yield* locked(Effect.gen(function* () {
            if (active !== current || current.credentials.fallbackUrl !== previous.fallbackUrl) {
              return yield* Effect.interrupt;
            }
            return yield* setActiveCredentials(current, {
              ...previous, fallbackUrl, activeUrl: route.activeUrl, server: serverInfo(route.value),
            });
          }));
        }),
      changeServer: (primary: string, fallback: string | null) =>
        Effect.gen(function* () {
          const primaryServerUrl = normalizeServerUrl(primary);
          if (!primaryServerUrl)
            return yield* new SessionError({ kind: "invalidServerUrl" });
          const fallbackUrl = yield* parseFallback(fallback, primaryServerUrl);
          const current = yield* locked(
            Effect.andThen(
              ready,
              Effect.sync(() => active),
            ),
          );
          if (!current) return yield* new SessionError({ kind: "notSignedIn" });
          const previous = current.credentials;
          const { account, secret, authType, server } = previous;
          const nextAccount = { ...account, primaryServerUrl };
          if (sameAccount(account, nextAccount))
            return yield* new SessionError({ kind: "invalidServerUrl" });
          const signed = authParams(
            account.username,
            secret,
            authType,
            server.protocolVersion,
          );
          const route = yield* runInScope(
            current.scope,
            serverURLFallback(
              { ...nextAccount, fallbackUrl, activeUrl: primaryServerUrl },
              true,
              (url, timeoutMs) =>
                request(http, url, "ping", signed, [], timeoutMs),
            ),
          );
          return yield* locked(
            Effect.gen(function* () {
              if (
                active !== current ||
                current.credentials.fallbackUrl !== previous.fallbackUrl
              )
                return yield* Effect.interrupt;
              const next = {
                _tag: "pendingSwitch",
                owner: account,
                credentials: {
                  ...previous,
                  account: nextAccount,
                  fallbackUrl,
                  activeUrl: route.activeUrl,
                  server: serverInfo(route.value),
                },
              } as const;
              yield* persist(next);
              yield* closeSessions();
              return yield* publish(next);
            }),
          );
        }),
      eraseAccount: locked(
        Effect.gen(function* () {
          yield* restore;
          const owner = yield* stopSession();
          if (!owner) return;
          yield* options.eraseAccountData(owner);
          const next = { ...signedOut, owner: null };
          yield* persist(next);
          yield* publish(next);
        }),
      ),
      signOut: () =>
        Effect.asVoid(locked(Effect.andThen(restore, stopSession()))),
      shutdown,
      withQueue: <A, E>(use: (queue: QueueService["Service"]) => Effect.Effect<A, E>) =>
        locked(Effect.andThen(restoreQueue, Effect.suspend(() =>
          use(active?.queue ?? signedOutQueue),
        ))),
      watchQueue: Stream.unwrap(Effect.as(locked(restoreQueue),
        SubscriptionRef.changes(visibleQueue).pipe(
          Stream.switchMap((queue) => queue.watchState),
        ),
      )),
      withAccount: <A, E, R>(
        use: (
          credentials: SubsonicCredentials,
          scope: Scope.Scope,
          subsonic: SubsonicService["Service"],
          queue: QueueService["Service"],
        ) => Effect.Effect<A, E, R>,
      ): Effect.Effect<A, E | SessionError, R> =>
        Effect.andThen(
          locked(ready),
          Effect.suspend<A, E | SessionError, R>(() => {
            const session = active;
            return session
              ? runInScope(
                  session.scope,
                  use(session.credentials, session.scope, session.service, session.queue),
                )
              : Effect.fail(new SessionError({ kind: "notSignedIn" }));
          }),
        ),
      run: <A, E, R>(
        effect: Effect.Effect<A, E, R>,
      ): Effect.Effect<A, E | SubsonicError, Exclude<R, SubsonicService>> =>
        Effect.andThen(
          locked(ready).pipe(
            Effect.mapError(() => new SubsonicError({ kind: "storage" })),
          ),
          Effect.suspend(
            (): Effect.Effect<
              A,
              E | SubsonicError,
              Exclude<R, SubsonicService>
            > => {
              const session = active;
              return session
                ? runInScope(
                    session.scope,
                    Effect.provideService(
                      effect,
                      SubsonicService,
                      session.service,
                    ),
                  )
                : Effect.fail(new SubsonicError({ kind: "notSignedIn" }));
            },
          ),
        ),
    };
  });
}

export class SessionScope extends Context.Service<
  SessionScope,
  Effect.Success<ReturnType<typeof makeSessionScope>>
>()("@aonsoku/core/SessionScope") {
  static layer(options: SessionScopeOptions) {
    return Layer.effect(SessionScope, makeSessionScope(options));
  }
}

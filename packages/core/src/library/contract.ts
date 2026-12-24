import { Effect, Layer, Semaphore } from "effect";
import { CoordinationService } from "../coordination/coordination-service.ts";
import { transferPreferenceDocuments } from "../coordination/preference-store.ts";
import {
  CoordinationRpcHandlers,
  CoordinationRpcs,
} from "../coordination/rpcs.ts";
import { HostError, HostFileSystem, HostHttp, layerCoreHostBridge } from "../host/index.ts";
import { OfflineRpcHandlers, OfflineService } from "../offline/index.ts";
import { eraseOfflineAccount, transferOfflineAccount } from "../offline/store.ts";
import { PlaybackOrchestrator, PlaybackRpcHandlers } from "../playback/index.ts";
import { erasePlaybackAccount } from "../playback/persistence.ts";
import { SessionQueueRpcHandlers } from "../queue/rpcs.ts";
import sessionContract from "../session/contract.ts";
import { SessionError } from "../session/models.ts";
import { SessionRpcHandlers } from "../session/rpcs.ts";
import {
  SessionScope,
  type SessionScopeOptions,
} from "../session/session-scope.ts";
import { makeSubsonicRpcHandlers } from "../subsonic/rpcs.ts";
import { HomeCarousel } from "./home-carousel.ts";
import { eraseLibraryAccount, LibraryService } from "./library-service.ts";
import {
  LibraryRpcHandlers,
  LibraryRpcs,
  SyncRpcHandlers,
  SyncRpcs,
} from "./rpcs.ts";
import { migrateLibrarySchema } from "./schema.ts";
import { CoreSqlClient } from "./sql-client.ts";
import { SyncService } from "./sync-service.ts";

const contract = {
  core: sessionContract.core.merge(LibraryRpcs, SyncRpcs, CoordinationRpcs),
  host: sessionContract.host,
};
export default contract;

const layerMigratingSqlClient = Layer.effect(
  CoreSqlClient,
  Effect.gen(function* () {
    const sql = yield* CoreSqlClient;
    const gate = yield* Semaphore.make(1);
    let ready = false;
    const initialize = Effect.suspend(() =>
      ready
        ? Effect.void
        : gate.withPermit(
            Effect.suspend(() =>
              ready
                ? Effect.void
                : migrateLibrarySchema.pipe(
                    Effect.provideService(CoreSqlClient, sql),
                    Effect.mapError((error) =>
                      error instanceof HostError
                        ? error
                        : new HostError({ kind: "other" }),
                    ),
                    Effect.tap(() =>
                      Effect.sync(() => {
                        ready = true;
                      }),
                    ),
                  ),
            ),
          ),
    );
    return CoreSqlClient.of({
      query: (statement, row) =>
        Effect.andThen(initialize, sql.query(statement, row)),
      execute: (statement) =>
        Effect.andThen(initialize, sql.execute(statement)),
      transaction: (statements) =>
        Effect.andThen(initialize, sql.transaction(statements)),
    });
  }),
).pipe(Layer.provide(CoreSqlClient.layer));

const withLibraryServices = <E, R>(sql: Layer.Layer<CoreSqlClient, E, R>) =>
  Layer.merge(HomeCarousel.layer, SyncService.layer).pipe(
    Layer.provideMerge(LibraryService.layer),
    Layer.provideMerge(sql),
  );
export const layerLibrary = withLibraryServices(
  CoreSqlClient.layer.pipe(
    Layer.tap((context) => migrateLibrarySchema.pipe(Effect.provide(context))),
  ),
);

function layerLibrarySession(options: SessionScopeOptions) {
  return Layer.unwrap(
    Effect.gen(function* () {
      const sql = yield* CoreSqlClient;
      return SessionScope.layer({
        keepAccountData: options.keepAccountData,
        eraseAccountData: (owner) =>
          eraseLibraryAccount(owner).pipe(
            Effect.provideService(CoreSqlClient, sql),
            Effect.mapError(
              () => new SessionError({ kind: "accountDataEraseFailed" }),
            ),
            Effect.andThen(options.eraseAccountData(owner)),
          ),
      });
    }),
  );

}

const phase2Handlers = Layer.mergeAll(
  SessionRpcHandlers,
  makeSubsonicRpcHandlers((client, target, starred) =>
    Effect.flatMap(LibraryService, (library) =>
      library.annotateFavorites(client, target, starred),
    ),
  ),
  LibraryRpcHandlers,
  SyncRpcHandlers,
);

export function layerPhase2Handlers(options: SessionScopeOptions) {
  return phase2Handlers.pipe(
    Layer.merge(CoordinationRpcHandlers.pipe(Layer.provide(CoordinationService.layer))),
    Layer.provide(layerLibrarySession(options)),
    Layer.provide(withLibraryServices(layerMigratingSqlClient)),
  );
}

function layerPhase3Session(options: SessionScopeOptions) {
  const session = Layer.unwrap(
    Effect.gen(function* () {
      const fs = yield* HostFileSystem;
      const http = yield* HostHttp;
      const sql = yield* CoreSqlClient;
      return layerLibrarySession({
        keepAccountData: (owner, next) =>
          transferOfflineAccount(sql, owner, next).pipe(
            Effect.andThen(transferPreferenceDocuments(sql, owner, next)),
            Effect.mapError(() => new SessionError({ kind: "storage" })),
          ),
        eraseAccountData: (owner) =>
          eraseOfflineAccount(owner, fs, http).pipe(
            Effect.andThen(erasePlaybackAccount(owner)),
            Effect.provideService(CoreSqlClient, sql),
            Effect.mapError(
              () => new SessionError({ kind: "accountDataEraseFailed" }),
            ),
            Effect.andThen(options.eraseAccountData(owner)),
          ),
      });
    }),
  );
  return session.pipe(Layer.provideMerge(withLibraryServices(layerMigratingSqlClient)));
}

export function layerPhase3Handlers(options: SessionScopeOptions) {
  return Layer.mergeAll(
    phase2Handlers,
    OfflineRpcHandlers.pipe(Layer.provide(OfflineService.layer)),
    CoordinationRpcHandlers.pipe(Layer.provide(CoordinationService.layer)),
  ).pipe(Layer.provide(layerPhase3Session(options)));
}

/** `extra`: handlers outside the account scope that use its session. */
export function layerPhase3PlaybackHandlers<A = never, E = never, R = never>(
  options: SessionScopeOptions,
  extra?: Layer.Layer<A, E, R>,
) {
  return Layer.mergeAll(
    phase2Handlers,
    OfflineRpcHandlers,
    SessionQueueRpcHandlers,
    PlaybackRpcHandlers,
    CoordinationRpcHandlers.pipe(Layer.provide(Layer.unwrap(Effect.map(
      PlaybackOrchestrator,
      (playback) => CoordinationService.layerWithEpisodeOwnership(playback.setEpisodeOwnership),
    )))),
    extra ?? (Layer.empty as unknown as Layer.Layer<A, E, R>),
  ).pipe(
    Layer.provide(PlaybackOrchestrator.layer),
    Layer.provide(OfflineService.layer),
    Layer.provide(layerPhase3Session(options)),
  );
}

export function layerPhase2Core(options: SessionScopeOptions) {
  return layerPhase2Handlers(options).pipe(Layer.provide(layerCoreHostBridge));
}

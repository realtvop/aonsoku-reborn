import { Effect, Layer } from "effect";
import { CoordinationService } from "../coordination/coordination-service.ts";
import {
  CoordinationRpcHandlers,
  CoordinationRpcs,
} from "../coordination/rpcs.ts";
import { layerCoreHostBridge } from "../host/index.ts";
import sessionContract from "../session/contract.ts";
import { SessionError } from "../session/models.ts";
import { SessionRpcHandlers } from "../session/rpcs.ts";
import {
  SessionScope,
  type SessionScopeOptions,
} from "../session/session-scope.ts";
import { SubsonicRpcHandlers } from "../subsonic/rpcs.ts";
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

export const layerLibrary = Layer.merge(
  HomeCarousel.layer,
  SyncService.layer,
).pipe(
  Layer.provideMerge(LibraryService.layer),
  Layer.provideMerge(
    CoreSqlClient.layer.pipe(
      Layer.tap((context) =>
        migrateLibrarySchema.pipe(Effect.provide(context)),
      ),
    ),
  ),
);

export function layerPhase2Handlers(options: SessionScopeOptions) {
  const session = Layer.unwrap(
    Effect.gen(function* () {
      const sql = yield* CoreSqlClient;
      return SessionScope.layer({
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

  return Layer.mergeAll(
    SessionRpcHandlers,
    SubsonicRpcHandlers,
    LibraryRpcHandlers,
    SyncRpcHandlers,
    CoordinationRpcHandlers.pipe(Layer.provide(CoordinationService.layer)),
  ).pipe(Layer.provide(session), Layer.provide(layerLibrary));
}

export function layerPhase2Core(options: SessionScopeOptions) {
  return layerPhase2Handlers(options).pipe(Layer.provide(layerCoreHostBridge));
}

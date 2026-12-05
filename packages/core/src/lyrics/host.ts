import { Context, Effect, Layer, Schema } from "effect";
import { Rpc, RpcClient, RpcGroup } from "effect/rpc";
import {
  HostHttp as CoreHostHttp,
  type HostHttpRequest,
  HostHttpRequestRpc,
  type HostHttpResponse,
} from "../host/http.ts";
import {
  LyricsChoice,
  LyricsError,
  LyricsText,
  StructuredLyricsTrack,
} from "./models.ts";

export { HostHttpRequest, HostHttpResponse } from "../host/http.ts";

// The Phase 1 native adapters still speak the LyricsError HTTP contract.
export class HostHttp extends Context.Service<
  HostHttp,
  {
    readonly httpRequest: (
      request: HostHttpRequest,
    ) => Effect.Effect<HostHttpResponse, LyricsError>;
  }
>()("@aonsoku/core/HostLyricsHttp") {}

const SongId = { songId: Schema.String };
const SongKey = { songKey: Schema.String };
const TextCacheKey = { ...SongKey, cacheKey: Schema.String };

export const HostLyricsStorageRpcs = RpcGroup.make(
  Rpc.make("HostLyrics.getStructured", {
    payload: SongId,
    success: Schema.Array(StructuredLyricsTrack),
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.saveStructured", {
    payload: { ...SongId, tracks: Schema.Array(StructuredLyricsTrack) },
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.getCachedText", {
    payload: TextCacheKey,
    success: Schema.NullOr(LyricsText),
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.saveCachedText", {
    payload: { ...TextCacheKey, text: LyricsText },
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.getChoice", {
    payload: SongKey,
    success: Schema.NullOr(LyricsChoice),
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.saveChoice", {
    payload: {
      ...SongKey,
      choice: Schema.NullOr(LyricsChoice),
      maxChoices: Schema.Int,
    },
    error: LyricsError,
  }),
  Rpc.make("HostLyrics.clearSongData", {
    payload: { ...SongId, ...SongKey },
    error: LyricsError,
  }),
);

export const HostLyricsRpcs = HostLyricsStorageRpcs.merge(
  RpcGroup.make(HostHttpRequestRpc.setError(LyricsError)),
);

export class HostLyricsStorage extends Context.Service<
  HostLyricsStorage,
  {
    readonly getStructured: (key: {
      readonly songId: string;
    }) => Effect.Effect<readonly StructuredLyricsTrack[], LyricsError>;
    readonly saveStructured: (entry: {
      readonly songId: string;
      readonly tracks: readonly StructuredLyricsTrack[];
    }) => Effect.Effect<void, LyricsError>;
    readonly getCachedText: (key: {
      readonly songKey: string;
      readonly cacheKey: string;
    }) => Effect.Effect<LyricsText | null, LyricsError>;
    readonly saveCachedText: (entry: {
      readonly songKey: string;
      readonly cacheKey: string;
      readonly text: LyricsText;
    }) => Effect.Effect<void, LyricsError>;
    readonly getChoice: (key: {
      readonly songKey: string;
    }) => Effect.Effect<LyricsChoice | null, LyricsError>;
    /** Store or remove the entry and retain only the newest maxChoices entries, atomically. */
    readonly saveChoice: (entry: {
      readonly songKey: string;
      readonly choice: LyricsChoice | null;
      readonly maxChoices: number;
    }) => Effect.Effect<void, LyricsError>;
    /** Remove cached structured and text lyrics for a song. */
    readonly clearSongData: (key: {
      readonly songId: string;
      readonly songKey: string;
    }) => Effect.Effect<void, LyricsError>;
  }
>()("@aonsoku/core/HostLyricsStorage") {}

function lyricsError(error: { readonly message: string }): LyricsError {
  return error instanceof LyricsError
    ? error
    : new LyricsError({ message: error.message });
}

const makeLyricsStorageBridge = Effect.gen(function* () {
  const host = yield* RpcClient.make(HostLyricsStorageRpcs);
  const bridge = <A>(request: Effect.Effect<A, { readonly message: string }>) =>
    Effect.mapError(request, lyricsError);

  return HostLyricsStorage.of({
    getStructured: (key) => bridge(host["HostLyrics.getStructured"](key)),
    saveStructured: (entry) => bridge(host["HostLyrics.saveStructured"](entry)),
    getCachedText: (key) => bridge(host["HostLyrics.getCachedText"](key)),
    saveCachedText: (entry) => bridge(host["HostLyrics.saveCachedText"](entry)),
    getChoice: (key) => bridge(host["HostLyrics.getChoice"](key)),
    saveChoice: (entry) => bridge(host["HostLyrics.saveChoice"](entry)),
    clearSongData: (key) => bridge(host["HostLyrics.clearSongData"](key)),
  });
});

export const layerLyricsStorageHostBridge = Layer.effectContext(
  Effect.gen(function* () {
    const http = yield* CoreHostHttp;
    const storage = yield* makeLyricsStorageBridge;
    return Context.make(HostLyricsStorage, storage).pipe(
      Context.add(HostHttp, {
        httpRequest: (request) =>
          Effect.mapError(
            http.httpRequest(request),
            (error) =>
              new LyricsError({
                message: `Lyrics HTTP request failed (${error.kind})`,
              }),
          ),
      }),
    );
  }),
);

// Standalone Phase 1 lyrics clients retain their original HTTP error contract.
export const layerLyricsHostBridge = Layer.effectContext(
  Effect.gen(function* () {
    const host = yield* RpcClient.make(
      RpcGroup.make(HostHttpRequestRpc.setError(LyricsError)),
    );
    const storage = yield* makeLyricsStorageBridge;
    return Context.make(HostLyricsStorage, storage).pipe(
      Context.add(HostHttp, {
        httpRequest: (request) =>
          Effect.mapError(host["Host.httpRequest"](request), lyricsError),
      }),
    );
  }),
);

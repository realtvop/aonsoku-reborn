import { Context, Effect, Layer, Schema } from "effect";
import { Rpc, RpcClient, RpcGroup } from "effect/rpc";
import {
  LyricsChoice,
  LyricsError,
  LyricsText,
  StructuredLyricsTrack,
} from "./models.ts";

const Headers = Schema.Record(Schema.String, Schema.String);
export const HostHttpRequest = Schema.Struct({
  method: Schema.String,
  url: Schema.String,
  headers: Headers,
  body: Schema.NullOr(Schema.String),
  timeoutMs: Schema.Int,
});
export type HostHttpRequest = typeof HostHttpRequest.Type;

export const HostHttpResponse = Schema.Struct({
  status: Schema.Int,
  headers: Headers,
  body: Schema.String,
});
export type HostHttpResponse = typeof HostHttpResponse.Type;

export class HostHttp extends Context.Service<
  HostHttp,
  {
    readonly httpRequest: (
      request: HostHttpRequest,
    ) => Effect.Effect<HostHttpResponse, LyricsError>;
  }
>()("@aonsoku/core/HostHttp") {}

const SongId = { songId: Schema.String };
const SongKey = { songKey: Schema.String };
const TextCacheKey = { ...SongKey, cacheKey: Schema.String };

export const HostLyricsRpcs = RpcGroup.make(
  Rpc.make("Host.httpRequest", {
    payload: HostHttpRequest,
    success: HostHttpResponse,
    error: LyricsError,
  }),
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

// The "core" duplex endpoint supplies the channel 1 client protocol.
export const layerLyricsHostBridge = Layer.effectContext(
  Effect.gen(function* () {
    const host = yield* RpcClient.make(HostLyricsRpcs);
    function bridge<A>(
      request: Effect.Effect<A, { readonly message: string }>,
    ): Effect.Effect<A, LyricsError> {
      return request.pipe(
        Effect.mapError((error) =>
          error instanceof LyricsError
            ? error
            : new LyricsError({ message: error.message }),
        ),
      );
    }

    return Context.make(HostHttp, {
      httpRequest: (request) => bridge(host["Host.httpRequest"](request)),
    }).pipe(
      Context.add(HostLyricsStorage, {
        getStructured: (key) => bridge(host["HostLyrics.getStructured"](key)),
        saveStructured: (entry) =>
          bridge(host["HostLyrics.saveStructured"](entry)),
        getCachedText: (key) => bridge(host["HostLyrics.getCachedText"](key)),
        saveCachedText: (entry) =>
          bridge(host["HostLyrics.saveCachedText"](entry)),
        getChoice: (key) => bridge(host["HostLyrics.getChoice"](key)),
        saveChoice: (entry) => bridge(host["HostLyrics.saveChoice"](entry)),
        clearSongData: (key) => bridge(host["HostLyrics.clearSongData"](key)),
      }),
    );
  }),
);

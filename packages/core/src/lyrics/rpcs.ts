import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostLyricsRpcs } from "./host.ts";
import { LyricsService, SubsonicLyricsParams } from "./lyrics-service.ts";
import {
  CustomLyricsCandidate,
  LyricsChoice,
  LyricsData,
  LyricsError,
  LyricsResult,
  LyricsSettingsInput,
  LyricsSongQuery,
} from "./models.ts";
import { LyricsParser } from "./parser.ts";

export const LyricsRpcs = RpcGroup.make(
  Rpc.make("Lyrics.parse", {
    payload: {
      data: LyricsData,
      showTranslation: Schema.optional(Schema.Boolean),
      durationMs: Schema.optional(Schema.Int),
    },
    success: LyricsResult,
  }),
  Rpc.make("Lyrics.load", {
    payload: {
      song: LyricsSongQuery,
      settings: LyricsSettingsInput,
      subsonic: Schema.optional(Schema.NullOr(SubsonicLyricsParams)),
      includeData: Schema.optional(Schema.Boolean),
      cacheOnly: Schema.optional(Schema.Boolean),
      lrcLibUrl: Schema.optional(Schema.String),
    },
    success: Schema.Struct({
      result: LyricsResult,
      offsetMs: Schema.Int,
      data: Schema.optional(LyricsData),
    }),
    error: LyricsError,
  }),
  Rpc.make("Lyrics.searchCustom", {
    payload: {
      title: Schema.String,
      artist: Schema.String,
      settings: LyricsSettingsInput,
    },
    success: Schema.Array(CustomLyricsCandidate),
    error: LyricsError,
  }),
  Rpc.make("Lyrics.setChoice", {
    payload: {
      song: LyricsSongQuery,
      choice: Schema.NullOr(
        LyricsChoice.mapFields(({ updatedAtMs: _, ...fields }) => fields),
      ),
    },
    error: LyricsError,
  }),
  Rpc.make("Lyrics.clearNegativeCache"),
);

export const LyricsRpcHandlers = LyricsRpcs.toLayer(
  Effect.gen(function* () {
    const lyrics = yield* LyricsService;
    return {
      "Lyrics.parse": ({ data, showTranslation, durationMs }) =>
        Effect.sync(() =>
          LyricsParser.resolve(data, showTranslation, durationMs),
        ),
      "Lyrics.load": (options) => lyrics.load(options),
      "Lyrics.searchCustom": (search) => lyrics.searchCustom(search),
      "Lyrics.setChoice": ({ song, choice }) => lyrics.setChoice(song, choice),
      "Lyrics.clearNegativeCache": () => lyrics.clearNegativeCache,
    };
  }),
);

export const contract = {
  core: LyricsRpcs,
  host: HostLyricsRpcs,
};

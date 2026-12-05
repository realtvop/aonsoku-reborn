import { Context, type Effect, Schema, type Stream } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostError } from "./http.ts";

export const HostNowPlayingInfo = Schema.Struct({
  songId: Schema.String,
  title: Schema.String,
  artist: Schema.String,
  album: Schema.String,
  artworkUrl: Schema.NullOr(Schema.String),
  durationSec: Schema.Finite,
  positionSec: Schema.Finite,
  playbackRate: Schema.Finite,
  isPlaying: Schema.Boolean,
  canPlay: Schema.Boolean,
  canPause: Schema.Boolean,
  canNext: Schema.Boolean,
  canPrevious: Schema.Boolean,
  canSeek: Schema.Boolean,
});
export type HostNowPlayingInfo = typeof HostNowPlayingInfo.Type;

export const HostSystemMediaCommand = Schema.Union([
  Schema.TaggedStruct("play", {}),
  Schema.TaggedStruct("pause", {}),
  Schema.TaggedStruct("togglePlayPause", {}),
  Schema.TaggedStruct("next", {}),
  Schema.TaggedStruct("previous", {}),
  Schema.TaggedStruct("stop", {}),
  Schema.TaggedStruct("seek", { positionSec: Schema.Finite }),
]);
export type HostSystemMediaCommand = typeof HostSystemMediaCommand.Type;

export class HostSystemMedia extends Context.Service<
  HostSystemMedia,
  {
    readonly publishNowPlaying: (
      info: HostNowPlayingInfo,
    ) => Effect.Effect<void, HostError>;
    readonly clear: () => Effect.Effect<void, HostError>;
    readonly commands: () => Stream.Stream<HostSystemMediaCommand, HostError>;
  }
>()("@aonsoku/core/HostSystemMedia") {}

export const HostSystemMediaRpcs = RpcGroup.make(
  Rpc.make("HostSystemMedia.publishNowPlaying", {
    payload: HostNowPlayingInfo,
    error: HostError,
  }),
  Rpc.make("HostSystemMedia.clear", { error: HostError }),
  Rpc.make("HostSystemMedia.commands", {
    stream: true,
    success: HostSystemMediaCommand,
    error: HostError,
  }),
);

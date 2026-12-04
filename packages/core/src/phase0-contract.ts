import { Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";

const Song = Schema.Struct({
  id: Schema.String,
  title: Schema.String,
  artist: Schema.String,
  album: Schema.String,
  duration: Schema.Int,
  track: Schema.NullOr(Schema.Int),
  coverArtId: Schema.NullOr(Schema.String),
  starred: Schema.Boolean,
});

const Phase0Status = Schema.Literals(["ready", "unavailable"]);
const Phase0Event = Schema.Union([
  Schema.TaggedStruct("LabelChanged", { status: Phase0Status }),
  Schema.TaggedStruct("LabelCleared", {}),
]);

class Phase0Error extends Schema.TaggedError<Phase0Error>()("Phase0Error", {
  message: Schema.String,
  event: Phase0Event,
}) {}

const Phase0CoreRpcs = RpcGroup.make(
  Rpc.make("echo", {
    payload: { text: Schema.String },
    success: Schema.String,
  }),
  Rpc.make("callHost", {
    payload: { text: Schema.String },
    success: Schema.String,
    error: Phase0Error,
  }),
  Rpc.make("streamSongs", {
    payload: { count: Schema.Int },
    success: Song,
    stream: true,
  }),
  Rpc.make("slowCancellable", {
    payload: { label: Schema.String },
    success: Schema.String,
  }),
  Rpc.make("cleanupCount", { success: Schema.Int }),
);

const Phase0HostRpcs = RpcGroup.make(
  Rpc.make("Host.fetchLabel", {
    payload: { text: Schema.String },
    success: Schema.String,
  }),
  Rpc.make("Host.awaitCancel", {
    payload: { label: Schema.String },
    success: Schema.String,
  }),
);

export const contract = {
  core: Phase0CoreRpcs,
  host: Phase0HostRpcs,
  schemas: { core: { Song, Phase0Status, Phase0Event } },
};

export { Phase0Error };

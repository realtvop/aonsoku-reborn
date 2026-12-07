import { Context, Schema, type Stream } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostError } from "./http.ts";

export const HostInterruptionPhase = Schema.Literals(["began", "ended", "lost"]);
export type HostInterruptionPhase = typeof HostInterruptionPhase.Type;

export const HostLifecycleEvent = Schema.Union([
  Schema.TaggedStruct("appState", { foreground: Schema.Boolean }),
  Schema.TaggedStruct("power", { event: Schema.Literals(["sleep", "wake"]) }),
  Schema.TaggedStruct("networkChanged", {
    online: Schema.Boolean,
    metered: Schema.Boolean,
  }),
  Schema.TaggedStruct("audioRouteChanged", {
    outputUnavailable: Schema.Boolean,
  }),
  Schema.TaggedStruct("audioInterruption", {
    phase: HostInterruptionPhase,
    shouldResume: Schema.Boolean,
  }),
]);
export type HostLifecycleEvent = typeof HostLifecycleEvent.Type;

export class HostLifecycle extends Context.Service<
  HostLifecycle,
  /** Replay current app, power, network, and interruption state on subscription. */
  { readonly events: () => Stream.Stream<HostLifecycleEvent, HostError> }
>()("@aonsoku/core/HostLifecycle") {}

export const HostLifecycleRpcs = RpcGroup.make(
  Rpc.make("HostLifecycle.events", {
    stream: true,
    success: HostLifecycleEvent,
    error: HostError,
  }),
);

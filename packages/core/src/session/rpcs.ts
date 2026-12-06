import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { SubsonicError } from "../subsonic/models.ts";
import {
  AccountSwitchDecision,
  SessionError,
  SessionState,
  SignInInput,
} from "./models.ts";
import { SessionScope } from "./session-scope.ts";

export const SessionRpcs = RpcGroup.make(
  Rpc.make("Session.getState", { success: SessionState, error: SessionError }),
  Rpc.make("Session.watchState", {
    success: SessionState,
    error: SessionError,
    stream: true,
  }),
  Rpc.make("Session.signIn", {
    payload: SignInInput,
    success: SessionState,
    error: Schema.Union([SessionError, SubsonicError]),
  }),
  Rpc.make("Session.resolveAccountSwitch", {
    payload: { decision: AccountSwitchDecision },
    success: SessionState,
    error: SessionError,
  }),
  Rpc.make("Session.updateFallbackUrl", {
    payload: { fallbackUrl: Schema.NullOr(Schema.String) },
    success: SessionState,
    error: SessionError,
  }),
  Rpc.make("Session.canKeepServerData", {
    payload: { primaryServerUrl: Schema.String },
    success: Schema.Boolean,
    error: SessionError,
  }),
  Rpc.make("Session.changeServer", {
    payload: {
      primaryServerUrl: Schema.String,
      fallbackUrl: Schema.NullOr(Schema.String),
      requireVerifiedKeep: Schema.optional(Schema.Boolean),
    },
    success: SessionState,
    error: Schema.Union([SessionError, SubsonicError]),
  }),
  Rpc.make("Session.eraseAccount", { error: SessionError }),
  Rpc.make("Session.signOut", { error: SessionError }),
  Rpc.make("Session.shutdown", {}),
);

export const SessionRpcHandlers = SessionRpcs.toLayer(
  Effect.gen(function* () {
    const session = yield* SessionScope;
    return {
      "Session.getState": () => session.getState,
      "Session.watchState": () => session.watchState,
      "Session.signIn": (input) => session.signIn(input),
      "Session.resolveAccountSwitch": ({ decision }) =>
        session.resolveAccountSwitch(decision),
      "Session.updateFallbackUrl": ({ fallbackUrl }) =>
        session.updateFallbackUrl(fallbackUrl),
      "Session.canKeepServerData": ({ primaryServerUrl }) =>
        session.canKeepServerData(primaryServerUrl),
      "Session.changeServer": ({ primaryServerUrl, fallbackUrl, requireVerifiedKeep }) =>
        session.changeServer(primaryServerUrl, fallbackUrl, requireVerifiedKeep),
      "Session.eraseAccount": () => session.eraseAccount,
      "Session.signOut": () => session.signOut(),
      "Session.shutdown": () => session.shutdown,
    };
  }),
);

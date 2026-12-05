import { Schema } from "effect";
import { AuthType, SubsonicServerInfo } from "../subsonic/models.ts";
import { AccountScope } from "./account.ts";

export const PENDING_ACCOUNT_SWITCH_KEY = "session.pending-account-switch.v1";

export const PendingAccountSwitch = Schema.Struct({
  reason: Schema.Literals(["differentServer", "differentAccount"]),
  previousOwner: AccountScope,
  nextAccount: AccountScope,
});
export type PendingAccountSwitch = typeof PendingAccountSwitch.Type;

export const SessionAccount = Schema.Struct({
  account: AccountScope,
  fallbackUrl: Schema.NullOr(Schema.String),
  activeUrl: Schema.String,
  authType: AuthType,
  server: SubsonicServerInfo,
});
export type SessionAccount = typeof SessionAccount.Type;

export const SessionState = Schema.Union([
  Schema.TaggedStruct("signedOut", {}),
  Schema.TaggedStruct("signedIn", { session: SessionAccount }),
  Schema.TaggedStruct("pendingSwitch", {
    pendingAccountSwitch: PendingAccountSwitch,
  }),
]);
export type SessionState = typeof SessionState.Type;

export const SignInInput = Schema.Struct({
  ...AccountScope.fields,
  fallbackUrl: Schema.optional(Schema.NullOr(Schema.String)),
  password: Schema.String,
});
export type SignInInput = typeof SignInInput.Type;

export const AccountSwitchDecision = Schema.Literals([
  "keep",
  "erase",
  "cancel",
]);
export type AccountSwitchDecision = typeof AccountSwitchDecision.Type;

export class SessionError extends Schema.TaggedError<SessionError>()(
  "SessionError",
  {
    kind: Schema.Literals([
      "invalidAccount",
      "invalidServerUrl",
      "storage",
      "libraryBelongsToAnotherAccount",
      "accountDataEraseFailed",
      "decisionPending",
      "notSignedIn",
    ]),
  },
) {}

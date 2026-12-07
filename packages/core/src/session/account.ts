import { Schema } from "effect";

export const AccountScope = Schema.Struct({
  primaryServerUrl: Schema.String,
  username: Schema.String,
});
export type AccountScope = typeof AccountScope.Type;

export { normalizeServerUrl } from "../subsonic/shared.ts";

export function sameAccount(left: AccountScope, right: AccountScope): boolean {
  return (
    left.primaryServerUrl === right.primaryServerUrl &&
    left.username === right.username
  );
}

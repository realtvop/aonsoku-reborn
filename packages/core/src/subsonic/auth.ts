import { Schema } from "effect";
import { AccountScope } from "../session/account.ts";
import { AuthType, SubsonicServerInfo } from "./models.ts";

import {
  DEFAULT_PROTOCOL_VERSION,
  subsonicAuthParams,
  subsonicQueryParams,
} from "./shared.ts";

export {
  DEFAULT_PROTOCOL_VERSION,
  protocolVersion,
  signingSecret,
  SUBSONIC_SALT,
} from "./shared.ts";

export const SubsonicCredentials = Schema.Struct({
  account: AccountScope,
  fallbackUrl: Schema.NullOr(Schema.String),
  activeUrl: Schema.String,
  authType: AuthType,
  secret: Schema.String,
  server: SubsonicServerInfo,
});
export type SubsonicCredentials = typeof SubsonicCredentials.Type;

export function authParams(
  username: string,
  secret: string,
  authType: AuthType,
  protocolVersion = DEFAULT_PROTOCOL_VERSION,
): Readonly<Record<string, string>> {
  return subsonicQueryParams(
    subsonicAuthParams(username, secret, authType),
    protocolVersion,
  );
}

export function supportsToken(version: string): boolean {
  const [major, minor] = version.split(".").map(Number);
  return major > 1 || (major === 1 && minor >= 13);
}

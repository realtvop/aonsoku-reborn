import { Schema } from "effect";
import { AccountScope } from "../session/account.ts";
import { hex, md5 } from "./md5.ts";
import { AuthType, SubsonicServerInfo } from "./models.ts";

export const SUBSONIC_SALT = "40n50kuPl4y3r";
export const DEFAULT_PROTOCOL_VERSION = "1.16.0";

export const SubsonicCredentials = Schema.Struct({
  account: AccountScope,
  fallbackUrl: Schema.NullOr(Schema.String),
  activeUrl: Schema.String,
  authType: AuthType,
  secret: Schema.String,
  server: SubsonicServerInfo,
});
export type SubsonicCredentials = typeof SubsonicCredentials.Type;

export function signingSecret(password: string, authType: AuthType): string {
  const encoder = new TextEncoder();
  return authType === "token"
    ? md5(encoder.encode(password + SUBSONIC_SALT))
    : `enc:${hex(encoder.encode(password))}`;
}

export function authParams(
  username: string,
  secret: string,
  authType: AuthType,
  protocolVersion = DEFAULT_PROTOCOL_VERSION,
): Readonly<Record<string, string>> {
  return {
    u: username,
    v: protocolVersion,
    c: "Aonsoku",
    f: "json",
    ...(authType === "token" ? { t: secret, s: SUBSONIC_SALT } : { p: secret }),
  };
}

export function protocolVersion(value: unknown): string | undefined {
  return typeof value === "string" && /^\d{1,4}(\.\d{1,4}){1,2}$/.test(value)
    ? value
    : undefined;
}

export function supportsToken(version: string): boolean {
  const [major, minor] = version.split(".").map(Number);
  return major > 1 || (major === 1 && minor >= 13);
}

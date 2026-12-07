import {
  subsonicAuthParams,
  type SubsonicAuthParams,
} from "@aonsoku/core/subsonic-shared";
import { AuthType } from "@/types/serverConfig";

export type AuthParams = SubsonicAuthParams;

export function authQueryParams(
  username: string,
  password: string,
  authType: AuthType | null,
): AuthParams {
  if (authType !== AuthType.TOKEN && authType !== AuthType.PASSWORD) {
    throw new Error("Invalid/unspecified auth type");
  }
  return subsonicAuthParams(
    username ?? "",
    password ?? "",
    authType === AuthType.TOKEN ? "token" : "password",
  );
}

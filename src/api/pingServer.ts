import {
  isSubsonicAuthError,
  readSubsonicError,
  readSubsonicPayload,
  readSubsonicResponse,
} from "@aonsoku/core/subsonic-shared";
import { getNativeBridgeAvailability } from "@/native/bridge/facade";
import { AuthType } from "@/types/serverConfig";
import { buildUrl } from "./urlBuilder";

export type PingServerStatus =
  | "ok"
  | "auth_failed"
  | "network_unreachable"
  | "server_error";

export interface PingServerResult {
  status: PingServerStatus;
  protocolVersion?: string;
}

async function pingServerDetailed(
  url: string,
  user: string,
  password: string,
  authType: AuthType,
  protocolVersion?: string,
): Promise<PingServerResult> {
  const nativeBridge = getNativeBridgeAvailability();
  if (nativeBridge.available) {
    const result = await nativeBridge.plugin.ping({
      url,
      username: user,
      password,
      authType: authType === AuthType.TOKEN ? "token" : "password",
    });
    return result.reachable
      ? { status: "ok", protocolVersion }
      : { status: result.error ?? "server_error" };
  }

  const endpoint = buildUrl("ping.view", {
    url,
    username: user,
    password,
    authType,
    protocolVersion,
  });

  let response: Response;
  try {
    response = await fetch(endpoint, { method: "GET" });
  } catch {
    return { status: "network_unreachable" };
  }
  if (!response.ok) {
    return {
      status:
        response.status === 401 || response.status === 403
          ? "auth_failed"
          : "server_error",
    };
  }

  let subsonicResponse: ReturnType<typeof readSubsonicResponse>;
  try {
    subsonicResponse = readSubsonicResponse(
      await readSubsonicPayload(response, true),
    );
  } catch {
    return { status: "server_error" };
  }
  if (!subsonicResponse) return { status: "server_error" };

  const errorCode = readSubsonicError(subsonicResponse).code;
  const version =
    typeof subsonicResponse.version === "string"
      ? subsonicResponse.version
      : undefined;

  if (subsonicResponse.status === "ok") {
    return { status: "ok", protocolVersion: protocolVersion || version };
  }
  if (subsonicResponse.status === "failed") {
    if (errorCode === 30 && !protocolVersion && version) {
      return pingServerDetailed(url, user, password, authType, version);
    }
    if (isSubsonicAuthError(errorCode)) return { status: "auth_failed" };
  }
  return { status: "server_error" };
}

export async function pingServer(
  url: string,
  user: string,
  password: string,
  authType: AuthType,
  protocolVersion?: string,
): Promise<boolean> {
  const result = await pingServerDetailed(
    url,
    user,
    password,
    authType,
    protocolVersion,
  );

  return result.status === "ok";
}

export async function probeServerConnection(
  url: string,
  user: string,
  password: string,
  authType: AuthType,
): Promise<PingServerResult> {
  return pingServerDetailed(url, user, password, authType);
}

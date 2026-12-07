import {
  DEFAULT_PROTOCOL_VERSION,
  protocolVersionNumber,
  readSubsonicPayload,
  readSubsonicResponse,
} from "@aonsoku/core/subsonic-shared";
import { getNativeBridgeAvailability } from "@/native/bridge/facade";
import { AuthType } from "@/types/serverConfig";
import { buildUrl } from "./urlBuilder";

const defaultInfo = {
  protocolVersion: DEFAULT_PROTOCOL_VERSION,
  protocolVersionNumber: protocolVersionNumber(DEFAULT_PROTOCOL_VERSION),
  serverType: "subsonic",
};

export async function queryServerInfo(url: string) {
  const nativeBridge = getNativeBridgeAvailability();
  try {
    if (nativeBridge.available) {
      return await nativeBridge.plugin.queryServerInfo({ url });
    }

    const response = await fetch(
      buildUrl("ping.view", {
        url,
        username: "dummy",
        password: "dummy",
        authType: AuthType.PASSWORD,
      }),
      { method: "GET" },
    );
    const data = readSubsonicResponse(await readSubsonicPayload(response, true));
    if (typeof data?.version !== "string" || typeof data.type !== "string") {
      return { ...defaultInfo };
    }
    return {
      protocolVersion: data.version,
      protocolVersionNumber: protocolVersionNumber(data.version),
      serverType: data.type.toLowerCase() || "subsonic",
    };
  } catch {
    return { ...defaultInfo };
  }
}

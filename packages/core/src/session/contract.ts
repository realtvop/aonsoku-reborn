import { Layer } from "effect";
import { HostCoreRpcs, layerCoreHostBridge } from "../host/index.ts";
import { SubsonicRpcHandlers, SubsonicRpcs } from "../subsonic/rpcs.ts";
import { SessionRpcHandlers, SessionRpcs } from "./rpcs.ts";
import { SessionScope, type SessionScopeOptions } from "./session-scope.ts";

const contract = {
  core: SessionRpcs.merge(SubsonicRpcs),
  host: HostCoreRpcs,
};
export default contract;

export function layerSessionSubsonic(options: SessionScopeOptions) {
  return Layer.merge(SessionRpcHandlers, SubsonicRpcHandlers).pipe(
    Layer.provide(SessionScope.layer(options)),
    Layer.provide(layerCoreHostBridge),
  );
}

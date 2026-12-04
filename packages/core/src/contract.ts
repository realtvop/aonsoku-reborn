import { HostLyricsRpcs } from "./lyrics/host.ts";
import { LyricsRpcs } from "./lyrics/rpcs.ts";
import { QueueRpcs } from "./queue/rpcs.ts";

export const contract = {
  core: QueueRpcs.merge(LyricsRpcs),
  host: HostLyricsRpcs,
};

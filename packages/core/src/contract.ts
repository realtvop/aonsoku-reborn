import {
  HostHttpRequest,
  HostHttpResponse,
  HostLyricsRpcs,
} from "./lyrics/host.ts";
import { SubsonicLyricsParams } from "./lyrics/lyrics-service.ts";
import {
  LyricsData,
  LyricsResult,
  LyricsSettingsInput,
  LyricsSongQuery,
} from "./lyrics/models.ts";
import { LyricsRpcs } from "./lyrics/rpcs.ts";
import { QueueSong, QueueSourceId } from "./queue/models.ts";
import { QueueRpcs } from "./queue/rpcs.ts";

export const contract = {
  core: QueueRpcs.merge(LyricsRpcs),
  host: HostLyricsRpcs,
};

// The generator also emits vectors for these shared native model types.
export default {
  ...contract,
  schemas: {
    core: {
      LyricsData,
      LyricsResult,
      LyricsSettingsInput,
      LyricsSongQuery,
      QueueSong,
      QueueSourceId,
      SubsonicLyricsParams,
    },
    host: { HostHttpRequest, HostHttpResponse },
  },
};

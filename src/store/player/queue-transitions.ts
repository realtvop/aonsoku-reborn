import type { RendererQueueTransition } from "@aonsoku/core/queue";
import type { Radio } from "@/types/responses/radios";
import type { ISong } from "@/types/responses/song";

export {
  PREVIOUS_SEEK_THRESHOLD_SECONDS as PREV_SEEK_THRESHOLD,
  transitionNextSong,
  transitionPrevSong,
  transitionRemoveFromContextQueue,
  transitionRemoveFromUserQueue,
  transitionReorderQueue,
  transitionEnterUserQueueMode,
  transitionClearUserQueue,
  transitionHandleSongEnded,
  transitionSetSongList,
  transitionPlayFromQueue,
  transitionPlaySong,
  transitionRemoveSongFromQueue,
  transitionUpdatePrevNextFlags,
} from "@aonsoku/core/queue";

export type QueueTransition = RendererQueueTransition<ISong, Radio>;

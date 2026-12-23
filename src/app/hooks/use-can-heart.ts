import { canHeart } from "@/companion/hearts";
import { useCanAcquire } from "@/queries/companion";

/** Whether the heart works on a song; see `canHeart`. */
export const useCanHeart = (songId: string | null | undefined): boolean =>
  canHeart(songId, useCanAcquire());

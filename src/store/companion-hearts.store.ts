import type { CompanionHeart } from "@aonsoku/core/companion-shared";
import { persist } from "zustand/middleware";
import { createWithEqualityFn } from "zustand/traditional";
import { createNativeStorage } from "@/store/native-storage";

/**
 * Hearts on songs of outside sources. One waits here until the Companion
 * Server has put the song into the library, then this device favorites the
 * library song with its own account (`src/companion/hearts.ts`).
 * Account-private: erased on account reset (`src/lib/account-reset.ts`).
 */
export interface SavedHeart extends CompanionHeart {
  /** The favorited library song; kept in memory only, to show the heart. */
  songId?: string;
}

interface CompanionHeartsStore {
  hearts: SavedHeart[];
}

const isSame = (a: SavedHeart, b: SavedHeart) =>
  a.account === b.account &&
  a.server === b.server &&
  a.provider === b.provider &&
  a.externalId === b.externalId;

export const useCompanionHeartsStore =
  createWithEqualityFn<CompanionHeartsStore>()(
    persist((): CompanionHeartsStore => ({ hearts: [] }), {
      name: "companion_hearts_store",
      version: 1,
      storage: createNativeStorage<CompanionHeartsStore>(
        "companion_hearts_store",
      ),
      partialize: (state) => ({
        hearts: state.hearts.filter((heart) => !heart.songId),
      }),
    }),
  );

/** Adds a heart, or replaces the one of the same song. */
export function putCompanionHeart(heart: SavedHeart) {
  useCompanionHeartsStore.setState((state) => ({
    hearts: [...state.hearts.filter((item) => !isSame(item, heart)), heart],
  }));
}

export function removeCompanionHeart(heart: SavedHeart) {
  useCompanionHeartsStore.setState((state) => ({
    hearts: state.hearts.filter((item) => !isSame(item, heart)),
  }));
}

export function hasCompanionHeart(heart: SavedHeart): boolean {
  return useCompanionHeartsStore
    .getState()
    .hearts.some((item) => isSame(item, heart));
}

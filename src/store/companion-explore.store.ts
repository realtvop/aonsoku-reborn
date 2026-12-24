import type { CompanionExploreTab } from "@aonsoku/core/companion-shared";
import { create } from "zustand";
import { persist } from "zustand/middleware";
import { createNativeStorage } from "@/store/native-storage";

interface CompanionExploreState {
  tab: CompanionExploreTab;
  /** The provider Explore shows alone; null for all of them. */
  provider: string | null;
  setTab: (tab: CompanionExploreTab) => void;
  setProvider: (provider: string | null) => void;
}

/** What Explore's landing showed last, on this device. */
export const useCompanionExploreStore = create<CompanionExploreState>()(
  persist(
    (set) => ({
      tab: "for-you",
      provider: null,
      setTab: (tab) => set({ tab }),
      setProvider: (provider) => set({ provider }),
    }),
    {
      name: "companion_explore_store",
      version: 1,
      storage: createNativeStorage<CompanionExploreState>(
        "companion_explore_store",
      ),
      partialize: ({ tab, provider }) =>
        ({ tab, provider }) as CompanionExploreState,
    },
  ),
);

import { normalizeCompanionUrl } from "@aonsoku/core/companion-shared";
import { devtools, persist, subscribeWithSelector } from "zustand/middleware";
import { immer } from "zustand/middleware/immer";
import { shallow } from "zustand/shallow";
import { createWithEqualityFn } from "zustand/traditional";
import { createNativeStorage } from "@/store/native-storage";

/**
 * The optional Companion Server connection. It belongs to this device (like
 * the appearance settings), so the account-reset boundary keeps it.
 */
export interface CompanionConnection {
  url: string;
  token: string;
}

export { normalizeCompanionUrl };

interface CompanionStore extends CompanionConnection {
  /** Whether a source completes the library's artist and album pages. */
  completesLibrary: boolean;
  /** The source that does it when several can; null for the first. */
  librarySource: string | null;
  setCompletesLibrary: (value: boolean) => void;
  setLibrarySource: (provider: string | null) => void;
  setConnection: (connection: CompanionConnection) => void;
  clearConnection: () => void;
}

export const useCompanionStore = createWithEqualityFn<CompanionStore>()(
  subscribeWithSelector(
    persist(
      devtools(
        immer((set) => ({
          url: "",
          token: "",
          completesLibrary: true,
          librarySource: null,
          setCompletesLibrary: (value) =>
            set((state) => {
              state.completesLibrary = value;
            }),
          setLibrarySource: (provider) =>
            set((state) => {
              state.librarySource = provider;
            }),
          setConnection: ({ url, token }) =>
            set((state) => {
              state.url = normalizeCompanionUrl(url);
              state.token = token.trim();
            }),
          clearConnection: () =>
            set((state) => {
              state.url = "";
              state.token = "";
            }),
        })),
        { name: "companion_store" },
      ),
      {
        name: "companion_store",
        version: 1,
        storage: createNativeStorage<CompanionStore>("companion_store"),
        partialize: ({ url, token, completesLibrary, librarySource }) =>
          ({
            url,
            token,
            completesLibrary,
            librarySource,
          }) as CompanionStore,
      },
    ),
  ),
  shallow,
);

export const useCompanionConnection = () =>
  useCompanionStore((state) => ({ url: state.url, token: state.token }));

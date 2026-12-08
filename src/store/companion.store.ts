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

interface CompanionStore extends CompanionConnection {
  setConnection: (connection: CompanionConnection) => void;
  clearConnection: () => void;
}

export function normalizeCompanionUrl(raw: string): string {
  const trimmed = raw.trim().replace(/\/+$/, "");
  if (!trimmed) return "";
  return /^https?:\/\//i.test(trimmed) ? trimmed : `http://${trimmed}`;
}

export const useCompanionStore = createWithEqualityFn<CompanionStore>()(
  subscribeWithSelector(
    persist(
      devtools(
        immer((set) => ({
          url: "",
          token: "",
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
        partialize: (state) =>
          ({ url: state.url, token: state.token }) as CompanionStore,
      },
    ),
  ),
  shallow,
);

export const useCompanionConnection = () =>
  useCompanionStore((state) => ({ url: state.url, token: state.token }));

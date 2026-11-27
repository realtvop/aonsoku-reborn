import "fake-indexeddb/auto";

import { afterEach, vi } from "vitest";

const localStorageMap = new Map<string, string>();
const localStorageMock: Storage = {
  getItem: (key: string) => localStorageMap.get(key) ?? null,
  setItem: (key: string, value: string) => {
    localStorageMap.set(key, value);
  },
  removeItem: (key: string) => {
    localStorageMap.delete(key);
  },
  clear: () => {
    localStorageMap.clear();
  },
  get length() {
    return localStorageMap.size;
  },
  key: (index: number) => [...localStorageMap.keys()][index] ?? null,
};

vi.stubGlobal("localStorage", localStorageMock);

afterEach(() => {
  localStorageMap.clear();
});

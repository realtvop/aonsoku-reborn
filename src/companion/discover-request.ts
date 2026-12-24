import { create } from "zustand";

/**
 * Words another page wants Discovery to search. Discovery stays mounted
 * between visits, so they are handed over here rather than in its address.
 */
export const useDiscoverRequest = create<{ query: string | null }>(() => ({
  query: null,
}));

export function requestDiscoverSearch(query: string) {
  useDiscoverRequest.setState({ query });
}

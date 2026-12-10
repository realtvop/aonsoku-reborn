import { create } from "zustand";

/**
 * Runs started or retried on this device, by run id, with the server they
 * run on. `CompanionRunObserver` follows them and says when each one
 * finishes or needs review. Kept in memory only: after a reload the runs
 * page still shows them.
 */
interface WatchedRuns {
  runs: Record<string, string>;
  watch: (runId: string, url: string) => void;
  forget: (runId: string) => void;
}

export const useWatchedRuns = create<WatchedRuns>((set) => ({
  runs: {},
  watch: (runId, url) =>
    set((state) => ({ runs: { ...state.runs, [runId]: url } })),
  forget: (runId) =>
    set((state) => {
      if (!(runId in state.runs)) return state;
      const { [runId]: _, ...runs } = state.runs;
      return { runs };
    }),
}));

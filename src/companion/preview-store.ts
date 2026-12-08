import { create } from "zustand";

/**
 * What the isolated Companion preview player is playing. It is deliberately
 * separate from the player store: previews never enter the queue, history,
 * scrobbling, the coordination snapshot or the system media session, and
 * nothing here is persisted.
 */
export interface PreviewItem {
  /** Identifies the source (provider + id, artifact, or library path). */
  key: string;
  title: string;
  subtitle?: string | null;
  artworkUrl?: string | null;
  /** Absolute Companion URL, token included. */
  src: string;
}

interface PreviewState {
  item: PreviewItem | null;
  playing: boolean;
  play: (item: PreviewItem) => void;
  toggle: (item: PreviewItem) => void;
  setPlaying: (playing: boolean) => void;
  stop: () => void;
}

export const usePreviewStore = create<PreviewState>()((set, get) => ({
  item: null,
  playing: false,
  play: (item) => set({ item, playing: true }),
  toggle: (item) => {
    const { item: current, playing } = get();
    if (current?.key === item.key) set({ playing: !playing });
    else set({ item, playing: true });
  },
  setPlaying: (playing) => set({ playing }),
  stop: () => set({ item: null, playing: false }),
}));

export const usePreviewPlaying = (key: string) =>
  usePreviewStore((state) => state.item?.key === key && state.playing);

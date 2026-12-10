import { create } from "zustand";

interface PlaylistReorderTarget {
  id: string;
  name: string;
}

interface PlaylistReorderState {
  open: boolean;
  playlist: PlaylistReorderTarget | null;
  /** Bumped on every open so the editor reloads the playlist from the server. */
  session: number;
  openEditor: (playlist: PlaylistReorderTarget) => void;
  setOpen: (open: boolean) => void;
  /** Closes the editor only if it still shows the given session. */
  closeSession: (session: number) => void;
}

export const usePlaylistReorderStore = create<PlaylistReorderState>()(
  (set) => ({
    open: false,
    playlist: null,
    session: 0,
    openEditor: (playlist) =>
      set((state) => ({
        open: true,
        playlist,
        session: state.session + 1,
      })),
    setOpen: (open) => set({ open }),
    closeSession: (session) =>
      set((state) => (state.session === session ? { open: false } : state)),
  }),
);

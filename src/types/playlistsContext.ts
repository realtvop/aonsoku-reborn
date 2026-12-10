export interface PlaylistData {
  id: string;
  name: string;
  comment: string;
  public: boolean;
  /** Shows the song order in the edit form on the mobile layout. */
  songCount: number;
}

interface RemoveSongFromPlaylistData {
  playlistId: string;
  songIndexes: string[];
  /** The song the user saw at each index, to catch a changed playlist. */
  songIds: string[];
}

interface RemoveSong {
  confirmDialogState: boolean;
  setConfirmDialogState: (status: boolean) => void;
  actionData: RemoveSongFromPlaylistData;
  setActionData: (data: RemoveSongFromPlaylistData) => void;
}

interface RemovePlaylist {
  confirmDialogState: boolean;
  setConfirmDialogState: (status: boolean) => void;
  playlistId: string;
  setPlaylistId: (id: string) => void;
}

export interface IPlaylistsContext {
  playlistDialogState: boolean;
  setPlaylistDialogState: (state: boolean) => void;
  data: PlaylistData;
  setData: (data: PlaylistData) => void;
  removeSong: RemoveSong;
  removePlaylist: RemovePlaylist;
}

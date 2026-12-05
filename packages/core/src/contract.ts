import { CoordinationConnectInput } from "./coordination/coordination-service.ts";
import {
  CoordinationDevice,
  CoordinationEvent,
  CoordinationProjection,
  CoordinationState,
  PlaybackSnapshot,
  RemoteCommand,
} from "./coordination/models.ts";
import { CoordinationRpcs } from "./coordination/rpcs.ts";
import { HostErrorKind } from "./host/http.ts";
import {
  HostCoreRpcs,
  HostDownloadEvent,
  HostDownloadRequest,
  HostHttpRequest,
  HostHttpResponse,
  HostWebSocketEvent,
  HostWebSocketRequest,
  SqlExecuteResult,
  SqlQueryResult,
  SqlStatement,
  SqlValue,
} from "./host/index.ts";
import {
  AlbumQuery,
  ArtistQuery,
  GenreQuery,
  HomeSnapshot,
  LibraryAlbum,
  LibraryArtist,
  LibraryGenre,
  LibraryPlaylist,
  LibrarySearch,
  LibrarySearchResult,
  LibrarySong,
  PlaylistCreate,
  PlaylistQuery,
  PlaylistSongsQuery,
  PlaylistUpdate,
  SongQuery,
  SyncProgress,
} from "./library/models.ts";
import { LibraryRpcs, SyncRpcs } from "./library/rpcs.ts";
import { HostLyricsStorageRpcs } from "./lyrics/host.ts";
import { SubsonicLyricsParams } from "./lyrics/lyrics-service.ts";
import {
  LyricsData,
  LyricsResult,
  LyricsSettingsInput,
  LyricsSongQuery,
} from "./lyrics/models.ts";
import { LyricsRpcs } from "./lyrics/rpcs.ts";
import { QueueSong, QueueSourceId } from "./queue/models.ts";
import { QueueRpcs } from "./queue/rpcs.ts";

import { AccountScope } from "./session/account.ts";
import {
  PendingAccountSwitch,
  SessionAccount,
  SessionState,
  SignInInput,
} from "./session/models.ts";
import { SessionRpcs } from "./session/rpcs.ts";
import {
  AlbumListOptions,
  SearchOptions,
  StarTarget,
  SubsonicAlbum,
  SubsonicAlbumDetail,
  SubsonicArtist,
  SubsonicArtistDetail,
  SubsonicPlaylist,
  SubsonicPlaylistDetail,
  SubsonicSearchResult,
  SubsonicServerInfo,
  SubsonicSong,
} from "./subsonic/models.ts";
import { SubsonicRpcs } from "./subsonic/rpcs.ts";

export const contract = {
  core: QueueRpcs.merge(
    LyricsRpcs,
    SessionRpcs,
    SubsonicRpcs,
    LibraryRpcs,
    SyncRpcs,
    CoordinationRpcs,
  ),
  host: HostCoreRpcs.merge(HostLyricsStorageRpcs),
};

// The generator also emits vectors for these shared native model types.
export default {
  ...contract,
  schemas: {
    core: {
      AccountScope,
      AlbumListOptions,
      AlbumQuery,
      ArtistQuery,
      CoordinationConnectInput,
      CoordinationDevice,
      CoordinationEvent,
      CoordinationProjection,
      CoordinationState,
      GenreQuery,
      HomeSnapshot,
      LibraryAlbum,
      LibraryArtist,
      LibraryGenre,
      LibraryPlaylist,
      LibrarySearch,
      LibrarySearchResult,
      LibrarySong,
      PendingAccountSwitch,
      PlaybackSnapshot,
      PlaylistCreate,
      PlaylistQuery,
      PlaylistSongsQuery,
      PlaylistUpdate,
      RemoteCommand,
      SearchOptions,
      SessionAccount,
      SessionState,
      SignInInput,
      SongQuery,
      StarTarget,
      SubsonicAlbum,
      SubsonicAlbumDetail,
      SubsonicArtist,
      SubsonicArtistDetail,
      SubsonicPlaylist,
      SubsonicPlaylistDetail,
      SubsonicSearchResult,
      SubsonicServerInfo,
      SubsonicSong,
      SyncProgress,
      LyricsData,
      LyricsResult,
      LyricsSettingsInput,
      LyricsSongQuery,
      QueueSong,
      QueueSourceId,
      SubsonicLyricsParams,
    },
    host: {
      HostDownloadEvent,
      HostDownloadRequest,
      HostErrorKind,
      HostHttpRequest,
      HostHttpResponse,
      HostWebSocketEvent,
      HostWebSocketRequest,
      SqlExecuteResult,
      SqlQueryResult,
      SqlStatement,
      SqlValue,
    },
  },
};

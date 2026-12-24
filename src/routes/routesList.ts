import { companionItemRef } from "@aonsoku/core/companion-shared";
import { AlbumListType } from "@/types/responses/album";
import { AlbumsFilters, YearFilter } from "@/utils/albumsFilter";

const LIBRARY = {
  HOME: "/",
  ARTISTS: "/library/artists",
  SONGS: "/library/songs",
  ALBUMS: "/library/albums",
  FAVORITES: "/library/favorites",
  PLAYLISTS: "/library/playlists",
  RADIOS: "/library/radios",
};

/** A source's own page for the album or artist ID of a Companion preview. */
const sourcePage = (id: string) => {
  const ref = companionItemRef(id);
  return ref
    ? COMPANION.ITEM.PAGE(ref.provider, ref.kind, ref.externalId)
    : null;
};

const ARTIST = {
  PAGE: (artistId: string) =>
    sourcePage(artistId) ?? `${LIBRARY.ARTISTS}/${artistId}`,
  PATH: `${LIBRARY.ARTISTS}/:artistId`,
};

const ALBUM = {
  PAGE: (albumId: string) =>
    sourcePage(albumId) ?? `${LIBRARY.ALBUMS}/${albumId}`,
  PATH: `${LIBRARY.ALBUMS}/:albumId`,
};

const ALBUMS = {
  GENRE: (genre: string) =>
    `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.ByGenre}&genre=${encodeURIComponent(genre)}`,
  ARTIST: (id: string, name: string) =>
    `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.ByDiscography}&artistId=${id}&artistName=${encodeURIComponent(name)}`,
  RECENTLY_PLAYED: `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.RecentlyPlayed}`,
  MOST_PLAYED: `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.MostPlayed}`,
  RECENTLY_ADDED: `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.RecentlyAdded}`,
  RANDOM: `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.Random}`,
  SEARCH: (query: string) =>
    `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.Search}&query=${encodeURIComponent(query)}`,
  YEAR: (yearFilter: YearFilter) =>
    `${LIBRARY.ALBUMS}?filter=${AlbumsFilters.ByYear}&yearFilter=${yearFilter}`,
  GENERIC: (filter: AlbumListType) => `${LIBRARY.ALBUMS}?filter=${filter}`,
};

const SONGS = {
  SEARCH: (query: string) =>
    `${LIBRARY.SONGS}?filter=${AlbumsFilters.Search}&query=${encodeURIComponent(query)}`,
  ARTIST_TRACKS: (id: string, name: string) =>
    `${LIBRARY.SONGS}?artistId=${id}&artistName=${encodeURIComponent(name)}`,
};

const FAVORITES = {
  PAGE: `${LIBRARY.FAVORITES}`,
};

const PLAYLIST = {
  PAGE: (playlistId: string) => `${LIBRARY.PLAYLISTS}/${playlistId}`,
  PATH: `${LIBRARY.PLAYLISTS}/:playlistId`,
};

const SERVER_CONFIG = "/server-config";

const MINI_PLAYER = "/mini-player";

const MOBILE = {
  LIBRARY: "/mobile/library",
  SETTINGS: "/mobile/settings",
};

/** Optional Companion Server pages (docs/architecture/companion-server.md). */
const COMPANION = {
  DISCOVER: "/companion",
  RUNS: "/companion/runs",
  RUN: {
    PAGE: (runId: string) => `/companion/runs/${runId}`,
    PATH: "/companion/runs/:runId",
  },
  /** A section's See all, from its `more`. */
  FEED: {
    PAGE: (more: { provider: string; feed: string; cursor: string }) =>
      `/companion/feed/${encodeURIComponent(more.provider)}/${encodeURIComponent(more.feed)}/${encodeURIComponent(more.cursor)}`,
    PATH: "/companion/feed/:provider/:feed/:cursor",
  },
  /** A provider's album, artist or playlist page. */
  ITEM: {
    PAGE: (provider: string, kind: string, externalId: string) =>
      `/companion/item/${encodeURIComponent(provider)}/${encodeURIComponent(kind)}/${encodeURIComponent(externalId)}`,
    PATH: "/companion/item/:provider/:kind/:externalId",
    PREFIX: "/companion/item/",
  },
  FILES: "/companion/files",
  /** The connection, server settings and plugins: Discovery's last tab. */
  SETTINGS: "/companion/settings",
};

/** The search page: a phone's Search tab and a wide window's sidebar row. */
const SEARCH = "/search";

export const PLAYER_SEARCH_PARAM = "player";

export const ROUTES = {
  LIBRARY,
  MOBILE,
  SEARCH,
  ARTIST,
  ALBUM,
  ALBUMS,
  SONGS,
  FAVORITES,
  PLAYLIST,
  SERVER_CONFIG,
  MINI_PLAYER,
  COMPANION,
};

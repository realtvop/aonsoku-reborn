import { Schema } from "effect";
import {
  SubsonicAlbum,
  SubsonicArtist,
  SubsonicPlaylist,
  SubsonicSong,
} from "../subsonic/models.ts";

const Text = Schema.NullOr(Schema.String);
const Integer = Schema.NullOr(Schema.Int);
const StarredAt = { starredAt: Integer };
const Letter = { letter: Schema.String };

export const FAVORITE_SONGS_ID = "__aonsoku_favorites__";
export const FAVORITE_SONGS_NAME = "Favorite Songs";

export class LibraryError extends Schema.TaggedError<LibraryError>()(
  "LibraryError",
  {
    kind: Schema.Literals(["storage", "readOnlyPlaylist", "playlistChanged"]),
  },
) {}

export const AlbumRow = Schema.Struct({
  ...SubsonicAlbum.fields,
  ...StarredAt,
});
export const ArtistRow = Schema.Struct({
  ...SubsonicArtist.fields,
  ...StarredAt,
});
export const SongRow = Schema.Struct({
  ...SubsonicSong.fields,
  album: Text,
  artist: Text,
  ...StarredAt,
});
export const PlaylistRow = Schema.Struct({
  ...SubsonicPlaylist.fields,
  isPublic: Schema.Int,
  ...StarredAt,
});
export const GenreRow = Schema.Struct({
  value: Schema.String,
  songCount: Integer,
  albumCount: Integer,
});

export const LibraryAlbum = Schema.Struct({ ...AlbumRow.fields, ...Letter });
export const LibraryArtist = Schema.Struct({ ...ArtistRow.fields, ...Letter });
export const LibrarySong = Schema.Struct({ ...SongRow.fields, ...Letter });
export const LibraryPlaylist = Schema.Struct({
  ...PlaylistRow.fields,
  isPublic: Schema.Boolean,
  ...Letter,
});
export const LibraryGenre = Schema.Struct({ ...GenreRow.fields, ...Letter });
export const LibrarySearchResult = Schema.Struct({
  albums: Schema.Array(LibraryAlbum),
  artists: Schema.Array(LibraryArtist),
  songs: Schema.Array(LibrarySong),
});

const Page = {
  limit: Schema.optional(Schema.Int),
  offset: Schema.optional(Schema.Int),
  wholeList: Schema.optional(Schema.Boolean),
};
const Filters = {
  ...Page,
  ids: Schema.optional(Schema.Array(Schema.String)),
  ascending: Schema.optional(Schema.Boolean),
  search: Schema.optional(Schema.String),
  favoritesOnly: Schema.optional(Schema.Boolean),
};
export const AlbumQuery = Schema.Struct({
  ...Filters,
  artistId: Schema.optional(Schema.String),
  genre: Schema.optional(Schema.String),
  playedOnly: Schema.optional(Schema.Boolean),
  sort: Schema.optional(
    Schema.Literals([
      "name",
      "artist",
      "recentlyAdded",
      "recentlyPlayed",
      "mostPlayed",
      "starred",
      "yearNewest",
      "yearOldest",
      "random",
    ]),
  ),
});
export const ArtistQuery = Schema.Struct(Filters);
export const SongQuery = Schema.Struct({
  ...Filters,
  artistId: Schema.optional(Schema.String),
  albumId: Schema.optional(Schema.String),
  genre: Schema.optional(Schema.String),
  sort: Schema.optional(
    Schema.Literals([
      "title",
      "artist",
      "album",
      "genre",
      "lastAdded",
      "duration",
      "playCount",
      "starred",
      "albumOrder",
    ]),
  ),
});
export const PlaylistQuery = Schema.Struct({
  ...Filters,
  sort: Schema.optional(
    Schema.Literals([
      "name",
      "created",
      "changed",
      "songCount",
      "duration",
      "starred",
    ]),
  ),
});
export const GenreQuery = Schema.Struct({
  ...Filters,
  sort: Schema.optional(Schema.Literals(["name", "songCount", "albumCount"])),
});
export const LibrarySearch = Schema.Struct({
  ...Filters,
  query: Schema.String,
});
export const PlaylistSongsQuery = Schema.Struct({ ...Page, id: Schema.String });

export const PlaylistCreate = Schema.Struct({
  name: Schema.String,
  songIds: Schema.optional(Schema.Array(Schema.String)),
});
export const PlaylistUpdate = Schema.Struct({
  id: Schema.String,
  name: Schema.optional(Schema.String),
  comment: Schema.optional(Schema.String),
  isPublic: Schema.optional(Schema.Boolean),
  songIdsToAdd: Schema.optional(Schema.Array(Schema.String)),
  songIndexesToRemove: Schema.optional(Schema.Array(Schema.Int)),
});
export const PlaylistReorder = Schema.Struct({
  id: Schema.String,
  songIds: Schema.Array(Schema.String),
});

export const HomeSection = Schema.Literals([
  "recentlyPlayed",
  "mostPlayed",
  "recentlyAdded",
  "explore",
]);
export const HomeSnapshot = Schema.Struct({
  carousel: Schema.Array(LibraryAlbum),
  carouselUpdatedAt: Integer,
  sections: Schema.Record(Schema.String, Schema.Array(LibraryAlbum)),
});

export const SyncMode = Schema.Literals(["full", "incremental"]);
export const SyncProgress = Schema.Struct({
  phase: Schema.Literals([
    "idle",
    "genres",
    "playlists",
    "favorites",
    "artists",
    "albums",
    "songs",
    "done",
    "cancelled",
  ]),
  tier: Schema.NullOr(Schema.Literals(["t1", "t2", "t3"])),
  isSyncing: Schema.Boolean,
  processedItems: Schema.Int,
  totalItems: Schema.Int,
  progress: Schema.Int,
});
export type SyncProgress = typeof SyncProgress.Type;

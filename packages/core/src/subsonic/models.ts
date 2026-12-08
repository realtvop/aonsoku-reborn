import { Schema } from "effect";

export const SubsonicErrorKind = Schema.Literals([
  "notSignedIn",
  "connection",
  "timeout",
  "network",
  "transport",
  "http",
  "authentication",
  "loginRequired",
  "approvalRequired",
  "protocol",
  "server",
  "invalidResponse",
  "invalidRequest",
  "storage",
]);

export class SubsonicError extends Schema.TaggedError<SubsonicError>()(
  "SubsonicError",
  {
    kind: SubsonicErrorKind,
    code: Schema.optional(Schema.Int),
    protocolVersion: Schema.optional(Schema.String),
  },
) {}

export const AuthType = Schema.Literals(["token", "password"]);
export type AuthType = typeof AuthType.Type;

export const SubsonicServerInfo = Schema.Struct({
  protocolVersion: Schema.String,
  serverType: Schema.String,
  serverVersion: Schema.optional(Schema.String),
  openSubsonic: Schema.Boolean,
});
export type SubsonicServerInfo = typeof SubsonicServerInfo.Type;

const Text = Schema.NullOr(Schema.String);
const Integer = Schema.NullOr(Schema.Int);
const ID = { id: Schema.String };
const Artwork = { coverArt: Text };
const Starred = { starred: Text };

export const SubsonicAlbum = Schema.Struct({
  ...ID,
  ...Artwork,
  ...Starred,
  name: Schema.String,
  artist: Schema.String,
  artistId: Text,
  songCount: Schema.Int,
  duration: Schema.Int,
  year: Integer,
  genre: Text,
  playCount: Integer,
  created: Text,
  played: Text,
  recordLabels: Schema.optional(
    Schema.Array(Schema.Struct({ name: Schema.String })),
  ),
});
export type SubsonicAlbum = typeof SubsonicAlbum.Type;

export const SubsonicArtist = Schema.Struct({
  ...ID,
  ...Artwork,
  ...Starred,
  name: Schema.String,
  albumCount: Schema.Int,
  artistImageUrl: Text,
  musicBrainzId: Schema.optional(Text),
  sortName: Schema.optional(Text),
});
export type SubsonicArtist = typeof SubsonicArtist.Type;

export const SubsonicSong = Schema.Struct({
  ...ID,
  ...Artwork,
  ...Starred,
  title: Schema.String,
  album: Schema.String,
  albumId: Text,
  artist: Schema.String,
  artistId: Text,
  track: Integer,
  discNumber: Integer,
  year: Integer,
  genre: Text,
  duration: Schema.Int,
  bitRate: Integer,
  size: Integer,
  contentType: Text,
  suffix: Text,
  path: Text,
  playCount: Integer,
  created: Text,
  played: Text,
  parent: Schema.optional(Text),
  playedAt: Schema.optional(Integer),
  bpm: Schema.optional(Integer),
  comment: Schema.optional(Text),
  sortName: Schema.optional(Text),
  mediaType: Schema.optional(Text),
  musicBrainzId: Schema.optional(Text),
  genresJson: Schema.optional(Text),
  replayGainJson: Schema.optional(Text),
});
export type SubsonicSong = typeof SubsonicSong.Type;

export const SubsonicPlaylist = Schema.Struct({
  ...ID,
  ...Artwork,
  ...Starred,
  name: Schema.String,
  comment: Text,
  owner: Text,
  isPublic: Schema.NullOr(Schema.Boolean),
  songCount: Schema.Int,
  duration: Schema.Int,
  created: Text,
  changed: Text,
});
export type SubsonicPlaylist = typeof SubsonicPlaylist.Type;

export const RadioStation = Schema.Struct({
  id: Schema.String,
  name: Schema.String,
  streamUrl: Schema.String,
  homePageUrl: Text,
});

export const RadioStationInput = Schema.Struct({
  name: Schema.String,
  streamUrl: Schema.String,
  homePageUrl: Text,
});

export const SubsonicGenre = Schema.Struct({
  name: Schema.String,
  songCount: Schema.Int,
  albumCount: Schema.Int,
});
export type SubsonicGenre = typeof SubsonicGenre.Type;

export const SubsonicAlbumDetail = Schema.Struct({
  album: SubsonicAlbum,
  songs: Schema.Array(SubsonicSong),
});
export type SubsonicAlbumDetail = typeof SubsonicAlbumDetail.Type;

export const SubsonicArtistDetail = Schema.Struct({
  artist: SubsonicArtist,
  albums: Schema.Array(SubsonicAlbum),
});
export type SubsonicArtistDetail = typeof SubsonicArtistDetail.Type;

export const SubsonicPlaylistDetail = Schema.Struct({
  playlist: SubsonicPlaylist,
  songs: Schema.Array(SubsonicSong),
});
export type SubsonicPlaylistDetail = typeof SubsonicPlaylistDetail.Type;

export const SubsonicSearchResult = Schema.Struct({
  artists: Schema.Array(SubsonicArtist),
  albums: Schema.Array(SubsonicAlbum),
  songs: Schema.Array(SubsonicSong),
});
export type SubsonicSearchResult = typeof SubsonicSearchResult.Type;

export const AlbumListOptions = Schema.Struct({
  type: Schema.Literals([
    "random",
    "newest",
    "frequent",
    "recent",
    "starred",
    "alphabeticalByName",
    "alphabeticalByArtist",
    "byYear",
    "byGenre",
  ]),
  size: Schema.optional(Schema.Int),
  offset: Schema.optional(Schema.Int),
  fromYear: Schema.optional(Schema.Int),
  toYear: Schema.optional(Schema.Int),
  genre: Schema.optional(Schema.String),
});
export type AlbumListOptions = typeof AlbumListOptions.Type;

export const SearchOptions = Schema.Struct({
  query: Schema.String,
  artistCount: Schema.optional(Schema.Int),
  artistOffset: Schema.optional(Schema.Int),
  albumCount: Schema.optional(Schema.Int),
  albumOffset: Schema.optional(Schema.Int),
  songCount: Schema.optional(Schema.Int),
  songOffset: Schema.optional(Schema.Int),
});
export type SearchOptions = typeof SearchOptions.Type;

export const StarTarget = Schema.Struct({
  songIds: Schema.optional(Schema.Array(Schema.String)),
  albumIds: Schema.optional(Schema.Array(Schema.String)),
  artistIds: Schema.optional(Schema.Array(Schema.String)),
});
export type StarTarget = typeof StarTarget.Type;

export const SubsonicAlbumInfo = Schema.Struct({
  notes: Text,
  musicBrainzId: Text,
  lastFmUrl: Text,
  smallImageUrl: Text,
  mediumImageUrl: Text,
  largeImageUrl: Text,
});
export type SubsonicAlbumInfo = typeof SubsonicAlbumInfo.Type;

export const SubsonicArtistInfo = Schema.Struct({
  biography: Text,
  musicBrainzId: Text,
  lastFmUrl: Text,
  smallImageUrl: Text,
  mediumImageUrl: Text,
  largeImageUrl: Text,
  similarArtists: Schema.Array(SubsonicArtist),
});
export type SubsonicArtistInfo = typeof SubsonicArtistInfo.Type;

export const SubsonicUser = Schema.Struct({
  username: Schema.String,
  email: Text,
  scrobblingEnabled: Schema.Boolean,
  adminRole: Schema.Boolean,
  settingsRole: Schema.Boolean,
  downloadRole: Schema.Boolean,
  uploadRole: Schema.Boolean,
  playlistRole: Schema.Boolean,
  coverArtRole: Schema.Boolean,
  commentRole: Schema.Boolean,
  podcastRole: Schema.Boolean,
  streamRole: Schema.Boolean,
  jukeboxRole: Schema.Boolean,
  shareRole: Schema.Boolean,
});
export type SubsonicUser = typeof SubsonicUser.Type;

export const SubsonicScanStatus = Schema.Struct({
  scanning: Schema.Boolean,
  count: Integer,
  folderCount: Integer,
  lastScan: Text,
});
export type SubsonicScanStatus = typeof SubsonicScanStatus.Type;

export const RandomSongsOptions = Schema.Struct({
  size: Schema.optional(Schema.Int),
  genre: Schema.optional(Schema.String),
  fromYear: Schema.optional(Schema.Int),
  toYear: Schema.optional(Schema.Int),
});
export type RandomSongsOptions = typeof RandomSongsOptions.Type;

export const TopSongsOptions = Schema.Struct({
  artist: Schema.String,
  count: Schema.optional(Schema.Int),
});

export const SongsByGenreOptions = Schema.Struct({
  genre: Schema.String,
  count: Schema.optional(Schema.Int),
  offset: Schema.optional(Schema.Int),
});

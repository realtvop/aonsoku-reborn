import { Effect } from "effect";
import type { HostHttpResponse } from "../host/index.ts";
import {
  DEFAULT_PROTOCOL_VERSION,
  isSubsonicAuthError,
  parseSubsonicResponse,
  protocolVersion,
  readSubsonicError,
} from "./shared.ts";
import {
  type SubsonicAlbum,
  type SubsonicAlbumInfo,
  type SubsonicArtist,
  type SubsonicArtistInfo,
  type SubsonicScanStatus,
  type SubsonicUser,
  SubsonicError,
  type SubsonicGenre,
  type SubsonicPlaylist,
  type SubsonicSearchResult,
  type SubsonicServerInfo,
  type SubsonicSong,
} from "./models.ts";

export type JsonObject = Readonly<Record<string, unknown>>;

export function object(value: unknown): JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value)
    ? (value as JsonObject)
    : {};
}

function text(value: unknown): string | null {
  if (typeof value === "string") return value || null;
  if (typeof value === "number" && Number.isFinite(value)) return String(value);
  return null;
}

function integer(value: unknown): number | null {
  const number =
    typeof value === "string" && /^-?\d+$/.test(value) ? Number(value) : value;
  return typeof number === "number" && Number.isSafeInteger(number)
    ? number
    : null;
}

function boolean(value: unknown): boolean | null {
  if (value === true || value === "true" || value === 1 || value === "1")
    return true;
  if (value === false || value === "false" || value === 0 || value === "0")
    return false;
  return null;
}

export function items<A>(
  value: unknown,
  read: (item: JsonObject) => A | null,
): A[] {
  const results: A[] = [];
  for (const item of Array.isArray(value) ? value : [value]) {
    if (typeof item !== "object" || item === null || Array.isArray(item))
      continue;
    const result = read(object(item));
    if (result !== null) results.push(result);
  }
  return results;
}

// A missing collection represents an empty result in Subsonic. A present
// collection must decode in full before it can drive deletions or paging.
export function collection<A>(
  value: unknown,
  read: (item: JsonObject) => A | null,
): A[] {
  if (value === undefined) return [];
  return (Array.isArray(value) ? value : [value]).map((item) => {
    if (typeof item !== "object" || item === null || Array.isArray(item)) {
      throw new SubsonicError({ kind: "invalidResponse" });
    }
    const decoded = read(object(item));
    if (decoded === null) throw new SubsonicError({ kind: "invalidResponse" });
    return decoded;
  });
}

export function decodeResponse(
  response: HostHttpResponse,
  allowEmptyXmlSuccess: boolean,
) {
  return Effect.suspend(() => {
    const status = response.status;
    if (status === 401 || status === 403) {
      return Effect.fail(
        new SubsonicError({ kind: "authentication", code: status }),
      );
    }

    const envelope =
      parseSubsonicResponse(response.body, allowEmptyXmlSuccess) ?? {};
    const code = readSubsonicError(envelope).code ?? 0;
    if (envelope.status === "failed" && isSubsonicAuthError(code)) {
      return Effect.fail(
        new SubsonicError({
          kind: "authentication",
          code,
          protocolVersion: protocolVersion(envelope.version),
        }),
      );
    }
    if (status < 200 || status >= 300) {
      return Effect.fail(new SubsonicError({ kind: "http", code: status }));
    }
    if (envelope.status === "ok") return Effect.succeed(envelope);
    if (envelope.status !== "failed") {
      return Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
    }
    // Server messages can echo signed URLs. Export only the typed error code.
    return Effect.fail(
      code === 30
        ? new SubsonicError({
            kind: "protocol",
            code,
            protocolVersion: protocolVersion(envelope.version),
          })
        : new SubsonicError({ kind: "server", code }),
    );
  });
}

export function serverInfo(response: JsonObject): SubsonicServerInfo {
  const version = text(response.serverVersion);
  return {
    ...(version !== null && { serverVersion: version }),
    protocolVersion:
      protocolVersion(response.version) ?? DEFAULT_PROTOCOL_VERSION,
    serverType: text(response.type)?.toLowerCase() ?? "subsonic",
    openSubsonic: boolean(response.openSubsonic) ?? false,
  };
}

export function album(value: JsonObject): SubsonicAlbum | null {
  const id = text(value.id);
  if (id === null) return null;
  return {
    id,
    name: text(value.name) ?? "",
    artist: text(value.artist) ?? "",
    artistId: text(value.artistId),
    coverArt: text(value.coverArt),
    songCount: integer(value.songCount) ?? 0,
    duration: integer(value.duration) ?? 0,
    year: integer(value.year),
    genre: text(value.genre),
    playCount: integer(value.playCount),
    created: text(value.created),
    played: text(value.played),
    starred: text(value.starred),
    ...(Array.isArray(value.recordLabels) && {
      recordLabels: items(value.recordLabels, (label) => {
        const name = text(label.name);
        return name === null ? null : { name };
      }),
    }),
  };
}

export function radio(value: JsonObject) {
  const id = text(value.id);
  const streamUrl = text(value.streamUrl);
  if (id === null || streamUrl === null) return null;
  return {
    id,
    streamUrl,
    name: text(value.name) ?? "",
    homePageUrl: text(value.homePageUrl),
  };
}

export function artist(value: JsonObject): SubsonicArtist | null {
  const id = text(value.id);
  if (id === null) return null;
  return {
    id,
    name: text(value.name) ?? "",
    coverArt: text(value.coverArt),
    albumCount: integer(value.albumCount) ?? 0,
    artistImageUrl: text(value.artistImageUrl),
    musicBrainzId: text(value.musicBrainzId),
    sortName: text(value.sortName),
    starred: text(value.starred),
  };
}

export function song(value: JsonObject): SubsonicSong | null {
  const id = text(value.id);
  if (id === null) return null;
  return {
    id,
    title: text(value.title) ?? "",
    album: text(value.album) ?? "",
    albumId: text(value.albumId),
    artist: text(value.artist) ?? "",
    artistId: text(value.artistId),
    track: integer(value.track),
    discNumber: integer(value.discNumber),
    year: integer(value.year),
    genre: text(value.genre),
    coverArt: text(value.coverArt),
    duration: integer(value.duration) ?? 0,
    bitRate: integer(value.bitRate),
    size: integer(value.size),
    contentType: text(value.contentType),
    suffix: text(value.suffix),
    path: text(value.path),
    playCount: integer(value.playCount),
    created: text(value.created),
    played: text(value.played),
    starred: text(value.starred),
    parent: text(value.parent),
    playedAt:
      integer(value.playedAt) ??
      timestamp(text(value.playedAt) ?? text(value.played)),
    bpm: integer(value.bpm),
    comment: text(value.comment),
    sortName: text(value.sortName),
    mediaType: text(value.mediaType),
    musicBrainzId: text(value.musicBrainzId),
    genresJson: Array.isArray(value.genres)
      ? JSON.stringify(value.genres)
      : text(value.genresJson),
    replayGainJson: Object.keys(object(value.replayGain)).length
      ? JSON.stringify(value.replayGain)
      : text(value.replayGainJson),
  };
}

export function playlist(value: JsonObject): SubsonicPlaylist | null {
  const id = text(value.id);
  if (id === null) return null;
  return {
    id,
    name: text(value.name) ?? "",
    comment: text(value.comment),
    owner: text(value.owner),
    isPublic: boolean(value.public),
    songCount: integer(value.songCount) ?? 0,
    duration: integer(value.duration) ?? 0,
    created: text(value.created),
    changed: text(value.changed),
    starred: text(value.starred),
    coverArt: text(value.coverArt),
  };
}

export function genre(value: JsonObject): SubsonicGenre | null {
  const name = text(value.value);
  if (name === null) return null;
  return {
    name,
    songCount: integer(value.songCount) ?? 0,
    albumCount: integer(value.albumCount) ?? 0,
  };
}

export function searchResult(value: JsonObject): SubsonicSearchResult {
  return {
    artists: collection(value.artist, artist),
    albums: collection(value.album, album),
    songs: collection(value.song, song),
  };
}

export function albumInfo(value: JsonObject): SubsonicAlbumInfo {
  return {
    notes: text(value.notes),
    musicBrainzId: text(value.musicBrainzId),
    lastFmUrl: text(value.lastFmUrl),
    smallImageUrl: text(value.smallImageUrl),
    mediumImageUrl: text(value.mediumImageUrl),
    largeImageUrl: text(value.largeImageUrl),
  };
}

export function artistInfo(value: JsonObject): SubsonicArtistInfo {
  return {
    biography: text(value.biography),
    musicBrainzId: text(value.musicBrainzId),
    lastFmUrl: text(value.lastFmUrl),
    smallImageUrl: text(value.smallImageUrl),
    mediumImageUrl: text(value.mediumImageUrl),
    largeImageUrl: text(value.largeImageUrl),
    similarArtists: items(value.similarArtist, artist),
  };
}

export function user(value: JsonObject): SubsonicUser | null {
  const username = text(value.username);
  if (username === null) return null;
  const flag = (key: string) => boolean(value[key]) ?? false;
  return {
    username,
    email: text(value.email),
    scrobblingEnabled: flag("scrobblingEnabled"),
    adminRole: flag("adminRole"),
    settingsRole: flag("settingsRole"),
    downloadRole: flag("downloadRole"),
    uploadRole: flag("uploadRole"),
    playlistRole: flag("playlistRole"),
    coverArtRole: flag("coverArtRole"),
    commentRole: flag("commentRole"),
    podcastRole: flag("podcastRole"),
    streamRole: flag("streamRole"),
    jukeboxRole: flag("jukeboxRole"),
    shareRole: flag("shareRole"),
  };
}

export function scanStatus(value: JsonObject): SubsonicScanStatus {
  return {
    scanning: boolean(value.scanning) ?? false,
    count: integer(value.count),
    folderCount: integer(value.folderCount),
    lastScan: text(value.lastScan),
  };
}

export function timestamp(value: string | null): number | null {
  if (!value) return null;
  const iso = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?$/.test(value)
    ? value + "Z"
    : value;
  const parsed = Date.parse(iso);
  return Number.isSafeInteger(parsed) ? parsed : null;
}

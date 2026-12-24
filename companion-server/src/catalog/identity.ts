import {
  normalizeIsrc,
  normalizeName,
  sameDuration,
  songKey,
} from "./matching";

/**
 * Which of a source's artists and albums the library's own are. It goes by
 * the recordings the two share, as names differ between languages. A missed
 * match leaves the library's page as it is and a wrong one mixes two artists,
 * so the rules prefer missing.
 */

/** A source's release of a recording, as a plugin's `identify` gives it. */
export interface SourceRelease {
  externalId: string;
  durationSec: number | null;
  /** Everyone credited, in the source's order. */
  artistIds: string[];
  albumId: string | null;
  albumTitle: string | null;
  albumTrackCount: number | null;
}

export interface LibraryArtist {
  id: string;
  name: string;
}

/** A song of the library, and the source's releases of its recording. */
export interface LibrarySong {
  id: string;
  key: string | null;
  duration: number | null;
  albumId: string | null;
  albumKey: string;
  artists: LibraryArtist[];
  track: number | null;
  disc: number | null;
  isrcs: string[];
}

export interface IdentifiedSong {
  song: Pick<LibrarySong, "artists">;
  releases: SourceRelease[];
}

/** The part of an artist's or album's identified songs that must agree. */
const AGREEING = 0.6;

/** "A & B", "A、B" or "A feat. B": one artist made of several. */
const JOINED_NAME =
  /[,;/、，；]|\s(?:&|\+|x|×|and|with|vs\.?|feat\.?|ft\.?|featuring)\s/i;

/** The most counted entry, or null when others have as many. */
function winner(votes: Map<string, number>): [string, number] | null {
  const [first, second] = [...votes].sort((a, b) => b[1] - a[1]);
  return first && first[1] !== second?.[1] ? first : null;
}

/** The source's artist who is this one of the library, by their songs. */
export function pickArtist(
  artistId: string,
  songs: readonly IdentifiedSong[],
): string | null {
  const votes = new Map<string, number>();
  let counted = 0;
  let alike = 0;
  let name = "";
  for (const { song, releases } of songs) {
    const credits = releases.find(
      ({ artistIds }) => artistIds.length > 0,
    )?.artistIds;
    const place = song.artists.findIndex(({ id }) => id === artistId);
    if (!credits || place < 0) continue;
    counted++;
    name = song.artists[place].name;
    // The same people in the same order; else the first is the main artist
    // on both sides, and anyone later one of the source's others.
    const same = credits.length === song.artists.length;
    if (same) alike++;
    const named = same
      ? [credits[place]]
      : place === 0
        ? credits.slice(0, 1)
        : credits.slice(1);
    for (const id of new Set(named)) votes.set(id, (votes.get(id) ?? 0) + 1);
  }
  const best = winner(votes);
  if (!best || best[1] < counted * AGREEING) return null;
  // A library that writes several artists as one has no page for any of
  // them, and one song with guests does not tell who is who.
  if (alike === 0 && (counted < 2 || JOINED_NAME.test(name))) return null;
  if (counted === 1) {
    const [only] = songs.filter(({ releases }) => releases.length > 0);
    if (only.song.artists.length !== 1) return null;
  }
  return best[0];
}

/** An album's name without what some sources add to it. */
export function albumKey(title: string | null | undefined): string {
  return normalizeName(title).replace(/ (?:single|ep)$/, "");
}

/**
 * The source's album that holds an album's songs. Of several releases with
 * as many of them it is the one of the same name, then the shortest, so a
 * complete album does not seem to lack a longer edition's songs.
 */
export function pickAlbum(
  title: string,
  songs: readonly { releases: SourceRelease[] }[],
): string | null {
  const albums = new Map<
    string,
    { songs: number; title: string; trackCount: number }
  >();
  let identified = 0;
  for (const { releases } of songs) {
    if (releases.length === 0) continue;
    identified++;
    const seen = new Set<string>();
    for (const { albumId, albumTitle, albumTrackCount } of releases) {
      if (!albumId || seen.has(albumId)) continue;
      seen.add(albumId);
      const album = albums.get(albumId);
      if (album) album.songs++;
      else {
        albums.set(albumId, {
          songs: 1,
          title: albumKey(albumTitle),
          trackCount: albumTrackCount ?? Number.POSITIVE_INFINITY,
        });
      }
    }
  }
  const most = Math.max(0, ...[...albums.values()].map((album) => album.songs));
  if (most === 0 || most < identified * AGREEING) return null;
  const key = albumKey(title);
  const best = [...albums].filter(([, album]) => album.songs === most);
  const named = best.filter(([, album]) => key && album.title === key);
  // Without the name, enough of the album has to be there to know it by.
  if (named.length === 0 && (most < 3 || most < songs.length / 2)) return null;
  const [found] = (named.length > 0 ? named : best).sort(
    ([a, one], [b, other]) =>
      one.trackCount - other.trackCount || a.localeCompare(b),
  );
  return found[0];
}

/** A track of a source's album, as its page lists it. */
export interface AlbumTrack {
  externalId: string;
  title: string;
  artist: string | null;
  durationSec: number | null;
  trackNumber: number | null;
  discNumber?: number | null;
  isrc?: string | null;
}

/**
 * Which songs of a library album are which tracks of the source's, by
 * external ID. The albums are known to be the same one, so the place on it
 * with the length tells a track whatever its name.
 */
export function matchAlbumTracks(
  tracks: readonly AlbumTrack[],
  songs: readonly LibrarySong[],
): Map<string, string> {
  const found = new Map<string, string>();
  const free = new Set(songs);
  const rules: ((track: AlbumTrack, song: LibrarySong) => boolean)[] = [
    (track, song) => {
      const isrc = normalizeIsrc(track.isrc);
      return isrc !== null && song.isrcs.includes(isrc);
    },
    (track, song) => {
      const key = songKey(track.title, track.artist);
      return (
        key !== null &&
        key === song.key &&
        sameDuration(track.durationSec, song.duration)
      );
    },
    (track, song) =>
      track.trackNumber !== null &&
      track.trackNumber === song.track &&
      (track.discNumber ?? 1) === (song.disc || 1) &&
      sameDuration(track.durationSec, song.duration),
  ];
  for (const fits of rules) {
    for (const track of tracks) {
      if (found.has(track.externalId)) continue;
      for (const song of free) {
        if (!fits(track, song)) continue;
        found.set(track.externalId, song.id);
        free.delete(song);
        break;
      }
    }
  }
  return found;
}

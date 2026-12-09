import type { SearchItem } from "../providers/types";
import { randomToken } from "../util/ids";

/**
 * Station sessions. A session lives in memory for two hours after its last
 * use and keeps the plugin's own state. Everything it played or was offered
 * is never offered again.
 */

export const SESSION_TTL_MS = 2 * 60 * 60_000;
const MAX_SESSIONS = 200;
const MAX_SEEN = 2000;

/** A track by provider and id. */
export type TrackKey = string;
export const trackKey = (provider: string, externalId: string): TrackKey =>
  `${provider}\0${externalId}`;

/** The same song from any provider: its artist and title, simplified. */
export function songKey(artist: string | null, title: string): string {
  const plain = (text: string) =>
    text
      .toLowerCase()
      .normalize("NFKD")
      .replace(/\p{M}/gu, "")
      // "(Remastered 2011)", "[Live]", "- Radio Edit" and feat. credits.
      .replace(/\s*[([].*?[)\]]/g, "")
      .replace(/\s+-\s+.*$/, "")
      .replace(/\s+(feat|ft)\.?\s.*$/, "")
      .replace(/[^\p{L}\p{N}]+/gu, " ")
      .trim();
  return `${plain(artist ?? "")}\0${plain(title)}`;
}

export interface StationSpec {
  provider: string;
  stationId: string;
}

export interface StationSession {
  id: string;
  spec: StationSpec;
  expires: number;
  /** The plugin's state for the station. */
  pluginSession: string | null;
  /** Tracks offered or played, by provider and id. */
  seen: Set<TrackKey>;
  /** Songs offered, played or in the listener's library. */
  seenSongs: Set<string>;
}

export class StationSessions {
  #sessions = new Map<string, StationSession>();
  constructor(private readonly now: () => number = Date.now) {}

  /** The session, kept two more hours; null when it ended. */
  get(id: string): StationSession | null {
    const session = this.#sessions.get(id);
    if (!session) return null;
    if (session.expires <= this.now()) {
      this.#sessions.delete(id);
      return null;
    }
    session.expires = this.now() + SESSION_TTL_MS;
    // Most recently used last, so the oldest is dropped first.
    this.#sessions.delete(id);
    this.#sessions.set(id, session);
    return session;
  }

  create(spec: StationSpec): StationSession {
    const session: StationSession = {
      id: randomToken(18),
      spec,
      expires: this.now() + SESSION_TTL_MS,
      pluginSession: null,
      seen: new Set(),
      seenSongs: new Set(),
    };
    this.#sessions.set(session.id, session);
    for (const [id, entry] of this.#sessions) {
      if (this.#sessions.size <= MAX_SESSIONS && entry.expires > this.now())
        break;
      this.#sessions.delete(id);
    }
    return session;
  }

  get size() {
    return this.#sessions.size;
  }
}

/** Records what the listener played or gave feedback on. */
export function applyListening(
  session: StationSession,
  tracks: { provider: string; externalId: string }[],
) {
  for (const track of tracks) {
    remember(session.seen, trackKey(track.provider, track.externalId));
  }
}

/** Marks songs the listener already has, so the mixer skips them. */
export function excludeSongs(
  session: StationSession,
  songs: { title: string; artist: string | null }[],
) {
  for (const song of songs) {
    remember(session.seenSongs, songKey(song.artist, song.title));
  }
}

/**
 * Takes up to `limit` tracks of the plugin's answer, never one already seen
 * or the same song again, and records them in the session.
 */
export function pickTracks(
  session: StationSession,
  provider: string,
  items: SearchItem[],
  limit: number,
): SearchItem[] {
  const picked: SearchItem[] = [];
  for (const item of items) {
    if (picked.length >= limit) break;
    if (item.type !== "track") continue;
    const key = trackKey(provider, item.externalId);
    const song = songKey(item.artist, item.title);
    if (session.seen.has(key) || session.seenSongs.has(song)) continue;
    remember(session.seen, key);
    remember(session.seenSongs, song);
    picked.push(item);
  }
  return picked;
}

/** The ids a provider must not offer again, newest last. */
export function seenIds(session: StationSession, provider: string): string[] {
  const prefix = `${provider}\0`;
  return [...session.seen]
    .filter((key) => key.startsWith(prefix))
    .map((key) => key.slice(prefix.length))
    .slice(-500);
}

function remember<T>(set: Set<T>, value: T) {
  set.delete(value);
  set.add(value);
  if (set.size > MAX_SEEN) {
    const oldest = set.values().next().value;
    if (oldest !== undefined) set.delete(oldest);
  }
}

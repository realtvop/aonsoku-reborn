import type {
  SearchItem,
  StationFeedback,
  StationSeeds,
  StationSignal,
} from "../providers/types";
import { randomToken } from "../util/ids";

/**
 * Station sessions and the Discovery Station mixer. A session lives in
 * memory for two hours after its last use: a provider station keeps the
 * plugin's own state, Discovery Station its seeds as the listener's feedback
 * changed them. Everything it played or was offered is never offered again.
 */

export const SESSION_TTL_MS = 2 * 60 * 60_000;
const MAX_SESSIONS = 200;
const MAX_SEEDS = 20;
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

const artistKey = (name: string) => songKey(name, "").split("\0")[0];

export type StationSpec =
  | { kind: "station"; provider: string; stationId: string }
  | { kind: "discovery"; seeds: StationSeeds };

export interface StationSession {
  id: string;
  spec: StationSpec;
  expires: number;
  /** The plugin's state for a provider station. */
  pluginSession: string | null;
  /** Discovery Station's seeds after feedback. */
  seeds: StationSeeds;
  /** Artists the listener asked for less of. */
  bannedArtists: Set<string>;
  /** Tracks offered or played, by provider and id. */
  seen: Set<TrackKey>;
  /** Songs offered, played or in the listener's library, from any provider. */
  seenSongs: Set<string>;
  /** The artist of each track offered, for feedback. */
  artists: Map<TrackKey, string>;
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
      seeds:
        spec.kind === "discovery"
          ? {
              artists: spec.seeds.artists.slice(0, MAX_SEEDS),
              tracks: spec.seeds.tracks.slice(0, MAX_SEEDS),
            }
          : { artists: [], tracks: [] },
      bannedArtists: new Set(),
      seen: new Set(),
      seenSongs: new Set(),
      artists: new Map(),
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

/** Records what the listener played and how they took it. */
export function applyListening(
  session: StationSession,
  played: { provider: string; externalId: string }[],
  feedback: (StationFeedback & { provider: string })[],
) {
  for (const track of played) {
    remember(session.seen, trackKey(track.provider, track.externalId));
  }
  for (const entry of feedback) {
    const key = trackKey(entry.provider, entry.externalId);
    remember(session.seen, key);
    const artist = session.artists.get(key);
    if (!artist || session.spec.kind !== "discovery") continue;
    reweight(session, artist, entry.signal);
  }
}

function reweight(
  session: StationSession,
  artist: string,
  signal: StationSignal,
) {
  const key = artistKey(artist);
  if (signal === "less") {
    session.bannedArtists.add(key);
    session.seeds = {
      artists: session.seeds.artists.filter((a) => artistKey(a.name) !== key),
      tracks: session.seeds.tracks.filter(
        (t) => !t.artist || artistKey(t.artist) !== key,
      ),
    };
  } else if (signal === "more") {
    session.bannedArtists.delete(key);
    session.seeds = {
      ...session.seeds,
      artists: [
        { name: artist },
        ...session.seeds.artists.filter((a) => artistKey(a.name) !== key),
      ].slice(0, MAX_SEEDS),
    };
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
 * Takes up to `limit` new tracks from each provider's answer in turn, never
 * one already seen, by a banned artist, or a song another provider already
 * offered, and records them in the session.
 */
export function mixTracks(
  session: StationSession,
  answers: { provider: string; items: SearchItem[] }[],
  limit: number,
): { provider: string; item: SearchItem }[] {
  const queues = answers.map(({ provider, items }) => ({
    provider,
    items: items.filter((item) => item.type === "track"),
  }));
  const picked: { provider: string; item: SearchItem }[] = [];
  let index = 0;
  while (picked.length < limit && queues.some((q) => q.items.length > 0)) {
    const queue = queues[index++ % queues.length];
    const item = queue.items.shift();
    if (!item) continue;
    const key = trackKey(queue.provider, item.externalId);
    const song = songKey(item.artist, item.title);
    if (session.seen.has(key) || session.seenSongs.has(song)) continue;
    if (item.artist && session.bannedArtists.has(artistKey(item.artist)))
      continue;
    remember(session.seen, key);
    remember(session.seenSongs, song);
    if (item.artist) session.artists.set(key, item.artist);
    picked.push({ provider: queue.provider, item });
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

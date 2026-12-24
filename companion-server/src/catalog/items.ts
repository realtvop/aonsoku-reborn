import type { Database } from "bun:sqlite";
import type { SearchItem, SearchType } from "../providers/types";
import { normalizeIsrc } from "./matching";

const DAY_MS = 24 * 3600_000;
const KEEP_MS = 30 * DAY_MS;
/** A played song stays in the clients' histories, which need its cover. */
const KEEP_PLAYED_MS = 365 * DAY_MS;

/** What of a song tells whether the library has it. */
export type ListedTrack = Pick<
  SearchItem,
  "externalId" | "title" | "artist" | "album" | "durationSec" | "isrc"
>;

export interface TrackList {
  tracks: ListedTrack[];
  /** When its songs last changed, in ms. */
  changedAt: number;
}

/**
 * Items the API has listed, for 30 days, so a later request names one by its
 * ID only and its source URL comes from the plugin, not from the client.
 * Played ones stay for a year.
 */
export class ItemStore {
  constructor(private readonly db: Database) {}

  remember(provider: string, items: SearchItem[]) {
    const insert = this.db.query(
      `INSERT INTO discovery_items (provider, external_id, type, item, seen_at)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT (provider, external_id, type) DO UPDATE SET
         item = excluded.item, seen_at = excluded.seen_at`,
    );
    const now = Date.now();
    this.db.transaction(() => {
      for (const item of items) {
        // An artist is a page and a station a stream, not downloads.
        if (item.type === "artist" || item.type === "station") continue;
        insert.run(
          provider,
          item.externalId,
          item.type,
          JSON.stringify(item),
          now,
        );
      }
    })();
  }

  get(
    provider: string,
    externalId: string,
    type: SearchType,
  ): SearchItem | null {
    const row = this.db
      .query(
        "SELECT item FROM discovery_items WHERE provider = ? AND external_id = ? AND type = ?",
      )
      .get(provider, externalId, type) as { item: string } | null;
    return row ? (JSON.parse(row.item) as SearchItem) : null;
  }

  /** A song is being played: it and its album are kept longer. */
  markPlayed(provider: string, externalId: string) {
    const albumId = this.get(provider, externalId, "track")?.albumId ?? null;
    this.db
      .query(
        `UPDATE discovery_items SET played_at = ?
         WHERE provider = ? AND ((external_id = ? AND type = 'track')
           OR (external_id = ? AND type = 'album'))`,
      )
      .run(Date.now(), provider, externalId, albumId);
  }

  /** The cover URL an item was last listed with, whatever its type. */
  artworkUrl(provider: string, externalId: string): string | null {
    const rows = this.db
      .query(
        `SELECT item FROM discovery_items
         WHERE provider = ? AND external_id = ? ORDER BY seen_at DESC`,
      )
      .all(provider, externalId) as { item: string }[];
    for (const { item } of rows) {
      const { artworkUrl } = JSON.parse(item) as SearchItem;
      if (artworkUrl) return artworkUrl;
    }
    return null;
  }

  /** Keeps the whole track list of an album or playlist. */
  rememberTracks(provider: string, item: SearchItem, songs: SearchItem[]) {
    if (item.type !== "album" && item.type !== "playlist") return;
    this.remember(provider, [item]);
    const ids = (tracks: ListedTrack[]) =>
      JSON.stringify(tracks.map((track) => track.externalId).sort());
    const before = this.tracks(provider, item.externalId, item.type);
    const tracks = songs.map(
      ({ externalId, title, artist, album, durationSec, isrc }) => ({
        externalId,
        title,
        artist,
        album,
        durationSec,
        isrc,
      }),
    );
    this.db
      .query(
        `UPDATE discovery_items SET tracks = ?, tracks_at = ?
         WHERE provider = ? AND external_id = ? AND type = ?`,
      )
      .run(
        JSON.stringify(tracks),
        before && ids(before.tracks) === ids(tracks)
          ? before.changedAt
          : Date.now(),
        provider,
        item.externalId,
        item.type,
      );
  }

  /** The songs of an album or playlist; null until its page was opened. */
  tracks(
    provider: string,
    externalId: string,
    type: SearchType,
  ): TrackList | null {
    const row = this.db
      .query(
        "SELECT tracks, tracks_at FROM discovery_items WHERE provider = ? AND external_id = ? AND type = ?",
      )
      .get(provider, externalId, type) as {
      tracks: string | null;
      tracks_at: number | null;
    } | null;
    if (!row?.tracks) return null;
    return {
      tracks: JSON.parse(row.tracks) as ListedTrack[],
      changedAt: row.tracks_at ?? 0,
    };
  }

  /** The recording code any of the providers listed a song with. */
  isrc(providers: string[], externalId: string): string | null {
    for (const provider of providers) {
      const isrc = normalizeIsrc(this.get(provider, externalId, "track")?.isrc);
      if (isrc) return isrc;
    }
    return null;
  }

  sweep(now = Date.now()) {
    this.db
      .query(
        `DELETE FROM discovery_items
         WHERE seen_at < ? AND coalesce(played_at, 0) < ?`,
      )
      .run(now - KEEP_MS, now - KEEP_PLAYED_MS);
  }
}

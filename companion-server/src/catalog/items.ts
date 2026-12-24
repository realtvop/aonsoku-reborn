import type { Database } from "bun:sqlite";
import type { SearchItem, SearchType } from "../providers/types";
import { normalizeIsrc } from "./matching";

const KEEP_MS = 30 * 24 * 3600_000;

/**
 * Items the API has listed, for 30 days, so a later request names one by its
 * ID only and its source URL comes from the plugin, not from the client.
 */
export class ItemStore {
  constructor(private readonly db: Database) {}

  remember(provider: string, items: SearchItem[]) {
    const insert = this.db.query(
      `INSERT OR REPLACE INTO discovery_items (provider, external_id, type, item, seen_at)
       VALUES (?, ?, ?, ?, ?)`,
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
      .query("DELETE FROM discovery_items WHERE seen_at < ?")
      .run(now - KEEP_MS);
  }
}

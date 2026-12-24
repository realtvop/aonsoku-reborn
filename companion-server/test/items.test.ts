import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { ItemStore } from "../src/catalog/items";
import { openDatabase } from "../src/db";
import type { SearchItem } from "../src/providers/types";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-items-"));
const db = openDatabase(root);
afterAll(() => {
  db.close();
  rmSync(root, { recursive: true, force: true });
});

const item = (
  externalId: string,
  type: SearchItem["type"],
  albumId: string | null = null,
): SearchItem => ({
  externalId,
  type,
  title: externalId,
  artist: null,
  album: null,
  durationSec: null,
  artworkUrl: `https://covers.example/${externalId}`,
  sourceUrl: null,
  qualityHint: null,
  supportsInstantPreview: true,
  artistId: null,
  albumId,
  releaseDate: null,
  trackCount: null,
  trackNumber: null,
  description: null,
});

const DAY = 24 * 3600_000;

test("a played song and its album outlive the items only listed", () => {
  const items = new ItemStore(db);
  items.remember("fake", [
    item("played", "track", "its-album"),
    item("its-album", "album"),
    item("listed", "track"),
  ]);
  items.markPlayed("fake", "played");

  items.sweep(Date.now() + 40 * DAY);
  expect(items.artworkUrl("fake", "played")).toEndWith("/played");
  expect(items.artworkUrl("fake", "its-album")).toEndWith("/its-album");
  expect(items.artworkUrl("fake", "listed")).toBeNull();

  items.sweep(Date.now() + 400 * DAY);
  expect(items.artworkUrl("fake", "played")).toBeNull();
});

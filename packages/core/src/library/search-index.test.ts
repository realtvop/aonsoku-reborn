import { DatabaseSync } from "node:sqlite";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { createSearchKeys, searchFilters } from "./search-index.ts";
import {
  latinQuery,
  matchesSearchKeys,
  searchKeys,
} from "./transliteration.ts";

const titles = ["告白气球", "夜曲", "我的地盘", "上海一九四三", "夜に駆ける"];

describe("search index", () => {
  let db: DatabaseSync;

  beforeAll(() => {
    db = new DatabaseSync(":memory:");
    db.exec(createSearchKeys.sql);
    db.exec("CREATE TABLE songs (title TEXT)");
    for (const title of titles) {
      const { pinyin, romaji } = searchKeys(title);
      db.prepare("INSERT INTO songs VALUES (?)").run(title);
      db.prepare("INSERT INTO search_keys_v1 VALUES (?, ?, ?)").run(
        title,
        pinyin,
        romaji,
      );
    }
  });
  afterAll(() => db.close());

  // "wo", "sh", "ch" and "ou" are one letter in the romaji of the keys.
  it.each(["wo", "sh", "ch", "ou", "ye", "yequ", "gbqq", "yoru"])(
    "finds in SQL what the keys match for %s",
    (query) => {
      const [[condition, ...params]] = searchFilters(query, ["title"]);
      const found = db
        .prepare(`SELECT title FROM songs WHERE ${condition}`)
        .all(...params)
        .map(({ title }) => title);
      const latin = latinQuery(query);
      expect(found).toEqual(
        titles.filter(
          (title) => latin && matchesSearchKeys(searchKeys(title), latin),
        ),
      );
    },
  );

  it("finds only the matching title for a short pinyin", () => {
    const [[condition, ...params]] = searchFilters("wo", ["title"]);
    expect(
      db.prepare(`SELECT title FROM songs WHERE ${condition}`).all(...params),
    ).toEqual([{ title: "我的地盘" }]);
  });
});

import { Effect, Schema, Semaphore } from "effect";
import type { CoreSqlClient } from "./sql-client.ts";
import { statement } from "./sql-client.ts";
import { latinQuery, searchKeyPattern, searchKeys } from "./transliteration.ts";

// The version in the name builds the keys anew when their spelling changes.
const TABLE = "search_keys_v1";
// QuickJS takes about a millisecond per text; playback shares its thread.
const CHUNK_SIZE = 25;
const CJK = "*[぀-ヿ㐀-鿿ｦ-ﾝ]*";
const sources = [
  ["artists", "name"],
  ["albums", "name"],
  ["albums", "artist"],
  ["playlists", "name"],
  ["genres", "value"],
  ["albums", "genre"],
  ["songs", "title"],
  ["songs", "artist"],
  ["songs", "album"],
] as const;

export type SqlFilter = readonly [
  condition: string,
  ...params: readonly (string | number)[],
];

export const createSearchKeys = statement(
  `CREATE TABLE IF NOT EXISTS ${TABLE} (
    text TEXT PRIMARY KEY NOT NULL, pinyin TEXT NOT NULL, romaji TEXT NOT NULL
  )`,
);
export const eraseSearchKeys = statement(`DELETE FROM ${TABLE}`);

function words(query: string | undefined): string[] {
  return (query ?? "").trim().split(/\s+/).filter(Boolean);
}

/** Whether pinyin or romaji may answer a search. */
export function isLatinSearch(query: string | undefined): boolean {
  return words(query).some((word) => latinQuery(word) !== null);
}

/**
 * One filter per word: it has to be in a column as it is typed, or with
 * `transliterated` also as the pinyin or romaji of that column.
 */
export function searchFilters(
  query: string | undefined,
  columns: readonly string[],
  transliterated = true,
): SqlFilter[] {
  return words(query).map((word) => {
    const pattern = "%" + word.replace(/[\\%_]/g, "\\$&") + "%";
    const typed = columns.map((column) => column + " LIKE ? ESCAPE '\\'");
    const latin = transliterated ? latinQuery(word) : null;
    // One letter is no pattern ("sh" is "s" in romaji), and the empty one
    // would match every text without that spelling.
    const spellings = (["pinyin", "romaji"] as const).flatMap((spelling) => {
      const glob = latin && searchKeyPattern(latin[spelling]);
      return glob ? [{ spelling, glob }] : [];
    });
    if (spellings.length === 0)
      return ["(" + typed.join(" OR ") + ")", ...columns.map(() => pattern)];
    const keys = `(SELECT text FROM ${TABLE} WHERE ${spellings
      .map(({ spelling }) => `${spelling} GLOB ?`)
      .join(" OR ")})`;
    return [
      "(" +
        [...typed, ...columns.map((column) => `${column} IN ${keys}`)].join(
          " OR ",
        ) +
        ")",
      ...columns.map(() => pattern),
      ...columns.flatMap(() => spellings.map(({ glob }) => glob)),
    ];
  });
}

/**
 * Keeps the pinyin and romaji of the library's Chinese and Japanese names.
 * Every chunk is saved, so a build that is interrupted goes on from there.
 */
export function makeSearchIndex(sql: CoreSqlClient["Service"]) {
  return Effect.map(Semaphore.make(1), (lock) => {
    let changes = 1;
    let indexed = 0;

    const build = lock.withPermit(
      Effect.gen(function* () {
        const current = changes;
        if (indexed === current) return;
        for (const [table, column] of sources) {
          const rows = yield* sql.query(
            statement(
              `SELECT DISTINCT ${column} AS text FROM ${table}
               WHERE ${column} GLOB ? AND ${column} NOT IN (SELECT text FROM ${TABLE})`,
              CJK,
            ),
            Schema.Struct({ text: Schema.String }),
          );
          for (let i = 0; i < rows.length; i += CHUNK_SIZE)
            yield* sql.transaction(
              rows.slice(i, i + CHUNK_SIZE).map(({ text }) => {
                const { pinyin, romaji } = searchKeys(text);
                return statement(
                  `INSERT OR REPLACE INTO ${TABLE} (text, pinyin, romaji) VALUES (?, ?, ?)`,
                  text,
                  pinyin,
                  romaji,
                );
              }),
            );
        }
        indexed = current;
      }),
    );

    return {
      build,
      /** After names were written. */
      changed: () => {
        changes++;
      },
      /** Waits a moment for the names a search needs, never for a whole library. */
      prepare: (query: string | undefined) =>
        isLatinSearch(query)
          ? build.pipe(Effect.timeoutOption("250 millis"), Effect.ignore)
          : Effect.void,
    };
  });
}

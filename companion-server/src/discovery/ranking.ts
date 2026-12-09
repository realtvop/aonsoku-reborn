import { Converter } from "opencc-js/t2cn";
import type { SearchItem } from "../providers/types";

/**
 * Search results from several providers in one list. Each provider already
 * sorts its own answer by relevance, so that order is kept; the lists are
 * merged by how well each one's next result matches the query, so the best
 * matches lead whichever provider they come from, and no provider takes
 * more than two places in a row while another still has a match, so every
 * provider shows near the top. A link or a query that matches nothing keeps
 * the providers in turn.
 */

// Traditional Chinese (Taiwan and Hong Kong forms) as Simplified, so a
// query in either script matches names in the other.
const fromTaiwan = Converter({ from: "tw", to: "cn" });
const fromHongKong = Converter({ from: "hk", to: "cn" });

/**
 * Lower-cased, Chinese in Simplified characters, without accents and
 * punctuation, words split by spaces.
 */
export function plainText(text: string): string {
  return fromHongKong(fromTaiwan(text))
    .toLowerCase()
    .normalize("NFKD")
    .replace(/\p{M}/gu, "")
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

/** How well an item matches the query, from 0 (not at all) to 1. */
export function matchScore(query: string, item: SearchItem): number {
  const q = plainText(query);
  if (!q) return 0;
  const title = plainText(item.title);
  const artist = plainText(item.artist ?? "");
  if (
    title === q ||
    (artist && (`${title} ${artist}` === q || `${artist} ${title}` === q))
  ) {
    return 1;
  }
  const words = q.split(" ");
  const inTitle = words.filter((word) => title.includes(word)).length;
  const haystack = `${title} ${artist} ${plainText(item.album ?? "")}`;
  const found = words.filter((word) => haystack.includes(word)).length;
  if (found === 0) return 0;
  const coverage = found / words.length;
  let score = 0.6 * coverage + 0.2 * (inTitle / words.length);
  if (title.startsWith(q)) score += 0.1;
  return Math.min(score, 0.95);
}

/** Places one provider may take in a row while another has a match. */
const MAX_RUN = 2;

const isLink = (query: string) => /^[a-z][a-z0-9+.-]*:\/\//i.test(query);

/**
 * Merges each provider's results, taking at each step the next result that
 * matches the query best; on a tie the providers take turns, starting with
 * the first listed. After `MAX_RUN` places in a row from one provider, the
 * best next result of another that matches at all comes first. Each
 * provider's own order is never changed.
 */
export function rankResults<T extends { item: SearchItem }>(
  query: string,
  lists: T[][],
): T[] {
  const scored = lists.map((list) =>
    list.map((entry) => ({
      entry,
      score: isLink(query) ? 0 : matchScore(query, entry.item),
    })),
  );
  const heads = scored.map(() => 0);
  const merged: T[] = [];
  let turn = 0;
  let last = -1;
  let run = 0;
  // The provider whose next result matches best, skipping `skip`; equal
  // scores (a link, or nothing matching) take the providers in turn.
  const pick = (skip: number) => {
    let best = -1;
    for (let step = 0; step < scored.length; step++) {
      const index = (turn + step) % scored.length;
      const next = scored[index][heads[index]];
      if (!next || index === skip) continue;
      if (best === -1 || next.score > scored[best][heads[best]].score) {
        best = index;
      }
    }
    return best;
  };
  for (;;) {
    let best = pick(-1);
    if (best === -1) return merged;
    if (best === last && run >= MAX_RUN) {
      const other = pick(best);
      if (other !== -1 && scored[other][heads[other]].score > 0) best = other;
    }
    run = best === last ? run + 1 : 1;
    last = best;
    merged.push(scored[best][heads[best]].entry);
    heads[best]++;
    turn = (best + 1) % scored.length;
  }
}

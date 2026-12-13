import {
  isTransliterable,
  latinQuery,
  matchesSearchKeys,
  type SearchKeys,
  searchKeys,
} from "@aonsoku/core/library-search";

/**
 * Normalize text for search matching:
 * - Decompose diacritics (é → e, ü → u, etc.)
 * - Convert to lowercase
 * - Collapse whitespace
 */
export function normalizeSearchText(text: string): string {
  return text
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .toLocaleLowerCase()
    .trim()
    .replace(/\s+/g, " ");
}

/**
 * Tokenize a search query into individual terms for matching.
 * Empty terms are filtered out.
 */
export function tokenizeQuery(query: string): string[] {
  return normalizeSearchText(query)
    .split(" ")
    .map((t) => t.trim())
    .filter((t) => t.length > 0);
}

/**
 * Check if the full query string is contained in any target string.
 * Uses normalized comparison for diacritic-insensitive matching.
 */
export function matchesQuery(
  query: string,
  targets: (string | undefined | null)[],
): boolean {
  const normalizedQuery = normalizeSearchText(query);
  if (normalizedQuery.length === 0) return false;
  return targets
    .filter(Boolean)
    .some((t) => normalizeSearchText(t!).includes(normalizedQuery));
}

/**
 * Check if any single query token is found in a set of target strings.
 * Uses normalized comparison for diacritic-insensitive matching.
 */
export function matchesAnyToken(
  tokens: string[],
  targets: (string | undefined | null)[],
): boolean {
  const normalizedTargets = targets
    .filter(Boolean)
    .map((t) => normalizeSearchText(t!));
  for (const token of tokens) {
    for (const target of normalizedTargets) {
      if (target.includes(token)) {
        return true;
      }
    }
  }
  return false;
}

type SearchTargets = (string | undefined | null)[];

const MAX_CACHED_KEYS = 200_000;
const cachedKeys = new Map<string, SearchKeys>();

function keysOf(text: string): SearchKeys {
  let keys = cachedKeys.get(text);
  if (!keys) {
    keys = searchKeys(text);
    if (cachedKeys.size >= MAX_CACHED_KEYS) cachedKeys.clear();
    cachedKeys.set(text, keys);
  }
  return keys;
}

function includesAllTokens(tokens: string[], targets: SearchTargets): boolean {
  const normalizedTargets = targets
    .filter(Boolean)
    .map((t) => normalizeSearchText(t!));
  return tokens.every((token) =>
    normalizedTargets.some((target) => target.includes(token)),
  );
}

/**
 * Check if all query tokens are found in a set of target strings.
 * Each token must match at least one target, but not every token
 * needs to match the same target. A Latin token also matches the pinyin or
 * romaji of a Chinese or Japanese target.
 */
export function matchesAllTokens(
  tokens: string[],
  targets: SearchTargets,
): boolean {
  if (tokens.length === 0) return false;
  if (includesAllTokens(tokens, targets)) return true;
  const transliterable = targets.filter(
    (target): target is string => !!target && isTransliterable(target),
  );
  if (transliterable.length === 0) return false;
  return tokens.every((token) => {
    if (includesAllTokens([token], targets)) return true;
    const latin = latinQuery(token);
    return (
      latin !== null &&
      transliterable.some((target) => matchesSearchKeys(keysOf(target), latin))
    );
  });
}

// A large library is searched in slices, so typing stays responsive.
const SEARCH_SLICE_MS = 16;

/**
 * The items of a local list that match every word of `query`, those that
 * match as typed before those found by pinyin or romaji.
 */
export async function searchItems<T>(
  items: readonly T[],
  query: string,
  targetsOf: (item: T) => SearchTargets,
  limit = Number.POSITIVE_INFINITY,
): Promise<T[]> {
  const tokens = tokenizeQuery(query);
  if (tokens.length === 0) return [];
  const typed: T[] = [];
  const transliterated: T[] = [];
  let sliceStart = performance.now();
  for (const item of items) {
    if (typed.length >= limit) break;
    const targets = targetsOf(item);
    if (includesAllTokens(tokens, targets)) typed.push(item);
    else if (transliterated.length < limit && matchesAllTokens(tokens, targets))
      transliterated.push(item);
    if (performance.now() - sliceStart > SEARCH_SLICE_MS) {
      await new Promise((resolve) => setTimeout(resolve, 0));
      sliceStart = performance.now();
    }
  }
  return [...typed, ...transliterated].slice(0, limit);
}

/**
 * Strict semantic versions (semver.org) and the range syntax plugins may use
 * in `engines.companion`. `Bun.semver` compares and matches, but accepts
 * anything as a range, so ranges are checked here first.
 */

const SEMVER =
  /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$/;

/** One comparator: `>=1.2.0`, `^0.2`, `~1.4.x`, `1.x`, `*`. */
const COMPARATOR =
  /^(?:\*|(?:>=|<=|>|<|=|\^|~)?(?:0|[1-9]\d*|x|\*)(?:\.(?:0|[1-9]\d*|x|\*)){0,2}(?:-[0-9A-Za-z-.]+)?)$/;

export function isSemver(value: string): boolean {
  return SEMVER.test(value);
}

/** `v1.2.3` → `1.2.3`; other tags are returned trimmed. */
export function versionFromTag(tag: string): string {
  const trimmed = tag.trim();
  return /^v\d/i.test(trimmed) ? trimmed.slice(1) : trimmed;
}

/**
 * A range such as `>=0.2.0`, `^0.2.0`, `>=0.2.0 <1.0.0` or
 * `^0.2.0 || ^1.0.0`. Hyphen ranges and anything else are refused.
 */
export function isValidRange(range: string): boolean {
  const alternatives = range.split("||").map((part) => part.trim());
  if (alternatives.some((part) => part === "")) return false;
  return alternatives.every((part) =>
    part.split(/\s+/).every((comparator) => COMPARATOR.test(comparator)),
  );
}

export function satisfies(version: string, range: string): boolean {
  if (!isSemver(version) || !isValidRange(range)) return false;
  return Bun.semver.satisfies(version, range);
}

/** Orders two versions; anything that is not semver sorts first. */
export function compareVersions(a: string, b: string): -1 | 0 | 1 {
  const validA = isSemver(a);
  const validB = isSemver(b);
  if (!validA || !validB) {
    if (validA === validB) return a === b ? 0 : a < b ? -1 : 1;
    return validA ? 1 : -1;
  }
  return Bun.semver.order(a, b);
}

export type UpdateKind = "major" | "minor" | "patch" | "prerelease";

/** How far `to` is from `from`, or null when it is not newer. */
export function updateKind(from: string, to: string): UpdateKind | null {
  if (!isSemver(from) || !isSemver(to)) return null;
  if (Bun.semver.order(to, from) <= 0) return null;
  const [a, b] = [SEMVER.exec(from), SEMVER.exec(to)];
  if (!a || !b) return null;
  if (a[1] !== b[1]) return "major";
  if (a[2] !== b[2]) return "minor";
  if (a[3] !== b[3]) return "patch";
  return "prerelease";
}

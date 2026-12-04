import { letterRanges } from "./letter-index-data.ts";

const firstAlphanumeric = /[\p{L}\p{N}]/u;

export function libraryLetter(name: string): string {
  const scalar = firstAlphanumeric.exec(name)?.[0];
  if (!scalar) return "#";
  if (/^[a-z]$/i.test(scalar)) return scalar.toUpperCase();

  const code = scalar.codePointAt(0) ?? 0;
  let start = 0;
  let end = letterRanges.length;
  while (start < end) {
    const middle = Math.floor((start + end) / 2);
    const [first, letters] = letterRanges[middle];
    if (code < first) end = middle;
    else if (code >= first + letters.length) start = middle + 1;
    else return letters[code - first];
  }
  return "#";
}

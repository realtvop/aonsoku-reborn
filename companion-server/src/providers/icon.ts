import { readFile, stat } from "node:fs/promises";
import { resolveWithin } from "../util/paths";

export const MAX_ICON_BYTES = 256 * 1024;
const MIN_SIDE = 128;
const MAX_SIDE = 512;
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/** Why `bytes` cannot be a plugin's icon, or null when it can. */
export function iconProblem(bytes: Uint8Array): string | null {
  if (bytes.length > MAX_ICON_BYTES) return "is larger than 256 KiB";
  if (
    bytes.length < 24 ||
    !PNG_SIGNATURE.every((byte, index) => bytes[index] === byte)
  )
    return "is not a PNG";
  // The header chunk comes first and starts with the width and height.
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const width = view.getUint32(16);
  const height = view.getUint32(20);
  if (width !== height) return "is not square";
  if (width < MIN_SIDE || width > MAX_SIDE)
    return `must be ${MIN_SIDE} to ${MAX_SIDE} pixels wide`;
  return null;
}

/**
 * The icon a plugin's manifest names, a path inside the plugin's folder.
 * Throws when it is missing, leads outside the folder or cannot be used.
 */
export async function readIcon(
  dir: string,
  relative: string,
): Promise<Uint8Array> {
  const file = await resolveWithin(dir, relative);
  if ((await stat(file)).size > MAX_ICON_BYTES)
    throw new Error("is larger than 256 KiB");
  const bytes = new Uint8Array(await readFile(file));
  const problem = iconProblem(bytes);
  if (problem) throw new Error(problem);
  return bytes;
}

const formats = new Map([
  ["audio/mpeg", "mp3"],
  ["audio/flac", "flac"],
  ["audio/aac", "aac"],
  ["audio/mp4", "m4a"],
  ["audio/ogg", "ogg"],
  ["audio/opus", "opus"],
  ["audio/wav", "wav"],
  ["audio/webm", "webm"],
]);

const desktopAliases = new Map([
  ["audio/mp3", "mp3"],
  ["audio/x-flac", "flac"],
  ["audio/m4a", "m4a"],
  ["audio/x-m4a", "m4a"],
  ["application/ogg", "ogg"],
  ["audio/x-wav", "wav"],
]);

function mediaType(value: string | null): string | undefined {
  return value?.split(";", 1)[0].trim().toLowerCase();
}

export function normalizeAudioMimeType(value: string | null): string | null {
  const type = mediaType(value);
  return type && /^(?:audio\/[a-z0-9.+-]+|application\/ogg)$/.test(type)
    ? type
    : null;
}

export function audioFileExtension(
  contentType: string,
  layout: "core" | "desktop" = "core",
): string {
  const type = mediaType(contentType) ?? "";
  if (layout === "desktop") {
    // Existing Desktop cache names use .audio for WebM.
    if (type === "audio/webm") return "audio";
    return desktopAliases.get(type) ?? formats.get(type) ?? "audio";
  }
  return formats.get(type) ?? "audio";
}

export const AUDIO_VALIDATION_PREFIX_BYTES = 64 * 1024;
const mp4MimeTypes = new Set([
  "audio/mp4",
  "audio/m4a",
  "audio/x-m4a",
  "video/mp4",
  "application/mp4",
]);

function matches(bytes: Uint8Array, signature: string, offset = 0): boolean {
  return (
    offset + signature.length <= bytes.length &&
    Array.from(signature).every(
      (character, index) => bytes[offset + index] === character.charCodeAt(0),
    )
  );
}

function hasMp4AudioTrack(prefix: Uint8Array): boolean {
  const view = new DataView(
    prefix.buffer,
    prefix.byteOffset,
    prefix.byteLength,
  );

  function* boxes(start: number, end: number) {
    while (start + 8 <= end) {
      const size32 = view.getUint32(start);
      const header = size32 === 1 ? 16 : 8;
      if (start + header > end) return;
      const size =
        size32 === 1
          ? view.getUint32(start + 8) * 0x100000000 + view.getUint32(start + 12)
          : size32;
      if (size < header || size > end - start) return;
      yield { type: start + 4, payload: start + header, end: start + size };
      start += size;
    }
  }

  const topLevel = boxes(0, prefix.length);
  const ftyp = topLevel.next().value;
  if (
    !ftyp ||
    !matches(prefix, "ftyp", ftyp.type) ||
    ftyp.end - ftyp.payload < 8 ||
    (ftyp.end - ftyp.payload) % 4 !== 0
  )
    return false;

  for (const movie of topLevel) {
    if (!matches(prefix, "moov", movie.type)) continue;
    for (const track of boxes(movie.payload, movie.end)) {
      if (!matches(prefix, "trak", track.type)) continue;
      for (const media of boxes(track.payload, track.end)) {
        if (!matches(prefix, "mdia", media.type)) continue;
        for (const handler of boxes(media.payload, media.end)) {
          if (
            matches(prefix, "hdlr", handler.type) &&
            handler.end - handler.payload >= 24 &&
            view.getUint32(handler.payload) === 0 &&
            matches(prefix, "soun", handler.payload + 8)
          )
            return true;
        }
      }
    }
  }
  return false;
}

function sniffAudio(prefix: Uint8Array): string | null {
  if (matches(prefix, "fLaC")) return "audio/flac";
  if (matches(prefix, "OggS")) return "application/ogg";
  if (matches(prefix, "ID3")) return "audio/mpeg";
  if (matches(prefix, "RIFF") && matches(prefix, "WAVE", 8)) return "audio/wav";
  if (
    prefix[0] === 0x1a &&
    prefix[1] === 0x45 &&
    prefix[2] === 0xdf &&
    prefix[3] === 0xa3
  )
    return "audio/webm";
  if (
    prefix[0] === 0xff &&
    (prefix[1] & 0xe0) === 0xe0 &&
    (prefix[1] & 0x18) !== 0x08 &&
    prefix[1] !== 0xfe
  )
    return (prefix[1] & 0x06) === 0 ? "audio/aac" : "audio/mpeg";
  return null;
}

export function validateAudioResponse(
  contentType: string | null,
  prefix: Uint8Array,
): string | null {
  prefix = prefix.subarray(0, AUDIO_VALIDATION_PREFIX_BYTES);
  if (prefix.length === 0) return null;
  const declared = normalizeAudioMimeType(contentType);
  const type = mediaType(contentType);
  const declaredMp4 = type !== undefined && mp4MimeTypes.has(type);
  if (
    !declared &&
    !declaredMp4 &&
    type !== undefined &&
    type !== "application/octet-stream"
  )
    return null;

  const isMp4 = matches(prefix, "ftyp", 4);
  if (declaredMp4 || isMp4)
    return isMp4 && hasMp4AudioTrack(prefix) ? "audio/mp4" : null;

  const detected = sniffAudio(prefix);
  if (detected) return declared ?? detected;
  if (!declared) return null;

  if (
    (prefix[0] === 0xff && prefix[1] === 0xfe) ||
    (prefix[0] === 0xfe && prefix[1] === 0xff) ||
    /^[<{[]/.test(new TextDecoder().decode(prefix).trimStart())
  )
    return null;

  // Keep valid binary formats that have no recognizable prefix, but reject
  // plaintext and structured errors mislabeled with an audio type.
  try {
    const text = new TextDecoder("utf-8", { fatal: true }).decode(prefix, {
      stream: true,
    });
    if (!/\p{Cc}/u.test(text.replace(/\s+/g, ""))) return null;
  } catch {
    // A non-UTF-8 prefix is expected for some valid binary formats.
  }
  return declared;
}

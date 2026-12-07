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

export const AUDIO_VALIDATION_PREFIX_BYTES = 512;

function sniffAudio(prefix: Uint8Array): string | null {
  const matches = (signature: string, offset = 0) =>
    prefix.length >= offset + signature.length &&
    Array.from(signature).every(
      (character, index) => prefix[offset + index] === character.charCodeAt(0),
    );

  if (matches("fLaC")) return "audio/flac";
  if (matches("OggS")) return "application/ogg";
  if (matches("ID3")) return "audio/mpeg";
  if (matches("RIFF") && matches("WAVE", 8)) return "audio/wav";
  if (matches("ftyp", 4)) return "audio/mp4";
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
  if (prefix.length === 0) return null;
  const declared = normalizeAudioMimeType(contentType);
  const type = mediaType(contentType);
  if (!declared && type !== undefined && type !== "application/octet-stream")
    return null;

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

import { Buffer } from "node:buffer";
import { describe, expect, it } from "vitest";
import {
  AUDIO_VALIDATION_PREFIX_BYTES,
  validateAudioResponse,
} from "./media.ts";

function box(type: string, ...children: Uint8Array[]): Buffer {
  const header = Buffer.alloc(8);
  header.writeUInt32BE(
    8 + children.reduce((size, child) => size + child.length, 0),
  );
  header.write(type, 4);
  return Buffer.concat([header, ...children]);
}

function track(type: string): Buffer {
  const handler = Buffer.alloc(24);
  handler.write(type, 8);
  return box("trak", box("mdia", box("hdlr", handler)));
}

const ftyp = box("ftyp", Buffer.from("isom\0\0\0\0"));
const audio = box("moov", track("soun"));
const video = box("moov", track("vide"));

describe("MP4 download audio validation", () => {
  it.each([
    "video/mp4; charset=binary",
    "application/mp4",
    "audio/mp4",
    "application/octet-stream",
    null,
  ])("detects an MP4 audio track with MIME %s", (mime) => {
    const prefix = Buffer.concat([ftyp, box("free", Buffer.alloc(512)), audio]);
    expect(validateAudioResponse(mime, prefix)).toBe("audio/mp4");
  });

  it("finds an audio track after a video track", () => {
    const prefix = Buffer.concat([
      ftyp,
      box("moov", track("vide"), track("soun")),
    ]);
    expect(validateAudioResponse("video/mp4", prefix)).toBe("audio/mp4");
  });

  it.each(["video/mp4", "audio/mp4", "application/octet-stream", null])(
    "rejects a video-only MP4 with MIME %s",
    (mime) => {
      expect(
        validateAudioResponse(mime, Buffer.concat([ftyp, video])),
      ).toBeNull();
    },
  );

  it.each([
    ftyp,
    Buffer.concat([ftyp, box("mdat", audio)]),
    Buffer.concat([ftyp, box("moov", box("free", track("soun")))]),
    Buffer.concat([ftyp, audio.subarray(0, -1)]),
    Buffer.concat([
      ftyp,
      box("free", Buffer.alloc(AUDIO_VALIDATION_PREFIX_BYTES)),
      audio,
    ]),
    Buffer.from("fLaC"),
    Buffer.from('<subsonic-response status="failed"/>'),
  ])("requires a complete audio handler in the MP4 metadata", (prefix) => {
    expect(validateAudioResponse("video/mp4", prefix)).toBeNull();
  });
});

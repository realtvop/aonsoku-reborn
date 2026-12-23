import { describe, expect, it } from "vitest";
import { buildPlaybackSnapshotFromNativeFullState } from "../coordination/shared.ts";
import {
  companionPreviewCoverArtId,
  companionPreviewPath,
  companionPreviewProvider,
  companionPreviewSongId,
  isCompanionPreviewId,
} from "./preview-song.ts";

const path = "/v1/discovery/preview?provider=yt-dlp&externalId=a%26b";

function state(context: string[], user: string[] = []) {
  return {
    contextQueue: {
      songs: context.map((id) => ({ id, duration: 100 })),
      currentIndex: 0,
      sourceId: null,
      sourceName: null,
    },
    userQueue: user.map((id) => ({ id, duration: 100 })),
    playedUserQueueHistory: [],
    currentSongId: null,
    duration: 100,
    currentTime: 3,
    isPlaying: true,
    isInUserQueue: false,
    isShuffleActive: false,
    loopState: "off" as const,
  };
}

describe("Companion preview songs", () => {
  it("round-trips the media and artwork paths through their IDs", () => {
    const id = companionPreviewSongId(path);
    expect(isCompanionPreviewId(id)).toBe(true);
    expect(companionPreviewPath(id)).toBe(path);
    expect(companionPreviewCoverArtId(null)).toBeNull();
    const cover = companionPreviewCoverArtId("https://i.example/a.jpg");
    expect(companionPreviewPath(cover)).toBe("https://i.example/a.jpg");
    expect(isCompanionPreviewId("al-123")).toBe(false);
    expect(isCompanionPreviewId("companion-preview:")).toBe(false);
    expect(companionPreviewPath("al-123")).toBeNull();
  });

  it("names the source of a preview", () => {
    const provider = (path: string) =>
      companionPreviewProvider(companionPreviewSongId(path));
    expect(provider(path)).toBe("yt-dlp");
    expect(
      provider("/v1/runs/run_1/artifacts/art_1/stream?provider=example"),
    ).toBe("example");
    expect(provider("/v1/library/stream?path=a.flac")).toBeNull();
    expect(provider("/v1/discovery/preview?provider=..%2Fx")).toBeNull();
    expect(companionPreviewProvider("song-1")).toBeNull();
  });

  it("publishes no snapshot while the queue holds a preview", () => {
    const preview = companionPreviewSongId(path);
    const options = { volume: 50, sampledAt: 1 };
    expect(
      buildPlaybackSnapshotFromNativeFullState("s", state([preview]), options),
    ).toBeNull();
    expect(
      buildPlaybackSnapshotFromNativeFullState(
        "s",
        state(["song-1", preview]),
        options,
      ),
    ).toBeNull();
    expect(
      buildPlaybackSnapshotFromNativeFullState(
        "s",
        state(["song-1"], [preview]),
        options,
      ),
    ).toBeNull();
    expect(
      buildPlaybackSnapshotFromNativeFullState(
        "s",
        state(["song-1", "song-2"]),
        options,
      )?.contextQueue,
    ).toEqual(["song-1", "song-2"]);
  });
});

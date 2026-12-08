import { describe, expect, it } from "vitest";
import { albumInfo, artistInfo, scanStatus, user } from "./response.ts";

describe("Subsonic info parsers", () => {
  it("reads artist info with a single similar artist object", () => {
    const info = artistInfo({
      biography: "bio",
      similarArtist: { id: 7, name: "Other", albumCount: "3" },
    });
    expect(info.biography).toBe("bio");
    expect(info.largeImageUrl).toBeNull();
    expect(info.similarArtists).toMatchObject([
      { id: "7", name: "Other", albumCount: 3 },
    ]);
  });

  it("defaults missing album info, scan status and roles", () => {
    expect(albumInfo({}).notes).toBeNull();
    expect(scanStatus({ scanning: "true", count: 12 })).toEqual({
      scanning: true,
      count: 12,
      folderCount: null,
      lastScan: null,
    });
    expect(user({})).toBeNull();
    expect(user({ username: "a", adminRole: true })).toMatchObject({
      username: "a",
      adminRole: true,
      streamRole: false,
    });
  });
});

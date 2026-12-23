import { describe, expect, it } from "vitest";
import {
  type CompanionAcquisition,
  companionAddState,
  companionPreviewItem,
  dueCompanionHearts,
  isSameTitle,
} from "./acquisition.ts";

const acquisition = (
  externalId: string,
  state: CompanionAcquisition["state"],
): CompanionAcquisition => ({
  id: externalId,
  provider: "example",
  externalId,
  type: "track",
  title: "Song",
  artist: null,
  album: null,
  state,
  progress: null,
  runId: null,
  librarySongIds: state === "ready" ? [`library-${externalId}`] : [],
  error: null,
  createdAt: "",
  updatedAt: "",
});

describe("companion acquisitions", () => {
  it("picks the hearts that are due for this account and server", () => {
    const scope = { account: "me", server: "https://a" };
    const heart = (externalId: string, more = {}) => ({
      ...scope,
      provider: "example",
      externalId,
      started: true,
      at: 0,
      ...more,
    });
    const hearts = [
      heart("ready"),
      heart("ready", { account: "you" }),
      heart("ready", { server: "https://b" }),
      heart("failed"),
      heart("cancelled"),
      heart("unknown"),
    ];
    const due = dueCompanionHearts(
      hearts,
      [
        acquisition("ready", "ready"),
        acquisition("failed", "failed"),
        acquisition("cancelled", "cancelled"),
      ],
      scope,
    );
    expect(due.ready).toEqual([
      { heart: hearts[0], songId: "library-ready", title: "Song" },
    ]);
    expect(due.dropped).toEqual([hearts[4]]);
  });

  it("compares the titles of the source and the library", () => {
    expect(isSameTitle("Blue (Official Video)", "Blue")).toBe(true);
    expect(isSameTitle("夜曲", "夜曲 - Live")).toBe(true);
    expect(isSameTitle("Blue", "Red")).toBe(false);
    expect(isSameTitle("???", "Red")).toBe(false);
    expect(isSameTitle("???", "???")).toBe(true);
  });

  it("reads the item of a Discovery preview only", () => {
    expect(
      companionPreviewItem(
        "/v1/discovery/preview?provider=example&externalId=a%26b+c",
      ),
    ).toEqual({ provider: "example", externalId: "a&b c" });
    expect(companionPreviewItem("/v1/library/stream?path=a")).toBeNull();
    expect(
      companionPreviewItem("/v1/runs/r/artifacts/a/stream?provider=example"),
    ).toBeNull();
    expect(companionPreviewItem(null)).toBeNull();
  });

  it("shows what the button can do", () => {
    const absent = { inLibrary: false, librarySongId: null };
    expect(companionAddState(absent, null).kind).toBe("add");
    expect(companionAddState(absent, acquisition("a", "queued")).kind).toBe(
      "working",
    );
    expect(companionAddState(absent, acquisition("a", "failed")).kind).toBe(
      "failed",
    );
    expect(companionAddState(absent, acquisition("a", "cancelled")).kind).toBe(
      "add",
    );
    expect(
      companionAddState({ inLibrary: true }, acquisition("a", "failed")).kind,
    ).toBe("ready");
  });
});

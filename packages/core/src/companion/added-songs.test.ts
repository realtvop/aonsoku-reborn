import { Effect, Fiber } from "effect";
import { TestClock } from "effect/testing";
import { describe, expect, it } from "vitest";
import type {
  CompanionAcquisition,
  CompanionOfferedSong,
} from "./acquisition.ts";
import { type AddedSongsPorts, findAddedSongs } from "./added-songs.ts";

const pending = (id: string, ...pendingTitles: string[]) =>
  ({
    id,
    provider: "example",
    externalId: id,
    type: "track",
    title: id,
    artist: null,
    album: null,
    state: "ready",
    progress: null,
    runId: null,
    librarySongIds: [],
    pendingTitles,
    error: null,
    createdAt: "",
    updatedAt: "",
  }) satisfies CompanionAcquisition;

/** A server that takes any song with a wanted title. */
function world({ mayScan = true, inLibrary = false } = {}) {
  let items: CompanionAcquisition[] = [pending("a", "One")];
  const seen = { scans: 0, found: inLibrary };
  const ports: AddedSongsPorts<never> = {
    list: Effect.sync(() => ({ acquisitions: items })),
    offer: (id, songs) =>
      Effect.sync(() => {
        items = items.map((item) =>
          item.id === id
            ? {
                ...item,
                librarySongIds: songs.map((song) => song.id),
                pendingTitles: [],
              }
            : item,
        );
        return items.find((item) => item.id === id) as CompanionAcquisition;
      }),
    search: (title) =>
      seen.found
        ? Effect.succeed([{ id: `nd-${title}`, title } as CompanionOfferedSong])
        : Effect.fail("offline"),
    startScan: Effect.suspend(() => {
      seen.scans++;
      if (!mayScan) return Effect.fail("not an admin");
      seen.found = true;
      return Effect.void;
    }),
    isScanning: Effect.succeed(false),
  };
  return { ports, seen };
}

const run = (ports: AddedSongsPorts<never>, scanned = new Set<string>()) =>
  Effect.runPromise(
    Effect.gen(function* () {
      const fiber = yield* Effect.forkChild(findAddedSongs(ports, scanned));
      yield* TestClock.adjust("10 seconds");
      return yield* Fiber.join(fiber);
    }).pipe(Effect.provide(TestClock.layer())),
  );

describe("findAddedSongs", () => {
  it("offers what the library already shows, without a scan", async () => {
    const { ports, seen } = world({ inLibrary: true });
    const { acquisitions } = await run(ports);
    expect(acquisitions[0].librarySongIds).toEqual(["nd-One"]);
    expect(seen.scans).toBe(0);
  });

  it("asks for a scan when a song is missing, and looks again", async () => {
    const { ports, seen } = world();
    const { acquisitions } = await run(ports);
    expect(acquisitions[0].librarySongIds).toEqual(["nd-One"]);
    expect(seen.scans).toBe(1);
  });

  it("goes on without the right to scan", async () => {
    const { ports } = world({ mayScan: false });
    const { acquisitions } = await run(ports);
    expect(acquisitions[0].pendingTitles).toEqual(["One"]);
  });

  it("does not scan twice for the same item", async () => {
    const { ports, seen } = world();
    const { acquisitions } = await run(ports, new Set(["a"]));
    expect(acquisitions[0].pendingTitles).toEqual(["One"]);
    expect(seen.scans).toBe(0);
  });
});

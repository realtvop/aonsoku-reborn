import { Duration, Effect } from "effect";
import type {
  CompanionAcquisition,
  CompanionAcquisitionList,
  CompanionOfferedSong,
} from "./acquisition.ts";

/**
 * Finds the library songs that added files became, for a Companion Server
 * without a Navidrome account of its own. The device's sign-in searches the
 * library by the titles the server lists, asks once for a scan when they are
 * not there yet, and offers what it finds; the server decides which song is
 * which and keeps the answer for every device.
 */

/** What it needs of the device's library and of the Companion Server. */
export interface AddedSongsPorts<E> {
  readonly list: Effect.Effect<CompanionAcquisitionList, E>;
  readonly offer: (
    id: string,
    songs: readonly CompanionOfferedSong[],
  ) => Effect.Effect<CompanionAcquisition, E>;
  /** Library songs by title. A failure counts as none found. */
  readonly search: (
    title: string,
  ) => Effect.Effect<readonly CompanionOfferedSong[], unknown>;
  /** Fails where the account may not scan. */
  readonly startScan: Effect.Effect<unknown, unknown>;
  readonly isScanning: Effect.Effect<boolean, unknown>;
}

const SEARCHES = 4;
/** Songs the server takes in one offer. */
const MAX_OFFER = 1000;
const SCAN_POLL = Duration.seconds(2);
/** About three minutes; what a longer scan finds is for the next time. */
const SCAN_POLLS = 90;

/** Library songs are still to be found for it. */
export const isPendingAcquisition = (item: CompanionAcquisition): boolean =>
  item.state === "ready" && (item.pendingTitles?.length ?? 0) > 0;

/**
 * Looks for the songs of every acquisition that waits for them and answers
 * with the list as it is then. `scanned` holds the acquisitions a scan was
 * already asked for, so a file Navidrome never shows is not scanned for
 * again and again.
 */
export function findAddedSongs<E>(
  ports: AddedSongsPorts<E>,
  scanned: Set<string>,
): Effect.Effect<CompanionAcquisitionList, E> {
  const find = (item: CompanionAcquisition) =>
    Effect.gen(function* () {
      if (!isPendingAcquisition(item)) return item;
      const found = yield* Effect.forEach(
        item.pendingTitles ?? [],
        (title) => ports.search(title).pipe(Effect.orElseSucceed(() => [])),
        { concurrency: SEARCHES },
      );
      const songs = [
        ...new Map(found.flat().map((song) => [song.id, song])).values(),
      ];
      let latest = item;
      for (let at = 0; at < songs.length; at += MAX_OFFER) {
        latest = yield* ports.offer(item.id, songs.slice(at, at + MAX_OFFER));
      }
      return latest;
    });

  const scan = Effect.gen(function* () {
    yield* ports.startScan;
    for (let poll = 0; poll < SCAN_POLLS; poll++) {
      yield* Effect.sleep(SCAN_POLL);
      if (!(yield* ports.isScanning)) return;
    }
  });

  return Effect.gen(function* () {
    const { acquisitions } = yield* ports.list;
    const first = yield* Effect.forEach(acquisitions, find);
    const missing = first.filter(
      (item) => isPendingAcquisition(item) && !scanned.has(item.id),
    );
    if (missing.length === 0) return { acquisitions: first };
    const didScan = yield* scan.pipe(
      Effect.as(true),
      Effect.orElseSucceed(() => false),
    );
    // Without the right to scan, Navidrome's own schedule finds the files.
    if (!didScan) return { acquisitions: first };
    for (const { id } of missing) scanned.add(id);
    // Others may have been added or stopped during the scan.
    const { acquisitions: now } = yield* ports.list;
    return { acquisitions: yield* Effect.forEach(now, find) };
  });
}

type Promised<T> = T extends Effect.Effect<infer A, infer _E>
  ? () => Promise<A>
  : T extends (...args: infer P) => Effect.Effect<infer A, infer _E>
    ? (...args: P) => Promise<A>
    : never;

/** `findAddedSongs` for the web client, whose requests are promises. */
export function findAddedSongsAsync(
  ports: {
    readonly [K in keyof AddedSongsPorts<unknown>]: Promised<
      AddedSongsPorts<unknown>[K]
    >;
  },
  scanned: Set<string>,
  signal?: AbortSignal,
): Promise<CompanionAcquisitionList> {
  const attempt = <A>(run: () => Promise<A>) =>
    Effect.tryPromise({ try: run, catch: (error) => error });
  return Effect.runPromise(
    findAddedSongs(
      {
        list: attempt(ports.list),
        offer: (id, songs) => attempt(() => ports.offer(id, songs)),
        search: (title) => attempt(() => ports.search(title)),
        startScan: attempt(ports.startScan),
        isScanning: attempt(ports.isScanning),
      },
      scanned,
    ),
    { signal },
  );
}

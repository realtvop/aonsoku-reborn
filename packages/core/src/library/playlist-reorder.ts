import { Effect } from "effect";
import type { SubsonicPlaylistDetail } from "../subsonic/models.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { LibraryError, type PlaylistReorder } from "./models.ts";

export function isPermutation(
  current: readonly string[],
  next: readonly string[],
): boolean {
  if (current.length !== next.length) return false;
  const counts = new Map<string, number>();
  for (const id of current) counts.set(id, (counts.get(id) ?? 0) + 1);
  for (const id of next) {
    const count = counts.get(id);
    if (!count) return false;
    counts.set(id, count - 1);
  }
  return true;
}

function sameOrder(current: readonly string[], next: readonly string[]) {
  return (
    current.length === next.length &&
    current.every((id, index) => id === next[index])
  );
}

const songIdsOf = (detail: SubsonicPlaylistDetail) =>
  detail.songs.map((song) => song.id);

// Subsonic has no move endpoint: a new order replaces the playlist's songs,
// and only when it is a permutation of the server's current entries.
export function writePlaylistOrder<E>(
  client: SubsonicService["Service"],
  { id, songIds }: typeof PlaylistReorder.Type,
  save: (detail: SubsonicPlaylistDetail) => Effect.Effect<void, E>,
) {
  return Effect.gen(function* () {
    const current = yield* client.getPlaylist(id);
    const currentIds = songIdsOf(current);
    if (!isPermutation(currentIds, songIds)) {
      yield* Effect.ignore(save(current));
      return yield* Effect.fail(new LibraryError({ kind: "playlistChanged" }));
    }
    if (sameOrder(currentIds, songIds)) return;
    const result = yield* client.replacePlaylistSongs(id, songIds);
    const saved =
      result?.playlist.id === id && sameOrder(songIdsOf(result), songIds)
        ? result
        : yield* client.getPlaylist(id);
    yield* save(saved);
  });
}

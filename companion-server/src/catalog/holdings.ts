import { existsSync } from "node:fs";
import path from "node:path";
import type { Config } from "../config";
import type { ProviderRegistry } from "../providers/registry";
import type { SearchItem } from "../providers/types";
import type { RunStore } from "../workflow/store";
import type { ItemStore, ListedTrack } from "./items";
import type { FileQuery, LibraryIndex } from "./library-index";

export interface Holding {
  /** The library song it is, or null while that is unknown. */
  songId: string | null;
  inLibrary: boolean;
  /** Where in the music folder this server put it, if it did. */
  path: string | null;
}

/**
 * What of the sources' items the library has now. An import record alone is
 * no proof, as its file can be deleted afterwards.
 */
export class Holdings {
  constructor(
    private readonly config: Config,
    private readonly store: RunStore,
    private readonly providers: ProviderRegistry,
    private readonly library: LibraryIndex,
    private readonly items: ItemStore,
  ) {}

  /** A provider's songs, by their external IDs. */
  songs(provider: string, tracks: ListedTrack[]): Map<string, Holding> {
    // Downloads are recorded under the provider that made them.
    const source = this.providers.has(provider)
      ? (this.providers.get(provider).mediaFrom ?? provider)
      : provider;
    const imported = this.store.imported(
      source,
      tracks.map((track) => track.externalId),
    );
    return new Map(
      tracks.map((track) => {
        const record = imported.get(track.externalId);
        const hasPath = record ? this.#hasPath(record.path) : false;
        // Without an index a client named the song, and the file vouches
        // for it.
        const isThere = (id: string) =>
          this.library.configured ? this.library.has(id) : hasPath;
        const songId =
          record?.songId && isThere(record.songId)
            ? record.songId
            : this.library.match(track);
        return [
          track.externalId,
          {
            songId,
            inLibrary: songId !== null || hasPath,
            path: record?.path ?? null,
          },
        ];
      }),
    );
  }

  /**
   * Whether the library has every song of an album or playlist, by its track
   * list when its page was opened, or an album also by its name and size.
   */
  hasAll(provider: string, item: SearchItem): boolean {
    if (item.type !== "album" && item.type !== "playlist") return false;
    const listed = this.items.tracks(provider, item.externalId, item.type);
    if (listed) {
      const songs = this.songs(provider, listed.tracks);
      return [...songs.values()].every((song) => song.inLibrary);
    }
    return item.type === "album" && this.library.hasAlbum(item);
  }

  /** Whether the library still has a file that was imported. */
  hasFile(file: FileQuery & { path: string; songId: string | null }): boolean {
    return (
      (file.songId !== null && this.library.has(file.songId)) ||
      this.library.match(file) !== null ||
      this.#hasPath(file.path)
    );
  }

  /** A file Navidrome has not shown yet, or no index is there to ask. */
  #hasPath(relative: string): boolean {
    const { musicDir } = this.config;
    return Boolean(
      musicDir && relative && existsSync(path.join(musicDir, relative)),
    );
  }
}

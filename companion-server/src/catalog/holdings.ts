import { existsSync } from "node:fs";
import path from "node:path";
import type { Config } from "../config";
import type { ProviderRegistry } from "../providers/registry";
import type { SearchItem } from "../providers/types";
import type { RunStore } from "../workflow/store";
import type { FileQuery, LibraryIndex } from "./library-index";

export interface Holding {
  /** The library song it is, or null while that is unknown. */
  songId: string | null;
  inLibrary: boolean;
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
  ) {}

  /** A provider's songs, by their external IDs. */
  songs(provider: string, tracks: SearchItem[]): Map<string, Holding> {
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
        const songId =
          record?.songId && this.library.has(record.songId)
            ? record.songId
            : this.library.match(track);
        const inLibrary =
          songId !== null || (record ? this.#hasPath(record.path) : false);
        return [track.externalId, { songId, inLibrary }];
      }),
    );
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

import type { Database } from "bun:sqlite";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import { type NavidromeScanner, subsonicRequest } from "../navidrome";
import type { ProviderRegistry } from "../providers/registry";
import type { SearchItem, SearchType } from "../providers/types";
import { nowIso, sortableId } from "../util/ids";
import type { ArtifactManager } from "../workflow/artifacts";
import type { RunManager } from "../workflow/engine";
import type { ArtifactRow, RunStore } from "../workflow/store";
import type { ArtifactSource, TrackMetadata } from "../workflow/types";
import type { Holdings } from "./holdings";
import type { ItemStore } from "./items";
import {
  type FileQuery,
  type LibraryIndex,
  type OfferedSong,
  pickOffered,
} from "./library-index";
import type { SourceIndex } from "./sources";

const log = logger("acquisitions");

export type AcquisitionState =
  | "queued"
  | "downloading"
  | "importing"
  | "indexing"
  | "ready"
  | "needs_attention"
  | "failed"
  | "cancelled";

/** States that change on their own. */
const ACTIVE = ["queued", "downloading", "importing", "indexing"] as const;
/** A waiting run is watched too, as a person may import it. */
const WATCHED = [...ACTIVE, "needs_attention"] as const;

const sqlList = (states: readonly string[]) =>
  states.map((state) => `'${state}'`).join(", ");

export interface AcquisitionError {
  code: string;
  message: string;
}

export interface Acquisition {
  id: string;
  provider: string;
  externalId: string;
  type: SearchType;
  title: string;
  artist: string | null;
  album: string | null;
  state: AcquisitionState;
  /** The run's progress from 0 to 100, or null before it started. */
  progress: number | null;
  runId: string | null;
  librarySongIds: string[];
  /**
   * Titles of imported files whose library song is not known, as without a
   * Navidrome account the server cannot ask. A client looks for them with
   * its own sign-in and offers what it finds (`offer`).
   */
  pendingTitles: string[];
  error: AcquisitionError | null;
  createdAt: string;
  updatedAt: string;
}

export interface AcquisitionRequest {
  provider: string;
  externalId: string;
  type: SearchType;
  fallback?: {
    title: string;
    artist: string | null;
    album: string | null;
    durationSec: number | null;
  };
}

/** A file of the run, and the library song it became. */
interface AcquiredFile extends FileQuery {
  path: string;
  source: ArtifactSource;
  songId: string | null;
}

interface Row {
  id: string;
  provider: string;
  external_id: string;
  type: SearchType;
  item: string;
  state: AcquisitionState;
  run_id: string | null;
  files: string;
  error: string | null;
  resumed: number;
  indexing_since: number | null;
  created_at: string;
  updated_at: string;
}

export interface AcquisitionTimings {
  /** Between looks at the runs. */
  tickMs?: number;
  /** Between searches for a file in the library. */
  lookupMs?: number;
  /** How long a file may take to appear there. */
  indexTimeoutMs?: number;
}

const KEEP_MS = 30 * 24 * 3600_000;
/** Files looked up in one pass, so a long album stays polite. */
const LOOKUPS = 20;

/**
 * "Add to library": takes one item of a source through a workflow run, the
 * import and Navidrome's scan, until the library song is known. It holds no
 * work of its own in memory; every step is read back from the database, so
 * a restart continues it. Without a Navidrome account it is done with the
 * import, and the clients do the rest (`offer`).
 */
export class AcquisitionManager {
  #timer: ReturnType<typeof setInterval> | null = null;
  #disposed = false;
  readonly #busy = new Set<string>();
  readonly #lookedUp = new Map<string, number>();
  readonly #tickMs: number;
  readonly #lookupMs: number;
  readonly #indexTimeoutMs: number;

  constructor(
    private readonly config: Config,
    private readonly db: Database,
    private readonly store: RunStore,
    private readonly runs: RunManager,
    private readonly artifacts: ArtifactManager,
    private readonly providers: ProviderRegistry,
    private readonly scanner: NavidromeScanner,
    private readonly library: LibraryIndex,
    private readonly items: ItemStore,
    private readonly holdings: Holdings,
    private readonly sources: SourceIndex,
    timings: AcquisitionTimings = {},
  ) {
    this.#tickMs = timings.tickMs ?? 1000;
    this.#lookupMs = timings.lookupMs ?? 3000;
    this.#indexTimeoutMs = timings.indexTimeoutMs ?? 5 * 60_000;
  }

  /** Why nothing can be added to the library, or null when it can. */
  unavailableReason(): string | null {
    const { modules, musicDir, library } = this.config;
    if (!modules.discovery) return "The discovery module is disabled";
    if (!modules.workflow) return "The workflow module is disabled";
    if (!musicDir) return "MUSIC_DIR is not configured";
    if (library.readOnly) return "The library is read-only";
    return null;
  }

  /** Continues what the last run of the server left. */
  async resume() {
    this.db
      .query(
        // An album or playlist keeps its mark by the one that added it.
        `DELETE FROM acquisitions WHERE state NOT IN (${sqlList(WATCHED)})
           AND NOT (state = 'ready' AND type != 'track') AND updated_at < ?`,
      )
      .run(new Date(Date.now() - KEEP_MS).toISOString());
    for (const row of this.#watched()) {
      // The time the server was off does not count.
      if (row.state === "indexing") {
        this.#update(row, { indexing_since: Date.now() });
        continue;
      }
      if (!row.run_id) {
        // It stopped before its run was made.
        await this.#startRun(row);
        continue;
      }
      const run = this.store.runRow(row.run_id);
      const error = run?.error ? JSON.parse(run.error) : null;
      // A clean shutdown cancels its runs, a crash leaves them interrupted.
      const stopped =
        run?.status === "cancelled" ||
        (run?.status === "failed" && error?.code === "INTERRUPTED");
      if (!run || !stopped || row.resumed) continue;
      this.#update(row, { state: "queued", resumed: 1 });
      try {
        await this.runs.retry(run.id);
      } catch (cause) {
        this.#fail(this.#row(row.id), "INTERRUPTED", errorMessage(cause));
      }
    }
    this.#arm();
  }

  dispose() {
    this.#disposed = true;
    if (this.#timer) clearInterval(this.#timer);
    this.#timer = null;
  }

  /**
   * Newest first. One whose songs were deleted is left out, as clients take
   * a ready one for "in the library".
   */
  list(options: { active: boolean; limit: number }): Acquisition[] {
    const rows = this.db
      .query(
        `SELECT * FROM acquisitions ${
          options.active ? `WHERE state IN (${sqlList(ACTIVE)})` : ""
        } ORDER BY updated_at DESC, id DESC LIMIT ?`,
      )
      .all(options.limit) as Row[];
    return rows
      .filter((row) => row.state !== "ready" || !this.#isStale(row))
      .map((row) => this.#view(row));
  }

  get(id: string): Acquisition {
    return this.#view(this.#row(id));
  }

  /** Starts adding an item, or returns what is already known of it. */
  async request(request: AcquisitionRequest): Promise<Acquisition> {
    this.#assertAvailable();
    const { provider, externalId, type, fallback } = request;
    // Unknown providers answer 404.
    this.providers.get(provider);
    const existing = this.db
      .query(
        "SELECT * FROM acquisitions WHERE provider = ? AND external_id = ? AND type = ?",
      )
      .get(provider, externalId, type) as Row | null;
    if (existing && !this.#isStale(existing)) return this.#view(existing);

    const item =
      this.items.get(provider, externalId, type) ??
      (existing ? (JSON.parse(existing.item) as SearchItem) : null) ??
      (fallback ? itemOf(request, fallback) : null);
    if (!item) {
      throw new ApiError(
        404,
        "NOT_FOUND",
        "The server does not know this item",
      );
    }
    const now = nowIso();
    const id = existing?.id ?? sortableId("acq");
    // The insert claims the item before anything waits, so two requests at
    // once give one download.
    this.db
      .query(
        `INSERT OR REPLACE INTO acquisitions
           (id, provider, external_id, type, item, state, run_id, files, error,
            resumed, indexing_since, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, 'queued', NULL, '[]', NULL, 0, NULL, ?, ?)`,
      )
      .run(id, provider, externalId, type, JSON.stringify(item), now, now);
    const known =
      type === "track"
        ? this.holdings.songs(provider, [item]).get(item.externalId)
        : null;
    if (known?.songId) {
      // The library has it already: nothing to download.
      const file: AcquiredFile = {
        path: known.path ?? "",
        title: item.title,
        artist: item.artist,
        album: item.album,
        durationSec: item.durationSec,
        sizeBytes: 0,
        suffix: "",
        source: {},
        songId: known.songId,
      };
      this.#update(this.#row(id), {
        state: "ready",
        files: JSON.stringify([file]),
      });
      return this.get(id);
    }
    await this.#startRun(this.#row(id));
    return this.get(id);
  }

  /** Whether the item was added and all it gave is still in the library. */
  holds(provider: string, externalId: string, type: SearchType): boolean {
    const row = this.db
      .query(
        "SELECT * FROM acquisitions WHERE provider = ? AND external_id = ? AND type = ? AND state = 'ready'",
      )
      .get(provider, externalId, type) as Row | null;
    return row !== null && !this.#isStale(row);
  }

  /** Continues a failed one from the step that failed. */
  async retry(id: string): Promise<Acquisition> {
    this.#assertAvailable();
    const row = this.#row(id);
    if (row.state !== "failed" && row.state !== "cancelled") {
      return this.#view(row);
    }
    const files = this.#files(row);
    if (files.length > 0) {
      // Imported already: only the library has to show it.
      this.#update(row, {
        state: "indexing",
        error: null,
        indexing_since: Date.now(),
      });
      this.scanner.schedule();
      this.#arm();
      return this.get(id);
    }
    this.#update(row, { state: "queued", error: null, resumed: 0 });
    const run = row.run_id ? this.store.runRow(row.run_id) : null;
    if (run && (run.status === "failed" || run.status === "cancelled")) {
      try {
        await this.runs.retry(run.id);
        this.#arm();
        return this.get(id);
      } catch (error) {
        log.info(`${id}: starting anew: ${errorMessage(error)}`);
      }
    }
    await this.#startRun(this.#row(id));
    return this.get(id);
  }

  /**
   * Library songs a client found by `pendingTitles`; the ones that are the
   * imported files become its library songs.
   */
  offer(id: string, songs: OfferedSong[]): Acquisition {
    const row = this.#row(id);
    if (row.state !== "ready") return this.#view(row);
    const files = this.#files(row);
    for (const file of files) {
      file.songId ??= pickOffered(songs, file);
    }
    if (this.#update(row, { files: JSON.stringify(files) })) {
      this.#recordSongs(row, files);
    }
    return this.get(id);
  }

  /** Stops one; a file in the library stays there. */
  async cancel(id: string): Promise<Acquisition> {
    const row = this.#row(id);
    if (!(WATCHED as readonly string[]).includes(row.state)) {
      return this.#view(row);
    }
    this.#update(row, { state: "cancelled", error: null });
    const status = row.run_id ? this.store.runRow(row.run_id)?.status : null;
    if (
      row.run_id &&
      (status === "queued" ||
        status === "waiting_service" ||
        status === "running")
    ) {
      await this.runs.cancel(row.run_id);
    }
    return this.get(id);
  }

  #assertAvailable() {
    const reason = this.unavailableReason();
    if (reason) throw new ApiError(409, "MODULE_DISABLED", reason);
  }

  /**
   * A cancelled one starts again, as does one with a deleted song or a
   * playlist that got songs the library lacks since it was added.
   */
  #isStale(row: Row): boolean {
    if (row.state === "cancelled") return true;
    if (row.state !== "ready") return false;
    const files = this.#files(row);
    if (files.length === 0) return true;
    if (!files.every((file) => this.holdings.hasFile(file))) return true;
    if (row.type !== "playlist") return false;
    const listed = this.items.tracks(row.provider, row.external_id, row.type);
    // Songs that were listed then and gave no file do not count as new.
    if (!listed || listed.changedAt <= Date.parse(row.updated_at)) return false;
    return !this.holdings.hasAll(
      row.provider,
      JSON.parse(row.item) as SearchItem,
    );
  }

  async #startRun(row: Row) {
    const item = JSON.parse(row.item) as SearchItem;
    const request = this.runs.downloadRequest(
      row.provider,
      this.providers.get(row.provider).recommendedWorkflowId,
      item,
    );
    if (!request) {
      this.#fail(row, "NO_WORKFLOW", "No workflow can download this item");
      return;
    }
    try {
      const run = await this.runs.trigger(request.workflowId, request.inputs);
      if (!this.#update(row, { run_id: run.id })) {
        // Cancelled while the run was being made.
        await this.runs.cancel(run.id).catch(() => {});
      }
      this.#arm();
    } catch (error) {
      this.#fail(
        row,
        error instanceof ApiError ? error.code : "RUN_FAILED",
        errorMessage(error),
      );
    }
  }

  #arm() {
    if (this.#timer || this.#disposed) return;
    this.#timer = setInterval(() => this.#tick(), this.#tickMs);
  }

  #tick() {
    const rows = this.#watched();
    if (rows.length === 0 && this.#timer) {
      clearInterval(this.#timer);
      this.#timer = null;
      this.#lookedUp.clear();
    }
    for (const row of rows) {
      if (this.#busy.has(row.id)) continue;
      this.#busy.add(row.id);
      this.#advance(row)
        .catch((error) => {
          if (!this.#disposed) {
            this.#fail(
              this.#row(row.id),
              error instanceof ApiError ? error.code : "INTERNAL",
              errorMessage(error),
            );
          }
        })
        .finally(() => this.#busy.delete(row.id));
    }
  }

  async #advance(row: Row) {
    if (row.state === "indexing") return this.#findSongs(row);
    // Its run is still being made.
    if (!row.run_id) return;
    const run = this.store.runRow(row.run_id);
    switch (run?.status) {
      case "queued":
      case "waiting_service":
        this.#update(row, { state: "queued" });
        return;
      case "running":
        this.#update(row, { state: "downloading" });
        return;
      case "importing":
        this.#update(row, { state: "importing" });
        return;
      case "awaiting_review":
        return this.#import(row);
      case "completed":
        return this.#index(row);
      case "failed": {
        const error = run.error ? JSON.parse(run.error) : {};
        this.#fail(
          row,
          error.code ?? "RUN_FAILED",
          error.message ?? "The download failed",
        );
        return;
      }
      case "expired":
        this.#fail(row, "EXPIRED", "The download was not imported in time");
        return;
      default:
        // Cancelled or removed on the run's own page.
        this.#update(row, { state: "cancelled" });
    }
  }

  /** Imports a finished run by itself when nothing needs a person's eye. */
  async #import(row: Row) {
    if (row.state === "needs_attention" || !row.run_id) return;
    const files = this.store.artifactRows(row.run_id);
    const named = files.every((file) => {
      const { title, artist } = JSON.parse(file.metadata) as TrackMetadata;
      return Boolean(title?.trim() && artist?.trim());
    });
    if (!named || (row.type === "track" && files.length !== 1)) {
      this.#update(row, { state: "needs_attention" });
      return;
    }
    if (!this.#update(row, { state: "importing" })) return;
    await this.#joinAlbum(row, files);
    await this.runs.commit(row.run_id, null, "skip");
    // A file the library already had stays staged; its twin is looked up.
    await this.#index(this.#row(row.id));
  }

  /**
   * A song of an album the library has takes that album's names, which can
   * be in another language than the source's, so Navidrome shows it there.
   */
  async #joinAlbum(row: Row, files: ArtifactRow[]) {
    const { navidrome } = this.config;
    if (!navidrome || row.type !== "track") return;
    const item = JSON.parse(row.item) as SearchItem;
    const id = this.sources.libraryId(
      row.provider,
      "album",
      item.canonicalAlbumId ?? item.albumId,
    );
    if (!id) return;
    try {
      const { album } = (await subsonicRequest(navidrome, "getAlbum", {
        id,
      })) as { album?: Record<string, unknown> };
      const name = (key: string) => {
        const value = album?.[key];
        return typeof value === "string" && value.trim() ? value : null;
      };
      const title = name("name");
      const artist = name("displayArtist") ?? name("artist");
      if (!title || !artist) return;
      for (const file of files) {
        await this.artifacts.updateMetadata(file, {
          album: title,
          albumArtist: artist,
        });
      }
    } catch (error) {
      // It is imported under the source's names then.
      log.warn(`${row.id}: ${errorMessage(error)}`);
    }
  }

  async #index(row: Row) {
    if (!row.run_id) return;
    const files: AcquiredFile[] = [];
    for (const file of this.store.artifactRows(row.run_id)) {
      const metadata = JSON.parse(file.metadata) as TrackMetadata;
      const relative =
        file.committed_path ??
        (await this.artifacts.plannedPath(file))?.relative;
      if (!relative) continue;
      files.push({
        path: relative,
        title: metadata.title ?? "",
        artist: metadata.artist ?? null,
        album: metadata.album ?? null,
        durationSec: file.duration_sec,
        sizeBytes: file.size_bytes,
        suffix: path.extname(relative).slice(1),
        source: JSON.parse(file.source) as ArtifactSource,
        songId: null,
      });
    }
    if (files.length === 0) {
      this.#fail(row, "NO_FILES", "The download gave no files");
      return;
    }
    if (
      this.#update(row, {
        state: "indexing",
        files: JSON.stringify(files),
        indexing_since: Date.now(),
      })
    ) {
      this.scanner.schedule();
    }
  }

  async #findSongs(row: Row) {
    if (!this.library.configured) {
      // Nobody to ask here: a client finds the songs.
      if (this.#update(row, { state: "ready" })) {
        log.info(`${row.id} is imported (${this.#files(row).length} files)`);
      }
      return;
    }
    const now = Date.now();
    if (now - (this.#lookedUp.get(row.id) ?? 0) < this.#lookupMs) return;
    this.#lookedUp.set(row.id, now);
    const files = this.#files(row);
    try {
      const missing = files.filter((file) => !file.songId).slice(0, LOOKUPS);
      for (const file of missing) {
        file.songId = await this.library.findFile(file);
        if (this.#disposed) return;
      }
    } catch (error) {
      // Navidrome may be restarting; the timeout ends the wait.
      log.debug(`${row.id}: ${errorMessage(error)}`);
      if (this.#disposed) return;
    }
    const ready = files.every((file) => file.songId);
    const patch = { files: JSON.stringify(files) };
    if (!ready) {
      if (now - (row.indexing_since ?? now) < this.#indexTimeoutMs) {
        // Unchanged rows keep their time, so lists stay in order.
        if (patch.files !== row.files) this.#update(row, patch);
      } else if (this.#update(row, patch)) {
        this.#fail(
          row,
          "INDEX_TIMEOUT",
          "Imported, but Navidrome does not show it yet",
        );
      }
      return;
    }
    if (!this.#update(row, { ...patch, state: "ready" })) return;
    this.#lookedUp.delete(row.id);
    this.#recordSongs(row, files);
    log.info(`${row.id} is in the library (${files.length} files)`);
  }

  /** Remembers which library song each source's song became. */
  #recordSongs(row: Row, files: AcquiredFile[]) {
    for (const { source, path: file, songId } of files) {
      if (songId && source.provider && source.externalId) {
        this.store.recordLibrarySong(
          source.provider,
          source.externalId,
          file,
          songId,
        );
      }
    }
    const [first] = files;
    if (row.type === "track" && first?.songId) {
      this.store.recordLibrarySong(
        row.provider,
        row.external_id,
        first.path,
        first.songId,
      );
    }
  }

  #fail(row: Row, code: string, message: string) {
    if (
      this.#update(row, {
        state: "failed",
        error: JSON.stringify({ code, message }),
      })
    ) {
      log.warn(`${row.id} failed: ${message}`);
    }
  }

  /**
   * Changes a row that is still in the state it was read in, so a step that
   * was waiting never overwrites a cancel. Returns whether it did.
   */
  #update(
    row: Row,
    patch: Partial<
      Pick<
        Row,
        "state" | "run_id" | "files" | "error" | "resumed" | "indexing_since"
      >
    >,
  ): boolean {
    const keys = Object.keys(patch) as (keyof typeof patch)[];
    if (keys.every((key) => patch[key] === row[key])) return true;
    const result = this.db
      .query(
        `UPDATE acquisitions SET ${keys.map((key) => `${key} = ?`).join(", ")}, updated_at = ?
         WHERE id = ? AND state = ?`,
      )
      .run(
        ...keys.map((key) => patch[key] ?? null),
        nowIso(),
        row.id,
        row.state,
      );
    return result.changes > 0;
  }

  #watched(): Row[] {
    return this.db
      .query(
        `SELECT * FROM acquisitions WHERE state IN (${sqlList(WATCHED)}) ORDER BY id`,
      )
      .all() as Row[];
  }

  #row(id: string): Row {
    const row = this.db
      .query("SELECT * FROM acquisitions WHERE id = ?")
      .get(id) as Row | null;
    if (!row) {
      throw new ApiError(404, "NOT_FOUND", `Unknown acquisition ${id}`);
    }
    return row;
  }

  #files(row: Row): AcquiredFile[] {
    return JSON.parse(row.files) as AcquiredFile[];
  }

  #progress(row: Row): number | null {
    if (!row.run_id || row.state === "queued") return null;
    if (row.state !== "downloading") return 100;
    const steps = this.store
      .steps(row.run_id)
      .filter((step) => step.status !== "skipped");
    if (steps.length === 0) return null;
    const done = steps.reduce(
      (sum, step) =>
        sum +
        (step.status === "succeeded"
          ? 100
          : step.status === "running"
            ? (step.progress ?? 0)
            : 0),
      0,
    );
    return Math.round(done / steps.length);
  }

  #view(row: Row): Acquisition {
    const item = JSON.parse(row.item) as SearchItem;
    const files = this.#files(row);
    return {
      id: row.id,
      provider: row.provider,
      externalId: row.external_id,
      type: row.type,
      title: item.title,
      artist: item.artist,
      album: item.album,
      state: row.state,
      progress: this.#progress(row),
      runId: row.run_id,
      librarySongIds: files.flatMap(({ songId }) => (songId ? [songId] : [])),
      pendingTitles:
        row.state === "ready"
          ? [
              ...new Set(
                files.flatMap(({ songId, title }) =>
                  !songId && title.trim() ? [title.trim()] : [],
                ),
              ),
            ]
          : [],
      error: row.error ? (JSON.parse(row.error) as AcquisitionError) : null,
      createdAt: row.created_at,
      updatedAt: row.updated_at,
    };
  }
}

/** An item the server has forgotten, by the names the client still has. */
function itemOf(
  request: AcquisitionRequest,
  names: NonNullable<AcquisitionRequest["fallback"]>,
): SearchItem {
  return {
    externalId: request.externalId,
    type: request.type,
    ...names,
    artworkUrl: null,
    sourceUrl: null,
    qualityHint: null,
    supportsInstantPreview: false,
    artistId: null,
    releaseDate: null,
    trackCount: null,
    trackNumber: null,
    description: null,
  };
}

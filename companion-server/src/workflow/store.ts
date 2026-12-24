import type { Database } from "bun:sqlite";
import { nowIso } from "../util/ids";
import type {
  ArtifactSource,
  RunArtifact,
  RunError,
  RunEvent,
  RunStatus,
  RunStep,
  StepStatus,
  TrackMetadata,
  WorkflowRun,
} from "./types";

interface RunRow {
  id: string;
  workflow_id: string;
  workflow_name: string;
  status: RunStatus;
  inputs: string;
  created_at: string;
  started_at: string | null;
  finished_at: string | null;
  expires_at: string | null;
  updated_at: string;
  error: string | null;
  naming_template: string | null;
}

interface StepRow {
  id: string;
  name: string;
  status: StepStatus;
  started_at: string | null;
  finished_at: string | null;
  progress: number | null;
  outputs: string;
  error: string | null;
}

export interface ArtifactRow {
  id: string;
  run_id: string;
  filename: string;
  file_path: string;
  mime_type: string;
  size_bytes: number;
  duration_sec: number | null;
  codec: string | null;
  bitrate_kbps: number | null;
  sample_rate_hz: number | null;
  metadata: string;
  artwork_path: string | null;
  source: string;
  committed_path: string | null;
  created_at: string;
}

type Listener = (event: RunEvent) => void;

/** Persistence for runs, steps, artifacts and logs, plus the event bus. */
export class RunStore {
  readonly #listeners = new Map<string, Set<Listener>>();

  constructor(readonly db: Database) {}

  readonly #closers = new Set<() => void>();

  /** Called when the server shuts down, so event streams can end. */
  onClose(closer: () => void): () => void {
    this.#closers.add(closer);
    return () => this.#closers.delete(closer);
  }

  /** Ends every open event stream (shutdown and reload). */
  closeStreams() {
    for (const closer of [...this.#closers]) {
      try {
        closer();
      } catch {
        // Closing one stream must not stop the others.
      }
    }
    this.#closers.clear();
  }

  subscribe(runId: string, listener: Listener): () => void {
    let set = this.#listeners.get(runId);
    if (!set) {
      set = new Set();
      this.#listeners.set(runId, set);
    }
    set.add(listener);
    return () => {
      set.delete(listener);
      if (set.size === 0) this.#listeners.delete(runId);
    };
  }

  emit(runId: string, event: RunEvent) {
    for (const listener of this.#listeners.get(runId) ?? []) {
      try {
        listener(event);
      } catch {
        // A broken subscriber must not break the run.
      }
    }
  }

  createRun(input: {
    id: string;
    workflowId: string;
    workflowName: string;
    inputs: Record<string, unknown>;
    steps: { id: string; name: string }[];
  }) {
    const now = nowIso();
    this.db.transaction(() => {
      this.db
        .query(
          `INSERT INTO runs (id, workflow_id, workflow_name, status, inputs, created_at, updated_at)
           VALUES (?, ?, ?, 'queued', ?, ?, ?)`,
        )
        .run(
          input.id,
          input.workflowId,
          input.workflowName,
          JSON.stringify(input.inputs),
          now,
          now,
        );
      const insert = this.db.query(
        `INSERT INTO steps (run_id, position, id, name, status) VALUES (?, ?, ?, ?, 'pending')`,
      );
      input.steps.forEach((step, position) => {
        insert.run(input.id, position, step.id, step.name);
      });
    })();
  }

  /**
   * Gives a run the steps (all pending) and name of a workflow that changed
   * since the run was created; a retry then starts it over.
   */
  replaceSteps(
    runId: string,
    workflowName: string,
    steps: { id: string; name: string }[],
  ) {
    this.db.transaction(() => {
      this.db
        .query("UPDATE runs SET workflow_name = ? WHERE id = ?")
        .run(workflowName, runId);
      this.db.query("DELETE FROM steps WHERE run_id = ?").run(runId);
      const insert = this.db.query(
        `INSERT INTO steps (run_id, position, id, name, status) VALUES (?, ?, ?, ?, 'pending')`,
      );
      steps.forEach((step, position) => {
        insert.run(runId, position, step.id, step.name);
      });
    })();
    for (const step of steps) {
      this.emit(runId, {
        type: "step.updated",
        data: { runId, stepId: step.id, status: "pending", progress: null },
      });
    }
  }

  setRunStatus(
    runId: string,
    status: RunStatus,
    patch: {
      startedAt?: string | null;
      finishedAt?: string | null;
      expiresAt?: string | null;
      error?: RunError | null;
    } = {},
  ) {
    const now = nowIso();
    const sets = ["status = ?", "updated_at = ?"];
    const values: (string | null)[] = [status, now];
    if (patch.startedAt !== undefined) {
      sets.push("started_at = ?");
      values.push(patch.startedAt);
    }
    if (patch.finishedAt !== undefined) {
      sets.push("finished_at = ?");
      values.push(patch.finishedAt);
    }
    if (patch.expiresAt !== undefined) {
      sets.push("expires_at = ?");
      values.push(patch.expiresAt);
    }
    if (patch.error !== undefined) {
      sets.push("error = ?");
      values.push(patch.error ? JSON.stringify(patch.error) : null);
    }
    this.db
      .query(`UPDATE runs SET ${sets.join(", ")} WHERE id = ?`)
      .run(...values, runId);
    this.emit(runId, {
      type: "run.updated",
      data: { runId, status, updatedAt: now },
    });
  }

  /** The naming template the run's import step chose (null: global). */
  setRunNamingTemplate(runId: string, template: string | null) {
    this.db
      .query("UPDATE runs SET naming_template = ? WHERE id = ?")
      .run(template, runId);
  }

  setStep(
    runId: string,
    stepId: string,
    patch: {
      status?: StepStatus;
      startedAt?: string | null;
      finishedAt?: string | null;
      progress?: number | null;
      outputs?: Record<string, unknown>;
      error?: string | null;
    },
  ) {
    const sets: string[] = [];
    const values: (string | number | null)[] = [];
    const add = (column: string, value: string | number | null) => {
      sets.push(`${column} = ?`);
      values.push(value);
    };
    if (patch.status !== undefined) add("status", patch.status);
    if (patch.startedAt !== undefined) add("started_at", patch.startedAt);
    if (patch.finishedAt !== undefined) add("finished_at", patch.finishedAt);
    if (patch.progress !== undefined) add("progress", patch.progress);
    if (patch.outputs !== undefined)
      add("outputs", JSON.stringify(patch.outputs));
    if (patch.error !== undefined) add("error", patch.error);
    if (sets.length === 0) return;
    this.db
      .query(`UPDATE steps SET ${sets.join(", ")} WHERE run_id = ? AND id = ?`)
      .run(...values, runId, stepId);
    const row = this.db
      .query("SELECT status, progress FROM steps WHERE run_id = ? AND id = ?")
      .get(runId, stepId) as {
      status: StepStatus;
      progress: number | null;
    } | null;
    if (row) {
      this.emit(runId, {
        type: "step.updated",
        data: { runId, stepId, status: row.status, progress: row.progress },
      });
    }
  }

  stepOutputs(
    runId: string,
  ): Record<string, { outputs: Record<string, unknown>; status: StepStatus }> {
    const rows = this.db
      .query(
        "SELECT id, status, outputs FROM steps WHERE run_id = ? ORDER BY position",
      )
      .all(runId) as { id: string; status: StepStatus; outputs: string }[];
    const out: Record<
      string,
      { outputs: Record<string, unknown>; status: StepStatus }
    > = {};
    for (const row of rows)
      out[row.id] = { status: row.status, outputs: JSON.parse(row.outputs) };
    return out;
  }

  appendLog(
    runId: string,
    stepId: string,
    stream: "stdout" | "stderr",
    line: string,
  ) {
    const ts = nowIso();
    const text = line.length > 4000 ? `${line.slice(0, 4000)}…` : line;
    this.db
      .query(
        "INSERT INTO run_logs (run_id, step_id, stream, line, ts) VALUES (?, ?, ?, ?, ?)",
      )
      .run(runId, stepId, stream, text, ts);
    this.emit(runId, {
      type: "step.log",
      data: { runId, stepId, stream, line: text, ts },
    });
  }

  logs(runId: string, limit = 5000) {
    return (
      this.db
        .query(
          `SELECT step_id, stream, line, ts FROM run_logs WHERE run_id = ?
           ORDER BY seq DESC LIMIT ?`,
        )
        .all(runId, limit) as {
        step_id: string;
        stream: "stdout" | "stderr";
        line: string;
        ts: string;
      }[]
    ).reverse();
  }

  /** Keeps at most `max` log lines per run. */
  trimLogs(runId: string, max = 20_000) {
    this.db
      .query(
        `DELETE FROM run_logs WHERE run_id = ? AND seq <= (
           SELECT seq FROM run_logs WHERE run_id = ? ORDER BY seq DESC LIMIT 1 OFFSET ?)`,
      )
      .run(runId, runId, max);
  }

  insertArtifact(row: ArtifactRow) {
    this.db
      .query(
        `INSERT INTO artifacts (id, run_id, filename, file_path, mime_type, size_bytes, duration_sec,
          codec, bitrate_kbps, sample_rate_hz, metadata, artwork_path, source, committed_path, created_at)
         VALUES ($id, $run_id, $filename, $file_path, $mime_type, $size_bytes, $duration_sec, $codec,
          $bitrate_kbps, $sample_rate_hz, $metadata, $artwork_path, $source, $committed_path, $created_at)`,
      )
      .run(row as unknown as Record<string, string | number | null>);
  }

  updateArtifact(
    id: string,
    patch: Partial<Omit<ArtifactRow, "id" | "run_id">>,
  ) {
    const entries = Object.entries(patch).filter(
      ([, value]) => value !== undefined,
    );
    if (entries.length === 0) return;
    const sets = entries.map(([key]) => `${key} = ?`);
    this.db
      .query(`UPDATE artifacts SET ${sets.join(", ")} WHERE id = ?`)
      .run(...entries.map(([, value]) => value as string | number | null), id);
  }

  artifactRows(runId: string): ArtifactRow[] {
    return this.db
      .query("SELECT * FROM artifacts WHERE run_id = ? ORDER BY created_at, id")
      .all(runId) as ArtifactRow[];
  }

  artifactRow(runId: string, artifactId: string): ArtifactRow | null {
    return (
      (this.db
        .query("SELECT * FROM artifacts WHERE run_id = ? AND id = ?")
        .get(runId, artifactId) as ArtifactRow | null) ?? null
    );
  }

  toArtifact(
    row: ArtifactRow,
    inLibraryMatch: RunArtifact["inLibraryMatch"] = null,
  ): RunArtifact {
    const base = `/v1/runs/${row.run_id}/artifacts/${row.id}`;
    const source = JSON.parse(row.source) as ArtifactSource;
    return {
      id: row.id,
      filename: row.filename,
      mimeType: row.mime_type,
      sizeBytes: row.size_bytes,
      durationSec: row.duration_sec,
      codec: row.codec,
      bitrateKbps: row.bitrate_kbps,
      sampleRateHz: row.sample_rate_hz,
      // Names the source, so a preview of the file can show its icon.
      streamUrl: source.provider
        ? `${base}/stream?provider=${encodeURIComponent(source.provider)}`
        : `${base}/stream`,
      artworkUrl: row.artwork_path ? `${base}/artwork` : null,
      metadata: JSON.parse(row.metadata) as TrackMetadata,
      source,
      committedPath: row.committed_path,
      inLibraryMatch,
    };
  }

  runRow(runId: string): RunRow | null {
    return (
      (this.db
        .query("SELECT * FROM runs WHERE id = ?")
        .get(runId) as RunRow | null) ?? null
    );
  }

  steps(runId: string): RunStep[] {
    return (
      this.db
        .query("SELECT * FROM steps WHERE run_id = ? ORDER BY position")
        .all(runId) as StepRow[]
    ).map((row) => ({
      id: row.id,
      name: row.name,
      status: row.status,
      startedAt: row.started_at,
      finishedAt: row.finished_at,
      progress: row.progress,
      error: row.error,
    }));
  }

  toRun(row: RunRow, artifacts: RunArtifact[]): WorkflowRun {
    return {
      id: row.id,
      workflowId: row.workflow_id,
      workflowName: row.workflow_name,
      status: row.status,
      inputs: JSON.parse(row.inputs),
      createdAt: row.created_at,
      startedAt: row.started_at,
      finishedAt: row.finished_at,
      expiresAt: row.expires_at,
      updatedAt: row.updated_at,
      steps: this.steps(row.id),
      artifacts,
      error: row.error ? (JSON.parse(row.error) as RunError) : null,
    };
  }

  listRuns(options: {
    status?: string;
    limit: number;
    cursor?: string;
  }): RunRow[] {
    const where: string[] = [];
    const values: (string | number)[] = [];
    if (options.status) {
      const statuses = options.status
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      where.push(`status IN (${statuses.map(() => "?").join(", ")})`);
      values.push(...statuses);
    }
    if (options.cursor) {
      where.push("id < ?");
      values.push(options.cursor);
    }
    const clause = where.length > 0 ? `WHERE ${where.join(" AND ")}` : "";
    return this.db
      .query(`SELECT * FROM runs ${clause} ORDER BY id DESC LIMIT ?`)
      .all(...values, options.limit) as RunRow[];
  }

  deleteRun(runId: string) {
    this.db.query("DELETE FROM runs WHERE id = ?").run(runId);
  }

  recordImport(provider: string, externalId: string, relativePath: string) {
    this.db
      .query(
        `INSERT INTO imports (provider, external_id, relative_path, imported_at) VALUES (?, ?, ?, ?)
         ON CONFLICT (provider, external_id) DO UPDATE SET relative_path = excluded.relative_path,
           imported_at = excluded.imported_at, library_song_id = NULL`,
      )
      .run(provider, externalId, relativePath, nowIso());
  }

  /**
   * The provider's items that were imported, with the file and the library
   * song (null while unknown) each became. Either can be gone since.
   */
  imported(
    provider: string,
    externalIds: string[],
  ): Map<string, { path: string; songId: string | null }> {
    if (externalIds.length === 0) return new Map();
    const rows = this.db
      .query(
        `SELECT external_id, relative_path, library_song_id FROM imports WHERE provider = ? AND external_id IN (${externalIds
          .map(() => "?")
          .join(", ")})`,
      )
      .all(provider, ...externalIds) as {
      external_id: string;
      relative_path: string;
      library_song_id: string | null;
    }[];
    return new Map(
      rows.map((row) => [
        row.external_id,
        { path: row.relative_path, songId: row.library_song_id },
      ]),
    );
  }

  /** Remembers which library song an imported item is. */
  recordLibrarySong(
    provider: string,
    externalId: string,
    relativePath: string,
    librarySongId: string,
  ) {
    this.db
      .query(
        `INSERT INTO imports (provider, external_id, relative_path, imported_at, library_song_id)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT (provider, external_id) DO UPDATE SET relative_path = excluded.relative_path,
           library_song_id = excluded.library_song_id`,
      )
      .run(provider, externalId, relativePath, nowIso(), librarySongId);
  }
}

import type { SearchType } from "../providers/types";

export const SELECTED_PROVIDER = `provider/\${{ inputs.provider }}`;

export type RunStatus =
  | "queued"
  | "waiting_service"
  | "running"
  | "awaiting_review"
  | "importing"
  | "completed"
  | "failed"
  | "cancelled"
  | "expired";

export type StepStatus =
  | "pending"
  | "running"
  | "succeeded"
  | "failed"
  | "skipped"
  | "cancelled";

export const ACTIVE_RUN_STATUSES: RunStatus[] = [
  "queued",
  "waiting_service",
  "running",
  "importing",
];

export interface TrackMetadata {
  title?: string | null;
  artist?: string | null;
  album?: string | null;
  albumArtist?: string | null;
  trackNumber?: number | null;
  discNumber?: number | null;
  year?: number | null;
  genre?: string | null;
  lyrics?: string | null;
}

export const METADATA_KEYS: (keyof TrackMetadata)[] = [
  "title",
  "artist",
  "album",
  "albumArtist",
  "trackNumber",
  "discNumber",
  "year",
  "genre",
  "lyrics",
];

export interface InputSpec {
  type: "string" | "select" | "boolean" | "number";
  label: string;
  description?: string;
  required: boolean;
  pattern?: string;
  options?: string[];
  optionsFrom?: "download_providers";
  default?: string | number | boolean;
}

export interface StepSpec {
  id: string;
  name: string;
  uses?: string;
  run?: string;
  with: Record<string, unknown>;
  if?: string;
  continueOnError: boolean;
  timeoutMinutes: number | null;
}

export interface WorkflowDefinition {
  id: string;
  name: string;
  description: string;
  version: number;
  inputs: Record<string, InputSpec>;
  requires: { services: string[] };
  concurrency: { group: string; maxParallel: number } | null;
  steps: StepSpec[];
  discoveryTypes?: SearchType[];
  source: "preset" | "custom";
}

export interface WorkflowSummary {
  id: string;
  name: string;
  description: string;
  version: number;
  source: "preset" | "custom";
  inputs: Record<string, InputSpec>;
  requires: { services: string[] };
  steps: { id: string; name: string; uses: string | null; shell: boolean }[];
  available: boolean;
  unavailableReason: string | null;
}

export interface RunStep {
  id: string;
  name: string;
  status: StepStatus;
  startedAt: string | null;
  finishedAt: string | null;
  progress: number | null;
  error: string | null;
}

export interface ArtifactSource {
  provider?: string;
  externalId?: string;
  sourceUrl?: string;
  /** The recording's code, when the provider knows it. */
  isrc?: string;
}

export interface RunArtifact {
  id: string;
  filename: string;
  mimeType: string;
  sizeBytes: number;
  durationSec: number | null;
  codec: string | null;
  bitrateKbps: number | null;
  sampleRateHz: number | null;
  streamUrl: string;
  artworkUrl: string | null;
  metadata: TrackMetadata;
  source: ArtifactSource;
  committedPath: string | null;
  inLibraryMatch: { relativePath: string } | null;
}

export interface RunError {
  code: string;
  message: string;
  stepId?: string;
}

export interface WorkflowRun {
  id: string;
  workflowId: string;
  workflowName: string;
  status: RunStatus;
  inputs: Record<string, unknown>;
  createdAt: string;
  startedAt: string | null;
  finishedAt: string | null;
  expiresAt: string | null;
  updatedAt: string;
  steps: RunStep[];
  artifacts: RunArtifact[];
  error: RunError | null;
}

export type RunEvent =
  | {
      type: "run.updated";
      data: { runId: string; status: RunStatus; updatedAt: string };
    }
  | {
      type: "step.updated";
      data: {
        runId: string;
        stepId: string;
        status: StepStatus;
        progress: number | null;
      };
    }
  | {
      type: "step.log";
      data: {
        runId: string;
        stepId: string;
        stream: "stdout" | "stderr";
        line: string;
        ts: string;
      };
    }
  | { type: "artifact.ready"; data: { runId: string; artifact: RunArtifact } };

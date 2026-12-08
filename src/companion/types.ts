/**
 * Types for the Aonsoku Companion Server API
 * (docs/architecture/companion-server.md, `/v1/*`).
 */

export type CompanionProviderStatus = "healthy" | "degraded" | "unavailable";

export interface CompanionProvider {
  id: string;
  name: string;
  supportsSearch: boolean;
  supportsInstantPreview: boolean;
  supportsDownload: boolean;
  requiresServices: string[];
  status: CompanionProviderStatus;
  kind?: "builtin" | "bundled" | "plugin";
  message?: string | null;
  recommendedWorkflowId?: string | null;
}

export interface CompanionCapabilities {
  serverVersion: string;
  auth: { required: boolean; modes: string[]; authenticated?: boolean };
  modules: {
    discovery: { enabled: boolean };
    workflow: { enabled: boolean; allowShellSteps: boolean };
    library: { enabled: boolean; readOnly: boolean; tagEditing?: boolean };
    coordination: { enabled: boolean; protocolVersion?: number };
  };
  navidrome?: { scanConfigured: boolean };
  providers: CompanionProvider[];
}

export interface CompanionServiceInfo {
  id: string;
  name: string;
  type: "external" | "process";
  status: "stopped" | "warming" | "ready" | "degraded" | "failed";
  activeJobs: number;
  maxConcurrentJobs: number;
  lastHealthCheckAt: string | null;
  message: string | null;
}

export type DiscoveryType = "track" | "album" | "playlist";

export interface DiscoveryResult {
  provider: string;
  externalId: string;
  type: DiscoveryType;
  title: string;
  artist: string | null;
  album: string | null;
  durationSec: number | null;
  artworkUrl: string | null;
  sourceUrl: string | null;
  qualityHint: string | null;
  supportsInstantPreview: boolean;
  recommendedWorkflowId: string | null;
  inLibrary: boolean;
}

export interface DiscoverySearchResponse {
  query: string;
  results: DiscoveryResult[];
  providerErrors: { provider: string; code: string; message: string }[];
}

export interface WorkflowInputSpec {
  type: "string" | "select" | "boolean" | "number";
  label: string;
  description?: string;
  required: boolean;
  pattern?: string;
  options?: string[];
  default?: string | number | boolean;
}

export interface WorkflowSummary {
  id: string;
  name: string;
  description: string;
  version: number;
  source: "preset" | "custom";
  inputs: Record<string, WorkflowInputSpec>;
  requires: { services: string[] };
  steps: { id: string; name: string; uses: string | null; shell: boolean }[];
  available: boolean;
  unavailableReason: string | null;
}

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
  source?: { provider?: string; externalId?: string; sourceUrl?: string };
  committedPath?: string | null;
  inLibraryMatch: { relativePath: string } | null;
}

export interface RunStep {
  id: string;
  name: string;
  status: StepStatus;
  startedAt: string | null;
  finishedAt: string | null;
  progress: number | null;
  error?: string | null;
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
  updatedAt?: string;
  steps: RunStep[];
  artifacts: RunArtifact[];
  error: { code: string; message: string; stepId?: string } | null;
}

export interface RunLogLine {
  stepId: string;
  stream: "stdout" | "stderr";
  line: string;
  ts: string;
}

export type DuplicatePolicy = "skip" | "overwrite" | "rename";

export interface CommitResult {
  imported: { artifactId: string; relativePath: string }[];
  skipped?: {
    artifactId: string;
    relativePath: string | null;
    reason: string;
  }[];
  scanTriggered: boolean;
}

export interface LibraryEntry {
  name: string;
  path: string;
  type: "directory" | "file";
  sizeBytes: number | null;
  modifiedAt: string;
  isAudio: boolean;
}

export interface LibraryListing {
  path: string;
  total: number;
  entries: LibraryEntry[];
}

export interface LibraryFileMetadata {
  path: string;
  info: {
    durationSec: number | null;
    bitrateKbps: number | null;
    sampleRateHz: number | null;
    codec: string | null;
    mimeType: string | null;
  };
  tags: TrackMetadata;
  lyrics: string | null;
  lrc: string | null;
  hasCover: boolean;
  coverUrl: string | null;
  streamUrl: string;
}

/* Admin API (`/v1/admin/*`). */

export type CompanionSettingType =
  | "boolean"
  | "number"
  | "string"
  | "secret"
  | "path";

export type CompanionSettingValue = boolean | number | string | null;

export interface CompanionSettingState {
  key: string;
  type: CompanionSettingType;
  group:
    | "modules"
    | "library"
    | "workflows"
    | "navidrome"
    | "discovery"
    | "plugins";
  /** Secrets are never returned; `isSet` says whether one is stored. */
  value: CompanionSettingValue;
  isSet: boolean;
  source: "env" | "app" | "file" | "default";
  locked: boolean;
  env: string | null;
  default: CompanionSettingValue;
  min: number | null;
  max: number | null;
}

export interface CompanionAdminSettings {
  settings: CompanionSettingState[];
  fixed: {
    allowShellSteps: boolean;
    allowPluginInstall: boolean;
    corsOrigins: string[];
    identityOrigins: string[];
    host: string;
    port: number;
    dataDir: string;
  };
  activeRuns: number;
  canReload: boolean;
  reloadRequired?: boolean;
}

export type PluginSettingType =
  | "string"
  | "secret"
  | "text"
  | "boolean"
  | "number"
  | "select"
  | "file";

export interface PluginSettingSpec {
  key: string;
  type: PluginSettingType;
  label: string;
  description: string | null;
  default: string | number | boolean | null;
  options: string[];
  placeholder: string | null;
  maxBytes: number;
}

/** Secrets and files come back as `{ isSet }` only. */
export type PluginSettingView =
  | string
  | number
  | boolean
  | null
  | { isSet: boolean; sizeBytes?: number; updatedAt?: string };

export interface CompanionPlugin {
  id: string;
  name: string;
  version: string | null;
  description: string | null;
  homepage: string | null;
  source: "bundled" | "installed";
  overridesBundled: boolean;
  removable: boolean;
  enabled: boolean;
  status: CompanionProviderStatus | null;
  message: string | null;
  capabilities: { search: boolean; instantPreview: boolean; download: boolean };
  requiresServices: string[];
  settings: PluginSettingSpec[];
  values: Record<string, PluginSettingView>;
  actions: { id: string; label: string; description: string | null }[];
}

export interface CompanionPluginList {
  plugins: CompanionPlugin[];
  errors: { dir: string; error: string }[];
  installAllowed: boolean;
  maxArchiveBytes: number;
}

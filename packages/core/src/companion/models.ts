import { Effect, Schema } from "effect";

/**
 * The Companion Server API (`/v1/*`, docs/architecture/companion-server.md)
 * as the server sends it. Every client decodes responses with these
 * schemas, so a changed response is a typed error rather than a crash. The
 * fixtures in `./fixtures` are real server responses; the server's
 * `test/contract.test.ts` keeps them current.
 */

const Str = Schema.String;
const Num = Schema.Finite;
const Int = Schema.Int;
const Bool = Schema.Boolean;
const NullStr = Schema.NullOr(Schema.String);
const NullNum = Schema.NullOr(Schema.Finite);
const NullInt = Schema.NullOr(Schema.Int);
const list = Schema.Array;
const optional = Schema.optional;

/** A JSON scalar, as settings and workflow inputs carry them. */
export const CompanionScalar = Schema.Union([Str, Num, Bool, Schema.Null]);
export type CompanionScalar = typeof CompanionScalar.Type;

// --- Errors -------------------------------------------------------------

/** `{ error: { code, message, details } }`, the body of every failure. */
export const CompanionErrorBody = Schema.Struct({
  error: Schema.Struct({
    code: Str,
    message: Str,
    details: optional(Schema.Record(Str, Schema.Unknown)),
  }),
});

// --- Capabilities and services -----------------------------------------

export const CompanionProviderStatus = Schema.Literals([
  "healthy",
  "degraded",
  "unavailable",
]);
export type CompanionProviderStatus = typeof CompanionProviderStatus.Type;

export const CompanionProvider = Schema.Struct({
  id: Str,
  name: Str,
  supportsSearch: Bool,
  supportsInstantPreview: Bool,
  supportsDownload: Bool,
  requiresServices: list(Str),
  status: CompanionProviderStatus,
  kind: optional(Schema.Literals(["builtin", "bundled", "plugin"])),
  message: optional(NullStr),
  recommendedWorkflowId: optional(NullStr),
  /** Kinds with a provider page (`GET /v1/discovery/items/…`); servers before P1 leave it out. */
  lookup: optional(list(Str)),
  /** Feeds on Explore; servers before P1 leave it out. */
  feeds: optional(list(Str)),
  /** It has stations; servers before P2 leave it out. */
  stations: optional(Bool),
  /** It can complete the library's pages (`companionApi.libraryPage`). */
  identify: optional(Bool),
});
export type CompanionProvider = typeof CompanionProvider.Type;

export const CompanionCapabilities = Schema.Struct({
  serverVersion: Str,
  auth: Schema.Struct({
    required: Bool,
    modes: list(Str),
    authenticated: optional(Bool),
  }),
  modules: Schema.Struct({
    discovery: Schema.Struct({ enabled: Bool }),
    workflow: Schema.Struct({ enabled: Bool, allowShellSteps: Bool }),
    library: Schema.Struct({
      enabled: Bool,
      readOnly: Bool,
      tagEditing: optional(Bool),
    }),
    /** Add to library; older servers leave it out. */
    acquisition: optional(
      Schema.Struct({
        enabled: Bool,
        /** Why it is off, for an authenticated caller. */
        reason: optional(NullStr),
      }),
    ),
  }),
  navidrome: optional(Schema.Struct({ scanConfigured: Bool })),
  /** Only for an authenticated caller. */
  admin: optional(Schema.Struct({ pluginUpdates: Int })),
  providers: list(CompanionProvider),
});
export type CompanionCapabilities = typeof CompanionCapabilities.Type;

export const CompanionServiceStatus = Schema.Literals([
  "stopped",
  "warming",
  "ready",
  "degraded",
  "failed",
]);

export const CompanionServiceInfo = Schema.Struct({
  id: Str,
  name: Str,
  type: Schema.Literals(["external", "process"]),
  status: CompanionServiceStatus,
  activeJobs: Int,
  maxConcurrentJobs: Int,
  lastHealthCheckAt: NullStr,
  message: NullStr,
});
export type CompanionServiceInfo = typeof CompanionServiceInfo.Type;

export const CompanionServiceList = Schema.Struct({
  services: list(CompanionServiceInfo),
});

// --- Discovery ----------------------------------------------------------

export const CompanionDiscoveryType = Schema.Literals([
  "track",
  "album",
  "playlist",
]);
export type CompanionDiscoveryType = typeof CompanionDiscoveryType.Type;

/**
 * What an item is: search types, artists from feeds and pages, and
 * stations from `GET /v1/discovery/stations`.
 */
export const CompanionItemType = Schema.Literals([
  "track",
  "album",
  "playlist",
  "artist",
  "station",
]);
export type CompanionItemType = typeof CompanionItemType.Type;

/** The kinds a provider page can be about. */
export const CompanionLookupKind = Schema.Literals([
  "album",
  "artist",
  "playlist",
]);
export type CompanionLookupKind = typeof CompanionLookupKind.Type;

/**
 * An item of a search, an Explore section or a provider page. The last
 * five keys came with P1; older servers leave them out.
 */
export const CompanionDiscoveryResult = Schema.Struct({
  provider: Str,
  externalId: Str,
  type: CompanionItemType,
  title: Str,
  artist: NullStr,
  album: NullStr,
  durationSec: NullNum,
  /** A server path (`/v1/discovery/artwork?…`), never a third-party URL. */
  artworkUrl: NullStr,
  sourceUrl: NullStr,
  qualityHint: NullStr,
  supportsInstantPreview: Bool,
  recommendedWorkflowId: NullStr,
  downloadWorkflowIds: optional(list(Str)),
  inLibrary: Bool,
  /** The library song it is; null when unknown, absent on older servers. */
  librarySongId: optional(NullStr),
  /** The library's own artist or album it is, by its Navidrome ID. */
  libraryId: optional(NullStr),
  /** How many songs that album of the library has. */
  librarySongCount: optional(NullInt),
  /** The artist's own external id, when the provider has artist pages. */
  artistId: optional(NullStr),
  /** A track's album, by its own external id, when there are album pages. */
  albumId: optional(NullStr),
  releaseDate: optional(NullStr),
  trackCount: optional(NullInt),
  /** Its number on its album, in an album's track list. */
  trackNumber: optional(NullInt),
  discNumber: optional(NullInt),
  description: optional(NullStr),
});
export type CompanionDiscoveryResult = typeof CompanionDiscoveryResult.Type;

export const CompanionProviderError = Schema.Struct({
  provider: Str,
  code: Str,
  message: Str,
});

export const CompanionSearchResponse = Schema.Struct({
  query: Str,
  results: list(CompanionDiscoveryResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionSearchResponse = typeof CompanionSearchResponse.Type;

export const CompanionSectionLayout = Schema.Literals([
  "shelf",
  "grid",
  "list",
  "chart",
]);
export type CompanionSectionLayout = typeof CompanionSectionLayout.Type;

/** Where a section's See all page is: `GET /v1/discovery/feeds/…`. */
export const CompanionSectionMore = Schema.Struct({
  provider: Str,
  feed: Str,
  cursor: Str,
});
export type CompanionSectionMore = typeof CompanionSectionMore.Type;

export const CompanionSection = Schema.Struct({
  provider: Str,
  /** The feed it came from; null on a provider page. */
  feed: NullStr,
  /** Unique with `provider` and `feed`. */
  id: Str,
  title: Str,
  subtitle: NullStr,
  layout: CompanionSectionLayout,
  /** What it holds on an artist's page: top-songs, albums, singles or live. */
  role: optional(NullStr),
  items: list(CompanionDiscoveryResult),
  more: Schema.NullOr(CompanionSectionMore),
});
export type CompanionSection = typeof CompanionSection.Type;

/** Explore's landing: every provider's feeds, in the server's order. */
export const CompanionExplore = Schema.Struct({
  sections: list(CompanionSection),
  providerErrors: list(CompanionProviderError),
});
export type CompanionExplore = typeof CompanionExplore.Type;

/** One page of a section's See all. */
export const CompanionFeedPage = Schema.Struct({
  provider: Str,
  feed: Str,
  title: NullStr,
  sections: list(CompanionSection),
  nextCursor: NullStr,
});
export type CompanionFeedPage = typeof CompanionFeedPage.Type;

/** A provider's album, artist or playlist page. */
export const CompanionItemPage = Schema.Struct({
  provider: Str,
  item: CompanionDiscoveryResult,
  sections: list(CompanionSection),
});
export type CompanionItemPage = typeof CompanionItemPage.Type;

/** A source's page of an artist or album of the library, when one has it. */
export const CompanionLibraryPage = Schema.Struct({
  page: Schema.NullOr(CompanionItemPage),
});
export type CompanionLibraryPage = typeof CompanionLibraryPage.Type;

/** Every provider's stations. */
export const CompanionStations = Schema.Struct({
  stations: list(CompanionDiscoveryResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionStations = typeof CompanionStations.Type;

/** A provider's station, by its item. */
export const CompanionStationRef = Schema.Struct({
  provider: Str,
  externalId: Str,
});
export type CompanionStationRef = typeof CompanionStationRef.Type;

/** A song by its names, one the listener owns. */
export const CompanionSongRef = Schema.Struct({ title: Str, artist: NullStr });
export type CompanionSongRef = typeof CompanionSongRef.Type;

export const CompanionStationSignal = Schema.Literals(["more", "less", "skip"]);
export type CompanionStationSignal = typeof CompanionStationSignal.Type;

export const CompanionStationFeedback = Schema.Struct({
  provider: Str,
  externalId: Str,
  signal: CompanionStationSignal,
});
export type CompanionStationFeedback = typeof CompanionStationFeedback.Type;

/**
 * `POST /v1/discovery/stations/next`: a provider `station`, named on every
 * call so an ended session starts again.
 */
export const CompanionStationRequest = Schema.Struct({
  station: CompanionStationRef,
  sessionId: optional(NullStr),
  /** Tracks played since the last call. */
  history: optional(list(CompanionStationRef)),
  feedback: optional(list(CompanionStationFeedback)),
  /** Songs the listener owns, sent when the session starts. */
  exclude: optional(list(CompanionSongRef)),
  limit: optional(Schema.Int),
});
export type CompanionStationRequest = typeof CompanionStationRequest.Type;

/** The next tracks of a station, in order. */
export const CompanionStationNext = Schema.Struct({
  sessionId: Str,
  tracks: list(CompanionDiscoveryResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionStationNext = typeof CompanionStationNext.Type;

// --- Workflows and runs -------------------------------------------------

export const CompanionInputType = Schema.Literals([
  "string",
  "select",
  "boolean",
  "number",
]);

export const CompanionWorkflowInput = Schema.Struct({
  type: CompanionInputType,
  label: Str,
  description: optional(Str),
  required: Bool,
  pattern: optional(Str),
  options: optional(list(Str)),
  default: optional(CompanionScalar),
});
export type CompanionWorkflowInput = typeof CompanionWorkflowInput.Type;

export const CompanionWorkflowStep = Schema.Struct({
  id: Str,
  name: Str,
  uses: NullStr,
  shell: Bool,
});

/** A built-in preset, or a file in the server's workflows folder. */
export const CompanionWorkflowSource = Schema.Literals(["preset", "custom"]);
export type CompanionWorkflowSource = typeof CompanionWorkflowSource.Type;

export const CompanionWorkflow = Schema.Struct({
  id: Str,
  name: Str,
  description: Str,
  version: Int,
  source: CompanionWorkflowSource,
  /** In the order the form shows them. */
  inputs: Schema.Record(Str, CompanionWorkflowInput),
  requires: Schema.Struct({ services: list(Str) }),
  steps: list(CompanionWorkflowStep),
  available: Bool,
  unavailableReason: NullStr,
});
export type CompanionWorkflow = typeof CompanionWorkflow.Type;

export const CompanionFileError = Schema.Struct({ file: Str, error: Str });

export const CompanionWorkflowList = Schema.Struct({
  workflows: list(CompanionWorkflow),
  errors: list(CompanionFileError),
});

export const CompanionRunStatus = Schema.Literals([
  "queued",
  "waiting_service",
  "running",
  "awaiting_review",
  "importing",
  "completed",
  "failed",
  "cancelled",
  "expired",
]);
export type CompanionRunStatus = typeof CompanionRunStatus.Type;

export const CompanionStepStatus = Schema.Literals([
  "pending",
  "running",
  "succeeded",
  "failed",
  "skipped",
  "cancelled",
]);
export type CompanionStepStatus = typeof CompanionStepStatus.Type;

/** Tags; a key the server left out was not read or not changed. */
export const CompanionTrackMetadata = Schema.Struct({
  title: optional(NullStr),
  artist: optional(NullStr),
  album: optional(NullStr),
  albumArtist: optional(NullStr),
  trackNumber: optional(NullInt),
  discNumber: optional(NullInt),
  year: optional(NullInt),
  genre: optional(NullStr),
  lyrics: optional(NullStr),
});
export type CompanionTrackMetadata = typeof CompanionTrackMetadata.Type;

export const CompanionArtifact = Schema.Struct({
  id: Str,
  filename: Str,
  mimeType: Str,
  sizeBytes: Int,
  durationSec: NullNum,
  codec: NullStr,
  bitrateKbps: NullNum,
  sampleRateHz: NullNum,
  /** Server paths; they need the token to play. */
  streamUrl: Str,
  artworkUrl: NullStr,
  metadata: CompanionTrackMetadata,
  source: Schema.Struct({
    provider: optional(Str),
    externalId: optional(Str),
    sourceUrl: optional(Str),
  }),
  committedPath: NullStr,
  inLibraryMatch: Schema.NullOr(Schema.Struct({ relativePath: Str })),
});
export type CompanionArtifact = typeof CompanionArtifact.Type;

export const CompanionRunStep = Schema.Struct({
  id: Str,
  name: Str,
  status: CompanionStepStatus,
  startedAt: NullStr,
  finishedAt: NullStr,
  progress: NullNum,
  error: NullStr,
});
export type CompanionRunStep = typeof CompanionRunStep.Type;

export const CompanionRunError = Schema.Struct({
  code: Str,
  message: Str,
  stepId: optional(Str),
});

export const CompanionRun = Schema.Struct({
  id: Str,
  workflowId: Str,
  workflowName: Str,
  status: CompanionRunStatus,
  inputs: Schema.Record(Str, Schema.Unknown),
  createdAt: Str,
  startedAt: NullStr,
  finishedAt: NullStr,
  expiresAt: NullStr,
  updatedAt: Str,
  steps: list(CompanionRunStep),
  artifacts: list(CompanionArtifact),
  error: Schema.NullOr(CompanionRunError),
});
export type CompanionRun = typeof CompanionRun.Type;

export const CompanionRunList = Schema.Struct({
  runs: list(CompanionRun),
  nextCursor: NullStr,
});
export type CompanionRunList = typeof CompanionRunList.Type;

export const CompanionDuplicatePolicy = Schema.Literals([
  "skip",
  "overwrite",
  "rename",
]);
export type CompanionDuplicatePolicy = typeof CompanionDuplicatePolicy.Type;

export const CompanionCommitResult = Schema.Struct({
  imported: list(Schema.Struct({ artifactId: Str, relativePath: Str })),
  skipped: list(
    Schema.Struct({ artifactId: Str, relativePath: NullStr, reason: Str }),
  ),
  scanTriggered: Bool,
});
export type CompanionCommitResult = typeof CompanionCommitResult.Type;

export const CompanionLogStream = Schema.Literals(["stdout", "stderr"]);

/** One line a run step printed. */
export const CompanionLogLine = Schema.Struct({
  stepId: Str,
  stream: CompanionLogStream,
  line: Str,
  ts: Str,
});
export type CompanionLogLine = typeof CompanionLogLine.Type;

/** One event of `/v1/runs/:id/events` (SSE) or `/events/ws` (WebSocket). */
export const CompanionRunEvent = Schema.Union([
  Schema.Struct({
    type: Schema.Literal("run.updated"),
    data: Schema.Struct({
      runId: Str,
      status: CompanionRunStatus,
      updatedAt: Str,
    }),
  }),
  Schema.Struct({
    type: Schema.Literal("step.updated"),
    data: Schema.Struct({
      runId: Str,
      stepId: Str,
      status: CompanionStepStatus,
      progress: NullNum,
    }),
  }),
  Schema.Struct({
    type: Schema.Literal("step.log"),
    data: Schema.Struct({ runId: Str, ...CompanionLogLine.fields }),
  }),
  Schema.Struct({
    type: Schema.Literal("artifact.ready"),
    data: Schema.Struct({ runId: Str, artifact: CompanionArtifact }),
  }),
]);
export type CompanionRunEvent = typeof CompanionRunEvent.Type;

// --- Library ------------------------------------------------------------

export const CompanionLibraryEntry = Schema.Struct({
  name: Str,
  path: Str,
  type: Schema.Literals(["directory", "file"]),
  sizeBytes: NullInt,
  modifiedAt: Str,
  isAudio: Bool,
});
export type CompanionLibraryEntry = typeof CompanionLibraryEntry.Type;

export const CompanionLibraryListing = Schema.Struct({
  path: Str,
  total: Int,
  entries: list(CompanionLibraryEntry),
});
export type CompanionLibraryListing = typeof CompanionLibraryListing.Type;

export const CompanionAudioInfo = Schema.Struct({
  durationSec: NullNum,
  bitrateKbps: NullNum,
  sampleRateHz: NullNum,
  channels: optional(NullNum),
  bitsPerSample: optional(NullNum),
  codec: NullStr,
  mimeType: NullStr,
});

export const CompanionFileMetadata = Schema.Struct({
  path: Str,
  info: CompanionAudioInfo,
  tags: CompanionTrackMetadata,
  lyrics: NullStr,
  lrc: NullStr,
  hasCover: Bool,
  coverUrl: NullStr,
  streamUrl: Str,
});
export type CompanionFileMetadata = typeof CompanionFileMetadata.Type;

export const CompanionScanResult = Schema.Struct({ scanTriggered: Bool });

/** The file's tags as read back after a tag edit. */
export const CompanionFileUpdateResult = Schema.Struct({
  path: Str,
  tags: CompanionTrackMetadata,
  lyrics: NullStr,
  scanTriggered: Bool,
});
export type CompanionFileUpdateResult = typeof CompanionFileUpdateResult.Type;
export const CompanionMoveResult = Schema.Struct({ to: Str });
export const CompanionTrashResult = Schema.Struct({ trashedTo: Str });

// --- Admin: server settings ---------------------------------------------

export const CompanionSettingType = Schema.Literals([
  "boolean",
  "number",
  "string",
  "secret",
  "path",
  "select",
]);
export type CompanionSettingType = typeof CompanionSettingType.Type;

export const CompanionSettingSource = Schema.Literals([
  "env",
  "app",
  "file",
  "default",
]);

export const CompanionSettingState = Schema.Struct({
  key: Str,
  type: CompanionSettingType,
  /** modules, library, workflows, navidrome, discovery, plugins… */
  group: Str,
  /** Secrets are never sent back; `isSet` says whether one is stored. */
  value: CompanionScalar,
  isSet: Bool,
  source: CompanionSettingSource,
  locked: Bool,
  env: NullStr,
  default: CompanionScalar,
  min: NullNum,
  max: NullNum,
  options: optional(Schema.NullOr(list(Str))),
});
export type CompanionSettingState = typeof CompanionSettingState.Type;

export const CompanionAdminSettings = Schema.Struct({
  settings: list(CompanionSettingState),
  fixed: Schema.Struct({
    allowShellSteps: Bool,
    allowPluginInstall: Bool,
    githubToken: optional(Bool),
    corsOrigins: list(Str),
    identityOrigins: list(Str),
    host: Str,
    port: Int,
    dataDir: Str,
  }),
  activeRuns: Int,
  canReload: Bool,
  reloadRequired: optional(Bool),
});
export type CompanionAdminSettings = typeof CompanionAdminSettings.Type;

export const CompanionReloadResult = Schema.Struct({ reloading: Bool });

// --- Admin: workflow files ----------------------------------------------

/** Why a workflow does not validate; `line` is 1-based when known. */
export const CompanionWorkflowProblem = Schema.Struct({
  message: Str,
  line: NullInt,
  column: NullInt,
});
export type CompanionWorkflowProblem = typeof CompanionWorkflowProblem.Type;

/** A preset or custom workflow file (`GET /v1/admin/workflows`). */
export const CompanionWorkflowFile = Schema.Struct({
  file: Str,
  source: CompanionWorkflowSource,
  /** Null when the file does not say (or does not parse). */
  id: NullStr,
  name: NullStr,
  description: NullStr,
  /** Its definition is the one in effect for its id. */
  active: Bool,
  /** A custom file whose id is a preset's. */
  replacesPreset: Bool,
  /** Set for a broken file, which is not used. */
  error: Schema.NullOr(CompanionWorkflowProblem),
  /** What parses but will not work (shell steps off, unknown keys…). */
  warnings: list(Str),
});
export type CompanionWorkflowFile = typeof CompanionWorkflowFile.Type;

export const CompanionWorkflowStepKind = Schema.Literals([
  "builtin",
  "provider",
]);

/** A value `uses:` accepts, for the editors. */
export const CompanionWorkflowStepType = Schema.Struct({
  /** `builtin/<name>` or `provider/<id>`. */
  uses: Str,
  kind: CompanionWorkflowStepKind,
  name: Str,
  /** The `with:` keys it reads; empty when a provider does not say. */
  withKeys: list(Str),
});
export type CompanionWorkflowStepType = typeof CompanionWorkflowStepType.Type;

export const CompanionWorkflowFileList = Schema.Struct({
  /** Presets first, then custom files, each by file name. */
  files: list(CompanionWorkflowFile),
  allowShellSteps: Bool,
  /** Built-in actions, then providers that can download. */
  stepTypes: list(CompanionWorkflowStepType),
});
export type CompanionWorkflowFileList = typeof CompanionWorkflowFileList.Type;

/**
 * One file with its text and the parsed YAML (`document`, keys as in the
 * file; null when it does not parse). Answers reads and saves.
 */
export const CompanionWorkflowDocument = Schema.Struct({
  ...CompanionWorkflowFile.fields,
  yaml: Str,
  document: Schema.Unknown,
});
export type CompanionWorkflowDocument = typeof CompanionWorkflowDocument.Type;

/** `POST /v1/admin/workflows/validate`: the check and both forms. */
export const CompanionWorkflowValidation = Schema.Struct({
  ok: Bool,
  error: Schema.NullOr(CompanionWorkflowProblem),
  warnings: list(Str),
  id: NullStr,
  name: NullStr,
  /** The YAML as JSON; null when it does not parse. */
  document: Schema.Unknown,
  /** The YAML sent, or canonical YAML for a document. */
  yaml: Str,
});
export type CompanionWorkflowValidation =
  typeof CompanionWorkflowValidation.Type;

export const CompanionWorkflowRemoved = Schema.Struct({
  removed: Bool,
  /** A preset the file replaced is in effect again. */
  presetRestored: Bool,
});
export type CompanionWorkflowRemoved = typeof CompanionWorkflowRemoved.Type;

// --- Admin: plugins -----------------------------------------------------

export const CompanionPluginSettingType = Schema.Literals([
  "string",
  "secret",
  "text",
  "boolean",
  "number",
  "select",
  "file",
]);
export type CompanionPluginSettingType = typeof CompanionPluginSettingType.Type;

export const CompanionPluginSettingSpec = Schema.Struct({
  key: Str,
  type: CompanionPluginSettingType,
  label: Str,
  description: NullStr,
  default: CompanionScalar,
  options: list(Str),
  placeholder: NullStr,
  maxBytes: Int,
});
export type CompanionPluginSettingSpec = typeof CompanionPluginSettingSpec.Type;

/** Secrets and files only say whether they are set. */
export const CompanionStoredSecret = Schema.Struct({
  isSet: Bool,
  sizeBytes: optional(Int),
  updatedAt: optional(Str),
});

export const CompanionPluginSettingValue = Schema.Union([
  Str,
  Num,
  Bool,
  Schema.Null,
  CompanionStoredSecret,
]);
export type CompanionPluginSettingValue =
  typeof CompanionPluginSettingValue.Type;

export const CompanionUpdateKind = Schema.Literals([
  "major",
  "minor",
  "patch",
  "prerelease",
]);
export type CompanionUpdateKind = typeof CompanionUpdateKind.Type;

/** The newest release of a GitHub-linked plugin, when it is newer. */
export const CompanionPluginUpdate = Schema.Struct({
  latest: Str,
  tag: Str,
  name: NullStr,
  publishedAt: NullStr,
  notes: NullStr,
  url: Str,
  prerelease: Bool,
  kind: Schema.NullOr(CompanionUpdateKind),
});
export type CompanionPluginUpdate = typeof CompanionPluginUpdate.Type;

export const CompanionPluginSource = Schema.Literals([
  "github",
  "upload",
  "manual",
  "bundled",
]);
export type CompanionPluginSource = typeof CompanionPluginSource.Type;

export const CompanionPluginInputType = Schema.Literals([
  "string",
  "secret",
  "text",
  "boolean",
  "number",
  "select",
]);
export type CompanionPluginInputType = typeof CompanionPluginInputType.Type;

/** A field an action asks for (never stored, never a file). */
export const CompanionPluginInput = Schema.Struct({
  key: Str,
  type: CompanionPluginInputType,
  label: Str,
  description: NullStr,
  default: CompanionScalar,
  options: list(Str),
  placeholder: NullStr,
  /** Must not be sent empty. */
  required: Bool,
});
export type CompanionPluginInput = typeof CompanionPluginInput.Type;

/** Older servers send neither action inputs nor follow-ups. */
const noInputs = list(CompanionPluginInput).pipe(
  Schema.withDecodingDefaultKey(Effect.succeed([])),
);

export const CompanionPluginAction = Schema.Struct({
  id: Str,
  label: Str,
  description: NullStr,
  /** Fields to ask for before running it; empty for a plain button. */
  inputs: noInputs,
});
export type CompanionPluginAction = typeof CompanionPluginAction.Type;

export const CompanionPluginCapabilities = Schema.Struct({
  search: Bool,
  instantPreview: Bool,
  download: Bool,
  lookup: optional(list(Str)),
  feeds: optional(list(Str)),
  stations: optional(Bool),
});

export const CompanionSavedVersion = Schema.Struct({
  version: Str,
  savedAt: Str,
});

export const CompanionPluginBusy = Schema.Struct({
  calls: Int,
  runs: list(Schema.Struct({ id: Str, workflowName: Str })),
});

export const CompanionPlugin = Schema.Struct({
  id: Str,
  name: Str,
  version: NullStr,
  description: NullStr,
  homepage: NullStr,
  source: CompanionPluginSource,
  location: Schema.Literals(["bundled", "installed"]),
  repository: NullStr,
  installedTag: NullStr,
  sha256: NullStr,
  installedAt: NullStr,
  pinned: Bool,
  overridesBundled: Bool,
  removable: Bool,
  enabled: Bool,
  status: Schema.NullOr(CompanionProviderStatus),
  message: NullStr,
  capabilities: CompanionPluginCapabilities,
  requiresServices: list(Str),
  engines: Schema.Struct({ companion: NullStr }),
  settings: list(CompanionPluginSettingSpec),
  values: Schema.Record(Str, CompanionPluginSettingValue),
  actions: list(CompanionPluginAction),
  update: Schema.NullOr(CompanionPluginUpdate),
  updateError: NullStr,
  previousVersions: list(CompanionSavedVersion),
  busy: CompanionPluginBusy,
});
export type CompanionPlugin = typeof CompanionPlugin.Type;

/** An install, update or rollback: the plugin and what to tell the user. */
export const CompanionPluginInstall = Schema.Struct({
  ...CompanionPlugin.fields,
  warnings: list(Str),
});
export type CompanionPluginInstall = typeof CompanionPluginInstall.Type;

export const CompanionPluginLoadError = Schema.Struct({ dir: Str, error: Str });

export const CompanionAutoUpdate = Schema.Literals(["off", "patch", "minor"]);

export const CompanionPluginList = Schema.Struct({
  plugins: list(CompanionPlugin),
  errors: list(CompanionPluginLoadError),
  installAllowed: Bool,
  maxArchiveBytes: Int,
  updatesCheckedAt: NullStr,
  autoUpdate: CompanionAutoUpdate,
  githubToken: Bool,
});
export type CompanionPluginList = typeof CompanionPluginList.Type;

export const CompanionPluginRescan = Schema.Struct({
  changed: list(Str),
  plugins: list(CompanionPlugin),
  errors: list(CompanionPluginLoadError),
});

export const CompanionPluginRelease = Schema.Struct({
  tag: Str,
  version: Str,
  name: NullStr,
  publishedAt: NullStr,
  prerelease: Bool,
  notes: NullStr,
  url: Str,
  installed: Bool,
  /** `asset` for a packaged `.tar.gz`, `source` for GitHub's tarball. */
  archive: Schema.Literals(["asset", "source"]),
});
export type CompanionPluginRelease = typeof CompanionPluginRelease.Type;

/** A repository's releases, read before installing from it. */
export const CompanionGitHubReleases = Schema.Struct({
  /** `owner/name`. */
  repository: Str,
  /** The tag a release URL named, if one did. */
  tag: NullStr,
  /** The installed plugin linked to this repository, if any. */
  pluginId: NullStr,
  /** Newest first. */
  releases: list(CompanionPluginRelease),
  installAllowed: Bool,
});
export type CompanionGitHubReleases = typeof CompanionGitHubReleases.Type;

export const CompanionPluginVersions = Schema.Struct({
  id: Str,
  repository: NullStr,
  installed: Schema.Struct({ version: NullStr, tag: NullStr }),
  /** Newest first. */
  releases: list(CompanionPluginRelease),
  /** Kept on the server for rollback, newest first. */
  previous: list(
    Schema.Struct({
      version: Str,
      savedAt: Str,
      tag: NullStr,
      source: CompanionPluginSource,
    }),
  ),
  installAllowed: Bool,
});
export type CompanionPluginVersions = typeof CompanionPluginVersions.Type;

export const CompanionPendingUpdate = Schema.Struct({
  id: Str,
  name: Str,
  current: NullStr,
  pinned: Bool,
  update: CompanionPluginUpdate,
});

export const CompanionPluginUpdates = Schema.Struct({
  updates: list(CompanionPendingUpdate),
  errors: list(Schema.Struct({ id: Str, message: Str })),
  checkedAt: NullStr,
});
export type CompanionPluginUpdates = typeof CompanionPluginUpdates.Type;

export const CompanionUpdateOutcome = Schema.Struct({
  id: Str,
  ok: Bool,
  version: NullStr,
  error: Schema.NullOr(Schema.Struct({ code: Str, message: Str })),
});

export const CompanionUpdateAll = Schema.Struct({
  results: list(CompanionUpdateOutcome),
  ...CompanionPluginUpdates.fields,
});
export type CompanionUpdateAll = typeof CompanionUpdateAll.Type;

/** More fields an action asks for; send them back with `step`. */
export const CompanionActionNext = Schema.Struct({
  step: Str,
  message: Str,
  inputs: list(CompanionPluginInput),
});
export type CompanionActionNext = typeof CompanionActionNext.Type;

export const CompanionActionResult = Schema.Struct({
  ok: Bool,
  message: Str,
  next: Schema.NullOr(CompanionActionNext).pipe(
    Schema.withDecodingDefaultKey(Effect.succeed(null)),
  ),
});
export type CompanionActionResult = typeof CompanionActionResult.Type;

/** What an app sends to run an action: its fields, and a follow-up's step. */
export interface CompanionActionRequest {
  inputs?: Record<string, CompanionScalar>;
  step?: string;
}

export const CompanionRemoved = Schema.Struct({ removed: Bool });

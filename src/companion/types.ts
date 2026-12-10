/**
 * Companion Server API types, under the names the web app uses. They come
 * from `@aonsoku/core/companion-shared`, whose schemas decode every answer
 * (docs/architecture/companion-server.md, `/v1/*`).
 */
import type {
  CompanionArtifact,
  CompanionCommitResult,
  CompanionDiscoveryResult,
  CompanionDiscoveryType,
  CompanionDuplicatePolicy,
  CompanionFileMetadata,
  CompanionLibraryEntry,
  CompanionLibraryListing,
  CompanionLogLine,
  CompanionPluginSettingSpec,
  CompanionPluginSettingType,
  CompanionPluginSettingValue,
  CompanionRun,
  CompanionRunStep,
  CompanionScalar,
  CompanionSearchResponse,
  CompanionTrackMetadata,
  CompanionWorkflow,
  CompanionWorkflowInput,
} from "@aonsoku/core/companion-shared";

export {
  ACTIVE_RUN_STATUSES,
  type CompanionAdminSettings,
  type CompanionCapabilities,
  type CompanionPlugin,
  type CompanionPluginList,
  type CompanionPluginRelease,
  type CompanionPluginUpdate,
  type CompanionPluginUpdates,
  type CompanionPluginVersions,
  type CompanionProvider,
  type CompanionProviderStatus,
  type CompanionRunStatus as RunStatus,
  type CompanionServiceInfo,
  type CompanionSettingState,
  type CompanionSettingType,
  type CompanionStepStatus as StepStatus,
  type CompanionUpdateAll,
  type CompanionWorkflowContent,
  type CompanionWorkflowDocument,
  type CompanionWorkflowFile,
  type CompanionWorkflowFileList,
  type CompanionWorkflowProblem,
  type CompanionWorkflowSource,
  type CompanionWorkflowStepType,
  type CompanionWorkflowValidation,
} from "@aonsoku/core/companion-shared";

export type DiscoveryType = CompanionDiscoveryType;
export type DiscoveryResult = CompanionDiscoveryResult;
export type DiscoverySearchResponse = CompanionSearchResponse;
export type WorkflowInputSpec = CompanionWorkflowInput;
export type WorkflowSummary = CompanionWorkflow;
export type TrackMetadata = CompanionTrackMetadata;
export type RunArtifact = CompanionArtifact;
export type RunStep = CompanionRunStep;
export type WorkflowRun = CompanionRun;
export type RunLogLine = CompanionLogLine;
export type DuplicatePolicy = CompanionDuplicatePolicy;
export type CommitResult = CompanionCommitResult;
export type LibraryEntry = CompanionLibraryEntry;
export type LibraryListing = CompanionLibraryListing;
export type LibraryFileMetadata = CompanionFileMetadata;
export type CompanionSettingValue = CompanionScalar;
export type PluginSettingType = CompanionPluginSettingType;
export type PluginSettingSpec = CompanionPluginSettingSpec;
/** Secrets and files come back as `{ isSet }` only. */
export type PluginSettingView = CompanionPluginSettingValue;

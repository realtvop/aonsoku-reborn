import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { SessionScope } from "../session/session-scope.ts";
import { SubsonicService } from "../subsonic/subsonic-service.ts";
import {
  acquisitionRequest,
  CompanionAcquisition,
  CompanionAcquisitionList,
} from "./acquisition.ts";
import { findAddedSongs } from "./added-songs.ts";
import {
  type CompanionFileUpdate,
  clientFailure,
  companionApi,
} from "./api.ts";
import { CompanionService, companionError } from "./companion-service.ts";
import {
  CompanionArtifact,
  CompanionCapabilities,
  CompanionCommitResult,
  CompanionDiscoveryType,
  CompanionDuplicatePolicy,
  CompanionFileMetadata,
  CompanionFileUpdateResult,
  CompanionGitHubReleases,
  CompanionLibraryListing,
  CompanionLookupKind,
  CompanionMoveResult,
  CompanionPluginUpdates,
  CompanionPluginVersions,
  type CompanionScalar,
  CompanionScanResult,
  CompanionServiceInfo,
  CompanionStationRequest,
  CompanionTrashResult,
  CompanionUpdateAll,
  CompanionWorkflowFileList,
  CompanionWorkflowRemoved,
  CompanionWorkflowSource,
} from "./models.ts";
import {
  CompanionConnectionInfo,
  CompanionError,
  CompanionNativeActionResult,
  CompanionNativeAdminSettings,
  CompanionNativeExplore,
  CompanionNativeFeedPage,
  CompanionNativeItemPage,
  CompanionNativePlugin,
  CompanionNativePluginInstall,
  CompanionNativePluginList,
  CompanionNativePluginRescan,
  CompanionNativeRun,
  CompanionNativeRunList,
  CompanionNativeSearch,
  CompanionNativeStationNext,
  CompanionNativeStations,
  CompanionNativeWorkflowCheck,
  CompanionNativeWorkflowList,
  CompanionNativeWorkflowText,
  CompanionRunUpdate,
  parseJsonObject,
  toNativeActionResult,
  toNativeAdminSettings,
  toNativeExplore,
  toNativeFeedPage,
  toNativeItemPage,
  toNativePlugin,
  toNativeRun,
  toNativeSearch,
  toNativeStationNext,
  toNativeStations,
  toNativeWorkflow,
  toNativeWorkflowCheck,
  toNativeWorkflowText,
} from "./native.ts";

const error = CompanionError;
const Str = Schema.String;
const Bool = Schema.Boolean;
const NullStr = Schema.NullOr(Schema.String);
const runId = { runId: Str };
/**
 * A change that stops the plugin (turning it off, settings, a restart, a
 * removal): the server answers PLUGIN_BUSY while runs download through
 * it, and `force` goes ahead and stops those downloads.
 */
const pluginChange = { id: Str, force: Schema.optional(Bool) };

/**
 * `Companion.*`: the Companion Server for native hosts. The core makes the
 * requests through the HTTP port and keeps the token in secure storage; it
 * never returns the token. Media fields are server paths: the host turns
 * them into URLs with the token itself (see `credentialKey`).
 */
export const CompanionRpcs = RpcGroup.make(
  Rpc.make("Companion.connection", { success: CompanionConnectionInfo, error }),
  Rpc.make("Companion.setConnection", {
    /** A null token keeps the saved one; "" removes it. */
    payload: { url: Str, token: NullStr },
    success: CompanionConnectionInfo,
    error,
  }),
  Rpc.make("Companion.clearConnection", { error }),

  Rpc.make("Companion.capabilities", { success: CompanionCapabilities, error }),
  Rpc.make("Companion.services", {
    success: Schema.Array(CompanionServiceInfo),
    error,
  }),
  Rpc.make("Companion.warmupService", {
    payload: { serviceId: Str },
    success: CompanionServiceInfo,
    error,
  }),

  Rpc.make("Companion.search", {
    payload: {
      query: Str,
      type: CompanionDiscoveryType,
      providers: Schema.Array(Str),
      limit: Schema.optional(Schema.Int),
    },
    success: CompanionNativeSearch,
    error,
  }),

  Rpc.make("Companion.explore", {
    /** `refresh` skips the server's feed cache. */
    payload: { refresh: Schema.optional(Schema.Boolean) },
    success: CompanionNativeExplore,
    error,
  }),
  Rpc.make("Companion.feed", {
    /** A section's `more`, and the page size. */
    payload: {
      provider: Str,
      feed: Str,
      cursor: Str,
      limit: Schema.optional(Schema.Int),
    },
    success: CompanionNativeFeedPage,
    error,
  }),
  Rpc.make("Companion.item", {
    payload: { provider: Str, kind: CompanionLookupKind, externalId: Str },
    success: CompanionNativeItemPage,
    error,
  }),

  Rpc.make("Companion.stations", {
    /** `refresh` skips the server's cache. */
    payload: { refresh: Schema.optional(Schema.Boolean) },
    success: CompanionNativeStations,
    error,
  }),
  Rpc.make("Companion.stationNext", {
    payload: CompanionStationRequest.fields,
    success: CompanionNativeStationNext,
    error,
  }),

  /** Items being added to the library and the recent ones, newest first. */
  Rpc.make("Companion.acquisitions", {
    success: CompanionAcquisitionList,
    error,
  }),
  /**
   * Finds the library songs of added files the server cannot look up, with
   * the signed-in account, and answers with the list as it is then. It may
   * wait for a scan of some minutes.
   */
  Rpc.make("Companion.findAddedSongs", {
    success: CompanionAcquisitionList,
    error,
  }),
  Rpc.make("Companion.acquire", {
    /** Adds an item, or answers with what is already known of it. */
    payload: {
      provider: Str,
      externalId: Str,
      type: CompanionDiscoveryType,
      title: Str,
      artist: NullStr,
      album: NullStr,
      durationSec: Schema.NullOr(Schema.Finite),
    },
    success: CompanionAcquisition,
    error,
  }),
  Rpc.make("Companion.retryAcquisition", {
    payload: { id: Str },
    success: CompanionAcquisition,
    error,
  }),
  Rpc.make("Companion.cancelAcquisition", {
    payload: { id: Str },
    success: CompanionAcquisition,
    error,
  }),

  Rpc.make("Companion.workflows", {
    success: CompanionNativeWorkflowList,
    error,
  }),
  Rpc.make("Companion.triggerRun", {
    /** `inputsJson`: a JSON object of input values. */
    payload: { workflowId: Str, inputsJson: Str },
    success: CompanionNativeRun,
    error,
  }),
  Rpc.make("Companion.runs", {
    payload: {
      limit: Schema.optional(Schema.Int),
      cursor: Schema.optional(NullStr),
    },
    success: CompanionNativeRunList,
    error,
  }),
  Rpc.make("Companion.run", {
    payload: runId,
    success: CompanionNativeRun,
    error,
  }),
  Rpc.make("Companion.watchRun", {
    payload: runId,
    success: CompanionRunUpdate,
    error,
    stream: true,
  }),
  Rpc.make("Companion.cancelRun", {
    payload: runId,
    success: CompanionNativeRun,
    error,
  }),
  Rpc.make("Companion.retryRun", {
    payload: runId,
    success: CompanionNativeRun,
    error,
  }),
  Rpc.make("Companion.deleteRun", { payload: runId, error }),
  Rpc.make("Companion.commitRun", {
    payload: {
      runId: Str,
      /** Null imports every staged track. */
      artifactIds: Schema.NullOr(Schema.Array(Str)),
      onDuplicate: CompanionDuplicatePolicy,
    },
    success: CompanionCommitResult,
    error,
  }),
  Rpc.make("Companion.updateArtifact", {
    /** `metadataJson`: the changed tags; null clears one. */
    payload: { runId: Str, artifactId: Str, metadataJson: Str },
    success: CompanionArtifact,
    error,
  }),

  Rpc.make("Companion.libraryFiles", {
    payload: {
      path: Str,
      query: Schema.optional(NullStr),
      limit: Schema.optional(Schema.Int),
    },
    success: CompanionLibraryListing,
    error,
  }),
  Rpc.make("Companion.fileMetadata", {
    payload: { path: Str },
    success: CompanionFileMetadata,
    error,
  }),
  Rpc.make("Companion.updateFile", {
    /**
     * `changesJson`: `{ tags, lyrics?, lrc? }`. A key left out is kept;
     * null or "" clears it.
     */
    payload: { path: Str, changesJson: Str },
    success: CompanionFileUpdateResult,
    error,
  }),
  Rpc.make("Companion.moveFile", {
    payload: { from: Str, to: Str },
    success: CompanionMoveResult,
    error,
  }),
  Rpc.make("Companion.trashFile", {
    payload: { path: Str },
    success: CompanionTrashResult,
    error,
  }),
  Rpc.make("Companion.scanLibrary", { success: CompanionScanResult, error }),

  Rpc.make("Companion.adminSettings", {
    success: CompanionNativeAdminSettings,
    error,
  }),
  Rpc.make("Companion.saveSettings", {
    /** `valuesJson`: a JSON object of setting key → value. */
    payload: { valuesJson: Str },
    success: CompanionNativeAdminSettings,
    error,
  }),
  Rpc.make("Companion.reload", { payload: { force: Bool }, error }),

  /** Every preset and custom workflow file; the server re-reads them. */
  Rpc.make("Companion.adminWorkflows", {
    success: CompanionWorkflowFileList,
    error,
  }),
  Rpc.make("Companion.adminWorkflow", {
    payload: { source: CompanionWorkflowSource, file: Str },
    success: CompanionNativeWorkflowText,
    error,
  }),
  Rpc.make("Companion.validateWorkflow", {
    /** `file`: the custom file being edited, so its own id is not "taken". */
    payload: { yaml: Str, file: Schema.optional(NullStr) },
    success: CompanionNativeWorkflowCheck,
    error,
  }),
  Rpc.make("Companion.saveWorkflow", {
    /**
     * Creates or replaces a custom file with this exact text. `force` goes
     * ahead of queued or running runs of the workflow (`WORKFLOW_BUSY`).
     */
    payload: { file: Str, yaml: Str, force: Bool },
    success: CompanionNativeWorkflowText,
    error,
  }),
  Rpc.make("Companion.deleteWorkflow", {
    payload: { file: Str, force: Bool },
    success: CompanionWorkflowRemoved,
    error,
  }),

  Rpc.make("Companion.plugins", { success: CompanionNativePluginList, error }),
  Rpc.make("Companion.installPluginFromGitHub", {
    payload: {
      repo: Str,
      version: NullStr,
      prerelease: Bool,
      subdir: NullStr,
      replace: Bool,
      force: Bool,
    },
    success: CompanionNativePluginInstall,
    error,
  }),
  Rpc.make("Companion.installPluginArchive", {
    /** A `.tar.gz` the app copied into its temporary folder. */
    payload: { filePath: Str, fileName: Str, replace: Bool, force: Bool },
    success: CompanionNativePluginInstall,
    error,
  }),
  Rpc.make("Companion.rescanPlugins", {
    success: CompanionNativePluginRescan,
    error,
  }),
  Rpc.make("Companion.pluginUpdates", {
    payload: { refresh: Bool },
    success: CompanionPluginUpdates,
    error,
  }),
  Rpc.make("Companion.updateAllPlugins", {
    payload: { force: Bool },
    success: CompanionUpdateAll,
    error,
  }),
  Rpc.make("Companion.pluginVersions", {
    payload: { id: Str, refresh: Bool },
    success: CompanionPluginVersions,
    error,
  }),
  /** A repository's releases, read before installing from it. */
  Rpc.make("Companion.githubReleases", {
    payload: { repository: Str, refresh: Bool },
    success: CompanionGitHubReleases,
    error,
  }),
  Rpc.make("Companion.updatePlugin", {
    payload: { id: Str, version: NullStr, force: Bool },
    success: CompanionNativePluginInstall,
    error,
  }),
  Rpc.make("Companion.rollbackPlugin", {
    payload: { id: Str, version: Str, force: Bool },
    success: CompanionNativePluginInstall,
    error,
  }),
  Rpc.make("Companion.setPlugin", {
    payload: {
      ...pluginChange,
      enabled: Schema.optional(Bool),
      pinned: Schema.optional(Bool),
    },
    success: CompanionNativePlugin,
    error,
  }),
  Rpc.make("Companion.savePluginSettings", {
    /** `valuesJson`: a JSON object; file settings carry the file's text. */
    payload: { ...pluginChange, valuesJson: Str },
    success: CompanionNativePlugin,
    error,
  }),
  Rpc.make("Companion.restartPlugin", {
    payload: pluginChange,
    success: CompanionNativePlugin,
    error,
  }),
  Rpc.make("Companion.runPluginAction", {
    /**
     * `inputsJson`: a JSON object of the action's (or the follow-up's)
     * fields; `step`: the follow-up being answered.
     */
    payload: {
      id: Str,
      actionId: Str,
      inputsJson: Schema.optional(NullStr),
      step: Schema.optional(NullStr),
    },
    success: CompanionNativeActionResult,
    error,
  }),
  Rpc.make("Companion.removePlugin", { payload: pluginChange, error }),
);

/** Parses a JSON object a native screen sent as text. */
const object = (
  text: string,
  field: string,
): Effect.Effect<Record<string, unknown>, CompanionError> => {
  const value = parseJsonObject(text);
  return value
    ? Effect.succeed(value)
    : Effect.fail(
        companionError(
          clientFailure("INVALID_INPUT", `${field} must be a JSON object`),
        ),
      );
};

const toNativeInstall = <P extends Parameters<typeof toNativePlugin>[0]>(
  plugin: P & { warnings: readonly string[] },
) => ({ ...toNativePlugin(plugin), warnings: plugin.warnings });

export const CompanionRpcHandlers = CompanionRpcs.toLayer(
  Effect.gen(function* () {
    const companion = yield* CompanionService;
    const call = companion.request;
    const session = yield* SessionScope;
    const scanned = new Set<string>();
    return {
      "Companion.connection": () => companion.connection,
      "Companion.setConnection": ({ url, token }) =>
        companion.setConnection(url, token),
      "Companion.clearConnection": () => companion.clearConnection,

      "Companion.capabilities": () => call(companionApi.capabilities()),
      "Companion.services": () =>
        Effect.map(call(companionApi.services()), ({ services }) => services),
      "Companion.warmupService": ({ serviceId }) =>
        call(companionApi.warmupService(serviceId)),

      "Companion.search": (input) =>
        Effect.map(call(companionApi.search(input)), toNativeSearch),

      "Companion.explore": ({ refresh }) =>
        Effect.map(
          call(companionApi.explore(refresh ?? false)),
          toNativeExplore,
        ),
      "Companion.feed": ({ provider, feed, cursor, limit }) =>
        Effect.map(
          call(companionApi.feed({ provider, feed, cursor }, limit ?? 50)),
          toNativeFeedPage,
        ),
      "Companion.item": ({ provider, kind, externalId }) =>
        Effect.map(
          call(companionApi.item(provider, kind, externalId)),
          toNativeItemPage,
        ),

      "Companion.stations": ({ refresh }) =>
        Effect.map(
          call(companionApi.stations(refresh ?? false)),
          toNativeStations,
        ),
      "Companion.stationNext": (request) =>
        Effect.map(
          call(companionApi.stationNext(request)),
          toNativeStationNext,
        ),

      "Companion.acquisitions": () => call(companionApi.acquisitions()),
      "Companion.findAddedSongs": () =>
        findAddedSongs(
          {
            list: call(companionApi.acquisitions()),
            offer: (id, songs) => call(companionApi.offerSongs(id, songs)),
            search: (title) =>
              session.run(
                Effect.flatMap(SubsonicService, (client) =>
                  Effect.map(
                    client.search3({
                      query: title,
                      artistCount: 0,
                      albumCount: 0,
                      songCount: 100,
                    }),
                    ({ songs }) =>
                      songs.map((song) => ({
                        id: song.id,
                        title: song.title,
                        artist: song.artist,
                        album: song.album,
                        durationSec: song.duration,
                        sizeBytes: song.size,
                        suffix: song.suffix,
                      })),
                  ),
                ),
              ),
            startScan: session.run(
              Effect.flatMap(SubsonicService, (client) => client.startScan()),
            ),
            isScanning: session.run(
              Effect.flatMap(SubsonicService, (client) =>
                Effect.map(client.getScanStatus(), ({ scanning }) => scanning),
              ),
            ),
          },
          scanned,
        ),
      "Companion.acquire": (item) => {
        const request = acquisitionRequest(item);
        return request
          ? call(companionApi.acquire(request))
          : Effect.fail(
              companionError(
                clientFailure("INVALID_INPUT", `Cannot add a ${item.type}`),
              ),
            );
      },
      "Companion.retryAcquisition": ({ id }) =>
        call(companionApi.retryAcquisition(id)),
      "Companion.cancelAcquisition": ({ id }) =>
        call(companionApi.cancelAcquisition(id)),

      "Companion.workflows": () =>
        Effect.map(call(companionApi.workflows()), (list) => ({
          ...list,
          workflows: list.workflows.map(toNativeWorkflow),
        })),
      "Companion.triggerRun": ({ workflowId, inputsJson }) =>
        object(inputsJson, "inputsJson").pipe(
          Effect.flatMap((inputs) =>
            call(companionApi.triggerRun(workflowId, inputs)),
          ),
          Effect.map(toNativeRun),
        ),
      "Companion.runs": ({ limit, cursor }) =>
        Effect.map(call(companionApi.runs({ limit, cursor })), (list) => ({
          ...list,
          runs: list.runs.map(toNativeRun),
        })),
      "Companion.run": ({ runId }) =>
        Effect.map(call(companionApi.run(runId)), toNativeRun),
      "Companion.watchRun": ({ runId }) => companion.watchRun(runId),
      "Companion.cancelRun": ({ runId }) =>
        Effect.map(call(companionApi.cancelRun(runId)), toNativeRun),
      "Companion.retryRun": ({ runId }) =>
        Effect.map(call(companionApi.retryRun(runId)), toNativeRun),
      "Companion.deleteRun": ({ runId }) => call(companionApi.deleteRun(runId)),
      "Companion.commitRun": ({ runId, artifactIds, onDuplicate }) =>
        call(companionApi.commitRun(runId, { artifactIds, onDuplicate })),
      "Companion.updateArtifact": ({ runId, artifactId, metadataJson }) =>
        object(metadataJson, "metadataJson").pipe(
          Effect.flatMap((metadata) =>
            call(companionApi.updateArtifact(runId, artifactId, metadata)),
          ),
        ),

      "Companion.libraryFiles": ({ path, query, limit }) =>
        call(
          companionApi.libraryFiles({ path, query: query ?? undefined, limit }),
        ),
      "Companion.fileMetadata": ({ path }) =>
        call(companionApi.fileMetadata(path)),
      "Companion.updateFile": ({ path, changesJson }) =>
        object(changesJson, "changesJson").pipe(
          Effect.flatMap((changes) =>
            call(
              companionApi.updateFile({
                ...changes,
                path,
              } as CompanionFileUpdate),
            ),
          ),
        ),
      "Companion.moveFile": ({ from, to }) =>
        call(companionApi.moveFile(from, to)),
      "Companion.trashFile": ({ path }) => call(companionApi.trashFile(path)),
      "Companion.scanLibrary": () => call(companionApi.scanLibrary()),

      "Companion.adminSettings": () =>
        Effect.map(call(companionApi.adminSettings()), toNativeAdminSettings),
      "Companion.saveSettings": ({ valuesJson }) =>
        object(valuesJson, "valuesJson").pipe(
          Effect.flatMap((values) =>
            call(
              companionApi.saveSettings(
                values as Record<string, CompanionScalar>,
              ),
            ),
          ),
          Effect.map(toNativeAdminSettings),
        ),
      "Companion.reload": ({ force }) =>
        Effect.asVoid(call(companionApi.reload(force))),

      "Companion.adminWorkflows": () => call(companionApi.adminWorkflows()),
      "Companion.adminWorkflow": ({ source, file }) =>
        Effect.map(
          call(companionApi.adminWorkflow(source, file)),
          toNativeWorkflowText,
        ),
      "Companion.validateWorkflow": ({ yaml, file }) =>
        Effect.map(
          call(companionApi.validateWorkflow({ yaml }, file ?? null)),
          toNativeWorkflowCheck,
        ),
      "Companion.saveWorkflow": ({ file, yaml, force }) =>
        Effect.map(
          call(companionApi.saveWorkflow(file, { yaml }, force)),
          toNativeWorkflowText,
        ),
      "Companion.deleteWorkflow": ({ file, force }) =>
        call(companionApi.deleteWorkflow(file, force)),

      "Companion.plugins": () =>
        Effect.map(call(companionApi.plugins()), (list) => ({
          ...list,
          plugins: list.plugins.map(toNativePlugin),
        })),
      "Companion.installPluginFromGitHub": (input) =>
        Effect.map(
          call(companionApi.installFromGitHub(input)),
          toNativeInstall,
        ),
      "Companion.installPluginArchive": ({
        filePath,
        fileName,
        replace,
        force,
      }) =>
        Effect.map(
          companion.uploadFile(
            companionApi.installArchive({ replace, force }),
            {
              path: filePath,
              name: fileName,
              mimeType: "application/gzip",
            },
          ),
          toNativeInstall,
        ),
      "Companion.rescanPlugins": () =>
        Effect.map(call(companionApi.rescanPlugins()), (result) => ({
          ...result,
          plugins: result.plugins.map(toNativePlugin),
        })),
      "Companion.pluginUpdates": ({ refresh }) =>
        call(companionApi.pluginUpdates(refresh)),
      "Companion.updateAllPlugins": ({ force }) =>
        call(companionApi.updateAllPlugins(force)),
      "Companion.pluginVersions": ({ id, refresh }) =>
        call(companionApi.pluginVersions(id, refresh)),
      "Companion.githubReleases": ({ repository, refresh }) =>
        call(companionApi.githubReleases(repository, refresh)),
      "Companion.updatePlugin": ({ id, version, force }) =>
        Effect.map(
          call(companionApi.updatePlugin(id, { version, force })),
          toNativeInstall,
        ),
      "Companion.rollbackPlugin": ({ id, version, force }) =>
        Effect.map(
          call(companionApi.rollbackPlugin(id, version, force)),
          toNativeInstall,
        ),
      "Companion.setPlugin": ({ id, enabled, pinned, force }) =>
        Effect.map(
          call(companionApi.setPlugin(id, { enabled, pinned, force })),
          toNativePlugin,
        ),
      "Companion.savePluginSettings": ({ id, valuesJson, force }) =>
        object(valuesJson, "valuesJson").pipe(
          Effect.flatMap((values) =>
            call(companionApi.savePluginSettings(id, values, force)),
          ),
          Effect.map(toNativePlugin),
        ),
      "Companion.restartPlugin": ({ id, force }) =>
        Effect.map(call(companionApi.restartPlugin(id, force)), toNativePlugin),
      "Companion.runPluginAction": ({ id, actionId, inputsJson, step }) =>
        (inputsJson
          ? object(inputsJson, "inputsJson")
          : Effect.succeed({} as Record<string, unknown>)
        ).pipe(
          Effect.flatMap((inputs) =>
            call(
              companionApi.runPluginAction(id, actionId, {
                inputs: inputs as Record<string, CompanionScalar>,
                ...(step ? { step } : {}),
              }),
            ),
          ),
          Effect.map(toNativeActionResult),
        ),
      "Companion.removePlugin": ({ id, force }) =>
        Effect.asVoid(call(companionApi.removePlugin(id, force))),
    };
  }),
);

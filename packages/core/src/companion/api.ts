import { Option, Schema } from "effect";
import {
  CompanionAcquisition,
  CompanionAcquisitionList,
  type CompanionAcquisitionRequest,
  type CompanionOfferedSong,
} from "./acquisition.ts";
import {
  type CompanionActionRequest,
  CompanionActionResult,
  CompanionAdminSettings,
  CompanionArtifact,
  CompanionCapabilities,
  CompanionCommitResult,
  type CompanionDiscoveryType,
  type CompanionDuplicatePolicy,
  CompanionErrorBody,
  CompanionExplore,
  CompanionFeedPage,
  CompanionFileMetadata,
  CompanionFileUpdateResult,
  CompanionGitHubReleases,
  CompanionItemPage,
  CompanionLibraryListing,
  CompanionLibraryPage,
  type CompanionLookupKind,
  CompanionMoveResult,
  CompanionPlugin,
  CompanionPluginInstall,
  CompanionPluginList,
  CompanionPluginRescan,
  CompanionPluginUpdates,
  CompanionPluginVersions,
  CompanionReloadResult,
  CompanionRemoved,
  CompanionRun,
  CompanionRunList,
  type CompanionScalar,
  CompanionScanResult,
  CompanionSearchResponse,
  type CompanionSectionMore,
  CompanionServiceInfo,
  CompanionServiceList,
  CompanionStationNext,
  type CompanionStationRequest,
  CompanionStations,
  type CompanionTrackMetadata,
  CompanionTrashResult,
  CompanionUpdateAll,
  CompanionWorkflowDocument,
  CompanionWorkflowFileList,
  CompanionWorkflowList,
  CompanionWorkflowRemoved,
  type CompanionWorkflowSource,
  CompanionWorkflowValidation,
} from "./models.ts";

/**
 * Requests of the Companion Server API, as plain descriptions. Each
 * platform runs them with its own transport (`fetch` on the web, the core's
 * HTTP port on native) and reads the answer with `readCompanionResponse`,
 * so URL building, decoding and error mapping exist once.
 */

export type CompanionMethod = "GET" | "POST" | "PATCH" | "PUT" | "DELETE";

export interface CompanionRequest<A> {
  readonly method: CompanionMethod;
  /** Path and query, starting with `/v1/`. */
  readonly path: string;
  /** A JSON body. */
  readonly body?: unknown;
  /** A multipart upload of one file, field `file`; the caller sends it. */
  readonly upload?: true;
  /** Decodes the answer; null when the answer has no body. */
  readonly response: Schema.ConstraintDecoder<A> | null;
  readonly idempotent: boolean;
  readonly timeoutMs: number;
}

export interface CompanionConnection {
  /** Normalized base URL, without a trailing slash. */
  readonly url: string;
  readonly token: string;
}

/** What went wrong, from the server's error body or the client itself. */
export interface CompanionFailure {
  /** The HTTP status; 0 when no answer arrived. */
  readonly status: number;
  readonly code: string;
  readonly message: string;
  readonly details: Readonly<Record<string, unknown>>;
}

/** Codes the clients add to the server's own (see companion-server.md). */
export const CompanionClientCode = {
  notConfigured: "NOT_CONFIGURED",
  network: "NETWORK",
  timeout: "TIMEOUT",
  invalidResponse: "INVALID_RESPONSE",
  unsupported: "UNSUPPORTED",
  storage: "STORAGE",
} as const;

export class CompanionRequestError extends Error implements CompanionFailure {
  readonly status: number;
  readonly code: string;
  readonly details: Readonly<Record<string, unknown>>;

  constructor(failure: CompanionFailure) {
    super(failure.message);
    this.name = "CompanionRequestError";
    this.status = failure.status;
    this.code = failure.code;
    this.details = failure.details;
  }
}

export function clientFailure(
  code: string,
  message: string,
  details: Record<string, unknown> = {},
): CompanionFailure {
  return { status: 0, code, message, details };
}

const DEFAULT_TIMEOUT = 30_000;
const LONG_TIMEOUT = 5 * 60_000;

const enc = encodeURIComponent;

// The native hosts run this in QuickJS, which has encodeURIComponent but no
// URL or URLSearchParams globals. Spaces become "+", as in a form.
function query(params: Record<string, string | number | boolean | null>) {
  const form = (text: string) => enc(text).replaceAll("%20", "+");
  const fields = Object.entries(params)
    .filter(([, value]) => value !== null && value !== "")
    .map(([key, value]) => `${form(key)}=${form(String(value))}`);
  return fields.length ? `?${fields.join("&")}` : "";
}

const get = <A>(
  path: string,
  response: Schema.ConstraintDecoder<A>,
  timeoutMs = DEFAULT_TIMEOUT,
): CompanionRequest<A> => ({
  method: "GET",
  path,
  response,
  idempotent: true,
  timeoutMs,
});

const send = <A>(
  method: CompanionMethod,
  path: string,
  body: unknown,
  response: Schema.ConstraintDecoder<A> | null,
  timeoutMs = DEFAULT_TIMEOUT,
): CompanionRequest<A> => ({
  method,
  path,
  body,
  response,
  idempotent: method === "PUT" || method === "DELETE",
  timeoutMs,
});

const plugin = (id: string) => `/v1/admin/plugins/${enc(id)}`;
const workflowFile = (source: CompanionWorkflowSource, file: string) =>
  `/v1/admin/workflows/${source}/${enc(file)}`;

/**
 * A workflow as YAML text (kept as written, comments included) or as the
 * parsed document (written back as canonical YAML).
 */
export type CompanionWorkflowContent =
  | { readonly yaml: string }
  | { readonly document: unknown };

export interface CompanionSearchInput {
  readonly query: string;
  readonly type: CompanionDiscoveryType;
  /** Empty for every provider. */
  readonly providers: readonly string[];
  readonly limit?: number;
}

export interface CompanionGitHubInstall {
  /** `owner/name` or a github.com URL. */
  readonly repo: string;
  /** A tag or version; null for the latest release. */
  readonly version?: string | null;
  readonly prerelease?: boolean;
  /** The plugin's folder inside a monorepo release. */
  readonly subdir?: string | null;
  readonly replace?: boolean;
  /** Go ahead although runs use the plugin. */
  readonly force?: boolean;
}

export interface CompanionFileUpdate {
  readonly path: string;
  readonly tags: CompanionTrackMetadata;
  readonly lyrics?: string | null;
  readonly lrc?: string | null;
}

export const companionApi = {
  capabilities: () => get("/v1/capabilities", CompanionCapabilities),
  services: () => get("/v1/services", CompanionServiceList),
  warmupService: (serviceId: string) =>
    send(
      "POST",
      `/v1/services/${enc(serviceId)}/warmup`,
      undefined,
      CompanionServiceInfo,
      60_000,
    ),

  search: (input: CompanionSearchInput) =>
    get(
      `/v1/discovery/search${query({
        q: input.query,
        type: input.type,
        providers: input.providers.join(","),
        limit: input.limit ?? 20,
      })}`,
      CompanionSearchResponse,
      60_000,
    ),

  /** Explore's landing; `refresh` skips the server's feed cache. */
  explore: (refresh = false) =>
    get(
      `/v1/discovery/explore${query({ refresh: refresh ? 1 : null })}`,
      CompanionExplore,
      60_000,
    ),
  /** One page of a section's See all, from its `more`. */
  feed: (more: CompanionSectionMore, limit = 50) =>
    get(
      `/v1/discovery/feeds/${enc(more.provider)}/${enc(more.feed)}${query({
        cursor: more.cursor,
        limit,
      })}`,
      CompanionFeedPage,
      60_000,
    ),
  item: (provider: string, kind: CompanionLookupKind, externalId: string) =>
    get(
      `/v1/discovery/items/${enc(provider)}/${enc(kind)}/${enc(externalId)}`,
      CompanionItemPage,
      60_000,
    ),

  /**
   * The source's page of an artist or album of the library, by its Navidrome
   * ID, from `provider` when that one has it.
   */
  libraryPage: (
    kind: "artist" | "album",
    id: string,
    provider: string | null = null,
  ) =>
    get(
      `/v1/discovery/library/${kind}/${enc(id)}${query({ provider })}`,
      CompanionLibraryPage,
      60_000,
    ),

  /** Every provider's stations; `refresh` skips the server's cache. */
  stations: (refresh = false) =>
    get(
      `/v1/discovery/stations${query({ refresh: refresh ? 1 : null })}`,
      CompanionStations,
      60_000,
    ),
  /** The next tracks of a provider station. */
  stationNext: (request: CompanionStationRequest) =>
    send(
      "POST",
      "/v1/discovery/stations/next",
      {
        station: request.station,
        sessionId: request.sessionId ?? null,
        history: request.history ?? [],
        feedback: request.feedback ?? [],
        exclude: request.exclude ?? [],
        ...(request.limit ? { limit: request.limit } : {}),
      },
      CompanionStationNext,
      60_000,
    ),

  /** Items being added to the library and the recent ones, newest first. */
  acquisitions: () => get("/v1/acquisitions", CompanionAcquisitionList),
  /** Adds an item, or answers with what is already known of it. */
  acquire: (request: CompanionAcquisitionRequest) =>
    send("POST", "/v1/acquisitions", request, CompanionAcquisition),
  retryAcquisition: (id: string) =>
    send(
      "POST",
      `/v1/acquisitions/${enc(id)}/retry`,
      undefined,
      CompanionAcquisition,
    ),
  /** Library songs that may be the files of an acquisition. */
  offerSongs: (id: string, songs: readonly CompanionOfferedSong[]) =>
    send(
      "POST",
      `/v1/acquisitions/${enc(id)}/songs`,
      { songs },
      CompanionAcquisition,
    ),
  cancelAcquisition: (id: string) =>
    send(
      "DELETE",
      `/v1/acquisitions/${enc(id)}`,
      undefined,
      CompanionAcquisition,
    ),

  workflows: () => get("/v1/workflows", CompanionWorkflowList),
  triggerRun: (workflowId: string, inputs: Record<string, unknown>) =>
    send(
      "POST",
      `/v1/workflows/${enc(workflowId)}/runs`,
      { inputs },
      CompanionRun,
    ),
  runs: (input: { limit?: number; cursor?: string | null } = {}) =>
    get(
      `/v1/runs${query({ limit: input.limit ?? 50, cursor: input.cursor ?? null })}`,
      CompanionRunList,
    ),
  run: (runId: string) => get(`/v1/runs/${enc(runId)}`, CompanionRun),
  cancelRun: (runId: string) =>
    send("POST", `/v1/runs/${enc(runId)}/cancel`, undefined, CompanionRun),
  retryRun: (runId: string) =>
    send("POST", `/v1/runs/${enc(runId)}/retry`, undefined, CompanionRun),
  deleteRun: (runId: string) =>
    send<void>("DELETE", `/v1/runs/${enc(runId)}`, undefined, null),
  commitRun: (
    runId: string,
    input: {
      artifactIds: readonly string[] | null;
      onDuplicate: CompanionDuplicatePolicy;
    },
  ) =>
    send(
      "POST",
      `/v1/runs/${enc(runId)}/commit`,
      input,
      CompanionCommitResult,
      LONG_TIMEOUT,
    ),
  updateArtifact: (
    runId: string,
    artifactId: string,
    metadata: CompanionTrackMetadata,
  ) =>
    send(
      "PATCH",
      `/v1/runs/${enc(runId)}/artifacts/${enc(artifactId)}/metadata`,
      metadata,
      CompanionArtifact,
      60_000,
    ),

  libraryFiles: (input: { path: string; query?: string; limit?: number }) =>
    get(
      `/v1/library/files${query({
        path: input.path,
        q: input.query ?? null,
        limit: input.limit ?? 500,
      })}`,
      CompanionLibraryListing,
    ),
  fileMetadata: (path: string) =>
    get(
      `/v1/library/files/metadata${query({ path })}`,
      CompanionFileMetadata,
      60_000,
    ),
  updateFile: (input: CompanionFileUpdate) =>
    send(
      "PATCH",
      "/v1/library/files/metadata",
      input,
      CompanionFileUpdateResult,
      60_000,
    ),
  moveFile: (from: string, to: string) =>
    send("POST", "/v1/library/files/move", { from, to }, CompanionMoveResult),
  trashFile: (path: string) =>
    send(
      "DELETE",
      `/v1/library/files${query({ path })}`,
      undefined,
      CompanionTrashResult,
    ),
  scanLibrary: () =>
    send("POST", "/v1/library/scan", undefined, CompanionScanResult),

  adminSettings: () => get("/v1/admin/settings", CompanionAdminSettings),
  saveSettings: (values: Record<string, CompanionScalar>) =>
    send("PATCH", "/v1/admin/settings", { values }, CompanionAdminSettings),
  /** Answers at once; the server rebuilds itself right after. */
  reload: (force: boolean) =>
    send("POST", "/v1/admin/reload", { force }, CompanionReloadResult),

  /** Every preset and custom workflow file; re-reads the folders. */
  adminWorkflows: () => get("/v1/admin/workflows", CompanionWorkflowFileList),
  adminWorkflow: (source: CompanionWorkflowSource, file: string) =>
    get(workflowFile(source, file), CompanionWorkflowDocument),
  /**
   * Checks a workflow without saving it and converts it: YAML in, the
   * document out, or a document in, canonical YAML out. `file` names the
   * custom file being edited, so its own id is not reported as taken.
   */
  validateWorkflow: (
    content: CompanionWorkflowContent,
    file: string | null = null,
  ) =>
    send(
      "POST",
      "/v1/admin/workflows/validate",
      { ...content, file },
      CompanionWorkflowValidation,
    ),
  /**
   * Creates or replaces a custom file. `force` goes ahead although queued
   * or running runs use the workflow (`WORKFLOW_BUSY`); they keep the
   * version they started with.
   */
  saveWorkflow: (
    file: string,
    content: CompanionWorkflowContent,
    force = false,
  ) =>
    send(
      "PUT",
      workflowFile("custom", file),
      { ...content, force },
      CompanionWorkflowDocument,
    ),
  deleteWorkflow: (file: string, force = false) =>
    send(
      "DELETE",
      `${workflowFile("custom", file)}${query({ force: force || null })}`,
      undefined,
      CompanionWorkflowRemoved,
    ),

  plugins: () => get("/v1/admin/plugins", CompanionPluginList),
  /** A repository's releases, before installing from it. */
  githubReleases: (repo: string, refresh = false) =>
    get(
      `/v1/admin/plugins/github/releases${query({
        repo,
        refresh: refresh || null,
      })}`,
      CompanionGitHubReleases,
      60_000,
    ),
  installFromGitHub: (input: CompanionGitHubInstall) =>
    send(
      "POST",
      "/v1/admin/plugins/github",
      {
        repo: input.repo,
        version: input.version ?? null,
        prerelease: input.prerelease ?? false,
        subdir: input.subdir ?? null,
        replace: input.replace ?? false,
        force: input.force ?? false,
      },
      CompanionPluginInstall,
      LONG_TIMEOUT,
    ),
  /** The archive goes as the multipart field `file`. */
  installArchive: (input: { replace?: boolean; force?: boolean } = {}) =>
    ({
      ...send(
        "POST",
        `/v1/admin/plugins${query({
          replace: input.replace === true || null,
          force: input.force === true || null,
        })}`,
        undefined,
        CompanionPluginInstall,
        LONG_TIMEOUT,
      ),
      upload: true,
    }) as CompanionRequest<CompanionPluginInstall>,
  rescanPlugins: () =>
    send("POST", "/v1/admin/plugins/rescan", undefined, CompanionPluginRescan),
  pluginUpdates: (refresh: boolean) =>
    get(
      `/v1/admin/plugins/updates${query({ refresh: refresh || null })}`,
      CompanionPluginUpdates,
      60_000,
    ),
  updateAllPlugins: (force = false) =>
    send(
      "POST",
      "/v1/admin/plugins/updates",
      { force },
      CompanionUpdateAll,
      LONG_TIMEOUT,
    ),
  pluginVersions: (id: string, refresh = false) =>
    get(
      `${plugin(id)}/versions${query({ refresh: refresh || null })}`,
      CompanionPluginVersions,
      60_000,
    ),
  /** The latest release, or a chosen tag or version. */
  updatePlugin: (
    id: string,
    input: { version?: string | null; force?: boolean } = {},
  ) =>
    send(
      "POST",
      `${plugin(id)}/update`,
      { version: input.version ?? null, force: input.force ?? false },
      CompanionPluginInstall,
      LONG_TIMEOUT,
    ),
  rollbackPlugin: (id: string, version: string, force = false) =>
    send(
      "POST",
      `${plugin(id)}/rollback`,
      { version, force },
      CompanionPluginInstall,
      LONG_TIMEOUT,
    ),
  /**
   * Turning a plugin off, saving its settings, restarting and removing it
   * stop its process: while runs download through it the server answers
   * PLUGIN_BUSY, and `force` goes ahead and stops those downloads.
   */
  setPlugin: (
    id: string,
    input: { enabled?: boolean; pinned?: boolean; force?: boolean },
  ) =>
    send(
      "PATCH",
      plugin(id),
      {
        enabled: input.enabled,
        pinned: input.pinned,
        force: input.force === true || undefined,
      },
      CompanionPlugin,
      60_000,
    ),
  savePluginSettings: (
    id: string,
    values: Record<string, unknown>,
    force = false,
  ) =>
    send(
      "PUT",
      `${plugin(id)}/settings`,
      { values, force: force || undefined },
      CompanionPlugin,
      60_000,
    ),
  restartPlugin: (id: string, force = false) =>
    send(
      "POST",
      `${plugin(id)}/restart`,
      force ? { force } : undefined,
      CompanionPlugin,
      60_000,
    ),
  runPluginAction: (
    id: string,
    actionId: string,
    request: CompanionActionRequest = {},
  ) =>
    send(
      "POST",
      `${plugin(id)}/actions/${enc(actionId)}`,
      request,
      CompanionActionResult,
      LONG_TIMEOUT,
    ),
  removePlugin: (id: string, force = false) =>
    send(
      "DELETE",
      `${plugin(id)}${query({ force: force || null })}`,
      undefined,
      CompanionRemoved,
      60_000,
    ),
};

// --- Media and event paths ------------------------------------------------

/**
 * Media and event paths. Players and image views cannot send headers, so
 * the platform adds the token as `?token=` (`companionMediaUrl`), and only
 * for this server's own origin. The token-free paths are what the main
 * queue holds: a preview song's ID and cover art ID carry the media and
 * artwork path (`preview-song.ts`). A URL with the token exists only where
 * something loads it (the player loading or preloading a preview, a cover
 * loader, the Companion screens): never in queue state, IDs, logs,
 * persisted state, coordination or system media.
 */
export const companionPaths = {
  /**
   * `page` is the item's web page: the server ignores it, and a queued song
   * keeps it in its ID for "Open in <source>" (`companionPreviewWebPage`).
   */
  preview: (provider: string, externalId: string, page?: string | null) =>
    `/v1/discovery/preview${query({
      provider,
      externalId,
      page: page && /^https?:\/\//i.test(page) ? page : null,
    })}`,
  runEvents: (runId: string) => `/v1/runs/${enc(runId)}/events`,
  runEventsSocket: (runId: string) => `/v1/runs/${enc(runId)}/events/ws`,
};

/** `http://host:4545/` or `host:4545` → `http://host:4545`; "" if unusable. */
export function normalizeCompanionUrl(raw: string): string {
  const trimmed = raw.trim().replace(/\/+$/, "");
  if (!trimmed) return "";
  const withScheme = /^https?:\/\//i.test(trimmed)
    ? trimmed
    : `http://${trimmed}`;
  // Parsed by hand: QuickJS has no URL global. A query, fragment or user
  // info is refused, as is anything that is not host[:port][/path].
  const parts = /^(https?):\/\/([^/?#@\s]+)([^?#@\s]*)$/i.exec(withScheme);
  if (!parts) return "";
  const [, scheme, authority, path] = parts;
  const hostPort = /^(\[[0-9a-f:.]+\]|[^:[\]]+)(?::(\d{1,5}))?$/i.exec(
    authority,
  );
  if (!hostPort) return "";
  const protocol = scheme.toLowerCase();
  const port = hostPort[2] === undefined ? null : Number(hostPort[2]);
  if (port !== null && port > 65535) return "";
  const defaultPort = protocol === "https" ? 443 : 80;
  const portText = port === null || port === defaultPort ? "" : `:${port}`;
  return `${protocol}://${hostPort[1].toLowerCase()}${portText}${path}`.replace(
    /\/+$/,
    "",
  );
}

export function companionUrl(base: string, path: string): string {
  return `${base}${path}`;
}

/** The WebSocket URL for a path, e.g. the run events socket. */
export function companionSocketUrl(base: string, path: string): string {
  return `${base.replace(/^http/i, "ws")}${path}`;
}

/**
 * A playable URL for a media path the server returned. The token is added
 * only to this server's own paths; anything else comes back unchanged.
 * Needs the `URL` global, which QuickJS lacks: the native core builds the
 * same URL by hand when it loads a preview (`companionPreviewStreamUrl` in
 * `companion-service.ts`).
 */
export function companionMediaUrl(
  connection: CompanionConnection,
  path: string,
): string {
  const base = new URL(`${connection.url}/`);
  const url = new URL(path, base);
  if (url.origin !== base.origin) return url.toString();
  if (connection.token) url.searchParams.set("token", connection.token);
  return url.toString();
}

// --- Running a request ----------------------------------------------------

/** Headers and body for a JSON request (uploads build their own body). */
export function companionHeaders(
  connection: CompanionConnection,
  request: CompanionRequest<unknown>,
): Record<string, string> {
  const headers: Record<string, string> = { Accept: "application/json" };
  if (connection.token) headers.Authorization = `Bearer ${connection.token}`;
  if (request.body !== undefined) headers["Content-Type"] = "application/json";
  return headers;
}

export function companionBody(
  request: CompanionRequest<unknown>,
): string | null {
  return request.body === undefined ? null : JSON.stringify(request.body);
}

function parse(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

/** Maps a failed answer to the server's `{ error }` or a generic failure. */
export function companionFailure(
  status: number,
  text: string,
): CompanionFailure {
  const body = Option.getOrUndefined(
    Schema.decodeUnknownOption(CompanionErrorBody)(parse(text)),
  );
  if (body) {
    return {
      status,
      code: body.error.code,
      message: body.error.message,
      details: body.error.details ?? {},
    };
  }
  return {
    status,
    code: `HTTP_${status}`,
    message: status === 0 ? "No answer" : `HTTP ${status}`,
    details: {},
  };
}

export type CompanionResult<A> =
  | { readonly ok: true; readonly value: A }
  | { readonly ok: false; readonly failure: CompanionFailure };

/** Reads an answer: the decoded value, or what went wrong. */
export function readCompanionResponse<A>(
  request: CompanionRequest<A>,
  status: number,
  text: string,
): CompanionResult<A> {
  if (status < 200 || status >= 300) {
    return { ok: false, failure: companionFailure(status, text) };
  }
  if (request.response === null) {
    return { ok: true, value: undefined as A };
  }
  const value = Schema.decodeUnknownOption(request.response)(parse(text));
  return Option.isSome(value)
    ? { ok: true, value: value.value }
    : {
        ok: false,
        failure: {
          status,
          code: CompanionClientCode.invalidResponse,
          message: `Unexpected answer from ${request.path.split("?")[0]}`,
          details: {},
        },
      };
}

/** Runs a request with `fetch`; throws `CompanionRequestError`. */
export async function fetchCompanion<A>(
  connection: CompanionConnection,
  request: CompanionRequest<A>,
  options: {
    fetch?: typeof fetch;
    /** The file for an upload request. */
    file?: Blob & { name?: string };
    signal?: AbortSignal;
  } = {},
): Promise<A> {
  if (!connection.url) {
    throw new CompanionRequestError(
      clientFailure(
        CompanionClientCode.notConfigured,
        "Companion is not set up",
      ),
    );
  }
  const headers = companionHeaders(connection, request);
  let body: BodyInit | null = companionBody(request);
  if (request.upload) {
    if (!options.file) throw new TypeError("This request needs a file");
    const form = new FormData();
    form.set("file", options.file, options.file.name ?? "plugin.tar.gz");
    body = form;
  }
  const timeout = AbortSignal.timeout(request.timeoutMs);
  // AbortSignal.any is missing before Safari 17.4; the caller's signal wins.
  const signal = !options.signal
    ? timeout
    : typeof AbortSignal.any === "function"
      ? AbortSignal.any([options.signal, timeout])
      : options.signal;
  let response: Response;
  try {
    response = await (options.fetch ?? fetch)(
      companionUrl(connection.url, request.path),
      { method: request.method, headers, body, signal },
    );
  } catch (error) {
    const timedOut = timeout.aborted && !options.signal?.aborted;
    throw new CompanionRequestError(
      clientFailure(
        timedOut ? CompanionClientCode.timeout : CompanionClientCode.network,
        error instanceof Error ? error.message : String(error),
      ),
    );
  }
  const result = readCompanionResponse(
    request,
    response.status,
    await response.text(),
  );
  if (!result.ok) throw new CompanionRequestError(result.failure);
  return result.value;
}

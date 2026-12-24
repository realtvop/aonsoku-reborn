import {
  acquisitionKey,
  type CompanionDuplicatePolicy,
  type CompanionFileUpdate,
  type CompanionGitHubInstall,
  type CompanionLookupKind,
  type CompanionScalar,
  type CompanionSectionMore,
  type CompanionTrackMetadata,
  type CompanionWorkflowContent,
  type CompanionWorkflowDocument,
  type CompanionWorkflowFileList,
  type CompanionWorkflowSource,
  canAcquire,
  companionApi,
  isActiveAcquisition,
  isActiveRun,
} from "@aonsoku/core/companion-shared";
import {
  keepPreviousData,
  useInfiniteQuery,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import { companionFetch } from "@/companion/client";
import type { DiscoveryType } from "@/companion/types";
import { useWatchedRuns } from "@/companion/watched-runs";
import { useIsOnline } from "@/store/cache.store";
import {
  useCompanionConnection,
  useCompanionStore,
} from "@/store/companion.store";

/** Every Companion query key starts with the connection it belongs to. */
export function useCompanionKey() {
  const { url, token } = useCompanionConnection();
  return { url, token, base: ["companion", url, token] as const };
}

export function useCompanionCapabilities() {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "capabilities"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.capabilities(), { signal }),
    enabled: Boolean(url),
    staleTime: 60_000,
    retry: 1,
  });
}

/** Ready when a server is configured and accepts this device's token. */
export function useCompanionReady() {
  const { url } = useCompanionKey();
  const { data } = useCompanionCapabilities();
  const authenticated = data?.auth.authenticated !== false;
  return {
    configured: Boolean(url),
    ready: Boolean(url && data && authenticated),
    capabilities: data,
  };
}

export function useCompanionServices(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "services"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.services(), { signal }),
    enabled: Boolean(url) && enabled,
    refetchInterval: 15_000,
  });
}

export function useDiscoverySearch(
  params: {
    query: string;
    providers: string[];
    type: DiscoveryType;
    limit?: number;
  },
  enabled = true,
) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "search", params],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.search(params), { signal }),
    enabled: Boolean(url) && enabled && params.query.trim().length > 0,
    staleTime: 5 * 60_000,
    placeholderData: keepPreviousData,
  });
}

/** Whether the server adds to the library; older ones cannot. */
export function useCanAcquire(): boolean {
  const { url } = useCompanionKey();
  const { data } = useCompanionCapabilities();
  return Boolean(url) && canAcquire(data);
}

const acquisitionsQuery = (base: readonly unknown[], enabled: boolean) => ({
  queryKey: [...base, "acquisitions"],
  queryFn: ({ signal }: { signal: AbortSignal }) =>
    companionFetch(companionApi.acquisitions(), { signal }),
  enabled,
  staleTime: 30_000,
});

/** Items being added to the library; polled only while one is. */
export function useCompanionAcquisitions() {
  const { base } = useCompanionKey();
  return useQuery({
    ...acquisitionsQuery(base, useCanAcquire()),
    refetchInterval: (query) =>
      query.state.data?.acquisitions.some((item) =>
        isActiveAcquisition(item.state),
      )
        ? 2000
        : false,
    refetchIntervalInBackground: true,
  });
}

/** The request that adds this item, if there is one. */
export function useCompanionAcquisition(item: {
  provider: string;
  externalId: string;
  type: string;
}) {
  const { base } = useCompanionKey();
  const key = acquisitionKey(item);
  return useQuery({
    ...acquisitionsQuery(base, useCanAcquire()),
    select: ({ acquisitions }) =>
      acquisitions.find((entry) => acquisitionKey(entry) === key) ?? null,
  }).data;
}

/** Every provider's stations, for Explore's Stations shelf. */
export function useCompanionStations(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "stations"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.stations(), { signal }),
    enabled: Boolean(url) && enabled,
    staleTime: 15 * 60_000,
  });
}

/** Explore's landing, kept a while so clearing a search shows it at once. */
export function useCompanionExplore(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "explore"],
    queryFn: ({ signal }) => companionFetch(companionApi.explore(), { signal }),
    enabled: Boolean(url) && enabled,
    staleTime: 15 * 60_000,
  });
}

/** A section's See all, page by page from its `more`. */
export function useCompanionFeed(more: CompanionSectionMore) {
  const { url, base } = useCompanionKey();
  return useInfiniteQuery({
    queryKey: [...base, "feed", more],
    initialPageParam: more.cursor,
    queryFn: ({ pageParam, signal }) =>
      companionFetch(companionApi.feed({ ...more, cursor: pageParam }), {
        signal,
      }),
    getNextPageParam: (page) => page.nextCursor ?? undefined,
    enabled: Boolean(url),
    staleTime: 15 * 60_000,
  });
}

/** A provider's album, artist or playlist page. */
export function useCompanionItem(
  provider: string,
  kind: CompanionLookupKind,
  externalId: string,
) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "item", provider, kind, externalId],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.item(provider, kind, externalId), {
        signal,
      }),
    enabled: Boolean(url),
    staleTime: 15 * 60_000,
  });
}

/**
 * What a source adds to the library's page of an artist or album. Undefined
 * while it loads, and null when nothing does: turned off, offline, unknown
 * to the sources or failed. The page is then the library's alone.
 */
export function useCompanionLibraryPage(kind: "artist" | "album", id: string) {
  const { base } = useCompanionKey();
  const { ready, capabilities } = useCompanionReady();
  const { completesLibrary, librarySource } = useCompanionStore((state) => ({
    completesLibrary: state.completesLibrary,
    librarySource: state.librarySource,
  }));
  const isOnline = useIsOnline();
  const enabled =
    Boolean(id) &&
    completesLibrary &&
    isOnline &&
    ready &&
    Boolean(capabilities?.providers.some((provider) => provider.identify));
  const { data, isError } = useQuery({
    queryKey: [...base, "library-page", kind, id, librarySource],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.libraryPage(kind, id, librarySource), {
        signal,
      }),
    enabled,
    staleTime: 15 * 60_000,
    retry: false,
  });
  if (!enabled || (isError && !data)) return null;
  return data?.page;
}

export function useWorkflows(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "workflows"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.workflows(), { signal }),
    enabled: Boolean(url) && enabled,
  });
}

export function useRuns() {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "runs"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.runs({ limit: 50 }), { signal }),
    enabled: Boolean(url),
    refetchInterval: (query) =>
      query.state.data?.runs.some((run) => isActiveRun(run.status))
        ? 3000
        : 30_000,
  });
}

export function useRun(runId: string | undefined) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "run", runId],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.run(runId ?? ""), { signal }),
    enabled: Boolean(url && runId),
  });
}

export function useLibraryListing(path: string, query: string) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "library", path, query],
    queryFn: ({ signal }) =>
      companionFetch(
        companionApi.libraryFiles({ path, query: query || undefined }),
        { signal },
      ),
    enabled: Boolean(url),
    placeholderData: keepPreviousData,
  });
}

export function useLibraryFileMetadata(path: string | null) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "library-file", path],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.fileMetadata(path ?? ""), { signal }),
    enabled: Boolean(url && path),
  });
}

/** Mutations; each refreshes the queries it affects. */
export function useCompanionMutations() {
  const queryClient = useQueryClient();
  const { url, base } = useCompanionKey();
  const watch = useWatchedRuns((state) => state.watch);
  const invalidate = (...parts: unknown[]) =>
    queryClient.invalidateQueries({ queryKey: [...base, ...parts] });

  const triggerRun = useMutation({
    mutationFn: (input: {
      workflowId: string;
      inputs: Record<string, unknown>;
    }) =>
      companionFetch(companionApi.triggerRun(input.workflowId, input.inputs)),
    onSuccess: (run) => {
      watch(run.id, url);
      invalidate("runs");
    },
  });

  const runAction = useMutation({
    mutationFn: async ({
      runId,
      action,
    }: {
      runId: string;
      action: "cancel" | "retry" | "delete";
    }) => {
      if (action === "delete") {
        await companionFetch(companionApi.deleteRun(runId));
        return null;
      }
      return companionFetch(
        action === "cancel"
          ? companionApi.cancelRun(runId)
          : companionApi.retryRun(runId),
      );
    },
    onSuccess: (_data, { runId, action }) => {
      if (action === "retry") watch(runId, url);
      invalidate("runs");
      invalidate("run", runId);
    },
  });

  const commitRun = useMutation({
    mutationFn: (input: {
      runId: string;
      artifactIds: string[] | null;
      onDuplicate: CompanionDuplicatePolicy;
    }) =>
      companionFetch(
        companionApi.commitRun(input.runId, {
          artifactIds: input.artifactIds,
          onDuplicate: input.onDuplicate,
        }),
      ),
    onSuccess: (_data, { runId }) => {
      invalidate("runs");
      invalidate("run", runId);
      invalidate("library");
      invalidate("search");
    },
  });

  const updateArtifact = useMutation({
    mutationFn: (input: {
      runId: string;
      artifactId: string;
      metadata: CompanionTrackMetadata;
    }) =>
      companionFetch(
        companionApi.updateArtifact(
          input.runId,
          input.artifactId,
          input.metadata,
        ),
      ),
    onSuccess: (_data, { runId }) => invalidate("run", runId),
  });

  const updateLibraryFile = useMutation({
    mutationFn: (input: CompanionFileUpdate) =>
      companionFetch(companionApi.updateFile(input)),
    onSuccess: (_data, { path }) => invalidate("library-file", path),
  });

  const moveLibraryFile = useMutation({
    mutationFn: (input: { from: string; to: string }) =>
      companionFetch(companionApi.moveFile(input.from, input.to)),
    onSuccess: () => invalidate("library"),
  });

  const deleteLibraryFile = useMutation({
    mutationFn: (path: string) => companionFetch(companionApi.trashFile(path)),
    onSuccess: () => invalidate("library"),
  });

  const scanLibrary = useMutation({
    mutationFn: () => companionFetch(companionApi.scanLibrary()),
  });

  const warmupService = useMutation({
    mutationFn: (serviceId: string) =>
      companionFetch(companionApi.warmupService(serviceId)),
    onSuccess: () => invalidate("services"),
  });

  return {
    triggerRun,
    runAction,
    commitRun,
    updateArtifact,
    updateLibraryFile,
    moveLibraryFile,
    deleteLibraryFile,
    scanLibrary,
    warmupService,
  };
}

export function useCompanionAdminSettings(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-settings"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.adminSettings(), { signal }),
    enabled: Boolean(url) && enabled,
  });
}

export function useCompanionPlugins(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-plugins"],
    queryFn: ({ signal }) => companionFetch(companionApi.plugins(), { signal }),
    enabled: Boolean(url) && enabled,
  });
}

/**
 * How many installed plugins have an update, from the server's own check
 * (it checks on a schedule); 0 while unknown.
 */
export function useCompanionPluginUpdateCount() {
  const { ready, capabilities } = useCompanionReady();
  return ready ? (capabilities?.admin?.pluginUpdates ?? 0) : 0;
}

export function useCompanionPluginVersions(id: string | null) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-plugin-versions", id],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.pluginVersions(id ?? ""), { signal }),
    enabled: Boolean(url && id),
    staleTime: 5 * 60_000,
    retry: false,
  });
}

/** GitHub releases of a repository the user is about to install from. */
export function useCompanionGitHubReleases(repo: string | null) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-github-releases", repo],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.githubReleases(repo ?? ""), { signal }),
    enabled: Boolean(url && repo),
    staleTime: 5 * 60_000,
    retry: false,
  });
}

/** Server settings and plugin management (`/v1/admin/*`). */
export function useCompanionAdminMutations() {
  const queryClient = useQueryClient();
  const { base } = useCompanionKey();
  const invalidate = (...parts: unknown[]) =>
    queryClient.invalidateQueries({ queryKey: [...base, ...parts] });
  const pluginsChanged = () => {
    invalidate("admin-plugins");
    invalidate("admin-plugin-versions");
    invalidate("capabilities");
    invalidate("workflows");
    invalidate("search");
  };

  const saveSettings = useMutation({
    mutationFn: (values: Record<string, CompanionScalar>) =>
      companionFetch(companionApi.saveSettings(values)),
    onSuccess: (data) =>
      queryClient.setQueryData([...base, "admin-settings"], data),
  });

  // The server rebuilds itself in place; everything is read again after.
  const reload = useMutation({
    mutationFn: async (force: boolean) => {
      await companionFetch(companionApi.reload(force));
      await new Promise((resolve) => setTimeout(resolve, 1500));
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: base }),
  });

  const installPlugin = useMutation({
    mutationFn: ({
      file,
      replace,
      force,
    }: {
      file: File;
      replace: boolean;
      force?: boolean;
    }) =>
      companionFetch(companionApi.installArchive({ replace, force }), {
        file,
      }),
    onSuccess: pluginsChanged,
  });

  const installFromGitHub = useMutation({
    mutationFn: (input: CompanionGitHubInstall) =>
      companionFetch(companionApi.installFromGitHub(input)),
    onSuccess: pluginsChanged,
  });

  const rescanPlugins = useMutation({
    mutationFn: () => companionFetch(companionApi.rescanPlugins()),
    onSuccess: pluginsChanged,
  });

  const checkPluginUpdates = useMutation({
    mutationFn: () => companionFetch(companionApi.pluginUpdates(true)),
    onSuccess: () => {
      invalidate("admin-plugins");
      invalidate("admin-plugin-versions");
      invalidate("capabilities");
    },
  });

  const updateAllPlugins = useMutation({
    mutationFn: (force: boolean) =>
      companionFetch(companionApi.updateAllPlugins(force)),
    onSuccess: pluginsChanged,
  });

  const updatePlugin = useMutation({
    mutationFn: ({
      id,
      version,
      force,
    }: {
      id: string;
      version?: string | null;
      force?: boolean;
    }) => companionFetch(companionApi.updatePlugin(id, { version, force })),
    onSuccess: pluginsChanged,
  });

  const rollbackPlugin = useMutation({
    mutationFn: ({
      id,
      version,
      force,
    }: {
      id: string;
      version: string;
      force?: boolean;
    }) => companionFetch(companionApi.rollbackPlugin(id, version, force)),
    onSuccess: pluginsChanged,
  });

  // Turning off, saving settings, restarting and removing answer
  // PLUGIN_BUSY while runs download through the plugin; `force` goes ahead.
  const setPluginEnabled = useMutation({
    mutationFn: ({
      id,
      enabled,
      force,
    }: {
      id: string;
      enabled: boolean;
      force?: boolean;
    }) => companionFetch(companionApi.setPlugin(id, { enabled, force })),
    onSuccess: pluginsChanged,
  });

  const setPluginPinned = useMutation({
    mutationFn: ({ id, pinned }: { id: string; pinned: boolean }) =>
      companionFetch(companionApi.setPlugin(id, { pinned })),
    onSuccess: pluginsChanged,
  });

  const savePluginSettings = useMutation({
    mutationFn: ({
      id,
      values,
      force,
    }: {
      id: string;
      values: Record<string, unknown>;
      force?: boolean;
    }) => companionFetch(companionApi.savePluginSettings(id, values, force)),
    onSuccess: pluginsChanged,
  });

  const restartPlugin = useMutation({
    mutationFn: ({ id, force }: { id: string; force?: boolean }) =>
      companionFetch(companionApi.restartPlugin(id, force)),
    onSuccess: pluginsChanged,
  });

  const runPluginAction = useMutation({
    mutationFn: ({
      id,
      action,
      inputs,
      step,
    }: {
      id: string;
      action: string;
      inputs?: Record<string, string | number | boolean | null>;
      step?: string | null;
    }) =>
      companionFetch(
        companionApi.runPluginAction(id, action, {
          ...(inputs ? { inputs } : {}),
          ...(step ? { step } : {}),
        }),
      ),
    onSuccess: pluginsChanged,
  });

  const removePlugin = useMutation({
    mutationFn: ({ id, force }: { id: string; force?: boolean }) =>
      companionFetch(companionApi.removePlugin(id, force)),
    onSuccess: pluginsChanged,
  });

  return {
    saveSettings,
    reload,
    installPlugin,
    installFromGitHub,
    rescanPlugins,
    checkPluginUpdates,
    updateAllPlugins,
    updatePlugin,
    rollbackPlugin,
    setPluginEnabled,
    setPluginPinned,
    savePluginSettings,
    restartPlugin,
    runPluginAction,
    removePlugin,
  };
}

// --- Workflow files (`/v1/admin/workflows`) ---------------------------------

/** Every preset and custom workflow file, with the step types editors offer. */
export function useCompanionWorkflowFiles(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-workflows"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.adminWorkflows(), { signal }),
    enabled: Boolean(url) && enabled,
  });
}

/** One file's text and parsed document; null while none is wanted. */
export function useCompanionWorkflowFile(
  target: { source: CompanionWorkflowSource; file: string } | null,
) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-workflow", target?.source, target?.file],
    queryFn: ({ signal }) =>
      companionFetch(
        companionApi.adminWorkflow(
          target?.source ?? "custom",
          target?.file ?? "",
        ),
        { signal },
      ),
    enabled: Boolean(url && target),
  });
}

/**
 * The key of a check. The content goes in as JSON text: the query cache
 * sorts object keys, and a reordered document must convert anew.
 */
function workflowCheckKey(
  base: readonly unknown[],
  content: CompanionWorkflowContent | null,
  file: string | null,
) {
  return [
    ...base,
    "admin-workflow-check",
    file,
    content ? JSON.stringify(content) : null,
  ];
}

/**
 * Checks a workflow without saving it (null checks nothing). `file` is the
 * custom file being edited, so its own id does not count as taken.
 */
export function useCompanionWorkflowCheck(
  content: CompanionWorkflowContent | null,
  file: string | null,
) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: workflowCheckKey(base, content, file),
    queryFn: ({ signal }) =>
      companionFetch(
        companionApi.validateWorkflow(content ?? { yaml: "" }, file),
        { signal },
      ),
    enabled: Boolean(url && content),
    placeholderData: keepPreviousData,
    staleTime: 30_000,
    retry: false,
  });
}

/**
 * Converts a workflow between its YAML and its document (through the
 * check, which answers with both), sharing the check's cache.
 */
export function useCompanionWorkflowConvert() {
  const queryClient = useQueryClient();
  const { base } = useCompanionKey();
  return (content: CompanionWorkflowContent, file: string | null) =>
    queryClient.fetchQuery({
      queryKey: workflowCheckKey(base, content, file),
      queryFn: ({ signal }) =>
        companionFetch(companionApi.validateWorkflow(content, file), {
          signal,
        }),
      staleTime: 30_000,
      retry: false,
    });
}

/** Saving and deleting custom workflow files. */
export function useCompanionWorkflowMutations() {
  const queryClient = useQueryClient();
  const { base } = useCompanionKey();
  const listKey = [...base, "admin-workflows"];
  const changed = async () => {
    // The Discover tab's list of workflows to run changes too.
    queryClient.invalidateQueries({ queryKey: [...base, "workflows"] });
    queryClient.invalidateQueries({ queryKey: [...base, "search"] });
    await queryClient.invalidateQueries({ queryKey: listKey });
  };

  const saveWorkflow = useMutation({
    mutationFn: (input: {
      file: string;
      content: CompanionWorkflowContent;
      force?: boolean;
    }) =>
      companionFetch(
        companionApi.saveWorkflow(input.file, input.content, input.force),
      ),
    onSuccess: async (saved) => {
      queryClient.setQueryData(
        [...base, "admin-workflow", saved.source, saved.file],
        saved,
      );
      // The list has the file at once, also if reading it again fails.
      queryClient.setQueryData<CompanionWorkflowFileList>(listKey, (list) =>
        list ? withFile(list, saved) : list,
      );
      await changed();
    },
  });

  const deleteWorkflow = useMutation({
    mutationFn: (input: { file: string; force?: boolean }) =>
      companionFetch(companionApi.deleteWorkflow(input.file, input.force)),
    onSuccess: async (_data, { file }) => {
      queryClient.removeQueries({
        queryKey: [...base, "admin-workflow", "custom", file],
      });
      await changed();
    },
  });

  return { saveWorkflow, deleteWorkflow };
}

/** The list with a saved file in it (replaced, or added to the custom ones). */
function withFile(
  list: CompanionWorkflowFileList,
  saved: CompanionWorkflowDocument,
): CompanionWorkflowFileList {
  const { yaml: _yaml, document: _document, ...view } = saved;
  const same = (file: { source: string; file: string }) =>
    file.source === view.source && file.file === view.file;
  if (list.files.some(same)) {
    return {
      ...list,
      files: list.files.map((file) => (same(file) ? view : file)),
    };
  }
  const presets = list.files.filter((file) => file.source === "preset");
  const custom = [
    ...list.files.filter((file) => file.source !== "preset"),
    view,
  ].sort((a, b) => a.file.localeCompare(b.file));
  return { ...list, files: [...presets, ...custom] };
}

import {
  type CompanionDuplicatePolicy,
  type CompanionFileUpdate,
  type CompanionGitHubInstall,
  type CompanionScalar,
  type CompanionTrackMetadata,
  companionApi,
  isActiveRun,
  pluginUpdateCount,
} from "@aonsoku/core/companion-shared";
import {
  keepPreviousData,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import { companionFetch } from "@/companion/client";
import type { DiscoveryType } from "@/companion/types";
import { useCompanionConnection } from "@/store/companion.store";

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

export function useDiscoverySearch(params: {
  query: string;
  providers: string[];
  type: DiscoveryType;
}) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "search", params],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.search(params), { signal }),
    enabled: Boolean(url) && params.query.trim().length > 0,
    staleTime: 5 * 60_000,
    placeholderData: keepPreviousData,
  });
}

export function useWorkflows(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "workflows"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.workflows(), { signal }),
    enabled: Boolean(url) && enabled,
    staleTime: 60_000,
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
  const { base } = useCompanionKey();
  const invalidate = (...parts: unknown[]) =>
    queryClient.invalidateQueries({ queryKey: [...base, ...parts] });

  const triggerRun = useMutation({
    mutationFn: (input: {
      workflowId: string;
      inputs: Record<string, unknown>;
    }) =>
      companionFetch(companionApi.triggerRun(input.workflowId, input.inputs)),
    onSuccess: () => invalidate("runs"),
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
    onSuccess: (_data, { runId }) => {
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
 * Pending plugin updates, from the server's last check (it checks on its own
 * schedule). `refresh` asks GitHub again now.
 */
export function useCompanionPluginUpdates(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "admin-plugin-updates"],
    queryFn: ({ signal }) =>
      companionFetch(companionApi.pluginUpdates(false), { signal }),
    enabled: Boolean(url) && enabled,
    staleTime: 10 * 60_000,
    retry: false,
  });
}

/** How many installed plugins have an update; 0 while unknown. */
export function useCompanionPluginUpdateCount() {
  const { ready, capabilities } = useCompanionReady();
  const updates = useCompanionPluginUpdates(
    ready && capabilities?.admin?.pluginUpdates !== undefined,
  );
  const fromCapabilities = capabilities?.admin?.pluginUpdates ?? 0;
  return updates.data ? pluginUpdateCount(updates.data) : fromCapabilities;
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
    invalidate("admin-plugin-updates");
    invalidate("admin-plugin-versions");
    invalidate("capabilities");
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
    onSuccess: (data) => {
      queryClient.setQueryData([...base, "admin-plugin-updates"], data);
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

  const setPluginEnabled = useMutation({
    mutationFn: ({ id, enabled }: { id: string; enabled: boolean }) =>
      companionFetch(companionApi.setPlugin(id, { enabled })),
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
    }: {
      id: string;
      values: Record<string, unknown>;
    }) => companionFetch(companionApi.savePluginSettings(id, values)),
    onSuccess: pluginsChanged,
  });

  const restartPlugin = useMutation({
    mutationFn: (id: string) => companionFetch(companionApi.restartPlugin(id)),
    onSuccess: pluginsChanged,
  });

  const runPluginAction = useMutation({
    mutationFn: ({ id, action }: { id: string; action: string }) =>
      companionFetch(companionApi.runPluginAction(id, action)),
    onSuccess: pluginsChanged,
  });

  const removePlugin = useMutation({
    mutationFn: (id: string) => companionFetch(companionApi.removePlugin(id)),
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

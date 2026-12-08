import {
  keepPreviousData,
  useMutation,
  useQuery,
  useQueryClient,
} from "@tanstack/react-query";
import { companionRequest } from "@/companion/client";
import {
  ACTIVE_RUN_STATUSES,
  type CommitResult,
  type CompanionCapabilities,
  type CompanionServiceInfo,
  type DiscoverySearchResponse,
  type DiscoveryType,
  type DuplicatePolicy,
  type LibraryFileMetadata,
  type LibraryListing,
  type RunArtifact,
  type TrackMetadata,
  type WorkflowRun,
  type WorkflowSummary,
} from "@/companion/types";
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
    queryFn: () => companionRequest<CompanionCapabilities>("/v1/capabilities"),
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
    queryFn: () =>
      companionRequest<{ services: CompanionServiceInfo[] }>("/v1/services"),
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
  const search = new URLSearchParams({ q: params.query, type: params.type });
  if (params.providers.length > 0) {
    search.set("providers", params.providers.join(","));
  }
  search.set("limit", "20");
  return useQuery({
    queryKey: [...base, "search", params],
    queryFn: () =>
      companionRequest<DiscoverySearchResponse>(
        `/v1/discovery/search?${search.toString()}`,
      ),
    enabled: Boolean(url) && params.query.trim().length > 0,
    staleTime: 5 * 60_000,
    placeholderData: keepPreviousData,
  });
}

export function useWorkflows(enabled = true) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "workflows"],
    queryFn: () =>
      companionRequest<{
        workflows: WorkflowSummary[];
        errors: { file: string; error: string }[];
      }>("/v1/workflows"),
    enabled: Boolean(url) && enabled,
    staleTime: 60_000,
  });
}

const isActive = (run: WorkflowRun) => ACTIVE_RUN_STATUSES.includes(run.status);

export function useRuns() {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "runs"],
    queryFn: () =>
      companionRequest<{ runs: WorkflowRun[]; nextCursor: string | null }>(
        "/v1/runs?limit=50",
      ),
    enabled: Boolean(url),
    refetchInterval: (query) =>
      query.state.data?.runs.some(isActive) ? 3000 : 30_000,
  });
}

export function useRun(runId: string | undefined) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "run", runId],
    queryFn: () => companionRequest<WorkflowRun>(`/v1/runs/${runId}`),
    enabled: Boolean(url && runId),
  });
}

export function useLibraryListing(path: string, query: string) {
  const { url, base } = useCompanionKey();
  const search = new URLSearchParams({ path, limit: "500" });
  if (query) search.set("q", query);
  return useQuery({
    queryKey: [...base, "library", path, query],
    queryFn: () =>
      companionRequest<LibraryListing>(
        `/v1/library/files?${search.toString()}`,
      ),
    enabled: Boolean(url),
    placeholderData: keepPreviousData,
  });
}

export function useLibraryFileMetadata(path: string | null) {
  const { url, base } = useCompanionKey();
  return useQuery({
    queryKey: [...base, "library-file", path],
    queryFn: () =>
      companionRequest<LibraryFileMetadata>(
        `/v1/library/files/metadata?path=${encodeURIComponent(path ?? "")}`,
      ),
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
      companionRequest<WorkflowRun>(
        `/v1/workflows/${encodeURIComponent(input.workflowId)}/runs`,
        { method: "POST", json: { inputs: input.inputs } },
      ),
    onSuccess: () => invalidate("runs"),
  });

  const runAction = useMutation({
    mutationFn: ({
      runId,
      action,
    }: {
      runId: string;
      action: "cancel" | "retry" | "delete";
    }) =>
      action === "delete"
        ? companionRequest<void>(`/v1/runs/${runId}`, { method: "DELETE" })
        : companionRequest<WorkflowRun>(`/v1/runs/${runId}/${action}`, {
            method: "POST",
          }),
    onSuccess: (_data, { runId }) => {
      invalidate("runs");
      invalidate("run", runId);
    },
  });

  const commitRun = useMutation({
    mutationFn: (input: {
      runId: string;
      artifactIds: string[] | null;
      onDuplicate: DuplicatePolicy;
    }) =>
      companionRequest<CommitResult>(`/v1/runs/${input.runId}/commit`, {
        method: "POST",
        json: {
          artifactIds: input.artifactIds,
          onDuplicate: input.onDuplicate,
        },
      }),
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
      metadata: TrackMetadata;
    }) =>
      companionRequest<RunArtifact>(
        `/v1/runs/${input.runId}/artifacts/${input.artifactId}/metadata`,
        { method: "PATCH", json: input.metadata },
      ),
    onSuccess: (_data, { runId }) => invalidate("run", runId),
  });

  const updateLibraryFile = useMutation({
    mutationFn: (input: {
      path: string;
      tags: TrackMetadata;
      lyrics?: string | null;
      lrc?: string | null;
    }) =>
      companionRequest<{ scanTriggered: boolean }>(
        "/v1/library/files/metadata",
        { method: "PATCH", json: input },
      ),
    onSuccess: (_data, { path }) => invalidate("library-file", path),
  });

  const moveLibraryFile = useMutation({
    mutationFn: (input: { from: string; to: string }) =>
      companionRequest<{ to: string }>("/v1/library/files/move", {
        method: "POST",
        json: input,
      }),
    onSuccess: () => invalidate("library"),
  });

  const deleteLibraryFile = useMutation({
    mutationFn: (path: string) =>
      companionRequest<{ trashedTo: string }>(
        `/v1/library/files?path=${encodeURIComponent(path)}`,
        { method: "DELETE" },
      ),
    onSuccess: () => invalidate("library"),
  });

  const scanLibrary = useMutation({
    mutationFn: () =>
      companionRequest<{ scanTriggered: boolean }>("/v1/library/scan", {
        method: "POST",
      }),
  });

  const warmupService = useMutation({
    mutationFn: (serviceId: string) =>
      companionRequest<CompanionServiceInfo>(
        `/v1/services/${encodeURIComponent(serviceId)}/warmup`,
        { method: "POST" },
      ),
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

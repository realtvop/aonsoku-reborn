import { companionPaths, parseLogLine } from "@aonsoku/core/companion-shared";
import { useQueryClient } from "@tanstack/react-query";
import { useEffect, useState } from "react";
import { companionMediaUrl } from "@/companion/client";
import type { RunLogLine } from "@/companion/types";
import { useCompanionKey } from "@/queries/companion";

const MAX_LINES = 2000;

/**
 * Follows `GET /v1/runs/:runId/events`. Logs stay in this hook; run, step and
 * artifact events refresh the run query (coalesced). The server replays a
 * snapshot on every (re)connect, so the log is rebuilt from it.
 */
export function useCompanionRunEvents(runId: string | undefined) {
  const queryClient = useQueryClient();
  const { url, token } = useCompanionKey();
  const [logs, setLogs] = useState<RunLogLine[]>([]);
  const [connected, setConnected] = useState(false);

  useEffect(() => {
    if (!runId || !url) return;
    const source = new EventSource(
      companionMediaUrl(companionPaths.runEvents(runId), { url, token }),
    );
    // Same prefix as `useCompanionKey().base`, rebuilt here so the effect
    // depends only on the connection it reads.
    const base = ["companion", url, token] as const;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let pending: RunLogLine[] = [];
    let flushTimer: ReturnType<typeof setTimeout> | null = null;

    const refresh = () => {
      if (timer) return;
      timer = setTimeout(() => {
        timer = null;
        queryClient.invalidateQueries({ queryKey: [...base, "run", runId] });
        queryClient.invalidateQueries({ queryKey: [...base, "runs"] });
      }, 250);
    };
    const flush = () => {
      flushTimer = null;
      const batch = pending;
      pending = [];
      setLogs((current) => {
        const next = current.concat(batch);
        return next.length > MAX_LINES ? next.slice(-MAX_LINES) : next;
      });
    };

    source.onopen = () => {
      setConnected(true);
      setLogs([]);
      pending = [];
    };
    source.onerror = () => setConnected(false);
    source.addEventListener("step.log", (event) => {
      const line = parseLogLine((event as MessageEvent).data);
      // Malformed events are dropped.
      if (!line) return;
      pending.push(line);
      if (!flushTimer) flushTimer = setTimeout(flush, 100);
    });
    for (const name of ["run.updated", "step.updated", "artifact.ready"]) {
      source.addEventListener(name, refresh);
    }

    return () => {
      source.close();
      if (timer) clearTimeout(timer);
      if (flushTimer) clearTimeout(flushTimer);
      setConnected(false);
    };
  }, [runId, url, token, queryClient]);

  return { logs, connected };
}

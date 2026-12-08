import { Hono } from "hono";
import { upgradeWebSocket } from "hono/bun";
import { streamSSE } from "hono/streaming";
import type { AppContext } from "../app";
import { ApiError, conflict, invalidInput, notFound } from "../http/errors";
import { serveFile } from "../http/range";
import { mimeForPath } from "../util/fs";
import type { DuplicatePolicy } from "../workflow/artifacts";
import type { RunEvent, WorkflowRun } from "../workflow/types";

async function jsonBody(request: Request): Promise<Record<string, unknown>> {
  const text = await request.text();
  if (!text.trim()) return {};
  try {
    const parsed = JSON.parse(text);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed))
      return parsed;
  } catch {
    // fall through
  }
  throw invalidInput("Body must be a JSON object");
}

export function runRoutes(ctx: AppContext) {
  const app = new Hono();
  app.use("/workflows/*", guard(ctx));
  app.use("/workflows", guard(ctx));
  app.use("/runs/*", guard(ctx));
  app.use("/runs", guard(ctx));

  app.get("/workflows", (c) =>
    c.json({
      workflows: ctx.runs.listWorkflows(),
      errors: ctx.runs.workflowErrors,
    }),
  );

  app.post("/workflows/:workflowId/runs", async (c) => {
    const body = await jsonBody(c.req.raw);
    const inputs = body.inputs ?? {};
    if (!inputs || typeof inputs !== "object" || Array.isArray(inputs)) {
      throw invalidInput("inputs must be an object");
    }
    const run = await ctx.runs.trigger(
      c.req.param("workflowId"),
      inputs as Record<string, unknown>,
    );
    return c.json(run, 202);
  });

  app.get("/runs", async (c) => {
    const limit = Math.min(
      Math.max(Number(c.req.query("limit") ?? 50) || 50, 1),
      200,
    );
    return c.json(
      await ctx.runs.list({
        status: c.req.query("status") || undefined,
        limit,
        cursor: c.req.query("cursor") || undefined,
      }),
    );
  });

  app.get("/runs/:runId", async (c) =>
    c.json(await ctx.runs.get(c.req.param("runId"))),
  );

  // Server-sent events: what browsers use (EventSource).
  app.get("/runs/:runId/events", async (c) => {
    const runId = c.req.param("runId");
    const run = await ctx.runs.get(runId);
    return streamSSE(c, async (stream) => {
      const queue: RunEvent[] = [];
      let wake: (() => void) | null = null;
      const unsubscribe = ctx.store.subscribe(runId, (event) => {
        queue.push(event);
        wake?.();
      });
      let closed = false;
      const close = () => {
        closed = true;
        unsubscribe();
        wake?.();
      };
      stream.onAbort(close);
      const stopOnShutdown = ctx.store.onClose(close);
      const send = (event: RunEvent) =>
        stream.writeSSE({
          event: event.type,
          data: JSON.stringify(event.data),
        });

      // Snapshot first, so a (re)connecting client is complete.
      for (const event of runSnapshot(ctx, run)) await send(event);

      while (!closed) {
        while (queue.length > 0 && !closed) {
          await send(queue.shift() as RunEvent);
        }
        if (closed) break;
        await Promise.race([
          new Promise<void>((resolve) => {
            wake = resolve;
          }),
          stream.sleep(15_000).then(() => {
            if (!closed && queue.length === 0)
              return stream.write(": keep-alive\n\n");
          }),
        ]);
        wake = null;
        if (closed || !ctx.store.runRow(runId)) break;
      }
      stopOnShutdown();
      unsubscribe();
    });
  });

  // The same events over a WebSocket, one JSON text frame each:
  // `{ "type": "run.updated", "data": { … } }`. For clients that cannot
  // read SSE, such as the shared core on iOS and Android. `?token=` works
  // as for every route. The socket closes (1000) when the run is deleted
  // and (1001) when the server shuts down.
  app.get(
    "/runs/:runId/events/ws",
    async (c, next) => {
      if (c.req.header("upgrade")?.toLowerCase() !== "websocket") {
        throw new ApiError(
          426,
          "INVALID_INPUT",
          "This route needs a WebSocket upgrade",
        );
      }
      await ctx.runs.get(c.req.param("runId"));
      await next();
    },
    upgradeWebSocket((c) => {
      const runId = c.req.param("runId") as string;
      let unsubscribe: (() => void) | null = null;
      let stopOnShutdown: (() => void) | null = null;
      let keepAlive: ReturnType<typeof setInterval> | null = null;
      let lastSent = Date.now();
      const stop = () => {
        unsubscribe?.();
        stopOnShutdown?.();
        if (keepAlive) clearInterval(keepAlive);
        unsubscribe = stopOnShutdown = keepAlive = null;
      };
      return {
        onOpen: async (_event, ws) => {
          const send = (event: RunEvent | { type: "keep-alive" }) => {
            if (ws.readyState !== 1) return;
            lastSent = Date.now();
            ws.send(JSON.stringify(event));
          };
          // Subscribe before the snapshot so nothing falls in between.
          const queue: RunEvent[] = [];
          let live = false;
          unsubscribe = ctx.store.subscribe(runId, (event) => {
            if (live) send(event);
            else queue.push(event);
          });
          stopOnShutdown = ctx.store.onClose(() => {
            stop();
            ws.close(1001, "Server shutting down");
          });
          let run: WorkflowRun;
          try {
            run = await ctx.runs.get(runId);
          } catch {
            stop();
            ws.close(1000, "Run not found");
            return;
          }
          for (const event of runSnapshot(ctx, run)) send(event);
          for (const event of queue.splice(0)) send(event);
          live = true;
          keepAlive = setInterval(() => {
            if (!ctx.store.runRow(runId)) {
              stop();
              ws.close(1000, "Run deleted");
              return;
            }
            if (Date.now() - lastSent >= 15_000) send({ type: "keep-alive" });
          }, 5_000);
        },
        onClose: stop,
        onError: stop,
      };
    }),
  );

  app.get("/runs/:runId/artifacts/:artifactId/stream", async (c) => {
    const row = artifactOr404(
      ctx,
      c.req.param("runId"),
      c.req.param("artifactId"),
    );
    return serveFile(
      c.req.raw,
      row.file_path,
      row.mime_type || mimeForPath(row.file_path),
    );
  });
  app.on("HEAD", "/runs/:runId/artifacts/:artifactId/stream", async (c) => {
    const row = artifactOr404(
      ctx,
      c.req.param("runId"),
      c.req.param("artifactId"),
    );
    return serveFile(
      c.req.raw,
      row.file_path,
      row.mime_type || mimeForPath(row.file_path),
    );
  });

  app.get("/runs/:runId/artifacts/:artifactId/artwork", async (c) => {
    const row = artifactOr404(
      ctx,
      c.req.param("runId"),
      c.req.param("artifactId"),
    );
    if (!row.artwork_path) throw notFound("No artwork");
    return serveFile(
      c.req.raw,
      row.artwork_path,
      mimeForPath(row.artwork_path),
    );
  });

  app.patch("/runs/:runId/artifacts/:artifactId/metadata", async (c) => {
    const runId = c.req.param("runId");
    const status = ctx.runs.statusOf(runId);
    if (status !== "awaiting_review" && status !== "completed") {
      throw conflict(
        `Metadata can be edited once the run is awaiting review (run is ${status})`,
      );
    }
    const row = artifactOr404(ctx, runId, c.req.param("artifactId"));
    const body = await jsonBody(c.req.raw);
    const patch = (body.metadata ?? body) as Record<string, unknown>;
    const updated = await ctx.artifacts.updateMetadata(row, patch);
    return c.json(await ctx.artifacts.view(updated));
  });

  app.post("/runs/:runId/commit", async (c) => {
    const runId = c.req.param("runId");
    const status = ctx.runs.statusOf(runId);
    if (status === null) throw notFound(`Unknown run ${runId}`);
    if (status !== "awaiting_review") {
      throw conflict(
        `Only runs awaiting review can be committed (run is ${status})`,
      );
    }
    const body = await jsonBody(c.req.raw);
    let ids: string[] | null = null;
    if (body.artifactIds !== undefined && body.artifactIds !== null) {
      if (
        !Array.isArray(body.artifactIds) ||
        !body.artifactIds.every((id) => typeof id === "string")
      ) {
        throw invalidInput("artifactIds must be a list of ids");
      }
      ids = body.artifactIds as string[];
    }
    const policy = body.onDuplicate ?? "skip";
    if (policy !== "skip" && policy !== "overwrite" && policy !== "rename") {
      throw invalidInput("onDuplicate must be skip, overwrite or rename");
    }
    ctx.store.setRunStatus(runId, "importing");
    try {
      const result = await ctx.artifacts.commit(
        runId,
        ids,
        policy as DuplicatePolicy,
      );
      const remaining = ctx.store
        .artifactRows(runId)
        .filter((row) => !row.committed_path);
      ctx.store.setRunStatus(
        runId,
        remaining.length > 0 ? "awaiting_review" : "completed",
      );
      return c.json(result);
    } catch (error) {
      ctx.store.setRunStatus(runId, "awaiting_review");
      throw error;
    }
  });

  app.post("/runs/:runId/cancel", async (c) =>
    c.json(await ctx.runs.cancel(c.req.param("runId"))),
  );
  app.post("/runs/:runId/retry", async (c) =>
    c.json(await ctx.runs.retry(c.req.param("runId")), 202),
  );
  app.delete("/runs/:runId", async (c) => {
    await ctx.runs.remove(c.req.param("runId"));
    return c.body(null, 204);
  });

  return app;
}

function guard(ctx: AppContext) {
  return async (_c: unknown, next: () => Promise<void>) => {
    if (!ctx.config.modules.workflow) {
      throw new ApiError(
        404,
        "MODULE_DISABLED",
        "The workflow module is disabled",
      );
    }
    await next();
  };
}

function artifactOr404(ctx: AppContext, runId: string, artifactId: string) {
  const row = ctx.store.artifactRow(runId, artifactId);
  if (!row) throw notFound("Unknown artifact");
  return row;
}

/**
 * What a client needs to be complete when it (re)connects: the run's
 * status, every step, the stored logs and every artifact.
 */
export function runSnapshot(ctx: AppContext, run: WorkflowRun): RunEvent[] {
  const runId = run.id;
  const events: RunEvent[] = [
    {
      type: "run.updated",
      data: { runId, status: run.status, updatedAt: run.updatedAt },
    },
  ];
  for (const step of run.steps) {
    events.push({
      type: "step.updated",
      data: {
        runId,
        stepId: step.id,
        status: step.status,
        progress: step.progress,
      },
    });
  }
  for (const entry of ctx.store.logs(runId)) {
    events.push({
      type: "step.log",
      data: {
        runId,
        stepId: entry.step_id,
        stream: entry.stream,
        line: entry.line,
        ts: entry.ts,
      },
    });
  }
  for (const artifact of run.artifacts) {
    events.push({ type: "artifact.ready", data: { runId, artifact } });
  }
  return events;
}

/**
 * A small runtime for Aonsoku Companion plugins: newline-delimited JSON over
 * stdin/stdout (protocol version 1). It has no dependencies, so a new plugin
 * can copy this file and only write its handlers. Anything a plugin prints
 * to stdout must go through `send`; use stderr (`console.error`) for logs,
 * which the server writes to its own log.
 */

export type Json =
  | string
  | number
  | boolean
  | null
  | Json[]
  | { [key: string]: Json | undefined };

export interface InitializeParams {
  protocolVersion: number;
  /** A folder the plugin may write to (`AONSOKU_PLUGIN_DATA_DIR`). */
  dataDir: string;
  /** Values of the manifest's `settings`; `file` settings are paths. */
  settings: Record<string, unknown>;
}

export interface CallContext {
  callId: number;
  /** Aborted when the server cancels the call (e.g. a run is cancelled). */
  signal: AbortSignal;
  /** A log line for the run (downloads only). */
  log: (stream: "stdout" | "stderr", line: string) => void;
  /** Download progress, 0–100. */
  progress: (percent: number) => void;
}

export class PluginError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

type Handler = (
  params: Record<string, unknown>,
  context: CallContext,
) => Promise<unknown> | unknown;

export interface PluginHandlers {
  initialize?: (params: InitializeParams) => Promise<void> | void;
  /** `{ status: "healthy" | "degraded" | "unavailable", message }` */
  health?: Handler;
  /** `{ query, type, limit }` → `{ items: [...] }` */
  search?: Handler;
  /** `{ externalId }` → `{ url, headers?, mimeType? }` or `{ path }` */
  preview?: Handler;
  /** `{ externalId }` → `{ url }`, `{ path }` or null */
  artwork?: Handler;
  /** `{ params, workDir }` → `{ files: [{ path, metadata?, ... }] }` */
  download?: Handler;
  /** `{ feed, cursor, limit }` → `{ title?, sections, nextCursor? }` */
  feed?: Handler;
  /** `{ kind, externalId }` → `{ item, sections }` */
  lookup?: Handler;
  /**
   * `{ isrcs }` → `{ songs: [{ isrc, externalId, durationSec?, artistIds?,
   * albumId?, albumTitle?, albumTrackCount? }] }`: every release of the
   * recordings. Throw when the source did not answer, as one that is
   * missing counts as not there.
   */
  identify?: Handler;
  /** `{}` → `{ stations: [item] }` */
  stations?: Handler;
  /**
   * `{ stationId, session, history, feedback, limit }` → `{ tracks, session }`;
   * `session` is the plugin's own state, null on the first call.
   */
  stationNext?: Handler;
  /**
   * `{ action, inputs, context }` → `{ ok, message, next? }`, for the
   * manifest's `actions`. `inputs` holds the values of the action's
   * `inputs` (or of the last `next.inputs`); `next: { message, inputs,
   * context }` asks the app for more, and `context` comes back with them.
   */
  action?: Handler;
}

function send(message: Record<string, unknown>) {
  process.stdout.write(`${JSON.stringify(message)}\n`);
}

/**
 * Tells the server the plugin's health changed between its checks (every
 * five minutes), e.g. when a tool it downloaded is ready.
 */
export function reportStatus(
  status: "healthy" | "degraded" | "unavailable",
  message: string | null,
) {
  send({ method: "status", params: { status, message } });
}

/** Reads requests until stdin closes; each call runs concurrently. */
export async function runPlugin(handlers: PluginHandlers) {
  const running = new Map<number, AbortController>();

  const handle = async (message: Record<string, unknown>) => {
    const method = String(message.method ?? "");
    const params = (message.params ?? {}) as Record<string, unknown>;

    if (method === "initialize") {
      await handlers.initialize?.(params as unknown as InitializeParams);
      return;
    }
    if (method === "cancel") {
      running.get(Number(params.callId))?.abort();
      return;
    }

    const id = Number(message.id);
    const handler = handlers[method as keyof PluginHandlers] as
      | Handler
      | undefined;
    if (!handler) {
      send({
        id,
        error: { code: "NOT_SUPPORTED", message: `No handler for ${method}` },
      });
      return;
    }
    const controller = new AbortController();
    running.set(id, controller);
    const context: CallContext = {
      callId: id,
      signal: controller.signal,
      log: (stream, line) =>
        send({ method: "log", params: { callId: id, stream, line } }),
      progress: (progress) =>
        send({ method: "progress", params: { callId: id, progress } }),
    };
    try {
      send({ id, result: (await handler(params, context)) ?? null });
    } catch (error) {
      send({
        id,
        error: {
          code: error instanceof PluginError ? error.code : "PLUGIN_ERROR",
          message: error instanceof Error ? error.message : String(error),
        },
      });
    } finally {
      running.delete(id);
    }
  };

  for await (const line of console) {
    if (!line.trim()) continue;
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(line);
    } catch {
      console.error("ignoring a line that is not JSON");
      continue;
    }
    // Settings must be in place before the first call is handled.
    if (message.method === "initialize") {
      await handle(message).catch((error) => console.error(error));
      continue;
    }
    handle(message).catch((error) => console.error(error));
  }
  for (const controller of running.values()) controller.abort();
}

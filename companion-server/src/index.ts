import { websocket } from "hono/bun";
import { createApp, SERVER_VERSION } from "./app";
import { createContext } from "./bootstrap";
import { loadConfig } from "./config";
import { errorMessage } from "./http/errors";
import { logger } from "./log";

const log = logger("server");

type Running = {
  ctx: Awaited<ReturnType<typeof createContext>>;
  app: ReturnType<typeof createApp>;
};

async function build(): Promise<Running> {
  const config = loadConfig();
  const ctx = await createContext(config, { reload });
  for (const error of ctx.runs.workflowErrors)
    log.warn(`workflow ${error.file}: ${error.error}`);
  log.info(
    `music: ${config.musicDir ?? "(not configured: library and import disabled)"}`,
  );
  return { ctx, app: createApp(ctx) };
}

let current = await build();
// While a reload rebuilds the context, requests wait for the new one.
let ready: Promise<Running> = Promise.resolve(current);

/**
 * Applies settings saved from the app without restarting the process: the
 * old context is disposed (runs in progress are interrupted), then a new
 * one is built from `config.toml`, `settings.json` and the environment.
 * Host and port are kept.
 */
async function reload() {
  const previous = current;
  ready = (async () => {
    await previous.ctx.shutdown();
    try {
      current = await build();
      log.info("settings reloaded");
    } catch (error) {
      // The old context is gone; exit so a supervisor (Docker's restart
      // policy) starts the server again and the error shows at startup.
      log.error(`reload failed: ${errorMessage(error)}`);
      process.exit(1);
    }
    return current;
  })();
  await ready;
}

const { config } = current.ctx;
const server = Bun.serve({
  hostname: config.host,
  port: config.port,
  fetch: async (request, srv) => (await ready).app.fetch(request, srv),
  // Run events over WebSocket (`/v1/runs/:runId/events/ws`).
  websocket,
  // SSE and long media responses must not be cut off.
  idleTimeout: 0,
});

log.info(
  `Aonsoku Companion Server ${SERVER_VERSION} on http://${server.hostname}:${server.port}`,
);
log.info(`data: ${config.dataDir}`);

/**
 * SIGTERM / SIGINT: stop listening, cancel active runs (they end as
 * `cancelled`), stop plugins and services, close the database and exit,
 * within about 10 s even if something hangs.
 */
let stopping = false;
async function shutdown(signal: string) {
  if (stopping) return;
  stopping = true;
  log.info(`shutting down (${signal})`);
  const deadline = setTimeout(() => {
    log.warn("shutdown took too long; exiting");
    process.exit(1);
  }, 10_000);
  try {
    server.stop();
    const running = await ready;
    await running.ctx.shutdown(7000);
  } catch (error) {
    log.error(`shutdown: ${errorMessage(error)}`);
  }
  // Closes what is still open, such as run event streams.
  server.stop(true);
  clearTimeout(deadline);
  process.exit(0);
}
process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));

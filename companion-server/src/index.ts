import { createApp, SERVER_VERSION } from "./app";
import { createContext } from "./bootstrap";
import { loadConfig } from "./config";
import { logger } from "./log";

const log = logger("server");

const config = loadConfig();
const ctx = await createContext(config);
const app = createApp(ctx);

const server = Bun.serve({
  hostname: config.host,
  port: config.port,
  fetch: app.fetch,
  // SSE and long media responses must not be cut off.
  idleTimeout: 0,
});

log.info(
  `Aonsoku Companion Server ${SERVER_VERSION} on http://${server.hostname}:${server.port}`,
);
log.info(`data: ${config.dataDir}`);
log.info(
  `music: ${config.musicDir ?? "(not configured: library and import disabled)"}`,
);
for (const error of ctx.runs.workflowErrors)
  log.warn(`workflow ${error.file}: ${error.error}`);

const shutdown = () => {
  log.info("shutting down");
  ctx.dispose();
  server.stop();
  process.exit(0);
};
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);

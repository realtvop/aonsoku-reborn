import { Hono } from "hono";
import { cors } from "hono/cors";
import type { PluginManager } from "./admin/plugins";
import type { Config } from "./config";
import { requireAuth } from "./http/auth";
import { ApiError } from "./http/errors";
import { logger, redactUrl } from "./log";
import type { TagService } from "./media/tags";
import type { NavidromeIdentityVerifier, NavidromeScanner } from "./navidrome";
import type { ProviderRegistry } from "./providers/registry";
import { adminRoutes } from "./routes/admin";
import { capabilityRoutes } from "./routes/capabilities";
import { discoveryRoutes } from "./routes/discovery";
import { libraryRoutes } from "./routes/library";
import { runRoutes } from "./routes/runs";
import { serviceRoutes } from "./routes/services";
import type { ServicePool } from "./services/pool";
import { SERVER_VERSION } from "./version";
import type { ArtifactManager } from "./workflow/artifacts";
import type { RunManager } from "./workflow/engine";
import type { RunStore } from "./workflow/store";

export { SERVER_VERSION };

export interface AppContext {
  config: Config;
  store: RunStore;
  runs: RunManager;
  artifacts: ArtifactManager;
  providers: ProviderRegistry;
  services: ServicePool;
  tags: TagService;
  scanner: NavidromeScanner;
  identity: NavidromeIdentityVerifier;
  plugins: PluginManager;
  /** Rebuilds the server from the saved settings (absent in tests). */
  reload?: () => Promise<void>;
}

const log = logger("http");

export function createApp(ctx: AppContext) {
  const app = new Hono();
  const { config } = ctx;

  app.use("*", async (c, next) => {
    const started = performance.now();
    await next();
    const ms = Math.round(performance.now() - started);
    const path = redactUrl(c.req.url.replace(/^https?:\/\/[^/]+/, ""));
    log.debug(`${c.req.method} ${path} ${c.res.status} ${ms}ms`);
  });

  // Token auth only (no cookies), so any origin may call the API. Operators
  // can still narrow it with CORS_ORIGINS / server.cors_origins.
  app.use(
    "*",
    cors({
      origin: config.corsOrigins.length > 0 ? config.corsOrigins : "*",
      allowHeaders: [
        "Authorization",
        "Content-Type",
        "Range",
        "X-Navidrome-Origin",
        "X-Navidrome-Auth",
      ],
      allowMethods: [
        "GET",
        "HEAD",
        "POST",
        "PUT",
        "PATCH",
        "DELETE",
        "OPTIONS",
      ],
      exposeHeaders: ["Content-Range", "Accept-Ranges", "Content-Length"],
      maxAge: 600,
    }),
  );

  app.onError((error, c) => {
    if (error instanceof ApiError) {
      return c.json(error.toBody(), error.status);
    }
    log.error(
      `${c.req.method} ${redactUrl(c.req.path)}: ${error.stack ?? error.message}`,
    );
    return c.json(
      {
        error: {
          code: "INTERNAL",
          message: "Internal server error",
          details: {},
        },
      },
      500,
    );
  });

  app.notFound((c) =>
    c.json(
      { error: { code: "NOT_FOUND", message: "Route not found", details: {} } },
      404,
    ),
  );

  app.get("/health", (c) => c.json({ ok: true, version: SERVER_VERSION }));
  app.route("/v1", capabilityRoutes(ctx));

  const protectedApi = new Hono();
  protectedApi.use("*", requireAuth(config.auth.tokens, ctx.identity));
  protectedApi.route("/", serviceRoutes(ctx));
  protectedApi.route("/discovery", discoveryRoutes(ctx));
  protectedApi.route("/", runRoutes(ctx));
  protectedApi.route("/library", libraryRoutes(ctx));
  protectedApi.route("/admin", adminRoutes(ctx));
  app.route("/v1", protectedApi);

  return app;
}

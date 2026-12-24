import { Hono } from "hono";
import { bodyLimit } from "hono/body-limit";
import { cors } from "hono/cors";
import { MAX_ARCHIVE_BYTES, type PluginManager } from "./admin/plugins";
import type { AcquisitionManager } from "./catalog/acquisitions";
import type { Holdings } from "./catalog/holdings";
import type { ItemStore } from "./catalog/items";
import type { LibraryIndex } from "./catalog/library-index";
import type { SourceIndex } from "./catalog/sources";
import type { Config } from "./config";
import { type AuthGuard, requireAuth } from "./http/auth";
import { ApiError } from "./http/errors";
import { AuthThrottle } from "./http/throttle";
import { logger, redactUrl } from "./log";
import type { TagService } from "./media/tags";
import type { NavidromeIdentityVerifier, NavidromeScanner } from "./navidrome";
import type { ProviderRegistry } from "./providers/registry";
import { acquisitionRoutes } from "./routes/acquisitions";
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
  library: LibraryIndex;
  holdings: Holdings;
  sources: SourceIndex;
  items: ItemStore;
  acquisitions: AcquisitionManager;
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

  // Request bodies: plugin archives up to 100 MB, plugin settings (which
  // may carry a file such as cookies.txt) up to 10 MB, everything else 1 MB.
  app.use("*", async (c, next) => {
    if (c.req.method === "GET" || c.req.method === "HEAD") return next();
    const path = c.req.path;
    const maxSize =
      c.req.method === "POST" && path === "/v1/admin/plugins"
        ? MAX_ARCHIVE_BYTES + 64 * 1024
        : /^\/v1\/admin\/plugins\/[^/]+\/settings$/.test(path)
          ? 10 * 1024 * 1024
          : 1024 * 1024;
    return bodyLimit({
      maxSize,
      onError: () => {
        throw new ApiError(
          413,
          "PAYLOAD_TOO_LARGE",
          `The request body is larger than ${Math.round(maxSize / 1024 / 1024)} MB`,
        );
      },
    })(c, next);
  });

  app.onError((error, c) => {
    if (error instanceof ApiError) {
      return c.json(error.toBody(), error.status, error.headers);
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

  const guard: AuthGuard = {
    tokens: config.auth.tokens,
    verifier: ctx.identity,
    throttle: new AuthThrottle(),
    trustProxy: config.trustProxy,
  };
  app.route("/v1", capabilityRoutes(ctx, guard));

  const protectedApi = new Hono();
  protectedApi.use("*", requireAuth(guard));
  protectedApi.route("/", serviceRoutes(ctx));
  protectedApi.route("/discovery", discoveryRoutes(ctx));
  protectedApi.route("/", acquisitionRoutes(ctx));
  protectedApi.route("/", runRoutes(ctx));
  protectedApi.route("/library", libraryRoutes(ctx));
  protectedApi.route("/admin", adminRoutes(ctx));
  app.route("/v1", protectedApi);

  return app;
}

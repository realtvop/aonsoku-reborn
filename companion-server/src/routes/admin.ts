import { Hono } from "hono";
import {
  installPlugin,
  MAX_ARCHIVE_BYTES,
  removePlugin,
} from "../admin/plugins";
import { describeSettings, updateSettings } from "../admin/settings";
import type { AppContext } from "../app";
import { ApiError, conflict, errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import type { PluginRecord } from "../providers/registry";

const log = logger("admin");

async function jsonBody(request: Request): Promise<Record<string, unknown>> {
  try {
    const parsed: unknown = await request.json();
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    // fall through
  }
  throw invalidInput("Body must be a JSON object");
}

/**
 * `/v1/admin/*`: server settings and plugin management for the app. Same
 * authentication as the rest of the API; what could widen access (tokens,
 * shell steps, plugin install itself, CORS) stays in config.toml / env.
 */
export function adminRoutes(ctx: AppContext) {
  const app = new Hono();
  const { config, providers } = ctx;

  const settingsBody = () => ({
    settings: describeSettings(config),
    fixed: {
      allowShellSteps: config.workflows.allowShellSteps,
      allowPluginInstall: config.providers.allowPluginInstall,
      corsOrigins: config.corsOrigins,
      identityOrigins: config.auth.allowedIdentityOrigins,
      host: config.host,
      port: config.port,
      dataDir: config.dataDir,
    },
    activeRuns: ctx.runs.activeCount,
    canReload: Boolean(ctx.reload),
  });

  app.get("/settings", (c) => c.json(settingsBody()));

  app.patch("/settings", async (c) => {
    const body = await jsonBody(c.req.raw);
    const values = body.values;
    if (!values || typeof values !== "object" || Array.isArray(values)) {
      throw invalidInput("Body needs { values }");
    }
    await updateSettings(config, values as Record<string, unknown>);
    return c.json({ ...settingsBody(), reloadRequired: true });
  });

  // Applies saved settings by rebuilding the server in this process. Runs
  // in progress would be interrupted, so that needs `force`.
  app.post("/reload", async (c) => {
    const body = await c.req.json().catch(() => ({}));
    const force = (body as { force?: unknown }).force === true;
    if (!ctx.reload) {
      throw conflict("Restart the server to apply the settings");
    }
    if (ctx.runs.activeCount > 0 && !force) {
      throw conflict("Runs are in progress", {
        reason: "RUNS_ACTIVE",
        activeRuns: ctx.runs.activeCount,
      });
    }
    const reload = ctx.reload;
    // Answer first: this request is served by the context being replaced.
    setTimeout(() => {
      reload().catch((error) =>
        log.error(`reload failed: ${errorMessage(error)}`),
      );
    }, 50);
    return c.json({ reloading: true }, 202);
  });

  const view = async (record: PluginRecord) => {
    const info = record.provider?.info() ?? null;
    const { manifest } = record;
    return {
      id: manifest.id,
      name: manifest.name,
      version: manifest.version,
      description: manifest.description,
      homepage: manifest.homepage,
      source: record.source,
      overridesBundled: record.overridesBundled,
      removable: record.source === "installed",
      enabled: record.enabled,
      status: info?.status ?? null,
      message: info?.message ?? null,
      capabilities: manifest.capabilities,
      requiresServices: manifest.requiresServices,
      settings: manifest.settings,
      values: await providers.settings.view(manifest.id, manifest.settings),
      actions: manifest.actions,
    };
  };

  app.get("/plugins", async (c) =>
    c.json({
      plugins: await Promise.all(providers.plugins().map(view)),
      errors: providers.pluginErrors,
      installAllowed: config.providers.allowPluginInstall,
      maxArchiveBytes: MAX_ARCHIVE_BYTES,
    }),
  );

  // Body: multipart `file`, or the raw archive bytes.
  app.post("/plugins", async (c) => {
    const length = Number(c.req.header("content-length") ?? 0);
    if (length > MAX_ARCHIVE_BYTES + 64 * 1024) {
      throw invalidInput("The archive is larger than 100 MB");
    }
    let bytes: Uint8Array;
    const type = c.req.header("content-type") ?? "";
    if (type.startsWith("multipart/form-data")) {
      const form = await c.req.formData();
      const file = form.get("file");
      if (!file || typeof file === "string") {
        throw invalidInput("Upload the archive as the form field `file`");
      }
      bytes = new Uint8Array(await file.arrayBuffer());
    } else {
      bytes = new Uint8Array(await c.req.arrayBuffer());
    }
    const record = await installPlugin(config, providers, bytes, {
      replace: c.req.query("replace") === "true",
    });
    return c.json(await view(record), 201);
  });

  app.patch("/plugins/:id", async (c) => {
    const body = await jsonBody(c.req.raw);
    if (typeof body.enabled !== "boolean") {
      throw invalidInput("Body needs { enabled: boolean }");
    }
    await providers.setEnabled(c.req.param("id"), body.enabled);
    return c.json(await view(providers.plugin(c.req.param("id"))));
  });

  app.put("/plugins/:id/settings", async (c) => {
    const record = providers.plugin(c.req.param("id"));
    const body = await jsonBody(c.req.raw);
    const values = body.values;
    if (!values || typeof values !== "object" || Array.isArray(values)) {
      throw invalidInput("Body needs { values }");
    }
    await providers.settings.update(
      record.manifest.id,
      record.manifest.settings,
      values as Record<string, unknown>,
    );
    // Settings arrive in `initialize`, so the plugin restarts to read them.
    await providers.restart(record.manifest.id);
    return c.json(await view(record));
  });

  app.post("/plugins/:id/restart", async (c) => {
    await providers.restart(c.req.param("id"));
    return c.json(await view(providers.plugin(c.req.param("id"))));
  });

  app.post("/plugins/:id/actions/:actionId", async (c) => {
    const record = providers.plugin(c.req.param("id"));
    if (!record.provider) {
      throw new ApiError(
        409,
        "CONFLICT",
        `${record.manifest.name} is turned off`,
      );
    }
    return c.json(await record.provider.runAction(c.req.param("actionId")));
  });

  app.delete("/plugins/:id", async (c) => {
    await removePlugin(config, providers, c.req.param("id"));
    return c.json({ removed: true });
  });

  return app;
}

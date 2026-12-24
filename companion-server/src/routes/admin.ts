import { Hono } from "hono";
import { MAX_ARCHIVE_BYTES } from "../admin/plugins";
import { describeSettings, updateSettings } from "../admin/settings";
import { WorkflowEditor } from "../admin/workflows";
import type { AppContext } from "../app";
import { ApiError, conflict, errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import type { PluginRecord } from "../providers/registry";

const log = logger("admin");

async function jsonBody(
  request: Request,
  options: { optional?: boolean } = {},
): Promise<Record<string, unknown>> {
  const text = await request.text();
  if (options.optional && !text.trim()) return {};
  try {
    const parsed: unknown = JSON.parse(text);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    // fall through
  }
  throw invalidInput("Body must be a JSON object");
}

const flag = (value: unknown) => value === true || value === "true";

/**
 * `/v1/admin/*`: server settings, workflow files and plugin management for
 * the app. Same authentication as the rest of the API; what could widen
 * access (tokens, shell steps, plugin install itself, CORS, the GitHub
 * token) stays in config.toml / env.
 */
export function adminRoutes(ctx: AppContext) {
  const app = new Hono();
  const { config, providers, plugins } = ctx;

  const settingsBody = () => ({
    settings: describeSettings(config),
    fixed: {
      allowShellSteps: config.workflows.allowShellSteps,
      allowPluginInstall: config.providers.allowPluginInstall,
      githubToken: Boolean(config.providers.githubToken),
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
    const body = await jsonBody(c.req.raw, { optional: true });
    const force = body.force === true;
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

  // Workflow files: presets are read-only, custom files live in
  // ${DATA_DIR}/workflows. Changes reload the workflow list at once.
  const workflows = new WorkflowEditor(ctx);

  app.get("/workflows", async (c) => c.json(await workflows.list()));

  // { yaml } or { document }, and the edited custom file's name, if any.
  app.post("/workflows/validate", async (c) =>
    c.json(workflows.validate(await jsonBody(c.req.raw))),
  );

  app.get("/workflows/:source/:file", async (c) =>
    c.json(await workflows.detail(c.req.param("source"), c.req.param("file"))),
  );

  // { yaml } or { document }, and { force } to go ahead of queued or
  // running runs of the workflow.
  app.put("/workflows/custom/:file", async (c) =>
    c.json(
      await workflows.save(c.req.param("file"), await jsonBody(c.req.raw)),
    ),
  );

  app.delete("/workflows/custom/:file", async (c) =>
    c.json(
      await workflows.remove(c.req.param("file"), flag(c.req.query("force"))),
    ),
  );

  app.on(["PUT", "DELETE"], "/workflows/preset/:file", () => {
    throw new ApiError(
      403,
      "READ_ONLY",
      "Built-in presets cannot be changed; a custom workflow with the same id replaces one",
    );
  });

  const view = async (record: PluginRecord) => {
    const info = record.provider?.info() ?? null;
    const { manifest } = record;
    const id = manifest.id;
    const saved = await plugins.savedVersions(id);
    return {
      id,
      name: manifest.name,
      version: manifest.version,
      description: manifest.description,
      homepage: manifest.homepage,
      source: record.source,
      location: record.location,
      repository: record.repository,
      installedTag: record.provenance?.tag ?? null,
      sha256: record.provenance?.sha256 ?? null,
      installedAt: record.provenance?.installedAt ?? null,
      pinned: record.pinned,
      overridesBundled: record.overridesBundled,
      removable: record.location === "installed" && !record.linked,
      enabled: record.enabled,
      status: info?.status ?? null,
      message: info?.message ?? null,
      capabilities: manifest.capabilities,
      requiresServices: manifest.requiresServices,
      engines: manifest.engines,
      settings: manifest.settings.map(({ sharedWith: _, ...spec }) => spec),
      values: await providers.settings.view(id, manifest.settings),
      actions: manifest.actions,
      update: plugins.updateFor(id),
      updateError: plugins.updateError(id),
      previousVersions: saved.map((version) => ({
        version: version.version,
        savedAt: version.savedAt,
      })),
      busy: plugins.busy(id),
    };
  };

  const result = async (outcome: {
    record: PluginRecord;
    warnings: string[];
  }) => ({ ...(await view(outcome.record)), warnings: outcome.warnings });

  app.get("/plugins", async (c) =>
    c.json({
      plugins: await Promise.all(providers.plugins().map(view)),
      errors: providers.pluginErrors,
      installAllowed: plugins.installAllowed,
      maxArchiveBytes: MAX_ARCHIVE_BYTES,
      updatesCheckedAt: plugins.lastCheck,
      autoUpdate: config.providers.autoUpdate,
      githubToken: Boolean(config.providers.githubToken),
    }),
  );

  // Body: multipart `file`, or the raw archive bytes.
  app.post("/plugins", async (c) => {
    const length = Number(c.req.header("content-length") ?? 0);
    if (length > MAX_ARCHIVE_BYTES + 64 * 1024) {
      throw new ApiError(
        413,
        "PAYLOAD_TOO_LARGE",
        "The archive is larger than 100 MB",
      );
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
    const outcome = await plugins.installArchive(bytes, {
      replace: flag(c.req.query("replace")),
      force: flag(c.req.query("force")),
    });
    return c.json(await result(outcome), 201);
  });

  // { repo, version?, prerelease?, subdir?, replace?, force? }
  app.post("/plugins/github", async (c) => {
    const body = await jsonBody(c.req.raw);
    if (typeof body.repo !== "string") {
      throw invalidInput("Body needs { repo }");
    }
    const outcome = await plugins.installFromGitHub({
      repo: body.repo,
      version: typeof body.version === "string" ? body.version : null,
      prerelease: body.prerelease === true,
      subdir: body.subdir as string | null | undefined,
      replace: body.replace === true,
      force: body.force === true,
    });
    return c.json(await result(outcome), 201);
  });

  app.get("/plugins/github/releases", async (c) =>
    c.json(
      await plugins.githubReleases(
        c.req.query("repo") ?? "",
        flag(c.req.query("refresh")),
      ),
    ),
  );

  // Tries versions that did not start on an earlier reload again.
  app.post("/plugins/rescan", async (c) => {
    const changed = await providers.rescan({ retryFailed: true });
    return c.json({
      changed,
      plugins: await Promise.all(providers.plugins().map(view)),
      errors: providers.pluginErrors,
    });
  });

  app.get("/plugins/updates", async (c) => {
    if (flag(c.req.query("refresh")) || !plugins.lastCheck) {
      await plugins.checkUpdates(flag(c.req.query("refresh")));
    }
    return c.json(plugins.updatesView());
  });

  // "Update all": every update that is not pinned. { force? }
  app.post("/plugins/updates", async (c) => {
    const body = await jsonBody(c.req.raw, { optional: true });
    const results = await plugins.updateAll({ force: body.force === true });
    return c.json({ results, ...plugins.updatesView() });
  });

  app.get("/plugins/:id/versions", async (c) =>
    c.json(
      await plugins.versions(c.req.param("id"), flag(c.req.query("refresh"))),
    ),
  );

  // { version?, force? }: the latest release, or a chosen one.
  app.post("/plugins/:id/update", async (c) => {
    const body = await jsonBody(c.req.raw, { optional: true });
    const outcome = await plugins.update(c.req.param("id"), {
      version: typeof body.version === "string" ? body.version : null,
      force: body.force === true,
    });
    return c.json(await result(outcome));
  });

  // { version, force? }
  app.post("/plugins/:id/rollback", async (c) => {
    const body = await jsonBody(c.req.raw);
    if (typeof body.version !== "string" || !body.version) {
      throw invalidInput("Body needs { version }");
    }
    const outcome = await plugins.rollback(c.req.param("id"), body.version, {
      force: body.force === true,
    });
    return c.json(await result(outcome));
  });

  // Changes that stop a plugin (turning it off, settings, a restart, a
  // removal) answer PLUGIN_BUSY while runs download through it; `force`
  // goes ahead and stops those downloads.

  // { enabled?, pinned?, force? }
  app.patch("/plugins/:id", async (c) => {
    const body = await jsonBody(c.req.raw);
    const hasEnabled = typeof body.enabled === "boolean";
    const hasPinned = typeof body.pinned === "boolean";
    if (!hasEnabled && !hasPinned) {
      throw invalidInput("Body needs { enabled } or { pinned } (booleans)");
    }
    const record = await providers.patch(
      c.req.param("id"),
      {
        enabled: hasEnabled ? (body.enabled as boolean) : undefined,
        pinned: hasPinned ? (body.pinned as boolean) : undefined,
      },
      { force: body.force === true },
    );
    return c.json(await view(record));
  });

  // { values, force? }: settings arrive in `initialize`, so the plugin
  // restarts to read them.
  app.put("/plugins/:id/settings", async (c) => {
    const body = await jsonBody(c.req.raw);
    const values = body.values;
    if (!values || typeof values !== "object" || Array.isArray(values)) {
      throw invalidInput("Body needs { values }");
    }
    const record = await providers.saveSettings(
      c.req.param("id"),
      values as Record<string, unknown>,
      { force: body.force === true },
    );
    return c.json(await view(record));
  });

  // { force? } or ?force=
  app.post("/plugins/:id/restart", async (c) => {
    const body = await jsonBody(c.req.raw, { optional: true });
    const record = await providers.restart(c.req.param("id"), {
      force: body.force === true || flag(c.req.query("force")),
    });
    return c.json(await view(record));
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
    // Body (optional): { inputs?, step? }. Older apps send none.
    const body = (await c.req.json().catch(() => ({}))) as {
      inputs?: unknown;
      step?: unknown;
    } | null;
    return c.json(
      await record.provider.runAction(c.req.param("actionId"), {
        inputs: body?.inputs,
        step: body?.step,
      }),
    );
  });

  app.delete("/plugins/:id", async (c) => {
    await plugins.remove(c.req.param("id"), {
      force: flag(c.req.query("force")),
    });
    return c.json({ removed: true });
  });

  return app;
}

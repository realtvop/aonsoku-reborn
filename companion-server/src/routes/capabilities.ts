import { Hono } from "hono";
import type { AppContext } from "../app";
import { type AuthGuard, guardedAuth } from "../http/auth";
import { SERVER_VERSION } from "../version";

/**
 * Public discovery of what this server offers. Unauthenticated callers get
 * the module switches only; `authenticated` lets a client check its token.
 */
export function capabilityRoutes(ctx: AppContext, guard: AuthGuard) {
  const app = new Hono();
  app.get("/capabilities", async (c) => {
    const { config } = ctx;
    // Throttled like the API, so this cannot be used to guess tokens.
    const authenticated = await guardedAuth(c.req.raw, c.env, guard);
    const modes = ["bearer", ...(ctx.identity.enabled ? ["navidrome"] : [])];
    return c.json({
      serverVersion: SERVER_VERSION,
      auth: { required: true, modes, authenticated },
      modules: {
        discovery: { enabled: config.modules.discovery },
        workflow: {
          enabled: config.modules.workflow,
          allowShellSteps: config.workflows.allowShellSteps,
        },
        library: {
          enabled: config.modules.library && config.musicDir !== null,
          readOnly: config.library.readOnly,
          tagEditing: authenticated ? await ctx.tags.available() : undefined,
        },
        acquisition: {
          enabled: ctx.acquisitions.unavailableReason() === null,
          reason: authenticated ? ctx.acquisitions.unavailableReason() : null,
        },
      },
      navidrome: { scanConfigured: ctx.scanner.configured },
      // Plugins with an update from GitHub, so clients can show a badge.
      admin: authenticated
        ? { pluginUpdates: ctx.plugins.updateCount }
        : undefined,
      providers: authenticated
        ? ctx.providers.list().map((provider) => ({
            ...provider,
            recommendedWorkflowId: ctx.providers.get(provider.id)
              .recommendedWorkflowId,
          }))
        : [],
    });
  });
  return app;
}

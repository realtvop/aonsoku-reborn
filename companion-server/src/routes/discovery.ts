import { Hono } from "hono";
import type { AppContext } from "../app";
import { ApiError, errorMessage, invalidInput } from "../http/errors";
import { proxyMedia, serveFile } from "../http/range";
import type { MediaLocation, SearchType } from "../providers/types";
import { mimeForPath } from "../util/fs";

function moduleGuard(ctx: AppContext) {
  if (!ctx.config.modules.discovery) {
    throw new ApiError(
      404,
      "MODULE_DISABLED",
      "The discovery module is disabled",
    );
  }
}

async function serveLocation(request: Request, location: MediaLocation) {
  if ("path" in location) {
    return serveFile(
      request,
      location.path,
      location.mimeType ?? mimeForPath(location.path),
    );
  }
  return proxyMedia(
    request,
    location.url,
    location.headers ?? {},
    location.mimeType,
  );
}

export function discoveryRoutes(ctx: AppContext) {
  const app = new Hono();
  app.use("*", async (_c, next) => {
    moduleGuard(ctx);
    await next();
  });

  app.get("/search", async (c) => {
    const query = (c.req.query("q") ?? "").trim();
    if (!query) throw invalidInput("q is required");
    if (query.length > 500) throw invalidInput("q is too long");
    const typeParam = c.req.query("type") ?? "track";
    if (
      typeParam !== "track" &&
      typeParam !== "album" &&
      typeParam !== "playlist"
    ) {
      throw invalidInput("type must be track, album or playlist");
    }
    const type = typeParam as SearchType;
    const limit = Math.min(
      Math.max(Number(c.req.query("limit") ?? 20) || 20, 1),
      50,
    );
    const requested = (c.req.query("providers") ?? "")
      .split(",")
      .map((id) => id.trim())
      .filter(Boolean);
    const all = ctx.providers.list().filter((p) => p.supportsSearch);
    const chosen =
      requested.length > 0
        ? all.filter((p) => requested.includes(p.id))
        : all.filter((p) => p.status !== "unavailable");
    const unknown = requested.filter((id) => !all.some((p) => p.id === id));

    const timeoutMs = ctx.config.discovery.searchTimeoutMs;
    const settled = await Promise.all(
      chosen.map(async (info) => {
        const provider = ctx.providers.get(info.id);
        const signal = AbortSignal.any([
          c.req.raw.signal,
          AbortSignal.timeout(timeoutMs),
        ]);
        try {
          const items = await Promise.race([
            provider.search(query, { type, limit, signal }),
            new Promise<never>((_, reject) =>
              signal.addEventListener(
                "abort",
                () => reject(new Error("timeout")),
                { once: true },
              ),
            ),
          ]);
          return { provider: info.id, items, error: null };
        } catch (error) {
          const code = signal.aborted
            ? "TIMEOUT"
            : error instanceof ApiError
              ? error.code
              : "UPSTREAM_ERROR";
          return {
            provider: info.id,
            items: [],
            error: { provider: info.id, code, message: errorMessage(error) },
          };
        }
      }),
    );

    const results = settled.flatMap(({ provider, items }) => {
      if (items.length === 0 || !ctx.providers.has(provider)) return [];
      const source = ctx.providers.get(provider);
      const imported = ctx.store.importedIds(
        provider,
        items.map((item) => item.externalId),
      );
      const recommended = source.recommendedWorkflowId;
      const workflows = ctx.config.modules.workflow
        ? ctx.runs.discoveryWorkflows(provider, recommended)
        : () => [];
      return items.map((item) => ({
        provider,
        externalId: item.externalId,
        type: item.type,
        title: item.title,
        artist: item.artist,
        album: item.album,
        durationSec: item.durationSec,
        artworkUrl: item.artworkUrl
          ? `/v1/discovery/artwork?provider=${encodeURIComponent(provider)}&id=${encodeURIComponent(item.externalId)}`
          : null,
        sourceUrl: item.sourceUrl,
        qualityHint: item.qualityHint,
        supportsInstantPreview:
          item.supportsInstantPreview && source.info().supportsInstantPreview,
        recommendedWorkflowId: recommended,
        downloadWorkflowIds: workflows(item),
        inLibrary: imported.has(item.externalId),
      }));
    });
    const providerErrors = [
      ...settled.flatMap((entry) => (entry.error ? [entry.error] : [])),
      ...unknown.map((id) => ({
        provider: id,
        code: "NOT_FOUND",
        message: "Unknown provider",
      })),
    ];
    return c.json({ query, results, providerErrors });
  });

  const previewHandler = async (c: {
    req: { query: (k: string) => string | undefined; raw: Request };
  }) => {
    const providerId = c.req.query("provider");
    const externalId = c.req.query("externalId");
    if (!providerId || !externalId)
      throw invalidInput("provider and externalId are required");
    const provider = ctx.providers.get(providerId);
    if (!provider.info().supportsInstantPreview) {
      throw new ApiError(
        400,
        "INVALID_INPUT",
        "This provider has no instant preview",
      );
    }
    const location = await provider.preview(externalId, c.req.raw.signal);
    return serveLocation(c.req.raw, location);
  };
  app.get("/preview", (c) => previewHandler(c));
  app.on("HEAD", "/preview", (c) => previewHandler(c));

  app.get("/artwork", async (c) => {
    const providerId = c.req.query("provider");
    const externalId = c.req.query("id");
    if (!providerId || !externalId)
      throw invalidInput("provider and id are required");
    const provider = ctx.providers.get(providerId);
    const location = await provider.artwork(externalId, c.req.raw.signal);
    if (!location) throw new ApiError(404, "NOT_FOUND", "No artwork");
    const response = await serveLocation(c.req.raw, location);
    const headers = new Headers(response.headers);
    headers.set("cache-control", "private, max-age=86400");
    return new Response(response.body, { status: response.status, headers });
  });

  return app;
}

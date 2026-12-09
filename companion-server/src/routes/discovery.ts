import { Hono } from "hono";
import type { AppContext } from "../app";
import {
  applyListening,
  excludeSongs,
  mixTracks,
  type StationSession,
  StationSessions,
  type StationSpec,
  seenIds,
} from "../discovery/stations";
import { ApiError, errorMessage, invalidInput } from "../http/errors";
import { proxyMedia, serveFile } from "../http/range";
import {
  type FeedPage,
  type FeedSection,
  LOOKUP_KINDS,
  type LookupKind,
  type MediaLocation,
  type Provider,
  type SearchItem,
  type SearchType,
  STANDARD_FEEDS,
  type StationFeedback,
  type StationSeeds,
} from "../providers/types";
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

/** Items on Explore's landing page, per section. */
const EXPLORE_LIMIT = 12;
const FEED_CACHE_ENTRIES = 200;
/** For You follows the listener; charts and the rest change slowly. */
const feedTtlMs = (feed: string) =>
  feed === "for-you" ? 15 * 60_000 : 30 * 60_000;

/** Tracks a station answer holds unless the client asks for another count. */
const STATION_TRACKS = 8;
const STATIONS_TTL_MS = 30 * 60_000;

interface ProviderFailure {
  provider: string;
  code: string;
  message: string;
}

/**
 * Runs one provider call with the discovery timeout; a failure becomes a
 * `providerErrors` entry instead of failing the answer.
 */
async function isolated<T>(
  ctx: AppContext,
  provider: string,
  request: Request,
  task: (signal: AbortSignal) => Promise<T>,
): Promise<
  { value: T; error: null } | { value: null; error: ProviderFailure }
> {
  const signal = AbortSignal.any([
    request.signal,
    AbortSignal.timeout(ctx.config.discovery.searchTimeoutMs),
  ]);
  try {
    const value = await Promise.race([
      task(signal),
      new Promise<never>((_, reject) =>
        signal.addEventListener("abort", () => reject(new Error("timeout")), {
          once: true,
        }),
      ),
    ]);
    return { value, error: null };
  } catch (error) {
    const code = signal.aborted
      ? "TIMEOUT"
      : error instanceof ApiError
        ? error.code
        : "UPSTREAM_ERROR";
    return {
      value: null,
      error: { provider, code, message: errorMessage(error) },
    };
  }
}

export function discoveryRoutes(ctx: AppContext) {
  const app = new Hono();
  app.use("*", async (_c, next) => {
    moduleGuard(ctx);
    await next();
  });

  /** A provider's items as the API lists them, the same in every answer. */
  const shape = (provider: string, items: SearchItem[]) => {
    if (items.length === 0 || !ctx.providers.has(provider)) return [];
    const source = ctx.providers.get(provider);
    const info = source.info();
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
        item.supportsInstantPreview && info.supportsInstantPreview,
      recommendedWorkflowId: recommended,
      downloadWorkflowIds: workflows(item),
      inLibrary: imported.has(item.externalId),
      artistId:
        item.artistId && info.lookup.includes("artist") ? item.artistId : null,
      releaseDate: item.releaseDate,
      trackCount: item.trackCount,
      trackNumber: item.trackNumber,
      description: item.description,
    }));
  };

  const shapeSections = (
    provider: string,
    feed: string | null,
    sections: FeedSection[],
    limit: number | null,
  ) =>
    sections.map((section) => ({
      provider,
      feed,
      id: section.id,
      title: section.title,
      subtitle: section.subtitle,
      layout: section.layout,
      items: shape(
        provider,
        limit === null ? section.items : section.items.slice(0, limit),
      ),
      more:
        feed && section.more ? { provider, feed, cursor: section.more } : null,
    }));

  // Feed answers, by provider, generation, feed, cursor and limit.
  const feedCache = new Map<string, { expires: number; page: FeedPage }>();
  const cachedFeed = async (
    source: Provider,
    feed: string,
    cursor: string | null,
    limit: number,
    signal: AbortSignal,
    refresh: boolean,
  ): Promise<FeedPage> => {
    if (!source.feed) throw new ApiError(404, "NOT_FOUND", "No such feed");
    const key = [source.id, source.generation ?? 0, feed, cursor ?? "", limit]
      .map(String)
      .join("\0");
    const now = Date.now();
    const hit = feedCache.get(key);
    if (hit && hit.expires > now && !refresh) return hit.page;
    const page = await source.feed(feed, { cursor, limit, signal });
    feedCache.delete(key);
    feedCache.set(key, { expires: now + feedTtlMs(feed), page });
    while (feedCache.size > FEED_CACHE_ENTRIES) {
      const oldest = feedCache.keys().next().value;
      if (oldest === undefined) break;
      feedCache.delete(oldest);
    }
    return page;
  };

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

    const results = settled.flatMap(({ provider, items }) =>
      shape(provider, items),
    );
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

  // Explore's landing: every provider's feeds, standard ones first in their
  // order, then the plugins' own, a few items per section.
  app.get("/explore", async (c) => {
    const refresh = c.req.query("refresh") === "1";
    const providers = ctx.providers
      .list()
      .filter((info) => info.status !== "unavailable" && info.feeds.length);
    const calls = [
      ...STANDARD_FEEDS.flatMap((feed) =>
        providers
          .filter((info) => info.feeds.includes(feed))
          .map((info) => ({ provider: info.id, feed: feed as string })),
      ),
      ...providers.flatMap((info) =>
        info.feeds
          .filter((feed) => feed.startsWith("x-"))
          .map((feed) => ({ provider: info.id, feed })),
      ),
    ];
    const answers = await Promise.all(
      calls.map(async ({ provider, feed }) => ({
        provider,
        feed,
        ...(await isolated(ctx, provider, c.req.raw, (signal) =>
          cachedFeed(
            ctx.providers.get(provider),
            feed,
            null,
            EXPLORE_LIMIT,
            signal,
            refresh,
          ),
        )),
      })),
    );
    return c.json({
      sections: answers.flatMap(({ provider, feed, value }) =>
        value
          ? shapeSections(provider, feed, value.sections, EXPLORE_LIMIT).filter(
              (section) => section.items.length > 0,
            )
          : [],
      ),
      providerErrors: answers.flatMap(({ error }) => (error ? [error] : [])),
    });
  });

  // A section's See all page, one page at a time.
  app.get("/feeds/:provider/:feed", async (c) => {
    const { provider, feed } = c.req.param();
    const source = ctx.providers.get(provider);
    if (!source.info().feeds.includes(feed)) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no such feed");
    }
    const cursor = c.req.query("cursor") || null;
    if (cursor && cursor.length > 512) throw invalidInput("cursor is too long");
    const limit = Math.min(
      Math.max(Number(c.req.query("limit") ?? 50) || 50, 1),
      100,
    );
    const page = await cachedFeed(
      source,
      feed,
      cursor,
      limit,
      c.req.raw.signal,
      c.req.query("refresh") === "1",
    );
    return c.json({
      provider,
      feed,
      title: page.title,
      sections: shapeSections(provider, feed, page.sections, null),
      nextCursor: page.nextCursor,
    });
  });

  // Every provider's stations, cached like a feed.
  const stationsCache = new Map<
    string,
    { expires: number; items: SearchItem[] }
  >();
  app.get("/stations", async (c) => {
    const refresh = c.req.query("refresh") === "1";
    const providers = ctx.providers
      .list()
      .filter((info) => info.status !== "unavailable" && info.stations);
    const answers = await Promise.all(
      providers.map(async (info) => ({
        provider: info.id,
        ...(await isolated(ctx, info.id, c.req.raw, async (signal) => {
          const source = ctx.providers.get(info.id);
          if (!source.stations) return [];
          const key = `${info.id}\0${source.generation ?? 0}`;
          const hit = stationsCache.get(key);
          if (hit && hit.expires > Date.now() && !refresh) return hit.items;
          const items = await source.stations(signal);
          stationsCache.set(key, {
            expires: Date.now() + STATIONS_TTL_MS,
            items,
          });
          return items;
        })),
      })),
    );
    return c.json({
      stations: answers.flatMap(({ provider, value }) =>
        value ? shape(provider, value) : [],
      ),
      providerErrors: answers.flatMap(({ error }) => (error ? [error] : [])),
    });
  });

  // The next tracks of a provider station or of Discovery Station. The body
  // names the station each time, so an ended session starts again.
  const sessions = new StationSessions();
  app.post("/stations/next", async (c) => {
    const body = parseStationRequest(await c.req.json().catch(() => null));
    let session = body.sessionId ? sessions.get(body.sessionId) : null;
    if (session && !sameStation(session.spec, body.spec)) session = null;
    if (!session) {
      session = sessions.create(body.spec);
      excludeSongs(session, body.exclude);
    }
    applyListening(session, body.history, body.feedback);

    const answers =
      session.spec.kind === "station"
        ? [await providerStation(session, session.spec, body, c.req.raw)]
        : await discoveryStation(session, body.limit, c.req.raw);
    const picked = mixTracks(
      session,
      answers.flatMap(({ provider, value }) =>
        value ? [{ provider, items: value }] : [],
      ),
      body.limit,
    );
    // Shape per provider, keeping the mixed order.
    const shaped = new Map<string, ReturnType<typeof shape>>();
    for (const provider of new Set(picked.map((entry) => entry.provider))) {
      shaped.set(
        provider,
        shape(
          provider,
          picked
            .filter((entry) => entry.provider === provider)
            .map((entry) => entry.item),
        ),
      );
    }
    return c.json({
      sessionId: session.id,
      tracks: picked.map(({ provider }) => {
        const list = shaped.get(provider);
        const next = list?.shift();
        if (!next) throw new Error("station shaping lost a track");
        return next;
      }),
      providerErrors: answers.flatMap(({ error }) => (error ? [error] : [])),
    });
  });

  const providerStation = async (
    session: StationSession,
    spec: Extract<StationSpec, { kind: "station" }>,
    body: StationRequest,
    request: Request,
  ) => {
    const source = ctx.providers.get(spec.provider);
    if (!source.stationNext || !source.info().stations) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no stations");
    }
    const stationNext = source.stationNext.bind(source);
    const answer = await isolated(ctx, spec.provider, request, (signal) =>
      stationNext(spec.stationId, {
        session: session.pluginSession,
        history: seenIds(session, spec.provider),
        feedback: body.feedback
          .filter((entry) => entry.provider === spec.provider)
          .map(({ externalId, signal }) => ({ externalId, signal })),
        limit: body.limit,
        signal,
      }),
    );
    if (answer.value) session.pluginSession = answer.value.session;
    if (answer.error && answer.error.code === "NOT_FOUND") {
      throw new ApiError(404, "NOT_FOUND", answer.error.message);
    }
    return {
      provider: spec.provider,
      value: answer.value?.tracks ?? null,
      error: answer.error,
    };
  };

  const discoveryStation = async (
    session: StationSession,
    limit: number,
    request: Request,
  ) => {
    const providers = ctx.providers
      .list()
      .filter((info) => info.status !== "unavailable" && info.recommend);
    if (providers.length === 0) {
      throw new ApiError(
        404,
        "NOT_FOUND",
        "No provider recommends tracks for Discovery Station",
      );
    }
    const seeds = session.seeds;
    return Promise.all(
      providers.map(async (info) => ({
        provider: info.id,
        ...(await isolated(ctx, info.id, request, (signal) => {
          const source = ctx.providers.get(info.id);
          if (!source.recommend) return Promise.resolve([]);
          // Twice what is asked, since the mixer drops repeats.
          return source.recommend(seeds, {
            exclude: seenIds(session, info.id),
            limit: limit * 2,
            signal,
          });
        })),
      })),
    );
  };

  // A provider's album, artist or playlist page.
  app.get("/items/:provider/:kind/:externalId", async (c) => {
    const { provider, kind, externalId } = c.req.param();
    if (!LOOKUP_KINDS.includes(kind as LookupKind)) {
      throw invalidInput("kind must be album, artist or playlist");
    }
    if (externalId.length > 512) throw invalidInput("externalId is too long");
    const source = ctx.providers.get(provider);
    if (!source.lookup || !source.info().lookup.includes(kind as LookupKind)) {
      throw new ApiError(
        404,
        "NOT_FOUND",
        `This provider has no ${kind} pages`,
      );
    }
    const page = await source.lookup(
      kind as LookupKind,
      externalId,
      c.req.raw.signal,
    );
    const [item] = shape(provider, [page.item]);
    return c.json({
      provider,
      item,
      sections: shapeSections(provider, null, page.sections, null),
    });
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

interface StationRequest {
  spec: StationSpec;
  sessionId: string | null;
  history: { provider: string; externalId: string }[];
  feedback: (StationFeedback & { provider: string })[];
  exclude: { title: string; artist: string | null }[];
  limit: number;
}

const SIGNALS = new Set(["more", "less", "skip"]);

/** The body of `POST /stations/next`, checked field by field. */
export function parseStationRequest(raw: unknown): StationRequest {
  if (!raw || typeof raw !== "object")
    throw invalidInput("A JSON body is required");
  const body = raw as Record<string, unknown>;
  const text = (value: unknown, max = 512) =>
    typeof value === "string" && value.trim() !== "" && value.length <= max
      ? value
      : null;
  const list = (value: unknown, max: number) =>
    Array.isArray(value)
      ? value
          .slice(0, max)
          .filter(
            (entry): entry is Record<string, unknown> =>
              Boolean(entry) && typeof entry === "object",
          )
      : [];
  const tracks = (value: unknown) =>
    list(value, 200).flatMap((entry) => {
      const provider = text(entry.provider);
      const externalId = text(entry.externalId);
      return provider && externalId ? [{ provider, externalId }] : [];
    });
  const songs = (value: unknown, max: number) =>
    list(value, max).flatMap((entry) => {
      const title = text(entry.title);
      return title ? [{ title, artist: text(entry.artist) }] : [];
    });

  let spec: StationSpec;
  const station = body.station as Record<string, unknown> | undefined;
  const discovery = body.discovery as Record<string, unknown> | undefined;
  if (station && discovery) {
    throw invalidInput("Give either station or discovery, not both");
  }
  if (station && typeof station === "object") {
    const provider = text(station.provider);
    const stationId = text(station.externalId);
    if (!provider || !stationId) {
      throw invalidInput("station needs provider and externalId");
    }
    spec = { kind: "station", provider, stationId };
  } else if (discovery && typeof discovery === "object") {
    const raw = (discovery.seeds ?? {}) as Record<string, unknown>;
    const seeds: StationSeeds = {
      artists: list(raw.artists, 50).flatMap((entry) => {
        const name = text(entry.name);
        return name ? [{ name }] : [];
      }),
      tracks: songs(raw.tracks, 50),
    };
    if (seeds.artists.length === 0 && seeds.tracks.length === 0) {
      throw invalidInput("Discovery Station needs an artist or track seed");
    }
    spec = { kind: "discovery", seeds };
  } else {
    throw invalidInput("station or discovery is required");
  }

  const limit = Number(body.limit ?? STATION_TRACKS);
  return {
    spec,
    sessionId: text(body.sessionId, 64),
    history: tracks(body.history),
    feedback: list(body.feedback, 200).flatMap((entry) => {
      const provider = text(entry.provider);
      const externalId = text(entry.externalId);
      const signal = entry.signal;
      return provider &&
        externalId &&
        typeof signal === "string" &&
        SIGNALS.has(signal)
        ? [
            {
              provider,
              externalId,
              signal: signal as StationFeedback["signal"],
            },
          ]
        : [];
    }),
    exclude: songs(body.exclude, 500),
    limit:
      Number.isInteger(limit) && limit >= 1
        ? Math.min(limit, 20)
        : STATION_TRACKS,
  };
}

function sameStation(a: StationSpec, b: StationSpec) {
  if (a.kind === "station" && b.kind === "station") {
    return a.provider === b.provider && a.stationId === b.stationId;
  }
  // A Discovery Station session keeps its own seeds once it started.
  return a.kind === "discovery" && b.kind === "discovery";
}

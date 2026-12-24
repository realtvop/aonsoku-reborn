import { Hono } from "hono";
import type { AppContext } from "../app";
import { albumKey } from "../catalog/identity";
import type { LocalPage, PageKind } from "../catalog/sources";
import { rankResults } from "../discovery/ranking";
import {
  applyListening,
  excludeSongs,
  pickTracks,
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
  type LookupPage,
  type MediaLocation,
  type Provider,
  type SearchItem,
  type SearchType,
  STANDARD_FEEDS,
  type StationFeedback,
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
/** For You follows the listener; the rest changes slowly. */
const feedTtlMs = (feed: string) =>
  feed === "for-you" ? 15 * 60_000 : 30 * 60_000;
/**
 * An empty answer is kept only this long: it may be a plugin that hid a
 * failure (an account token not ready yet), not a provider with nothing.
 */
const EMPTY_TTL_MS = 60_000;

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

/** A page's songs, or null when it does not say that it lists them all. */
function wholeTrackList({ item, sections }: LookupPage): SearchItem[] | null {
  const list = sections.find(({ items }) => items[0]?.type === "track");
  if (!list || list.more || item.trackCount === null) return null;
  const tracks = list.items.filter(({ type }) => type === "track");
  return tracks.length >= item.trackCount ? tracks : null;
}

export function discoveryRoutes(ctx: AppContext) {
  const app = new Hono();
  app.use("*", async (_c, next) => {
    moduleGuard(ctx);
    await next();
  });

  /**
   * A provider's items as the API lists them, the same in every answer. On
   * the page of a library artist or album, `local` tells more of them.
   */
  const shape = (
    provider: string,
    items: SearchItem[],
    local: LocalPage | null = null,
  ) => {
    if (items.length === 0 || !ctx.providers.has(provider)) return [];
    const source = ctx.providers.get(provider);
    const info = source.info();
    const songs = ctx.holdings.songs(
      provider,
      items.filter((item) => item.type === "track"),
    );
    const isHeld = (item: SearchItem, owned: number | null) =>
      (item.type === "album" || item.type === "playlist") &&
      ((owned !== null &&
        item.trackCount !== null &&
        owned >= item.trackCount) ||
        ctx.acquisitions.holds(provider, item.externalId, item.type) ||
        ctx.holdings.hasAll(provider, item));
    ctx.items.remember(provider, items);
    const recommended = source.recommendedWorkflowId;
    const workflows = ctx.config.modules.workflow
      ? ctx.runs.discoveryWorkflows(provider, recommended)
      : () => [];
    return items.map((item) => {
      const song =
        item.type === "track" ? songs.get(item.externalId) : undefined;
      const songId = local?.songs.get(item.externalId) ?? song?.songId ?? null;
      const libraryId =
        ctx.sources.libraryId(
          provider,
          item.type,
          item.canonicalId ?? item.externalId,
        ) ??
        (item.type === "album"
          ? (local?.albums.get(albumKey(item.title)) ?? null)
          : null);
      const owned =
        libraryId && item.type === "album"
          ? ctx.sources.songCount(libraryId)
          : null;
      return {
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
        inLibrary: songId !== null || (song?.inLibrary ?? isHeld(item, owned)),
        librarySongId: songId,
        libraryId,
        librarySongCount: owned,
        artistId:
          item.artistId && info.lookup.includes("artist")
            ? item.artistId
            : null,
        albumId:
          item.albumId && info.lookup.includes("album") ? item.albumId : null,
        releaseDate: item.releaseDate,
        trackCount: item.trackCount,
        trackNumber: item.trackNumber,
        discNumber: item.discNumber ?? null,
        description: item.description,
      };
    });
  };

  const shapeSections = (
    provider: string,
    feed: string | null,
    sections: FeedSection[],
    limit: number | null,
    local: LocalPage | null = null,
  ) =>
    sections.map((section) => ({
      provider,
      feed,
      id: section.id,
      title: section.title,
      subtitle: section.subtitle,
      layout: section.layout,
      role: section.role ?? null,
      items: shape(
        provider,
        limit === null ? section.items : section.items.slice(0, limit),
        local,
      ),
      more:
        feed && section.more ? { provider, feed, cursor: section.more } : null,
    }));

  const shapePage = (
    provider: string,
    page: LookupPage,
    of: { kind: PageKind; id: string } | null = null,
  ) => {
    const tracks = wholeTrackList(page);
    if (tracks) ctx.items.rememberTracks(provider, page.item, tracks);
    const local = of
      ? ctx.sources.localPage(
          of.kind,
          of.id,
          page.sections.flatMap(({ items }) =>
            items.filter(({ type }) => type === "track"),
          ),
        )
      : null;
    const [item] = shape(provider, [page.item], local);
    return {
      provider,
      item,
      sections: shapeSections(provider, null, page.sections, null, local),
    };
  };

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
    const ttl = page.sections.length > 0 ? feedTtlMs(feed) : EMPTY_TTL_MS;
    feedCache.set(key, { expires: now + ttl, page });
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

    // A provider and the one it plays from share ids: each item once, as
    // the provider that only finds music describes it.
    for (const { provider, items } of settled) {
      const media = ctx.providers.has(provider)
        ? ctx.providers.get(provider).mediaFrom
        : null;
      const other = settled.find((entry) => entry.provider === media);
      if (!other) continue;
      const ids = new Set(items.map((item) => item.externalId));
      other.items = other.items.filter((item) => !ids.has(item.externalId));
    }

    // Shaped per provider, then merged by how well each matches the query.
    const results = rankResults(
      query,
      settled.map(({ provider, items }) => {
        const shaped = shape(provider, items);
        return items.flatMap((item, index) =>
          shaped[index] ? [{ item, result: shaped[index] }] : [],
        );
      }),
    ).map(({ result }) => result);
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
      // Feeds of one provider often fail for the same reason: say it once.
      providerErrors: answers.flatMap(({ error }, index) =>
        error &&
        !answers
          .slice(0, index)
          .some(
            (other) =>
              other.error?.provider === error.provider &&
              other.error.message === error.message,
          )
          ? [error]
          : [],
      ),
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
            expires:
              Date.now() + (items.length > 0 ? STATIONS_TTL_MS : EMPTY_TTL_MS),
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

  // The next tracks of a provider station. The body names the station each
  // time, so an ended session starts again.
  const sessions = new StationSessions();
  app.post("/stations/next", async (c) => {
    const body = parseStationRequest(await c.req.json().catch(() => null));
    const { spec } = body;
    let session = body.sessionId ? sessions.get(body.sessionId) : null;
    if (
      session &&
      (session.spec.provider !== spec.provider ||
        session.spec.stationId !== spec.stationId)
    ) {
      session = null;
    }
    if (!session) {
      session = sessions.create(spec);
      excludeSongs(session, body.exclude);
    }
    applyListening(session, [...body.history, ...body.feedback]);

    const source = ctx.providers.get(spec.provider);
    if (!source.stationNext || !source.info().stations) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no stations");
    }
    const stationNext = source.stationNext.bind(source);
    const current = session;
    const answer = await isolated(ctx, spec.provider, c.req.raw, (signal) =>
      stationNext(spec.stationId, {
        session: current.pluginSession,
        history: seenIds(current, spec.provider),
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
    const tracks = pickTracks(
      session,
      spec.provider,
      answer.value?.tracks ?? [],
      body.limit,
    );
    return c.json({
      sessionId: session.id,
      tracks: shape(spec.provider, tracks),
      providerErrors: answer.error ? [answer.error] : [],
    });
  });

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
    return c.json(shapePage(provider, page));
  });

  // The source's page of an artist or album of the library, by its Navidrome
  // ID. `page` is null where no source is known to have it.
  app.get("/library/:kind/:id", async (c) => {
    const { kind, id } = c.req.param();
    if (kind !== "artist" && kind !== "album") {
      throw invalidInput("kind must be artist or album");
    }
    const found = await ctx.sources.find(
      kind,
      id,
      c.req.query("provider") || null,
    );
    const source = found && ctx.providers.get(found.provider);
    if (!found || !source?.lookup || !source.info().lookup.includes(kind)) {
      return c.json({ page: null });
    }
    const page = await source.lookup(kind, found.externalId, c.req.raw.signal);
    return c.json({ page: shapePage(source.id, page, { kind, id }) });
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
    ctx.items.markPlayed(providerId, externalId);
    return serveLocation(c.req.raw, location);
  };
  app.get("/preview", (c) => previewHandler(c));
  app.on("HEAD", "/preview", (c) => previewHandler(c));

  /** A source's icon, which the apps show on the covers of its songs. */
  app.get("/providers/:id/icon", async (c) => {
    const icon = await ctx.providers.get(c.req.param("id")).icon?.();
    if (!icon) throw new ApiError(404, "NOT_FOUND", "No icon");
    const etag = `"${Bun.hash(icon).toString(16)}"`;
    const headers = {
      "cache-control": "private, max-age=86400",
      "x-content-type-options": "nosniff",
      etag,
    };
    if (c.req.header("if-none-match") === etag)
      return new Response(null, { status: 304, headers });
    return new Response(icon as Uint8Array<ArrayBuffer>, {
      headers: { ...headers, "content-type": "image/png" },
    });
  });

  app.get("/artwork", async (c) => {
    const providerId = c.req.query("provider");
    const externalId = c.req.query("id");
    if (!providerId || !externalId)
      throw invalidInput("provider and id are required");
    const provider = ctx.providers.get(providerId);
    // A plugin may know covers only of what it listed since it started; a
    // client's history asks for older ones.
    const remembered = () => {
      const url = ctx.items.artworkUrl(providerId, externalId);
      return url ? { url } : null;
    };
    const location =
      (await provider.artwork(externalId, c.req.raw.signal).catch((error) => {
        const known = remembered();
        if (known) return known;
        throw error;
      })) ?? remembered();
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

  const station = body.station as Record<string, unknown> | undefined;
  const provider =
    station && typeof station === "object" ? text(station.provider) : null;
  const stationId =
    station && typeof station === "object" ? text(station.externalId) : null;
  if (!provider || !stationId) {
    throw invalidInput("station needs provider and externalId");
  }
  const spec: StationSpec = { provider, stationId };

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

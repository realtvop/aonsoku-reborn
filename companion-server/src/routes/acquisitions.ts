import { Hono } from "hono";
import type { AppContext } from "../app";
import type { AcquisitionRequest } from "../catalog/acquisitions";
import type { OfferedSong } from "../catalog/library-index";
import { invalidInput } from "../http/errors";
import { jsonBody } from "../http/json";
import type { SearchType } from "../providers/types";

const TYPES: SearchType[] = ["track", "album", "playlist"];
/** Songs in one offer. */
const MAX_SONGS = 1000;

/** Add to library: `/v1/acquisitions`. */
export function acquisitionRoutes(ctx: AppContext) {
  const app = new Hono();
  const { acquisitions } = ctx;

  app.get("/acquisitions", (c) => {
    const limit = Math.min(
      Math.max(Number(c.req.query("limit") ?? 100) || 100, 1),
      200,
    );
    const active = c.req.query("active") === "1";
    return c.json({ acquisitions: acquisitions.list({ active, limit }) });
  });

  app.post("/acquisitions", async (c) => {
    const request = parseRequest(await jsonBody(c.req.raw));
    return c.json(await acquisitions.request(request), 202);
  });

  app.get("/acquisitions/:id", (c) =>
    c.json(acquisitions.get(c.req.param("id"))),
  );
  app.post("/acquisitions/:id/retry", async (c) =>
    c.json(await acquisitions.retry(c.req.param("id")), 202),
  );
  app.post("/acquisitions/:id/songs", async (c) =>
    c.json(
      acquisitions.offer(
        c.req.param("id"),
        parseSongs(await jsonBody(c.req.raw)),
      ),
    ),
  );
  app.delete("/acquisitions/:id", async (c) =>
    c.json(await acquisitions.cancel(c.req.param("id"))),
  );
  return app;
}

/** Songs a client offers; ones without an ID or title are left out. */
function parseSongs({ songs }: Record<string, unknown>): OfferedSong[] {
  if (!Array.isArray(songs) || songs.length > MAX_SONGS) {
    throw invalidInput(`songs must be a list of up to ${MAX_SONGS}`);
  }
  return songs.flatMap((song: Record<string, unknown> | null) => {
    const text = (key: string) => {
      const value = song?.[key];
      return typeof value === "string" && value.length <= 1000 ? value : null;
    };
    const number = (key: string) => {
      const value = song?.[key];
      return typeof value === "number" && value > 0 ? value : null;
    };
    const id = text("id");
    const title = text("title");
    if (!id || !title) return [];
    return [
      {
        id,
        title,
        artist: text("artist"),
        album: text("album"),
        durationSec: number("durationSec"),
        sizeBytes: number("sizeBytes") ?? 0,
        suffix: text("suffix") ?? "",
      },
    ];
  });
}

function parseRequest(body: Record<string, unknown>): AcquisitionRequest {
  const { provider, externalId, type, fallback } = body;
  if (typeof provider !== "string" || !provider) {
    throw invalidInput("provider is required");
  }
  if (typeof externalId !== "string" || !externalId) {
    throw invalidInput("externalId is required");
  }
  if (externalId.length > 512) throw invalidInput("externalId is too long");
  if (!TYPES.includes(type as SearchType)) {
    throw invalidInput("type must be track, album or playlist");
  }
  const request = { provider, externalId, type: type as SearchType };
  if (fallback === undefined || fallback === null) return request;
  if (typeof fallback !== "object") {
    throw invalidInput("fallback must be an object");
  }
  const names = fallback as Record<string, unknown>;
  const text = (key: string) => {
    const value = names[key];
    if (value === undefined || value === null) return null;
    if (typeof value !== "string" || value.length > 1000) {
      throw invalidInput(`fallback.${key} must be a string`);
    }
    return value.trim() || null;
  };
  const title = text("title");
  if (!title) throw invalidInput("fallback.title is required");
  const duration = names.durationSec;
  return {
    ...request,
    fallback: {
      title,
      artist: text("artist"),
      album: text("album"),
      durationSec:
        typeof duration === "number" && duration > 0 ? duration : null,
    },
  };
}

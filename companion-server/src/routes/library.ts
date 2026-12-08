import {
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { Hono } from "hono";
import type { AppContext } from "../app";
import { ApiError, conflict, invalidInput, notFound } from "../http/errors";
import { serveFile } from "../http/range";
import { metadataToTags } from "../media/tags";
import { exists, isAudioFile, mimeForPath } from "../util/fs";
import { randomToken } from "../util/ids";
import { resolveWithin, toRelative } from "../util/paths";
import { cleanMetadata } from "../workflow/artifacts";

const HIDDEN = new Set([".trash", ".aonsoku-staging"]);

interface Entry {
  name: string;
  path: string;
  type: "directory" | "file";
  sizeBytes: number | null;
  modifiedAt: string;
  isAudio: boolean;
}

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

function relativeParam(value: unknown, name = "path"): string {
  if (typeof value !== "string") throw invalidInput(`${name} is required`);
  return value.replace(/^\/+/, "");
}

export function libraryRoutes(ctx: AppContext) {
  const app = new Hono();
  const root = () => {
    if (!ctx.config.modules.library || !ctx.config.musicDir) {
      throw new ApiError(
        404,
        "MODULE_DISABLED",
        "The library module is disabled or MUSIC_DIR is missing",
      );
    }
    return ctx.config.musicDir;
  };
  const writable = () => {
    const dir = root();
    if (ctx.config.library.readOnly)
      throw new ApiError(403, "READ_ONLY", "The library is read-only");
    return dir;
  };
  const describe = async (
    musicDir: string,
    absolute: string,
    name: string,
  ): Promise<Entry> => {
    const info = await stat(absolute);
    const isDir = info.isDirectory();
    return {
      name,
      path: toRelative(musicDir, absolute),
      type: isDir ? "directory" : "file",
      sizeBytes: isDir ? null : info.size,
      modifiedAt: info.mtime.toISOString(),
      isAudio: !isDir && isAudioFile(name),
    };
  };

  app.get("/files", async (c) => {
    const musicDir = root();
    const relative = c.req.query("path") ?? "";
    const dir = await resolveWithin(musicDir, relative);
    const info = await stat(dir).catch(() => null);
    if (!info?.isDirectory()) throw notFound("Folder not found");
    const limit = Math.min(
      Math.max(Number(c.req.query("limit") ?? 100) || 100, 1),
      500,
    );
    const offset = Math.max(Number(c.req.query("offset") ?? 0) || 0, 0);
    const query = (c.req.query("q") ?? "").trim().toLowerCase();

    let entries: Entry[] = [];
    if (query) {
      // Bounded recursive name search below `path`.
      const stack = [dir];
      let visited = 0;
      while (
        stack.length > 0 &&
        entries.length < offset + limit &&
        visited < 20_000
      ) {
        const current = stack.pop() as string;
        for (const item of await readdir(current, {
          withFileTypes: true,
        }).catch(() => [])) {
          visited += 1;
          if (item.name.startsWith(".") || HIDDEN.has(item.name)) continue;
          const absolute = path.join(current, item.name);
          if (item.isDirectory()) stack.push(absolute);
          if (item.name.toLowerCase().includes(query)) {
            entries.push(await describe(musicDir, absolute, item.name));
          }
        }
      }
    } else {
      const items = (await readdir(dir, { withFileTypes: true })).filter(
        (item) => !item.name.startsWith(".") && !HIDDEN.has(item.name),
      );
      entries = await Promise.all(
        items.map((item) =>
          describe(musicDir, path.join(dir, item.name), item.name),
        ),
      );
    }
    entries.sort((a, b) =>
      a.type === b.type
        ? a.name.localeCompare(b.name, undefined, {
            numeric: true,
            sensitivity: "base",
          })
        : a.type === "directory"
          ? -1
          : 1,
    );
    return c.json({
      path: toRelative(musicDir, dir),
      total: entries.length,
      entries: entries.slice(offset, offset + limit),
    });
  });

  app.get("/files/metadata", async (c) => {
    const musicDir = root();
    const relative = relativeParam(c.req.query("path"));
    const file = await resolveWithin(musicDir, relative);
    if (!(await stat(file).catch(() => null))?.isFile())
      throw notFound("File not found");
    const read = await ctx.tags.read(file);
    const sidecar = file.replace(/\.[^./]+$/, ".lrc");
    const lrc = (await exists(sidecar))
      ? await readFile(sidecar, "utf8")
      : null;
    const encoded = encodeURIComponent(toRelative(musicDir, file));
    return c.json({
      path: toRelative(musicDir, file),
      info: read.info,
      tags: read.tags,
      lyrics: read.lyrics,
      lrc,
      hasCover: read.hasCover,
      coverUrl: read.hasCover
        ? `/v1/library/files/cover?path=${encoded}`
        : null,
      streamUrl: `/v1/library/files/stream?path=${encoded}`,
    });
  });

  app.get("/files/cover", async (c) => {
    const musicDir = root();
    const file = await resolveWithin(
      musicDir,
      relativeParam(c.req.query("path")),
    );
    const base = path.join(os.tmpdir(), `aonsoku-cover-${randomToken(8)}`);
    const cover = await ctx.tags.extractCover(file, base);
    if (!cover) throw notFound("No embedded cover");
    try {
      const bytes = await readFile(cover.path);
      return new Response(bytes, {
        headers: {
          "Content-Type": cover.mimeType,
          "Cache-Control": "private, max-age=300",
        },
      });
    } finally {
      await rm(cover.path, { force: true });
    }
  });

  app.get("/files/stream", async (c) => {
    const musicDir = root();
    const file = await resolveWithin(
      musicDir,
      relativeParam(c.req.query("path")),
    );
    if (!isAudioFile(file)) throw invalidInput("Not an audio file");
    return serveFile(c.req.raw, file, mimeForPath(file));
  });

  app.patch("/files/metadata", async (c) => {
    const musicDir = writable();
    const body = await jsonBody(c.req.raw);
    const file = await resolveWithin(musicDir, relativeParam(body.path));
    if (!(await stat(file).catch(() => null))?.isFile())
      throw notFound("File not found");
    if (!isAudioFile(file)) throw invalidInput("Not an audio file");
    const tags = cleanMetadata((body.tags ?? {}) as Record<string, unknown>);
    delete tags.lyrics;
    await ctx.tags.write(file, {
      tags: metadataToTags(tags),
      ...(Object.hasOwn(body, "lyrics")
        ? { lyrics: typeof body.lyrics === "string" ? body.lyrics : null }
        : {}),
    });
    if (Object.hasOwn(body, "lrc")) {
      const sidecar = file.replace(/\.[^./]+$/, ".lrc");
      if (typeof body.lrc === "string" && body.lrc.trim() !== "") {
        const temporary = `${sidecar}.${randomToken(6)}.aonsoku-tmp`;
        await writeFile(temporary, body.lrc, "utf8");
        await rename(temporary, sidecar);
      } else {
        await rm(sidecar, { force: true });
      }
    }
    const scanTriggered = ctx.scanner.schedule();
    const read = await ctx.tags.read(file);
    return c.json({
      path: toRelative(musicDir, file),
      tags: read.tags,
      lyrics: read.lyrics,
      scanTriggered,
    });
  });

  app.post("/files/move", async (c) => {
    const musicDir = writable();
    const body = await jsonBody(c.req.raw);
    const from = await resolveWithin(
      musicDir,
      relativeParam(body.from, "from"),
    );
    const to = await resolveWithin(musicDir, relativeParam(body.to, "to"));
    if (from === musicDir || to === musicDir)
      throw invalidInput("Cannot move the library root");
    if (!(await exists(from))) throw notFound("Source not found");
    if (await exists(to)) throw conflict("Destination already exists");
    if (to.startsWith(`${from}${path.sep}`))
      throw invalidInput("Cannot move a folder into itself");
    await mkdir(path.dirname(to), { recursive: true });
    await rename(from, to);
    const sidecarFrom = from.replace(/\.[^./]+$/, ".lrc");
    if (isAudioFile(from) && (await exists(sidecarFrom))) {
      const sidecarTo = to.replace(/\.[^./]+$/, ".lrc");
      if (!(await exists(sidecarTo))) await rename(sidecarFrom, sidecarTo);
    }
    return c.json({
      from: toRelative(musicDir, from),
      to: toRelative(musicDir, to),
      scanTriggered: ctx.scanner.schedule(),
    });
  });

  app.delete("/files", async (c) => {
    const musicDir = writable();
    let relative = c.req.query("path");
    if (relative === undefined) {
      const body = await jsonBody(c.req.raw);
      relative = relativeParam(body.path);
    }
    const target = await resolveWithin(musicDir, relativeParam(relative));
    if (target === musicDir)
      throw invalidInput("Cannot delete the library root");
    if (!(await exists(target))) throw notFound("Not found");
    const stamp = new Date().toISOString().replace(/[:.]/g, "-");
    const trashed = path.join(
      musicDir,
      ".trash",
      stamp,
      toRelative(musicDir, target),
    );
    await mkdir(path.dirname(trashed), { recursive: true });
    await rename(target, trashed);
    const sidecar = target.replace(/\.[^./]+$/, ".lrc");
    if (isAudioFile(target) && (await exists(sidecar))) {
      await rename(sidecar, trashed.replace(/\.[^./]+$/, ".lrc"));
    }
    return c.json({
      path: toRelative(musicDir, target),
      trashedTo: toRelative(musicDir, trashed),
      scanTriggered: ctx.scanner.schedule(),
    });
  });

  app.post("/scan", async (c) => {
    root();
    if (!ctx.scanner.configured) {
      throw new ApiError(
        409,
        "SERVICE_UNAVAILABLE",
        "Navidrome is not configured",
      );
    }
    try {
      await ctx.scanner.scanNow();
    } catch (error) {
      throw new ApiError(
        502,
        "UPSTREAM_ERROR",
        "Navidrome rejected startScan",
        {
          reason: String(error),
        },
      );
    }
    return c.json({ scanTriggered: true });
  });

  return app;
}

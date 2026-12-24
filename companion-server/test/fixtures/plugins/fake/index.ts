// Test plugin speaking the companion NDJSON protocol over stdio.
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

const send = (message: unknown) =>
  process.stdout.write(`${JSON.stringify(message)}\n`);

const calls = { feed: 0 };
/** Set by the "freeze" search: the plugin stops reading its input. */
let frozen = false;

async function handle(
  id: number,
  method: string,
  params: Record<string, unknown>,
) {
  switch (method) {
    case "health":
      return send({ id, result: { status: "healthy" } });
    case "search": {
      const query = String(params.query);
      if (query === "crash") process.exit(3);
      if (query === "crash-later") {
        await Bun.sleep(300);
        process.exit(3);
      }
      if (query === "hang") return;
      if (query === "freeze") {
        frozen = true;
        return;
      }
      if (query === "pid")
        return send({
          id,
          result: {
            items: [{ externalId: "pid", title: String(process.pid) }],
          },
        });
      if (query === "fail")
        return send({
          id,
          error: { code: "NOPE", message: "upstream said no" },
        });
      if (query === "garbage") process.stdout.write("this is not json\n");
      return send({
        id,
        result: {
          items: [
            {
              externalId: "one",
              title: `Result for ${query}`,
              artist: "Tester",
              durationSec: 3,
            },
            { title: "missing id is dropped" },
          ],
        },
      });
    }
    case "feed": {
      if (params.feed === "x-picks") {
        if (params.cursor === "fail")
          return send({ id, error: { code: "NOPE", message: "no picks" } });
        return send({
          id,
          result: {
            title: "Picks",
            sections: [
              {
                id: "picks",
                title: "Picks",
                layout: "grid",
                items: [
                  {
                    externalId: "al-1",
                    type: "album",
                    title: "An Album",
                    artistId: "ar-1",
                  },
                ],
              },
            ],
            nextCursor: null,
          },
        });
      }
      calls.feed++;
      const offset = Number(params.cursor ?? 0) || 0;
      const limit = Number(params.limit);
      const items = Array.from({ length: limit }, (_, i) => ({
        externalId: `chart-${offset + i}`,
        type: "track",
        title: `Chart song ${offset + i + 1}`,
        artist: "Tester",
        trackNumber: offset + i + 1,
      }));
      return send({
        id,
        result: {
          sections: [
            // The call count shows whether the server answered from its cache.
            {
              id: "songs",
              title: `Top songs ${calls.feed}`,
              layout: "chart",
              items,
              more: String(offset + limit),
            },
            { id: "empty", title: "Nothing", items: [] },
            { title: "no items is dropped" },
          ],
          nextCursor: String(offset + limit),
        },
      });
    }
    case "identify":
      // The lookup below lists the two songs of every album it is asked for.
      return send({
        id,
        result: {
          songs: (params.isrcs as string[]).flatMap((isrc) => {
            const n = /^FAKE0000000(\d)$/.exec(isrc)?.[1];
            return n
              ? [
                  {
                    isrc,
                    externalId: `t-${n}`,
                    durationSec: 180,
                    artistIds: ["ar-1"],
                    albumId: "al-1",
                    albumTitle: "An Album",
                    albumTrackCount: 2,
                  },
                ]
              : [];
          }),
        },
      });
    case "stations":
      return send({
        id,
        result: {
          stations: [
            {
              externalId: "st-1",
              type: "station",
              title: "Fake Radio",
              supportsInstantPreview: false,
            },
            { title: "missing id is dropped" },
          ],
        },
      });
    case "stationNext": {
      // Each call is one page further; the first track repeats one already
      // played, which the server drops.
      const page = Number(params.session ?? 0) + 1;
      const history = (params.history as string[]) ?? [];
      const limit = Number(params.limit);
      return send({
        id,
        result: {
          session: String(page),
          tracks: [
            ...history.slice(0, 1).map((played) => ({
              externalId: played,
              title: "Played already",
              artist: "Radio",
            })),
            ...Array.from({ length: limit }, (_, n) => ({
              externalId: `s${page}-${n + 1}`,
              title: `Station song ${page}.${n + 1}`,
              artist: "Radio",
              durationSec: 200,
            })),
          ],
        },
      });
    }
    case "lookup":
      if (params.externalId === "missing")
        return send({
          id,
          error: { code: "NOT_FOUND", message: "no such album" },
        });
      return send({
        id,
        result: {
          item: {
            externalId: params.externalId,
            type: params.kind,
            title: "An Album",
            artist: "Tester",
            artistId: "ar-1",
            releaseDate: "2024-05-01",
            trackCount: 2,
            description: "Notes",
          },
          sections: [
            {
              id: "tracks",
              title: "Tracks",
              layout: "list",
              items: [1, 2].map((n) => ({
                externalId: `t-${n}`,
                title: `Track ${n}`,
                artist: "Tester",
                trackNumber: n,
                durationSec: 180,
              })),
            },
          ],
        },
      });
    case "preview":
      if (params.externalId === "escape")
        return send({ id, result: { path: "/etc/hosts" } });
      return send({
        id,
        result: { path: "media/preview.bin", mimeType: "audio/mpeg" },
      });
    case "artwork":
      return send({ id, result: null });
    case "download": {
      const workDir = String(params.workDir);
      const p = params.params as Record<string, unknown>;
      send({
        method: "log",
        params: { callId: id, stream: "stdout", line: "downloading" },
      });
      send({ method: "progress", params: { callId: id, progress: 50 } });
      if (p.mode === "escape")
        return send({ id, result: { files: [{ path: "/etc/hosts" }] } });
      if (p.mode === "slow" || String(p.title).endsWith("slow"))
        await Bun.sleep(30_000);
      mkdirSync(workDir, { recursive: true });
      const file = path.join(workDir, "track.mp3");
      writeFileSync(file, Buffer.alloc(4096, 7));
      return send({
        id,
        result: {
          files: [
            {
              path: file,
              externalId:
                typeof p.externalId === "string" ? p.externalId : "one",
              metadata: {
                title: String(p.title ?? "Song"),
                artist: "Tester",
                album: "Fixtures",
                trackNumber: 3,
              },
            },
          ],
        },
      });
    }
    default:
      return send({ id, error: { code: "UNKNOWN", message: method } });
  }
}

let buffer = "";
process.stdin.on("data", (chunk) => {
  buffer += chunk.toString();
  let newline = buffer.indexOf("\n");
  while (newline >= 0) {
    const line = buffer.slice(0, newline);
    buffer = buffer.slice(newline + 1);
    newline = buffer.indexOf("\n");
    if (!line.trim() || frozen) continue;
    const message = JSON.parse(line);
    if (message.method === "initialize" || message.method === "cancel")
      continue;
    handle(message.id, message.method, message.params ?? {});
  }
});

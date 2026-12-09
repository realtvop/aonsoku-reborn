// Test plugin speaking the companion NDJSON protocol over stdio.
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";

const send = (message: unknown) =>
  process.stdout.write(`${JSON.stringify(message)}\n`);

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
      if (query === "hang") return;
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
      if (p.mode === "slow") await Bun.sleep(30_000);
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
    if (!line.trim()) continue;
    const message = JSON.parse(line);
    if (message.method === "initialize" || message.method === "cancel")
      continue;
    handle(message.id, message.method, message.params ?? {});
  }
});

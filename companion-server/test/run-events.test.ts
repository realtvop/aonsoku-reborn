import { afterAll, describe, expect, test } from "bun:test";
import { cpSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { websocket } from "hono/bun";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON in tests
type Json = any;

const root = mkdtempSync(path.join(os.tmpdir(), "companion-events-"));
const dataDir = path.join(root, "data");
mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
mkdirSync(path.join(dataDir, "workflows"), { recursive: true });
cpSync(
  path.join(import.meta.dir, "fixtures", "plugins", "fake"),
  path.join(dataDir, "plugins", "fake"),
  { recursive: true },
);
cpSync(
  path.join(import.meta.dir, "fixtures", "fake-download.yml"),
  path.join(dataDir, "workflows", "fake.yml"),
);

const ctx = await createContext(
  loadConfig({
    DATA_DIR: dataDir,
    COMPANION_TOKEN: "test-token",
    PYTHON_BIN: path.join(root, "no-python"),
    YTDLP_BIN: path.join(root, "no-yt-dlp"),
    PATH: process.env.PATH,
    HOME: process.env.HOME,
  }),
  { background: false },
);
const app = createApp(ctx);
const server = Bun.serve({
  hostname: "127.0.0.1",
  port: 0,
  fetch: (request, srv) => app.fetch(request, srv),
  websocket,
});
const base = `127.0.0.1:${server.port}`;

afterAll(() => {
  server.stop(true);
  ctx.dispose();
  rmSync(root, { recursive: true, force: true });
});

const auth = { Authorization: "Bearer test-token" };

async function startRun(mode = "normal") {
  const response = await fetch(
    `http://${base}/v1/workflows/fake-download/runs`,
    {
      method: "POST",
      headers: { ...auth, "Content-Type": "application/json" },
      body: JSON.stringify({ inputs: { title: "Song", mode } }),
    },
  );
  return ((await response.json()) as Json).id as string;
}

/** Collects WebSocket events until `until` says stop. */
function collect(
  url: string,
  until: (events: Json[]) => boolean,
): Promise<{ events: Json[]; code: number | null }> {
  return new Promise((resolve, reject) => {
    const socket = new WebSocket(url);
    const events: Json[] = [];
    const timer = setTimeout(() => {
      socket.close();
      reject(
        new Error(
          `timed out with ${JSON.stringify(events.map((e) => e.type))}`,
        ),
      );
    }, 8000);
    socket.onmessage = (message) => {
      events.push(JSON.parse(String(message.data)));
      if (until(events)) {
        clearTimeout(timer);
        socket.close();
        resolve({ events, code: null });
      }
    };
    socket.onclose = (event) => {
      clearTimeout(timer);
      resolve({ events, code: event.code });
    };
    socket.onerror = () => {
      clearTimeout(timer);
      reject(new Error("socket error"));
    };
  });
}

const done = (events: Json[]) =>
  events.some(
    (event) =>
      event.type === "run.updated" && event.data.status === "awaiting_review",
  );

/** Reads an SSE response into `{ type, data }` events. */
async function readSse(response: Response, until: (events: Json[]) => boolean) {
  const reader = response.body?.getReader();
  if (!reader) throw new Error("no body");
  const decoder = new TextDecoder();
  const events: Json[] = [];
  let buffer = "";
  while (!until(events)) {
    const { value, done: finished } = await reader.read();
    if (finished) break;
    buffer += decoder.decode(value, { stream: true });
    let split = buffer.indexOf("\n\n");
    while (split >= 0) {
      const block = buffer.slice(0, split);
      buffer = buffer.slice(split + 2);
      split = buffer.indexOf("\n\n");
      const type = /^event: (.+)$/m.exec(block)?.[1];
      const data = /^data: (.+)$/m.exec(block)?.[1];
      if (type && data) events.push({ type, data: JSON.parse(data) });
    }
  }
  await reader.cancel();
  return events;
}

describe("run events over WebSocket", () => {
  test("streams the run live, with ?token=", async () => {
    const runId = await startRun();
    const { events } = await collect(
      `ws://${base}/v1/runs/${runId}/events/ws?token=test-token`,
      done,
    );
    const types = new Set(events.map((event) => event.type));
    expect(types).toContain("run.updated");
    expect(types).toContain("step.updated");
    expect(types).toContain("artifact.ready");
    expect(events.every((event) => event.data.runId === runId)).toBe(true);
  });

  test("a late client gets the same snapshot as SSE", async () => {
    const runId = await startRun();
    // Wait for the run to finish, so both snapshots are complete.
    await collect(
      `ws://${base}/v1/runs/${runId}/events/ws?token=test-token`,
      done,
    );
    const snapshotDone = (events: Json[]) =>
      events.some((event) => event.type === "artifact.ready");
    const ws = await collect(
      `ws://${base}/v1/runs/${runId}/events/ws?token=test-token`,
      snapshotDone,
    );
    const sse = await readSse(
      await fetch(`http://${base}/v1/runs/${runId}/events`, { headers: auth }),
      snapshotDone,
    );
    expect(ws.events).toEqual(sse);
    expect(ws.events[0]).toMatchObject({
      type: "run.updated",
      data: { status: "awaiting_review" },
    });
  });

  test("refuses missing tokens, unknown runs and plain requests", async () => {
    const runId = await startRun();
    const noToken = await fetch(`http://${base}/v1/runs/${runId}/events/ws`, {
      headers: { Upgrade: "websocket" },
    });
    expect(noToken.status).toBe(401);
    const unknown = await fetch(
      `http://${base}/v1/runs/run_missing/events/ws?token=test-token`,
      { headers: { Upgrade: "websocket" } },
    );
    expect(unknown.status).toBe(404);
    const plain = await fetch(
      `http://${base}/v1/runs/${runId}/events/ws?token=test-token`,
    );
    expect(plain.status).toBe(426);
    expect(((await plain.json()) as Json).error.message).toContain("WebSocket");
  });

  test("closes with 1000 when the run is deleted", async () => {
    const runId = await startRun();
    const closed = collect(
      `ws://${base}/v1/runs/${runId}/events/ws?token=test-token`,
      () => false,
    );
    await Bun.sleep(300);
    await fetch(`http://${base}/v1/runs/${runId}`, {
      method: "DELETE",
      headers: auth,
    });
    expect((await closed).code).toBe(1000);
  }, 10_000);
});

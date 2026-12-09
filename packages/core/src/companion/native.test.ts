import { readFileSync } from "node:fs";
import { Effect, Layer, Schema, Stream } from "effect";
import { describe, expect, it } from "vitest";
import {
  HostHttp,
  type HostHttpRequest,
  HostSecureStorage,
  HostUpload,
  HostWebSocket,
  type HostWebSocketEvent,
  type HostWebSocketRequest,
} from "../host/index.ts";
import { companionApi } from "./api.ts";
import {
  COMPANION_CREDENTIAL_KEY,
  CompanionService,
} from "./companion-service.ts";
import {
  CompanionActionResult,
  CompanionAdminSettings,
  CompanionExplore,
  CompanionItemPage,
  CompanionPluginInstall,
  CompanionPluginList,
  CompanionRun,
  CompanionRunList,
  CompanionSearchResponse,
  CompanionStationNext,
  CompanionWorkflowDocument,
  CompanionWorkflowList,
  CompanionWorkflowValidation,
} from "./models.ts";
import {
  CompanionNativeActionResult,
  CompanionNativeAdminSettings,
  CompanionNativeExplore,
  CompanionNativeItemPage,
  CompanionNativePluginInstall,
  CompanionNativePluginList,
  CompanionNativeRun,
  CompanionNativeRunList,
  CompanionNativeSearch,
  CompanionNativeStationNext,
  CompanionNativeWorkflowCheck,
  CompanionNativeWorkflowList,
  CompanionNativeWorkflowText,
  CompanionRunUpdate,
  toNativeActionResult,
  toNativeAdminSettings,
  toNativeExplore,
  toNativeItemPage,
  toNativePlugin,
  toNativeRun,
  toNativeSearch,
  toNativeStationNext,
  toNativeWorkflow,
  toNativeWorkflowCheck,
  toNativeWorkflowText,
} from "./native.ts";

const fixture = (name: string): unknown =>
  JSON.parse(
    readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), "utf8"),
  );

const decode = <S extends Schema.Top>(schema: S, name: string): S["Type"] =>
  Schema.decodeUnknownSync(schema as never)(fixture(name)) as S["Type"];

/** The native value must encode with the schema the codegen ships. */
const native = <S extends Schema.Top>(schema: S, value: unknown) =>
  Schema.encodeUnknownSync(schema as never)(value);

describe("native Companion models", () => {
  it("carry every server answer the native screens read", () => {
    native(
      CompanionNativeSearch,
      toNativeSearch(decode(CompanionSearchResponse, "search")),
    );
    const workflows = decode(CompanionWorkflowList, "workflows");
    native(CompanionNativeWorkflowList, {
      ...workflows,
      workflows: workflows.workflows.map(toNativeWorkflow),
    });
    const runs = decode(CompanionRunList, "runs");
    native(CompanionNativeRunList, {
      ...runs,
      runs: runs.runs.map(toNativeRun),
    });
    native(
      CompanionNativeAdminSettings,
      toNativeAdminSettings(decode(CompanionAdminSettings, "admin-settings")),
    );
    const install = decode(CompanionPluginInstall, "plugin-install");
    native(CompanionNativePluginInstall, {
      ...toNativePlugin(install),
      warnings: install.warnings,
    });

    native(
      CompanionNativeWorkflowText,
      toNativeWorkflowText(decode(CompanionWorkflowDocument, "workflow-save")),
    );
    native(
      CompanionNativeWorkflowCheck,
      toNativeWorkflowCheck(
        decode(CompanionWorkflowValidation, "workflow-invalid"),
      ),
    );

    const run = toNativeRun(decode(CompanionRun, "run"));
    native(CompanionNativeRun, run);
    expect(run.inputs).toContainEqual({ key: "title", valueJson: '"Song"' });

    const list = decode(CompanionPluginList, "plugins");
    native(CompanionNativePluginList, {
      ...list,
      plugins: list.plugins.map(toNativePlugin),
    });
    const echo = list.plugins.find((plugin) => plugin.id === "gh-echo");
    if (!echo) throw new Error("gh-echo is missing from the fixture");
    // Values follow the settings, and a secret never carries its value.
    expect(toNativePlugin(echo).values).toEqual([
      expect.objectContaining({ key: "greeting", valueJson: '"hi"' }),
      expect.objectContaining({
        key: "api_key",
        valueJson: "null",
        isSet: false,
      }),
      expect.objectContaining({ key: "loud", valueJson: "false" }),
      expect.objectContaining({ key: "mode", valueJson: '"a"' }),
    ]);
    // Action fields carry their defaults as JSON text, like settings.
    const signIn = toNativePlugin(echo).actions.find((a) => a.id === "sign_in");
    expect(
      signIn?.inputs.map((input) => [input.key, input.defaultJson]),
    ).toEqual([
      ["user", "null"],
      ["password", "null"],
      ["region", '"us"'],
    ]);
    const explore = toNativeExplore(decode(CompanionExplore, "explore"));
    native(CompanionNativeExplore, explore);
    // Only tracks that preview get a preview path.
    expect(explore.sections[0]?.items[0]?.previewPath).toContain(
      "externalId=chart-0",
    );
    native(
      CompanionNativeItemPage,
      toNativeItemPage(decode(CompanionItemPage, "item")),
    );
    const station = toNativeStationNext(
      decode(CompanionStationNext, "station-next"),
    );
    native(CompanionNativeStationNext, station);
    expect(station.tracks[0]?.previewPath).toContain("externalId=rec-Ann-1");
    const next = toNativeActionResult(
      decode(CompanionActionResult, "plugin-action-next"),
    );
    native(CompanionNativeActionResult, next);
    expect(next.next?.inputs[0]).toMatchObject({ key: "code", required: true });
  });
});

const TOKEN = "companion-secret-token";
const RUN = fixture("run") as { id: string; updatedAt: string };

function mockHost(sockets: HostWebSocketEvent[][]) {
  const values = new Map<string, string>();
  const requests: HostHttpRequest[] = [];
  const connects: HostWebSocketRequest[] = [];
  let runReads = 0;
  const http: HostHttp["Service"] = {
    httpRequest: (request) =>
      Effect.sync(() => {
        requests.push(request);
        if (request.url.endsWith(`/v1/runs/${RUN.id}`)) {
          runReads += 1;
          const run = fixture("run") as Record<string, unknown>;
          const done = runReads > 1 ? { status: "completed" } : {};
          return {
            status: 200,
            headers: {},
            body: JSON.stringify({ ...run, ...done }),
          };
        }
        return {
          status: 200,
          headers: {},
          body: JSON.stringify(fixture("capabilities")),
        };
      }),
    downloadToFile: () => Stream.empty,
  };
  const layer = CompanionService.layer.pipe(
    Layer.provide(
      Layer.mergeAll(
        Layer.succeed(HostHttp, http),
        Layer.succeed(HostSecureStorage, {
          get: (key) => Effect.sync(() => values.get(key) ?? null),
          set: (key, value) =>
            Effect.sync(() => {
              values.set(key, value);
            }),
          delete: (key) =>
            Effect.sync(() => {
              values.delete(key);
            }),
        }),
        Layer.succeed(HostWebSocket, {
          connect: (request) =>
            Stream.suspend(() => {
              connects.push(request);
              return Stream.fromIterable(sockets[connects.length - 1] ?? []);
            }),
          send: () => Effect.void,
          close: () => Effect.void,
        }),
        // A host that did not mount the upload port.
        Layer.succeed(HostUpload, {
          uploadFile: () => Effect.die("Unknown host RPC tag"),
        }),
      ),
    ),
  );
  const run = <A, E>(effect: Effect.Effect<A, E, CompanionService>) =>
    Effect.runPromise(Effect.provide(effect, layer));
  return { values, requests, connects, run };
}

const message = (type: string, data: Record<string, unknown>) =>
  ({
    _tag: "message",
    payload: JSON.stringify({ type, data: { runId: RUN.id, ...data } }),
  }) as const;

const log = (line: string, ts: string) =>
  message("step.log", { stepId: "download", stream: "stdout", line, ts });

describe("CompanionService", () => {
  it("keeps the token in secure storage and off URLs and results", async () => {
    const host = mockHost([[]]);
    const info = await host.run(
      Effect.gen(function* () {
        const companion = yield* CompanionService;
        yield* companion.setConnection("nas.local:4545/", TOKEN);
        // A null token keeps the saved one.
        const info = yield* companion.setConnection("nas.local:4545", null);
        yield* companion.request(companionApi.capabilities());
        yield* Stream.runDrain(companion.watchRun(RUN.id)).pipe(Effect.ignore);
        const upload = yield* companion
          .uploadFile(companionApi.installArchive({}), {
            path: "/tmp/plugin.tar.gz",
            name: "plugin.tar.gz",
            mimeType: "application/gzip",
          })
          .pipe(Effect.flip);
        expect(upload.code).toBe("UNSUPPORTED");
        return info;
      }),
    );

    expect(info).toEqual({
      url: "http://nas.local:4545",
      hasToken: true,
      credentialKey: COMPANION_CREDENTIAL_KEY,
    });
    expect(JSON.parse(host.values.get(COMPANION_CREDENTIAL_KEY) ?? "")).toEqual(
      { url: "http://nas.local:4545", token: TOKEN },
    );
    expect(host.requests[0]?.headers.Authorization).toBe(`Bearer ${TOKEN}`);
    expect(host.connects[0]?.headers).toEqual({
      Authorization: `Bearer ${TOKEN}`,
    });
    for (const url of [
      ...host.requests.map((request) => request.url),
      ...host.connects.map((request) => request.url),
    ]) {
      expect(url).not.toContain(TOKEN);
    }
    expect(host.connects[0]?.url).toBe(
      `ws://nas.local:4545/v1/runs/${RUN.id}/events/ws`,
    );
  });

  it("reconnects a dropped run socket without repeating log lines", async () => {
    const t1 = "2026-12-08T15:23:00.000Z";
    const t2 = "2026-12-08T15:23:01.000Z";
    const snapshot = message("run.updated", {
      status: "awaiting_review",
      updatedAt: RUN.updatedAt,
    });
    const host = mockHost([
      [
        snapshot,
        log("a", t1),
        log("b", t2),
        { _tag: "closed", code: 1006, reason: "" },
      ],
      [
        snapshot,
        log("a", t1),
        log("b", t2),
        log("c", t2),
        { _tag: "message", payload: '{"type":"keep-alive"}' },
        message("run.updated", { status: "completed", updatedAt: t2 }),
      ],
    ]);
    const updates = await host.run(
      Effect.gen(function* () {
        const companion = yield* CompanionService;
        yield* companion.setConnection("http://nas.local:4545", TOKEN);
        return yield* Stream.runCollect(companion.watchRun(RUN.id));
      }),
    );

    for (const update of updates) native(CompanionRunUpdate, update);
    expect(
      updates.map((update) =>
        update._tag === "log" ? update.line : update.run.status,
      ),
    ).toEqual(["awaiting_review", "a", "b", "c", "completed"]);
    expect(host.connects).toHaveLength(2);
  });
});

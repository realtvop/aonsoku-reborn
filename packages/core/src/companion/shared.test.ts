import { readFileSync } from "node:fs";
import { Option, Schema } from "effect";
import { describe, expect, it } from "vitest";
import {
  applyRunEvent,
  CompanionActionResult,
  CompanionAdminSettings,
  CompanionArtifact,
  CompanionCapabilities,
  CompanionClientCode,
  CompanionCommitResult,
  CompanionExplore,
  CompanionFeedPage,
  CompanionFileMetadata,
  CompanionFileUpdateResult,
  CompanionGitHubReleases,
  CompanionItemPage,
  CompanionLibraryListing,
  CompanionPlugin,
  CompanionPluginInstall,
  CompanionPluginList,
  CompanionPluginRescan,
  CompanionPluginUpdates,
  CompanionPluginVersions,
  type CompanionRun,
  CompanionRunEvent,
  CompanionRunList,
  CompanionRun as CompanionRunSchema,
  CompanionSearchResponse,
  CompanionServiceList,
  CompanionStationNext,
  CompanionStations,
  CompanionUpdateAll,
  CompanionWorkflowDocument,
  CompanionWorkflowFileList,
  CompanionWorkflowList,
  CompanionWorkflowRemoved,
  CompanionWorkflowValidation,
  canCommitRun,
  canRollbackPlugin,
  canUpdatePlugin,
  companionApi,
  companionFailure,
  companionMediaUrl,
  companionPaths,
  companionSocketUrl,
  compareVersions,
  currentStep,
  normalizeCompanionUrl,
  parseLogLine,
  pluginsToUpdateAll,
  readCompanionResponse,
  runProgress,
  sortVersionsDescending,
} from "./shared.ts";

const fixture = (name: string): unknown =>
  JSON.parse(
    readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), "utf8"),
  );

const decode = <A>(schema: Schema.ConstraintDecoder<A>, name: string): A => {
  const value = Schema.decodeUnknownOption(schema)(fixture(name));
  if (Option.isNone(value)) throw new Error(`${name} does not decode`);
  return value.value;
};

describe("the server's responses decode", () => {
  const cases: [string, Schema.ConstraintDecoder<unknown>][] = [
    ["capabilities", CompanionCapabilities],
    ["services", CompanionServiceList],
    ["search", CompanionSearchResponse],
    ["workflows", CompanionWorkflowList],
    ["run", CompanionRunSchema],
    ["runs", CompanionRunList],
    ["artifact", CompanionArtifact],
    ["commit", CompanionCommitResult],
    ["library-files", CompanionLibraryListing],
    ["library-metadata", CompanionFileMetadata],
    ["admin-settings", CompanionAdminSettings],
    ["plugins", CompanionPluginList],
    ["plugin-install", CompanionPluginInstall],
    ["plugin-update", CompanionPluginInstall],
    ["plugin-updates", CompanionPluginUpdates],
    ["plugin-update-all", CompanionUpdateAll],
    ["plugin-versions", CompanionPluginVersions],
    ["plugin-github-releases", CompanionGitHubReleases],
    ["library-update", CompanionFileUpdateResult],
    ["plugin-action", CompanionActionResult],
    ["plugin-action-next", CompanionActionResult],
    ["explore", CompanionExplore],
    ["feed", CompanionFeedPage],
    ["item", CompanionItemPage],
    ["stations", CompanionStations],
    ["station-next", CompanionStationNext],
    ["plugin-rescan", CompanionPluginRescan],
    ["run-events", Schema.Array(CompanionRunEvent)],
    ["workflow-files", CompanionWorkflowFileList],
    ["workflow-file", CompanionWorkflowDocument],
    ["workflow-save", CompanionWorkflowDocument],
    ["workflow-validate", CompanionWorkflowValidation],
    ["workflow-invalid", CompanionWorkflowValidation],
    ["workflow-delete", CompanionWorkflowRemoved],
  ];
  it.each(cases)("%s", (name, schema) => {
    expect(() => decode(schema, name)).not.toThrow();
  });

  it("keeps the details that the screens read", () => {
    const list = decode(CompanionPluginList, "plugins");
    const echo = list.plugins.find((plugin) => plugin.id === "gh-echo");
    expect(echo).toMatchObject({
      source: "github",
      repository: "acme/gh-echo",
      update: { latest: "1.2.0", kind: "minor" },
      previousVersions: [{ version: "1.0.0" }],
      values: { api_key: { isSet: false }, loud: false },
    });
    const settings = decode(CompanionAdminSettings, "admin-settings");
    expect(settings.settings.find((s) => s.type === "select")?.options).toEqual(
      ["off", "patch", "minor"],
    );
  });

  it("reads action inputs, and older servers that send none", () => {
    const list = decode(CompanionPluginList, "plugins");
    const echo = list.plugins.find((plugin) => plugin.id === "gh-echo");
    const signIn = echo?.actions.find((action) => action.id === "sign_in");
    expect(signIn?.inputs.map((input) => [input.key, input.required])).toEqual([
      ["user", true],
      ["password", false],
      ["region", false],
    ]);
    expect(
      decode(CompanionActionResult, "plugin-action-next").next,
    ).toMatchObject({
      message: "Sent to your phone",
      inputs: [{ key: "code" }],
    });
    const old = Schema.decodeUnknownSync(CompanionActionResult)({
      ok: true,
      message: "hi",
    });
    expect(old.next).toBeNull();
    const plugin = list.plugins[0] as unknown as Record<string, unknown>;
    const oldPlugin = Schema.decodeUnknownSync(CompanionPlugin)({
      ...plugin,
      actions: [{ id: "a", label: "A", description: null }],
    });
    expect(oldPlugin.actions[0]?.inputs).toEqual([]);
  });

  it("reads Explore sections, and results from servers before them", () => {
    const explore = decode(CompanionExplore, "explore");
    const [chart, picks] = explore.sections;
    expect(chart?.more).toEqual({
      provider: "fake",
      feed: "charts",
      cursor: "12",
    });
    expect(picks?.items[0]).toMatchObject({ type: "album", artistId: "ar-1" });
    const page = decode(CompanionItemPage, "item");
    expect(page.sections[0]?.items.map((t) => t.trackNumber)).toEqual([1, 2]);
    const caps = decode(CompanionCapabilities, "capabilities");
    expect(caps.providers.find((p) => p.id === "fake")?.feeds).toEqual([
      "charts",
      "x-picks",
    ]);
    // A result as servers before P1 send it.
    const before: Record<string, unknown> = {
      ...decode(CompanionSearchResponse, "search").results[0],
    };
    for (const key of ["artistId", "releaseDate", "trackCount", "trackNumber"])
      delete before[key];
    delete before.description;
    const decoded = Schema.decodeUnknownSync(CompanionSearchResponse)({
      query: "q",
      results: [before],
      providerErrors: [],
    });
    expect(decoded.results[0]?.artistId).toBeUndefined();
  });

  it("refuses a response that changed shape", () => {
    const run = fixture("run") as Record<string, unknown>;
    const result = readCompanionResponse(
      companionApi.run("x"),
      200,
      JSON.stringify({ ...run, status: "exploded" }),
    );
    expect(result).toMatchObject({
      ok: false,
      failure: { status: 200, code: CompanionClientCode.invalidResponse },
    });
  });
});

describe("errors", () => {
  it("reads the server's error body", () => {
    expect(companionFailure(404, JSON.stringify(fixture("error")))).toEqual({
      status: 404,
      code: "NOT_FOUND",
      message: "Unknown run run_missing",
      details: {},
    });
    const limited = JSON.stringify({
      error: {
        code: "RATE_LIMITED",
        message: "Slow down",
        details: { retryAfter: 30 },
      },
    });
    expect(companionFailure(429, limited)).toMatchObject({
      code: "RATE_LIMITED",
      details: { retryAfter: 30 },
    });
  });

  it("falls back to the status for other bodies", () => {
    expect(companionFailure(502, "<html>Bad gateway</html>")).toMatchObject({
      status: 502,
      code: "HTTP_502",
      message: "HTTP 502",
    });
    expect(readCompanionResponse(companionApi.deleteRun("x"), 204, "")).toEqual(
      { ok: true, value: undefined },
    );
  });
});

describe("requests and URLs", () => {
  it("encodes paths and drops empty query values", () => {
    expect(
      companionApi.search({
        query: "a b&c",
        type: "track",
        providers: [],
      }).path,
    ).toBe("/v1/discovery/search?q=a+b%26c&type=track&limit=20");
    expect(companionApi.libraryFiles({ path: "" }).path).toBe(
      "/v1/library/files?limit=500",
    );
    expect(companionApi.updatePlugin("a/b").path).toBe(
      "/v1/admin/plugins/a%2Fb/update",
    );
    expect(companionApi.installArchive({ replace: true })).toMatchObject({
      method: "POST",
      path: "/v1/admin/plugins?replace=true",
      upload: true,
    });
    expect(companionPaths.preview("yt-dlp", "https://x/y?z=1")).toBe(
      "/v1/discovery/preview?provider=yt-dlp&externalId=https%3A%2F%2Fx%2Fy%3Fz%3D1",
    );
  });

  it("normalizes server addresses", () => {
    expect(normalizeCompanionUrl(" nas.local:4545/ ")).toBe(
      "http://nas.local:4545",
    );
    expect(normalizeCompanionUrl("https://x.example/companion//")).toBe(
      "https://x.example/companion",
    );
    expect(normalizeCompanionUrl("http://x?token=1")).toBe("");
    expect(normalizeCompanionUrl("http://user:pw@x")).toBe("");
    expect(normalizeCompanionUrl("")).toBe("");
    expect(companionSocketUrl("https://x", "/v1/runs/a/events/ws")).toBe(
      "wss://x/v1/runs/a/events/ws",
    );
  });

  it("adds the token only to the server's own media", () => {
    const connection = { url: "http://nas:4545", token: "secret" };
    expect(
      companionMediaUrl(connection, "/v1/library/files/stream?path=a"),
    ).toBe("http://nas:4545/v1/library/files/stream?path=a&token=secret");
    expect(companionMediaUrl(connection, "https://img.example/cover.jpg")).toBe(
      "https://img.example/cover.jpg",
    );
  });
});

describe("helpers", () => {
  const run = decode(CompanionRunSchema, "run");

  it("measures progress over the steps that run", () => {
    const steps = (
      ...items: [CompanionRun["steps"][number]["status"], number | null][]
    ) =>
      items.map(([status, progress], index) => ({
        ...run.steps[0],
        id: `s${index}`,
        status,
        progress,
      }));
    const running = { ...run, status: "running" as const };
    expect(
      runProgress({
        ...running,
        steps: steps(["succeeded", 100], ["running", 50], ["skipped", null]),
      }),
    ).toBe(0.75);
    expect(
      runProgress({ ...running, steps: steps(["pending", null]) }),
    ).toBeNull();
    expect(runProgress(run)).toBe(1);
    expect(
      currentStep({
        ...running,
        steps: steps(["succeeded", 100], ["running", 10], ["pending", null]),
      })?.id,
    ).toBe("s1");
  });

  it("reads SSE log lines and drops anything else", () => {
    const line = {
      runId: "run_1",
      stepId: "download",
      stream: "stderr",
      line: "[download] 42%",
      ts: "2026-12-08T15:23:00.000Z",
    };
    const { runId: _, ...expected } = line;
    expect(parseLogLine(JSON.stringify(line))).toEqual(expected);
    expect(parseLogLine(JSON.stringify({ ...line, stream: "tty" }))).toBe(null);
    expect(parseLogLine("not json")).toBe(null);
  });

  it("rebuilds a run from its event stream", () => {
    const events = decode(Schema.Array(CompanionRunEvent), "run-events");
    const empty: CompanionRun = {
      ...run,
      status: "queued",
      artifacts: [],
      steps: run.steps.map((step) => ({
        ...step,
        status: "pending",
        progress: null,
      })),
    };
    const rebuilt = events.reduce(applyRunEvent, empty);
    expect(rebuilt.status).toBe(run.status);
    expect(rebuilt.steps.map((step) => step.status)).toEqual(
      run.steps.map((step) => step.status),
    );
    expect(rebuilt.artifacts.map((artifact) => artifact.id)).toEqual(
      run.artifacts.map((artifact) => artifact.id),
    );
    expect(canCommitRun(rebuilt)).toBe(true);
  });

  it("orders versions as semver", () => {
    expect(compareVersions("1.10.0", "1.9.0")).toBe(1);
    expect(compareVersions("v2.0.0", "2.0.0")).toBe(0);
    expect(compareVersions("2.0.0-beta.2", "2.0.0-beta.10")).toBe(-1);
    expect(compareVersions("2.0.0-rc.1", "2.0.0")).toBe(-1);
    expect(
      sortVersionsDescending(["1.0.0", "1.10.0", "1.2.0"], (v) => v),
    ).toEqual(["1.10.0", "1.2.0", "1.0.0"]);
  });

  it("decides which plugin actions apply", () => {
    const { plugins } = decode(CompanionPluginList, "plugins");
    const echo = plugins.find((plugin) => plugin.id === "gh-echo");
    const bundled = plugins.find((plugin) => plugin.id === "yt-dlp");
    if (!echo || !bundled) throw new Error("fixture plugins missing");
    expect(canUpdatePlugin(echo)).toBe(true);
    expect(canRollbackPlugin(echo)).toBe(true);
    expect(canRollbackPlugin(bundled)).toBe(false);
    expect(pluginsToUpdateAll([echo, { ...echo, pinned: true }])).toHaveLength(
      1,
    );
    expect(canUpdatePlugin({ ...echo, pinned: true })).toBe(true);
  });
});

describe("stations", () => {
  it("names the station on every call and sends what was played", () => {
    const request = companionApi.stationNext({
      seeds: { artists: [{ name: "Ann" }], tracks: [] },
      sessionId: "s1",
      history: [{ provider: "fake", externalId: "rec-Ann-1" }],
    });
    expect(request).toMatchObject({
      method: "POST",
      path: "/v1/discovery/stations/next",
      body: {
        discovery: { seeds: { artists: [{ name: "Ann" }], tracks: [] } },
        sessionId: "s1",
        history: [{ provider: "fake", externalId: "rec-Ann-1" }],
        feedback: [],
        exclude: [],
      },
    });
    expect(request.body).not.toHaveProperty("station");
    const stations = decode(CompanionStations, "stations");
    expect(stations.stations[0]).toMatchObject({
      type: "station",
      downloadWorkflowIds: [],
    });
  });
});

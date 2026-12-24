import { Schema } from "effect";
import { companionPaths } from "./api.ts";
import {
  type CompanionActionResult,
  CompanionAdminSettings,
  CompanionDiscoveryResult,
  type CompanionExplore,
  CompanionFeedPage,
  CompanionFileError,
  CompanionInputType,
  type CompanionItemPage,
  CompanionLogStream,
  CompanionPlugin,
  CompanionPluginInput,
  CompanionPluginList,
  CompanionPluginRescan,
  CompanionPluginSettingSpec,
  CompanionProviderError,
  CompanionRun,
  CompanionSection,
  CompanionSettingState,
  type CompanionStationNext,
  type CompanionStations,
  CompanionWorkflow,
  CompanionWorkflowFile,
  CompanionWorkflowValidation,
  type CompanionPlugin as Plugin,
  type CompanionRun as Run,
  type CompanionSearchResponse as SearchResponse,
  type CompanionSettingState as SettingState,
  type CompanionWorkflow as Workflow,
  type CompanionWorkflowDocument as WorkflowDocument,
  type CompanionWorkflowValidation as WorkflowValidation,
} from "./models.ts";

/**
 * The Companion RPC models for native hosts. They reuse the server schemas
 * where those fit the generated Swift and Kotlin types; values that can be
 * any JSON scalar (settings, inputs, defaults) travel as JSON text, and
 * ordered maps as lists.
 */

const Str = Schema.String;
const Bool = Schema.Boolean;
const NullStr = Schema.NullOr(Schema.String);
const list = Schema.Array;

function omit<F extends Record<string, unknown>, K extends keyof F & string>(
  fields: F,
  ...keys: K[]
): Omit<F, K> {
  return Object.fromEntries(
    Object.entries(fields).filter(([key]) => !keys.includes(key as K)),
  ) as Omit<F, K>;
}

const json = (value: unknown) => JSON.stringify(value ?? null);

export class CompanionError extends Schema.TaggedError<CompanionError>()(
  "CompanionError",
  {
    /** The server's code (NOT_FOUND, PLUGIN_BUSY…) or a client one. */
    code: Str,
    message: Str,
    /** The HTTP status; 0 when no answer arrived. */
    status: Schema.Int,
    /** The server's `details` as JSON, when it sent any. */
    detailsJson: NullStr,
  },
) {}

export const CompanionConnectionInfo = Schema.Struct({
  /** Null until a server is set up. */
  url: NullStr,
  hasToken: Bool,
  /**
   * The secure-storage key whose JSON (`{ url, token }`) holds the token,
   * so the host can build media URLs without the token crossing the RPC.
   */
  credentialKey: Str,
});
export type CompanionConnectionInfo = typeof CompanionConnectionInfo.Type;

// --- Discovery ------------------------------------------------------------

export const CompanionNativeResult = Schema.Struct({
  ...CompanionDiscoveryResult.fields,
  /** The preview stream path, when the provider has one. */
  previewPath: NullStr,
});

export const CompanionNativeSearch = Schema.Struct({
  query: Str,
  results: list(CompanionNativeResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionNativeSearch = typeof CompanionNativeSearch.Type;

function toNativeResult(result: CompanionDiscoveryResult) {
  return {
    ...result,
    previewPath: result.supportsInstantPreview
      ? companionPaths.preview(
          result.provider,
          result.externalId,
          result.sourceUrl,
        )
      : null,
  };
}

export function toNativeSearch(
  response: SearchResponse,
): CompanionNativeSearch {
  return { ...response, results: response.results.map(toNativeResult) };
}

export const CompanionNativeSection = Schema.Struct({
  ...CompanionSection.fields,
  items: list(CompanionNativeResult),
});
export type CompanionNativeSection = typeof CompanionNativeSection.Type;

export const CompanionNativeExplore = Schema.Struct({
  sections: list(CompanionNativeSection),
  providerErrors: list(CompanionProviderError),
});
export type CompanionNativeExplore = typeof CompanionNativeExplore.Type;

export const CompanionNativeFeedPage = Schema.Struct({
  ...CompanionFeedPage.fields,
  sections: list(CompanionNativeSection),
});
export type CompanionNativeFeedPage = typeof CompanionNativeFeedPage.Type;

export const CompanionNativeItemPage = Schema.Struct({
  provider: Str,
  item: CompanionNativeResult,
  sections: list(CompanionNativeSection),
});
export type CompanionNativeItemPage = typeof CompanionNativeItemPage.Type;

const toNativeSection = (
  section: CompanionSection,
): CompanionNativeSection => ({
  ...section,
  items: section.items.map(toNativeResult),
});

export function toNativeExplore(
  explore: CompanionExplore,
): CompanionNativeExplore {
  return { ...explore, sections: explore.sections.map(toNativeSection) };
}

export function toNativeFeedPage(
  page: CompanionFeedPage,
): CompanionNativeFeedPage {
  return { ...page, sections: page.sections.map(toNativeSection) };
}

export const CompanionNativeStations = Schema.Struct({
  stations: list(CompanionNativeResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionNativeStations = typeof CompanionNativeStations.Type;

export const CompanionNativeStationNext = Schema.Struct({
  sessionId: Str,
  tracks: list(CompanionNativeResult),
  providerErrors: list(CompanionProviderError),
});
export type CompanionNativeStationNext = typeof CompanionNativeStationNext.Type;

export function toNativeStations(
  stations: CompanionStations,
): CompanionNativeStations {
  return { ...stations, stations: stations.stations.map(toNativeResult) };
}

export function toNativeStationNext(
  next: CompanionStationNext,
): CompanionNativeStationNext {
  return { ...next, tracks: next.tracks.map(toNativeResult) };
}

export function toNativeItemPage(
  page: CompanionItemPage,
): CompanionNativeItemPage {
  return {
    provider: page.provider,
    item: toNativeResult(page.item),
    sections: page.sections.map(toNativeSection),
  };
}

// --- Workflows and runs ---------------------------------------------------

export const CompanionNativeInput = Schema.Struct({
  key: Str,
  type: CompanionInputType,
  label: Str,
  description: NullStr,
  required: Bool,
  pattern: NullStr,
  options: list(Str),
  /** JSON of the default value, or null. */
  defaultJson: NullStr,
});

export const CompanionNativeWorkflow = Schema.Struct({
  ...omit(CompanionWorkflow.fields, "inputs"),
  /** In form order. */
  inputs: list(CompanionNativeInput),
});
export type CompanionNativeWorkflow = typeof CompanionNativeWorkflow.Type;

export const CompanionNativeWorkflowList = Schema.Struct({
  workflows: list(CompanionNativeWorkflow),
  errors: list(CompanionFileError),
});

export function toNativeWorkflow(workflow: Workflow): CompanionNativeWorkflow {
  return {
    ...workflow,
    inputs: Object.entries(workflow.inputs).map(([key, input]) => ({
      key,
      type: input.type,
      label: input.label,
      description: input.description ?? null,
      required: input.required,
      pattern: input.pattern ?? null,
      options: input.options ?? [],
      defaultJson: input.default === undefined ? null : json(input.default),
    })),
  };
}

export const CompanionNativeRunInput = Schema.Struct({
  key: Str,
  valueJson: Str,
});

export const CompanionNativeRun = Schema.Struct({
  ...omit(CompanionRun.fields, "inputs"),
  inputs: list(CompanionNativeRunInput),
});
export type CompanionNativeRun = typeof CompanionNativeRun.Type;

export const CompanionNativeRunList = Schema.Struct({
  runs: list(CompanionNativeRun),
  nextCursor: NullStr,
});

export function toNativeRun(run: Run): CompanionNativeRun {
  return {
    ...run,
    inputs: Object.entries(run.inputs).map(([key, value]) => ({
      key,
      valueJson: json(value),
    })),
  };
}

/** `Companion.watchRun`: the whole run after each change, and log lines. */
export const CompanionRunUpdate = Schema.Union([
  Schema.TaggedStruct("run", { run: CompanionNativeRun }),
  Schema.TaggedStruct("log", {
    stepId: Str,
    stream: CompanionLogStream,
    line: Str,
    ts: Str,
  }),
]);
export type CompanionRunUpdate = typeof CompanionRunUpdate.Type;

// --- Admin: workflow files -----------------------------------------------
//
// Native editors work on the YAML text only; the file list, problems, step
// types and removal answers are the shared schemas as they are.

/** A workflow file with its YAML text. */
export const CompanionNativeWorkflowText = Schema.Struct({
  ...CompanionWorkflowFile.fields,
  yaml: Str,
});
export type CompanionNativeWorkflowText =
  typeof CompanionNativeWorkflowText.Type;

/** The check of a YAML text that was not saved. */
export const CompanionNativeWorkflowCheck = Schema.Struct(
  omit(CompanionWorkflowValidation.fields, "document", "yaml"),
);
export type CompanionNativeWorkflowCheck =
  typeof CompanionNativeWorkflowCheck.Type;

export function toNativeWorkflowText({
  document: _document,
  ...rest
}: WorkflowDocument): CompanionNativeWorkflowText {
  return rest;
}

export function toNativeWorkflowCheck({
  document: _document,
  yaml: _yaml,
  ...rest
}: WorkflowValidation): CompanionNativeWorkflowCheck {
  return rest;
}

// --- Admin: settings ------------------------------------------------------

export const CompanionNativeSetting = Schema.Struct({
  ...omit(CompanionSettingState.fields, "value", "default", "options"),
  /** JSON of the value (null for secrets, see `isSet`). */
  valueJson: Str,
  defaultJson: Str,
  options: list(Str),
});

export const CompanionNativeAdminSettings = Schema.Struct({
  ...omit(CompanionAdminSettings.fields, "settings"),
  settings: list(CompanionNativeSetting),
});
export type CompanionNativeAdminSettings =
  typeof CompanionNativeAdminSettings.Type;

function toNativeSetting(setting: SettingState) {
  const { value, default: defaultValue, options, ...rest } = setting;
  return {
    ...rest,
    valueJson: json(value),
    defaultJson: json(defaultValue),
    options: options ?? [],
  };
}

export function toNativeAdminSettings(
  settings: typeof CompanionAdminSettings.Type,
): CompanionNativeAdminSettings {
  return { ...settings, settings: settings.settings.map(toNativeSetting) };
}

// --- Admin: plugins -------------------------------------------------------

export const CompanionNativePluginSetting = Schema.Struct({
  ...omit(CompanionPluginSettingSpec.fields, "default"),
  defaultJson: Str,
});

/** A setting's current value; secrets and files only say they are set. */
export const CompanionNativePluginValue = Schema.Struct({
  key: Str,
  valueJson: Str,
  isSet: Bool,
  sizeBytes: Schema.NullOr(Schema.Int),
  updatedAt: NullStr,
});

/** An action's field; its default travels as JSON text. */
export const CompanionNativePluginInput = Schema.Struct({
  ...omit(CompanionPluginInput.fields, "default"),
  defaultJson: Str,
});

export const CompanionNativePluginAction = Schema.Struct({
  id: Str,
  label: Str,
  description: NullStr,
  inputs: list(CompanionNativePluginInput),
});

/** An action's answer; `next` asks for more fields, sent back with `step`. */
export const CompanionNativeActionNext = Schema.Struct({
  step: Str,
  message: Str,
  inputs: list(CompanionNativePluginInput),
});

export const CompanionNativeActionResult = Schema.Struct({
  ok: Schema.Boolean,
  message: Str,
  next: Schema.NullOr(CompanionNativeActionNext),
});
export type CompanionNativeActionResult =
  typeof CompanionNativeActionResult.Type;

const toNativeInputs = (inputs: readonly CompanionPluginInput[]) =>
  inputs.map(({ default: defaultValue, ...input }) => ({
    ...input,
    defaultJson: json(defaultValue),
  }));

export function toNativeActionResult(
  result: CompanionActionResult,
): CompanionNativeActionResult {
  return {
    ok: result.ok,
    message: result.message,
    next: result.next
      ? { ...result.next, inputs: toNativeInputs(result.next.inputs) }
      : null,
  };
}

export const CompanionNativePlugin = Schema.Struct({
  ...omit(CompanionPlugin.fields, "settings", "values", "actions"),
  settings: list(CompanionNativePluginSetting),
  /** In settings order. */
  values: list(CompanionNativePluginValue),
  actions: list(CompanionNativePluginAction),
});
export type CompanionNativePlugin = typeof CompanionNativePlugin.Type;

export const CompanionNativePluginInstall = Schema.Struct({
  ...CompanionNativePlugin.fields,
  warnings: list(Str),
});

export const CompanionNativePluginList = Schema.Struct({
  ...omit(CompanionPluginList.fields, "plugins"),
  plugins: list(CompanionNativePlugin),
});

export const CompanionNativePluginRescan = Schema.Struct({
  ...omit(CompanionPluginRescan.fields, "plugins"),
  plugins: list(CompanionNativePlugin),
});

export function toNativePlugin(plugin: Plugin): CompanionNativePlugin {
  const { settings, values, actions, ...rest } = plugin;
  return {
    ...rest,
    actions: actions.map((action) => ({
      ...action,
      inputs: toNativeInputs(action.inputs),
    })),
    settings: settings.map(({ default: defaultValue, ...spec }) => ({
      ...spec,
      defaultJson: json(defaultValue),
    })),
    values: settings.map(({ key }) => {
      const value = values[key] ?? null;
      if (value !== null && typeof value === "object") {
        return {
          key,
          valueJson: "null",
          isSet: value.isSet,
          sizeBytes: value.sizeBytes ?? null,
          updatedAt: value.updatedAt ?? null,
        };
      }
      return {
        key,
        valueJson: json(value),
        isSet: value !== null && value !== "",
        sizeBytes: null,
        updatedAt: null,
      };
    }),
  };
}

/** Parses a JSON object sent by a native screen (setting values). */
export function parseJsonObject(text: string): Record<string, unknown> | null {
  try {
    const value: unknown = JSON.parse(text);
    return value !== null && typeof value === "object" && !Array.isArray(value)
      ? (value as Record<string, unknown>)
      : null;
  } catch {
    return null;
  }
}

/**
 * A minimal Aonsoku Companion plugin. `protocol.ts` is the dependency-free
 * runtime copied from the bundled yt-dlp plugin; this file only declares
 * handlers. Write logs with console.error: stdout carries protocol
 * messages only.
 */
import { PluginError, runPlugin } from "./protocol";

let greeting = "Hello";

await runPlugin({
  // Settings from the app arrive here; saving them restarts the plugin.
  initialize: (params) => {
    const value = params.settings.greeting;
    greeting = typeof value === "string" && value ? value : "Hello";
  },

  health: () => ({ status: "healthy", message: null }),

  search: (params) => {
    const query = String(params.query ?? "");
    return {
      items: [
        {
          externalId: `example:${query}`,
          type: "track",
          title: `${greeting}, ${query}`,
          artist: "Example",
          durationSec: null,
          supportsInstantPreview: false,
        },
      ],
    };
  },

  // `params` holds the workflow step's `with:` values; write audio into
  // `workDir` and return the files (paths outside workDir are refused):
  //   return { files: [{ path: "song.m4a", metadata: { title: "…" } }] };
  download: (params, context) => {
    const input = (params.params ?? {}) as Record<string, unknown>;
    context.log("stdout", `would download ${String(input.url ?? "")}`);
    context.progress(100);
    throw new PluginError("NOT_IMPLEMENTED", "Downloads are not written yet");
  },

  action: (params) => ({
    ok: true,
    message: `${greeting} from ${String(params.action)}`,
  }),
});

import { isDev } from "./env";

export const logger = {
  debug: (message: string, ...args: unknown[]) => {
    if (isDev) {
      console.debug(`[logger] ${message}`, ...args);
    }
  },
  info: (message: string, ...args: unknown[]) => {
    if (isDev) {
      console.info(`[logger] ${message}`, ...args);
    }
  },
  error: (message: string, ...args: unknown[]) => {
    console.error(`[logger] ${message}`, ...args);
  },
};

/**
 * A media URL for a log line, with its secrets left out: the Companion
 * `token` and the Subsonic `p`, `t` and `s` parameters.
 */
export function redactMediaUrl(url: string | null | undefined): string {
  return (url ?? "").replace(/([?&](?:token|p|t|s)=)[^&#]*/gi, "$1…");
}

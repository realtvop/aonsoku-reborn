/**
 * YouTube Music's web API, called the way music.youtube.com calls it when
 * nobody is signed in. It is not a documented API and can change any time.
 */
import { PluginError } from "./protocol";

export type Json = Record<string, unknown>;

export interface ClientSettings {
  region: string;
  language: string;
  proxy: string | null;
}

const ORIGIN = "https://music.youtube.com";
const TIMEOUT_MS = 12_000;
const USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";

export class Client {
  /**
   * YouTube's id of this anonymous visitor, from its first answer. Without
   * it the home page has no further pages.
   */
  #visitor: string | null = null;
  /** What the last call failed with, for the plugin's health. */
  lastError: string | null = null;

  constructor(private readonly settings: ClientSettings) {}

  browse(browseId: string, params: string | null, signal?: AbortSignal) {
    return this.#call(
      "browse",
      { browseId, ...(params ? { params } : {}) },
      signal,
    );
  }

  /** The charts of the settings' country. */
  charts(signal?: AbortSignal) {
    return this.#call(
      "browse",
      {
        browseId: "FEmusic_charts",
        formData: { selectedValues: [this.settings.region] },
      },
      signal,
    );
  }

  /** The next page of a `browse` or `next` answer. */
  more(endpoint: "browse" | "next", token: string, signal?: AbortSignal) {
    const page = encodeURIComponent(token);
    return this.#call(
      endpoint,
      endpoint === "next" ? { isAudioOnly: true } : {},
      signal,
      `&ctoken=${page}&continuation=${page}&type=next`,
    );
  }

  search(query: string, params: string, signal?: AbortSignal) {
    return this.#call("search", { query, params }, signal);
  }

  /** Titles, artists and lengths of songs by their ids. */
  queue(videoIds: string[], signal?: AbortSignal) {
    return this.#call("music/get_queue", { videoIds }, signal);
  }

  /** What plays after a song: a radio when `playlistId` is one. */
  next(playlistId: string, videoId: string | null, signal?: AbortSignal) {
    return this.#call(
      "next",
      {
        playlistId,
        ...(videoId ? { videoId } : {}),
        params: "wAEB",
        isAudioOnly: true,
        enablePersistentPlaylistPanel: true,
        tunerSettingValue: "AUTOMIX_SETTING_NORMAL",
      },
      signal,
    );
  }

  async #call(
    endpoint: string,
    body: Json,
    signal?: AbortSignal,
    query = "",
  ): Promise<Json> {
    try {
      const answer = await this.#send(endpoint, body, signal, query);
      this.lastError = null;
      return answer;
    } catch (error) {
      if (signal?.aborted) throw new PluginError("CANCELLED", "Cancelled");
      const reason =
        error instanceof PluginError
          ? error.message
          : `YouTube Music did not answer (${error instanceof Error ? error.message : error})`;
      this.lastError = reason;
      throw error instanceof PluginError
        ? error
        : new PluginError("UPSTREAM_ERROR", reason);
    }
  }

  async #send(
    endpoint: string,
    body: Json,
    signal: AbortSignal | undefined,
    query: string,
  ): Promise<Json> {
    const timeout = AbortSignal.timeout(TIMEOUT_MS);
    const day = new Date().toISOString().slice(0, 10).replaceAll("-", "");
    const response = await fetch(
      `${ORIGIN}/youtubei/v1/${endpoint}?prettyPrint=false${query}`,
      {
        method: "POST",
        headers: {
          "content-type": "application/json",
          origin: ORIGIN,
          "user-agent": USER_AGENT,
          ...(this.#visitor ? { "x-goog-visitor-id": this.#visitor } : {}),
        },
        body: JSON.stringify({
          context: {
            client: {
              clientName: "WEB_REMIX",
              clientVersion: `1.${day}.01.00`,
              hl: this.settings.language,
              gl: this.settings.region,
              ...(this.#visitor ? { visitorData: this.#visitor } : {}),
            },
            user: {},
          },
          ...body,
        }),
        signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
        ...(this.settings.proxy ? { proxy: this.settings.proxy } : {}),
      },
    );
    if (response.status === 404) {
      throw new PluginError("NOT_FOUND", "YouTube Music has no such page");
    }
    if (response.status === 429) {
      throw new PluginError(
        "RATE_LIMITED",
        "YouTube Music is throttling this server; try again later or set a proxy",
      );
    }
    if (!response.ok) {
      throw new PluginError(
        "UPSTREAM_ERROR",
        `YouTube Music answered ${response.status}`,
      );
    }
    const answer = (await response.json()) as Json;
    const visitor = (answer.responseContext as Json | undefined)?.visitorData;
    if (!this.#visitor && typeof visitor === "string") this.#visitor = visitor;
    return answer;
  }
}

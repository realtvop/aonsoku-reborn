/**
 * YouTube Music's web API, called the way music.youtube.com calls it. It is
 * not a documented API and can change any time.
 *
 * With an account, pages and radios are asked for as the account; searches,
 * charts and lengths never are, so searches stay out of its history.
 */
import { type Account, type AccountFile, accountHeaders } from "./account";
import { PluginError } from "./protocol";

export type Json = Record<string, unknown>;

export interface ClientSettings {
  region: string;
  language: string;
  proxy: string | null;
  account: AccountFile;
  /** Called when `signedIn` changes. */
  onSignIn?: () => void;
}

const ORIGIN = "https://music.youtube.com";
const TIMEOUT_MS = 12_000;
const USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";

/** How long a refused account is left out before it is tried again. */
const REFUSED_MS = 10 * 60_000;

export class Client {
  /**
   * YouTube's id of this visitor, from its first answer: one as the
   * account and one without it. Without it the home page has no further
   * pages.
   */
  readonly #visitors = new Map<boolean, string>();
  #refused: { account: Account; at: number } | null = null;
  /** Whether YouTube took the account; null before the first answer. */
  #signedIn: boolean | null = null;
  /** What the last call failed with, for the plugin's health. */
  lastError: string | null = null;

  constructor(private readonly settings: ClientSettings) {}

  get signedIn(): boolean | null {
    return this.#signedIn;
  }

  #setSignedIn(value: boolean) {
    if (value === this.#signedIn) return;
    this.#signedIn = value;
    this.settings.onSignIn?.();
  }

  browse(browseId: string, params: string | null, signal?: AbortSignal) {
    return this.#call(
      "browse",
      { browseId, ...(params ? { params } : {}) },
      signal,
      { asAccount: true },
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
      {
        asAccount: true,
        query: `&ctoken=${page}&continuation=${page}&type=next`,
      },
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
      { asAccount: true },
    );
  }

  /** The menu that names the account. */
  accountMenu(signal?: AbortSignal) {
    return this.#call("account/account_menu", {}, signal, { asAccount: true });
  }

  async #call(
    endpoint: string,
    body: Json,
    signal?: AbortSignal,
    { asAccount = false, query = "" } = {},
  ): Promise<Json> {
    const account = asAccount ? await this.#account() : null;
    try {
      const answer =
        (await this.#send(endpoint, body, signal, query, account)) ??
        (await this.#send(endpoint, body, signal, query, null)) ??
        {};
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

  /** The account, unless YouTube refused these very cookies lately. */
  async #account(): Promise<Account | null> {
    const account = await this.settings.account.get();
    const refused = this.#refused;
    return refused?.account === account &&
      refused !== null &&
      Date.now() - refused.at < REFUSED_MS
      ? null
      : account;
  }

  async #send(
    endpoint: string,
    body: Json,
    signal: AbortSignal | undefined,
    query: string,
    account: Account | null,
  ): Promise<Json | null> {
    // Null means that YouTube refused the account.
    const visitor = this.#visitors.get(account !== null);
    const timeout = AbortSignal.timeout(TIMEOUT_MS);
    const day = new Date().toISOString().slice(0, 10).replaceAll("-", "");
    const response = await fetch(
      `${ORIGIN}/youtubei/v1/${endpoint}?prettyPrint=false${query}`,
      {
        method: "POST",
        // The account's cookies go to no other address.
        redirect: "error",
        headers: {
          "content-type": "application/json",
          origin: ORIGIN,
          "user-agent": USER_AGENT,
          ...(visitor ? { "x-goog-visitor-id": visitor } : {}),
          ...(account ? accountHeaders(account, ORIGIN) : {}),
        },
        body: JSON.stringify({
          context: {
            client: {
              clientName: "WEB_REMIX",
              clientVersion: `1.${day}.01.00`,
              hl: this.settings.language,
              gl: this.settings.region,
              ...(visitor ? { visitorData: visitor } : {}),
            },
            user: {},
          },
          ...body,
        }),
        signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
        ...(this.settings.proxy ? { proxy: this.settings.proxy } : {}),
      },
    );
    if (account && (response.status === 401 || response.status === 403)) {
      this.#setSignedIn(false);
      this.#refused = { account, at: Date.now() };
      return null;
    }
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
    // Cookies that no longer work are no error: YouTube answers with the
    // public page and says so only here.
    const signedIn = account ? loggedIn(answer) : null;
    if (signedIn !== null) this.#setSignedIn(signedIn);
    const given = (answer.responseContext as Json | undefined)?.visitorData;
    if (!visitor && typeof given === "string") {
      this.#visitors.set(account !== null, given);
    }
    return answer;
  }
}

/** What an answer says about being signed in; null when it says nothing. */
function loggedIn(answer: Json): boolean | null {
  const context = answer.responseContext as
    | {
        serviceTrackingParams?: {
          params?: { key?: string; value?: string }[];
        }[];
      }
    | undefined;
  const value = context?.serviceTrackingParams
    ?.flatMap(({ params }) => params ?? [])
    .find(({ key }) => key === "logged_in")?.value;
  return value === undefined ? null : value === "1";
}

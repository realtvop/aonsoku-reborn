import {
  acceptsEmptySubsonicResponse,
  DEFAULT_PROTOCOL_VERSION,
  isSubsonicAuthError,
  protocolVersionNumber,
  readSubsonicError,
  readSubsonicPayload,
  readSubsonicResponse,
  restEndpoint,
  signingSecret,
  stripTrailingSlashes,
  subsonicAuthParams,
  subsonicQueryParams,
} from "@aonsoku/core/subsonic-shared";
import type {
  APIRequestOptions,
  APIResponse,
  LoginOptions,
  LoginResult,
  PingOptions,
  PingResult,
  ServerInfoResult,
  StoreCredentialsOptions,
  StoredCredentials,
} from "@aonsoku/capacitor-native/bridge";
import { AonsokuStore } from "../../core/store";
import { ProtectedValue } from "../../core/protected-value";
import { subsonicFetch } from "./http-agent";

/** How long an address may take before it counts as unreachable. */
const REACHABILITY_TIMEOUT_MS = 6_000;

type CredentialStore = {
  credentials?: StoredCredentials;
  encryptedCredentials?: string;
};

export class DesktopNativeBridgeService {
  private readonly store = new AonsokuStore<CredentialStore>({
    name: "native-credentials",
  });
  private readonly credentials = new ProtectedValue<StoredCredentials>({
    readEncrypted: () => this.store.get("encryptedCredentials"),
    writeEncrypted: (value) => this.store.set("encryptedCredentials", value),
    clearEncrypted: () => this.store.delete("encryptedCredentials"),
    readLegacy: () => this.store.get("credentials"),
    clearLegacy: () => this.store.delete("credentials"),
  });

  storeCredentials(options: StoreCredentialsOptions): void {
    const existing = this.getCredentials();
    const password = options.password || existing?.password;
    if (!password)
      throw new Error("Missing password and no credentials stored");
    this.credentials.set({
      ...options,
      serverUrl: stripTrailingSlashes(options.serverUrl),
      password,
    });
  }

  getCredentials(): StoredCredentials | null {
    return this.credentials.get();
  }

  clearCredentials(): void {
    this.credentials.clear();
  }

  hasCredentials(): { stored: boolean } {
    return { stored: this.getCredentials() !== null };
  }

  async login(options: LoginOptions): Promise<LoginResult> {
    const urls: Array<{ url: string; type: "primary" | "fallback" }> = [
      { url: stripTrailingSlashes(options.url), type: "primary" },
    ];
    if (options.fallbackUrl) {
      urls.push({
        url: stripTrailingSlashes(options.fallbackUrl),
        type: "fallback",
      });
    }

    for (const target of urls) {
      for (const authType of ["token", "password"] as const) {
        const password = signingSecret(options.password, authType);
        const ping = await this.ping({
          url: target.url,
          username: options.username,
          password,
          authType,
        });
        if (!ping.reachable) continue;

        const info = await this.queryServerInfo({ url: target.url });
        this.storeCredentials({
          serverUrl: target.url,
          fallbackUrl: options.fallbackUrl,
          username: options.username,
          password,
          authType,
          protocolVersion: info.protocolVersion,
          serverType: info.serverType,
        });
        return {
          success: true,
          authType,
          protocolVersion: info.protocolVersion,
          serverType: info.serverType,
          activeUrl: target.url,
          activeServerType: target.type,
          password,
        };
      }
    }

    return { success: false, error: "Unable to authenticate with the server" };
  }

  async ping(options: PingOptions): Promise<PingResult> {
    try {
      await this.performRequest(
        {
          serverUrl: stripTrailingSlashes(options.url),
          username: options.username,
          password: options.password,
          authType: options.authType,
          protocolVersion: DEFAULT_PROTOCOL_VERSION,
          serverType: "subsonic",
        },
        { path: "/ping.view" },
      );
      return { reachable: true };
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      if (message.startsWith("auth_failed")) {
        return { reachable: false, error: "auth_failed" };
      }
      if (message.startsWith("network_unreachable")) {
        return { reachable: false, error: "network_unreachable" };
      }
      return { reachable: false, error: "server_error" };
    }
  }

  /**
   * Whether the server answers at one of its addresses. Any answer counts but
   * a gateway's error.
   */
  async isServerReachable(): Promise<boolean> {
    const credentials = this.getCredentials();
    if (!credentials) return true;
    const { serverUrl, fallbackUrl } = credentials;
    const answers = await Promise.all(
      [serverUrl, fallbackUrl].map(async (url) => {
        if (!url) return false;
        try {
          const response = await subsonicFetch(
            this.buildUrl(
              { ...credentials, serverUrl: stripTrailingSlashes(url) },
              { path: "/ping.view" },
            ),
            { signal: AbortSignal.timeout(REACHABILITY_TIMEOUT_MS) },
          );
          return ![502, 503, 504].includes(response.status);
        } catch {
          return false;
        }
      }),
    );
    return answers.includes(true);
  }

  async queryServerInfo(options: { url: string }): Promise<ServerInfoResult> {
    const probe: StoredCredentials = {
      serverUrl: stripTrailingSlashes(options.url),
      username: "probe",
      password: signingSecret("probe", "token"),
      authType: "token",
      protocolVersion: DEFAULT_PROTOCOL_VERSION,
      serverType: "subsonic",
    };
    try {
      const response = await this.performRequest(probe, {
        path: "/ping.view",
      });
      const version = String(response.data.version ?? DEFAULT_PROTOCOL_VERSION);
      return {
        protocolVersion: version,
        protocolVersionNumber: protocolVersionNumber(version) || 1160,
        serverType: String(response.data.type ?? "subsonic").toLowerCase(),
      };
    } catch {
      return {
        protocolVersion: DEFAULT_PROTOCOL_VERSION,
        protocolVersionNumber: protocolVersionNumber(DEFAULT_PROTOCOL_VERSION),
        serverType: "subsonic",
      };
    }
  }

  async request(options: APIRequestOptions): Promise<APIResponse> {
    const credentials = this.getCredentials();
    if (!credentials) throw new Error("missing_credentials: No credentials");
    return this.performRequest(credentials, options);
  }

  async downloadBinary(
    path: string,
    query: Record<string, string | number>,
  ): Promise<{ data: Buffer; contentType: string }> {
    const credentials = this.getCredentials();
    if (!credentials) throw new Error("missing_credentials: No credentials");
    const url = this.buildUrl(credentials, { path, query });
    let response: Response;
    try {
      response = await subsonicFetch(url, {
        signal: AbortSignal.timeout(30_000),
      });
    } catch (error) {
      throw new Error(
        `network_unreachable: ${error instanceof Error ? error.message : error}`,
      );
    }
    if (!response.ok) throw new Error(`http_error: HTTP ${response.status}`);
    const contentType =
      response.headers.get("content-type") ?? "application/octet-stream";
    if (
      (path.endsWith("getCoverArt.view") || path.endsWith("getAvatar.view")) &&
      !contentType.startsWith("image/") &&
      contentType !== "application/octet-stream"
    ) {
      // Subsonic commonly returns a JSON error with HTTP 200 for media
      // endpoints. Never persist that error document as a cover file.
      throw new Error(`server_error: expected image, got ${contentType}`);
    }
    const data = Buffer.from(await response.arrayBuffer());
    return {
      data,
      contentType,
    };
  }

  getMediaUrl(path: string, query: Record<string, string | number>): URL {
    const credentials = this.getCredentials();
    if (!credentials) throw new Error("missing_credentials: No credentials");
    return this.buildUrl(credentials, { path, query });
  }

  private async performRequest(
    credentials: StoredCredentials,
    options: APIRequestOptions,
  ): Promise<APIResponse> {
    const url = this.buildUrl(credentials, options);
    let response: Response;
    try {
      response = await subsonicFetch(url, {
        method: options.method ?? "GET",
        body: options.body,
        signal: AbortSignal.timeout(30_000),
      });
    } catch (error) {
      throw new Error(
        `network_unreachable: ${error instanceof Error ? error.message : error}`,
      );
    }
    if (!response.ok) {
      throw new Error(`http_error: HTTP ${response.status}`);
    }

    let payload: unknown;
    try {
      payload = await readSubsonicPayload(
        response,
        acceptsEmptySubsonicResponse(options.path),
      );
    } catch {
      throw new Error("parse_error: Failed to parse Subsonic response");
    }
    const data = readSubsonicResponse(payload);
    if (!data) throw new Error("parse_error: Missing subsonic response");
    if (data.status === "failed") {
      const detail = readSubsonicError(data);
      const prefix = isSubsonicAuthError(detail.code)
        ? "auth_failed"
        : "server_error";
      throw new Error(`${prefix}: ${detail.message ?? "Request failed"}`);
    }
    if (data.status !== "ok") {
      throw new Error("parse_error: Invalid Subsonic response status");
    }
    return {
      count: Number.parseInt(response.headers.get("x-total-count") ?? "0", 10),
      data,
    };
  }

  private buildUrl(
    credentials: StoredCredentials,
    options: Pick<APIRequestOptions, "path" | "query">,
  ): URL {
    const pathAndQuery = options.path.split("?", 2);
    const url = new URL(
      restEndpoint(
        stripTrailingSlashes(credentials.serverUrl),
        pathAndQuery[0],
      ),
    );
    if (pathAndQuery[1]) {
      for (const [key, value] of new URLSearchParams(pathAndQuery[1])) {
        url.searchParams.append(key, value);
      }
    }
    const auth = subsonicAuthParams(
      credentials.username,
      credentials.password ?? "",
      credentials.authType === "token" ? "token" : "password",
    );
    const params = subsonicQueryParams(
      auth,
      credentials.protocolVersion || DEFAULT_PROTOCOL_VERSION,
    );
    for (const [key, value] of Object.entries(params)) {
      url.searchParams.set(key, value);
    }
    for (const [key, value] of Object.entries(options.query ?? {})) {
      url.searchParams.set(key, String(value));
    }
    return url;
  }
}

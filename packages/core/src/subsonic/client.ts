import {
  acceptsEmptySubsonicResponse,
  parseSubsonicResponse,
} from "./shared.ts";
import { Effect } from "effect";
import type { HostHttp } from "../host/index.ts";
import { normalizeServerUrl, type AccountScope } from "../session/account.ts";
import {
  authParams,
  DEFAULT_PROTOCOL_VERSION,
  type SubsonicCredentials,
  signingSecret,
  supportsToken,
} from "./auth.ts";
import { type AuthType, SubsonicError } from "./models.ts";
import { decodeResponse, type JsonObject, serverInfo } from "./response.ts";
import { serverURLFallback } from "./server-url-fallback.ts";

export type Query = ReadonlyArray<readonly [name: string, value: string]>;

export function queryParams(
  values: Readonly<
    Record<string, string | number | boolean | null | undefined>
  >,
): Query {
  return Object.entries(values).flatMap(([key, value]) =>
    value == null ? [] : [[key, String(value)]],
  );
}

export function buildRestUrl(
  baseUrl: string,
  endpoint: string,
  signed: Readonly<Record<string, string>>,
  query: Query,
) {
  return Effect.try({
    try: () => {
      const params = [...Object.entries(signed), ...query]
        .map(
          ([key, value]) =>
            `${encodeURIComponent(key)}=${encodeURIComponent(value)}`,
        )
        .join("&");
      return `${baseUrl}/rest/${endpoint}.view?${params}`;
    },
    catch: () => new SubsonicError({ kind: "invalidRequest" }),
  });
}

export function request(
  http: HostHttp["Service"],
  baseUrl: string,
  endpoint: string,
  signed: Readonly<Record<string, string>>,
  query: Query,
  timeoutMs: number,
  idempotent = true,
) {
  return requestWithHeaders(
    http,
    baseUrl,
    endpoint,
    signed,
    query,
    timeoutMs,
    idempotent,
  ).pipe(Effect.map(({ body }) => body));
}

export function requestWithHeaders(
  http: HostHttp["Service"],
  baseUrl: string,
  endpoint: string,
  signed: Readonly<Record<string, string>>,
  query: Query,
  timeoutMs: number,
  idempotent: boolean,
  method = "GET",
) {
  return buildRestUrl(baseUrl, endpoint, signed, query).pipe(
    Effect.flatMap((url) =>
      Effect.suspend(() =>
        http.httpRequest({
          method,
          url,
          headers: { Accept: "application/json" },
          body: null,
          timeoutMs,
          idempotent,
        }),
      ).pipe(
        Effect.catch(({ kind }) => {
          if (kind === "cancelled") return Effect.interrupt;
          return Effect.fail(
            new SubsonicError({ kind: kind === "other" ? "transport" : kind }),
          );
        }),
      ),
    ),
    Effect.flatMap((response) =>
      decodeResponse(response, acceptsEmptySubsonicResponse(endpoint)).pipe(
        Effect.map((body) => ({ body, headers: response.headers })),
      ),
    ),
  );
}

export function probeServer(http: HostHttp["Service"], url: string) {
  const base = normalizeServerUrl(url);
  if (!base) return Effect.fail(new SubsonicError({ kind: "invalidRequest" }));
  return buildRestUrl(
    base,
    "ping",
    authParams("probe", signingSecret("probe", "token"), "token"),
    [],
  ).pipe(
    Effect.flatMap((url) =>
      http.httpRequest({
        method: "GET",
        url,
        headers: { Accept: "application/json" },
        body: null,
        timeoutMs: 5_000,
        idempotent: true,
      }),
    ),
    Effect.flatMap(({ body }) =>
      Effect.try({
        try: () => {
          const response = parseSubsonicResponse(body, true);
          if (!response) throw new Error();
          return serverInfo(response);
        },
        catch: () => new SubsonicError({ kind: "invalidResponse" }),
      }),
    ),
    Effect.mapError((error) =>
      error instanceof SubsonicError
        ? error
        : new SubsonicError({ kind: "transport" }),
    ),
  );
}

export function authenticate(
  http: HostHttp["Service"],
  account: AccountScope,
  fallbackUrl: string | null,
  password: string,
): Effect.Effect<SubsonicCredentials, SubsonicError> {
  return Effect.gen(function* () {
    const token = signingSecret(password, "token");
    let legacy: string | undefined;

    interface ProbeResult {
      readonly response: JsonObject;
      readonly authType: AuthType;
      readonly secret: string;
    }

    function probe(
      url: string,
      timeoutMs: number,
      authType: AuthType,
      version: string,
    ): Effect.Effect<ProbeResult, SubsonicError> {
      const ping = (type: AuthType, protocol: string) => {
        const secret =
          type === "token"
            ? token
            : (legacy ??= signingSecret(password, "password"));
        return request(
          http,
          url,
          "ping",
          authParams(account.username, secret, type, protocol),
          [],
          timeoutMs,
        ).pipe(
          Effect.map((response) => ({ response, authType: type, secret })),
        );
      };
      return ping(authType, version).pipe(
        Effect.catch((error) => {
          const advertised = error.protocolVersion;
          if (
            error.kind !== "protocol" ||
            !advertised ||
            advertised === version
          ) {
            return Effect.fail(error);
          }
          return ping(
            supportsToken(advertised) ? authType : "password",
            advertised,
          );
        }),
      );
    }

    const { value, activeUrl } = yield* serverURLFallback(
      { ...account, fallbackUrl, activeUrl: account.primaryServerUrl },
      true,
      (url, timeoutMs) =>
        probe(url, timeoutMs, "token", DEFAULT_PROTOCOL_VERSION).pipe(
          Effect.catch((error) =>
            error.kind === "authentication"
              ? probe(
                  url,
                  timeoutMs,
                  "password",
                  error.protocolVersion ?? DEFAULT_PROTOCOL_VERSION,
                ).pipe(
                  Effect.mapError((legacyError) =>
                    legacyError.kind === "authentication" ||
                    legacyError.kind === "server"
                      ? legacyError
                      : error,
                  ),
                )
              : Effect.fail(error),
          ),
          Effect.flatMap((result) => {
            const version = serverInfo(result.response).protocolVersion;
            return result.authType === "token" && !supportsToken(version)
              ? probe(url, timeoutMs, "password", version)
              : Effect.succeed(result);
          }),
        ),
    );
    return {
      account,
      fallbackUrl,
      activeUrl,
      authType: value.authType,
      secret: value.secret,
      server: serverInfo(value.response),
    };
  });
}

import { hex, md5 } from "./md5.ts";

export const SUBSONIC_SALT = "40n50kuPl4y3r";
export const DEFAULT_PROTOCOL_VERSION = "1.16.0";
export const SUBSONIC_CLIENT_NAME = "Aonsoku";

export type SubsonicAuthParams =
  | { u: string; t: string; s: string }
  | { u: string; p: string };

export function subsonicAuthParams(
  username: string,
  secret: string,
  authType: "token" | "password",
): SubsonicAuthParams {
  return authType === "token"
    ? { u: username, t: secret, s: SUBSONIC_SALT }
    : { u: username, p: secret };
}

export function subsonicQueryParams(
  auth: SubsonicAuthParams,
  protocolVersion = DEFAULT_PROTOCOL_VERSION,
): Record<string, string> {
  return { ...auth, v: protocolVersion, c: SUBSONIC_CLIENT_NAME, f: "json" };
}

export function legacyPasswordHex(password: string): string {
  return password
    .split("")
    .map((character) => character.charCodeAt(0).toString(16).padStart(2, "0"))
    .join("");
}

export function signingSecret(
  password: string,
  authType: "token" | "password",
  passwordEncoding: "utf8" | "legacy" = "utf8",
): string {
  if (authType === "token")
    return md5(new TextEncoder().encode(password + SUBSONIC_SALT));
  const encoded =
    passwordEncoding === "legacy"
      ? legacyPasswordHex(password)
      : hex(new TextEncoder().encode(password));
  return `enc:${encoded}`;
}

export function protocolVersion(value: unknown): string | undefined {
  return typeof value === "string" && /^\d{1,4}(\.\d{1,4}){1,2}$/.test(value)
    ? value
    : undefined;
}

export function protocolVersionNumber(version: string): number {
  return Number.parseInt(version.replaceAll(".", ""), 10);
}

export function stripTrailingSlashes(value: string): string {
  return value.replace(/\/+$/, "");
}

export function restEndpoint(baseUrl: string, path: string): string {
  return `${baseUrl}/rest/${path.replace(/^\//, "")}`;
}

// Normalize account identity without requiring a WHATWG URL implementation.
export function normalizeServerUrl(value: string): string | null {
  const address = value.trim().split(/[?#]/, 1)[0];
  const match =
    /^(https?):\/\/(\[[\da-f:.]+\]|[^\s\\/:@[\]]+)(?::(\d{1,5}))?(\/[^\s\\]*)?$/i.exec(
      address,
    );
  if (!match) return null;
  const [, rawScheme, host, rawPort, path = ""] = match;
  const scheme = rawScheme.toLowerCase();
  const port = rawPort === undefined ? null : Number(rawPort);
  if (port !== null && (port < 1 || port > 65535)) return null;
  const portSuffix =
    port === null || port === (scheme === "http" ? 80 : 443) ? "" : `:${port}`;
  return `${scheme}://${host.toLowerCase()}${portSuffix}${stripTrailingSlashes(path)}`;
}

type SubsonicEnvelope = Record<string, unknown>;

function record(value: unknown): SubsonicEnvelope | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as SubsonicEnvelope)
    : undefined;
}

export function readSubsonicResponse(
  value: unknown,
): SubsonicEnvelope | undefined {
  return record(record(value)?.["subsonic-response"]);
}

export function readSubsonicError(envelope: SubsonicEnvelope | undefined) {
  const error = record(envelope?.error);
  const raw = error?.code;
  const code =
    typeof raw === "string" && /^-?\d+$/.test(raw) ? Number(raw) : raw;
  return {
    code:
      typeof code === "number" && Number.isSafeInteger(code) ? code : undefined,
    message: typeof error?.message === "string" ? error.message : undefined,
  };
}

export function isSubsonicAuthError(code: number | undefined): boolean {
  return code === 40 || code === 41;
}

function xmlAttributes(source: string): SubsonicEnvelope | undefined {
  const fields: SubsonicEnvelope = Object.create(null);
  let end = 0;
  for (const match of source.matchAll(
    /\s+([\w:.-]+)\s*=\s*(?:"([^"<]*)"|'([^'<]*)')/g,
  )) {
    const [, name, double, single] = match;
    if (match.index !== end || name in fields) return undefined;
    end += match[0].length;
    fields[name] = (double ?? single).replace(
      /&(#x[\da-f]+|#\d+|amp|lt|gt|quot|apos);/gi,
      (entity, token: string) => {
        switch (token) {
          case "amp":
            return "&";
          case "lt":
            return "<";
          case "gt":
            return ">";
          case "quot":
            return '"';
          case "apos":
            return "'";
        }
        const code = token.startsWith("#x")
          ? Number.parseInt(token.slice(2), 16)
          : Number(token.slice(1));
        return code > 0 && code <= 0x10ffff
          ? String.fromCodePoint(code)
          : entity;
      },
    );
  }
  return source.slice(end).trim() === "" ? fields : undefined;
}

const emptyResponseEndpoints = new Set([
  "ping",
  "scrobble",
  "star",
  "unstar",
  "setRating",
  "createPlaylist",
  "updatePlaylist",
  "deletePlaylist",
  "createInternetRadioStation",
  "updateInternetRadioStation",
  "deleteInternetRadioStation",
]);

export function acceptsEmptySubsonicResponse(path: string): boolean {
  const endpoint = path.split("?", 1)[0].split("/").pop() ?? "";
  return emptyResponseEndpoints.has(endpoint.replace(/\.view$/, ""));
}

export function parseSubsonicResponse(
  body: string,
  allowEmptyXmlSuccess = false,
): SubsonicEnvelope | undefined {
  const source = body.trim();
  if (!source.startsWith("<")) {
    try {
      return readSubsonicResponse(JSON.parse(source));
    } catch {
      return undefined;
    }
  }

  return parseSubsonicXml(source, allowEmptyXmlSuccess);
}

// XML decoding covers only empty success envelopes and the error element.
function parseSubsonicXml(
  source: string,
  allowEmptySuccess: boolean,
): SubsonicEnvelope | undefined {
  const xml = source
    .replace(/^<\?xml\s[^?]*\?>/, "")
    .replace(/<!--[\s\S]*?-->/g, "")
    .trim();
  const root =
    /^<subsonic-response(?=[\s/>])((?:[^<>"']|"[^"]*"|'[^']*')*)>/.exec(xml);
  if (!root) return undefined;
  const selfClosing = root[1].endsWith("/");
  const envelope = xmlAttributes(selfClosing ? root[1].slice(0, -1) : root[1]);
  if (!envelope) return undefined;
  const rest = xml.slice(root[0].length);
  const children = selfClosing
    ? rest === ""
      ? ""
      : undefined
    : /^([\s\S]*)<\/subsonic-response\s*>$/.exec(rest)?.[1].trim();
  if (children === undefined) return undefined;
  if (children === "") {
    return envelope.status === "failed" ||
      (allowEmptySuccess && envelope.status === "ok")
      ? envelope
      : undefined;
  }

  // A partial parse of an XML list could be mistaken for an empty collection.
  if (envelope.status !== "failed") return undefined;
  const error =
    /^<error(?=[\s/>])((?:[^<>"']|"[^"]*"|'[^']*')*)(?:\/>|>\s*<\/error\s*>)$/.exec(
      children,
    );
  if (!error) return undefined;
  const detail = xmlAttributes(error[1]);
  return detail ? { ...envelope, error: detail } : undefined;
}

// Callers retain their transport error mapping and credential storage.
export async function readSubsonicPayload(
  response: Response,
  allowEmptyXmlSuccess = false,
): Promise<unknown> {
  const body = (await response.text()).trim();
  if (body.startsWith("<")) {
    const envelope = parseSubsonicXml(body, allowEmptyXmlSuccess);
    return envelope && { "subsonic-response": envelope };
  }
  return JSON.parse(body);
}

export function scrobbleQuery(
  songId: string,
  submission: boolean,
  timeMs: number | null,
) {
  return {
    id: songId,
    submission: String(submission),
    ...(timeMs === null ? {} : { time: timeMs }),
  };
}

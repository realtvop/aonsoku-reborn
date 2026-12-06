import { Schema } from "effect";

export const AccountScope = Schema.Struct({
  primaryServerUrl: Schema.String,
  username: Schema.String,
});
export type AccountScope = typeof AccountScope.Type;

// QuickJS has no WHATWG URL global. Normalize only the parts irrelevant to
// identity. A server's scheme, path case and user name remain significant.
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
  return `${scheme}://${host.toLowerCase()}${portSuffix}${path.replace(/\/+$/, "")}`;
}

export function sameAccount(left: AccountScope, right: AccountScope): boolean {
  return (
    left.primaryServerUrl === right.primaryServerUrl &&
    left.username === right.username
  );
}

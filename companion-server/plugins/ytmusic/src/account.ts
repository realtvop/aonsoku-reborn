/**
 * The listener's YouTube sign-in: the cookies of an uploaded cookies.txt,
 * and the header YouTube's own pages prove them with. They go only to
 * music.youtube.com.
 */
import { stat } from "node:fs/promises";

/** Newer accounts may lack the first one. */
const PROOF_COOKIES = ["SAPISID", "__Secure-3PAPISID"];

export interface Account {
  cookie: string;
  /** The value requests are signed with. */
  secret: string;
}

/**
 * Reads a Netscape cookies.txt. Null when it holds no YouTube sign-in that
 * is still valid.
 */
export function readAccount(text: string, now = Date.now()): Account | null {
  const cookies = new Map<string, string>();
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.replace(/^#HttpOnly_/, "");
    if (line.startsWith("#")) continue;
    const [domain, , , , expires, name, value] = line.split("\t");
    if (!name || value === undefined) continue;
    if (!/^\.?(music\.)?youtube\.com$/i.test(domain)) continue;
    // 0 is a cookie of the browser session, without a date.
    if (Number(expires) > 0 && Number(expires) * 1000 <= now) continue;
    // Nothing that could end the header or start another cookie.
    if (!/^[\x21-\x3a\x3c-\x7e]*$/.test(value)) continue;
    cookies.set(name, value);
  }
  const secret = PROOF_COOKIES.map((name) => cookies.get(name)).find(Boolean);
  if (!secret) return null;
  return {
    secret,
    cookie: [...cookies].map(([name, value]) => `${name}=${value}`).join("; "),
  };
}

/**
 * The uploaded file. It is read again when it changes: yt-dlp, which may
 * share it, saves the cookies YouTube renews there.
 */
export class AccountFile {
  #account: Account | null = null;
  #version: string | null = null;

  constructor(private readonly file: string | null) {}

  /** Whether a file was uploaded, valid or not. */
  get isSet(): boolean {
    return this.file !== null;
  }

  async get(): Promise<Account | null> {
    if (!this.file) return null;
    const info = await stat(this.file).catch(() => null);
    if (!info) return this.#account;
    const version = `${info.mtimeMs}:${info.size}`;
    if (version === this.#version) return this.#account;
    const text = await Bun.file(this.file)
      .text()
      .catch(() => "");
    const account = readAccount(text);
    // Caught while it was being written: keep the last one, look again.
    if (!account && this.#account) return this.#account;
    this.#version = version;
    this.#account = account;
    return account;
  }
}

/** The headers that sign a request of `origin` in as the account. */
export function accountHeaders(
  account: Account,
  origin: string,
  now = Date.now(),
): Record<string, string> {
  const seconds = Math.floor(now / 1000);
  const hash = new Bun.CryptoHasher("sha1")
    .update(`${seconds} ${account.secret} ${origin}`)
    .digest("hex");
  return {
    cookie: account.cookie,
    authorization: `SAPISIDHASH ${seconds}_${hash}`,
    "x-goog-authuser": "0",
    "x-origin": origin,
  };
}

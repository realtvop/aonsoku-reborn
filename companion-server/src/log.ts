const SECRET_PARAMS = ["token", "t", "s", "p", "password", "apiKey"];

/** Removes secrets carried in URL query strings before anything is logged. */
export function redactUrl(raw: string): string {
  const queryStart = raw.indexOf("?");
  if (queryStart < 0) return raw;
  const base = raw.slice(0, queryStart);
  const query = raw.slice(queryStart + 1);
  const redacted = query
    .split("&")
    .map((pair) => {
      const eq = pair.indexOf("=");
      const key = eq < 0 ? pair : pair.slice(0, eq);
      if (eq >= 0 && SECRET_PARAMS.includes(decodeSafe(key))) {
        return `${key}=REDACTED`;
      }
      return pair;
    })
    .join("&");
  return `${base}?${redacted}`;
}

/** Masks bearer tokens and URL secrets inside free-form text. */
export function redactText(text: string): string {
  return text
    .replace(/(Bearer\s+)[^\s"']+/gi, "$1REDACTED")
    .replace(/([?&](?:token|t|s|p|password|apiKey)=)[^&\s"']+/g, "$1REDACTED");
}

function decodeSafe(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

type Level = "debug" | "info" | "warn" | "error";
const ORDER: Record<Level, number> = {
  debug: 10,
  info: 20,
  warn: 30,
  error: 40,
};
let threshold: Level =
  (process.env.LOG_LEVEL as Level) in ORDER
    ? (process.env.LOG_LEVEL as Level)
    : "info";

export function setLogLevel(level: Level) {
  threshold = level;
}

function write(level: Level, scope: string, message: string) {
  if (ORDER[level] < ORDER[threshold]) return;
  const line = `${new Date().toISOString()} ${level.toUpperCase()} [${scope}] ${redactText(message)}`;
  if (level === "error" || level === "warn") console.error(line);
  else console.log(line);
}

export function logger(scope: string) {
  return {
    debug: (message: string) => write("debug", scope, message),
    info: (message: string) => write("info", scope, message),
    warn: (message: string) => write("warn", scope, message),
    error: (message: string) => write("error", scope, message),
  };
}

export type Logger = ReturnType<typeof logger>;

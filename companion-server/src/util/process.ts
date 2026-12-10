import { logger } from "../log";

const log = logger("process");

export interface RunOptions {
  cwd?: string;
  env?: Record<string, string>;
  signal?: AbortSignal;
  /** Milliseconds before the process group is killed. */
  timeoutMs?: number;
  onStdoutLine?: (line: string) => void;
  onStderrLine?: (line: string) => void;
  stdin?: string;
  /** Upper bound for captured stdout, in bytes. */
  maxCaptureBytes?: number;
}

export interface RunResult {
  exitCode: number;
  stdout: string;
  stderr: string;
}

export class ProcessError extends Error {
  constructor(
    message: string,
    readonly result: RunResult,
  ) {
    super(message);
  }
}

/** Environment passed to child processes: never the server's secrets. */
export function baseChildEnv(extra: Record<string, string> = {}) {
  const keep = ["PATH", "HOME", "LANG", "LC_ALL", "TZ", "TMPDIR", "USER"];
  const env: Record<string, string> = {};
  for (const key of keep) {
    const value = process.env[key];
    if (value !== undefined) env[key] = value;
  }
  return { ...env, ...extra };
}

/**
 * Runs a command from an argument array (never through a shell) in its own
 * process group, so cancellation terminates every descendant.
 */
export async function runProcess(
  cmd: string[],
  options: RunOptions = {},
): Promise<RunResult> {
  const child = Bun.spawn({
    cmd,
    cwd: options.cwd,
    env: options.env ?? baseChildEnv(),
    stdin: options.stdin === undefined ? "ignore" : "pipe",
    stdout: "pipe",
    stderr: "pipe",
    detached: true,
  });

  if (options.stdin !== undefined && child.stdin) {
    child.stdin.write(options.stdin);
    child.stdin.end();
  }

  let killed = false;
  const kill = () => {
    if (killed) return;
    killed = true;
    killProcessGroup(child.pid);
  };
  const onAbort = () => kill();
  options.signal?.addEventListener("abort", onAbort, { once: true });
  if (options.signal?.aborted) kill();
  const timer =
    options.timeoutMs === undefined
      ? undefined
      : setTimeout(kill, options.timeoutMs);

  const max = options.maxCaptureBytes ?? 8 * 1024 * 1024;
  const [stdout, stderr] = await Promise.all([
    readLines(child.stdout, options.onStdoutLine, max),
    readLines(child.stderr, options.onStderrLine, 256 * 1024),
  ]);
  const exitCode = await child.exited;
  clearTimeout(timer);
  options.signal?.removeEventListener("abort", onAbort);

  const result = { exitCode, stdout, stderr };
  if (options.signal?.aborted) {
    throw new ProcessError("Process cancelled", result);
  }
  if (killed) throw new ProcessError("Process timed out", result);
  return result;
}

export function killProcessGroup(pid: number) {
  try {
    process.kill(-pid, "SIGTERM");
  } catch {
    try {
      process.kill(pid, "SIGTERM");
    } catch {
      return;
    }
  }
  setTimeout(() => {
    try {
      process.kill(-pid, "SIGKILL");
    } catch {
      // Already gone.
    }
  }, 5000).unref();
}

async function readLines(
  stream: ReadableStream<Uint8Array>,
  onLine: ((line: string) => void) | undefined,
  maxBytes: number,
): Promise<string> {
  const decoder = new TextDecoder();
  let captured = "";
  let pending = "";
  try {
    for await (const chunk of stream) {
      const text = decoder.decode(chunk, { stream: true });
      if (captured.length < maxBytes) captured += text;
      if (!onLine) continue;
      pending += text;
      const parts = pending.split(/\r\n|\n|\r/);
      pending = parts.pop() ?? "";
      for (const line of parts) if (line.length > 0) onLine(line);
    }
  } catch (error) {
    log.debug(`stream closed: ${String(error)}`);
  }
  if (onLine && pending.length > 0) onLine(pending);
  return captured;
}

/** True when `cmd --version`-style probing succeeds. */
export async function commandAvailable(cmd: string[]): Promise<boolean> {
  try {
    const result = await runProcess(cmd, { timeoutMs: 10_000 });
    return result.exitCode === 0;
  } catch {
    return false;
  }
}

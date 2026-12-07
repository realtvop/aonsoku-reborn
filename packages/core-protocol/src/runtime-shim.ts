export interface HostBridgeGlobals {
  __host_post_frame(utf8Json: string): void;
  __host_set_timer(id: number, delayMs: number): void;
  __host_clear_timer(id: number): void;
  __host_now_ms(): number;
  __host_random_bytes(length: number): Uint8Array;
  __host_log(level: number, source: string, msg: string): void;
  __qjs_on_timer?(id: number): void;
}

type TimerCallback = (...args: unknown[]) => void;
const timers = new Map<number, () => void>();
let nextTimerId = 0;

export function installRuntimeShim(): void {
  const globals: typeof globalThis & Partial<HostBridgeGlobals> = globalThis;
  const {
    __host_set_timer: setTimer,
    __host_clear_timer: clearTimer,
    __host_now_ms: now,
    __host_random_bytes: randomBytes,
    __host_log: log,
  } = globals;
  if (setTimer && clearTimer) {
    globals.__qjs_on_timer = (id) => {
      const callback = timers.get(id);
      timers.delete(id);
      callback?.();
    };
    Object.assign(globals, {
      setTimeout(callback: TimerCallback, delay = 0, ...args: unknown[]) {
        const id = ++nextTimerId;
        timers.set(id, () => callback(...args));
        try {
          setTimer(id, Number.isFinite(delay) ? Math.max(0, delay) : 0);
        } catch (error) {
          timers.delete(id);
          throw error;
        }
        return id;
      },
      clearTimeout(id: number) {
        if (timers.delete(id)) clearTimer(id);
      },
    });
  }

  if (now && typeof globals.performance?.now !== "function") {
    const perf = (globals.performance ??= {} as Performance);
    Object.defineProperty(perf, "now", { configurable: true, value: now });
  }
  if (randomBytes) {
    const crypto = (globals.crypto ??= {} as Crypto);
    crypto.getRandomValues = (view) => {
      const tag = Object.prototype.toString.call(view);
      if (
        !ArrayBuffer.isView(view) ||
        !/^\[object (?:Int|Uint|BigInt|BigUint)\d/.test(tag)
      ) {
        throw new TypeError("Expected an integer typed array");
      }
      const { buffer, byteLength, byteOffset } = view;
      if (byteLength > 65_536) throw new RangeError("Too many random bytes");
      const bytes = new Uint8Array(buffer, byteOffset, byteLength);
      bytes.set(randomBytes(byteLength));
      return view;
    };
  }
  if (log) {
    const console = (globals.console ??= {} as Console);
    const levels = { debug: 0, log: 1, info: 1, warn: 2, error: 3 };
    for (const [method, level] of Object.entries(levels)) {
      Object.assign(console, {
        [method]: (...args: unknown[]) =>
          log(level, "js", args.map(String).join(" ")),
      });
    }
  }
}

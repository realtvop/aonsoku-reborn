import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import type { AppContext } from "./app";
import type { Config } from "./config";
import { openDatabase } from "./db";
import { logger } from "./log";
import { TagService } from "./media/tags";
import { NavidromeIdentityVerifier, NavidromeScanner } from "./navidrome";
import { ProviderRegistry } from "./providers/registry";
import { ServicePool } from "./services/pool";
import { randomToken } from "./util/ids";
import { ArtifactManager } from "./workflow/artifacts";
import { RunManager } from "./workflow/engine";
import { RunStore } from "./workflow/store";

const log = logger("bootstrap");

/**
 * Without a configured token the server creates one in `${DATA_DIR}/token`
 * (mode 0600), so the API is never open by accident.
 */
export function ensureToken(config: Config): string | null {
  if (config.auth.tokens.length > 0) return null;
  const file = path.join(config.dataDir, "token");
  let token = existsSync(file) ? readFileSync(file, "utf8").trim() : "";
  if (!token) {
    token = randomToken(32);
    writeFileSync(file, `${token}\n`, { mode: 0o600 });
    log.info(`generated an access token in ${file}`);
  }
  try {
    chmodSync(file, 0o600);
  } catch {
    // Best effort on filesystems without permissions.
  }
  config.auth.tokens.push(token);
  return file;
}

export async function createContext(
  config: Config,
  options: { background?: boolean; reload?: () => Promise<void> } = {},
): Promise<AppContext & { dispose: () => void }> {
  ensureToken(config);
  const db = openDatabase(config.dataDir);
  const store = new RunStore(db);
  const tags = new TagService(config);
  const scanner = new NavidromeScanner(config);
  const identity = new NavidromeIdentityVerifier(
    config.auth.allowedIdentityOrigins,
  );
  const services = new ServicePool(config.services);
  const providers = new ProviderRegistry(config, services);
  await providers.load();
  const artifacts = new ArtifactManager(config, store, tags, scanner);
  const runs = new RunManager(
    config,
    store,
    artifacts,
    providers,
    services,
    tags,
  );
  await runs.load();
  runs.recoverInterrupted();

  if (options.background !== false) {
    services.startEager();
    providers.refreshHealth();
    providers.startHealthLoop();
    runs.startSweeper();
    runs.sweepExpired();
    tags.available();
  }

  return {
    config,
    store,
    runs,
    artifacts,
    providers,
    services,
    tags,
    scanner,
    identity,
    reload: options.reload,
    dispose: () => {
      runs.dispose();
      providers.dispose();
      services.dispose();
      scanner.dispose();
      db.close();
    },
  };
}

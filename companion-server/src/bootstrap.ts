import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { GitHubClient } from "./admin/github";
import { PluginManager, recoverPluginChanges } from "./admin/plugins";
import type { AppContext } from "./app";
import {
  AcquisitionManager,
  type AcquisitionTimings,
} from "./catalog/acquisitions";
import { Holdings } from "./catalog/holdings";
import { ItemStore } from "./catalog/items";
import { LibraryIndex } from "./catalog/library-index";
import { SourceIndex } from "./catalog/sources";
import type { Config } from "./config";
import { openDatabase } from "./db";
import { errorMessage } from "./http/errors";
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

export interface ContextOptions {
  /** Timers, health loops, the folder watcher and update checks. */
  background?: boolean;
  reload?: () => Promise<void>;
  /** Replaces `fetch` for GitHub (tests serve fixtures through it). */
  fetch?: (input: string, init?: RequestInit) => Promise<Response>;
  /** How long a plugin change waits for calls in flight (tests shorten it). */
  busyWaitMs?: number;
  /** Called between the steps of a plugin swap (tests fail or stop one). */
  pluginStep?: (step: string) => void | Promise<void>;
  /** Shorter waits for tests. */
  acquisitions?: AcquisitionTimings;
}

export type Context = AppContext & {
  dispose: () => void;
  /** Cancels runs, waits for them to record it, then disposes. */
  shutdown: (timeoutMs?: number) => Promise<void>;
};

export async function createContext(
  config: Config,
  options: ContextOptions = {},
): Promise<Context> {
  ensureToken(config);
  const db = openDatabase(config.dataDir);
  const store = new RunStore(db);
  const tags = new TagService(config);
  const scanner = new NavidromeScanner(config);
  const identity = new NavidromeIdentityVerifier(
    config.auth.allowedIdentityOrigins,
  );
  const services = new ServicePool(config.services);
  // Plugin changes the last run did not finish, before the folders load.
  await recoverPluginChanges(config);
  const providers = new ProviderRegistry(config, services, {
    busyWaitMs: options.busyWaitMs,
  });
  await providers.load();
  const items = new ItemStore(db);
  items.sweep();
  const artifacts = new ArtifactManager(config, store, tags, scanner);
  const runs = new RunManager(
    config,
    store,
    artifacts,
    providers,
    services,
    tags,
    items,
  );
  await runs.load();
  runs.recoverInterrupted();
  const library = new LibraryIndex(config, db);
  scanner.onScan = () => library.scanStarted();
  const holdings = new Holdings(config, store, providers, library, items);
  const sources = new SourceIndex(db, providers, library);
  const acquisitions = new AcquisitionManager(
    config,
    db,
    store,
    runs,
    artifacts,
    providers,
    scanner,
    library,
    items,
    holdings,
    sources,
    options.acquisitions,
  );
  const github = new GitHubClient(config.providers.githubToken, options.fetch);
  providers.downloadsFor = (id) => runs.usingProvider(id);
  const plugins = new PluginManager(config, providers, github, {
    onStep: options.pluginStep,
  });

  if (options.background !== false) {
    services.startEager();
    providers.refreshHealth();
    providers.startHealthLoop();
    providers.watch();
    plugins.startBackground();
    runs.startSweeper();
    runs.sweepExpired();
    library.start();
    sources.start();
    acquisitions
      .resume()
      .catch((error) =>
        log.warn(`could not resume additions: ${errorMessage(error)}`),
      );
    tags.available();
  }

  const dispose = () => {
    store.closeStreams();
    plugins.dispose();
    acquisitions.dispose();
    sources.dispose();
    library.dispose();
    runs.dispose();
    providers.dispose();
    services.dispose();
    scanner.dispose();
    db.close();
  };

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
    library,
    holdings,
    sources,
    items,
    acquisitions,
    plugins,
    reload: options.reload,
    dispose,
    shutdown: async (timeoutMs = 5000) => {
      plugins.dispose();
      // Before the runs stop, or their cancelling would look like a person's.
      acquisitions.dispose();
      // A plugin change in progress stops at its next step and undoes
      // itself; the next context must not find it half-way.
      await providers.settle(30_000);
      await runs.close(timeoutMs);
      dispose();
    },
  };
}

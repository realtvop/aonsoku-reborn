# Handoff: finish the Companion Server and its clients (production-ready)

This is for the Claude session that takes over this work. Read `AGENTS.md`
and `docs/architecture/companion-server.md` first. Then read the
`docs/architecture/*.md` file for each area you touch, as `AGENTS.md`
requires.

## The goal

The owner (realtvop) wants the Companion Server **production-ready, highly
complete and comfortable to use**, not just working. Concretely:

1. **Plugin system:** a new plugin can be plugged in right away. Plugins can
   be installed and updated from **GitHub repositories, with real version
   management** (install a chosen version, see and apply updates, roll
   back). A plugin can also simply be **dropped into the plugins folder by
   hand**.
2. **Web and Electron:** a polished app, in `src/` (shared by both).
3. **iOS, iPadOS and macOS:** the same features in the native app (`ios/`).
   The macOS target shares the iOS screens. The client logic lives in the
   **shared TypeScript core** (`packages/core`), which the web uses too
   (Workstream D).
4. **Do not touch Android** (`android/`, or hand-written code in
   `native/sdk-kotlin`). Android comes later. The one exception is the
   generated Kotlin bindings, which the codegen rewrites (Workstream D).

Work until every "Definition of done" item below is true. When a choice is
not settled here, choose what a careful product engineer would choose,
write the choice down in the architecture docs, and keep going. Ask the
owner only when you are blocked on something only they can decide.

## Rules

- **Co-author:** every commit ends with this trailer, after a blank line:

  ```
  Co-authored-by: realtvop <realtvop@realtvop.top>
  ```

- **Commit messages:** `<type>(<scope>): <subject>`, lowercase imperative,
  no trailing period. The types are feat, fix, refactor, test, chore, i18n
  and docs. Scopes: `companion`, `core`, `ios`, `docker`, `ci`.
- **Small commits:** commit each solved problem right away. Stage files by
  name; never `git add -A` or `git add .`.
- **Every commit builds on its own.**
- **Do not push**, and do not open PRs. The owner does that. PR text is in
  English.
- Branch `feat/companion-server`, in the main checkout (no worktrees). The
  owner commits on this branch too, so never reset, rebase or amend commits
  you did not make.
- **Never run `tsc -b`.** It writes about 160 `.js`/`.d.ts` files into
  `src/`. Type-check the web app with
  `pnpm exec tsc -p tsconfig.web.json --noEmit --composite false`. On this
  branch that already reports 79 errors in unrelated files, so filter the
  output with `grep -i companion`, and make sure the count does not grow.
- Run Biome only on the files you touch
  (`npx biome check --write <files>`). On whole folders it reformats
  unrelated files.
- **Tests never reach the internet.** Mock `fetch` for GitHub. The bundled
  yt-dlp plugin reads `YTDLP_BIN` from the config's environment, and the
  tests point it at a missing binary.
- **Test policy** (from `AGENTS.md`): test stable contracts and invariants
  only: the API contract, path and archive safety, credential secrecy,
  version selection, migrations, parsers. Do not add UI or store tests.
- The disk is nearly full. Run `df -h /` before builds and delete only build
  output you created.
- **Simulator audio** plays through the Mac's speakers, and the in-app volume
  cannot mute it. Do silent checks first. Before any playback test, ask the
  owner to silence the Mac.

## Where things stand

Everything below is committed on `feat/companion-server`; `git log` shows
it all.

**Server (`companion-server/`)**
- Discovery, workflows/runs and the library file manager.
- The admin API (`/v1/admin/*`) for server settings and plugins.
- Plugin install from `.tar.gz`, with settings, actions and env pass-through.
- yt-dlp as a bundled plugin.
- 55 passing tests.

**Web and Electron (`src/`)**
- Pages: Discovery, Runs, run detail, Files.
- The isolated preview player.
- Settings → Companion Server: connection, server settings and plugins.

**iOS and macOS:** nothing yet.

**Never checked:**
- the Docker build;
- `pnpm run build` and `pnpm run electron:build` after the admin work;
- any UI by hand.

### How the current plugin system works

**Layout**
- Bundled plugins live in `companion-server/plugins/<id>/`; installed and
  hand-placed plugins in `${DATA_DIR}/plugins/<dir>/`.
- An installed plugin with the same id as a bundled one replaces it
  (`overridesBundled`). Removing it brings the bundled one back.
- Data: `${DATA_DIR}/plugin-data/<id>/` (`AONSOKU_PLUGIN_DATA_DIR`).
- Settings: values in `${DATA_DIR}/plugin-settings/<id>.json` (0600);
  `file` settings in `${DATA_DIR}/plugin-settings/<id>/<key>`.
- Turned-off plugins: `${DATA_DIR}/plugin-state.json`.

**The manifest (`plugin.json`)**
- Fields: `id`, `name`, `version`, `description`, `homepage`, `command`,
  `capabilities`, `requiresServices`, `recommendedWorkflowId`,
  `callTimeoutMs`, `env`, `settings` (types `string`, `secret`, `text`,
  `boolean`, `number`, `select`, `file`) and `actions`.
- Parsers: `parseManifest` in `src/providers/plugin.ts`;
  `parseSettingSpecs` / `parseActionSpecs` in
  `src/providers/plugin-settings.ts`.

**The protocol**
- One JSON object per line over stdio. `initialize` carries `settings` and
  gets no reply.
- Methods: `health`, `search`, `preview`, `artwork`, `download`, `action`.
  `cancel` is a notification.
- During a call the plugin may send `log` and `progress`.
- Saving settings restarts the plugin.

**Fault isolation**
- Calls time out; a crash restarts the plugin on the next call.
- Three failures in a row open a circuit breaker for 60 s.
- Paths a plugin returns must stay inside its own folders.

**Install**
- `Bun.Archive` unpacks the upload; it does not extract links.
- Limits: 100 MB for the archive, 256 MB unpacked, 5000 files.
- `safeEntryName` rejects `..`, absolute paths, backslashes and NUL.
- The archive goes into a staging folder, then is renamed into place.
- `?replace=true` updates an installed plugin; without it the server
  answers 409.
- `ALLOW_PLUGIN_INSTALL` turns install off. The app can never change it.

**Security choices to keep**
- The app can change only the settings allowlisted in `SETTING_FIELDS`
  (`src/admin/settings.ts`).
- Tokens, shell steps, the plugin-install switch, CORS, identity origins,
  host and port stay in `config.toml` / the environment.
- Plugins never receive `COMPANION_TOKEN`, `NAVIDROME_*`,
  `ALLOWED_IDENTITY_ORIGINS`, `DATA_DIR` or `MUSIC_DIR`.
- yt-dlp's command and arguments come **only** from `YTDLP_BIN` /
  `YTDLP_ARGS`. yt-dlp's `--exec` runs commands, so never add a free-form
  arguments setting.
- Secrets and files are never sent back to clients.

**Server settings**
- `${DATA_DIR}/settings.json` overrides `config.toml`; the environment
  overrides both.
- `POST /v1/admin/reload` rebuilds the server in the same process. It
  refuses while runs are active, unless the body has `force: true`.

## Workstream A: plugin system and GitHub version management (server)

Design that fits what exists. Change details if you find a better fit, and
write the result in the docs.

### Sources

Every plugin has a `source`:
- `bundled` (ships with the server);
- `github` (installed from a GitHub repository);
- `upload` (installed from an archive);
- `manual` (a folder the operator placed by hand).

Keep the provenance in a server-owned file, `${DATA_DIR}/plugin-sources.json`,
not inside the plugin folder, which an update replaces. A folder in
`plugins/` with no entry there is `manual`.

### Hand-placed plugins

- **Rescan:** `POST /v1/admin/plugins/rescan`. Also watch `plugins/` with
  `fs.watch`, debounced (about 2 s), and ignore the `.install-*` / `.old-*`
  staging folders. A new folder then appears without a restart, and a
  changed manifest reloads.
- **Errors:** a broken manifest must show in the app with the folder name
  and a readable reason. This already exists as `pluginErrors`; keep it
  useful.

### Manifest additions

- `repository: "owner/name"`, so a manual or uploaded plugin can be linked
  to GitHub for updates.
- `engines: { "companion": ">=0.2.0" }` and `protocolVersion: 1`.
  - Refuse to install or load an incompatible plugin, with a clear message.
  - Use `Bun.semver.satisfies` / `Bun.semver.order`.
  - Make `SERVER_VERSION` come from `package.json` and bump it to `0.2.0`.
- `version` must be valid semver (`Bun.semver`) for `github` installs.
- Publish a **JSON Schema** for `plugin.json`
  (`companion-server/plugin.schema.json`), and reference it from the
  yt-dlp manifest with `$schema`.

### Installing from GitHub

`POST /v1/admin/plugins/github`, body
`{ repo: "owner/name" | URL, version?: "latest" | "<tag>", prerelease?: boolean }`.

**Finding the release**
- Use the GitHub REST API: `GET /repos/{owner}/{repo}/releases`, with
  pagination as needed.
- "latest" means the newest non-draft release, skipping prereleases unless
  `prerelease` is true.
- Accept `owner/name`, `https://github.com/owner/name`, and URLs with
  `/releases/tag/<tag>`.

**Choosing the archive**
- Prefer a release asset named `*.tar.gz` / `*.tgz`.
  - If there are several, prefer one whose name contains the plugin id or
    `plugin`.
  - Use the asset's `browser_download_url`, following redirects.
- Otherwise use the release's `tarball_url`, GitHub's source tarball, which
  has a single top-level folder. `pluginRoot` already handles that. Allow
  an optional `subdir` in the request for monorepos.

**Integrity**
- If the asset has a `digest` (`sha256:…`, which GitHub provides for
  release assets), verify it.
- Otherwise, if the release has a `SHA256SUMS` or `<asset>.sha256` asset,
  verify against that.
- Record the sha256 either way. On a mismatch, refuse the install.

**Checks**
- The manifest `id` must match the existing plugin when updating.
- `version` must equal the release tag, with or without a leading `v`.
  Warn rather than refuse if they differ.

**Authentication and limits**
- An optional `GITHUB_TOKEN` (env or `[providers.plugins] github_token` in
  `config.toml`; never settable from the app) raises rate limits and allows
  private repos.
- Send `User-Agent: aonsoku-companion/<version>`. Use `If-None-Match` ETags
  and cache release lists (about 1 h).
- Map GitHub errors to readable messages: 404 (repo or release not found)
  and 403 / 429 (rate limited, with when it resets).

**Download safety**
- Only `https:` to github.com, api.github.com, codeload.github.com and
  objects.githubusercontent.com (the release asset CDN).
- Keep the 100 MB limit. Stream to a temporary file, not into memory.

### Versions and updates

- `GET /v1/admin/plugins/:id/versions`: the releases for a GitHub-linked
  plugin (tag, name, published date, prerelease, notes in markdown,
  whether it is installed).
- `GET /v1/admin/plugins/updates?refresh=true`: checks every GitHub-linked
  plugin.
  - Also run a background check every 6 h.
  - Expose `update: { latest, publishedAt, notes }` in each plugin's view,
    and a count in `/v1/capabilities` (e.g. `admin.pluginUpdates`), so
    clients can show a badge.
- `POST /v1/admin/plugins/:id/update`, body `{ version? }`: installs that
  release, or the latest one.
- **Keep the previous version** for rollback:
  - Move the replaced folder to `${DATA_DIR}/plugin-versions/<id>/<version>/`
    and keep the last 2.
  - `POST /v1/admin/plugins/:id/rollback`, body `{ version }`, swaps it back.
  - Settings and data are kept across update and rollback. A setting that
    disappears from the new manifest is ignored, not deleted.
- **Pinning:** `PATCH /v1/admin/plugins/:id`, body `{ pinned: true }`. A
  pinned plugin is never auto-updated and is skipped by "update all".
- **Auto-update:** an optional server setting,
  `providers.plugins.auto_update`: off / patch / minor. The default is
  **off**. Add it to `SETTING_FIELDS`; it is safe to change from the app.
- An update that fails (download, checks, compatibility) leaves the old
  version running and untouched.
- Downloads of running runs use the plugin process. An update or restart
  restarts the plugin, which kills those calls. So by default:
  - an update waits until the plugin has no calls in flight, up to a
    timeout;
  - an update with `force` restarts the plugin right away;
  - the app says which runs would be affected.

### Developer experience ("plug in a new plugin right away")

- **A template:** `companion-server/plugins/_template/`, or a
  `bun run plugin:new <id>` script in `companion-server/package.json`. It
  contains:
  - `plugin.json` (with `$schema`);
  - a copied `src/protocol.ts`;
  - a minimal `src/main.ts`;
  - a `README.md`;
  - a GitHub Actions workflow that, on a tag, packs `<id>-<version>.tar.gz`
    with `SHA256SUMS` and creates a release.
  - The scanner must skip folders starting with `_`, which it does not do
    yet.
- **Packing:** `bun run plugin:pack <dir>` makes the `.tar.gz` and its
  sha256.
- **Running a plugin by hand:** `bun run plugin:run <dir> <method> [json]`
  starts a plugin, sends `initialize`, then one call, and prints the
  replies.
- **`companion-server/plugins/yt-dlp/README.md`:** the guide for plugin
  authors, using yt-dlp as the example. Cover:
  - the layout and the manifest reference (point to the schema);
  - the protocol: every method, the notifications, error replies, and that
    stdout is for protocol messages only;
  - how settings arrive (a `file` setting arrives as a path; saving
    restarts the plugin) and how actions work;
  - packaging and publishing on GitHub releases, and how versions are
    matched;
  - how to try a plugin by hand;
  - the security model.
  - Also link it from `docs/architecture/companion-server.md`.

### Tests (no network)

- GitHub repo and URL parsing.
- Release and asset selection, including prerelease, `subdir` and
  `tarball_url`.
- Digest and SHA256SUMS verification, including a mismatch.
- Compatibility (`engines`).
- Update and rollback keeping settings.
- Rescan of a hand-placed folder.
- The `_template` folder is skipped.

Use a fake `fetch` that serves fixture JSON and archives.

## Workstream B: production hardening (server)

- **Versioning:** `SERVER_VERSION` from `package.json`; `/health` returns it.
- **Shutdown:** on SIGTERM, stop accepting runs, cancel running runs
  cleanly (they become `cancelled`/interrupted, as today), stop plugins and
  services, then exit within about 10 s.
- **Auth:** throttle repeated failed tokens per IP (e.g. exponential delay
  after 10 failures a minute). Never log tokens; logs already redact
  `?token=`, so keep it that way for the new routes.
- **Database:** confirm migrations are idempotent and versioned
  (`PRAGMA user_version` in `src/db.ts`). Add the new provenance data as a
  file or a migration, not ad hoc.
- **Docker:**
  - Add a `HEALTHCHECK` using `/health`.
  - Check that `/data` permissions work with PUID/PGID for the new folders
    (`plugin-data`, `plugin-settings`, `plugin-versions`).
  - Document a restart policy (`unless-stopped`) in the compose file, since
    a failed reload exits on purpose.
  - Update the comment that still mentions `cookies/`.
- **CI:** add `.github/workflows/companion-server.yml`. On changes under
  `companion-server/`:
  - `bun install --frozen-lockfile`, `bun test`, `bunx tsc --noEmit`;
  - Biome on that folder;
  - `docker build` of both targets, without pushing.
  - `publish-docker.yml` builds only the main app. Propose, but do not
    enable without the owner, a job that publishes the Companion image.
- **Limits and timeouts:** check every route that reads a body for a size
  limit, and every outbound call for a timeout.
- **Errors:** every error response has `{ error: { code, message, details } }`
  and a readable `message`. Error codes the clients act on are documented.

## Workstream C: Web and Electron polish (`src/`)

**Plugins UI** in Settings → Companion Server:
- An "Add plugin" menu with three entries:
  - **From GitHub:** a dialog with a repo field, a release list with notes
    (rendered markdown, which the app already has a renderer for, or plain
    text), a prerelease toggle and Install.
  - **Upload archive.**
  - **Rescan folder.**
- Per plugin:
  - source badge (Bundled / GitHub `owner/name` / Uploaded / Folder);
  - installed version;
  - an "Update to x.y.z" button with the release notes;
  - a version menu (install a chosen version, roll back);
  - pin and unpin.
- "Check for updates" and "Update all". An update badge on the Companion
  settings entry when updates exist.

**Make the whole Companion flow smooth.** Go through it as a user:
connect → search → preview → download → review → import → find it in
Navidrome. Fix every rough edge:
- loading skeletons rather than spinners where lists load;
- empty states that say what to do next;
- error messages a person can act on (map server error codes);
- no layout jumps;
- keyboard (Enter submits, Esc closes);
- focus management in dialogs;
- phone layouts (`/mobile/settings?page=companion` and the Companion pages);
- long names and paths truncate with tooltips;
- every string translated in `en.json` and `zh-Hans.json`.
- The run page should notify (toast) when a run you started finishes or
  needs review, even if you navigated away. Consider a small Companion
  observer in `src/app/observers/`.

**Rules from `docs/architecture/web-electron.md`:**
- `ROUTES` constants only.
- No live-location reads inside `KeepAliveOutlet` pages.
- Electron persistence through `src/store/native-storage.ts`.
- The preview player stays isolated from main playback: no queue,
  scrobbling, media session or coordination.

## Workstream D: a Companion domain in the shared core (`packages/core`)

**Decision (made by the owner):** the Companion client logic lives in the
shared TypeScript core, like Subsonic and Coordination. It does not live in
Swift or in the web app alone.

There is **one** implementation of:
- the API types (decoded with Effect `Schema`, so a bad response is a typed
  error, not a crash);
- requests;
- error mapping;
- version and update display logic.

Who uses it:
- The **web and Electron** app imports a browser-safe entry directly, as it
  already does with `@aonsoku/core/subsonic-shared` and
  `@aonsoku/core/coordination-shared`.
- **iOS and macOS** use it through the QuickJS runtime and the generated
  Swift bindings.
- **Android** will later only need its UI and host adapters.

Read `docs/architecture/unified-core.md` in full before starting.

### Layout

- `packages/core/src/companion/`, with these exports in
  `packages/core/package.json`:
  - `./companion-shared` (browser-safe, pure);
  - `./companion` (the domain service and RPCs for native).
- `companion-shared` holds:
  - the schemas mirroring the server responses (capabilities, discovery,
    workflows, runs, artifacts, library, admin settings, plugins, versions
    and updates);
  - URL and request builders that take an injected `fetch` or request
    function;
  - error mapping from `{ error: { code, message, details } }`;
  - pure helpers: run progress, active statuses, sorting plugin versions,
    "update available" and similar.
- **Migrate the web app onto it.** `src/companion/types.ts` and the request
  code in `src/companion/client.ts` become thin wrappers over
  `companion-shared`. Keep the web's TanStack Query hooks, the Zustand
  store and the native-storage persistence.

### The native domain (for Apple now, Android later)

- **RPCs:** add `Companion.*` RPCs to `packages/core/src/contract.ts`, in the
  style of the existing domains. Every server call the iOS screens need,
  plus a connection API:
  - `Companion.setConnection`, `Companion.clearConnection`,
    `Companion.connection`, which returns the URL and whether a token is
    stored, never the token.
  - The **token is stored through `HostSecureStorage`** (the Keychain on
    Apple), scoped like other credentials. It never crosses back to the UI.
- **Requests:** server calls go through `HostHttp` (`Host.httpRequest`).
  Cap response sizes as the other domains do.
- **Run events:** a streaming RPC (`stream: true`, like
  `Playback.watchState`), `Companion.watchRun`. It needs a server change:
  - The core's HTTP port cannot stream, so it cannot read SSE. Add a
    **WebSocket** version of the run events to the server,
    `GET /v1/runs/:id/events/ws` with `?token=`, sending the same events and
    snapshot as the SSE route. Hono on Bun supports `upgradeWebSocket`.
  - The core connects to it through the existing `HostWebSocket` port, which
    Coordination already uses on Apple and Android. Add server tests for
    the WebSocket route.
  - The web keeps SSE, or switches to the WebSocket route if that turns out
    simpler.
- **Media URLs** (preview stream, artwork, library file stream) need
  `?token=`. Follow the repo rule "signed media URLs are built host-side":
  - The core exposes the path.
  - The Apple host builds the final URL with the token from the Keychain,
    in AonsokuKit.
  - Such URLs are never logged, persisted, or passed to coordination or
    system media.
- **Plugin archive upload:** the HTTP port carries string bodies only, and
  the file-system port cannot read file contents. Add an **opt-in host
  port** for a multipart upload from a local file
  (`Host.uploadFile`: URL, headers, field name, file path → status and
  body), in the style of the other opt-in bridges in `unified-core.md`.
  - Implement it on Apple (URLSession upload task).
  - When the port is not mounted (Android for now), `Companion.installPluginArchive`
    fails with a clear "not supported on this device" error. Installing from
    GitHub needs no upload, because the server downloads the release.
- **Codegen:** after editing `contract.ts`, regenerate the bindings with the
  command in `AGENTS.md` (Swift `AonsokuCoreGenerated`, Kotlin generated SDK,
  contract vectors). Never hand-edit generated files.
  - The Kotlin output under `native/sdk-kotlin/.../generated` changes too.
    That is generated code, and it is allowed.
  - **Do not change anything in `android/`** and do not write Android host
    adapters. If JDK 21 is available, run
    `./gradlew :sdk-kotlin:testDebugUnitTest` (from `android/`) to prove the
    generated Kotlin still compiles and the vectors pass. If it is not,
    say so.
- **Tests (core):** the contract vectors (codegen does this), schema decoding
  of fixture responses, error mapping, and the pure helpers.
  - Take the fixtures from real server responses, and keep them where
    `companion-server` tests can check that they still match. That way, a
    server change that breaks the contract fails a test.
  - Commands:
    - `pnpm exec vitest run packages/core/src packages/rpc-codegen/src/codegen.test.ts`
    - `pnpm --filter @aonsoku/core exec tsc --noEmit`

## Workstream E: iOS, iPadOS and macOS (`ios/`)

Read `docs/architecture/apple-ui.md`, `apple-services.md` and
`apple-mac.md` first.

### AonsokuKit

- A `CompanionStore` (`@Perceptible`), created by `AppModel`, over the
  generated `Companion.*` bindings. It holds the connection, capabilities,
  discovery, runs (with `watchRun`), files and admin state.
- No native HTTP client for the Companion API: the core owns requests. The
  only Swift networking is:
  - the `Host.uploadFile` adapter;
  - the host-side media URL builder (token from the Keychain).
- On macOS, follow `StorageLayout`; never write the Electron app's data
  folder.

Respect `PlatformBoundaryTests`: no UIKit, AppKit or MediaPlayer outside
`Platform/`. Views never construct services; they read stores through
`WithPerceptionTracking`.

### Preview player

- Its own `AVPlayer` in AonsokuKit. Like radio, this stays native.
- Starting a preview pauses main playback through `PlayerStore` /
  `AudioService`.
- Never touch `MPNowPlayingInfoCenter`, the remote command center,
  scrobbling, history or coordination.
- Stops on error, on end, and when leaving the screen.

### Screens (`ios/Aonsoku/Features/Companion/`)

The same set as the web:
- **Discovery:** search, type/provider chips, preview, download with the
  workflow form.
- **Runs** and **run detail:**
  - live steps and logs;
  - review staged tracks (select, edit tags, duplicate policy, import).
- **Files:** browse, filter, preview, edit tags and `.lrc`, move/rename,
  move to trash, scan Navidrome.
- **Settings → Companion Server:**
  - connection and status;
  - server settings with locks;
  - save, then apply, with the runs-in-progress confirmation;
  - plugins: list, on/off, settings form for every setting type (`file`
    uses `fileImporter` and sends the text content, e.g. cookies.txt),
    actions, restart, remove;
  - install from GitHub with versions and release notes;
  - updates, rollback, pin;
  - archive upload through `fileImporter` and `Host.uploadFile`.

### Navigation

- iPad and Mac sidebar: a "Discovery" item after Home, shown only when a
  Companion Server is configured.
- iPhone: a row on the Library page, as on the web's phone layout.
- Keep the iPad/Mac sidebar order rules in `apple-ui.md`.

### Apple rules (from `AGENTS.md`)

- Screens never branch on platform; close API gaps with the `app`-prefixed
  modifiers in `Compatibility/`.
- Use `ThemeColor`, `displayFont` and `ThemedForm` tokens.
- iOS-only files in shared folders need a Mac `membershipExceptions` entry
  in `project.pbxproj`.
- Write `#available(iOS 26, macOS 26, *)` for iOS 26 APIs.

### Strings

Native Apple strings are in `ios/native-locales/*.json`. Add at least `en`
and the Chinese locale the app uses. `node scripts/check-ios-strings.mjs`
must pass.

### Verify

```bash
pnpm --filter @aonsoku/core run build:core
cd ios/AonsokuKit && swift test
xcodebuild -project ios/Aonsoku.xcodeproj -scheme Aonsoku \
  -destination 'generic/platform=iOS Simulator' build
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO build
node scripts/check-ios-strings.mjs
```

Run `build:core` before any SwiftPM or Xcode build; run
`bash scripts/build-ios-tailscale.sh` once if SPM resolution needs it. Check
the screens in the simulator against a locally running Companion Server
(`bun src/index.ts` in `companion-server/`; the simulator reaches it at
`localhost`). Do silent checks only, unless the owner has silenced the Mac.

## Workstream F: documentation

Keep the docs current in the same commits as the changes, or right after:
- `docs/architecture/companion-server.md`:
  - decision 4: no built-in provider; yt-dlp is a bundled plugin and the
    reference example;
  - the admin API, every route with request and response shapes;
  - configuration (`settings.json` overlay and precedence,
    `ALLOW_PLUGIN_INSTALL`, `GITHUB_TOKEN`, auto-update; `[providers.yt-dlp]`
    and `cookies/` are gone);
  - providers and plugins (sources, manifest with schema, GitHub versions,
    rollback, pinning, rescan and watch, the template and scripts);
  - Docker (`COPY plugins`, the `/data` layout, the health check, the
    restart policy);
  - Web & Electron client;
  - a new **iOS & macOS client** section.
- `docs/architecture/unified-core.md`: the Companion domain, its RPCs, the
  `companion-shared` entry, the `Host.uploadFile` opt-in port, and the
  host-side media URLs.
- `docs/architecture/web-electron.md`: the web client is now a wrapper over
  `companion-shared`.
- `docs/architecture/apple-services.md` and `apple-ui.md`: the Companion
  store, the upload adapter, the media URL builder, the preview player and
  the screens.
- `docs/architecture/commands.md`: the new `plugin:*` scripts and the
  Companion CI workflow.
- `AGENTS.md`: only the map lines (`companion-server/plugins/`, the iOS
  Companion feature) and the routing table if needed. Keep it short.
- Delete this handoff file in the last commit, once everything in it is done
  or recorded in the architecture docs.

## Definition of done

**Server**
- `bun test` passes and covers the new invariants; `bunx tsc --noEmit` and
  Biome are clean.
- A plugin can be:
  - installed from a public GitHub repo (latest and a chosen version);
  - updated, rolled back and pinned;
  - installed by upload;
  - dropped into `plugins/`, where it appears within seconds.
  - A broken plugin shows a clear error and never affects others.
- Every update leaves the old version running when anything fails.
- The Docker image (both targets) builds, passes its health check, and runs
  the bundled yt-dlp plugin with `YTDLP_ARGS` from the image.
- A real yt-dlp search, preview and download works through the server. Run
  it once by hand; it reaches the network.

**Web and Electron**
- `pnpm run lint`, `pnpm run build` and `pnpm run electron:build` pass.
- The flow from connecting to importing a track is smooth on desktop and
  phone widths.
- The plugin UI covers every server feature above.

**Shared core**
- The Companion domain and `companion-shared` exist, and the web runs on
  them.
- Core vitest, the core type check and the codegen vector tests pass. The
  generated Swift and Kotlin are current; the Kotlin vector tests were run,
  or the report says why not.
- The server's WebSocket run-events route has tests.

**iOS and macOS**
- Both schemes build; `swift test` passes; the strings check passes.
- Every Companion screen works in the simulator against a local server.
- The preview player is isolated.

**Docs**
- Current; this handoff file is removed.

**Your final report** must list:
- what was verified, with the commands;
- what was not, and why;
- what the owner should check by hand: real devices, the Mac app with an
  Electron install, a real GitHub plugin repo, and Docker on their server.

## Useful facts

**Server**
- Entry: `companion-server/src/index.ts`. The context is built in
  `src/bootstrap.ts`; routes are mounted in `src/app.ts`.
- `ProviderRegistry` (`src/providers/registry.ts`): `plugins()`,
  `plugin(id)`, `setEnabled`, `restart`, `reloadPlugins`, and `settings`
  (the settings store). `register()` adds code providers, for tests only.
- Install and remove: `src/admin/plugins.ts`. They run one at a time
  through `exclusive()`.
- Settings allowlist: `src/admin/settings.ts`.

**Web**
- Client: `src/companion/client.ts`. It sends the bearer token, and a
  `FormData` body is passed through without a JSON content type.
- Queries: `src/queries/companion.ts`. Types: `src/companion/types.ts`.
- The settings UI is in `src/app/components/settings/pages/companion/`;
  `companionErrorMessage` is exported from its `index.tsx`.
- Pages are in `src/app/pages/companion/`.

**yt-dlp plugin** (`companion-server/plugins/yt-dlp/`)
- `src/protocol.ts` is a dependency-free runtime that authors can copy.
- Settings: `cookies` (file, YouTube sign-in; YouTube OAuth no longer
  works), `proxy` (secret), `sponsorblock` (boolean).
- Action: `check_sign_in`.
- To try it by hand, with no network:

  ```
  printf '%s\n' \
    '{"id":0,"method":"initialize","params":{"protocolVersion":1,"dataDir":"/tmp","settings":{}}}' \
    '{"id":1,"method":"health","params":{}}' | bun src/main.ts
  ```

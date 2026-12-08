# Handoff: Companion Server admin, plugins and the yt-dlp example plugin

For the Claude session that finishes this work. Read `AGENTS.md` and
`docs/architecture/companion-server.md` first; this file says what is done,
what is left, and the rules for finishing it.

## Rules for this handoff

- **Co-author:** every commit you make ends with this trailer, on its own
  line after a blank line:

  ```
  Co-authored-by: realtvop <realtvop@realtvop.top>
  ```

- **Commit messages:** `<type>(<scope>): <subject>`, lowercase imperative, no
  trailing period. The types are feat, fix, refactor, test, chore, i18n and
  docs (docs is used in this repo's history). Use the scope `companion`.
- **Small commits:** commit each solved problem right away. Stage files by
  name; never `git add -A` or `git add .`.
- **Every commit builds on its own.** Run `bunx tsc --noEmit` in
  `companion-server/`, and check the web app with the command below.
- **Do not push.** The owner (realtvop) pushes and opens the PR. PR titles
  and descriptions are in English.
- Work on the branch `feat/companion-server` in the main checkout, not in a
  worktree. The owner also commits on this branch: never rewrite or reset
  commits you did not make.
- **Never run `tsc -b`.** It writes about 160 `.js`/`.d.ts` files into `src/`.
  Type-check the web app with:
  `pnpm exec tsc -p tsconfig.web.json --noEmit --composite false`.
  On this branch that already reports 79 errors in unrelated files, so
  filter the output with `grep -i companion`.
- Run Biome only on the files you touch
  (`npx biome check --write <files>`). On whole folders it reformats
  unrelated files.
- Tests never reach the internet. The bundled yt-dlp plugin reads
  `YTDLP_BIN` from the config's environment, and the tests point it at a
  missing binary.
- The disk is nearly full. Run `df -h /` before builds and delete only
  build output you created. `dist/` and `out/` are gitignored.

## What this work is

The owner asked for three things:

- A Companion Server settings page in the app: change server settings,
  manage plugins, and install plugins from the app.
- yt-dlp as an **example project** for plugins.
- A settings menu for yt-dlp, for example signing in to YouTube.

## Done (commits on `feat/companion-server`)

| Commit | What |
|---|---|
| `ed23f8d3` | Plugin manifests gain `version`, `description`, `homepage`, `settings`, `actions` and `env`. `PluginSettingsStore` (`src/providers/plugin-settings.ts`) keeps the values. |
| `2b3cf3c0` | yt-dlp is no longer built in. It is a bundled plugin, `companion-server/plugins/yt-dlp/`. The registry loads both bundled and installed plugins. |
| `fcada4b9` | `/v1/admin/*` API (`src/routes/admin.ts`, `src/admin/settings.ts`, `src/admin/plugins.ts`), plus the in-process reload in `src/index.ts`. |
| `1b5d84f9` | `test/admin.test.ts`: archive path safety, install/replace/remove, secrets never returned, env locks. |
| `496f9c1c` | English and Chinese strings (`companion.admin.*`, `companion.plugins.*`). |
| `b7f8a42f` | App types and queries (`useCompanionAdminSettings`, `useCompanionPlugins`, `useCompanionAdminMutations`). |
| `52c3435c` | Settings → Companion Server now has two new sections, "Server settings" and "Plugins" (`server-settings.tsx`, `plugins.tsx`, `plugin-settings-form.tsx`). |

Results at `52c3435c`:

- Server (`companion-server/`): `bun test` passes 55 of 55; `bunx tsc --noEmit` is clean; Biome is clean.
- Web app: the type check reports no Companion errors.
- yt-dlp plugin: answered `initialize`, `health` and `action` correctly over stdio.

Not run yet: `pnpm run build`, `pnpm run electron:build`, the Docker build, and any check of the UI by hand.

### How it works

**Plugin layout**

- Bundled plugins live in `companion-server/plugins/<id>/`. Installed plugins live in `${DATA_DIR}/plugins/<id>/`.
- An installed plugin with the same id as a bundled one replaces it (`overridesBundled`). Removing it brings the bundled one back, with the same settings.
- Plugin data moved to `${DATA_DIR}/plugin-data/<id>/` (`AONSOKU_PLUGIN_DATA_DIR`). Bundled code may be read-only in Docker.
- Settings are owned by the server:
  - values in `${DATA_DIR}/plugin-settings/<id>.json` (mode 0600);
  - `file` settings in `${DATA_DIR}/plugin-settings/<id>/<key>`.
- Turned-off plugins are listed in `${DATA_DIR}/plugin-state.json`.

**Plugin settings and actions**

- Settings reach the plugin in the `initialize` params (`settings`). A `file` setting arrives as an absolute path.
- Saving settings restarts that plugin, which rejects its calls in flight.
- Actions are buttons in the app. Each one calls the plugin's `action` method with `{ action }`, and the plugin answers `{ ok, message }`.
- Manifest `env` lists host environment variables the plugin may receive. `COMPANION_TOKEN`, `NAVIDROME_*`, `ALLOWED_IDENTITY_ORIGINS`, `DATA_DIR` and `MUSIC_DIR` are never passed.

**Installing a plugin**

- The upload is a `.tar.gz` or `.tar` (no zip). It is read with `Bun.Archive`, which does not extract links.
- Size limits: 100 MB for the archive, 256 MB unpacked, 5000 files.
- Entry names are checked by `safeEntryName`: no `..`, no absolute paths, no backslashes or NUL.
- `plugin.json` must be at the archive root or inside its single top-level folder.
- The archive is unpacked into `plugins/.install-*`, then renamed into place.
- `?replace=true` updates an installed plugin. Without it, a second install answers 409 with `details.id`.
- `ALLOW_PLUGIN_INSTALL` / `[providers.plugins] allow_install` turns install off (default on). The app can never change this switch.

**Server settings**

- `${DATA_DIR}/settings.json` (mode 0600) sits between `config.toml` and the environment. Order of precedence: env > settings.json > config.toml > default.
- Only the allowlist in `SETTING_FIELDS` can be changed:
  - modules;
  - music folder, read-only, naming template;
  - parallel runs and retention;
  - Navidrome address, user, password and scan delay;
  - search timeout and preview cache;
  - plugin timeouts.
- These stay in `config.toml` / env, because changing them could widen someone's access: tokens, shell steps, plugin install, CORS, identity origins, host and port.
- A field set by an environment variable shows as locked.
- Saving does not apply the change. `POST /v1/admin/reload` rebuilds the server context in the same process:
  - It answers 409 `RUNS_ACTIVE` while runs are in progress, unless the body has `force: true`.
  - If the rebuild fails, the process exits so Docker's restart policy restarts it.

**The yt-dlp plugin** (`plugins/yt-dlp/`)

- `src/protocol.ts` is a dependency-free runtime that plugin authors can copy. `src/main.ts` holds the handlers.
- Settings:
  - `cookies` (file): YouTube sign-in through an exported cookies.txt. yt-dlp's YouTube OAuth login no longer works.
  - `proxy` (secret, validated as a proxy URL).
  - `sponsorblock` (boolean): cuts non-music sections.
- Action `check_sign_in`: fetches one entry of the YouTube watch history.
- `YTDLP_BIN` and `YTDLP_ARGS` come **only from the environment**. yt-dlp's `--exec` and similar options run commands, so a free-form arguments or command setting would let the app run commands on the server. Do not add one.

## Left to do, in order

### 1. The example plugin's README

Write `companion-server/plugins/yt-dlp/README.md`, a guide for plugin authors that uses yt-dlp as the example. Cover:

- **Folder layout** and the manifest fields:
  - `id`, `name`, `version`, `description`, `homepage`, `command`, `capabilities`, `requiresServices`, `recommendedWorkflowId`, `callTimeoutMs`, `env`;
  - `settings` with every field type: `string`, `secret`, `text`, `boolean`, `number`, `select` (needs `options`), `file` (with `maxBytes`, default 1 MiB, at most 8 MiB);
  - `actions`.
  - The parser is `parseManifest` in `src/providers/plugin.ts` and `parseSettingSpecs` in `src/providers/plugin-settings.ts`. Describe what they accept, not more.
- **The protocol:**
  - one JSON object per line on stdin and stdout;
  - `initialize`, which gets no reply and carries `settings`;
  - `health`, `search`, `preview`, `artwork`, `download`, `action`;
  - the `cancel` notification;
  - `log` and `progress` notifications during a call;
  - error replies `{ id, error: { code, message } }`;
  - stdout is for protocol messages only; log to stderr.
  - The section "Providers & Plugins" in `companion-server.md` has the method shapes.
- **How settings arrive:** a `file` setting arrives as a path. Saving settings restarts the plugin.
- **Packaging:** `tar -czf my-plugin.tar.gz my-plugin`, then upload in the app. A relative `./run`-style `command[0]` is made executable on install.
- **Trying a plugin by hand:** pipe requests into the process, as in this example (it needs no network):

  ```
  printf '%s\n' \
    '{"id":0,"method":"initialize","params":{"protocolVersion":1,"dataDir":"/tmp","settings":{}}}' \
    '{"id":1,"method":"health","params":{}}' | bun src/main.ts
  ```

- **Security:** a plugin runs code as the server user. Explain why yt-dlp keeps its command and arguments in the environment.

Commit it as `docs(companion): ...`.

### 2. Architecture docs

Update `docs/architecture/companion-server.md` (also read the "Keeping documentation current" section of `AGENTS.md`):

- **Decision 4 and the overview:** there is no built-in provider any more. yt-dlp is a bundled plugin and the reference example.
- **New "Admin API" subsection** under the REST contract, for every `/v1/admin/*` route:
  - `GET` and `PATCH /settings`, `POST /reload`;
  - `GET` and `POST /plugins`;
  - `PATCH /plugins/:id`, `PUT /plugins/:id/settings`;
  - `POST /plugins/:id/restart`, `POST /plugins/:id/actions/:actionId`;
  - `DELETE /plugins/:id`.
  - Give the request and response shapes from `src/routes/admin.ts`, and list what the app can never change.
- **Configuration:**
  - the `settings.json` overlay and its order of precedence;
  - `ALLOW_PLUGIN_INSTALL`;
  - `[providers.yt-dlp]` and the `cookies/` folder are gone;
  - `YTDLP_BIN` / `YTDLP_ARGS` now go to the plugin through its manifest `env`.
- **Providers & Plugins:**
  - bundled vs installed plugins and overrides;
  - the new manifest fields;
  - where data and settings live;
  - the install rules;
  - restart on settings change;
  - the `action` method.
- **Docker:**
  - The image now has `COPY plugins ./plugins`.
  - The `/data` layout gains `settings.json`, `plugin-data/`, `plugin-settings/` and `plugin-state.json`, and loses `cookies/`.
- **Web & Electron Client:** Settings → Companion Server now has two more sections, "Server settings" (save, then "Apply now", with a confirmation when runs are in progress) and "Plugins".
- Update `docs/architecture/commands.md` if a Companion command changed. It shouldn't have.
- Update `AGENTS.md` only if its map changes. `companion-server/plugins/` is new, so add half a line to the repo map entry.

### 3. Small leftovers

- `docker-compose.companion.yml` still mentions `cookies/` in a comment (around line 20). Replace it, and show an `ALLOW_PLUGIN_INSTALL` example in the same comment block.
- These strings are no longer used; remove them from `en.json` and `zh-Hans.json`:
  - `companion.settings.modules` and `companion.settings.providers`;
  - `companion.module.*` and `companion.status.enabled` / `disabled`, unless a search shows they are still used.
  - `server-settings.tsx` uses `companion.status.enabled` / `disabled`, so check with `grep -rn` before removing anything.
- In the plugin settings form, saving restarts the plugin, which fails its calls in flight, including downloads of running runs. Add a short note under the Save button, or a confirmation when runs are active. Optional.

### 4. Verification

Run these, and report any failure with its output:

```bash
(cd companion-server && bun test && bunx tsc --noEmit)
pnpm run lint
pnpm run build
pnpm run electron:build
```

If the Docker daemon is running:

```bash
docker build --target full -t aonsoku-companion companion-server
```

Then start the image with a data folder and check:

- `GET /v1/admin/plugins` lists yt-dlp as `bundled` and `healthy`.
- The plugin received `YTDLP_ARGS` (its health message shows the version).

If Docker is not running, say so. Do not report the image as checked.

Then try one real yt-dlp search and preview through the server. This is not a test; it reaches the network:

1. Start the server with `bun src/index.ts`. Run it in the background and stop it afterwards.
2. Read the token from `~/.aonsoku-companion/token`.
3. Call `GET /v1/discovery/search?q=...`.

### 5. What the owner checks by hand

List these in your final message as unchecked:

- **Settings → Companion Server, Server settings:**
  - edit and save a value, then "Apply now";
  - the confirmation when a run is in progress;
  - a value set by an environment variable shows locked.
- **Plugins:**
  - install a `.tar.gz` and replace it (the 409 confirmation);
  - turn a plugin off and on, restart it, remove it.
- **yt-dlp settings:**
  - upload a cookies.txt, then "Check YouTube sign-in";
  - the proxy as a secret (shows "Saved");
  - SponsorBlock on for a download.
- The phone settings page (`/mobile/settings?page=companion`) shows the same sections.

## Useful facts

- Server entry: `companion-server/src/index.ts`. The context is built in `src/bootstrap.ts`, and the routes are mounted in `src/app.ts`.
- `ProviderRegistry` (`src/providers/registry.ts`): `plugins()`, `plugin(id)`, `setEnabled`, `restart`, `reloadPlugins`, and `settings` (the settings store). `register()` adds code providers, for tests only.
- The app client in `src/companion/client.ts` sends the bearer token. A `FormData` body is passed through without a JSON content type.
- The settings UI is in `src/app/components/settings/pages/companion/`. `companionErrorMessage` is exported from its `index.tsx`.

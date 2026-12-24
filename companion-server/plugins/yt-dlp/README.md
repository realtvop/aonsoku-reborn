# Writing a Companion plugin (with yt-dlp as the example)

Every search, preview and download source of the Aonsoku Companion Server
is a **plugin**: a program in its own folder that the server starts and
talks to over stdin and stdout. This folder, the bundled yt-dlp plugin, is
the reference. To start a new plugin:

```bash
cd companion-server
bun run plugin:new my-source            # into ${DATA_DIR}/plugins/my-source
bun run plugin:new my-source --dir ../aonsoku-plugin-my-source
```

The first form puts the copy of `plugins/_template` straight into the
plugins folder of a server running on this machine, which loads it within a
few seconds. The second creates a folder for its own Git repository.

## Layout

```
my-source/
  plugin.json          the manifest
  src/main.ts          your handlers
  src/protocol.ts      the protocol runtime, copied unchanged
  README.md
  .github/workflows/release.yml   (from the template) publishes releases
```

Any language works: `command` in the manifest is an argument array the
server runs with the plugin folder as its working directory. The template
uses Bun, which the server image already has.

The server keeps three folders per plugin outside the plugin itself, so an
update never touches them:

| Folder | What |
|---|---|
| `${DATA_DIR}/plugin-data/<id>/` | the plugin's own data (`AONSOKU_PLUGIN_DATA_DIR`) |
| `${DATA_DIR}/plugin-settings/<id>.json`, `<id>/<key>` | setting values and uploaded setting files (mode 0600) |
| `${DATA_DIR}/plugin-versions/<id>/` | the last two replaced versions, for rollback |

## The manifest

`plugin.json` is described by [`plugin.schema.json`](../../plugin.schema.json);
point `$schema` at it and editors complete and check the fields:

```json
{
  "$schema": "https://raw.githubusercontent.com/realtvop/aonsoku-reborn/main/companion-server/plugin.schema.json",
  "id": "my-source",
  "name": "My Source",
  "version": "0.1.0",
  "repository": "your-name/aonsoku-plugin-my-source",
  "engines": { "companion": ">=0.2.0" },
  "protocolVersion": 1,
  "command": ["bun", "src/main.ts"],
  "capabilities": { "search": true, "instantPreview": true, "download": true }
}
```

- `id` is stable: settings, data and updates follow it.
- `version` must be a semantic version to install from GitHub.
- `repository` links any copy (uploaded, or placed by hand) to its GitHub
  releases, so the app can offer updates.
- `engines.companion` and `protocolVersion`: a plugin that needs another
  server version or protocol is refused at install and listed as an error
  at load, with the reason.
- `env` lists host environment variables the plugin may read. yt-dlp asks
  for `YTDLP_BIN` (a yt-dlp to run instead of the one it downloads and
  updates itself) and `YTDLP_ARGS`. `COMPANION_TOKEN`, `NAVIDROME_*`,
  `ALLOWED_IDENTITY_ORIGINS`, `DATA_DIR` and `MUSIC_DIR` are never passed.
- `settings` and `actions` are described below; `requiresServices`,
  `recommendedWorkflowId` and `callTimeoutMs` in the schema.
- `icon` names a square PNG in the folder (128 to 512 px, at most 256 KiB).
  The apps show it on the covers of the plugin's songs.
- A setting's `sharedWith` lists plugins that get its value while their own
  setting of the same key and type is empty: the yt-dlp plugin shares its
  `cookies` with `ytmusic`.
- `mediaFrom` is for a plugin that only finds music: the id of the plugin
  that plays and downloads its items, whose external ids and source URLs it
  must use. The bundled `ytmusic` plugin names `yt-dlp` and has no
  `preview` or `download` of its own.

## The protocol

One JSON object per line. Requests are `{ "id", "method", "params" }`;
answer each with `{ "id", "result" }` or
`{ "id", "error": { "code", "message" } }`. **Stdout carries protocol
messages only**: anything else printed there is ignored with a warning.
Write logs to stderr (`console.error`); the server copies them into its
log. Calls run concurrently.

| Method | Params | Result |
|---|---|---|
| `initialize` | `{ protocolVersion, dataDir, settings }` | none (no reply) |
| `health` | `{}` | `{ status: "healthy" \| "degraded" \| "unavailable", message }` |
| `search` | `{ query, type: "track" \| "album" \| "playlist", limit, services }` | `{ items: [{ externalId, title, type?, artist?, album?, durationSec?, artworkUrl?, sourceUrl?, qualityHint?, supportsInstantPreview?, isrc? }] }` |
| `preview` | `{ externalId, services }` | `{ url, headers?, mimeType? }` or `{ path }` |
| `artwork` | `{ externalId, services }` | `{ url }`, `{ path }` or `null` |
| `download` | `{ params, workDir, services }` | `{ files: [{ path, metadata?, externalId?, sourceUrl?, artworkUrl?, isrc? }] }` |
| `feed` | `{ feed, cursor, limit, services }` | `{ title?, sections: [{ id, title, subtitle?, layout?, items, more? }], nextCursor? }` |
| `lookup` | `{ kind, externalId, services }` | `{ item, sections }` |
| `identify` | `{ isrcs, services }` | `{ songs: [{ isrc, externalId, durationSec?, artistIds?, albumId?, albumTitle?, albumTrackCount? }] }` |
| `stations` | `{ services }` | `{ stations: [item] }` |
| `stationNext` | `{ stationId, session, history, feedback, limit, services }` | `{ tracks: [item], session }` |
| `action` | `{ action, services }` | `{ ok, message }` |

- `cancel` is a notification (`{ "method": "cancel", "params": { "callId" } }`)
  for a call the server gave up on, for example a cancelled run.
- During a call the plugin may send `{ "method": "log", "params": { callId, stream, line } }`
  (shown in the run's log) and `{ "method": "progress", "params": { callId, progress } }` (0–100).
- At any time the plugin may send `{ "method": "status", "params": { status, message } }`
  when its health changes between the server's checks (every five
  minutes); `reportStatus(status, message)` in `src/protocol.ts` sends it.
  yt-dlp does when an install or update of its yt-dlp ends.
- `services` maps the ids in `requiresServices` to `{ url }`.
- A `lookup` of an album or playlist gives `trackCount` on its item only
  when it is the real number of songs: once the first section of tracks
  holds that many and has no `more`, the server uses the list to tell
  whether the library has them all.
- `identify` (with `capabilities.identify`) gives every release of up to 50
  recordings by ISRC, with all credited artists in order. The server tells
  from it which of the library's artists and albums the plugin has, and the
  apps complete their pages with its `lookup`. Fail when the source did not
  answer: a recording left out counts as not there for two weeks. When an
  artist or album has several `externalId`s, such as one per region, its
  `artistIds` and `albumId` may be other ids that `lookup` also takes, and
  items name theirs in `canonicalId`, and tracks their album's in
  `canonicalAlbumId`.
- A section of an artist's `lookup` may say what it holds in `role`:
  `top-songs`, `albums`, `singles` or `live`. Only those complete the
  library's page of the artist.
- A `download` receives the workflow step's `with:` values as `params` and
  writes into `workDir`. Returned paths must lie inside `workDir`, and
  `preview` / `artwork` paths inside the plugin folder; anything else is
  refused.
- An error reply is a normal answer: the plugin is fine and the error goes
  to the user. A crash, a hang past the timeout or a closed stdout counts as
  a failure; after three in a row the server stops calling the plugin for
  60 s. A crashed plugin is restarted on the next call.

`src/protocol.ts` implements all of this: copy it and pass your handlers to
`runPlugin`. Throw `new PluginError(code, message)` for an error reply. The
handler's `context` gives `signal` (aborted on `cancel`), `log(stream, line)`
and `progress(percent)`.

## Settings and actions

```json
"settings": [
  { "key": "cookies", "type": "file", "label": "YouTube sign-in (cookies.txt)", "maxBytes": 1048576 },
  { "key": "proxy", "type": "secret", "label": "Proxy" },
  { "key": "sponsorblock", "type": "boolean", "label": "Cut non-music parts", "default": false }
],
"actions": [{ "id": "check_sign_in", "label": "Check YouTube sign-in" }]
```

- Types: `string`, `secret`, `text`, `boolean`, `number`, `select` (with
  `options`) and `file`.
- Values arrive in `initialize` as `settings`. A `file` setting arrives as
  the path of the server's copy (or `null`); read it, never write it.
- Secrets and files are never sent back to the app, which only sees
  whether they are set.
- **Saving settings restarts the plugin**, which then gets the new values in
  `initialize`.
- A setting removed in a new version is ignored, not deleted, so it comes
  back if a later version restores it.
- Each action is a button in the app that calls `action` with its `id`;
  answer `{ ok, message }` within two minutes; the server then asks for
  `health` again, so the app shows what the action changed. yt-dlp's
  `check_sign_in` asks YouTube for the watch history, which only works with
  valid cookies; `update_yt_dlp` installs the newest release of its
  `channel` setting (`stable` or `nightly`) and `reinstall_yt_dlp` installs
  it again (see `src/binary.ts`).

## Trying a plugin by hand

```bash
bun run plugin:run ./my-source health
bun run plugin:run ./my-source search '{"query":"daft punk","type":"track","limit":5}'
bun run plugin:run plugins/yt-dlp download '{"params":{"url":"https://youtu.be/…"}}' --settings '{"sponsorblock":true}'
```

`plugin:run` starts the plugin like the server does (same working
directory, only the `env` variables the manifest asks for), sends
`initialize` and one call, and prints every line the plugin answers. A
download gets a temporary `workDir`, printed at the end. Each run has a new
data folder, so yt-dlp downloads its own yt-dlp again unless you pass
`YTDLP_BIN=yt-dlp` (the one on `PATH`).

The same, without the script and without network:

```bash
printf '%s\n' \
  '{"id":0,"method":"initialize","params":{"protocolVersion":1,"dataDir":"/tmp","settings":{}}}' \
  '{"id":1,"method":"health","params":{}}' | YTDLP_BIN=yt-dlp bun src/main.ts
```

In the app, **Settings → Companion Server → Plugins** shows the plugin, its
health message, its settings form and its actions. **Restart** reloads it
after you change its code; a changed `plugin.json` reloads by itself.

## Packaging and publishing

```bash
bun run plugin:pack ./my-source          # ./my-source/dist/my-source-0.1.0.tar.gz + SHA256SUMS
```

The archive has `plugin.json` at its root and leaves out `.git`, `.github`
and earlier archives. Upload it in the app (**Add plugin → Upload
archive**), or publish it on GitHub:

1. Push the plugin to its own repository and set `repository` in
   `plugin.json`.
2. Bump `version`, commit, and push a tag with the same version:
   `git tag v0.2.0 && git push --tags`.
3. The template's `release.yml` workflow checks that the tag matches
   `version`, packs `<id>-<version>.tar.gz`, writes `SHA256SUMS` and creates
   the release. A tag with a `-` (`v1.0.0-beta.1`) becomes a prerelease.

In the app, **Add plugin → From GitHub** takes `owner/name` (or the
repository or release URL) and lists the releases with their notes.

How the server picks a release and its archive:

- "Latest" is the highest semantic version among releases that are not
  drafts, and not prereleases unless the user allows them.
- A chosen version matches the tag with or without its leading `v`.
- The archive is a `.tar.gz` / `.tgz` release asset (preferring one whose
  name contains the plugin id, then "plugin"). Without one, the server
  uses GitHub's source tarball, so a repository with `plugin.json` at its
  root installs without any packaging. For a repository with several
  plugins, the user gives the folder (`subdir`).
- The download is checked against GitHub's asset digest, a
  `<asset>.sha256` file or `SHA256SUMS`, in that order; a mismatch refuses
  the install. The sha256 is recorded either way.
- `version` in `plugin.json` should equal the tag; a difference is a
  warning, not an error.

Updates: the server checks GitHub-linked plugins every six hours (and when
the user asks). The app shows "Update to x.y.z" with the release notes, a
version menu to install any release, rollback to one of the last two
replaced versions, and pinning. A server can install patch (or patch and
minor) updates on its own (`auto_update`); pinned plugins never update by
themselves. An update that fails to download, verify or start leaves the
previous version running.

## Security model

- A plugin is code that runs on the server with the server's user. Install
  only plugins you trust; operators can turn installing from the app off
  with `ALLOW_PLUGIN_INSTALL=false` (removing, settings and turning plugins
  on and off still work).
- The plugin gets a minimal environment (`PATH`, `HOME`, `LANG`, `LC_ALL`,
  `TZ`, `TMPDIR`, `USER`, `AONSOKU_PLUGIN_ID`, `AONSOKU_PLUGIN_DATA_DIR`)
  plus the variables its manifest lists, never the server's secrets.
- It runs in its own process group, which the server kills on a timeout,
  a cancelled run or a restart.
- Paths it returns are resolved and must stay in its work folder (downloads)
  or its own folder (previews, artwork); symlinks out are refused.
- yt-dlp's command and arguments come only from `YTDLP_BIN` and
  `YTDLP_ARGS`, set by the operator: options such as `--exec` run
  commands, so no setting can add arguments. Follow the same rule: never
  turn a setting into a command line. The yt-dlp it downloads comes only
  from yt-dlp's own GitHub releases and must match their `SHA2-256SUMS`.
- Archives are unpacked without links; paths with `..`, absolute paths,
  backslashes and NUL bytes are refused. Archives are limited to 100 MB,
  256 MB unpacked and 5000 files. Downloads from GitHub only follow
  redirects to GitHub hosts over HTTPS.

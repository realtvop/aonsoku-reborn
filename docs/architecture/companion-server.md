# Aonsoku Companion Server — Architecture & API Contract

> **Shared Source of Truth** for the server (`companion-server/`) and its clients: Web and Electron (`src/`), the shared core's Companion domain (`packages/core/src/companion`, see `unified-core.md`) and the iOS/macOS app (`ios/`).
> They MUST adhere strictly to the endpoints, JSON schemas, event formats, and security boundaries defined in this document.

---

## 1. System Overview

The **Aonsoku Companion Server** is an optional, modular sidecar service built with **Bun** (TypeScript) that runs alongside Navidrome. It consolidates optional capabilities behind a single base URL and a unified capability discovery endpoint:

| Module ID | Optional | Responsibility |
|---|---|---|
| `discovery` | Yes | Multi-provider public music search, instant stream preview proxy, and provider registry (every provider is a plugin, §8) |
| `workflow` | Yes | GitHub Actions-style declarative YAML workflow engine, run workspace, live SSE logs, staged artifact preview, and commit-to-library pipeline |
| `library` | Yes | Local music directory browsing, tag/cover/lyrics editing, safe soft-delete (`.trash/`), and debounced Navidrome `startScan` |

In addition, a core **Managed Services Pool** (`services/`) manages long-lived, warm-up-required daemons or companion containers (such as a service that holds an account sign-in, or a headless browser) shared across multiple concurrent workflow runs.

---

## 2. Core Architectural Principles

1. **Zero Impact When Disabled**: Aonsoku clients operate normally with Navidrome alone. When no Companion URL is configured (or a module is disabled in `/v1/capabilities`), the corresponding UI entry points remain hidden or gracefully degraded.
2. **Workspace Isolation**: `companion-server/` uses Bun (`bun.lock`) and MUST remain outside the root `pnpm-workspace.yaml` so it does not affect the main repository's Node 22 + pnpm 10 toolchain. Stack: Bun 1.3, Hono (HTTP + SSE), `bun:sqlite` (WAL), `Bun.YAML`/`Bun.TOML`, and Python `mutagen` for tags (`scripts/tags.py`). The root `biome.json` applies (root `pnpm run lint` covers it); its own `tsconfig.json` and `bun test` live in the package.
3. **Two-Stage Preview & Commit**: Tracks fetched or processed by workflows do NOT immediately enter Navidrome's `MUSIC_DIR` unless explicitly requested (`auto_import: true`). By default, outputs land in a staged preview area (`${DATA_DIR}/runs/<run_id>/artifacts/`), can be streamed and inspected in full quality in the UI, and are only atomically moved into `MUSIC_DIR` upon explicit user confirmation (`POST /v1/runs/:runId/commit`). The move is a `rename()`; across volumes (`EXDEV`) it copies to a hidden temporary file in the destination folder and renames that over the target, so Navidrome never sees a partial file. Staged runs expire after `workflows.retention_hours` (48 h); a sweeper deletes the workspace and marks the run `expired`.
4. **Previews Stay on the Device**: Previews play as ordinary songs of the main player (the shared preview-song scheme, §9 and §10), but they MUST NOT be scrobbled, cached for offline use or queued on another device: a device whose queue holds a preview withdraws its Cross-Device Coordination snapshot. Only the play history takes them, and only songs of a source (not a run's or the music folder's files); it syncs to the account's other devices, which show the song and play it when they are connected to the Companion Server themselves. Song IDs carry only the server path; the URL with the token exists only while the player or cover loader loads it.
5. **Security & Privilege Separation**:
   - Every `/v1/*` route except `GET /v1/capabilities` (and `/health`) requires authentication: `Authorization: Bearer <token>`, or the same token as a `?token=` query parameter, which `<audio>`, `<img>` and `EventSource` need for media, artwork and SSE URLs. Request logs redact `token`, `t`, `s`, `p` and `password` query values and bearer headers. Tokens come from `COMPANION_TOKEN` / `auth.tokens`; without one the server generates `${DATA_DIR}/token` (mode 0600) on first start, so the API is never open. Optional Navidrome mode: `X-Navidrome-Origin` + `X-Navidrome-Auth: u=…&t=…&s=…` is accepted when the origin is in `ALLOWED_IDENTITY_ORIGINS` and `getUser` reports `adminRole` (cached 5 min). CORS allows any origin by default (token auth, no cookies); `CORS_ORIGINS` narrows it.
   - All filesystem paths MUST be resolved via `realpath` and verified to stay strictly within `MUSIC_DIR` or `RUNS_DIR` (`util/paths.ts`: absolute paths, NUL bytes, `..` and symlink escapes are rejected). Files a provider or plugin returns must lie in that step's work directory, and local preview paths in the plugin's own directory. Library file names come from the naming template with every token sanitized, so tags cannot add path separators.
   - Workflow parameter interpolation (`${{ inputs.* }}`) MUST NEVER be interpolated into raw shell strings; pass inputs via environment variables or `Bun.spawn` argument arrays. A `run:` command containing `${{` is rejected when the workflow loads. Expressions are evaluated by a small parser (`workflow/expr.ts`: paths, literals, `==`, `!=`, `&&`, `||`, `!`), never `eval`, and only reach own properties. Child processes get a minimal environment (no server secrets) and their own process group, which cancellation kills.

---

## 3. Managed Warm Services (`services/`)

Certain sources (e.g., services that hold an account sign-in, browser-based extractors) require slow initialization/authentication and must be shared across many tasks.

### 3.1 Service Modes
1. **External / Docker Companion (`type: "external"`)** *(Recommended for heavy or proprietary tools)*: Runs as a sibling container on the same Docker network. Companion Server monitors its health endpoint and injects its internal URL into dependent workflow steps.
2. **Managed Subprocess (`type: "process"`)**: Spawned and supervised by Bun (`Bun.spawn`) with configurable `startup: "eager" | "lazy"`, health probe, exponential backoff restart, and optional `idle_ttl_seconds`.

### 3.2 Lifecycle & Concurrency
- **States**: `stopped` | `warming` | `ready` | `degraded` | `failed`
- **Single-Flight Warm-up**: If multiple workflow runs require a `lazy` service simultaneously, only one warm-up executes; other runs wait until `ready` (or timeout).
- **Per-Service Concurrency Semaphore**: Each service declares `max_concurrent_jobs` (e.g., `2`) to prevent overwhelming the service or triggering upstream rate limits.

---

## 4. Declarative Workflow YAML Specification

Workflow definitions live in `${DATA_DIR}/workflows/*.yml` / `*.yaml`. The server ships `provider-download`, `yt-dlp-standard` and `yt-dlp-playlist` in `companion-server/presets/`. A custom file with a preset's id replaces the preset; of two custom files with the same id the later one by name is used and the other is reported. A broken file is skipped and listed in `GET /v1/workflows` → `errors` as `file: message (line n)`. Other keys per step: `if`, `continue_on_error`, `timeout_minutes`.

- **Loading.** `schema.ts` (`loadWorkflows`, `readWorkflowText`, `parseWorkflow`) reads the files; the engine (`RunManager.load`) reads them at start, after every change through the admin API and whenever the apps list them (`GET /v1/admin/workflows`), so a file edited by hand shows up there; the admin reload rebuilds everything as before. Reads and changes run one at a time. A parsed file is copied into plain JSON with at most 20,000 nodes (aliases expanded) and 64 levels, so an alias bomb is a broken file, not a hung server.
- **Editing from the apps** (§5.6 Workflows): the web has a YAML editor and a form editor, the Apple app a YAML editor. Presets are read-only (a custom file with the same id replaces one). A file saved as YAML keeps its text exactly, comments included; one saved from the form is written as canonical YAML (`Bun.YAML.stringify`, block style, two spaces). Writes go to a hidden temporary file in the folder, which is created if missing, and are renamed over the target. Bun's YAML parser reports no position, so the server finds the line of a syntax error itself (the shortest run of leading lines that already fails), and the line of a validation error from the step id, input name or top-level key it names; `column` is always null for now.
- **Runs and changed workflows.** A running run keeps the definition it started with, and a queued run the one it was created with (kept in memory; a restart fails queued runs anyway). A retry uses the workflow as it is now: it resumes from the first step that did not succeed while the step ids are the same, and otherwise starts over with the new steps (`RunStore.replaceSteps`, which also takes the new name). A retry of a run whose workflow is gone answers 404.

```yaml
id: example-lossless
name: Example Lossless Download
description: Fetch a lossless track through a warm session service, normalize tags, and stage for preview.
version: 1

inputs:
  url:
    type: string
    label: Track or Album URL
    required: true
    pattern: "^https://music\\.example\\.com/"
  quality:
    type: select
    label: Audio Quality
    options: ["alac", "aac-256"]
    default: "alac"
  auto_import:
    type: boolean
    label: Import to Navidrome immediately
    default: false

requires:
  services:
    - example-session

concurrency:
  group: example
  max_parallel: 2

steps:
  - id: fetch
    name: Download from Example Music
    uses: provider/example
    with:
      url: "${{ inputs.url }}"
      quality: "${{ inputs.quality }}"
      session_url: "${{ services.example-session.url }}"

  - id: normalize
    name: Normalize Metadata & Artwork
    uses: builtin/metadata-normalize
    with:
      input: "${{ steps.fetch.outputs.audio_path }}"

  - id: import
    name: Import to Navidrome Library
    if: "${{ inputs.auto_import == true }}"
    uses: builtin/navidrome-import
    with:
      input: "${{ steps.normalize.outputs.audio_path }}"
```

### 4.1 Step Action Types
- `uses: provider/<provider-id>` — invokes a registered Discovery Provider's download/fetch handler with the interpolated `with:` values in a per-step work directory. Each returned file becomes a staged artifact (`artifact.ready`). The provider's metadata wins over the file's own tags in the record, and with mutagen the server writes each field where they differ into the file at once (lyrics only into a file without any), so the file holds what the run shows without a `metadata-normalize` step. Outputs: `audio_path` (first file), `audio_paths` (newline-separated), `count`.
- `uses: provider/${{ inputs.provider }}` selects the download plugin at run creation. Declare a required `provider` input with `type: select` and `options_from: download_providers`. The server materializes its options from enabled download providers with their required services configured. Those services are acquired with the workflow's own services. A retry uses the recorded provider and checks that it is still available.
- `provider-download` uses that dynamic step and stages its output for review. The preset calls the plugin with `url`, `externalId`, `type` (`track`, `album` or `playlist`) and `playlist` (a boolean). The URL and external ID can be null. A plugin can also recommend a custom workflow for its own required parameters.
- `uses: builtin/<action-id>` — built-in deterministic media actions:
  - `builtin/ffmpeg-transcode`
  - `builtin/metadata-normalize`
  - `builtin/lyrics-fetch`
  - `builtin/replaygain`
  - `builtin/navidrome-import`
  Builtins act on every uncommitted artifact of the run, or only on those whose paths are listed (newline-separated) in `with.input`. `metadata-normalize` fills title/artist from the file name, trims values, sets `albumArtist`, optional `with.album`/`album_artist`, writes tags and embeds artwork; `ffmpeg-transcode` takes `format` (`flac`, `alac`, `mp3`, `aac`, `opus`, `vorbis`) and `bitrate`; `lyrics-fetch` queries LRCLIB (synced first, `overwrite`); `replaygain` measures EBU R128 against `reference_lufs` (−18) and writes track gain/peak; `navidrome-import` commits with `on_duplicate` (switching the run to `importing`) and schedules the debounced scan; its optional `naming_template` replaces `library.naming_template` for the run. The run stores that template (column `runs.naming_template`) even when the step is skipped by `if`, so the in-library preview and a later manual commit use it too; it is rendered relative to `MUSIC_DIR` with sanitized tokens and checked by `resolveWithin`, so it cannot leave the library.
- `run: <command>` *(admin-only, opt-in via config `workflows.allow_shell_steps = true`)* — executes through `/bin/sh -c` with `inputs` exposed as `INPUT_<NAME>`, `with:` values as `WITH_<NAME>`, `WORKSPACE_DIR` set to `${DATA_DIR}/runs/<run_id>` and `ARTIFACTS_DIR`; new files it leaves in `ARTIFACTS_DIR` become artifacts. Workflows with `run:` steps are listed as unavailable while shell steps are off.

### 4.2 Run & Step States
- **Run status**: `queued` | `waiting_service` | `running` | `awaiting_review` | `importing` | `completed` | `failed` | `cancelled` | `expired`
- **Step status**: `pending` | `running` | `succeeded` | `failed` | `skipped` | `cancelled`
- Scheduling: at most `workflows.max_parallel_runs` (2) runs at once, and `concurrency.max_parallel` per group. A run that needs services waits in `waiting_service` while they warm and holds one slot of each service's semaphore until it ends. A run left active by a restart is marked `failed` (`INTERRUPTED`) at startup; retry resumes from the first step that did not succeed while the workspace exists, otherwise from the start.

---

## 5. REST & SSE API Contract (`/v1/*`)

All responses use `application/json` (except binary audio streams and `text/event-stream`).
Standard error envelope:
```json
{
  "error": {
    "code": "INVALID_INPUT",
    "message": "Human-readable error description",
    "details": {}
  }
}
```

### 5.1 Health & Capability Discovery

#### `GET /v1/capabilities` *(Public or lightweight auth)*
Returns enabled modules, providers, and UI feature flags. Without valid credentials it still answers, with `auth.authenticated: false` and an empty `providers` list, so clients can check a token. Implementation extras: `auth.authenticated`, `modules.library.tagEditing` (Python + mutagen present), `navidrome.scanConfigured`, `admin.pluginUpdates` (how many installed plugins have an update, from the last check; authenticated callers only), and per provider `kind` (`bundled` | `plugin`; `builtin` for providers registered in code, which only tests do), `message` and `recommendedWorkflowId`. `modules.acquisition` is `{ enabled, reason }`: whether the server can add to the library (§5.8), and for authenticated callers why it cannot; older servers leave it out.
```json
{
  "serverVersion": "0.1.0",
  "auth": {
    "required": true,
    "modes": ["bearer", "navidrome"]
  },
  "modules": {
    "discovery": { "enabled": true },
    "workflow": { "enabled": true, "allowShellSteps": false },
    "library": { "enabled": true, "readOnly": false },
    "acquisition": { "enabled": true, "reason": null }
  },
  "providers": [
    {
      "id": "yt-dlp",
      "name": "YouTube / Universal",
      "supportsSearch": true,
      "supportsInstantPreview": true,
      "supportsDownload": true,
      "requiresServices": [],
      "status": "healthy"
    },
    {
      "id": "example",
      "name": "Example Music",
      "supportsSearch": true,
      "supportsInstantPreview": true,
      "supportsDownload": true,
      "requiresServices": ["example-session"],
      "status": "degraded"
    }
  ]
}
```

### 5.2 Managed Services

#### `GET /v1/services`
Returns status of all configured warm/managed services.
```json
{
  "services": [
    {
      "id": "example-session",
      "name": "Example Session",
      "type": "external",
      "status": "ready",
      "activeJobs": 1,
      "maxConcurrentJobs": 2,
      "lastHealthCheckAt": "2026-12-08T10:00:00.000Z",
      "message": null
    }
  ]
}
```

#### `POST /v1/services/:serviceId/warmup`
Triggers eager warm-up (idempotent; single-flight). Returns `202 Accepted` with current service object.

### 5.3 Discovery & Instant Preview

#### `GET /v1/discovery/search?q=<query>&providers=<csv>&type=track|album|playlist&limit=20`
Fans out search across requested (or all healthy) providers with per-provider timeout isolation. Results come as one list (`src/discovery/ranking.ts`): each provider's own order is kept, and the lists are merged by taking, at each step, the next result that best matches the query (exact title, or title and artist, first; then the share of query words found in the title, artist and album, lower-cased, without accents or punctuation, and with Traditional Chinese, Taiwan and Hong Kong forms, read as Simplified through `opencc-js`, so either script finds the other), the providers taking turns on a tie, so for a link or a query nothing matches they simply alternate. No provider takes more than two places in a row while another provider's next result matches at all, so a provider with many good matches cannot push the others far down. Duplicates across providers stay, since each downloads differently. Each result carries ordered `downloadWorkflowIds`. The server matches available workflows that download from that provider, including a dynamic provider step if that provider is one of its options. A provider can also explicitly recommend a workflow with no provider step. An optional `discovery_types` list in the workflow limits the match to the given result types, and a declared `url` input is checked against the result's source URL and its input requirements. The valid recommendation comes first, followed by other provider-specific workflows and then dynamic workflows.
```json
{
  "query": "daft punk",
  "results": [
    {
      "provider": "yt-dlp",
      "externalId": "abc123",
      "type": "track",
      "title": "Instant Crush",
      "artist": "Daft Punk",
      "album": "Random Access Memories",
      "durationSec": 337,
      "artworkUrl": "/v1/discovery/artwork?provider=yt-dlp&id=abc123",
      "sourceUrl": "https://...",
      "qualityHint": "opus-160k",
      "supportsInstantPreview": true,
      "recommendedWorkflowId": "yt-dlp-standard",
      "downloadWorkflowIds": ["yt-dlp-standard", "provider-download"],
      "inLibrary": false,
      "librarySongId": null
    }
  ],
  "providerErrors": [
    { "provider": "example", "code": "SERVICE_UNAVAILABLE", "message": "Session warming up" }
  ]
}
```

Every result (here and in Explore, below) may also carry `artistId` (the artist's own external id, only when the provider has artist pages), `albumId` (a track's album likewise, only when it has album pages), `releaseDate`, `trackCount`, `trackNumber` (on an album's track list), `discNumber` and `description`; older servers leave them out. `libraryId` is the library's own artist or album (Navidrome ID) an item is known to be, and `librarySongCount` how many songs that album has (`GET /v1/discovery/library/…`, below). `type` may be `artist` outside search; an artist has no download workflows.

`librarySongId` is the Navidrome song a track already is, from its import record or the library index (below). `inLibrary` (`src/catalog/holdings.ts`) is what the library has now, so a deleted song can be added again:

- **Track**: `librarySongId` is set, or the file of its import record still exists in `MUSIC_DIR`. The record alone is no proof. A song deleted outside this server counts until Navidrome scanned and the index was read again.
- **Album or playlist**: every song of its track list is in the library, or a finished acquisition of it still has all its songs (§5.8). An album whose page was never opened is also found by its title, artist and `trackCount` in the index. The track list is kept with the item for 30 days when its page is opened, from the first section of tracks, and only when the page has no `more` for it and gives a `trackCount` it reaches, so a plugin leaves the count out of a list it cut.

**Library index** (`src/catalog/library-index.ts`): a copy of Navidrome's songs (ID, title, artist, album, duration, size, suffix, ISRC, artist and album IDs, track and disc number) in `companion.db`, read in pages through `search3` at start, after a scan the server triggers, and when a check every 30 minutes sees that Navidrome scanned since. It needs `navidrome.url`, `username` and `password`. Two songs match (`matching.ts`) when their ISRCs are equal, or when normalized title and artist are equal and the durations differ by at most 3 seconds; an unknown duration never matches. Normalizing folds case, width, Traditional and Simplified Chinese, punctuation and "feat." credits, and keeps accents and words that name another recording (live, remix, acoustic, instrumental). The rules prefer missing a match, which only shows a song twice, to a wrong one, which would hide a song.

#### `GET /v1/discovery/explore?refresh=1`
Explore's landing page in one call: `{ sections, providerErrors }`. The server calls `feed` on every provider that lists feeds and is not `unavailable`, standard feeds first in their order (`for-you`, `new-releases`), then each provider's own `x-<id>` feeds, with the search timeout per call; a failing feed becomes a `providerErrors` entry. Each section keeps at most 12 items, and empty sections are left out. A section is `{ provider, feed, id, title, subtitle, layout: shelf | grid | list | chart, items: [result], more: { provider, feed, cursor } | null }`. Feed answers are cached in memory by provider, feed, cursor and page size (For You 15 minutes, the rest 30, an answer with no sections one minute, since a plugin may answer empty while its account token is not ready; at most 200 answers); a plugin restart, such as after its settings change, starts a fresh cache, and `refresh=1` skips it.

#### `GET /v1/discovery/feeds/:provider/:feed?cursor=&limit=50`
One page of a section's See all, from its `more`: `{ provider, feed, title, sections, nextCursor }`, sections uncut (`limit` 1–100). The next page is the same call with `nextCursor`; clients append its sections' items to the sections with the same id. 404 for a feed the provider does not list.

#### `GET /v1/discovery/items/:provider/:kind/:externalId`
A provider page (`kind`: `album`, `artist` or `playlist`, 400 otherwise; 404 when the provider has no such pages): `{ provider, item, sections }`, where `item` is the album, artist or playlist as a result and the sections are its tracks, an artist's songs and albums, and so on (`feed` and `more` null). A section of an artist's page may say what it holds in `role`: `top-songs`, `albums`, `singles` or `live`.

#### `GET /v1/discovery/library/:kind/:id?provider=`
A source's page of an artist or album of the library, by its Navidrome ID (`kind`: `artist` or `album`): `{ page }`, a provider page as above, or null when no source is known to have it. `provider` is the one to prefer. The album's tracks carry the album's own songs as `librarySongId`, and an artist's albums the library's as `libraryId`, also by name.

**Recognition** (`src/catalog/sources.ts`, rules in `identity.ts`). It needs the library index, and a provider with `identify`. The library's ISRCs go to `identify` in batches of 50, 1.5 seconds apart, after the index was read and every 30 minutes for new ones; opening a page asks at once for the ones it needs (6 seconds at most). The answers stay in `companion.db` (`source_recordings`) for 180 days, or 14 when the source has no such recording, and everything below is worked out from them. Names are not compared for artists, as they differ between languages; a release whose length is more than 3 seconds off is ignored.

- **Artist**: the source's artist most of the artist's songs credit, with 60 % of them agreeing. The place among a song's artists tells a main artist from a guest. A single song counts only when both sides credit one artist, and several artists written as one ("A & B") are nobody.
- **Album**: the source's album with the most of its songs, 60 % of the ones found; then the one of the same name, then the shortest. Without the same name it needs three songs and half of the album.
- **Track of a known album**: by ISRC, by title and artist, or by its number with the same length.

A song added alone from an album the library has gets that album's title and album artist, as the library writes them, before the import, so Navidrome keeps the album together.

#### `GET /v1/discovery/stations?refresh=1`
Every provider's stations: `{ stations: [result], providerErrors }`, each a result of `type: "station"` with no download workflows, from providers with `stations` that are not `unavailable`. Cached 30 minutes per provider like a feed (an empty list one minute); `refresh=1` skips the cache.

#### `POST /v1/discovery/stations/next`
The next tracks of a provider station: `{ station: { provider, externalId } }`, plus `sessionId` (null on the first call), `history` (`[{ provider, externalId }]` played since the last call), `feedback` (`[{ provider, externalId, signal: more | less | skip }]`), `exclude` (`[{ title, artist }]`, songs the listener owns, read when a session starts) and `limit` (1–20, default 8). Answer: `{ sessionId, tracks: [result], providerErrors }`. A session (`src/discovery/stations.ts`) lives in memory two hours after its last use (at most 200); the body names the station on every call, so an ended session, or a `sessionId` of another station, starts a new one. Each call goes to the plugin's `stationNext` with its own `session` state, the ids it played or was offered and the feedback for it; the server then drops any track already offered or played and the same song again or from the listener's library (artist and title, lower-cased, accents, brackets, "- …" suffixes and feat. credits removed), so no track repeats within a session. 400 without a station; 404 when the provider has no stations.

Providers list which pages, feeds and stations they have in `/v1/capabilities` (`lookup`, `feeds`, `stations`), and with `identify` that they can complete the library's pages.

#### `GET /v1/discovery/preview?provider=<id>&externalId=<id>`
Proxies an instant preview audio stream with full HTTP `Range` (`206 Partial Content`) support so browsers/Electron can seek without CORS issues.

#### `GET /v1/discovery/providers/:id/icon`
The square PNG a plugin names as `icon` in `plugin.json` (§8), or 404. Authenticated like other media. Clients derive the path from the provider's ID, so capabilities do not name it.

### 5.4 Workflows & Runs

#### `GET /v1/workflows`
Lists workflows and their availability, including the resolved `inputs` schema used to build the trigger form. An input backed by the plugin registry is returned as an ordinary `select` with its current `options`.

#### `POST /v1/workflows/:workflowId/runs`
Triggers a workflow run.
Request:
```json
{
  "inputs": {
    "url": "https://music.example.com/album/...",
    "quality": "alac",
    "auto_import": false
  }
}
```
Response (`202 Accepted`): returns `WorkflowRun` object.

#### `GET /v1/runs?status=<optional>&limit=50&cursor=<optional>`
Lists recent runs (newest first): `{ "runs": WorkflowRun[], "nextCursor": string | null }`. `status` accepts a comma-separated list.

#### `GET /v1/runs/:runId`
Returns full `WorkflowRun` detail including `steps[]`, `artifacts[]`, `expiresAt`, and `error`.
```json
{
  "id": "run_01J...",
  "workflowId": "example-lossless",
  "workflowName": "Example Lossless Download",
  "status": "awaiting_review",
  "inputs": { "url": "https://...", "auto_import": false },
  "createdAt": "2026-12-08T10:01:00.000Z",
  "startedAt": "2026-12-08T10:01:02.000Z",
  "finishedAt": "2026-12-08T10:01:28.000Z",
  "expiresAt": "2026-12-10T10:01:28.000Z",
  "steps": [
    {
      "id": "fetch",
      "name": "Download from Example Music",
      "status": "succeeded",
      "startedAt": "2026-12-08T10:01:02.000Z",
      "finishedAt": "2026-12-08T10:01:20.000Z",
      "progress": 100
    }
  ],
  "artifacts": [
    {
      "id": "art_01",
      "filename": "01 - Instant Crush.m4a",
      "mimeType": "audio/mp4",
      "sizeBytes": 38420192,
      "durationSec": 337,
      "codec": "alac",
      "bitrateKbps": 912,
      "sampleRateHz": 44100,
      "streamUrl": "/v1/runs/run_01J.../artifacts/art_01/stream",
      "artworkUrl": "/v1/runs/run_01J.../artifacts/art_01/artwork",
      "metadata": {
        "title": "Instant Crush",
        "artist": "Daft Punk",
        "album": "Random Access Memories",
        "albumArtist": "Daft Punk",
        "trackNumber": 5,
        "discNumber": 1,
        "year": 2013,
        "genre": "Electronic",
        "lyrics": "[00:12.34]..."
      },
      "inLibraryMatch": null
    }
  ]
}
```

#### `GET /v1/runs/:runId/events` *(SSE `text/event-stream`)*
Streams real-time run updates, step progress, and stdout/stderr logs.
On connect the stream first replays a snapshot (current `run.updated`, every `step.updated`, stored logs as `step.log`, and every `artifact.ready`), then live events; a `: keep-alive` comment follows 15 s of silence. Logs are kept in SQLite (at most 20,000 lines per run, 4,000 characters per line).
Event types:
- `run.updated` — `{ runId, status, updatedAt }`
- `step.updated` — `{ runId, stepId, status, progress }`
- `step.log` — `{ runId, stepId, stream: "stdout" | "stderr", line, ts }`
- `artifact.ready` — `{ runId, artifact }`

#### `GET /v1/runs/:runId/events/ws` *(WebSocket)*
The same snapshot and events for clients that cannot read SSE, such as the shared core on iOS and Android: one JSON text frame each, `{ "type": "run.updated", "data": { … } }`, and `{ "type": "keep-alive" }` after silence. A request without `Upgrade: websocket` gets 426. Authentication as for every route (bearer header, or `?token=`). The socket closes with 1000 when the run is deleted and 1001 when the server shuts down.

#### `GET /v1/runs/:runId/artifacts/:artifactId/stream`
Serves staged artifact audio with full HTTP `Range` support (`Accept-Ranges: bytes`, `206 Partial Content`) for lossless/full-track preview before import. An artifact's `streamUrl` carries `?provider=<id>` when its source is known, so its preview shows that source's icon.

#### `PATCH /v1/runs/:runId/artifacts/:artifactId/metadata`
Allows editing staged track tags/lyrics prior to importing into Navidrome. Body: a `TrackMetadata` subset (`title`, `artist`, `album`, `albumArtist`, `trackNumber`, `discNumber`, `year`, `genre`, `lyrics`; `null` clears). Writes the file's tags immediately (503 `TAGS_UNAVAILABLE` without mutagen) and returns the updated artifact. Every tag write (`scripts/tags.py write`) keeps the file's track and disc totals and its full date within the written year, moves a sort tag that matched the old name (however the artists were joined) to the new one, updates a `PERFORMER` copy of the old artist, and drops an `ARTISTS`/`ALBUMARTISTS` list the new name no longer covers. Composer and other tags stay as they are. Artifacts also carry `source` (`provider`, `externalId`, `sourceUrl`, and `isrc` when known) and `committedPath`; `inLibraryMatch` is set when the run's naming template target already exists in `MUSIC_DIR`.

#### `POST /v1/runs/:runId/commit`
Commits one or all staged artifacts into `MUSIC_DIR` using the run's naming template (the import step's `naming_template`, else the configured one) (atomic rename + debounced Navidrome `startScan`).
Request:
```json
{
  "artifactIds": ["art_01"],
  "onDuplicate": "skip"
}
```
Response: `{ "imported": [{ "artifactId": "art_01", "relativePath": "Daft Punk/Random Access Memories/05 - Instant Crush.m4a" }], "skipped": [{ "artifactId": "…", "relativePath": "…", "reason": "exists" }], "scanTriggered": true }`. `artifactIds` omitted or `null` commits all; `onDuplicate` is `skip` (default), `rename` (`name (2).ext`) or `overwrite`. Only `awaiting_review` runs can be committed; the run becomes `completed` once nothing is left staged. Default naming template: `{albumArtist}/{album}/{disc}{track} - {title}` (`{disc}` is `2-` from the second disc on). Synced lyrics are also written as an `.lrc` sidecar. `(provider, externalId)` of imported tracks is remembered, which drives `inLibrary` in search results.

**Origin tags.** With mutagen, an import also writes where the file came from into it, right before the move, since a step such as a transcode can drop such tags: `AONSOKU_SOURCE` = `<provider>:<externalId>` (`sourceTag` in `media/tags.ts`; the provider is the one that downloaded and ends at the first colon; MP3 `TXXX`, MP4 `----:com.apple.iTunes:`, else a comment of that name) and the format's `ISRC`, from the plugin's `download` answer or from the item as it was listed (`ItemStore.isrc`, including providers that download through this one), unless the file has one. Navidrome reads the ISRC, so the library index matches the song with every source that names its code. Nothing reads `AONSOKU_SOURCE` yet: it lets a lost `companion.db` be rebuilt from the files, so its format must not change. A file that cannot take tags is imported without them, and files imported before are not touched.

#### `POST /v1/runs/:runId/cancel`
Cancels an active run and terminates child process groups.

#### `POST /v1/runs/:runId/retry`
Retries a failed run from the failed step (or from scratch if workspace was cleaned, or the workflow's steps changed since; §4).

#### `DELETE /v1/runs/:runId`
Discards a staged/completed run and deletes its temporary workspace immediately.

### 5.5 Local Library File Manager (`library` module)

- `GET /v1/library/files?path=<relative>&q=<optional>&limit=100&offset=0` — browse managed files/folders under `MUSIC_DIR`.
- `GET /v1/library/files/metadata?path=<relative>` — inspect full audio tags, codec info, embedded cover, and `.lrc` lyrics.
- `PATCH /v1/library/files/metadata` — write updated tags/lyrics to a file and trigger debounced Navidrome scan.
- `POST /v1/library/files/move` — rename or reorganize a file within `MUSIC_DIR`.
- `DELETE /v1/library/files` — soft-delete by moving into `MUSIC_DIR/.trash/<timestamp>/` and triggering Navidrome scan.
- `POST /v1/library/scan` — manually trigger Navidrome `startScan`.
- Implementation extras: `GET /v1/library/files/stream?path=` (Range) and `GET /v1/library/files/cover?path=` (embedded cover). Bodies: `PATCH …/metadata` `{ path, tags, lyrics?, lrc? }` (`lrc` writes or, when empty, removes the sidecar); `move` `{ from, to }` (no overwrite, sidecar follows); `DELETE` takes `?path=` or `{ path }`. `.trash/` and hidden entries are never listed. `library.read_only` returns 403 `READ_ONLY` on writes.

### 5.6 Admin (`/v1/admin/*`)

Server settings, workflow files and plugin management for the apps (`src/routes/admin.ts`). Same authentication as the rest of the API. What could widen access stays in `config.toml` or the environment and is only reported: tokens, shell steps, plugin install itself, CORS, identity origins and the GitHub token. Plugin changes (installs, updates, rollbacks, removals, settings, turning a plugin on or off, pins, restarts, rescans and the folder watcher's reloads) run one at a time under the registry's single lock (`ProviderRegistry.exclusive`).

**Settings**
- `GET /settings` → `{ settings: [{ key, type, group, value, default, source, locked, env, isSet, options?, min?, max? }], fixed: { allowShellSteps, allowPluginInstall, githubToken, corsOrigins, identityOrigins, host, port, dataDir }, activeRuns, canReload }`. `type` is `boolean | number | string | secret | path | select`; `source` is `env | app | file | default`; `locked` is true when an environment variable sets the value. Secrets never come back: only `isSet`.
- `PATCH /settings` `{ values: { "<dotted.key>": value | null } }` → the same body plus `reloadRequired: true`. Only the allowlist in `src/admin/settings.ts` is accepted (modules, `library.*`, `workflows.max_parallel_runs` / `retention_hours`, `navidrome.*`, `discovery.*`, `providers.plugins.call_timeout_ms` / `download_timeout_ms` / `auto_update`); locked keys are refused, `null` removes the app's value.
- `POST /reload` `{ force? }` → 202 `{ reloading: true }`. Rebuilds the server in the same process with the saved settings; requests wait for the new context. With runs in progress it answers 409 `CONFLICT` `{ reason: "RUNS_ACTIVE", activeRuns }` unless `force`. Without an in-process reload (`canReload: false`) it answers 409 and the server must be restarted.

**Workflows** (`src/admin/workflows.ts`; see §4 for loading, saving and runs). These routes work whether or not the workflow module is enabled. A *file view* is `{ file, source: "preset" | "custom", id, name, description, active, replacesPreset, error, warnings }`: `id`, `name` and `description` are null when the file does not say (or does not parse); `active` means its definition is the one in effect for its id (false for a preset a custom file replaces, a broken file, or the loser of a duplicate id); `replacesPreset` marks a valid custom file whose id is a preset's; `error` is a *problem* `{ message, line, column }` (1-based `line` when known, `column` always null for now) or null; `warnings: string[]` lists what parses but will not work or may surprise: unknown keys (top level, steps, inputs), `run:` steps while shell steps are off, a `provider/<id>` that is not installed, turned off or cannot download, a `with:` key a builtin does not read, a required service that is not configured, a custom id that replaces a preset, and (validate only) an id another custom file already defines.
- `GET /workflows` → `{ files: [fileView], allowShellSteps, stepTypes: [{ uses, kind: "builtin" | "provider", name, withKeys: [string] }] }`. Presets first, then custom files, each by name. Re-reads both folders first. `stepTypes` are the builtins (`builtin/<name>` with the `with:` keys each reads, `BUILTIN_WITH_KEYS` in `workflow/builtins.ts`), then every registered provider that can download (`provider/<id>`, its display name, `withKeys: []`).
- `GET /workflows/:source/:file` (`source` is `preset` or `custom`) → `{ ...fileView, yaml, document }`: the file's text and the parsed YAML as JSON (keys as in the file, unknown keys kept; null when it does not parse). 404 `NOT_FOUND` for an unknown file or source.
- `POST /workflows/validate` `{ yaml } | { document }`, plus `file?` (the custom file being edited, so its own id is not reported as taken) → `{ ok, error: problem | null, warnings, id, name, document, yaml }`. Never writes. It converts both ways, so the web can switch between its form and YAML editors without a YAML library: `{ yaml }` answers with the same text and its `document` (null when the YAML does not parse); `{ document }` answers with that document and canonical `yaml`. Checks use the engine's own `parseWorkflow`; `warnings` only come with a valid workflow. An invalid workflow is still a 200 with `ok: false`; a body with both or neither of `yaml` and `document` is 400 `INVALID_INPUT`.
- `PUT /workflows/custom/:file` `{ yaml } | { document }`, plus `force?` → `{ ...fileView, yaml, document }` of the saved file, after the engine reloaded the list (no server rebuild). `yaml` is written exactly as sent; a `document` as canonical YAML. Refusals: 400 `INVALID_INPUT` for a name with a path separator, a leading dot or another extension than `.yml`/`.yaml` (a new file must also match `[A-Za-z0-9][A-Za-z0-9._-]*` and end in lower-case `.yml`/`.yaml`; existing hand-made names such as `My Flow.yml` stay editable), 409 `CONFLICT` `{ file }` for a new name that differs from an existing file only in case, 422 `INVALID_WORKFLOW` `{ file, line, column }` for YAML or a definition that does not validate (the message is the problem), 409 `WORKFLOW_ID_TAKEN` `{ id, file }` when another custom file defines the id, and 409 `WORKFLOW_BUSY` (below) unless `force`.
- `DELETE /workflows/custom/:file?force=` → `{ removed: true, presetRestored }`; `presetRestored` is true when the file replaced a preset that is in effect again. 404 for an unknown file; 409 `WORKFLOW_BUSY` unless `force`.
- `PUT` / `DELETE /workflows/preset/:file` → 403 `READ_ONLY`.

A save or removal that changes the definition in effect for a workflow id (the file's old id, while it is in effect, and the id it saves) while runs of that id are queued, waiting for a service, running or importing answers 409 `WORKFLOW_BUSY` with `details.runs: [{ id, workflowId, workflowName, status }]`. Saving the same text again never does. With `force` the change goes ahead and those runs finish with the definition they started (or were queued) with; nothing is cancelled.

**Plugins** — a plugin view is `{ id, name, version, description, homepage, source: bundled | github | upload | manual, location: bundled | installed, repository, installedTag, sha256, installedAt, pinned, overridesBundled, removable, enabled, status, message, capabilities, requiresServices, engines, settings, values, actions, update, updateError, previousVersions: [{ version, savedAt }], busy: { calls, runs: [{ id, workflowName }] } }`. `values` maps each setting key to its stored value (or default); a secret is `{ isSet }` and a file `{ isSet, sizeBytes?, updatedAt? }`, never their content. (The core turns this map into a list for native clients.) Install, update and rollback answers add `warnings: string[]`.
- `GET /plugins` → `{ plugins, errors: [{ dir, error }], installAllowed, maxArchiveBytes, updatesCheckedAt, autoUpdate, githubToken }`.
- `POST /plugins?replace=&force=` — a `.tar.gz` (or `.tar`) archive as multipart field `file` or as the raw body, at most 100 MB → 201 plugin view.
- `POST /plugins/github` `{ repo, version?, prerelease?, subdir?, replace?, force? }` → 201 plugin view. `repo` is `owner/name`, a `github.com` URL or a release URL; `version` is a tag (default: the newest release).
- `GET /plugins/github/releases?repo=&refresh=` → `{ repository, tag, pluginId, installAllowed, releases: [{ tag, version, name, prerelease, publishedAt, notes, url, archive: asset | source, installed }] }`, newest first. `tag` is the one a release URL named; `pluginId` the installed plugin linked to that repository.
- `POST /plugins/rescan` → `{ changed: [id], plugins, errors }`. It also tries again versions that failed to reload (§8).
- `GET /plugins/updates?refresh=` → `{ checkedAt, updates: [{ id, name, current, pinned, update }], errors: [{ id, message }] }`, where `update` is `{ latest, tag, name, notes, url, publishedAt, prerelease, kind: patch | minor | major | prerelease | null }`.
- `POST /plugins/updates` `{ force? }` ("update all": every update that is not pinned) → `{ results: [{ id, ok, version?, error?: { code, message } }], ...updates }`.
- `GET /plugins/:id/versions?refresh=` → `{ id, repository, installAllowed, installed: { version, tag }, releases, previous: [{ version, savedAt, source, tag }] }`.
- `POST /plugins/:id/update` `{ version?, force? }` and `POST /plugins/:id/rollback` `{ version, force? }` → plugin view. A rollback pins the plugin.
- `PATCH /plugins/:id` `{ enabled?, pinned?, force? }`, `PUT /plugins/:id/settings` `{ values, force? }` (then restarts the plugin), `POST /plugins/:id/restart` `{ force? }` (or `?force=`) → plugin view. A `file` setting takes `{ content }` (text, at most its `maxBytes`), `null` clears a secret or file.
- `POST /plugins/:id/actions/:actionId` `{ inputs?, step? }` → `{ ok, message, next }` (two minutes at most); the plugin's health is checked again before it answers, so the reloaded plugin view shows what the action changed. An action in the plugin view lists its `inputs` (`{ key, type, label, description, default, options, placeholder, required }`; types as settings without `file`; a secret's default is never sent). `inputs` must name only those fields, give every `required` one a value and match each type, else 400 `INVALID_INPUT`; missing optional fields take their default. `next` is null or `{ step, message, inputs }`: the action asks for more (a two-step code), and the app sends those fields with `step`. The plugin's `context` for that follow-up stays on the server, under a one-time `step` (ten minutes, twenty per plugin, 16 KB); an unknown, used or expired step is 409 `CONFLICT` with `details.reason: "STEP_EXPIRED"`. Older apps send no body and run plain actions as before.
- `DELETE /plugins/:id?force=` → `{ removed: true }`. Only installed plugins; a removed override brings the bundled plugin back.

A change that would stop a plugin's process (install over it, update, rollback, "update all", saving its settings, turning it off, a restart, a removal) first waits up to 15 s for its calls in flight (search, preview, an action); while runs download through it, or when calls are still in flight after that, it answers 409 `PLUGIN_BUSY` with `details.runs: [{ id, workflowName }]` and changes nothing. The same request with `force` goes ahead and stops those downloads. Automatic changes never force: a reload by the folder watcher waits until the downloads end, and auto-update skips a busy plugin until the next check. An install whose plugin id is already taken by another source answers 409 `CONFLICT` with `details.id` unless `replace`.

### 5.7 Errors

Every error is `{ "error": { "code", "message", "details"? } }` (`src/http/errors.ts`). Codes: `INVALID_INPUT`, `UNAUTHORIZED`, `FORBIDDEN`, `NOT_FOUND`, `CONFLICT`, `MODULE_DISABLED`, `READ_ONLY`, `PROVIDER_UNAVAILABLE`, `SERVICE_UNAVAILABLE`, `SHELL_STEPS_DISABLED`, `TAGS_UNAVAILABLE`, `UPSTREAM_ERROR`, `RANGE_NOT_SATISFIABLE`, `TIMEOUT`, `RATE_LIMITED` (GitHub; `details.resetAt`), `PAYLOAD_TOO_LARGE`, `INCOMPATIBLE_PLUGIN`, `INTEGRITY_MISMATCH`, `PLUGIN_BUSY`, `INSTALL_DISABLED`, `INVALID_WORKFLOW` (422; `details.line`, `details.column`), `WORKFLOW_ID_TAKEN` (409; `details.id`, `details.file`), `WORKFLOW_BUSY` (409; `details.runs`), `SHUTTING_DOWN` (a reload or stop is in progress) and `INTERNAL`. Clients translate the codes a person can act on and show the server's message otherwise.

The answers the clients decode are pinned by `companion-server/test/contract.test.ts`: each live answer must keep the shape of its fixture in `packages/core/src/companion/fixtures/`, which the core's tests decode with the shared schemas. After a deliberate API change, rewrite them with `UPDATE_CONTRACT_FIXTURES=1 bun test test/contract.test.ts` (add `-t "<test name>"` to rewrite only one group, such as `admin workflows`), format them with `npx biome check --write packages/core/src/companion/fixtures`, and update the core's schemas.

### 5.8 Add to library (`src/catalog/acquisitions.ts`)

An **acquisition** takes one item of a source to a finished library song in one request: it picks the workflow, runs it, imports the files, waits for the scan and finds the songs. It is on when discovery and workflows are on and `MUSIC_DIR` is set and not read-only; otherwise its routes answer 409 `MODULE_DISABLED`. A Navidrome account is optional: without one the server stops at the import, and the clients find the songs (below).

| Route | Meaning |
|---|---|
| `POST /v1/acquisitions` | `{ provider, externalId, type, fallback? }`; starts it, or returns the one that exists |
| `GET /v1/acquisitions?active=1&limit=` | `{ acquisitions }`, newest first; `active=1` leaves out finished ones and those that need attention |
| `GET /v1/acquisitions/:id` | One |
| `POST /v1/acquisitions/:id/retry` | Continues a failed one; one whose files are imported only repeats the indexing |
| `POST /v1/acquisitions/:id/songs` | `{ songs: [{ id, title, artist?, album?, durationSec?, sizeBytes?, suffix? }] }`, up to 1000: library songs a client found by `pendingTitles` |
| `DELETE /v1/acquisitions/:id` | Cancels it; never deletes an imported file |

`type` is `track`, `album` or `playlist`. Requests are idempotent by provider, external ID and type, so two devices give one download. The server keeps the items it returned from searches, feeds and pages for 30 days (`items.ts`) and takes the source URL from there, never from the request; `fallback` (title, artist, album, durationSec) serves an item it has forgotten. A song that was played, and its album, stay a year: clients keep Discovery songs in their play history, and `/v1/discovery/artwork` answers from the remembered cover URL when the plugin no longer knows one.

| State | Meaning |
|---|---|
| `queued`, `downloading` | A run exists; `progress` is the whole run's, 0 to 100 |
| `importing`, `indexing` | Files move into `MUSIC_DIR`; then the scan and the match |
| `ready` | `librarySongIds` is filled; without a Navidrome account the files are imported, and `pendingTitles` lists the titles whose songs are still to be found |
| `needs_attention` | The run waits for a person's review; `runId` names it |
| `failed` | `error` has `code` and `message`; it can be retried |
| `cancelled` | A person stopped it |

- **A track the library has** is `ready` at once, with no run.
- **Workflow**: the first of the item's `downloadWorkflowIds` whose required inputs are known from the item or have defaults (`NO_WORKFLOW` otherwise).
- **Import**: a run in `awaiting_review` is committed with `onDuplicate: skip` when every file has a title and an artist and a `track` gave exactly one file. Otherwise it needs attention, and goes on by itself once a person commits the run. No file at all is `NO_FILES`; a run whose files expired is `EXPIRED`; a failed one `RUN_FAILED`.
- **Indexing**: after the scan each file is looked up by its title through `search3` and matched by its tags, then by a unique size and suffix. After five minutes without a match it fails with `INDEX_TIMEOUT`.
- **Without a Navidrome account** there is no scan and no index: `indexing` becomes `ready` at once. A client signed in to Navidrome searches for each of `pendingTitles`, starts a scan when some are missing (which Navidrome may allow administrators only; its own schedule then finds the files), and offers what it finds; the server picks by the same rules as above, so every device gets the answer. No Subsonic credentials reach the server. A song named this way counts as in the library while its file exists; songs the server did not import itself are unknown to it, so results are not marked `inLibrary` for them and adding one downloads it again.
- **Restart**: a run the stop or a crash interrupted is retried once; other states go on from `companion.db`. Finished acquisitions are kept 30 days, a `ready` album or playlist without end, as it marks the item `inLibrary`.
- **Deleted songs**: a `ready` one with a file that is gone, or of a playlist whose list has since got songs the library lacks, is left out of the list and starts anew when it is requested. The import then skips the files that are still there.

---

## 6. Docker & Deployment Layout

- **Base Image**: `oven/bun:1.3.13-slim` (Debian glibc, avoiding Alpine musl issues with `yt-dlp`/`ffmpeg`), with `tini` as PID 1. The image copies `src/`, `presets/`, `scripts/` and the bundled `plugins/` (yt-dlp, ytmusic and the template).
- **Build Targets** (`companion-server/Dockerfile`):
  - `lite`: Pure Bun runtime (plugins and external services). The yt-dlp plugin still downloads its own yt-dlp, so search and previews work; downloads need `ffmpeg`.
  - `full`: Adds `ffmpeg` and Python 3 in `/opt/venv` with `mutagen`. Neither image ships yt-dlp: the plugin keeps its own in `/data` (§8).
- **Health check**: `HEALTHCHECK` fetches `/health` every 30 s (5 s timeout, 10 s start period). Compose sets `restart: unless-stopped`: a reload that fails on bad settings from the app exits on purpose so the error shows at startup, and the restart policy brings the server back.
- **Volumes** — a single data directory, no separate staging volume:
  - `/data` (`DATA_DIR`, bind-mounted from the host): `companion.db`, `config.toml`, `settings.json` (saved from the app), `token`, `workflows/*.yml` (by hand or from the apps), `plugins/` (installed or dropped in by hand), `plugin-sources.json` (where each came from), `plugin-data/<id>/` (yt-dlp's downloaded builds in `plugin-data/yt-dlp/yt-dlp/`, so `/data` must not be mounted `noexec`), `plugin-settings/` (values, and files such as yt-dlp's `cookies.txt`), `plugin-versions/<id>/` (replaced versions for rollback), `plugin-journal/` (plugin changes in progress, §8), and the staged `runs/`.
  - `/music` (`MUSIC_DIR`): the shared Navidrome library (optional; without it the library module and commits are off).
  - Commits from `/data/runs` into `/music` fall back to copy + atomic rename when they are on different volumes.
- **Outside Docker**, `DATA_DIR` defaults to `~/.aonsoku-companion`, created on start.
- **Permissions**: the entrypoint creates a user for `PUID` / `PGID` (default 1000), chowns only `/data`, and runs the server through `gosu`, so files written to `/music` match Navidrome's UID/GID.
- **Compose Profiles**: `docker-compose.companion.yml` exposes `companion` (full) and `companion-lite`. Heavy tools run as sibling containers and are declared as `external` services in `config.toml`.

## 7. Configuration

`${DATA_DIR}/config.toml` (see `companion-server/config.example.toml`), overlaid by `${DATA_DIR}/settings.json`, which the apps write through `PATCH /v1/admin/settings` (same shape, mode 0600, a broken file is ignored). Precedence: environment variable, then `settings.json`, then `config.toml`, then the default; a value an environment variable sets is locked in the apps. Environment variables: `PORT` (4545), `HOST`, `DATA_DIR`, `MUSIC_DIR`, `COMPANION_TOKEN` (comma-separated), `ALLOWED_IDENTITY_ORIGINS`, `CORS_ORIGINS`, `TRUST_PROXY`, `NAVIDROME_URL` / `NAVIDROME_USERNAME` / `NAVIDROME_PASSWORD`, `ALLOW_SHELL_STEPS`, `LIBRARY_READ_ONLY`, `MODULE_DISCOVERY` / `MODULE_WORKFLOW` / `MODULE_LIBRARY`, `ALLOW_PLUGIN_INSTALL` (default on; off refuses uploads, GitHub installs, updates and rollbacks with 403 `INSTALL_DISABLED`, and auto-update stops), `GITHUB_TOKEN` (raises GitHub's rate limit and allows private plugin repositories; only ever sent to `api.github.com`), `PYTHON_BIN`, `FFMPEG_BIN`, `FFPROBE_BIN`, `LOG_LEVEL`. `YTDLP_BIN` and `YTDLP_ARGS` belong to the yt-dlp plugin, which asks for them in its manifest: `YTDLP_BIN` pins the yt-dlp it runs (a path, or `yt-dlp` for the one on `PATH`) and turns off its own downloads and updates. `[providers.plugins]` holds `allow_install`, `call_timeout_ms`, `download_timeout_ms`, `github_token` and `auto_update` (`off`, `patch` or `minor`: which updates install themselves; checks run a minute after start and every six hours). The old `[providers.yt-dlp]` table and `cookies/` folder are gone: yt-dlp's settings, its cookies file among them, are plugin settings. Managed services are `[[services]]` tables (`id`, `name`, `type`, `url`, `health_url`, `command`, `startup`, `max_concurrent_jobs`, `idle_ttl_seconds`, `warmup_timeout_seconds`, `health_interval_seconds`). A `process` service that keeps exiting is restarted with exponential backoff (1 s → 60 s) and marked `failed` after five attempts; the next job that needs it tries again.

## 8. Providers & Plugins

No provider is built in: every provider is a plugin. `yt-dlp` is a bundled plugin (`companion-server/plugins/yt-dlp/`: `ytsearch` or a direct URL for search, `-J` for previews, cached for `discovery.preview_cache_seconds`, `-x --embed-metadata --embed-thumbnail` downloads; settings `cookies` (file), `proxy` (secret), `sponsorblock`, `auto_update` and `channel`; actions `check_sign_in`, `update_yt_dlp` and `reinstall_yt_dlp`; health turns `degraded` when yt-dlp's dated version is over 90 days old, and YouTube's vague "The page needs to be reloaded" error, which means yt-dlp could no longer solve the player's JS challenges, gets an update hint and an update check within five minutes) and the reference example; `src/protocol.ts` there is a dependency-free runtime authors can copy.

- **Preview streams.** A stream YouTube hands out answers 403 until its `available_at`, about five seconds later, so the yt-dlp plugin answers `preview` only then (at most 15 s); calls for the same item meanwhile share one resolution.
- **ytmusic** (`companion-server/plugins/ytmusic/`) is a bundled plugin that finds music, without an account or as the listener's, and has `mediaFrom: "yt-dlp"`: feeds `for-you` (the home page, four pages deep) and `new-releases`, search, album, artist and playlist pages, and stations; settings `cookies` (file), `region`, `language` and `proxy` (http only). The feeds and the list of stations, which are what Explore shows, need a sign-in that works (`asListener`): without one they answer with an error that says why, never with YouTube's public recommendations, while search, pages and radios go on without an account. With `cookies` (`src/account.ts`), pages and radios are asked for as the account; searches, charts and lengths never are, so searches stay out of its history. YouTube answers dead cookies with the public page, not an error, so the client reads `logged_in` from each answer and health turns `degraded`; a 401 or 403 falls back to the public page and leaves the account out for ten minutes. The cookies go only to music.youtube.com; While its own `cookies` are empty it uses the yt-dlp plugin's (`sharedWith`, below), read again whenever the file changes, as yt-dlp saves renewed cookies there. `src/client.ts` calls the web app's undocumented API, `src/parse.ts` reads its layouts by their links and never by their (translated) words, `src/radio.ts` keeps the songs of a radio page the server has not taken yet. Shelves leave lengths out, which library matching needs, so tracks get theirs from one `get_queue` call per 50. An album's tracks come from its playlist, not its page, which links music videos (other recordings at times). Station ids are `artist:<id>` (listed, from the charts), `song:<id>` and `playlist:<id>`. Its health is the last call's outcome and asks nothing itself; tests turn the plugin off, as they use no network.
- **yt-dlp itself** (`plugins/yt-dlp/src/binary.ts`). Unless `YTDLP_BIN` is set, the plugin downloads yt-dlp's standalone one-folder build for the host (`yt-dlp_macos.zip`; `yt-dlp_linux.zip` / `_aarch64` / `_armv7l`, or `yt-dlp_musllinux*.zip` on musl; `yt-dlp_win.zip` / `_win_arm64` / `_win_x86`) from `yt-dlp/yt-dlp` (`channel: stable`) or `yt-dlp/yt-dlp-nightly-builds` (`nightly`). One-folder builds start in about 0.15 s where the one-file builds unpack themselves on every call (about 5 s on macOS). The newest tag comes from github.com's `releases/latest` redirect, not the REST API (no rate limit); the archive must match the release's `SHA2-256SUMS`, is unpacked with no links, `..` or absolute names, and must answer `--version` before `plugin-data/yt-dlp/yt-dlp/state.json` points at its new folder. Older folders are removed once no yt-dlp runs from them. The first install starts when the plugin starts; until it is done searches and previews fail with its progress, downloads wait for it, and a yt-dlp on `PATH` is used meanwhile if there is one. Every health check (five minutes) also checks for a release when the last check is six hours old (five minutes after a failure) and installs it if `auto_update` is on, otherwise health shows "… available". Changing `channel` installs that channel's newest build. GitHub is reached through the `proxy` setting when it is `http(s)://` (fetch has no SOCKS). The managed build gets `--js-runtimes bun:<the plugin's Bun>` unless `YTDLP_ARGS` names a runtime. Health shows the version and its source (`(YTDLP_BIN)`, `(PATH)`, `(nightly)`); the actions wait up to 100 s and then let a slow download finish in the background.

- **Sources.** Bundled plugins ship in `companion-server/plugins/`; installed ones live in `${DATA_DIR}/plugins/<id>/` and replace a bundled plugin with the same id (`overridesBundled`; removing the override brings the bundled one back with the same settings). An installed plugin is `github`, `upload` or `manual` (a folder dropped in by hand), recorded with its tag, asset, sha256 and pin in `${DATA_DIR}/plugin-sources.json`, outside the folder an update replaces. A `manual` entry may also be a link to a folder elsewhere (a plugin under development): it runs from the folder it points at and reloads when that folder's `plugin.json` changes, but it is `linked` (`removable: false`), and remove, install over it, update and rollback answer 409 `CONFLICT`, so the server never moves or deletes the linked folder; a broken link is listed in `errors`. Disabled plugins are listed but never started.
- **Manifest** (`plugin.json`, JSON schema in `companion-server/plugin.schema.json`):

  ```json
  {
    "$schema": "https://raw.githubusercontent.com/realtvop/aonsoku-reborn/main/companion-server/plugin.schema.json",
    "id": "example",
    "name": "Example Music",
    "version": "1.2.0",
    "description": "…",
    "homepage": "https://…",
    "repository": "owner/example-plugin",
    "engines": { "companion": ">=0.2.0" },
    "protocolVersion": 1,
    "command": ["bun", "src/main.ts"],
    "capabilities": {
      "search": true,
      "instantPreview": true,
      "download": true,
      "lookup": ["album", "artist", "playlist"],
      "feeds": ["for-you", "new-releases", "x-picks"],
      "stations": true
    },
    "requiresServices": ["example-session"],
    "recommendedWorkflowId": "example-lossless",
    "icon": "icon.png",
    "callTimeoutMs": 20000,
    "env": ["MY_TOOL_BIN"],
    "settings": [{ "key": "region", "type": "select", "label": "Region", "options": ["us", "jp"], "default": "us" }],
    "actions": [
      { "id": "check_sign_in", "label": "Check sign-in" },
      {
        "id": "sign_in",
        "label": "Sign in",
        "inputs": [
          { "key": "username", "type": "string", "label": "Username", "required": true },
          { "key": "password", "type": "secret", "label": "Password", "required": true }
        ]
      }
    ]
  }
  ```

  `mediaFrom` is for a plugin that only finds music: the id of another plugin that plays and downloads its items, so both must use the same external ids and source URLs. The server then sends `preview` there and takes `supportsInstantPreview` from it, offers the workflows whose steps are `provider/<mediaFrom>` (never the ones that ask for a source), looks imports up under it, and leaves out of a search what both found, keeping the finder's result. While that plugin is off or missing nothing plays and the finder is `degraded` with the reason; a `mediaFrom` plugin that names another itself counts as missing.

  `icon` is optional: a square PNG inside the plugin's folder, 128 to 512 px and at most 256 KiB. Clients show it on the covers of the plugin's songs. One that is missing or invalid is logged and never stops the plugin. Items may carry `isrc`, which makes matching with the library exact.

  Setting types: `string`, `text`, `number`, `boolean`, `select`, `secret` and `file` (text content up to `maxBytes`, at most 8 MiB, delivered to the plugin as a file path). A setting's `sharedWith` names plugins that get its value for their own setting of the same key and type while that one is empty; only the owner's manifest can offer it, and saving it restarts them too. A folder whose `engines.companion` range or `protocolVersion` the server does not satisfy is skipped and listed in `errors`; installing or rolling back to such a version is refused with 422 `INCOMPATIBLE_PLUGIN`. `env` names host variables passed through to the plugin. `capabilities.lookup` lists the kinds the plugin has pages for; `capabilities.feeds` its feeds, standard (`for-you`, `new-releases`) or its own `x-<id>` (lower-case letters, digits and dashes), at most 16; other values are dropped, `charts` of older plugins among them. `capabilities.stations` (a boolean) turns on `stations` and `stationNext`, and `capabilities.identify` `identify`. Action `inputs` (at most 16) are fields the app asks for before it runs the action; they are never stored.
- **GitHub installs and versions** (`src/admin/github.ts`, `src/admin/plugins.ts`). A release's `.tar.gz`/`.tgz` asset is preferred (one named after the plugin first), else GitHub's source tarball; `plugin.json` may sit at the archive root, in its single top-level folder, or below `subdir` for monorepos. Downloads follow redirects only to GitHub's HTTPS hosts, stop past 100 MB, and are checked against GitHub's asset digest or a `.sha256` / `SHA256SUMS` file when one exists (`INTEGRITY_MISMATCH` otherwise installs nothing). Archives are unpacked into a hidden staging folder with no links, `..` or absolute names, at most 5,000 files and 256 MB, and checked before anything changes. The running folder is then moved to `${DATA_DIR}/plugin-versions/<id>/` (the last two versions are kept, one copy per version number; a kept folder never overwrites another before the change is done) and the new one moved in. The new version starts next to the running one and only becomes current once it answers `health`; the replaced version then finishes its calls in flight before it stops (with `force`, at once). If it does not start while an earlier version runs, that version keeps running and its folder, kept versions and `plugin-sources.json` entry are put back (502 `UPSTREAM_ERROR`, `details.reason: "START_FAILED"`); a first install that does not start stays installed with a warning.
- **Unfinished changes** (`src/admin/plugins.ts`, `PluginJournal`). Before an install, update, rollback or removal moves anything, it writes (and flushes) `${DATA_DIR}/plugin-journal/<id>.json`, removed once the change is done. When a step fails (a full disk) the journal is applied at once; when the server stops half-way it is applied at the next start, before the plugins load. An install, update or rollback is undone: the folder that was active, the kept versions (a rollback's version goes back among them) and the source record are as before. A removal whose folder already moved away is finished. Each step checks what is on disk, so applying a journal again after it stopped half-way is safe; one that cannot be applied yet is logged, retried before the next change to that plugin (which answers 500 `INTERNAL` until it succeeds) and at the next start. Startup also clears the hidden `.install-*`, `.download-*` and `.removed-*` entries stopped changes left in `plugins/`. Release lists are cached for an hour and revalidated with `If-None-Match`. Updates compare semver tags (`patch`, `minor`, `major`, `prerelease`); a pinned plugin is never updated by "update all" or `auto_update`, and a rollback pins it.
- **Busy plugins.** See §5.6: no change from the app stops a plugin that downloads for runs unless forced (`PLUGIN_BUSY`), and short calls are waited for first.
- **Rescan and watch.** The registry watches `${DATA_DIR}/plugins` and each installed plugin's folder, so a folder dropped in appears within seconds, and an edited manifest or a folder replaced at the same path reloads, even when `plugin.json` is unchanged (a plugin is recognised by its folder and `plugin.json` on disk, not only by the manifest's text); `POST /v1/admin/plugins/rescan` does the same where the filesystem cannot be watched. Only plugins whose folder changed reload, and like a managed update the new version starts next to the running one and takes over once it answers. A replacement that does not start, or whose `plugin.json` no longer loads, leaves the previous version running and is listed in `errors` as `Reload failed: <reason>. <name> <version> is still running`; the watcher does not try that folder again until it changes, a rescan from the app does. A plugin downloading for runs reloads (or unloads) once they end.
- **Template and scripts** (run from `companion-server/`): `bun run plugin:new <id> [--dir <folder>]` copies `plugins/_template` (into the running server's plugins folder unless `--dir` is given); `bun run plugin:pack <dir> [--out <folder>]` writes `<id>-<version>.tar.gz` with `plugin.json` at its root and its sha256 in `SHA256SUMS`; `bun run plugin:run <dir> <method> [params-json] [--settings <json>]` starts a plugin, sends `initialize` and one call, and prints what it answers.

- The plugin runs as its own process (cwd = its folder, env `AONSOKU_PLUGIN_ID`, `AONSOKU_PLUGIN_DATA_DIR` (`${DATA_DIR}/plugin-data/<id>`), the variables its manifest names in `env`, no server secrets) and speaks newline-delimited JSON over stdio. Requests `{ "id", "method", "params" }`, replies `{ "id", "result" }` or `{ "id", "error": { "code", "message" } }`. Methods: `initialize { protocolVersion, dataDir, settings }` (no reply needed; settings changes restart the plugin), `health` → `{ status, message }`, `action { action, inputs, context, services }` → `{ ok, message, next? }` (`inputs` holds the checked values of the action's fields, or of the last `next.inputs`; `next: { message, inputs, context }` asks the app for more, and `context`, null on a first call, comes back with them), `search { query, type, limit, services }` → `{ items: [...] }`, `preview { externalId, services }` / `artwork { … }` → `{ url, headers?, mimeType? }` or `{ path }`, `download { params, workDir, services }` → `{ files: [{ path, metadata?, externalId?, sourceUrl?, artworkUrl?, isrc? }] }`, `feed { feed, cursor, limit, services }` → `{ title?, sections: [{ id, title, subtitle?, layout?, items, more? }], nextCursor? }` (`cursor` null for the first page; `more` is the cursor of the section's See all; items as `search` items plus `type`, `artistId`, `albumId`, `releaseDate`, `trackCount`, `trackNumber`, `discNumber` and `description`, at most 30 sections of 200), `lookup { kind, externalId, services }` → `{ item, sections }` (an artist's sections may have a `role`), `identify { isrcs, services }` → `{ songs: [{ isrc, externalId, durationSec?, artistIds?, albumId?, albumTitle?, albumTrackCount? }] }` (at most 50 codes; every release of each, all credited artists in order; an error, not an empty answer, when the source did not reply; where the ids of one artist or album differ, such as by region, these may be ids of their own that `lookup` takes too, and an item names it in `canonicalId`, a track its album's in `canonicalAlbumId`), `stations { services }` → `{ stations: [item] }`, `stationNext { stationId, session, history, feedback, limit, services }` → `{ tracks: [item], session }` (`session` is the plugin's own state, at most 8 KiB, null on the first call; `history` the ids already played or offered, newest last), the notification `cancel { callId }`, and `ping` (a liveness check after a call timed out; a plugin needs no handler, since the error reply for an unknown method answers it). At any time the plugin may send `{ "method": "status", "params": { status, message } }` when its health changes between checks (the yt-dlp plugin does when an install or update ends). During a call the plugin may send `{ "method": "log", "params": { callId, stream, line } }` and `{ "method": "progress", "params": { callId, progress } }`. Stderr goes to the server log.
- Fault isolation: a manifest error skips that plugin only and is listed in `errors` (the apps show it); ids clashing with each other are rejected; lines that are not JSON are ignored; a call times out (`callTimeoutMs`, downloads `providers.plugins.download_timeout_ms`, `health` 30 s), is logged and gets a `cancel`, and the server then sends `ping`: any reply, the error for an unknown method included, keeps the process (and its other calls, such as a download) running, and only one that stays silent for 30 s is killed; an exit fails the pending calls, counts as one failure however many calls it cut off, and the next call restarts the process; three consecutive failures open a circuit for 60 s (`status: "unavailable"`) that refuses calls but leaves the process alone. A clean error reply does not count as a failure, and neither does a restart from the apps. Discovery fans out with a per-provider timeout and reports failures in `providerErrors` without failing the search.


## 9. Web & Electron Client

The Companion UI is in the shared React app (`src/`), so Web and Electron get it together. iOS and macOS have their own (§10); Android has Discover only (§10).

- **Download from Discovery.** The run form opens with the result's matching workflows, ordered by the server. It prefills `url`, `external_id` and `media_type` where declared, and locks a dynamic `provider` to the result's source. A run started from Runs can select any provider supplied by the workflow's input schema.
- **Connection**: `src/store/companion.store.ts` keeps the base URL and token, persisted through `createNativeStorage` (`companion_store`), so Electron keeps them in the main process preference store rather than `localStorage`. The Companion token is the Companion's own; Subsonic credentials never go to the Companion. Discovery's Settings page (`ROUTES.COMPANION.SETTINGS`, `/companion/settings`; components in `src/app/components/companion/settings/`) manages it. Without a server it is only the connection form. With one it has pages: General (status and version, modules, providers, managed services with warm-up), Connection (address and token, test, disconnect, a warning when an HTTPS page would load an `http://` server), Server settings, Workflows with one editor page per workflow file, Plugins (installs and updates) and one page per installed plugin, listed under Plugins. On a plugin page an action with `inputs` opens a dialog (`plugin-action-dialog.tsx`) that asks for them, runs it, and keeps asking while the answer carries `next` (a two-step code); a failed answer keeps the dialog open with the plugin's message, and the values are dropped when it closes. Every plugin change that stops the plugin (install over it, update, rollback, turning it off, saving its settings, restart, removal) goes through `usePluginBusyGuard` (`plugin-busy.tsx`): on `PLUGIN_BUSY` it names the runs whose downloads would stop and asks before retrying with `force`. The workflow editor (`workflow-page.tsx`) has a form mode (`workflow-form.tsx`, over the file's `document`; unknown keys survive) and a YAML mode, converts between them through `POST /v1/admin/workflows/validate`, checks as the user types, and saves `{ yaml }` (or `{ document }` once the form changed it); presets open read-only with Duplicate and Customize, New starts an unsaved draft, `WORKFLOW_BUSY` asks before retrying with `force`, and leaving with unsaved changes asks first. From `md` up a navigation sits on the left and the page fills the rest; phones list the pages and open one with a back control. The page lives in `useCompanionSettingsStore` (`src/store/companion-settings.store.ts`), not in the route, because `KeepAliveOutlet` caches the tab by its route. While the server cannot be reached or rejects the token only General and Connection open, and the ways in from elsewhere land on Connection (`landOnCompanionSettings`); a plugin page that loses its plugin falls back to Plugins. App settings keep a single **Companion Server** entry that only links there (the dialog closes and navigates; the phone list navigates), with the plugin update count: it is how a device without a server connects a first time. An old `/mobile/settings?page=companion` link is redirected there by the route's loader.
- **API**: the web client is a thin layer over `@aonsoku/core/companion-shared` (see `unified-core.md`, Companion domain): request builders (`companionApi`), schemas that decode every answer, error mapping and run and plugin helpers. `src/companion/client.ts` adds the saved connection (`companionFetch`, `Authorization: Bearer`); `companionMediaUrl()` adds `?token=` for `<audio>`, `<img>` and `EventSource` URLs, and only to the Companion's own origin (provider artwork stays untouched). Those URLs are built only when an element loads them (the Companion pages, and the player and cover loader for a preview song, below), and never reach the main queue, persisted state, coordination snapshots, system media surfaces or logs (logged media URLs go through `redactMediaUrl`). `src/companion/types.ts` keeps the web's type names as aliases; `src/companion/errors.ts` turns error codes into translated messages a person can act on (rate limits with their reset time, busy plugins, read-only folders, timeouts). Queries live in `src/queries/companion.ts`; every key starts with `["companion", url, token]`, so changing the server drops the old data. Run lists poll quickly while a run is active, and the run page follows `GET /v1/runs/:runId/events` (`src/app/hooks/use-companion-run-events.ts`), which refreshes the run query and keeps the last 2000 log lines in memory.
- **Explore**: what Discovery opens with. With an empty search field it is the landing page; the type and provider chips of a search show once the field has text (`ExploreLanding` in `src/app/components/companion/explore.tsx`, `useCompanionExplore`, kept 15 minutes, so clearing the field shows it again at once): one tab at a time (For You with the plugins' own `x-` feeds, New Releases, Stations; only the ones a provider can fill), each provider's part together under its icon and name, or one provider's alone. `packages/core/src/companion/explore.ts` holds these rules, which iOS and Android repeat, and leaves out the `charts` of older servers. A provider shows six sections of a tab until See more, and the tab and provider chosen last are kept on the device (`companion-explore.store.ts`). A `shelf` is shown as a sideways row of the library's cards, a `grid` as cards, a `list` or `chart` as the library's song table (charts numbered), each with See all when it has `more`. Without a provider that has feeds it shows the search hint. See all (`ROUTES.COMPANION.FEED`, `/companion/feed/:provider/:feed/:cursor`, `feed.tsx`) loads page after page and appends items to the sections with the same id.
- **Source albums, artists and playlists** (`ROUTES.COMPANION.ITEM`, `/companion/item/:provider/:kind/:externalId`, `item.tsx`) are ordinary detail pages, not a part of Discovery: no Discovery title, no highlighted sidebar entry, and back goes to the page they were opened from, search included. They use the library's own pieces: `ImageHeader` with the source's icon on the cover (`coverBadge`), Play and Shuffle, and the song table or the phone's song list (`SourceSongList`). What a source adds is Add to library beside Play, and "Add with options" and "Open in <source>" in the menus. `useSourceSongs()` (`src/app/hooks/use-source-songs.ts`) turns the results into songs: one with a `librarySongId` becomes the library's song (from the local library, else `getSong`; the titles must agree, since the server's Navidrome may be another one) and plays its own file with the library's menu; the others are previews. A result the source cannot play is listed, skipped by Play and answered with a toast. The table and menu components branch to `source-track.tsx` for preview IDs through `SourceTracksContext`.
- **The library's pages, completed** (`GET /v1/discovery/library/:kind/:id`, §5.3; `useCompanionLibraryPage`): an artist's or album's page of the library shows at once from the library alone, and the source's part joins it when it arrives. Without one (the switch is off, offline, an ID the server does not recognize, an error) the page is exactly the library's, and says nothing about it. The rules are the core's (`packages/core/src/companion/library-page.ts`). On the artist page (`artist.tsx`) the source's top songs take the chart, and albums, singles & EPs and live albums become shelves (`library-album-shelf.tsx`) where each release is there once: the library's with its own name and cover, and "3/12" when it lacks songs; the source's with its icon and Add to library. The counts in the header stay the library's, and its Latest Release goes when the source has a newer one. On the album page `useCompletedAlbum()` puts the missing songs in track order (null for a complete album, whose page does not change), Play and Shuffle take all of them, and `CompleteAlbumButton` adds the missing ones only. A song that the library has on another album counts as owned. Names of the library's items are always the library's; here the titles need not agree as they must in a source's own lists, since a source may write them in another language. A source's own page of an artist or album with a `libraryId` leaves for the library's page (`useLibraryPage` in `item.tsx`), once this device's library is seen to have that ID. Lists of the library's artists, albums and songs never hold a source's. Discovery's Settings has the switch and, with several sources that can, the preferred one (`completesLibrary`, `librarySource` in `companion_store`); the switch is this device's and does not stop the server from recognizing the library.
- **Add to library**: the UI never calls this a download, which is the word for library songs kept on this device. `AddToLibraryButton` (`add-button.tsx`) is on Discovery's rows and the source pages, and `AddPreviewMenuItem` in the player's and the queue's menus for a preview: a plus, a progress ring (a press offers to stop), a check, a warning that opens the run, or a retry. The workflow form is behind "Add with options" in lists of results only: the player's songs know their source and ID but not the link that a workflow may need, while the server remembers it for Add to library. Where the server cannot add (`useCanAcquire()` is false) the plus is dimmed and a press says why, from `modules.acquisition.reason` or for an older server that has none (`pressAdd()`). `src/companion/acquisitions.ts` sends the requests and writes each answer into the one list query (`useCompanionAcquisitions`), which polls every 2 seconds only while one is active. `findAddedSongs()` runs the core's search for `pendingTitles` (§5.8) when there are any and every five minutes until there are none. `CompanionAcquisitionObserver` syncs the library and refreshes the searches when one arrives, and shows a toast for one started on this device that failed or needs review.
- **Search**: the search page and the command menu show outside songs in a **More sources** group (`useOutsideSongs`, `outside-songs.tsx`: tracks, 8 results, those with a `librarySongId` left out). It is a query of its own, so library results never wait for it, and nothing is sent offline or without a server. See all hands the words to Discovery through `requestDiscoverSearch()`, since Discovery stays mounted.
- **No favorites before the library**: only a song of the library can be a favorite. Every place with a heart shows Add to library for a preview that names a source's item: song rows, the player bar, the full player (`PreviewHeartSlot`, `preview-heart-slot.tsx`) and the mini player, whose window gets the state in its broadcasts (`MiniPlayerState.add`) and sends `addCurrentSong` back. Once the song is `ready` and this device's library has it under an agreeing title, the slot shows that copy's heart. `starCurrentSong()` ignores previews, whoever calls it. Previews of run and music folder files show neither.
- **Source icon**: `CompanionPreviewBadge` (and `SourceBadge` for a result) draws the source's icon in its own colors at the cover's bottom-right corner: in the player and queue, song tables and lists, cards, and the header of a source's page. `companionPreviewProvider()` reads the provider from the preview's path and `companionProviderIconId()` gives the icon's cover ID, `companion-preview:/v1/discovery/providers/<id>/icon`, loaded like any preview cover. The Discovery symbol shows while it loads and when the source is unknown or has no icon. The full player's opening animation skips images marked `data-source-icon`.
- **Stations**: on Explore's landing, a Stations shelf (`useCompanionStations`) comes last when a provider has `stations`. `startCompanionStation` fetches the first tracks and plays them like any previews; `CompanionStationObserver` (`followCompanionStation`) then watches the current song: when three or fewer station songs are left after it, it fetches the next page with what was played (and, for a song left within 30 seconds or half its length, `skip` feedback) and appends the previews with `appendToContextQueue`. Playing anything else ends the station; two empty refills in a row stop the refills. The station lives in memory only.
- **Pages**: `ROUTES.COMPANION` has Discover (`/companion`), Runs (`/companion/runs`), the run detail (`/companion/runs/:runId`), Files (`/companion/files`) and Settings (`/companion/settings`), all in `src/app/pages/companion/`. Discovery (`CompanionDiscoverShell`) only browses and searches; Runs, Files and Settings are pages below it, opened from the links at its top right (Runs and Files where the server has the module, Settings always, with the plugin update count). `useCompanionGate()` (`gate.tsx`) gives the notice for "not configured", "unreachable or unauthorized" and "module disabled"; Settings is never gated. `preload.ts` holds the lazy pages, loaded ahead once Discovery opens. The services list on it polls only while the page is shown (`useKeepAliveActive()`). The pages keep their state (search, folder path) in components and never read the live location, because `KeepAliveOutlet` caches them; the feed and item pages take their route params and key their content by them. `companion-run` is in the outlet's `exclude`, so leaving the page closes its SSE stream. The sidebar, mini sidebar and command menu (`useMainMenuItems()` in `src/app/layout/sidebar-items.ts`) and the phone Library page show the section, named **Discovery** in the UI (`sidebar.companion`, `companion.title`), only when a server is configured.
- **Run notifications**: runs started or retried on this device are kept in memory (`src/companion/watched-runs.ts`, with the server they run on). `CompanionRunObserver` (`src/app/observers/`) polls each one through the run page's own query key and shows a toast with an Open/Review button when it needs review, finishes or fails, unless the user is on that run's page. Cancelled and expired runs end quietly; changing the server drops the list.
- **Previews**: search results, a run's tracks and a folder's audio files play through the standard song pipeline (player bar, full player, mini player and picture-in-picture, queue, next/previous, seek, volume, ReplayGain, system media controls) as songs of the shared preview-song scheme (`@aonsoku/core/companion-shared`'s `preview-song.ts`; `companionPreviewSong()` in `src/companion/preview-song.ts` builds one, untagged so ReplayGain applies the default gain, duration 0 when unknown). There is no separate preview player. A play button calls `playCompanionPreviews()` (`src/companion/preview-playback.ts`): it replaces the queue with its page's list (the search's previewable results named after the trimmed query; the run's tracks, imported ones too, under the workflow's name; the folder's audio files under its name; Discovery's title as the fallback), from that item (a source page's list may also hold library songs), without a source ID, through `setSongList` and its replacement confirmation; on the song already current it pauses or resumes, and the buttons show the main player's state. A device that controls another stops controlling it first (`endRemoteControl()`), so previews play only here. Loading: on the web `getSongStreamUrl`/`getCoverArtUrl` (`src/api/httpClient.ts`) turn a preview ID into `companionMediaUrl()` at load time; the Electron renderer keeps the token-free `aonsoku-media://stream|getCoverArt?id=companion-preview:…` URLs, and the main process (`electron/main/native/companion-preview.ts`) builds the Companion URL from the persisted `companion_store` preference for libmpv's stream resolver and for the media protocol, which forwards only `Range` and never caches. Lyrics come from the user's sources by title and artist, as for library songs, only without the lookup by song ID, and the choice of lyrics and the offset work too. The song's album and artist IDs lead to the source's own pages (`companion-preview:` and the item's path, set only where the source has such a page), and its media path keeps the item's web page (`page=`, which the server ignores), so every menu of a preview, in lists, the player and the queue, has Go to album, Go to artist and Open in the source as far as the source names them. `ROUTES.ALBUM.PAGE` and `ROUTES.ARTIST.PAGE` map such IDs to `ROUTES.COMPANION.ITEM`, and the cover rule (`src/utils/coverArt.ts`) never takes one for a cover. Previews stay on the device: no scrobble or now playing (renderer hook, scrobble service and the main process's scrobble tracking), cover or audio cache, download or background stream cache, playlist, song info or dynamic cover. A source's song has Add to library (above), and in song tables and lists play next, play last and go to artist (its source page); the queue menu keeps only Remove and Add to library, and the player's menu Add to library and the sleep timer. While the queue holds a preview the device withdraws its coordination snapshot (`withdraw_snapshot`: the web `CoordinationObserver`, and Electron's `DesktopCoordinationPlayback` whenever the core returns no snapshot), ignores remote commands and handoff requests, and publishes again once the queue is library-only; `mapLanControlToRemoteCommand` never sends a preview ID. System media artwork: the Media Session gets a provider URL on another origin as is, the Companion's own artwork as a blob URL, or none; Electron's Now Playing, SMTC and MPRIS get only a token-free provider URL, otherwise none; Discord RPC sends no artwork. `CompanionPreviewBadge` (`src/app/components/companion/preview-badge.tsx`) marks a preview's cover in the player bar, mini player, full player (large and compact covers), queue header and queue rows: a circle at the bottom-right corner with the Discovery icon (`Compass`), a fifth of the cover's width kept between 14 and 36 px, named by `companion.preview.label`.
- **Play history**: a source's song played for ten seconds enters the account's play history as the whole song, like a library song, so it shows after a restart without the server; its cover and sound need the server. Only the size limit removes it. Every entry carries a UUID and the time its listen started (`historyEventId` and `historyPlayedAt`, next to the song's own fields; missing on older entries). Once the song was added and the library's copy is known, that copy takes the entry's place for good (`useCopiesInHistory`, `CompanionAcquisitionObserver`), since the server lists only its latest requests. Playing a preview from the history while controlling another device stops controlling it first. The same holds on every client.
- **Review and import**: the run page selects staged tracks, edits their tags (`MetadataDialog`), picks the duplicate policy and calls `POST /v1/runs/:runId/commit`. The Files page browses `MUSIC_DIR`, previews files, edits tags and `.lrc` sidecars, moves files, moves them to `.trash`, and triggers a Navidrome scan. Write actions are hidden when `modules.library.readOnly` is set, and tag editing is hidden when `tagEditing` is false.

## 10. iOS & macOS Client

The Apple app reaches the Companion Server only through the shared core's `Companion.*` RPCs (`unified-core.md`); it has no Companion HTTP client of its own. Details are in `apple-services.md` (store, upload adapter, media URLs, preview songs) and `apple-ui.md` (screens, navigation and the preview badge).

- **Connection.** One per device, kept by the core in the Keychain; `CompanionStore.connect` saves it (an empty token keeps the saved one) and checks `/v1/capabilities`. It survives sign-out and account switches; only the loaded data is dropped. It is set up and managed on Discovery's Settings page, which lists the same pages as the web (General, Connection, Server settings, each workflow file, each plugin, Manage plugins), except that workflows are edited as YAML only, and New, Duplicate and Customize save the file at once (Back cannot ask about unsaved changes); the account sheet's Companion Server row and the Mac Settings window's Companion pane only open that page.
- **Requests and live runs.** Every call is a core RPC; a run page follows `Companion.watchRun` (the WebSocket route) and keeps the last 2,000 log lines. Runs started or retried on the device are watched in the background and announced with a toast when they need review, finish or fail, unless their page is open.
- **Media.** Preview, artifact, library and artwork paths become URLs on the device, with `?token=` added only on the server's own origin, and only when something loads them: the Companion screens' artwork (`CompanionStore.mediaURL`) and, for previews, the core when it hands the player a song (`companionPreviewStreamUrl`). Artwork loads over the app's network route, Tailscale included; preview streams load like any song, through the Tailscale resource loader when the server needs it.
- **Explore.** `CompanionStore.loadExplore` (kept 15 minutes, `refresh` skips the server's cache too), `feedPage` and `itemPage` call `Companion.explore`, `Companion.feed` and `Companion.item`; the landing, See all and provider pages are the web's, as SwiftUI lists (`apple-ui.md`).
- **Stations.** `CompanionStore.loadStations` and `stationNext` call `Companion.stations` and `Companion.stationNext`. `CompanionStationStore` (AonsokuKit `Companion/`, one per app in `AppModel`) plays a station as the web does: it starts it with `playCompanionPreviews`, follows the core queue through `PlayerStore.onQueueChange` and `localQueueOutlook`, and when three or fewer station songs are left after the current one it fetches the next page with the history and `skip` feedback (a song current for less than 30 seconds or half its length) and appends it with `PlayerStore.appendCompanionPreviews` (`Queue.updateContextQueue`, keeping the current song). Playing anything else after a station song ends it; account changes stop it.
- **Android.** Android reaches the server through the same RPCs for Discover (search, Explore, See all, provider pages, stations and previews) and Add to library (`CompanionLibrary`); there is no workflow form and there are no runs, files or admin pages, so an item that needs a review only says so. `CompanionRepository`, preview playback and `CompanionStationPlayer` mirror `CompanionStore`, `PlayerStore` and `CompanionStationStore`; the Discover tab (shown while a server is configured), its See all and provider pages, the preview badge and Settings' Companion Server page (address, token, test, disconnect) are Compose screens in `ui/companion/` (`android.md`, "Companion Server").
- **Busy plugins.** Installs over a plugin, updates, rollbacks, turning a plugin off, saving its settings, restarts and removals run through `companionGuard` (`CompanionPluginsView.swift`): on `PLUGIN_BUSY` the page names the runs and asks before retrying with `force` (`CompanionStore`'s plugin calls take `force`; the core passes it on).
- **Uploads.** Plugin archives are copied into the app's temporary folder and sent by the `HostUpload` port (`HostUploadAdapter`), which refuses any other file.
- **Previews.** Search results, a run's tracks and a folder's audio files play through the standard song pipeline (core Queue and Playback RPCs, `AudioService`), as songs of the shared preview-song scheme (`CompanionPreviewSong`, the Swift mirror of `@aonsoku/core/companion-shared`'s `preview-song.ts`): the main player bar, full player, mini player, queue, Now Playing, remote commands, volume and ReplayGain (untagged, so the default gain) all apply. A play button replaces the queue with its page's list (the search's previewable results named after the query, the run's tracks under the workflow's name, the folder's audio files under its name; Discovery's title as the fallback), from that item, through the standard replacement confirmation; on the song already current it pauses or resumes, and it shows the main player's state. Lyrics come from the user's sources by title and artist, as for library songs, only without the lookup by song ID, and the choice of lyrics and the offset work too. The song's album and artist IDs lead to the source's own pages (`companion-preview:` and the item's path, set only where the source has such a page), and its media path keeps the item's web page (`page=`, which the server ignores), so every menu of a preview, in lists, the player and the queue, has Go to album, Go to artist and Open in the source as far as the source names them. `Router.navigate(to:)` maps such IDs to the source's page. Previews stay on the device: a source's song enters its play history (§9, "Play history"; `AppModel.keepCopiesInHistory`), but there is no scrobble or now playing, favorite, playlist, download or offline copy, Siri donation or library lookup; while the local queue holds one the device withdraws its coordination snapshot (no handoff or remote control) and publishes again once the queue is library-only; playing a list while controlling another device stops controlling it first. Their covers carry the icon of their source in the player, or the Discovery symbol when it has none (§9, "Source icon"). They can be queued with Play next and Play last, and mix in one queue with the library's own songs: a result with a `librarySongId` this device's library has (checked by title) plays its own file. **Add to library** is on every native client (with `Companion.findAddedSongs` for a server without a Navidrome account), and provider pages are ordinary detail pages there as on the web. As on the web, no preview can be a favorite: the players show Add to library in the place of the heart, then the heart of the library's own copy. The merged search is on Web and Electron only so far.

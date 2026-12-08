# Aonsoku Companion Server — Architecture & API Contract

> **Shared Source of Truth** for both Backend (`companion-server/`) and Frontend (`src/`) implementation tracks.
> Both tracks MUST adhere strictly to the endpoints, JSON schemas, SSE event formats, and security boundaries defined in this document.

---

## 1. System Overview

The **Aonsoku Companion Server** is an optional, modular sidecar service built with **Bun** (TypeScript) that runs alongside Navidrome. It consolidates optional capabilities behind a single base URL and a unified capability discovery endpoint:

| Module ID | Optional | Responsibility |
|---|---|---|
| `discovery` | Yes | Multi-provider public music search, instant stream preview proxy, and provider registry |
| `workflow` | Yes | GitHub Actions-style declarative YAML workflow engine, run workspace, live SSE logs, staged artifact preview, and commit-to-library pipeline |
| `library` | Yes | Local music directory browsing, tag/cover/lyrics editing, safe soft-delete (`.trash/`), and debounced Navidrome `startScan` |
| `coordination` | Yes | Optional drop-in replacement for `coordination-server` / `coordination-worker` implementing the exact `/v1/*` HTTP + WebSocket v1 protocol |

In addition, a core **Managed Services Pool** (`services/`) manages long-lived, warm-up-required daemons or companion containers (such as an Apple Music decryption wrapper or headless browser) shared across multiple concurrent workflow runs.

---

## 2. Core Architectural Principles

1. **Zero Impact When Disabled**: Aonsoku clients operate normally with Navidrome alone. When no Companion URL is configured (or a module is disabled in `/v1/capabilities`), the corresponding UI entry points remain hidden or gracefully degraded.
2. **Workspace Isolation**: `companion-server/` uses Bun (`bun.lock`) and MUST remain outside the root `pnpm-workspace.yaml` so it does not affect the main repository's Node 22 + pnpm 10 toolchain.
3. **Two-Stage Preview & Commit**: Tracks fetched or processed by workflows do NOT immediately enter Navidrome's `MUSIC_DIR` unless explicitly requested (`auto_import: true`). By default, outputs land in a staged preview area (`/data/runs/<run_id>/artifacts/`), can be streamed and inspected in full quality in the UI, and are only atomically moved into `MUSIC_DIR` upon explicit user confirmation (`POST /v1/runs/:runId/commit`).
4. **Isolated Preview Playback**: Frontend preview playback MUST NOT enter Aonsoku's main `PlaybackBackend` queue, scrobbling history, or Cross-Device Coordination snapshots.
5. **Security & Privilege Separation**:
   - File-writing and workflow-triggering endpoints require authentication (`Authorization: Bearer <token>` or verified Navidrome admin session against `ALLOWED_IDENTITY_ORIGINS`).
   - All filesystem paths MUST be resolved via `realpath` and verified to stay strictly within `MUSIC_DIR` or `RUNS_DIR`.
   - Workflow parameter interpolation (`${{ inputs.* }}`) MUST NEVER be interpolated into raw shell strings; pass inputs via environment variables or `Bun.spawn` argument arrays.
   - `coordination` MUST use its own dedicated SQLite database (`/data/coordination.db`) separate from `/data/companion.db` to prevent write-lock contention.

---

## 3. Managed Warm Services (`services/`)

Certain platforms (e.g., Apple Music wrapper, browser-based extractors) require slow initialization/authentication and must be shared across many tasks.

### 3.1 Service Modes
1. **External / Docker Companion (`type: "external"`)** *(Recommended for heavy/proprietary wrappers)*: Runs as a sibling container on the same Docker network. Companion Server monitors its health endpoint and injects its internal URL into dependent workflow steps.
2. **Managed Subprocess (`type: "process"`)**: Spawned and supervised by Bun (`Bun.spawn`) with configurable `startup: "eager" | "lazy"`, health probe, exponential backoff restart, and optional `idle_ttl_seconds`.

### 3.2 Lifecycle & Concurrency
- **States**: `stopped` | `warming` | `ready` | `degraded` | `failed`
- **Single-Flight Warm-up**: If multiple workflow runs require a `lazy` service simultaneously, only one warm-up executes; other runs wait until `ready` (or timeout).
- **Per-Service Concurrency Semaphore**: Each service declares `max_concurrent_jobs` (e.g., `2`) to prevent overwhelming the wrapper or triggering upstream rate limits.

---

## 4. Declarative Workflow YAML Specification

Workflow definitions live in `/data/workflows/*.yml` (plus built-in presets shipped with the server).

```yaml
id: apple-music-lossless
name: Apple Music Lossless Download
description: Fetch lossless track via warm wrapper, normalize tags, and stage for preview.
version: 1

inputs:
  url:
    type: string
    label: Track or Album URL
    required: true
    pattern: "^https://music\\.apple\\.com/"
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
    - apple-music-wrapper

concurrency:
  group: apple-music
  max_parallel: 2

steps:
  - id: fetch
    name: Download from Apple Music
    uses: provider/apple-music
    with:
      url: "${{ inputs.url }}"
      quality: "${{ inputs.quality }}"
      wrapper_url: "${{ services.apple-music-wrapper.url }}"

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
- `uses: provider/<provider-id>` — invokes a registered Discovery Provider's download/fetch handler.
- `uses: builtin/<action-id>` — built-in deterministic media actions:
  - `builtin/ffmpeg-transcode`
  - `builtin/metadata-normalize`
  - `builtin/lyrics-fetch`
  - `builtin/replaygain`
  - `builtin/navidrome-import`
- `run: <command>` *(admin-only, opt-in via config `workflows.allow_shell_steps = true`)* — executes with `inputs` exposed as `INPUT_<NAME>` env vars and `WORKSPACE_DIR` set to `/data/runs/<run_id>`.

### 4.2 Run & Step States
- **Run status**: `queued` | `waiting_service` | `running` | `awaiting_review` | `importing` | `completed` | `failed` | `cancelled` | `expired`
- **Step status**: `pending` | `running` | `succeeded` | `failed` | `skipped` | `cancelled`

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
Returns enabled modules, providers, and UI feature flags.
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
    "coordination": { "enabled": true, "protocolVersion": 1 }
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
      "id": "apple-music",
      "name": "Apple Music",
      "supportsSearch": true,
      "supportsInstantPreview": true,
      "supportsDownload": true,
      "requiresServices": ["apple-music-wrapper"],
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
      "id": "apple-music-wrapper",
      "name": "Apple Music Wrapper",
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
Fans out search across requested (or all healthy) providers with per-provider timeout isolation.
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
      "inLibrary": false
    }
  ],
  "providerErrors": [
    { "provider": "apple-music", "code": "SERVICE_UNAVAILABLE", "message": "Wrapper warming up" }
  ]
}
```

#### `GET /v1/discovery/preview?provider=<id>&externalId=<id>`
Proxies an instant preview audio stream with full HTTP `Range` (`206 Partial Content`) support so browsers/Electron can seek without CORS issues.

### 5.4 Workflows & Runs

#### `GET /v1/workflows`
Lists all available workflows (including `inputs` schema so the UI can dynamically generate trigger forms).

#### `POST /v1/workflows/:workflowId/runs`
Triggers a workflow run.
Request:
```json
{
  "inputs": {
    "url": "https://music.apple.com/us/album/...",
    "quality": "alac",
    "auto_import": false
  }
}
```
Response (`202 Accepted`): returns `WorkflowRun` object.

#### `GET /v1/runs?status=<optional>&limit=50&cursor=<optional>`
Lists recent runs (newest first).

#### `GET /v1/runs/:runId`
Returns full `WorkflowRun` detail including `steps[]`, `artifacts[]`, `expiresAt`, and `error`.
```json
{
  "id": "run_01J...",
  "workflowId": "apple-music-lossless",
  "workflowName": "Apple Music Lossless Download",
  "status": "awaiting_review",
  "inputs": { "url": "https://...", "auto_import": false },
  "createdAt": "2026-12-08T10:01:00.000Z",
  "startedAt": "2026-12-08T10:01:02.000Z",
  "finishedAt": "2026-12-08T10:01:28.000Z",
  "expiresAt": "2026-12-10T10:01:28.000Z",
  "steps": [
    {
      "id": "fetch",
      "name": "Download from Apple Music",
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
Event types:
- `run.updated` — `{ runId, status, updatedAt }`
- `step.updated` — `{ runId, stepId, status, progress }`
- `step.log` — `{ runId, stepId, stream: "stdout" | "stderr", line, ts }`
- `artifact.ready` — `{ runId, artifact }`

#### `GET /v1/runs/:runId/artifacts/:artifactId/stream`
Serves staged artifact audio with full HTTP `Range` support (`Accept-Ranges: bytes`, `206 Partial Content`) for lossless/full-track preview before import.

#### `PATCH /v1/runs/:runId/artifacts/:artifactId/metadata`
Allows editing staged track tags/lyrics prior to importing into Navidrome.

#### `POST /v1/runs/:runId/commit`
Commits one or all staged artifacts into `MUSIC_DIR` using the configured naming template (atomic rename + debounced Navidrome `startScan`).
Request:
```json
{
  "artifactIds": ["art_01"],
  "onDuplicate": "skip"
}
```
Response: `{ "imported": [{ "artifactId": "art_01", "relativePath": "Daft Punk/Random Access Memories/05 - Instant Crush.m4a" }], "scanTriggered": true }`

#### `POST /v1/runs/:runId/cancel`
Cancels an active run and terminates child process groups.

#### `POST /v1/runs/:runId/retry`
Retries a failed run from the failed step (or from scratch if workspace was cleaned).

#### `DELETE /v1/runs/:runId`
Discards a staged/completed run and deletes its temporary workspace immediately.

### 5.5 Local Library File Manager (`library` module)

- `GET /v1/library/files?path=<relative>&q=<optional>&limit=100&offset=0` — browse managed files/folders under `MUSIC_DIR`.
- `GET /v1/library/files/metadata?path=<relative>` — inspect full audio tags, codec info, embedded cover, and `.lrc` lyrics.
- `PATCH /v1/library/files/metadata` — write updated tags/lyrics to a file and trigger debounced Navidrome scan.
- `POST /v1/library/files/move` — rename or reorganize a file within `MUSIC_DIR`.
- `DELETE /v1/library/files` — soft-delete by moving into `MUSIC_DIR/.trash/<timestamp>/` and triggering Navidrome scan.
- `POST /v1/library/scan` — manually trigger Navidrome `startScan`.

### 5.6 Optional Coordination Module (`coordination` module)
When enabled, mounts the exact existing `/v1/*` HTTP and WebSocket v1 endpoints defined in `coordination-worker/src/protocol.ts` and `docs/architecture/coordination.md` so existing Aonsoku clients (Web, Electron, Android, iOS/macOS) work without protocol changes.

---

## 6. Docker & Deployment Layout

- **Base Image**: `oven/bun:1-slim` (Debian glibc, avoiding Alpine musl issues with `yt-dlp`/`ffmpeg`).
- **Build Targets**:
  - `lite`: Pure Bun runtime (ideal for `coordination` + external wrappers).
  - `full`: Includes `ffmpeg`, `yt-dlp`, Python 3, and tag/metadata utilities.
- **Volumes**:
  - `/data`: SQLite DBs (`companion.db`, `coordination.db`), `config.toml`, custom `workflows/*.yml`, provider cookies.
  - `/music`: Shared Navidrome music library (optional; omit when only running `coordination`).
  - `/music/.aonsoku-staging` (or same-volume `/staging`): Ensures atomic `rename()` on commit.
- **Permissions**: Entrypoint honors `PUID` / `PGID` (via `gosu`) so files written to `/music` match Navidrome's UID/GID.
- **Compose Profiles**: `docker-compose.companion.yml` exposes optional profiles (`companion`, `apple-music-wrapper`, etc.).

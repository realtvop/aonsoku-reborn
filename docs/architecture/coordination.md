# Cross-device coordination

Coordination servers (Rust and Cloudflare Worker) and the client side on every runtime. The core's Coordination RPC domain is described in unified-core.md.

Aonsoku includes a Rust coordination service in `coordination-server/` for
device registration, presence, playback snapshots, remote control, history
sync, and handoff. An alternative TypeScript Cloudflare deployment lives in
`coordination-worker/`
(workspace `@aonsoku/coordination-worker`). It implements the same `/v1/*` and
version-1 WebSocket client protocol with one SQLite-backed Durable Object per
account. WebSocket attachments preserve connection/control state through
hibernation; SQLite owns history, snapshots, pending ACK routes and handoff
transactions. Alarms handle deadlines and cleanup. It requires a stable secret
and an operator-trusted exact HTTPS origin allowlist for Navidrome verification
(all redirects rejected), rather than Rust's arbitrary-host DNS/IP-pinning
policy. Rust and Workers have separate databases/credentials; switching URLs
requires device registration, not automatic data migration. See
`coordination-worker/README.md` for deployment and local Miniflare integration
tests; `.github/workflows/coordination-worker.yml` checks this runtime on Node 22.
The Deploy to Cloudflare button targets the generated `coordination-worker`
branch, whose root contains only the self-contained Worker. This keeps the main
app's root `.env.example` out of the button's secret scan. The branch is rebuilt
by `.github/workflows/coordination-worker-branch.yml` whenever the Worker source
changes. Full-repository Cloudflare Workers Builds remain available for GitHub
forks that need the daily upstream-sync workflow. Their `build:ci` / `deploy:ci`
commands use `coordination-worker/wrangler.ci.jsonc`, which declares the
binding/migration config without runtime vars. Runtime settings/key are set in
the dashboard and preserved by Wrangler `keep_vars`; ordinary Wrangler configs
declare defaults that overwrite same-named dashboard vars.
`coordination-worker/ONLINE-DEPLOY.md` documents both setup paths. The Worker
keeps a local copy of the protocol types
in `coordination-worker/src/protocol.ts` so its deployment has no dependency
outside its source tree.
`.github/workflows/coordination-upstream-sync.yml` optionally syncs direct forks
daily via GitHub's merge-upstream API when repository variable
`COORDINATION_AUTO_SYNC=true`; no force push or personal token is used.

The client-side orchestration lives in `src/coordination/`
with React state in `src/coordination/store.ts`.

Player and fullscreen handoff UI subscribe through
`CoordinationManager.subscribeHandoffEvents()`. These independent subscriptions
survive observer reconnects and unsubscribe without replacing other UI handlers;
do not stack and restore mutable completion callbacks in component effects.

Mobile handoff restores context/user queues and previous user songs without
reshuffling the transferred order. Candidate preparation suppresses snapshots;
failure or disconnect restores the preceding local queue. Native commit events
reach the UI after queue preparation completes. The compact mobile player owns
the device drawer outside fullscreen, so home-page device links also work before
local playback begins; fullscreen owns its own drawer while open.

- Web uses the TypeScript WebSocket client (`src/coordination/wsClient.ts`).
- Electron uses `src/native/coordination/facade.ts` and its native
  coordination implementation. Native Android uses
  `data/coordination/CoordinationManager` to drive the `:core`
  `CoordinationRuntime` directly.
- Native iOS uses `CoordinationStore` over the core's Coordination RPCs. The
  core owns registration, HTTP, WebSocket reconnects, snapshots and the
  handoff protocol; the store executes remote commands and handoff
  transactions through the Playback RPCs and `PlayerStore`, and while it
  controls another device it owns the system media session and sends the
  lock-screen commands there. The former native runtime
  (`CoordinationService` and its HTTP/WebSocket clients) is gone; only
  `Coordination/LegacyCoordinationRegistration.swift` remains, to import an
  old registration into the core once.
- The native Mac app runs the same `AonsokuKit` store. It registers as
  platform `macos` (iOS keeps `capacitor-ios`, so existing registrations stay
  valid), a device apart from the Electron desktop app's `electron` on the same
  Mac; tokens and `deviceId` are not shared with Electron.
- Electron native playback coordination is executed by
  `electron/main/native/coordination/playback.ts`: it publishes native queue
  snapshots, executes and acknowledges remote commands, prepares full queues
  paused before `target_ready`, relinquishes through the audio FIFO, and adopts
  the committed session/generation. Coordination session state is persisted in
  the main-process coordination store. Disconnect stops publication; shutdown
  tears down coordination before the audio service. When native playback is
  unavailable, Electron keeps native networking but the renderer observer owns
  Web Audio playback orchestration. Native handoff completion is forwarded to
  the facade for UI status, without executing playback again in the renderer.
- The native facade retains its listeners across reconnects and retries fresh
  WebSocket tickets with exponential backoff capped at 30 seconds, including
  when the network is unavailable before the native socket can be opened.
  Manual disconnect cancels retries.
- The root app mounts `CoordinationObserver`, and player/fullscreen/lyrics
  surfaces can project remote playback through
  `src/app/components/remote-control/`.

When changing playback controls, queue semantics, lyrics timing, scrobbling, or
handoff behavior, check local playback, remote-control projection, and native
coordination behavior together.

Queue replacement confirmation is owned by the shared player actions in
`src/store/player/queue-actions.ts`, before local native-controller dispatch or
remote command submission. It protects remaining manually added `userQueue`
songs (excluding the current song while `isInUserQueue`), not the album/playlist
`contextQueue`. Paused playback, current-song/context resume, queue navigation,
and queue additions do not prompt. Remote confirmation reads the controlled
device's coordination snapshot rather than the preserved local queue; pending
dialogs are bound to that device and canceled when the playback target changes.
Remote Play Next and Add to Queue map to the existing `add_to_queue_next` and
`add_to_queue_last` protocol commands, using the exact selected song IDs. Native
receivers execute already-confirmed remote commands without another dialog.


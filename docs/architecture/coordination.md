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
reshuffling the transferred order. A shuffled transfer stays marked shuffled;
Electron refetches the original order of an album, a playlist or Favorite
Songs (most recently starred first) so turning shuffle off restores it, and
for other sources only the transferred order is known. Candidate preparation suppresses snapshots;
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
  lock-screen commands there. Snapshots carry song ids only: the store
  looks up each device's current song first and the queues after, from the
  library and then the server a few requests at a time, and keeps what it
  fetched even when newer snapshots arrive meanwhile. The former native runtime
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

Companion previews (`companion-preview:` song IDs, see `companion-server.md`)
never leave their device. While the local queue holds one, a client withdraws
its snapshot (`withdraw_snapshot`) instead of publishing, so the device offers
no handoff or remote control: `buildPlaybackSnapshotFromNativeFullState`
returns null then (Web observer, Electron main), as does the core's
`Playback.exportHandoffSnapshot` (Apple's `CoordinationStore`, which checks the
queue itself because a null export can also mean a song is still loading). It
publishes again once the queue is library-only. Web ignores remote commands
and handoff requests meanwhile and Electron answers them with an error ack; a
target's `decodeHandoff` also rejects preview IDs. Android's
`CoordinationManager` withdraws on `PlayerController.holdsCompanionPreview`
and, when the export is null, on the core's queue (`Queue.getState`), acks
remote commands with an error and cancels a handoff that would take the
queue away.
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

## Account preferences

Both servers keep per-account preferences behind capability `PREFERENCES`
(`1 << 4`): `GET /v1/preferences?namespace=&after_revision=&limit=` pulls
entries after a revision cursor (`hasMore` pages, `latestRevision` is the
account's revision across namespaces), and `POST /v1/preferences` applies
`{operationId, namespace, key, value, updatedAt}` operations in one
transaction. Each `(namespace, key)` holds one JSON value, last writer wins
by `(updatedAt, operationId)`; `updatedAt` is clamped to five minutes past
server time, a replayed `operationId` returns the stored entry, a losing
write answers `stale` with the winner, and a null value is a tombstone that
is never pruned, so removals reach every device. An account holds at most
10000 rows; values are at most 4 KiB and keys 256 bytes. After a write,
`preferences_changed {latestRevision, namespaces}` goes to the account's
other devices that negotiated the capability. Rust stores rows in
`account_preferences` and deletes them on `DELETE /v1/account`; the Worker
keeps them under `preference:` records with the revision in `meta`.

Two namespaces exist, each with its own local document, pull cursor and
sync pass:

- `albumTrackCovers` (key: album id, value `true`): albums whose songs keep
  their own covers while "Always use album covers" is on. That switch itself
  stays per device.
- `shuffleExclusions` (key: `song:<id>` or `album:<id>`, built by
  `shuffleExclusionKey`; value `true`): songs, and albums whose songs, are
  left out of shuffled queues. The kind is in the key because some servers
  reuse numeric ids across songs and albums. `shuffleExclusionsOf` reads a
  document into sorted `songIds`/`albumIds`. Whether playlists honour the
  marks ("skip in playlists") stays a per-device setting; the shuffle rule
  itself is in unified-core.md, "Queue domain".

The merge logic is shared from `packages/core/src/coordination/preferences.ts`
(`coordination-shared`): each account keeps a document per namespace of
local entries with a pending flag and a pull cursor scoped to the
coordination server and account. Clients advertise the capability in
`hello` and sync only when `welcome.negotiated` contains it: rebase the
document to the server's scope (a new scope marks every entry pending, so a
device's set is merged rather than replaced), push pending edits, then pull
until `hasMore` is false, one namespace after the other;
`preferences_changed` triggers another pass when it names a namespace whose
cursor is behind. Without the capability, or after a 404/405 from an older
server, the set stays local with its edits pending until a server that
supports it is reached. Older clients ignore
the new message, and no new client-to-server WebSocket message exists, so
mixed versions only lose the sync. Web and Electron run this in
`src/coordination/preferences-sync.ts` from `CoordinationManager` (retrying
on its 10-second tick); native hosts get it from the core (see
unified-core.md).

## Play history

Both servers keep an account's play history behind capability `HISTORY_SYNC`
(`1 << 5`). It replaces an earlier operation protocol on the same path, which
no client ever used and whose capability `HISTORY` (`1 << 0`) stays
advertised. A listen is `{eventId, playedAt, song}`: a UUID made by the
device that played it, when it started (ms), and what another device needs to
show the song and find it again (`HistorySong`: ID, title, cover, duration,
and the artists and album with their IDs).

- `POST /v1/history` takes `{limit, limitAtLeast, clearedAt, removed, added}`
  and applies them in that order in one transaction. `limit` is how many
  listens the account keeps, on every device; `limitAtLeast` only raises it,
  for a device that joins with a longer history. `clearedAt` removes the
  listens up to that time, so what another device played later stays however
  late the server hears of it. A listen in `added` answers `stored`,
  `removed` (another device removed or cleared it meanwhile) or `refused`
  (over 16 KiB, or no song ID); sending it again changes nothing, unless
  `replaces` puts another song in its place. Times after the server's clock
  are set back to it. Then the oldest listens over the limit are dropped.
- `GET /v1/history?after_revision=` answers the listens stored after that
  revision **and the IDs of all** the account has (at most 1000). A device
  drops what it had synced and is no longer listed, so removals, clears and
  dropped listens need no log. Removed IDs are kept only so that a device
  whose push went unanswered cannot add them again (30 days by default).
- `history_changed {latestRevision}` goes to the account's other devices that
  negotiated the capability.

Rust stores `play_history`, `play_history_removed` and `accounts.history_*`,
and deletes the listens on `DELETE /v1/account`; the Worker keeps `listen:`
and `tombstone:` records with the rest in `meta`.

The rules a client follows are the pure ones in
`packages/core/src/coordination/history.ts` (`coordination-shared`): one
`HistoryDocument` per account holds the listens with their state, the limit,
the cursor, and what the server must still learn. A new scope (server and
account) marks every listen pending, so a device's history joins the
account's; a clear or removal from before does not follow it there. A sync
pushes until nothing is pending, then pulls. Web and Electron drive it in
`src/coordination/history-sync.ts` from `CoordinationManager`; native hosts
get it from the core (`Coordination.*History*`, see unified-core.md).

A Companion source's song is the one preview that leaves the device, and only
here: its ID and cover are server paths without an address or token. A device
without that Companion server shows its text and cannot play it. Once the
song was added to the library, the first device that knows its copy replaces
it for all.

# Unified core (packages/core, Effect RPC over QuickJS)

Shared TypeScript core that Apple and Android run in QuickJS, and that Web/Electron import directly. Read this before touching packages/core, packages/core-protocol, packages/rpc-codegen, native/sdk-swift, native/sdk-kotlin, or any CoreRuntimeBridge host adapter.

## Electron and Web Core Reuse (P4.5)

Electron main and the Web renderer import pure TypeScript directly from
`@aonsoku/core`. The browser-safe `lyrics-shared`, `subsonic-shared`,
`coordination-shared`, `queue`, and `playback-shared` entry points cover
lyrics parsing and selection, Subsonic signing and response envelopes,
coordination wire helpers, and playback and queue operations. Browser audio
keeps its source queue, repeat window and numeric loop values. Electron
retains its queue adapter, protected stores and libmpv packaging. Its existing
audio cache validates response MIME and a bounded byte prefix through
`@aonsoku/core/offline-media` before publishing downloads. MP4 validation
requires an audio track in the inspected metadata. Storage and network
execution stay in the platform adapters.

## Unified Core Protocol

`packages/core-protocol` provides the Effect RPC transport for the unified
core. One framed connection carries frontend calls to the core (channel 0)
and core calls to host services (channel 1). The QuickJS runtime shim is a
separate export that maps standard globals to the native host primitives.
The core RPC server reports handler defects in the affected request’s Exit.
The generated contract uses finite JSON numbers for Swift and Kotlin doubles.
The SPM package in `native/sdk-swift` builds the same vendored QuickJS-ng
sources in `native/quickjs-ng`. `QuickJSHost` owns the engine, timers
and microtask pump on a serial queue. The pure Swift `EffectRpcSDK` calls
the core and serves native handlers through `RpcFrameTransport`.
Android's `:sdk-kotlin` module builds the same QuickJS-ng sources into
`libaonsoku_qjs.so` with CMake and the NDK. Its `QuickJSHost` pins JNI calls
to a dedicated worker. The Kotlin `EffectRpcSdk` uses only
`RpcFrameTransport` for coroutine calls, streams, and native handlers.
`packages/core` owns the Effect contracts and QuickJS bundle entry points.
`packages/rpc-codegen` generates the typed clients, host dispatchers, and
contract vectors from the contracts. Phase 0 bindings live in the
`native/sdk-swift` and `native/sdk-kotlin` test targets.
`ios/AonsokuCoreDeviceTests.xcodeproj` runs the Swift SDK and AonsokuKit tests
in a signed, isolated iOS app. `scripts/prepare-ios-device-tests.sh` builds the
production and Phase 0 JS bundles and stages the shared contract vectors and
source inputs for `PlatformBoundaryTests` in the test resources. On macOS,
the tests build the Phase 0 bundles and read the shared vectors and source
tree directly.

The production QuickJS entry in `packages/core` serves Queue, Lyrics, Session,
Subsonic, Library, Sync, Coordination, Offline, and Playback over the same
frame transport as Phase 0. Lyrics shares the Phase 2 HTTP port and retains its
storage RPCs.
The unified library schema migrates on first SQL use. Legacy playlist JSON
is decoded one entry at a time from bounded slices and written to SQLite in
bounded batches. A playlist is published after its array validates. The
migration marker is committed only after all playlists are processed.
The Apple build leaves the source map in `packages/core/dist` and copies the
bundle into the Swift package's `AonsokuCoreGenerated` resource directory.
The `Aonsoku` and `AonsokuMac` scheme pre-actions regenerate it before every
Xcode build with `scripts/build-core-bundle.sh` (the steps of `build:core`; a
failure fails the build), and so do the iOS test, device-test and macOS DMG
scripts. The copy is skipped when the bundle is unchanged, so Xcode does not
re-sign the app for nothing. Run `build:core` before `swift test` of
`AonsokuSwiftSDK` or `AonsokuKit`, and once before first opening the Xcode
project: SwiftPM drops a missing resource with only a warning, so a package
graph loaded without it builds an app with no core.
The SwiftPM `AonsokuCoreGenerated` library exposes that resource as
`AonsokuCoreBundle.url` and provides the typed clients and host dispatcher.
Android's generated bindings live in `github.realtvop.aonsoku.sdk.generated`
and use the domain-agnostic SDK at `github.realtvop.aonsoku.sdk.rpc`. Gradle
generates the production bundle from the same entry point and packages it
as an asset in every `:sdk-kotlin` variant. Gradle JVM tests generate and read
`native/fixtures/core-contract-vectors.json`. Swift SDK tests use that same
fixture via `build:vectors` or the iOS device test resources. The native
vector tests cover both channels, including all ten core groups, the nine
platform host ports and lyrics storage.

## Native hosts (CoreRuntimeBridge)

AonsokuKit and Android `:core` expose `CoreRuntimeBridge` factories through
`AppServices`. Apple creates one process-scoped bridge lazily through
`AppServices.shared` for every domain; the core is mandatory on both native
hosts. Neither app keeps a native Subsonic, sync, lyrics, queue, scrobbling or
coordination path. What stays native by design is host infrastructure: HTTP,
WebSocket, storage and file ports, signed stream, cover-art and avatar URL
builders (signed URLs never cross the contract), the cover cache, native radio,
the audio executors and system media, and one-time imports of legacy data.
`shutdownCoreBridge()` drains and releases the runtime.
The production Apple host provides NetworkService HTTP,
URLSession downloads and WebSockets, Keychain, and GRDB. Android provides
OkHttp, Android Keystore and SupportSQLite, and can attach to a caller-owned
frame transport. Both hosts open a core-owned `unified-core.sqlite` and acquire
an exclusive runtime lease. Android `AppServices` opens one lazy bridge in the
app process, where credential preferences stay current. It drains the bridge
before allowing it to reopen. The caller supplies account-scoped lyrics storage.
The Android host always checks app-process ownership and its
default filesystem uses directory descriptors. The native
ports cap buffered HTTP bodies and SQL replies and
terminate pending RPCs on frame delivery failure. Android Core HTTP follows
up to five redirects for explicitly idempotent GET and HEAD requests,
including downloads, and forwards only known read headers across origins.
Terminal Subsonic connectivity errors from the admitted Android Core account
invalidate authenticated reachability so foregrounding can probe again.
A host that opens an existing Room or GRDB library must establish its owner
before admitting a session.

## Queue domain

The Phase 1 queue slice in `packages/core/src/queue` owns context and manual
queues, shuffle and repeat, replacement confirmation, and handoff snapshots.
Like the Web queue, `setContextQueue` starts the context queue at the selected
song (earlier songs follow at the end only with repeat-all), keeps the whole
selection in `originalContextSongs`, and returns where the song now is: hosts
play that index, not the one they passed. Shuffle and repeat changes rebuild
the queue around the current context song from that selection. Moving onto
the last song with repeat-all appends the queue once more, so the next cycle
repeats the order just played and Previous crosses the boundary. Electron's
desktop behavior takes the renderer's prepared queue as given and leaves the
rebuilds to the renderer, which mirrors the repeat append on queue events.
`QueueRpcs` exposes queue state and returns playback actions and events for
callers to execute. In the production core, `SessionScope` owns a queue per
admitted account and a separate signed-out queue. Watchers follow the active
queue through a capacity-one sliding subscription. The departing account's
queue is cleared during scope closure, even if Playback never started.
Apple sign-out clears the saved playback state before closing the account
scope and retries unfinished sign-out work before admitting another login.
Electron's `DesktopQueueEngine`
delegates transitions to `@aonsoku/core/queue` in process and adapts effects to
its existing delegate. Its desktop behavior preserves native event delivery,
queue order, and renderer song snapshots in memory alongside their queue
entries. Apple and Android song playback use the Queue and Playback RPCs; the
native song queue, its persistence and native scrobbling are gone on Apple, so
`AudioService` only plays radio and hosts the core's executor. Android
projects the queue into the Compose player and imports a saved native queue
and position on first core restore. Apple imports the queue the old native
player left in `playbackState`/`queueState` (or that the desktop migration
adopted) once, through `LegacyPlaybackState`, and clears it afterwards.

Skip in shuffle. `Queue.setShuffleSkip(QueueShuffleSkip {songIds, albumIds,
skipInPlaylists})` stores what the session's queue leaves out of its next
shuffle; it never reorders the queue or publishes state. Hosts push it
whenever the account's marks (`Coordination.watchShuffleExclusions`) or the
device's "skip in playlists" setting change, and again after each account
session starts: every admitted account, and the signed-out state, has its
own queue, which starts with nothing skipped. A song is skipped when its id
or album id is marked and `shuffleSkipApplies` to the queue's source: never
for an album or radio, for a playlist only with `skipInPlaylists`, always
otherwise (no source, artist, genre, and the Favorites playlist
`__aonsoku_favorites__`). In core mode `setShuffle(true)` rebuilds the queue
from the selection with the current entry first and the other songs not
skipped, shuffled; desktop mode drops skipped entries from the whole
context, played ones included, except the current entry, then shuffles the
upcoming part. The user queue is never filtered, and when every other entry
would go nothing is filtered.
`originalContextSongs` keeps the full list, so unshuffle restores skipped
songs in place, and `updateContextQueue` while shuffled keeps the entries
only the original holds (an update that adds the same song back takes its
place). A change of marks or setting never reorders a shuffled queue; it
applies from the next `setShuffle(true)` and, in core mode, when a repeat
change rebuilds the shuffled queue (bringing back songs no longer skipped).
Repeat-all repeats the order just played, so the cycle boundary applies no
new marks. The core keeps whatever entry
is current, so hosts pick a shuffled start among eligible songs
(`pickRandomStartIndex`'s `isEligible`). Web and the Electron renderer
apply the same rule through the optional `isSkipped` predicate of
`buildContextQueueSongs`, `applyShuffleOn`,
`rebuildContextQueueForLoopState`, `reshuffleContextForWrap` and
`transitionSetSongList`, built from `makeShuffleSkip` and
`isSkippedInShuffle` when `shuffleSkipApplies` to their source. Handoff
keeps the sender's order as it is.

## Lyrics domain

The Phase 1 lyrics slice in `packages/core/src/lyrics` resolves structured
OpenSubsonic lyrics and text sources, applies file-level LRC offsets, and parses
translations and romanization. Its in-memory five-minute miss cache scopes
lookups to the caller's Subsonic account and server. `LyricsRpcs` serves channel 0.
`layerLyricsHostBridge` uses channel 1 for HTTP and account-scoped lyrics
storage. The caller supplies Subsonic session parameters. The Apple lyrics
store uses the packaged RPC client and passes its native signed-in Subsonic
parameters. `LibraryLyricsHostAdapter` reuses the existing GRDB lyrics rows
and `lyrics.selections.v1` preferences, retaining the newest 50 song choices.
The core checks structured Subsonic lyrics before automatic text sources. A
Companion preview is not on the server, so that lookup by song ID is skipped
for it and only the text sources, which go by title and artist, are asked.
Text from a custom server keeps the title the server gave it
(`LyricsText.title`), in the cache and in song choices: aggregating servers
end it with the service the lyrics came from ("Title (网易云音乐)"), which
`splitLyricsProvider` reads into the result's `provider`. A cached custom
answer without a title is asked for again once and stays the answer when
that brings nothing.
Custom answers that only repeat the song's title and artist are no lyrics
(`isCreditsOnlyLyrics`): they are dropped from searches, automatic matches
and cached answers, on the web too.
Android uses the same RPCs with its native session parameters.
`CoreLyricsHostAdapter` reuses Room lyrics and the existing choice preferences
and files. Android admits lyrics operations and host storage against the
current account revision and drains them before account erasure. It requests
the raw tracks and text alongside the parsed result
for its existing repository API. The load RPC also accepts a cache-only flag
and an optional LRCLIB endpoint for loopback tests.

## Host ports (channel 1)

The Phase 2 host contract lives in `packages/core/src/host`. Its channel 1
bridge provides HTTP requests and streamed downloads, WebSocket streams and
connection commands, secure storage, and parameterized SQL with atomic
transactions. The Phase 1 lyrics bridge shares the HTTP request and response
schemas and retains its native `LyricsError` wire contract.

The opt-in native bridges mount `HostFileSystem`, `HostAudioPlayer`,
`HostSystemMedia`, `HostLifecycle` and `HostUpload` on channel 1.
`HostUpload` is the contract's only optional host group (`optionalHost` in
`contract.ts`): the codegen puts optional groups last in `register(...)` with
a nil/null default, so a host that does not serve them keeps compiling, and
the core turns the unknown-tag defect into a typed error. Filesystem and download
destinations stay inside canonical core-owned roots. Both hosts validate
canonical Int64 strings for file sizes, timestamps, free space, and playback
clock anchors. Apple uses an AVPlayer executor, SystemMedia, and application,
power, network and audio-session observations. Apple opens each canonical
filesystem root directly and verifies the descriptor path. It publishes
validated downloads relative to open directory descriptors. GRDB pool readers
refresh SQLite's schema cache before preparing core SQL queries so they can
see committed migrations.
Its AVPlayer uses the shared Tailscale resource loader for routed streams.
A paused load acknowledges only after the current item is ready and any
initial seek completes, so coordination can wait before committing a handoff.
Core songs and native radio share one Now Playing command coordinator.
Android uses ExoPlayer, MediaSession, and application, connectivity, audio route
and focus callbacks. Its API 24+ file ports traverse core-owned roots
using open directory descriptors, including for download publication. Pure JVM
tests use the NIO filesystem adapter. Permanent audio focus loss clears the
core's resume intent and the next Play can request focus again.
Callers await bridge shutdown to finish account finalizers, drain native RPC
handlers and dispose of owned runtimes.
Callers can inject a player backend. RPC cancellation releases the event and
command subscriptions. The Apple stores subscribe after account admission. The AudioService-backed
executor shares the native session, item factory, Tailscale routing and
Now Playing artwork pipeline. Core and native radio publish through one
system media command coordinator. Apple switches out of native radio before
starting core songs, including remote commands and handoffs. During remote
control the controlled device owns Now Playing and its transport commands.
Apple CarPlay uses the same song queue.
On Android, the core ExoPlayer and system media adapters execute song playback
through the process bridge. PlaybackService supplies the foreground notification
and owns one Media3 session for Core songs, remote playback, and radio. Its Core
player projection sends transport commands through the notification dispatcher.
The ExoPlayer adapter holds foreground status during preparation and rebuffering
using local play intent. The Android slider and hardware keys both project
system media volume. Core gain remains available for ReplayGain and remote
commands. Core media artwork resolves through the native cover cache. PlaybackService plays radio with its native executor.
Entering radio stops the core song
executor, and starting a core song stops radio first. A paused load waits for
ExoPlayer readiness before the target can acknowledge a handoff. While remote
control is active, the core media session sends its transport commands to the
controlled device through Coordination. The playback contract carries a load generation on player requests and item
events. A preload request with a null source clears the prepared item. Player
error events carry a typed kind. The host event subscriptions replay current
player and lifecycle state when opened. Playback reconnects after terminal
host stream failures.

Core Now Playing resolves cover IDs through the native caches and signed
artwork clients. Apple uses the AudioService artwork pipeline for local Core
songs and a separate static artwork projection for remote sessions. Android
refreshes remote system media as the player resolves the remote song metadata.
The native debug panels read the Core player and queue projections, use the
native executor for local buffer details, and read radio from the native player.
Core bridge, audio, HTTP and WebSocket events feed the native log ring buffers.

## Offline domain

The Phase 3 offline domain in `packages/core/src/offline` persists cache metadata,
the download queue, and policy by primary server and username. The first Offline
call opens a scheduler in the signed-in session, with as many slots as
`OfflinePolicy.maxConcurrentDownloads` says (1 to 8; 4 when the host omits it,
as Android does). Raising it fills slots at once; lowering it lets running
transfers finish. The scheduler waits for the
host's first network observation. Playing, explicit, smart, and LRU downloads
run in that priority order. The host acknowledges cancellation before a
preempted slot is reused. A failed download concerns either its song or the
server. `downloadToFile` fails with `HostDownloadRejected` (the status, and
Retry-After in seconds) when the server answered without audio. Statuses 408,
425, 429 and 5xx, and the `connection`, `timeout` and `network` host errors,
mean the server is in trouble: the whole queue pauses (2 seconds, doubling to
a minute, or Retry-After up to an hour if longer), then one transfer at a time
probes the server until it answers. The song goes back in the queue behind
the others and fails after five such tries. Anything else fails the song at
once. A new connection ends the pause, unless the server set it. Both native hosts validate the MIME and media prefix
before publishing downloads. MP4 validation requires a bounded audio-track
check and reports the verified MIME as `audio/mp4`. SQLite tracks staging and quarantine
paths for recovery on startup and erasure. The stream-cache quota counts
unpinned bytes. Pinned downloads use filesystem capacity. An approved
same-user server switch transfers the offline rows, including recovery
paths, to the new owner in one SQLite transaction. Quota changes quarantine
unpinned, unleased files in access order, commit replacement metadata and victim
deletions together, then remove the quarantine. Playback leases local files
through load and preload. Sign-out closes the scheduler and its state streams.
An account switch with erase also deletes the previous owner's offline files
and rows. The Apple DownloadsStore uses Offline state, including cache
summaries and byte-derived progress. Native cover art, collection markers
and imported desktop audio remain available through the Apple cache.
Apple smart downloads resolve starred playlist membership through the core
library and defer eviction when membership is incomplete. Android OfflineManager
uses Offline RPCs for explicit and smart downloads, LRU policy, and eviction.
It projects core files and progress into the Compose cache models and keeps
legacy files and collection markers available through AudioCacheService.
Android requires a recorded account owner for legacy audio. It drains legacy
downloads and quarantines or deletes the old playback roots before admitting
another owner.
The ExoPlayer adapter reports whether its current media item is local before
Core schedules a stream-cache fill. It retries the signed stream after a
damaged legacy file. The whole LRU quota is the core's: legacy `lru` files
are deleted at start. Android sets `allowMeteredStreamFill`, and its host HTTP
adapter fills a played song from the player's `StreamCache` (only ranges the
player never read come from the network), so the fill needs no second transfer
and runs on metered connections too.
Android smart rules can keep starred songs and members of starred playlists,
albums, and artists. Smart downloads are pruned only when every enabled
rule resolves complete membership. Primary-address changes erase the previous
owner by default. An explicit same-account keep decision transfers core offline rows
to the new owner.

## Playback domain

The Phase 3 playback domain in `packages/core/src/playback` shares QueueService
with the Queue RPCs. Playback resolves cached audio through OfflineService and
otherwise supplies a signed stream URL to the host player. It also supplies the
deterministic next source for preload. A remote source played to its end
queues an LRU fill in the same account, once per load (a looped song too):
a skipped song is not kept. The fill waits on a metered connection unless the
policy's optional `allowMeteredStreamFill` is set, which a host sets when its
player keeps the streamed bytes and copies the fill from them. The Apple executor
can use an existing native file and retries the signed stream if that file
fails. The account scope owns the audio event,
system media, and lifecycle subscriptions, plus sleep timers and scrobble
submission. Playback applies ReplayGain and volume to host gain, publishes
native clock anchors, and checkpoints position periodically and on
backgrounding, sleep, stop, and teardown. Handoff preparation keeps the target
paused. The committed application adopts the transferred session ID and
generation and uses the target's autoplay intent. The source holds its episode
during relinquish and gives up ownership on commit. Playback records and
scrobble delivery outcomes live in account-scoped SQLite tables and are erased
with the owner's data. The outbox backs off individual transient failures and
retains uncertain submissions. Cold restore and legacy queue import publish
paused playback and system media metadata from local data. The first Play
resolves and loads audio at that position, including any intervening seek.
A host that cannot play a remote stream on, or seek it, fails the call, and
Playback loads the song again at that position within the same episode. A remote
stream that fails, at its start or while playing, is reloaded the same way after
1 and then 3 seconds (`streamReloadDelayMs`), at most twice until it plays on for
10 seconds, before playback is marked failed. Playback reads as buffering during
the wait and has no load generation then; the host is not told, so that it keeps
its audio session and foreground service, and gets a `pause` once Playback gives
up. The play intent outlives the failure, so that `networkChanged` can load the
song again, but a failed player offers Play: toggling loads the song again, with
its two reloads anew, and snapshots do not report it as playing.

`PlaybackState.serverReachable` is false once no address of the server answers
`SubsonicService.isReachable` (a `ping` to all of them at once, 6 seconds each;
any answer but a gateway error counts, and another address that answers becomes
the active one). Playback asks before it reloads a broken stream, 5 seconds into
a wait for streamed audio and every 15 seconds after, and hosts pass on what
their own checks find with `Playback.setServerReachable`, together with the IDs
of songs they can play from files the Offline domain does not know. While it is
false only songs kept on the device are loaded. Playback that reaches another
one goes on with the next kept song in playing order (`upcomingEntries`: user
queue, context, and once around with repeat-all), and Previous passes over the
others as well. `offlineSkips` grows once per outage, for the hosts' notice. A
context song reached this way leaves the user queue waiting; a user song reached
this way moves the ones before it to the history, as selecting it does. With
repeat-one, or no kept song left, the current song fails but stays meant to
play: `networkChanged`, a host's report or a check every 15 seconds starts it
once the server answers. Companion previews are outside all of this, since they
come from the Companion Server.

Handoff preparation still waits for host audio readiness. Android projects
the restored queue and playback before releasing the splash screen. Apple
hydrates an account-scoped playback display snapshot alongside Home before
Core starts. Live Core state replaces that snapshot, including idle, and
account teardown clears it. Playback records omit signed URLs and
platform-private song data. `@aonsoku/core/playback-shared` supplies pure ReplayGain math to the
Web renderer and shared gain, scrobble tracking and threshold rules, and
playback time sanitization to Electron's native audio service. Electron
restores its existing persisted queue and renderer song snapshots.

Companion previews (see "Companion domain") are queue songs like any other,
so the player bar, queue, next and previous, seek, volume, ReplayGain (the
untagged default gain) and system media apply to them. Playback tells them
apart by ID alone. For a preview, resolving the source (load and preload
alike) takes no offline lease and builds no Subsonic URL: it reads the
device's Companion connection (`companionPreviewStreamUrl`, outside any
account scope) and gives the host player the media path on that server
with `?token=`. QuickJS has no `URL` global, so the core builds it by hand
rather than with `companionMediaUrl`. The URL exists only in that load or
preload request. Without a usable saved connection the load fails like
unreadable audio: the preview is shown as failed and its list stays
navigable. A playing preview queues no LRU fill. Its episode settles now
playing as never sent and never enters the scrobble outbox, so it reaches
neither the server's now playing nor its play history (`historyWritten`
stays false; the core keeps no other history). While the current song or
any queued song is a preview, `Playback.exportHandoffSnapshot` returns null
(`hasCompanionPreview`): hosts then withdraw their coordination snapshot,
refuse to be a handoff source, and publish again once the queue is
library-only; `decodeHandoff` rejects preview IDs from other devices. System
media metadata carries the preview's cover art ID unchanged inside
`aonsoku-media://getCoverArt`, and the host resolves it with its own
Companion connection. Persisted playback keeps previews by ID and cover art
ID: restore is local and does no Subsonic lookup, and the first Play
resolves the preview again, failing as above if the connection is gone.
A preview's duration can be 0; `PlaybackState.durationSec` then follows the
length the host player reports.

## Session and Subsonic

The Phase 2 session contract serves Session and Subsonic RPCs on channel 0.
Session restoration is retried on account operations when secure storage is
unavailable. Queue and Lyrics can serve requests independently.
The Phase 2 HTTP port carries an optional idempotency flag. Subsonic sets it
explicitly on reads and mutations. Pre-dispatch Tailscale route failures can
try a configured alternate URL. The RPC reports Tailscale login and device
approval as distinct errors. SQL integers and insert row IDs travel as
canonical signed 64-bit decimal strings. Library queries only convert integers
that fit JavaScript's safe number range.
`SessionScope` owns one closeable scope per admitted account. Closing it
interrupts the account's calls through channel 1. `Session.shutdown` awaits
account cleanup while reverse host calls can still complete and preserves the
secure-storage sign-in record for the next launch. The secure-storage session
record retains the library owner across sign-out and restores a pending
switch before opening another account's services. The library adapter supplies
the previous owner's data erase operation. Subsonic negotiates authentication
on sign-in and uses the configured alternate address when the active one
fails. Fallback-only edits validate and update routing inside the active
scope so existing observers stay attached. Only a confirmed pre-dispatch
connection failure can retry a write at the alternate address. The standalone
Phase 2 contract remains available to tests.
Keeping data across a primary address change requires authenticated requests
directly to both primary URLs and matching stable metadata across the song catalog.
Android probes the proposed address before enabling Keep and rechecks it at save.
The Subsonic group also serves every read the native apps still need beyond
the Library domain: `getAlbumInfo`, `getArtistInfo` (`getArtistInfo2`, similar
artists as ID3 artists), `getTopSongs`, `getRandomSongs`, `getSongsByGenre`,
`getStarred`, `getPlaylists`, `getUser`, `getScanStatus` and `startScan` (the
only non-idempotent one). They return cover art IDs and plain metadata, never
signed URLs. Playlist writes go through `Library.createPlaylist`,
`updatePlaylist`, `reorderPlaylist` and `deletePlaylist`, scrobbles through
Playback, and lyrics (including classic `getLyrics`) through `Lyrics.load`.

## Library domain

The Phase 2 library domain in `packages/core/src/library` uses bound SQL on
channel 1. Its migration preserves native Room/GRDB tables and imports their
rows once into the unified tables. It reads legacy playlist JSON in bounded
chunks and marks completion after all ordered entries are imported. Hosts
opening a preexisting database must restore its account owner into Session
before admission. The Phase 2 contract exposes Library and Sync on channel 0
alongside Session and Subsonic. SessionScope interrupts pending calls before
account erasure, which clears the unified library and the owner's Home snapshot
before invoking the host's existing erase adapter. Apple restores the native
library owner and its Keychain signing secret into the core before the first
account admission. When upgrading from native library storage, the Apple host
stages GRDB metadata and the Home snapshot in the core database. The core's
migration imports them and the same transaction drops the staged tables.
`AppModel` mirrors admitted credentials and pending switches for native services
and erases native account data before confirming a core erase. Sign-out closes
the core scope and drains the bridge. Metadata sync stages persist tier
checkpoints and report progress through a cancellable stream.
`Library.reorderPlaylist` saves a new song order by replacing the playlist's
songs (`createPlaylist?playlistId=` with every `songId`; Subsonic has no move
endpoint). Under the library write lock it first refetches the playlist and
writes only a permutation of the server's current entries; otherwise it stores
the fresh copy and fails with `LibraryError` `playlistChanged`. An unchanged
order sends nothing. Home scopes
`home.snapshot.v1` to the primary address and username. Only a local carousel
selection or a server fallback for an empty local library starts its 24-hour
timer. Section refreshes preserve that timer. The Apple repository and Home
store use Library and Subsonic RPCs. Home also restores its account-scoped
native snapshot synchronously.
Android's SessionManager, HomeCache, LibraryRepository and
LibrarySyncCoordinator use the same packaged client as Lyrics. Before the
first core session restore, Android imports the encrypted native signing
secret and stages the known owner's Room metadata in the core database.
The migration marker and removal of staged tables commit together. Room
continues to own native cache metadata and lyrics. Android closes account
admission and drains the outgoing bridge before resolving a pending switch on
a new bridge. Fallback-only edits keep the existing account scope and watcher.
Cloud backup and device transfer exclude app state. A permanently unreadable Core
Keystore session triggers a durable reset of native account data, Core storage,
and encrypted records before Android can sign in again.
Explicit Android sign-out records its intent before erasing the core
and native account data, so a later launch or login can retry cleanup.

## Coordination domain

The Phase 2 coordination domain in `packages/core/src/coordination` adds
Coordination RPCs on channel 0. It keeps device credentials in secure storage
by coordination server and Subsonic account, and owns fresh-ticket WebSocket
connections inside the account scope. The service coalesces playback snapshots,
routes remote commands and acknowledgements, and handles handoff deadlines.
Apple and Android withdraw the local snapshot on stop or entry into radio.
Both coordination servers discard the device's replayable snapshots and tell
observers to remove the projection. A pending withdrawal is retried after
reconnect.
Receivers check the playback generation and remember completed command
acknowledgements across socket reconnects. The Rust and Worker servers give
relinquish its own deadline, persist the terminal commit with the ownership
change, and notify both participants. A runtime awaiting the outcome can
retrieve it by transaction ID after a timeout or reconnect.
Apple CoordinationStore uses the core for device operations, snapshot
publication, remote commands and handoffs. Connection settings are scoped to
the admitted account. A saved native registration is imported for the same
recorded account during startup. It acknowledges commands after
playback executes and prepares or relinquishes playback before confirming a
handoff. Platform playback adapters restore the previous snapshot on failure.
Device management and WebSocket ticket requests serialize token rotation and
retry once after an HTTP 401. Android CoordinationManager uses the same RPCs
for registration, device operations, snapshots, and handoffs. It validates
both coordination addresses before saving them and handles invalid saved
configuration during startup. It imports a legacy registration once for its
recorded Subsonic owner and retires the legacy credentials after migration or
explicit forget. Android acknowledges commands
after the Android playback adapter executes them. Before sign-out, Android stops
account observers and calls Playback.clear while the core account is still open.

`Coordination.setAlbumTrackCover`, `getAlbumTrackCovers` and the
`watchAlbumTrackCovers` stream serve the account's "Always use track covers"
albums whether or not coordination is configured.
`Coordination.setShuffleExclusions({kind: "song" | "album", ids, enabled})`,
`getShuffleExclusions` and the `watchShuffleExclusions` stream
(`CoordinationShuffleExclusions {songIds, albumIds}`) do the same for the
songs and albums left out of shuffles; one call marks or clears many ids,
and an empty or over-long key fails the whole call with `bad_message`.
Each namespace is one `kv_snapshots` row
(`coordination.preferences.albumTrackCovers.v1`,
`coordination.preferences.shuffleExclusions.v1`, see
`preference-store.ts`); they move with kept account data and are erased with
the account. The core never feeds the exclusions to the queue itself: hosts
watch them and push them with `Queue.setShuffleSkip` (see "Queue domain").
The play history is one more row (`coordination.preferences.playHistory.v1`),
moved and erased with them, whether or not coordination is configured.
`Coordination.importHistory` takes in what a host kept itself (its limit
counts only for an account without a history); `addHistory`,
`removeHistory`, `clearHistory`, `replaceHistorySongs` and `setHistoryLimit`
edit it, and the `watchHistory` stream gives `{limit, entries}`, newest
first. A song crosses as a JSON string under the Subsonic names: the host's
own on this device, the fields of `HistorySong` from another one. It syncs
over `/v1/history` with `HISTORY_SYNC` by the rules of
`coordination/history.ts` (coordination.md, "Play history").
The service always adds `PREFERENCES` and `HISTORY_SYNC` to `hello`, decodes
`welcome.negotiated` and `preferences_changed`, and runs one preference
sync at a time in the account scope, pushing then pulling each namespace in
turn (coordination.md, "Account
preferences"); a 404/405 marks the connection unsupported until the next
welcome, other failures retry on the heartbeat tick.

## Companion domain

`packages/core/src/companion` serves the optional Companion Server to native
hosts as `Companion.*` RPCs on channel 0 (`index.ts`, `rpcs.ts`).
`companion-shared` (`api.ts`, `models.ts`, `helpers.ts`, `preview-song.ts`,
`acquisition.ts`, `added-songs.ts`)
is browser-safe and shared with the web client: request builders, schemas
that mirror the server's answers, error mapping, pure run and plugin
helpers, and the preview song ID scheme.

- **Connection.** One per device, not per account: `{ url, token }` JSON in
  secure storage under `companion.connection.v1`. `Companion.connection`
  returns the address, whether a token is saved and that key, never the
  token. Hosts build the artifact, library and artwork URLs of their
  Companion screens and the cover art of preview songs themselves by reading
  the key, so the token does not cross the contract either.
  `readCompanionConnection` is the one reader of that record: the
  `CompanionService` (which keeps it in memory and rewrites it on connect
  and disconnect) and Playback (which reads it afresh for each preview it
  loads) both use it.
- **Preview songs.** A Discovery result, staged artifact or library file
  plays as an ordinary queue song: ID `companion-preview:<media path>`,
  cover art ID `companion-preview:<artwork path or provider URL>`
  (`preview-song.ts`). Its album and artist IDs are `companionItemId`s,
  `companion-preview:<item path>`, which lead to the source's own pages
  (`companionItemRef`) and are never covers, and its media path keeps the
  item's web page as `page=` (`companionPreviewWebPage`). None of them holds
  the address or the token. The only
  URL with the token the core builds is the one Playback hands the host
  player when it loads or preloads a preview (see "Playback domain").
- **Transport.** Requests go through the HTTP port with a bearer header;
  answers over 8 MiB are refused. `Companion.watchRun` reads the run, then
  follows `/v1/runs/:id/events/ws` with the token in an `Authorization`
  header. It emits the whole run after each change and log lines. A dropped
  socket reconnects with backoff (1 s, capped at 15 s, 8 tries, reset by any
  message); the server then replays its snapshot, and the core skips log
  lines it already sent. Close code 1000 (run deleted) ends the stream.
- **Uploads.** Plugin archives go through the optional `HostUpload` port: the
  host streams a file it copied into its own temporary folder as multipart
  form data. Without the port, `installPluginArchive` fails with
  `UNSUPPORTED`. Apple mounts it (`HostUploadAdapter`); Android does not
  yet.
- **Native shapes.** Values that can be any JSON scalar (workflow inputs and
  defaults, settings, plugin values) travel as JSON text, and string-keyed
  maps whose order matters become lists. Edits that must say "clear" send a
  JSON object (`changesJson`, `metadataJson`, `valuesJson`) because generated
  optionals cannot encode an explicit null.
- **Explore.** `companionApi.explore`, `feed` and `item` (RPCs
  `Companion.explore`, `Companion.feed`, `Companion.item`) read Explore's
  landing, a section's See all page from its `more`, and a provider's album,
  artist or playlist page (companion-server.md §5.3). Their items are
  Discovery results, which since P1 may be artists and carry `artistId`, `albumId`,
  `releaseDate`, `trackCount`, `trackNumber` and `description` as optional
  keys (older servers leave them out); natively each gets its `previewPath`
  like a search result.
- **Add to library.** `acquisition.ts` has the acquisition schemas and the
  pure rules the clients share: the request for an item, the button's state,
  the item a preview names, and whether two titles agree. `companionApi` has the
  requests; natively they are `Companion.acquisitions`, `acquire` (an item's
  provider, external ID, type and names), `retryAcquisition` and
  `cancelAcquisition` (companion-server.md §5.8). `added-songs.ts` finds the
  library songs for a server without a Navidrome account: it searches by
  `pendingTitles` with the device's sign-in, asks for one scan per item and
  waits for it, and offers the songs to the server, which matches them.
  Natively this is `Companion.findAddedSongs`, the one Companion RPC that
  uses the account's `SessionScope` (without a session it finds nothing);
  the web runs `findAddedSongsAsync` with its own requests.
- **Stations.** `companionApi.stations` and `stationNext` (RPCs
  `Companion.stations`, `Companion.stationNext`) list every provider's
  stations and fetch the next tracks of one (companion-server.md §5.3).
  A request names its station
  on every call, with the session, the tracks played since the last call
  and any feedback; natively the tracks carry `previewPath`. Clients keep
  playing a station by appending these previews to the queue (§9, §10).
- **Plugin actions.** `companionApi.runPluginAction(id, actionId, { inputs,
  step })` runs an action with the values of its `inputs` and answers
  `{ ok, message, next }`; a `next` asks for more fields, sent back with its
  `step` (companion-server.md §5.6). The HTTP schemas default `inputs` to
  `[]` and `next` to null for older servers. Natively an input's default is
  `defaultJson`, and `Companion.runPluginAction` takes `inputsJson` (a JSON
  object) and `step`.
- **Workflow files.** `companionApi.adminWorkflows`, `adminWorkflow`,
  `validateWorkflow`, `saveWorkflow` and `deleteWorkflow` cover
  `/v1/admin/workflows` (companion-server.md §5.6). The web sends YAML or
  the parsed `document` and lets `validateWorkflow` convert between them.
  The native RPCs are YAML-only: `Companion.adminWorkflows` (the shared file
  list), `adminWorkflow` and `saveWorkflow` (`CompanionWorkflowText`, the
  file view plus `yaml`), `validateWorkflow` (`CompanionWorkflowCheck`,
  without `document` and `yaml`) and `deleteWorkflow` (with `force`, as
  `saveWorkflow` has).
- **Errors.** `CompanionError { code, message, status, detailsJson }`: the
  server's code, or a client one (`NOT_CONFIGURED`, `NETWORK`, `TIMEOUT`,
  `INVALID_RESPONSE`, `UNSUPPORTED`, `STORAGE`, `INVALID_INPUT`); status 0
  means no answer arrived.
- **Contract fixtures.** `fixtures/*.json` are real server answers written
  by `companion-server/test/contract.test.ts`; the core tests decode them and
  convert them to the native shapes. See `companion-server.md` to refresh
  them.

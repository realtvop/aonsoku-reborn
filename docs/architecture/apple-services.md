# Apple services (AonsokuKit)

Long-lived native services of the iOS/macOS apps: networking, Tailscale, AudioService, library, lifecycle, platform seams, CarPlay, Siri, lock-screen artwork.

## AppServices, networking, Tailscale, AudioService

- The iOS app owns long-lived native services through
  `AonsokuKit.AppServices`. `NetworkService.shared` is the ordinary HTTP
  request boundary, exposed as `AppServices.network`. Its injectable `HTTPClient`
  values serve authentication, Subsonic APIs/scrobbling, image downloads,
  external lyrics and coordination HTTP. Request profiles preserve the existing
  standard, Subsonic and artwork session policies. Transport selection belongs
  here, rather than in views or individual API clients. AVPlayer, background
  downloads and coordination WebSockets retain their dedicated lifecycles.
  Embedded Tailscale is available only on iOS 18.1 and later; the host app
  retains iOS 16 support. It is never available on macOS: `CTailscale` is an
  iOS-only dependency of the package, so `TailscaleSupport.isAvailable` is false
  there and the routing, readiness and status paths behave as if Tailscale were
  disabled (see the `Platform/` seams in this file). Do not use `@available(iOS 18.1, *)`
  alone to mean "Tailscale can run": that attribute matches every macOS version.
  `scripts/build-ios-tailscale.sh` pins the official
  `tailscale/libtailscale` C runtime and builds the ignored `CTailscale`
  XCFramework for device arm64 and Simulator arm64/x86_64. Prepare it before
  Xcode/SPM resolution; the iOS CI workflow installs Go and caches this artifact.
  `AppServices.tailscale` exposes the iOS 18.1+ actor. Login and server settings
  offer its web authentication and optional user-supplied auth key. Authentication
  uses the system Safari controller and observes node status; auth keys are not
  persisted. Node state lives in protected, backup-excluded Application Support.
  Disabling Tailscale retains this identity; forgetting it removes local keys.
  Tailscale identity is separate from the Subsonic account. Enabled routing sends
  tailnet IPs, .ts.net names, discovered peers and explicitly configured hosts
  through authenticated SOCKS sessions; public targets keep their normal route.
  Accept Subnet Routes defaults on and persists independently of the enabled
  switch, including migration from older configuration. It applies the runtime's
  `RouteAll` preference and matches IPv4/IPv6 destinations against peers'
  control-plane-selected `PrimaryRoutes`. Default routes are excluded; this
  does not select an exit node. Route metadata is not persisted: foreground
  startup, request preparation and a node-owned five-second monitor refresh it,
  including after settings is closed. Disabling acceptance excludes subnet
  prefixes without changing direct tailnet or explicit-host selection.
  In subnet mode, private IPv4/IPv6 targets require Tailscale even before the
  first route map arrives. `ensureReady(for:)` gates requests on a running node,
  an approved target prefix (for literal subnet IPs), and a verified loopback
  proxy. Same-host waits coalesce with independent cancellation and a 20-second
  readiness deadline; absent routes fail explicitly without direct fallback.
  Public requests stay direct. Audio, downloads and WebSockets use the same
  destination gate, including cached HTTP sessions and cold-launch playback.
  Proxy sessions disable failover for matching hosts. Foreground validation
  recreates a reclaimed loopback listener while keeping node state.
  Tailnet audio uses `StreamingResourceLoader` over a proxied foreground
  URLSession, including Range probes and seeking; the AVPlayer item retains
  the loader until disposal. Native downloads to tailnet hosts use foreground
  sessions with persisted request descriptors, including active transfers, so
  a relaunch can retry them. They cannot continue while the app process is
  suspended. Ordinary downloads retain their background URLSession. Download
  bookkeeping uses manager-wide task identities because IDs can collide across
  sessions. Tailnet coordination sockets prepare their proxy configuration
  asynchronously and retain the existing main-thread lifecycle/delegates.
  Library sync wraps HTTP failures with the endpoint name and underlying
  localized error, excluding authenticated request URLs/query parameters.
  Storage settings shows that detail and allows a manual retry; the account
  summary shows sync independently of server reachability. Opening the avatar
  sheet performs an authenticated ping through the normal request boundary;
  only success shows Server Reachable. It never infers server/Tailscale health
  from the system network path. Account/address changes invalidate the result,
  and late or canceled checks cannot publish a status for another session.
  Canceled HTTP requests follow sync's
  cancellation path rather than becoming a network failure.
  Sync publishes a cancellable Waiting for Server Connection phase before its
  first HTTP request. Progress retains the concrete genres/playlists/favorites/
  artists/albums/songs operation rather than only the tier label. Playlist
  detail progress starts at 0/total and advances after each item; transport,
  authentication and server-unavailable failures abort promptly instead of
  being swallowed across every playlist. Sync-scoped network diagnostics log
  endpoint, actual direct/Tailscale route, elapsed time and error domain/code,
  excluding authenticated URLs and queries; no automatic timeout retries occur.
  Ordinary requests also retain bounded `Network` diagnostics, and login/server
  address probes use `Server`. Failures record the original error domain/code,
  nested error codes, caller cancellation and sanitized scheme/host/port plus a
  known Subsonic endpoint. Never interpolate NSError descriptions/userInfo,
  full URLs, query parameters, URL user-info or encoded loader paths into these
  diagnostics. `Audio` identifies loader/tasks, preparation/HTTP failures and
  AVFoundation/loader cancellation; `Tailscale` records proxy-session creation
  and the reason for node/session invalidation. These logs diagnose failures;
  they do not add retries or suppress failed user operations.
  The readiness deadline expires independently of a still-pending probe. Literal
  tailnet IPs also require a known peer map entry before proxy dispatch, avoiding
  tsnet's system-dial fallback for an unknown peer during startup.
  Ordinary signed Subsonic HTTP requests use `ServerURLFallback` to retry the
  other configured address once on connection failures (and read-only requests
  on timeouts or HTTP 502/503/504). Read attempts with a backup use a 10-second
  primary timeout. Login/address-edit probes keep testing their exact address.
  Cancellation and authentication failures do not switch servers; potentially
  executed writes are not replayed. Successful switches update Keychain, the
  saved account and SessionStore without changing library ownership. New stream
  resolutions read current credentials without a 30-second address cache.
  Fallback wraps per-address transport selection: both the active and alternate
  URL independently pass through Tailscale readiness. A pre-dispatch connection
  readiness failure may try the configured alternate, but must never retry the
  same private URL directly. Exact-address login/edit probes bypass fallback.
  Sync observes preparation within each actual HTTP attempt, restoring its
  current operation/progress afterward; it does not pre-gate an obsolete primary
  URL before fallback can select the active or alternate address. SessionStore
  retains both active-URL notifications and generation-checked server probes.
  `AudioService` no longer has a song queue, queue persistence or scrobbling:
  the core owns song playback (Queue/Playback RPCs, scrobble delivery, queue
  restore). `AudioService` keeps the long-lived `AVQueuePlayer` for native
  radio (staged `PlaybackRecoveryController` seek/reload fallback, sleep
  timer, interruptions, route changes), the host of the core's AVPlayer
  executor (`corePlayerBackend()`, `corePlayerItem(_:)`,
  `legacyCorePlayerItem(_:)`/`rejectLegacyCoreFile(_:)`, Now Playing and
  lock-screen artwork for core songs through `publishCoreNowPlaying`),
  volume and ReplayGain, downloads and the audio cache, and the CarPlay entry
  points (`carPlaySnapshot`, `performCarPlay`, `playCarPlayLibrary`, which
  forward to `corePlayerStore`). There is no `usesCorePlayback` flag: the
  production `AppServices` always builds the core bridge. `AudioService.load`
  accepts radio sources only. System media commands reach the core through
  `startReceivingCoreCommands` (`HostSystemMediaAdapter`); the native handler
  `AudioService` registers serves radio (play, pause, toggle) and answers the
  other commands as failed. The app's progress and lyrics share a
  presentation clock sampled from `AVPlayer` and corrected for the audio
  session's current AirPlay latency while playing.
  `LegacyPlaybackState` only reads, adopts (`adoptPlaybackState`, used by the
  Electron migration) and clears the queue the pre-core native player kept in
  `playbackState`/`queueState`; `PlayerStore.startCoreObservation` imports it
  into the core once and clears it.
  Library queue entries use account-scoped `LibraryMediaReference` identities
  encoded as `aonsoku-media://stream?id=...`, with optional transcoding/stream
  parameters. `QueueSong` normalizes old authenticated Subsonic stream URLs at
  construction, dictionary import and Codable restoration, keeping credentials
  and temporary transport/proxy URLs out of queue persistence and snapshots.
  `NativeSourceResolver` prefers usable local audio, then builds authenticated
  requests from the active credentials only when resolving the source. External
  audio URLs retain their original addresses. PlayerStore builds library queue
  entries without first generating authenticated URLs; account/server ownership
  remains governed by AppModel's existing library identity boundary.
  Recovery attempts have their own progress deadline, so a resumed stream
  with no further stall notifications still reaches reload. Pausing cancels
  pending and in-flight recovery through an attempt revision. The service keeps
  the intended resume position across a pause even while a replacement item
  is unready. Resuming a failed item enters reload recovery immediately
  instead of waiting for a new stall notification. A reload request replaces
  level-1 seeks still waiting or under way instead of waiting for them to run
  out. Reload keeps the saved position and waits for the replacement item's
  `readyToPlay` status before seeking with a completion handler. Failed items
  retry, and never-ready items remain bounded by the recovery attempt's
  progress deadline; late readiness cannot resume a canceled or expired
  attempt. Loads with a start time use the same readiness gate.
  Native player controls and artwork reflect playback intent: automatic loads
  and recovery keep the pause action and expanded artwork, while the playback
  clock stays stopped during buffering. Paused loads remain paused.
  After 800ms of buffering while meant to play, the full player's progress
  track shows the moving stripes every player shares over the part still to
  play (`BufferingTrackStripes`, standing still under Reduce Motion and hidden
  while the track is dragged); the pause action stays. The mini player and
  the iPad and Mac player bars show no buffering sign.
  `PlaybackSettings.estimateContentLength` defaults to true and can be disabled
  in native Playback settings. Authentication stream URLs, queued/restored
  Subsonic URLs, recovery loads and downloads read the persisted setting for
  each new request; existing transfers are not restarted by a setting change.
  The core's AVPlayer executor (`PlatformCoreAudioPlayer`) owns song
  buffering, preloading of the next item, the end-of-stream tail rule
  (`QueueEndOfStreamPolicy`) and stream recovery (it reports the end of a
  load once, and a seek re-arms that, since repeat-one seeks the same load
  back to the start). A stream shorter than its estimated length leaves
  AVPlayer waiting at the end instead of reporting it: when playback itself
  runs dry within a second of the end, the executor ends the song once the
  audio left would have played and never reports that wait as buffering
  (`playOutTail`). Waits a seek led to, or with more loaded ahead, go through
  the slower one-second checks. The executor uses a usable cached or
  downloaded file from `NativeSourceResolver` for a song when one exists and
  asks `AudioService` to reject a cached file that fails to play. Cache
  resolution skips empty files and files rejected by playback. Downloads reject
  empty payloads and text/JSON/XML error responses before publishing cache
  files. Arbitrary local files are not deleted by recovery.
  Local files open with precise timing (`AVPlayerItem.forPlayback`): a
  transcode written through a pipe carries no length, and AVPlayer's guess from
  the bit rate at its start freezes the progress short of the real end and
  sends seeks to the wrong place.
  Navidrome answers a transcode it has not finished caching with
  `Accept-Ranges: none` and an estimated length, so such a stream can only be
  sent from its beginning; AVPlayer then lists no `seekableTimeRanges`, stalls
  for good once the connection is gone, and its clock there proves nothing. The
  executor therefore refuses to play on (`cannotResume`) any stream an
  interruption has hit, and an unseekable one after 30 seconds of pause, and
  the core loads the song again at its position: from the local cache when the
  stream's cache fill has finished, else from the server, which can seek a
  finished transcode. When the new response is unseekable too, the executor asks
  for a transcode starting there (`timeOffset`, only if the server lists the
  `transcodeOffset` extension, because others would play from the start) and
  adds `itemOffset` to the clock, duration and buffer it reports. That request
  drops `estimateContentLength`: the estimate covers the whole song, and
  AVPlayer stalls when a response closes short of it. A waiting stream that
  receives nothing for 20 seconds reports an error. SwiftUI reads
  `@Perceptible` stores created by `AppModel` through Perception, which
  backports property-level observation to iOS 16. View bodies and escaping
  reader, row and presentation builders use `WithPerceptionTracking`; views
  do not locate services through a bridge or open the database directly.
## Library, AppModel, lifecycle

- The unified core is mandatory on Apple: `AppServices` always builds the
  `CoreRuntimeBridge` and stores read it through `coreLibrary`/`coreSubsonic`
  accessors; there is no native Subsonic client (`SubsonicAPI`,
  `SubsonicHTTPClient` and the Swift lyrics parser are gone) and no
  `core == nil` fallback. Library reads, favorites, playlists, radios, server
  info, user, scans and lyrics go through the core's Library, Subsonic, Session
  and Lyrics RPCs; core failures map to `SubsonicAPIError`. `LibraryService`
  keeps only host duties: the one-time import of an existing GRDB library
  (`initialize()`, `HostSqlAdapter.stageLegacyLibrary`), the lyrics host
  storage, the cover/avatar disk cache, cache metadata and account erase. The
  GRDB read repositories and record-to-model mapping were removed; native UI
  must not open `DatabaseManager` or construct repository types directly.
  User avatars load through `ArtworkProvider`: decoded memory first, then a
  sufficiently sized, decodable file in the shared image cache, then an
  authenticated avatar download. Existing files with unknown sizes are reusable.
- `PlaylistsStore` reloads its list after every edit and after each library
  sync (`AppModel.librarySyncCompleted`). Song removals carry the song ID seen
  at each position (`PlaylistEntry`); the store reads the playlist from the
  server first (`Library.refreshPlaylist`) and, if a position holds another
  song, removes nothing, reloads and throws `PlaylistChangedError`
  (`playlist.form.changed`). A created playlist whose description or
  visibility fails to save throws `PlaylistSettingsNotSavedError`. Edits to a
  downloaded playlist go to `DownloadsStore.playlistEdited` (marker song list,
  added songs downloaded, removed songs released unless another download
  keeps them) and a deletion to `playlistDeleted`.
- `AppModel` persists an iOS library-owner identity (primary server URL plus
  username). Sign-out resets observable account stores while retaining
  same-account offline data; activating a different account first clears
  server metadata, playback/history state, downloads, artwork, pins, and
  lyrics selections plus the legacy coordination tokens (`LegacyCoordinationRegistration`) so the singleton
  service graph cannot leak prior-account content. Sign-in never erases another
  account's library without the user confirming: `AppModel` holds a
  `pendingAccountSwitch` request (stored under
  `session.pending-account-switch.v1`, so it survives a relaunch) until the
  user erases or keeps the library or cancels. Changing the primary server
  in Settings goes through this same decision before the library is reused;
  matching credentials do not prove two servers are identical. Server identity
  preserves the URL scheme and user-name case. Restarting the same account resumes its
  preserved coordination registration after sign-out.
- `AppLifecycleService` is the App/Scene lifecycle boundary shared by the iOS
  host and `AppServices`. It starts audio once, forwards the
  background/foreground/termination transitions (a Mac app activation change
  never counts as a background transition) and routes background URLSession
  relaunch callbacks to the audio download manager. WebSockets use a normal
  URLSession because iOS background sessions are reserved for transfer tasks;
  downloads use `github.realtvop.aonsoku.audio.downloads` and survive relaunch.
  Track downloads run in the core's Offline queue: `DownloadsStore` hands it
  the Storage setting (1/2/4/8 at once, 2 by default) in the offline policy, at
  start and whenever the setting changes. The older `NativeDownloadManager`
  follows the same setting, but nothing queues new tracks in it any more; it
  only finishes transfers an earlier version left. Its waiting request descriptors are persisted
  under `audio.downloadQueue.v1` without credentials; launch/session reconnect
  restores them after enumerating existing transfers, before filling free slots.
  Increasing the limit fills slots immediately; decreasing it lets running
  transfers finish before admitting more. Completion, failure and cancellation
  all advance the same queue, including explicit, smart and cache-repair downloads.
  The Swift package owns `AonsokuKitTests`, which exercises
  shuffle start-index math, staged playback recovery, source/cache and
  download behavior, handoff and coordination contracts, auth and
  HTTP behavior, preferences, event contracts, typed library queries/sync,
  lifecycle transitions, the `AppServices` graph, stores, and legacy payload
  compatibility. The tests use injectable AVPlayer, URLSession, time,
  file-system, database, and
  lifecycle boundaries and do not require real network access. The test script
  parses its `.xcresult` and requires a non-zero executed test count;
  `build-ios.yml` preserves that result bundle before packaging, and the tag
  release workflow calls it to attach the unsigned native iOS IPA.
  The build and TestFlight workflows select the latest stable Xcode installed
  on GitHub's `xcode-27` runner before running native scripts or archiving.
- Song covers have one rule, `SongCoverPolicy` (with
  `AlbumTrackCoverStore`, `Stores/AlbumTrackCoverStore.swift`): the album
  cover when "Always use album covers" is on and the album is not one of
  the account's track-cover albums, which the store mirrors from the core's
  `watchAlbumTrackCovers` (started in `activate()`, reset with the account
  stores). `SongArtwork`, the player palette, queued songs (`QueueSong`),
  CarPlay (through an `AlbumTrackCoverSnapshot`), the Now Playing widget and
  cover pre-caching use it; items already queued keep their baked cover id.
- The play history (`ListeningHistoryStore`) mirrors the core's
  `watchHistory` the same way. Every edit shows at once and goes to the core
  in order; what the core reports shows when none is on its way. `start()`
  first hands over what the native `playHistory` table holds (older versions,
  the desktop app's migration) with `Coordination.importHistory` and clears
  the table. The limit is the account's: `HistorySettings.maxSize` follows it
  both ways. `erase()` drops this device's part when the account's data is
  erased; only `clear()` clears the account's other devices too.
- "Skip when shuffling" marks (`ShuffleExclusionStore`,
  `Stores/ShuffleExclusionStore.swift`) mirror the core's
  `watchShuffleExclusions` the same way (started in `activate()`, reset with
  the account stores; `set(_:ids:enabled:)` writes several ids in one
  `setShuffleExclusions` call, shows the change at once and rolls back with a
  toast on failure). The device setting
  `PlaybackSettings.shuffleSkipInPlaylists` (imported from the web
  `settings.shuffle.skipInPlaylists`) is not synced. `AppModel` hands both to
  the core with `PlayerStore.setCoreShuffleSkip` (`Queue.setShuffleSkip`)
  after `player.start()` and on every change, because the core starts each
  account's queue with nothing skipped; the core then drops marked songs at
  each shuffle. Swift only picks the shuffled start song:
  `NativeShuffleEngine.pickRandomStartIndex(isEligible:)` with `ShuffleSkip`,
  whose `applies(to:)` mirrors the core's `shuffleSkipApplies` (albums never,
  playlists with the setting, Favorites, artists, genres and no source
  always), for local starts and for the index sent to a remote device. The
  menu item is a check in `SongMenuItems`, `SongSelectionMenuItems`,
  `AlbumMenuItems`, the UIKit `PlayerMenus` and the AppKit `MacSongMenu` and
  queue selection menu; a song of a marked album shows it checked and
  disabled, and Companion previews never get it.
- Reaching the server: `NetworkMonitor.isOnline` is the network path,
  `isServerReachable` the answer of the account's server
  (`LibraryRepository.isServerReachable`, an authenticated ping), and
  `canReachServer` both. It is asked when an account activates, when the
  network path changes, after a `LibraryRepository` request got no answer, and
  every 15 seconds while it does not answer and the app is not in the
  background. While it cannot be reached, `PlayerStore.isSongAvailable` holds
  only for songs `DownloadsStore.isKept`, Companion previews and a controlled
  device's queue: song and queue rows (CarPlay's too) dim the others and
  refuse them with a toast (`refuseUnavailable`), and a list starts at its first
  song that is kept. `PlayerStore.passServerState` tells the core
  (`Playback.setServerReachable`, with the IDs of audio files only the old index
  knows), and `PlaybackState.serverReachable` comes back into the monitor. The
  core does the skipping; the store announces it when `offlineSkips` grows.
## Companion Server

- `CompanionStore` (`Companion/CompanionStore.swift`, `@Perceptible`,
  created by `AppModel`) is the app's only way to the optional Companion
  Server, over the core's `Companion.*` RPCs (`AppServices.coreCompanion`;
  the codegen names the client `rpcCompanion`). There is no Swift HTTP client
  for its API. It holds the connection, capabilities and status, search,
  workflows, runs (and the runs open on screen, followed with
  `Companion.watchRun`, with their last 2,000 log lines), library files,
  services, server settings, plugins and workflow files (list, read,
  validate, save and delete as YAML). Its answers are guarded by a
  generation counter, so a late answer for an old connection is dropped.
  `AppModel` starts it after coordination when an account activates and
  resets it on sign-out; the connection itself belongs to the device and
  stays in the core's secure storage. Runs started or retried here are
  watched until they settle and announced through `ToastCenter` (review,
  finished, failed) unless their page is open.
- `CompanionFailure` turns any generated `Companion.*` error into code,
  message, status and details, and maps the codes a person can act on to
  the web's translations (`message(_:)`); `CompanionJSON` reads and writes the
  JSON text fields of the native shapes.
- Media URLs are built on the device: `mediaURL(_:)` reads `{ url, token }`
  from secure storage under the key `Companion.connection` names and adds
  `?token=` only on the server's own origin. They are built only to load
  artwork and never reach the queue, history, logs or system media.
  `artworkData(_:)` loads cover art over `NetworkService`'s artwork client
  (Tailscale included) into a memory cache keyed by the path, never by the
  URL with its token.
- `HostUploadAdapter` (`Core/`) serves the opt-in `HostUpload` port: it sends
  only a regular file inside the app's temporary folder (no symlinks, at most
  512 MiB), writes the multipart body to a temporary file, and uploads it
  through `NetworkService.streamingSession` with the core's redirect policy
  (none followed) and deadline. `CompanionStore.installArchive` copies the
  picked file there first and deletes the copy afterwards.
  `HostUploadAdapterTests` pins the folder rule.
- Previews play as ordinary songs through the core's Queue and Playback
  RPCs and `AudioService`; there is no separate preview player.
  `CompanionPreviewSong` (`Companion/CompanionPreviewSong.swift`) mirrors the
  core's preview-song scheme: song ID `companion-preview:<media path>`, cover
  art ID `companion-preview:<artwork path or provider URL>`, neither ever
  holding the address or token, and `Song.isCompanionPreview`. Album and
  artist IDs (`itemId`, read by `itemPage(of:)`) lead to the source's pages;
  `SongCoverPolicy` and the Siri donation leave them out. `webPage(of:)` is
  the item's page at the source. `LyricsStore` loads a preview's lyrics like
  any song's; the core leaves out the lookup by ID.
  `PlayerStore.playCompanionPreviews` replaces the queue with a page's list
  through the standard replacement confirmation, toggles the song
  already current, and first stops controlling another device
  (`RemotePlaybackSource.stopControlling`) when the list holds a preview.
  The list may mix previews and library songs; `shuffleCompanionPreviews`
  shuffles one, and `enqueue` takes previews. The
  core builds the token URL when it loads the song; `AudioService` routes it
  like any stream (the Tailscale resource loader when the host needs it,
  logs that name only the host) and never serves it from the legacy cache.
- `CompanionStore+Library.swift` adds source items to the library:
  `addToLibrary` starts a `Companion.acquire`, `acquisitions` are polled
  every 2 seconds only while one is under way, and `addState(of:)` is what
  every button shows. When one arrives, `libraryArrived` runs an incremental
  sync (`LibrarySyncStore.syncArrivals()`, once more after a sync already
  under way) and Explore's cache expires. `librarySong(for:)` looks up the
  song of a result's `librarySongId` through `LibraryService`.
- Previews stay on the device, except that a source's song enters the
  account's play history (`ListeningHistoryStore`), where
  `AppModel.keepCopiesInHistory` puts the library's copy in its place once
  there is one (`CompanionStore.libraryCopies`); favorites,
  downloads (`DownloadsStore.enqueue`), queue enrichment, `coreSongs` and the
  Siri album donation skip them. `CoordinationStore.updateCoreSnapshot`
  withdraws the published snapshot while the queue holds a preview: the
  core's export is null then, and since a null export can also be a song
  still loading, it asks the core's queue (`Queue.getState`) before keeping a
  snapshot; offline it withdraws on `PlayerStore.holdsCompanionPreview`, so a
  reconnect never resends a library snapshot. A handoff that would take the
  queue away is cancelled.
- Preview covers load through `CompanionPreviewArtwork`, which `AppModel`
  points at `CompanionStore.artworkData(_:)`: `ArtworkProvider` (every cover
  view and the widget), `AudioService`'s Now Playing artwork and
  `HostSystemMediaAdapter`'s projection hand the system image bytes, never a
  URL. `ImageCacheManager` refuses preview IDs, so they never reach the
  Subsonic server or the cover cache, and the immersive lock-screen artwork
  is not prepared for them.

## macOS support and platform seams (Platform/)

- `AonsokuKit` builds and passes its tests natively on macOS 15 (`cd
  ios/AonsokuKit && swift test`, `platforms: [.iOS(.v16), .macOS(.v15)]`) as the
  library of the macOS app target, with no behavior change on iOS 16+. The iOS
  target, its scheme and CI are unchanged. Everything that
  differs by platform sits behind a small injectable abstraction in
  `Sources/AonsokuKit/Platform/`; the rest of the package does not scatter `#if`
  or touch UIKit/AppKit directly. `PlatformBoundaryTests` fails when
  `UIApplication`, `NSApplication`, `AVAudioSession`, `MPVolumeView`,
  `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter`, `BGTaskScheduler`,
  `NSBackgroundActivityScheduler`, `os(iOS)`, `os(macOS)`,
  `canImport(UIKit)`, `canImport(AppKit)`, `canImport(CTailscale)` or an import of
  UIKit, AppKit, MediaPlayer, BackgroundTasks or CTailscale appears outside
  `Platform/` and the UIKit-only `Debug/` folder. Its `allowedFiles` names the
  files that keep conditions of their own (the CarPlay templates and the
  lock-screen artwork pipeline), and the test also fails when a
  listed file no longer needs it. Add the next platform difference to
  `Platform/`, not inline.
  The seams:
  - `PlaybackAudioSession` (`SystemAudioSession`, `PlatformAudio.makeSession()`):
    iOS wraps `AVAudioSession` (category, activation, interruptions, route
    changes). macOS has no session: configure/activate are no-ops, nothing
    interrupts, and `pausesWhenOutputDisappears` is true, so `AudioService`
    pauses on `.oldDeviceUnavailable` itself, in the foreground or background,
    before its foreground-only publishing guard. `AudioRouteMonitor` produces
    those route changes from `CoreAudioOutputSource` (default output device,
    its data source and the output device list), and `AudioRouteClassifier`
    names a snapshot change with the iOS route vocabulary (headphones out,
    device gone, device added, user override). A 2-second recent-defaults grace
    period absorbs CoreAudio's out-of-order notifications, at the cost of
    reporting a device that stops being default and vanishes within it as lost.
  - `OutputVolumeControlling` (`PlatformAudio.makeVolumeControl()`): iOS
    `SystemVolumeControl` drives the system volume through the hidden
    `MPVolumeView` slider and reports a `playerGain` of 1. `PlayerStore` reads
    the initial iOS output volume when it subscribes to `AudioService` and
    follows system volume events during both song and radio playback. macOS
    `AppVolumeControl` owns an app-level volume persisted as `audio.appVolume.v1`
    with `playerGain` equal to it. `AudioService` multiplies `playerGain` into
    `AVPlayer.volume` together with ReplayGain (`applyReplayGainScale`), so the
    volume survives ReplayGain changes and applies to songs loaded later. The
    volume HUD flag and the host view of `start(volumeHostView:)` only matter on
    iOS.
  - `ApplicationLifecycleObserving` (`SystemApplicationLifecycle`): the
    `didEnterBackground`/`willEnterForeground` events come from `UIApplication`
    on iOS and from `NSApplication` resign/become-active on macOS.
    `PlatformApplication.isInBackground`
    is always false on macOS, because a Mac app keeps running and playing while
    another app is frontmost.
  - `TailscaleRuntime` (`TailscaleRuntimes.platform`, `TailscaleSupport.isAvailable`):
    `LibTailscaleRuntime` where `canImport(CTailscale)` (iOS), otherwise
    `UnavailableTailscaleRuntime`, which throws `TailscaleUnavailableError`.
    `EmbeddedTailscaleNode` keeps its API on both platforms. `TailscaleRouting`
    takes `isRuntimeAvailable`, so a saved "enabled" preference never routes or
    requires Tailscale on macOS, and `TailscaleService` reports a disconnected
    status instead of failing.
  - `PlatformImage`/`PlatformView` (`UIImage`/`NSImage`, `UIView`/`NSView`)
    with `make(cgImage:)` and `platformCGImage`, used by `ArtworkProvider`;
    `ObservationToken`, the idempotent cancel handle every observation returns.
  - `PlatformDisplay` and `PlatformMemory` (`Platform/DisplayMetrics.swift`): the
    screen's native size and name, the scope the lock-screen artwork's request
    records are kept under, and the memory left for depth estimation.
  - `StorageLayout` (`PlatformStorage.current`, `Platform/StorageLayout.swift`):
    where every file lives; see "Mac and Electron on one Mac" in apple-mac.md.
    `PlatformStorage.supportsLegacyWebImport` is false on macOS (Capacitor never
    shipped there, so no WebView is opened looking for its data) and
    `supportsDesktopDownloadsImport` is true only there.
  - `DesktopDataLocator` (`Platform/DesktopDataLocator.swift`): finds the Electron
    desktop app's `userData` and `AudioCache` as a `DesktopDataLocation`; nil on
    iOS, and in a DEBUG run that sets `AONSOKU_DATA_ROOT` but names no scratch
    desktop app.
  - `SystemMediaSession` (`PlatformSystemMedia`, `Platform/SystemMedia.swift`):
    `AudioService` describes the song with `SystemNowPlayingInfo`, reports a
    `SystemPlaybackState` and receives `SystemMediaCommand`s. `MPNowPlayingInfoCenter`
    and `MPRemoteCommandCenter` appear only in `MediaPlayerSystemMedia` (iOS
    and macOS), which also hands over the lock-screen artwork. A Mac has no
    surface for that artwork: `PlatformSystemMedia.offersImmersiveArtwork` is
    false there, `LockScreenArtworkOptions` starts disabled and
    `ArtworkPreferences.isAvailable` hides its settings. A Mac test process gets
    `DetachedSystemMedia`, so no test can take the user's real Now Playing slot
    or media keys.
  - `PlatformDevice.coordinationPlatform` (`Platform/DeviceIdentity.swift`): the
    platform name this build registers with, `capacitor-ios` on iOS and `macos`
    on the Mac.
  - `SystemPowerEventSource` (`PlatformPower`, `Platform/SystemPower.swift`):
    `NSWorkspace` will-sleep/did-wake on the Mac; `NoPowerEvents` on iOS and in
    a Mac test process, which must not react to the machine it runs on sleeping.
    `PlatformPower.reconnectsOnNetworkPathChange` is true only on macOS.
  - `DebugViewController` and the `AVAudioSession` half of `DebugDataProvider`
    exist only where UIKit does; the rest of `DebugDataProvider` and
    `NativeLogger`'s entries are public for the Mac debug window.

  Only `PlatformBoundaryTests` and `StorageLayoutTests` are kept for these
  seams; route, volume, power, scheduling and Now Playing behavior are checked
  by hand on a device or Mac.

## iOS lock-screen artwork

AonsokuKit Audio/LockScreenArtwork*.swift owns iOS 26 immersive static/animated artwork (off by default; `immersiveEnabled` opts in), DAV2 FP16/P8/P6 model downloads, resource policy and the leased video cache. Earlier systems retain normal artwork. ArtworkPreferences exposes SwiftUI model/video management; original-quality image publications must not be overwritten by thumbnails. AudioService prepares immersive artwork for local system media. Run `node scripts/check-ios-strings.mjs`.


## Native iOS System Media Suggestions

When core playback starts playing a song from a different album,
`PlayerStore` asks `AudioService.donateSiriAlbum(for:)`, which uses
`Platform/SiriAlbumSuggestions.swift` to donate a SiriKit Play Media interaction
on iOS. The donation takes the album name and artist from the playing song. The macOS implementation reports the feature unavailable. The iOS
implementation uses the shared artwork cache and scopes the album identifier
to the signed-in server and user.
`MediaSuggestions.intentdefinition` enables container-only suggestions.
App Store validation (ITMS-90626) needs its intent description, the matching
`en.lproj/MediaSuggestions.strings`, and an example phrase in
`en.lproj/AppIntentVocabulary.plist` for every intent in `INIntentsSupported`.
Keep the definition itself out of `Base.lproj`: Xcode then compiles it twice
and the Mac target can no longer exclude it.
`SiriMediaIntentHandler` plays a selected album, search results, the
restored queue or favorite songs through `PlayerStore` and the core library. iOS decides when and where it shows
suggestions, including the idle Now Playing controls.

## Native iOS Now Playing widget

The `AonsokuWidget` app extension (iOS only, bundle
`github.realtvop.aonsoku.widget`) shows the current or last played song in
small, medium and Lock Screen rectangular sizes. It does not link
AonsokuKit: the app and the widget share only `AonsokuWidgetShared/`
(compiled into both targets) and the App Group
`group.github.realtvop.aonsoku`, which both entitlements files and
`AonsokuWidget.entitlements` declare. `NowPlayingWidgetPublisher` (app,
excluded from the Mac target) observes `PlayerStore.currentSong`,
`isPlaying`, the signed-in account and the app language, writes
`now-playing-widget.json` plus a 300 px JPEG cover into the group container
and reloads both widget kinds. The snapshot carries the widget's strings
(`native.widget.*`) in the app's language, because the extension cannot read
the translation files. Signing out clears it; radio leaves the last song,
paused. The widget's background is the full-screen player's
(`NowPlayingBackground`): the publisher mixes the dark theme's background
with the cover palette's average at `nowPlayingColorIntensity` and stores the
resulting sRGB color in the snapshot, so changing that setting recolors the
widget too. Every widget size, spacing and color lives in
`AonsokuWidget/WidgetMetrics.swift`.

- iOS 17+ shows `NowPlayingWidget` (`AppIntentConfiguration` with the
  option-less `NowPlayingWidgetIntent`) with a play/pause button. The button
  runs `ToggleNowPlayingIntent`, an `AudioPlaybackIntent`, so the system
  performs it in the app process (launching it in the background when
  needed) and the app never comes to the front. `NowPlayingWidgetControl`
  exists once per target: the app's version waits up to five seconds for the
  app model and the core's restored queue, then pauses or resumes through
  `PlayerStore`; the extension's version is empty.
- iOS 16 gets `NowPlayingLegacyWidget` (`StaticConfiguration`, no button,
  a Recently Played / Now Playing label). On iOS 17+ it lists no families, so
  only the interactive widget appears in the gallery.
- Smart Stack: each timeline entry carries a `TimelineEntryRelevance`
  (1 while playing for up to an hour, 0.4 for 15 minutes after a pause, then
  0), and the app donates `NowPlayingWidgetIntent` through
  `IntentDonationManager` when playback starts, at most every ten minutes.
  The system decides whether to rotate the widget forward.

## Native iOS CarPlay

CarPlaySceneDelegate registers the system CarPlay scene. AonsokuKit/CarPlay
uses the admitted account's Library and Offline queries for browsing and
selection, all through the core; before the first sync the lists are empty. AudioService and PlayerStore route selections to the shared
playback queue. Queue rows carry occurrence indices and revisions. Selections
have a 15-second deadline, and cancellation releases row completion
immediately. Remote projection disables transport. Default signing uses
CarPlay.entitlements. Builds without the capability can set
`AONSOKU_ENTITLEMENTS=Aonsoku/Resources/App.entitlements`.

The default `UIApplicationSceneManifest` enables multiple scenes for the
iPhone UI and CarPlay. The iPad-specific `UIApplicationSceneManifest~ipad`
limits Aonsoku to one window while keeping normal iPad window resizing.


## Apple Continuity Handoff

Apple Handoff is separate from the coordination service's playback handoff. The
Apple targets publish a player-only `NSUserActivity` through
`AppleHandoffService`. Its versioned payload carries the current song ID,
position, context and user queue IDs, current index, shuffle and repeat state.
The source device keeps its own playback state. The receiving device restores a
paused local player and only starts after the user presses play.

The activity never carries credentials, coordination tokens, signed media URLs,
local file paths or full song metadata. The receiving device resolves song IDs
through its own `LibraryService` and account, using the core library's ID filter
so restoring a queue does not scan the complete local library. The v2 compact
payload has an explicit version, compression algorithm and feature bitfield.
Its de-duplicated ID table stores decimal IDs as varints, 32-character
hexadecimal IDs as 16 raw bytes, and other IDs as bounded UTF-8 strings. A
small optional case-mask section preserves uppercase hexadecimal IDs without
changing the compact representation for the usual lowercase IDs. A
context-only queue with unique IDs stores the table order and current index
without a second context index array. Brotli is selected when it produces the
smallest payload, with zlib and LZFSE available as native fallbacks. The
legacy v1 zlib and JSON decoders remain available for activities already in
the wild.

The old 2.8 KiB target is retained as a useful size for short queues. Random
128-bit IDs have an information lower bound that makes 1,000 exact IDs larger
than that target, so v2 permits a 20,000-byte activity payload for exact queue
restoration. A payload that exceeds this extended cap is reduced to the
current song plus as many following context songs as fit, then expands toward
earlier context songs while preserving order and the current index. User queue
entries are retained as far as the budget allows, while restore history is
dropped during truncation. The result is marked as a partial queue restore.
iOS receives activities through the scene continuation and
cold-start connection options. macOS receives them through `MacAppDelegate`.
The activity type is registered in both Apple target `Info.plist` files.
Incoming activities are retained until the account and core playback services
are ready. Restoration is retried while the app is active so a cold-launch
activity is not lost when the first player import runs before core startup.
Whenever an Apple Handoff activity opens or reaches the app, a successful
restore opens the full player presentation on iPhone, iPad and Mac. A reduced
queue still opens the player when the current song restores. Pending imports
are serialized so the receive callback and retry timer cannot restore the same
snapshot concurrently.

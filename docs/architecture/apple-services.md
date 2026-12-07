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
  `AudioService` owns a long-lived `AVQueuePlayer`,
  the queue, downloads, scrobbling, playback persistence, system media
  controls, direct-stream background caching, and staged
  `PlaybackRecoveryController` seek/reload fallback.
  When iOS leaves AirPlay, `AudioService` reopens the current song on the
  local route so the seekable range can include its beginning again. It
  holds the media position during the reload, seeks when the item is ready,
  and respects the latest seek and play/pause intent. The app's progress
  and lyrics share a presentation clock sampled from `AVPlayer` and corrected
  for the audio session's current AirPlay latency while playing. Seeks, route
  changes and playback state changes refresh that clock immediately. Playback
  persistence and handoff use the media timeline.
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
  is unready. Resuming a stream with lost buffers, a failed item or a lost seek
  position enters reload recovery immediately instead of waiting for a new
  stall notification. A reload request (a failed item, or a cached copy that
  has just completed) replaces level-1 seeks still waiting or under way
  instead of waiting for them to run out. Reload keeps
  the saved position and waits for the replacement item's `readyToPlay`
  status before seeking with a completion handler. Failed items retry, and
  never-ready items remain bounded by the recovery attempt's progress deadline;
  late readiness cannot resume a canceled or expired attempt. Initial and
  queue loads with a saved start time use the same readiness gate.
  Queue loads publish that position from the first loading update until the
  seek completes, including when playback resumes after launch.
  Native player controls and artwork reflect playback intent: automatic loads
  and recovery keep the pause action and expanded artwork, while the playback
  clock stays stopped during buffering. Paused loads remain paused, and a pause
  during a pending initial seek prevents its completion from starting playback.
  Switching tracks in the active queue keeps the current playback intent,
  including while paused or buffering. Starting playback from the library
  still requests autoplay.
  After 800ms of buffering while meant to play, the full player's progress
  track shows the moving stripes every player shares over the part still to
  play (`BufferingTrackStripes`, standing still under Reduce Motion and hidden
  while the track is dragged); the pause action stays. The mini player and
  the iPad and Mac player bars show no buffering sign.
  `PlaybackSettings.estimateContentLength` defaults to true and can be disabled
  in native Playback settings. Authentication stream URLs, queued/restored
  Subsonic URLs, recovery loads and downloads read the persisted setting for
  each new request; existing transfers are not restarted by a setting change.
  Buffer-range mismatches normally recover at the current position instead
  of seeking to zero.
  Once queued playback has consumed both a positive server-reported duration
  and the end of all loaded ranges (which must reach that reported duration),
  a buffer mismatch, empty-buffer stall or failed ending finishes through the
  normal queue/repeat/sleep path without seek/reload retries. Both count as
  consumed within a second: durations are whole seconds, and a player that
  ran out of data stops a little short of what it loaded. Buffered audio
  beyond the reported duration continues playing; unknown durations, missing
  ranges and mid-track stalls retain recovery. A pending recovery also checks
  this tail condition before seeking or reloading, and finishing cancels it.
  Cache resolution skips empty files and files rejected by playback. Failed,
  truncated or repeatedly stalled local items fall back through source
  resolution instead of reloading the same cache; one cache repair download
  is allowed per song/load. Completed replacements clear the rejection.
  Known positive library durations detect truncated local items with a
  rounding/container tolerance; zero/unknown durations do not imply damage.
  Downloads reject empty payloads and text/JSON/XML error responses before
  publishing cache files. Arbitrary local files are not deleted by recovery.
  Empty buffers and completed cache downloads do not
  imply end of track. The empty-buffer queue fallback requires a position
  within one second of a known duration. The player's clock, and with it the
  periodic time observer, stands still while the player waits for data, so
  `AudioService` runs these end checks on a timer of its own, once a second,
  during such a wait. It resolves and enqueues
  the next deterministic `NativeQueueEngine` song one item ahead, then adopts
  that buffered `AVPlayerItem` without recreating the player. It adopts the
  item only when the song resolves to the same URL again, so
  `NativeSourceResolver` sorts a stream URL's query parameters. Repeat-one
  transitions into, through, and back from the user queue are eligible for
  preloading. Replaying the current item seeks back to its start. Shuffled
  wraps, end-of-track sleep and unresolved sources skip preloading. Adding songs
  to the queue while none is active, locally or through the remote
  `add_to_queue_next`/`add_to_queue_last` commands, starts a queue from them and
  loads the first song paused, so the coordination snapshot exists at once and
  playback begins only on a later play. SwiftUI reads
  `@Perceptible` stores created by `AppModel` through Perception, which
  backports property-level observation to iOS 16. View bodies and escaping
  reader, row and presentation builders use `WithPerceptionTracking`; views
  do not locate services through a bridge or open the database directly.
## Library, AppModel, lifecycle

- `LibraryService` is the public iOS library boundary for native UI. It owns
  GRDB repository access, metadata sync/scheduling, typed library queries, and
  cover/avatar caching through `AppServices.library`; native UI must not open
  `DatabaseManager` or construct repository types directly.
  User avatars load through `ArtworkProvider`: decoded memory first, then a
  sufficiently sized, decodable file in the shared image cache, then an
  authenticated avatar download. Existing files with unknown sizes are reusable.
- `AppModel` persists an iOS library-owner identity (primary server URL plus
  username). Sign-out resets observable account stores while retaining
  same-account offline data; activating a different account first clears
  server metadata, playback/history state, downloads, artwork, pins, and
  lyrics selections plus the old coordination registration so the singleton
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
  host and `AppServices`. It starts/restores audio once, flushes playback state
  on background/termination (and on `didResignActive`, which the Mac app sends
  when another app comes to the front, without leaving the foreground),
  validates coordination with a foreground ping and
  capped fresh-ticket reconnect requests, and routes background URLSession
  relaunch callbacks to the audio download manager. WebSockets use a normal
  URLSession because iOS background sessions are reserved for transfer tasks;
  downloads use `github.realtvop.aonsoku.audio.downloads` and survive relaunch.
  `NativeDownloadManager` limits track transfers to 2 by default, configurable
  as 1/2/4/8 in Storage settings. Waiting request descriptors are persisted
  under `audio.downloadQueue.v1` without credentials; launch/session reconnect
  restores them after enumerating existing transfers, before filling free slots.
  Increasing the limit fills slots immediately; decreasing it lets running
  transfers finish before admitting more. Completion, failure and cancellation
  all advance the same queue, including explicit, smart and cache-repair downloads.
  The Swift package owns `AonsokuKitTests`, which exercises queue and
  shuffle behavior, staged playback recovery and persistence, source/cache and
  download behavior, scrobbling, handoff and coordination contracts, auth and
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
  files that keep conditions of their own (the CarPlay templates, and the
  lock-screen artwork pipeline that `scripts/ios/test-lock-screen-artwork.mjs`
  compiles on a Mac without the abstractions), and the test also fails when a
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
    `MPVolumeView` slider and reports a `playerGain` of 1. macOS
    `AppVolumeControl` owns an app-level volume persisted as `audio.appVolume.v1`
    with `playerGain` equal to it. `AudioService` multiplies `playerGain` into
    `AVPlayer.volume` together with ReplayGain (`applyReplayGainScale`), so the
    volume survives ReplayGain changes and applies to songs loaded later. The
    volume HUD flag and the host view of `start(volumeHostView:)` only matter on
    iOS.
  - `ApplicationLifecycleObserving` (`SystemApplicationLifecycle`): the
    `didEnterBackground`/`willEnterForeground` events come from `UIApplication`
    on iOS and from `NSApplication` resign/become-active on macOS. `SyncScheduler`
    swaps its foreground timer for a background refresh on them.
    `PlatformApplication.isInBackground`, which `CoordinationRealtime` reads,
    is always false on macOS, because a Mac app keeps running and playing while
    another app is frontmost.
  - `BackgroundRefreshScheduling` (`PlatformBackgroundRefresh`): iOS
    `BGTaskRefreshScheduler` over `BGTaskScheduler`, macOS
    `ActivityRefreshScheduler` over `NSBackgroundActivityScheduler`. The
    scheduler asks for the next run when a refresh starts, then syncs with an
    expiration that cancels the work; the foreground timer is unchanged.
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

  Each seam has a fake in the tests, so both platforms run the same expectations
  (`AudioServicePlatformTests`, `AudioRouteTests`, `OutputVolumeTests`,
  `SyncSchedulerTests`, `TailscaleRuntimeTests`, `PlatformSupportTests`,
  `StorageLayoutTests`, `SystemMediaTests`, `SystemPowerTests`); the
  CoreAudio and `NSBackgroundActivityScheduler` adapters are covered by
  `#if os(macOS)` tests. Not covered anywhere: real headphone unplugging, real
  sleep and wake, the system's own refresh scheduling, and what the system
  does with the Now Playing data and media keys it is handed (the tests see
  only what `AudioService` gives the seam).

## iOS lock-screen artwork

AonsokuKit Audio/LockScreenArtwork*.swift owns iOS 26 immersive static/animated artwork, DAV2 FP16/P8/P6 model downloads, resource policy and the leased video cache. Earlier systems retain normal artwork. ArtworkPreferences exposes SwiftUI model/video management; original-quality image publications must not be overwritten by thumbnails. AudioService prepares immersive artwork for local system media. Run `node scripts/ios/test-lock-screen-artwork.mjs`, `node scripts/ios/test-dynamic-cover-interface.mjs`, `node scripts/check-ios-strings.mjs` and `bash scripts/test-ios-native.sh`. Model downloads are opt-in through `AONSOKU_TEST_MODEL_DOWNLOAD=1`.


## Native iOS System Media Suggestions

When local playback starts on a different album, `AudioService` uses
`Platform/SiriAlbumSuggestions.swift` to donate a SiriKit Play Media interaction
on iOS. The macOS implementation reports the feature unavailable. The iOS
implementation uses the shared artwork cache and scopes the album identifier
to the signed-in server and user.
`MediaSuggestions.intentdefinition` enables container-only suggestions.
`SiriMediaIntentHandler` plays a selected album from the local library or
the server if it is missing locally. iOS decides when and where it shows
suggestions, including the idle Now Playing controls.

## Native iOS CarPlay

CarPlaySceneDelegate registers the system CarPlay scene. AonsokuKit/CarPlay
uses the admitted account's Library and Offline queries for browsing and
selection, with legacy GRDB reads for existing native downloads and unmigrated
library data. AudioService and PlayerStore route selections to the shared
playback queue. Queue rows carry occurrence indices and revisions. Selections
have a 15-second deadline, and cancellation releases row completion
immediately. Remote projection disables transport. Default signing uses
CarPlay.entitlements. Builds without the capability can set
`AONSOKU_ENTITLEMENTS=Aonsoku/Resources/App.entitlements`. The macOS
`CarPlayLibraryTests` cover library queries, and `scripts/test-ios-native.sh`
also runs the native playback and template tests.

The default `UIApplicationSceneManifest` enables multiple scenes for the
iPhone UI and CarPlay. The iPad-specific `UIApplicationSceneManifest~ipad`
limits Aonsoku to one window while keeping normal iPad window resizing.


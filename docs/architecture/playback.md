# Playback stacks

Multi-stack playback, the Electron libmpv native audio bridge, its CI builds and the Electron debug window.

The project implements a unified playback abstraction layer (`PlaybackBackend`
interface) supporting multiple playback stacks:

| Stack | Runtime | Implementation |
|---|---|---|
| Web Audio (HTMLAudioElement) | web, electron | `src/player/playback/web-backend.ts` |
| Android native app | android | Compose, unified Queue/Playback, and the native radio `PlaybackService` |
| Native SwiftUI audio | iOS 16+ | `ios/AonsokuKit/Sources/AonsokuKit/Audio/AudioService.swift` |
| Desktop native audio bridge | electron | `electron/preload/native-audio.ts` + `electron/main/native/audio/` |

In repeat-one, natural track endings play pending user-queued songs once and
then resume the same context song from its start. The context index is held
while the user queue plays. With no context song, the last user-queued song
repeats.

Every stack plays a selection the Web way: the queue starts at the chosen
song, shuffle keeps it first and shuffles the rest, and repeat-all repeats the
order just played (shuffled too) instead of reshuffling; Previous on the
queue's first song restarts it. The core queue implements this for Android,
iOS and macOS, and Electron's renderer mirrors the desktop engine's repeat
append; see the Queue domain in `unified-core.md`. On Electron the renderer
keeps the selection as its source queue while it holds every song in main's
queue, since main's queue is only the window from the chosen song (doubled by
repeat-all); turning shuffle off inside a repeat copy keeps the playing song.
Removing a song drops it from the selection once no queued copy remains, as
the core's original order does, so a later rebuild does not bring it back.

Waiting for audio looks the same on every stack, after the native iOS player.
Once this device's song has waited 800ms for audio while meant to play, the
full player's progress track shows moving stripes over the part still to play:
bands 6px across at 45° that move toward the end, one period every 0.6s,
fading in and out over 0.25s. They stand still under reduced motion and leave
while the track is dragged. Play/Pause keeps showing Pause, never a
spinner, and the mini player, the player bars and picture-in-picture show no
buffering sign. On Web and Electron,
`FullscreenProgress` decides it and passes `showsBuffering` to the shared
`Slider`, whose `BufferingStripes` (`.buffer-stripes` in `src/themes.css`)
stays mounted only while shown or fading out. On Android, `PlayerProgress`
decides it from `PlayerState` and passes `waiting` to `PlayerSlider`, which
draws the stripes on its canvas and runs their animation only while they
show; with animations removed in the system settings they stand still.
The system's media controls keep the playing state, and with it Pause, from
the moment playback waits, but their clock stands still until audio plays
again. Android 13 and later are the exception: the system draws a buffering
session with its own loading spinner there, and that stays as the platform
draws it. The Media Session API refuses a rate of 0 and stops the clock only for
a declared "paused" state, so `MediaSessionObserver` reports a rate of 1e-6
while the browser's audio waits. Electron's native audio passes `waiting` with
the system media session while libmpv waits for audio it means to play
(`LibMpvAudioEngine` publishes again when a wait begins or ends): macOS
publishes a rate of 0, Windows sets the SMTC `PlaybackRate` to 0, and Linux,
where MPRIS forbids a `Rate` of 0, stops advancing `Position` and emits
`Seeked` when the wait ends. A load publishes its song at once, as iOS does,
and a file libmpv has yet to open counts as a wait, so the last song's entry
does not stay, its clock running, until `file-loaded`.
Other devices see the same intent: a coordination snapshot reports
`isPlaying` while its device waits for audio it means to play (on iOS
`PlayerStore` counts `.loading`), so a controlling device
shows Pause and its toggle pauses. The snapshot's `isWaiting` says that such
a wait is under way (republished when it begins and ends; the Rust server and
the Worker carry it, and older clients leave it out, which counts as false).
While it is set, a controlling device's clock stands still: its progress and
lyrics, and the system media session's clock of the projected remote. Android
projects such a remote as buffering, which keeps Pause up to Android 12 and
shows the system's loading spinner from Android 13; Electron passes `waiting`
for it as for its own playback.

A server cannot serve byte ranges of a song it is still transcoding: it sends
it from the start, without a length, and a player may take a dropped
connection for the end of the song. So a stream that "ends" more than 5s
before its metadata's duration (`endedEarly`) counts as interrupted, and is
loaded again where it stopped, not skipped. `StreamInterruptions` (both in
`@aonsoku/core/playback-shared`) allows two reloads at one place, then lets it
count as finished: a song can be shorter than its metadata says. The core does
the same for Android and Apple (see `unified-core.md`).
On Electron `LibMpvAudioEngine` loads songs with `force-seekable=yes`: libmpv
otherwise refuses to seek in such a stream, and `start` plays from 0. Forced,
it reads on to the position, buffering until `playback-restart`. It also
keeps the metadata's duration while libmpv reports only what has arrived, and
emits `interrupted`, on which `NativeAudioService` resolves the source again
(the cache may hold the song by then) and reloads it within the same playback
generation, so the queue and the scrobble go on.
A song's stream that fails, also before it has opened, is `interrupted` with an
`error`: the service then waits 1 and later 3 seconds (`#pendingReload`) before
each of the two reloads, as the core does. Only after them does it report
`failed` and `error`, on which the renderer shows a toast and never retries by
itself; Play, or the server becoming reachable again, loads the song again where
it stopped.

On Web, Chromium and WebKit seek in a stream without a length by waiting for
the audio there, so stream URLs never ask for an estimated length. WebKit
never fires `ended` for such a stream, neither at the end of the song nor when
the connection drops: `StreamStallMonitor` finds both from the clock and the
arriving audio (its `readyState` stays high in any wait), and `AudioPlayer`
ends the song or loads it again. A reload of the same URL gets a `_r` query
mark in `WebAudioPlaybackBackend`, because WebKit answers a repeated address
with the part it kept. `PlaybackSession` retries a failed load up to five
times, at the position it stopped, and starts the count over only after 10s of
playback. Browsers report a stream that never opened as `SRC_NOT_SUPPORTED`, so
that counts as a failed load too; with ReplayGain on, whose CORS request a
server may refuse, `checkServerReachability` tells the two apart. Once it gives
up, or a stream stays silent through its reloads, a toast says so, playback
stops, the shown progress stays, and Play loads the song there again, as
`NativeAudioService` does on Electron. While the server is unreachable playback
waits instead of retrying; `use-network-status.ts` asks the server again every
15 seconds, and its return loads the song.

While the server cannot be reached, a song without a copy on this device cannot
be played, on every stack. Its rows are dimmed and a press only says so, a list
with no kept song at all does not start, and one with some starts at the first
of them. A playing queue goes on with its next kept song in playing order, with
one toast per outage; repeat-one stays on its song, and so does a queue with no
kept song left, which plays on once the server is back. The queue keeps the
passed songs. None of this applies while another device is controlled, which
has its own copies and connection, to radio, or to Companion previews. The core
does it for Android and Apple (`unified-core.md`, `upcomingEntries`). On Web,
`useIsSongAvailable`/`refuseUnavailableSong` serve the rows,
`src/store/player/offline-queue.ts` the store's actions, and
`OfflinePlaybackObserver` skips once the current song waits for audio; it also
asks for the server 5 seconds into a wait. On Electron `NativeAudioService` does
it before a queued song loads, when a stream fails and 5 seconds into a wait,
asking for the server itself (`isServerReachable`) and looking in its own audio
files; a skip sends `queue-edit`, so that the renderer reads the whole queue.
`setServerReachable` and the events `serverUnreachable` and `offlineSkip` keep
both processes in step. An address that takes more than 6
seconds to answer a probe counts as unreachable.

Key files:

- `src/player/playback/types.ts` — unified `PlaybackBackend` interface.
- `src/player/playback/backend-factory.ts` — platform-aware backend selection.
- `src/native/audio/` — native audio facade and shared TS types.
- The web queue leaves the store's playback intent intact during track changes.
  Android uses ExoPlayer's `playWhenReady` and Electron resolves the intent in
  the native audio service. Electron's `playAtIndex` accepts a queue tier so
  selecting a manually queued track updates the native queue in one operation.
- `electron/preload/native-audio.ts` and `electron/main/native/audio/` —
  desktop bridge IPC plus a minimal Node.js `NativeAudioService`
  implementing the base `@aonsoku/audio-contract` playback methods through an
  embedded libmpv backend. `engine-factory.ts` creates `LibMpvAudioEngine`
  through the `MpvPlayer` boundary and the Node-API addon in
  `electron/main/native/audio/libmpv/`. The legacy
  `electron/main/native-audio/` path re-exports the new implementation for
  compatibility. Desktop native playback requires the libmpv addon and dynamic
  library to be available; production packages place them under
  `resources/native-audio/<platform>-<arch>/` with a manifest generated by
  `pnpm native-audio:prepare`. `libmpv-binding.ts` validates packaged
  manifests, uses `process.resourcesPath` in packaged apps, and falls back to
  the source build path for development. During Electron development, the
  source build is preferred over a stale `resources/native-audio` copy;
  packaged apps keep the packaged resource first. Missing native pieces
  produce startup diagnostics and visible `error` events while cache/download
  APIs remain usable. Before the renderer selects native playback, a
  synchronous Electron capability handshake confirms that the binding loaded,
  a throwaway `mpv_initialize` succeeds without registering system commands,
  and the addon exposes the required system-media update/clear methods; a
  failed or missing handshake keeps Web Audio, renderer Media Session, and the
  web queue controller active. This is a binding-capability check, not proof
  that an OS media surface is currently healthy. `make`, `publish`, and
  platform package scripts run strict native audio verification and fail if
  addon/runtime files are missing; development
  `build:unpack` runs the non-strict verifier. The Electron service includes a
  desktop queue engine aligned with the mobile native plugin contract for
  context/user queues, shuffle/repeat, full-state export, scrobble buffering,
  sleep timers, remote playback projection, and a platform-scoped system
  adapter for HUD/like integration. `NativeAudioService` serializes all
  playback and queue mutations through one FIFO shared by renderer IPC,
  system-media commands, playback-ended advancement, sleep timers, and state
  restore; queue-driven nested loads use private non-enqueuing helpers to avoid
  deadlocks. Asynchronous engine failures join the same FIFO, settle buffering,
  playback, scrobble, persistence, and renderer state once per service load
  generation, and stale queued failures are ignored after a newer load begins.
  The engine event contract does not expose libmpv playlist-entry ids, so an
  old-source error first delivered after a new load has already begun cannot be
  distinguished at the service boundary. A failed queue load restores the
  command's pre-mutation queue and source snapshot before later commands run,
  while read-only and download/cache APIs remain outside the playback FIFO.
  Desktop native playback also owns Subsonic now-playing and scrobble
  submission in the main process. The playback FIFO only settles playing
  segments into the persistent `DesktopScrobbleBuffer`;
  `DesktopScrobbleSubmitter` uses the existing native bridge
  credential/request path asynchronously, applies the mobile threshold
  (`min(duration * 50%, 240s)`), and retries pending entries in order on ready
  or later playback opportunities. Each play has a stable entry id so a
  successful retry removes exactly that play even when the same song appears
  more than once. The renderer `useScrobble` hook remains active only for Web
  Audio, including Electron fallback, as gated by
  `shouldUseNativePlaybackBackend()`. Companion previews (`companion-preview:`
  song IDs) are never tracked, scrobbled, downloaded or stream-cached by the
  desktop service, and its source resolution skips the audio-file cache for
  them.
  A Companion station adds songs to the end of the playing list as it goes
  (`appendToContextQueue` in `queue-actions.ts`, `appendToContext` on both
  queue controllers): the renderer's source list, unshuffled list and
  playing order all grow, and on Electron the native controller then sends
  the list to libmpv with `updateContextQueue`, which keeps the current song.
  Native Apple does the same through `Queue.updateContextQueue` in
  `PlayerStore`, and Android through `Queue.updateContextQueue` in
  `CorePlayback.appendToContext` (`PlayerController.appendCompanionPreviews`).
  "Skip when shuffling": the renderer builds its own filtered shuffles (see
  web-electron.md) and `NativeShuffleSkipObserver` pushes the marks and the
  `skipInPlaylists` setting to main with `setShuffleSkip` on start and on
  every change; `DesktopQueueEngine.setShuffleSkip` hands them to the core
  `QueueEngine`, so shuffles main runs itself (remote `set_shuffle`,
  `play_album`/`play_playlist` with shuffle) skip the same songs. It only
  stores the set and never reorders the queue.
  Special desktop volume behavior: the
  Electron bridge keeps the mobile `setSystemVolume` method name for contract
  parity, but it controls only the embedded player/libmpv volume and must not
  change the user's OS output volume. See `docs/native-audio-libmpv.md` for
  build, smoke-test, packaging, diagnostics, and release details.
  The Node-API addon publishes active libmpv playback directly to each desktop
  system media surface: `MPNowPlayingInfoCenter` on macOS, SMTC on Windows,
  and MPRIS2 over the session D-Bus on Linux. Do not rely on the renderer Web
  Media Session for desktop native-audio registration; the renderer disables
  `navigator.mediaSession` via `shouldUseNativePlaybackBackend()`
  (`src/utils/setMediaSession.ts`) whenever the native backend owns the system
  media session, so the addon/plugin is the single source of truth. On macOS
  `electron/main/index.ts` also appends `disable-features=HardwareMediaKeyHandling`
  before `app.whenReady()`: Chromium's `HardwareMediaKeyHandling` feature (on by
  default for audio-playing Electron apps) otherwise claims the macOS Now Playing
  slot and routes Control Center / media-key commands to its own
  `RemoteCommandCenterDelegate`, starving the addon's `MPRemoteCommandCenter`
  handlers (play/pause, scrubber, and media keys stop firing). With it disabled
  the addon is the sole media session owner. On macOS the
  addon also registers `MPRemoteCommandCenter` handlers (required for Control
  Center / Now Playing visibility and media-key routing) and forwards system
  media commands back to JS as `system-media-command` events; these flow
  through `LibMpvAudioEngine` to `NativeAudioService.#handleSystemMediaCommand`,
  which applies seek/play/pause/toggle/next/previous directly to local playback
  (matching the desktop taskbar chrome's `handleRemoteCommand` path) so the
  system scrubber and media keys take effect without a main-process -> renderer
  -> main-process round-trip. `like`/`shuffle` still forward to the renderer as
  `remoteCommand` events (their state is owned there), and remote-control
  projection routes commands to the controlled device instead of acting
  locally. Remote projection metadata is also published through the Electron
  main-process engine even though coordination itself is native-owned. Native
  player instances own their last global system-session publication: teardown
  only clears a session still owned by that instance, and command-handler
  detachment precedes player/TSFN destruction so old or finalized players
  cannot clear or call into a newer owner. Windows routes SMTC transport
  buttons (play/pause/next/previous) back to JS the same way, but the classic
  `SystemMediaTransportControls`
  API has no seek/scrubber command, so Windows position changes are
  display-only; Linux routes MPRIS Player method calls (play/pause/playpause/
  stop/next/previous/seek/setposition) back to JS through the same dispatcher,
  advertises only the capabilities it can prove from the active track and
  command handler (queue-bound next/previous remain false), exposes a fixed
  playback rate of 1.0, validates `SetPosition` track ids and bounds, and emits
  `Seeked` only after the async seek is reflected back into the native media
  state or when a wait for audio ends. It answers `Get`/`GetAll` for both the Player and Root interfaces with
  a full introspection XML. MPRIS `Stop` dispatches the shared native stop
  command, which clears local playback; `OpenUri` is unsupported. The addon
  reads `artworkUrl` from
  `NativeAudioMetadata`: on macOS it asynchronously fetches the image and sets
  `MPMediaItemArtwork` (cached per-URL, stale downloads are ignored); on Linux
  it exposes `mpris:artUrl`. Linux accepts only a cached local `file://` URI and
  omits artwork on a cache miss so authenticated Subsonic URLs and replayable
  credentials are never published on the session bus. Platform artwork
  consumers cannot resolve the renderer's `aonsoku-media://` custom protocol,
  so `electron/main/core/events.ts` wires an `artworkUrlResolver`
  into the desktop audio service that translates `aonsoku-media://getCoverArt`
  URLs (renderer-driven loads) and bare cover-art ids (queue-driven loads) into
  a safe local cached file for Linux or authenticated Subsonic HTTP URLs on
  macOS/Windows before metadata reaches the engine. A Companion preview's
  cover art ID resolves only to a token-free provider URL on another origin,
  otherwise to no artwork, on every platform. The
  service also re-syncs the system media session's elapsed time after a seek
  so the Now Playing scrubber stays accurate between play/pause updates.
  Windows sets the SMTC `Thumbnail` from the resolved HTTP `artworkUrl` via
  `RandomAccessStreamReference::CreateFromUri`, letting the OS fetch the
  image. Linux builds require
  the system `dbus-1` development package in addition to libmpv headers.
- `src/player/queue-controller/` — queue management
  (`web-controller` / `native-controller`). Runtimes with native playback
  support, including Electron when the desktop bridge is available, attempt the
  native controller first and fall back to the web controller on construction
  failure.
- `src/store/player/playback-actions.ts` — runtime-aware action dispatch.
- `src/utils/capabilities.ts` — runtime detection and capability matrix.

## CI Native Audio Builds

The Electron build/release/nightly GitHub Actions workflows compile the libmpv
Node-API addon on Linux and Windows through the reusable composite
action `.github/actions/setup-native-audio`. It installs or fetches libmpv
development files, runs `pnpm native-audio:build`, stages the runtime
libraries into `resources/native-audio/<platform>-<arch>/`, and runs
`pnpm native-audio:smoke:packaged` before the Electron build.

- **Local macOS Electron packaging**: `brew install mpv`;
  `scripts/native-audio/ci/collect-runtime-darwin.mjs`
  walks the `otool -L` closure of `libmpv.2.dylib`, copies the Homebrew dylib
dependency set into a staging directory, rewrites their install ids and
cross-references to `@loader_path/<name>`, and patches the addon's libmpv
reference. Dependency traversal resolves `@loader_path` against each real
binary and `@rpath` through its `LC_RPATH` entries, inherited runpaths and
Homebrew's `lib` directory; unresolved dependencies fail collection before
packaging.
- **Windows**: `scripts/native-audio/ci/fetch-libmpv-windows.mjs` downloads the
`mpv-dev-<arch>` and `mpv-<arch>` archives from `shinchiro/mpv-winbuild-cmake`,
stages the runtime DLLs, and generates an MSVC-compatible `mpv.lib` import
library from `libmpv-2.dll` with `dumpbin`/`lib` (via `ilammy/msvc-dev-cmd`).
The `electron/node-gyp` fork is archived (2025-10-11) and pinned via a git
tarball, so it never gained Visual Studio 2026 (version 18) support; current
GitHub Actions Windows runners (`windows-latest`, `windows-11-arm`) resolve to
the `win25-vs2026` image. `build-addon.mjs` therefore invokes the idempotent
`scripts/native-audio/ci/patch-node-gyp-vs2026.mjs` on Windows before spawning
node-gyp, backporting the VS 2026 / `v145` toolset detection from upstream
nodejs/node-gyp 69e5fd2 into the installed `@electron/node-gyp`
`find-visualstudio.js` in place. Electron build/release/nightly workflows also
install Windows dependencies with `--ignore-scripts`, apply that patch, then
run `pnpm rebuild --pending` before native-audio setup; this allows dependency
install scripts (including sharp on Windows ARM64) to use VS 2026 too.
The packaged smoke fixture stays paused during system-session/probe setup,
seeks before resuming, and waits for playback progress before stopping. This
prevents a slow runner from exhausting the two-second WAV before seeking.
The Linux addon's `$ORIGIN` rpath is
single-quoted in `binding.gyp` (`-Wl,-rpath,'$$ORIGIN'`) so the shell does not
expand it to empty before the linker records it.
- **Linux**: builds an **audio-only libmpv from source** via
  `scripts/native-audio/ci/build-libmpv-linux.mjs` (meson + ninja, mpv source
  pinned to a release commit SHA in `RELEASE_MPV_VERSIONS` and verified with
  `git rev-parse HEAD` after clone/fetch) with all video output, GPU, display,
  and hardware-acceleration features disabled (`-Dgl/vulkan/egl/wayland/x11/drm/vaapi/vdpau/libplacebo
  =disabled` etc.). The distro `libmpv-dev` / `libmpv2` package is
  intentionally not used because it transitively depends on the graphics
  stack (GL/EGL/Vulkan/X11/DRM/libplacebo), making runtime bundling
  impractical. The audio-only `libmpv.so` only depends on FFmpeg, libass,
  audio output client libs (ALSA + PulseAudio), and base-system libs.
  `scripts/native-audio/ci/collect-runtime-linux.mjs` walks the `ldd`
  dependency closure, copies every non-base-system `.so` into a flat staging
  directory using soname filenames, and applies `patchelf --set-rpath
  '$ORIGIN'` so the bundled libs resolve each other without touching system
  paths. Build deps: `build-essential git meson ninja-build pkg-config
  patchelf libavcodec-dev libavformat-dev libavutil-dev libavfilter-dev
  libswresample-dev libswscale-dev libass-dev libpulse-dev libasound2-dev
  libdbus-1-dev dbus-daemon squashfs-tools`. All three Linux makers (`.deb`, `.rpm`, AppImage) bundle
  the audio-only libmpv runtime closure and declare **no** libmpv-related
  package dependency. They do declare a **glibc baseline dependency**
  (`depends: ["libc6 (>= 2.35)"]` / `requires: ["glibc >= 2.35"]` in
  `forge.config.ts`) because CI builds on Ubuntu 22.04 (glibc 2.35). The
  resulting packages require glibc >= 2.35 at runtime.
  Linux CI uses strict `--require-runtime-libs` verification, same as macOS
  and Windows. Linux installs `dbus-daemon` and runs the packaged smoke check
  inside an isolated `dbus-run-session` because GitHub-hosted Linux runners
  are headless. The addon immediately skips optional MPRIS registration when
  `DBUS_SESSION_BUS_ADDRESS` is absent, so missing desktop integration cannot
  block playback. The `build:linux`, `make`, and `publish` npm scripts also run
  `scripts/native-audio/run-packaged-smoke.mjs --only linux`, which starts the
  same isolated session bus (it is a no-op on macOS/Windows). On a Linux host,
  `verify-libmpv-package.mjs` additionally invokes
  `scripts/native-audio/linux-runtime-linkage.mjs`, which runs `ldd` and
  `readelf -d` on the addon and every bundled `.so`: no dependency may be
  `not found`, every bundled `.so` must carry a `$ORIGIN` rpath/RUNPATH, and
  the addon's `libmpv.so` must resolve to a path inside the bundle directory
  (proving the `$ORIGIN` bundle is self-contained rather than binding to a
  system libmpv). macOS/Windows and cross-builds skip the deep check.
  MPRIS dispatch thread drains outgoing signals asynchronously; session updates
  must not synchronously flush D-Bus while holding the shared state mutex.
  The native-audio CI action compiles `scripts/native-audio/ci/mpris-session-smoke.cc`
  against that implementation and tests 100 updates, signal delivery and shutdown
  inside an isolated session bus with a 15-second process timeout.
  The AppImage target (`@reforged/maker-appimage`) is built
  alongside the `.deb`/`.rpm` by `electron-forge make --platform linux` and
  is now self-contained; it shells out to the system `mksquashfs`
  (`squashfs-tools`) and downloads the AppImage type2 runtime at make time.

## Modification Rules

When modifying playback-related functionality, **all stacks must remain
feature-consistent**:

1. Playback logic changes -> update both `web-backend.ts` and
   `native-backend.ts` when the behavior applies to both.
2. Queue logic changes -> update both `web-controller.ts` and
   `native-controller.ts`.
3. Playback action changes -> cover the Web/Electron paths in
   `playback-actions.ts` and mirror product behavior in Android
   `PlayerController`/`AudioService` and iOS `PlayerStore`/`AudioService`
   when applicable.
4. New playback features -> define them in the `PlaybackBackend` interface and
   implement/degrade them in all backends.
5. Platform capability differences (`capabilities.ts`) -> degrade gracefully
   when unavailable, never silently ignore.
6. Remote-control or handoff changes -> verify local playback, remote playback
   projection, and native coordination paths.

## Native Player Debug Window (Electron desktop)

A developer/debug window mirroring the mobile `DebugViewController` /
`DebugActivity` (Playback / Info / Logs tabs, 2s auto-refresh). Entry point is
macOS-only, under the Window menu ("Native Player Debug…"), as on the native
Mac app and the iPad; other
platforms have no menu entry yet. The window is a standalone `BrowserWindow`
that loads the dedicated Electron-only renderer entry
`electron/renderer/native-debug/index.html` (not part of the shared `src/` SPA).

- Main-process debug surface lives in `electron/main/native/debug/`:
  `NativeDebugLogger` (ring buffer, mirroring mobile `NativeLogger`),
  `debug-provider` (aggregates `NativeFullState` + libmpv diagnostics +
  credentials + process info + logs into one snapshot), and IPC handlers
  (`aonsoku-native-debug:snapshot|control|clear-logs`). The window itself is
  managed in `native-debug-window.ts`; `NativeAudioService.getDebugExtras()`
  exposes engine diagnostics + the live buffering flag.
- Preload bridge `electron/preload/native-debug.ts` exposes
  `window.aonsokuNativeDebug`; `window.api.openNativeDebug()` opens the window.
- The main native audio stack (`DesktopNativeAudioService`,
  `DesktopQueueEngine`, `LibMpvAudioEngine`) is instrumented with
  `nativeLogger` calls (sources `audio-service` / `queue-engine` /
  `libmpv-engine`) so the Logs tab shows real activity. Avoid logging
  progress events (too noisy).

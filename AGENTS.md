# AGENTS.md

This file provides guidance to coding agents when working with code in this
repository.

## Project Overview

Aonsoku is a multi-runtime music streaming client for Navidrome/Subsonic
servers. It targets the web, Electron desktop, native Android (Kotlin +
Jetpack Compose), a native SwiftUI app for iOS 16 and later, and a macOS 15
SwiftUI app target that shares the iOS screens. It supports synchronized
lyrics, radio streaming, Discord RPC, offline library/cache features, and
cross-device coordination with remote control and handoff.

## Architecture Change Hygiene

When changing the architecture, runtime support, data flow, build commands, or
major module ownership, update `AGENTS.md` in the same change. In particular,
keep these sections current when adding or removing platforms, native capabilities,
background services, state stores, sync paths, or test/build commands.

## Commands

```bash
# Development
pnpm run dev              # Web app dev server
pnpm run electron:dev     # Electron desktop dev

# Build
pnpm run build            # Production web build (tsc + vite)
pnpm run electron:build   # Electron renderer/main/preload build
pnpm run make             # Create Electron distributable packages

# Lint & Format (Biome)
pnpm run lint             # Check only
pnpm run lint:fix         # Auto-fix lint issues
pnpm run lint:format      # Format files

# Tests
pnpm run test:unit        # Vitest unit tests
pnpm run test             # Cypress component tests

# Unified core protocol
# Install build dependencies from the repository root with Node 22.18+ and pnpm 10.
pnpm install --frozen-lockfile --ignore-scripts
pnpm --filter @aonsoku/core-protocol exec tsc --noEmit
pnpm --filter @aonsoku/rpc-codegen exec tsc --noEmit
pnpm exec vitest run packages/rpc-codegen/src/codegen.test.ts
node --experimental-transform-types packages/rpc-codegen/src/cli.ts --contract <ts-file> --swift-out <dir> \
  --kotlin-out <dir> --vectors-out <file> # Node 22.18+
pnpm exec vitest run packages/core-protocol/src/duplex-protocol.test.ts
pnpm exec vitest run packages/core/src/host/phase3-host-ports.test.ts
pnpm exec vitest run packages/core/src/lyrics/lyrics-service.test.ts
pnpm exec vitest run packages/core/src/offline/offline-service.test.ts
pnpm exec vitest run packages/core/src/playback/playback-orchestrator.test.ts
pnpm exec node packages/core-protocol/scripts/build-bundle.mjs [entry.ts] [output.js]
pnpm --filter @aonsoku/core exec tsc --noEmit
pnpm --filter @aonsoku/core build:phase0 # Writes the Phase 0 ESM bundle and source map to packages/core/dist
pnpm --filter @aonsoku/core build:core # Prepare the SwiftPM resource before direct Xcode or swift test commands
pnpm --filter @aonsoku/core build:vectors # Prepare the shared fixture before Swift SDK tests
bash scripts/fetch-quickjs-ng.sh # Fetch and SHA256-verify QuickJS-ng v0.18.0 into native/quickjs-ng (automatic via Xcode schemes, Apple scripts, and Gradle)
node --experimental-transform-types packages/rpc-codegen/src/cli.ts --contract packages/core/src/contract.ts \
  --group-by-prefix --kotlin-package github.realtvop.aonsoku.sdk.generated \
  --swift-out native/sdk-swift/Sources/AonsokuCoreGenerated \
  --kotlin-out native/sdk-kotlin/src/main/java/github/realtvop/aonsoku/sdk/generated \
  --vectors-out native/fixtures/core-contract-vectors.json
(cd native/sdk-swift && swift test) # Builds the Phase 0 bundles with Node and benchmarks them on macOS
(cd android && ./gradlew :sdk-kotlin:testDebugUnitTest :sdk-kotlin:compileDebugKotlin) # Kotlin host JVM and SDK compile
# Queue and unified production contract integration checks
pnpm exec vitest run electron/main/native/audio/queue-engine.test.ts
pnpm exec tsc -p tsconfig.node.json --noEmit
pnpm exec vitest run packages/core/src packages/rpc-codegen/src/codegen.test.ts
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|PlatformBoundaryTests') # macOS host with real QuickJS and loopback downloads
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|LyricsStoreTests|PlatformBoundaryTests') # Apple lyrics cutover on macOS
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|CoordinationStoreTests|DownloadsStoreTests|PlayerStoreTests|PlatformBoundaryTests')
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|SessionStoreTests|HomeStoreTests|LibraryRepositoryTests|LibrarySyncStoreTests|AppModelTests|PlatformBoundaryTests')
# Physical iOS unified core tests. The separate test host signs the XCTest bundles.
bash scripts/prepare-ios-device-tests.sh
xcodebuild test -project ios/AonsokuCoreDeviceTests.xcodeproj -scheme AonsokuCoreDeviceTests \
  -destination "platform=iOS,id=${IOS_DEVICE_UDID:?Set IOS_DEVICE_UDID to the physical device UDID}" \
  -derivedDataPath "$PWD/.build/ios-device-tests/DerivedData" \
  -clonedSourcePackagesDirPath "$PWD/.build/ios-device-tests/SourcePackages" \
  -allowProvisioningUpdates -skipMacroValidation -parallel-testing-enabled NO \
  -only-testing:EffectRpcSDKTests/Phase0HarnessTests -only-testing:EffectRpcSDKTests/Phase1CoreTests \
  -only-testing:AonsokuKitTests/CoreBridgeTests -only-testing:AonsokuKitTests/PlatformBoundaryTests \
  DEVELOPMENT_TEAM=ZW372988NV
(cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ./gradlew :sdk-kotlin:testDebugUnitTest :core:testDebugUnitTest --tests '*CoreBridgeTest*')
# Host QuickJS JNI (macOS/Linux, system C compiler and Gradle's JDK headers).
# The app, core, and SDK unit tests build this automatically on macOS/Linux.
# Other hosts exclude the QuickJS-dependent suites and run the remaining JVM tests.
(cd android && ./gradlew :sdk-kotlin:buildHostQuickJSJni)
(cd android && ./gradlew :sdk-kotlin:testDebugUnitTest :core:testDebugUnitTest)
(cd android && ./gradlew :app:testDebugUnitTest --tests '*Lyrics*' --tests '*AppSmokeTest*')
(cd android && ./gradlew :app:testDebugUnitTest --tests '*CoreLibraryCutoverTest' --tests '*HomeCacheTest')
(cd android && ./gradlew :app:testDebugUnitTest --tests '*CoreMediaCutoverTest' --tests '*CoordinationManagerTest' \
  --tests '*OfflineManagerTest' --tests '*SleepTimerTest') # Packaged QuickJS and native Android ports under Robolectric
# Physical Android QuickJS and native host verification. Gradle builds both QuickJS bundles.
(cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ANDROID_SERIAL="${ANDROID_SERIAL:?Set ANDROID_SERIAL to the physical device serial}" \
  ./gradlew :sdk-kotlin:connectedDebugAndroidTest :core:connectedDebugAndroidTest)

# Coordination server
cd coordination-server && cargo fmt --all
cd coordination-server && cargo clippy --all-targets -- -D warnings
cd coordination-server && cargo test
cd coordination-server && cargo run --bin aonsoku-coordination-server

# Cloudflare coordination server (Node.js >= 22)
pnpm --filter @aonsoku/coordination-worker dev
pnpm --filter @aonsoku/coordination-worker check
pnpm --filter @aonsoku/coordination-worker test
pnpm --filter @aonsoku/coordination-worker build # Deployment dry-run, no account needed
pnpm --filter @aonsoku/coordination-worker build:ci # Workers Builds dry-run; preserves dashboard runtime vars
pnpm --filter @aonsoku/coordination-worker deploy:ci # Workers Builds deployment; preserves dashboard runtime vars
pnpm coordination:deploy # Guided login/configuration/key creation/deployment; reuses saved choices
pnpm --filter @aonsoku/coordination-worker test:deploy # Deployment wizard regression tests
pnpm --filter @aonsoku/coordination-worker deploy:raw # Direct Wrangler deployment for operators/CI

# Android native app (Gradle 9 wrapper, JDK 21; install Node dependencies as above).
# The build reads package.json (version), src/i18n/locales and public/fonts
# straight from the repository.
cd android && ./gradlew :core:compileDebugKotlin     # Native services module
cd android && ./gradlew :core:testDebugUnitTest      # Service unit tests
cd android && ./gradlew :app:testDebugUnitTest       # App unit tests + JVM smoke tests (Robolectric)
cd android && ./gradlew :app:testDebugUnitTest --tests '*AppSmokeTest*' \
  -PsmokeScreenshots=/tmp/aonsoku-shots [-PsmokeTheme=dark]  # Save a PNG of every screen the smoke tests visit
cd android && ./gradlew :app:assembleDebug           # Debug APK
node scripts/android/generate-theme-palettes.mjs     # Regenerate ThemePalettes.kt from src/themes.css

# Android release signing
# Local release builds read aonsokuRelease* from ~/.gradle/gradle.properties.
# Nightly/tag release workflows restore the same keystore from GitHub Secrets.
cd android && ./gradlew assembleRelease

# Native iOS AonsokuKit. Selects the first available iPhone Simulator;
# Executes the pinned swift-perception macros with -skipMacroValidation,
# matching the iOS archive step and avoiding interactive CI trust prompts.
# override with IOS_SIMULATOR_ID=<uuid>. Fails when no simulator is available,
# when no XCTest executes, or when any test fails. The optional result path
# must not already exist.
./scripts/test-ios-native.sh
IOS_TEST_RESULT_BUNDLE=/tmp/AonsokuNativeTests.xcresult ./scripts/test-ios-native.sh

# Native AonsokuKit on the macOS 15 host: no Simulator, no CTailscale, the same
# tests as above. The library the macOS app target links. A test process gets a
# throwaway data layout, so this never reads or writes ~/Library/Application
# Support/Aonsoku (the Electron app's folder) or ~/Documents.
bash scripts/fetch-quickjs-ng.sh # Needed once before direct swift test; Xcode schemes and ./scripts/test-ios-native.sh run this automatically
pnpm --filter @aonsoku/core run build:core
cd ios/AonsokuKit && swift test
# The Mac system integration only (storage layout, Electron migration and
# downloads import, Now Playing/media keys, sleep/wake/network, position through
# reload and quit):
cd ios/AonsokuKit && swift test --filter \
  'StorageLayoutTests|ElectronSafeStorageTests|DesktopAppDataReaderTests|DesktopMigrationTests|PlaybackImportTests|DesktopDownloadsImporterTests|DesktopImportStoreTests|SystemMediaTests|SystemPowerTests|AudioServiceSleepTests|AudioServiceTerminationTests|ReloadWindowPositionTests'

# iOS SwiftUI app
pnpm --filter @aonsoku/core run build:core # Also required before opening the Xcode project for a build
bash scripts/build-ios-tailscale.sh # Once before Xcode/SPM; Go 1.27.1, cached device + Simulator runtime
# Note: Xcode scheme build pre-actions fetch QuickJS-ng automatically via scripts/fetch-quickjs-ng.sh
xcodebuild -project ios/Aonsoku.xcodeproj -scheme Aonsoku \
  -destination 'generic/platform=iOS Simulator' build
node scripts/check-ios-strings.mjs # Every translation key the app uses exists
bash scripts/test-ios-queue-scroll.sh # Queue/history snap geometry and animation curve (macOS, no Simulator)

# macOS SwiftUI app: target and scheme AonsokuMac in the same project, macOS 15.
# Unsigned local build. SPM still resolves the CTailscale binary target, so run
# scripts/build-ios-tailscale.sh once and generate the core bundle before building.
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
# Universal macOS DMG for CI (requires the same CTailscale preparation):
bash scripts/build-macos-dmg.sh /tmp/Aonsoku-macos-universal.dmg

# Electron desktop native audio
pnpm native-audio:build   # Build the Node-API libmpv addon
pnpm native-audio:prepare # Copy addon/runtime libs into resources/native-audio
pnpm native-audio:smoke   # Load libmpv and play a generated WAV fixture
pnpm native-audio:smoke:packaged # Smoke test resources/native-audio layout
pnpm native-audio:verify-package # Check Forge/resource/native-audio packaging
pnpm native-audio:verify-package:strict # Fail if native runtime files are missing
pnpm native-audio:verify-package:linux # Strict verify + ldd/readelf runtime linkage check (Linux host)
# Linux local/release paths also run the packaged smoke check:
# build:linux / make / publish run run-packaged-smoke.mjs --only linux,
# which is a no-op on macOS/Windows. On a Linux host targeting Linux,
# verify-libmpv-package.mjs additionally runs ldd/readelf deep checks
# (no `not found` deps, $ORIGIN rpath on every bundled .so, addon's
# libmpv resolves from the $ORIGIN bundle).
node scripts/native-audio/linux-runtime-linkage.mjs --platform linux # Standalone Linux runtime linkage check
pnpm native-audio:check-glibc-baseline   # Verify Linux glibc baseline consistency across forge config, docs, and CI

# CI helpers used by .github/actions/setup-native-audio
node scripts/native-audio/ci/fetch-libmpv-windows.mjs --arch x64|arm64
node scripts/native-audio/ci/collect-runtime-darwin.mjs --root <libmpv.dylib> --staging <dir> --addon <addon.node>
```

## Architecture

### Electron and Web Core Reuse (P4.5)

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

### Unified Core Protocol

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
Run `build:core` before building or testing `AonsokuSwiftSDK` or `AonsokuKit`
directly with SwiftPM or Xcode. The iOS test and macOS DMG scripts generate it.
The SwiftPM `AonsokuCoreGenerated` library exposes that resource as
`AonsokuCoreBundle.url` and provides the typed clients and host dispatcher.
Android's generated bindings live in `github.realtvop.aonsoku.sdk.generated`
and use the domain-agnostic SDK at `github.realtvop.aonsoku.sdk.rpc`. Gradle
generates the production bundle from the same entry point and packages it
as an asset in every `:sdk-kotlin` variant. Gradle JVM tests generate and read
`native/fixtures/core-contract-vectors.json`. Swift SDK tests use that same
fixture via `build:vectors` or the iOS device test resources. The native
vector tests cover both channels, including all nine core groups, the eight
platform host ports and lyrics storage.

AonsokuKit and Android `:core` expose `CoreRuntimeBridge` factories through
`AppServices`. Apple creates one process-scoped bridge lazily through
`AppServices.shared` for session, library, Home, metadata sync, and lyrics.
Custom services opt in with a factory. `shutdownCoreBridge()` drains and
releases the runtime.
The production Apple host provides NetworkService HTTP,
URLSession downloads and WebSockets, Keychain, and GRDB. Android provides
OkHttp, Android Keystore and SupportSQLite, and can attach to a caller-owned
frame transport. Both hosts open a core-owned `unified-core.sqlite` and acquire
an exclusive runtime lease. Android `AppServices` opens one lazy bridge in the
app process, where credential preferences stay current. It drains the bridge
before allowing it to reopen. The caller supplies account-scoped lyrics storage.
Robolectric fixtures inject their process and filesystem primitives and use the
host JNI library. The Android host always checks app-process ownership and its
default filesystem uses directory descriptors. The native
ports cap buffered HTTP bodies and SQL replies and
terminate pending RPCs on frame delivery failure. Android Core HTTP follows
up to five redirects for explicitly idempotent GET and HEAD requests,
including downloads, and forwards only known read headers across origins.
Terminal Subsonic connectivity errors from the admitted Android Core account
invalidate authenticated reachability so foregrounding can probe again.
A host that opens an existing Room or GRDB library must establish its owner
before admitting a session.

The Phase 1 queue slice in `packages/core/src/queue` owns context and manual
queues, shuffle and repeat, replacement confirmation, and handoff snapshots.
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
entries. Apple and Android song playback use the Queue and Playback RPCs. Android
projects the queue into the Compose player and imports a saved native queue
and position on first core restore.

The Phase 1 lyrics slice in `packages/core/src/lyrics` resolves structured
OpenSubsonic lyrics and text sources, applies file-level LRC offsets, and parses
translations and romanization. Its in-memory five-minute miss cache scopes
lookups to the caller's Subsonic account and server. `LyricsRpcs` serves channel 0.
`layerLyricsHostBridge` uses channel 1 for HTTP and account-scoped lyrics
storage. The caller supplies Subsonic session parameters. The Apple lyrics
store uses the packaged RPC client and passes its native signed-in Subsonic
parameters. `LibraryLyricsHostAdapter` reuses the existing GRDB lyrics rows
and `lyrics.selections.v1` preferences, retaining the newest 50 song choices.
The core checks structured Subsonic lyrics before automatic text sources.
Android uses the same RPCs with its native session parameters.
`CoreLyricsHostAdapter` reuses Room lyrics and the existing choice preferences
and files. Android admits lyrics operations and host storage against the
current account revision and drains them before account erasure. It requests
the raw tracks and text alongside the parsed result
for its existing repository API. The load RPC also accepts a cache-only flag
and an optional LRCLIB endpoint for loopback tests.

The Phase 2 host contract lives in `packages/core/src/host`. Its channel 1
bridge provides HTTP requests and streamed downloads, WebSocket streams and
connection commands, secure storage, and parameterized SQL with atomic
transactions. The Phase 1 lyrics bridge shares the HTTP request and response
schemas and retains its native `LyricsError` wire contract.

The opt-in native bridges mount `HostFileSystem`, `HostAudioPlayer`,
`HostSystemMedia`, and `HostLifecycle` on channel 1. Filesystem and download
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
The core and legacy player share one Now Playing command coordinator.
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
native executor for local buffer details, and keep the legacy path for radio.
Core bridge, audio, HTTP and WebSocket events feed the native log ring buffers.

The Phase 3 offline domain in `packages/core/src/offline` persists cache metadata,
the download queue, and policy by primary server and username. The first Offline
call opens a four-slot scheduler in the signed-in session. It waits for the
host's first network observation. Playing, explicit, smart, and LRU downloads
run in that priority order. The host acknowledges cancellation before a
preempted slot is reused. Both native hosts validate the MIME and media prefix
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
damaged legacy file. Legacy index changes update the Core LRU allowance.
Android smart rules can keep starred songs and members of starred playlists,
albums, and artists. Smart downloads are pruned only when every enabled
rule resolves complete membership. Primary-address changes erase the previous
owner by default. An explicit same-account keep decision transfers core offline rows
to the new owner.

The Phase 3 playback domain in `packages/core/src/playback` shares QueueService
with the Queue RPCs. Playback resolves cached audio through OfflineService and
otherwise supplies a signed stream URL to the host player. It also supplies the
deterministic next source for preload. A remote source that starts playing
queues a metered-policy-aware LRU fill in the same account. The Apple executor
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
Handoff preparation still waits for host audio readiness. Android projects
the restored queue and playback before releasing the splash screen. Apple
hydrates an account-scoped playback display snapshot alongside Home before
Core starts. Live Core state replaces that snapshot, including idle, and
account teardown clears it. Playback records omit signed URLs and
platform-private song data. `@aonsoku/core/playback-shared` supplies pure ReplayGain math to the
Web renderer and shared gain, scrobble tracking and threshold rules, and
playback time sanitization to Electron's native audio service. Electron
restores its existing persisted queue and renderer song snapshots.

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
checkpoints and report progress through a cancellable stream. Home scopes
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

### Multi-Target Build

- **Web**: Vite (`vite.config.ts`) builds `src/` as a standard SPA.
- **Electron**: `electron.vite.config.ts` builds `electron/main`,
  `electron/preload`, and the renderer, which reuses `src/`. A second,
  Electron-only renderer entry `electron/renderer/native-debug/index.html`
  builds the native player debug window (see Multi-Stack Native Playback); it
  is not part of the shared `src/` SPA, so web/Capacitor builds never bundle
  it. `tailwind.config.js` scans `electron/renderer/**` for its utility
  classes, and `tsconfig.electron-renderer.json` type-checks it.
  Web and Electron persist the full-screen player's landscape side panel in
  the player store. Portrait continues to use the router's player tab.
  The full-screen queue (`src/app/components/fullscreen/queue-scroll.ts`)
  snaps between History and the current song by the iOS rule: a settled
  scroll within 44px of where it rested goes back, a longer one moves on, so
  the current song is at the top or just below the queue.
- **Android (native)**: `android/` is a standalone Gradle project (Kotlin DSL,
  version catalog in `android/gradle/libs.versions.toml`, AGP 9 with built-in
  Kotlin) with three modules. It does not use Capacitor, a WebView, or the web
  bundle. See "Android Native App" below.
  - `android/core` (`:core`, namespace `github.realtvop.aonsoku.plugins`) holds
    the long-lived native services: authentication, preferences, library/Room,
    playback, downloads, scrobbling, and the coordination socket runtime.
  - `android/app` (`:app`, namespace `github.realtvop.aonsoku`) is the Jetpack
    Compose / Material 3 Expressive UI.
  - `native/sdk-kotlin` (`:sdk-kotlin`) builds QuickJS-ng and packages the
    generated RPC bindings and core bundle.
- **Native iOS**: `ios/Aonsoku.xcodeproj` builds the iOS 16+ SwiftUI app and
  links the local `ios/AonsokuKit` Swift package. The app does not load the
  shared `src/` SPA or Capacitor. SwiftUI owns presentation; `AonsokuKit` owns
  networking, persistence, playback, sync, downloads, coordination, settings,
  and observable stores. See `docs/ios-native-app.md`. `AonsokuKit` also
  compiles and tests natively on macOS 15 (see its `Platform/` bullet below),
  and the macOS app target shares the screens (see the Native macOS bullet).
  Startup restores local settings and the session before the first SwiftUI
  frame, opening Home directly for signed-in users or Login otherwise,
  without a separate in-app splash screen. Home shows theme-colored featured
  card and album-shelf skeletons for individual missing Home sections. Home
  restores an account/server-scoped `home.snapshot.v1` preference before its
  first frame, seeds missing results from the local library, then refreshes
  sections independently online. Failed refreshes retain cached results and
  offline launches retain the saved carousel/order. Only the carousel keeps a
  24-hour selection: it samples up to ten albums through a local SQL random
  query, contacting the server only when local metadata is unavailable. Manual
  refresh rerolls it locally, including offline. All other sections, including
  Explore and pinned items, display each successful server refresh immediately;
  cached pin metadata is shown before its server refresh. Other refreshes do not
  extend carousel expiry. Untimed snapshots/local seeds are adopted and persisted
  without an initial reroll. Erasing account data removes the Home snapshot too.
  `ios/Aonsoku/Compatibility` owns shared fallbacks for older-system materials,
  buttons, haptics and scroll observation. On iOS 16/17, scroll observation uses
  the existing UIScrollView's KVO and pan targets without replacing its delegate;
  frame sampling uses CADisplayLink before iOS 18 and UIUpdateLink thereafter.
  iOS 16 Home pages its featured carousel with native page tabs; shelves retain
  ordinary horizontal scrolling before the iOS 17 aligned-scroll APIs.
  Screens keep native interaction but follow the web's visual language:
  every theme paints the `src/themes.css` palette (pages on
  `--background-foreground`), and bundled Poppins sets headings only.
  Playlist and artist pages share the web image header (`DetailHeader`).
  Header text is white in dark mode and black in light mode, whatever the
  cover. The cover band keeps at most 40% saturation and stays at most 30%
  lightness in dark mode and at least 60% in light mode, so that text stays
  clear on it.
  Album pages retain the cover-average color band over the theme page and native
  information layout: a 200pt cover on phones (220pt on iPad), system title,
  regular 20pt tinted artist links, and genre/year badges. Artist and genre
  navigation use plain buttons without disclosure arrows. The shared capsule
  Liquid Glass playback row and its Shuffle/Favorite actions stay below.
  On iOS 18+, album and playlist links open their page with UIKit's zoom
  transition out of the tapped artwork (`DetailZoomTransition.swift`).
  `detailZoomSource` and `detailZoomDestination` mark the two album artwork
  slots. The live SwiftUI artwork surface (image, clipping, border and shadow)
  moves into the detail slot for UIKit's zoom and back to the source slot after
  a completed pop. It stays in detail on a cancelled swipe. Both slots provide
  rendered artwork for UIKit's snapshots. Playlist artwork uses transparent
  anchors. `Router.binding(for:)` records
  each link push; `UINavigationController` push/`setViewControllers` hooks
  attach `.zoom` to the hosting controller SwiftUI pushes, and its
  `alignmentRectProvider` lines the page cover up with the artwork (the whole
  page zooms when the cover is not half visible). A `UIWindow.sendEvent` hook
  keeps the last touch to choose between tiles of the same album. Popping
  zooms back into that artwork, or into the same item's artwork nearest its
  old frame when a list recreated it. Playlist sources hide the artwork in
  front of the anchor until the pop ends or the swipe back is cancelled.
  SwiftUI clears the transition of pages it pushes, so a `preferredTransition`
  setter hook keeps it on zoomed pages. Only horizontal interactive dismissal
  (the swipe back) may begin;
  vertical drags still scroll and pull to refresh. Menu and other
  programmatic navigation pushes normally, as does iOS 16/17.
  ThemeColor tokens resolve through environment-reading foreground/fill/background
  modifiers on all systems; custom ShapeStyle conformance is limited to iOS 17+.
  Keep new screens on the `ThemeColor`, `displayFont` and `ThemedForm`
  tokens rather than system grays and fonts.
  Album and playlist tracks use native plain `List` rows. On iOS and iPadOS,
  `SongRow`'s leading swipe actions queue a song next or last, and a full
  leading swipe queues it next. On iPadOS 26+,
  `AppList` leaves one point of clearance at each horizontal safe-area edge
  with an inset. This keeps SwiftUI's backing collection view inside the
  content column beside a docked sidebar, so native `.swipeActions` reveal
  the buttons next to the shifted row. Page backgrounds extend beneath the
  translucent sidebar. Shared song rows show
  theme-colored separators aligned with their titles and full-width lines at
  each song list's start and end, which a list grouped by letter leaves out;
  album headers, disc labels, loading states and recommendations hide their
  separators.
  `SongRowLayout.columns` puts the artist and the album in columns beside the
  title. `SongRow` marks favorite songs with a heart in the iOS list margin or
  beside the title on macOS and in horizontal shelves. The Favorite Songs
  playlist and favorites-filtered iOS lists omit the redundant mark. Queue
  and history rows use the same mark beside the title.
  The album footer loads only other albums by the primary artist for its
  recommendation shelf. Its localized title and adjacent chevron open the
  artist detail page through the router, with the hit area limited to that label.
  On iOS 26+, iPhone uses SwiftUI `TabView` with a search-role tab, scroll-down
  minimization and the native bottom accessory. iPad uses
  `PadTabBarController` in UIKit `.tabSidebar` mode with
  `sidebar.preferredLayout = .overlap`, so tab content renders full-bleed
  underneath the translucent Liquid Glass sidebar. In landscape, a view pinned
  to UIKit's `contentLayoutGuide` reports its onscreen frame during the sidebar
  transition. The selected SwiftUI host uses that frame for its horizontal safe
  area on both open and close. A portrait window keeps the full content width
  while the sidebar floats over it.
  Before scene deactivation, the tab controller captures the selected page's
  vertical scroll position. It corrects UIKit's inset-driven offset changes
  synchronously through reactivation so the app switcher snapshot and the live
  page show the same content position.
  Home, Library and Search
  stay in the top bar and in compact windows. In top-bar
  mode, the active sidebar category or playlist appears immediately before
  Search. A pushed page uses that slot for a temporary title tab with the
  existing stack. A link, `dismiss()`, `navigate(to:)` or a tap on the stack's
  own tab moves the stack between the two tabs before SwiftUI pushes or pops
  (`Router.tabPathObserver`), so the bar changes along with the page. So do
  the Back button, its menu and keys, which SwiftUI reports to the router
  only once their pop is done: a `UINavigationController` pop hook
  (`NavigationPops`) moves the stack just before it pops, unless a gesture
  drives the pop. Only an active gesture in the page that goes, or a pan or
  pinch elsewhere in the stack's view (its bar aside) or around it, counts:
  the Back button's own touch, which its glass, SwiftUI's host and the window
  follow too, never keeps the bar from going back as the page starts to move.
  The bar keeps the page it goes back to while UIKit has yet to apply the pop,
  which it can leave until its transaction commits, and an update SwiftUI
  makes in the middle of the switch, as the pop lays it out, waits until the
  switch is done instead of undoing it. A swipe back retitles the tab
  once the finger lets the page go and moves the stack to its root's tab once
  it is done, since moving it earlier would cancel the gesture.
  The open sidebar starts with Search and Home, followed by Library categories
  and Playlists, including Create Playlist, playlist context menus and swipe
  actions for owned playlists. It hides the Library overview row. The sidebar's
  Edit mode orders and hides Library categories (UIKit `allowsHiding` tabs in a
  reorderable group on iOS 26+, an `EditButton` list before).
  `ContentSettings.libraryOrder` and `hiddenLibraryCategories` store that layout
  (Radio keeps `hideRadiosSection`);
  the app's settings override UIKit's own saved customization, and the Library
  overview follows them too. Opening the sidebar from the Library overview root
  selects the last kept Library category, or the first one. A category shown
  while a sheet dims the open sidebar appears once the sheet closes, so its row
  gets the sidebar's monochrome styling. Opening it over a pushed Library page
  preserves that page. Playlist tabs and hosts are cached by playlist ID.
  On iOS 16–18, regular-width iPad uses `NavigationSplitView` with matching
  sections, while iPhones and compact iPad windows use classic tabs with
  layout-only mini-player insets.
  Both iPad sidebars show playlist cover thumbnails from the shared artwork
  cache, with a playlist symbol when artwork is unavailable. Top-level Library
  links select the corresponding row.
  Back from the destination root restores the source stack until manual tab
  selection clears that history. Playlist links push onto the current stack
  like album links, keeping the native Back button, the swipe back and the
  top bar's inline navigation items; only the sidebar row itself opens a
  playlist as its own tab. `Router` keeps a path per
  tab and transfers the selected sidebar stack into Library at compact width.
  At regular iPad width, manual tab selection resets both the previous and
  newly selected tab paths to root.
  Only the selected stack publishes the artwork destination. The search text
  lives in `Router.searchText` (Return counts `searchSubmissions`); `SearchView`
  owns the query and attaches the field through `appSearchField`, so no other
  page gains one. Typing debounces and submitting searches immediately. Pages
  that filter their own list use `appFilterField`: a navigation drawer that
  collapses on scroll at compact iOS widths, the Search page's full-width
  `FullWidthSearchBar` in a regular-width iPad window, where it stays below
  the bar while the list scrolls
  (`appPinnedTopBar`), and a field in a Mac window's toolbar.
  `MainTabView` hosts `PadNavigationChromeState` outside the navigation stacks,
  and `PadTabBarController` ignores SwiftUI safe-area insets with clear
  container backgrounds so content fills the full viewport. On iPhone, compact
  iPad, iPadOS sidebar mode, and Login, `AppTabStack` and Login use
  `appStatusBarBlur` to hide the native top scroll edge and draw a fading blur
  inside the window's top safe area when that inset is positive, using a native
  `.soft` `UIScrollEdgeEffect` on iOS 26+ and system ultra-thin material on
  earlier releases. On iPadOS 26+ in top-bar mode, `appStatusBarBlur` enables
  the native `.soft` top scroll edge effect across the top bar and
  `appSafeAreaBar(edge: .top)` uses `safeAreaBar(edge: .top)` so pinned bars
  extend that blur instead of reserving unblurred space. The navigation controls
  have a transparent bar background. On iPadOS 26+, top-bar Library lists align
  their native navigation buttons with the tab bar and reclaim that vertical
  space on the navigation stack's top view controller (`additionalSafeAreaInsets.top`).
  Both follow the stack's own push or pop, not the router's path: the bar moves
  along with the transition, following a swipe back as the finger moves (the
  pop hook starts it), and only the page that comes gets the space.
  The player retains its bottom scroll edge effect.
  `DetailHeader` applies
  `backgroundExtensionEffect()` on iOS 26+ so scroll-hosted color bands extend
  underneath the sidebar. Top-bar mode hides root and list
  titles and subtitles while keeping `AccountButton` on root pages. Opening the
  sidebar draws a leading Poppins heading over the existing navigation band
  for Home and Library lists (`PadTabBarController` observes the active
  `UINavigationBar` frame and normalizes transient top-bar offsets so the
  heading aligns on first open). Large headings align visually with the
  sidebar's top buttons. Each heading follows the scroll offset
  out of view without changing the scroll layout when sidebar visibility changes.
  `padSidebarPageHeading` leaves room for `trailingItems` groups of buttons. With
  `keepsTitle`, as on every library list, a small centered title follows, over a
  fade of the page color behind the title and its pinned field or picker.
  A list opened from another page uses the small title from the start.
  Library lists have a `libraryToolbar` (`DesignSystem/LibraryToolbar.swift`): a
  menu with the page's layout (`CollectionLayoutPicker`), orders
  (`SortMenuItem`, which turns the current order round when it is chosen again),
  and favorites filter (`FavoritesFilterMenuItem`, highlighting the toolbar icon
  when active), a `LibraryLink` beside it where a page has one and, at regular
  width, Play and Shuffle for everything listed. At compact iOS widths, song and
  album collections put equal-width Play and Shuffle capsules above the items so
  they scroll away with the content. Play them with `PlayerStore.playList` and
  `shuffleList`, which put at most 500 songs of a list into the queue.
  Lists by name are grouped by first letter on iOS alone
  (`AppMetrics.groupsByLetter`). They load in one page
  (`LibraryRepository.wholeList`); `LetteredRows` (`DesignSystem/LetterIndex.swift`)
  cuts them where `LibraryIndex.letter` changes, as `LibraryRepository` orders them,
  and `letterIndex` puts the letters at the list's edge. Searches and other orders
  are not grouped.
  The pages of the library's, a genre's and an artist's songs show a
  `SongCollectionView` (with a favorites filter toggle in its toolbar): lettered
  `SongRow`s on iOS, with columns from 640 points, and a table on a Mac.
  `Features/Library/SongListOrder.swift` has the orders they share
  (`SongSortMenuItems`), the library's saved order (`SongListPreference`) and
  `PlayerStore.playAll`, which also plays what a page has yet to load.
  The pages of albums (`AppRoute.albums` with an `AlbumListQuery`) show an
  `AlbumCollectionView` (with an independent favorites filter toggle in its
  toolbar): tiles or rows, a choice they share (`library.albums.layout.v1`),
  lettered on iOS when they go by name or artist.
  `Features/Library/AlbumListOrder.swift` is to them what `SongListOrder.swift` is
  to songs. `AlbumListPreference` keeps which way the order runs beside the web's
  keys. Artists are rows (`PagedArtistList`), lettered on iOS and filterable to
  starred artists via `libraryToolbar`.
  Playlists are tiles or rows with an order of their own (`library.playlists.*.v1`),
  never lettered. Favorite songs are surfaced as an auto-generated, pinned
  client-side playlist (`Playlist.favoritesID = "__aonsoku_favorites__"`) with a
  fixed localized title and heart artwork (`PlaylistArtwork`), appearing first in
  `LibraryView`, `PlaylistsListView`, and iPad/Mac sidebars (excluded from
  `AddToPlaylistView`, non-editable/non-deletable, and played with `source: nil`
  for cross-device remote compatibility).
  At regular iPad width, Search shows a full-width search field with no page
  heading. On iPadOS 26+ on the Search root, the empty navigation bar stays
  hidden in both sidebar and top-bar modes: with the sidebar open, the field
  occupies the top navigation band centered vertically in the same row as the
  sidebar buttons; in top-bar mode, it sits directly below the floating tab bar.
  Account access moves to
  `SidebarAccountBar` at the bottom of the sidebar (`sidebar.bottomBarView` on
  iOS 26+ and a bottom inset on `NavigationSplitView`). The account name uses
  the sidebar rows' body text size. The UIKit footer includes its actual bottom
  safe-area inset in its fitting height and keeps the row above it. It uses
  a native `UILabel` for the name so the sidebar list's system `.soft` bottom
  scroll edge effect can blur scrolling menu text beneath it. The older
  split-view sidebar uses a material behind the row.
  Album, artist and
  playlist detail bars show only navigation controls in both modes and keep a
  header-aware toolbar color scheme.
  On iOS 26+ in top-bar mode, Home root tracks continuous scroll distance
  (`homeScrollOffset` clamped over `0...80pt`) and translates and fades the top
  tab bar and Home navigation bar together (fading out over `64pt`) while
  keeping the navigation bar in layout. Leaving Home root, opening the sidebar
  or entering compact width animates both bars back, and coming back to a
  scrolled Home root animates them away again.
  On iPad in regular width (`MainTabView.usesPadBar`) the collapsed player is
  `PadPlayerBar`, a floating Liquid Glass bar after Apple Music's iPad bar
  rather than the accessory mini player: Shuffle/Previous/Play/Next/Repeat,
  the song's artwork and metadata, then Favorite, More, Lyrics, Queue and
  Devices (fewer actions in narrow bars). Play is a plain primary-colored
  Play/Pause symbol and active modes carry the web player's dot. Lyrics and Queue open Now Playing
  on that page. `PlayerTrackSwipe` drives horizontal song paging for the
  mini player and for the artwork and metadata area of the iPad bar. Drag
  left for the next queued song or right for the previous song in history.
  The iOS song context menu uses the whole collapsed capsule as its source,
  including the glass, shared artwork, and playback controls. Its preview is a
  compact artwork and metadata card. The separately hosted card receives the
  app environment explicitly so it can read playback data and cached artwork.
  The iPad bar's More button (`PadPlayerMoreButton`, a UIKit `UIButton`)
  opens the system menu. Its highlight and dismissal previews are a clear
  sliver 12pt above the capsule, so the menu grows above the bar and the bar's
  glass stays in place. On iPadOS, the presentation host dims the compact
  artwork and shows a Now Playing expansion icon on mouse, trackpad or Apple
  Pencil hover.
  Each navigation stack overlays a layout-only `PadPlayerBarSlot` for
  window-frame measurement only, while each page inside `NavigationStack` (tab root and pushed
  destinations) applies `padPlayerBarInset()` (`safeAreaBar` on iOS 26+,
  `safeAreaInset` earlier) so scroll views and lists keep full-bleed
  scrolling, the `.soft` bottom scroll edge effect on iOS 26+, and bottom
  clearance above the floating bar. Its `PadPlayerColumnProbe` measures the main content column in window coordinates (`UITabBarController.contentLayoutGuide`
  on iOS 26+, `safeAreaLayoutGuide` earlier) so `PlayerAccessoryLayout` stays
  centered inside the unobscured content column. The bar targets 85% of the
  column when the sidebar is docked (660–900pt) and 64% when it is hidden
  (600–900pt), with at least 16pt of clearance on each side. While a sidebar
  floats over the page (portrait), the bar keeps the full window's content
  width and is marked `isCovered`, dropping it below the window. On iOS 26+,
  closing restores the frame from the full window even before UIKit resets
  `contentLayoutGuide`. The sidebar animation completion resamples the frame
  even if the slot's layout did not change. UIKit's sidebar delegate and the
  legacy split view's column visibility report through `PadNavigationChromeState`.
  On iOS 26 and later, `PadTabBarController` attaches a layout-only
  `PlayerAccessoryMarkerView` directly in `UITabAccessory` in compact width
  and removes the accessory in regular width, without adding non-tab child
  `UIHostingController`s to `UITabBarController`; horizontal size-class and
  sidebar-visibility transitions defer synchronization to a main-actor task.
  The UIKit controller also publishes its current width layout through
  `PadNavigationChromeState`, so page clearance follows the accessory switch.
  The UIKit marker reads its placement from UIKit view traits and centers at
  most 36pt of mini-player content inside the measured accessory frame.
  `PadPlayerBarLayout`
  is the bar's only geometry source: the bar and the presentation host's
  compact artwork frame both read it, never a measured view.
  `NowPlayingPresentation` keeps the full-screen player in the same view
  tree as the tabs. One persistent container owns `MiniPlayer`,
  `NowPlayingView`, their shared background and the sole `PlayerArtwork`.
  Full-screen pages and pinned queue headers share one solid background rule:
  the cover's RMS average color blended at the configured intensity over the
  selected dark theme background, matching the web player's color treatment
  while retaining the native player's light controls. `NowPlayingBackground`
  blends these colors into one opaque fill shared by the surface and pinned
  headers.
  The full-screen background and page content (including opaque pinned headers)
  composite together before fading toward the glass during dismissal, so headers
  cannot remain as solid rectangles over a translucent player surface. The shared
  artwork stays outside that fade group.
  The queue hides system scroll-edge effects and uses a top/bottom
  marquee-style edge fade gradient mask; its width matches the playback
  scrubber, extending directly to the top of the progress bar. Palette changes animate
  the fill without inserting or removing color layers.
  The system accessory reserves space and reports native geometry only.
  A scoped UIKit marker hides the immediate host of the public
  `UITabAccessory.contentView`, leaving tab bar layout/minimization intact.
  A passive `UIUpdateLink` samples the accessory's presentation-layer frame
  during native minimization. The mini player, sole cover and glass follow
  that frame; compact controls interpolate with its width instead of
  switching layouts immediately or starting a separate animation.
  The presentation container owns the sole Liquid Glass surface; its frame
  and corners animate together with the player into the final pill, so no
  stationary accessory glass remains underneath during a transition.
  Interactive expansion/collapse changes only its Y offset at
  the full viewport width. Downward pans start anywhere on the surface
  except the progress/volume slider touch targets; horizontal pans do not
  dismiss it. Lyrics scroll back to their top before dismissal; the queue
  keeps its own history/upcoming scroll gestures, except that its current-track
  row can start dismissal while settled at the top anchor.
  Full-screen progress and volume use the app target's pinned
  `realtvop/slidercontrol` Swift package (`SliderControlView`). Progress uses
  `.progressLabels`, with elapsed/remaining labels and the quality badge in
  its independently sized center slot, and seeks on release. Volume uses
  `.volumeIcons`, including inertia and elastic limits, with coalesced store
  updates and an exact trailing value.
  `PlayerPresentationState` owns the interactive dismissal offset, while
  `Router.isNowPlayingPresented` remains the presentation authority.
  `MainTabView` retains that one state and passes it to the presentation host
  and explicitly into the native bottom accessory. The system accessory's
  separate hosting tree must not rely on environment injection from inside
  the presentation modifier.
  The presentation host captures the compact accessory layout before animating.
  Opening and settled artwork both use the live expanded frame and clipping
  viewport, so late layout measurements can retarget the animation.
  Interrupted transitions invalidate older completion callbacks.
  A queue cover that is already offscreen stays hidden throughout collapse
  and reappears only in its settled mini slot.
  While the finger is down, artwork keeps its expanded size and moves only
  with the container. Only a committed release retargets it to the mini player.
  A stationary full-viewport UIKit probe resolves the screen/window corner
  radius through iOS 26's public concentric corner APIs. Earlier systems grow
  the mask from 0 to 32pt during dismissal. iOS 16 observes an animatable progress
  endpoint for transition completion, retaining revision checks when interrupted;
  iOS 17+ retains native withAnimation completion callbacks. Rounded viewports
  keep that radius throughout the Y slide; square viewports grow from 0 to
  32pt over the first 96pt of downward movement. After release into a
  committed dismissal, one animatable surface mask morphs into the pill's
  bounds while the cover retargets its mini slot; a canceled drag restores
  the whole expanded container. The same mask encloses background, controls
  and artwork throughout, without recreating the image reader.
  The same host renders one persistent `PlayerArtwork` at large resolution
  in both compact and expanded states. The mini player and iPad bar reserve
  its thumbnail space. The main player and lyrics header contain only
  `PlayerArtworkSlot` layout markers; the queue uses `QueueHeaderTrackingReader`
  for its native row.
  The compact cover destination is derived directly from
  the stationary native accessory. Keep its last valid frame while native
  accessory hosts are recycled, so a closing player cannot lose its target.
  Only the artwork shares geometry between layouts. Full and compact
  controls have independent layouts anchored at the container's top;
  the background fades with downward movement and becomes transparent in
  the pill. Cover transitions use the container's zero-bounce timing.
  The markers drive the image's position, size, corner radius and shadow,
  including paused scaling and interactive collapse; never add separate
  current-track images to them.
  Full-screen layouts share one compact transport/slider layout
  (`TransportControls(scale: 0.85)` with
  6pt vertical transport padding) across all pages. On iOS and macOS,
  `NowPlayingPresentation` stores the landscape panel in app preferences and
  restores it if the first opening after launch is in landscape.
  Regular-width landscape windows at least 900pt wide use `WideNowPlayingLayout`
  to reserve both columns across all pages. The playback column keeps the same cover slot,
  song metadata, scrubber, transport and volume. It slides horizontally
  between centered and split positions. Its artwork slot reports its frame
  within the column, and the presentation host applies the same horizontal offset and
  spring to the shared cover. On iPad the player uses the attached UIKit
  window's last active bounds and safe area when the overlay reports a
  conflicting aspect ratio during scene restoration. Window relayout is
  immediate. Opening or closing the side panel from the full-screen player's
  controls animates the playback column. The grabber and bottom actions stay fixed; the
  actions line up with the split columns' content (the playback title and
  controls on the left, the queue rows on the right).
  Switching between Lyrics and Queue only animates the right panel. Wide
  lyrics scrolling keeps playback controls visible. The wide transport puts
  icon-only Shuffle and Repeat at the ends of the playback row. The wide
  queue opens at a stable row between History and the upcoming sections.
  Continue Playing is a native pinned section header, showing the source name
  when available. The wide queue has no top edge fade, which would fade
  its pinned headers; their fill fades out over its last 18pt instead, so rows
  fade in as they leave it. A trailing spacer gives short queues room to reach the
  opening position. That row is magnetic like the compact current track:
  `QueueHeaderTrackingReader` marks it, and a release within 44pt of it into
  History returns to it, while one further in settles with Continue Playing
  below the viewport. Upcoming rows scroll freely. Compact queues keep the
  playback mode controls. Reduce
  Motion positions the column immediately and fades the right panel. On compact layouts,
  `PlayerContentLayout` positions the cover/lyrics metadata and both persistent artwork
  markers above those controls. The metadata layout slots stay mounted.
  Leaving the cover page moves its title/actions upward toward the compact
  header, scales them to 0.85 and fades them out; returning reveals them
  from 64pt below. Compact lyrics/queue metadata crossfades in place between
  those pages and moves downward only when returning to the cover page.
  Entering a panel from the cover delays its compact metadata by 160ms.
  Compact lyrics, queue rows and section headers float up 24pt after a 140ms
  delay, with a 380ms zero-bounce spring and fade; outgoing content fades
  downward over 180ms. Queue effects apply to row/header rendering, leaving the List,
  native current-song marker and viewport stationary. The content viewport
  clips these effects above the fixed playback controls.
  Page buttons animate their selection appearance while staying bottom-aligned.
  The footer uses its intrinsic height directly, so cover metadata grows upward
  without a measured-height feedback pass shifting the buttons during page changes.
  `PlayerPresentationState.panel`
  is the single page selection and derives the artwork destination synchronously.
  Lyrics/queue panels mount before their first switch; lyrics preserve scrolling
  and hidden lyrics stop their playback-following task. Hidden content loses
  hit testing and accessibility immediately. Reduce Motion uses short linear
  fades without content movement and a short linear artwork transition.
  `PlayerPageReveal` explicitly interpolates render progress, and its content
  descendants do not inherit an animation transaction. Never animate page
  selection, native List layout/scroll resets or artwork markers through a
  global transaction.
  In compact layouts, manually scrolling down through synced or plain lyrics
  collapses the footer (progress, transport, volume and bottom actions) and expands the lyrics
  viewport. Scrolling back or tapping lyrics restores it, as do changing panels,
  songs or fullscreen presentation. Playback-following scrolls and viewport
  resize callbacks do not toggle the footer. The footer stays mounted to retain
  slider state, with hit testing and accessibility disabled while collapsed.
  Collapsed sliders also stop excluding touches from the player dismiss pan.
  The compact queue is one native `List` matching the progress bar width and
  extending directly to its top edge: history, a current-track metadata
  row with an artwork layout marker, then the upcoming section with pinned
  mode/title controls. Cover/lyrics metadata stays mounted but is invisible,
  noninteractive and accessibility-hidden while the queue owns that row, so
  native scrolling also starts on its buttons. The sole
  artwork follows the marker's native scroll frame via a passive `UIUpdateLink`
  during dragging and deceleration; no second current-track image is created.
  A persistent animatable rectangular mask clips queue artwork to its viewport
  vertically, while spanning the full player width so the cover's shadow can
  extend into the page margins. It expands to the full surface on other pages;
  never conditionally replace
  the artwork's mask or let a scrolling cover paint over transport controls.
  Every compact queue entry, including reopening fullscreen with Queue selected,
  positions the current track at the top. The mounted queue registers a
  preparation callback that resets its offset before selection and supplies
  the artwork's top-row destination synchronously, before List layout catches
  up. It also keeps sampling its marker while hidden.
  `QueueHeaderTrackingReader` observes the existing pan without replacing its
  delegate and retains native rubber banding, row moves and swipe deletion.
  Slow/settled releases within 44pt snap to the current/upcoming boundary.
  Moving more than 44pt into history instead settles with the entire current
  row below the viewport; measured leading space makes this possible even
  for short histories. Coming back out of History works the same way round:
  `QueueScrollSnapAnimation.rest` keeps the side the queue last rested on, and
  leaving it by more than 44pt reaches the current track. A panel-owned `UIUpdateLink` drives the offset with a
  380ms cubic ease-in/out, keeping artwork and metadata in step even when
  the row is recycled. New touches or leaving Queue cancel the animation;
  Reduce Motion settles immediately. Fully hidden rows leave history free
  to scroll normally. `QueueScrollAnchors` owns the measured destinations.
  Snap/mode-button selection feedback uses the shared `haptic` modifier and
  respects the playback haptics setting. Queue list pans stay within the list,
  except downward pans starting on the current-track row while it is settled
  at its top anchor. That row cancels the List pan and dismisses the player;
  other rows continue to browse history. The grabber also dismisses the player.
- **Native macOS**: `ios/Aonsoku.xcodeproj` also holds the `AonsokuMac` target
  and scheme (macOS 15, sandboxed, `github.realtvop.aonsoku`). It links
  `AonsokuKit` and Perception, but neither SliderControl nor the Tailscale
  runtime: `TailscaleSupport.isAvailable` is false there, so the Tailscale links
  in Login and Server settings are hidden. Build, Nightly and tag releases
  use `.github/workflows/build-macos.yml` to package an arm64 and x86_64
  universal DMG. Push and PR builds sign ad hoc. Manual builds can enable
  Developer ID signing, and the main branch's Nightly and tag releases require
  it. The workflow reuses the iOS `ASC_KEY_ID`, `ASC_ISSUER_ID`, and
  `ASC_KEY_P8_B64` secrets for Xcode cloud signing and Apple notarization.
  It staples the ticket to the app before packaging the DMG. Electron's
  packaging matrix covers Linux and Windows.
  The window is laid out as a landscape iPad: the same sidebar, the pages'
  regular-width layouts, the same floating player bar, which opens
  into the same full player over the whole window. Change those in the shared
  files so that both follow.
  Shared list rows install swipe menus through `appSwipeActions`, which
  enables them on iOS and iPadOS only. On macOS, row actions are available
  through menus and other desktop controls.
  The app has one main `Window` scene (`MacWindowID.main`). `Router(style:
  .sidebar)` keeps one stack per `SidebarSection` (Home, Search, the library's
  categories, All Playlists and the user's playlists) in `sectionPaths`. `navigate(to:)` pushes
  on the selected section and closes Now Playing. `select(section:)` opens a
  section at its root, as the iPad's sidebar does. SwiftUI empties the new
  section's path a moment after a sidebar's selection changed, so a page pushed in
  the same update is lost. `sectionPath(for:)` takes changes for the selected
  section only, since SwiftUI also empties the path of a stack it takes down.
  `Mac/Shell/MacMainView` is a `NavigationSplitView` of
  `MacSidebar` and the selected section's `NavigationStack` (system Back hidden
  by `appStackPage`), under the shared `nowPlayingPresentation`. The toolbar
  shows Back while the section has a previous page. Forward is available in
  the View menu and via ⌘] while the section has pages Back left.
  The sidebar stays open and users can resize it from 200 to 320 points. The
  toolbar and View menu omit the sidebar toggle, and AppKit disallows collapse
  by divider or window resize.
  Featured album cards, album and artist rows and the shared tiles push through
  `Router.navigate(to:)` on macOS so the toolbar sees their navigation history
  (`AppNavigationLink`).
  `MacBackSwipe` recognizes the detail column's phased trackpad scroll events,
  accumulating motion across the initial samples to lock the gesture direction.
  Horizontal scroll views keep their gestures away from the column's leading
  edge. A few snapshots from before route pushes provide the interactive
  preview. Releasing past the return threshold pops the current stack. Reduce
  Motion skips the sliding preview. The size class is
  forced to `.regular` and the Mac's own `PadNavigationChromeState` always reports
  an iPad with its sidebar open, so shared pages take their iPad layouts. The
  selected section is saved in `@AppStorage("mac.sidebar.section")`, the window
  frame under the autosave name `AonsokuMainWindow`. `Router.openSettings` calls
  `settingsWindowOpener` when the shell set one, so shared pages open the
  Settings window instead of the account sheet.
  `MacSidebar` has the iPad's rows: Search and Home, the Library categories
  (`ContentSettings.libraryOrder` and `hiddenLibraryCategories`; they reorder by
  dragging, and the Library header's context menu opens Edit mode for hiding
  them), All Playlists (the page of every playlist, which the iPad's Library tab
  links to), the playlists with their covers, and Create Playlist. Playlists
  accept dropped `MacSongTransfer` songs (UTI `github.realtvop.aonsoku.songs`,
  declared in the Mac `Info.plist`).
  A click on the selected row, which the list does not report, takes its
  section back to the root (`MacSidebarReclick`), as in Apple Music.
  The bottom bar has the library sync's progress and `MacAccountBar`, the
  account, whose menu has the server ping, Sync Now, Settings and Sign Out.
  The window uses `.windowToolbarStyle(.unified)` and `fullSizeContentView` with
  a hidden title, a transparent toolbar background, and no top scroll edge
  effect or separator on either column. `MacSplitViewChrome` keeps a `52pt` top
  safe area on both columns so rows scroll visibly underneath it. The unified
  toolbar places AppKit's traffic lights in their concentric sidebar position
  in a window. In native full screen the signed-in shell suppresses AppKit's
  detached toolbar and shows three standard AppKit buttons at the same sidebar
  offsets, centered in the same `52pt` strip. `MacTitlebarPassThrough` keeps
  SwiftUI controls interactive outside the traffic lights in both modes. The
  sidebar drag strip and Now Playing close button reserve `92pt` in both modes.
  Login keeps its native toolbar, including the language menu.
  `MacStackPage`, `MacPageToolbar`, and `MacFilterField` share a single unified
  SwiftUI transparent top bar (`MacTopBarOverlay` + `MacWindowDragStrip`)
  across windowed and full-screen modes, using `PreferenceKey` for leading
  inline title and trailing width coordination. Only Home shows a large heading
  below the safe area (rendered natively inside `HomeView`'s scroll view so it
  scrolls smoothly through the transparent safe area); other pages and
  scroll-revealed detail headers show left-aligned small titles beside Back (or
  at the leading page margin) in the top bar. `appFilterField` is a capsule
  at the top bar's trailing end, cleared by Esc; Search has the iPad's full-width
  field over its page, also cleared by Esc, which ⌘F focuses (`Router.focusSearch`,
  taken once through `takeSearchFocusRequest`). Its page sits in a stack under the
  bar, or swapping the genres for the results would rebuild the field and drop
  the cursor. Selected again, the page is built anew but searches the field's
  text at once, showing the last results (`Router.lastSearch`) meanwhile.
  Pages add their actions with `appPageAction` or `appPageToolbar`, whose
  items step aside while Now Playing covers the page. Widths set with
  `navigationSplitViewColumnWidth` only apply after `toolbar(removing:)`. The
  top bar never gets a background of its own (`appToolbarColorScheme` does
  nothing on a Mac), so pages and tinted headers scroll beneath its items.
  Lists in sheets use `appResizableSheet`: an iPad sheet's 540×620 on a Mac, where
  a sheet is otherwise as high as its content asks for, closed by Esc. Such a page
  is an `AppSheetStack` with an `appSheetBar`, its title, close button and actions,
  and perhaps an `appSearchableDrawer` below it. On iOS that is the navigation bar.
  A Mac sheet leaves out the buttons of a navigation stack's bar or puts them below
  the page, so `Mac/Shell/MacSheetChrome` draws the bar over the page; only the
  editors, an `AppEditorStack`, have Cancel and Save below their forms, on the
  theme's bar color rather than the sheet's material.
  The library's songs, a genre's, an artist's and the favorite ones are a `Table`
  (`Mac/Library/MacSongTable`, the Mac's `SongCollectionView`): titles with the
  song's menu on hover, the download mark, duration, artist, album, genre, favorite and
  plays. A header sorts by its column, as the toolbar's menu does; right-clicking
  the header hides or shows columns (all but Title), and the columns' visibility,
  widths and order are kept in `mac.songs.columns`. The whole list
  loads at once and rows go by position. The table uses compact rows with
  native alternating backgrounds. A hairline above the table keeps it and its
  header below the toolbar and a page's pinned bar. The header of an empty last
  section, in the page's color, is the player bar's room.
  Other song lists are an `AppList` with a selection, which only a Mac uses, and rows
  tagged by `SongRowTag` position. The `AppList` uses iPad-height song rows and
  transparent unselected rows. Both inset their rounded selection highlights
  from the page edges and use the system foreground for text and controls on
  selected songs. A click selects. A double-click or Return plays from the first
  selected row. The right-click menu is `SongSelectionMenuItems` (Play, then the song's own
  menu for one song, or Play Next, Add to Queue, Add to Playlist, Like and
  Download for several), all through `appSelectionMenu`. Delete removes the
  selection from the user's own playlist, after the usual confirmation, unlikes
  it in Favorite Songs, after asking too, or removes it from Downloads
  (`appDeleteCommand`), and rows drag onto sidebar playlists
  (`appDraggableSongs`). Inside such a list `SongRow` reads
  `appRowsSelectable`: it leaves clicks and its menu to the list and shows a
  play button and its menu button on hover. Outside a list, as in an artist's
  popular songs, a Mac row plays on a click and shows them over a hover
  highlight. Rows and buttons take
  `AppMetrics` sizes (touch targets on iOS, denser Mac rows). On macOS,
  selectable song rows use 40pt artwork and 6pt insets on all sides, with
  thin dividers starting at the title. `MacPlaylistColumns` assigns the same
  tracks to playlist headings and rows. By default, duration stays visible,
  album and artist move from the subtitle into columns as the content widens,
  and extra-wide lists also show plays and audio quality. Dragging the leading
  edge of a metadata column resizes it. The playlist header intercepts mouse
  presses on dividers before the list starts range selection. Right-clicking
  the header opens the column visibility and reset menu. Widths and visibility
  are shared across playlists via `mac.playlist.columns.v1`. Album, playlist
  and artist detail headers use 184pt covers, centered details, 40pt page
  insets and a cover
  shadow contained inside the header. They keep the cover-tinted band shared
  with iOS. Other library, search and playlist picker
  rows use 34pt thumbnails. Album, playlist and artist tiles show a play
  button on hover (`appHoverPlayButton`), and
  horizontal shelves and Home's featured carousel get hover paging buttons
  (`appShelfPaging`, `AppCarousel`), since a mouse wheel scrolls only vertically;
  the carousel does not advance by itself while the pointer is over it. Shelves do not snap on a Mac (`appShelfSnapping`):
  in macOS 27 one inside a `List` that snaps and was paged by code crashes when its
  page goes away.
  Home's featured carousel does snap (`AppCarousel`), but on a Mac its scroll view
  has only a hairline of a leading inset: macOS 27 counts one twice, the sidebar's
  safe area and content margins alike, when it aligns a snapping scroll view again
  after a resize. Half of the margin is around the scroll view and half around each
  card instead; the hairline keeps the card before in the lazy stack, where it shows
  through the sidebar.
  The Mac player shares its layouts with iPad. `nowPlayingPresentation` draws
  `PadPlayerBar` in its floating glass pill (Liquid Glass on macOS 26, a material
  on 15) and keeps one persistent `PlayerArtwork` that transitions between the
  floating bar and the full-window `NowPlayingView`. Opening slides the
  full-window surface up from the bottom while animating the expanded content in
  and receding the floating bar (crossfading in place under Reduce Motion), and
  closing reverses the transition back into the bar.
  A landscape window at least 900 points wide gets `WideNowPlayingLayout`.
  Other windows use the compact layout. In place of the iPad's
  `PadPlayerBarSlot`, `Mac/Player/MacPlayerBarPlacement` publishes the bar's
  `PlayerAccessoryLayout` from the window's frame and the detail column's leading
  edge: centered in the column, 16 points above the window's bottom edge, in
  85% of `PadPlayerBarLayout`'s docked-sidebar width and height. The
  controls and artwork scale with the glass. A window that opens reports
  the sidebar's width twice over for a moment, so no edge past
  two narrow sidebars counts. The edge is reported while the split view lays out
  and applied after that layout. Pages scroll in `AppPageScroll` or `AppList`
  (plain SwiftUI ones on iOS), which on a Mac end with
  `MacPlayerBarPlacement.pageRoom` of their own: AppKit takes a bottom inset for a
  bar and passes no clicks on to the content there. The Mac `padPlayerBarInset()`
  only keeps what a page centers above the bar. The window's toolbar stays above
  the full player: it then has no background and shows only a light chevron that
  closes it, and the covered page gives up the keyboard until it shows again.
  Esc, ⌃⌘I and the grabber close it too; a Mac has no pull gesture.
  For songs with a known duration, `MacMiniPlayerProgress` shows a thin
  progress line under the artwork, metadata and song actions, using the
  selected device's clock. Hovering that line animates the center of the bar
  into a scrubber with elapsed and remaining times. Clicking or dragging it
  seeks on release. Hovering the artwork shows the same expansion icon
  as on iPadOS.
  On macOS, `MacMarqueeLayer` renders overflowing player metadata into a reusable
  image and translates it with Core Animation inside a fixed edge fade. Only
  visible player metadata in an onscreen window animates.
  The player's UIKit parts have Mac counterparts with the same names in
  `Mac/Player`: `MacPlaybackSliders` (`PlaybackScrubber`, which seeks on release,
  `VolumeSlider` and `AudioRoutePicker`; the bars widen under the pointer),
  `MacPlayerViewport` (the viewport's corner reader and the dismiss gesture, which
  do nothing), `MacQueuePanel` (`QueuePanel`), `MacLyricsText` (`LyricsText`,
  measured and drawn with AppKit; `LyricsMetrics` sizes the lines) and
  `MacRoutePicker` (an `AVRoutePickerView` labeled with the app's own string).
  The volume, in the full player and the menus, is `PlayerStore.setVolume`, which
  reaches `AppVolumeControl` (`audio.appVolume.v1`) locally or the controlled
  device remotely. There are no haptics on a Mac. The pieces both players draw
  (`PlayerArtwork`, `NowPlayingText`, `BufferingTrackStripes`,
  `NowPlayingBackground` and the `nowPlayingPalette` environment value) live in
  the shared `Features/Player/PlayerShared.swift`, the queue's headers and mode
  buttons in `QueuePieces.swift`.
  `MacQueuePanel` is one selectable `List` with the listening history, the user's
  queue (both with Clear) and the rest of the album or playlist, opening at what
  plays next and going back there when the song changes, except while the user
  has scrolled it or selected rows (they keep their place; playing a row of it
  still goes there); in a narrow window the playing song and the mode buttons
  stay above it.
  There a double-click or Return plays (a history song plays next, a queue row
  is jumped to), Delete removes from the queue or the history, rows drag to a new
  place in their section, and the right-click menu is the song's own menu for one
  row or Play, Add to Playlist and Remove for several. `PlayerStore` applies the
  iOS rules for asking before songs the user queued are replaced. The list is
  only built while it is shown: a hidden table would take every queue change,
  which AppKit reports as a reentrant table operation.
  The menu bar is `Mac/Shell/MacCommands`: File (New Playlist ⌘N), Edit
  (Search… ⌘F opens Search and focuses its field), View (Show/Hide Now Playing
  ⌃⌘I, Lyrics ⌥⌘L, Queue ⌥⌘U, Go to Current Song ⌘L for its album, Back ⌘[ and
  Forward ⌘], beside the system sidebar item), Playback (Play/Pause Space, Next
  ⌘→, Previous ⌘←, ten seconds on or back ⌥⌘→/⌥⌘←, volume ⌘↑/⌘↓, Shuffle, Repeat
  off/all/one through `PlayerStore.setRepeatMode`, Like, the sleep timer), Library
  (Sync Now ⌘R, Cancel), Window (only the main window among the windows to
  open) and Help (the repository, Native Player Debug…), titled
  through the Localizer. SwiftUI
  rebuilds `Commands` for an observed object but not for a Perceptible store
  read inside a menu, so `MacCommandState` mirrors what titles and enablement
  need under `withObservationTracking`. It also fills a submenu's items only
  when that menu opens, so the Playback shortcuts (`MacPlaybackShortcut`, shared
  with their menu items) and Go to Current Song, Back and Forward
  (`MacNavigationShortcut`) are matched and performed by `MacKeyRouting`, a local
  key monitor, rather than by possibly stale menu items. While a text view is
  first responder the Playback keys go straight to its window instead, so Space
  and Command-arrows edit the text; sheets and panels keep Space for their
  buttons.
  Settings (⌘,) is a `Settings` scene showing `Mac/Settings/MacSettingsView`: a
  toolbar-tabbed window (`TabView`) with native system-styled grouped `Form`
  panes (General, Appearance, Playback, Lyrics, and when signed in: Server,
  Storage with its Cache Manager sheet, and Cross-Device). `MacSettingsSceneRoot`
  applies the preferred color scheme and `ThemeContext` without overriding
  `.tint`, keeping native macOS controls on `AccentColor`, and omits mobile-only
  rows such as haptic feedback and the disabled iOS library-caching toggle.
  `Router.openSettings` maps requested pages to tabs (and opens the Cache
  Manager sheet for `.cacheManager`, or opens the standalone `MacAboutView`
  window `MacWindowID.about` for `.about` and Aonsoku ▸ About Aonsoku). Help ▸
  Native Player Debug… opens `Mac/Debug/MacDebugView` (window `MacWindowID.debug`), which
  replaces iOS's shake gesture: Playback (what plays, transport, the queues),
  Info (buffer, connection, memory, version) and Logs (level, source and text
  filters, Copy and ⌘C, Clear), read every two seconds from `DebugDataProvider`
  and `NativeLogger`. `MacAppDelegate` keeps the app and playback running when
  the main window closes (`applicationShouldTerminateAfterLastWindowClosed` is
  false), reopens the window from the Dock through the `openWindow` action the
  window registered, gives the Dock menu what plays with Play/Pause, Next,
  Previous and Like, and forwards activation to
  `AppLifecycleService.didBecomeActive` and `AppModel.didBecomeActive`.
  Resigning goes to `AppLifecycleService.didResignActive`, never to
  `didEnterBackground`: a Mac app keeps playing and drawing behind other apps,
  and the background transition would stop the coordination heartbeat and the
  published playback state. Termination saves the playback state before it
  returns (`AudioService.applicationWillTerminate()`).
  The Mac's system integration (storage locations, the Electron desktop app's
  downloads, Now Playing and the media keys, the coordination platform name,
  sleep/wake and network changes, the playback position through reloads and
  quitting) lives in `AonsokuKit` and is described with its seams below.
  Differences from the iPad: the window buttons and Back in the toolbar,
  a permanently docked sidebar, library links that push instead of selecting a
  row, no artwork zoom into album and playlist pages, an account menu and a
  Settings window instead of the account sheet, shelves that do not snap, and the Mac's denser rows, hover
  buttons, song tables, drag and drop and menus. Gaps of a finished Mac app:
  clicks, hover, drags, real key presses in an active app and VoiceOver have not
  been tried by hand: the snapshot mode drives the stores and synthesized events.
  No real sleep/wake, headphone unplugging, media key or Control Center session
  has been observed on a Mac either.
  DEBUG builds have a snapshot mode for looking at the app without a screen:
  `Aonsoku --snapshot-dir <dir> --snapshot-server <url>` (user/password `qa`
  unless `--snapshot-user`/`--snapshot-password`, `--snapshot-scenes a,b` to
  pick scenes, `--snapshot-activate` to draw windows as key,
  `--snapshot-appearance dark` or `light` to draw them so) signs in, walks
  `Mac/Debug/MacSnapshotScript`, writes each window as the window server draws it
  (Liquid Glass included) to a PNG with an accessibility dump plus `menus.txt`
  and `report.txt`, signs out and quits. A relative `<dir>` lands in the sandbox
  container's `tmp`; the run keeps its credentials in a keychain item of its own
  (`KeychainManager.debugServiceSuffix`), since an ad-hoc signature changes
  with every build. Run it sandboxed (`CODE_SIGN_IDENTITY=-`) and with
  `AONSOKU_DATA_ROOT` and `AONSOKU_DESKTOP_DATA` pointing at scratch folders: an
  unsigned build is unsandboxed and keeps its data in
  `~/Library/Application Support/github.realtvop.aonsoku`, and either build reads
  the Electron app's real folder unless the variables say otherwise.
  `App/`, `Compatibility/`, `DesignSystem/`, `Features/` and `Resources/` are
  synchronized groups shared by both targets, so a file added to one compiles
  for both. What must stay iOS-only is excluded from the Mac target by a
  per-target `membershipExceptions` set in `project.pbxproj`: in `App/`,
  `AonsokuApp`, `AppCommands`, `AppDelegate`, `MainTabView`,
  `PadTabBarController`, `ShakeToDebug` and `SiriMediaIntentHandler`; in
  `DesignSystem/`, `DetailZoomTransition` and `PadNavigationChrome`; in
  `Features/Player/`, `LyricsText`, `PadPlayerBarSlot`, `PlaybackSliders`,
  `PlayerAccessorySlot`, `PlayerDismissGesture`, `PlayerViewportCornerReader`,
  `QueueHeaderTrackingReader` and `QueuePanel`; and in `Resources/`,
  `CarPlaySceneDelegate`, the iOS `Info.plist`, entitlements and
  `Assets.xcassets`. CarPlay, Siri media intents and the lock-screen artwork are
  iOS-only.
  A new iOS-only file in a shared folder breaks the Mac build until it gets
  the same exception and, when shared code uses it, a Mac counterpart with the
  same name; the player's layouts, presentation and platform-neutral pieces stay
  shared. `Mac/Shell/MacSharedChrome.swift` provides page headings and soft
  scroll edges. Shared artwork zoom and iPad pointer highlights are iOS-only.
  Mac-only files live in `ios/Aonsoku/Mac/`, which only the Mac target
  includes: `AonsokuMacApp` (entry point, `NSApplicationDelegateAdaptor`),
  `Shell/` (window shell, sidebar, menu commands, desktop migration),
  `Settings/` (toolbar-tabbed Settings tabs, Cache Manager sheet, and
  `MacAboutView`), `Player/`
  (the floating bar's place and the player's Mac counterparts), `Debug/` (the
  Native Player Debug window, and the DEBUG-only snapshot mode), its own
  `Info.plist` and `Aonsoku.entitlements` (app sandbox, outgoing network, and
  read-only access to the Electron app's data folder and to a folder the user
  picks), and an `Assets.xcassets` with the macOS app icon. The bundled Poppins is registered
  at launch by `BrandFont.registerBundledFonts()`; iOS lists the fonts in
  `UIAppFonts`. `RootView` is generic over the signed-in shell
  (`RootView { MainTabView() }` on iOS, `RootView { MacMainView() }` on macOS), so
  session, sign-in and account-switch handling stay shared.
  Screens do not branch on the platform. API gaps are closed by `app`-prefixed
  modifiers in `Compatibility/` (`ViewCompatibility`, `PlatformCompatibility`,
  `ScrollCompatibility`): `AppBindable` (SwiftUI's `Bindable`, because
  `Perception.Bindable` is obsolete from macOS 14), `appTitleDisplayMode`,
  the `.appTrailing` toolbar placement, `AppSheetStack` and `appSheetBar`,
  `appToolbarColorScheme`, `appURLField`, `appAutocapitalization`,
  `appSearchableDrawer`, `appSearchField`, `appFilterField`, `appPageToolbar`,
  `appResizableSheet`, `appShelfSnapping`, `AppCarousel`, `appSafeAreaBar`,
  `appStackPage`, `appGroupedFormStyle` (`ThemedForm` draws grouped,
  and a field in a labeled row hides its own title and ends at the row's
  trailing edge, on a Mac),
  `appFormFieldLabelHidden` (a field under a header that names it),
  `appPageTabViewStyle`, `appAlwaysEditing`, `Image(platformImage:)` and
  `AppDevice` (device name and platform, whether it is an iPad).
  `appGlassButtonStyle(prominent:)` draws its own tinted capsule on a Mac, since
  AppKit greys prominent buttons out in inactive windows. AppKit puts QuickDraw's
  `RGBColor` next to `AonsokuKit.RGBColor`, so the app declares a typealias that
  wins. Write `#available(iOS 26, macOS 26, *)` for iOS 26 APIs: with `iOS 26` alone
  the `*` counts macOS 15 as new enough and the Mac build fails. `ToastOverlay`
  shows toasts in a click-through floating `NSPanel` centered under the active
  `NSApp.keyWindow` (or its `sheetParent`, falling back to the main window;
  a `UIWindow` on iOS), so a toast stays above sheets and Settings windows; it hides while
  the app is in the background. Scroll observation uses the iOS 18 / macOS 15
  SwiftUI APIs on macOS; the UIKit observers exist only for iOS 16/17. Synced
  lyrics drive the scroll view itself, as `AppScrollView` (`UIScrollView` or
  `NSScrollView`) found by `LegacyScrollObserver`, on the frames of
  `ViewUpdateLink`.
- Android Home displays an account/server-scoped native mirror of
  `home.snapshot.v1` on its first frame, then reads and refreshes the core
  snapshot through Library RPCs. The core imports an older mirror once,
  fills missing sections from local metadata and applies the 24-hour
  carousel policy. Pull-to-refresh rerolls up to ten albums from local
  metadata, including offline. Each online section refreshes independently.
  Successful section updates preserve carousel age, and sign-out clears both
  snapshots.
- Android `LibraryService`
  (`github.realtvop.aonsoku.plugins.data.LibraryService`) remains the native
  Room adapter for lyrics, image and download metadata, and legacy library
  migration. Compose library queries and sync use the core client in
  `AppGraph`.
- `PlaybackService` implements the typed Android `AudioService` contract in
  `audio/AudioService.kt`. Its `StateFlow` playback/queue snapshots and
  independent `SharedFlow` event stream are available from
  `PlaybackService.LocalBinder.getAudioService()`; player, MediaSession,
  foreground-service, audio-route, and system-volume resources remain owned by
  `PlaybackService`. It also maps ExoPlayer errors to `AudioEvent.Error`,
  publishes coordination snapshots on playback/queue changes, and forwards
  system-media commands issued during remote projection to the coordination
  port. The media session reports local buffering as Media3's
  `STATE_BUFFERING` with Pause, and the notification it builds itself follows
  the same intent (`Util.shouldShowPlayButton`): it keeps Pause while the
  player waits for audio, and its button pauses then. From Android 13 the
  system draws the notification's and the lock screen's media controls from
  the session instead and shows its own loading spinner for
  `STATE_BUFFERING`, which is kept as the platform's own look. The playback
  snapshot carries that intent as `playWhenReady` beside ExoPlayer's
  `isPlaying`,
  which is false while the player waits, and is published again when only
  the intent changes, as when the user pauses during a wait. The
  coordination snapshot's `isPlaying` is that intent too
  (`getFullStateOnMain`), and such a change republishes it.
- Android queue resolution by song/album/playlist ID, queue edits, handoff
  preparation/rollback, and sleep timers are `AudioService` commands executed
  by `PlaybackService`. Queue commands resolve local songs from the admitted
  unified library, preserve the existing context/user/shuffle/history order,
  and return `AudioCommandResult` errors for missing local data or failed
  handoffs. Playback persistence and scrobble buffering are also owned by
  `PlaybackService`.
- Android offline audio is owned by the application-scoped
  `audio/AudioCacheService` (`AppServices.audioCache`), not by
  `PlaybackService`: the files in the audio cache directories, their index
  (rows of type `audio` in the Room `cacheMeta` table, carrying the source
  `explicit`, `smart`, or `lru` and the smart-download triggers), and the one
  download queue (four at a time; what plays now before the user's downloads
  before smart downloads; a song is never fetched twice at once). It publishes
  `cached` and `downloads` as `StateFlow`s plus `AudioCacheEvent`s. A request
  for a song that is already kept fetches nothing and only changes the owner
  when it outranks what the file was kept for. The user's downloads are
  written to `pending-downloads.json` until they succeed and run again on
  `resume()` after a passing failure; `AudioUnavailableException` (the server
  refused, or sent a Subsonic error document instead of audio) drops them.
  Files without an index row (the Capacitor app kept its index in the
  WebView) are adopted as explicit downloads, the one kind that is never
  removed automatically. `NativeDownloadManager` is only the transfer of one
  song into the cache (an OkHttp call, cancelled together with its
  coroutine). `PlaybackService` asks for an `lru` copy of what it
  streams and touches the cached file it plays; it has no download state of
  its own.
- Android authentication and Subsonic HTTP access are owned by the
  application-scoped `bridge/AuthenticationService`. It owns the encrypted
  credential store, login/fallback probing, server discovery, and typed
  requests. `LibraryService`, `PlaybackService`, download/source resolution,
  and native scrobbling use the same authentication service.
- Android preferences are owned by the application-scoped
  `preferences/PreferencesService`, which wraps `NativePreferencesStore` and
  preserves the `pref.` keys, queue-state key, play-history codec, and existing
  serialization. It exposes a shared change flow.
- Android `AppServices` owns the process bridge, authentication, preferences,
  library assets, and legacy audio cache. `PlaybackService` registers its
  `AudioService` for radio and foreground media surfaces. The app's
  `CoordinationManager` watches its account's core socket and dispatches
  remote commands and handoffs through the playback RPCs. The old
  `CoordinationRuntime` remains available to legacy consumers and provides
  the saved registration for migration.
- Service boundaries and binding/lifecycle rules are documented in
  `docs/android-native-services.md`.
  Android sign-out awaits playback clearing, invalidates scrobble submissions,
  drops pending scrobbles and listening history, and clears remembered song
  metadata before credentials can change.
  Sign-out also removes selected lyrics bodies and their per-song choice,
  disabled and offset metadata, in addition to ordinary lyrics caches.
  Artwork requests carry a publication generation; clearing the image cache
  invalidates old downloads before serializing file/index publication. Sign-out
  also resets application-owned artwork tasks, including queued requests.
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
  disabled (see the `Platform/` bullet below). Do not use `@available(iOS 18.1, *)`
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
    where every file lives; see "Mac and Electron on one Mac" below.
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
- **Mac and Electron on one Mac.** The native Mac app and the Electron desktop
  app can be installed and running side by side against the same server, so the
  Mac app is kept apart from the Electron app's data on purpose.
  - *Storage.* `StorageLayout` is the only source of paths: every component
    takes a layout (default `StorageLayout.current`) and tests inject one. iOS
    keeps the paths every existing install uses, pinned by `StorageLayoutTests`:
    `Application Support/Aonsoku/{Database,ImageCache,AudioCache,Tailscale}` and
    downloads in `Documents/AudioCache` (playback looks in the legacy
    `Application Support/Aonsoku/AudioCache` first, file management in
    `Documents/AudioCache` first). The Mac keeps the database, the downloads
    (`AudioCache`) and the Tailscale directory below
    `Application Support/github.realtvop.aonsoku` and the purgeable cover/avatar
    cache in `Caches/github.realtvop.aonsoku/ImageCache`, with the same
    sub-paths inside the sandbox container or outside it (an unsigned build). It
    never writes or clears `Application Support/Aonsoku`, which is the Electron
    app's `userData`, or `~/Documents`, and reads the former only for the
    migration and the downloads import below: `AudioService` resolves,
    deletes and clears audio only in the layout's `audioManagedDirectories`, and
    `NativeSourceResolver` searches only `audioLookupDirectories`. A process that
    hosts XCTest gets a throwaway layout (`aonsoku-kit-data-<pid>` in the
    temporary directory, removed at exit) in every configuration, so `swift test`
    cannot reach the real folders; DEBUG builds also honor `AONSOKU_DATA_ROOT`
    (everything below one directory), `AONSOKU_DESKTOP_DATA` (the desktop app's
    folder to look in) and `AONSOKU_DESKTOP_KEY` (the password of that folder's
    encrypted files, in place of the keychain's). Release builds read none of
    them. The Mac never opens a WebView for Capacitor-era data
    (`supportsLegacyWebImport` is false there).
  - *Not shared with the Electron app, deliberately.* Each app keeps its own data
    and nothing stays in step between them afterwards. Never carried over:
    coordination tokens and `deviceId` (the Mac registers its own device), the
    library JSON and database (the Mac syncs its own from the server),
    `CoverCache` (covers are downloaded again), scrobbles Electron has yet to
    submit, its volume (which it does not keep), and window state.
  - *Migration from the Electron app* (macOS only, one way). When the Mac app
    starts with nothing of its own (nobody signed in, no library owner or
    completed sync, no pinned items, no play history) and Electron is signed in
    on this Mac, `DesktopMigrationStore` asks whether to take its data over
    (`Mac/Shell/MacDesktopMigration`, a sheet over the login screen). Not Now is
    remembered (`desktop.migration.answered.v1`); a denied or failed attempt is
    not, and the login screen keeps a "Migrate from Aonsoku Desktop…" row for as
    long as there is something to offer. Detection (`DesktopAppDataReader.signIn`)
    looks only at whether `store/native-credentials.json` holds a sign-in and
    whether reading it and `store/native-preferences.json` takes a password; it
    never reads the keychain. `DesktopAppDataReader.read` then takes the sign-in,
    the renderer's zustand documents (the latter file) and the queue with its
    position (`NativeAudio/playback-state.json`, or the renderer's `queueState`).
    Both stores are encrypted with Electron's `safeStorage`: `ElectronSafeStorage`
    reimplements it (PBKDF2-HMAC-SHA1 over the password of the keychain service
    "Aonsoku Safe Storage", AES-128-CBC), and `ElectronKeychain` reads that
    password, for which macOS asks for the login password. Files still in plain
    text need none. `AppModel.adoptDesktopApp` puts it all to use without asking
    the server: `SessionStore.adopt`, `SettingsMigration` over Electron's
    documents (settings, pinned items, play history, lyrics choices),
    `AudioService.adoptPlaybackState` (restored paused, with `aonsoku-media://`
    references), and the normal start of the account's stores; a failure signs
    out again and removes the account data it had stored. The downloads import
    below follows in the background, and smart downloads wait for it. Adding
    something to the migration means adding it to one of those steps and to
    `DesktopAppDataReaderTests`/`DesktopMigrationTests`; neither may look at the
    real Electron folder or keychain, so `AppModel` takes the desktop app to look
    at as a parameter (nil by default for tests).
  - *Downloads import* (Settings → Storage → "Import downloads from Aonsoku
    Desktop…", macOS only). `DesktopImportSection` shows `DownloadsStore`'s
    `DesktopImportState` and calls `refreshDesktopDownloads()` (the default
    place), `chooseDesktopDownloads(at:)`, `rescanDesktopDownloads()` (the folder
    used last, or the default place when there is none), `importDesktopDownloads()`
    and `cancelDesktopImport()`; results carry a generation, so a scan or import
    superseded by sign-out publishes nothing. `DesktopDownloadsImporter`
    (`Migration/`) copies Electron's `AudioCache`, which holds
    `<base64url(songId)>.<ext>` and `<base64url(songId)>.json`
    (`electron/main/native/audio/cache.ts`), into this app's cache. The Electron
    folder is strictly read-only: nothing is created, changed, moved or deleted
    below it (a `chmod -R a-w` fixture stays byte-identical). An entry counts only
    when its metadata decodes, `songId` encodes to the cache id in the file name,
    and the audio file is a plain `<cacheId>.<ext>` sibling that is a non-empty
    regular file (links, temporary files and interrupted downloads do not
    count); the rest is reported as skipped. A copy is an APFS clone where
    possible and chunked otherwise, into a temporary file in this app's cache,
    checked against the source size and renamed into place, followed by the same
    metadata JSON and a `cacheMeta` row of type `audio` and source `explicit`
    (never evicted automatically). The import checks free space first (plus a
    64 MiB reserve), is idempotent and resumable (a song already here is only
    registered, and a streamed or smart copy is promoted to a download),
    isolates a failing song from the others, stops cleanly on a full disk or a
    cancel, refuses this app's own cache as a source, removes the temporaries of
    an interrupted run, and uses no network. `DesktopDataLocator` finds the
    folder through the real home directory (`getpwuid`, because
    `NSHomeDirectory()` is the container when sandboxed). The sandbox lets the app
    read that folder and no other
    (`com.apple.security.temporary-exception.files.home-relative-path.read-only`,
    which Developer ID allows and the Mac App Store asks to justify);
    for one that is elsewhere the row asks the user to choose it (`FolderPicker`,
    `com.apple.security.files.user-selected.read-only`). Access to a chosen folder
    lasts for the session; no bookmark is stored. The strings
    (`native.mac.desktopImport.*` in `ios/native-locales`) are translated for
    Simplified Chinese and English placeholders in the other locales. Tests use a
    fixture that
    mimics Electron's `userData`, built from `cache.ts` in a temporary directory
    (`ElectronUserDataFixture`); there are no real Electron-written audio files
    on the development Mac, so playing an imported one has not been tried.
  - *Now Playing and media keys.* Only `SystemMediaSession` touches the system's
    media surface. A load creates the Now Playing entry; position and rate
    refreshes only update an existing one, and late artwork republishes the
    current elapsed time. While the app counts this device as buffering (its
    last `bufferingChanged` event or a `.loading` state), the entry keeps the
    playing state, and with it Pause, but has a rate of 0, so the system's clock
    stands still with the app's; a recovery's stall republishes it although no
    state changes. `playbackState` is set explicitly, and `.stopped` with
    no entry is reported when nothing is loaded, so the app stops being the
    target of the media keys. A restored, paused queue publishes nothing until
    the first load or play, so launching does not take the keys from another
    player. The system is given text, numbers and decoded artwork, never a URL or
    credentials. While remote playback is projected, the commands (play, pause,
    toggle, next, previous, change position, like) go to the controlled device.
  - *Coordination.* iOS keeps registering as `capacitor-ios`; the Mac registers as
    `macos`, a device apart from the Electron app's `electron`. None of the Rust
    server (which stores the string), the Worker (any non-empty string of up to
    128 characters) and the web (laptop icon for `mac`, checking `ios` first)
    needed a change.
  - *Sleep, wake and the network (Mac only).* A Mac app is never in the
    background, so nothing else would notice the connections a sleep or a change
    of network interface killed. `AppModel` observes `SystemPowerEvent`s and,
    where `PlatformPower.reconnectsOnNetworkPathChange` is true, the path changes
    `NetworkMonitor` reports (an interface change while online; the first path
    and an offline-to-online step are not changes). Will-sleep goes to
    `AppLifecycleService.systemWillSleep()`, which has
    `AudioService.applicationWillSleep()` write the playback state before it
    returns and send pending scrobbles. Wake and path changes go to
    `connectionMayHaveChanged()`: a stalled stream's recovery retries now instead
    of after its backoff (an attempt under way is made again, neither using up an
    attempt); the coordination socket is replaced at once when it is missing or
    still connecting, and one that only looks alive must answer a ping within
    `connectionValidationTimeout` (5 s) or is dropped for a fresh ticket;
    pending scrobbles are retried; and `LibrarySyncStore` reruns a sync that
    failed or was interrupted, ignoring the five-minute throttle (offline,
    metered and signed-out states still hold it back). A healthy stream, a local
    file and playback that already gave up are left alone: only the user's play
    restarts a stopped song, however late the network returns. Both calls are
    ignored outside the active and foreground phases. Tests inject the events and
    check the socket against a real WebSocket server on the loopback interface
    (`LocalWebSocketServer`); nothing sleeps the machine.
  - *Position through reloads and quitting.* A reload replaces the player's item,
    and a player reports the time of the item it holds (zero until the saved
    position has been sought), so `AudioService.currentTime` keeps reporting where
    recovery will seek to while a recovery reload waits; a user seek still moves
    it at once, and the player is trusted again after the seek. `shutdown()`
    (called by `applicationWillTerminate()` after its flush) saves once through
    `PlaybackStatePersistence.finish()` before the player is taken apart, and
    writes nothing more until `start()` installs a state provider again: an
    asynchronous save that ran while the player held no item would replace the
    position with zero. A deinit only flushes asynchronously, since it cannot wait
    on the persistence queue. `AudioServiceTerminationTests`,
    `ReloadWindowPositionTests` (in `StreamRecoveryTests`) and
    `AudioServiceSleepTests` pin this; one of them uses a probe player that acts
    the moment its items are removed.
- Platform/runtime detection is centralized in `src/utils/capabilities.ts`,
  with lower-level helpers in `src/utils/desktop.ts` and
  `src/utils/platform.ts`.

### iOS lock-screen artwork

AonsokuKit Audio/LockScreenArtwork*.swift owns iOS 26 immersive static/animated artwork, DAV2 FP16/P8/P6 model downloads, resource policy and the leased video cache. Earlier systems retain normal artwork. ArtworkPreferences exposes SwiftUI model/video management; original-quality image publications must not be overwritten by thumbnails. AudioService prepares immersive artwork for local system media. Run `node scripts/ios/test-lock-screen-artwork.mjs`, `node scripts/ios/test-dynamic-cover-interface.mjs`, `node scripts/check-ios-strings.mjs` and `bash scripts/test-ios-native.sh`. Model downloads are opt-in through `AONSOKU_TEST_MODEL_DOWNLOAD=1`.

### State Management

Two complementary systems:

- **Zustand** (`src/store/`) — client state with `immer`, `persist`,
  `devtools`, and `subscribeWithSelector` middleware. The player store is now
  modularized under `src/store/player/`; `src/store/player.store.ts` is mainly
  a compatibility export surface.
- **TanStack React Query** (`src/queries/`) — server/native data reads,
  caching, and invalidation. Query client configuration lives in
  `src/lib/queryClient.ts` with refetch-on-window-focus disabled.

Web/Electron Home queries use `useCachedHomeQuery` to restore per-section
`home.snapshot.v1` entries from IndexedDB, keyed by primary server and username.
Only the carousel keeps its selection for 24 hours; manual refresh/expiry
samples up to ten local albums (also offline), falling back to the server when
no owned metadata exists. The Web sync worker and main-thread fallback tag T2
album rows with `libraryOwner` in the same transaction as replacing the table;
reservoir sampling excludes foreign and unowned rows. Auth changes cancel an
in-flight worker sync. Electron records the album snapshot's owner at sync and
returns it through optional `PaginatedResult.libraryOwner`; its local random
query uses Fisher-Yates shuffling. Configured primary/fallback addresses share
the same account scope. Legacy unowned metadata needs a successful sync before
local sampling, while existing Home snapshots remain reusable.
Every other Home section, including Explore and pinned items, publishes a
successful network response immediately, before its snapshot write completes.
Explicit Web/Electron login and logout set a durable account-reset marker and
reload the renderer after flushing native preference writes. Before importing
stores, workers or the router, bootstrap removes the old resource databases,
media CacheStorage, pins, history, queue and per-song lyrics choices; device
appearance/playback preferences survive. Other open tabs reload on the marker.
Failed cleanup retains the marker and prevents mounting the new account.
Electron also clears native library/artwork/audio/queue/history before explicit
login or logout, fencing old sync, image and audio download completions.
Changing the primary server uses the same reset boundary on Web/Electron and
Android, including coordination registration; fallback-only edits retain the
declared account. Android waits for canceled metadata sync to finish before
deleting its old library and restarts services after a successful address edit.
Failures retain cached content, missing scoped data uses placeholders/empty
offline results, and only carousel timestamps govern the 24-hour retention.


Persistent browser-side library/cache data uses Dexie in `src/store/library-db.ts`
and IndexedDB helpers in `src/store/idb.ts`. Offline-capable UI paths generally
go through `src/lib/offlineQueryClient.ts`, which tries IDB/native data before
network when an offline function is available.

Playback state restore is owned by the runtime that owns playback. In the
shared TypeScript app, when the native playback backend is active
(`shouldUseNativePlaybackBackend()`, Electron with the desktop native-audio
bridge), the native layer is the single source of
truth for the restored queue and progress:
`src/store/player/persistence.ts` skips the renderer-side IDB songlist rehydrate
so `syncFromNative()` (`src/player/queue-controller/native-controller.ts`) sees an
empty renderer songlist, takes the cold-start branch, sets
`nativeDrivenTransition`, and the `AudioSrcChange` effect in
`src/app/components/player/audio.tsx` skips re-issuing `load()`. The Electron
main process restores position itself in
`electron/main/native/audio/service.ts` `#restorePlaybackState()` (persisted via
`playback-state.json`). libmpv receives restored/handoff progress through the
per-file `loadfile` start option, because its asynchronous load command returns
before the new source can accept a seek. Desktop writes are coordinated asynchronously outside
the playback-command FIFO: full-state changes use a 500ms debounce, progress
uses a 5s/meaningful-change throttle, and the store serializes atomic temporary
file replacements so older writes cannot overwrite newer state. Clear cancels
pending work before removing the file, while queue-transaction rollback and
service/app shutdown flush the latest snapshot; persistence failures remain
isolated from playback. The desktop singleton defers restore until
`setupDesktopNativeAudioIpc()` installs its stream/download/artwork resolvers
and calls the service's idempotent `ready()` lifecycle, so a restored uncached
`aonsoku-media://stream` source is translated before libmpv loads it. The
web/Electron-fallback path still rehydrates the songlist from IDB and drives
`load()` + `pendingResumePosition` from the renderer. Native iOS restores its
queue, paused state and progress directly in `AonsokuKit.AudioService`; the
SwiftUI `PlayerStore` observes that authoritative snapshot.

### Sync Architecture

Metadata/library sync is runtime-specific:

- **Web**: `src/service/cache/sync-worker-adapter.ts` creates
  `src/service/cache/sync.worker.ts` and communicates with it via Comlink.
  The worker owns its own Dexie instance, receives auth via
  `initAuth`/`updateAuth`, and bridges sync state/query invalidation back to
  the main thread.
- **Worker fallback**: if Web Workers are unavailable, sync falls back to
  `src/service/cache/metadata-sync.ts` on the main thread.
- **Electron**: sync uses
  `src/native/data/native-sync-adapter.ts` and the runtime's
  `AonsokuNativeData` implementation. Electron implements the bridge in
  `electron/main/native/data/`; it does not fall back to the browser
  Worker/IndexedDB sync path.
- **Android (native)**: `LibrarySyncCoordinator` schedules `Sync.run` on the
  packaged QuickJS bridge. It projects stream progress onto the Compose
  sync state and drains the run before account cleanup.
- **Native iOS and macOS**: `LibrarySyncStore` schedules foreground metadata
  sync and consumes the unified core's `Sync.run` stream over QuickJS.
  Apple cover art downloads use the existing native cache and concurrency
  settings. `AppModel` disables the legacy scheduler's foreground timer.
  The native scheduler continues to handle iOS system background refresh.

### Data Flow

```text
Subsonic/Navidrome server
  -> src/api/httpClient.ts / src/api/nativeHttpClient.ts
  -> src/service/*.ts or src/native/* facades
  -> src/queries/*.ts and src/lib/offlineQueryClient.ts
  -> React components
```

For native runtimes, album/song search and list queries may read through
`AonsokuNativeData` instead of directly calling Subsonic services. When changing
library data behavior, check the online service path, IDB/offline path, and
native data facade.

Electron follows the same renderer/native ownership boundary as Capacitor:

- Renderer code calls the shared native bridge, data, audio, and coordination
  facades. It must not open Subsonic/coordination HTTP or WebSocket connections.
- `electron/main/native/bridge/` owns credentials, login, server probing, and
  generic Subsonic requests.
- `electron/main/native/data/` owns metadata sync, persistent library queries,
  lyrics metadata, and cover/avatar downloads. Its `syncAll` and
  `syncIncremental` paths honor `includeCoverArt`, `coverArtConcurrency`, and
  `useAlbumCoverForSongs`, downloading the required cover IDs into the main
  process `CoverCache`. Display misses, renderer auto-cache, and native sync
  share the data service's per-ID/size download coordinator: a larger in-flight
  request satisfies smaller callers, while a larger request queued behind a
  smaller one upgrades after rechecking the cache. Cover files are published
  through unique temporary files and atomic renames under a final size guard;
  delete/clear generations prevent stale downloads from restoring invalidated
  entries. Each publication carries a stable content revision and emits
  `coverCacheChanged`; the renderer mirrors that revision into its cache index
  so mounted images refresh after native sync or a cache upgrade.
- `electron/main/native/preferences/` owns Electron desktop preference
  persistence exposed through `AonsokuNativePreferences`; renderer-side
  Zustand/UI preference stores should use `src/store/native-storage.ts` instead
  of adding new Electron renderer `localStorage` persistence.
- `electron/main/native/coordination/` owns coordination HTTP, token/config
  persistence, and the realtime WebSocket.
  Desktop credentials, coordination tokens and renderer preferences are
  persisted through `ProtectedValue` with Electron `safeStorage`. Legacy
  plaintext values migrate on read. Without secure OS encryption (including
  Linux `basic_text`), new secrets stay in memory for the current process.
  Web/Electron sign-out disconnects coordination locally and erases its tokens
  and history outbox before changing credentials. Android keeps registration
  only for its recorded primary-server/user identity; missing or mismatched
  ownership drops tokens before reconnecting.
- `electron/main/native/media-protocol.ts` resolves renderer-facing
  `aonsoku-media://` cover/avatar/stream identifiers and injects credentials in
  the main process. Renderer code must not construct authenticated server URLs.
  The image proxy (`getCoverArt`/`getAvatar`) is bounded by a main-process
  `AsyncLimiter` (`electron/main/native/concurrency.ts`, concurrency 6), serves
  disk-cached covers first via `DesktopNativeDataService.readCoverWithMeta`
  (skipping the network when the cached copy is at least the requested size),
  and delegates misses to the data service's shared cache download. Its 15s
  stall timeout and renderer cancellation stop only that display request's
  wait, not the shared cache work. `stream` stays on Node's default global
  `fetch` (no body timeout, so buffered-playout backpressure never aborts it);
  it is separated from the image flood because images/metadata no longer use
  the default agent. Bridge `downloadBinary`/`performRequest` and the
  media protocol's startup fallback go through a dedicated undici `Agent`
  (`electron/main/native/bridge/http-agent.ts`, 16 connections per origin,
  `headersTimeout`/`bodyTimeout` set) via `subsonicFetch`, so image and
  metadata traffic shares one raised connection ceiling instead of saturating
  Node's default low-limit global pool and starving IPC handlers.

### Native iOS System Media Suggestions

When local playback starts on a different album, `AudioService` uses
`Platform/SiriAlbumSuggestions.swift` to donate a SiriKit Play Media interaction
on iOS. The macOS implementation reports the feature unavailable. The iOS
implementation uses the shared artwork cache and scopes the album identifier
to the signed-in server and user.
`MediaSuggestions.intentdefinition` enables container-only suggestions.
`SiriMediaIntentHandler` plays a selected album from the local library or
the server if it is missing locally. iOS decides when and where it shows
suggestions, including the idle Now Playing controls.

### Native iOS CarPlay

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

### Cross-Device Coordination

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
- Native iOS uses `AonsokuKit.CoordinationService` and `CoordinationStore`
  directly. The service owns HTTP, WebSocket reconnects, snapshots, remote
  commands, and handoff transactions against `AudioService`.
- The native Mac app runs the same `AonsokuKit` service. It registers as
  platform `macos` (iOS keeps `capacitor-ios`, so existing registrations stay
  valid), a device apart from the Electron desktop app's `electron` on the same
  Mac; tokens and `deviceId` are not shared with Electron. After sleep or a
  network change it checks its socket and replaces a dead one (see "Mac and
  Electron on one Mac").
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

### Routing

React Router v6 uses hash routing (data router via `createHashRouter` in
`src/routes/router.tsx`). Route constants live in
`src/routes/routesList.ts`. Auth is enforced via loaders
(`protectedLoader.ts`, `loginLoader.ts`) — always use named route constants from
`ROUTES` rather than hardcoded strings.

The base layout's page outlet (`src/app/layout/main.tsx`) uses
`KeepAliveOutlet` (`src/app/layout/keep-alive-outlet.tsx`) instead of a plain
`<Outlet />`. Previously-visited route subtrees are kept mounted but hidden
(`display: none`) and toggled back to `display: contents` when revisited, so
returning to a page (especially the pinned home page) instantly shows the
already-loaded cover-art images and preserved component state instead of
re-fetching/re-mounting. To keep cached pages correct while hidden, each cached
subtree is re-wrapped in a frozen `UNSAFE_LocationContext.Provider` holding the
location it had when last active; the per-route `RouteContext` (params/matches)
is already embedded in the element returned by `useOutlet()`. Freezing only
`LocationContext` is sufficient because no cached page subtree reads volatile
global data-router state (`useMatches`/`useNavigation`/`useNavigationType` are
only used outside the cached outlet, e.g. in the header). Scroll position is
saved per cached route and restored on return; fresh pages scroll to the top
(this replaces the old route-change `scrollPageToTop` effect in `main.tsx`).
`KeepAliveOutlet` is configured with `exclude={["error"]}` and `pin={["home"]}`
and an LRU cap; when adding new routes that must always remount, add their id to
`exclude`, and avoid `useSearchParams`/`useLocation`/`useMatch` reading the live
location from inside a cached subtree unless the freeze above is extended.

### Component Patterns

- Radix UI primitives + shadcn/ui copy-paste pattern (full ownership of
  component code).
- `src/app/components/` — reusable UI components.
- `src/app/pages/` — route-level page components.
- `src/app/tables/` — data table implementations.
- Root observers live in `src/app/observers/` and are mounted in `App.tsx`.
  They include theme/lang/media session, native auth/remote commands, Android
  back button handling, metadata sync, coordination, network monitoring, and
  smart downloads.

### Native iOS AMLL lyrics

SyncedLyricsView.swift and the pure Swift LyricsMotion.swift implement native AMLL-style line springs, following and browsing. LyricsText.swift measures and draws unlimited wrapping UILabel text at an explicit width; transforms must not feed back into line geometry. Keep original text semibold to preserve wrapping. Run `bash scripts/test-ios-lyrics-motion.sh` and, with an iPhone Simulator, `bash scripts/test-ios-lyrics-layout.sh`.

On iOS, the Now Playing layout sets the synced lyrics' base font size: 31.2pt
in the stacked layout and 40pt in the wide two-column layout, before Dynamic
Type scaling. The lyrics viewport width is used for wrapping and spacing.
Synced lyrics also pause their frame updates while the iOS scene is in the background
and snap to a fresh playback sample as their window enters the foreground.
If the native scroll range needs another layout pass, the canvas temporarily
compensates for the unapplied offset so the current lyrics remain visible.

### Styling

Tailwind CSS uses CSS custom properties for layout dimensions
(`--header-height`, `--sidebar-width`, `--player-height`, safe-area variables,
etc.). Theme variables (HSL colors for dark/light) are in `src/themes.css`.
Dark mode is class-based.

### Web and Electron Favorites

`src/service/favorites.ts` reads `getStarred2` into the account's Dexie library
and synthesizes Favorite Songs with the shared reserved ID
`__aonsoku_favorites__`. Its localized title comes from
`favorites.playlistTitle` in `src/i18n/locales`. The fixed heart cover is drawn
locally. `useDisplayedPlaylists` puts the playlist first in the sidebar, mobile
Library, Playlists page, and playlist commands, including when it is empty.
Playlist searches match its translated title. The shared Playlist detail
supports playback, downloads and Home pins. Track order is most recently
starred first. The real playlist service and editable playlist pickers keep
server playlists separate. The old `/library/favorites` route redirects to
the virtual playlist.

Albums, Artists and Songs expose a Favorites switch in their Library
toolbars. Search and ordering apply to the starred collection when the switch
is on. The saved `starred` album order migrates to Recently Added with the
switch enabled. Favorite Songs has a localized queue source name and a null
source ID. Remote playback sends `play_at_index` with track IDs, and Handoff
includes the actual context queue.

### Web layout after iPad

Web and Electron follow the native iPad layout where the platforms allow it
(there is no Liquid Glass on the web).

- The search page is `/search` (`ROUTES.SEARCH`, `src/app/pages/search.tsx`),
  a phone's Search tab and the first row of the desktop sidebar, above Home.
  With no query it browses genres (`BrowseGenres`; `GenreTile` takes its hue
  from the name through `genreHue`). Results list artists first.
- The Library categories come from `src/app/layout/sidebar-items.ts`
  (`libraryItems`, `arrangeLibraryCategories`, `useLibraryCategories`), shared
  by the sidebar, the mini sidebar, the phone Library page and the command
  menu's pages. `app.store` keeps `libraryOrder` and `hiddenLibraryCategories`
  (Radios keeps `hideRadiosSection`). The sidebar's Edit mode
  (`src/app/components/sidebar/library-section.tsx`, opened from the Edit
  button shown on hover or the Library header's context menu) reorders and
  hides them. Sidebar playlists show their covers.
- The open sidebar ends with `SidebarAccountBar`
  (`src/app/components/header/user-dropdown.tsx`); the header shows the
  account only while the sidebar is collapsed. `AccountDialogs`, mounted once
  by the base layout, owns the shortcuts and About dialogs and their hotkeys,
  which every account menu opens through `ui.store`'s `accountDialogs`.
- Album pages switch between tiles and rows (`albumsPageViewType`,
  `AlbumListRow`), and so do the playlists (`playlistsPageViewType`, null
  until the user picks: tiles on a wide page, rows on a phone). The mobile
  songs and albums pages put Play and Shuffle capsules above the list
  (`LibraryPlaybackRow`), which queue at most `LIST_QUEUE_LIMIT` (500) songs
  (`src/utils/list-playback.ts`).
- From `md` up the player bar floats over the pages, centered in the content
  column between the sidebar and an open right panel, after
  `PadPlayerBarLayout`: 68px high, 12px above the window's bottom (4px above
  the safe area), 64% of the column from 600 to 900px wide, or 85% from 660 to
  900px while the full sidebar is open (`.w-player-bar`,
  `.w-player-bar-docked` in `src/index.css`), at least 16px from each side.
  Its order is the iPad's: transport, the song (48px artwork, title, artists
  and the progress below them), then the actions. Container queries on
  `.player-bar` leave out Favorite below 660px and the mini player button and
  the progress's times below 760px. Devices stays, because its panel opens
  from the button, and the volume is always a popover, with a mute button
  beside its slider. `--player-height` (96px) remains the room pages keep
  below their content; the sidebars and the right panel reach the bottom of
  the window.
- Toasts show one at a time with the iOS spring (`toast-container.tsx`),
  tiles shrink to 0.97 while pressed, shelf tiles are sized so that the next
  one peeks (`src/app/components/home/shelf.ts`), and detail header bands keep
  the iOS color range (`src/utils/getAverageColor.ts`) behind 200px covers on
  phones and 220px ones on wider windows.

### Web full player after iOS

The web full player (`src/app/components/fullscreen/`) follows the native iOS
player's motion, without Liquid Glass.

- The player bar's titles page through the songs
  (`src/app/hooks/use-track-swipe.ts`): a touch or pen drag brings in the next
  queued song or the previous one in history, and the artwork changes once it
  is let go. It is off for radio and while another device is controlled. Going
  back uses `playPrevSongNow`, which skips the three-second restart
  (`skipToPrevious({ restart: false })` on the native queue controller).
- The cover shrinks to 80% while paused, unless it is immersive. On a phone it
  moves between the playing page and the 64px header of the queue and lyrics
  pages (`page-transition.tsx`) while the other parts fade with their page; an
  immersive cover fades instead.
- Opening and closing fly a copy of the cover between the player bar and the
  player for the drawer's 0.5s slide (`artwork-flight.ts`), except under
  Reduce Motion, for an immersive cover, or when the cover is out of sight.
- Pulled down (`pull-to-dismiss.ts`), the player closes past 100px (vaul's
  `closeThreshold`, at most 25% of the window), rounds its top corners from 0
  to 32px over the first 96px, and fades once it is 70% of the way down. The
  desktop mouse drag (`use-mouse-drawer-drag.ts`) draws the same but keeps its
  own thresholds. Places vaul does not drag from pull the player through
  `PlayerPullContext` and `listenForTouchPull`.
- Landscape windows at least 900px wide get two columns (`wide-layout.ts`,
  `desktop-layout.tsx`). The playback column slides between centered and split
  over 0.38s when the panel opens or closes, and lays out at once when the
  window changes size; the panel fades over 240ms. Narrower windows use the
  stacked layout.
- The phone's queue (`queue.tsx`, `queue-scroll.ts`) rests with the current
  song's cover 8px below the top, with what plays next at the top, or with the
  current song just below the history; a scroll that ends within 44px of one
  of them is drawn to it over 0.38s. Pulling down on the current song while it
  rests at the top closes the player.
- The song's format sits between the progress times
  (`src/utils/songQuality.ts`), and the right-hand time counts down. The volume slider is a `Slider` with
  `elastic` (`src/app/components/ui/slider-motion.ts`): under touch, its track
  stretches up to 12px past an end, with the speaker at that end following, and
  once let go it glides and springs back, committing its value when it stops.

### Web fullscreen artwork

Fullscreen ImmersiveArtwork renders optional leased silent video with mirrored content-region edges, feathering and root-level CSS atmosphere. Hosts may install `window.aonsokuDynamicCover` using src/native/artwork/types.ts. No native producer is included: absent/unsupported providers preserve static artwork and hide the opt-in setting. Demand and acquire are separate; release leases through their granting provider, including when disposed or superseded. Pause hidden/background/Reduced Motion content. Run the dynamic-cover unit tests, fullscreen Cypress components and `pnpm run build`. This does not embed Web UI into the native iOS app.

### Code Splitting

Normal Web (`pnpm run build`) and Electron renderer builds use
`manual-chunks.ts` to preserve the established larger `pages`, `core-vendor`,
and `heavy-vendor` bundles. The legacy mobile build uses `pnpm run build:mobile`
(`vite --mode mobile`), which leaves chunk ownership to Rollup so lazy modules
stay separate instead of collapsing every page and dependency into startup
chunks. Native Android and iOS builds do not build or embed these assets;
`build:mobile` remains available for the legacy shared Capacitor code.

The HTML boot shell and its inline styles load without the application
stylesheet; `src/main.tsx` restores native preferences before dynamically
importing `src/render-app.tsx`, which owns the application styles and React
tree. When adding large dependencies or moving substantial lazy-loaded feature
areas, verify both build modes: the normal Web output should retain the named
large chunks, while the mobile `dist/index.html` should not preload optional
route chunks or application CSS.

## Tooling Notes

- **Package manager**: pnpm only.
- **Workspace**: root app, `packages/*`, `capacitor-plugins/*`, and
  `coordination-worker` (Cloudflare service; Node.js >= 22).
- **Linter/formatter**: Biome 2.0.6 — double quotes, trailing commas,
  80-character line width, no unused vars/imports.
- **TypeScript**: strict mode, path alias `@/` -> `src/`.
- **Rust**: coordination server is a separate Cargo project under
  `coordination-server/`.
- **Native**: the native Android app lives under `android/` (`:core` services
  + `:app` Compose UI); the native SwiftUI app and `AonsokuKit` live under
  `ios/`. `AonsokuKit` also builds for macOS 15 (`swift test` on the host),
  and the `AonsokuMac` app target lives in the same Xcode project.
  `capacitor-plugins/capacitor-native/` retains shared TypeScript
  bridge definitions with no iOS or Android Capacitor target.
- **Git hooks**: Husky is configured (`.husky/`) and pre-commit runs
  `pnpm lint`.

## Android Native App

The Android app is written in Kotlin with Jetpack Compose and Material 3
Expressive. It replaces the former Capacitor Android host; `capacitor-android`
is no longer a runtime that ships, although the shared web code may still
contain `capacitor-android` branches used for capability typing.

- Toolchain: Gradle wrapper 9.x, AGP 9 (built-in Kotlin — do not apply
  `org.jetbrains.kotlin.android`), Kotlin/Compose compiler plugin and KSP
  versions pinned in `android/gradle/libs.versions.toml`, `compileSdk` 37,
  `minSdk` 24, JDK 21. Build scripts are Kotlin DSL.
- `android/app/build.gradle.kts` reads the product version from the root
  `package.json` (`BuildConfig.APP_VERSION`), and its
  `syncAonsokuSharedAssets` task packages `src/i18n/locales/*.json` as
  `assets/i18n/` and the Poppins weights from `public/fonts` as
  `assets/fonts/`. Translations therefore have one source of truth; add or
  change strings in `src/i18n/locales`.
- `versionCode`/`versionName` in `android/app/build.gradle.kts` are rewritten
  by `capacitor-set-version` in `create-tag.yml`; keep exactly one occurrence
  of each name in that file.
- Release builds run R8 with resource shrinking. A resource is kept only when
  code refers to it, so refer to resources as `R.*` constants, never by name
  through `Resources.getIdentifier`; `:core` keeps the drawables its playback
  notification uses in its own `res/`. Library consumer rules cover the
  reflection the app relies on (kotlinx.serialization, Room, media3, OkHttp);
  check `app/build/outputs/mapping/release/` after adding a dependency that
  needs more.
- Existing installs upgrade in place: the application id, encrypted
  credential store, DataStore preferences (`pref.*`, `queue_state`), Room
  library database, and audio/image cache directories are unchanged.
- `docs/android-native-parity.md` records where the native app deliberately
  differs from the web app, what it adds, and what only a device can check.
  Keep it current when a difference is introduced or removed.

App module layout (`android/app/src/main/java/github/realtvop/aonsoku/`):

- `AppGraph` is the application-scoped object graph (manual DI) created by
  `AonsokuApplication`; it wraps `AppServices` from `:core` and is exposed to
  composables through `LocalAppGraph`. It loads settings and restores the
  session before the first frame.
- `settings/`: `AppSettings` is the single serializable preferences document,
  stored by `SettingsRepository` under the `native_app_settings` key of
  `PreferencesService`. On the first native launch
  `LegacySettingsImporter` seeds it from the zustand documents the former
  WebView app persisted (`theme_store`, `lang_store`, `player_store`,
  `app_store`, `cache_settings`, `pinned_home_store`, `player_history`).
- `i18n/`: `I18n` loads the packaged locale JSON at runtime and resolves
  dotted keys, `{{name}}` interpolation, CLDR plural suffixes, and dayjs-style
  relative time, with English as fallback. Use `t("key")` / `plural(...)` in
  composables; never hardcode user-facing strings.
- `theme/`: `ThemePalettes.kt` is generated from `src/themes.css` (20 web
  themes); `ColorSchemes.kt` maps the web tokens onto Material 3 roles and
  `AonsokuTheme` applies `MaterialExpressiveTheme` with the expressive motion
  scheme, Poppins typography, light/dark/system mode, per-mode theme choice,
  and Material You dynamic color on Android 12+.
- `session/SessionManager` serializes Session RPCs for login, restore,
  primary/fallback edits and sign-out. A probe supplies the protocol version
  before login. The encrypted native signing credentials mirror the admitted
  core session for playback, downloads and coordination. The session watcher
  propagates route promotion without replacing the account scope.
- `data/`: `LibraryRepository` uses Library RPCs for local queries, Home,
  favorites and playlist writes. Signed Subsonic RPCs handle server browsing,
  search, ratings and radio. Details show a local copy first where available,
  then refresh online. Server-ordered album lists prefer the server online.
  Search uses the server until the first sync completes or when local search
  is empty. `FAVORITES_PLAYLIST_ID` is `__aonsoku_favorites__` across clients.
  Playback keeps the localized source name and leaves the source ID null, so
  remote playback uses `play_at_index` and Handoff carries the context queue.
  `api/SubsonicApi` provides supplemental detail endpoints, scans and artwork
  URLs for native consumers. `NetworkMonitor` uses the core's authenticated
  ping, and `LibrarySyncCoordinator` applies metered policy and the throttled
  foreground incremental sync.
- `data/image/`: artwork is loaded by Coil through `CoverArtFetcher`, which
  resolves `CoverArt`/`AvatarArt` models to files in the native image cache
  (`ArtworkStore` → `LibraryService.resolveCoverImage`/`downloadCoverImage`,
  one 700px copy per cover id, bounded parallel downloads). The loader is
  configured in one place, `artworkImageLoader`, used by `AonsokuApplication`
  and by the smoke tests. Screens use `CoverImage`; never build authenticated
  image URLs in UI code.
- `data/lyrics/`: `LyricsRepository` (`AppGraph.lyrics`) resolves lyrics through
  the packaged core. OpenSubsonic structured lyrics
  (`getLyricsBySongId`) come from the Room `lyrics` table or the server and
  are written back to Room, so a song keeps them offline once they were
  shown. Lyrics as text come from the sources in the order of
  `LyricsSettings.sourcePriority`: the music server (`getLyrics`), LRCLIB
  (off when `lrcLibEnabled` is false, single artist for
  LMS), and a custom lyrics server (JSON entries or plain text, optional
  `Authorization` value). `CoreLyricsHostAdapter` keeps cacheable answers in
  `LyricsStore` under the cache directory. The core remembers misses for five
  minutes. The player renders the core's parsed result, including LRC offsets,
  translations, and romanization. Older text cache entries remain readable
  offline when LRCLIB is enabled because they omit source attribution.
  Per-song choices live in
  `LyricsSettings.selected`, keyed by `LyricsSong.key` (path, artist, title,
  album, the key the web app used): the chosen custom-server entry, whose
  lyrics `LyricsStore` keeps under the files directory, a timing offset, or
  lyrics turned off. Only the newest `MAX_CHOICES` are kept. As on the web, a
  chosen entry is served by the custom source in its turn. `revision` changes
  when a choice or account reset may have changed what `load` returns.
- `player/`: `PlayerController` is the UI boundary for core song playback
  and native radio. It projects Queue and Playback streams into
  `PlayerState` and `PlaybackProgress`. The core owns queue tiers, shuffle,
  repeat, ReplayGain, sleep timers, scrobbling, and playback checkpoints.
  The controller keeps replacement confirmation, the localized radio state,
  likes, and the Android listening-history display. It also projects the
  remote device into those same flows while preserving this device's state
  in `local`.
- `ui/`: `AonsokuApp` is the root composable (theme, strings, session gate,
  toasts). Toasts (`Toaster` / `ToastHost`) show at the top of the screen like
  the web app's, a newer one replaces the one on screen, and a tap dismisses
  one. `ui/shell/MainShell` hosts the type-safe Navigation Compose graph
  (`ui/navigation/Routes.kt`) with one back stack per top-level tab and the
  floating navigation bar (`FloatingNavBar`: Home/Library pill plus a detached
  Search button), with the floating `ui/player/MiniPlayer` above it once
  something is loaded. Scrolling pages add `LocalFloatingBarsPadding` to
  their content padding. Going back, the page on top shrinks and then fades
  away while the page below stays as it is, so a predictive back gesture
  shows where it leads; this relies on every page being drawn on the app
  background, which `page<Route>` in `AppDestinations.kt` does.
- `ui/player/`: tapping `MiniPlayer` opens `FullscreenPlayer`, a sheet that
  `MainShell` draws over the pages and the floating bars. It slides up,
  follows a downward drag and a predictive back gesture, closes on back, and
  while it is open the content below is removed from the semantics tree. The
  playback notification and the system's media controls open it too:
  `PlaybackService` puts `EXTRA_OPEN_PLAYER` on their intent, and
  `MainActivity` hands the request to the shell through `PlayerSheetLink`.
  The link also tells the activity while a `VolumeBar` of this device's
  playback is on screen; the volume keys then change the volume without the
  system's volume panel, as the web app has it. `FullscreenPlayerState`
  (remembered by `MainShell`) holds whether it is open and its `PlayerTab`;
  landscape openings use the saved landscape tab, while portrait openings
  start on Playing. Add a tab to `PlayerTab` to keep it in the same sheet.
  The sheet is tinted with the artwork
  (`PlayerPalette.kt`: the backdrop mixes the cover's
  average color into the theme background by the `songColorIntensity`
  setting, and `PlayerPalette` picks content colors that contrast with it;
  composables inside read `LocalPlayerPalette` instead of the theme's
  on-colors), and it reports through `LocalSystemBarsOverride` whether the
  system bar icons must be light or dark. `PlayingView` is the
  artwork/progress/transport/volume view built from `PlayerControls.kt`.
  `rememberPlayerLyrics` loads the lyrics of the current song while the
  player is open and reloads them when a lyric setting, the choice for the
  song, or the reachability of the server changes; the lyrics tab button is
  only disabled once it is known that there are none. `LyricsView` shows
  synced lyrics that follow a frame clock interpolated between the service's
  position reports (active line lit and resting near the top, others dimmed
  and, on Android 12+, blurred; a tap seeks; scrolling by hand hides the
  controls and pauses following for a few seconds; a long pause, a late
  first line included, shows dots filling up) or plain lyrics;
  `LyricsSettingsView` is the per-song page (lyrics off, offset, custom-server
  search and entries).
  `QueueView` shows the play history above the current song (out of sight
  until scrolled to; a scroll that settles between them goes back within 44dp
  of where it rested and otherwise on to the other place, as on iOS, with
  leading space above a short history), then the manually queued songs and
  the context queue,
  with drag-to-reorder inside a section (`ui/components/Reorder.kt`, which
  restricts a drag to the rows `canMove` allows) and a menu per row. Screen
  readers move a row with the "Move up"/"Move down" actions of
  `Modifier.moveActions` instead, as in `ReorderableColumn`.
  `AppNavigator.onOpen` runs whenever a page is requested and closes the
  player, so a link followed from one of its menus is not hidden behind it.
- Screens: each page is a `@Composable XScreen()` registered with
  `page<XRoute>` in `ui/navigation/AppDestinations.kt` and backed by a
  `ViewModel` obtained with `graphViewModel { XViewModel(it) }`
  (`ui/components/GraphViewModel.kt`), which builds it from `AppGraph` and
  scopes it to the navigation entry, so page state survives while the page
  stays on a back stack. View models read
  through `LibraryRepository`; `LoadableSource` wraps its cached-then-fresh
  `Loadable` flows, and pages reload on `LibraryRepository.changes`
  (`LibraryChange`) and when `NetworkMonitor` reports the server reachable
  again. `AppNavigator.open(route)` pushes a page unless that exact route is
  already on top; do not use `launchSingleTop` for it, which would replace an
  album page with another album in place and reuse its view model. Wrap
  suspending loads in `runSuspendCatching` (`data/RunSuspendCatching.kt`),
  never `runCatching`: the latter swallows the cancellation of a superseded
  load, which then publishes its empty result over the fresh one.
  - `ui/home` (carousel, pinned items, album sections), `ui/library`
    (Library root, Playlists, Albums, Artists, Songs, Radios), `ui/search`, and
    `ui/detail` (album, artist, playlist). Favorite Songs is the first playlist
    in Library and Playlists. It uses the shared Playlist detail with fixed
    heart artwork, the rose header tint, and the title from Web's
    `favorites.playlistTitle`. The add-to-playlist sheet shows the user's real
    playlists. `FavoritesRoute` redirects restored navigation stacks to the
    virtual playlist. Albums, Artists and Songs expose independent Favorites
    switches that work with their ordering and search. The saved `starred`
    album order migrates to Recently Added with Favorites enabled.
  - Detail pages share `DetailPage` + `DetailHeader`/`DetailActions`
    (`ui/detail/`): the header is tinted with the artwork's average color
    (`DetailHeaderState.accent`), and the page bar (`SubPageTopBar`) turns
    solid and titled once the header title has scrolled under it.
  - Lazy list keys must be unique: lists that may repeat a song (album
    tracks and playlists) key by index + id, and id-keyed lists are
    de-duplicated before they reach a lazy layout.
- `ui/settings/`: `SettingsScreen` shows the grouped settings categories, or the
  page `SettingsRoute.page` names (`SettingsCategory`: general, appearance,
  audio, lyrics, server, storage, cross-device, aligned with the macOS
  hierarchy; General also pushes `"language"` and legacy route IDs redirect;
  opened from the account sheet in
  `ui/shell/UserSheet.kt`, which also opens `AboutDialog`). Pages are built
  from `SettingsComponents.kt` (`SettingsPage` with `settingsSection` groups
  of `SwitchSetting`, `SliderSetting`, `ChoiceSetting`, `FieldSetting`,
  `ValueSetting` rows) and write straight to `SettingsRepository`; whatever
  consumes a setting observes it, so a page never calls into a service. A
  section is declared outside composition, so its title is resolved with
  `LocalStrings.current.t(...)` rather than `t(...)`. Text fields commit when
  they lose the focus or on the keyboard's done action. Short reorderable
  lists inside a page (the lyric source priority) use
  `ui/components/ReorderableColumn.kt`. Web settings that have no meaning
  natively (automatic fullscreen, pointer cursors, browser picture-in-picture)
  are left out. The storage page (`StorageSettings.kt`) shows the pools from
  `OfflineManager.pools`, asks before it clears one, and opens
  `CacheManagerPage` (`SettingsRoute("storage-items")`), which lists every
  entry of the cache index by name. Library caching cannot be switched off
  natively because offline lists use the unified library.
- `data/offline/OfflineManager` (`AppGraph.offline`) decides what is kept on
  the device and is the app's only caller of `AudioCacheService`: the user's
  downloads of songs, albums, playlists, and artists (the songs are written to
  the unified library first so they can be listed offline, and a downloaded song brings its
  lyrics and cover along); smart downloads for favorite songs, playlists,
  albums, and artists. The rules run when settings, favorites, the library,
  or connectivity changes. Enabled rules defer downloads on metered
  connections. The manager also applies the playback-cache
  and image quotas of `AppSettings.cache`; marking cached songs the synced
  library no longer lists (`missingFromLibrary`); and the cover-art sync that
  follows a library sync when the setting asks for it. Signing out clears the
  downloads and images together with the library. Song rows and queue rows
  show `ui/components/CachedIndicator`; menus use `DownloadAction` in
  `ui/overlays/Menus.kt`. `ui/shell/SyncStatus.kt` holds the sync tiers, the
  mark on the account picture (`syncBadge`), and the `SyncSection` of the
  account sheet, whose "Sync Now" runs a full sync (the one on the storage
  page is incremental). Downloads run in the app process without a foreground
  service: they stop with the process, and the user's own resume at the next
  start.
- `data/coordination/CoordinationManager` (`AppGraph.coordination`) projects
  core registration, device, and socket state to Compose. It routes device
  management and outbound commands through Coordination RPCs. It executes
  inbound commands before acknowledging them, and prepares a paused core
  player before sending target readiness. On a failed handoff, it restores
  the local checkpoint or the radio that was displaced. Connection settings
  are stored by Subsonic primary address and username. Sign-out keeps the
  registration for that account. `DevicePlayback.group` groups current,
  live, offline (up to 8 h old), and hidden devices for `ui/devices`.
- `actions/LibraryActions` (`AppGraph.actions`) holds the library operations
  shared by menus, cards, and pages: resolving the songs of an
  album/artist/playlist for play / play next / add to queue, starring,
  playlist and radio edits with their toasts, and pinning to the home page.
  Starring is optimistic (`LibraryRepository.setStarred` keeps an override
  until the server answers).
- `ui/overlays/`: context menus, forms, and confirmations are not owned by
  the page that opens them. A page calls
  `LocalOverlays.current.show(Overlay.X(...))`; `OverlayHost` in `MainShell`
  renders the one current `Overlay` (song/album/artist/playlist/radio menus
  as modal bottom sheets built with `ui/components/ActionSheet.kt`, add to
  playlist, playlist and radio forms, delete confirmations, song info, the
  zoomable `ArtworkViewer`, and the player's sheets in `PlayerMenus.kt`:
  current-song menu, sleep timer, and color intensity). Add new menus as
  `Overlay` subtypes rather than page-local sheet state. An `ActionSheet`
  item runs after the sheet has closed, so resolve what it acts on (a queue
  index, for example) at that moment rather than when the sheet opened.

App tests (`android/app/src/test`) are JVM unit tests. Besides the pure
logic tests, `smoke/AppSmokeTest` runs the real app on Robolectric: the real
`AppGraph`, native services, Room, DataStore, credential store, HTTP clients,
and the Compose UI, against `smoke/FakeSubsonicServer` (an in-process
MockWebServer with a fixed library). It signs in, lets the library sync, and
walks through the pages, so a page that crashes while composing, loading, or
navigating fails the build without a device. `smoke/SmokeWorld` builds that
world per test: it installs `FakeAndroidKeyStore`, resets the process-wide
`:core` singletons listed in `SmokeWorld.SINGLETONS` (add new ones there),
runs the real `PlaybackService` in-process and hands its binder to
`PlayerController`, and offers `waitUntil`, which runs main-thread and delayed
work while background threads make progress. The shadowed audio output plays
as fast as data arrives, so the fake server throttles `stream`: assert on the
current song and the queue, not on `isPlaying`. Lazy pages only compose what
is visible, so tests scroll to what they assert. Sheets and dialogs are
windows with their own back dispatcher (`backInSheet`), and Robolectric's
Compose never goes idle while a dialog window holds a `value`/`onValueChange`
text field, so text fields in dialogs and sheets use the `TextFieldState`
overloads. `smoke/FakeCoordinationServer` (`SmokeWorld.coordination`) is the
coordination server's HTTP API and WebSocket on MockWebServer, used by the
device journeys and `smoke/CoordinationManagerTest`. Add a journey there when
adding a screen.

The same journeys double as a way to look at the UI without a device:
`snapshot("name")` calls in `AppSmokeTest` save a PNG per screen when the run
passes `-PsmokeScreenshots=<directory>` (`smoke/SmokeScreenshots`, which draws
sheets and dialogs over the activity they cover, centered and dimmed as the
window manager would), and `-PsmokeTheme=dark`
takes them in the dark theme. The fake server answers `getCoverArt` with a
colored square per id, so artwork tinting shows up too, and it stands in for
LRCLIB and a custom lyrics server (`SmokeWorld` passes its address to
`AppGraph(lrcLibUrl = …)`; nothing a test does may reach the internet).
`smoke/LyricsRepositoryTest` and `smoke/OfflineManagerTest` use the same
world without a UI. The Robolectric test configuration shares the JNI classes across
sandboxes, and cleanup shuts down the core before resetting singletons.
For downloads the fake server has `throttleStreams`
(switch it off, or a download takes as long as playing the song),
`failStreams`, and `starredPlaylists`; `holdSongSync` keeps the first sync
from finishing. `SmokeWorld.metered(...)` sets
whether the shadow network is metered (unmetered unless a test says so;
Robolectric's own default counts as metered, which holds smart downloads and
automatic syncs back). Two things
differ from a device there: the test image loader decodes with `BitmapFactory`
and does not crossfade (Robolectric has no `ImageDecoder`, and a fade would be
caught half-way), and the screen size is the one in the test's `@Config` (the
journeys assume that phone size). Review layout changes this way before asking
for a device run.

`AudioService` additions made for the native UI (all executed by
`PlaybackService`): `PlayRadio` (internet radio as a queue-less live stream;
`AudioPlaybackSnapshot.radioId` marks it), `ClearPlayback`, `PlayUserQueueAt`
and `ReorderUserQueue`, `setLikeActive`, `getSleepTimerMode`, and
`setReplayGain` (`ReplayGainCalculator` turns the song's stored ReplayGain
tags into a player volume). Queue snapshots are now also published when the
context queue, repeat mode, or shuffle flag changes, and an ExoPlayer failure
is reported as `AudioEvent.Error` with state `failed`.

## Commit Message Format

`<type>(<scope>): <subject>`

- **type** (required): feat, fix, refactor, test, chore, i18n
- **scope** (optional): a parenthesized area of the codebase, e.g. (queue),
  (cache), (i18n), (fullscreen), (settings), (header), (user-dropdown)
- **subject**: a concise, lowercase imperative description without a trailing
  period. For fix commits, it often explains the problem solved; for feat, what
  was added.

Examples:

- feat(cache): add global AudioCacheQueue with priority scheduling
- fix: robust service worker update detection
- refactor(user-dropdown): reorder menu and remove sync controls
- test: add and improve vitest tests for sync/cache modules
- chore: bump to v0.30.0

The scope is omitted when the change is cross-cutting or does not fit a
specific area. This follows the Conventional Commits convention.

## Multi-Stack Native Playback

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
`AudioService.makeQueueSnapshot` counts `.loading`), so a controlling device
shows Pause and its toggle pauses. The snapshot's `isWaiting` says that such
a wait is under way (republished when it begins and ends; the Rust server and
the Worker carry it, and older clients leave it out, which counts as false).
While it is set, a controlling device's clock stands still: its progress and
lyrics, and the system media session's clock of the projected remote. Android
projects such a remote as buffering, which keeps Pause up to Android 12 and
shows the system's loading spinner from Android 13; Electron passes `waiting`
for it as for its own playback.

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
  `shouldUseNativePlaybackBackend()`.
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
  macOS/Windows before metadata reaches the engine. The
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

### CI Native Audio Builds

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

### Modification Rules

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

### Native Player Debug Window (Electron desktop)

A developer/debug window mirroring the mobile `DebugViewController` /
`DebugActivity` (Playback / Info / Logs tabs, 2s auto-refresh). Entry point is
macOS-only, under the View application menu ("Native Player Debug…"); other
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

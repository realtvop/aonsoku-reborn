# AGENTS.md

Guidance for coding agents in this repository. This file is the map and the
rules; the detail lives in `docs/architecture/`. **Before changing an area,
read its document in full** (see "Where the detail lives"): they record
behavior that is easy to break and is not obvious from the code.

## Project overview

Aonsoku is a music streaming client for Navidrome/Subsonic servers with
synchronized lyrics, radio, Discord RPC, offline library and downloads, and
cross-device remote control and handoff. It ships as:

| Runtime | Where | Stack |
|---|---|---|
| Web | `src/` | React SPA (Vite, Zustand, TanStack Query, Dexie) |
| Electron desktop | `electron/` + `src/` renderer | Main process owns network, data, libmpv audio |
| Android | `android/` | Kotlin, Jetpack Compose, Material 3 Expressive (no WebView, no Capacitor) |
| iOS / iPadOS 16+ | `ios/Aonsoku` + `ios/AonsokuKit` | UIKit shell and player, SwiftUI pages, over the AonsokuKit Swift package |
| macOS 15 | `ios/Aonsoku` (`AonsokuMac` target) | AppKit app, windows, menus and player; SwiftUI main-window shell; shares the iOS SwiftUI pages with an iPad-like layout |

A shared TypeScript **unified core** (`packages/core`) runs inside QuickJS on
Android and Apple, and is imported directly by Web and Electron.

## Repository map

- `src/` — shared React app (Web and Electron renderer). `app/components`,
  `app/pages`, `app/tables`, `app/observers` (root observers mounted in
  `App.tsx`), `store/` (Zustand; player store in `store/player/`), `queries/`,
  `service/`, `api/`, `native/` (facades over native bridges), `player/`
  (playback backends, queue controllers), `coordination/`, `routes/`,
  `i18n/locales/` (the only source of translations for Web and Android).
- `electron/` — `main/native/{bridge,data,audio,coordination,preferences,debug}`,
  `main/native/media-protocol.ts`, `preload/`, `renderer/native-debug/`.
- `packages/` — `core` (Effect contracts, domains, QuickJS entries),
  `core-protocol` (Effect RPC framed transport), `rpc-codegen` (Swift/Kotlin
  clients and vectors), `audio-contract`.
- `native/` — `sdk-swift` (SwiftPM, QuickJS host, `EffectRpcSDK`),
  `sdk-kotlin` (Gradle `:sdk-kotlin`, JNI QuickJS), `quickjs-ng` (fetched,
  pinned v0.18.0), `fixtures/core-contract-vectors.json`.
- `android/` — `:core` (namespace `github.realtvop.aonsoku.plugins`,
  long-lived services), `:app` (namespace `github.realtvop.aonsoku`, Compose UI),
  plus `:sdk-kotlin` from `native/`.
- `ios/` — `Aonsoku.xcodeproj` (targets `Aonsoku`, `AonsokuMac` and the
  iOS `AonsokuWidget` extension), `Aonsoku/` (app sources: `iOS/` the UIKit
  shell and player, `Mac/` the AppKit player, windows and menus with the
  SwiftUI main-window shell, `Shared/` their platform-neutral
  models, `Features/` and `DesignSystem/` the shared SwiftUI pages;
  `Features/Companion/` the Companion screens), `AonsokuWidget/` and `AonsokuWidgetShared/` (widget sources and
  what the app and widget share), `AonsokuKit/` (services,
  stores, `Platform/` seams), `AonsokuCoreDeviceTests.xcodeproj`,
  `native-locales/` (native Apple strings).
- `coordination-server/` (Rust) and `coordination-worker/` (Cloudflare
  Durable Object, Node 22) — two interchangeable coordination servers.
- `companion-server/` — optional Bun + Hono sidecar (discovery, workflows,
  library file manager, plugin admin); its own `bun.lock`, outside the pnpm
  workspace. `plugins/` holds the bundled plugins (yt-dlp, ytmusic, `_template`).
- `capacitor-plugins/capacitor-native/` — shared TypeScript bridge type
  definitions only; no Capacitor runtime ships.
- `docs/` — architecture documents (below), plus
  `android-native-services.md`, `android-native-parity.md`,
  `ios-native-app.md`, `native-audio-libmpv.md`,
  `unified-core-effect-rpc-spec.md`.

## Where the detail lives

| When you touch… | Read first |
|---|---|
| Build, test, packaging or CI commands | `docs/architecture/commands.md` |
| `packages/core*`, `rpc-codegen`, `native/sdk-*`, any `CoreRuntimeBridge` host adapter, queue/lyrics/session/library/offline/playback/coordination domains | `docs/architecture/unified-core.md` |
| `src/` (state, routing, keep-alive outlet, sync, favorites, layout, full player), `electron/main` data/bridge/media protocol | `docs/architecture/web-electron.md` |
| Playback backends, queue controllers, Electron libmpv audio and its CI, system media sessions, buffering UI | `docs/architecture/playback.md` |
| `android/` | `docs/architecture/android.md`, `docs/android-native-services.md`, `docs/android-native-parity.md` |
| iOS/iPadOS screens, navigation shell, tab bar/sidebar, player presentation, lyrics UI | `docs/architecture/apple-ui.md` |
| `AonsokuMac` target, `ios/Aonsoku/Mac/`, Mac storage, Electron→Mac migration, sleep/wake | `docs/architecture/apple-mac.md` |
| `ios/AonsokuKit` services (network, Tailscale, AudioService, library, lifecycle, `Platform/`, CarPlay, Siri, lock-screen artwork) | `docs/architecture/apple-services.md` |
| Coordination servers, remote control, handoff | `docs/architecture/coordination.md` |
| Companion server (Discovery, Workflows, Managed Services, Library Manager, plugins, admin API) and its clients | `docs/architecture/companion-server.md` |

## Everyday commands

Toolchain: Node 22.18+, pnpm 10, JDK 21 (Gradle 9 wrapper), Xcode, Rust for
the coordination server. Install from the repository root with
`pnpm install --frozen-lockfile --ignore-scripts`. Full list, device tests and
native-audio packaging: `docs/architecture/commands.md`.

```bash
pnpm run dev                         # Web dev server
pnpm run electron:dev                # Electron dev
pnpm run build                       # Web production build (tsc + vite)
pnpm run electron:build              # Electron renderer/main/preload build
pnpm run lint                        # Biome check (pre-commit runs this)
pnpm run lint:fix                    # Biome auto-fix
pnpm run test:unit                   # Vitest
pnpm exec vitest run packages/core/src packages/rpc-codegen/src/codegen.test.ts
pnpm --filter @aonsoku/core exec tsc --noEmit

# Apple: generate the core bundle before swift test and before first opening
# Xcode; the Aonsoku/AonsokuMac schemes rebuild it before every Xcode build
pnpm --filter @aonsoku/core run build:core
bash scripts/fetch-quickjs-ng.sh     # automatic in Xcode schemes, scripts, Gradle
bash scripts/build-ios-tailscale.sh  # once, before Xcode/SPM resolution
cd ios/AonsokuKit && swift test      # AonsokuKit on the macOS host
./scripts/test-ios-native.sh         # AonsokuKit on an iPhone Simulator
xcodebuild -project ios/Aonsoku.xcodeproj -scheme Aonsoku \
  -destination 'generic/platform=iOS Simulator' build
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
node scripts/check-ios-strings.mjs   # every used translation key exists

# Android (from android/)
./gradlew :core:testDebugUnitTest :app:testDebugUnitTest :sdk-kotlin:testDebugUnitTest
./gradlew :app:assembleDebug

# Contract codegen after editing packages/core/src/contract.ts
node --experimental-transform-types packages/rpc-codegen/src/cli.ts \
  --contract packages/core/src/contract.ts --group-by-prefix \
  --kotlin-package github.realtvop.aonsoku.sdk.generated \
  --swift-out native/sdk-swift/Sources/AonsokuCoreGenerated \
  --kotlin-out native/sdk-kotlin/src/main/java/github/realtvop/aonsoku/sdk/generated \
  --vectors-out native/fixtures/core-contract-vectors.json

# Coordination
(cd coordination-server && cargo fmt --all && cargo clippy --all-targets -- -D warnings && cargo test)
pnpm --filter @aonsoku/coordination-worker check
pnpm --filter @aonsoku/coordination-worker test

# Companion server (Bun)
(cd companion-server && bun install --frozen-lockfile && bun test && bunx tsc --noEmit)
```

## Architecture in brief

### Unified core

- One framed Effect RPC connection: **channel 0** carries app calls into the
  core, **channel 1** carries core calls out to host ports (HTTP, downloads,
  WebSocket, secure storage, SQL, and opt-in file system, audio player, system
  media, lifecycle, upload).
- Domains served by the production QuickJS entry: Queue, Lyrics, Session,
  Subsonic, Library, Sync, Coordination, Offline, Playback, Companion.
  `SessionScope` owns one closeable scope per admitted account; closing it
  interrupts that account's work and erasure clears its data. The Companion
  connection belongs to the device, not to an account scope.
- Hosts: Apple (`AppServices.shared`, GRDB, Keychain, URLSession, AVPlayer) and
  Android (`AppServices`, SupportSQLite, Keystore, OkHttp, ExoPlayer) each open a
  core-owned `unified-core.sqlite` under an exclusive runtime lease.
- Web and Electron import browser-safe entry points directly
  (`lyrics-shared`, `subsonic-shared`, `coordination-shared`, `queue`,
  `playback-shared`, `offline-media`); storage and network stay in platform
  adapters.
- Generated bindings: Swift `AonsokuCoreGenerated`, Kotlin
  `github.realtvop.aonsoku.sdk.generated`. Never hand-edit generated files;
  rerun codegen and the vector tests.

### Who owns what, per runtime

- **Web**: Zustand for client state, TanStack Query (`src/queries`) for server
  data, Dexie (`src/store/library-db.ts`) for the library; metadata sync runs
  in a Comlink worker (`src/service/cache/sync.worker.ts`), falling back to the
  main thread. Playback via `HTMLAudioElement` (`web-backend.ts`).
- **Electron**: the renderer only calls facades in `src/native/`. The main
  process owns credentials and Subsonic HTTP (`native/bridge`), sync and
  library/covers (`native/data`), preferences (`native/preferences`, via
  `src/store/native-storage.ts`), coordination (`native/coordination`), libmpv
  playback, scrobbling and system media (`native/audio`), and resolves
  `aonsoku-media://` URLs with credentials (`media-protocol.ts`).
  When native playback is active the main process is the source of truth for
  the restored queue and position.
- **Android**: `AppGraph` (manual DI) wraps `AppServices` from `:core`.
  Session, library, sync, Home, lyrics, offline, queue and song playback go
  through the core bridge; `PlaybackService` owns ExoPlayer, the Media3
  session, notification and radio; Room keeps lyrics, image and legacy cache
  metadata. There is no native Subsonic client; signed media URLs are built
  host-side.
- **iOS / macOS**: `AonsokuKit.AppServices` owns services; `AppModel` creates
  `@Perceptible` stores that SwiftUI pages and the Mac's SwiftUI shell read
  and the UIKit/AppKit shell, windows and players observe through
  `observe {}`. Core song playback goes through
  the Queue/Playback RPCs with an `AudioService`-backed executor; radio stays
  native. Metadata sync is `LibrarySyncStore` over the core's `Sync.run`.
  The core is mandatory: there is no native Subsonic client or `core == nil`
  fallback; signed media URLs are built host-side.

### Coordination

Rust server and Cloudflare Worker implement the same `/v1/*` HTTP and
version-1 WebSocket protocol (separate databases; switching requires
re-registration). Clients: Web `src/coordination/wsClient.ts`; Electron
native coordination in main; Android `CoordinationManager`; Apple
`CoordinationStore`, all over the core's Coordination RPCs on native.
Platform names: `capacitor-ios` (iOS), `macos` (Mac), `electron`.

### Playback stacks

`PlaybackBackend` (`src/player/playback/types.ts`) abstracts Web Audio,
Electron libmpv (`electron/main/native/audio/`), Android (core + ExoPlayer)
and Apple (core + `AudioService`). Queue control: `web-controller` /
`native-controller` in `src/player/queue-controller/`. Runtime detection:
`src/utils/capabilities.ts`.

## Rules that must not be broken

### Cross-platform

- **Feature parity across playback stacks.** A playback, queue or playback-action
  change updates `web-backend.ts`/`native-backend.ts`,
  `web-controller.ts`/`native-controller.ts`, `playback-actions.ts`, and the
  Android `PlayerController`/`AudioService` and iOS `PlayerStore`/`AudioService`
  equivalents. New features go into `PlaybackBackend` and are implemented or
  degraded on every backend; capability gaps degrade visibly, never silently.
- Remote-control, handoff, lyrics timing, scrobbling or queue-semantics
  changes are checked against local playback, remote projection and native
  coordination together.
- Queue replacement confirmation protects remaining user-queued songs only,
  and lives in the shared player actions before dispatch
  (`src/store/player/queue-actions.ts`); remote receivers never ask again.
- Account data is scoped by primary server URL + username. Changing the
  primary address or account goes through the erase/keep decision; fallback-only
  edits keep the account scope.
- Credentials, signed stream URLs and authenticated cover URLs never reach
  renderer code, persisted queues, coordination snapshots, logs or system
  media surfaces.
- Favorite Songs is the virtual playlist `__aonsoku_favorites__` on every
  client, played with a null source ID.
- Companion previews are queue songs whose IDs are `companion-preview:<path>`
  (`packages/core/src/companion/preview-song.ts`); the Companion token is
  added only when a player or cover loader loads them. They are never
  scrobbled, cached or queued on another device: a device whose queue holds
  one withdraws its coordination snapshot. A source's song does enter the
  account's play history, which syncs; run and music folder files do not.

### Web and Electron

- Use `ROUTES` constants, never hardcoded paths. Pages are cached by
  `KeepAliveOutlet`; inside a cached subtree, do not read the live location
  (`useLocation`, `useSearchParams`, `useMatch`), and add always-remount routes
  to its `exclude`.
- New Electron renderer persistence goes through
  `src/store/native-storage.ts`, not `localStorage`.
- The Electron `setSystemVolume` controls only libmpv volume, never the OS
  volume. The renderer's Web Media Session is disabled whenever native
  playback owns the system media session.

### Apple

- Run `build:core` before `swift test` of `AonsokuSwiftSDK` or `AonsokuKit`
  and before first opening the Xcode project. The `Aonsoku` and `AonsokuMac`
  scheme pre-actions then rebuild the bundle (`scripts/build-core-bundle.sh`)
  before every Xcode build.
- The iOS shell and player are UIKit in `ios/Aonsoku/iOS/` (iOS only). On the
  Mac (`ios/Aonsoku/Mac/`, Mac only) the player, lifecycle, windows and menus
  are AppKit, and the main window's shell (sidebar, section stacks) is
  SwiftUI hosted under the AppKit player, its toolbar the window's native one
  bridged from SwiftUI. Both players sit over
  platform-neutral models in `Shared/` that never import UIKit or AppKit. Pages are SwiftUI, shared by
  both targets and hosted with `hostedPage`; a page goes native only for a
  SwiftUI defect it cannot work around. See `docs/apple-uikit-appkit-rewrite.md`.
- `Compatibility/`, `DesignSystem/`, `Features/`, `Resources/` and `Shared/`
  are shared by both targets. An iOS-only file there needs a Mac
  `membershipExceptions` entry in `project.pbxproj` (and a same-named Mac
  counterpart if shared code uses it).
- SwiftUI pages never branch on platform; close API gaps with the
  `app`-prefixed modifiers in `Compatibility/`. Links in pages go through the
  router (`AppNavigationLink`), never `NavigationLink`. Use `ThemeColor`,
  `displayFont` and `ThemedForm` tokens (`.theme(_:)` colors in UIKit/AppKit),
  not system grays or fonts.
- Write `#available(iOS 26, macOS 26, *)` for iOS 26 APIs. Never use
  `@available(iOS 18.1, *)` to mean "Tailscale can run": use
  `TailscaleSupport.isAvailable` (always false on macOS).
- In AonsokuKit, UIKit/AppKit/MediaPlayer/BackgroundTasks/CTailscale and
  `os(...)` conditions belong only in `Platform/` (and UIKit-only `Debug/`);
  `PlatformBoundaryTests` enforces this.
- SwiftUI views read stores through `WithPerceptionTracking`, UIKit/AppKit
  code through `observe {}`; neither opens the database or constructs
  repositories (`LibraryService` is the boundary).
- The Mac app never writes `~/Library/Application Support/Aonsoku` (the
  Electron app's data) or `~/Documents`; `StorageLayout` is the only source of
  paths. A Mac app is never "in the background": activation changes never go
  to `didEnterBackground`.
- Player page selection and artwork destinations come only from
  `NowPlayingState` and animate through the player's own clock; there is a
  single persistent current-track cover per window (`PlayerArtworkView`,
  `MacPlayerArtworkView`), so never add another current-track image.

### Android

- Strings come from `src/i18n/locales` via `t("key")`/`plural(...)`; never
  hardcode user-facing text.
- Refer to resources as `R.*` constants (R8 resource shrinking); keep exactly
  one `versionCode`/`versionName` in `android/app/build.gradle.kts`.
- Wrap suspending loads in `runSuspendCatching`, never `runCatching`.
- Open pages with `AppNavigator.open(route)`, not `launchSingleTop`. Menus,
  forms and confirmations are `Overlay` subtypes shown through
  `LocalOverlays`, not page-local sheets.
- Lazy list keys must be unique (index + id where songs can repeat).
- Tests never reach the internet.

## Tests

Keep tests only for stable contracts and invariants: RPC codegen and contract
vectors, the duplex transport, boundary rules (`PlatformBoundaryTests`,
`NativeServiceBoundaryTest`), credential handling, queue semantics, and pure
parsers and math. Do not add tests for UI, stores, view models, service wiring
or other code that changes often; those are checked by hand.

## Tooling

- pnpm only. Workspace: root app, `packages/*`, `capacitor-plugins/*`,
  `coordination-worker`.
- Biome 2.0.6: double quotes, trailing commas, 80-column lines, no unused
  vars/imports. Husky pre-commit runs `pnpm lint`.
- TypeScript strict, alias `@/` → `src/`.
- Android: AGP 9 with built-in Kotlin (do not apply
  `org.jetbrains.kotlin.android`), Kotlin DSL, version catalog
  `android/gradle/libs.versions.toml`, `compileSdk` 37, `minSdk` 24.

## Keeping documentation current

When a change alters architecture, runtime support, data flow, ownership,
build/test commands, or a rule above, update the matching
`docs/architecture/*.md` file in the same change, and this file only if the
map, the routing table, the brief architecture or the rules change. Keep this
file short: details belong in `docs/architecture/`.

## Commit messages

`<type>(<scope>): <subject>` — type is one of feat, fix, refactor, test,
chore, i18n; scope is optional (e.g. `(queue)`, `(cache)`, `(ios)`,
`(fullscreen)`); the subject is lowercase imperative without a trailing
period. Omit the scope for cross-cutting changes.

- feat(cache): add global AudioCacheQueue with priority scheduling
- fix: robust service worker update detection
- chore: bump to v0.30.0

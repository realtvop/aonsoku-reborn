# Commands

The full command reference. AGENTS.md lists the everyday ones.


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

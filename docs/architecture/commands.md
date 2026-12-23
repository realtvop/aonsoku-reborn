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
pnpm exec node packages/core-protocol/scripts/build-bundle.mjs [entry.ts] [output.js]
pnpm --filter @aonsoku/core exec tsc --noEmit
pnpm --filter @aonsoku/core build:phase0 # Writes the Phase 0 ESM bundle and source map to packages/core/dist
pnpm --filter @aonsoku/core build:core # Prepare the SwiftPM resource before swift test and before first opening the Xcode project
bash scripts/build-core-bundle.sh # build:core without pnpm; the Xcode scheme pre-actions and Apple scripts run it (finds node via NODE_BINARY, PATH, then fnm/volta/mise/asdf/Homebrew/nvm)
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
(cd ios/AonsokuKit && swift test --filter PlatformBoundaryTests)
# Physical iOS unified core tests. The separate test host signs the XCTest bundles.
bash scripts/prepare-ios-device-tests.sh
xcodebuild test -project ios/AonsokuCoreDeviceTests.xcodeproj -scheme AonsokuCoreDeviceTests \
  -destination "platform=iOS,id=${IOS_DEVICE_UDID:?Set IOS_DEVICE_UDID to the physical device UDID}" \
  -derivedDataPath "$PWD/.build/ios-device-tests/DerivedData" \
  -clonedSourcePackagesDirPath "$PWD/.build/ios-device-tests/SourcePackages" \
  -allowProvisioningUpdates -skipMacroValidation -parallel-testing-enabled NO \
  -only-testing:EffectRpcSDKTests/Phase0HarnessTests -only-testing:EffectRpcSDKTests/Phase1CoreTests \
  -only-testing:AonsokuKitTests/PlatformBoundaryTests \
  DEVELOPMENT_TEAM=ZW372988NV
# Host QuickJS JNI (macOS/Linux, system C compiler and Gradle's JDK headers).
# The SDK unit tests build this automatically on macOS/Linux.
# Other hosts exclude the QuickJS-dependent suites and run the remaining JVM tests.
(cd android && ./gradlew :sdk-kotlin:buildHostQuickJSJni)
(cd android && ./gradlew :sdk-kotlin:testDebugUnitTest :core:testDebugUnitTest)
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
pnpm --filter @aonsoku/coordination-worker deploy:raw # Direct Wrangler deployment for operators/CI

# Companion server (Bun 1.3; separate bun.lock, not part of the pnpm workspace).
# Root `pnpm run lint` also lints it with the root biome.json.
cd companion-server && bun install --frozen-lockfile
cd companion-server && bun test            # unit + API tests; no network, Python or ffmpeg needed
cd companion-server && bunx tsc --noEmit
cd companion-server && bun run dev         # DATA_DIR defaults to ~/.aonsoku-companion
cd companion-server && bun run plugin:new my-plugin            # copies plugins/_template into ${DATA_DIR}/plugins (--dir elsewhere)
cd companion-server && bun run plugin:pack plugins/my-plugin   # <id>-<version>.tar.gz + SHA256SUMS (--out <folder>)
cd companion-server && bun run plugin:run plugins/yt-dlp health  # initialize + one call; [params-json] [--settings <json>]
cd companion-server && UPDATE_CONTRACT_FIXTURES=1 bun test test/contract.test.ts  # rewrite the core's Companion fixtures
cd companion-server && docker build --target full -t aonsoku-companion:full .
cd companion-server && docker compose -f docker-compose.companion.yml --profile companion up -d
# CI: .github/workflows/companion-server.yml runs bun test, tsc and Biome, then
# builds the lite and full images (not pushed) and waits for each one's health
# check and for the bundled yt-dlp plugin in /v1/capabilities.

# Android native app (Gradle 9 wrapper, JDK 21; install Node dependencies as above).
# The build reads package.json (version), src/i18n/locales and public/fonts
# straight from the repository.
cd android && ./gradlew :core:compileDebugKotlin     # Native services module
cd android && ./gradlew :core:testDebugUnitTest      # Service unit tests
cd android && ./gradlew :app:testDebugUnitTest       # App unit tests
cd android && ./gradlew :app:assembleDebug           # Debug APK
# Release optimizations (R8, not debuggable) signed with the debug key: it
# installs over a debug build and keeps its data. Measure startup with it,
# never with a debug build. CI uploads both APKs for every push, signed with
# the debug key in the ANDROID_DEBUG_KEYSTORE_B64 secret (the maintainer's own),
# so they install over each other and over the maintainer's local builds.
cd android && ./gradlew :app:assembleProfile         # Profile APK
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
# The Mac storage rules only (StorageLayout, Electron safe storage):
cd ios/AonsokuKit && swift test --filter \
  'StorageLayoutTests|ElectronSafeStorageTests'

# iOS SwiftUI app
pnpm --filter @aonsoku/core run build:core # Once before opening the Xcode project; SwiftPM drops a missing resource with only a warning
bash scripts/build-ios-tailscale.sh # Once before Xcode/SPM; Go 1.27.1, cached device + Simulator runtime
# Note: Xcode scheme build pre-actions fetch QuickJS-ng (scripts/fetch-quickjs-ng.sh) and rebuild the core
# bundle (scripts/build-core-bundle.sh) before every build; a failed core build fails the Xcode build.
# Set NODE_BINARY in Xcode's environment if it cannot find node.
xcodebuild -project ios/Aonsoku.xcodeproj -scheme Aonsoku \
  -destination 'generic/platform=iOS Simulator' build
node scripts/check-ios-strings.mjs # Every translation key the app uses exists

# macOS SwiftUI app: target and scheme AonsokuMac in the same project, macOS 15.
# Unsigned local build. SPM still resolves the CTailscale binary target, so run
# scripts/build-ios-tailscale.sh once and generate the core bundle once before the first build.
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
# macOS DMG. Default output is universal arm64 + x86_64.
bash scripts/build-macos-dmg.sh /tmp/Aonsoku-macos-universal.dmg
# Optional arm64-only output for Apple Silicon.
bash scripts/build-macos-dmg.sh --arm64 /tmp/Aonsoku-macos-arm64.dmg
# Recreate the shared SwiftPM checkouts and the selected architecture's
# DerivedData before packaging. Choose a fresh output path for each run.
bash scripts/build-macos-dmg.sh --arm64 --clean /tmp/Aonsoku-macos-arm64-clean.dmg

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

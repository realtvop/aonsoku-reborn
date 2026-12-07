# RFC: Aonsoku Unified Cross-Platform Core (Effect 4.0 + QuickJS-ng)

- **Status:** Implemented through the Phase 3 opt-in host bridges and shared playback helpers
- **Scope:** Web, Electron (Linux / Windows), Android (Kotlin + Jetpack Compose), iOS & macOS (SwiftUI + `AonsokuKit`)
- **Primary Goal:** Consolidate duplicated non-UI business logic (~90k LOC across four platform cores) into a single Effect 4.0 TypeScript core while preserving 100% native UI, offline-first operation, and platform-native media/network integrations.

## Locked Decisions

| Decision Area | Choice | Rationale |
|---|---|---|
| **Core Runtime Framework** | **Effect 4.0 (`effect@^4.0`)** | Consolidates `effect`, `effect/unstable/rpc`, and platform primitives into one zero-external-dependency core with a rewritten fiber runtime (~5x smaller minimal footprint) and LTS through September 2029. |
| **Mobile Embedded JS Engine** | **QuickJS-ng (`v0.18.x`, single pinned commit)** | Pure C, zero external dependencies, unified behavior/GC/stack limits across iOS, macOS, and Android, and compatible with `qjsc` bytecode precompilation when compiled from the exact same pinned source. |
| **Initial Wire Serialization** | **UTF-8 JSON (pluggable behind `RpcSerialization`)** | QuickJS-ng executes `JSON.parse` / `JSON.stringify` in native C with zero extra JS dependencies, while Swift (`Codable` / `JSONDecoder`) and Kotlin (`kotlinx.serialization.json`) decode natively. Swappable to binary framing if Phase 0 benchmarks show a bottleneck. |
| **Local Database Ownership** | **`HostSql` + `@effect/sql` (Phase 2)** | Native hosts provide a thin parameterized SQLite/transaction driver; Effect Core owns unified schemas, migrations, queries, FTS, and sync writes (with in-place migration/compatibility for existing Room and GRDB databases). |
| **Migration Strategy** | **Strangler Fig** | Mounted incrementally behind existing `AppServices` boundaries (`ios/AonsokuKit/Sources/AonsokuKit/AppServices.swift` and `android/core/src/main/java/github/realtvop/aonsoku/plugins/AppServices.kt`) so the main branch remains buildable at every step. |

---

## 1. Motivation, Goals, and Non-Goals

### 1.1 Motivation

Aonsoku currently maintains four separate implementations of the same core domain rules across:
- Web / shared renderer core (`src/{api,service,coordination,player,native,store,queries}`)
- Electron main-process native core (`electron/main/native/`)
- Android native core (`android/core/` + non-UI data/player/session/settings layers in `android/app/`)
- Apple native core (`ios/AonsokuKit/Sources/AonsokuKit/`)

Every behavioral change to queue semantics, shuffle/repeat edge cases, Handoff transactions, lyrics fallback priority, home carousel sampling, or virtual `Favorite Songs` rules must currently be re-implemented and kept in lockstep across TypeScript, Kotlin, and Swift. Additionally, concurrency cancellation across account switches, server edits, and playback recovery currently relies on manual per-platform generation counters (`publicationGeneration`, `attemptRevision`, `syncGeneration`) and cancellation guards.

### 1.2 Goals

1. **Single Behavioral Source of Truth:** Implement all shared business orchestration, state machines, Subsonic/OpenSubsonic protocol logic, sync scheduling, lyrics resolution, coordination state, and offline policy once in Effect 4.0.
2. **Inversion of Control (IoC) with Strict Separation of Concerns:**
   - **Layer 0 (`JsEngineHost`)** runs the JS bundle and exchanges opaque frames.
   - **Layer 1 (`EffectRpcSdk`)** is a domain-agnostic Swift/Kotlin RPC runtime handling framing, multiplexing, structured cancellation, backpressure, and error decoding.
   - **Layer 2 (`@aonsoku/rpc-codegen`)** generates idiomatic Swift/Kotlin client stubs and native host service interfaces from a controlled Effect `Schema` subset.
   - **Layer 3 (`Aonsoku Core`)** holds all Effect services, `Layer` graphs, and `SessionScope` lifecycles.
3. **Offline-First & Zero Self-Hosted Requirement:** Connect directly to any user-hosted Navidrome/Subsonic server with full local metadata storage, offline search/sorting, and audio caching.
4. **Native UX & In-Place Upgrades:** Keep SwiftUI and Jetpack Compose UI untouched in look/feel, preserve existing user databases/caches/credentials across upgrades, and support headless background wakeups (Android Media3 foreground service, iOS background `URLSession` downloads, in-process CarPlay/Siri).

### 1.3 Non-Goals

- **No WebView UI:** UI remains 100% SwiftUI (iOS/macOS), Jetpack Compose (Android), and React (Web/Electron).
- **No Mandatory Remote BFF:** Effect Core executes locally on-device.
- **No Raw Media Streaming Through JS:** Audio byte streams, decoded cover-art bitmaps, and high-frequency 60/120fps lyrics line interpolation must stay in native code; only control-plane commands, URIs/paths, metadata, and playback clock anchors cross the RPC boundary.

---

## 2. Layered Architecture and Hard Invariants

```mermaid
flowchart TD
    subgraph Native["Native App Layer (SwiftUI / Jetpack Compose / React)"]
        UI["Frontend Views & Observable Stores<br/>(Call Core via Generated Stubs, c=0)"]
        Adapters["Native Platform Adapters<br/>(AVPlayer/ExoPlayer/libmpv, Tailscale/OkHttp, SQLite, Keychain, MediaSession)"]
    end

    subgraph L2["Layer 2: @aonsoku/rpc-codegen (Build-Time Generated)"]
        ClientStubs["Generated Client Stubs<br/>(async throws / AsyncThrowingStream | suspend / Flow)"]
        HostDispatch["Generated Host Interfaces & HostRpcDispatcher<br/>(Typed Protocols + Task/Job Cancellation Table)"]
    end

    subgraph L1["Layer 1: EffectRpcSdk (Domain-Agnostic, Pure Swift / Pure Kotlin)"]
        SdkCore["Duplex Frame Router (c=0 Core, c=1 Host)<br/>RpcMessage State Machine · Backpressure Ack · Interrupt <-> Task/Job"]
    end

    subgraph L0["Layer 0: JsEngineHost (~200-300 LOC, Single Frame Transport Interface)"]
        QJS["Mobile/macOS: QuickJS-ng (SPM CQuickJS / Android NDK)"]
        NodeWorker["Electron: Node.js Main · Web: Web Worker"]
    end

    subgraph L3["Layer 3: Aonsoku Core (Effect 4.0)"]
        Core["RpcServer (c=0) + SessionScope (Layer.scoped) + RpcClient (c=1)<br/>Auth/Subsonic · Library/Sync (@effect/sql) · Queue · PlaybackOrch · Offline · Lyrics · Coordination"]
    end

    UI --> ClientStubs
    ClientStubs --> SdkCore
    SdkCore --> HostDispatch
    HostDispatch --> Adapters
    SdkCore <-->|"sendFrame / onFrame (UTF-8 JSON)"| QJS
    SdkCore <-->|"IPC / postMessage"| NodeWorker
    QJS <--> Core
    NodeWorker <--> Core
```

### 2.1 Five Architectural Invariants

1. **Strict Layer 0 / Layer 1 Isolation:** `EffectRpcSdk` must depend only on an abstract `RpcFrameTransport` interface (`sendFrame` / `onFrame`), never on QuickJS C symbols. Swapping the underlying JS engine must require zero changes to Layer 1, Layer 2, or native service implementations.
2. **Control-Plane Exclusivity:** UI code must never bypass Effect Core to mutate playback queues, download schedules, scrobble buffers, or sync state directly. All control-plane mutations flow through Effect Core and dispatch down to Host Ports.
3. **Session = Effect `Scope`:** All authenticated state and long-lived background fibers (metadata sync, coordination WebSocket, download workers, scrobble submitters, recovery timers) live inside a single `SessionScope` (`Layer.scoped`). Sign-out, account switching, or primary server edits close that `Scope`, letting Effect deterministically interrupt every active fiber and cascade `Interrupt` frames to native `Task`s / `Job`s—replacing manual generation counters.
4. **Data-Plane Zero-Copy Handles:** Audio files, cover images, and large transfers reside on native disk/memory; RPC payloads carry only `fileUri`, `cacheId`, or metadata structs. Synced lyrics interpolation uses Core-emitted playback clock anchors `(baseTimeSec, anchorMonotonicMs, rate, outputLatencyMs, isPlaying)` so UI renders at 60/120fps locally without per-frame RPC traffic.
5. **Incremental Strangler Fig Adoption:** New Effect-backed modules attach behind `AppServices.swift` and `AppServices.kt` domain-by-domain so existing platform tests and releases remain healthy throughout migration.

---

## 3. Layer 0 Specification: `JsEngineHost` (QuickJS-ng)

### 3.1 Source Pinning and Native Build Integration

- **Single Pinned Source:** Vendor a single pinned commit of `quickjs-ng` (`v0.18.x`) under `native/quickjs-ng/`. Apple and Android builds must compile this exact revision so ES semantics, GC behavior, and optional `qjsc` bytecode formats never drift.
- **Apple (`native/sdk-swift` / `ios/AonsokuKit/Package.swift`):** Expose a pure C SPM target (`CQuickJS`) compiling the core QuickJS-ng C files (`quickjs.c`, `libregexp.c`, `libunicode.c`, `cutils.c`, `dtoa.c` with `_GNU_SOURCE`). This covers iOS devices, iOS simulators, and universal macOS builds (`arm64` + `x86_64`) without external build scripts.
- **Android (`native/sdk-kotlin` / `android/core`):** Compile `libaonsoku_qjs.so` via `externalNativeBuild` (CMake + NDK) linking `qjs` and `log`, including `-Wl,-z,max-page-size=16384` to satisfy Android 16 KB ELF page alignment requirements.

### 3.2 Threading and Mandatory Microtask Pump

QuickJS-ng `JSRuntime` and `JSContext` instances are strictly single-threaded:
- **Swift Host:** Pin all engine calls to a dedicated serial queue (`DispatchQueue(label: "aonsoku.qjs", qos: .userInitiated)`) or custom `SerialExecutor`.
- **Kotlin Host:** Pin all engine calls to a single-thread `ExecutorService` wrapped as a `CoroutineDispatcher`.
- **Mandatory Microtask Pump Rule:** After every entry into JS, the host **must** drain the Promise/microtask queue by calling `JS_ExecutePendingJob(rt, &ctx)` in a loop until it returns `0` (capturing and reporting exceptions if `< 0`). This pump must run immediately after:
  1. Initial core bundle (or `qjsc` bytecode) evaluation;
  2. Every inbound `onFrame` delivery from Native to JS;
  3. Every host timer callback firing into JS.

### 3.3 Memory Limits and Headless Process Lifecycle

- **Process-Scoped Singleton:** Owned by `AppServices` (iOS/macOS) and `AonsokuApplication` (Android), independent of UI visibility, ensuring Android Media3 foreground services, iOS background `URLSession` download relaunches, and in-process CarPlay/Siri intents work without a mounted UI.
- **Quotas & GC Hooks:**
  - Configure `JS_SetMemoryLimit(rt, 64 * 1024 * 1024)` (64 MiB initial ceiling, tuned from Phase 0 real-device measurements) and `JS_SetMaxStackSize(rt, 1 * 1024 * 1024)`.
  - Trigger `JS_RunGC(rt)` on OS memory warnings and when transitioning to background idle.

### 3.4 Minimal Host Primitives (6 Functions Only)

No business APIs are attached to `globalThis`. The C host binds only the 6 minimal primitives required by Effect 4.0 and `runtime-shim.ts`:

| Global Binding | Semantics | Purpose |
|---|---|---|
| `__host_post_frame(utf8Json: string)` | JS -> Native outbound frame | Sole RPC egress channel |
| `__host_set_timer(id: number, delayMs: number)` | Schedules one-shot native timer; invokes `__qjs_on_timer(id)` on fire | Powers `setTimeout`, Effect `Clock`, and `Schedule` |
| `__host_clear_timer(id: number)` | Cancels pending timer | Powers `clearTimeout` and Fiber cleanup |
| `__host_now_ms(): number` | Returns monotonic clock milliseconds (`CLOCK_MONOTONIC`) | Powers `performance.now()` and timeouts |
| `__host_random_bytes(length: number): Uint8Array` | Reads OS CSPRNG (`SecRandomCopyBytes` / `SecureRandom`) | Powers `crypto.getRandomValues`, request IDs, shuffle seeds |
| `__host_log(level: number, source: string, msg: string)` | Appends to native ring-buffer logger | Feeds existing `NativeLogger` and Debug windows |

A `< 80`-line `runtime-shim.ts` wraps these primitives into standard `setTimeout`, `clearTimeout`, `performance.now`, `crypto.getRandomValues`, and `console.*` (`queueMicrotask` uses QuickJS-ng's native microtask queue). Core bundles are built as a single dependency-free ESM file (`aonsoku-core.bundle.js` + Source Map `.map` for symbolicated stack traces).

---

## 4. Layer 1 Specification: In-Process Duplex Effect RPC Protocol & SDK

### 4.1 Duplex Envelope

A single in-process frame bus multiplexes two independent Effect RPC channels using a 1-field channel discriminator (`c`):

```json
{
  "c": 0,
  "m": { "_tag": "Request", "id": "1", "tag": "Queue.next", "payload": {}, "headers": [] }
}
```

- **`c = 0` (Core Channel):** Native Frontend acts as `RpcClient`; Effect Core acts as `RpcServer`.
- **`c = 1` (Host Channel):** Effect Core acts as `RpcClient`; Native Host Services act as `RpcServer` (`HostRpcDispatcher`).
- **`m` Payload:** Follows Effect 4.0 `effect/unstable/rpc/RpcMessage` (`FromClientEncoded`: `Request`, `Interrupt`, `Ack`, `Pong`; `FromServerEncoded`: `Chunk`, `Exit`, `Defect`, `Ping`).
- **Web / Electron Reuse:** Electron (`ipcMain`/`ipcRenderer` or `MessageChannelMain`) and Web (`Worker.postMessage`) use the identical protocol directly in TypeScript without Layer 1 native wrappers.

### 4.2 Duplex Flow, Backpressure, and Bidirectional Cancellation

```mermaid
sequenceDiagram
    participant UI as Native UI (c=0 Client)
    participant SDK as EffectRpcSdk (Swift/Kotlin)
    participant Core as Effect 4.0 Core (QuickJS-ng)
    participant Host as Native Host Service (c=1 Server)

    Note over UI,Host: 1. Forward Control-Plane Call + Reverse Native IoC Call
    UI->>SDK: core.playback.play(songId)
    SDK->>Core: {"c":0, "m":{"_tag":"Request", id:"1", tag:"Playback.play", ...}}
    Core->>SDK: {"c":1, "m":{"_tag":"Request", id:"9", tag:"HostAudioPlayer.load", ...}}
    SDK->>Host: dispatch -> HostAudioPlayer.load(uri)
    Host-->>SDK: return Ok
    SDK-->>Core: {"c":1, "m":{"_tag":"Exit", requestId:"9", exit:{_tag:"Success"}}}
    Core-->>SDK: {"c":0, "m":{"_tag":"Exit", requestId:"1", exit:{_tag:"Success"}}}
    SDK-->>UI: resume async/suspend

    Note over UI,Host: 2. Streaming with Bounded Backpressure (200 items/chunk, window=4)
    Core-->>SDK: {"c":0, "m":{"_tag":"Chunk", requestId:"2", values:[...200 songs...]}}
    SDK-->>UI: yield to AsyncThrowingStream / Flow
    SDK->>Core: {"c":0, "m":{"_tag":"Ack", requestId:"2"}}

    Note over UI,Host: 3. Bidirectional Structured Cancellation
    UI-xSDK: Task.cancel() / Job.cancel()
    SDK->>Core: {"c":0, "m":{"_tag":"Interrupt", requestId:"1"}}
    Core->>Core: Fiber.interrupt -> closes child scopes
    Core->>SDK: {"c":1, "m":{"_tag":"Interrupt", requestId:"9"}}
    SDK-xHost: Task.cancel() / Job.cancel() -> aborts OkHttp/URLSession/SQLite
```

- **Streaming Backpressure:** Large queries (e.g., 10,000+ songs) stream in batches (default chunk size `200`). `EffectRpcSdk` maintains a bounded buffer (default window `4` chunks) and sends `Ack` only after downstream consumption drains a chunk, preventing producer overrun and memory spikes.
- **Symmetric Structured Cancellation:**
  - *Forward (`c = 0`):* Cancelling a Swift `Task` (`withTaskCancellationHandler`) or Kotlin coroutine `Job` immediately transmits `Interrupt` on `c = 0` and fails/closes the local continuation or stream. Effect Core interrupts the corresponding request fiber and runs its finalizers.
  - *Reverse (`c = 1`):* When Effect Core interrupts a fiber (due to upstream cancel, timeout, or `SessionScope` close), Core's `RpcClient` emits `Interrupt` on `c = 1`. `HostRpcDispatcher` cancels the tracked `Task` / `Job` for that `requestId`, immediately aborting underlying HTTP/WebSocket/SQLite work.

### 4.3 Two-Tier Error Model

1. **Expected Domain Errors (`Schema.TaggedError`):** Decoded from `Exit.Failure` into generated exhaustive Swift `enum: Error, Sendable` or Kotlin `sealed interface` types. Callers handle business failures with exhaustive `switch` / `when`.
2. **Unexpected Defects & Protocol Faults:** Uncaught Effect `Defect`s, schema decode mismatches, or engine crashes map to a single SDK-level `RpcDefectError(code, message, jsStack)` without polluting domain error signatures. JS stacks are formatted to remain symbolizable against the build's `.map` file.

---

## 5. Layer 2 Specification: Restricted Schema Subset & Code Generator (`@aonsoku/rpc-codegen`)

To keep the generated SDKs compact, idiomatic, and resilient across Effect updates, **RPC boundary contracts are restricted to an explicit `Schema.AST` whitelist**. Encountering any AST node outside this whitelist must fail code generation at build time.

### 5.1 Controlled Schema Mapping Whitelist

| Effect 4.0 Schema | Wire JSON | Swift 6 (`Sendable, Codable`) | Kotlin (`@Serializable`) |
|---|---|---|---|
| `Schema.String` / `Finite` / `Int` / `Boolean` | string / finite number / int / bool | `String` / `Double` / `Int64` / `Bool` | `String` / `Double` / `Long` / `Boolean` |
| `Schema.Void` | `null` / omitted | `Void` | `Unit` |
| `Schema.Uint8ArrayFromBase64` | base64 string | `Data` | `ByteArray` |
| `Schema.NullOr(T)` / `Schema.optional(T)` | `T \| null` / optional key | `T?` | `T? = null` |
| `Schema.Array(T)` | `[T]` | `[T]` | `List<T>` |
| `Schema.Record(String, T)` | `{[k]: T}` | `[String: T]` | `Map<String, T>` |
| `Schema.Literal("a", "b", ...)` | string literal | `enum X: String, Codable, Sendable` | `@Serializable enum class X` |
| `Schema.Struct({...})` / `Schema.Class` | JSON object | `public struct X: Codable, Sendable, Equatable` | `@Serializable data class X(...)` |
| `Schema.Union` of `TaggedStruct` (`_tag`) | `{"_tag": "...", ...}` | `public enum X: Codable, Sendable` (associated values) | `@Serializable sealed interface X` (`@SerialName`) |
| `Schema.TaggedError` | tagged JSON object | `public enum <Rpc>Error: Error, Sendable` | `sealed interface <Rpc>Error` |
| `Rpc.make(..., { success: T })` | Unary `Exit` | `func foo(...) async throws -> T` | `suspend fun foo(...): T` |
| `Rpc.make(..., { success: T, stream: true })` | `Chunk*` + `Exit` | `func foo(...) -> AsyncThrowingStream<T, Error>` | `fun foo(...): Flow<T>` |

### 5.2 Generated Artifacts

1. **Models:** `CoreModels.generated.{swift,kt}` and `HostModels.generated.{swift,kt}` (strictly data types, no runtime logic).
2. **Core Client Stubs:** Grouped typed facades matching each `RpcGroup` (e.g., `core.queue`, `core.library`, `core.playback`).
3. **Host Service Interfaces & Dispatcher:** Typed Swift `protocol`s / Kotlin `interface`s for each of the 8 Host Ports, plus `HostRpcDispatcher` which decodes inbound `c = 1` requests, dispatches to native implementations, streams `Chunk`/`Exit`, and tracks active `Task`s / `Job`s by `requestId` for `Interrupt` handling.
4. **Golden Contract Vectors (`contract-vectors.json`):** Generated round-trip fixtures exercised by Vitest, XCTest, and JUnit to guarantee identical encoding/decoding across all three languages.

---

## 6. Layer 3 Specification: Domain Ownership & 8 Native Host Ports

### 6.1 Native Host Ports (`c = 1`, Injected into Effect `Layer`)

These ports build directly on the platform seams already isolated in [ios/AonsokuKit/Sources/AonsokuKit/Platform/](file:///Users/realtvop/Projects/aonsoku/ios/AonsokuKit/Sources/AonsokuKit/Platform) and `android/core`:

| # | Host Port (`Context.Tag`) | Control-Plane Surface | Platform Implementations |
|---|---|---|---|
| 1 | **`HostHttp`** | `request(req)` (status/headers/body), `downloadToFile(req, destPath)` (progress stream + completion path, resumable background transfers) | **iOS/macOS:** `NetworkService` (including `CTailscale` SOCKS readiness/routing & background `URLSession`); **Android:** OkHttp; **Electron:** `undici`; **Web:** `fetch` |
| 2 | **`HostWebSocket`** | `connect(url, headers)` -> bidirectional message stream + connection state stream (cancel = close) | **iOS/macOS:** `URLSessionWebSocketTask` (with Tailscale proxy); **Android:** OkHttp WS; **Electron:** `ws`; **Web:** `WebSocket` |
| 3 | **`HostSql`** | `execute(sql, params)`, `query(sql, params)`, `withTransaction(ops)` backing `@effect/sql` | **iOS/macOS:** GRDB / `sqlite3`; **Android:** `SQLiteDatabase` / Room DB; **Electron/Web:** P4.5 uses existing persistence adapters |
| 4 | **`HostSecureStorage`** | `get(key)`, `set(key, value)`, `delete(key)` | **iOS/macOS:** Keychain; **Android:** Keystore / EncryptedSharedPreferences; **Electron:** `safeStorage`; **Web:** scoped browser storage |
| 5 | **`HostFileSystem`** | `storagePaths()`, `stat`, `exists`, `delete`, `atomicMove`, `freeBytes`, `copyFile` (APFS clone on macOS) | Uses existing `StorageLayout` per platform (preserving iOS legacy paths and strict macOS-vs-Electron data isolation) |
| 6 | **`HostAudioPlayer`** | `load(uriOrUrl, headers, startTime, autoplay)`, `preloadNext(...)`, `play`, `pause`, `seek`, `stop`, `setGain(linearGain)`, `events()` (state, clock anchors, buffering, errors) | **iOS/macOS:** `AVQueuePlayer` + `StreamingResourceLoader` (Tailscale Range logic stays encapsulated inside native loader); **Android:** Media3 `ExoPlayer` + Foreground Service; **Electron:** `libmpv` N-API; **Web:** HTMLAudio / WebAudio |
| 7 | **`HostSystemMedia`** | `publishNowPlaying(info)`, `clear()`, `commands()` (lock-screen / headset / media key / CarPlay / SMTC / MPRIS2 command stream) | **iOS/macOS:** `MediaPlayerSystemMedia`; **Android:** `MediaSession`; **Electron:** N-API (`MPNowPlayingInfoCenter` / SMTC / MPRIS2); **Web:** `navigator.mediaSession` |
| 8 | **`HostLifecycle`** | `events()` stream (foreground/background, sleep/wake, network path & metered changes, audio route/interruption events) + background refresh registration | **iOS/macOS:** `UIApplication`, `NSWorkspace`, `NWPathMonitor`, `AVAudioSession`/`CoreAudio`; **Android:** `ProcessLifecycle`, `ConnectivityManager`, `AudioManager` |

### 6.2 What Intentionally Stays Native Outside Effect Core

- SwiftUI / Jetpack Compose / React UI rendering, gestures, transitions, and platform chrome.
- iOS 26 DAV2 CoreML depth estimation and animated lock-screen artwork rendering.
- CarPlay and SiriKit intent template presentation (while reading library/queue data and dispatching playback actions through the Core SDK).
- macOS one-time Electron `userData` / `AudioCache` migration reader (`DesktopAppDataReader`, `DesktopDownloadsImporter`).
- Native decoded image memory caches (Coil / `ArtworkProvider`), while Core coordinates cover URL resolution, disk cache paths, and download concurrency.

### 6.3 Effect Core Scopes and Domains (`c = 0`)

- **`AppScope` (Process-Lifetime Layer):** Hosts the 8 `Host*` RPC clients, device-level appearance/playback preferences, theme/locale config, and unauthenticated server probing.
- **`SessionScope` (Account-Lifetime `Layer.scoped`):** Created on sign-in, torn down on sign-out / account switch / primary server change. Owns:
  1. **`Auth & SubsonicService`:** Credential lifecycle, Subsonic/OpenSubsonic signing, `ServerURLFallback` primary/alternate failover, session state stream.
  2. **`Library & SyncService`:** Unified SQLite schemas/migrations/queries via `@effect/sql`, incremental/full sync orchestration, virtual `Favorite Songs` (`__aonsoku_favorites__`), 24-hour local random carousel sampling & `home.snapshot.v1`. *(Note: Phase 2 must include an explicit compatibility/migration path preserving existing Room and GRDB user libraries.)*
  3. **`QueueService`:** Unified replacement for [queue-engine.ts](file:///Users/realtvop/Projects/aonsoku/electron/main/native/audio/queue-engine.ts), [NativeQueueEngine.kt](file:///Users/realtvop/Projects/aonsoku/android/core/src/main/java/github/realtvop/aonsoku/plugins/audio/NativeQueueEngine.kt), and [NativeQueueEngine.swift](file:///Users/realtvop/Projects/aonsoku/ios/AonsokuKit/Sources/AonsokuKit/Audio/NativeQueueEngine.swift) (`contextQueue`, `userQueue`, `history`, shuffle/repeat rules, replacement confirmation metadata, Handoff snapshots).
  4. **`PlaybackOrchestrator`:** Drives `HostAudioPlayer` and `HostSystemMedia`, owning play intent, stall/network recovery state machine, ReplayGain linear gain calculation, scrobble buffering/submission, sleep timer, and debounced playback persistence.
  5. **`OfflineService`:** 4-slot priority download queue (`playing > explicit > smart > lru`), cache quota eviction, and unmetered smart-download evaluation.
  6. **`LyricsService`:** Source priority resolution (OpenSubsonic / Subsonic / LRCLIB / custom server), LRC/translation/romanization parsing, per-song choice/offset (`LyricsSong.key`), and 5-minute negative cache.
  7. **`CoordinationService`:** Device registration/token refresh, WebSocket ticket reconnect with exponential backoff (capped at 30s), throttled snapshot publishing, remote command routing, and Handoff transactions (`prepare` -> `target_ready` -> `commit`/`rollback`).

---

## 7. Target Monorepo Directory Layout

New packages and native SDKs are introduced alongside existing code so migration can proceed incrementally:

```text
packages/
  core-protocol/          # Effect 4.0 duplex envelope + In-Process RpcClient/RpcServer Protocol + runtime-shim.ts
  rpc-codegen/            # Whitelisted Schema.AST validator + Swift/Kotlin generator + contract-vectors.json
  core/                   # Unified Effect 4.0 business domains, Host* Context.Tags, Core RpcGroups, bundler
native/
  quickjs-ng/             # Pinned QuickJS-ng C source shared by Apple and Android
  sdk-swift/              # Local SPM package: CQuickJS + QuickJSHost (L0) + EffectRpcSDK (L1) + Generated (L2)
  sdk-kotlin/             # Gradle module: CMake/NDK JNI + QuickJSHost (L0) + EffectRpcSDK (L1) + Generated (L2)
```

---

## 8. Phased Implementation Plan & Phase 0 Go/No-Go Criteria

### Phase 0: Infrastructure Closure & Empirical Benchmarks (Go / No-Go Gate)

Broken down into atomic units for direct implementation:

- **P0.1 — `packages/core-protocol`:** Scaffold workspace with `effect@^4.0`, implement the in-process duplex `RpcClient.Protocol` / `RpcServer.Protocol` over `sendFrame`/`onFrame`, and write `runtime-shim.ts` + esbuild single-bundle script.
- **P0.2 — `native/quickjs-ng`:** Vendor the pinned `quickjs-ng` C source commit (`v0.18.x`).
- **P0.3 — `native/sdk-swift`:** Build SPM `CQuickJS`, single-threaded `QuickJSHost` (6 primitives + `JS_ExecutePendingJob` microtask pump + memory/GC hooks), and `EffectRpcSDK` (`RpcFrameTransport`, duplex router, bounded chunk buffer, bidirectional `Task.cancel()` <-> `Interrupt`).
- **P0.4 — `native/sdk-kotlin`:** Build NDK/CMake `libaonsoku_qjs.so` (16 KB page aligned), single-threaded `QuickJSHost`, and `EffectRpcSDK` (`Flow`/coroutine cancellation <-> `Interrupt`).
- **P0.5 — `packages/rpc-codegen` v1:** Implement the Section 5.1 AST whitelist validator, Swift/Kotlin model + client stub + `HostRpcDispatcher` emitters, and `contract-vectors.json` round-trip tests.
- **P0.6 — Phase 0 Benchmark & Verification Harness:** Wire a minimal Core + Host test group covering Unary call, 10,000-`Song` stream (200 items/chunk), reverse Host async call, and mid-flight bidirectional cancellation on real iOS/macOS and Android devices/simulators.

**Phase 0 Go/No-Go Measurements (Must Record Actual Numbers Before Phase 1):**
1. Bundle size & cold-start JS load/eval latency (raw JS vs `qjsc` bytecode if needed).
2. Idle RSS and peak RSS during a 10,000-song streaming transfer, plus post-`JS_RunGC` steady-state RSS.
3. End-to-end 10,000-song cross-boundary streaming duration under JSON serialization (deciding whether JSON stays or `RpcSerialization` switches to binary).
4. Confirmed zero leaked `Task`s, `Job`s, or Effect `Fiber`s after forward and reverse `Interrupt` cancellation.

### Phase 1: First Pure-Logic Vertical Slice
- Migrate `QueueService` (replacing `queue-engine.ts`, `NativeQueueEngine.kt`, `NativeQueueEngine.swift`) and `LyricsService` into `packages/core`.
- Mount behind existing platform adapters and verify Source Map stack symbolication and day-to-day debugging ergonomics.

### Phase 2: Networking, Sync, and Coordination Consolidation
- Implement `HostHttp` (preserving iOS `CTailscale` routing), `HostWebSocket`, `HostSecureStorage`, and `HostSql` (with in-place Room/GRDB compatibility/migration).
- Migrate `SessionScope`, `Auth & SubsonicService`, `Library & SyncService` (`@effect/sql`), `Home` 24h carousel snapshot, and `CoordinationService`.

**P2.4 implementation status**

The packaged QuickJS bundle serves Queue, Lyrics, Session, Subsonic, Library,
Sync, and Coordination over channel 0. Channel 1 has a single HTTP RPC, plus
download, WebSocket, secure storage, SQL, and lyrics storage RPCs. The generated
Swift and Kotlin SDKs cover both channels. HTTP responses carry status and
headers, including 4xx and 5xx statuses. The native adapters use UTF-8 bodies
and carry binary bodies as base64 with a `Content-Transfer-Encoding: base64`
marker.

The opt-in Apple and Android bridge factories configure four native host ports
and accept a caller-supplied lyrics storage service. Apple uses
`NetworkService`, including its Tailscale route, URLSession, Keychain, and
GRDB. Android uses OkHttp, Keystore-backed encrypted preferences, and
SupportSQLite. Each bridge opens a core-owned `unified-core.sqlite`, with
schema migration on first SQL use. The migration can import legacy tables
when a host supplies an existing database with its account owner established.
Native screens still run on their current service graph.

Host verification used these commands from the repository root.

```bash
pnpm install --frozen-lockfile --ignore-scripts
pnpm --filter @aonsoku/core run build:core
pnpm --filter @aonsoku/core run build:vectors
pnpm --filter @aonsoku/core exec tsc --noEmit
pnpm exec tsc --noEmit
pnpm exec vitest run packages/core/src packages/rpc-codegen/src/codegen.test.ts
(cd native/sdk-swift && swift test)
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|PlatformBoundaryTests')
(cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ./gradlew :sdk-kotlin:testDebugUnitTest :core:testDebugUnitTest --tests '*CoreBridgeTest*')
```

The macOS tests execute the real QuickJS bundle with mock Subsonic HTTP,
in-memory secure storage, and GRDB. The Android JVM tests exercise generated
RPC frames, real OkHttp against a loopback server, SQLite via JDBC, and
in-memory secure storage. iOS Tailscale and Keychain, Android Keystore and
device SQLite, and mobile JNI execution require device verification.

### Phase 3: Playback Orchestration, Offline Downloads, and TS Core Merge

The production QuickJS bundle mounts Queue, Lyrics, Session, Subsonic, Library,
Sync, Coordination, Offline, and Playback on channel 0. On channel 1, both
native bridges serve HTTP, WebSocket, secure storage, SQL, filesystem, audio
player, system media, lifecycle, and caller-supplied lyrics storage. Regenerate
the Swift and Kotlin bindings from `packages/core/src/contract.ts` with
`--group-by-prefix`. The `build:vectors` command uses the same grouping to
generate the shared `native/fixtures/core-contract-vectors.json`. Swift SDK
tests read the fixture from the repository, or from `DeviceFixtures` after
`scripts/prepare-ios-device-tests.sh` stages it for device tests. Gradle
generates the same file for Kotlin JVM tests.

Use Node 22.18+ and pnpm 10 to install the build dependencies from the
repository root. Run `pnpm --filter @aonsoku/core run build:core` before
building or testing `AonsokuSwiftSDK`, `AonsokuKit`, or the iOS/macOS app
directly with SwiftPM or Xcode. This generates the SwiftPM resource and
leaves its source map in `packages/core/dist`. The native iOS test and macOS
DMG scripts generate it before invoking Xcode. Gradle generates the bundle
from the same entry point and packages it as an SDK asset for each variant.

The `AppServices` factories are opt-in. Each runtime owns its player executor,
and callers can supply an executor when transferring playback ownership.
Filesystem calls and download publication are anchored to opened core-owned
directories. Apple uses descriptor-relative syscalls. Android API 24+ uses
`android.system.Os` with paths based on live directory descriptors. Both
hosts reject symlinks during traversal and validate media responses before
publishing downloads. `Host.cancelDownload` returns once the transfer and
its staging writes have stopped. The completion event supplies the verified
MIME type.

The bridges await `Session.shutdown` with reverse host RPCs open, then drain
host work and release the owned runtime. Audio item events carry their load
generation and failures carry a typed kind. Apple uses the Tailscale streaming
resource loader for routed AVPlayer items and shares the command center with
legacy playback. Android reports permanent focus loss separately from a
transient interruption, so the next explicit Play can request focus again.
The SwiftUI and Compose entry points continue to use their native services.

Web and Electron share pure playback helpers through
`@aonsoku/core/playback-shared`. Electron uses the shared gain clamp, scrobble
timer and threshold, and finite playback times, with its queue snapshots and
scrobble files in their existing formats. Core restores playback from its own
SQLite records and resolves sources again on restore.

Host verification for P3.4

```bash
pnpm --filter @aonsoku/core run build:core
pnpm --filter @aonsoku/core run build:vectors
pnpm exec tsc --noEmit
pnpm --filter @aonsoku/core exec tsc --noEmit
pnpm exec tsc -p tsconfig.node.json --noEmit
pnpm run build
pnpm exec vitest run electron/main/native/audio packages/core/src packages/rpc-codegen/src/codegen.test.ts
(cd native/sdk-swift && swift test)
(cd ios/AonsokuKit && swift test --filter 'CoreBridgeTests|PlatformBoundaryTests')
(cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ./gradlew :sdk-kotlin:testDebugUnitTest :core:testDebugUnitTest --tests '*CoreBridgeTest*')
pnpm exec biome lint .
test -f .git && git diff --check
```

The macOS integration exercises the packaged QuickJS runtime with a loopback
HTTP download, replaced-directory and symlink rejection, download cancellation,
cached playback, stale event rejection, Tailscale item construction, and
shutdown finalizers. Android JVM tests exercise the generated dispatcher with
injected backends, focus recovery, response validation, cancel-and-drain, and
reverse RPCs during shutdown. Device audio, OS media controls, and Android
JNI execution still require device verification.

### Phase 4, P4.5 — Electron and Web TypeScript Consolidation

Electron and Web use the browser-safe `@aonsoku/core/lyrics-shared`,
`subsonic-shared`, `coordination-shared`, `queue`, and `playback-shared`
exports in process. These exports own LRC and word cue parsing, provider
candidate selection and source order, Subsonic request signing and response
envelopes, coordination URL and wire helpers, queue operations, and playback
math. The renderer keeps its IndexedDB cache and queue projection. Electron
uses the offline MIME and media prefix helpers before publishing downloads and
keeps its existing cache names, credentials, queue, scrobble, and coordination
formats. Forge continues to package the libmpv addon.

---

## 9. Implementation Agent Conventions (Codex Execution Rules)

When delegating tasks from this specification to `codex`:
1. **Quota & Credit Discipline:** Always verify CLI availability and remaining quota before dispatching work; never consume paid credits unnecessarily and **never create new tasks once quota is exhausted**.
2. **High-Frequency Atomic Commits:** Each `P0.x` / feature step must be scoped to a single reviewable unit and committed atomically immediately upon completion.
3. **Minimal Targeted Verification:** Run only lightweight, targeted checks per atomic unit (type-check, unit contract test, or single-module compile); do not run full heavyweight mobile simulator/Robolectric suites on every micro-step.

---

## Phase 0 Empirical Results

Measured on macOS 27.3 arm64 (Mac15,12) with the Debug Swift XCTest process,
using the raw Effect 4.2.0 ESM bundle and vendored QuickJS-ng.

```text
[PHASE0_BENCH] bundleKB=1218.83 coldStartMs=224.83 idleRssMB=89.23 stream10kMs=700.58 peakRssMB=90.39 postGcRssMB=90.39
```

Bundle size excludes the source map. Cold start covers QuickJS initialization,
module evaluation, and the first echo. The timed stream decodes and checks
10,000 songs in order. Sizes use KiB and MiB. RSS is the whole test process's
Mach resident size. `peakRssMB` is the sample immediately after the transfer,
and `postGcRssMB` follows explicit GC and an echo on the same worker.

```bash
pnpm --filter @aonsoku/core run build:core
pnpm --filter @aonsoku/core run build:vectors
pnpm --filter @aonsoku/core exec tsc --noEmit
(cd native/sdk-swift && swift test)
(cd android && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home \
  ./gradlew :sdk-kotlin:testDebugUnitTest :sdk-kotlin:compileDebugKotlin)
```

Swift passed 4 tests, covering live unary and reverse calls, 200-item wire
chunks, golden vectors, and cancellation with one Effect finalizer and zero
active native host handlers. Kotlin passed 9 host JVM tests, including golden
vectors, 50 chunk acknowledgments, and both interrupt directions over a test
transport. Gradle reported the SDK Kotlin compile task up-to-date.

### Physical iOS device

Measured on `iPad mono` (iPad mini with A20 Pro, arm64, iOS 27.0 build
`24A7427`) in a signed Debug XCTest host built with Xcode 27.1. The same
Phase 0 benchmark ran against the bundled Effect ESM and vendored QuickJS-ng.

```text
[PHASE0_BENCH] bundleKB=1218.91 coldStartMs=159.37 idleRssMB=86.86 stream10kMs=503.30 peakRssMB=87.70 postGcRssMB=87.70
```

All 21 selected tests passed with zero skips. `Phase0HarnessTests` ran 2,
`Phase1CoreTests` ran 4, `CoreBridgeTests` ran 12, and
`PlatformBoundaryTests` ran 3. The bridge cases loaded the production bundle,
exercised Session, Library, Offline, and Playback over RPC and shut down the
runtime. They also covered iOS Keychain, on-disk GRDB and scrobble migration,
and descriptor-relative file operations and symlink containment. Playback
used an injected audio backend and the download test used loopback HTTP.

### Physical Android device

Measured on a Pixel 5 (`redfin`, `arm64-v8a`, Android 16/API 36, build
`BP4A.251205.006`) in the Debug instrumentation APK. The Phase 0 fixture
uses the same Effect ESM and 200-song wire chunks as the iPad benchmark.
Cold start measures QuickJS creation through the first echo after reading
the bundle. RSS is process-wide `VmRSS` in MiB, sampled every 5 ms during
the transfer for the peak. The post-GC sample follows a QuickJS GC and an echo.

The benchmark passed in the first SDK run, which exposed a missing fixture
handler in the production Lyrics test.

```text
[ANDROID_BENCH] bundleKB=1218.91 coldStartMs=808.39 idleRssMB=160.28 stream10kMs=3934.04 peakRssMB=184.58 postGcRssMB=147.96
```

The complete rerun passed all 5 device tests with zero skips (2 SDK, 3 core).

```text
[ANDROID_BENCH] bundleKB=1218.91 coldStartMs=1030.49 idleRssMB=160.15 stream10kMs=4140.29 peakRssMB=184.03 postGcRssMB=149.05
```

Cancelling the Kotlin caller cancelled the reverse host handler and ran one
Effect finalizer. The production QuickJS bundle round-tripped Queue and Lyrics.
The Android bridge tests exercised SQLite migration, upserts and rollback,
Android Keystore, descriptor-relative file operations and symlink rejection,
loopback downloads with HTTP 200 XML rejection and in-flight cancellation,
cached playback through ExoPlayer, and awaited shutdown and session reopen.
All four packaged JNI ABIs have 16 KB ELF load-segment alignment. The Pixel 5
ran with 4 KB system pages.

**Mobile Go.** Keep UTF-8 JSON for the current protocol. Both physical devices
completed the stream and bidirectional cancellation checks. The Pixel 5
Debug baseline is about four seconds for 10,000 songs, with peak RSS about
24 MiB above idle. These timings include JNI, transport, and decoding.
The contribution of JSON encoding and decoding and the performance of
binary framing remain unmeasured.

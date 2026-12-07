# Android native app

Kotlin + Jetpack Compose app under android/. It does not use Capacitor, a WebView, or the web bundle. See also docs/android-native-services.md and docs/android-native-parity.md.

## Modules

- **Android (native)**: `android/` is a standalone Gradle project (Kotlin DSL,
  version catalog in `android/gradle/libs.versions.toml`, AGP 9 with built-in
  Kotlin) with three modules. It does not use Capacitor, a WebView, or the web
  bundle. The app itself is described below.
  - `android/core` (`:core`, namespace `github.realtvop.aonsoku.plugins`) holds
    the long-lived native services: authentication, preferences, library/Room,
    playback, downloads, scrobbling, and the coordination socket runtime.
  - `android/app` (`:app`, namespace `github.realtvop.aonsoku`) is the Jetpack
    Compose / Material 3 Expressive UI.
  - `native/sdk-kotlin` (`:sdk-kotlin`) builds QuickJS-ng and packages the
    generated RPC bindings and core bundle.

## Services (:core)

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

## App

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

## App module layout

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

## Tests and smoke journeys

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

## AudioService additions

`AudioService` additions made for the native UI (all executed by
`PlaybackService`): `PlayRadio` (internet radio as a queue-less live stream;
`AudioPlaybackSnapshot.radioId` marks it), `ClearPlayback`, `PlayUserQueueAt`
and `ReorderUserQueue`, `setLikeActive`, `getSleepTimerMode`, and
`setReplayGain` (`ReplayGainCalculator` turns the song's stored ReplayGain
tags into a player volume). Queue snapshots are now also published when the
context queue, repeat mode, or shuffle flag changes, and an ExoPlayer failure
is reported as `AudioEvent.Error` with state `failed`.


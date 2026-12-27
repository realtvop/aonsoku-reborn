# Android native app

Kotlin + Jetpack Compose app under android/. It does not use Capacitor, a WebView, or the web bundle. See also docs/android-native-services.md and docs/android-native-parity.md.

## Modules

- **Android (native)**: `android/` is a standalone Gradle project (Kotlin DSL,
  version catalog in `android/gradle/libs.versions.toml`, AGP 9 with built-in
  Kotlin) with three modules. It does not use Capacitor, a WebView, or the web
  bundle. The app itself is described below.
  - `android/core` (`:core`, namespace `github.realtvop.aonsoku.plugins`) holds
    the long-lived native services: authentication, preferences, library/Room,
    the Media3 playback service (radio and system media), the legacy audio
    cache, and the core host adapters. Queue, scrobbling, downloads and the
    coordination socket run in the shared core.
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
  (`github.realtvop.aonsoku.plugins.data.LibraryService`) is the Room adapter
  for lyrics rows, the cover/avatar image cache and its index, and the legacy
  library tables. Those tables (`artist`, `album`, `song`, `playlist`,
  `playlistDetail`, `genre`, `syncState`) are never read or written by the app
  any more: the entities stay so that an existing `aonsoku_library.db` (schema
  version 1) opens unchanged, `HostSqlAdapter.stageLegacyLibrary` can import
  it into the core once, and sign-out can empty it. Their DAOs only have
  `deleteAll`. Compose library queries and sync use the core client in
  `AppGraph`.
- `PlaybackService` is the single Media3 service and foreground notification.
  It implements the small typed `AudioService` contract in
  `audio/AudioService.kt`: a `playbackState` `StateFlow`, an `events`
  `SharedFlow`, and commands for radio (`PlayRadio`, `Play`, `Pause`,
  `TogglePlayPause`, `Stop`, `ClearPlayback`), the system volume and the sleep
  timer while radio plays. Radio is the only thing it plays itself, with its
  own ExoPlayer. Songs, the queue, shuffle, ReplayGain, scrobbling, handoff,
  remote projection and playback persistence belong to the core: the core's
  audio-player and system-media host adapters (`HostAudioPlayerAdapter`,
  `HostSystemMediaAdapter`) put what the core plays, or what a controlled device
  plays, into the same session through `showCoreMedia` and `CoreSessionPlayer`.
  Notification and session actions that the service cannot complete (like,
  shuffle, next/previous for radio) become `AudioEvent.RemoteCommand`s for
  `PlayerController`. The media session reports local buffering as Media3's
  `STATE_BUFFERING` with Pause, and the notification it builds itself follows
  the same intent (`Util.shouldShowPlayButton`): it keeps Pause while the
  player waits for audio, and its button pauses then. From Android 13 the
  system draws the notification's and the lock screen's media controls from
  the session instead and shows its own loading spinner for
  `STATE_BUFFERING`, which is kept as the platform's own look. The playback
  snapshot carries that intent as `playWhenReady` beside ExoPlayer's
  `isPlaying`.
- The core's ExoPlayer reads streamed songs through `plugins/core/StreamCache`,
  a Media3 `SimpleCache` of 256 MB in `cacheDir/StreamCache` keyed by a hash
  of the stream URL without `t`, `s` and `p`. A loop, a replay or a seek back
  reads the bytes already fetched instead of asking the server again. When a
  song has played to its end the core keeps it (an LRU fill), and
  `HostHttpAdapter` copies that fill from `StreamCache.openKept`, fetching only
  the ranges the player never read; with nothing kept it downloads as usual.
  So `OfflineManager` lets the fill run on metered connections
  (`allowMeteredStreamFill`). Companion previews and local files skip it. Clearing the LRU pool or
  all storage, and erasing the account, empty it; the storage page does not
  list it.
- The old native song engine is gone (`NativeQueueEngine`, shuffle engine,
  native scrobble buffer and submitter, persisted engine state, native source
  resolver). The one thing left of it is the reader of the saved `queue_state`
  (`PlaybackPersistState.fromJson`), which `PlayerController` hands to the
  core's `importLegacyQueue` once on the first restore. `QueuePlanner` keeps
  only pure arithmetic needed before an RPC: a shuffled start index that avoids
  recent starts, the replacement-confirmation predicate and removal of one
  context song; the core owns the queue, its shuffle order and history.
  `QueuePlanner.shuffleSkipApplies` ports the core rule (album never,
  playlist only with `shuffleSkipInPlaylists`, anything else including
  Favorite Songs always): when it applies, the local and remote shuffled start
  index is picked among songs that are not marked, and the shuffled "play
  next" of the replacement confirmation leaves the marked songs out, unless
  every song is marked.
- The legacy audio cache (`audio/AudioCacheService`, `AppServices.audioCache`)
  no longer downloads anything. The Offline domain of the core downloads and
  keeps audio; the service only keeps what the earlier Android versions
  already stored: the files in the legacy cache directories, their `cacheMeta`
  index rows of type `audio` (source `explicit`, `smart` or `lru`), notes of
  downloaded albums and playlists, and `pending-downloads.json`. Those files
  stay playable through `HostAudioPlayerAdapter.legacyPlaybackFile`, are listed
  by `OfflineManager`, can be removed one by one or by pool, and go with the
  account (`clearAll`, guarded by the legacy owner
  admission). On start `initializeLegacy` returns the downloads the user still
  owed so `OfflineManager` can queue them in the core, then
  `finishLegacyPending` forgets them. `initializeLegacy` also deletes the `lru`
  files: the core keeps its own audio cache, and the whole LRU quota is its
  budget. The core cannot import these files, so
  the service stays as long as such files can exist.
- Android keeps only the encrypted signing credentials in
  `bridge/AuthenticationService`: the Session domain of the core signs in and
  talks to the server, while the host needs the stored credentials to sign
  stream, cover-art and avatar URLs, which never cross the core contract
  (`SubsonicAuthBuilder`, `ImageCacheManager`, `HostHttpAdapter`). There is no
  native Subsonic request code left.
- Android preferences are owned by the application-scoped
  `preferences/PreferencesService`, which wraps `NativePreferencesStore` and
  preserves the `pref.` keys, queue-state key, play-history codec, and existing
  serialization. It exposes a shared change flow.
- Android `AppServices` owns the process bridge, authentication, preferences,
  library assets, and legacy audio cache. `PlaybackService` registers its
  `AudioService` for radio and foreground media surfaces. The app's
  `CoordinationManager` watches its account's core socket and dispatches
  remote commands and handoffs through the playback RPCs. The pre-core
  coordination runtime is gone: `LegacyCoordinationRegistration` only reads
  the saved registration (`aonsoku_coordination` preferences and the
  Keystore-wrapped tokens) once for the import in `AppGraph`, and erases it
  when the import is done or the account is forgotten.
- Service boundaries and binding/lifecycle rules are documented in
  `docs/android-native-services.md`.
  Android sign-out awaits playback clearing, deletes scrobbles the old engine
  had not submitted (`LegacyPlaybackFiles`), drops listening history, and
  clears remembered song metadata before credentials can change.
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
  composables through `LocalAppGraph`. The splash screen waits only for
  what the device has at hand, as on iOS: settings, the account of the
  native credential mirror (`SessionManager.restoreLocal`, skipped while a
  sign-out or an unreadable core session is pending), the Home mirror
  (`HomeCache.prime` never calls the core) and the player's display
  snapshot. The core starts behind the first frame: `SessionManager.restore`
  admits that account or signs out, which fades to sign-in. Until then
  `accountClient()` and Home's loads wait in `awaitAdmission`, while
  `credentials`, `accountRevision()` and `onForeground` still mean the
  admitted account only.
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
  favorites and playlist writes. Creating a playlist always sends its comment
  and visibility (quick-create: private) in a follow-up update; once the server
  created it, the playlist counts as created even if that update fails, and a
  server that answers without the playlist has it looked up by name after a
  refresh. Removing songs carries the song ID seen at each index; the
  repository refreshes the playlist first and removes nothing when an index
  no longer holds that song (the page reloads the fresh copy and says
  `playlist.form.changed`). Signed Subsonic RPCs handle server browsing,
  search, ratings and radio. Details show a local copy first where available,
  then refresh online. Server-ordered album lists prefer the server online.
  Search uses the server until the first sync completes or when local search
  is empty. `FAVORITES_PLAYLIST_ID` is `__aonsoku_favorites__` across clients.
  Playback keeps the localized source name and leaves the source ID null, so
  remote playback uses `play_at_index` and Handoff carries the context queue.
  Album info, artist info, top songs and the server version (about dialog)
  come from the core's Subsonic RPCs; `data/api` only keeps `ApiException`
  and the lenient `SubsonicJson` for stored media models. `NetworkMonitor` uses the core's authenticated
  ping: after a request failed at the transport level, when the network
  changes, and every 15 seconds while the server cannot be reached and the app
  is on screen. `LibrarySyncCoordinator` applies metered policy and the throttled
  foreground incremental sync.
- `data/image/`: artwork is loaded by Coil through `CoverArtFetcher`, which
  resolves `CoverArt`/`AvatarArt` models to files in the native image cache
  (`ArtworkStore` → `LibraryService.resolveCoverImage`/`downloadCoverImage`,
  one 700px copy per cover id, bounded parallel downloads). The loader is
  configured in one place, `artworkImageLoader`, used by `AonsokuApplication`. Screens use `CoverImage`; never build authenticated
  image URLs in UI code. Song covers go through
  `AppSettings.usesAlbumCover(albumId, trackCoverAlbumIds)`; the set is
  `AppGraph.trackCovers` (`data/AlbumTrackCovers.kt`), a mirror of the
  core's `watchAlbumTrackCovers` for the session, toggled from the album
  menu. Queued songs bake the decision into `QueueSong.coverArtId`, and
  offline cover downloads include the track covers of those albums.
- Skip when shuffling: `AppGraph.shuffleExclusions`
  (`data/ShuffleExclusions.kt`) mirrors the core's `watchShuffleExclusions`
  (marked song and album ids) for the session the same way and writes with
  `setShuffleExclusions`, reloading on failure. The song menu and the
  current-song menu (never for Companion previews) and the album menu have a
  "Skip when shuffling" check item; a song of a marked album shows it checked
  and disabled. The per-device `AppSettings.shuffleSkipInPlaylists` (Audio
  settings, off by default) lets playlist shuffles skip too. `PlayerController`
  pushes both sets and the setting to `Queue.setShuffleSkip` whenever they
  change and after every session start (each account queue starts with
  nothing skipped); the core leaves the marked songs out at each shuffle.
- Play history: `AppGraph.playHistory` (`data/PlayHistory.kt`) mirrors the
  core's `watchHistory` for the session. Every edit shows at once and goes to
  the core in order; what the core reports shows when none is on its way.
  `startSession` first hands over what older versions kept in the preferences
  (`Coordination.importHistory`) and clears it there. The limit is the
  account's: `playHistoryMaxSize` follows it both ways. Erasing the account
  here never clears the history of its other devices; only Clear does.
- `data/lyrics/`: `LyricsRepository` (`AppGraph.lyrics`) resolves lyrics through
  the packaged core. OpenSubsonic structured lyrics
  (`getLyricsBySongId`) come from the Room `lyrics` table or the server and
  are written back to Room, so a song keeps them offline once they were
  shown. Lyrics as text come from the sources in the order of
  `LyricsSettings.sourcePriority`: the music server (`getLyrics`), LRCLIB
  (off when `lrcLibEnabled` is false, single artist for
  LMS), and a custom lyrics server (JSON entries or plain text, optional
  `Authorization` value); the core's Lyrics domain makes those requests, the
  app has no LRCLIB or custom-server HTTP code. `CoreLyricsHostAdapter` keeps cacheable answers in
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
  likes, and the Android listening-history display. Going to the background
  saves `player.display.v1` (the account key, the current song without its
  stream URL, position, shuffle, repeat and source; never radio or a
  Companion preview), which `restoreDisplay` shows paused before the core
  starts; commands sent to it run once the core playback has started, and
  account shutdown deletes it. While the server cannot be reached
  (`NetworkMonitor.isOnline`), `isSongAvailable` holds only for songs in
  `OfflineManager.cached`, Companion previews and a controlled device's queue:
  song rows dim the others (`rememberSongAvailable`) and refuse them with a
  toast (`refuseUnavailable`), and a list starts at its first kept song.
  The controller tells the core with `Playback.setServerReachable`, with the IDs
  of the legacy audio files, and takes over `PlaybackState.serverReachable`;
  the core does the skipping, which the controller announces when
  `offlineSkips` grows. It also projects the
  remote device into those same flows while preserving this device's state
  in `local`.
- `ui/`: `AonsokuApp` is the root composable (theme, strings, session gate,
  toasts). Toasts (`Toaster` / `ToastHost`) show at the top of the screen like
  the web app's, a newer one replaces the one on screen, and a tap dismisses
  one. `ui/shell/MainShell` hosts the type-safe Navigation Compose graph
  (`ui/navigation/Routes.kt`) with one back stack per top-level tab and the
  floating navigation bar (`FloatingNavBar`: Home/Library pill, with Discover
  between them while a Companion Server is configured, plus a detached
  Search button), with the floating `ui/player/MiniPlayer` above it once
  something is loaded. Scrolling pages add `LocalFloatingBarsPadding` to
  their content padding.
- `FloatingBars` places the mini player, `FloatingNavBar` and Search. On
  screens under 600 dp with something loaded, scrolling a page down joins them
  in one row: a button for the current tab (tapping it brings the bars back),
  the player without its next button, and Search. Scrolling up, pulling at the
  top or any navigation expands them. `FloatingBarsState.scroll` hears this
  through nested scrolling around `PageHost`, so pages do nothing for it. One
  spring moves the bars sideways and another moves the player down, so that
  they pass around each other. `LocalFloatingBarsPadding` stays the expanded
  height.
- Pages are shown by `ui/navigation/PageHost.kt`, not by a `NavHost`, over the
  back stack of its own `PageNavigator` (register pages with `page<Route>`). It
  keeps the page below the current one composed but undrawn, so that going
  back reveals a finished page from the first frame. That page's lifecycle is
  only `CREATED`: anything that moves or asks for the focus by itself must
  wait for `STARTED` or `RESUMED` (the Home carousel, `NowPlayingBars`, the
  search field).
- Page motion is decided in one place, by how a page comes up and never per
  page. `PageStage` starts a `PageMotion` in the same call that changes the back
  stack, so navigate through `AppNavigator` (`open`, `back`, `selectTab`), never
  the controller. One motion can be turned around or taken over by a gesture
  at any time and continues from where it is, with its speed.
  - `SlideMotion` is Android's own animation between activities, with the
    values of `CrossActivityBackAnimation` in AOSP: a back gesture shrinks the
    page into a card over the dimmed page behind; letting go slides it away.
    Opening a page and the back button use the same positions.
  - `ZoomMotion` (`PageZoom.kt`) takes album and playlist pages out of the
    tapped artwork and back into it, as on iOS. A card names its page
    (`MediaCard(opens = ...)`, or `rememberZoomSource` + `Modifier.zoomSource` +
    `AppNavigator.openFrom`) and hands over its loaded artwork
    (`onCover = { zoom?.cover = it }`); the cover in `DetailHeader` is the
    `zoomDestination`. A single cover is drawn all the way between the two while
    the page's content fades and the artwork itself is hidden. When the cover
    has scrolled away, the artwork fades in over the page; a playlist's icon
    tile has no artwork, so its page fades out; when the card is no longer on
    screen the page slides instead. While the page loads, `DetailLoading` shows
    the tapped artwork where the header will have it. Menus, links and restored
    back stacks open pages without the zoom.
  - Switching tabs has no motion, nor does the back button between two tabs'
    roots.
- `ui/player/`: tapping `MiniPlayer` or pulling it up opens
  `FullscreenPlayer`, which `MainShell` draws over the pages and the floating
  bars. It follows a downward drag and a predictive back gesture, and closes
  on back (from another tab, back first returns to Playing, except on a
  tablet's two columns) or on a tap on
  the handle at its top, which has no close button beside it. While it is
  open the content below is removed from the semantics tree. `PlayerMotion`
  is the single source of the movement between the two: one surface grows out of the mini player and shrinks back into it
  (corners, color and size on one expressive spring), the contents fade into
  each other on it, and one cover, kept loaded in full size by
  `PlayerCoverEffect`, flies between their places. While a finger holds the
  open player it only moves down; letting go sends it on with the finger's
  speed, and it can be caught again on the way. A tab that shows the current
  song's cover marks it with `Modifier.playerCoverSlot` and hides it with
  `hiddenInFlight`; without a cover on screen the contents only fade. While it
  moves, `MiniPlayer` draws nothing itself but records its content for the
  surface. Without a mini player (nothing loaded any more, keyboard open) the
  player slides from below the screen instead.
  A sideways swipe changes the song as on iOS (`TrackSwipe.kt`): on the whole
  mini player, and in the full player on Playing and, where two columns show
  one cover for all tabs, on that cover and the song's name. Only the name
  moves (`TrackPager`, with the names of the neighbors beside it); the cover
  and the controls stay. Dragged left it plays `PlayerState.nextSong`, right
  the context song at `previousContextIndex`, never `Playback.previous`, which
  starts a song over after a few seconds; with no song there it gives way
  only a little. `TrackSwipeState` keeps the names as they were when the swipe
  began until the screen has the new song, and then puts them back without the
  usual fade (`landings`). A drag the system's back gesture takes over changes
  nothing.
  `PlayerTabMotion` moves between the tabs, driven by one seekable transition,
  so that a back gesture previews it. The same cover flies between the large
  artwork and the current song's row. The parts of a tab move by themselves:
  mark them with `tabBody` (rises over Playing, slides sideways among the
  other tabs in the order of their buttons; rows pass a `step` to follow each
  other), `tabSongRow` and the like.
  `PlayerPages` (`PlayerFooter.kt`) lays the tabs out above one shared footer
  with `PlaybackControls` and the buttons for lyrics, devices and queue, so
  the footer stays in place between them. As on iOS only the lyrics hide it,
  and not in a tablet's two columns, through `PlayerFooterState`: a pan up of at
  least 450dp/s, or once by itself when the lyrics move on with the song. A
  fast pan down, a tap, another song, another tab or a back gesture show it
  again. Lyrics at their top (unless the footer was hidden when the touch
  began) and the current song's row resting at the top of the queue pull the
  player down. Windows lower than 480dp drop the volume bar, and all controls
  on the queue, which then has its own shuffle and repeat buttons.
  Phones are locked upright by `MainActivity` except while the full-screen
  player covers the pages (`PlayerSheetLink.coversPages`: from when it has
  opened until it is the mini player again); tablets always turn.
  Landscape windows at least 600dp wide get two columns instead.
  On one lower than 480dp, a phone on its side, `CoverBesidePlayer` follows
  Apple Music: the cover stays on the left at the height of the screen and
  the tabs change beside it. The lyrics and the queue take the place of the
  controls, the lyrics hide the tab buttons like on an upright screen, and
  the song's name (`MovingSongLine`) moves between the middle and the top.
  A higher window, a tablet, has `ColumnsPlayer`, laid out by
  `PlayerColumns.kt`: the playback column moves from the middle to the left
  half when the lyrics or the queue open in the right one, on the seekable
  tab transition (`PlayerTabMotion.away`). The controls stay on every tab,
  `LyricsView` and `QueueView` leave the song out (`songRow = null`; the
  queue then rests at an 8dp spacer below its history), and back closes the
  player at once, so the panel is still open the next time.
  In both there is one cover for all tabs, which `PlayerMotion` finds in
  Playing's slot, without `tabs`. They are laid out over the whole window:
  `contentSides` keeps only the cover, texts and buttons clear of a camera
  or navigation bar at the sides. The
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
  (`PlayerPalette.kt`: the backdrop mixes the cover's average color into the
  theme background by a fixed amount, and `PlayerPalette` picks content
  colors that contrast with it; composables inside read `LocalPlayerPalette` instead of the theme's
  on-colors), and it reports through `LocalSystemBarsOverride` whether the
  system bar icons must be light or dark. `PlayingView` has the
  album name, the artwork (smaller while paused) and the song line;
  `PlayerControls.kt` has the seek bar, the transport buttons, whose pressed
  one widens at the expense of its neighbors and which get lower from play to
  skip to shuffle and repeat, and the volume bar. Both bars
  are a `PlayerSlider`: no thumb, a drag moves the value from where it was
  instead of jumping to the finger, a fling coasts, and the volume bar
  stretches past its ends.
  `rememberPlayerLyrics` loads the lyrics of the current song while the
  player is open and reloads them when a lyric setting, the choice for the
  song, or the reachability of the server changes. `LyricsView` shows
  synced lyrics that follow a frame clock interpolated between the service's
  position reports (active line lit and resting near the top, others dimmed
  and, on Android 12+, blurred; a tap seeks; scrolling by hand pauses
  following for a few seconds; a long pause, a late
  first line included, shows dots filling up) or plain lyrics;
  `LyricsSettingsSheet` (`Overlay.LyricsSettings`) has the choices for the
  current song (lyrics off, offset, custom-server search and entries); the
  song's menu opens it, and so does the lyrics tab when it has no lyrics.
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
    `favorites.playlistTitle`. A playlist is editable when it is not Favorite
    Songs and the user owns it or it has no owner (`Playlist.isEditableBy`,
    the same rule as Apple): only those get Edit, Delete and "remove from
    playlist", and only those are listed by the add-to-playlist sheet.
    `FavoritesRoute` redirects restored navigation stacks to the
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
  - A playlist's song order is edited in its Edit form
    (`Overlay.PlaylistForm`, `ui/overlays/PlaylistDialogs.kt`); there is no
    separate menu item or page. For a playlist the user may change (not
    Favorite Songs; theirs or without an owner) with at least two songs
    (`canEditOrder`), the edit form is a large modal sheet (85% of the
    height, so the toasts at the top stay visible) whose one lazy column
    holds the name, comment and public fields and then the songs. They load
    from the server when the form opens (`PlaylistOrderState` in
    `ui/overlays/PlaylistOrderList.kt`) and are dragged by their handles with
    `ui/components/Reorder.kt` (rows keyed by loaded position + id; "Move
    up"/"Move down" for screen readers). Creating a playlist, and editing
    any other, stays an alert dialog. While the songs load, or when they
    could not, Save sends only the fields.
  - Save goes through `LibraryActions.editPlaylist`: the fields first (a
    retry does not send them again unless they changed since they were
    saved), then, only when the order differs from the loaded one, the whole
    order once through the core's `Library.reorderPlaylist`. One toast tells
    the outcome: `playlist.form.edit.toast.success` closes the form;
    `playlist.form.edit.toast.error` (fields), `playlist.form.changed` (the
    playlist changed elsewhere: the core writes nothing and the songs
    reload) and `playlist.reorder.toast.error` (any other order failure)
    keep it open. Pages reload on `LibraryChange.Playlists`.
- `ui/settings/`: `SettingsScreen` shows the grouped settings categories, or the
  page `SettingsRoute.page` names (`SettingsCategory`: general, appearance,
  audio, lyrics, server, storage, cross-device, and companion in its own
  group, aligned with the macOS hierarchy; General also pushes `"language"` and legacy route IDs redirect;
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
  lyrics and cover along). A downloaded playlist downloads the songs added to
  it later (`followPlaylistAdditions`); deleting it drops its download note
  (`forgetPlaylistDownload`). Downloads do not record which collection asked
  for them, so songs removed from a downloaded playlist, or left by a deleted
  one, stay as the user's downloads. Smart downloads cover favorite songs,
  playlists, albums, and artists. The rules run when settings, favorites, the library,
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
  playlist and radio edits with their toasts (a downloaded playlist follows
  its edits through `OfflineManager`), and pinning to the home page.
  Starring is optimistic (`LibraryRepository.setStarred` keeps an override
  until the server answers).
- `ui/overlays/`: context menus, forms, and confirmations are not owned by
  the page that opens them. A page calls
  `LocalOverlays.current.show(Overlay.X(...))`; `OverlayHost` in `MainShell`
  renders the one current `Overlay` (song/album/artist/playlist/radio menus
  as modal bottom sheets built with `ui/components/ActionSheet.kt`, add to
  playlist, playlist and radio forms, delete confirmations, song info, the
  zoomable `ArtworkViewer`, and the player's sheets in `PlayerMenus.kt`:
  current-song menu and sleep timer). Add new menus as
  `Overlay` subtypes rather than page-local sheet state. What comes up from
  below goes back down: build sheets with `AppBottomSheet`
  (`ui/components/Sheets.kt`), which a predictive back gesture pulls down,
  not with `ModalBottomSheet`, which shrinks. The full-screen player does
  the same. An `ActionSheet`
  item runs after the sheet has closed, so resolve what it acts on (a queue
  index, for example) at that moment rather than when the sheet opened.

## Companion Server

Discover (search, Explore, See all, provider pages, stations and previews)
and Add to Library; no runs, workflow form, files or admin pages.
`data/companion/` mirrors the iOS store.

- `CompanionRepository` (`AppGraph.companion`) calls the core's
  `Companion.*` RPCs. The connection belongs to the device (the core's
  secure storage): it survives sign-out and account switches, and `reset`
  only drops loaded data. Address, `CompanionStatus` and capabilities are
  `StateFlow`s; Explore (kept 15 minutes, `refresh` also skips the server's
  cache) and stations are `CompanionLoad`s; search, `feed`, `item` and
  `stationNext` are suspending calls. A `generation` counter drops answers
  for an old connection. `CompanionFailure` maps error codes to the web's
  `companion.*` strings.
- Artwork paths become URLs only when they load: `{ url, token }` comes from
  `CoreRuntimeBridge.readCompanionConnection` (Companion keys only),
  `?token=` goes on the server's own origin only, and the bytes stay in
  memory keyed by the path. `CoverImage` loads `companionCoverArt(path)`
  through `ArtworkStore.preview`, `PlaybackService` through
  `AppServices.companionPreviewArtwork`; `ImageCacheManager` refuses
  preview IDs.
- `CompanionLibrary` (`AppGraph.companionLibrary`, one
  `CompanionLibraryState` flow) adds source items to the library
  (`Companion.acquire`, retry and cancel) and reads the acquisitions every
  two seconds only while one is under way. On arrival it runs an incremental
  sync (`LibrarySyncCoordinator.syncArrivals()`, once more after a sync
  already under way), lets Explore load again and raises `arrivals`, on
  which the open provider page reloads. It also looks up the library's own
  copies of results with a `librarySongId`; `song(result)` is that copy or
  the preview, and `list(results, title)` the queue a page plays. While the
  server has files whose songs it cannot find, it calls
  `Companion.findAddedSongs` at once and every five minutes.
  `CompanionAddButton` and `CompanionAddAction` (`CompanionAdd.kt`) show
  one state: a plus, the progress (a press stops it), a check, a warning
  (it needs a review, which has no page here, so a press says so), a retry.
  Where the server cannot add, the plus is dimmed and a press says why.
  The player's `LikeButton` is this button for a source's song, and the
  heart of the library's own copy (`librarySong(item)`) once it arrived.
- Previews are queue songs of the core's scheme (`CompanionPreviewIds` in
  `:core`, `CompanionPreviewSong`, `Song.isCompanionPreview`).
  `PlayerController.playCompanionPreviews` replaces the queue with a list
  that may mix previews and library songs, optionally shuffled, through the
  standard confirmation, and toggles the current song. A list or a queued
  song that is a preview ends remote control first. `appendCompanionPreviews` extends a
  station. Their lyrics load like any song's (the core leaves out the lookup
  by ID). Their album and artist IDs lead to the source's pages
  (`CompanionPreviewIds.itemPage`, which `AppNavigator.open` follows) and are
  never covers. They stay on the device, except that a source's song enters
  the account's play history (`AppGraph.playHistory`;
  `AppGraph.keepCopiesInHistory` puts the library's copy in its place once
  there is one). There is no like, playlist,
  download, legacy cache or info (the queue menu keeps Play next, Play last
  and Remove, the player's menu the sleep timer and lyrics, both with Add to
  Library and `SourceLinkActions`: artist, album and web page), and
  `CoordinationManager` withdraws the snapshot while the queue holds one
  (`holdsCompanionPreview`), refusing remote commands and handoffs.
- `CompanionStationPlayer` (`AppGraph.companionStation`) starts a station
  with `playCompanionPreviews`, fetches the next page with history and
  `skip` feedback (left before 30 s or half its length) when three or fewer
  of its songs are left, stops refilling after two empty pages, and ends
  when anything else plays or the account changes.
- Screens are in `ui/companion/`. `TopLevelTab.Discover` (`DiscoverRoute`)
  shows in the floating bar only while a server is configured; when the
  server is removed, `AppNavigator.closeTab` drops its back stack and goes
  Home. `DiscoverScreen` is the web's Explore: the search field (submitted
  with the keyboard's search key; the type and provider chips of a search
  show only while it has text) over the landing: one tab at a time (For You,
  New Releases, Stations) with each provider's part together, or one
  provider's alone (`ExploreTabs.kt`, the rules of the core's
  `companion/explore.ts`; the last choice is `AppSettings.discover`), six
  sections each until See more (`companionSection`: a shelf as a
  `LazyRow` of tiles, artists round, a grid as rows of tiles, a list or
  chart as rows, charts numbered, See all when the section has `more`), with pull to refresh; `CompanionUnavailable`
  covers "not configured", "checking" and "unreachable or unauthorized".
  `CompanionFeedRoute` (See all) appends each page's items to the sections
  with the same id; `CompanionItemRoute` is an ordinary detail page
  (`DetailPage`, `DetailHeader` with the source's icon on the cover,
  Shuffle, Play and Add to Library in `DetailActions`); its first track
  list is `SongRow`s, dimmed when a song cannot play yet. Result rows are
  laid out like `SongRow` (two lines, the
  playing song marked on its cover, Add to Library, a menu button). A tap opens
  a result's page when its provider has one, otherwise plays its page's
  `CompanionPreviewList` from it; the menu button or holding it opens
  `Overlay.CompanionResultMenu` (Play next and last, Add to Library, go to
  artist and album, the source link), or the song menu for a song the library has. Page loads
  go through `companionResult`, which treats an answer dropped for an old
  connection as no answer.
- `CompanionPreviewButton` (on tiles) plays its page's `CompanionPreviewList`
  and shows the main player's state (`PlayerState.playbackOf`). `CompanionPreviewBadge`
  (`CompanionSourceBadge` for a result, on rows, tiles and detail headers)
  marks a preview's cover in song rows, the mini player, the full player's artwork, the
  queue header (`CurrentSongRow`) and queue rows: its source's icon in a
  circle, a fifth of the cover's width kept within 14–36 dp, or the Discover
  icon when the source is unknown or has none (`companion-server.md` §9).
- Settings → Companion Server (`CompanionSettings`, `SettingsRoute("companion")`)
  edits the address and token (the token is never kept in saved state; an
  empty one keeps the saved token), with Connect, the status, Test, and
  Disconnect behind `Overlay.CompanionDisconnect`, which stops a station
  first.

## Tests

Android tests (`android/app/src/test`, `android/core/src/test`) are plain JVM
unit tests of stable logic only: queue planning arithmetic, lyrics parsing,
translations, Subsonic URL signing, cache file naming and the
`NativeServiceBoundaryTest` rule. Screens, view models and
service wiring change too often to be worth pinning; check them on a device.

## AudioService contract

`AudioService` is what the app needs from the Media3 service, all executed by
`PlaybackService`: `PlayRadio` (internet radio as a queue-less live stream;
`AudioPlaybackSnapshot.radioId` marks it), `Play`, `Pause`, `TogglePlayPause`,
`Stop`, `ClearPlayback`, `SetVolume`, the sleep timer commands,
`setLikeActive`, `getSleepTimerMode` and the system volume. Song commands in
`AudioCommand` (`SetContextQueue`, `PlayAtIndex`, user-queue edits and so on)
are the app's own vocabulary for `PlayerController`; `CorePlayback` turns them
into Queue and Playback RPCs and the service rejects them. An ExoPlayer failure
is reported as `AudioEvent.Error` with state `failed`.

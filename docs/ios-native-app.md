# Native iOS app

The iOS app is a SwiftUI application built for iOS 16 and later, with
Liquid Glass on iOS 26. It
replaces the Capacitor/WebView host that previously wrapped the web UI. Android
and Electron keep using the shared TypeScript app; iOS shares no runtime code
with them, only the server protocols (Subsonic/OpenSubsonic, coordination
`/v1/*` + WebSocket protocol version 1) and the translation files.

Interaction stays native: tab bar with a search tab, a mini player in the tab
bar accessory (a floating player bar on iPad), a vertically sliding Now
Playing screen, Liquid Glass bars and
controls, swipe actions, and context menus on every song, album, artist, and
playlist. The visual language follows the web app instead, so Aonsoku looks
the same on every platform (see [Design language](#design-language)).

## Design language

- **Colors**: every theme, the default light and dark ones included, paints
  the web palette from `src/themes.css` (`DesignSystem/Theme.swift`). Pages
  use the web body color `--background-foreground` (`ThemePalette.page`),
  bars and cards use `--background`, hairlines `--border`, secondary text
  `--muted-foreground`, and the accent is `--primary`. `ThemeColor` exposes
  these as shape styles; `ThemedForm`/`ThemedList` give grouped settings
  pages raised rows in the theme's colors.
- **Type**: Poppins, the web typeface, is bundled for headings only
  (`DesignSystem/Typography.swift`): navigation bar titles, page, section and
  card titles, scaled with Dynamic Type. Home and Library put their title,
  at large-title size, at the leading edge of the navigation bar on the
  avatar's row, like the web's root headers, and keep it there when content
  scrolls under the bar (the system's inline-large mode would move it to the
  middle); pages pushed on top set their own title mode. Glyphs Poppins
  lacks, such as CJK, cascade to the system fonts for the preferred
  languages at the same weight. Body text, rows and controls keep the
  system font. Regular-width iPad follows the title visibility rules in
  [Navigation and screens](#navigation-and-screens).
- **Components**: shelves of three tiles with linked titles and adjacent
  vertically centered disclosure chevrons, two-column
  grids, compact song rows (about the web's 56pt), which have separators on iOS
  alone and the artist and the album in columns where a page is wide enough,
  with the web's bouncing equalizer for the current song, icon tiles on library and settings rows, bordered
  cards (`cardSurface`) and small uppercase captions for search results and
  the device overview.
- **Detail headers**: album, playlist and artist pages share `DetailHeader`,
  the web image header: the cover (round for artists) over a band of the
  cover's RMS average color, limited to 40% saturation and to at most 30%
  lightness in dark mode or at least 60% in light mode, washed with the theme
  background, which reaches under the navigation bar and fades into the page.
  Header text is white in dark mode and black in light mode, and the bar
  follows the same scheme while the header is visible. Below it, a long Play
  capsule on Liquid Glass sits between bare
  Shuffle and heart (or download) symbols.
- The mini player and Now Playing keep their own presentation. Now
  Playing shares only the type and the web's like color: the song title and
  queue section titles are set in Poppins, and the heart turns red and
  filled while the song is a favorite.

## Platform

| Item | Value |
| --- | --- |
| Minimum OS | iOS 16.0 (iPhone and iPad) |
| `AonsokuKit` also builds for | macOS 15.0 (`swift test` on the host), as the library of the `AonsokuMac` app target |
| macOS app | Target and scheme `AonsokuMac` in the same project, macOS 15.0, sandboxed. The iPad's layout over the shared screens; see "macOS app target" |
| Toolchain | Xcode 26, Swift 6.2 compiler, Swift 5 language mode |
| Player sliders | [SliderControl](https://github.com/realtvop/slidercontrol), pinned to a revision in the app target |
| Bundle identifier | `github.realtvop.aonsoku` (unchanged, so upgrades keep data) |
| Background modes | `audio`, `fetch` (BGTask `github.realtvop.aonsoku.sync.refresh`) |

## Layout

```text
ios/
  Aonsoku.xcodeproj      App project. Uses synchronized folders, so adding a
                         Swift file under ios/Aonsoku needs no project edit.
  Aonsoku/               App target: views, navigation, composition root.
    App/                 @main app, AppDelegate, root and tab views.
      PadTabBarController.swift  UIKit tab bar and sidebar on iOS 26+ iPad.
    DesignSystem/        Router, theme and typography, artwork, rows,
                         shelves, surfaces, detail chrome, marquee, toasts,
                         formatters.
      PadNavigationChrome.swift  iPad title visibility and status bar blur.
    Features/<Area>/     One folder per screen family: Account, Album,
                         Artist, Devices, Home, Library, Login, Menus,
                         Player (mini player, Now Playing, lyrics, queue),
                         Playlist, Search, Settings, Song.
    Resources/           Asset catalog, Info.plist, Poppins headings.
  native-locales/        Strings only the native app uses, under `native.*`.
  AonsokuKit/            Swift package. All logic and observable state.
    Sources/AonsokuKit/  Services, API client, stores (see below).
      Platform/          The iOS/macOS seams (see "Platform abstractions").
    Tests/AonsokuKitTests/
```

The translation JSON files in `src/i18n/locales/` are bundled into the app as
a folder reference; they stay the single source of translations for every
platform. `ios/native-locales/<language>.json` overlays the few strings that
exist only in the native app. `node scripts/check-ios-strings.mjs` checks that
every key the Swift sources use exists in English.

## Ownership boundary

`AonsokuKit` owns every piece of logic and state: networking, persistence,
playback, sync, caching, lyrics, coordination, settings, and the
`@MainActor @Perceptible` stores the UI binds to. It has no UIKit views except
the shake-to-open native debug controller (compiled only where UIKit exists),
and it never imports Capacitor.

The app target owns presentation only: views, navigation, animation,
haptics, and presentation state (selected tab, sheet routing, scroll
positions, list filters). A view calls the store for product behavior and
renders its state. The album and song lists persist their presentation-only
order through the shared `PreferencesService`; they do not perform library,
network, playback, or coordination work directly.

Long-lived services are created once by `AppServices` and stores by
`AppModel` (the composition root), which the app injects into the SwiftUI
environment. The app renders a lightweight branded launch view before creating
the service graph off the main actor, so database migration and service
construction never leave the first frame blank.

`AppModel` records the library owner as the normalized primary server URL and
username. Signing out clears observable account state but keeps the offline
library for the same account. Before a different account activates, it cancels
old work and removes server metadata, playback/history rows, audio and artwork
caches, pins, lyrics selections and the prior coordination registration so
process-wide services cannot expose the previous account's content. Signing
back into the same account resumes its preserved coordination registration.

That removal never happens without the user's say-so. When a sign-in or a
launch restore finds a library recorded for another username, for the same
username at another server address, or with no recorded owner, `AppModel`
holds a pending `AccountSwitchRequest` instead of activating. `RootView` keeps
the sign-in screen up and `AccountSwitchAlert` asks the user to erase the old
library, keep it (offered only when it may be the same account, as after a
server address change), or cancel the sign-in. The request survives a
relaunch, and changing the server address in Settings → Server goes through
`AppModel.updateServerUrls`, which now asks the same keep/erase question before
recording a different primary server as the owner. Identical credentials are
not proof of server identity. Changing only the fallback keeps the declared
account; changing the primary also drops its old coordination registration.
Identity comparison preserves the URL scheme and username case.

## Services (AonsokuKit)

| Service | Responsibility |
| --- | --- |
| `AudioService` | Long-lived AVQueuePlayer playback with deterministic next-item preloading and gapless adoption, queue engine, shuffle/repeat, downloads, stream cache, scrobbling, playback persistence, recovery, sleep timer, Now Playing info and remote commands, handoff preparation/rollback. |
| `LibraryService` | GRDB library database, metadata sync and scheduling, typed library queries, lyrics cache, cover/avatar disk cache. |
| `AuthenticationService` | Keychain credentials, login with token/password and primary/fallback probing, server info, authenticated Subsonic requests and URL building. |
| `PreferencesService` | Key/value preferences in the library database, play history, change notifications. |
| `CoordinationService` | Coordination token/config storage, HTTP requests, realtime WebSocket transport, heartbeats, reconnect policy, native snapshot publication, remote command execution, and handoff transactions against `AudioService`. |
| `AppLifecycleService` | App/scene lifecycle fan-out to audio, coordination, and background URL sessions. |

## Platform abstractions

`AonsokuKit` also compiles and tests on macOS 15 (`cd ios/AonsokuKit && swift
test`), and the macOS app target links it. Nothing about iOS 16+ behavior
changes. What differs by platform is isolated in `Sources/AonsokuKit/Platform/`
behind small protocols that tests replace with fakes, so the rest of the package
carries no `#if` for platform frameworks. `PlatformBoundaryTests` enforces that.

| Seam | iOS | macOS |
| --- | --- | --- |
| `PlaybackAudioSession` (`SystemAudioSession`) | `AVAudioSession`: category, activation, interruptions, route changes. The system pauses `AVPlayer` when the output goes away. | No session. Nothing interrupts playback. `pausesWhenOutputDisappears` is true, so `AudioService` pauses on a lost output itself, even in the background. |
| `AudioRouteMonitor` | Not used. | Turns changes of the Core Audio default output device, its data source and the device list (`CoreAudioOutputSource`) into the iOS route vocabulary (`AudioRouteClassifier`). A 2-second grace period absorbs out-of-order notifications. |
| `OutputVolumeControlling` | `SystemVolumeControl`: the hidden `MPVolumeView` slider moves the system volume; the player keeps full gain. | `AppVolumeControl`: an app volume stored as `audio.appVolume.v1`, multiplied into `AVPlayer.volume` together with ReplayGain. |
| `ApplicationLifecycleObserving` | `UIApplication` background/foreground notifications. | `NSApplication` resign/become-active. `PlatformApplication.isInBackground` is always false. |
| `BackgroundRefreshScheduling` | `BGTaskRefreshScheduler` (`BGAppRefreshTask`). | `ActivityRefreshScheduler` (`NSBackgroundActivityScheduler`). |
| `TailscaleRuntime` | `LibTailscaleRuntime` over the `CTailscale` XCFramework, usable on iOS 18.1+. | `CTailscale` is not linked. `UnavailableTailscaleRuntime` throws `TailscaleUnavailableError`; `TailscaleRouting` never routes, `TailscaleService.status()` reports disconnected. |
| `PlatformImage`, `PlatformView` | `UIImage`, `UIView` | `NSImage`, `NSView` |
| `StorageLayout` (`PlatformStorage.current`) | `Application Support/Aonsoku/{Database,ImageCache,AudioCache,Tailscale}` and downloads in `Documents/AudioCache`, exactly as every existing install has them. | `Application Support/github.realtvop.aonsoku/{Database,AudioCache,Tailscale}` and `Caches/github.realtvop.aonsoku/ImageCache`, in the sandbox container or outside it. Never `Application Support/Aonsoku` (the Electron app) or `~/Documents`. A test process gets a throwaway layout. |
| `DesktopDataLocator` | Finds nothing; the import is never offered. | Finds the Electron desktop app's `userData` and `AudioCache` through the real home directory, or the folder the user chose. |
| `SystemMediaSession` (`PlatformSystemMedia`) | `MediaPlayerSystemMedia` over `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` (Lock Screen, Control Center, headphones, CarPlay), the lock-screen artwork included. | The same adapter drives the Now Playing widget and the media keys; there is no surface for lock-screen artwork (`ArtworkPreferences.isAvailable` is false). A test process gets `DetachedSystemMedia` and never touches the user's real slot. |
| `PlatformDisplay`, `PlatformMemory` | The screen and the memory the process may still use, for lock-screen artwork. | The main display's pixels; no memory limit. |
| `PlatformDevice` | Registers with the coordination server as `capacitor-ios`. | Registers as `macos`, a device apart from the Electron app's `electron`. |
| `SystemPowerEventSource` (`PlatformPower`) | Never fires: iOS suspends the app and reports it through the lifecycle. A path change is left to the transports. | `NSWorkspace` will-sleep and did-wake; a network path change also checks the connections. A test process never hears the real machine sleep. |
| `DebugViewController` | Available. | Compiled out; the Mac app's Native Player Debug window reads the public `DebugDataProvider` and `NativeLogger` instead. |

`@available(iOS 18.1, *)` matches every macOS version, so it does not mean
Tailscale can run: check `TailscaleSupport.isAvailable`. Real headphone
unplugging, real sleep and wake, the system's own refresh scheduling and what
the system does with the Now Playing data and media keys it is handed are not
covered by tests.

## macOS app target

`AonsokuMac` is a second app target in `ios/Aonsoku.xcodeproj`, with its own
scheme. It links `AonsokuKit` and Perception, not SliderControl or the Tailscale
runtime, and it is sandboxed (`com.apple.security.app-sandbox` and
`com.apple.security.network.client`). Its window is laid out as a landscape
iPad from the same files, so a change to the iPad's pages, player bar or full
player reaches the Mac too:

- **Window** (`Mac/Shell/MacMainView`): one `Window` scene with a
  `NavigationSplitView` of the sidebar and a navigation stack per section. The
  size class is forced to regular and `PadNavigationChromeState` always reports
  an iPad with its sidebar open. The window frame and the selected section are
  restored.
- **Sidebar** (`Mac/Shell/MacSidebar`): the iPad's rows, Search and Home, the
  Library categories (drag to reorder, Edit also hides them), the playlists with
  their covers, which accept dropped songs, and Create Playlist. Sync progress and
  the account (`MacAccountBar`: server status, Sync Now, Settings, Sign Out) are
  at its bottom. The sidebar stays open and the divider resizes it between 200
  and 320 points.
- **Toolbar**: the unified window toolbar stands in for the iPad's navigation
  bar, without a background of its own on macOS 26 and later. Page headings are
  drawn in its band and scroll away, or shrink on the library's lists. Back
  appears when the section has a previous page. A page's filter field and actions
  sit at the trailing end. Search has the iPad's full-width field over its page
  (⌘F).
- **Trackpad**: swipe two fingers inward from the detail column's leading edge
  to go back. The page follows the swipe and springs back on cancellation.
  A swipe can also start elsewhere in the column where there is no horizontal
  scroll view.
- **Pages**: the regular-width iPad layouts. The library's songs, a genre's, an
  artist's and the favorite ones are a table (`Mac/Library/MacSongTable`) whose
  headers sort it, and no list is grouped by letter. Song lists and tables select
  rows; a double-click or Return plays, the right-click menu replaces swipe
  actions, Delete removes from the user's playlists and Downloads, rows drag onto
  sidebar playlists; tiles and shelves have hover play and paging buttons.
- **Player bar and full player**: the shared `nowPlayingPresentation`. The
  floating `PadPlayerBar` pill opens into `NowPlayingView` over the whole window
  with the one shared cover. `Mac/Player/MacPlayerBarPlacement` places the bar in
  the detail column in the iPad's widths, 16 points above the window's bottom
  edge. Pages scroll in `AppPageScroll` or `AppList`, whose content ends with the
  bar's room: content under a bottom inset gets no clicks on a Mac. While the
  player is open the toolbar shows only the chevron that closes it; Esc, ⌃⌘I and
  the grabber close it too. The UIKit parts have Mac counterparts with the same
  names in `Mac/Player`: sliders and route picker, lyrics lines, the queue list,
  and the viewport and dismiss-gesture hooks, which do nothing.
- **Menus** (`Mac/Shell/MacCommands`): File, Edit, View, Playback, Library and
  Help with Mac shortcuts; Space plays and pauses except while typing.
- **Windows**: Settings (⌘,, `Mac/Shell/MacSettingsView`) with every settings
  page, and Native Player Debug (`Mac/Debug/MacDebugView`).
- **App delegate**: closing the window keeps the app and playback running, the
  Dock reopens it and its menu has the transport; resigning active saves the
  playback state (`AppLifecycleService.didResignActive`) without the iOS
  background transition.

What differs from the iPad: the window buttons and Back in the toolbar; a
permanently docked sidebar; library links that push instead of selecting a row;
no artwork zoom into album and playlist pages; an account menu and a Settings
window instead of the account sheet; shelves that do not snap to their tiles; song
tables and no letter index.

Not there yet: checks with a real pointer, keyboard and VoiceOver, since the app
has so far been looked at through its DEBUG snapshot mode (`--snapshot-dir`, see
`docs/architecture/apple-mac.md`). Real sleep and wake, a real media key and Control Center session
have not been observed either.

### Next to the Electron desktop app

The Electron desktop app can be installed and running on the same Mac against
the same server, so the Mac app keeps its own data. It offers to copy Electron's
once, when it has none itself, and never changes Electron's:

- **Own data.** Database, downloads, image cache and Tailscale state live below
  `Application Support/github.realtvop.aonsoku` and `Caches/github.realtvop.aonsoku`
  (see `StorageLayout` above). The Mac app never writes or clears
  `Application Support/Aonsoku`, the Electron app's `userData`, or `~/Documents`,
  and reads the former only for the two features below. Coordination tokens and
  the device id, the library, the cover cache and window state are deliberately
  not shared: the Mac registers as its own device, syncs its own library and
  downloads covers again.
- **Migration.** A first launch with no account data asks whether to migrate from
  Aonsoku Desktop when that is signed in on this Mac; the login screen keeps the
  offer. It takes over the sign-in (both addresses), settings, pinned items,
  lyrics choices, play history, and the queue with its position, paused; then the
  downloads are imported as below. Electron encrypts the sign-in and settings with
  a password from the login keychain ("Aonsoku Safe Storage"), so macOS asks the
  user for their login password; denying it leaves everything as it was. Nothing
  is sent to the server, and the two apps stay independent afterwards.
- **Downloads import.** Settings → Storage → "Import downloads from Aonsoku
  Desktop…" copies the songs in Electron's `AudioCache` into the Mac app's
  cache and registers them as explicit downloads, which are never evicted
  automatically. The Electron folder is only read: the sandbox allows it through
  a read-only temporary exception for that one folder. For a folder elsewhere the
  row asks the user to choose it
  (`com.apple.security.files.user-selected.read-only`; access lasts for the
  session). The import is idempotent and resumable, checks free space first,
  skips what does not match its own cache id and uses no network.
- **Debug runs.** DEBUG builds read `AONSOKU_DATA_ROOT` (everything below one
  directory), `AONSOKU_DESKTOP_DATA` (the desktop app's folder to look in; none
  with the first variable alone) and `AONSOKU_DESKTOP_KEY` (the password of its
  encrypted files), so snapshot and manual runs never touch the real folders or
  the keychain. `docs/architecture/apple-mac.md` ("Mac and
  Electron on one Mac") has the details, including sleep/wake, the media keys and the
  playback position rules.

| Folder | Target membership |
| --- | --- |
| `App/`, `Compatibility/`, `DesignSystem/`, `Features/`, `Resources/` | Synchronized groups shared by both targets. A new file compiles for both. |
| `Mac/` | Mac only: `AonsokuMacApp`, `Shell/`, `Player/`, `Debug/`, its own `Info.plist`, `Aonsoku.entitlements` and `Assets.xcassets` (macOS app icon). |

What stays iOS-only is excluded from the Mac target with per-target
`membershipExceptions` in `project.pbxproj`: in `App/`, `AonsokuApp`,
`AppCommands`, `AppDelegate`, `MainTabView`, `PadTabBarController`,
`ShakeToDebug` and `SiriMediaIntentHandler`; in `DesignSystem/`,
`DetailZoomTransition` and `PadNavigationChrome`; in `Features/Player/`,
`LyricsText`, `PadPlayerBarSlot`, `PlaybackSliders`, `PlayerAccessorySlot`,
`PlayerDismissGesture`, `PlayerViewportCornerReader`, `QueueHeaderTrackingReader`
and `QueuePanel`; and in `Resources/`, `CarPlaySceneDelegate` and the iOS
`Info.plist`, entitlements and `Assets.xcassets`. A new iOS-only file in a shared
folder needs the same exception, or the Mac build fails, and a Mac counterpart
with the same name when shared code uses it. CarPlay, Siri media intents and the
lock-screen artwork are iOS-only. `RootView` takes the signed-in shell as a
closure, so session, sign-in and account-switch handling are shared.
`Mac/Shell/MacSharedChrome.swift` provides page headings and soft scroll edges.
Shared artwork zoom and iPad pointer highlights are iOS-only.

Screens call `app`-prefixed modifiers from `Compatibility/` where the two
platforms' SwiftUI differ, instead of branching themselves: `AppBindable`,
`appTitleDisplayMode`, `.appTrailing`, `AppSheetStack`, `appSheetBar`,
`appToolbarColorScheme`, `appURLField`, `appAutocapitalization`,
`appSearchableDrawer`, `appSearchField`, `appFilterField`, `appPageToolbar`,
`appResizableSheet`, `appShelfSnapping`, `AppCarousel`, `appSafeAreaBar`,
`appStackPage`, `appGroupedFormStyle`, `appPageTabViewStyle`,
`appAlwaysEditing`, `Image(platformImage:)`, `AppDevice` and `AppScrollView`.
`AppCarousel` gives its Mac scroll view next to no leading inset, which macOS 27
counts twice when it aligns a snapping scroll view again after a resize.
APIs new in iOS 26 are gated with `#available(iOS 26, macOS 26, *)`.
The Tailscale entries in Login and Server settings are hidden unless
`TailscaleSupport.isAvailable`.

```bash
bash scripts/build-ios-tailscale.sh # once; SPM resolves the CTailscale binary target even for macOS
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
```

## Stores and UI contracts

Stateful stores are `@MainActor @Perceptible public final class` types. Views
read their properties and call their async methods; stores translate service
callbacks into main-actor state. `LibraryRepository` and `ArtworkProvider` are
thread-safe helper classes shared by those stores and the presentation layer;
they do not expose observable state.

| Store | State and actions |
| --- | --- |
| `SessionStore` | Restore/sign-in state, active server (primary/fallback), user, login, logout, server URL updates. |
| `SettingsStore` | Every user setting (table below) with persistence and one-time migration from the former web-app preference keys. |
| `LibraryRepository` | Async queries for albums, artists, songs, playlists, genres, radios, search, artist/album info; local database first when offline or synced, Subsonic otherwise. |
| `FavoritesStore` | Optimistic starred state for songs, albums, and artists, shared by every screen. |
| `PlaylistsStore` | Playlist list plus create, edit, delete, add songs, remove songs. |
| `PinnedHomeStore` | Albums and playlists pinned to Home. |
| `PlayerStore` | Now playing item, progress, buffering, repeat/shuffle, queue sections, sleep timer, volume, queue replacement confirmation, remote playback target. |
| `LyricsStore` | Lyrics for the current song from Navidrome, LRCLIB, or a custom server; synced lines, translations, romaji, per-song selection, offset, and disable state. |
| `DownloadsStore` | Explicit and smart downloads, stream cache, cover cache, pool statistics, cache browser, quotas. |
| `LibrarySyncStore` | Sync phase/tier/progress, last sync time, sync now, cancel. |
| `CoordinationStore` | Cross-device setup, connection state, devices, remote playback snapshots, remote control, handoff status. |
| `HomeStore` | Home carousel and album sections, refreshed on pull and every two minutes for Recently Played. |
| `RadioStore` | Internet radio stations: list, create, edit, delete. |
| `ListeningHistoryStore` | Songs listened to for at least ten seconds, newest first, kept in the native play history. |
| `NetworkMonitor` | Online/offline and metered state. |
| `ArtworkProvider` | Downsampled cover/avatar images through the shared disk cache, plus artwork color palettes for Now Playing. |
| `Localizer` | Translation lookup with i18next semantics (nested keys, `{{name}}` interpolation, CLDR plural suffixes, English fallback), the native-only overlay, and the in-app language override. |
| `ToastCenter` | Transient confirmations and errors shown above the tab bar. |
| `PagedCollection` | Paged list loading with retry for the long library lists. |

`LibrarySyncStore` is the sole owner of foreground sync scheduling, including
connectivity, metered-network and cover-art options. `SyncScheduler` only owns
the system background refresh path when `AppModel` initializes the library
with automatic foreground sync disabled.

### Native AMLL lyrics

Synced lyrics use per-line position and scale springs, distance blur, a 35% viewport alignment and timed browsing suspension. Romanization appears above the original and translation below it. Each layer uses an unlimited wrapping UILabel measured at the same explicit width used for rendering. The original retains semibold weight while scale and opacity emphasize the active line. Hidden lyrics stop following playback; Reduce Motion disables blur and scaling. Tap/clock jumps use quick springs. This approximates Web AMLL; seek preview, weight animation and some timing details differ.

Validate with `bash scripts/test-ios-lyrics-motion.sh` and `bash scripts/test-ios-lyrics-layout.sh`.

## Navigation and screens

- **Tabs and search.** iPhone uses SwiftUI `TabView` with Home, Library and
  Search, each with its own navigation stack. On iOS 26+, SwiftUI uses a
  search-role tab and native minimization on scroll. `SearchView` owns its query
  and native `searchable` field with system placement and activation. Typing
  debounces by 500ms, and submitting searches immediately.
- **iPad sidebar.** On iOS 26+, `PadTabBarController` hosts a UIKit
  `UITabBarController` in `.tabSidebar` mode with `sidebar.preferredLayout = .overlap`,
  so tab content renders full-bleed underneath the translucent Liquid Glass
  sidebar. In landscape the selected SwiftUI host's horizontal safe area
  follows the onscreen frame of a view pinned to UIKit's `contentLayoutGuide`
  through both transitions. In portrait the sidebar floats over the full-width
  page. Home, Library and Search stay
  in the top tab bar and are the three tabs in compact width. At regular
  width, opening the sidebar hides the standalone Library overview row and
  shows desktop-style Library category and Playlists sections. The Playlists
  section has a Create Playlist action and playlist context menus. Owned playlists
  also have Edit and Delete swipe actions in the UIKit sidebar. The sidebar's
  Edit button reorders and hides the Library categories; the Library overview
  and both sidebars follow that layout, which Content settings store. Opening
  that sidebar from the Library overview root selects the last kept Library
  category, or the first one.
  Opening it over a pushed Library page keeps that page visible. Regular-width
  iPad on iOS 16–18 uses `NavigationSplitView` with the same sections, Create
  Playlist action and playlist context menus. Compact windows on those versions
  use classic tabs.
- **iPad routing.** In the iOS 26+ top bar, the active sidebar category or
  playlist appears as a selected tab immediately to the left of Search.
  A pushed page uses that slot for a temporary tab titled with the current
  page, keeping its existing navigation stack. In both sidebar implementations,
  links to known playlists and top-level Library categories select the
  corresponding sidebar row. Back from that destination's root returns to
  the exact source stack until a manual tab selection clears the history.
  Unlisted playlists open in the source stack. Resizing to compact width
  transfers the selected sidebar destination and its pushed pages into Library.
  At regular iPad width, manual tab selection resets both the previous and
  newly selected tab paths to root.
- **Navigation chrome.** `MainTabView` owns `PadNavigationChromeState`,
  and `PadTabBarController` ignores SwiftUI safe-area insets with clear
  container backgrounds so content fills the screen edge to edge. On iPhone,
  compact iPad, iPadOS sidebar mode, and Login, `AppTabStack` and Login use
  `appStatusBarBlur` to confine the blur to the window's top safe area (a zero
  inset hides it), using native `.soft` `UIScrollEdgeEffect` on iOS 26+ and
  system ultra-thin material on earlier releases. On iPadOS 26+ in top-bar mode,
  `AppTabStack` uses the native `.soft` top scroll edge effect across the top bar
  and `appSafeAreaBar(edge: .top)` uses `safeAreaBar(edge: .top)` so pinned
  search and filter fields extend that blur. Navigation bars have transparent
  backgrounds; top-bar Library lists lift their navigation buttons into the tab
  bar band and reclaim that height via `additionalSafeAreaInsets.top` on the
  active navigation child, and Search hides its empty navigation bar on the
  Search root in both iPadOS 26+ modes. `PadPlayerBar`
  retains its bottom edge effect. `DetailHeader` applies
  `backgroundExtensionEffect()` on iOS 26+ so scroll-hosted color bands extend
  underneath the sidebar. Top-bar mode hides root and list titles
  and subtitles while keeping `AccountButton` on root pages. Sidebar mode
  draws a leading Poppins heading over the existing navigation band for Home,
  Search and Library lists (`PadTabBarController` observes the active
  `UINavigationBar` frame and normalizes transient top-bar offsets so the
  heading aligns on first open). Its position follows the scroll offset and it
  takes no space in the scroll layout when sidebar visibility changes. Pages that
  filter their own list keep a full-width search field below the bar
  (`appFilterField`), and, once the heading is out of view, a small centered
  title over a fade of the page color (`keepsTitle`).
  Account access moves to
  `SidebarAccountBar` at the bottom of the sidebar (`sidebar.bottomBarView` on
  iOS 26+ and a bottom inset on `NavigationSplitView`). The account name uses
  the sidebar rows' body text size. The UIKit footer includes its actual bottom
  safe-area inset in its fitting height and keeps the row above it. It uses
  a native `UILabel` for the name so the sidebar list's system `.soft` bottom
  scroll edge effect can blur scrolling menu text beneath it. The older
  split-view sidebar uses a material behind the row.
  Album, artist and
  playlist detail bars show only navigation controls in both modes and keep the
  toolbar color scheme matched to the header.
- **Home scroll on iPad.** On iOS 26+ at regular width in top-bar mode, the
  Home root tracks continuous scroll distance (`homeScrollOffset`, clamped over
  `0...80pt`) and translates and fades the top tab bar and Home navigation bar
  together (fading out over `64pt`) while keeping the navigation bar in layout.
  Leaving the Home root, opening the sidebar or entering compact width restores
  both bars.
- **Mini player**: the system bottom accessory contains only a
  layout marker; its native glass host is hidden. Its inline/expanded
  presentation-layer geometry, sampled by a passive `UIUpdateLink`, positions
  the actual mini controls inside `NowPlayingPresentation`, the same persistent
  container as the full player, background and cover. The mini player and iPad
  bar reserve thumbnail space for that one cover, which stays opaque as it moves
  between layouts. Controls, artwork and glass follow the native minimization
  frame with continuous interpolation of the compact layout. This
  container owns the sole Liquid Glass surface, which moves and resizes
  into the pill itself; no separate playback pill remains underneath.
  Tapping it slides Now Playing up at the
  full viewport width; it also shows remote playback when controlling
  another device. `NowPlayingPresentation` keeps the player in the tabs'
  view tree. Downward drags start anywhere except the progress and volume
  sliders; scrolled lyrics/queues return to their top first. The cover moves
  with the expanded surface without shrinking while the finger is down.
  Only release into a committed dismissal sends the cover toward the pill.
  At that point the shared container mask morphs into the pill bounds;
  canceling the drag restores the entire expanded container instead.
  Only the cover shares geometry across layouts. Other controls use their
  own layouts at the container's top. The background fades as the container
  moves down and becomes transparent in the pill. Cover and container use
  the same zero-bounce settling animation. The last valid native accessory
  frame survives host recycling to keep the compact destination stable.
  Expansion and collapse capture the compact accessory layout. The opening
  artwork animates to the live expanded frame and clipping viewport, which
  also drive the settled layout. Completion tokens discard interrupted
  transitions. An offscreen queue cover remains hidden during collapse and
  returns only at the settled mini slot.
  Tapping the handle or the accessibility escape action also collapses it.
  The player surface keeps the system-resolved viewport corner radius on
  rounded screens/windows. On square viewports its corners grow from 0 to
  32pt over the first 96pt of a downward slide, reversing on expansion.
  A stationary full-viewport probe uses public UIKit concentric corner APIs,
  so the moving player's position never changes the measured baseline.
- **iPad player bar**: in regular width the collapsed player is
  `PadPlayerBar`, a 68pt Liquid Glass capsule floating at the bottom of the
  content column, after Apple Music's iPad bar but in Aonsoku's own colors.
  From the left: Shuffle, Previous, Play/Pause, Next and
  Repeat (active modes in the primary color with the web player's dot); the
  cover, title and artist; then Favorite,
  More, Lyrics, Queue and Devices. Narrow bars drop Favorite and Devices
  (Devices stays while another device is controlled), and bars under 560pt
  also drop Shuffle and Repeat. Tapping the song opens Now Playing; Lyrics
  and Queue open it on that page. The song's context menu matches the mini
  player's. Swiping left or right over the cover or song details switches
  to the next or previous song. The song details slide with the gesture
  through the same `PlayerTrackSwipe` as the mini player. The glass backdrop
  stays in place while either menu is open.
  Each navigation stack overlays a layout-only `PadPlayerBarSlot` for
  window-frame measurement only, while each page inside `NavigationStack` (tab
  root and pushed destinations) applies `padPlayerBarInset()` (`safeAreaBar` on
  iOS 26+, `safeAreaInset` earlier) so scroll views and lists keep full-bleed
  scrolling, the `.soft` bottom scroll edge effect on iOS 26+, and bottom
  clearance above the floating bar. `PadPlayerColumnProbe` measures the main content
  column in window coordinates (`UITabBarController.contentLayoutGuide` on
  iOS 26+, `safeAreaLayoutGuide` earlier) so the selected stack publishes the
  bar's frame centered in the column. It targets 85% of that column (660–900pt)
  when the sidebar is docked and 64% (600–900pt) when it is hidden, with at least
  16pt of clearance on each side. A floating portrait sidebar drops the bar
  below the window while preserving its full-column width. The sidebar
  animator's completion refreshes the measurement even if the slot did not
  move. The UIKit sidebar delegate and the
  earlier split view's column visibility report through
  `PadNavigationChromeState`.
  The presentation host draws the bar's controls above the glass surface.
  The bar uses the same surface and cover transition as the mini player to
  morph between the capsule and the full screen. `PadPlayerBarLayout` is the
  one geometry source for the bar and the cover's compact destination.
  On iOS 26+, `PadTabBarController` removes the bottom accessory at regular
  width and supplies it for the mini player at compact width.
- **Now Playing**: one opaque color blending the cover palette with the dark
  theme background, shared by all pages and pinned queue headers. The compact
  queue matches the progress bar's width, extends directly to the top of the scrubber,
  hides system scroll materials, and applies a marquee-style edge fade gradient mask
  at its top and bottom. Artwork
  shrinks while paused, marquee title, favorite and more menus, scrubber,
  transport, volume, and a bottom bar for lyrics, AirPlay, Aonsoku devices,
  and the queue. The pinned SliderControl package supplies `.progressLabels`
  (seek on release, elapsed/remaining labels that scale while dragging, and
  an independently sized quality badge in the center slot) and `.volumeIcons`
  (speaker icons, inertia and elastic limits) variants.
  Volume updates are coalesced with an exact trailing value, and both slider
  touch regions remain excluded from the player's dismissal pan.
  In compact windows, opening Lyrics or Queue moves the large artwork into its
  header. One persistent `PlayerArtwork` in the presentation
  host moves and resizes between the native accessory destination and
  layout-only slots in the main page, lyrics and queue headers. It keeps the
  same large-resolution image reader through every transition, including
  paused scaling and dismissal. In regular-width landscape windows at least
  900pt wide, the cover, song title and playback controls keep their sizes and
  slide together from the center into the left column. The grabber stays
  centered, with audio output and devices at bottom left and Lyrics and Queue
  at bottom right. The right panel fades and slides in independently. Switching
  between Lyrics and Queue keeps the left column in place, and scrolling lyrics
  leaves the playback controls visible. Shuffle and Repeat are icon buttons
  on either end of the wide transport row, with a theme-colored dot when
  active. The right queue pins Continue Playing while scrolling its section
  and shows the playback source below the title when available. With Reduce
  Motion the column moves immediately and the right panel only fades.
  Page selection and artwork destination share `PlayerPresentationState`.
  Lyrics, queue and metadata layout slots mount before the first switch.
  Leaving the cover moves its title/actions up toward the compact header,
  scales them to 0.85 and fades them out; returning reveals them from 64pt
  below. Compact metadata crossfades in place between Lyrics and Queue,
  moves downward when returning to the cover, and enters 160ms later when
  coming from the cover. Compact lyrics, queue rows and section headers rise 24pt
  after a 140ms delay with a 380ms zero-bounce spring/fade; outgoing content
  fades downward over 180ms. Queue effects animate individual row/header
  rendering so the native List, artwork marker and viewport stay stationary.
  The content viewport clips these effects above the playback controls.
  Content effects are local: layout, scroll resets and artwork markers never
  inherit a page-wide animation. Playback controls stay fixed, and page
  buttons animate their selected appearance. Hidden content immediately stops
  accepting touches and accessibility focus. Reduce Motion replaces content
  movement with a short fade and keeps the short artwork transition.
  Every queue entry resets to the current track at the top in compact layouts
  and to the first upcoming section in the wide layout, including reopening
  fullscreen with Queue selected. In the wide layout, short queues have enough
  trailing space to scroll History fully above the viewport, and that opening
  position attracts a release into History the way the compact current track
  does (below), with the same leading space, animation and feedback; upcoming
  rows scroll freely.
  In the compact layout, once settled at that anchor, a downward pan on the current-track row dismisses
  the player and cancels the List pan; other rows still scroll into history.
  Releasing more than 44pt into history automatically moves the entire current
  row below the viewport, and from there, more than 44pt back out of history
  returns to the current row. Measured leading space supports short histories;
  the panel drives a 380ms cubic ease-in/out with selection feedback through
  the shared haptics setting. Artwork follows the same native offsets. New
  touches cancel the animation, and Reduce Motion settles immediately.
  It prepares the offset and artwork destination before selection and tracks
  its artwork marker while hidden; switching never inserts a new
  List, replaces the metadata layout slots, or delays the cover destination
  by a frame.
- **Home**: other devices' playback as cards, the featured album carousel
  (the web header card: cover beside title, artist and details over its own
  blurred art, advancing every ten seconds unless Reduce Motion or
  VoiceOver is on), pinned items, Recently Played, Most Played, Recently
  Added, Explore. Pinned and album shelves use 160pt covers on phones and
  180pt covers in regular-width layouts, with free horizontal scrolling and
  no tile snapping. The featured carousel retains its page alignment.
  Album section titles and their adjacent forward chevrons form one link
  to the full list, retaining the title's intrinsic height and press feedback,
  replacing the separate "See more" text. Shared shelf headers use the same
  centered title-and-chevron layout throughout the app, as do the other-device
  overview button and the headings of biography/album-note cards. These cards
  retain their full-card tap action without a separate footer link.
  Pull to refresh runs an incremental sync. The avatar opens the account sheet.
- **Library**: Artists, Songs, Albums, Favorites, Genres, Radio (unless
  hidden) and Downloaded as icon-tile rows, followed by the playlists with a
  linked section title and chevron to the full list and a New Playlist button.
- **Songs** (the library's, a genre's, an artist's and the favorite ones): rows
  under their first letters, with the letters at the list's edge, when the order is
  by title, artist or album. The toolbar's menu picks the order, and choosing it
  again turns it round; the library's is kept. Play and Shuffle for the whole list
  are in the toolbar of a wide page and above the rows on a phone. A wide page has
  the artist and the album in columns and marks favorites in the margin.
- **Albums** (the library's, a genre's, an artist's, the favorite ones and search
  results): tiles or rows, as the toolbar's menu says for all of them, under their
  first letters when the order is by name or artist. The menu also picks the
  library's order, which is kept with its direction. Play and Shuffle start all the
  albums, one after the other or mixed.
- **Artists**: round portraits in rows by name, under their first letters.
- **Playlists**: New Playlist and then the playlists, as tiles or rows. Until the
  toolbar's menu picks one, a wide page has tiles and a phone rows. The menu also
  orders them by name or by when they changed, either way, and both are kept.
- **Detail screens**: album, artist, playlist and song info. On iOS and native
  macOS, the album footer shows only other albums by the primary artist. The
  localized “More from {{name}}” title and its adjacent chevron are the only
  controls that open the artist page from the shelf. Apply the same footer behavior
  to Android, Web and Electron in a follow-up.
- **Search**: browse genres when idle; while typing, artists, albums and
  songs under small uppercase captions. Captions linking to full results
  include an adjacent, vertically centered chevron at their intrinsic height.
- **Account sheet** (the avatar on Home and Library):
  user and server, connection and sync status, then Server, Appearance,
  Language, Playback, Lyrics, Content, Storage (with the cache manager),
  Cross-Device, Privacy, About, and Sign Out. Shaking the device opens the
  native player debug screen, as before.

### iOS lock-screen artwork

iOS 26 system animated artwork uses generated silent static/camera/depth clips in system-requested geometry. Original artwork is upgraded independently of thumbnails. DAV2 Small FP16/P8/P6 models are downloaded on demand with pinned SHA256 verification; memory and thermal policy gate generation. Settings expose immersive/dynamic switches, model quality, motion controls and cache management. Active leases protect files from eviction. Older systems keep ordinary static system artwork. No second audio service is created.

## Settings parity

| Web setting | Native behavior |
| --- | --- |
| Server: primary URL, fallback URL, active URL/type | Same fields, validation, and save flow. |
| Appearance: theme mode, light theme, dark theme | Appearance mode plus the same named themes, applied as tint and background palettes. |
| Appearance: auto full-screen player | Opens Now Playing when a song, album, playlist, artist, or station starts playing. |
| Appearance: album cover for songs | Same behavior for song artwork and cover sync. |
| Appearance: pointer cursors | Not applicable; iPadOS draws its own pointer effects. |
| Fullscreen: background color intensity | Intensity of the Now Playing artwork gradient. |
| Language | In-app language picker (system default plus the 18 bundled languages). |
| Audio: haptic feedback | Gates all sensory feedback. |
| Audio: ReplayGain (enabled, track/album, pre-amp, default gain) | Applied by native playback. |
| Audio: lyrics (prefer synced, translation, source priority, custom server URL/password) | Same options; priority list is reorderable. |
| Audio: play history size | Same limit (10–1000). |
| Audio: browser Picture in Picture | Not applicable on iOS (no document Picture in Picture); omitted. |
| Content: hide radios | Hides Radio in Library and Search; the iPad sidebar's Edit mode shows or hides it too. |
| Storage: library sync, cover art sync, cover concurrency, sync now/cancel | Same; library caching is always on, as in the former iOS app. |
| Storage: smart downloads (favorite songs, favorite playlists) | Same rules. |
| Storage: track download concurrency | Defaults to 2; choose 1/2/4/8. Explicit, smart and cache-repair transfers share the limit. Waiting requests are persisted separately from running background transfers and restored on launch/reconnect; lowering the limit lets running transfers finish. |
| Storage: stream cache and cover cache quotas, per-pool clear, clear all | Same quotas and actions. |
| Storage: cache manager | Native list with filter and swipe to delete. |
| Cross-device: server, identity URL, device name, connect/disconnect, devices rename/revoke, delete data | Same. |
| Privacy: LRCLIB | Same. |
| Desktop settings | Not applicable on iOS. |

## Data continuity

The app keeps the bundle identifier, so an upgrade from the Capacitor build
keeps the keychain credentials, the GRDB library database, cached audio and
covers, playback state, and coordination tokens. On first launch
`SettingsMigration` reads the former web-app preference entries
(`player_store`, `theme_store`, `lang_store`, `app_store`, `cache_settings`,
`pinned_home_store`, `player_history`) from the preferences table, writes the
native settings, pins, play history, and lyrics selections, and records that
the migration ran. `LegacyWebDataImporter` then reads what the WebView kept in
IndexedDB (the cache index, cached lyrics, and custom lyrics) once and moves it
into native storage; a failed read is retried on the next launch.

## Validation

```bash
# AonsokuKit unit tests (first available iPhone simulator, or IOS_SIMULATOR_ID)
./scripts/test-ios-native.sh
bash scripts/test-ios-queue-scroll.sh # Queue/history geometry; no Simulator required

# The same package on the macOS 15 host: no Simulator, no CTailscale
(cd ios/AonsokuKit && swift test)

# App build for the simulator
xcodebuild -project ios/Aonsoku.xcodeproj -scheme Aonsoku \
  -destination 'generic/platform=iOS Simulator' build

# The macOS app target (unsigned)
xcodebuild -project ios/Aonsoku.xcodeproj -scheme AonsokuMac \
  -destination 'platform=macOS' -skipMacroValidation CODE_SIGNING_ALLOWED=NO build

# Translation keys used by the Swift sources
node scripts/check-ios-strings.mjs

# Repository lint (also runs from the pre-commit hook)
pnpm run lint
```

The iOS build and TestFlight workflows select the latest stable Xcode installed
on GitHub's `xcode-27` runner. `.github/workflows/build-ios.yml` runs the same
tests and strings check, archives `ios/Aonsoku.xcodeproj` with the short commit
hash in `AonsokuBuildHash`, and publishes an unsigned `Aonsoku-unsigned.ipa`. Tag
releases call that workflow and attach a versioned unsigned iOS IPA to the
GitHub release. Release versioning updates `MARKETING_VERSION` in the native
Xcode project; Capacitor versioning remains Android-only.

### Observation compatibility

`AonsokuKit` supports iOS 16 and uses the pinned Perception package for its
`@Perceptible` stores and `withPerceptionTracking` subscriptions. SwiftUI view
bodies and escaping row, reader and presentation builders must establish a
`WithPerceptionTracking` scope on iOS 16. On newer systems the same stores
participate in native Observation. Use `Perception.Bindable` for bindings.

`Compatibility/` centralizes availability checks for glass/material, button
roles, symbol effects, haptics, change callbacks and scrolling. iOS 18+ keeps
native scroll geometry/phase observation; earlier systems observe the existing
UIScrollView through KVO and its pan without taking over its delegate. Queue
frame sampling and snapping use UIUpdateLink on iOS 18+ and CADisplayLink on
older systems. iOS 16 uses native page tabs for the featured carousel and
ordinary horizontal scrolling for shelves; newer systems retain aligned snaps.

Before iOS 26, classic tabs use a layout-only mini-player inset and
regular-width iPad stacks reserve the floating player bar's slot. Only the
selected stack publishes its geometry. The same
NowPlayingPresentation and single PlayerArtwork are used on every version.
iOS 16 transition cleanup follows animatable progress instead of a timer, with
the same interrupted-transition revision guards. Native concentric corners are
used on iOS 26; earlier systems use the 0...32pt dismissal mask.

ThemeColor tokens resolve through environment-reading foreground, fill and
background modifiers, so iOS 16 follows every selected palette and theme change
without relying on iOS 17's custom ShapeStyle resolver.

# Apple apps: SwiftUI → UIKit / AppKit rewrite

Tracking document for branch `feat/uikit-appkit-rewrite`. The shell and the
player of the iOS/iPadOS app move to UIKit. On the Mac only the player, the
app's lifecycle, the windows and the menus are AppKit; the main window's shell
(sidebar, section stacks, account menu) is SwiftUI, hosted in the AppKit
window under the AppKit player, and its toolbar is the window's native one,
bridged by SwiftUI. The pages stay shared SwiftUI views.
Every experience and animation described in `docs/architecture/apple-ui.md`
and `apple-mac.md` is kept; the workarounds those documents describe for
SwiftUI defects are not carried over, except where SwiftUI stayed: the
pages, and the Mac's shell (see "Not carried over").

**Scope (decided 2026-12-09).** The SwiftUI defects sat in navigation and the
player, and a native rewrite of every page would mean writing each one twice,
in UIKit and in AppKit, for every future feature as well. So on iOS the
lifecycle and menus (phase 2), the shell (phase 3) and the player (phase 4)
are native. On the Mac the lifecycle, the windows and the menus (phase 2) and
the player (phase 4) are AppKit, while the shell is SwiftUI again in the
window's native toolbar (below). A page moves to UIKit and AppKit only when
it hits a SwiftUI defect that cannot be fixed in SwiftUI; otherwise its look
and interaction are improved in SwiftUI, as Discovery's were.

**Mac shell back to SwiftUI (2026-12-09).** The AppKit split view, sidebar
and stacks were replaced again by the original SwiftUI shell (`MacMainView`,
`MacSidebar`, `MacAccountBar`), restored from before the swap and hosted by
`MacShellController`, with the SwiftUI workarounds it came with
(`sectionPath(for:)` guarding, `MacSidebarReclick`, `MacBackSwipe`,
`MacSplitViewChrome`). What the AppKit shell had added stays: pages change
at once (the stacks disable their path's animation, the back swipe ends as
the fingers lift), Discovery's routes and toolbar.

**Mac toolbar native (2026-12-09).** The page top bars that SwiftUI drew
over the strip (`safeAreaBar`, glass buttons and menus, a window drag strip,
the titlebar hit-test swizzle and the full-screen titlebar hiding) gave way
to the window's own toolbar: the shell's hosting controller bridges SwiftUI's
toolbar and title (`sceneBridgingOptions = [.toolbars, .title]`), and pages
declare a `navigationTitle`, the stack's Back, `ToolbarItem`s and a
`searchable(placement: .toolbar)` field through `MacStackPage`,
`appPageToolbar` and `MacFilterField`. The system draws and handles the
items, their hit areas, the title, window dragging, the scroll edge effect
and full screen.

## Ground rules

- **Always shippable.** Every commit builds both targets
  (`Aonsoku`, `AonsokuMac`) and the app keeps working.
- **Pages are hosted SwiftUI.** A page is a hosting controller of its SwiftUI
  view (`hostedPage(_:context:)`: `HostedPage` on iOS, `MacHostedPage` on the
  Mac); this bridge is permanent. Links in pages go through
  `router.navigate(to:)` (`AppNavigationLink`), never `NavigationLink`, since
  on iOS no SwiftUI navigation stack surrounds them (on the Mac the section
  stacks are SwiftUI's, over the router's paths). On the Mac a page's title,
  actions and filter field go into the window's native toolbar through
  `MacStackPage`, `appPageToolbar` and `MacFilterField`, beside the stack's
  system Back.
- **Atomic commits.** One step (a shell, a player part, a page) per commit,
  `<type>(ios|mac): …`, pushed right away.
- **Services untouched.** `AonsokuKit` keeps its stores and services; only
  the app targets change. Stores stay `@Perceptible`.
- **Widget stays SwiftUI.** WidgetKit only renders SwiftUI views, so
  `AonsokuWidget/` and `AonsokuWidgetShared/` are out of scope.
- **Verification is compile-only on this machine** (no simulator runtime):
  `xcodebuild … -skipMacroValidation build` for both schemes. Animations and
  gestures must be checked by hand on device before merging.

## Layout

| Folder | Targets | Contents |
|---|---|---|
| `ios/Aonsoku/Shared/` | both | Platform-neutral UI support: observation (`observe {}` over Perception), platform type aliases, theme → `UIColor`/`NSColor`, fonts, artwork image loading, view models pulled out of SwiftUI screens, Core Animation pieces |
| `ios/Aonsoku/iOS/` | iOS | UIKit app: lifecycle, shell, player, the hosting bridge |
| `ios/Aonsoku/Mac/` | Mac | AppKit app: lifecycle, windows, menus, player, the hosting bridge; the main window's SwiftUI shell; Mac-only SwiftUI pages and settings panes |
| `Compatibility/`, `DesignSystem/`, `Features/` | both | The SwiftUI pages, their components and the `app`-prefixed modifiers that keep them free of platform branches |

## Conventions

- **Observation.** UI code reads stores inside `observe { [weak self] in … }`
  (`Shared/Observation/`), which re-runs on the main actor when a
  `@Perceptible` property it read changes, and stops when its token is
  cancelled or released; inside an `NSObject` the token lives as long as
  the object. Start observers outside another observer's closure, which
  would track their reads too. One-off reads in actions that may run during
  a SwiftUI update go through `peek {}`. No polling, no Combine over stores.
- **Context.** View controllers take an `AppContext` (the `AppModel` and the
  `Router`, with accessors for every store and the `Localizer`) in their
  initializer instead of reading the SwiftUI environment.
- **Navigation.** `Router` stays the single authority (paths per tab or
  sidebar section, presented layers). Each stack's controller follows its
  path and reports user pops (back button, swipe, menu) back to the router
  through `UINavigationControllerDelegate`; on the Mac the SwiftUI stacks
  read and set it through `Router.sectionPath(for:)`.
- **Theme.** Theme tokens resolve to dynamic `UIColor`/`NSColor`
  (`.theme(_:)`) that follow the selected light/dark theme and the window's
  appearance; theme changes propagate without each view re-reading
  settings. `ThemeRuntime` follows the settings and keeps the windows given
  to `apply(to:)` on the theme: on iOS 17+ through the `ThemeTrait` trait
  override, on iOS 16 by switching the window's style and back, on the Mac
  by redrawing every view. Colors kept in layers are resolved again in
  `traitCollectionDidChange(_:)` on iOS and `updateLayer()` /
  `viewDidChangeEffectiveAppearance()` on the Mac.
- **Platform split.** The native shell and player are separate UIKit and
  AppKit implementations over the platform-neutral models in `Shared/`
  (`Shared/Player/`: `NowPlayingState`, layouts, springs, timings, the queue
  and lyrics models), which never import UIKit or AppKit. SwiftUI pages stay
  shared and keep the rule that screens never branch on platform.

## Phases

Status: ☐ to do · ◐ in progress · ☑ done.

| # | Step | iOS (UIKit) | Mac (AppKit) |
|---|---|---|---|
| 0 | Plan (this document) | ☑ | ☑ |
| 1 | Foundation: `Shared/` and `iOS/` groups, observation, context, theme colors, fonts, artwork loading, hosting bridge | ☑ | ☑ |
| 2 | Lifecycle: app/scene delegates (`UIApplicationMain`, `NSApplicationMain`), root sign-in/main crossfade, windows, menus (`UIMenuBuilder`, `NSMenu`), Settings/About/Debug windows on the Mac | ☑ | ☑ |
| 3 | Navigation shell: tabs / sidebar / split view, stacks driven by `Router`, toolbars, global alerts and sheets, toasts, account sheet | ☑ | ☑ (shell back in SwiftUI, in the window's native toolbar; alerts, sheets and toasts AppKit-hosted) |
| 4 | Player: mini player, iPad/Mac bar, Now Playing presentation with the single shared artwork, transport, sliders, lyrics, queue, sleep timer | ☑ | ☑ |
| 5 | Pages: stay SwiftUI; a page goes native only for a SwiftUI defect it cannot work around (none so far). Discovery redesigned in SwiftUI (browse, search, item and feed pages; Runs, Files and Settings pushed from its toolbar) | ☑ | ☑ |
| 6 | Remove the SwiftUI shell and player code the native ones replaced, their workarounds and membership exceptions; update `apple-ui.md`, `apple-mac.md`, `AGENTS.md` | ☑ | ☑ |

Phase 6 is done: nothing remains of the SwiftUI player, the iOS SwiftUI
shell or the Mac's SwiftUI scenes and `Commands`, nor of the
`Compatibility/`, `DesignSystem/` and Mac chrome pieces only they used and
the empty membership exception they left. The Mac's SwiftUI shell stays
(phase 3).

## Check by hand (iOS)

Phases 2–4 are compiled, not run. Try on a device or simulator:

- **First, before anything else:** hosted pages in UIKit stacks: titles,
  large/inline display, toolbar items, hidden bars, search fields
  (`searchable`), safe areas above the mini player and iPad bar, list-row
  links and their chevron. The whole hosted-pages approach rests on this.
- Discovery: search on Return and the type scope, clearing back to the
  landing, snapping shelves and chart columns, the "…" menu, long press and
  swipe to download, preview state on covers, the Runs/Files/Settings toolbar
  items and their badges, the connect form without a server.
- Push, pop, swipe back, the Back button and its menu on every tab; the
  album/playlist artwork zoom and its zoom back (iOS 18+).
- iPad iOS 26: top bar and its title tab (push, Back, swipe back, tapping the
  tab), sidebar show/hide (⌥⌘S), Library categories edit/reorder/hide,
  playlists, Discovery, account bar, Home scroll fade, status bar blur, Library
  toolbar placement, scroll restore after the app switcher.
- iOS 16–18: iPhone tab bar with the mini player above it; iPad split view
  (sidebar tile and overlay, edit, playlists menu, account bar) and its switch
  to tabs in a compact window.
- Mini player (iOS 26 accessory, minimize on scroll), iPad bar placement and
  covering, press/pull to open Now Playing, closing it, auto-open on play.
- Global sheets (detents, swipe to close), alerts, the account sheet and its
  sign-out, the account-switch alert, toasts, the debug panel (shake).
- Menus and keyboard shortcuts, their titles and enablement.
- Player opening and closing: tap, a 40pt pull, a short flick; dragging
  down from the cover, lyrics (only once at their top), the queue's settled
  current row and the grabber; horizontal drags and the sliders never
  dismiss; a cancelled drag; the corner radius (iOS 26 concentric, earlier
  0→32pt); the mask morphing into the pill and the cover landing in the mini
  slot, also while the accessory minimizes; status bar style. A home swipe
  or Control Center swipe started on the mini player (minimized accessory,
  iPad bar) never leaves the player open; a pull from the pill above the
  bottom edge still opens at 40pt.
- Collapsed player: the 10pt press growth on taps and on buttons, paging,
  the context menu's capsule source and card, the iPad bar's More menu
  sliver, pointer hover, the bar moving with the sidebar and rotation,
  Companion previews (badge, hidden library actions).
- Full player: page switches and their reveal timings, the cover title
  leaving and returning, the wide layout (≥900pt landscape) column slide
  with the cover, iPad scene restoration in landscape, the landscape panel
  restored after launch, palette changes, radio.
- Sliders: seeking on release, the quality badge, volume inertia and the
  hardware buttons, the route picker, the sleep timer, haptics off.
- Lyrics: following, browsing, tap-to-seek, plain lyrics, translation,
  31.2pt/40pt sizes, the footer collapsing on scroll down, background and
  foreground; synced lines visible and blurred away from the current one in
  the compact and wide layouts; the artist line under the title on the
  cover, lyrics and queue pages; a tap on a synced line seeks there and a
  drag starting on a line scrolls.
- Lyrics box: on iPhone and iPad, a finger or Pencil tap on a synced line
  shows a rounded box behind it with the 0.6 dim, even on a quick tap, and
  it fades out after release, when a drag cancels the press (no seek) and
  never stays behind; on iPad the trackpad or mouse pointer and Apple Pencil
  hover light it too, fading in and out, riding the line's springs and never
  blurred; a pointer click lightens it and seeks without dimming the text;
  hover goes on leaving, scrolling and closing the player; plain lyrics have
  none.
- Queue: opening on the current track, 44pt snapping in and out of
  history, moves and swipe deletion, the cover following the row and
  clipped to the list, the wide queue's pinned header and magnetic row.
- Album zoom from Home: the push and the Back button's pop start with the
  tap; a tap on Home while the album shrinks back, after the Back button or
  once a swipe back lets go, reaches Home (another album opens at once) and
  never lands on the old album. To time
  them, profile a Debug build with Time Profiler and read the Points of
  Interest track (Push, Pop and their steps). Back on Home, nothing
  reloads until a second after the album has gone.
- iPad sidebar in landscape: opening and closing it, the first time after
  launch too, from Home, a Library list and a pushed page; the page makes
  room while the sidebar moves and right after.
- Discovery on iPad: scrolling shrinks its title to a small centered one,
  as on Songs, with the fade reaching the search field.
- Toasts at the bottom above the mini player, iPad bar and iOS 16–18 mini
  player, with no song, following minimization and rotation, and above the
  open player's controls.

## Check by hand (Mac)

Phases 2–4 are compiled, not run. Try on a Mac:

- Launch order, sign-in with the language menu in the toolbar, the
  account-switch alert (keep, erase, cancel, coming back after an error),
  the desktop migration sheet over sign-in and over the main window,
  signing out and in again.
- Closing the window keeps playing; the Dock icon, Window ▸ Aonsoku and the
  Dock menu bring it back; its frame comes back at launch; full screen
  (⌃⌘F) is the system's, with the bridged toolbar and its blur.
- Menus: titles (also after a language change), shortcuts, enablement and
  check marks; Space and ⌘-arrows edit text in fields, Space presses the
  buttons of sheets and panels.
- Settings (⌘,): tabs and their visibility signed out, the last tab coming
  back, pages opening a pane (Cache Manager); About; Native Player Debug.
- Toasts at the bottom of the window in front: above the player bar over the
  detail column, following the window, the sidebar and the bar; above the
  open player's controls; 16 points above the bottom of a sheet, Settings and
  the sign-in window; sliding in from below and leaving downward, fading under
  Reduce Motion.
- Sidebar: rows and their gray selection, clicking the selected row returns
  to its root, Library reorder by dragging and Edit/Done hiding, a hidden
  selected category leaving, Discovery coming and going with its server,
  playlist covers and context menu, Create Playlist, songs dropped onto
  playlists (Favorites, owned, others refused), sync progress, the account
  menu (ping, Sync Now, Cancel, Settings, Sign Out); its width (200–320,
  saved), and toggling the sidebar with the toolbar or ⌥⌘S.
- Stacks: pushes, pops and section switches changing at once (no slide or
  fade), the system Back in the toolbar, ⌘[ and ⌘], two-finger swipe
  back with the previous page following the fingers and ending as they lift
  (also with Reduce Motion), toolbar titles appearing as headings scroll
  away (never on an album), page actions and the search field in the
  toolbar, clickable over their whole glass, ⌘F, dragging and zooming the
  window from the empty toolbar, the system's scroll edge under it, and
  the player covering and uncovering the page toolbar as it slides.
- Player overlay: bar placement as the sidebar resizes, clicks reaching the
  bar and the pages under the rest, drops on the sidebar, Now Playing open
  and close (chevron, Esc, ⌃⌘I), the keyboard returning to the covered page,
  auto-open on play, global sheets and alerts.
- Player bar: glass on macOS 26 and the material on 15; buttons dropping as the
  column narrows; the mode dots; marquees; Favorite, More (sleep timer),
  Lyrics, Queue and Devices; the progress line turning into a scrubber on
  hover (times, seek on release, the song and the cover blurring away, the
  cover not moving by a pixel on the way in or out) and the expansion icon
  over the cover; swiping songs; a Companion preview's badge and missing
  library actions; nothing loaded (transport disabled).
- Now Playing: the slide up with the bar receding and back down, the Reduce
  Motion crossfade, interrupting either; the one cover moving between the bar
  and the playback column, shrinking while paused; the background color
  following covers and the intensity setting; the
  side-by-side layout in every window (the smallest, a tall narrow and a
  large one), the playback group staying one block centered over the footer,
  the cover shrinking in short windows, with no handle under the toolbar; the
  column's slide aside and back with the cover on it, clicks reaching it
  beside the panel, the panel's fade and the lyrics/queue swap; the saved
  page on the first opening; the remote and sleep-timer capsules; scrubber
  with the quality badge, transport, volume, AirPlay, Devices; closing when playback ends and
  the cover page for radio; VoiceOver seeing only the player while it is open.
- Lyrics: synced lines on their springs, click to seek, scrolling away and
  coming back, plain lyrics, the lyrics settings, translations; the display
  link stopping while hidden.
- Lyrics hover: a rounded box fades in behind the synced line under the
  mouse, sharp on blurred lines and riding their springs; holding the button
  lightens it and the click still seeks; with the mouse still, scrolling or
  the song moving on hands it to the line now under it; it fades on leaving
  the lyrics and closing the player; frame rate unchanged while hovering.
- Queue: history, user queue and source with Clear; opening at what plays
  next and following songs unless scrolled or selected; double-click and
  Return, Delete, drag within a section, the menus for one and several rows;
  the playing song and mode buttons above it in a narrow window; queue
  changes while a menu or a drag is open.
- Sleep timer from More, the full player's capsule and the Playback menu.
- Route links in pages (Home's See all headers, genre tiles, Library's
  playlist rows, an artist's latest release) open their page.
- Discovery: toolbar search (Return, Esc, ⌘F only on its root), hover play on
  tiles, right-click menus, shelf paging buttons, the feed loading more as it
  scrolls, Settings ▸ Open in Discovery pushing its settings.

## Not carried over

Workarounds for SwiftUI behavior that a UIKit/AppKit implementation does not
need, and that must not be rebuilt:

- iOS: `UINavigationController` push/`setViewControllers`/`preferredTransition`
  setter hooks for the artwork zoom (UIKit sets `preferredTransition` on the
  pushed controller directly); the `NavigationPops` hook and
  `Router.tabPathObserver` choreography (the stack controller owns pushes and
  pops); `PadTabBarController` ignoring SwiftUI safe-area insets and its
  hosting-controller sizing fixes; the window-level `PlayerAccessoryPress`
  recognizer (UIKit controls do not delay touches); the iOS 16
  animatable-progress completion endpoint; the explicitly injected
  environment of the separately hosted menu preview;
  `.id(router.selectedTab)` rebuilds. The hidden `UITabAccessory` content
  host stayed: the player container owns the one glass, so
  `PlayerAccessoryDockMarker` still hides the accessory's own.
- Mac: `MacCommandState` mirroring for stale `Commands` and the
  `MacKeyRouting` key monitor (the AppKit menu bar validates its items as
  they are used, and they carry the shortcuts); building the queue list only
  while shown to avoid reentrant table updates (the AppKit queue table stays
  alive and takes changes on a later turn); `SuppressedFullScreenTitlebar`
  and the titlebar hit-test swizzle, which went with the self-drawn top bar.
  Not dropped after all, since SwiftUI stayed: the shell's own workarounds
  (`sectionPath(for:)` guarding, `MacSidebarReclick`, `MacSplitViewChrome`,
  the snapshot-based `MacBackSwipe`) came back with the SwiftUI shell, and
  the pages keep shelves that do not snap because of the macOS 27 `List`
  crash (`appShelfSnapping`) and the carousel's hairline inset
  (`AppCarousel`).

## Risks

- No simulator runtime here: the gesture-driven player (pull to open, drag to
  dismiss, queue snapping, lyrics springs, zoom transitions) is compiled, not
  run. Each player and navigation commit lists what to try by hand.
- iOS 16–18 and iOS 26 differ in tab bar, sidebar and accessory APIs; both
  paths are kept as today.

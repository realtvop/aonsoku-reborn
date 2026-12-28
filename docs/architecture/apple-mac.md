# Apple macOS target (AonsokuMac)

The native Mac app: same project and shared screens as iOS, plus Mac-only shell, player counterparts, and the Mac's system integration and isolation from the Electron app.

## Target, shell and player

- **Native macOS**: `ios/Aonsoku.xcodeproj` also holds the `AonsokuMac` target
  and scheme (macOS 15, sandboxed, `github.realtvop.aonsoku`). It links
  `AonsokuKit` and Perception, but neither SliderControl nor the Tailscale
  runtime: `TailscaleSupport.isAvailable` is false there, so the Tailscale links
  in Login and Server settings are hidden. Build, Nightly and tag releases
  use `.github/workflows/build-macos.yml` to package an arm64 and x86_64
  universal DMG. The local `scripts/build-macos-dmg.sh` command keeps that
  universal output by default and accepts `--arm64` for an Apple Silicon-only
  DMG. In `.build/macos-dmg/`, both variants share `SourcePackages` and use
  separate `DerivedData-arm64` and `DerivedData-universal` directories.
  Xcode uses the project's `Package.resolved` and skips routine remote
  updates. Builds in the same checkout wait on `build.lock` so `--clean`
  can safely clear the shared checkouts and the selected variant's build
  data. Signing keys, archives, exports and image staging live in a temporary
  directory for each invocation.
  Push and PR builds sign ad hoc. Manual builds can enable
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
  The app has one main window (`MacMainWindowController`,
  `MacWindowID.main`), made once: closing it only orders it out. `Router(style:
  .sidebar)` keeps one stack per `SidebarSection` (Home, Search, Discovery
  while a Companion Server is set up, the library's categories, All
  Playlists and the user's playlists) in `sectionPaths`. `navigate(to:)` pushes
  on the selected section and closes Now Playing. `select(section:)` opens a
  section at its root, as the iPad's sidebar does. SwiftUI empties the new
  section's path a moment after a sidebar's selection changed, so a page pushed in
  the same update is lost. `sectionPath(for:)` takes changes for the selected
  section only, since SwiftUI also empties the path of a stack it takes down.
  The signed-in window's content is SwiftUI: `Mac/Shell/MacMainView`, a
  `NavigationSplitView` of `MacSidebar` and the selected section's
  `NavigationStack`, hosted by
  `MacShellController` in the AppKit window under the AppKit player
  (`MacPlayerView`). Only the player, the app's lifecycle, the windows and the
  menus are AppKit. The window toolbar shows the stack's system Back while
  the section has a previous page. Forward is available in
  the View menu and via ⌘] while the section has pages Back left.
  The sidebar starts open and users can resize it from 200 to 320 points.
  The toolbar and View ▸ Show/Hide Sidebar (⌥⌘S) control the same split-view
  visibility. The window saves it under `mac.sidebar.isHidden` in user
  defaults. The divider and window resize keep the sidebar visible when
  expanded.
  Featured album cards, album and artist rows and the shared tiles push through
  `Router.navigate(to:)` on macOS so the toolbar sees their navigation history
  (`AppNavigationLink`).
  Pushes, pops and section switches show their page at once, with no slide or
  fade, as desktop apps navigate; only the full-window player animates its
  opening and closing: each section's stack disables the animation of its
  path's changes (`transaction(value:)`). `MacBackSwipe`, a scroll-event
  monitor over the detail column, takes a two-finger swipe to the right: a
  snapshot of the previous page, taken as it was pushed
  (`Router.sidebarPushObserver`), follows the fingers, and once they lift the
  swipe goes back or stays at once, with no settling animation. Reduce Motion
  skips the following preview. The size class is
  forced to `.regular` and the Mac's own `PadNavigationChromeState` keeps
  the shared pages' regular-width iPad layouts in both sidebar states. The
  selected section is saved under `mac.sidebar.section` in the user defaults
  (`MacShellController.sectionStorageKey`), the window
  frame under the autosave name `AonsokuMainWindow`. `Router.openSettings` calls
  `settingsWindowOpener`, which `MacAppDelegate` sets, so shared pages open the
  Settings window instead of the account sheet. The Settings window has a
  Companion Server tab (`MacSettingsTab.companion`, shown with an account),
  the counterpart of the account sheet's row: one row whose Open in
  Discovery button calls `Router.openCompanion(.settings)`, saves the
  section for a main window that reopens, and brings the main window
  forward (`MacAppDelegate.showMainWindow`). The server is set up on
  Discovery's root, which is the connect form without one, and managed on
  its Settings page in the main window.
  `Router.showsDiscoverySection`, kept by `MacMainView`, tells
  `openCompanion` whether to select the Discovery section and push the
  page asked for, or to push `AppRoute.companion` on the current one.
  Discovery's toolbar holds the providers filter menu, Runs, Files and
  Settings (`AppRoute.companionPage`, with their counts, one
  `ToolbarItemGroup`) and the search field. Return in the field searches
  (`MacFilterField`'s `onSubmit(of: .search)`). Esc or the field's button
  clears it, which brings the landing back. On Discovery's root ⌘F puts the
  cursor in that field (`Router.filterFocusRequests`, which
  `MacFilterField` follows with `searchFocused`) instead of opening Search. Discovery's rows
  show their "…" menu under the pointer, right-click opens the same menu,
  and tiles highlight under the pointer. The See All titles and the item
  page's artist link take the pointing hand (`appLinkPointer`). Shelves and
  charts page with `appShelfPaging`.
  `MacSidebar` has the iPad's rows: Search, Home and Discovery (when
  configured), the Library categories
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
  The window uses a unified toolbar and `fullSizeContentView` with a
  transparent titlebar. The signed-in shell's toolbar is SwiftUI's, bridged
  into the window (`sceneBridgingOptions = [.toolbars, .title]` on the
  shell's hosting controller; `MacWindowChrome.windowToolbar` is nil), so
  the system draws and handles everything in it: the Liquid Glass items and
  their hit areas, Back, the title, window dragging and double-click on the
  empty toolbar and full screen. SwiftUI
  keeps the title as visible as it was when its toolbar arrived in the
  window, so `MacRootViewController` shows the title before a bridged screen
  arrives (`prepare(_:)` for the first one) and hides it, with the app's
  name, for the other screens, which keep their own `NSToolbar`. A page
  with no title or actions would take the toolbar away, and the traffic
  lights and the page's top with it, so `MacMainView` keeps a flexible
  `ToolbarSpacer` in it (an invisible item before macOS 26).
  The toolbar shows the window's own blur once a titled page has scrolled
  under it, or over any page but Home while
  the pointer is over it (`MacShellController.applyToolbarBlur`). The blur
  is the titlebar's: `titlebarAppearsTransparent` off; a transparent
  titlebar draws no scroll edge effect, and on macOS 27
  `toolbarBackgroundVisibility` and `scrollEdgeEffectHidden` change nothing
  in it. `MacStackPage` gives the stacks' pages the `.hard` edge (an even
  blur and a line) and has the page on top report whether it has scrolled
  (`PadNavigationChromeState.isPageScrolled`); the title is the window's,
  which SwiftUI bridges. `MacToolbarHoverTracker` decides the pointer from
  its place in the window alone (the top `52pt`), asking again on every
  move, entry and exit over the content, since toggling the titlebar
  re-lays it out and a view's tracking area over the strip would flicker.
  The blur is written only when it changes. Posted pointer moves do not
  move the pointer, so snapshots check only the scrolling.
  `MacSplitViewChrome` keeps both columns under the toolbar and reapplies the
  collapse policy whenever SwiftUI sets up the sidebar item anew.
  Login keeps its native toolbar, including the language menu.
  `MacStackPage` sets the page's `navigationTitle` from the title it reports
  (`MacTopBarTitle`): `padSidebarPageHeading`, `macInlinePageTitle` for a
  page whose header names it (artist, playlist, Companion item), revealed
  as the header scrolls away, and `padListNavigationChrome` after either.
  Home shows no title (its large heading scrolls inside `HomeView`), nor
  does an album page (`MacTopBar.hidesTitle`, set from the `.album` route).
  Pages add their actions with `appPageAction` or `appPageToolbar`, the
  iPad's `ToolbarItem`s at `.appTrailing` (`.primaryAction` on a Mac);
  the system groups a `ToolbarItemGroup` in one glass capsule.
  `appFilterField` is the toolbar's search field
  (`searchable(placement: .toolbar)`); Search has the iPad's full-width
  field over its page, cleared by Esc, which ⌘F focuses (`Router.focusSearch`,
  taken once through `takeSearchFocusRequest`). Its page sits in a stack under the
  toolbar, or swapping the genres for the results would rebuild the field and drop
  the cursor. Selected again, the page is built anew but searches the field's
  text at once, showing the last results (`Router.lastSearch`) meanwhile.
  The page keeps its toolbar, title, Back, actions and search field in place
  beneath Now Playing. AppKit draws the toolbar above the content view, so
  `MacToolbarClip` masks the toolbar up to the top edge of `MacPlayerView`'s
  rising surface on each animation frame. Reduce Motion crossfades them.
  The titlebar turns transparent while they overlap. Once covered, the toolbar
  view is hidden so its controls cannot intercept the player's clicks. The
  window buttons stay visible. `MacPlayerView` draws its own close chevron
  on the surface, 92pt from the left edge, and exposes it to VoiceOver.
  The sidebar command is disabled until the player closes.
  Pushes and pops replace the page at once; the toolbar changes its items
  as the system does. `padTransparentNavigationChrome` hides the top edge
  effect only outside the stacks. Widths set with
  `navigationSplitViewColumnWidth` only apply after `toolbar(removing:)`.
  Lists in sheets use `appResizableSheet`: an iPad sheet's 540×620 on a Mac, where
  a sheet is otherwise as high as its content asks for, closed by Esc. Such a page
  is an `AppSheetStack` with an `appSheetBar`, its title, close button and actions,
  and perhaps an `appSearchableDrawer` below it. On iOS that is the navigation bar.
  A Mac sheet leaves out the buttons of a navigation stack's bar or puts them below
  the page, so `Mac/Shell/MacSheetChrome` draws the bar over the page; only the
  editors, an `AppEditorStack`, have Cancel and Save below their forms, on the
  theme's bar color rather than the sheet's material.
  The Mac's Edit playlist form never lists the songs to put in order: the
  playlist page moves them by dragging instead (`Layout.movesPlaylistSongsInPlace`
  is always true), so `GlobalSheet.editPlaylist` comes with `editsOrder` false.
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
  menu for one song, or Play Next, Add to Queue, Add to Playlist, Like,
  Download and Skip when shuffling for several), all through `appSelectionMenu`. Delete removes the
  selection from the user's own playlist, after the usual confirmation (a
  playlist page drops its selection whenever a reload changes its songs, and
  moves it with songs the user drags), unlikes
  it in Favorite Songs, after asking too, or removes it from Downloads
  (`appDeleteCommand`), and rows drag onto sidebar playlists
  (`appDraggableSongs`). On the page of the user's own playlist the rows also
  move within the list (`onMove`, saved on each drop; see apple-ui.md). A
  `draggable` row would stop the list from moving it, so there `SongRow`
  (`isMovable`) hands the songs to the list's own drag through
  `itemProvider`, registering the same `MacSongTransfer`; a drag of several
  selected rows then carries all their songs. Inside such a list `SongRow` reads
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
  the carousel does not advance by itself while the pointer is over it. A shelf's
  buttons are centered on its covers, which its tiles report with
  `appShelfCoverTile`, not on the captions too. Shelves do not snap on a Mac (`appShelfSnapping`):
  in macOS 27 one inside a `List` that snaps and was paged by code crashes when its
  page goes away.
  Horizontal scroll views hide their indicators with `.scrollIndicators(.never)`:
  with `.hidden` a Mac still shows them while a mouse is connected, and they take
  height from the row.
  Pages have no pull to refresh on a Mac (`appRefreshable`): the refresh
  action reaches every scroll view under the page, so a horizontal shelf
  inside one took vertical scrolling and a pull to refresh of its own.
  Home's featured carousel does snap (`AppCarousel`), but on a Mac its scroll view
  has only a hairline of a leading inset: macOS 27 counts one twice, the sidebar's
  safe area and content margins alike, when it aligns a snapping scroll view again
  after a resize. Half of the margin is around the scroll view and half around each
  card instead; the hairline keeps the card before in the lazy stack, where it shows
  through the sidebar.
  The Mac player is AppKit and Core Animation (`Mac/Player/MacPlayerView`, over
  both columns of the shell window); its platform-neutral rules (bar layout,
  reveal timings, springs, the wide/compact layouts and cover slots, the queue
  list model, the lyrics follower, titles and the fill color) live in
  `Shared/Player/`, which the UIKit player uses too. `NowPlayingState` holds
  the page (`NowPlayingPanel`), whether the player has finished opening, the
  layout and the bar's place (`PlayerDockLayout`); `Router.isNowPlayingPresented`
  stays the authority on whether it is open. `MacPlayerBarView` draws the
  floating bar on `MacGlassView` (Liquid Glass on macOS 26, a material on 15):
  Shuffle, Previous, Play, Next and Repeat with the active dot, the cover's slot,
  the song with its marquee (a click opens Now Playing, a horizontal drag pages
  songs), Favorite, More (with the sleep timer), Lyrics, Queue and Devices;
  narrow bars drop the mode buttons, then Favorite and Devices. A Companion
  preview shows its badge, has Add to Library in the place of Favorite
  (`MacHeartButton`, `PlayerHeartSlot`) and hides the library-only actions. The player's
  labels (`MacTextLabel`) draw their text edge to edge, as SwiftUI's `Text`
  does, since `NSTextField` leaves its 2pt padding out of its intrinsic width,
  and symbols (`MacSymbolView`) keep their own size. AppKit draws the system
  label colors on glass with less contrast than SwiftUI, so the bar's titles
  take fixed colors that come out as SwiftUI's did.
  `MacPlayerBarPlacement` places the bar from the window's bounds and the detail
  column's leading edge: centered in the column, 16 points above the window's
  bottom edge, in 85% of `PlayerBarLayout`'s docked-sidebar width and height,
  with its controls and cover scaled alike; the shell publishes it to
  `NowPlayingState.dock` as the window, the sidebar or the column changes.
  `MacShellController` takes the column's edge from the sidebar item of
  SwiftUI's `NSSplitView`, since the detail column's own frame can reach
  under the sidebar, and follows that split view's resizes. When the
  sidebar is hidden, the bar centers across the window. Pages scroll in `AppPageScroll` or
  `AppList`, which on a Mac end with `MacPlayerBarPlacement.pageRoom` of their
  own: AppKit takes a bottom inset for a bar and passes no clicks on to the
  content there. The Mac `padPlayerBarInset()` only keeps what a page centers
  above the bar.
  For songs with a known duration, `MacMiniProgressView` is a thin progress line
  under the song using the selected device's clock. As in the SwiftUI bar,
  the bottom 13 units of the song area (`PlayerBarHoverTarget.resolve`, in
  the bar's layout units) turn it into an 8-unit track in a 24-unit
  scrubber with caption-size elapsed and remaining times above it that
  seeks on release; it stays while the pointer is anywhere over the song
  area or dragging, over a 0.2s ease-in-out (0.12s with Reduce Motion).
  Meanwhile the song, its actions and the cover take no clicks, dim to 0.6
  and blur evenly by 3 points (`MacBarBlur`; no blur with Reduce Motion).
  Hovering the cover shows the expansion icon.
  Opening slides the full-window surface up from the bottom while the content
  rises 44 points, grows from 96% and fades in and the bar recedes; closing
  reverses it, and Reduce Motion crossfades in place. A display link drives the
  opening spring, the cover's frame and the wide column's slide and stops once
  they settle. Each frame moves only layers (a mask over the surface, the
  content's and the bar's transforms, the cover's layers): a view whose frame
  changes every frame has the window's constraint engine lay the player out
  again every frame. The player is hidden once it has closed, and blur filters
  sit on the lyric lines only while they blur, since an idle Core Image filter
  still renders its layer offscreen. Core Animation renders layer filters
  outside the app and silently drops any it cannot send there: a
  `CIFilter` subclass or Core Image's masked blur never shows, and
  `backgroundFilters` on a plain layer never render on the Mac. Core
  Animation's private `variableBlur` draws the bar's song, inside the glass,
  as a grey block, so there is no progressive blur: the song and the cover
  each carry the built-in `CIGaussianBlur`, attached at radius 0 all the
  time, and the hover animates only its radius: adding or removing a filter
  changes how Core Animation draws the layer, and the cover moved by a pixel
  when it did. The bar, its cover's slot and its song area sit on the
  backing pixel grid (`backingAlignedRect`, again when the backing scale
  changes): at the bar's 0.85 scale they fall between pixels, and the dim
  or the blur, which have the cover and the song drawn offscreen on whole
  pixels, moved them and their text by part of one. The progress line and its
  times sit in the bar's `overlay` (`MacBarOverlayView`), which the player
  stacks above the cover on the bar's frame and moves with the bar's glass,
  so the times show over the cover as on the web. `MacPlayerArtworkView` is the one current-track cover, above the
  bar and the surface: it moves between the bar's slot and the open player's
  (the playback column's cover, shrinking while paused on its own spring);
  never add a second current-track image. The background is the cover's color
  blended over the dark theme at the chosen intensity (`NowPlayingFill`), fading
  to a new cover's. At the owner's request every window, down to the
  860×612 minimum, takes the web player's desktop layout
  (`desktop-layout.tsx`, `wide-layout.ts`) and there is no stacked layout:
  the playback column, `min(500, 0.44 × (width − 112))` wide, stands in the
  middle of the window and slides to the middle of its left half
  (−width/4) on a 0.38s spring for lyrics or the queue, and back; a resize
  lays it out at once. Its frame sits where it rests and its layer covers the
  slide, so clicks reach what shows. The side panel (`MacSidePanel`) keeps its
  place from width/2 + 16 to `min(width − 40, 0.925 × width)`, fades in and
  out over 0.24s, and swaps lyrics and the queue with a 20-point slide and
  fade over 0.2s, the outgoing page first, as the web's `AnimatePresence`.
  The first opening after launch shows the page last shown. The full player has the
  remote-control and sleep-timer capsules, the song with Favorite and More, the
  scrubber with the quality badge, the transport at 0.85, the volume, and
  two Liquid Glass capsules (`MacGlassView`) 12 points from the bottom
  corners, 44 tall with 36-point buttons inside: AirPlay
  (`LabeledRoutePickerView`, gone while a remote plays) and Devices on the
  left, Floating Lyrics, Lyrics and Queue on the right, whose open page or
  window lights its circle
  white. Its buttons
  press as the SwiftUI ones did (`MacPlayerButton.Feedback`): the transport
  and mode buttons light a circle and shrink, Favorite, More, Lyrics, Queue
  and Devices drop to 60% at once, the sleep capsule to 75%, and the floating
  bar's buttons dim and shrink on a spring. The covered page gives up the
  keyboard until it shows again (restoring the text field's selection along
  with focus). It hides once the player finishes opening and reappears as
  closing starts. VoiceOver sees the player and its close button.
  While open, the player absorbs mouse, scroll and drop events below
  the toolbar strip so drags and clicks do not pass through behind it. Esc and
  ⌃⌘I close it too. A Mac has no pull gesture and no grabber:
  the capsules and the side panel start 24 points under the 52-point
  toolbar. The playback column always holds one tight group like the web
  player's (`MacCoverGroup`), at most 480 wide: the cover (at most the
  group's width and 480), the song 16 points below, then 28 to the scrubber,
  20 around a transport row at least 56 tall, the volume and 28 under it,
  centered between the toolbar and the corner capsules' band. A short window shrinks
  the cover, never the gaps.
  The player view also hosts the global sheets and alerts (`globalPresentations`
  for the window and for Now Playing) without taking clicks.
  Synced lyrics (`MacLyricsView`) are Core Animation layers moved with AMLL's
  springs by `LyricsFollower` on a display link that stops while they are
  hidden; `LyricsLineMetrics.desktop` sizes the lines, at most 40pt as in the
  iPad's two-column player. The mouse lights the web's hover box
  (`LyricsHoverBox`) in a layer behind the synced line's texts, which blur in
  their own layer; a tracking area finds the line again as the mouse moves
  and as lines scroll or spring under it, touching a layer only when its line
  changes state, holding the button lightens it, and it fades when the mouse
  leaves or the player closes. Player metadata that overflows scrolls as an image
  copy inside an edge fade (`MacMarqueeLabel`), only while it shows.
  The volume, in the full player and the menus, is `PlayerStore.setVolume`, which
  reaches `AppVolumeControl` (`audio.appVolume.v1`) locally or the controlled
  device remotely. There are no haptics on a Mac.
  `MacQueuePanel` is one `NSTableView` with the listening history, the user's
  queue (both with Clear) and the rest of the album or playlist, opening at what
  plays next and going back there when the song changes, except while the user
  has scrolled it or selected rows (they keep their place; playing a row of it
  still goes there); in a narrow window the playing song and the mode buttons
  stay above it.
  There a double-click or Return plays (a history song plays next, a queue row
  is jumped to), Delete removes from the queue or the history, rows drag to a new
  place in their section, and the right-click menu is the song's own menu for one
  row or Play, Add to Playlist and Remove for several. `PlayerStore` applies the
  iOS rules for asking before songs the user queued are replaced. The table stays
  alive while hidden; queue changes reach it on a later turn of the main queue,
  never inside its own callbacks, and wait while a drag or a menu runs, since
  AppKit reports those as reentrant table operations.
  Floating lyrics (`Mac/Player/MacFloatingLyrics`, one for the app, owned by
  `MacAppDelegate`) are a borderless, resizable panel over every app, space
  and full-screen window. It opens from the full player's right capsule, the
  song's menu or View ▸ Show Floating Lyrics, takes clicks without activating
  the app and keeps its frame (`AonsokuFloatingLyrics`), but does not reopen
  at launch. `MacFloatingLyricsLayout` is pure and picks the layout from the
  window's size alone: a strip under 104 points high (the line, with
  Previous, Play and Next beside it from 460 points wide and under the
  pointer below that), a card under 300 (cover, line, translation or next
  line, scrubber from 176), and above that the full `MacLyricsPanel` with
  the scrubber, transport and, from 460 high, the volume: in one column, or
  beside the cover when the window is at least 640 wide and wider than high.
  `MacFloatingLyricsView` places the player's own views by it; its lines come
  from `FloatingLyricsTracker` (apple-ui.md). Close and Open Now Playing show
  while the pointer is over the window; dragging it where there is no control
  moves it. It is a window of its own, so it has its own
  `MacPlayerArtworkView`. The Dock icon still reopens a closed main window
  while only the floating lyrics show.
  The menu bar is AppKit (`Mac/App/MacMainMenu`, installed by
  `MacAppDelegate`): the app menu (About, Settings… ⌘,, Services, Hide, Quit),
  File (New Playlist ⌘N; Sync Now, and Cancel while a sync runs; Close), Edit (the text commands), View (Home ⌘1,
  Library ⌘2 for the first library row the sidebar shows, Search… ⌘F, which
  opens Search and focuses its field; Back ⌘[ and Forward ⌘]; Show/Hide
  Sidebar ⌥⌘S; Show/Hide Now
  Playing ⌃⌘I, Lyrics ⌥⌘L, Queue ⌥⌘U, Floating Lyrics ⇧⌘L; Enter Full Screen ⌃⌘F), Playback
  (Play/Pause Space, Next ⌘→, Previous ⌘←, ten seconds on or back ⌥⌘→/⌥⌘←,
  volume ⌘↑/⌘↓ by a tenth, Shuffle ⌘S, Repeat off/all/one through
  `PlayerStore.setRepeatMode` with a hidden ⌘R item stepping through the
  modes, Go to Current Song ⌘L for its album, Like, the sleep timer), Window (Minimize, Zoom, the main
  window, the only window it lists, Native Player Debug…, and Bring All to
  Front) and Help (Aonsoku on GitHub). This layout and these shortcuts are the
  one menu bar of every client that has one: the iPad (`iOS/App/AppCommands`)
  and the Electron app on macOS (`electron/main/core/menu.ts`) lay out the
  same menus, but for Floating Lyrics, which Electron lacks; ⌘S and ⌘R match
  the web's player hotkeys. The app's items are titled through
  the Localizer and retitled when the language changes; the system's keep the
  system's titles (`MacSystemMenuText`). AppKit asks `validateMenuItem(_:)` as
  a menu opens and before a key equivalent acts, so titles, check marks and
  enablement are read from the stores at that moment, and the menu items
  themselves carry every shortcut. Go to Current Song, Back and Forward act
  only while the main window is key with no sheet, and Back and Forward not
  over Now Playing. The main menu (`MacMenuBar`) declines Space and
  Command-arrows while a text view is first responder, so they reach it and
  edit the text, and Space in sheets and panels, which keep it for their
  buttons.
  Settings (⌘,) is an AppKit window (`MacSettingsWindowController` in
  `Mac/App/MacSecondaryWindows`): an `NSTabViewController` with toolbar tabs
  whose panes stay SwiftUI, native system-styled grouped forms
  (`MacSettingsForm`): General, Appearance, Playback, Lyrics, and when signed
  in Server, Storage with its Cache Manager sheet, Cross-Device and Companion
  Server. Panes switch at once, and the last one chosen comes back
  (`mac.settings.tab`). Each pane is a `MacSettingsPane`: the window takes the
  theme's appearance (`ThemeRuntime.apply(to:)`) and `MacSettingsRoot` the
  matching `ThemeContext`, without overriding `.tint`, keeping native macOS
  controls on `AccentColor`. The panes omit mobile-only rows such as haptic
  feedback and the disabled iOS library-caching toggle.
  `Router.openSettings` maps requested pages to tabs (and opens the Cache
  Manager sheet for `.cacheManager`), or calls `aboutWindowOpener` for
  `.about`, which opens the About window (`MacAboutWindowController`, window
  `MacWindowID.about`, showing `MacAboutView`) as Aonsoku ▸ About Aonsoku does.
  Window ▸ Native Player Debug… opens `Mac/Debug/MacDebugView` (window
  `MacWindowID.debug`, `MacDebugWindowController`), which
  replaces iOS's shake gesture: Playback (what plays, transport, the queues),
  Info (buffer, connection, memory, version) and Logs (level, source and text
  filters, Copy and ⌘C, Clear), read every two seconds from `DebugDataProvider`
  and `NativeLogger`. `MacAppDelegate` keeps the app and playback running when
  the main window closes (`applicationShouldTerminateAfterLastWindowClosed` is
  false), brings the same main window back from the Dock
  (`applicationShouldHandleReopen`) and Window ▸ Aonsoku
  (`showMainWindow`), gives the Dock menu what plays with Play/Pause, Next,
  Previous and Like, and forwards activation to
  `AppLifecycleService.didBecomeActive` and `AppModel.didBecomeActive`.
  Resigning never goes to `didEnterBackground`: a Mac app keeps playing and
  drawing behind other apps, and the background transition would stop the
  coordination heartbeat and the published playback state. Termination shuts
  the audio service down (`AudioService.applicationWillTerminate()`).
  The Mac's system integration (storage locations, the Electron desktop app's
  downloads, Now Playing and the media keys, the coordination platform name,
  sleep/wake and network changes, the playback position through reloads and
  quitting) lives in `AonsokuKit` and is described with its seams in apple-services.md and under "Mac and Electron on one Mac" below.
  Differences from the iPad: the window buttons and Back in the toolbar,
  a collapsible sidebar, library links that push instead of selecting a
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
  and `report.txt`, signs out and quits. The `player-motion` scene reports the
  frame pacing (`MacFrameMonitor`: frames, hitches, missed frames, the worst
  interval) of opening and closing the player, switching its pages, idling and
  resizing, and captures a frame of opening and of closing. A relative `<dir>` lands in the sandbox
  container's `tmp`; the run keeps its credentials, the core's session and the
  coordination tokens in keychain items of its own
  (`KeychainManager.debugServiceSuffix`), since an ad-hoc signature changes
  with every build and must never read or replace the user's items. Run it sandboxed (`CODE_SIGN_IDENTITY=-`) and with
  `AONSOKU_DATA_ROOT` and `AONSOKU_DESKTOP_DATA` pointing at scratch folders: an
  unsigned build is unsandboxed and keeps its data in
  `~/Library/Application Support/github.realtvop.aonsoku`, and either build reads
  the Electron app's real folder unless the variables say otherwise.
  `Compatibility/`, `DesignSystem/`, `Features/`, `Resources/` and `Shared/`
  are synchronized groups shared by both targets, so a file added to one
  compiles for both; `iOS/` (the UIKit shell and player) is in the iOS target
  only and `Mac/` in the Mac target only. What must stay iOS-only in a shared
  folder is excluded from the Mac target by a per-target `membershipExceptions`
  set in `project.pbxproj`: in `DesignSystem/`, `DetailZoomTransition` and
  `PadNavigationChrome`; in `Resources/`, `CarPlaySceneDelegate`, the iOS
  `Info.plist`, `MediaSuggestions.intentdefinition` and `Assets.xcassets`.
  CarPlay, Siri media intents and the lock-screen artwork are iOS-only.
  A new iOS-only file in a shared folder breaks the Mac build until it gets
  the same exception and, when shared code uses it, a Mac counterpart with the
  same name; the player's platform-neutral pieces stay shared in
  `Shared/Player/`. `Mac/Shell/MacSharedChrome.swift` is the Mac's side of
  the iPad chrome the shared pages call (`PadNavigationChromeState`, page
  headings that report the toolbar's title) and holds the stack pages'
  window-toolbar pieces (`MacStackPage`, `MacFilterField`). Shared artwork zoom and iPad pointer
  highlights are iOS-only; their modifiers do nothing on a Mac.
  Mac-only files live in `ios/Aonsoku/Mac/`: `App/` (`MacAppDelegate`, the entry
  point; the main, Settings, About and Debug window controllers; the main menu;
  `MacRootViewController`, which crossfades restoring, sign-in and the shell
  and asks about account switches; toasts), `Bridge/` (`MacHostedPage`),
  `Shell/` (the SwiftUI split view, sidebar, stacks and account menu, their
  window-toolbar and sheet chrome, the back swipe, the controller hosting
  them under the player, desktop migration),
  `Settings/` (the Settings panes, Cache Manager sheet and `MacAboutView`),
  `Library/` (song table and playlist columns), `Player/` (the AppKit player),
  `Debug/` (the Native Player Debug window, and the DEBUG-only snapshot mode),
  its own `Info.plist` and `Aonsoku.entitlements` (app sandbox, outgoing
  network, and read-only access to the Electron app's data folder and to a
  folder the user picks), and an `Assets.xcassets` with the macOS app icon. The
  bundled Poppins is registered at launch by `BrandFont.registerBundledFonts()`;
  iOS lists the fonts in `UIAppFonts`. Each platform has its own root
  controller (`RootViewController` on iOS, `MacRootViewController` on macOS)
  over the same `SessionStore` and `AppModel` rules, so session, sign-in and
  account-switch handling behave alike.
  Screens do not branch on the platform. API gaps are closed by `app`-prefixed
  modifiers in `Compatibility/` (`ViewCompatibility`, `PlatformCompatibility`,
  `ScrollCompatibility`): `AppBindable` (SwiftUI's `Bindable`, because
  `Perception.Bindable` is obsolete from macOS 14), `appTitleDisplayMode`,
  the `.appTrailing` toolbar placement, `AppSheetStack` and `appSheetBar`,
  `appToolbarColorScheme`, `appURLField`, `appAutocapitalization`,
  `appSearchableDrawer`, `appSearchField`, `appFilterField`, `appPageToolbar`,
  `appResizableSheet`, `appShelfSnapping`, `appRefreshable`, `AppCarousel`, `appSafeAreaBar`,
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
  the `*` counts macOS 15 as new enough and the Mac build fails. `MacToastPresenter`
  shows toasts in a click-through floating `NSPanel` that follows the active
  `NSApp.keyWindow` (or its `sheetParent`, falling back to the main window;
  a `UIWindow` on iOS), so a toast stays above sheets and Settings windows; it hides while
  the app is in the background. It sits at the bottom: its capsule 12 points
  above the player bar, centered over the detail column, or above the open
  player's controls (the window's `toastBase`, which `MacPlayerView` publishes as
  the window, the sidebar, the bar or the player change), and 16 points above
  the bottom edge of a sheet, the Settings window or a window without a bar.
  Capsules slide in from below and leave downward; Reduce Motion fades them. Scroll observation uses the iOS 18 / macOS 15
  SwiftUI APIs on macOS; the UIKit observers (`LegacyScrollObserver`,
  `ViewUpdateLink`) exist only for iOS 16/17. The AppKit lyrics drive
  their own scroll view (`MacLyricsScrollView`).

## Mac and Electron on one Mac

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
    `AudioService.adoptPlaybackState` (stored for the core's one-time queue import,
    restored paused, with `aonsoku-media://` references), and the normal start of the account's stores; a failure signs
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
    and an offline-to-online step are not changes). Wake and path changes go to
    `connectionMayHaveChanged()`: a stalled radio stream's recovery retries now instead
    of after its backoff (an attempt under way is made again, neither using up an
    attempt); and `LibrarySyncStore` reruns a sync that
    failed or was interrupted, ignoring the five-minute throttle (offline,
    metered and signed-out states still hold it back). A healthy stream, a local
    file and playback that already gave up are left alone: only the user's play
    restarts a stopped song, however late the network returns. The call is
    ignored outside the active and foreground phases. Tests inject the events; nothing sleeps the machine.
  - *Position through reloads.* A reload replaces the player's item, and a
    player reports the time of the item it holds (zero until the saved position
    has been sought), so `AudioService.currentTime` keeps reporting where
    recovery will seek to while a recovery reload waits. `shutdown()` (called by
    `applicationWillTerminate()`) takes the player apart; song position is saved
    by the core, not by `AudioService`.

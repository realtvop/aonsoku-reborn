# Apple app UI (iOS / iPadOS)

The UIKit shell and player and the SwiftUI pages of ios/Aonsoku. The macOS target shares the pages (apple-mac.md); services live in AonsokuKit (apple-services.md).

## App shell, navigation, pages and Now Playing

- **Native iOS**: `ios/Aonsoku.xcodeproj` builds the iOS 16+ app and links
  the local `ios/AonsokuKit` Swift package. The app does not load the
  shared `src/` SPA or Capacitor. The lifecycle, the shell, the menus and
  the player are UIKit (`ios/Aonsoku/iOS/`); the pages are SwiftUI, hosted
  in the shell's stacks with `hostedPage` (`HostedPage`). `AonsokuKit` owns
  networking, persistence, playback, sync, downloads, coordination, settings,
  and observable stores. See `docs/ios-native-app.md`. `AonsokuKit` also
  compiles and tests natively on macOS 15 (see apple-services.md),
  and the macOS app target shares the pages (see apple-mac.md).
  Startup restores local settings and the session while
  `RootViewController` shows only the theme's page color, then opens Home
  directly for signed-in users or Login otherwise,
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
  While Home shows it reloads Recently Played every two minutes. Coming back
  to it (a page pushed over it closing) reloads a second later, after that
  page has gone: only Recently Played within two minutes of its last full
  reload, everything otherwise. Pins refresh when they change and on a full
  reload, not on every return. The carousel keeps its page on a return and goes
  back to the first album only when its albums change.
  `ios/Aonsoku/Compatibility` owns shared fallbacks for older-system materials,
  buttons, haptics and scroll observation. On iOS 16/17, scroll observation uses
  the existing UIScrollView's KVO and pan targets without replacing its delegate;
  frame sampling uses CADisplayLink before iOS 18 and UIUpdateLink thereafter.
  iOS 16 Home pages its featured carousel with native page tabs; shelves retain
  ordinary horizontal scrolling before the iOS 17 aligned-scroll APIs.
  From iOS 17 the carousel (`AppCarousel`) keeps its UIScrollView's own drag, and
  `CarouselSnapper` springs it into place from the release on (response 0.35,
  critically damped, at the finger's speed, one page at most); autoplay takes the
  same spring. It moves the scroll view through `contentOffset`, so do not add
  `scrollPosition` or a scroll target behavior to it on iOS. The selection is
  written only once a page settles, and whether it moves is not observed state,
  so that a drag rebuilds nothing. While the page resizes, as the sidebar opens
  or closes, it holds its page in every frame, and measures the pages by the
  width of their stack, which must stay a plain `HStack`: a lazy one estimates
  its width. The spring asks for 80–120 frames a second;
  `CADisableMinimumFrameDurationOnPhone` lets an iPhone go above 60. Other frame
  links ask for no rate, which leaves it to the system: ask only for short
  motions that follow a finger.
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
  On iOS 18+, album and playlist links open their page out of the tapped
  artwork, and the Back button and the router close it back into it, with
  `DetailZoomAnimator` (`iOS/Shell/`). One spring without bounce moves the
  page, its scale and the card around it, so the cover goes straight between
  the two sizes. No cover may grow past its larger end and shrink back in a
  transition: UIKit's own zoom does that on the way in (to about 1.3 times
  the page's cover on an iPad), so it carries only the swipe back. The
  animator transforms a view around the page, never the page's own view: a
  layout of the stack in the turn that starts a pop puts the page back at the
  stack's origin, which tore the cover from the artwork under UIKit's zoom.
  A closing page measures the artwork again in its first frames and follows
  it (`followArtwork`): in top-bar mode a pop to a tab's root moves the stack
  to another container in the turn that starts the pop, and the list gets its
  final safe area only in the layout after it.
  UIKit prefers a page's `preferredTransition` to the navigation delegate's
  animator, so `DetailZoomTransitions` (`DetailZoomTransition.swift`) sets
  `.zoom` only while the page rests (`pageDidSettle`), which also installs
  the swipe's gesture, and clears it for a pop no gesture drives
  (`prepareToClose`).
  UIKit's zoom learns that its page is in a stack only by running one of its
  transitions, and the push is ours, so its first swipe back dismisses the
  page instead of popping it: `HostedPage.dismiss` turns that call into the
  pop (`stackForSwipeBack(of:)`). Without it the swipe does nothing.
  The stack shows UIKit its `animationControllerFor` method only for a push
  or pop that has such an animator (`offerAnimator`). While a navigation
  delegate has that method, even one that returns nil, UIKit's own swipe
  back takes no touches once the last transition was not UIKit's push or
  pop, so the page an album closed onto could not be swiped away.
  `detailZoomSource` and `detailZoomDestination` mark the two album artwork
  slots. The live SwiftUI artwork surface (image, clipping, border and shadow)
  moves into the detail slot as the page opens and back to the source slot
  after a completed pop. It stays in detail on a cancelled swipe. Both slots
  provide rendered artwork. Playlist artwork uses transparent
  anchors. `AppNavigationLink` records each link push
  (`DetailZoom.noteLinkPush`); `RouteStackController` calls
  `prepareZoom(for:pushedOnto:animated:)` for each page it pushes. The whole
  page shrinks into the artwork and fades when its cover is not half visible,
  and fades in place when the artwork is out of sight. `AppWindow.sendEvent`
  keeps the last touch to choose between tiles of the same album. Popping
  goes back into that artwork, or into the same item's artwork nearest its
  old frame when a list recreated it. During a swipe back, playlist sources
  hide the artwork in front of the anchor until the pop ends or the swipe is
  cancelled. Only horizontal interactive dismissal (the swipe back) may begin;
  vertical drags still scroll and pull to refresh. While a page closes with
  no finger on it (the Back button, the router, or a swipe back once let
  go), `AppWindow.hitTest` sends touches that land on the stack to the page
  it uncovers. A link there opens its page without waiting for the pop: the
  push interrupts UIKit's swipe back (its zoom from iOS 18, its plain pop
  from iOS 26; `isSwipeFinishing`) and ends `DetailZoomAnimator`'s pop at
  once (`finishClosing(in:)`). For that the stack reports a pop of its own to
  the router as soon as it is certain (`reportPop`): at its start, or when
  the finger lets go of a swipe back. Reported at the end, it would also drop
  the page the link had added to the path. Menu and other
  programmatic navigation pushes normally, as does iOS 16/17.
  A link's push and the album page's Back button pop start in the tap's
  turn: `Router.navigate(to:)` and that button call `followPathsNow()`,
  which has each registered shell (`addPathFollower`, the iOS main shell)
  update its stacks at once instead of waiting for its `observe {}` run.
  Debug builds time each push and pop with signposts in Instruments' Points
  of Interest (`NavigationSignposts`, subsystem `github.realtvop.aonsoku`):
  the touch, the Push or Pop interval from the tap to the shown page, the
  shell's updates (from the tap and from its observers), making the page,
  preparing the zoom, the push or pop call, the page's layout for the zoom,
  the zoom's source lookup, the transition beginning and its first frame.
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
  The signed-in shell is UIKit (`iOS/Shell/`). `MainShellController` holds
  it under the player and picks it by system and window: from iOS 26
  `TabShellController`, one `UITabBarController`; before, `LegacySplitShell`
  in a regular-width iPad window and `LegacyTabShell` elsewhere. Every tab
  or sidebar row has its own `RouteStackController`, a
  `UINavigationController` that follows the router's path for that tab
  (`follow(_:animated:)`) and whose root and pages are hosted SwiftUI
  (`ShellEnvironment.makeRoot(for:header:)`, `makePage(for:in:)`).
  On iOS 26+, iPhone has Home, Library and a `UISearchTab`, minimizes the
  tab bar on scroll down and docks the mini player in the native bottom
  accessory. iPad uses the same controller in UIKit `.tabSidebar` mode with
  `sidebar.preferredLayout = .overlap`, so tab content renders full-bleed
  underneath the translucent Liquid Glass sidebar. In landscape, a view pinned
  to UIKit's `contentLayoutGuide` is laid out inside the sidebar's animation
  (`animator.addAnimations`) and a continuous `UIUpdateLink` reports its
  onscreen frame every frame of the transition; the completion lays the
  guide out and resamples it. Every tab's stack, not only the selected one,
  takes that frame as its horizontal safe area on both open and close, so a
  stack a selection or a move between tabs brings on screen already makes
  room. UIKit itself gives a container beside the docked sidebar the
  sidebar's width as safe area, and an off-screen container keeps the safe
  area it last had, so an off-screen stack is measured against the shell
  inset by that kept safe area; measuring against the shell alone counted
  the sidebar twice (UIKit's and ours) for the first frame back on screen.
  Each container also applies the last column synchronously whenever its own
  safe area or bounds change, as when UIKit first gives it the sidebar, so
  the correction never waits for the next column update or an unrelated
  animation. A
  portrait window keeps the full content width while the sidebar floats over
  it. The artwork palette and the detail band
  show the cover's color at once, with no fade of their own: the page's
  opening transition carries it in, and the palette's arrival never
  animates layout. Detail pages (album, playlist, artist, Companion item)
  draw their first frame with `ArtworkProvider.immediatePalette(for:)`,
  the cached palette or one taken synchronously from a decoded image of the
  cover already in memory (the card or sidebar cover just tapped), so the
  band is in place as the page opens; it never downloads.
  Before scene deactivation, the tab controller captures the selected page's
  vertical scroll position. It corrects UIKit's inset-driven offset changes
  synchronously through reactivation so the app switcher snapshot and the live
  page show the same content position.
  Home, Library and Search
  stay in the top bar and in compact windows. In top-bar
  mode, the active sidebar category or playlist appears immediately before
  Search. A pushed page uses that slot for a temporary title tab, which
  takes over the existing stack: `TabShellController` moves the tab's
  `RouteStackController` into the title tab's container and back, so its
  pages and swipe back survive. A link, `dismiss()`, `navigate(to:)` or a
  tap on the stack's own tab changes the router's path; the shell's update
  switches between the two tabs first and only then has the stack push or
  pop, so the stack moves while no transition runs and the bar changes
  along with the page. The Back button, its menu and keys work the same
  way, although a stack reports a pop it makes itself to the router only
  once it has started: the stack's pop overrides first ask the shell
  (`RouteStackShell.stack(_:shouldTakeOverPopTo:)`), which turns such a pop
  into `Router.popPath(of:toDepth:)`, so the router goes back first, the
  stack moves at once and pops there, as for a tap on the tab. A pop a
  gesture drives goes ahead in UIKit, and the stack tells the router once the
  finger lets go. Only an active gesture in the page that goes, or a pan or pinch
  elsewhere in the stack's view (its bar aside) or around it, counts: the
  Back button's own touch, which its glass, the page's host and the window
  follow too, never does. An update that arrives in the middle of a switch
  waits until the switch is done instead of undoing it. A swipe back
  retitles the tab once the finger lets the page go and moves the stack to
  its root's tab once it is done, since moving it earlier would cancel the
  gesture.
  The open sidebar starts with Search and Home, followed by Library categories
  and Playlists, including Create Playlist, playlist context menus and swipe
  actions for owned playlists. It hides the Library overview row. The sidebar's
  Edit mode orders and hides Library categories (UIKit `allowsHiding` tabs in a
  reorderable group on iOS 26+; before, the `LegacySplitShell` sidebar's Edit
  button, which shows a checkmark on each category it keeps).
  `ContentSettings.libraryOrder` and `hiddenLibraryCategories` store that layout
  (Radio keeps `hideRadiosSection`);
  the app's settings override UIKit's own saved customization, and the Library
  overview follows them too. Opening the sidebar from the Library overview root
  selects the last kept Library category, or the first one. A category shown
  while a sheet dims the open sidebar appears once the sheet closes, so its row
  gets the sidebar's monochrome styling. Opening it over a pushed Library page
  preserves that page. Playlist tabs and hosts are cached by playlist ID.
  On iOS 16–18, regular-width iPad uses `LegacySplitShell`, a
  `UISplitViewController` whose collection-view sidebar has the matching
  sections and whose detail column shows the selected row's stack, while
  iPhones and compact iPad windows use `LegacyTabShell`, a classic
  `UITabBarController` with Home, Library and Search, whose stacks end above
  a layout-only mini-player slot.
  Both iPad sidebars show playlist cover thumbnails from the shared artwork
  cache, with a playlist symbol when artwork is unavailable. Top-level Library
  links select the corresponding row.
  Back from the destination root restores the source stack until manual tab
  selection clears that history. Playlist links push onto the current stack
  like album links, keeping the native Back button, the swipe back and the
  top bar's inline navigation items; only the sidebar row itself opens a
  playlist as its own tab. `Router` keeps a path per
  tab and transfers the selected sidebar stack into Library at compact width
  (Discovery keeps its own tab on iOS 26+).
  At regular iPad width, manual tab selection resets both the previous and
  newly selected tab paths to root.
  While an iPad window changes between compact and regular width, UIKit
  selects a tab of its own (it mixes up the positions in
  `compactTabIdentifiers` and `tabs`, whose orders differ) and reports it as
  if the user had. `TabShellController` ignores selections until the width
  has settled (`isAdaptingWidth`) and goes back to the router's tab and path.
  Only the selected stack's player slot reports where the collapsed player
  docks. The search text
  lives in `Router.searchText` (Return counts `searchSubmissions`); `SearchView`
  owns the query and attaches the field through `appSearchField`, so no other
  page gains one. Typing debounces and submitting searches immediately. Pages
  that filter their own list use `appFilterField`: a navigation drawer that
  collapses on scroll at compact iOS widths, the Search page's full-width
  `FullWidthSearchBar` in a regular-width iPad window, where it stays below
  the bar while the list scrolls
  (`appPinnedTopBar`), and the search field of the Mac window's toolbar
  (`MacFilterField`).
  `ShellEnvironment` holds a window's `PadNavigationChromeState`,
  `TabWindowState` and `NowPlayingState` outside the stacks; every hosted page
  of the stacks (`ShellPage`) reads the first two from its environment. The
  tab controller, its containers and the stacks keep clear backgrounds, so
  content fills the full viewport. Each `RouteStackController` draws a
  `StatusBarBlurView` above its pages and bar: a fading blur inside the
  window's top safe area when that inset is positive, using a native `.soft`
  `UIScrollEdgeEffect` on iOS 26+ and system ultra-thin material on earlier
  releases, while its pages hide their native top scroll edge
  (`appStatusBarScrollEdges`). Login draws the same blur itself
  (`appStatusBarBlur`). On iOS 26+ in compact windows and in iPad top-bar mode,
  `PadNavigationChromeState.usesSoftTopEdge` hides the stack blur and enables
  the page's native `.soft` top edge under the navigation controls.
  `appSafeAreaBar(edge: .top)` uses `safeAreaBar` so pinned controls extend
  the blur. The offline capsule uses it too (`appBannerInset`); it also shows
  while the server does not answer (`NetworkMonitor.canReachServer`). The navigation controls
  have a transparent bar background. On iPadOS 26+, Library lists and playlist
  details align their native navigation button row with the floating tab capsule
  in top-bar mode. This includes playlists opened as tabs and pushed pages.
  The navigation bar extends below its buttons. These pages reclaim
  that vertical space on the stack's top view controller (`additionalSafeAreaInsets.top`).
  Both follow the stack's own push or pop, not the router's path: the bar moves
  along with the transition, following a swipe back as the finger moves (the
  stack reports the pop as it begins), and only the page that comes gets the
  space.
  The player retains its bottom scroll edge effect.
  `DetailHeader` applies
  `backgroundExtensionEffect()` on iOS 26+ so scroll-hosted color bands extend
  underneath the sidebar. Top-bar mode hides root and list
  titles and subtitles while keeping `AccountButton` on root pages. Opening the
  sidebar draws a leading Poppins heading over the existing navigation band
  for Home and Library lists (`TabShellController` observes the shown
  stack's `UINavigationBar` frame and publishes its band as
  `PadNavigationChromeState.sidebarTitleBand`, moved up to the top safe area
  while a transient top-bar offset still holds the bar lower, so the heading
  aligns on first open). Large headings align visually with the
  sidebar's top buttons. Each heading follows the scroll offset
  out of view without changing the scroll layout when sidebar visibility changes.
  The Home and Library overview stacks each give their root a
  `ScrollingRootHeader`. Their scroll observers stay mounted across iPad
  width changes. At compact width each uses its own navigation bar frame
  measured by `RouteStackController` (`compactTitleBand`). The trailing
  account button follows the title's scroll distance and scrolls out with it.
  On iPadOS 26+, `MainShellController` measures the horizontal safe area
  adapted to the window controls (`titleSafeEdges`). Custom headings account
  for the space already cleared by the sidebar without moving the page.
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
  On a Mac (`Layout.movesPlaylistSongsInPlace`, true only there), the songs of
  an editable playlist (not Favorite Songs, two songs or more) move by
  dragging them on `PlaylistDetailView`: its `ForEach` has `onMove` there and
  nil on iPhone and iPad, so a long press on a touch screen only opens the
  row's menu. Rows
  are keyed by position at load and song ID (`PlaylistSongRowItem`), so repeated
  songs move on their own and a reload that keeps the order keeps the rows; the
  Mac selection, which holds positions, follows its songs. A drop moves the rows
  at once and saves with `PlaylistsStore.saveDraggedOrder`, one save at a time:
  drops during a save only move the rows, and the latest order is sent once it
  ends. That store call leaves `revision` alone, and reloads while saves run
  keep the page's order, so the rows never jump back mid-sequence;
  `finishDraggedOrder` then reloads the playlists and bumps `revision`, and the
  page reads the playlist again without a toast. A failed save brings back the
  last order the server took, toasts `playlist.form.changed` for
  `PlaylistChangedError` or `playlist.reorder.toast.error` otherwise, and the
  same reload brings the server's. The playing queue is not touched.
  On touch screens (iPhone and iPad at any width) the Edit playlist form puts
  them in order instead; there is no separate Edit order. Whoever presents
  `GlobalSheet.editPlaylist` passes `editsOrder`: `PlaylistMenuItems` and the
  Playlists swipe action pass `!Layout.movesPlaylistSongsInPlace`, the UIKit
  sidebar menus and swipe action (iOS only) pass true.
  `PlaylistEditorView` in `.edit(_:editsOrder:)` mode, for a playlist of two
  songs or more, then shows the songs below the name, comment and
  visibility sections: `onMove` rows (handles on iOS through
  `appAlwaysEditing(_:)`, set on the form only then; rows without `onMove`
  get none, so the fields edit as usual) keyed by position and song ID, so
  repeated songs move on their own. They load with
  `LibraryRepository.refreshedPlaylist` (`Library.refreshPlaylist`) when the
  form opens; while they load or after a failure (a spinner, or
  `ErrorStateView` with retry), Save sends only the fields. The form's one
  Save calls `PlaylistsStore.update`, unless the fields equal the ones it
  saved last (a retry does not send them again), then, only when the order
  differs from the loaded one, `PlaylistsStore.reorder`
  (`Library.reorderPlaylist`, one `createPlaylist?playlistId=` request). The
  core writes nothing unless the songs are a permutation of the server's; the
  repository maps its `playlistChanged` to `PlaylistChangedError`, and the
  store reloads and bumps `revision` either way. All saved toasts
  `playlist.form.edit.toast.success` once and closes; failed fields toast
  `playlist.form.edit.toast.error`, `PlaylistChangedError` toasts
  `playlist.form.changed` and reloads the songs, any other order failure
  toasts `playlist.reorder.toast.error`, and the form stays open each time.
  A changed order also stops the sheet from being swiped away.
  At regular iPad width, Search shows a full-width search field with no page
  heading. On iPadOS 26+ on the Search root, the empty navigation bar stays
  hidden in both sidebar and top-bar modes: with the sidebar open, the field
  occupies the top navigation band centered vertically in the same row as the
  sidebar buttons; in top-bar mode, it sits directly below the floating tab bar.
  Account access moves to
  `SidebarAccountBar` at the bottom of the sidebar (`sidebar.bottomBarView` on
  iOS 26+; before, a bar over the bottom of the `LegacySplitShell` sidebar,
  whose list insets its content by the bar's height). The account name uses
  the sidebar rows' body text size. The iOS 26 footer includes its actual
  bottom safe-area inset in its fitting height and keeps the row above it. It
  uses a native `UILabel` for the name so the sidebar list's system `.soft`
  bottom scroll edge effect can blur scrolling menu text beneath it. The
  older split-view sidebar uses a thick material behind the row.
  Album, artist and
  playlist detail bars show only navigation controls in both modes and keep a
  header-aware toolbar color scheme.
  Home and Library keep the iPad top bar visible while scrolling. Only the
  window's top safe area blurs on these roots. Each hides its native top edge
  and draws `StatusBarBlur` when the stack does not. Pushed pages retain
  their normal scroll edges.
  The player is UIKit (`ios/Aonsoku/iOS/Player/`). `MainShellController`
  keeps one `NowPlayingContainerController` above the shell for the
  scene's life. It owns the collapsed player (`MiniPlayerView` or
  `PadPlayerBarView`), the full player (`NowPlayingContentView`), their
  shared background (`NowPlayingBackgroundView`), the one Liquid Glass
  surface and the sole cover (`PlayerArtworkView`). `NowPlayingState`
  (`Shared/Player/`) holds the page selection, the dock and the wide layout;
  `Router.isNowPlayingPresented` remains the presentation authority. The
  shell places layout-only dock views that write the collapsed player's
  window frame to `NowPlayingState.dock` (`PlayerDockLayout`), and the
  container draws the mini player or bar, its glass and the cover there.
  While the player is open the container's light status bar wins.
  On iPad in regular width (`MainShellController.usesPadBar`) the collapsed
  player is `PadPlayerBarView`, a floating Liquid Glass bar after Apple
  Music's iPad bar rather than the accessory mini player:
  Shuffle/Previous/Play/Next/Repeat, the song's artwork and metadata, then
  Favorite, More, Lyrics, Queue and Devices (fewer actions in narrow bars).
  Play is a plain primary-colored Play/Pause symbol and active modes carry
  the web player's dot. Lyrics and Queue open Now Playing on that page.
  `PlayerTrackPager` drives horizontal song paging for the mini player and
  for the artwork and metadata area of the iPad bar. Drag left for the next
  queued song or right for the previous song in history.
  `PlayerPressRecognizer`, on the collapsed glass, grows it (mini player or
  iPad bar) by 10pt from the moment a finger touches it anywhere, whatever
  the finger then does, and keeps a quick tap's growth for at least 180ms.
  It never recognizes, so it never delays, cancels or prevents the buttons,
  paging and context menu beneath it. An upward pull opens Now Playing as
  soon as it reaches 40pt, without waiting for release; a shorter upward
  flick opens it on release. A pull that began in the system's bottom-edge
  zone (the bottom safe area, at least 20pt, and 12pt above it) may be the
  home or Control Center swipe, so it opens only on a clean release, never
  at 40pt. Nothing opens while the scene is not foreground-active; when it
  resigns active the press is cancelled, and a player a press opened less
  than 0.6s before closes again. The growth is one scale about the pill
  applied to the glass, controls and the shared artwork.
  The song context menu (`UIContextMenuInteraction` on the glass) uses the
  whole collapsed capsule as its source, including the glass, shared artwork
  and playback controls. Its preview (`PlayerMenuPreviewController`) is a
  compact artwork and metadata card. Every now-playing menu on iOS and
  iPadOS is `PlayerMenus.nowPlaying`: Like, Download and Add to Playlist in
  one row; the sleep timer, Skip when shuffling, Lyrics settings and
  Floating Lyrics (where Picture in Picture is supported); then
  Get info and the links to the album and artist, with their names as
  subtitles. A menu that opens upward shows this order reversed. Lyrics
  settings has the source of the loaded lyrics as its subtitle, with the
  service a custom server names, as in "Custom · 网易云音乐"
  (`PlayerTitles.lyricsSource`, also the line below the lyrics); lyrics load only while the player or
  the floating lyrics are open, so it has none before that.
  The iPad bar's More button (`PadPlayerMoreMenuButton`, a `UIButton`)
  opens the system menu. Its highlight and dismissal previews are a clear
  sliver 12pt above the capsule, so the menu grows above the bar and the bar's
  glass stays in place. On iPadOS, the container dims the compact artwork and
  shows a Now Playing expansion icon on mouse, trackpad or Apple Pencil hover.
  In regular width each shell stack (`RouteStackController`) keeps a
  layout-only `PlayerBarDockSlot` at its bottom for window-frame measurement
  only, while each hosted page applies `padPlayerBarInset()`
  (`iOS/Bridge/PlayerBarInset.swift`: `safeAreaBar` on iOS 26+,
  `safeAreaInset` earlier) so scroll views and lists keep full-bleed
  scrolling, the `.soft` bottom scroll edge effect on iOS 26+, and bottom
  clearance above the floating bar. The slot measures the main content
  column in window coordinates (`UITabBarController.contentLayoutGuide` on
  iOS 26+, the safe area earlier) so the bar stays centered inside the
  unobscured content column. The bar targets 85% of the column when the
  sidebar is docked (660–900pt) and, when it is hidden, 90% in a portrait
  window or 64% otherwise (600–900pt), with at least 16pt of clearance on
  each side. With a home indicator the bar rests on the bottom safe-area
  edge, so the indicator sits as far from the bar as from the screen edge;
  without one it keeps 12pt. While a sidebar floats over the page
  (portrait), the bar keeps the full window's content width and is marked
  `isCovered`, dropping it below the window. On iOS 26+, closing restores
  the frame from the full window even before UIKit resets
  `contentLayoutGuide`. The sidebar animation completion resamples the frame
  even if the slot's layout did not change. The bar's moves between places
  use their own 0.35s spring. `PlayerBarLayout` is the bar's only geometry
  source: the bar and the container's compact artwork frame both read it,
  never a measured view.
  On iOS 26 and later, `TabShellController` puts a layout-only
  `PlayerAccessoryDockMarker` directly in `UITabAccessory` in compact width
  and removes the accessory in regular width. The marker reads its placement
  from UIKit view traits and centers at most 36pt of mini-player content
  inside the measured accessory frame. On iOS 16–18 a
  `LegacyMiniPlayerDockMarker` above the tab bar is the mini player's dock.
  Full-screen pages and pinned queue headers share one solid background rule:
  the cover's RMS average color blended at the configured intensity over the
  selected dark theme background, matching the web player's color treatment
  while retaining the native player's light controls.
  `NowPlayingBackgroundView` blends these colors into one opaque fill shared
  by the surface and pinned headers (`NowPlayingFillSource`).
  The full-screen background and page content (including opaque pinned headers)
  composite together in one fade group before fading toward the glass during
  dismissal, so headers cannot remain as solid rectangles over a translucent
  player surface. The shared artwork stays outside that fade group.
  The queue hides system scroll-edge effects and uses a top/bottom
  marquee-style edge fade gradient mask; its width matches the playback
  scrubber, extending directly to the top of the progress bar. Palette
  changes animate the fill without inserting or removing color layers.
  The system accessory reserves space and reports native geometry only.
  The marker hides the immediate host of the public
  `UITabAccessory.contentView`, leaving tab bar layout/minimization intact.
  A passive `UIUpdateLink` samples the accessory's presentation-layer frame
  during native minimization. The mini player, sole cover and glass follow
  that frame; compact controls interpolate with its width instead of
  switching layouts immediately or starting a separate animation. The
  marker keeps its last valid frame while accessory hosts are recycled, so
  a closing player cannot lose its target.
  The container owns the sole Liquid Glass surface (`UIGlassEffect` on
  iOS 26, a material before); its frame and corners animate together with the
  player into the final pill, so no stationary accessory glass remains
  underneath during a transition.
  Interactive expansion/collapse changes only its Y offset at the full
  viewport width, through one `UIPanGestureRecognizer` on the surface.
  Downward pans start anywhere on the surface except the progress/volume
  slider touch targets; horizontal pans do not dismiss it. Lyrics must be at
  their top before a pan can dismiss; the queue keeps its own
  history/upcoming scroll gestures, except that its current-track row can
  start dismissal while settled at the top anchor. A pan that dismisses
  cancels the touched scroll view's own pan and restores its offset. A
  release commits past 100pt, or past 12pt at 500pt/s downward.
  Full-screen progress and volume use the app target's pinned
  `realtvop/slidercontrol` Swift package (`ProgressSliderControl` and
  `VolumeSliderControl` from `SliderControl`). Progress uses
  `.progressLabels`, with elapsed/remaining labels and the quality badge in
  its independently sized center slot, and seeks on release. Volume uses
  `.volumeIcons`, including inertia and elastic limits, with coalesced store
  updates and an exact trailing value. The full-screen slider follows local
  system volume changes with a 180ms ease-out, retargeting from its current
  value on each change. Touch interrupts the animation and Reduce Motion
  applies the value immediately. After the trailing write, local volume
  resumes following the system. Only a remote target holds the drag value
  for its delayed response.
  Opening, closing and a cancelled pan's return run on
  `PlayerTransitionClock`, a display-link spring with a completion. Each frame
  mixes the geometry captured when the transition began with the live target
  (the expanded cover's frame and clipping viewport, the accessory's frame),
  so late measurements retarget the motion instead of restarting it. A newer
  transition replaces the older one and its completion.
  A queue cover that is already offscreen stays hidden throughout collapse
  and reappears only in its settled mini slot.
  While the finger is down, artwork keeps its expanded size and moves only
  with the container. Only a committed release retargets it to the mini player.
  A stationary full-viewport `PlayerCornerProbe` resolves the screen/window
  corner radius through iOS 26's public concentric corner APIs. A surface
  that reaches the top of the viewport (fully open) has square corners, as
  the SwiftUI player's did; once it moves down, rounded
  viewports keep that radius throughout the Y slide; earlier systems and
  square viewports grow from 0 to 32pt over the first 96pt of downward
  movement. After release into a committed dismissal, one surface mask view
  morphs into the pill's bounds while the cover retargets its mini slot; a
  canceled drag restores the whole expanded container. The same mask
  encloses background, controls and artwork throughout, without recreating
  the image view.
  The container renders one persistent `PlayerArtworkView` at large
  resolution in both compact and expanded states. The mini player and iPad
  bar reserve its thumbnail space. The full player reports where the cover
  goes (`NowPlayingArtworkTarget`: frame, shadow, clipping and whether it is
  offscreen) from its cover, lyrics-header and queue-row slots.
  A Companion preview's cover carries `CompanionPreviewBadgeView`: its
  source's icon in a circle at the bottom-right corner, labelled with
  `companion.preview.from`, or the Discovery tab's symbol
  (`CompanionSymbols.discovery`, `companion.preview.label`) when the source
  is unknown or has no icon (companion-server.md §9). The one `PlayerArtworkView` (bar, mini player,
  full player), the queue rows and the menu preview all show it without
  another current-track image; it scales with the cover's side between 14
  and 32pt, keeps clear of the rounded corner, and has no animation of its
  own. Only a song of the library can be a favorite: `PlayerHeartSlot`
  (`Shared/Player/`) gives the place of the current song's heart Add to
  Library for a source's song (a plus, a ring whose press offers to stop, a
  check, a warning, a retry; dimmed where the server cannot add, which a
  press explains), and the heart of the library's own copy once it arrived.
  Previews hide the other library-only actions: `SongMenuItems`'
  favorite, playlist, Play Next, album, artist, info and download, the iPad
  bar's More menu (sleep timer and Add to Library), lyrics selection, and the replacement
  dialog's Play Next.
  Only the artwork shares geometry between layouts. Full and compact
  controls have independent layouts anchored at the container's top;
  the background fades with downward movement and becomes transparent in
  the pill. Cover transitions use the container's zero-bounce timing.
  The slots drive the image's position, size, corner radius and shadow,
  including paused scaling (`PlayerMotion.pausedCover`) and interactive
  collapse; never add separate current-track images to them.
  Full-screen layouts share one compact transport/slider layout
  (`TransportControlsView`, scale 0.85, with 6pt base vertical transport
  padding that opens proportionally on tall regular-width portrait windows so
  the controls breathe instead of packing at the bottom). `NowPlayingState`
  stores the landscape panel in app
  preferences and restores it if the first opening after launch is in
  landscape.
  An iPhone turns only while the full player is open. The target's iPhone
  orientations stay portrait (so launch is upright) and
  `AppDelegate.application(_:supportedInterfaceOrientationsFor:)` answers
  from `SceneDelegate.allowsLandscape`, which the container sets once the
  open player has settled and takes back once it has docked: a player closed
  on its side docks first, and then the window turns upright. Meanwhile
  `MainShellController` keeps the covered shell compact, as large iPhones
  report a regular width on their side.
  Low, wide windows (`NowPlayingMetrics.usesLowLayout`: under 600pt high, at
  least 560pt wide and 1.3 times wider than high) use the low layout
  (`NowPlayingLowLayout`) on an iPhone on its side and in a flat iPad window
  alike; it goes before the wide layout. The cover keeps the left on every
  page and only the column beside it changes: the cover page has the title
  row, scrubber, transport and, just above the page buttons, volume; over
  lyrics the same title row rests at the column's top; the queue's
  current-song row has no artwork slot and full-size metadata, so it matches
  that title row, which travels between its places (`LowPageTransition`, on
  the cover's clock) and hands over to the queue's row on arrival. The layout
  spans the whole window with the grabber at its center: only the cover and
  the column keep clear of the safe area. Lyrics hide just the page buttons.
  Regular-width landscape windows at least 900pt wide use the wide layout
  (`NowPlayingColumns`) to reserve both columns across all pages. The
  playback column keeps the same cover slot, song metadata, scrubber,
  transport and volume. It slides horizontally between centered and split
  positions on a velocity-preserving `PlayerSpringValue`, and the cover takes
  the same offset and spring. A wide page change starts no cover move of its
  own: every slide frame places the cover from the column's current offset,
  and the cover's own moves (the paused shrink) mix relative to the column,
  so it stays locked above the title and controls, and snaps with the column
  under Reduce Motion or a resize. On iPad the container uses the window's last
  active bounds and safe area when its view reports a conflicting aspect
  ratio during scene restoration, outside an active rotation. During
  `viewWillTransition(to:with:)`, the container lifts the surface mask when
  stationary, animates the cover frame, clip, corner radius and shadow with
  UIKit's rotation transition, and crossfades metadata between layouts and
  queue snapshots across staggered keyframes so titles never double-draw. Opening or
  closing the side panel from the full-screen player's controls animates the
  playback column. The grabber and bottom actions stay fixed; both action
  groups sit the same distance in from the window's sides, the first glyph
  on the left lining up with the split playback column's title and controls
  and the last glyph on the right mirroring it.
  Switching between Lyrics and Queue only animates the right panel. Wide
  lyrics scrolling keeps playback controls visible. The wide transport puts
  icon-only Shuffle and Repeat at the ends of the playback row. The wide
  queue opens at a stable row between History and the upcoming sections.
  Continue Playing is a pinned section header, showing the source name
  when available. The wide queue has no top edge fade, which would fade
  its pinned headers; their fill fades out over its last 18pt instead, so rows
  fade in as they leave it. A trailing spacer gives short queues room to reach the
  opening position. That row is magnetic like the compact current track: a
  release within 44pt of it into History returns to it, while one further
  in settles with Continue Playing below the viewport. Upcoming rows scroll
  freely. Compact queues keep the playback mode controls. Reduce Motion
  positions the column immediately and fades the right panel. On compact
  layouts, `NowPlayingCompactLayout` positions the cover/lyrics metadata and
  the cover slots above those controls. The metadata stays mounted.
  On compact page changes, each metadata row (title, artist, Favorite and More)
  moves and fades as one unit on the artwork spring (`PlayerMotion.pageTransition`).
  Cover <-> panel transitions mirror each other: the cover row rides directly
  beneath the artwork's bottom edge (`artwork.maxY`), fading out as the cover
  shrinks and fading back in beneath the expanding cover on return, while the
  compact header row fades in and out in place beside the thumbnail. Direct
  switches between Lyrics and a pinned Queue crossfade the header in place
  without vertical bounce. Reduce Motion keeps all text in place with linear
  crossfades.
  Compact lyrics and queue rows synchronize with the same artwork clock:
  entering panels wait until the cover clears the top area before rising and
  fading in; leaving panels fade downward ahead of the expanding cover. The
  queue table moves inside a fixed clipping viewport without changing its
  scroll offset, and its current-song cell compensates for the move so its
  artwork slot and actions stay aligned.
  Page buttons (`NowPlayingPanelButton`) animate their selection appearance
  while staying bottom-aligned. In the compact footer the outer glyphs (Lyrics,
  Queue) line up with the controls' edges and the middle buttons share the
  space between them. The footer uses its intrinsic height
  directly, so cover metadata grows upward without a measured-height
  feedback pass shifting the buttons during page changes.
  `NowPlayingState.panel` is the single page selection and derives the
  artwork destination synchronously; the full player asks for the cover's
  move before its layout changes, so the move starts where the cover is.
  The player opens with the selected page already in place. Lyrics/queue
  panels exist before their first switch; lyrics preserve scrolling and
  hidden lyrics stop following playback. Hidden content loses hit testing
  and accessibility immediately. Reduce Motion uses short linear fades
  without content movement and a short linear artwork transition. Page
  selection and cover moves animate only through their own reveal and
  springs, never an enclosing animation block.
  In the portrait or low full-screen lyrics page, an upward pan at 450pt/s slides
  the footer (progress, transport, volume and bottom actions) out and expands
  the lyrics viewport. A downward pan at the same speed or a tap restores it.
  The first natural playback-following scroll after opening the lyrics page
  also hides the footer. Entering a different panel or reopening the player
  resets this trigger. Initial positioning, seeks, resizing and scroll
  deceleration skip it. The footer stays mounted to retain slider state,
  with hit testing and accessibility disabled while hidden. Reduce Motion
  fades the footer. A pan starting on lyrics while the footer is hidden
  can recover it at the top of the lyrics without dismissing the player.
  The compact queue (`QueuePanelView`) is one `UITableView` matching the
  progress bar width and extending directly to its top edge: history, a
  current-track metadata row with the cover's slot, then the upcoming
  section with pinned mode/title controls. Rows start hidden in the compact
  layout and follow queue activation. A pinned header moves and fades with
  its background. The entire live table hides when Queue is deselected, even
  if history is still scrolling. Leaving Queue captures a clipped snapshot:
  pinned exits draw the upcoming rows below the current song falling and
  fading as the cover expands, and scrolled exits fade the visible list out
  with an edge mask.
  Cover/lyrics metadata stays mounted. It gives up visibility, touches and
  accessibility while the queue owns that row, so scrolling also starts on
  its buttons. The same artwork follows the slot on every frame during
  dragging and deceleration.
  A persistent rectangular clip view bounds queue artwork to its viewport
  vertically (leaving 16pt of top shadow headroom while the header cover rests,
  tightening to the viewport edge once scrolled), while spanning the full player
  width so the cover's shadow can extend into the page margins. It expands to
  the full surface on other pages; never replace the artwork's clip or let a
  scrolling cover paint over transport controls.
  Every compact queue entry, including reopening fullscreen with Queue
  selected, positions the current track at the top. The queue registers a
  synchronous preparation callback (`NowPlayingState.prepareQueueForPresentation`)
  that resets its offset before selection, so the cover's top-row
  destination is known before the first frame. It keeps its rows' native
  rubber banding, moves and swipe deletion.
  Slow/settled releases within 44pt snap to the current/upcoming boundary.
  Moving more than 44pt into history instead settles with the entire current
  row below the viewport; measured leading space makes this possible even
  for short histories. Coming back out of History works the same way round:
  `QueueScrollAnchors.Rest` keeps the side the queue last rested on, and
  leaving it by more than 44pt reaches the current track. A panel-owned
  display link drives the offset with a 380ms cubic ease-in/out, keeping
  artwork and metadata in step even when the row is recycled. New touches or
  leaving Queue cancel the animation; Reduce Motion settles immediately.
  Fully hidden rows leave history free to scroll normally.
  `QueueScrollAnchors` owns the measured destinations.
  Snap/mode-button selection feedback uses `context.haptic` and respects
  the playback haptics setting. Queue list pans stay within the list,
  except downward pans starting on the current-track row while it is settled
  at its top anchor. That row cancels the table's pan and dismisses the
  player; other rows continue to browse history. The grabber also dismisses
  the player.
  Toasts (`ToastWindowController`, a pass-through window per scene) sit
  bottom-centered 12pt above the collapsed player (mini player, iPad bar or
  the iOS 16–18 mini player), or above the bottom safe area and tab bar
  with no song. The container publishes that edge through the scene's
  `ToastPlacement` as the bar moves, minimizes and rotates; while Now
  Playing is open, toasts sit above its progress bar and transport, or above
  the bottom safe area while lyrics hide them. They slide in from below and
  leave downward; Reduce Motion keeps the plain fade.

## Companion Server screens

- `Features/Companion/` holds the screens over `CompanionStore`, shared by
  iOS and the Mac and hosted like every other page. `CompanionView`
  (`AppRoute.companion`) is Discovery's root, which only browses and
  searches (`CompanionDiscoverView`). With no server set up the root is the
  connect form; while the server is checked or unreachable it shows
  `CompanionUnavailableView`, whose button opens Settings.
- Runs, Files and Settings are pages its toolbar pushes
  (`AppRoute.companionPage(CompanionPage)`, built by `CompanionToolPage`,
  never `.discover`). Runs carries a count of the runs under way that the
  store knows (`runs` overlaid with `liveRuns`; the root loads the list once
  while workflows are on) and Settings the plugin update count, both
  `CompanionCountBadge`. On the Mac they are window toolbar items.
  `Router.companionPage` is the Discovery page on top of the current stack.
  `Router.openCompanion(_:)` opens Discovery: it selects the Discovery tab or
  section where the sidebar lists it, otherwise it uncovers or pushes
  `.companion` on the current stack, then pushes the page asked for (nothing
  for `.discover`). Without a server the root is the connect form, so the
  account row opens `.discover`. Each folder of Files is a page of its own
  (`.companionFolder(path:reveal:)` over `.companionPage(.files)`, the music
  folder); its filter and scope live in that `CompanionToolPage`'s
  `@State`, and the page is titled after the folder, inline.
- Search uses each platform's own field (`appFilterField(onSubmit:)`): the
  navigation drawer on iPhone, the full-width bar on a regular-width iPad,
  the toolbar search field on the Mac. On iPad, Discovery's heading keeps
  its title (`padSidebarPageHeading(keepsTitle:)`) as the library lists do:
  scrolled away, a small centered title shows over a page-color fade that
  reaches down to the search field. Return searches, and again for the
  same words searches afresh. Clearing the field (its button, Cancel or
  Esc) brings the landing back from its cache. A segmented type scope
  (tracks, albums, playlists) sits under the field only while the field has
  text. The providers filter is a toolbar menu with checks (All providers,
  then each provider that searches, suggests or plays stations; unavailable
  ones disabled), shown when there is more than one provider. Its symbol
  fills while it narrows. It applies to searches and to the landing, and is
  kept on the device. Providers that failed to answer are named in one
  capsule (`CompanionProviderNotice`), which expands to their messages.
- The landing shows one tab at a time under a segmented picker (For You, New
  Releases, Stations; only those a provider can fill, the last one kept):
  each provider's part together under its icon and name
  (`CompanionProviderHeading`), six sections until See more.
  `CompanionExplore.swift` holds the rules, those of the core's
  `companion/explore.ts`. It is a page scroll with Home's margins and section spacing,
  pull to refresh (which skips both caches), and skeleton shelves while
  Explore loads (`CompanionStore.loadExplore`, reused for 15 minutes).
  `CompanionSectionView` renders a section by its layout:
  - a header with a title, a subtitle and a chevron link to its feed, where
    only the label takes the tap;
  - shelf: a snapping `Shelf` of `CompanionTile`s at Home's width;
  - grid: `TileGrid`;
  - chart: sideways columns of four ranked rows, which snap by column;
  - list: rows, at most `listLimit` while the feed has the rest.

  Stations are a grid (`CompanionStationGrid`): cards with the artwork or a
  gradient and a play glyph, the equalizer on the one on air and a spinner
  while one starts (`CompanionStationStore`, in
  `AppModel.companionStation`).
- Results (`CompanionResultViews.swift`) have one primary action: open the
  item's page when its provider has one (`CompanionResultAction`),
  otherwise play its preview.
  - `CompanionResultArtwork` shows the preview's state on the cover: the
    equalizer while it is the current song, a spinner while it buffers.
  - The other actions are `CompanionResultMenuItems`: Preview (or Pause),
    Download (`CompanionTriggerSheet`, through the page's
    `companionDownloads()` and the `companionDownload` environment action),
    Go to album, Go to artist and the source link. A preview's own menus (the
    player, the queue) have the same links. Both a trailing "…" menu
    (`AppMetrics.iconButton`; on the Mac only under the pointer) and the
    context menu show them.
  - `CompanionResultRow` in a `List` adds a trailing swipe to download on
    iOS.
  - `CompanionTile` uses Home's tile with pressable feedback. Artists are
    round and centered. On the Mac a tile has a hover highlight, and
    `appHoverPlayButton` plays the preview of a tile that opens a page.
  - Rows and tiles never nest a button in a link on iOS.
- Search results are a `List`. Songs are rows, and other kinds a tile grid.
  Results of several kinds start with `CompanionTopResultCard`, then the
  songs as rows, then a shelf for each other kind.
- Previews play in the main player through `CompanionPreviewList` and
  `PlayerStore.playCompanionPreviews` (on the current song it pauses or
  resumes). Which list each surface uses:
  - a search: all its results that preview at once, named after the query;
  - a section: its items, under its title;
  - an item page: its first track list, under the item's title;
  - a run: its tracks, under the workflow's name;
  - Files: the folder's audio files, under the folder's name.

  Runs keeps `CompanionPreviewButton`; a Files row plays from its icon
  (`CompanionFileIcon`, a play button under the pointer on the Mac) or from
  a tap. There is no preview bar,
  and leaving the page keeps the music playing.
- `CompanionItemView` (`AppRoute.companionItem`) is an ordinary detail page:
  - an album uses `AlbumHeader`, the header `AlbumDetailView` has; an artist
    or a playlist uses `DetailHeader`. Both sit over the cover's color band
    (`detailBand`), with the source's icon on the cover;
  - the artist is a link when the provider has artist pages; year, song
    count, quality and In library are the details;
  - `PlayShuffleButtons` with `CompanionAddButton` (Add to Library) in the
    trailing place, and the page's "…" menu (`CompanionItemMenuItems`);
  - the note in an `AboutCard`;
  - the first track list as the library's `SongRow`s with a `source`
    (`CompanionSong`), selectable as on an album page; its other sections
    as on the landing.

  A song the library has (`librarySongId`) is its library song and plays
  its own file; the others are previews, in one queue
  (`CompanionStore.songs(_:of:)`). One that cannot play is dimmed and says
  so when tapped. The page loads again when something added arrives
  (`CompanionStore.libraryArrivals`).
- Add to Library (`CompanionSongs.swift`) shows one state everywhere, from
  `CompanionStore.addState(of:)`: a plus, the progress, a check, a warning
  that opens the run to review, or a retry. `CompanionAddAction` holds the
  label and action the SwiftUI, UIKit and AppKit menus share. The player's
  and queue's menus offer it for a preview, along with Play Next.
- `CompanionPreviewBadge` puts the source's icon on the covers of results,
  tiles and detail headers as well as in the player.

  `CompanionFeedView` (`AppRoute.companionFeed`, See all) shows tile grids
  for shelves and grids, and rows (charts ranked) for lists. It loads the
  next page as one of the last items comes into view and appends its items
  to the section with the same id. Both pages close with the server
  (`needsCompanionServer`).
- Runs: newest first with paging. `CompanionRunView`
  (`AppRoute.companionRun`) follows the run live, with:
  - its steps and logs;
  - staged tracks to select, tag (`CompanionTagEditor`), preview and import
    with a duplicate policy;
  - cancel, retry and delete.

  Files (`CompanionFilesView`, rows in `CompanionFileRow`) browses the
  music folder one route per folder, so Back and the swipe back open the
  parent. `Router.openCompanionFolder(_:revealing:)` sets the stack above
  Files to a page for each folder down to the one asked for, keeping the
  pages already open on the way:
  - the path from the music folder down: at regular widths
    `CompanionPathCrumbs` beside Back (`appLeadingBarItem`; pinned under
    the Mac window toolbar), the last three folders with the ones above in a
    menu; at compact widths a pinned, scrolling `CompanionPathBar`. Rows
    blur away under the navigation bar and the pinned bars
    (`appTopBarsBlur`, a taller `StatusBarBlurView` band) wherever the
    system's soft scroll edge does not cover them. A
    progress capsule shows while a move or trash runs; ⌘↑ goes
    back to the parent, and Show in Enclosing Folder pushes the folder
    with the row scrolled to and highlighted;
  - listings come from `CompanionStore.folder(_:)`/`loadFolder(_:)`, cached
    per folder and query, so going back shows a folder at once; moves and
    trashes drop their entries from every cached listing before the reload;
  - rows: a kind icon (folder, audio with its cover, image, lyrics,
    playlist, text, archive, video), the name, and size, date or the
    audio's artist and codec. Tags come from `fileSummary`, at most three
    at a time, cached per modification date. A regular width (620 pt and
    up) shows columns (date, size, length) under a header that sorts;
  - sort by name, date or size (`@AppStorage`), folders first; the field
    filters the folder as you type, or searches below it (scope picker,
    debounced); the server caps a listing at 500 and the footer says so;
  - actions: Open/Play, Get Info or Edit Tags, Rename, Move… (a folder
    picker, `CompanionMoveSheet`, that can name a new folder the move
    creates), New Folder with Selection, Move to Trash with a
    confirmation, a Navidrome scan. Several entries move or trash one
    request at a time with progress; conflicts read "already exists".
    Writes are hidden when the folder is read-only;
  - iOS: a tap opens or plays, swipes trash, move and show info, a "…"
    menu and a context menu on each row, and a Select mode with a bottom
    bar for several entries. Mac: `AppList(selection:)` selects with
    Shift/Command, double-click or Return opens, Delete trashes, and the
    "…" button shows under the pointer beside the right-click menu;
  - `CompanionFileInfoSheet`: the cover, name, format and Play, the tags
    (`CompanionTagEditor` with a header and details, read-only when the
    folder is), lyrics and the `.lrc` sidecar, and the file's size, date,
    length, codec, bitrate, sample rate, bit depth, channels and path.
  The server has no endpoint to make an empty folder, upload into the
  library, page a listing past its limit, or preview non-audio files, so
  Files offers none of these.
- Settings (`CompanionSettingsView`, no title of its own): without a
  server only the connection form; with one, a list of pages pushed with
  `AppFormLink` (through the router on the Mac, like `AppNavigationLink`):
  General (`AppRoute.companionGeneral`: status and version, modules,
  providers, services with warm-up), Connection
  (`AppRoute.companionConnection`: address, token, test, disconnect),
  Server settings (`AppRoute.companionServerSettings`: env-locked rows
  read-only, save then apply, with a confirmation while runs are in
  progress), then a Plugins section with a row per installed plugin
  (`AppRoute.companionPlugin(id:)`, found by id and closed wherever it is
  open once the list no longer has it) and Manage plugins
  (`AppRoute.companionPlugins`), and a Workflows section with a row per
  workflow file (`AppRoute.companionWorkflow(source:file:)`,
  `CompanionWorkflowsView.swift`: a YAML editor in `AppCodeEditor`, which
  turns off smart quotes and dashes that would break YAML; Check, Save,
  Duplicate, Customize for presets, which open read-only, and Delete) and
  New workflow. While the server is checked or cannot be reached, Server
  settings and the plugin and workflow rows are disabled. Plugins: list,
  on/off, every setting type with
  `fileImporter` for `file` settings, which sends the text content, actions
  (one with `inputs`, or whose answer carries `next`, opens
  `CompanionPluginActionSheet`: the fields as a form, follow-ups such as a
  two-step code in the same sheet, a failed answer kept open with the
  plugin's message, values dropped on close),
  restart, remove, GitHub installs with releases and notes, archive upload
  through `fileImporter`, updates, versions, rollback and pin). A change the
  server refuses while the plugin downloads for runs asks before retrying
  with force (`companionGuard`). Disconnecting closes the Runs, Files,
  Settings, run and plugin pages on every stack
  (`AppRoute.needsCompanionServer`), so Discovery's root is the connection
  form again.
- The account sheet keeps one Companion Server row (with the update count)
  that calls `Router.openCompanion(.settings)`, or `.discover` without a
  server. It closes the sheet and selects Discovery where the sidebar lists
  it, otherwise it uncovers or pushes `AppRoute.companion` on the current
  stack. That is how a device without a server reaches the connect form.
  There is no `SettingsPage.companion`.
- Navigation: `AppTab.discovery` / `SidebarSection.discovery` follow Home in
  the iPad sidebar and the Mac sidebar, opening `AppRoute.companion`. On the
  iOS 26 iPad it is a fixed UIKit tab (not sidebar-only) between Home and
  Library, in the top tab bar and the compact one too, hidden while no
  server is set up; the pre-iOS 26 sidebar lists it as a row.
  On iPhone it is a row after the Library categories, as on the web's phone
  layout. When the server is removed while Discovery is selected, Home is
  selected instead.

## Native iOS AMLL lyrics

`LyricsPanelView` (`iOS/Player/LyricsPanelView.swift`) draws synced lyrics
in UIKit and Core Animation over the pure Swift `LyricsMotion.swift`
(`LyricsMotionEngine`) and `LyricsFollower`: AMLL-style line springs,
following, browsing (scrolling by hand holds following back for a moment)
and tap-to-seek. Each line measures and draws unlimited wrapping `UILabel`
text at an explicit width; transforms must not feed back into line
geometry. Keep original text semibold to preserve wrapping. A line's labels
sit in a small `UIHostingController` whose SwiftUI `.blur` is the line's
blur (easing over 0.2s), since iOS has no other public per-view gaussian
blur; never draw them as a layer shadow of offscreen text, which Core
Animation does not render once the text is clipped. Each line is a bare
`UIControl` that seeks on `.touchUpInside` (only `UIButton` and other system
controls send `.primaryActionTriggered`) and dims to 0.6 while pressed; the
scroll view cancels a line's touch as soon as a drag starts, so a drag
from a line still scrolls. The web's hover box (`LyricsHoverBox` in
`Shared/Player/`) fills the padded synced line, a subview behind the blur
host that rides the line's springs outside its blur and press dim: a finger
or the Pencil's tip pressing a line shows it at once beside the dim, for
the quick tap's 0.1s too, and fades it out over 0.25s after release or a
cancelled press, never left behind like a phone browser's sticky `:hover`;
on iPad, pointer and Apple Pencil hover draw it too, a pointer click
lightens it instead of dimming, a press wins over hover on the one box, and
hover goes when the pointer leaves, the lyrics scroll or the page stops
following. Plain lyrics scroll and select in a text view
and do not seek. The playback column above the panels passes touches
through, so the lyrics and the queue scroll and take taps under it.

On iOS, the Now Playing layout sets the synced lyrics' base font size: 31.2pt
in the stacked layout, 40pt in the wide two-column layout and 6.2% of the
window's height (24–31.2pt) in the low one, before Dynamic Type scaling. The lyrics viewport width is used for wrapping and spacing.
Synced lyrics also pause their frame updates while the iOS scene is in the background
and snap to a fresh playback sample as their window enters the foreground.
If the native scroll range needs another layout pass, the canvas temporarily
compensates for the unapplied offset so the current lyrics remain visible.

## Floating lyrics

The counterpart of the web's mini player, for lyrics. `FloatingLyricsTracker`
(`Shared/Player/`) serves both platforms: while its window shows it loads the
playing song's lyrics, reports the line being sung (`FloatingLyricsText`: the
line over "title · artist", or the title over the artist before the first
line, in an instrumental passage and without synced lyrics) and the player's
fill color. It waits on one timer for the next line and draws no frames.

On iOS (`iOS/Player/FloatingLyricsController`, one for the app, owned by
`AppDelegate`) the window is the system's Picture in Picture with one strip
layout, opened from the song's menu or View ▸ Show Floating Lyrics (⇧⌘L):

- `FloatingLyricsRenderer` draws the strip into pixel buffers for an
  `AVSampleBufferDisplayLayer`, whose view lies behind the app's root view.
  Frames come from a `Timer`, since display links stop in the background: 60
  a second while a line changes, 30 while a long line slides, one while the
  song plays, none while it is paused. A line fades out before the next one
  rises in, and a second text that does not change stays still.
- The controls are the system's: Play/Pause, the skips (which seek), the
  progress bar on the layer's timebase, and restore, which opens Now Playing.
  A pause the system sends as the window closes is dropped, so closing the
  lyrics does not stop the song.
- The window brings up its controls when it is told that it plays while the
  layer's timebase stands, and when playback stops at the end. Both happen
  between two songs, so the timebase runs for as long as the window shows
  the song playing, buffering included, a pause is reported only after a
  second, and a song that still loads gives its library duration, never the
  endless one of radio.
- Picture in Picture starts only from a tap in the foreground.
  `isPictureInPicturePossible` turns true while the system still connects; a
  start made then is dropped without a delegate call, and the property does
  not change again once the system is ready. So the start is repeated every
  0.1 seconds until `WillStart`; after three seconds without it a toast says
  that it failed. iPhone simulators do not support it, and the menu items are
  hidden or disabled there.
- While another device is controlled the strip shows the song without lines:
  an iPhone that plays nothing itself is suspended in the background, where a
  line would stand still.

The Mac's window is described in apple-mac.md.

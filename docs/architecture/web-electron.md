# Web and Electron

The shared React SPA in src/ (Web and Electron renderer) and the Electron main process. Playback stacks and libmpv are in playback.md; coordination is in coordination.md.

## Build targets

- **Web**: Vite (`vite.config.ts`) builds `src/` as a standard SPA.
- **Electron**: `electron.vite.config.ts` builds `electron/main`,
  `electron/preload`, and the renderer, which reuses `src/`. A second,
  Electron-only renderer entry `electron/renderer/native-debug/index.html`
  builds the native player debug window (see playback.md); it
  is not part of the shared `src/` SPA, so web/Capacitor builds never bundle
  it. `tailwind.config.js` scans `electron/renderer/**` for its utility
  classes, and `tsconfig.electron-renderer.json` type-checks it.
  Web and Electron persist the full-screen player's landscape side panel in
  the player store. Portrait continues to use the router's player tab.
  The full-screen queue (`src/app/components/fullscreen/queue-scroll.ts`)
  snaps between History and the current song by the iOS rule: a settled
  scroll within 44px of where it rested goes back, a longer one moves on, so
  the current song is at the top or just below the queue.

- **Menu bar (Electron on macOS)**: `electron/main/core/menu.ts` builds the
  menu bar the native Mac app and the iPad have (layout and shortcuts in
  apple-mac.md, `MacMainMenu`). The renderer owns its titles and state:
  `src/app/observers/app-menu-observer.tsx` sends `AppMenuState` (titles in
  the renderer's language from the `appMenu.*` and shared keys, enablement,
  check marks) over `IpcChannels.UpdateAppMenu`, and main rebuilds the menu;
  a chosen item comes back as an `AppMenuAction` on
  `IpcChannels.AppMenuAction` and the observer runs it through the stores,
  the router and `requestCommandMenuOpen` (Search). About, Native Player
  Debug… and the repository stay in main. Lyrics and Queue toggle the
  desktop drawer. The page receives keys before the menu, so items whose
  keys the renderer binds itself (Space, ⌘←/⌘→, ⌘↑/⌘↓, ⌘S, ⌘F, ⌘,) ignore
  clicks `triggeredByAccelerator`; ⌘R (repeat) is only the renderer's.
- Platform/runtime detection is centralized in `src/utils/capabilities.ts`,
  with lower-level helpers in `src/utils/desktop.ts` and
  `src/utils/platform.ts`.


## State Management

Two complementary systems:

- **Zustand** (`src/store/`) — client state with `immer`, `persist`,
  `devtools`, and `subscribeWithSelector` middleware. The player store is now
  modularized under `src/store/player/`; `src/store/player.store.ts` is mainly
  a compatibility export surface.
- **TanStack React Query** (`src/queries/`) — server/native data reads,
  caching, and invalidation. Query client configuration lives in
  `src/lib/queryClient.ts` with refetch-on-window-focus disabled.

Web/Electron Home queries use `useCachedHomeQuery` to restore per-section
`home.snapshot.v1` entries from IndexedDB, keyed by primary server and username.
Only the carousel keeps its selection for 24 hours; manual refresh/expiry
samples up to ten local albums (also offline), falling back to the server when
no owned metadata exists. The Web sync worker and main-thread fallback tag T2
album rows with `libraryOwner` in the same transaction as replacing the table;
reservoir sampling excludes foreign and unowned rows. Auth changes cancel an
in-flight worker sync. Electron records the album snapshot's owner at sync and
returns it through optional `PaginatedResult.libraryOwner`; its local random
query uses Fisher-Yates shuffling. Configured primary/fallback addresses share
the same account scope. Legacy unowned metadata needs a successful sync before
local sampling, while existing Home snapshots remain reusable.
Every other Home section, including Explore and pinned items, publishes a
successful network response immediately, before its snapshot write completes.
Explicit Web/Electron login and logout set a durable account-reset marker and
reload the renderer after flushing native preference writes. Before importing
stores, workers or the router, bootstrap removes the old resource databases,
media CacheStorage, pins, history, queue and per-song lyrics choices; device
appearance/playback preferences survive. Other open tabs reload on the marker.
Failed cleanup retains the marker and prevents mounting the new account.
Electron also clears native library/artwork/audio/queue/history before explicit
login or logout, fencing old sync, image and audio download completions.
Changing the primary server uses the same reset boundary on Web/Electron and
Android, including coordination registration; fallback-only edits retain the
declared account. Android waits for canceled metadata sync to finish before
deleting its old library and restarts services after a successful address edit.
Failures retain cached content, missing scoped data uses placeholders/empty
offline results, and only carousel timestamps govern the 24-hour retention.


Persistent browser-side library/cache data uses Dexie in `src/store/library-db.ts`
and IndexedDB helpers in `src/store/idb.ts`.

Library reads follow one rule, `readLocalFirst` in
`src/lib/offlineQueryClient.ts`: with library caching on (always on Electron,
a setting on Web) the local library answers, and the server only when the
library has nothing; with it off the server answers. Offline, or when the
server cannot be reached, the local copy is used. Opening albums and playlists
also saves rows to Dexie, so album and song lists and search count Dexie as
the library only after its tier has synced (`isLibrarySynced`). On Electron
`src/queries` reads the main process's store page by page and asks the server
when it returns nothing. Album, artist and playlist details and favorites use
`localThenServer`: the local copy shows at once and the server's replaces it,
since details have more than the library keeps. Album and artist information,
top songs and radios are not in the library and always come from the server.

The search page and the command menu share `useLibrarySearch`. Local searches
(`searchItems`, `matchesAllTokens` in `src/utils/search.ts`, also used by
Electron's main process) match every word and find Chinese and Japanese names
by pinyin and romaji (see unified-core.md); server searches do not.

Playback state restore is owned by the runtime that owns playback. In the
shared TypeScript app, when the native playback backend is active
(`shouldUseNativePlaybackBackend()`, Electron with the desktop native-audio
bridge), the native layer is the single source of
truth for the restored queue and progress:
`src/store/player/persistence.ts` skips the renderer-side IDB songlist rehydrate
so `syncFromNative()` (`src/player/queue-controller/native-controller.ts`) sees an
empty renderer songlist, takes the cold-start branch, sets
`nativeDrivenTransition`, and the `AudioSrcChange` effect in
`src/app/components/player/audio.tsx` skips re-issuing `load()`. The Electron
main process restores position itself in
`electron/main/native/audio/service.ts` `#restorePlaybackState()` (persisted via
`playback-state.json`). libmpv receives restored/handoff progress through the
per-file `loadfile` start option, because its asynchronous load command returns
before the new source can accept a seek. Desktop writes are coordinated asynchronously outside
the playback-command FIFO: full-state changes use a 500ms debounce, progress
uses a 5s/meaningful-change throttle, and the store serializes atomic temporary
file replacements so older writes cannot overwrite newer state. Clear cancels
pending work before removing the file, while queue-transaction rollback and
service/app shutdown flush the latest snapshot; persistence failures remain
isolated from playback. The desktop singleton defers restore until
`setupDesktopNativeAudioIpc()` installs its stream/download/artwork resolvers
and calls the service's idempotent `ready()` lifecycle, so a restored uncached
`aonsoku-media://stream` source is translated before libmpv loads it. The
web/Electron-fallback path still rehydrates the songlist from IDB and drives
`load()` + `pendingResumePosition` from the renderer. Native iOS restores its
queue, paused state and progress directly in `AonsokuKit.AudioService`; the
SwiftUI `PlayerStore` observes that authoritative snapshot.

## Sync Architecture

Metadata/library sync is runtime-specific:

- **Web**: `src/service/cache/sync-worker-adapter.ts` creates
  `src/service/cache/sync.worker.ts` and communicates with it via Comlink.
  The worker owns its own Dexie instance, receives auth via
  `initAuth`/`updateAuth`, and bridges sync state/query invalidation back to
  the main thread.
- **Worker fallback**: if Web Workers are unavailable, sync falls back to
  `src/service/cache/metadata-sync.ts` on the main thread.
- **Electron**: sync uses
  `src/native/data/native-sync-adapter.ts` and the runtime's
  `AonsokuNativeData` implementation. Electron implements the bridge in
  `electron/main/native/data/`; it does not fall back to the browser
  Worker/IndexedDB sync path. It also saves the songs of new and changed
  playlists, so that they open offline.
- **Android (native)**: `LibrarySyncCoordinator` schedules `Sync.run` on the
  packaged QuickJS bridge. It projects stream progress onto the Compose
  sync state and drains the run before account cleanup.
- **Native iOS and macOS**: `LibrarySyncStore` schedules foreground metadata
  sync and consumes the unified core's `Sync.run` stream over QuickJS.
  Apple cover art downloads use the existing native cache and concurrency
  settings. There is no native sync engine or system background refresh.

Song covers follow one rule on every client: a song uses its album's cover
when "Always use album covers" is on, it has an album, and the album is not
one of the account's track-cover albums (album menu "Always use track
covers", synced as described in coordination.md). On Web/Electron the rule
is `songUsesAlbumCover` in `src/utils/coverArt.ts`, the set lives in
`src/store/album-track-covers.store.ts` (an account preference cleared by
account reset), and `CachedImage` derives its cache keys from the per-album
answer so mounted covers switch at once. Cover warmup (worker, main-thread
fallback and Electron main) also caches the own covers of those albums'
songs, falling back to `getAlbum` when the songs are not stored locally.

"Skip when shuffling" marks songs and albums (song, album, fullscreen,
queue and multi-select menus; never Companion previews). The marks live in
`src/store/shuffle-exclusions.store.ts` (namespace `shuffleExclusions`,
synced like the track covers and cleared by account reset); the device
setting `settings.shuffle.skipInPlaylists` (Audio settings) stays in
`player_store`. `src/player/shuffle-skip.ts` turns them into the core's
`isSkipped` predicate for the queue's source (`shuffleSkipApplies`: never
for an album, for a playlist only with the setting, always for Favorites
and sourceless lists). Every renderer shuffle passes it: `setSongList`
(the shuffled start is picked among eligible songs, also for remote
senders), `toggleShuffle`, the repeat change while shuffled, the queue
replacement dialog's "Play next", and the Electron `NativeQueueController`
equivalents. The current song and the user queue are never filtered, and
unshuffle restores the full list.

## Data Flow

```text
Subsonic/Navidrome server
  -> src/api/httpClient.ts / src/api/nativeHttpClient.ts
  -> src/service/*.ts or src/native/* facades
  -> src/queries/*.ts and src/lib/offlineQueryClient.ts
  -> React components
```

On Electron, album/song search and list queries read through
`AonsokuNativeData` before calling Subsonic services. When changing
library data behavior, check the online service path, IDB/offline path, and
native data facade.

Electron follows the same renderer/native ownership boundary as Capacitor:

- Renderer code calls the shared native bridge, data, audio, and coordination
  facades. It must not open Subsonic/coordination HTTP or WebSocket connections.
- `electron/main/native/bridge/` owns credentials, login, server probing, and
  generic Subsonic requests.
- `electron/main/native/data/` owns metadata sync, persistent library queries,
  lyrics metadata, and cover/avatar downloads. Its `syncAll` and
  `syncIncremental` paths honor `includeCoverArt`, `useAlbumCoverForSongs`
  and `trackCoverAlbumIds` (the renderer does not send
  `coverArtConcurrency`), downloading the required cover IDs into the main
  process `CoverCache`. Display misses, renderer auto-cache, and native sync
  share the data service's per-ID/size download coordinator: a larger in-flight
  request satisfies smaller callers, while a larger request queued behind a
  smaller one upgrades after rechecking the cache. Cover files are published
  through unique temporary files and atomic renames under a final size guard;
  delete/clear generations prevent stale downloads from restoring invalidated
  entries. Each publication carries a stable content revision and emits
  `coverCacheChanged`; the renderer mirrors that revision into its cache index
  so mounted images refresh after native sync or a cache upgrade.
- `electron/main/native/preferences/` owns Electron desktop preference
  persistence exposed through `AonsokuNativePreferences`; renderer-side
  Zustand/UI preference stores should use `src/store/native-storage.ts` instead
  of adding new Electron renderer `localStorage` persistence.
- `electron/main/native/coordination/` owns coordination HTTP, token/config
  persistence, and the realtime WebSocket.
  Desktop credentials, coordination tokens and renderer preferences are
  persisted through `ProtectedValue` with Electron `safeStorage`. Legacy
  plaintext values migrate on read. Without secure OS encryption (including
  Linux `basic_text`), new secrets stay in memory for the current process.
  Web/Electron sign-out disconnects coordination locally and erases its tokens
  before changing credentials. Android keeps registration
  only for its recorded primary-server/user identity; missing or mismatched
  ownership drops tokens before reconnecting.
- `electron/main/native/media-protocol.ts` resolves renderer-facing
  `aonsoku-media://` cover/avatar/stream identifiers and injects credentials in
  the main process. Renderer code must not construct authenticated server URLs.
  A Companion preview ID (`stream` or `getCoverArt` with
  `id=companion-preview:…`) is fetched from this device's Companion connection
  instead (`electron/main/native/companion-preview.ts`, read from the persisted
  `companion_store` preference), forwarding only `Range` and never touching the
  disk cache; libmpv's stream resolver in `electron/main/core/events.ts`
  resolves it the same way.
  The image proxy (`getCoverArt`/`getAvatar`) is bounded by a main-process
  `AsyncLimiter` (`electron/main/native/concurrency.ts`, concurrency 6), serves
  disk-cached covers first via `DesktopNativeDataService.readCoverWithMeta`
  (skipping the network when the cached copy is at least the requested size),
  and delegates misses to the data service's shared cache download. Its 15s
  stall timeout and renderer cancellation stop only that display request's
  wait, not the shared cache work. `stream` stays on Node's default global
  `fetch` (no body timeout, so buffered-playout backpressure never aborts it);
  it is separated from the image flood because images/metadata no longer use
  the default agent. Bridge `downloadBinary`/`performRequest` and the
  media protocol's startup fallback go through a dedicated undici `Agent`
  (`electron/main/native/bridge/http-agent.ts`, 16 connections per origin,
  `headersTimeout`/`bodyTimeout` set) via `subsonicFetch`, so image and
  metadata traffic shares one raised connection ceiling instead of saturating
  Node's default low-limit global pool and starving IPC handlers.


## Routing

React Router v6 uses hash routing (data router via `createHashRouter` in
`src/routes/router.tsx`). Route constants live in
`src/routes/routesList.ts`. Auth is enforced via loaders
(`protectedLoader.ts`, `loginLoader.ts`) — always use named route constants from
`ROUTES` rather than hardcoded strings.

The base layout's page outlet (`src/app/layout/main.tsx`) uses
`KeepAliveOutlet` (`src/app/layout/keep-alive-outlet.tsx`) instead of a plain
`<Outlet />`. Previously-visited route subtrees are kept mounted but hidden
(`display: none`) and toggled back to `display: contents` when revisited, so
returning to a page (especially the pinned home page) instantly shows the
already-loaded cover-art images and preserved component state instead of
re-fetching/re-mounting. To keep cached pages correct while hidden, each cached
subtree is re-wrapped in a frozen `UNSAFE_LocationContext.Provider` holding the
location it had when last active; the per-route `RouteContext` (params/matches)
is already embedded in the element returned by `useOutlet()`. Freezing only
`LocationContext` is sufficient because no cached page subtree reads volatile
global data-router state (`useMatches`/`useNavigation`/`useNavigationType` are
only used outside the cached outlet, e.g. in the header). Scroll position is
saved per page (its path, since one route shows many albums) and restored on
return; fresh pages scroll to the top
(this replaces the old route-change `scrollPageToTop` effect in `main.tsx`).
`KeepAliveOutlet` is configured with `exclude={["error", "companion-run"]}` and `pin={["home"]}`
and an LRU cap; when adding new routes that must always remount, add their id to
`exclude`, and avoid `useSearchParams`/`useLocation`/`useMatch` reading the live
location from inside a cached subtree unless the freeze above is extended.
`useKeepAliveActive()` is false while the calling page is cached but hidden,
so a page can pause work only its visible state needs, such as polling.

The optional Companion Server pages (`ROUTES.COMPANION`) are ordinary cached
routes, except the run detail page (`companion-run`), which is in `exclude` so
that its SSE stream closes when the user leaves it. An excluded route unmounts
every cached page, so a page that others lead back from must not be one. Their
client is a thin
wrapper over `@aonsoku/core/companion-shared` (request builders, schemas,
error mapping), the same code the native core runs. The client, the settings
and previews, which play as ordinary queue songs with `companion-preview:` IDs
(no scrobble, cache or coordination snapshot; only a source's song enters the
play history, and syncs with it; their source's
icon on the cover), Add to library, which takes the place of their heart, and
the search page's More sources group are described in `docs/architecture/companion-server.md` §9.

## Component Patterns

- Radix UI primitives + shadcn/ui copy-paste pattern (full ownership of
  component code).
- `src/app/components/` — reusable UI components.
- `src/app/pages/` — route-level page components.
- `src/app/tables/` — data table implementations.
- Root observers live in `src/app/observers/` and are mounted in `App.tsx`.
  They include theme/lang/media session, native auth/remote commands, Android
  back button handling, metadata sync, coordination, network monitoring,
  smart downloads, and Companion run notifications.


## Styling

Tailwind CSS uses CSS custom properties for layout dimensions
(`--header-height`, `--sidebar-width`, `--player-height`, safe-area variables,
etc.). Theme variables (HSL colors for dark/light) are in `src/themes.css`.
Dark mode is class-based.

## Web and Electron Favorites

`src/service/favorites.ts` reads `getStarred2` into the account's Dexie library
and synthesizes Favorite Songs with the shared reserved ID
`__aonsoku_favorites__`. Its localized title comes from
`favorites.playlistTitle` in `src/i18n/locales`. The fixed heart cover is drawn
locally. `useDisplayedPlaylists` puts the playlist first in the sidebar, mobile
Library, Playlists page, and playlist commands, including when it is empty.
Playlist searches match its translated title. The shared Playlist detail
supports playback, downloads and Home pins. Track order is most recently
starred first. The real playlist service and editable playlist pickers keep
server playlists separate. The old `/library/favorites` route redirects to
the virtual playlist.

Albums, Artists and Songs expose a Favorites switch in their Library
toolbars. Search and ordering apply to the starred collection when the switch
is on. The saved `starred` album order migrates to Recently Added with the
switch enabled. Favorite Songs has a localized queue source name and a null
source ID. Remote playback sends `play_at_index` with track IDs, and Handoff
includes the actual context queue.

## Playlist editing

Edit, Delete and Remove from playlist show only on editable playlists
(`isPlaylistEditable` in `src/utils/playlist-editable.ts`: not Favorite Songs,
and owned by the account or ownerless), the set the Add-to-playlist picker
lists. `src/service/playlists.ts` creates a playlist with its songs in one
`createPlaylist` request and sends the comment and visibility only when the
server did not set them; if that update fails the playlist stays created and
an edit error shows. `updatePlaylist` sends `comment` whenever the caller
passes one, so an empty one clears it. After a write, `src/queries/playlists.ts`
puts the playlist read back from the server into its detail query and
refreshes the playlist list. Removing songs re-reads the playlist first and
sends the indexes only if each still holds the song the user picked;
otherwise it sends nothing, refreshes and shows `playlist.form.changed`.
Songs added to a downloaded playlist are downloaded, and deleting a
downloaded playlist removes its download. A playlist download records no
song membership, so songs removed from it stay downloaded.

On Electron the sidebar, Playlists page and picker read the main-process
store. Each renderer playlist write calls `refreshNativePlaylists`
(`src/native/data`); the main process's `refreshPlaylists` re-reads
`getPlaylists` when its store holds a library and emits `dataChanged`. Native
sync never writes the renderer's Dexie playlist copies, so on a `playlists`
change the native sync adapter fetches each loaded playlist whose `changed`
or song count differs from the main-process list from the server instead of
re-reading Dexie.

## Web and Electron playlist order

Both layouts save an order with `playlists.reorder`
(`src/service/playlists.ts`), which reads the playlist again: if the new list
is not a permutation of the server's entries it writes nothing and throws
`PlaylistChangedError` (`playlist.form.changed`); an unchanged order sends
nothing; otherwise one `createPlaylist?playlistId=…&songId=…` replaces the
tracks (Subsonic has no move endpoint) and the Dexie copy is refreshed. On
Electron the request goes through the main-process bridge, which keeps the
repeated `songId` parameters, and the write calls `refreshNativePlaylists`
like the other playlist writes. Neither touches the playing queue.

**Desktop layout** (`useIsMobile()` false): the playlist page reorders by
dragging its rows. `DataTable` (`src/app/components/ui/data-table.tsx`) has an
opt-in `reorder` mode (`enabled`, `getItemId`, `getItemLabel`, `onReorder`)
that the page passes only for editable playlists (`isPlaylistEditable`,
never Favorite Songs); dragging is off while offline, with fewer than two
songs, or while any column sort or filter is active. A mouse drags a row from
anywhere once it moves 5 px (`TableRowPointerSensor`), so clicks,
double-clicks, selection and context menus keep working; touch and pen drag
from the grip in the row's leading cell (shown on hover with a mouse, always
without one), which is also the keyboard activator (Space/Enter, arrows,
Escape; the row's Enter-to-play and the table's arrow navigation stand down
during a drag). Rows are keyed by position + song ID when first seen: a key
follows its song object through moves and stays at its position when a
reload brings the same song there, so repeated songs move on their own and
rows are not remounted. Row selection holds positions, so it is remapped by
key after every change and drops rows that are gone. A drop shows the new
order at once and calls `usePlaylistDragOrder`
(`src/app/hooks/use-playlist-drag-order.ts`), which writes the order into the
detail query and saves it: one save per playlist at a time, drops made
meanwhile only update the detail and the newest order is sent once when the
save ends. Success shows no toast; the server's copy replaces the detail
quietly (no refetch, so the page neither falls back to its skeleton nor loses
scroll) and the playlist list is invalidated. A changed playlist shows
`playlist.form.changed`, any other error `playlist.reorder.toast.error`; both
reload the playlist from the server (the last confirmed copy if that fails).
While a save runs, `isPlaylistOrderSaving` (`src/queries/playlists.ts`) keeps
the Electron native sync adapter from replacing that detail.

**Mobile layout**: there is no separate order item. The Edit playlist form
(`CreatePlaylistDialog` in edit mode,
`src/app/components/playlist/form-dialog.tsx`, opened from `PlaylistOptions`,
which only offers Edit on editable playlists) shows, when `useIsMobile()` is
true and the playlist had at least two songs, its songs below the name,
comment and public fields in one scrolling area, so the dialog fits the
screen. Create mode and the desktop layout show the fields only. The form is
mounted each time the dialog opens; it loads the playlist fresh from the
server the first time it shows the list and keeps that order if the layout
changes. While the list loads, or if loading fails (an inline server or
offline error), the fields still work and Save saves only them. The list
(`PlaylistReorderList`, `reorder-list.tsx`) sorts with @dnd-kit drag handles
(pointer, touch, keyboard; Escape cancels a drag before it closes the
dialog); rows are keyed by position + song ID, so repeated songs move on
their own. The form's one Save button updates the fields (skipped on a retry
when they were saved and have not changed since), then calls
`playlists.reorder` only when the order differs from the loaded one, and
nothing moves while it saves. All succeeded: `playlist.form.edit.toast.success`
once and the dialog closes. The fields failed: `playlist.form.edit.toast.error`.
A changed playlist: `playlist.form.changed`, the detail and list queries are
refreshed and the list reloads from the server. Any other order failure:
`playlist.reorder.toast.error`. On every failure the form stays open.

## Web layout after iPad

Web and Electron follow the native iPad layout where the platforms allow it
(there is no Liquid Glass on the web).

- The search page is `/search` (`ROUTES.SEARCH`, `src/app/pages/search.tsx`),
  a phone's Search tab and the first row of the desktop sidebar, above Home.
  With no query it browses genres (`BrowseGenres`; `GenreTile` takes its hue
  from the name through `genreHue`). Results list artists first.
- The Library categories come from `src/app/layout/sidebar-items.ts`
  (`libraryItems`, `arrangeLibraryCategories`, `useLibraryCategories`), shared
  by the sidebar, the mini sidebar, the phone Library page and the command
  menu's pages. `app.store` keeps `libraryOrder` and `hiddenLibraryCategories`
  (Radios keeps `hideRadiosSection`). The sidebar's Edit mode
  (`src/app/components/sidebar/library-section.tsx`, opened from the Edit
  button shown on hover or the Library header's context menu) reorders and
  hides them. Sidebar playlists show their covers.
- The desktop header shows the account menu at the top right with the sidebar
  expanded or collapsed. `AccountDialogs`, mounted once by the base layout,
  owns the shortcuts and About dialogs and their hotkeys, which every account
  menu opens through `ui.store`'s `accountDialogs`.
- Album pages switch between tiles and rows (`albumsPageViewType`,
  `AlbumListRow`), and so do the playlists (`playlistsPageViewType`, null
  until the user picks: tiles on a wide page, rows on a phone). The mobile
  songs and albums pages put Play and Shuffle capsules above the list
  (`LibraryPlaybackRow`), which queue at most `LIST_QUEUE_LIMIT` (500) songs
  (`src/utils/list-playback.ts`).
- From `md` up the player bar floats over the pages, centered in the content
  column between the sidebar and an open right panel, after
  `PadPlayerBarLayout`: 68px high, 12px above the window's bottom (4px above
  the safe area), 64% of the column from 600 to 900px wide, or 85% from 660 to
  900px while the full sidebar is open (`.w-player-bar`,
  `.w-player-bar-docked` in `src/index.css`), at least 16px from each side.
  Its order is the iPad's: transport, the song (48px artwork, title and
  artists), then the actions. The progress is the Mac's
  (`MacMiniProgressView`): a 2px line along the bottom of the song column,
  below the artwork. Its bottom 12px expand it: it grows to an 8px track in a
  14px slider, the elapsed and remaining times show just above it, and it
  collapses once the pointer leaves the band and the slider (the times take
  no pointer) unless a drag is on. Meanwhile the artwork and titles dim to
  0.6 and take no clicks, and four stacked masked backdrop blurs between them
  and the times blur the column progressively, none near the top and
  strongest behind the times (`.player-bar-song`, `.player-bar-blur` in
  `src/index.css`). Container queries on `.player-bar` leave out Favorite
  below 700px and the mini player button below 800px. The "…" button beside
  Favorite (`PlayerMoreButton`), as on the Mac, opens the full player's menu
  (`CurrentSongMenuOptions`), or the sleep timer alone for a station. Devices
  stays, because its panel opens from the button, and the volume is always a
  popover, with a mute button beside its slider. `--player-height` (96px)
  remains the room pages keep below their content; the sidebars and the right panel reach the bottom of
  the window.
- Toasts show one at a time with the iOS spring (`toast-container.tsx`),
  tiles shrink to 0.97 while pressed, shelf tiles are sized so that the next
  one peeks (`src/app/components/home/shelf.ts`), and detail header bands keep
  the iOS color range (`src/utils/getAverageColor.ts`) behind 200px covers on
  phones and 220px ones on wider windows.

## Web full player after iOS

The web full player (`src/app/components/fullscreen/`) follows the native iOS
player's motion, without Liquid Glass.

- The player bar's titles page through the songs
  (`src/app/hooks/use-track-swipe.ts`): a touch or pen drag brings in the next
  queued song or the previous one in history, and the artwork changes once it
  is let go. It is off for radio and while another device is controlled. Going
  back uses `playPrevSongNow`, which skips the three-second restart
  (`skipToPrevious({ restart: false })` on the native queue controller).
- Pulling the player bar up with a touch or pen (`use-player-bar-pull.ts`)
  opens the player as soon as the pull reaches 40px, or on release after a
  shorter upward flick; a drag never also clicks the button it started on.
  The bar takes vertical drags itself (`touch-action: pinch-zoom`). Unlike
  iOS, the bar does not grow on press: the web has no Liquid Glass.
- The cover shrinks to 80% while paused, unless it is immersive. On a phone it
  moves between the playing page and the 64px header of the queue and lyrics
  pages (`page-transition.tsx`) while the other parts fade with their page; an
  immersive cover fades instead.
- Opening and closing fly a copy of the cover between the player bar and the
  player for the drawer's 0.5s slide (`artwork-flight.ts`), except under
  Reduce Motion, for an immersive cover, or when the cover is out of sight.
  An opening flight runs on the clock of vaul's own slide animation, which
  starts only with the first frame that draws the player, not when it
  opens. The copy hands over only once the cover is under it and its image
  has faded in, waiting at most 400ms; otherwise the cover shows twice, or
  flashes empty, as the drawer settles.
- Pulled down (`pull-to-dismiss.ts`), the player closes past 100px (vaul's
  `closeThreshold`, at most 25% of the window), rounds its top corners from 0
  to 32px over the first 96px, and fades once it is 70% of the way down. The
  desktop mouse drag (`use-mouse-drawer-drag.ts`) draws the same but keeps its
  own thresholds. Places vaul does not drag from pull the player through
  `PlayerPullContext` and `listenForTouchPull`.
- Landscape windows at least 900px wide get two columns (`wide-layout.ts`,
  `desktop-layout.tsx`). The playback column slides between centered and split
  over 0.38s when the panel opens or closes, and lays out at once when the
  window changes size; the panel fades over 240ms. Narrower windows use the
  stacked layout.
- AMLL sizes synced lyrics from the window. In the two columns that show
  them beside other content, the right panel and the wide player's panel
  (`.lyrics-column` in `src/index.css`), they follow the column instead: 8%
  of its width, from 12 to 40px, the iOS two-column size.
- The phone's queue (`queue.tsx`, `queue-scroll.ts`) rests with the current
  song's cover 8px below the top, with what plays next at the top, or with the
  current song just below the history; a scroll that ends within 44px of one
  of them is drawn to it over 0.38s. Pulling down on the current song while it
  rests at the top closes the player.
- The song's format sits between the progress times
  (`src/utils/songQuality.ts`), and the right-hand time counts down. The volume slider is a `Slider` with
  `elastic` (`src/app/components/ui/slider-motion.ts`): under touch, its track
  stretches up to 12px past an end, with the speaker at that end following, and
  once let go it glides and springs back, committing its value when it stops.

## Web fullscreen artwork

Fullscreen ImmersiveArtwork renders optional leased silent video with mirrored content-region edges, feathering and root-level CSS atmosphere. Hosts may install `window.aonsokuDynamicCover` using src/native/artwork/types.ts. No native producer is included: absent/unsupported providers preserve static artwork and hide the opt-in setting. Demand and acquire are separate; release leases through their granting provider, including when disposed or superseded. Pause hidden/background/Reduced Motion content. Run `pnpm run build`. This does not embed Web UI into the native iOS app.

## Code Splitting

Normal Web (`pnpm run build`) and Electron renderer builds use
`manual-chunks.ts` to preserve the established larger `pages`, `core-vendor`,
and `heavy-vendor` bundles. The legacy mobile build uses `pnpm run build:mobile`
(`vite --mode mobile`), which leaves chunk ownership to Rollup so lazy modules
stay separate instead of collapsing every page and dependency into startup
chunks. Native Android and iOS builds do not build or embed these assets;
`build:mobile` remains available for the legacy shared Capacitor code.

The HTML boot shell and its inline styles load without the application
stylesheet; `src/main.tsx` restores native preferences before dynamically
importing `src/render-app.tsx`, which owns the application styles and React
tree. When adding large dependencies or moving substantial lazy-loaded feature
areas, verify both build modes: the normal Web output should retain the named
large chunks, while the mobile `dist/index.html` should not preload optional
route chunks or application CSS.


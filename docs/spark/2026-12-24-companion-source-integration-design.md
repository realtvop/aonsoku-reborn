# Outside Sources in the Main App

Date: 2026-12-24
Status: Draft for review

## Context

The Companion Server already searches, previews, downloads and imports music
through provider plugins, but the apps keep all of it in a separate Discovery
section and show its internals. Getting one song today means: open Discovery,
search there, pick a workflow and fill in its form, land on a run page, review,
import, wait for Navidrome's scan and the app's sync, then search again in the
main app. Preview songs cannot be favorited, and nothing links an imported file
to the library song it became.

The goal is one idea for the listener: **a song, which is in the library or not
yet**. Workflows, runs and plugins become tools behind it.

## Goals

- The main search shows songs from outside sources under the library's own,
  without repeating songs the library has.
- One action, **Add to library**, takes a song from a source to the library
  with no form, page change or review in the normal case.
- The heart works on a song that is not in the library: it downloads the song
  and favorites it once it is there.
- A song from an outside source shows that source's icon on its cover, instead
  of the fixed Discovery icon.

## Not in this design

Each gets its own design later, on top of this one:

- finding a song in one source and downloading it from another;
- adding a song that is not in the library to a playlist;
- swapping a queued preview for its library version;
- outside sources on Home and artist pages, and retiring the Discovery section;
- scheduled sync of a source's liked songs;
- Add to library, merged search and the heart on iOS, macOS and Android.

Navidrome stays the only library. A source never becomes a second library
backend, and accounts, sync and library tables do not change.

## Decisions

### Where acquisition runs

| Option | For | Against |
|---|---|---|
| **Companion Server (chosen)** | Continues when the app closes; matching is written once; every device sees the same state | Needs Navidrome sign-in in the server's config |
| Shared core on each device | No server change | Stops with the app; needs storage and a library lookup on Web, Electron and native hosts |
| Server downloads, device matches | Small server change | Each platform waits for scans and matches; two devices can disagree |

The server already holds the file's exact tags, triggers the scan and can have
a Navidrome account in its config. Song IDs are the same for every user of one
Navidrome, so the server can name the library song it found.

Favorites belong to a user, and Subsonic credentials never go to the Companion
Server. The server therefore only reports the library song; the **device**
favorites it with its own account.

### First client

Web and Electron, which share the React app. Source icons are the exception:
all clients get them now, since all of them already draw the badge.

## 1. Source icons

### Server

- `plugin.json` gains an optional `icon`: a path inside the plugin's folder to
  a square PNG, 128 to 512 px, at most 256 KiB. PNG only, because every client
  decodes it and it cannot carry scripts.
- A missing or invalid icon never stops a plugin from loading. An invalid one
  is logged and treated as missing. The path is resolved with the same
  containment checks as other plugin files.
- `GET /v1/discovery/providers/:id/icon` serves it with
  `X-Content-Type-Options: nosniff` and a long private cache time. It needs
  authentication like other media routes.
- Clients derive the path from the provider's ID, so capabilities do not name
  it; a 404 means there is no icon.
- The bundled `yt-dlp` plugin and `_template` get an icon, both drawn for this
  project.

### Which source a song came from

- `companionPreviewProvider(songId)` in `preview-song.ts` reads `provider` from
  the query of the media path in the preview ID. Discovery previews carry it
  already.
- The server adds `?provider=<id>` to an artifact's `streamUrl` when the
  artifact has a source provider, so previews of a run's tracks work the same.
- Files previewed from the music folder have no source.
- `CompanionPreviewSong` (Swift) and `CompanionPreviewIds` (Kotlin) mirror the
  function.

### Clients

- The badge loads the icon of the provider the preview names through the
  existing preview cover loader, as the cover ID
  `companion-preview:/v1/discovery/providers/<id>/icon`. The token is still added only at load time.
- It keeps its place and size: bottom-right, a fifth of the cover, within each
  client's present limits.
- The icon fills the circle in its own colors, untinted, on a neutral
  background with a thin ring so that it shows on any cover.
- The accessibility label and tooltip name the source ("From {{name}}").
- The Discovery symbol remains only as the fallback: no source, no icon, or a
  failed load.
- Surfaces: Web and Electron `CompanionPreviewBadge`; Apple
  `CompanionPreviewBadge` (SwiftUI) and `CompanionPreviewBadgeView` (UIKit),
  and the Mac's `MacPlayerArtworkView`; Android `CompanionPreviewBadge`.

## 2. Knowing what the library has

A new server module, `library-index`, keeps a small copy of Navidrome's songs
in `companion.db`: ID, title, artist, album, duration, size, suffix and ISRC
when Navidrome returns it.

- It reads all songs in pages through `search3`, as the web client's sync does.
- It refreshes at start, after each scan the server triggers, and when a check
  every 30 minutes finds that Navidrome scanned since.
- It needs `navidrome.url`, `username` and `password`. Without them it is off,
  and so is Add to library (section 3).

A source's song matches a library song when either holds:

1. both have an ISRC and they are equal;
2. normalized title and artist are equal and the durations differ by at most
   3 seconds. An unknown duration on either side is no match.

Normalizing uses Unicode NFKC, lower case, Simplified Chinese (the `opencc-js`
forms search ranking uses), and drops punctuation and "feat." credits. Accents
stay. Words
that name another recording, such as "live", "remix", "acoustic" or
"instrumental", stay, so those versions do not match the studio one. When
several songs match, the same album wins, then the lowest ID.

A missed match only shows a song the library already has. A wrong match hides
a song, so the rules prefer missing.

Discovery results gain `librarySongId` (string or null). `inLibrary` stays and
is true when either `librarySongId` or the existing import record is set. The
`imports` table gains `library_song_id`.

## 3. Add to library

### Requests

The server remembers each item it returns from search, feeds and pages for 30
days (`discovery_items`), so a request names the item only:

| Route | Meaning |
|---|---|
| `POST /v1/acquisitions` | `{ provider, externalId, type, fallback? }`; starts it or returns the one that exists |
| `GET /v1/acquisitions?active=1` | List, newest first |
| `GET /v1/acquisitions/:id` | One |
| `POST /v1/acquisitions/:id/retry` | Continue a failed one |
| `DELETE /v1/acquisitions/:id` | Cancel; never deletes an imported file |

`type` is `track`, `album` or `playlist`. `fallback` holds title, artist, album
and duration for an item the server has forgotten; its source URL is then
unknown. Requests are idempotent by provider, external ID and type, so two
devices or two taps give one download.

`/v1/capabilities` gains `modules.acquisition: { enabled, reason }`. It is
enabled when discovery and workflows are on, the music folder is writable and
the library index is configured. Clients that see it disabled, or an older
server without it, keep today's download dialog.

### States

| State | Meaning |
|---|---|
| `queued`, `downloading` | A workflow run exists; `progress` is the whole run's, 0 to 100 |
| `importing` | Files are moving into the music folder |
| `indexing` | Waiting for Navidrome's scan and the match |
| `ready` | `librarySongIds` is filled |
| `needs_attention` | The run waits for review; `runId` names it |
| `failed` | `error.code` and `message`; can be retried |
| `cancelled` | Stopped by a person |

### Steps

A track the library already has is `ready` at once, without a run.

1. **Choose the workflow.** The first of the item's `downloadWorkflowIds`, the
   recommended one leading, whose required inputs are all known from the item
   or have defaults. None: `failed` with `NO_WORKFLOW`.
2. **Run it** through the present engine. Workflow files need no change.
3. **Import.** A run that ends in `awaiting_review` is committed with
   `onDuplicate: skip` when every file has a title and an artist and a `track`
   gave exactly one file. Otherwise: `needs_attention`. A workflow that imports
   on its own goes straight on. Once a person commits a waiting run, the
   acquisition continues by itself.
4. **Index.** Wait for the debounced scan to finish, look each file up by its
   title through `search3`, and match it by its final tags, or by size and
   suffix when only one song has them. A file skipped as a duplicate is matched
   the same way.
5. **Ready.** Store the IDs in the acquisition and in `imports`.

If no match appears within five minutes, the acquisition is `failed` with
`INDEX_TIMEOUT`. The file stays imported, and a retry repeats only step 4.
After a server restart, an acquisition whose run the stop or a crash
interrupted is retried once; other states resume from the database.

## 4. Web and Electron

### Shared logic

Request builders, schemas and pure helpers (button state from an acquisition,
which intents are due) go into `packages/core/src/companion/acquisition.ts`,
exported from `companion-shared`. The native apps reuse it when their turn
comes; RPCs are added then.

### Search

- The search page and the command menu run a second query for outside songs
  (`type=track`, 8 results) with the same debounced text. It never delays or
  replaces library results.
- They appear in a **More sources** group after the library's groups, with the
  source's icon on each cover. Items whose `librarySongId` is set are left out.
- See all opens Discovery's search with the same words.
- "No results" shows only after both searches end empty. A source that fails
  leaves its results out. If the whole request fails, the group shows one quiet
  line with Retry.
- Without a configured Companion Server, or offline, nothing changes from
  today and no request is sent.

### Add button

| State | Shows | Press |
|---|---|---|
| Not in the library | Plus | Starts it |
| Queued to indexing | Progress ring | Offers to cancel |
| Ready | Check | Nothing |
| Needs attention | Warning | Opens the run page |
| Failed | Retry | Retries |

The same button is on outside rows in search, on Discovery's songs, and in the
player's menu for a preview. Discovery's present dialog stays available as
**Download with options**. Albums and playlists in Discovery use the button
too; the heart below is for songs only.

Active acquisitions are polled every 2 seconds, and not at all when there are
none. When one becomes ready the app syncs its library and refreshes the
search. Starting one shows no toast; `needs_attention` and `failed` do.

### Heart

- Pressing the heart on a Discovery preview fills it at once, records an
  **intent** and starts an acquisition if there is none.
- Intents hold the account scope, server, provider, external ID, time, and
  whether the heart started the download. They persist through
  `src/store/native-storage.ts`, survive restarts and are erased with the
  account's data.
- When the acquisition is ready, the device calls `getSong` with its own
  account. If the song exists and one normalized title holds the other (sources
  add words to titles), it is favorited and the intent is removed. This also
  protects an account whose Navidrome is not the one the Companion Server uses.
- If that check fails, the intent is removed and a toast says the song was
  added but could not be favorited. A network error keeps the intent for the
  next start or reconnect.
- Pressing the heart again before it is ready removes the intent. It also
  cancels the acquisition if the heart started it and it has not reached
  `importing`.
- Previews of run files and of the music folder keep the heart disabled, as
  they name no source item.

Until their turn, iOS, macOS and Android hide the heart on previews as they do
now. Coordination does not change: a queue with a preview is still withdrawn.

## Security

- The Companion token stays out of IDs, queues, stored state and logs. Icons
  use the same load-time path as preview covers.
- Subsonic credentials never go to the Companion Server.
- The server takes the source URL from its own record of the item, not from
  the request.
- Acquisition uses the present authentication and per-plugin fault isolation.
- Plugins remain responsible for what they may download. Those for services
  whose audio is protected against copying should offer discovery only.

## Checks

Automated tests cover stable rules only: title normalizing and matching, icon
validation and containment, acquisition states including restart and timeout,
idempotent requests, provider parsing against shared examples in TypeScript,
Swift and Kotlin, and the choice of due intents.

By hand:

1. Search for a song the library lacks, add it, and see it in the library
   without leaving the search page.
2. Search for a song the library has; it appears once.
3. Press the heart, close the app during the download, reopen it, and find the
   song in Favorites.
4. Stop Navidrome during indexing, start it, retry, and get no second download.
5. Preview songs from two sources; each cover shows its own icon in the bar,
   full player, mini player and queue on every client.
6. Turn the Companion Server off; library search is as fast as before.

## Order of work

1. Source icons, server and all clients. Independent of the rest.
2. Library index and `librarySongId`.
3. Acquisitions on the server.
4. Merged search and the Add button on Web and Electron.
5. The heart on Web and Electron.

Each step ships on its own and updates `docs/architecture/companion-server.md`
and the affected client's document in the same change.

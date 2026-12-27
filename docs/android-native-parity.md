# Native Android app parity

The native app in `android/` replaces the Capacitor Android host. It was built
to the behavior of the web app as it ran inside that host, page by page and
setting by setting. This note records where the native app deliberately
differs, what it adds, and what can only be checked on a device.

## Covered

- **Sign-in**: primary and fallback server URLs, protocol check, sign-out, and
  the server settings page.
- **Home**: carousel, pinned items, album sections, and the devices playing
  elsewhere.
- **Library**: playlists, albums with every filter of the web app (by name,
  artist, genre, or year; starred, most played, recently added, recently
  played, random; an artist's discography; search), artists, songs (an
  artist's tracks, search), favorites, and radios.
- **Search** and the **detail pages** for albums, artists, and playlists.
- **Menus**: play, play next, add last, pin, like, download and remove
  download, add to playlist, playlist and radio forms (a playlist's edit
  form also puts its songs in order), delete confirmations, go to artist or
  album, and song info.
- **Player**: mini player; full player with the playing view, lyrics, and the
  queue above shared controls, which the lyrics can hide, or beside them in
  landscape; per-song lyrics
  settings, sleep timer, like, shuffle, repeat, volume, and ReplayGain. While a song waits for audio,
  Pause stays and, after 800ms, moving stripes cover the rest of the full
  player's seek bar.
- **Lyrics**: source priority, LRCLIB, a custom lyrics server, per-song
  choices and offsets, translations and romanization, and dots during long
  pauses.
- **Queue**: history, manually queued songs, the context queue, reordering,
  removal, and confirmation before queued songs are replaced.
- **Offline**: downloads of songs, albums, playlists, and artists; smart
  downloads; quotas; the cache manager; sync status.
- **Server unreachable**: songs that are not kept on the device are dimmed and
  do not start, and the queue goes on with the next kept song, until the server
  answers again.
- **Settings**: server, appearance, language, player and audio, content,
  offline experience, cross-device, privacy and security.
- **Cross-device**: registration, the device list, remote control, and
  handoff in both directions.

## Deliberate differences

- **Signing out** also clears the library, the downloads, and the images. The
  web app keeps them, and a different server could then show the previous
  library.
- **Clearing a cache** asks first.
- **Downloads** run in the app process without a foreground service. They stop
  with the process, and the user's own downloads resume at the next start.
- **Library caching** cannot be switched off: every list reads the core's
  library.
- **Audio files the earlier native versions kept** (in the legacy audio cache,
  including those the Capacitor app left without an index row, adopted as
  explicit downloads) stay playable, listed and removable, but nothing new is
  downloaded into them; new downloads are the core's, and the user's unfinished
  legacy downloads are queued there on the first start.
- **Scrobbles** the old engine had not submitted when the app was updated are
  dropped; the core scrobbles from then on.
- **Settings without meaning on a phone** are left out: automatic fullscreen,
  pointer cursors, and browser picture-in-picture.
- **History sync** over the coordination server is not implemented. The web
  app never calls it either.
- **The smart-download rule for favorite playlists** depends on the server
  reporting starred playlists.
- **Language** follows the app's own setting. Android's per-app language
  picker is not connected to it.
- **Release builds** are shrunk with R8, so a release build can behave
  differently from a debug build where reflection is involved.
- **The system's media controls** on Android 13 and later show the system's
  own loading spinner while playback waits for audio, where the browser's
  controls and iOS keep Pause. Android draws them from the media session's
  `STATE_BUFFERING`, and the app leaves that look to the platform.

These match the web app on purpose, although they may look like gaps: while
another device is controlled, queue rows cannot be reordered or removed and
radios do not start; signing out keeps the device registered for
cross-device use.

## Native additions

- Tapping the playback notification or the system's media controls opens the
  full player.
- The full player follows the predictive back gesture.
- A sideways swipe over the mini player, or over the cover and the song's name in
  the full player, changes the song, as on iOS.
- Album and playlist pages zoom out of the tapped artwork and back into it, with
  the predictive back gesture too, as on iOS.
- Other pages open and close like Android's own activities, and the predictive
  back gesture previews the page behind the same way.
- While a volume bar of this device's playback is on screen, the volume keys
  change the volume without the system's volume panel. The web app asks its
  native host for the same while its full player is open.
- The mini player and the full player say which device is being controlled.
- Screen readers move rows of the queue, of the songs in a playlist's edit
  form and of the lyric source list with "Move up" and "Move down" actions.

## To check on a device

- Installing over the Capacitor build keeps the sign-in, imports the
  settings, and keeps the library and the downloads.
- Background playback, the notification and lock screen controls, Bluetooth
  and headset buttons, audio focus, and the sleep timer.
- The notification tap, the volume keys in the player, and predictive back
  (Android 14 and later).
- The full player in two columns on a phone on its side: opening and closing
  the lyrics and the queue, turning the phone with either open, and the cover
  flying to and from the mini player.
- Swiping between songs in both players: against pulling the player open or down
  and the back gesture at the screen's edge, at the ends of the queue, with
  manually queued songs, and while another device is controlled.
- Scrolling and lyric blur performance (blur needs Android 12 or later).
- Waiting for audio on a slow connection: Pause in both players, Pause in
  the notification up to Android 12 and the system's loading spinner in the
  notification and on the lock screen from Android 13, the stripes on the
  seek bar, their standstill with animations removed, and a lock screen
  clock that stops until audio plays. A device controlling this one shows
  Pause meanwhile, and its clock stands still. While this device controls
  another one that waits, its notification and lock screen show the same as
  for its own waiting.
- Downloads and smart downloads against a real server, on Wi-Fi and on a
  metered connection, and that files downloaded by an earlier version still
  play offline, show in the cache manager and can be removed.
- Updating over a build that has a saved queue: it comes back once through the
  core, a saved cross-device registration is imported once, and radio, the
  notification and the lock screen controls still work for songs, radio and a
  controlled device.
- Losing the server while a song streams and while a list is open, with and
  without kept songs in the queue, and its return without a network change.
- Cross-device playback with a coordination server and a second client.
- A release build, which is shrunk with R8.

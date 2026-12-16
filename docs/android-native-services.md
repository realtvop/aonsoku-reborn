# Android native service boundaries

The `android/core` module (`:core`) exposes application-scoped Kotlin services
to the native Compose app in `android/app`. Screens use these services or bind
to `PlaybackService.LocalBinder`; services never hold an `Activity`.

## Service graph and lifetime

`AppServices.getInstance(context)` is the application-scoped graph. It owns
the shared `AuthenticationService`, `PreferencesService`, `LibraryService`,
and `AudioCacheService` instances, the core runtime bridge, and registers the
currently running `AudioService` port. Registration is replace-safe: service
recreation replaces the old port, and unregistering an old instance cannot
clear a newer one.

`PlaybackService` owns the Media3 session, the foreground notification, the
ExoPlayer that plays internet radio, audio-route and system-volume resources.
It does not play songs: the core plays them through its own audio-player host
adapter and projects what is playing (or what a controlled device plays) into
this service's session and notification (`showCoreMedia`). There is no queue,
scrobbling or playback persistence here. Its binder exposes `getService()` and
`getAudioService()`. `playbackState` is a `StateFlow`; `events` is a shared
event stream. The service serializes player mutations on the Android main
dispatcher.

`LibraryService.getInstance(context)` owns Room, the image/cover cache, lyrics
rows, and the cache index. Metadata sync and every library query run in the
core; Room's library tables remain only for the one-time import into the core
database and for erasure, and their DAOs offer nothing but `deleteAll`.

`AudioCacheService.getInstance(context)` holds the audio the earlier Android
versions kept for offline playback. Nothing downloads into it any more: the
core's Offline domain does. It stays so those files remain playable, listed,
removable and erased with the account.

- **Files** live in `filesDir/AudioCache/<cacheId>.<ext>` (`cacheId` is the
  URL-safe base64 of the song id, see `AudioCacheUtils`), next to a small
  metadata file with the content type.
- **Index**: one `cacheMeta` row of type `audio` per file, with the source it
  was kept for: `explicit` (the user asked; only the user removes it),
  `smart` or `lru`. `initializeLegacy()` deletes the `lru` files, since the
  core keeps its own cache of what was played. Rows of type `album` and `playlist` note which collections
  were downloaded as a whole. `initializeLegacy()` reconciles rows and files: a
  row without a file is dropped, and a file without a row is adopted as
  `explicit`. It also returns the song ids of `pending-downloads.json`, which
  `OfflineManager` queues in the core before `finishLegacyPending()` deletes
  the file.
- **Playback and cleanup**: `HostAudioPlayerAdapter` plays a file through
  `legacyPlaybackFile` and removes one it cannot play; `remove`, `clear(source)`
  and `clearAll` delete files and rows.
- **Observation**: `cached` is a `StateFlow` keyed by song id.

Deciding what to download (the user's requests, smart-download rules, quotas
from settings) is the app's `data/offline/OfflineManager` talking to the core's
Offline RPCs, not a `:core` concern.

`AuthenticationService.getInstance(context)` holds the encrypted credentials
the host needs to sign stream, cover-art and avatar URLs. Sign-in, probing and
every Subsonic request belong to the core's Session and Subsonic domains.
`PreferencesService.getInstance(context)` owns the DataStore wrapper and
preference change flow. Both services use `applicationContext` and stay alive
when an activity is destroyed.

## Native UI examples

```kotlin
val services = AppServices.getInstance(applicationContext)
val authentication = services.authentication
val credentials = authentication.getCredentials()

val audio = services.audioService()
audio?.events?.collect { event -> /* radio and notification events */ }
audio?.execute(AudioCommand.Pause)
```

For playback service binding, retain the `ServiceConnection` only for the
screen lifecycle. The service itself is not released when the screen goes
away. Each caller must collect and cancel its own flow job; subscribing or
cancelling one client does not replace other clients.

## Coordination

The coordination socket, registration, heartbeats, de-duplication, remote
control and handoff all run in the core (Coordination, Queue and Playback
RPCs). The app owner is `data/coordination/CoordinationManager`: it registers
the device, fetches the tickets, reconnects with a backoff capped at 30
seconds, keeps the device list and the projected snapshots, and runs remote
control and the handoffs the user starts. `LegacyCoordinationRegistration`
only reads the registration the pre-core runtime saved (the
`aonsoku_coordination` preferences plus Keystore-wrapped tokens) for a
one-time import, and erases it when the import is done or the account is
forgotten.

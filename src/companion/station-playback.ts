import {
  type CompanionDiscoveryResult,
  type CompanionStationFeedback,
  type CompanionStationRef,
  companionApi,
  companionPaths,
} from "@aonsoku/core/companion-shared";
import { create } from "zustand";
import { companionFetch } from "@/companion/client";
import { playCompanionPreviews } from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import { usePlayerStore } from "@/store/player.store";
import type { ISong } from "@/types/responses/song";
import { logger } from "@/utils/logger";

/**
 * A Companion station playing on this device. Its tracks are previews in the playing list; when three
 * or fewer of them are left after the current song, the next ones are
 * fetched and appended, with what was played and skipped since the last
 * call. Playing anything else ends it. It lives in memory only: after a
 * reload the songs already queued play out and nothing more is added.
 */

export const STATION_REFILL_AT = 3;
const STATION_PAGE = 8;
/** Leaving a track before this much of it counts as a skip. */
const SKIP_SECONDS = 30;

interface Track {
  provider: string;
  externalId: string;
}

interface ActiveStation {
  station: CompanionStationRef;
  name: string;
  sessionId: string | null;
  tracks: Map<string, Track>;
  /** A station song has been current: the station really started. */
  started: boolean;
  fetching: boolean;
  /** Two refills in a row brought nothing new. */
  exhausted: number;
  history: Track[];
  feedback: CompanionStationFeedback[];
}

let active: ActiveStation | null = null;

/** The station on screen: its name, and whether it is starting. */
export const useCompanionStation = create<{
  name: string | null;
  starting: boolean;
}>(() => ({ name: null, starting: false }));

/** The queue song of a result that previews, or null. */
export function resultPreviewSong(
  result: CompanionDiscoveryResult,
): ISong | null {
  if (!result.supportsInstantPreview || result.type !== "track") return null;
  return companionPreviewSong({
    mediaPath: companionPaths.preview(result.provider, result.externalId),
    title: result.title,
    artist: result.artist,
    album: result.album,
    artworkPath: result.artworkUrl,
    duration: result.durationSec,
  });
}

/**
 * Starts a station: fetches its first tracks and plays them as a new queue
 * (with the usual replacement confirmation). Fails when the server sends
 * nothing playable.
 */
export async function startCompanionStation(
  ref: CompanionStationRef,
  name: string,
) {
  useCompanionStation.setState({ starting: true });
  try {
    const next = await companionFetch(
      companionApi.stationNext({
        station: ref,
        limit: STATION_PAGE,
      }),
    );
    const station: ActiveStation = {
      station: ref,
      name,
      sessionId: next.sessionId,
      tracks: new Map(),
      started: false,
      fetching: false,
      exhausted: 0,
      history: [],
      feedback: [],
    };
    const songs = songsOf(station, next.tracks);
    if (songs.length === 0) throw new Error("NOTHING_TO_PLAY");
    active = station;
    useCompanionStation.setState({ name });
    playCompanionPreviews(songs, 0, name);
  } finally {
    useCompanionStation.setState({ starting: false });
  }
}

export function stopCompanionStation() {
  active = null;
  useCompanionStation.setState({ name: null });
}

function songsOf(
  station: ActiveStation,
  tracks: readonly CompanionDiscoveryResult[],
) {
  return tracks.flatMap((track) => {
    const song = resultPreviewSong(track);
    if (!song || station.tracks.has(song.id)) return [];
    station.tracks.set(song.id, {
      provider: track.provider,
      externalId: track.externalId,
    });
    return [song];
  });
}

/** Called on every player change; does nothing without a station. */
function follow(
  current: ISong | null,
  previous: { song: ISong | null; progress: number },
) {
  const station = active;
  if (!station) return;
  const { songlist } = usePlayerStore.getState();

  if (previous.song && previous.song.id !== current?.id) {
    const left = station.tracks.get(previous.song.id);
    if (left) {
      station.history.push(left);
      const duration = previous.song.duration || 0;
      if (
        previous.progress < Math.min(SKIP_SECONDS, duration / 2 || SKIP_SECONDS)
      ) {
        station.feedback.push({ ...left, signal: "skip" });
      }
    }
  }

  if (!current) return;
  if (!station.tracks.has(current.id)) {
    // Something else plays: the station has ended, unless it never began
    // (the replacement was cancelled), when it is simply dropped.
    stopCompanionStation();
    return;
  }
  station.started = true;

  if (songlist.isInUserQueue) return;
  const after = songlist.contextQueue.songs.slice(
    songlist.contextQueue.currentIndex + 1,
  );
  const left = after.filter((song) => station.tracks.has(song.id)).length;
  if (left > STATION_REFILL_AT || station.fetching || station.exhausted >= 2)
    return;
  refill(station).catch(() => {});
}

async function refill(station: ActiveStation) {
  station.fetching = true;
  const history = station.history.splice(0);
  const feedback = station.feedback.splice(0);
  try {
    const next = await companionFetch(
      companionApi.stationNext({
        station: station.station,
        sessionId: station.sessionId,
        history,
        feedback,
        limit: STATION_PAGE,
      }),
    );
    if (active !== station) return;
    station.sessionId = next.sessionId;
    const songs = songsOf(station, next.tracks);
    station.exhausted = songs.length === 0 ? station.exhausted + 1 : 0;
    usePlayerStore.getState().actions.appendToContextQueue(songs);
  } catch (error) {
    // Sent again with the next refill.
    station.history.unshift(...history);
    station.feedback.unshift(...feedback);
    logger.error("[CompanionStation] refill failed", error);
  } finally {
    station.fetching = false;
  }
}

/** Starts following the player; returns the unsubscribe. */
export function followCompanionStation() {
  let previous = {
    song: usePlayerStore.getState().songlist.currentSong,
    progress: 0,
  };
  return usePlayerStore.subscribe((state) => {
    const song = state.songlist.currentSong;
    if (song?.id !== previous.song?.id) {
      follow(song, previous);
    }
    previous = { song, progress: state.playerProgress.progress };
  });
}

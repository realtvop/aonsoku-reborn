import {
  type CompanionAcquisition,
  companionPreviewItem,
  companionPreviewPath,
  dueCompanionHearts,
  isCompanionPreviewId,
  isSameTitle,
} from "@aonsoku/core/companion-shared";
import { toast } from "react-toastify";
import { isAppRequestError } from "@/api/errors";
import {
  acquire,
  canAcquireNow,
  cancelAcquisition,
  findAcquisition,
  retryAcquisition,
} from "@/companion/acquisitions";
import { companionErrorMessage } from "@/companion/errors";
import i18n from "@/i18n";
import { libraryAccountKey } from "@/lib/library-owner";
import { queryClient } from "@/lib/queryClient";
import { songs } from "@/service/songs";
import { star } from "@/service/star";
import { useAppStore } from "@/store/app.store";
import { useCompanionStore } from "@/store/companion.store";
import {
  hasCompanionHeart,
  putCompanionHeart,
  removeCompanionHeart,
  type SavedHeart,
  useCompanionHeartsStore,
} from "@/store/companion-hearts.store";
import { libraryDb, withStarredAt } from "@/store/library-db";
import type { ISong } from "@/types/responses/song";
import { queryKeys } from "@/utils/queryKeys";

/**
 * The heart on a song that is not in the library: it adds the song and
 * favorites it once it is there. Favorites belong to a Navidrome account and
 * its credentials never go to the Companion Server, so this device does the
 * favoriting.
 */

const currentScope = () => ({
  account: libraryAccountKey(useAppStore.getState().data),
  server: useCompanionStore.getState().url,
});

const itemOf = (songId: string | null | undefined) =>
  companionPreviewItem(companionPreviewPath(songId));

/**
 * Whether a song's heart works: a library song's always, a preview's when it
 * names a source's song (run and music folder files do not) and the server
 * can add it.
 */
export const canHeart = (
  songId: string | null | undefined,
  canAdd = canAcquireNow(),
) => !isCompanionPreviewId(songId) || (canAdd && itemOf(songId) !== null);

function findHeart(hearts: SavedHeart[], songId: string | null | undefined) {
  const item = itemOf(songId);
  if (!item) return undefined;
  const { account, server } = currentScope();
  return hearts.find(
    (heart) =>
      heart.account === account &&
      heart.server === server &&
      heart.provider === item.provider &&
      heart.externalId === item.externalId,
  );
}

/** Whether a preview's heart is filled. */
export const useCompanionHeart = (songId: string | null | undefined) =>
  useCompanionHeartsStore((state) => Boolean(findHeart(state.hearts, songId)));

export const isCompanionHearted = (songId: string | null | undefined) =>
  Boolean(findHeart(useCompanionHeartsStore.getState().hearts, songId));

export async function toggleCompanionHeart(song: ISong): Promise<void> {
  const item = itemOf(song.id);
  if (!item) return;
  const existing = findHeart(
    useCompanionHeartsStore.getState().hearts,
    song.id,
  );
  if (existing) return takeBack(existing);
  if (!canAcquireNow()) return;

  const target = { ...item, type: "track" as const };
  const heart: SavedHeart = {
    ...currentScope(),
    ...item,
    started: false,
    at: Date.now(),
  };
  putCompanionHeart(heart);
  try {
    const known = await findAcquisition(target);
    if (!hasCompanionHeart(heart)) return;
    const started = !known || known.state === "cancelled";
    if (started) putCompanionHeart({ ...heart, started });
    const acquisition =
      known?.state === "failed"
        ? await retryAcquisition(known.id)
        : await acquire({
            ...target,
            fallback: {
              title: song.title,
              artist: song.artist || null,
              album: song.album || null,
              durationSec: song.duration || null,
            },
          });
    // Taken back while the request was on its way.
    if (started && !hasCompanionHeart(heart)) await stop(acquisition);
  } catch (error) {
    removeCompanionHeart(heart);
    toast.error(companionErrorMessage(error, i18n.t));
  }
}

async function stop(acquisition: CompanionAcquisition) {
  if (acquisition.state === "queued" || acquisition.state === "downloading") {
    await cancelAcquisition(acquisition.id);
  }
}

async function takeBack(heart: SavedHeart) {
  removeCompanionHeart(heart);
  try {
    if (heart.songId) {
      await setFavorite(heart.songId, false);
    } else if (heart.started) {
      const acquisition = await findAcquisition({ ...heart, type: "track" });
      if (acquisition && !hasCompanionHeart(heart)) await stop(acquisition);
    }
  } catch (error) {
    if (heart.songId) putCompanionHeart(heart);
    toast.error(companionErrorMessage(error, i18n.t));
  }
}

/** This device's Navidrome does not have the song the server added. */
class SongMissingError extends Error {}

/** A clear "no such song"; a network or sign-in error may still pass. */
const isMissing = (error: unknown) =>
  error instanceof SongMissingError ||
  (isAppRequestError(error) &&
    error.kind === "server_error" &&
    /not found/i.test(error.message));

async function setFavorite(songId: string, favorite: boolean, title?: string) {
  const song = await songs.getSong(songId);
  if (!song || (title !== undefined && !isSameTitle(title, song.title))) {
    throw new SongMissingError("The library does not have the added song");
  }
  if (Boolean(song.starred) !== favorite) {
    await star.handleStarItem({ id: songId, starred: !favorite });
    await libraryDb.songs.put(
      withStarredAt({
        ...song,
        starred: favorite ? new Date().toISOString() : undefined,
      }),
    );
  }
  for (const queryKey of [
    queryKeys.song.all,
    queryKeys.favorites.count,
    queryKeys.favorites.list,
    [...queryKeys.album.single, song.albumId],
  ]) {
    queryClient.invalidateQueries({ queryKey });
  }
}

let settling: Promise<unknown> = Promise.resolve();

/**
 * Favorites the hearts whose songs arrived. Returns false when Navidrome
 * gave no clear answer, so the caller tries again later. One pass runs at a
 * time; a heart pressed during one is picked up by the next.
 */
export function settleCompanionHearts(
  acquisitions: readonly CompanionAcquisition[],
): Promise<boolean> {
  const next = settling.then(() => settle(acquisitions));
  settling = next.catch(() => {});
  return next;
}

async function settle(
  acquisitions: readonly CompanionAcquisition[],
): Promise<boolean> {
  const scope = currentScope();
  const due = dueCompanionHearts(
    useCompanionHeartsStore.getState().hearts.filter((heart) => !heart.songId),
    acquisitions,
    scope,
  );
  for (const heart of due.dropped) removeCompanionHeart(heart);
  for (const { heart, songId, title } of due.ready) {
    try {
      await setFavorite(songId, true, title);
    } catch (error) {
      if (!isMissing(error)) return false;
      removeCompanionHeart(heart);
      toast.error(i18n.t("companion.add.favoriteFailed"));
      continue;
    }
    if (currentScope().account !== scope.account) return true;
    if (hasCompanionHeart(heart)) putCompanionHeart({ ...heart, songId });
    // Taken back while it was being favorited.
    else await setFavorite(songId, false).catch(() => {});
  }
  return true;
}

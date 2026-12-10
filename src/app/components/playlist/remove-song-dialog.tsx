import { useTranslation } from "react-i18next";

import { toast } from "react-toastify";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/app/components/ui/alert-dialog";
import { showPlaylistChange } from "@/queries/playlists";
import { subsonic } from "@/service/subsonic";
import { usePlaylistRemoveSong } from "@/store/playlists.store";

export function RemoveSongFromPlaylistDialog() {
  const { t } = useTranslation();
  const { confirmDialogState, setConfirmDialogState, actionData } =
    usePlaylistRemoveSong();

  const count = actionData.songIndexes.length;

  async function handleRemoveFromPlaylist() {
    const { playlistId, songIndexes, songIds } = actionData;

    try {
      // Indexes come from the copy the page shows; send them only while
      // the server still has the same song at each one.
      const current = await subsonic.playlists.getOne(playlistId);
      const entries = current?.entry ?? [];
      const unchanged =
        current !== null &&
        songIds.length === songIndexes.length &&
        songIndexes.every(
          (index, i) => entries[Number(index)]?.id === songIds[i],
        );

      if (!unchanged) {
        showPlaylistChange(playlistId, current);
        toast.error(t("playlist.form.changed"));
        return;
      }

      const playlist = await subsonic.playlists.update({
        playlistId,
        songIndexToRemove: songIndexes,
      });
      showPlaylistChange(playlistId, playlist);
      toast.success(t("playlist.form.removeSong.toast.success", { count }));
    } catch (err) {
      console.warn(`[playlists] failed to remove songs of ${playlistId}:`, err);
      toast.error(t("playlist.form.removeSong.toast.error", { count }));
    }
  }

  return (
    <AlertDialog
      open={confirmDialogState}
      onOpenChange={(state) => setConfirmDialogState(state)}
    >
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>
            {t("playlist.form.removeSong.title", { count })}
          </AlertDialogTitle>
          <AlertDialogDescription>
            {t("playlist.form.removeSong.description")}
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>{t("logout.dialog.cancel")}</AlertDialogCancel>
          <AlertDialogAction onClick={handleRemoveFromPlaylist}>
            {t("logout.dialog.confirm")}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

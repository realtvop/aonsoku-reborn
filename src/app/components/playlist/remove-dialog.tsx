import { useMutation } from "@tanstack/react-query";
import { type MouseEvent } from "react";
import { useTranslation } from "react-i18next";
import { useMatches, useNavigate } from "react-router-dom";
import { toast } from "react-toastify";

import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import { showPlaylistRemoved } from "@/queries/playlists";
import { ROUTES } from "@/routes/routesList";
import { cacheManager } from "@/service/cache";
import { subsonic } from "@/service/subsonic";
import { useRemovePlaylist } from "@/store/playlists.store";

export function RemovePlaylistDialog() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const matches = useMatches();

  const { playlistId, confirmDialogState, setConfirmDialogState } =
    useRemovePlaylist();

  function navigateIfNeeded() {
    const isOnPlaylistPage = matches.find((route) => route.id === "playlist");
    const pageId = isOnPlaylistPage?.params.playlistId ?? "";

    if (pageId === playlistId) navigate(ROUTES.LIBRARY.HOME);
  }

  const removeMutation = useMutation({
    mutationFn: subsonic.playlists.remove,
    onSuccess: (_, removedId) => {
      showPlaylistRemoved(removedId);
      cacheManager
        .removePlaylistDownload(removedId)
        .catch((err) =>
          console.warn(
            `[playlists] failed to remove the download of ${removedId}:`,
            err,
          ),
        );
      toast.success(t("playlist.form.delete.toast.success"));
      setConfirmDialogState(false);
      navigateIfNeeded();
    },
    onError: () => {
      toast.error(t("playlist.form.delete.toast.error"));
    },
  });

  function handleRemovePlaylist(e: MouseEvent<HTMLButtonElement>) {
    e.preventDefault();

    removeMutation.mutate(playlistId);
  }

  return (
    <ConfirmationDialog
      open={confirmDialogState}
      onOpenChange={setConfirmDialogState}
      title={t("playlist.form.delete.title")}
      description={t("playlist.form.delete.description")}
      onConfirm={handleRemovePlaylist}
    />
  );
}

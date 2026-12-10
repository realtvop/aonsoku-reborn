import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Loader2 } from "lucide-react";
import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { Button } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import { PlaylistChangedError } from "@/service/playlists";
import { subsonic } from "@/service/subsonic";
import { queryKeys } from "@/utils/queryKeys";
import {
  PlaylistReorderItem,
  PlaylistReorderList,
  toReorderItems,
} from "./reorder-list";
import { usePlaylistReorderStore } from "./reorder-store";

/** Mounted once by the base layout; opened from `ReorderPlaylistOption`. */
export function PlaylistReorderDialog() {
  const open = usePlaylistReorderStore((state) => state.open);
  const playlist = usePlaylistReorderStore((state) => state.playlist);
  const session = usePlaylistReorderStore((state) => state.session);
  const setOpen = usePlaylistReorderStore((state) => state.setOpen);
  const closeSession = usePlaylistReorderStore((state) => state.closeSession);

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      {playlist && (
        <PlaylistReorderEditor
          key={session}
          playlistId={playlist.id}
          playlistName={playlist.name}
          onClose={() => closeSession(session)}
        />
      )}
    </Dialog>
  );
}

interface PlaylistReorderEditorProps {
  playlistId: string;
  playlistName: string;
  onClose: () => void;
}

function PlaylistReorderEditor({
  playlistId,
  playlistName,
  onClose,
}: PlaylistReorderEditorProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const [items, setItems] = useState<PlaylistReorderItem[] | null>(null);
  const [initialIds, setInitialIds] = useState<string[]>([]);
  const [isDragging, setIsDragging] = useState(false);

  function refreshPlaylistQueries() {
    return Promise.all([
      queryClient.invalidateQueries({ queryKey: queryKeys.playlist.all }),
      queryClient.invalidateQueries({
        queryKey: [...queryKeys.playlist.single, playlistId],
      }),
    ]);
  }

  // Always edit the server's current order, never a cached copy.
  // biome-ignore lint/correctness/useExhaustiveDependencies: load once per editor session
  useEffect(() => {
    let cancelled = false;

    subsonic.playlists
      .getOne(playlistId)
      .then((playlist) => {
        if (cancelled) return;
        if (!playlist) {
          refreshPlaylistQueries();
          toast.error(t("playlist.form.changed"));
          onClose();
          return;
        }
        const songs = playlist.entry ?? [];
        setInitialIds(songs.map((song) => song.id));
        setItems(toReorderItems(songs));
      })
      .catch(() => {
        if (cancelled) return;
        toast.error(t("playlist.reorder.toast.error"));
        onClose();
      });

    return () => {
      cancelled = true;
    };
  }, [playlistId]);

  const saveMutation = useMutation({
    mutationFn: (songIds: string[]) =>
      subsonic.playlists.reorder(playlistId, songIds),
    onSuccess: async () => {
      await refreshPlaylistQueries();
      toast.success(t("playlist.reorder.toast.success"));
      onClose();
    },
    onError: async (error) => {
      if (error instanceof PlaylistChangedError) {
        await refreshPlaylistQueries();
        toast.error(t("playlist.form.changed"));
        onClose();
        return;
      }
      toast.error(t("playlist.reorder.toast.error"));
    },
  });

  function handleSave() {
    if (!items) return;
    const songIds = items.map((item) => item.song.id);
    const isUnchanged =
      songIds.length === initialIds.length &&
      songIds.every((id, index) => id === initialIds[index]);

    if (isUnchanged) {
      onClose();
      return;
    }

    saveMutation.mutate(songIds);
  }

  return (
    <DialogContent
      className="flex max-h-[85dvh] max-w-[500px] flex-col"
      aria-describedby={undefined}
      onEscapeKeyDown={(e) => {
        // Escape cancels the drag first.
        if (isDragging) e.preventDefault();
      }}
    >
      <DialogHeader className="pr-6">
        <DialogTitle>{t("options.playlist.reorder")}</DialogTitle>
        <p className="truncate text-sm text-muted-foreground">{playlistName}</p>
      </DialogHeader>

      <div className="-mx-4 min-h-0 flex-1 overflow-y-auto px-2">
        {items ? (
          <PlaylistReorderList
            items={items}
            onChange={setItems}
            onDraggingChange={setIsDragging}
          />
        ) : (
          <div className="flex h-32 items-center justify-center">
            <Loader2 className="h-6 w-6 animate-spin text-muted-foreground" />
          </div>
        )}
      </div>

      <DialogFooter className="gap-2">
        <Button
          variant="outline"
          onClick={onClose}
          disabled={saveMutation.isPending}
        >
          {t("generic.cancel")}
        </Button>
        <Button
          onClick={handleSave}
          disabled={!items || saveMutation.isPending}
        >
          {saveMutation.isPending && (
            <Loader2 className="mr-2 h-4 w-4 animate-spin" />
          )}
          {t("playlist.reorder.save")}
        </Button>
      </DialogFooter>
    </DialogContent>
  );
}

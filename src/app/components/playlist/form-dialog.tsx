import { zodResolver } from "@hookform/resolvers/zod";
import { Loader2 } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { useForm } from "react-hook-form";
import { useTranslation } from "react-i18next";

import { toast } from "react-toastify";
import { z } from "zod";
import { Button } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import {
  Form,
  FormControl,
  FormDescription,
  FormField,
  FormItem,
  FormLabel,
  FormMessage,
} from "@/app/components/ui/form";
import { Input } from "@/app/components/ui/input";
import { Switch } from "@/app/components/ui/switch";
import { Textarea } from "@/app/components/ui/textarea";
import { useIsMobile } from "@/app/hooks/use-mobile";
import { cn } from "@/lib/utils";
import {
  invalidatePlaylistList,
  showPlaylistChange,
} from "@/queries/playlists";
import { PlaylistChangedError } from "@/service/playlists";
import { subsonic } from "@/service/subsonic";
import { useIsOnline } from "@/store/cache.store";
import { usePlaylists } from "@/store/playlists.store";
import { PlaylistData } from "@/types/playlistsContext";
import {
  PlaylistReorderItem,
  PlaylistReorderList,
  toReorderItems,
} from "./reorder-list";

const playlistSchema = z.object({
  name: z.string().min(2, { message: "playlist.form.validations.nameLength" }),
  comment: z.string(),
  isPublic: z.boolean(),
});

type PlaylistSchema = z.infer<typeof playlistSchema>;

const defaultValues: PlaylistSchema = {
  name: "",
  comment: "",
  isPublic: true,
};

function sameFields(a: PlaylistSchema, b: PlaylistSchema) {
  return (
    a.name === b.name && a.comment === b.comment && a.isPublic === b.isPublic
  );
}

export function CreatePlaylistDialog() {
  const { data, setData, playlistDialogState, setPlaylistDialogState } =
    usePlaylists();
  // Escape cancels a drag in the song order before it closes the dialog.
  const isDragging = useRef(false);
  const setDragging = useCallback((dragging: boolean) => {
    isDragging.current = dragging;
  }, []);

  function close() {
    setPlaylistDialogState(false);
    clear();
  }

  function clear() {
    setData({} as PlaylistData);
  }

  return (
    <Dialog
      defaultOpen={false}
      open={playlistDialogState}
      onOpenChange={(state) => {
        if (!state) clear();
        setPlaylistDialogState(state);
      }}
    >
      <DialogContent
        className="max-w-[500px]"
        aria-describedby={undefined}
        onEscapeKeyDown={(e) => {
          if (isDragging.current) e.preventDefault();
        }}
      >
        <PlaylistForm
          playlist={Object.keys(data).length === 0 ? null : data}
          onClose={close}
          onDraggingChange={setDragging}
        />
      </DialogContent>
    </Dialog>
  );
}

type OrderLoad =
  | { status: "idle" | "loading" | "failed" }
  | { status: "ready"; songIds: string[] };

/**
 * The song order of the playlist being edited, loaded fresh from the server
 * the first time the form shows it.
 */
function usePlaylistOrder(playlistId: string | undefined, shown: boolean) {
  const [load, setLoad] = useState<OrderLoad>({ status: "idle" });
  const [items, setItems] = useState<PlaylistReorderItem[]>([]);
  const request = useRef(0);

  const reload = useCallback(async () => {
    if (!playlistId) return;
    const current = ++request.current;
    setLoad({ status: "loading" });

    try {
      const playlist = await subsonic.playlists.getOne(playlistId);
      if (current !== request.current) return;
      if (!playlist) {
        setLoad({ status: "failed" });
        return;
      }
      const songs = playlist.entry ?? [];
      setItems(toReorderItems(songs));
      setLoad({ status: "ready", songIds: songs.map((song) => song.id) });
    } catch (err) {
      if (current !== request.current) return;
      console.warn(`[playlists] failed to load playlist ${playlistId}:`, err);
      setLoad({ status: "failed" });
    }
  }, [playlistId]);

  // Once loaded, the order stays for this form even if the layout changes.
  useEffect(() => {
    if (shown && load.status === "idle") reload();
  }, [shown, load.status, reload]);

  /** The song IDs in the order on screen when it differs from the loaded one. */
  function changedOrder() {
    if (load.status !== "ready") return null;
    const songIds = items.map((item) => item.song.id);
    const unchanged =
      songIds.length === load.songIds.length &&
      songIds.every((id, index) => id === load.songIds[index]);
    return unchanged ? null : songIds;
  }

  return { load, items, setItems, reload, changedOrder };
}

type PlaylistOrder = ReturnType<typeof usePlaylistOrder>;

interface PlaylistFormProps {
  /** The playlist to edit, null to create one. */
  playlist: PlaylistData | null;
  onClose: () => void;
  onDraggingChange: (dragging: boolean) => void;
}

/** Mounted each time the dialog opens, so every edit starts fresh. */
function PlaylistForm({
  playlist,
  onClose,
  onDraggingChange,
}: PlaylistFormProps) {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  // The playlist this form opened for; it stays while the dialog closes.
  const [editing] = useState(playlist);
  const isCreation = editing === null;

  const form = useForm<PlaylistSchema>({
    resolver: zodResolver(playlistSchema),
    defaultValues: editing
      ? {
          name: editing.name ?? "",
          comment: editing.comment ?? "",
          isPublic: editing.public,
        }
      : defaultValues,
  });
  const { isSubmitting } = form.formState;

  // Edit opens only for editable playlists. The desktop playlist page puts
  // its songs in order by dragging its rows instead.
  const showOrder = editing !== null && isMobile && editing.songCount >= 2;
  const order = usePlaylistOrder(editing?.id, showOrder);

  // The fields as last saved, so a retry after a failed order skips them.
  const savedFields = useRef<PlaylistSchema | null>(null);
  const isOpen = useRef(true);

  useEffect(() => {
    isOpen.current = true;
    return () => {
      isOpen.current = false;
      onDraggingChange(false);
    };
  }, [onDraggingChange]);

  async function createPlaylist({ name, comment, isPublic }: PlaylistSchema) {
    try {
      const { settingsSaved } = await subsonic.playlists.createWithDetails({
        name,
        comment,
        isPublic: isPublic ? "true" : "false",
      });
      // The playlist exists even when its settings failed: retrying would
      // make a second one.
      invalidatePlaylistList();
      if (settingsSaved) {
        toast.success(t("playlist.form.create.toast.success"));
      } else {
        toast.error(t("playlist.form.edit.toast.error"));
      }
      return true;
    } catch (err) {
      console.warn("[playlists] failed to create a playlist:", err);
      toast.error(t("playlist.form.create.toast.error"));
      return false;
    }
  }

  async function saveFields(playlistId: string, values: PlaylistSchema) {
    if (savedFields.current && sameFields(values, savedFields.current)) {
      return true;
    }

    try {
      const playlist = await subsonic.playlists.update({
        playlistId,
        name: values.name,
        comment: values.comment,
        isPublic: values.isPublic ? "true" : "false",
      });
      showPlaylistChange(playlistId, playlist);
      savedFields.current = values;
      return true;
    } catch (err) {
      console.warn(`[playlists] failed to update playlist ${playlistId}:`, err);
      toast.error(t("playlist.form.edit.toast.error"));
      return false;
    }
  }

  async function saveOrder(playlistId: string) {
    const songIds = order.changedOrder();
    if (!songIds) return true;

    try {
      const playlist = await subsonic.playlists.reorder(playlistId, songIds);
      showPlaylistChange(playlistId, playlist);
      return true;
    } catch (err) {
      if (err instanceof PlaylistChangedError) {
        toast.error(t("playlist.form.changed"));
        showPlaylistChange(playlistId, null);
        if (isOpen.current) order.reload();
      } else {
        console.warn(
          `[playlists] failed to reorder playlist ${playlistId}:`,
          err,
        );
        toast.error(t("playlist.reorder.toast.error"));
      }
      return false;
    }
  }

  /** The fields first, then the order when it changed. */
  async function updatePlaylist(playlistId: string, values: PlaylistSchema) {
    if (!(await saveFields(playlistId, values))) return false;
    if (!(await saveOrder(playlistId))) return false;

    toast.success(t("playlist.form.edit.toast.success"));
    return true;
  }

  async function onSubmit(values: PlaylistSchema) {
    const done = editing
      ? await updatePlaylist(editing.id, values)
      : await createPlaylist(values);
    // The dialog may have been closed, and opened again, while it saved.
    if (done && isOpen.current) onClose();
  }

  return (
    <Form {...form}>
      <form
        onSubmit={form.handleSubmit(onSubmit)}
        className={cn(showOrder && "flex max-h-[calc(85dvh-3rem)] flex-col")}
      >
        <DialogHeader>
          <DialogTitle>
            {t(`playlist.form.${isCreation ? "create" : "edit"}.title`)}
          </DialogTitle>
        </DialogHeader>

        <div
          className={cn(
            "my-4",
            showOrder && "-mx-6 min-h-0 flex-1 overflow-y-auto px-6 py-1",
          )}
        >
          <div className="space-y-4">
            <FormField
              control={form.control}
              name="name"
              render={({ field }) => (
                <FormItem>
                  <FormLabel className="required">
                    {t("playlist.form.labels.name")}
                  </FormLabel>
                  <FormControl>
                    <Input {...field} id="playlist-name" />
                  </FormControl>
                  <FormMessage />
                </FormItem>
              )}
            />

            <FormField
              control={form.control}
              name="comment"
              render={({ field }) => (
                <FormItem>
                  <FormLabel>{t("playlist.form.labels.comment")}</FormLabel>
                  <FormControl>
                    <Textarea
                      {...field}
                      placeholder={t("playlist.form.labels.commentDescription")}
                      className="resize-none"
                    />
                  </FormControl>
                  <FormMessage />
                </FormItem>
              )}
            />

            <FormField
              control={form.control}
              name="isPublic"
              render={({ field }) => (
                <FormItem className="flex flex-row items-center justify-between rounded-lg border p-4 bg-accent/40">
                  <div>
                    <FormLabel>{t("playlist.form.labels.isPublic")}</FormLabel>
                    <FormDescription className="my-1">
                      {t("playlist.form.labels.isPublicDescription")}
                    </FormDescription>
                  </div>
                  <FormControl>
                    <Switch
                      id="playlist-is-public"
                      checked={field.value}
                      onCheckedChange={field.onChange}
                      className="ml-4"
                    />
                  </FormControl>
                </FormItem>
              )}
            />
          </div>

          {showOrder && (
            <PlaylistOrderSection
              order={order}
              disabled={isSubmitting}
              onDraggingChange={onDraggingChange}
            />
          )}
        </div>
        <DialogFooter>
          <Button type="submit" disabled={isSubmitting}>
            {isSubmitting && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
            {t(`playlist.form.${isCreation ? "create" : "edit"}.button`)}
          </Button>
        </DialogFooter>
      </form>
    </Form>
  );
}

interface PlaylistOrderSectionProps {
  order: PlaylistOrder;
  disabled: boolean;
  onDraggingChange: (dragging: boolean) => void;
}

/** The playlist's songs below the fields, dragged by their handles. */
function PlaylistOrderSection({
  order,
  disabled,
  onDraggingChange,
}: PlaylistOrderSectionProps) {
  const { t } = useTranslation();
  const isOnline = useIsOnline();
  const { load, items, setItems } = order;

  if (load.status === "ready" && items.length < 2) return null;

  return (
    <div className="mt-4 border-t pt-2">
      {load.status === "ready" ? (
        <div className="-mx-2">
          <PlaylistReorderList
            items={items}
            disabled={disabled}
            onChange={setItems}
            onDraggingChange={onDraggingChange}
          />
        </div>
      ) : load.status === "failed" ? (
        <p className="py-6 text-center text-sm text-muted-foreground">
          {t(isOnline ? "toast.server.error" : "offline.disconnected")}
        </p>
      ) : (
        <div className="flex h-24 items-center justify-center">
          <Loader2 className="h-6 w-6 animate-spin text-muted-foreground" />
        </div>
      )}
    </div>
  );
}

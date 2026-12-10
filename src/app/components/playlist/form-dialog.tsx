import { zodResolver } from "@hookform/resolvers/zod";
import { useEffect } from "react";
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
import {
  invalidatePlaylistList,
  showPlaylistChange,
} from "@/queries/playlists";
import { subsonic } from "@/service/subsonic";
import { usePlaylists } from "@/store/playlists.store";
import { PlaylistData } from "@/types/playlistsContext";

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

export function CreatePlaylistDialog() {
  const { t } = useTranslation();
  const { data, setData, playlistDialogState, setPlaylistDialogState } =
    usePlaylists();

  const isCreation = Object.keys(data).length === 0;

  const form = useForm<PlaylistSchema>({
    resolver: zodResolver(playlistSchema),
    defaultValues,
  });

  useEffect(() => {
    if (isCreation) {
      form.reset(defaultValues);
    } else {
      form.reset({
        name: data.name ?? "",
        comment: data.comment ?? "",
        isPublic: data.public,
      });
    }
  }, [data, form, isCreation]);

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

  async function updatePlaylist({ name, comment, isPublic }: PlaylistSchema) {
    const playlistId = data.id;
    try {
      const playlist = await subsonic.playlists.update({
        playlistId,
        name,
        comment,
        isPublic: isPublic ? "true" : "false",
      });
      showPlaylistChange(playlistId, playlist);
      toast.success(t("playlist.form.edit.toast.success"));
      return true;
    } catch (err) {
      console.warn(`[playlists] failed to update playlist ${playlistId}:`, err);
      toast.error(t("playlist.form.edit.toast.error"));
      return false;
    }
  }

  async function onSubmit(values: PlaylistSchema) {
    const done = isCreation
      ? await createPlaylist(values)
      : await updatePlaylist(values);
    if (!done) return;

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
      <DialogContent className="max-w-[500px]" aria-describedby={undefined}>
        <Form {...form}>
          <form onSubmit={form.handleSubmit(onSubmit)}>
            <DialogHeader>
              <DialogTitle>
                {t(`playlist.form.${isCreation ? "create" : "edit"}.title`)}
              </DialogTitle>
            </DialogHeader>

            <div className="my-4 space-y-4">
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
                        placeholder={t(
                          "playlist.form.labels.commentDescription",
                        )}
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
                      <FormLabel>
                        {t("playlist.form.labels.isPublic")}
                      </FormLabel>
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
            <DialogFooter>
              <Button type="submit">
                {t(`playlist.form.${isCreation ? "create" : "edit"}.button`)}
              </Button>
            </DialogFooter>
          </form>
        </Form>
      </DialogContent>
    </Dialog>
  );
}

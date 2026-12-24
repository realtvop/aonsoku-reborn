import {
  FileAudio,
  FileIcon,
  Folder,
  Loader2,
  MoreHorizontal,
  Pause,
  Pencil,
  Play,
  RefreshCw,
  SearchIcon,
} from "lucide-react";
import { FormEvent, Fragment, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { MetadataDialog } from "@/app/components/companion/metadata-dialog";
import {
  Breadcrumb,
  BreadcrumbItem,
  BreadcrumbList,
  BreadcrumbPage,
  BreadcrumbSeparator,
} from "@/app/components/ui/breadcrumb";
import { Button } from "@/app/components/ui/button";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { Input } from "@/app/components/ui/input";
import { CompanionSectionPage } from "@/app/pages/companion/shell";
import { companionErrorMessage } from "@/companion/errors";
import {
  playCompanionPreviews,
  useCompanionPreviewPlaying,
} from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import type {
  CompanionCapabilities,
  LibraryEntry,
  TrackMetadata,
} from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCompanionMutations,
  useLibraryFileMetadata,
  useLibraryListing,
} from "@/queries/companion";
import type { ISong } from "@/types/responses/song";
import dateTime from "@/utils/dateTime";

export default function CompanionFilesPage() {
  return (
    <CompanionSectionPage section="files">
      {(capabilities) => <Files capabilities={capabilities} />}
    </CompanionSectionPage>
  );
}

function formatSize(bytes: number | null) {
  if (bytes === null) return "";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

function Files({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  // The folder is page state, not URL state: this page lives in the
  // keep-alive cache and must not read the live location.
  const [path, setPath] = useState("");
  const [draft, setDraft] = useState("");
  const [query, setQuery] = useState("");
  const [editing, setEditing] = useState<string | null>(null);
  const [moving, setMoving] = useState<LibraryEntry | null>(null);
  const [deleting, setDeleting] = useState<LibraryEntry | null>(null);
  const listing = useLibraryListing(path, query);
  const { scanLibrary, deleteLibraryFile } = useCompanionMutations();
  const library = capabilities.modules.library;
  const readOnly = library.readOnly;
  const canEditTags = !readOnly && library.tagEditing !== false;
  const segments = path ? path.split("/") : [];
  const entries = listing.data?.entries;
  // The folder's audio files: Play queues all of them, named after it.
  const previews = useMemo(
    () =>
      new Map(
        (entries ?? [])
          .filter((entry) => entry.type === "file" && entry.isAudio)
          .map((entry) => [
            entry.path,
            companionPreviewSong({
              mediaPath: `/v1/library/files/stream?path=${encodeURIComponent(entry.path)}`,
              title: entry.name,
            }),
          ]),
      ),
    [entries],
  );

  function playPreview(song: ISong) {
    const songs = [...previews.values()];
    playCompanionPreviews(
      songs,
      songs.indexOf(song),
      segments[segments.length - 1] ?? t("companion.title"),
    );
  }

  function open(next: string) {
    setPath(next);
    setDraft("");
    setQuery("");
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setQuery(draft.trim());
  }

  async function scan() {
    try {
      const result = await scanLibrary.mutateAsync();
      toast.success(
        result.scanTriggered
          ? t("companion.files.scanStarted")
          : t("companion.runs.scanScheduled"),
      );
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  async function remove(entry: LibraryEntry) {
    setDeleting(null);
    try {
      await deleteLibraryFile.mutateAsync(entry.path);
      toast.success(t("companion.files.deleted"));
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-wrap items-center gap-2">
        <Breadcrumb className="min-w-0 flex-1">
          <BreadcrumbList>
            <BreadcrumbItem>
              {segments.length === 0 ? (
                <BreadcrumbPage>{t("companion.files.root")}</BreadcrumbPage>
              ) : (
                <button
                  type="button"
                  className="hover-supported:text-foreground"
                  onClick={() => open("")}
                >
                  {t("companion.files.root")}
                </button>
              )}
            </BreadcrumbItem>
            {segments.map((segment, index) => {
              const target = segments.slice(0, index + 1).join("/");
              const last = index === segments.length - 1;
              return (
                <Fragment key={target}>
                  <BreadcrumbSeparator />
                  <BreadcrumbItem className="min-w-0">
                    {last ? (
                      <BreadcrumbPage className="truncate" title={segment}>
                        {segment}
                      </BreadcrumbPage>
                    ) : (
                      <button
                        type="button"
                        className="truncate hover-supported:text-foreground"
                        title={segment}
                        onClick={() => open(target)}
                      >
                        {segment}
                      </button>
                    )}
                  </BreadcrumbItem>
                </Fragment>
              );
            })}
          </BreadcrumbList>
        </Breadcrumb>
        {!readOnly && capabilities.navidrome?.scanConfigured && (
          <Button
            size="sm"
            variant="outline"
            disabled={scanLibrary.isPending}
            onClick={scan}
          >
            <RefreshCw
              className={cn(
                "mr-1.5 size-3.5",
                scanLibrary.isPending && "animate-spin",
              )}
            />
            {t("companion.files.scan")}
          </Button>
        )}
      </div>

      <form onSubmit={submit} className="relative">
        <SearchIcon className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
        <Input
          value={draft}
          onChange={(event) => {
            setDraft(event.target.value);
            if (!event.target.value) setQuery("");
          }}
          placeholder={t("companion.files.search")}
          className="pl-9"
          autoCorrect="off"
          autoCapitalize="off"
          spellCheck={false}
        />
      </form>

      {readOnly && (
        <p className="text-xs text-muted-foreground">
          {t("companion.files.readOnly")}
        </p>
      )}

      {listing.isPending ? (
        <CompanionListSkeleton thumbnail="icon" />
      ) : listing.error ? (
        <p className="py-16 text-center text-sm text-destructive">
          {companionErrorMessage(listing.error, t)}
        </p>
      ) : listing.data.entries.length === 0 ? (
        <p className="py-16 text-center text-sm text-muted-foreground">
          {query
            ? t("companion.files.noMatches", { query })
            : t("companion.files.empty")}
        </p>
      ) : (
        <ul
          className={cn(
            "flex flex-col divide-y rounded-lg border",
            listing.isPlaceholderData && "opacity-60",
          )}
        >
          {listing.data.entries.map((entry) => (
            <EntryRow
              key={entry.path}
              entry={entry}
              preview={previews.get(entry.path)}
              onPreview={playPreview}
              showPath={Boolean(query)}
              readOnly={readOnly}
              canEditTags={canEditTags}
              onOpen={() => open(entry.path)}
              onEdit={() => setEditing(entry.path)}
              onMove={() => setMoving(entry)}
              onDelete={() => setDeleting(entry)}
            />
          ))}
        </ul>
      )}

      {editing && <TagEditor path={editing} onClose={() => setEditing(null)} />}
      <MoveDialog entry={moving} onClose={() => setMoving(null)} />
      <ConfirmationDialog
        open={deleting !== null}
        onOpenChange={(value) => !value && setDeleting(null)}
        title={t("companion.files.deleteTitle")}
        description={t("companion.files.deleteDescription", {
          name: deleting?.name ?? "",
        })}
        confirmLabel={t("companion.files.delete")}
        onConfirm={() => {
          if (deleting) remove(deleting);
        }}
      />
    </div>
  );
}

function EntryRow({
  entry,
  preview,
  onPreview,
  showPath,
  readOnly,
  canEditTags,
  onOpen,
  onEdit,
  onMove,
  onDelete,
}: {
  entry: LibraryEntry;
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  showPath: boolean;
  readOnly: boolean;
  canEditTags: boolean;
  onOpen: () => void;
  onEdit: () => void;
  onMove: () => void;
  onDelete: () => void;
}) {
  const { t } = useTranslation();
  const playing = useCompanionPreviewPlaying(preview?.id ?? "");
  const directory = entry.type === "directory";
  const Icon = directory ? Folder : entry.isAudio ? FileAudio : FileIcon;
  const details = [
    showPath ? entry.path : null,
    directory ? null : formatSize(entry.sizeBytes),
    dateTime(entry.modifiedAt).format("L"),
  ].filter(Boolean);

  const label = (
    <>
      <Icon
        className={cn(
          "size-5 shrink-0",
          directory ? "text-primary" : "text-muted-foreground",
        )}
      />
      <div className="min-w-0 flex-1 text-left">
        <p className="truncate text-sm" title={entry.name}>
          {entry.name}
        </p>
        <p className="truncate text-[11px] text-muted-foreground">
          {details.join(" · ")}
        </p>
      </div>
    </>
  );

  return (
    <li className="flex items-center gap-2 px-3 py-2">
      {directory ? (
        <button
          type="button"
          className="flex min-w-0 flex-1 items-center gap-3"
          onClick={onOpen}
        >
          {label}
        </button>
      ) : (
        <div className="flex min-w-0 flex-1 items-center gap-3">{label}</div>
      )}
      {preview && (
        <Button
          size="icon"
          variant="ghost"
          className="size-8 shrink-0 rounded-full"
          aria-label={t("companion.discover.preview")}
          onClick={() => onPreview(preview)}
        >
          {playing ? (
            <Pause className="size-4 fill-current" />
          ) : (
            <Play className="size-4 fill-current" />
          )}
        </Button>
      )}
      {entry.isAudio && canEditTags && (
        <Button
          size="icon"
          variant="ghost"
          className="size-8 shrink-0 rounded-full"
          aria-label={t("companion.runs.editMetadata")}
          title={t("companion.runs.editMetadata")}
          onClick={onEdit}
        >
          <Pencil className="size-4" />
        </Button>
      )}
      {!readOnly && (
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button
              size="icon"
              variant="ghost"
              className="size-8 shrink-0 rounded-full"
              aria-label={t("companion.files.rename")}
            >
              <MoreHorizontal className="size-4" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="end">
            <DropdownMenuItem onClick={onMove}>
              {t("companion.files.rename")}
            </DropdownMenuItem>
            <DropdownMenuItem className="text-destructive" onClick={onDelete}>
              {t("companion.files.delete")}
            </DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
      )}
    </li>
  );
}

/** Loads a file's tags, then edits them with the shared metadata dialog. */
function TagEditor({ path, onClose }: { path: string; onClose: () => void }) {
  const { t } = useTranslation();
  const file = useLibraryFileMetadata(path);
  const { updateLibraryFile } = useCompanionMutations();
  const name = path.split("/").pop() ?? path;
  const [initial, setInitial] = useState<TrackMetadata | null>(null);

  useEffect(() => {
    if (file.data && !initial) {
      setInitial({ ...file.data.tags, lyrics: file.data.lyrics });
    }
  }, [file.data, initial]);

  useEffect(() => {
    if (file.error) {
      toast.error(companionErrorMessage(file.error, t));
      onClose();
    }
  }, [file.error, onClose, t]);

  if (!initial || !file.data) {
    return (
      <Dialog open onOpenChange={(value) => !value && onClose()}>
        <DialogContent className="sm:max-w-sm">
          <DialogHeader>
            <DialogTitle className="truncate" title={name}>
              {name}
            </DialogTitle>
          </DialogHeader>
          <div className="flex justify-center py-8">
            <Loader2 className="size-6 animate-spin text-muted-foreground" />
          </div>
        </DialogContent>
      </Dialog>
    );
  }

  return (
    <MetadataDialog
      open
      onOpenChange={(value) => !value && onClose()}
      title={name}
      initial={initial}
      initialLrc={file.data.lrc}
      showLrc
      onSave={async ({ metadata, lrc }) => {
        const { lyrics, ...tags } = metadata;
        try {
          await updateLibraryFile.mutateAsync({
            path,
            tags,
            ...(lyrics !== undefined ? { lyrics } : {}),
            ...(lrc !== undefined ? { lrc } : {}),
          });
          toast.success(t("companion.metadata.saved"));
        } catch (error) {
          toast.error(companionErrorMessage(error, t));
          throw error;
        }
      }}
    />
  );
}

function MoveDialog({
  entry,
  onClose,
}: {
  entry: LibraryEntry | null;
  onClose: () => void;
}) {
  const { t } = useTranslation();
  const { moveLibraryFile } = useCompanionMutations();
  const [target, setTarget] = useState("");

  useEffect(() => {
    if (entry) setTarget(entry.path);
  }, [entry]);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!entry) return;
    const to = target.trim().replace(/^\/+|\/+$/g, "");
    if (!to || to === entry.path) return onClose();
    try {
      await moveLibraryFile.mutateAsync({ from: entry.path, to });
      toast.success(t("companion.files.moved"));
      onClose();
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  return (
    <Dialog open={entry !== null} onOpenChange={(value) => !value && onClose()}>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>{t("companion.files.rename")}</DialogTitle>
        </DialogHeader>
        <form onSubmit={submit} className="flex flex-col gap-4">
          <label className="flex flex-col gap-1.5 text-sm">
            {t("companion.files.newPath")}
            <Input
              value={target}
              onChange={(event) => setTarget(event.target.value)}
              autoCorrect="off"
              autoCapitalize="off"
              spellCheck={false}
            />
          </label>
          <DialogFooter>
            <Button type="submit" disabled={moveLibraryFile.isPending}>
              {moveLibraryFile.isPending && (
                <Loader2 className="mr-2 size-4 animate-spin" />
              )}
              {t("companion.files.move")}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

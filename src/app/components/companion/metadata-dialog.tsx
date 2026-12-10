import { Loader2 } from "lucide-react";
import { FormEvent, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import { Input } from "@/app/components/ui/input";
import { Label } from "@/app/components/ui/label";
import { Textarea } from "@/app/components/ui/textarea";
import type { TrackMetadata } from "@/companion/types";

const TEXT_FIELDS = [
  "title",
  "artist",
  "album",
  "albumArtist",
  "genre",
] as const;
const NUMBER_FIELDS = ["trackNumber", "discNumber", "year"] as const;

export interface MetadataDialogValues {
  metadata: TrackMetadata;
  lrc?: string | null;
}

interface MetadataDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  initial: TrackMetadata;
  /** Shows the `.lrc` sidecar field (library files only). */
  initialLrc?: string | null;
  showLrc?: boolean;
  onSave: (values: MetadataDialogValues) => Promise<unknown>;
}

type Draft = Record<string, string>;

function toDraft(metadata: TrackMetadata, lrc?: string | null): Draft {
  const draft: Draft = {};
  for (const key of [...TEXT_FIELDS, ...NUMBER_FIELDS, "lyrics"] as const) {
    const value = metadata[key];
    draft[key] = value === null || value === undefined ? "" : String(value);
  }
  draft.lrc = lrc ?? "";
  return draft;
}

/** Tag editor shared by staged artifacts and library files. */
export function MetadataDialog({
  open,
  onOpenChange,
  title,
  initial,
  initialLrc,
  showLrc,
  onSave,
}: MetadataDialogProps) {
  const { t } = useTranslation();
  const [draft, setDraft] = useState<Draft>(() => toDraft(initial, initialLrc));
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    if (open) setDraft(toDraft(initial, initialLrc));
  }, [open, initial, initialLrc]);

  const set = (key: string) => (value: string) =>
    setDraft((current) => ({ ...current, [key]: value }));

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const original = toDraft(initial, initialLrc);
    const metadata: { -readonly [K in keyof TrackMetadata]: TrackMetadata[K] } =
      {};
    for (const key of TEXT_FIELDS) {
      if (draft[key] !== original[key])
        metadata[key] = draft[key].trim() || null;
    }
    for (const key of NUMBER_FIELDS) {
      if (draft[key] !== original[key]) {
        const parsed = Number.parseInt(draft[key], 10);
        metadata[key] = Number.isFinite(parsed) ? parsed : null;
      }
    }
    if (draft.lyrics !== original.lyrics)
      metadata.lyrics = draft.lyrics || null;
    const values: MetadataDialogValues = { metadata };
    if (showLrc && draft.lrc !== original.lrc) values.lrc = draft.lrc || null;
    setSaving(true);
    try {
      await onSave(values);
      onOpenChange(false);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90dvh] overflow-y-auto sm:max-w-xl">
        <DialogHeader>
          <DialogTitle className="truncate" title={title}>
            {title}
          </DialogTitle>
        </DialogHeader>
        <form onSubmit={handleSubmit} className="flex flex-col gap-3">
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            {TEXT_FIELDS.map((key) => (
              <div key={key} className="flex flex-col gap-1.5">
                <Label htmlFor={`companion-meta-${key}`}>
                  {t(`companion.metadata.${key}`)}
                </Label>
                <Input
                  id={`companion-meta-${key}`}
                  value={draft[key]}
                  onChange={(event) => set(key)(event.target.value)}
                />
              </div>
            ))}
            <div className="grid grid-cols-3 gap-2">
              {NUMBER_FIELDS.map((key) => (
                <div key={key} className="flex flex-col gap-1.5">
                  <Label htmlFor={`companion-meta-${key}`}>
                    {t(`companion.metadata.${key}`)}
                  </Label>
                  <Input
                    id={`companion-meta-${key}`}
                    inputMode="numeric"
                    value={draft[key]}
                    onChange={(event) =>
                      set(key)(event.target.value.replace(/[^\d]/g, ""))
                    }
                  />
                </div>
              ))}
            </div>
          </div>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="companion-meta-lyrics">
              {t("companion.metadata.lyrics")}
            </Label>
            <Textarea
              id="companion-meta-lyrics"
              rows={5}
              className="font-mono text-xs"
              value={draft.lyrics}
              onChange={(event) => set("lyrics")(event.target.value)}
            />
          </div>
          {showLrc && (
            <div className="flex flex-col gap-1.5">
              <Label htmlFor="companion-meta-lrc">
                {t("companion.metadata.lrc")}
              </Label>
              <Textarea
                id="companion-meta-lrc"
                rows={5}
                className="font-mono text-xs"
                value={draft.lrc}
                onChange={(event) => set("lrc")(event.target.value)}
              />
            </div>
          )}
          <DialogFooter>
            <Button type="submit" disabled={saving}>
              {saving && <Loader2 className="mr-2 size-4 animate-spin" />}
              {t("companion.metadata.save")}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

import {
  acquisitionRequest,
  type CompanionAddState,
  companionAddState,
  companionPreviewItem,
  companionPreviewPath,
} from "@aonsoku/core/companion-shared";
import { Check, CirclePlus, Plus, RotateCw, TriangleAlert } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { toast } from "react-toastify";
import { MenuItemFactory } from "@/app/components/options/menu-item-factory";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import {
  acquire,
  cancelAcquisition,
  retryAcquisition,
} from "@/companion/acquisitions";
import { companionErrorMessage } from "@/companion/errors";
import type { DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCanAcquire, useCompanionAcquisition } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import type { ISong } from "@/types/responses/song";

export type AddItem = Pick<
  DiscoveryResult,
  | "provider"
  | "externalId"
  | "type"
  | "title"
  | "artist"
  | "album"
  | "durationSec"
  | "inLibrary"
  | "librarySongId"
>;

const LABELS: Record<CompanionAddState["kind"], string> = {
  add: "companion.add.add",
  working: "companion.add.working",
  ready: "companion.discover.inLibrary",
  attention: "companion.add.attention",
  failed: "companion.add.retry",
};

/** An item's state and what a press does in it. */
function useAddToLibrary(item: AddItem, onLeave?: () => void) {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const acquisition = useCompanionAcquisition(item);
  const [pending, setPending] = useState(false);
  const state = companionAddState(item, acquisition);

  async function run(task: () => Promise<unknown>) {
    setPending(true);
    try {
      await task();
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    } finally {
      setPending(false);
    }
  }

  function press() {
    if (pending) return;
    if (state.kind === "add") {
      const request = acquisitionRequest(item);
      if (request) run(() => acquire(request));
    } else if (state.kind === "failed" && acquisition) {
      run(() => retryAcquisition(acquisition.id));
    } else if (state.kind === "attention" && state.runId) {
      onLeave?.();
      navigate(ROUTES.COMPANION.RUN.PAGE(state.runId));
    }
  }

  function cancel() {
    if (acquisition) run(() => cancelAcquisition(acquisition.id));
  }

  // The ring shows from the press on, not from the server's answer.
  const shown: CompanionAddState = pending
    ? { kind: "working", progress: null }
    : state;
  const label = t(LABELS[shown.kind]);
  return {
    state: shown,
    label:
      shown.kind === "failed" && shown.message
        ? `${label} (${shown.message})`
        : label,
    press,
    cancel,
  };
}

const RADIUS = 7;
const LENGTH = 2 * Math.PI * RADIUS;

function ProgressRing({ progress }: { progress: number | null }) {
  // Without a number, and near its ends, it turns so that it looks alive.
  const known = progress !== null && progress > 5 && progress < 100;
  return (
    <svg
      viewBox="0 0 18 18"
      aria-hidden="true"
      className={cn("size-[18px] -rotate-90", !known && "animate-spin")}
      fill="none"
      strokeWidth={2}
    >
      <circle cx={9} cy={9} r={RADIUS} className="stroke-current opacity-20" />
      <circle
        cx={9}
        cy={9}
        r={RADIUS}
        strokeLinecap="round"
        className="stroke-primary transition-[stroke-dashoffset] duration-500"
        strokeDasharray={LENGTH}
        strokeDashoffset={LENGTH * (1 - (known ? progress / 100 : 0.25))}
      />
    </svg>
  );
}

function StateIcon({ state }: { state: CompanionAddState }) {
  switch (state.kind) {
    case "add":
      return <Plus className="size-[18px]" />;
    case "working":
      return <ProgressRing progress={state.progress} />;
    case "ready":
      return (
        <Check className="size-[18px] text-emerald-600 dark:text-emerald-400" />
      );
    case "attention":
      return <TriangleAlert className="size-[18px] text-amber-500" />;
    case "failed":
      return <RotateCw className="size-4 text-destructive" />;
  }
}

/**
 * Adds a source's item to the library with one press, and shows how far it
 * is. Place it only where `useCanAcquire` is true. With `labeled` it is a
 * full button, for a page's header.
 */
export function AddToLibraryButton({
  item,
  labeled = false,
  onLeave,
  className,
}: {
  item: AddItem;
  labeled?: boolean;
  /** Runs before it opens the run that needs a review. */
  onLeave?: () => void;
  className?: string;
}) {
  const { t } = useTranslation();
  const { state, label, press, cancel } = useAddToLibrary(item, onLeave);
  const button = (
    <Button
      type="button"
      size={labeled ? "default" : "icon"}
      variant={labeled ? "outline" : "ghost"}
      className={cn(
        labeled ? "gap-2" : "size-9 shrink-0 rounded-full",
        state.kind === "ready" && "cursor-default",
        className,
      )}
      onClick={(event) => {
        // The rows it sits in have their own press.
        event.preventDefault();
        event.stopPropagation();
        press();
      }}
      aria-label={label}
      title={label}
    >
      <StateIcon state={state} />
      {labeled && <span>{t(LABELS[state.kind])}</span>}
    </Button>
  );
  if (state.kind !== "working") return button;
  return (
    <DropdownMenu>
      <DropdownMenuTrigger
        asChild
        onClick={(event) => event.stopPropagation()}
        onKeyDown={(event) => event.stopPropagation()}
      >
        <Button
          type="button"
          size={labeled ? "default" : "icon"}
          variant={labeled ? "outline" : "ghost"}
          className={cn(
            labeled ? "gap-2" : "size-9 shrink-0 rounded-full",
            className,
          )}
          aria-label={label}
          title={label}
        >
          <StateIcon state={state} />
          {labeled && <span>{label}</span>}
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end">
        <DropdownMenuItem
          onClick={(event) => {
            event.stopPropagation();
            cancel();
          }}
        >
          {t("companion.add.cancel")}
        </DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

/** What a preview of a source's song adds; null for any other song. */
export function previewAddItem(song: ISong): AddItem | null {
  const item = companionPreviewItem(companionPreviewPath(song.id));
  if (!item) return null;
  return {
    ...item,
    type: "track",
    title: song.title,
    artist: song.artist || null,
    album: song.album || null,
    durationSec: song.duration || null,
    inLibrary: false,
  };
}

/** "Add to library" in the player's menu, for a preview of a source's song. */
export function AddPreviewMenuItem({ song }: { song: ISong }) {
  const available = useCanAcquire();
  const item = previewAddItem(song);
  if (!available || !item) return null;
  return <AddToLibraryMenuItem item={item} />;
}

export function AddToLibraryMenuItem({
  item,
  variant = "dropdown",
}: {
  item: AddItem;
  variant?: "context" | "dropdown";
}) {
  const { state, label, press } = useAddToLibrary(item);
  return (
    <MenuItemFactory
      variant={variant}
      disabled={state.kind === "working" || state.kind === "ready"}
      onClick={(event) => {
        event.stopPropagation();
        press();
      }}
      icon={
        state.kind === "add" ? (
          <CirclePlus className="mr-2 size-4" />
        ) : (
          <span className="mr-2 flex size-4 items-center justify-center">
            <StateIcon state={state} />
          </span>
        )
      }
      label={label}
    />
  );
}

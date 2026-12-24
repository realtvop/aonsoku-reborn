import {
  type CompanionAddState,
  companionAddState,
} from "@aonsoku/core/companion-shared";
import {
  Check,
  CirclePlus,
  Plus,
  RotateCw,
  SlidersHorizontal,
  TriangleAlert,
} from "lucide-react";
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
  type AddItem,
  cancelAcquisition,
  pressAdd,
  previewAddItem,
} from "@/companion/acquisitions";
import { companionErrorMessage } from "@/companion/errors";
import { cn } from "@/lib/utils";
import {
  useCanAcquire,
  useCompanionAcquisition,
  useCompanionCapabilities,
} from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { openCompanionDownload } from "@/store/companion-download.store";
import type { ISong } from "@/types/responses/song";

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
  const available = useCanAcquire();
  const state = companionAddState(item, acquisition);

  async function run(task: Promise<unknown>) {
    setPending(true);
    try {
      await task;
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    } finally {
      setPending(false);
    }
  }

  function press() {
    if (pending) return;
    run(
      pressAdd(item, state, (runId) => {
        onLeave?.();
        navigate(ROUTES.COMPANION.RUN.PAGE(runId));
      }),
    );
  }

  function cancel() {
    if (acquisition) run(cancelAcquisition(acquisition.id));
  }

  // The ring shows from the press on, not from the server's answer.
  const shown: CompanionAddState = pending
    ? { kind: "working", progress: null }
    : state;
  const label = t(LABELS[shown.kind]);
  return {
    state: shown,
    /** The server cannot add: a press says why. */
    dimmed: !available && shown.kind === "add",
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

function ProgressRing({
  progress,
  className,
}: {
  progress: number | null;
  className?: string;
}) {
  // Without a number, and near its ends, it turns so that it looks alive.
  const known = progress !== null && progress > 5 && progress < 100;
  return (
    <svg
      viewBox="0 0 18 18"
      aria-hidden="true"
      className={cn(
        "size-[18px] -rotate-90",
        !known && "animate-spin",
        className,
      )}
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

export function AddStateIcon({
  state,
  className,
}: {
  state: CompanionAddState;
  className?: string;
}) {
  switch (state.kind) {
    case "add":
      return <Plus className={cn("size-[18px]", className)} />;
    case "working":
      return <ProgressRing progress={state.progress} className={className} />;
    case "ready":
      return (
        <Check
          className={cn(
            "size-[18px] text-emerald-600 dark:text-emerald-400",
            className,
          )}
        />
      );
    case "attention":
      return (
        <TriangleAlert
          className={cn("size-[18px] text-amber-500", className)}
        />
      );
    case "failed":
      return <RotateCw className={cn("size-4 text-destructive", className)} />;
  }
}

/**
 * Adds a source's item to the library with one press, and shows how far it
 * is. Where the server cannot add, it is dimmed and says why. With `labeled`
 * it is a full button, for a page's header.
 */
export function AddToLibraryButton({
  item,
  labeled = false,
  onLeave,
  className,
  iconClassName,
}: {
  item: AddItem;
  labeled?: boolean;
  /** Runs before it opens the run that needs a review. */
  onLeave?: () => void;
  className?: string;
  iconClassName?: string;
}) {
  const { t } = useTranslation();
  const { state, dimmed, label, press, cancel } = useAddToLibrary(
    item,
    onLeave,
  );
  const icon = (
    <AddStateIcon
      state={state}
      className={cn(iconClassName, dimmed && "opacity-50")}
    />
  );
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
      {icon}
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
          {icon}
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

/** Add to library's form, for another workflow or format. */
export function AddOptionsMenuItem({
  onSelect,
  variant = "dropdown",
}: {
  onSelect: () => void;
  variant?: "context" | "dropdown";
}) {
  const { t } = useTranslation();
  return (
    <MenuItemFactory
      variant={variant}
      icon={<SlidersHorizontal className="mr-2 size-4" />}
      label={t("companion.add.options")}
      onClick={(event) => {
        event.stopPropagation();
        onSelect();
      }}
    />
  );
}

/** How the menu of a source's song gets it into the library. */
export function AddPreviewMenuItems({
  song,
  variant = "dropdown",
}: {
  song: ISong;
  variant?: "context" | "dropdown";
}) {
  const { data: capabilities } = useCompanionCapabilities();
  const item = previewAddItem(song);
  if (!item) return null;
  return (
    <>
      <AddToLibraryMenuItem item={item} variant={variant} />
      {capabilities?.modules.workflow.enabled && (
        <AddOptionsMenuItem
          variant={variant}
          onSelect={() =>
            openCompanionDownload({
              provider: item.provider,
              externalId: item.externalId,
              type: item.type,
              recommendedWorkflowId: capabilities.providers.find(
                ({ id }) => id === item.provider,
              )?.recommendedWorkflowId,
            })
          }
        />
      )}
    </>
  );
}

export function AddToLibraryMenuItem({
  item,
  variant = "dropdown",
}: {
  item: AddItem;
  variant?: "context" | "dropdown";
}) {
  const { state, dimmed, label, press } = useAddToLibrary(item);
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
          <CirclePlus className={cn("mr-2 size-4", dimmed && "opacity-50")} />
        ) : (
          <span className="mr-2 flex size-4 items-center justify-center">
            <AddStateIcon state={state} />
          </span>
        )
      }
      label={label}
    />
  );
}

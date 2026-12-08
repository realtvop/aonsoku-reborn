import {
  CheckCircle2,
  Circle,
  CircleSlash,
  Loader2,
  MinusCircle,
  XCircle,
} from "lucide-react";
import { useTranslation } from "react-i18next";
import { Badge } from "@/app/components/ui/badge";
import type { RunStatus, StepStatus } from "@/companion/types";
import { cn } from "@/lib/utils";

const VARIANTS: Record<
  RunStatus,
  "default" | "secondary" | "destructive" | "outline"
> = {
  queued: "outline",
  waiting_service: "secondary",
  running: "secondary",
  awaiting_review: "default",
  importing: "secondary",
  completed: "outline",
  failed: "destructive",
  cancelled: "outline",
  expired: "outline",
};

export function RunStatusBadge({ status }: { status: RunStatus }) {
  const { t } = useTranslation();
  const busy =
    status === "running" ||
    status === "importing" ||
    status === "waiting_service";
  return (
    <Badge variant={VARIANTS[status]} className="gap-1 whitespace-nowrap">
      {busy && <Loader2 className="size-3 animate-spin" />}
      {t(`companion.runs.status.${status}`)}
    </Badge>
  );
}

export function StepStatusIcon({ status }: { status: StepStatus }) {
  const className = "size-4 shrink-0";
  switch (status) {
    case "running":
      return <Loader2 className={cn(className, "animate-spin text-primary")} />;
    case "succeeded":
      return <CheckCircle2 className={cn(className, "text-emerald-500")} />;
    case "failed":
      return <XCircle className={cn(className, "text-destructive")} />;
    case "skipped":
      return <MinusCircle className={cn(className, "text-muted-foreground")} />;
    case "cancelled":
      return <CircleSlash className={cn(className, "text-muted-foreground")} />;
    default:
      return <Circle className={cn(className, "text-muted-foreground")} />;
  }
}

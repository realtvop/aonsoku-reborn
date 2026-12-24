import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

/** A choice in a row of them, such as what to search or where. */
export function Chip({
  active,
  disabled,
  onClick,
  children,
}: {
  active: boolean;
  disabled?: boolean;
  onClick: () => void;
  children: ReactNode;
}) {
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={onClick}
      className={cn(
        "rounded-full border px-3 py-1 text-xs font-medium transition-colors disabled:opacity-40",
        active
          ? "border-primary bg-primary text-primary-foreground"
          : "bg-background hover-supported:bg-accent",
      )}
    >
      {children}
    </button>
  );
}

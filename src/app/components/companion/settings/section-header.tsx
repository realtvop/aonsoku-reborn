import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

/** The title of a Settings page, with what it is for and its controls. */
export function SectionHeader({
  title,
  description,
  children,
  className,
}: {
  title: ReactNode;
  description?: ReactNode;
  /** Controls beside the title, such as a switch. */
  children?: ReactNode;
  className?: string;
}) {
  return (
    <div className={cn("mb-6 flex items-start gap-4", className)}>
      <div className="flex min-w-0 flex-1 flex-col gap-1">
        <h2 className="text-lg font-semibold tracking-tight">{title}</h2>
        {description && (
          <div className="text-sm text-muted-foreground">{description}</div>
        )}
      </div>
      {children}
    </div>
  );
}

/** A group inside a page, like the server settings' groups. */
export function SectionGroupTitle({ children }: { children: ReactNode }) {
  return (
    <h3 className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
      {children}
    </h3>
  );
}

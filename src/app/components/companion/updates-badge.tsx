import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { useCompanionPluginUpdateCount } from "@/queries/companion";

/**
 * The number of plugin updates the Companion Server found, shown on the
 * entries that open its settings. Nothing shows without updates. Screen
 * readers hear what the number means, not the bare number.
 */
export function CompanionUpdatesBadge({ className }: { className?: string }) {
  const { t } = useTranslation();
  const count = useCompanionPluginUpdateCount();
  if (count === 0) return null;
  const label = t("companion.plugins.updatesFound", { count });
  return (
    <span
      className={cn(
        "flex h-5 min-w-5 items-center justify-center rounded-full bg-primary px-1 text-[10px] font-semibold text-primary-foreground",
        className,
      )}
      title={label}
    >
      <span aria-hidden="true">{count}</span>
      <span className="sr-only">{label}</span>
    </span>
  );
}

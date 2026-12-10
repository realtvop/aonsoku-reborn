import { canUpdatePlugin } from "@aonsoku/core/companion-shared";
import { CircleArrowUp } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Badge } from "@/app/components/ui/badge";
import type { CompanionPlugin } from "@/companion/types";
import { cn } from "@/lib/utils";

export function pluginStatusVariant(status: CompanionPlugin["status"]) {
  if (status === "healthy") return "default" as const;
  if (status === "unavailable") return "destructive" as const;
  return "secondary" as const;
}

/** What a plugin's dot says: its health while on, "Off" otherwise. */
function pluginStatusLabelKey(plugin: CompanionPlugin) {
  if (!plugin.enabled) return "companion.status.disabled";
  return plugin.status
    ? `companion.status.${plugin.status}`
    : "companion.status.enabled";
}

/** A plugin's state as a coloured dot, for lists and the navigation. */
export function PluginStatusDot({
  plugin,
  className,
}: {
  plugin: CompanionPlugin;
  className?: string;
}) {
  const { t } = useTranslation();
  const label = t(pluginStatusLabelKey(plugin));
  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      className={cn(
        "inline-block size-2 shrink-0 rounded-full",
        !plugin.enabled
          ? "border border-muted-foreground/60"
          : plugin.status === "healthy"
            ? "bg-emerald-500"
            : plugin.status === "degraded"
              ? "bg-amber-500"
              : plugin.status === "unavailable"
                ? "bg-destructive"
                : "bg-muted-foreground/60",
        className,
      )}
    />
  );
}

/** Marks a plugin with an update it can install. */
export function PluginUpdateMark({
  plugin,
  className,
}: {
  plugin: CompanionPlugin;
  className?: string;
}) {
  const { t } = useTranslation();
  if (!plugin.update || !canUpdatePlugin(plugin)) return null;
  const label = t("companion.plugins.updateTo", {
    version: plugin.update.latest,
  });
  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      className={cn("flex shrink-0 text-primary", className)}
    >
      <CircleArrowUp className="size-4" aria-hidden="true" />
    </span>
  );
}

/** Where a plugin came from; a GitHub one links to its repository. */
export function PluginSourceBadge({
  plugin,
  linked = true,
}: {
  plugin: CompanionPlugin;
  /** False inside another control, where a link can't nest. */
  linked?: boolean;
}) {
  const { t } = useTranslation();
  const badge = (label: string) => (
    <Badge
      variant="outline"
      className="max-w-full truncate px-1.5 py-0 text-[10px]"
      title={plugin.repository ?? undefined}
    >
      {label}
    </Badge>
  );
  if (plugin.source === "github" && plugin.repository) {
    const label = `GitHub · ${plugin.repository}`;
    if (!linked) return badge(label);
    return (
      <a
        href={`https://github.com/${plugin.repository}`}
        target="_blank"
        rel="noreferrer"
        className="min-w-0"
      >
        {badge(label)}
      </a>
    );
  }
  return badge(t(`companion.plugins.source.${plugin.source}`));
}

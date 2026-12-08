import { useTranslation } from "react-i18next";
import Markdown from "react-markdown";
import remarkGfm from "remark-gfm";
import { cn } from "@/lib/utils";

/**
 * A GitHub release's notes. Markdown renders without raw HTML; links open
 * outside the app.
 */
export function ReleaseNotes({
  notes,
  className,
}: {
  notes: string | null;
  className?: string;
}) {
  const { t } = useTranslation();
  if (!notes?.trim()) {
    return (
      <p className={cn("text-xs text-muted-foreground", className)}>
        {t("companion.plugins.noNotes")}
      </p>
    );
  }
  return (
    <Markdown
      className={cn(
        "space-y-2 break-words text-xs leading-relaxed",
        "[&_h1]:font-semibold [&_h2]:font-semibold [&_h3]:font-medium",
        "[&_ol]:list-decimal [&_ol]:pl-4 [&_ul]:list-disc [&_ul]:pl-4",
        "[&_a]:underline [&_code]:rounded [&_code]:bg-muted [&_code]:px-1",
        className,
      )}
      remarkPlugins={[remarkGfm]}
      components={{
        a: ({ node: _node, ...props }) => (
          <a {...props} target="_blank" rel="noreferrer" />
        ),
        img: () => null,
      }}
    >
      {notes}
    </Markdown>
  );
}

/** "Mar 3, 2026", or null when there is no date. */
export function releaseDate(iso: string | null) {
  if (!iso) return null;
  const date = new Date(iso);
  return Number.isNaN(date.getTime())
    ? null
    : date.toLocaleDateString(undefined, {
        year: "numeric",
        month: "short",
        day: "numeric",
      });
}

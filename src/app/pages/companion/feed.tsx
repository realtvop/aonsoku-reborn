import { ChevronLeft, Loader2 } from "lucide-react";
import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate, useParams } from "react-router-dom";
import { SectionView } from "@/app/components/companion/explore";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Button } from "@/app/components/ui/button";
import { CompanionShell } from "@/app/pages/companion/shell";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { useCompanionFeed } from "@/queries/companion";

/** A section's See all: its feed page by page, sections merged by id. */
export default function CompanionFeedPage() {
  return (
    <CompanionShell tab="discover">
      {(capabilities) => <Feed capabilities={capabilities} />}
    </CompanionShell>
  );
}

export function BackButton() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  return (
    <Button
      variant="ghost"
      size="sm"
      className="-ml-2 w-fit gap-1 text-muted-foreground"
      onClick={() => navigate(-1)}
    >
      <ChevronLeft className="size-4" />
      {t("companion.explore.back")}
    </Button>
  );
}

function Feed({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  const { provider = "", feed = "", cursor = "" } = useParams();
  const more = useMemo(
    () => ({ provider, feed, cursor }),
    [provider, feed, cursor],
  );
  const query = useCompanionFeed(more);
  const [download, setDownload] = useState<DiscoveryResult | null>(null);

  const sections = useMemo(() => {
    const merged = new Map<
      string,
      NonNullable<typeof query.data>["pages"][number]["sections"][number]
    >();
    for (const page of query.data?.pages ?? []) {
      for (const section of page.sections) {
        const known = merged.get(section.id);
        merged.set(
          section.id,
          known
            ? { ...known, items: [...known.items, ...section.items] }
            : section,
        );
      }
    }
    return [...merged.values()];
  }, [query.data]);

  const title =
    sections.length === 1
      ? sections[0].title
      : (query.data?.pages[0]?.title ??
        t(`companion.explore.feeds.${feed}`, { defaultValue: feed }));

  return (
    <div className="flex flex-col gap-4">
      <BackButton />
      {query.error ? (
        <p className="py-16 text-center text-sm text-destructive">
          {companionErrorMessage(query.error, t)}
        </p>
      ) : query.isPending ? (
        <CompanionListSkeleton thumbnail="artwork" />
      ) : (
        <>
          <h1 className="text-2xl font-bold">{title}</h1>
          {sections.every((section) => section.items.length === 0) && (
            <p className="py-16 text-center text-sm text-muted-foreground">
              {t("companion.explore.nothing")}
            </p>
          )}
          {sections.map((section) => (
            <SectionView
              key={section.id}
              section={{ ...section, more: null }}
              capabilities={capabilities}
              onDownload={setDownload}
              showTitle={sections.length > 1}
            />
          ))}
          {query.hasNextPage && (
            <Button
              variant="outline"
              className="self-center"
              disabled={query.isFetchingNextPage}
              onClick={() => query.fetchNextPage()}
            >
              {query.isFetchingNextPage && (
                <Loader2 className="mr-2 size-4 animate-spin" />
              )}
              {t("companion.explore.loadMore")}
            </Button>
          )}
        </>
      )}
      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </div>
  );
}

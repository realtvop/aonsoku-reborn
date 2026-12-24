import { Loader2 } from "lucide-react";
import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useParams } from "react-router-dom";
import { SectionView } from "@/app/components/companion/explore";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Button } from "@/app/components/ui/button";
import { useCompanionGate } from "@/app/pages/companion/gate";
import { CompanionSubPage } from "@/app/pages/companion/shell";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { useCompanionFeed } from "@/queries/companion";

type Params = { provider: string; feed: string; cursor: string };

/** A section's See all: its feed page by page, sections merged by id. */
export default function CompanionFeedPage() {
  const { t } = useTranslation();
  const { capabilities, notice } = useCompanionGate("discover");
  const { provider = "", feed = "", cursor = "" } = useParams();
  if (!capabilities) {
    return (
      <CompanionSubPage title={t("companion.title")}>{notice}</CompanionSubPage>
    );
  }
  return (
    // The outlet keeps one page for the route; each feed starts afresh.
    <Feed
      key={JSON.stringify([provider, feed, cursor])}
      more={{ provider, feed, cursor }}
      capabilities={capabilities}
    />
  );
}

function Feed({
  more,
  capabilities,
}: {
  more: Params;
  capabilities: CompanionCapabilities;
}) {
  const { t } = useTranslation();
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
        merged.set(section.id, {
          ...section,
          ...known,
          items: [...(known?.items ?? []), ...section.items],
          more: null,
        });
      }
    }
    return [...merged.values()];
  }, [query.data]);

  const title =
    sections.length === 1
      ? sections[0].title
      : (query.data?.pages[0]?.title ??
        t(`companion.explore.feeds.${more.feed}`, { defaultValue: more.feed }));

  return (
    <CompanionSubPage title={query.data ? title : ""}>
      {query.error ? (
        <p className="py-16 text-center text-sm text-destructive">
          {companionErrorMessage(query.error, t)}
        </p>
      ) : query.isPending ? (
        <CompanionListSkeleton thumbnail="artwork" />
      ) : (
        <div className="flex flex-col gap-8">
          {sections.every((section) => section.items.length === 0) && (
            <p className="py-16 text-center text-sm text-muted-foreground">
              {t("companion.explore.nothing")}
            </p>
          )}
          {sections.map((section) => (
            <SectionView
              key={section.id}
              // All of it is here, so nothing scrolls sideways.
              section={
                section.layout === "shelf"
                  ? { ...section, layout: "grid" }
                  : section
              }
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
        </div>
      )}
      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </CompanionSubPage>
  );
}

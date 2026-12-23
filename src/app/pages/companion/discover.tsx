import { Loader2, SearchIcon } from "lucide-react";
import { FormEvent, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  ExploreLanding,
  ProviderErrors,
  ResultRow,
  resultKey,
  usePreviews,
} from "@/app/components/companion/explore";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Button } from "@/app/components/ui/button";
import { Input } from "@/app/components/ui/input";
import { CompanionShell } from "@/app/pages/companion/shell";
import { useDiscoverRequest } from "@/companion/discover-request";
import { companionErrorMessage } from "@/companion/errors";
import type {
  CompanionCapabilities,
  DiscoveryResult,
  DiscoveryType,
} from "@/companion/types";
import { cn } from "@/lib/utils";
import { useDiscoverySearch } from "@/queries/companion";

const TYPES: DiscoveryType[] = ["track", "album", "playlist"];

export default function CompanionDiscoverPage() {
  return (
    <CompanionShell tab="discover">
      {(capabilities) => <Discover capabilities={capabilities} />}
    </CompanionShell>
  );
}

function Discover({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  const [draft, setDraft] = useState("");
  const [query, setQuery] = useState("");
  const [type, setType] = useState<DiscoveryType>("track");
  const [providers, setProviders] = useState<string[]>([]);
  const [download, setDownload] = useState<DiscoveryResult | null>(null);
  const requested = useDiscoverRequest((state) => state.query);
  useEffect(() => {
    if (requested === null) return;
    useDiscoverRequest.setState({ query: null });
    setDraft(requested);
    setQuery(requested);
    setType("track");
    setProviders([]);
  }, [requested]);
  const searchable = capabilities.providers.filter((p) => p.supportsSearch);
  const params = useMemo(
    () => ({ query, providers, type }),
    [query, providers, type],
  );
  const search = useDiscoverySearch(params);
  const { previews, play: playPreview } = usePreviews(
    search.data?.results,
    query,
  );

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setQuery(draft.trim());
  }

  function change(value: string) {
    setDraft(value);
    // Clearing the field brings Explore back, from its cache.
    if (!value.trim()) setQuery("");
  }

  function toggleProvider(id: string) {
    setProviders((current) =>
      current.includes(id)
        ? current.filter((item) => item !== id)
        : [...current, id],
    );
  }

  return (
    <div className="flex flex-col gap-4">
      <form onSubmit={submit} className="flex gap-2">
        <div className="relative flex-1">
          <SearchIcon className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input
            value={draft}
            onChange={(event) => change(event.target.value)}
            type="search"
            placeholder={t("companion.discover.placeholder")}
            className="pl-9"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck={false}
          />
        </div>
        <Button type="submit" disabled={!draft.trim()}>
          {search.isFetching ? (
            <Loader2 className="size-4 animate-spin" />
          ) : (
            t("companion.discover.search")
          )}
        </Button>
      </form>

      {(query || draft.trim()) && (
        <div className="flex flex-wrap items-center gap-2">
          {TYPES.map((item) => (
            <Chip
              key={item}
              active={type === item}
              onClick={() => setType(item)}
            >
              {t(`companion.discover.type.${item}`)}
            </Chip>
          ))}
          {searchable.length > 1 && (
            <>
              <span className="mx-1 h-5 w-px bg-border" />
              <Chip
                active={providers.length === 0}
                onClick={() => setProviders([])}
              >
                {t("companion.discover.allProviders")}
              </Chip>
              {searchable.map((provider) => (
                <Chip
                  key={provider.id}
                  active={providers.includes(provider.id)}
                  disabled={provider.status === "unavailable"}
                  onClick={() => toggleProvider(provider.id)}
                >
                  {provider.name}
                </Chip>
              ))}
            </>
          )}
        </div>
      )}

      {query && search.data && (
        <ProviderErrors
          errors={search.data.providerErrors}
          capabilities={capabilities}
        />
      )}

      {!query ? (
        <ExploreLanding capabilities={capabilities} onDownload={setDownload} />
      ) : search.error ? (
        <p className="py-16 text-center text-sm text-destructive">
          {companionErrorMessage(search.error, t)}
        </p>
      ) : search.isPending ? (
        <CompanionListSkeleton thumbnail="artwork" />
      ) : search.data && search.data.results.length === 0 ? (
        <p className="py-16 text-center text-sm text-muted-foreground">
          {t("companion.discover.noResults")}
        </p>
      ) : (
        <ul
          className={cn(
            "flex flex-col divide-y rounded-lg border",
            search.isPlaceholderData && "opacity-60",
          )}
        >
          {search.data?.results.map((result) => (
            <ResultRow
              key={resultKey(result)}
              result={result}
              capabilities={capabilities}
              preview={previews.get(resultKey(result))}
              onPreview={playPreview}
              onDownload={setDownload}
            />
          ))}
        </ul>
      )}

      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </div>
  );
}

function Chip({
  active,
  disabled,
  onClick,
  children,
}: {
  active: boolean;
  disabled?: boolean;
  onClick: () => void;
  children: React.ReactNode;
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

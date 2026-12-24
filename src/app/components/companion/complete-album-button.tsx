import {
  acquisitionKey,
  isActiveAcquisition,
} from "@aonsoku/core/companion-shared";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { AddStateIcon } from "@/app/components/companion/add-button";
import { Button } from "@/app/components/ui/button";
import { addAll } from "@/companion/acquisitions";
import { canDownload } from "@/companion/results";
import type { DiscoveryResult } from "@/companion/types";
import {
  useCompanionAcquisitions,
  useCompanionCapabilities,
} from "@/queries/companion";

/** Adds the songs an album of the library lacks, and only those. */
export function CompleteAlbumButton({
  missing,
}: {
  missing: readonly DiscoveryResult[];
}) {
  const { t } = useTranslation();
  const { data: capabilities } = useCompanionCapabilities();
  const { data } = useCompanionAcquisitions();
  const [pending, setPending] = useState(false);
  const items = capabilities
    ? missing.filter((result) => canDownload(result, capabilities))
    : [];
  if (items.length === 0) return null;

  const active = new Set(
    data?.acquisitions
      .filter(({ state }) => isActiveAcquisition(state))
      .map(acquisitionKey),
  );
  const waiting = items.filter((item) => active.has(acquisitionKey(item)));
  // A song added alone leaves the button for the others.
  const working = pending || waiting.length === items.length;

  async function complete() {
    setPending(true);
    try {
      await addAll(items);
    } finally {
      setPending(false);
    }
  }

  return (
    <Button
      type="button"
      variant="outline"
      className="mx-2 h-11 gap-2 rounded-full px-5"
      disabled={working}
      onClick={complete}
    >
      <AddStateIcon
        state={working ? { kind: "working", progress: null } : { kind: "add" }}
      />
      <span>
        {working
          ? t("companion.add.working")
          : t("companion.library.complete", { count: items.length })}
      </span>
    </Button>
  );
}

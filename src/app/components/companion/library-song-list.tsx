import { type ComponentProps, useState } from "react";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { SourceSongList } from "@/app/components/companion/source-song-list";
import type { DiscoveryResult } from "@/companion/types";
import { useCompanionCapabilities } from "@/queries/companion";

/** Songs of the library and of a source together, on a page of the library. */
export function LibrarySongList(
  props: Omit<
    ComponentProps<typeof SourceSongList>,
    "capabilities" | "onDownload"
  >,
) {
  const { data: capabilities } = useCompanionCapabilities();
  const [download, setDownload] = useState<DiscoveryResult | null>(null);
  if (!capabilities) return null;
  return (
    <>
      <SourceSongList
        {...props}
        capabilities={capabilities}
        onDownload={setDownload}
      />
      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </>
  );
}

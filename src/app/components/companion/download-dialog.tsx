import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { useCompanionDownload } from "@/store/companion-download.store";

/** The download form of a song's menu, wherever that menu is. */
export function CompanionDownloadDialog() {
  const target = useCompanionDownload((state) => state.target);
  return (
    <RunTriggerDialog
      open={target !== null}
      onOpenChange={(open) =>
        !open && useCompanionDownload.setState({ target: null })
      }
      discoveryResult={target}
    />
  );
}

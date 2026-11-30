import { isDesktop } from "@/utils/desktop";
import { HapticFeedbackSettings } from "./haptic-feedback";
import { HistorySettings } from "./history";
import { PipSettings } from "./pip-settings";
import { ReplayGainConfig } from "./replay-gain";

export function Audio() {
  return (
    <div className="space-y-4">
      {!isDesktop() && <HapticFeedbackSettings />}
      <PipSettings />
      <ReplayGainConfig />
      <HistorySettings />
    </div>
  );
}

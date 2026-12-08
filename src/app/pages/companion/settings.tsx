import { CompanionSettings } from "@/app/components/companion/settings";
import { CompanionShell } from "@/app/pages/companion/shell";

/**
 * Discovery's Settings tab: the connection, the server's modules, services
 * and settings, and its plugins. Settings → Companion Server opens it, which
 * is how a device connects a first time.
 */
export default function CompanionSettingsPage() {
  return (
    <CompanionShell tab="settings">
      <div className="w-full max-w-3xl">
        <CompanionSettings />
      </div>
    </CompanionShell>
  );
}

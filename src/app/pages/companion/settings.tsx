import { CompanionSettings } from "@/app/components/companion/settings";
import { CompanionShell } from "@/app/pages/companion/shell";

/**
 * Discovery's Settings tab: the connection, the server's status, modules
 * and services, its settings, and its plugins, each on a page of its own.
 * Settings → Companion Server opens it, which is how a device connects a
 * first time.
 */
export default function CompanionSettingsPage() {
  return (
    <CompanionShell tab="settings">
      <CompanionSettings />
    </CompanionShell>
  );
}

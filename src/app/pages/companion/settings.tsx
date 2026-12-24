import { useTranslation } from "react-i18next";
import { CompanionSettings } from "@/app/components/companion/settings";
import { CompanionSubPage } from "@/app/pages/companion/shell";

/**
 * Discovery's settings: the connection, the server's status, modules and
 * services, its settings, and its plugins, each on a page of its own. Never
 * gated: this is where the connection is set up and fixed. Settings →
 * Companion Server opens it too, which is how a device connects a first
 * time.
 */
export default function CompanionSettingsPage() {
  const { t } = useTranslation();
  return (
    <CompanionSubPage title={t("companion.settings.title")}>
      <CompanionSettings />
    </CompanionSubPage>
  );
}

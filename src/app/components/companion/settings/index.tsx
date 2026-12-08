import { ChevronLeft, Loader2, Plug } from "lucide-react";
import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import {
  type CompanionSettingsAvailability,
  defaultSection,
  sectionAvailable,
  useCompanionSettingsAvailability,
} from "@/app/components/companion/settings/availability";
import { CompanionConnection } from "@/app/components/companion/settings/connection";
import { CompanionGeneral } from "@/app/components/companion/settings/general";
import {
  CompanionSettingsList,
  CompanionSettingsNavigation,
  sectionLabelKey,
} from "@/app/components/companion/settings/navigation";
import { CompanionPluginPage } from "@/app/components/companion/settings/plugin-page";
import { CompanionPlugins } from "@/app/components/companion/settings/plugins";
import { SectionHeader } from "@/app/components/companion/settings/section-header";
import { CompanionServerSettings } from "@/app/components/companion/settings/server-settings";
import { Button } from "@/app/components/ui/button";
import { useIsMobile } from "@/app/hooks/use-mobile";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionPlugin } from "@/companion/types";
import { useCompanionPlugins } from "@/queries/companion";
import {
  type CompanionSettingsSection,
  useCompanionSettingsStore,
} from "@/store/companion-settings.store";

/**
 * Discovery's Settings tab. Without a server it is only the connection
 * form. With one, it has pages: General (status, modules, providers,
 * services), Connection, Server settings, Plugins and a page per plugin.
 * From `md` up a navigation sits on the left; phones list the pages and
 * open one over the list. The page is kept in
 * `useCompanionSettingsStore`, not in the route, because `KeepAliveOutlet`
 * caches the tab by its route.
 */
export function CompanionSettings() {
  const availability = useCompanionSettingsAvailability();
  const isMobile = useIsMobile();
  const section = useCompanionSettingsStore((state) => state.section);
  const pluginId = useCompanionSettingsStore((state) => state.pluginId);
  const open = useCompanionSettingsStore((state) => state.open);
  // The navigation's plugin entries. Without a working connection the
  // last list stays, disabled.
  const pluginList = useCompanionPlugins(availability === "ready");
  const plugins = pluginList.data?.plugins ?? [];
  const plugin =
    section === "plugin"
      ? plugins.find((item) => item.id === pluginId)
      : undefined;

  // A plugin that is gone (removed, or missing from a reloaded list) falls
  // back to Plugins.
  const pluginGone =
    section === "plugin" && pluginList.data !== undefined && !plugin;
  useEffect(() => {
    if (pluginGone) open("plugins");
  }, [pluginGone, open]);

  if (availability === "none") return <CompanionConnection first />;

  if (isMobile) {
    if (!section) {
      return (
        <CompanionSettingsList availability={availability} plugins={plugins} />
      );
    }
    return (
      <div className="flex flex-col">
        <BackToList />
        <SectionContent
          section={section}
          availability={availability}
          plugin={plugin}
          pluginError={pluginList.error}
        />
      </div>
    );
  }

  const current = section ?? defaultSection(availability);
  return (
    <div className="flex items-start gap-8 lg:gap-10">
      <aside className="sticky top-[calc(var(--header-height)+1rem)] -m-1 max-h-[calc(100dvh-var(--header-height)-var(--player-height)-2rem)] w-56 shrink-0 overflow-y-auto p-1">
        <CompanionSettingsNavigation
          availability={availability}
          current={current}
          pluginId={pluginId}
          plugins={plugins}
        />
      </aside>
      <div className="min-w-0 flex-1">
        <SectionContent
          section={current}
          availability={availability}
          plugin={plugin}
          pluginError={pluginList.error}
        />
      </div>
    </div>
  );
}

/** Phones: back from a page to the list of pages. */
function BackToList() {
  const { t } = useTranslation();
  const open = useCompanionSettingsStore((state) => state.open);
  return (
    <button
      type="button"
      className="-ml-2 mb-3 flex items-center self-start rounded-md py-1 pl-1 pr-2 text-sm font-medium text-primary active:opacity-60"
      title={t("navigation.back")}
      onClick={() => {
        open(null);
        window.scrollTo(0, 0);
      }}
    >
      <ChevronLeft className="size-5" aria-hidden="true" />
      {t("companion.tabs.settings")}
    </button>
  );
}

function SectionContent({
  section,
  availability,
  plugin,
  pluginError,
}: {
  section: CompanionSettingsSection;
  availability: CompanionSettingsAvailability;
  plugin: CompanionPlugin | undefined;
  pluginError: unknown;
}) {
  const { t } = useTranslation();
  const title =
    section === "plugin"
      ? (plugin?.name ?? t("companion.plugins.title"))
      : t(sectionLabelKey(section));

  if (!sectionAvailable(section, availability)) {
    return availability === "checking" ? (
      <Loading />
    ) : (
      <NeedsConnection title={title} />
    );
  }

  switch (section) {
    case "general":
      return <CompanionGeneral availability={availability} />;
    case "connection":
      return <CompanionConnection />;
    case "server":
      return (
        <div className="w-full">
          <SectionHeader
            title={title}
            description={t("companion.admin.description")}
          />
          <CompanionServerSettings />
        </div>
      );
    case "plugins":
      return (
        <div className="w-full">
          <SectionHeader
            title={title}
            description={t("companion.plugins.description")}
          />
          <CompanionPlugins />
        </div>
      );
    case "plugin":
      if (plugin) return <CompanionPluginPage plugin={plugin} />;
      if (pluginError) {
        return (
          <p className="text-sm text-destructive">
            {companionErrorMessage(pluginError, t)}
          </p>
        );
      }
      // Loading; a plugin that is gone falls back to Plugins.
      return <Loading />;
  }
}

function Loading() {
  return (
    <div className="flex justify-center py-10">
      <Loader2 className="size-5 animate-spin text-muted-foreground" />
    </div>
  );
}

/** A page that needs the server, while it cannot be used. */
function NeedsConnection({ title }: { title: string }) {
  const { t } = useTranslation();
  const open = useCompanionSettingsStore((state) => state.open);
  return (
    <div className="w-full">
      <SectionHeader title={title} />
      <div className="flex flex-col items-start gap-3 rounded-lg border p-4">
        <p className="text-sm text-muted-foreground">
          {t("companion.settings.needsConnection")}
        </p>
        <Button size="sm" variant="outline" onClick={() => open("connection")}>
          <Plug className="mr-2 size-4" />
          {t("companion.settings.sections.connection")}
        </Button>
      </div>
    </div>
  );
}

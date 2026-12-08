import { ChevronRight } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useNavigate, useSearchParams } from "react-router-dom";
import {
  needsConnection,
  useCompanionSettingsAvailability,
} from "@/app/components/companion/settings/availability";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import {
  getSettingsOptionLabelKey,
  normalizeSettingsOption,
  SettingsOptionBadge,
  SettingsOptionData,
  SettingsPageId,
  settingsOptionsList,
} from "@/app/components/settings/options";
import { Appearance } from "@/app/components/settings/pages/appearance";
import { Audio } from "@/app/components/settings/pages/audio";
import { CrossDeviceSettings } from "@/app/components/settings/pages/cross-device";
import { Desktop } from "@/app/components/settings/pages/desktop";
import { General } from "@/app/components/settings/pages/general";
import { Lyrics } from "@/app/components/settings/pages/lyrics";
import { ServerSettings } from "@/app/components/settings/pages/server";
import { Storage } from "@/app/components/settings/pages/storage";
import { landOnCompanionSettings } from "@/store/companion-settings.store";

const pages: Record<SettingsPageId, () => JSX.Element> = {
  general: () => <General />,
  appearance: () => <Appearance />,
  audio: () => <Audio />,
  lyrics: () => <Lyrics />,
  server: () => <ServerSettings />,
  storage: () => <Storage />,
  "cross-device": () => <CrossDeviceSettings />,
  desktop: () => <Desktop />,
};

export default function MobileSettings() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [searchParams, setSearchParams] = useSearchParams();
  // An old `?page=` that names a link never gets here: the route's loader
  // redirects it.
  const currentPage = normalizeSettingsOption(searchParams.get("page"));
  const companion = useCompanionSettingsAvailability();

  function open(item: SettingsOptionData) {
    if (item.kind === "link") {
      if (item.id === "companion") {
        landOnCompanionSettings(needsConnection(companion));
      }
      navigate(item.route);
    } else {
      setSearchParams({ page: item.id }, { replace: true });
    }
  }

  function goBack() {
    setSearchParams({}, { replace: true });
  }

  if (currentPage && pages[currentPage]) {
    const title = t(getSettingsOptionLabelKey(currentPage));
    return (
      <div className="flex flex-col w-full">
        <MobilePageHeader
          variant="sub"
          title={title}
          onBack={goBack}
          transparentTheme="default"
        />
        <div className="flex flex-col pb-8">
          <div className="px-4 py-4 flex flex-col">
            <h1
              id="detail-page-title"
              className="text-2xl font-bold tracking-tight"
            >
              {title}
            </h1>
          </div>
          <div className="px-4">{pages[currentPage]()}</div>
        </div>
      </div>
    );
  }

  const title = t("settings.label");
  return (
    <div className="flex flex-col w-full">
      <MobilePageHeader
        variant="sub"
        title={title}
        transparentTheme="default"
      />
      <div className="flex flex-col pb-8">
        <div className="px-4 py-4 flex flex-col">
          <h1
            id="detail-page-title"
            className="text-2xl font-bold tracking-tight"
          >
            {title}
          </h1>
        </div>
        <div className="flex flex-col">
          {settingsOptionsList.map((item) => (
            <button
              key={item.id}
              type="button"
              onClick={() => open(item)}
              className="flex items-center gap-3 px-4 py-3.5 active:bg-accent/50 border-b last:border-b-0"
            >
              <item.icon className="w-5 h-5 text-muted-foreground flex-shrink-0" />
              <span className="flex min-w-0 flex-1 flex-col text-left">
                <span className="text-sm">
                  {t(getSettingsOptionLabelKey(item.id))}
                </span>
                {item.kind === "link" && (
                  <span className="text-xs text-muted-foreground">
                    {t(item.hintKey)}
                  </span>
                )}
              </span>
              <SettingsOptionBadge id={item.id} />
              <ChevronRight className="w-4 h-4 text-muted-foreground" />
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}

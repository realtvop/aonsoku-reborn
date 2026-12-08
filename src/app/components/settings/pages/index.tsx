import { SettingsOptions } from "@/app/components/settings/options";
import { useAppSettings } from "@/store/app.store";
import { Appearance } from "./appearance";
import { Audio } from "./audio";
import { CompanionSettings } from "./companion";
import { CrossDeviceSettings } from "./cross-device";
import { Desktop } from "./desktop";
import { General } from "./general";
import { Lyrics } from "./lyrics";
import { ServerSettings } from "./server";
import { Storage } from "./storage";

const pages: Record<SettingsOptions, JSX.Element> = {
  general: <General />,
  appearance: <Appearance />,
  audio: <Audio />,
  lyrics: <Lyrics />,
  server: <ServerSettings />,
  storage: <Storage />,
  "cross-device": <CrossDeviceSettings />,
  companion: <CompanionSettings />,
  desktop: <Desktop />,
};

export function Pages() {
  const { currentPage } = useAppSettings();

  return pages[currentPage] ?? pages.general;
}

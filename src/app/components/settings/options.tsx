import {
  HardDrive,
  Headphones,
  LaptopIcon,
  MessageSquareQuote,
  Paintbrush,
  Server,
  ServerCog,
  Share2,
  SlidersHorizontal,
} from "lucide-react";
import { ComponentType } from "react";
import { useTranslation } from "react-i18next";
import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@/app/components/ui/sidebar";
import { useAppSettings } from "@/store/app.store";
import { isDesktop } from "@/utils/desktop";

export type SettingsOptions =
  | "general"
  | "appearance"
  | "audio"
  | "lyrics"
  | "server"
  | "storage"
  | "cross-device"
  | "companion"
  | "desktop";

export interface SettingsOptionData {
  id: SettingsOptions;
  icon: ComponentType<{ className?: string }>;
}

const desktopOption: SettingsOptionData = { id: "desktop", icon: LaptopIcon };

export const settingsOptionsList: SettingsOptionData[] = [
  { id: "general", icon: SlidersHorizontal },
  { id: "appearance", icon: Paintbrush },
  { id: "audio", icon: Headphones },
  { id: "lyrics", icon: MessageSquareQuote },
  { id: "server", icon: Server },
  { id: "storage", icon: HardDrive },
  { id: "cross-device", icon: Share2 },
  { id: "companion", icon: ServerCog },
  ...(isDesktop() ? [desktopOption] : []),
];

const settingsOptionLabelKeys: Record<SettingsOptions, string> = {
  general: "settings.desktop.general.group",
  appearance: "settings.options.appearance",
  audio: "shortcuts.playback.label",
  lyrics: "settings.audio.lyrics.group",
  server: "settings.options.server",
  storage: "settings.options.storage",
  "cross-device": "settings.options.cross-device",
  companion: "settings.options.companion",
  desktop: "settings.options.desktop",
};

export function getSettingsOptionLabelKey(id: SettingsOptions): string {
  return settingsOptionLabelKeys[id];
}

export function normalizeSettingsOption(
  raw: string | null | undefined,
): SettingsOptions | null {
  if (!raw) return null;
  if (raw === "language" || raw === "content") return "general";
  if (raw === "privacy") return "lyrics";
  if (raw in settingsOptionLabelKeys) return raw as SettingsOptions;
  return null;
}

export function SettingsOptions() {
  const { t } = useTranslation();
  const { currentPage, setCurrentPage } = useAppSettings();

  return (
    <SidebarGroup>
      <SidebarGroupContent>
        <SidebarMenu>
          {settingsOptionsList.map((item) => (
            <SidebarMenuItem key={item.id}>
              <SidebarMenuButton
                isActive={item.id === currentPage}
                onClick={() => setCurrentPage(item.id)}
              >
                <item.icon />
                <span>{t(getSettingsOptionLabelKey(item.id))}</span>
              </SidebarMenuButton>
            </SidebarMenuItem>
          ))}
        </SidebarMenu>
      </SidebarGroupContent>
    </SidebarGroup>
  );
}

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
  SidebarMenuBadge,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@/app/components/ui/sidebar";
import { cn } from "@/lib/utils";
import { useCompanionPluginUpdateCount } from "@/queries/companion";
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

function CompanionUpdatesBadge({ className }: { className?: string }) {
  const { t } = useTranslation();
  const count = useCompanionPluginUpdateCount();
  if (count === 0) return null;
  return (
    <span
      className={cn(
        "flex h-5 min-w-5 items-center justify-center rounded-full bg-primary px-1 text-[10px] font-semibold text-primary-foreground",
        className,
      )}
      title={t("companion.plugins.updatesFound", { count })}
    >
      {count}
    </span>
  );
}

/** A count next to a settings page: plugin updates for the Companion. */
export function SettingsOptionBadge({
  id,
  className,
}: {
  id: SettingsOptions;
  className?: string;
}) {
  return id === "companion" ? (
    <CompanionUpdatesBadge className={className} />
  ) : null;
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
              {item.id === "companion" && (
                <SidebarMenuBadge>
                  <SettingsOptionBadge id={item.id} />
                </SidebarMenuBadge>
              )}
            </SidebarMenuItem>
          ))}
        </SidebarMenu>
      </SidebarGroupContent>
    </SidebarGroup>
  );
}

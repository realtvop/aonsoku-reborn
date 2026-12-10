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
  needsConnection,
  useCompanionSettingsAvailability,
} from "@/app/components/companion/settings/availability";
import { CompanionUpdatesBadge } from "@/app/components/companion/updates-badge";
import { SettingsLinkId, settingsLinks } from "@/app/components/settings/links";
import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarMenu,
  SidebarMenuBadge,
  SidebarMenuButton,
  SidebarMenuItem,
} from "@/app/components/ui/sidebar";
import { router } from "@/routes/router";
import { useAppSettings } from "@/store/app.store";
import { landOnCompanionSettings } from "@/store/companion-settings.store";
import { isDesktop } from "@/utils/desktop";

const settingsPageIds = [
  "general",
  "appearance",
  "audio",
  "lyrics",
  "server",
  "storage",
  "cross-device",
  "desktop",
] as const;

/** A page of the settings dialog, and of the phone's settings screen. */
export type SettingsPageId = (typeof settingsPageIds)[number];

/** Every entry of the settings list: its pages and its links. */
export type SettingsOptionId = SettingsPageId | SettingsLinkId;

interface SettingsOptionBase {
  icon: ComponentType<{ className?: string }>;
}

/** An entry that shows one of the settings pages. */
export interface SettingsPageOption extends SettingsOptionBase {
  kind: "page";
  id: SettingsPageId;
}

/** An entry that leaves Settings for a page of the app. */
export interface SettingsLinkOption extends SettingsOptionBase {
  kind: "link";
  id: SettingsLinkId;
  route: string;
  /** Says where the entry goes. */
  hintKey: string;
}

export type SettingsOptionData = SettingsPageOption | SettingsLinkOption;

const desktopOption: SettingsOptionData = {
  kind: "page",
  id: "desktop",
  icon: LaptopIcon,
};

export const settingsOptionsList: SettingsOptionData[] = [
  { kind: "page", id: "general", icon: SlidersHorizontal },
  { kind: "page", id: "appearance", icon: Paintbrush },
  { kind: "page", id: "audio", icon: Headphones },
  { kind: "page", id: "lyrics", icon: MessageSquareQuote },
  { kind: "page", id: "server", icon: Server },
  { kind: "page", id: "storage", icon: HardDrive },
  { kind: "page", id: "cross-device", icon: Share2 },
  {
    kind: "link",
    id: "companion",
    icon: ServerCog,
    route: settingsLinks.companion,
    hintKey: "companion.settings.open",
  },
  ...(isDesktop() ? [desktopOption] : []),
];

const settingsOptionLabelKeys: Record<SettingsOptionId, string> = {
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

export function getSettingsOptionLabelKey(id: SettingsOptionId): string {
  return settingsOptionLabelKeys[id];
}

/**
 * The settings page a `?page=` value names, old names included. Links are
 * not pages: the router redirects their old values (`settingsLinkRoute`).
 */
export function normalizeSettingsOption(
  raw: string | null | undefined,
): SettingsPageId | null {
  if (!raw) return null;
  if (raw === "language" || raw === "content") return "general";
  if (raw === "privacy") return "lyrics";
  return settingsPageIds.find((id) => id === raw) ?? null;
}

/** A count next to a settings entry: plugin updates for the Companion. */
export function SettingsOptionBadge({
  id,
  className,
}: {
  id: SettingsOptionId;
  className?: string;
}) {
  return id === "companion" ? (
    <CompanionUpdatesBadge className={className} />
  ) : null;
}

export function SettingsOptions() {
  const { t } = useTranslation();
  const { currentPage, setCurrentPage, setOpenDialog } = useAppSettings();
  const companion = useCompanionSettingsAvailability();

  function open(item: SettingsOptionData) {
    if (item.kind === "page") {
      setCurrentPage(item.id);
      return;
    }
    if (item.id === "companion") {
      landOnCompanionSettings(needsConnection(companion));
    }
    // The dialog sits outside the router, so it navigates through it. Like
    // a <Link>, it replaces the entry when that page is already open.
    setOpenDialog(false);
    router.navigate(item.route, {
      replace: router.state.location.pathname === item.route,
    });
  }

  return (
    <SidebarGroup>
      <SidebarGroupContent>
        <SidebarMenu>
          {settingsOptionsList.map((item) => (
            <SidebarMenuItem key={item.id}>
              <SidebarMenuButton
                isActive={item.kind === "page" && item.id === currentPage}
                title={item.kind === "link" ? t(item.hintKey) : undefined}
                onClick={() => open(item)}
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

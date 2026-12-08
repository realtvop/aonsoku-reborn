import { ROUTES } from "@/routes/routesList";

/**
 * Settings entries that open a page elsewhere in the app instead of a
 * settings page. The Companion Server's settings live in Discovery, its
 * Settings tab; Settings keeps an entry so a device can connect a first time.
 * This module stays free of UI so the router can import it.
 */
export const settingsLinks = {
  companion: ROUTES.COMPANION.SETTINGS,
} as const;

export type SettingsLinkId = keyof typeof settingsLinks;

/** The route a link entry opens, also for an old `?page=` value. */
export function settingsLinkRoute(raw: string | null | undefined) {
  const ids = Object.keys(settingsLinks) as SettingsLinkId[];
  const id = ids.find((key) => key === raw);
  return id ? settingsLinks[id] : null;
}

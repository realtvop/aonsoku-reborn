import { useCompanionCapabilities, useCompanionKey } from "@/queries/companion";
import type { CompanionSettingsSection } from "@/store/companion-settings.store";

/**
 * What the Settings tab can offer:
 * - `none`: no server is configured; the page is the connection form.
 * - `checking`: the server has not answered yet.
 * - `offline`: it cannot be reached or rejects this device's token.
 * - `ready`: it answers this device.
 */
export type CompanionSettingsAvailability =
  | "none"
  | "checking"
  | "offline"
  | "ready";

export function useCompanionSettingsAvailability(): CompanionSettingsAvailability {
  const { url } = useCompanionKey();
  const { data, error } = useCompanionCapabilities();
  if (!url) return "none";
  // Like the tabs' gate: a failed refresh counts even with older data.
  if (error) return "offline";
  if (!data) return "checking";
  return data.auth.authenticated === false ? "offline" : "ready";
}

/** Whether a way into the tab should land on Connection. */
export function needsConnection(availability: CompanionSettingsAvailability) {
  return availability === "none" || availability === "offline";
}

/** The page shown before one is chosen. */
export function defaultSection(
  availability: CompanionSettingsAvailability,
): CompanionSettingsSection {
  return needsConnection(availability) ? "connection" : "general";
}

/**
 * Connection is always open; General once a server is configured, to show
 * its status; the rest need a server that answers this device.
 */
export function sectionAvailable(
  section: CompanionSettingsSection,
  availability: CompanionSettingsAvailability,
) {
  if (section === "connection") return true;
  if (section === "general") return availability !== "none";
  return availability === "ready";
}

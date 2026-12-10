import { useEffect } from "react";
import { followCompanionStation } from "@/companion/station-playback";

/** Keeps a Companion station playing by refilling the queue. */
export function CompanionStationObserver() {
  useEffect(() => followCompanionStation(), []);
  return null;
}

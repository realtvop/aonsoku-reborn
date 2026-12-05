import { useEffect } from "react";
import { useIsWideFullscreenViewport } from "@/app/hooks/use-mobile";
import { useFullscreenPlayerState } from "@/store/player.store";
import { DesktopLayout } from "./desktop-layout";
import { MobileLayout } from "./mobile-layout";

export function FullscreenContent() {
  const isWideViewport = useIsWideFullscreenViewport();
  const { fullscreenPlayerTab, setDesktopFullscreenPanelView } =
    useFullscreenPlayerState();

  useEffect(() => {
    if (!isWideViewport || fullscreenPlayerTab === "playing") {
      return;
    }

    setDesktopFullscreenPanelView(fullscreenPlayerTab);
  }, [fullscreenPlayerTab, isWideViewport, setDesktopFullscreenPanelView]);

  // As on iOS, only a landscape window at least 900px wide puts playback and
  // its panel side by side; a narrower one stacks them like a phone.
  return isWideViewport ? <DesktopLayout /> : <MobileLayout showDragHandle />;
}

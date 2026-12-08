import { AnimatePresence, motion, useReducedMotion } from "framer-motion";
import { ChevronDown, ListChecks, ListMusic, MicVocalIcon } from "lucide-react";
import { memo, useEffect, useLayoutEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@/app/components/ui/button";

import { useFullscreenContrast } from "@/app/hooks/use-fullscreen-contrast";
import { useHasLyrics } from "@/app/hooks/use-has-lyrics";
import { useIsTouchPrimary } from "@/app/hooks/use-input-mode";
import { cn } from "@/lib/utils";
import {
  closeFullscreenPlayerWithHistory,
  setDesktopFullscreenPanelWithHistory,
} from "@/routes/fullscreenRouter";
import { useFullscreenPlayerState } from "@/store/player.store";
import { ArtworkWithInfo } from "./artwork-with-info";
import { FullscreenControlPanel } from "./control-panel";
import { CustomLyricsSelect } from "./custom-lyrics-select";
import { LyricsTab } from "./lyrics";
import { FullscreenSongQueue } from "./queue";
import { FullscreenSettings } from "./settings";
import { getWideLayout, WIDE_SLIDE_TRANSITION } from "./wide-layout";

const MemoLyricsTab = memo(LyricsTab);
const NO_TRANSITION = { duration: 0 } as const;

/** The width the two columns share, kept up to date. */
function useColumnsWidth() {
  const ref = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(() => window.innerWidth);

  useLayoutEffect(() => {
    const element = ref.current;
    if (!element) return;
    setWidth(element.clientWidth);
    const observer = new ResizeObserver(([entry]) => {
      setWidth(entry.contentRect.width);
    });
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  return [ref, width] as const;
}

/**
 * Whether `value` changed in this render. The playback column slides only
 * when the panel opens or closes; a window that changes size lays it out at
 * once, as on iOS.
 */
function useJustChanged(value: boolean) {
  const previousRef = useRef(value);
  const changed = previousRef.current !== value;
  useEffect(() => {
    previousRef.current = value;
  });
  return changed;
}

export const DesktopLayout = memo(function DesktopLayout() {
  const { desktopFullscreenPanelView: rightPanelView } =
    useFullscreenPlayerState();
  const { t } = useTranslation();
  const { hasLyrics } = useHasLyrics();
  const isTouchPrimary = useIsTouchPrimary();
  const contrast = useFullscreenContrast();
  const reduceMotion = useReducedMotion() ?? false;
  const [columnsRef, columnsWidth] = useColumnsWidth();
  const layout = getWideLayout(columnsWidth);
  const panelOpen = !!rightPanelView;
  const panelToggled = useJustChanged(panelOpen);

  const lyricsDisabled = hasLyrics === false;

  function handleQueueClick() {
    setDesktopFullscreenPanelWithHistory(
      rightPanelView === "queue" ? null : "queue",
    );
  }

  function handleLyricsClick() {
    if (lyricsDisabled) return;
    setDesktopFullscreenPanelWithHistory(
      rightPanelView === "lyrics" ? null : "lyrics",
    );
  }

  function handleSelectLyricsClick() {
    setDesktopFullscreenPanelWithHistory(
      rightPanelView === "customLyrics" ? null : "customLyrics",
    );
  }

  return (
    <div
      className={cn(
        "flex h-full w-full flex-col overflow-hidden text-foreground",
        contrast.className,
      )}
      data-testid="fullscreen-desktop-layout"
      style={contrast.style}
    >
      {/* Like iOS's grabber and footer, the buttons stay where they are
          while the playback column moves. */}
      <div className="flex shrink-0 items-center gap-2 px-8 pt-6 md:px-12">
        <Button
          variant="ghost"
          size="icon"
          className={`size-10 rounded-full ${contrast.hoverBg}`}
          onClick={closeFullscreenPlayerWithHistory}
          aria-label="Close"
        >
          <ChevronDown className="size-5" />
        </Button>
        <div className="flex-1" />
        {!rightPanelView && (
          <>
            <Button
              variant="ghost"
              size="icon"
              className={`size-10 rounded-full ${contrast.hoverBg}`}
              onClick={handleQueueClick}
              aria-label={t("fullscreen.queue")}
            >
              <ListMusic className="size-4" />
            </Button>
            <Button
              variant="ghost"
              size="icon"
              className={`size-10 rounded-full ${contrast.hoverBg} ${lyricsDisabled ? "opacity-50 cursor-not-allowed" : ""}`}
              onClick={handleLyricsClick}
              disabled={lyricsDisabled}
              aria-label={t("fullscreen.lyrics")}
            >
              <MicVocalIcon className="size-4" />
            </Button>
            <Button
              variant="ghost"
              size="icon"
              className={`size-10 rounded-full ${contrast.hoverBg}`}
              onClick={handleSelectLyricsClick}
              aria-label={t("fullscreen.selectLyrics")}
            >
              <ListChecks className="size-4" />
            </Button>
          </>
        )}
        <FullscreenSettings />
      </div>

      {/* The playback column, in the middle, moves to the middle of the
          left half for the panel, whose place is kept while it is closed.
          Its bottom padding matches the button row above, so it centers
          on the whole window. */}
      <div ref={columnsRef} className="relative min-h-0 flex-1">
        <motion.div
          className="fullscreen-desktop-playing absolute inset-y-0 flex min-w-0 flex-col pb-16"
          style={{ left: layout.playbackLeft, width: layout.playbackWidth }}
          initial={false}
          animate={{ x: panelOpen ? layout.splitOffset : 0 }}
          transition={
            panelToggled && !reduceMotion
              ? WIDE_SLIDE_TRANSITION
              : NO_TRANSITION
          }
        >
          <div className="flex min-w-0 flex-1 flex-col items-center justify-center min-h-0">
            <div className="flex h-full min-h-0 w-full min-w-0 flex-col items-center justify-center">
              <ArtworkWithInfo
                preferCompactLayout
                showTouchDragSurface={isTouchPrimary}
              />
              <FullscreenControlPanel />
            </div>
          </div>
        </motion.div>

        <div
          className={cn(
            "absolute inset-y-0 flex flex-col overflow-hidden",
            "transition-[opacity,visibility] duration-[240ms] ease-in-out motion-reduce:duration-150 motion-reduce:ease-linear",
            panelOpen ? "visible opacity-100" : "invisible opacity-0",
          )}
          data-testid="fullscreen-desktop-side-panel"
          data-view={rightPanelView ?? "closed"}
          aria-hidden={!panelOpen}
          style={
            {
              left: layout.panelLeft,
              width: layout.panelWidth,
              "--queue-bg-overlay": "transparent",
            } as React.CSSProperties
          }
        >
          <div className="flex items-center justify-between px-4 pt-1 pb-2">
            <div className="flex gap-1">
              <Button
                variant="ghost"
                size="sm"
                className={cn(
                  "gap-1.5",
                  rightPanelView === "queue"
                    ? "fullscreen-backdrop-layer rounded-md hover-supported:bg-transparent"
                    : contrast.hoverBg,
                )}
                onClick={handleQueueClick}
              >
                <ListMusic className="size-4" />
                {t("fullscreen.queue")}
              </Button>
              <Button
                variant="ghost"
                size="sm"
                className={cn(
                  "gap-1.5",
                  lyricsDisabled && "opacity-50 cursor-not-allowed",
                  rightPanelView === "lyrics"
                    ? "fullscreen-backdrop-layer rounded-md hover-supported:bg-transparent"
                    : contrast.hoverBg,
                )}
                onClick={handleLyricsClick}
                disabled={lyricsDisabled}
              >
                <MicVocalIcon className="size-4" />
                {t("fullscreen.lyrics")}
              </Button>
              <Button
                variant="ghost"
                size="sm"
                className={cn(
                  "gap-1.5",
                  rightPanelView === "customLyrics"
                    ? "fullscreen-backdrop-layer rounded-md hover:bg-transparent"
                    : contrast.hoverBg,
                )}
                onClick={handleSelectLyricsClick}
              >
                <ListChecks className="size-4" />
                {t("fullscreen.selectLyrics")}
              </Button>
            </div>
          </div>

          <div className="flex-1 overflow-hidden pb-4" data-vaul-no-drag>
            <AnimatePresence mode="wait">
              {rightPanelView === "queue" && (
                <motion.div
                  key="queue"
                  initial={{ opacity: 0, x: 20 }}
                  animate={{ opacity: 1, x: 0 }}
                  exit={{ opacity: 0, x: -20 }}
                  transition={{ duration: 0.2, ease: [0.4, 0, 0.2, 1] }}
                  className="h-full"
                >
                  <FullscreenSongQueue hideModeButtons hideCurrentSongContent />
                </motion.div>
              )}
              {rightPanelView === "lyrics" && (
                <motion.div
                  key="lyrics"
                  initial={{ opacity: 0, x: 20 }}
                  animate={{ opacity: 1, x: 0 }}
                  exit={{ opacity: 0, x: -20 }}
                  transition={{ duration: 0.2, ease: [0.4, 0, 0.2, 1] }}
                  className="lyrics-column h-full"
                >
                  <MemoLyricsTab />
                </motion.div>
              )}
              {rightPanelView === "customLyrics" && (
                <motion.div
                  key="custom-lyrics"
                  initial={{ opacity: 0, x: 20 }}
                  animate={{ opacity: 1, x: 0 }}
                  exit={{ opacity: 0, x: -20 }}
                  transition={{ duration: 0.2, ease: [0.4, 0, 0.2, 1] }}
                  className="h-full"
                >
                  <CustomLyricsSelect
                    onBack={() =>
                      setDesktopFullscreenPanelWithHistory("lyrics")
                    }
                  />
                </motion.div>
              )}
            </AnimatePresence>
          </div>
        </div>
      </div>
    </div>
  );
});

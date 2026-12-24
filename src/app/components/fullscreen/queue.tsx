import type {
  DragEndEvent,
  DragStartEvent,
  DropAnimation,
  Modifier,
} from "@dnd-kit/core";
import { closestCenter, DndContext, DragOverlay } from "@dnd-kit/core";
import {
  SortableContext,
  verticalListSortingStrategy,
} from "@dnd-kit/sortable";
import { useVirtualizer } from "@tanstack/react-virtual";
import type { LucideIcon } from "lucide-react";
import { Repeat, Shuffle } from "lucide-react";
import {
  memo,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import RepeatOne from "@/app/components/icons/repeat-one";
import { useQueueDndSensors } from "@/app/components/queue/dnd-sensors";
import {
  QueueItemRow,
  SortableQueueItem,
} from "@/app/components/queue/queue-item-row";
import { QueueSourceLabel } from "@/app/components/queue/queue-source-label";
import { useRemotePlaybackProjection } from "@/app/components/remote-control/use-remote-playback-projection";
import { Button } from "@/app/components/ui/button";
import {
  ScrollArea,
  scrollAreaViewportSelector,
} from "@/app/components/ui/scroll-area";
import { useHaptic } from "@/app/hooks/use-haptic";
import { useIsMobile } from "@/app/hooks/use-mobile";
import { useScrollEndListener } from "@/app/hooks/use-scroll-end-listener";
import { playPreviewFromHistory } from "@/companion/preview-playback";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";
import { fullHistorySong } from "@/service/history-song";
import { queueRowID } from "@/store/player/queue-rows";
import {
  useContextQueue,
  useHasQueueSongs,
  usePlayerActions,
  usePlayerCurrentSong,
  usePlayerCurrentSongIndex,
  usePlayerLoop,
  usePlayerShuffle,
  usePlayerStore,
  useUserQueue,
} from "@/store/player.store";
import {
  playHistorySong,
  usePlayHistory,
  usePlayHistoryActions,
} from "@/store/playHistory.store";
import { LoopState } from "@/types/playerContext";
import type { ISong } from "@/types/responses/song";
import { FULLSCREEN_QUEUE_BG_CLASS } from "./constants";
import { PageContent } from "./page-transition";
import { listenForTouchPull, usePlayerPull } from "./pull-to-dismiss";
import { QueueCurrentSong, QueueModeButtons } from "./queue-current-song";
import type { QueueAnchor } from "./queue-scroll";
import {
  animateQueueScroll,
  fitQueueSpacers,
  getQueueAnchors,
  getSnapAnchor,
} from "./queue-scroll";

interface FullscreenSongQueueProps {
  hideModeButtons?: boolean;
  hideHistory?: boolean;
  hideCurrentSong?: boolean;
  hideCurrentSongContent?: boolean;
  hideRepeatIndicator?: boolean;
  useVirtualization?: boolean;
  scrollAreaClassName?: string;
  thumbClassName?: string;
  onCurrentSongClick?: () => void;
}

export const FullscreenSongQueue = memo(function FullscreenSongQueue({
  hideModeButtons = false,
  hideHistory = false,
  hideCurrentSong = false,
  hideCurrentSongContent = false,
  hideRepeatIndicator = false,
  useVirtualization = false,
  scrollAreaClassName,
  thumbClassName,
  onCurrentSongClick,
}: FullscreenSongQueueProps) {
  const isMobile = useIsMobile();
  const hasSongs = useHasQueueSongs();
  const currentSongIndex = usePlayerCurrentSongIndex();
  const localCurrentSong = usePlayerCurrentSong();
  const localContextQueue = useContextQueue();
  const localUserQueue = useUserQueue();
  const remoteProjection = useRemotePlaybackProjection();
  const isRemoteQueue = remoteProjection.active;
  const currentSong = isRemoteQueue ? remoteProjection.song : localCurrentSong;
  const contextSongs = isRemoteQueue
    ? remoteProjection.contextSongs
    : localContextQueue.contextSongs;
  const contextIndex = isRemoteQueue
    ? remoteProjection.contextIndex
    : localContextQueue.contextIndex;
  const userQueueSongs = isRemoteQueue
    ? remoteProjection.userQueueSongs
    : localUserQueue.userQueueSongs;
  const localInUserQueue = usePlayerStore(
    (state) => state.songlist.isInUserQueue,
  );
  const hiddenUserCount = (
    isRemoteQueue
      ? remoteProjection.snapshot?.inUserQueue
      : localInUserQueue
  )
    ? 1
    : 0;
  const clearUserQueue = localUserQueue.clearUserQueue;
  const { t } = useTranslation();
  const playHistory = usePlayHistory();
  const filteredHistory = useMemo(() => {
    if (hideHistory) return [];
    if (
      playHistory.length > 0 &&
      currentSong &&
      playHistory[0].id === currentSong.id
    ) {
      return playHistory.slice(1);
    }
    return playHistory;
  }, [playHistory, currentSong, hideHistory]);

  const { clearHistory: clearPlayHistory } = usePlayHistoryActions();

  const { trigger: hapticTrigger } = useHaptic();
  const snapHaptic = hapticTrigger ? () => hapticTrigger("light") : undefined;

  const upcomingContext = useMemo(
    () => contextSongs.slice(contextIndex + 1),
    [contextSongs, contextIndex],
  );

  if (
    !isRemoteQueue &&
    !hasSongs &&
    filteredHistory.length === 0 &&
    userQueueSongs.length === 0
  ) {
    return (
      <div className="flex justify-center items-center h-full">
        <span className="text-foreground/70">{t("fullscreen.emptyQueue")}</span>
      </div>
    );
  }

  return (
    <UnifiedQueueView
      hiddenUserCount={hiddenUserCount}
      playHistory={filteredHistory}
      userQueueSongs={userQueueSongs}
      upcomingContext={upcomingContext}
      currentSong={currentSong}
      currentSongIndex={currentSongIndex}
      contextIndex={contextIndex}
      contextSongs={contextSongs}
      hideModeButtons={hideModeButtons}
      hideHistory={hideHistory}
      hideCurrentSong={hideCurrentSong}
      hideCurrentSongContent={hideCurrentSongContent}
      hideRepeatIndicator={hideRepeatIndicator}
      useVirtualization={useVirtualization}
      scrollAreaClassName={scrollAreaClassName}
      thumbClassName={thumbClassName}
      clearPlayHistory={clearPlayHistory}
      clearUserQueue={clearUserQueue}
      isRemoteQueue={isRemoteQueue}
      remoteSourceName={remoteProjection.sourceName}
      onCurrentSongClick={onCurrentSongClick}
      isMobile={isMobile}
      snapHaptic={snapHaptic}
    />
  );
});

function UnifiedQueueView({
  hiddenUserCount,
  playHistory,
  userQueueSongs,
  upcomingContext,
  currentSong,
  currentSongIndex,
  contextIndex,
  contextSongs,
  hideModeButtons,
  hideHistory,
  hideCurrentSong,
  hideCurrentSongContent,
  hideRepeatIndicator,
  useVirtualization,
  scrollAreaClassName,
  thumbClassName,
  clearPlayHistory,
  clearUserQueue,
  isRemoteQueue,
  remoteSourceName,
  onCurrentSongClick,
  isMobile,
  snapHaptic,
}: {
  hiddenUserCount: number;
  playHistory: ISong[];
  userQueueSongs: ISong[];
  upcomingContext: ISong[];
  currentSong: ISong | null;
  currentSongIndex: number;
  contextIndex: number;
  contextSongs: ISong[];
  hideModeButtons: boolean;
  hideHistory: boolean;
  hideCurrentSong: boolean;
  hideCurrentSongContent: boolean;
  hideRepeatIndicator: boolean;
  useVirtualization: boolean;
  scrollAreaClassName?: string;
  thumbClassName?: string;
  clearPlayHistory: () => void;
  clearUserQueue: () => void;
  isRemoteQueue: boolean;
  remoteSourceName: string | null;
  onCurrentSongClick?: () => void;
  isMobile: boolean;
  snapHaptic?: () => void;
}) {
  const { t } = useTranslation();
  const {
    playFromQueue,
    playFromUserQueue,
    playNextSong,
    setNextOnQueue,
    reorderQueue,
  } = usePlayerActions();
  const loopState = usePlayerLoop();
  const isShuffleActive = usePlayerShuffle();
  const remoteProjection = useRemotePlaybackProjection();
  const effectiveLoopState = isRemoteQueue
    ? remoteProjection.loopState
    : loopState;
  const effectiveShuffleActive = isRemoteQueue
    ? remoteProjection.isShuffleActive
    : isShuffleActive;
  const [activeItem, setActiveItem] = useState<ISong | null>(null);

  const playFromHistory = useCallback(
    async (entry: ISong) => {
      const kept = playHistorySong(entry);
      if (isCompanionPreviewId(kept.id)) {
        playPreviewFromHistory(kept);
        return;
      }
      const song = await fullHistorySong(kept);
      setNextOnQueue([song]);
      // A remote device queues the song next; move on to it.
      if (isRemoteQueue) playNextSong();
      else playFromUserQueue(hiddenUserCount);
    },
    [
      setNextOnQueue,
      playFromUserQueue,
      playNextSong,
      hiddenUserCount,
      isRemoteQueue,
    ],
  );

  const queueItemProps = {
    hideDownload: true as const,
    hideDuration: isMobile,
    hideDropdownButton: isMobile,
    isMobile,
  };

  const scrollContainerRef = useRef<HTMLDivElement>(null);
  const historyPadRef = useRef<HTMLDivElement>(null);
  const currentSongRef = useRef<HTMLDivElement>(null);
  const spacerRef = useRef<HTMLDivElement>(null);
  const stopScrollRef = useRef<(() => void) | null>(null);
  // Where the queue last rested: a scroll returns there or moves on.
  const restOffsetRef = useRef<number | null>(null);
  const playerPull = usePlayerPull();
  const playerPullRef = useRef(playerPull);
  playerPullRef.current = playerPull;

  // Like iOS's compact queue, this one snaps to the current song and lets
  // its row pull the player down while it shows that row. The wide player's
  // queue, where the row takes no room, only opens there.
  const snaps = !hideCurrentSong && !hideCurrentSongContent;
  const hasHistory = playHistory.length > 0;
  const hasHistoryRef = useRef(hasHistory);
  hasHistoryRef.current = hasHistory;

  const sensors = useQueueDndSensors();
  // The history grows just after the song changes, once the song that
  // ended had played long enough.
  const queueScrollKey = `${currentSong?.id}:${currentSongIndex}:${contextSongs.length + userQueueSongs.length}:${effectiveLoopState}:${playHistory.length}`;

  const userSortableItems = useMemo(
    () =>
      userQueueSongs
        .slice(hiddenUserCount)
        .map((song, index) =>
          queueRowID("user", index + hiddenUserCount, song.id),
        ),
    [userQueueSongs, hiddenUserCount],
  );

  const upcomingSortableItems = useMemo(
    () =>
      upcomingContext.map((song, index) =>
        queueRowID("context", contextIndex + 1 + index, song.id),
      ),
    [upcomingContext, contextIndex],
  );

  /** Stops a scroll the queue is making itself. */
  const stopScroll = useCallback(() => {
    stopScrollRef.current?.();
    stopScrollRef.current = null;
  }, []);

  /** Scrolls to one of the places the queue rests at. */
  const scrollToAnchor = useCallback(
    (anchor: QueueAnchor, animated: boolean) => {
      const container = scrollContainerRef.current;
      const row = currentSongRef.current;
      if (!container || !row) return;
      stopScroll();
      const target = () =>
        getQueueAnchors(container, row, hasHistoryRef.current)[anchor] ??
        container.scrollTop;
      restOffsetRef.current = target();
      if (!animated) {
        container.scrollTop = target();
        return;
      }
      stopScrollRef.current = animateQueueScroll(container, target, () => {
        stopScrollRef.current = null;
      });
    },
    [stopScroll],
  );

  /**
   * Gives the queue its room before and after, then puts the current song
   * at the top: at once unless `animated`, and when it is a long way off.
   */
  const syncScroll = useCallback(
    (animated: boolean) => {
      const container = scrollContainerRef.current;
      const row = currentSongRef.current;
      const spacer = spacerRef.current;
      if (!container || !row || !spacer || container.clientHeight === 0) {
        return false;
      }
      fitQueueSpacers(container, row, spacer, historyPadRef.current);
      const { current } = getQueueAnchors(
        container,
        row,
        hasHistoryRef.current,
      );
      const far =
        Math.abs(container.scrollTop - current) > container.clientHeight / 2;
      scrollToAnchor("current", animated && !far);
      return true;
    },
    [scrollToAnchor],
  );

  // The queue opens with the current song in place at once, so the cover
  // that moves to its row in the mobile player lands where it stays.
  const hasSyncedRef = useRef(false);
  // biome-ignore lint/correctness/useExhaustiveDependencies: the key says when the queue changed
  useLayoutEffect(() => {
    if (useVirtualization) return;
    if (syncScroll(hasSyncedRef.current)) hasSyncedRef.current = true;
  }, [queueScrollKey, syncScroll, useVirtualization]);

  useEffect(() => {
    if (useVirtualization) return;
    const container = scrollContainerRef.current;
    if (!container) return;
    let frame = 0;
    const observer = new ResizeObserver(() => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        if (syncScroll(false)) hasSyncedRef.current = true;
      });
    });
    observer.observe(container);
    return () => {
      cancelAnimationFrame(frame);
      observer.disconnect();
    };
  }, [syncScroll, useVirtualization]);

  // A touch, the wheel or a click takes over from a scroll the queue makes.
  useEffect(() => {
    if (useVirtualization) return;
    const container = scrollContainerRef.current;
    if (!container) return;
    container.addEventListener("touchstart", stopScroll, { passive: true });
    container.addEventListener("wheel", stopScroll, { passive: true });
    container.addEventListener("mousedown", stopScroll);
    return () => {
      container.removeEventListener("touchstart", stopScroll);
      container.removeEventListener("wheel", stopScroll);
      container.removeEventListener("mousedown", stopScroll);
      stopScroll();
    };
  }, [stopScroll, useVirtualization]);

  // A scroll that ends near one of the places the queue rests at is drawn
  // there (queue-scroll.ts).
  useScrollEndListener(() =>
    useVirtualization || !snaps ? null : scrollContainerRef.current, () => {
    // The queue's own scroll ends where it should.
    if (stopScrollRef.current) return;
    const container = scrollContainerRef.current;
    const row = currentSongRef.current;
    if (!container || !row) return;
    const anchors = getQueueAnchors(container, row, hasHistoryRef.current);
    const offset = container.scrollTop;
    const anchor = getSnapAnchor(
      anchors,
      offset,
      restOffsetRef.current ?? anchors.current,
    );
    if (!anchor) {
      restOffsetRef.current = offset;
      return;
    }
    scrollToAnchor(anchor, true);
    snapHaptic?.();
  }, [snaps, useVirtualization, snapHaptic]);

  // On iOS a pull down that starts on the current song's row while the
  // queue rests there closes the player; anywhere else it goes back
  // through the history.
  useEffect(() => {
    const container = scrollContainerRef.current;
    const row = currentSongRef.current;
    if (useVirtualization || !snaps || !container || !row) return;
    return listenForTouchPull(row, {
      canStart: () =>
        !stopScrollRef.current &&
        !!playerPullRef.current?.canStart() &&
        Math.abs(
          container.scrollTop -
            getQueueAnchors(container, row, hasHistoryRef.current).current,
        ) <= 1,
      move: (distance) => playerPullRef.current?.move(distance),
      end: (close) => playerPullRef.current?.end(close),
    });
  }, [snaps, useVirtualization]);

  const contextPlayedCount = contextIndex + 1;
  const userQueueStart = contextPlayedCount;

  function handleUserDragStart(event: DragStartEvent) {
    const song =
      userQueueSongs[
        userSortableItems.indexOf(String(event.active.id)) + hiddenUserCount
      ];
    setActiveItem(song ?? null);
    snapHaptic?.();
  }

  function handleUserDragEnd(event: DragEndEvent) {
    setActiveItem(null);
    snapHaptic?.();
    const { active, over } = event;
    if (!over || active.id === over.id) return;
    const fromLocal =
      userSortableItems.indexOf(String(active.id)) + hiddenUserCount;
    const toLocal =
      userSortableItems.indexOf(String(over.id)) + hiddenUserCount;
    if (fromLocal < hiddenUserCount || toLocal < hiddenUserCount) return;
    const fromGlobal = userQueueStart + fromLocal;
    const toGlobal = userQueueStart + toLocal;
    if (!isRemoteQueue) {
      reorderQueue(fromGlobal, toGlobal);
    }
  }

  function handleUpcomingDragStart(event: DragStartEvent) {
    const song =
      upcomingContext[upcomingSortableItems.indexOf(String(event.active.id))];
    setActiveItem(song ?? null);
    snapHaptic?.();
  }

  function handleUpcomingDragEnd(event: DragEndEvent) {
    setActiveItem(null);
    snapHaptic?.();
    const { active, over } = event;
    if (!over || active.id === over.id) return;
    const fromLocal = upcomingSortableItems.indexOf(String(active.id));
    const toLocal = upcomingSortableItems.indexOf(String(over.id));
    if (fromLocal === -1 || toLocal === -1) return;
    const fromGlobal = contextPlayedCount + userQueueSongs.length + fromLocal;
    const toGlobal = contextPlayedCount + userQueueSongs.length + toLocal;
    if (!isRemoteQueue) {
      reorderQueue(fromGlobal, toGlobal);
    }
  }

  function handleDragCancel() {
    setActiveItem(null);
  }

  const playUserQueueSong = useCallback(
    (userQueueIndex: number) => {
      if (isRemoteQueue) {
        playFromQueue(
          [...contextSongs, ...userQueueSongs],
          contextSongs.length + userQueueIndex,
        );
        return;
      }
      playFromUserQueue(userQueueIndex);
    },
    [
      contextSongs,
      isRemoteQueue,
      playFromQueue,
      playFromUserQueue,
      userQueueSongs,
    ],
  );

  const isRepeatOne = effectiveLoopState === LoopState.One;
  const isRepeatAll = effectiveLoopState === LoopState.All;
  const hasNoUpcoming =
    upcomingContext.length === 0 && userQueueSongs.length <= hiddenUserCount;

  if (useVirtualization) {
    return (
      <VirtualizedQueueView
        hiddenUserCount={hiddenUserCount}
        playHistory={playHistory}
        userQueueSongs={userQueueSongs}
        upcomingContext={upcomingContext}
        currentSong={currentSong}
        contextSongs={contextSongs}
        contextIndex={contextIndex}
        contextPlayedCount={contextPlayedCount}
        hideModeButtons={hideModeButtons}
        hideHistory={hideHistory}
        hideCurrentSong={hideCurrentSong}
        hideCurrentSongContent={hideCurrentSongContent}
        hideRepeatIndicator={hideRepeatIndicator}
        isRepeatOne={isRepeatOne}
        isRepeatAll={isRepeatAll}
        isShuffleActive={effectiveShuffleActive}
        hasNoUpcoming={hasNoUpcoming}
        sourceName={remoteSourceName}
        scrollAreaClassName={scrollAreaClassName}
        thumbClassName={thumbClassName}
        sensors={sensors}
        userSortableItems={userSortableItems}
        upcomingSortableItems={upcomingSortableItems}
        activeItem={activeItem}
        onUserDragStart={handleUserDragStart}
        onUserDragEnd={handleUserDragEnd}
        onUpcomingDragStart={handleUpcomingDragStart}
        onUpcomingDragEnd={handleUpcomingDragEnd}
        onDragCancel={handleDragCancel}
        playFromHistory={playFromHistory}
        playFromQueue={playFromQueue}
        playFromUserQueue={playUserQueueSong}
        clearPlayHistory={clearPlayHistory}
        clearUserQueue={clearUserQueue}
        onCurrentSongClick={onCurrentSongClick}
        t={t}
        queueItemProps={queueItemProps}
        snapHaptic={snapHaptic}
      />
    );
  }

  return (
    <div
      className={cn(
        "flex flex-col h-full overflow-hidden",
        FULLSCREEN_QUEUE_BG_CLASS,
      )}
    >
      <div
        className="flex-1 overflow-y-auto no-scrollbar px-2"
        data-vaul-no-drag
        ref={scrollContainerRef}
      >
        {snaps && hasHistory && (
          // Room for the current song to go below the bottom edge after a
          // short history, as on iOS.
          <div ref={historyPadRef} className="shrink-0" aria-hidden="true" />
        )}
        {hasHistory && (
          <PageContent data-history-section>
            <div
              className={cn(
                FULLSCREEN_QUEUE_BG_CLASS,
                "sticky top-0 z-10 flex items-center justify-between px-2 py-1",
              )}
            >
              <h3 className="text-xs font-semibold text-foreground/70 uppercase tracking-wider">
                {t("fullscreen.queueHistory")}
              </h3>
              <Button
                variant="ghost"
                size="sm"
                className="h-6 px-2 text-xs text-foreground/50 hover-supported:text-foreground"
                onClick={clearPlayHistory}
              >
                {t("generic.clear")}
              </Button>
            </div>
            {playHistory.map((song, idx) => {
              const displayIdx = playHistory.length - 1 - idx;
              const displaySong = playHistory[displayIdx];
              const isCurrent = currentSong?.id === displaySong.id;
              return (
                <QueueItemRow
                  key={`${displaySong.id}-${displayIdx}`}
                  song={displaySong}
                  isActive={isCurrent}
                  onPlay={() => playFromHistory(displaySong)}
                  tier="context"
                  {...queueItemProps}
                />
              );
            })}
          </PageContent>
        )}

        {!hideCurrentSong && (
          <div
            ref={currentSongRef}
            className={cn(
              "shrink-0",
              hideCurrentSongContent ? "h-0 overflow-hidden" : "py-2",
            )}
            aria-hidden={hideCurrentSongContent || undefined}
          >
            {!hideCurrentSongContent && (
              <QueueCurrentSong onClick={onCurrentSongClick} />
            )}
          </div>
        )}

        {!hideModeButtons && (
          <PageContent className="pt-1 pb-1">
            <QueueModeButtons />
          </PageContent>
        )}

        {userQueueSongs.length > 0 && (
          <PageContent>
            <UserQueueSection
              hiddenUserCount={hiddenUserCount}
              userQueueSongs={userQueueSongs}
              userSortableItems={userSortableItems}
              currentSong={currentSong}
              sensors={sensors}
              onDragStart={handleUserDragStart}
              onDragEnd={handleUserDragEnd}
              onDragCancel={handleDragCancel}
              clearUserQueue={clearUserQueue}
              activeItem={activeItem}
              onPlaySong={playUserQueueSong}
              t={t}
              sticky
              queueItemProps={queueItemProps}
            />
          </PageContent>
        )}

        {hasNoUpcoming && !isRepeatAll ? (
          <PageContent>
            <div className="flex items-center justify-center py-4">
              <span className="text-foreground/50 text-xs">
                {t("fullscreen.emptyQueue")}
              </span>
            </div>
            {isRepeatOne && !hideRepeatIndicator && (
              <RepeatIndicator
                icon={RepeatOne}
                label={t("fullscreen.queueRepeating")}
              />
            )}
            {isShuffleActive && !hideRepeatIndicator && (
              <RepeatIndicator
                icon={Shuffle}
                label={t("fullscreen.queueShuffling")}
              />
            )}
          </PageContent>
        ) : (
          <PageContent>
            <div
              className={cn(
                FULLSCREEN_QUEUE_BG_CLASS,
                "sticky top-0 z-10 pt-1 pb-1",
              )}
            >
              <div className="flex items-center justify-between px-2 pt-1">
                <h3 className="text-xs font-semibold text-foreground/70 uppercase tracking-wider">
                  {t("fullscreen.queueContinue")}
                </h3>
              </div>
              <QueueSourceLabel sourceName={remoteSourceName} />
            </div>

            <DndContext
              sensors={sensors}
              collisionDetection={closestCenter}
              modifiers={[restrictToVerticalAxis]}
              onDragStart={handleUpcomingDragStart}
              onDragEnd={handleUpcomingDragEnd}
              onDragCancel={handleDragCancel}
            >
              <SortableContext
                items={upcomingSortableItems}
                strategy={verticalListSortingStrategy}
              >
                {upcomingContext.length > 0 &&
                  upcomingContext.map((song, idx) => {
                    const contextIdx = contextIndex + 1 + idx;
                    return (
                      <SortableQueueItem
                        key={queueRowID("context", contextIdx, song.id)}
                        id={queueRowID("context", contextIdx, song.id)}
                        queueIndex={contextIdx}
                        song={song}
                        isActive={false}
                        onPlay={() => playFromQueue(contextSongs, contextIdx)}
                        tier="context"
                        {...queueItemProps}
                      />
                    );
                  })}
              </SortableContext>
              <QueueDragOverlay
                activeItem={activeItem}
                currentSong={currentSong}
                queueItemProps={queueItemProps}
              />
            </DndContext>

            {(isRepeatOne || isRepeatAll) && !hideRepeatIndicator && (
              <RepeatIndicator
                icon={isRepeatOne ? RepeatOne : Repeat}
                label={t("fullscreen.queueRepeating")}
              />
            )}
            {isShuffleActive && !hideRepeatIndicator && (
              <RepeatIndicator
                icon={Shuffle}
                label={t("fullscreen.queueShuffling")}
              />
            )}
          </PageContent>
        )}
        <div ref={spacerRef} className="shrink-0" aria-hidden="true" />
      </div>
    </div>
  );
}

function VirtualizedQueueView({
  hiddenUserCount,
  playHistory,
  userQueueSongs,
  upcomingContext,
  currentSong,
  contextSongs,
  contextIndex,
  contextPlayedCount,
  hideModeButtons,
  hideHistory,
  hideCurrentSong,
  hideCurrentSongContent,
  hideRepeatIndicator,
  isRepeatOne,
  isRepeatAll,
  isShuffleActive,
  hasNoUpcoming,
  sourceName,
  scrollAreaClassName,
  thumbClassName,
  sensors,
  userSortableItems,
  upcomingSortableItems,
  activeItem,
  onUserDragStart,
  onUserDragEnd,
  onUpcomingDragStart,
  onUpcomingDragEnd,
  onDragCancel,
  playFromHistory,
  playFromQueue,
  playFromUserQueue,
  clearPlayHistory,
  clearUserQueue,
  onCurrentSongClick,
  t,
  queueItemProps,
  snapHaptic,
}: {
  hiddenUserCount: number;
  playHistory: ISong[];
  userQueueSongs: ISong[];
  upcomingContext: ISong[];
  currentSong: ISong | null;
  contextSongs: ISong[];
  contextIndex: number;
  contextPlayedCount: number;
  hideModeButtons: boolean;
  hideHistory: boolean;
  hideCurrentSong: boolean;
  hideCurrentSongContent: boolean;
  hideRepeatIndicator: boolean;
  isRepeatOne: boolean;
  isRepeatAll: boolean;
  isShuffleActive: boolean;
  hasNoUpcoming: boolean;
  sourceName: string | null;
  scrollAreaClassName?: string;
  thumbClassName?: string;
  sensors: ReturnType<typeof useQueueDndSensors>;
  userSortableItems: string[];
  upcomingSortableItems: string[];
  activeItem: ISong | null;
  onUserDragStart: (e: DragStartEvent) => void;
  onUserDragEnd: (e: DragEndEvent) => void;
  onUpcomingDragStart: (e: DragStartEvent) => void;
  onUpcomingDragEnd: (e: DragEndEvent) => void;
  onDragCancel: () => void;
  playFromHistory: (song: ISong) => void;
  playFromQueue: (songs: ISong[], index: number) => void;
  playFromUserQueue: (index: number) => void;
  clearPlayHistory: () => void;
  clearUserQueue: () => void;
  onCurrentSongClick?: () => void;
  t: (key: string) => string;
  queueItemProps: {
    hideDownload: boolean;
    hideDuration: boolean;
    hideDropdownButton: boolean;
    isMobile: boolean;
  };
  snapHaptic?: () => void;
}) {
  const parentRef = useRef<HTMLDivElement>(null);
  const prevSongIdRef = useRef<string | null>(null);

  const getScrollElement = useCallback(() => {
    if (!parentRef.current) return null;
    return parentRef.current.querySelector(scrollAreaViewportSelector);
  }, []);

  type VirtualItem =
    | { type: "history"; song: ISong; key: string }
    | { type: "currentSong" }
    | { type: "modeButtons" }
    | { type: "queueHeader" }
    | { type: "userQueueSong"; song: ISong; userQueueIndex: number }
    | { type: "queueDivider" }
    | { type: "continueHeader" }
    | { type: "emptyQueueMessage" }
    | { type: "upcomingSong"; song: ISong; contextIdx: number }
    | { type: "repeatIndicator"; icon: LucideIcon; label: string };

  const virtualItems = useMemo(() => {
    const items: VirtualItem[] = [];

    if (!hideHistory) {
      for (let i = playHistory.length - 1; i >= 0; i--) {
        items.push({
          type: "history",
          song: playHistory[i],
          key: `history-${playHistory[i].id}-${i}`,
        });
      }
    }

    if (!hideCurrentSong) {
      items.push({ type: "currentSong" });
    }

    if (!hideModeButtons) {
      items.push({ type: "modeButtons" });
    }

    const filteredUserQueueSongs = userQueueSongs.slice(hiddenUserCount);

    if (filteredUserQueueSongs.length > 0) {
      items.push({ type: "queueHeader" });
      for (const [offset, song] of filteredUserQueueSongs.entries()) {
        const userQueueIndex = offset + hiddenUserCount;
        items.push({
          type: "userQueueSong",
          song,
          userQueueIndex,
        });
      }
    }

    if (filteredUserQueueSongs.length > 0 && upcomingContext.length > 0) {
      items.push({ type: "queueDivider" });
    }

    if (hasNoUpcoming && !isRepeatAll) {
      items.push({ type: "emptyQueueMessage" });
    } else {
      items.push({ type: "continueHeader" });
    }

    for (let idx = 0; idx < upcomingContext.length; idx++) {
      const song = upcomingContext[idx];
      const contextIdx = contextIndex + 1 + idx;
      items.push({ type: "upcomingSong", song, contextIdx });
    }

    if (!hideRepeatIndicator) {
      if (isRepeatOne) {
        items.push({
          type: "repeatIndicator",
          icon: RepeatOne,
          label: t("fullscreen.queueRepeating"),
        });
      } else if (isRepeatAll) {
        items.push({
          type: "repeatIndicator",
          icon: Repeat,
          label: t("fullscreen.queueRepeating"),
        });
      }
      if (isShuffleActive) {
        items.push({
          type: "repeatIndicator",
          icon: Shuffle,
          label: t("fullscreen.queueShuffling"),
        });
      }
    }

    return items;
  }, [
    hiddenUserCount,
    hideHistory,
    hideCurrentSong,
    hideModeButtons,
    hideRepeatIndicator,
    playHistory,
    userQueueSongs,
    upcomingContext,
    contextIndex,
    hasNoUpcoming,
    isRepeatOne,
    isRepeatAll,
    isShuffleActive,
    t,
  ]);

  const virtualizer = useVirtualizer({
    count: virtualItems.length,
    getScrollElement,
    getItemKey: (index) => {
      const item = virtualItems[index];
      if (item?.type === "userQueueSong")
        return queueRowID("user", item.userQueueIndex, item.song.id);
      if (item?.type === "upcomingSong")
        return queueRowID("context", item.contextIdx, item.song.id);
      return item?.type === "history" ? item.key : `${item?.type}:${index}`;
    },
    estimateSize: (index) => {
      const item = virtualItems[index];
      if (!item) return 64;
      switch (item.type) {
        case "history":
        case "userQueueSong":
        case "upcomingSong":
          return 64;
        case "currentSong":
          return hideCurrentSongContent ? 1 : 56;
        case "modeButtons":
          return 40;
        case "queueHeader":
          return 36;
        case "queueDivider":
          return 20;
        case "continueHeader":
          return 52;
        case "emptyQueueMessage":
          return 48;
        case "repeatIndicator":
          return 36;
        default:
          return 64;
      }
    },
    overscan: 5,
  });

  const currentSongVirtualIndex = useMemo(() => {
    const idx = virtualItems.findIndex((item) => item.type === "currentSong");
    return idx >= 0 ? idx : -1;
  }, [virtualItems]);

  useEffect(() => {
    if (currentSong?.id && currentSong?.id !== prevSongIdRef.current) {
      prevSongIdRef.current = currentSong.id;
      if (currentSongVirtualIndex >= 0) {
        virtualizer.scrollToIndex(currentSongVirtualIndex, { align: "center" });
      }
    }
  }, [currentSong?.id, currentSongVirtualIndex, virtualizer]);

  useScrollEndListener(getScrollElement, () => {
    const scrollEl = getScrollElement();
    if (!scrollEl) return;
    if (scrollEl.scrollTop <= 1) return;
    const containerHeight = scrollEl.clientHeight;
    const scrollTop = scrollEl.scrollTop;
    const visibleVirtualItems = virtualizer.getVirtualItems();
    let visibleHistoryCount = 0;
    for (const vItem of visibleVirtualItems) {
      const item = virtualItems[vItem.index];
      if (item?.type === "history") {
        const itemTop = vItem.start;
        const itemBottom = vItem.start + vItem.size;
        if (itemTop < scrollTop + containerHeight && itemBottom > scrollTop) {
          visibleHistoryCount++;
        }
      }
    }
    if (visibleHistoryCount >= 1 && visibleHistoryCount <= 3) {
      if (currentSongVirtualIndex >= 0) {
        virtualizer.scrollToIndex(currentSongVirtualIndex, {
          align: "start",
          behavior: "smooth",
        });
        snapHaptic?.();
      }
    }
  }, [
    currentSongVirtualIndex,
    virtualizer,
    getScrollElement,
    snapHaptic,
    virtualItems,
  ]);

  if (virtualItems.length === 0) {
    return (
      <div className="flex flex-1 flex-col h-full min-w-0 items-center justify-center">
        <span className="text-foreground/70">{t("fullscreen.emptyQueue")}</span>
      </div>
    );
  }

  return (
    <>
      <DndContext
        sensors={sensors}
        collisionDetection={closestCenter}
        modifiers={[restrictToVerticalAxis]}
        onDragStart={onUserDragStart}
        onDragEnd={onUserDragEnd}
        onDragCancel={onDragCancel}
      >
        <SortableContext
          items={userSortableItems}
          strategy={verticalListSortingStrategy}
        >
          <DndContext
            sensors={sensors}
            collisionDetection={closestCenter}
            modifiers={[restrictToVerticalAxis]}
            onDragStart={onUpcomingDragStart}
            onDragEnd={onUpcomingDragEnd}
            onDragCancel={onDragCancel}
          >
            <SortableContext
              items={upcomingSortableItems}
              strategy={verticalListSortingStrategy}
            >
              <ScrollArea
                ref={parentRef}
                type="always"
                className={cn(
                  scrollAreaClassName ?? "w-full h-full overflow-auto",
                  FULLSCREEN_QUEUE_BG_CLASS,
                )}
                thumbClassName={thumbClassName}
                data-vaul-no-drag
              >
                <div
                  className="px-2"
                  style={{
                    height: `${virtualizer.getTotalSize()}px`,
                    width: "100%",
                    position: "relative",
                  }}
                >
                  {virtualizer.getVirtualItems().map((virtualRow) => {
                    const item = virtualItems[virtualRow.index];
                    if (!item) return null;

                    return (
                      <div
                        key={virtualRow.key}
                        style={{
                          position: "absolute",
                          top: 0,
                          left: 0,
                          width: "100%",
                          height: `${virtualRow.size}px`,
                          transform: `translateY(${virtualRow.start}px)`,
                        }}
                      >
                        {item.type === "history" && (
                          <QueueItemRow
                            song={item.song}
                            isActive={currentSong?.id === item.song.id}
                            onPlay={() => playFromHistory(item.song)}
                            tier="context"
                            {...queueItemProps}
                          />
                        )}

                        {item.type === "currentSong" && (
                          <div
                            data-current-song
                            className={cn(
                              hideCurrentSongContent
                                ? "h-px overflow-hidden"
                                : "px-0 pt-4 pb-1",
                            )}
                            aria-hidden={hideCurrentSongContent || undefined}
                          >
                            {!hideCurrentSongContent && (
                              <QueueCurrentSong onClick={onCurrentSongClick} />
                            )}
                          </div>
                        )}

                        {item.type === "modeButtons" && (
                          <div className="pt-1 pb-1">
                            <QueueModeButtons />
                          </div>
                        )}

                        {item.type === "queueHeader" && (
                          <div className="flex items-center justify-between px-2 py-1">
                            <h3 className="text-xs font-semibold text-foreground/70 uppercase tracking-wider">
                              Queue
                            </h3>
                            <Button
                              variant="ghost"
                              size="sm"
                              className="h-6 px-2 text-xs text-foreground/50 hover-supported:text-foreground"
                              onClick={clearUserQueue}
                            >
                              {t("generic.clear")}
                            </Button>
                          </div>
                        )}

                        {item.type === "userQueueSong" && (
                          <SortableQueueItem
                            id={queueRowID(
                              "user",
                              item.userQueueIndex,
                              item.song.id,
                            )}
                            queueIndex={item.userQueueIndex}
                            song={item.song}
                            isActive={false}
                            onPlay={() =>
                              playFromUserQueue(item.userQueueIndex)
                            }
                            tier="user"
                            {...queueItemProps}
                          />
                        )}

                        {item.type === "queueDivider" && (
                          <div className="flex items-center gap-2 px-1 py-0.5 mb-0.5">
                            <div className="h-px flex-1 bg-foreground/10" />
                            <span className="text-[10px] font-medium text-foreground/40 uppercase tracking-wider whitespace-nowrap">
                              {t("fullscreen.queueContinue")}
                            </span>
                            <div className="h-px flex-1 bg-foreground/10" />
                          </div>
                        )}

                        {item.type === "continueHeader" && (
                          <div>
                            <div className="flex items-center justify-between px-2 pt-1">
                              <h3 className="text-xs font-semibold text-foreground/70 uppercase tracking-wider">
                                {t("fullscreen.queueContinue")}
                              </h3>
                            </div>
                            <QueueSourceLabel sourceName={sourceName} />
                          </div>
                        )}

                        {item.type === "emptyQueueMessage" && (
                          <div>
                            <div className="flex items-center justify-center py-4">
                              <span className="text-foreground/50 text-xs">
                                {t("fullscreen.emptyQueue")}
                              </span>
                            </div>
                          </div>
                        )}

                        {item.type === "upcomingSong" && (
                          <SortableQueueItem
                            id={queueRowID(
                              "context",
                              item.contextIdx,
                              item.song.id,
                            )}
                            queueIndex={item.contextIdx}
                            song={item.song}
                            isActive={false}
                            onPlay={() =>
                              playFromQueue(contextSongs, item.contextIdx)
                            }
                            tier="context"
                            {...queueItemProps}
                          />
                        )}

                        {item.type === "repeatIndicator" && (
                          <RepeatIndicator
                            icon={item.icon}
                            label={item.label}
                          />
                        )}
                      </div>
                    );
                  })}
                </div>
              </ScrollArea>
            </SortableContext>
          </DndContext>
        </SortableContext>
      </DndContext>
      <QueueDragOverlay
        activeItem={activeItem}
        currentSong={currentSong}
        queueItemProps={queueItemProps}
      />
    </>
  );
}

function RepeatIndicator({
  icon: Icon,
  label,
}: {
  icon: LucideIcon;
  label: string;
}) {
  return (
    <div className="flex items-center justify-center gap-2 py-2 opacity-30 select-none">
      <Icon size={14} />
      <span className="text-xs font-medium uppercase tracking-widest">
        {label}
      </span>
    </div>
  );
}

function UserQueueSection({
  hiddenUserCount,
  userQueueSongs,
  userSortableItems,
  currentSong,
  sensors,
  onDragStart,
  onDragEnd,
  onDragCancel,
  clearUserQueue,
  activeItem,
  onPlaySong,
  t,
  sticky = false,
  queueItemProps,
}: {
  hiddenUserCount: number;
  userQueueSongs: ISong[];
  userSortableItems: string[];
  currentSong: ISong | null;
  sensors: ReturnType<typeof useQueueDndSensors>;
  onDragStart: (e: DragStartEvent) => void;
  onDragEnd: (e: DragEndEvent) => void;
  onDragCancel: () => void;
  clearUserQueue: () => void;
  activeItem: ISong | null;
  onPlaySong: (userQueueIndex: number) => void;
  t: (key: string) => string;
  sticky?: boolean;
  queueItemProps: {
    hideDownload: boolean;
    hideDuration: boolean;
    hideDropdownButton: boolean;
    isMobile: boolean;
  };
}) {
  const filteredUserQueueSongs = userQueueSongs.slice(hiddenUserCount);

  if (filteredUserQueueSongs.length === 0) return null;

  return (
    <DndContext
      sensors={sensors}
      collisionDetection={closestCenter}
      modifiers={[restrictToVerticalAxis]}
      onDragStart={onDragStart}
      onDragEnd={onDragEnd}
      onDragCancel={onDragCancel}
    >
      <SortableContext
        items={userSortableItems}
        strategy={verticalListSortingStrategy}
      >
        <div className="pt-1">
          <div
            className={cn(
              sticky && `${FULLSCREEN_QUEUE_BG_CLASS} sticky top-0 z-10`,
              "flex items-center justify-between px-2 py-1",
            )}
          >
            <h3 className="text-xs font-semibold text-foreground/70 uppercase tracking-wider">
              Queue
            </h3>
            <Button
              variant="ghost"
              size="sm"
              className="h-6 px-2 text-xs text-foreground/50 hover-supported:text-foreground"
              onClick={clearUserQueue}
            >
              {t("generic.clear")}
            </Button>
          </div>
          {filteredUserQueueSongs.map((song, offset) => {
            const userQueueIndex = offset + hiddenUserCount;
            return (
              <SortableQueueItem
                key={queueRowID("user", userQueueIndex, song.id)}
                id={queueRowID("user", userQueueIndex, song.id)}
                queueIndex={userQueueIndex}
                song={song}
                isActive={false}
                onPlay={() => onPlaySong(userQueueIndex)}
                tier="user"
                {...queueItemProps}
              />
            );
          })}
        </div>
      </SortableContext>
      <QueueDragOverlay
        activeItem={activeItem}
        currentSong={currentSong}
        queueItemProps={queueItemProps}
      />
    </DndContext>
  );
}

const restrictToVerticalAxis: Modifier = ({ transform }) => ({
  ...transform,
  x: 0,
});

const QUEUE_DROP_ANIMATION: DropAnimation = {
  duration: 160,
  easing: "cubic-bezier(0.2, 0, 0, 1)",
};

function QueueDragOverlay({
  activeItem,
  currentSong,
  queueItemProps,
}: {
  activeItem: ISong | null;
  currentSong: ISong | null;
  queueItemProps: {
    hideDownload: boolean;
    hideDuration: boolean;
    hideDropdownButton: boolean;
    isMobile: boolean;
  };
}) {
  return createPortal(
    <DragOverlay dropAnimation={QUEUE_DROP_ANIMATION}>
      {activeItem && (
        <div className="rounded-md bg-foreground/12 backdrop-blur-md shadow-[0_8px_24px_rgba(0,0,0,0.28)] ring-1 ring-foreground/12">
          <QueueItemRow
            song={activeItem}
            isActive={currentSong?.id === activeItem.id}
            onPlay={() => {}}
            isDragOverlay
            {...queueItemProps}
          />
        </div>
      )}
    </DragOverlay>,
    document.body,
  );
}

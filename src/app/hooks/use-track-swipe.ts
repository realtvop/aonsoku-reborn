import {
  type AnimationPlaybackControls,
  animate,
  type MotionValue,
  useMotionValue,
} from "framer-motion";
import {
  type MouseEvent,
  type PointerEvent,
  type RefObject,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { useHaptic } from "@/app/hooks/use-haptic";
import type { ISong } from "@/types/responses/song";

/** The space between two songs' titles while they slide, as on iOS. */
export const TRACK_SWIPE_SPACING = 32;

/** How far a drag goes before it counts as a swipe. */
const MIN_DISTANCE = 8;
/** How much of a drag shows when there is no song in its direction. */
const RUBBER_BAND = 0.12;
/** About the time SwiftUI's prediction of a drag's end looks ahead. */
const PROJECTION_SECONDS = 0.25;
/** The time the last pointer moves are read over for a release's velocity. */
const VELOCITY_WINDOW_MS = 100;
/** How long a settled swipe shows the next song before the player catches up. */
const SETTLE_MS = 240;
const SETTLE_GRACE_MS = 600;

/** Pointers that start on these keep their own gestures. */
const IGNORED_TARGETS = '[role="slider"], [data-track-swipe-ignore]';

export interface TrackSwipeSongs {
  previous: ISong | null;
  current: ISong | undefined;
  next: ISong | null;
}

/** What the titles need to slide: the offset and the songs on show. */
export interface TrackSwipeStrip extends TrackSwipeSongs {
  x: MotionValue<number>;
  viewportRef: RefObject<HTMLDivElement>;
}

type SwipeDirection = "next" | "previous";

interface PointerSample {
  time: number;
  x: number;
}

interface SwipeGesture {
  pointerId: number;
  startX: number;
  startY: number;
  isHorizontal: boolean;
  samples: PointerSample[];
}

interface UseTrackSwipeOptions extends TrackSwipeSongs {
  enabled: boolean;
  onNext: () => void;
  onPrevious: () => void;
}

function swipeThreshold(width: number) {
  return Math.min(Math.max(width * 0.24, 36), 72);
}

function releaseVelocity(samples: PointerSample[]) {
  const last = samples[samples.length - 1];
  const first = samples.find(
    (sample) => last.time - sample.time <= VELOCITY_WINDOW_MS,
  );
  if (!first || last.time - first.time < 1) return 0;
  return ((last.x - first.x) / (last.time - first.time)) * 1000;
}

/**
 * Pages to the next or previous song by sliding the bar's titles sideways
 * with a finger or a pen, as the iOS mini player and iPad bar do
 * (`PlayerTrackSwipe`). The songs are frozen while the titles move, so the
 * song that slides in stays on show until the player has moved to it.
 */
export function useTrackSwipe({
  previous,
  current,
  next,
  enabled,
  onNext,
  onPrevious,
}: UseTrackSwipeOptions) {
  const x = useMotionValue(0);
  const viewportRef = useRef<HTMLDivElement>(null);
  const { trigger: haptic } = useHaptic();
  const [frozen, setFrozen] = useState<TrackSwipeSongs | null>(null);

  const liveRef = useRef<TrackSwipeSongs>({ previous, current, next });
  liveRef.current = { previous, current, next };
  const callbacksRef = useRef({ onNext, onPrevious, haptic });
  callbacksRef.current = { onNext, onPrevious, haptic };

  const frozenRef = useRef<TrackSwipeSongs | null>(null);
  const gestureRef = useRef<SwipeGesture | null>(null);
  const armedRef = useRef<SwipeDirection | null>(null);
  const settlingRef = useRef(false);
  const suppressClickRef = useRef(false);
  const jumpAfterThawRef = useRef(false);
  const animationRef = useRef<AnimationPlaybackControls | null>(null);
  const timersRef = useRef<number[]>([]);

  const pageWidth = useCallback(
    () => Math.max(viewportRef.current?.offsetWidth ?? 0, 1),
    [],
  );

  const freeze = useCallback((songs: TrackSwipeSongs | null) => {
    frozenRef.current = songs;
    setFrozen(songs);
  }, []);

  const clearTimers = useCallback(() => {
    for (const timer of timersRef.current) window.clearTimeout(timer);
    timersRef.current = [];
  }, []);

  const reset = useCallback(
    (animated: boolean, velocity = 0) => {
      armedRef.current = null;
      animationRef.current?.stop();
      animationRef.current = null;
      if (animated) {
        animationRef.current = animate(x, 0, {
          type: "spring",
          visualDuration: 0.22,
          bounce: 0.08,
          velocity,
        });
      } else if (frozenRef.current) {
        // The offset returns to rest in the same paint as the live songs.
        jumpAfterThawRef.current = true;
      } else {
        x.jump(0);
      }
      freeze(null);
    },
    [freeze, x],
  );

  useLayoutEffect(() => {
    if (frozen || !jumpAfterThawRef.current) return;
    jumpAfterThawRef.current = false;
    x.jump(0);
  }, [frozen, x]);

  const settle = useCallback(
    (direction: SwipeDirection, destination: ISong, velocity: number) => {
      settlingRef.current = true;
      const stride = pageWidth() + TRACK_SWIPE_SPACING;
      animationRef.current?.stop();
      animationRef.current = animate(
        x,
        direction === "next" ? -stride : stride,
        { type: "spring", visualDuration: 0.24, bounce: 0.05, velocity },
      );

      const finish = () => {
        clearTimers();
        settlingRef.current = false;
        reset(false);
      };
      timersRef.current.push(
        window.setTimeout(() => {
          if (liveRef.current.current?.id === destination.id) {
            finish();
            return;
          }
          timersRef.current.push(window.setTimeout(finish, SETTLE_GRACE_MS));
        }, SETTLE_MS),
      );

      if (direction === "next") callbacksRef.current.onNext();
      else callbacksRef.current.onPrevious();
    },
    [clearTimers, pageWidth, reset, x],
  );

  const onPointerDown = useCallback(
    (event: PointerEvent<HTMLElement>) => {
      suppressClickRef.current = false;
      if (!enabled || settlingRef.current) return;
      if (event.pointerType === "mouse" || !event.isPrimary) return;
      if (
        event.target instanceof Element &&
        event.target.closest(IGNORED_TARGETS)
      ) {
        return;
      }

      gestureRef.current = {
        pointerId: event.pointerId,
        startX: event.clientX,
        startY: event.clientY,
        isHorizontal: false,
        samples: [{ time: event.timeStamp, x: event.clientX }],
      };
    },
    [enabled],
  );

  const onPointerMove = useCallback(
    (event: PointerEvent<HTMLElement>) => {
      const gesture = gestureRef.current;
      if (!gesture || gesture.pointerId !== event.pointerId) return;

      const dx = event.clientX - gesture.startX;
      const dy = event.clientY - gesture.startY;

      if (!gesture.isHorizontal) {
        if (Math.hypot(dx, dy) < MIN_DISTANCE) return;
        if (Math.abs(dx) <= Math.abs(dy)) {
          // A vertical drag belongs to the page.
          gestureRef.current = null;
          return;
        }
        gesture.isHorizontal = true;
        suppressClickRef.current = true;
        try {
          event.currentTarget.setPointerCapture(event.pointerId);
        } catch {
          // The pointer may already be gone.
        }
      }

      gesture.samples.push({ time: event.timeStamp, x: event.clientX });
      if (gesture.samples.length > 12) gesture.samples.shift();

      if (Math.abs(dx) <= Math.abs(dy)) return;

      let songs = frozenRef.current;
      if (!songs) {
        songs = { ...liveRef.current };
        freeze(songs);
        animationRef.current?.stop();
        animationRef.current = null;
      }

      const direction: SwipeDirection = dx < 0 ? "next" : "previous";
      const hasDestination =
        direction === "next" ? !!songs.next : !!songs.previous;
      const width = pageWidth();
      const stride = width + TRACK_SWIPE_SPACING;
      const limited = Math.min(Math.max(dx, -stride), stride);
      x.set(hasDestination ? limited : limited * RUBBER_BAND);

      const crossed = hasDestination && Math.abs(dx) >= swipeThreshold(width);
      if (!crossed) {
        armedRef.current = null;
      } else if (armedRef.current !== direction) {
        armedRef.current = direction;
        callbacksRef.current.haptic?.("light");
      }
    },
    [freeze, pageWidth, x],
  );

  const endGesture = useCallback(
    (event: PointerEvent<HTMLElement>, isCancelled: boolean) => {
      const gesture = gestureRef.current;
      if (!gesture || gesture.pointerId !== event.pointerId) return;
      gestureRef.current = null;
      if (!gesture.isHorizontal) return;

      gesture.samples.push({ time: event.timeStamp, x: event.clientX });
      const velocity = releaseVelocity(gesture.samples);
      const dx = event.clientX - gesture.startX;
      const dy = event.clientY - gesture.startY;
      const songs = frozenRef.current;
      const direction: SwipeDirection = dx < 0 ? "next" : "previous";
      const destination = direction === "next" ? songs?.next : songs?.previous;

      if (isCancelled || !destination || Math.abs(dx) <= Math.abs(dy)) {
        reset(true, velocity);
        return;
      }

      const width = pageWidth();
      const distance = Math.abs(dx);
      const projectedDistance = Math.abs(dx + velocity * PROJECTION_SECONDS);
      const commits =
        distance >= swipeThreshold(width) ||
        (distance >= 12 && projectedDistance >= Math.max(width * 0.65, 60));
      if (!commits) {
        reset(true, velocity);
        return;
      }

      if (armedRef.current !== direction) {
        callbacksRef.current.haptic?.("light");
      }
      armedRef.current = null;
      settle(direction, destination, velocity);
    },
    [pageWidth, reset, settle],
  );

  const onPointerUp = useCallback(
    (event: PointerEvent<HTMLElement>) => endGesture(event, false),
    [endGesture],
  );

  const onPointerCancel = useCallback(
    (event: PointerEvent<HTMLElement>) => endGesture(event, true),
    [endGesture],
  );

  /** A swipe that starts on a link or the artwork must not also tap it. */
  const onClickCapture = useCallback((event: MouseEvent<HTMLElement>) => {
    if (!suppressClickRef.current) return;
    suppressClickRef.current = false;
    event.preventDefault();
    event.stopPropagation();
  }, []);

  // A song that changes under a finger, or a swipe that is switched off,
  // starts over from the live songs.
  const currentId = current?.id;
  useEffect(() => {
    if (!enabled || !currentId) gestureRef.current = null;
    if (settlingRef.current || !frozenRef.current) return;
    reset(false);
  }, [currentId, enabled, reset]);

  useEffect(
    () => () => {
      clearTimers();
      animationRef.current?.stop();
    },
    [clearTimers],
  );

  const strip = useMemo<TrackSwipeStrip>(
    () => ({
      x,
      viewportRef,
      ...(frozen ?? { previous, current, next }),
    }),
    [x, frozen, previous, current, next],
  );

  const handlers = useMemo(
    () => ({
      onPointerDown,
      onPointerMove,
      onPointerUp,
      onPointerCancel,
      onClickCapture,
    }),
    [
      onPointerDown,
      onPointerMove,
      onPointerUp,
      onPointerCancel,
      onClickCapture,
    ],
  );

  return { strip, handlers };
}

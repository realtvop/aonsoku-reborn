/**
 * The full player while it is pulled down, after iOS
 * (`PlayerDismissGesture`, `NowPlayingPresentation`): a pull of 100 points
 * closes it; its top corners round from square to 32 points over the first
 * 96 points, as on a screen without rounded corners; and once it has come
 * 70% of the way down it fades. The cover keeps its own way back to the
 * player bar (artwork-flight.ts).
 */

import { createContext, useContext } from "react";

/** How far a pull goes to close the player. */
export const DISMISS_DISTANCE = 100;
/** A shorter pull still closes it when it is let go this fast, in px/ms. */
const FLICK_DISTANCE = 12;
const FLICK_VELOCITY = 0.5;
/** How far a touch goes before it counts as a pull or a scroll. */
const TOUCH_SLOP = 4;
/** The last part of a pull its speed is measured over. */
const VELOCITY_WINDOW_MS = 100;
/** Controls in a row keep their own touches. */
const INTERACTIVE = "button, a, input, select, textarea, [role='button']";
/** vaul's own share of the drawer's height, kept for very short windows. */
const MAX_CLOSE_THRESHOLD = 0.25;

const CORNER_RADIUS = 32;
const CORNER_DISTANCE = 96;
/** The share of the way down still to go when the player starts to fade. */
const FADE_START = 0.3;
/** vaul's own easing for the drawer's way back up. */
const SETTLE_EASING = "cubic-bezier(0.32, 0.72, 0, 1)";
const SQUARE_CORNERS = "inset(0px round 0px)";

const settling = new WeakMap<HTMLElement, Animation>();

function cornersOf(radius: number) {
  return `inset(0px round ${radius}px ${radius}px 0px 0px)`;
}

function stopSettling(drawer: HTMLElement) {
  settling.get(drawer)?.cancel();
  settling.delete(drawer);
}

/** vaul's `closeThreshold` for a pull of `DISMISS_DISTANCE`. */
export function getDismissThreshold() {
  return Math.min(MAX_CLOSE_THRESHOLD, DISMISS_DISTANCE / window.innerHeight);
}

/** Shapes the player for a pull of `distance` pixels. */
export function pullPlayer(drawer: HTMLElement, distance: number) {
  stopSettling(drawer);
  const pulled = Math.max(distance, 0);
  const radius = Math.min(
    CORNER_RADIUS,
    (pulled / CORNER_DISTANCE) * CORNER_RADIUS,
  );
  // iOS's LateFadeOpacity: opaque until 30% of the way is left.
  const left = 1 - Math.min(pulled / Math.max(window.innerHeight, 1), 1);
  const opacity = Math.min(left / FADE_START, 1);
  // A clip rather than a radius, so it cuts what is drawn inside too.
  drawer.style.clipPath = cornersOf(radius);
  if (opacity < 1) drawer.style.opacity = `${opacity}`;
  else drawer.style.removeProperty("opacity");
}

/** Gives the player its shape at rest at once. */
export function restorePlayer(drawer: HTMLElement) {
  stopSettling(drawer);
  drawer.style.removeProperty("clip-path");
  drawer.style.removeProperty("opacity");
}

/** Takes the player back to its shape at rest as the drawer goes back up. */
export function settlePlayer(drawer: HTMLElement, durationMs: number) {
  const { clipPath, opacity } = drawer.style;
  restorePlayer(drawer);
  if (!clipPath && !opacity) return;
  const animation = drawer.animate(
    [
      { clipPath: clipPath || SQUARE_CORNERS, opacity: opacity || 1 },
      { clipPath: SQUARE_CORNERS, opacity: 1 },
    ],
    { duration: durationMs, easing: SETTLE_EASING },
  );
  settling.set(drawer, animation);
  animation.onfinish = () => {
    if (settling.get(drawer) === animation) settling.delete(drawer);
  };
}

/** iOS's rule for a pull that is let go `distance` pixels down. */
export function shouldDismissPull(distance: number, velocity: number) {
  return (
    distance > DISMISS_DISTANCE ||
    (distance > FLICK_DISTANCE && velocity > FLICK_VELOCITY)
  );
}

/** Pulls the player down from a place vaul does not drag it from. */
export interface PlayerPull {
  /** Whether the player can be pulled now. */
  canStart(): boolean;
  /** Moves the player `distance` pixels down. */
  move(distance: number): void;
  /** Lets the player go: it closes, or it goes back up. */
  end(close: boolean): void;
}

export const PlayerPullContext = createContext<PlayerPull | null>(null);

export function usePlayerPull() {
  return useContext(PlayerPullContext);
}

interface TouchPull {
  id: number;
  startX: number;
  startY: number;
  pulling: boolean;
  /** Recent positions, for the speed it is let go at. */
  samples: { time: number; y: number }[];
}

/**
 * Lets a touch on `element` that goes down more than sideways pull the
 * player instead of scrolling, when `pull` allows it as the touch starts.
 * Returns what stops listening.
 */
export function listenForTouchPull(element: HTMLElement, pull: PlayerPull) {
  let gesture: TouchPull | null = null;

  const touchOf = (event: TouchEvent, id: number) =>
    Array.from(event.changedTouches).find((touch) => touch.identifier === id);

  const onStart = (event: TouchEvent) => {
    gesture = null;
    if (event.touches.length !== 1 || !pull.canStart()) return;
    if (event.target instanceof Element && event.target.closest(INTERACTIVE)) {
      return;
    }
    const touch = event.touches[0];
    gesture = {
      id: touch.identifier,
      startX: touch.clientX,
      startY: touch.clientY,
      pulling: false,
      samples: [{ time: event.timeStamp, y: touch.clientY }],
    };
  };

  const onMove = (event: TouchEvent) => {
    if (!gesture) return;
    const touch = touchOf(event, gesture.id);
    if (!touch) return;
    const dx = touch.clientX - gesture.startX;
    const dy = touch.clientY - gesture.startY;
    if (!gesture.pulling) {
      if (Math.max(Math.abs(dx), Math.abs(dy)) < TOUCH_SLOP) return;
      // A touch going sideways or up, or one the browser already scrolls
      // with, stays a scroll.
      if (dy <= Math.abs(dx) || !event.cancelable) {
        gesture = null;
        return;
      }
      gesture.pulling = true;
    }
    event.preventDefault();
    const { samples } = gesture;
    samples.push({ time: event.timeStamp, y: touch.clientY });
    while (
      samples.length > 2 &&
      event.timeStamp - samples[0].time > VELOCITY_WINDOW_MS
    ) {
      samples.shift();
    }
    pull.move(Math.max(dy, 0));
  };

  const onEnd = (event: TouchEvent) => {
    if (!gesture) return;
    const touch = touchOf(event, gesture.id);
    if (!touch) return;
    const ended = gesture;
    gesture = null;
    if (!ended.pulling) return;
    if (event.type === "touchcancel") {
      pull.end(false);
      return;
    }
    // The pull is not a tap on the row as well.
    if (event.cancelable) event.preventDefault();
    const first = ended.samples[0];
    const elapsed = event.timeStamp - first.time;
    const velocity = elapsed > 0 ? (touch.clientY - first.y) / elapsed : 0;
    const distance = Math.max(touch.clientY - ended.startY, 0);
    pull.end(shouldDismissPull(distance, velocity));
  };

  element.addEventListener("touchstart", onStart, { passive: true });
  element.addEventListener("touchmove", onMove, { passive: false });
  element.addEventListener("touchend", onEnd, { passive: false });
  element.addEventListener("touchcancel", onEnd);
  return () => {
    element.removeEventListener("touchstart", onStart);
    element.removeEventListener("touchmove", onMove);
    element.removeEventListener("touchend", onEnd);
    element.removeEventListener("touchcancel", onEnd);
    if (gesture?.pulling) pull.end(false);
    gesture = null;
  };
}

/**
 * The full player while it is pulled down, after iOS
 * (`PlayerDismissGesture`, `NowPlayingPresentation`): a pull of 100 points
 * closes it; its top corners round from square to 32 points over the first
 * 96 points, as on a screen without rounded corners; and once it has come
 * 70% of the way down it fades. The cover keeps its own way back to the
 * player bar (artwork-flight.ts).
 */

/** How far a pull goes to close the player. */
export const DISMISS_DISTANCE = 100;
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

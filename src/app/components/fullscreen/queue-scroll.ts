/**
 * How the mobile player's queue scrolls, after iOS's compact queue
 * (`QueueScrollAnchors`, `QueueHeaderTrackingReader`). It rests in one of
 * three places: with the current song at the top, its cover 8 pixels below
 * the edge; with that song just scrolled away, so what plays next starts at
 * the top; or, when there is a history, with the current song just below the
 * bottom edge. A scroll that ends within 44 pixels of one of them is drawn to
 * it over 0.38 seconds. Between the history and the current song, as on iOS,
 * a scroll that moved no more than 44 pixels from where the queue rested goes
 * back there and a longer one moves on to the other place, so the current
 * song never stays partly showing below the history.
 */

/** How far into its row the current song's cover starts. */
const COVER_INSET = 8;
const SNAP_DISTANCE = 44;
/** Closer than this counts as being there already. */
const SETTLED_DISTANCE = 0.75;
const SNAP_DURATION_MS = 380;

export type QueueAnchor = "current" | "upcoming" | "history";

/** The scroll positions the queue rests at. */
export interface QueueAnchors {
  current: number;
  upcoming: number;
  /** Only with a history. */
  history?: number;
}

/** Where `element` starts in `container`'s scrolled content. */
function contentTop(container: HTMLElement, element: HTMLElement) {
  return (
    element.getBoundingClientRect().top -
    container.getBoundingClientRect().top +
    container.scrollTop
  );
}

/** Where the queue rests; `row` is the current song's row. */
export function getQueueAnchors(
  container: HTMLElement,
  row: HTMLElement,
  hasHistory: boolean,
): QueueAnchors {
  const top = contentTop(container, row);
  const maximum = Math.max(container.scrollHeight - container.clientHeight, 0);
  const clamp = (offset: number) => Math.min(Math.max(offset, 0), maximum);
  return {
    current: clamp(top),
    upcoming: clamp(top + row.offsetHeight),
    history: hasHistory
      ? clamp(top + COVER_INSET - container.clientHeight)
      : undefined,
  };
}

/**
 * The place a scroll that ended at `offset` is drawn to, if any. `rest` is
 * the offset the queue last rested at.
 */
export function getSnapAnchor(
  anchors: QueueAnchors,
  offset: number,
  rest: number,
): QueueAnchor | null {
  const { current, history } = anchors;
  const distanceTo = (anchor: QueueAnchor) =>
    Math.abs((anchors[anchor] ?? Number.POSITIVE_INFINITY) - offset);

  // Past the place below it, the history scrolls freely.
  if (history !== undefined && offset <= history) return null;

  let anchor: QueueAnchor;
  if (history !== undefined && offset < current) {
    if (rest <= history + SETTLED_DISTANCE) {
      anchor = offset - history <= SNAP_DISTANCE ? "history" : "current";
    } else if (rest >= current - SETTLED_DISTANCE) {
      anchor = current - offset <= SNAP_DISTANCE ? "current" : "history";
    } else {
      anchor = current - offset <= offset - history ? "current" : "history";
    }
  } else {
    anchor = "current";
    for (const other of ["upcoming", "history"] as const) {
      if (distanceTo(other) < distanceTo(anchor)) anchor = other;
    }
    if (distanceTo(anchor) > SNAP_DISTANCE) return null;
  }
  return distanceTo(anchor) > SETTLED_DISTANCE ? anchor : null;
}

/**
 * Scrolls `container` to `target()` over 0.38 seconds, eased as on iOS. The
 * target is read on every frame, so the scroll follows a queue that changes
 * meanwhile. Returns what stops it early, or null when Reduce Motion has it
 * done at once; `onEnd` is only called after a scroll that took its time.
 */
export function animateQueueScroll(
  container: HTMLElement,
  target: () => number,
  onEnd: () => void,
): (() => void) | null {
  if (window.matchMedia?.("(prefers-reduced-motion: reduce)").matches) {
    container.scrollTop = target();
    return null;
  }

  const start = container.scrollTop;
  const startedAt = performance.now();
  let frame = 0;
  const step = (now: number) => {
    const progress = Math.min(
      Math.max((now - startedAt) / SNAP_DURATION_MS, 0),
      1,
    );
    const eased = progress * progress * (3 - 2 * progress);
    container.scrollTop = start + (target() - start) * eased;
    if (progress < 1) frame = requestAnimationFrame(step);
    else onEnd();
  };
  frame = requestAnimationFrame(step);
  return () => cancelAnimationFrame(frame);
}

/**
 * Gives the queue the room iOS's has: enough after the current song for it
 * to reach the top, and enough before a short history for the current song
 * to go below the bottom edge.
 */
export function fitQueueSpacers(
  container: HTMLElement,
  row: HTMLElement,
  endSpacer: HTMLElement,
  historyPad: HTMLElement | null,
) {
  if (historyPad) {
    const applied = historyPad.offsetHeight;
    const coverTop = contentTop(container, row) + COVER_INSET - applied;
    const height = Math.max(container.clientHeight - coverTop, 0);
    if (Math.abs(height - applied) > 0.5) {
      historyPad.style.height = `${height}px`;
    }
  }

  let below = 0;
  let counting = false;
  for (const child of container.children) {
    if (child === row) counting = true;
    if (!counting || child === endSpacer || !(child instanceof HTMLElement)) {
      continue;
    }
    if (child.offsetParent === null) continue;
    if (getComputedStyle(child).position === "fixed") continue;
    below += child.offsetHeight;
  }
  endSpacer.style.height = `${Math.max(container.clientHeight - below, 0)}px`;
}

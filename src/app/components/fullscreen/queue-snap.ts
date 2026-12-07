/** How far a release may stray before it carries on to the other anchor. */
export const QUEUE_SNAP_DISTANCE = 44;

export interface QueueSnapAnchors {
  /** Scroll offset that puts the current song at the top of the queue. */
  current: number;
  /** Offset that leaves the current song just below the viewport. */
  history: number | null;
}

/**
 * Where a settled scroll between History and the current song moves to, as on
 * iOS: back to where it started when it moved no more than 44px, otherwise on
 * to the other anchor, so the current song is never left half visible. Older
 * history and the upcoming songs scroll freely.
 */
export function queueSnapTarget(
  anchors: QueueSnapAnchors,
  offset: number,
  startOffset: number,
): number | null {
  const { current, history } = anchors;
  if (history === null || history >= current) return null;
  if (offset <= history || offset >= current) return null;
  let target: number;
  if (startOffset <= history + 0.75) {
    target = offset - history <= QUEUE_SNAP_DISTANCE ? history : current;
  } else if (startOffset >= current - 0.75) {
    target = current - offset <= QUEUE_SNAP_DISTANCE ? current : history;
  } else {
    target = current - offset <= offset - history ? current : history;
  }
  return Math.abs(target - offset) > 0.75 ? target : null;
}

/**
 * Measures both anchors. With `adjustPadding`, a short history first gets
 * enough leading space for the History anchor to exist; only do that while
 * the queue rests at the current song, since it moves everything below it.
 */
export function measureQueueSnapAnchors({
  container,
  el,
  leadingSpacer,
  hasHistory,
  adjustPadding = false,
}: {
  container: HTMLElement;
  el: HTMLElement;
  leadingSpacer: HTMLElement | null;
  hasHistory: boolean;
  adjustPadding?: boolean;
}): QueueSnapAnchors {
  const viewport = container.clientHeight;
  const appliedPad = leadingSpacer?.offsetHeight ?? 0;
  const top =
    el.getBoundingClientRect().top -
    container.getBoundingClientRect().top +
    container.scrollTop;
  const contentAbove = top - appliedPad;
  const pad = adjustPadding
    ? hasHistory
      ? Math.max(0, viewport - contentAbove)
      : 0
    : appliedPad;
  if (leadingSpacer && Math.abs(pad - appliedPad) > 0.5) {
    leadingSpacer.style.height = `${pad}px`;
  }
  const currentTop = contentAbove + pad;
  const maximum = Math.max(0, container.scrollHeight - viewport);
  const clamp = (value: number) => Math.min(Math.max(value, 0), maximum);
  return {
    current: clamp(currentTop),
    history: hasHistory ? clamp(currentTop - viewport) : null,
  };
}

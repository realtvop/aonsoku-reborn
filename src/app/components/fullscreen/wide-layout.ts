import type { Transition } from "framer-motion";

/**
 * The full player's two columns in a wide window, after iOS's
 * `WideNowPlayingLayout`: the playback column, at most 500 points, and the
 * lyrics or queue panel stand side by side, 32 apart and at least 40 from the
 * edges. The panel is at least as wide as it was when capped at 620, and
 * otherwise widens until both columns span 85% of the window. The playback
 * column stays in the middle while the panel is closed and slides aside for
 * it; the panel's place is kept either way.
 */
const MARGIN = 40;
const GAP = 32;
const MAX_PLAYBACK_WIDTH = 500;
const PLAYBACK_SHARE = 0.44;
const MIN_PANEL_CAP = 620;
const MAX_SPAN = 0.85;

export interface WideLayout {
  playbackWidth: number;
  panelWidth: number;
  /** The playback column's left edge while it is in the middle. */
  playbackLeft: number;
  panelLeft: number;
  /** How far the playback column moves aside for the panel. */
  splitOffset: number;
}

export function getWideLayout(width: number): WideLayout {
  const available = Math.max(0, width - 2 * MARGIN - GAP);
  const playbackWidth = Math.min(
    MAX_PLAYBACK_WIDTH,
    available * PLAYBACK_SHARE,
  );
  const span = Math.min(width - 2 * MARGIN, width * MAX_SPAN);
  const panelWidth = Math.max(
    Math.min(MIN_PANEL_CAP, available - playbackWidth),
    span - GAP - playbackWidth,
  );
  return {
    playbackWidth,
    panelWidth,
    playbackLeft: (width - playbackWidth) / 2,
    panelLeft: (width + playbackWidth + GAP) / 2 - panelWidth / 2,
    splitOffset: -(panelWidth + GAP) / 2,
  };
}

// The same widths in CSS, where 100% is the whole width.
const AVAILABLE_CSS = `(100% - ${2 * MARGIN + GAP}px)`;
const PLAYBACK_WIDTH_CSS = `min(${MAX_PLAYBACK_WIDTH}px, ${AVAILABLE_CSS} * ${PLAYBACK_SHARE})`;
const SPAN_CSS = `min(100% - ${2 * MARGIN}px, 100% * ${MAX_SPAN})`;
const PANEL_WIDTH_CSS = `max(min(${MIN_PANEL_CAP}px, ${AVAILABLE_CSS} - ${PLAYBACK_WIDTH_CSS}), ${SPAN_CSS} - ${GAP}px - ${PLAYBACK_WIDTH_CSS})`;

/** Where the middle of the playback column is while the panel is open. */
export const SPLIT_PLAYBACK_CENTER_CSS = `calc(50% - (${PANEL_WIDTH_CSS} + ${GAP}px) / 2)`;

/** The playback column's way aside and back, as on iOS. */
export const WIDE_SLIDE_TRANSITION: Transition = {
  type: "spring",
  visualDuration: 0.38,
  bounce: 0,
};

/** The panel comes and goes in place while the playback column moves. */
export const WIDE_PANEL_FADE: Transition = {
  duration: 0.24,
  ease: "easeInOut",
};

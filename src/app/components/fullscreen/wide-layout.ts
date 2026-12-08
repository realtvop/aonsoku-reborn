import type { Transition } from "framer-motion";

/**
 * The full player's two columns in a wide window, after iOS's
 * `WideNowPlayingLayout`: the playback column and the lyrics or queue panel
 * stand side by side, 32 apart, together at most 85% of the window wide and
 * at least 40 from the edges. The playback column stays in the middle while
 * the panel is closed and slides aside for it; the panel's place is kept
 * either way.
 */
const MARGIN = 40;
const GAP = 32;
const MAX_SPAN = 0.85;
const PLAYBACK_SHARE = 0.44;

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
  const span = Math.min(width - 2 * MARGIN, width * MAX_SPAN);
  const available = Math.max(0, span - GAP);
  const playbackWidth = available * PLAYBACK_SHARE;
  const panelWidth = available - playbackWidth;
  return {
    playbackWidth,
    panelWidth,
    playbackLeft: (width - playbackWidth) / 2,
    panelLeft: (width + playbackWidth + GAP) / 2 - panelWidth / 2,
    splitOffset: -(panelWidth + GAP) / 2,
  };
}

// The same widths in CSS, where 100% is the whole width.
const AVAILABLE_CSS = `(min(100% - ${2 * MARGIN}px, 100% * ${MAX_SPAN}) - ${GAP}px)`;
const PANEL_WIDTH_CSS = `${AVAILABLE_CSS} * ${1 - PLAYBACK_SHARE}`;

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

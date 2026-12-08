import type { Transition } from "framer-motion";

/**
 * The full player's two columns in a wide window: the window splits down the
 * middle, the playback column, at most 500 points, stands in the middle of
 * the left half, and the lyrics or queue panel fills the right half from 16
 * past the middle to 85% of the window, at least 40 from its edge. While the
 * panel is closed the playback column stays in the middle of the window and
 * slides aside for it; the panel's place is kept either way.
 */
const MARGIN = 40;
const GAP = 32;
const MAX_PLAYBACK_WIDTH = 500;
const PLAYBACK_SHARE = 0.44;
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
  const panelRight = Math.min(width - MARGIN, (width * (1 + MAX_SPAN)) / 2);
  const panelLeft = width / 2 + GAP / 2;
  return {
    playbackWidth,
    panelWidth: Math.max(0, panelRight - panelLeft),
    playbackLeft: (width - playbackWidth) / 2,
    panelLeft,
    splitOffset: -width / 4,
  };
}

/** Where the middle of the playback column is while the panel is open. */
export const SPLIT_PLAYBACK_CENTER_CSS = "25%";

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

/**
 * Horizontal shelves follow the native iOS Home shelves: tiles keep a fixed
 * width, so the next one peeks in at the edge, sit 12px apart, scroll freely
 * and run past the page margins to the window edges (`.shelf-bleed`).
 */
export const shelfScrollerClassName =
  "shelf-bleed flex gap-3 overflow-x-auto scroll-smooth no-scrollbar";

/** 160px tiles in compact windows and 180px ones from the tablet width. */
export const shelfTileClassName = "shrink-0 w-40 md:w-[180px]";

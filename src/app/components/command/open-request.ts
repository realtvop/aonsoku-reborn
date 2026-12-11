const OPEN_REQUEST_EVENT = "aonsoku:command-menu-open";

/** Asks the command menu (Search) to open, as its shortcut does. */
export function requestCommandMenuOpen() {
  window.dispatchEvent(new Event(OPEN_REQUEST_EVENT));
}

/** Calls `open` whenever Search is asked to open; returns the remover. */
export function onCommandMenuOpenRequest(open: () => void) {
  window.addEventListener(OPEN_REQUEST_EVENT, open);
  return () => window.removeEventListener(OPEN_REQUEST_EVENT, open);
}

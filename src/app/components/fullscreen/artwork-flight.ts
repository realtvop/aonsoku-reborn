import {
  type RefObject,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
} from "react";

/** The drawer's own slide, which the cover keeps pace with. */
const FLIGHT_MS = 500;
const FLIGHT_EASING = "cubic-bezier(0.32, 0.72, 0, 1)";
/** A flight that starts a few frames late still takes at least this long. */
const MIN_FLIGHT_MS = 250;
/** How many frames an opening waits for the full player's cover to mount. */
const MAX_WAIT_FRAMES = 8;
/**
 * How long a landing waits for the cover it hands over to: to come to rest
 * under the copy, and for its image to load and fade in.
 */
const MAX_LANDING_WAIT_MS = 400;
/** How far, in pixels, the copy and the cover may be apart at a handover. */
const LANDING_SLOP = 1;
/** The flying cover fades as the one it covers shows again. */
const LANDING_FADE_MS = 120;

/** Set on the root while a cover flies; index.css hides both of its places. */
const FLIGHT_ATTRIBUTE = "data-artwork-flight";
const BAR_ARTWORK = "[data-player-bar-artwork]";
const FULLSCREEN_ARTWORK = "[data-fullscreen-artwork]";

interface ArtworkBox {
  left: number;
  top: number;
  width: number;
  height: number;
  radius: string;
}

interface Flight {
  flyer: HTMLDivElement;
  animation: Animation | null;
  frame: number;
}

function prefersReducedMotion() {
  return window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
}

function boxOf(element: Element, offsetY = 0): ArtworkBox {
  const rect = element.getBoundingClientRect();
  return {
    left: rect.left,
    top: rect.top - offsetY,
    width: rect.width,
    height: rect.height,
    radius: getComputedStyle(element).borderTopLeftRadius,
  };
}

function keyframe(box: ArtworkBox): Keyframe {
  return {
    left: `${box.left}px`,
    top: `${box.top}px`,
    width: `${box.width}px`,
    height: `${box.height}px`,
    borderRadius: box.radius,
  };
}

/**
 * Whether a cover can be seen: it has a size, its middle is inside every
 * box that clips it up to `root`, and, when asked, inside the window.
 */
function isShown(element: Element, root: Element | null, inWindow: boolean) {
  const rect = element.getBoundingClientRect();
  if (rect.width < 1 || rect.height < 1) return false;
  const x = rect.left + rect.width / 2;
  const y = rect.top + rect.height / 2;
  if (
    inWindow &&
    (x < 0 || y < 0 || x > window.innerWidth || y > window.innerHeight)
  ) {
    return false;
  }
  for (
    let parent = element.parentElement;
    parent && parent !== root;
    parent = parent.parentElement
  ) {
    const style = getComputedStyle(parent);
    if (style.overflowX !== "visible" || style.overflowY !== "visible") {
      const box = parent.getBoundingClientRect();
      if (x < box.left || x > box.right || y < box.top || y > box.bottom) {
        return false;
      }
    }
    // Nothing outside a fixed box clips what is inside it.
    if (style.position === "fixed") break;
  }
  return true;
}

function findBarArtwork() {
  const artwork = document.querySelector(BAR_ARTWORK);
  return artwork && isShown(artwork, null, true) ? artwork : null;
}

/** The full player's cover on the page on show, not on one that leaves. */
function findFullscreenArtwork(drawer: Element, inWindow: boolean) {
  return (
    Array.from(drawer.querySelectorAll(FULLSCREEN_ARTWORK)).find(
      (artwork) =>
        !artwork.closest("[data-motion-pop-id]") &&
        isShown(artwork, drawer, inWindow),
    ) ?? null
  );
}

function loadedImage(artwork: Element | null) {
  // A preview's badge holds an image too: its source's icon.
  const image = artwork?.querySelector<HTMLImageElement>(
    "img:not([data-source-icon])",
  );
  return image?.complete && image.naturalWidth > 0 ? image : null;
}

/**
 * Whether a cover's image is drawn in full: loaded, and done fading in.
 * CachedImage shows a loaded image over 300ms, so a copy that fades out as
 * soon as the image is loaded leaves the place nearly empty for a moment.
 */
function isImageShown(artwork: Element) {
  const image = loadedImage(artwork);
  for (
    let element: Element | null = image;
    element;
    element = element === artwork ? null : element.parentElement
  ) {
    if (Number.parseFloat(getComputedStyle(element).opacity) < 0.99) {
      return false;
    }
  }
  return !!image;
}

function isSameBox(a: DOMRect, b: DOMRect) {
  return (
    Math.abs(a.left - b.left) <= LANDING_SLOP &&
    Math.abs(a.top - b.top) <= LANDING_SLOP &&
    Math.abs(a.width - b.width) <= LANDING_SLOP &&
    Math.abs(a.height - b.height) <= LANDING_SLOP
  );
}

/** How far the drawer is from where it comes to rest. */
function drawerOffset(drawer: Element) {
  const { transform } = getComputedStyle(drawer);
  if (!transform || transform === "none") return 0;
  return new DOMMatrixReadOnly(transform).m42;
}

/** vaul's slide that brings the drawer up, while it runs. */
function drawerSlide(drawer: Element) {
  return (
    drawer
      .getAnimations?.()
      .find(
        (animation) =>
          "animationName" in animation &&
          String(animation.animationName).startsWith("slideFrom"),
      ) ?? null
  );
}

function durationOf(animation: Animation) {
  const duration = animation.effect?.getComputedTiming().duration;
  return typeof duration === "number" ? duration : FLIGHT_MS;
}

/**
 * Runs a flight on the clock of the drawer's slide. The slide only starts
 * with the first frame that draws the full player, which mounting the
 * player can hold back by a few hundred milliseconds; a flight timed from
 * the moment the player opened would land while the drawer, and the cover
 * in it, are still a few pixels short of where they rest.
 */
function keepPace(flight: Animation, slide: Animation) {
  const sync = () => {
    if (flight.playState === "running" && slide.startTime !== null) {
      flight.startTime = slide.startTime;
    }
  };
  if (slide.startTime !== null) sync();
  else slide.ready.then(sync, () => {});
}

function createFlyer(source: HTMLImageElement) {
  const flyer = document.createElement("div");
  flyer.setAttribute("aria-hidden", "true");
  flyer.style.cssText =
    "position:fixed;z-index:60;overflow:hidden;pointer-events:none;";

  const image = document.createElement("img");
  // The same request as the image it copies, so it shows at once.
  image.crossOrigin = source.crossOrigin;
  image.referrerPolicy = source.referrerPolicy;
  image.decoding = "sync";
  image.alt = "";
  image.draggable = false;
  image.src = source.currentSrc || source.src;
  image.style.cssText =
    "display:block;width:100%;height:100%;object-fit:cover;";

  flyer.append(image);
  document.body.append(flyer);
  return flyer;
}

/**
 * Flies the cover between the player bar and the full player, as on iOS,
 * where one cover moves from the mini player to its place in Now Playing and
 * back (`NowPlayingPresentation`). The drawer still slides; for the length
 * of its slide a copy of the cover, drawn above it, takes the way between
 * the two places, which stay empty meanwhile. A flight that is turned round
 * leaves from where its cover is.
 *
 * Returns what starts the flight back to the bar, for a close that slides
 * the drawer away before the player closes.
 */
export function useArtworkFlight(
  open: boolean,
  drawerRef: RefObject<HTMLElement>,
) {
  const flightRef = useRef<Flight | null>(null);
  // Whether the cover is on its way back to the bar, or there.
  const towardBarRef = useRef(true);

  const end = useCallback(() => {
    const flight = flightRef.current;
    if (!flight) return;
    flightRef.current = null;
    cancelAnimationFrame(flight.frame);
    flight.animation?.cancel();
    flight.flyer.remove();
    document.documentElement.removeAttribute(FLIGHT_ATTRIBUTE);
  }, []);

  const land = useCallback(
    (flight: Flight, target: Element) => {
      const landedAt = performance.now();
      const reveal = () => {
        if (flightRef.current !== flight) return;
        const connected = target.isConnected;
        // Shown before it is under the copy, the cover would be seen twice;
        // shown before its image is drawn, it would flash empty.
        if (
          connected &&
          performance.now() - landedAt < MAX_LANDING_WAIT_MS &&
          (!isSameBox(
            target.getBoundingClientRect(),
            flight.flyer.getBoundingClientRect(),
          ) ||
            !isImageShown(target))
        ) {
          flight.frame = requestAnimationFrame(reveal);
          return;
        }
        // Whatever has moved since, the copy fades exactly over the cover.
        if (connected) {
          Object.assign(flight.flyer.style, keyframe(boxOf(target)));
        }
        document.documentElement.removeAttribute(FLIGHT_ATTRIBUTE);
        const fade = flight.flyer.animate([{ opacity: 1 }, { opacity: 0 }], {
          duration: LANDING_FADE_MS,
          easing: "linear",
          fill: "forwards",
        });
        flight.animation = fade;
        fade.onfinish = () => {
          if (flight.animation === fade) end();
        };
      };
      reveal();
    },
    [end],
  );

  const fly = useCallback(
    (
      from: ArtworkBox | null,
      to: ArtworkBox,
      source: HTMLImageElement | null,
      target: Element,
      duration: number,
      // The drawer's slide, which the flight keeps time with.
      pace: Animation | null = null,
    ) => {
      let flight = flightRef.current;
      let start = from;
      if (flight) {
        start = boxOf(flight.flyer);
        cancelAnimationFrame(flight.frame);
        flight.animation?.cancel();
      } else {
        if (!start || !source) return;
        flight = { flyer: createFlyer(source), animation: null, frame: 0 };
        flightRef.current = flight;
      }
      if (!start) return;

      document.documentElement.setAttribute(FLIGHT_ATTRIBUTE, "");
      // Where it rests once the flight is over.
      const rest = keyframe(to);
      Object.assign(flight.flyer.style, rest);
      const animation = flight.flyer.animate([keyframe(start), rest], {
        duration,
        easing: FLIGHT_EASING,
      });
      flight.animation = animation;
      if (pace) keepPace(animation, pace);
      const current = flight;
      animation.onfinish = () => {
        if (flightRef.current === current && current.animation === animation) {
          land(current, target);
        }
      };
    },
    [land],
  );

  const flyToBar = useCallback(() => {
    if (towardBarRef.current) return;
    towardBarRef.current = true;
    if (prefersReducedMotion()) return;

    const bar = findBarArtwork();
    if (!bar) {
      end();
      return;
    }
    const drawer = drawerRef.current;
    const slot =
      !flightRef.current && drawer ? findFullscreenArtwork(drawer, true) : null;
    if (!flightRef.current && !slot) return;
    fly(
      slot && boxOf(slot),
      boxOf(bar),
      loadedImage(slot) ?? loadedImage(bar),
      bar,
      FLIGHT_MS,
    );
  }, [drawerRef, end, fly]);

  // Opening: once the full player's cover has mounted, fly to where it
  // will be when the drawer comes to rest.
  useEffect(() => {
    if (!open) return;
    towardBarRef.current = false;
    if (prefersReducedMotion()) return;

    const openedAt = performance.now();
    let frame = 0;
    let frames = 0;
    const start = () => {
      const drawer = drawerRef.current;
      const slot = drawer && findFullscreenArtwork(drawer, false);
      if (!drawer || !slot) {
        frames += 1;
        if (frames < MAX_WAIT_FRAMES) frame = requestAnimationFrame(start);
        return;
      }
      const bar = flightRef.current ? null : findBarArtwork();
      const slide = drawerSlide(drawer);
      fly(
        bar && boxOf(bar),
        boxOf(slot, drawerOffset(drawer)),
        loadedImage(slot) ?? loadedImage(bar),
        slot,
        slide
          ? durationOf(slide)
          : Math.max(FLIGHT_MS - (performance.now() - openedAt), MIN_FLIGHT_MS),
        slide,
      );
    };
    frame = requestAnimationFrame(start);
    return () => cancelAnimationFrame(frame);
  }, [open, drawerRef, fly]);

  // Closing: the cover leaves its place in the frame the drawer starts down.
  useLayoutEffect(() => {
    if (!open) flyToBar();
  }, [open, flyToBar]);

  useEffect(() => end, [end]);

  return flyToBar;
}

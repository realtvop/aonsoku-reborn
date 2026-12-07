import {
  motion,
  type Transition,
  useReducedMotion,
  type Variants,
} from "framer-motion";
import {
  createContext,
  forwardRef,
  type MutableRefObject,
  type ReactNode,
  useContext,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
} from "react";
import type { FullscreenPlayerTab } from "@/types/playerContext";

/** Which pages a switch of the mobile player goes between. */
export interface FullscreenPageSwitch {
  from: FullscreenPlayerTab;
  to: FullscreenPlayerTab;
  reduceMotion: boolean;
}

export interface FullscreenPageTransition extends FullscreenPageSwitch {
  /** Shared by the cover's slot on every page, so the cover moves between them. */
  artworkLayoutId: string;
  /** True while the page a switch brings is mounting. */
  enteringRef: MutableRefObject<boolean>;
}

const PageTransitionContext = createContext<FullscreenPageTransition | null>(
  null,
);

export const FullscreenPageTransitionProvider = PageTransitionContext.Provider;

/** The mobile player's page switch, or null outside the mobile player. */
export function useFullscreenPageTransition() {
  return useContext(PageTransitionContext);
}

/** The page's own spring, which also moves the cover, as on iOS. */
export const PANEL_SPRING: Transition = {
  type: "spring",
  visualDuration: 0.32,
  bounce: 0,
};

/** Reduce Motion: short linear fades without movement. */
export const REDUCED_MOTION_TRANSITION: Transition = {
  duration: 0.15,
  ease: "linear",
};

const METADATA_TRANSITION: Transition = { duration: 0.22, ease: "easeInOut" };

/** How the cover moves from one page's slot to the next one's. */
export function artworkLayoutTransition(reduceMotion: boolean): Transition {
  return reduceMotion ? REDUCED_MOTION_TRANSITION : PANEL_SPRING;
}

/**
 * Follows the mobile player's pages, so their parts move as the iOS player's
 * do (`PlayerPageContent`): the cover moves to the next page's slot, the
 * title beside it cross-fades, and the lists and controls rise into place.
 */
export function useFullscreenPageSwitch(
  tab: FullscreenPlayerTab,
): FullscreenPageTransition {
  const id = useId();
  const reduceMotion = useReducedMotion() ?? false;
  const enteringRef = useRef(false);
  const [pages, setPages] = useState({ from: tab, to: tab });

  if (pages.to !== tab) {
    // Only the parts that come with the new page run their entrance: the
    // page the player opens on, and parts that come later, show at once.
    enteringRef.current = true;
    setPages({ from: pages.to, to: tab });
  }

  // biome-ignore lint/correctness/useExhaustiveDependencies: the entrance ends with the commit that brought the page
  useEffect(() => {
    enteringRef.current = false;
  }, [pages]);

  return useMemo(
    () => ({
      // A new id for every opening, so the cover never moves from a slot
      // of the player's last opening.
      artworkLayoutId: `fullscreen-artwork-${id}`,
      enteringRef,
      from: pages.from,
      to: pages.to,
      reduceMotion,
    }),
    [id, pages, reduceMotion],
  );
}

/** Whether a part mounts with a page a switch brings, and so enters. */
export function useEntersWithPage(transition: FullscreenPageTransition | null) {
  const [enters] = useState(() => transition?.enteringRef.current ?? false);
  return enters;
}

const contentVariants: Variants = {
  hidden: ({ reduceMotion }: FullscreenPageSwitch) => ({
    opacity: 0,
    y: reduceMotion ? 0 : 24,
  }),
  shown: ({ reduceMotion }: FullscreenPageSwitch) => ({
    opacity: 1,
    y: 0,
    transition: reduceMotion
      ? REDUCED_MOTION_TRANSITION
      : { type: "spring", visualDuration: 0.38, bounce: 0, delay: 0.14 },
  }),
  exit: ({ reduceMotion }: FullscreenPageSwitch) => ({
    opacity: 0,
    y: reduceMotion ? 0 : 24,
    transition: reduceMotion
      ? REDUCED_MOTION_TRANSITION
      : { duration: 0.18, ease: "easeOut" },
  }),
};

const metadataVariants: Variants = {
  hidden: { opacity: 0, y: 0 },
  shown: ({ from, reduceMotion }: FullscreenPageSwitch) => ({
    opacity: 1,
    y: 0,
    transition: reduceMotion
      ? REDUCED_MOTION_TRANSITION
      : { ...METADATA_TRANSITION, delay: from === "playing" ? 0.16 : 0 },
  }),
  exit: ({ to, reduceMotion }: FullscreenPageSwitch) => ({
    opacity: 0,
    y: to === "playing" && !reduceMotion ? 64 : 0,
    transition: reduceMotion ? REDUCED_MOTION_TRANSITION : METADATA_TRANSITION,
  }),
};

interface PagePartProps {
  className?: string;
  children?: ReactNode;
}

function pagePart(variants: Variants, displayName: string) {
  const Part = forwardRef<HTMLDivElement, PagePartProps>(function PagePart(
    { className, children, ...rest },
    ref,
  ) {
    const transition = useFullscreenPageTransition();
    const enters = useEntersWithPage(transition);

    if (!transition) {
      return (
        <div ref={ref} className={className} {...rest}>
          {children}
        </div>
      );
    }

    return (
      <motion.div
        ref={ref}
        className={className}
        {...rest}
        custom={transition}
        variants={variants}
        initial={enters ? "hidden" : false}
        animate="shown"
        exit="exit"
      >
        {children}
      </motion.div>
    );
  });
  Part.displayName = displayName;
  return Part;
}

/**
 * A page's lists and controls: they rise 24 points into place a moment
 * after their page comes, and sink away as it goes.
 */
export const PageContent = pagePart(contentVariants, "PageContent");

/**
 * The title and buttons beside a page's small cover: they cross-fade
 * between pages, a moment late after the cover page, and sink 64 points
 * as the cover page comes back.
 */
export const PageMetadata = pagePart(metadataVariants, "PageMetadata");

/** How far the cover page's title rises to where the other pages show theirs. */
function liftToPageTop(element: HTMLElement | null) {
  const row = element?.firstElementChild ?? element;
  const pages = element?.closest("[data-fullscreen-pages]");
  if (!row || !pages) return 0;
  const top =
    row.getBoundingClientRect().top - pages.getBoundingClientRect().top;
  return Math.max(0, top - 16);
}

/**
 * The cover page's title and buttons. Leaving, they rise toward the other
 * pages' header, shrinking from their leading edge as they fade; coming
 * back, they rise from 64 points below.
 */
export function CoverMetadata({ className, children }: PagePartProps) {
  const transition = useFullscreenPageTransition();
  const enters = useEntersWithPage(transition);
  const ref = useRef<HTMLDivElement>(null);

  const variants = useMemo<Variants>(
    () => ({
      hidden: ({ reduceMotion }: FullscreenPageSwitch) => ({
        opacity: 0,
        y: reduceMotion ? 0 : 64,
        scale: 1,
      }),
      shown: ({ reduceMotion }: FullscreenPageSwitch) => ({
        opacity: 1,
        y: 0,
        scale: 1,
        transition: reduceMotion ? REDUCED_MOTION_TRANSITION : PANEL_SPRING,
      }),
      // Measured as the page leaves, where the title is at that moment.
      exit: ({ reduceMotion }: FullscreenPageSwitch) =>
        reduceMotion
          ? { opacity: 0, transition: REDUCED_MOTION_TRANSITION }
          : {
              opacity: 0,
              y: -liftToPageTop(ref.current),
              scale: 0.85,
              transition: PANEL_SPRING,
            },
    }),
    [],
  );

  if (!transition) {
    return <div className={className}>{children}</div>;
  }

  return (
    <motion.div
      ref={ref}
      className={className}
      style={{ originX: 0 }}
      custom={transition}
      variants={variants}
      initial={enters ? "hidden" : false}
      animate="shown"
      exit="exit"
    >
      {children}
    </motion.div>
  );
}

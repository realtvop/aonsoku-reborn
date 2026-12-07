import { useEffect, useState } from "react";

const MOBILE_BREAKPOINT = 768;
/**
 * A landscape window at least this wide shows the full player's playback and
 * its lyrics or queue side by side, as on iOS (`NowPlayingView`); any other
 * window stacks them.
 */
const WIDE_FULLSCREEN_MIN_WIDTH = 900;

export function getIsWideFullscreenViewport() {
  if (typeof window === "undefined") {
    return false;
  }

  return (
    window.innerWidth > window.innerHeight &&
    window.innerWidth >= WIDE_FULLSCREEN_MIN_WIDTH
  );
}

function useMediaQuery(query: string) {
  const [matches, setMatches] = useState(() => {
    if (typeof window !== "undefined") {
      return window.matchMedia(query).matches;
    }
    return false;
  });

  useEffect(() => {
    const mql = window.matchMedia(query);
    const onChange = (event: MediaQueryListEvent) => setMatches(event.matches);

    mql.addEventListener("change", onChange);
    setMatches(mql.matches);

    return () => mql.removeEventListener("change", onChange);
  }, [query]);

  return matches;
}

export function useIsMobile() {
  return useMediaQuery(`(max-width: ${MOBILE_BREAKPOINT - 1}px)`);
}

export function useIsWideFullscreenViewport() {
  const [isWideViewport, setIsWideViewport] = useState(
    getIsWideFullscreenViewport,
  );

  useEffect(() => {
    const handleResize = () => {
      setIsWideViewport(getIsWideFullscreenViewport());
    };

    handleResize();
    window.addEventListener("resize", handleResize);

    return () => window.removeEventListener("resize", handleResize);
  }, []);

  return isWideViewport;
}

import randomCSSHexColor from "@chriscodesthings/random-css-hex-color";
import { motion } from "framer-motion";
import { AudioLines, Maximize2 } from "lucide-react";
import {
  type CSSProperties,
  type MouseEvent,
  type PointerEvent,
  type ReactNode,
  type TouchEvent,
  useCallback,
  useRef,
} from "react";
import { Fragment } from "react/jsx-runtime";
import { useTranslation } from "react-i18next";
import { Link, type LinkProps } from "react-router-dom";

import { CachedImage } from "@/app/components/cover-image/cached-image";
import FullscreenMode from "@/app/components/fullscreen/page";
import { ScrollingText } from "@/app/components/scrolling-text/scrolling-text";

import { useIsMobile } from "@/app/hooks/use-mobile";
import {
  TRACK_SWIPE_SPACING,
  type TrackSwipeStrip,
} from "@/app/hooks/use-track-swipe";
import { cn } from "@/lib/utils";
import { openFullscreenPlayerWithHistory } from "@/routes/fullscreenRouter";
import { ROUTES } from "@/routes/routesList";
import { useFullscreenPlayerState, useSongColor } from "@/store/player.store";
import { ISong } from "@/types/responses/song";
import { getAverageColor } from "@/utils/getAverageColor";
import { logger } from "@/utils/logger";
import { ALBUM_ARTISTS_MAX_NUMBER } from "@/utils/multipleArtists";

function handleError(e: React.SyntheticEvent<HTMLImageElement>) {
  e.currentTarget.crossOrigin = null;
}

type TouchGuardedLinkProps = LinkProps & {
  children: ReactNode;
};

function TouchGuardedLink({
  children,
  onClick,
  onPointerCancel,
  onPointerDownCapture,
  onTouchCancel,
  onTouchStartCapture,
  ...props
}: TouchGuardedLinkProps) {
  const wasTouchActivatedRef = useRef(false);

  const handlePointerDownCapture = useCallback(
    (event: PointerEvent<HTMLAnchorElement>) => {
      wasTouchActivatedRef.current = event.pointerType === "touch";
      onPointerDownCapture?.(event);
    },
    [onPointerDownCapture],
  );

  const handleTouchStartCapture = useCallback(
    (event: TouchEvent<HTMLAnchorElement>) => {
      wasTouchActivatedRef.current = true;
      onTouchStartCapture?.(event);
    },
    [onTouchStartCapture],
  );

  const handlePointerCancel = useCallback(
    (event: PointerEvent<HTMLAnchorElement>) => {
      wasTouchActivatedRef.current = false;
      onPointerCancel?.(event);
    },
    [onPointerCancel],
  );

  const handleTouchCancel = useCallback(
    (event: TouchEvent<HTMLAnchorElement>) => {
      wasTouchActivatedRef.current = false;
      onTouchCancel?.(event);
    },
    [onTouchCancel],
  );

  const handleClick = useCallback(
    (event: MouseEvent<HTMLAnchorElement>) => {
      if (wasTouchActivatedRef.current) {
        wasTouchActivatedRef.current = false;
        event.preventDefault();
        return;
      }

      onClick?.(event);
    },
    [onClick],
  );

  return (
    <Link
      {...props}
      onClick={handleClick}
      onPointerCancel={handlePointerCancel}
      onPointerDownCapture={handlePointerDownCapture}
      onTouchCancel={handleTouchCancel}
      onTouchStartCapture={handleTouchStartCapture}
    >
      {children}
    </Link>
  );
}

interface TrackInfoProps {
  song: ISong | undefined;
  /** Shown below the title and artists on a wide bar: the progress. */
  footer?: ReactNode;
  /** Slides the title and artists to page through songs. */
  swipe?: TrackSwipeStrip;
}

export function TrackInfo({ song, footer, swipe }: TrackInfoProps) {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const { setCurrentSongColor } = useSongColor();
  const { fullscreenPlayerOpen } = useFullscreenPlayerState();

  const getImageColor = useCallback(
    async (e: React.SyntheticEvent<HTMLImageElement>) => {
      // e.currentTarget avoids races when the cover art URL swaps.
      const img = e.currentTarget;

      let color = randomCSSHexColor(true);

      try {
        color = (await getAverageColor(img)).hex;
        logger.info("[TrackInfo] - Getting Image Average Color", {
          color,
        });
      } catch {
        logger.error("[TrackInfo] - Unable to get image average color.");
      }

      setCurrentSongColor(color);
    },
    [setCurrentSongColor],
  );

  if (!song) {
    return (
      <Fragment>
        <div className="flex size-12 shrink-0 items-center justify-center rounded bg-muted md:rounded-[10px]">
          <AudioLines
            data-testid="song-no-playing-icon"
            className="size-5 md:size-6"
          />
        </div>
        <div className="ml-1 flex w-full flex-col justify-center overflow-hidden">
          <span
            className="text-xs md:text-sm font-medium"
            data-testid="song-no-playing-label"
          >
            {t("player.noSongPlaying")}
          </span>
          {footer && (
            <div className="hidden pt-1 md:block" data-track-swipe-ignore="">
              {footer}
            </div>
          )}
        </div>
      </Fragment>
    );
  }

  // While a swipe moves the titles, they show the song it started on.
  const titleSong = swipe?.current ?? song;

  return (
    <Fragment>
      <div className="group relative">
        <div
          className="size-12 shrink-0 aspect-square bg-cover bg-center bg-skeleton rounded overflow-hidden shadow-md md:rounded-[10px]"
          data-player-bar-artwork=""
        >
          <CachedImage
            key={song.id}
            id="track-song-image"
            coverArtId={song.coverArt}
            coverArtType="song"
            albumId={song.albumId}
            width="100%"
            height="100%"
            crossOrigin="anonymous"
            className="aspect-square object-cover w-full h-full cursor-pointer bg-skeleton text-transparent"
            data-testid="track-image"
            alt={`${song.artist} - ${song.title}`}
            onLoad={getImageColor}
            onError={handleError}
          />
        </div>
        <FullscreenMode
          open={fullscreenPlayerOpen}
          onOpenChange={(open) => {
            if (open) openFullscreenPlayerWithHistory("playing");
          }}
        >
          <div
            className="hidden md:flex absolute inset-0 items-center justify-center bg-black/0 group-hover-supported:bg-black/40 cursor-pointer rounded md:rounded-[10px]"
            tabIndex={-1}
            data-testid="track-fullscreen-button"
          >
            <Maximize2 className="w-5 h-5 text-white opacity-0 group-hover-supported:opacity-100" />
          </div>
        </FullscreenMode>
      </div>
      <div className="flex flex-col justify-center w-full overflow-hidden ml-1">
        <TrackTitlesStrip swipe={swipe}>
          <ScrollingText loop={2} pauseOnHover>
            {isMobile ? (
              <span
                className="text-xs md:text-sm font-medium"
                data-testid="track-title"
              >
                {titleSong.title}
              </span>
            ) : (
              <TouchGuardedLink
                to={ROUTES.ALBUM.PAGE(titleSong.albumId)}
                tabIndex={-1}
              >
                <span
                  className={cn(
                    "text-xs md:text-sm font-medium",
                    "hover-supported:underline cursor-pointer",
                  )}
                  data-testid="track-title"
                >
                  {titleSong.title}
                </span>
              </TouchGuardedLink>
            )}
          </ScrollingText>
          <TrackInfoArtistsLinks
            disableNavigation={isMobile}
            song={titleSong}
          />
        </TrackTitlesStrip>
        {footer && (
          <div className="hidden pt-1 md:block" data-track-swipe-ignore="">
            {footer}
          </div>
        )}
      </div>
    </Fragment>
  );
}

type TrackTitlesStripProps = {
  swipe?: TrackSwipeStrip;
  children: ReactNode;
};

/**
 * The title and artists, with the previous and next songs' beside them out
 * of sight, 32 points apart as on iOS, for a swipe to slide in.
 */
function TrackTitlesStrip({ swipe, children }: TrackTitlesStripProps) {
  if (!swipe) return <>{children}</>;

  return (
    <div ref={swipe.viewportRef} className="relative w-full overflow-hidden">
      <motion.div className="relative flex flex-col" style={{ x: swipe.x }}>
        {children}
        {swipe.previous && (
          <AdjacentTrackTitles
            song={swipe.previous}
            style={{ right: `calc(100% + ${TRACK_SWIPE_SPACING}px)` }}
          />
        )}
        {swipe.next && (
          <AdjacentTrackTitles
            song={swipe.next}
            style={{ left: `calc(100% + ${TRACK_SWIPE_SPACING}px)` }}
          />
        )}
      </motion.div>
    </div>
  );
}

function AdjacentTrackTitles({
  song,
  style,
}: {
  song: ISong;
  style: CSSProperties;
}) {
  return (
    <div
      aria-hidden="true"
      className="pointer-events-none absolute top-0 flex w-full flex-col"
      style={style}
    >
      <span className="truncate text-xs font-medium md:text-sm">
        {song.title}
      </span>
      <span className="truncate text-[10px] text-muted-foreground md:text-xs">
        {song.artist}
      </span>
    </div>
  );
}

type TrackInfoArtistsLinksProps = {
  song: ISong;
  disableNavigation?: boolean;
};

function TrackInfoArtistsLinks({
  song,
  disableNavigation = false,
}: TrackInfoArtistsLinksProps) {
  const { artists, artistId, artist } = song;

  if (artists && artists.length > 1) {
    const reducedArtists = artists.slice(0, ALBUM_ARTISTS_MAX_NUMBER);

    return (
      <div className="flex items-center gap-1 text-[10px] md:text-xs text-muted-foreground w-full maskImage-marquee-fade-finished">
        {reducedArtists.map(({ id, name }, index) => (
          <div key={id} className="flex items-center">
            <ArtistLink
              disableNavigation={disableNavigation}
              id={id}
              name={name}
            />
            {index < reducedArtists.length - 1 && ","}
          </div>
        ))}
      </div>
    );
  }

  return (
    <ArtistLink
      disableNavigation={disableNavigation}
      id={artistId}
      name={artist}
    />
  );
}

type ArtistLinkProps = {
  id?: string;
  name: string;
  disableNavigation?: boolean;
};

function ArtistLink({ id, name, disableNavigation = false }: ArtistLinkProps) {
  if (disableNavigation || !id) {
    return (
      <span
        className="w-fit inline-flex text-[10px] md:text-xs text-muted-foreground text-nowrap"
        data-testid="track-artist-url"
      >
        {name}
      </span>
    );
  }

  return (
    <TouchGuardedLink
      to={ROUTES.ARTIST.PAGE(id)}
      className="w-fit inline-flex"
      data-testid="track-artist-url"
    >
      <span
        className={cn(
          "text-[10px] md:text-xs text-muted-foreground text-nowrap",
          "hover-supported:underline hover-supported:text-foreground cursor-pointer",
        )}
      >
        {name}
      </span>
    </TouchGuardedLink>
  );
}

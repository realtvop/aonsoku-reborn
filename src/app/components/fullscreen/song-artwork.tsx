import { AnimatePresence, motion } from "framer-motion";
import { memo, useEffect, useId, useRef } from "react";
import { CompanionPreviewBadge } from "@/app/components/companion/preview-badge";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { useRemotePlaybackProjection } from "@/app/components/remote-control/use-remote-playback-projection";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";
import { isDynamicCoverAvailable } from "@/native/artwork";
import {
  useFullscreenPlayerSettings,
  usePlayerStore,
} from "@/store/player.store";
import { ImmersiveArtwork } from "./immersive-artwork";
import {
  artworkLayoutTransition,
  REDUCED_MOTION_TRANSITION,
  useEntersWithPage,
  useFullscreenPageTransition,
} from "./page-transition";

/** The cover's size while paused, and how it gets there, as on iOS. */
const PAUSED_SIZE = "80%";
const PAUSE_TRANSITION = {
  type: "spring",
  visualDuration: 0.45,
  bounce: 0,
} as const;
/** How an immersive cover, which stays on its page, fades with it. */
const FADE_TRANSITION = { duration: 0.22, ease: "easeInOut" } as const;

export const FullscreenSongArtwork = memo(function FullscreenSongArtwork({
  showTouchDragSurface = false,
}: {
  showTouchDragSurface?: boolean;
}) {
  const currentSong = usePlayerStore(({ songlist }) => songlist.currentSong);
  const remoteProjection = useRemotePlaybackProjection();
  const displaySong = remoteProjection.song ?? currentSong;
  const displayAlbumId = displaySong?.albumId;
  const displayCoverArt = displaySong?.coverArt;
  const displayArtist = displaySong?.artist;
  const displayTitle = displaySong?.title;
  const { dynamicArtworkEnabled } = useFullscreenPlayerSettings();
  const fullscreenOpen = usePlayerStore(
    (state) => state.playerState.fullscreenPlayerOpen,
  );
  const localPlaying = usePlayerStore((state) => state.playerState.isPlaying);
  const playing = remoteProjection.active
    ? remoteProjection.isPlaying
    : localPlaying;
  // A Companion preview's artwork is no Subsonic cover to animate.
  const immersive =
    !!dynamicArtworkEnabled &&
    isDynamicCoverAvailable() &&
    !!displayCoverArt &&
    !isCompanionPreviewId(displayCoverArt);
  // A paused song's cover steps back; the box really shrinks rather than
  // being scaled, so its corners keep their radius.
  const pausedSize = !immersive && !!displaySong && !playing;
  const size = pausedSize ? PAUSED_SIZE : "100%";
  // In the mobile player the cover moves between the pages' slots; an
  // immersive cover fades with its page instead.
  const pageTransition = useFullscreenPageTransition();
  const entersWithPage = useEntersWithPage(pageTransition);
  const reduceMotion = pageTransition?.reduceMotion ?? false;
  const artworkSlotId = useId();
  const sharedLayoutId =
    pageTransition && !immersive ? pageTransition.artworkLayoutId : undefined;
  const fadesWithPage = !!pageTransition && immersive;
  // The cover the player opens with is there at once; only a new song's
  // cover comes in.
  const hasMountedRef = useRef(false);
  useEffect(() => {
    hasMountedRef.current = true;
  }, []);
  const image = (
    <CachedImage
      coverArtId={displayCoverArt}
      coverArtType="song"
      albumId={displayAlbumId}
      coverArtSize="700"
      effect="opacity"
      alt={`${displayArtist ?? ""} - ${displayTitle ?? ""}`}
      className={`size-full ${immersive ? "object-cover" : "object-contain rounded-md"}`}
      wrapperClassName="size-full block overflow-hidden"
      width="100%"
      height="100%"
    />
  );

  return (
    <div className="relative flex size-full items-center justify-center">
      {showTouchDragSurface && (
        <div
          className="absolute inset-0 z-10 touch-none"
          data-testid="fullscreen-artwork-touch-drag-surface"
          aria-hidden="true"
        />
      )}
      <motion.div
        layoutId={sharedLayoutId}
        // Only a page switch moves the cover, not its own re-renders; each slot
        // keeps its own dependency so Framer Motion hands off between pages.
        layoutDependency={sharedLayoutId ? artworkSlotId : undefined}
        // Where the cover flies to from the player bar, and back from.
        data-fullscreen-artwork={immersive ? undefined : ""}
        className={cn(
          "relative flex items-center justify-center",
          !immersive && "overflow-hidden bg-foreground/5",
        )}
        // A number, so the corners keep their radius while the cover moves.
        style={immersive ? undefined : { borderRadius: 6 }}
        initial={
          fadesWithPage && entersWithPage
            ? { width: size, height: size, opacity: 0 }
            : false
        }
        animate={{ width: size, height: size, opacity: 1 }}
        exit={fadesWithPage ? { opacity: 0 } : undefined}
        transition={{
          ...PAUSE_TRANSITION,
          opacity: reduceMotion ? REDUCED_MOTION_TRANSITION : FADE_TRANSITION,
          layout: artworkLayoutTransition(reduceMotion),
        }}
      >
        <AnimatePresence mode="wait">
          <motion.div
            key={displaySong?.id ?? "no-song"}
            initial={
              hasMountedRef.current ? { opacity: 0, scale: 0.92 } : false
            }
            animate={{ opacity: 1, scale: 1 }}
            exit={{ opacity: 0, scale: 1.05 }}
            transition={{ duration: 0.3, ease: [0.4, 0, 0.2, 1] }}
            className="relative flex size-full items-center justify-center"
          >
            {immersive ? (
              <ImmersiveArtwork
                key={displayCoverArt}
                coverArtId={displayCoverArt!}
                active={fullscreenOpen}
                playing={playing}
                halo={
                  <CachedImage
                    coverArtId={displayCoverArt}
                    coverArtType="song"
                    albumId={displayAlbumId}
                    coverArtSize="300"
                    alt=""
                    className="size-full object-cover"
                    wrapperClassName="size-full block"
                    width="100%"
                    height="100%"
                  />
                }
              >
                {image}
              </ImmersiveArtwork>
            ) : (
              image
            )}
          </motion.div>
        </AnimatePresence>
        <CompanionPreviewBadge songId={displaySong?.id} />
      </motion.div>
    </div>
  );
});

export const CompactSongArtwork = memo(function CompactSongArtwork() {
  const currentSong = usePlayerStore(({ songlist }) => songlist.currentSong);
  const remoteProjection = useRemotePlaybackProjection();
  const displaySong = remoteProjection.song ?? currentSong;

  return (
    <span className="relative inline-block size-11 shrink-0">
      <CachedImage
        coverArtId={displaySong?.coverArt}
        coverArtType="song"
        albumId={displaySong?.albumId}
        coverArtSize="100"
        effect="opacity"
        alt={`${displaySong?.artist ?? ""} - ${displaySong?.title ?? ""}`}
        className="size-11 rounded object-cover"
        width="44"
        height="44"
      />
      <CompanionPreviewBadge songId={displaySong?.id} />
    </span>
  );
});

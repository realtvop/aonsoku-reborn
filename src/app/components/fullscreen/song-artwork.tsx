import { AnimatePresence, motion } from "framer-motion";
import { memo } from "react";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { useRemotePlaybackProjection } from "@/app/components/remote-control/use-remote-playback-projection";
import { cn } from "@/lib/utils";
import { isDynamicCoverAvailable } from "@/native/artwork";
import {
  useFullscreenPlayerSettings,
  usePlayerStore,
} from "@/store/player.store";
import { ImmersiveArtwork } from "./immersive-artwork";

/** The cover's size while paused, and how it gets there, as on iOS. */
const PAUSED_SIZE = "80%";
const PAUSE_TRANSITION = {
  type: "spring",
  visualDuration: 0.45,
  bounce: 0,
} as const;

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
  const immersive =
    !!dynamicArtworkEnabled && isDynamicCoverAvailable() && !!displayCoverArt;
  // A paused song's cover steps back; the box really shrinks rather than
  // being scaled, so its corners keep their radius.
  const pausedSize = !immersive && !!displaySong && !playing;
  const size = pausedSize ? PAUSED_SIZE : "100%";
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
        className={cn(
          "relative flex items-center justify-center",
          !immersive && "overflow-hidden rounded-md bg-foreground/5",
        )}
        initial={false}
        animate={{ width: size, height: size }}
        transition={PAUSE_TRANSITION}
      >
        <AnimatePresence mode="wait">
          <motion.div
            key={displaySong?.id ?? "no-song"}
            initial={{ opacity: 0, scale: 0.92 }}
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
      </motion.div>
    </div>
  );
});

export const CompactSongArtwork = memo(function CompactSongArtwork() {
  const currentSong = usePlayerStore(({ songlist }) => songlist.currentSong);
  const remoteProjection = useRemotePlaybackProjection();
  const displaySong = remoteProjection.song ?? currentSong;

  return (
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
  );
});

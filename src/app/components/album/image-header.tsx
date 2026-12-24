import randomCSSHexColor from "@chriscodesthings/random-css-hex-color";
import clsx from "clsx";
import {
  type ReactNode,
  type SyntheticEvent,
  useEffect,
  useState,
} from "react";
import { getCoverArtUrl } from "@/api/httpClient";
import {
  CachedImage,
  useCachedCoverUrl,
} from "@/app/components/cover-image/cached-image";
import { AlbumHeaderFallback } from "@/app/components/fallbacks/album-fallbacks";
import { BadgesData, HeaderInfoGenerator } from "@/app/components/header-info";
import { CustomLightBox } from "@/app/components/lightbox";
import { cn } from "@/lib/utils";
import { useThemeStore } from "@/store/theme.store";
import { CoverArt } from "@/types/coverArtType";
import { IFeaturedArtist } from "@/types/responses/artist";
import { isDarkTheme } from "@/types/themeContext";
import { getAverageColor, headerBandColor } from "@/utils/getAverageColor";
import { getTextSizeClass } from "@/utils/getTextSizeClass";
import {
  AlbumArtistInfo,
  AlbumArtistName,
  AlbumMultipleArtistsInfo,
} from "./artists";
import { ImageHeaderEffect } from "./header-effect";
import { IMAGE_HEADER_MAIN_GRADIENT } from "./image-header-gradients";

interface HeaderSubtitleSectionProps {
  showSimpleSubtitle: boolean;
  artists?: IFeaturedArtist[];
  subtitle?: string;
  artistId?: string;
  artistLink?: string | null;
  badges: BadgesData;
  className?: string;
}

function HeaderSubtitleSection({
  showSimpleSubtitle,
  artists,
  subtitle,
  artistId,
  artistLink,
  badges,
  className,
}: HeaderSubtitleSectionProps) {
  const hasMultipleArtists = artists ? artists.length > 1 : false;

  return (
    <div className={className}>
      {!showSimpleSubtitle && artists && hasMultipleArtists && (
        <div className="flex flex-wrap items-center justify-center md:justify-start mt-1 md:mt-2">
          <AlbumMultipleArtistsInfo artists={artists} />
          <HeaderInfoGenerator badges={badges} />
        </div>
      )}

      {!showSimpleSubtitle && subtitle && !hasMultipleArtists && (
        <>
          {artistId || artistLink !== undefined ? (
            <div className="flex flex-wrap items-center justify-center md:justify-start mt-1 md:mt-2">
              {artistId ? (
                <AlbumArtistInfo id={artistId} name={subtitle} />
              ) : (
                <AlbumArtistName link={artistLink} name={subtitle} />
              )}
              <HeaderInfoGenerator badges={badges} />
            </div>
          ) : (
            <p className="opacity-80 text-xs md:text-sm font-medium">
              {subtitle}
            </p>
          )}
        </>
      )}

      {showSimpleSubtitle && subtitle && (
        <>
          <p className="text-xs md:text-sm opacity-80 drop-shadow line-clamp-2 mt-1 mb-1 md:mb-2">
            {subtitle}
          </p>
          <HeaderInfoGenerator badges={badges} showFirstDot={false} />
        </>
      )}

      {!subtitle && (
        <div className="mt-1">
          <HeaderInfoGenerator badges={badges} showFirstDot={false} />
        </div>
      )}
    </div>
  );
}

interface ImageHeaderProps {
  type: string;
  title: string;
  subtitle?: string;
  artistId?: string;
  /**
   * The page of an artist outside the library, whose name `subtitle` is;
   * null when it has none.
   */
  artistLink?: string | null;
  artists?: IFeaturedArtist[];
  coverArtId?: string;
  coverArtType: CoverArt;
  coverArtSize?: string;
  coverArtAlt: string;
  /** Laid over the cover, such as the icon of the source it comes from. */
  coverBadge?: ReactNode;
  badges: BadgesData;
  secondaryBadges?: BadgesData;
  isPlaylist?: boolean;
  showSimpleSubtitle?: boolean;
  customIcon?: ReactNode;
  customColor?: string;
  onColorExtracted?: (color: string) => void;
}

export default function ImageHeader({
  type,
  title,
  subtitle,
  artistId,
  artistLink,
  artists,
  coverArtId,
  coverArtType,
  coverArtSize = "300",
  coverArtAlt,
  coverBadge,
  badges,
  secondaryBadges,
  isPlaylist = false,
  showSimpleSubtitle,
  customIcon,
  customColor,
  onColorExtracted,
}: ImageHeaderProps) {
  const simpleSubtitle = showSimpleSubtitle ?? isPlaylist;

  const [loaded, setLoaded] = useState(!!customIcon);
  const [open, setOpen] = useState(false);
  const [coverColor, setCoverColor] = useState("");
  const isDark = isDarkTheme(useThemeStore((state) => state.theme));

  // The band keeps the cover's hue but is held to the native range, so the
  // header text, white in dark mode and black in light mode, stays clear.
  const bandColor = coverColor ? headerBandColor(coverColor, isDark) : "";
  const bgColor = customColor ?? (customIcon ? "var(--background)" : bandColor);

  useEffect(() => {
    if (bandColor) onColorExtracted?.(bandColor);
  }, [bandColor, onColorExtracted]);

  const lightboxFallback = !customIcon
    ? getCoverArtUrl(coverArtId, coverArtType, "700")
    : "";
  const cachedLightboxUrl = useCachedCoverUrl(
    customIcon ? undefined : coverArtId,
    coverArtType,
    undefined,
    lightboxFallback,
    "700",
  );
  const lightboxSrc = !customIcon ? cachedLightboxUrl : "";

  async function handleLoadImage(event: SyntheticEvent<HTMLImageElement>) {
    const img = event.currentTarget;
    setLoaded(true);

    let color = randomCSSHexColor(true);

    try {
      color = (await getAverageColor(img)).hex;
    } catch (_) {
      console.warn(
        "handleLoadImage: unable to get image color. Using a random color.",
      );
    }

    if (!img.isConnected) return;

    setCoverColor(color);
  }

  function handleError(event: SyntheticEvent<HTMLImageElement>) {
    event.currentTarget.crossOrigin = null;

    setLoaded(true);
  }

  const hasMultipleArtists = artists ? artists.length > 1 : false;
  const showArtistAboveCover = !!(
    !simpleSubtitle &&
    (hasMultipleArtists || (subtitle && (artistId || artistLink !== undefined)))
  );
  const showMobileSubtitle = !showArtistAboveCover && !!subtitle;
  const allBadges: BadgesData = secondaryBadges
    ? [...badges, ...secondaryBadges]
    : badges;
  const hasSecondaryBadges =
    secondaryBadges && secondaryBadges.some((b) => b.content);

  return (
    <div className="flex flex-col relative w-full" key={`header-${coverArtId}`}>
      <div className="relative w-full h-auto md:h-[calc(3rem+220px)]">
        {!loaded && (
          <div
            className="absolute inset-0 z-20"
            data-testid="image-header-fallback"
          >
            <AlbumHeaderFallback
              showArtistAboveCover={showArtistAboveCover}
              showMobileSubtitle={showMobileSubtitle}
              showSecondaryBadges={!!hasSecondaryBadges}
            />
          </div>
        )}
        <div
          className={cn(
            "w-full pb-3 md:py-6 flex gap-2 md:gap-4 relative md:absolute md:inset-0",
            IMAGE_HEADER_MAIN_GRADIENT,
            "flex-col",
            "pt-album-header px-album-header",
            !loaded && "bg-background-foreground",
            customColor || isDark ? "text-white" : "text-black",
          )}
          style={loaded ? { backgroundColor: bgColor } : undefined}
        >
          {showArtistAboveCover && (
            <div className="md:hidden flex justify-center">
              {hasMultipleArtists && artists ? (
                <AlbumMultipleArtistsInfo artists={artists} />
              ) : subtitle && artistId ? (
                <AlbumArtistInfo id={artistId} name={subtitle} />
              ) : subtitle ? (
                <AlbumArtistName link={artistLink} name={subtitle} />
              ) : null}
            </div>
          )}

          <div className="flex flex-col items-center md:flex-row md:items-end w-full gap-3 md:gap-6 lg:gap-8">
            <div
              className={cn(
                "relative w-[200px] h-[200px] min-w-[200px] min-h-[200px]",
                "md:w-[220px] md:h-[220px] md:min-w-[220px] md:min-h-[220px]",
                !customIcon &&
                  "hover-supported:scale-[1.02] ease-linear duration-100",
              )}
            >
              <div className="size-full bg-skeleton rounded shadow-header-image overflow-hidden">
                {customIcon ? (
                  <div className="flex items-center justify-center w-full h-full text-foreground/80">
                    {customIcon}
                  </div>
                ) : (
                  <CachedImage
                    key={coverArtId}
                    effect="opacity"
                    crossOrigin="anonymous"
                    coverArtId={coverArtId}
                    coverArtType={coverArtType}
                    coverArtSize={coverArtSize}
                    alt={coverArtAlt}
                    className="aspect-square object-cover w-full h-full cursor-pointer"
                    width="100%"
                    height="100%"
                    onLoad={handleLoadImage}
                    onError={handleError}
                    onFallback={() => setLoaded(true)}
                    onClick={() => setOpen(true)}
                  />
                )}
              </div>
              {coverBadge}
            </div>

            <div className="flex w-full min-w-0 items-center flex-col md:flex-1 md:items-start md:justify-end z-10">
              <p className="text-[10px] md:text-xs 2xl:text-sm font-medium drop-shadow">
                {type}
              </p>
              <h1
                id="detail-page-title"
                className={clsx(
                  "max-w-full scroll-m-20 font-bold tracking-tight antialiased drop-shadow-md break-words text-center md:text-left",
                  "line-clamp-3 md:line-clamp-2 text-xl leading-tight md:text-[2em] md:leading-none mb-2",
                  getTextSizeClass(title),
                )}
              >
                {title}
              </h1>

              <HeaderSubtitleSection
                showSimpleSubtitle={simpleSubtitle}
                artists={artists}
                subtitle={subtitle}
                artistId={artistId}
                artistLink={artistLink}
                badges={allBadges}
                className="hidden md:flex"
              />
            </div>
          </div>

          <div className="md:hidden flex flex-col items-center">
            {!simpleSubtitle && subtitle && !showArtistAboveCover && (
              <p className="opacity-80 text-xs font-medium mb-1">{subtitle}</p>
            )}

            {simpleSubtitle && subtitle && (
              <p className="text-xs opacity-80 drop-shadow line-clamp-2 mt-1 mb-1">
                {subtitle}
              </p>
            )}

            <HeaderInfoGenerator badges={badges} showFirstDot={false} />

            {hasSecondaryBadges && (
              <HeaderInfoGenerator
                badges={secondaryBadges}
                showFirstDot={false}
              />
            )}
          </div>
        </div>

        {!loaded ? (
          <ImageHeaderEffect className="bg-background-foreground" />
        ) : (
          <ImageHeaderEffect style={{ backgroundColor: bgColor }} />
        )}
      </div>

      {!customIcon && (
        <CustomLightBox
          open={open}
          close={setOpen}
          src={lightboxSrc}
          alt={coverArtAlt}
        />
      )}
    </div>
  );
}

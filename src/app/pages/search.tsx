import { ChevronRight, Pause, Play, SearchIcon } from "lucide-react";
import { startTransition, useRef } from "react";
import { useTranslation } from "react-i18next";
import { Link, useNavigate } from "react-router-dom";
import { useDebouncedCallback } from "use-debounce";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import {
  OutsideCover,
  type OutsideSongs,
  useOutsideSongs,
} from "@/app/components/companion/outside-songs";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { BrowseGenres } from "@/app/components/genres/browse-genres";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { Button } from "@/app/components/ui/button";
import { Input } from "@/app/components/ui/input";
import { useIsSongAvailable } from "@/app/hooks/use-song-availability";
import { useSongList } from "@/app/hooks/use-song-list";
import { requestDiscoverSearch } from "@/companion/discover-request";
import { useCompanionPreviewPlaying } from "@/companion/preview-playback";
import { resultKey } from "@/companion/results";
import type { DiscoveryResult } from "@/companion/types";
import {
  getOfflineSearchResults,
  useOfflineQuery,
} from "@/lib/offlineQueryClient";
import { AonsokuNativeData, isNativeDataAvailable } from "@/native/data/facade";
import { ROUTES } from "@/routes/routesList";
import { subsonic } from "@/service/subsonic";
import { usePlayerActions } from "@/store/player.store";
import { useMobileSearch } from "@/store/ui.store";
import { CoverArt } from "@/types/coverArtType";
import { Albums } from "@/types/responses/album";
import { ISimilarArtist } from "@/types/responses/artist";
import { Search } from "@/types/responses/search";
import { ISong } from "@/types/responses/song";
import { cn } from "@/lib/utils";
import { byteLength } from "@/utils/byteLength";
import { convertMinutesToMs } from "@/utils/convertSecondsToTime";
import { queryKeys } from "@/utils/queryKeys";

interface SearchResultItemProps {
  coverArt: string;
  coverArtType: CoverArt;
  albumId?: string;
  /** Of a song result: dims it while the song cannot be played. */
  songId?: string;
  title: string;
  subtitle: string;
  onRowClick: () => void;
  onPlayClick: () => void;
}

function SearchResultItem({
  coverArt,
  coverArtType,
  albumId,
  songId,
  title,
  subtitle,
  onRowClick,
  onPlayClick,
}: SearchResultItemProps) {
  const isAvailable = useIsSongAvailable(songId);
  return (
    <button
      type="button"
      className={cn(
        "flex min-h-14 w-full items-center gap-3 px-4 py-2 text-left active:bg-accent/50 hover-supported:bg-accent/40 md:px-6",
        !isAvailable && "opacity-50",
      )}
      onClick={() => startTransition(onRowClick)}
    >
      <CachedImage
        coverArtId={coverArt}
        coverArtType={coverArtType}
        albumId={albumId}
        alt={`${subtitle} - ${title}`}
        width={44}
        height={44}
        className="aspect-square object-cover rounded shadow flex-shrink-0"
      />
      <div className="flex flex-col justify-center flex-1 min-w-0">
        <span className="font-medium text-sm truncate">{title}</span>
        <span className="text-xs text-muted-foreground truncate">
          {subtitle}
        </span>
      </div>
      <Button
        variant="ghost"
        size="sm"
        className="size-11 p-0 rounded-full flex-shrink-0"
        onClick={(e) => {
          e.stopPropagation();
          startTransition(onPlayClick);
        }}
      >
        <Play className="w-4 h-4 fill-foreground" />
      </Button>
    </button>
  );
}

/** A song of an outside source: it plays here, or goes into the library. */
function OutsideResultItem({
  result,
  outside,
}: {
  result: DiscoveryResult;
  outside: OutsideSongs;
}) {
  const { t } = useTranslation();
  const preview = outside.preview(result);
  const playing = useCompanionPreviewPlaying(preview?.id ?? "");
  const names = (
    <>
      <OutsideCover result={result} className="size-11" />
      <span className="flex min-w-0 flex-1 flex-col justify-center">
        <span className="truncate text-sm font-medium">{result.title}</span>
        <span className="truncate text-xs text-muted-foreground">
          {[result.artist, result.album].filter(Boolean).join(" · ")}
        </span>
      </span>
      {preview && (
        <span className="flex size-11 shrink-0 items-center justify-center">
          {playing ? (
            <Pause className="size-4 fill-foreground" />
          ) : (
            <Play className="size-4 fill-foreground" />
          )}
        </span>
      )}
    </>
  );
  return (
    <div className="flex min-h-14 w-full items-center gap-1 px-4 py-2 active:bg-accent/50 hover-supported:bg-accent/40 md:px-6">
      {preview ? (
        <button
          type="button"
          className="flex min-w-0 flex-1 items-center gap-3 text-left"
          aria-label={`${t("companion.discover.preview")}: ${result.title}`}
          onClick={() => outside.play(preview)}
        >
          {names}
        </button>
      ) : (
        <div className="flex min-w-0 flex-1 items-center gap-3">{names}</div>
      )}
      {outside.canAdd(result) && (
        <AddToLibraryButton item={result} className="size-11" />
      )}
    </div>
  );
}

interface SectionProps {
  title: string;
  seeMoreHref?: string;
  onSeeMore?: () => void;
  children: React.ReactNode;
}

/** A caption above one kind of result, as on the native apps. */
const captionClass =
  "text-xs font-bold uppercase tracking-[0.6px] text-muted-foreground";

function ResultSection({
  title,
  seeMoreHref,
  onSeeMore,
  children,
}: SectionProps) {
  const { t } = useTranslation();
  return (
    <section className="flex flex-col">
      <div className="flex items-center px-4 py-2 md:px-6">
        {seeMoreHref ? (
          <Link
            to={seeMoreHref}
            onClick={onSeeMore}
            title={t("generic.seeMore")}
            className={`pressable flex min-w-0 items-center gap-1.5 ${captionClass}`}
          >
            <h3 className="truncate">{title}</h3>
            <ChevronRight className="size-3.5 shrink-0" aria-hidden="true" />
          </Link>
        ) : (
          <h3 className={`truncate ${captionClass}`}>{title}</h3>
        )}
      </div>
      {children}
    </section>
  );
}

async function nativeSearch(query: string, count: number): Promise<Search> {
  if (isNativeDataAvailable()) {
    const result = await AonsokuNativeData.search({
      query,
      artistCount: count,
      albumCount: count,
      songCount: count,
    });
    return {
      artist: result.artists as unknown as ISimilarArtist[],
      album: result.albums as unknown as Albums[],
      song: result.songs as unknown as ISong[],
    };
  }
  return getOfflineSearchResults({
    query,
    artistCount: count,
    albumCount: count,
    songCount: count,
  });
}

/**
 * The search page. On a phone it is the Search tab, under its title; in a
 * wide window it is a sidebar row whose page is the field at full width with
 * no heading, as on the iPad and the Mac. Before anything is searched it
 * offers the genres; Escape clears the field.
 */
export default function SearchPage() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const inputRef = useRef<HTMLInputElement>(null);
  const { query, setQuery } = useMobileSearch();
  const { playSong, setSongList } = usePlayerActions();
  const { getAlbumSongs, getArtistAllSongs } = useSongList();

  const enableQuery = byteLength(query) >= 3;

  const { data: searchResult } = useOfflineQuery(
    [...queryKeys.search, query],
    () =>
      subsonic.search.get({
        query,
        albumCount: 6,
        artistCount: 6,
        songCount: 6,
      }),
    {
      offlineFn: () => nativeSearch(query, 6),
      enabled: enableQuery,
      staleTime: convertMinutesToMs(5),
    },
  );

  const albums: Albums[] = searchResult?.album ?? [];
  const artists: ISimilarArtist[] = searchResult?.artist ?? [];
  const songs: ISong[] = searchResult?.song ?? [];

  const hasResults =
    albums.length > 0 || artists.length > 0 || songs.length > 0;
  const outside = useOutsideSongs(query, enableQuery);
  const showNoResults =
    enableQuery &&
    !hasResults &&
    !outside.isLoading &&
    !outside.error &&
    outside.results.length === 0;

  const composingRef = useRef(false);

  const debounced = useDebouncedCallback((value: string) => {
    setQuery(value);
  }, 500);

  function navigateWithFlush(to: string) {
    debounced.flush();
    navigate(to);
  }

  async function handlePlayAlbum(albumId: string, albumName: string) {
    const albumSongs = await getAlbumSongs(albumId);
    if (albumSongs) setSongList(albumSongs, 0, false, { albumId }, albumName);
  }

  async function handlePlayArtist(artist: ISimilarArtist) {
    const artistSongs = await getArtistAllSongs(artist.id);
    if (artistSongs) setSongList(artistSongs, 0, false, undefined, artist.name);
  }

  return (
    <div className="flex flex-col w-full h-full">
      <div className="sticky top-0 z-10 border-b bg-background md:top-header">
        <MobilePageHeader
          variant="root"
          title={t("sidebar.miniSearch")}
          showUserDropdown
        />
        <div className="px-content-area pb-3 pt-0 md:py-4">
          <div className="relative flex items-center">
            <SearchIcon className="absolute left-3 w-4 h-4 text-muted-foreground pointer-events-none" />
            <Input
              ref={inputRef}
              data-scroll-dismiss-keyboard="true"
              autoFocus
              defaultValue={query}
              placeholder={t("command.inputPlaceholder")}
              className="pl-9"
              autoCorrect="off"
              autoCapitalize="off"
              spellCheck={false}
              onKeyDown={(e) => {
                if (composingRef.current) return;
                if (e.key === "Enter") {
                  e.preventDefault();
                  debounced.flush();
                  inputRef.current?.blur();
                } else if (e.key === "Escape" && e.currentTarget.value) {
                  e.preventDefault();
                  e.stopPropagation();
                  e.currentTarget.value = "";
                  debounced.cancel();
                  setQuery("");
                }
              }}
              onCompositionStart={() => {
                composingRef.current = true;
              }}
              onCompositionEnd={(e) => {
                composingRef.current = false;
                debounced(e.currentTarget.value);
              }}
              onChange={(e) => {
                if (!composingRef.current) {
                  debounced(e.target.value);
                }
              }}
            />
          </div>
        </div>
      </div>

      <div className="flex-1 overflow-y-auto">
        {showNoResults && (
          <div className="flex justify-center items-center p-8">
            <p className="text-sm text-muted-foreground">
              {t("command.noResults")}
            </p>
          </div>
        )}

        {!enableQuery && <BrowseGenres className="px-content-area" />}

        {/* Artists first, as on the native apps: a name usually means the
            artist. */}
        {artists.length > 0 && (
          <ResultSection title={t("sidebar.artists")}>
            {artists.map((artist) => (
              <SearchResultItem
                key={artist.id}
                coverArt={artist.coverArt}
                coverArtType="artist"
                title={artist.name}
                subtitle={t("artist.info.albumsCount", {
                  count: artist.albumCount,
                })}
                onRowClick={() =>
                  navigateWithFlush(ROUTES.ARTIST.PAGE(artist.id))
                }
                onPlayClick={() => handlePlayArtist(artist)}
              />
            ))}
          </ResultSection>
        )}

        {albums.length > 0 && (
          <ResultSection
            title={t("sidebar.albums")}
            seeMoreHref={ROUTES.ALBUMS.SEARCH(query)}
          >
            {albums.map((album) => (
              <SearchResultItem
                key={album.id}
                coverArt={album.coverArt}
                coverArtType="album"
                title={album.name}
                subtitle={album.artist}
                onRowClick={() =>
                  navigateWithFlush(ROUTES.ALBUM.PAGE(album.id))
                }
                onPlayClick={() => handlePlayAlbum(album.id, album.name)}
              />
            ))}
          </ResultSection>
        )}

        {songs.length > 0 && (
          <ResultSection
            title={t("sidebar.songs")}
            seeMoreHref={ROUTES.SONGS.SEARCH(query)}
          >
            {songs.map((song) => (
              <SearchResultItem
                key={song.id}
                coverArt={song.coverArt}
                coverArtType="song"
                albumId={song.albumId}
                songId={song.id}
                title={song.title}
                subtitle={song.artist}
                onRowClick={() =>
                  navigateWithFlush(ROUTES.ALBUM.PAGE(song.albumId))
                }
                onPlayClick={() => playSong(song)}
              />
            ))}
          </ResultSection>
        )}

        {(outside.results.length > 0 || outside.isLoading || outside.error) && (
          <ResultSection
            title={t("companion.search.title")}
            seeMoreHref={ROUTES.COMPANION.DISCOVER}
            onSeeMore={() => {
              debounced.flush();
              requestDiscoverSearch(query);
            }}
          >
            {outside.isLoading && (
              <p className="px-4 py-2 text-sm text-muted-foreground md:px-6">
                {t("companion.search.searching")}
              </p>
            )}
            {outside.error && (
              <p className="flex items-center gap-2 px-4 py-2 text-sm text-muted-foreground md:px-6">
                {t("companion.search.failed")}
                <Button
                  variant="link"
                  size="sm"
                  className="h-auto p-0"
                  onClick={outside.retry}
                >
                  {t("companion.search.retry")}
                </Button>
              </p>
            )}
            {outside.results.map((result) => (
              <OutsideResultItem
                key={resultKey(result)}
                result={result}
                outside={outside}
              />
            ))}
          </ResultSection>
        )}
      </div>
    </div>
  );
}

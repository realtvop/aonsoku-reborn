import { mergeArtistAlbums } from "@aonsoku/core/companion-shared";
import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useParams } from "react-router-dom";
import ImageHeader from "@/app/components/album/image-header";
import ArtistTopSongs from "@/app/components/artist/artist-top-songs";
import { ArtistActions, ArtistBiography } from "@/app/components/artist/info";
import {
  getLatestRelease,
  LatestRelease,
} from "@/app/components/artist/latest-release";
import RelatedArtistsList from "@/app/components/artist/related-artists";
import { LibraryAlbumShelf } from "@/app/components/companion/library-album-shelf";
import { ArtistFallback } from "@/app/components/fallbacks/artists";
import { PreviewListFallback } from "@/app/components/fallbacks/home-fallbacks";
import { TopSongsTableFallback } from "@/app/components/fallbacks/table-fallbacks";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { BadgesData } from "@/app/components/header-info";
import PreviewList from "@/app/components/home/preview-list";
import ListWrapper from "@/app/components/list-wrapper";
import {
  useGetArtist,
  useGetArtistInfo,
  useGetTopSongs,
} from "@/app/hooks/use-artist";
import ErrorPage from "@/app/pages/error-page";
import { useCompanionLibraryPage } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { sortRecentAlbums } from "@/utils/album";

export default function Artist() {
  const { t } = useTranslation();
  const { artistId } = useParams() as { artistId: string };
  const [accentColor, setAccentColor] = useState("");

  const {
    data: artist,
    isLoading: artistIsLoading,
    isFetched,
  } = useGetArtist(artistId);
  const { data: artistInfo, isLoading: artistInfoIsLoading } =
    useGetArtistInfo(artistId);
  const { data: topSongs, isLoading: topSongsIsLoading } = useGetTopSongs(
    artist?.name,
  );

  const page = useCompanionLibraryPage("artist", artistId);
  const merged = useMemo(
    () => (page ? mergeArtistAlbums(page, artist?.album ?? []) : null),
    [page, artist],
  );

  if (artistIsLoading) return <ArtistFallback />;
  if (isFetched && !artist) {
    return <ErrorPage status={404} statusText="Not Found" />;
  }
  if (!artist) return <ArtistFallback />;

  function getSongCount() {
    if (!artist) return null;
    if (artist.albumCount === undefined) return null;
    if (artist.albumCount === 0) return null;
    if (!artist.album) return null;
    let artistSongCount = 0;

    artist.album.forEach((album) => {
      artistSongCount += album.songCount;
    });

    return t("playlist.songCount", { count: artistSongCount });
  }

  function formatAlbumCount() {
    if (!artist) return null;
    if (artist.albumCount === undefined) return null;
    if (artist.albumCount === 0) return null;

    return t("artist.info.albumsCount", { count: artist.albumCount });
  }

  const albumCount = formatAlbumCount();
  const songCount = getSongCount();

  const badges: BadgesData = [
    {
      content: albumCount,
      type: "link",
      link: ROUTES.ALBUMS.ARTIST(artist.id, artist.name),
    },
    {
      content: songCount,
      type: "link",
      link: ROUTES.SONGS.ARTIST_TRACKS(artist.id, artist.name),
    },
  ];

  const recentAlbums = artist.album ? sortRecentAlbums(artist.album) : [];
  const newestOwn = getLatestRelease(recentAlbums);
  // The library's newest is not the latest when the source has a newer one.
  const isOutdated =
    newestOwn !== null &&
    merged !== null &&
    [...merged.albums, ...merged.singles, ...merged.live].some(
      ({ album, result }) =>
        !album &&
        Number(result?.releaseDate?.slice(0, 4)) > (newestOwn.year ?? 0),
    );
  const latestRelease = isOutdated ? null : newestOwn;

  return (
    <div className="w-full">
      <MobilePageHeader
        variant="sub"
        title={artist.name}
        accentColor={accentColor}
        showSpacer={false}
      />
      <ImageHeader
        type={t("artist.headline")}
        title={artist.name}
        coverArtId={artist.coverArt}
        coverArtType="artist"
        coverArtSize="700"
        coverArtAlt={artist.name}
        badges={badges}
        onColorExtracted={setAccentColor}
      />

      {/* The native apps' order: the newest album, the top songs, the albums,
          the biography and similar artists. */}
      <ListWrapper>
        <ArtistActions artist={artist} />

        {latestRelease && <LatestRelease album={latestRelease} />}

        {topSongsIsLoading && !page && <TopSongsTableFallback />}
        {(page || (topSongs && !topSongsIsLoading)) && (
          <ArtistTopSongs
            topSongs={topSongs ?? []}
            page={page}
            artist={artist}
          />
        )}

        {merged ? (
          <>
            <LibraryAlbumShelf
              title={t("sidebar.albums")}
              albums={merged.albums}
            />
            <LibraryAlbumShelf
              title={t("companion.library.singles")}
              albums={merged.singles}
            />
            <LibraryAlbumShelf
              title={t("companion.library.live")}
              albums={merged.live}
            />
          </>
        ) : (
          recentAlbums.length > 0 && (
            <PreviewList
              title={t("artist.recentAlbums")}
              list={recentAlbums}
              moreTitle={t("album.more.discography")}
              moreRoute={ROUTES.ALBUMS.ARTIST(artist.id, artist.name)}
            />
          )
        )}

        <ArtistBiography artist={artist} />

        {artistInfoIsLoading && <PreviewListFallback />}
        {artistInfo?.similarArtist && !artistInfoIsLoading && (
          <RelatedArtistsList
            title={t("artist.relatedArtists")}
            similarArtists={artistInfo.similarArtist}
          />
        )}
      </ListWrapper>
    </div>
  );
}

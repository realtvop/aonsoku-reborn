import { lazy, Suspense } from "react";
import {
  createHashRouter,
  type LoaderFunctionArgs,
  Navigate,
  replace,
} from "react-router-dom";
import {
  AlbumFallback,
  AlbumsFallback,
} from "@/app/components/fallbacks/album-fallbacks";
import {
  ArtistFallback,
  ArtistsFallback,
} from "@/app/components/fallbacks/artists";
import { HomeFallback } from "@/app/components/fallbacks/home-fallbacks";
import { PlaylistFallback } from "@/app/components/fallbacks/playlist-fallbacks";
import {
  InfinitySongListFallback,
  MobileLibraryFallback,
  PlaylistsListFallback,
  RadiosListFallback,
} from "@/app/components/fallbacks/song-fallbacks";
import { settingsLinkRoute } from "@/app/components/settings/links";
import { loginLoader } from "@/routes/loginLoader";
import { protectedLoader } from "@/routes/protectedLoader";
import { ROUTES } from "@/routes/routesList";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";

const BaseLayout = lazy(() => import("@/app/layout/base"));
const Album = lazy(() => import("@/app/pages/albums/album"));
const AlbumsList = lazy(() => import("@/app/pages/albums/list"));
const Artist = lazy(() => import("@/app/pages/artists/artist"));
const ArtistsList = lazy(() => import("@/app/pages/artists/list"));
const ErrorPage = lazy(() => import("@/app/pages/error-page"));
const Login = lazy(() => import("@/app/pages/login"));
const PlaylistsPage = lazy(() => import("@/app/pages/playlists/list"));
const Playlist = lazy(() => import("@/app/pages/playlists/playlist"));
const Radios = lazy(() => import("@/app/pages/radios/radios-list"));
const SongList = lazy(() => import("@/app/pages/songs/songlist"));
const Home = lazy(() => import("@/app/pages/home"));
const MobileLibrary = lazy(() => import("@/app/pages/mobile/library"));
const SearchPage = lazy(() => import("@/app/pages/search"));
const MobileSettings = lazy(() => import("@/app/pages/mobile/settings"));
const MiniPlayerPage = lazy(() => import("@/app/pages/mini-player"));
const CompanionDiscover = lazy(() => import("@/app/pages/companion/discover"));
const CompanionRuns = lazy(() => import("@/app/pages/companion/runs"));
const CompanionRun = lazy(() => import("@/app/pages/companion/run"));
const CompanionFeed = lazy(() => import("@/app/pages/companion/feed"));
const CompanionItem = lazy(() => import("@/app/pages/companion/item"));
const CompanionFiles = lazy(() => import("@/app/pages/companion/files"));
const CompanionSettings = lazy(() => import("@/app/pages/companion/settings"));

/**
 * `?page=` opens a page of the phone's settings. An entry that has become a
 * link (the Companion settings, now in Discovery) sends old links there.
 */
function mobileSettingsLoader({ request }: LoaderFunctionArgs) {
  const page = new URL(request.url).searchParams.get("page");
  const route = settingsLinkRoute(page);
  return route ? replace(route) : null;
}

export const router = createHashRouter([
  {
    path: ROUTES.LIBRARY.HOME,
    element: <BaseLayout />,
    loader: protectedLoader,
    shouldRevalidate: () => false,
    children: [
      {
        id: "home",
        path: ROUTES.LIBRARY.HOME,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<HomeFallback />}>
            <Home />
          </Suspense>
        ),
      },
      {
        id: "artists",
        path: ROUTES.LIBRARY.ARTISTS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<ArtistsFallback />}>
            <ArtistsList />
          </Suspense>
        ),
      },
      {
        id: "songs",
        path: ROUTES.LIBRARY.SONGS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<InfinitySongListFallback />}>
            <SongList />
          </Suspense>
        ),
      },
      {
        id: "albums",
        path: ROUTES.LIBRARY.ALBUMS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<AlbumsFallback />}>
            <AlbumsList />
          </Suspense>
        ),
      },
      {
        id: "favorites",
        path: ROUTES.LIBRARY.FAVORITES,
        errorElement: <ErrorPage />,
        element: (
          <Navigate replace to={ROUTES.PLAYLIST.PAGE(FAVORITES_PLAYLIST_ID)} />
        ),
      },
      {
        id: "playlists",
        path: ROUTES.LIBRARY.PLAYLISTS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<PlaylistsListFallback />}>
            <PlaylistsPage />
          </Suspense>
        ),
      },
      {
        id: "radios",
        path: ROUTES.LIBRARY.RADIOS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<RadiosListFallback />}>
            <Radios />
          </Suspense>
        ),
      },
      {
        id: "artist",
        path: ROUTES.ARTIST.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<ArtistFallback />}>
            <Artist />
          </Suspense>
        ),
      },
      {
        id: "album",
        path: ROUTES.ALBUM.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<AlbumFallback />}>
            <Album />
          </Suspense>
        ),
      },
      {
        id: "playlist",
        path: ROUTES.PLAYLIST.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<PlaylistFallback />}>
            <Playlist />
          </Suspense>
        ),
      },
      {
        id: "mobile-library",
        path: ROUTES.MOBILE.LIBRARY,
        errorElement: <ErrorPage />,
        element: (
          <Suspense fallback={<MobileLibraryFallback />}>
            <MobileLibrary />
          </Suspense>
        ),
      },
      {
        id: "search",
        path: ROUTES.SEARCH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <SearchPage />
          </Suspense>
        ),
      },
      {
        id: "mobile-settings",
        path: ROUTES.MOBILE.SETTINGS,
        loader: mobileSettingsLoader,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <MobileSettings />
          </Suspense>
        ),
      },
      {
        id: "companion-discover",
        path: ROUTES.COMPANION.DISCOVER,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionDiscover />
          </Suspense>
        ),
      },
      {
        id: "companion-runs",
        path: ROUTES.COMPANION.RUNS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionRuns />
          </Suspense>
        ),
      },
      {
        id: "companion-run",
        path: ROUTES.COMPANION.RUN.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionRun />
          </Suspense>
        ),
      },
      {
        id: "companion-feed",
        path: ROUTES.COMPANION.FEED.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionFeed />
          </Suspense>
        ),
      },
      {
        id: "companion-item",
        path: ROUTES.COMPANION.ITEM.PATH,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionItem />
          </Suspense>
        ),
      },
      {
        id: "companion-files",
        path: ROUTES.COMPANION.FILES,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionFiles />
          </Suspense>
        ),
      },
      {
        id: "companion-settings",
        path: ROUTES.COMPANION.SETTINGS,
        errorElement: <ErrorPage />,
        element: (
          <Suspense>
            <CompanionSettings />
          </Suspense>
        ),
      },
      {
        id: "error",
        path: "*",
        element: (
          <Suspense>
            <ErrorPage />
          </Suspense>
        ),
      },
    ],
  },
  {
    id: "login",
    path: ROUTES.SERVER_CONFIG,
    loader: loginLoader,
    element: (
      <Suspense>
        <Login />
      </Suspense>
    ),
  },
  {
    id: "mini-player",
    path: ROUTES.MINI_PLAYER,
    element: (
      <Suspense>
        <MiniPlayerPage />
      </Suspense>
    ),
  },
]);

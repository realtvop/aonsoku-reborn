import {
  DiscAlbumIcon,
  ListMusicIcon,
  Mic2Icon,
  Music2Icon,
  RadioIcon,
} from "lucide-react";
import { ElementType } from "react";
import { useTranslation } from "react-i18next";
import { Link, useLocation } from "react-router-dom";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { FavoritesArtwork } from "@/app/components/playlist/favorites-artwork";
import { useDisplayedPlaylists } from "@/app/hooks/use-displayed-playlists";
import { cn } from "@/lib/utils";
import { ROUTES } from "@/routes/routesList";
import { useAppPages } from "@/store/app.store";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";

interface LibraryRowProps {
  icon: ElementType;
  label: string;
  to: string;
  active?: boolean;
  favorites?: boolean;
}

function LibraryRow({
  icon: Icon,
  label,
  to,
  active,
  favorites,
}: LibraryRowProps) {
  return (
    <Link
      to={to}
      className={cn(
        "flex min-h-14 items-center gap-3 rounded-lg px-3 text-sm font-medium active:bg-accent/70",
        active ? "bg-accent text-foreground" : "text-foreground/90",
      )}
    >
      <span className="flex size-10 shrink-0 items-center justify-center rounded-lg bg-border">
        {favorites ? (
          <FavoritesArtwork className="rounded-lg" />
        ) : (
          <Icon className="size-5" />
        )}
      </span>
      <span className="min-w-0 flex-1 truncate">{label}</span>
    </Link>
  );
}

export default function MobileLibrary() {
  const { t } = useTranslation();
  const location = useLocation();
  const { hideRadiosSection } = useAppPages();

  const playlists = useDisplayedPlaylists();

  const libraryLinks = [
    {
      icon: Mic2Icon,
      label: t("sidebar.artists"),
      to: ROUTES.LIBRARY.ARTISTS,
    },
    {
      icon: Music2Icon,
      label: t("sidebar.songs"),
      to: ROUTES.LIBRARY.SONGS,
    },
    {
      icon: DiscAlbumIcon,
      label: t("sidebar.albums"),
      to: ROUTES.LIBRARY.ALBUMS,
    },
    ...(hideRadiosSection
      ? []
      : [
          {
            icon: RadioIcon,
            label: t("sidebar.radios"),
            to: ROUTES.LIBRARY.RADIOS,
          },
        ]),
  ];

  return (
    <div className="w-full flex flex-col">
      <MobilePageHeader
        variant="root"
        title={t("sidebar.library")}
        showUserDropdown
      />
      <div className="px-4 flex flex-col gap-6">
        <div className="flex flex-col gap-1">
          {libraryLinks.map((item) => (
            <LibraryRow
              key={item.to}
              icon={item.icon}
              label={item.label}
              to={item.to}
              active={location.pathname.startsWith(item.to)}
            />
          ))}
        </div>

        <div className="flex flex-col gap-2">
          <h2 className="text-lg font-semibold px-1">
            {t("sidebar.playlists")}
          </h2>

          <div className="flex flex-col gap-1">
            {playlists.map((playlist) => (
              <LibraryRow
                key={playlist.id}
                icon={ListMusicIcon}
                favorites={playlist.id === FAVORITES_PLAYLIST_ID}
                label={playlist.name}
                to={ROUTES.PLAYLIST.PAGE(playlist.id)}
                active={location.pathname === ROUTES.PLAYLIST.PAGE(playlist.id)}
              />
            ))}
          </div>
        </div>
      </div>
    </div>
  );
}

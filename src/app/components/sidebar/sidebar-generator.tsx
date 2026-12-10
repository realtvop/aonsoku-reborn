import clsx from "clsx";
import { ListMusicIcon } from "lucide-react";
import { ElementType, Fragment, memo, useCallback } from "react";
import { useTranslation } from "react-i18next";
import { Link, useLocation } from "react-router-dom";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { PlaylistOptions } from "@/app/components/playlist/options";
import { ContextMenuProvider } from "@/app/components/table/context-menu";
import { Button } from "@/app/components/ui/button";
import { isSidebarRouteActive, SidebarItems } from "@/app/layout/sidebar-items";
import { ROUTES } from "@/routes/routesList";
import { useAppStore } from "@/store/app.store";
import { Playlist } from "@/types/responses/playlist";
import { GridViewWrapperType, resetGridClickedItem } from "@/utils/gridTools";

const ListMusic = memo(ListMusicIcon);
const MemoContextMenuProvider = memo(ContextMenuProvider);
const MemoPlaylistOptions = memo(PlaylistOptions);

export interface ISidebarItem {
  id: string;
  title: string;
  route: string;
  icon: ElementType;
}

export function SidebarGenerator({ list }: { list: ISidebarItem[] }) {
  const location = useLocation();
  const { t } = useTranslation();
  const hideRadiosSection = useAppStore().pages.hideRadiosSection;

  const isActive = useCallback(
    (route: string) => isSidebarRouteActive(route, location.pathname),
    [location.pathname],
  );

  return (
    <>
      {list.map((item) => {
        // Setting to show/hide Radios section
        if (hideRadiosSection && item.id === SidebarItems.Radios) return null;

        return (
          <Link
            to={item.route}
            key={item.id}
            tabIndex={-1}
            className={clsx(
              "block",
              // A section's inner pages still lead back to its first page.
              location.pathname === item.route && "pointer-events-none",
            )}
            onClick={() => {
              resetGridClickedItem({
                name: item.id as GridViewWrapperType,
              });
            }}
          >
            <Button
              variant={isActive(item.route) ? "secondary" : "ghost"}
              size="sm"
              className="w-full justify-start"
            >
              <item.icon className="w-4 h-4 mr-2" />
              {t(item.title)}
            </Button>
          </Link>
        );
      })}
    </>
  );
}

/**
 * A playlist's cover beside its name, as in the native iPad and Mac
 * sidebars. Favorite Songs draws its heart; a playlist without a cover gets
 * the playlist symbol on a tile.
 */
function SidebarPlaylistArtwork({ playlist }: { playlist: Playlist }) {
  if (!playlist.coverArt) {
    return (
      <span className="mr-2 flex size-6 shrink-0 items-center justify-center rounded-[5px] bg-muted">
        <ListMusic className="size-3.5 text-muted-foreground" />
      </span>
    );
  }

  return (
    <span className="relative mr-2 size-6 shrink-0 overflow-hidden rounded-[5px] bg-skeleton">
      <CachedImage
        coverArtId={playlist.coverArt}
        coverArtType="playlist"
        coverArtSize="100"
        alt=""
        effect="opacity"
        width="100%"
        height="100%"
        className="absolute inset-0 aspect-square h-full w-full object-cover"
      />
    </span>
  );
}

export function SidebarPlaylistGenerator({
  playlists,
}: {
  playlists: Playlist[];
}) {
  const location = useLocation();

  const isActive = useCallback(
    (id: string) => {
      return location.pathname === ROUTES.PLAYLIST.PAGE(id);
    },
    [location.pathname],
  );

  return (
    <Fragment>
      {playlists.map((playlist) => (
        <Fragment key={playlist.id}>
          <Link
            to={ROUTES.PLAYLIST.PAGE(playlist.id)}
            className="block"
            tabIndex={-1}
            onClick={(e) => {
              if (isActive(playlist.id)) {
                e.preventDefault();
              }
            }}
          >
            <MemoContextMenuProvider
              options={
                <MemoPlaylistOptions
                  variant="context"
                  playlist={playlist}
                  showPlay={true}
                />
              }
            >
              <Button
                variant={isActive(playlist.id) ? "secondary" : "ghost"}
                size="sm"
                className={clsx(
                  "w-full justify-start",
                  isActive(playlist.id) &&
                    "cursor-default hover-supported:bg-accent",
                )}
              >
                <SidebarPlaylistArtwork playlist={playlist} />
                <span className="w-full truncate text-left">
                  {playlist.name}
                </span>
              </Button>
            </MemoContextMenuProvider>
          </Link>
        </Fragment>
      ))}
    </Fragment>
  );
}

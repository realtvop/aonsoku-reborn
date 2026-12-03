import { PlusIcon } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { ShadowHeader } from "@/app/components/album/shadow-header";
import { HeaderTitle } from "@/app/components/header-title";
import { Button } from "@/app/components/ui/button";
import { DataTableList } from "@/app/components/ui/data-table-list";
import { Input } from "@/app/components/ui/input";
import { useDisplayedPlaylists } from "@/app/hooks/use-displayed-playlists";
import { playlistsColumns } from "@/app/tables/playlists-columns";
import { ROUTES } from "@/routes/routesList";
import { usePlaylists } from "@/store/playlists.store";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import { matchesAllTokens, tokenizeQuery } from "@/utils/search";

export default function PlaylistsPage() {
  const { setPlaylistDialogState } = usePlaylists();
  const { t } = useTranslation();

  const playlists = useDisplayedPlaylists();

  const columns = playlistsColumns();
  const navigate = useNavigate();

  const [search, setSearch] = useState("");
  const tokens = tokenizeQuery(search);
  const visible = playlists.filter(
    ({ name }) => tokens.length === 0 || matchesAllTokens(tokens, [name]),
  );
  const favoritesFirst = visible[0]?.id === FAVORITES_PLAYLIST_ID;

  return (
    <div className="w-full min-h-content">
      <ShadowHeader
        showGlassEffect={false}
        fixed={false}
        className="relative w-full justify-between items-center"
      >
        <div className="w-full flex items-center justify-between">
          <HeaderTitle
            title={t("sidebar.playlists")}
            count={playlists.length}
          />

          <div className="flex items-center gap-2">
            <Input
              aria-label={t("options.playlist.search")}
              placeholder={t("options.playlist.search")}
              value={search}
              onChange={(event) => setSearch(event.target.value)}
            />
            <Button
              size="sm"
              variant="default"
              className="px-4"
              onClick={() => setPlaylistDialogState(true)}
            >
              <PlusIcon className="w-5 h-5 -ml-[3px]" />
              <span className="ml-2">{t("playlist.form.create.title")}</span>
            </Button>
          </div>
        </div>
      </ShadowHeader>

      <div className="w-full">
        <DataTableList
          columns={columns}
          data={visible}
          sortRows
          pinFirstRow={favoritesFirst}
          noRowsMessage={t("common.noResults")}
          handlePlaySong={(row) =>
            navigate(ROUTES.PLAYLIST.PAGE(row.original.id))
          }
          allowRowSelection={false}
          dataType="playlist"
        />
      </div>
    </div>
  );
}

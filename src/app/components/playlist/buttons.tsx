import { useTranslation } from "react-i18next";
import { Actions } from "@/app/components/actions";
import { useOptions } from "@/app/hooks/use-options";
import { usePlayerActions } from "@/store/player.store";
import {
  FAVORITES_PLAYLIST_ID,
  PlaylistWithEntries,
} from "@/types/responses/playlist";
import { PlaylistOptions } from "./options";

interface PlaylistButtonsProps {
  playlist: PlaylistWithEntries;
}

export function PlaylistButtons({ playlist }: PlaylistButtonsProps) {
  const { t } = useTranslation();
  const { setSongList } = usePlayerActions();
  const { playPlaylist } = useOptions();

  const buttonsTooltips = {
    play: t("playlist.buttons.play", { name: playlist.name }),
    shuffle: t("playlist.buttons.shuffle", { name: playlist.name }),
    options: t("playlist.buttons.options", { name: playlist.name }),
  };

  return (
    <Actions.Container>
      <Actions.Button
        tooltip={buttonsTooltips.shuffle}
        onClick={() =>
          setSongList(
            playlist.entry,
            undefined,
            true,
            playlist.id === FAVORITES_PLAYLIST_ID
              ? undefined
              : { playlistId: playlist.id },
            playlist.name,
          )
        }
        disabled={!playlist.entry?.length}
      >
        <Actions.ShuffleIcon />
      </Actions.Button>

      <Actions.Button
        tooltip={buttonsTooltips.play}
        buttonStyle="primary"
        className="md:order-first"
        onClick={() => playPlaylist(playlist)}
        disabled={!playlist.entry?.length}
      >
        <Actions.PlayIcon />
      </Actions.Button>

      <Actions.Dropdown
        tooltip={buttonsTooltips.options}
        options={
          <PlaylistOptions
            playlist={playlist}
            disablePlayNext={!playlist.entry?.length}
            disableAddLast={!playlist.entry?.length}
          />
        }
      />
    </Actions.Container>
  );
}

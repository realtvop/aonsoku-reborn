import { useMemo } from "react";
import { SourceTracksContext } from "@/app/components/companion/source-track";
import { MobileSongList } from "@/app/components/mobile/mobile-media-list";
import PlaySongButton from "@/app/components/table/play-button";
import { Badge } from "@/app/components/ui/badge";
import { DataTable } from "@/app/components/ui/data-table";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { useIsMobile } from "@/app/hooks/use-mobile";
import type { SourceSongs } from "@/app/hooks/use-source-songs";
import { songsColumns } from "@/app/tables/songs-columns";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import type { ColumnFilter } from "@/types/columnFilter";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";

/**
 * A source's songs in the library's own song table (a song list on phones).
 * Songs the library has are its songs in every way; the others carry their
 * source's icon and the actions of `source-track.tsx`.
 */
export function SourceSongList({
  list,
  capabilities,
  onDownload,
  numbers = "none",
  showAlbum = true,
}: {
  list: SourceSongs;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
  /** An album's own track numbers, or the places of a chart. */
  numbers?: "track" | "rank" | "none";
  showAlbum?: boolean;
}) {
  const { entries, songs, play } = list;
  const isMobile = useIsMobile();
  const hasHover = useHasHover();

  const tracks = useMemo(() => {
    const byId = new Map(entries.map(({ song, result }) => [song.id, result]));
    return {
      find: (songId: string) => byId.get(songId),
      capabilities,
      onDownload,
    };
  }, [entries, capabilities, onDownload]);

  const columns = useMemo(
    () =>
      songsColumns({ hasHover }).map((column): typeof column => {
        // A library song may be numbered for another release of the album.
        if (column.id === "trackNumber") {
          return {
            ...column,
            cell: ({ row }) => (
              <PlaySongButton
                trackNumber={
                  entries[row.index]?.result.trackNumber ?? row.index + 1
                }
                trackId={row.original.id}
              />
            ),
          };
        }
        if (column.id === "duration") {
          return {
            ...column,
            cell: ({ row }) =>
              row.original.duration
                ? convertSecondsToTime(row.original.duration)
                : null,
          };
        }
        if (column.id === "contentType") {
          return {
            ...column,
            cell: ({ row }) => {
              const quality =
                row.original.suffix.toUpperCase() ||
                entries[row.index]?.result.qualityHint;
              return quality ? (
                <Badge variant="secondary">{quality}</Badge>
              ) : null;
            },
          };
        }
        return column;
      }),
    [hasHover, entries],
  );

  const hasQuality = entries.some(
    ({ song, result }) => song.suffix || result.qualityHint,
  );
  const shown: ColumnFilter[] = [
    ...(numbers === "track" ? (["trackNumber"] as const) : []),
    ...(numbers === "rank" ? (["index"] as const) : []),
    "title",
    ...(showAlbum ? (["album"] as const) : []),
    "duration",
    ...(hasQuality ? (["contentType"] as const) : []),
    "select",
  ];

  return (
    <SourceTracksContext.Provider value={tracks}>
      {isMobile ? (
        <MobileSongList
          songs={songs}
          onPlaySong={(index) => play(entries[index])}
        />
      ) : (
        <DataTable
          columns={columns}
          data={songs}
          handlePlaySong={(row) => play(entries[row.index])}
          columnFilter={shown}
          // The menu of several songs is for library songs only.
          allowRowSelection={false}
          variant="modern"
        />
      )}
    </SourceTracksContext.Provider>
  );
}

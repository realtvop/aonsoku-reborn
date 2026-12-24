import { flexRender } from "@tanstack/react-table";
import { useMemo } from "react";
import { SourceTracksContext } from "@/app/components/companion/source-track";
import { MobileSongList } from "@/app/components/mobile/mobile-media-list";
import PlaySongButton from "@/app/components/table/play-button";
import { Badge } from "@/app/components/ui/badge";
import { DataTable } from "@/app/components/ui/data-table";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { useIsMobile } from "@/app/hooks/use-mobile";
import type { SongPlayer } from "@/app/hooks/use-source-songs";
import { songsColumns } from "@/app/tables/songs-columns";
import { isCompanionPreviewId } from "@/companion/preview-song";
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
  showListening = false,
}: {
  list: SongPlayer;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
  /** An album's own track numbers, or the places of a chart. */
  numbers?: "track" | "rank" | "none";
  showAlbum?: boolean;
  /** Plays, last played and bit rate, as on an album of the library. */
  showListening?: boolean;
}) {
  const { entries, songs, play } = list;
  const isMobile = useIsMobile();
  const hasHover = useHasHover();

  const tracks = useMemo(() => {
    const byId = new Map(
      entries.flatMap(({ song, result }) =>
        result ? [[song.id, result]] : [],
      ),
    );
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
                  entries[row.index]?.result?.trackNumber ??
                  (row.original.track || row.index + 1)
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
        // A song that is not in the library has no plays and no file.
        if (column.id === "playCount" || column.id === "bitRate") {
          return {
            ...column,
            cell: (context) =>
              isCompanionPreviewId(context.row.original.id)
                ? null
                : flexRender(column.cell, context),
          };
        }
        if (column.id === "contentType") {
          return {
            ...column,
            cell: (context) => {
              const { row } = context;
              if (row.original.suffix) return flexRender(column.cell, context);
              const quality = entries[row.index]?.result?.qualityHint;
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
    ({ song, result }) => song.suffix || result?.qualityHint,
  );
  const shown: ColumnFilter[] = [
    ...(numbers === "track" ? (["trackNumber"] as const) : []),
    ...(numbers === "rank" ? (["index"] as const) : []),
    "title",
    ...(showAlbum ? (["album"] as const) : []),
    "duration",
    ...(showListening ? (["playCount", "played", "bitRate"] as const) : []),
    ...(hasQuality ? (["contentType"] as const) : []),
    "select",
  ];

  const hasDiscs =
    numbers === "track" &&
    new Set(songs.map((song) => song.discNumber || 1)).size > 1;

  return (
    <SourceTracksContext.Provider value={tracks}>
      {isMobile ? (
        <MobileSongList
          songs={songs}
          onPlaySong={(index) => play(entries[index])}
          getIndexLabel={
            numbers === "track"
              ? (song, index) =>
                  entries[index]?.result?.trackNumber ??
                  (song.track || index + 1)
              : undefined
          }
          showDiscNumber={hasDiscs}
        />
      ) : (
        <DataTable
          columns={columns}
          data={songs}
          handlePlaySong={(row) => play(entries[row.index])}
          columnFilter={shown}
          // The menu of several songs is for library songs only.
          allowRowSelection={false}
          showDiscNumber={hasDiscs}
          variant="modern"
        />
      )}
    </SourceTracksContext.Provider>
  );
}

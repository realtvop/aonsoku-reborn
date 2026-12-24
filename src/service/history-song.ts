import { subsonic } from "@/service/subsonic";
import type { ISong } from "@/types/responses/song";

/**
 * The library's song in the place of one that another device played, which
 * holds little more than its names; the song itself while offline.
 */
export async function fullHistorySong(song: ISong): Promise<ISong> {
  if (song.suffix) return song;
  try {
    return (await subsonic.songs.getSong(song.id)) ?? song;
  } catch {
    return song;
  }
}

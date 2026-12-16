import {
  getOfflineSearchResults,
  useOfflineQuery,
} from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useLibraryCaching } from "@/store/cache.store";
import type { Search } from "@/types/responses/search";
import { byteLength } from "@/utils/byteLength";
import { convertMinutesToMs } from "@/utils/convertSecondsToTime";
import { queryKeys } from "@/utils/queryKeys";

const RESULT_COUNT = 6;

function hasNoResults({ artist, album, song }: Search) {
  return !artist?.length && !album?.length && !song?.length;
}

/** Search across the library, for the search page and the command menu. */
export function useLibrarySearch(query: string, enabled = true) {
  const libraryCaching = useLibraryCaching();
  // The library can be searched by the initials of a two-character name.
  const isSearching =
    enabled && byteLength(query.trim()) >= (libraryCaching ? 2 : 3);
  const options = {
    query,
    albumCount: RESULT_COUNT,
    artistCount: RESULT_COUNT,
    songCount: RESULT_COUNT,
  };

  const { data } = useOfflineQuery<Search>(
    [...queryKeys.search, query],
    async () => (await subsonic.search.get(options)) ?? {},
    {
      offlineFn: () => getOfflineSearchResults(options),
      isEmpty: hasNoResults,
      table: "songs",
      enabled: isSearching,
      staleTime: convertMinutesToMs(5),
    },
  );

  return { isSearching, results: isSearching ? data : undefined };
}

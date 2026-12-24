import { OptionsButtons } from "@/app/components/options/buttons";
import { audioKey, cacheManager } from "@/service/cache";
import { useIsAudioCached } from "@/store/cache-index.store";

/** Download, or Remove download, for a library song. */
export function SongDownloadMenuItem({
  variant,
  songId,
}: {
  variant: "context" | "dropdown";
  songId: string;
}) {
  const isCached = useIsAudioCached(songId);
  return isCached ? (
    <OptionsButtons.RemoveDownload
      variant={variant}
      onClick={(e) => {
        e.stopPropagation();
        cacheManager.evictItem(audioKey(songId));
      }}
    />
  ) : (
    <OptionsButtons.DownloadSong
      variant={variant}
      onClick={(e) => {
        e.stopPropagation();
        cacheManager.cacheSong(songId);
      }}
    />
  );
}

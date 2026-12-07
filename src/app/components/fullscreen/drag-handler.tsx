import { useIsWideFullscreenViewport } from "@/app/hooks/use-mobile";
import { isDesktop, isLinux } from "@/utils/desktop";

export function FullscreenDragHandler() {
  const isWideViewport = useIsWideFullscreenViewport();

  if (!isDesktop() || !isLinux || !isWideViewport) return null;

  return (
    <div className="absolute h-header left-0 right-[94px] electron-drag z-10" />
  );
}

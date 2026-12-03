import { FullscreenSettings } from "../appearance/fullscreen";
import { SidebarContent } from "../content/sidebar";
import { LangSelect } from "../language/lang-select";

export function General() {
  return (
    <div className="space-y-4">
      <LangSelect />
      <SidebarContent />
      <FullscreenSettings />
    </div>
  );
}

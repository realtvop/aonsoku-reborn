import { LyricsSettings } from "../audio/lyrics";
import { Services } from "../privacy/services";

export function Lyrics() {
  return (
    <div className="space-y-4">
      <LyricsSettings />
      <Services />
    </div>
  );
}

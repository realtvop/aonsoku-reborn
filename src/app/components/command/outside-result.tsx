import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import { resultKey } from "@/app/components/companion/explore";
import {
  OutsideCover,
  type OutsideSongs,
} from "@/app/components/companion/outside-songs";
import { Button } from "@/app/components/ui/button";
import { CommandGroup, CommandItem } from "@/app/components/ui/command";
import { requestDiscoverSearch } from "@/companion/discover-request";
import { ROUTES } from "@/routes/routesList";
import {
  CustomGroup,
  CustomGroupHeader,
  CustomHeaderLink,
} from "./command-group";
import type { CommandItemProps } from "./command-menu";

type OutsideResultProps = CommandItemProps & {
  query: string;
  outside: OutsideSongs;
};

/** Songs of outside sources: choosing one plays it, Add keeps the menu. */
export function CommandOutsideResult({
  query,
  outside,
  runCommand,
}: OutsideResultProps) {
  const { t } = useTranslation();
  const navigate = useNavigate();

  return (
    <CustomGroup>
      <CustomGroupHeader>
        <span>{t("companion.search.title")}</span>
        <CustomHeaderLink
          onClick={() =>
            runCommand(() => {
              requestDiscoverSearch(query);
              navigate(ROUTES.COMPANION.DISCOVER);
            })
          }
        >
          {t("generic.seeMore")}
        </CustomHeaderLink>
      </CustomGroupHeader>
      {outside.isLoading && (
        <p className="px-4 py-2 text-sm text-muted-foreground">
          {t("companion.search.searching")}
        </p>
      )}
      {outside.error && (
        <p className="flex items-center gap-2 px-4 py-2 text-sm text-muted-foreground">
          {t("companion.search.failed")}
          <Button
            variant="link"
            size="sm"
            className="h-auto p-0"
            onClick={outside.retry}
          >
            {t("companion.search.retry")}
          </Button>
        </p>
      )}
      <CommandGroup>
        {outside.results.map((result) => {
          const preview = outside.preview(result);
          return (
            <CommandItem
              key={`outside-${resultKey(result)}`}
              value={`outside-${resultKey(result)}`}
              className="border mb-1"
              onSelect={() => {
                if (preview) runCommand(() => outside.play(preview));
              }}
            >
              <div className="flex w-full min-w-0 items-center gap-2">
                <OutsideCover result={result} className="size-10" />
                <div className="flex min-w-0 flex-1 flex-col justify-center">
                  <span className="truncate text-sm font-medium">
                    {result.title}
                  </span>
                  <span className="truncate text-xs text-muted-foreground">
                    {result.artist}
                  </span>
                </div>
                {outside.canAdd(result) && (
                  <AddToLibraryButton
                    item={result}
                    onLeave={() => runCommand(() => {})}
                  />
                )}
              </div>
            </CommandItem>
          );
        })}
      </CommandGroup>
    </CustomGroup>
  );
}

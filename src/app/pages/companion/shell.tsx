import { FolderOpen, ListChecks, Settings } from "lucide-react";
import { type ReactNode, useEffect } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { CompanionUpdatesBadge } from "@/app/components/companion/updates-badge";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { Button } from "@/app/components/ui/button";
import {
  type CompanionSection,
  isSectionEnabled,
  useCompanionGate,
} from "@/app/pages/companion/gate";
import { preloadCompanionPages } from "@/app/pages/companion/preload";
import type { CompanionCapabilities } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCompanionCapabilities, useCompanionKey } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";

/**
 * Discovery's ways to its other pages: runs and files where the server has
 * them, and always the settings, so a broken connection can be fixed.
 */
function SectionLinks({ compact = false }: { compact?: boolean }) {
  const { t } = useTranslation();
  const { url } = useCompanionKey();
  const { data } = useCompanionCapabilities();
  if (!url) return null;
  const links = [
    {
      id: "runs",
      route: ROUTES.COMPANION.RUNS,
      icon: ListChecks,
      shown: isSectionEnabled("runs", data),
    },
    {
      id: "files",
      route: ROUTES.COMPANION.FILES,
      icon: FolderOpen,
      shown: isSectionEnabled("files", data),
    },
    {
      id: "settings",
      route: ROUTES.COMPANION.SETTINGS,
      icon: Settings,
      shown: true,
    },
  ].filter((link) => link.shown);
  return links.map(({ id, route, icon: Icon }) => {
    const label = t(`companion.tabs.${id}`);
    return (
      <Button
        key={id}
        asChild
        variant="ghost"
        size={compact ? "icon" : "sm"}
        className={cn("relative", compact && "size-9 rounded-full")}
      >
        <Link to={route} aria-label={compact ? label : undefined} title={label}>
          <Icon className={compact ? "size-5" : "mr-2 size-4"} />
          {!compact && label}
          {id === "settings" && (
            <CompanionUpdatesBadge
              className={
                compact ? "absolute -right-0.5 -top-0.5 h-4 min-w-4" : "ml-1.5"
              }
            />
          )}
        </Link>
      </Button>
    );
  });
}

/** A page's title row and content, below its mobile header. */
function PageBody({
  title,
  actions,
  isRoot = false,
  children,
}: {
  title: string;
  actions?: ReactNode;
  isRoot?: boolean;
  children: ReactNode;
}) {
  return (
    <div className="px-content-area pb-8 pt-2 md:pt-6">
      <div
        className={cn(
          "mb-4 min-h-9 flex-wrap items-center justify-between gap-2",
          // On phones Discovery's own header has both.
          isRoot ? "hidden md:flex" : "flex",
        )}
      >
        <h1
          id="detail-page-title"
          className="min-w-0 truncate text-2xl font-bold tracking-tight"
        >
          {title}
        </h1>
        {actions && <div className="flex items-center gap-2">{actions}</div>}
      </div>
      {children}
    </div>
  );
}

/** A page one level below Discovery, or below the page that opened it. */
export function CompanionSubPage({
  title,
  actions,
  children,
}: {
  title: string;
  actions?: ReactNode;
  children: ReactNode;
}) {
  return (
    <div className="w-full">
      <MobilePageHeader
        variant="sub"
        title={title}
        transparentTheme="default"
      />
      <PageBody title={title} actions={actions}>
        {children}
      </PageBody>
    </div>
  );
}

/** Discovery itself: it browses and searches; the rest is a page away. */
export function CompanionDiscoverShell({
  children,
}: {
  children: (capabilities: CompanionCapabilities) => ReactNode;
}) {
  const { t } = useTranslation();
  const { url } = useCompanionKey();
  const { capabilities, notice } = useCompanionGate("discover");

  // The pages a press away then open with no blank frame.
  useEffect(() => {
    if (url) preloadCompanionPages();
  }, [url]);

  return (
    <div className="w-full">
      <MobilePageHeader
        variant="root"
        title={t("companion.title")}
        actions={<SectionLinks compact />}
        showUserDropdown
      />
      <PageBody title={t("companion.title")} actions={<SectionLinks />} isRoot>
        {capabilities ? children(capabilities) : notice}
      </PageBody>
    </div>
  );
}

/** Runs and Files: a page of their module, with its gate. */
export function CompanionSectionPage({
  section,
  actions,
  children,
}: {
  section: CompanionSection;
  /** Header actions, with the content only. */
  actions?: ReactNode;
  children: (capabilities: CompanionCapabilities) => ReactNode;
}) {
  const { t } = useTranslation();
  const { capabilities, notice } = useCompanionGate(section);
  return (
    <CompanionSubPage
      title={t(`companion.tabs.${section}`)}
      actions={capabilities ? actions : undefined}
    >
      {capabilities ? children(capabilities) : notice}
    </CompanionSubPage>
  );
}

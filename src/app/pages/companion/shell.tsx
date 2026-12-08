import { AlertCircle, Loader2, ServerCog } from "lucide-react";
import { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Link, useNavigate } from "react-router-dom";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { companionErrorMessage } from "@/app/components/settings/pages/companion";
import { Button } from "@/app/components/ui/button";
import { useIsMobile } from "@/app/hooks/use-mobile";
import type { CompanionCapabilities } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCompanionCapabilities, useCompanionKey } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { useAppSettings } from "@/store/app.store";

export type CompanionTab = "discovery" | "runs" | "files";

const TABS: {
  id: CompanionTab;
  route: string;
  enabled: (c: CompanionCapabilities) => boolean;
}[] = [
  {
    id: "discovery",
    route: ROUTES.COMPANION.DISCOVERY,
    enabled: (c) => c.modules.discovery.enabled,
  },
  {
    id: "runs",
    route: ROUTES.COMPANION.RUNS,
    enabled: (c) => c.modules.workflow.enabled,
  },
  {
    id: "files",
    route: ROUTES.COMPANION.FILES,
    enabled: (c) => c.modules.library.enabled,
  },
];

/** Opens Companion settings: the dialog on wide windows, a page on phones. */
export function useOpenCompanionSettings() {
  const isMobile = useIsMobile();
  const navigate = useNavigate();
  const { setOpenDialog, setCurrentPage } = useAppSettings();
  return () => {
    if (isMobile) {
      navigate(`${ROUTES.MOBILE.SETTINGS}?page=companion`);
    } else {
      setCurrentPage("companion");
      setOpenDialog(true);
    }
  };
}

function EmptyState({
  icon: Icon,
  title,
  description,
  action,
}: {
  icon: typeof ServerCog;
  title: string;
  description?: string;
  action?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center justify-center gap-3 px-6 py-20 text-center">
      <Icon className="size-10 text-muted-foreground" />
      <h2 className="text-lg font-semibold">{title}</h2>
      {description && (
        <p className="max-w-md text-sm text-muted-foreground">{description}</p>
      )}
      {action}
    </div>
  );
}

interface CompanionShellProps {
  tab: CompanionTab;
  /** Header actions on the right of the tabs. */
  actions?: ReactNode;
  children: (capabilities: CompanionCapabilities) => ReactNode;
}

/**
 * Header, tabs and connection gate shared by the Companion pages. Each tab
 * is its own route, so `KeepAliveOutlet` keeps their state apart; the active
 * tab comes from the page, never from the live location.
 */
export function CompanionShell({
  tab,
  actions,
  children,
}: CompanionShellProps) {
  const { t } = useTranslation();
  const { url } = useCompanionKey();
  const capabilities = useCompanionCapabilities();
  const openSettings = useOpenCompanionSettings();
  const data = capabilities.data;
  const tabs = data ? TABS.filter((item) => item.enabled(data)) : [];

  let body: ReactNode;
  if (!url) {
    body = (
      <EmptyState
        icon={ServerCog}
        title={t("companion.notConfigured.title")}
        description={t("companion.notConfigured.description")}
        action={
          <Button onClick={openSettings}>
            {t("companion.notConfigured.action")}
          </Button>
        }
      />
    );
  } else if (capabilities.isPending) {
    body = (
      <div className="flex justify-center py-20">
        <Loader2 className="size-6 animate-spin text-muted-foreground" />
      </div>
    );
  } else if (capabilities.error || !data || data.auth.authenticated === false) {
    body = (
      <EmptyState
        icon={AlertCircle}
        title={
          capabilities.error
            ? companionErrorMessage(capabilities.error, t)
            : t("companion.unauthorized")
        }
        action={
          <div className="flex gap-2">
            <Button variant="outline" onClick={() => capabilities.refetch()}>
              {t("companion.settings.test")}
            </Button>
            <Button onClick={openSettings}>
              {t("companion.notConfigured.action")}
            </Button>
          </div>
        }
      />
    );
  } else if (!TABS.find((item) => item.id === tab)?.enabled(data)) {
    body = (
      <EmptyState icon={AlertCircle} title={t("companion.moduleDisabled")} />
    );
  } else {
    body = children(data);
  }

  return (
    <div className="flex w-full flex-col">
      <MobilePageHeader
        variant="root"
        title={t("companion.title")}
        showUserDropdown
      />
      <div className="px-content-area pt-2 md:pt-6">
        <h1 className="hidden text-2xl font-bold tracking-tight md:block">
          {t("companion.title")}
        </h1>
        {tabs.length > 0 && (
          <div className="mt-2 flex flex-wrap items-center gap-2 md:mt-4">
            <nav className="flex gap-1 rounded-full bg-muted p-1">
              {tabs.map((item) => (
                <Link
                  key={item.id}
                  to={item.route}
                  className={cn(
                    "rounded-full px-4 py-1.5 text-sm font-medium transition-colors",
                    item.id === tab
                      ? "bg-background text-foreground shadow-sm"
                      : "text-muted-foreground hover-supported:text-foreground",
                  )}
                >
                  {t(`companion.tabs.${item.id}`)}
                </Link>
              ))}
            </nav>
            <div className="ml-auto flex items-center gap-2">{actions}</div>
          </div>
        )}
      </div>
      <div className="px-content-area pb-8 pt-4">{body}</div>
    </div>
  );
}

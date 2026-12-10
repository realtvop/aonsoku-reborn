import { AlertCircle, Loader2, ServerCog } from "lucide-react";
import { ReactNode, useEffect } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { CompanionUpdatesBadge } from "@/app/components/companion/updates-badge";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { Button } from "@/app/components/ui/button";
import { preloadCompanionTabs } from "@/app/pages/companion/tabs";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionCapabilities } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCompanionCapabilities, useCompanionKey } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { landOnCompanionSettings } from "@/store/companion-settings.store";

/** The tabs a server module provides; each needs a working connection. */
export type CompanionModuleTab = "discover" | "runs" | "files";

const MODULE_TABS: {
  id: CompanionModuleTab;
  route: string;
  enabled: (c: CompanionCapabilities) => boolean;
}[] = [
  {
    id: "discover",
    route: ROUTES.COMPANION.DISCOVER,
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

/**
 * The gates' way to the Settings tab, where the connection is fixed: every
 * gate that shows it is about the connection, so it opens Connection.
 */
function OpenSettingsButton() {
  const { t } = useTranslation();
  return (
    <Button asChild>
      <Link
        to={ROUTES.COMPANION.SETTINGS}
        onClick={() => landOnCompanionSettings(true)}
      >
        {t("companion.notConfigured.action")}
      </Link>
    </Button>
  );
}

type CompanionShellProps =
  | {
      tab: CompanionModuleTab;
      /** Header actions on the right of the tabs, with the content only. */
      actions?: ReactNode;
      /** Shown once the server answers and the tab's module is on. */
      children: (capabilities: CompanionCapabilities) => ReactNode;
    }
  | {
      tab: "settings";
      /** Never gated: this is where the connection is set up and fixed. */
      children: ReactNode;
    };

/**
 * Header, tabs and connection gate shared by the Companion pages. Each tab
 * is its own route, so `KeepAliveOutlet` keeps their state apart; the active
 * tab comes from the page, never from the live location.
 *
 * The module tabs follow the server's capabilities. Settings is always the
 * last tab once a server is configured, also while it cannot be reached or
 * rejects the token, so the connection can be fixed. Without a server the
 * tabs are hidden and only the Settings page has something to show: the
 * form that connects one.
 */
export function CompanionShell(props: CompanionShellProps) {
  const { tab } = props;
  const { t } = useTranslation();
  const { url } = useCompanionKey();
  const capabilities = useCompanionCapabilities();
  const data = capabilities.data;
  const moduleTabs = data
    ? MODULE_TABS.filter((item) => item.enabled(data))
    : [];

  // The first switch to another tab then shows it at once, with no blank
  // frame while its code loads.
  useEffect(() => {
    if (url) preloadCompanionTabs();
  }, [url]);

  let body: ReactNode;
  // The page's actions only make sense beside its own content.
  let actions: ReactNode = null;
  if (props.tab === "settings") {
    body = props.children;
  } else if (!url) {
    body = (
      <EmptyState
        icon={ServerCog}
        title={t("companion.notConfigured.title")}
        description={t("companion.notConfigured.description")}
        action={<OpenSettingsButton />}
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
            <OpenSettingsButton />
          </div>
        }
      />
    );
  } else if (!moduleTabs.some((item) => item.id === props.tab)) {
    body = (
      <EmptyState icon={AlertCircle} title={t("companion.moduleDisabled")} />
    );
  } else {
    body = props.children(data);
    actions = props.actions;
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
        {url && (
          <div className="mt-2 flex flex-wrap items-center gap-2 md:mt-4">
            <nav className="no-scrollbar flex max-w-full gap-1 overflow-x-auto rounded-full bg-muted p-1">
              {moduleTabs.map((item) => (
                <TabLink key={item.id} to={item.route} active={item.id === tab}>
                  {t(`companion.tabs.${item.id}`)}
                </TabLink>
              ))}
              <TabLink
                to={ROUTES.COMPANION.SETTINGS}
                active={tab === "settings"}
              >
                {t("companion.tabs.settings")}
                <CompanionUpdatesBadge className="ml-1.5" />
              </TabLink>
            </nav>
            {actions && (
              <div className="ml-auto flex items-center gap-2">{actions}</div>
            )}
          </div>
        )}
      </div>
      <div className="px-content-area pb-8 pt-4">{body}</div>
    </div>
  );
}

function TabLink({
  to,
  active,
  children,
}: {
  to: string;
  active: boolean;
  children: ReactNode;
}) {
  return (
    <Link
      to={to}
      aria-current={active ? "page" : undefined}
      className={cn(
        "flex shrink-0 items-center whitespace-nowrap rounded-full px-4 py-1.5 text-sm font-medium transition-colors",
        active
          ? "bg-background text-foreground shadow-sm"
          : "text-muted-foreground hover-supported:text-foreground",
      )}
    >
      {children}
    </Link>
  );
}

import { AlertCircle, Loader2, ServerCog } from "lucide-react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { Button } from "@/app/components/ui/button";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionCapabilities } from "@/companion/types";
import { useCompanionCapabilities, useCompanionKey } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { landOnCompanionSettings } from "@/store/companion-settings.store";

/** The sections a server module provides; each needs a working connection. */
export type CompanionSection = "discover" | "runs" | "files";

const ENABLED: Record<
  CompanionSection,
  (capabilities: CompanionCapabilities) => boolean
> = {
  discover: (c) => c.modules.discovery.enabled,
  runs: (c) => c.modules.workflow.enabled,
  files: (c) => c.modules.library.enabled,
};

export const isSectionEnabled = (
  section: CompanionSection,
  capabilities: CompanionCapabilities | undefined,
) => Boolean(capabilities && ENABLED[section](capabilities));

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
 * The gates' way to the Settings page, where the connection is fixed: every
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

type Gate =
  | { capabilities: CompanionCapabilities; notice: null }
  | { capabilities: null; notice: ReactNode };

/**
 * What a Companion page needs before it can show anything: a configured
 * server that answers, accepts this device and has the module on. Until
 * then `notice` says what is missing.
 */
export function useCompanionGate(section: CompanionSection): Gate {
  const { t } = useTranslation();
  const { url } = useCompanionKey();
  const { data, error, isPending, refetch } = useCompanionCapabilities();

  if (!url) {
    return {
      capabilities: null,
      notice: (
        <EmptyState
          icon={ServerCog}
          title={t("companion.notConfigured.title")}
          description={t("companion.notConfigured.description")}
          action={<OpenSettingsButton />}
        />
      ),
    };
  }
  if (isPending) {
    return {
      capabilities: null,
      notice: (
        <div className="flex justify-center py-20">
          <Loader2 className="size-6 animate-spin text-muted-foreground" />
        </div>
      ),
    };
  }
  if (error || !data || data.auth.authenticated === false) {
    return {
      capabilities: null,
      notice: (
        <EmptyState
          icon={AlertCircle}
          title={
            error
              ? companionErrorMessage(error, t)
              : t("companion.unauthorized")
          }
          action={
            <div className="flex gap-2">
              <Button variant="outline" onClick={() => refetch()}>
                {t("companion.settings.test")}
              </Button>
              <OpenSettingsButton />
            </div>
          }
        />
      ),
    };
  }
  if (!isSectionEnabled(section, data)) {
    return {
      capabilities: null,
      notice: (
        <EmptyState icon={AlertCircle} title={t("companion.moduleDisabled")} />
      ),
    };
  }
  return { capabilities: data, notice: null };
}

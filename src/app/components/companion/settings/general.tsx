import { Plug } from "lucide-react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import type { CompanionSettingsAvailability } from "@/app/components/companion/settings/availability";
import { ConnectionStatus } from "@/app/components/companion/settings/connection";
import {
  SectionGroupTitle,
  SectionHeader,
} from "@/app/components/companion/settings/section-header";
import {
  Content,
  ContentItem,
  ContentItemForm,
  ContentItemTitle,
} from "@/app/components/settings/section";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/app/components/ui/select";
import { Switch } from "@/app/components/ui/switch";
import { useKeepAliveActive } from "@/app/layout/keep-alive-outlet";
import type {
  CompanionCapabilities,
  CompanionProviderStatus,
} from "@/companion/types";
import {
  useCompanionCapabilities,
  useCompanionMutations,
  useCompanionServices,
} from "@/queries/companion";
import { useCompanionStore } from "@/store/companion.store";
import { useCompanionSettingsStore } from "@/store/companion-settings.store";

function statusVariant(status: CompanionProviderStatus | string) {
  if (status === "healthy" || status === "ready") return "default" as const;
  if (status === "unavailable" || status === "failed") {
    return "destructive" as const;
  }
  return "secondary" as const;
}

/**
 * The server at a glance: whether it answers and its version, then, once
 * it does, its modules, its providers' health and its managed services.
 */
export function CompanionGeneral({
  availability,
}: {
  availability: CompanionSettingsAvailability;
}) {
  const { t } = useTranslation();
  const capabilities = useCompanionCapabilities();
  const open = useCompanionSettingsStore((state) => state.open);
  const data = availability === "ready" ? capabilities.data : undefined;

  return (
    <div className="w-full">
      <SectionHeader title={t("companion.settings.sections.general")} />
      <Content>
        <ContentItem>
          <ContentItemTitle>{t("companion.settings.status")}</ContentItemTitle>
          <ContentItemForm className="max-w-none flex-wrap gap-2 sm:w-auto sm:max-w-none">
            <ConnectionStatus />
            {availability === "offline" && (
              <Button
                size="sm"
                variant="outline"
                className="h-8 shrink-0"
                onClick={() => open("connection")}
              >
                <Plug className="mr-2 size-4" />
                {t("companion.settings.sections.connection")}
              </Button>
            )}
          </ContentItemForm>
        </ContentItem>
      </Content>
      {data && (
        <>
          <LibraryPages capabilities={data} />
          <Modules capabilities={data} />
          {data.providers.length > 0 && (
            <Group title={t("companion.settings.providers")}>
              <ul className="divide-y rounded-lg border">
                {data.providers.map((provider) => (
                  <li
                    key={provider.id}
                    className="flex items-center gap-3 px-3 py-2.5"
                  >
                    <div className="min-w-0 flex-1">
                      <p className="truncate text-sm">{provider.name}</p>
                      {provider.message && provider.status !== "healthy" && (
                        <p className="break-words text-xs text-muted-foreground">
                          {provider.message}
                        </p>
                      )}
                    </div>
                    <Badge variant={statusVariant(provider.status)}>
                      {t(`companion.status.${provider.status}`)}
                    </Badge>
                  </li>
                ))}
              </ul>
            </Group>
          )}
          <Services />
        </>
      )}
    </div>
  );
}

function Group({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="mt-6 flex flex-col gap-2">
      <SectionGroupTitle>{title}</SectionGroupTitle>
      {children}
    </section>
  );
}

/** Whether a source completes the library's pages, and which one does. */
function LibraryPages({
  capabilities,
}: {
  capabilities: CompanionCapabilities;
}) {
  const { t } = useTranslation();
  const {
    completesLibrary,
    librarySource,
    setCompletesLibrary,
    setLibrarySource,
  } = useCompanionStore();
  const sources = capabilities.providers.filter(({ identify }) => identify);
  if (sources.length === 0) return null;
  const chosen = sources.find(({ id }) => id === librarySource) ?? sources[0];
  return (
    <Content className="mt-2">
      <ContentItem>
        <ContentItemTitle info={t("companion.library.settingInfo")}>
          {t("companion.library.setting")}
        </ContentItemTitle>
        <ContentItemForm>
          <Switch
            checked={completesLibrary}
            onCheckedChange={setCompletesLibrary}
          />
        </ContentItemForm>
      </ContentItem>
      {completesLibrary && sources.length > 1 && (
        <ContentItem>
          <ContentItemTitle>{t("companion.library.source")}</ContentItemTitle>
          <ContentItemForm>
            <Select value={chosen.id} onValueChange={setLibrarySource}>
              <SelectTrigger className="h-8 ring-offset-transparent focus:ring-0 focus:ring-transparent text-left">
                <SelectValue />
              </SelectTrigger>
              <SelectContent align="end">
                {sources.map(({ id, name }) => (
                  <SelectItem key={id} value={id}>
                    {name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </ContentItemForm>
        </ContentItem>
      )}
    </Content>
  );
}

function Modules({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  const modules = capabilities.modules;
  const rows: { id: string; on: boolean; readOnly?: boolean }[] = [
    { id: "discovery", on: modules.discovery.enabled },
    { id: "workflow", on: modules.workflow.enabled },
    {
      id: "library",
      on: modules.library.enabled,
      readOnly: modules.library.readOnly,
    },
  ];

  return (
    <Group title={t("companion.settings.modules")}>
      <ul className="grid grid-cols-1 gap-2 sm:grid-cols-2 xl:grid-cols-3">
        {rows.map((row) => (
          <li
            key={row.id}
            className="flex items-center justify-between gap-2 rounded-lg border px-3 py-2.5"
          >
            <span className="truncate text-sm">
              {t(`companion.module.${row.id}`)}
            </span>
            <Badge variant={row.on ? "secondary" : "outline"}>
              {t(
                !row.on
                  ? "companion.status.disabled"
                  : row.readOnly
                    ? "companion.status.readOnly"
                    : "companion.status.enabled",
              )}
            </Badge>
          </li>
        ))}
      </ul>
    </Group>
  );
}

/** Managed services (shared warm daemons) with their warm-up button. */
function Services() {
  const { t } = useTranslation();
  // Polls only while this page shows, not from the hidden cached tab.
  const services = useCompanionServices(useKeepAliveActive());
  const { warmupService } = useCompanionMutations();
  const list = services.data?.services ?? [];
  if (list.length === 0) return null;
  return (
    <Group title={t("companion.settings.services")}>
      <ul className="divide-y rounded-lg border">
        {list.map((service) => (
          <li
            key={service.id}
            className="flex flex-wrap items-center gap-3 px-3 py-2"
            title={service.message ?? undefined}
          >
            <div className="min-w-0 flex-1">
              <p className="truncate text-sm">
                {service.name}{" "}
                <span className="text-muted-foreground">
                  ({service.activeJobs}/{service.maxConcurrentJobs})
                </span>
              </p>
              {service.message && service.status !== "ready" && (
                <p className="break-words text-xs text-muted-foreground">
                  {service.message}
                </p>
              )}
            </div>
            {service.status !== "ready" && (
              <Button
                size="sm"
                variant="ghost"
                className="h-7"
                disabled={warmupService.isPending}
                onClick={() => warmupService.mutate(service.id)}
              >
                {t("companion.settings.warmup")}
              </Button>
            )}
            <Badge variant={statusVariant(service.status)}>
              {t(`companion.status.${service.status}`)}
            </Badge>
          </li>
        ))}
      </ul>
    </Group>
  );
}

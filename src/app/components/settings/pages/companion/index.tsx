import { useQueryClient } from "@tanstack/react-query";
import { Loader2, Unplug } from "lucide-react";
import { FormEvent, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  Content,
  ContentItem,
  ContentItemForm,
  ContentItemTitle,
  ContentSeparator,
  Header,
  HeaderDescription,
  HeaderTitle,
  Root,
} from "@/app/components/settings/section";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { Input } from "@/app/components/ui/input";
import { CompanionError } from "@/companion/client";
import type {
  CompanionCapabilities,
  CompanionProviderStatus,
} from "@/companion/types";
import {
  useCompanionCapabilities,
  useCompanionMutations,
  useCompanionServices,
} from "@/queries/companion";
import {
  normalizeCompanionUrl,
  useCompanionStore,
} from "@/store/companion.store";

function statusVariant(status: CompanionProviderStatus | string) {
  if (status === "healthy" || status === "ready") return "default" as const;
  if (status === "unavailable" || status === "failed") {
    return "destructive" as const;
  }
  return "secondary" as const;
}

export function companionErrorMessage(
  error: unknown,
  t: (key: string, options?: Record<string, unknown>) => string,
) {
  if (error instanceof CompanionError) {
    if (error.status === 401) return t("companion.unauthorized");
    if (error.code === "NETWORK") return t("companion.unreachable");
    if (error.code === "MODULE_DISABLED") return t("companion.moduleDisabled");
    return error.message;
  }
  return error instanceof Error ? error.message : String(error);
}

export function CompanionSettings() {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { url, token, setConnection, clearConnection } = useCompanionStore();
  const [draftUrl, setDraftUrl] = useState(url);
  const [draftToken, setDraftToken] = useState(token);
  const capabilities = useCompanionCapabilities();

  useEffect(() => {
    setDraftUrl(url);
    setDraftToken(token);
  }, [url, token]);

  const mixedContent =
    typeof window !== "undefined" &&
    window.location.protocol === "https:" &&
    normalizeCompanionUrl(draftUrl).startsWith("http://");

  function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!draftUrl.trim()) return;
    setConnection({ url: draftUrl, token: draftToken });
    queryClient.invalidateQueries({ queryKey: ["companion"] });
    toast.success(t("companion.settings.saved"));
  }

  function handleDisconnect() {
    clearConnection();
    queryClient.removeQueries({ queryKey: ["companion"] });
  }

  return (
    <Root>
      <Header>
        <HeaderTitle>{t("companion.settings.title")}</HeaderTitle>
        <HeaderDescription>
          {t("companion.settings.description")}
        </HeaderDescription>
      </Header>
      <form onSubmit={handleSubmit}>
        <Content>
          <ContentItem>
            <ContentItemTitle info={t("companion.settings.urlInfo")}>
              {t("companion.settings.url")}
            </ContentItemTitle>
            <ContentItemForm className="max-w-none w-3/5">
              <Input
                value={draftUrl}
                onChange={(event) => setDraftUrl(event.target.value)}
                placeholder="http://localhost:4545"
                autoComplete="off"
                spellCheck={false}
              />
            </ContentItemForm>
          </ContentItem>
          <ContentItem>
            <ContentItemTitle info={t("companion.settings.tokenInfo")}>
              {t("companion.settings.token")}
            </ContentItemTitle>
            <ContentItemForm className="max-w-none w-3/5">
              <Input
                type="password"
                value={draftToken}
                onChange={(event) => setDraftToken(event.target.value)}
                autoComplete="off"
              />
            </ContentItemForm>
          </ContentItem>
          {mixedContent && (
            <p className="text-xs text-destructive">
              {t("companion.settings.mixedContent")}
            </p>
          )}
          <div className="flex justify-end gap-2 pt-1">
            {url && (
              <Button
                type="button"
                variant="outline"
                size="sm"
                onClick={handleDisconnect}
              >
                <Unplug className="mr-2 size-4" />
                {t("companion.settings.disconnect")}
              </Button>
            )}
            <Button type="submit" size="sm" disabled={!draftUrl.trim()}>
              {t("companion.settings.save")}
            </Button>
          </div>
        </Content>
      </form>

      {url && (
        <>
          <ContentSeparator />
          <Content>
            <ContentItem>
              <ContentItemTitle>
                {t("companion.settings.status")}
              </ContentItemTitle>
              <ContentItemForm className="max-w-none">
                <ConnectionStatus
                  loading={capabilities.isFetching && !capabilities.data}
                  data={capabilities.data}
                  error={capabilities.error}
                />
              </ContentItemForm>
            </ContentItem>
            {capabilities.data?.auth.authenticated !== false &&
              capabilities.data && (
                <CompanionDetails capabilities={capabilities.data} />
              )}
          </Content>
        </>
      )}
    </Root>
  );
}

function ConnectionStatus({
  loading,
  data,
  error,
}: {
  loading: boolean;
  data: CompanionCapabilities | undefined;
  error: unknown;
}) {
  const { t } = useTranslation();
  if (loading) {
    return (
      <span className="flex items-center gap-2 text-sm text-muted-foreground">
        <Loader2 className="size-4 animate-spin" />
        {t("companion.settings.checking")}
      </span>
    );
  }
  if (error || !data) {
    return (
      <span className="text-sm text-destructive">
        {error
          ? companionErrorMessage(error, t)
          : t("companion.settings.failed")}
      </span>
    );
  }
  if (data.auth.authenticated === false) {
    return (
      <span className="text-sm text-destructive">
        {t("companion.unauthorized")}
      </span>
    );
  }
  return (
    <Badge variant="default">
      {t("companion.settings.connected", { version: data.serverVersion })}
    </Badge>
  );
}

function CompanionDetails({
  capabilities,
}: {
  capabilities: CompanionCapabilities;
}) {
  const { t } = useTranslation();
  const services = useCompanionServices();
  const { warmupService } = useCompanionMutations();
  const modules = capabilities.modules;
  const moduleRows: { id: string; on: boolean; extra?: string }[] = [
    { id: "discovery", on: modules.discovery.enabled },
    { id: "workflow", on: modules.workflow.enabled },
    {
      id: "library",
      on: modules.library.enabled,
      extra: modules.library.readOnly
        ? t("companion.status.readOnly")
        : undefined,
    },
    { id: "coordination", on: modules.coordination.enabled },
  ];

  return (
    <>
      <ContentItem className="items-start">
        <ContentItemTitle>{t("companion.settings.modules")}</ContentItemTitle>
        <ContentItemForm className="max-w-none flex flex-wrap justify-end gap-1.5">
          {moduleRows.map((row) => (
            <Badge key={row.id} variant={row.on ? "secondary" : "outline"}>
              {t(`companion.module.${row.id}`)} ·{" "}
              {row.extra ??
                t(
                  row.on
                    ? "companion.status.enabled"
                    : "companion.status.disabled",
                )}
            </Badge>
          ))}
        </ContentItemForm>
      </ContentItem>
      {capabilities.providers.length > 0 && (
        <ContentItem className="items-start">
          <ContentItemTitle>
            {t("companion.settings.providers")}
          </ContentItemTitle>
          <ContentItemForm className="max-w-none flex flex-col items-end gap-1.5">
            {capabilities.providers.map((provider) => (
              <div
                key={provider.id}
                className="flex items-center gap-2 text-sm"
                title={provider.message ?? undefined}
              >
                <span>{provider.name}</span>
                <Badge variant={statusVariant(provider.status)}>
                  {t(`companion.status.${provider.status}`)}
                </Badge>
              </div>
            ))}
          </ContentItemForm>
        </ContentItem>
      )}
      {(services.data?.services.length ?? 0) > 0 && (
        <ContentItem className="items-start">
          <ContentItemTitle>
            {t("companion.settings.services")}
          </ContentItemTitle>
          <ContentItemForm className="max-w-none flex flex-col items-end gap-1.5">
            {services.data?.services.map((service) => (
              <div
                key={service.id}
                className="flex items-center gap-2 text-sm"
                title={service.message ?? undefined}
              >
                <span>
                  {service.name} ({service.activeJobs}/
                  {service.maxConcurrentJobs})
                </span>
                <Badge variant={statusVariant(service.status)}>
                  {t(`companion.status.${service.status}`)}
                </Badge>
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
              </div>
            ))}
          </ContentItemForm>
        </ContentItem>
      )}
    </>
  );
}

import { useQueryClient } from "@tanstack/react-query";
import { Loader2, RefreshCw, Unplug } from "lucide-react";
import { FormEvent, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { SectionHeader } from "@/app/components/companion/settings/section-header";
import {
  Content,
  ContentItem,
  ContentItemForm,
  ContentItemTitle,
  ContentSeparator,
} from "@/app/components/settings/section";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { Input } from "@/app/components/ui/input";
import { companionErrorMessage } from "@/companion/errors";
import { cn } from "@/lib/utils";
import { useCompanionCapabilities } from "@/queries/companion";
import {
  normalizeCompanionUrl,
  useCompanionStore,
} from "@/store/companion.store";
import { useCompanionSettingsStore } from "@/store/companion-settings.store";

/** Wide enough for an address, without stretching across the page. */
const FIELD_CLASS = "w-3/5 max-w-none sm:w-1/2 sm:max-w-md";

/**
 * The Companion Server's address and token, with the connection's status.
 * Without a server it is the whole Settings tab, titled for a first
 * connection.
 */
export function CompanionConnection({ first = false }: { first?: boolean }) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { url, token, setConnection, clearConnection } = useCompanionStore();
  const [draftUrl, setDraftUrl] = useState(url);
  const [draftToken, setDraftToken] = useState(token);
  const capabilities = useCompanionCapabilities();
  const openSection = useCompanionSettingsStore((state) => state.open);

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
    // The next server starts on the default page.
    openSection(null);
  }

  return (
    <div className="w-full">
      <SectionHeader
        title={t(
          first
            ? "companion.settings.title"
            : "companion.settings.sections.connection",
        )}
        description={t("companion.settings.description")}
      />
      <form onSubmit={handleSubmit}>
        <Content>
          <ContentItem>
            <ContentItemTitle info={t("companion.settings.urlInfo")}>
              {t("companion.settings.url")}
            </ContentItemTitle>
            <ContentItemForm className={FIELD_CLASS}>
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
            <ContentItemForm className={FIELD_CLASS}>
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
          <Content className="pt-2">
            <ContentItem>
              <ContentItemTitle>
                {t("companion.settings.status")}
              </ContentItemTitle>
              <ContentItemForm className="max-w-none flex-wrap gap-2 sm:w-auto sm:max-w-none">
                <ConnectionStatus />
                <Button
                  type="button"
                  size="sm"
                  variant="ghost"
                  className="h-8 shrink-0"
                  disabled={capabilities.isFetching}
                  onClick={() => capabilities.refetch()}
                >
                  <RefreshCw
                    className={cn(
                      "mr-2 size-4",
                      capabilities.isFetching && "animate-spin",
                    )}
                  />
                  {t("companion.settings.test")}
                </Button>
              </ContentItemForm>
            </ContentItem>
          </Content>
        </>
      )}
    </div>
  );
}

/** Whether the saved server answers this device, and its version. */
export function ConnectionStatus() {
  const { t } = useTranslation();
  const { data, error, isFetching } = useCompanionCapabilities();
  if (isFetching && !data) {
    return (
      <span className="flex items-center gap-2 text-sm text-muted-foreground">
        <Loader2 className="size-4 animate-spin" />
        {t("companion.settings.checking")}
      </span>
    );
  }
  if (error || !data) {
    return (
      <span className="text-right text-sm text-destructive">
        {error
          ? companionErrorMessage(error, t)
          : t("companion.settings.failed")}
      </span>
    );
  }
  if (data.auth.authenticated === false) {
    return (
      <span className="text-right text-sm text-destructive">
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

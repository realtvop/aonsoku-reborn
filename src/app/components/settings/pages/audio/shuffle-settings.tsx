import { useTranslation } from "react-i18next";
import {
  Content,
  ContentItem,
  ContentItemForm,
  ContentItemTitle,
  ContentSeparator,
  Header,
  HeaderTitle,
  Root,
} from "@/app/components/settings/section";
import { Switch } from "@/app/components/ui/switch";
import { useShuffleSettings } from "@/store/player.store";

export function ShuffleSettings() {
  const { t } = useTranslation();
  const { skipInPlaylists, setSkipInPlaylists } = useShuffleSettings();

  return (
    <Root>
      <Header>
        <HeaderTitle>{t("settings.audio.shuffle.group")}</HeaderTitle>
      </Header>
      <Content>
        <ContentItem>
          <ContentItemTitle>
            {t("settings.audio.shuffle.skipInPlaylists.label")}
          </ContentItemTitle>
          <ContentItemForm>
            <Switch
              checked={skipInPlaylists}
              onCheckedChange={setSkipInPlaylists}
            />
          </ContentItemForm>
        </ContentItem>
      </Content>
      <ContentSeparator />
    </Root>
  );
}

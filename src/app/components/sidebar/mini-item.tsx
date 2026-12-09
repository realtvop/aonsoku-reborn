import clsx from "clsx";
import { useTranslation } from "react-i18next";
import { Link, useLocation } from "react-router-dom";
import { ISidebarItem } from "@/app/components/sidebar/sidebar-generator";
import { Button } from "@/app/components/ui/button";
import { SimpleTooltip } from "@/app/components/ui/simple-tooltip";
import { isSidebarRouteActive } from "@/app/layout/sidebar-items";
import { GridViewWrapperType, resetGridClickedItem } from "@/utils/gridTools";

export function MiniSidebarItem({ item }: { item: ISidebarItem }) {
  const location = useLocation();
  const { t } = useTranslation();

  function isActive(route: string) {
    return isSidebarRouteActive(route, location.pathname);
  }

  return (
    <Link
      to={item.route}
      className={clsx(
        "w-full",
        location.pathname === item.route && "pointer-events-none",
      )}
      onClick={() => {
        resetGridClickedItem({ name: item.id as GridViewWrapperType });
      }}
    >
      <SimpleTooltip text={t(item.title)} side="right" delay={50}>
        <Button
          variant={isActive(item.route) ? "secondary" : "ghost"}
          className="w-full h-fit flex flex-col justify-center items-center gap-1"
        >
          <item.icon className="w-4 h-4" />
        </Button>
      </SimpleTooltip>
    </Link>
  );
}

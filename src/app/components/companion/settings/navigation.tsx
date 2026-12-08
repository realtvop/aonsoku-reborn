import {
  Activity,
  ChevronRight,
  FilePlus2,
  type LucideIcon,
  Plug,
  Puzzle,
  SlidersHorizontal,
  Workflow,
} from "lucide-react";
import { type ReactNode, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  type CompanionSettingsAvailability,
  sectionAvailable,
} from "@/app/components/companion/settings/availability";
import {
  PluginStatusDot,
  PluginUpdateMark,
} from "@/app/components/companion/settings/plugin-status";
import { NewWorkflowDialog } from "@/app/components/companion/settings/workflow-dialogs";
import {
  WorkflowFileMark,
  WorkflowSourceIcon,
  workflowFileLabel,
} from "@/app/components/companion/settings/workflow-status";
import { CompanionUpdatesBadge } from "@/app/components/companion/updates-badge";
import type { CompanionPlugin, CompanionWorkflowFile } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  type CompanionSettingsSection,
  type CompanionWorkflowTarget,
  useCompanionSettingsStore,
} from "@/store/companion-settings.store";

type TopSection = Exclude<CompanionSettingsSection, "plugin" | "workflow">;

const ENTRIES: { section: TopSection; icon: LucideIcon; labelKey: string }[] = [
  {
    section: "general",
    icon: Activity,
    labelKey: "companion.settings.sections.general",
  },
  {
    section: "connection",
    icon: Plug,
    labelKey: "companion.settings.sections.connection",
  },
  {
    section: "server",
    icon: SlidersHorizontal,
    labelKey: "companion.admin.title",
  },
  {
    section: "workflows",
    icon: Workflow,
    labelKey: "companion.workflows.title",
  },
  { section: "plugins", icon: Puzzle, labelKey: "companion.plugins.title" },
];

/** The title of a top-level page, as its navigation entry names it. */
export function sectionLabelKey(section: TopSection) {
  return ENTRIES.find((entry) => entry.section === section)?.labelKey ?? "";
}

interface NavigationProps {
  availability: CompanionSettingsAvailability;
  /** The page shown; null on the phones' list. */
  current: CompanionSettingsSection | null;
  pluginId: string | null;
  plugins: readonly CompanionPlugin[];
  /** The file the workflow page shows. */
  workflow: CompanionWorkflowTarget | null;
  workflows: readonly CompanionWorkflowFile[];
}

/** Opens a page from the navigation, at its top. */
function useSelect() {
  const open = useCompanionSettingsStore((state) => state.open);
  const openPlugin = useCompanionSettingsStore((state) => state.openPlugin);
  const openWorkflow = useCompanionSettingsStore((state) => state.openWorkflow);
  return {
    section: (section: CompanionSettingsSection) => {
      open(section);
      window.scrollTo(0, 0);
    },
    plugin: (id: string) => {
      openPlugin(id);
      window.scrollTo(0, 0);
    },
    workflow: (file: CompanionWorkflowFile) => {
      openWorkflow({ source: file.source, file: file.file });
      window.scrollTo(0, 0);
    },
  };
}

// The app settings dialog's list (`SidebarMenuButton`), without the
// sidebar context it needs.
const entryClass = cn(
  "flex w-full items-center gap-2 overflow-hidden rounded-md text-left text-sm outline-none ring-primary transition-colors",
  "hover-supported:bg-accent hover-supported:text-accent-foreground focus-visible:ring-2",
  "active:bg-accent active:text-accent-foreground",
  "data-[active=true]:bg-accent data-[active=true]:font-medium data-[active=true]:text-accent-foreground",
  "aria-disabled:cursor-not-allowed aria-disabled:opacity-50 aria-disabled:hover-supported:bg-transparent",
  "[&>svg]:size-4 [&>svg]:shrink-0",
);

/** Whether the workflow page shows this file. */
const showsWorkflow = (
  target: CompanionWorkflowTarget | null,
  file: CompanionWorkflowFile,
) =>
  target !== null &&
  target.newId === undefined &&
  target.source === file.source &&
  target.file === file.file;

/**
 * The Settings tab's pages from `md` up: General, Connection, Server
 * settings, Workflows and Plugins, with each workflow file under Workflows
 * and each installed plugin under Plugins. Pages that need a working
 * connection are disabled without one.
 */
export function CompanionSettingsNavigation({
  availability,
  current,
  pluginId,
  plugins,
  workflow,
  workflows,
}: NavigationProps) {
  const { t } = useTranslation();
  const select = useSelect();
  const [creating, setCreating] = useState(false);
  const pluginsAvailable = sectionAvailable("plugins", availability);
  const workflowsAvailable = sectionAvailable("workflows", availability);
  const unavailableHint = t("companion.settings.needsConnection");

  return (
    <nav aria-label={t("companion.tabs.settings")}>
      <ul className="flex flex-col gap-1">
        {ENTRIES.map((entry) => {
          const available = sectionAvailable(entry.section, availability);
          // A new workflow, not saved yet, has no entry of its own.
          const active =
            current === entry.section ||
            (entry.section === "workflows" &&
              current === "workflow" &&
              workflow?.newId !== undefined);
          return (
            <li key={entry.section}>
              <button
                type="button"
                className={cn(entryClass, "h-8 p-2")}
                data-active={active}
                aria-current={active ? "page" : undefined}
                aria-disabled={!available || undefined}
                title={available ? undefined : unavailableHint}
                onClick={() => available && select.section(entry.section)}
              >
                <entry.icon />
                <span className="min-w-0 flex-1 truncate">
                  {t(entry.labelKey)}
                </span>
                {entry.section === "plugins" && <CompanionUpdatesBadge />}
              </button>
              {entry.section === "workflows" && (
                <ul className="ml-3.5 mt-1 flex min-w-0 flex-col gap-1 border-l px-2.5 py-0.5">
                  {workflows.map((file) => {
                    const selected =
                      current === "workflow" && showsWorkflow(workflow, file);
                    const label = workflowFileLabel(file);
                    return (
                      <li key={`${file.source}/${file.file}`}>
                        <button
                          type="button"
                          className={cn(entryClass, "h-7 px-2")}
                          data-active={selected}
                          aria-current={selected ? "page" : undefined}
                          aria-disabled={!workflowsAvailable || undefined}
                          title={
                            workflowsAvailable ? file.file : unavailableHint
                          }
                          onClick={() =>
                            workflowsAvailable && select.workflow(file)
                          }
                        >
                          <WorkflowSourceIcon source={file.source} />
                          <span
                            className={cn(
                              "min-w-0 flex-1 truncate",
                              !file.active && "text-muted-foreground",
                            )}
                          >
                            {label}
                          </span>
                          <WorkflowFileMark file={file} />
                        </button>
                      </li>
                    );
                  })}
                  <li>
                    <button
                      type="button"
                      className={cn(
                        entryClass,
                        "h-7 px-2 text-muted-foreground",
                      )}
                      aria-disabled={!workflowsAvailable || undefined}
                      title={workflowsAvailable ? undefined : unavailableHint}
                      onClick={() => workflowsAvailable && setCreating(true)}
                    >
                      <FilePlus2 />
                      <span className="min-w-0 flex-1 truncate">
                        {t("companion.workflows.new")}
                      </span>
                    </button>
                  </li>
                </ul>
              )}
              {entry.section === "plugins" && plugins.length > 0 && (
                <ul className="ml-3.5 mt-1 flex min-w-0 flex-col gap-1 border-l px-2.5 py-0.5">
                  {plugins.map((plugin) => {
                    const selected =
                      current === "plugin" && pluginId === plugin.id;
                    return (
                      <li key={plugin.id}>
                        <button
                          type="button"
                          className={cn(entryClass, "h-7 px-2")}
                          data-active={selected}
                          aria-current={selected ? "page" : undefined}
                          aria-disabled={!pluginsAvailable || undefined}
                          title={
                            pluginsAvailable ? plugin.name : unavailableHint
                          }
                          onClick={() =>
                            pluginsAvailable && select.plugin(plugin.id)
                          }
                        >
                          <PluginStatusDot plugin={plugin} />
                          <span className="min-w-0 flex-1 truncate">
                            {plugin.name}
                          </span>
                          <PluginUpdateMark plugin={plugin} />
                        </button>
                      </li>
                    );
                  })}
                </ul>
              )}
            </li>
          );
        })}
      </ul>
      <NewWorkflowDialog
        open={creating}
        onOpenChange={setCreating}
        files={workflows}
      />
    </nav>
  );
}

/** Manage labels for the phones' first row of a group. */
const LIST_LABELS: Partial<Record<TopSection, string>> = {
  plugins: "companion.plugins.manage",
  workflows: "companion.workflows.manage",
};

/**
 * The phones' list of the same pages, workflow files grouped under
 * Workflows and plugins under Plugins; a page opens over it with a way
 * back.
 */
export function CompanionSettingsList({
  availability,
  plugins,
  workflows,
}: Omit<NavigationProps, "current" | "pluginId" | "workflow">) {
  const { t } = useTranslation();
  const select = useSelect();
  const [creating, setCreating] = useState(false);
  const pluginsAvailable = sectionAvailable("plugins", availability);
  const workflowsAvailable = sectionAvailable("workflows", availability);
  const unavailableHint = t("companion.settings.needsConnection");
  const row = (section: TopSection) => {
    const entry = ENTRIES.find((item) => item.section === section);
    if (!entry) return null;
    const available = sectionAvailable(section, availability);
    return (
      <ListRow
        icon={<entry.icon className="size-5 text-muted-foreground" />}
        label={t(LIST_LABELS[section] ?? entry.labelKey)}
        hint={available ? undefined : unavailableHint}
        disabled={!available}
        trailing={section === "plugins" && <CompanionUpdatesBadge />}
        onClick={() => select.section(section)}
      />
    );
  };

  return (
    <nav aria-label={t("companion.tabs.settings")} className="flex flex-col">
      <ul className="overflow-hidden rounded-lg border">
        {row("general")}
        {row("connection")}
        {row("server")}
      </ul>
      <h2 className="mb-1.5 mt-6 px-1 text-xs font-medium uppercase tracking-wide text-muted-foreground">
        {t("companion.workflows.title")}
      </h2>
      <ul className="overflow-hidden rounded-lg border">
        {row("workflows")}
        {workflows.map((file) => (
          <ListRow
            key={`${file.source}/${file.file}`}
            inset
            icon={<WorkflowSourceIcon source={file.source} />}
            label={workflowFileLabel(file)}
            disabled={!workflowsAvailable}
            trailing={<WorkflowFileMark file={file} />}
            onClick={() => select.workflow(file)}
          />
        ))}
        <ListRow
          inset
          icon={<FilePlus2 className="size-4 text-muted-foreground" />}
          label={t("companion.workflows.new")}
          disabled={!workflowsAvailable}
          onClick={() => setCreating(true)}
        />
      </ul>
      <NewWorkflowDialog
        open={creating}
        onOpenChange={setCreating}
        files={workflows}
      />
      <h2 className="mb-1.5 mt-6 px-1 text-xs font-medium uppercase tracking-wide text-muted-foreground">
        {t("companion.plugins.title")}
      </h2>
      <ul className="overflow-hidden rounded-lg border">
        {row("plugins")}
        {plugins.map((plugin) => (
          <ListRow
            key={plugin.id}
            inset
            icon={<PluginStatusDot plugin={plugin} />}
            label={plugin.name}
            disabled={!pluginsAvailable}
            trailing={<PluginUpdateMark plugin={plugin} />}
            onClick={() => select.plugin(plugin.id)}
          />
        ))}
      </ul>
    </nav>
  );
}

function ListRow({
  icon,
  label,
  hint,
  trailing,
  disabled,
  inset,
  onClick,
}: {
  icon: ReactNode;
  label: string;
  hint?: string;
  trailing?: ReactNode;
  disabled: boolean;
  /** A plugin or workflow file, indented under its group. */
  inset?: boolean;
  onClick: () => void;
}) {
  return (
    <li className="border-b last:border-b-0">
      <button
        type="button"
        disabled={disabled}
        onClick={onClick}
        className={cn(
          "flex w-full items-center gap-3 px-4 py-3.5 text-left active:bg-accent/50 disabled:opacity-50",
          inset && "pl-8",
        )}
      >
        <span className="flex size-5 shrink-0 items-center justify-center">
          {icon}
        </span>
        <span className="flex min-w-0 flex-1 flex-col">
          <span className="truncate text-sm">{label}</span>
          {hint && (
            <span className="text-xs text-muted-foreground">{hint}</span>
          )}
        </span>
        {trailing}
        <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
      </button>
    </li>
  );
}

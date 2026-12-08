import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { toast } from "react-toastify";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/app/components/ui/alert-dialog";
import { busyRuns, companionErrorMessage } from "@/companion/errors";
import { ROUTES } from "@/routes/routesList";

type Runs = { id: string; workflowName: string }[];

/**
 * Changing a plugin restarts it, which stops the downloads runs are making
 * with it. `guard` tries without force; when runs depend on the plugin it
 * names them and offers to go ahead anyway. Other errors become a toast.
 */
export function usePluginBusyGuard() {
  const { t } = useTranslation();
  const [pending, setPending] = useState<{
    runs: Runs;
    retry: () => Promise<void>;
  } | null>(null);

  /**
   * Runs `task`; true when it succeeded. `handle` gets the first say over
   * an error and returns true when it dealt with it.
   */
  async function guard(
    task: (force: boolean) => Promise<void>,
    handle?: (error: unknown) => boolean,
  ): Promise<boolean> {
    try {
      await task(false);
      return true;
    } catch (error) {
      if (handle?.(error)) return false;
      const runs = busyRuns(error);
      if (runs && runs.length > 0) {
        setPending({ runs, retry: () => task(true) });
      } else {
        toast.error(companionErrorMessage(error, t));
      }
      return false;
    }
  }

  async function confirm() {
    const current = pending;
    setPending(null);
    if (!current) return;
    try {
      await current.retry();
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  const dialog = (
    <AlertDialog
      open={pending !== null}
      onOpenChange={(open) => !open && setPending(null)}
    >
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>
            {t("companion.plugins.busyTitle")}
          </AlertDialogTitle>
          <AlertDialogDescription>
            {t("companion.plugins.busyDescription", {
              count: pending?.runs.length ?? 0,
            })}
          </AlertDialogDescription>
        </AlertDialogHeader>
        <ul className="flex max-h-40 flex-col gap-1 overflow-y-auto text-sm">
          {pending?.runs.map((run) => (
            <li key={run.id} className="truncate">
              <Link
                to={ROUTES.COMPANION.RUN.PAGE(run.id)}
                className="underline-offset-2 hover:underline"
                onClick={() => setPending(null)}
              >
                {run.workflowName}
              </Link>
            </li>
          ))}
        </ul>
        <AlertDialogFooter>
          <AlertDialogCancel>
            {t("companion.plugins.busyWait")}
          </AlertDialogCancel>
          <AlertDialogAction onClick={confirm}>
            {t("companion.plugins.busyForce")}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );

  return { guard, dialog };
}

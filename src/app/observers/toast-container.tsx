import { useEffect, useRef } from "react";
import {
  ToastContainer as Container,
  cssTransition,
  Id,
  toast,
} from "react-toastify";
import { cn } from "@/lib/utils";
import { toastColors } from "@/utils/toastColors";

/** Native toasts drop in from the top and fade out while they shrink. */
const ToastTransition = cssTransition({
  enter: "toast-enter",
  exit: "toast-exit",
  collapse: false,
});

/**
 * Shows one toast at a time, as the native ToastCenter does: a new toast
 * replaces the one on screen. Loading toasts (an update download) stay until
 * they finish, since their result is reported in place.
 */
function useOneToastAtATime() {
  const shown = useRef(new Map<Id, boolean>());

  useEffect(() => {
    const visible = shown.current;

    return toast.onChange((item) => {
      if (item.status === "removed") {
        visible.delete(item.id);
        return;
      }

      const isLoading = item.isLoading === true;
      visible.set(item.id, isLoading);
      if (isLoading) return;

      for (const [id, otherIsLoading] of visible) {
        if (id !== item.id && !otherIsLoading) toast.dismiss(id);
      }
    });
  }, []);
}

export function ToastContainer() {
  useOneToastAtATime();

  return (
    <Container
      toastClassName={(context) => {
        const type = context?.type === "error" ? "error" : "default";

        return cn(
          toastColors[type],
          "flex font-sans min-h-toast rounded-md justify-between shadow-md overflow-hidden",
        );
      }}
      bodyClassName="flex text-sm block p-3"
      pauseOnHover={false}
      pauseOnFocusLoss={false}
      position="top-center"
      newestOnTop={true}
      autoClose={2500}
      hideProgressBar={true}
      closeOnClick={true}
      closeButton={false}
      transition={ToastTransition}
    />
  );
}

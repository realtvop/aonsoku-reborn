import { useEffect, useRef } from "react";
import { type PingServerResult, probeServerConnection } from "@/api/pingServer";
import { useAppStore } from "@/store/app.store";
import { useCacheActions, useCacheStore } from "@/store/cache.store";

/** How often an unreachable server is asked again. */
const UNREACHABLE_CHECK_INTERVAL_MS = 15_000;
/** How long an address may take to answer before it counts as unreachable. */
const PROBE_TIMEOUT_MS = 6_000;

function probeTimeout() {
  return new Promise<PingServerResult>((resolve) => {
    setTimeout(
      () => resolve({ status: "network_unreachable" }),
      PROBE_TIMEOUT_MS,
    );
  });
}

let reachabilityCheckTimeout: ReturnType<typeof setTimeout> | null = null;
let inFlightProbe: Promise<boolean> | null = null;

export function getConfiguredUrls(): string[] {
  const { primaryUrl, fallbackUrl, url } = useAppStore.getState().data;
  return Array.from(
    new Set([primaryUrl, fallbackUrl, url].filter(Boolean)),
  ) as string[];
}

export function checkServerReachability(): Promise<boolean> {
  if (inFlightProbe) return inFlightProbe;

  const { username, password, authType } = useAppStore.getState().data;
  const urls = getConfiguredUrls();

  if (urls.length === 0 || !username || !password || authType === null) {
    return Promise.resolve(true);
  }

  inFlightProbe = Promise.all(
    urls.map((serverUrl) =>
      Promise.race([
        probeServerConnection(serverUrl, username, password, authType),
        probeTimeout(),
      ]),
    ),
  )
    .then((probes) => {
      const reachable = probes.some((probe) => probe.status === "ok");
      useCacheStore.getState().actions.setIsOnline(reachable);
      // What waits for the server, such as playback, hears of its return.
      // Refused credentials stay refused: do not send them over and over.
      if (!reachable && probes.every((probe) => probe.status !== "auth_failed"))
        scheduleReachabilityCheck(UNREACHABLE_CHECK_INTERVAL_MS);
      return reachable;
    })
    .catch(() => {
      useCacheStore.getState().actions.setIsOnline(false);
      return false;
    })
    .finally(() => {
      inFlightProbe = null;
    });

  return inFlightProbe;
}

export function markServerUnreachable() {
  const store = useCacheStore.getState();
  if (!store.status.isOnline) return;

  store.actions.setIsOnline(false);

  if (reachabilityCheckTimeout !== null) {
    clearTimeout(reachabilityCheckTimeout);
  }
  reachabilityCheckTimeout = setTimeout(() => {
    reachabilityCheckTimeout = null;
    checkServerReachability();
  }, 5000);
}

function scheduleReachabilityCheck(delay: number) {
  if (reachabilityCheckTimeout !== null) {
    clearTimeout(reachabilityCheckTimeout);
  }
  reachabilityCheckTimeout = setTimeout(() => {
    reachabilityCheckTimeout = null;
    checkServerReachability();
  }, delay);
}

export function useNetworkStatusObserver() {
  const { setIsOnline } = useCacheActions();
  const mountedRef = useRef(false);

  useEffect(() => {
    if (mountedRef.current) return;
    mountedRef.current = true;

    checkServerReachability();
  }, []);

  useEffect(() => {
    const handleOnline = () => {
      scheduleReachabilityCheck(200);
    };

    const handleOffline = () => {
      setIsOnline(false);
    };

    const handleFocus = () => {
      if (!useCacheStore.getState().status.isOnline) {
        scheduleReachabilityCheck(0);
      }
    };

    window.addEventListener("online", handleOnline);
    window.addEventListener("offline", handleOffline);
    window.addEventListener("focus", handleFocus);

    return () => {
      window.removeEventListener("online", handleOnline);
      window.removeEventListener("offline", handleOffline);
      window.removeEventListener("focus", handleFocus);
      if (reachabilityCheckTimeout !== null) {
        clearTimeout(reachabilityCheckTimeout);
        reachabilityCheckTimeout = null;
      }
    };
  }, [setIsOnline]);
}

export function useNetworkStatus() {
  const isOnline = useCacheStore((state) => state.status.isOnline);

  return {
    isOnline,
    isOfflineMode: !isOnline,
  };
}

export function getNetworkStatus() {
  const state = useCacheStore.getState();
  return {
    isOnline: state.status.isOnline,
    isOfflineMode: !state.status.isOnline,
  };
}

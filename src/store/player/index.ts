import { registerPlayerPersistence } from "./persistence";
import { usePlayerStore } from "./store";
import {
  addPlayerCleanupCallback,
  cleanupPlayerStore,
  registerPlayerStoreSubscriptions,
} from "./subscriptions";

registerPlayerPersistence(usePlayerStore, addPlayerCleanupCallback);
registerPlayerStoreSubscriptions(usePlayerStore);

export * from "./selectors";
export { cleanupPlayerStore };
export { usePlayerStore } from "./store";

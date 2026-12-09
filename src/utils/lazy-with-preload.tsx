import { type ComponentType, lazy } from "react";

/**
 * `React.lazy` that can be loaded ahead of time. Once its module has
 * loaded, the component renders at once instead of suspending for a frame,
 * so a page that was preloaded never shows its Suspense fallback.
 */
export function lazyWithPreload<P extends object>(
  factory: () => Promise<{ default: ComponentType<P> }>,
) {
  let loaded: ComponentType<P> | undefined;
  let pending: Promise<{ default: ComponentType<P> }> | undefined;

  const preload = () => {
    pending ??= factory().then(
      (module) => {
        loaded = module.default;
        return module;
      },
      (error) => {
        // Let the next attempt, such as opening the page, try again.
        pending = undefined;
        throw error;
      },
    );
    return pending;
  };

  const Lazy = lazy(preload);

  function Preloadable(props: P) {
    const Component = loaded ?? Lazy;
    return <Component {...props} />;
  }

  return Object.assign(Preloadable, { preload });
}

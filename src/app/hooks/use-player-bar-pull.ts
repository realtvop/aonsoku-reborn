import { type RefObject, useEffect, useRef } from "react";

/** An upward pull this long opens the full player without waiting for release. */
const OPEN_DISTANCE = 40;
/** Moving the finger this far cancels the tap it started. */
const TAP_SLOP = 10;
const IGNORED_TARGETS = '[role="slider"]';

interface PlayerBarPullOptions {
  enabled: boolean;
  onOpen: () => void;
}

/**
 * As on iOS: pulling the player bar upward with a touch or pen opens the full
 * player as soon as the pull reaches 40px, or on release after an upward
 * flick. The mouse keeps its clicks.
 */
export function usePlayerBarPull(
  ref: RefObject<HTMLElement | null>,
  { enabled, onOpen }: PlayerBarPullOptions,
) {
  const onOpenRef = useRef(onOpen);
  onOpenRef.current = onOpen;

  useEffect(() => {
    const element = ref.current;
    if (!element || !enabled) return;

    let gesture: {
      pointerId: number;
      startX: number;
      startY: number;
      lastY: number;
      lastTime: number;
      velocity: number;
      moved: boolean;
      hasOpened: boolean;
    } | null = null;
    let suppressClick = false;

    const open = () => {
      if (!gesture || gesture.hasOpened) return;
      gesture.hasOpened = true;
      onOpenRef.current();
    };

    const onPointerDown = (event: PointerEvent) => {
      suppressClick = false;
      if (event.pointerType === "mouse" || !event.isPrimary) return;
      if (
        event.target instanceof Element &&
        event.target.closest(IGNORED_TARGETS)
      ) {
        return;
      }
      gesture = {
        pointerId: event.pointerId,
        startX: event.clientX,
        startY: event.clientY,
        lastY: event.clientY,
        lastTime: event.timeStamp,
        velocity: 0,
        moved: false,
        hasOpened: false,
      };
    };

    const onPointerMove = (event: PointerEvent) => {
      if (!gesture || gesture.pointerId !== event.pointerId) return;
      const dx = event.clientX - gesture.startX;
      const up = gesture.startY - event.clientY;
      const elapsed = event.timeStamp - gesture.lastTime;
      if (elapsed > 0) {
        gesture.velocity = ((gesture.lastY - event.clientY) / elapsed) * 1000;
        gesture.lastY = event.clientY;
        gesture.lastTime = event.timeStamp;
      }
      if (Math.hypot(dx, up) > TAP_SLOP) gesture.moved = true;
      if (Math.abs(up) > Math.abs(dx) && up >= OPEN_DISTANCE) open();
    };

    const onPointerUp = (event: PointerEvent) => {
      if (!gesture || gesture.pointerId !== event.pointerId) return;
      const dx = event.clientX - gesture.startX;
      const up = gesture.startY - event.clientY;
      const isVertical = Math.abs(up) > Math.abs(dx);
      // A drag never also clicks a button it started on.
      if (gesture.moved && isVertical) suppressClick = true;
      if (isVertical && up > 12 && up + gesture.velocity * 0.2 > 120) open();
      gesture = null;
    };

    const onPointerCancel = (event: PointerEvent) => {
      if (gesture?.pointerId === event.pointerId) gesture = null;
    };

    const onClickCapture = (event: MouseEvent) => {
      if (!suppressClick) return;
      suppressClick = false;
      event.preventDefault();
      event.stopPropagation();
    };

    element.addEventListener("pointerdown", onPointerDown);
    element.addEventListener("pointermove", onPointerMove);
    element.addEventListener("pointerup", onPointerUp);
    element.addEventListener("pointercancel", onPointerCancel);
    element.addEventListener("click", onClickCapture, true);
    return () => {
      element.removeEventListener("pointerdown", onPointerDown);
      element.removeEventListener("pointermove", onPointerMove);
      element.removeEventListener("pointerup", onPointerUp);
      element.removeEventListener("pointercancel", onPointerCancel);
      element.removeEventListener("click", onClickCapture, true);
    };
  }, [ref, enabled]);
}

import { Capacitor } from "@capacitor/core";
import { clsx } from "clsx";
import * as React from "react";

import { cn } from "@/lib/utils";
import {
  addDragSample,
  type DragSample,
  getReleaseVelocity,
  getSliderStretch,
  getStretchTransform,
  prefersReducedMotion,
  releaseSlider,
  type SliderMotion,
  type SliderStretch,
  stepSlider,
} from "./slider-motion";

type Variant = "default" | "secondary";

type FullscreenContrast = {
  sliderTrackColor: string;
  sliderRangeColor: string;
  sliderThumbColor: string;
} | null;

type SliderBaseProps = {
  value?: number[];
  defaultValue?: number[];
  min?: number;
  max?: number;
  step?: number;
  onValueChange?: (value: number[]) => void;
  onValueCommit?: (value: number[]) => void;
  disabled?: boolean;
  variant?: Variant;
  /**
   * Covers the part of the track still to play with moving stripes, as the
   * full player does while playback waits for audio.
   */
  showsBuffering?: boolean;
  bufferedProgress?: number;
  contrast?: FullscreenContrast;
  hideThumb?: boolean;
  /** Replaces the track's height and color, as the player bar's line does. */
  trackClassName?: string;
  /** Replaces the played part's color. */
  rangeClassName?: string;
  /**
   * As iOS's volume slider, for touch: dragged past an end, the track
   * stretches with resistance, and let go, the slider keeps going, slows
   * down and springs back from an end (slider-motion.ts). Its value is
   * committed once it stops.
   */
  elastic?: boolean;
  /** Called as the track stretches past an end, and with null after. */
  onStretchChange?: (stretch: SliderStretch | null) => void;
} & React.HTMLAttributes<HTMLDivElement>;

type DragState = {
  pointerId: number;
  startX: number;
  startValue: number;
  currentValue: number;
  isDragging: boolean;
  /** Where the drag started and is, in track widths, past the ends too. */
  startPosition: number;
  position: number;
  /** The track's width as the drag started, before any stretch. */
  width: number;
  samples: DragSample[];
};

/** An elastic slider moving on its own after a touch let it go. */
type RunningMotion = {
  frame: number;
  motion: SliderMotion;
  width: number;
  time: number;
  value: number;
};

const TAP_THRESHOLD = 5;

function useSlider({
  value: controlledValue,
  defaultValue,
  min = 0,
  max = 100,
  step = 1,
  onValueChange,
  onValueCommit,
  disabled,
  elastic = false,
  onStretchChange,
  onTouchStateChange,
}: {
  value?: number[];
  defaultValue?: number[];
  min?: number;
  max?: number;
  step?: number;
  onValueChange?: (value: number[]) => void;
  onValueCommit?: (value: number[]) => void;
  disabled?: boolean;
  elastic?: boolean;
  onStretchChange?: (stretch: SliderStretch | null) => void;
  onTouchStateChange?: (isTouching: boolean) => void;
}) {
  const isControlled = controlledValue !== undefined;
  const [internalValue, setInternalValue] = React.useState(() => {
    if (defaultValue && defaultValue.length > 0) return defaultValue[0];
    return min;
  });

  const currentValue =
    isControlled && controlledValue.length > 0
      ? controlledValue[0]
      : internalValue;

  const trackRef = React.useRef<HTMLDivElement>(null);
  const dragStateRef = React.useRef<DragState | null>(null);
  const motionRef = React.useRef<RunningMotion | null>(null);
  const isStretchedRef = React.useRef(false);
  const currentValueRef = React.useRef(currentValue);
  currentValueRef.current = currentValue;

  React.useEffect(() => {
    return () => {
      if (dragStateRef.current) {
        onTouchStateChange?.(false);
        dragStateRef.current = null;
      }
    };
  }, [onTouchStateChange]);

  const safeStep = step || 1;
  const range = max - min;

  const computeValue = React.useCallback(
    (clientX: number) => {
      if (!trackRef.current) return min;
      const rect = trackRef.current.getBoundingClientRect();
      if (rect.width === 0) return min;
      const ratio = Math.max(
        0,
        Math.min(1, (clientX - rect.left) / rect.width),
      );
      const raw = min + ratio * (max - min);
      const clamped = Math.min(max, Math.max(min, raw));
      const stepped = Math.round(clamped / safeStep) * safeStep;
      return Number.isFinite(stepped) ? stepped : min;
    },
    [min, max, safeStep],
  );

  /** The value `position` track widths along, kept within the ends. */
  const valueAt = React.useCallback(
    (position: number) => {
      const raw = min + Math.min(1, Math.max(0, position)) * range;
      const stepped = Math.round(raw / safeStep) * safeStep;
      return Number.isFinite(stepped) ? stepped : min;
    },
    [min, range, safeStep],
  );

  const positionOf = React.useCallback(
    (value: number) => (range === 0 ? 0 : (value - min) / range),
    [min, range],
  );

  // A slider moving on its own outlives the render that let it go.
  const latestRef = React.useRef({
    isControlled,
    valueAt,
    onValueChange,
    onValueCommit,
    onStretchChange,
  });
  latestRef.current = {
    isControlled,
    valueAt,
    onValueChange,
    onValueCommit,
    onStretchChange,
  };

  /** Draws the track as it is at `position`, stretched past an end. */
  const showStretch = React.useCallback(
    (position: number | null, width: number) => {
      const stretch =
        position === null ? null : getSliderStretch(position, width);
      if (!stretch && !isStretchedRef.current) return;
      isStretchedRef.current = !!stretch;
      const style = trackRef.current?.style;
      if (style && stretch) {
        const transform = getStretchTransform(stretch, width);
        style.setProperty("translate", transform.translate);
        style.setProperty("scale", transform.scale);
      } else if (style) {
        style.removeProperty("translate");
        style.removeProperty("scale");
      }
      latestRef.current.onStretchChange?.(stretch);
    },
    [],
  );

  /** Stops a slider moving on its own; returns its value, if one was. */
  const stopMotion = React.useCallback(() => {
    const running = motionRef.current;
    if (!running) return null;
    cancelAnimationFrame(running.frame);
    motionRef.current = null;
    showStretch(null, running.width);
    return running.value;
  }, [showStretch]);

  /** Moves a slider a touch let go, reporting its value until it stops. */
  const startMotion = React.useCallback(
    (motion: SliderMotion, width: number, value: number) => {
      const running: RunningMotion = {
        frame: 0,
        motion,
        width,
        time: performance.now(),
        value,
      };
      const advance = (now: number) => {
        if (motionRef.current !== running) return;
        const moving = stepSlider(
          motion,
          Math.max(now - running.time, 0) / 1000,
        );
        running.time = now;
        const latest = latestRef.current;
        const newValue = latest.valueAt(motion.position);
        if (newValue !== running.value) {
          running.value = newValue;
          if (!latest.isControlled) setInternalValue(newValue);
          latest.onValueChange?.([newValue]);
        }
        if (moving) {
          showStretch(motion.position, width);
          running.frame = requestAnimationFrame(advance);
          return;
        }
        motionRef.current = null;
        showStretch(null, width);
        latest.onValueCommit?.([newValue]);
      };
      motionRef.current = running;
      showStretch(motion.position, width);
      running.frame = requestAnimationFrame(advance);
    },
    [showStretch],
  );

  // A slider still moving as it goes away stays where it got to.
  React.useEffect(() => {
    return () => {
      const running = motionRef.current;
      if (!running) return;
      cancelAnimationFrame(running.frame);
      motionRef.current = null;
      latestRef.current.onValueCommit?.([running.value]);
    };
  }, []);

  const handlePointerDown = React.useCallback(
    (e: React.PointerEvent<HTMLDivElement>) => {
      if (disabled) return;
      if (dragStateRef.current) return;

      // A touch on a slider still moving on its own stops it where it is.
      const stoppedValue = stopMotion();
      if (stoppedValue !== null) onValueCommit?.([stoppedValue]);

      const isTouch = e.pointerType === "touch";
      const width = trackRef.current?.getBoundingClientRect().width ?? 0;

      if (isTouch) {
        e.preventDefault();
        onTouchStateChange?.(true);

        const val = stoppedValue ?? currentValueRef.current;
        const position = positionOf(val);
        dragStateRef.current = {
          pointerId: e.pointerId,
          startX: e.clientX,
          startValue: val,
          currentValue: val,
          isDragging: false,
          startPosition: position,
          position,
          width,
          samples: [{ time: e.timeStamp, position }],
        };
      } else {
        const newValue = computeValue(e.clientX);
        if (!isControlled) setInternalValue(newValue);
        onValueChange?.([newValue]);

        const position = positionOf(newValue);
        dragStateRef.current = {
          pointerId: e.pointerId,
          startX: e.clientX,
          startValue: newValue,
          currentValue: newValue,
          isDragging: true,
          startPosition: position,
          position,
          width,
          samples: [],
        };
      }

      (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
    },
    [
      disabled,
      isControlled,
      computeValue,
      onValueChange,
      onValueCommit,
      onTouchStateChange,
      positionOf,
      stopMotion,
    ],
  );

  const handlePointerMove = React.useCallback(
    (e: React.PointerEvent<HTMLDivElement>) => {
      const state = dragStateRef.current;
      if (!state || state.pointerId !== e.pointerId) return;

      if (e.pointerType === "touch") {
        const deltaX = Math.abs(e.clientX - state.startX);
        if (deltaX > TAP_THRESHOLD) {
          state.isDragging = true;
        }
        if (!state.isDragging) return;
        e.preventDefault();

        if (elastic && state.width > 0) {
          // Followed past the ends too, where the track stretches instead.
          const position =
            state.startPosition + (e.clientX - state.startX) / state.width;
          state.position = position;
          addDragSample(state.samples, e.timeStamp, position);
          showStretch(position, state.width);
          const newValue = valueAt(position);
          if (newValue !== state.currentValue) {
            state.currentValue = newValue;
            if (!isControlled) setInternalValue(newValue);
            onValueChange?.([newValue]);
          }
          return;
        }

        if (!trackRef.current) return;
        const rect = trackRef.current.getBoundingClientRect();
        if (rect.width === 0) return;
        const deltaRatio = (e.clientX - state.startX) / rect.width;
        const deltaValue = deltaRatio * range;
        let newValue = state.startValue + deltaValue;
        newValue = Math.min(max, Math.max(min, newValue));
        newValue = Math.round(newValue / safeStep) * safeStep;
        if (!Number.isFinite(newValue)) newValue = min;

        if (newValue !== state.currentValue) {
          state.currentValue = newValue;
          if (!isControlled) setInternalValue(newValue);
          onValueChange?.([newValue]);
        }
        return;
      }

      const newValue = computeValue(e.clientX);
      if (newValue !== state.currentValue) {
        state.currentValue = newValue;
        if (!isControlled) setInternalValue(newValue);
        onValueChange?.([newValue]);
      }
    },
    [
      elastic,
      isControlled,
      min,
      max,
      range,
      safeStep,
      computeValue,
      onValueChange,
      showStretch,
      valueAt,
    ],
  );

  const finishDrag = React.useCallback(
    (pointerType: string, commitValue: number, isTap: boolean) => {
      try {
        if (isTap) {
          if (!isControlled) setInternalValue(commitValue);
          onValueChange?.([commitValue]);
        }
        onValueCommit?.([commitValue]);

        if (pointerType === "touch") {
          onTouchStateChange?.(false);
        }
      } finally {
        dragStateRef.current = null;
      }
    },
    [isControlled, onValueChange, onValueCommit, onTouchStateChange],
  );

  const commitAndCleanup = React.useCallback(
    (e: React.PointerEvent<HTMLDivElement>) => {
      const state = dragStateRef.current;
      if (!state || state.pointerId !== e.pointerId) return;

      if (e.pointerType === "touch" && !state.isDragging) {
        try {
          onTouchStateChange?.(false);
        } finally {
          dragStateRef.current = null;
        }
        return;
      }

      if (elastic && e.pointerType === "touch") {
        // Let go while moving, it keeps going; past an end, it springs back.
        // A touch the browser takes over is let go still.
        const velocity =
          e.type === "pointerup"
            ? getReleaseVelocity(state.samples, e.timeStamp)
            : 0;
        const motion = prefersReducedMotion()
          ? null
          : releaseSlider(state.position, velocity);
        if (motion) {
          try {
            onTouchStateChange?.(false);
          } finally {
            dragStateRef.current = null;
          }
          startMotion(motion, state.width, state.currentValue);
          return;
        }
        showStretch(null, state.width);
      }

      const isTap = e.pointerType === "touch" && !state.isDragging;
      const commitValue = isTap ? computeValue(e.clientX) : state.currentValue;
      finishDrag(e.pointerType, commitValue, isTap);
    },
    [
      computeValue,
      elastic,
      finishDrag,
      onTouchStateChange,
      showStretch,
      startMotion,
    ],
  );

  const percentage = range === 0 ? 0 : ((currentValue - min) / range) * 100;

  return {
    trackRef,
    currentValue,
    percentage,
    handlePointerDown,
    handlePointerMove,
    handlePointerUp: commitAndCleanup,
    handlePointerCancel: commitAndCleanup,
    handleLostPointerCapture: commitAndCleanup,
  };
}

const Slider = React.forwardRef<HTMLDivElement, SliderBaseProps>(
  (
    {
      className,
      variant = "default",
      showsBuffering = false,
      bufferedProgress = 0,
      contrast,
      hideThumb,
      trackClassName,
      rangeClassName,
      value,
      defaultValue,
      min,
      max,
      step,
      onValueChange,
      onValueCommit,
      disabled,
      elastic,
      onStretchChange,
      ...props
    },
    ref,
  ) => {
    const [isTouching, setIsTouching] = React.useState(false);

    const {
      trackRef,
      percentage,
      handlePointerDown,
      handlePointerMove,
      handlePointerUp,
      handlePointerCancel,
      handleLostPointerCapture,
    } = useSlider({
      value,
      defaultValue,
      min,
      max,
      step,
      onValueChange,
      onValueCommit,
      disabled,
      elastic,
      onStretchChange,
      onTouchStateChange: setIsTouching,
    });

    return (
      <div
        ref={ref}
        className={cn(
          "group relative h-3 flex w-full touch-none select-none items-center cursor-pointer [-webkit-touch-callout:none]",
          "before:absolute before:-top-5 before:-bottom-5 before:left-0 before:right-0 before:content-['']",
          className,
        )}
        {...props}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerCancel={handlePointerCancel}
        onLostPointerCapture={handleLostPointerCapture}
      >
        <div
          ref={trackRef}
          className={cn(
            "relative w-full grow overflow-hidden rounded-full select-none transition-[height] duration-150 ease-out",
            isTouching
              ? "h-[10px]"
              : Capacitor.isNativePlatform()
                ? "h-1.5"
                : "h-1",
            variant === "default" && "bg-secondary",
            variant === "secondary" &&
              (contrast?.sliderTrackColor ?? "bg-muted-foreground/70"),
            trackClassName,
          )}
          onContextMenu={(e) => e.preventDefault()}
        >
          <BufferedProgressIndicator
            bufferedProgress={bufferedProgress}
            max={max ?? 100}
          />
          <BufferingStripes isShown={showsBuffering} from={percentage} />
          <div
            className={cn(
              "absolute h-full select-none rounded-full",
              variant === "default" && "bg-primary",
              variant === "secondary" &&
                (contrast?.sliderRangeColor ?? "bg-secondary-foreground"),
              rangeClassName,
            )}
            style={{ width: `${percentage}%` }}
          />
        </div>

        <div
          className={clsx(
            "absolute top-1/2 h-4 w-4 sm:h-3 sm:w-3 cursor-pointer select-none rounded-full border-2 shadow-md",
            "ring-offset-background transition-[background-color,opacity]",
            "focus-visible:outline-none focus-visible:ring-transparent",
            "disabled:pointer-events-none disabled:opacity-50 transform-gpu",
            hideThumb
              ? "opacity-0"
              : "opacity-0 group-hover-supported:opacity-100 slider-thumb",
            variant === "default" && "bg-foreground border-foreground",
            variant === "secondary" &&
              (contrast?.sliderThumbColor ??
                "bg-secondary-foreground border-secondary-foreground"),
          )}
          style={{
            left: `${percentage}%`,
            transform: "translate(-50%, -50%)",
          }}
        />
      </div>
    );
  },
);
Slider.displayName = "Slider";

function BufferedProgressIndicator({
  bufferedProgress,
  max,
}: {
  bufferedProgress: number;
  max: number;
}) {
  const safeMax = Number.isFinite(max) && max > 0 ? max : 100;
  const percentage = Math.min((bufferedProgress / safeMax) * 100, 100);

  return (
    <div
      className="absolute h-full bg-muted-foreground/30 rounded-full"
      style={{ width: `${percentage}%` }}
      aria-hidden="true"
      data-buffered-progress
    />
  );
}

/** The duration of the stripes' fade, as in `.buffer-stripes`. */
const BUFFERING_FADE_MS = 250;

/**
 * Moving stripes over the part of the track still to play. They fade in and
 * out, and stay mounted only while shown or fading out.
 */
function BufferingStripes({
  isShown,
  from,
}: {
  isShown: boolean;
  /** The percentage of the track already played, which keeps its color. */
  from: number;
}) {
  const [isMounted, setIsMounted] = React.useState(isShown);
  if (isShown && !isMounted) setIsMounted(true);

  React.useEffect(() => {
    if (isShown) return;
    const timer = window.setTimeout(
      () => setIsMounted(false),
      BUFFERING_FADE_MS,
    );
    return () => window.clearTimeout(timer);
  }, [isShown]);

  if (!isMounted) return null;

  return (
    <div
      className="buffer-stripes"
      data-hidden={isShown ? undefined : ""}
      style={{ clipPath: `inset(0 0 0 ${from}%)` }}
      aria-hidden="true"
    />
  );
}

export { Slider };

export function ProgressSlider(props: SliderBaseProps) {
  return <Slider {...props} />;
}

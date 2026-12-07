/**
 * A slider moved by a touch, after iOS's SliderControl (`SliderMotion`),
 * which moves the full player's volume this way: dragged past an end, its
 * track stretches with resistance; let go while moving, it keeps going and
 * slows down; and past an end, it springs back. Positions are in track
 * widths, so 0 and 1 are the ends.
 */

/** How quickly a slider let go slows down, per second. */
const FRICTION = 8;
/** Slower than this, in track widths per second, it stops. */
const STOP_VELOCITY = 0.02;
/** The fastest it is let go at, in track widths per second. */
const MAX_VELOCITY = 5;
const SPRING_STIFFNESS = 240;
const SPRING_DAMPING = 12;
/** Closer to its end than this, and slower, a spring has settled. */
const SETTLED_POSITION = 0.0001;
const SETTLED_VELOCITY = 0.002;
/** The furthest the track stretches past an end, in pixels. */
const STRETCH_LIMIT = 12;
const STRETCH_RESISTANCE = 0.55;
/** How much thinner the track gets at its furthest stretch. */
const STRETCH_THINNING = 0.08;
/** A touch that stays still this long before it lifts lets go still. */
const STILL_RELEASE_MS = 80;
/** The last part of a drag its speed is measured over. */
const VELOCITY_WINDOW_MS = 100;

/** A slider moving on its own once a touch let it go. */
export interface SliderMotion {
  /** Where it is; past 0 or 1 it is stretched. */
  position: number;
  /** In track widths per second. */
  velocity: number;
  /** The end it springs back to, once past one. */
  boundary: number | null;
}

/** How far the track reaches past an end. */
export interface SliderStretch {
  /** -1 past the start, 1 past the end. */
  edge: -1 | 1;
  /** In pixels. */
  amount: number;
}

/** Where a drag was, for the speed it is let go at. */
export interface DragSample {
  time: number;
  position: number;
}

function clampPosition(position: number) {
  return Math.min(Math.max(position, 0), 1);
}

export function prefersReducedMotion() {
  return !!window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
}

/** Keeps the samples of the last part of a drag. */
export function addDragSample(
  samples: DragSample[],
  time: number,
  position: number,
) {
  samples.push({ time, position });
  while (samples.length > 2 && time - samples[0].time > VELOCITY_WINDOW_MS) {
    samples.shift();
  }
}

/** The speed, in track widths per second, of a drag let go at `time`. */
export function getReleaseVelocity(samples: DragSample[], time: number) {
  const first = samples[0];
  const last = samples[samples.length - 1];
  if (!first || first === last || time - last.time > STILL_RELEASE_MS) {
    return 0;
  }
  const elapsed = last.time - first.time;
  return elapsed > 0 ? ((last.position - first.position) / elapsed) * 1000 : 0;
}

/**
 * What a slider let go at `position`, moving at `velocity`, does next: null
 * when it stays where it is.
 */
export function releaseSlider(
  position: number,
  velocity: number,
): SliderMotion | null {
  const motion: SliderMotion = {
    position,
    velocity: Math.min(Math.max(velocity, -MAX_VELOCITY), MAX_VELOCITY),
    boundary: position < 0 || position > 1 ? clampPosition(position) : null,
  };
  return motion.boundary !== null || Math.abs(motion.velocity) > STOP_VELOCITY
    ? motion
    : null;
}

/** Moves `motion` on by `dt` seconds; returns whether it is still moving. */
export function stepSlider(motion: SliderMotion, dt: number) {
  if (motion.boundary === null) {
    // It glides, slowing down.
    const decay = Math.exp(-FRICTION * dt);
    motion.position += (motion.velocity * (1 - decay)) / FRICTION;
    motion.velocity *= decay;
    if (motion.position < 0 || motion.position > 1) {
      // Past an end, the spring takes over at the speed it has.
      motion.boundary = clampPosition(motion.position);
      return true;
    }
    if (Math.abs(motion.velocity) < STOP_VELOCITY) {
      motion.velocity = 0;
      return false;
    }
    return true;
  }

  // A damped spring back to the end, solved exactly over the step.
  const { boundary, velocity } = motion;
  const displacement = motion.position - boundary;
  const frequency = Math.sqrt(SPRING_STIFFNESS - SPRING_DAMPING ** 2);
  const decay = Math.exp(-SPRING_DAMPING * dt);
  const cos = Math.cos(frequency * dt);
  const sin = Math.sin(frequency * dt);
  motion.position =
    boundary +
    decay *
      (displacement * cos +
        ((velocity + SPRING_DAMPING * displacement) / frequency) * sin);
  motion.velocity =
    decay *
    (velocity * cos -
      ((SPRING_DAMPING * velocity + SPRING_STIFFNESS * displacement) /
        frequency) *
        sin);
  if (
    Math.abs(motion.position - boundary) < SETTLED_POSITION &&
    Math.abs(motion.velocity) < SETTLED_VELOCITY
  ) {
    motion.position = boundary;
    motion.velocity = 0;
    motion.boundary = null;
    return false;
  }
  return true;
}

/**
 * How far a track `width` pixels wide reaches past an end at `position`:
 * less and less the further it goes, up to 12 pixels.
 */
export function getSliderStretch(
  position: number,
  width: number,
): SliderStretch | null {
  if (width <= 0 || (position >= 0 && position <= 1)) return null;
  const distance = Math.abs(position - clampPosition(position)) * width;
  const resisted = distance * STRETCH_RESISTANCE;
  const amount = (STRETCH_LIMIT * resisted) / (STRETCH_LIMIT + resisted);
  return amount >= 0.01 ? { edge: position < 0 ? -1 : 1, amount } : null;
}

/**
 * The CSS `translate` and `scale` that draw `stretch` on a track `width`
 * pixels wide: longer toward that end, the other end where it was, and a
 * little thinner.
 */
export function getStretchTransform(stretch: SliderStretch, width: number) {
  const thinning =
    Math.min(stretch.amount / STRETCH_LIMIT, 1) * STRETCH_THINNING;
  return {
    translate: `${(stretch.edge * stretch.amount) / 2}px 0px`,
    scale: `${1 + stretch.amount / width} ${1 - thinning}`,
  };
}

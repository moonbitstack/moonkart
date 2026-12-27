// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Hill-climbing adaptive window ratio tuner for W-TinyLFU (Caffeine-style).
/// Tracks hit rate across sample intervals and nudges `window_ratio` within
/// `[0.01, 0.99]` in the direction that improved the hit rate gradient.
struct Climber {
  ratio : Ref[Double]
  step : Ref[Double]
  last_rate : Ref[Double]
  hits : Ref[Int64]
  misses : Ref[Int64]
  sample_size : Ref[Int64]
  pivot : Ref[Int64]
}

///|
let min_window_ratio : Double = 0.01

///|
let max_window_ratio : Double = 0.99

///|
let climb_step_init : Double = 0.0625

///|
let climb_step_decay : Double = 0.98

///|
let climb_restart_threshold : Double = 0.05

///|
/// Creates a hill-climbing tuner initialized at `initial` (clamped to `[0.01, 0.99]`).
pub fn Climber::new(
  initial~ : Double = tinylfu_window_ratio,
  sample_size~ : Int64 = 1024L,
) -> Climber {
  {
    ratio: @ref.Ref(clamp_ratio(initial)),
    step: @ref.Ref(climb_step_init),
    last_rate: @ref.Ref(0.0),
    hits: @ref.Ref(0L),
    misses: @ref.Ref(0L),
    sample_size: @ref.Ref(max_i64(16L, sample_size)),
    pivot: @ref.Ref(0L),
  }
}

///|
fn clamp_ratio(r : Double) -> Double {
  if r < min_window_ratio {
    min_window_ratio
  } else if r > max_window_ratio {
    max_window_ratio
  } else {
    r
  }
}

///|
/// Current recommended admission window fraction in `[0.01, 0.99]`.
pub fn Climber::ratio(self : Climber) -> Double {
  self.ratio.val
}

///|
/// Records one cache hit in the current sampling window.
pub fn Climber::record_hit(self : Climber) -> Unit {
  self.hits.val += 1L
}

///|
/// Records one cache miss in the current sampling window.
pub fn Climber::record_miss(self : Climber) -> Unit {
  self.misses.val += 1L
}

///|
/// Advances the climber if a full sampling window has completed and returns
/// `(changed, ratio)` indicating whether `window_ratio` moved.
pub fn Climber::maybe_adjust(self : Climber) -> (Bool, Double) {
  let total = self.hits.val + self.misses.val
  if total < self.sample_size.val {
    return (false, self.ratio.val)
  }
  let rate = self.hits.val.to_double() / total.to_double()
  let delta = rate - self.last_rate.val
  self.last_rate.val = rate
  self.hits.val = 0L
  self.misses.val = 0L
  let abs_delta = if delta < 0.0 { -delta } else { delta }
  let step = if abs_delta >= climb_restart_threshold {
    climb_step_init
  } else {
    self.step.val * climb_step_decay
  }
  let next_step = if delta > 0.0 {
    step
  } else if delta < 0.0 {
    -step
  } else {
    self.step.val
  }
  self.step.val = next_step
  let next_ratio = clamp_ratio(self.ratio.val + next_step)
  let changed = next_ratio != self.ratio.val
  self.ratio.val = next_ratio
  self.pivot.val += 1L
  (changed, next_ratio)
}

///|
/// Resets counters and sampling window size when the cache capacity changes.
pub fn Climber::resize(self : Climber, cap : Int64) -> Unit {
  self.sample_size.val = max_i64(16L, cap * 10L)
}

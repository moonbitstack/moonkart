// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Cache weight usage never exceeds capacity after adding an admitted entry.
pub fn law_cache_weight_bounded(
  used : Int32,
  add_w : Int32,
  cap : Int32,
) -> Bool where {
  proof_require: used >= 0 &&
  add_w >= 0 &&
  cap >= 0 &&
  used <= cap &&
  add_w <= cap - used,
  proof_ensure: res => res == true,
} {
  let next = used + add_w
  next >= 0 && next <= cap
}

///|
/// Evicting one entry from a non-empty cache keeps entry count non-negative.
pub fn law_evict_nonneg(
  count : Int32,
) -> Bool where {
  proof_require: count >= 1,
  proof_ensure: res => res == true,
} {
  count - 1 >= 0
}

///|
/// W-TinyLFU three-segment weight sum (`window + probation + protected`) stays
/// bounded by `max_weight` after admitting within the available headroom.
pub fn law_tinylfu_three_segment_bounded(
  window : Int32,
  probation : Int32,
  protected_w : Int32,
  add_w : Int32,
  max_weight : Int32,
) -> Bool where {
  proof_require: window >= 0 &&
  probation >= 0 &&
  protected_w >= 0 &&
  add_w >= 0 &&
  max_weight >= 0 &&
  window <= max_weight &&
  probation <= max_weight - window &&
  protected_w <= max_weight - window - probation &&
  add_w <= max_weight - window - probation - protected_w,
  proof_ensure: res => res == true,
} {
  let total = window + probation + protected_w + add_w
  total >= 0 && total <= max_weight
}

///|
/// S3-FIFO 2-bit access counter stays saturated inside `[0, 3]` on every hit.
pub fn law_s3fifo_freq_saturated(
  freq : Int32,
) -> Bool where {
  proof_require: freq >= 0 && freq <= 3,
  proof_ensure: res => res == true,
} {
  let next = if freq >= 3 { 3 } else { freq + 1 }
  next >= 0 && next <= 3
}

///|
/// S3-FIFO `small + main` resident weight never exceeds `cap` after eviction.
pub fn law_s3fifo_queue_bounded(
  small : Int32,
  main_w : Int32,
  cap : Int32,
) -> Bool where {
  proof_require: small >= 0 &&
  main_w >= 0 &&
  cap >= 0 &&
  small <= cap &&
  main_w <= cap - small,
  proof_ensure: res => res == true,
} {
  small + main_w >= 0 && small + main_w <= cap
}

///|
/// ARC adaptive target `p` remains bounded within `[0, cap]` on B1/B2 hits.
pub fn law_arc_target_bounded(
  p : Int32,
  cap : Int32,
  delta : Int32,
  hit_b1 : Bool,
) -> Bool where {
  proof_require: cap >= 0 && p >= 0 && p <= cap && delta >= 0 && delta <= cap,
  proof_ensure: res => res == true,
} {
  let next = if hit_b1 {
    if p > cap - delta {
      cap
    } else {
      p + delta
    }
  } else if p < delta {
    0
  } else {
    p - delta
  }
  next >= 0 && next <= cap
}

///|
/// Secondary tier byte ledger stays non-negative and within `max_bytes` after
/// evicting a resident record of size `evict_len`.
pub fn law_tier_budget_nonneg(
  used : Int32,
  evict_len : Int32,
  max_bytes : Int32,
) -> Bool where {
  proof_require: used >= 0 &&
  evict_len >= 0 &&
  max_bytes >= 0 &&
  used <= max_bytes &&
  evict_len <= used,
  proof_ensure: res => res == true,
} {
  let next = used - evict_len
  next >= 0 && next <= max_bytes
}

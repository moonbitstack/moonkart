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

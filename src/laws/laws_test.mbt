// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "cache law invariants" {
  assert_true(@laws.law_cache_weight_bounded(0, 10, 10))
  assert_true(@laws.law_cache_weight_bounded(4, 3, 10))
  assert_true(@laws.law_evict_nonneg(1))
  assert_true(@laws.law_evict_nonneg(8))
}

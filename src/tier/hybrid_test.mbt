// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "HybridCache SpillOnEvict avoids L2 writes on L1 overwrites and promotes on miss" {
  let l2_map : @hashmap.HashMap[String, Int32] = @hashmap.HashMap([])
  let l2_writes = @ref.Ref(0L)
  let l2 = @tier.StorageTier::new(
    get=fn(k) { l2_map.get(k) },
    set=fn(k, v) {
      l2_writes.val += 1L
      ignore(l2_map.set(k, v))
    },
    remove=fn(k) {
      let had = l2_map.contains(k)
      ignore(l2_map.remove(k))
      had
    },
    contains=fn(k) { l2_map.contains(k) },
  )
  let h = @tier.HybridCache::spill(@policy.new_lru(cap=2L), l2)
  h["a"] = 1
  h["a"] = 2 // L1 overwrite: zero L2 writes
  h["b"] = 10
  assert_eq(l2_writes.val, 0L)
  assert_eq(h.stats().spills, 0L)
  // Adding "c" evicts "a" from L1 -> spills "a" down to L2.
  h["c"] = 30
  assert_eq(l2_writes.val, 1L)
  assert_eq(h.stats().spills, 1L)
  assert_eq(h.contains("a"), true)
  // Reading "a" misses L1, hits L2, and promotes back to L1.
  assert_eq(h["a"], Some(2))
  assert_eq(h.stats().l2_hits, 1L)
  assert_eq(h.stats().promotions, 1L)
  // Reading "a" again hits L1 directly.
  assert_eq(h["a"], Some(2))
  assert_eq(h.stats().l1_hits, 1L)
}

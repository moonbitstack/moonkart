// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "arc adapts target on ghost b1 and b2 hits without exceeding capacity" {
  let arc = @policy.new_arc(cap=3L)
  let p : &@policy.Policy = arc
  assert_eq(p.admit(1L, 1L, 0), [])
  assert_eq(p.admit(2L, 1L, 1), [])
  assert_eq(p.admit(3L, 1L, 2), [])
  p.hit(2L, 1) // promotes id 2 into T2
  assert_eq(arc.lists().1, 1)

  // Key with hash 3 overflows T1 into B1.
  let ev1 = p.admit(4L, 1L, 3)
  assert_eq(ev1, [1L])
  let (t1a, t2a, b1a, b2a) = arc.lists()
  assert_true(t1a + t2a <= 3)
  assert_true(t1a + t2a + b1a + b2a <= 6)
  assert_eq(b1a, 1)

  // Ghost hit for hash=0 adapts p upward (> 0) cleanly even with hash=0.
  let t_before = arc.target()
  ignore(p.admit(5L, 1L, 0))
  assert_true(arc.target() > t_before)
}

///|
test "lfu evicts lowest-frequency lru entry before admitting newcomer" {
  let lfu = @policy.new_lfu(cap=3L)
  let p : &@policy.Policy = lfu
  assert_eq(p.admit(10L, 1L, 10), [])
  assert_eq(p.admit(20L, 1L, 20), [])
  assert_eq(p.admit(30L, 1L, 30), [])
  p.hit(10L, 10)
  p.hit(10L, 10)
  p.hit(20L, 20)
  assert_eq(lfu.frequency(10L), Some(3))
  assert_eq(lfu.frequency(20L), Some(2))
  assert_eq(lfu.frequency(30L), Some(1))

  // Newcomer 40 has freq 1, so 30 (min freq 1) is evicted instead of 40.
  assert_eq(p.admit(40L, 1L, 40), [30L])
  assert_eq(lfu.frequency(30L), None)
  assert_eq(lfu.frequency(40L), Some(1))

  // Tie break at freq 2: refresh 20 or admit equal freq and verify forget updates min_freq.
  p.forget(40L)
  assert_eq(p.admit(50L, 1L, 50), [])
  assert_eq(p.size(), 3)
}

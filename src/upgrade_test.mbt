// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "ExpiryWheel schedules, cancels, and advances variable deadlines in O(1)" {
  let w = @moonkart.ExpiryWheel::new()
  assert_eq(w.is_empty(), true)
  w.schedule(1L, 1_000_000L, 0L)
  w.schedule(2L, 50_000_000L, 0L)
  w.schedule(3L, 10_000_000_000L, 0L)
  w.schedule(4L, 500_000_000_000_000L, 0L) // overflow bucket
  assert_eq(w.size(), 4)
  w.cancel(2L)
  assert_eq(w.size(), 3)
  let e1 = w.advance(10_000_000L)
  assert_eq(e1, [1L])
  assert_eq(w.size(), 2)
  let e2 = w.advance(20_000_000_000L)
  assert_eq(e2, [3L])
  let e3 = w.advance(600_000_000_000_000L)
  assert_eq(e3, [4L])
  assert_eq(w.is_empty(), true)
}

///|
test "pure Sans-I/O get_at, set_at_ns, and purge_at require no wall clock" {
  let c : @moonkart.Cache[String, Int32] = @moonkart.lru_cache(
    cap=4L,
    expiry=@moonkart.ttl(1000L),
  )
  ignore(c.set_at_ns("a", 1, 100L))
  ignore(c.set_at_ns("b", 2, 500L))
  assert_eq(c.get_at("a", 999L), Some(1))
  assert_eq(c.purge_at(1100L), 1L)
  assert_eq(c.size(), 1L)
  assert_eq(c.get_at("a", 1100L), None)
  assert_eq(c.get_at("b", 1200L), Some(2))
  assert_eq(c.purge_at(1500L), 1L)
  assert_eq(c.size(), 0L)
}

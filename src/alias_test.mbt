// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Cache bracket lookup/set and Config::resolve" {
  let c : @moonkart.Cache[String, Int32] = @moonkart.lru_cache(cap=4L)
  c["k1"] = 10
  assert_eq(c["k1"], Some(10))
  assert_eq(c["missing"], None)

  let cfg : @moonkart.Config[String, Int32] = @moonkart.Config::resolve(
    clock=fn() { 100L },
    wins=Extra,
  )
  assert_eq((cfg.clock)(), 100L)
}

// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn kart_rng_next(st : Ref[Int32]) -> Int32 {
  let x = (st.val * 1103515245 + 12345) & 0x7fffffff
  st.val = x
  x
}

///|
test "BatchLoader N+1 deduplication and cache memoization" {
  let mut calls = 0
  let cache : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(cap=64)
  let loader = @concurrent.BatchLoader::new(cache, max_batch=16, fn(ks) {
    calls += 1
    let out : Array[Int32] = []
    for k in ks {
      out.push(k * 10)
    }
    out
  })
  // 50 keys spanning only 5 unique keys -> 1 batch of 5, 45 deduped
  let req : Array[Int32] = Array::makei(50, fn(i) { i % 5 })
  let res1 = loader.load_many(req[:])
  assert_eq(calls, 1)
  assert_eq(loader.batches_dispatched(), 1L)
  assert_eq(loader.keys_loaded(), 5L)
  assert_eq(loader.keys_deduped(), 45L)
  for i in 0..<50 {
    assert_eq(res1[i], i % 5 * 10)
  }
  // Second load_many hits cache 100%, 0 batch calls
  let res2 = loader.load_many(req[:])
  assert_eq(calls, 1)
  assert_eq(res2, res1)
}

///|
test "BatchLoader max_batch chunking and SimClock TTL expiry" {
  let clk = @sync.SimClock::new(start_ns=1_000_000L)
  let cache : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(
    cap=64,
    expiry=@moonkart.ttl(500_000L),
    clock=fn() { @sync.Clock::now_ns(clk) },
  )
  let loader = @concurrent.BatchLoader::new(cache, max_batch=3, fn(ks) {
    ks.map(fn(k) { k + 100 })
  })
  let keys : Array[Int32] = Array::makei(10, fn(i) { i })
  let v1 = loader.load_many(keys[:])
  // 10 unique keys with max_batch=3 -> 4 batches (3, 3, 3, 1)
  assert_eq(loader.batches_dispatched(), 4L)
  assert_eq(loader.keys_loaded(), 10L)
  assert_eq(v1[9], 109)

  // Advance clock past TTL -> next load_many reloads all 10 keys
  clk.advance_ns(600_000L)
  let _ = loader.load_many(keys[:])
  assert_eq(loader.batches_dispatched(), 8L)
  assert_eq(loader.keys_loaded(), 20L)
}

///|
test "difftest: FlightCache + BatchLoader vs sequential Map + TTL oracle (300 ops)" {
  let clk = @sync.SimClock::new(start_ns=0L)
  let ttl_ns = 100L
  let cache : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(
    cap=100,
    expiry=@moonkart.ttl(ttl_ns),
    clock=fn() { @sync.Clock::now_ns(clk) },
  )
  let fc = @concurrent.FlightCache::new(cache)
  let loader = @concurrent.BatchLoader::new(cache, max_batch=4, fn(ks) {
    ks.map(fn(k) { k * 7 + 3 })
  })
  let oracle : Map[Int32, (Int32, Int64)] = Map([])
  let rng : Ref[Int32] = { val: 31415, }

  for _ in 0..<300 {
    let op = kart_rng_next(rng) % 4
    let k = kart_rng_next(rng) % 16
    if op == 0 {
      clk.advance_ns(30L)
    } else if op == 1 {
      let (got, _) = fc.get_or_load(k, fn(x) { x * 7 + 3 })
      let now = @sync.Clock::now_ns(clk)
      let exp = match oracle.get(k) {
        Some((v, dl)) if now < dl => v
        _ => {
          let v = k * 7 + 3
          oracle[k] = (v, now + ttl_ns)
          v
        }
      }
      assert_eq(got, exp)
    } else if op == 2 {
      let k2 = (k + 3) % 16
      let got = loader.load_many([k, k2, k][:])
      let now = @sync.Clock::now_ns(clk)
      for j in 0..<3 {
        let kj = if j == 1 { k2 } else { k }
        let exp = match oracle.get(kj) {
          Some((v, dl)) if now < dl => v
          _ => {
            let v = kj * 7 + 3
            oracle[kj] = (v, now + ttl_ns)
            v
          }
        }
        assert_eq(got[j], exp)
      }
    } else {
      let v = k * 7 + 3
      fc.set(k, v)
      oracle[k] = (v, @sync.Clock::now_ns(clk) + ttl_ns)
    }
  }
}

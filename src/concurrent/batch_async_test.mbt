// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
async test "AsyncBatchLoader deduplicates, chunks, and caches async loads" {
  let mut calls = 0
  let cache : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(cap=64)
  let loader = @concurrent.AsyncBatchLoader::new(cache, max_batch=3, async fn(
    ks,
  ) {
    @async.pause()
    calls += 1
    let out : Array[Int32] = []
    for k in ks {
      out.push(k * 100)
    }
    out
  })
  // 8 requests with 5 unique keys -> 2 chunks (3 + 2), 3 deduped
  let res1 = loader.load_many([1, 2, 1, 3, 4, 2, 5, 1][:])
  assert_eq(calls, 2)
  assert_eq(loader.batches_dispatched(), 2L)
  assert_eq(loader.keys_loaded(), 5L)
  assert_eq(loader.keys_deduped(), 3L)
  assert_eq(res1, [100, 200, 100, 300, 400, 200, 500, 100])
  // Single load hits cache with 0 new batch dispatches
  assert_eq(loader.load(3), 300)
  assert_eq(calls, 2)
  // Uncached key loads via single-element batch
  assert_eq(loader.load(9), 900)
  assert_eq(calls, 3)
  assert_eq(loader.keys_loaded(), 6L)
}

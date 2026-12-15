// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "bench Cache LRU get+set 1000" (b : @bench.T) {
  let c : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(cap=256)
  b.bench(fn() {
    let mut acc = 0
    for i in 0..<1000 {
      let k = i % 300
      c.set(k, i)
      acc += c.get(k).unwrap_or(0)
    }
    b.keep(acc)
  })
}

///|
test "bench Cache TinyLFU get+set 1000" (b : @bench.T) {
  let c : @moonkart.Cache[Int32, Int32] = @moonkart.tinylfu_cache(cap=256)
  b.bench(fn() {
    let mut acc = 0
    for i in 0..<1000 {
      let k = i % 300
      c.set(k, i)
      acc += c.get(k).unwrap_or(0)
    }
    b.keep(acc)
  })
}

///|
test "bench BatchLoader load_many 64 keys (8 unique)" (b : @bench.T) {
  let c : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(cap=64)
  let loader = @concurrent.BatchLoader::new(c, max_batch=16, fn(ks) {
    ks.map(fn(k) { k * 2 })
  })
  let req : Array[Int32] = Array::makei(64, fn(i) { i % 8 })
  let _ = loader.load_many(req[:])
  b.bench(fn() { b.keep(loader.load_many(req[:]).length()) })
}

///|
test "bench FlightCache get_or_load hit path" (b : @bench.T) {
  let c : @moonkart.Cache[Int32, Int32] = @moonkart.lru_cache(cap=64)
  let fc = @concurrent.FlightCache::new(c)
  fc.set(42, 100)
  b.bench(fn() {
    let (v, _) = fc.get_or_load(42, fn(k) { k })
    b.keep(v)
  })
}

// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Synchronous singleflight cache built on `@moonkart.Cache` and
/// `@moonsync/lock.FlightGroup`.
///
/// Cache hits return `(value, true)` without invoking `loader`; cache misses
/// coalesce concurrent calls for the same key via `FlightGroup::do_sync`,
/// populate the cache, and return `(value, shared)`.
struct FlightCache[K, V] {
  inner : @moonkart.Cache[K, V]
  flight : @synclock.FlightGroup[K, V]
}

///|
pub fn[K : Eq + Hash, V] FlightCache::new(
  inner : @moonkart.Cache[K, V],
) -> FlightCache[K, V] {
  { inner, flight: @synclock.FlightGroup::new(), }
}

///|
pub fn[K, V] FlightCache::inner(
  self : FlightCache[K, V],
) -> @moonkart.Cache[K, V] {
  self.inner
}

///|
pub fn[K : Eq + Hash, V] FlightCache::get(
  self : FlightCache[K, V],
  key : K,
) -> V? {
  self.inner.get(key)
}

///|
pub fn[K : Eq + Hash, V] FlightCache::set(
  self : FlightCache[K, V],
  key : K,
  value : V,
) -> Unit {
  self.inner.set(key, value)
}

///|
pub fn[K : Eq + Hash, V] FlightCache::get_or_load(
  self : FlightCache[K, V],
  key : K,
  loader : (K) -> V,
) -> (V, Bool) {
  match self.inner.get(key) {
    Some(v) => (v, true)
    None =>
      self.flight.do_sync(key, fn() {
        let v = loader(key)
        self.inner.set(key, v)
        v
      })
  }
}

///|
pub fn[K, V] FlightCache::in_flight_count(self : FlightCache[K, V]) -> Int32 {
  self.flight.in_flight_count()
}

///|
pub fn[K, V] FlightCache::size(self : FlightCache[K, V]) -> Int64 {
  self.inner.size()
}

///|
pub fn[K, V] FlightCache::stats(
  self : FlightCache[K, V],
) -> @moonkart.CacheStats {
  self.inner.stats()
}

///|
pub fn[K : Eq + Hash, V] FlightCache::invalidate_all(
  self : FlightCache[K, V],
) -> Unit {
  self.inner.invalidate_all()
}

///|
/// Haskell *Haxl* / DataLoader-style coalescing micro-batch loader with bounded
/// cache memoization, built on `@moonkart.Cache` and `@moonsync/lock.BatchGather`.
struct BatchLoader[K, V] {
  inner : @moonkart.Cache[K, V]
  gather : @synclock.BatchGather[K, V]
  max_batch : Int32
  batch_fn : (ArrayView[K]) -> Array[V]
  mut batches_dispatched : Int64
  mut keys_loaded : Int64
  mut keys_deduped : Int64
}

///|
pub fn[K, V] BatchLoader::new(
  inner : @moonkart.Cache[K, V],
  max_batch~ : Int32 = 64,
  batch_fn : (ArrayView[K]) -> Array[V],
) -> BatchLoader[K, V] {
  let cap = if max_batch < 1 { 1 } else { max_batch }
  {
    inner,
    gather: @synclock.BatchGather::new(cap, batch_fn),
    max_batch: cap,
    batch_fn,
    batches_dispatched: 0L,
    keys_loaded: 0L,
    keys_deduped: 0L,
  }
}

///|
pub fn[K, V] BatchLoader::inner(
  self : BatchLoader[K, V],
) -> @moonkart.Cache[K, V] {
  self.inner
}

///|
pub fn[K, V] BatchLoader::batches_dispatched(self : BatchLoader[K, V]) -> Int64 {
  self.batches_dispatched
}

///|
pub fn[K, V] BatchLoader::keys_loaded(self : BatchLoader[K, V]) -> Int64 {
  self.keys_loaded
}

///|
pub fn[K, V] BatchLoader::keys_deduped(self : BatchLoader[K, V]) -> Int64 {
  self.keys_deduped
}

///|
pub fn[K, V] BatchLoader::stats(
  self : BatchLoader[K, V],
) -> @moonkart.CacheStats {
  self.inner.stats()
}

///|
/// Enqueues a single key into the underlying `BatchGather` buffer.
pub fn[K, V] BatchLoader::enqueue(self : BatchLoader[K, V], key : K) -> Int32 {
  self.gather.enqueue(key)
}

///|
/// Flushes any keys queued via `enqueue` through `batch_fn`.
pub fn[K, V] BatchLoader::flush(self : BatchLoader[K, V]) -> Array[V] {
  let out = self.gather.flush()
  if !out.is_empty() {
    self.batches_dispatched += 1L
    self.keys_loaded += out.length().to_int64()
  }
  out
}

///|
/// Loads all `keys`, serving cached entries directly, deduplicating duplicate
/// missing keys within the batch, chunking unique misses by `max_batch` via
/// `BatchGather`, populating the cache, and returning values aligned 1-to-1
/// with `keys`.
pub fn[K : Eq + Hash, V] BatchLoader::load_many(
  self : BatchLoader[K, V],
  keys : ArrayView[K],
) -> Array[V] {
  let cached : Array[V?] = Array(capacity=keys.length())
  let miss_keys : Array[K] = []
  let miss_idx : Map[K, Int32] = Map([])
  for k in keys {
    match self.inner.get(k) {
      Some(v) => cached.push(Some(v))
      None => {
        cached.push(None)
        if miss_idx.contains(k) {
          self.keys_deduped += 1L
        } else {
          let idx = miss_keys.length()
          miss_idx[k] = idx
          miss_keys.push(k)
        }
      }
    }
  }
  let loaded_vals : Array[V] = Array(capacity=miss_keys.length())
  if !miss_keys.is_empty() {
    let mut offset = 0
    while offset < miss_keys.length() {
      let end = if offset + self.max_batch < miss_keys.length() {
        offset + self.max_batch
      } else {
        miss_keys.length()
      }
      let chunk_gather = @synclock.BatchGather::new(
        self.max_batch,
        self.batch_fn,
      )
      for i = offset; i < end; i = i + 1 {
        let _ = chunk_gather.enqueue(miss_keys[i])
      }
      let chunk_vals = chunk_gather.flush()
      self.batches_dispatched += 1L
      self.keys_loaded += chunk_vals.length().to_int64()
      for i = 0; i < chunk_vals.length(); i = i + 1 {
        let k = miss_keys[offset + i]
        let v = chunk_vals[i]
        self.inner.set(k, v)
        loaded_vals.push(v)
      }
      offset = end
    }
  }
  let out : Array[V] = Array(capacity=keys.length())
  for i = 0; i < keys.length(); i = i + 1 {
    match cached[i] {
      Some(v) => out.push(v)
      None => {
        let idx = miss_idx[keys[i]]
        out.push(loaded_vals[idx])
      }
    }
  }
  out
}

///|
/// Asynchronous Haskell *Haxl* / DataLoader-style coalescing micro-batch loader
/// with bounded cache memoization and serialized batch dispatch via
/// `@async.Mutex`.
struct AsyncBatchLoader[K, V] {
  inner : @moonkart.Cache[K, V]
  max_batch : Int32
  batch_fn : async (ArrayView[K]) -> Array[V]
  lock : @async.Mutex
  mut batches_dispatched : Int64
  mut keys_loaded : Int64
  mut keys_deduped : Int64
}

///|
pub fn[K, V] AsyncBatchLoader::new(
  inner : @moonkart.Cache[K, V],
  max_batch~ : Int32 = 64,
  batch_fn : async (ArrayView[K]) -> Array[V],
) -> AsyncBatchLoader[K, V] {
  let cap = if max_batch < 1 { 1 } else { max_batch }
  {
    inner,
    max_batch: cap,
    batch_fn,
    lock: @async.Mutex(),
    batches_dispatched: 0L,
    keys_loaded: 0L,
    keys_deduped: 0L,
  }
}

///|
pub fn[K, V] AsyncBatchLoader::inner(
  self : AsyncBatchLoader[K, V],
) -> @moonkart.Cache[K, V] {
  self.inner
}

///|
pub fn[K, V] AsyncBatchLoader::stats(
  self : AsyncBatchLoader[K, V],
) -> @moonkart.CacheStats {
  self.inner.stats()
}

///|
pub fn[K, V] AsyncBatchLoader::batches_dispatched(
  self : AsyncBatchLoader[K, V],
) -> Int64 {
  self.batches_dispatched
}

///|
pub fn[K, V] AsyncBatchLoader::keys_loaded(
  self : AsyncBatchLoader[K, V],
) -> Int64 {
  self.keys_loaded
}

///|
pub fn[K, V] AsyncBatchLoader::keys_deduped(
  self : AsyncBatchLoader[K, V],
) -> Int64 {
  self.keys_deduped
}

///|
/// Load a single key asynchronously, returning a cached entry when present or
/// dispatching a one-key batch otherwise.
pub async fn[K : Eq + Hash, V] AsyncBatchLoader::load(
  self : AsyncBatchLoader[K, V],
  key : K,
) -> V {
  let res = self.load_many([key][:])
  res[0]
}

///|
/// Load `keys` asynchronously: serves cached hits immediately, deduplicates
/// repeated missing keys, chunks unique misses by `max_batch`, populates the
/// cache, and returns values aligned 1-to-1 with `keys`.
pub async fn[K : Eq + Hash, V] AsyncBatchLoader::load_many(
  self : AsyncBatchLoader[K, V],
  keys : ArrayView[K],
) -> Array[V] {
  self.lock.acquire()
  defer self.lock.release()
  let cached : Array[V?] = Array(capacity=keys.length())
  let miss_keys : Array[K] = []
  let miss_idx : Map[K, Int32] = Map([])
  for k in keys {
    match self.inner.get(k) {
      Some(v) => cached.push(Some(v))
      None => {
        cached.push(None)
        if miss_idx.contains(k) {
          self.keys_deduped += 1L
        } else {
          let idx = miss_keys.length()
          miss_idx[k] = idx
          miss_keys.push(k)
        }
      }
    }
  }
  let loaded_vals : Array[V] = Array(capacity=miss_keys.length())
  if !miss_keys.is_empty() {
    let mut offset = 0
    while offset < miss_keys.length() {
      let end = if offset + self.max_batch < miss_keys.length() {
        offset + self.max_batch
      } else {
        miss_keys.length()
      }
      let chunk_vals = (self.batch_fn)(miss_keys[offset:end])
      self.batches_dispatched += 1L
      self.keys_loaded += chunk_vals.length().to_int64()
      for i = 0; i < chunk_vals.length(); i = i + 1 {
        let k = miss_keys[offset + i]
        let v = chunk_vals[i]
        self.inner.set(k, v)
        loaded_vals.push(v)
      }
      offset = end
    }
  }
  let out : Array[V] = Array(capacity=keys.length())
  for i = 0; i < keys.length(); i = i + 1 {
    match cached[i] {
      Some(v) => out.push(v)
      None => {
        let idx = miss_idx[keys[i]]
        out.push(loaded_vals[idx])
      }
    }
  }
  out
}

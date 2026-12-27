// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Returns a detached snapshot of the entry for `key`, or `None`.
pub fn[K : Eq + Hash, V] Cache::entry_or_null(
  self : Cache[K, V],
  key : K,
) -> Entry[K, V]? {
  let st = self.state
  let now = (st.val.clock)()
  match st.val.entries.get(key) {
    None => None
    Some(slot) =>
      match slot.expire_at {
        Some(exp) =>
          if now >= exp {
            remove_slot(st, key, slot, Expired)
            None
          } else {
            Some({
              key,
              value: slot.value,
              weight: slot.weight,
              expire_at: slot.expire_at,
            })
          }
        None =>
          Some({
            key,
            value: slot.value,
            weight: slot.weight,
            expire_at: slot.expire_at,
          })
      }
  }
}

///|
/// Returns a snapshot of the entry for `key`. Panics if absent or expired.
pub fn[K : Eq + Hash, V] Cache::entry(
  self : Cache[K, V],
  key : K,
) -> Entry[K, V] {
  match self.entry_or_null(key) {
    Some(e) => e
    None => abort("moonkart: entry: key not present")
  }
}

///|
/// Removes `key` explicitly. Returns whether it was present.
pub fn[K : Eq + Hash, V] Cache::remove(self : Cache[K, V], key : K) -> Bool {
  let st = self.state
  match st.val.entries.get(key) {
    None => false
    Some(slot) => {
      remove_slot(st, key, slot, Explicit)
      true
    }
  }
}

///|
/// Removes `key` explicitly (alias of `remove`).
pub fn[K : Eq + Hash, V] Cache::invalidate(self : Cache[K, V], key : K) -> Bool {
  self.remove(key)
}

///|
/// Removes every entry, reporting each to the removal listener as `Explicit`.
pub fn[K : Eq + Hash, V] Cache::invalidate_all(self : Cache[K, V]) -> Unit {
  let st = self.state
  let pairs = st.val.entries.to_array()
  for p in pairs {
    let k = p.0
    match st.val.entries.get(k) {
      Some(slot) => remove_slot(st, k, slot, Explicit)
      None => ()
    }
  }
}

///|
/// Removes every entry for which `pred(key, value)` is true.
pub fn[K : Eq + Hash, V] Cache::invalidate_if(
  self : Cache[K, V],
  pred : (K, V) -> Bool,
) -> Int64 {
  let st = self.state
  let pairs = st.val.entries.to_array()
  let mut count : Int64 = 0
  for p in pairs {
    let k = p.0
    let v = p.1.value
    if pred(k, v) {
      match st.val.entries.get(k) {
        Some(slot) => {
          remove_slot(st, k, slot, Explicit)
          count += 1
        }
        None => ()
      }
    }
  }
  count
}

///|
/// Drops every entry whose deadline has passed via the O(1) timing wheel.
pub fn[K : Eq + Hash, V] Cache::purge_expired(self : Cache[K, V]) -> Int64 {
  self.purge_at((self.state.val.clock)())
}

///|
/// Pure Sans-I/O expiration sweep at explicit nanosecond timestamp `now`.
pub fn[K : Eq + Hash, V] Cache::purge_at(
  self : Cache[K, V],
  now : Int64,
) -> Int64 {
  let st = self.state
  if st.val.wheel.is_empty() {
    return 0L
  }
  let expired_ids = st.val.wheel.advance(now)
  let mut gone : Int64 = 0L
  for id in expired_ids {
    match st.val.id_to_key.get(id) {
      Some(k) =>
        match st.val.entries.get(k) {
          Some(slot) if slot.id == id => {
            remove_slot(st, k, slot, Expired)
            gone += 1L
          }
          _ => ()
        }
      None => ()
    }
  }
  gone
}

///|
/// A copy of the running counters.
pub fn[K, V] Cache::stats(self : Cache[K, V]) -> CacheStats {
  self.state.val.stats
}

///|
/// Number of entries currently stored.
pub fn[K, V] Cache::size(self : Cache[K, V]) -> Int64 {
  self.state.val.entries.length().to_int64()
}

///|
/// Number of entries the eviction policy currently tracks (equals `size`).
pub fn[K, V] Cache::policy_size(self : Cache[K, V]) -> Int32 {
  self.state.val.policy.size()
}

///|
/// Total weight of all entries currently stored.
pub fn[K, V] Cache::weight(self : Cache[K, V]) -> Int64 {
  let mut total : Int64 = 0
  for pair in self.state.val.entries.to_array() {
    total += pair.1.weight
  }
  total
}

///|
/// The clock's current reading.
pub fn[K, V] Cache::now(self : Cache[K, V]) -> Int64 {
  (self.state.val.clock)()
}

///|
/// The clock reading at which the live value for `key` was written, or `None`.
pub fn[K : Eq + Hash, V] Cache::written_at(
  self : Cache[K, V],
  key : K,
) -> Int64? {
  let st = self.state
  let now = (st.val.clock)()
  match st.val.entries.get(key) {
    None => None
    Some(slot) =>
      match slot.expire_at {
        Some(exp) =>
          if now >= exp {
            remove_slot(st, key, slot, Expired)
            None
          } else {
            Some(slot.loaded_at)
          }
        None => Some(slot.loaded_at)
      }
  }
}

///|
/// A snapshot of every live entry as `(key, value)` pairs.
pub fn[K, V] Cache::to_array(self : Cache[K, V]) -> Array[(K, V)] {
  self.state.val.entries.to_array().map(fn(p) { (p.0, p.1.value) })
}

///|
/// Adapts an infallible loader to the raising loader type [`get_with`] and
/// [`try_get_with`] accept.
#warnings("-unused_error_type")
pub fn[K, V] infallible_loader(loader : (K) -> V) -> (K) -> V raise {
  fn(k) raise { loader(k) }
}

///|
/// Returns the value for `key`. On a miss, runs `loader(key)` and stores the
/// result. A raised error is not cached and increments `load_failure_count`.
pub fn[K : Eq + Hash, V, E : Error] Cache::get_with(
  self : Cache[K, V],
  key : K,
  loader : (K) -> V raise E,
  expire_after? : Int64,
) -> V raise E {
  match self.get(key) {
    Some(v) => v
    None => {
      let st = self.state
      let start = (st.val.clock)()
      errdefer {
        st.val.stats.load_failure_count += 1
      }
      let value = loader(key)
      let end = (st.val.clock)()
      st.val.stats.total_load_time += end - start
      st.val.stats.load_success_count += 1
      self.set(key, value, expire_after?)
      value
    }
  }
}

///|
/// Like `get_with`, but `loader` may return `None` to signal "no value".
pub fn[K : Eq + Hash, V, E : Error] Cache::try_get_with(
  self : Cache[K, V],
  key : K,
  loader : (K) -> V? raise E,
  expire_after? : Int64,
) -> V? raise E {
  match self.get(key) {
    Some(v) => Some(v)
    None => {
      let st = self.state
      let start = (st.val.clock)()
      errdefer {
        st.val.stats.load_failure_count += 1
      }
      match loader(key) {
        Some(value) => {
          let end = (st.val.clock)()
          st.val.stats.total_load_time += end - start
          st.val.stats.load_success_count += 1
          self.set(key, value, expire_after?)
          Some(value)
        }
        None => {
          st.val.stats.load_failure_count += 1
          None
        }
      }
    }
  }
}

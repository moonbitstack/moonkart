// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Internal mutable state. The cache is a handle: every method receives a copy
/// of the struct but shares this single heap state through a `Ref`, so counters
/// and entries accumulate across calls.
priv struct State[K, V] {
  policy : &@policy.Policy
  weigher : Weigher[K, V]?
  clock : Clock
  expiry : Expiry[K, V]?
  removal_listener : RemovalListener[K, V]?
  entries : @hashmap.HashMap[K, Slot[V]]
  id_to_key : @hashmap.HashMap[Int64, K]
  wheel : ExpiryWheel
  mut next_id : Int64
  stats : CacheStats
}

///|
priv struct Slot[V] {
  id : Int64
  value : V
  weight : Int64
  expire_at : Int64?
  /// The caller fixed this deadline on the write, so no rule may move it.
  fixed : Bool
  /// The clock reading at which this value was written, which is what the
  /// asynchronous layer measures a refresh window from.
  loaded_at : Int64
}

///|
/// A bounded cache generic over key `K` and value `V`. The eviction strategy is
/// erased behind the open `Policy` contract, so one `Cache` type serves every
/// strategy; [`new`] accepts a third-party policy without changing this type.
///
/// The default strategy, chosen by [`tinylfu_cache`], is W-TinyLFU; [`lru_cache`],
/// [`s3fifo_cache`], [`arc_cache`], and [`lfu_cache`] provide the other shipped strategies.
struct Cache[K, V] {
  state : Ref[State[K, V]]
}

///|
fn[K, V] notify(
  s : State[K, V],
  key : K,
  value : V,
  reason : EvictionReason,
) -> Unit {
  match s.removal_listener {
    Some(f) => f(key, value, reason)
    None => ()
  }
}

///|
fn[K : Eq + Hash, V] remove_slot(
  st : Ref[State[K, V]],
  key : K,
  slot : Slot[V],
  reason : EvictionReason,
) -> Unit {
  ignore(st.val.entries.remove(key))
  ignore(st.val.id_to_key.remove(slot.id))
  st.val.wheel.cancel(slot.id)
  st.val.policy.forget(slot.id)
  notify(st.val, key, slot.value, reason)
}

///|
fn[K : Eq + Hash, V] process_evicted(
  st : Ref[State[K, V]],
  evicted : Array[Int64],
  self_id : Int64,
) -> Bool {
  let mut refused = false
  for e in evicted {
    if e == self_id {
      refused = true
    } else {
      match st.val.id_to_key.get(e) {
        Some(k) => {
          match st.val.entries.get(k) {
            Some(slot) => {
              st.val.stats.eviction_count += 1
              st.val.stats.eviction_weight += slot.weight
              st.val.wheel.cancel(e)
              notify(st.val, k, slot.value, Capacity)
            }
            None => ()
          }
          ignore(st.val.entries.remove(k))
          ignore(st.val.id_to_key.remove(e))
        }
        None => ()
      }
    }
  }
  refused
}

///|
fn[K : Eq + Hash, V] refresh_read(
  st : Ref[State[K, V]],
  key : K,
  slot : Slot[V],
  now : Int64,
) -> Unit {
  // A deadline the caller fixed on the write outranks the cache's rule.
  if slot.fixed {
    return
  }
  match st.val.expiry {
    Some(e) => {
      let ne = (e.after_read)(key, slot.value, now, slot.expire_at)
      ignore(
        st.val.entries.set(key, {
          id: slot.id,
          value: slot.value,
          weight: slot.weight,
          expire_at: ne,
          fixed: false,
          loaded_at: slot.loaded_at,
        }),
      )
      match ne {
        Some(exp) =>
          if slot.expire_at != Some(exp) {
            st.val.wheel.schedule(slot.id, exp, now)
          }
        None => st.val.wheel.cancel(slot.id)
      }
    }
    None => ()
  }
}

///|
/// Inserts or replaces `key`. A replaced value is reported to the removal
/// listener as `Replaced`; an insertion calls `after_update` when the key was
/// already present, otherwise `after_create`.
pub fn[K : Eq + Hash, V] Cache::set(
  self : Cache[K, V],
  key : K,
  value : V,
  expire_after? : Int64,
) -> Unit {
  ignore(self.insert(key, value, expire_after?))
}

///|
/// Writes `value` under `key` (`cache[key] = value`).
#alias("_[_]=_")
pub fn[K : Eq + Hash, V] Cache::set_at(
  self : Cache[K, V],
  key : K,
  value : V,
) -> Unit {
  self.set(key, value)
}

///|
/// Inserts or replaces `key` and returns the value it displaced, if any.
pub fn[K : Eq + Hash, V] Cache::insert(
  self : Cache[K, V],
  key : K,
  value : V,
  expire_after? : Int64,
) -> V? {
  self.set_at_ns(key, value, (self.state.val.clock)(), expire_after?)
}

///|
/// Pure Sans-I/O write taking an explicit nanosecond timestamp `now` instead
/// of querying the injected clock.
pub fn[K : Eq + Hash, V] Cache::set_at_ns(
  self : Cache[K, V],
  key : K,
  value : V,
  now : Int64,
  expire_after? : Int64,
) -> V? {
  let st = self.state
  let weight = match st.val.weigher {
    Some(w) => w(key, value)
    None => 1
  }
  let previous = st.val.entries.get(key)
  let expire_at = match expire_after {
    Some(ns) => {
      guard ns > 0L else {
        abort(
          "moonkart: set: expire_after must be a positive number of nanoseconds",
        )
      }
      Some(now + ns)
    }
    None =>
      match previous {
        Some(old) =>
          match st.val.expiry {
            Some(e) => (e.after_update)(key, value, now, old.expire_at)
            None => None
          }
        None =>
          match st.val.expiry {
            Some(e) => (e.after_create)(key, value, now)
            None => None
          }
      }
  }
  let displaced = match previous {
    Some(old) => {
      ignore(st.val.id_to_key.remove(old.id))
      st.val.wheel.cancel(old.id)
      st.val.policy.forget(old.id)
      notify(st.val, key, old.value, Replaced)
      Some(old.value)
    }
    None => None
  }
  let id = st.val.next_id
  st.val.next_id = st.val.next_id + 1
  ignore(
    st.val.entries.set(key, {
      id,
      value,
      weight,
      expire_at,
      fixed: expire_after is Some(_),
      loaded_at: now,
    }),
  )
  ignore(st.val.id_to_key.set(id, key))
  match expire_at {
    Some(exp) => st.val.wheel.schedule(id, exp, now)
    None => ()
  }
  let evicted = st.val.policy.admit(id, weight, Hash::hash(key))
  let refused = process_evicted(st, evicted, id)
  if refused {
    ignore(st.val.entries.remove(key))
    ignore(st.val.id_to_key.remove(id))
    st.val.wheel.cancel(id)
  }
  displaced
}

///|
/// Returns the value for `key`, or `None` if absent or expired.
#alias("_[_]")
pub fn[K : Eq + Hash, V] Cache::get(self : Cache[K, V], key : K) -> V? {
  self.get_at(key, (self.state.val.clock)())
}

///|
/// Pure Sans-I/O read taking an explicit nanosecond timestamp `now` instead of
/// querying the injected clock.
pub fn[K : Eq + Hash, V] Cache::get_at(
  self : Cache[K, V],
  key : K,
  now : Int64,
) -> V? {
  let st = self.state
  match st.val.entries.get(key) {
    None => {
      st.val.stats.miss_count += 1
      None
    }
    Some(slot) =>
      match slot.expire_at {
        Some(exp) =>
          if now >= exp {
            remove_slot(st, key, slot, Expired)
            st.val.stats.miss_count += 1
            None
          } else {
            refresh_read(st, key, slot, now)
            st.val.stats.hit_count += 1
            st.val.policy.hit(slot.id, Hash::hash(key))
            Some(slot.value)
          }
        None => {
          refresh_read(st, key, slot, now)
          st.val.stats.hit_count += 1
          st.val.policy.hit(slot.id, Hash::hash(key))
          Some(slot.value)
        }
      }
  }
}

///|
/// Returns the value for `key` without recording a hit or miss, moving its
/// eviction position, or restarting a time-to-idle deadline.
pub fn[K : Eq + Hash, V] Cache::peek(self : Cache[K, V], key : K) -> V? {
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
            Some(slot.value)
          }
        None => Some(slot.value)
      }
  }
}

///|
/// Whether `key` is present and not expired.
pub fn[K : Eq + Hash, V] Cache::contains(self : Cache[K, V], key : K) -> Bool {
  let st = self.state
  let now = (st.val.clock)()
  match st.val.entries.get(key) {
    None => false
    Some(slot) =>
      match slot.expire_at {
        Some(exp) =>
          if now >= exp {
            remove_slot(st, key, slot, Expired)
            false
          } else {
            true
          }
        None => true
      }
  }
}

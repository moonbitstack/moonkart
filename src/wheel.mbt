// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Hierarchical 4-level timing wheel for O(1) amortized variable-TTL expiration
/// (Varghese & Lauck, SOSP 1987; Caffeine TimerWheel).
///
/// Each level holds 64 buckets whose slot width grows by 64× per level,
/// covering ~1 ms (`2^20` ns) up to ~4.88 hours (`2^44` ns) with a single
/// overflow bucket beyond that. Every `schedule`, `cancel`, and `advance`
/// touches only the affected bucket link rather than scanning all entries.
priv struct WheelNode {
  expire_at : Int64
  level : Int32
  slot : Int32
  prev : Int64
  next : Int64
}

///|
struct ExpiryWheel {
  heads : Array[Int64]
  tails : Array[Int64]
  nodes : @hashmap.HashMap[Int64, WheelNode]
  mut cursor : Int64
  mut started : Bool
}

///|
let wheel_levels : Int32 = 4

///|
let wheel_buckets : Int32 = 64

///|
let wheel_overflow_idx : Int32 = 256

///|
let wheel_total_slots : Int32 = 257

///|
let wheel_shift_base : Int32 = 20

///|
let wheel_shift_step : Int32 = 6

///|
/// Creates an empty hierarchical timing wheel.
pub fn ExpiryWheel::new() -> ExpiryWheel {
  {
    heads: Array::make(wheel_total_slots, 0L),
    tails: Array::make(wheel_total_slots, 0L),
    nodes: @hashmap.HashMap([]),
    cursor: 0L,
    started: false,
  }
}

///|
/// Number of scheduled entry ids tracked by the wheel.
pub fn ExpiryWheel::size(self : ExpiryWheel) -> Int32 {
  self.nodes.length()
}

///|
/// Whether the wheel holds no scheduled entries.
pub fn ExpiryWheel::is_empty(self : ExpiryWheel) -> Bool {
  self.nodes.is_empty()
}

///|
fn wheel_place_index(now : Int64, expire_at : Int64) -> (Int32, Int32, Int32) {
  let delta = expire_at - now
  if delta <= 0L {
    return (0, 0, 0)
  }
  for lv = 0; lv < wheel_levels; lv = lv + 1 {
    let shift = wheel_shift_base + lv * wheel_shift_step
    let span = 1L << (shift + wheel_shift_step)
    if delta < span {
      let bucket = ((expire_at >> shift) & 63L).to_int()
      return (lv, bucket, lv * wheel_buckets + bucket)
    }
  }
  (wheel_levels, 0, wheel_overflow_idx)
}

///|
fn ExpiryWheel::unlink(
  self : ExpiryWheel,
  _id : Int64,
  node : WheelNode,
) -> Unit {
  let flat = if node.level >= wheel_levels {
    wheel_overflow_idx
  } else {
    node.level * wheel_buckets + node.slot
  }
  if node.prev != 0L {
    match self.nodes.get(node.prev) {
      Some(p) =>
        ignore(
          self.nodes.set(node.prev, {
            expire_at: p.expire_at,
            level: p.level,
            slot: p.slot,
            prev: p.prev,
            next: node.next,
          }),
        )
      None => ()
    }
  } else {
    self.heads[flat] = node.next
  }
  if node.next != 0L {
    match self.nodes.get(node.next) {
      Some(n) =>
        ignore(
          self.nodes.set(node.next, {
            expire_at: n.expire_at,
            level: n.level,
            slot: n.slot,
            prev: node.prev,
            next: n.next,
          }),
        )
      None => ()
    }
  } else {
    self.tails[flat] = node.prev
  }
}

///|
fn ExpiryWheel::insert_at(
  self : ExpiryWheel,
  id : Int64,
  expire_at : Int64,
  now : Int64,
) -> Unit {
  let (level, slot, flat) = wheel_place_index(now, expire_at)
  let tail = self.tails[flat]
  ignore(self.nodes.set(id, { expire_at, level, slot, prev: tail, next: 0L, }))
  if tail != 0L {
    match self.nodes.get(tail) {
      Some(t) =>
        ignore(
          self.nodes.set(tail, {
            expire_at: t.expire_at,
            level: t.level,
            slot: t.slot,
            prev: t.prev,
            next: id,
          }),
        )
      None => ()
    }
  } else {
    self.heads[flat] = id
  }
  self.tails[flat] = id
}

///|
/// Schedules `id` to expire at absolute nanosecond timestamp `expire_at`,
/// replacing any previous deadline registered for `id`.
pub fn ExpiryWheel::schedule(
  self : ExpiryWheel,
  id : Int64,
  expire_at : Int64,
  now : Int64,
) -> Unit {
  if !self.started {
    self.cursor = now
    self.started = true
  }
  self.cancel(id)
  self.insert_at(id, expire_at, self.cursor)
}

///|
/// Cancels the scheduled deadline for `id`, if any, in O(1) time.
pub fn ExpiryWheel::cancel(self : ExpiryWheel, id : Int64) -> Unit {
  match self.nodes.get(id) {
    None => ()
    Some(node) => {
      self.unlink(id, node)
      ignore(self.nodes.remove(id))
    }
  }
}

///|
fn ExpiryWheel::drain_flat(
  self : ExpiryWheel,
  flat : Int32,
  now : Int64,
  expired : Array[Int64],
  reinsert : Array[(Int64, Int64)],
) -> Unit {
  let mut cur = self.heads[flat]
  self.heads[flat] = 0L
  self.tails[flat] = 0L
  while cur != 0L {
    match self.nodes.get(cur) {
      None => break
      Some(node) => {
        let next = node.next
        ignore(self.nodes.remove(cur))
        if node.expire_at <= now {
          expired.push(cur)
        } else {
          reinsert.push((cur, node.expire_at))
        }
        cur = next
      }
    }
  }
}

///|
/// Advances the wheel cursor to `now` and returns all entry ids whose deadline
/// has elapsed (`expire_at <= now`), removing them from the wheel.
pub fn ExpiryWheel::advance(self : ExpiryWheel, now : Int64) -> Array[Int64] {
  if !self.started {
    self.cursor = now
    self.started = true
    return []
  }
  if self.nodes.is_empty() {
    if now > self.cursor {
      self.cursor = now
    }
    return []
  }
  let prev = self.cursor
  if now < prev {
    return []
  }
  let expired : Array[Int64] = []
  let reinsert : Array[(Int64, Int64)] = []
  for lv = 0; lv < wheel_levels; lv = lv + 1 {
    let shift = wheel_shift_base + lv * wheel_shift_step
    let t0 = prev >> shift
    let t1 = now >> shift
    let steps = t1 - t0
    if steps >= wheel_buckets.to_int64() {
      for b = 0; b < wheel_buckets; b = b + 1 {
        let flat = lv * wheel_buckets + b
        if self.heads[flat] != 0L {
          self.drain_flat(flat, now, expired, reinsert)
        }
      }
    } else {
      let count = steps.to_int()
      for s = 0; s <= count; s = s + 1 {
        let b = ((t0 + s.to_int64()) & 63L).to_int()
        let flat = lv * wheel_buckets + b
        if self.heads[flat] != 0L {
          self.drain_flat(flat, now, expired, reinsert)
        }
      }
    }
  }
  if self.heads[wheel_overflow_idx] != 0L {
    self.drain_flat(wheel_overflow_idx, now, expired, reinsert)
  }
  self.cursor = now
  for pair in reinsert {
    self.insert_at(pair.0, pair.1, now)
  }
  expired
}

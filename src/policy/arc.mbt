// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Adaptive Replacement Cache (ARC) policy: dynamically balances recency (`T1`)
/// and frequency (`T2`) using ghost eviction history lists (`B1`, `B2`),
/// adapting target window size `p` without fixed tuning knobs.
pub struct Arc {
  priv capacity : Int64
  priv target_t1 : Ref[Int64]
  priv t1 : IntrusiveList
  priv t2 : IntrusiveList
  priv b1 : IntrusiveList
  priv b2 : IntrusiveList
  priv id_hash : @hashmap.HashMap[Int64, Int32]
}

///|
/// Creates an ARC policy bounded by `cap` (entry count) or `max_weight` (total weight).
pub fn new_arc(cap? : Int64, max_weight? : Int64) -> Arc {
  let capacity = max_i64(0L, max_weight.unwrap_or(cap.unwrap_or(0L)))
  {
    capacity,
    target_t1: @ref.Ref(0L),
    t1: new_list(),
    t2: new_list(),
    b1: new_list(),
    b2: new_list(),
    id_hash: @hashmap.HashMap([]),
  }
}

///|
/// Maps a 32-bit key hash to a strictly positive `Int64` ghost id so `hash == 0`
/// never collides with `IntrusiveList`'s `0L` empty marker.
fn ghost_key(hash : Int32) -> Int64 {
  hash.reinterpret_as_uint().to_int64() + 1L
}

///|
fn Arc::record_ghost_b1(self : Arc, hash : Int32, weight : Int64) -> Unit {
  let gk = ghost_key(hash)
  if self.b1.contains(gk) {
    self.b1.remove(gk)
  }
  if self.b2.contains(gk) {
    self.b2.remove(gk)
  }
  self.b1.push_back(gk, weight)
}

///|
fn Arc::record_ghost_b2(self : Arc, hash : Int32, weight : Int64) -> Unit {
  let gk = ghost_key(hash)
  if self.b1.contains(gk) {
    self.b1.remove(gk)
  }
  if self.b2.contains(gk) {
    self.b2.remove(gk)
  }
  self.b2.push_back(gk, weight)
}

///|
fn Arc::replace_weighted(
  self : Arc,
  in_b2 : Bool,
  evicted : Array[Int64],
) -> Unit {
  let t1w = self.t1.weight_sum.val
  let choose_t1 = !self.t1.is_empty() &&
    (t1w > self.target_t1.val || (in_b2 && t1w == self.target_t1.val))
  if choose_t1 || (self.t2.is_empty() && !self.t1.is_empty()) {
    match self.t1.peek_front() {
      Some(vid) => {
        let vw = self.t1.weight_of(vid)
        ignore(self.t1.pop_front())
        match self.id_hash.get(vid) {
          Some(h) => {
            ignore(self.id_hash.remove(vid))
            self.record_ghost_b1(h, vw)
          }
          None => ()
        }
        evicted.push(vid)
      }
      None => ()
    }
  } else if !self.t2.is_empty() {
    match self.t2.peek_front() {
      Some(vid) => {
        let vw = self.t2.weight_of(vid)
        ignore(self.t2.pop_front())
        match self.id_hash.get(vid) {
          Some(h) => {
            ignore(self.id_hash.remove(vid))
            self.record_ghost_b2(h, vw)
          }
          None => ()
        }
        evicted.push(vid)
      }
      None => ()
    }
  }
}

///|
fn Arc::trim_ghosts(self : Arc, extra_weight : Int64) -> Unit {
  let limit = 2L * self.capacity
  while self.t1.weight_sum.val +
        self.t2.weight_sum.val +
        self.b1.weight_sum.val +
        self.b2.weight_sum.val +
        extra_weight >
        limit &&
        (!self.b1.is_empty() || !self.b2.is_empty()) {
    if self.b2.weight_sum.val >= self.b1.weight_sum.val && !self.b2.is_empty() {
      ignore(self.b2.pop_front())
    } else if !self.b1.is_empty() {
      ignore(self.b1.pop_front())
    } else {
      ignore(self.b2.pop_front())
    }
  }
}

///|
/// Lengths of ARC's four internal lists `(|T1|, |T2|, |B1|, |B2|)` for inspecting adaptation.
pub fn Arc::lists(self : Arc) -> (Int32, Int32, Int32, Int32) {
  (self.t1.length(), self.t2.length(), self.b1.length(), self.b2.length())
}

///|
/// Current adaptive weight target `p` assigned to the recency region `T1`.
pub fn Arc::target(self : Arc) -> Int64 {
  self.target_t1.val
}

///|
pub impl Policy for Arc with fn hit(self : Arc, id : Int64, _hash : Int32) -> Unit {
  if self.t1.contains(id) {
    let w = self.t1.weight_of(id)
    self.t1.remove(id)
    self.t2.push_back(id, w)
  } else if self.t2.contains(id) {
    self.t2.move_to_back(id)
  }
}

///|
pub impl Policy for Arc with fn admit(
  self : Arc,
  id : Int64,
  weight : Int64,
  hash : Int32,
) -> Array[Int64] {
  if self.capacity <= 0L || weight <= 0L || weight > self.capacity {
    return [id]
  }
  let evicted : Array[Int64] = []
  let gk = ghost_key(hash)
  if self.b1.contains(gk) {
    let b1w = max_i64(1L, self.b1.weight_sum.val)
    let delta = max_i64(1L, self.b2.weight_sum.val / b1w)
    self.target_t1.val = min_i64(self.capacity, self.target_t1.val + delta)
    self.b1.remove(gk)
    while self.t1.weight_sum.val + self.t2.weight_sum.val + weight >
          self.capacity &&
          (!self.t1.is_empty() || !self.t2.is_empty()) {
      self.replace_weighted(false, evicted)
    }
    self.trim_ghosts(weight)
    self.t2.push_back(id, weight)
    ignore(self.id_hash.set(id, hash))
    return evicted
  }
  if self.b2.contains(gk) {
    let b2w = max_i64(1L, self.b2.weight_sum.val)
    let delta = max_i64(1L, self.b1.weight_sum.val / b2w)
    self.target_t1.val = max_i64(0L, self.target_t1.val - delta)
    self.b2.remove(gk)
    while self.t1.weight_sum.val + self.t2.weight_sum.val + weight >
          self.capacity &&
          (!self.t1.is_empty() || !self.t2.is_empty()) {
      self.replace_weighted(true, evicted)
    }
    self.trim_ghosts(weight)
    self.t2.push_back(id, weight)
    ignore(self.id_hash.set(id, hash))
    return evicted
  }
  let l1_weight = self.t1.weight_sum.val + self.b1.weight_sum.val
  if l1_weight >= self.capacity {
    if self.t1.weight_sum.val + weight <= self.capacity {
      if !self.b1.is_empty() {
        ignore(self.b1.pop_front())
      }
      while self.t1.weight_sum.val + self.t2.weight_sum.val + weight >
            self.capacity &&
            (!self.t1.is_empty() || !self.t2.is_empty()) {
        self.replace_weighted(false, evicted)
      }
    } else {
      while self.t1.weight_sum.val + weight > self.capacity &&
            !self.t1.is_empty() {
        match self.t1.pop_front() {
          Some(vid) => {
            ignore(self.id_hash.remove(vid))
            evicted.push(vid)
          }
          None => break
        }
      }
      while self.t1.weight_sum.val + self.t2.weight_sum.val + weight >
            self.capacity &&
            !self.t2.is_empty() {
        self.replace_weighted(false, evicted)
      }
    }
  } else {
    while self.t1.weight_sum.val + self.t2.weight_sum.val + weight >
          self.capacity &&
          (!self.t1.is_empty() || !self.t2.is_empty()) {
      self.replace_weighted(false, evicted)
    }
  }
  self.trim_ghosts(weight)
  self.t1.push_back(id, weight)
  ignore(self.id_hash.set(id, hash))
  evicted
}

///|
pub impl Policy for Arc with fn forget(self : Arc, id : Int64) -> Unit {
  ignore(self.id_hash.remove(id))
  if self.t1.contains(id) {
    self.t1.remove(id)
  } else if self.t2.contains(id) {
    self.t2.remove(id)
  }
}

///|
pub impl Policy for Arc with fn size(self : Arc) -> Int32 {
  self.t1.length() + self.t2.length()
}

///|
pub extend Arc with Policy::{admit, hit, forget, size}

///|
fn min_i64(a : Int64, b : Int64) -> Int64 {
  if a < b {
    a
  } else {
    b
  }
}

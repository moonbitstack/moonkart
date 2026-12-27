// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// SOSP 2023 S3-FIFO eviction policy: three FIFO queues (`small`, `main`,
/// `ghost`) paired with a 2-bit saturating frequency counter per entry (`0..=3`).
///
/// Read hits only bump the 2-bit counter without mutating any linked list
/// pointer, making reads lock-free-friendly and resistant to full-table scans.
/// Entries evicted unread from `small` leave their hash in `ghost`; a second
/// sighting within the ghost horizon admits straight into `main`.
struct S3Fifo {
  max_weight : Int64
  small_max : Int64
  ghost_max : Int32
  small : IntrusiveList
  main : IntrusiveList
  ghost_order : Array[Int32]
  ghost_head : Ref[Int32]
  ghost_set : @hashmap.HashMap[Int32, Int32]
  freq : @hashmap.HashMap[Int64, Int32]
  id_hash : @hashmap.HashMap[Int64, Int32]
}

///|
/// Fraction of capacity allocated to the `small` probation FIFO in S3-FIFO.
pub let s3fifo_small_ratio : Double = 0.1

///|
/// Creates a three-queue S3-FIFO policy bounded by `cap` (entry count) or
/// `max_weight` (total weight).
pub fn new_s3fifo(cap? : Int64, max_weight? : Int64) -> S3Fifo {
  let max = max_i64(0L, max_weight.unwrap_or(cap.unwrap_or(0L)))
  let small_max = if max <= 0L {
    0L
  } else {
    max_i64(1L, int64_of_double(int64_to_double(max) * s3fifo_small_ratio))
  }
  let ghost_max = max2(1, int64_of_double(int64_to_double(max) * 0.9).to_int())
  {
    max_weight: max,
    small_max,
    ghost_max,
    small: new_list(),
    main: new_list(),
    ghost_order: [],
    ghost_head: @ref.Ref(0),
    ghost_set: @hashmap.HashMap([]),
    freq: @hashmap.HashMap([]),
    id_hash: @hashmap.HashMap([]),
  }
}

///|
fn S3Fifo::total_weight(self : S3Fifo) -> Int64 {
  self.small.weight_sum.val + self.main.weight_sum.val
}

///|
fn S3Fifo::bump_freq(self : S3Fifo, id : Int64) -> Bool {
  match self.freq.get(id) {
    Some(f) => {
      let next = if f >= 3 { 3 } else { f + 1 }
      ignore(self.freq.set(id, next))
      true
    }
    None => false
  }
}

///|
/// Lock-free-friendly read fast path: increments the entry's 2-bit saturating
/// counter without mutating any queue link. Returns `true` if `id` is live.
pub fn S3Fifo::hit_fast(self : S3Fifo, id : Int64) -> Bool {
  self.bump_freq(id)
}

///|
/// Current 2-bit frequency counter (`0..=3`) of `id`, or `None` if absent.
pub fn S3Fifo::freq_of(self : S3Fifo, id : Int64) -> Int32? {
  self.freq.get(id)
}

///|
/// Queue lengths `(small, main, ghost)` for diagnostics and testing.
pub fn S3Fifo::queues(self : S3Fifo) -> (Int32, Int32, Int32) {
  (self.small.length(), self.main.length(), self.ghost_set.length())
}

///|
fn S3Fifo::ghost_push(self : S3Fifo, hash : Int32) -> Unit {
  if self.ghost_max <= 0 {
    return
  }
  if self.ghost_set.contains(hash) {
    return
  }
  self.ghost_order.push(hash)
  ignore(self.ghost_set.set(hash, 1))
  while self.ghost_set.length() > self.ghost_max &&
        self.ghost_head.val < self.ghost_order.length() {
    let old = self.ghost_order[self.ghost_head.val]
    self.ghost_head.val += 1
    ignore(self.ghost_set.remove(old))
  }
  if self.ghost_head.val > 1024 &&
    self.ghost_head.val * 2 >= self.ghost_order.length() {
    let live : Array[Int32] = []
    for i = self.ghost_head.val; i < self.ghost_order.length(); i = i + 1 {
      live.push(self.ghost_order[i])
    }
    self.ghost_order.clear()
    self.ghost_order.append(live)
    self.ghost_head.val = 0
  }
}

///|
fn S3Fifo::evict_main(self : S3Fifo, evicted : Array[Int64]) -> Unit {
  while !self.main.is_empty() {
    match self.main.peek_front() {
      None => break
      Some(vid) => {
        let vw = self.main.weight_of(vid)
        let f = self.freq.get(vid).unwrap_or(0)
        ignore(self.main.pop_front())
        if f > 0 {
          ignore(self.freq.set(vid, f - 1))
          self.main.push_back(vid, vw)
        } else {
          ignore(self.freq.remove(vid))
          ignore(self.id_hash.remove(vid))
          evicted.push(vid)
          break
        }
      }
    }
  }
}

///|
fn S3Fifo::evict_small(self : S3Fifo, evicted : Array[Int64]) -> Unit {
  while !self.small.is_empty() {
    match self.small.peek_front() {
      None => break
      Some(vid) => {
        let vw = self.small.weight_of(vid)
        let f = self.freq.get(vid).unwrap_or(0)
        ignore(self.small.pop_front())
        if f > 0 {
          ignore(self.freq.set(vid, 0))
          self.main.push_back(vid, vw)
          break
        } else {
          match self.id_hash.get(vid) {
            Some(h) => self.ghost_push(h)
            None => ()
          }
          ignore(self.freq.remove(vid))
          ignore(self.id_hash.remove(vid))
          evicted.push(vid)
          break
        }
      }
    }
  }
}

///|
pub impl Policy for S3Fifo with fn hit(self : S3Fifo, id : Int64, _hash : Int32) -> Unit {
  ignore(self.bump_freq(id))
}

///|
pub impl Policy for S3Fifo with fn admit(
  self : S3Fifo,
  id : Int64,
  weight : Int64,
  hash : Int32,
) -> Array[Int64] {
  if self.max_weight <= 0L {
    return []
  }
  if weight <= 0L || weight > self.max_weight {
    return [id]
  }
  let evicted : Array[Int64] = []
  let in_ghost = self.ghost_set.contains(hash)
  if in_ghost {
    ignore(self.ghost_set.remove(hash))
    self.main.push_back(id, weight)
  } else {
    self.small.push_back(id, weight)
  }
  ignore(self.freq.set(id, 0))
  ignore(self.id_hash.set(id, hash))
  while self.total_weight() > self.max_weight {
    if !self.small.is_empty() &&
      (self.small.weight_sum.val > self.small_max || self.main.is_empty()) {
      self.evict_small(evicted)
    } else if !self.main.is_empty() {
      self.evict_main(evicted)
    } else {
      break
    }
  }
  evicted
}

///|
pub impl Policy for S3Fifo with fn forget(self : S3Fifo, id : Int64) -> Unit {
  if self.small.contains(id) {
    ignore(self.small.remove(id))
  } else if self.main.contains(id) {
    ignore(self.main.remove(id))
  }
  ignore(self.freq.remove(id))
  ignore(self.id_hash.remove(id))
}

///|
pub impl Policy for S3Fifo with fn size(self : S3Fifo) -> Int32 {
  self.small.length() + self.main.length()
}

///|
pub extend S3Fifo with Policy::{admit, hit, forget, size}

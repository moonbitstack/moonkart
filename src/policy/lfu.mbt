// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Least-frequently-used (LFU) eviction policy using O(1) frequency buckets
/// with least-recent-access tie-breaking inside each bucket.
pub struct Lfu {
  priv max_weight : Int64
  priv weight : Ref[Int64]
  priv min_freq : Ref[Int32]
  priv id_freq : @hashmap.HashMap[Int64, Int32]
  priv id_weight : @hashmap.HashMap[Int64, Int64]
  priv buckets : @hashmap.HashMap[Int32, IntrusiveList]
}

///|
/// Creates an LFU policy bounded by `cap` (entry count) or `max_weight` (total weight).
pub fn new_lfu(cap? : Int64, max_weight? : Int64) -> Lfu {
  {
    max_weight: max_i64(0L, max_weight.unwrap_or(cap.unwrap_or(0L))),
    weight: @ref.Ref(0L),
    min_freq: @ref.Ref(0),
    id_freq: @hashmap.HashMap([]),
    id_weight: @hashmap.HashMap([]),
    buckets: @hashmap.HashMap([]),
  }
}

///|
fn Lfu::bucket_for(self : Lfu, freq : Int32) -> IntrusiveList {
  match self.buckets.get(freq) {
    Some(list) => list
    None => {
      let list = new_list()
      ignore(self.buckets.set(freq, list))
      list
    }
  }
}

///|
fn Lfu::find_next_min_freq(self : Lfu) -> Int32 {
  let mut best = 0
  let mut found = false
  for pair in self.buckets.to_array() {
    if !pair.1.is_empty() && (!found || pair.0 < best) {
      best = pair.0
      found = true
    }
  }
  best
}

///|
/// Recorded access frequency for active entry `id`, or `None` if not tracked.
pub fn Lfu::frequency(self : Lfu, id : Int64) -> Int32? {
  self.id_freq.get(id)
}

///|
pub impl Policy for Lfu with fn hit(self : Lfu, id : Int64, _hash : Int32) -> Unit {
  match self.id_freq.get(id) {
    None => ()
    Some(f) => {
      let w = self.id_weight.get(id).unwrap_or(0L)
      let old_bucket = self.bucket_for(f)
      old_bucket.remove(id)
      if old_bucket.is_empty() {
        ignore(self.buckets.remove(f))
        if self.min_freq.val == f {
          self.min_freq.val = f + 1
        }
      }
      let nf = f + 1
      ignore(self.id_freq.set(id, nf))
      self.bucket_for(nf).push_back(id, w)
    }
  }
}

///|
pub impl Policy for Lfu with fn admit(
  self : Lfu,
  id : Int64,
  weight : Int64,
  _hash : Int32,
) -> Array[Int64] {
  if self.max_weight <= 0L || weight <= 0L || weight > self.max_weight {
    return [id]
  }
  let evicted : Array[Int64] = []
  // Evict lowest-frequency LRU entries before inserting newcomer at freq=1.
  while self.weight.val + weight > self.max_weight && !self.id_freq.is_empty() {
    let mf = match self.buckets.get(self.min_freq.val) {
      Some(b) if !b.is_empty() => self.min_freq.val
      _ => {
        let next_mf = self.find_next_min_freq()
        if next_mf == 0 {
          break
        }
        self.min_freq.val = next_mf
        next_mf
      }
    }
    let bucket = self.bucket_for(mf)
    match bucket.peek_front() {
      Some(vid) => {
        let vw = self.id_weight.get(vid).unwrap_or(bucket.weight_of(vid))
        ignore(bucket.pop_front())
        if bucket.is_empty() {
          ignore(self.buckets.remove(mf))
        }
        ignore(self.id_freq.remove(vid))
        ignore(self.id_weight.remove(vid))
        self.weight.val -= vw
        evicted.push(vid)
      }
      None => break
    }
  }
  ignore(self.id_freq.set(id, 1))
  ignore(self.id_weight.set(id, weight))
  self.bucket_for(1).push_back(id, weight)
  self.weight.val += weight
  self.min_freq.val = 1
  evicted
}

///|
pub impl Policy for Lfu with fn forget(self : Lfu, id : Int64) -> Unit {
  match self.id_freq.get(id) {
    None => ()
    Some(f) => {
      let w = self.id_weight.get(id).unwrap_or(0L)
      let bucket = self.bucket_for(f)
      bucket.remove(id)
      if bucket.is_empty() {
        ignore(self.buckets.remove(f))
      }
      ignore(self.id_freq.remove(id))
      ignore(self.id_weight.remove(id))
      self.weight.val -= w
      if f == self.min_freq.val && !self.buckets.contains(f) {
        self.min_freq.val = self.find_next_min_freq()
      }
    }
  }
}

///|
pub impl Policy for Lfu with fn size(self : Lfu) -> Int32 {
  self.id_freq.length()
}

///|
pub extend Lfu with Policy::{admit, hit, forget, size}

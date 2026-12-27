// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A pluggable eviction policy. The cache assigns every entry an opaque numeric
/// id and hands the policy the entry's key hash alongside it. Policies that
/// track frequency use the hash, so a key keeps its history across eviction and
/// re-admission even though every insertion gets a fresh id. A policy never sees
/// a key or a value. Implement this trait of your own type and hand the instance
/// to the cache to use a strategy the library does not ship.
pub(open) trait Policy {
  /// Record a read of an entry that is already present. `hash` is the hash of
  /// the entry's key.
  fn hit(self : Self, id : Int64, hash : Int32) -> Unit
  /// Record admission of a new entry of the given weight and key hash, and
  /// return the ids the cache must evict. The list may contain `id` itself,
  /// which means the entry was refused and the cache should drop it.
  fn admit(self : Self, id : Int64, weight : Int64, hash : Int32) -> Array[
    Int64,
  ]
  /// Forget an entry removed for a reason other than capacity.
  fn forget(self : Self, id : Int64) -> Unit
  /// Number of entries the policy currently tracks.
  fn size(self : Self) -> Int32
}

///|
/// Fraction of capacity given to the admission window in W-TinyLFU. The window
/// admits new entries before they must earn a place in the main region, so a
/// burst of one-hit wonders does not evict the working set.
pub let tinylfu_window_ratio : Double = 0.1

///|
/// Fraction of the main region given to the protected segment in W-TinyLFU.
/// Entries read at least once are promoted here, away from the probation queue.
pub let tinylfu_protected_ratio : Double = 0.8

///|
/// How a newcomer earns a place where room is already taken. The in-memory
/// policies decide this themselves; a second tier over a slower medium takes it
/// as a knob, because there a wrong decision costs a write as well.
pub(all) enum Admission {
  /// Keep the newcomer only if it has been seen more often than the record it
  /// would displace, which is the rule TinyLFU states: a key seen once cannot
  /// push out a key seen twice. A record that loses stays wherever its caller
  /// already put it and never reaches the slower medium.
  ByValue
  /// Keep everything that fits, and let the least recently used record go to
  /// make room. Predictable, and the right choice when every write matters.
  TakeAll
}

///|
/// A node of the intrusive doubly linked list used by the LRU-family policies.
priv struct Link {
  prev : Int64
  next : Int64
  weight : Int64
}

///|
/// A doubly linked list keyed by id, with `0` as the empty marker so valid ids
/// (which start at 1) never collide with it. Every mutable piece lives in a
/// `Ref` so that copying the list still mutates the one shared list.
priv struct IntrusiveList {
  head : Ref[Int64]
  tail : Ref[Int64]
  links : @hashmap.HashMap[Int64, Link]
  weight_sum : Ref[Int64]
}

///|
fn new_list() -> IntrusiveList {
  {
    head: @ref.Ref(0),
    tail: @ref.Ref(0),
    links: @hashmap.HashMap([]),
    weight_sum: @ref.Ref(0),
  }
}

///|
fn IntrusiveList::length(self : IntrusiveList) -> Int32 {
  self.links.length()
}

///|
fn IntrusiveList::is_empty(self : IntrusiveList) -> Bool {
  self.links.is_empty()
}

///|
fn IntrusiveList::contains(self : IntrusiveList, id : Int64) -> Bool {
  self.links.contains(id)
}

///|
fn IntrusiveList::weight_of(self : IntrusiveList, id : Int64) -> Int64 {
  match self.links.get(id) {
    Some(l) => l.weight
    None => 0
  }
}

///|
fn IntrusiveList::push_back(
  self : IntrusiveList,
  id : Int64,
  weight : Int64,
) -> Unit {
  ignore(self.links.set(id, { prev: self.tail.val, next: 0, weight, }))
  if self.tail.val != 0 {
    match self.links.get(self.tail.val) {
      Some(t) =>
        ignore(
          self.links.set(self.tail.val, {
            prev: t.prev,
            next: id,
            weight: t.weight,
          }),
        )
      None => ()
    }
  } else {
    self.head.val = id
  }
  self.tail.val = id
  self.weight_sum.val += weight
}

///|
fn IntrusiveList::peek_front(self : IntrusiveList) -> Int64? {
  if self.head.val == 0 {
    None
  } else {
    Some(self.head.val)
  }
}

///|
fn IntrusiveList::pop_front(self : IntrusiveList) -> Int64? {
  if self.head.val == 0 {
    return None
  }
  let h = self.head.val
  match self.links.get(h) {
    Some(node) => {
      self.head.val = node.next
      if node.next != 0 {
        match self.links.get(node.next) {
          Some(n) =>
            ignore(
              self.links.set(node.next, {
                prev: 0,
                next: n.next,
                weight: n.weight,
              }),
            )
          None => ()
        }
      } else {
        self.tail.val = 0
      }
      self.weight_sum.val -= node.weight
      ignore(self.links.remove(h))
      Some(h)
    }
    None => None
  }
}

///|
fn IntrusiveList::remove(self : IntrusiveList, id : Int64) -> Unit {
  match self.links.get(id) {
    None => ()
    Some(node) => {
      if node.prev != 0 {
        match self.links.get(node.prev) {
          Some(p) =>
            ignore(
              self.links.set(node.prev, {
                prev: p.prev,
                next: node.next,
                weight: p.weight,
              }),
            )
          None => ()
        }
      } else {
        self.head.val = node.next
      }
      if node.next != 0 {
        match self.links.get(node.next) {
          Some(n) =>
            ignore(
              self.links.set(node.next, {
                prev: node.prev,
                next: n.next,
                weight: n.weight,
              }),
            )
          None => ()
        }
      } else {
        self.tail.val = node.prev
      }
      self.weight_sum.val -= node.weight
      ignore(self.links.remove(id))
    }
  }
}

///|
fn IntrusiveList::move_to_back(self : IntrusiveList, id : Int64) -> Unit {
  match self.links.get(id) {
    Some(node) => {
      let w = node.weight
      self.remove(id)
      self.push_back(id, w)
    }
    None => ()
  }
}

///|
/// Least-recently-used policy: the entry not touched for the longest time
/// leaves first.
struct Lru {
  max_weight : Int64
  weight : Ref[Int64]
  order : IntrusiveList
}

///|
/// Creates an LRU policy. Set at most one of `max_weight` (evict by weight) or
/// `cap` (evict by entry count).
pub fn new_lru(cap? : Int64, max_weight? : Int64) -> Lru {
  {
    max_weight: max_weight.unwrap_or(cap.unwrap_or(0)),
    weight: @ref.Ref(0),
    order: new_list(),
  }
}

///|
pub impl Policy for Lru with fn hit(self : Lru, id : Int64, _hash : Int32) -> Unit {
  self.order.move_to_back(id)
}

///|
pub impl Policy for Lru with fn admit(
  self : Lru,
  id : Int64,
  weight : Int64,
  _hash : Int32,
) -> Array[Int64] {
  self.order.push_back(id, weight)
  self.weight.val += weight
  let evicted : Array[Int64] = []
  while self.max_weight > 0 && self.weight.val > self.max_weight {
    match self.order.peek_front() {
      Some(v) => {
        let w = self.order.weight_of(v)
        ignore(self.order.pop_front())
        self.weight.val -= w
        evicted.push(v)
      }
      None => break
    }
  }
  evicted
}

///|
pub impl Policy for Lru with fn forget(self : Lru, id : Int64) -> Unit {
  if self.order.contains(id) {
    self.weight.val -= self.order.weight_of(id)
    ignore(self.order.remove(id))
  }
}

///|
pub impl Policy for Lru with fn size(self : Lru) -> Int32 {
  self.order.length()
}

///|
pub extend Lru with Policy::{admit, hit, forget, size}

///|
fn max2(a : Int32, b : Int32) -> Int32 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn min2(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn max_i64(a : Int64, b : Int64) -> Int64 {
  if a > b {
    a
  } else {
    b
  }
}

///|
fn min_i64(a : Int64, b : Int64) -> Int64 {
  if a < b {
    a
  } else {
    b
  }
}

///|
fn int64_of_double(d : Double) -> Int64 {
  d.to_int64()
}

///|
fn int64_to_double(i : Int64) -> Double {
  i.to_double()
}

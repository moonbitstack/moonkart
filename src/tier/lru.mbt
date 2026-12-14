// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The order a second tier evicts in. Keys are kept in a doubly linked list over
// a hash map, so a read moves a key to the back and an eviction takes the front
// without scanning. The links are rebuilt rather than mutated in place: a
// `HashMap` hands back a copy, so a field write on it would be lost.

///|
priv struct Lru[K] {
  entries : @stlmap.IndexMap[K, Unit]
}

///|
fn[K] Lru::new() -> Lru[K] {
  { entries: @stlmap.IndexMap::new(), }
}

///|
/// The key that would leave first.
fn[K] Lru::front(self : Lru[K]) -> K? {
  self.entries.get_index(0).map(fn(p) { p.0 })
}

///|
fn[K : Eq + Hash] Lru::push_back(self : Lru[K], key : K) -> Unit {
  ignore(self.entries.set(key, ()))
}

///|
fn[K : Eq + Hash] Lru::remove(self : Lru[K], key : K) -> Unit {
  ignore(self.entries.shift_remove(key))
}

///|
/// Puts `key` at the back, whether or not it was already in the list.
fn[K : Eq + Hash] Lru::move_to_back(self : Lru[K], key : K) -> Unit {
  if self.entries.contains(key) {
    ignore(self.entries.shift_remove(key))
  }
  self.push_back(key)
}

///|
/// Every key, least recently used first.
fn[K] Lru::to_array(self : Lru[K]) -> Array[K] {
  self.entries.keys().collect()
}

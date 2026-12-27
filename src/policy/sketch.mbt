// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A 64-bit SWAR bit-packed 4-row 4-bit Count-Min frequency sketch paired with
/// a 1-bit Doorknob Bloom pre-filter.
///
/// Each `UInt64` word packs 16 saturating 4-bit counters (`0..=15`), cutting
/// counter memory by 8× relative to an `Int32` array and halving all 16 slots
/// simultaneously via `(word >> 1) & 0x7777_7777_7777_7777UL` on every reset.
struct Sketch {
  words : Array[UInt64]
  row_words : Int32
  mask : Int32
  doorknob : Array[UInt64]
  doorknob_mask : Int32
  count : Ref[Int32]
  sample_size : Int32
}

///|
let sketch_seeds : Array[Int32] = [
  0x9e3779b1, 0x85ebca77, 0xc2b2ae3d, 0x27d4eb2f,
]

///|
let swar_half_mask : UInt64 = 0x7777777777777777UL

///|
/// Creates a SWAR-packed sketch sized for `capacity` keys. Capacities below 16
/// are rounded up to 16 slots per row (one 64-bit word per row).
pub fn Sketch::new(capacity : Int32) -> Sketch {
  let width = max2(16, (capacity * 4).next_power_of_two())
  let row_words = max2(1, width >> 4)
  let dk_bits = max2(64, width)
  let dk_words = max2(1, dk_bits >> 6)
  {
    words: Array::make(row_words * 4, 0UL),
    row_words,
    mask: width - 1,
    doorknob: Array::make(dk_words, 0UL),
    doorknob_mask: dk_bits - 1,
    count: @ref.Ref(0),
    sample_size: max2(16, capacity * 10),
  }
}

///|
fn Sketch::read_nibble(self : Sketch, row : Int32, slot : Int32) -> Int32 {
  let word_idx = row * self.row_words + (slot >> 4)
  let shift = (slot & 15) << 2
  ((self.words[word_idx] >> shift) & 0xfUL).to_int()
}

///|
fn Sketch::inc_nibble(self : Sketch, row : Int32, slot : Int32) -> Unit {
  let word_idx = row * self.row_words + (slot >> 4)
  let shift = (slot & 15) << 2
  let word = self.words[word_idx]
  let cur = ((word >> shift) & 0xfUL).to_int()
  if cur < 15 {
    let next = (cur + 1).to_uint64()
    let clear = 0xfUL << shift
    self.words[word_idx] = (word & clear.lnot()) | (next << shift)
  }
}

///|
/// Queries and sets the 1-bit Doorknob pre-filter for `hash`.
/// Returns `true` if `hash` was already present in the current sample window.
pub fn Sketch::doorknob_seen(self : Sketch, hash : Int32) -> Bool {
  let b1 = (hash * sketch_seeds[0]) & self.doorknob_mask
  let b2 = (hash * sketch_seeds[1]) & self.doorknob_mask
  let w1 = b1 >> 6
  let m1 = 1UL << (b1 & 63)
  let w2 = b2 >> 6
  let m2 = 1UL << (b2 & 63)
  let seen = (self.doorknob[w1] & m1) != 0UL && (self.doorknob[w2] & m2) != 0UL
  self.doorknob[w1] = self.doorknob[w1] | m1
  self.doorknob[w2] = self.doorknob[w2] | m2
  seen
}

///|
/// Clears the 1-bit Doorknob Bloom filter.
pub fn Sketch::doorknob_reset(self : Sketch) -> Unit {
  for i = 0; i < self.doorknob.length(); i = i + 1 {
    self.doorknob[i] = 0UL
  }
}

///|
/// Counts one sighting of `hash` with Doorknob pre-filtering: first sighting
/// marks the 1-bit filter without inflating the 4-bit counters; subsequent
/// sightings increment all four rows.
pub fn Sketch::record_filtered(self : Sketch, hash : Int32) -> Unit {
  if self.count.val >= self.sample_size {
    self.age()
  }
  if self.doorknob_seen(hash) {
    for i = 0; i < 4; i = i + 1 {
      let idx = (hash * sketch_seeds[i]) & self.mask
      self.inc_nibble(i, idx)
    }
  }
  self.count.val += 1
}

///|
/// Counts one sighting of the key whose hash is `hash`, halving the whole table
/// first when the sample window is full.
pub fn Sketch::record(self : Sketch, hash : Int32) -> Unit {
  if self.count.val >= self.sample_size {
    self.age()
  }
  for i = 0; i < 4; i = i + 1 {
    let idx = (hash * sketch_seeds[i]) & self.mask
    self.inc_nibble(i, idx)
  }
  self.count.val += 1
}

///|
/// The estimated frequency of the key whose hash is `hash`: the smallest of its
/// four 4-bit counters, which collisions cannot inflate.
pub fn Sketch::estimate(self : Sketch, hash : Int32) -> Int32 {
  let mut est = 15
  for i = 0; i < 4; i = i + 1 {
    let idx = (hash * sketch_seeds[i]) & self.mask
    est = min2(est, self.read_nibble(i, idx))
  }
  est
}

///|
/// Halves all 4-bit counters simultaneously via 64-bit SWAR bit masking and
/// resets the Doorknob filter.
pub fn Sketch::age(self : Sketch) -> Unit {
  for i = 0; i < self.words.length(); i = i + 1 {
    self.words[i] = (self.words[i] >> 1) & swar_half_mask
  }
  self.doorknob_reset()
  self.count.val = self.count.val / 2
}

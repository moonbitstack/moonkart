// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Open seam for any second-tier backing store (disk log, browser storage,
/// memory-mapped segment, or remote object cache) plugged into [`HybridCache`].
/// Built as a generic record of closures (following MoonBit's `Sink`/`Source`
/// idiom) so callers can adapt any backing store without trait object limits.
pub struct StorageTier[K, V] {
  get : (K) -> V?
  set : (K, V) -> Unit
  remove : (K) -> Bool
  contains : (K) -> Bool
}

///|
/// Constructs a [`StorageTier`] handle from four backing-store operations.
pub fn[K, V] StorageTier::new(
  get~ : (K) -> V?,
  set~ : (K, V) -> Unit,
  remove~ : (K) -> Bool,
  contains~ : (K) -> Bool,
) -> StorageTier[K, V] {
  { get, set, remove, contains, }
}

///|
/// Returns the value stored in L2 for `key`, or `None`.
pub fn[K, V] StorageTier::tier_get(self : StorageTier[K, V], key : K) -> V? {
  (self.get)(key)
}

///|
/// Persists `(key, value)` in L2.
pub fn[K, V] StorageTier::tier_set(
  self : StorageTier[K, V],
  key : K,
  value : V,
) -> Unit {
  (self.set)(key, value)
}

///|
/// Removes `key` from L2, returning whether it was present.
pub fn[K, V] StorageTier::tier_remove(
  self : StorageTier[K, V],
  key : K,
) -> Bool {
  (self.remove)(key)
}

///|
/// Whether L2 currently holds `key`.
pub fn[K, V] StorageTier::tier_contains(
  self : StorageTier[K, V],
  key : K,
) -> Bool {
  (self.contains)(key)
}

///|
/// How writes flow from the L1 memory cache down to the L2 [`StorageTier`].
pub(all) enum WritePolicy {
  /// Writes stay in L1 only; only entries evicted from L1 for `Capacity` spill
  /// down to L2, minimizing write amplification on hot working sets.
  SpillOnEvict
  /// Every write updates both L1 and L2 immediately.
  WriteThrough
}

///|
/// Counters tracking traffic across L1 and L2 inside a [`HybridCache`].
pub(all) struct HybridStats {
  mut l1_hits : Int64
  mut l2_hits : Int64
  mut misses : Int64
  mut spills : Int64
  mut writes_l2 : Int64
  mut promotions : Int64
}

///|
/// Two-tier hybrid cache uniting an L1 memory [`@moonkart.Cache`] with any L2
/// [`StorageTier`] under either `SpillOnEvict` or `WriteThrough`.
struct HybridCache[K, V] {
  l1 : @moonkart.Cache[K, V]
  l2 : StorageTier[K, V]
  write_policy : WritePolicy
  stats : @ref.Ref[HybridStats]
}

///|
/// Builds a hybrid cache over `l1` and `l2`.
pub fn[K, V] HybridCache::new(
  l1 : @moonkart.Cache[K, V],
  l2 : StorageTier[K, V],
  write_policy~ : WritePolicy = SpillOnEvict,
) -> HybridCache[K, V] {
  {
    l1,
    l2,
    write_policy,
    stats: @ref.Ref({
      l1_hits: 0L,
      l2_hits: 0L,
      misses: 0L,
      spills: 0L,
      writes_l2: 0L,
      promotions: 0L,
    }),
  }
}

///|
/// Builds a `SpillOnEvict` hybrid cache wired automatically so every L1
/// `Capacity` eviction spills straight into `l2`.
pub fn[K : Eq + Hash, V] HybridCache::spill(
  policy : &@policy.Policy,
  l2 : StorageTier[K, V],
  weigher? : @moonkart.Weigher[K, V],
  clock~ : @moonkart.Clock = fn() { 0L },
  expiry? : @moonkart.Expiry[K, V],
) -> HybridCache[K, V] {
  let stats : @ref.Ref[HybridStats] = @ref.Ref({
    l1_hits: 0L,
    l2_hits: 0L,
    misses: 0L,
    spills: 0L,
    writes_l2: 0L,
    promotions: 0L,
  })
  let listener : @moonkart.RemovalListener[K, V] = fn(k, v, reason) {
    match reason {
      Capacity => {
        (l2.set)(k, v)
        stats.val.spills += 1L
        stats.val.writes_l2 += 1L
      }
      _ => ()
    }
  }
  let l1 = @moonkart.new(
    policy,
    weigher?,
    clock~,
    expiry?,
    removal_listener=listener,
  )
  { l1, l2, write_policy: SpillOnEvict, stats, }
}

///|
/// The L1 memory cache underneath.
pub fn[K, V] HybridCache::l1(self : HybridCache[K, V]) -> @moonkart.Cache[K, V] {
  self.l1
}

///|
/// The L2 storage tier underneath.
pub fn[K, V] HybridCache::l2(self : HybridCache[K, V]) -> StorageTier[K, V] {
  self.l2
}

///|
/// Snapshot of hybrid cache counters.
pub fn[K, V] HybridCache::stats(self : HybridCache[K, V]) -> HybridStats {
  self.stats.val
}

///|
/// Number of entries currently resident in L1.
pub fn[K, V] HybridCache::size(self : HybridCache[K, V]) -> Int64 {
  self.l1.size()
}

///|
/// Reads `key`: checks L1 first; on a miss, reads L2 and promotes the hit back
/// into L1 so subsequent reads stay in memory.
#alias("_[_]")
pub fn[K : Eq + Hash, V] HybridCache::get(
  self : HybridCache[K, V],
  key : K,
) -> V? {
  match self.l1.get(key) {
    Some(v) => {
      self.stats.val.l1_hits += 1L
      Some(v)
    }
    None =>
      match (self.l2.get)(key) {
        Some(v) => {
          self.stats.val.l2_hits += 1L
          self.stats.val.promotions += 1L
          self.l1.set(key, v)
          Some(v)
        }
        None => {
          self.stats.val.misses += 1L
          None
        }
      }
  }
}

///|
/// Writes `(key, value)`. Under `WriteThrough`, writes to L2 immediately; under
/// `SpillOnEvict`, writes only to L1 and spills displaced entries on eviction.
#alias("_[_]=_")
pub fn[K : Eq + Hash, V] HybridCache::set(
  self : HybridCache[K, V],
  key : K,
  value : V,
) -> Unit {
  self.l1.set(key, value)
  match self.write_policy {
    WriteThrough => {
      (self.l2.set)(key, value)
      self.stats.val.writes_l2 += 1L
    }
    SpillOnEvict => ()
  }
}

///|
/// Removes `key` from both L1 and L2.
pub fn[K : Eq + Hash, V] HybridCache::remove(
  self : HybridCache[K, V],
  key : K,
) -> Bool {
  let in_l1 = self.l1.remove(key)
  let in_l2 = (self.l2.remove)(key)
  in_l1 || in_l2
}

///|
/// Whether `key` is present in either L1 or L2.
pub fn[K : Eq + Hash, V] HybridCache::contains(
  self : HybridCache[K, V],
  key : K,
) -> Bool {
  self.l1.contains(key) || (self.l2.contains)(key)
}

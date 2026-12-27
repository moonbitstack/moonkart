// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn[K : Eq + Hash, V] build(
  policy : &@policy.Policy,
  weigher : Weigher[K, V]?,
  clock : Clock,
  expiry : Expiry[K, V]?,
  removal_listener : RemovalListener[K, V]?,
) -> Cache[K, V] {
  {
    state: @ref.Ref({
      policy,
      weigher,
      clock,
      expiry,
      removal_listener,
      entries: @hashmap.HashMap([]),
      id_to_key: @hashmap.HashMap([]),
      wheel: ExpiryWheel::new(),
      next_id: 1,
      stats: {
        hit_count: 0,
        miss_count: 0,
        eviction_count: 0,
        eviction_weight: 0,
        load_success_count: 0,
        load_failure_count: 0,
        total_load_time: 0,
      },
    }),
  }
}

///|
/// Builds a cache from a policy and a [`Config`] bundle.
pub fn[K : Eq + Hash, V] new_with_config(
  policy : &@policy.Policy,
  config : Config[K, V],
) -> Cache[K, V] {
  build(
    policy,
    config.weigher,
    config.clock,
    config.expiry,
    config.removal_listener,
  )
}

///|
/// Builds a cache from a policy and individual knobs. Capacity belongs to the
/// policy: pass `cap` or `max_weight` to the policy preset, not here.
pub fn[K : Eq + Hash, V] new(
  policy : &@policy.Policy,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  build(policy, weigher, clock, expiry, removal_listener)
}

///|
/// A cache that evicts least-recently-used entries.
pub fn[K : Eq + Hash, V] lru_cache(
  cap? : Int64,
  max_weight? : Int64,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  new(
    @policy.new_lru(cap?, max_weight?),
    weigher?,
    clock~,
    expiry?,
    removal_listener?,
  )
}

///|
/// A cache using the SOSP 2023 three-queue S3-FIFO policy.
pub fn[K : Eq + Hash, V] s3fifo_cache(
  cap? : Int64,
  max_weight? : Int64,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  new(
    @policy.new_s3fifo(cap?, max_weight?),
    weigher?,
    clock~,
    expiry?,
    removal_listener?,
  )
}

///|
/// A cache using Adaptive Replacement Cache (ARC).
pub fn[K : Eq + Hash, V] arc_cache(
  cap? : Int64,
  max_weight? : Int64,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  new(
    @policy.new_arc(cap?, max_weight?),
    weigher?,
    clock~,
    expiry?,
    removal_listener?,
  )
}

///|
/// A cache that evicts the least frequently used entries, breaking ties by LRU.
pub fn[K : Eq + Hash, V] lfu_cache(
  cap? : Int64,
  max_weight? : Int64,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  new(
    @policy.new_lfu(cap?, max_weight?),
    weigher?,
    clock~,
    expiry?,
    removal_listener?,
  )
}

///|
/// A cache using W-TinyLFU (the default).
pub fn[K : Eq + Hash, V] tinylfu_cache(
  cap? : Int64,
  max_weight? : Int64,
  window_ratio~ : Double = @policy.tinylfu_window_ratio,
  protected_ratio~ : Double = @policy.tinylfu_protected_ratio,
  adaptive~ : Bool = false,
  weigher? : Weigher[K, V],
  clock~ : Clock = zero_clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
) -> Cache[K, V] {
  new(
    @policy.new_tinylfu(
      cap?,
      max_weight?,
      window_ratio~,
      protected_ratio~,
      adaptive~,
    ),
    weigher?,
    clock~,
    expiry?,
    removal_listener?,
  )
}

///|
/// Memoizes a pure function `f` behind a bounded W-TinyLFU cache.
pub fn[K : Eq + Hash, V] memoize(f : (K) -> V, cap~ : Int64 = 128L) -> (K) -> V {
  let cache : Cache[K, V] = tinylfu_cache(cap~)
  fn(k) {
    match cache.get(k) {
      Some(v) => v
      None => {
        let v = f(k)
        cache.set(k, v)
        v
      }
    }
  }
}

// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The cross-cutting knobs of a cache, bundled so they can be built once and
/// reused across caches. Capacity lives on the eviction policy, not here.
///
/// [`default_config`] fills in every knob; write the record out when one of them
/// differs, and hand the result to `new_with_config`.
pub(all) struct Config[K, V] {
  weigher : Weigher[K, V]?
  clock : Clock
  expiry : Expiry[K, V]?
  removal_listener : RemovalListener[K, V]?
}

///|
/// A config with every knob at its default: no weigher (each entry weighs one),
/// the deterministic zero clock, no expiry, no listener.
pub fn[K, V] default_config() -> Config[K, V] {
  { weigher: None, clock: zero_clock, expiry: None, removal_listener: None, }
}

///|
/// Resolve a base `Config` against flat overrides using `@moonknob` precedence.
#callsite(autofill(loc))
pub fn[K, V] Config::resolve(
  config~ : Config[K, V] = default_config(),
  weigher? : Weigher[K, V],
  clock? : Clock,
  expiry? : Expiry[K, V],
  removal_listener? : RemovalListener[K, V],
  wins~ : @moonknob.Wins = Extra,
  clash~ : @moonknob.OnClash[Config[K, V]] = Ignore,
  loc~ : SourceLoc,
) -> Config[K, V] {
  let names : Array[String] = []
  let pick_opt = fn(name : String, base_has : Bool, given : Bool) -> Bool {
    if given && base_has {
      names.push(name)
      match wins {
        Extra => true
        Base => false
      }
    } else {
      given
    }
  }
  let next_weigher = if pick_opt(
      "weigher",
      config.weigher is Some(_),
      weigher is Some(_),
    ) {
    weigher
  } else {
    config.weigher
  }
  let next_clock = match clock {
    Some(c) => {
      names.push("clock")
      match wins {
        Extra => c
        Base => config.clock
      }
    }
    None => config.clock
  }
  let next_expiry = if pick_opt(
      "expiry",
      config.expiry is Some(_),
      expiry is Some(_),
    ) {
    expiry
  } else {
    config.expiry
  }
  let next_listener = if pick_opt(
      "removal_listener",
      config.removal_listener is Some(_),
      removal_listener is Some(_),
    ) {
    removal_listener
  } else {
    config.removal_listener
  }
  let merged : Config[K, V] = {
    weigher: next_weigher,
    clock: next_clock,
    expiry: next_expiry,
    removal_listener: next_listener,
  }
  clash.settle(
    config,
    merged,
    names,
    "Config::resolve: config and arguments",
    loc~,
  )
}

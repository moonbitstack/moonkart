// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// W-TinyLFU policy: a small admission window feeds a segmented LRU (probation
/// and protected) guarded by a SWAR frequency sketch keyed by the entry's key
/// hash, so often-read keys survive even after they age out of recency.
/// Optional hill-climbing tunes `window_ratio` dynamically across traffic shifts.
struct Tinylfu {
  max_weight : Int64
  window_max : Ref[Int64]
  protected_max : Ref[Int64]
  protected_ratio : Double
  window : IntrusiveList
  probation : IntrusiveList
  protected_list : IntrusiveList
  sketch : Sketch
  climber : Climber?
  id_hash : @hashmap.HashMap[Int64, Int32]
}

///|
/// Creates a W-TinyLFU policy. `window_ratio` sizes the admission window;
/// `protected_ratio` sizes the protected segment of the main region. Set
/// `adaptive=true` to enable hill-climbing window sizing.
pub fn new_tinylfu(
  cap? : Int64,
  max_weight? : Int64,
  window_ratio~ : Double = tinylfu_window_ratio,
  protected_ratio~ : Double = tinylfu_protected_ratio,
  adaptive~ : Bool = false,
) -> Tinylfu {
  let max = max_weight.unwrap_or(cap.unwrap_or(0))
  let window_max = max_i64(
    1,
    int64_of_double(int64_to_double(max) * window_ratio),
  )
  let remain = max_i64(0L, max - window_max)
  let protected_max = int64_of_double(int64_to_double(remain) * protected_ratio)
  let climber = if adaptive {
    Some(
      Climber::new(initial=window_ratio, sample_size=max_i64(32L, max * 10L)),
    )
  } else {
    None
  }
  {
    max_weight: max,
    window_max: @ref.Ref(window_max),
    protected_max: @ref.Ref(protected_max),
    protected_ratio,
    window: new_list(),
    probation: new_list(),
    protected_list: new_list(),
    sketch: Sketch::new(max.to_int()),
    climber,
    id_hash: @hashmap.HashMap([]),
  }
}

///|
/// Current admission window ratio in use (reflects hill-climbing adjustments
/// when `adaptive=true`).
pub fn Tinylfu::window_ratio(self : Tinylfu) -> Double {
  match self.climber {
    Some(c) => c.ratio()
    None =>
      if self.max_weight <= 0L {
        tinylfu_window_ratio
      } else {
        int64_to_double(self.window_max.val) / int64_to_double(self.max_weight)
      }
  }
}

///|
/// Returns the current segment weights `(window, probation, protected)`.
pub fn Tinylfu::segment_weights(self : Tinylfu) -> (Int64, Int64, Int64) {
  (
    self.window.weight_sum.val,
    self.probation.weight_sum.val,
    self.protected_list.weight_sum.val,
  )
}

///|
fn Tinylfu::maybe_climb(self : Tinylfu) -> Unit {
  match self.climber {
    None => ()
    Some(c) => {
      let (changed, ratio) = c.maybe_adjust()
      if changed {
        let wm = max_i64(
          1L,
          min_i64(
            max_i64(1L, self.max_weight - 1L),
            int64_of_double(int64_to_double(self.max_weight) * ratio),
          ),
        )
        let remain = max_i64(0L, self.max_weight - wm)
        self.window_max.val = wm
        self.protected_max.val = int64_of_double(
          int64_to_double(remain) * self.protected_ratio,
        )
      }
    }
  }
}

///|
fn Tinylfu::total_weight(self : Tinylfu) -> Int64 {
  self.window.weight_sum.val +
  self.probation.weight_sum.val +
  self.protected_list.weight_sum.val
}

///|
fn Tinylfu::evict(self : Tinylfu) -> Array[Int64] {
  let evicted : Array[Int64] = []
  while self.total_weight() > self.max_weight && !self.window.is_empty() {
    let cand = match self.window.peek_front() {
      Some(c) => c
      None => break
    }
    let cw = self.window.weight_of(cand)
    let chash = self.id_hash.get(cand).unwrap_or(0)
    ignore(self.window.pop_front())
    let main_weight = self.probation.weight_sum.val +
      self.protected_list.weight_sum.val
    let main_cap = self.max_weight - self.window_max.val
    let victim_opt = if !self.probation.is_empty() {
      self.probation.peek_front()
    } else if !self.protected_list.is_empty() {
      self.protected_list.peek_front()
    } else {
      None
    }
    let admit = if main_weight + cw <= main_cap {
      true
    } else {
      match victim_opt {
        None => true
        Some(v) => {
          let vhash = self.id_hash.get(v).unwrap_or(0)
          self.sketch.estimate(chash) > self.sketch.estimate(vhash)
        }
      }
    }
    if admit {
      self.probation.push_back(cand, cw)
      if main_weight + cw > main_cap {
        match victim_opt {
          Some(v) => {
            if self.probation.contains(v) {
              ignore(self.probation.remove(v))
            } else {
              ignore(self.protected_list.remove(v))
            }
            ignore(self.id_hash.remove(v))
            evicted.push(v)
          }
          None => ()
        }
      }
    } else {
      ignore(self.id_hash.remove(cand))
      evicted.push(cand)
    }
  }
  evicted
}

///|
pub impl Policy for Tinylfu with fn hit(
  self : Tinylfu,
  id : Int64,
  hash : Int32,
) -> Unit {
  self.sketch.record(hash)
  match self.climber {
    Some(c) => {
      c.record_hit()
      self.maybe_climb()
    }
    None => ()
  }
  if self.window.contains(id) {
    self.window.move_to_back(id)
  } else if self.probation.contains(id) {
    let w = self.probation.weight_of(id)
    ignore(self.probation.remove(id))
    if self.protected_list.weight_sum.val + w <= self.protected_max.val {
      self.protected_list.push_back(id, w)
    } else {
      match self.protected_list.peek_front() {
        Some(pf) => {
          let pw = self.protected_list.weight_of(pf)
          ignore(self.protected_list.pop_front())
          self.probation.push_back(pf, pw)
        }
        None => ()
      }
      self.protected_list.push_back(id, w)
    }
  } else if self.protected_list.contains(id) {
    self.protected_list.move_to_back(id)
  }
}

///|
pub impl Policy for Tinylfu with fn admit(
  self : Tinylfu,
  id : Int64,
  weight : Int64,
  hash : Int32,
) -> Array[Int64] {
  ignore(self.id_hash.set(id, hash))
  self.sketch.record(hash)
  match self.climber {
    Some(c) => {
      c.record_miss()
      self.maybe_climb()
    }
    None => ()
  }
  self.window.push_back(id, weight)
  self.evict()
}

///|
pub impl Policy for Tinylfu with fn forget(self : Tinylfu, id : Int64) -> Unit {
  ignore(self.id_hash.remove(id))
  if self.window.contains(id) {
    ignore(self.window.remove(id))
  } else if self.probation.contains(id) {
    ignore(self.probation.remove(id))
  } else if self.protected_list.contains(id) {
    ignore(self.protected_list.remove(id))
  }
}

///|
pub impl Policy for Tinylfu with fn size(self : Tinylfu) -> Int32 {
  self.window.length() + self.probation.length() + self.protected_list.length()
}

///|
pub extend Tinylfu with Policy::{admit, hit, forget, size}

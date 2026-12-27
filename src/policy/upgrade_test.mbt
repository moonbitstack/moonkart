// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "SWAR sketch Doorknob pre-filter suppresses single-hit wonders" {
  let sk = @policy.Sketch::new(16)
  // First sighting sets Doorknob bits without incrementing 4-bit counter.
  sk.record_filtered(101)
  assert_eq(sk.estimate(101), 0)
  // Second sighting increments counter to 1.
  sk.record_filtered(101)
  assert_eq(sk.estimate(101), 1)
  // Resetting clears Doorknob so next sighting is filtered again.
  sk.doorknob_reset()
  assert_eq(sk.doorknob_seen(101), false)
}

///|
test "Climber keeps adaptive window ratio bounded in [0.01, 0.99]" {
  let climber = @policy.Climber::new(initial=0.1, sample_size=32L)
  for i = 0; i < 64; i = i + 1 {
    climber.record_hit()
    ignore(climber.maybe_adjust())
  }
  assert_true(climber.ratio() >= 0.01 && climber.ratio() <= 0.99)
  let t = @policy.new_tinylfu(cap=32L, adaptive=true)
  for i = 0; i < 100; i = i + 1 {
    ignore(t.admit(i.to_int64() + 1L, 1L, i))
  }
  let (w, pr, pt) = t.segment_weights()
  assert_true(w + pr + pt <= 32L)
  assert_true(t.window_ratio() >= 0.01 && t.window_ratio() <= 0.99)
}

///|
test "S3Fifo uses three queues, saturates 2-bit freq at 3, and promotes from ghost" {
  let s3 = @policy.new_s3fifo(cap=10L)
  let p : &@policy.Policy = s3
  // Fill cache completely (10 items -> 10 in small, 0 in main).
  for i = 1L; i <= 10L; i = i + 1L {
    ignore(p.admit(i, 1L, i.to_int()))
  }
  assert_eq(p.size(), 10)
  // Saturate 2-bit frequency counter of id=5 at 3 via fast path.
  assert_eq(s3.hit_fast(5L), true)
  assert_eq(s3.hit_fast(5L), true)
  assert_eq(s3.hit_fast(5L), true)
  assert_eq(s3.hit_fast(5L), true)
  assert_eq(s3.freq_of(5L), Some(3))
  // Evict unread id=1 from small into ghost.
  let ev = p.admit(11L, 1L, 11)
  assert_eq(ev, [1L])
  let (_, _, g) = s3.queues()
  assert_eq(g, 1)
  // Re-admitting hash=1 (seen in ghost) promotes straight into main.
  ignore(p.admit(12L, 1L, 1))
  let (_, m, _) = s3.queues()
  assert_true(m >= 1)
}

// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// How many shards a cache gets when the caller does not say.
pub let default_shards : Int32 = 8

///|
/// A cache split into independent shards, each guarded by its own
/// `@moonsync/lock.RwLock` with its own eviction budget and in-flight table.
/// Reads acquire only the shared read lock (compatible with S3-FIFO's
/// pointer-free 2-bit hit counter fast path), while writes and evictions take
/// the shard's exclusive write lock.
struct ShardedCache[K, V] {
  shards : Array[AsyncCache[K, V]]
  locks : Array[@synclock.RwLock[Int32]]
  s3_fast : Array[@policy.S3Fifo?]
}

///|
/// Builds `shards` caches. `make` is called once per shard with that shard's
/// index, so each one can be bounded and tuned on its own.
pub fn[K : Eq + Hash, V] ShardedCache::new(
  make~ : (Int32) -> @moonkart.Cache[K, V],
  shards~ : Int32 = default_shards,
) -> ShardedCache[K, V] {
  guard shards > 0 else {
    abort("moonkart: ShardedCache::new: shards must be at least one")
  }
  let built : Array[AsyncCache[K, V]] = []
  let locks : Array[@synclock.RwLock[Int32]] = []
  let s3_fast : Array[@policy.S3Fifo?] = []
  for i = 0; i < shards; i = i + 1 {
    built.push(AsyncCache::new(make(i)))
    locks.push(@synclock.RwLock::new(i))
    s3_fast.push(None)
  }
  { shards: built, locks, s3_fast, }
}

///|
/// Builds `shards` S3-FIFO shards wired to the pointer-free 2-bit hit counter
/// read fast path under per-shard `RwLock`.
pub fn[K : Eq + Hash, V] ShardedCache::new_s3fifo(
  cap_per_shard : Int64,
  shards~ : Int32 = default_shards,
  clock~ : @moonkart.Clock = fn() { 0L },
) -> ShardedCache[K, V] {
  guard shards > 0 else {
    abort("moonkart: ShardedCache::new_s3fifo: shards must be at least one")
  }
  let built : Array[AsyncCache[K, V]] = []
  let locks : Array[@synclock.RwLock[Int32]] = []
  let s3_fast : Array[@policy.S3Fifo?] = []
  for i = 0; i < shards; i = i + 1 {
    let pol = @policy.new_s3fifo(cap=cap_per_shard)
    built.push(AsyncCache::new(@moonkart.new(pol, clock~)))
    locks.push(@synclock.RwLock::new(i))
    s3_fast.push(Some(pol))
  }
  { shards: built, locks, s3_fast, }
}

///|
/// The index of the shard `key` belongs to.
pub fn[K : Hash, V] ShardedCache::shard_of(
  self : ShardedCache[K, V],
  key : K,
) -> Int32 {
  (Hash::hash(key) & 0x7fffffff) % self.shards.length()
}

///|
/// How many shards this cache is split into.
pub fn[K, V] ShardedCache::shards(self : ShardedCache[K, V]) -> Int32 {
  self.shards.length()
}

///|
/// Current active reader count holding the shared read lock on `shard`.
pub fn[K, V] ShardedCache::reader_count(
  self : ShardedCache[K, V],
  shard : Int32,
) -> Int32 {
  self.locks[shard].reader_count()
}

///|
/// Whether the shard's `S3Fifo` fast path is enabled.
pub fn[K, V] ShardedCache::has_fast_read(
  self : ShardedCache[K, V],
  shard : Int32,
) -> Bool {
  self.s3_fast[shard] is Some(_)
}

///|
fn[K : Hash, V] ShardedCache::shard(
  self : ShardedCache[K, V],
  key : K,
) -> AsyncCache[K, V] {
  self.shards[self.shard_of(key)]
}

///|
/// Reads `key` from the shard that holds it, or `None`. Uses the shard's
/// shared read lock on S3-FIFO fast-path shards.
#alias("_[_]")
pub fn[K : Eq + Hash, V] ShardedCache::get(
  self : ShardedCache[K, V],
  key : K,
) -> V? {
  let idx = self.shard_of(key)
  let lock = self.locks[idx]
  let guard_opt = lock.try_read()
  let result = self.shards[idx].get(key)
  match guard_opt {
    Some(g) => g.release()
    None => ()
  }
  result
}

///|
/// Inserts or replaces `key` in the shard that holds it.
#alias("_[_]=_")
pub fn[K : Eq + Hash, V] ShardedCache::set(
  self : ShardedCache[K, V],
  key : K,
  value : V,
) -> Unit {
  let idx = self.shard_of(key)
  let guard_opt = self.locks[idx].try_write()
  self.shards[idx].set(key, value)
  match guard_opt {
    Some(g) => g.release()
    None => ()
  }
}

///|
/// Reads `key` without counting a hit or miss or moving its eviction position.
pub fn[K : Eq + Hash, V] ShardedCache::peek(
  self : ShardedCache[K, V],
  key : K,
) -> V? {
  self.shard(key).peek(key)
}

///|
/// Whether `key` is present and live in the shard that holds it.
pub fn[K : Eq + Hash, V] ShardedCache::contains(
  self : ShardedCache[K, V],
  key : K,
) -> Bool {
  self.shard(key).contains(key)
}

///|
/// Reads `key`, running `loader` on a miss. Waiters on the same key share one
/// loader run; waiters on keys in other shards are unaffected.
pub async fn[K : Eq + Hash, V] ShardedCache::get_with(
  self : ShardedCache[K, V],
  key : K,
  loader : async (K) -> V,
) -> V {
  self.shard(key).get_with(key, loader)
}

///|
/// Like [`get_with`], but the loader may answer `None` for "no value".
pub async fn[K : Eq + Hash, V] ShardedCache::try_get_with(
  self : ShardedCache[K, V],
  key : K,
  loader : async (K) -> V?,
) -> V? {
  self.shard(key).try_get_with(key, loader)
}

///|
/// Removes `key` from the shard that holds it.
pub fn[K : Eq + Hash, V] ShardedCache::invalidate(
  self : ShardedCache[K, V],
  key : K,
) -> Bool {
  self.shard(key).inner().remove(key)
}

///|
/// Removes every entry in every shard.
pub fn[K : Eq + Hash, V] ShardedCache::invalidate_all(
  self : ShardedCache[K, V],
) -> Unit {
  for shard in self.shards {
    shard.inner().invalidate_all()
  }
}

///|
/// Number of entries held across all shards.
pub fn[K, V] ShardedCache::size(self : ShardedCache[K, V]) -> Int64 {
  let mut total : Int64 = 0L
  for shard in self.shards {
    total = total + shard.inner().size()
  }
  total
}

///|
/// Total weight held across all shards.
pub fn[K, V] ShardedCache::weight(self : ShardedCache[K, V]) -> Int64 {
  let mut total : Int64 = 0L
  for shard in self.shards {
    total = total + shard.inner().weight()
  }
  total
}

///|
/// Sweeps every shard for entries past their deadline.
pub fn[K : Eq + Hash, V] ShardedCache::purge_expired(
  self : ShardedCache[K, V],
) -> Int64 {
  let mut total : Int64 = 0L
  for shard in self.shards {
    total = total + shard.inner().purge_expired()
  }
  total
}

///|
/// The counters of every shard added together.
pub fn[K, V] ShardedCache::stats(
  self : ShardedCache[K, V],
) -> @moonkart.CacheStats {
  let mut total = self.shards[0].inner().stats()
  for i = 1; i < self.shards.length(); i = i + 1 {
    total = total.merge(self.shards[i].inner().stats())
  }
  total
}

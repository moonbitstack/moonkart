// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// A native, asynchronous two-tier cache over a CRC-32C framed append log.
//
// Wire format (little-endian):
//   frame : crc32c:u32 | body
//   put   : 0x01 | klen:i32 | key | vlen:i32 | value
//   del   : 0x02 | klen:i32 | key
//
// A truncated tail or corrupted mid-log bit flip stops replay cleanly at the
// last checksum-verified record.

///|
pub using @tier {type Stats}

///|
/// A cache backed by both memory and a CRC-32C framed append-only file.
pub struct DiskCache[K, V] {
  cache : @moonkart.Cache[K, V]
  path : String
  encode_key : (K) -> Bytes
  decode_key : (Bytes) -> K?
  encode_value : (V) -> Bytes
  decode_value : (Bytes) -> V?
  write_lock : @synclock.RwLock[Unit]
  priv closed : @ref.Ref[Bool]
  priv end_offset : @ref.Ref[Int64]
  priv tier : @tier.Tier[K]
}

///|
/// Opens `path` and rebuilds the memory cache from verified log frames.
pub async fn[K : Eq + Hash, V] DiskCache::open(
  cache : @moonkart.Cache[K, V],
  path : StringView,
  encode_key : (K) -> Bytes,
  decode_key : (Bytes) -> K?,
  encode_value : (V) -> Bytes,
  decode_value : (Bytes) -> V?,
  max_bytes? : Int64,
  admission~ : @policy.Admission = ByValue,
) -> DiskCache[K, V] {
  let budget = max_bytes.unwrap_or(0L)
  let disk : DiskCache[K, V] = {
    cache,
    path: path.to_owned(),
    encode_key,
    decode_key,
    encode_value,
    decode_value,
    write_lock: @synclock.RwLock::new(()),
    closed: @ref.Ref(false),
    end_offset: @ref.Ref(0L),
    tier: @tier.Tier::new(admission, budget, fn(key) {
      @tier.hash_of_bytes(encode_key(key).exact_view())
    }),
  }
  if @fs.exists(disk.path) {
    replay(disk)
  } else {
    @fs.write_file(disk.path, empty_view())
  }
  disk.end_offset.val = @fs.file_size(disk.path)
  ignore(disk.tier.shrink())
  disk
}

///|
/// Open a disk-backed cache for `ToJson` + `@json.FromJson` keys and values.
pub async fn[
  K : Eq + Hash + ToJson + @json.FromJson,
  V : ToJson + @json.FromJson,
] DiskCache::open_json(
  cache : @moonkart.Cache[K, V],
  path : StringView,
  max_bytes? : Int64,
  admission~ : @policy.Admission = ByValue,
) -> DiskCache[K, V] {
  let encode_key = fn(k : K) -> Bytes {
    @utf8.encode(@moonjson.dumps(@json.ToJson::to_json(k)))
  }
  let decode_key = fn(b : Bytes) -> K? {
    let text = @utf8.decode(b[:]) catch { _ => return None }
    let j = @moonjson.loads(text, flavor=@moonjson.strict) catch {
      _ => return None
    }
    Some(@json.from_json(j)) catch {
      _ => None
    }
  }
  let encode_value = fn(v : V) -> Bytes {
    @utf8.encode(@moonjson.dumps(@json.ToJson::to_json(v)))
  }
  let decode_value = fn(b : Bytes) -> V? {
    let text = @utf8.decode(b[:]) catch { _ => return None }
    let j = @moonjson.loads(text, flavor=@moonjson.strict) catch {
      _ => return None
    }
    Some(@json.from_json(j)) catch {
      _ => None
    }
  }
  DiskCache::open(
    cache,
    path,
    encode_key,
    decode_key,
    encode_value,
    decode_value,
    max_bytes?,
    admission~,
  )
}

///|
/// The path this cache persists to.
pub fn[K, V] DiskCache::path(self : DiskCache[K, V]) -> String {
  self.path
}

///|
/// The in-memory cache underneath.
pub fn[K, V] DiskCache::cache(self : DiskCache[K, V]) -> @moonkart.Cache[K, V] {
  self.cache
}

///|
/// The byte budget for live framed records in the log.
pub fn[K, V] DiskCache::budget(self : DiskCache[K, V]) -> Int64 {
  self.tier.budget()
}

///|
/// Snapshot of second-tier counters.
pub fn[K, V] DiskCache::stats(self : DiskCache[K, V]) -> Stats {
  self.tier.stats()
}

///|
/// Whether `close_async` has been called on this handle.
pub fn[K, V] DiskCache::is_closed(self : DiskCache[K, V]) -> Bool {
  self.closed.val
}

///|
/// Reads `key`. Memory answers first; a miss reads and CRC-verifies the frame
/// from the file and promotes it back into memory.
pub async fn[K : Eq + Hash, V] DiskCache::get(
  self : DiskCache[K, V],
  key : K,
) -> V? {
  match self.cache.get(key) {
    Some(v) => Some(v)
    None =>
      match self.tier.record_of(key) {
        None => None
        Some(record) => {
          if record.len < 5 {
            return None
          }
          let file = @fs.open(self.path, mode=ReadOnly)
          let raw = file.read_exactly_at(record.len, position=record.slot)
          file.close()
          let view = raw.exact_view()
          let stored_crc = read_u32_le(view, 0)
          let body = view.exact_view(start=4, end=record.len)
          if @tier.crc32c(body) != stored_crc {
            return None
          }
          match @tier.decode_record(body, self.decode_key, self.decode_value) {
            None => None
            Some((found, value)) => {
              self.cache.set(found, value)
              self.tier.promote(found)
              Some(value)
            }
          }
        }
      }
  }
}

///|
/// Whether `key` is present in memory or in the file index.
pub fn[K : Eq + Hash, V] DiskCache::contains(
  self : DiskCache[K, V],
  key : K,
) -> Bool {
  self.cache.contains(key) || self.tier.contains(key)
}

///|
/// Number of entries in memory.
pub fn[K, V] DiskCache::size(self : DiskCache[K, V]) -> Int64 {
  self.cache.size()
}

///|
/// Writes `key` to memory and appends a CRC-32C framed record to the file.
pub async fn[K : Eq + Hash, V] DiskCache::set(
  self : DiskCache[K, V],
  key : K,
  value : V,
) -> Unit {
  self.cache.set(key, value)
  let record = @tier.encode_record(
    self.encode_key,
    self.encode_value,
    key,
    value,
  )
  let frame = wrap_crc(record)
  let len = frame.length()
  let budget = self.tier.budget()
  if budget > 0L && len.to_int64() > budget {
    self.tier.note_refused()
    return
  }
  ignore(
    self.write_lock.with_write_async(async fn(_) {
      let offset = self.append(frame.exact_view())
      for victim in self.tier.admit(key, offset, len) {
        let del = wrap_crc(@tier.encode_delete(self.encode_key, victim))
        ignore(self.append(del.exact_view()))
      }
      ((), ())
    }),
  )
}

///|
/// Removes `key` from memory and appends a CRC-32C framed delete record.
pub async fn[K : Eq + Hash, V] DiskCache::remove(
  self : DiskCache[K, V],
  key : K,
) -> Bool {
  let in_memory = self.cache.remove(key)
  match self.tier.discharge(key) {
    None => in_memory
    Some(_) => {
      ignore(
        self.write_lock.with_write_async(async fn(_) {
          let del = wrap_crc(@tier.encode_delete(self.encode_key, key))
          ignore(self.append(del.exact_view()))
          ((), ())
        }),
      )
      true
    }
  }
}

///|
/// Rewrites the file with only live CRC-32C verified records.
pub async fn[K : Eq + Hash, V] DiskCache::compact(
  self : DiskCache[K, V],
) -> Unit {
  ignore(
    self.write_lock.with_write_async(async fn(_) {
      let data = @fs.read_file(self.path).binary()
      let view = data.exact_view()
      let out = @buffer.Buffer()
      for key in self.tier.keys() {
        match self.tier.record_of(key) {
          None => ()
          Some(record) => {
            let start = record.slot.to_int()
            let frame = view.exact_view(start~, end=start + record.len)
            self.tier.restore(key, out.length().to_int64(), record.len)
            out.write_bytesview(frame)
          }
        }
      }
      let total = out.to_bytes()
      @fs.write_file(self.path, total.exact_view())
      self.end_offset.val = total.length().to_int64()
      ((), ())
    }),
  )
}

///|
pub impl[K, V] @moonsync.AsyncClosable for DiskCache[K, V] with fn close_async(
  self : DiskCache[K, V],
) -> Unit {
  ignore(
    self.write_lock.with_write(fn(_) {
      self.closed.val = true
      ((), ())
    }),
  )
}

///|
async fn[K, V] DiskCache::append(
  self : DiskCache[K, V],
  frame : BytesView,
) -> Int64 {
  let offset = self.end_offset.val
  @fs.write_file(self.path, frame, create_mode=OpenOrCreate, append=true)
  self.end_offset.val = offset + frame.length().to_int64()
  offset
}

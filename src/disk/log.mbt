// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn wrap_crc(body : Bytes) -> Bytes {
  let crc = @tier.crc32c(body.exact_view())
  let buf = @buffer.Buffer(capacity=4 + body.length())
  @fixed.write_i32(buf, crc.reinterpret_as_int(), order=@fixed.Little)
  buf.write_bytesview(body.exact_view())
  buf.to_bytes()
}

///|
fn empty_view() -> BytesView {
  @buffer.Buffer().to_bytes().exact_view()
}

///|
fn read_i32_le(view : BytesView, off : Int32) -> Int32 {
  @fixed.read_i32(view, at=off, order=@fixed.Little).unwrap_or(0)
}

///|
fn read_u32_le(view : BytesView, off : Int32) -> UInt32 {
  read_i32_le(view, off).reinterpret_as_uint()
}

///|
async fn[K : Eq + Hash, V] replay(disk : DiskCache[K, V]) -> Unit {
  let data = @fs.read_file(disk.path).binary()
  let view = data.exact_view()
  let total = view.length()
  let mut off : Int32 = 0
  while off < total {
    let start = off
    if off + 5 > total {
      break
    }
    let expected_crc = read_u32_le(view, off)
    let body_start = off + 4
    let op = view.at(body_start).to_int()
    off = body_start + 1
    if op == 1 {
      if off + 4 > total {
        break
      }
      let klen = read_i32_le(view, off)
      off = off + 4
      if klen < 0 || off + klen > total {
        break
      }
      let kb = view.exact_view(start=off, end=off + klen).to_owned()
      off = off + klen
      if off + 4 > total {
        break
      }
      let vlen = read_i32_le(view, off)
      off = off + 4
      if vlen < 0 || off + vlen > total {
        break
      }
      let vb = view.exact_view(start=off, end=off + vlen).to_owned()
      off = off + vlen
      let body = view.exact_view(start=body_start, end=off)
      if @tier.crc32c(body) != expected_crc {
        break
      }
      match (disk.decode_key)(kb) {
        Some(k) =>
          match (disk.decode_value)(vb) {
            Some(v) => {
              disk.tier.restore(k, start.to_int64(), off - start)
              disk.cache.set(k, v)
            }
            None => ()
          }
        None => ()
      }
    } else if op == 2 {
      if off + 4 > total {
        break
      }
      let klen = read_i32_le(view, off)
      off = off + 4
      if klen < 0 || off + klen > total {
        break
      }
      let kb = view.exact_view(start=off, end=off + klen).to_owned()
      off = off + klen
      let body = view.exact_view(start=body_start, end=off)
      if @tier.crc32c(body) != expected_crc {
        break
      }
      match (disk.decode_key)(kb) {
        Some(k) => {
          ignore(disk.tier.discharge(k))
          ignore(disk.cache.remove(k))
        }
        None => ()
      }
    } else {
      break
    }
  }
}

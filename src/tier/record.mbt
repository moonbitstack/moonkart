// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// One record's bytes, shared by both second tiers so a record written by one has
// the shape the other reads:
//
//   tag:u8 | klen:i32 | key | vlen:i32 | value
//
// Little-endian, and the tag is there because a file that only appends needs a
// second record kind (a delete) in the same stream.

///|
/// Encodes one record. The key and value codecs are the caller's, so the bytes
/// are the same whatever the medium is.
pub fn[K, V] encode_record(
  encode_key : (K) -> Bytes,
  encode_value : (V) -> Bytes,
  key : K,
  value : V,
) -> Bytes {
  let buf = @buffer.Buffer()
  let kb = encode_key(key)
  let vb = encode_value(value)
  buf.write_byte(record_put)
  @fixed.write_i32(buf, kb.length(), order=@fixed.Little)
  buf.write_bytesview(kb.exact_view())
  @fixed.write_i32(buf, vb.length(), order=@fixed.Little)
  buf.write_bytesview(vb.exact_view())
  buf.to_bytes()
}

///|
/// Decodes one record. `None` means the bytes are not a record, or a codec
/// refused its half of it.
pub fn[K, V] decode_record(
  view : BytesView,
  decode_key : (Bytes) -> K?,
  decode_value : (Bytes) -> V?,
) -> (K, V)? {
  let total = view.length()
  if total < 5 || view.at(0).to_int() != 1 {
    return None
  }
  let klen = match @fixed.read_i32(view, at=1, order=@fixed.Little) {
    Some(n) => n
    None => return None
  }
  if klen < 0 || 5 + klen > total {
    return None
  }
  let vstart = 5 + klen
  if vstart + 4 > total {
    return None
  }
  let vlen = match @fixed.read_i32(view, at=vstart, order=@fixed.Little) {
    Some(n) => n
    None => return None
  }
  if vlen < 0 || vstart + 4 + vlen > total {
    return None
  }
  let key_bytes = view.exact_view(start=5, end=5 + klen).to_owned()
  let value_bytes = view
    .exact_view(start=vstart + 4, end=vstart + 4 + vlen)
    .to_owned()
  match decode_key(key_bytes) {
    Some(key) =>
      match decode_value(value_bytes) {
        Some(value) => Some((key, value))
        None => None
      }
    None => None
  }
}

///|
/// The tag of a record that carries a key and a value.
pub let record_put : Byte = b'\x01'

///|
/// The tag of a record that carries a key alone: the file tier's delete.
pub let record_del : Byte = b'\x02'

///|
/// Encodes a delete record: the file tier's way of marking a record dead without
/// rewriting the file.
pub fn[K] encode_delete(encode_key : (K) -> Bytes, key : K) -> Bytes {
  let buf = @buffer.Buffer()
  let kb = encode_key(key)
  buf.write_byte(record_del)
  @fixed.write_i32(buf, kb.length(), order=@fixed.Little)
  buf.write_bytesview(kb.exact_view())
  buf.to_bytes()
}

///|
/// Computes the Castagnoli CRC-32C checksum over `view` (polynomial `0x82F63B78`).
pub fn crc32c(view : BytesView) -> UInt32 {
  let mut crc : UInt32 = 0xffffffffU
  for i = 0; i < view.length(); i = i + 1 {
    crc = crc ^ view.at(i).to_uint()
    for b = 0; b < 8; b = b + 1 {
      let mask = if (crc & 1U) != 0U { 0x82f63b78U } else { 0U }
      crc = (crc >> 1) ^ mask
    }
  }
  crc ^ 0xffffffffU
}

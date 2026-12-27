// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Lightweight self-contained hex (base16) and base64 codecs so `storage`
// keeps L2 -> L1/L2 boundaries clean without importing L3 `moonbase`.

///|
let hex_chars : String = "0123456789abcdef"

///|
let b64_chars : String = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

///|
fn encode_hex(view : BytesView) -> String {
  let sb = StringBuilder(capacity=view.length() * 2)
  for i = 0; i < view.length(); i = i + 1 {
    let b = view.at(i).to_int()
    sb.write_char(hex_chars[(b >> 4) & 0xf].to_int().unsafe_to_char())
    sb.write_char(hex_chars[b & 0xf].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn hex_val(c : Int32) -> Int32 {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 87
  } else if c >= 65 && c <= 70 {
    c - 55
  } else {
    -1
  }
}

///|
fn decode_hex(text : StringView) -> Bytes? {
  let n = text.length()
  if n % 2 != 0 {
    return None
  }
  let buf = @buffer.Buffer(capacity=n / 2)
  for i = 0; i < n; i = i + 2 {
    let hi = hex_val(text[i].to_int())
    let lo = hex_val(text[i + 1].to_int())
    if hi < 0 || lo < 0 {
      return None
    }
    buf.write_byte(((hi << 4) | lo).to_byte())
  }
  Some(buf.to_bytes())
}

///|
fn encode_base64(view : BytesView) -> String {
  let n = view.length()
  let sb = StringBuilder(capacity=(n + 2) / 3 * 4)
  let mut i = 0
  while i < n {
    let b0 = view.at(i).to_int()
    let has1 = i + 1 < n
    let has2 = i + 2 < n
    let b1 = if has1 { view.at(i + 1).to_int() } else { 0 }
    let b2 = if has2 { view.at(i + 2).to_int() } else { 0 }
    let t = (b0 << 16) | (b1 << 8) | b2
    sb.write_char(b64_chars[(t >> 18) & 63].to_int().unsafe_to_char())
    sb.write_char(b64_chars[(t >> 12) & 63].to_int().unsafe_to_char())
    if has1 {
      sb.write_char(b64_chars[(t >> 6) & 63].to_int().unsafe_to_char())
    } else {
      sb.write_char('=')
    }
    if has2 {
      sb.write_char(b64_chars[t & 63].to_int().unsafe_to_char())
    } else {
      sb.write_char('=')
    }
    i = i + 3
  }
  sb.to_string()
}

///|
fn b64_val(c : Int32) -> Int32 {
  if c >= 65 && c <= 90 {
    c - 65
  } else if c >= 97 && c <= 122 {
    c - 71
  } else if c >= 48 && c <= 57 {
    c + 4
  } else if c == 43 {
    62
  } else if c == 47 {
    63
  } else {
    -1
  }
}

///|
fn decode_base64(text : StringView) -> Bytes? {
  let n = text.length()
  if n % 4 != 0 {
    return None
  }
  let buf = @buffer.Buffer(capacity=n / 4 * 3)
  let mut i = 0
  while i < n {
    let c0 = text[i].to_int()
    let c1 = text[i + 1].to_int()
    let c2 = text[i + 2].to_int()
    let c3 = text[i + 3].to_int()
    let v0 = b64_val(c0)
    let v1 = b64_val(c1)
    if v0 < 0 || v1 < 0 {
      return None
    }
    buf.write_byte(((v0 << 2) | (v1 >> 4)).to_byte())
    if c2 != 61 {
      let v2 = b64_val(c2)
      if v2 < 0 {
        return None
      }
      buf.write_byte((((v1 & 15) << 4) | (v2 >> 2)).to_byte())
      if c3 != 61 {
        let v3 = b64_val(c3)
        if v3 < 0 {
          return None
        }
        buf.write_byte((((v2 & 3) << 6) | v3).to_byte())
      }
    }
    i = i + 4
  }
  Some(buf.to_bytes())
}

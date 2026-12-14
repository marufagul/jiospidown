// codec.hpp — G.711 PCMU/PCMA lookup tables, 8 kHz <-> 16 kHz resampler, and RFC 4733 DTMF.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <vector>

namespace jvc {

constexpr uint8_t PT_PCMU = 0;
constexpr uint8_t PT_PCMA = 8;
constexpr uint8_t PT_DTMF = 101;

inline uint8_t linear_to_ulaw(int16_t pcm) {
  int mask = (pcm < 0) ? 0x7F : 0xFF;
  int s = (pcm < 0) ? -pcm : pcm;
  if (s > 32635) s = 32635;
  s += 0x84;
  int exp = 7;
  for (int exp_mask = 0x4000; (s & exp_mask) == 0 && exp > 0; --exp, exp_mask >>= 1) {}
  int mant = (s >> (exp + 3)) & 0x0F;
  return uint8_t((~((exp << 4) | mant)) & mask);
}

inline int16_t ulaw_to_linear(uint8_t u) {
  u = uint8_t(~u);
  int sign = (u & 0x80) ? -1 : 1;
  int exp = (u >> 4) & 0x07;
  int mant = u & 0x0F;
  int val = ((mant << 3) + 0x84) << exp;
  val -= 0x84;
  return int16_t(sign * val);
}

inline uint8_t linear_to_alaw(int16_t pcm) {
  int mask = (pcm >= 0) ? 0xD5 : 0x55;
  int s = (pcm >= 0) ? pcm : (-pcm - 1);
  if (s > 32767) s = 32767;
  int seg = 0;
  if (s >= 256) {
    seg = 1;
    int v = s >> 4;
    for (int t = 0x20; v >= t && seg < 7; ++seg, t <<= 1) {}
  }
  uint8_t aval = uint8_t(seg << 4);
  if (seg < 2) aval |= uint8_t((s >> 4) & 0x0F);
  else         aval |= uint8_t((s >> (seg + 3)) & 0x0F);
  return uint8_t(aval ^ mask);
}

inline int16_t alaw_to_linear(uint8_t a) {
  a ^= 0x55;
  int t = (a & 0x0F) << 4;
  int seg = (a & 0x70) >> 4;
  switch (seg) {
    case 0: t += 8; break;
    case 1: t += 0x108; break;
    default: t += 0x108; t <<= (seg - 1); break;
  }
  return int16_t((a & 0x80) ? t : -t);
}

inline const std::array<int16_t, 256>& ulaw_dec_table() {
  static const auto tbl = [] {
    std::array<int16_t, 256> t{};
    for (int i = 0; i < 256; ++i) t[i] = ulaw_to_linear(uint8_t(i));
    return t;
  }();
  return tbl;
}

inline const std::array<int16_t, 256>& alaw_dec_table() {
  static const auto tbl = [] {
    std::array<int16_t, 256> t{};
    for (int i = 0; i < 256; ++i) t[i] = alaw_to_linear(uint8_t(i));
    return t;
  }();
  return tbl;
}

// Decimate 16 kHz PCM16 (n16 samples) -> 8 kHz (n16/2 samples) with 3-tap lowpass [0.25, 0.5, 0.25]
inline void resample_16k_to_8k(const int16_t* in16, size_t n16, int16_t* out8) {
  size_t n8 = n16 / 2;
  for (size_t i = 0; i < n8; ++i) {
    size_t idx = i * 2;
    int32_t prev = (idx > 0) ? in16[idx - 1] : in16[0];
    int32_t cur  = in16[idx];
    int32_t nxt  = (idx + 1 < n16) ? in16[idx + 1] : cur;
    out8[i] = int16_t((prev + 2 * cur + nxt) >> 2);
  }
}

// Upsample 8 kHz PCM16 -> 16 kHz PCM16 (2*n8 samples) via linear interpolation
inline void resample_8k_to_16k(const int16_t* in8, size_t n8, int16_t* out16, int16_t& prev_s) {
  for (size_t i = 0; i < n8; ++i) {
    int32_t cur = in8[i];
    out16[i * 2]     = int16_t((int32_t(prev_s) + cur) >> 1);
    out16[i * 2 + 1] = int16_t(cur);
    prev_s = int16_t(cur);
  }
}

inline void pcm16k_to_g711(const int16_t* pcm16k, size_t n16, uint8_t pt, uint8_t* rtp_out) {
  size_t n8 = n16 / 2;
  for (size_t i = 0; i < n8; ++i) {
    size_t idx = i * 2;
    int32_t prev = (idx > 0) ? pcm16k[idx - 1] : pcm16k[0];
    int32_t cur  = pcm16k[idx];
    int32_t nxt  = (idx + 1 < n16) ? pcm16k[idx + 1] : cur;
    int16_t s = int16_t((prev + 2 * cur + nxt) >> 2);
    rtp_out[i] = (pt == PT_PCMA) ? linear_to_alaw(s) : linear_to_ulaw(s);
  }
}

inline void g711_to_pcm16k(const uint8_t* rtp_in, size_t n8, uint8_t pt, int16_t* pcm16k, int16_t& prev_s) {
  const auto& tbl = (pt == PT_PCMA) ? alaw_dec_table() : ulaw_dec_table();
  for (size_t i = 0; i < n8; ++i) {
    int32_t cur = tbl[rtp_in[i]];
    pcm16k[i * 2]     = int16_t((int32_t(prev_s) + cur) >> 1);
    pcm16k[i * 2 + 1] = int16_t(cur);
    prev_s = int16_t(cur);
  }
}

// Convert between PCMU and PCMA in place / out buffer when bridging SIP <-> SIP with differing codecs
inline void g711_transcode(const uint8_t* in, size_t n, uint8_t from_pt, uint8_t to_pt, uint8_t* out) {
  if (from_pt == to_pt) { std::memcpy(out, in, n); return; }
  const auto& dec = (from_pt == PT_PCMA) ? alaw_dec_table() : ulaw_dec_table();
  if (to_pt == PT_PCMA) {
    for (size_t i = 0; i < n; ++i) out[i] = linear_to_alaw(dec[in[i]]);
  } else {
    for (size_t i = 0; i < n; ++i) out[i] = linear_to_ulaw(dec[in[i]]);
  }
}

inline int dtmf_event_code(char digit) {
  if (digit >= '0' && digit <= '9') return digit - '0';
  if (digit == '*') return 10;
  if (digit == '#') return 11;
  if (digit >= 'A' && digit <= 'D') return 12 + (digit - 'A');
  if (digit >= 'a' && digit <= 'd') return 12 + (digit - 'a');
  return -1;
}

inline char dtmf_code_char(int code) {
  if (code >= 0 && code <= 9) return char('0' + code);
  if (code == 10) return '*';
  if (code == 11) return '#';
  if (code >= 12 && code <= 15) return char('A' + (code - 12));
  return 0;
}

} // namespace jvc

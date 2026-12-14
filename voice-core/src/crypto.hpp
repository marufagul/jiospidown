// crypto.hpp — MD5 (SIP Digest), SHA-1 & Base64 (RFC 6455 WebSocket), and random hex tokens.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <string>
#include <unistd.h>
#include <vector>

namespace jvc {

constexpr const char* VOICE_CORE_VERSION = "1.0.0";
constexpr const char* VOICE_CORE_ORIGIN = "marufagul/jiospidown";
constexpr const char* VOICE_CORE_UA = "JioSpidown-Voice/1.0 (marufagul)";

inline std::string to_hex(const uint8_t* p, size_t n) {
  static constexpr char h[] = "0123456789abcdef";
  std::string out;
  out.reserve(n * 2);
  for (size_t i = 0; i < n; ++i) {
    out.push_back(h[(p[i] >> 4) & 0xf]);
    out.push_back(h[p[i] & 0xf]);
  }
  return out;
}

inline bool const_time_eq(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) return false;
  uint8_t diff = 0;
  for (size_t i = 0; i < a.size(); ++i) diff |= uint8_t(a[i]) ^ uint8_t(b[i]);
  return diff == 0;
}

inline std::string random_hex(size_t num_bytes) {
  std::vector<uint8_t> buf(num_bytes, 0);
  int fd = ::open("/dev/urandom", O_RDONLY);
  bool ok = false;
  if (fd >= 0) {
    ssize_t r = ::read(fd, buf.data(), buf.size());
    ::close(fd);
    ok = (r == ssize_t(buf.size()));
  }
  if (!ok) {
    uint64_t s = uint64_t(::getpid()) * 0x9e3779b97f4a7c15ULL ^ uint64_t(::time(nullptr));
    for (size_t i = 0; i < buf.size(); ++i) {
      s ^= s >> 12; s ^= s << 25; s ^= s >> 27;
      buf[i] = uint8_t((s * 0x2545F4914F6CDD1DULL) >> 56);
    }
  }
  return to_hex(buf.data(), buf.size());
}

inline std::string base64_encode(const uint8_t* data, size_t len) {
  static constexpr char T[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((len + 2) / 3) * 4);
  for (size_t i = 0; i < len; i += 3) {
    uint32_t v = uint32_t(data[i]) << 16;
    if (i + 1 < len) v |= uint32_t(data[i + 1]) << 8;
    if (i + 2 < len) v |= uint32_t(data[i + 2]);
    out.push_back(T[(v >> 18) & 63]);
    out.push_back(T[(v >> 12) & 63]);
    out.push_back(i + 1 < len ? T[(v >> 6) & 63] : '=');
    out.push_back(i + 2 < len ? T[v & 63] : '=');
  }
  return out;
}

// RFC 1321 MD5
inline std::array<uint8_t, 16> md5_raw(const std::string& input) {
  static constexpr uint32_t K[64] = {
    0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501,
    0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821,
    0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8,
    0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a,
    0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70,
    0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665,
    0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1,
    0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391
  };
  static constexpr uint32_t S[64] = {
    7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,
    5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
    4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,
    6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21
  };
  std::vector<uint8_t> msg(input.begin(), input.end());
  uint64_t bit_len = uint64_t(msg.size()) * 8;
  msg.push_back(0x80);
  while ((msg.size() % 64) != 56) msg.push_back(0);
  for (int i = 0; i < 8; ++i) msg.push_back(uint8_t((bit_len >> (8 * i)) & 0xff));

  uint32_t a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
  auto rotl = [](uint32_t x, uint32_t n) { return (x << n) | (x >> (32 - n)); };
  for (size_t off = 0; off < msg.size(); off += 64) {
    uint32_t M[16];
    for (int i = 0; i < 16; ++i) {
      size_t j = off + i * 4;
      M[i] = uint32_t(msg[j]) | (uint32_t(msg[j+1])<<8) | (uint32_t(msg[j+2])<<16) | (uint32_t(msg[j+3])<<24);
    }
    uint32_t A = a0, B = b0, C = c0, D = d0;
    for (uint32_t i = 0; i < 64; ++i) {
      uint32_t F, g;
      if (i < 16)      { F = (B & C) | ((~B) & D); g = i; }
      else if (i < 32) { F = (D & B) | ((~D) & C); g = (5 * i + 1) % 16; }
      else if (i < 48) { F = B ^ C ^ D;            g = (3 * i + 5) % 16; }
      else             { F = C ^ (B | (~D));       g = (7 * i) % 16; }
      F = F + A + K[i] + M[g];
      A = D; D = C; C = B; B = B + rotl(F, S[i]);
    }
    a0 += A; b0 += B; c0 += C; d0 += D;
  }
  std::array<uint8_t, 16> out{};
  uint32_t st[4] = { a0, b0, c0, d0 };
  for (int i = 0; i < 4; ++i)
    for (int b = 0; b < 4; ++b)
      out[i * 4 + b] = uint8_t((st[i] >> (8 * b)) & 0xff);
  return out;
}

inline std::string md5_hex(const std::string& s) {
  auto d = md5_raw(s);
  return to_hex(d.data(), d.size());
}

// FIPS 180-4 SHA-1 (used only for RFC 6455 Sec-WebSocket-Accept handshake)
inline std::array<uint8_t, 20> sha1_raw(const std::string& input) {
  std::vector<uint8_t> msg(input.begin(), input.end());
  uint64_t bit_len = uint64_t(msg.size()) * 8;
  msg.push_back(0x80);
  while ((msg.size() % 64) != 56) msg.push_back(0);
  for (int i = 7; i >= 0; --i) msg.push_back(uint8_t((bit_len >> (8 * i)) & 0xff));

  uint32_t h0 = 0x67452301, h1 = 0xEFCDAB89, h2 = 0x98BADCFE, h3 = 0x10325476, h4 = 0xC3D2E1F0;
  auto rotl = [](uint32_t x, uint32_t n) { return (x << n) | (x >> (32 - n)); };
  for (size_t off = 0; off < msg.size(); off += 64) {
    uint32_t w[80];
    for (int i = 0; i < 16; ++i) {
      size_t j = off + i * 4;
      w[i] = (uint32_t(msg[j])<<24) | (uint32_t(msg[j+1])<<16) | (uint32_t(msg[j+2])<<8) | uint32_t(msg[j+3]);
    }
    for (int i = 16; i < 80; ++i) w[i] = rotl(w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16], 1);
    uint32_t a = h0, b = h1, c = h2, d = h3, e = h4;
    for (int i = 0; i < 80; ++i) {
      uint32_t f, k;
      if (i < 20)      { f = (b & c) | ((~b) & d);           k = 0x5A827999; }
      else if (i < 40) { f = b ^ c ^ d;                      k = 0x6ED9EBA1; }
      else if (i < 60) { f = (b & c) | (b & d) | (c & d);    k = 0x8F1BBCDC; }
      else             { f = b ^ c ^ d;                      k = 0xCA62C1D6; }
      uint32_t tmp = rotl(a, 5) + f + e + k + w[i];
      e = d; d = c; c = rotl(b, 30); b = a; a = tmp;
    }
    h0 += a; h1 += b; h2 += c; h3 += d; h4 += e;
  }
  std::array<uint8_t, 20> out{};
  uint32_t h[5] = { h0, h1, h2, h3, h4 };
  for (int i = 0; i < 5; ++i)
    for (int b = 0; b < 4; ++b)
      out[i * 4 + b] = uint8_t((h[i] >> ((3 - b) * 8)) & 0xff);
  return out;
}

inline std::string ws_accept_key(const std::string& client_key) {
  auto hash = sha1_raw(client_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
  return base64_encode(hash.data(), hash.size());
}

inline std::string sip_digest_response(const std::string& user, const std::string& realm,
                                       const std::string& pass, const std::string& method,
                                       const std::string& uri, const std::string& nonce,
                                       const std::string& qop = "", const std::string& nc = "",
                                       const std::string& cnonce = "") {
  std::string ha1 = md5_hex(user + ":" + realm + ":" + pass);
  std::string ha2 = md5_hex(method + ":" + uri);
  if (qop == "auth") return md5_hex(ha1 + ":" + nonce + ":" + nc + ":" + cnonce + ":auth:" + ha2);
  return md5_hex(ha1 + ":" + nonce + ":" + ha2);
}

} // namespace jvc

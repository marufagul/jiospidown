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

inline std::vector<uint8_t> base64_decode(const std::string& in) {
  static constexpr int8_t D[256] = {
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,62,-1,-1,-1,63,52,53,54,55,56,57,58,59,60,61,-1,-1,-1,-2,-1,-1,
    -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,-1,-1,-1,-1,-1,
    -1,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1
  };
  std::vector<uint8_t> out;
  out.reserve((in.size() * 3) / 4);
  uint32_t val = 0; int bits = 0;
  for (unsigned char c : in) {
    int8_t d = D[c];
    if (d == -1) continue;
    if (d == -2) break;
    val = (val << 6) | uint32_t(d);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push_back(uint8_t((val >> bits) & 0xff));
    }
  }
  return out;
}

inline std::array<uint8_t, 32> sha256_raw(const uint8_t* data, size_t len) {
  static constexpr uint32_t K[64] = {
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
  };
  std::vector<uint8_t> msg(data, data + len);
  uint64_t bit_len = uint64_t(len) * 8;
  msg.push_back(0x80);
  while ((msg.size() % 64) != 56) msg.push_back(0);
  for (int i = 7; i >= 0; --i) msg.push_back(uint8_t((bit_len >> (i * 8)) & 0xff));
  uint32_t H[8] = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
  auto rotr = [](uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); };
  for (size_t off = 0; off < msg.size(); off += 64) {
    uint32_t W[64];
    for (int i = 0; i < 16; ++i) {
      size_t j = off + i * 4;
      W[i] = (uint32_t(msg[j])<<24) | (uint32_t(msg[j+1])<<16) | (uint32_t(msg[j+2])<<8) | uint32_t(msg[j+3]);
    }
    for (int i = 16; i < 64; ++i) {
      uint32_t s0 = rotr(W[i-15],7) ^ rotr(W[i-15],18) ^ (W[i-15]>>3);
      uint32_t s1 = rotr(W[i-2],17) ^ rotr(W[i-2],19) ^ (W[i-2]>>10);
      W[i] = W[i-16] + s0 + W[i-7] + s1;
    }
    uint32_t a=H[0],b=H[1],c=H[2],d=H[3],e=H[4],f=H[5],g=H[6],h=H[7];
    for (int i = 0; i < 64; ++i) {
      uint32_t S1 = rotr(e,6) ^ rotr(e,11) ^ rotr(e,25);
      uint32_t ch = (e & f) ^ ((~e) & g);
      uint32_t t1 = h + S1 + ch + K[i] + W[i];
      uint32_t S0 = rotr(a,2) ^ rotr(a,13) ^ rotr(a,22);
      uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
      uint32_t t2 = S0 + maj;
      h=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }
    H[0]+=a; H[1]+=b; H[2]+=c; H[3]+=d; H[4]+=e; H[5]+=f; H[6]+=g; H[7]+=h;
  }
  std::array<uint8_t, 32> out{};
  for (int i = 0; i < 8; ++i)
    for (int b = 0; b < 4; ++b)
      out[i * 4 + b] = uint8_t((H[i] >> ((3 - b) * 8)) & 0xff);
  return out;
}

inline std::string hmac_sha256_hex(const std::string& key, const std::string& msg) {
  std::array<uint8_t, 64> kp{};
  if (key.size() > 64) {
    auto hk = sha256_raw(reinterpret_cast<const uint8_t*>(key.data()), key.size());
    std::memcpy(kp.data(), hk.data(), 32);
  } else {
    std::memcpy(kp.data(), key.data(), key.size());
  }
  std::vector<uint8_t> inner(64 + msg.size()), outer(64 + 32);
  for (int i = 0; i < 64; ++i) {
    inner[i] = uint8_t(kp[i] ^ 0x36);
    outer[i] = uint8_t(kp[i] ^ 0x5c);
  }
  if (!msg.empty()) std::memcpy(inner.data() + 64, msg.data(), msg.size());
  auto ih = sha256_raw(inner.data(), inner.size());
  std::memcpy(outer.data() + 64, ih.data(), 32);
  auto oh = sha256_raw(outer.data(), outer.size());
  return to_hex(oh.data(), oh.size());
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

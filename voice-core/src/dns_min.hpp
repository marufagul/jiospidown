// dns_min.hpp — Direct UDP A/AAAA DNS resolver (avoids glibc libnss_dns dlopen in static musl builds).
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include <arpa/inet.h>
#include <cctype>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <netinet/in.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

namespace jvc {

struct NetAddr {
  sockaddr_storage ss{};
  socklen_t len = 0;
  int family = AF_UNSPEC;

  std::string ip_str() const {
    char buf[INET6_ADDRSTRLEN]{};
    if (family == AF_INET) {
      auto* s4 = reinterpret_cast<const sockaddr_in*>(&ss);
      ::inet_ntop(AF_INET, &s4->sin_addr, buf, sizeof(buf));
    } else if (family == AF_INET6) {
      auto* s6 = reinterpret_cast<const sockaddr_in6*>(&ss);
      ::inet_ntop(AF_INET6, &s6->sin6_addr, buf, sizeof(buf));
    }
    return buf;
  }
  uint16_t port() const {
    if (family == AF_INET)  return ntohs(reinterpret_cast<const sockaddr_in*>(&ss)->sin_port);
    if (family == AF_INET6) return ntohs(reinterpret_cast<const sockaddr_in6*>(&ss)->sin6_port);
    return 0;
  }
  void set_port(uint16_t p) {
    if (family == AF_INET)  reinterpret_cast<sockaddr_in*>(&ss)->sin_port = htons(p);
    if (family == AF_INET6) reinterpret_cast<sockaddr_in6*>(&ss)->sin6_port = htons(p);
  }
  std::string uri_host() const {
    std::string ip = ip_str();
    return family == AF_INET6 ? ("[" + ip + "]") : ip;
  }
};

inline bool parse_numeric_ip(const std::string& host_raw, uint16_t port, NetAddr& out) {
  std::string h = host_raw;
  if (h.size() >= 2 && h.front() == '[' && h.back() == ']') h = h.substr(1, h.size() - 2);
  in_addr a4{};
  if (::inet_pton(AF_INET, h.c_str(), &a4) == 1) {
    out = NetAddr{};
    auto* s4 = reinterpret_cast<sockaddr_in*>(&out.ss);
    s4->sin_family = AF_INET;
    s4->sin_addr = a4;
    s4->sin_port = htons(port);
    out.len = sizeof(sockaddr_in);
    out.family = AF_INET;
    return true;
  }
  in6_addr a6{};
  if (::inet_pton(AF_INET6, h.c_str(), &a6) == 1) {
    out = NetAddr{};
    auto* s6 = reinterpret_cast<sockaddr_in6*>(&out.ss);
    s6->sin6_family = AF_INET6;
    s6->sin6_addr = a6;
    s6->sin6_port = htons(port);
    out.len = sizeof(sockaddr_in6);
    out.family = AF_INET6;
    return true;
  }
  return false;
}

inline std::vector<uint8_t> build_dns_query(uint16_t txid, const std::string& domain, uint16_t qtype) {
  std::vector<uint8_t> p(12, 0);
  p[0] = uint8_t(txid >> 8); p[1] = uint8_t(txid & 0xff);
  p[2] = 0x01; // RD=1
  p[5] = 0x01; // QDCOUNT=1
  size_t pos = 0;
  while (pos < domain.size()) {
    size_t dot = domain.find('.', pos);
    if (dot == std::string::npos) dot = domain.size();
    size_t lab = dot - pos;
    if (lab > 0 && lab <= 63) {
      p.push_back(uint8_t(lab));
      p.insert(p.end(), domain.begin() + pos, domain.begin() + dot);
    }
    pos = dot + 1;
  }
  p.push_back(0);
  p.push_back(uint8_t(qtype >> 8)); p.push_back(uint8_t(qtype & 0xff));
  p.push_back(0x00); p.push_back(0x01); // IN
  return p;
}

inline bool parse_dns_reply(const uint8_t* buf, size_t n, uint16_t txid, uint16_t want_qtype, uint16_t port, NetAddr& out) {
  if (n < 12) return false;
  if (((uint16_t(buf[0]) << 8) | buf[1]) != txid) return false;
  if ((buf[2] & 0x80) == 0 || (buf[3] & 0x0F) != 0) return false;
  uint16_t qd = (uint16_t(buf[4]) << 8) | buf[5];
  uint16_t an = (uint16_t(buf[6]) << 8) | buf[7];
  size_t off = 12;
  auto skip_name = [&](size_t& p) -> bool {
    for (int hops = 0; hops < 64 && p < n; ++hops) {
      uint8_t l = buf[p];
      if (l == 0) { ++p; return true; }
      if ((l & 0xC0) == 0xC0) { p += 2; return p <= n; }
      p += 1 + l;
    }
    return false;
  };
  for (uint16_t i = 0; i < qd; ++i) {
    if (!skip_name(off) || off + 4 > n) return false;
    off += 4;
  }
  for (uint16_t i = 0; i < an; ++i) {
    if (!skip_name(off) || off + 10 > n) return false;
    uint16_t rtype = (uint16_t(buf[off]) << 8) | buf[off + 1];
    uint16_t rdlen = (uint16_t(buf[off + 8]) << 8) | buf[off + 9];
    off += 10;
    if (off + rdlen > n) return false;
    if (rtype == want_qtype && want_qtype == 1 && rdlen == 4) {
      out = NetAddr{};
      auto* s4 = reinterpret_cast<sockaddr_in*>(&out.ss);
      s4->sin_family = AF_INET;
      std::memcpy(&s4->sin_addr, buf + off, 4);
      s4->sin_port = htons(port);
      out.len = sizeof(sockaddr_in);
      out.family = AF_INET;
      return true;
    }
    if (rtype == want_qtype && want_qtype == 28 && rdlen == 16) {
      out = NetAddr{};
      auto* s6 = reinterpret_cast<sockaddr_in6*>(&out.ss);
      s6->sin6_family = AF_INET6;
      std::memcpy(&s6->sin6_addr, buf + off, 16);
      s6->sin6_port = htons(port);
      out.len = sizeof(sockaddr_in6);
      out.family = AF_INET6;
      return true;
    }
    off += rdlen;
  }
  return false;
}

inline std::vector<std::string> system_nameservers() {
  std::vector<std::string> out;
  for (const char* p : { "/etc/resolv.conf", "/tmp/resolv.conf.d/resolv.conf.auto", "/tmp/resolv.conf" }) {
    std::ifstream in(p);
    std::string line;
    while (std::getline(in, line)) {
      std::istringstream iss(line);
      std::string kw, ip;
      if ((iss >> kw >> ip) && kw == "nameserver" && !ip.empty()) {
        bool seen = false;
        for (const auto& x : out) if (x == ip) seen = true;
        if (!seen) out.push_back(ip);
      }
    }
  }
  out.push_back("127.0.0.1");
  return out;
}

inline bool lookup_hosts_file(const std::string& host, uint16_t port, NetAddr& out) {
  std::ifstream in("/etc/hosts");
  std::string line;
  while (std::getline(in, line)) {
    auto hash = line.find('#');
    if (hash != std::string::npos) line.resize(hash);
    std::istringstream iss(line);
    std::string ip, alias;
    if (!(iss >> ip)) continue;
    while (iss >> alias) {
      if (alias == host && parse_numeric_ip(ip, port, out)) return true;
    }
  }
  return false;
}

inline bool resolve_host(const std::string& host, uint16_t port, NetAddr& out, int timeout_ms = 1200) {
  if (host.empty()) return false;
  if (parse_numeric_ip(host, port, out)) return true;
  if (lookup_hosts_file(host, port, out)) return true;
  std::string clean = host;
  if (clean.back() == '.') clean.pop_back();
  auto servers = system_nameservers();
  static uint16_t seq = 0x4200;
  for (uint16_t qt : { uint16_t(1), uint16_t(28) }) {
    for (const auto& ns : servers) {
      NetAddr nsa;
      if (!parse_numeric_ip(ns, 53, nsa)) continue;
      int fd = ::socket(nsa.family, SOCK_DGRAM, 0);
      if (fd < 0) continue;
      uint16_t tx = ++seq;
      auto q = build_dns_query(tx, clean, qt);
      ::sendto(fd, q.data(), q.size(), 0, reinterpret_cast<sockaddr*>(&nsa.ss), nsa.len);
      pollfd pfd{ fd, POLLIN, 0 };
      if (::poll(&pfd, 1, timeout_ms / 2) > 0) {
        uint8_t resp[512];
        ssize_t r = ::recv(fd, resp, sizeof(resp), 0);
        if (r > 0 && parse_dns_reply(resp, size_t(r), tx, qt, port, out)) {
          ::close(fd);
          return true;
        }
      }
      ::close(fd);
    }
  }
  return false;
}

} // namespace jvc

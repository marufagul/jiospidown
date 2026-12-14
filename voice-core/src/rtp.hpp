// rtp.hpp — Real-time UDP RTP media transport, DTMF, and symmetric NAT latch.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include "codec.hpp"
#include "dns_min.hpp"

#include <algorithm>
#include <arpa/inet.h>
#include <cerrno>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <deque>
#include <dirent.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace jvc {

struct RtpLeg {
  int fd = -1;
  uint16_t local_port = 0;
  NetAddr remote{};
  bool has_remote = false;
  bool latch_remote = true;
  uint8_t pt = PT_PCMU;
  uint8_t dtmf_pt = PT_DTMF;
  uint32_t ssrc = 0x51500001u;
  uint16_t tx_seq = 1;
  uint32_t tx_ts = 0;
  int16_t prev_up = 0;
  uint64_t rx_pkts = 0;
  uint64_t tx_pkts = 0;
  uint32_t last_dtmf_ts = 0xFFFFFFFFu;

  bool open(uint16_t port_min = 18000, uint16_t port_max = 18200, int family = AF_INET, uint32_t init_ssrc = 0) {
    close();
    ssrc = init_ssrc ? init_ssrc : (0x4A560000u ^ uint32_t(::getpid()));
    for (uint16_t p = port_min; p <= port_max; p += 2) {
      int s = ::socket(family, SOCK_DGRAM, 0);
      if (s < 0) continue;
      int one = 1;
      ::setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
      int flags = ::fcntl(s, F_GETFL, 0);
      if (flags >= 0) ::fcntl(s, F_SETFL, flags | O_NONBLOCK);
      sockaddr_storage ss{};
      socklen_t sl = 0;
      if (family == AF_INET) {
        auto* s4 = reinterpret_cast<sockaddr_in*>(&ss);
        s4->sin_family = AF_INET;
        s4->sin_addr.s_addr = INADDR_ANY;
        s4->sin_port = htons(p);
        sl = sizeof(sockaddr_in);
      } else {
        auto* s6 = reinterpret_cast<sockaddr_in6*>(&ss);
        s6->sin6_family = AF_INET6;
        s6->sin6_port = htons(p);
        sl = sizeof(sockaddr_in6);
      }
      if (::bind(s, reinterpret_cast<sockaddr*>(&ss), sl) == 0) {
        fd = s;
        local_port = p;
        return true;
      }
      ::close(s);
    }
    return false;
  }

  void close() {
    if (fd >= 0) ::close(fd);
    fd = -1;
    local_port = 0;
    has_remote = false;
  }

  void set_remote(const NetAddr& addr) {
    remote = addr;
    has_remote = (addr.family != AF_UNSPEC && addr.port() > 0);
  }

  bool send_raw_rtp(uint8_t payload_pt, const uint8_t* payload, size_t plen, bool marker = false, uint32_t ts_step = 160) {
    if (fd < 0 || !has_remote || plen > 1400) return false;
    uint8_t pkt[1420];
    pkt[0] = 0x80; // V=2, P=0, X=0, CC=0
    pkt[1] = uint8_t((marker ? 0x80 : 0x00) | (payload_pt & 0x7F));
    pkt[2] = uint8_t(tx_seq >> 8);
    pkt[3] = uint8_t(tx_seq & 0xFF);
    pkt[4] = uint8_t(tx_ts >> 24);
    pkt[5] = uint8_t(tx_ts >> 16);
    pkt[6] = uint8_t(tx_ts >> 8);
    pkt[7] = uint8_t(tx_ts & 0xFF);
    pkt[8] = uint8_t(ssrc >> 24);
    pkt[9] = uint8_t(ssrc >> 16);
    pkt[10] = uint8_t(ssrc >> 8);
    pkt[11] = uint8_t(ssrc & 0xFF);
    std::memcpy(pkt + 12, payload, plen);
    ssize_t w = ::sendto(fd, pkt, 12 + plen, 0, reinterpret_cast<const sockaddr*>(&remote.ss), remote.len);
    ++tx_seq;
    tx_ts += ts_step;
    if (w > 0) { ++tx_pkts; return true; }
    return false;
  }

  bool send_g711(const uint8_t* g711_160, size_t len = 160) {
    return send_raw_rtp(pt, g711_160, len, false, uint32_t(len));
  }

  bool send_pcm16k(const int16_t* pcm320, size_t n16 = 320) {
    uint8_t enc[320];
    size_t n8 = n16 / 2;
    if (n8 > sizeof(enc)) n8 = sizeof(enc);
    pcm16k_to_g711(pcm320, n8 * 2, pt, enc);
    return send_g711(enc, n8);
  }

  void send_dtmf(char digit) {
    int code = dtmf_event_code(digit);
    if (code < 0 || fd < 0 || !has_remote) return;
    uint32_t ev_ts = tx_ts;
    for (int i = 0; i < 3; ++i) {
      bool end = (i == 2);
      uint16_t dur = uint16_t((i + 1) * 320);
      uint8_t ev[4] = { uint8_t(code), uint8_t((end ? 0x80 : 0x00) | 10), uint8_t(dur >> 8), uint8_t(dur & 0xff) };
      uint8_t pkt[16];
      pkt[0] = 0x80;
      pkt[1] = uint8_t((i == 0 ? 0x80 : 0x00) | (dtmf_pt & 0x7F));
      pkt[2] = uint8_t(tx_seq >> 8); pkt[3] = uint8_t(tx_seq & 0xFF);
      pkt[4] = uint8_t(ev_ts >> 24); pkt[5] = uint8_t(ev_ts >> 16);
      pkt[6] = uint8_t(ev_ts >> 8);  pkt[7] = uint8_t(ev_ts & 0xFF);
      pkt[8] = uint8_t(ssrc >> 24);  pkt[9] = uint8_t(ssrc >> 16);
      pkt[10] = uint8_t(ssrc >> 8);  pkt[11] = uint8_t(ssrc & 0xFF);
      std::memcpy(pkt + 12, ev, 4);
      ::sendto(fd, pkt, sizeof(pkt), 0, reinterpret_cast<const sockaddr*>(&remote.ss), remote.len);
      ++tx_seq;
      if (end) { ::sendto(fd, pkt, sizeof(pkt), 0, reinterpret_cast<const sockaddr*>(&remote.ss), remote.len); ++tx_seq; }
    }
    tx_ts += 960;
  }

  struct RecvResult {
    bool has_audio = false;
    uint8_t audio_pt = 0;
    std::vector<uint8_t> g711;
    char dtmf = 0;
  };

  bool poll_recv(RecvResult& out) {
    out = RecvResult{};
    if (fd < 0) return false;
    uint8_t buf[1500];
    NetAddr from{};
    from.len = sizeof(from.ss);
    ssize_t r = ::recvfrom(fd, buf, sizeof(buf), 0, reinterpret_cast<sockaddr*>(&from.ss), &from.len);
    if (r < 12) return false;
    from.family = from.ss.ss_family;
    if ((buf[0] & 0xC0) != 0x80) return false;
    size_t cc = buf[0] & 0x0F;
    size_t hdr = 12 + cc * 4;
    if (buf[0] & 0x10) {
      if (r < ssize_t(hdr + 4)) return false;
      uint16_t ext_len = (uint16_t(buf[hdr + 2]) << 8) | buf[hdr + 3];
      hdr += 4 + size_t(ext_len) * 4;
    }
    if (r <= ssize_t(hdr)) return false;
    size_t plen = size_t(r) - hdr;
    if (buf[0] & 0x20) {
      uint8_t pad = buf[r - 1];
      if (pad > plen) return false;
      plen -= pad;
    }
    if (latch_remote && from.port() > 0) {
      if (!has_remote || from.ip_str() == remote.ip_str()) {
        remote = from;
        has_remote = true;
      }
    }
    ++rx_pkts;
    uint8_t rx_pt = buf[1] & 0x7F;
    uint32_t rx_ts = (uint32_t(buf[4])<<24)|(uint32_t(buf[5])<<16)|(uint32_t(buf[6])<<8)|buf[7];
    if (rx_pt == dtmf_pt && plen >= 4) {
      bool end = (buf[hdr + 1] & 0x80) != 0;
      if (end && rx_ts != last_dtmf_ts) {
        last_dtmf_ts = rx_ts;
        out.dtmf = dtmf_code_char(buf[hdr]);
      }
      return true;
    }
    if (rx_pt == PT_PCMU || rx_pt == PT_PCMA) {
      out.has_audio = true;
      out.audio_pt = rx_pt;
      out.g711.assign(buf + hdr, buf + hdr + plen);
      return true;
    }
    return true;
  }
};

inline bool ensure_dir_p(const std::string& path, mode_t mode = 0755) {
  if (path.empty()) return false;
  std::string cur;
  for (size_t i = 0; i < path.size(); ++i) {
    cur.push_back(path[i]);
    if ((path[i] == '/' && cur.size() > 1) || i + 1 == path.size()) {
      if (::mkdir(cur.c_str(), mode) != 0 && errno != EEXIST) return false;
    }
  }
  return true;
}

class WavRecorder {
public:
  ~WavRecorder() { close(); }

  bool open(const std::string& dir, const std::string& filename) {
    close();
    if (dir.empty() || filename.empty()) return false;
    if (!ensure_dir_p(dir, 0755)) return false;
    path_ = dir + "/" + filename;
    fd_ = ::open(path_.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd_ < 0) { path_.clear(); return false; }
    ::fchmod(fd_, 0644);
    uint8_t hdr[44]{};
    write_wav_header(hdr, 0);
    if (::write(fd_, hdr, sizeof(hdr)) != sizeof(hdr)) { close(); return false; }
    data_bytes_ = 0;
    rx_q_.clear();
    tx_q_.clear();
    return true;
  }

  bool is_open() const { return fd_ >= 0; }
  const std::string& file_path() const { return path_; }
  uint32_t data_bytes() const { return data_bytes_; }

  void push_rx_8k(const int16_t* pcm, size_t n) {
    if (fd_ < 0 || !pcm || n == 0 || rx_q_.size() > 64000) return;
    rx_q_.insert(rx_q_.end(), pcm, pcm + n);
  }

  void push_tx_8k(const int16_t* pcm, size_t n) {
    if (fd_ < 0 || !pcm || n == 0 || tx_q_.size() > 64000) return;
    tx_q_.insert(tx_q_.end(), pcm, pcm + n);
  }

  void push_rx_g711(const uint8_t* g711, size_t n, uint8_t pt) {
    if (fd_ < 0 || !g711 || n == 0 || rx_q_.size() > 64000) return;
    const auto& tbl = (pt == PT_PCMA) ? alaw_dec_table() : ulaw_dec_table();
    for (size_t i = 0; i < n; ++i) rx_q_.push_back(tbl[g711[i]]);
  }

  void push_tx_g711(const uint8_t* g711, size_t n, uint8_t pt) {
    if (fd_ < 0 || !g711 || n == 0 || tx_q_.size() > 64000) return;
    const auto& tbl = (pt == PT_PCMA) ? alaw_dec_table() : ulaw_dec_table();
    for (size_t i = 0; i < n; ++i) tx_q_.push_back(tbl[g711[i]]);
  }

  // Mixes aligned 8 kHz Rx & Tx streams into the mono 16-bit WAV file
  void flush(bool drain_all = false) {
    if (fd_ < 0) return;
    size_t n = drain_all ? std::max(rx_q_.size(), tx_q_.size()) : std::min(rx_q_.size(), tx_q_.size());
    if (!drain_all && n < 160) {
      // Avoid stalling if only one leg produces audio (e.g. half-duplex AI playback or hold)
      size_t big = std::max(rx_q_.size(), tx_q_.size());
      if (big >= 800) n = big - 160;
    }
    if (n == 0) return;
    if (data_bytes_ > 60u * 1024u * 1024u) { rx_q_.clear(); tx_q_.clear(); return; } // 60 MB safety cap
    std::vector<int16_t> mix(n);
    for (size_t i = 0; i < n; ++i) {
      int32_t a = 0, b = 0;
      if (!rx_q_.empty()) { a = rx_q_.front(); rx_q_.pop_front(); }
      if (!tx_q_.empty()) { b = tx_q_.front(); tx_q_.pop_front(); }
      int32_t s = a + b;
      if (s > 32767) s = 32767;
      if (s < -32768) s = -32768;
      mix[i] = int16_t(s);
    }
    uint32_t bytes = uint32_t(mix.size() * sizeof(int16_t));
    ssize_t w = ::write(fd_, mix.data(), bytes);
    if (w > 0) data_bytes_ += uint32_t(w);
  }

  void close() {
    if (fd_ < 0) return;
    flush(true);
    uint8_t hdr[44]{};
    write_wav_header(hdr, data_bytes_);
    ::lseek(fd_, 0, SEEK_SET);
    ssize_t w = ::write(fd_, hdr, sizeof(hdr));
    (void)w;
    ::close(fd_);
    fd_ = -1;
  }

  static void prune_dir(const std::string& dir, int max_mb, int max_files = 100) {
    if (dir.empty()) return;
    DIR* dp = ::opendir(dir.c_str());
    if (!dp) return;
    struct RecEnt { std::string path; time_t mtime; uint64_t size; };
    std::vector<RecEnt> ents;
    uint64_t total = 0;
    while (auto* de = ::readdir(dp)) {
      std::string fn = de->d_name;
      if (fn.size() < 9 || fn.compare(0, 5, "call_") != 0 || fn.compare(fn.size() - 4, 4, ".wav") != 0) continue;
      std::string fp = dir + "/" + fn;
      struct stat st{};
      if (::stat(fp.c_str(), &st) == 0 && S_ISREG(st.st_mode)) {
        ents.push_back({ fp, st.st_mtime, uint64_t(st.st_size) });
        total += uint64_t(st.st_size);
      }
    }
    ::closedir(dp);
    if (ents.empty()) return;
    std::sort(ents.begin(), ents.end(), [](const RecEnt& a, const RecEnt& b) { return a.mtime < b.mtime; });
    uint64_t cap = uint64_t(std::max(1, max_mb)) * 1024ULL * 1024ULL;
    size_t left = ents.size();
    for (const auto& e : ents) {
      if (left <= size_t(std::max(1, max_files)) && total <= cap) break;
      if (::unlink(e.path.c_str()) == 0) {
        if (total >= e.size) total -= e.size;
        --left;
      }
    }
  }

private:
  int fd_ = -1;
  std::string path_;
  uint32_t data_bytes_ = 0;
  std::deque<int16_t> rx_q_;
  std::deque<int16_t> tx_q_;

  static void write_le16(uint8_t* p, uint16_t v) { p[0] = v & 0xff; p[1] = (v >> 8) & 0xff; }
  static void write_le32(uint8_t* p, uint32_t v) {
    p[0] = v & 0xff; p[1] = (v >> 8) & 0xff; p[2] = (v >> 16) & 0xff; p[3] = (v >> 24) & 0xff;
  }
  static void write_wav_header(uint8_t* h, uint32_t data_len) {
    std::memcpy(h + 0, "RIFF", 4);
    write_le32(h + 4, 36u + data_len);
    std::memcpy(h + 8, "WAVEfmt ", 8);
    write_le32(h + 16, 16);     // PCM chunk size
    write_le16(h + 20, 1);      // format = PCM
    write_le16(h + 22, 1);      // mono
    write_le32(h + 24, 8000);   // 8 kHz
    write_le32(h + 28, 16000);  // byte rate (8000 * 1 * 2)
    write_le16(h + 32, 2);      // block align
    write_le16(h + 34, 16);     // bits per sample
    std::memcpy(h + 36, "data", 4);
    write_le32(h + 40, data_len);
  }
};

} // namespace jvc

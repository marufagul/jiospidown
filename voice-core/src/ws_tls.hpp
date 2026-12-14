// ws_tls.hpp — Mbed TLS 3.6 wrapper for wss:// WebSocket server (RFC 6455) and upstream SIP TLS.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include "crypto.hpp"
#include "dns_min.hpp"

#include <arpa/inet.h>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <functional>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#ifndef JVC_NO_TLS
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/error.h>
#include <mbedtls/pk.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>
#endif

namespace jvc {

#ifndef JVC_NO_TLS
inline int mbed_fd_send(void* ctx, const unsigned char* buf, size_t len) {
  int fd = *static_cast<int*>(ctx);
  ssize_t r = ::send(fd, buf, len, MSG_NOSIGNAL);
  if (r >= 0) return int(r);
  if (errno == EAGAIN || errno == EWOULDBLOCK) return MBEDTLS_ERR_SSL_WANT_WRITE;
  return -1;
}

inline int mbed_fd_recv(void* ctx, unsigned char* buf, size_t len) {
  int fd = *static_cast<int*>(ctx);
  ssize_t r = ::recv(fd, buf, len, 0);
  if (r > 0) return int(r);
  if (r == 0) return 0;
  if (errno == EAGAIN || errno == EWOULDBLOCK) return MBEDTLS_ERR_SSL_WANT_READ;
  return -1;
}
#endif

inline std::vector<uint8_t> build_ws_frame(uint8_t opcode, const uint8_t* data, size_t len) {
  std::vector<uint8_t> out;
  out.reserve(len + 10);
  out.push_back(uint8_t(0x80 | (opcode & 0x0F)));
  if (len <= 125) {
    out.push_back(uint8_t(len));
  } else if (len <= 65535) {
    out.push_back(126);
    out.push_back(uint8_t(len >> 8));
    out.push_back(uint8_t(len & 0xff));
  } else {
    out.push_back(127);
    for (int i = 7; i >= 0; --i) out.push_back(uint8_t((uint64_t(len) >> (i * 8)) & 0xff));
  }
  out.insert(out.end(), data, data + len);
  return out;
}

class WsServer {
public:
  struct Client {
    int fd = -1;
    bool tls_done = false;
    bool ws_done = false;
    std::string rx_http;
    std::vector<uint8_t> rx_ws;
    std::vector<uint8_t> tx_buf;
    bool dead = false;
#ifndef JVC_NO_TLS
    mbedtls_ssl_context ssl{};
    bool ssl_init = false;
#endif
  };

  ~WsServer() { stop(); }

  bool start(uint16_t port, const std::string& cert_path, const std::string& key_path,
             std::string ws_token, bool use_tls = true) {
    stop();
    token_ = std::move(ws_token);
    cert_path_ = cert_path;
    key_path_ = key_path;
    use_tls_ = use_tls;

#ifndef JVC_NO_TLS
    if (use_tls_) {
      static bool psa_done = false;
      if (!psa_done) { psa_crypto_init(); psa_done = true; }
      mbedtls_entropy_init(&entropy_);
      mbedtls_ctr_drbg_init(&ctr_drbg_);
      mbedtls_ssl_config_init(&conf_);
      mbedtls_x509_crt_init(&srvcert_);
      mbedtls_pk_init(&pkey_);
      tls_inited_ = true;

      static const char* pers = "jiospidown-voice-wss";
      int mr = 0;
      if ((mr = mbedtls_ctr_drbg_seed(&ctr_drbg_, mbedtls_entropy_func, &entropy_,
          reinterpret_cast<const unsigned char*>(pers), std::strlen(pers))) != 0 ||
          (mr = mbedtls_x509_crt_parse_file(&srvcert_, cert_path.c_str())) != 0 ||
          (mr = mbedtls_pk_parse_keyfile(&pkey_, key_path.c_str(), nullptr, mbedtls_ctr_drbg_random, &ctr_drbg_)) != 0 ||
          (mr = mbedtls_ssl_config_defaults(&conf_, MBEDTLS_SSL_IS_SERVER, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)) != 0) {
        std::fprintf(stderr, "ws_tls: tls setup failed (%d)\n", mr);
        return false;
      }
      mbedtls_ssl_conf_rng(&conf_, mbedtls_ctr_drbg_random, &ctr_drbg_);
      mbedtls_ssl_conf_ca_chain(&conf_, srvcert_.next, nullptr);
      if ((mr = mbedtls_ssl_conf_own_cert(&conf_, &srvcert_, &pkey_)) != 0) {
        std::fprintf(stderr, "ws_tls: own cert failed (%d)\n", mr);
        return false;
      }
    }
#else
    (void)cert_path; (void)key_path;
#endif

    auto bind_sock = [&](bool use_v6) -> int {
      int fd = ::socket(use_v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0);
      if (fd < 0) return -1;
      int one = 1, zero = 0;
      ::setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
      if (use_v6) ::setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof(zero));
      int fl = ::fcntl(fd, F_GETFL, 0);
      if (fl >= 0) ::fcntl(fd, F_SETFL, fl | O_NONBLOCK);
      if (use_v6) {
        sockaddr_in6 a6{}; a6.sin6_family = AF_INET6; a6.sin6_port = htons(port);
        if (::bind(fd, reinterpret_cast<sockaddr*>(&a6), sizeof(a6)) != 0) { ::close(fd); return -1; }
      } else {
        sockaddr_in a4{}; a4.sin_family = AF_INET; a4.sin_port = htons(port);
        if (::bind(fd, reinterpret_cast<sockaddr*>(&a4), sizeof(a4)) != 0) { ::close(fd); return -1; }
      }
      if (::listen(fd, 8) != 0) { ::close(fd); return -1; }
      return fd;
    };

    int s = bind_sock(true);
    if (s < 0) s = bind_sock(false);
    if (s < 0) return false;
    listen_fd_ = s;
    sockaddr_storage bound{}; socklen_t bl = sizeof(bound);
    if (::getsockname(s, reinterpret_cast<sockaddr*>(&bound), &bl) == 0) {
      bound_port_ = (bound.ss_family == AF_INET6)
        ? ntohs(reinterpret_cast<sockaddr_in6*>(&bound)->sin6_port)
        : ntohs(reinterpret_cast<sockaddr_in*>(&bound)->sin_port);
    } else bound_port_ = port;
    return true;
  }

  void set_token(const std::string& tok) { token_ = tok; }
  uint16_t bound_port() const { return bound_port_; }
  int client_count() const {
    int n = 0;
    for (const auto& c : clients_) if (c->ws_done && !c->dead) ++n;
    return n;
  }

  void stop() {
    for (auto* c : clients_) destroy_client(c);
    clients_.clear();
    if (listen_fd_ >= 0) { ::close(listen_fd_); listen_fd_ = -1; }
#ifndef JVC_NO_TLS
    if (tls_inited_) {
      mbedtls_x509_crt_free(&srvcert_);
      mbedtls_pk_free(&pkey_);
      mbedtls_ssl_config_free(&conf_);
      mbedtls_ctr_drbg_free(&ctr_drbg_);
      mbedtls_entropy_free(&entropy_);
      tls_inited_ = false;
    }
#endif
  }

  void broadcast_text(const std::string& msg) {
    auto frame = build_ws_frame(0x1, reinterpret_cast<const uint8_t*>(msg.data()), msg.size());
    for (auto* c : clients_) {
      if (c->ws_done && !c->dead && c->tx_buf.size() < 262144)
        c->tx_buf.insert(c->tx_buf.end(), frame.begin(), frame.end());
    }
  }

  void broadcast_audio(const int16_t* pcm, size_t samples) {
    auto frame = build_ws_frame(0x2, reinterpret_cast<const uint8_t*>(pcm), samples * sizeof(int16_t));
    for (auto* c : clients_) {
      if (c->ws_done && !c->dead && c->tx_buf.size() < 32768)
        c->tx_buf.insert(c->tx_buf.end(), frame.begin(), frame.end());
    }
  }

  template<typename OnText, typename OnAudio, typename OnDisconnect>
  void step(OnText&& on_text, OnAudio&& on_audio, OnDisconnect&& on_disc) {
    if (listen_fd_ < 0) return;
    for (;;) {
      sockaddr_storage ss{}; socklen_t sl = sizeof(ss);
      int cfd = ::accept(listen_fd_, reinterpret_cast<sockaddr*>(&ss), &sl);
      if (cfd < 0) break;
      int fl = ::fcntl(cfd, F_GETFL, 0);
      if (fl >= 0) ::fcntl(cfd, F_SETFL, fl | O_NONBLOCK);
      int one = 1;
      ::setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
      if (clients_.size() >= 8) { ::close(cfd); continue; }
      auto* c = new Client();
      c->fd = cfd;
#ifndef JVC_NO_TLS
      if (use_tls_) {
        mbedtls_ssl_init(&c->ssl);
        if (mbedtls_ssl_setup(&c->ssl, &conf_) != 0) { ::close(cfd); delete c; continue; }
        mbedtls_ssl_set_bio(&c->ssl, &c->fd, mbed_fd_send, mbed_fd_recv, nullptr);
        c->ssl_init = true;
      } else {
        c->tls_done = true;
      }
#else
      c->tls_done = true;
#endif
      clients_.push_back(c);
    }

    for (auto* c : clients_) {
      if (c->dead) continue;
#ifndef JVC_NO_TLS
      if (use_tls_ && !c->tls_done) {
        int r = mbedtls_ssl_handshake(&c->ssl);
        if (r == 0) c->tls_done = true;
        else if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) c->dead = true;
        continue;
      }
#endif
      flush_tx(c);
      if (c->dead) continue;

      uint8_t buf[4096];
      int r = read_bytes(c, buf, sizeof(buf));
      if (r < 0) { c->dead = true; continue; }
      if (r == 0) continue;

      if (!c->ws_done) {
        c->rx_http.append(reinterpret_cast<char*>(buf), size_t(r));
        if (c->rx_http.size() > 8192) { c->dead = true; continue; }
        auto end = c->rx_http.find("\r\n\r\n");
        if (end != std::string::npos) handle_upgrade(c, c->rx_http.substr(0, end), c->rx_http.substr(end + 4));
      } else {
        c->rx_ws.insert(c->rx_ws.end(), buf, buf + r);
        parse_ws_frames(c, on_text, on_audio);
      }
      flush_tx(c);
    }

    for (size_t i = 0; i < clients_.size();) {
      if (clients_[i]->dead) {
        bool was_ws = clients_[i]->ws_done;
        destroy_client(clients_[i]);
        clients_.erase(clients_.begin() + i);
        if (was_ws && client_count() == 0) on_disc();
      } else ++i;
    }
  }

private:
  int listen_fd_ = -1;
  uint16_t bound_port_ = 0;
  std::string token_;
  std::string cert_path_;
  std::string key_path_;
  bool use_tls_ = true;
  std::vector<Client*> clients_;

#ifndef JVC_NO_TLS
  bool tls_inited_ = false;
  mbedtls_entropy_context entropy_{};
  mbedtls_ctr_drbg_context ctr_drbg_{};
  mbedtls_ssl_config conf_{};
  mbedtls_x509_crt srvcert_{};
  mbedtls_pk_context pkey_{};
#endif

  int read_bytes(Client* c, uint8_t* dst, size_t cap) {
#ifndef JVC_NO_TLS
    if (use_tls_) {
      int r = mbedtls_ssl_read(&c->ssl, dst, cap);
      if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) return 0;
      if (r <= 0) return -1;
      return r;
    }
#endif
    ssize_t r = ::recv(c->fd, dst, cap, 0);
    if (r > 0) return int(r);
    if (r == 0) return -1;
    if (errno == EAGAIN || errno == EWOULDBLOCK) return 0;
    return -1;
  }

  void flush_tx(Client* c) {
    size_t off = 0;
    while (off < c->tx_buf.size()) {
#ifndef JVC_NO_TLS
      int w = use_tls_
        ? mbedtls_ssl_write(&c->ssl, c->tx_buf.data() + off, c->tx_buf.size() - off)
        : int(::send(c->fd, c->tx_buf.data() + off, c->tx_buf.size() - off, MSG_NOSIGNAL));
      if (use_tls_ && (w == MBEDTLS_ERR_SSL_WANT_READ || w == MBEDTLS_ERR_SSL_WANT_WRITE)) break;
#else
      ssize_t w = ::send(c->fd, c->tx_buf.data() + off, c->tx_buf.size() - off, MSG_NOSIGNAL);
#endif
      if (!use_tls_ && w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
      if (w <= 0) { c->dead = true; break; }
      off += size_t(w);
    }
    if (off > 0) c->tx_buf.erase(c->tx_buf.begin(), c->tx_buf.begin() + off);
  }

  void handle_upgrade(Client* c, const std::string& req, const std::string& leftover) {
    auto sp1 = req.find(' '), sp2 = req.find(' ', sp1 == std::string::npos ? 0 : sp1 + 1);
    std::string target = (sp1 != std::string::npos && sp2 != std::string::npos) ? req.substr(sp1 + 1, sp2 - sp1 - 1) : "/";
    std::string tok;
    auto qp = target.find("token=");
    if (qp != std::string::npos) {
      auto amp = target.find('&', qp + 6);
      tok = target.substr(qp + 6, amp == std::string::npos ? std::string::npos : amp - (qp + 6));
    }
    if (token_.empty() || !const_time_eq(tok, token_)) {
      std::string r = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
      c->tx_buf.insert(c->tx_buf.end(), r.begin(), r.end());
      flush_tx(c);
      c->dead = true;
      return;
    }
    if (target.compare(0, 7, "/health") == 0) {
      std::string body = "{\"ok\":true,\"origin\":\"marufagul/jiospidown\"}";
      std::string r = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + std::to_string(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
      c->tx_buf.insert(c->tx_buf.end(), r.begin(), r.end());
      flush_tx(c);
      c->dead = true;
      return;
    }
    std::string ws_key;
    auto kpos = req.find("Sec-WebSocket-Key:");
    if (kpos == std::string::npos) {
      std::string low = req; for (char& ch : low) ch = char(std::tolower(static_cast<unsigned char>(ch)));
      kpos = low.find("sec-websocket-key:");
    }
    if (kpos != std::string::npos) {
      size_t vs = req.find(':', kpos) + 1;
      size_t ve = req.find("\r\n", vs);
      ws_key = req.substr(vs, ve == std::string::npos ? std::string::npos : ve - vs);
      while (!ws_key.empty() && ws_key.front() == ' ') ws_key.erase(ws_key.begin());
      while (!ws_key.empty() && ws_key.back() == ' ') ws_key.pop_back();
    }
    if (ws_key.empty()) { c->dead = true; return; }
    std::string resp =
      "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "
      + ws_accept_key(ws_key) + "\r\nX-Origin: marufagul/jiospidown\r\n\r\n";
    c->tx_buf.insert(c->tx_buf.end(), resp.begin(), resp.end());
    c->ws_done = true;
    c->rx_http.clear();
    if (!leftover.empty()) c->rx_ws.assign(leftover.begin(), leftover.end());
  }

  template<typename OnText, typename OnAudio>
  void parse_ws_frames(Client* c, OnText&& on_text, OnAudio&& on_audio) {
    while (c->rx_ws.size() >= 2) {
      const uint8_t b0 = c->rx_ws[0], b1 = c->rx_ws[1];
      const uint8_t opcode = b0 & 0x0F;
      const bool masked = (b1 & 0x80) != 0;
      uint64_t plen = b1 & 0x7F;
      size_t pos = 2;
      if (plen == 126) {
        if (c->rx_ws.size() < 4) return;
        plen = (uint64_t(c->rx_ws[2]) << 8) | c->rx_ws[3];
        pos = 4;
      } else if (plen == 127) {
        if (c->rx_ws.size() < 10) return;
        plen = 0;
        for (int i = 0; i < 8; ++i) plen = (plen << 8) | c->rx_ws[2 + i];
        pos = 10;
      }
      if (plen > 65536) { c->dead = true; return; }
      size_t need = pos + (masked ? 4 : 0) + size_t(plen);
      if (c->rx_ws.size() < need) return;
      std::vector<uint8_t> payload(c->rx_ws.begin() + pos + (masked ? 4 : 0), c->rx_ws.begin() + need);
      if (masked) {
        const uint8_t* mk = c->rx_ws.data() + pos;
        for (size_t i = 0; i < payload.size(); ++i) payload[i] ^= mk[i & 3];
      }
      c->rx_ws.erase(c->rx_ws.begin(), c->rx_ws.begin() + need);

      if (opcode == 0x8) { c->dead = true; return; }
      if (opcode == 0x9) {
        auto pong = build_ws_frame(0xA, payload.data(), payload.size());
        c->tx_buf.insert(c->tx_buf.end(), pong.begin(), pong.end());
      } else if (opcode == 0x1) {
        on_text(std::string(payload.begin(), payload.end()));
      } else if (opcode == 0x2 && (payload.size() % 2 == 0) && !payload.empty()) {
        on_audio(reinterpret_cast<const int16_t*>(payload.data()), payload.size() / 2);
      }
    }
  }

  void destroy_client(Client* c) {
#ifndef JVC_NO_TLS
    if (c->ssl_init) mbedtls_ssl_free(&c->ssl);
#endif
    if (c->fd >= 0) ::close(c->fd);
    delete c;
  }
};

struct ParsedUrl {
  std::string scheme;
  std::string host;
  uint16_t port = 0;
  std::string path = "/";
  bool use_tls = false;
};

inline bool parse_url(const std::string& raw, ParsedUrl& out) {
  auto pos = raw.find("://");
  if (pos == std::string::npos) return false;
  out = ParsedUrl{};
  out.scheme = raw.substr(0, pos);
  for (char& ch : out.scheme) ch = char(std::tolower(static_cast<unsigned char>(ch)));
  out.use_tls = (out.scheme == "wss" || out.scheme == "https");
  if (!out.use_tls && out.scheme != "ws" && out.scheme != "http") return false;

  std::string rest = raw.substr(pos + 3);
  auto slash = rest.find('/');
  std::string hostport = (slash == std::string::npos) ? rest : rest.substr(0, slash);
  out.path = (slash == std::string::npos) ? "/" : rest.substr(slash);

  if (!hostport.empty() && hostport.front() == '[') {
    auto rb = hostport.find(']');
    if (rb == std::string::npos) return false;
    out.host = hostport.substr(1, rb - 1);
    if (rb + 1 < hostport.size() && hostport[rb + 1] == ':')
      out.port = uint16_t(std::atoi(hostport.substr(rb + 2).c_str()));
  } else {
    auto col = hostport.rfind(':');
    if (col != std::string::npos) {
      out.host = hostport.substr(0, col);
      out.port = uint16_t(std::atoi(hostport.substr(col + 1).c_str()));
    } else {
      out.host = hostport;
    }
  }
  if (out.host.empty()) return false;
  if (out.port == 0) out.port = out.use_tls ? 443 : 80;
  return true;
}

inline std::vector<uint8_t> build_ws_client_frame(uint8_t opcode, const uint8_t* data, size_t len) {
  std::vector<uint8_t> out;
  out.reserve(len + 14);
  out.push_back(uint8_t(0x80 | (opcode & 0x0F)));
  if (len <= 125) {
    out.push_back(uint8_t(0x80 | len));
  } else if (len <= 65535) {
    out.push_back(0x80 | 126);
    out.push_back(uint8_t(len >> 8));
    out.push_back(uint8_t(len & 0xff));
  } else {
    out.push_back(0x80 | 127);
    for (int i = 7; i >= 0; --i) out.push_back(uint8_t((uint64_t(len) >> (i * 8)) & 0xff));
  }
  static uint32_t rng = 0x7A91C34Bu;
  rng ^= uint32_t(len) + 0x9e3779b9u;
  rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
  uint8_t mk[4] = { uint8_t(rng >> 24), uint8_t(rng >> 16), uint8_t(rng >> 8), uint8_t(rng) };
  out.insert(out.end(), mk, mk + 4);
  for (size_t i = 0; i < len; ++i) out.push_back(uint8_t(data[i] ^ mk[i & 3]));
  return out;
}

// Non-blocking outbound WebSocket client (ws:// and wss:// via Mbed TLS 3.6.8) for AI bridges.
class WsClient {
public:
  ~WsClient() { close(); }

  bool connect(const std::string& url, const std::vector<std::pair<std::string, std::string>>& headers) {
    close();
    ParsedUrl u;
    if (!parse_url(url, u)) return false;
    NetAddr addr{};
    if (!resolve_host(u.host, u.port, addr)) return false;

    use_tls_ = u.use_tls;
    fd_ = ::socket(addr.family, SOCK_STREAM, 0);
    if (fd_ < 0) return false;
    int fl = ::fcntl(fd_, F_GETFL, 0);
    if (fl >= 0) ::fcntl(fd_, F_SETFL, fl | O_NONBLOCK);
    int one = 1;
    ::setsockopt(fd_, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    int r = ::connect(fd_, reinterpret_cast<const sockaddr*>(&addr.ss), addr.len);
    if (r < 0 && errno != EINPROGRESS) { close(); return false; }

#ifndef JVC_NO_TLS
    if (use_tls_) {
      static bool psa_done = false;
      if (!psa_done) { psa_crypto_init(); psa_done = true; }
      mbedtls_entropy_init(&entropy_);
      mbedtls_ctr_drbg_init(&ctr_drbg_);
      mbedtls_ssl_config_init(&conf_);
      mbedtls_ssl_init(&ssl_);
      tls_init_ = true;
      static const char* pers = "jvc-ai-wss";
      if (mbedtls_ctr_drbg_seed(&ctr_drbg_, mbedtls_entropy_func, &entropy_,
          reinterpret_cast<const unsigned char*>(pers), std::strlen(pers)) != 0) { close(); return false; }
      if (mbedtls_ssl_config_defaults(&conf_, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) { close(); return false; }
      mbedtls_ssl_conf_authmode(&conf_, MBEDTLS_SSL_VERIFY_NONE);
      mbedtls_ssl_conf_rng(&conf_, mbedtls_ctr_drbg_random, &ctr_drbg_);
      if (mbedtls_ssl_setup(&ssl_, &conf_) != 0) { close(); return false; }
      if (!u.host.empty()) mbedtls_ssl_set_hostname(&ssl_, u.host.c_str());
      mbedtls_ssl_set_bio(&ssl_, &fd_, mbed_fd_send, mbed_fd_recv, nullptr);
    } else {
      tls_done_ = true;
    }
#else
    if (use_tls_) { close(); return false; }
    tls_done_ = true;
#endif

    std::string raw_k = random_hex(8);
    std::string b64_k = base64_encode(reinterpret_cast<const uint8_t*>(raw_k.data()), raw_k.size());
    std::string req = "GET " + u.path + " HTTP/1.1\r\n"
      "Host: " + u.host + (u.port != 80 && u.port != 443 ? (":" + std::to_string(u.port)) : "") + "\r\n"
      "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
      "Sec-WebSocket-Key: " + b64_k + "\r\nUser-Agent: JioSpidown-Voice/1.0 (marufagul)\r\n";
    for (const auto& h : headers) {
      if (!h.first.empty() && !h.second.empty()) req += h.first + ": " + h.second + "\r\n";
    }
    req += "\r\n";
    tx_buf_.assign(req.begin(), req.end());
    return true;
  }

  bool is_open() const { return fd_ >= 0; }
  bool is_ready() const { return fd_ >= 0 && ws_done_; }

  void send_text(const std::string& s) {
    if (fd_ < 0 || !ws_done_ || tx_buf_.size() > 524288) return;
    auto f = build_ws_client_frame(0x1, reinterpret_cast<const uint8_t*>(s.data()), s.size());
    tx_buf_.insert(tx_buf_.end(), f.begin(), f.end());
  }

  void send_binary(const uint8_t* data, size_t len) {
    if (fd_ < 0 || !ws_done_ || tx_buf_.size() > 262144) return;
    auto f = build_ws_client_frame(0x2, data, len);
    tx_buf_.insert(tx_buf_.end(), f.begin(), f.end());
  }

  template<typename OnText, typename OnBin, typename OnClose>
  void step(OnText&& on_text, OnBin&& on_bin, OnClose&& on_close) {
    if (fd_ < 0) return;
    if (!tcp_done_) {
      pollfd p{ fd_, POLLOUT, 0 };
      if (::poll(&p, 1, 0) <= 0) return;
      int err = 0; socklen_t el = sizeof(err);
      if (::getsockopt(fd_, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) { close(); on_close(); return; }
      tcp_done_ = true;
    }
#ifndef JVC_NO_TLS
    if (use_tls_ && !tls_done_) {
      int r = mbedtls_ssl_handshake(&ssl_);
      if (r == 0) tls_done_ = true;
      else if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) { close(); on_close(); return; }
      else return;
    }
#endif
    flush_tx();
    if (fd_ < 0) { on_close(); return; }

    uint8_t buf[8192];
    for (int k = 0; k < 8 && fd_ >= 0; ++k) {
      int r = read_bytes(buf, sizeof(buf));
      if (r < 0) { close(); on_close(); return; }
      if (r == 0) break;
      if (!ws_done_) {
        rx_http_.append(reinterpret_cast<char*>(buf), size_t(r));
        if (rx_http_.size() > 16384) { close(); on_close(); return; }
        auto end = rx_http_.find("\r\n\r\n");
        if (end != std::string::npos) {
          std::string hdr = rx_http_.substr(0, end);
          std::string rest = rx_http_.substr(end + 4);
          rx_http_.clear();
          if (hdr.find(" 101 ") == std::string::npos) { close(); on_close(); return; }
          ws_done_ = true;
          if (!rest.empty()) rx_ws_.insert(rx_ws_.end(), rest.begin(), rest.end());
          if (!rx_ws_.empty()) parse_frames(on_text, on_bin, on_close);
        }
      } else {
        rx_ws_.insert(rx_ws_.end(), buf, buf + r);
        parse_frames(on_text, on_bin, on_close);
      }
    }
    flush_tx();
  }

  void close() {
#ifndef JVC_NO_TLS
    if (tls_init_) {
      mbedtls_ssl_free(&ssl_);
      mbedtls_ssl_config_free(&conf_);
      mbedtls_ctr_drbg_free(&ctr_drbg_);
      mbedtls_entropy_free(&entropy_);
      tls_init_ = false;
    }
#endif
    if (fd_ >= 0) { ::close(fd_); fd_ = -1; }
    use_tls_ = false; tcp_done_ = false; tls_done_ = false; ws_done_ = false;
    rx_http_.clear(); rx_ws_.clear(); tx_buf_.clear();
  }

private:
  int fd_ = -1;
  bool use_tls_ = false, tcp_done_ = false, tls_done_ = false, ws_done_ = false;
  std::string rx_http_;
  std::vector<uint8_t> rx_ws_, tx_buf_;
#ifndef JVC_NO_TLS
  bool tls_init_ = false;
  mbedtls_entropy_context entropy_{};
  mbedtls_ctr_drbg_context ctr_drbg_{};
  mbedtls_ssl_config conf_{};
  mbedtls_ssl_context ssl_{};
#endif

  int read_bytes(uint8_t* dst, size_t cap) {
#ifndef JVC_NO_TLS
    if (use_tls_) {
      int r = mbedtls_ssl_read(&ssl_, dst, cap);
      if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) return 0;
      return r <= 0 ? -1 : r;
    }
#endif
    ssize_t r = ::recv(fd_, dst, cap, 0);
    if (r > 0) return int(r);
    if (r == 0) return -1;
    return (errno == EAGAIN || errno == EWOULDBLOCK) ? 0 : -1;
  }

  void flush_tx() {
    size_t off = 0;
    while (off < tx_buf_.size()) {
#ifndef JVC_NO_TLS
      int w = use_tls_
        ? mbedtls_ssl_write(&ssl_, tx_buf_.data() + off, tx_buf_.size() - off)
        : int(::send(fd_, tx_buf_.data() + off, tx_buf_.size() - off, MSG_NOSIGNAL));
      if (use_tls_ && (w == MBEDTLS_ERR_SSL_WANT_READ || w == MBEDTLS_ERR_SSL_WANT_WRITE)) break;
#else
      ssize_t w = ::send(fd_, tx_buf_.data() + off, tx_buf_.size() - off, MSG_NOSIGNAL);
#endif
      if (!use_tls_ && w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
      if (w <= 0) { close(); return; }
      off += size_t(w);
    }
    if (off > 0) tx_buf_.erase(tx_buf_.begin(), tx_buf_.begin() + off);
  }

  template<typename OnText, typename OnBin, typename OnClose>
  void parse_frames(OnText&& on_text, OnBin&& on_bin, OnClose&& on_close) {
    while (rx_ws_.size() >= 2 && fd_ >= 0) {
      uint8_t opcode = rx_ws_[0] & 0x0F;
      bool masked = (rx_ws_[1] & 0x80) != 0;
      uint64_t plen = rx_ws_[1] & 0x7F;
      size_t pos = 2;
      if (plen == 126) {
        if (rx_ws_.size() < 4) return;
        plen = (uint64_t(rx_ws_[2]) << 8) | rx_ws_[3];
        pos = 4;
      } else if (plen == 127) {
        if (rx_ws_.size() < 10) return;
        plen = 0;
        for (int i = 0; i < 8; ++i) plen = (plen << 8) | rx_ws_[2 + i];
        pos = 10;
      }
      if (plen > 1048576) { close(); on_close(); return; }
      size_t need = pos + (masked ? 4 : 0) + size_t(plen);
      if (rx_ws_.size() < need) return;
      std::vector<uint8_t> payload(rx_ws_.begin() + pos + (masked ? 4 : 0), rx_ws_.begin() + need);
      if (masked) {
        const uint8_t* mk = rx_ws_.data() + pos;
        for (size_t i = 0; i < payload.size(); ++i) payload[i] ^= mk[i & 3];
      }
      rx_ws_.erase(rx_ws_.begin(), rx_ws_.begin() + need);
      if (opcode == 0x8) { close(); on_close(); return; }
      if (opcode == 0x9) {
        auto pong = build_ws_client_frame(0xA, payload.data(), payload.size());
        tx_buf_.insert(tx_buf_.end(), pong.begin(), pong.end());
      } else if (opcode == 0x1) {
        on_text(std::string(payload.begin(), payload.end()));
      } else if (opcode == 0x2) {
        on_bin(payload.data(), payload.size());
      }
    }
  }
};

// Lightweight non-blocking async HTTP/HTTPS JSON Webhook dispatcher.
class WebhookPoster {
  struct Job {
    int fd = -1;
    bool use_tls = false, tcp_done = false, tls_done = false;
    int64_t started_ms = 0;
    std::string req;
    size_t sent = 0;
#ifndef JVC_NO_TLS
    bool tls_init = false;
    mbedtls_entropy_context entropy{};
    mbedtls_ctr_drbg_context ctr_drbg{};
    mbedtls_ssl_config conf{};
    mbedtls_ssl_context ssl{};
#endif
  };
  std::vector<Job*> jobs_;

  static int64_t now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
  }
  static void destroy_job(Job* j) {
#ifndef JVC_NO_TLS
    if (j->tls_init) {
      mbedtls_ssl_free(&j->ssl); mbedtls_ssl_config_free(&j->conf);
      mbedtls_ctr_drbg_free(&j->ctr_drbg); mbedtls_entropy_free(&j->entropy);
    }
#endif
    if (j->fd >= 0) ::close(j->fd);
    delete j;
  }

public:
  ~WebhookPoster() { for (auto* j : jobs_) destroy_job(j); jobs_.clear(); }

  void enqueue(const std::string& url, const std::string& json_body, const std::string& secret = "") {
    if (url.empty() || jobs_.size() >= 6) return;
    ParsedUrl u;
    if (!parse_url(url, u)) return;
    NetAddr addr{};
    if (!resolve_host(u.host, u.port, addr)) return;
    int s = ::socket(addr.family, SOCK_STREAM, 0);
    if (s < 0) return;
    int fl = ::fcntl(s, F_GETFL, 0);
    if (fl >= 0) ::fcntl(s, F_SETFL, fl | O_NONBLOCK);
    int r = ::connect(s, reinterpret_cast<const sockaddr*>(&addr.ss), addr.len);
    if (r < 0 && errno != EINPROGRESS) { ::close(s); return; }

    auto* j = new Job();
    j->fd = s;
    j->use_tls = u.use_tls;
    j->started_ms = now_ms();
#ifndef JVC_NO_TLS
    if (u.use_tls) {
      static bool psa_done = false;
      if (!psa_done) { psa_crypto_init(); psa_done = true; }
      mbedtls_entropy_init(&j->entropy);
      mbedtls_ctr_drbg_init(&j->ctr_drbg);
      mbedtls_ssl_config_init(&j->conf);
      mbedtls_ssl_init(&j->ssl);
      j->tls_init = true;
      static const char* pers = "jvc-hook";
      if (mbedtls_ctr_drbg_seed(&j->ctr_drbg, mbedtls_entropy_func, &j->entropy,
          reinterpret_cast<const unsigned char*>(pers), std::strlen(pers)) != 0 ||
          mbedtls_ssl_config_defaults(&j->conf, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) {
        destroy_job(j); return;
      }
      mbedtls_ssl_conf_authmode(&j->conf, MBEDTLS_SSL_VERIFY_NONE);
      mbedtls_ssl_conf_rng(&j->conf, mbedtls_ctr_drbg_random, &j->ctr_drbg);
      if (mbedtls_ssl_setup(&j->ssl, &j->conf) != 0) { destroy_job(j); return; }
      if (!u.host.empty()) mbedtls_ssl_set_hostname(&j->ssl, u.host.c_str());
      mbedtls_ssl_set_bio(&j->ssl, &j->fd, mbed_fd_send, mbed_fd_recv, nullptr);
    } else {
      j->tls_done = true;
    }
#else
    if (u.use_tls) { destroy_job(j); return; }
    j->tls_done = true;
#endif
    j->req = "POST " + u.path + " HTTP/1.1\r\nHost: " + u.host +
             (u.port != 80 && u.port != 443 ? (":" + std::to_string(u.port)) : "") + "\r\n"
             "Content-Type: application/json\r\nUser-Agent: JioSpidown-Voice/1.0 (marufagul)\r\n"
             "X-JioSpidown-Origin: marufagul/jiospidown\r\n";
    if (!secret.empty()) {
      std::string ts = std::to_string(static_cast<long long>(::time(nullptr)));
      j->req += "X-JioSpidown-Signature: t=" + ts + ",v1=" + hmac_sha256_hex(secret, ts + "." + json_body) + "\r\n";
    }
    j->req += "Content-Length: " + std::to_string(json_body.size()) + "\r\nConnection: close\r\n\r\n" + json_body;
    jobs_.push_back(j);
  }

  void step() {
    int64_t t = now_ms();
    for (size_t i = 0; i < jobs_.size();) {
      Job* j = jobs_[i];
      bool drop = (t - j->started_ms > 4500);
      if (!drop && !j->tcp_done) {
        pollfd p{ j->fd, POLLOUT, 0 };
        if (::poll(&p, 1, 0) > 0) {
          int err = 0; socklen_t el = sizeof(err);
          if (::getsockopt(j->fd, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) drop = true;
          else j->tcp_done = true;
        }
      }
#ifndef JVC_NO_TLS
      if (!drop && j->tcp_done && j->use_tls && !j->tls_done) {
        int r = mbedtls_ssl_handshake(&j->ssl);
        if (r == 0) j->tls_done = true;
        else if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) drop = true;
      }
#endif
      if (!drop && j->tcp_done && j->tls_done) {
        while (j->sent < j->req.size()) {
#ifndef JVC_NO_TLS
          int w = j->use_tls
            ? mbedtls_ssl_write(&j->ssl, reinterpret_cast<const unsigned char*>(j->req.data() + j->sent), j->req.size() - j->sent)
            : int(::send(j->fd, j->req.data() + j->sent, j->req.size() - j->sent, MSG_NOSIGNAL));
          if (j->use_tls && (w == MBEDTLS_ERR_SSL_WANT_READ || w == MBEDTLS_ERR_SSL_WANT_WRITE)) break;
#else
          ssize_t w = ::send(j->fd, j->req.data() + j->sent, j->req.size() - j->sent, MSG_NOSIGNAL);
#endif
          if (!j->use_tls && w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
          if (w <= 0) { drop = true; break; }
          j->sent += size_t(w);
        }
        if (j->sent >= j->req.size()) {
          // Non-blocking drain once before closing cleanly
          char tmp[128];
          ssize_t dr = 0;
#ifndef JVC_NO_TLS
          if (!j->use_tls) dr = ::recv(j->fd, tmp, sizeof(tmp), 0);
          else { (void)dr; mbedtls_ssl_close_notify(&j->ssl); }
#else
          dr = ::recv(j->fd, tmp, sizeof(tmp), 0); (void)dr;
#endif
          drop = true;
        }
      }
      if (drop) {
        destroy_job(j);
        jobs_.erase(jobs_.begin() + i);
      } else {
        ++i;
      }
    }
  }
};

} // namespace jvc

// ws_tls.hpp — Mbed TLS 3.6 wrapper for wss:// WebSocket server (RFC 6455) and upstream SIP TLS.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include "crypto.hpp"
#include "dns_min.hpp"

#include <arpa/inet.h>
#include <cerrno>
#include <cstdint>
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
      if (mbedtls_ctr_drbg_seed(&ctr_drbg_, mbedtls_entropy_func, &entropy_,
          reinterpret_cast<const unsigned char*>(pers), std::strlen(pers)) != 0) return false;
      if (mbedtls_x509_crt_parse_file(&srvcert_, cert_path.c_str()) != 0) return false;
      if (mbedtls_pk_parse_keyfile(&pkey_, key_path.c_str(), nullptr, mbedtls_ctr_drbg_random, &ctr_drbg_) != 0) return false;
      if (mbedtls_ssl_config_defaults(&conf_, MBEDTLS_SSL_IS_SERVER, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) return false;
      mbedtls_ssl_conf_rng(&conf_, mbedtls_ctr_drbg_random, &ctr_drbg_);
      mbedtls_ssl_conf_ca_chain(&conf_, srvcert_.next, nullptr);
      if (mbedtls_ssl_conf_own_cert(&conf_, &srvcert_, &pkey_) != 0) return false;
    }
#else
    (void)cert_path; (void)key_path;
#endif

    int s = ::socket(AF_INET6, SOCK_STREAM, 0);
    bool v6 = true;
    if (s < 0) { s = ::socket(AF_INET, SOCK_STREAM, 0); v6 = false; }
    if (s < 0) return false;
    int one = 1, zero = 0;
    ::setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    if (v6) ::setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof(zero));
    int fl = ::fcntl(s, F_GETFL, 0);
    if (fl >= 0) ::fcntl(s, F_SETFL, fl | O_NONBLOCK);

    if (v6) {
      sockaddr_in6 a6{}; a6.sin6_family = AF_INET6; a6.sin6_port = htons(port);
      if (::bind(s, reinterpret_cast<sockaddr*>(&a6), sizeof(a6)) != 0) { ::close(s); return false; }
    } else {
      sockaddr_in a4{}; a4.sin_family = AF_INET; a4.sin_port = htons(port);
      if (::bind(s, reinterpret_cast<sockaddr*>(&a4), sizeof(a4)) != 0) { ::close(s); return false; }
    }
    if (::listen(s, 8) != 0) { ::close(s); return false; }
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

} // namespace jvc

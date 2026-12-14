// engine.hpp — JioSpidown Voice Core: SIP Registrar, B2BUA, Upstream Jio/SIP Trunk, & Media Bridge.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include "codec.hpp"
#include "crypto.hpp"
#include "dns_min.hpp"
#include "json_min.hpp"
#include "rtp.hpp"
#include "sip_proto.hpp"
#include "ws_tls.hpp"

#include <arpa/inet.h>
#include <chrono>
#include <ctime>
#include <deque>
#include <fcntl.h>
#include <map>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sstream>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace jvc {

struct ExtAccount {
  std::string ext;
  std::string label;
  std::string secret;
};

struct RegBinding {
  std::string ext;
  std::string contact_uri;
  std::string user_agent;
  NetAddr addr{};
  int64_t expires_at = 0;
};

struct TrunkConfig {
  std::string mode = "none"; // "none" | "hgw" | "sip"
  std::string host;
  uint16_t port = 5060;
  std::string transport = "udp"; // "udp" | "tcp" | "tls"
  std::string user;
  std::string password;
  std::string domain;
  std::string realm;
  std::string outbound_proxy;
  std::string user_agent = "JUICEJFV-1.4.11";
  std::string instance_id;
  bool verify_tls = false;
};

struct CoreConfig {
  uint16_t sip_port = 5060;
  uint16_t ws_port = 9444;
  uint16_t rtp_min = 18000;
  uint16_t rtp_max = 18200;
  std::string tls_cert = "/etc/jiospidown/tls.crt";
  std::string tls_key  = "/etc/jiospidown/tls.key";
  bool ws_use_tls = true;
  std::string ws_token;
  std::string lan_ip = "192.168.1.1";
  std::vector<ExtAccount> extensions;
  TrunkConfig trunk;

  struct AiConfig {
    bool enabled = false;
    std::string provider = "none"; // "none" | "openai" | "elevenlabs" | "gemini"
    std::string api_key;
    std::string model;
    std::string agent_id;
    std::string voice = "alloy";
    std::string system_prompt;
    std::string ws_url;            // optional test / self-hosted endpoint override
    int answer_after_s = 6;
    std::string mode = "assistant"; // "assistant" | "screen"
  } ai;

  struct RecordConfig {
    bool enabled = false;
    std::string dir;
    int max_mb = 200;
    int max_files = 100;
  } record;

  struct WebhookConfig {
    bool enabled = false;
    std::string url;
    std::string secret;
  } webhook;
};

enum class LegKind { None, Browser, SipExt, Trunk, AiBot };

struct OutInvite {
  std::string call_id;
  std::string from_tag;
  std::string branch;
  std::string contact_uri;
  std::string ext;
  NetAddr remote{};
  int cseq = 1;
  bool via_trunk = false;
  bool answered = false;
  std::string to_tag;
};

struct ActiveCall {
  std::string id;
  std::string state = "idle"; // idle | ringing | active
  std::string direction;      // out | in | intercom
  std::string remote_num;
  std::string ext_used;
  int64_t created_ms = 0;
  int64_t answered_ms = 0;

  LegKind a_kind = LegKind::None;
  LegKind b_kind = LegKind::None;

  // Leg A SIP dialog + RTP (when A is SipExt or Trunk)
  SipMsg a_inv_req;
  NetAddr a_sig_addr{};
  std::string a_to_tag;
  std::string a_contact;
  bool a_via_trunk = false;
  RtpLeg rtp_a;

  // Leg B SIP out-invites + RTP
  std::vector<OutInvite> b_invites;
  OutInvite b_win;
  RtpLeg rtp_b;

  // Browser PCM16 16kHz outbound queue -> SIP
  std::deque<std::vector<int16_t>> browser_mic_q;
  bool muted = false;
  int32_t dtmf_count = 0;
};

class UpstreamStream {
public:
  ~UpstreamStream() { close(); }

  bool connect_to(const NetAddr& addr, const std::string& host_sni, bool use_tls) {
    close();
    use_tls_ = use_tls;
    fd_ = ::socket(addr.family, SOCK_STREAM, 0);
    if (fd_ < 0) return false;
    int fl = ::fcntl(fd_, F_GETFL, 0);
    if (fl >= 0) ::fcntl(fd_, F_SETFL, fl | O_NONBLOCK);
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
      static const char* pers = "jvc-trunk";
      if (mbedtls_ctr_drbg_seed(&ctr_drbg_, mbedtls_entropy_func, &entropy_,
          reinterpret_cast<const unsigned char*>(pers), std::strlen(pers)) != 0) { close(); return false; }
      if (mbedtls_ssl_config_defaults(&conf_, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) { close(); return false; }
      mbedtls_ssl_conf_authmode(&conf_, MBEDTLS_SSL_VERIFY_NONE);
      mbedtls_ssl_conf_rng(&conf_, mbedtls_ctr_drbg_random, &ctr_drbg_);
      if (mbedtls_ssl_setup(&ssl_, &conf_) != 0) { close(); return false; }
      if (!host_sni.empty()) mbedtls_ssl_set_hostname(&ssl_, host_sni.c_str());
      mbedtls_ssl_set_bio(&ssl_, &fd_, mbed_fd_send, mbed_fd_recv, nullptr);
    } else {
      tls_ready_ = true;
    }
#else
    (void)host_sni;
    tls_ready_ = true;
#endif
    return true;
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
    tcp_ready_ = false;
    tls_ready_ = false;
    rx_.clear();
    tx_.clear();
  }

  bool is_open() const { return fd_ >= 0; }
  bool is_ready() const { return fd_ >= 0 && tcp_ready_ && tls_ready_; }
  void queue_send(const std::string& s) { tx_.append(s); }

  template<typename OnMsg>
  void step(OnMsg&& on_msg) {
    if (fd_ < 0) return;
    if (!tcp_ready_) {
      pollfd p{ fd_, POLLOUT, 0 };
      if (::poll(&p, 1, 0) <= 0) return;
      int err = 0; socklen_t el = sizeof(err);
      if (::getsockopt(fd_, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) { close(); return; }
      tcp_ready_ = true;
    }
#ifndef JVC_NO_TLS
    if (use_tls_ && !tls_ready_) {
      int r = mbedtls_ssl_handshake(&ssl_);
      if (r == 0) tls_ready_ = true;
      else if (r != MBEDTLS_ERR_SSL_WANT_READ && r != MBEDTLS_ERR_SSL_WANT_WRITE) { close(); return; }
      else return;
    }
#endif
    // Flush TX
    while (!tx_.empty()) {
#ifndef JVC_NO_TLS
      int w = use_tls_
        ? mbedtls_ssl_write(&ssl_, reinterpret_cast<const unsigned char*>(tx_.data()), tx_.size())
        : int(::send(fd_, tx_.data(), tx_.size(), MSG_NOSIGNAL));
      if (use_tls_ && (w == MBEDTLS_ERR_SSL_WANT_READ || w == MBEDTLS_ERR_SSL_WANT_WRITE)) break;
#else
      ssize_t w = ::send(fd_, tx_.data(), tx_.size(), MSG_NOSIGNAL);
#endif
      if (!use_tls_ && w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
      if (w <= 0) { close(); return; }
      tx_.erase(0, size_t(w));
    }

    // Read RX
    char buf[4096];
    for (int k = 0; k < 8 && fd_ >= 0; ++k) {
#ifndef JVC_NO_TLS
      int r = use_tls_
        ? mbedtls_ssl_read(&ssl_, reinterpret_cast<unsigned char*>(buf), sizeof(buf))
        : int(::recv(fd_, buf, sizeof(buf), 0));
      if (use_tls_ && (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE)) break;
#else
      ssize_t r = ::recv(fd_, buf, sizeof(buf), 0);
#endif
      if (!use_tls_ && r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
      if (r <= 0) { close(); return; }
      rx_.append(buf, size_t(r));
    }
    while (size_t n = sip_message_complete_len(rx_)) {
      std::string one = rx_.substr(0, n);
      rx_.erase(0, n);
      SipMsg msg;
      if (parse_sip_msg(one, msg)) on_msg(msg);
    }
  }

private:
  int fd_ = -1;
  bool use_tls_ = false;
  bool tcp_ready_ = false;
  bool tls_ready_ = false;
  std::string rx_;
  std::string tx_;
#ifndef JVC_NO_TLS
  bool tls_init_ = false;
  mbedtls_entropy_context entropy_{};
  mbedtls_ctr_drbg_context ctr_drbg_{};
  mbedtls_ssl_config conf_{};
  mbedtls_ssl_context ssl_{};
#endif
};

class VoiceEngine {
public:
  VoiceEngine(std::string cfg_path, std::string status_path, std::string calls_path)
    : cfg_path_(std::move(cfg_path)), status_path_(std::move(status_path)), calls_path_(std::move(calls_path)) {}

  ~VoiceEngine() { stop(); }

  bool start(const CoreConfig* override_cfg = nullptr) {
    started_ms_ = now_ms();
    if (override_cfg) cfg_ = *override_cfg;
    else if (!reload_config()) return false;

    // Bind local SIP UDP socket
    sip_udp_fd_ = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (sip_udp_fd_ < 0) return false;
    int one = 1;
    ::setsockopt(sip_udp_fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    int fl = ::fcntl(sip_udp_fd_, F_GETFL, 0);
    if (fl >= 0) ::fcntl(sip_udp_fd_, F_SETFL, fl | O_NONBLOCK);
    sockaddr_in a4{}; a4.sin_family = AF_INET; a4.sin_port = htons(cfg_.sip_port);
    if (::bind(sip_udp_fd_, reinterpret_cast<sockaddr*>(&a4), sizeof(a4)) != 0) {
      ::close(sip_udp_fd_); sip_udp_fd_ = -1; return false;
    }
    socklen_t al = sizeof(a4);
    if (::getsockname(sip_udp_fd_, reinterpret_cast<sockaddr*>(&a4), &al) == 0)
      bound_sip_port_ = ntohs(a4.sin_port);
    else bound_sip_port_ = cfg_.sip_port;

    if (cfg_.ws_port > 0 || !cfg_.ws_token.empty()) {
      ws_ok_ = ws_.start(cfg_.ws_port, cfg_.tls_cert, cfg_.tls_key, cfg_.ws_token, cfg_.ws_use_tls);
      bound_ws_port_ = ws_.bound_port();
    }

    init_trunk();
    write_status();
    return true;
  }

  void stop() {
    if (call_.state != "idle") hangup_call("ended");
    ws_.stop();
    trunk_stream_.close();
    if (sip_udp_fd_ >= 0) { ::close(sip_udp_fd_); sip_udp_fd_ = -1; }
  }

  uint16_t sip_port() const { return bound_sip_port_; }
  uint16_t ws_port() const  { return bound_ws_port_; }
  bool trunk_registered() const { return trunk_reg_ok_; }
  const ActiveCall& active_call() const { return call_; }
  size_t registered_count() const { return regs_.size(); }

  void request_reload() { reload_requested_ = true; }

  void step(int poll_ms = 10) {
    int64_t t = now_ms();
    if (reload_requested_ || (t - last_cfg_chk_ms_ >= 1500 && !cfg_path_.empty())) {
      reload_requested_ = false;
      last_cfg_chk_ms_ = t;
      check_config_mtime();
    }

    // 1. Poll SIP UDP socket
    for (int k = 0; k < 16 && sip_udp_fd_ >= 0; ++k) {
      char buf[8192];
      NetAddr from{}; from.len = sizeof(from.ss);
      ssize_t r = ::recvfrom(sip_udp_fd_, buf, sizeof(buf), 0, reinterpret_cast<sockaddr*>(&from.ss), &from.len);
      if (r <= 0) break;
      from.family = from.ss.ss_family;
      bool is_trunk = (cfg_.trunk.mode != "none" && cfg_.trunk.transport == "udp" &&
                       trunk_addr_.family != AF_UNSPEC &&
                       from.ip_str() == trunk_addr_.ip_str() && from.port() == trunk_addr_.port());
      SipMsg msg;
      if (parse_sip_msg(std::string(buf, size_t(r)), msg)) on_sip_msg(msg, from, is_trunk);
    }

    // 2. Poll Upstream TCP/TLS SIP trunk stream
    if (cfg_.trunk.mode != "none" && !cfg_.trunk.host.empty() && cfg_.trunk.transport != "udp") {
      if (!trunk_stream_.is_open() && t >= next_trunk_retry_ms_) {
        init_trunk();
      }
      trunk_stream_.step([&](const SipMsg& m) { on_sip_msg(m, trunk_addr_, true); });
      if (trunk_stream_.is_ready() && trunk_need_reg_ && t >= next_trunk_reg_ms_) {
        send_trunk_register(false);
      }
    } else if (cfg_.trunk.mode != "none" && !cfg_.trunk.host.empty() && trunk_need_reg_ && t >= next_trunk_reg_ms_) {
      if (trunk_addr_.family == AF_UNSPEC) resolve_host(cfg_.trunk.host, cfg_.trunk.port, trunk_addr_);
      if (trunk_addr_.family != AF_UNSPEC) send_trunk_register(false);
      else next_trunk_reg_ms_ = t + 10000;
    }

    // 3. Step WebSocket server (commands + browser 16kHz PCM audio)
    ws_.step(
      [&](const std::string& txt) { on_ws_text(txt); },
      [&](const int16_t* pcm, size_t n) { on_ws_audio(pcm, n); },
      [&]() {
        if ((call_.a_kind == LegKind::Browser || call_.b_kind == LegKind::Browser) && call_.state != "idle")
          hangup_call("ended");
      }
    );

    // 3B. Check AI auto-answer timer, step outbound AI WebSocket & webhooks
    if (call_.state == "ringing" && call_.a_kind != LegKind::Browser &&
        cfg_.ai.enabled && cfg_.ai.provider != "none" && !ai_ws_.is_open() &&
        (t - call_.created_ms) >= int64_t(std::max(0, cfg_.ai.answer_after_s)) * 1000) {
      answer_ai_call();
    }
    step_ai_ws();
    webhooks_.step();

    // 4. Bridge RTP packets + 20ms pacing + WAV recording
    pump_media(t);

    // 5. Prune expired registrations & write status periodically
    if (t - last_prune_ms_ >= 2000) {
      last_prune_ms_ = t;
      int64_t sec = t / 1000;
      for (size_t i = 0; i < regs_.size();) {
        if (regs_[i].expires_at <= sec) regs_.erase(regs_.begin() + i);
        else ++i;
      }
      if (t - last_status_ms_ >= 4000) write_status();
    }

    // Wait briefly cleanly on main UDP/listen if idle
    if (poll_ms > 0 && sip_udp_fd_ >= 0) {
      pollfd pfds[2]{};
      int nf = 0;
      pfds[nf++] = { sip_udp_fd_, POLLIN, 0 };
      if (call_.state == "active" && call_.rtp_a.fd >= 0) pfds[nf++] = { call_.rtp_a.fd, POLLIN, 0 };
      ::poll(pfds, nf, (call_.state == "active") ? 4 : poll_ms);
    }
  }

  // Direct programmatic helpers for unit/integration tests
  bool browser_dial(const std::string& target) { return start_browser_call(target); }
  bool browser_answer() { return answer_browser_call(); }
  void browser_hangup() { hangup_call("ended"); }

private:
  std::string cfg_path_, status_path_, calls_path_;
  time_t cfg_mtime_ = 0;
  bool reload_requested_ = false;
  CoreConfig cfg_;

  int sip_udp_fd_ = -1;
  uint16_t bound_sip_port_ = 0;
  WsServer ws_;
  bool ws_ok_ = false;
  uint16_t bound_ws_port_ = 0;

  std::vector<RegBinding> regs_;
  std::map<std::string, int64_t> nonces_;

  // Trunk state
  NetAddr trunk_addr_{};
  UpstreamStream trunk_stream_;
  bool trunk_need_reg_ = false;
  bool trunk_reg_ok_ = false;
  int trunk_code_ = 0;
  std::string trunk_reason_;
  std::string trunk_reg_cid_;
  int trunk_cseq_ = 1;
  std::string trunk_realm_, trunk_nonce_, trunk_qop_;
  int64_t next_trunk_reg_ms_ = 0;
  int64_t next_trunk_retry_ms_ = 0;
  bool trunk_inv_auth_retried_ = false;

  ActiveCall call_;
  int64_t started_ms_ = 0;
  int64_t last_cfg_chk_ms_ = 0;
  int64_t last_prune_ms_ = 0;
  int64_t last_status_ms_ = 0;
  int64_t last_rtp_tx_ms_ = 0;

  // Milestone 4: WAV recording, AI Call Assistant WebSocket & Webhooks
  WavRecorder recorder_;
  std::string current_rec_file_;
  bool ai_handled_ = false;
  WsClient ai_ws_;
  bool ai_session_init_ = false;
  std::deque<uint8_t> ai_rx_ulaw_q_;
  std::deque<int16_t> ai_rx_pcm8_q_;
  WebhookPoster webhooks_;

  static int64_t now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
  }

  std::string local_ip_for(const NetAddr& peer) const {
    if (peer.family == AF_INET) {
      int s = ::socket(AF_INET, SOCK_DGRAM, 0);
      if (s >= 0) {
        if (::connect(s, reinterpret_cast<const sockaddr*>(&peer.ss), peer.len) == 0) {
          sockaddr_in loc{}; socklen_t ll = sizeof(loc);
          if (::getsockname(s, reinterpret_cast<sockaddr*>(&loc), &ll) == 0) {
            char buf[INET_ADDRSTRLEN]{};
            ::inet_ntop(AF_INET, &loc.sin_addr, buf, sizeof(buf));
            ::close(s);
            if (buf[0]) return buf;
          }
        }
        ::close(s);
      }
    }
    return cfg_.lan_ip.empty() ? "127.0.0.1" : cfg_.lan_ip;
  }

  const ExtAccount* find_ext(const std::string& ext) const {
    for (const auto& e : cfg_.extensions) if (e.ext == ext) return &e;
    return nullptr;
  }

  std::vector<RegBinding> bindings_for(const std::string& ext) const {
    std::vector<RegBinding> out;
    int64_t sec = now_ms() / 1000;
    for (const auto& b : regs_) if (b.ext == ext && b.expires_at > sec) out.push_back(b);
    return out;
  }

  bool reload_config() {
    if (cfg_path_.empty()) return true;
    struct stat st{};
    if (::stat(cfg_path_.c_str(), &st) == 0) cfg_mtime_ = st.st_mtime;
    std::string raw = read_file_str(cfg_path_);
    if (raw.empty()) return false;
    Json root;
    if (!parse_json(raw, root)) return false;

    CoreConfig nc;
    nc.ws_token = root.str_or("ws_token", cfg_.ws_token);
    if (auto* p = root.find("prefs")) {
      int sp = int(p->int_or("sip_port", 5060));
      if (sp >= 0 && sp <= 65535) nc.sip_port = uint16_t(sp);
      int wp = int(p->int_or("ws_port", 9444));
      if (wp > 0 && wp <= 65535) nc.ws_port = uint16_t(wp);
      nc.lan_ip = p->str_or("gateway_host", "");
      if (nc.lan_ip.empty()) nc.lan_ip = p->str_or("lan_ip", "192.168.1.1");
      nc.tls_cert = p->str_or("tls_cert", "/etc/jiospidown/tls.crt");
      nc.tls_key  = p->str_or("tls_key", "/etc/jiospidown/tls.key");
      nc.ws_use_tls = p->bool_or("ws_use_tls", true);
    }
    if (auto* exts = root.find("extensions"); exts && exts->kind == Json::Arr) {
      for (const auto& it : exts->arr) {
        std::string e = it.str_or("ext");
        if (!e.empty()) nc.extensions.push_back({ e, it.str_or("label"), it.str_or("secret") });
      }
    }
    if (auto* tr = root.find("trunk")) {
      nc.trunk.mode = tr->str_or("mode", "none");
      nc.trunk.host = tr->str_or("host");
      nc.trunk.port = uint16_t(tr->int_or("port", nc.trunk.mode == "hgw" ? 5068 : 5060));
      nc.trunk.transport = tr->str_or("transport", nc.trunk.mode == "hgw" ? "tls" : "udp");
      nc.trunk.user = tr->str_or("user");
      nc.trunk.password = tr->str_or("password");
      nc.trunk.domain = tr->str_or("domain");
      nc.trunk.realm = tr->str_or("realm");
      nc.trunk.outbound_proxy = tr->str_or("outbound_proxy");
      nc.trunk.user_agent = tr->str_or("user_agent", "JUICEJFV-1.4.11");
      nc.trunk.instance_id = tr->str_or("instance_id");
    }
    if (auto* ai = root.find("ai")) {
      nc.ai.enabled = ai->bool_or("enabled", false);
      nc.ai.provider = ai->str_or("provider", "none");
      nc.ai.api_key = ai->str_or("api_key");
      nc.ai.model = ai->str_or("model");
      nc.ai.agent_id = ai->str_or("agent_id");
      nc.ai.voice = ai->str_or("voice", "alloy");
      nc.ai.system_prompt = ai->str_or("system_prompt");
      nc.ai.ws_url = ai->str_or("ws_url");
      nc.ai.answer_after_s = int(ai->int_or("answer_after_s", 6));
      nc.ai.mode = ai->str_or("mode", "assistant");
    }
    if (auto* rec = root.find("record")) {
      nc.record.enabled = rec->bool_or("enabled", false);
      nc.record.dir = rec->str_or("dir");
      nc.record.max_mb = int(rec->int_or("max_mb", 200));
      nc.record.max_files = int(rec->int_or("max_files", 100));
    }
    if (auto* wh = root.find("webhook")) {
      nc.webhook.enabled = wh->bool_or("enabled", false);
      nc.webhook.url = wh->str_or("url");
      nc.webhook.secret = wh->str_or("secret");
    }
    bool trunk_changed = (nc.trunk.mode != cfg_.trunk.mode || nc.trunk.host != cfg_.trunk.host ||
                          nc.trunk.port != cfg_.trunk.port || nc.trunk.transport != cfg_.trunk.transport ||
                          nc.trunk.user != cfg_.trunk.user || nc.trunk.password != cfg_.trunk.password);
    if (!nc.ws_token.empty()) ws_.set_token(nc.ws_token);
    cfg_ = std::move(nc);
    if (trunk_changed && sip_udp_fd_ >= 0) init_trunk();
    return true;
  }

  void check_config_mtime() {
    struct stat st{};
    if (::stat(cfg_path_.c_str(), &st) == 0 && st.st_mtime != cfg_mtime_) {
      reload_config();
      write_status();
    }
  }

  void init_trunk() {
    trunk_stream_.close();
    trunk_reg_ok_ = false;
    trunk_code_ = 0;
    trunk_reason_.clear();
    trunk_addr_ = NetAddr{};
    trunk_need_reg_ = false;
    if (cfg_.trunk.mode == "none" || cfg_.trunk.host.empty()) return;

    std::string target_host = cfg_.trunk.outbound_proxy.empty() ? cfg_.trunk.host : cfg_.trunk.outbound_proxy;
    if (!resolve_host(target_host, cfg_.trunk.port, trunk_addr_)) {
      trunk_reason_ = "DNS failed";
      next_trunk_retry_ms_ = now_ms() + 10000;
      return;
    }
    if (cfg_.trunk.transport != "udp") {
      bool use_tls = (cfg_.trunk.transport == "tls");
      if (!trunk_stream_.connect_to(trunk_addr_, cfg_.trunk.host, use_tls)) {
        trunk_reason_ = "Connect failed";
        next_trunk_retry_ms_ = now_ms() + 5000;
        return;
      }
    }
    if (!cfg_.trunk.user.empty()) {
      trunk_need_reg_ = true;
      trunk_reg_cid_ = random_hex(8) + "@jiospidown";
      next_trunk_reg_ms_ = now_ms();
    } else if (cfg_.trunk.mode == "hgw") {
      // Passive/relay mode to local JUICE gateway without credentials
      trunk_reg_ok_ = true;
      trunk_code_ = 200;
      trunk_reason_ = "JUICE gateway linked";
    }
  }

  void send_sip(const std::string& raw, const NetAddr& to, bool via_trunk) {
    if (via_trunk && cfg_.trunk.transport != "udp") {
      trunk_stream_.queue_send(raw);
      return;
    }
    if (sip_udp_fd_ >= 0 && to.family != AF_UNSPEC) {
      ::sendto(sip_udp_fd_, raw.data(), raw.size(), 0, reinterpret_cast<const sockaddr*>(&to.ss), to.len);
    }
  }

  std::string issue_nonce() {
    std::string n = random_hex(12);
    nonces_[n] = (now_ms() / 1000) + 120;
    if (nonces_.size() > 64) {
      int64_t sec = now_ms() / 1000;
      for (auto it = nonces_.begin(); it != nonces_.end();) {
        if (it->second <= sec) it = nonces_.erase(it);
        else ++it;
      }
    }
    return n;
  }

  bool verify_ext_auth(const SipMsg& req, const ExtAccount*& matched_acc) {
    std::string auth = req.get("authorization");
    if (auth.empty()) return false;
    auto kv = parse_digest_kv(auth);
    std::string user = kv["username"];
    std::string nonce = kv["nonce"];
    auto it = nonces_.find(nonce);
    if (it == nonces_.end() || it->second <= now_ms() / 1000) return false;
    const ExtAccount* acc = find_ext(user);
    if (!acc) return false;
    std::string uri = kv["uri"].empty() ? req.uri : kv["uri"];
    std::string expected = sip_digest_response(user, kv["realm"].empty() ? "jiospidown" : kv["realm"],
                                               acc->secret, req.method, uri, nonce, kv["qop"], kv["nc"], kv["cnonce"]);
    if (!const_time_eq(lower_str(expected), lower_str(kv["response"]))) return false;
    matched_acc = acc;
    return true;
  }

  void send_trunk_register(bool with_auth) {
    if (trunk_addr_.family == AF_UNSPEC) return;
    std::string dom = !cfg_.trunk.domain.empty() ? cfg_.trunk.domain : cfg_.trunk.host;
    std::string lip = local_ip_for(trunk_addr_);
    std::string uri = "sip:" + dom;
    std::string user = cfg_.trunk.user;
    std::string id_uri = "<sip:" + user + "@" + dom + ">";
    std::string tr_tag = cfg_.trunk.transport == "tls" ? ";transport=tls" : (cfg_.trunk.transport == "tcp" ? ";transport=tcp" : "");
    std::string contact = "<sip:" + user + "@" + lip + ":" + std::to_string(bound_sip_port_) + tr_tag + ">";
    if (!cfg_.trunk.instance_id.empty()) {
      contact += ";+sip.instance=\"<urn:uuid:" + cfg_.trunk.instance_id + ">\"";
    } else if (cfg_.trunk.mode == "hgw") {
      contact += ";+u.jio.jfv;+g.3gpp.icsi-ref=\"urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel\"";
    }
    int cseq = ++trunk_cseq_;
    std::ostringstream oss;
    oss << "REGISTER " << uri << " SIP/2.0\r\n"
        << "Via: SIP/2.0/" << (cfg_.trunk.transport == "tls" ? "TLS" : cfg_.trunk.transport == "tcp" ? "TCP" : "UDP")
        << " " << lip << ":" << bound_sip_port_ << ";rport;branch=z9hG4bK" << random_hex(6) << "\r\n"
        << "Max-Forwards: 70\r\n"
        << "From: " << id_uri << ";tag=" << random_hex(5) << "\r\n"
        << "To: " << id_uri << "\r\n"
        << "Call-ID: " << trunk_reg_cid_ << "\r\n"
        << "CSeq: " << cseq << " REGISTER\r\n"
        << "Contact: " << contact << "\r\n"
        << "Expires: 300\r\n"
        << "User-Agent: " << (cfg_.trunk.user_agent.empty() ? VOICE_CORE_UA : cfg_.trunk.user_agent) << "\r\n";
    if (cfg_.trunk.mode == "hgw") {
      oss << "P-Access-Network-Info: IEEE-802.11\r\n"
          << "P-Preferred-Identity: " << id_uri << "\r\n";
    }
    if (with_auth && !trunk_nonce_.empty()) {
      std::string nc = "00000001", cnonce = random_hex(4);
      std::string qop = trunk_qop_.find("auth") != std::string::npos ? "auth" : "";
      std::string rlm = trunk_realm_.empty() ? (!cfg_.trunk.realm.empty() ? cfg_.trunk.realm : dom) : trunk_realm_;
      std::string resp = sip_digest_response(user, rlm, cfg_.trunk.password, "REGISTER", uri, trunk_nonce_, qop, nc, cnonce);
      oss << "Authorization: Digest username=\"" << user << "\", realm=\"" << rlm
          << "\", nonce=\"" << trunk_nonce_ << "\", uri=\"" << uri << "\", response=\"" << resp << "\", algorithm=MD5";
      if (!qop.empty()) oss << ", qop=auth, nc=" << nc << ", cnonce=\"" << cnonce << "\"";
      oss << "\r\n";
    }
    oss << "Content-Length: 0\r\n\r\n";
    next_trunk_reg_ms_ = now_ms() + 180000;
    send_sip(oss.str(), trunk_addr_, true);
  }

  void send_trunk_invite(OutInvite& inv, const std::string& target, const std::string& sdp, bool with_auth) {
    std::string lip = local_ip_for(trunk_addr_);
    std::string dom = !cfg_.trunk.domain.empty() ? cfg_.trunk.domain : (!cfg_.trunk.realm.empty() ? cfg_.trunk.realm : cfg_.trunk.host);
    std::string user = cfg_.trunk.user.empty() ? "jiospidown" : cfg_.trunk.user;
    std::string id_uri = "<sip:" + user + "@" + dom + ">";
    std::string req_uri = "sip:" + target + "@" + dom;
    std::string tr_tag = cfg_.trunk.transport == "tls" ? ";transport=tls" : (cfg_.trunk.transport == "tcp" ? ";transport=tcp" : "");
    inv.contact_uri = "sip:" + user + "@" + lip + ":" + std::to_string(bound_sip_port_) + tr_tag;
    if (inv.call_id.empty()) inv.call_id = random_hex(8) + "@jiospidown";
    if (inv.from_tag.empty()) inv.from_tag = random_hex(6);
    inv.branch = "z9hG4bK" + random_hex(6);
    inv.cseq = ++trunk_cseq_;
    inv.via_trunk = true;
    inv.remote = trunk_addr_;
    std::ostringstream oss;
    oss << "INVITE " << req_uri << " SIP/2.0\r\n"
        << "Via: SIP/2.0/" << (cfg_.trunk.transport == "tls" ? "TLS" : cfg_.trunk.transport == "tcp" ? "TCP" : "UDP")
        << " " << lip << ":" << bound_sip_port_ << ";rport;branch=" << inv.branch << "\r\n"
        << "Max-Forwards: 70\r\n"
        << "From: " << id_uri << ";tag=" << inv.from_tag << "\r\n"
        << "To: <" << req_uri << ">\r\n"
        << "Call-ID: " << inv.call_id << "\r\n"
        << "CSeq: " << inv.cseq << " INVITE\r\n"
        << "Contact: <" << inv.contact_uri << ">\r\n"
        << "User-Agent: " << (cfg_.trunk.user_agent.empty() ? VOICE_CORE_UA : cfg_.trunk.user_agent) << "\r\n";
    if (cfg_.trunk.mode == "hgw") {
      oss << "P-Access-Network-Info: IEEE-802.11\r\n"
          << "P-Preferred-Identity: " << id_uri << "\r\n";
    }
    if (with_auth && !trunk_nonce_.empty()) {
      std::string nc = "00000001", cnonce = random_hex(4);
      std::string qop = trunk_qop_.find("auth") != std::string::npos ? "auth" : "";
      std::string rlm = trunk_realm_.empty() ? dom : trunk_realm_;
      std::string resp = sip_digest_response(user, rlm, cfg_.trunk.password, "INVITE", req_uri, trunk_nonce_, qop, nc, cnonce);
      oss << "Authorization: Digest username=\"" << user << "\", realm=\"" << rlm
          << "\", nonce=\"" << trunk_nonce_ << "\", uri=\"" << req_uri << "\", response=\"" << resp << "\", algorithm=MD5";
      if (!qop.empty()) oss << ", qop=auth, nc=" << nc << ", cnonce=\"" << cnonce << "\"";
      oss << "\r\n";
    }
    oss << "Content-Type: application/sdp\r\nContent-Length: " << sdp.size() << "\r\n\r\n" << sdp;
    send_sip(oss.str(), trunk_addr_, true);
  }

  void send_local_invite(OutInvite& inv, const RegBinding& b, const std::string& caller, const std::string& sdp) {
    std::string lip = local_ip_for(b.addr);
    std::string req_uri = b.contact_uri.empty() ? ("sip:" + b.ext + "@" + b.addr.uri_host() + ":" + std::to_string(b.addr.port())) : b.contact_uri;
    inv.call_id = random_hex(8) + "@jiospidown";
    inv.from_tag = random_hex(6);
    inv.branch = "z9hG4bK" + random_hex(6);
    inv.cseq = 1;
    inv.ext = b.ext;
    inv.remote = b.addr;
    inv.via_trunk = false;
    inv.contact_uri = "sip:jiospidown@" + lip + ":" + std::to_string(bound_sip_port_);
    std::ostringstream oss;
    oss << "INVITE " << req_uri << " SIP/2.0\r\n"
        << "Via: SIP/2.0/UDP " << lip << ":" << bound_sip_port_ << ";rport;branch=" << inv.branch << "\r\n"
        << "Max-Forwards: 70\r\n"
        << "From: \"" << caller << "\" <sip:" << caller << "@" << lip << ">;tag=" << inv.from_tag << "\r\n"
        << "To: <sip:" << b.ext << "@" << lip << ">\r\n"
        << "Call-ID: " << inv.call_id << "\r\n"
        << "CSeq: " << inv.cseq << " INVITE\r\n"
        << "Contact: <" << inv.contact_uri << ">\r\n"
        << "User-Agent: " << VOICE_CORE_UA << "\r\n"
        << "Content-Type: application/sdp\r\n"
        << "Content-Length: " << sdp.size() << "\r\n\r\n" << sdp;
    send_sip(oss.str(), b.addr, false);
  }

  void send_ack_or_bye(const OutInvite& inv, const SipMsg& resp, const char* method) {
    std::string lip = local_ip_for(inv.remote);
    std::string tr = (inv.via_trunk && cfg_.trunk.transport == "tls") ? "TLS" : (inv.via_trunk && cfg_.trunk.transport == "tcp") ? "TCP" : "UDP";
    std::string req_uri = inv.via_trunk
      ? ("sip:" + call_.remote_num + "@" + (!cfg_.trunk.domain.empty() ? cfg_.trunk.domain : cfg_.trunk.host))
      : ("sip:" + inv.ext + "@" + inv.remote.uri_host() + ":" + std::to_string(inv.remote.port()));
    std::string c_uri = extract_sip_uri(resp.contact());
    if (!c_uri.empty() && c_uri.compare(0, 4, "sip:") == 0) req_uri = c_uri;
    int cs = (std::string(method) == "ACK") ? inv.cseq : (inv.cseq + 1);
    std::ostringstream oss;
    oss << method << " " << req_uri << " SIP/2.0\r\n"
        << "Via: SIP/2.0/" << tr << " " << lip << ":" << bound_sip_port_ << ";rport;branch=z9hG4bK" << random_hex(6) << "\r\n"
        << "Max-Forwards: 70\r\n"
        << "From: " << resp.from() << "\r\n"
        << "To: " << resp.to() << "\r\n"
        << "Call-ID: " << inv.call_id << "\r\n"
        << "CSeq: " << cs << " " << method << "\r\n"
        << "Content-Length: 0\r\n\r\n";
    send_sip(oss.str(), inv.remote, inv.via_trunk);
  }

  void send_cancel(const OutInvite& inv) {
    std::string lip = local_ip_for(inv.remote);
    std::string req_uri = "sip:" + inv.ext + "@" + inv.remote.uri_host() + ":" + std::to_string(inv.remote.port());
    std::ostringstream oss;
    oss << "CANCEL " << req_uri << " SIP/2.0\r\n"
        << "Via: SIP/2.0/UDP " << lip << ":" << bound_sip_port_ << ";rport;branch=" << inv.branch << "\r\n"
        << "Max-Forwards: 70\r\n"
        << "From: <sip:jiospidown@" << lip << ">;tag=" << inv.from_tag << "\r\n"
        << "To: <sip:" << inv.ext << "@" << lip << ">\r\n"
        << "Call-ID: " << inv.call_id << "\r\n"
        << "CSeq: " << inv.cseq << " CANCEL\r\n"
        << "Content-Length: 0\r\n\r\n";
    send_sip(oss.str(), inv.remote, inv.via_trunk);
  }

  void on_sip_msg(const SipMsg& msg, const NetAddr& from, bool from_trunk) {
    if (!msg.is_request) { on_sip_response(msg, from_trunk); return; }

    if (msg.method == "OPTIONS") {
      send_sip(build_sip_reply(msg, 200, "OK", "Accept: application/sdp\r\n"), from, from_trunk);
      return;
    }
    if (msg.method == "REGISTER") {
      const ExtAccount* acc = nullptr;
      if (!verify_ext_auth(msg, acc)) {
        std::string extra = "WWW-Authenticate: Digest realm=\"jiospidown\", nonce=\"" + issue_nonce() + "\", algorithm=MD5\r\n";
        send_sip(build_sip_reply(msg, 401, "Unauthorized", extra), from, false);
        return;
      }
      int exp = 300;
      if (!msg.get("expires").empty()) exp = std::atoi(msg.get("expires").c_str());
      if (exp < 0) exp = 0;
      if (exp > 3600) exp = 3600;
      std::string c_uri = extract_sip_uri(msg.contact());
      int64_t now_s = now_ms() / 1000;
      for (size_t i = 0; i < regs_.size();) {
        if (regs_[i].ext == acc->ext && (regs_[i].addr.ip_str() == from.ip_str() || exp == 0))
          regs_.erase(regs_.begin() + i);
        else ++i;
      }
      if (exp > 0) {
        regs_.push_back({ acc->ext, c_uri, msg.get("user-agent"), from, now_s + exp });
      }
      std::string extra = "Contact: <" + (c_uri.empty() ? ("sip:" + acc->ext + "@" + from.uri_host()) : c_uri) + ">;expires=" + std::to_string(exp) + "\r\n";
      send_sip(build_sip_reply(msg, 200, "OK", extra), from, false);
      write_status();
      return;
    }

    if (msg.method == "INVITE") {
      // Inbound from local SIP extension OR upstream trunk
      if (!from_trunk) {
        const ExtAccount* caller_acc = nullptr;
        if (!verify_ext_auth(msg, caller_acc)) {
          std::string extra = "WWW-Authenticate: Digest realm=\"jiospidown\", nonce=\"" + issue_nonce() + "\", algorithm=MD5\r\n";
          send_sip(build_sip_reply(msg, 401, "Unauthorized", extra), from, false);
          return;
        }
        if (call_.state != "idle") {
          send_sip(build_sip_reply(msg, 486, "Busy Here"), from, false);
          return;
        }
        start_inbound_sip_call(msg, from, caller_acc->ext, false);
      } else {
        if (call_.state != "idle") {
          send_sip(build_sip_reply(msg, 486, "Busy Here"), from, true);
          return;
        }
        start_inbound_sip_call(msg, from, extract_uri_user(msg.from()), true);
      }
      return;
    }

    if (msg.method == "ACK") return;

    if (msg.method == "BYE" || msg.method == "CANCEL") {
      send_sip(build_sip_reply(msg, 200, "OK"), from, from_trunk);
      if (call_.state != "idle") {
        bool match_a = (msg.call_id() == call_.a_inv_req.call_id());
        bool match_b = (msg.call_id() == call_.b_win.call_id);
        if (match_a || match_b) {
          std::string st = (msg.method == "CANCEL") ? "missed" : "answered";
          hangup_call(st, msg.call_id());
        }
      }
      return;
    }

    if (msg.method == "INFO" && msg.call_id() == call_.a_inv_req.call_id()) {
      send_sip(build_sip_reply(msg, 200, "OK"), from, from_trunk);
      auto p = msg.body.find("Signal=");
      if (p != std::string::npos && p + 7 < msg.body.size()) {
        char d = msg.body[p + 7];
        emit_ws_event("dtmf", d);
      }
      return;
    }
  }

  void on_sip_response(const SipMsg& resp, bool from_trunk) {
    if (from_trunk && resp.call_id() == trunk_reg_cid_) {
      trunk_code_ = resp.status;
      trunk_reason_ = resp.reason;
      if (resp.status == 200) {
        trunk_reg_ok_ = true;
        write_status();
      } else if (resp.status == 401 || resp.status == 407) {
        std::string ch = resp.get("www-authenticate", resp.get("proxy-authenticate"));
        auto kv = parse_digest_kv(ch);
        trunk_realm_ = kv["realm"];
        trunk_nonce_ = kv["nonce"];
        trunk_qop_ = kv["qop"];
        send_trunk_register(true);
      } else if (resp.status >= 400) {
        trunk_reg_ok_ = false;
        next_trunk_reg_ms_ = now_ms() + 15000;
        write_status();
      }
      return;
    }

    if (call_.state == "idle") return;
    for (auto& inv : call_.b_invites) {
      if (resp.call_id() != inv.call_id) continue;
      if (resp.status == 180 || resp.status == 183) {
        if (call_.a_kind != LegKind::Browser && !call_.a_inv_req.call_id().empty())
          send_sip(build_sip_reply(call_.a_inv_req, 180, "Ringing"), call_.a_sig_addr, call_.a_via_trunk);
        if (call_.a_kind == LegKind::Browser) emit_ws_state();
        return;
      }
      if ((resp.status == 401 || resp.status == 407) && inv.via_trunk && !trunk_inv_auth_retried_) {
        trunk_inv_auth_retried_ = true;
        std::string ch = resp.get("www-authenticate", resp.get("proxy-authenticate"));
        auto kv = parse_digest_kv(ch);
        trunk_realm_ = kv["realm"]; trunk_nonce_ = kv["nonce"]; trunk_qop_ = kv["qop"];
        std::string sdp = build_sdp(local_ip_for(trunk_addr_), call_.rtp_b.local_port);
        send_trunk_invite(inv, call_.remote_num, sdp, true);
        return;
      }
      if (resp.status == 200) {
        inv.answered = true;
        inv.to_tag = extract_tag(resp.to());
        call_.b_win = inv;
        SdpInfo sdp = parse_sdp(resp.body);
        NetAddr rtp_remote{};
        std::string mip = sdp.ip.empty() ? inv.remote.ip_str() : sdp.ip;
        resolve_host(mip, sdp.port, rtp_remote);
        call_.rtp_b.set_remote(rtp_remote);
        call_.rtp_b.pt = sdp.preferred_pt();
        call_.rtp_b.dtmf_pt = sdp.dtmf_pt;
        send_ack_or_bye(inv, resp, "ACK");

        // Cancel other forked legs
        for (const auto& other : call_.b_invites) {
          if (other.call_id != inv.call_id && !other.answered) send_cancel(other);
        }

        call_.state = "active";
        call_.answered_ms = now_ms();
        start_call_recording();
        emit_webhook("call.answered", call_.remote_num, call_.ext_used, 0, "");
        if (call_.a_kind == LegKind::SipExt || call_.a_kind == LegKind::Trunk) {
          std::string asdp = build_sdp(local_ip_for(call_.a_sig_addr), call_.rtp_a.local_port, call_.rtp_a.dtmf_pt);
          send_sip(build_sip_reply(call_.a_inv_req, 200, "OK",
                   "Contact: <sip:jiospidown@" + local_ip_for(call_.a_sig_addr) + ":" + std::to_string(bound_sip_port_) + ">\r\n",
                   asdp), call_.a_sig_addr, call_.a_via_trunk);
        }
        emit_ws_state();
        write_status();
        return;
      }
      if (resp.status >= 400) {
        bool any_left = false;
        for (auto& x : call_.b_invites) {
          if (x.call_id == resp.call_id()) x.ext = "";
          if (!x.ext.empty()) any_left = true;
        }
        if (!any_left && call_.state == "ringing") hangup_call("failed");
        return;
      }
    }
  }

  void start_inbound_sip_call(const SipMsg& msg, const NetAddr& from, const std::string& caller, bool from_trunk) {
    std::string dest = extract_uri_user(msg.uri);
    SdpInfo sdp = parse_sdp(msg.body);

    call_ = ActiveCall{};
    call_.id = random_hex(6);
    call_.state = "ringing";
    call_.created_ms = now_ms();
    call_.a_kind = from_trunk ? LegKind::Trunk : LegKind::SipExt;
    call_.a_inv_req = msg;
    call_.a_sig_addr = from;
    call_.a_via_trunk = from_trunk;
    call_.direction = from_trunk ? "in" : "intercom";
    call_.remote_num = caller;
    call_.ext_used = from_trunk ? dest : caller;

    if (!call_.rtp_a.open(cfg_.rtp_min, cfg_.rtp_max, from.family)) {
      send_sip(build_sip_reply(msg, 500, "Media Port Busy"), from, from_trunk);
      call_ = ActiveCall{};
      return;
    }
    NetAddr ra{};
    std::string sip_ip = sdp.ip.empty() ? from.ip_str() : sdp.ip;
    resolve_host(sip_ip, sdp.port, ra);
    call_.rtp_a.set_remote(ra);
    call_.rtp_a.pt = sdp.preferred_pt();
    call_.rtp_a.dtmf_pt = sdp.dtmf_pt;

    send_sip(build_sip_reply(msg, 180, "Ringing"), from, from_trunk);
    emit_webhook("call.ringing", caller, dest, 0, "");

    // Routing logic: browser, local extension, upstream trunk, or fork-all for inbound PSTN
    auto bs = bindings_for(dest);
    if (!bs.empty() && !from_trunk) {
      call_.b_kind = LegKind::SipExt;
      call_.ext_used = dest;
      call_.remote_num = caller + " -> " + dest;
      if (!call_.rtp_b.open(cfg_.rtp_min + 2, cfg_.rtp_max)) { hangup_call("failed"); return; }
      for (const auto& b : bs) {
        OutInvite inv;
        std::string lsdp = build_sdp(local_ip_for(b.addr), call_.rtp_b.local_port);
        send_local_invite(inv, b, caller, lsdp);
        call_.b_invites.push_back(std::move(inv));
      }
      write_status();
      return;
    }

    if (!from_trunk && dest != "0" && dest != "browser" && cfg_.trunk.mode != "none" && !cfg_.trunk.host.empty()) {
      call_.b_kind = LegKind::Trunk;
      call_.direction = "out";
      call_.remote_num = dest;
      if (!call_.rtp_b.open(cfg_.rtp_min + 2, cfg_.rtp_max, trunk_addr_.family)) { hangup_call("failed"); return; }
      trunk_inv_auth_retried_ = false;
      OutInvite inv;
      inv.ext = "trunk";
      std::string tsdp = build_sdp(local_ip_for(trunk_addr_), call_.rtp_b.local_port);
      send_trunk_invite(inv, dest, tsdp, !trunk_nonce_.empty());
      call_.b_invites.push_back(std::move(inv));
      emit_ws_state();
      write_status();
      return;
    }

    // Ring Browser (+ all registered SIP extensions if inbound from Trunk)
    call_.b_kind = LegKind::Browser;
    if (from_trunk && !regs_.empty()) {
      if (call_.rtp_b.open(cfg_.rtp_min + 2, cfg_.rtp_max)) {
        for (const auto& b : regs_) {
          OutInvite inv;
          std::string lsdp = build_sdp(local_ip_for(b.addr), call_.rtp_b.local_port);
          send_local_invite(inv, b, caller, lsdp);
          call_.b_invites.push_back(std::move(inv));
        }
      }
    }
    emit_ws_state();
    write_status();
  }

  bool start_browser_call(const std::string& raw_target) {
    std::string target = trim_str(raw_target);
    if (target.empty() || call_.state != "idle") return false;

    auto bs = bindings_for(target);
    bool use_ext = !bs.empty();
    bool use_trunk = !use_ext && (cfg_.trunk.mode != "none" && !cfg_.trunk.host.empty());
    if (!use_ext && !use_trunk) {
      Json err = Json::make_obj();
      err.obj["type"] = Json::make_str("error");
      err.obj["message"] = Json::make_str("Extension offline and no upstream SIP trunk configured.");
      ws_.broadcast_text(err.dump());
      return false;
    }

    call_ = ActiveCall{};
    call_.id = random_hex(6);
    call_.state = "ringing";
    call_.direction = use_ext ? "intercom" : "out";
    call_.remote_num = target;
    call_.ext_used = "browser";
    call_.created_ms = now_ms();
    call_.a_kind = LegKind::Browser;
    call_.b_kind = use_ext ? LegKind::SipExt : LegKind::Trunk;

    if (!call_.rtp_b.open(cfg_.rtp_min, cfg_.rtp_max, use_trunk ? trunk_addr_.family : AF_INET)) {
      call_ = ActiveCall{};
      return false;
    }

    if (use_ext) {
      for (const auto& b : bs) {
        OutInvite inv;
        std::string lsdp = build_sdp(local_ip_for(b.addr), call_.rtp_b.local_port);
        send_local_invite(inv, b, "Browser", lsdp);
        call_.b_invites.push_back(std::move(inv));
      }
    } else {
      trunk_inv_auth_retried_ = false;
      OutInvite inv;
      inv.ext = "trunk";
      std::string tsdp = build_sdp(local_ip_for(trunk_addr_), call_.rtp_b.local_port);
      send_trunk_invite(inv, target, tsdp, !trunk_nonce_.empty());
      call_.b_invites.push_back(std::move(inv));
    }

    emit_webhook("call.ringing", target, "browser", 0, "");
    emit_ws_state();
    write_status();
    return true;
  }

  bool answer_browser_call() {
    bool take_from_ai = (call_.state == "active" && call_.b_kind == LegKind::AiBot);
    if ((call_.state != "ringing" && !take_from_ai) || call_.a_kind == LegKind::Browser) return false;
    ai_ws_.close();
    ai_session_init_ = false;
    ai_rx_ulaw_q_.clear();
    ai_rx_pcm8_q_.clear();

    // Cancel any other forked SIP phones
    for (const auto& inv : call_.b_invites) send_cancel(inv);
    call_.b_invites.clear();
    call_.rtp_b.close();

    call_.b_kind = LegKind::Browser;
    call_.ext_used = "browser";
    call_.state = "active";
    if (!take_from_ai) {
      call_.answered_ms = now_ms();
      start_call_recording();
      emit_webhook("call.answered", call_.remote_num, "browser", 0, "");
      std::string asdp = build_sdp(local_ip_for(call_.a_sig_addr), call_.rtp_a.local_port, call_.rtp_a.dtmf_pt);
      send_sip(build_sip_reply(call_.a_inv_req, 200, "OK",
               "Contact: <sip:jiospidown@" + local_ip_for(call_.a_sig_addr) + ":" + std::to_string(bound_sip_port_) + ">\r\n",
               asdp), call_.a_sig_addr, call_.a_via_trunk);
    }
    emit_ws_state();
    write_status();
    return true;
  }

  bool answer_ai_call() {
    if (call_.state != "ringing" || call_.a_kind == LegKind::Browser) return false;
    if (!cfg_.ai.enabled || cfg_.ai.provider == "none") return false;
    std::string url = cfg_.ai.ws_url;
    std::vector<std::pair<std::string, std::string>> hdrs;
    if (cfg_.ai.provider == "openai") {
      if (url.empty()) {
        std::string mdl = cfg_.ai.model.empty() ? "gpt-4o-realtime-preview" : cfg_.ai.model;
        url = "wss://api.openai.com/v1/realtime?model=" + mdl;
      }
      if (!cfg_.ai.api_key.empty()) hdrs.emplace_back("Authorization", "Bearer " + cfg_.ai.api_key);
      hdrs.emplace_back("OpenAI-Beta", "realtime=v1");
    } else if (cfg_.ai.provider == "elevenlabs") {
      if (url.empty()) {
        std::string ag = cfg_.ai.agent_id.empty() ? cfg_.ai.model : cfg_.ai.agent_id;
        url = "wss://api.elevenlabs.io/v1/convai/conversation?agent_id=" + ag;
      }
      if (!cfg_.ai.api_key.empty()) hdrs.emplace_back("xi-api-key", cfg_.ai.api_key);
    } else if (cfg_.ai.provider == "gemini") {
      if (url.empty()) {
        url = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=" + cfg_.ai.api_key;
      }
    } else {
      return false;
    }

    ai_session_init_ = false;
    ai_rx_ulaw_q_.clear();
    ai_rx_pcm8_q_.clear();
    if (!ai_ws_.connect(url, hdrs)) return false;

    for (const auto& inv : call_.b_invites) send_cancel(inv);
    call_.b_invites.clear();
    call_.rtp_b.close();

    call_.b_kind = LegKind::AiBot;
    call_.ext_used = "ai:" + cfg_.ai.provider;
    call_.state = "active";
    call_.answered_ms = now_ms();
    ai_handled_ = true;
    start_call_recording();
    emit_webhook("call.answered", call_.remote_num, call_.ext_used, 0, "");

    std::string asdp = build_sdp(local_ip_for(call_.a_sig_addr), call_.rtp_a.local_port, call_.rtp_a.dtmf_pt);
    send_sip(build_sip_reply(call_.a_inv_req, 200, "OK",
             "Contact: <sip:jiospidown@" + local_ip_for(call_.a_sig_addr) + ":" + std::to_string(bound_sip_port_) + ">\r\n",
             asdp), call_.a_sig_addr, call_.a_via_trunk);
    emit_ws_state();
    write_status();
    return true;
  }

  void hangup_call(const std::string& final_status, const std::string& skip_cid = "") {
    if (call_.state == "idle") return;
    if ((call_.a_kind == LegKind::SipExt || call_.a_kind == LegKind::Trunk) && call_.a_inv_req.call_id() != skip_cid) {
      if (call_.state == "ringing") {
        send_sip(build_sip_reply(call_.a_inv_req, 486, "Decline"), call_.a_sig_addr, call_.a_via_trunk);
      } else if (!call_.a_inv_req.call_id().empty()) {
        std::string lip = local_ip_for(call_.a_sig_addr);
        std::string req_uri = extract_sip_uri(call_.a_inv_req.contact());
        if (req_uri.empty()) req_uri = "sip:" + call_.remote_num + "@" + call_.a_sig_addr.uri_host();
        std::ostringstream oss;
        oss << "BYE " << req_uri << " SIP/2.0\r\n"
            << "Via: SIP/2.0/UDP " << lip << ":" << bound_sip_port_ << ";rport;branch=z9hG4bK" << random_hex(6) << "\r\n"
            << "From: " << call_.a_inv_req.to() << "\r\n"
            << "To: " << call_.a_inv_req.from() << "\r\n"
            << "Call-ID: " << call_.a_inv_req.call_id() << "\r\n"
            << "CSeq: " << (call_.a_inv_req.cseq_num() + 1) << " BYE\r\nContent-Length: 0\r\n\r\n";
        send_sip(oss.str(), call_.a_sig_addr, call_.a_via_trunk);
      }
    }
    for (const auto& inv : call_.b_invites) {
      if (inv.call_id == skip_cid) continue;
      if (inv.answered) {
        SipMsg mock_r; mock_r.hdr["from"] = "<sip:jiospidown@jiospidown>;tag=" + inv.from_tag;
        mock_r.hdr["to"] = "<sip:" + inv.ext + "@jiospidown>;tag=" + inv.to_tag;
        send_ack_or_bye(inv, mock_r, "BYE");
      } else if (!inv.ext.empty()) {
        send_cancel(inv);
      }
    }

    int dur_s = (call_.answered_ms > 0) ? int((now_ms() - call_.answered_ms) / 1000) : 0;
    std::string final_st = call_.answered_ms > 0 ? "answered" : final_status;
    ai_ws_.close();
    ai_session_init_ = false;
    ai_rx_ulaw_q_.clear();
    ai_rx_pcm8_q_.clear();
    if (recorder_.is_open()) {
      recorder_.close();
      WavRecorder::prune_dir(cfg_.record.dir, cfg_.record.max_mb, cfg_.record.max_files);
    }
    append_call_history(call_.id, call_.direction, call_.remote_num, call_.ext_used, dur_s,
                        final_st, current_rec_file_, ai_handled_);
    emit_webhook("call.ended", call_.remote_num, call_.ext_used, dur_s, final_st);
    current_rec_file_.clear();
    ai_handled_ = false;
    call_.rtp_a.close();
    call_.rtp_b.close();
    call_ = ActiveCall{};
    emit_ws_state();
    write_status();
  }

  void start_call_recording() {
    if (!cfg_.record.enabled || cfg_.record.dir.empty() || recorder_.is_open()) return;
    std::string fname = "call_" + call_.id + ".wav";
    if (recorder_.open(cfg_.record.dir, fname)) current_rec_file_ = fname;
  }

  void emit_webhook(const std::string& ev, const std::string& peer, const std::string& ext,
                    int dur, const std::string& status) {
    if (!cfg_.webhook.enabled || cfg_.webhook.url.empty()) return;
    Json p = Json::make_obj();
    p.obj["event"] = Json::make_str(ev);
    p.obj["call_id"] = Json::make_str(call_.id);
    p.obj["direction"] = Json::make_str(call_.direction);
    p.obj["remote"] = Json::make_str(peer);
    p.obj["ext"] = Json::make_str(ext);
    p.obj["duration"] = Json::make_num(dur);
    if (!status.empty()) p.obj["status"] = Json::make_str(status);
    p.obj["ai_handled"] = Json::make_bool(ai_handled_);
    if (!current_rec_file_.empty()) p.obj["rec_file"] = Json::make_str(current_rec_file_);
    p.obj["origin"] = Json::make_str(VOICE_CORE_ORIGIN);
    webhooks_.enqueue(cfg_.webhook.url, p.dump(), cfg_.webhook.secret);
  }

  void step_ai_ws() {
    if (!ai_ws_.is_open()) return;
    if (ai_ws_.is_ready() && !ai_session_init_) {
      ai_session_init_ = true;
      std::string prompt = cfg_.ai.system_prompt.empty()
        ? "You are a helpful home receptionist answering the router landline. Greet briefly, ask who is calling and their message."
        : cfg_.ai.system_prompt;
      if (cfg_.ai.provider == "openai") {
        Json su = Json::make_obj();
        su.obj["type"] = Json::make_str("session.update");
        Json sess = Json::make_obj();
        sess.obj["input_audio_format"] = Json::make_str("g711_ulaw");
        sess.obj["output_audio_format"] = Json::make_str("g711_ulaw");
        if (!cfg_.ai.voice.empty()) sess.obj["voice"] = Json::make_str(cfg_.ai.voice);
        sess.obj["instructions"] = Json::make_str(prompt);
        su.obj["session"] = std::move(sess);
        ai_ws_.send_text(su.dump());
      } else if (cfg_.ai.provider == "elevenlabs") {
        Json init = Json::make_obj();
        init.obj["type"] = Json::make_str("conversation_initiation_client_data");
        if (!cfg_.ai.system_prompt.empty()) {
          Json ov = Json::make_obj(); Json ag = Json::make_obj(); Json pr = Json::make_obj();
          pr.obj["prompt"] = Json::make_str(prompt);
          ag.obj["prompt"] = std::move(pr);
          ov.obj["agent"] = std::move(ag);
          init.obj["conversation_config_override"] = std::move(ov);
        }
        ai_ws_.send_text(init.dump());
      } else if (cfg_.ai.provider == "gemini") {
        Json setup = Json::make_obj();
        Json sc = Json::make_obj();
        std::string mdl = cfg_.ai.model.empty() ? "models/gemini-2.0-flash-live-001" : cfg_.ai.model;
        if (mdl.compare(0, 7, "models/") != 0) mdl = "models/" + mdl;
        sc.obj["model"] = Json::make_str(mdl);
        Json gc = Json::make_obj();
        Json mods = Json::make_arr(); mods.arr.push_back(Json::make_str("AUDIO"));
        gc.obj["responseModalities"] = std::move(mods);
        sc.obj["generationConfig"] = std::move(gc);
        Json sys = Json::make_obj(); Json parts = Json::make_arr(); Json pt = Json::make_obj();
        pt.obj["text"] = Json::make_str(prompt);
        parts.arr.push_back(std::move(pt));
        sys.obj["parts"] = std::move(parts);
        sc.obj["systemInstruction"] = std::move(sys);
        setup.obj["setup"] = std::move(sc);
        ai_ws_.send_text(setup.dump());
      }
    }

    ai_ws_.step(
      [&](const std::string& txt) { on_ai_text(txt); },
      [&](const uint8_t* bin, size_t len) {
        if (len >= 2) {
          size_t ns = len / 2;
          const int16_t* s = reinterpret_cast<const int16_t*>(bin);
          for (size_t i = 0; i < ns && ai_rx_pcm8_q_.size() < 48000; ++i) ai_rx_pcm8_q_.push_back(s[i]);
        }
      },
      [&]() {
        if (call_.state == "active" && call_.b_kind == LegKind::AiBot) hangup_call("ended");
      }
    );
  }

  void on_ai_text(const std::string& txt) {
    Json j;
    if (!parse_json(txt, j)) return;
    if (cfg_.ai.provider == "openai") {
      std::string tp = j.str_or("type");
      if (tp == "response.audio.delta" || tp == "response.output_audio.delta") {
        auto raw = base64_decode(j.str_or("delta"));
        for (uint8_t u : raw) if (ai_rx_ulaw_q_.size() < 48000) ai_rx_ulaw_q_.push_back(u);
      }
      return;
    }
    if (cfg_.ai.provider == "elevenlabs") {
      std::string b64;
      if (auto* ae = j.find("audio_event")) b64 = ae->str_or("audio_base_64");
      else b64 = j.str_or("audio");
      if (!b64.empty()) {
        auto raw = base64_decode(b64);
        const int16_t* pcm16 = reinterpret_cast<const int16_t*>(raw.data());
        size_t n16 = raw.size() / 2;
        for (size_t i = 0; i + 1 < n16 && ai_rx_pcm8_q_.size() < 48000; i += 2) {
          ai_rx_pcm8_q_.push_back(int16_t((int32_t(pcm16[i]) + int32_t(pcm16[i + 1])) >> 1));
        }
      }
      return;
    }
    if (cfg_.ai.provider == "gemini") {
      auto* sc = j.find("serverContent");
      auto* mt = sc ? sc->find("modelTurn") : nullptr;
      auto* pts = mt ? mt->find("parts") : nullptr;
      if (pts && pts->kind == Json::Arr) {
        for (const auto& pt : pts->arr) {
          auto* id = pt.find("inlineData");
          if (!id) continue;
          auto raw = base64_decode(id->str_or("data"));
          const int16_t* pcm24 = reinterpret_cast<const int16_t*>(raw.data());
          size_t n24 = raw.size() / 2;
          for (size_t i = 0; i + 2 < n24 && ai_rx_pcm8_q_.size() < 48000; i += 3) {
            ai_rx_pcm8_q_.push_back(int16_t((int32_t(pcm24[i]) + int32_t(pcm24[i + 1]) + int32_t(pcm24[i + 2])) / 3));
          }
        }
      }
    }
  }

  void pump_media(int64_t t) {
    if (call_.state != "active") return;
    RtpLeg::RecvResult r;

    // Poll Leg A RTP
    while (call_.rtp_a.poll_recv(r)) {
      if (r.dtmf) emit_ws_event("dtmf", r.dtmf);
      if (r.has_audio) {
        recorder_.push_rx_g711(r.g711.data(), r.g711.size(), r.audio_pt);
        if (call_.b_kind == LegKind::Browser) {
          int16_t pcm16k[640];
          size_t n8 = std::min<size_t>(r.g711.size(), 320);
          g711_to_pcm16k(r.g711.data(), n8, r.audio_pt, pcm16k, call_.rtp_a.prev_up);
          ws_.broadcast_audio(pcm16k, n8 * 2);
        } else if (call_.b_kind == LegKind::AiBot && ai_ws_.is_ready()) {
          if (cfg_.ai.provider == "openai") {
            uint8_t ub[320];
            size_t n = std::min<size_t>(r.g711.size(), sizeof(ub));
            g711_transcode(r.g711.data(), n, r.audio_pt, PT_PCMU, ub);
            Json f = Json::make_obj();
            f.obj["type"] = Json::make_str("input_audio_buffer.append");
            f.obj["audio"] = Json::make_str(base64_encode(ub, n));
            ai_ws_.send_text(f.dump());
          } else {
            int16_t pcm16k[640];
            size_t n8 = std::min<size_t>(r.g711.size(), 320);
            g711_to_pcm16k(r.g711.data(), n8, r.audio_pt, pcm16k, call_.rtp_a.prev_up);
            std::string b64 = base64_encode(reinterpret_cast<const uint8_t*>(pcm16k), n8 * 4);
            if (cfg_.ai.provider == "elevenlabs") {
              Json f = Json::make_obj();
              f.obj["user_audio_chunk"] = Json::make_str(b64);
              ai_ws_.send_text(f.dump());
            } else if (cfg_.ai.provider == "gemini") {
              Json f = Json::make_obj(), ri = Json::make_obj(), mcs = Json::make_arr(), mc = Json::make_obj();
              mc.obj["mimeType"] = Json::make_str("audio/pcm;rate=16000");
              mc.obj["data"] = Json::make_str(b64);
              mcs.arr.push_back(std::move(mc));
              ri.obj["mediaChunks"] = std::move(mcs);
              f.obj["realtimeInput"] = std::move(ri);
              ai_ws_.send_text(f.dump());
            }
          }
        } else if (call_.rtp_b.has_remote) {
          uint8_t out[320];
          size_t n = std::min<size_t>(r.g711.size(), sizeof(out));
          g711_transcode(r.g711.data(), n, r.audio_pt, call_.rtp_b.pt, out);
          recorder_.push_tx_g711(out, n, call_.rtp_b.pt);
          call_.rtp_b.send_g711(out, n);
        }
      }
    }

    // Poll Leg B RTP
    while (call_.rtp_b.poll_recv(r)) {
      if (r.dtmf) emit_ws_event("dtmf", r.dtmf);
      if (r.has_audio) {
        if (call_.a_kind == LegKind::Browser) {
          recorder_.push_rx_g711(r.g711.data(), r.g711.size(), r.audio_pt);
          int16_t pcm16k[640];
          size_t n8 = std::min<size_t>(r.g711.size(), 320);
          g711_to_pcm16k(r.g711.data(), n8, r.audio_pt, pcm16k, call_.rtp_b.prev_up);
          ws_.broadcast_audio(pcm16k, n8 * 2);
        } else if (call_.rtp_a.has_remote) {
          recorder_.push_tx_g711(r.g711.data(), r.g711.size(), r.audio_pt);
          uint8_t out[320];
          size_t n = std::min<size_t>(r.g711.size(), sizeof(out));
          g711_transcode(r.g711.data(), n, r.audio_pt, call_.rtp_a.pt, out);
          call_.rtp_a.send_g711(out, n);
        }
      }
    }

    // 20 ms pacer from Browser / AI Bot -> SIP leg
    if ((t - last_rtp_tx_ms_ >= 20)) {
      last_rtp_tx_ms_ = t;
      if (call_.a_kind == LegKind::Browser || call_.b_kind == LegKind::Browser) {
        RtpLeg& sip_leg = (call_.a_kind == LegKind::Browser) ? call_.rtp_b : call_.rtp_a;
        if (!call_.browser_mic_q.empty() && sip_leg.has_remote) {
          auto frame = std::move(call_.browser_mic_q.front());
          call_.browser_mic_q.pop_front();
          if (call_.muted) std::fill(frame.begin(), frame.end(), int16_t(0));
          int16_t p8[320];
          size_t n8 = std::min<size_t>(frame.size() / 2, 320);
          resample_16k_to_8k(frame.data(), n8 * 2, p8);
          recorder_.push_tx_8k(p8, n8);
          sip_leg.send_pcm16k(frame.data(), frame.size());
        }
      } else if (call_.b_kind == LegKind::AiBot && call_.rtp_a.has_remote) {
        if (ai_rx_ulaw_q_.size() >= 160) {
          uint8_t u160[160], out[160];
          for (int i = 0; i < 160; ++i) { u160[i] = ai_rx_ulaw_q_.front(); ai_rx_ulaw_q_.pop_front(); }
          g711_transcode(u160, 160, PT_PCMU, call_.rtp_a.pt, out);
          recorder_.push_tx_g711(u160, 160, PT_PCMU);
          call_.rtp_a.send_g711(out, 160);
        } else if (ai_rx_pcm8_q_.size() >= 160) {
          int16_t p160[160]; uint8_t out[160];
          for (int i = 0; i < 160; ++i) { p160[i] = ai_rx_pcm8_q_.front(); ai_rx_pcm8_q_.pop_front(); }
          for (int i = 0; i < 160; ++i) out[i] = (call_.rtp_a.pt == PT_PCMA) ? linear_to_alaw(p160[i]) : linear_to_ulaw(p160[i]);
          recorder_.push_tx_8k(p160, 160);
          call_.rtp_a.send_g711(out, 160);
        }
      }
      recorder_.flush(false);
    }
  }

  void on_ws_text(const std::string& txt) {
    Json j;
    if (!parse_json(txt, j)) return;
    std::string tp = j.str_or("type");
    if (tp == "dial") start_browser_call(j.str_or("target", j.str_or("number")));
    else if (tp == "answer") answer_browser_call();
    else if (tp == "hangup") hangup_call("ended");
    else if (tp == "mute") call_.muted = j.bool_or("on", !call_.muted);
    else if (tp == "dtmf") {
      std::string ds = j.str_or("digit");
      if (!ds.empty() && call_.state == "active") {
        RtpLeg& sip_leg = (call_.a_kind == LegKind::Browser) ? call_.rtp_b : call_.rtp_a;
        sip_leg.send_dtmf(ds[0]);
      }
    } else if (tp == "hello" || tp == "status") {
      emit_ws_state();
    }
  }

  void on_ws_audio(const int16_t* pcm, size_t n) {
    if (call_.state != "active" || n == 0 || n > 640) return;
    if (call_.browser_mic_q.size() >= 25) call_.browser_mic_q.pop_front();
    call_.browser_mic_q.emplace_back(pcm, pcm + n);
  }

  void emit_ws_state() {
    Json st = Json::make_obj();
    st.obj["type"] = Json::make_str("status");
    st.obj["origin"] = Json::make_str(VOICE_CORE_ORIGIN);
    st.obj["trunk_registered"] = Json::make_bool(trunk_reg_ok_);
    st.obj["trunk_code"] = Json::make_num(trunk_code_);
    Json c = Json::make_obj();
    c.obj["id"] = Json::make_str(call_.id);
    c.obj["state"] = Json::make_str(call_.state);
    c.obj["dir"] = Json::make_str(call_.direction);
    c.obj["remote"] = Json::make_str(call_.remote_num);
    c.obj["ext"] = Json::make_str(call_.ext_used);
    c.obj["muted"] = Json::make_bool(call_.muted);
    c.obj["ai_handled"] = Json::make_bool(ai_handled_);
    c.obj["recording"] = Json::make_bool(recorder_.is_open());
    c.obj["dur"] = Json::make_num(call_.answered_ms > 0 ? int((now_ms() - call_.answered_ms) / 1000) : 0);
    st.obj["call"] = std::move(c);
    ws_.broadcast_text(st.dump());
  }

  void emit_ws_event(const std::string& tp, char digit) {
    Json ev = Json::make_obj();
    ev.obj["type"] = Json::make_str(tp);
    ev.obj["digit"] = Json::make_str(std::string(1, digit));
    ws_.broadcast_text(ev.dump());
  }

  void write_status() {
    last_status_ms_ = now_ms();
    if (status_path_.empty()) return;
    Json root = Json::make_obj();
    root.obj["v"] = Json::make_num(1);
    root.obj["pid"] = Json::make_num(::getpid());
    root.obj["version"] = Json::make_str(VOICE_CORE_VERSION);
    root.obj["origin"] = Json::make_str(VOICE_CORE_ORIGIN);
    root.obj["user_agent"] = Json::make_str(VOICE_CORE_UA);
    root.obj["uptime_s"] = Json::make_num(int((now_ms() - started_ms_) / 1000));
    root.obj["sip_port"] = Json::make_num(bound_sip_port_);
    root.obj["ws_port"] = Json::make_num(bound_ws_port_);
    root.obj["ws_clients"] = Json::make_num(ws_.client_count());

    Json rx = Json::make_arr();
    int64_t now_s = now_ms() / 1000;
    for (const auto& b : regs_) {
      if (b.expires_at <= now_s) continue;
      Json item = Json::make_obj();
      item.obj["ext"] = Json::make_str(b.ext);
      item.obj["ip"] = Json::make_str(b.addr.ip_str());
      item.obj["ua"] = Json::make_str(b.user_agent);
      rx.arr.push_back(std::move(item));
    }
    root.obj["registered_exts"] = std::move(rx);

    Json tr = Json::make_obj();
    tr.obj["mode"] = Json::make_str(cfg_.trunk.mode);
    tr.obj["registered"] = Json::make_bool(trunk_reg_ok_);
    tr.obj["code"] = Json::make_num(trunk_code_);
    tr.obj["reason"] = Json::make_str(trunk_reason_);
    root.obj["trunk"] = std::move(tr);

    Json cl = Json::make_obj();
    cl.obj["state"] = Json::make_str(call_.state);
    cl.obj["dir"] = Json::make_str(call_.direction);
    cl.obj["remote"] = Json::make_str(call_.remote_num);
    cl.obj["ai_handled"] = Json::make_bool(ai_handled_);
    cl.obj["recording"] = Json::make_bool(recorder_.is_open());
    cl.obj["dur"] = Json::make_num(call_.answered_ms > 0 ? int((now_ms() - call_.answered_ms) / 1000) : 0);
    root.obj["call"] = std::move(cl);

    write_file_atomic(status_path_, root.dump() + "\n", 0644);
  }

  void append_call_history(const std::string& cid, const std::string& dir, const std::string& peer,
                           const std::string& ext, int dur, const std::string& status,
                           const std::string& rec_file = "", bool ai_handled = false) {
    if (calls_path_.empty()) return;
    Json existing;
    std::string raw = read_file_str(calls_path_);
    if (!parse_json(raw, existing) || existing.kind != Json::Arr) existing = Json::make_arr();

    Json row = Json::make_obj();
    row.obj["id"] = Json::make_str(cid);
    row.obj["ts"] = Json::make_num(double(::time(nullptr)));
    row.obj["dir"] = Json::make_str(dir == "out" ? "Outgoing" : dir == "in" ? "Incoming" : "Intercom");
    row.obj["remote"] = Json::make_str(peer);
    row.obj["ext"] = Json::make_str(ext);
    row.obj["duration"] = Json::make_num(dur);
    row.obj["status"] = Json::make_str(status);
    if (!rec_file.empty()) row.obj["rec_file"] = Json::make_str(rec_file);
    if (ai_handled) row.obj["ai_handled"] = Json::make_bool(true);

    Json next = Json::make_arr();
    next.arr.push_back(std::move(row));
    for (size_t i = 0; i < existing.arr.size() && next.arr.size() < 200; ++i)
      next.arr.push_back(existing.arr[i]);
    write_file_atomic(calls_path_, next.dump() + "\n", 0644);
  }
};

} // namespace jvc

// test_main.cpp — Unit and live end-to-end SIP/RTP/WSS tests for jio-voice-core.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#include "engine.hpp"

#include <arpa/inet.h>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

using namespace jvc;

static int g_tests = 0;
#define T_CHECK(cond) do { if (!(cond)) { std::fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); std::abort(); } } while (0)

static void test_crypto() {
  ++g_tests;
  T_CHECK(md5_hex("") == "d41d8cd98f00b204e9800998ecf8427e");
  T_CHECK(md5_hex("abc") == "900150983cd24fb0d6963f7d28e17f72");
  // RFC 6455 section 1.3 exact test vector
  T_CHECK(ws_accept_key("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
  T_CHECK(const_time_eq("secret123", "secret123"));
  T_CHECK(!const_time_eq("secret123", "secret124"));
  std::string h1 = random_hex(8);
  std::string h2 = random_hex(8);
  T_CHECK(h1.size() == 16 && h1 != h2);
}

static void test_codec_and_dtmf() {
  ++g_tests;
  T_CHECK(std::abs(ulaw_to_linear(linear_to_ulaw(0))) <= 8);
  T_CHECK(std::abs(alaw_to_linear(linear_to_alaw(0))) <= 16);
  for (int amp : { -12000, -3200, 1200, 9500, 20000 }) {
    int16_t udec = ulaw_to_linear(linear_to_ulaw(int16_t(amp)));
    int16_t adec = alaw_to_linear(linear_to_alaw(int16_t(amp)));
    T_CHECK(std::abs(udec - amp) < std::abs(amp) / 10 + 64);
    T_CHECK(std::abs(adec - amp) < std::abs(amp) / 10 + 64);
  }
  std::vector<int16_t> pcm16(320);
  for (size_t i = 0; i < 320; ++i) pcm16[i] = int16_t(12000.0 * std::sin(2.0 * 3.1415926 * 1000.0 * i / 16000.0));
  uint8_t ubuf[160], abuf[160];
  pcm16k_to_g711(pcm16.data(), 320, PT_PCMU, ubuf);
  g711_transcode(ubuf, 160, PT_PCMU, PT_PCMA, abuf);
  int16_t prev = 0, out16[320];
  g711_to_pcm16k(abuf, 160, PT_PCMA, out16, prev);
  int maxv = 0;
  for (int i = 0; i < 320; ++i) maxv = std::max(maxv, std::abs(int(out16[i])));
  T_CHECK(maxv > 5000);
  T_CHECK(dtmf_event_code('*') == 10 && dtmf_code_char(11) == '#');
}

static void test_dns_and_json() {
  ++g_tests;
  NetAddr a;
  T_CHECK(parse_numeric_ip("192.168.1.1", 5060, a) && a.ip_str() == "192.168.1.1" && a.port() == 5060);
  T_CHECK(parse_numeric_ip("[2001:db8::1]", 5068, a) && a.uri_host() == "[2001:db8::1]");
  // Synthetic DNS A reply for "sip.test" -> 203.0.113.5
  auto q = build_dns_query(0x1234, "sip.test", 1);
  T_CHECK(q.size() > 12);
  std::vector<uint8_t> resp = q;
  resp[2] = 0x81; resp[3] = 0x80; resp[7] = 0x01; // response, 1 answer
  uint8_t ans[] = { 0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04, 203, 0, 113, 5 };
  resp.insert(resp.end(), std::begin(ans), std::end(ans));
  NetAddr dn{};
  T_CHECK(parse_dns_reply(resp.data(), resp.size(), 0x1234, 1, 5060, dn));
  T_CHECK(dn.ip_str() == "203.0.113.5" && dn.port() == 5060);

  Json j;
  T_CHECK(parse_json("{\"ext\":\"1001\",\"ok\":true,\"arr\":[1,2]}", j));
  T_CHECK(j.str_or("ext") == "1001" && j.bool_or("ok"));
}

static void test_sip_and_sdp() {
  ++g_tests;
  std::string raw =
    "INVITE sip:1002@127.0.0.1 SIP/2.0\r\n"
    "Via: SIP/2.0/UDP 127.0.0.1:5090;branch=z9hG4bK111\r\n"
    "From: <sip:1001@127.0.0.1>;tag=aaa\r\n"
    "To: <sip:1002@127.0.0.1>\r\n"
    "Call-ID: cid123\r\n"
    "CSeq: 2 INVITE\r\n"
    "Content-Length: 42\r\n\r\n"
    "c=IN IP4 127.0.0.1\r\nm=audio 4000 RTP/AVP 8\r\n";
  SipMsg m;
  T_CHECK(parse_sip_msg(raw, m));
  T_CHECK(m.method == "INVITE" && m.call_id() == "cid123" && m.cseq_num() == 2);
  SdpInfo sdp = parse_sdp(m.body);
  T_CHECK(sdp.ip == "127.0.0.1" && sdp.port == 4000 && sdp.preferred_pt() == PT_PCMA);
}

struct FakePhone {
  int sip_fd = -1;
  uint16_t sip_port = 0;
  int rtp_fd = -1;
  uint16_t rtp_port = 0;
  std::string ext, secret;
  NetAddr srv{};

  bool init(std::string e, std::string s, uint16_t srv_port) {
    ext = std::move(e); secret = std::move(s);
    parse_numeric_ip("127.0.0.1", srv_port, srv);
    auto open_udp = [](uint16_t& port) {
      int f = ::socket(AF_INET, SOCK_DGRAM, 0);
      sockaddr_in a{}; a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
      T_CHECK(::bind(f, reinterpret_cast<sockaddr*>(&a), sizeof(a)) == 0);
      socklen_t l = sizeof(a);
      ::getsockname(f, reinterpret_cast<sockaddr*>(&a), &l);
      port = ntohs(a.sin_port);
      return f;
    };
    sip_fd = open_udp(sip_port);
    rtp_fd = open_udp(rtp_port);
    return sip_fd >= 0 && rtp_fd >= 0;
  }
  void close() { if (sip_fd >= 0) ::close(sip_fd); if (rtp_fd >= 0) ::close(rtp_fd); }
  void send_sip(const std::string& raw) {
    ::sendto(sip_fd, raw.data(), raw.size(), 0, reinterpret_cast<sockaddr*>(&srv.ss), srv.len);
  }
  bool pump_until_sip(VoiceEngine& eng, SipMsg& out, int tries = 80) {
    for (int i = 0; i < tries; ++i) {
      eng.step(2);
      pollfd p{ sip_fd, POLLIN, 0 };
      if (::poll(&p, 1, 2) > 0) {
        char buf[8192];
        ssize_t r = ::recv(sip_fd, buf, sizeof(buf), 0);
        if (r > 0 && parse_sip_msg(std::string(buf, size_t(r)), out)) return true;
      }
    }
    return false;
  }
  void register_with(VoiceEngine& eng) {
    std::string cid = "reg-" + ext;
    auto mk = [&](int cseq, const std::string& auth_hdr) {
      return "REGISTER sip:127.0.0.1 SIP/2.0\r\n"
             "Via: SIP/2.0/UDP 127.0.0.1:" + std::to_string(sip_port) + ";branch=z9hG4bK" + std::to_string(cseq) + "\r\n"
             "From: <sip:" + ext + "@127.0.0.1>;tag=r1\r\nTo: <sip:" + ext + "@127.0.0.1>\r\n"
             "Call-ID: " + cid + "\r\nCSeq: " + std::to_string(cseq) + " REGISTER\r\n"
             "Contact: <sip:" + ext + "@127.0.0.1:" + std::to_string(sip_port) + ">\r\nExpires: 300\r\n"
             + auth_hdr + "Content-Length: 0\r\n\r\n";
    };
    send_sip(mk(1, ""));
    SipMsg m;
    T_CHECK(pump_until_sip(eng, m) && m.status == 401);
    auto kv = parse_digest_kv(m.get("www-authenticate"));
    std::string resp = sip_digest_response(ext, kv["realm"], secret, "REGISTER", "sip:127.0.0.1", kv["nonce"]);
    std::string ah = "Authorization: Digest username=\"" + ext + "\", realm=\"" + kv["realm"] +
                     "\", nonce=\"" + kv["nonce"] + "\", uri=\"sip:127.0.0.1\", response=\"" + resp + "\"\r\n";
    send_sip(mk(2, ah));
    T_CHECK(pump_until_sip(eng, m) && m.status == 200);
  }
};

static void test_live_b2bua_sip_rtp_and_wss() {
  ++g_tests;
  std::string base = "/tmp/jvc_test_" + std::to_string(::getpid());
  std::string status_f = base + "/status.json";
  std::string calls_f = base + "/calls.json";

  CoreConfig cfg;
  cfg.sip_port = 0; // ephemeral
  cfg.ws_port = 0;  // ephemeral plaintext WS in self-test
  cfg.ws_use_tls = false;
  cfg.ws_token = "test_tok_123";
  cfg.lan_ip = "127.0.0.1";
  cfg.extensions = {
    { "1001", "Phone A", "passA123" },
    { "1002", "Phone B", "passB456" },
  };

  VoiceEngine eng("", status_f, calls_f);
  T_CHECK(eng.start(&cfg));
  T_CHECK(eng.sip_port() > 0 && eng.ws_port() > 0);

  FakePhone p1, p2;
  T_CHECK(p1.init("1001", "passA123", eng.sip_port()));
  T_CHECK(p2.init("1002", "passB456", eng.sip_port()));
  p1.register_with(eng);
  p2.register_with(eng);
  T_CHECK(eng.registered_count() == 2);

  // 1001 calls 1002
  std::string sdp1 = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio "
                     + std::to_string(p1.rtp_port) + " RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\n";
  auto mk_inv = [&](int cseq, const std::string& ah) {
    return "INVITE sip:1002@127.0.0.1 SIP/2.0\r\n"
           "Via: SIP/2.0/UDP 127.0.0.1:" + std::to_string(p1.sip_port) + ";branch=z9hG4bKi" + std::to_string(cseq) + "\r\n"
           "From: <sip:1001@127.0.0.1>;tag=t1\r\nTo: <sip:1002@127.0.0.1>\r\n"
           "Call-ID: call-1001-1002\r\nCSeq: " + std::to_string(cseq) + " INVITE\r\n"
           "Contact: <sip:1001@127.0.0.1:" + std::to_string(p1.sip_port) + ">\r\n"
           + ah + "Content-Type: application/sdp\r\nContent-Length: " + std::to_string(sdp1.size()) + "\r\n\r\n" + sdp1;
  };
  p1.send_sip(mk_inv(1, ""));
  SipMsg m;
  T_CHECK(p1.pump_until_sip(eng, m) && m.status == 401);
  auto kv = parse_digest_kv(m.get("www-authenticate"));
  std::string ir = sip_digest_response("1001", kv["realm"], "passA123", "INVITE", "sip:1002@127.0.0.1", kv["nonce"]);
  p1.send_sip(mk_inv(2, "Authorization: Digest username=\"1001\", realm=\"" + kv["realm"] +
                       "\", nonce=\"" + kv["nonce"] + "\", uri=\"sip:1002@127.0.0.1\", response=\"" + ir + "\"\r\n"));

  T_CHECK(p1.pump_until_sip(eng, m) && m.status == 180);
  SipMsg inv2;
  T_CHECK(p2.pump_until_sip(eng, inv2) && inv2.is_request && inv2.method == "INVITE");
  SdpInfo eng_sdp2 = parse_sdp(inv2.body);

  // 1002 answers with PCMA (PT 8), forcing real PCMU <-> PCMA transcoding
  std::string sdp2 = "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio "
                     + std::to_string(p2.rtp_port) + " RTP/AVP 8\r\na=rtpmap:8 PCMA/8000\r\n";
  p2.send_sip(build_sip_reply(inv2, 200, "OK", "Contact: <sip:1002@127.0.0.1:" + std::to_string(p2.sip_port) + ">\r\n", sdp2));

  T_CHECK(p1.pump_until_sip(eng, m) && m.status == 200);
  SdpInfo eng_sdp1 = parse_sdp(m.body);
  SipMsg ack2;
  T_CHECK(p2.pump_until_sip(eng, ack2) && ack2.method == "ACK");
  T_CHECK(eng.active_call().state == "active");

  // Send RTP PCMU from p1 -> engine -> transcoded PCMA -> p2
  uint8_t rtp_in[172]{};
  rtp_in[0] = 0x80; rtp_in[1] = PT_PCMU;
  rtp_in[3] = 1; rtp_in[8] = 0x11;
  for (int i = 0; i < 160; ++i) rtp_in[12 + i] = linear_to_ulaw(int16_t(8000));
  NetAddr e1{}; parse_numeric_ip("127.0.0.1", eng_sdp1.port, e1);
  ::sendto(p1.rtp_fd, rtp_in, sizeof(rtp_in), 0, reinterpret_cast<sockaddr*>(&e1.ss), e1.len);

  bool got_rtp = false;
  for (int i = 0; i < 40 && !got_rtp; ++i) {
    eng.step(2);
    pollfd rp{ p2.rtp_fd, POLLIN, 0 };
    if (::poll(&rp, 1, 2) > 0) {
      uint8_t outbuf[512];
      ssize_t rn = ::recv(p2.rtp_fd, outbuf, sizeof(outbuf), 0);
      if (rn == 172 && (outbuf[1] & 0x7F) == PT_PCMA) {
        T_CHECK(std::abs(alaw_to_linear(outbuf[20]) - 8000) < 900);
        got_rtp = true;
      }
    }
  }
  T_CHECK(got_rtp);
  T_CHECK(eng_sdp2.port > 0);

  // p1 hangs up
  p1.send_sip("BYE sip:jiospidown@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:" + std::to_string(p1.sip_port) +
              ";branch=z9hG4bKbye\r\nFrom: <sip:1001@127.0.0.1>;tag=t1\r\nTo: " + m.to() +
              "\r\nCall-ID: call-1001-1002\r\nCSeq: 3 BYE\r\nContent-Length: 0\r\n\r\n");
  SipMsg bye_ok, bye_p2;
  T_CHECK(p1.pump_until_sip(eng, bye_ok) && bye_ok.status == 200);
  T_CHECK(p2.pump_until_sip(eng, bye_p2) && bye_p2.method == "BYE");
  T_CHECK(eng.active_call().state == "idle");

  // Browser WebSocket handshake + browser_dial -> 1001 answer -> binary PCM16 frame
  int ws_fd = ::socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in wsa{}; wsa.sin_family = AF_INET; wsa.sin_port = htons(eng.ws_port()); wsa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::connect(ws_fd, reinterpret_cast<sockaddr*>(&wsa), sizeof(wsa)) == 0);
  std::string hs = "GET /?token=test_tok_123 HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
  ::send(ws_fd, hs.data(), hs.size(), 0);
  std::string hs_resp;
  for (int i = 0; i < 40 && hs_resp.find("\r\n\r\n") == std::string::npos; ++i) {
    eng.step(2);
    pollfd wp{ ws_fd, POLLIN, 0 };
    if (::poll(&wp, 1, 2) > 0) {
      char buf[1024]; ssize_t n = ::recv(ws_fd, buf, sizeof(buf), 0);
      if (n > 0) hs_resp.append(buf, size_t(n));
    }
  }
  T_CHECK(hs_resp.find("101 Switching Protocols") != std::string::npos);
  T_CHECK(hs_resp.find("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") != std::string::npos);

  T_CHECK(eng.browser_dial("1001"));
  SipMsg binv;
  T_CHECK(p1.pump_until_sip(eng, binv) && binv.method == "INVITE");
  std::string bsdp = "v=0\r\no=- 3 3 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio "
                     + std::to_string(p1.rtp_port) + " RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\n";
  p1.send_sip(build_sip_reply(binv, 200, "OK", "Contact: <sip:1001@127.0.0.1:" + std::to_string(p1.sip_port) + ">\r\n", bsdp));
  SipMsg back;
  T_CHECK(p1.pump_until_sip(eng, back) && back.method == "ACK");
  T_CHECK(eng.active_call().state == "active");

  // p1 sends RTP PCMU -> Browser WS receives binary 640-byte PCM16k frame
  SdpInfo bsdp_eng = parse_sdp(binv.body);
  NetAddr be1{}; parse_numeric_ip("127.0.0.1", bsdp_eng.port, be1);
  ::sendto(p1.rtp_fd, rtp_in, sizeof(rtp_in), 0, reinterpret_cast<sockaddr*>(&be1.ss), be1.len);
  std::vector<uint8_t> ws_rx;
  bool got_ws_audio = false;
  for (int i = 0; i < 60 && !got_ws_audio; ++i) {
    eng.step(2);
    pollfd wp{ ws_fd, POLLIN, 0 };
    if (::poll(&wp, 1, 2) > 0) {
      uint8_t buf[2048]; ssize_t n = ::recv(ws_fd, buf, sizeof(buf), 0);
      if (n > 0) {
        ws_rx.insert(ws_rx.end(), buf, buf + n);
        if (ws_rx.size() >= 644) {
          for (size_t k = 0; k + 3 < ws_rx.size(); ++k) {
            if (ws_rx[k] == 0x82 && ws_rx[k+1] == 126 && ws_rx[k+2] == 0x02 && ws_rx[k+3] == 0x80) got_ws_audio = true;
          }
        }
      }
    }
  }
  T_CHECK(got_ws_audio);
  eng.browser_hangup();

  // Check status.json & calls.json persisted
  Json stj, cj;
  T_CHECK(parse_json(read_file_str(status_f), stj));
  T_CHECK(stj.str_or("origin") == VOICE_CORE_ORIGIN);
  T_CHECK(parse_json(read_file_str(calls_f), cj) && cj.kind == Json::Arr && cj.arr.size() >= 2);

  ::close(ws_fd);
  p1.close(); p2.close();
  eng.stop();
  std::string rm = "rm -rf '" + base + "'";
  if (::system(rm.c_str()) != 0) {}
}

static void test_live_wss_tls() {
  ++g_tests;
#ifndef JVC_NO_TLS
  std::string dir = "/tmp/jvc_tls_" + std::to_string(::getpid());
  std::string mk = "mkdir -p '" + dir + "' && openssl ecparam -name prime256v1 -genkey -noout -out '" + dir + "/k.pem' 2>/dev/null && openssl req -new -x509 -key '" + dir + "/k.pem' -out '" + dir + "/c.pem' -days 7 -subj '/CN=127.0.0.1' 2>/dev/null";
  if (::system(mk.c_str()) != 0) { std::fprintf(stderr, "skip TLS test (no openssl cli)\n"); return; }

  CoreConfig cfg;
  cfg.sip_port = 0; cfg.ws_port = 0; cfg.ws_use_tls = true;
  cfg.ws_token = "tls_tok_456";
  cfg.tls_cert = dir + "/c.pem"; cfg.tls_key = dir + "/k.pem";
  VoiceEngine eng("", "", "");
  T_CHECK(eng.start(&cfg));
  T_CHECK(eng.ws_port() > 0);

  int cfd = ::socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in sa{}; sa.sin_family = AF_INET; sa.sin_port = htons(eng.ws_port()); sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::connect(cfd, reinterpret_cast<sockaddr*>(&sa), sizeof(sa)) == 0);
  int fl = ::fcntl(cfd, F_GETFL, 0); if (fl >= 0) ::fcntl(cfd, F_SETFL, fl | O_NONBLOCK);

  mbedtls_entropy_context ent{}; mbedtls_ctr_drbg_context drbg{};
  mbedtls_ssl_config conf{}; mbedtls_ssl_context ssl{};
  mbedtls_entropy_init(&ent); mbedtls_ctr_drbg_init(&drbg); mbedtls_ssl_config_init(&conf); mbedtls_ssl_init(&ssl);
  T_CHECK(mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &ent, reinterpret_cast<const unsigned char*>("t"), 1) == 0);
  T_CHECK(mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT) == 0);
  mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_NONE);
  mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &drbg);
  T_CHECK(mbedtls_ssl_setup(&ssl, &conf) == 0);
  mbedtls_ssl_set_bio(&ssl, &cfd, mbed_fd_send, mbed_fd_recv, nullptr);

  bool hs_ok = false;
  for (int i = 0; i < 120; ++i) {
    eng.step(2);
    int r = mbedtls_ssl_handshake(&ssl);
    if (r == 0) { hs_ok = true; break; }
    T_CHECK(r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE);
  }
  T_CHECK(hs_ok);

  std::string req = "GET /health?token=tls_tok_456 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n";
  size_t off = 0;
  while (off < req.size()) {
    eng.step(2);
    int w = mbedtls_ssl_write(&ssl, reinterpret_cast<const unsigned char*>(req.data() + off), req.size() - off);
    if (w > 0) off += size_t(w);
  }
  std::string rx;
  for (int i = 0; i < 60 && rx.find("marufagul/jiospidown") == std::string::npos; ++i) {
    eng.step(2);
    unsigned char buf[1024];
    int n = mbedtls_ssl_read(&ssl, buf, sizeof(buf));
    if (n > 0) rx.append(reinterpret_cast<char*>(buf), size_t(n));
  }
  T_CHECK(rx.find("200 OK") != std::string::npos && rx.find("marufagul/jiospidown") != std::string::npos);

  mbedtls_ssl_free(&ssl); mbedtls_ssl_config_free(&conf); mbedtls_ctr_drbg_free(&drbg); mbedtls_entropy_free(&ent);
  ::close(cfd);
  eng.stop();
  std::string rm = "rm -rf '" + dir + "'";
  if (::system(rm.c_str()) != 0) {}
#endif
}

static void test_upstream_trunk_and_incoming_fork() {
  ++g_tests;
  int tr_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
  sockaddr_in ta{}; ta.sin_family = AF_INET; ta.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::bind(tr_fd, reinterpret_cast<sockaddr*>(&ta), sizeof(ta)) == 0);
  socklen_t tl = sizeof(ta); ::getsockname(tr_fd, reinterpret_cast<sockaddr*>(&ta), &tl);
  uint16_t tr_port = ntohs(ta.sin_port);

  CoreConfig cfg;
  cfg.sip_port = 0; cfg.ws_port = 0; cfg.ws_use_tls = false; cfg.ws_token = "tok_tr";
  cfg.lan_ip = "127.0.0.1";
  cfg.extensions = { { "1001", "Desk", "extPass1" } };
  cfg.trunk.mode = "sip";
  cfg.trunk.host = "127.0.0.1";
  cfg.trunk.port = tr_port;
  cfg.trunk.transport = "udp";
  cfg.trunk.user = "01140001234";
  cfg.trunk.password = "jioTrunkSec";
  cfg.trunk.domain = "127.0.0.1";

  VoiceEngine eng("", "", "");
  T_CHECK(eng.start(&cfg));

  auto poll_tr = [&](SipMsg& msg, NetAddr& from) -> bool {
    for (int i = 0; i < 80; ++i) {
      eng.step(2);
      pollfd p{ tr_fd, POLLIN, 0 };
      if (::poll(&p, 1, 2) > 0) {
        char buf[8192]; from.len = sizeof(from.ss);
        ssize_t n = ::recvfrom(tr_fd, buf, sizeof(buf), 0, reinterpret_cast<sockaddr*>(&from.ss), &from.len);
        from.family = from.ss.ss_family;
        if (n > 0 && parse_sip_msg(std::string(buf, size_t(n)), msg)) return true;
      }
    }
    return false;
  };

  // Expect trunk REGISTER -> reply 401 -> expect Digest auth -> reply 200
  SipMsg reg1, reg2; NetAddr cli_a{};
  T_CHECK(poll_tr(reg1, cli_a) && reg1.method == "REGISTER");
  std::string ch = "WWW-Authenticate: Digest realm=\"jio.test\", nonce=\"n123\", algorithm=MD5, qop=\"auth\"\r\n";
  std::string r401 = build_sip_reply(reg1, 401, "Unauthorized", ch);
  ::sendto(tr_fd, r401.data(), r401.size(), 0, reinterpret_cast<sockaddr*>(&cli_a.ss), cli_a.len);
  T_CHECK(poll_tr(reg2, cli_a) && reg2.method == "REGISTER" && !reg2.get("authorization").empty());
  std::string r200 = build_sip_reply(reg2, 200, "OK", "Expires: 300\r\n");
  ::sendto(tr_fd, r200.data(), r200.size(), 0, reinterpret_cast<sockaddr*>(&cli_a.ss), cli_a.len);
  for (int i = 0; i < 20 && !eng.trunk_registered(); ++i) eng.step(2);
  T_CHECK(eng.trunk_registered());

  // Inbound PSTN INVITE from trunk -> engine rings -> browser answers -> 200 OK sent to trunk
  std::string tsdp = "v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio 45100 RTP/AVP 8\r\na=rtpmap:8 PCMA/8000\r\n";
  std::string inv_in = "INVITE sip:01140001234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:" + std::to_string(tr_port) +
                       ";branch=z9hG4bKtr1\r\nFrom: <sip:+919811122233@127.0.0.1>;tag=in1\r\nTo: <sip:01140001234@127.0.0.1>\r\n"
                       "Call-ID: tr-call-1\r\nCSeq: 1 INVITE\r\nContact: <sip:+919811122233@127.0.0.1:" + std::to_string(tr_port) +
                       ">\r\nContent-Type: application/sdp\r\nContent-Length: " + std::to_string(tsdp.size()) + "\r\n\r\n" + tsdp;
  ::sendto(tr_fd, inv_in.data(), inv_in.size(), 0, reinterpret_cast<sockaddr*>(&cli_a.ss), cli_a.len);
  SipMsg m180, m200;
  T_CHECK(poll_tr(m180, cli_a) && m180.status == 180);
  T_CHECK(eng.active_call().state == "ringing" && eng.active_call().remote_num == "+919811122233");
  T_CHECK(eng.browser_answer());
  T_CHECK(poll_tr(m200, cli_a) && m200.status == 200 && !m200.body.empty());
  T_CHECK(eng.active_call().state == "active");
  eng.browser_hangup();
  SipMsg tr_bye;
  T_CHECK(poll_tr(tr_bye, cli_a) && tr_bye.method == "BYE");

  eng.stop();
  ::close(tr_fd);
}

static void test_wav_recorder_and_hmac() {
  ++g_tests;
  // Verify HMAC-SHA256 & base64_decode round-trip (RFC 4231 Test Case 2)
  T_CHECK(hmac_sha256_hex("Jefe", "what do ya want for nothing?") ==
          "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");
  std::string msg = "Hello Jio Voice AI!";
  auto b64 = base64_encode(reinterpret_cast<const uint8_t*>(msg.data()), msg.size());
  auto dec = base64_decode(b64);
  T_CHECK(std::string(dec.begin(), dec.end()) == msg);

  std::string dir = "/tmp/jvc_rec_" + std::to_string(::getpid());
  {
    WavRecorder rec;
    T_CHECK(rec.open(dir, "call_test1.wav"));
    int16_t rx[160], tx[160];
    for (int i = 0; i < 160; ++i) { rx[i] = 1000; tx[i] = 500; }
    rec.push_rx_8k(rx, 160);
    rec.push_tx_8k(tx, 160);
    rec.flush(false);
    rec.close();
    T_CHECK(rec.data_bytes() == 320);
  }
  std::string wav = read_file_str(dir + "/call_test1.wav");
  T_CHECK(wav.size() == 44 + 320);
  T_CHECK(wav.compare(0, 4, "RIFF") == 0 && wav.compare(8, 8, "WAVEfmt ") == 0 && wav.compare(36, 4, "data") == 0);
  int16_t first_sample = int16_t(uint8_t(wav[44]) | (uint8_t(wav[45]) << 8));
  T_CHECK(first_sample == 1500);
  std::string rm = "rm -rf '" + dir + "'";
  if (::system(rm.c_str()) != 0) {}
}

static void test_ai_ws_bridge_and_webhook() {
  ++g_tests;
  // Loopback HTTP webhook sink + loopback OpenAI-compatible WS server
  int hk_srv = ::socket(AF_INET, SOCK_STREAM, 0);
  int ws_srv = ::socket(AF_INET, SOCK_STREAM, 0);
  int one = 1;
  ::setsockopt(hk_srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  ::setsockopt(ws_srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in ha{}; ha.sin_family = AF_INET; ha.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  sockaddr_in wa{}; wa.sin_family = AF_INET; wa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::bind(hk_srv, reinterpret_cast<sockaddr*>(&ha), sizeof(ha)) == 0 && ::listen(hk_srv, 4) == 0);
  T_CHECK(::bind(ws_srv, reinterpret_cast<sockaddr*>(&wa), sizeof(wa)) == 0 && ::listen(ws_srv, 4) == 0);
  socklen_t hl = sizeof(ha); ::getsockname(hk_srv, reinterpret_cast<sockaddr*>(&ha), &hl);
  socklen_t wl = sizeof(wa); ::getsockname(ws_srv, reinterpret_cast<sockaddr*>(&wa), &wl);
  uint16_t hk_port = ntohs(ha.sin_port), ws_port = ntohs(wa.sin_port);

  std::string dir = "/tmp/jvc_ai_" + std::to_string(::getpid());
  std::string calls_f = dir + "/calls.json";
  std::string rec_dir = dir + "/rec";

  CoreConfig cfg;
  cfg.sip_port = 0; cfg.ws_port = 0; cfg.ws_use_tls = false; cfg.ws_token = "tok_ai";
  cfg.lan_ip = "127.0.0.1";
  cfg.trunk.mode = "sip";
  cfg.trunk.host = "127.0.0.1";
  cfg.trunk.transport = "udp";
  cfg.ai.enabled = true;
  cfg.ai.provider = "openai";
  cfg.ai.api_key = "sk-test-key";
  cfg.ai.ws_url = "ws://127.0.0.1:" + std::to_string(ws_port) + "/realtime";
  cfg.ai.answer_after_s = 0;
  cfg.ai.system_prompt = "Answer test";
  cfg.record.enabled = true;
  cfg.record.dir = rec_dir;
  cfg.webhook.enabled = true;
  cfg.webhook.url = "http://127.0.0.1:" + std::to_string(hk_port) + "/hook";
  cfg.webhook.secret = "wh_sec_123";

  int tr_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
  sockaddr_in ta{}; ta.sin_family = AF_INET; ta.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::bind(tr_fd, reinterpret_cast<sockaddr*>(&ta), sizeof(ta)) == 0);
  socklen_t tl = sizeof(ta); ::getsockname(tr_fd, reinterpret_cast<sockaddr*>(&ta), &tl);
  cfg.trunk.port = ntohs(ta.sin_port);

  int rtp_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
  sockaddr_in ra{}; ra.sin_family = AF_INET; ra.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  T_CHECK(::bind(rtp_fd, reinterpret_cast<sockaddr*>(&ra), sizeof(ra)) == 0);
  socklen_t rl = sizeof(ra); ::getsockname(rtp_fd, reinterpret_cast<sockaddr*>(&ra), &rl);
  uint16_t caller_rtp_port = ntohs(ra.sin_port);

  VoiceEngine eng("", "", calls_f);
  T_CHECK(eng.start(&cfg));

  // Inbound call on trunk triggers webhook -> immediate answer_ai_call (answer_after_s = 0) -> WS upgrade
  std::string sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nc=IN IP4 127.0.0.1\r\nt=0 0\r\nm=audio " +
                    std::to_string(caller_rtp_port) + " RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\n";
  std::string inv = "INVITE sip:01140001234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:" + std::to_string(cfg.trunk.port) +
                    ";branch=z9hG4bKai1\r\nFrom: <sip:+919800011122@127.0.0.1>;tag=t1\r\nTo: <sip:01140001234@127.0.0.1>\r\n"
                    "Call-ID: ai-call-1\r\nCSeq: 1 INVITE\r\nContact: <sip:+919800011122@127.0.0.1:" + std::to_string(cfg.trunk.port) +
                    ">\r\nContent-Type: application/sdp\r\nContent-Length: " + std::to_string(sdp.size()) + "\r\n\r\n" + sdp;
  NetAddr eng_a{}; parse_numeric_ip("127.0.0.1", eng.sip_port(), eng_a);
  ::sendto(tr_fd, inv.data(), inv.size(), 0, reinterpret_cast<sockaddr*>(&eng_a.ss), eng_a.len);

  int ws_cli = -1, hk_cli = -1;
  std::string ws_req_rx, hk_req_rx;
  bool got_hook = false, sent_101 = false, got_200 = false;
  uint16_t eng_rtp_port = 0;
  for (int i = 0; i < 200 && (!got_hook || !got_200 || !sent_101); ++i) {
    eng.step(2);
    pollfd hp{ hk_srv, POLLIN, 0 };
    if (hk_cli < 0 && ::poll(&hp, 1, 0) > 0) {
      hk_cli = ::accept(hk_srv, nullptr, nullptr);
      if (hk_cli >= 0) ::fcntl(hk_cli, F_SETFL, O_NONBLOCK);
    }
    if (hk_cli >= 0 && !got_hook) {
      char hb[2048]; ssize_t hn = ::recv(hk_cli, hb, sizeof(hb), 0);
      if (hn > 0) hk_req_rx.append(hb, size_t(hn));
      if (hk_req_rx.find("\r\n\r\n") != std::string::npos && hk_req_rx.find("call.ringing") != std::string::npos) {
        got_hook = true;
        const char* okr = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
        ssize_t sw = ::send(hk_cli, okr, std::strlen(okr), 0); (void)sw;
        ::close(hk_cli); hk_cli = -1;
      }
    }
    pollfd wp{ ws_srv, POLLIN, 0 };
    if (ws_cli < 0 && ::poll(&wp, 1, 0) > 0) {
      ws_cli = ::accept(ws_srv, nullptr, nullptr);
      if (ws_cli >= 0) ::fcntl(ws_cli, F_SETFL, O_NONBLOCK);
    }
    if (ws_cli >= 0 && !sent_101) {
      char wb[2048]; ssize_t wn = ::recv(ws_cli, wb, sizeof(wb), 0);
      if (wn > 0) ws_req_rx.append(wb, size_t(wn));
      if (ws_req_rx.find("\r\n\r\n") != std::string::npos) {
        T_CHECK(ws_req_rx.find("Authorization: Bearer sk-test-key") != std::string::npos);
        auto kp = ws_req_rx.find("Sec-WebSocket-Key: ");
        T_CHECK(kp != std::string::npos);
        std::string wk = ws_req_rx.substr(kp + 19, ws_req_rx.find("\r\n", kp + 19) - (kp + 19));
        std::string resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " +
                           ws_accept_key(wk) + "\r\n\r\n";
        ssize_t sw = ::send(ws_cli, resp.data(), resp.size(), 0); (void)sw;
        sent_101 = true;
      }
    }
    pollfd tp{ tr_fd, POLLIN, 0 };
    if (::poll(&tp, 1, 0) > 0) {
      char sb[4096]; ssize_t sn = ::recv(tr_fd, sb, sizeof(sb), 0);
      SipMsg sm;
      if (sn > 0 && parse_sip_msg(std::string(sb, size_t(sn)), sm) && sm.status == 200) {
        got_200 = true;
        eng_rtp_port = parse_sdp(sm.body).port;
      }
    }
  }
  T_CHECK(got_hook && hk_req_rx.find("X-JioSpidown-Signature: t=") != std::string::npos && hk_req_rx.find("call.ringing") != std::string::npos);
  T_CHECK(got_200 && eng_rtp_port > 0 && sent_101);

  // Send OpenAI delta frame from mock WS -> expect RTP PCMU packet arrives at caller rtp_fd
  uint8_t ulaw160[160]; std::memset(ulaw160, 0x55, sizeof(ulaw160));
  std::string delta_json = "{\"type\":\"response.audio.delta\",\"delta\":\"" + base64_encode(ulaw160, 160) + "\"}";
  auto wf = build_ws_frame(0x1, reinterpret_cast<const uint8_t*>(delta_json.data()), delta_json.size());
  ssize_t ws_tx = ::send(ws_cli, wf.data(), wf.size(), 0); (void)ws_tx;

  bool got_ai_rtp = false;
  for (int i = 0; i < 60 && !got_ai_rtp; ++i) {
    eng.step(2);
    pollfd rp{ rtp_fd, POLLIN, 0 };
    if (::poll(&rp, 1, 2) > 0) {
      uint8_t rpkt[512]; ssize_t rn = ::recv(rtp_fd, rpkt, sizeof(rpkt), 0);
      if (rn >= 172 && (rpkt[1] & 0x7F) == PT_PCMU) got_ai_rtp = true;
    }
  }
  T_CHECK(got_ai_rtp);

  eng.browser_hangup();
  for (int i = 0; i < 20; ++i) eng.step(2);
  std::string ch = read_file_str(calls_f);
  Json cj;
  T_CHECK(parse_json(ch, cj) && cj.kind == Json::Arr && !cj.arr.empty());
  std::string rec_fn = cj.arr[0].str_or("rec_file");
  T_CHECK(cj.arr[0].bool_or("ai_handled") && !rec_fn.empty());
  T_CHECK(read_file_str(rec_dir + "/" + rec_fn).compare(0, 4, "RIFF") == 0);

  eng.stop();
  ::close(ws_cli); ::close(ws_srv); ::close(hk_srv); ::close(tr_fd); ::close(rtp_fd);
  std::string rm = "rm -rf '" + dir + "'";
  if (::system(rm.c_str()) != 0) {}
}

int main() {
  test_crypto();
  test_codec_and_dtmf();
  test_dns_and_json();
  test_sip_and_sdp();
  test_live_b2bua_sip_rtp_and_wss();
  test_live_wss_tls();
  test_upstream_trunk_and_incoming_fork();
  test_wav_recorder_and_hmac();
  test_ai_ws_bridge_and_webhook();
  std::printf("voice-core: %d test groups passed (%s)\n", g_tests, VOICE_CORE_ORIGIN);
  return 0;
}

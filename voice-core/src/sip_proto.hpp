// sip_proto.hpp — Lightweight RFC 3261 SIP parser/builder, Digest auth, and SDP negotiation.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include "codec.hpp"
#include "crypto.hpp"

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace jvc {

inline std::string lower_str(std::string s) {
  for (char& c : s) c = char(std::tolower(static_cast<unsigned char>(c)));
  return s;
}

inline std::string trim_str(std::string s) {
  size_t a = 0;
  while (a < s.size() && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) ++a;
  size_t b = s.size();
  while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n')) --b;
  return s.substr(a, b - a);
}

inline std::map<std::string, std::string> parse_digest_kv(const std::string& hdr) {
  std::map<std::string, std::string> m;
  size_t i = hdr.find(' ');
  if (i == std::string::npos) i = 0; else ++i;
  while (i < hdr.size()) {
    while (i < hdr.size() && (hdr[i] == ' ' || hdr[i] == ',')) ++i;
    size_t eq = hdr.find('=', i);
    if (eq == std::string::npos) break;
    std::string k = lower_str(trim_str(hdr.substr(i, eq - i)));
    i = eq + 1;
    while (i < hdr.size() && hdr[i] == ' ') ++i;
    std::string v;
    if (i < hdr.size() && hdr[i] == '"') {
      ++i;
      while (i < hdr.size() && hdr[i] != '"') {
        if (hdr[i] == '\\' && i + 1 < hdr.size()) ++i;
        v.push_back(hdr[i++]);
      }
      if (i < hdr.size() && hdr[i] == '"') ++i;
    } else {
      size_t c = hdr.find(',', i);
      if (c == std::string::npos) c = hdr.size();
      v = trim_str(hdr.substr(i, c - i));
      i = c;
    }
    m[k] = v;
  }
  return m;
}

inline std::string extract_uri_user(const std::string& val) {
  auto lt = val.find('<');
  std::string u = (lt != std::string::npos) ? val.substr(lt + 1, val.find('>', lt) - lt - 1) : val;
  if (u.compare(0, 4, "sip:") == 0) u = u.substr(4);
  else if (u.compare(0, 5, "sips:") == 0) u = u.substr(5);
  auto at = u.find('@');
  if (at != std::string::npos) return u.substr(0, at);
  auto semi = u.find(';');
  return semi != std::string::npos ? u.substr(0, semi) : u;
}

inline std::string extract_sip_uri(const std::string& val) {
  auto lt = val.find('<');
  std::string u = (lt != std::string::npos) ? val.substr(lt + 1, val.find('>', lt) - lt - 1) : trim_str(val);
  auto semi = u.find(';');
  if (semi != std::string::npos && lt == std::string::npos) u = u.substr(0, semi);
  return u;
}

inline std::string extract_tag(const std::string& val) {
  auto p = val.find(";tag=");
  if (p == std::string::npos) p = val.find(";TAG=");
  if (p == std::string::npos) return {};
  p += 5;
  size_t e = p;
  while (e < val.size() && val[e] != ';' && val[e] != ' ' && val[e] != '\r') ++e;
  return val.substr(p, e - p);
}

struct SipMsg {
  bool is_request = true;
  std::string method;
  std::string uri;
  int status = 0;
  std::string reason;
  std::vector<std::string> vias;
  std::map<std::string, std::string> hdr; // lowercase key -> value
  std::string body;

  std::string get(const std::string& k, const std::string& def = "") const {
    auto it = hdr.find(lower_str(k));
    return it == hdr.end() ? def : it->second;
  }
  std::string call_id() const { return get("call-id", get("i")); }
  std::string from() const    { return get("from", get("f")); }
  std::string to() const      { return get("to", get("t")); }
  std::string cseq() const    { return get("cseq"); }
  std::string contact() const { return get("contact", get("m")); }
  int cseq_num() const {
    std::istringstream iss(cseq());
    int n = 0; iss >> n; return n;
  }
  std::string cseq_method() const {
    std::istringstream iss(cseq());
    int n = 0; std::string m; iss >> n >> m; return m;
  }
};

inline bool parse_sip_msg(const std::string& raw, SipMsg& out) {
  size_t sep = raw.find("\r\n\r\n");
  size_t sep_len = 4;
  if (sep == std::string::npos) { sep = raw.find("\n\n"); sep_len = 2; }
  if (sep == std::string::npos) return false;
  std::string head = raw.substr(0, sep);
  out = SipMsg{};
  std::istringstream iss(head);
  std::string line;
  if (!std::getline(iss, line)) return false;
  line = trim_str(line);
  if (line.compare(0, 4, "SIP/") == 0) {
    out.is_request = false;
    std::istringstream lss(line);
    std::string ver;
    if (!(lss >> ver >> out.status)) return false;
    std::getline(lss, out.reason);
    out.reason = trim_str(out.reason);
  } else {
    out.is_request = true;
    std::istringstream lss(line);
    std::string ver;
    if (!(lss >> out.method >> out.uri >> ver)) return false;
  }
  while (std::getline(iss, line)) {
    line = trim_str(line);
    if (line.empty()) continue;
    auto col = line.find(':');
    if (col == std::string::npos) continue;
    std::string k = lower_str(trim_str(line.substr(0, col)));
    std::string v = trim_str(line.substr(col + 1));
    if (k == "via" || k == "v") out.vias.push_back(v);
    if (out.hdr.find(k) == out.hdr.end()) out.hdr[k] = v;
  }
  out.body = raw.substr(sep + sep_len);
  return true;
}

inline size_t sip_message_complete_len(const std::string& buf) {
  size_t sep = buf.find("\r\n\r\n");
  size_t sep_len = 4;
  if (sep == std::string::npos) { sep = buf.find("\n\n"); sep_len = 2; }
  if (sep == std::string::npos) return 0;
  size_t cl = 0;
  std::string head = lower_str(buf.substr(0, sep));
  for (const char* k : { "\ncontent-length:", "\nl:" }) {
    auto p = head.find(k);
    if (p != std::string::npos) {
      p += std::strlen(k);
      cl = size_t(std::strtoul(head.c_str() + p, nullptr, 10));
      break;
    }
  }
  size_t need = sep + sep_len + cl;
  return buf.size() >= need ? need : 0;
}

struct SdpInfo {
  std::string ip;
  uint16_t port = 0;
  bool has_pcma = false;
  bool has_pcmu = false;
  uint8_t dtmf_pt = 101;
  uint8_t preferred_pt() const { return has_pcma ? PT_PCMA : PT_PCMU; }
};

inline SdpInfo parse_sdp(const std::string& body) {
  SdpInfo info;
  std::istringstream iss(body);
  std::string line;
  std::vector<int> pts;
  while (std::getline(iss, line)) {
    line = trim_str(line);
    if (line.compare(0, 2, "c=") == 0) {
      auto sp = line.rfind(' ');
      if (sp != std::string::npos) {
        std::string ip = line.substr(sp + 1);
        auto slash = ip.find('/');
        if (slash != std::string::npos) ip.resize(slash);
        info.ip = ip;
      }
    } else if (line.compare(0, 8, "m=audio ") == 0) {
      std::istringstream mss(line.substr(8));
      std::string proto;
      mss >> info.port >> proto;
      int pt = 0;
      while (mss >> pt) {
        pts.push_back(pt);
        if (pt == 0) info.has_pcmu = true;
        if (pt == 8) info.has_pcma = true;
      }
    } else if (line.compare(0, 9, "a=rtpmap:") == 0) {
      std::string rest = lower_str(line.substr(9));
      int pt = std::atoi(rest.c_str());
      if (rest.find("pcma/") != std::string::npos) info.has_pcma = true;
      if (rest.find("pcmu/") != std::string::npos) info.has_pcmu = true;
      if (rest.find("telephone-event/") != std::string::npos) info.dtmf_pt = uint8_t(pt);
    }
  }
  if (!info.has_pcma && !info.has_pcmu) info.has_pcmu = true;
  return info;
}

inline std::string build_sdp(const std::string& local_ip, uint16_t rtp_port, uint8_t dtmf_pt = 101) {
  std::ostringstream oss;
  const bool v6 = local_ip.find(':') != std::string::npos;
  const char* fam = v6 ? "IP6" : "IP4";
  std::string sid = random_hex(4);
  oss << "v=0\r\n"
      << "o=jiospidown 1" << " 1 IN " << fam << " " << local_ip << "\r\n"
      << "s=JioSpidown Voice (marufagul)\r\n"
      << "c=IN " << fam << " " << local_ip << "\r\n"
      << "t=0 0\r\n"
      << "m=audio " << rtp_port << " RTP/AVP 8 0 " << int(dtmf_pt) << "\r\n"
      << "a=rtpmap:8 PCMA/8000\r\n"
      << "a=rtpmap:0 PCMU/8000\r\n"
      << "a=rtpmap:" << int(dtmf_pt) << " telephone-event/8000\r\n"
      << "a=fmtp:" << int(dtmf_pt) << " 0-16\r\n"
      << "a=ptime:20\r\n"
      << "a=sendrecv\r\n";
  return oss.str();
}

inline std::string build_sip_reply(const SipMsg& req, int code, const std::string& reason,
                                   const std::string& extra_headers = "",
                                   const std::string& body = "",
                                   const std::string& content_type = "application/sdp") {
  std::ostringstream oss;
  oss << "SIP/2.0 " << code << " " << reason << "\r\n";
  for (const auto& v : req.vias) oss << "Via: " << v << "\r\n";
  oss << "From: " << req.from() << "\r\n";
  std::string to = req.to();
  if (code > 100 && extract_tag(to).empty()) to += ";tag=" + random_hex(6);
  oss << "To: " << to << "\r\n"
      << "Call-ID: " << req.call_id() << "\r\n"
      << "CSeq: " << req.cseq() << "\r\n"
      << "Server: " << VOICE_CORE_UA << "\r\n";
  if (!extra_headers.empty()) oss << extra_headers;
  if (!body.empty()) oss << "Content-Type: " << content_type << "\r\n";
  oss << "Content-Length: " << body.size() << "\r\n\r\n" << body;
  return oss.str();
}

} // namespace jvc

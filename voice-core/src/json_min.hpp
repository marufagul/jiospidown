// json_min.hpp — Zero-dependency JSON parser/serializer and atomic file helpers.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#pragma once

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <map>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace jvc {

struct Json {
  enum Kind { Nul, Bol, Num, Str, Arr, Obj };
  Kind kind = Nul;
  bool b = false;
  double num = 0.0;
  std::string str;
  std::vector<Json> arr;
  std::map<std::string, Json> obj;

  static Json make_null() { return Json{}; }
  static Json make_bool(bool v) { Json j; j.kind = Bol; j.b = v; return j; }
  static Json make_num(double v) { Json j; j.kind = Num; j.num = v; return j; }
  static Json make_str(std::string v) { Json j; j.kind = Str; j.str = std::move(v); return j; }
  static Json make_arr() { Json j; j.kind = Arr; return j; }
  static Json make_obj() { Json j; j.kind = Obj; return j; }

  const Json* find(const std::string& k) const {
    if (kind != Obj) return nullptr;
    auto it = obj.find(k);
    return it == obj.end() ? nullptr : &it->second;
  }
  std::string str_or(const std::string& k, const std::string& def = "") const {
    auto* p = find(k);
    return (p && p->kind == Str) ? p->str : def;
  }
  int64_t int_or(const std::string& k, int64_t def = 0) const {
    auto* p = find(k);
    return (p && p->kind == Num) ? int64_t(p->num) : def;
  }
  bool bool_or(const std::string& k, bool def = false) const {
    auto* p = find(k);
    return (p && p->kind == Bol) ? p->b : def;
  }

  static void escape_str(std::string& out, const std::string& s) {
    out.push_back('"');
    for (unsigned char c : s) {
      if (c == '"') out += "\\\"";
      else if (c == '\\') out += "\\\\";
      else if (c == '\b') out += "\\b";
      else if (c == '\f') out += "\\f";
      else if (c == '\n') out += "\\n";
      else if (c == '\r') out += "\\r";
      else if (c == '\t') out += "\\t";
      else if (c < 0x20) {
        char buf[8]; std::snprintf(buf, sizeof(buf), "\\u%04x", c); out += buf;
      } else out.push_back(char(c));
    }
    out.push_back('"');
  }

  void dump_into(std::string& out) const {
    switch (kind) {
      case Nul: out += "null"; break;
      case Bol: out += (b ? "true" : "false"); break;
      case Num: {
        char buf[64];
        if (num == double(int64_t(num)) && num > -1e15 && num < 1e15)
          std::snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(num));
        else
          std::snprintf(buf, sizeof(buf), "%.6g", num);
        out += buf;
        break;
      }
      case Str: escape_str(out, str); break;
      case Arr: {
        out.push_back('[');
        for (size_t i = 0; i < arr.size(); ++i) {
          if (i) out.push_back(',');
          arr[i].dump_into(out);
        }
        out.push_back(']');
        break;
      }
      case Obj: {
        out.push_back('{');
        bool first = true;
        for (const auto& kv : obj) {
          if (!first) out.push_back(',');
          first = false;
          escape_str(out, kv.first);
          out.push_back(':');
          kv.second.dump_into(out);
        }
        out.push_back('}');
        break;
      }
    }
  }
  std::string dump() const { std::string s; dump_into(s); return s; }
};

class JsonParser {
  const std::string& src_;
  size_t i_ = 0;
  void ws() { while (i_ < src_.size() && (unsigned char)(src_[i_]) <= ' ') ++i_; }
  bool eat(char c) { ws(); if (i_ < src_.size() && src_[i_] == c) { ++i_; return true; } return false; }

  bool parse_str(std::string& out) {
    if (!eat('"')) return false;
    out.clear();
    while (i_ < src_.size()) {
      char c = src_[i_++];
      if (c == '"') return true;
      if (c == '\\') {
        if (i_ >= src_.size()) return false;
        char e = src_[i_++];
        switch (e) {
          case '"': out.push_back('"'); break;
          case '\\': out.push_back('\\'); break;
          case '/': out.push_back('/'); break;
          case 'b': out.push_back('\b'); break;
          case 'f': out.push_back('\f'); break;
          case 'n': out.push_back('\n'); break;
          case 'r': out.push_back('\r'); break;
          case 't': out.push_back('\t'); break;
          case 'u': {
            if (i_ + 4 > src_.size()) return false;
            unsigned cp = std::strtoul(src_.substr(i_, 4).c_str(), nullptr, 16);
            i_ += 4;
            if (cp < 0x80) out.push_back(char(cp));
            else if (cp < 0x800) {
              out.push_back(char(0xC0 | (cp >> 6)));
              out.push_back(char(0x80 | (cp & 0x3F)));
            } else {
              out.push_back(char(0xE0 | (cp >> 12)));
              out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
              out.push_back(char(0x80 | (cp & 0x3F)));
            }
            break;
          }
          default: return false;
        }
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

public:
  explicit JsonParser(const std::string& s) : src_(s) {}
  bool parse(Json& out, int depth = 0) {
    if (depth > 32) return false;
    ws();
    if (i_ >= src_.size()) return false;
    char c = src_[i_];
    if (c == '{') {
      ++i_;
      out = Json::make_obj();
      if (eat('}')) return true;
      while (true) {
        std::string k;
        if (!parse_str(k) || !eat(':')) return false;
        Json v;
        if (!parse(v, depth + 1)) return false;
        out.obj[std::move(k)] = std::move(v);
        if (eat('}')) return true;
        if (!eat(',')) return false;
      }
    }
    if (c == '[') {
      ++i_;
      out = Json::make_arr();
      if (eat(']')) return true;
      while (true) {
        Json v;
        if (!parse(v, depth + 1)) return false;
        out.arr.push_back(std::move(v));
        if (eat(']')) return true;
        if (!eat(',')) return false;
      }
    }
    if (c == '"') {
      out = Json::make_str("");
      return parse_str(out.str);
    }
    if (src_.compare(i_, 4, "true") == 0)  { i_ += 4; out = Json::make_bool(true);  return true; }
    if (src_.compare(i_, 5, "false") == 0) { i_ += 5; out = Json::make_bool(false); return true; }
    if (src_.compare(i_, 4, "null") == 0)  { i_ += 4; out = Json::make_null();      return true; }
    if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
      const char* start = src_.c_str() + i_;
      char* endp = nullptr;
      double val = std::strtod(start, &endp);
      if (endp == start) return false;
      i_ = size_t(endp - src_.c_str());
      out = Json::make_num(val);
      return true;
    }
    return false;
  }
};

inline bool parse_json(const std::string& text, Json& out) {
  JsonParser p(text);
  return p.parse(out);
}

inline std::string read_file_str(const std::string& path) {
  int fd = ::open(path.c_str(), O_RDONLY);
  if (fd < 0) return {};
  std::string out;
  char buf[4096];
  ssize_t r;
  while ((r = ::read(fd, buf, sizeof(buf))) > 0) out.append(buf, size_t(r));
  ::close(fd);
  return out;
}

inline bool write_file_atomic(const std::string& path, const std::string& content, mode_t mode = 0644) {
  auto slash = path.rfind('/');
  if (slash != std::string::npos) {
    std::string dir = path.substr(0, slash);
    for (size_t k = 1; k <= dir.size(); ++k) {
      if (k == dir.size() || dir[k] == '/') ::mkdir(dir.substr(0, k).c_str(), 0755);
    }
  }
  std::string tmp = path + ".tmp";
  int fd = ::open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC, mode);
  if (fd < 0) return false;
  size_t off = 0;
  while (off < content.size()) {
    ssize_t w = ::write(fd, content.data() + off, content.size() - off);
    if (w <= 0) { ::close(fd); ::unlink(tmp.c_str()); return false; }
    off += size_t(w);
  }
  ::fchmod(fd, mode);
  ::close(fd);
  return ::rename(tmp.c_str(), path.c_str()) == 0;
}

} // namespace jvc

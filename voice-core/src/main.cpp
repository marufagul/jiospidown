// main.cpp — Entry point for jio-voice-core daemon.
// Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
#include "engine.hpp"

#include <csignal>
#include <cstdio>
#include <string>

namespace {
volatile std::sig_atomic_t g_stop = 0;
volatile std::sig_atomic_t g_hup = 0;
void on_sig(int s) {
  if (s == SIGHUP) g_hup = 1;
  else g_stop = 1;
}
} // namespace

int main(int argc, char** argv) {
  std::string cfg = "/etc/jiospidown/voice.json";
  std::string status = "/tmp/jiospidown/voice-core.json";
  std::string calls = "/srv/jiospidown/voice/calls.json";

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    if (a == "--version" || a == "-v") {
      std::printf("jio-voice-core %s (%s)\n", jvc::VOICE_CORE_VERSION, jvc::VOICE_CORE_ORIGIN);
      return 0;
    }
    if (a == "--config" && i + 1 < argc) cfg = argv[++i];
    else if (a == "--status" && i + 1 < argc) status = argv[++i];
    else if (a == "--calls" && i + 1 < argc) calls = argv[++i];
  }

  std::signal(SIGINT, on_sig);
  std::signal(SIGTERM, on_sig);
  std::signal(SIGHUP, on_sig);
  std::signal(SIGPIPE, SIG_IGN);

  jvc::VoiceEngine eng(cfg, status, calls);
  if (!eng.start()) {
    std::fprintf(stderr, "jio-voice-core: failed to start (check %s and ports)\n", cfg.c_str());
    return 1;
  }
  std::printf("jio-voice-core %s listening SIP :%u WSS :%u\n",
              jvc::VOICE_CORE_VERSION, unsigned(eng.sip_port()), unsigned(eng.ws_port()));
  std::fflush(stdout);

  while (!g_stop) {
    if (g_hup) { g_hup = 0; eng.request_reload(); }
    eng.step(10);
  }
  eng.stop();
  return 0;
}

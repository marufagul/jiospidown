CXX ?= g++
STRIP ?= strip
MBED_INC ?= /tmp/mbtest/mbsrc/include
MBED_LIB ?= /tmp/mbtest/x86_lib

CXXFLAGS = -std=c++17 -Os -Wall -Wextra -Isrc -I$(MBED_INC) -ffunction-sections -fdata-sections
LDFLAGS ?= -Wl,--gc-sections -lpthread
LIBS = $(MBED_LIB)/libmbedtls.a $(MBED_LIB)/libmbedx509.a $(MBED_LIB)/libmbedcrypto.a

all: jio-voice-core test_voice_core

jio-voice-core: src/main.cpp src/engine.hpp src/sip_proto.hpp src/rtp.hpp src/ws_tls.hpp src/codec.hpp src/crypto.hpp src/dns_min.hpp src/json_min.hpp
	$(CXX) $(CXXFLAGS) src/main.cpp $(LIBS) $(LDFLAGS) -o $@
	$(STRIP) $@ || true

test_voice_core: tests/test_main.cpp src/engine.hpp src/sip_proto.hpp src/rtp.hpp src/ws_tls.hpp src/codec.hpp src/crypto.hpp src/dns_min.hpp src/json_min.hpp
	$(CXX) $(CXXFLAGS) tests/test_main.cpp $(LIBS) $(LDFLAGS) -o $@

test: test_voice_core
	./test_voice_core

clean:
	rm -f jio-voice-core test_voice_core

.PHONY: all test clean

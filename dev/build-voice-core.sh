#!/bin/sh
# Build static jio-voice-core companion binaries (Mbed TLS 3.6.8 + C++17 engine)
# Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SRC="$ROOT/voice-core"
OUT=${OUT_DIR:-"$ROOT/dist/voice-core"}
WORK=${WORK_DIR:-"$ROOT/dist/.voice-core-work"}
MBED_VER=${MBED_VER:-"3.6.8"}
MBED_URL=${MBED_URL:-"https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBED_VER/mbedtls-$MBED_VER.tar.bz2"}
TARGETS=${1:-"linux-amd64 linux-arm64"}

mkdir -p "$OUT" "$WORK"

ensure_mbed_src() {
  if [ -n "${MBED_SRC:-}" ] && [ -d "$MBED_SRC/include" ]; then
    echo "$MBED_SRC"
    return
  fi
  d="$WORK/mbedtls-$MBED_VER"
  if [ ! -d "$d/include" ]; then
    tb="$WORK/mbedtls-$MBED_VER.tar.bz2"
    if [ ! -f "$tb" ]; then
      echo "==> Downloading Mbed TLS $MBED_VER ..." >&2
      curl -fsSL "$MBED_URL" -o "$tb"
    fi
    echo "==> Extracting Mbed TLS $MBED_VER ..." >&2
    tar -xjf "$tb" -C "$WORK"
  fi
  echo "$d"
}

build_target() {
  tgt=$1
  mb_src=$(ensure_mbed_src)
  case "$tgt" in
    linux-amd64)
      cc=${AMD64_CC:-gcc}
      cxx=${AMD64_CXX:-g++}
      strip_bin=${AMD64_STRIP:-strip}
      ;;
    linux-arm64)
      cc=${ARM64_CC:-aarch64-linux-gnu-gcc}
      cxx=${ARM64_CXX:-aarch64-linux-gnu-g++}
      strip_bin=${ARM64_STRIP:-aarch64-linux-gnu-strip}
      ;;
    linux-arm)
      cc=${ARM_CC:-arm-linux-gnueabihf-gcc}
      cxx=${ARM_CXX:-arm-linux-gnueabihf-g++}
      strip_bin=${ARM_STRIP:-arm-linux-gnueabihf-strip}
      ;;
    *)
      echo "unknown target: $tgt (use linux-amd64, linux-arm64, linux-arm)" >&2
      exit 2
      ;;
  esac

  command -v "$cxx" >/dev/null 2>&1 || { echo "missing compiler: $cxx" >&2; exit 1; }

  # Reuse prebuilt Mbed TLS libs if supplied via env (e.g. X86_MBED_LIB / ARM64_MBED_LIB)
  lib_dir="$WORK/lib-$tgt"
  case "$tgt" in
    linux-amd64) [ -n "${AMD64_MBED_LIB:-}" ] && lib_dir="$AMD64_MBED_LIB" ;;
    linux-arm64) [ -n "${ARM64_MBED_LIB:-}" ] && lib_dir="$ARM64_MBED_LIB" ;;
    linux-arm)   [ -n "${ARM_MBED_LIB:-}" ]   && lib_dir="$ARM_MBED_LIB"   ;;
  esac

  if [ ! -f "$lib_dir/libmbedtls.a" ] || [ ! -f "$lib_dir/libmbedcrypto.a" ]; then
    echo "==> Building static Mbed TLS $MBED_VER for $tgt ..."
    bsrc="$WORK/mb-build-$tgt"
    rm -rf "$bsrc"
    cp -a "$mb_src" "$bsrc"
    rm -f "$bsrc/library/"*.o "$bsrc/library/"*.a
    make -C "$bsrc" lib \
      CC="$cc" \
      CFLAGS="-Os -ffunction-sections -fdata-sections -DMBEDTLS_NO_PLATFORM_ENTROPY=0" \
      -j"$(nproc 2>/dev/null || echo 2)" >/dev/null
    mkdir -p "$lib_dir"
    cp "$bsrc/library/libmbedtls.a" "$bsrc/library/libmbedx509.a" "$bsrc/library/libmbedcrypto.a" "$lib_dir/"
  fi

  echo "==> Building jio-voice-core ($tgt) ..."
  rm -f "$SRC/jio-voice-core" "$SRC/test_voice_core"
  make -C "$SRC" all \
    CXX="$cxx" \
    STRIP="$strip_bin" \
    MBED_INC="$mb_src/include" \
    MBED_LIB="$lib_dir" \
    LDFLAGS="-static -Wl,--gc-sections -lpthread"

  bin="$OUT/jio-voice-core-$tgt"
  tbin="$WORK/test_voice_core-$tgt"
  cp "$SRC/jio-voice-core" "$bin"
  cp "$SRC/test_voice_core" "$tbin"
  chmod 0755 "$bin" "$tbin"

  sz=$(wc -c < "$bin")
  echo "==> $bin: $sz bytes"
  if [ "$sz" -gt 5242880 ]; then
    echo "FAIL: $bin exceeds 5 MiB ($sz bytes)" >&2
    exit 1
  fi

  if [ "$tgt" = "linux-amd64" ] && [ "$(uname -m)" = "x86_64" ]; then
    "$tbin"
  elif [ "$tgt" = "linux-arm64" ] && [ "$(uname -m)" = "aarch64" ]; then
    "$tbin"
  fi
}

for t in $TARGETS; do
  build_target "$t"
done

(cd "$OUT" && rm -f SHA256SUMS && for f in jio-voice-core-linux-*; do [ -f "$f" ] || continue; sha256sum "$f" >> SHA256SUMS; sha256sum "$f" > "$f.sha256"; done)
echo "Done: $OUT"

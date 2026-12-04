#!/usr/bin/env bash
# Pasang paket host + Android NDK + llvm-mingw (dengan dukungan arm64ec).
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SUDO=""; [ "$(id -u)" -ne 0 ] && SUDO="sudo"
log "Paket apt"
$SUDO apt-get update -y
$SUDO apt-get install -y --no-install-recommends \
  build-essential git curl wget unzip xz-utils zstd ca-certificates pkg-config \
  flex bison gettext gperf autoconf automake libtool m4 perl python3 python3-pip \
  meson ninja-build cmake ccache jq libwayland-bin wayland-protocols xkb-data

mkdir -p "$TOOLCHAINS"
if [ ! -d "$NDK_HOME" ]; then
  log "Android NDK $NDK_VERSION"
  wget -q --show-progress -O "$TOOLCHAINS/ndk.zip" \
    "https://dl.google.com/android/repository/android-ndk-$NDK_VERSION-linux.zip"
  unzip -q "$TOOLCHAINS/ndk.zip" -d "$TOOLCHAINS" && rm "$TOOLCHAINS/ndk.zip"
fi
if [ ! -d "$LLVM_MINGW" ]; then
  log "llvm-mingw $LLVM_MINGW_VERSION"
  wget -q --show-progress -O "$TOOLCHAINS/llvm-mingw.tar.xz" \
    "https://github.com/mstorsjo/llvm-mingw/releases/download/$LLVM_MINGW_VERSION/llvm-mingw-$LLVM_MINGW_VERSION-ucrt-ubuntu-20.04-x86_64.tar.xz"
  tar -xf "$TOOLCHAINS/llvm-mingw.tar.xz" -C "$TOOLCHAINS" && rm "$TOOLCHAINS/llvm-mingw.tar.xz"
fi
[ -x "$LLVM_MINGW/bin/arm64ec-w64-mingw32-clang" ] || die "llvm-mingw tidak punya arm64ec-w64-mingw32-clang (pakai LLVM_MINGW_VERSION lebih baru)"
log "Host siap"

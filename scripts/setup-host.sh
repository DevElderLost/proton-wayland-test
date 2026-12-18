#!/usr/bin/env bash
# Pasang paket host + Android NDK + llvm-mingw (dengan dukungan arm64ec).
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
source "$(dirname "${BASH_SOURCE[0]}")/llvm-mingw.sh"

SUDO=""; [ "$(id -u)" -ne 0 ] && SUDO="sudo"
log "Paket apt"
$SUDO apt-get update -y
$SUDO apt-get install -y --no-install-recommends \
  build-essential git curl wget unzip xz-utils zstd ca-certificates pkg-config \
  flex bison gettext gperf autoconf automake libtool m4 perl python3 python3-pip \
  meson ninja-build cmake ccache jq patchelf binutils libwayland-dev libwayland-bin wayland-protocols xkb-data libfreetype-dev \
  libasound2-dev libpulse-dev \
  libglib2.0-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libgstreamer-gl1.0-0 libgl-dev

mkdir -p "$TOOLCHAINS"
if [ ! -d "$NDK_HOME" ]; then
  log "Android NDK $NDK_VERSION"
  wget -q --show-progress -O "$TOOLCHAINS/ndk.zip" \
    "https://dl.google.com/android/repository/android-ndk-$NDK_VERSION-linux.zip"
  unzip -q "$TOOLCHAINS/ndk.zip" -d "$TOOLCHAINS" && rm "$TOOLCHAINS/ndk.zip"
fi
install_llvm_mingw "$LLVM_MINGW_VERSION"
if [ "$BUILD_MODE" = biasa ]; then
  [ -x "$LLVM_MINGW/bin/x86_64-w64-mingw32-clang" ] && [ -x "$LLVM_MINGW/bin/i686-w64-mingw32-clang" ] \
    || die "llvm-mingw tidak punya target x86_64/i686-w64-mingw32"
elif ! ensure_arm64ec && [ "$LLVM_MINGW_VERSION" != "latest" ]; then
  echo "llvm-mingw $LLVM_MINGW_VERSION belum punya arm64ec, mencoba rilis terbaru..."
  LLVM_MINGW_REPO=mstorsjo/llvm-mingw install_llvm_mingw latest
fi
[ "$BUILD_MODE" = biasa ] || ensure_arm64ec || { ls "$LLVM_MINGW" "$LLVM_MINGW/bin" | head -n 80; die "llvm-mingw tidak punya target arm64ec-w64-mingw32"; }
echo "llvm-mingw: $(cat "$LLVM_MINGW/.version")"
log "Host siap"

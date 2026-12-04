#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/config/build.env"

WORK="${WORK:-$ROOT/work}"
TOOLCHAINS="${TOOLCHAINS:-$ROOT/toolchains}"
OUT="$ROOT/out"
DEPS="$WORK/deps-prefix"
NDK_HOME="$TOOLCHAINS/android-ndk-$NDK_VERSION"
NDK_BIN="$NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
LLVM_MINGW="$TOOLCHAINS/llvm-mingw-$LLVM_MINGW_VERSION-ucrt-ubuntu-20.04-x86_64"
TRIPLE=aarch64-linux-android
JOBS="${JOBS:-$(nproc)}"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

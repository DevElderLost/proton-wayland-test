#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/config/build.env"

WORK="${WORK:-$ROOT/work}"
TOOLCHAINS="${TOOLCHAINS:-$ROOT/toolchains}"
OUT="$ROOT/out"
NDK_HOME="$TOOLCHAINS/android-ndk-$NDK_VERSION"

# ---------- Seri Proton + mode build ----------
if [ -z "${PROTON_SERIES:-}" ]; then
  case "${SOURCE_REF:-}" in
    *10.0*|*proton_10*) PROTON_SERIES=10 ;;
    *11.0*|*proton_11*) PROTON_SERIES=11 ;;
    *9.0*|*proton_9*)   PROTON_SERIES=9 ;;
    *) case "${PROTON_VERSION:-}" in 9.*) PROTON_SERIES=9 ;; 10.*) PROTON_SERIES=10 ;; *) PROTON_SERIES=11 ;; esac ;;
  esac
fi
SRC_SUFFIX=""
case "${SOURCE_FLAVOR:=devlost}" in
  devlost) ;;
  ge)
    PROTON_SERIES=11; PATCH_SET=ge-proton-11; SRC_SUFFIX="-$GE_REF"
    : "${WCP_NAME:=$GE_REF-${BUILD_MODE:-arm64ec}}"
    case "${DESCRIPTION:-}" in ""|"Proton arm64ec (bionic) + winewayland.drv") DESCRIPTION="$GE_REF (bionic) + winewayland.drv" ;; esac
    export WCP_NAME DESCRIPTION ;;
  *) echo "SOURCE_FLAVOR harus devlost atau ge (dapat: $SOURCE_FLAVOR)" >&2; exit 1 ;;
esac
case "$PROTON_SERIES" in 9|10|11) ;; *) echo "PROTON_SERIES harus 9, 10 atau 11 (dapat: $PROTON_SERIES)" >&2; exit 1 ;; esac
if [ -z "${SOURCE_REF:-}" ]; then
  case "$PROTON_SERIES" in 9) SOURCE_REF=proton_9.0_arm64ec_add_steam ;; 10) SOURCE_REF=proton_10.0 ;; 11) SOURCE_REF=proton_11.0-3 ;; esac
fi
PATCH_SET="${PATCH_SET:-proton-$PROTON_SERIES}"
BUILD_MODE="${BUILD_MODE:-arm64ec}"
case "$BUILD_MODE" in
  arm64ec) TRIPLE=aarch64-linux-android; WIN_ARCHS=arm64ec,aarch64,i386; UNIX_ARCH=aarch64; ARCH_LABEL=arm64ec; ABI_DIR=arm64-v8a ;;
  biasa)   TRIPLE=x86_64-linux-android;  WIN_ARCHS=x86_64,i386;          UNIX_ARCH=x86_64;  ARCH_LABEL=x86_64;  ABI_DIR=x86_64 ;;
  *) echo "BUILD_MODE harus arm64ec atau biasa (dapat: $BUILD_MODE)" >&2; exit 1 ;;
esac
if [ "$BUILD_MODE" = biasa ] && [ "$PROTON_SERIES" = 9 ]; then
  echo "Mode biasa hanya untuk Proton 10/11 (Proton 9 hanya arm64ec)" >&2; exit 1
fi
DEPS="$WORK/deps-prefix"; [ "${BUILD_MODE:-arm64ec}" = biasa ] && DEPS="$WORK/deps-prefix-biasa"
NDK_BIN="$NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
LLVM_MINGW="$TOOLCHAINS/llvm-mingw"
JOBS="${JOBS:-$(nproc)}"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

#!/usr/bin/env bash
# Pakai:  ./build.sh --version 11.0-2 --code 3 [--ref <branch/tag/sha>] [--repo <url>] [--sdk 28|35]
#                    [--compression zstd|xz] [--series 9|10|11] [--mode arm64ec|biasa]
#                    [--source devlost|ge] [--ge-ref <tag>]
#                    [--format wcp|tar.xz|tar.zst|all] [--prefix-pack <url|path>] [--no-x11] [--skip-setup]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
SKIP_SETUP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --version) export PROTON_VERSION="$2"; shift 2 ;;
    --code) export VERSION_CODE="$2"; shift 2 ;;
    --repo) export SOURCE_REPO="$2"; shift 2 ;;
    --ref) export SOURCE_REF="$2"; shift 2 ;;
    --source) export SOURCE_FLAVOR="$2"; shift 2 ;;
    --ge-ref) export GE_REF="$2"; shift 2 ;;
    --sdk) export ANDROID_SDK="$2"; shift 2 ;;
    --format) export OUTPUT_FORMAT="$2"; shift 2 ;;
    --compression) export WCP_COMPRESSION="$2"; shift 2 ;;
    --series) export PROTON_SERIES="$2"; shift 2 ;;
    --mode) export BUILD_MODE="$2"; shift 2 ;;
    --prefix-pack) export PREFIX_PACK_SOURCE="$2"; shift 2 ;;
    --no-x11) export ENABLE_X11=0; shift ;;
    --skip-setup) SKIP_SETUP=1; shift ;;
    -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
    *) echo "Argumen tidak dikenal: $1" >&2; exit 1 ;;
  esac
done
[ "$SKIP_SETUP" = 1 ] || bash scripts/setup-host.sh
bash scripts/build-deps.sh
bash scripts/build-wine.sh
bash scripts/build-mesa-egl.sh
bash scripts/package-wcp.sh

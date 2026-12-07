#!/usr/bin/env bash
# Fungsi pasang llvm-mingw (dipakai setup-host.sh). Butuh common.sh sudah di-source.

_gh_api() { # url -> json (kosong bila gagal)
  local auth=()
  [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  curl -fsSL --retry 3 ${auth[@]+"${auth[@]}"} "$1" 2>/dev/null || true
}

install_llvm_mingw() { # $1 = tag rilis atau "latest"
  local ver=$1 json ep tag url repo="${LLVM_MINGW_REPO:-mstorsjo/llvm-mingw}"
  if [ "$ver" != "latest" ] && [ "$(cat "$LLVM_MINGW/.version" 2>/dev/null)" = "$repo@$ver" ]; then return 0; fi
  if [ "$ver" = "latest" ]; then ep=latest; else ep="tags/$ver"; fi
  json="$(_gh_api "https://api.github.com/repos/$repo/releases/$ep")"
  tag="$(jq -r '.tag_name // empty' <<<"$json" 2>/dev/null || true)"
  url="$(jq -r '[.assets[].browser_download_url | select(test("ucrt-ubuntu-[0-9.]+-x86_64\\.tar\\.xz$"))][0] // empty' <<<"$json" 2>/dev/null || true)"
  if [ -z "$tag" ] || [ -z "$url" ]; then   # API gagal -> pakai URL tebakan
    [ "$ver" = "latest" ] && die "tidak bisa membaca rilis llvm-mingw terbaru dari GitHub API"
    tag="$ver"; url="https://github.com/$repo/releases/download/$ver/llvm-mingw-$ver-ucrt-ubuntu-22.04-x86_64.tar.xz"
  fi
  tag="$repo@$tag"
  if [ "$(cat "$LLVM_MINGW/.version" 2>/dev/null)" = "$tag" ]; then return 0; fi
  log "llvm-mingw $tag"
  rm -rf "$LLVM_MINGW"; mkdir -p "$LLVM_MINGW"
  wget -q -O "$TOOLCHAINS/llvm-mingw.tar.xz" "$url"
  tar -xf "$TOOLCHAINS/llvm-mingw.tar.xz" -C "$LLVM_MINGW" --strip-components=1
  rm -f "$TOOLCHAINS/llvm-mingw.tar.xz"
  echo "$tag" > "$LLVM_MINGW/.version"
}

# Pastikan wrapper arm64ec-w64-mingw32-* ada. Kalau hanya wrapper aarch64 yang ada tapi
# sysroot arm64ec-w64-mingw32/ tersedia, buat wrapper dengan menyalin yang aarch64
# (wrapper llvm-mingw menurunkan target dari nama file-nya).
ensure_arm64ec() {
  [ -x "$LLVM_MINGW/bin/arm64ec-w64-mingw32-clang" ] && return 0
  if [ -d "$LLVM_MINGW/arm64ec-w64-mingw32" ]; then
    local f n
    for f in "$LLVM_MINGW"/bin/aarch64-w64-mingw32-*; do
      n="${f##*/}"; n="arm64ec-w64-mingw32-${n#aarch64-w64-mingw32-}"
      [ -e "$LLVM_MINGW/bin/$n" ] || cp -P "$f" "$LLVM_MINGW/bin/$n"
    done
  fi
  [ -x "$LLVM_MINGW/bin/arm64ec-w64-mingw32-clang" ]
}

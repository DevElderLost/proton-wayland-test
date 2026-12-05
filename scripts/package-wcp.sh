#!/usr/bin/env bash
# Bungkus hasil build sesuai OUTPUT_FORMAT (pisahkan dengan koma, atau "all"):
#   wcp     -> .wcp  (profile.json + bin/ lib/ share/ + prefixPack.txz), kompresi WCP_COMPRESSION
#   tar.xz  -> .tar.xz  (bin/ lib/ share/ saja, TANPA prefixPack & profile.json)
#   tar.zst -> .tar.zst (idem)
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
STAGE="$WORK/stage"
[ -d "$STAGE/bin" ] || die "Stage kosong, jalankan scripts/build-wine.sh dulu"

NAME="${WCP_NAME:-proton-${PROTON_VERSION}-arm64ec}"
mkdir -p "$OUT" "$STAGE/lib" "$STAGE/share"

log "Sertakan pustaka native (wayland/xkbcommon/xkbregistry/xml2/ffi/freetype${BUNDLE_X11_LIBS:+ + X11})"
bundle() { local f; for f in "$@"; do [ -e "$f" ] && cp -L "$f" "$STAGE/lib/$(basename "$f")"; done; return 0; }
bundle "$DEPS"/lib/libwayland-client.so.0 "$DEPS"/lib/libwayland-cursor.so.0 \
       "$DEPS"/lib/libxkbcommon.so.0 "$DEPS"/lib/libxkbregistry.so.0 "$DEPS"/lib/libxml2.so.2 \
       "$DEPS"/lib/libffi.so.8 "$DEPS"/lib/libfreetype.so.6
if [ "$ENABLE_X11" = "1" ] && [ "$BUNDLE_X11_LIBS" = "1" ]; then
  shopt -s nullglob
  bundle "$DEPS"/lib/libX*.so.[0-9] "$DEPS"/lib/libxcb*.so.[0-9] "$DEPS"/lib/libxcb*.so.[0-9][0-9]
  shopt -u nullglob
fi

# Data keymap untuk winewayland (Android tidak punya /usr/share/X11/xkb)
if [ -d /usr/share/X11/xkb ]; then
  mkdir -p "$STAGE/share/X11"; rm -rf "$STAGE/share/X11/xkb"
  cp -rL /usr/share/X11/xkb "$STAGE/share/X11/xkb"
fi

FORMATS="${OUTPUT_FORMAT:-wcp}"; [ "$FORMATS" = "all" ] && FORMATS="wcp,tar.xz,tar.zst"
FORMATS=",${FORMATS// /},"
want() { [[ "$FORMATS" == *",$1,"* ]]; }
for f in ${FORMATS//,/ }; do
  case "$f" in wcp|tar.xz|tar.zst) ;; *) die "OUTPUT_FORMAT tidak dikenal: $f (pilih wcp, tar.xz, tar.zst, all)";; esac
done

compress() { # $1=zstd|xz  $2=file keluaran  sisanya = daftar entri di $STAGE
  local c=$1 file=$2; shift 2
  case "$c" in
    zstd) tar -C "$STAGE" -cf - "$@" | zstd -19 -T0 -q -f -o "$file" ;;
    xz)   tar -C "$STAGE" -cf - "$@" | xz -9 -T0 > "$file" ;;
    *)    die "kompresi harus zstd atau xz" ;;
  esac
  ( cd "$OUT" && sha256sum "$(basename "$file")" > "$(basename "$file").sha256" )
  log "Selesai: $file ($(du -h "$file" | cut -f1))"
}

# ---------- tar polos (tanpa prefixPack & profile.json) ----------
rm -f "$STAGE/prefixPack.txz" "$STAGE/profile.json"
PLAIN=(); while IFS= read -r e; do PLAIN+=("$e"); done < <(ls -A "$STAGE")
want tar.xz  && compress xz   "$OUT/$NAME.tar.xz"  "${PLAIN[@]}"
want tar.zst && compress zstd "$OUT/$NAME.tar.zst" "${PLAIN[@]}"

# ---------- .wcp ----------
if want wcp; then
  HAS_PREFIX=0
  if [ -n "$PREFIX_PACK_SOURCE" ]; then
    log "Ambil prefixPack dari $PREFIX_PACK_SOURCE"
    TMP="$WORK/prefix-src"; rm -rf "$TMP"; mkdir -p "$TMP"
    case "$PREFIX_PACK_SOURCE" in
      http*) curl -fsSL --retry 3 -o "$TMP/src" "$PREFIX_PACK_SOURCE" ;;
      *)     cp "$PREFIX_PACK_SOURCE" "$TMP/src" ;;
    esac
    if tar -tf "$TMP/src" 2>/dev/null | grep -qx 'prefixPack.txz'; then
      tar -xf "$TMP/src" -C "$TMP" prefixPack.txz && cp "$TMP/prefixPack.txz" "$STAGE/prefixPack.txz"
    else
      cp "$TMP/src" "$STAGE/prefixPack.txz"
    fi
    HAS_PREFIX=1
  else
    echo "PERINGATAN: PREFIX_PACK_SOURCE kosong -> .wcp tanpa prefixPack.txz (pakai prefixPack dari Proton/wcp lain)."
  fi

  export PROTON_VERSION VERSION_CODE DESCRIPTION
  python3 - "$STAGE" "$HAS_PREFIX" <<'PYEOF'
import json, os, sys
stage, has_prefix = sys.argv[1], sys.argv[2] == "1"
wine = {"binPath": "bin", "libPath": "lib"}
if has_prefix:
    wine["prefixPack"] = "prefixPack.txz"
profile = {
    "type": "Proton",
    "versionName": os.environ["PROTON_VERSION"] + "-arm64ec",
    "versionCode": int(os.environ["VERSION_CODE"]),
    "description": os.environ["DESCRIPTION"],
    "wine": wine,
}
json.dump(profile, open(os.path.join(stage, "profile.json"), "w"), indent=2)
PYEOF
  ENTRIES=(); while IFS= read -r e; do ENTRIES+=("$e"); done < <(ls -A "$STAGE")
  compress "$WCP_COMPRESSION" "$OUT/$NAME.wcp" "${ENTRIES[@]}"
  cat "$STAGE/profile.json"; echo
fi

#!/usr/bin/env bash
# Bungkus hasil build menjadi .wcp (tar zstd/xz berisi profile.json, bin/, lib/, share/, prefixPack.txz)
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
STAGE="$WORK/stage"
[ -d "$STAGE/bin" ] || die "Stage kosong, jalankan scripts/build-wine.sh dulu"

NAME="${WCP_NAME:-proton-${PROTON_VERSION}-arm64ec}"
mkdir -p "$OUT" "$STAGE/lib" "$STAGE/share"

log "Sertakan pustaka native (wayland/xkbcommon/ffi/freetype${BUNDLE_X11_LIBS:+ + X11})"
bundle() { local f; for f in "$@"; do [ -e "$f" ] && cp -L "$f" "$STAGE/lib/$(basename "$f")"; done; return 0; }
bundle "$DEPS"/lib/libwayland-client.so.0 "$DEPS"/lib/libwayland-cursor.so.0 \
       "$DEPS"/lib/libxkbcommon.so.0 "$DEPS"/lib/libffi.so.8 "$DEPS"/lib/libfreetype.so.6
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

# prefixPack.txz
rm -f "$STAGE/prefixPack.txz"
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

# profile.json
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
case "$WCP_COMPRESSION" in
  zstd) FILE="$OUT/$NAME.wcp"; tar -C "$STAGE" -cf - "${ENTRIES[@]}" | zstd -19 -T0 -q -o "$FILE" -f ;;
  xz)   FILE="$OUT/$NAME.wcp"; tar -C "$STAGE" -cf - "${ENTRIES[@]}" | xz -9 -T0 > "$FILE" ;;
  *)    die "WCP_COMPRESSION harus zstd atau xz" ;;
esac
( cd "$OUT" && sha256sum "$(basename "$FILE")" > "$(basename "$FILE").sha256" )
log "Selesai: $FILE ($(du -h "$FILE" | cut -f1))"
cat "$STAGE/profile.json"

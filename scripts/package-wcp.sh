#!/usr/bin/env bash
# Bungkus hasil build sesuai OUTPUT_FORMAT (pisahkan dengan koma, atau "all"):
#   wcp     -> .wcp  (profile.json + bin/ lib/ share/ + prefixPack.txz), kompresi WCP_COMPRESSION
#   tar.xz  -> .tar.xz  (bin/ lib/ share/ saja, TANPA prefixPack & profile.json)
#   tar.zst -> .tar.zst (idem)
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
STAGE="$WORK/stage"
[ -d "$STAGE/bin" ] || die "Stage kosong, jalankan scripts/build-wine.sh dulu"

NAME="${WCP_NAME:-proton-${PROTON_VERSION}-${ARCH_LABEL}}"
mkdir -p "$OUT" "$STAGE/lib" "$STAGE/share"

log "Sertakan pustaka native (wayland/xkbcommon/xkbregistry/xml2/ffi/freetype${BUNDLE_X11_LIBS:+ + X11})"
bundle() { local f; for f in "$@"; do [ -e "$f" ] && cp -L "$f" "$STAGE/lib/$(basename "$f")"; done; return 0; }
bundle "$DEPS"/lib/libwayland-client.so.0 "$DEPS"/lib/libwayland-cursor.so.0 \
       "$DEPS"/lib/libxkbcommon.so.0 "$DEPS"/lib/libxkbregistry.so.0 "$DEPS"/lib/libxml2.so.2 \
       "$DEPS"/lib/libffi.so.8 "$DEPS"/lib/libfreetype.so.6
# winewayland.so mencatat NEEDED dengan nama TANPA versi (libwayland-client.so, libwayland-egl.so, libxkbcommon.so,
# libxkbregistry.so), sedangkan bundle() di atas hanya menyalin nama berversi (*.so.0) dan diam-diam melewatkan yang
# tidak ada -> arsip keluar tanpa satu pun pustaka, dlopen gagal dan Wine melapor "no driver could be loaded".
# Di sini pustaka diambil dari NEEDED yang sebenarnya (rekursif), disalin dengan NAMA PERSIS seperti yang diminta,
# dan build gagal bila ada yang tidak ketemu. Dicari pemuat Android lewat RUNPATH ($ORIGIN), karena Winlator hanya
# mengisi LD_LIBRARY_PATH dengan imagefs/usr/lib dan /system/lib64.
READELF="$(command -v llvm-readelf || command -v readelf || true)"
[ -n "$READELF" ] || die "readelf tidak ditemukan (apt: binutils)"
needed_of() { "$READELF" -d "$1" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p'; }
find_dep() { local n=$1 f; for f in "$DEPS/lib/$n" "$DEPS/lib/$n".[0-9]*; do [ -e "$f" ] && { echo "$f"; return 0; }; done; return 1; }
is_system_lib() { case "$1" in libc.so|libm.so|libdl.so|liblog.so|libz.so|libandroid.so|libEGL.so|libGLESv1_CM.so|libGLESv2.so|libvulkan.so|libstdc++.so|ntdll.so|win32u.so) return 0;; esac; return 1; }
UNIX_DIR="$STAGE/lib/wine/${UNIX_ARCH}-unix"
WL_SO="$UNIX_DIR/winewayland.so"
BUNDLED=()
if [ -f "$WL_SO" ]; then
  queue=("$WL_SO"); seen=" "; missing=()
  while [ "${#queue[@]}" -gt 0 ]; do
    item="${queue[0]}"; queue=("${queue[@]:1}")
    for n in $(needed_of "$item"); do
      case "$seen" in *" $n "*) continue;; esac
      seen+="$n "
      is_system_lib "$n" && continue
      [ -e "$UNIX_DIR/$n" ] && continue
      if src="$(find_dep "$n")"; then
        cp -L "$src" "$STAGE/lib/$n"; chmod 755 "$STAGE/lib/$n"
        log "bundle $n <- $src"
        BUNDLED+=("$STAGE/lib/$n"); queue+=("$STAGE/lib/$n")
      else
        missing+=("$n (dibutuhkan $(basename "$item"))")
      fi
    done
  done
  [ "${#missing[@]}" -eq 0 ] || die "Pustaka NEEDED tidak ditemukan di $DEPS/lib: ${missing[*]}"
  command -v patchelf >/dev/null || die "patchelf tidak ada (apt: patchelf)"
  patchelf --set-rpath '$ORIGIN/../..' "$WL_SO"
  for b in "${BUNDLED[@]}"; do patchelf --set-rpath '$ORIGIN' "$b"; done
  log "RUNPATH winewayland.so = \$ORIGIN/../.. ; ${#BUNDLED[@]} pustaka bundel = \$ORIGIN"

  # PENYEBAB CRASH "Wine tanpa driver display" (log Winlator):
  #   dlopen failed: cannot find "libxkbcommon.so" from verneed[0] in DT_NEEDED list for ".../winewayland.so"
  # winewayland.so memakai symbol versioning libxkbcommon, jadi .gnu.version_r (verneed) menyimpan NAMA FILE
  # pustaka itu. Pemuat bionic mencocokkan nama tsb dengan DT_SONAME pustaka yang dimuat (BUKAN dengan nama berkas
  # atau DT_NEEDED). Pustaka dibundel dengan nama berkas = NEEDED, tetapi DT_SONAME di dalamnya bisa berbeda atau
  # kosong (mis. salinan libxkbcommon.so.0 yang diganti nama menjadi libxkbcommon.so) -> dlopen ditolak walau
  # berkasnya ada. Di glibc cek ini tidak ada, jadi hanya terlihat di Android. Samakan SONAME dengan verneed.
  soname_of() { "$READELF" -d "$1" 2>/dev/null | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p' | head -n 1; }
  verneed_of() { # kosong bila DT_VERNEED sudah dibuang dari .dynamic (pemuat bionic mengabaikan section-nya)
    "$READELF" -d "$1" 2>/dev/null | grep -q '(VERNEED)' || return 0
    "$READELF" -V "$1" 2>/dev/null | sed -n 's/.*Version: *[0-9][0-9]* *File: *\([^ ]*\).*/\1/p'
  }
  lib_stem() { local s="${1##*/}"; echo "${s%%.so*}"; }
  fix_soname() { # $1 = berkas pemakai (winewayland.so atau pustaka bundel)
    local f=$1 n v want have lib
    for n in $(needed_of "$f"); do
      is_system_lib "$n" && continue
      lib="$STAGE/lib/$n"; [ -f "$lib" ] || continue
      want="$n"
      for v in $(verneed_of "$f"); do
        is_system_lib "$v" && continue
        if [ "$v" = "$n" ]; then want="$n"; break; fi
        if [ "$(lib_stem "$v")" = "$(lib_stem "$n")" ]; then want="$v"; fi
      done
      have="$(soname_of "$lib")"
      if [ "$have" != "$want" ]; then
        log "SONAME $n: '${have:-<kosong>}' -> '$want' (cocokkan verneed milik $(basename "$f"))"
        patchelf --set-soname "$want" "$lib"
      fi
    done
  }
  for f in "$WL_SO" "${BUNDLED[@]}"; do fix_soname "$f"; done

  # Lapis kedua, tidak bergantung pada SONAME: buang DT_VERSYM/DT_VERNEED/DT_VERNEEDNUM dari winewayland.so DAN
  # semua pustaka bundelnya. Pemuat bionic mencocokkan nama file di verneed dengan DT_SONAME pustaka yang MEMANG
  # termuat; LD_LIBRARY_PATH Winlator mencari imagefs/usr/lib dan /system/lib64 LEBIH DULU daripada RUNPATH, jadi
  # libxkbcommon.so/libxml2.so milik imagefs (SONAME lain) bisa menggantikan salinan bundel walau SONAME bundel
  # sudah benar -> 'cannot find "libxkbcommon.so" from verneed[0]' -> winewayland.drv mati -> Wine tanpa driver.
  # Pustaka-pustaka ini tiap simbolnya hanya punya satu versi, jadi lookup tanpa versi tetap benar.
  python3 - "$WL_SO" "${BUNDLED[@]}" <<'PYEOF'
import struct, sys
DROP = {0x6ffffff0, 0x6ffffffe, 0x6fffffff}  # DT_VERSYM, DT_VERNEED, DT_VERNEEDNUM
for path in sys.argv[1:]:
    data = bytearray(open(path, "rb").read())
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        sys.exit("bukan ELF64 little-endian: " + path)
    e_phoff, = struct.unpack_from("<Q", data, 0x20)
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 0x36)
    dyn = None
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, = struct.unpack_from("<I", data, off)
        if p_type == 2:  # PT_DYNAMIC
            p_offset, = struct.unpack_from("<Q", data, off + 8)
            p_filesz, = struct.unpack_from("<Q", data, off + 32)
            dyn = (p_offset, p_filesz)
            break
    if dyn is None:
        sys.exit("PT_DYNAMIC tidak ada: " + path)
    start, size = dyn
    entries = []
    for o in range(start, start + size, 16):
        tag, val = struct.unpack_from("<qQ", data, o)
        entries.append((tag, val))
        if tag == 0:
            break
    kept = [e for e in entries if e[0] not in DROP]
    dropped = len(entries) - len(kept)
    if dropped:
        kept += [(0, 0)] * (size // 16 - len(kept))
        for i, (tag, val) in enumerate(kept):
            struct.pack_into("<qQ", data, start + i * 16, tag, val)
        open(path, "wb").write(data)
    print("%s: %d entri versioning dibuang dari .dynamic" % (path.rsplit("/", 1)[-1], dropped))
PYEOF
  # Verifikasi akhir meniru pemuat Android: tiap NEEDED non-sistem milik winewayland.so dan pustaka bundel harus
  # ditemukan lewat RUNPATH ($ORIGIN) masing-masing. Tanpa ini paket bisa lolos build tetapi di Winlator
  # dlopen gagal ("cannot find libxkbcommon.so") -> Wine tanpa driver display -> crash.
  verify_fail=()
  for f in "$WL_SO" "${BUNDLED[@]}"; do
    rp="$("$READELF" -d "$f" 2>/dev/null | sed -n 's/.*(RUNPATH).*\[\(.*\)\].*/\1/p; s/.*(RPATH).*\[\(.*\)\].*/\1/p' | head -n 1)"
    [ -n "$rp" ] || { verify_fail+=("$(basename "$f"): tanpa RUNPATH"); continue; }
    dir="$(dirname "$f")"
    sonames=" "; stems=" "
    for n in $(needed_of "$f"); do
      is_system_lib "$n" && continue
      ok=0
      IFS=: read -r -a rps <<< "$rp"
      for r in "${rps[@]}"; do
        if [ -e "${r//\$ORIGIN/$dir}/$n" ]; then
          ok=1; sonames+="$(soname_of "${r//\$ORIGIN/$dir}/$n") "; stems+="$(lib_stem "$n") "; break
        fi
      done
      [ "$ok" = 1 ] || verify_fail+=("$(basename "$f") -> $n tidak ketemu lewat RUNPATH '$rp'")
    done
    # Tiru cek verneed pemuat bionic: nama file di .gnu.version_r harus sama dengan DT_SONAME salah satu anak.
    for v in $(verneed_of "$f"); do
      is_system_lib "$v" && continue
      case "$stems" in *" $(lib_stem "$v") "*) ;; *) continue;; esac
      case "$sonames" in
        *" $v "*) ;;
        *) verify_fail+=("$(basename "$f"): verneed '$v' != SONAME pustaka NEEDED (${sonames# }) -> dlopen 'cannot find \"$v\" from verneed'") ;;
      esac
    done
  done
  [ "${#verify_fail[@]}" -eq 0 ] || die "Verifikasi pustaka winewayland gagal: ${verify_fail[*]}"
  log "Verifikasi OK: NEEDED ditemukan lewat RUNPATH dan SONAME cocok dengan verneed"
else
  log "winewayland.so tidak ada di stage; lewati bundling pustaka wayland"
fi

# Mesa EGL + Zink (scripts/build-mesa-egl.sh) -> OpenGL di winewayland.drv. libwayland-client.so/libffi.so Termux
# menimpa salinan di atas karena Mesa ditaut ke libwayland 1.24 (ABI-nya superset versi yang dipakai winewayland).
MESA_OUT="$WORK/mesa-egl/out/lib"
if [ "$PROTON_SERIES" != 9 ] && [ "${ENABLE_MESA_EGL:-1}" = "1" ] && [ "$UNIX_ARCH" = aarch64 ]; then
  [ -f "$MESA_OUT/libEGL.so.1" ] || die "Mesa EGL tidak ada di $MESA_OUT (jalankan scripts/build-mesa-egl.sh)"
  for f in "$MESA_OUT"/*.so*; do cp -L "$f" "$STAGE/lib/"; chmod 755 "$STAGE/lib/$(basename "$f")"; done
  # win32u.so men-dlopen libEGL.so.1: cari juga di lib/ paket bila LD_LIBRARY_PATH tidak memuatnya.
  [ -f "$UNIX_DIR/win32u.so" ] && patchelf --set-rpath '$ORIGIN:$ORIGIN/../..' "$UNIX_DIR/win32u.so"
  log "Mesa EGL dibundel: $(ls "$MESA_OUT" | tr '\n' ' ')"
fi

if [ "$ENABLE_X11" = "1" ] && [ "$BUNDLE_X11_LIBS" = "1" ]; then
  shopt -s nullglob
  bundle "$DEPS"/lib/libX*.so.[0-9] "$DEPS"/lib/libxcb*.so.[0-9] "$DEPS"/lib/libxcb*.so.[0-9][0-9]
  shopt -u nullglob
fi

# Driver audio harus ada di paket; kalau tidak, Wine senyap di mode ALSA maupun Pulse.
if [ "${ENABLE_AUDIO:-1}" = "1" ]; then
  for d in winealsa winepulse; do
    [ -f "$UNIX_DIR/$d.so" ] || die "$d.so tidak ada di stage (driver audio tidak terbangun)"
    log "$d.so NEEDED (harus ada di imagefs Winlator saat runtime): $(needed_of "$UNIX_DIR/$d.so" | tr '\n' ' ')"
  done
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
  elif [ -f "$ROOT/prefix/proton-$PROTON_SERIES.0/prefixPack.txz" ]; then
    # prefixPack bawaan repo (Proton 10/11), tanpa URL. Isi lewat scripts/import-prefix.sh.
    log "prefixPack bawaan repo: prefix/proton-$PROTON_SERIES.0/prefixPack.txz"
    cp "$ROOT/prefix/proton-$PROTON_SERIES.0/prefixPack.txz" "$STAGE/prefixPack.txz"
    HAS_PREFIX=1
  else
    echo "PERINGATAN: PREFIX_PACK_SOURCE kosong dan tidak ada prefix/proton-$PROTON_SERIES.0/prefixPack.txz -> .wcp tanpa prefixPack.txz (pakai prefixPack dari Proton/wcp lain)."
  fi

  export PROTON_VERSION VERSION_CODE DESCRIPTION ARCH_LABEL
  python3 - "$STAGE" "$HAS_PREFIX" <<'PYEOF'
import json, os, sys
stage, has_prefix = sys.argv[1], sys.argv[2] == "1"
wine = {"binPath": "bin", "libPath": "lib"}
if has_prefix:
    wine["prefixPack"] = "prefixPack.txz"
profile = {
    "type": "Proton",
    "versionName": os.environ["PROTON_VERSION"] + "-" + os.environ["ARCH_LABEL"],
    "versionCode": int(os.environ["VERSION_CODE"]),
    "description": os.environ["DESCRIPTION"],
    # Winlator ContentsManager.readProfile memakai getJSONArray("files") -> WAJIB ada, kalau tidak ERROR_BADPROFILE
    "files": [],
    "wine": wine,
}
json.dump(profile, open(os.path.join(stage, "profile.json"), "w"), indent=2)
PYEOF
  ENTRIES=(); while IFS= read -r e; do ENTRIES+=("$e"); done < <(ls -A "$STAGE")
  compress "$WCP_COMPRESSION" "$OUT/$NAME.wcp" "${ENTRIES[@]}"
  cat "$STAGE/profile.json"; echo
fi

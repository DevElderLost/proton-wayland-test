#!/usr/bin/env bash
# Build Wine/Proton: PE (arm64ec + aarch64 + i386) via llvm-mingw, sisi unix via NDK bionic.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SDK="$ANDROID_SDK"
SRC="$WORK/wine-src"; TOOLS="$WORK/wine-tools"; BLD="$WORK/wine-build"; STAGE="$WORK/stage"
[ -x "$NDK_BIN/${TRIPLE}${SDK}-clang" ] || die "NDK belum terpasang"
[ -d "$DEPS/lib/pkgconfig" ] || die "Jalankan scripts/build-deps.sh dulu"

# ---------- Source ----------
if [ ! -d "$SRC/.git" ]; then
  log "Clone $SOURCE_REPO ${SOURCE_REF:+($SOURCE_REF)}"
  if [ -n "$SOURCE_REF" ]; then
    git clone --depth 1 --branch "$SOURCE_REF" "$SOURCE_REPO" "$SRC" 2>/dev/null \
      || { git clone "$SOURCE_REPO" "$SRC"; git -C "$SRC" checkout "$SOURCE_REF"; }
  else
    git clone --depth 1 "$SOURCE_REPO" "$SRC"
  fi
  git -C "$SRC" submodule update --init --recursive --depth 1 || true
  for p in "$ROOT"/patches/*.patch; do
    [ -e "$p" ] || continue
    log "Terapkan patch tambahan: $(basename "$p")"; git -C "$SRC" apply "$p"
  done
fi
# Fork Proton biasanya tidak menyertakan `configure` hasil generate -> buat dengan autoreconf
if [ ! -x "$SRC/configure" ]; then
  log "autoreconf (configure belum ada di source)"
  ( cd "$SRC" && autoreconf -f ) || die "autoreconf gagal"
  [ -x "$SRC/configure" ] || die "configure tidak terbentuk setelah autoreconf"
fi
# File hasil generate yang biasanya ikut ter-commit di Wine upstream, tapi tidak ada di fork ini
gen_missing() { local f; for f in "$@"; do [ -e "$SRC/$f" ] || return 0; done; return 1; }
if gen_missing server/request.h server/trace.c include/wine/server_protocol.h; then
  log "generate: tools/make_requests"
  ( cd "$SRC" && perl ./tools/make_requests ) || die "make_requests gagal"
fi
if gen_missing include/wine/vulkan.h include/wine/vulkan_driver.h; then
  log "generate: dlls/winevulkan/make_vulkan"
  ( cd "$SRC/dlls/winevulkan" && { python3 ./make_vulkan || python3 ./make_vulkan -X; } ) \
    || die "make_vulkan gagal (butuh vk.xml/video.xml di dlls/winevulkan atau akses internet)"
  gen_missing include/wine/vulkan.h && die "include/wine/vulkan.h tetap tidak terbentuk"
fi
[ -d "$SRC/dlls/winewayland.drv" ] || die "Source ini tidak punya dlls/winewayland.drv (Wine terlalu lama?)"
log "Source: $(git -C "$SRC" log -1 --format='%h %s')"

# ---------- Tools native (host) ----------
if [ ! -f "$TOOLS/.done" ]; then
  log "Build wine-tools (host)"
  rm -rf "$TOOLS"; mkdir -p "$TOOLS"
  ( cd "$TOOLS"
    env -u CC -u CXX -u CFLAGS -u LDFLAGS -u PKG_CONFIG_LIBDIR \
      "$SRC/configure" --enable-win64 --disable-tests --without-mingw --without-x \
      --without-freetype --without-wayland --without-gstreamer
    make -j"$JOBS" __tooldeps__ )
  touch "$TOOLS/.done"
fi

# ---------- Cross configure ----------
export PATH="$LLVM_MINGW/bin:$NDK_BIN:$PATH"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig:$DEPS/share/pkgconfig${EXTRA_SYSROOT:+:$EXTRA_SYSROOT/lib/pkgconfig}"
unset PKG_CONFIG_PATH
CCP=""; command -v ccache >/dev/null && CCP="ccache "
CC_T="${CCP}$NDK_BIN/${TRIPLE}${SDK}-clang"
INC="-I$DEPS/include${EXTRA_SYSROOT:+ -I$EXTRA_SYSROOT/include}"
LIB="-L$DEPS/lib${EXTRA_SYSROOT:+ -L$EXTRA_SYSROOT/lib}"

X_OPTS=(--without-x)
[ "$ENABLE_X11" = "1" ] && X_OPTS=(--with-x --x-includes="$DEPS/include" --x-libraries="$DEPS/lib")

if [ ! -f "$BLD/Makefile" ]; then
  log "Configure (arm64ec,aarch64,i386 + winewayland.drv)"
  rm -rf "$BLD"; mkdir -p "$BLD"
  ( cd "$BLD"
    "$SRC/configure" \
      --host="$TRIPLE" --prefix=/ \
      --with-wine-tools="$TOOLS" \
      --enable-archs=arm64ec,aarch64,i386 \
      --disable-tests \
      --with-wayland --with-xkbcommon --with-freetype \
      "${X_OPTS[@]}" \
      --without-oss --without-alsa --without-cups --without-sane --without-gphoto \
      --without-v4l2 --without-usb --without-krb5 --without-capi --without-pcap \
      CC="$CC_T" CXX="${CCP}$NDK_BIN/${TRIPLE}${SDK}-clang++" \
      CFLAGS="-O2 -g0 -fPIC $INC" CPPFLAGS="$INC" \
      LDFLAGS="$LIB -Wl,-z,max-page-size=16384" \
      CROSSCFLAGS="-O2 -g0" )
  grep -E 'winewayland|WAYLAND|XKBCOMMON' "$BLD/config.log" | head -n 20 || true
  grep -q 'winewayland.drv' "$BLD/Makefile" || die "winewayland.drv tidak ikut dikonfigurasi (cek wayland/xkbcommon di config.log)"
fi

# ---------- Build & install ----------
log "make -j$JOBS"
make -C "$BLD" -j"$JOBS"
rm -rf "$STAGE"; mkdir -p "$STAGE"
make -C "$BLD" install DESTDIR="$STAGE"
rm -rf "$STAGE/include" "$STAGE/share/man" "$STAGE/share/applications"

find "$STAGE" -name 'winewayland*' | sort
find "$STAGE" -name 'winewayland.drv' | grep -q . || die "winewayland.drv tidak ditemukan di hasil install"
log "Strip sisi unix"
find "$STAGE/bin" "$STAGE/lib/wine/aarch64-unix" -type f -exec "$NDK_BIN/llvm-strip" --strip-unneeded {} + 2>/dev/null || true
log "Wine selesai -> $STAGE"

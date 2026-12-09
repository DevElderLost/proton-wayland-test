#!/usr/bin/env bash
# Cross-compile pustaka native untuk Android bionic (aarch64, atau x86_64 di mode biasa) ke $DEPS:
#   libffi, wayland (client/cursor), libxml2, libxkbcommon (+ libxkbregistry) -> untuk winewayland.drv
#   freetype                                       -> font Wine
#   xorgproto, xcb, libX11 & ekstensi              -> untuk winex11.drv (ENABLE_X11=1)
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SDK="$ANDROID_SDK"
CC_T="$NDK_BIN/${TRIPLE}${SDK}-clang"
[ -x "$CC_T" ] || die "NDK belum terpasang (jalankan scripts/setup-host.sh)"
mkdir -p "$DEPS"/{lib/pkgconfig,share/pkgconfig,include} "$WORK"/{dl,deps-src,deps-build} "$DEPS/.stamps"
STAMP="$DEPS/.stamps"

export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig:$DEPS/share/pkgconfig${EXTRA_SYSROOT:+:$EXTRA_SYSROOT/lib/pkgconfig}"
unset PKG_CONFIG_PATH
export CC="$CC_T" CXX="$NDK_BIN/${TRIPLE}${SDK}-clang++"
export AR="$NDK_BIN/llvm-ar" RANLIB="$NDK_BIN/llvm-ranlib" STRIP="$NDK_BIN/llvm-strip" NM="$NDK_BIN/llvm-nm"
export CFLAGS="-O2 -g0 -fPIC" CPPFLAGS="-I$DEPS/include${EXTRA_SYSROOT:+ -I$EXTRA_SYSROOT/include}"
export LDFLAGS="-L$DEPS/lib${EXTRA_SYSROOT:+ -L$EXTRA_SYSROOT/lib} -Wl,-z,max-page-size=16384"
export xorg_cv_malloc0_returns_null=yes

# Bionic tidak punya libpthread (sudah di libc), tapi libX11 dkk tetap memakai -lpthread.
# Sediakan arsip kosong supaya linker tidak gagal.
[ -f "$DEPS/lib/libpthread.a" ] || printf '!<arch>\n' > "$DEPS/lib/libpthread.a"
BUILD_TRIPLE="$(gcc -dumpmachine)"

fetch() { # url -> cetak direktori source
  local url=$1 f="$WORK/dl/$(basename "$1")" d
  [ -f "$f" ] || curl -fsSL --retry 3 -o "$f" "$url"
  d="$(basename "$f")"; d="${d%.tar.*}"
  [ -d "$WORK/deps-src/$d" ] || tar -xf "$f" -C "$WORK/deps-src"
  echo "$WORK/deps-src/$d"
}

ac() { # nama url [argumen configure...]
  local name=$1 url=$2; shift 2
  [ -f "$STAMP/$name" ] && return 0
  log "deps (autotools): $name"
  local src; src="$(fetch "$url")"
  rm -rf "$WORK/deps-build/$name"; mkdir -p "$WORK/deps-build/$name"
  ( cd "$WORK/deps-build/$name"
    "$src/configure" --host="$TRIPLE" --build="$BUILD_TRIPLE" --prefix="$DEPS" \
      --disable-static --enable-shared --disable-docs --disable-specs "$@"
    make -j"$JOBS"; make install )
  find "$DEPS" -name '*.la' -delete
  touch "$STAMP/$name"
}

CROSS="$WORK/android-$UNIX_ARCH.cross"
MESON_CPU=armv8-a; [ "$UNIX_ARCH" = x86_64 ] && MESON_CPU=x86_64
cat > "$CROSS" <<CEOF
[binaries]
c = '$CC_T'
cpp = '$NDK_BIN/${TRIPLE}${SDK}-clang++'
ar = '$NDK_BIN/llvm-ar'
strip = '$NDK_BIN/llvm-strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'android'
cpu_family = '$UNIX_ARCH'
cpu = '$MESON_CPU'
endian = 'little'
[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$DEPS/lib/pkgconfig', '$DEPS/share/pkgconfig']
[built-in options]
c_args = ['-O2', '-fPIC', '-I$DEPS/include']
c_link_args = ['-L$DEPS/lib', '-Wl,-z,max-page-size=16384']
CEOF

mes() { # nama url [opsi meson...]
  local name=$1 url=$2; shift 2
  [ -f "$STAMP/$name" ] && return 0
  log "deps (meson): $name"
  local src; src="$(fetch "$url")"
  rm -rf "$WORK/deps-build/$name"
  ( env -u CC -u CXX -u CFLAGS -u CPPFLAGS -u LDFLAGS -u AR -u RANLIB -u STRIP -u NM -u PKG_CONFIG_LIBDIR \
      meson setup "$WORK/deps-build/$name" "$src" --cross-file "$CROSS" \
        --prefix="$DEPS" --libdir=lib --buildtype=release "$@"
    ninja -C "$WORK/deps-build/$name" install )
  touch "$STAMP/$name"
}

XORG=https://xorg.freedesktop.org/archive/individual

# ---------- Wayland ----------
ac libffi https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz
# meson wayland (cross) mewajibkan wayland-scanner host dengan versi SAMA -> ikuti versi apt
WL_VER="$(env -u PKG_CONFIG_LIBDIR pkg-config --modversion wayland-scanner)"
[ -n "$WL_VER" ] || die "wayland-scanner.pc host tidak ditemukan (apt: libwayland-dev)"
mes wayland "https://gitlab.freedesktop.org/wayland/wayland/-/releases/$WL_VER/downloads/wayland-$WL_VER.tar.xz" \
  -Dscanner=false -Dlibraries=true -Ddocumentation=false -Dtests=false -Ddtd_validation=false
# winewayland.drv di fork Proton ini WAJIB libxkbregistry (configure.ac: -z "$XKBREGISTRY_LIBS" -> error
# "Wayland development files not found"). libxkbregistry butuh libxml2.
ac libxml2 https://download.gnome.org/sources/libxml2/2.12/libxml2-2.12.9.tar.xz \
  --without-python --without-iconv --without-icu --without-zlib --without-lzma \
  --without-http --without-ftp --without-readline --without-history --without-modules --with-pic
# cache lama (dibangun dengan xkbregistry=false) dianggap usang -> bangun ulang libxkbcommon
[ -e "$DEPS/lib/libxkbregistry.so" ] || rm -f "$STAMP/libxkbcommon"
mes libxkbcommon https://xkbcommon.org/download/libxkbcommon-1.7.0.tar.xz \
  -Denable-x11=false -Denable-wayland=false -Denable-docs=false -Denable-tools=false \
  -Denable-xkbregistry=true -Denable-bash-completion=false -Dxkb-config-root=/usr/share/X11/xkb
[ -e "$DEPS/lib/libxkbregistry.so" ] || die "libxkbregistry.so tidak terbentuk (cek libxml2 / -Denable-xkbregistry)"

# wayland-scanner memakai binary host; sediakan .pc agar configure Wine menemukannya
WS_VER="$(wayland-scanner --version 2>&1 | awk '{print $2}')"
cat > "$DEPS/lib/pkgconfig/wayland-scanner.pc" <<PCEOF
prefix=/usr
wayland_scanner=$(command -v wayland-scanner)
Name: Wayland Scanner
Description: Wayland scanner (host)
Version: ${WS_VER:-1.22.0}
PCEOF
[ -f /usr/share/pkgconfig/wayland-protocols.pc ] && cp /usr/share/pkgconfig/wayland-protocols.pc "$DEPS/share/pkgconfig/"

# ---------- Freetype ----------
ac freetype https://download.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz \
  --without-harfbuzz --without-png --without-brotli --without-bzip2

# ---------- X11 ----------
if [ "$ENABLE_X11" = "1" ]; then
  ac xorgproto  $XORG/proto/xorgproto-2024.1.tar.xz
  ac xcb-proto  $XORG/proto/xcb-proto-1.17.0.tar.xz
  ac xtrans     $XORG/lib/xtrans-1.5.0.tar.xz
  ac libXau     $XORG/lib/libXau-1.0.11.tar.xz
  ac libxcb     $XORG/lib/libxcb-1.17.0.tar.xz
  ac libX11     $XORG/lib/libX11-1.8.10.tar.xz --disable-ipv6
  ac libXext    $XORG/lib/libXext-1.3.6.tar.xz
  ac libXrender $XORG/lib/libXrender-0.9.11.tar.xz
  ac libXfixes  $XORG/lib/libXfixes-6.0.1.tar.xz
  ac libXi      $XORG/lib/libXi-1.8.2.tar.xz
  ac libXrandr  $XORG/lib/libXrandr-1.5.4.tar.xz
  ac libXcursor $XORG/lib/libXcursor-1.2.3.tar.xz
  ac libXcomposite $XORG/lib/libXcomposite-0.4.6.tar.xz
  ac libXinerama   $XORG/lib/libXinerama-1.1.5.tar.xz
fi
# ---------- libudev-zero (statis) -> winebus.so dengan backend UDEV (evdev/hidraw) ----------
# Android tidak punya libudev. Dibuild STATIS (libudev.a + libudev.h + libudev.pc di $DEPS) supaya configure Wine
# mendefinisikan HAVE_UDEV dan winebus.so membawa implementasinya sendiri (tanpa libudev.so.1 saat runtime).
# -fvisibility=hidden: simbol udev_* tidak diekspor dari winebus.so.
if [ "${ENABLE_UDEV:-1}" = "1" ] && { [ ! -f "$STAMP/libudev-zero" ] || [ ! -f "$DEPS/lib/libudev.a" ]; }; then
  UV="${UDEV_ZERO_VERSION:-1.0.3}"
  log "deps: libudev-zero $UV (statis)"
  UTAR="$WORK/dl/libudev-zero-$UV.tar.gz"
  [ -f "$UTAR" ] || curl -fsSL --retry 3 -o "$UTAR" "https://codeload.github.com/illiliti/libudev-zero/tar.gz/refs/tags/$UV"
  rm -rf "$WORK/deps-src/libudev-zero-$UV"; mkdir -p "$WORK/deps-src/libudev-zero-$UV"
  tar -xzf "$UTAR" -C "$WORK/deps-src/libudev-zero-$UV" --strip-components=1
  make -C "$WORK/deps-src/libudev-zero-$UV" clean >/dev/null 2>&1 || true
  # AR di Makefile-nya di-assign (bukan ?=), jadi harus lewat argumen make
  make -C "$WORK/deps-src/libudev-zero-$UV" CC="$CC_T" AR="$AR" \
    CFLAGS="-O2 -g0 -fPIC -fvisibility=hidden -w" PREFIX="$DEPS" LIBDIR="$DEPS/lib" install-static
  [ -f "$DEPS/lib/libudev.a" ] && [ -f "$DEPS/include/libudev.h" ] && [ -f "$DEPS/lib/pkgconfig/libudev.pc" ] \
    || die "libudev-zero tidak terpasang di $DEPS (libudev.a/libudev.h/libudev.pc)"
  touch "$STAMP/libudev-zero"
fi
# ---------- Header SDL2 (tanpa library) -> backend SDL winebus ----------
# configure Wine hanya mengecek SDL.h + soname; libSDL2 TIDAK di-link (bus_sdl.c memakai dlopen). sdl2.pc palsu agar
# WINE_PACKAGE_FLAGS(SDL2) memberi -I yang benar.
if [ "${ENABLE_SDL_BUS:-1}" = "1" ] && { [ ! -f "$STAMP/sdl2-headers" ] || [ ! -f "$DEPS/include/SDL2/SDL.h" ]; }; then
  SR="${SDL_HEADERS_REF:-release-2.30.9}"
  log "deps: header SDL2 ($SR)"
  STAR="$WORK/dl/SDL-$SR.tar.gz"
  [ -f "$STAR" ] || curl -fsSL --retry 3 -o "$STAR" "https://codeload.github.com/libsdl-org/SDL/tar.gz/refs/tags/$SR"
  rm -rf "$DEPS/include/SDL2"; mkdir -p "$DEPS/include/SDL2"
  tar -xzf "$STAR" -C "$DEPS/include/SDL2" --strip-components=2 --wildcards '*/include/*'
  [ -f "$DEPS/include/SDL2/SDL.h" ] && [ -f "$DEPS/include/SDL2/SDL_revision.h" ] || die "header SDL2 tidak lengkap di $DEPS/include/SDL2"
  cat > "$DEPS/lib/pkgconfig/sdl2.pc" <<PCEOF
prefix=$DEPS
includedir=\${prefix}/include
Name: sdl2
Description: SDL2 (hanya header; libSDL2 di-dlopen saat runtime oleh winebus)
Version: ${SR#release-}
Cflags: -I\${includedir}/SDL2
PCEOF
  touch "$STAMP/sdl2-headers"
fi
# ---------- Audio: header + stub link libasound / libpulse -> winealsa.drv & winepulse.drv ----------
# Wine hanya butuh header (API publik netral arsitektur) dan sebuah libasound.so / libpulse.so untuk di-LINK. Library
# aslinya (bionic) dimuat dari imagefs Winlator saat runtime, jadi di sini dibuat stub kosong ber-SONAME sama
# (libasound.so.2 / libpulse.so.0), tanpa versioning simbol (tidak ada verneed yang bisa ditolak pemuat bionic).
# Stub TIDAK ikut dibundel ke paket.
if [ "${ENABLE_AUDIO:-1}" = "1" ] && { [ ! -f "$STAMP/audio-stubs" ] || [ ! -f "$DEPS/lib/libasound.so" ] || [ ! -f "$DEPS/lib/libpulse.so" ]; }; then
  log "deps: header + stub link libasound/libpulse"
  [ -f /usr/include/alsa/asoundlib.h ] || die "alsa/asoundlib.h host tidak ada (apt: libasound2-dev)"
  [ -f /usr/include/pulse/pulseaudio.h ] || die "pulse/pulseaudio.h host tidak ada (apt: libpulse-dev)"
  rm -rf "$DEPS/include/alsa" "$DEPS/include/pulse"
  cp -rL /usr/include/alsa /usr/include/pulse "$DEPS/include/"
  host_so() { local f; for f in /usr/lib/*/"$1" /usr/lib/"$1" /lib/*/"$1"; do [ -e "$f" ] && { echo "$f"; return 0; }; done; return 1; }
  mkstub() { # nama-berkas soname nama-lib-host prefix-simbol
    local out=$1 soname=$2 host c syms
    host="$(host_so "$3")" || die "$3 host tidak ada (apt: libasound2-dev / libpulse-dev)"
    c="$WORK/deps-build/$out.stub.c"; syms="$WORK/deps-build/$out.syms"
    nm -D --defined-only "$host" | awk 'NF==3 && $2 ~ /^[A-Za-z]$/ {print $2, $3}' | sed 's/@.*//' \
      | grep -E " ($4)" | sort -u -k2,2 > "$syms"
    [ -s "$syms" ] || die "tidak ada simbol $4 di $host"
    while read -r t s; do
      case "$t" in T|W|i) echo "void $s(void) {}" ;; *) echo "char $s[16];" ;; esac
    done < "$syms" > "$c"
    "$CC_T" -shared -fPIC -nostdlib -O0 -Wl,-soname,"$soname" -Wl,-z,max-page-size=16384 -o "$DEPS/lib/$out" "$c"
    log "stub $out: $(wc -l < "$syms") simbol, SONAME $soname"
  }
  mkstub libasound.so libasound.so.2 libasound.so.2 'snd_|SND_'
  mkstub libpulse.so libpulse.so.0 libpulse.so.0 'pa_|PA_'
  PV="$(pkg-config --modversion libpulse 2>/dev/null || echo 16.1)"
  cat > "$DEPS/lib/pkgconfig/libpulse.pc" <<PCEOF
prefix=$DEPS
libdir=\${prefix}/lib
includedir=\${prefix}/include
Name: libpulse
Description: PulseAudio client (header + stub link saja; libpulse.so.0 asli dimuat dari imagefs)
Version: $PV
Libs: -L\${libdir} -lpulse
Cflags: -I\${includedir}
PCEOF
  touch "$STAMP/audio-stubs"
fi
log "Dependensi selesai -> $DEPS"

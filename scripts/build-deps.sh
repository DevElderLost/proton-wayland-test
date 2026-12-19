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

# Mirror cadangan: xorg.freedesktop.org kadang tidak bisa dijangkau dari runner CI (curl 28, timeout ~135 dtk x4).
# Override lewat env, pisahkan dengan spasi. Tiap basis harus punya struktur sama (proto/ dan lib/).
XORG_MIRRORS="${XORG_MIRRORS:-https://xorg.freedesktop.org/archive/individual https://www.x.org/releases/individual https://ftp.gwdg.de/pub/x11/x.org/pub/individual https://mirror.csclub.uwaterloo.ca/x.org/individual}"
SAVANNAH_MIRRORS="${SAVANNAH_MIRRORS:-https://download.savannah.gnu.org/releases https://download-mirror.savannah.gnu.org/releases https://mirrors.sarata.com/non-gnu https://ftp.gnu.org/gnu}"

# daftar kandidat URL (primer dulu, lalu mirror) untuk satu URL asli
url_candidates() {
  local url=$1 m rel
  { echo "$url"
  case "$url" in
    https://xorg.freedesktop.org/archive/individual/*)
      rel="${url#https://xorg.freedesktop.org/archive/individual/}"
      for m in $XORG_MIRRORS; do echo "$m/$rel"; done ;;
    https://download.savannah.gnu.org/releases/*)
      rel="${url#https://download.savannah.gnu.org/releases/}"
      for m in $SAVANNAH_MIRRORS; do echo "$m/$rel"; done ;;
  esac; } | awk '!seen[$0]++'
}

# unduh satu berkas secara atomik (.part -> mv) dan validasi arsipnya; coba semua mirror
# dl_file url tujuan
dl_file() {
  local url=$1 out=$2 u tries=0 ok=0
  mkdir -p "$(dirname "$out")"
  # berkas sisa dari run gagal (kosong/rusak) jangan dipakai
  if [ -f "$out" ] && ! dl_valid "$out"; then rm -f "$out"; fi
  [ -f "$out" ] && return 0
  while [ "$tries" -lt 2 ] && [ "$ok" = 0 ]; do
    tries=$((tries+1))
    for u in $(url_candidates "$url"); do
      log "unduh: $u" >&2
      rm -f "$out.part"
      if curl -fsSL --connect-timeout 20 --max-time 900 --retry 2 --retry-delay 3 --retry-all-errors \
           -o "$out.part" "$u" && dl_valid "$out.part"; then
        mv -f "$out.part" "$out"; ok=1; break
      fi
      echo "  gagal: $u (lanjut ke mirror berikutnya)" >&2
    done
    [ "$ok" = 1 ] || sleep 5
  done
  rm -f "$out.part"
  [ "$ok" = 1 ] || die "gagal mengunduh $(basename "$out") dari semua mirror: $(url_candidates "$url" | tr '\n' ' ')"
}

dl_valid() { # arsip utuh?
  [ -s "$1" ] || return 1
  case "$1" in
    *.tar.gz|*.tar.gz.part|*.tgz) gzip -t "$1" 2>/dev/null ;;
    *.tar.xz|*.tar.xz.part) xz -t "$1" 2>/dev/null ;;
    *.tar.zst|*.tar.zst.part) zstd -tq "$1" 2>/dev/null ;;
    *) return 0 ;;
  esac
}

fetch() { # url -> cetak direktori source
  local url=$1 f="$WORK/dl/$(basename "$1")" d
  dl_file "$url" "$f" >&2   # stdout fetch HANYA untuk path source (dipakai $(fetch ...))
  d="$(basename "$f")"; d="${d%.tar.*}"
  if [ ! -d "$WORK/deps-src/$d" ]; then
    rm -rf "$WORK/deps-src/$d.tmp"; mkdir -p "$WORK/deps-src/$d.tmp"
    tar -xf "$f" -C "$WORK/deps-src/$d.tmp" || { rm -f "$f"; die "ekstrak $(basename "$f") gagal (arsip rusak, dihapus)"; }
    # tarball hampir selalu punya satu direktori teratas bernama $d
    if [ -d "$WORK/deps-src/$d.tmp/$d" ]; then mv "$WORK/deps-src/$d.tmp/$d" "$WORK/deps-src/$d"; rm -rf "$WORK/deps-src/$d.tmp"
    else mv "$WORK/deps-src/$d.tmp" "$WORK/deps-src/$d"; fi
  fi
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
  dl_file "https://codeload.github.com/illiliti/libudev-zero/tar.gz/refs/tags/$UV" "$UTAR"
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
  dl_file "https://codeload.github.com/libsdl-org/SDL/tar.gz/refs/tags/$SR" "$STAR"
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
# ---------- Media: FFmpeg (winedmo.so) + GStreamer/glib (winegstreamer.so) ----------
# Hanya untuk HEADER dan LINK. Library sebenarnya (libavcodec.so.61, libgstreamer-1.0.so.0 1.26.x, glib 2.84, dst.) dimuat dari
# core bionic tiny_computer / imagefs saat runtime dan TIDAK ikut dibundel ke .wcp. Matikan: ENABLE_MEDIA=0.
# FFMPEG_VERSION harus satu seri dengan libav* di runtime (7.1.x = libavcodec.so.61, libavformat.so.61, libavutil.so.59).
if [ "${ENABLE_MEDIA:-1}" = "1" ]; then
  FFV="${FFMPEG_VERSION:-7.1.1}"
  if [ ! -f "$STAMP/ffmpeg-$FFV" ] || [ ! -f "$DEPS/lib/libavformat.so" ]; then
    log "deps: FFmpeg $FFV (shared, minimal, hanya untuk link winedmo)"
    FSRC="$(fetch "https://ffmpeg.org/releases/ffmpeg-$FFV.tar.xz")"
    rm -rf "$WORK/deps-build/ffmpeg"; mkdir -p "$WORK/deps-build/ffmpeg"
    ( cd "$WORK/deps-build/ffmpeg"
      env -u CFLAGS -u CPPFLAGS -u LDFLAGS \
      "$FSRC/configure" --prefix="$DEPS" --enable-cross-compile --target-os=linux --arch="$UNIX_ARCH" --disable-symver \
        --cc="$CC_T" --cxx="$NDK_BIN/${TRIPLE}${SDK}-clang++" --ar="$AR" --ranlib="$RANLIB" --nm="$NM" --strip="$STRIP" \
        --sysroot="$NDK_BIN/../sysroot" --extra-ldflags="-Wl,-z,max-page-size=16384" \
        --enable-shared --disable-static --enable-pic --disable-everything --disable-autodetect \
        --disable-programs --disable-doc --disable-avdevice --disable-avfilter --disable-swscale \
        --disable-network --disable-asm
      make -j"$JOBS"; make install )
    for _l in libavutil libavcodec libavformat; do
      [ -f "$DEPS/lib/$_l.so" ] || die "$_l.so tidak terbentuk di $DEPS/lib (build FFmpeg gagal)"
      log "FFmpeg $_l: $("$NDK_BIN/llvm-readelf" -d "$DEPS/lib/$_l.so" | grep -o 'SONAME.*' | head -n1)"
    done
    touch "$STAMP/ffmpeg-$FFV"
  fi

  # GStreamer + glib: header dari paket apt host (API netral arsitektur; glibconfig.h dan gstglconfig.h sama-sama LP64 little-endian),
  # library di-link lewat stub ber-SONAME sama (tanpa versioning simbol), persis pola stub libasound/libpulse di atas.
  if [ ! -f "$STAMP/media-gst" ] || [ ! -f "$DEPS/lib/libgstreamer-1.0.so" ] || [ ! -f "$DEPS/lib/libgstgl-1.0.so" ]; then
    log "deps: header + stub link GStreamer/glib (winegstreamer)"
    [ -f /usr/include/glib-2.0/glib.h ] || die "glib.h host tidak ada (apt: libglib2.0-dev)"
    [ -f /usr/include/gstreamer-1.0/gst/gst.h ] || die "gst/gst.h host tidak ada (apt: libgstreamer1.0-dev)"
    [ -f /usr/include/gstreamer-1.0/gst/gl/gl.h ] || die "gst/gl/gl.h host tidak ada (apt: libgstreamer-plugins-base1.0-dev)"
    # Lokasi header konfigurasi per-distro berbeda (multiarch: /usr/lib/<triplet>/..., atau langsung di /usr/include/...,
    # mis. Ubuntu 24.04 + GStreamer 1.24). Cari BERKAS-nya di kedua akar, jangan berasumsi direktorinya.
    _roots="${HDR_ROOTS:-/usr/lib /usr/include}"
    _findf() { find $_roots -path "$1" -type f 2>/dev/null | head -n1 || true; }   # shellcheck disable=SC2086
    _gc="$(_findf '*/glibconfig.h')"
    _gcfg="$(_findf '*/gst/gstconfig.h')"
    _glcfg="$(_findf '*/gst/gl/gstglconfig.h')"
    [ -n "$_gc" ] || die "glibconfig.h host tidak ditemukan (apt: libglib2.0-dev)"
    [ -n "$_gcfg" ] || die "gst/gstconfig.h host tidak ditemukan di $_roots (apt: libgstreamer1.0-dev)"
    [ -n "$_glcfg" ] || log "PERINGATAN: gst/gl/gstglconfig.h tidak ditemukan (apt: libgstreamer-plugins-base1.0-dev)" >&2
    log "header host: $_gc | $_gcfg | ${_glcfg:--}"
    rm -rf "$DEPS/include/glib-2.0" "$DEPS/include/gstreamer-1.0" "$DEPS/lib/glib-2.0" "$DEPS/lib/gstreamer-1.0"
    cp -rL /usr/include/glib-2.0 /usr/include/gstreamer-1.0 "$DEPS/include/"
    mkdir -p "$DEPS/lib/glib-2.0/include" "$DEPS/lib/gstreamer-1.0/include/gst/gl"
    cp -L "$_gc" "$DEPS/lib/glib-2.0/include/"
    cp -L "$_gcfg" "$DEPS/lib/gstreamer-1.0/include/gst/"
    [ -n "$_glcfg" ] && cp -L "$_glcfg" "$DEPS/lib/gstreamer-1.0/include/gst/gl/"
    if [ -d /usr/include/GL ]; then rm -rf "$DEPS/include/GL"; cp -rL /usr/include/GL "$DEPS/include/"; fi
    # gstglconfig.h milik host mengaktifkan GLX/X11/Wayland/DMABUF dan OpenGL desktop; target Android hanya punya GLES + EGL
    # (header GLES2/GLES3/EGL sudah ada di NDK). Yang dipakai winegstreamer hanya GstGLDisplay.
    _glc="$DEPS/lib/gstreamer-1.0/include/gst/gl/gstglconfig.h"
    if [ -f "$_glc" ]; then
      sed -i -E 's/^(#[[:space:]]*define[[:space:]]+GST_GL_HAVE_(OPENGL|OPENGL3|WINDOW_X11|WINDOW_WAYLAND|WINDOW_GBM|WINDOW_VIV_FB|WINDOW_COCOA|WINDOW_EAGL|WINDOW_WIN32|PLATFORM_GLX|PLATFORM_WGL|PLATFORM_CGL|PLATFORM_EAGL|DMABUF|GLES3EXT3_H)[[:space:]]+)1/\10/' "$_glc"
      log "gstglconfig.h: $(grep -E '^#[[:space:]]*define[[:space:]]+GST_GL_HAVE_' "$_glc" | awk '{print $2"="$3}' | tr '\n' ' ')"
    fi
    host_so2() { local f; for f in /usr/lib/*/"$1" /usr/lib/"$1" /lib/*/"$1"; do [ -e "$f" ] && { echo "$f"; return 0; }; done; return 1; }
    mkstub_all() { # nama-berkas soname nama-lib-host (semua simbol terdefinisi di lib host)
      local out=$1 soname=$2 host c syms
      host="$(host_so2 "$3")" || die "$3 host tidak ada (apt: libglib2.0-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libgstreamer-gl1.0-0)"
      c="$WORK/deps-build/$out.stub.c"; syms="$WORK/deps-build/$out.syms"
      nm -D --defined-only "$host" | awk 'NF==3 && $2 ~ /^[TWDBRVi]$/ {print $2, $3}' | sed 's/@.*//' \
        | grep -v -E ' (_init|_fini|_end|_edata|__bss_start)$' | sort -u -k2,2 > "$syms"
      [ -s "$syms" ] || die "tidak ada simbol di $host"
      while read -r t s; do
        case "$t" in T|W|i) echo "void $s(void) {}" ;; *) echo "char $s[16];" ;; esac
      done < "$syms" > "$c"
      "$CC_T" -shared -fPIC -nostdlib -O0 -Wl,-soname,"$soname" -Wl,-z,max-page-size=16384 -o "$DEPS/lib/$out" "$c"
      log "stub $out: $(wc -l < "$syms") simbol, SONAME $soname"
    }
    for _n in glib-2.0 gobject-2.0 gio-2.0 gstreamer-1.0 gstbase-1.0 gstapp-1.0 gstvideo-1.0 gstaudio-1.0 gsttag-1.0 gstgl-1.0; do
      mkstub_all "lib$_n.so" "lib$_n.so.0" "lib$_n.so.0"
    done
    touch "$STAMP/media-gst"
  fi
fi
log "Dependensi selesai -> $DEPS"

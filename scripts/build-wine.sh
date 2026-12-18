#!/usr/bin/env bash
# Build Wine/Proton: PE (arm64ec + aarch64 + i386) via llvm-mingw, sisi unix via NDK bionic.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SDK="$ANDROID_SDK"
SRC="$WORK/wine-src$SRC_SUFFIX"; TOOLS="$WORK/wine-tools$SRC_SUFFIX"; BLD="$WORK/wine-build$SRC_SUFFIX"; STAGE="$WORK/stage"
[ -x "$NDK_BIN/${TRIPLE}${SDK}-clang" ] || die "NDK belum terpasang"
[ -d "$DEPS/lib/pkgconfig" ] || die "Jalankan scripts/build-deps.sh dulu"

# ---------- Source ----------
if [ ! -d "$SRC/.git" ]; then
  if [ "$SOURCE_FLAVOR" = ge ]; then
    bash "$ROOT/scripts/prepare-ge.sh" "$SRC"
    rm -rf "$BLD"
  else
    log "Clone $SOURCE_REPO ($SOURCE_REF) seri Proton $PROTON_SERIES, mode $BUILD_MODE"
    if [ -n "$SOURCE_REF" ]; then
      git clone --depth 1 --branch "$SOURCE_REF" "$SOURCE_REPO" "$SRC" 2>/dev/null \
        || { git clone "$SOURCE_REPO" "$SRC"; git -C "$SRC" checkout "$SOURCE_REF"; }
    else
      git clone --depth 1 "$SOURCE_REPO" "$SRC"
    fi
    git -C "$SRC" submodule update --init --recursive --depth 1 || true
  fi
  # Set patch dipilih per seri source (PROTON_SERIES di common.sh): patches/proton-9, proton-10, proton-11.
  # Override dengan PATCH_SET=proton-9|proton-10|proton-11.
  PATCH_DIR="$ROOT/patches/$PATCH_SET"; [ -d "$PATCH_DIR" ] || PATCH_DIR="$ROOT/patches"
  log "Set patch: ${PATCH_DIR#$ROOT/}"
  for p in "$PATCH_DIR"/*.patch; do
    [ -e "$p" ] || continue
    log "Terapkan patch tambahan: $(basename "$p")"
    git -C "$SRC" apply "$p" || die "Patch $(basename "$p") tidak cocok dengan source ${SOURCE_REF:-default}. Cek set patch (PATCH_SET) atau buat ulang patch-nya."
  done
fi
# ---------- Patch source input (DroidDeck): dikerjakan di tree ini, bukan overlay biner ----------
#  - setupapi/cfgmgr32: CM_Get_Device_Interface_List{,_Size}{A,W} (HIDAPI/SDL3 tidak menemukan perangkat HID bila masih stub)
#  - hidclass.sys: antrean input kecil untuk perangkat Valve (Deck pad hidraw tidak tertunda ~125-250 ms)
# Skrip idempoten dan memeriksa struktur source; bila tidak cocok, file tidak diubah (hidclass: kode keluar 3 = dilewati).
if [ "${SOURCE_PATCH_HID:-1}" = "1" ]; then
  DD_SET="$PATCH_SET"
  # stub ARM64EC buatan winebuild Wine 9.0 ditolak lld 19 -> hanya source Proton 9 yang perlu --convert-stubs
  DD_FLAG=""; [ "$DD_SET" = "proton-9" ] && DD_FLAG="--convert-stubs"
  log "Patch source input (set $DD_SET): setupapi/cfgmgr32 ${DD_FLAG:+($DD_FLAG)}"
  python3 "$ROOT/scripts/ddpatch/patch_setupapi_cfgmgr.py" "$SRC" $DD_FLAG || die "patch setupapi/cfgmgr32 gagal"
  log "Patch source input: hidclass.sys (antrean perangkat Valve)"
  DD_RC=0; python3 "$ROOT/scripts/ddpatch/patch_hidclass_queue.py" "$SRC" || DD_RC=$?
  if [ "$DD_RC" -eq 3 ]; then log "PERINGATAN: struktur hidclass di source ini tidak dikenali; patch antrean dilewati"
  elif [ "$DD_RC" -ne 0 ]; then die "patch hidclass gagal (kode $DD_RC)"; fi
fi
# bionic tidak punya shm_open/shm_unlink -> sisipkan shim setelah #include terakhir (idempoten).
# Sengaja BUKAN -include/CFLAGS: itu meng-include header libc sebelum config.h (_GNU_SOURCE) dan
# merusak deklarasi pipe2/strchrnul/futimes/process_vm_readv di file lain.
for f in dlls/ntdll/unix/fsync.c server/fsync.c dlls/ntdll/unix/esync.c server/esync.c; do
  [ -f "$SRC/$f" ] || continue
  grep -q 'bionic-shm.h' "$SRC/$f" && continue
  # Source sudah punya shm_open/shm_unlink sendiri untuk Android -> shim akan bentrok (redefinition).
  grep -qE '^static int shm_(open|unlink)\(' "$SRC/$f" && { log "Shim shm dilewati di $f (sudah ada di source)"; continue; }
  last="$(grep -n '^[[:space:]]*#[[:space:]]*include' "$SRC/$f" | tail -n 1 | cut -d: -f1)"
  [ -n "$last" ] || continue
  sed -i "${last}a #define BIONIC_SHM_WANTED 1\n#include \"$ROOT/scripts/compat/bionic-shm.h\"" "$SRC/$f"
  log "Shim shm_open disisipkan di $f (setelah baris $last)"
done
# winex11.so gagal link: "undefined symbol: glx_renderer" (dirujuk window.c, didefinisikan opengl.c
# hanya jika libGL ada; di bionic tidak ada). Tambahkan stub weak sebagai source winex11.drv (idempoten).
X11DIR="$SRC/dlls/winex11.drv"
if [ -f "$X11DIR/Makefile.in" ]; then
  if ! grep -q 'glx_renderer_stub.c' "$X11DIR/Makefile.in"; then
    awk '{ print } /^SOURCES[ \t]*=[ \t]*\\$/ && !d { print "\tglx_renderer_stub.c \\"; d=1 }' "$X11DIR/Makefile.in" > "$X11DIR/Makefile.in.new" && mv "$X11DIR/Makefile.in.new" "$X11DIR/Makefile.in"
    grep -q 'glx_renderer_stub.c' "$X11DIR/Makefile.in" || die "gagal menambah glx_renderer_stub.c ke winex11.drv/Makefile.in"
    rm -f "$BLD/Makefile"   # paksa configure ulang agar Makefile.in terbaca
  fi
  # selalu sinkronkan stub (pragma makedep unix harus ada; jika berubah, configure ulang)
  if ! cmp -s "$ROOT/scripts/compat/glx_renderer_stub.c" "$X11DIR/glx_renderer_stub.c"; then
    cp "$ROOT/scripts/compat/glx_renderer_stub.c" "$X11DIR/glx_renderer_stub.c"
    rm -f "$BLD/Makefile"
    log "Stub glx_renderer disinkronkan ke winex11.drv"
  fi
fi
# Fork Proton biasanya tidak menyertakan `configure` hasil generate -> buat dengan autoreconf
if [ ! -x "$SRC/configure" ]; then
  log "autoreconf (configure belum ada di source)"
  ( cd "$SRC" && autoreconf -f ) || die "autoreconf gagal"
  [ -x "$SRC/configure" ] || die "configure tidak terbentuk setelah autoreconf"
fi
# File hasil generate yang biasanya ikut ter-commit di Wine upstream, tapi tidak ada di fork ini
gen_missing() { local f; for f in "$@"; do [ -e "$SRC/$f" ] || return 0; done; return 1; }
# SELALU jalankan (idempotent, ~detik): fork Proton meng-commit server_protocol.h / request_trace.h / request_handlers.h
# yang bisa BASI terhadap server/protocol.def (mis. fsync_*, directory_file_entry) -> error "incomplete type" di ntdll/unix.
if [ -f "$SRC/tools/make_requests" ]; then
  log "generate: tools/make_requests (selalu, supaya header protokol sinkron dengan protocol.def)"
  ( cd "$SRC" && perl ./tools/make_requests ) || die "make_requests gagal"
fi
if gen_missing include/wine/vulkan.h include/wine/vulkan_driver.h; then
  log "generate: dlls/winevulkan/make_vulkan"
  ( cd "$SRC/dlls/winevulkan" && { python3 ./make_vulkan || python3 ./make_vulkan -X; } ) \
    || die "make_vulkan gagal (butuh vk.xml/video.xml di dlls/winevulkan atau akses internet)"
  gen_missing include/wine/vulkan.h && die "include/wine/vulkan.h tetap tidak terbentuk"
fi
# ---------- Generator & self-heal ----------
# Fork Proton sering tidak menyertakan file hasil generate yang di Wine upstream ikut ter-commit
# (ntsyscalls.h, win32syscalls.h, server_protocol.h, vulkan.h, ...). Tiap generator di bawah idempotent.
gen_syscalls() { [ -f "$SRC/tools/make_specfiles" ] || return 1
  log "generate: tools/make_specfiles (ntsyscalls.h, win32syscalls.h)"; ( cd "$SRC" && perl ./tools/make_specfiles ); }
gen_requests() { [ -f "$SRC/tools/make_requests" ] || return 1
  log "generate: tools/make_requests"; ( cd "$SRC" && perl ./tools/make_requests ); }
gen_vulkan() { [ -f "$SRC/dlls/winevulkan/make_vulkan" ] || return 1
  log "generate: dlls/winevulkan/make_vulkan"; ( cd "$SRC/dlls/winevulkan" && { python3 ./make_vulkan || python3 ./make_vulkan -X; } ); }
gen_unicode() { [ -f "$SRC/tools/make_unicode" ] || return 1
  log "generate: tools/make_unicode (butuh akses internet untuk data Unicode)"; ( cd "$SRC" && perl ./tools/make_unicode ); }
gen_configure() { log "autoreconf"; ( cd "$SRC" && autoreconf -f ); }
# wrc/wmc dari wine-tools mencari <TOOLS>/nls/locale.nls (tools.h: get_nlsdir -> bindir/../../nls), padahal
# `make __tooldeps__` hanya membangun tools/*, jadi folder itu kosong -> "Error: unable to load locale.nls".
link_tools_nls() { local f; mkdir -p "$TOOLS/nls"; for f in "$SRC"/nls/*.nls; do ln -sf "$f" "$TOOLS/nls/${f##*/}"; done; }

diag_wayland() {
  log "Diagnosa wayland (PKG_CONFIG=${PKG_CONFIG:-<kosong>}, PKG_CONFIG_LIBDIR=${PKG_CONFIG_LIBDIR:-<kosong>})"
  local m; for m in wayland-client wayland-scanner wayland-protocols xkbcommon xkbregistry; do
    pkg-config --exists --print-errors "$m" 2>&1 | head -n 3 || true
    echo "  $m: $(pkg-config --modversion "$m" 2>/dev/null || echo TIDAK ADA)"
  done
  [ -f "$BLD/config.log" ] && grep -n -i -E 'wayland|xkbcommon|pkg-config' "$BLD/config.log" | tail -n 30 || true
}

# Tampilkan kondisi di script configure yang memicu sebuah pesan error, plus nilai variabel yang dipakai kondisi itu
# (dari config.log). Untuk kasus "cek lolos semua tapi configure tetap error".
diag_configure_error() { # $1 = potongan pesan error
  local ln from vars v; [ -f "$SRC/configure" ] || return 0
  ln="$(grep -n -F -- "as_fn_error \$? \"$1" "$SRC/configure" | head -n 1 | cut -d: -f1)"
  [ -n "$ln" ] || ln="$(grep -n -F -- "$1" "$SRC/configure" | head -n 1 | cut -d: -f1)"
  [ -n "$ln" ] || return 0
  from=$(( ln > 30 ? ln - 30 : 1 ))
  log "Diagnosa configure: kondisi sebelum pesan '$1' (configure baris $ln)"
  sed -n "${from},$((ln + 2))p" "$SRC/configure" | cut -c1-220
  log "Nilai variabel yang dipakai kondisi (config.log):"
  vars="$(sed -n "${from},${ln}p" "$SRC/configure" | grep -o '\$[A-Za-z_][A-Za-z0-9_]*' | tr -d '$' | sort -u)"
  for v in $vars; do grep -m1 -E "^${v}=" "$BLD/config.log" 2>/dev/null || true; done | cut -c1-220
}

# Kenali nama file yang hilang dari log, lalu jalankan generator yang sesuai. Return 0 kalau ada yang dicoba.
heal_from_log() { # $1 = file log
  local lg="$1" miss f tried=0
  miss="$(grep -E -o -h \
    -e "error: [^ :]+: No such file or directory" \
    -e "fatal error: '?[^ ':]+'? file not found" \
    -e "fatal error: [^ :]+: No such file or directory" \
    -e "No rule to make target '[^']+'" \
    -e "cannot open [^ ]+: No such file" "$lg" 2>/dev/null \
    | sed -E "s/^(fatal )?error: //; s/: No such file or directory.*//; s/'? file not found//; s/^No rule to make target '//; s/'$//; s/^cannot open //; s/: No such file.*//; s/'//g" \
    | sort -u)"
  # configure lintas-arsitektur: AC_CHECK_TOOL hanya mencari aarch64-linux-android-pkg-config. Kalau tidak ada,
  # PKG_CONFIG kosong dan semua cek wayland/freetype/xkbcommon gagal ("development files not found").
  if grep -q -E "development files not found|pkg-config.*not found" "$lg" 2>/dev/null && [ -z "${PKG_CONFIG:-}" ]; then
    log "Self-heal: set PKG_CONFIG=pkg-config"; export PKG_CONFIG=pkg-config; tried=1
  fi
  if grep -q -i "wayland" "$lg" 2>/dev/null && grep -q "not found" "$lg" 2>/dev/null; then diag_wayland; fi
  if grep -q "unable to load locale.nls" "$lg" 2>/dev/null; then
    log "Self-heal: tautkan nls/*.nls ke wine-tools"; link_tools_nls; tried=1
  fi
  [ "$tried" = 1 ] && return 0
  [ -n "$miss" ] || return 1
  log "Self-heal: file hilang menurut log -> $(echo $miss | tr '\n' ' ')"
  for f in $miss; do
    case "$(basename "$f")" in
      ntsyscalls.h|win32syscalls.h|syscall*.h) gen_syscalls && tried=1 ;;
      request.h|server_protocol.h|trace.c|request_*.h) gen_requests && tried=1 ;;
      vulkan*.h|*vulkan*thunks*|loader_thunks.*|vulkan_driver.h) gen_vulkan && tried=1 ;;
      *.nls) gen_unicode && tried=1 ;;
      configure|Makefile.in|aclocal.m4|configure.ac) gen_configure && tried=1 ;;
    esac
  done
  if [ "$tried" = 0 ]; then   # nama tidak dikenal: coba semua generator yang ada, sekali
    log "Self-heal: nama tidak dikenal, coba semua generator"
    gen_syscalls && tried=1 || true; gen_requests && tried=1 || true; gen_vulkan && tried=1 || true
  fi
  [ "$tried" = 1 ]
}

# Jalankan perintah; kalau gagal karena file hilang, generate lalu ulangi (maks 3 percobaan).
run_heal() {
  local lg n rc; lg="$(mktemp)"
  for n in 1 2 3; do
    set +e; "$@" 2>&1 | tee "$lg"; rc=${PIPESTATUS[0]}; set -e
    [ "$rc" = 0 ] && { rm -f "$lg"; return 0; }
    if [ "$n" -lt 3 ] && heal_from_log "$lg"; then log "Ulangi (percobaan $((n+1))/3): $1 ..."; else break; fi
  done
  cp "$lg" "$WORK/last-failed.log" 2>/dev/null || true
  { printf '\n\033[1;33m===== RINGKASAN ERROR (unik, dari %s) =====\033[0m\n' "$1"
    grep -E ' error: |fatal error|undefined reference|undefined symbol|Error [0-9]+$|unable to ' "$lg" 2>/dev/null \
      | sed -E 's#^[0-9T:.Z-]+ ##; s#/[^ ]*/wine-src/##g; s#/[^ ]*/wine-build/##g' | sort -u | head -n 80 || true
    printf '===== AKHIR RINGKASAN =====\n'; } >&2
  die "Perintah gagal dan tidak bisa diperbaiki otomatis: $* (log: $WORK/last-failed.log)"
}

# Proaktif: generate dulu sebelum configure (kalau sudah ada, dilewati)
gen_syscalls || log "PERINGATAN: make_specfiles gagal/tidak ada, akan dicoba lewat self-heal"
# Jaring pengaman: #include "..." lokal di ntdll/win32u/server yang filenya tidak ada di mana pun di source
# (kemungkinan file hasil generate lain). config.h dibuat configure dan folder tests dilewati.
_idx="$(mktemp)"; find "$SRC/include" "$SRC/libs" "$SRC/dlls/ntdll" "$SRC/dlls/win32u" "$SRC/server" "$SRC/tools" -type f -printf '%f\n' 2>/dev/null | sort -u > "$_idx"
missing_inc="$(
  find "$SRC/dlls/ntdll" "$SRC/dlls/win32u" "$SRC/server" \( -path '*/tests' -prune \) -o -type f \( -name '*.c' -o -name '*.h' \) -print 2>/dev/null |
  while IFS= read -r f; do
    sed -n 's/^[[:space:]]*#[[:space:]]*include[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | while IFS= read -r i; do
      b="${i##*/}"; [ "$b" = config.h ] && continue
      grep -qxF "$b" "$_idx" || echo "  ${f#$SRC/} -> $i"
    done
  done | sort -u | head -n 40
)"
rm -f "$_idx"
[ -z "$missing_inc" ] || { log "PERINGATAN: include lokal tidak ditemukan (mungkin file generate lain):"; printf '%s\n' "$missing_inc"; }
[ -d "$SRC/dlls/winewayland.drv" ] || die "Source ini tidak punya dlls/winewayland.drv (Wine terlalu lama?)"
log "Source: $(git -C "$SRC" log -1 --format='%h %s')"

# ---------- Tools native (host) ----------
# sfnt2fon (generator fonts/*.fon) WAJIB dibangun dengan FreeType host; kalau tidak, semua fonts/*.fon gagal:
# "sfnt2fon needs to be built with FreeType support". Perlu libfreetype-dev di host (setup-host.sh).
if [ -f "$TOOLS/.done" ] && ! grep -qx freetype "$TOOLS/.done"; then rm -rf "$TOOLS"; fi
if [ ! -f "$TOOLS/.done" ]; then
  env -u PKG_CONFIG_LIBDIR -u PKG_CONFIG_PATH pkg-config --exists freetype2 \
    || die "FreeType host tidak ada (apt: libfreetype-dev), dibutuhkan sfnt2fon untuk fonts/*.fon"
  log "Build wine-tools (host)"
  rm -rf "$TOOLS"; mkdir -p "$TOOLS"
  ( cd "$TOOLS"
    run_heal env -u CC -u CXX -u CFLAGS -u LDFLAGS -u PKG_CONFIG_LIBDIR \
      "$SRC/configure" --enable-win64 --disable-tests --without-mingw --without-x \
      --with-freetype --without-wayland --without-gstreamer
    run_heal make -j"$JOBS" __tooldeps__ )
  if "$TOOLS/tools/sfnt2fon/sfnt2fon" 2>&1 | grep -q 'needs to be built with FreeType'; then
    die "sfnt2fon host terbangun TANPA FreeType (cek libfreetype-dev & log configure wine-tools)"
  fi
  echo freetype > "$TOOLS/.done"
fi
link_tools_nls

# ---------- Cross configure ----------
export PATH="$LLVM_MINGW/bin:$NDK_BIN:$PATH"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig:$DEPS/share/pkgconfig${EXTRA_SYSROOT:+:$EXTRA_SYSROOT/lib/pkgconfig}"
unset PKG_CONFIG_PATH
command -v pkg-config >/dev/null || die "pkg-config host tidak ada (apt: pkg-config)"
export PKG_CONFIG=pkg-config   # tanpa ini configure cross mencari aarch64-linux-android-pkg-config saja
ARCH_CFLAGS=""; [ "$BUILD_MODE" = biasa ] && ARCH_CFLAGS="-march=x86-64 -mtune=generic -DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES"
CCP=""; command -v ccache >/dev/null && CCP="ccache "
CC_T="${CCP}$NDK_BIN/${TRIPLE}${SDK}-clang"
INC="-I$DEPS/include${EXTRA_SYSROOT:+ -I$EXTRA_SYSROOT/include}"
LIB="-L$DEPS/lib${EXTRA_SYSROOT:+ -L$EXTRA_SYSROOT/lib}"

X_OPTS=(--without-x)
[ "$ENABLE_X11" = "1" ] && X_OPTS=(--with-x --x-includes="$DEPS/include" --x-libraries="$DEPS/lib")

# Preflight: syarat winewayland.drv di configure.ac fork ini = wayland-client + wayland-scanner + xkbcommon
# + xkbregistry + linux/input.h. Gagal di sini (detik) lebih baik daripada gagal setelah ~3 menit configure.
for m in wayland-client xkbcommon xkbregistry; do
  pkg-config --exists "$m" || die "$m.pc tidak ada di $DEPS (hapus cache deps-prefix lalu jalankan scripts/build-deps.sh)"
done

# wineandroid.drv (fork Proton 11) tidak sinkron dengan API win32u/opengl terbaru -> gagal compile
# (init.c/opengl.c/window.c/dllmain.c). Winlator memakai winex11/winewayland, jadi dimatikan.
# shm_open/shm_unlink tidak ada di bionic (dlls/ntdll/unix/fsync.c, server/fsync.c) -> shim lewat
# scripts/compat/bionic-shm.h yang disisipkan setelah #include terakhir kedua fsync.c (lihat atas).
# dlls/amd_ags_x64/unixlib.c meng-include <xf86drm.h>/<amdgpu.h> tanpa guard HAVE_* (libdrm tidak ada di bionic)
# -> "fatal error: 'xf86drm.h' file not found". AGS hanya untuk GPU AMD, tidak relevan di Android -> dimatikan.
# --with-udev membuat configure GAGAL (bukan diam-diam tanpa udev) bila libudev tidak ditemukan di $DEPS.
UDEV_OPTS=(); [ "${ENABLE_UDEV:-1}" = "1" ] && UDEV_OPTS=(--with-udev)
# Audio: tanpa winealsa.drv/winepulse.drv Wine tidak punya driver suara sama sekali (mode ALSA & Pulse sama-sama senyap).
# --with-alsa/--with-pulse membuat configure memberi peringatan keras bila header/library tidak ditemukan.
AUDIO_OPTS=(--without-alsa --without-pulse); [ "${ENABLE_AUDIO:-1}" = "1" ] && AUDIO_OPTS=(--with-alsa --with-pulse)
# SDL: hanya header (build-deps.sh); soname di-preset karena tidak ada libSDL2 untuk dites-link. --with-sdl membuat configure
# GAGAL bila SDL.h tidak ditemukan.
SDL_OPTS=(); [ "${ENABLE_SDL_BUS:-1}" = "1" ] && SDL_OPTS=(--with-sdl "ac_cv_lib_soname_SDL2=${SDL_SONAME:-libSDL2-2.0.so}")
# Komponen GE yang butuh library desktop (OpenXR, PipeWire) tidak dibangun untuk Android
GE_OPTS=(); [ "$SOURCE_FLAVOR" = ge ] && GE_OPTS=(--disable-wineopenxr --disable-winepipewire_drv)

# winegstreamer.so (GStreamer) + winedmo.so (FFmpeg). Header dan stub link dari scripts/build-deps.sh; libgst*/libglib*/libav* sebenarnya
# dimuat dari core bionic saat runtime (tidak dibundel). Proton 9 tidak punya winedmo (tanpa --with-ffmpeg).
MEDIA_OPTS=()
if [ "${ENABLE_MEDIA:-1}" = "1" ]; then
  [ -f "$DEPS/lib/libgstreamer-1.0.so" ] && [ -f "$DEPS/lib/libgstgl-1.0.so" ] && [ -f "$DEPS/lib/libavformat.so" ] \
    || die "header/stub GStreamer atau FFmpeg belum ada di $DEPS (jalankan scripts/build-deps.sh; cache deps lama? hapus work/deps-prefix*)"
  MEDIA_OPTS=(--with-gstreamer)
  [ "$PROTON_SERIES" = 9 ] || MEDIA_OPTS+=(--with-ffmpeg)
  export GSTREAMER_CFLAGS="-I$DEPS/include/gstreamer-1.0 -I$DEPS/include/glib-2.0 -I$DEPS/lib/glib-2.0/include -I$DEPS/lib/gstreamer-1.0/include"
  export GSTREAMER_LIBS="-L$DEPS/lib -lgstgl-1.0 -lgstapp-1.0 -lgstvideo-1.0 -lgstaudio-1.0 -lgsttag-1.0 -lgstbase-1.0 -lgstreamer-1.0 -lgobject-2.0 -lglib-2.0 -lgio-2.0"
  export FFMPEG_CFLAGS="-I$DEPS/include"
  export FFMPEG_LIBS="-L$DEPS/lib -lavutil -lavcodec -lavformat"
fi
if [ ! -f "$BLD/Makefile" ]; then
  log "Configure ($WIN_ARCHS, mode $BUILD_MODE + winewayland.drv)"
  rm -rf "$BLD"; mkdir -p "$BLD"
  ( cd "$BLD"
    run_heal "$SRC/configure" \
      --host="$TRIPLE" --prefix=/ \
      --with-wine-tools="$TOOLS" \
      --enable-archs="$WIN_ARCHS" \
      --disable-tests --disable-amd_ags_x64 --disable-wineandroid_drv \
      "${GE_OPTS[@]}" \
      "${MEDIA_OPTS[@]}" \
      --with-wayland --with-freetype \
      "${UDEV_OPTS[@]}" \
      "${SDL_OPTS[@]}" \
      "${X_OPTS[@]}" \
      --without-oss "${AUDIO_OPTS[@]}" --without-cups --without-sane --without-gphoto \
      --without-v4l2 --without-usb --without-krb5 --without-capi --without-pcap \
      ac_cv_func_epoll_pwait2=no \
      ac_cv_lib_soname_EGL=libEGL.so.1 \
      CC="$CC_T" CXX="${CCP}$NDK_BIN/${TRIPLE}${SDK}-clang++" \
      CFLAGS="-O2 -g0 -fPIC $ARCH_CFLAGS $INC" CPPFLAGS="$INC" \
      LDFLAGS="$LIB -Wl,-z,max-page-size=16384" \
      CROSSCFLAGS="-O2 -g0 -Wno-incompatible-pointer-types -Wno-int-conversion -Wno-implicit-function-declaration" \
      CROSSLDFLAGS="-rtlib=compiler-rt" )
  grep -E 'winewayland|WAYLAND|XKBCOMMON' "$BLD/config.log" | head -n 20 || true
  grep -q 'winewayland.drv' "$BLD/Makefile" || { diag_wayland; diag_configure_error "Wayland development files not found"; die "winewayland.drv tidak ikut dikonfigurasi (cek wayland/xkbcommon di config.log)"; }
fi

# OpenGL winewayland: win32u men-dlopen SONAME_LIBEGL. Tanpa preset, configure memakai libEGL.so dari NDK -> saat
# runtime termuat EGL Android (/system/lib64) yang tidak punya EGL_PLATFORM_WAYLAND_KHR -> 0 pixel format -> program
# OpenGL melihat "tidak ada OpenGL". libEGL.so.1 = Mesa EGL bundel (scripts/build-mesa-egl.sh).
if [ "$PROTON_SERIES" != 9 ]; then
  grep -q '^#define SONAME_LIBEGL "libEGL.so.1"' "$BLD/include/config.h" \
    || die "SONAME_LIBEGL bukan libEGL.so.1 di config.h (build lama? hapus $BLD lalu build ulang)"
  grep -q '^#define HAVE_LIBWAYLAND_EGL 1' "$BLD/include/config.h" \
    || die "HAVE_LIBWAYLAND_EGL tidak terdefinisi: winewayland.drv dibangun tanpa OpenGL (cek wayland-egl di $DEPS)"
  log "OpenGL winewayland: SONAME_LIBEGL=libEGL.so.1, wayland-egl ada"
fi

# epoll_pwait2 hanya ada di libc Android 15 (API 35). Dengan ANDROID_SDK=35 configure menemukannya, wineserver di-link ke
# simbol itu, dan di Android lama gagal start: 'CANNOT LINK EXECUTABLE .../wineserver: cannot locate symbol "epoll_pwait2"'.
# Dipaksa mati lewat ac_cv_func_epoll_pwait2=no di atas; cek ini menggagalkan build lebih awal kalau masih terdefinisi.
if grep -q '^#define HAVE_EPOLL_PWAIT2 1' "$BLD/include/config.h" 2>/dev/null; then
  die "HAVE_EPOLL_PWAIT2 masih terdefinisi di config.h (build lama): hapus $BLD lalu build ulang"
fi

if [ "${ENABLE_MEDIA:-1}" = "1" ]; then
  grep -q 'dlls/winegstreamer' "$BLD/Makefile" || { grep -n -i -E 'gstreamer|glib|gst/gl' "$BLD/config.log" | tail -n 40; \
    die "winegstreamer tidak ikut dikonfigurasi (cek header/stub GStreamer di $DEPS). Bila build lama: hapus $BLD lalu build ulang."; }
  if [ "$PROTON_SERIES" != 9 ]; then
    grep -q '^#define HAVE_FFMPEG 1' "$BLD/include/config.h" || { grep -n -i ffmpeg "$BLD/config.log" | tail -n 40; \
      die "HAVE_FFMPEG tidak terdefinisi: winedmo tanpa FFmpeg (cek header/libav* di $DEPS). Bila build lama: hapus $BLD lalu build ulang."; }
  fi
  log "media: winegstreamer + winedmo ikut dikonfigurasi"
fi
if [ "${ENABLE_AUDIO:-1}" = "1" ]; then
  for m in winealsa.drv winepulse.drv; do
    grep -q "dlls/$m" "$BLD/Makefile" || { grep -n -i -E 'alsa|pulse' "$BLD/config.log" | tail -n 30; \
      die "$m tidak ikut dikonfigurasi (cek header/stub libasound & libpulse di $DEPS). Bila build lama: hapus $BLD lalu build ulang."; }
  done
  log "audio: winealsa.drv + winepulse.drv ikut dikompilasi"
fi
if [ "${ENABLE_UDEV:-1}" = "1" ]; then
  grep -q '^#define HAVE_UDEV 1' "$BLD/include/config.h" \
    || die "HAVE_UDEV tidak terdefinisi di config.h: build lama tanpa libudev. Hapus $BLD (atau work/wine-build) lalu build ulang."
  log "winebus: backend UDEV (evdev/hidraw) ikut dikompilasi"
fi
if [ "${ENABLE_SDL_BUS:-1}" = "1" ]; then
  grep -q '^#define HAVE_SDL_H 1' "$BLD/include/config.h" && grep -q '^#define SONAME_LIBSDL2 ' "$BLD/include/config.h" \
    || die "HAVE_SDL_H/SONAME_LIBSDL2 tidak ada di config.h: build lama tanpa header SDL2. Hapus $BLD (atau work/wine-build) lalu build ulang."
  log "winebus: backend SDL ikut dikompilasi ($(grep '^#define SONAME_LIBSDL2 ' "$BLD/include/config.h" | cut -d' ' -f3))"
fi

# ---------- Build & install ----------
log "make -j$JOBS"
# -k (default): lanjutkan target lain walau ada yang gagal -> satu run CI menampilkan SEMUA error compile sekaligus
MAKE_OPTS=(); [ "${MAKE_KEEP_GOING:-1}" = 1 ] && MAKE_OPTS+=(-k)
run_heal make -C "$BLD" -j"$JOBS" "${MAKE_OPTS[@]}"
rm -rf "$STAGE"; mkdir -p "$STAGE"
make -C "$BLD" install DESTDIR="$STAGE"
# configure fork ini mengisi bindir/libdir = <prefix>/arm64-v8a/{bin,lib} dan datadir = <prefix>/share.
# Jalur relatif yang dikompilasi ke ntdll.so (mis. data_dir = dll_dir + "../../../share/wine") dihitung dari
# layout ASLI itu. Layout TIDAK boleh diratakan: kalau lib/ dipindah ke akar paket, Wine mencari nls/inf di
# <opt>/share (satu tingkat terlalu tinggi) -> "err:environ:read_nls_file failed to load locale.nls".
# Winlator memanggil <opt>/proton-x/bin/wine dan membaca lib/, jadi cukup beri symlink di akar paket.
A="$STAGE"
ABI_FOUND=""; for _d in "$ABI_DIR" arm64-v8a x86_64; do [ -d "$STAGE/$_d/lib" ] && { ABI_FOUND="$_d"; break; }; done
if [ -n "$ABI_FOUND" ]; then
  A="$STAGE/$ABI_FOUND"
  log "Pertahankan $ABI_FOUND/{bin,lib}; tambah symlink bin, lib di akar paket"
  ln -sfn "$ABI_FOUND/bin" "$STAGE/bin"
  ln -sfn "$ABI_FOUND/lib" "$STAGE/lib"
fi
# Layout loader beda per set source:
#   - Proton 11: loader ada di lib/wine/aarch64-unix (x86_64-unix di mode biasa)/ (bersebelahan dengan ntdll.so). bin/wine harus SYMLINK ke sana
#     supaya /proc/self/exe menunjuk ke folder itu; salinan di bin/ akan mencari bin/ntdll.so dan gagal.
#   - Proton 9 (proton_9.0_arm64ec_add_steam): `make install` memasang loader langsung sebagai bin/wine dan
#     bin/wine-preloader (file asli), tanpa salinan di lib/wine/aarch64-unix/. Itu layout Wine standar, jadi dibiarkan.
for f in wine wine-preloader; do
  if [ ! -e "$A/bin/$f" ] && [ -f "$A/lib/wine/${UNIX_ARCH}-unix/$f" ]; then
    log "Symlink bin/$f -> ../lib/wine/${UNIX_ARCH}-unix/$f"
    ln -s "../lib/wine/${UNIX_ARCH}-unix/$f" "$A/bin/$f"
  fi
done
[ -f "$A/lib/wine/${UNIX_ARCH}-unix/wine" ] || [ -f "$A/bin/wine" ] \
  || die "loader wine tidak ada di stage (dicari di bin/wine dan lib/wine/${UNIX_ARCH}-unix/wine)"
[ -f "$A/lib/wine/${UNIX_ARCH}-unix/ntdll.so" ] || die "lib/wine/${UNIX_ARCH}-unix/ntdll.so tidak ada di stage"
[ -d "$STAGE/share/wine/nls" ] || die "share/wine/nls tidak ada di stage (Wine butuh locale.nls)"
BROKEN="$(find "$A/bin" -xtype l 2>/dev/null)"
[ -z "$BROKEN" ] || die "Symlink putus di bin/: $(echo "$BROKEN" | tr '\n' ' ')"
[ -d "$STAGE/bin" ] || die "Hasil install tidak punya bin/ (isi stage: $(ls -A "$STAGE" | tr '\n' ' '))"
[ -d "$STAGE/lib/wine" ] || die "Hasil install tidak punya lib/wine (isi stage: $(ls -A "$STAGE" | tr '\n' ' '))"
rm -rf "$STAGE/include" "$STAGE/share/man" "$STAGE/share/applications"

if [ "${ENABLE_MEDIA:-1}" = "1" ]; then
  _mu="$A/lib/wine/${UNIX_ARCH}-unix"
  [ -f "$_mu/winegstreamer.so" ] || die "winegstreamer.so tidak ada di hasil install ($_mu)"
  if [ "$PROTON_SERIES" != 9 ] && [ ! -f "$_mu/winedmo.so" ]; then die "winedmo.so tidak ada di hasil install ($_mu)"; fi
  for _m in winegstreamer.so winedmo.so; do
    if [ -f "$_mu/$_m" ]; then
      log "$_m NEEDED: $("$NDK_BIN/llvm-readelf" -d "$_mu/$_m" | grep NEEDED | sed 's/.*\[//;s/\]//' | tr '\n' ' ')"
    fi
  done
fi
find "$STAGE" -name 'winewayland*' | sort
find "$STAGE" -name 'winewayland.drv' | grep -q . || die "winewayland.drv tidak ditemukan di hasil install"
# Cek pasca-install: simbol bionic yang baru (API > 28) tidak boleh dirujuk biner sisi unix inti.
for f in "$A/bin/wineserver" "$A/lib/wine/${UNIX_ARCH}-unix/ntdll.so"; do
  [ -e "$f" ] || continue
  _und="$("$NDK_BIN/llvm-nm" -D --undefined-only "$f" 2>/dev/null || true)"
  if grep -qw epoll_pwait2 <<<"$_und"; then
    die "$(basename "$f") masih merujuk epoll_pwait2 (tidak ada di libc Android < 15)"
  fi
done
log "Strip sisi unix"
find "$A/bin" "$A/lib/wine/${UNIX_ARCH}-unix" -type f -exec "$NDK_BIN/llvm-strip" --strip-unneeded {} + 2>/dev/null || true
log "Wine selesai -> $STAGE"

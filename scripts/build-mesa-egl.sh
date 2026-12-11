#!/usr/bin/env bash
# Mesa EGL (platform Wayland) + Zink untuk OpenGL di sesi Wayland native (winewayland.drv).
#
# Kenapa: winewayland.drv membuat konteks OpenGL lewat EGL (eglGetPlatformDisplay(EGL_PLATFORM_WAYLAND_KHR)).
# Configure Wine menemukan libEGL.so milik NDK, jadi saat runtime yang termuat adalah EGL Android di /system/lib64,
# yang tidak punya platform Wayland -> win32u tidak punya satu pun pixel format (wglDescribePixelFormat -> 0) ->
# program OpenGL (Cinema 4D, dll.) melihat "tidak ada OpenGL". Winlator hanya membawa libGL.so.1 (GLX, untuk X11).
#
# Resep mengikuti Banners-Turnip branch `wayland` (build_wayland.sh) yang sudah jalan di Bannerlator: build Mesa
# gaya Linux di atas bionic (deteksi Android dimatikan), ditaut ke libwayland/libdrm/libffi Termux, gallium = zink
# saja, presentasi lewat kopper (VK_KHR_wayland_surface milik wrapper-wayland). Ditambah
# egl_wayland_no_drm_node.py (Banners-Turnip, GPL-3.0, diunduh saat build pada commit terkunci) supaya EGL Wayland
# tetap jalan di HP tanpa /dev/dri (log kompositor: "this device gives apps no display (DRM) device").
#
# Hasil: $WORK/mesa-egl/out/lib/{libEGL.so.1,libGLESv2.so.2,libgallium-*.so,libdrm.so,libwayland-client.so,
#        libwayland-egl.so,libffi.so,libandroid-support.so} -> disalin package-wcp.sh ke lib/ paket.
# Mesa freedreno (kgsl) TIDAK dibangun: jalur EGL Wayland tanpa DRM node hanya ada untuk zink + kopper.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[ "${ENABLE_MESA_EGL:-1}" = "1" ] || { log "Mesa EGL dilewati (ENABLE_MESA_EGL=0)"; exit 0; }
[ "$UNIX_ARCH" = aarch64 ] || { log "Mesa EGL hanya untuk aarch64 (mode $BUILD_MODE): dilewati"; exit 0; }
# winewayland.drv Proton 9 (Wine 9.0) belum punya opengl.c sama sekali: EGL tidak akan pernah dipakai.
[ "$PROTON_SERIES" != 9 ] || { log "Proton 9: winewayland tanpa OpenGL, Mesa EGL dilewati"; exit 0; }

MESA_COMMIT="${MESA_EGL_COMMIT:-7cda7850edd103ace21aac37d416d2fdf7a282e1}"   # = Banners-Turnip wayland mesa_hash.txt
BT_COMMIT="${BANNERS_TURNIP_COMMIT:-0121416358dce37615bb3ff97e67980ce7baf353}" # branch wayland
API=29   # reallocarray + ELF TLS (sama dengan Banners-Turnip). Jangan ikut ANDROID_SDK: API tinggi mengubah model TLS/ABI glapi
ME="$WORK/mesa-egl"; OUTD="$ME/out"
STAMP_ID="$MESA_COMMIT-$BT_COMMIT-$API-$(sha256sum "${BASH_SOURCE[0]}" | cut -c1-12)"
if [ -f "$OUTD/.stamp" ] && [ "$(cat "$OUTD/.stamp")" = "$STAMP_ID" ]; then
  log "Mesa EGL sudah ada ($OUTD), lewati build"; exit 0
fi
TERMUX_REPO=https://packages-cf.termux.dev/apt/termux-main
SYSROOT="$ME/termux"; TPREFIX="$SYSROOT/data/data/com.termux/files/usr"
CC_T="$NDK_BIN/aarch64-linux-android${API}-clang"
[ -x "$CC_T" ] || die "NDK tidak punya $CC_T"

log "Mesa EGL: alat host"
SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
$SUDO apt-get install -y -q --no-install-recommends ninja-build bison flex pkg-config patchelf python3-pip lld >/dev/null
pip3 install -q --break-system-packages 'meson==1.5.2' mako pyyaml packaging

rm -rf "$ME"; mkdir -p "$ME" "$SYSROOT" "$ME/debs"; cd "$ME"

log "Mesa EGL: paket Termux (libwayland, libdrm, libffi, wayland-scanner)"
curl -fsSL --retry 5 "$TERMUX_REPO/dists/stable/main/binary-aarch64/Packages" -o Packages
for p in libwayland libwayland-protocols libdrm libffi libandroid-support libwayland-cross-scanner; do
  fn=$(awk -v P="$p" 'BEGIN{RS="";FS="\n"} {n="";f=""; for(i=1;i<=NF;i++){if($i~/^Package: /)n=substr($i,10); if($i~/^Filename: /)f=substr($i,11)} if(n==P){print f; exit}}' Packages)
  [ -n "$fn" ] || die "paket Termux $p tidak ada di indeks"
  curl -fsSL --retry 5 "$TERMUX_REPO/$fn" -o "debs/$p.deb"
  ( cd debs && rm -rf x && mkdir x && cd x && ar x "../$p.deb" && tar -xf data.tar.* -C "$SYSROOT" ) || die "gagal membuka $p.deb"
  echo "  $fn"
done
for f in libwayland-client.so libwayland-egl.so libdrm.so libffi.so libandroid-support.so; do
  [ -e "$TPREFIX/lib/$f" ] || die "sysroot Termux tidak punya $f"
done

log "Mesa EGL: Mesa $MESA_COMMIT"
git init -q mesa; git -C mesa remote add origin https://gitlab.freedesktop.org/mesa/mesa.git
ok=0; for i in 1 2 3 4; do git -C mesa fetch -q --depth=1 origin "$MESA_COMMIT" && { ok=1; break; }; sleep 20; done
[ "$ok" = 1 ] || die "gagal mengambil Mesa $MESA_COMMIT"
git -C mesa checkout -q FETCH_HEAD

curl -fsSL --retry 5 -o egl_wayland_no_drm_node.py \
  "https://raw.githubusercontent.com/The412Banner/Banners-Turnip/$BT_COMMIT/patches/wayland/egl_wayland_no_drm_node.py"

cd mesa
# Build gaya Linux di atas bionic (seperti Mesa Termux): deteksi Android Mesa dimatikan.
sed -i 's/^#if defined(__ANDROID__)$/#if 0 \/* Linux-style build on bionic *\//' src/util/detect_os.h
sed -i '/^#elif\|^#if/s/DETECT_OS_ANDROID/defined(__ANDROID__)/' src/util/u_process.c
grep -q "Linux-style build on bionic" src/util/detect_os.h || die "detect_os.h: guard __ANDROID__ tidak ditemukan"
# vk_android_native_buffer.h meng-include <cutils/native_handle.h> (AOSP) bila __ANDROID__ terdefinisi, dan NDK
# selalu mendefinisikannya -> "fatal error: 'cutils/native_handle.h' file not found" di libvulkan_util (dipakai Zink).
# Build gaya Linux tidak memakai native buffer Android: matikan guard-nya (sama dengan resep Termux/Banners-Turnip).
# Mesa yang guard-nya sudah VK_USE_PLATFORM_ANDROID_KHR (hanya untuk -Dplatforms=android) tidak perlu diubah.
python3 - <<'PY' || die "vk_android_native_buffer.h: guard include cutils tidak bisa dimatikan"
import re, sys
p = 'include/vulkan/vk_android_native_buffer.h'
lines = open(p).read().split('\n')
inc = [i for i, l in enumerate(lines) if '#include <cutils/native_handle.h>' in l]
if not inc:
    print('vk_android_native_buffer.h: tidak meng-include cutils, tidak diubah'); sys.exit(0)
i = inc[0] - 1
while i >= 0 and not lines[i].lstrip().startswith('#if'):
    i -= 1
if i < 0:
    sys.exit('vk_android_native_buffer.h: #include cutils tanpa #if pembungkus')
guard = lines[i]
if 'VK_USE_PLATFORM_ANDROID_KHR' in guard:
    print('vk_android_native_buffer.h: guard %r hanya untuk -Dplatforms=android, tidak diubah' % guard.strip()); sys.exit(0)
if 'ANDROID' not in guard:
    sys.exit('vk_android_native_buffer.h: guard tak dikenal: %r' % guard)
lines[i] = '#if 0 /* Linux-style build on bionic (was: %s) */' % guard.strip().replace('*/', '')
open(p, 'w').write('\n'.join(lines))
print('vk_android_native_buffer.h: %r -> #if 0' % guard.strip())
PY
# EGL Wayland tanpa DRM render node: zink + kopper pada perangkat Vulkan (anchor diperiksa skripnya sendiri).
python3 ../egl_wayland_no_drm_node.py . || die "egl_wayland_no_drm_node.py tidak bisa diterapkan"
# Zink: general layout mati untuk Turnip (artefak render di Adreno, sama dengan resep Termux/Banner).
python3 - <<'PY'
p = 'src/gallium/drivers/zink/zink_screen.c'
s = open(p).read()
old = "   case VK_DRIVER_ID_MESA_TURNIP:\n   case VK_DRIVER_ID_QUALCOMM_PROPRIETARY:\n      screen->driver_workarounds.general_layout = true;\n      break;\n"
new = ("   case VK_DRIVER_ID_QUALCOMM_PROPRIETARY:\n      screen->driver_workarounds.general_layout = true;\n      break;\n"
       "   case VK_DRIVER_ID_MESA_TURNIP:\n      screen->driver_workarounds.general_layout = false;\n      break;\n")
print("zink: general layout off for Turnip" if old in s else "zink: daftar general-layout berubah di upstream, dibiarkan")
if old in s: open(p, 'w').write(s.replace(old, new, 1))
PY

cat > "$ME/cross.txt" <<CEOF
[binaries]
ar = '$NDK_BIN/llvm-ar'
c = ['$CC_T']
cpp = ['$NDK_BIN/aarch64-linux-android${API}-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments']
c_ld = 'lld'
cpp_ld = 'lld'
strip = '$NDK_BIN/llvm-strip'
pkg-config = '/usr/bin/pkg-config'
[properties]
sys_root = '$SYSROOT'
pkg_config_libdir = ['$TPREFIX/lib/pkgconfig', '$TPREFIX/share/pkgconfig']
[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
CEOF
export PATH="$TPREFIX/opt/libwayland/cross/bin:$PATH"
command -v wayland-scanner >/dev/null || die "wayland-scanner Termux tidak ada di PATH"
export CFLAGS="-Wno-error -Wno-deprecated-declarations -Wno-incompatible-pointer-types-discards-qualifiers -Wno-incompatible-pointer-types"
export CXXFLAGS="$CFLAGS"
log "Mesa EGL: meson (EGL wayland + zink, tanpa LLVM/GLX/GBM)"
# libEGL.so.1 merujuk _mesa_glapi_tls_Dispatch (variabel TLS) yang harus diekspor libgallium. Di bionic simbol itu
# tidak ditemukan saat dlopen ("cannot locate symbol ... referenced by libEGL.so.1"), meski API/strip sudah disamakan
# dengan Banners-Turnip. Matikan ELF TLS glapi: dispatch pindah ke pthread_getspecific (sedikit lebih lambat) dan
# tidak ada lagi simbol TLS lintas-library yang harus dicari linker bionic.
ELF_TLS_OPT=()
if grep -qs "'elf-tls'" meson.options meson_options.txt 2>/dev/null; then
  ELF_TLS_OPT=(-Delf-tls=false); log "Mesa EGL: -Delf-tls=false"
else
  echo "PERINGATAN: opsi meson elf-tls tidak ada di Mesa ini; glapi tetap memakai ELF TLS"
fi
env -u CC -u CXX -u LDFLAGS -u CPPFLAGS -u PKG_CONFIG_LIBDIR meson setup build \
  --cross-file "$ME/cross.txt" --prefix /usr --libdir lib \
  -Dbuildtype=release -Dstrip=false -Db_ndebug=true \
  -Dplatforms=wayland -Dgallium-drivers=zink -Dvulkan-drivers= \
  -Degl=enabled -Dopengl=true -Dgles1=disabled -Dgles2=enabled \
  -Dglx=disabled -Dgbm=disabled -Dglvnd=disabled -Dllvm=disabled \
  -Dxmlconfig=disabled -Dexpat=disabled -Dzstd=disabled -Dvalgrind=disabled \
  -Dlibunwind=disabled -Dandroid-libbacktrace=disabled -Dvideo-codecs= -Dtools= \
  "${ELF_TLS_OPT[@]}"
ninja -C build
rm -rf "$ME/inst"; DESTDIR="$ME/inst" ninja -C build install

log "Mesa EGL: susun keluaran"
L="$ME/inst/usr/lib"
rm -rf "$OUTD"; mkdir -p "$OUTD/lib"
# Wine (SONAME_LIBEGL) membuka libEGL.so.1, bukan libEGL.so (= EGL Android di /system/lib64).
cp -L "$L/libEGL.so" "$OUTD/lib/libEGL.so.1"
cp -L "$L/libGLESv2.so" "$OUTD/lib/libGLESv2.so.2"
cp -L "$L"/libgallium-*.so "$OUTD/lib/"
patchelf --set-soname libEGL.so.1 "$OUTD/lib/libEGL.so.1"
patchelf --set-soname libGLESv2.so.2 "$OUTD/lib/libGLESv2.so.2"
# libandroid-support.so: dependensi libwayland-client/libwayland-egl Termux (shim fungsi libc yang tidak ada di bionic lama).
# libwayland Termux (1.2x) menggantikan salinan Wine (versi apt host): Mesa ditaut ke simbol 1.24.
cp -L "$TPREFIX/lib/libwayland-client.so" "$TPREFIX/lib/libwayland-egl.so" "$TPREFIX/lib/libdrm.so" "$TPREFIX/lib/libffi.so" "$TPREFIX/lib/libandroid-support.so" "$OUTD/lib/"
NM="$NDK_BIN/llvm-nm"
# Simbol glapi/TLS: libEGL.so.1 harus menemukan _mesa_glapi_tls_* di libgallium (error runtime sebelumnya:
# dlopen failed: cannot locate symbol "_mesa_glapi_tls_Dispatch" referenced by libEGL.so.1).
log "Mesa EGL: simbol glapi/TLS"
for f in "$OUTD"/lib/libEGL.so.1 "$OUTD"/lib/libGLESv2.so.2 "$OUTD"/lib/libgallium-*.so; do
  echo "  $(basename "$f") [dynsym]: $("$NM" -D "$f" | awk '$2 ~ /^[A-Za-z]$/ && $3 ~ /glapi_tls|emutls_v._mesa/ {printf "%s%s ", $2, $3}')"
done
DEFS=$("$NM" -D --defined-only "$OUTD"/lib/libgallium-*.so | awk '{print $NF}' | sort -u)
bad=()
for f in "$OUTD"/lib/libEGL.so.1 "$OUTD"/lib/libGLESv2.so.2; do
  for sym in $("$NM" -D --undefined-only "$f" | awk '{print $NF}' | grep -E '^(_mesa_|__emutls_v\._mesa|_glapi_)'); do
    grep -qxF "$sym" <<<"$DEFS" || bad+=("$(basename "$f") -> $sym")
  done
done
if [ "${#bad[@]}" -ne 0 ]; then
  echo "  libgallium mengekspor (glapi): $(grep -E 'glapi|emutls' <<<"$DEFS" | tr '\n' ' ')"
  echo "  libgallium simbol lokal (symtab): $("$NM" "$OUTD"/lib/libgallium-*.so 2>/dev/null | grep -E 'glapi_tls' | tr '\n' ' ')"
  die "simbol Mesa tidak diekspor libgallium: ${bad[*]}"
fi
READELF="$NDK_BIN/llvm-readelf"
SYS=" libc.so libm.so libdl.so liblog.so libz.so libandroid.so "
miss=()
for f in "$OUTD"/lib/*.so*; do
  patchelf --set-rpath '$ORIGIN' "$f"
  for n in $("$READELF" -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p'); do
    case "$SYS" in *" $n "*) continue;; esac
    [ -e "$OUTD/lib/$n" ] || miss+=("$(basename "$f") -> $n")
  done
  echo "  $(basename "$f"): SONAME $("$READELF" -d "$f" | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p') NEEDED $("$READELF" -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' | tr '\n' ' ')"
done
[ "${#miss[@]}" -eq 0 ] || die "NEEDED Mesa EGL tidak terpenuhi: ${miss[*]}"
"$NDK_BIN/llvm-strings" "$OUTD/lib"/libEGL.so.1 "$OUTD/lib"/libgallium-*.so | grep -F "running zink on the Vulkan device without one" >/dev/null \
  || die "patch egl_wayland_no_drm_node tidak ada di biner"
echo "$STAMP_ID" > "$OUTD/.stamp"
log "Mesa EGL siap: $(ls "$OUTD/lib" | tr '\n' ' ')"

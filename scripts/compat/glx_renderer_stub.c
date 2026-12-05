#if 0
#pragma makedep unix
#endif
/* Stub untuk simbol `glx_renderer` yang dirujuk dlls/winex11.drv/window.c
 * (X11DRV_HasWindowManager) tetapi hanya didefinisikan di opengl.c bila libGL/GLX tersedia.
 * Android/bionic tidak punya libGL -> "ld.lld: error: undefined symbol: glx_renderer".
 * Pragma makedep di atas WAJIB: tanpanya makedep Wine mengompilasi file ini sebagai PE (mingw)
 * dan simbol tidak masuk ke winex11.so (sisi unix).
 * Weak + nol semua: terbaca sebagai NULL (jika pointer) atau string kosong (jika array),
 * jadi kode yang menguji renderer GLX menganggap "tidak ada GLX". Tanpa #include agar tidak
 * bentrok tipe dengan deklarasi extern di x11drv.h. */
__attribute__((weak, visibility("hidden"))) char glx_renderer[256];

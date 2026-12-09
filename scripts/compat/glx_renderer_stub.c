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

/* Fullscreen-hack (fshack) Proton: enable_fullscreen_hack / fs_hack_get_gamma_ramp / fs_hack_set_gamma_ramp
 * dirujuk init.c dan vulkan.c, tetapi didefinisikan di opengl.c hanya bila SONAME_LIBGL ada (bagian
 * "no OpenGL includes" tidak memilikinya). Tanpa libGL (bionic) -> "ld.lld: error: undefined symbol:
 * enable_fullscreen_hack / fs_hack_get_gamma_ramp / fs_hack_set_gamma_ramp".
 * Weak: jika build punya libGL, definisi kuat di opengl.c menang. Fshack = nonaktif (FALSE), gamma ramp
 * tidak didukung (FALSE). Tipe sengaja primitif (BOOL=int, HWND/PHYSDEV=pointer) agar tanpa #include. */
__attribute__((weak, visibility("hidden"))) int enable_fullscreen_hack( void *hwnd, int check_gamma )
{
    return 0;
}

__attribute__((weak, visibility("hidden"))) int fs_hack_get_gamma_ramp( void *dev, void *ramp )
{
    return 0;
}

__attribute__((weak, visibility("hidden"))) int fs_hack_set_gamma_ramp( void *dev, void *ramp )
{
    return 0;
}

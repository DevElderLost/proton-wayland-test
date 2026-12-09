/* Shim POSIX shm_open/shm_unlink untuk bionic (Android libc tidak menyediakannya).
 * Disisipkan oleh scripts/build-wine.sh SESUDAH #include terakhir di dlls/ntdll/unix/fsync.c
 * server/fsync.c, dlls/ntdll/unix/esync.c dan server/esync.c, dengan BIONIC_SHM_WANTED didefinisikan lebih dulu.
 * JANGAN di-inject lewat -include/CFLAGS: header sistem yang ter-include sebelum config.h
 * (belum ada _GNU_SOURCE) merusak deklarasi pipe2/strchrnul/process_vm_readv/dst. di file lain.
 * Objek shm disimpan sebagai file biasa di $TMPDIR (default /tmp). */
#if defined(BIONIC_SHM_WANTED) && defined(__ANDROID__) && !defined(BIONIC_SHM_COMPAT_H)
#define BIONIC_SHM_COMPAT_H
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static __attribute__((unused)) int bionic_shm_path( const char *name, char *buf, size_t size )
{
    const char *dir = getenv( "TMPDIR" );
    if (!dir || !*dir) dir = "/tmp";
    while (*name == '/') name++;
    if (!*name || strchr( name, '/' )) { errno = EINVAL; return -1; }
    if (snprintf( buf, size, "%s/%s", dir, name ) >= (int)size) { errno = ENAMETOOLONG; return -1; }
    return 0;
}

static __attribute__((unused)) int shm_open( const char *name, int oflag, mode_t mode )
{
    char path[512];
    if (bionic_shm_path( name, path, sizeof(path) )) return -1;
    return open( path, oflag | O_CLOEXEC, mode );
}

static __attribute__((unused)) int shm_unlink( const char *name )
{
    char path[512];
    if (bionic_shm_path( name, path, sizeof(path) )) return -1;
    return unlink( path );
}
#endif

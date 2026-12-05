/* Shim POSIX shm_open/shm_unlink untuk bionic (Android libc tidak menyediakannya).
 * Di-inject lewat CFLAGS (-include) ke sisi unix Wine, agar dlls/ntdll/unix/fsync.c
 * dan server/fsync.c bisa dikompilasi tanpa mengubah source fork.
 * Objek shm disimpan sebagai file biasa di $TMPDIR (default /tmp). */
#ifndef BIONIC_SHM_COMPAT_H
#define BIONIC_SHM_COMPAT_H
#ifdef __ANDROID__
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define BIONIC_SHM_UNUSED __attribute__((unused))

static BIONIC_SHM_UNUSED int bionic_shm_path( const char *name, char *buf, size_t size )
{
    const char *dir = getenv( "TMPDIR" );
    if (!dir || !*dir) dir = "/tmp";
    while (*name == '/') name++;
    if (!*name || strchr( name, '/' )) { errno = EINVAL; return -1; }
    if (snprintf( buf, size, "%s/%s", dir, name ) >= (int)size) { errno = ENAMETOOLONG; return -1; }
    return 0;
}

static BIONIC_SHM_UNUSED int shm_open( const char *name, int oflag, mode_t mode )
{
    char path[512];
    if (bionic_shm_path( name, path, sizeof(path) )) return -1;
    return open( path, oflag | O_CLOEXEC, mode );
}

static BIONIC_SHM_UNUSED int shm_unlink( const char *name )
{
    char path[512];
    if (bionic_shm_path( name, path, sizeof(path) )) return -1;
    return unlink( path );
}
#endif /* __ANDROID__ */
#endif /* BIONIC_SHM_COMPAT_H */

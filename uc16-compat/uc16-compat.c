/*
 * UC16 seccomp compatibility shim for base: core26 snaps.
 * UC16's core 16-2.61.4 uses libseccomp 2.4.3 (predating faccessat2 / 439),
 * rejecting faccessat2 with EPERM instead of ENOSYS and breaking glibc 2.43's
 * fallback used by dash/bash `[ -r ]`, `[ -w ]`, `[ -x ]`.
 * Falls back to faccessat(2) or fstatat(2) when faccessat2 is unavailable.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

static int faccessat2_state = -1; /* -1: unknown, 0: unavailable, 1: ok */

int faccessat(int dirfd, const char *pathname, int mode, int flags) {
#ifdef SYS_faccessat2
    int state = __atomic_load_n(&faccessat2_state, __ATOMIC_RELAXED);
    if (state != 0) {
        int rc = (int)syscall(SYS_faccessat2, dirfd, pathname, mode, flags);
        if (rc == 0) {
            __atomic_store_n(&faccessat2_state, 1, __ATOMIC_RELAXED);
            return 0;
        }
        if (errno == ENOSYS) {
            __atomic_store_n(&faccessat2_state, 0, __ATOMIC_RELAXED);
        } else if (errno == EPERM) {
            int saved = errno;
            int probe = (int)syscall(SYS_faccessat2, -1, (const char *)0, 0, 0);
            if (probe < 0 && (errno == EPERM || errno == ENOSYS)) {
                __atomic_store_n(&faccessat2_state, 0, __ATOMIC_RELAXED);
            } else {
                __atomic_store_n(&faccessat2_state, 1, __ATOMIC_RELAXED);
                errno = saved;
                return -1;
            }
        } else {
            __atomic_store_n(&faccessat2_state, 1, __ATOMIC_RELAXED);
            return -1;
        }
    }
#endif

#ifdef SYS_faccessat
    if ((flags & ~AT_EACCESS) == 0 &&
        getuid() == geteuid() && getgid() == getegid()) {
        return (int)syscall(SYS_faccessat, dirfd, pathname, mode);
    }
#endif

    struct stat st;
    int st_flags = (flags & AT_SYMLINK_NOFOLLOW) ? AT_SYMLINK_NOFOLLOW : 0;
    if (fstatat(dirfd, pathname, &st, st_flags) != 0) {
        return -1;
    }
    if (mode == F_OK) {
        return 0;
    }

    uid_t uid = (flags & AT_EACCESS) ? geteuid() : getuid();
    if (uid == 0) {
        if ((mode & X_OK) && !(st.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH))) {
            errno = EACCES;
            return -1;
        }
        return 0;
    }

    gid_t gid = (flags & AT_EACCESS) ? getegid() : getgid();
    mode_t granted = (uid == st.st_uid) ? ((st.st_mode >> 6) & 7)
                   : (gid == st.st_gid) ? ((st.st_mode >> 3) & 7)
                                        : (st.st_mode & 7);
    if (((mode & R_OK) && !(granted & 4)) ||
        ((mode & W_OK) && !(granted & 2)) ||
        ((mode & X_OK) && !(granted & 1))) {
        errno = EACCES;
        return -1;
    }
    return 0;
}

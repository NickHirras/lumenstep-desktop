// SPDX-License-Identifier: GPL-2.0-or-later
// A folder that answers late, for tests. It shows an ordinary directory
// through FUSE and makes each call wait first, the way a cloud drive, a
// network share or a failing disk does. Nothing here is specific to a
// provider. See files/slow-test.
//
//   slowfs BACKING MOUNTPOINT CONTROL [LOG]
//
// CONTROL is a text file of `name=value` words, read again whenever it
// changes, so a test can turn the delays while the folder is open:
//
//   stat=MS     every lookup, getattr, access and statfs
//   list=MS     every directory read
//   open=MS     every open and create
//   read=MS     every read call (the kernel asks for up to 128 KiB at a time)
//   write=MS    every write, and every change of a name or an attribute
//   warm=S      answer by the folder, as rclone's directory cache does: a
//               listing waits `list` once, then that folder and `stat` of
//               its entries answer at once for S seconds. `stat` of an
//               entry in a folder not listed lately lists it first
//   hang=1      every call waits until this is 0 again, or for `limit` seconds
//   hang=2      the same for opening and reading a file only: the drive still
//               lists its folders, and hangs on the files in them
//   limit=S     how long a hung call waits before it fails (default 30)
//
// LOG, when given, gets one line per call: milliseconds, call, path.
#define FUSE_USE_VERSION 31
#define _GNU_SOURCE
#include <fuse3/fuse.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static const char *backing, *control;
static FILE *calls;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct { long stat, list, open, read, write, warm, hang, limit; } wait_ms;
static struct timespec control_time;

#define WARM 256
static struct { char path[PATH_MAX]; double until; } warm[WARM];
static unsigned warm_next;

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void read_control(void)
{
    struct stat st;
    if (stat(control, &st)) return;
    pthread_mutex_lock(&lock);
    if (st.st_mtim.tv_sec != control_time.tv_sec || st.st_mtim.tv_nsec != control_time.tv_nsec) {
        control_time = st.st_mtim;
        memset(&wait_ms, 0, sizeof wait_ms);
        wait_ms.limit = 30;
        FILE *f = fopen(control, "r");
        char name[32];
        long value;
        while (f && fscanf(f, " %31[a-z]=%ld", name, &value) == 2) {
            if (!strcmp(name, "stat")) wait_ms.stat = value;
            else if (!strcmp(name, "list")) wait_ms.list = value;
            else if (!strcmp(name, "open")) wait_ms.open = value;
            else if (!strcmp(name, "read")) wait_ms.read = value;
            else if (!strcmp(name, "write")) wait_ms.write = value;
            else if (!strcmp(name, "warm")) wait_ms.warm = value;
            else if (!strcmp(name, "hang")) wait_ms.hang = value;
            else if (!strcmp(name, "limit")) wait_ms.limit = value;
        }
        if (f) fclose(f);
    }
    pthread_mutex_unlock(&lock);
}

// With `warm`, whether this folder was listed within that time. Listing it now counts.
static int listed_lately(const char *folder, int listing)
{
    int found = 0;
    double t = now();
    pthread_mutex_lock(&lock);
    for (unsigned i = 0; i < WARM && !found; i++)
        found = warm[i].until > t && !strcmp(warm[i].path, folder);
    if (!found && listing) {
        unsigned slot = warm_next++ % WARM;
        snprintf(warm[slot].path, sizeof warm[slot].path, "%s", folder);
        warm[slot].until = t + wait_ms.warm + wait_ms.list / 1000.0;
    }
    pthread_mutex_unlock(&lock);
    return found;
}

// Wait as the control file says. Returns 0, or -EIO when a hung call gave up.
static int late(const char *call, const char *path, long *which)
{
    read_control();
    if (calls) {
        struct timeval t;
        gettimeofday(&t, NULL);
        pthread_mutex_lock(&lock);
        fprintf(calls, "%lld %s %s\n", (long long)t.tv_sec * 1000 + t.tv_usec / 1000, call, path);
        fflush(calls);
        pthread_mutex_unlock(&lock);
    }
    double start = now();
    while (wait_ms.hang == 1 || (wait_ms.hang == 2 && (which == &wait_ms.open || which == &wait_ms.read))) {
        if (now() - start > wait_ms.limit) return -EIO;
        usleep(50000);
        read_control();
    }
    long ms = *which;
    if (wait_ms.warm && (which == &wait_ms.stat || which == &wait_ms.list)) {
        char folder[PATH_MAX];
        snprintf(folder, sizeof folder, "%s", path);
        if (which == &wait_ms.stat) {
            char *slash = strrchr(folder, '/');
            slash[slash == folder ? 1 : 0] = 0;
        }
        // The top folder itself is always known.
        ms = (which == &wait_ms.stat && !strcmp(path, "/")) || listed_lately(folder, 1) ? 0 : wait_ms.list;
    }
    if (ms > 0) usleep((useconds_t)ms * 1000);
    return 0;
}

#define LATE(call, path, field) do { int gave_up = late(call, path, &wait_ms.field); if (gave_up) return gave_up; } while (0)
#define REAL(path) char real[PATH_MAX]; snprintf(real, sizeof real, "%s%s", backing, path)
#define DONE(expression) return (expression) == -1 ? -errno : 0

static void *slow_init(struct fuse_conn_info *conn, struct fuse_config *cfg)
{
    (void)conn;
    // Ask every time, so the kernel never answers for a folder that would not.
    cfg->entry_timeout = cfg->attr_timeout = cfg->negative_timeout = 0;
    return NULL;
}

static int slow_getattr(const char *path, struct stat *st, struct fuse_file_info *fi)
{
    (void)fi;
    LATE("stat", path, stat);
    REAL(path);
    DONE(lstat(real, st));
}

static int slow_access(const char *path, int mask)
{
    LATE("access", path, stat);
    REAL(path);
    DONE(access(real, mask));
}

static int slow_readlink(const char *path, char *buf, size_t size)
{
    LATE("readlink", path, stat);
    REAL(path);
    ssize_t n = readlink(real, buf, size - 1);
    if (n == -1) return -errno;
    buf[n] = 0;
    return 0;
}

static int slow_readdir(const char *path, void *buf, fuse_fill_dir_t fill, off_t offset,
                        struct fuse_file_info *fi, enum fuse_readdir_flags flags)
{
    (void)offset; (void)fi; (void)flags;
    LATE("list", path, list);
    REAL(path);
    DIR *dir = opendir(real);
    if (!dir) return -errno;
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        struct stat st = { .st_ino = entry->d_ino, .st_mode = (mode_t)entry->d_type << 12 };
        if (fill(buf, entry->d_name, &st, 0, 0)) break;
    }
    closedir(dir);
    return 0;
}

static int slow_mkdir(const char *path, mode_t mode)
{
    LATE("mkdir", path, write);
    REAL(path);
    DONE(mkdir(real, mode));
}

static int slow_unlink(const char *path)
{
    LATE("unlink", path, write);
    REAL(path);
    DONE(unlink(real));
}

static int slow_rmdir(const char *path)
{
    LATE("rmdir", path, write);
    REAL(path);
    DONE(rmdir(real));
}

static int slow_rename(const char *from, const char *to, unsigned int flags)
{
    LATE("rename", from, write);
    char real_from[PATH_MAX], real_to[PATH_MAX];
    snprintf(real_from, sizeof real_from, "%s%s", backing, from);
    snprintf(real_to, sizeof real_to, "%s%s", backing, to);
    DONE(renameat2(AT_FDCWD, real_from, AT_FDCWD, real_to, flags));
}

static int slow_chmod(const char *path, mode_t mode, struct fuse_file_info *fi)
{
    (void)fi;
    LATE("chmod", path, write);
    REAL(path);
    DONE(chmod(real, mode));
}

static int slow_truncate(const char *path, off_t size, struct fuse_file_info *fi)
{
    (void)fi;
    LATE("truncate", path, write);
    REAL(path);
    DONE(truncate(real, size));
}

static int slow_utimens(const char *path, const struct timespec times[2], struct fuse_file_info *fi)
{
    (void)fi;
    LATE("utimens", path, write);
    REAL(path);
    DONE(utimensat(AT_FDCWD, real, times, AT_SYMLINK_NOFOLLOW));
}

static int slow_open(const char *path, struct fuse_file_info *fi)
{
    LATE("open", path, open);
    REAL(path);
    int fd = open(real, fi->flags);
    if (fd == -1) return -errno;
    fi->fh = (uint64_t)fd;
    return 0;
}

static int slow_create(const char *path, mode_t mode, struct fuse_file_info *fi)
{
    LATE("create", path, open);
    REAL(path);
    int fd = open(real, fi->flags, mode);
    if (fd == -1) return -errno;
    fi->fh = (uint64_t)fd;
    return 0;
}

static int slow_read(const char *path, char *buf, size_t size, off_t offset, struct fuse_file_info *fi)
{
    LATE("read", path, read);
    ssize_t n = pread((int)fi->fh, buf, size, offset);
    return n == -1 ? -errno : (int)n;
}

static int slow_write(const char *path, const char *buf, size_t size, off_t offset, struct fuse_file_info *fi)
{
    LATE("write", path, write);
    ssize_t n = pwrite((int)fi->fh, buf, size, offset);
    return n == -1 ? -errno : (int)n;
}

static int slow_statfs(const char *path, struct statvfs *st)
{
    LATE("statfs", path, stat);
    REAL(path);
    DONE(statvfs(real, st));
}

static int slow_release(const char *path, struct fuse_file_info *fi)
{
    (void)path;
    close((int)fi->fh);
    return 0;
}

static int slow_fsync(const char *path, int datasync, struct fuse_file_info *fi)
{
    (void)datasync;
    LATE("fsync", path, write);
    DONE(fsync((int)fi->fh));
}

static const struct fuse_operations slow = {
    .init = slow_init, .getattr = slow_getattr, .access = slow_access, .readlink = slow_readlink,
    .readdir = slow_readdir, .mkdir = slow_mkdir, .unlink = slow_unlink, .rmdir = slow_rmdir,
    .rename = slow_rename, .chmod = slow_chmod, .truncate = slow_truncate, .utimens = slow_utimens,
    .open = slow_open, .create = slow_create, .read = slow_read, .write = slow_write,
    .statfs = slow_statfs, .release = slow_release, .fsync = slow_fsync,
};

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "Usage: slowfs BACKING MOUNTPOINT CONTROL [LOG]\n");
        return 2;
    }
    backing = realpath(argv[1], NULL);
    control = argv[3];
    if (!backing) { perror(argv[1]); return 1; }
    if (argc > 4 && !(calls = fopen(argv[4], "a"))) { perror(argv[4]); return 1; }
    // Enough workers that one waiting call never holds up another, as on a network.
    char *args[] = { argv[0], "-f", "-o", "max_threads=128,default_permissions,fsname=slowfs", argv[2], NULL };
    return fuse_main(5, args, &slow, NULL);
}

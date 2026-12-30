// SPDX-License-Identifier: GPL-2.0-or-later
// Preloaded into the program activity/bench measures. The image has neither
// strace nor perf, and a test has no network to fetch them.
//
// It counts what the program asks for memory, how often it waits for
// something to happen and which files it opens, by kind, into the file LA_BENCH_COUNTS names: one 64-bit number per name in
// `names`, in that order. Anyone may read that file while the program runs.
// What the program starts counts into the same file.
//
// With LA_BENCH_PROFILE it also notes where the program is every millisecond
// of processor time, from SIGRTMIN+5 until SIGRTMIN+6. Then it writes those
// places to that file, 32 numbers each: the thread, the count of frames and
// the frames, innermost first. Its memory map goes to the same name with
// `.maps`, to tell which program or library a frame is in.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <unistd.h>

enum {
    Allocations, AllocatedBytes, Frees, Waits,
    ProcStat, ProcStatus, ProcCmdline, ProcIO, ProcCgroup, ProcFD, ProcFDInfo, ProcTask, ProcOfOne,
    ProcSystem, SysDRM, SysHwmon, SysThermal, SysPower, SysCPU, SysBlock, SysNet, SysOther, Elsewhere,
    Names
};
/* names */
__attribute__((used)) static const char *names[Names] = {
    "allocations", "allocated_bytes", "frees", "waits",
    "proc_stat", "proc_status", "proc_cmdline", "proc_io", "proc_cgroup", "proc_fd", "proc_fdinfo", "proc_task",
    "proc_of_one", "proc_system", "sys_drm", "sys_hwmon", "sys_thermal", "sys_power", "sys_cpu", "sys_block",
    "sys_net", "sys_other", "elsewhere",
};
/* end */

static uint64_t fallback[Names], *counts = fallback;
static const char *sysRoot, *procRoot;
static size_t sysLength, procLength;

static void add(int name, uint64_t amount) { __atomic_fetch_add(&counts[name],amount,__ATOMIC_RELAXED); }

static int after(const char **path, const char *prefix) {
    size_t length = strlen(prefix);
    if (strncmp(*path,prefix,length)) return 0;
    *path += length;
    return 1;
}

// With LA_BENCH_WATCH_PROC, say each time the real /proc is read for what a recording stands in for: any
// process but this one, the list of them and the system's figures. activity/same-test fails on any.
static int watching;
static void watch(const char *path) {
    if (!watching || strncmp(path,"/proc",5)) return;
    const char *rest = path+5;
    if (rest[0] == '/') rest++;
    else if (rest[0]) return;
    int own = rest[0] >= '0' && rest[0] <= '9' && atoi(rest) == getpid();
    if (!rest[0] || (rest[0] >= '0' && rest[0] <= '9' && !own) || !strcmp(rest,"stat") || !strcmp(rest,"meminfo") ||
        !strcmp(rest,"loadavg") || !strcmp(rest,"uptime") || !strcmp(rest,"cpuinfo")) {
        char line[600];
        int length = snprintf(line,sizeof(line),"real /proc: %s\n",path);
        if (length > 0 && write(2,line,(size_t)length < sizeof(line) ? (size_t)length : sizeof(line)-1) < 0) return;
    }
}

// A test's own folder of made-up readings counts as the place it stands for.
static void opened(const char *path) {
    if (!path) return;
    if (sysRoot && !strncmp(path,sysRoot,sysLength)) { path += sysLength; goto sys; }
    if (procRoot && !strncmp(path,procRoot,procLength)) { path += procLength; goto proc; }
    watch(path);
    if (after(&path,"/sys")) goto sys;
    if (!after(&path,"/proc")) { add(Elsewhere,1); return; }
proc:
    if (path[0] == '/' && ((path[1] >= '0' && path[1] <= '9') || !strncmp(path+1,"self",4))) {
        const char *file = strchr(path+1,'/');
        file = file ? file+1 : "";
        add(!strcmp(file,"stat") ? ProcStat : !strcmp(file,"status") ? ProcStatus :
            !strcmp(file,"cmdline") ? ProcCmdline : !strcmp(file,"io") ? ProcIO :
            !strcmp(file,"cgroup") ? ProcCgroup : !strncmp(file,"fdinfo",6) ? ProcFDInfo :
            !strncmp(file,"fd",2) ? ProcFD : !strncmp(file,"task",4) ? ProcTask : ProcOfOne,1);
    } else add(ProcSystem,1);
    return;
sys:
    add(strstr(path,"/drm") ? SysDRM : strstr(path,"hwmon") ? SysHwmon : strstr(path,"thermal") ? SysThermal :
        strstr(path,"power_supply") ? SysPower : strstr(path,"/cpu") ? SysCPU : strstr(path,"/block") ? SysBlock :
        strstr(path,"/net") ? SysNet : SysOther,1);
}

extern void *__libc_malloc(size_t), *__libc_calloc(size_t,size_t), *__libc_realloc(void *,size_t);
extern void __libc_free(void *);
void *malloc(size_t size) { add(Allocations,1); add(AllocatedBytes,size); return __libc_malloc(size); }
void *calloc(size_t count, size_t size) {
    add(Allocations,1); add(AllocatedBytes,count*size);
    return __libc_calloc(count,size);
}
void *realloc(void *old, size_t size) { add(Allocations,1); add(AllocatedBytes,size); return __libc_realloc(old,size); }
void free(void *old) { if (old) add(Frees,1); __libc_free(old); }

int __open_2(const char *, int), __open64_2(const char *, int);
int __openat_2(int, const char *, int), __openat64_2(int, const char *, int);
#define NEXT(name) static __typeof__(name) *next; if (!next) next = dlsym(RTLD_NEXT,#name)
#define MODE(flags) mode_t mode = 0; \
    if (flags & (O_CREAT|O_TMPFILE)) { va_list more; va_start(more,flags); mode = va_arg(more,mode_t); va_end(more); }
int open(const char *path, int flags, ...) { NEXT(open); MODE(flags) opened(path); return next(path,flags,mode); }
int open64(const char *path, int flags, ...) { NEXT(open64); MODE(flags) opened(path); return next(path,flags,mode); }
int openat(int at, const char *path, int flags, ...) {
    NEXT(openat); MODE(flags) opened(path); return next(at,path,flags,mode);
}
int openat64(int at, const char *path, int flags, ...) {
    NEXT(openat64); MODE(flags) opened(path); return next(at,path,flags,mode);
}
// What a fortified build calls when the compiler cannot see the flags.
int __open_2(const char *path, int flags) { NEXT(__open_2); opened(path); return next(path,flags); }
int __open64_2(const char *path, int flags) { NEXT(__open64_2); opened(path); return next(path,flags); }
int __openat_2(int at, const char *path, int flags) { NEXT(__openat_2); opened(path); return next(at,path,flags); }
int __openat64_2(int at, const char *path, int flags) { NEXT(__openat64_2); opened(path); return next(at,path,flags); }
FILE *fopen(const char *path, const char *how) { NEXT(fopen); opened(path); return next(path,how); }
FILE *fopen64(const char *path, const char *how) { NEXT(fopen64); opened(path); return next(path,how); }
DIR *opendir(const char *path) { NEXT(opendir); opened(path); return next(path); }
ssize_t readlink(const char *path, char *buffer, size_t size) { NEXT(readlink); opened(path); return next(path,buffer,size); }
int stat(const char *path, struct stat *info) { NEXT(stat); opened(path); return next(path,info); }
int lstat(const char *path, struct stat *info) { NEXT(lstat); opened(path); return next(path,info); }
int access(const char *path, int how) { NEXT(access); opened(path); return next(path,how); }

// Each time the program asks the kernel what happened is one turn of its loop.
int poll(struct pollfd *fds, nfds_t count, int timeout) { NEXT(poll); add(Waits,1); return next(fds,count,timeout); }

enum { Frames = 30, Most = 400000 };
struct place { uint64_t thread, count; void *frames[Frames]; };
static struct place *places;
static uint64_t taken;
static char profile[512];

static void note(int number) {
    (void)number;
    int saved = errno;
    uint64_t at = __atomic_fetch_add(&taken,1,__ATOMIC_RELAXED);
    if (at < Most) {
        places[at].thread = (uint64_t)syscall(SYS_gettid);
        places[at].count = (uint64_t)backtrace(places[at].frames,Frames);
    }
    errno = saved;
}

static void every(long microseconds) {
    struct itimerval timer = { { 0, microseconds }, { 0, microseconds } };
    setitimer(ITIMER_PROF,&timer,NULL);
}

static void begin(int number) { (void)number; taken = 0; every(1000); }

// Only what a signal handler may call.
static void finish(int number) {
    (void)number;
    int saved = errno;
    every(0);
    char path[520], block[4096];
    int out = (int)syscall(SYS_openat,AT_FDCWD,profile,O_WRONLY|O_CREAT|O_TRUNC,0644);
    uint64_t count = taken < Most ? taken : Most;
    for (size_t done = 0, all = count*sizeof(struct place); out >= 0 && done < all;) {
        ssize_t wrote = write(out,(char *)places+done,all-done);
        if (wrote <= 0) break;
        done += (size_t)wrote;
    }
    if (out >= 0) close(out);
    strcpy(path,profile);
    strcat(path,".maps");
    out = (int)syscall(SYS_openat,AT_FDCWD,path,O_WRONLY|O_CREAT|O_TRUNC,0644);
    int in = (int)syscall(SYS_openat,AT_FDCWD,"/proc/self/maps",O_RDONLY);
    for (ssize_t got; in >= 0 && out >= 0 && (got = read(in,block,sizeof(block))) > 0;)
        if (write(out,block,(size_t)got) != got) break;
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    errno = saved;
}

__attribute__((constructor)) static void start(void) {
    sysRoot = getenv("LUMEN_ACTIVITY_SYS_ROOT");
    procRoot = getenv("LUMEN_ACTIVITY_PROC_ROOT");
    sysLength = sysRoot ? strlen(sysRoot) : 0;
    procLength = procRoot ? strlen(procRoot) : 0;
    watching = getenv("LA_BENCH_WATCH_PROC") != NULL;
    const char *file = getenv("LA_BENCH_COUNTS");
    int fd = file ? (int)syscall(SYS_openat,AT_FDCWD,file,O_RDWR|O_CREAT,0644) : -1;
    if (fd >= 0 && !ftruncate(fd,sizeof(fallback))) {
        void *shared = mmap(NULL,sizeof(fallback),PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
        if (shared != MAP_FAILED) counts = shared;
    }
    if (fd >= 0) close(fd);
    const char *wanted = getenv("LA_BENCH_PROFILE");
    if (!wanted || strlen(wanted) > 500) return;
    strcpy(profile,wanted);
    places = mmap(NULL,Most*sizeof(struct place),PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);
    if (places == MAP_FAILED) return;
    void *warm[2];
    backtrace(warm,2); // Load the unwinder now, outside the signal handler.
    struct sigaction action;
    memset(&action,0,sizeof(action));
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_RESTART;
    action.sa_handler = note;
    sigaction(SIGPROF,&action,NULL);
    action.sa_handler = begin;
    sigaction(SIGRTMIN+5,&action,NULL);
    action.sa_handler = finish;
    sigaction(SIGRTMIN+6,&action,NULL);
}

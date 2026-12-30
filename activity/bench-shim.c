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
//
// With LA_BENCH_LIVE it remembers from where each piece of memory was asked
// for until it is given back. SIGRTMIN+7 writes what is held to that file: per
// place the bytes, the pieces, how many it ever asked for, the
// bytes when the program held most and the frames, 28 numbers each. What the C library keeps beyond that goes to `.heap`, and where
// each Objective-C method is to `.methods`, as the toolkit has no table of its
// own names. SIGRTMIN+8 hands what is free back to
// the kernel, to see how much of the memory was that. LA_BENCH_HEAP instead of
// LA_BENCH_LIVE does the same and remembers nothing, so the memory is laid out
// as it is without this.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <malloc.h>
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
extern void *__libc_memalign(size_t,size_t);

// Who holds what. Both tables are found by hash and never shrink.
enum { LiveFrames = 24, Pieces = 1 << 22, Places = 1 << 17 };
struct piece { void *at; uint32_t size, place; };
struct holder { uint64_t bytes, count, ever, most; void *frames[LiveFrames]; };
static struct piece *pieces;
static struct holder *holders;
static char live[512];
static int liveLock;
static uint64_t heldNow, heldMost;
static __thread int inside;
#define GONE ((void *)1)

static uint32_t placeOf(void *const *frames) {
    uint64_t hash = 14695981039346656037ULL;
    for (int i=0; i<LiveFrames; i++) hash = (hash ^ (uint64_t)frames[i])*1099511628211ULL;
    uint32_t at = (uint32_t)(hash >> 40) & (Places-1);
    for (int i=0; i<Places-1; i++, at = (at+1) & (Places-1)) {
        if (!holders[at].frames[0]) memcpy(holders[at].frames,frames,sizeof(holders[at].frames));
        if (!memcmp(holders[at].frames,frames,sizeof(holders[at].frames))) break;
    }
    return at;
}
static uint32_t slotOf(void *memory) { return (uint32_t)(((uint64_t)memory >> 4)*11400714819323198485ULL >> 42); }
static void lockLive(void) { while (__atomic_exchange_n(&liveLock,1,__ATOMIC_ACQUIRE)) {} }
static void unlockLive(void) { __atomic_store_n(&liveLock,0,__ATOMIC_RELEASE); }
static void *held(void *memory, size_t size) {
    if (!pieces || !memory || inside) return memory;
    inside = 1;
    void *frames[LiveFrames+2] = {0};
    int count = backtrace(frames,LiveFrames+2);
    if (count < 3) frames[2] = frames[1];
    lockLive();
    uint32_t place = placeOf(frames+2), at = slotOf(memory);
    while (pieces[at].at && pieces[at].at != GONE) at = (at+1) & (Pieces-1);
    pieces[at] = (struct piece){ memory, size > UINT32_MAX ? UINT32_MAX : (uint32_t)size, place };
    holders[place].bytes += pieces[at].size;
    holders[place].count++;
    holders[place].ever++;
    heldNow += pieces[at].size;
    if (heldNow > heldMost+(64 << 10)) {
        heldMost = heldNow;
        for (int i=0; i<Places; i++) holders[i].most = holders[i].bytes;
    }
    unlockLive();
    inside = 0;
    return memory;
}
static void dropped(void *memory) {
    if (!pieces || !memory || inside) return;
    lockLive();
    for (uint32_t at = slotOf(memory); pieces[at].at; at = (at+1) & (Pieces-1)) {
        if (pieces[at].at != memory) continue;
        holders[pieces[at].place].bytes -= pieces[at].size;
        holders[pieces[at].place].count--;
        heldNow -= pieces[at].size;
        // The end of a row of slots needs no mark.
        pieces[at].at = pieces[(at+1) & (Pieces-1)].at ? GONE : NULL;
        break;
    }
    unlockLive();
}
// The runtime is asked by name: a program without it can be preloaded into too.
static void writeMethods(const char *path) {
    int (*classes)(void **, int) = dlsym(RTLD_DEFAULT,"objc_getClassList");
    void **(*methods)(void *, unsigned *) = dlsym(RTLD_DEFAULT,"class_copyMethodList");
    const char *(*className)(void *) = dlsym(RTLD_DEFAULT,"class_getName");
    void *(*code)(void *) = dlsym(RTLD_DEFAULT,"method_getImplementation");
    void *(*selector)(void *) = dlsym(RTLD_DEFAULT,"method_getName");
    const char *(*selectorName)(void *) = dlsym(RTLD_DEFAULT,"sel_getName");
    FILE *out = classes && methods && className && code && selector && selectorName ? fopen(path,"w") : NULL;
    if (!out) return;
    int count = classes(NULL,0);
    unsigned some;
    void **all = calloc((size_t)count,sizeof(void *));
    count = classes(all,count);
    for (int i=0; i<count*2; i++) {
        void *one = i%2 ? *(void **)all[i/2] : all[i/2];      // a class begins with its own class
        void **list = methods(one,&some);
        for (unsigned m=0; list && m<some; m++)
            fprintf(out,"%lx %c[%s_%s]\n",(unsigned long)code(list[m]),i%2 ? '+' : '-',className(one),selectorName(selector(list[m])));
        free(list);
    }
    free(all);
    fclose(out);
}
static void writeLive(int number) {
    (void)number;
    int saved = errno;
    inside = 1;
    char path[520];
    int out = pieces ? (int)syscall(SYS_openat,AT_FDCWD,live,O_WRONLY|O_CREAT|O_TRUNC,0644) : -1;
    lockLive();
    for (int i=0; out >= 0 && i<Places; i++)
        if (holders[i].ever && write(out,&holders[i],sizeof(holders[i])) < 0) break;
    unlockLive();
    if (out >= 0) close(out);
    snprintf(path,sizeof(path),"%s.maps",live);
    out = (int)syscall(SYS_openat,AT_FDCWD,path,O_WRONLY|O_CREAT|O_TRUNC,0644);
    int in = (int)syscall(SYS_openat,AT_FDCWD,"/proc/self/maps",O_RDONLY);
    char block[4096];
    for (ssize_t got; in >= 0 && out >= 0 && (got = read(in,block,sizeof(block))) > 0;)
        if (write(out,block,(size_t)got) != got) break;
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    snprintf(path,sizeof(path),"%s.methods",live);
    if (pieces) writeMethods(path);
    // The program is at rest when a test asks, so the C library may be asked too.
    snprintf(path,sizeof(path),"%s.heap",live);
    FILE *heap = fopen(path,"w");
    if (heap) { malloc_info(0,heap); fclose(heap); }
    inside = 0;
    errno = saved;
}
static void handBack(int number) { (void)number; int saved = errno; malloc_trim(0); errno = saved; }

void *malloc(size_t size) { add(Allocations,1); add(AllocatedBytes,size); return held(__libc_malloc(size),size); }
void *calloc(size_t count, size_t size) {
    add(Allocations,1); add(AllocatedBytes,count*size);
    return held(__libc_calloc(count,size),count*size);
}
void *realloc(void *old, size_t size) {
    add(Allocations,1); add(AllocatedBytes,size);
    dropped(old);
    return held(__libc_realloc(old,size),size);
}
void free(void *old) { if (old) add(Frees,1); dropped(old); __libc_free(old); }
void *memalign(size_t to, size_t size) { return held(__libc_memalign(to,size),size); }
void *aligned_alloc(size_t to, size_t size) { return held(__libc_memalign(to,size),size); }
int posix_memalign(void **out, size_t to, size_t size) {
    void *memory = __libc_memalign(to,size);
    if (!memory) return ENOMEM;
    *out = held(memory,size);
    return 0;
}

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
    const char *kept = getenv("LA_BENCH_LIVE"), *heap = getenv("LA_BENCH_HEAP");
    if ((kept || heap) && strlen(kept ?: heap) < 500) {
        strcpy(live,kept ?: heap);
        struct sigaction action;
        memset(&action,0,sizeof(action));
        action.sa_flags = SA_RESTART;
        action.sa_handler = writeLive;
        sigaction(SIGRTMIN+7,&action,NULL);
        action.sa_handler = handBack;
        sigaction(SIGRTMIN+8,&action,NULL);
        if (!kept) return;
        void *warm[2];
        backtrace(warm,2);
        holders = mmap(NULL,Places*sizeof(struct holder),PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE,-1,0);
        void *room = mmap(NULL,Pieces*sizeof(struct piece),PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS|MAP_NORESERVE,-1,0);
        if (holders != MAP_FAILED && room != MAP_FAILED) pieces = room;
        return;
    }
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

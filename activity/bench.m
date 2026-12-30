// SPDX-License-Identifier: GPL-2.0-or-later
// What Activity Monitor's sampler costs with no window, for activity/bench.
// It reads the test container's own processes and prints one JSON object.
//
//   bench-sampler samples COUNT   COUNT readings in a row, the last 60 kept as the app keeps them
//   bench-sampler paced COUNT     the same, half a second apart: a program that wakes at all ran in between
//   bench-sampler floors          what the kernel takes for each file of a process, read with nothing else
//   bench-sampler parts           each reading and each view's list by itself
//   bench-sampler kept            the files the sampler keeps open, what the kernel holds for them, and
//                                 whether it takes them again after it stopped
//   bench-sampler clock           whether a process whose clock stood still has the files it had
//   bench-sampler churn COUNT     COUNT readings while processes come and go, for the sanitizers
#define _GNU_SOURCE
#import "ProcSampler.h"
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <malloc.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

@interface LAGPU (Bench)
+ (NSArray *)sampleCards:(NSArray *)previous needs:(LANeeds)needs historyCount:(NSUInteger)count append:(BOOL)append
    afterGap:(BOOL)gap;
@end

static double seconds(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock,&t);
    return t.tv_sec + t.tv_nsec/1e9;
}
static double spent(void) { return seconds(CLOCK_THREAD_CPUTIME_ID); }

static double inKernel(void) {
    struct rusage use;
    getrusage(RUSAGE_THREAD,&use);
    return use.ru_stime.tv_sec + use.ru_stime.tv_usec/1e6;
}

static unsigned long long kept(void) {
    struct mallinfo2 info = mallinfo2();
    return info.uordblks + info.hblkhd;
}

static unsigned long long numberIn(const char *file, const char *name) {
    char text[2048] = "";
    int fd = open(file,O_RDONLY|O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t got = read(fd,text,sizeof(text)-1);
    close(fd);
    text[got > 0 ? got : 0] = 0;
    char *at = strstr(text,name);
    return at ? strtoull(at+strlen(name),NULL,10) : 0;
}

static int openFiles(void) {
    int count = 0;
    DIR *dir = opendir("/proc/self/fd");
    while (dir && readdir(dir)) count++;
    if (dir) closedir(dir);
    return count-3;
}

// The shim's counts, when it is there. See bench-shim.c for the names.
enum { Counts = 23 };
static const unsigned long long *counts(void) {
    static unsigned long long none[Counts], *shared;
    if (shared) return shared;
    const char *file = getenv("LA_BENCH_COUNTS");
    int fd = file ? open(file,O_RDONLY|O_CLOEXEC) : -1;
    shared = fd >= 0 ? mmap(NULL,sizeof(none),PROT_READ,MAP_SHARED,fd,0) : MAP_FAILED;
    if (fd >= 0) close(fd);
    if (shared == MAP_FAILED) shared = none;
    return shared;
}

static int compare(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}
static double rank(double *sorted, int count, double share) {
    return count ? sorted[MIN(count-1,(int)(share*count))] : 0;
}

static void samples(int count, useconds_t apart) {
    NSMutableArray *recorder = [NSMutableArray array];
    LAProcSampler *last = nil;
    double *each = calloc((size_t)count,sizeof(double));
    unsigned long long before[Counts], empty = 0, full = 0, settled = 0, reads = 0;
    double began = 0, kernel = 0, wall = 0;
    int files = 0;
    for (int i=-70; i<count; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        if (i == -70) empty = kept();
        if (i == 0) {
            full = kept();
            files = openFiles();
            memcpy(before,counts(),sizeof(before));
            reads = numberIn("/proc/self/io","syscr:");
            kernel = inKernel();
            wall = seconds(CLOCK_MONOTONIC);
            if (getenv("LA_BENCH_PROFILE")) kill(getpid(),SIGRTMIN+5);
        }
        if (i == MIN(count-1,600)) settled = kept();
        began = spent();
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:last];
        if (i >= 0) each[i] = (spent()-began)*1e6;
        if (![next available]) { fprintf(stderr,"no reading\n"); exit(1); }
        [recorder addObject:next];
        [next release];
        if ([recorder count] > LA_HISTORY_MAX) [recorder removeObjectAtIndex:0];
        last = next;
        [pool drain];
        usleep(apart);
    }
    if (getenv("LA_BENCH_PROFILE")) kill(getpid(),SIGRTMIN+6);
    kernel = inKernel()-kernel;
    wall = seconds(CLOCK_MONOTONIC)-wall;
    reads = numberIn("/proc/self/io","syscr:")-reads;
    unsigned long long after = kept();
    const unsigned long long *now = counts();
    double total = 0;
    for (int i=0; i<count; i++) total += each[i];
    qsort(each,(size_t)count,sizeof(double),compare);
    printf("{\"processes\": %lu, \"samples\": %d, \"cpu_us\": %.0f, \"cpu_us_median\": %.0f, \"cpu_us_p95\": %.0f, "
        "\"cpu_us_max\": %.0f, \"kernel_share\": %.3f, \"read_calls\": %.1f, ",
        (unsigned long)[last totalProcesses],count,total/count,rank(each,count,.5),rank(each,count,.95),
        each[count-1],total ? kernel*1e6/total : 0,(double)reads/count);
    printf("\"kept_per_snapshot_bytes\": %llu, \"kept_60_bytes\": %llu, \"growth_bytes\": %lld, \"growth_samples\": %d, "
        "\"files_left_open\": %d, \"counts\": [",
        (full-empty)/LA_HISTORY_MAX,full-empty,(long long)after-(long long)settled,count-MIN(count-1,600)-1,
        openFiles()-files);
    for (int i=0; i<Counts; i++) printf("%s%.2f",i ? ", " : "",(double)(now[i]-before[i])/count);
    printf("]}\n");
    free(each);
}

// One file of every process, read into a buffer and thrown away. Nothing the
// sampler does can cost less than this.
static double scan(const char *file, int *found) {
    double least = 1e9;
    for (int turn=0; turn<15; turn++) {
        double began = spent();
        int seen = 0;
        DIR *dir = opendir("/proc");
        struct dirent *item;
        char path[300], text[4096];
        while (dir && (item = readdir(dir))) {
            if (!isdigit((unsigned char)item->d_name[0])) continue;
            seen++;
            if (!file) continue;
            snprintf(path,sizeof(path),"/proc/%s/%s",item->d_name,file);
            if (!strcmp(file,"fd")) {
                DIR *fds = opendir(path);
                struct dirent *one;
                char link[600];
                while (fds && (one = readdir(fds))) {
                    if (one->d_name[0] == '.') continue;
                    snprintf(link,sizeof(link),"%s/%s",path,one->d_name);
                    if (readlink(link,text,sizeof(text)) < 0) continue;
                }
                if (fds) closedir(fds);
                continue;
            }
            if (!strcmp(file,".")) {    // Whose it is, without opening anything.
                struct stat info;
                if (stat(path,&info)) seen--;
                continue;
            }
            int fd = open(path,O_RDONLY|O_CLOEXEC);
            if (fd < 0) continue;
            if (read(fd,text,sizeof(text)) < 0) seen--;
            close(fd);
        }
        if (dir) closedir(dir);
        *found = seen;
        least = MIN(least,(spent()-began)*1e6);
    }
    return least;
}

// The same file of every process, opened once and read again from its start. An open
// file stays with its process: one that ended answers ESRCH, whoever has its number now.
static double scanKeptOpen(void) {
    int fds[20000], count = 0;
    char path[300], text[4096];
    DIR *dir = opendir("/proc");
    struct dirent *item;
    while (dir && (item = readdir(dir)) && count < 20000) {
        if (!isdigit((unsigned char)item->d_name[0])) continue;
        snprintf(path,sizeof(path),"/proc/%s/stat",item->d_name);
        int fd = open(path,O_RDONLY|O_CLOEXEC);
        if (fd >= 0) fds[count++] = fd;
    }
    if (dir) closedir(dir);
    double least = 1e9;
    for (int turn=0; turn<15; turn++) {
        double began = spent();
        for (int i=0; i<count; i++) if (pread(fds[i],text,sizeof(text),0) < 0) continue;
        least = MIN(least,(spent()-began)*1e6);
    }
    for (int i=0; i<count; i++) close(fds[i]);
    return least;
}

static void floors(void) {
    struct rlimit limit;
    if (!getrlimit(RLIMIT_NOFILE,&limit)) { limit.rlim_cur = limit.rlim_max; setrlimit(RLIMIT_NOFILE,&limit); }
    const char *files[] = {NULL,".","stat","status","statm","schedstat","io","cmdline","cgroup","fd","smaps_rollup"};
    int found = 0;
    printf("{");
    for (size_t i=0; i<sizeof(files)/sizeof(*files); i++) {
        double us = scan(files[i],&found);
        printf("%s\"%s\": %.0f",i ? ", " : "",!files[i] ? "list" : !strcmp(files[i],".") ? "owner" : files[i],us);
    }
    printf(", \"stat_kept_open\": %.0f, \"processes\": %d}\n",scanKeptOpen(),found);
}

// A reading of some of it, as after `previous`.
static void take(LAProcSampler *previous, LANeeds needs) {
    [[[LAProcSampler alloc] initWithPrevious:previous needs:needs afterGap:NO] release];
}

// What the kernel holds for this container, from its own count.
static long long kernelMemory(void) {
    char text[8192] = "";
    int fd = open("/sys/fs/cgroup/memory.stat",O_RDONLY|O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t got = read(fd,text,sizeof(text)-1);
    close(fd);
    text[got > 0 ? got : 0] = 0;
    char *at = strstr(text,"\nkernel ");
    return at ? atoll(at+8) : -1;
}

// No program is charged for the memory behind an open file of /proc. The kernel's count moves in steps too
// coarse for a few hundred files, so thousands are held to learn what one takes, its inode and name included.
static double heldByOneFile(void) {
    static const char *names[] = {"stat","status","io","cmdline","cgroup","statm","schedstat","limits","maps","wchan"};
    enum { Most = 9000 };
    static int fds[Most];
    int count = 0;
    char path[300], text[4096];
    long long before = kernelMemory();
    for (int n=0; n<10; n++) {
        DIR *dir = opendir("/proc");
        struct dirent *item;
        while (dir && count < Most && (item = readdir(dir))) {
            if (!isdigit((unsigned char)item->d_name[0])) continue;
            snprintf(path,sizeof(path),"/proc/%s/%s",item->d_name,names[n]);
            int fd = open(path,O_RDONLY|O_CLOEXEC);
            if (fd < 0) continue;
            if (read(fd,text,sizeof(text)) < 0) { close(fd); continue; }
            fds[count++] = fd;
        }
        if (dir) closedir(dir);
    }
    long long held = kernelMemory()-before;
    for (int i=0; i<count; i++) close(fds[i]);
    return before < 0 || count < 1000 ? -1 : (double)held/count;
}

static void keptFiles(void) {
    struct rlimit limit, more;
    getrlimit(RLIMIT_NOFILE,&limit);
    more = limit;
    more.rlim_cur = limit.rlim_max;
    setrlimit(RLIMIT_NOFILE,&more);
    double each = heldByOneFile();
    setrlimit(RLIMIT_NOFILE,&limit);
    int before = openFiles();
    LAProcSampler *last = nil;
    for (int i=0; i<5; i++) {
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:last];
        [last release];
        last = next;
    }
    NSUInteger held = [LAProcSampler filesKeptOpen];
    int open = openFiles()-before;
    [LAProcSampler stopReading];
    int left = openFiles()-before;
    LAProcSampler *again = [[LAProcSampler alloc] initWithPrevious:last needs:LANeedEverything afterGap:YES];
    printf("{\"files\": %lu, \"files_seen\": %d, \"bytes_a_file\": %.0f, \"hidden_bytes\": %.0f, "
        "\"files_after_stop\": %d, \"files_after_restart\": %lu, \"processes\": %lu}\n",
        (unsigned long)held,open,each,each < 0 ? -1 : each*held,left,
        (unsigned long)[LAProcSampler filesKeptOpen],(unsigned long)[again totalProcesses]);
    [again release];
    [last release];
}

// The sampler reads io and the command line again only when a process's clock moved, and status until the
// clock stood still from one reading to the next. This looks at every process of the container three times.
// The clock stops a moment before the kernel counts the turn that ended, so the first look may differ from
// the second with the clock the same. The second and the third may not.
static unsigned long long clockOf(int pid) {
    struct timespec t;
    return clock_gettime((clockid_t)((~(unsigned int)pid << 3) | 2),&t) ? 0 :
        (unsigned long long)t.tv_sec*1000000000ULL+(unsigned long long)t.tv_nsec+1;
}
typedef struct { int pid; unsigned long long clock; char text[1600]; } Look;
static BOOL look(int pid, Look *into) {
    char path[300], status[4096] = "";
    memset(into,0,sizeof(*into));
    into->pid = pid;
    into->clock = clockOf(pid);
    snprintf(path,sizeof(path),"/proc/%d/status",pid);
    int fd = open(path,O_RDONLY|O_CLOEXEC);
    if (fd < 0 || read(fd,status,sizeof(status)-1) <= 0) { if (fd >= 0) close(fd); return NO; }
    close(fd);
    char *uid = strstr(status,"\nUid:"), *turns = strstr(status,"\nvoluntary_ctxt_switches:");
    size_t used = (size_t)snprintf(into->text,500,"%.60s%s",uid ?: "",turns ?: "");
    used = MIN(used,(size_t)499);
    const char *files[] = {"io","cmdline"};
    for (int i=0; i<2; i++) {
        snprintf(path,sizeof(path),"/proc/%d/%s",pid,files[i]);
        if ((fd = open(path,O_RDONLY|O_CLOEXEC)) < 0) continue;
        ssize_t got = read(fd,into->text+used,500);
        close(fd);
        used += (size_t)MAX(0,got);
    }
    return into->clock && clockOf(pid) == into->clock;
}
static void clocks(void) {
    enum { Most = 6000 };
    Look *seen = calloc(Most,sizeof(Look)), now;
    BOOL *still = calloc(Most,sizeof(BOOL));
    long same = 0, early = 0, wrong = 0;
    for (int turn=0; turn<200; turn++) {
        int count = 0;
        DIR *dir = opendir("/proc");
        struct dirent *item;
        while (dir && count < Most && (item = readdir(dir)))
            if (isdigit((unsigned char)item->d_name[0])) {
                still[count] = look(atoi(item->d_name),&seen[count]);
                count++;
            }
        if (dir) closedir(dir);
        for (int again=0; again<2; again++) {
            usleep(10000);
            for (int i=0; i<count; i++) {
                if (!still[i]) continue;
                still[i] = look(seen[i].pid,&now) && now.clock == seen[i].clock;
                if (!still[i]) continue;
                BOOL changed = memcmp(now.text,seen[i].text,sizeof(now.text)) != 0;
                if (again) { same++; wrong += changed; } else early += changed;
                seen[i] = now;
            }
        }
    }
    printf("{\"stood_still\": %ld, \"counted_late\": %ld, \"changed_all_the_same\": %ld}\n",same,early,wrong);
    free(seen);
    free(still);
}

#define TIMED(name,turns,work) do { \
    double least = 1e9; \
    for (int turn=0; turn<turns; turn++) { \
        NSAutoreleasePool *pool = [NSAutoreleasePool new]; \
        double began = spent(); \
        work; \
        least = MIN(least,(spent()-began)*1e6); \
        [pool drain]; \
    } \
    printf("%s\"%s\": %.0f",first ? "" : ", ",name,least); first = NO; \
} while (0)

static void parts(void) {
    LAProcSampler *one = [[LAProcSampler alloc] initWithPrevious:nil];
    usleep(200000);
    LAProcSampler *sample = [[LAProcSampler alloc] initWithPrevious:one];
    NSArray *all = [sample processes];
    int app = 0;
    for (LAProcessEntry *entry in all) if ([[entry name] hasPrefix:@"app-"]) { app = [entry pid]; break; }
    BOOL first = YES;
    printf("{");
    TIMED("whole_sample",12,take(sample,LANeedEverything));
    // The processors, memory and load alone, and with the processes. Then after LAProcSampler stopped.
    TIMED("system",40,take(sample,0));
    TIMED("processes",12,take(sample,LANeedProcesses|LANeedActivity|LANeedCommands));
    TIMED("processes_basics",12,take(sample,LANeedProcesses));
    TIMED("first_sight",4,take(nil,LANeedEverything));
    take(sample,LANeedEverything);
    TIMED("gpus",20,[LAGPU sampleCards:[sample gpus] needs:LANeedEverything historyCount:[sample historyCount]
        append:YES afterGap:NO]);
    TIMED("telemetry",20,[LASystemTelemetry sampleWithPrevious:[sample telemetry] cards:[sample gpus]
        needs:LANeedEverything historyCount:[sample historyCount] append:YES afterGap:NO]);
    TIMED("services",5,[LASystemTelemetry sampleServicesWithProcesses:all]);
    TIMED("detail_of_one",20,[sample inspectDetailForPID:app]);
    TIMED("entries",12,[sample processes]);
    TIMED("list_flat",12,[sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU
        ascending:NO displayMode:LAProcessListFlat]);
    TIMED("list_power",12,[sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByPower
        ascending:NO displayMode:LAProcessListFlat]);
    TIMED("list_tree",12,[sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU
        ascending:NO displayMode:LAProcessListTree]);
    TIMED("list_grouped",12,[sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU
        ascending:NO displayMode:LAProcessListGrouped]);
    TIMED("list_search",12,[sample filteredProcessesWithScope:LAFilterAll query:@"app-" sortBy:LASortByCPU
        ascending:NO displayMode:LAProcessListFlat]);
    TIMED("row_identities",12,[all valueForKey:@"identity"]);
    TIMED("report_text",5,[sample exportTextReportFahrenheit:NO]);
    TIMED("report_json",5,[sample exportJSONReport]);
    printf(", \"processes\": %lu}\n",(unsigned long)[all count]);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    const char *part = argc > 1 ? argv[1] : "";
    int count = argc > 2 ? atoi(argv[2]) : 1000;
    if (!strcmp(part,"samples")) samples(count,2000);
    else if (!strcmp(part,"paced")) samples(count,500000);
    else if (!strcmp(part,"churn")) samples(count,20000);
    else if (!strcmp(part,"kept")) keptFiles();
    else if (!strcmp(part,"clock")) clocks();
    else if (!strcmp(part,"floors")) floors();
    else if (!strcmp(part,"parts")) parts();
    else { fprintf(stderr,"bench-sampler samples|paced|churn COUNT, floors, parts, kept or clock\n"); return 2; }
    [pool drain];
    return 0;
}

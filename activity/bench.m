// SPDX-License-Identifier: GPL-2.0-or-later
// What Activity Monitor's sampler costs with no window, for activity/bench.
// It reads the test container's own processes and prints one JSON object.
//
//   bench-sampler samples COUNT   COUNT readings in a row, the last 60 kept as the app keeps them
//   bench-sampler floors          what the kernel takes for each file of a process, read with nothing else
//   bench-sampler parts           each reading and each view's list by itself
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

@interface LAProcSampler (Bench)
- (unsigned long long)sampleCPU;
- (void)sampleMemory;
- (void)sampleLoadAndUptime;
- (void)sampleProcesses:(NSDictionary *)before cpuDelta:(unsigned long long)ticks deltaTime:(double)dt;
@end
@interface LAGPU (Bench)
+ (NSArray *)sampleCards:(NSArray *)previous historyCount:(NSUInteger)count append:(BOOL)append;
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

static void samples(int count, BOOL churn) {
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
        usleep(churn ? 20000 : 2000);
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
    LAProcSampler *scratch = [[LAProcSampler alloc] initWithPrevious:sample];
    NSDictionary *known = [[scratch valueForKey:@"knownProcesses"] retain];
    NSArray *all = [sample processes];
    int app = 0;
    for (LAProcessEntry *entry in all) if ([[entry name] hasPrefix:@"app-"]) { app = [entry pid]; break; }
    BOOL first = YES;
    printf("{");
    TIMED("whole_sample",12,[[[LAProcSampler alloc] initWithPrevious:sample] release]);
    TIMED("processes",12,[scratch sampleProcesses:known cpuDelta:1000 deltaTime:1]);
    TIMED("processes_first_sight",4,[scratch sampleProcesses:nil cpuDelta:1000 deltaTime:1]);
    TIMED("cpu",40,[scratch sampleCPU]);
    TIMED("memory",40,[scratch sampleMemory]);
    TIMED("load",40,[scratch sampleLoadAndUptime]);
    TIMED("gpus",20,[LAGPU sampleCards:[sample gpus] historyCount:[sample historyCount] append:YES]);
    TIMED("telemetry",20,[LASystemTelemetry sampleWithPrevious:[sample telemetry] gpuInodes:[NSSet set]
        historyCount:[sample historyCount] append:YES]);
    TIMED("services",5,[LASystemTelemetry sampleServicesWithProcesses:all]);
    TIMED("detail_of_one",20,[sample inspectDetailForPID:app]);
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
    if (!strcmp(part,"samples")) samples(count,NO);
    else if (!strcmp(part,"churn")) samples(count,YES);
    else if (!strcmp(part,"floors")) floors();
    else if (!strcmp(part,"parts")) parts();
    else { fprintf(stderr,"bench-sampler samples|churn COUNT, floors or parts\n"); return 2; }
    [pool drain];
    return 0;
}

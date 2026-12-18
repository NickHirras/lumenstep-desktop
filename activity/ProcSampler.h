// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

#define LA_HISTORY_MAX 60

typedef enum {
    LASortByCPU = 0,
    LASortByMemory,
    LASortByPID,
    LASortByName,
    LASortByUser,
    LASortByThreads,
    LASortByCPUTime
} LASortColumn;

typedef enum {
    LAFilterAll = 0,
    LAFilterMine,
    LAFilterActive
} LAProcessScope;

@interface LAProcessEntry : NSObject {
    int pid;
    int ppid;
    unsigned int uid;
    NSString *user;
    NSString *name;
    NSString *commandLine;
    char stateChar;
    NSInteger niceValue;
    NSInteger threads;
    double cpuPercent;
    double cpuTimeSeconds;
    unsigned long long rssBytes;
    unsigned long long vsizeBytes;
    unsigned long long swapBytes;
    double memPercent;
    unsigned long long startTimeTicks;
}

- (NSString *)identity;
- (NSString *)signalRestriction;
- (BOOL)stillMatches;
- (int)pid;
- (int)ppid;
- (unsigned int)uid;
- (NSString *)user;
- (NSString *)name;
- (NSString *)commandLine;
- (char)stateChar;
- (NSString *)stateLabel;
- (NSInteger)niceValue;
- (NSInteger)threads;
- (double)cpuPercent;
- (double)cpuTimeSeconds;
- (NSString *)formattedCPUTime;
- (unsigned long long)rssBytes;
- (unsigned long long)vsizeBytes;
- (unsigned long long)swapBytes;
- (double)memPercent;
- (unsigned long long)startTimeTicks;
@end

@interface LAProcessDetail : NSObject {
    int pid;
    NSString *exePath;
    NSString *cwdPath;
    NSInteger openFDs;
    unsigned long long ioReadBytes;
    unsigned long long ioWriteBytes;
    BOOL hasIOStats;
    unsigned long long voluntarySwitches;
    unsigned long long nonVoluntarySwitches;
}

- (int)pid;
- (NSString *)exePath;
- (NSString *)cwdPath;
- (NSInteger)openFDs;
- (unsigned long long)ioReadBytes;
- (unsigned long long)ioWriteBytes;
- (BOOL)hasIOStats;
- (unsigned long long)voluntarySwitches;
- (unsigned long long)nonVoluntarySwitches;
@end

typedef struct {
    unsigned long long user;
    unsigned long long nice;
    unsigned long long system;
    unsigned long long idle;
    unsigned long long iowait;
    unsigned long long irq;
    unsigned long long softirq;
    unsigned long long steal;
} LACpuTicks;

// One DRM card. Missing measurements are NAN, including gaps during suspend.
@interface LAGPU : NSObject {
    NSString *name, *model;
    unsigned long long deviceInode;
    BOOL suspended;
    double utilization, vramPercent;
    unsigned long long vramUsed, vramTotal;
    double histBusy[LA_HISTORY_MAX], histVRAM[LA_HISTORY_MAX];
}
- (NSString *)name;
- (NSString *)model;
- (BOOL)suspended;
- (double)utilization;
- (double)vramPercent;
- (unsigned long long)vramUsed;
- (unsigned long long)vramTotal;
- (const double *)historyUtilization;
- (const double *)historyVRAM;
@end

@interface LAProcSampler : NSObject {
    BOOL hasPreviousSample, available;
    LACpuTicks prevTotalTicks;
    LACpuTicks *prevCoreTicks;
    NSUInteger coreCapacity;
    NSUInteger coreCount;
    NSMutableDictionary *prevProcTicks; // key "pid:starttime" -> NSNumber(ull)
    NSMutableDictionary *uidCache;

    long clockTicksPerSec;
    long pageSizeBytes;
    unsigned int currentUid;

    // Static host info
    NSString *cpuModel;
    NSString *kernelRelease;
    NSString *hostname;

    // Latest CPU metrics (0..100)
    double cpuTotalPercent;
    double cpuUserPercent;
    double cpuSystemPercent;
    double cpuIOWaitPercent;
    double cpuIdlePercent;
    double *corePercents;

    // Latest Memory metrics (bytes)
    unsigned long long memTotalBytes;
    unsigned long long memAvailableBytes;
    unsigned long long memUsedBytes;
    unsigned long long memBuffersBytes;
    unsigned long long memCachedBytes;
    unsigned long long memReclaimableBytes;
    unsigned long long memSharedBytes;
    unsigned long long memFreeBytes;
    unsigned long long swapTotalBytes;
    unsigned long long swapUsedBytes;
    double memUsedPercent;
    double swapUsedPercent;

    // Load, uptime, tasks
    double load1, load5, load15;
    double uptimeSeconds;
    NSUInteger totalProcesses;
    NSUInteger runningProcesses;
    NSUInteger sleepingProcesses;
    NSUInteger totalThreads;
    NSUInteger sampleCount;

    // Rolling history arrays (chronological oldest..newest)
    double histCpuUser[LA_HISTORY_MAX];
    double histCpuSys[LA_HISTORY_MAX];
    double histCpuIO[LA_HISTORY_MAX];
    double histCpuTotal[LA_HISTORY_MAX];
    double histMemPct[LA_HISTORY_MAX];
    double histSwapPct[LA_HISTORY_MAX];
    NSUInteger historyCount;

    NSArray *processes, *gpus;
}

+ (NSString *)formatBytes:(unsigned long long)bytes;
+ (NSString *)formatUptime:(double)seconds;

// Each published sample stays immutable while the worker takes the next.
- (id)initWithPrevious:(LAProcSampler *)previous;
- (BOOL)available;
- (LAProcessDetail *)inspectDetailForPID:(int)pid;

- (NSUInteger)sampleCount;
- (NSUInteger)coreCount;
- (unsigned int)currentUid;
- (NSString *)cpuModel;
- (NSString *)kernelRelease;
- (NSString *)hostname;

- (double)cpuTotalPercent;
- (double)cpuUserPercent;
- (double)cpuSystemPercent;
- (double)cpuIOWaitPercent;
- (double)cpuIdlePercent;
- (double)corePercentAtIndex:(NSUInteger)index;

- (unsigned long long)memTotalBytes;
- (unsigned long long)memAvailableBytes;
- (unsigned long long)memUsedBytes;
- (unsigned long long)memBuffersBytes;
- (unsigned long long)memCachedBytes;
- (unsigned long long)memReclaimableBytes;
- (unsigned long long)memSharedBytes;
- (unsigned long long)memFreeBytes;
- (unsigned long long)swapTotalBytes;
- (unsigned long long)swapUsedBytes;
- (double)memUsedPercent;
- (double)swapUsedPercent;

- (double)load1;
- (double)load5;
- (double)load15;
- (double)uptimeSeconds;
- (NSUInteger)totalProcesses;
- (NSUInteger)runningProcesses;
- (NSUInteger)sleepingProcesses;
- (NSUInteger)totalThreads;

- (NSUInteger)historyCount;
- (const double *)historyCpuUser;
- (const double *)historyCpuSys;
- (const double *)historyCpuIO;
- (const double *)historyCpuTotal;
- (const double *)historyMemPercent;
- (const double *)historySwapPercent;

- (NSArray *)gpus;
- (NSArray *)processes;
- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending;
@end

// One Linux process handle per review. No fallback to signaling a numeric PID.
@interface LAProcessReview : NSObject {
    LAProcessEntry *entry;
    int handle, requested;
}
- (id)initWithEntry:(LAProcessEntry *)process signal:(int)number error:(NSString **)error;
- (NSString *)sendOnce;
@end

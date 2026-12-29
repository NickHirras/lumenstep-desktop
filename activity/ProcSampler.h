// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#import "SystemSensors.h"

typedef enum {
    LASortByCPU = 0,
    LASortByMemory,
    LASortByPID,
    LASortByName,
    LASortByUser,
    LASortByThreads,
    LASortByCPUTime,
    LASortByIO,
    LASortByPower
} LASortColumn;

typedef enum {
    LAFilterAll = 0,
    LAFilterMine,
    LAFilterActive
} LAProcessScope;

typedef enum {
    LAProcessListFlat = 0,
    LAProcessListTree,
    LAProcessListGrouped
} LAProcessDisplayMode;

@interface LAProcessEntry : NSObject {
    int pid;
    int ppid;
    unsigned int uid;
    NSString *user;
    NSString *name;
    NSString *commandLine;
    NSString *appGroup;
    NSString *cgroupUnit;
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
    BOOL hasIORate;
    double ioReadBytesPerSec;
    double ioWriteBytesPerSec;
    BOOL hasPower;
    double powerScore;
    double powerWatts;
    double powerCPU;
    double powerGPU;
    double powerWakeup;
    double powerIO;
    double wakeupsPerSec;
    BOOL hasGPUActivity;
    double gpuPercent;
    NSUInteger treeDepth;
    BOOL treeLastChild;
    NSUInteger groupMemberCount;
    NSArray *groupMemberPIDs;
@public
    // What the next sample subtracts to tell what happened in between.
    unsigned long long cpuTicks, readBytes, writtenBytes, ctxtSwitches;
    BOOL hasIOBytes, hasCtxtSwitches, hasGPUEngineSeconds;
    double gpuEngineSeconds;
    NSArray *drmFDs;
}

- (NSString *)identity;
- (NSString *)signalRestriction;
// The desktop itself runs in this process: the window manager, or what started
// this session. Stopping it freezes the screen or signs the person out.
- (BOOL)holdsSession;
- (BOOL)stillMatches;
- (int)pid;
- (int)ppid;
- (unsigned int)uid;
- (NSString *)user;
- (NSString *)name;
- (NSString *)commandLine;
- (NSString *)appGroup;
- (NSString *)cgroupUnit;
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
- (BOOL)hasIORate;
- (double)ioReadBytesPerSec;
- (double)ioWriteBytesPerSec;
- (double)ioTotalBytesPerSec;
- (BOOL)hasPower;
- (double)powerScore;
- (double)powerWatts;
- (double)powerCPU;
- (double)powerGPU;
- (double)powerWakeup;
- (double)powerIO;
- (double)wakeupsPerSec;
- (BOOL)hasGPUActivity;
- (double)gpuPercent;
- (NSString *)formattedPower;
- (NSString *)formattedPowerDetail;
- (NSString *)formattedPowerBreakdown;
+ (NSString *)formatPowerScore:(double)score watts:(double)watts available:(BOOL)available;
+ (double)powerScoreForCPUPercent:(double)cpuPct
                            cores:(NSUInteger)cores
                       gpuPercent:(double)gpuPct
                    wakeupsPerSec:(double)wakeups
                    ioBytesPerSec:(double)ioBps
                           outCPU:(double *)outCPU
                           outGPU:(double *)outGPU
                        outWakeup:(double *)outWakeup
                            outIO:(double *)outIO;
+ (double)parseDRMEngineSecondsFromFDInfo:(const char *)text
                                   driver:(NSString **)outDriver
                                 clientID:(NSString **)outClientID
                                   hasDRM:(BOOL *)outHasDRM;
+ (void)attributePowerWatts:(double)batteryDrainWatts
                discharging:(BOOL)discharging
                toProcesses:(NSArray *)entries;
- (NSUInteger)treeDepth;
- (BOOL)treeLastChild;
- (BOOL)isGroup;
- (NSUInteger)groupMemberCount;
- (NSArray *)groupMemberPIDs;
- (LAProcessEntry *)copyWithTreeDepth:(NSUInteger)depth lastChild:(BOOL)last;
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
    BOOL hasGPUStats;
    NSString *gpuDriver;
    unsigned long long gpuVRAMBytes;
    double gpuEngineSeconds;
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
- (BOOL)hasGPUStats;
- (NSString *)gpuDriver;
- (unsigned long long)gpuVRAMBytes;
- (double)gpuEngineSeconds;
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
    double tempEdgeCelsius, tempHotspotCelsius, tempMemCelsius;
    double fanRPM, powerWatts, coreClockMHz, memClockMHz;
    double histBusy[LA_HISTORY_MAX], histVRAM[LA_HISTORY_MAX], histTemp[LA_HISTORY_MAX];
}
- (NSString *)name;
- (NSString *)model;
- (unsigned long long)deviceInode;
- (BOOL)suspended;
- (double)utilization;
- (double)vramPercent;
- (unsigned long long)vramUsed;
- (unsigned long long)vramTotal;
- (double)tempEdgeCelsius;
- (double)tempHotspotCelsius;
- (double)tempMemCelsius;
- (double)primaryTempCelsius;
- (double)fanRPM;
- (double)powerWatts;
- (double)coreClockMHz;
- (double)memClockMHz;
- (const double *)historyUtilization;
- (const double *)historyVRAM;
- (const double *)historyTemp;
@end

// The same processes as in "fresh", in the order they are shown in. New ones come last.
NSArray *LAKeepingOrder(NSArray *shown, NSArray *fresh);

@interface LAProcSampler : NSObject {
    BOOL hasPreviousSample, available;
    LACpuTicks prevTotalTicks;
    LACpuTicks *prevCoreTicks;
    NSUInteger coreCapacity;
    NSUInteger coreCount;
    NSDictionary *knownProcesses; // key "pid:starttime" -> LAProcessEntry, for the next sample to start from
    double sampleTimestamp;
    double sampleWallTime;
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
    double *coreHistory; // coreCapacity * LA_HISTORY_MAX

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
    LASystemTelemetry *telemetry;
}

+ (NSString *)formatBytes:(unsigned long long)bytes;
+ (NSString *)formatUptime:(double)seconds;

// Each published sample stays immutable while the worker takes the next.
- (id)initWithPrevious:(LAProcSampler *)previous;
- (BOOL)available;
- (LAProcessDetail *)inspectDetailForPID:(int)pid;

- (NSUInteger)sampleCount;
- (double)sampleWallTime;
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
- (const double *)historyForCoreAtIndex:(NSUInteger)index;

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
- (LASystemTelemetry *)telemetry;
- (NSArray *)processes;
- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending;
- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending
                               treeMode:(BOOL)treeMode;
- (NSArray *)filteredProcessesWithScope:(LAProcessScope)scope
                                  query:(NSString *)query
                                 sortBy:(LASortColumn)column
                              ascending:(BOOL)ascending
                            displayMode:(LAProcessDisplayMode)displayMode;

// Snapshot diagnostic exports (works on both live and Flight Recorder snapshots).
- (NSString *)exportTextReportFahrenheit:(BOOL)useFahrenheit;
- (NSString *)exportJSONReport;
@end

// One Linux process handle per review. No fallback to signaling a numeric PID.
@interface LAProcessReview : NSObject {
    LAProcessEntry *entry;
    int handle, requested;
}
- (id)initWithEntry:(LAProcessEntry *)process signal:(int)number error:(NSString **)error;
- (NSString *)sendOnce;
+ (NSString *)setNice:(int)niceValue forEntry:(LAProcessEntry *)process;
// Whether this account may move a process from one priority to another. Linux
// lets anyone lower a priority, and few people raise it again.
+ (BOOL)mayChangeNice:(int)from to:(int)to;
@end

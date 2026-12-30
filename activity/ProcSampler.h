// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>
#import "SystemSensors.h"

// A process's share of the battery's draw is an estimate to one decimal. Below the smallest step shown it is
// said to be below it, never written as a figure.
static const double LAPowerNoiseWatts = 0.1;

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
    LAProcessListGrouped,
    LAProcessListApps           // see LAOutline
} LAProcessDisplayMode;

// What a row of the outline stands for, in the order they come in when apps are first.
typedef enum { LARowProcess = 0, LARowApp, LARowBackground, LARowKernel } LARowKind;

// Figures of one process, or of a group of them, as they are shown.
typedef struct {
    int ppid;
    char state;
    BOOL hasSwap, hasIORate, hasPower, hasGPUActivity;
    long nice, threads;
    unsigned long long rssBytes, vsizeBytes, swapBytes;
    // cpuPercent is a share of the whole computer. A person is shown it times `cores`, where 100 is one core.
    double cpuPercent, cpuTimeSeconds, memPercent, cores;
    double ioReadBytesPerSec, ioWriteBytesPerSec, wakeupsPerSec, gpuPercent;
    double powerScore, powerWatts, powerCPU, powerGPU, powerWakeup, powerIO;
} LAProcessFigures;

@class LAProcessFacts, LAPages;
struct LARecord;

@interface LAProcessEntry : NSObject {
    int pid;
    unsigned int uid;
    unsigned long long startTimeTicks;
    LAProcessFacts *facts;
    LAProcessFigures figures;
    NSUInteger treeDepth;
    BOOL treeLastChild;
    NSArray *groupMemberPIDs;
    // Only in the outline. Its groups count their members in place of listing them.
    LARowKind kind;
    BOOL notResponding;
    int *memberPIDs;
    NSUInteger memberCount;
    NSString *key, *mostly;
    LAProcessEntry *mainProcess;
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
// Where one core in full use is 100, so a process with several busy threads goes above it.
- (double)cpuCorePercent;
// How many of them there are to share the computer.
- (double)cpuCores;
- (double)cpuTimeSeconds;
- (NSString *)formattedCPUTime;
- (unsigned long long)rssBytes;
- (unsigned long long)vsizeBytes;
- (BOOL)hasSwap;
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
- (NSUInteger)treeDepth;
- (BOOL)treeLastChild;
- (BOOL)isGroup;
- (NSUInteger)groupMemberCount;
- (NSArray *)groupMemberPIDs;
- (LARowKind)rowKind;
// The desktop asked one of its windows for a sign of life and got none.
- (BOOL)isNotResponding;
// The one member that takes most of what the list is sorted by, or nil.
- (NSString *)mostly;
- (BOOL)hasMemberPID:(int)member;
// What Quit is about: the process itself, or the one of a group that the others came from. Nil when a group
// has no such process, as with several programs of one name.
- (LAProcessEntry *)mainProcess;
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
typedef struct { LACpuTicks ticks; double percent; } LACore;

// One DRM card. Missing measurements are NAN, including gaps during suspend.
@interface LAGPU : NSObject {
    NSString *name, *model;
    unsigned long long deviceInode;
    BOOL suspended;
    double utilization, vramPercent;
    unsigned long long vramUsed, vramTotal;
    double tempEdgeCelsius, tempHotspotCelsius, tempMemCelsius;
    double fanRPM, powerWatts, coreClockMHz, memClockMHz;
    LATrack history;        // use, memory and temperature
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
    LANeeds needs;
    BOOL available;
    NSUInteger sampleCount;
    double sampleTimestamp, sampleWallTime;

    // Since the reading before: seconds, and ticks of all processors. 0 when not known.
    double sinceBefore;
    unsigned long long ticksSpent;

    LACpuTicks totalTicks;
    LACore *cores;
    NSUInteger coreCount;

    // One record to a process, in the order the kernel lists them. See ProcessStore.inc.
    const struct LARecord **records;
    LAPages *pages;
    // What the battery gives, and the power score it is shared out by. 0 when it gives nothing.
    double batteryWatts, powerShared;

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

    LATrack history;            // see sampleNow:
    NSUInteger historyCount;

    NSArray *gpus;
    LASystemTelemetry *telemetry;
}

+ (NSString *)formatBytes:(unsigned long long)bytes;
+ (NSString *)formatUptime:(double)seconds;

// Each published sample stays immutable while the worker takes the next.
- (id)initWithPrevious:(LAProcSampler *)previous;
// Only a part of the figures. After a gap, in which nothing was read, the charts show one and rates start
// anew: nothing is measured against `previous`.
- (id)initWithPrevious:(LAProcSampler *)previous needs:(LANeeds)needs afterGap:(BOOL)gap;
// Two readings of everything, `span` seconds apart, and the second of them: it has every figure, rates too.
+ (LAProcSampler *)sampleOfEverythingAfter:(LAProcSampler *)previous span:(double)span afterGap:(BOOL)gap;
// Closes every file kept open between readings and forgets what they said. Call it when readings stop, on
// the thread that takes them, as it waits for one under way. The next reading opens what it needs again.
+ (void)stopReading;
+ (NSUInteger)filesKeptOpen;
- (LANeeds)needs;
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

// A moment in seconds since 1970, as reports write it.
NSString *LATimestamp(double wallTime);

// Which processes have a window, as the desktop tells it, and which of those did not answer.
@interface LAWindowOwners : NSObject {
    NSUInteger count;
    int *pids;
    BOOL *silent;
}
// Each is {"pid": number, "responding": boolean}. Nil for anything else.
+ (LAWindowOwners *)ownersFromList:(id)list;
- (NSUInteger)count;
- (BOOL)hasPID:(int)pid;
- (BOOL)isSilent:(int)pid;
// The same windows, all of them taken to answer.
- (LAWindowOwners *)answering;
@end

// The list of processes as apps: a row to an app with its helpers, then what runs in the background, then the
// kernel's own threads in one row. A row of several processes opens in place. Main thread only.
@interface LAOutline : NSObject {
    NSMutableDictionary *names;     // of the groups in the last list: what each is called and stands for
    NSMutableSet *open;
    LAWindowOwners *windows;
    NSUInteger matched, pass;
}
// Without this, an app is what systemd started as one.
- (void)setWindows:(LAWindowOwners *)owners;
- (LAWindowOwners *)windows;
- (BOOL)isOpen:(LAProcessEntry *)row;
- (void)setOpen:(BOOL)flag row:(LAProcessEntry *)row;
// With appsFirst the kinds stay together, and an app that does not respond is first of all. `held` are rows
// whose order to keep, or nil.
- (NSArray *)rowsOf:(LAProcSampler *)sample scope:(LAProcessScope)scope query:(NSString *)query
             sortBy:(LASortColumn)column ascending:(BOOL)ascending appsFirst:(BOOL)appsFirst
            keeping:(NSArray *)held;
// Processes in the last list, in open rows and closed ones.
- (NSUInteger)matched;
@end

// The parent of a process, or 0. Whether the desktop itself runs in one: see -holdsSession.
pid_t LAParentOf(pid_t pid);
BOOL LAHoldsSession(pid_t pid);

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

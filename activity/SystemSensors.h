// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

#ifndef LA_HISTORY_MAX
#define LA_HISTORY_MAX 60
#endif

// A figure's last LA_HISTORY_MAX readings. Snapshots share one row of numbers that only grows at its end,
// each with its own place to start, so keeping sixty of them costs little more than keeping one.
@interface LAHistory : NSObject {
@public
    NSUInteger width, used;
    double *values;
}
@end
typedef struct { LAHistory *held; const double *from; } LATrack;

@class LASensorName;

// What of the computer a reading takes. What is left out reads as unavailable, not as zero, and all the
// rest is the same as in a full reading. The processors, memory, load and uptime are always read.
typedef enum {
    LANeedProcesses = 1,        // name, state, priority, threads, CPU and memory of each process
    LANeedActivity = 2,         // owner, swap, wakeups, Disk I/O, graphics and Power of each process
    LANeedCommands = 4,         // command line, service, app group and the whole of a long name
    LANeedTemperatures = 8,     // and fans
    LANeedPower = 16,           // battery, clocks and profile
    LANeedDisk = 32,
    LANeedNetwork = 64,
    LANeedPressure = 128,
    LANeedGraphics = 256,
    LANeedEverything = 511,
    // The Services list adds up its processes by service.
    LANeedServices = LANeedProcesses | LANeedCommands,
    // These show how much something did since the reading before, so they take two readings that have them.
    LANeedsWithRates = LANeedActivity | LANeedDisk | LANeedNetwork
} LANeeds;

// What to call the parts of a reading that `needs` names, for a person and for a program that reads a report.
NSString *LANamesOfNeeds(LANeeds needs);
NSArray *LAKeysOfNeeds(LANeeds needs);

typedef enum {
    LASensorCPU = 0,
    LASensorGPU,
    LASensorMemory,
    LASensorStorage,
    LASensorWireless,
    LASensorBoard
} LASensorCategory;

typedef enum {
    LASensorNormal = 0,
    LASensorWarm,
    LASensorCritical
} LASensorAlert;

// One hardware temperature channel from hwmon or thermal_zone.
// Missing or suspended readings are NAN.
@interface LATempSensor : NSObject {
    LASensorName *name;     // shared by every snapshot
    double celsius;
    double maxCelsius;
    double critCelsius;
    BOOL suspended;
    LATrack history;
}
+ (NSString *)formatTemp:(double)celsius fahrenheit:(BOOL)useFahrenheit;
+ (double)displayValue:(double)celsius fahrenheit:(BOOL)useFahrenheit;
+ (NSString *)categoryTitle:(LASensorCategory)cat;

- (NSString *)sensorID;
- (NSString *)label;
- (NSString *)driver;
- (LASensorCategory)category;
- (double)celsius;
- (double)maxCelsius;
- (double)critCelsius;
- (BOOL)suspended;
- (unsigned long long)deviceInode;
- (LASensorAlert)alertLevel;
- (const double *)historyCelsius;
@end

// One hardware fan channel from hwmon.
@interface LAFanSensor : NSObject {
    LASensorName *name;
    double rpm;
    double pwmPercent;
    BOOL suspended;
    LATrack history;
}
- (NSString *)sensorID;
- (NSString *)label;
- (NSString *)driver;
- (double)rpm;
- (double)pwmPercent;
- (BOOL)suspended;
- (unsigned long long)deviceInode;
- (const double *)historyRPM;
@end

// System power, battery, CPU clock, power profile and throttling telemetry.
@interface LAPowerStatus : NSObject {
    BOOL available;
    BOOL onAC;
    BOOL hasBattery;
    NSString *batteryStatus;
    double batteryPercent;
    double batteryPowerWatts;
    double batteryTempCelsius;
    double timeRemainingSeconds;
    double packagePowerWatts;
    double cpuFreqAvgMHz;
    double cpuFreqMinMHz;
    double cpuFreqMaxMHz;
    NSString *cpuGovernor;
    NSString *powerProfile;
    BOOL hasThrottleInfo;
    unsigned long long thermalThrottleCount;
    LATrack history;
}
+ (NSString *)formatWatts:(double)watts;
+ (NSString *)formatFrequencyMHz:(double)mhz;
+ (NSString *)formatDuration:(double)seconds;

- (BOOL)available;
- (BOOL)onAC;
- (BOOL)hasBattery;
- (NSString *)batteryStatus;
- (double)batteryPercent;
- (double)batteryPowerWatts;
- (double)batteryTempCelsius;
- (double)timeRemainingSeconds;
// What that time is until: @"empty", @"full", or nil when there is no time to tell.
- (NSString *)timeRemainingUntil;
- (double)packagePowerWatts;
- (double)headlinePowerWatts;
- (double)cpuFreqAvgMHz;
- (double)cpuFreqMinMHz;
- (double)cpuFreqMaxMHz;
- (NSString *)cpuGovernor;
- (NSString *)powerProfile;
- (BOOL)hasThrottleInfo;
- (unsigned long long)thermalThrottleCount;
- (const double *)historyPowerWatts;
@end

@interface LADiskDevice : NSObject {
    NSString *name;
    double readBytesPerSec;
    double writeBytesPerSec;
    double busyPercent;
    unsigned long long totalReadBytes;
    unsigned long long totalWriteBytes;
    unsigned long long prevReadSectors;
    unsigned long long prevWriteSectors;
    unsigned long long prevIOTicks;
}
- (NSString *)name;
- (double)readBytesPerSec;
- (double)writeBytesPerSec;
- (double)busyPercent;
- (unsigned long long)totalReadBytes;
- (unsigned long long)totalWriteBytes;
@end

@interface LADiskStats : NSObject {
    BOOL available;
    double readBytesPerSec;
    double writeBytesPerSec;
    double busyPercent;
    unsigned long long totalReadBytes;
    unsigned long long totalWriteBytes;
    double sampleTimestamp;     // 0 when this reading left the disks out
    NSArray *devices;
    LATrack history;        // read and written
}
+ (NSString *)formatRate:(double)bytesPerSec;

- (BOOL)available;
- (double)readBytesPerSec;
- (double)writeBytesPerSec;
- (double)busyPercent;
- (unsigned long long)totalReadBytes;
- (unsigned long long)totalWriteBytes;
- (NSArray *)devices;
- (const double *)historyReadBytesPerSec;
- (const double *)historyWriteBytesPerSec;
@end

@interface LANetInterface : NSObject {
    NSString *name;
    double rxBytesPerSec;
    double txBytesPerSec;
    unsigned long long totalRxBytes;
    unsigned long long totalTxBytes;
}
- (NSString *)name;
- (double)rxBytesPerSec;
- (double)txBytesPerSec;
- (unsigned long long)totalRxBytes;
- (unsigned long long)totalTxBytes;
@end

@interface LANetworkStats : NSObject {
    BOOL available;
    double rxBytesPerSec;
    double txBytesPerSec;
    unsigned long long totalRxBytes;
    unsigned long long totalTxBytes;
    double sampleTimestamp;     // 0 when this reading left the network out
    NSArray *interfaces;
    LATrack history;        // received and sent
}
- (BOOL)available;
- (double)rxBytesPerSec;
- (double)txBytesPerSec;
- (unsigned long long)totalRxBytes;
- (unsigned long long)totalTxBytes;
- (NSArray *)interfaces;
- (const double *)historyRxBytesPerSec;
- (const double *)historyTxBytesPerSec;
@end

@interface LAPressureStats : NSObject {
    BOOL available;
    double cpuSome10;
    double cpuSome60;
    double memSome10;
    double memFull10;
    double memSome60;
    double ioSome10;
    double ioFull10;
    double ioSome60;
}
+ (NSString *)levelLabelForPercent:(double)pct;

- (BOOL)available;
- (double)cpuSome10;
- (double)cpuSome60;
- (double)memSome10;
- (double)memFull10;
- (double)memSome60;
- (double)ioSome10;
- (double)ioFull10;
- (double)ioSome60;
- (double)peakSome10;
- (NSString *)summaryLabel;
@end

// One systemd service unit (user or system scope), enriched with live
// cgroup-matched CPU/RAM totals from the current process sample when running.
@interface LAServiceEntry : NSObject {
    NSString *unit;
    NSString *scope;       // @"User" or @"System"
    NSString *loadState;   // @"loaded", @"masked", etc.
    NSString *activeState; // @"active", @"failed", @"inactive", etc.
    NSString *subState;    // @"running", @"exited", @"dead", etc.
    NSString *descriptionText;
    NSUInteger processCount;
    double cpuPercent, cpuCores;
    unsigned long long rssBytes;
}
- (NSString *)identity;
- (NSString *)unit;
- (NSString *)scope;
- (NSString *)loadState;
- (NSString *)activeState;
- (NSString *)subState;
- (NSString *)stateSummary;
- (NSString *)descriptionText;
- (NSUInteger)processCount;
- (double)cpuPercent;
// The sum of its processes where one core in full use is 100.
- (double)cpuCorePercent;
- (unsigned long long)rssBytes;
- (BOOL)isRunning;
- (BOOL)isFailed;
@end

// Aggregate telemetry snapshot sampled alongside /proc.
@interface LASystemTelemetry : NSObject {
    LANeeds needs;
    NSArray *temperatures;
    NSArray *fans;
    LAPowerStatus *power, *battery;
    LADiskStats *disk;
    LANetworkStats *network;
    LAPressureStats *pressure;
    double headlineCPUTempCelsius;
    double headlineGPUTempCelsius;
    LATrack history;        // processor and graphics card
}
// Takes a reading of what `needs` asks for. `cards` are the reading's graphics cards, which show their own
// sensors. After a gap nothing is a rate of what went on in it, and the charts are broken there.
+ (LASystemTelemetry *)sampleWithPrevious:(LASystemTelemetry *)previous cards:(NSArray *)cards needs:(LANeeds)needs
    historyCount:(NSUInteger)count append:(BOOL)append afterGap:(BOOL)gap;

// The services of the person's systemd and of the computer's, asked over their buses without starting a
// program. Each is its scope, unit, load, active and sub state and description. Read only. Honors the
// LUMEN_ACTIVITY_SERVICES_FILE fixture for tests.
+ (NSArray *)readServiceUnits;
// Those services with the CPU and memory of their processes (LAProcessEntry), failed ones first.
+ (NSArray *)servicesFromUnits:(NSArray *)units processes:(NSArray *)processes;
// Both at once.
+ (NSArray *)sampleServicesWithProcesses:(NSArray *)processes;

// Return sysfs root (defaults to /sys; honors LUMEN_ACTIVITY_SYS_ROOT for tests).
+ (NSString *)sysRoot;
// Return proc telemetry root (defaults to /proc; honors LUMEN_ACTIVITY_PROC_ROOT for tests).
+ (NSString *)procRoot;

- (NSArray *)temperatures;
- (NSArray *)fans;
- (LAPowerStatus *)power;
// What each process's share of the battery's watts is taken from, also in a reading without power.
- (LAPowerStatus *)battery;
- (LADiskStats *)disk;
- (LANetworkStats *)network;
- (LAPressureStats *)pressure;
- (double)headlineCPUTempCelsius;
- (double)headlineGPUTempCelsius;
- (const double *)historyCPUTemp;
- (const double *)historyGPUTemp;
@end

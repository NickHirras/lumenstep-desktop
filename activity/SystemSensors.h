// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

#ifndef LA_HISTORY_MAX
#define LA_HISTORY_MAX 60
#endif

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
    NSString *sensorID;
    NSString *label;
    NSString *driver;
    LASensorCategory category;
    double celsius;
    double maxCelsius;
    double critCelsius;
    BOOL suspended;
    unsigned long long deviceInode;
    double histCelsius[LA_HISTORY_MAX];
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
    NSString *sensorID;
    NSString *label;
    NSString *driver;
    double rpm;
    double pwmPercent;
    BOOL suspended;
    unsigned long long deviceInode;
    double histRPM[LA_HISTORY_MAX];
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
    double histPowerWatts[LA_HISTORY_MAX];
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
    double sampleTimestamp;
    NSArray *devices;
    double histReadBps[LA_HISTORY_MAX];
    double histWriteBps[LA_HISTORY_MAX];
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
    double sampleTimestamp;
    NSArray *interfaces;
    double histRxBps[LA_HISTORY_MAX];
    double histTxBps[LA_HISTORY_MAX];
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
    double cpuPercent;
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
- (unsigned long long)rssBytes;
- (BOOL)isRunning;
- (BOOL)isFailed;
@end

// Aggregate telemetry snapshot sampled alongside /proc.
@interface LASystemTelemetry : NSObject {
    NSArray *temperatures;
    NSArray *fans;
    LAPowerStatus *power;
    LADiskStats *disk;
    LANetworkStats *network;
    LAPressureStats *pressure;
    double headlineCPUTempCelsius;
    double headlineGPUTempCelsius;
    double histCPUTemp[LA_HISTORY_MAX];
    double histGPUTemp[LA_HISTORY_MAX];
}
// Sample all system telemetry. gpuInodes holds NSNumber(unsignedLongLong) of
// DRM device inodes whose hwmon sensors are shown directly on GPU cards.
+ (LASystemTelemetry *)sampleWithPrevious:(LASystemTelemetry *)previous
                                gpuInodes:(NSSet *)gpuInodes
                             historyCount:(NSUInteger)count
                                   append:(BOOL)append;

// Sample systemd user & system services (read-only). Honors optional
// LUMEN_ACTIVITY_SERVICES_FILE fixture for deterministic tests.
// processes is an optional NSArray of LAProcessEntry for live CPU/RAM roll-up.
+ (NSArray *)sampleServicesWithProcesses:(NSArray *)processes;

// Suspend-safe helper to populate one DRM card's thermal/fan/power/clock readings.
+ (void)sampleGPUDevice:(NSString *)devicePath
              suspended:(BOOL)suspended
               tempEdge:(double *)outEdge
            tempHotspot:(double *)outHotspot
                tempMem:(double *)outMem
                 fanRPM:(double *)outFanRPM
             powerWatts:(double *)outPowerWatts
           coreClockMHz:(double *)outCoreClockMHz
            memClockMHz:(double *)outMemClockMHz;

// Return sysfs root (defaults to /sys; honors LUMEN_ACTIVITY_SYS_ROOT for tests).
+ (NSString *)sysRoot;
// Return proc telemetry root (defaults to /proc; honors LUMEN_ACTIVITY_PROC_ROOT for tests).
+ (NSString *)procRoot;

- (NSArray *)temperatures;
- (NSArray *)fans;
- (LAPowerStatus *)power;
- (LADiskStats *)disk;
- (LANetworkStats *)network;
- (LAPressureStats *)pressure;
- (double)headlineCPUTempCelsius;
- (double)headlineGPUTempCelsius;
- (const double *)historyCPUTemp;
- (const double *)historyGPUTemp;
@end

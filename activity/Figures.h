// SPDX-License-Identifier: GPL-2.0-or-later
// Every text Activity Monitor writes from a reading. The views draw these and
// bash activity/same-test compares them, so a figure is worded in one place.
#pragma once
#import "ProcSampler.h"
#import "Facts.h"

enum { ServiceScopeAll = 0, ServiceScopeRunning, ServiceScopeUser, ServiceScopeFailed, ServiceScopeCount };

static inline NSString *LABytes(unsigned long long bytes) {
    return [LAProcSampler formatBytes:bytes];
}
static inline NSString *LARate(double bytesPerSec) {
    return [LADiskStats formatRate:bytesPerSec];
}
static inline NSString *LAPercent(double value) {
    return [NSString stringWithFormat:@"%.1f%%",value];
}
static inline NSString *LATemp(double celsius, BOOL fahrenheit) {
    return [LATempSensor formatTemp:celsius fahrenheit:fahrenheit];
}

// The process list. Values are in the order of LASortColumn.
NSArray *LARowValues(LAProcessEntry *entry);
// One of them, by LASortColumn.
NSString *LARowValue(LAProcessEntry *entry, int column);
NSString *LARowCaption(LAProcessEntry *entry);
NSString *LARowLabel(LAProcessEntry *entry, LAProcessDisplayMode mode);
// The details pane: a name and a line under it, then name and value in turn.
NSArray *LAProcessFields(LAProcessEntry *entry, LAProcessDetail *detail);
// The same with what was looked up when Details opened: what started it, the ports it waits on and the room
// that deleted files it still has open take. `facts` may be nil.
NSArray *LADetailFields(LAProcessEntry *entry, LAProcessDetail *detail, LADetailFacts *facts);
NSString *LACopyText(LAProcessEntry *entry);

// Services. Values are unit, scope, state, CPU, memory and description.
NSArray *LAServiceValues(LAServiceEntry *entry);
NSString *LAServiceCaption(LAServiceEntry *entry);
NSString *LAServiceLabel(LAServiceEntry *entry);
NSArray *LAServicesShown(NSArray *services, int scope, NSString *query);

// The footer.
NSString *LAProcessStatus(LAProcSampler *sample, NSUInteger shown, double interval, BOOL compact);
NSString *LAHistoryStatus(LAProcSampler *sample, double interval);
NSString *LAServiceStatus(NSArray *services, NSUInteger shown, BOOL loaded);
// When a list that is not live was read.
NSString *LAServiceRead(NSDate *when);
NSString *LARecorderText(NSUInteger count, NSUInteger index, double offsetSeconds);

// Overview and Resources. A level is a LASensorAlert, for the colour.
NSString *LAMeasured(LAProcSampler *sample, double percent);
NSString *LACompactSummary(LAProcSampler *sample);
// Each is a "text", a "level" and whether it has a "dot".
NSString *LAMissing(LAProcSampler *sample, LANeeds part, NSString *what);
NSArray *LAOverviewSegments(LAProcSampler *sample, BOOL fahrenheit);
NSString *LAStatsLabel(LAProcSampler *sample, BOOL fahrenheit, BOOL expanded);
// Name and value in turn.
NSArray *LABreakdown(LAProcSampler *sample);
double LAHistoryCeiling(LAProcSampler *sample, BOOL memory);
// "title", "caption" and, where they show, "reading" and "last".
NSDictionary *LAHistoryTexts(LAProcSampler *sample, BOOL memory, BOOL narrow);
NSString *LAGPUTitle(LAGPU *gpu);
NSString *LAGPULine(LAGPU *gpu, BOOL fahrenheit);
NSString *LAGPUReading(LAGPU *gpu, BOOL memory);
NSString *LAGPUCaption(LAGPU *gpu, BOOL memory, NSUInteger samples);
NSString *LAThermalReading(LAProcSampler *sample, BOOL fahrenheit);
double LAThermalCeiling(LAProcSampler *sample);
NSString *LAThermalTop(double ceilingCelsius, BOOL fahrenheit);
NSString *LAThermalCaption(LAProcSampler *sample, BOOL fahrenheit);
NSString *LATempValue(LATempSensor *sensor, BOOL fahrenheit);
NSString *LAFanValue(LAFanSensor *fan);
NSString *LADiskReading(LADiskStats *disk);
double LADiskCeiling(LAProcSampler *sample);
NSString *LADiskCaption(LADiskStats *disk);
NSString *LANetworkReading(LANetworkStats *net);
double LANetworkCeiling(LAProcSampler *sample);
NSString *LANetworkCaption(LANetworkStats *net);
// Each is a name "k", a value "v", a "level" and whether it has a "dot".
NSArray *LAPowerRows(LAProcSampler *sample, BOOL fahrenheit);
NSArray *LAPressureRows(LAProcSampler *sample, BOOL wide);
NSString *LAHostLine(LAProcSampler *sample);

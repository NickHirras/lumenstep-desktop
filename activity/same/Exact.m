// SPDX-License-Identifier: GPL-2.0-or-later
// Linked into the frozen program only, and changes nothing it prints. Before its JSON report it adds the
// unrounded values drive.py needs to say exactly what an approved change of wording must show in place of the
// reference's: each share of the processor, each process's watts, what the battery said, what each fan is set
// to and each process's time on a graphics card.
#import <Foundation/Foundation.h>
#import "ProcSampler.h"
#include <objc/runtime.h>
#include <stdio.h>

@implementation LAProcSampler (LAExact)
+ (void)load {
    method_exchangeImplementations(class_getInstanceMethod(self,@selector(exportJSONReport)),
        class_getInstanceMethod(self,@selector(exactJSONReport)));
}
- (NSString *)exactJSONReport {
    printf("exact cores %lu\n",(unsigned long)[self coreCount]);
    LAPowerStatus *power = [[self telemetry] power];
    printf("exact battery %d %.17g %.17g %s\n",[power hasBattery],[power batteryPowerWatts],[power batteryPercent],
        [[power batteryStatus] length] ? [[power batteryStatus] UTF8String] : "");
    for (LAFanSensor *fan in [[self telemetry] fans])
        if (![fan suspended]) printf("exact fan %.17g %.17g %s\n",[fan rpm],[fan pwmPercent],[[fan label] UTF8String]);
    for (LAProcessEntry *e in [self processes]) {
        LAProcessDetail *detail = [self inspectDetailForPID:[e pid]];
        if ([detail hasGPUStats] && [detail gpuEngineSeconds] > 0)
            printf("exact engine %d %.17g\n",[e pid],[detail gpuEngineSeconds]);
    }
    for (LAProcessEntry *e in [self processes])
        printf("exact process %d\t%.17g\t%.17g\n",[e pid],[e cpuPercent],[e powerWatts]);
    for (LAProcessEntry *e in [self filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByPID
            ascending:YES displayMode:LAProcessListGrouped])
        printf("exact grouped row %d\t%.17g\t%.17g\n",[e pid],[e cpuPercent],[e powerWatts]);
    for (LAServiceEntry *s in [LASystemTelemetry sampleServicesWithProcesses:[self processes]])
        printf("exact service %s\t%.17g\t%.17g\n",[[s identity] UTF8String],[s cpuPercent],(double)NAN);
    return [self exactJSONReport];
}
@end

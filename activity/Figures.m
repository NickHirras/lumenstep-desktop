// SPDX-License-Identifier: GPL-2.0-or-later
#import "Figures.h"
#import "LumenChart.h"
#import "LumenFormats.h"

static NSString *formatGroupedInt(unsigned long long n) {
    if (n < 1000ULL) return [NSString stringWithFormat:@"%llu", n];
    if (n < 1000000ULL) return [NSString stringWithFormat:@"%llu,%03llu", n / 1000ULL, n % 1000ULL];
    return [NSString stringWithFormat:@"%llu,%03llu,%03llu",
        n / 1000000ULL, (n / 1000ULL) % 1000ULL, n % 1000ULL];
}

static NSString *formatEngineTime(double seconds) {
    if (!isfinite(seconds) || seconds < 0.0) return @"0.0s";
    if (seconds < 60.0) return [NSString stringWithFormat:@"%.1fs", seconds];
    unsigned long long total = (unsigned long long)llround(seconds);
    unsigned long long hours = total / 3600ULL;
    unsigned long long mins = (total % 3600ULL) / 60ULL;
    unsigned long long secs = total % 60ULL;
    if (hours > 0) return [NSString stringWithFormat:@"%lluh %llum", hours, mins];
    return [NSString stringWithFormat:@"%llum %02llus", mins, secs];
}

// ---------------------------------------------------------------------------
// The process list and the details pane.

NSString *LARowValue(LAProcessEntry *e, int column) {
    switch (column) {
        case LASortByCPU: return LAPercent([e cpuCorePercent]);
        case LASortByMemory: return LABytes([e rssBytes]);
        case LASortByPID: return [e isGroup] ? @"—" : [NSString stringWithFormat:@"%d",[e pid]];
        case LASortByName: return [e name];
        case LASortByUser: return [e user];
        case LASortByThreads: return [NSString stringWithFormat:@"%ld",(long)[e threads]];
        case LASortByCPUTime: return [e formattedCPUTime];
        case LASortByIO: return [e hasIORate] ? LARate([e ioTotalBytesPerSec]) : @"—";
        default: return [e formattedPower];
    }
}

NSArray *LARowValues(LAProcessEntry *e) {
    NSString *values[LASortByPower+1];
    for (int i=0;i<=LASortByPower;i++) values[i] = LARowValue(e,i);
    return [NSArray arrayWithObjects:values count:LASortByPower+1];
}

NSString *LARowCaption(LAProcessEntry *e) {
    return [e isGroup]
        ? [NSString stringWithFormat:@"%lu processes   ·   PID %d   ·   %@",(unsigned long)[e groupMemberCount],[e pid],[e user]]
        : [NSString stringWithFormat:@"PID %d   ·   %@   ·   %@",[e pid],[e stateLabel],[e user]];
}

NSString *LARowLabel(LAProcessEntry *entry, LAProcessDisplayMode mode) {
    if ([entry isGroup]) {
        NSMutableString *label = [NSMutableString stringWithFormat:
            @"%@, %lu processes, CPU %@ of one core, memory %@, %ld threads, CPU time %@",
            [entry name],(unsigned long)[entry groupMemberCount],LAPercent([entry cpuCorePercent]),
            LABytes([entry rssBytes]),(long)[entry threads],[entry formattedCPUTime]];
        if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
            [label appendFormat:@", Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
        if ([entry hasPower] && [entry powerScore] >= 0.05)
            [label appendFormat:@", estimated power %@",[entry formattedPower]];
        return label;
    }
    NSMutableString *label = [NSMutableString stringWithFormat:
        @"%@, PID %d, %@, %@, CPU %@ of one core, memory %@, %ld threads, CPU time %@",
        [entry name],[entry pid],[entry user],[entry stateLabel],LAPercent([entry cpuCorePercent]),
        LABytes([entry rssBytes]),(long)[entry threads],[entry formattedCPUTime]];
    if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
        [label appendFormat:@", Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
    if ([entry hasPower] && [entry powerScore] >= 0.05)
        [label appendFormat:@", estimated power %@",[entry formattedPower]];
    if (mode == LAProcessListTree && [entry treeDepth] > 0)
        [label appendFormat:@", level %lu",(unsigned long)[entry treeDepth]];
    return label;
}

NSArray *LAProcessFields(LAProcessEntry *entry, LAProcessDetail *detail) {
    if (!entry) return nil;
    if ([entry isGroup]) {
        NSUInteger memberCount = [entry groupMemberCount];
        NSMutableArray *list = [NSMutableArray arrayWithObjects:
            [entry name] ?: @"",
            [NSString stringWithFormat:@"App group   ·   %lu processes", (unsigned long)memberCount],
            @"Processes", [NSString stringWithFormat:@"%lu", (unsigned long)memberCount],
            @"CPU of one core", LAPercent([entry cpuCorePercent]),
            @"CPU of all cores", LAPercent([entry cpuPercent]),
            @"CPU time", [entry formattedCPUTime] ?: @"—",
            @"Estimated power", [entry formattedPowerDetail] ?: @"—", nil];
        NSString *mix = [entry formattedPowerBreakdown];
        if ([mix length]) {
            [list addObject:@"Power mix"];
            [list addObject:mix];
        }
        if ([entry hasPower]) {
            [list addObject:@"Wakeups"];
            [list addObject:[NSString stringWithFormat:@"%.0f /s", [entry wakeupsPerSec]]];
        }
        if ([entry hasGPUActivity]) {
            [list addObject:@"GPU activity"];
            [list addObject:LAPercent([entry gpuPercent])];
        }
        [list addObjectsFromArray:[NSArray arrayWithObjects:
            @"Total memory", LABytes([entry rssBytes]),
            @"Virtual", LABytes([entry vsizeBytes]),
            @"Swap", [entry hasSwap] ? LABytes([entry swapBytes]) : @"—",
            @"Threads", [NSString stringWithFormat:@"%ld", (long)[entry threads]], nil]];
        if ([entry hasIORate]) {
            [list addObject:@"Disk I/O rate"];
            [list addObject:[NSString stringWithFormat:@"%@ / %@",
                LARate([entry ioReadBytesPerSec]), LARate([entry ioWriteBytesPerSec])]];
        }
        [list addObject:@"Lead PID"];
        [list addObject:[NSString stringWithFormat:@"%d", [entry pid]]];
        [list addObject:@"User"];
        [list addObject:[entry user] ?: @"—"];
        NSArray *pids = [entry groupMemberPIDs];
        NSString *pidList = @"—";
        if ([pids count]) {
            NSUInteger shown = MIN((NSUInteger)24, [pids count]);
            NSMutableArray *parts = [NSMutableArray arrayWithCapacity:shown + 1];
            for (NSUInteger i = 0; i < shown; i++) {
                [parts addObject:[[pids objectAtIndex:i] description]];
            }
            if ([pids count] > shown) {
                [parts addObject:[NSString stringWithFormat:@"+%lu more", (unsigned long)([pids count] - shown)]];
            }
            pidList = [parts componentsJoinedByString:@", "];
        } else if ([entry pid] > 0) {
            pidList = [NSString stringWithFormat:@"%d", [entry pid]];
        }
        [list addObject:@"Member PIDs"];
        [list addObject:pidList];
        [list addObject:@"Note"];
        [list addObject:@"Switch to Flat or Process Tree view to inspect or control an individual process."];
        return list;
    }
    NSString *io = [detail hasIOStats] ? [NSString stringWithFormat:@"%@ / %@",
        LABytes([detail ioReadBytes]),LABytes([detail ioWriteBytes])] : @"—";
    NSMutableArray *list = [NSMutableArray arrayWithObjects:
        [entry name] ?: @"",
        [NSString stringWithFormat:@"PID %d   ·   %@",[entry pid],[entry stateLabel] ?: @""],
        @"User",[entry user] ?: @"—",
        @"Parent PID",[NSString stringWithFormat:@"%d",[entry ppid]],
        @"CPU of one core",LAPercent([entry cpuCorePercent]),
        @"CPU of all cores",LAPercent([entry cpuPercent]),
        @"CPU time",[entry formattedCPUTime] ?: @"—",
        @"Estimated power",[entry formattedPowerDetail] ?: @"—",nil];
    NSString *mix = [entry formattedPowerBreakdown];
    if ([mix length]) {
        [list addObject:@"Power mix"];
        [list addObject:mix];
    }
    if ([entry hasPower]) {
        [list addObject:@"Wakeups"];
        [list addObject:[NSString stringWithFormat:@"%.0f /s", [entry wakeupsPerSec]]];
    }
    if ([entry hasGPUActivity]) {
        [list addObject:@"GPU activity"];
        [list addObject:LAPercent([entry gpuPercent])];
    }
    [list addObjectsFromArray:[NSArray arrayWithObjects:
        @"Memory",LABytes([entry rssBytes]),
        @"Virtual",LABytes([entry vsizeBytes]),
        @"Swap",[entry hasSwap] ? LABytes([entry swapBytes]) : @"—",
        @"Threads",[NSString stringWithFormat:@"%ld",(long)[entry threads]],
        @"Nice",[NSString stringWithFormat:@"%ld",(long)[entry niceValue]],
        @"Open files",detail && [detail openFDs]>=0 ? [NSString stringWithFormat:@"%ld",(long)[detail openFDs]] : @"—",
        @"Read / written",io,nil]];
    if ([entry hasIORate]) {
        [list addObject:@"Disk I/O rate"];
        [list addObject:[NSString stringWithFormat:@"%@ / %@",
            LARate([entry ioReadBytesPerSec]), LARate([entry ioWriteBytesPerSec])]];
    }
    [list addObject:@"Switches"];
    [list addObject:detail ? [NSString stringWithFormat:@"%llu / %llu",
        [detail voluntarySwitches],[detail nonVoluntarySwitches]] : @"—"];
    if (detail && [detail hasGPUStats]) {
        [list addObject:@"GPU VRAM"];
        [list addObject:LABytes([detail gpuVRAMBytes])];
        NSString *drv = [[detail gpuDriver] length] ? [detail gpuDriver] : @"GPU";
        if ([detail gpuEngineSeconds] > 0.0 && isfinite([detail gpuEngineSeconds])) {
            drv = [NSString stringWithFormat:@"%@ · GPU time %@", drv, formatEngineTime([detail gpuEngineSeconds])];
        }
        [list addObject:@"GPU driver"];
        [list addObject:drv];
    }
    [list addObject:@"Executable"];
    [list addObject:[detail exePath] ?: @"—"];
    [list addObject:@"Working directory"];
    [list addObject:[detail cwdPath] ?: @"—"];
    [list addObject:@"Command"];
    [list addObject:[entry commandLine] ?: @"—"];
    return list;
}

// Files of less than this are what programs make and delete for themselves all day.
static const unsigned long long LAHeldWorthSaying = 1024*1024;

static NSString *portText(LAPort *port) {
    NSString *what = [NSString stringWithFormat:@"%@ %d",[port datagram] ? @"UDP" : @"TCP",[port number]];
    if ([port reach] == LAReachAny) return [what stringByAppendingString:@" from any network"];
    if ([port reach] == LAReachHere) return [what stringByAppendingString:@" from this computer only"];
    return [NSString stringWithFormat:@"%@ at %@",what,[port address]];
}

NSArray *LADetailFields(LAProcessEntry *entry, LAProcessDetail *detail, LADetailFacts *facts) {
    NSArray *fields = LAProcessFields(entry,detail);
    if (!fields || !facts) return fields;
    NSMutableArray *origin = [NSMutableArray array], *more = [NSMutableArray array];
    // From the one that began it down to the parent, as a path is read.
    NSArray *above = [[[facts ancestors] reverseObjectEnumerator] allObjects];
    [origin addObject:@"Started by"];
    [origin addObject:[above count] ? [above componentsJoinedByString:@" › "] : @"The system"];
    if ([facts service]) {
        [origin addObject:@"Service"];
        [origin addObject:[facts service]];
    }
    NSArray *ports = [facts ports];
    if ([ports count]) {
        NSMutableArray *said = [NSMutableArray array];
        NSUInteger shown = MIN((NSUInteger)6,[ports count]);
        for (NSUInteger i = 0; i < shown; i++) [said addObject:portText([ports objectAtIndex:i])];
        if ([ports count] > shown)
            [said addObject:[NSString stringWithFormat:@"and %lu more",(unsigned long)([ports count]-shown)]];
        [more addObject:@"Listening on"];
        [more addObject:[said componentsJoinedByString:@", "]];
    }
    if ([facts heldBytes] >= LAHeldWorthSaying) {
        [more addObject:@"Deleted files held"];
        [more addObject:[NSString stringWithFormat:@"%@ in %lu %@, freed when it quits",LABytes([facts heldBytes]),
            (unsigned long)[facts heldFiles],[facts heldFiles] == 1 ? @"file" : @"files"]];
    }
    NSMutableArray *all = [NSMutableArray arrayWithArray:fields];
    // What it waits on and holds stands before where it is on the disk, or before the numbers of an app's
    // processes. What started it follows its parent's number, which an app's row does not have.
    NSUInteger at = [all indexOfObject:[entry isGroup] ? @"Lead PID" : @"Executable"];
    if (at == NSNotFound || at % 2) at = [all count];
    [all replaceObjectsInRange:NSMakeRange(at,0) withObjectsFromArray:more];
    NSUInteger parent = [all indexOfObject:@"Parent PID"];
    at = parent != NSNotFound && !(parent % 2) ? parent+2 : at;
    [all replaceObjectsInRange:NSMakeRange(at,0) withObjectsFromArray:origin];
    return all;
}

NSString *LACopyText(LAProcessEntry *entry) {
    NSMutableString *text = [entry isGroup]
        ? [NSMutableString stringWithFormat:@"%@ (%lu processes, Lead PID %d, User %@, CPU %@ of one core, RSS %@, Threads %ld)",
            [entry name],(unsigned long)[entry groupMemberCount],[entry pid],[entry user],
            LAPercent([entry cpuCorePercent]),LABytes([entry rssBytes]),(long)[entry threads]]
        : [NSMutableString stringWithFormat:@"%@ (PID %d, PPID %d, User %@, State %@, CPU %@ of one core, RSS %@, Threads %ld)",
            [entry name],[entry pid],[entry ppid],[entry user],[entry stateLabel],LAPercent([entry cpuCorePercent]),
            LABytes([entry rssBytes]),(long)[entry threads]];
    if ([entry hasIORate] && [entry ioTotalBytesPerSec] > 0)
        [text appendFormat:@" · Disk I/O %@",LARate([entry ioTotalBytesPerSec])];
    if ([entry hasPower] && [entry powerScore] >= 0.05)
        [text appendFormat:@" · Estimated power %@",[entry formattedPowerDetail]];
    [text appendFormat:@" · %@",[entry commandLine]];
    return text;
}

// ---------------------------------------------------------------------------
// Services.

NSArray *LAServiceValues(LAServiceEntry *e) {
    NSString *values[] = {[e unit],[e scope],[e stateSummary],
        [e processCount] > 0 ? LAPercent([e cpuCorePercent]) : @"—",
        [e rssBytes] > 0 ? LABytes([e rssBytes]) : @"—",
        [e descriptionText] ?: @""};
    return [NSArray arrayWithObjects:values count:sizeof(values)/sizeof(*values)];
}

NSString *LAServiceCaption(LAServiceEntry *e) {
    return [NSString stringWithFormat:@"%@   ·   %@%@%@",
        [e scope], [e stateSummary],
        [[e descriptionText] length] ? @"   ·   " : @"",
        [[e descriptionText] length] ? [e descriptionText] : @""];
}

NSString *LAServiceLabel(LAServiceEntry *e) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@, %@, %@",[e unit],[e scope],[e stateSummary]];
    if ([e processCount] > 0)
        [s appendFormat:@", CPU %@ of one core, memory %@",LAPercent([e cpuCorePercent]),LABytes([e rssBytes])];
    if ([[e descriptionText] length])
        [s appendFormat:@", %@",[e descriptionText]];
    return s;
}

NSArray *LAServicesShown(NSArray *services, int scope, NSString *query) {
    NSString *q = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *filtered = [NSMutableArray array];
    for (LAServiceEntry *e in services) {
        if (scope == ServiceScopeRunning && ![e isRunning]) continue;
        if (scope == ServiceScopeUser && ![[e scope] isEqualToString:@"User"]) continue;
        if (scope == ServiceScopeFailed && ![e isFailed]) continue;
        if ([q length]) {
            BOOL hit = ([[e unit] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e scope] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e stateSummary] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) ||
                ([[e descriptionText] rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound);
            if (!hit) continue;
        }
        [filtered addObject:e];
    }
    return filtered;
}

// ---------------------------------------------------------------------------
// The footer.

NSString *LAProcessStatus(LAProcSampler *sample, NSUInteger shown, double interval, BOOL compact) {
    if (compact) return [NSString stringWithFormat:@"%lu of %lu processes   ·   %lu threads",
        (unsigned long)shown,(unsigned long)[sample totalProcesses],(unsigned long)[sample totalThreads]];
    return [NSString stringWithFormat:@"%lu of %lu processes   ·   %lu threads   ·   Uptime %@   ·   Every %g s",
        (unsigned long)shown,(unsigned long)[sample totalProcesses],(unsigned long)[sample totalThreads],
        [LAProcSampler formatUptime:[sample uptimeSeconds]],interval];
}

NSString *LAHistoryStatus(LAProcSampler *sample, double interval) {
    return [NSString stringWithFormat:@"Last %lu sample%@   ·   Every %g s",
        (unsigned long)[sample historyCount],[sample historyCount] == 1 ? @"" : @"s",interval];
}

NSString *LAServiceStatus(NSArray *services, NSUInteger shown, BOOL loaded) {
    if (!loaded) return @"Loading services…";
    if (![services count]) return @"No services found";
    NSUInteger running = 0;
    for (LAServiceEntry *e in services) if ([e isRunning]) running++;
    return [NSString stringWithFormat:@"%lu of %lu services   ·   %lu running",
        (unsigned long)shown,(unsigned long)[services count],(unsigned long)running];
}

NSString *LAServiceRead(NSDate *when) {
    return [@"Read " stringByAppendingString:LMFormatTime(when,[NSTimeZone localTimeZone],YES)];
}

NSString *LARecorderText(NSUInteger count, NSUInteger index, double offsetSeconds) {
    if (!count) return @"";
    if (index + 1 >= count) return [NSString stringWithFormat:@"Latest · %lu/%lu", (unsigned long)count, (unsigned long)count];
    return [NSString stringWithFormat:@"-%.0fs · %lu/%lu", MAX(0.0, offsetSeconds), (unsigned long)(index + 1), (unsigned long)count];
}

// ---------------------------------------------------------------------------
// Overview and Resources.

NSString *LAMeasured(LAProcSampler *sample, double percent) {
    return [sample historyCount] ? LAPercent(percent) : @"—";
}

NSString *LACompactSummary(LAProcSampler *sample) {
    return [NSString stringWithFormat:@"CPU %@   ·   Memory %@",
        LAMeasured(sample,[sample cpuTotalPercent]),LAPercent([sample memUsedPercent])];
}

static NSString *alertSuffix(LASensorAlert alert) {
    if (alert == LASensorCritical) return @" · Hot";
    if (alert == LASensorWarm) return @" · Warm";
    return @"";
}

static LASensorAlert categoryMaxAlert(NSArray *temps, LASensorCategory cat, double fallbackCelsius) {
    LASensorAlert best = LASensorNormal;
    BOOL matched = NO;
    for (LATempSensor *t in temps) {
        if ([t category] == cat && ![t suspended] && isfinite([t celsius])) {
            matched = YES;
            if ([t alertLevel] > best) best = [t alertLevel];
        }
    }
    if (!matched && isfinite(fallbackCelsius)) {
        if (fallbackCelsius >= 95.0) return LASensorCritical;
        if (fallbackCelsius >= 80.0) return LASensorWarm;
    }
    return best;
}

// What the one figure for watts is. A battery's is what goes into it while it charges, and only a battery that
// says it is charging is said to be. A battery that says nothing of itself still measures something.
static NSString *wattsName(LAPowerStatus *power, NSString *otherwise) {
    double battery = [power batteryPowerWatts];
    if (![power hasBattery] || !isfinite(battery) || battery <= 0) return otherwise;
    if (![[power batteryStatus] length]) return @"Battery power";
    return [[power batteryStatus] caseInsensitiveCompare:@"Charging"] == NSOrderedSame ? @"Charging at" : otherwise;
}

static NSDictionary *segment(NSString *text, LASensorAlert level, BOOL dot) {
    return [NSDictionary dictionaryWithObjectsAndKeys:text,@"text",
        [NSNumber numberWithInt:level],@"level",[NSNumber numberWithBool:dot],@"dot",nil];
}

// Two rates as one. Unknown when neither is known yet, which is not zero.
static double bothRates(double one, double two) {
    if (!isfinite(one) && !isfinite(two)) return NAN;
    return (isfinite(one) ? MAX(0.0, one) : 0.0) + (isfinite(two) ? MAX(0.0, two) : 0.0);
}

// Why a part of the system shows nothing: this snapshot left it out, or the computer does not say.
NSString *LAMissing(LAProcSampler *sample, LANeeds part, NSString *what) {
    return !sample || [sample needs] & part ? [what stringByAppendingString:@" unavailable"]
        : [what stringByAppendingString:@" not read in this snapshot"];
}

NSArray *LAOverviewSegments(LAProcSampler *sample, BOOL fahrenheit) {
    LASystemTelemetry *tel = [sample telemetry];
    if (!tel) return nil;
    NSMutableArray *segs = [NSMutableArray array];
    NSArray *temps = [tel temperatures];
    double cpuT = [tel headlineCPUTempCelsius];
    if (isfinite(cpuT)) {
        LASensorAlert alert = categoryMaxAlert(temps, LASensorCPU, cpuT);
        [segs addObject:segment([NSString stringWithFormat:@"CPU %@%@",
            LATemp(cpuT, fahrenheit), alertSuffix(alert)], alert, alert != LASensorNormal)];
    }
    double gpuT = [tel headlineGPUTempCelsius];
    if (isfinite(gpuT)) {
        LASensorAlert alert = categoryMaxAlert(temps, LASensorGPU, gpuT);
        [segs addObject:segment([NSString stringWithFormat:@"GPU %@%@",
            LATemp(gpuT, fahrenheit), alertSuffix(alert)], alert, alert != LASensorNormal)];
    }
    NSMutableArray *fanRPMs = [NSMutableArray array];
    for (LAFanSensor *f in [tel fans]) {
        if (![f suspended] && isfinite([f rpm])) {
            [fanRPMs addObject:[NSString stringWithFormat:@"%llu",
                (unsigned long long)llround(MAX(0.0, [f rpm]))]];
            if ([fanRPMs count] == 2) break;
        }
    }
    if ([fanRPMs count]) {
        [segs addObject:segment([fanRPMs count] == 1
            ? [NSString stringWithFormat:@"Fan %@ RPM", [fanRPMs objectAtIndex:0]]
            : [NSString stringWithFormat:@"Fans %@ / %@ RPM",
                [fanRPMs objectAtIndex:0], [fanRPMs objectAtIndex:1]], LASensorNormal, NO)];
    }
    LAPowerStatus *power = [tel power];
    if ([power available]) {
        double watts = [power headlinePowerWatts];
        BOOL onBatt = [power hasBattery] && ![power onAC] && isfinite([power batteryPercent]);
        NSString *t = nil;
        if (onBatt && isfinite(watts)) {
            t = [NSString stringWithFormat:@"Battery %.0f%% · %@",
                MIN(100.0, MAX(0.0, [power batteryPercent])), [LAPowerStatus formatWatts:watts]];
        } else if (isfinite(watts)) {
            t = [NSString stringWithFormat:@"%@ %@", wattsName(power,@"Power"), [LAPowerStatus formatWatts:watts]];
        } else if (onBatt) {
            t = [NSString stringWithFormat:@"Battery %.0f%%",
                MIN(100.0, MAX(0.0, [power batteryPercent]))];
        }
        if (t) {
            BOOL lowBatt = onBatt && [power batteryPercent] <= 20.0;
            [segs addObject:segment(lowBatt ? [t stringByAppendingString:@" · Low"] : t,
                lowBatt ? LASensorWarm : LASensorNormal, lowBatt)];
        }
    }
    LADiskStats *disk = [tel disk];
    if ([disk available]) {
        double total = bothRates([disk readBytesPerSec], [disk writeBytesPerSec]);
        [segs addObject:segment([NSString stringWithFormat:@"Disk %@", LARate(total)], LASensorNormal, NO)];
    }
    LANetworkStats *net = [tel network];
    if ([net available]) {
        double total = bothRates([net rxBytesPerSec], [net txBytesPerSec]);
        [segs addObject:segment([NSString stringWithFormat:@"Net %@", LARate(total)], LASensorNormal, NO)];
    }
    return [segs count] ? segs : nil;
}

NSString *LAGPUTitle(LAGPU *gpu) {
    return [[gpu model] length] ? [NSString stringWithFormat:@"%@ · %@",[gpu name],[gpu model]] : [gpu name];
}

static NSString *vramReading(LAGPU *gpu) {
    return [NSString stringWithFormat:@"%@ of %@",LABytes([gpu vramUsed]),LABytes([gpu vramTotal])];
}

NSString *LAGPULine(LAGPU *gpu, BOOL fahrenheit) {
    if (!gpu || [gpu suspended]) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    if (isfinite([gpu tempEdgeCelsius]))
        [parts addObject:[NSString stringWithFormat:@"Edge %@", LATemp([gpu tempEdgeCelsius], fahrenheit)]];
    if (isfinite([gpu tempHotspotCelsius]))
        [parts addObject:[NSString stringWithFormat:@"Hotspot %@", LATemp([gpu tempHotspotCelsius], fahrenheit)]];
    if (isfinite([gpu tempMemCelsius]))
        [parts addObject:[NSString stringWithFormat:@"VRAM %@", LATemp([gpu tempMemCelsius], fahrenheit)]];
    if (isfinite([gpu powerWatts]))
        [parts addObject:[LAPowerStatus formatWatts:[gpu powerWatts]]];
    if (isfinite([gpu fanRPM]))
        [parts addObject:[NSString stringWithFormat:@"%llu RPM", (unsigned long long)llround(MAX(0.0, [gpu fanRPM]))]];
    if (isfinite([gpu coreClockMHz]))
        [parts addObject:[LAPowerStatus formatFrequencyMHz:[gpu coreClockMHz]]];
    else if (isfinite([gpu memClockMHz]))
        [parts addObject:[LAPowerStatus formatFrequencyMHz:[gpu memClockMHz]]];
    return [parts count] ? [parts componentsJoinedByString:@"   ·   "] : nil;
}

NSString *LAGPUReading(LAGPU *gpu, BOOL memory) {
    double value = memory ? [gpu vramPercent] : [gpu utilization];
    return isfinite(value) ? LAPercent(value) : @"—";
}

NSString *LAGPUCaption(LAGPU *gpu, BOOL memory, NSUInteger samples) {
    double value = memory ? [gpu vramPercent] : [gpu utilization];
    LMChartRange range = LMChartMeasure(memory ? [gpu historyVRAM] : [gpu historyUtilization],samples);
    if (memory && isfinite(value)) return vramReading(gpu);
    if (!memory && range.count) return [NSString stringWithFormat:@"Mean %@   ·   Peak %@",
        LAPercent(range.mean),LAPercent(range.maximum)];
    if (!isfinite(value)) return [gpu suspended] ? @"Suspended" : @"Unavailable";
    return nil;
}

// A count of the processes, when the reading took them.
static NSString *countOf(LAProcSampler *s, NSUInteger count) {
    return [s needs] & LANeedProcesses ? [NSString stringWithFormat:@"%lu",(unsigned long)count] : @"—";
}

NSArray *LABreakdown(LAProcSampler *s) {
    return [NSArray arrayWithObjects:
        @"Memory used",LABytes([s memUsedBytes]), @"Available",LABytes([s memAvailableBytes]),
        @"Page cache",LABytes([s memCachedBytes]), @"Buffers",LABytes([s memBuffersBytes]),
        @"Reclaimable",LABytes([s memReclaimableBytes]), @"Shared",LABytes([s memSharedBytes]),
        @"Swap used",LABytes([s swapUsedBytes]), @"Swap total",LABytes([s swapTotalBytes]),
        @"Processes",countOf(s,[s totalProcesses]),
        @"Running",countOf(s,[s runningProcesses]),
        @"Sleeping",countOf(s,[s sleepingProcesses]),
        @"Threads",countOf(s,[s totalThreads]),
        @"Load · 1 min",[NSString stringWithFormat:@"%.2f",[s load1]],
        @"5 min",[NSString stringWithFormat:@"%.2f",[s load5]],
        @"15 min",[NSString stringWithFormat:@"%.2f",[s load15]],
        @"Uptime",[LAProcSampler formatUptime:[s uptimeSeconds]],nil];
}

NSString *LAStatsLabel(LAProcSampler *sample, BOOL fahrenheit, BOOL expanded) {
    if (!sample) return @"Reading system activity…";
    NSUInteger count = [sample historyCount];
    LMChartRange cpu = LMChartMeasure([sample historyCpuTotal],count);
    LMChartRange ram = LMChartMeasure([sample historyMemPercent],count);
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"Memory %@ of %@, swap %@ of %@. ",LABytes([sample memUsedBytes]),LABytes([sample memTotalBytes]),
        LABytes([sample swapUsedBytes]),LABytes([sample swapTotalBytes])];
    if (count) [text appendFormat:@"%@ CPU, user %@, system %@, I/O wait %@, idle %@. "
        @"Last %lu reading%@, CPU mean %@, peak %@, memory mean %@, peak %@.",
        LAPercent([sample cpuTotalPercent]),LAPercent([sample cpuUserPercent]),LAPercent([sample cpuSystemPercent]),
        LAPercent([sample cpuIOWaitPercent]),LAPercent([sample cpuIdlePercent]),(unsigned long)count,count == 1 ? @"" : @"s",
        LAPercent(cpu.mean),LAPercent(cpu.maximum),LAPercent(ram.mean),LAPercent(ram.maximum)];
    LASystemTelemetry *tel = [sample telemetry];
    if (!expanded) {
        NSArray *segs = LAOverviewSegments(sample,fahrenheit);
        if ([segs count]) {
            NSMutableArray *labels = [NSMutableArray arrayWithCapacity:[segs count]];
            for (NSDictionary *seg in segs) [labels addObject:[seg objectForKey:@"text"]];
            [text appendFormat:@" %@.", [labels componentsJoinedByString:@", "]];
        }
        return text;
    }
    if (![[sample gpus] count]) [text appendFormat:@" %@.",LAMissing(sample,LANeedGraphics,@"GPU metrics")];
    for (LAGPU *gpu in [sample gpus]) {
        [text appendFormat:@" %@.",LAGPUTitle(gpu)];
        if ([gpu suspended]) [text appendString:@" Suspended."];
        else [text appendFormat:@" Utilization %@, VRAM %@.",
            isfinite([gpu utilization]) ? LAPercent([gpu utilization]) : @"unavailable",
            isfinite([gpu vramPercent]) ? vramReading(gpu) : @"unavailable"];
        LMChartRange usage = LMChartMeasure([gpu historyUtilization],count);
        if (usage.count) [text appendFormat:@" Mean %@, peak %@.",LAPercent(usage.mean),LAPercent(usage.maximum)];
        NSString *hw = LAGPULine(gpu, fahrenheit);
        if ([hw length]) [text appendFormat:@" %@.", hw];
    }
    NSArray *temps = [tel temperatures];
    if (![temps count]) {
        [text appendFormat:@" %@.",LAMissing(sample,LANeedTemperatures,@"Thermal sensors")];
    } else {
        NSMutableArray *parts = [NSMutableArray arrayWithCapacity:[temps count]];
        for (LATempSensor *t in temps) {
            if ([t suspended]) [parts addObject:[NSString stringWithFormat:@"%@ suspended", [t label]]];
            else if (isfinite([t celsius]))
                [parts addObject:[NSString stringWithFormat:@"%@ %@%@",
                    [t label], LATemp([t celsius], fahrenheit), alertSuffix([t alertLevel])]];
        }
        if ([parts count]) [text appendFormat:@" Temperatures: %@.", [parts componentsJoinedByString:@", "]];
    }
    NSArray *fans = [tel fans];
    if ([fans count]) {
        NSMutableArray *parts = [NSMutableArray arrayWithCapacity:[fans count]];
        for (LAFanSensor *f in fans) {
            if ([f suspended]) [parts addObject:[NSString stringWithFormat:@"%@ suspended", [f label]]];
            else if (isfinite([f rpm])) {
                unsigned long long r = (unsigned long long)llround(MAX(0.0, [f rpm]));
                if (isfinite([f pwmPercent]))
                    [parts addObject:[NSString stringWithFormat:@"%@ %llu RPM (set to %.0f%%)",
                        [f label], r, MIN(100.0, MAX(0.0, [f pwmPercent]))]];
                else
                    [parts addObject:[NSString stringWithFormat:@"%@ %llu RPM", [f label], r]];
            }
        }
        if ([parts count]) [text appendFormat:@" Fans: %@.", [parts componentsJoinedByString:@", "]];
    }
    LADiskStats *disk = [tel disk];
    if ([disk available]) {
        [text appendFormat:@" Disk I/O read %@, write %@",
            LARate([disk readBytesPerSec]), LARate([disk writeBytesPerSec])];
        if (isfinite([disk busyPercent]))
            [text appendFormat:@", busy %.0f%%", MIN(100.0, MAX(0.0, [disk busyPercent]))];
        [text appendString:@"."];
    }
    LANetworkStats *net = [tel network];
    if ([net available]) {
        [text appendFormat:@" Network receive %@, transmit %@.",
            LARate([net rxBytesPerSec]), LARate([net txBytesPerSec])];
    }
    LAPowerStatus *power = [tel power];
    if ([power available]) {
        NSMutableArray *parts = [NSMutableArray array];
        if ([power hasBattery] && isfinite([power batteryPercent])) {
            NSString *b = [NSString stringWithFormat:@"Battery %.0f%%",
                MIN(100.0, MAX(0.0, [power batteryPercent]))];
            if ([[power batteryStatus] length]) b = [b stringByAppendingFormat:@" %@", [power batteryStatus]];
            [parts addObject:b];
        } else {
            [parts addObject:[power onAC] ? @"AC Power" : @"Battery"];
        }
        if (isfinite([power headlinePowerWatts]))
            [parts addObject:[LAPowerStatus formatWatts:[power headlinePowerWatts]]];
        if (isfinite([power cpuFreqAvgMHz]))
            [parts addObject:[NSString stringWithFormat:@"CPU clock %@",
                [LAPowerStatus formatFrequencyMHz:[power cpuFreqAvgMHz]]]];
        if ([[power cpuGovernor] length]) [parts addObject:[power cpuGovernor]];
        if ([[power powerProfile] length]) [parts addObject:[power powerProfile]];
        if ([power hasThrottleInfo])
            [parts addObject:[NSString stringWithFormat:@"%llu thermal throttles", [power thermalThrottleCount]]];
        if ([parts count]) [text appendFormat:@" Power: %@.", [parts componentsJoinedByString:@", "]];
    }
    LAPressureStats *psi = [tel pressure];
    if ([psi available]) {
        [text appendFormat:@" Pressure %@: CPU %@, memory %@, I/O %@.",
            [psi summaryLabel] ?: @"Normal",
            isfinite([psi cpuSome10]) ? LAPercent([psi cpuSome10]) : @"unavailable",
            isfinite([psi memSome10]) ? LAPercent([psi memSome10]) : @"unavailable",
            isfinite([psi ioSome10]) ? LAPercent([psi ioSome10]) : @"unavailable"];
    }
    [text appendFormat:@" %@. %@. %@.",[sample cpuModel],[sample hostname],[sample kernelRelease]];
    for (NSUInteger i=0; i<[sample coreCount]; i++)
        [text appendFormat:@" CPU %lu %@.",(unsigned long)i,LAPercent([sample corePercentAtIndex:i])];
    [text appendFormat:@" %@",[LABreakdown(sample) componentsJoinedByString:@" "]];
    return text;
}

double LAHistoryCeiling(LAProcSampler *sample, BOOL memory) {
    LMChartRange range = LMChartMeasure(memory ? [sample historyMemPercent] : [sample historyCpuTotal],
        [sample historyCount]);
    return memory || range.maximum > 50 ? 100 : range.maximum > 25 ? 50 : 25;
}

NSDictionary *LAHistoryTexts(LAProcSampler *s, BOOL memory, BOOL narrow) {
    NSUInteger n = [s historyCount];
    LMChartRange range = LMChartMeasure(memory ? [s historyMemPercent] : [s historyCpuTotal],n);
    NSString *reading = memory ? [NSString stringWithFormat:@"%@ of %@",LABytes([s memUsedBytes]),LABytes([s memTotalBytes])] :
        [NSString stringWithFormat:@"Peak %@",LAPercent(range.maximum)];
    if (narrow && memory) reading = LAPercent([s memUsedPercent]);
    NSString *caption = n ? [NSString stringWithFormat:@"%lu sample%@",(unsigned long)n,n==1 ? @"" : @"s"] : @"Measuring…";
    NSString *last = [NSString stringWithFormat:@"Mean %@",LAPercent(range.mean)];
    if (memory) {
        caption = [NSString stringWithFormat:@"%@ used",LAPercent([s memUsedPercent])];
        last = [s swapTotalBytes] ? [NSString stringWithFormat:@"Swap %@",LAPercent([s swapUsedPercent])] : @"No swap";
    }
    NSMutableDictionary *texts = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        memory ? @"Memory" : @"CPU history",@"title",caption,@"caption",nil];
    if (memory || n) {
        [texts setObject:reading forKey:@"reading"];
        [texts setObject:last forKey:@"last"];
    }
    return texts;
}

NSString *LAThermalReading(LAProcSampler *sample, BOOL fahrenheit) {
    LASystemTelemetry *tel = [sample telemetry];
    double headCPU = tel ? [tel headlineCPUTempCelsius] : NAN;
    double headGPU = tel ? [tel headlineGPUTempCelsius] : NAN;
    NSMutableArray *parts = [NSMutableArray array];
    if (isfinite(headCPU))
        [parts addObject:[NSString stringWithFormat:@"CPU %@", LATemp(headCPU, fahrenheit)]];
    if (isfinite(headGPU))
        [parts addObject:[NSString stringWithFormat:@"GPU %@", LATemp(headGPU, fahrenheit)]];
    return [parts count] ? [parts componentsJoinedByString:@" · "] : @"—";
}

static double tempChartCeilingC(double maxC) {
    if (!isfinite(maxC) || maxC <= 75.0) return 80.0;
    if (maxC <= 95.0) return 100.0;
    if (maxC <= 115.0) return 120.0;
    return ceil(maxC / 20.0) * 20.0;
}

double LAThermalCeiling(LAProcSampler *sample) {
    LASystemTelemetry *tel = [sample telemetry];
    NSUInteger n = [sample historyCount];
    double headCPU = tel ? [tel headlineCPUTempCelsius] : NAN;
    double headGPU = tel ? [tel headlineGPUTempCelsius] : NAN;
    LMChartRange cpuRange = LMChartMeasure(tel ? [tel historyCPUTemp] : NULL, n);
    LMChartRange gpuRange = LMChartMeasure(tel ? [tel historyGPUTemp] : NULL, n);
    double maxObs = NAN;
    if (cpuRange.count) maxObs = cpuRange.maximum;
    if (gpuRange.count && (!isfinite(maxObs) || gpuRange.maximum > maxObs)) maxObs = gpuRange.maximum;
    if (isfinite(headCPU) && (!isfinite(maxObs) || headCPU > maxObs)) maxObs = headCPU;
    if (isfinite(headGPU) && (!isfinite(maxObs) || headGPU > maxObs)) maxObs = headGPU;
    return tempChartCeilingC(maxObs);
}

NSString *LAThermalTop(double ceilingCelsius, BOOL fahrenheit) {
    return [NSString stringWithFormat:@"%.0f°%@",
        [LATempSensor displayValue:ceilingCelsius fahrenheit:fahrenheit], fahrenheit ? @"F" : @"C"];
}

NSString *LAThermalCaption(LAProcSampler *sample, BOOL fahrenheit) {
    LASystemTelemetry *tel = [sample telemetry];
    NSUInteger n = [sample historyCount];
    LMChartRange cpuRange = LMChartMeasure(tel ? [tel historyCPUTemp] : NULL, n);
    LMChartRange gpuRange = LMChartMeasure(tel ? [tel historyGPUTemp] : NULL, n);
    LMChartRange range = cpuRange.count ? cpuRange : gpuRange;
    if (!range.count) return @"Measuring…";
    return [NSString stringWithFormat:@"Mean %@   ·   Peak %@",
        LATemp(range.mean, fahrenheit), LATemp(range.maximum, fahrenheit)];
}

NSString *LATempValue(LATempSensor *t, BOOL fahrenheit) {
    if ([t suspended]) return @"Suspended";
    if (!isfinite([t celsius])) return @"—";
    return [LATemp([t celsius], fahrenheit) stringByAppendingString:alertSuffix([t alertLevel])];
}

NSString *LAFanValue(LAFanSensor *f) {
    if ([f suspended]) return @"Suspended";
    if (!isfinite([f rpm])) return @"—";
    unsigned long long r = (unsigned long long)llround(MAX(0.0, [f rpm]));
    NSString *val = r == 0 ? @"0 RPM · Idle"
        : [NSString stringWithFormat:@"%@ RPM", formatGroupedInt(r)];
    if (isfinite([f pwmPercent]))
        val = [val stringByAppendingFormat:@" · Set to %.0f%%", MIN(100.0, MAX(0.0, [f pwmPercent]))];
    return val;
}

static double niceRateCeiling(double maxBps, double minCeiling) {
    static const double steps[] = {
        256.0 * 1024.0,
        1024.0 * 1024.0,
        10.0 * 1024.0 * 1024.0,
        50.0 * 1024.0 * 1024.0,
        100.0 * 1024.0 * 1024.0,
        500.0 * 1024.0 * 1024.0,
        1024.0 * 1024.0 * 1024.0,
        4.0 * 1024.0 * 1024.0 * 1024.0
    };
    double target = isfinite(maxBps) && maxBps > minCeiling ? maxBps : minCeiling;
    NSUInteger count = sizeof(steps) / sizeof(steps[0]);
    for (NSUInteger i = 0; i < count; i++) {
        if (steps[i] >= minCeiling && steps[i] >= target) return steps[i];
    }
    double ceiling = steps[count - 1];
    while (ceiling < target && ceiling < 1e15) ceiling *= 2.0;
    return ceiling;
}

// The top of a chart of two rates: their histories and what they are now.
static double rateCeiling(const double *one, const double *two, NSUInteger n,
                          double now1, double now2, double least) {
    LMChartRange a = LMChartMeasure(one, n), b = LMChartMeasure(two, n);
    double maxBps = 0.0;
    if (a.count && a.maximum > maxBps) maxBps = a.maximum;
    if (b.count && b.maximum > maxBps) maxBps = b.maximum;
    if (isfinite(now1) && now1 > maxBps) maxBps = now1;
    if (isfinite(now2) && now2 > maxBps) maxBps = now2;
    return niceRateCeiling(maxBps, least);
}

NSString *LADiskReading(LADiskStats *disk) {
    return [NSString stringWithFormat:@"R %@ · W %@",
        LARate([disk readBytesPerSec]), LARate([disk writeBytesPerSec])];
}

double LADiskCeiling(LAProcSampler *sample) {
    LADiskStats *disk = [[sample telemetry] disk];
    return rateCeiling([disk historyReadBytesPerSec], [disk historyWriteBytesPerSec], [sample historyCount],
        [disk readBytesPerSec], [disk writeBytesPerSec], 1024.0 * 1024.0);
}

NSString *LADiskCaption(LADiskStats *disk) {
    LADiskDevice *topDev = nil;
    double bestRate = -1.0;
    for (LADiskDevice *d in [disk devices]) {
        double r = (isfinite([d readBytesPerSec]) ? [d readBytesPerSec] : 0.0) +
                   (isfinite([d writeBytesPerSec]) ? [d writeBytesPerSec] : 0.0);
        if (r > bestRate) { bestRate = r; topDev = d; }
    }
    NSMutableArray *capParts = [NSMutableArray array];
    if (isfinite([disk busyPercent]))
        [capParts addObject:[NSString stringWithFormat:@"Busy %.0f%%", MIN(100.0, MAX(0.0, [disk busyPercent]))]];
    if (topDev && [[topDev name] length]) [capParts addObject:[topDev name]];
    [capParts addObject:[NSString stringWithFormat:@"Total R %@ / W %@",
        LABytes([disk totalReadBytes]), LABytes([disk totalWriteBytes])]];
    return [capParts componentsJoinedByString:@" · "];
}

NSString *LANetworkReading(LANetworkStats *net) {
    return [NSString stringWithFormat:@"↓ %@ · ↑ %@",
        LARate([net rxBytesPerSec]), LARate([net txBytesPerSec])];
}

double LANetworkCeiling(LAProcSampler *sample) {
    LANetworkStats *net = [[sample telemetry] network];
    return rateCeiling([net historyRxBytesPerSec], [net historyTxBytesPerSec], [sample historyCount],
        [net rxBytesPerSec], [net txBytesPerSec], 256.0 * 1024.0);
}

NSString *LANetworkCaption(LANetworkStats *net) {
    NSMutableArray *ifNames = [NSMutableArray array];
    for (LANetInterface *iface in [net interfaces]) {
        double r = (isfinite([iface rxBytesPerSec]) ? [iface rxBytesPerSec] : 0.0) +
                   (isfinite([iface txBytesPerSec]) ? [iface txBytesPerSec] : 0.0);
        if (r > 0.0 && [[iface name] length]) {
            [ifNames addObject:[iface name]];
            if ([ifNames count] == 2) break;
        }
    }
    if (![ifNames count]) {
        for (LANetInterface *iface in [net interfaces]) {
            if ([[iface name] length]) {
                [ifNames addObject:[iface name]];
                if ([ifNames count] == 2) break;
            }
        }
    }
    NSString *totals = [NSString stringWithFormat:@"↓ %@ / ↑ %@",
        LABytes([net totalRxBytes]), LABytes([net totalTxBytes])];
    return [ifNames count]
        ? [NSString stringWithFormat:@"%@ · %@", [ifNames componentsJoinedByString:@", "], totals]
        : totals;
}

static NSDictionary *row(NSString *key, NSString *value, LASensorAlert level, BOOL dot) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key,@"k",value,@"v",
        [NSNumber numberWithInt:level],@"level",[NSNumber numberWithBool:dot],@"dot",nil];
}

NSArray *LAPowerRows(LAProcSampler *sample, BOOL fahrenheit) {
    LAPowerStatus *power = [[sample telemetry] power];
    NSMutableArray *rows = [NSMutableArray array];
    if ([power hasBattery]) {
        NSMutableArray *bp = [NSMutableArray array];
        if (isfinite([power batteryPercent]))
            [bp addObject:[NSString stringWithFormat:@"%.0f%% charged",
                MIN(100.0, MAX(0.0, [power batteryPercent]))]];
        if ([[power batteryStatus] length]) [bp addObject:[power batteryStatus]];
        if (isfinite([power timeRemainingSeconds]) && [power timeRemainingSeconds] > 0.0)
            [bp addObject:[NSString stringWithFormat:@"%@ %@",[LAPowerStatus formatDuration:[power timeRemainingSeconds]],
                [[power timeRemainingUntil] isEqual:@"full"] ? @"to full" : @"left"]];
        NSString *bVal = [bp count] ? [bp componentsJoinedByString:@" · "] : ([power onAC] ? @"AC Power" : @"Battery");
        BOOL low = ![power onAC] && isfinite([power batteryPercent]) && [power batteryPercent] <= 20.0;
        [rows addObject:row(@"Battery", bVal, low ? LASensorWarm : LASensorNormal, low)];
    } else {
        [rows addObject:row(@"Power source", [power onAC] ? @"AC Power" : @"Battery", LASensorNormal, NO)];
    }
    if (isfinite([power headlinePowerWatts])) {
        [rows addObject:row(wattsName(power,@"Power draw"),
            [LAPowerStatus formatWatts:[power headlinePowerWatts]], LASensorNormal, NO)];
    }
    if (isfinite([power batteryTempCelsius])) {
        [rows addObject:row(@"Battery temp", LATemp([power batteryTempCelsius], fahrenheit), LASensorNormal, NO)];
    }
    if (isfinite([power cpuFreqAvgMHz])) {
        NSString *freq = [LAPowerStatus formatFrequencyMHz:[power cpuFreqAvgMHz]];
        if (isfinite([power cpuFreqMinMHz]) && isfinite([power cpuFreqMaxMHz])) {
            freq = [NSString stringWithFormat:@"%@ (%@–%@)", freq,
                [LAPowerStatus formatFrequencyMHz:[power cpuFreqMinMHz]],
                [LAPowerStatus formatFrequencyMHz:[power cpuFreqMaxMHz]]];
        }
        [rows addObject:row(@"CPU clock", freq, LASensorNormal, NO)];
    }
    if ([[power cpuGovernor] length] || [[power powerProfile] length]) {
        NSMutableArray *gp = [NSMutableArray array];
        if ([[power cpuGovernor] length]) [gp addObject:[power cpuGovernor]];
        if ([[power powerProfile] length]) [gp addObject:[power powerProfile]];
        NSString *key = ([gp count] == 2) ? @"Governor / Profile"
            : ([[power cpuGovernor] length] ? @"Governor" : @"Power profile");
        [rows addObject:row(key, [gp componentsJoinedByString:@" · "], LASensorNormal, NO)];
    }
    if ([power hasThrottleInfo]) {
        unsigned long long count = [power thermalThrottleCount];
        // The kernel counts from the last start and never goes back, so a
        // number says that it happened, not that it is happening.
        NSString *val = count ? [NSString stringWithFormat:@"%@ since startup", formatGroupedInt(count)] : @"None";
        [rows addObject:row(@"Slowed by heat", val, LASensorNormal, NO)];
    }
    return rows;
}

NSArray *LAPressureRows(LAProcSampler *sample, BOOL wide) {
    LAPressureStats *psi = [[sample telemetry] pressure];
    NSString *labels[3] = {@"CPU pressure", @"Memory pressure", @"I/O pressure"};
    double some10[3] = {[psi cpuSome10], [psi memSome10], [psi ioSome10]};
    double detailVal[3] = {[psi cpuSome60], [psi memFull10], [psi ioFull10]};
    NSString *detailTag[3] = {@"60s", @"full", @"full"};
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:3];
    for (int i = 0; i < 3; i++) {
        double v = some10[i];
        NSString *value = @"—";
        if (isfinite(v)) {
            NSString *lvl = [LAPressureStats levelLabelForPercent:v] ?: @"Normal";
            BOOL showDetail = isfinite(detailVal[i]) && (i == 0 || detailVal[i] > 0.05) && wide;
            value = showDetail
                ? [NSString stringWithFormat:@"%@ (%@ %@) · %@",
                    LAPercent(v), detailTag[i], LAPercent(detailVal[i]), lvl]
                : [NSString stringWithFormat:@"%@ · %@", LAPercent(v), lvl];
        }
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:labels[i],@"k",value,@"v",nil]];
    }
    return rows;
}

NSString *LAHostLine(LAProcSampler *sample) {
    return [NSString stringWithFormat:@"%@   ·   %@",[sample hostname],[sample kernelRelease]];
}

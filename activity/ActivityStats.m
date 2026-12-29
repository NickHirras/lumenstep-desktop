// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenLayout.h"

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

static void drawRule(CGFloat x, CGFloat y, CGFloat w, unsigned color) {
    if (w > 0) LAFill(NSMakeRect(x, round(y), w, LMStrokeRule), color);
}

static void drawProgressBar(NSRect bar, double fraction, unsigned trackColor, unsigned fillColor) {
    if (NSWidth(bar) <= 0 || NSHeight(bar) <= 0) return;
    CGFloat rad = NSHeight(bar) * 0.5;
    [LMRawColor(trackColor) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:rad yRadius:rad] fill];
    double clamped = isfinite(fraction) ? MIN(1.0, MAX(0.0, fraction)) : 0.0;
    if (clamped > 0.0) {
        NSRect fillBar = bar;
        fillBar.size.width = MIN(NSWidth(bar), MAX(NSHeight(bar), NSWidth(bar) * clamped));
        [LMRawColor(fillColor) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:fillBar xRadius:rad yRadius:rad] fill];
    }
}

static void drawDot(CGFloat x, CGFloat midY, CGFloat diameter, unsigned color) {
    if (diameter <= 0) return;
    [LMRawColor(color) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:
        NSMakeRect(round(x), round(midY - diameter * 0.5), diameter, diameter)] fill];
}

static void drawSwatch(CGFloat x, CGFloat midY, CGFloat width, CGFloat height, unsigned color) {
    if (width <= 0 || height <= 0) return;
    NSRect sw = NSMakeRect(round(x), round(midY - height * 0.5), width, height);
    [LMRawColor(color) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:sw xRadius:height * 0.5 yRadius:height * 0.5] fill];
}

static void pair(NSString *name, NSString *value, NSRect r, CGFloat scale, unsigned ink) {
    if (NSWidth(r) <= 0 || NSHeight(r) <= 0) return;
    NSString *val = value ?: @"—";
    CGFloat w = ceil([LMFont(LMTypeLabelSize*scale,NO) widthOfString:val]);
    NSRect key = r;
    key.size.width = MAX(0,NSWidth(r)-w-LMSpace2);
    LAText(name,key,LMTypeLabelSize*scale,NO,LMPaletteCurrent().muted,NSLeftTextAlignment);
    LAText(val,r,LMTypeLabelSize*scale,NO,ink,NSRightTextAlignment);
}

static void pairWithMark(NSString *name, NSString *value, NSRect r, CGFloat scale,
                         unsigned ink, BOOL boldValue, BOOL showDot) {
    if (NSWidth(r) <= 0 || NSHeight(r) <= 0) return;
    NSString *val = value ?: @"—";
    CGFloat w = ceil([LMFont(LMTypeLabelSize*scale, boldValue) widthOfString:val]);
    CGFloat dotSize = showDot ? ceil(LMSizeProgressTrack + LMStrokeFocus) : 0;
    CGFloat extra = showDot ? (dotSize + LMSpace1) : 0;
    NSRect key = r;
    key.size.width = MAX(0, NSWidth(r) - w - extra - LMSpace2);
    LAText(name, key, LMTypeLabelSize*scale, NO, LMPaletteCurrent().muted, NSLeftTextAlignment);
    if (showDot && NSWidth(r) > w + extra) {
        drawDot(NSMaxX(r) - w - extra, NSMidY(r), dotSize, ink);
    }
    LAText(val, r, LMTypeLabelSize*scale, boldValue, ink, NSRightTextAlignment);
}

static unsigned alertTextColor(LASensorAlert alert, LMPalette p) {
    if (alert == LASensorCritical) return p.critical;
    if (alert == LASensorWarm) return p.warning;
    return p.ink;
}

static unsigned alertBarColor(LASensorAlert alert, LMPalette p) {
    if (alert == LASensorCritical) return p.critical;
    if (alert == LASensorWarm) return p.warning;
    return p.accentText;
}

static NSString *alertSuffix(LASensorAlert alert) {
    if (alert == LASensorCritical) return @" · Hot";
    if (alert == LASensorWarm) return @" · Warm";
    return @"";
}

static unsigned pressureBarColor(double pct, LMPalette p) {
    if (!isfinite(pct)) return p.outline;
    if (pct >= 25.0) return p.critical;
    if (pct >= 5.0) return p.warning;
    return p.accentText;
}

static unsigned pressureTextColor(double pct, LMPalette p) {
    if (!isfinite(pct)) return p.muted;
    if (pct >= 25.0) return p.critical;
    if (pct >= 5.0) return p.warning;
    return p.ink;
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

static double tempChartCeilingC(double maxC) {
    if (!isfinite(maxC) || maxC <= 75.0) return 80.0;
    if (maxC <= 95.0) return 100.0;
    if (maxC <= 115.0) return 120.0;
    return ceil(maxC / 20.0) * 20.0;
}

static CGFloat measureTextWidth(NSString *text, CGFloat size, BOOL bold) {
    if (![text length]) return 0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(size, bold) forKey:NSFontAttributeName];
    return ceil([text sizeWithAttributes:attrs].width) + 2;
}

static void drawSeriesLegend(NSRect foot, CGFloat leftUsed, CGFloat scale,
                             NSString *firstLabel, unsigned firstColor,
                             NSString *secondLabel, unsigned secondColor) {
    if (NSWidth(foot) <= 0) return;
    CGFloat fontSize = LMTypeCaptionSize * scale;
    CGFloat swW = LMSpace2, swH = LMSizeProgressTrack, gap = LMSpace1;
    CGFloat w2 = [secondLabel length] ? (swW + gap + measureTextWidth(secondLabel, fontSize, NO)) : 0;
    CGFloat w1 = [firstLabel length] ? (swW + gap + measureTextWidth(firstLabel, fontSize, NO)) : 0;
    CGFloat sep = (w1 > 0 && w2 > 0) ? LMSpace3 : 0;
    CGFloat total = w1 + sep + w2;
    if (total <= 0 || leftUsed + LMSpace3 + total > NSWidth(foot)) return;
    CGFloat x = NSMaxX(foot) - total;
    if (w1 > 0) {
        drawSwatch(x, NSMidY(foot), swW, swH, firstColor);
        LAText(firstLabel, NSMakeRect(x + swW + gap, NSMinY(foot), w1 - swW - gap, NSHeight(foot)),
            fontSize, NO, LMPaletteCurrent().muted, NSLeftTextAlignment);
        x += w1 + sep;
    }
    if (w2 > 0) {
        drawSwatch(x, NSMidY(foot), swW, swH, secondColor);
        LAText(secondLabel, NSMakeRect(x + swW + gap, NSMinY(foot), w2 - swW - gap, NSHeight(foot)),
            fontSize, NO, LMPaletteCurrent().muted, NSLeftTextAlignment);
    }
}

static NSString *gpuTitle(LAGPU *gpu) {
    return [[gpu model] length] ? [NSString stringWithFormat:@"%@ · %@",[gpu name],[gpu model]] : [gpu name];
}

static NSString *vramReading(LAGPU *gpu) {
    return [NSString stringWithFormat:@"%@ of %@",LABytes([gpu vramUsed]),LABytes([gpu vramTotal])];
}

static NSString *gpuTelemetryLine(LAGPU *gpu, BOOL fahrenheit) {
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

static void ringSegment(NSPoint center, CGFloat radius, CGFloat thickness,
                        double start, double end, unsigned color) {
    if (end <= start) return;
    NSBezierPath *arc = [NSBezierPath bezierPath];
    [arc appendBezierPathWithArcWithCenter:center radius:radius
        startAngle:start*3.6-90 endAngle:MIN(end,100)*3.6-90 clockwise:NO];
    [arc setLineWidth:thickness];
    [LMRawColor(color) setStroke];
    [arc stroke];
}

@implementation LAReadout
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)drawFocus {
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        NSRect r = [self visibleRect];
        LAFill(NSMakeRect(NSMinX(r),NSMinY(r),LMStrokeFocus,NSHeight(r)),LMPaletteCurrent().accentFocus);
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    NSRect visible = [self visibleRect];
    CGFloat page = LMScrollPageFraction*NSHeight(visible), y = NSMinY(visible);
    switch ([key length] ? [key characterAtIndex:0] : 0) {
        case NSPageDownFunctionKey: y += page; break;
        case NSPageUpFunctionKey: y -= page; break;
        case NSDownArrowFunctionKey: y += LMScrollWheelStep; break;
        case NSUpArrowFunctionKey: y -= LMScrollWheelStep; break;
        case NSHomeFunctionKey: y = 0; break;
        case NSEndFunctionKey: y = NSHeight([self bounds]); break;
        default: [super keyDown:event]; return;
    }
    [self scrollPoint:NSMakePoint(0,y)];
}
@end

@interface LAStats ()
- (NSArray *)breakdown;
- (NSArray *)overviewTelemetrySegments;
- (NSRect)drawGrid:(NSRect)box topLabel:(NSString *)topLabel bottomLabel:(NSString *)bottomLabel;
- (NSRect)drawGrid:(NSRect)box ceiling:(double)ceiling unitLabel:(NSString *)unitLabel;
- (CGFloat)layoutThermals:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw;
- (CGFloat)layoutThroughput:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw;
- (CGFloat)layoutPowerAndPressure:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw;
@end

@implementation LAStats
- (BOOL)acceptsFirstResponder { return expanded; }
- (void)dealloc { [sample release]; [super dealloc]; }
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full {
    [self update:snapshot scale:textScale expanded:full fahrenheit:useFahrenheit];
}
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full fahrenheit:(BOOL)fahrenheit {
    [snapshot retain]; [sample release]; sample = snapshot;
    scale = textScale > 0 ? textScale : 1;
    expanded = full;
    useFahrenheit = fahrenheit;
    [self setNeedsDisplay:YES];
}
- (NSArray *)overviewTelemetrySegments {
    LASystemTelemetry *tel = [sample telemetry];
    if (!tel) return nil;
    LMPalette p = LMPaletteCurrent();
    NSMutableArray *segs = [NSMutableArray array];
    NSArray *temps = [tel temperatures];
    double cpuT = [tel headlineCPUTempCelsius];
    if (isfinite(cpuT)) {
        LASensorAlert alert = categoryMaxAlert(temps, LASensorCPU, cpuT);
        NSString *t = [NSString stringWithFormat:@"CPU %@%@",
            LATemp(cpuT, useFahrenheit), alertSuffix(alert)];
        [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            t, @"text",
            [NSNumber numberWithUnsignedInt:alertTextColor(alert, p)], @"color",
            [NSNumber numberWithBool:alert != LASensorNormal], @"dot", nil]];
    }
    double gpuT = [tel headlineGPUTempCelsius];
    if (isfinite(gpuT)) {
        LASensorAlert alert = categoryMaxAlert(temps, LASensorGPU, gpuT);
        NSString *t = [NSString stringWithFormat:@"GPU %@%@",
            LATemp(gpuT, useFahrenheit), alertSuffix(alert)];
        [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            t, @"text",
            [NSNumber numberWithUnsignedInt:alertTextColor(alert, p)], @"color",
            [NSNumber numberWithBool:alert != LASensorNormal], @"dot", nil]];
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
        NSString *t = [fanRPMs count] == 1
            ? [NSString stringWithFormat:@"Fan %@ RPM", [fanRPMs objectAtIndex:0]]
            : [NSString stringWithFormat:@"Fans %@ / %@ RPM",
                [fanRPMs objectAtIndex:0], [fanRPMs objectAtIndex:1]];
        [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            t, @"text", [NSNumber numberWithUnsignedInt:p.ink], @"color", nil]];
    }
    LAPowerStatus *power = [tel power];
    if ([power available]) {
        double watts = [power headlinePowerWatts];
        BOOL onBatt = [power hasBattery] && ![power onAC] && isfinite([power batteryPercent]);
        NSString *t = nil;
        if (onBatt && isfinite(watts)) {
            t = [NSString stringWithFormat:@"%.0f%% · %@",
                MIN(100.0, MAX(0.0, [power batteryPercent])), [LAPowerStatus formatWatts:watts]];
        } else if (isfinite(watts)) {
            t = [NSString stringWithFormat:@"Power %@", [LAPowerStatus formatWatts:watts]];
        } else if (onBatt) {
            t = [NSString stringWithFormat:@"Battery %.0f%%",
                MIN(100.0, MAX(0.0, [power batteryPercent]))];
        }
        if (t) {
            BOOL lowBatt = onBatt && [power batteryPercent] <= 20.0;
            [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                lowBatt ? [t stringByAppendingString:@" · Low"] : t, @"text",
                [NSNumber numberWithUnsignedInt:lowBatt ? p.warning : p.ink], @"color",
                [NSNumber numberWithBool:lowBatt], @"dot", nil]];
        }
    }
    LADiskStats *disk = [tel disk];
    if ([disk available]) {
        double total = (isfinite([disk readBytesPerSec]) ? MAX(0.0, [disk readBytesPerSec]) : 0.0) +
                       (isfinite([disk writeBytesPerSec]) ? MAX(0.0, [disk writeBytesPerSec]) : 0.0);
        [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"Disk %@", LARate(total)], @"text",
            [NSNumber numberWithUnsignedInt:p.ink], @"color", nil]];
    }
    LANetworkStats *net = [tel network];
    if ([net available]) {
        double total = (isfinite([net rxBytesPerSec]) ? MAX(0.0, [net rxBytesPerSec]) : 0.0) +
                       (isfinite([net txBytesPerSec]) ? MAX(0.0, [net txBytesPerSec]) : 0.0);
        [segs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:@"Net %@", LARate(total)], @"text",
            [NSNumber numberWithUnsignedInt:p.ink], @"color", nil]];
    }
    return [segs count] ? segs : nil;
}
- (NSString *)accessibilityLabel {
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
        NSArray *segs = [self overviewTelemetrySegments];
        if ([segs count]) {
            NSMutableArray *labels = [NSMutableArray arrayWithCapacity:[segs count]];
            for (NSDictionary *seg in segs) [labels addObject:[seg objectForKey:@"text"]];
            [text appendFormat:@" %@.", [labels componentsJoinedByString:@", "]];
        }
        return text;
    }
    if (![[sample gpus] count]) [text appendString:@" GPU metrics unavailable."];
    for (LAGPU *gpu in [sample gpus]) {
        [text appendFormat:@" %@.",gpuTitle(gpu)];
        if ([gpu suspended]) [text appendString:@" Suspended."];
        else [text appendFormat:@" Utilization %@, VRAM %@.",
            isfinite([gpu utilization]) ? LAPercent([gpu utilization]) : @"unavailable",
            isfinite([gpu vramPercent]) ? vramReading(gpu) : @"unavailable"];
        LMChartRange usage = LMChartMeasure([gpu historyUtilization],count);
        if (usage.count) [text appendFormat:@" Mean %@, peak %@.",LAPercent(usage.mean),LAPercent(usage.maximum)];
        NSString *hw = gpuTelemetryLine(gpu, useFahrenheit);
        if ([hw length]) [text appendFormat:@" %@.", hw];
    }
    NSArray *temps = [tel temperatures];
    if (![temps count]) {
        [text appendString:@" Thermal sensors unavailable."];
    } else {
        NSMutableArray *parts = [NSMutableArray arrayWithCapacity:[temps count]];
        for (LATempSensor *t in temps) {
            if ([t suspended]) [parts addObject:[NSString stringWithFormat:@"%@ suspended", [t label]]];
            else if (isfinite([t celsius]))
                [parts addObject:[NSString stringWithFormat:@"%@ %@%@",
                    [t label], LATemp([t celsius], useFahrenheit), alertSuffix([t alertLevel])]];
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
                    [parts addObject:[NSString stringWithFormat:@"%@ %llu RPM (%.0f%%)",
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
    [text appendFormat:@" %@",[[self breakdown] componentsJoinedByString:@" "]];
    return text;
}
- (NSArray *)breakdown {
    LAProcSampler *s = sample;
    return [NSArray arrayWithObjects:
        @"Memory used",LABytes([s memUsedBytes]), @"Available",LABytes([s memAvailableBytes]),
        @"Page cache",LABytes([s memCachedBytes]), @"Buffers",LABytes([s memBuffersBytes]),
        @"Reclaimable",LABytes([s memReclaimableBytes]), @"Shared",LABytes([s memSharedBytes]),
        @"Swap used",LABytes([s swapUsedBytes]), @"Swap total",LABytes([s swapTotalBytes]),
        @"Processes",[NSString stringWithFormat:@"%lu",(unsigned long)[s totalProcesses]],
        @"Running",[NSString stringWithFormat:@"%lu",(unsigned long)[s runningProcesses]],
        @"Sleeping",[NSString stringWithFormat:@"%lu",(unsigned long)[s sleepingProcesses]],
        @"Threads",[NSString stringWithFormat:@"%lu",(unsigned long)[s totalThreads]],
        @"Load · 1 min",[NSString stringWithFormat:@"%.2f",[s load1]],
        @"5 min",[NSString stringWithFormat:@"%.2f",[s load5]],
        @"15 min",[NSString stringWithFormat:@"%.2f",[s load15]],
        @"Uptime",[LAProcSampler formatUptime:[s uptimeSeconds]],nil];
}
- (void)drawRing:(NSRect)box {
    LMPalette p = LMPaletteCurrent();
    CGFloat diameter = 3*LMSizeControl*scale;
    NSPoint c = NSMakePoint(NSMinX(box)+diameter/2,NSMidY(box));
    double user = [sample cpuUserPercent], sys = user+[sample cpuSystemPercent];
    CGFloat thickness = LMSpace2*scale, radius = (diameter-thickness)/2;
    ringSegment(c,radius,thickness,0,100,p.track);
    ringSegment(c,radius,thickness,0,user,p.accentText);
    ringSegment(c,radius,thickness,user,sys,p.warning);
    ringSegment(c,radius,thickness,sys,[sample cpuTotalPercent],p.success);
    NSRect center = NSMakeRect(NSMinX(box),c.y-LMTypeLabelHeight*scale,diameter,LMTypeLabelHeight*scale);
    LAText([sample historyCount] ? LAPercent([sample cpuTotalPercent]) : @"—",center,
        LMTypeHeadingSize*scale,YES,p.ink,NSCenterTextAlignment);
    center.origin.y = c.y;
    LAText(@"CPU",center,LMTypeCaptionSize*scale,YES,p.muted,NSCenterTextAlignment);
    NSString *names[] = {@"User",@"System",@"I/O wait",@"Idle"};
    double values[] = {[sample cpuUserPercent],[sample cpuSystemPercent],[sample cpuIOWaitPercent],[sample cpuIdlePercent]};
    unsigned colors[] = {p.accentText,p.warning,p.success,p.outline};
    CGFloat x = NSMinX(box)+diameter+LMSpace6, h = LMTypeBodyHeight*scale;
    for (int i=0; i<4; i++) {
        NSRect line = NSMakeRect(x,c.y+(i-2)*h,MAX(0,NSMaxX(box)-x),h);
        NSRect swatch = NSMakeRect(x-LMSpace3,NSMidY(line)-LMStrokeFocus,LMSpace2,LMSizeProgressTrack);
        [LMRawColor(colors[i]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:swatch xRadius:LMSizeProgressTrack*0.5 yRadius:LMSizeProgressTrack*0.5] fill];
        pair(names[i],[sample historyCount] ? LAPercent(values[i]) : @"—",line,scale,p.ink);
    }
}
- (NSRect)drawGrid:(NSRect)box topLabel:(NSString *)topLabel bottomLabel:(NSString *)bottomLabel {
    LMPalette p = LMPaletteCurrent();
    if (NSWidth(box) <= 0 || NSHeight(box) <= 0) return NSZeroRect;
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSRect foot = NSOffsetRect(head,0,NSHeight(box)-NSHeight(head));
    NSFont *axisFont = LMFont(LMTypeCaptionSize*scale, NO);
    CGFloat topW = [topLabel length] ? ceil([axisFont widthOfString:topLabel]) : 0;
    CGFloat botW = [bottomLabel length] ? ceil([axisFont widthOfString:bottomLabel]) : 0;
    CGFloat axisW = MAX(LMSpace8*scale, MAX(topW, botW) + LMSpace2);
    axisW = MIN(axisW, MAX(0, NSWidth(box) * 0.35));
    CGFloat plotW = MAX(0, NSWidth(box) - axisW - LMStrokeFocus);
    CGFloat plotH = MAX(0, NSMinY(foot) - NSMaxY(head) - 2*LMSpace3);
    NSRect plot = NSMakeRect(NSMinX(box)+axisW, NSMaxY(head)+LMSpace3, plotW, plotH);
    if (plotW <= 0 || plotH <= 0) return NSZeroRect;
    for (int i=0; i<=4; i++) {
        CGFloat y = round(NSMaxY(plot)-NSHeight(plot)*i/4);
        LAFill(NSMakeRect(NSMinX(plot),y,NSWidth(plot),LMStrokeRule),p.border);
        if (i == 0 || i == 4) {
            NSString *lbl = i ? topLabel : bottomLabel;
            LAText(lbl, NSMakeRect(NSMinX(box), y-LMTypeCaptionHeight*scale/2,
                MAX(0, axisW - LMSpace1), LMTypeCaptionHeight*scale),
                LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
        }
    }
    return plot;
}
- (NSRect)drawGrid:(NSRect)box ceiling:(double)ceiling unitLabel:(NSString *)unitLabel {
    NSString *top = [unitLabel length] ? unitLabel : [NSString stringWithFormat:@"%.0f", ceiling];
    return [self drawGrid:box topLabel:top bottomLabel:@"0"];
}
- (NSRect)drawGrid:(NSRect)box ceiling:(double)ceiling {
    return [self drawGrid:box topLabel:[NSString stringWithFormat:@"%.0f%%", ceiling] bottomLabel:@"0"];
}
- (void)drawGPU:(LAGPU *)gpu box:(NSRect)box memory:(BOOL)memory {
    LMPalette p = LMPaletteCurrent();
    unsigned color = memory ? p.success : p.accentText;
    NSUInteger n = [sample historyCount];
    const double *series = memory ? [gpu historyVRAM] : [gpu historyUtilization];
    LMChartRange range = LMChartMeasure(series,n);
    double value = memory ? [gpu vramPercent] : [gpu utilization];
    NSString *reading = isfinite(value) ? LAPercent(value) : @"—";
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSRect title = head;
    title.size.width = MAX(0, title.size.width - (ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:reading])+LMSpace2));
    LAText(memory ? @"VRAM" : @"Utilization",title,LMTypeLabelSize*scale,YES,p.ink,NSLeftTextAlignment);
    LAText(reading,head,LMTypeLabelSize*scale,YES,color,NSRightTextAlignment);
    NSRect foot = NSOffsetRect(head,0,NSHeight(box)-NSHeight(head));
    NSRect plot = [self drawGrid:box ceiling:100];
    LMChartDraw(plot,series,n,LA_HISTORY_MAX,100,LMRawColor(color),YES);
    NSString *caption = nil;
    if (memory && isfinite(value)) caption = vramReading(gpu);
    else if (!memory && range.count) caption = [NSString stringWithFormat:@"Mean %@   ·   Peak %@",
        LAPercent(range.mean),LAPercent(range.maximum)];
    else if (!isfinite(value)) caption = [gpu suspended] ? @"Suspended" : @"Unavailable";
    LAText(caption,foot,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
}
- (CGFloat)layoutGPUs:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat y = NSMinY(area), line = LMTypeHeadingHeight*scale;
    CGFloat graph = 4*LMSizeControl*scale, gap = NSMinX(area);
    if (draw) drawRule(gap, y, NSWidth(area), p.border);
    y += LMSpace4;
    if (![[sample gpus] count]) {
        if (draw) LAText(@"GPU metrics unavailable",NSMakeRect(gap,y,NSWidth(area),line),
            LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
        return y+line+LMSpace4;
    }
    for (LAGPU *gpu in [sample gpus]) {
        NSRect heading = NSMakeRect(gap,y,NSWidth(area),line);
        NSString *state = [gpu suspended] ? @"Suspended" : @"";
        NSRect name = heading;
        if ([state length]) name.size.width = MAX(0, name.size.width - (ceil([LMFont(LMTypeLabelSize*scale,NO) widthOfString:state])+LMSpace2));
        NSString *title = gpuTitle(gpu);
        BOOL wrap = [LMFont(LMTypeHeadingSize*scale,YES) widthOfString:title]>NSWidth(name);
        if (draw) {
            LAText(wrap ? [gpu name] : title,name,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
            LAText(state,heading,LMTypeLabelSize*scale,NO,p.muted,NSRightTextAlignment);
        }
        if (wrap && [[gpu model] length]) {
            y += line;
            if (draw) LAText([gpu model],NSOffsetRect(heading,0,line),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
        }
        y += line+LMSpace1;
        NSString *hwLine = gpuTelemetryLine(gpu, useFahrenheit);
        if ([hwLine length]) {
            CGFloat hwH = LMTypeLabelHeight * scale;
            if (draw) LAText(hwLine, NSMakeRect(gap, y, NSWidth(area), hwH),
                LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
            y += hwH + LMSpace1;
        }
        // Keep earlier readings visible through a suspend, then let the
        // empty row collapse once all of them have rolled out of history.
        if (![gpu suspended] || LMChartMeasure([gpu historyUtilization],[sample historyCount]).count ||
            LMChartMeasure([gpu historyVRAM],[sample historyCount]).count) {
            NSRect plots = NSMakeRect(gap,y,NSWidth(area),stacked ? 2*graph+gap : graph);
            if (draw) for (int i=0;i<2;i++)
                [self drawGPU:gpu box:LMGridCell(plots,stacked ? 1 : 2,stacked ? 2 : 1,i,gap) memory:i==1];
            y = NSMaxY(plots);
        }
        y += LMSpace4;
    }
    return y;
}
- (CGFloat)layoutThermals:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat x = NSMinX(area), y = NSMinY(area), w = NSWidth(area);
    CGFloat line = LMTypeHeadingHeight * scale;
    if (draw) {
        drawRule(x, y, w, p.border);
        LAText(@"Thermals & Fans", NSMakeRect(x, y + LMSpace4, w, line),
            LMTypeHeadingSize*scale, YES, p.ink, NSLeftTextAlignment);
    }
    y += LMSpace4 + line + LMSpace2;

    LASystemTelemetry *tel = [sample telemetry];
    NSArray *temps = [tel temperatures];
    NSArray *fans = [tel fans];
    if (![temps count] && ![fans count]) {
        if (draw) LAText(@"Thermal sensors unavailable", NSMakeRect(x, y, w, line),
            LMTypeLabelSize*scale, NO, p.muted, NSLeftTextAlignment);
        return y + line + LMSpace4;
    }

    NSUInteger n = [sample historyCount];
    double headCPU = tel ? [tel headlineCPUTempCelsius] : NAN;
    double headGPU = tel ? [tel headlineGPUTempCelsius] : NAN;
    const double *cpuHist = tel ? [tel historyCPUTemp] : NULL;
    const double *gpuHist = tel ? [tel historyGPUTemp] : NULL;
    LMChartRange cpuRange = LMChartMeasure(cpuHist, n);
    LMChartRange gpuRange = LMChartMeasure(gpuHist, n);
    BOOL showChart = tel != nil && ([temps count] > 0 || isfinite(headCPU) || isfinite(headGPU) ||
        cpuRange.count > 0 || gpuRange.count > 0);
    if (showChart) {
        CGFloat chartH = 4 * LMSizeControl * scale + 2 * LMSpace2;
        if (draw) {
            NSRect box = NSMakeRect(x, y, w, chartH);
            NSRect head = NSMakeRect(x, y, w, line);
            NSMutableArray *curParts = [NSMutableArray array];
            if (isfinite(headCPU))
                [curParts addObject:[NSString stringWithFormat:@"CPU %@", LATemp(headCPU, useFahrenheit)]];
            if (isfinite(headGPU))
                [curParts addObject:[NSString stringWithFormat:@"GPU %@", LATemp(headGPU, useFahrenheit)]];
            NSString *reading = [curParts count] ? [curParts componentsJoinedByString:@" · "] : @"—";
            CGFloat rw = ceil([LMFont(LMTypeLabelSize*scale, YES) widthOfString:reading]);
            NSRect title = head;
            title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
            LAText(@"Temperature history", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
            LAText(reading, head, LMTypeLabelSize*scale, YES, p.accentText, NSRightTextAlignment);

            double maxObs = NAN;
            if (cpuRange.count) maxObs = cpuRange.maximum;
            if (gpuRange.count && (!isfinite(maxObs) || gpuRange.maximum > maxObs)) maxObs = gpuRange.maximum;
            if (isfinite(headCPU) && (!isfinite(maxObs) || headCPU > maxObs)) maxObs = headCPU;
            if (isfinite(headGPU) && (!isfinite(maxObs) || headGPU > maxObs)) maxObs = headGPU;
            double ceilingC = tempChartCeilingC(maxObs);
            NSString *topLbl = [NSString stringWithFormat:@"%.0f°%@",
                [LATempSensor displayValue:ceilingC fahrenheit:useFahrenheit], useFahrenheit ? @"F" : @"C"];
            NSString *botLbl = useFahrenheit ? @"32°F" : @"0°C";
            NSRect plot = [self drawGrid:box topLabel:topLbl bottomLabel:botLbl];
            LMChartDraw(plot, cpuHist, n, LA_HISTORY_MAX, ceilingC, LMRawColor(p.accentText), YES);
            LMChartDraw(plot, gpuHist, n, LA_HISTORY_MAX, ceilingC, LMRawColor(p.warning), NO);

            NSRect foot = NSMakeRect(x, NSMaxY(box) - line, w, line);
            NSString *caption = @"Measuring…";
            if (cpuRange.count) {
                caption = [NSString stringWithFormat:@"Mean %@   ·   Peak %@",
                    LATemp(cpuRange.mean, useFahrenheit), LATemp(cpuRange.maximum, useFahrenheit)];
            } else if (gpuRange.count) {
                caption = [NSString stringWithFormat:@"Mean %@   ·   Peak %@",
                    LATemp(gpuRange.mean, useFahrenheit), LATemp(gpuRange.maximum, useFahrenheit)];
            }
            BOOL hasGPUSeries = gpuRange.count > 0 || isfinite(headGPU);
            CGFloat capW = ceil([LMFont(LMTypeCaptionSize*scale, NO) widthOfString:caption]);
            LAText(caption, foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
            drawSeriesLegend(foot, capW, scale,
                @"CPU", p.accentText,
                hasGPUSeries ? @"GPU" : nil, p.warning);
        }
        y += chartH + LMSpace4;
    }

    CGFloat minCell = LMLayoutListMin * scale;
    NSUInteger cols = stacked ? 1 : MAX(1, MIN(3, (NSUInteger)floor((w + LMSpace4) / MAX(1.0, minCell))));
    CGFloat colGap = LMSpace4, rowGap = LMSpace3;
    CGFloat cellH = line + LMSizeProgressTrack + LMSpace1;

    if ([temps count]) {
        NSUInteger count = [temps count];
        NSUInteger rows = (count + cols - 1) / cols;
        if (draw) {
            CGFloat dx = (w + colGap) / cols;
            for (NSUInteger i = 0; i < count; i++) {
                LATempSensor *t = [temps objectAtIndex:i];
                NSUInteger col = i % cols, row = i / cols;
                CGFloat cx = round(col * dx);
                CGFloat cw = MAX(0, round((col + 1) * dx) - cx - colGap);
                CGFloat cy = y + row * (cellH + rowGap);
                NSRect textRect = NSMakeRect(x + cx, cy, cw, line);
                NSRect barRect = NSMakeRect(x + cx, cy + line, cw, LMSizeProgressTrack);
                if ([t suspended]) {
                    pair([t label] ?: @"Sensor", @"Suspended", textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                } else if (isfinite([t celsius])) {
                    LASensorAlert alert = [t alertLevel];
                    NSString *val = [LATemp([t celsius], useFahrenheit) stringByAppendingString:alertSuffix(alert)];
                    pairWithMark([t label] ?: @"Sensor", val, textRect, scale,
                        alertTextColor(alert, p), alert != LASensorNormal, alert != LASensorNormal);
                    double crit = (isfinite([t critCelsius]) && [t critCelsius] > 20.0) ? [t critCelsius] : 100.0;
                    drawProgressBar(barRect, [t celsius] / crit, p.track, alertBarColor(alert, p));
                } else {
                    pair([t label] ?: @"Sensor", @"—", textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                }
            }
        }
        y += rows * cellH + (rows > 0 ? (rows - 1) * rowGap : 0) + LMSpace4;
    }

    if ([fans count]) {
        if (draw) LAText(@"Fans", NSMakeRect(x, y, w, line),
            LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
        y += line + LMSpace2;
        NSUInteger count = [fans count];
        NSUInteger rows = (count + cols - 1) / cols;
        if (draw) {
            CGFloat dx = (w + colGap) / cols;
            for (NSUInteger i = 0; i < count; i++) {
                LAFanSensor *f = [fans objectAtIndex:i];
                NSUInteger col = i % cols, row = i / cols;
                CGFloat cx = round(col * dx);
                CGFloat cw = MAX(0, round((col + 1) * dx) - cx - colGap);
                CGFloat cy = y + row * (cellH + rowGap);
                NSRect textRect = NSMakeRect(x + cx, cy, cw, line);
                NSRect barRect = NSMakeRect(x + cx, cy + line, cw, LMSizeProgressTrack);
                if ([f suspended]) {
                    pair([f label] ?: @"Fan", @"Suspended", textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                } else if (isfinite([f rpm])) {
                    unsigned long long r = (unsigned long long)llround(MAX(0.0, [f rpm]));
                    NSString *val = r == 0 ? @"0 RPM · Idle"
                        : [NSString stringWithFormat:@"%@ RPM", formatGroupedInt(r)];
                    if (isfinite([f pwmPercent]))
                        val = [val stringByAppendingFormat:@" · %.0f%%", MIN(100.0, MAX(0.0, [f pwmPercent]))];
                    pair([f label] ?: @"Fan", val, textRect, scale, r == 0 ? p.muted : p.ink);
                    double frac = isfinite([f pwmPercent]) ? ([f pwmPercent] / 100.0) : ([f rpm] / 5000.0);
                    drawProgressBar(barRect, frac, p.track, p.accentText);
                } else {
                    pair([f label] ?: @"Fan", @"—", textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                }
            }
        }
        y += rows * cellH + (rows > 0 ? (rows - 1) * rowGap : 0) + LMSpace4;
    }
    return y;
}
- (void)drawDiskPlot:(NSRect)box {
    LMPalette p = LMPaletteCurrent();
    LADiskStats *disk = [[sample telemetry] disk];
    NSUInteger n = [sample historyCount];
    CGFloat line = LMTypeHeadingHeight * scale;
    NSRect head = NSMakeRect(NSMinX(box), NSMinY(box), NSWidth(box), line);
    NSRect foot = NSMakeRect(NSMinX(box), NSMaxY(box) - line, NSWidth(box), line);
    if (![disk available]) {
        NSRect title = head;
        title.size.width = MAX(0, NSWidth(head) - LMSpace6);
        LAText(@"Disk I/O", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
        LAText(@"—", head, LMTypeLabelSize*scale, YES, p.muted, NSRightTextAlignment);
        [self drawGrid:box ceiling:1024.0 * 1024.0 unitLabel:LARate(1024.0 * 1024.0)];
        LAText(@"Disk metrics unavailable", foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
        return;
    }
    NSString *reading = [NSString stringWithFormat:@"R %@ · W %@",
        LARate([disk readBytesPerSec]), LARate([disk writeBytesPerSec])];
    CGFloat rw = ceil([LMFont(LMTypeLabelSize*scale, YES) widthOfString:reading]);
    NSRect title = head;
    title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    LAText(@"Disk I/O", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
    LAText(reading, head, LMTypeLabelSize*scale, YES, p.accentText, NSRightTextAlignment);

    const double *rSeries = [disk historyReadBytesPerSec];
    const double *wSeries = [disk historyWriteBytesPerSec];
    LMChartRange rRange = LMChartMeasure(rSeries, n);
    LMChartRange wRange = LMChartMeasure(wSeries, n);
    double maxBps = 0.0;
    if (rRange.count && rRange.maximum > maxBps) maxBps = rRange.maximum;
    if (wRange.count && wRange.maximum > maxBps) maxBps = wRange.maximum;
    if (isfinite([disk readBytesPerSec]) && [disk readBytesPerSec] > maxBps) maxBps = [disk readBytesPerSec];
    if (isfinite([disk writeBytesPerSec]) && [disk writeBytesPerSec] > maxBps) maxBps = [disk writeBytesPerSec];
    double ceiling = niceRateCeiling(maxBps, 1024.0 * 1024.0);
    NSRect plot = [self drawGrid:box ceiling:ceiling unitLabel:LARate(ceiling)];
    LMChartDraw(plot, rSeries, n, LA_HISTORY_MAX, ceiling, LMRawColor(p.accentText), YES);
    LMChartDraw(plot, wSeries, n, LA_HISTORY_MAX, ceiling, LMRawColor(p.warning), NO);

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
    NSString *caption = [capParts componentsJoinedByString:@" · "];
    CGFloat capW = ceil([LMFont(LMTypeCaptionSize*scale, NO) widthOfString:caption]);
    LAText(caption, foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
    drawSeriesLegend(foot, capW, scale, @"Read", p.accentText, @"Write", p.warning);
}
- (void)drawNetworkPlot:(NSRect)box {
    LMPalette p = LMPaletteCurrent();
    LANetworkStats *net = [[sample telemetry] network];
    NSUInteger n = [sample historyCount];
    CGFloat line = LMTypeHeadingHeight * scale;
    NSRect head = NSMakeRect(NSMinX(box), NSMinY(box), NSWidth(box), line);
    NSRect foot = NSMakeRect(NSMinX(box), NSMaxY(box) - line, NSWidth(box), line);
    if (![net available]) {
        NSRect title = head;
        title.size.width = MAX(0, NSWidth(head) - LMSpace6);
        LAText(@"Network", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
        LAText(@"—", head, LMTypeLabelSize*scale, YES, p.muted, NSRightTextAlignment);
        [self drawGrid:box ceiling:256.0 * 1024.0 unitLabel:LARate(256.0 * 1024.0)];
        LAText(@"Network metrics unavailable", foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
        return;
    }
    NSString *reading = [NSString stringWithFormat:@"↓ %@ · ↑ %@",
        LARate([net rxBytesPerSec]), LARate([net txBytesPerSec])];
    CGFloat rw = ceil([LMFont(LMTypeLabelSize*scale, YES) widthOfString:reading]);
    NSRect title = head;
    title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    LAText(@"Network", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
    LAText(reading, head, LMTypeLabelSize*scale, YES, p.success, NSRightTextAlignment);

    const double *rxSeries = [net historyRxBytesPerSec];
    const double *txSeries = [net historyTxBytesPerSec];
    LMChartRange rxRange = LMChartMeasure(rxSeries, n);
    LMChartRange txRange = LMChartMeasure(txSeries, n);
    double maxBps = 0.0;
    if (rxRange.count && rxRange.maximum > maxBps) maxBps = rxRange.maximum;
    if (txRange.count && txRange.maximum > maxBps) maxBps = txRange.maximum;
    if (isfinite([net rxBytesPerSec]) && [net rxBytesPerSec] > maxBps) maxBps = [net rxBytesPerSec];
    if (isfinite([net txBytesPerSec]) && [net txBytesPerSec] > maxBps) maxBps = [net txBytesPerSec];
    double ceiling = niceRateCeiling(maxBps, 256.0 * 1024.0);
    NSRect plot = [self drawGrid:box ceiling:ceiling unitLabel:LARate(ceiling)];
    LMChartDraw(plot, rxSeries, n, LA_HISTORY_MAX, ceiling, LMRawColor(p.success), YES);
    LMChartDraw(plot, txSeries, n, LA_HISTORY_MAX, ceiling, LMRawColor(p.accentText), NO);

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
    NSString *caption = [ifNames count]
        ? [NSString stringWithFormat:@"%@ · %@", [ifNames componentsJoinedByString:@", "], totals]
        : totals;
    CGFloat capW = ceil([LMFont(LMTypeCaptionSize*scale, NO) widthOfString:caption]);
    LAText(caption, foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
    drawSeriesLegend(foot, capW, scale, @"Rx", p.success, @"Tx", p.accentText);
}
- (CGFloat)layoutThroughput:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat x = NSMinX(area), y = NSMinY(area), w = NSWidth(area);
    CGFloat line = LMTypeHeadingHeight * scale;
    CGFloat gap = x;
    if (draw) {
        drawRule(x, y, w, p.border);
        LAText(@"Disk I/O & Network", NSMakeRect(x, y + LMSpace4, w, line),
            LMTypeHeadingSize*scale, YES, p.ink, NSLeftTextAlignment);
    }
    y += LMSpace4 + line + LMSpace2;
    CGFloat graph = 4 * LMSizeControl * scale + 2 * LMSpace2;
    NSRect plots = NSMakeRect(x, y, w, stacked ? 2 * graph + gap : graph);
    if (draw) {
        [self drawDiskPlot:LMGridCell(plots, stacked ? 1 : 2, stacked ? 2 : 1, 0, gap)];
        [self drawNetworkPlot:LMGridCell(plots, stacked ? 1 : 2, stacked ? 2 : 1, 1, gap)];
    }
    return NSMaxY(plots) + LMSpace4;
}
- (CGFloat)layoutPowerColumn:(NSRect)col showSubheading:(BOOL)sub draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    LAPowerStatus *power = [[sample telemetry] power];
    CGFloat x = NSMinX(col), y = NSMinY(col), w = NSWidth(col);
    CGFloat line = LMTypeHeadingHeight * scale;
    if (sub) {
        if (draw) LAText(@"Power & clocks", NSMakeRect(x, y, w, line),
            LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
        y += line + LMSpace1;
    }
    NSMutableArray *rows = [NSMutableArray array];
    if ([power hasBattery]) {
        NSMutableArray *bp = [NSMutableArray array];
        if (isfinite([power batteryPercent]))
            [bp addObject:[NSString stringWithFormat:@"%.0f%%", MIN(100.0, MAX(0.0, [power batteryPercent]))]];
        if ([[power batteryStatus] length]) [bp addObject:[power batteryStatus]];
        if (isfinite([power timeRemainingSeconds]) && [power timeRemainingSeconds] > 0.0)
            [bp addObject:[LAPowerStatus formatDuration:[power timeRemainingSeconds]]];
        NSString *bVal = [bp count] ? [bp componentsJoinedByString:@" · "] : ([power onAC] ? @"AC Power" : @"Battery");
        BOOL low = ![power onAC] && isfinite([power batteryPercent]) && [power batteryPercent] <= 20.0;
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"Battery", @"k", bVal, @"v",
            [NSNumber numberWithUnsignedInt:low ? p.warning : p.ink], @"c",
            [NSNumber numberWithBool:low], @"dot", nil]];
    } else {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"Power source", @"k", [power onAC] ? @"AC Power" : @"Battery", @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    if (isfinite([power headlinePowerWatts])) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            // The battery reports one figure. While it charges, that is what goes into it.
            [[power batteryStatus] caseInsensitiveCompare:@"Charging"] == NSOrderedSame ? @"Charging at" : @"Power draw",
            @"k", [LAPowerStatus formatWatts:[power headlinePowerWatts]], @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    if (isfinite([power batteryTempCelsius])) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"Battery temp", @"k", LATemp([power batteryTempCelsius], useFahrenheit), @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    if (isfinite([power cpuFreqAvgMHz])) {
        NSString *freq = [LAPowerStatus formatFrequencyMHz:[power cpuFreqAvgMHz]];
        if (isfinite([power cpuFreqMinMHz]) && isfinite([power cpuFreqMaxMHz])) {
            freq = [NSString stringWithFormat:@"%@ (%@–%@)", freq,
                [LAPowerStatus formatFrequencyMHz:[power cpuFreqMinMHz]],
                [LAPowerStatus formatFrequencyMHz:[power cpuFreqMaxMHz]]];
        }
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"CPU clock", @"k", freq, @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    if ([[power cpuGovernor] length] || [[power powerProfile] length]) {
        NSMutableArray *gp = [NSMutableArray array];
        if ([[power cpuGovernor] length]) [gp addObject:[power cpuGovernor]];
        if ([[power powerProfile] length]) [gp addObject:[power powerProfile]];
        NSString *key = ([gp count] == 2) ? @"Governor / Profile"
            : ([[power cpuGovernor] length] ? @"Governor" : @"Power profile");
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            key, @"k", [gp componentsJoinedByString:@" · "], @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    if ([power hasThrottleInfo]) {
        unsigned long long count = [power thermalThrottleCount];
        // The kernel counts from the last start and never goes back, so a
        // number says that it happened, not that it is happening.
        NSString *val = count ? [NSString stringWithFormat:@"%@ since startup", formatGroupedInt(count)] : @"None";
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            @"Slowed by heat", @"k", val, @"v",
            [NSNumber numberWithUnsignedInt:p.ink], @"c", nil]];
    }
    for (NSDictionary *r in rows) {
        if (draw) {
            BOOL dot = [[r objectForKey:@"dot"] boolValue];
            unsigned ink = [[r objectForKey:@"c"] unsignedIntValue];
            pairWithMark([r objectForKey:@"k"], [r objectForKey:@"v"],
                NSMakeRect(x, y, w, line), scale, ink, dot, dot);
        }
        y += line;
    }
    return y;
}
- (CGFloat)layoutPressureColumn:(NSRect)col showSubheading:(BOOL)sub draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    LAPressureStats *psi = [[sample telemetry] pressure];
    CGFloat x = NSMinX(col), y = NSMinY(col), w = NSWidth(col);
    CGFloat line = LMTypeHeadingHeight * scale;
    double peak = [psi peakSome10];
    if (sub) {
        if (draw) {
            NSString *badge = [psi summaryLabel] ?: @"Normal";
            BOOL elevated = isfinite(peak) && peak >= 5.0;
            unsigned badgeInk = pressureTextColor(peak, p);
            CGFloat bw = ceil([LMFont(LMTypeLabelSize*scale, YES) widthOfString:badge]);
            CGFloat dotSize = elevated ? ceil(LMSizeProgressTrack + LMStrokeFocus) : 0;
            CGFloat extra = elevated ? (dotSize + LMSpace1) : 0;
            NSRect head = NSMakeRect(x, y, w, line);
            NSRect title = head;
            title.size.width = MAX(0, w - bw - extra - LMSpace2);
            LAText(@"System pressure", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
            if (elevated && w > bw + extra) drawDot(NSMaxX(head) - bw - extra, NSMidY(head), dotSize, badgeInk);
            LAText(badge, head, LMTypeLabelSize*scale, YES, badgeInk, NSRightTextAlignment);
        }
        y += line + LMSpace2;
    }
    NSString *labels[3] = {@"CPU pressure", @"Memory pressure", @"I/O pressure"};
    double some10[3] = {[psi cpuSome10], [psi memSome10], [psi ioSome10]};
    double detailVal[3] = {[psi cpuSome60], [psi memFull10], [psi ioFull10]};
    NSString *detailTag[3] = {@"60s", @"full", @"full"};
    CGFloat rowH = line + LMSizeProgressTrack + LMSpace3;
    for (int i = 0; i < 3; i++) {
        if (draw) {
            double v = some10[i];
            NSRect textRect = NSMakeRect(x, y, w, line);
            NSRect barRect = NSMakeRect(x, y + line, w, LMSizeProgressTrack);
            if (isfinite(v)) {
                NSString *lvl = [LAPressureStats levelLabelForPercent:v] ?: @"Normal";
                NSString *valStr = nil;
                BOOL showDetail = isfinite(detailVal[i]) && (i == 0 || detailVal[i] > 0.05) && w >= LMLayoutListMin * scale;
                if (showDetail) {
                    valStr = [NSString stringWithFormat:@"%@ (%@ %@) · %@",
                        LAPercent(v), detailTag[i], LAPercent(detailVal[i]), lvl];
                } else {
                    valStr = [NSString stringWithFormat:@"%@ · %@", LAPercent(v), lvl];
                }
                BOOL elevated = v >= 5.0;
                pairWithMark(labels[i], valStr, textRect, scale,
                    pressureTextColor(v, p), elevated, elevated);
                drawProgressBar(barRect, v / 100.0, p.track, pressureBarColor(v, p));
            } else {
                pair(labels[i], @"—", textRect, scale, p.muted);
                drawProgressBar(barRect, 0.0, p.track, p.outline);
            }
        }
        y += rowH;
    }
    return y;
}
- (CGFloat)layoutPowerAndPressure:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LASystemTelemetry *tel = [sample telemetry];
    LAPowerStatus *power = [tel power];
    LAPressureStats *psi = [tel pressure];
    BOOL hasPower = [power available];
    BOOL hasPSI = [psi available];
    if (!hasPower && !hasPSI) return NSMinY(area);

    LMPalette p = LMPaletteCurrent();
    CGFloat x = NSMinX(area), y = NSMinY(area), w = NSWidth(area);
    CGFloat line = LMTypeHeadingHeight * scale;
    NSString *heading = (hasPower && hasPSI) ? @"Power, Clocks & Pressure"
        : (hasPower ? @"Power & Clocks" : @"System Pressure");
    if (draw) {
        drawRule(x, y, w, p.border);
        LAText(heading, NSMakeRect(x, y + LMSpace4, w, line),
            LMTypeHeadingSize*scale, YES, p.ink, NSLeftTextAlignment);
    }
    y += LMSpace4 + line + LMSpace2;

    if (hasPower && hasPSI && !stacked) {
        CGFloat colGap = x;
        CGFloat colW = MAX(0, floor((w - colGap) * 0.5));
        CGFloat yLeft = [self layoutPowerColumn:NSMakeRect(x, y, colW, 0) showSubheading:YES draw:draw];
        CGFloat yRight = [self layoutPressureColumn:NSMakeRect(x + colW + colGap, y, MAX(0, w - colW - colGap), 0)
            showSubheading:YES draw:draw];
        return MAX(yLeft, yRight) + LMSpace4;
    }
    if (hasPower) {
        y = [self layoutPowerColumn:NSMakeRect(x, y, w, 0) showSubheading:hasPSI draw:draw];
        if (hasPSI) y += LMSpace3;
    }
    if (hasPSI) {
        y = [self layoutPressureColumn:NSMakeRect(x, y, w, 0) showSubheading:YES draw:draw];
    }
    return y + LMSpace4;
}
- (void)drawHistory:(NSRect)box memory:(BOOL)memory {
    LAProcSampler *s = sample;
    LMPalette p = LMPaletteCurrent();
    NSUInteger n = [s historyCount];
    const double *series = memory ? [s historyMemPercent] : [s historyCpuTotal];
    LMChartRange range = LMChartMeasure(series,n);
    unsigned color = memory ? p.success : p.accentText;
    double ceiling = memory || range.maximum > 50 ? 100 : range.maximum > 25 ? 50 : 25;
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSString *title = memory ? @"Memory" : @"CPU history";
    NSString *reading = memory ? [NSString stringWithFormat:@"%@ of %@",LABytes([s memUsedBytes]),LABytes([s memTotalBytes])] :
        [NSString stringWithFormat:@"Peak %@",LAPercent(range.maximum)];
    if (NSWidth(box) < LMLayoutListMin*scale && memory) reading = LAPercent([s memUsedPercent]);
    NSRect titleRect = head;
    if (memory || n) {
        CGFloat rw = ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:reading]);
        titleRect.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    }
    LAText(title,titleRect,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
    if (memory || n) LAText(reading,head,LMTypeLabelSize*scale,YES,color,NSRightTextAlignment);
    NSRect foot = head;
    foot.origin.y = NSMaxY(box)-NSHeight(foot);
    NSRect plot = [self drawGrid:box ceiling:ceiling];
    // Keep the horizontal scale stable while the history fills.
    NSUInteger slots = LA_HISTORY_MAX;
    LMChartDraw(plot,series,n,slots,ceiling,LMRawColor(color),YES);
    if (memory && [s swapTotalBytes])
        LMChartDraw(plot,[s historySwapPercent],n,slots,100,LMRawColor(p.warning),NO);
    if (!memory && expanded) {
        double kernel[LA_HISTORY_MAX];
        for (NSUInteger i=0;i<n;i++) kernel[i] = [s historyCpuSys][i]+[s historyCpuIO][i];
        LMChartDraw(plot,kernel,n,slots,ceiling,LMRawColor(p.warning),YES);
        LMChartDraw(plot,[s historyCpuIO],n,slots,ceiling,LMRawColor(p.success),YES);
    }
    NSString *caption = n ? [NSString stringWithFormat:@"%lu sample%@",(unsigned long)n,n==1 ? @"" : @"s"] : @"Measuring…";
    NSString *last = [NSString stringWithFormat:@"Mean %@",LAPercent(range.mean)];
    if (memory) {
        caption = [NSString stringWithFormat:@"%@ used",LAPercent([s memUsedPercent])];
        last = [s swapTotalBytes] ? [NSString stringWithFormat:@"Swap %@",LAPercent([s swapUsedPercent])] : @"No swap";
    }
    NSRect capRect = foot;
    if (memory || n) {
        CGFloat lw = ceil([LMFont(LMTypeCaptionSize*scale, NO) widthOfString:last]);
        capRect.size.width = MAX(0, NSWidth(foot) - lw - LMSpace2);
    }
    LAText(caption,capRect,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
    if (memory || n) LAText(last,foot,LMTypeCaptionSize*scale,NO,memory ? p.warning : p.muted,NSRightTextAlignment);
}
- (CGFloat)layoutOverviewTelemetryStrip:(NSRect)area draw:(BOOL)draw {
    NSArray *segs = [self overviewTelemetrySegments];
    if (![segs count]) return NSMinY(area);
    LMPalette p = LMPaletteCurrent();
    CGFloat x = NSMinX(area), y = NSMinY(area), w = NSWidth(area);
    CGFloat rowH = LMTypeBodyHeight * scale;
    if (draw && w > 0) {
        drawRule(x, y, w, p.border);
        CGFloat textY = y + LMSpace1;
        NSString *sep = @"  ·  ";
        CGFloat fontSize = LMTypeLabelSize * scale;
        CGFloat sepW = measureTextWidth(sep, fontSize, NO);
        CGFloat dotSize = ceil(LMSizeProgressTrack + LMStrokeFocus);
        CGFloat totalW = 0;
        for (NSUInteger i = 0; i < [segs count]; i++) {
            NSDictionary *seg = [segs objectAtIndex:i];
            BOOL dot = [[seg objectForKey:@"dot"] boolValue];
            if (i > 0) totalW += sepW;
            if (dot) totalW += dotSize + LMSpace1;
            totalW += measureTextWidth([seg objectForKey:@"text"], fontSize, dot);
        }
        if (totalW > w) {
            fontSize = LMTypeCaptionSize * scale;
            sepW = measureTextWidth(sep, fontSize, NO);
        }
        CGFloat cx = x;
        for (NSUInteger i = 0; i < [segs count]; i++) {
            NSDictionary *seg = [segs objectAtIndex:i];
            NSString *txt = [seg objectForKey:@"text"];
            unsigned col = [[seg objectForKey:@"color"] unsignedIntValue];
            BOOL dot = [[seg objectForKey:@"dot"] boolValue];
            CGFloat txtW = measureTextWidth(txt, fontSize, dot);
            CGFloat itemW = txtW + (dot ? dotSize + LMSpace1 : 0);
            CGFloat need = (i > 0 ? sepW : 0) + itemW;
            if (cx + need > x + w) {
                if (i == 0) {
                    if (dot && w > dotSize + LMSpace1) {
                        drawDot(cx, textY + rowH * 0.5, dotSize, col);
                        cx += dotSize + LMSpace1;
                    }
                    LAText(txt, NSMakeRect(cx, textY, MAX(0, x + w - cx), rowH),
                        fontSize, dot, col, NSLeftTextAlignment);
                }
                break;
            }
            if (i > 0) {
                LAText(sep, NSMakeRect(cx, textY, sepW, rowH), fontSize, NO, p.muted, NSLeftTextAlignment);
                cx += sepW;
            }
            if (dot) {
                drawDot(cx, textY + rowH * 0.5, dotSize, col);
                cx += dotSize + LMSpace1;
            }
            LAText(txt, NSMakeRect(cx, textY, txtW, rowH), fontSize, dot, col, NSLeftTextAlignment);
            cx += txtW;
        }
    }
    return y + LMSpace1 + rowH + LMSpace2;
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    if (scale <= 0) scale = 1;
    LMPalette p = LMPaletteCurrent();
    CGFloat pad = LMPageInset(width), w = MAX(0, width - 2*pad);
    if (w <= 0) return LMSpace4;
    CGFloat graph = (expanded ? 6 : 4)*LMSizeControl*scale+2*LMSpace2;
    CGFloat ring = LMLayoutListMin*scale;
    BOOL wide = w >= 3*ring+2*pad, stacked = w < 2*ring+pad;
    CGFloat y = LMSpace4;
    if (!expanded && stacked) {
        NSString *text = [NSString stringWithFormat:@"CPU %@   ·   Memory %@",
            [sample historyCount] ? LAPercent([sample cpuTotalPercent]) : @"—",LAPercent([sample memUsedPercent])];
        if (draw) LAText(text,NSMakeRect(pad,LMSpace2,w,LMTypeBodyHeight*scale),
            LMTypeLabelSize*scale,YES,p.ink,NSLeftTextAlignment);
        return 2*LMSpace2+LMTypeBodyHeight*scale;
    }
    if (wide || expanded) {
        CGFloat rh = wide ? graph : 3*LMSizeControl*scale;
        if (draw) [self drawRing:NSMakeRect(pad,y,wide ? ring : w,rh)];
        if (wide) w = MAX(0, w - (ring+pad));
        else y += rh+pad;
    }
    NSUInteger cols = stacked ? 1 : 2;
    NSRect area = NSMakeRect(pad+(wide ? ring+pad : 0),y,w,stacked ? graph*2+pad : graph);
    if (draw) for (int i=0;i<2;i++)
        [self drawHistory:LMGridCell(area,cols,2/cols,i,pad) memory:i==1];
    if (!expanded) {
        CGFloat fullW = MAX(0, width - 2*pad);
        if ([[self overviewTelemetrySegments] count]) {
            return [self layoutOverviewTelemetryStrip:NSMakeRect(pad, NSMaxY(area) + LMSpace2, fullW, 0) draw:draw];
        }
        return NSMaxY(area) + LMSpace4;
    }
    y = NSMaxY(area)+LMSpace4;

    w = MAX(0, width - 2*pad);
    // Section A: GPUs
    y = [self layoutGPUs:NSMakeRect(pad,y,w,0) stacked:stacked draw:draw];
    // Section B: Thermals & Fans
    y = [self layoutThermals:NSMakeRect(pad,y,w,0) stacked:stacked draw:draw];
    // Section C: Disk I/O & Network
    y = [self layoutThroughput:NSMakeRect(pad,y,w,0) stacked:stacked draw:draw];
    // Section D: Power, Clocks & System Pressure
    y = [self layoutPowerAndPressure:NSMakeRect(pad,y,w,0) stacked:stacked draw:draw];
    // Section E: Processor, Per-Core Activity & System Breakdown
    CGFloat line = LMTypeHeadingHeight*scale;
    if (draw) {
        drawRule(pad, y, w, p.border);
        LAText([sample cpuModel],NSMakeRect(pad,y+LMSpace4,w,line),LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
        NSString *host = [NSString stringWithFormat:@"%@   ·   %@",[sample hostname],[sample kernelRelease]];
        LAText(host,NSMakeRect(pad,y+LMSpace4+line,w,line),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
    }
    y += LMSpace4 + 2*line + LMSpace4;
    NSUInteger count = [sample coreCount], histCount = [sample historyCount];
    CGFloat colGap = LMSpace4, rowGap = LMSpace3;
    BOOL hasCoreHist = histCount >= 2 && count > 0 && [sample historyForCoreAtIndex:0] != NULL;
    if (hasCoreHist) {
        if ((w + colGap) >= 5 * (110 * scale + colGap)) {
            cols = MIN(6, (NSUInteger)floor((w + colGap) / (110 * scale + colGap)));
        } else {
            cols = MAX(1, MIN(4, (NSUInteger)floor((w + pad) / (LMLayoutNavigationMin * scale + pad))));
        }
    } else {
        cols = MAX(1, MIN(6, (NSUInteger)floor((w + pad) / (LMLayoutNavigationMin * scale + pad))));
    }
    CGFloat cellW = cols > 0 ? ((w + colGap) / cols - colGap) : 0;
    BOOL useSparklines = hasCoreHist && cellW >= 72 * scale;
    NSUInteger rows = count ? (count + cols - 1) / cols : 0;
    CGFloat sparkH = ceil(LMSizeControl * 1.15 * scale);
    CGFloat cellH = useSparklines ? (line + LMSpace1 + sparkH) : (line + LMSizeProgressTrack);
    CGFloat gridH = rows ? (rows * cellH + (rows - 1) * rowGap) : 0;
    if (draw && count > 0) {
        CGFloat dx = (w + colGap) / cols;
        for (NSUInteger i = 0; i < count; i++) {
            NSUInteger col = i % cols, row = i / cols;
            CGFloat cx = round(col * dx);
            CGFloat cw = MAX(0, round((col + 1) * dx) - cx - colGap);
            CGFloat cy = y + row * (cellH + rowGap);
            double value = [sample corePercentAtIndex:i];
            NSRect headRect = NSMakeRect(pad + cx, cy, cw, line);
            pair([NSString stringWithFormat:@"CPU %lu", (unsigned long)i],
                histCount ? LAPercent(value) : @"—", headRect, scale, p.ink);
            const double *coreHist = useSparklines ? [sample historyForCoreAtIndex:i] : NULL;
            if (useSparklines && coreHist != NULL) {
                NSRect sparkBox = NSMakeRect(pad + cx, cy + line + LMSpace1, cw, sparkH);
                drawRule(NSMinX(sparkBox), NSMinY(sparkBox), NSWidth(sparkBox), p.border);
                drawRule(NSMinX(sparkBox), NSMaxY(sparkBox) - LMStrokeRule, NSWidth(sparkBox), p.border);
                NSRect plot = NSMakeRect(NSMinX(sparkBox) + LMStrokeFocus, NSMinY(sparkBox) + LMStrokeRule,
                    MAX(0, NSWidth(sparkBox) - 2 * LMStrokeFocus),
                    MAX(0, NSHeight(sparkBox) - 2 * LMStrokeRule));
                LMChartDraw(plot, coreHist, histCount, LA_HISTORY_MAX, 100.0, LMRawColor(p.accentText), YES);
            } else {
                NSRect bar = NSMakeRect(pad + cx, cy + line, cw, LMSizeProgressTrack);
                drawProgressBar(bar, isfinite(value) ? (value / 100.0) : 0.0, p.track, p.accentText);
            }
        }
    }
    y += gridH + LMSpace4;
    cols = w >= 4*ring+3*pad ? 4 : stacked ? 1 : 2;
    NSArray *data = [self breakdown];
    rows = [data count]/(2*cols);
    area = NSMakeRect(pad,y,w,rows*line);
    if (draw) for (NSUInteger i=0;i<rows*cols;i++) {
        NSRect cell = LMGridCell(area,cols,rows,(i%rows)*cols+i/rows,0);
        cell.size.width = MAX(0, cell.size.width - LMSpace4);
        pair([data objectAtIndex:2*i],[data objectAtIndex:2*i+1],cell,scale,p.ink);
    }
    return NSMaxY(area)+pad;
}
- (CGFloat)heightForWidth:(CGFloat)width { return [self layoutWidth:width draw:NO]; }
- (void)drawRect:(NSRect)dirty {
    LAFill([self bounds],LMPaletteCurrent().canvas);
    if (sample) [self layoutWidth:NSWidth([self bounds]) draw:YES];
    [self drawFocus];
}
@end

static BOOL inspectorWrapsKey(NSString *key) {
    return [key isEqual:@"Executable"] || [key isEqual:@"Working directory"] ||
        [key isEqual:@"Command"] || [key isEqual:@"Member PIDs"] ||
        [key isEqual:@"Note"] || [key isEqual:@"Power mix"];
}

@implementation LAInspector
- (void)dealloc { [fields release]; [super dealloc]; }
- (NSString *)accessibilityLabel {
    return fields ? [fields componentsJoinedByString:@" "] : @"Select a process to see details";
}
- (void)update:(LAProcessEntry *)entry detail:(LAProcessDetail *)detail scale:(CGFloat)textScale {
    scale = textScale > 0 ? textScale : 1;
    [fields release]; fields = nil;
    if (entry && [entry isGroup]) {
        NSUInteger memberCount = [entry groupMemberCount];
        NSMutableArray *list = [NSMutableArray arrayWithObjects:
            [entry name] ?: @"",
            [NSString stringWithFormat:@"App group   ·   %lu processes", (unsigned long)memberCount],
            @"Processes", [NSString stringWithFormat:@"%lu", (unsigned long)memberCount],
            @"Total CPU", LAPercent([entry cpuPercent]),
            @"CPU time", [entry formattedCPUTime] ?: @"—",
            @"Power", [entry formattedPowerDetail] ?: @"—", nil];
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
            @"Swap", LABytes([entry swapBytes]),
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
        fields = [list copy];
    } else if (entry) {
        NSString *io = [detail hasIOStats] ? [NSString stringWithFormat:@"%@ / %@",
            LABytes([detail ioReadBytes]),LABytes([detail ioWriteBytes])] : @"—";
        NSMutableArray *list = [NSMutableArray arrayWithObjects:
            [entry name] ?: @"",
            [NSString stringWithFormat:@"PID %d   ·   %@",[entry pid],[entry stateLabel] ?: @""],
            @"User",[entry user] ?: @"—",
            @"Parent PID",[NSString stringWithFormat:@"%d",[entry ppid]],
            @"CPU",LAPercent([entry cpuPercent]),
            @"CPU time",[entry formattedCPUTime] ?: @"—",
            @"Power",[entry formattedPowerDetail] ?: @"—",nil];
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
            @"Swap",LABytes([entry swapBytes]),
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
                drv = [NSString stringWithFormat:@"%@ · %@", drv, formatEngineTime([detail gpuEngineSeconds])];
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
        fields = [list copy];
    }
    [self setNeedsDisplay:YES];
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    if (scale <= 0) scale = 1;
    LMPalette p = LMPaletteCurrent();
    CGFloat y = LMSpace4, x = LMSpace4, w = MAX(0, width - 2*x);
    CGFloat h = LMTypeBodyHeight*scale;
    if (w <= 0) return y + LMSpace4;
    if (!fields && draw) LAText(@"Select a process",NSMakeRect(x,y,w,h),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
    NSUInteger count = [fields count];
    for (NSUInteger i=0; i+1<count; i+=2) {
        NSString *key = [fields objectAtIndex:i], *value = [fields objectAtIndex:i+1];
        NSRect line = NSMakeRect(x,y,w,h);
        if (!i) {
            if (draw) {
                LAText(key,line,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
                LAText(value,NSOffsetRect(line,0,h),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
            }
            y += 2*h+LMSpace3;
        } else if (inspectorWrapsKey(key) || [LMFont(LMTypeLabelSize*scale,NO) widthOfString:
                   [key stringByAppendingString:value]]+LMSpace3 > w) {
            if (draw) LAText(key,line,LMTypeLabelSize*scale,YES,p.muted,NSLeftTextAlignment);
            y += h;
            NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
            BOOL wordWrap = [key isEqual:@"Note"] || [key isEqual:@"Member PIDs"] || [key isEqual:@"Power mix"];
            [style setLineBreakMode:wordWrap ? NSLineBreakByWordWrapping : NSLineBreakByCharWrapping];
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,NO),
                NSFontAttributeName,LMRawColor(p.ink),NSForegroundColorAttributeName,style,NSParagraphStyleAttributeName,nil];
            CGFloat height = ceil(NSHeight([value boundingRectWithSize:NSMakeSize(w,CGFLOAT_MAX)
                options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs]));
            if (draw) [value drawInRect:NSMakeRect(x,y,w,height) withAttributes:attrs];
            y += height+LMSpace3;
        } else {
            if (draw) pair(key,value,line,scale,p.ink);
            y += h;
        }
        BOOL nextStartsWrapped = (i + 2 < count) && !inspectorWrapsKey(key) &&
            inspectorWrapsKey([fields objectAtIndex:i + 2]);
        if ([key isEqual:@"CPU time"] || [key isEqual:@"Swap"] || nextStartsWrapped) {
            y += LMSpace2;
        }
    }
    return y+LMSpace4;
}
- (CGFloat)heightForWidth:(CGFloat)width { return [self layoutWidth:width draw:NO]; }
- (void)drawRect:(NSRect)dirty {
    LAFill([self bounds],LMPaletteCurrent().windowBg);
    [self layoutWidth:NSWidth([self bounds]) draw:YES];
    [self drawFocus];
}
@end

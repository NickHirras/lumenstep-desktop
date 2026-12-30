// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenLayout.h"

NSMutableArray *LASpoken;
NSString *const LASectionNames[LASectionCount] =
    {@"Summary",@"Processor",@"Memory",@"Graphics",@"Temperatures & Fans",@"Disk",@"Network",@"Power"};

static void drawRule(CGFloat x, CGFloat y, CGFloat w, unsigned color) {
    if (w > 0) LAFill(NSMakeRect(x, round(y), w, LMStrokeRule), color);
}

static void drawProgressBar(NSRect bar, double fraction, unsigned trackColor, unsigned fillColor) {
    if (NSWidth(bar) <= 0 || NSHeight(bar) <= 0) return;
    CGFloat rad = NSHeight(bar) * 0.5;
    LARound(bar, rad, trackColor, 1);
    double clamped = isfinite(fraction) ? MIN(1.0, MAX(0.0, fraction)) : 0.0;
    if (clamped > 0.0) {
        NSRect fillBar = bar;
        fillBar.size.width = MIN(NSWidth(bar), MAX(NSHeight(bar), NSWidth(bar) * clamped));
        LARound(fillBar, rad, fillColor, 1);
    }
}

static void drawChart(NSRect plot, const double *values, NSUInteger count, NSUInteger capacity,
                      double maximum, unsigned color, BOOL filled) {
    [[LMScene composing] addChart:plot values:values count:count capacity:capacity maximum:maximum
        color:color filled:filled];
}

static void drawDot(CGFloat x, CGFloat midY, CGFloat diameter, unsigned color) {
    if (diameter <= 0) return;
    [[LMScene composing] addOval:NSMakeRect(round(x), round(midY - diameter * 0.5), diameter, diameter)
        color:color filled:YES];
}

static void drawSwatch(CGFloat x, CGFloat midY, CGFloat width, CGFloat height, unsigned color) {
    if (width <= 0 || height <= 0) return;
    NSRect sw = NSMakeRect(round(x), round(midY - height * 0.5), width, height);
    LARound(sw, height * 0.5, color, 1);
}

static void pair(NSString *name, NSString *value, NSRect r, CGFloat scale, unsigned ink) {
    if (NSWidth(r) <= 0 || NSHeight(r) <= 0) return;
    NSString *val = value ?: @"—";
    if (LASpoken) { [LASpoken addObject:[NSString stringWithFormat:@"%@ %@",name,val]]; return; }
    CGFloat w = ceil(LMSceneTextWidth(val,LMTypeLabelSize*scale,NO));
    NSRect key = r;
    key.size.width = MAX(0,NSWidth(r)-w-LMSpace2);
    LAText(name,key,LMTypeLabelSize*scale,NO,LMPaletteCurrent().muted,NSLeftTextAlignment);
    LAText(val,r,LMTypeLabelSize*scale,NO,ink,NSRightTextAlignment);
}

static void pairWithMark(NSString *name, NSString *value, NSRect r, CGFloat scale,
                         unsigned ink, BOOL boldValue, BOOL showDot) {
    if (NSWidth(r) <= 0 || NSHeight(r) <= 0) return;
    NSString *val = value ?: @"—";
    if (LASpoken) { [LASpoken addObject:[NSString stringWithFormat:@"%@ %@",name,val]]; return; }
    CGFloat w = ceil(LMSceneTextWidth(val,LMTypeLabelSize*scale,boldValue));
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

static CGFloat measureTextWidth(NSString *text, CGFloat size, BOOL bold) {
    if (![text length]) return 0;
    NSSize whole;
    LMSceneFit(text, CGFLOAT_MAX, size, bold, &whole);
    return ceil(whole.width) + 2;
}

static void drawSeriesLegend(NSRect foot, CGFloat leftUsed, CGFloat scale,
                             NSString *firstLabel, unsigned firstColor,
                             NSString *secondLabel, unsigned secondColor) {
    if (NSWidth(foot) <= 0 || LASpoken) return;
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

static void ringSegment(NSPoint center, CGFloat radius, CGFloat thickness,
                        double start, double end, unsigned color) {
    if (end <= start) return;
    [[LMScene composing] addArc:center radius:radius width:thickness
        from:start*3.6-90 to:MIN(end,100)*3.6-90 color:color];
}

@implementation LAReadout
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
LM_SCENE_VIEW(scene)
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) scene = [[LMScene alloc] initWithView:self];
    return self;
}
- (void)dealloc { [scene forgetView]; [scene release]; [super dealloc]; }
- (unsigned)background { return LMPaletteCurrent().canvas; }
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw { return 0; }
// Called at every reading. Composing has laid out the same width already.
- (CGFloat)heightForWidth:(CGFloat)width {
    if (width != laidWidth) { laidHeight = [self layoutWidth:width draw:NO]; laidWidth = width; }
    return laidHeight;
}
- (void)composeScene:(LMScene *)into inRect:(NSRect)visible {
    [into setBackground:[self background]];
    CGFloat width = NSWidth([self bounds]);
    laidHeight = [self layoutWidth:width draw:YES];
    laidWidth = width;
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow])
        LAFill(NSMakeRect(NSMinX(visible),NSMinY(visible),LMStrokeFocus,NSHeight(visible)),LMPaletteCurrent().accentFocus);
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

// The kernel's count of slowdowns, as Power has it.
static NSDictionary *heatRow(LAProcSampler *sample) {
    for (NSDictionary *row in LAPowerRows(sample,NO))
        if ([[row objectForKey:@"k"] isEqual:@"Slowed by heat"]) return row;
    return nil;
}

NSString *LASectionHeadline(LAProcSampler *s, LASection section, BOOL fahrenheit) {
    LASystemTelemetry *tel = [s telemetry];
    LAGPU *gpu;
    switch (section) {
        case LAProcessor: return s ? LAMeasured(s,[s cpuTotalPercent]) : nil;
        case LAMemory: return s ? LAPercent([s memUsedPercent]) : nil;
        case LAGraphics:
            gpu = [[s gpus] count] ? [[s gpus] objectAtIndex:0] : nil;
            return !gpu ? nil : [gpu suspended] ? @"Suspended" : LAGPUReading(gpu,NO);
        case LATemperatures: return [s needs] & LANeedTemperatures && isfinite([tel headlineCPUTempCelsius])
            ? LATemp([tel headlineCPUTempCelsius],fahrenheit) : nil;
        case LADisk: return ![[tel disk] available] ? nil : LARate(MAX(0,isfinite([[tel disk] readBytesPerSec]) ?
            [[tel disk] readBytesPerSec] : 0)+MAX(0,isfinite([[tel disk] writeBytesPerSec]) ? [[tel disk] writeBytesPerSec] : 0));
        case LANetwork: return ![[tel network] available] ? nil : LARate(MAX(0,isfinite([[tel network] rxBytesPerSec]) ?
            [[tel network] rxBytesPerSec] : 0)+MAX(0,isfinite([[tel network] txBytesPerSec]) ? [[tel network] txBytesPerSec] : 0));
        case LAPower: return !([s needs] & LANeedPower) ? nil :
            isfinite([[tel power] headlinePowerWatts]) ? [LAPowerStatus formatWatts:[[tel power] headlinePowerWatts]] : nil;
        default: return nil;
    }
}

@interface LAStats ()
- (NSRect)drawGrid:(NSRect)box topLabel:(NSString *)topLabel bottomLabel:(NSString *)bottomLabel;
- (NSRect)drawGrid:(NSRect)box ceiling:(double)ceiling unitLabel:(NSString *)unitLabel;
@end

@implementation LAStats
- (id)initWithSection:(LASection)which {
    if ((self = [super initWithFrame:NSZeroRect])) { section = which; scale = 1; }
    return self;
}
- (BOOL)acceptsFirstResponder { return NO; }    // The page takes the keys.
- (void)dealloc { [sample release]; [super dealloc]; }
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale fahrenheit:(BOOL)fahrenheit {
    [snapshot retain]; [sample release]; sample = snapshot;
    scale = textScale > 0 ? textScale : 1;
    useFahrenheit = fahrenheit;
    laidWidth = -1;
    [scene update];
}
- (void)setOneLine:(BOOL)flag {
    if (oneLine == flag) return;
    oneLine = flag;
    laidWidth = -1;
    [scene update];
}
- (CGFloat)openHeightForWidth:(CGFloat)width {
    BOOL line = oneLine;
    oneLine = NO;
    CGFloat height = [self layoutWidth:width draw:NO];
    oneLine = line;
    return height;
}
- (void)setSlowed:(BOOL)flag { slowed = flag; }
- (LAProcSampler *)sample { return sample; }
- (unsigned)background { return oneLine ? LMPaletteCurrent().windowBg : LMPaletteCurrent().canvas; }
- (NSString *)accessibilityLabel {
    if (section == LASummary) {
        if (oneLine) return LACompactSummary(sample);
        NSString *label = LAStatsLabel(sample,useFahrenheit,NO);
        return slowed ? [label stringByAppendingString:@" Slowed by heat now."] : label;
    }
    if (!sample) return @"Reading system activity…";
    NSMutableArray *outer = LASpoken;
    LASpoken = [NSMutableArray array];
    [self layoutWidth:MAX(NSWidth([self bounds]),LMLayoutListMin) draw:YES];
    NSString *texts = [LASpoken componentsJoinedByString:@", "];
    LASpoken = outer;
    NSUInteger n = [sample historyCount];
    return [NSString stringWithFormat:@"%@. %@. Last %lu reading%@.",LASectionNames[section],texts,
        (unsigned long)n,n == 1 ? @"" : @"s"];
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
    LAText(LAMeasured(sample,[sample cpuTotalPercent]),center,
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
        LARound(swatch,LMSizeProgressTrack*0.5,colors[i],1);
        pair(names[i],LAMeasured(sample,values[i]),line,scale,p.ink);
    }
}
- (NSRect)drawGrid:(NSRect)box topLabel:(NSString *)topLabel bottomLabel:(NSString *)bottomLabel {
    LMPalette p = LMPaletteCurrent();
    if (NSWidth(box) <= 0 || NSHeight(box) <= 0 || LASpoken) return NSZeroRect;
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSRect foot = NSOffsetRect(head,0,NSHeight(box)-NSHeight(head));
    CGFloat topW = [topLabel length] ? ceil(LMSceneTextWidth(topLabel, LMTypeCaptionSize*scale, NO)) : 0;
    CGFloat botW = [bottomLabel length] ? ceil(LMSceneTextWidth(bottomLabel, LMTypeCaptionSize*scale, NO)) : 0;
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
    NSString *reading = LAGPUReading(gpu,memory);
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSRect title = head;
    title.size.width = MAX(0, title.size.width - (ceil(LMSceneTextWidth(reading,LMTypeLabelSize*scale,YES))+LMSpace2));
    LAText(memory ? @"VRAM" : @"Utilization",title,LMTypeLabelSize*scale,YES,p.ink,NSLeftTextAlignment);
    LAText(reading,head,LMTypeLabelSize*scale,YES,color,NSRightTextAlignment);
    NSRect foot = NSOffsetRect(head,0,NSHeight(box)-NSHeight(head));
    NSRect plot = [self drawGrid:box ceiling:100];
    drawChart(plot,series,n,LA_HISTORY_MAX,100, color, YES);
    LAText(LAGPUCaption(gpu,memory,n),foot,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
}
- (CGFloat)layoutGPUs:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat y = NSMinY(area), line = LMTypeHeadingHeight*scale;
    CGFloat graph = 4*LMSizeControl*scale, gap = NSMinX(area);
    if (![[sample gpus] count]) {
        if (draw) LAText(LAMissing(sample,LANeedGraphics,@"GPU metrics"),NSMakeRect(gap,y,NSWidth(area),line),
            LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
        return y+line+LMSpace4;
    }
    for (LAGPU *gpu in [sample gpus]) {
        NSRect heading = NSMakeRect(gap,y,NSWidth(area),line);
        NSString *state = [gpu suspended] ? @"Suspended" : @"";
        NSRect name = heading;
        if ([state length]) name.size.width = MAX(0, name.size.width - (ceil(LMSceneTextWidth(state,LMTypeLabelSize*scale,NO))+LMSpace2));
        NSString *title = LAGPUTitle(gpu);
        BOOL wrap = LMSceneTextWidth(title,LMTypeHeadingSize*scale,YES)>NSWidth(name);
        if (draw) {
            LAText(wrap ? [gpu name] : title,name,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
            LAText(state,heading,LMTypeLabelSize*scale,NO,p.muted,NSRightTextAlignment);
        }
        if (wrap && [[gpu model] length]) {
            y += line;
            if (draw) LAText([gpu model],NSOffsetRect(heading,0,line),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
        }
        y += line+LMSpace1;
        NSString *hwLine = LAGPULine(gpu, useFahrenheit);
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
    NSDictionary *heat = heatRow(sample);
    if (heat) {
        // The count alone does not tell whether it is happening.
        if (draw) pairWithMark([heat objectForKey:@"k"],slowed ? [@"Now · " stringByAppendingString:[heat objectForKey:@"v"]]
            : [heat objectForKey:@"v"],NSMakeRect(x,y,w,line),scale,slowed ? p.warning : p.ink,slowed,slowed);
        y += line + LMSpace2;
    }

    LASystemTelemetry *tel = [sample telemetry];
    NSArray *temps = [tel temperatures];
    NSArray *fans = [tel fans];
    if (![temps count] && ![fans count]) {
        if (draw) LAText(LAMissing(sample,LANeedTemperatures,@"Thermal sensors"), NSMakeRect(x, y, w, line),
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
            NSString *reading = LAThermalReading(sample,useFahrenheit);
            CGFloat rw = ceil(LMSceneTextWidth(reading,LMTypeLabelSize*scale,YES));
            NSRect title = head;
            title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
            LAText(@"Temperature history", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
            LAText(reading, head, LMTypeLabelSize*scale, YES, p.accentText, NSRightTextAlignment);

            double ceilingC = LAThermalCeiling(sample);
            NSString *topLbl = LAThermalTop(ceilingC,useFahrenheit);
            NSString *botLbl = useFahrenheit ? @"32°F" : @"0°C";
            NSRect plot = [self drawGrid:box topLabel:topLbl bottomLabel:botLbl];
            drawChart(plot, cpuHist, n, LA_HISTORY_MAX, ceilingC, p.accentText, YES);
            drawChart(plot, gpuHist, n, LA_HISTORY_MAX, ceilingC, p.warning, NO);

            NSRect foot = NSMakeRect(x, NSMaxY(box) - line, w, line);
            NSString *caption = LAThermalCaption(sample,useFahrenheit);
            BOOL hasGPUSeries = gpuRange.count > 0 || isfinite(headGPU);
            CGFloat capW = ceil(LMSceneTextWidth(caption,LMTypeCaptionSize*scale,NO));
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
                    pair([t label] ?: @"Sensor", LATempValue(t,useFahrenheit), textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                } else if (isfinite([t celsius])) {
                    LASensorAlert alert = [t alertLevel];
                    pairWithMark([t label] ?: @"Sensor", LATempValue(t,useFahrenheit), textRect, scale,
                        alertTextColor(alert, p), alert != LASensorNormal, alert != LASensorNormal);
                    double crit = (isfinite([t critCelsius]) && [t critCelsius] > 20.0) ? [t critCelsius] : 100.0;
                    drawProgressBar(barRect, [t celsius] / crit, p.track, alertBarColor(alert, p));
                } else {
                    pair([t label] ?: @"Sensor", LATempValue(t,useFahrenheit), textRect, scale, p.muted);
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
                    pair([f label] ?: @"Fan", LAFanValue(f), textRect, scale, p.muted);
                    drawProgressBar(barRect, 0.0, p.track, p.outline);
                } else if (isfinite([f rpm])) {
                    unsigned long long r = (unsigned long long)llround(MAX(0.0, [f rpm]));
                    pair([f label] ?: @"Fan", LAFanValue(f), textRect, scale, r == 0 ? p.muted : p.ink);
                    double frac = isfinite([f pwmPercent]) ? ([f pwmPercent] / 100.0) : ([f rpm] / 5000.0);
                    drawProgressBar(barRect, frac, p.track, p.accentText);
                } else {
                    pair([f label] ?: @"Fan", LAFanValue(f), textRect, scale, p.muted);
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
        LAText(LAMissing(sample,LANeedDisk,@"Disk metrics"), foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
        return;
    }
    NSString *reading = LADiskReading(disk);
    CGFloat rw = ceil(LMSceneTextWidth(reading,LMTypeLabelSize*scale,YES));
    NSRect title = head;
    title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    LAText(@"Disk I/O", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
    LAText(reading, head, LMTypeLabelSize*scale, YES, p.accentText, NSRightTextAlignment);

    const double *rSeries = [disk historyReadBytesPerSec];
    const double *wSeries = [disk historyWriteBytesPerSec];
    double ceiling = LADiskCeiling(sample);
    NSRect plot = [self drawGrid:box ceiling:ceiling unitLabel:LARate(ceiling)];
    drawChart(plot, rSeries, n, LA_HISTORY_MAX, ceiling, p.accentText, YES);
    drawChart(plot, wSeries, n, LA_HISTORY_MAX, ceiling, p.warning, NO);

    NSString *caption = LADiskCaption(disk);
    CGFloat capW = ceil(LMSceneTextWidth(caption,LMTypeCaptionSize*scale,NO));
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
        LAText(@"Throughput", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
        LAText(@"—", head, LMTypeLabelSize*scale, YES, p.muted, NSRightTextAlignment);
        [self drawGrid:box ceiling:256.0 * 1024.0 unitLabel:LARate(256.0 * 1024.0)];
        LAText(LAMissing(sample,LANeedNetwork,@"Network metrics"), foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
        return;
    }
    NSString *reading = LANetworkReading(net);
    CGFloat rw = ceil(LMSceneTextWidth(reading,LMTypeLabelSize*scale,YES));
    NSRect title = head;
    title.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    LAText(@"Throughput", title, LMTypeLabelSize*scale, YES, p.ink, NSLeftTextAlignment);
    LAText(reading, head, LMTypeLabelSize*scale, YES, p.success, NSRightTextAlignment);

    const double *rxSeries = [net historyRxBytesPerSec];
    const double *txSeries = [net historyTxBytesPerSec];
    double ceiling = LANetworkCeiling(sample);
    NSRect plot = [self drawGrid:box ceiling:ceiling unitLabel:LARate(ceiling)];
    drawChart(plot, rxSeries, n, LA_HISTORY_MAX, ceiling, p.success, YES);
    drawChart(plot, txSeries, n, LA_HISTORY_MAX, ceiling, p.accentText, NO);

    NSString *caption = LANetworkCaption(net);
    CGFloat capW = ceil(LMSceneTextWidth(caption,LMTypeCaptionSize*scale,NO));
    LAText(caption, foot, LMTypeCaptionSize*scale, NO, p.muted, NSLeftTextAlignment);
    drawSeriesLegend(foot, capW, scale, @"Rx", p.success, @"Tx", p.accentText);
}
- (CGFloat)layoutPowerColumn:(NSRect)col draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat x = NSMinX(col), y = NSMinY(col), w = NSWidth(col);
    CGFloat line = LMTypeHeadingHeight * scale;
    NSArray *rows = LAPowerRows(sample,useFahrenheit);
    for (NSDictionary *r in rows) {
        if (draw) {
            BOOL dot = [[r objectForKey:@"dot"] boolValue];
            unsigned ink = alertTextColor([[r objectForKey:@"level"] intValue], p);
            pairWithMark([r objectForKey:@"k"], [r objectForKey:@"v"],
                NSMakeRect(x, y, w, line), scale, ink, dot, dot);
        }
        y += line;
    }
    return y;
}
- (CGFloat)layoutPressureColumn:(NSRect)col draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    LAPressureStats *psi = [[sample telemetry] pressure];
    CGFloat x = NSMinX(col), y = NSMinY(col), w = NSWidth(col);
    CGFloat line = LMTypeHeadingHeight * scale;
    double peak = [psi peakSome10];
    if (draw) {
        NSString *badge = [psi summaryLabel] ?: @"Normal";
        BOOL elevated = isfinite(peak) && peak >= 5.0;
        unsigned badgeInk = pressureTextColor(peak, p);
        CGFloat bw = ceil(LMSceneTextWidth(badge,LMTypeLabelSize*scale,YES));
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
    double some10[3] = {[psi cpuSome10], [psi memSome10], [psi ioSome10]};
    NSArray *rows = LAPressureRows(sample, w >= LMLayoutListMin * scale);
    CGFloat rowH = line + LMSizeProgressTrack + LMSpace3;
    for (int i = 0; i < 3; i++) {
        if (draw) {
            double v = some10[i];
            NSRect textRect = NSMakeRect(x, y, w, line);
            NSRect barRect = NSMakeRect(x, y + line, w, LMSizeProgressTrack);
            NSString *label = [[rows objectAtIndex:i] objectForKey:@"k"];
            NSString *value = [[rows objectAtIndex:i] objectForKey:@"v"];
            if (isfinite(v)) {
                BOOL elevated = v >= 5.0;
                pairWithMark(label, value, textRect, scale,
                    pressureTextColor(v, p), elevated, elevated);
                drawProgressBar(barRect, v / 100.0, p.track, pressureBarColor(v, p));
            } else {
                pair(label, value, textRect, scale, p.muted);
                drawProgressBar(barRect, 0.0, p.track, p.outline);
            }
        }
        y += rowH;
    }
    return y;
}
- (void)drawHistory:(NSRect)box memory:(BOOL)memory {
    LAProcSampler *s = sample;
    LMPalette p = LMPaletteCurrent();
    NSUInteger n = [s historyCount];
    const double *series = memory ? [s historyMemPercent] : [s historyCpuTotal];
    unsigned color = memory ? p.success : p.accentText;
    double ceiling = LAHistoryCeiling(s,memory);
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSDictionary *texts = LAHistoryTexts(s,memory,NSWidth(box) < LMLayoutListMin*scale);
    NSString *title = section == LAMemory ? @"Memory history" : [texts objectForKey:@"title"], *reading = [texts objectForKey:@"reading"];
    NSRect titleRect = head;
    if (reading) {
        CGFloat rw = ceil(LMSceneTextWidth(reading,LMTypeLabelSize*scale,YES));
        titleRect.size.width = MAX(0, NSWidth(head) - rw - LMSpace2);
    }
    LAText(title,titleRect,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
    LAText(reading,head,LMTypeLabelSize*scale,YES,color,NSRightTextAlignment);
    NSRect foot = head;
    foot.origin.y = NSMaxY(box)-NSHeight(foot);
    NSRect plot = [self drawGrid:box ceiling:ceiling];
    // Keep the horizontal scale stable while the history fills.
    NSUInteger slots = LA_HISTORY_MAX;
    drawChart(plot,series,n,slots,ceiling, color, YES);
    if (memory && [s swapTotalBytes])
        drawChart(plot,[s historySwapPercent],n,slots,100, p.warning, NO);
    if (!memory && section != LASummary) {
        double kernel[LA_HISTORY_MAX];
        for (NSUInteger i=0;i<n;i++) kernel[i] = [s historyCpuSys][i]+[s historyCpuIO][i];
        drawChart(plot,kernel,n,slots,ceiling, p.warning, YES);
        drawChart(plot,[s historyCpuIO],n,slots,ceiling, p.success, YES);
    }
    NSString *caption = [texts objectForKey:@"caption"], *last = [texts objectForKey:@"last"];
    NSRect capRect = foot;
    if (last) {
        CGFloat lw = ceil(LMSceneTextWidth(last,LMTypeCaptionSize*scale,NO));
        capRect.size.width = MAX(0, NSWidth(foot) - lw - LMSpace2);
    }
    LAText(caption,capRect,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
    LAText(last,foot,LMTypeCaptionSize*scale,NO,memory ? p.warning : p.muted,NSRightTextAlignment);
}
- (CGFloat)layoutOverviewTelemetryStrip:(NSRect)area draw:(BOOL)draw {
    NSArray *segs = LAOverviewSegments(sample,useFahrenheit);
    if (![segs count]) return NSMinY(area);
    if (slowed) segs = [[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"Slowed by heat",@"text",
        [NSNumber numberWithInt:LASensorWarm],@"level",[NSNumber numberWithBool:YES],@"dot",nil]] arrayByAddingObjectsFromArray:segs];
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
            unsigned col = alertTextColor([[seg objectForKey:@"level"] intValue], p);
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
// The two charts and what the sensors say in a line, or two figures where there is no room for more.
- (CGFloat)layoutSummary:(CGFloat)width draw:(BOOL)draw {
    CGFloat pad = LMPageInset(width), w = MAX(0, width - 2*pad);
    CGFloat ring = LMLayoutListMin*scale, graph = 4*LMSizeControl*scale+2*LMSpace2, y = LMSpace2;
    if (oneLine) {
        NSString *line = draw ? LACompactSummary(sample) : nil;
        BOOL fits = !draw || LMSceneTextWidth(line,LMTypeLabelSize*scale,NO) <= width;
        if (draw) LAText(line,[self bounds],(fits ? LMTypeLabelSize : LMTypeCaptionSize)*scale,NO,LMPaletteCurrent().ink,
            NSLeftTextAlignment);
        return LMTypeBodyHeight*scale;
    }
    BOOL wide = w >= 3*ring+2*pad;
    if (wide && draw) [self drawRing:NSMakeRect(pad,y,ring,graph)];
    NSRect area = NSMakeRect(pad+(wide ? ring+pad : 0),y,w-(wide ? ring+pad : 0),graph);
    if (draw) for (int i=0;i<2;i++) [self drawHistory:LMGridCell(area,2,1,i,pad) memory:i==1];
    if (![LAOverviewSegments(sample,useFahrenheit) count]) return NSMaxY(area) + LMSpace4;
    return [self layoutOverviewTelemetryStrip:NSMakeRect(pad,NSMaxY(area)+LMSpace2,w,0) draw:draw];
}
// Names and values in columns that are read downwards.
- (CGFloat)layoutPairs:(NSArray *)data in:(NSRect)area draw:(BOOL)draw {
    CGFloat line = LMTypeHeadingHeight*scale, w = NSWidth(area), ring = LMLayoutListMin*scale;
    NSUInteger cols = w >= 4*ring ? 4 : w < 2*ring ? 1 : 2, count = [data count]/2, rows = (count+cols-1)/cols;
    area.size.height = rows*line;
    if (draw) for (NSUInteger i=0;i<count;i++) {
        NSRect cell = LMGridCell(area,cols,rows,(i%rows)*cols+i/rows,0);
        if (i/rows+1 < cols) cell.size.width = MAX(0, cell.size.width - LMSpace6);
        pair([data objectAtIndex:2*i],[data objectAtIndex:2*i+1],cell,scale,LMPaletteCurrent().ink);
    }
    return NSMaxY(area);
}
- (CGFloat)layoutProcessor:(NSRect)area stacked:(BOOL)stacked draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat pad = NSMinX(area), y = NSMinY(area), w = NSWidth(area), ring = LMLayoutListMin*scale;
    CGFloat line = LMTypeHeadingHeight*scale, graph = 6*LMSizeControl*scale+2*LMSpace2, rh = 3*LMSizeControl*scale;
    if (draw) [self drawRing:NSMakeRect(pad,y,stacked ? w : ring,stacked ? rh : graph)];
    if (stacked) y += rh+pad;
    if (draw) [self drawHistory:NSMakeRect(pad+(stacked ? 0 : ring+pad),y,w-(stacked ? 0 : ring+pad),graph) memory:NO];
    y += graph+LMSpace4;
    if (draw) {
        LAText([sample cpuModel],NSMakeRect(pad,y,w,line),LMTypeLabelSize*scale,YES,p.ink,NSLeftTextAlignment);
        LAText(LAHostLine(sample),NSMakeRect(pad,y+line,w,line),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
    }
    y += 2*line+LMSpace2;
    NSUInteger cols, count = [sample coreCount], histCount = [sample historyCount];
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
                LAMeasured(sample,value), headRect, scale, p.ink);
            const double *coreHist = useSparklines ? [sample historyForCoreAtIndex:i] : NULL;
            if (useSparklines && coreHist != NULL) {
                NSRect sparkBox = NSMakeRect(pad + cx, cy + line + LMSpace1, cw, sparkH);
                drawRule(NSMinX(sparkBox), NSMinY(sparkBox), NSWidth(sparkBox), p.border);
                drawRule(NSMinX(sparkBox), NSMaxY(sparkBox) - LMStrokeRule, NSWidth(sparkBox), p.border);
                NSRect plot = NSMakeRect(NSMinX(sparkBox) + LMStrokeFocus, NSMinY(sparkBox) + LMStrokeRule,
                    MAX(0, NSWidth(sparkBox) - 2 * LMStrokeFocus),
                    MAX(0, NSHeight(sparkBox) - 2 * LMStrokeRule));
                drawChart(plot, coreHist, histCount, LA_HISTORY_MAX, 100.0, p.accentText, YES);
            } else {
                NSRect bar = NSMakeRect(pad + cx, cy + line, cw, LMSizeProgressTrack);
                drawProgressBar(bar, isfinite(value) ? (value / 100.0) : 0.0, p.track, p.accentText);
            }
        }
    }
    y += gridH + LMSpace4;
    NSArray *data = LABreakdown(sample);
    y = [self layoutPairs:[data subarrayWithRange:NSMakeRange(16,[data count]-16)] in:NSMakeRect(pad,y,w,0) draw:draw]+LMSpace4;
    if ([[[sample telemetry] pressure] available])
        y = [self layoutPressureColumn:NSMakeRect(pad,y,w,0) draw:draw]+LMSpace1;
    return y;
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    if (scale <= 0) scale = 1;
    if (!sample) draw = NO;
    CGFloat pad = LMPageInset(width), w = MAX(0, width - 2*pad);
    if (section == LASummary && width > 0) return [self layoutSummary:width draw:draw];
    if (w <= 0) return LMSpace4;
    BOOL stacked = w < 2*LMLayoutListMin*scale+pad;
    CGFloat y = LMSpace2, graph = 4*LMSizeControl*scale+2*LMSpace2, line = LMTypeHeadingHeight*scale;
    NSRect area = NSMakeRect(pad,y,w,0), plot = NSMakeRect(pad,y,w,graph);
    switch (section) {
        case LAProcessor: return [self layoutProcessor:area stacked:stacked draw:draw]+LMSpace2;
        case LAMemory:
            if (draw) [self drawHistory:plot memory:YES];
            return [self layoutPairs:[LABreakdown(sample) subarrayWithRange:NSMakeRange(0,16)]
                in:NSMakeRect(pad,NSMaxY(plot)+LMSpace4,w,0) draw:draw]+LMSpace4;
        case LAGraphics: return [self layoutGPUs:area stacked:stacked draw:draw];
        case LATemperatures: return [self layoutThermals:area stacked:stacked draw:draw];
        case LADisk:
            if (draw) [self drawDiskPlot:plot];
            return NSMaxY(plot)+LMSpace4;
        case LANetwork:
            if (draw) [self drawNetworkPlot:plot];
            return NSMaxY(plot)+LMSpace4;
        default:
            if ([[[sample telemetry] power] available]) return [self layoutPowerColumn:area draw:draw]+LMSpace4;
            if (draw) LAText(LAMissing(sample,LANeedPower,@"Power readings"),NSMakeRect(pad,y,w,line),
                LMTypeLabelSize*scale,NO,LMPaletteCurrent().muted,NSLeftTextAlignment);
            return y+line+LMSpace4;
    }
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
- (void)update:(LAProcessEntry *)entry detail:(LAProcessDetail *)detail facts:(LADetailFacts *)facts
         scale:(CGFloat)textScale {
    scale = textScale > 0 ? textScale : 1;
    NSArray *next = LADetailFields(entry,detail,facts);
    if ([entry isGroup] && [next count] > 1 && [[next objectAtIndex:[next count]-2] isEqual:@"Note"])
        next = [[next subarrayWithRange:NSMakeRange(0,[next count]-1)] arrayByAddingObject:
            @"Open its row in the list to see each process and act on it."];
    [fields release]; fields = [next copy];
    laidWidth = -1;
    [scene update];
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
        } else if (inspectorWrapsKey(key) || LMSceneTextWidth([key stringByAppendingString:value],
                   LMTypeLabelSize*scale,NO)+LMSpace3 > w) {
            if (draw) LAText(key,line,LMTypeLabelSize*scale,YES,p.muted,NSLeftTextAlignment);
            y += h;
            NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
            BOOL wordWrap = [key isEqual:@"Note"] || [key isEqual:@"Member PIDs"] || [key isEqual:@"Power mix"] ||
                [key isEqual:@"Started by"] || [key isEqual:@"Listening on"] || [key isEqual:@"Deleted files held"];
            [style setLineBreakMode:wordWrap ? NSLineBreakByWordWrapping : NSLineBreakByCharWrapping];
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMSceneFont(LMTypeLabelSize*scale,NO),
                NSFontAttributeName,style,NSParagraphStyleAttributeName,nil];
            CGFloat height = ceil(NSHeight([value boundingRectWithSize:NSMakeSize(w,CGFLOAT_MAX)
                options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs]));
            if (draw) [[LMScene composing] addParagraph:value rect:NSMakeRect(x,y,w,height)
                size:LMTypeLabelSize*scale ink:p.ink byWord:wordWrap];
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
- (unsigned)background { return LMPaletteCurrent().windowBg; }
@end

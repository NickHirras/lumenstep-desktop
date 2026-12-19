// SPDX-License-Identifier: GPL-2.0-or-later
#import "ActivityViews.h"
#import "../kit/LumenChart.h"
#import "../kit/LumenLayout.h"

static void pair(NSString *name, NSString *value, NSRect r, CGFloat scale, unsigned ink) {
    CGFloat w = ceil([LMFont(LMTypeLabelSize*scale,NO) widthOfString:value]);
    NSRect key = r;
    key.size.width = MAX(0,NSWidth(r)-w-LMSpace2);
    LAText(name,key,LMTypeLabelSize*scale,NO,LMPaletteCurrent().muted,NSLeftTextAlignment);
    LAText(value,r,LMTypeLabelSize*scale,NO,ink,NSRightTextAlignment);
}

static NSString *gpuTitle(LAGPU *gpu) {
    return [[gpu model] length] ? [NSString stringWithFormat:@"%@ · %@",[gpu name],[gpu model]] : [gpu name];
}

static NSString *vramReading(LAGPU *gpu) {
    return [NSString stringWithFormat:@"%@ of %@",LABytes([gpu vramUsed]),LABytes([gpu vramTotal])];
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
@end

@implementation LAStats
- (BOOL)acceptsFirstResponder { return expanded; }
- (void)dealloc { [sample release]; [super dealloc]; }
- (void)update:(LAProcSampler *)snapshot scale:(CGFloat)textScale expanded:(BOOL)full {
    [snapshot retain]; [sample release]; sample = snapshot;
    scale = textScale;
    expanded = full;
    [self setNeedsDisplay:YES];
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
    if (expanded) {
        if (![[sample gpus] count]) [text appendString:@" GPU metrics unavailable."];
        for (LAGPU *gpu in [sample gpus]) {
            [text appendFormat:@" %@.",gpuTitle(gpu)];
            if ([gpu suspended]) [text appendString:@" Suspended."];
            else [text appendFormat:@" Utilization %@, VRAM %@.",
                isfinite([gpu utilization]) ? LAPercent([gpu utilization]) : @"unavailable",
                isfinite([gpu vramPercent]) ? vramReading(gpu) : @"unavailable"];
            LMChartRange usage = LMChartMeasure([gpu historyUtilization],count);
            if (usage.count) [text appendFormat:@" Mean %@, peak %@.",LAPercent(usage.mean),LAPercent(usage.maximum)];
        }
        [text appendFormat:@" %@. %@. %@.",[sample cpuModel],[sample hostname],[sample kernelRelease]];
        for (NSUInteger i=0; i<[sample coreCount]; i++)
            [text appendFormat:@" CPU %lu %@.",(unsigned long)i,LAPercent([sample corePercentAtIndex:i])];
        [text appendFormat:@" %@",[[self breakdown] componentsJoinedByString:@" "]];
    }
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
        NSRect line = NSMakeRect(x,c.y+(i-2)*h,NSMaxX(box)-x,h);
        NSRect swatch = NSMakeRect(x-LMSpace3,NSMidY(line)-LMStrokeFocus,LMSpace2,LMSizeProgressTrack);
        [LMRawColor(colors[i]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:swatch xRadius:LMSizeProgressTrack*0.5 yRadius:LMSizeProgressTrack*0.5] fill];
        pair(names[i],[sample historyCount] ? LAPercent(values[i]) : @"—",line,scale,p.ink);
    }
}
- (NSRect)drawGrid:(NSRect)box ceiling:(double)ceiling {
    LMPalette p = LMPaletteCurrent();
    NSRect head = box;
    head.size.height = LMTypeHeadingHeight*scale;
    NSRect foot = NSOffsetRect(head,0,NSHeight(box)-NSHeight(head));
    NSRect plot = NSMakeRect(NSMinX(box)+LMSpace8*scale,NSMaxY(head)+LMSpace3,
        NSWidth(box)-LMSpace8*scale-LMStrokeFocus,NSMinY(foot)-NSMaxY(head)-2*LMSpace3);
    for (int i=0; i<=4; i++) {
        CGFloat y = round(NSMaxY(plot)-NSHeight(plot)*i/4);
        LAFill(NSMakeRect(NSMinX(plot),y,NSWidth(plot),LMStrokeRule),p.border);
        if (i == 0 || i == 4) LAText(i ? [NSString stringWithFormat:@"%.0f%%",ceiling] : @"0",
            NSMakeRect(NSMinX(box),y-LMTypeCaptionHeight*scale/2,LMSpace8*scale,LMTypeCaptionHeight*scale),
            LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
    }
    return plot;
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
    title.size.width -= ceil([LMFont(LMTypeLabelSize*scale,YES) widthOfString:reading])+LMSpace2;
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
    if (![[sample gpus] count]) {
        if (draw) LAText(@"GPU metrics unavailable",NSMakeRect(gap,y,NSWidth(area),line),
            LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
        return y+line+LMSpace4;
    }
    for (LAGPU *gpu in [sample gpus]) {
        NSRect heading = NSMakeRect(gap,y,NSWidth(area),line);
        NSString *state = [gpu suspended] ? @"Suspended" : @"";
        NSRect name = heading;
        if ([state length]) name.size.width -= ceil([LMFont(LMTypeLabelSize*scale,NO) widthOfString:state])+LMSpace2;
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
    LAText(title,head,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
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
    LAText(caption,foot,LMTypeCaptionSize*scale,NO,p.muted,NSLeftTextAlignment);
    if (memory || n) LAText(last,foot,LMTypeCaptionSize*scale,NO,memory ? p.warning : p.muted,NSRightTextAlignment);
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat pad = LMPageInset(width), w = width-2*pad;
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
        if (wide) w -= ring+pad;
        else y += rh+pad;
    }
    NSUInteger cols = stacked ? 1 : 2;
    NSRect area = NSMakeRect(pad+(wide ? ring+pad : 0),y,w,stacked ? graph*2+pad : graph);
    if (draw) for (int i=0;i<2;i++)
        [self drawHistory:LMGridCell(area,cols,2/cols,i,pad) memory:i==1];
    y = NSMaxY(area)+LMSpace4;
    if (!expanded) return y;

    w = width-2*pad;
    y = [self layoutGPUs:NSMakeRect(pad,y,w,0) stacked:stacked draw:draw];
    CGFloat line = LMTypeHeadingHeight*scale;
    if (draw) {
        LAText([sample cpuModel],NSMakeRect(pad,y,w,line),LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
        NSString *host = [NSString stringWithFormat:@"%@   ·   %@",[sample hostname],[sample kernelRelease]];
        LAText(host,NSMakeRect(pad,y+line,w,line),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
    }
    y += 2*line+LMSpace4;
    cols = MAX(1,MIN(6,floor((w+pad)/(LMLayoutNavigationMin*scale+pad))));
    NSUInteger count = [sample coreCount], rows = (count+cols-1)/cols;
    area = NSMakeRect(pad,y,w,rows*(line+LMSpace4));
    if (draw) for (NSUInteger i=0;i<count;i++) {
        NSRect cell = LMGridCell(area,cols,rows,i,0);
        cell.size.width -= LMSpace4;
        cell.size.height = line;
        double value = [sample corePercentAtIndex:i];
        pair([NSString stringWithFormat:@"CPU %lu",(unsigned long)i],
            [sample historyCount] ? LAPercent(value) : @"—",cell,scale,p.ink);
        NSRect bar = NSMakeRect(NSMinX(cell),NSMaxY(cell),NSWidth(cell),LMSizeProgressTrack);
        CGFloat rad = LMSizeProgressTrack * 0.5;
        [LMRawColor(p.track) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:rad yRadius:rad] fill];
        double clamped = isfinite(value) ? MIN(100.0, MAX(0.0, value)) : 0.0;
        if (clamped > 0.0) {
            NSRect fillBar = bar;
            fillBar.size.width = MAX(LMSizeProgressTrack, NSWidth(bar) * (clamped / 100.0));
            fillBar.size.width = MIN(NSWidth(bar), fillBar.size.width);
            [LMRawColor(p.accentText) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fillBar xRadius:rad yRadius:rad] fill];
        }
    }
    y = NSMaxY(area)+LMSpace4;
    cols = w >= 4*ring+3*pad ? 4 : stacked ? 1 : 2;
    NSArray *data = [self breakdown];
    rows = [data count]/(2*cols);
    area = NSMakeRect(pad,y,w,rows*line);
    if (draw) for (NSUInteger i=0;i<rows*cols;i++) {
        NSRect cell = LMGridCell(area,cols,rows,(i%rows)*cols+i/rows,0);
        cell.size.width -= LMSpace4;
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

@implementation LAInspector
- (void)dealloc { [fields release]; [super dealloc]; }
- (NSString *)accessibilityLabel {
    return fields ? [fields componentsJoinedByString:@" "] : @"Select a process to see details";
}
- (void)update:(LAProcessEntry *)entry detail:(LAProcessDetail *)detail scale:(CGFloat)textScale {
    scale = textScale;
    [fields release]; fields = nil;
    if (entry) {
        NSString *io = [detail hasIOStats] ? [NSString stringWithFormat:@"%@ / %@",
            LABytes([detail ioReadBytes]),LABytes([detail ioWriteBytes])] : @"—";
        fields = [[NSArray alloc] initWithObjects:[entry name],
            [NSString stringWithFormat:@"PID %d   ·   %@",[entry pid],[entry stateLabel]],
            @"User",[entry user],@"Parent PID",[NSString stringWithFormat:@"%d",[entry ppid]],
            @"CPU",LAPercent([entry cpuPercent]),@"CPU time",[entry formattedCPUTime],
            @"Memory",LABytes([entry rssBytes]),@"Virtual",LABytes([entry vsizeBytes]),
            @"Swap",LABytes([entry swapBytes]),@"Threads",[NSString stringWithFormat:@"%ld",(long)[entry threads]],
            @"Nice",[NSString stringWithFormat:@"%ld",(long)[entry niceValue]],
            @"Open files",detail && [detail openFDs]>=0 ? [NSString stringWithFormat:@"%ld",(long)[detail openFDs]] : @"—",
            @"Read / written",io,@"Switches",detail ? [NSString stringWithFormat:@"%llu / %llu",
                [detail voluntarySwitches],[detail nonVoluntarySwitches]] : @"—",
            @"Executable",[detail exePath] ?: @"—",@"Working directory",[detail cwdPath] ?: @"—",
            @"Command",[entry commandLine],nil];
    }
    [self setNeedsDisplay:YES];
}
- (CGFloat)layoutWidth:(CGFloat)width draw:(BOOL)draw {
    LMPalette p = LMPaletteCurrent();
    CGFloat y = LMSpace4, x = LMSpace4, w = width-2*x;
    CGFloat h = LMTypeBodyHeight*scale;
    if (!fields && draw) LAText(@"Select a process",NSMakeRect(x,y,w,h),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
    for (NSUInteger i=0;i<[fields count];i+=2) {
        NSString *key = [fields objectAtIndex:i], *value = [fields objectAtIndex:i+1];
        NSRect line = NSMakeRect(x,y,w,h);
        if (!i) {
            if (draw) {
                LAText(key,line,LMTypeHeadingSize*scale,YES,p.ink,NSLeftTextAlignment);
                LAText(value,NSOffsetRect(line,0,h),LMTypeLabelSize*scale,NO,p.muted,NSLeftTextAlignment);
            }
            y += 2*h+LMSpace3;
        } else if (i >= [fields count]-6 || [LMFont(LMTypeLabelSize*scale,NO) widthOfString:
                   [key stringByAppendingString:value]]+LMSpace3 > w) {
            if (draw) LAText(key,line,LMTypeLabelSize*scale,YES,p.muted,NSLeftTextAlignment);
            y += h;
            NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [style setLineBreakMode:NSLineBreakByCharWrapping];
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
        if (i==8 || i==14 || i==24) y += LMSpace2;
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

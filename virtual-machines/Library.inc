// SPDX-License-Identifier: GPL-2.0-or-later
// The list and the summary render the same immutable library snapshot.
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"

static NSString *VMState(NSDictionary *machine) {
    NSString *state = [machine objectForKey:@"state"];
    if ([state isEqual:@"running"]) return @"Running";
    if ([state isEqual:@"paused"]) return @"Paused";
    if ([state isEqual:@"stopped"]) return @"Shut down";
    return @"Unavailable";
}

// Names can repeat after a second import. Make the same distinction as
// the terminal picker, including in a destructive review.
static NSString *VMName(NSArray *machines, NSDictionary *machine) {
    NSString *name = [machine objectForKey:@"name"];
    NSString *identifier = [machine objectForKey:@"id"];
    for (NSDictionary *other in machines) {
        if ([[other objectForKey:@"name"] isEqual:name] && ![[other objectForKey:@"id"] isEqual:identifier])
            return [NSString stringWithFormat:@"%@ · %@", [identifier substringToIndex:8], name];
    }
    return name;
}

static NSString *VMMemory(NSDictionary *machine) {
    NSInteger memory = [[machine objectForKey:@"memory"] integerValue];
    return memory % 1024 ? [NSString stringWithFormat:@"%ld MiB", (long)memory] :
        [NSString stringWithFormat:@"%ld GiB", (long)memory / 1024];
}

static LMBarButton *VMButton(NSView *parent, id owner, SEL action) {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setTarget:owner];
    [b setAction:action];
    [b setOutlined:YES];
    [parent addSubview:b];
    return b;
}

static CGFloat VMStyle(LMBarButton *button, NSString *verb, NSInteger symbol, BOOL compact) {
    [button configure:verb label:compact ? @"" : verb selected:NO palette:LMPaletteCurrent()];
    [button setIcon:symbol];
    return ceil([button fittingSize].width);
}

static NSTextField *VMLabel(NSView *parent, CGFloat size, BOOL bold) {
    NSTextField *label = LMFormLabel(parent, @"");
    [label setFont:LMFont(size, bold)];
    [label setAlignment:NSCenterTextAlignment];
    return label;
}

static LMScrollView *VMScroller(NSView *parent, NSView *page) {
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,1,1)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setDocumentView:page];
    [parent addSubview:scroll];
    return scroll;
}

// The small screen echoes the nested windows in the launcher icon. Its
// landscape is an illustration, never a cached image of a guest desktop.
@interface VMLandscape : NSView
@end
@implementation VMLandscape
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    NSAffineTransform *scale = [NSAffineTransform transform];
    [scale scaleXBy:w/192 yBy:h/128];
    [scale concat];
    NSColor *ink = LMRawColor(p.ink), *accent = LMRawColor(p.accentFill);
    NSColor *sky = LMRawColor(LMMixHex(p.accentFill, p.onAccent, .54));
    NSColor *hill = LMRawColor(LMMixHex(p.accentFill, LMPaletteDarkCanvas, .42));
    [LMRawColor(p.borderStrong) setFill];
    NSRectFill(NSMakeRect(84,103,24,15));
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(64,116,64,5) xRadius:2.5 yRadius:2.5] fill];
    [ink setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(6,4,180,102) xRadius:10 yRadius:10] fill];
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(11,9,170,92) xRadius:6 yRadius:6];
    [screen addClip];
    NSGradient *gradient = [[[NSGradient alloc] initWithStartingColor:accent endingColor:sky] autorelease];
    [gradient drawInRect:[screen bounds] angle:90];
    [[LMColorOnAccent() colorWithAlphaComponent:.85] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(125,24,30,30)] fill];
    NSBezierPath *ridge = [NSBezierPath bezierPath];
    [ridge moveToPoint:NSMakePoint(0,65)];
    [ridge curveToPoint:NSMakePoint(192,64) controlPoint1:NSMakePoint(68,2) controlPoint2:NSMakePoint(92,118)];
    [ridge lineToPoint:NSMakePoint(192,110)];
    [ridge lineToPoint:NSMakePoint(0,110)];
    [accent setFill]; [ridge fill];
    NSBezierPath *near = [NSBezierPath bezierPath];
    [near moveToPoint:NSMakePoint(0,90)];
    [near curveToPoint:NSMakePoint(192,48) controlPoint1:NSMakePoint(92,112) controlPoint2:NSMakePoint(120,38)];
    [near lineToPoint:NSMakePoint(192,110)];
    [near lineToPoint:NSMakePoint(0,110)];
    [hill setFill]; [near fill];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@protocol VMSelection <NSObject>
- (void)selectMachine:(NSDictionary *)machine open:(BOOL)open;
@end

@interface VMList : LMRowList {
    NSArray *machines;
    id<VMSelection> owner;
}
- (void)showMachines:(NSArray *)items selected:(NSString *)identifier owner:(id<VMSelection>)target;
@end
@implementation VMList
- (void)dealloc { [machines release]; [super dealloc]; }
- (void)showMachines:(NSArray *)items selected:(NSString *)identifier owner:(id<VMSelection>)target {
    owner = target;
    if (items != machines) { [machines release]; machines = [items retain]; }
    [self publishRows:[machines valueForKey:@"id"] selected:identifier];
}
- (NSString *)accessibilityLabel { return @"Virtual machines"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [machines objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@", VMName(machines,item), VMState(item)];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2, i*LMSizeOptionRow, NSWidth([self bounds])-2*LMSpace2, LMSizeOptionRow-LMSpace1);
}
- (void)drawRect:(NSRect)dirty {
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i=0; i<[machines count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty,r)) continue;
        NSDictionary *m = [machines objectAtIndex:i];
        [self drawSelectionForRow:i inRect:r];
        BOOL live = [[m objectForKey:@"state"] isEqual:@"running"];
        NSRect icon = NSMakeRect(NSMinX(r)+LMSpace4, NSMidY(r)-LMSizeIcon/2, LMSizeIcon, LMSizeIcon);
        LMDrawIcon(live ? LMIconPlay : LMIconComputer, LMLogicalRect(r,icon,rtl),
            live ? LMColorAccentText() : LMColorMuted(), rtl);
        CGFloat x = NSMaxX(icon)+LMSpace3;
        NSRect title = NSMakeRect(x, NSMidY(r)-LMTypeLabelHeight, NSMaxX(r)-x-LMSpace3, LMTypeLabelHeight);
        LMDrawLabel(VMName(machines,m), LMLogicalRect(r,title,rtl), LMFont(LMTypeLabelSize,YES), LMColorInk());
        title.origin.y += LMTypeLabelHeight+LMSpace1;
        LMDrawLabel(VMState(m), LMLogicalRect(r,title,rtl), LMFont(LMTypeCaptionSize,NO), LMColorMuted());
    }
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [machines count]) return NO;
    [owner selectMachine:[machines objectAtIndex:i] open:NO];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [machines count]) return NO;
    [owner selectMachine:[machines objectAtIndex:i] open:YES];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y < 0) return;
    NSUInteger i = floor(p.y/LMSizeOptionRow);
    if (i < [machines count] && NSPointInRect(p,[self rectForRow:i])) {
        [self lumenAccessibilityFocusAtIndex:i];
        [owner selectMachine:[machines objectAtIndex:i] open:[event clickCount] == 2 ||
            NSWidth([[[self window] contentView] bounds]) < LMLayoutDetailMin + LMLayoutListMin];
    }
}
@end

@interface VMFacts : NSView {
    NSTextField *labels[4], *values[4];
}
- (void)showMachine:(NSDictionary *)m;
@end
@implementation VMFacts
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSString *names[] = {@"Hardware", @"Virtual disk", @"Network", @"Startup"};
        for (int i=0; i<4; i++) {
            labels[i] = VMLabel(self,LMTypeLabelSize,NO);
            values[i] = VMLabel(self,LMTypeLabelSize,YES);
            [labels[i] setStringValue:names[i]];
            [[values[i] cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
        }
    }
    return self;
}
- (void)showMachine:(NSDictionary *)m {
    NSString *media = [m objectForKey:@"media"];
    NSString *startup = [media length] ? media : [NSString stringWithFormat:@"Disk · %@",
        [[m objectForKey:@"firmware"] uppercaseString]];
    [values[0] setStringValue:[NSString stringWithFormat:@"%@ · %@ CPU%@", VMMemory(m), [m objectForKey:@"cpus"],
        [[m objectForKey:@"cpus"] integerValue] == 1 ? @"" : @"s"]];
    unsigned long long bytes = [[m objectForKey:@"disk_bytes"] unsignedLongLongValue];
    NSString *size = bytes >= (1ULL << 30) ? [NSString stringWithFormat:@"%.4g GiB", bytes / 1073741824.0] :
        [NSString stringWithFormat:@"%.4g MiB", bytes / 1048576.0];
    [values[1] setStringValue:size];
    [labels[3] setStringValue:[media length] ? @"Disc" : @"Startup"];
    [values[2] setStringValue:[[m objectForKey:@"network"] isEqual:@"nat"] ? @"Shared" : @"Offline"];
    [values[3] setStringValue:startup];
    [values[3] setToolTip:startup];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    BOOL rtl = LMViewIsRTL(self);
    NSRect b = [self bounds];
    CGFloat x = LMSizeIcon+LMSpace3;
    CGFloat labelWidth = ceil(LMStableTextWidth(@"Virtual disk", LMTypeLabelSize, LMTypeActionWeight))+LMSpace2;
    for (int i=0; i<4; i++) {
        CGFloat y = i*LMSpace8+(LMSpace8-LMTypeLabelHeight)/2;
        [labels[i] setFrame:LMLogicalRect(b,NSMakeRect(x,y,labelWidth,LMTypeLabelHeight+LMSpace1),rtl)];
        [values[i] setFrame:LMLogicalRect(b,NSMakeRect(x+labelWidth,y,MAX(1,NSWidth(b)-x-labelWidth),LMTypeLabelHeight+LMSpace1),rtl)];
        [labels[i] setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [values[i] setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
        [labels[i] setTextColor:LMColorMuted()];
        [values[i] setTextColor:LMColorInk()];
    }
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMIcon symbols[] = {LMIconComputer, LMIconDrive, LMIconWifi, LMIconPlay};
    for (int i=0; i<4; i++) {
        NSRect r = NSMakeRect(0,i*LMSpace8+(LMSpace8-LMSizeIcon)/2,LMSizeIcon,LMSizeIcon);
        LMDrawIcon(symbols[i],LMLogicalRect(b,r,LMViewIsRTL(self)),LMColorMuted(),NO);
        if (i) {
            [LMColorBorder() setFill];
            NSRectFill(NSMakeRect(0,i*LMSpace8,NSWidth(b),LMStrokeRule));
        }
    }
}
@end

@interface VMCanvas : NSView
@end
@implementation VMCanvas
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
@end

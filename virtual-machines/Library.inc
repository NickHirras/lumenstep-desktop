// SPDX-License-Identifier: GPL-2.0-or-later
// The list and the summary render the same immutable library snapshot.
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"

// Small, local system illustrations. Never fetch artwork named by an image.
static NSImage *VMSystemImage(NSString *system) {
    static NSMutableDictionary *images;
    if (!images) images = [NSMutableDictionary new];
    if (![system length]) return nil;
    NSImage *cached = [images objectForKey:system];
    if (cached) return cached;
    BOOL lumen = [system isEqual:@"lumenstep"], ubuntu = [system isEqual:@"ubuntu"];
    BOOL alpine = [system isEqual:@"alpine"], debian = [system isEqual:@"debian"];
    if (!lumen && !ubuntu && !debian && !alpine && ![system isEqual:@"windows"]) return nil;
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(64,64)] autorelease];
    [image lockFocus];
    NSColor *base = LMRawColor(ubuntu ? 0xE95420 : debian ? 0xA80030 : alpine ? 0x0D597F : 0x1249BB);
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,0,64,64) xRadius:15 yRadius:15];
    NSGradient *gradient = [[[NSGradient alloc] initWithStartingColor:base
        endingColor:lumen ? LMRawColor(0x458EFF) : [base blendedColorWithFraction:.18 ofColor:[NSColor whiteColor]]] autorelease];
    [gradient drawInBezierPath:tile angle:90];
    [[NSColor whiteColor] set];
    NSBezierPath *mark = [NSBezierPath bezierPath];
    if (lumen) {
        // The four-point star from the desktop's own site icon.
        [mark moveToPoint:NSMakePoint(32,6)];
        [mark curveToPoint:NSMakePoint(58,32) controlPoint1:NSMakePoint(36,24) controlPoint2:NSMakePoint(40,28)];
        [mark curveToPoint:NSMakePoint(32,58) controlPoint1:NSMakePoint(40,36) controlPoint2:NSMakePoint(36,40)];
        [mark curveToPoint:NSMakePoint(6,32) controlPoint1:NSMakePoint(28,40) controlPoint2:NSMakePoint(24,36)];
        [mark curveToPoint:NSMakePoint(32,6) controlPoint1:NSMakePoint(24,28) controlPoint2:NSMakePoint(28,24)];
        [mark fill];
    } else if (ubuntu) {
        [mark setLineWidth:6];
        for (int i=0; i<3; i++) {
            CGFloat a = 60 + 120*i, radians = a*M_PI/180;
            NSPoint center = NSMakePoint(32+20*cos(radians),32+20*sin(radians));
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x-5,center.y-5,10,10)] fill];
            [mark moveToPoint:NSMakePoint(32+16*cos(radians+M_PI/6),32+16*sin(radians+M_PI/6))];
            [mark appendBezierPathWithArcWithCenter:NSMakePoint(32,32) radius:16 startAngle:a+30 endAngle:a+90];
        }
        [mark stroke];
    } else if (debian) {
        [mark moveToPoint:NSMakePoint(35,8)];
        [mark curveToPoint:NSMakePoint(34,54) controlPoint1:NSMakePoint(3,22) controlPoint2:NSMakePoint(9,55)];
        [mark curveToPoint:NSMakePoint(35,23) controlPoint1:NSMakePoint(60,54) controlPoint2:NSMakePoint(55,22)];
        [mark curveToPoint:NSMakePoint(37,40) controlPoint1:NSMakePoint(20,24) controlPoint2:NSMakePoint(24,43)];
        [mark curveToPoint:NSMakePoint(36,28) controlPoint1:NSMakePoint(29,39) controlPoint2:NSMakePoint(28,29)];
        [mark curveToPoint:NSMakePoint(33,48) controlPoint1:NSMakePoint(49,28) controlPoint2:NSMakePoint(51,48)];
        [mark curveToPoint:NSMakePoint(35,8) controlPoint1:NSMakePoint(14,48) controlPoint2:NSMakePoint(14,21)];
        [mark fill];
    } else if (alpine) {
        NSPoint ridge[] = {{5,20},{24,46},{31,36},{38,46},{59,18},{41,32},{38,28},{34,32},
                           {43,18},{24,35},{20,29},{17,31}};
        [mark appendBezierPathWithPoints:ridge count:sizeof(ridge)/sizeof(*ridge)];
        [mark fill];
    } else {
        for (int i=0; i<4; i++) NSRectFill(NSMakeRect(12+22*(i%2),12+22*(i/2),18,18));
    }
    [image unlockFocus];
    [images setObject:image forKey:system];
    return image;
}

// The processor a system is made for, by the name on a computer's box.
static NSString *VMArchLabel(NSString *arch) {
    if ([arch isEqual:@"arm64"]) return @"Arm";
    if ([arch isEqual:@"amd64"]) return @"Intel or AMD";
    return @"";
}

static NSString *VMState(NSDictionary *machine) {
    NSString *state = [machine objectForKey:@"state"];
    NSString *label = [state isEqual:@"running"] ? @"Running" : [state isEqual:@"paused"] ? @"Paused" :
        [state isEqual:@"stopped"] ? @"Shut down" : [state isEqual:@"busy"] ? @"Being copied" :
        [[machine objectForKey:@"revision"] length] ? @"Not responding" : @"Can’t be opened";
    if ([[machine objectForKey:@"temporary"] boolValue])
        return [@"Temporary sandbox · " stringByAppendingString:label];
    return [[machine objectForKey:@"sandbox"] boolValue] ? [@"Sandbox · " stringByAppendingString:label] : label;
}

static NSString *VMStateForHost(NSDictionary *machine, NSString *hostArch) {
    NSString *label = VMState(machine);
    NSString *arch = [machine objectForKey:@"arch"];
    if ([hostArch length] && [arch length] && ![arch isEqual:hostArch])
        return [NSString stringWithFormat:@"%@ · %@", VMArchLabel(arch), label];
    return label;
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
    return memory % 1024 ? [NSString stringWithFormat:@"%ld MB", (long)memory] :
        [NSString stringWithFormat:@"%ld GB", (long)memory / 1024];
}

static NSString *VMSize(NSNumber *value) {
    if (!value) return @"—";
    unsigned long long bytes = [value unsignedLongLongValue];
    if (bytes >= (1ULL << 40)) return [NSString localizedStringWithFormat:@"%.4g TB", bytes / 1099511627776.0];
    if (bytes >= (1ULL << 30)) return [NSString localizedStringWithFormat:@"%.4g GB", bytes / 1073741824.0];
    if (bytes >= (1ULL << 20)) return [NSString localizedStringWithFormat:@"%.4g MB", bytes / 1048576.0];
    if (bytes >= (1ULL << 10)) return [NSString localizedStringWithFormat:@"%.4g KB", bytes / 1024.0];
    return [NSString localizedStringWithFormat:@"%llu B", bytes];
}

// When a restore point was made. parts is LMDateFigures where there is little
// room, LMDateYear for a sentence and LMDateYear | LMDateLong to be read aloud.
static NSString *VMPointDate(NSDictionary *point, unsigned parts) {
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:[[point objectForKey:@"created"] doubleValue]];
    return LMFormatDateTime(date, nil, parts);
}

static NSString *VMPointName(NSArray *points, NSDictionary *point) {
    NSString *name = [point objectForKey:@"name"], *identifier = [point objectForKey:@"id"];
    long long minute = [[point objectForKey:@"created"] longLongValue] / 60;
    for (NSDictionary *other in points) {
        if ([[other objectForKey:@"name"] isEqual:name] &&
            ![[other objectForKey:@"id"] isEqual:identifier] && [[other objectForKey:@"created"] longLongValue] / 60 == minute)
            return [NSString stringWithFormat:@"%@ · %@",name,[identifier substringToIndex:MIN(8,[identifier length])]];
    }
    return name;
}

static LMBarButton *VMButton(NSView *parent, id owner, SEL action) {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b setTarget:owner];
    [b setAction:action];
    [b setOutlined:YES];
    [parent addSubview:b];
    return b;
}

static CGFloat VMButtonLabel(LMBarButton *button, NSString *verb, NSString *label, NSInteger symbol) {
    [button configure:verb label:label selected:NO palette:LMPaletteCurrent()];
    [button setIcon:symbol];
    return ceil([button fittingSize].width);
}

static CGFloat VMStyle(LMBarButton *button, NSString *verb, NSInteger symbol, BOOL compact) {
    return VMButtonLabel(button,verb,compact ? @"" : verb,symbol);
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
    NSString *hostArch;
    id<VMSelection> owner;
}
- (void)showMachines:(NSArray *)items selected:(NSString *)identifier hostArch:(NSString *)host owner:(id<VMSelection>)target;
@end
@implementation VMList
- (void)dealloc { [machines release]; [hostArch release]; [super dealloc]; }
- (void)showMachines:(NSArray *)items selected:(NSString *)identifier hostArch:(NSString *)host owner:(id<VMSelection>)target {
    owner = target;
    if (items != machines) { [machines release]; machines = [items retain]; }
    if (host != hostArch && ![host isEqual:hostArch]) { [hostArch release]; hostArch = [host copy]; }
    [self publishRows:[machines valueForKey:@"id"] selected:identifier];
}
- (NSString *)accessibilityLabel { return @"Virtual machines"; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [machines count] ? VMName(machines,[machines objectAtIndex:i]) : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *item = [machines objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@", VMName(machines,item), VMStateForHost(item,hostArch)];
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
        NSImage *image = live ? nil : VMSystemImage([m objectForKey:@"os"]);
        if (image) [image drawInRect:LMLogicalRect(r,icon,rtl) fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:1.0 respectFlipped:YES hints:nil];
        else LMDrawIcon(live ? LMIconPlay : LMIconComputer, LMLogicalRect(r,icon,rtl),
            live ? LMColorAccentText() : LMColorMuted(), rtl);
        CGFloat x = NSMaxX(icon)+LMSpace3;
        NSRect title = NSMakeRect(x, NSMidY(r)-LMTypeLabelHeight, NSMaxX(r)-x-LMSpace3, LMTypeLabelHeight);
        LMDrawLabel(VMName(machines,m), LMLogicalRect(r,title,rtl), LMFont(LMTypeLabelSize,YES), LMColorInk());
        title.origin.y += LMTypeLabelHeight+LMSpace1;
        LMDrawLabel(VMStateForHost(m,hostArch), LMLogicalRect(r,title,rtl), LMFont(LMTypeCaptionSize,NO), LMColorMuted());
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

@protocol VMPointSelection <NSObject>
- (BOOL)selectPoint:(NSString *)identifier open:(BOOL)open;
@end

@interface VMPointList : LMRowList {
    NSArray *points;
    id<VMPointSelection> owner;
}
- (void)showPoints:(NSArray *)items selected:(NSString *)identifier owner:(id<VMPointSelection>)target;
@end

@implementation VMPointList
- (void)dealloc { [points release]; [super dealloc]; }
- (void)showPoints:(NSArray *)items selected:(NSString *)identifier owner:(id<VMPointSelection>)target {
    owner = target;
    if (items != points) { [points release]; points = [items retain]; }
    [self publishRows:[points valueForKey:@"id"] selected:identifier];
}
- (NSString *)accessibilityLabel { return @"Restore points, newest first"; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [points count] ? VMPointName(points,[points objectAtIndex:i]) : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSDictionary *point = [points objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@ on this computer%@",
        VMPointName(points,point), VMPointDate(point,LMDateYear|LMDateLong),
        VMSize([point objectForKey:@"storage_bytes"]),
        [[point objectForKey:@"automatic"] boolValue] ? @", created automatically" : @""];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace1,i*LMSizeOptionRow,MAX(1,NSWidth([self bounds])-2*LMSpace1),LMSizeOptionRow-LMSpace1);
}
- (void)drawRect:(NSRect)dirty {
    BOOL rtl = LMViewIsRTL(self);
    NSFont *nameFont = LMFont(LMTypeLabelSize,YES), *metaFont = LMFont(LMTypeCaptionSize,NO);
    for (NSUInteger i=0; i<[points count]; i++) {
        NSRect row = [self rectForRow:i];
        NSRect slot = NSMakeRect(NSMinX(row),NSMinY(row),NSWidth(row),LMSizeOptionRow);
        if (!NSIntersectsRect(dirty,slot)) continue;
        [self drawSelectionForRow:i inRect:row];
        NSDictionary *point = [points objectAtIndex:i];
        CGFloat center = NSMinX(row)+LMSpace4, y = NSMidY(row);
        CGFloat lineTop = i ? NSMinY(slot) : y, lineBottom = i+1 == [points count] ? y : NSMaxY(slot);
        [LMColorBorder() setFill];
        NSRectFill(LMLogicalRect(row,NSMakeRect(center,lineTop,LMStrokeRule,lineBottom-lineTop),rtl));
        NSRect dot = NSMakeRect(center-LMSpace2/2,y-LMSpace2/2,LMSpace2,LMSpace2);
        [LMColorAccentText() setFill];
        [[NSBezierPath bezierPathWithOvalInRect:LMLogicalRect(row,dot,rtl)] fill];

        CGFloat x = center+LMSpace3, trailing = NSMaxX(row)-LMSpace3;
        NSString *size = VMSize([point objectForKey:@"storage_bytes"]);
        CGFloat sizeWidth = ceil(LMStableTextWidth(size,LMTypeCaptionSize,LMTypeCaptionWeight));
        NSRect sizeBox = NSMakeRect(trailing-sizeWidth,y-LMTypeLabelHeight,sizeWidth,LMTypeLabelHeight);
        NSRect name = NSMakeRect(x,NSMinY(sizeBox),MAX(1,NSMinX(sizeBox)-x-LMSpace2),LMTypeLabelHeight);
        NSRect metadata = NSMakeRect(x,y+LMSpace1,trailing-x,LMTypeCaptionHeight);
        NSString *date = VMPointDate(point,NSWidth(row) < LMLayoutDetailMin ? LMDateFigures : LMDateYear);
        if ([[point objectForKey:@"automatic"] boolValue]) date = [date stringByAppendingString:@" · Automatic"];
        LMDrawLabel(VMPointName(points,point),LMLogicalRect(row,name,rtl),nameFont,LMColorInk());
        LMDrawLabel(size,LMLogicalRect(row,sizeBox,rtl),metaFont,LMColorMuted());
        LMDrawLabel(date,LMLogicalRect(row,metadata,rtl),metaFont,LMColorMuted());
    }
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound) return [owner selectPoint:nil open:NO];
    return i < [points count] && [owner selectPoint:[[points objectAtIndex:i] objectForKey:@"id"] open:NO];
}
- (BOOL)activateRow:(NSUInteger)i {
    return i < [points count] && [owner selectPoint:[[points objectAtIndex:i] objectForKey:@"id"] open:YES];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y < 0) return;
    NSUInteger i = floor(p.y/LMSizeOptionRow);
    if (i < [points count] && NSPointInRect(p,[self rectForRow:i])) {
        [self lumenAccessibilityFocusAtIndex:i];
        if ([event clickCount] == 2) [self activateRow:i];
        else [self selectRow:i];
    }
}
@end

enum { VMHardware, VMCapacity, VMStorage, VMHistoryStorage, VMFreeSpace, VMNetwork, VMStartup, VMFactCount };

@interface VMFacts : NSView {
    NSTextField *labels[VMFactCount], *values[VMFactCount];
    BOOL lowSpace;
}
- (void)showMachine:(NSDictionary *)m;
@end
@implementation VMFacts
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSString *names[] = {@"Memory and processor", @"Disk size", @"Space it uses here", @"Used by restore points", @"Free on this computer", @"Network", @"Startup"};
        for (int i=0; i<VMFactCount; i++) {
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
    NSString *startup = [media length] ? media : @"From its own disk";
    NSString *arch = [m objectForKey:@"arch"];
    NSString *hardware = [NSString stringWithFormat:@"%@ · %@ processor%@", VMMemory(m), [m objectForKey:@"cpus"],
        [[m objectForKey:@"cpus"] integerValue] == 1 ? @"" : @"s"];
    if ([arch length])
        hardware = [NSString stringWithFormat:@"%@ · %@", VMArchLabel(arch), hardware];
    [values[VMHardware] setStringValue:hardware];
    [values[VMCapacity] setStringValue:VMSize([m objectForKey:@"disk_bytes"])];
    [values[VMCapacity] setToolTip:@"The most this machine can hold. It only takes up space here as it fills."];
    [values[VMStorage] setStringValue:VMSize([m objectForKey:@"storage_bytes"])];
    [values[VMStorage] setToolTip:[NSString stringWithFormat:
        @"Space used on this computer, including its disk (%@), restore points and any installer disc.",
        VMSize([m objectForKey:@"disk_allocated_bytes"])]];
    [values[VMHistoryStorage] setStringValue:VMSize([m objectForKey:@"points_bytes"])];
    [values[VMHistoryStorage] setToolTip:@"Space used by restore points, included in space used on this computer"];
    lowSpace = [[m objectForKey:@"low_space"] boolValue];
    [values[VMFreeSpace] setStringValue:VMSize([m objectForKey:@"free_bytes"])];
    [values[VMFreeSpace] setToolTip:lowSpace ? @"Free up space on this computer to give this machine room to run and save changes." : nil];
    [values[VMNetwork] setStringValue:[[m objectForKey:@"network"] isEqual:@"nat"] ? @"Connected" : @"Offline"];
    [labels[VMStartup] setStringValue:[media length] ? @"Disc" : @"Startup"];
    [values[VMStartup] setStringValue:startup];
    [values[VMStartup] setToolTip:startup];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    BOOL rtl = LMViewIsRTL(self);
    NSRect b = [self bounds];
    CGFloat x = LMSizeIcon+LMSpace3;
    CGFloat labelWidth = 0;
    for (int i=0; i<VMFactCount; i++)
        labelWidth = MAX(labelWidth,ceil(LMStableTextWidth([labels[i] stringValue],LMTypeLabelSize,LMTypeLabelWeight))+LMSpace2);
    for (int i=0; i<VMFactCount; i++) {
        CGFloat y = i*LMSpace8+(LMSpace8-LMTypeLabelHeight)/2;
        [labels[i] setFrame:LMLogicalRect(b,NSMakeRect(x,y,labelWidth,LMTypeLabelHeight+LMSpace1),rtl)];
        [values[i] setFrame:LMLogicalRect(b,NSMakeRect(x+labelWidth,y,MAX(1,NSWidth(b)-x-labelWidth),LMTypeLabelHeight+LMSpace1),rtl)];
        [labels[i] setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [values[i] setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
        [labels[i] setTextColor:LMColorMuted()];
        [values[i] setTextColor:i == VMFreeSpace && lowSpace ? LMRawColor(LMPaletteCurrent().warning) : LMColorInk()];
    }
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMIcon symbols[] = {LMIconComputer, LMIconDrive, LMIconDrive, LMIconHistory,
        lowSpace ? LMIconWarning : LMIconDrive, LMIconWifi, LMIconPlay};
    for (int i=0; i<VMFactCount; i++) {
        NSRect r = NSMakeRect(0,i*LMSpace8+(LMSpace8-LMSizeIcon)/2,LMSizeIcon,LMSizeIcon);
        NSColor *color = i == VMFreeSpace && lowSpace ? LMRawColor(LMPaletteCurrent().warning) : LMColorMuted();
        LMDrawIcon(symbols[i],LMLogicalRect(b,r,LMViewIsRTL(self)),color,NO);
        if (i) {
            [LMColorBorder() setFill];
            NSRectFill(NSMakeRect(0,i*LMSpace8,NSWidth(b),LMStrokeRule));
        }
    }
}
@end

@interface VMCatalogPane : LMSetupPane {
    NSTextField *archLabel;
    LMSegments *archSegments;
    LMSetupChooser *chooser;
}
- (id)initWithArches:(NSArray *)archLabels chooser:(LMSetupChooser *)picker target:(id)target action:(SEL)action;
- (LMSegments *)archSegments;
- (LMSetupChooser *)chooser;
- (BOOL)lumenSetupConsumeReturn;
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down;
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width;
@end

@implementation VMCatalogPane
- (id)initWithArches:(NSArray *)archLabels chooser:(LMSetupChooser *)picker target:(id)target action:(SEL)action {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    archLabel = [self label:@"Made for" font:LMFont(LMTypeLabelSize, YES) role:LMSetupRoleInk];
    [archLabel setAlignment:LMViewIsRTL(self) ? NSRightTextAlignment : NSLeftTextAlignment];
    archSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect labels:archLabels target:target action:action] autorelease];
    [archSegments setEqualWidths:NO];
    [archSegments setSegmentFont:LMFont(LMTypeActionSize, YES)];
    [self addSubview:archSegments];
    chooser = picker;
    [self addSubview:chooser];
    return self;
}
- (LMSegments *)archSegments { return archSegments; }
- (LMSetupChooser *)chooser { return chooser; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)lumenSetupConsumeReturn { return [chooser lumenSetupConsumeReturn]; }
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down { return [chooser lumenSetupMoveCandidateDown:down]; }
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width {
    (void)width;
    return LMSizeTarget + LMSpace3 + 3 * LMSizeOptionRow;
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    if (w <= 0 || h <= 0) return;
    BOOL rtl = LMViewIsRTL(self);
    [archLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    CGFloat labelW = ceil(LMStableTextWidth([archLabel stringValue], LMTypeLabelSize, LMTypeBoldWeight)) + LMSpace3;
    CGFloat segMin = ceil([archSegments minimumSingleLineWidth]);
    CGFloat segH = MAX((CGFloat)LMSizeTarget, ceil([archSegments fittingSize].height));
    CGFloat y = 0;
    if (labelW + segMin <= w) {
        CGFloat segW = MIN(MAX(segMin, 2 * 96.0), w - labelW);
        [archLabel setFrame:LMLogicalRect(b, NSMakeRect(0, round((segH - LMTypeLabelHeight) / 2.0), labelW, LMTypeLabelHeight), rtl)];
        [archSegments setFrame:LMLogicalRect(b, NSMakeRect(labelW, 0, segW, segH), rtl)];
        y = segH + LMSpace3;
    } else {
        [archLabel setFrame:LMLogicalRect(b, NSMakeRect(0, 0, w, LMTypeLabelHeight), rtl)];
        y = LMTypeLabelHeight + LMSpace1;
        [archSegments setFrame:LMLogicalRect(b, NSMakeRect(0, y, w, segH), rtl)];
        y += segH + LMSpace3;
    }
    [chooser setFrame:NSMakeRect(0, y, w, MAX(1, h - y))];
}
@end

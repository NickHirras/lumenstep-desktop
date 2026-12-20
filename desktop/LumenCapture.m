// SPDX-License-Identifier: GPL-2.0-or-later
// Native GNUstep AppKit UI for LumenStep Screenshot & Screen Recording.
// Configuration only. Capture stays in the shell after this utility closes.
#import "../kit/LumenUtility.inc"
#import "../kit/LumenViewport.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenIcons.h"
#include <errno.h>
#include <sys/socket.h>
#include <sys/stat.h>

static id field(NSDictionary *d, NSString *key) {
    id v = [d objectForKey:key];
    return v == [NSNull null] ? nil : v;
}
static int number(NSDictionary *d, NSString *key) { return [field(d, key) intValue]; }
static NSString *text(NSDictionary *d, NSString *key) { return field(d, key) ?: @""; }

static NSString *shortPath(NSString *path) {
    const char *envHome = getenv("HOME");
    NSString *home = (envHome && envHome[0]) ? [NSString stringWithUTF8String:envHome] : NSHomeDirectory();
    if ([path isEqualToString:home]) return @"~";
    NSString *prefix = [home stringByAppendingString:@"/"];
    if ([path hasPrefix:prefix]) {
        return [@"~/" stringByAppendingString:[path substringFromIndex:[prefix length]]];
    }
    return path;
}

static void drawModeGlyph(int idx, CGFloat cx, CGFloat cy, NSColor *color) {
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.8];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if (idx == 0) {
        // Selection: dashed rectangle + corner crosshair
        CGFloat dash[2] = { 4.0, 3.0 };
        [p setLineDash:dash count:2 phase:0.0];
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 14, cy - 10, 24, 18) xRadius:2 yRadius:2];
        [p stroke];
        NSBezierPath *cross = [NSBezierPath bezierPath];
        [cross setLineWidth:1.8];
        [cross setLineCapStyle:NSRoundLineCapStyle];
        [cross moveToPoint:NSMakePoint(cx + 10, cy + 4)];
        [cross lineToPoint:NSMakePoint(cx + 10, cy + 12)];
        [cross moveToPoint:NSMakePoint(cx + 6, cy + 8)];
        [cross lineToPoint:NSMakePoint(cx + 14, cy + 8)];
        [cross stroke];
    } else if (idx == 1) {
        // Window: rounded frame with top titlebar & window dots
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 14, cy - 11, 28, 22) xRadius:3.5 yRadius:3.5];
        [p moveToPoint:NSMakePoint(cx - 14, cy - 4)];
        [p lineToPoint:NSMakePoint(cx + 14, cy - 4)];
        [p stroke];
        for (int i = 0; i < 3; i++) {
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 11 + i * 4.2, cy - 8.8, 2.4, 2.4)] fill];
        }
    } else {
        // Full Screen: monitor with stand
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 15, cy - 12, 30, 20) xRadius:2.5 yRadius:2.5];
        [p moveToPoint:NSMakePoint(cx, cy + 8)];
        [p lineToPoint:NSMakePoint(cx, cy + 12)];
        [p moveToPoint:NSMakePoint(cx - 7, cy + 12)];
        [p lineToPoint:NSMakePoint(cx + 7, cy + 12)];
        [p stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void drawKindGlyph(BOOL recording, CGFloat cx, CGFloat cy, NSColor *color) {
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    if (!recording) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p setLineWidth:1.6];
        [p setLineCapStyle:NSRoundLineCapStyle];
        [p setLineJoinStyle:NSRoundLineJoinStyle];
        [p appendBezierPathWithRoundedRect:NSMakeRect(cx - 8, cy - 4.5, 16, 10.5) xRadius:2 yRadius:2];
        [p moveToPoint:NSMakePoint(cx - 3.5, cy - 4.5)];
        [p lineToPoint:NSMakePoint(cx - 2, cy - 7)];
        [p lineToPoint:NSMakePoint(cx + 2, cy - 7)];
        [p lineToPoint:NSMakePoint(cx + 3.5, cy - 4.5)];
        [p stroke];
        NSBezierPath *lens = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3, cy - 2.2, 6, 6)];
        [lens setLineWidth:1.5];
        [lens stroke];
    } else {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 7, cy - 7, 14, 14)];
        [ring setLineWidth:1.6];
        [ring stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3.8, cy - 3.8, 7.6, 7.6)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

@interface LMBarButton (LMCaptureFeedback)
- (void)pulseShortcut;
@end
@implementation LMBarButton (LMCaptureFeedback)
- (void)pulseShortcut { LMControlActivate(&motion, self); }
@end

@interface CaptureSegments : LMSegments
@end
@implementation CaptureSegments
- (void)drawSymbolAtIndex:(NSInteger)i inRect:(NSRect)r color:(NSColor *)ink {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMidX(r) yBy:NSMidY(r)];
    BOOL kind = [[self subviews] count] == 2;
    [t scaleBy:NSWidth(r)/(kind ? LMSizeIcon : LMSizeControl)];
    [t concat];
    if (kind) drawKindGlyph(i==1,0,0,ink);
    else drawModeGlyph(i,0,0,ink);
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface CaptureStatus : NSTextField
@end
@implementation CaptureStatus
- (void)lumenAccessibilityStatus {}
- (NSString *)accessibilityLabel { return [self stringValue]; }
@end

@interface CaptureView : NSView {
    NSDictionary *state;
    NSMutableData *pending;
    NSMutableDictionary *controls;
    NSMutableArray *order;
    BOOL waitingForMenu, hasSocket, presented;
    LMSegments *kind, *mode, *delay;
    LMRevealView *still, *movie;
    LMTransition *transition;
    LMChoice *windows, *outputs, *inputChoices[3];
    NSArray *windowNames, *outputNames, *inputChoiceNames[3];
    LMPeakMeter *micMeter;
    NSTextField *note, *area, *destination, *micStatusLabel, *targetLabel, *delayLabel;
    LMBarButton *primary, *unmuteButton;
    BOOL micMuted;
}
- (void)send:(NSString *)key value:(id)value;
- (void)applyUpdates;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)build;
- (NSString *)inputKey:(int)i;
- (void)refreshMicFeedback;
- (void)render;
@end

@interface CaptureWindow : LMUtilityWindow
@end

@implementation CaptureWindow
- (void)sendEvent:(NSEvent *)event {
    CaptureView *view = (CaptureView *)[(LMViewport *)[self contentView] surface];
    if ([event type] == NSKeyDown && [view handleKeyEvent:event]) return;
    [super sendEvent:event];
}
@end

@implementation CaptureView

- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    pending = [NSMutableData new];
    controls = [NSMutableDictionary new];
    order = [NSMutableArray new];

    struct stat st;
    hasSocket = (fstat(0, &st) == 0 && S_ISSOCK(st.st_mode));

    state = [[NSDictionary dictionaryWithObjectsAndKeys:
        @"screen", @"mode",
        @"screenshot", @"kind",
        [NSNumber numberWithBool:YES], @"pointer",
        [NSNumber numberWithBool:YES], @"sound",
        [NSNumber numberWithBool:NO], @"deviceAudio",
        [NSNumber numberWithBool:NO], @"micAudio",
        [NSNumber numberWithBool:NO], @"webcam",
        [NSNumber numberWithInt:0], @"delay",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"], @"picturesDir",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Videos"], @"videosDir",
        [NSArray array], @"windows",
        [NSNumber numberWithInt:-1], @"windowIndex",
        [NSArray arrayWithObject:@"All displays"], @"outputs",
        [NSNumber numberWithInt:0], @"outputIndex",
        @"No audio output detected", @"deviceAudioLabel",
        @"No microphone", @"micAudioLabel",
        @"No webcam detected", @"webcamLabel",
        [NSArray arrayWithObject:@"No audio output"], @"deviceAudioChoices",
        [NSArray arrayWithObject:@"No microphone"], @"micAudioChoices",
        [NSArray arrayWithObject:@"No webcam detected"], @"webcamChoices",
        [NSNumber numberWithInt:0], @"deviceAudioIndex",
        [NSNumber numberWithInt:0], @"micAudioIndex",
        [NSNumber numberWithInt:0], @"webcamIndex",
        [NSNumber numberWithBool:NO], @"deviceAudioChoicesAvailable",
        [NSNumber numberWithBool:NO], @"micAudioChoicesAvailable",
        [NSNumber numberWithBool:NO], @"webcamChoicesAvailable",
        [NSNumber numberWithBool:NO], @"micMuted",
        @"idle", @"state",
        nil] retain];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:)
        name:GSThemeDidActivateNotification object:nil];

    if (hasSocket) {
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(received:)
            name:NSFileHandleReadCompletionNotification
            object:[NSFileHandle fileHandleWithStandardInput]];
        [[NSFileHandle fileHandleWithStandardInput] readInBackgroundAndNotify];
    }
    presented = !hasSocket;
    [self build];
    [self render];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [state release];
    [pending release];
    [controls release]; [order release];
    [transition stop]; [transition release];
    [windowNames release]; [outputNames release];
    for (int i=0; i<3; i++) [inputChoiceNames[i] release];
    [super dealloc];
}

- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    if ([self window]) [[self window] setBackgroundColor:LMRawColor(p.windowBg)];
    [[self superview] setNeedsDisplay:YES];
    [outputs setNeedsDisplay:YES];
    [windows setNeedsDisplay:YES];
    for (int i=0; i<3; i++) [inputChoices[i] setNeedsDisplay:YES];
    [micMeter setNeedsDisplay:YES];
    [unmuteButton setNeedsDisplay:YES];
    for (NSString *key in controls) [[controls objectForKey:key] setNeedsDisplay:YES];
    [self render];
}

- (void)received:(NSNotification *)notification {
    NSData *data = [[notification userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![data length]) { [NSApp terminate:nil]; return; }
    [pending appendData:data];
    [[notification object] readInBackgroundAndNotify];
    if (!waitingForMenu) [self applyUpdates];
}

- (void)applyUpdates {
    if ([[[self window] firstResponder] isKindOfClass:[LMChoiceMenu class]]) {
        waitingForMenu = YES;
        [self performSelector:@selector(applyUpdates) withObject:nil afterDelay:0.1];
        return;
    }
    waitingForMenu = NO;
    while ([pending length]) {
        const char *p = [pending bytes];
        const char *end = memchr(p, '\n', [pending length]);
        if (!end) break;
        NSUInteger n = (NSUInteger)(end - p);
        NSDictionary *next = [NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(0, n)] options:0 error:NULL];
        [pending replaceBytesInRange:NSMakeRange(0, n + 1) withBytes:NULL length:0];
        if (![next isKindOfClass:[NSDictionary class]]) continue;
        if (number(next, @"quit")) { [NSApp terminate:nil]; return; }
        if ([next objectForKey:@"micPeak"] != nil && [next objectForKey:@"mode"] == nil) {
            [micMeter observePeak:[[next objectForKey:@"micPeak"] doubleValue] at:LMMotionNow()];
            BOOL mutedNow = number(next, @"micMuted");
            if (mutedNow != micMuted) {
                NSMutableDictionary *updated = [[state mutableCopy] autorelease];
                [updated setObject:[NSNumber numberWithBool:mutedNow] forKey:@"micMuted"];
                [state release];
                state = [updated retain];
                [self render];
            }
            continue;
        }
        [state release];
        state = [next retain];
        [self render];
        presented = YES;
    }
}

- (void)send:(NSString *)key value:(id)value {
    if (!hasSocket) {
        // Standalone local preview state update
        NSMutableDictionary *copy = [[state mutableCopy] autorelease];
        if ([key isEqualToString:@"mode"] || [key isEqualToString:@"kind"] ||
            [key isEqualToString:@"sound"] || [key isEqualToString:@"pointer"] || [key isEqualToString:@"clipboard"] || [key isEqualToString:@"deviceAudio"] ||
            [key isEqualToString:@"micAudio"] || [key isEqualToString:@"webcam"] ||
            [key isEqualToString:@"delay"]) {
            [copy setObject:value forKey:key];
            [state release];
            state = [copy retain];
            [self render];
        } else if ([key isEqualToString:@"cancel"]) {
            [NSApp terminate:nil];
        }
        return;
    }
    NSMutableData *data = [NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:
        [NSArray arrayWithObjects:key, value ?: @"", nil] options:0 error:NULL]];
    [data appendBytes:"\n" length:1];
    NSUInteger offset = 0;
    while (offset < [data length]) {
        ssize_t n = send(0, (const char *)[data bytes] + offset, [data length] - offset, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { [NSApp terminate:nil]; return; }
        offset += (NSUInteger)n;
    }
}

- (NSButton *)button:(NSString *)key title:(NSString *)title in:(NSView *)parent check:(BOOL)check {
    NSButton *b;
    if (check) {
        b = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
        [b setButtonType:NSSwitchButton];
        [b setTitle:title];
        [b setFont:LMFont(LMTypeLabelSize, NO)];
    } else {
        BOOL isPrimary = [key isEqualToString:@"start"];
        LMBarButton *bar = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [bar setPrimary:isPrimary];
        [bar setOutlined:!isPrimary];
        NSString *cmd = [key isEqualToString:@"chooseFolder"] ? @"Choose save folder" : title;
        [bar configure:cmd label:title selected:NO palette:LMPaletteCurrent()];
        b = bar;
    }
    [b setTarget:self]; [b setAction:@selector(controlAction:)];
    [parent addSubview:b];
    [controls setObject:b forKey:key];
    return b;
}
- (NSTextField *)label:(NSString *)value in:(NSView *)parent {
    NSTextField *label = [[[(value ? [NSTextField class] : [CaptureStatus class]) alloc]
        initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO]; [label setSelectable:NO];
    [label setBezeled:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
    [label setFont:LMFont(LMTypeCaptionSize,NO)];
    [label setStringValue:value ?: @""];
    [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [parent addSubview:label];
    return label;
}
- (LMSegments *)group:(NSString *)titles frame:(NSRect)r {
    LMSegments *group = [[[CaptureSegments alloc] initWithFrame:r
        labels:[titles componentsSeparatedByString:@"|"] target:self action:@selector(controlAction:)] autorelease];
    [self addSubview:group];
    return group;
}
- (void)build {
    [self setAutoresizesSubviews:NO];
    kind = [self group:@"Screenshot|Record" frame:NSZeroRect];
    [kind setSymbolSize:LMSizeIcon aboveTitle:NO];
    mode = [self group:@"Selection|Window|Full Screen" frame:NSZeroRect];
    [mode setSymbolSize:LMSizeControl aboveTitle:YES];
    targetLabel = [self label:@"" in:self];
    delayLabel = [self label:@"Delay" in:self];
    [targetLabel setFont:LMFont(LMTypeLabelSize,YES)];
    [delayLabel setFont:LMFont(LMTypeLabelSize,YES)];
    area = [self label:@"" in:self];
    [self button:@"pickRegion" title:@"Draw Area…" in:self check:NO];
    [self button:@"clearRegion" title:@"Clear" in:self check:NO];
    [self button:@"pickWindow" title:@"Pick…" in:self check:NO];
    outputs = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    windows = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    for (LMChoice *choice in [NSArray arrayWithObjects:outputs,windows,nil]) {
        [choice setTarget:self]; [choice setAction:@selector(controlAction:)];
        [choice setFont:LMFont(LMTypeLabelSize,NO)];
        [self addSubview:choice];
    }
    delay = [self group:@"None|3 s|5 s|10 s" frame:NSZeroRect];
    [self button:@"pointer" title:@"Pointer and touches" in:self check:YES];
    [self button:@"clipboard" title:@"" in:self check:YES];
    still = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    movie = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:still]; [self addSubview:movie];
    [self button:@"sound" title:@"Shutter sound" in:still check:YES];
    NSArray *labels = [NSArray arrayWithObjects:@"Device audio",@"Microphone",@"Webcam",nil];
    for (int i=0; i<3; i++) {
        [self button:[self inputKey:i] title:[labels objectAtIndex:i] in:movie check:YES];
        inputChoices[i] = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
        [inputChoices[i] setTarget:self]; [inputChoices[i] setAction:@selector(controlAction:)];
        [inputChoices[i] setFont:LMFont(LMTypeLabelSize,NO)];
        [movie addSubview:inputChoices[i]];
    }
    micStatusLabel = [self label:@"Level" in:movie];
    micMeter = [[[LMPeakMeter alloc] initWithFrame:NSZeroRect] autorelease];
    [micMeter setToolTip:@"Microphone signal"];
    [movie addSubview:micMeter];
    unmuteButton = (LMBarButton *)[self button:@"unmuteMic" title:@"Unmute" in:movie check:NO];
    [unmuteButton configure:@"Unmute microphone" label:@"Unmute" selected:NO palette:LMPaletteCurrent()];
    destination = [self label:@"" in:self];
    [destination setFont:LMFont(LMTypeLabelSize,NO)];
    [self button:@"chooseFolder" title:@"Change…" in:self check:NO];
    [self button:@"editLast" title:@"Edit Screenshot" in:self check:NO];
    [self button:@"copyLast" title:@"Copy" in:self check:NO];
    [self button:@"revealLast" title:@"Reveal" in:self check:NO];
    note = [self label:nil in:self];
    [self button:@"cancel" title:@"Cancel" in:self check:NO];
    primary = (LMBarButton *)[self button:@"start" title:@"Take Screenshot" in:self check:NO];
    [primary setKeyEquivalent:@"\r"];
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [[controls objectForKey:@"chooseFolder"] setToolTip:@"Choose save folder"];
    [[controls objectForKey:@"clipboard"] setFont:LMFont(LMTypeLabelSize,NO)];
}
- (NSString *)inputKey:(int)i { return i == 0 ? @"deviceAudio" : i == 1 ? @"micAudio" : @"webcam"; }
- (BOOL)hasCard {
    return NSWidth([self bounds]) >= 584 || NSHeight([self bounds]) >= 648;
}
- (CGFloat)margin {
    return MAX(LMSpace4,floor((NSWidth([self bounds])-528)/2)+LMSpace4);
}
- (CGFloat)sectionGap { return NSHeight([self bounds])<592 ? LMSpace2 : LMSpace3; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (!primary) return;
    CGFloat x = [self margin], w = NSWidth([self bounds])-2*x, right = x+w;
    CGFloat column = LMSizeMessageRow, h = LMSizeRow, gap = LMSpace2;
    // Keep top controls aligned with capture-test coordinates and reserve a
    // fixed 140-unit movie panel so device selectors and the mic meter never shift layout.
    BOOL compact = NSHeight([self bounds])<592;
    CGFloat rowGap = compact ? LMSpace1 : gap;
    CGFloat secGap = [self sectionGap];
    CGFloat mediaHeight = 140;
    CGFloat kindH = compact ? h : LMSizeTouchTarget;
    CGFloat modeH = compact ? LMSpace10 : LMSizeMessageRow+LMSpace1;
    CGFloat modeGap = compact ? LMSpace1 : LMSpace3;
    CGFloat optsH = compact ? LMSizeControl : h;
    CGFloat contentHeight = kindH + rowGap + modeH + modeGap
        + h + rowGap + LMSpace8 + secGap
        + optsH + mediaHeight + rowGap
        + h + secGap
        + LMSizeControl + LMSpace1
        + LMTypeLabelHeight + LMSpace1
        + h;
    CGFloat y = compact ? LMSpace1 : LMSpace3;
    BOOL centered = NSWidth([self bounds]) > 568 || NSHeight([self bounds]) > 640;
    if (centered) {
        CGFloat extraH = NSHeight([self bounds]) - (contentHeight + 2 * LMSpace3);
        if (extraH > LMSpace6) y = LMSpace3 + floor(extraH * 0.44);
    }
    [kind setFrame:NSMakeRect(x,y,w,kindH)];
    y = NSMaxY([kind frame])+rowGap;
    [mode setFrame:NSMakeRect(x,y,w,modeH)];
    y = NSMaxY([mode frame])+modeGap;
    [targetLabel setFrame:NSMakeRect(x,y+gap,column,LMTypeLabelHeight)];
    [outputs setFrame:NSMakeRect(x+column,y,w-column,h)];
    [windows setFrame:NSMakeRect(x+column,y,w-2*column-gap,h)];
    [[controls objectForKey:@"pickWindow"] setFrame:NSMakeRect(right-column,y,column,h)];
    [area setFrame:NSMakeRect(x,y+gap,w-188,LMTypeLabelHeight)];
    [[controls objectForKey:@"pickRegion"] setFrame:NSMakeRect(right-180,y,108,h)];
    [[controls objectForKey:@"clearRegion"] setFrame:NSMakeRect(right-64,y,64,h)];
    y += h+rowGap;
    [delayLabel setFrame:NSMakeRect(x,y+gap,column,LMTypeLabelHeight)];
    [delay setFrame:NSMakeRect(x+column,y,w-column,LMSpace8)];
    y = NSMaxY([delay frame])+secGap;
    CGFloat split = round(w*.44);
    [[controls objectForKey:@"pointer"] setFrame:NSMakeRect(x,y,split,LMSizeControl)];
    [[controls objectForKey:@"clipboard"] setFrame:NSMakeRect(x+split,y,w-split,LMSizeControl)];
    y += optsH;
    [transition stop]; [transition release];
    transition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [transition exchange:still with:movie frame:NSMakeRect(x,y,w,mediaHeight)];
    [[controls objectForKey:@"sound"] setFrame:NSMakeRect(0,2,split,LMSizeControl)];
    CGFloat checkW = 144, choiceX = 148, choiceW = MAX(120, w-choiceX);
    CGFloat rowY[3] = {0, 42, 104};
    for (int i=0; i<3; i++) {
        [[controls objectForKey:[self inputKey:i]] setFrame:NSMakeRect(0,rowY[i]+2,checkW,LMSizeControl)];
        [inputChoices[i] setFrame:NSMakeRect(choiceX,rowY[i],choiceW,h)];
    }
    [micStatusLabel setFrame:NSMakeRect(choiceX,83,micMuted ? MAX(80,choiceW-84) : 42,LMTypeCaptionHeight)];
    [micMeter setFrame:NSMakeRect(choiceX+44,82,MAX(60,choiceW-44),18)];
    [unmuteButton setFrame:NSMakeRect(w-76,79,76,24)];
    [transition setExpanded:[kind selectedIndex]==1 animated:NO];
    y += mediaHeight+rowGap;
    [destination setFrame:NSMakeRect(x+LMSizeIcon+gap,y+gap,w-136,LMTypeLabelHeight)];
    [[controls objectForKey:@"chooseFolder"] setFrame:NSMakeRect(right-96,y,96,h)];
    y += h+[self sectionGap];
    [[controls objectForKey:@"editLast"] setFrame:NSMakeRect(right-308,y,136,LMSizeControl)];
    [[controls objectForKey:@"copyLast"] setFrame:NSMakeRect(right-164,y,72,LMSizeControl)];
    [[controls objectForKey:@"revealLast"] setFrame:NSMakeRect(right-84,y,84,LMSizeControl)];
    y += LMSizeControl+LMSpace1;
    [note setFrame:NSMakeRect(x,y,w,LMTypeLabelHeight)];
    y += LMTypeLabelHeight+LMSpace1;
    [[controls objectForKey:@"cancel"] setFrame:NSMakeRect(right-272,y,88,h)];
    [primary setFrame:NSMakeRect(right-176,y,176,h)];
    [self setNeedsDisplay:YES];
}
- (void)controlAction:(id)sender {
    if (sender == kind) {
        [self send:@"kind" value:[kind selectedIndex] ? @"recording" : @"screenshot"];
        return;
    }
    if (sender == mode) {
        [self send:@"mode" value:[mode selectedIndex]==0 ? @"selection" : [mode selectedIndex]==1 ? @"window" : @"screen"];
        return;
    }
    if (sender == delay) {
        int seconds[] = {0,3,5,10};
        [self send:@"delay" value:[NSNumber numberWithInt:seconds[[delay selectedIndex]]]];
        return;
    }
    if (sender == windows || sender == outputs) {
        NSInteger idx = [sender indexOfSelectedItem] - (sender==windows);
        [self send:sender==windows ? @"windowIndex" : @"outputIndex" value:[NSNumber numberWithInteger:idx]];
        return;
    }
    for (int i=0; i<3; i++) {
        if (sender == inputChoices[i]) {
            NSString *key = [[self inputKey:i] stringByAppendingString:@"Index"];
            [self send:key value:[NSNumber numberWithInteger:[sender indexOfSelectedItem]]];
            return;
        }
    }
    NSString *key = [[controls allKeysForObject:sender] firstObject];
    if (!key || [sender isHiddenOrHasHiddenAncestor] || ![sender isEnabled]) return;
    if ([key isEqualToString:@"unmuteMic"]) {
        [self send:@"unmuteMic" value:[NSNumber numberWithBool:YES]];
        return;
    }
    if ([key isEqualToString:@"chooseFolder"]) {
        BOOL rec = [text(state, @"kind") isEqualToString:@"recording"];
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setTitle:rec ? @"Choose Recordings Folder" : @"Choose Screenshots Folder"];
        [panel setCanChooseDirectories:YES];
        [panel setCanChooseFiles:NO];
        [panel setAllowsMultipleSelection:NO];
        NSString *dir = text(state, rec ? @"videosDir" : @"picturesDir");
        [panel setDirectory:[[NSFileManager defaultManager] fileExistsAtPath:dir] ? dir : NSHomeDirectory()];
        if ([panel runModal] == NSOKButton && [[panel filenames] count]) {
            [self send:rec ? @"videosDir" : @"picturesDir" value:[[panel filenames] firstObject]];
        }
        return;
    }
    if ([key hasSuffix:@"Last"]) [self send:key value:text(state,@"lastSaved")];
    else [self send:key value:[NSNumber numberWithBool:[sender state]==NSOnState]];
}
- (void)updateChoice:(LMChoice *)choice names:(NSArray *)names index:(NSInteger)i {
    NSArray **previous = choice==windows ? &windowNames : choice==outputs ? &outputNames : NULL;
    if (!previous) {
        for (int k=0; k<3; k++) if (choice == inputChoices[k]) { previous = &inputChoiceNames[k]; break; }
    }
    if (!previous) return;
    if (![names isEqual:*previous]) {
        [*previous release]; *previous = [names copy];
        [choice removeAllItems];
        if (choice==windows) [choice addItemWithTitle:@"Pick on screen…"];
        for (NSString *name in names) {
            NSString *label = name;
            int n = 2;
            while ([choice indexOfItemWithTitle:label]>=0)
                label = [NSString stringWithFormat:@"%@ (%d)",name,n++];
            [choice addItemWithTitle:label];
        }
    }
    if ([choice numberOfItems] > 0) {
        NSInteger safe = MAX(0, MIN(i, [choice numberOfItems]-1));
        [choice selectItemAtIndex:safe];
    }
    [choice setToolTip:[choice titleOfSelectedItem]];
}
- (void)refreshMicFeedback {
    LMPalette p = LMPaletteCurrent();
    BOOL rec = [text(state,@"kind") isEqual:@"recording"];
    NSButton *micBox = [controls objectForKey:@"micAudio"];
    BOOL micOn = rec && [micBox state] == NSOnState && [micBox isEnabled] && number(state,@"micAudioAvailable");
    CGFloat w = NSWidth([self bounds])-2*[self margin];
    CGFloat choiceX = 148, choiceW = MAX(120, w-choiceX);
    if (!micOn) {
        [micStatusLabel setHidden:YES];
        [micMeter setHidden:YES];
        [unmuteButton setHidden:YES];
        [unmuteButton setEnabled:NO];
        [micMeter reset];
        return;
    }
    if (micMuted) {
        [micMeter setHidden:YES];
        [micMeter reset];
        [micStatusLabel setFrame:NSMakeRect(choiceX,83,MAX(80,choiceW-84),LMTypeCaptionHeight)];
        [micStatusLabel setStringValue:@"Microphone is muted"];
        [micStatusLabel setTextColor:LMRawColor(p.ink)];
        [micStatusLabel setHidden:NO];
        [unmuteButton setHidden:NO];
        [unmuteButton setEnabled:YES];
    } else {
        [unmuteButton setHidden:YES];
        [unmuteButton setEnabled:NO];
        [micStatusLabel setFrame:NSMakeRect(choiceX,83,42,LMTypeCaptionHeight)];
        [micStatusLabel setStringValue:@"Level"];
        [micStatusLabel setTextColor:LMRawColor(p.mutedStrong)];
        [micStatusLabel setHidden:NO];
        [micMeter setHidden:NO];
    }
}
- (void)render {
    LMPalette p = LMPaletteCurrent();
    BOOL rec = [text(state,@"kind") isEqual:@"recording"];
    NSInteger target = [text(state,@"mode") isEqual:@"selection"] ? 0 : [text(state,@"mode") isEqual:@"window"] ? 1 : 2;
    BOOL region = number(state,@"hasRegion");
    [kind setSelectedIndex:rec];
    [mode setSelectedIndex:target];
    [targetLabel setHidden:target==0];
    [targetLabel setStringValue:target==1 ? @"Window" : @"Display"];
    [targetLabel setTextColor:LMRawColor(p.ink)]; [delayLabel setTextColor:LMRawColor(p.ink)];
    [transition setExpanded:rec animated:presented];
    [self updateChoice:windows names:field(state,@"windows") index:number(state,@"windowIndex")+1];
    [self updateChoice:outputs names:field(state,@"outputs") index:number(state,@"outputIndex")];
    [windows setHidden:target!=1]; [outputs setHidden:target!=2];
    [area setHidden:target!=0];
    [area setStringValue:region ? text(state,@"regionText") : @"Choose an area on screen"];
    [[controls objectForKey:@"pickRegion"] setHidden:target!=0];
    [[controls objectForKey:@"clearRegion"] setHidden:target!=0];
    [[controls objectForKey:@"clearRegion"] setEnabled:region];
    [[controls objectForKey:@"pickWindow"] setHidden:target!=1];
    int seconds = number(state,@"delay");
    [delay setSelectedIndex:seconds==10 ? 3 : seconds==5 ? 2 : seconds==3 ? 1 : 0];
    NSButton *copy = [controls objectForKey:@"clipboard"];
    [copy setTitle:rec ? @"Copy file after recording" : @"Copy image after capture"];
    [copy setFont:LMFont(LMTypeLabelSize,NO)];
    for (int i=0; i<6; i++) {
        NSString *key = i<3 ? [self inputKey:i] : i==3 ? @"pointer" : i==4 ? @"clipboard" : @"sound";
        NSButton *box = [controls objectForKey:key];
        BOOL available = i==3 || i==5 || number(state,[key stringByAppendingString:@"Available"]);
        if (i<3) {
            NSString *choicesKey = [key stringByAppendingString:@"Choices"];
            NSString *choicesAvailKey = [key stringByAppendingString:@"ChoicesAvailable"];
            NSArray *choices = field(state,choicesKey);
            if (![choices count]) choices = [NSArray arrayWithObject:text(state,[key stringByAppendingString:@"Label"])];
            BOOL choicesAvail = number(state,choicesAvailKey);
            BOOL canToggle = available || (choicesAvail && number(state,key));
            [self updateChoice:inputChoices[i] names:choices index:number(state,[key stringByAppendingString:@"Index"])];
            [inputChoices[i] setEnabled:rec && choicesAvail];
            [box setEnabled:rec && canToggle];
            [box setState:canToggle && number(state,key) ? NSOnState : NSOffState];
            [box setToolTip:[inputChoices[i] titleOfSelectedItem]];
        } else {
            [box setEnabled:available && (i!=5 || !rec)];
            [box setState:available && number(state,key) ? NSOnState : NSOffState];
        }
    }
    micMuted = number(state,@"micMuted");
    [self refreshMicFeedback];
    NSString *dir = shortPath(text(state,rec ? @"videosDir" : @"picturesDir"));
    [destination setStringValue:[NSString stringWithFormat:@"%@ in %@",rec ? @"MP4" : @"PNG",dir]];
    [destination setToolTip:dir];
    [destination setTextColor:LMRawColor(p.ink)]; [area setTextColor:LMRawColor(p.ink)];
    NSString *last = text(state,@"lastSaved");
    for (NSString *key in controls)
        if ([key hasSuffix:@"Last"]) [[controls objectForKey:key] setHidden:![last length]];
    NSString *editTitle = [last hasSuffix:@".mp4"] ? @"Edit Recording" : @"Edit Screenshot";
    [(LMBarButton *)[controls objectForKey:@"editLast"] configure:editTitle label:editTitle selected:NO palette:p];
    [[controls objectForKey:@"copyLast"] setEnabled:number(state,@"clipboardAvailable")];
    BOOL picking = (target==0 && !region) || (target==1 && number(state,@"windowIndex")<0);
    NSString *verb = rec ? @"Record" : @"Capture";
    [primary setEnabled:!(rec && number(state,@"checkingAudio"))];
    NSString *startTitle = picking ? [NSString stringWithFormat:@"Select & %@…",verb] :
        rec ? @"Start Recording" : @"Take Screenshot";
    [primary configure:startTitle label:startTitle selected:NO palette:p];
    for (NSString *key in controls) {
        id ctrl = [controls objectForKey:key];
        if ([ctrl isKindOfClass:[LMBarButton class]]) {
            LMBarButton *bar = (LMBarButton *)ctrl;
            [bar configure:[bar command] label:[bar title] selected:NO palette:p];
        }
    }
    NSString *status = text(state,@"note");
    [note setTextColor:LMRawColor(number(state,@"error") ? p.critical : p.mutedStrong)];
    [note setStringValue:[status length] ? status :
        target==1 ? @"Captures this area, including any windows in front." :
        rec ? @"Press Print Screen to stop recording." :
        seconds ? @"Press Print Screen to cancel during the countdown." : @""];
    [note setToolTip:[note stringValue]];
    [order removeAllObjects];
    [order addObject:[kind selectedButton]]; [order addObject:[mode selectedButton]];
    if (target) [order addObject:target==1 ? windows : outputs];
    for (NSString *key in [@"pickRegion clearRegion pickWindow delay pointer clipboard sound deviceAudio micAudio webcam chooseFolder editLast copyLast revealLast cancel start" componentsSeparatedByString:@" "]) {
        NSControl *item = [controls objectForKey:key];
        if ([key isEqual:@"delay"]) [order addObject:[delay selectedButton]];
        else if ([key isEqual:@"sound"]) {
            if (!rec && [item isEnabled]) [order addObject:item];
        } else if ([key isEqual:@"deviceAudio"] || [key isEqual:@"micAudio"] || [key isEqual:@"webcam"]) {
            if (rec) {
                int idx = [key isEqual:@"deviceAudio"] ? 0 : [key isEqual:@"micAudio"] ? 1 : 2;
                if ([item isEnabled]) [order addObject:item];
                if ([inputChoices[idx] isEnabled]) [order addObject:inputChoices[idx]];
                if (idx == 1 && ![unmuteButton isHidden] && [unmuteButton isEnabled]) [order addObject:unmuteButton];
            }
        } else if (![item isHidden] && [item isEnabled]) [order addObject:item];
    }
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSControl class]] && ![order containsObject:focus])
        [[self window] makeFirstResponder:[kind selectedButton]];
    [self setNeedsDisplay:YES];
}
// Draw the shortcut as a key, keeping the explanation outside the key face.
- (CGFloat)key:(NSString *)key meaning:(NSString *)label x:(CGFloat)x center:(CGFloat)cy {
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize,YES), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName,nil];
    NSSize size = [key sizeWithAttributes:attrs];
    CGFloat width = MAX(LMSizeIcon,ceil(size.width)+LMSpace3);
    NSRect r = NSMakeRect(x,cy-LMSizeIcon/2,width,LMSizeIcon);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    [LMRawColor(p.controlBg) set]; [path fill];
    [LMRawColor(p.borderStrong) set]; [path stroke];
    [key drawAtPoint:NSMakePoint(round(NSMidX(r)-size.width/2),round(cy-size.height/2)) withAttributes:attrs];
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize,NO),NSFontAttributeName,
        LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,nil];
    size = [label sizeWithAttributes:attrs];
    x = NSMaxX(r)+LMSpace2;
    [label drawAtPoint:NSMakePoint(x,round(cy-size.height/2)) withAttributes:attrs];
    return ceil(x+size.width)+LMSpace4;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat x = [self margin], w = NSWidth([self bounds])-2*x;
    if ([self hasCard]) {
        [LMRawColor(p.sidebarBg) setFill];
        NSRectFill([self bounds]);
        CGFloat topY = NSMinY([kind frame]);
        CGFloat contentHeight = NSMaxY([primary frame]) - topY;
        NSRect cardRect = NSMakeRect(x - LMSpace5, topY - LMSpace4,
                                     w + 2 * LMSpace5, contentHeight + 2 * LMSpace4);
        cardRect = NSIntersectionRect(cardRect, NSInsetRect([self bounds], LMSpace2, LMSpace2));
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cardRect, 0.5, 0.5)
            xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
        [LMRawColor(p.windowBg) setFill];
        [card fill];
        [LMRawColor(p.border) setStroke];
        [card setLineWidth:LMStrokeRule];
        [card stroke];
    } else {
        [LMRawColor(p.windowBg) setFill];
        NSRectFill([self bounds]);
    }
    NSRect row = [[controls objectForKey:@"editLast"] frame];
    CGFloat y = NSMidY([[controls objectForKey:@"chooseFolder"] frame]);
    LMDrawIcon(LMIconFolder,NSMakeRect(x,y-LMSizeIcon/2,LMSizeIcon,LMSizeIcon),LMRawColor(p.accentText),NO);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(x,NSMaxY([delay frame])+[self sectionGap]/2,w,LMStrokeRule));
    NSRectFill(NSMakeRect(x,NSMinY(row)-[self sectionGap]/2,w,LMStrokeRule));
    if ([text(state,@"lastSaved") length]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize,YES), NSFontAttributeName,
            LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
        [LMFit(@"Last capture", w-310, attrs) drawInRect:NSMakeRect(x,NSMidY(row)-LMSpace2,w-310,LMTypeCaptionSize+6)
            withAttributes:attrs];
    } else {
        CGFloat next = [self key:@"S" meaning:@"Screenshot" x:x center:NSMidY(row)];
        next = [self key:@"R" meaning:@"Record" x:next center:NSMidY(row)];
        next = [self key:@"1–3" meaning:@"Target" x:next center:NSMidY(row)];
        if (next+110 <= x+w) [self key:@"Return" meaning:@"Start" x:next center:NSMidY(row)];
    }
    [self key:@"Esc" meaning:@"Cancel" x:x center:NSMidY([primary frame])];
}
- (BOOL)handleKeyEvent:(NSEvent *)event {
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[LMChoiceMenu class]] ||
        [event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask)) return NO;
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    if (![chars length]) return NO;
    unichar c = [chars characterAtIndex:0];
    if (c=='\t' || c==NSBackTabCharacter) {
        NSInteger n = [order count], i = [order indexOfObjectIdenticalTo:focus];
        BOOL back = c==NSBackTabCharacter || ([event modifierFlags]&NSShiftKeyMask);
        NSView *next = [order objectAtIndex:i==NSNotFound ? (back ? n-1 : 0) : (i+n+(back ? -1 : 1))%n];
        [[self window] makeFirstResponder:next];
        [next scrollRectToVisible:[next bounds]];
        return YES;
    }
    if (c==27) { [self send:@"cancel" value:nil]; return YES; }
    if (c=='\r' || c=='\n' || c==NSEnterCharacter) {
        if (![event isARepeat]) {
            if ([focus isKindOfClass:[LMChoice class]]) [focus keyDown:event];
            else if ([focus isKindOfClass:[LMBarButton class]] && ![focus isKindOfClass:[LMSegmentButton class]])
                [(LMBarButton *)focus accessibilityPerformPress];
            else if ([focus isKindOfClass:[NSButton class]] && ![focus isKindOfClass:[LMBarButton class]])
                [focus performClick:nil];
            else [self send:@"start" value:nil];
        }
        return YES;
    }
    if (c>='1' && c<='3') {
        [(LMBarButton *)[mode buttonAtIndex:c-'1'] pulseShortcut];
        [self send:@"mode" value:c=='1' ? @"selection" : c=='2' ? @"window" : @"screen"];
        return YES;
    }
    if (c=='s' || c=='r') {
        [(LMBarButton *)[kind buttonAtIndex:c=='s' ? 0 : 1] pulseShortcut];
        [self send:@"kind" value:c=='s' ? @"screenshot" : @"recording"];
        return YES;
    }
    return NO;
}
@end

@interface CaptureApp : NSObject
@end

@implementation CaptureApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect r = NSMakeRect(0, 0, 528, 592);
    CaptureWindow *window = [[CaptureWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Screenshots & Recording"];
    [window setAcceptsMouseMovedEvents:YES];
    [window setBackgroundColor:LMRawColor(LMPaletteCurrent().windowBg)];
    CaptureView *view = [[[CaptureView alloc] initWithFrame:r] autorelease];
    [window setContentView:[[[LMViewport alloc] initWithSurface:view minimum:NSMakeSize(440,532) limit:0] autorelease]];
    [window setContentMinSize:NSMakeSize(448, 548)];
    [window restoreUtilityGeometry:nil];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    CaptureApp *delegate = [CaptureApp new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release];
    [pool drain];
    return 0;
}

// SPDX-License-Identifier: GPL-2.0-or-later
// Native GNUstep AppKit UI for LumenStep Screenshot, Screen Recording & Offline Inspect.
// Configuration and result inspection only. Capture stays in the shell after this utility closes.
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenViewport.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenTransition.inc"
#import "../kit/LumenProgress.inc"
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
static NSString *text(NSDictionary *d, NSString *key) {
    id v = field(d, key);
    return [v isKindOfClass:[NSString class]] ? v : @"";
}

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

static void drawKindGlyph(int idx, CGFloat cx, CGFloat cy, NSColor *color) {
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    if (idx == 0) {
        // Screenshot: camera body + lens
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
    } else if (idx == 1) {
        // Record: circle + filled dot
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 7, cy - 7, 14, 14)];
        [ring setLineWidth:1.6];
        [ring stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3.8, cy - 3.8, 7.6, 7.6)] fill];
    } else {
        // Inspect: viewfinder corner brackets framing crisp text/scan lines
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p setLineWidth:1.6];
        [p setLineCapStyle:NSRoundLineCapStyle];
        [p setLineJoinStyle:NSRoundLineJoinStyle];
        CGFloat o = 7.2, arm = 3.6;
        // TL
        [p moveToPoint:NSMakePoint(cx - o, cy - o + arm)];
        [p lineToPoint:NSMakePoint(cx - o, cy - o)];
        [p lineToPoint:NSMakePoint(cx - o + arm, cy - o)];
        // TR
        [p moveToPoint:NSMakePoint(cx + o - arm, cy - o)];
        [p lineToPoint:NSMakePoint(cx + o, cy - o)];
        [p lineToPoint:NSMakePoint(cx + o, cy - o + arm)];
        // BL
        [p moveToPoint:NSMakePoint(cx - o, cy + o - arm)];
        [p lineToPoint:NSMakePoint(cx - o, cy + o)];
        [p lineToPoint:NSMakePoint(cx - o + arm, cy + o)];
        // BR
        [p moveToPoint:NSMakePoint(cx + o - arm, cy + o)];
        [p lineToPoint:NSMakePoint(cx + o, cy + o)];
        [p lineToPoint:NSMakePoint(cx + o, cy + o - arm)];
        // Three scan/text lines
        [p moveToPoint:NSMakePoint(cx - 3.8, cy - 2.8)];
        [p lineToPoint:NSMakePoint(cx + 3.8, cy - 2.8)];
        [p moveToPoint:NSMakePoint(cx - 3.8, cy)];
        [p lineToPoint:NSMakePoint(cx + 3.8, cy)];
        [p moveToPoint:NSMakePoint(cx - 3.8, cy + 2.8)];
        [p lineToPoint:NSMakePoint(cx + 1.4, cy + 2.8)];
        [p stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}

static CGFloat drawShortcutKey(NSString *key, NSString *label, CGFloat x, CGFloat cy) {
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize, YES), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    NSSize size = [key sizeWithAttributes:attrs];
    CGFloat width = MAX(LMSizeIcon, ceil(size.width) + LMSpace3);
    NSRect r = NSMakeRect(x, cy - LMSizeIcon / 2, width, LMSizeIcon);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    [LMRawColor(p.controlBg) set];
    [path fill];
    [LMRawColor(p.borderStrong) set];
    [path stroke];
    [key drawAtPoint:NSMakePoint(round(NSMidX(r) - size.width / 2), round(cy - size.height / 2)) withAttributes:attrs];
    attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize, NO), NSFontAttributeName, LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
    size = [label sizeWithAttributes:attrs];
    x = NSMaxX(r) + LMSpace2;
    [label drawAtPoint:NSMakePoint(x, round(cy - size.height / 2)) withAttributes:attrs];
    return ceil(x + size.width) + LMSpace3;
}

@interface LMBarButton (LMCaptureFeedback)
- (void)pulseShortcut;
@end
@implementation LMBarButton (LMCaptureFeedback)
- (void)pulseShortcut { LMControlActivate(&motion, self); }
@end

@interface CaptureSegments : LMSegments {
    int glyphGroup;
}
- (void)setGlyphGroup:(int)group;
@end
@implementation CaptureSegments
- (void)setGlyphGroup:(int)group {
    glyphGroup = group;
    [self setNeedsDisplay:YES];
}
- (void)drawSymbolAtIndex:(NSInteger)i inRect:(NSRect)r color:(NSColor *)ink {
    if (!glyphGroup) return;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMidX(r) yBy:NSMidY(r)];
    BOOL kind = (glyphGroup == 1);
    [t scaleBy:NSWidth(r) / (kind ? LMSizeIcon : LMSizeControl)];
    [t concat];
    if (kind) drawKindGlyph((int)i, 0, 0, ink);
    else drawModeGlyph((int)i, 0, 0, ink);
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface CaptureStatus : NSTextField
@end
@implementation CaptureStatus
- (void)lumenAccessibilityStatus {}
- (NSString *)accessibilityLabel { return [self stringValue]; }
@end

@interface CaptureSwatchView : NSView {
    NSString *hexString;
}
- (void)setHexString:(NSString *)hex;
@end
@implementation CaptureSwatchView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [hexString release]; [super dealloc]; }
- (void)setHexString:(NSString *)hex {
    if ([hexString isEqualToString:hex]) return;
    [hexString release];
    hexString = [hex copy];
    [self setToolTip:hexString ?: @""];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return [hexString length] ? [NSString stringWithFormat:@"Dominant color %@", hexString] : @"Color swatch";
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSColor *raw = LMColorFromHex(hexString);
    if (!raw) return;
    LMPalette p = LMPaletteCurrent();
    NSRect box = NSInsetRect([self bounds], 0.5, 0.5);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    // Raw unremapped color value so dark/tinted themes never alter the inspected swatch.
    [raw setFill];
    [path fill];
    [LMRawColor(p.borderStrong) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end

@interface FileModeView : LMRevealView {
@public
    NSView *folderAnchor;
    NSView *lastRowAnchor;
    CGFloat sectionGap;
    BOOL hasLastSaved;
}
@end
@implementation FileModeView
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]);
    if (folderAnchor) {
        CGFloat y = NSMidY([folderAnchor frame]);
        LMDrawIcon(LMIconFolder, NSMakeRect(0, y - LMSizeIcon / 2, LMSizeIcon, LMSizeIcon), LMRawColor(p.accentText), NO);
    }
    if (lastRowAnchor) {
        NSRect row = [lastRowAnchor frame];
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, NSMinY(row) - sectionGap / 2, w, LMStrokeRule));
        if (hasLastSaved) {
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
                LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil];
            [LMFit(@"Last capture", MAX(0, w - 310), attrs)
                drawInRect:NSMakeRect(0, NSMidY(row) - LMSpace2, MAX(0, w - 310), LMTypeCaptionSize + 6)
                withAttributes:attrs];
        } else {
            CGFloat next = drawShortcutKey(@"S", @"Shot", 0, NSMidY(row));
            next = drawShortcutKey(@"R", @"Rec", next, NSMidY(row));
            next = drawShortcutKey(@"I", @"Inspect", next, NSMidY(row));
            if (next + 100 <= w) next = drawShortcutKey(@"1–3", @"Target", next, NSMidY(row));
            if (next + 104 <= w) drawShortcutKey(@"Return", @"Start", next, NSMidY(row));
        }
    }
}
@end

@interface InspectModeView : LMRevealView {
@public
    NSRect cardRect;
    NSRect codeChipRect;
    NSRect textBoxRect;
    BOOL showEmpty;
    BOOL showLoading;
    BOOL showCodes;
    BOOL showTextBox;
    NSString *codeTypeLabel;
}
@end
@implementation InspectModeView
- (void)dealloc { [codeTypeLabel release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Inspect result"; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    if (!NSIsEmptyRect(cardRect)) {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cardRect, 0.5, 0.5)
            xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
        [LMRawColor(p.sidebarBg) setFill];
        [card fill];
        [LMRawColor(p.border) setStroke];
        [card setLineWidth:LMStrokeRule];
        [card stroke];
    }
    if (showEmpty && !NSIsEmptyRect(cardRect)) {
        CGFloat cx = NSMidX(cardRect);
        CGFloat cy = NSMinY(cardRect) + floor(NSHeight(cardRect) * 0.31);
        NSBezierPath *plate = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 22, cy - 22, 44, 44)];
        [LMRawColor(p.accentSoft) setFill];
        [plate fill];
        drawKindGlyph(2, cx, cy, LMRawColor(p.accentText));
    }
    if (showCodes && !NSIsEmptyRect(codeChipRect)) {
        NSBezierPath *chip = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(codeChipRect, 0.5, 0.5)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.accentSoft) setFill];
        [chip fill];
        [LMRawColor(p.accentBorder) setStroke];
        [chip setLineWidth:LMStrokeRule];
        [chip stroke];
        if ([codeTypeLabel length]) {
            BOOL rtl = LMViewIsRTL(self);
            NSRect badgeR = LMLogicalRect(codeChipRect,
                NSMakeRect(NSMinX(codeChipRect) + 8, NSMinY(codeChipRect) + 10, 34, LMTypeCaptionHeight), rtl);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
                LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
            [LMFit(codeTypeLabel, NSWidth(badgeR), attrs) drawInRect:badgeR withAttributes:attrs];
        }
    }
    if (showTextBox && !NSIsEmptyRect(textBoxRect)) {
        NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(textBoxRect, 0.5, 0.5)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [LMRawColor(p.canvas) setFill];
        [box fill];
        [LMRawColor(p.border) setStroke];
        [box setLineWidth:LMStrokeRule];
        [box stroke];
    }
}
@end

@interface CaptureView : NSView {
    NSDictionary *state;
    NSString *reviewToken;
    NSMutableData *pending;
    NSMutableDictionary *controls;
    NSMutableArray *order;
    BOOL waitingForMenu, hasSocket, presented;
    LMSegments *kind, *mode, *delay;
    FileModeView *fileModePane;
    InspectModeView *inspectPane;
    LMTransition *modeTransition;
    LMRevealView *still, *movie;
    LMTransition *transition;
    LMChoice *windows, *outputs, *inputChoices[3];
    NSArray *windowNames, *outputNames, *inputChoiceNames[3];
    LMPeakMeter *micMeter;
    NSTextField *note, *area, *destination, *micStatusLabel, *targetLabel, *delayLabel;
    LMBarButton *primary, *unmuteButton;
    // Inspect mode controls
    LMLoadingIndicator *inspectLoading;
    NSTextField *inspectLoadingLabel, *inspectEmptyTitle, *inspectEmptyBody;
    CaptureSwatchView *inspectSwatch;
    NSTextField *inspectHexLabel, *inspectCodeField, *inspectTextEmpty;
    NSScrollView *inspectTextScroll;
    NSTextView *inspectText;
    NSInteger inspectSeqShown;
    NSInteger activeCodeIndex;
    BOOL micMuted;
}
- (void)send:(NSString *)key value:(id)value;
- (void)applyUpdates;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)build;
- (void)layoutInspectContents;
- (NSString *)inputKey:(int)i;
- (void)refreshMicFeedback;
- (void)render;
@end

@interface CaptureWindow : LMUtilityWindow
@end

@implementation CaptureWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMReview *review = [LMReview activeIn:self];
    if (review) {
        if (([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask)) &&
            [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"])
            return [LMReview cancelActiveIn:self];
        return [review performKeyEquivalent:event];
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    LMReview *review = [LMReview activeIn:self];
    if (review && [event type] == NSKeyDown) {
        if (![self performKeyEquivalent:event]) [super sendEvent:event];
        return;
    }
    CaptureView *view = (CaptureView *)[(LMViewport *)[self contentView] surface];
    if ([event type] == NSKeyDown && [view handleKeyEvent:event]) return;
    [super sendEvent:event];
}
@end

@implementation CaptureView

- (BOOL)isFlipped { return YES; }

- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"]
        ? NSUserInterfaceLayoutDirectionRightToLeft
        : [super userInterfaceLayoutDirection];
}

- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    pending = [NSMutableData new];
    controls = [NSMutableDictionary new];
    order = [NSMutableArray new];
    inspectSeqShown = -1;
    activeCodeIndex = 0;

    struct stat st;
    hasSocket = (fstat(0, &st) == 0 && S_ISSOCK(st.st_mode));

    state = [[NSDictionary dictionaryWithObjectsAndKeys:
        @"screen", @"mode",
        @"screenshot", @"kind",
        [NSNumber numberWithBool:NO], @"scroll",
        [NSNumber numberWithBool:YES], @"pointer",
        [NSNumber numberWithBool:YES], @"sound",
        [NSNumber numberWithBool:YES], @"clipboard",
        [NSNumber numberWithBool:NO], @"inspectAutoCopy",
        [NSNumber numberWithBool:NO], @"inspecting",
        [NSNumber numberWithInt:0], @"inspectSeq",
        [NSNumber numberWithBool:NO], @"inspectHasImage",
        [NSNumber numberWithBool:NO], @"deviceAudio",
        [NSNumber numberWithBool:NO], @"micAudio",
        [NSNumber numberWithBool:YES], @"micAgc",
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
        [NSArray arrayWithObject:@"No microphone"], @"micAudioChoices",
        [NSArray arrayWithObject:@"No webcam detected"], @"webcamChoices",
        [NSNumber numberWithInt:0], @"micAudioIndex",
        [NSNumber numberWithInt:0], @"webcamIndex",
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
    [reviewToken release];
    [pending release];
    [controls release];
    [order release];
    [transition stop]; [transition release];
    [modeTransition stop]; [modeTransition release];
    [windowNames release]; [outputNames release];
    for (int i = 0; i < 3; i++) [inputChoiceNames[i] release];
    [super dealloc];
}

- (void)appearanceChanged:(NSNotification *)notification {
    (void)notification;
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    if ([self window]) [[self window] setBackgroundColor:LMRawColor(p.windowBg)];
    [[self superview] setNeedsDisplay:YES];
    [outputs setNeedsDisplay:YES];
    [windows setNeedsDisplay:YES];
    for (int i = 0; i < 3; i++) [inputChoices[i] setNeedsDisplay:YES];
    [micMeter setNeedsDisplay:YES];
    [unmuteButton setNeedsDisplay:YES];
    [inspectSwatch setNeedsDisplay:YES];
    [inspectLoading setNeedsDisplay:YES];
    [fileModePane setNeedsDisplay:YES];
    [inspectPane setNeedsDisplay:YES];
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
        NSDictionary *review = field(next, @"demoReview");
        if (review) {
            NSString *summary = [NSString stringWithFormat:
                @"This recording can show\n\n• %@\n\nOther apps may show private text. Pausing restores privacy for the rest of this recording.",
                [[review objectForKey:@"items"] componentsJoinedByString:@"\n• "]];
            LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:0 title:@"Use Demo Mode for this recording?"
                    explanation:summary confirm:@"Use Demo Mode" target:self action:@selector(reviewedDemo:)];
            if (sheet) {
                [primary setKeyEquivalent:@""];
                [sheet requireExplicitConfirmation];
                [reviewToken release];
                reviewToken = [text(review, @"token") copy];
            }
            continue;
        }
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

- (void)reviewedDemo:(LMReview *)review {
    [primary setKeyEquivalent:@"\r"];
    [[controls objectForKey:@"useDemo"] setState:NSOffState];
    [self send:[review confirmed] ? @"confirmDemo" : @"cancelDemo" value:reviewToken];
    [reviewToken release];
    reviewToken = nil;
}

- (void)send:(NSString *)key value:(id)value {
    if ([key isEqual:@"start"] && [text(state, @"kind") isEqual:@"recording"]
            && [[controls objectForKey:@"useDemo"] state] == NSOnState) key = @"reviewDemo";
    if (!hasSocket) {
        NSMutableDictionary *copy = [[state mutableCopy] autorelease];
        if ([key isEqualToString:@"scroll"]) {
            BOOL on = [value boolValue];
            [copy setObject:[NSNumber numberWithBool:on] forKey:@"scroll"];
            if (on) {
                [copy setObject:@"screenshot" forKey:@"kind"];
                [copy setObject:@"window" forKey:@"mode"];
            }
            [state release];
            state = [copy retain];
            [self render];
        } else if ([key isEqualToString:@"mode"] || [key isEqualToString:@"kind"] ||
            [key isEqualToString:@"sound"] || [key isEqualToString:@"pointer"] ||
            [key isEqualToString:@"clipboard"] || [key isEqualToString:@"inspectAutoCopy"] ||
            [key isEqualToString:@"deviceAudio"] || [key isEqualToString:@"micAudio"] ||
            [key isEqualToString:@"micAgc"] || [key isEqualToString:@"webcam"] ||
            [key isEqualToString:@"delay"]) {
            [copy setObject:value forKey:key];
            if ([key isEqualToString:@"mode"] && ![value isEqual:@"window"])
                [copy setObject:[NSNumber numberWithBool:NO] forKey:@"scroll"];
            if ([key isEqualToString:@"kind"] && ![value isEqual:@"screenshot"])
                [copy setObject:[NSNumber numberWithBool:NO] forKey:@"scroll"];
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
        BOOL isPrimary = [key isEqualToString:@"start"] || [key isEqualToString:@"inspectOpenLink"];
        LMBarButton *bar = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [bar setPrimary:isPrimary];
        [bar setOutlined:!isPrimary];
        NSString *cmd = [key isEqualToString:@"chooseFolder"] ? @"Choose save folder" : title;
        [bar configure:cmd label:title selected:NO palette:LMPaletteCurrent()];
        b = bar;
    }
    [b setTarget:self];
    [b setAction:@selector(controlAction:)];
    [parent addSubview:b];
    [controls setObject:b forKey:key];
    return b;
}

- (NSTextField *)label:(NSString *)value in:(NSView *)parent {
    NSTextField *label = [[[(value ? [NSTextField class] : [CaptureStatus class]) alloc]
        initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBezeled:NO];
    [label setBordered:NO];
    [label setDrawsBackground:NO];
    [label setFont:LMFont(LMTypeCaptionSize, NO)];
    [label setStringValue:value ?: @""];
    [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [parent addSubview:label];
    return label;
}

- (CaptureSegments *)group:(NSString *)titles frame:(NSRect)r glyphGroup:(int)g {
    CaptureSegments *group = [[[CaptureSegments alloc] initWithFrame:r
        labels:[titles componentsSeparatedByString:@"|"] target:self action:@selector(controlAction:)] autorelease];
    [group setGlyphGroup:g];
    [self addSubview:group];
    return group;
}

- (void)build {
    [self setAutoresizesSubviews:NO];
    kind = [self group:@"Screenshot|Record|Inspect" frame:NSZeroRect glyphGroup:1];
    [kind setSymbolSize:LMSizeIcon aboveTitle:NO];
    mode = [self group:@"Selection|Window|Full Screen" frame:NSZeroRect glyphGroup:2];
    [mode setSymbolSize:LMSizeControl aboveTitle:YES];
    targetLabel = [self label:@"" in:self];
    delayLabel = [self label:@"Delay" in:self];
    [targetLabel setFont:LMFont(LMTypeLabelSize, YES)];
    [delayLabel setFont:LMFont(LMTypeLabelSize, YES)];
    area = [self label:@"" in:self];
    [self button:@"pickRegion" title:@"Draw Area…" in:self check:NO];
    [self button:@"clearRegion" title:@"Clear" in:self check:NO];
    [self button:@"pickWindow" title:@"Pick…" in:self check:NO];
    outputs = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    windows = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    for (LMChoice *choice in [NSArray arrayWithObjects:outputs, windows, nil]) {
        [choice setTarget:self];
        [choice setAction:@selector(controlAction:)];
        [choice setFont:LMFont(LMTypeLabelSize, NO)];
        [self addSubview:choice];
    }
    delay = [self group:@"None|3 s|5 s|10 s" frame:NSZeroRect glyphGroup:0];

    // File-capture mode container (Screenshot & Record)
    fileModePane = [[[FileModeView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:fileModePane];
    [self button:@"pointer" title:@"Pointer and touches" in:fileModePane check:YES];
    [self button:@"clipboard" title:@"" in:fileModePane check:YES];
    still = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    movie = [[[LMRevealView alloc] initWithFrame:NSZeroRect] autorelease];
    [fileModePane addSubview:still];
    [fileModePane addSubview:movie];
    [self button:@"sound" title:@"Shutter sound" in:still check:YES];
    NSButton *scrollBtn = [self button:@"scroll" title:@"Scroll full window" in:still check:YES];
    [scrollBtn setToolTip:@"Scroll the selected window downward and stitch one tall PNG"];
    NSButton *agcBtn = [self button:@"micAgc" title:@"Auto mic gain (AGC)" in:movie check:YES];
    [agcBtn setToolTip:@"Automatic Gain Control — normalizes quiet voice and prevents clipping"];
    [self button:@"useDemo" title:@"Use Demo Mode" in:movie check:YES];
    LMBarButton *configure = (LMBarButton *)[self button:@"configureDemo" title:@"Configure…" in:movie check:NO];
    [configure setOutlined:NO];
    [configure setToolTip:@"Configure Demo Mode in System Settings → Privacy"];
    NSArray *labels = [NSArray arrayWithObjects:@"System audio", @"Microphone", @"Webcam", nil];
    for (int i = 0; i < 3; i++) {
        [self button:[self inputKey:i] title:[labels objectAtIndex:i] in:movie check:YES];
        if (i == 0) {
            inputChoices[i] = nil;
            continue;
        }
        inputChoices[i] = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
        [inputChoices[i] setTarget:self];
        [inputChoices[i] setAction:@selector(controlAction:)];
        [inputChoices[i] setFont:LMFont(LMTypeLabelSize, NO)];
        [movie addSubview:inputChoices[i]];
    }
    micStatusLabel = [self label:@"Level" in:movie];
    micMeter = [[[LMPeakMeter alloc] initWithFrame:NSZeroRect] autorelease];
    [micMeter setToolTip:@"Microphone signal"];
    [movie addSubview:micMeter];
    unmuteButton = (LMBarButton *)[self button:@"unmuteMic" title:@"Unmute" in:movie check:NO];
    [unmuteButton configure:@"Unmute microphone" label:@"Unmute" selected:NO palette:LMPaletteCurrent()];
    destination = [self label:@"" in:fileModePane];
    [destination setFont:LMFont(LMTypeLabelSize, NO)];
    NSButton *chooseBtn = [self button:@"chooseFolder" title:@"Change…" in:fileModePane check:NO];
    fileModePane->folderAnchor = chooseBtn;
    fileModePane->lastRowAnchor = [self button:@"editLast" title:@"Edit Screenshot" in:fileModePane check:NO];
    [self button:@"copyLast" title:@"Copy" in:fileModePane check:NO];
    [self button:@"revealLast" title:@"Reveal" in:fileModePane check:NO];
    [chooseBtn setToolTip:@"Choose save folder"];
    [[controls objectForKey:@"clipboard"] setFont:LMFont(LMTypeLabelSize, NO)];

    // Offline Inspect mode container
    inspectPane = [[[InspectModeView alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:inspectPane];
    [self button:@"inspectAutoCopy" title:@"Copy text automatically" in:inspectPane check:YES];
    LMBarButton *sampleBtn = (LMBarButton *)[self button:@"inspectSamplePixel" title:@"Sample Pixel…" in:inspectPane check:NO];
    [sampleBtn setToolTip:@"Sample one logical pixel without saving a file or changing the clipboard"];

    inspectLoading = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)] autorelease];
    [inspectLoading setContained:YES];
    [inspectLoading setLabel:@"Analyzing selection offline"];
    [inspectLoading setActive:NO];
    [inspectPane addSubview:inspectLoading];

    inspectLoadingLabel = [self label:@"Analyzing selection offline…" in:inspectPane];
    [inspectLoadingLabel setFont:LMFont(LMTypeLabelSize, YES)];
    [inspectLoadingLabel setAlignment:NSCenterTextAlignment];

    inspectEmptyTitle = [self label:@"Inspect text, QR codes, and color offline" in:inspectPane];
    [inspectEmptyTitle setFont:LMFont(LMTypeLabelSize, YES)];
    [inspectEmptyTitle setAlignment:NSCenterTextAlignment];

    inspectEmptyBody = [self label:@"Capture stays local and private. Nothing is saved unless you click Save." in:inspectPane];
    [inspectEmptyBody setFont:LMFont(LMTypeCaptionSize, NO)];
    [inspectEmptyBody setAlignment:NSCenterTextAlignment];
    [[inspectEmptyBody cell] setWraps:YES];
    [[inspectEmptyBody cell] setLineBreakMode:NSLineBreakByWordWrapping];

    inspectSwatch = [[[CaptureSwatchView alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectPane addSubview:inspectSwatch];
    inspectHexLabel = [self label:@"" in:inspectPane];
    [inspectHexLabel setFont:LMFontWeight(LMTypeLabelSize, LMTypeBoldWeight)];

    [self button:@"inspectCopyHex" title:@"Copy Hex" in:inspectPane check:NO];
    [self button:@"inspectCopyImage" title:@"Copy Image" in:inspectPane check:NO];
    [self button:@"inspectSaveImage" title:@"Save" in:inspectPane check:NO];
    [self button:@"inspectClear" title:@"Clear" in:inspectPane check:NO];

    inspectCodeField = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectCodeField setEditable:NO];
    [inspectCodeField setSelectable:YES];
    [inspectCodeField setBezeled:NO];
    [inspectCodeField setBordered:NO];
    [inspectCodeField setDrawsBackground:NO];
    [inspectCodeField setFont:LMFont(LMTypeCaptionSize, NO)];
    [[inspectCodeField cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [inspectPane addSubview:inspectCodeField];

    [self button:@"inspectCycleCode" title:@"1/2" in:inspectPane check:NO];
    [self button:@"inspectCopyCode" title:@"Copy Link" in:inspectPane check:NO];
    [self button:@"inspectOpenLink" title:@"Open Link" in:inspectPane check:NO];

    inspectTextScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [inspectTextScroll setHasVerticalScroller:YES];
    [inspectTextScroll setHasHorizontalScroller:NO];
    [inspectTextScroll setBorderType:NSNoBorder];
    [inspectTextScroll setDrawsBackground:NO];
    [inspectTextScroll setAutohidesScrollers:YES];
    inspectText = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 320, 80)] autorelease];
    [inspectText setEditable:YES];
    [inspectText setSelectable:YES];
    [inspectText setRichText:NO];
    [inspectText setUsesFontPanel:NO];
    [inspectText setVerticallyResizable:YES];
    [inspectText setHorizontallyResizable:NO];
    [inspectText setTextContainerInset:NSMakeSize(6, 4)];
    [[inspectText textContainer] setWidthTracksTextView:YES];
    [inspectText setAutoresizingMask:NSViewWidthSizable];
    [inspectText setFont:LMFont(13, NO)];
    [inspectText setToolTip:@"Recognized text (editable and selectable)"];
    [inspectTextScroll setDocumentView:inspectText];
    [inspectPane addSubview:inspectTextScroll];

    inspectTextEmpty = [self label:@"No text recognized." in:inspectPane];
    [inspectTextEmpty setFont:LMFont(LMTypeCaptionSize, NO)];

    for (int i = 0; i < 3; i++) {
        NSString *sKey = [NSString stringWithFormat:@"inspectSmart%d", i];
        LMBarButton *sb = (LMBarButton *)[self button:sKey title:@"" in:inspectPane check:NO];
        [sb setTonal:YES];
        [sb setOutlined:YES];
        [sb setHidden:YES];
    }

    [self button:@"inspectCopyText" title:@"Copy Text" in:inspectPane check:NO];
    [self button:@"inspectLookup" title:@"Look Up" in:inspectPane check:NO];
    [self button:@"inspectOpenEditor" title:@"Open in Editor" in:inspectPane check:NO];
    [self button:@"inspectAssistant" title:@"Ask Assistant…" in:inspectPane check:NO];

    note = [self label:nil in:self];
    [self button:@"cancel" title:@"Cancel" in:self check:NO];
    primary = (LMBarButton *)[self button:@"start" title:@"Take Screenshot" in:self check:NO];
    [primary setKeyEquivalent:@"\r"];

    [self resizeSubviewsWithOldSize:NSZeroSize];
}

- (NSString *)inputKey:(int)i { return i == 0 ? @"deviceAudio" : i == 1 ? @"micAudio" : @"webcam"; }

- (BOOL)hasCard {
    return NSWidth([self bounds]) >= 584 || NSHeight([self bounds]) >= 648;
}

- (CGFloat)margin {
    return MAX(LMSpace4, floor((NSWidth([self bounds]) - 528) / 2) + LMSpace4);
}

- (CGFloat)sectionGap { return NSHeight([self bounds]) < 592 ? LMSpace2 : LMSpace3; }

- (void)layoutInspectContents {
    if (!inspectPane) return;
    CGFloat w = NSWidth([inspectPane bounds]);
    CGFloat paneH = NSHeight([inspectPane bounds]);
    if (w <= 0 || paneH <= 0) return;
    NSRect full = NSMakeRect(0, 0, w, paneH);
    BOOL rtl = LMViewIsRTL(self);
    BOOL compactW = w < 450;

    // Top row: auto-copy toggle + Sample Pixel…
    CGFloat sampleW = 128;
    [[controls objectForKey:@"inspectAutoCopy"] setTitle:compactW ? @"Copy text automatically" : @"Copy recognized text automatically"];
    [[controls objectForKey:@"inspectAutoCopy"] setFrame:LMLogicalRect(full, NSMakeRect(0, 0, MAX(120, w - sampleW - LMSpace2), LMSizeControl), rtl)];
    [[controls objectForKey:@"inspectSamplePixel"] setFrame:LMLogicalRect(full, NSMakeRect(w - sampleW, 0, sampleW, LMSizeControl), rtl)];

    NSRect card = NSMakeRect(0, 36, w, MAX(120, paneH - 36));
    inspectPane->cardRect = card;

    // Loading state geometry
    CGFloat cx = NSMidX(card), cy = NSMidY(card);
    [inspectLoading setFrame:NSMakeRect(round(cx - LMSizeLoadingContainer / 2.0), round(cy - 28), LMSizeLoadingContainer, LMSizeLoadingContainer)];
    [inspectLoadingLabel setFrame:NSMakeRect(16, round(cy + 16), MAX(80, w - 32), LMTypeLabelHeight)];

    // Empty state geometry
    CGFloat emptyY = NSMinY(card) + floor(NSHeight(card) * 0.31) + 32;
    [inspectEmptyTitle setFrame:NSMakeRect(18, emptyY, MAX(80, w - 36), LMTypeLabelHeight)];
    [inspectEmptyBody setFrame:NSMakeRect(28, emptyY + 24, MAX(80, w - 56), 38)];

    // Populated state geometry
    CGFloat pad = 8;
    CGFloat rowW = MAX(100, w - 2 * pad);
    CGFloat rowY = NSMinY(card) + pad;
    CGFloat g = compactW ? 4 : 6;

    // Color & image row
    [inspectSwatch setFrame:LMLogicalRect(full, NSMakeRect(pad, rowY + 5, 22, 22), rtl)];
    [inspectHexLabel setFrame:LMLogicalRect(full, NSMakeRect(pad + 28, rowY + 6, 68, LMTypeLabelHeight), rtl)];
    CGFloat copyHexW = compactW ? 78 : 84;
    [[controls objectForKey:@"inspectCopyHex"] setFrame:LMLogicalRect(full, NSMakeRect(pad + 98, rowY, copyHexW, LMSizeControl), rtl)];

    CGFloat clearW = compactW ? 52 : 58;
    CGFloat saveW = compactW ? 50 : 56;
    CGFloat copyImgW = compactW ? 88 : 96;
    CGFloat rx = pad + rowW - clearW;
    [[controls objectForKey:@"inspectClear"] setFrame:LMLogicalRect(full, NSMakeRect(rx, rowY, clearW, LMSizeControl), rtl)];
    rx -= g + saveW;
    [[controls objectForKey:@"inspectSaveImage"] setFrame:LMLogicalRect(full, NSMakeRect(rx, rowY, saveW, LMSizeControl), rtl)];
    rx -= g + copyImgW;
    [[controls objectForKey:@"inspectCopyImage"] setFrame:LMLogicalRect(full, NSMakeRect(rx, rowY, copyImgW, LMSizeControl), rtl)];

    // QR / Barcode row (only visible when codes exist)
    NSDictionary *inspect = field(state, @"inspect");
    NSArray *codes = [inspect isKindOfClass:[NSDictionary class]] ? field(inspect, @"codes") : nil;
    BOOL hasCodes = [codes isKindOfClass:[NSArray class]] && [codes count] > 0;
    BOOL hasMulti = hasCodes && [codes count] > 1;
    NSDictionary *codeEntry = hasCodes ? [codes objectAtIndex:MAX(0, MIN(activeCodeIndex, (NSInteger)[codes count] - 1))] : nil;
    BOOL isUrl = codeEntry && number(codeEntry, @"is_url");

    CGFloat codeY = rowY + LMSizeControl + 4;
    CGFloat codeH = 36;
    inspectPane->codeChipRect = hasCodes ? NSMakeRect(pad, codeY, rowW, codeH) : NSZeroRect;
    if (hasCodes) {
        CGFloat btnEnd = pad + rowW - 4;
        CGFloat openW = isUrl ? (compactW ? 86 : 94) : 0;
        CGFloat copyCodeW = isUrl ? (compactW ? 82 : 90) : (compactW ? 86 : 92);
        CGFloat cycleW = hasMulti ? 40 : 0;
        if (isUrl) {
            [[controls objectForKey:@"inspectOpenLink"] setFrame:LMLogicalRect(full, NSMakeRect(btnEnd - openW, codeY + 2, openW, LMSizeControl), rtl)];
            btnEnd -= openW + 4;
        }
        [[controls objectForKey:@"inspectCopyCode"] setFrame:LMLogicalRect(full, NSMakeRect(btnEnd - copyCodeW, codeY + 2, copyCodeW, LMSizeControl), rtl)];
        btnEnd -= copyCodeW + 4;
        if (hasMulti) {
            [[controls objectForKey:@"inspectCycleCode"] setFrame:LMLogicalRect(full, NSMakeRect(btnEnd - cycleW, codeY + 2, cycleW, LMSizeControl), rtl)];
            btnEnd -= cycleW + 4;
        }
        CGFloat fieldX = pad + 44;
        CGFloat fieldW = MAX(40, btnEnd - fieldX);
        [inspectCodeField setFrame:LMLogicalRect(full, NSMakeRect(fieldX, codeY + 10, fieldW, LMTypeCaptionHeight + 2), rtl)];
    }

    // Text actions row at bottom of card
    BOOL showAssistant = number(state, @"inspectAssistantReady");
    CGFloat actY = NSMaxY(card) - pad - LMSizeControl;
    CGFloat copyTextW = showAssistant ? 86 : 96;
    CGFloat lookupW = showAssistant ? 74 : 82;
    CGFloat editorW = showAssistant ? 110 : 122;
    CGFloat asstW = 116;
    CGFloat ax = pad;
    [[controls objectForKey:@"inspectCopyText"] setFrame:LMLogicalRect(full, NSMakeRect(ax, actY, copyTextW, LMSizeControl), rtl)];
    ax += copyTextW + LMSpace2;
    [[controls objectForKey:@"inspectLookup"] setFrame:LMLogicalRect(full, NSMakeRect(ax, actY, lookupW, LMSizeControl), rtl)];
    ax += lookupW + LMSpace2;
    [[controls objectForKey:@"inspectOpenEditor"] setFrame:LMLogicalRect(full, NSMakeRect(ax, actY, editorW, LMSizeControl), rtl)];
    ax += editorW + LMSpace2;
    [[controls objectForKey:@"inspectAssistant"] setFrame:LMLogicalRect(full, NSMakeRect(ax, actY, asstW, LMSizeControl), rtl)];

    // Dynamic offline smart-action buttons (0..3) directly above the text action row
    NSArray *smartActions = [inspect isKindOfClass:[NSDictionary class]] ? field(inspect, @"smart_actions") : nil;
    NSUInteger smartCount = (inspectPane->showTextBox && [smartActions isKindOfClass:[NSArray class]])
        ? MIN((NSUInteger)3, [smartActions count]) : 0;
    CGFloat smartH = 30;
    CGFloat smartY = actY - smartH - 4;
    if (smartCount > 0) {
        CGFloat widths[3] = {0, 0, 0};
        CGFloat totalW = 0;
        for (NSUInteger i = 0; i < smartCount; i++) {
            NSString *sKey = [NSString stringWithFormat:@"inspectSmart%lu", (unsigned long)i];
            LMBarButton *sb = [controls objectForKey:sKey];
            CGFloat fw = MIN(rowW, MAX(84, ceil([sb fittingSize].width)));
            widths[i] = fw;
            totalW += fw;
        }
        CGFloat gaps = (smartCount > 1) ? ((CGFloat)(smartCount - 1) * g) : 0;
        if (totalW + gaps > rowW && totalW > 0) {
            CGFloat scale = MAX(0.25, (rowW - gaps) / totalW);
            for (NSUInteger i = 0; i < smartCount; i++) {
                widths[i] = floor(widths[i] * scale);
            }
        }
        CGFloat sx = pad;
        for (NSUInteger i = 0; i < smartCount; i++) {
            NSString *sKey = [NSString stringWithFormat:@"inspectSmart%lu", (unsigned long)i];
            LMBarButton *sb = [controls objectForKey:sKey];
            [sb setFrame:LMLogicalRect(full, NSMakeRect(sx, smartY, widths[i], smartH), rtl)];
            sx += widths[i] + g;
        }
    }

    // Recognized text scroll view fills remaining space
    CGFloat textY = hasCodes ? (codeY + codeH + 4) : (rowY + LMSizeControl + 4);
    CGFloat textBottom = (smartCount > 0) ? (smartY - 4) : (actY - 4);
    CGFloat textH = MAX(44, textBottom - textY);
    NSRect textBox = NSMakeRect(pad, textY, rowW, textH);
    inspectPane->textBoxRect = textBox;
    [inspectTextScroll setFrame:NSInsetRect(textBox, 1, 1)];
    CGFloat tvW = MAX(60, NSWidth([[inspectTextScroll contentView] bounds]));
    if (tvW < 60) tvW = MAX(60, rowW - 18);
    NSSize curSize = [inspectText frame].size;
    if (fabs(curSize.width - tvW) > 1.0) {
        [inspectText setFrameSize:NSMakeSize(tvW, MAX(textH - 2, curSize.height))];
    }
    [inspectTextEmpty setFrame:LMLogicalRect(full, NSMakeRect(pad + 10, textY + 8, MAX(80, rowW - 20), LMTypeCaptionHeight + 2), rtl)];
    [inspectPane setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    (void)old;
    if (!primary) return;
    CGFloat x = [self margin], w = NSWidth([self bounds]) - 2 * x, right = x + w;
    CGFloat column = LMSizeMessageRow, h = LMSizeRow, gap = LMSpace2;
    // Keep top controls aligned with capture-test coordinates and reserve a
    // fixed movie panel so device selectors and the mic meter never shift layout.
    BOOL compact = NSHeight([self bounds]) < 592;
    CGFloat rowGap = compact ? LMSpace1 : gap;
    CGFloat secGap = [self sectionGap];
    CGFloat mediaHeight = 140 + LMSizeControl;
    CGFloat kindH = compact ? h : LMSizeTouchTarget;
    CGFloat modeH = compact ? LMSpace10 : LMSizeMessageRow;
    CGFloat modeGap = compact ? LMSpace1 : LMSpace3;
    CGFloat optsH = LMSizeControl;
    CGFloat filePaneH = optsH + mediaHeight + LMSpace1 + h + LMSpace1 + LMSizeControl;
    CGFloat contentHeight = kindH + rowGap + modeH + modeGap
        + h + rowGap + LMSpace8 + secGap
        + filePaneH + LMSpace1
        + LMTypeLabelHeight + LMSpace1
        + h;
    CGFloat y = compact ? LMSpace1 : LMSpace2;
    BOOL centered = NSWidth([self bounds]) > 568 || NSHeight([self bounds]) > 640;
    if (centered) {
        CGFloat extraH = NSHeight([self bounds]) - (contentHeight + 2 * LMSpace3);
        if (extraH > LMSpace6) y = LMSpace3 + floor(extraH * 0.44);
    }
    [kind setFrame:NSMakeRect(x, y, w, kindH)];
    y = NSMaxY([kind frame]) + rowGap;
    [mode setFrame:NSMakeRect(x, y, w, modeH)];
    y = NSMaxY([mode frame]) + modeGap;
    [targetLabel setFrame:NSMakeRect(x, y + gap, column, LMTypeLabelHeight)];
    [outputs setFrame:NSMakeRect(x + column, y, w - column, h)];
    [windows setFrame:NSMakeRect(x + column, y, w - 2 * column - gap, h)];
    [[controls objectForKey:@"pickWindow"] setFrame:NSMakeRect(right - column, y, column, h)];
    [area setFrame:NSMakeRect(x, y + gap, w - 188, LMTypeLabelHeight)];
    [[controls objectForKey:@"pickRegion"] setFrame:NSMakeRect(right - 180, y, 108, h)];
    [[controls objectForKey:@"clearRegion"] setFrame:NSMakeRect(right - 64, y, 64, h)];
    y += h + rowGap;
    [delayLabel setFrame:NSMakeRect(x, y + gap, column, LMTypeLabelHeight)];
    [delay setFrame:NSMakeRect(x + column, y, w - column, LMSpace8)];
    y = NSMaxY([delay frame]) + secGap;

    NSRect paneFrame = NSMakeRect(x, y, w, filePaneH);
    CGFloat split = round(w * .44);
    [[controls objectForKey:@"pointer"] setFrame:NSMakeRect(0, 0, split, LMSizeControl)];
    [[controls objectForKey:@"clipboard"] setFrame:NSMakeRect(split, 0, w - split, LMSizeControl)];

    [transition stop]; [transition release];
    transition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [transition exchange:still with:movie frame:NSMakeRect(0, optsH, w, mediaHeight)];
    [[controls objectForKey:@"sound"] setFrame:NSMakeRect(0, 2, split, LMSizeControl)];
    [[controls objectForKey:@"scroll"] setFrame:NSMakeRect(split, 2, w - split, LMSizeControl)];
    CGFloat checkW = 144, choiceX = 148, choiceW = MAX(120, w - choiceX);
    CGFloat rowY[3] = {0, 42, 104};
    [[controls objectForKey:[self inputKey:0]] setFrame:NSMakeRect(0, rowY[0] + 2, split, LMSizeControl)];
    [[controls objectForKey:@"micAgc"] setFrame:NSMakeRect(split, rowY[0] + 2, w - split, LMSizeControl)];
    for (int i = 1; i < 3; i++) {
        [[controls objectForKey:[self inputKey:i]] setFrame:NSMakeRect(0, rowY[i] + 2, checkW, LMSizeControl)];
        [inputChoices[i] setFrame:NSMakeRect(choiceX, rowY[i], choiceW, h)];
    }
    [micStatusLabel setFrame:NSMakeRect(choiceX, 83, micMuted ? MAX(80, choiceW - 84) : 42, LMTypeCaptionHeight)];
    [micMeter setFrame:NSMakeRect(choiceX + 44, 82, MAX(60, choiceW - 44), 18)];
    [unmuteButton setFrame:NSMakeRect(w - 76, 79, 76, 24)];
    [transition setExpanded:[text(state, @"kind") isEqualToString:@"recording"] animated:NO];

    NSRect demoRow = NSMakeRect(0, mediaHeight - LMSizeControl, w, LMSizeControl);
    BOOL rtl = [self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    [[controls objectForKey:@"useDemo"] setFrame:LMLogicalRect(demoRow,
        NSMakeRect(0, demoRow.origin.y, split, LMSizeControl), rtl)];
    [[controls objectForKey:@"configureDemo"] setFrame:LMLogicalRect(demoRow,
        NSMakeRect(split, demoRow.origin.y, 112, LMSizeControl), rtl)];
    CGFloat destY = optsH + mediaHeight + LMSpace1;
    [destination setFrame:NSMakeRect(LMSizeIcon + gap, destY + gap, w - 136, LMTypeLabelHeight)];
    [[controls objectForKey:@"chooseFolder"] setFrame:NSMakeRect(w - 96, destY, 96, h)];
    CGFloat lastY = destY + h + LMSpace1;
    fileModePane->sectionGap = LMSpace1;
    [[controls objectForKey:@"editLast"] setFrame:NSMakeRect(w - 308, lastY, 136, LMSizeControl)];
    [[controls objectForKey:@"copyLast"] setFrame:NSMakeRect(w - 164, lastY, 72, LMSizeControl)];
    [[controls objectForKey:@"revealLast"] setFrame:NSMakeRect(w - 84, lastY, 84, LMSizeControl)];

    [modeTransition stop]; [modeTransition release];
    modeTransition = [[LMTransition alloc] initWithSpring:LMSpringSpatialDefault];
    [modeTransition exchange:fileModePane with:inspectPane frame:paneFrame];
    [modeTransition setExpanded:[text(state, @"kind") isEqualToString:@"inspect"] animated:NO];
    [self layoutInspectContents];

    y += filePaneH + LMSpace1;
    [note setFrame:NSMakeRect(x, y, w, LMTypeLabelHeight)];
    y += LMTypeLabelHeight + LMSpace1;
    [[controls objectForKey:@"cancel"] setFrame:NSMakeRect(right - 272, y, 88, h)];
    [primary setFrame:NSMakeRect(right - 176, y, 176, h)];
    [self setNeedsDisplay:YES];
}

- (void)controlAction:(id)sender {
    if (sender == [controls objectForKey:@"useDemo"]) return;
    if (sender == kind) {
        NSInteger idx = [kind selectedIndex];
        [self send:@"kind" value:idx == 2 ? @"inspect" : idx == 1 ? @"recording" : @"screenshot"];
        return;
    }
    if (sender == mode) {
        [self send:@"mode" value:[mode selectedIndex] == 0 ? @"selection" : [mode selectedIndex] == 1 ? @"window" : @"screen"];
        return;
    }
    if (sender == delay) {
        int seconds[] = {0, 3, 5, 10};
        [self send:@"delay" value:[NSNumber numberWithInt:seconds[[delay selectedIndex]]]];
        return;
    }
    if (sender == windows || sender == outputs) {
        NSInteger idx = [sender indexOfSelectedItem] - (sender == windows);
        [self send:sender == windows ? @"windowIndex" : @"outputIndex" value:[NSNumber numberWithInteger:idx]];
        return;
    }
    for (int i = 1; i < 3; i++) {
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
    if ([key isEqualToString:@"inspectSamplePixel"]) {
        [self send:@"inspectSamplePixel" value:[NSNumber numberWithBool:YES]];
        return;
    }
    if ([key isEqualToString:@"inspectCopyText"]) {
        [self send:@"inspectCopyText" value:[inspectText string] ?: @""];
        return;
    }
    if ([key isEqualToString:@"inspectCopyHex"]) {
        NSDictionary *inspect = field(state, @"inspect");
        [self send:@"inspectCopyHex" value:[inspect isKindOfClass:[NSDictionary class]] ? text(inspect, @"dominant_hex") : @""];
        return;
    }
    if ([key isEqualToString:@"inspectCopyCode"]) {
        [self send:@"inspectCopyCode" value:[NSNumber numberWithInteger:activeCodeIndex]];
        return;
    }
    if ([key isEqualToString:@"inspectOpenLink"]) {
        [self send:@"inspectOpenLink" value:[NSNumber numberWithInteger:activeCodeIndex]];
        return;
    }
    if ([key isEqualToString:@"inspectCycleCode"]) {
        NSDictionary *inspect = field(state, @"inspect");
        NSArray *codes = [inspect isKindOfClass:[NSDictionary class]] ? field(inspect, @"codes") : nil;
        if ([codes count] > 1) {
            activeCodeIndex = (activeCodeIndex + 1) % (NSInteger)[codes count];
            [self render];
        }
        return;
    }
    if ([key isEqualToString:@"inspectLookup"]) {
        NSString *full = [inspectText string] ?: @"";
        NSRange sel = [inspectText selectedRange];
        NSString *chosen = (sel.length > 0 && NSMaxRange(sel) <= [full length]) ? [full substringWithRange:sel] : full;
        [self send:@"inspectLookup" value:chosen];
        return;
    }
    if ([key isEqualToString:@"inspectOpenEditor"]) {
        [self send:@"inspectOpenEditor" value:[inspectText string] ?: @""];
        return;
    }
    if ([key isEqualToString:@"inspectAssistant"]) {
        [self send:@"inspectAssistant" value:[inspectText string] ?: @""];
        return;
    }
    if ([key isEqualToString:@"inspectSmart0"] || [key isEqualToString:@"inspectSmart1"] || [key isEqualToString:@"inspectSmart2"]) {
        NSInteger sIdx = [[key substringFromIndex:12] integerValue];
        [self send:@"inspectSmartAction" value:[NSNumber numberWithInteger:sIdx]];
        return;
    }
    if ([key isEqualToString:@"inspectCopyImage"]) {
        [self send:@"inspectCopyImage" value:[NSNumber numberWithBool:YES]];
        return;
    }
    if ([key isEqualToString:@"inspectSaveImage"]) {
        [self send:@"inspectSaveImage" value:[NSNumber numberWithBool:YES]];
        return;
    }
    if ([key isEqualToString:@"inspectClear"]) {
        [self send:@"inspectClear" value:[NSNumber numberWithBool:YES]];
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
    if ([key hasSuffix:@"Last"]) [self send:key value:text(state, @"lastSaved")];
    else [self send:key value:[NSNumber numberWithBool:[sender state] == NSOnState]];
}

- (void)updateChoice:(LMChoice *)choice names:(NSArray *)names index:(NSInteger)i {
    NSArray **previous = choice == windows ? &windowNames : choice == outputs ? &outputNames : NULL;
    if (!previous) {
        for (int k = 0; k < 3; k++) if (choice == inputChoices[k]) { previous = &inputChoiceNames[k]; break; }
    }
    if (!previous) return;
    if (![names isEqual:*previous]) {
        [*previous release];
        *previous = [names copy];
        [choice removeAllItems];
        if (choice == windows) [choice addItemWithTitle:@"Pick on screen…"];
        for (NSString *name in names) {
            NSString *label = name;
            int n = 2;
            while ([choice indexOfItemWithTitle:label] >= 0)
                label = [NSString stringWithFormat:@"%@ (%d)", name, n++];
            [choice addItemWithTitle:label];
        }
    }
    if ([choice numberOfItems] > 0) {
        NSInteger safe = MAX(0, MIN(i, [choice numberOfItems] - 1));
        [choice selectItemAtIndex:safe];
    }
    [choice setToolTip:[choice titleOfSelectedItem]];
}

- (void)refreshMicFeedback {
    LMPalette p = LMPaletteCurrent();
    BOOL rec = [text(state, @"kind") isEqual:@"recording"];
    NSButton *micBox = [controls objectForKey:@"micAudio"];
    BOOL micOn = rec && [micBox state] == NSOnState && [micBox isEnabled] && number(state, @"micAudioAvailable");
    CGFloat w = NSWidth([self bounds]) - 2 * [self margin];
    CGFloat choiceX = 148, choiceW = MAX(120, w - choiceX);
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
        [micStatusLabel setFrame:NSMakeRect(choiceX, 83, MAX(80, choiceW - 84), LMTypeCaptionHeight)];
        [micStatusLabel setStringValue:@"Microphone is muted"];
        [micStatusLabel setTextColor:LMRawColor(p.ink)];
        [micStatusLabel setHidden:NO];
        [unmuteButton setHidden:NO];
        [unmuteButton setEnabled:YES];
    } else {
        [unmuteButton setHidden:YES];
        [unmuteButton setEnabled:NO];
        [micStatusLabel setFrame:NSMakeRect(choiceX, 83, 42, LMTypeCaptionHeight)];
        [micStatusLabel setStringValue:@"Level"];
        [micStatusLabel setTextColor:LMRawColor(p.mutedStrong)];
        [micStatusLabel setHidden:NO];
        [micMeter setHidden:NO];
    }
}

- (void)renderInspectState:(LMPalette)p {
    BOOL inspecting = number(state, @"inspecting");
    NSDictionary *inspect = field(state, @"inspect");
    BOOL hasInspect = [inspect isKindOfClass:[NSDictionary class]];
    NSInteger seq = number(state, @"inspectSeq");
    BOOL hasImage = number(state, @"inspectHasImage");
    BOOL clipAvail = !hasSocket || number(state, @"clipboardAvailable");

    NSButton *autoCopy = [controls objectForKey:@"inspectAutoCopy"];
    [autoCopy setEnabled:clipAvail];
    [autoCopy setState:clipAvail && number(state, @"inspectAutoCopy") ? NSOnState : NSOffState];
    [[controls objectForKey:@"inspectSamplePixel"] setEnabled:!inspecting];

    if (inspecting) {
        [inspectLoading setWorkingDelayed:YES];
    } else {
        [inspectLoading setWorkingDelayed:NO];
    }
    [inspectLoadingLabel setHidden:!inspecting];
    [inspectLoadingLabel setTextColor:LMRawColor(p.ink)];

    BOOL showEmpty = !inspecting && !hasInspect;
    BOOL showResult = !inspecting && hasInspect;
    inspectPane->showLoading = inspecting;
    inspectPane->showEmpty = showEmpty;
    inspectPane->showTextBox = showResult;

    [inspectEmptyTitle setHidden:!showEmpty];
    [inspectEmptyBody setHidden:!showEmpty];
    [inspectEmptyTitle setTextColor:LMRawColor(p.ink)];
    [inspectEmptyBody setTextColor:LMRawColor(p.mutedStrong)];

    if (seq != inspectSeqShown) {
        inspectSeqShown = seq;
        activeCodeIndex = 0;
        NSString *ocr = hasInspect ? text(inspect, @"text") : @"";
        [inspectText setString:ocr ?: @""];
        [inspectText scrollRangeToVisible:NSMakeRange(0, 0)];
    }

    NSArray *codes = hasInspect ? field(inspect, @"codes") : nil;
    BOOL hasCodes = showResult && [codes isKindOfClass:[NSArray class]] && [codes count] > 0;
    inspectPane->showCodes = hasCodes;
    BOOL hasMulti = hasCodes && [codes count] > 1;
    if (hasCodes && activeCodeIndex >= (NSInteger)[codes count]) activeCodeIndex = 0;
    NSDictionary *codeEntry = hasCodes ? [codes objectAtIndex:activeCodeIndex] : nil;
    BOOL isUrl = codeEntry && number(codeEntry, @"is_url");

    NSString *domHex = hasInspect ? text(inspect, @"dominant_hex") : @"";
    [inspectSwatch setHexString:domHex];
    [inspectHexLabel setStringValue:domHex];
    [inspectHexLabel setTextColor:LMRawColor(p.ink)];
    [inspectSwatch setHidden:!showResult];
    [inspectHexLabel setHidden:!showResult];
    [[controls objectForKey:@"inspectCopyHex"] setHidden:!showResult];
    [[controls objectForKey:@"inspectCopyHex"] setEnabled:showResult && clipAvail && [domHex length] > 0];
    [[controls objectForKey:@"inspectCopyImage"] setHidden:!showResult];
    [[controls objectForKey:@"inspectCopyImage"] setEnabled:showResult && clipAvail && hasImage];
    [[controls objectForKey:@"inspectSaveImage"] setHidden:!showResult];
    [[controls objectForKey:@"inspectSaveImage"] setEnabled:showResult && hasImage];
    [[controls objectForKey:@"inspectClear"] setHidden:!showResult];
    [[controls objectForKey:@"inspectClear"] setEnabled:showResult];

    [inspectPane->codeTypeLabel release];
    inspectPane->codeTypeLabel = nil;
    if (hasCodes) {
        NSString *rawType = text(codeEntry, @"type");
        NSString *shortType = [[rawType uppercaseString] hasPrefix:@"QR"] ? @"QR" :
            ([rawType length] > 5 ? [rawType substringToIndex:5] : ([rawType length] ? rawType : @"CODE"));
        inspectPane->codeTypeLabel = [shortType copy];
        NSString *payload = text(codeEntry, @"data");
        [inspectCodeField setStringValue:payload];
        [inspectCodeField setTextColor:LMRawColor(p.ink)];
        [inspectCodeField setToolTip:payload];
        LMBarButton *copyCodeBtn = [controls objectForKey:@"inspectCopyCode"];
        NSString *copyLbl = isUrl ? @"Copy Link" : @"Copy Code";
        [copyCodeBtn configure:copyLbl label:copyLbl selected:NO palette:p];
        [copyCodeBtn setEnabled:clipAvail && [payload length] > 0];
        LMBarButton *cycleBtn = [controls objectForKey:@"inspectCycleCode"];
        NSString *cycleLbl = [NSString stringWithFormat:@"%ld/%lu", (long)(activeCodeIndex + 1), (unsigned long)[codes count]];
        [cycleBtn configure:cycleLbl label:cycleLbl selected:NO palette:p];
    }
    [inspectCodeField setHidden:!hasCodes];
    [[controls objectForKey:@"inspectCycleCode"] setHidden:!hasMulti];
    [[controls objectForKey:@"inspectCopyCode"] setHidden:!hasCodes];
    [[controls objectForKey:@"inspectOpenLink"] setHidden:!(hasCodes && isUrl)];
    [[controls objectForKey:@"inspectOpenLink"] setEnabled:hasCodes && isUrl];

    // Style text view for active Light/Dark palette
    [inspectText setBackgroundColor:LMRawColor(p.canvas)];
    [inspectText setTextColor:LMRawColor(p.ink)];
    [inspectText setInsertionPointColor:LMRawColor(p.accentFocus)];
    [inspectText setSelectedTextAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMRawColor(LMSelectionOnSurface(&p, p.canvas, YES)), NSBackgroundColorAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil]];
    [inspectTextScroll setHidden:!showResult];
    NSString *currentText = [inspectText string] ?: @"";
    BOOL hasText = [[currentText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] > 0;
    [inspectTextEmpty setHidden:!(showResult && !hasText)];
    [inspectTextEmpty setTextColor:LMRawColor(p.mutedStrong)];

    NSArray *smartActions = hasInspect ? field(inspect, @"smart_actions") : nil;
    NSUInteger smartCount = (showResult && [smartActions isKindOfClass:[NSArray class]])
        ? MIN((NSUInteger)3, [smartActions count]) : 0;
    for (NSUInteger i = 0; i < 3; i++) {
        NSString *sKey = [NSString stringWithFormat:@"inspectSmart%lu", (unsigned long)i];
        LMBarButton *sb = [controls objectForKey:sKey];
        if (i < smartCount && [[smartActions objectAtIndex:i] isKindOfClass:[NSDictionary class]]) {
            NSDictionary *act = [smartActions objectAtIndex:i];
            NSString *lbl = text(act, @"label");
            if (![lbl length]) lbl = @"Action";
            NSString *acc = text(act, @"accessibility_label");
            if (![acc length]) acc = lbl;
            [sb configure:acc label:lbl selected:NO palette:p];
            [sb setHidden:NO];
            [sb setEnabled:YES];
        } else {
            [sb setHidden:YES];
            [sb setEnabled:NO];
        }
    }

    for (NSString *k in [NSArray arrayWithObjects:@"inspectCopyText", @"inspectLookup", @"inspectOpenEditor", nil]) {
        [[controls objectForKey:k] setHidden:!showResult];
    }
    BOOL showAssistant = showResult && number(state, @"inspectAssistantReady");
    LMBarButton *asstBtn = [controls objectForKey:@"inspectAssistant"];
    [asstBtn configure:@"Ask Assistant…" label:@"Ask Assistant…" selected:NO palette:p];
    [asstBtn setHidden:!showAssistant];
    [asstBtn setEnabled:showAssistant && (hasText || hasImage)];
    [[controls objectForKey:@"inspectCopyText"] setEnabled:showResult && clipAvail && hasText];
    [[controls objectForKey:@"inspectLookup"] setEnabled:showResult && hasText];
    [[controls objectForKey:@"inspectOpenEditor"] setEnabled:showResult && hasText];

    [self layoutInspectContents];
}

- (void)render {
    LMPalette p = LMPaletteCurrent();
    NSString *kindStr = text(state, @"kind");
    BOOL rec = [kindStr isEqual:@"recording"];
    if (!rec) [[controls objectForKey:@"useDemo"] setState:NSOffState];
    BOOL ins = [kindStr isEqual:@"inspect"];
    BOOL inspecting = number(state, @"inspecting");
    NSInteger kindIdx = ins ? 2 : (rec ? 1 : 0);
    NSInteger target = [text(state, @"mode") isEqual:@"selection"] ? 0 : [text(state, @"mode") isEqual:@"window"] ? 1 : 2;
    BOOL region = number(state, @"hasRegion");
    BOOL scrolling = !rec && !ins && target == 1 && number(state, @"scroll");

    [kind setSelectedIndex:kindIdx];
    [mode setSelectedIndex:target];
    [targetLabel setHidden:target == 0];
    [targetLabel setStringValue:target == 1 ? @"Window" : @"Display"];
    [targetLabel setTextColor:LMRawColor(p.ink)];
    [delayLabel setTextColor:LMRawColor(p.ink)];

    [modeTransition setExpanded:ins animated:presented];
    [transition setExpanded:rec animated:presented && !ins];

    [self updateChoice:windows names:field(state, @"windows") index:number(state, @"windowIndex") + 1];
    [self updateChoice:outputs names:field(state, @"outputs") index:number(state, @"outputIndex")];
    [windows setHidden:target != 1];
    [outputs setHidden:target != 2];
    [area setHidden:target != 0];
    [area setStringValue:region ? text(state, @"regionText") : @"Choose an area on screen"];
    [[controls objectForKey:@"pickRegion"] setHidden:target != 0];
    [[controls objectForKey:@"clearRegion"] setHidden:target != 0];
    [[controls objectForKey:@"clearRegion"] setEnabled:region];
    [[controls objectForKey:@"pickWindow"] setHidden:target != 1];

    int seconds = number(state, @"delay");
    [delay setSelectedIndex:seconds == 10 ? 3 : seconds == 5 ? 2 : seconds == 3 ? 1 : 0];
    NSButton *copy = [controls objectForKey:@"clipboard"];
    [copy setTitle:rec ? @"Copy file after recording" : @"Copy image after capture"];
    [copy setFont:LMFont(LMTypeLabelSize, NO)];
    for (int i = 0; i < 6; i++) {
        NSString *key = i < 3 ? [self inputKey:i] : i == 3 ? @"pointer" : i == 4 ? @"clipboard" : @"sound";
        NSButton *box = [controls objectForKey:key];
        BOOL available = i == 3 || i == 5 || number(state, [key stringByAppendingString:@"Available"]);
        if (i == 0) {
            [box setEnabled:rec && available];
            [box setState:available && number(state, key) ? NSOnState : NSOffState];
            [box setToolTip:text(state, @"deviceAudioLabel")];
        } else if (i < 3) {
            NSString *choicesKey = [key stringByAppendingString:@"Choices"];
            NSString *choicesAvailKey = [key stringByAppendingString:@"ChoicesAvailable"];
            NSArray *choices = field(state, choicesKey);
            if (![choices count]) choices = [NSArray arrayWithObject:text(state, [key stringByAppendingString:@"Label"])];
            BOOL choicesAvail = number(state, choicesAvailKey);
            BOOL canToggle = available || (choicesAvail && number(state, key));
            [self updateChoice:inputChoices[i] names:choices index:number(state, [key stringByAppendingString:@"Index"])];
            [inputChoices[i] setEnabled:rec && choicesAvail];
            [box setEnabled:rec && canToggle];
            [box setState:canToggle && number(state, key) ? NSOnState : NSOffState];
            [box setToolTip:[inputChoices[i] titleOfSelectedItem]];
        } else if (i == 3 && scrolling) {
            [box setEnabled:NO];
            [box setState:NSOffState];
            [box setToolTip:@"Pointer is hidden during scrolling capture"];
        } else {
            [box setEnabled:available && (i != 5 || !rec)];
            [box setState:available && number(state, key) ? NSOnState : NSOffState];
            if (i == 3) [box setToolTip:nil];
        }
    }
    NSButton *scrollBox = [controls objectForKey:@"scroll"];
    [scrollBox setEnabled:!rec && !ins];
    [scrollBox setState:scrolling ? NSOnState : NSOffState];
    NSButton *micBox = [controls objectForKey:@"micAudio"];
    NSButton *agcBox = [controls objectForKey:@"micAgc"];
    BOOL agcAvailable = rec && (!hasSocket || ([micBox state] == NSOnState && [micBox isEnabled] && number(state, @"micAudioAvailable")));
    [agcBox setEnabled:agcAvailable];
    [agcBox setState:number(state, @"micAgc") ? NSOnState : NSOffState];
    micMuted = number(state, @"micMuted");
    [self refreshMicFeedback];

    NSString *dir = shortPath(text(state, rec ? @"videosDir" : @"picturesDir"));
    [destination setStringValue:[NSString stringWithFormat:@"%@ in %@", rec ? @"MP4" : @"PNG", dir]];
    [destination setToolTip:dir];
    [destination setTextColor:LMRawColor(p.ink)];
    [area setTextColor:LMRawColor(p.ink)];
    NSString *last = text(state, @"lastSaved");
    fileModePane->hasLastSaved = [last length] > 0;
    for (NSString *key in controls)
        if ([key hasSuffix:@"Last"]) [[controls objectForKey:key] setHidden:![last length]];
    NSString *editTitle = [last hasSuffix:@".mp4"] ? @"Edit Recording" : @"Edit Screenshot";
    [(LMBarButton *)[controls objectForKey:@"editLast"] configure:editTitle label:editTitle selected:NO palette:p];
    [[controls objectForKey:@"copyLast"] setEnabled:number(state, @"clipboardAvailable")];
    [fileModePane setNeedsDisplay:YES];

    [self renderInspectState:p];

    BOOL picking = (target == 0 && !region) || (target == 1 && number(state, @"windowIndex") < 0);
    NSString *startTitle;
    if (ins) {
        if (inspecting) startTitle = @"Inspecting…";
        else if (picking) startTitle = @"Select & Inspect…";
        else startTitle = target == 0 ? @"Inspect Area" : target == 1 ? @"Inspect Window" : @"Inspect Screen";
        [primary setEnabled:!inspecting];
    } else if (scrolling) {
        [primary setEnabled:YES];
        startTitle = picking ? @"Select & Scroll…" : @"Scroll Window";
    } else {
        NSString *verb = rec ? @"Record" : @"Capture";
        [primary setEnabled:!(rec && number(state, @"checkingAudio"))];
        startTitle = picking ? [NSString stringWithFormat:@"Select & %@…", verb] :
            rec ? @"Start Recording" : @"Take Screenshot";
    }
    [primary configure:startTitle label:startTitle selected:NO palette:p];

    for (NSString *key in controls) {
        id ctrl = [controls objectForKey:key];
        if ([ctrl isKindOfClass:[LMBarButton class]]) {
            LMBarButton *bar = (LMBarButton *)ctrl;
            [bar configure:[bar command] label:[bar title] selected:NO palette:p];
        }
    }

    NSString *status = text(state, @"note");
    [note setTextColor:LMRawColor(number(state, @"error") ? p.critical : p.mutedStrong)];
    [note setStringValue:[status length] ? status :
        ins ? @"Runs locally offline. Nothing is saved unless you choose Save." :
        scrolling ? @"Scrolls downward and stitches one PNG. Press Print Screen to stop early." :
        target == 1 ? @"Captures this area, including any windows in front." :
        rec ? @"Press Print Screen to stop recording." :
        seconds ? @"Press Print Screen to cancel during the countdown." : @""];
    [note setToolTip:[note stringValue]];

    [order removeAllObjects];
    [order addObject:[kind selectedButton]];
    [order addObject:[mode selectedButton]];
    if (target) [order addObject:target == 1 ? windows : outputs];
    for (NSString *key in [NSArray arrayWithObjects:@"pickRegion", @"clearRegion", @"pickWindow", @"delay", nil]) {
        if ([key isEqual:@"delay"]) [order addObject:[delay selectedButton]];
        else {
            NSControl *item = [controls objectForKey:key];
            if (![item isHidden] && [item isEnabled]) [order addObject:item];
        }
    }
    if (ins) {
        for (NSString *key in [NSArray arrayWithObjects:
                @"inspectAutoCopy", @"inspectSamplePixel", @"inspectCopyHex",
                @"inspectCopyImage", @"inspectSaveImage", @"inspectClear",
                @"inspectCycleCode", @"inspectCopyCode", @"inspectOpenLink",
                @"inspectText", @"inspectSmart0", @"inspectSmart1", @"inspectSmart2",
                @"inspectCopyText", @"inspectLookup", @"inspectOpenEditor", @"inspectAssistant", nil]) {
            if ([key isEqual:@"inspectText"]) {
                if (![inspectTextScroll isHidden]) [order addObject:inspectText];
            } else {
                NSControl *item = [controls objectForKey:key];
                if (![item isHidden] && [item isEnabled]) [order addObject:item];
            }
        }
    } else {
        for (NSString *key in [@"pointer clipboard sound scroll deviceAudio micAgc micAudio webcam useDemo configureDemo chooseFolder editLast copyLast revealLast" componentsSeparatedByString:@" "]) {
            NSControl *item = [controls objectForKey:key];
            if ([key isEqual:@"sound"] || [key isEqual:@"scroll"]) {
                if (!rec && [item isEnabled]) [order addObject:item];
            } else if ([key isEqual:@"deviceAudio"] || [key isEqual:@"micAgc"] ||
                       [key isEqual:@"useDemo"] || [key isEqual:@"configureDemo"]) {
                if (rec && [item isEnabled]) [order addObject:item];
            } else if ([key isEqual:@"micAudio"] || [key isEqual:@"webcam"]) {
                if (rec) {
                    int idx = [key isEqual:@"micAudio"] ? 1 : 2;
                    if ([item isEnabled]) [order addObject:item];
                    if ([inputChoices[idx] isEnabled]) [order addObject:inputChoices[idx]];
                    if (idx == 1 && ![unmuteButton isHidden] && [unmuteButton isEnabled]) [order addObject:unmuteButton];
                }
            } else if (![item isHidden] && [item isEnabled]) [order addObject:item];
        }
    }
    for (NSString *key in [NSArray arrayWithObjects:@"cancel", @"start", nil]) {
        NSControl *item = [controls objectForKey:key];
        if (![item isHidden] && [item isEnabled]) [order addObject:item];
    }
    id focus = [[self window] firstResponder];
    if (![LMReview activeIn:[self window]] && ([focus isKindOfClass:[NSControl class]] || focus == inspectText) && ![order containsObject:focus])
        [[self window] makeFirstResponder:[kind selectedButton]];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    CGFloat x = [self margin], w = NSWidth([self bounds]) - 2 * x;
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
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(x, NSMaxY([delay frame]) + [self sectionGap] / 2, w, LMStrokeRule));
    drawShortcutKey(@"Esc", @"Cancel", x, NSMidY([primary frame]));
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[LMChoiceMenu class]] ||
        ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask))) return NO;
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    if (![chars length]) return NO;
    unichar c = [chars characterAtIndex:0];
    if (c == '\t' || c == NSBackTabCharacter) {
        NSInteger n = [order count];
        if (!n) return NO;
        NSInteger i = [order indexOfObjectIdenticalTo:focus];
        BOOL back = c == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask);
        NSView *next = [order objectAtIndex:i == NSNotFound ? (back ? n - 1 : 0) : (i + n + (back ? -1 : 1)) % n];
        [[self window] makeFirstResponder:next];
        [next scrollRectToVisible:[next bounds]];
        return YES;
    }
    if (c == 27) { [self send:@"cancel" value:nil]; return YES; }
    if ([focus isKindOfClass:[NSText class]]) return NO;
    if (c == '\r' || c == '\n' || c == NSEnterCharacter) {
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
    if (c >= '1' && c <= '3') {
        [(LMBarButton *)[mode buttonAtIndex:c - '1'] pulseShortcut];
        [self send:@"mode" value:c == '1' ? @"selection" : c == '2' ? @"window" : @"screen"];
        return YES;
    }
    if (c == 's' || c == 'r' || c == 'i') {
        NSInteger idx = c == 's' ? 0 : c == 'r' ? 1 : 2;
        [(LMBarButton *)[kind buttonAtIndex:idx] pulseShortcut];
        [self send:@"kind" value:c == 's' ? @"screenshot" : c == 'r' ? @"recording" : @"inspect"];
        return YES;
    }
    return NO;
}
@end

@interface CaptureApp : NSObject
@end

@implementation CaptureApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    NSRect r = NSMakeRect(0, 0, 528, 592);
    CaptureWindow *window = [[CaptureWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Screenshots & Recording"];
    [window setAcceptsMouseMovedEvents:YES];
    [window setBackgroundColor:LMRawColor(LMPaletteCurrent().windowBg)];
    CaptureView *view = [[[CaptureView alloc] initWithFrame:r] autorelease];
    [window setContentView:[[[LMViewport alloc] initWithSurface:view minimum:NSMakeSize(440, 532) limit:0] autorelease]];
    [window setContentMinSize:NSMakeSize(448, 548)];
    [window restoreUtilityGeometry:nil];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    (void)app;
    return YES;
}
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

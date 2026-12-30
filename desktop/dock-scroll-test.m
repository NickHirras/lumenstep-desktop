// SPDX-License-Identifier: GPL-2.0-or-later
// Exercises NativeDock.inc scaling, scrolling, edge fades, chevrons, off-screen
// indicators, keyboard focus reveal, auto-scroll on newly active/launched apps,
// touch scroll axes, and Reduce Motion. Set DOCK_SHOT_DIR to also write PNG
// previews of scaled and scrolled Light/Dark docks.
#import "../kit/LumenKit.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenArchive.h"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenAccessibleCollection.h"
#include <time.h>

static NSMutableArray *sentEvents;
static void sendEvent(NSDictionary *event) {
    if (!sentEvents) sentEvents = [NSMutableArray new];
    [sentEvents addObject:event];
}

static NSImage *makeColoredIcon(NSString *tag, NSColor *bg) {
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(52, 52)] autorelease];
    [img lockFocus];
    [[NSColor clearColor] setFill];
    NSRectFill(NSMakeRect(0, 0, 52, 52));
    [bg setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3, 3, 46, 46) xRadius:11 yRadius:11] fill];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.26] setStroke];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3.5, 3.5, 45, 45) xRadius:10.5 yRadius:10.5];
    [rim setLineWidth:1.0];
    [rim stroke];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(18, YES), NSFontAttributeName,
        [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    NSSize sz = [tag sizeWithAttributes:attrs];
    [tag drawAtPoint:NSMakePoint(round(26 - sz.width * 0.5), round(26 - sz.height * 0.5)) withAttributes:attrs];
    [img unlockFocus];
    return img;
}

static NSMutableDictionary *testIcons;
static NSImage *shellImage(NSString *encoded) {
    NSImage *img = [testIcons objectForKey:encoded];
    return img ?: [[[NSImage alloc] initWithSize:NSMakeSize(1, 1)] autorelease];
}

static int number(NSDictionary *message, NSString *key) {
    id value = [message objectForKey:key];
    return [value respondsToSelector:@selector(intValue)] ? [value intValue] : 0;
}

static NSColor *rgba(NSArray *values) {
    if (![values isKindOfClass:[NSArray class]] || [values count] < 4)
        return [NSColor blackColor];
    return [NSColor colorWithCalibratedRed:[[values objectAtIndex:0] doubleValue]
        green:[[values objectAtIndex:1] doubleValue] blue:[[values objectAtIndex:2] doubleValue]
        alpha:[[values objectAtIndex:3] doubleValue]];
}

static NSDictionary *shellFont(int size, BOOL bold, NSColor *ink) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size, bold), NSFontAttributeName,
            ink, NSForegroundColorAttributeName, nil];
}

static void shellText(NSString *s, NSRect r, NSDictionary *font) {
    NSSize sz = [s sizeWithAttributes:font];
    [s drawAtPoint:NSMakePoint(r.origin.x, round(NSMidY(r) - sz.height * 0.5)) withAttributes:font];
}

enum { Background = 0, Bottom = 1, Top = 2, Overlay = 3 };
enum { TopEdge = 1, BottomEdge = 2, LeftEdge = 4, RightEdge = 8, AllEdges = 15 };

@interface LayerWindow : NSWindow {
    NSString *output;
    BOOL keyboard;
}
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role layer:(int)layer
     anchors:(int)anchors zone:(int)zone bottom:(int)bottom;
- (NSString *)output;
- (void)setKeyboardActive:(BOOL)onDemand;
- (void)setTop:(int)top right:(int)right left:(int)left;
@end

@implementation LayerWindow
- (id)initOn:(NSString *)name view:(NSView *)view role:(NSString *)role layer:(int)layer
     anchors:(int)anchors zone:(int)zone bottom:(int)bottom {
    (void)role; (void)layer; (void)anchors; (void)zone; (void)bottom;
    self = [super initWithContentRect:[view frame] styleMask:NSBorderlessWindowMask
                              backing:NSBackingStoreBuffered defer:NO];
    output = [name copy];
    [self setContentView:view];
    return self;
}
- (NSString *)output { return output ?: @"HEADLESS-1"; }
- (void)setKeyboardActive:(BOOL)onDemand { keyboard = onDemand; }
- (void)setTop:(int)top right:(int)right left:(int)left { (void)top; (void)right; (void)left; }
- (void)dealloc { [output release]; [super dealloc]; }
@end

@interface DockTip : NSView
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width dark:(BOOL)isDark;
@end
@implementation DockTip
- (id)initWithTitle:(NSString *)text center:(CGFloat)x width:(CGFloat)width dark:(BOOL)isDark {
    (void)text; (void)x; (void)isDark;
    return [super initWithFrame:NSMakeRect(0, 0, width, 40)];
}
@end

static double animationTime(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec + now.tv_nsec * 1e-9;
}

#include "NativeDock.inc"

@interface FakeScrollEvent : NSEvent {
@public
    NSPoint loc;
    double dx, dy;
    BOOL wheel;
}
@end
@implementation FakeScrollEvent
- (NSPoint)locationInWindow { return loc; }
- (CGFloat)deltaX { return (CGFloat)dx; }
- (CGFloat)deltaY { return (CGFloat)dy; }
- (BOOL)lumenIsMouseWheel { return wheel; }
- (BOOL)lumenIsMomentum { return NO; }
- (NSUInteger)lumenScrollSource { return wheel ? 1 : 2; }
- (double)lumenDetentsX { return dx; }
- (double)lumenDetentsY { return dy; }
- (double)lumenSurfaceDeltaX { return dx; }
- (double)lumenSurfaceDeltaY { return dy; }
- (NSUInteger)modifierFlags { return 0; }
@end

@interface FakeKeyEvent : NSEvent {
@public
    NSString *chars;
}
@end
@implementation FakeKeyEvent
- (NSString *)characters { return chars; }
- (NSString *)charactersIgnoringModifiers { return chars; }
- (NSUInteger)modifierFlags { return 0; }
- (NSTimeInterval)timestamp { return 100; }
@end

@interface FakeMouseEvent : NSEvent {
@public
    NSPoint loc;
}
@end
@implementation FakeMouseEvent
- (NSPoint)locationInWindow { return loc; }
@end

@interface Dock (TestInspect)
- (int)testIconSize;
- (int)testPitch;
- (BOOL)testOverflows;
- (CGFloat)testMaxScroll;
- (CGFloat)testScrollOffset;
- (int)testFocus;
- (void)testSetScroll:(CGFloat)v;
@end
@implementation Dock (TestInspect)
- (int)testIconSize { return iconSize; }
- (int)testPitch { return pitch; }
- (BOOL)testOverflows { return overflows; }
- (CGFloat)testMaxScroll { return maxScroll; }
- (CGFloat)testScrollOffset { return scrollOffset; }
- (int)testFocus { return focus; }
- (void)testSetScroll:(CGFloat)v { [self setScrollTarget:v animated:NO]; }
@end

static int failures = 0;
#define HOLDS(cond) do { if (!(cond)) { failures++; fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); } } while (0)

static NSArray *rgbaArray(double r, double g, double b, double a) {
    return [NSArray arrayWithObjects:
        [NSNumber numberWithDouble:r], [NSNumber numberWithDouble:g],
        [NSNumber numberWithDouble:b], [NSNumber numberWithDouble:a], nil];
}

static NSDictionary *makeDockState(NSString *position, int prefSize, int barLen, int pinCount, int runCount,
                                   int activeIdx, int activityIdx, BOOL dark, BOOL animate) {
    NSArray *colors = [NSArray arrayWithObjects:
        [NSColor colorWithCalibratedRed:0.35 green:0.36 blue:0.92 alpha:1],
        [NSColor colorWithCalibratedRed:0.18 green:0.62 blue:0.95 alpha:1],
        [NSColor colorWithCalibratedRed:0.92 green:0.30 blue:0.34 alpha:1],
        [NSColor colorWithCalibratedRed:0.95 green:0.54 blue:0.18 alpha:1],
        [NSColor colorWithCalibratedRed:0.20 green:0.70 blue:0.42 alpha:1],
        [NSColor colorWithCalibratedRed:0.56 green:0.32 blue:0.86 alpha:1],
        [NSColor colorWithCalibratedRed:0.14 green:0.66 blue:0.64 alpha:1],
        [NSColor colorWithCalibratedRed:0.84 green:0.28 blue:0.60 alpha:1],
        nil];
    if (!testIcons) testIcons = [NSMutableDictionary new];
    if (![testIcons objectForKey:@":apps"]) {
        [testIcons setObject:makeColoredIcon(@":::", [NSColor colorWithCalibratedWhite:0.30 alpha:1]) forKey:@":apps"];
        [testIcons setObject:makeColoredIcon(@"S", [NSColor colorWithCalibratedWhite:0.42 alpha:1]) forKey:@"settings"];
        [testIcons setObject:makeColoredIcon(@"T", [NSColor colorWithCalibratedWhite:0.48 alpha:1]) forKey:@":trash"];
    }
    NSMutableArray *tiles = [NSMutableArray array];
    [tiles addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @":apps", @"key", @"All Apps", @"title", @":apps", @"image",
        [NSNumber numberWithInt:0], @"count", [NSNumber numberWithBool:NO], @"active", nil]];
    int total = pinCount + runCount;
    for (int i = 0; i < total; i++) {
        NSString *key = [NSString stringWithFormat:@"app-%02d.desktop", i + 1];
        NSString *tag = [NSString stringWithFormat:@"%d", i + 1];
        if (![testIcons objectForKey:key])
            [testIcons setObject:makeColoredIcon(tag, [colors objectAtIndex:i % [colors count]]) forKey:key];
        int count = (i == activeIdx) ? 2 : (i >= pinCount || i % 3 == 0 ? 1 : 0);
        BOOL active = (i == activeIdx);
        NSMutableDictionary *tile = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            key, @"key", [NSString stringWithFormat:@"App %d", i + 1], @"title", key, @"image",
            [NSNumber numberWithInt:count], @"count",
            [NSNumber numberWithBool:active], @"active", nil];
        if (i >= pinCount) [tile setObject:[NSNumber numberWithBool:YES] forKey:@"pinnable"];
        if (i == activityIdx) {
            [tile setObject:@"playback" forKey:@"activityBadge"];
            [tile setObject:[NSNumber numberWithDouble:0.65] forKey:@"activityProgress"];
            [tile setObject:@"Playing" forKey:@"activityLabel"];
        }
        [tiles addObject:tile];
    }
    [tiles addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"org.lumenstep.settings.desktop", @"key", @"System Settings", @"title", @"settings", @"image",
        [NSNumber numberWithInt:0], @"count", [NSNumber numberWithBool:NO], @"active", nil]];
    [tiles addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @":trash", @"key", @"Trash", @"title", @":trash", @"image",
        [NSNumber numberWithInt:0], @"count", [NSNumber numberWithBool:NO], @"active", nil]];
    NSArray *fill = dark ? rgbaArray(0.11, 0.13, 0.18, 0.96) : rgbaArray(0.90, 0.94, 1.00, 0.96);
    NSArray *border = dark ? rgbaArray(0.26, 0.30, 0.38, 0.75) : rgbaArray(0.70, 0.77, 0.88, 0.85);
    NSArray *ink = dark ? rgbaArray(0.95, 0.96, 0.99, 1.0) : rgbaArray(0.11, 0.15, 0.22, 1.0);
    NSArray *accent = rgbaArray(0.29, 0.55, 0.98, 1.0);
    return [NSDictionary dictionaryWithObjectsAndKeys:
        tiles, @"tiles",
        [NSNumber numberWithInt:pinCount], @"pinned",
        [NSNumber numberWithBool:runCount > 0], @"separated",
        [NSNumber numberWithInt:prefSize], @"size",
        [NSNumber numberWithInt:barLen], @"barLength",
        position, @"position",
        [NSNumber numberWithBool:animate], @"animate",
        [NSNumber numberWithBool:NO], @"dodge",
        fill, @"fill", border, @"border", fill, @"cardBg", ink, @"ink", accent, @"accent",
        [NSNumber numberWithBool:dark], @"dark", nil];
}

static void saveShot(Dock *dock, NSString *name, BOOL dark) {
    const char *dir = getenv("DOCK_SHOT_DIR");
    if (!dir || !*dir) return;
    NSRect db = [dock bounds];
    CGFloat pad = 28.0;
    NSRect canvas = NSMakeRect(0, 0, NSWidth(db) + 2 * pad, NSHeight(db) + 2 * pad);
    // Render the Dock into its own transparent offscreen image (just like a Wayland layer
    // surface) and composite it over a wallpaper backdrop so rounded corners stay crisp.
    NSImage *dockImg = [[[NSImage alloc] initWithSize:db.size] autorelease];
    [dockImg lockFocus];
    [dock drawRect:db];
    [dockImg unlockFocus];
    NSImage *img = [[[NSImage alloc] initWithSize:canvas.size] autorelease];
    [img lockFocus];
    NSColor *bg = dark
        ? [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.24 alpha:1.0]
        : [NSColor colorWithCalibratedRed:0.76 green:0.84 blue:0.95 alpha:1.0];
    [bg setFill];
    NSRectFill(canvas);
    [dockImg drawInRect:NSMakeRect(pad, pad, NSWidth(db), NSHeight(db)) fromRect:NSZeroRect
              operation:NSCompositeSourceOver fraction:1.0];
    [img unlockFocus];
    NSData *tiff = [img TIFFRepresentation];
    NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
    NSData *png = [rep representationUsingType:NSPNGFileType properties:nil];
    NSString *path = [NSString stringWithFormat:@"%s/%@.png", dir, name];
    [png writeToFile:path atomically:YES];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];

    // 1. Full fit (no scaling, no scroll) on Left side dock (864px tall, 10 items + 3 fixed = 13 slots -> 748 <= 864)
    Dock *sideFull = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 8, 2, 1, -1, NO, NO)] autorelease];
    HOLDS([sideFull testPitch] == 56 && [sideFull testIconSize] == 40);
    HOLDS(![sideFull testOverflows] && [sideFull testMaxScroll] == 0.0);
    HOLDS([sideFull lumenTouchScrollAxes] == 0);
    HOLDS(fabs([sideFull depth] - 64.0) < 0.5);

    // 2. Smooth scaling down on Left side dock (864px tall, 14 items + 3 fixed = 17 slots -> fits at 49px pitch, no scroll!)
    Dock *sideScaled = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 12, 2, 2, 4, YES, NO)] autorelease];
    HOLDS(![sideScaled testOverflows] && [sideScaled testMaxScroll] == 0.0);
    HOLDS([sideScaled testPitch] == 49 && [sideScaled testIconSize] == 35);
    HOLDS(fabs([sideScaled depth] - 64.0) < 0.5); // Depth stays constant so windows never reflow!
    HOLDS([sideScaled lumenTouchScrollAxes] == 0);
    saveShot(sideScaled, @"side-scaled-dark", YES);

    // 3. Overflow on Left side dock (864px tall, 20 items + 3 fixed = 23 slots -> floor 44/32 + scrolling!)
    Dock *sideScroll = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 16, 4, 18, 1, YES, NO)] autorelease];
    LayerWindow *sideWin = [[[LayerWindow alloc] initOn:@"HEADLESS-1" view:sideScroll role:@"dock"
        layer:Top anchors:LeftEdge zone:64 bottom:0] autorelease];
    (void)sideWin;
    HOLDS([sideScroll testOverflows]);
    HOLDS([sideScroll testPitch] == LMSizeDockSlotMin && [sideScroll testIconSize] == LMSizeDockIconMin);
    HOLDS([sideScroll testMaxScroll] > 100.0);
    HOLDS(fabs([sideScroll depth] - 64.0) < 0.5);
    HOLDS([sideScroll lumenTouchScrollAxes] == 1); // vertical touch scroll on tablet!
    HOLDS([sideScroll lumenCanScrollMomentumAtPoint:NSMakePoint(32, 400)]);
    HOLDS(![sideScroll canScrollBack] && [sideScroll canScrollForward]);
    // Off-screen active app at index 18 (bottom of scroll list) triggers accent dot (status 2) on forward chevron!
    HOLDS([sideScroll offscreenStatusForDirection:1] == 2);
    HOLDS([sideScroll offscreenStatusForDirection:-1] == 0);
    // Fixed anchors stay at bottom of side dock regardless of scroll!
    NSRect allApps0 = [sideScroll slot:0];
    NSRect settings0 = [sideScroll slot:21];
    NSRect trash0 = [sideScroll slot:22];
    HOLDS(NSMinY(allApps0) < NSMinY(trash0) && NSMinY(trash0) < NSMinY(settings0));
    saveShot(sideScroll, @"side-scroll-top-dark", YES);

    // Wheel scroll down (2 ticks lands cleanly in the middle so BOTH top and bottom fades + chevrons show!)
    FakeScrollEvent *wheelDown = [[FakeScrollEvent new] autorelease];
    wheelDown->loc = NSMakePoint(32, 450);
    wheelDown->wheel = YES;
    wheelDown->dy = -1.5;
    [sideScroll scrollWheel:wheelDown];
    HOLDS([sideScroll testScrollOffset] > 40.0);
    HOLDS([sideScroll canScrollBack] && [sideScroll canScrollForward]);
    // Fixed anchors did NOT move!
    HOLDS(NSEqualRects([sideScroll slot:0], allApps0));
    HOLDS(NSEqualRects([sideScroll slot:21], settings0));
    HOLDS(NSEqualRects([sideScroll slot:22], trash0));
    // Activity badge at index 1 is now scrolled off-screen past the top -> back chevron shows accent dot (status 2)!
    HOLDS([sideScroll offscreenStatusForDirection:-1] == 2);
    saveShot(sideScroll, @"side-scroll-mid-dark", YES);

    // Light version of side-scroll-mid for comparison
    Dock *sideScrollLight = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 16, 4, 18, 1, NO, NO)] autorelease];
    [sideScrollLight testSetScroll:[sideScroll testScrollOffset]];
    saveShot(sideScrollLight, @"side-scroll-mid-light", NO);

    // Clicking back chevron scrolls back toward 0 (with animate=NO -> settles immediately!)
    NSRect backChev = [sideScroll chevronRectForDirection:-1];
    HOLDS(!NSIsEmptyRect(backChev));
    NSPoint chevPt = NSMakePoint(NSMidX(backChev), NSMidY(backChev));
    HOLDS([sideScroll hitAtPoint:chevPt] == -1); // chevron claims hit over partially faded icon!
    CGFloat beforeChev = [sideScroll testScrollOffset];
    FakeMouseEvent *md = [[FakeMouseEvent new] autorelease];
    md->loc = chevPt;
    [sideScroll mouseDown:md];
    [sideScroll mouseUp:md];
    HOLDS([sideScroll testScrollOffset] < beforeChev);

    // Keyboard focus reveal (focusing last app index 20 auto-scrolls to reveal it past beforeChev!)
    [sideScroll focusSlot:20];
    HOLDS([sideScroll testFocus] == 20);
    HOLDS([sideScroll testScrollOffset] > beforeChev);
    // PageUp moves focus backward and scrolls up
    FakeKeyEvent *pgUp = [[FakeKeyEvent new] autorelease];
    unichar pu = NSPageUpFunctionKey;
    pgUp->chars = [NSString stringWithCharacters:&pu length:1];
    [sideScroll keyDown:pgUp];
    HOLDS([sideScroll testFocus] < 20);
    // Letters go to an app by its name, and scroll to it. The space goes on with the name and opens nothing.
    for (NSString *letter in [NSArray arrayWithObjects:@"a", @"p", @"p", @" ", @"1", @"4", nil]) {
        FakeKeyEvent *typed = [[FakeKeyEvent new] autorelease];
        typed->chars = letter;
        [sideScroll keyDown:typed];
    }
    HOLDS([[sideScroll lumenAccessibilityLabelAtIndex:[sideScroll testFocus]] hasPrefix:@"App 14"]);

    // continueMotionFrom: preserves scroll offset when unfocused and nothing new activates, and auto-scrolls when a new app becomes active!
    [sideScroll releaseFocus];
    CGFloat savedOff = 120.0;
    [sideScroll testSetScroll:savedOff];
    Dock *sideSame = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 16, 4, 18, 1, YES, NO)] autorelease];
    [sideSame continueMotionFrom:sideScroll];
    HOLDS(fabs([sideSame testScrollOffset] - savedOff) < 1.0);
    // Now app 0 (at top, currently scrolled off-screen) becomes active -> auto-scrolls to reveal it!
    Dock *sideActivated = [[[Dock alloc] initWithState:makeDockState(@"left", 40, 864, 16, 4, 0, 1, YES, NO)] autorelease];
    [sideActivated continueMotionFrom:sideSame];
    HOLDS([sideActivated testScrollOffset] < 1.0);

    // 4. Bottom dock: smooth scaling without scroll, then floor + horizontal scroll (both dx and vertical wheel dy!)
    Dock *botScaled = [[[Dock alloc] initWithState:makeDockState(@"bottom", 40, 740, 10, 2, 3, -1, NO, NO)] autorelease];
    HOLDS(![botScaled testOverflows] && [botScaled testPitch] == 48 && [botScaled testIconSize] == 35);
    HOLDS(fabs([botScaled depth] - 64.0) < 0.5);
    saveShot(botScaled, @"bottom-scaled-light", NO);

    Dock *botScroll = [[[Dock alloc] initWithState:makeDockState(@"bottom", 40, 720, 16, 4, 17, 0, NO, NO)] autorelease];
    HOLDS([botScroll testOverflows] && [botScroll testPitch] == 44 && [botScroll testIconSize] == 32);
    HOLDS([botScroll testMaxScroll] > 100.0);
    HOLDS([botScroll lumenTouchScrollAxes] == 2); // horizontal touch scroll on tablet!
    HOLDS(![botScroll canScrollBack] && [botScroll canScrollForward]);
    HOLDS([botScroll offscreenStatusForDirection:1] == 2);
    saveShot(botScroll, @"bottom-scroll-start-light", NO);

    // Vertical mouse wheel ALSO scrolls horizontal bottom dock!
    FakeScrollEvent *botWheel = [[FakeScrollEvent new] autorelease];
    botWheel->loc = NSMakePoint(360, 32);
    botWheel->wheel = YES;
    botWheel->dy = -3.0;
    [botScroll scrollWheel:botWheel];
    HOLDS([botScroll testScrollOffset] > 50.0);
    HOLDS([botScroll canScrollBack] && [botScroll canScrollForward]);
    HOLDS([botScroll offscreenStatusForDirection:-1] == 2); // activity badge at index 0 is off-screen left!
    saveShot(botScroll, @"bottom-scroll-mid-light", NO);

    Dock *botScrollDark = [[[Dock alloc] initWithState:makeDockState(@"bottom", 40, 720, 16, 4, 17, 0, YES, NO)] autorelease];
    [botScrollDark testSetScroll:[botScroll testScrollOffset]];
    saveShot(botScrollDark, @"bottom-scroll-mid-dark", YES);

    if (!failures) puts("Dock smooth scaling, edge fade, wheel/chevron/keyboard scroll, offscreen badges and auto-reveal passed");
    [pool drain];
    return failures != 0;
}

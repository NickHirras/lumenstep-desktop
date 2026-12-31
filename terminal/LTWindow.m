// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTWindow.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>

static NSString *ltWindowTitle(void) { return @"Lumen Terminal"; }

#import "../kit/LumenForm.h"
#import "../kit/LumenScroll.h"
#import "LTFontSettings.h"
#import "LTBar.inc"
static const CGFloat kMinFontSize = 9.0;
static const CGFloat kMaxFontSize = 28.0;

static BOOL ltTestLogging(void) {
    return getenv("LUMEN_TERMINAL_TEST") != NULL;
}

// ============================================================================
// LTTerminalTab
// ============================================================================

// The split hierarchy is the pane model. Its leaves, in visual order, are
// terminal views. Only the focused leaf supplies the tab title and Find target.
@interface LTPaneSplit : NSSplitView {
    CGFloat expandedFraction;
    LMSpring focusBias;
    LMSpring focusTint;
    BOOL focusInitialized;
    LMControlMotion dividerMotion;
    BOOL dividerHovered;
    BOOL dividerDragging;
    NSTrackingRectTag dividerTracking;
    NSTimeInterval splitFrameRequested;
}
- (void)fitFocusedPane:(LTTerminalView *)focus;
- (CGFloat)splitFraction;
- (void)syncPaneFocusAnimated:(BOOL)animated;
- (double)focusBiasValue;
- (BOOL)isDividerAnimating;
@end

static LTTerminalView *ltFirstPane(NSView *root) {
    if ([root isKindOfClass:[LTTerminalView class]]) return (LTTerminalView *)root;
    for (NSView *child in [root subviews]) {
        LTTerminalView *pane = ltFirstPane(child);
        if (pane) return pane;
    }
    return nil;
}

@implementation LTPaneSplit
- (BOOL)isFlipped { return YES; }
- (CGFloat)dividerThickness { return LMSizeDividerHit; }
- (CGFloat)splitFraction {
    if (expandedFraction) return expandedFraction;
    NSRect first = [[[self subviews] objectAtIndex:0] frame];
    NSRect second = [[[self subviews] objectAtIndex:1] frame];
    CGFloat a = [self isVertical] ? NSWidth(first) : NSHeight(first);
    CGFloat b = [self isVertical] ? NSWidth(second) : NSHeight(second);
    return a > 0 && b > 0 ? a/(a+b) : 0.5;
}
- (NSRect)currentDividerRect {
    if ([[self subviews] count] != 2) return NSZeroRect;
    NSView *first = [[self subviews] objectAtIndex:0];
    NSView *second = [[self subviews] objectAtIndex:1];
    if ([first isHidden] || [second isHidden]) return NSZeroRect;
    NSRect f = [first frame];
    return [self isVertical]
        ? NSMakeRect(NSMaxX(f), 0, [self dividerThickness], NSHeight([self bounds]))
        : NSMakeRect(0, NSMaxY(f), NSWidth([self bounds]), [self dividerThickness]);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (dividerTracking) {
        [self removeTrackingRect:dividerTracking];
        dividerTracking = 0;
    }
    NSRect divRect = [self currentDividerRect];
    if (!NSIsEmptyRect(divRect)) {
        dividerTracking = [self addTrackingRect:divRect owner:self userData:NULL assumeInside:NO];
    }
    dividerHovered = NO;
}
- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    dividerHovered = YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    dividerHovered = NO;
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    BOOL onDivider = NSPointInRect(pt, [self currentDividerRect]);
    if (onDivider) {
        dividerDragging = YES;
        [self setNeedsDisplay:YES];
    }
    [super mouseDown:event];
    if (dividerDragging) {
        dividerDragging = NO;
        [self setNeedsDisplay:YES];
    }
}
static LTTerminalView *ltPendingPasteDescendant(NSView *root) {
    if ([root isKindOfClass:[LTTerminalView class]] && [(LTTerminalView *)root hasPendingPaste])
        return (LTTerminalView *)root;
    for (NSView *child in [root subviews]) {
        LTTerminalView *found = ltPendingPasteDescendant(child);
        if (found) return found;
    }
    return nil;
}

- (void)syncPaneFocusAnimated:(BOOL)animated {
    double targetBias = 0.0;
    double targetTint = 0.0;
    NSWindow *win = [self window];
    NSResponder *resp = (win && [win isKeyWindow]) ? [win firstResponder] : nil;
    if ([[self subviews] count] == 2) {
        NSView *first = [[self subviews] objectAtIndex:0];
        NSView *second = [[self subviews] objectAtIndex:1];
        NSView *focusView = [resp isKindOfClass:[NSView class]] ? (NSView *)resp : nil;
        if (!focusView || (![focusView isDescendantOf:first] && ![focusView isDescendantOf:second])) {
            focusView = ltPendingPasteDescendant(self);
        }
        if (focusView && [focusView isDescendantOf:first]) {
            targetBias = -1.0;
            targetTint = 1.0;
        } else if (focusView && [focusView isDescendantOf:second]) {
            targetBias = 1.0;
            targetTint = 1.0;
        }
    }
    NSTimeInterval now = LMMotionNow();
    BOOL instant = !animated || !focusInitialized || !win || ![win isVisible] || LMReducedMotion();
    LMSpringTargetSpec(&focusBias, targetBias, now, LMSpringSpatialFast, instant);
    LMSpringTargetSpec(&focusTint, targetTint, now, LMSpringEffectsFast, instant);
    focusInitialized = YES;
    [self setNeedsDisplay:YES];
}
- (double)focusBiasValue {
    LMSpringAdvance(&focusBias, LMMotionNow());
    return focusBias.value;
}
- (BOOL)isDividerAnimating {
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&focusBias, now);
    moving |= LMSpringAdvance(&focusTint, now);
    return moving || focusBias.end != 0 || focusTint.end != 0 ||
           dividerMotion.press.end != 0 || dividerMotion.wash.end != 0;
}
- (void)fitFocusedPane:(LTTerminalView *)focus {
    if ([[self subviews] count] != 2) return;
    NSView *first = [[self subviews] objectAtIndex:0], *second = [[self subviews] objectAtIndex:1];
    NSRect bounds = [self bounds];
    CGFloat extent = [self isVertical] ? NSWidth(bounds) : NSHeight(bounds);
    CGFloat minimum = ([self isVertical] ? LMLayoutNavigationMin : 3*LMSizeRow) * ltScale();
    if (extent < minimum*2 + [self dividerThickness]) {
        // Keep both PTYs and the last expanded ratio. Only the focused
        // branch participates in compact layout, keyboard cycling still
        // visits every leaf in tree order.
        if (!expandedFraction) expandedFraction = [self splitFraction];
        BOOL right = [focus isDescendantOf:second];
        [first setHidden:right];
        [second setHidden:!right];
        [(right ? second : first) setFrame:bounds];
    } else if (expandedFraction) {
        NSRect a,b;
        NSRectEdge edge = [self isVertical] ? NSMinXEdge : NSMinYEdge;
        NSDivideRect(bounds,&a,&b,floor((extent-[self dividerThickness])*expandedFraction),edge);
        NSDivideRect(b,&bounds,&b,[self dividerThickness],edge);
        expandedFraction = 0;
        [first setFrame:a]; [second setFrame:b];
        [first setHidden:NO]; [second setHidden:NO];
    }
    for (NSView *child in [self subviews])
        if (![child isHidden] && [child isKindOfClass:[LTPaneSplit class]])
            [(LTPaneSplit *)child fitFocusedPane:focus];
}
- (void)drawDividerInRect:(NSRect)rect {
    if (!focusInitialized) [self syncPaneFocusAnimated:NO];
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&focusBias, now);
    moving |= LMSpringAdvance(&focusTint, now);
    LMControlUpdate(&dividerMotion, self, YES, dividerHovered, dividerDragging, NO);
    if (moving) LMRequestFrame(self, &splitFrameRequested);

    LMPalette pal = LMPaletteCurrent();
    unsigned seed = (pal.accent == LMAccentSeed) ? LMPaletteDarkAccentText : pal.accent;
    LTTerminalView *pane = ltFirstPane(self);
    LTTerminalColors colors = pane ? [pane terminalColors] : (LTTerminalColors){0};
    unsigned canvas = LMPaletteDarkCanvas, rule = LMPaletteDarkRule, outline = LMPaletteDarkOutline;
    BOOL dark = YES;
    if (colors.fromFolio) {
        canvas = colors.background;
        dark = LMLuminance(canvas) < 0.18;
        rule = LMMixHex(canvas, colors.foreground, 0.16);
        outline = LMEnsureContrast(colors.foreground, rule, dark, 3.0);
        seed = colors.cursor;
    }
    unsigned paneAccent = LMEnsureContrast(seed, canvas, dark, 4.5);

    double washFrac = lmClamp01(dividerMotion.wash.value / LMOpacityPressed);
    unsigned seamBg = LMMixHex(canvas, rule, 0.72 + 0.28 * washFrac);
    [LMRawColor(seamBg) setFill];
    NSRectFill(rect);

    // Crisp 1-unit structural seam line down the center of the divider
    [LMRawColor(rule) setFill];
    if ([self isVertical]) {
        NSRectFill(NSMakeRect(floor(NSMidX(rect)), NSMinY(rect), LMStrokeRule, NSHeight(rect)));
    } else {
        NSRectFill(NSMakeRect(NSMinX(rect), floor(NSMidY(rect)), NSWidth(rect), LMStrokeRule));
    }

    // Tactile rounded grip capsule that leans toward and tints with the active pane
    double press = LMReducedMotion() ? 0.0 : MAX(0.0, dividerMotion.press.value);
    CGFloat gripLen = 28.0 + 8.0 * press;
    CGFloat gripThick = 2.0 + 0.6 * press;
    CGFloat shift = MAX(-1.75, MIN(1.75, 1.4 * focusBias.value));
    NSRect grip = [self isVertical]
        ? NSMakeRect(NSMidX(rect) - gripThick * 0.5 + shift, NSMidY(rect) - gripLen * 0.5, gripThick, gripLen)
        : NSMakeRect(NSMidX(rect) - gripLen * 0.5, NSMidY(rect) - gripThick * 0.5 + shift, gripLen, gripThick);
    double tintMix = lmClamp01(MAX(focusTint.value * 0.86, dividerDragging ? 1.0 : washFrac * 0.55));
    unsigned gripHex = LMMixHex(outline, paneAccent, tintMix);
    [LMRawColor(gripHex) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:gripThick * 0.5 yRadius:gripThick * 0.5] fill];
}
@end

static void ltCollectPanes(NSView *node, NSMutableArray *panes) {
    if ([node isKindOfClass:[LTTerminalView class]]) [panes addObject:node];
    else for (NSView *child in [node subviews]) ltCollectPanes(child, panes);
}

// Store only geometry in the tree. The separate list of sessions makes it
// possible to recover surviving panes when a shell exited during a crash.
static NSDictionary *ltSplitLayout(NSView *node) {
    if (![node isKindOfClass:[LTPaneSplit class]]) return [NSDictionary dictionary];
    LTPaneSplit *split = (LTPaneSplit *)node;
    NSView *first = [[split subviews] objectAtIndex:0];
    NSView *second = [[split subviews] objectAtIndex:1];
    BOOL vertical = [split isVertical];
    NSDictionary *left = ltSplitLayout(first), *right = ltSplitLayout(second);
    NSUInteger leftCount = [[left objectForKey:@"count"] unsignedIntegerValue] ?: 1;
    NSUInteger rightCount = [[right objectForKey:@"count"] unsignedIntegerValue] ?: 1;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:vertical], @"vertical",
        [NSNumber numberWithDouble:[split splitFraction]], @"fraction",
        [NSNumber numberWithUnsignedInteger:leftCount + rightCount], @"count",
        left, @"first", right, @"second", nil];
}

static void ltInstallPanes(LTPaneSplit *split, NSView *first, NSView *second, CGFloat fraction) {
    NSRect a, b;
    BOOL vertical = [split isVertical];
    NSRect bounds = [split bounds];
    CGFloat size = vertical ? NSWidth(bounds) : NSHeight(bounds);
    NSDivideRect(bounds, &a, &b, floor(MAX(0, size - [split dividerThickness]) * fraction),
                 vertical ? NSMinXEdge : NSMinYEdge);
    NSDivideRect(b, &bounds, &b, [split dividerThickness], vertical ? NSMinXEdge : NSMinYEdge);
    [first setFrame:a];
    [second setFrame:b];
    [split addSubview:first];
    [split addSubview:second];
    [split adjustSubviews];
}

static NSView *ltBuildPaneTree(NSArray *panes, NSRange range, NSDictionary *tree, NSRect frame) {
    if (range.length == 1) return [panes objectAtIndex:range.location];
    if ([[tree objectForKey:@"count"] unsignedIntegerValue] != range.length) tree = nil;
    BOOL vertical = tree ? [[tree objectForKey:@"vertical"] boolValue] : NSWidth(frame) >= NSHeight(frame);
    NSDictionary *left = [tree objectForKey:@"first"];
    NSUInteger n = tree ? ([[left objectForKey:@"count"] unsignedIntegerValue] ?: 1) : range.length / 2;
    if (n >= range.length) n = range.length / 2;
    CGFloat fraction = [[tree objectForKey:@"fraction"] doubleValue];
    if (!(fraction > 0 && fraction < 1)) fraction = 0.5;
    LTPaneSplit *split = [[[LTPaneSplit alloc] initWithFrame:frame] autorelease];
    [split setVertical:vertical];
    NSView *a = ltBuildPaneTree(panes, NSMakeRange(range.location, n), left, frame);
    NSView *b = ltBuildPaneTree(panes, NSMakeRange(range.location + n, range.length - n),
                                [tree objectForKey:@"second"], frame);
    ltInstallPanes(split, a, b, fraction);
    return split;
}

@implementation LTTerminalTab

- (id)initWithView:(LTTerminalView *)view tabNumber:(NSUInteger)num {
    self = [super init];
    if (!self) return nil;
    tabNumber = num;
    [self setTerminalView:view];
    return self;
}

- (void)dealloc {
    [terminalView release];
    [title release];
    [containerName release];
    [remoteName release];
    [super dealloc];
}

- (LTTerminalView *)terminalView { return terminalView; }
- (void)setTerminalView:(LTTerminalView *)view {
    [view retain];
    [terminalView release];
    terminalView = view;
    [self setTitle:[view terminalTitle]];
    exited = [view hasExited];
    elevated = [view isElevated];
    [self setContainerName:[view containerName]];
    [self setRemoteName:[view remoteName]];
}

- (NSView *)rootView {
    NSView *root = terminalView;
    while ([[root superview] isKindOfClass:[LTPaneSplit class]]) root = [root superview];
    return root;
}

- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    ltCollectPanes([self rootView], views);
    return views;
}

- (NSString *)title { return title; }
- (NSString *)windowTitle {
    if (!exited) {
        NSString *place = remoteName ?: containerName;
        if (place && ![title isEqual:place] &&
            ![title isEqual:[@"Finished · " stringByAppendingString:place]]) {
            return [NSString stringWithFormat:@"%@ · %@", place, title];
        }
    }
    return title;
}
- (NSString *)displayTitle {
    NSUInteger panes = [[self allTerminalViews] count];
    NSString *state = exited ? @"Exited · " : elevated ? @"Elevated · " : @"";
    // A tab that is called like its place already says so. The number and the end of the title, such as the
    // folder, stay readable when the rest is cut.
    NSString *place = remoteName ?: containerName;
    if (place && !exited && ![title isEqual:place] &&
        ![title isEqual:[@"Finished · " stringByAppendingString:place]])
        state = [state stringByAppendingFormat:@"%@ · ", place];
    NSString *suffix = panes > 1 ? [NSString stringWithFormat:@" · %lu panes",(unsigned long)panes] : @"";
    return [NSString stringWithFormat:@"%lu  %@%@%@",(unsigned long)tabNumber,state,title,suffix];
}
- (void)setTitle:(NSString *)newTitle {
    NSString *clean = [newTitle stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![clean length]) {
        clean = [NSString stringWithFormat:@"Shell %lu", (unsigned long)tabNumber];
    }
    [clean retain];
    [title release];
    title = clean;
}
- (BOOL)hasExited { return exited; }
- (void)setExited:(BOOL)flag { exited = flag; }
- (BOOL)isElevated { return elevated; }
- (void)setElevated:(BOOL)flag { elevated = flag; }
- (NSString *)containerName { return containerName; }
- (void)setContainerName:(NSString *)name {
    if (name == containerName) return;
    [containerName release];
    containerName = [name copy];
}
- (NSString *)remoteName { return remoteName; }
- (void)setRemoteName:(NSString *)name {
    if (name == remoteName) return;
    [remoteName release];
    remoteName = [name copy];
}
- (NSUInteger)tabNumber { return tabNumber; }

@end

@interface LTTerminalHostView : NSView
@end

@implementation LTTerminalHostView
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    LTTerminalView *pane = ltFirstPane(self);
    LTTerminalColors colors = pane ? [pane terminalColors] : (LTTerminalColors){0};
    [LMRawColor(colors.fromFolio ? colors.background : LMPaletteDarkCanvas) setFill];
    NSRectFill(dirty);
}
@end

// ============================================================================
// LTSurfaceView (main window content view with unified header integration)
// ============================================================================

@interface LTSurfaceView : NSView {
    LTWindowController *controller;
}
- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl;
- (void)forgetController;
@end

@interface LTWindowController (LTResizeLayout)
- (void)layoutViewsFromResize:(BOOL)resizing;
- (void)noteWindowClosing;
- (void)applyFontSize:(CGFloat)size;
@end

@implementation LTSurfaceView

- (id)initWithFrame:(NSRect)frame controller:(LTWindowController *)ctrl {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    controller = ctrl;
    return self;
}

// A window on its way out can still be laid out after its controller is gone.
- (void)forgetController { controller = nil; }

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    BOOL resized = !NSEqualSizes(oldSize, [self bounds].size);
    [controller layoutViewsFromResize:resized];
}

- (void)drawRect:(NSRect)dirty {
    [LMColorHeaderBg() set];
    NSRectFill(dirty);
    if (!LMHeaderClass()) LMLabel(ltWindowTitle(),LMSpace4,LMSpace4,LMLayoutListMin,LMTypeActionSize,YES,LMPaletteLightInk);
}
@end

@implementation LTWindow

- (void)dealloc {
    [lastHandledKeyEvent release];
    [super dealloc];
}

// AppKit can route a shortcut through both entry points. Keep the event alive
// so a later keystroke cannot reuse its address and look like a duplicate.
- (void)rememberHandledEvent:(NSEvent *)event {
    [event retain];
    [lastHandledKeyEvent release];
    lastHandledKeyEvent = event;
}

- (BOOL)makeFirstResponder:(NSResponder *)responder {
    BOOL accepted = [super makeFirstResponder:responder];
    if (accepted && [responder isKindOfClass:[LTTerminalView class]])
        [ltController focusPane:(LTTerminalView *)responder];
    return accepted;
}

- (void)setLTController:(LTWindowController *)controller {
    ltController = controller;
}

- (void)terminalSetZoom:(CGFloat)scale {
    [ltController applyFontSize:scale * LTBaseSize()];
}

- (NSString *)paneDescription:(NSView *)view {
    LTTerminalTab *tab = [ltController activeTab];
    NSArray *panes = [tab allTerminalViews];
    NSUInteger index = [panes indexOfObjectIdenticalTo:view];
    if (index == NSNotFound) return @"this pane";
    BOOL multiTabs = [[ltController tabs] count] > 1;
    BOOL multiPanes = [panes count] > 1;
    if (multiTabs && multiPanes)
        return [NSString stringWithFormat:@"tab %lu, pane %lu",(unsigned long)[tab tabNumber],(unsigned long)index+1];
    if (multiTabs)
        return [NSString stringWithFormat:@"tab %lu",(unsigned long)[tab tabNumber]];
    if (multiPanes)
        return [NSString stringWithFormat:@"pane %lu",(unsigned long)index+1];
    return nil;
}
- (void)trackTerminal:(NSView *)view at:(NSPoint)point {
    terminalScroll = view;
    terminalPoint = point;
}
- (BOOL)lumenAcceptsScrollMomentum {
    if (!terminalScroll) return [super lumenAcceptsScrollMomentum];
    NSView *root = [self contentView];
    NSView *hit = [root hitTest:[[root superview] convertPoint:terminalPoint fromView:nil]];
    return hit == terminalScroll && [hit isKindOfClass:[LTTerminalView class]] && [(LTTerminalView *)hit canCoast];
}
- (void)resignKeyWindow { terminalScroll = nil; [super resignKeyWindow]; }
- (void)close {
    // Mark closing before NSWindowWillCloseNotification so owner-local LMReview
    // callbacks cannot re-order this LMDocumentWindow back into LMLifetime.
    [ltController noteWindowClosing];
    [super close];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMReview *sheet = [LMReview activeIn:self];
    if (sheet) return [sheet performKeyEquivalent:event];
    if (ltController && event != lastHandledKeyEvent && [ltController handleKeyEquivalentEvent:event]) {
        [self rememberHandledEvent:event];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSScrollWheel && [event respondsToSelector:@selector(lumenIsMomentum)] &&
        [event lumenIsMomentum] && terminalScroll) {
        if ([self lumenAcceptsScrollMomentum]) [terminalScroll scrollWheel:event];
        else terminalScroll = nil;
        return;
    }
    if ([event type] == NSScrollWheel || [event type] == NSLeftMouseDown || [event type] == NSKeyDown)
        terminalScroll = nil;
    LMReview *sheet = [LMReview activeIn:self];
    if (sheet && [event type] == NSKeyDown) {
        if (![sheet performKeyEquivalent:event]) [super sendEvent:event];
        return;
    }
    if ([event type] == NSKeyDown && ltController && event != lastHandledKeyEvent) {
        if ([ltController handleKeyEquivalentEvent:event]) {
            [self rememberHandledEvent:event];
            return;
        }
    }
    [super sendEvent:event];
}

@end

// ============================================================================
// LTWindowController
// ============================================================================

@interface LTWindowController (Private)
- (void)buildWindow;
- (void)displayTabAtIndex:(NSInteger)index;
- (void)finishTabSearch;
- (void)observePane:(LTTerminalView *)view;
- (void)finishCloseKeepingSessions:(BOOL)keep;
- (void)confirmDialogCancel:(id)sender;
- (void)dismissConfirmWindow;
- (void)forceCloseTabAtIndex:(NSInteger)index;
- (void)presentConfirmationOfKind:(NSInteger)kind tabIndex:(NSInteger)index runningCount:(NSUInteger)count;
- (void)forceClosePane:(LTTerminalView *)view;
@end

@implementation LTWindowController

- (id)initWithDelegate:(id)appDelegate {
    self = [super init];
    if (!self) return nil;
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"LTKeepOnClose"]];
    delegate = appDelegate;
    tabs = [[NSMutableArray alloc] init];
    activeIndex = -1;
    nextTabNumber = 1;
    fontSize = LTBaseSize();
    pendingCloseTabIndex = -1;

    [self buildWindow];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self dismissConfirmWindow];
    [self stopAllSessions];
    [tabRowDisclosure invalidate];
    [tabRowDisclosure release];
    [findDisclosure invalidate];
    [findDisclosure release];
    [tabs release];
    [beforeTabSearch release];
    [tabStrip release];
    [tabRowClip release];
    [findBar release];
    [findClip release];
    [terminalHost release];
    [(LTSurfaceView *)surface forgetController];
    [surface release];
    [window setDelegate:nil];
    [window setLTController:nil];
    [window close];
    [window release];
    [super dealloc];
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 980, 660);
    window = [[LTWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered
            defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutCompactMin)];
    [window setTitle:ltWindowTitle()];
    [window setDelegate:(id)self];
    [window setLTController:self];
    [window setAcceptsMouseMovedEvents:YES];

    surface = [[LTSurfaceView alloc] initWithFrame:frame controller:self];
    [window setContentView:surface];

    tabRowDisclosure = [[LMDisclosure alloc] initWithLayoutDelegate:self];
    tabRowClip = [[LMRevealView alloc] initWithFrame:NSZeroRect];
    [tabRowClip setHidden:YES];
    [surface addSubview:tabRowClip];
    tabStrip = [[LTTabStripView alloc] initWithFrame:NSZeroRect controller:self];
    [surface addSubview:tabStrip];
    findDisclosure = [[LMDisclosure alloc] initWithLayoutDelegate:self];
    findClip = [[LMRevealView alloc] initWithFrame:NSZeroRect];
    [surface addSubview:findClip];
    findBar = [[LTFindBarView alloc] initWithFrame:NSZeroRect controller:self];
    [findClip addSubview:findBar];
    restart = ltTool(surface,self,@selector(restartActiveTab:),@"Restart Shell",@"Restart Shell",-1);
    closeExited = ltTool(surface,self,@selector(closePane:),@"Close Pane",@"Close",-1);
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:)
        name:GSThemeDidActivateNotification object:nil];

    // Terminal host canvas
    terminalHost = [[LTTerminalHostView alloc] initWithFrame:NSMakeRect(0, 100, NSWidth(frame), 500)];
    [surface addSubview:terminalHost];

    // Attach Lumen unified header below our controls
    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:surface title:@"Terminal"];
    }

    [self layoutViews];
}

- (void)showWindow {
    windowClosing = NO;
    if (![tabs count]) [self newTab:nil];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    LTTerminalView *active = [self activeTerminalView];
    if (active) {
        [window makeFirstResponder:active];
    }
    NSLog(@"LumenTerminal: ready tabs=%lu", (unsigned long)[tabs count]);
}

- (id)delegate { return delegate; }
- (LTWindow *)window { return window; }
- (NSArray *)tabs { return tabs; }
- (NSInteger)activeIndex { return activeIndex; }
- (CGFloat)fontSize { return fontSize; }
- (BOOL)isFindVisible { return findVisible; }
- (CGFloat)disclosedFindHeight { return [findDisclosure height]; }
- (BOOL)isFindTransitionRunning { return findAnimating; }
- (CGFloat)disclosedTabRowHeight { return [tabRowDisclosure height]; }
- (BOOL)isTabStripSeparate { return stripSeparate; }

- (LTTerminalTab *)activeTab {
    if (activeIndex < 0 || (NSUInteger)activeIndex >= [tabs count]) return nil;
    return [tabs objectAtIndex:(NSUInteger)activeIndex];
}

- (LTTerminalView *)activeTerminalView {
    return [[self activeTab] terminalView];
}

- (NSUInteger)runningSessionCount {
    NSUInteger running = 0;
    for (LTTerminalView *view in [self allTerminalViews]) {
        if (![view hasExited]) running++;
    }
    return running;
}

static void ltSyncSplitsInTree(NSView *node, BOOL animated) {
    if ([node isKindOfClass:[LTPaneSplit class]]) {
        [(LTPaneSplit *)node syncPaneFocusAnimated:animated];
        for (NSView *child in [node subviews]) ltSyncSplitsInTree(child, animated);
    }
}

- (void)appearanceChanged:(NSNotification *)note {
    (void)note;
    LMAppearanceRefresh();
    [self layoutViews];
    for (LTTerminalTab *tab in tabs) {
        [[tab rootView] setNeedsDisplay:YES];
    }
}

- (CGFloat)targetFindBarHeightForWidth:(CGFloat)w {
    if (!findVisible) return 0.0;
    CGFloat bar = ltBarHeight();
    return bar + (w < LMLayoutDetailMin * ltScale() ? ceil(LMTypeBodyHeight * ltScale()) : 0.0);
}

- (void)setAllPanesGridResizeSuspended:(BOOL)suspended {
    for (LTTerminalView *view in [self allTerminalViews]) {
        [view setGridResizeSuspended:suspended];
    }
}

- (void)applyContentFramesWithTabRowHeight:(CGFloat)tabRowEdge
                         disclosedFindHeight:(CGFloat)edge
                            targetFindHeight:(CGFloat)targetFind {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b), bar = ltBarHeight();
    BOOL showTabClip = ([tabStrip superview] == tabRowClip) && (stripSeparate || tabRowEdge > 0.5);
    [tabRowClip setAcceptingInput:stripSeparate];
    [tabRowClip setHidden:!showTabClip];
    if (showTabClip) {
        [tabRowClip setFrame:NSMakeRect(0, LMSizeHeader, w, tabRowEdge)];
        CGFloat stripH = MAX(bar, tabRowEdge);
        [tabStrip setFrame:NSMakeRect(0, MIN(0.0, tabRowEdge - bar), w, stripH)];
        [tabStrip refreshWithSeparateRow:YES windowActive:[window isKeyWindow]];
    }

    CGFloat top = LMSizeHeader + tabRowEdge;
    BOOL showClip = findVisible || edge > 0.5;
    [findClip setAcceptingInput:findVisible];
    [findClip setHidden:!showClip];
    [findBar setHidden:!showClip];
    if (showClip) {
        CGFloat naturalH = targetFind > 0 ? targetFind : (lastFindHeight > 0 ? lastFindHeight : bar);
        [findClip setFrame:NSMakeRect(0, top, w, edge)];
        CGFloat barH = MAX(naturalH, edge);
        [findBar setFrame:NSMakeRect(0, MIN(0.0, edge - naturalH), w, barH)];
        [findBar layoutControls];
    }

    CGFloat y = top + edge;
    BOOL exited = [[self activeTab] hasExited];
    [restart setHidden:!exited];
    [closeExited setHidden:!exited];
    if (exited) {
        BOOL rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
        LMPalette colors = LMPaletteCurrent();
        [(LMBarButton *)restart setFont:LMFont(LMTypeActionSize * ltScale(), NO)];
        [(LMBarButton *)closeExited setFont:LMFont(LMTypeActionSize * ltScale(), NO)];
        [(LMBarButton *)restart setPrimary:YES];
        [(LMBarButton *)restart configure:@"Restart Shell" label:@"Restart Shell" selected:NO palette:colors];
        [(LMBarButton *)closeExited configure:@"Close Pane" label:@"Close" selected:NO palette:colors];
        [restart setFrame:LMLogicalRect(b, NSMakeRect(LMSpace2, y + LMSpace2, w / 2 - LMSpace3, ltControl()), rtl)];
        [closeExited setFrame:LMLogicalRect(b, NSMakeRect(w / 2 + LMSpace1, y + LMSpace2, w / 2 - LMSpace3, ltControl()), rtl)];
        y += bar;
    }

    CGFloat termH = MAX(40.0, h - y);
    [terminalHost setFrame:NSMakeRect(0, y, w, termH)];
    NSRect hostBounds = [terminalHost bounds];
    for (LTTerminalTab *tab in tabs) {
        NSView *root = [tab rootView];
        [root setFrame:hostBounds];
        if ([root isKindOfClass:[LTPaneSplit class]])
            [(LTPaneSplit *)root fitFocusedPane:[tab terminalView]];
    }
}

static NSView *ltFirstOverlayIn(NSView *parent) {
    Class menuCls = NSClassFromString(@"LTContextMenuView");
    Class reviewCls = NSClassFromString(@"LMReview");
    Class printCls = NSClassFromString(@"LMPrintSheet");
    for (NSView *sub in [parent subviews]) {
        if ([sub isHidden]) continue;
        if ((menuCls && [sub isKindOfClass:menuCls]) ||
            (reviewCls && [sub isKindOfClass:reviewCls]) ||
            (printCls && [sub isKindOfClass:printCls]) ||
            ([sub respondsToSelector:@selector(accessibilityRole)] &&
             [[(id)sub accessibilityRole] isEqual:NSAccessibilitySheetRole])) {
            return sub;
        }
    }
    return nil;
}

- (void)placeTabStripInParent:(NSView *)parent {
    if ([tabStrip superview] == parent) return;
    [tabStrip retain];
    [tabStrip removeFromSuperview];
    NSView *overlay = ltFirstOverlayIn(parent);
    if (overlay) [parent addSubview:tabStrip positioned:NSWindowBelow relativeTo:overlay];
    else [parent addSubview:tabStrip];
    [tabStrip release];
}

- (void)layoutIntegratedTabStripInHeaderSlot:(NSRect)headerSlot headerToolsWidth:(CGFloat)headerToolsW rtl:(BOOL)rtl {
    [self placeTabStripInParent:surface];
    NSRect frame = headerSlot;
    frame.size.width = MAX(0.0, NSWidth(frame) - headerToolsW);
    if (rtl) frame.origin.x += headerToolsW;
    [tabStrip setHidden:NO];
    [tabStrip setFrame:frame];
    [tabStrip refreshWithSeparateRow:NO windowActive:[window isKeyWindow]];
}

- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    (void)progress;
    if (!surface || !terminalHost) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b);
    BOOL rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat bar = ltBarHeight();
    CGFloat tabRowEdge = [tabRowDisclosure height];
    CGFloat targetTabRow = stripSeparate ? bar : 0.0;
    CGFloat targetFind = [self targetFindBarHeightForWidth:w];
    CGFloat edge = [findDisclosure height];

    if (fabs(tabRowEdge - targetTabRow) < 0.5 && ![tabRowDisclosure isRunning] && tabRowAnimating) {
        tabRowAnimating = NO;
        if (!stripSeparate) {
            CGFloat scale = ltScale();
            BOOL useHeaderTools = (LMHeaderClass() != Nil) && (w >= 420.0 * scale);
            CGFloat headerToolsW = [tabStrip preferredHeaderToolsWidthForWindowWidth:w inHeader:useHeaderTools];
            CGFloat minStripW = LMTabStripHeaderMinimum([[tabStrip visibleTabs] count],
                [tabStrip pinnedStripTrailingWidthForCount:[[tabStrip visibleTabs] count]] + headerToolsW,
                scale, NO);
            NSRect slot = LMHeaderStripFrame(w, bar, minStripW, rtl);
            if (!NSIsEmptyRect(slot)) {
                [self layoutIntegratedTabStripInHeaderSlot:slot headerToolsWidth:headerToolsW rtl:rtl];
            }
            for (NSView *view in [surface subviews]) {
                if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                    [view setHeaderStripVisible:YES integrated:YES];
                    break;
                }
            }
        }
    }

    if (fabs(edge - targetFind) < 0.5 && ![findDisclosure isRunning] && findAnimating) {
        findAnimating = NO;
    }
    if (!findAnimating && !tabRowAnimating) {
        [self setAllPanesGridResizeSuspended:NO];
    }
    [self applyContentFramesWithTabRowHeight:tabRowEdge disclosedFindHeight:edge targetFindHeight:targetFind];
    [surface setNeedsDisplay:YES];
}

- (void)layoutViewsFromResize:(BOOL)resizing {
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    CGFloat scale = ltScale();
    BOOL rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    BOOL scaleChanged = (lastLayoutScale > 0 && fabs(lastLayoutScale - scale) > 0.001);
    lastLayoutScale = scale;

    CGFloat bar = ltBarHeight();
    BOOL useHeaderTools = (LMHeaderClass() != Nil) && (w >= 420.0 * scale);
    [tabStrip layoutHeaderToolsInSurface:surface windowWidth:w inHeader:useHeaderTools];
    CGFloat headerToolsW = [tabStrip preferredHeaderToolsWidthForWindowWidth:w inHeader:useHeaderTools];
    NSUInteger visibleCount = [[tabStrip visibleTabs] count];
    CGFloat minStripW = LMTabStripHeaderMinimum(visibleCount,
        [tabStrip pinnedStripTrailingWidthForCount:visibleCount] + headerToolsW,
        scale, stripSeparate);

    NSRect headerSlot = NSZeroRect;
    BOOL integrated = NO;
    if (LMHeaderClass()) {
        headerSlot = LMHeaderStripFrame(w, bar, minStripW, rtl);
        integrated = !NSIsEmptyRect(headerSlot);
    }
    stripSeparate = !integrated;

    CGFloat targetTabRow = stripSeparate ? bar : 0.0;
    BOOL tabTargetChanged = fabs(targetTabRow - lastTargetTabRow) > 0.5;
    CGFloat targetFind = [self targetFindBarHeightForWidth:w];
    if (targetFind > 0) lastFindHeight = targetFind;
    BOOL findTargetChanged = fabs(targetFind - lastTargetFind) > 0.5;

    BOOL allowMotion = !resizing && !scaleChanged && [window isVisible] && !LMReducedMotion();
    if (allowMotion && (findAnimating || tabRowAnimating || findTargetChanged || tabTargetChanged)) {
        if (tabTargetChanged || findTargetChanged) {
            lastTargetTabRow = targetTabRow;
            lastTargetFind = targetFind;
            // Commit settled PTY grid rows once so shells never get a SIGWINCH storm.
            [self setAllPanesGridResizeSuspended:NO];
            CGFloat settledY = LMSizeHeader + targetTabRow + targetFind + ([[self activeTab] hasExited] ? bar : 0);
            NSRect settledBounds = NSMakeRect(0, 0, w, MAX(40.0, h - settledY));
            for (LTTerminalTab *tab in tabs) {
                NSView *root = [tab rootView];
                [root setFrame:settledBounds];
                if ([root isKindOfClass:[LTPaneSplit class]])
                    [(LTPaneSplit *)root fitFocusedPane:[tab terminalView]];
            }
            [self setAllPanesGridResizeSuspended:YES];
            if (tabTargetChanged) {
                tabRowAnimating = YES;
                if (stripSeparate) {
                    [self placeTabStripInParent:tabRowClip];
                    for (NSView *view in [surface subviews]) {
                        if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                            [view setHeaderStripVisible:YES integrated:NO];
                            break;
                        }
                    }
                } else {
                    // Keep the header caption visible while the Row 2 strip glides up into it.
                    for (NSView *view in [surface subviews]) {
                        if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                            [view setHeaderStripVisible:YES integrated:NO];
                            break;
                        }
                    }
                }
                [tabRowDisclosure setHeight:targetTabRow animated:YES];
            }
            if (findTargetChanged) {
                findAnimating = YES;
                [findDisclosure setHeight:targetFind animated:YES];
            }
        }
        if (!stripSeparate && !tabRowAnimating) {
            [self layoutIntegratedTabStripInHeaderSlot:headerSlot headerToolsWidth:headerToolsW rtl:rtl];
            for (NSView *view in [surface subviews]) {
                if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                    [view setHeaderStripVisible:YES integrated:YES];
                    break;
                }
            }
        }
        [self applyContentFramesWithTabRowHeight:[tabRowDisclosure height]
                             disclosedFindHeight:[findDisclosure height]
                                targetFindHeight:targetFind];
    } else {
        lastTargetTabRow = targetTabRow;
        lastTargetFind = targetFind;
        tabRowAnimating = NO;
        findAnimating = NO;
        [self setAllPanesGridResizeSuspended:NO];
        [tabRowDisclosure setHeight:targetTabRow animated:NO];
        [findDisclosure setHeight:targetFind animated:NO];
        if (stripSeparate) {
            [self placeTabStripInParent:tabRowClip];
            for (NSView *view in [surface subviews]) {
                if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                    [view setHeaderStripVisible:YES integrated:NO];
                    break;
                }
            }
        } else {
            [self layoutIntegratedTabStripInHeaderSlot:headerSlot headerToolsWidth:headerToolsW rtl:rtl];
            for (NSView *view in [surface subviews]) {
                if ([view respondsToSelector:@selector(setHeaderStripVisible:integrated:)]) {
                    [view setHeaderStripVisible:YES integrated:YES];
                    break;
                }
            }
        }
        [self applyContentFramesWithTabRowHeight:[tabRowDisclosure height]
                             disclosedFindHeight:[findDisclosure height]
                                targetFindHeight:targetFind];
    }

    [surface setNeedsDisplay:YES];
    [tabStrip setNeedsDisplay:YES];
}

- (void)layoutViews {
    [self layoutViewsFromResize:NO];
}

- (void)syncChromeAndTitle {
    LTTerminalTab *active = [self activeTab];
    if (active && [tabs count] > 0) {
        NSString *t = [active windowTitle];
        if ([window isVisible] && [t length] > 0 && ![t isEqual:ltWindowTitle()]) {
            [window setTitle:[NSString stringWithFormat:@"%@ — %@", t, ltWindowTitle()]];
        } else {
            [window setTitle:ltWindowTitle()];
        }
    } else {
        [window setTitle:ltWindowTitle()];
    }
    [self layoutViews];
    if ([delegate respondsToSelector:@selector(terminalWindowDidChangeTabs:)]) {
        [delegate terminalWindowDidChangeTabs:self];
    }
}

// ============================================================================
// Terminal View Lifecycle & Notifications
// ============================================================================

- (LTTerminalView *)emptyPane {
    NSRect bounds = [terminalHost bounds];
    if (NSWidth(bounds) < 40 || NSHeight(bounds) < 40) {
        bounds = NSMakeRect(0, 0, 960, 540);
    }
    LTTerminalView *view = [[[LTTerminalView alloc] initWithFrame:bounds] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [view setFontSize:fontSize];

    [self observePane:view];
    return view;
}

- (LTTerminalView *)createPane:(NSString *)sessionID host:(NSString *)host directory:(NSString *)cwd {
    LTTerminalView *view = [self emptyPane];
    [view startSession:sessionID host:host directory:cwd];
    return view;
}

- (LTTerminalView *)createPaneInContainer:(NSString *)container name:(NSString *)name directory:(NSString *)cwd {
    LTTerminalView *view = [self emptyPane];
    [view startContainer:container name:name directory:cwd];
    return view;
}

- (void)observePane:(LTTerminalView *)view {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(terminalTitleDidChange:) name:LTTerminalTitleDidChange object:view];
    [nc addObserver:self selector:@selector(terminalDidExit:) name:LTTerminalDidExit object:view];
    [nc addObserver:self selector:@selector(terminalElevatedDidChange:) name:LTTerminalElevatedDidChange object:view];
    [nc addObserver:self selector:@selector(terminalContainerDidChange:) name:LTTerminalContainerDidChange object:view];
    [nc addObserver:self selector:@selector(terminalRemoteDidChange:) name:LTTerminalRemoteDidChange object:view];
}

- (void)terminalTitleDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        if ([tab terminalView] == view) {
            [tab setTitle:[view terminalTitle]];
            if (ltTestLogging()) {
                NSLog(@"LumenTerminal: title tab=%lu title=<%@>", (unsigned long)i, [tab title]);
            }
            [self syncChromeAndTitle];
            return;
        }
    }
}

- (void)terminalDidExit:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        NSArray *panes = [tab allTerminalViews];
        if (![panes containsObject:view]) continue;
        if ([view shouldAutoCloseOnExit]) {
            if (ltTestLogging()) {
                NSLog(@"LumenTerminal: auto-close tab=%lu title=<%@>", (unsigned long)i, [tab title]);
            }
            if ([[view superview] isKindOfClass:[LTPaneSplit class]]) {
                [self forceClosePane:view];
            } else {
                [self forceCloseTabAtIndex:(NSInteger)i];
            }
            return;
        }
        if ([tab terminalView] == view) {
            [tab setExited:YES];
            [tab setElevated:NO];
            [tab setContainerName:nil];
            [tab setRemoteName:nil];
            [tab setTitle:[view terminalTitle]];
            if (ltTestLogging()) {
                NSLog(@"LumenTerminal: exited tab=%lu title=<%@>", (unsigned long)i, [tab title]);
            }
            [self syncChromeAndTitle];
        } else {
            [surface setNeedsDisplay:YES];
        }
        return;
    }
}

- (void)terminalElevatedDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        LTTerminalTab *tab = [tabs objectAtIndex:i];
        if ([tab terminalView] == view) {
            BOOL next = [view isElevated];
            if ([tab isElevated] != next) {
                [tab setElevated:next];
                if (ltTestLogging()) {
                    NSLog(@"LumenTerminal: elevated tab=%lu elevated=%d",
                          (unsigned long)i, next ? 1 : 0);
                }
                [tabStrip refresh];
                if ((NSInteger)i == activeIndex) {
                    [surface setNeedsDisplay:YES];
                }
            }
            return;
        }
    }
}

- (void)terminalContainerDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (LTTerminalTab *tab in tabs) {
        if ([tab terminalView] != view) continue;
        [tab setContainerName:[view containerName]];
        if (ltTestLogging()) {
            NSLog(@"LumenTerminal: container tab=%lu container=<%@>",
                  (unsigned long)[tabs indexOfObjectIdenticalTo:tab], [tab containerName] ?: @"");
        }
        // The Tabs menu names it too.
        [self syncChromeAndTitle];
        return;
    }
}

- (void)terminalRemoteDidChange:(NSNotification *)note {
    LTTerminalView *view = [note object];
    for (LTTerminalTab *tab in tabs) {
        if ([tab terminalView] != view) continue;
        [tab setRemoteName:[view remoteName]];
        [tab setTitle:[view terminalTitle]];
        if (ltTestLogging()) {
            NSLog(@"LumenTerminal: remote tab=%lu remote=<%@>",
                  (unsigned long)[tabs indexOfObjectIdenticalTo:tab], [tab remoteName] ?: @"");
        }
        [self syncChromeAndTitle];
        return;
    }
}

// ============================================================================
// Tab Management
// ============================================================================

- (NSString *)localDirectory {
    LTTerminalView *view = [self activeTerminalView];
    return [[view sessionHost] length] ? nil : [view workingDirectory];
}

- (BOOL)isReviewing { return confirmKind || [LMReview activeIn:window] != nil; }

- (void)moveTab:(LTTerminalTab *)item toIndex:(NSInteger)index {
    if ([self isReviewing] || index < 0 || index >= (NSInteger)[tabs count] || ![tabs containsObject:item]) return;
    [item retain];
    [tabs removeObjectIdenticalTo:item];
    [tabs insertObject:item atIndex:index];
    [item release];
    [self selectTabAtIndex:index];
}
- (void)moveLeft:(id)sender { [self moveTab:[self activeTab] toIndex:activeIndex-1]; }
- (void)moveRight:(id)sender { [self moveTab:[self activeTab] toIndex:activeIndex+1]; }

- (BOOL)transferTab:(LTTerminalTab *)item to:(LTWindowController *)other {
    if (!other || [other->tabs count] || [tabs count] < 2 || [self isReviewing] || !item || ![tabs containsObject:item]) return NO;
    NSUInteger oldIndex = [tabs indexOfObjectIdenticalTo:item];
    BOOL wasActive = (item == [self activeTab]);
    if (wasActive) {
        [self finishTabSearch];
        if (findVisible) [self hideFindBar:nil];
    }
    [item retain];
    [other->tabs addObject:item];
    other->nextTabNumber = [item tabNumber] + 1;
    other->fontSize = fontSize;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (LTTerminalView *view in [item allTerminalViews]) {
        [nc removeObserver:self name:nil object:view];
        [other observePane:view];
    }
    NSView *root = [[item rootView] retain];
    [root removeFromSuperview];
    [other->terminalHost addSubview:root];
    [root release];
    [tabs removeObjectIdenticalTo:item];
    [item release];
    [other selectTabAtIndex:0];
    if (wasActive) {
        [self selectTabAtIndex:MIN((NSInteger)oldIndex, (NSInteger)[tabs count] - 1)];
    } else {
        if ((NSInteger)oldIndex < activeIndex) activeIndex--;
        [self syncChromeAndTitle];
    }
    return YES;
}

- (BOOL)transferActiveTabTo:(LTWindowController *)other {
    return [self transferTab:[self activeTab] to:other];
}

- (void)newTab:(id)sender {
    [self openSession:nil host:nil directory:[self localDirectory]];
}

- (void)openTabWithPane:(LTTerminalView *)view {
    [terminalHost addSubview:view];
    LTTerminalTab *tab = [[[LTTerminalTab alloc] initWithView:view tabNumber:nextTabNumber++] autorelease];
    [tabs insertObject:tab atIndex:activeIndex+1];
    [self selectTabAtIndex:activeIndex+1];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: new-tab count=%lu active=%ld",
              (unsigned long)[tabs count], (long)activeIndex);
    }
}

- (void)openSession:(NSString *)sessionID host:(NSString *)host directory:(NSString *)cwd {
    [self openTabWithPane:[self createPane:sessionID host:host directory:cwd]];
}

- (void)openContainer:(NSString *)container name:(NSString *)name directory:(NSString *)cwd {
    [self openTabWithPane:[self createPaneInContainer:container name:name directory:cwd]];
}

- (void)openCommand:(NSString *)program
          arguments:(NSArray *)args
          directory:(NSString *)cwd
              title:(NSString *)title
               hold:(BOOL)hold {
    LTTerminalView *view = [self emptyPane];
    [view startCommand:program arguments:args directory:cwd title:title hold:hold];
    [terminalHost addSubview:view];
    LTTerminalTab *tab = [[[LTTerminalTab alloc] initWithView:view tabNumber:nextTabNumber++] autorelease];
    [tab setTitle:[view terminalTitle]];
    [tabs insertObject:tab atIndex:activeIndex+1];
    [self selectTabAtIndex:activeIndex+1];
}

- (NSArray *)allTerminalViews {
    NSMutableArray *views = [NSMutableArray array];
    for (LTTerminalTab *tab in tabs) [views addObjectsFromArray:[tab allTerminalViews]];
    return views;
}

- (NSDictionary *)workspaceLayout {
    NSMutableArray *savedTabs = [NSMutableArray array];
    for (LTTerminalTab *tab in tabs) {
        NSArray *views = [tab allTerminalViews];
        NSMutableArray *panes = [NSMutableArray array];
        for (LTTerminalView *view in views) {
            [panes addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [view sessionID] ?: @"", @"id", [view sessionHost] ?: @"", @"host",
                [view workingDirectory] ?: @"", @"cwd", nil]];
        }
        [savedTabs addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            panes, @"panes", ltSplitLayout([tab rootView]), @"tree",
            [NSNumber numberWithUnsignedInteger:[tab tabNumber]], @"tabNumber",
            [NSNumber numberWithUnsignedInteger:[views indexOfObjectIdenticalTo:[tab terminalView]]], @"active", nil]];
    }
    NSDictionary *geom = [window utilityGeometry];
    CGFloat width = [[geom objectForKey:@"width"] doubleValue];
    CGFloat height = [[geom objectForKey:@"height"] doubleValue];
    if (width < LMLayoutCompactMin || height < LMLayoutCompactMin) {
        width = NSWidth([surface bounds]);
        height = NSHeight([surface bounds]);
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:savedTabs, @"tabs",
        [NSNumber numberWithInteger:activeIndex], @"active",
        [NSNumber numberWithDouble:width], @"width",
        [NSNumber numberWithDouble:height], @"height",
        [geom objectForKey:@"maximized"] ?: [NSNumber numberWithBool:NO], @"maximized",
        [NSNumber numberWithDouble:fontSize], @"fontSize", nil];
}

- (void)restoreWorkspaceLayout:(NSDictionary *)layout reconnect:(BOOL)reconnect {
    if ([tabs count]) return;
    CGFloat width = [[layout objectForKey:@"width"] doubleValue];
    CGFloat height = [[layout objectForKey:@"height"] doubleValue];
    if (width >= LMLayoutCompactMin && height >= LMLayoutCompactMin) {
        [window restoreUtilityGeometry:layout];
    }
    CGFloat size = [[layout objectForKey:@"fontSize"] doubleValue];
    if (size >= kMinFontSize && size <= kMaxFontSize) fontSize = size;
    NSMutableIndexSet *usedNumbers = [NSMutableIndexSet indexSet];
    for (NSDictionary *savedTab in [layout objectForKey:@"tabs"]) {
        NSMutableArray *views = [NSMutableArray array];
        for (NSDictionary *pane in [savedTab objectForKey:@"panes"]) {
            NSString *host = [pane objectForKey:@"host"];
            NSString *sid = reconnect ? [pane objectForKey:@"id"] : nil;
            // Missing IDs in a login layout request a fresh local shell.
            NSString *cwd = [host length] ? nil : [pane objectForKey:@"cwd"];
            [views addObject:[self createPane:sid host:([sid length] && [host length] ? host : nil)
                                    directory:[cwd length] ? cwd : nil]];
        }
        if (![views count]) continue;
        NSView *root = ltBuildPaneTree(views, NSMakeRange(0, [views count]), [savedTab objectForKey:@"tree"],
                                       [terminalHost bounds]);
        [terminalHost addSubview:root];
        NSUInteger selected = MIN([[savedTab objectForKey:@"active"] unsignedIntegerValue], [views count] - 1);
        NSUInteger savedNum = reconnect ? [[savedTab objectForKey:@"tabNumber"] unsignedIntegerValue] : 0;
        NSUInteger num = (savedNum > 0 && ![usedNumbers containsIndex:savedNum]) ? savedNum : 0;
        if (!num) {
            while ([usedNumbers containsIndex:nextTabNumber]) nextTabNumber++;
            num = nextTabNumber++;
        } else if (num >= nextTabNumber) {
            nextTabNumber = num + 1;
        }
        [usedNumbers addIndex:num];
        LTTerminalTab *tab = [[[LTTerminalTab alloc] initWithView:[views objectAtIndex:selected]
                                                      tabNumber:num] autorelease];
        [tabs addObject:tab];
    }
    if ([tabs count]) [self selectTabAtIndex:MIN([[layout objectForKey:@"active"] unsignedIntegerValue], [tabs count]-1)];
}

- (void)focusPane:(LTTerminalView *)view {
    LTTerminalTab *tab = [self activeTab];
    if ([tab terminalView] == view || ![[tab allTerminalViews] containsObject:view]) return;
    if (findVisible && ![findBar searchingTabs]) [[tab terminalView] findText:@"" backwards:NO];
    [tab setTerminalView:view];
    [self syncChromeAndTitle];
    ltSyncSplitsInTree([tab rootView], [window isVisible]);
    if (findVisible && ![findBar searchingTabs]) [self performFindWithText:[findBar queryText] backwards:NO];
}

- (BOOL)revealPane:(LTTerminalView *)view {
    for (LTTerminalTab *tab in tabs) {
        if (![[tab allTerminalViews] containsObject:view]) continue;
        if ([self isReviewing]) return NO;
        if (tab != [self activeTab]) [self selectTabAtIndex:[tabs indexOfObjectIdenticalTo:tab]];
        [self focusPane:view];
        if ([window isMiniaturized]) [window deminiaturize:nil];
        [window makeKeyAndOrderFront:nil];
        [window makeFirstResponder:view];
        return YES;
    }
    return NO;
}

- (void)splitActivePaneVertically:(BOOL)vertical {
    LTTerminalView *view = [self activeTerminalView];
    NSRect frame = [view frame];
    if (!view || [self isReviewing] || (vertical ? NSWidth(frame) < LMLayoutCompactMin : NSHeight(frame) < 5*LMSizeRow)) {
        NSBeep();
        return;
    }
    LTTerminalView *fresh = [self createPane:nil host:nil directory:[self localDirectory]];
    LTPaneSplit *split = [[[LTPaneSplit alloc] initWithFrame:frame] autorelease];
    [split setVertical:vertical];
    [[view superview] replaceSubview:view with:split];
    ltInstallPanes(split, view, fresh, 0.5);
    [window makeFirstResponder:fresh];
    ltSyncSplitsInTree([[self activeTab] rootView], [window isVisible]);
}

- (void)splitRight:(id)sender { [self splitActivePaneVertically:YES]; }
- (void)splitBelow:(id)sender { [self splitActivePaneVertically:NO]; }

- (void)nextPane:(id)sender {
    NSArray *panes = [[self activeTab] allTerminalViews];
    if ([panes count] < 2) return;
    NSUInteger index = [panes indexOfObjectIdenticalTo:[self activeTerminalView]];
    LTTerminalView *next = [panes objectAtIndex:(index + 1) % [panes count]];
    [self focusPane:next];
    [window makeFirstResponder:next];
}

- (BOOL)focusPaneInDirection:(unichar)arrow {
    NSArray *panes = [[self activeTab] allTerminalViews];
    if ([panes count] < 2) return NO;
    LTTerminalView *current = [self activeTerminalView];
    if (!current) return NO;

    NSMutableArray *visible = [NSMutableArray array];
    for (LTTerminalView *pane in panes) {
        if (![pane isHiddenOrHasHiddenAncestor]) [visible addObject:pane];
    }
    if ([visible count] < 2) {
        NSUInteger idx = [panes indexOfObjectIdenticalTo:current];
        if (idx == NSNotFound) idx = 0;
        BOOL forward = (arrow == NSRightArrowFunctionKey || arrow == NSDownArrowFunctionKey);
        NSUInteger nextIdx = forward
            ? ((idx + 1) % [panes count])
            : ((idx + [panes count] - 1) % [panes count]);
        LTTerminalView *next = [panes objectAtIndex:nextIdx];
        [self focusPane:next];
        [window makeFirstResponder:next];
        return YES;
    }

    NSRect cur = [surface convertRect:[current bounds] fromView:current];
    BOOL horiz = (arrow == NSLeftArrowFunctionKey || arrow == NSRightArrowFunctionKey);
    LTTerminalView *best = nil;
    BOOL bestOverlaps = NO;
    CGFloat bestPrimary = 1e9;
    CGFloat bestSecondary = 1e9;
    CGFloat bestOrigin = 1e9;

    for (LTTerminalView *candView in visible) {
        if (candView == current) continue;
        NSRect cand = [surface convertRect:[candView bounds] fromView:candView];
        CGFloat primary = 0.0;
        if (arrow == NSLeftArrowFunctionKey) {
            if (NSMidX(cand) >= NSMinX(cur) + 1.0) continue;
            primary = MAX(0.0, NSMinX(cur) - NSMaxX(cand));
        } else if (arrow == NSRightArrowFunctionKey) {
            if (NSMidX(cand) <= NSMaxX(cur) - 1.0) continue;
            primary = MAX(0.0, NSMinX(cand) - NSMaxX(cur));
        } else if (arrow == NSUpArrowFunctionKey) {
            if (NSMidY(cand) >= NSMinY(cur) + 1.0) continue;
            primary = MAX(0.0, NSMinY(cur) - NSMaxY(cand));
        } else if (arrow == NSDownArrowFunctionKey) {
            if (NSMidY(cand) <= NSMaxY(cur) - 1.0) continue;
            primary = MAX(0.0, NSMinY(cand) - NSMaxY(cur));
        } else {
            continue;
        }

        CGFloat overlap = horiz
            ? (MIN(NSMaxY(cur), NSMaxY(cand)) - MAX(NSMinY(cur), NSMinY(cand)))
            : (MIN(NSMaxX(cur), NSMaxX(cand)) - MAX(NSMinX(cur), NSMinX(cand)));
        BOOL overlaps = (overlap > 1.0);
        CGFloat secondary = horiz
            ? fabs(NSMidY(cand) - NSMidY(cur))
            : fabs(NSMidX(cand) - NSMidX(cur));
        CGFloat originTie = horiz ? NSMinY(cand) : NSMinX(cand);

        BOOL better = (!best) ||
            (overlaps && !bestOverlaps) ||
            (overlaps == bestOverlaps && primary < bestPrimary - 0.5) ||
            (overlaps == bestOverlaps && fabs(primary - bestPrimary) <= 0.5 && secondary < bestSecondary - 0.5) ||
            (overlaps == bestOverlaps && fabs(primary - bestPrimary) <= 0.5 &&
             fabs(secondary - bestSecondary) <= 0.5 && originTie < bestOrigin);
        if (better) {
            best = candView;
            bestOverlaps = overlaps;
            bestPrimary = primary;
            bestSecondary = secondary;
            bestOrigin = originTie;
        }
    }

    if (best) {
        [self focusPane:best];
        [window makeFirstResponder:best];
    }
    return YES;
}

- (void)closePane:(id)sender {
    LTTerminalView *view = [self activeTerminalView];
    if (![[view superview] isKindOfClass:[LTPaneSplit class]]) {
        [self closeActiveTab:sender];
    } else if ([view hasExited]) {
        [self forceClosePane:view];
    } else {
        [self presentConfirmationOfKind:4 tabIndex:activeIndex runningCount:1];
    }
}

- (void)forceClosePane:(LTTerminalView *)view {
    NSView *split = [view superview];
    if (![split isKindOfClass:[LTPaneSplit class]]) return;
    // A confirmation panel can remain open while the user switches tabs.
    LTTerminalTab *owner = nil;
    for (LTTerminalTab *tab in tabs) {
        if ([tab terminalView] == view) { owner = tab; break; }
    }
    if (!owner) return;
    NSArray *children = [split subviews];
    NSView *other = [children objectAtIndex:([children objectAtIndex:0] == view ? 1 : 0)];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:view];
    [view stopShell];
    [other retain];
    [other removeFromSuperview];
    [other setHidden:NO];
    [other setFrame:[split frame]];
    [[split superview] replaceSubview:split with:other];
    NSView *next = other;
    while ([next isKindOfClass:[LTPaneSplit class]]) next = [[next subviews] objectAtIndex:0];
    [owner setTerminalView:(LTTerminalView *)next];
    [other release];
    [self selectTabAtIndex:activeIndex];
}

- (void)selectTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    [self finishTabSearch];
    [self displayTabAtIndex:index];
}

- (void)displayTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    if (activeIndex != index && findVisible && ![findBar searchingTabs])
        [[self activeTerminalView] findText:@"" backwards:NO];
    activeIndex = index;
    NSRect hostBounds = [terminalHost bounds];
    for (NSUInteger i = 0; i < [tabs count]; i++) {
        NSView *v = [[tabs objectAtIndex:i] rootView];
        BOOL isActive = ((NSInteger)i == activeIndex);
        [v setFrame:hostBounds];
        [v setHidden:!isActive];
    }
    [self syncChromeAndTitle];

    if (findVisible && ![findBar searchingTabs]) {
        [[self activeTerminalView] findText:@"" backwards:NO];
        [self performFindWithText:[findBar queryText] backwards:NO];
    }
    // Keep keyboard focus in the terminal unless the Find field is actively being edited
    BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
    if (!findFocused) {
        LTTerminalView *activeView = [self activeTerminalView];
        if (activeView) {
            [window makeFirstResponder:activeView];
        }
    }
    ltSyncSplitsInTree([[self activeTab] rootView], NO);
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: select-tab active=%ld title=<%@>",
              (long)activeIndex, [[self activeTab] title]);
    }
}

- (void)selectPreviousTab:(id)sender {
    if ([tabs count] <= 1) return;
    NSInteger next = (activeIndex - 1 + (NSInteger)[tabs count]) % (NSInteger)[tabs count];
    [self selectTabAtIndex:next];
}

- (void)selectNextTab:(id)sender {
    if ([tabs count] <= 1) return;
    NSInteger next = (activeIndex + 1) % (NSInteger)[tabs count];
    [self selectTabAtIndex:next];
}

- (void)restartActiveTab:(id)sender {
    LTTerminalTab *tab = [self activeTab];
    if (![tab hasExited]) return;
    LTTerminalView *oldView = [tab terminalView];
    LTTerminalView *fresh = [oldView startedContainer]
        ? [self createPaneInContainer:[oldView startedContainer] name:[tab title] directory:[self localDirectory]]
        : [self createPane:nil host:nil directory:[self localDirectory]];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:oldView];
    [oldView stopShell];
    [fresh setFrame:[oldView frame]];
    [[oldView superview] replaceSubview:oldView with:fresh];
    [tab setTerminalView:fresh];
    [self selectTabAtIndex:activeIndex];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: restart-tab active=%ld", (long)activeIndex);
    }
}

- (void)closeActiveTab:(id)sender {
    if (activeIndex < 0) return;
    [self requestCloseTabAtIndex:activeIndex];
}

- (void)requestCloseTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    LTTerminalTab *tab = [tabs objectAtIndex:(NSUInteger)index];
    NSUInteger running = 0;
    for (LTTerminalView *view in [tab allTerminalViews]) {
        if (![view hasExited]) running++;
    }
    if (running) [self presentConfirmationOfKind:1 tabIndex:index runningCount:running];
    else [self forceCloseTabAtIndex:index];
}

- (void)forceCloseTabAtIndex:(NSInteger)index {
    if (index < 0 || (NSUInteger)index >= [tabs count]) return;
    LTTerminalTab *tab = [[[tabs objectAtIndex:(NSUInteger)index] retain] autorelease];
    for (LTTerminalView *v in [tab allTerminalViews]) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:v];
        [v stopShell];
    }
    [[tab rootView] removeFromSuperview];
    [tabs removeObjectAtIndex:(NSUInteger)index];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: closed-tab index=%ld remaining=%lu",
              (long)index, (unsigned long)[tabs count]);
    }

    if ([tabs count] == 0) {
        activeIndex = -1;
        closingConfirmed = YES;
        [window close];
        return;
    }

    if (activeIndex >= (NSInteger)[tabs count]) {
        activeIndex = (NSInteger)[tabs count] - 1;
    } else if (index < activeIndex) {
        activeIndex--;
    }
    [self selectTabAtIndex:activeIndex];
}

- (void)stopAllSessions {
    for (LTTerminalView *v in [self allTerminalViews]) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:nil object:v];
        [v stopShell];
    }
}

// ============================================================================
// Terminal Actions (Copy / Paste / Clear Scrollback / Find / Zoom)
// ============================================================================

- (void)copyFromActiveTerminal:(id)sender {
    if ([self isReviewing]) return;
    if (findVisible && [[findBar queryField] currentEditor]) {
        [[[findBar queryField] currentEditor] copy:sender];
        return;
    }
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v copy:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: copy active=%ld", (long)activeIndex);
    }
}

- (void)pasteToActiveTerminal:(id)sender {
    if ([self isReviewing]) return;
    if (findVisible && [[findBar queryField] currentEditor]) {
        [[[findBar queryField] currentEditor] paste:sender];
        return;
    }
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v paste:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: paste active=%ld", (long)activeIndex);
    }
}

- (void)toggleConfirmMultilinePaste:(id)sender {
    (void)sender;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL next = ![defaults boolForKey:LTConfirmMultilinePasteKey];
    [defaults setBool:next forKey:LTConfirmMultilinePasteKey];
    [defaults synchronize];
}

- (void)clearScrollback:(id)sender {
    LTTerminalView *v = [self activeTerminalView];
    if (v) {
        [v clearScrollback:sender];
        if (ltTestLogging()) NSLog(@"LumenTerminal: clear-scrollback active=%ld", (long)activeIndex);
    }
}

- (void)clearActiveFindModeRestoringTab:(BOOL)restoreTab {
    if ([findBar searchingTabs]) {
        [tabStrip setFilter:nil];
        [findBar setTabSearch:NO];
        NSUInteger index = restoreTab ? [tabs indexOfObjectIdenticalTo:beforeTabSearch] : NSNotFound;
        [beforeTabSearch release];
        beforeTabSearch = nil;
        if (index != NSNotFound) [self selectTabAtIndex:(NSInteger)index];
    } else {
        [[self activeTerminalView] findText:@"" backwards:NO];
    }
}

- (void)toggleFindBar:(id)sender {
    if (findVisible && ![findBar searchingTabs]) [self hideFindBar:sender];
    else [self showFindBar:sender];
}

- (void)showFindBar:(id)sender {
    (void)sender;
    if (findVisible && [findBar searchingTabs]) {
        [self clearActiveFindModeRestoringTab:YES];
    }
    findVisible = YES;
    [findBar setTabSearch:NO];
    [self layoutViews];
    [findBar focusQueryField];
    [self performFindWithText:[findBar queryText] backwards:NO];
    if (ltTestLogging()) NSLog(@"LumenTerminal: find-open");
}

- (void)hideFindBar:(id)sender {
    (void)sender;
    if (!findVisible) return;
    findVisible = NO;
    [self clearActiveFindModeRestoringTab:YES];
    [self layoutViews];
    LTTerminalView *v = [self activeTerminalView];
    if (v) [window makeFirstResponder:v];
    if (ltTestLogging()) NSLog(@"LumenTerminal: find-close");
}

- (void)searchTabs:(id)sender {
    (void)sender;
    if (findVisible) {
        if ([findBar searchingTabs]) {
            [findBar focusQueryField];
            return;
        }
        [self clearActiveFindModeRestoringTab:NO];
    }
    [beforeTabSearch release];
    beforeTabSearch = [[self activeTab] retain];
    [findBar setTabSearch:YES];
    findVisible = YES;
    [self layoutViews];
    [findBar focusQueryField];
    [self performFindWithText:@"" backwards:NO];
}
- (void)acceptTabResult {
    if (![[tabStrip visibleTabs] containsObject:[self activeTab]]) return;
    [self finishTabSearch];
}
// Only cancellation restores the tab from before the search. Explicit tab
// commands act on the highlighted result, including moving it to a window.
- (void)finishTabSearch {
    if (![findBar searchingTabs]) return;
    [beforeTabSearch release]; beforeTabSearch = nil;
    [self hideFindBar:nil];
}
- (void)performFindWithText:(NSString *)text backwards:(BOOL)backwards {
    NSRange match;
    if ([findBar searchingTabs]) {
        BOOL step = [tabStrip matchesFilter:text];
        [tabStrip setFilter:text];
        NSArray *results = [tabStrip visibleTabs];
        NSInteger n = [results count], i = [results indexOfObjectIdenticalTo:[self activeTab]];
        if (i == NSNotFound) i = 0;
        else if (step && n) i = (i+n+(backwards ? -1 : 1))%n;
        if (n && [results objectAtIndex:i] != [self activeTab])
            [self displayTabAtIndex:[tabs indexOfObjectIdenticalTo:[results objectAtIndex:i]]];
        match = NSMakeRange(i+1,n);
    } else {
        LTTerminalView *v = [self activeTerminalView];
        [v findText:text backwards:backwards];
        match = [v findPosition];
    }
    [findBar updateStatus:![text length] && ![findBar searchingTabs] ? @"This pane" : !match.length ? @"No matches" :
        [NSString stringWithFormat:@"%lu of %lu",(unsigned long)match.location,(unsigned long)match.length]];
}

- (void)findNext:(id)sender {
    if (!findVisible) {
        [self showFindBar:sender];
        return;
    }
    [self performFindWithText:[findBar queryText] backwards:NO];
}

- (void)findPrevious:(id)sender {
    if (!findVisible) {
        [self showFindBar:sender];
        return;
    }
    [self performFindWithText:[findBar queryText] backwards:YES];
}

- (void)applyFontSize:(CGFloat)newSize {
    if (newSize < kMinFontSize) newSize = kMinFontSize;
    if (newSize > kMaxFontSize) newSize = kMaxFontSize;
    fontSize = newSize;
    for (LTTerminalView *view in [self allTerminalViews]) [view setFontSize:fontSize];
    [self layoutViews];
    if (ltTestLogging()) {
        NSLog(@"LumenTerminal: zoom fontSize=%.1f", (double)fontSize);
    }
}

- (void)zoomIn:(id)sender {
    [self applyFontSize:LMZoomBySteps(fontSize,1)];
}

- (void)zoomOut:(id)sender {
    [self applyFontSize:LMZoomBySteps(fontSize,-1)];
}

- (void)zoomReset:(id)sender {
    [self applyFontSize:LTBaseSize()];
}

// ============================================================================
// Safe Close Confirmation Dialog
// ============================================================================

- (void)dismissConfirmWindow {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(confirmKeep:) object:nil];
    [pendingViews release];
    pendingViews = nil;
    confirmKind = 0;
    pendingCloseTabIndex = -1;
}

- (NSArray *)viewsForCloseKind:(NSInteger)kind tabIndex:(NSInteger)index {
    if (kind == 3) return [delegate allTerminalViews];
    if (kind == 2) return [self allTerminalViews];
    if (index < 0 || (NSUInteger)index >= [tabs count]) return nil;
    LTTerminalTab *tab = [tabs objectAtIndex:(NSUInteger)index];
    if (kind == 1) return [tab allTerminalViews];
    return [NSArray arrayWithObject:[tab terminalView]];
}

static BOOL ltViewsAreResumable(NSArray *views) {
    if (![views count]) return NO;
    for (LTTerminalView *view in views) {
        if ([view hasExited]) continue;
        if (![view sessionID]) return NO;
    }
    return YES;
}

static BOOL ltKeepOnCloseEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"];
}

- (void)presentConfirmationOfKind:(NSInteger)kind tabIndex:(NSInteger)index runningCount:(NSUInteger)count {
    if ([self isReviewing]) return;
    [self dismissConfirmWindow];
    confirmKind = kind;
    pendingCloseTabIndex = index;
    pendingViews = [[self viewsForCloseKind:kind tabIndex:index] copy];
    BOOL resumable = ltViewsAreResumable(pendingViews);
    BOOL remote = NO, local = NO;
    for (LTTerminalView *view in pendingViews) {
        if ([view hasExited]) continue;
        if ([[view sessionHost] length]) remote = YES;
        else local = YES;
    }
    if (resumable && ltKeepOnCloseEnabled()) {
        if (kind == 3) {
            // Wait for applicationShouldTerminate: to return NSTerminateLater.
            [self performSelector:@selector(confirmKeep:) withObject:nil afterDelay:0];
        } else {
            [self finishCloseKeepingSessions:YES];
        }
        return;
    }

    NSString *subject = count == 1 ? @"this session" :
        [NSString stringWithFormat:@"%lu sessions", (unsigned long)count];
    NSString *heading = [NSString stringWithFormat:resumable ? @"Keep %@ running?" : @"End %@?", subject];
    NSString *message = resumable
        ? @"Your work can continue in the background. Open Running Sessions to resume it later. Ending a session stops its running programs."
        : @"A session cannot run in the background. Closing will end the selected sessions and their running programs.";
    if (remote && !local) {
        heading = @"Disconnect from the remote host?";
        message = @"The remote sessions will keep running. Use Running Sessions to reconnect or end them.";
    } else if (remote) {
        message = resumable
            ? @"Remote sessions will stay open. Keep local sessions running too, or end just the local ones."
            : @"Some local sessions cannot run in the background. Closing ends local sessions and disconnects remote ones.";
    }
    if (kind == 1 && [tabs count] > 1) {
        LTTerminalTab *item = [tabs objectAtIndex:index];
        message = [NSString stringWithFormat:@"Tab %lu. %@",(unsigned long)[item tabNumber],message];
    }
    NSString *end = remote ? @"End Local Sessions" : count == 1 ? @"End Session" : @"End Sessions";
    LMReview *review = [LMReview presentIn:window header:LMSizeHeader title:heading explanation:message
        confirm:remote && !local ? @"Disconnect" : end target:self action:@selector(closeReviewed:)];
    if (resumable && local) [review offerSafeDefault:@"Keep Running"];
    // Remote sessions keep running after a disconnect. Ending a session loses it.
    [review setConstructive:remote && !local];
    [review setTextScale:ltScale() touch:NO rightToLeft:
        [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft];
}

- (void)closeReviewed:(LMReview *)review {
    if ([review choseSave] || [review confirmed]) [self finishCloseKeepingSessions:[review choseSave]];
    else [self confirmDialogCancel:nil];
}

- (void)presentQuitConfirmationWithRunningCount:(NSUInteger)count {
    [self presentConfirmationOfKind:3 tabIndex:-1 runningCount:count];
}

- (void)confirmDialogCancel:(id)sender {
    NSInteger kind = confirmKind;
    [self dismissConfirmWindow];
    if (kind == 3) [delegate terminalWindowDidConfirmQuit:NO];
    if (!windowClosing && [window isVisible]) [window makeKeyAndOrderFront:nil];
}

- (void)finishCloseKeepingSessions:(BOOL)keep {
    NSInteger kind = confirmKind;
    NSInteger idx = pendingCloseTabIndex;
    NSArray *views = [self viewsForCloseKind:kind tabIndex:idx];
    // This dialog is nonmodal. Never close a replacement tab or new pane.
    if (!kind || (kind == 4 && idx != activeIndex) || ![views isEqualToArray:pendingViews]) {
        [self confirmDialogCancel:nil];
        return;
    }
    if (keep) {
        if (kind == 3) {
            if ([delegate respondsToSelector:@selector(parkAllWindows)]) {
                [delegate parkAllWindows];
            }
            [delegate detachAllSessions];
        } else {
            if (kind == 2 && [delegate respondsToSelector:@selector(terminalWindowWillPark:)]) {
                [delegate terminalWindowWillPark:self];
            }
            for (LTTerminalView *view in views) [view detachShell];
        }
    }
    [self dismissConfirmWindow];
    if (kind == 1) {
        [self forceCloseTabAtIndex:idx];
    } else if (kind == 2) {
        closingConfirmed = YES;
        [window close];
    } else if (kind == 3) {
        [delegate terminalWindowDidConfirmQuit:YES];
    } else if (kind == 4) {
        [self forceClosePane:[views objectAtIndex:0]];
    }
}

- (void)confirmKeep:(id)sender { [self finishCloseKeepingSessions:YES]; }

// ============================================================================
// NSWindowDelegate
// ============================================================================

- (BOOL)windowShouldClose:(id)sender {
    if ([LMReview cancelActiveIn:window]) return NO;
    if ([self isReviewing]) return NO;
    if (sender != window) return YES;
    if (closingConfirmed) return YES;

    NSUInteger running = [self runningSessionCount];
    if (running == 0) {
        [self stopAllSessions];
        return YES;
    }

    NSArray *views = [self allTerminalViews];
    if (ltViewsAreResumable(views) && ltKeepOnCloseEnabled()) {
        if ([delegate respondsToSelector:@selector(terminalWindowWillPark:)]) {
            [delegate terminalWindowWillPark:self];
        }
        for (LTTerminalView *view in views) [view detachShell];
        return YES;
    }

    [self presentConfirmationOfKind:2 tabIndex:-1 runningCount:running];
    return NO;
}

- (void)noteWindowClosing { windowClosing = YES; }

- (void)windowWillClose:(NSNotification *)note {
    if ([note object] == window) {
        windowClosing = YES;
        NSInteger pendingKind = confirmKind;
        [self dismissConfirmWindow];
        if (pendingKind == 3 && [delegate respondsToSelector:@selector(terminalWindowDidConfirmQuit:)]) {
            [delegate terminalWindowDidConfirmQuit:NO];
        }
        [self stopAllSessions];
        if ([delegate respondsToSelector:@selector(terminalWindowWillClose:)]) {
            [delegate terminalWindowWillClose:self];
        }
    }
}

- (void)windowDidBecomeKey:(NSNotification *)note {
    if ([note object] == window && ![self isReviewing]) {
        BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
        if (!findFocused) {
            LTTerminalView *active = [self activeTerminalView];
            if (active) [window makeFirstResponder:active];
        }
        if ([delegate respondsToSelector:@selector(terminalWindowDidChangeTabs:)]) {
            [delegate terminalWindowDidChangeTabs:self];
        }
        ltSyncSplitsInTree([[self activeTab] rootView], YES);
        [tabStrip refreshWithSeparateRow:stripSeparate windowActive:YES];
        [surface setNeedsDisplay:YES];
    }
}

- (void)windowDidResignKey:(NSNotification *)note {
    if ([note object] == window) {
        ltSyncSplitsInTree([[self activeTab] rootView], YES);
        [tabStrip refreshWithSeparateRow:stripSeparate windowActive:NO];
        [surface setNeedsDisplay:YES];
    }
}

// ============================================================================
// Keyboard Shortcuts (Terminal-safe: plain Ctrl+<letter> passes to shell!)
// ============================================================================

- (unichar)normalizedCharacterForEvent:(NSEvent *)event {
    NSString *ign = [event charactersIgnoringModifiers];
    if ([ign length] > 0) {
        unichar c = [ign characterAtIndex:0];
        if (c == NSTabCharacter || c == NSBackTabCharacter || c == '\r' || c == '\n' || c == 8 || c == 27) {
            return c;
        }
        if (c >= 'A' && c <= 'Z') return (unichar)(c + ('a' - 'A'));
        if (c >= 1 && c <= 26) return (unichar)('a' + c - 1);
        return c;
    }
    NSString *chars = [event characters];
    if ([chars length] > 0) {
        unichar c = [chars characterAtIndex:0];
        if (c == NSTabCharacter || c == NSBackTabCharacter || c == '\r' || c == '\n' || c == 8 || c == 27) {
            return c;
        }
        if (c >= 'A' && c <= 'Z') return (unichar)(c + ('a' - 'A'));
        if (c >= 1 && c <= 26) return (unichar)('a' + c - 1);
        return c;
    }
    return 0;
}

- (BOOL)handleKeyEquivalentEvent:(NSEvent *)event {
    if ([event type] != NSKeyDown || [self isReviewing]) return NO;

    NSUInteger flags = [event modifierFlags];
    BOOL hasCtrl = ((flags & NSCommandKeyMask) != 0) || ((flags & NSControlKeyMask) != 0);
    BOOL hasShift = ((flags & NSShiftKeyMask) != 0);
    BOOL hasAlt = ((flags & NSAlternateKeyMask) != 0);
    unichar ch = [self normalizedCharacterForEvent:event];

    BOOL findFocused = (findVisible && [[findBar queryField] currentEditor] != nil);
    BOOL contextMenuOpen = [[[window firstResponder] className] isEqualToString:@"LTContextMenuView"];
    if (contextMenuOpen && !hasCtrl && !hasAlt && !hasShift) {
        return NO;
    }

    if (!findFocused && !contextMenuOpen && ch == NSInsertFunctionKey && !hasAlt) {
        if (hasShift && !hasCtrl) {
            [self pasteToActiveTerminal:nil];
            return YES;
        }
        if (hasCtrl && !hasShift) {
            [self copyFromActiveTerminal:nil];
            return YES;
        }
    }

    // Escape dismisses Find bar
    if (ch == 27 && !hasCtrl && !hasAlt && findVisible) {
        [self hideFindBar:nil];
        return YES;
    }

    if (findFocused && !hasAlt && !hasCtrl && (ch == '\r' || ch == '\n')) {
        if ([findBar searchingTabs]) [self acceptTabResult];
        else if (hasShift) [self findPrevious:nil];
        else [self findNext:nil];
        return YES;
    }

    // F3 / Shift+F3 find navigation
    if (ch == NSF3FunctionKey && !hasCtrl && !hasAlt) {
        if (hasShift) [self findPrevious:nil];
        else [self findNext:nil];
        return YES;
    }

    // Alt+Arrow spatial split-pane navigation (only when split panes exist,
    // preserving Alt+Arrow for single-pane shells/readline)
    if (hasAlt && !hasCtrl && !hasShift && !findFocused && !contextMenuOpen &&
        (ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey ||
         ch == NSUpArrowFunctionKey || ch == NSDownArrowFunctionKey)) {
        if ([self focusPaneInDirection:ch]) return YES;
    }

    // Alt+1..9 direct tab switch (without Ctrl)
    if (hasAlt && !hasCtrl && ch >= '1' && ch <= '9') {
        NSInteger targetIdx = (NSInteger)(ch - '1');
        if (ch == '9' && [tabs count] > 9) {
            targetIdx = (NSInteger)[tabs count] - 1;
        }
        if (targetIdx >= 0 && (NSUInteger)targetIdx < [tabs count]) {
            [self selectTabAtIndex:targetIdx];
            return YES;
        }
    }

    if (!hasCtrl) return NO;

    // Ctrl+Tab / Ctrl+Shift+Tab
    if (ch == NSTabCharacter || ch == NSBackTabCharacter) {
        if (hasShift || ch == NSBackTabCharacter) [self selectPreviousTab:nil];
        else [self selectNextTab:nil];
        return YES;
    }

    // Ctrl+PageUp / Ctrl+PageDown
    if (ch == NSPageUpFunctionKey) {
        if (hasShift) { [self moveLeft:nil]; return YES; }
        [self selectPreviousTab:nil];
        return YES;
    }
    if (ch == NSPageDownFunctionKey) {
        if (hasShift) { [self moveRight:nil]; return YES; }
        [self selectNextTab:nil];
        return YES;
    }

    // Zoom: Ctrl+= / Ctrl++ / Ctrl+- / Ctrl+0
    if (ch == '=' || ch == '+') {
        [self zoomIn:nil];
        return YES;
    }
    if (ch == '-' && !hasShift) {
        [self zoomOut:nil];
        return YES;
    }
    if (ch == '0' && !hasShift) {
        [self zoomReset:nil];
        return YES;
    }

    // Ctrl+Shift+<letter> terminal app commands (plain Ctrl+<letter> MUST reach the shell!)
    if (hasShift && !hasAlt) {
        switch (ch) {
            case 'd': [self splitRight:nil]; return YES;
            case 'e': [self splitBelow:nil]; return YES;
            case 'p': [self nextPane:nil]; return YES;
            case 'x': [self closePane:nil]; return YES;
            case 'r': [delegate resumeLastSession:nil]; return YES;
            case 'm': [delegate showSessions:nil]; return YES;
            case 's': [delegate saveWorkspace:nil]; return YES;
            case 'o': [delegate openWorkspace:nil]; return YES;
            case 'l': [self searchTabs:nil]; return YES;
            case 't': [self newTab:nil]; return YES;
            case 'w': [self closeActiveTab:nil]; return YES;
            case 'n':
                if ([delegate respondsToSelector:@selector(newWindow:)]) {
                    [delegate newWindow:nil];
                }
                return YES;
            case 'a': [delegate askAssistant:nil]; return YES;
            case 'c': [self copyFromActiveTerminal:nil]; return YES;
            case 'v': [self pasteToActiveTerminal:nil]; return YES;
            case 'f': [self toggleFindBar:nil]; return YES;
            case 'k': [self clearScrollback:nil]; return YES;
            case 'q': [NSApp terminate:nil]; return YES;
            case 'g': [self findPrevious:nil]; return YES;
            default: break;
        }
    }

    // Never let GNUstep's NSMenu steal Control+<key> chords (e.g. Ctrl+C, Ctrl+X,
    // Ctrl+O, Ctrl+W, Ctrl+Shift+Arrow) from the active terminal session.
    if ((flags & NSCommandKeyMask) != 0) {
        if (!findFocused && !contextMenuOpen) {
            LTTerminalView *active = [self activeTerminalView];
            if (active) {
                [active keyDown:event];
                return YES;
            }
        }
    }

    return NO;
}

@end

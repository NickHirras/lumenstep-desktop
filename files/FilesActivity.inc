// SPDX-License-Identifier: GPL-2.0-or-later
// One serial mutation queue for all views. Completed items are immutable.
// An inverse is built from the outcome, never from today's selection.
#import "../kit/LumenProgress.inc"
@class FilesDemo;
static NSMutableArray *undoBatches, *redoBatches;
static NSMutableArray *clipboardPaths;
static NSDictionary *clipboardRevisions;
static BOOL clipboardIsCut;
static NSInteger clipboardChangeCount = -1;
static NSArray *activeDragPaths;
static NSDictionary *dragRevisions;

#define FilesActivityDidUpdateNotification @"FilesActivityDidUpdateNotification"

@interface FilesActivitySurface : NSView
@end

@implementation FilesActivitySurface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);
    CGFloat h = NSHeight([self bounds]), w = NSWidth([self bounds]);
    if (h > 64) {
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, h - 56, w, LMStrokeRule));
    }
}
@end

@interface FilesActivity : NSObject {
@public
    NSArray *batch;
    NSMutableArray *pending;
    FilesTransfer *running;
    LMActivity *registration;
    FilesDemo *owner;
    NSString *origin, *summary;
    NSInteger historyDirection;
    BOOL stopping, awaitingChoice;
    NSWindow *panel;
    FilesActivitySurface *surface;
    LMScrollView *scroll;
    NSTextView *log;
    LMBarButton *retry, *stop;
    LMProgress *progress;
    NSTextField *heading, *counts;
    NSMutableArray *recent;
    NSMutableArray *inverses;
    NSMutableArray *created;
    NSString *reviewedStamp, *alternative;
}
+ (FilesActivity *)shared;
- (void)show:(id)sender;
- (void)update;
- (void)refreshAppearance;
- (BOOL)canRetry;
@end

@implementation FilesActivity
+ (FilesActivity *)shared
{
    static FilesActivity *shared;
    if (!shared) {
        shared = [self new];
        shared->recent = [NSMutableArray new];
        undoBatches = [NSMutableArray new];
        redoBatches = [NSMutableArray new];
        clipboardPaths = [NSMutableArray new];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:shared selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
        [nc addObserver:shared selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
        [nc addObserver:shared selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    }
    return shared;
}
- (BOOL)canRetry
{
    if (registration) return NO;
    for (FilesTransfer *item in batch) if ([item canRetry]) return YES;
    return NO;
}
- (void)layoutPanel
{
    if (!surface) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL rtl = LMViewIsRTL(surface);
    CGFloat top = LMSpace3;
    CGFloat inset = LMSpace4;
    CGFloat innerW = MAX(120, w - 2 * inset);

    [heading setFrame:LMLogicalRect(b, NSMakeRect(inset, top, innerW, LMTypeHeadingHeight + 2), rtl)];
    [counts setFrame:LMLogicalRect(b, NSMakeRect(inset, top + 28, innerW, 2 * LMTypeLabelHeight), rtl)];
    [progress setFrame:LMLogicalRect(b, NSMakeRect(inset, top + 70, innerW, LMSizeProgressHeight), rtl)];

    CGFloat scrollTop = top + 90;
    CGFloat footerTop = h - 56;
    CGFloat scrollH = MAX(72, footerTop - LMSpace3 - scrollTop);
    [scroll setFrame:LMLogicalRect(b, NSMakeRect(inset, scrollTop, innerW, scrollH), rtl)];
    NSSize clipSize = [[scroll contentView] bounds].size;
    if (NSWidth([log frame]) != clipSize.width) {
        [log setFrameSize:NSMakeSize(clipSize.width, MAX(clipSize.height, NSHeight([log frame])))];
    }

    CGFloat btnY = h - 44;
    BOOL showRetry = !registration && [self canRetry];
    BOOL showStop = registration != nil;
    CGFloat rx = w - inset - 140;
    [retry setFrame:LMLogicalRect(b, NSMakeRect(rx, btnY, 140, LMSizeTarget), rtl)];
    CGFloat sx = showRetry ? (rx - LMSpace2 - 112) : (w - inset - 112);
    [stop setFrame:LMLogicalRect(b, NSMakeRect(sx, btnY, 112, LMSizeTarget), rtl)];
    [retry setHidden:!showRetry];
    [stop setHidden:!showStop];
}
- (void)refreshAppearance
{
    if (!surface) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(surface);
    [heading setTextColor:LMRawColor(p.ink)];
    [heading setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [counts setTextColor:LMRawColor(p.mutedStrong)];
    [counts setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:LMRawColor(p.canvas)];
    [[scroll contentView] setBackgroundColor:LMRawColor(p.canvas)];
    [log setDrawsBackground:YES];
    [log setBackgroundColor:LMRawColor(p.canvas)];
    [log setTextColor:LMRawColor(p.ink)];
    [log setInsertionPointColor:LMRawColor(p.ink)];
    NSTextStorage *ts = [log textStorage];
    if (ts && [ts length] > 0) {
        [ts addAttribute:NSForegroundColorAttributeName value:LMRawColor(p.ink) range:NSMakeRange(0, [ts length])];
    }
    [retry configure:@"Retry Failed" label:@"Retry Failed" selected:NO palette:p];
    [stop configure:@"Cancel" label:@"Cancel" selected:NO palette:p];
    [self layoutPanel];
    [progress setNeedsDisplay:YES];
    [log setNeedsDisplay:YES];
    [scroll setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
}
- (void)appearanceChanged:(NSNotification *)note
{
    (void)note;
    LMAppearanceRefresh();
    [self refreshAppearance];
}
- (void)panelDidResize:(NSNotification *)note
{
    if ([note object] == panel) {
        [self layoutPanel];
        [surface setNeedsDisplay:YES];
    }
}
- (void)update
{
    NSUInteger done = 0, failed = 0, skipped = 0, unknown = 0;
    // The worker owns the running item's mutable fields. Read them only
    // once its completion has been delivered to the main thread.
    NSMutableString *attention = log ? [NSMutableString string] : nil;
    NSMutableString *active = log ? [NSMutableString string] : nil;
    NSMutableString *finished = log ? [NSMutableString string] : nil;
    for (FilesTransfer *item in batch) {
        NSString *state = @"Pending";
        NSMutableString *group = active;
        if (item == running) state = stopping ? @"Canceling" : awaitingChoice ? @"Waiting for a decision" : @"Working";
        else if (item->complete) { done++; state = @"Completed"; group = finished; }
        else if (item->uncertain) { unknown++; state = @"Unknown"; group = attention; }
        else if (item->skipped) { skipped++; state = @"Skipped"; group = finished; }
        else if (item->reason) { failed++; state = @"Failed"; group = attention; }
        if (!log) continue;
        [group appendFormat:@"%@   ·   %@\n", state, [item displayLabel]];
        if (item != running && item->reason) [group appendFormat:@"%@\n",item->reason];
        [group appendString:item->source];
        if (item != running && item->target) [group appendFormat:@"  →  %@",item->target];
        [group appendString:@"\n\n"];
    }
    NSUInteger left = [batch count] - done - failed - skipped - unknown;
    NSString *totals = [NSString stringWithFormat:@"%lu complete, %lu failed, %lu skipped, %lu pending",
        (unsigned long)done,(unsigned long)failed,(unsigned long)skipped,(unsigned long)left];
    if (unknown) totals = [totals stringByAppendingFormat:@", %lu unknown",(unsigned long)unknown];
    [summary release];
    summary = [[NSString alloc] initWithFormat:@"%@   ·   %@",origin ?: @"Files",totals];
    [[NSNotificationCenter defaultCenter] postNotificationName:FilesActivityDidUpdateNotification object:self];
    if (!log) return;
    LMPalette p = LMPaletteCurrent();
    [retry setEnabled:[self canRetry]];
    [stop setEnabled:registration && !stopping];
    [retry configure:@"Retry Failed" label:@"Retry Failed" selected:NO palette:p];
    [stop configure:@"Cancel" label:stopping ? @"Canceling…" : @"Cancel" selected:NO palette:p];
    NSString *title = !batch ? @"No file activity yet" : registration ? (stopping ? @"Canceling transfer…" : awaitingChoice ? @"Waiting for a decision" : origin) :
        (failed || unknown) ? @"Needs attention" : skipped ? @"Finished with skipped items" : @"Completed";
    [heading setStringValue:title];
    [counts setStringValue:!batch ? @"File transfers and their results will appear here." : summary];
    // The batch measures successful items. No byte estimate is available for
    // the running transfer, and a skip or failure earns no completed units.
    [progress setWavy:YES];
    NSUInteger progTotal = [batch count] * 1000;
    NSUInteger progDone = done * 1000;
    if (running && running->subTotal > 0) {
        double frac = (double)running->subCompleted / (double)running->subTotal;
        if (frac < 0.0) frac = 0.0;
        if (frac > 0.99) frac = 0.99;
        progDone += (NSUInteger)llround(frac * 1000.0);
    }
    [progress setCompleted:progDone total:progTotal label:origin ?: @"File transfer"];
    if (registration && left) {
        BOOL activelyWorking = (running != nil) && !stopping && !awaitingChoice;
        if (![panel isVisible] && done == 0 && activelyWorking) {
            [progress setWorkingDelayed:YES];
        } else {
            [progress setActive:YES];
            [progress setWorking:activelyWorking];
        }
    } else {
        [progress setWorkingDelayed:NO];
    }
    [attention appendString:active];
    [attention appendString:finished];
    if ([recent count]) [attention appendFormat:@"Earlier\n%@",[recent componentsJoinedByString:@"\n"]];
    [log setString:attention];
    [log setTextColor:LMRawColor(p.ink)];
    [self layoutPanel];
    [surface setNeedsDisplay:YES];
}
- (LMBarButton *)barButton:(NSString *)title icon:(NSInteger)icon primary:(BOOL)isPrimary action:(SEL)action
{
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 128, LMSizeTarget)] autorelease];
    [button setIcon:icon];
    [button setPrimary:isPrimary];
    [button setOutlined:!isPrimary];
    [button setTarget:self];
    [button setAction:action];
    [button configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [surface addSubview:button];
    return button;
}
- (void)retry:(id)sender
{
    if (registration || !owner) return;
    [[(NSView *)owner window] makeKeyAndOrderFront:self];
    [NSApp sendAction:@selector(retryFailed:) to:owner from:self];
}
- (void)stop:(id)sender { [registration stop:self]; }
- (void)show:(id)sender
{
    if (!panel) {
        panel = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 630, 392)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [panel setReleasedWhenClosed:NO];
        [panel setContentMinSize:NSMakeSize(320, 310)];
        [panel setTitle:@"File Activity"];
        surface = [[[FilesActivitySurface alloc] initWithFrame:[[panel contentView] bounds]] autorelease];
        [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [panel setContentView:surface];

        heading = LMFormLabel(surface, @"");
        [heading setFont:LMFont(LMTypeHeadingSize, YES)];
        counts = LMFormLabel(surface, @"");
        [counts setFont:LMFont(LMTypeLabelSize, NO)];

        progress = [[[LMProgress alloc] initWithFrame:NSMakeRect(16, 88, 598, LMSizeProgressHeight)] autorelease];
        [progress setWavy:YES];
        [surface addSubview:progress];

        scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(16, 110, 598, 224)] autorelease];
        [scroll setHasVerticalScroller:YES];
        [scroll setBorderType:NSLineBorder];
        log = [[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
        [log setEditable:NO];
        [log setSelectable:YES];
        [log setFont:LMFont(LMTypeLabelSize, NO)];
        [log setAutoresizingMask:NSViewWidthSizable];
        [log setTextContainerInset:NSMakeSize(LMSpace3, LMSpace3)];
        [scroll setDocumentView:log];
        [surface addSubview:scroll];

        stop = [self barButton:@"Cancel" icon:LMIconStop primary:NO action:@selector(stop:)];
        retry = [self barButton:@"Retry Failed" icon:LMIconRefresh primary:YES action:@selector(retry:)];

        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(panelDidResize:)
            name:NSWindowDidResizeNotification object:panel];
        [self refreshAppearance];
        [panel center];
    }
    [self update];
    [self refreshAppearance];
    [[LMLifetime shared] openWindow:panel];
    [panel makeKeyAndOrderFront:self];
}
@end

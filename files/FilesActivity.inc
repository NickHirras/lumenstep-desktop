// SPDX-License-Identifier: GPL-2.0-or-later
// One serial mutation queue for all views. Completed items are immutable.
// An inverse is built from the outcome, never from today's selection.
@class FilesDemo;
static NSMutableArray *undoBatches, *redoBatches;
static NSMutableArray *clipboardPaths;
static NSDictionary *clipboardRevisions;
static BOOL clipboardIsCut;
static NSInteger clipboardChangeCount = -1;
static NSArray *activeDragPaths;
static NSDictionary *dragRevisions;

@interface FilesActivity : NSObject {
@public
    NSArray *batch;
    NSMutableArray *pending;
    FilesTransfer *running;
    LMActivity *registration;
    FilesDemo *owner;
    NSString *origin, *summary;
    NSInteger historyDirection;
    BOOL stopping;
    NSWindow *panel;
    NSTextView *log;
    NSButton *retry, *stop;
    NSProgressIndicator *progress;
    NSTextField *heading;
    NSMutableArray *recent;
    NSMutableArray *inverses;
    NSMutableArray *created;
    NSString *reviewedStamp, *alternative;
}
+ (FilesActivity *)shared;
- (void)show:(id)sender;
- (void)update;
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
    }
    return shared;
}
- (BOOL)canRetry
{
    if (registration) return NO;
    for (FilesTransfer *item in batch) if ([item canRetry]) return YES;
    return NO;
}
- (void)update
{
    NSUInteger done = 0, failed = 0, skipped = 0;
    NSMutableString *details = [NSMutableString string];
    for (FilesTransfer *item in batch) {
        NSString *state = @"Pending";
        if (item == running) state = stopping ? @"Canceling" : @"Working";
        else if (item->complete) { done++; state = @"Completed"; }
        else if (item->skipped) { skipped++; state = @"Skipped"; }
        else if (item->reason) {
            failed++; state = @"Failed";
        }
        [details appendFormat:@"%@    %@\n",state,item->source];
        if (item != running) {
            if (item->target) [details appendFormat:@"    → %@\n",item->target];
            if (item->reason) [details appendFormat:@"    %@\n",item->reason];
        }
    }
    [summary release];
    summary = [[NSString alloc] initWithFormat:@"%@   ·   %lu complete, %lu failed, %lu skipped, %lu pending",
        origin ?: @"Files", (unsigned long)done,(unsigned long)failed,(unsigned long)skipped,
        (unsigned long)([batch count] - done - failed - skipped)];
    [retry setEnabled:[self canRetry]];
    [stop setEnabled:registration && !stopping];
    [heading setStringValue:summary];
    [progress setMaxValue:MAX(1,[batch count])];
    [progress setDoubleValue:done+failed+skipped];
    [progress setToolTip:summary];
    [log setString:[NSString stringWithFormat:@"%@\n%@",details,[recent componentsJoinedByString:@"\n"]]];
}
- (NSButton *)button:(NSString *)title x:(CGFloat)x action:(SEL)action
{
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(x,16,136,LMSizeTarget)] autorelease];
    [button setTitle:title]; [button setTarget:self]; [button setAction:action];
    [button setAutoresizingMask:NSViewMinXMargin|NSViewMaxYMargin];
    [[panel contentView] addSubview:button];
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
        panel = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,630,392)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [panel setReleasedWhenClosed:NO];
        [panel setContentMinSize:NSMakeSize(320,310)];
        [panel setTitle:@"File Activity"];
        NSView *root = [panel contentView];
        heading = [[[NSTextField alloc] initWithFrame:NSMakeRect(16,332,598,42)] autorelease];
        [heading setEditable:NO]; [heading setSelectable:NO]; [heading setFocusRingType:NSFocusRingTypeNone]; [heading setBordered:NO]; [heading setDrawsBackground:NO];
        [heading setFont:LMFont(14,YES)];
        [heading setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
        [root addSubview:heading];
        progress = [[[NSProgressIndicator alloc] initWithFrame:NSMakeRect(16,316,598,12)] autorelease];
        [progress setIndeterminate:NO];
        [progress setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
        [root addSubview:progress];
        NSScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(16,62,598,242)] autorelease];
        [scroll setHasVerticalScroller:YES];
        [scroll setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        log = [[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
        [log setEditable:NO]; [log setSelectable:YES]; [log setFont:LMFont(13,NO)];
        [log setAutoresizingMask:NSViewWidthSizable];
        [log setTextContainerInset:NSMakeSize(8,8)];
        [scroll setDocumentView:log]; [root addSubview:scroll];
        retry = [self button:@"Retry Failed" x:478 action:@selector(retry:)];
        stop = [self button:@"Cancel" x:334 action:@selector(stop:)];
        [panel center];
    }
    [self update];
    [[LMLifetime shared] openWindow:panel];
    [panel makeKeyAndOrderFront:self];
}
@end

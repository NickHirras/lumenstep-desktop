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
    NSTextView *log;
    NSButton *retry, *stop;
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
        [group appendFormat:@"%@   ·   %@\n", state, [item->source lastPathComponent]];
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
    if (!log) return;
    [retry setEnabled:[self canRetry]];
    [stop setEnabled:registration && !stopping];
    [stop setHidden:!registration];
    [retry setHidden:registration || ![self canRetry]];
    NSString *title = !batch ? @"No file activity yet" : registration ? origin :
        (failed || unknown) ? @"Needs attention" : skipped ? @"Finished with skipped items" : @"Completed";
    [heading setStringValue:title];
    [counts setStringValue:!batch ? @"File transfers and their results will appear here." : summary];
    // The batch measures successful items. No byte estimate is available for
    // the running transfer, and a skip or failure earns no completed units.
    [progress setCompleted:done total:[batch count] label:origin ?: @"File transfer"];
    [progress setWorking:running && !stopping && !awaitingChoice];
    [progress setActive:registration && left];
    [attention appendString:active];
    [attention appendString:finished];
    if ([recent count]) [attention appendFormat:@"Earlier\n%@",[recent componentsJoinedByString:@"\n"]];
    [log setString:attention];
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
        heading = LMFormLabel(root, @"");
        [heading setFrame:NSMakeRect(16,350,598,LMTypeHeadingHeight)];
        [heading setFont:LMFont(LMTypeHeadingSize,YES)];
        [heading setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
        counts = LMFormLabel(root, @"");
        [counts setFrame:NSMakeRect(16,306,598,2*LMTypeLabelHeight)];
        [counts setFont:LMFont(LMTypeLabelSize,NO)];
        [counts setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
        progress = [[[LMProgress alloc] initWithFrame:NSMakeRect(16,292,598,LMSizeProgressHeight)] autorelease];
        [progress setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
        [root addSubview:progress];
        NSScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(16,62,598,224)] autorelease];
        [scroll setHasVerticalScroller:YES];
        [scroll setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        log = [[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
        [log setEditable:NO]; [log setSelectable:YES]; [log setFont:LMFont(LMTypeLabelSize,NO)];
        [log setAutoresizingMask:NSViewWidthSizable];
        [log setTextContainerInset:NSMakeSize(LMSpace3,LMSpace3)];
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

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

// What a name conflict review answered, and which kind of review asked.
typedef enum { FilesChoiceNone, FilesChoiceKeepBoth, FilesChoiceSkip } FilesChoice;
typedef enum {
    FilesDecisionNone,
    FilesDecisionBatch,     // several known conflicts, before any work
    FilesDecisionStep,      // one known conflict, before any work
    FilesDecisionRunning    // a conflict the worker met
} FilesDecision;
typedef enum {
    FilesItemDecision, FilesItemFailed, FilesItemUnknown, FilesItemWorking,
    FilesItemCanceling, FilesItemWaiting, FilesItemDone, FilesItemSkipped
} FilesItemState;

@class FilesActivity;

@interface NSObject (FilesDecisionHost)
- (void)moveDecisionTo:(NSWindow *)window;
@end

// A sheet in this window hears its keys first, as in any window that hosts one.
@interface FilesActivityPanel : NSWindow
@end
@implementation FilesActivityPanel
- (void)sendEvent:(NSEvent *)event
{
    if ([event type] == NSKeyDown && [[LMReview activeIn:self] performKeyEquivalent:event]) return;
    [super sendEvent:event];
}
@end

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

// One line of the Activity list: an item, a group that opens, or an earlier job.
@interface FilesActivityRow : NSObject {
@public
    NSString *key, *title;
    FilesTransfer *item;
    BOOL group, open;
}
@end
@implementation FilesActivityRow
- (NSString *)key { return key; }
- (void)dealloc { [key release]; [title release]; [item release]; [super dealloc]; }
@end

@interface FilesActivityList : LMRowList {
@public
    FilesActivity *job;
    NSArray *rows;
    NSString *selectedKey;
    CGFloat *tops;
}
- (void)setRows:(NSArray *)next;
- (CGFloat)contentHeight;
@end

@interface FilesActivity : NSObject {
@public
    NSArray *batch;
    NSMutableArray *pending;
    FilesTransfer *running;
    LMActivity *registration;
    FilesDemo *owner;
    NSString *origin, *summary;     // as a person would say it
    NSString *tally;                // the counts, for the log
    NSInteger historyDirection;
    BOOL stopping, awaitingChoice;
    // Before the first item runs, a reader thread asks which names are taken.
    BOOL looking;
    LMDiskAsk *look;
    // The open review: its kind, what each button means, the known conflicts
    // and the answers given so far when they are reviewed one at a time.
    FilesDecision decision;
    FilesChoice sheetSafe, sheetVerb, standingChoice;
    NSMutableArray *conflicts, *answers;
    // The window that holds the question: the one the user was in, or this
    // list once they ask for the question here.
    NSWindow *decisionWindow;
    BOOL relocating;
    NSWindow *panel;
    FilesActivitySurface *surface;
    LMScrollView *scroll;
    FilesActivityList *list;
    NSMutableSet *openGroups;
    LMBarButton *retry, *stop, *review;
    LMProgress *progress;
    NSTextField *heading, *counts;
    NSMutableArray *recent;
    NSMutableArray *inverses;
    NSMutableArray *created;
}
+ (FilesActivity *)shared;
- (void)show:(id)sender;
- (void)update;
- (void)refreshAppearance;
- (BOOL)canRetry;
- (FilesItemState)stateOf:(FilesTransfer *)item;
- (void)toggleGroup:(NSString *)key;
- (void)reviewDecision:(id)sender;
@end

@interface FilesActivityList (Rows)
- (NSString *)detailFor:(FilesTransfer *)item;
@end

@implementation FilesActivityList
- (void)dealloc { [rows release]; [selectedKey release]; free(tops); [super dealloc]; }
- (NSString *)accessibilityLabel { return @"File activity"; }
// A failure says all of what happened and what to do, on as many lines as that
// takes. In a long list of failures the selected one does.
- (CGFloat)reasonHeight:(NSUInteger)i
{
    FilesActivityRow *row = [rows objectAtIndex:i];
    FilesItemState state = [job stateOf:row->item];
    if ((state != FilesItemFailed && state != FilesItemUnknown) || (i >= 50 && ![row->key isEqual:selectedKey])) return LMTypeLabelHeight;
    return MAX(LMTypeLabelHeight, LMTextHeight([self detailFor:row->item], LMFont(LMTypeLabelSize, NO), NSWidth([self bounds]) - 2 * LMSpace4));
}
- (CGFloat)heightOf:(NSUInteger)i
{
    FilesActivityRow *row = [rows objectAtIndex:i];
    if (!row->item) return LMSizeRow;
    CGFloat h = 2 * LMSpace2 + LMTypeBodyHeight + [self reasonHeight:i];
    // The selected item also names both ends in full.
    if ([row->key isEqual:selectedKey])
        h += LMSpace1 + ([row->item->target length] ? 2 : 1) * LMTypeLabelHeight;
    return h;
}
- (void)measure
{
    free(tops);
    tops = calloc([rows count] + 1, sizeof(CGFloat));
    for (NSUInteger i = 0; i < [rows count]; i++)
        tops[i + 1] = tops[i] + [self heightOf:i];
}
- (CGFloat)contentHeight { return tops ? tops[[rows count]] + LMSpace1 : 0; }
- (void)fit
{
    NSSize clip = [[self superview] bounds].size;
    [self setFrameSize:NSMakeSize(clip.width, NSHeight([self frame]))];
    [self measure];
    [self setFrameSize:NSMakeSize(clip.width, MAX(clip.height, [self contentHeight]))];
}
- (void)setRows:(NSArray *)next
{
    [rows autorelease]; rows = [next copy];
    NSArray *keys = [rows valueForKey:@"key"];
    if (selectedKey && ![keys containsObject:selectedKey]) { [selectedKey release]; selectedKey = nil; }
    [self fit];
    [self publishRows:keys selected:selectedKey];
}
- (NSRect)rectForRow:(NSUInteger)i
{
    if (i >= [rows count]) return NSZeroRect;
    return NSMakeRect(0, LMSpace1 + tops[i], NSWidth([self bounds]), tops[i + 1] - tops[i]);
}
- (BOOL)selectRow:(NSUInteger)i
{
    if (i >= [rows count]) return NO;
    FilesActivityRow *row = [rows objectAtIndex:i];
    [selectedKey autorelease]; selectedKey = [row->key copy];
    [self fit];
    [self publishRows:[rows valueForKey:@"key"] selected:selectedKey];
    [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
// A group opens or closes. An item waiting for an answer goes to its question.
- (BOOL)activateRow:(NSUInteger)i
{
    if (![self selectRow:i]) return NO;
    FilesActivityRow *row = [rows objectAtIndex:i];
    if (row->group) [job toggleGroup:row->key];
    else if (row->item && [job stateOf:row->item] == FilesItemDecision) [job reviewDecision:self];
    return YES;
}
- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    [[self window] makeFirstResponder:self];
    for (NSUInteger i = 0; i < [rows count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        FilesActivityRow *row = [rows objectAtIndex:i];
        if (row->group || [event clickCount] == 2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
- (NSString *)stateLabel:(FilesTransfer *)item color:(unsigned *)hex
{
    LMPalette p = LMPaletteCurrent();
    *hex = p.mutedStrong;
    switch ([job stateOf:item]) {
        case FilesItemDecision: *hex = p.warning; return @"Needs a decision";
        case FilesItemFailed: *hex = p.critical; return @"Failed";
        case FilesItemUnknown: *hex = p.critical; return @"Unknown";
        case FilesItemWorking: *hex = p.accentText; return @"Working";
        case FilesItemCanceling: return @"Canceling";
        case FilesItemWaiting: return @"Waiting";
        case FilesItemDone: return @"Done";
        case FilesItemSkipped: return @"Skipped";
    }
    return @"";
}
- (NSString *)detailFor:(FilesTransfer *)item
{
    switch ([job stateOf:item]) {
        case FilesItemDecision: return @"That name is already in use";
        case FilesItemFailed: case FilesItemUnknown: return item->reason ?: @"Check both locations.";
        case FilesItemWorking: case FilesItemCanceling: {
            NSString *measure = [item measure];
            return measure ? [NSString stringWithFormat:@"%@   ·   %@",[item phrase:1],measure] : [item phrase:1];
        }
        case FilesItemWaiting: return [item phrase:0];
        case FilesItemDone: return [item phrase:2];
        case FilesItemSkipped: return item->reason ?: @"Canceled";
    }
    return @"";
}
- (NSString *)findTitleForRow:(NSUInteger)i
{
    FilesActivityRow *row = i < [rows count] ? [rows objectAtIndex:i] : nil;
    return row && row->item && !row->group ? [row->item displayLabel] : row ? row->title : nil;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i
{
    if (i >= [rows count]) return nil;
    FilesActivityRow *row = [rows objectAtIndex:i];
    if (row->group) return [NSString stringWithFormat:@"%@, %@",row->title,row->open ? @"expanded" : @"collapsed"];
    if (!row->item) return row->title;
    unsigned hex;
    NSString *label = [NSString stringWithFormat:@"%@, %@, %@",[row->item displayLabel],
        [self stateLabel:row->item color:&hex],[self detailFor:row->item]];
    if (![row->key isEqual:selectedKey]) return label;
    label = [label stringByAppendingFormat:@", from %@",row->item->source];
    return [row->item->target length] ? [label stringByAppendingFormat:@", to %@",row->item->target] : label;
}
- (void)drawRect:(NSRect)dirty
{
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    NSRect bounds = [self bounds];
    NSFont *body = LMFont(LMTypeBodySize, NO), *label = LMFont(LMTypeLabelSize, NO);
    for (NSUInteger i = 0; i < [rows count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(r, dirty)) continue;
        FilesActivityRow *row = [rows objectAtIndex:i];
        [self drawSelectionForRow:i inRect:NSInsetRect(r, LMSpace1, 1)];
        CGFloat x = LMSpace4, w = NSWidth(r) - 2 * LMSpace4;
        if (!row->item) {
            CGFloat textX = x;
            if (row->group) {
                LMDrawIcon(row->open ? LMIconChevronDown : LMIconChevron,
                    LMLogicalRect(bounds, NSMakeRect(x - 2, NSMinY(r) + (LMSizeRow - 16) / 2, 16, 16), rtl),
                    LMRawColor(p.mutedStrong), rtl);
                textX += 16 + LMSpace2;
            }
            LMDrawLabel(row->title, LMLogicalRect(bounds, NSMakeRect(textX, NSMinY(r) + (LMSizeRow - LMTypeLabelHeight) / 2,
                w - (textX - x), LMTypeLabelHeight), rtl), label, LMRawColor(p.mutedStrong));
            continue;
        }
        unsigned hex;
        NSString *state = [self stateLabel:row->item color:&hex];
        NSDictionary *stateAttrs = [NSDictionary dictionaryWithObject:label forKey:NSFontAttributeName];
        CGFloat stateW = MIN(w / 2, ceil([state sizeWithAttributes:stateAttrs].width) + 2);
        CGFloat y = NSMinY(r) + LMSpace2;
        LMDrawLabel(state, LMLogicalRect(bounds, NSMakeRect(x + w - stateW, y + 2, stateW, LMTypeLabelHeight), rtl),
            label, LMRawColor(hex));
        LMDrawLabel([row->item displayLabel], LMLogicalRect(bounds, NSMakeRect(x, y, w - stateW - LMSpace3, LMTypeBodyHeight), rtl),
            body, LMRawColor(p.ink));
        y += LMTypeBodyHeight;
        CGFloat reason = [self reasonHeight:i];
        NSRect detail = LMLogicalRect(bounds, NSMakeRect(x, y, w, reason), rtl);
        if (reason > LMTypeLabelHeight)
            [[self detailFor:row->item] drawWithRect:detail options:NSStringDrawingUsesLineFragmentOrigin
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:label,NSFontAttributeName,
                    LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,nil]];
        else LMDrawLabel([self detailFor:row->item], detail, label, LMRawColor(p.mutedStrong));
        if (![row->key isEqual:selectedKey]) continue;
        y += reason + LMSpace1;
        LMDrawLabel([@"From  " stringByAppendingString:row->item->source],
            LMLogicalRect(bounds, NSMakeRect(x, y, w, LMTypeLabelHeight), rtl), label, LMRawColor(p.mutedStrong));
        if ([row->item->target length])
            LMDrawLabel([@"To  " stringByAppendingString:row->item->target],
                LMLogicalRect(bounds, NSMakeRect(x, y + LMTypeLabelHeight, w, LMTypeLabelHeight), rtl),
                label, LMRawColor(p.mutedStrong));
    }
}
@end

@implementation FilesActivity
+ (FilesActivity *)shared
{
    static FilesActivity *shared;
    if (!shared) {
        shared = [self new];
        shared->recent = [NSMutableArray new];
        shared->conflicts = [NSMutableArray new];
        shared->answers = [NSMutableArray new];
        shared->openGroups = [NSMutableSet new];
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
- (FilesItemState)stateOf:(FilesTransfer *)item
{
    if (awaitingChoice && (item == running || [conflicts indexOfObjectIdenticalTo:item] != NSNotFound))
        return FilesItemDecision;
    if (item == running) return stopping ? FilesItemCanceling : FilesItemWorking;
    if (item->complete) return FilesItemDone;
    if (item->uncertain) return FilesItemUnknown;
    if (item->skipped) return FilesItemSkipped;
    if (item->reason) return FilesItemFailed;
    return FilesItemWaiting;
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
    [list fit];

    // One primary action at the trailing edge: answer the question while the
    // job waits, retry once it has ended with failures.
    CGFloat btnY = h - 44;
    BOOL showReview = registration && awaitingChoice && !stopping && decisionWindow != panel;
    BOOL showRetry = !registration && [self canRetry];
    BOOL showStop = registration != nil;
    CGFloat rx = w - inset - 140;
    [retry setFrame:LMLogicalRect(b, NSMakeRect(rx, btnY, 140, LMSizeTarget), rtl)];
    [review setFrame:[retry frame]];
    CGFloat sx = (showRetry || showReview) ? (rx - LMSpace2 - 112) : (w - inset - 112);
    [stop setFrame:LMLogicalRect(b, NSMakeRect(sx, btnY, 112, LMSizeTarget), rtl)];
    [retry setHidden:!showRetry];
    [review setHidden:!showReview];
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
    [retry configure:@"Retry Failed" label:@"Retry Failed" selected:NO palette:p];
    [review configure:@"Answer the name conflict here" label:@"Review…" selected:NO palette:p];
    [stop configure:@"Cancel" label:@"Cancel" selected:NO palette:p];
    [self layoutPanel];
    [progress setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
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
- (void)toggleGroup:(NSString *)key
{
    if ([openGroups containsObject:key]) [openGroups removeObject:key];
    else [openGroups addObject:key];
    [self update];
}
- (FilesActivityRow *)rowFor:(FilesTransfer *)item
{
    FilesActivityRow *row = [[FilesActivityRow new] autorelease];
    row->item = [item retain];
    row->key = [[NSString alloc] initWithFormat:@"item:%p",item];
    return row;
}
// Up to three items show as they are. More fold into one line that opens.
- (void)addGroup:(NSString *)name items:(NSArray *)members to:(NSMutableArray *)rows
{
    NSUInteger count = [members count];
    if (!count) return;
    BOOL notes = [[members objectAtIndex:0] isKindOfClass:[NSString class]];
    NSString *key = [@"group:" stringByAppendingString:name];
    BOOL open = [openGroups containsObject:key];
    if (count > 3 || notes) {
        FilesActivityRow *row = [[FilesActivityRow new] autorelease];
        row->key = [key copy];
        row->title = notes ? [name copy] : [[NSString alloc] initWithFormat:@"%lu %@",(unsigned long)count,name];
        row->group = YES;
        row->open = open;
        [rows addObject:row];
        if (!open) return;
    }
    NSUInteger n = 0;
    for (id member in members) {
        if (!notes) { [rows addObject:[self rowFor:member]]; continue; }
        FilesActivityRow *row = [[FilesActivityRow new] autorelease];
        row->key = [[NSString alloc] initWithFormat:@"note:%lu",(unsigned long)n++];
        row->title = [member copy];
        [rows addObject:row];
    }
}
// “Budget.pdf” copied to “Studio”, or 12 items copied, 1 failed.
- (NSString *)tellDone:(NSArray *)finished failed:(NSUInteger)failed skipped:(NSUInteger)skipped remaining:(NSUInteger)remaining
{
    NSUInteger done = [finished count], all = [batch count];
    if (registration && remaining) {
        NSString *doing = [(FilesTransfer *)(running ?: [batch objectAtIndex:0]) phrase:1];
        return all == 1 ? doing : [NSString stringWithFormat:@"%@   ·   %lu of %lu done",doing,(unsigned long)done,(unsigned long)all];
    }
    NSMutableArray *parts = [NSMutableArray array];
    if (done) {
        NSString *how = nil;
        for (FilesTransfer *item in finished) {
            NSString *phrase = [item phrase:2];
            if (how && ![how isEqual:phrase]) { how = @"Done"; break; }
            how = phrase;
        }
        how = [[[how substringToIndex:1] lowercaseString] stringByAppendingString:[how substringFromIndex:1]];
        if ([how hasPrefix:@"image created"]) how = [how substringFromIndex:6];
        FilesTransfer *only = done == 1 ? [finished objectAtIndex:0] : nil;
        NSString *what = [NSString stringWithFormat:@"%lu items",(unsigned long)done];
        if (only) what = [NSString stringWithFormat:@"“%@”",[only->archiveEntryPath length] ? [only->archiveEntryPath lastPathComponent] : [only displayLabel]];
        if (only && only->operation == FilesCompress) {
            if ([only->archiveSources count] > 1) what = [NSString stringWithFormat:@"%lu items",(unsigned long)[only->archiveSources count]];
            how = [NSString stringWithFormat:@"compressed into “%@”",[only->target lastPathComponent]];
        }
        [parts addObject:[NSString stringWithFormat:@"%@ %@",what,how]];
    }
    if (failed) [parts addObject:all == 1 ? @"It did not work" : [NSString stringWithFormat:@"%lu failed",(unsigned long)failed]];
    if (skipped) [parts addObject:done || failed ? [NSString stringWithFormat:@"%lu skipped",(unsigned long)skipped] : @"Nothing was changed"];
    NSString *said = [parts componentsJoinedByString:@", "];
    return [origin hasPrefix:@"Undo"] ? [@"Undone: " stringByAppendingString:said] :
        [origin hasPrefix:@"Redo"] ? [@"Redone: " stringByAppendingString:said] : said;
}
- (void)update
{
    NSUInteger done = 0, failed = 0, skipped = 0, unknown = 0;
    // The worker owns the running item's mutable fields. Read them only
    // once its completion has been delivered to the main thread.
    NSMutableArray *attention = [NSMutableArray array], *working = [NSMutableArray array];
    NSMutableArray *waiting = [NSMutableArray array], *finished = [NSMutableArray array], *left = [NSMutableArray array];
    for (FilesTransfer *item in batch) {
        switch ([self stateOf:item]) {
            case FilesItemDecision: [attention insertObject:item atIndex:0]; break;
            case FilesItemFailed: failed++; [attention addObject:item]; break;
            case FilesItemUnknown: unknown++; [attention addObject:item]; break;
            case FilesItemWorking: case FilesItemCanceling: [working addObject:item]; break;
            case FilesItemWaiting: [waiting addObject:item]; break;
            case FilesItemDone: done++; [finished addObject:item]; break;
            case FilesItemSkipped: skipped++; [left addObject:item]; break;
        }
    }
    NSUInteger remaining = [batch count] - done - failed - skipped - unknown;
    NSString *totals = [NSString stringWithFormat:@"%lu complete, %lu failed, %lu skipped, %lu pending",
        (unsigned long)done,(unsigned long)failed,(unsigned long)skipped,(unsigned long)remaining];
    if (unknown) totals = [totals stringByAppendingFormat:@", %lu unknown",(unsigned long)unknown];
    [tally release];
    tally = [[NSString alloc] initWithFormat:@"%@   ·   %@",origin ?: @"Files",totals];
    [summary release];
    summary = [[self tellDone:finished failed:failed + unknown skipped:skipped remaining:remaining] copy];
    [registration setStatusText:awaitingChoice && !stopping ? @"Needs a decision" : nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:FilesActivityDidUpdateNotification object:self];
    if (!list) return;
    LMPalette p = LMPaletteCurrent();
    [retry setEnabled:[self canRetry]];
    [stop setEnabled:registration && !stopping];
    [retry configure:@"Retry Failed" label:@"Retry Failed" selected:NO palette:p];
    [stop configure:@"Cancel" label:stopping ? @"Canceling…" : @"Cancel" selected:NO palette:p];
    NSString *title = !batch ? @"No file activity yet" : registration ? (stopping ? @"Canceling transfer…" : awaitingChoice ? @"Waiting for a decision" : origin) :
        (failed || unknown) ? @"Needs attention" : skipped ? @"Finished with skipped items" : @"Completed";
    [heading setStringValue:title];
    [counts setStringValue:!batch ? @"File transfers and their results will appear here." : summary];
    // The batch measures successful items, and the running one adds its own
    // share. A skip or failure earns no completed units.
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
    if (registration && remaining) {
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
    // What needs the user comes first, then the work under way. The rest
    // folds away.
    NSMutableArray *rows = [NSMutableArray array];
    for (FilesTransfer *item in attention) [rows addObject:[self rowFor:item]];
    for (FilesTransfer *item in working) [rows addObject:[self rowFor:item]];
    [self addGroup:@"waiting" items:waiting to:rows];
    [self addGroup:@"completed" items:finished to:rows];
    [self addGroup:@"skipped" items:left to:rows];
    [self addGroup:@"Earlier" items:recent to:rows];
    [list setRows:rows];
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
// The question comes to this window. One window of an app cannot raise another
// on every platform, so the user never has to go and find it.
- (void)reviewDecision:(id)sender
{
    if (registration && awaitingChoice && owner) [(id)owner moveDecisionTo:panel];
}
// Closing Activity only closes the view. A question it holds returns to its source.
- (BOOL)windowShouldClose:(id)sender
{
    if (awaitingChoice && decisionWindow == panel && owner) [(id)owner moveDecisionTo:[(NSView *)owner window]];
    return YES;
}
- (void)stop:(id)sender { [registration stop:self]; }
- (void)show:(id)sender
{
    if (!panel) {
        panel = [[FilesActivityPanel alloc] initWithContentRect:NSMakeRect(0, 0, 560, 440)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [panel setReleasedWhenClosed:NO];
        [panel setDelegate:(id)self];
        [panel setContentMinSize:NSMakeSize(320, 310)];
        [panel setTitle:@"File Activity"];
        surface = [[[FilesActivitySurface alloc] initWithFrame:[[panel contentView] bounds]] autorelease];
        [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [panel setContentView:surface];

        heading = LMFormLabel(surface, @"");
        [heading setFont:LMFont(LMTypeHeadingSize, YES)];
        counts = LMFormLabel(surface, @"");
        [counts setFont:LMFont(LMTypeLabelSize, NO)];

        progress = [[[LMProgress alloc] initWithFrame:NSMakeRect(16, 88, 528, LMSizeProgressHeight)] autorelease];
        [progress setWavy:YES];
        [surface addSubview:progress];

        scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(16, 110, 528, 224)] autorelease];
        [scroll setHasVerticalScroller:YES];
        [scroll setBorderType:NSLineBorder];
        list = [[[FilesActivityList alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
        list->job = self;
        [list setTracksHoveredRow:YES];
        [scroll setDocumentView:list];
        [surface addSubview:scroll];

        stop = [self barButton:@"Cancel" icon:LMIconStop primary:NO action:@selector(stop:)];
        retry = [self barButton:@"Retry Failed" icon:LMIconRefresh primary:YES action:@selector(retry:)];
        review = [self barButton:@"Review…" icon:LMIconWarning primary:YES action:@selector(reviewDecision:)];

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

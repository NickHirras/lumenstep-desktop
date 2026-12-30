// SPDX-License-Identifier: GPL-2.0-or-later
// Restore LumenStep. Shows the saved copies of the system and asks before
// putting one back. The app changes nothing itself: restore/restore does the
// work, with an administrator's approval. Opened from the desktop it offers
// every copy. Started from a copy, when the desktop won't start, it asks about
// that one copy and nothing else. See restore/README.md.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <signal.h>
#import <unistd.h>
#import "../../kit/LumenUtility.inc"
#import "../../kit/LumenProgress.inc"
#import "../../kit/LumenSetup.inc"
#import "../../kit/LumenDisclosureRow.inc"
#import "../../kit/LumenHelper.inc"
#import "../../kit/LumenMenu.h"
#import "../../kit/LumenFormats.h"
#import "../../kit/LumenNavigation.h"

static NSString *const LRChecking = @"checking", *const LRChoose = @"choose", *const LRAsk = @"ask",
    *const LRWorking = @"working", *const LRDone = @"done";
// What the action on a stopped page does.
typedef enum { LRThenClose, LRThenRestart, LRThenChoose, LRThenAsk } LRThen;

static NSString *LRHelperPath = @"/usr/lib/lumenstep/restore/restore";

static NSString *LREnvironment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}

static NSString *LRText(NSString *key) {
    return [[NSBundle mainBundle] localizedStringForKey:key value:key table:nil];
}

static NSString *LRFormat(NSString *key, ...) {
    va_list arguments;
    va_start(arguments, key);
    NSString *text = [[[NSString alloc] initWithFormat:LRText(key) arguments:arguments] autorelease];
    va_end(arguments);
    return text;
}

// One saved copy, as the helper lists it.
static NSArray *LRStringArray(id value) {
    if (![value isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *items = [NSMutableArray array];
    for (id entry in value) {
        if ([entry isKindOfClass:[NSString class]] && [entry length]) [items addObject:entry];
    }
    return [items count] ? [[items copy] autorelease] : nil;
}

@interface LRCopy : NSObject {
@public
    NSInteger number;
    NSString *kind, *label;
    NSCalendarDate *date;
    NSArray *added, *updated, *removed;
}
+ (LRCopy *)copyFrom:(NSDictionary *)entry;
- (void)setChangesFrom:(NSDictionary *)report;
- (BOOL)hasChanges;
- (NSString *)changesText;
- (NSString *)when:(BOOL)full;
- (NSInteger)icon;
@end
@implementation LRCopy
+ (LRCopy *)copyFrom:(NSDictionary *)entry {
    id number = [entry objectForKey:@"number"], date = [entry objectForKey:@"date"];
    id kind = [entry objectForKey:@"kind"], label = [entry objectForKey:@"label"];
    if (![number isKindOfClass:[NSNumber class]] || [number integerValue] < 1) return nil;
    LRCopy *copy = [[self new] autorelease];
    copy->number = [number integerValue];
    copy->kind = [([kind isKindOfClass:[NSString class]] ? kind : @"named") copy];
    copy->label = [([label isKindOfClass:[NSString class]] ? label : @"") copy];
    int year, month, day, hour, minute, second = 0;
    if ([date isKindOfClass:[NSString class]]
        && sscanf([date UTF8String], "%d-%d-%dT%d:%d:%d", &year, &month, &day, &hour, &minute, &second) >= 5)
        copy->date = [[NSCalendarDate alloc] initWithYear:year month:month day:day hour:hour minute:minute
                                                    second:second timeZone:[NSTimeZone localTimeZone]];
    id changes = [entry objectForKey:@"changes"];
    if ([changes isKindOfClass:[NSDictionary class]]) [copy setChangesFrom:changes];
    return copy;
}
- (void)setChangesFrom:(NSDictionary *)report {
    [added release]; added = [LRStringArray([report objectForKey:@"added"]) retain];
    [updated release]; updated = [LRStringArray([report objectForKey:@"updated"]) retain];
    [removed release]; removed = [LRStringArray([report objectForKey:@"removed"]) retain];
}
- (BOOL)hasChanges { return [added count] || [updated count] || [removed count]; }
- (NSString *)changesText {
    NSMutableArray *lines = [NSMutableArray array];
    if ([added count]) [lines addObject:LRFormat(@"ask.changes.added", [added componentsJoinedByString:@", "])];
    if ([updated count]) [lines addObject:LRFormat(@"ask.changes.updated", [updated componentsJoinedByString:@", "])];
    if ([removed count]) [lines addObject:LRFormat(@"ask.changes.removed", [removed componentsJoinedByString:@", "])];
    return [lines componentsJoinedByString:@"\n"];
}
- (void)dealloc {
    [kind release]; [label release]; [date release];
    [added release]; [updated release]; [removed release];
    [super dealloc];
}
// "Today, 1:38 PM" in a list, and "Wednesday, December 23 at 1:38 PM" when asking.
- (NSString *)when:(BOOL)full {
    if (!date) return @"";
    // 1:33 PM stays on one line.
    NSString *time = [LMFormatTime(date, nil, NO) stringByReplacingOccurrencesOfString:@" " withString:@"\u00a0"];
    NSCalendarDate *now = [NSCalendarDate calendarDate];
    NSInteger days = [now dayOfCommonEra] - [date dayOfCommonEra];
    if (full) return LRFormat(@"when.long", LMFormatDate(date, nil, LMDateWeekday | LMDateLong), time);
    if (days == 0) return LRFormat(@"when.today", time);
    if (days == 1) return LRFormat(@"when.yesterday", time);
    return LRFormat(@"when.day", days > 0 && days < 7 ? [date descriptionWithCalendarFormat:@"%A"] : LMFormatDate(date, nil, LMDateLong), time);
}
- (NSInteger)icon {
    if ([kind isEqual:@"before-update"] || [kind isEqual:@"after-update"]) return LMIconPackage;
    if ([kind isEqual:@"startup"] || [kind isEqual:@"installed"]) return LMIconComputer;
    if ([kind isEqual:@"before-restore"]) return LMIconUndo;
    return LMIconClock;
}
@end

// The restore screen has no desktop around it: no frame and no menu, on the
// whole display.
@interface LRScreenWindow : LMUtilityWindow
@end
@implementation LRScreenWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

// The window's content: the flow, below the header the session draws.
@interface LRRoot : NSView {
    NSView *flow;
    CGFloat header;
    BOOL centered;
}
- (void)setFlow:(NSView *)view header:(CGFloat)height centered:(BOOL)whole;
@end
@implementation LRRoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
- (void)setFlow:(NSView *)view header:(CGFloat)height centered:(BOOL)whole {
    flow = view;
    header = height;
    centered = whole;
    [self addSubview:view];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSRect b = [self bounds];
    NSRect area = NSMakeRect(0, header, NSWidth(b), MAX(1, NSHeight(b) - header));
    if (centered) {
        // On a whole display the page keeps the size its window has on the desktop.
        CGFloat width = MIN(NSWidth(area), LMLayoutSetupWidth), height = MIN(NSHeight(area), LMLayoutSetupHeight);
        area = NSMakeRect(floor((NSWidth(b) - width) / 2), floor((NSHeight(b) - height) / 2), width, height);
    }
    [flow setFrame:area];
}
@end

// Confirmation note with an expandable list of app and package changes.
@interface LRAskNote : LMSetupNote {
    LMDisclosureRow *changesRow;
    NSTextField *changesDetail;
    BOOL changesOpen;
    id toggleTarget;
    SEL toggleAction;
}
- (void)setChangesTarget:(id)target action:(SEL)selector;
- (void)setChangesText:(NSString *)details expanded:(BOOL)open;
@end
@implementation LRAskNote
- (void)lmUpdateChangesLabel {
    if (!changesRow) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMSetupFont(LMTypeLabelSize, YES), NSFontAttributeName,
        LMRawColor(LMPaletteCurrent().ink), NSForegroundColorAttributeName, nil];
    NSAttributedString *title = [[[NSAttributedString alloc] initWithString:LRText(@"ask.changes")
                                                                 attributes:attrs] autorelease];
    [changesRow setTextScale:LMSetupTextScale()];
    [changesRow setLabel:title suffix:nil trailing:nil];
    [changesRow setSpoken:LRText(@"ask.changes") help:LRText(@"ask.changes")];
}
- (id)initWithHeading:(NSString *)title text:(NSString *)body {
    if (!(self = [super initWithHeading:title text:body])) return nil;
    changesRow = [[[LMDisclosureRow alloc] initWithFrame:NSZeroRect] autorelease];
    [changesRow setSymbol:LMIconPackage ink:nil];
    [changesRow setTarget:self];
    [changesRow setAction:@selector(toggleChanges:)];
    [changesRow setHidden:YES];
    [self addSubview:changesRow];
    changesDetail = [self label:@"" font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted];
    [changesDetail setHidden:YES];
    [self lmUpdateChangesLabel];
    return self;
}
- (void)setChangesTarget:(id)target action:(SEL)selector {
    toggleTarget = target;
    toggleAction = selector;
}
- (void)setChangesText:(NSString *)details expanded:(BOOL)open {
    BOOL hasText = [details length] > 0;
    changesOpen = hasText && open;
    [changesDetail setStringValue:details ?: @""];
    [changesRow setExpanded:changesOpen];
    [changesRow setHidden:!hasText];
    [changesDetail setHidden:!(hasText && changesOpen)];
    [self lmUpdateChangesLabel];
    [self arrange];
    [self fitPage];
    [[self window] recalculateKeyViewLoop];
}
- (void)toggleChanges:(id)sender {
    (void)sender;
    if ([changesRow isHidden]) return;
    changesOpen = !changesOpen;
    [changesRow setExpanded:changesOpen];
    [changesDetail setHidden:!changesOpen];
    if (toggleTarget && toggleAction)
        [toggleTarget performSelector:toggleAction withObject:[NSNumber numberWithBool:changesOpen]];
    [self arrange];
    [self fitPage];
    [[self window] recalculateKeyViewLoop];
}
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    [self lmUpdateChangesLabel];
}
- (CGFloat)lrStatusHeightForWidth:(CGFloat)width {
    return MAX(3 * LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([status stringValue], [status font], width));
}
- (void)arrange {
    if ([changesRow isHidden]) {
        [super arrange];
        return;
    }
    NSRect b = [self bounds];
    CGFloat width = NSWidth(b), y = 0;
    BOOL rtl = LMViewIsRTL(self);
    [heading setHidden:![[heading stringValue] length]];
    [text setHidden:![[text stringValue] length]];
    if (![heading isHidden]) y = [self place:heading x:0 y:y width:width minimum:LMSetupLine(LMTypeLabelHeight)] + LMSpace2;
    if (![text isHidden]) y = [self place:text x:0 y:y width:width minimum:LMSetupLine(LMTypeBodyHeight)] + LMSpace4;
    CGFloat rowH = [changesRow rowHeight];
    [changesRow setFrame:LMLogicalRect(b, NSMakeRect(0, y, width, rowH), rtl)];
    y += rowH + (changesOpen ? LMSpace2 : LMSpace4);
    if (changesOpen) {
        CGFloat inset = [changesRow labelInset];
        CGFloat detailW = MAX(1, width - inset);
        CGFloat detailH = MAX(LMSetupLine(LMTypeLabelHeight),
                              LMSetupTextHeight([changesDetail stringValue], [changesDetail font], detailW));
        [changesDetail setFrame:LMLogicalRect(b, NSMakeRect(inset, y, detailW, detailH), rtl)];
        y += detailH + LMSpace4;
    }
    if (action) {
        CGFloat extent = MIN(width, MAX(LMSpace10 + LMSpace8, ceil([action fittingSize].width) + 2 * LMSpace2));
        [action setFrame:LMLogicalRect(b, NSMakeRect(0, y, extent, LMSetupControl()), rtl)];
        y += LMSetupControl() + LMSpace4;
    }
    [status setFrame:NSMakeRect(0, y, width, [self lrStatusHeightForWidth:width])];
    [waiting setFrame:NSMakeRect(0, y, width, [waiting heightForWidth:width])];
}
- (CGFloat)heightForWidth:(CGFloat)width {
    if ([changesRow isHidden]) return [super heightForWidth:width];
    CGFloat y = 0;
    if ([[heading stringValue] length])
        y += MAX(LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([heading stringValue], [heading font], width)) + LMSpace2;
    if ([[text stringValue] length])
        y += MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight([text stringValue], [text font], width)) + LMSpace4;
    y += [changesRow rowHeight] + (changesOpen ? LMSpace2 : LMSpace4);
    if (changesOpen) {
        CGFloat detailW = MAX(1, width - [changesRow labelInset]);
        y += MAX(LMSetupLine(LMTypeLabelHeight),
                 LMSetupTextHeight([changesDetail stringValue], [changesDetail font], detailW)) + LMSpace4;
    }
    if (action) y += LMSetupControl() + LMSpace4;
    return y + MAX([self lrStatusHeightForWidth:width], [waiting isHidden] ? 0 : [waiting heightForWidth:width]);
}
@end

@interface LRController : NSObject <LMSetupFlowDelegate, LMHelperDelegate, NSWindowDelegate> {
    GSTheme *theme;
    LMUtilityWindow *window;
    LMSetupFlow *flow;
    BOOL screen;                 // The only thing on screen: started from a copy.

    LMHelper *listTask, *diffTask, *applyTask;
    NSMutableArray *copies;      // LRCopy, newest first.
    NSNumber *started;           // The copy this system started from, or nil.
    LRCopy *chosen;
    NSInteger forwardCopy;
    NSInteger diffLoadedFor;
    NSMutableSet *expandedCopies;
    NSString *listProblem, *applyProblem;
    LMSetupWaiting *working;     // The body of the page shown during a restore.
    BOOL approving;              // The session is asking for a password.
    NSNumber *changed;           // What a failed restore knows about the system.
    NSMutableArray *events;
    BOOL listed, restoring, restored, declined;
    LMActivity *activity;

    LMSetupChooser *chooseBody;
    LMSetupNote *note;
    NSString *stopKey;
    LRThen stopThen;
    NSTask *restarting;
}
- (void)show:(NSString *)identifier forward:(BOOL)forward;
- (void)showWindow:(id)sender;
- (NSArray *)helper:(NSString *)action;
- (LMHelper *)run:(NSString *)name command:(NSArray *)command;
- (void)list;
- (void)listFinished;
- (void)restore;
- (void)restart;
- (void)stop:(NSString *)key then:(LRThen)then;
@end

@implementation LRController

- (void)loadTheme {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *beside = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme", @"/theme/Lumen.theme",
        [beside stringByAppendingPathComponent:@"Lumen.theme"], nil];
    for (NSString *path in candidates) {
        if (![path length] || ![files fileExistsAtPath:path]) continue;
        GSTheme *found = [GSTheme loadThemeNamed:path];
        if (!found || ![NSStringFromClass([found class]) isEqual:@"LumenTheme"]) continue;
        theme = [found retain];
        [GSTheme setTheme:theme];
        return;
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self loadTheme];
    copies = [NSMutableArray new];
    events = [NSMutableArray new];
    expandedCopies = [NSMutableSet new];
    diffLoadedFor = -1;
    // restore/screen says so when this is the only thing the computer shows.
    screen = [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRestoreScreen"];

    CGFloat header = !screen && LMHeaderClass() ? LMSizeHeader : 0;
    NSRect content = NSMakeRect(0, 0, LMLayoutSetupWidth, LMLayoutSetupHeight + header);
    if (screen) {
        content = [[NSScreen mainScreen] frame];
        window = [[LRScreenWindow alloc] initWithContentRect:content styleMask:NSBorderlessWindowMask
            backing:NSBackingStoreBuffered defer:NO];
    } else {
        NSMenu *own = LMUtilityMenu(LRText(@"app.name"), @"", NO);
        [[NSApp mainMenu] removeItemAtIndex:[[NSApp mainMenu] indexOfItemWithSubmenu:own]];
        window = [[LMUtilityWindow alloc] initWithContentRect:content
            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
    }
    // The restore screen's compositor fills the display with the window by this title.
    [window setTitle:screen ? @"LumenStep" : LRText(@"app.name")];
    [window setReleasedWhenClosed:NO];
    [window setDelegate:self];
    [window setAcceptsMouseMovedEvents:YES];
    LRRoot *root = [[[LRRoot alloc] initWithFrame:content] autorelease];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:root];
    if (header > 0) [LMHeaderClass() attachTo:root title:LRText(@"app.name")];
    flow = [[LMSetupFlow alloc] initWithFrame:NSZeroRect delegate:self];
    [root setFlow:flow header:header centered:screen];
    if (!screen) {
        [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutSetupMinHeight + header)];
        [window restoreUtilityGeometry:nil];
        [window center];
    }
    [[LMLifetime shared] handleTerminationOnMainThread];

    [self show:LRChecking forward:YES];
    [window makeKeyAndOrderFront:nil];
    [self list];
}

- (void)showWindow:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
}

// A restore that is cut short could leave a system that does not start.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
    if (restoring) {
        [self showWindow:nil];
        return NSTerminateCancel;
    }
    [listTask abandon:YES];
    [diffTask abandon:YES];
    return NSTerminateNow;
}
- (BOOL)lumenValidateSessionExit { return !restoring; }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return !restoring; }

- (void)trace:(NSString *)identifier {
    // Where the flow is, for the automated tests that drive it.
    NSString *runtime = LREnvironment("XDG_RUNTIME_DIR");
    if (runtime) [[identifier stringByAppendingString:@"\n"]
        writeToFile:[runtime stringByAppendingPathComponent:@"lumenstep-restore.page"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// Pages

- (LMSetupPage *)page:(NSString *)identifier text:(NSString *)prefix shape:(NSInteger)shape icon:(NSInteger)icon {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:identifier
        title:LRText([prefix stringByAppendingString:@".title"])
        message:LRText([prefix stringByAppendingString:@".message"])];
    page->shape = shape;
    page->icon = icon;
    return page;
}

- (LMSetupNote *)noteWithHeading:(NSString *)heading text:(NSString *)text {
    [note release];
    note = [[LMSetupNote alloc] initWithHeading:heading text:text];
    return note;
}

- (LMSetupPage *)checkingPage {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:LRChecking title:LRText(@"checking.title") message:nil];
    page->shape = 1;
    page->icon = LMIconClock;
    LMSetupWaiting *waiting = [[LMSetupWaiting alloc] initWithFrame:NSZeroRect];
    [waiting setReason:LRText(@"checking.working") working:YES];
    page->body = waiting;
    return page;
}

- (LRCopy *)copyNumbered:(NSInteger)number {
    for (LRCopy *copy in copies) if (copy->number == number) return copy;
    return nil;
}

- (void)listCopies {
    NSMutableArray *options = [NSMutableArray array];
    for (LRCopy *copy in copies) {
        LMOption *option = [LMOption optionWithKey:[NSString stringWithFormat:@"%ld", (long)copy->number]
                                             title:[copy when:NO] detail:copy->label];
        option->icon = [copy icon];
        [options addObject:option];
    }
    NSString *selected = chosen && [self copyNumbered:chosen->number]
        ? [NSString stringWithFormat:@"%ld", (long)chosen->number] : nil;
    [chooseBody setOptions:options selected:selected];
    [chooseBody setCaption:[copies count] == 1 ? LRText(@"choose.count.one")
                                               : LRFormat(@"choose.count", (int)[copies count]) attention:NO];
}

- (LMSetupPage *)choosePage {
    if (!chooseBody) {
        chooseBody = [[LMSetupChooser alloc] initWithName:LRText(@"choose.list") searchable:NO compact:NO];
        [[chooseBody picker] setTarget:self changed:@selector(copyChanged:)];
    }
    [self listCopies];
    LMSetupPage *page = [self page:LRChoose text:LRChoose shape:2 icon:LMIconClock];
    page->body = [chooseBody retain];
    page->focus = [[[chooseBody picker] list] retain];
    page->primary = [LRText(@"action.continue") copy];
    return page;
}

- (void)copyChanged:(LMOptionPicker *)picker {
    [chosen autorelease];
    chosen = [[self copyNumbered:[[picker selectedKey] integerValue]] retain];
    [self listCopies];
}

- (void)changesToggled:(NSNumber *)open {
    if (!chosen) return;
    NSNumber *key = [NSNumber numberWithInteger:chosen->number];
    if ([open boolValue]) [expandedCopies addObject:key];
    else [expandedCopies removeObject:key];
}

- (void)fetchDiffForChosen {
    if (!chosen || diffLoadedFor == chosen->number) return;
    [diffTask abandon:YES];
    [diffTask release]; diffTask = nil;
    diffLoadedFor = chosen->number;
    NSString *number = [NSString stringWithFormat:@"%ld", (long)chosen->number];
    NSArray *command = [[self helper:@"diff"] arrayByAddingObject:number];
    diffTask = [self run:@"diff" command:command];
}

- (LMSetupPage *)askPage {
    LMSetupPage *page = [self page:LRAsk text:LRAsk shape:4 icon:LMIconUndo];
    [note release];
    LRAskNote *body = [[LRAskNote alloc] initWithHeading:LRText(@"ask.copy")
                                                    text:LRFormat(@"ask.copyText", [chosen when:YES], chosen->label)];
    note = body;
    [body setChangesTarget:self action:@selector(changesToggled:)];
    BOOL isOpen = chosen && [expandedCopies containsObject:[NSNumber numberWithInteger:chosen->number]];
    [body setChangesText:[chosen changesText] expanded:isOpen];
    [body setStatus:LRText(started ? @"ask.keeps.started" : @"ask.keeps") attention:NO];
    page->body = [body retain];
    page->primary = [LRText(@"ask.restore") copy];
    if (started) page->secondary = [LRText(@"ask.leave") copy];
    else page->leading = [LRText(@"action.back") copy];
    [self fetchDiffForChosen];
    return page;
}

- (LMSetupPage *)workingPage {
    LMSetupPage *page = [self page:LRWorking text:LRWorking shape:0 icon:LMIconUndo];
    [working release];
    working = [[LMSetupWaiting alloc] initWithFrame:NSZeroRect];
    // Nothing happens until the session has let the helper in.
    [working setReason:LRText(approving ? @"working.approve" : @"working.reason") working:YES];
    page->body = [working retain];
    return page;
}

- (LMSetupPage *)donePage {
    LMSetupPage *page = [self page:LRDone text:LRDone shape:5 icon:LMIconCheck];
    page->tone = LMSetupToneDone;
    page->body = [[self noteWithHeading:nil text:LRText(started ? @"done.note.started" : @"done.note")] retain];
    page->primary = [LRText(@"done.restart") copy];
    if (!started) page->secondary = [LRText(@"done.later") copy];
    return page;
}

- (LMSetupPage *)stopPage {
    NSString *prefix = [@"stop." stringByAppendingString:stopKey];
    // Started from a copy, the next step is a restart, not another choice here.
    NSString *nextKey = [prefix stringByAppendingString:@".next"];
    NSString *startedKey = [nextKey stringByAppendingString:@".started"];
    NSString *next = started && ![LRText(startedKey) isEqual:startedKey] ? LRText(startedKey) : LRText(nextKey);
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:prefix
        title:LRText([prefix stringByAppendingString:@".title"])
        message:LRText([prefix stringByAppendingString:@".message"])];
    page->tone = LMSetupToneStopped;
    page->shape = 3;
    page->icon = LMIconWarning;
    LMSetupNote *body = [self noteWithHeading:LRText(@"stop.next") text:next];
    BOOL failed = applyProblem != nil;
    // A record goes where the person chooses. With no desktop there is nowhere
    // to choose, and the record stays where a helper can find it.
    if (failed && !started) [body setAction:LRText(@"stop.saveDetails") target:self selector:@selector(saveDetails:)];
    else if (failed) [body setStatus:LRText(@"stop.kept") attention:NO];
    page->body = [body retain];
    NSString *label = stopThen == LRThenRestart ? @"stop.restart" : stopThen == LRThenChoose ? @"stop.another"
        : stopThen == LRThenAsk ? @"stop.again" : @"stop.close";
    page->primary = [LRText(label) copy];
    return page;
}

- (void)show:(NSString *)identifier forward:(BOOL)forward {
    LMSetupPage *page = [identifier isEqual:LRChecking] ? [self checkingPage]
        : [identifier isEqual:LRChoose] ? [self choosePage]
        : [identifier isEqual:LRAsk] ? [self askPage]
        : [identifier isEqual:LRWorking] ? [self workingPage]
        : [identifier isEqual:LRDone] ? [self donePage] : [self stopPage];
    BOOL first = [flow page] == nil;
    [flow setBusy:NO];
    [flow present:page forward:forward animated:!first];
    [self trace:page->identifier];
}

- (void)stop:(NSString *)key then:(LRThen)then {
    [stopKey autorelease];
    stopKey = [key copy];
    // With nothing else on screen, closing would leave nothing. Restart instead.
    stopThen = screen && then == LRThenClose ? LRThenRestart : then;
    [self show:@"stop" forward:YES];
}

// Actions

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    LMSetupPage *page = [flow page];
    if (started || restoring || restarting || !page || [flow isBusy]) return nil;
    if (direction == LMNavigateBack && [page->identifier isEqual:LRAsk])
        return LRText(@"choose.list");
    if (direction == LMNavigateForward && [page->identifier isEqual:LRChoose] && [self copyNumbered:forwardCopy])
        return LRText(@"ask.title");
    return nil;
}
- (id)lumenNavigationIdentity {
    LMSetupPage *page = [flow page];
    NSInteger number = page && [page->identifier isEqual:LRChoose] ? forwardCopy : chosen ? chosen->number : 0;
    return number ? [NSNumber numberWithInteger:number] : nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == LMNavigateForward) {
        [chosen autorelease];
        chosen = [[self copyNumbered:forwardCopy] retain];
    }
    [self setupFlow:flow perform:direction == LMNavigateBack ? LMSetupActionLeading : LMSetupActionPrimary];
}

- (void)setupFlow:(LMSetupFlow *)sender perform:(LMSetupAction)action {
    NSString *at = [flow page]->identifier;
    BOOL primary = action == LMSetupActionPrimary;
    if ([at isEqual:LRChoose]) {
        if (!chosen) { [chooseBody setCaption:LRText(@"choose.choose") attention:YES]; return; }
        forwardCopy = 0;
        [self show:LRAsk forward:YES];
    } else if ([at isEqual:LRAsk]) {
        if (primary) [self restore];
        else if (started) [self restart];
        else {
            forwardCopy = chosen ? chosen->number : 0;
            [self show:LRChoose forward:NO];
        }
    } else if ([at isEqual:LRDone]) {
        if (primary) [self restart];
        else [window performClose:nil];
    } else if ([flow page]->tone == LMSetupToneStopped) {
        if (stopThen == LRThenRestart) [self restart];
        else if (stopThen == LRThenChoose) { [self show:LRChecking forward:NO]; [self list]; }
        else if (stopThen == LRThenAsk) [self show:LRAsk forward:NO];
        else [window performClose:nil];
    }
}

// The helper

- (NSArray *)helper:(NSString *)action {
    return [LMHelper commandFromEnvironment:"LUMEN_RESTORE_HELPER"
                                   standard:[NSArray arrayWithObject:LRHelperPath] action:action];
}

- (LMHelper *)run:(NSString *)name command:(NSArray *)command {
    LMHelper *task = [[LMHelper alloc] initWithName:name delegate:self];
    if ([task launch:command input:nil]) return task;
    [task release];
    return nil;
}

- (void)list {
    [listTask abandon:YES];
    [listTask release];
    [diffTask abandon:YES];
    [diffTask release]; diffTask = nil;
    diffLoadedFor = -1;
    [listProblem release]; listProblem = nil;
    [applyProblem release]; applyProblem = nil;
    [copies removeAllObjects];
    listed = NO;
    listTask = [self run:@"list" command:[self helper:@"list"]];
    if (!listTask) [self listFinished];
}

- (void)listFinished {
    [listTask release]; listTask = nil;
    if (!listed) {
        NSString *problem = listProblem ?: @"tool";
        BOOL known = [[NSSet setWithObjects:@"unsupported", @"off", @"denied", nil] containsObject:problem];
        [self stop:known ? problem : @"list" then:LRThenClose];
    } else if (started) {
        // Started from a copy: that is the copy in question. It was chosen on
        // the first screen, so the list is not offered again here.
        [chosen autorelease];
        chosen = [[self copyNumbered:[started integerValue]] retain];
        if (chosen) [self show:LRAsk forward:YES];
        else [self stop:@"missing" then:LRThenRestart];
    } else if (![copies count]) {
        [self stop:@"empty" then:LRThenClose];
    } else {
        if (chosen && ![self copyNumbered:chosen->number]) { [chosen release]; chosen = nil; }
        [self show:LRChoose forward:YES];
    }
}

- (void)restore {
    if (restoring || !chosen) return;
    forwardCopy = 0;
    [diffTask abandon:YES];
    [diffTask release]; diffTask = nil;
    NSString *number = [NSString stringWithFormat:@"%ld", (long)chosen->number];
    NSArray *command = [[self helper:@"apply"] arrayByAddingObject:number];
    // The helper needs to run as root. as-root has the session ask for a password when one is needed.
    approving = geteuid() != 0 && !LREnvironment("LUMEN_RESTORE_HELPER");
    if (approving) command = [[NSArray arrayWithObject:@"/usr/lib/lumenstep/as-root"] arrayByAddingObjectsFromArray:command];
    [applyProblem release]; applyProblem = nil;
    [changed release]; changed = nil;
    restored = declined = NO;
    applyTask = [self run:@"apply" command:command];
    if (!applyTask) {
        // The helper never ran, so nothing can have changed.
        applyProblem = [@"tool" copy];
        changed = [[NSNumber numberWithBool:NO] retain];
        [self stop:@"before" then:started ? LRThenRestart : LRThenAsk];
        return;
    }
    restoring = YES;
    if (!screen) {
        // Shown with the session's other running work, and it holds the session open.
        activity = [[LMActivity begin:LRText(@"working.activity") owner:self show:@selector(showWindow:) stop:NULL] retain];
        [activity setAppIdentifier:@"org.lumenstep.restore"];
    }
    [self show:LRWorking forward:YES];
}

- (void)restoreFinished:(int)status {
    [applyTask release]; applyTask = nil;
    restoring = NO;
    if (restored) {
        [self show:LRDone forward:YES];
    } else if (!applyProblem && (status == 126 || status == 127)) {
        // The password was not given. Nothing ran.
        [self show:LRAsk forward:NO];
        [note setStatus:LRText(@"ask.declined") attention:YES];
    } else {
        NSString *problem = applyProblem ?: @"tool";
        if (!applyProblem) applyProblem = [problem copy];
        BOOL again = !started;
        if ([problem isEqual:@"missing"]) [self stop:@"missing" then:again ? LRThenChoose : LRThenRestart];
        else if ([problem isEqual:@"busy"]) [self stop:@"busy" then:LRThenClose];
        else if ([problem isEqual:@"denied"]) [self stop:@"denied" then:LRThenClose];
        else if ([problem isEqual:@"unsupported"] || [problem isEqual:@"off"]) [self stop:problem then:LRThenClose];
        // Only a helper that says so knows that nothing changed.
        else if (changed && ![changed boolValue]) [self stop:@"before" then:again ? LRThenAsk : LRThenRestart];
        else [self stop:changed ? @"changed" : @"unknown" then:LRThenRestart];
    }
    [self showWindow:nil];
    [activity finish];
    [activity release]; activity = nil;
}

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    NSString *event = [report objectForKey:@"event"];
    if (![event isKindOfClass:[NSString class]]) return;
    NSString *code = [report objectForKey:@"code"];
    if (![code isKindOfClass:[NSString class]]) code = @"tool";
    if (task == listTask) {
        if ([event isEqual:@"unavailable"]) { [listProblem autorelease]; listProblem = [code copy]; }
        if (![event isEqual:@"copies"]) return;
        id found = [report objectForKey:@"copies"], from = [report objectForKey:@"started"];
        if (![found isKindOfClass:[NSArray class]]) return;
        for (id entry in found) {
            LRCopy *copy = [entry isKindOfClass:[NSDictionary class]] ? [LRCopy copyFrom:entry] : nil;
            if (copy) [copies addObject:copy];
        }
        [started autorelease];
        started = [([from isKindOfClass:[NSNumber class]] ? from : nil) retain];
        listed = YES;
    } else if (task == diffTask) {
        if (![event isEqual:@"diff"]) return;
        id num = [report objectForKey:@"number"];
        if (![num isKindOfClass:[NSNumber class]] || !chosen || [num integerValue] != chosen->number) return;
        [chosen setChangesFrom:report];
        if ([flow page] && [[flow page]->identifier isEqual:LRAsk] && [note isKindOfClass:[LRAskNote class]]) {
            BOOL isOpen = [expandedCopies containsObject:[NSNumber numberWithInteger:chosen->number]];
            [(LRAskNote *)note setChangesText:[chosen changesText] expanded:isOpen];
        }
    } else if (task == applyTask) {
        [events addObject:report];
        if ([event isEqual:@"started"]) {
            approving = NO;
            [working setReason:LRText(@"working.reason") working:YES];
        } else if ([event isEqual:@"done"]) restored = YES;
        else if ([event isEqual:@"failed"]) {
            id state = [report objectForKey:@"changed"];
            [applyProblem autorelease]; applyProblem = [code copy];
            [changed autorelease];
            changed = [([state isKindOfClass:[NSNumber class]] ? state : nil) retain];
        }
    }
}

- (void)task:(LMHelper *)task finished:(int)status {
    if (task == applyTask && restoring) [self restoreFinished:status];
    else if (task == diffTask) { [diffTask release]; diffTask = nil; }
    else if (task == listTask) [self listFinished];
}

// Outcomes

- (void)restartEnded:(NSNotification *)notification {
    NSTask *task = [notification object];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:task];
    BOOL failed = [task terminationStatus] != 0;
    [restarting autorelease]; restarting = nil;
    if (!failed) return;
    [flow setBusy:NO];
    [note setStatus:LRText(@"done.restartFailed") attention:YES];
}

- (void)restart {
    if (restarting) return;
    [flow setBusy:YES];
    // It tells no one else: a broadcast would show as plain text on the screen
    // for a moment as the desktop closes. A test's stand-in gets the same words.
    restarting = [NSTask new];
    [restarting setLaunchPath:LREnvironment("LUMEN_RESTORE_RESTART") ?: @"/usr/bin/systemctl"];
    [restarting setArguments:[NSArray arrayWithObjects:@"reboot", @"--no-wall", nil]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(restartEnded:)
        name:NSTaskDidTerminateNotification object:restarting];
    @try {
        [restarting launch];
    } @catch (NSException *problem) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:restarting];
        [restarting release]; restarting = nil;
        [flow setBusy:NO];
        [note setStatus:LRText(@"done.restartFailed") attention:YES];
    }
}

// The record someone can send for help. It is written only where they choose.
- (void)saveDetails:(id)sender {
    NSMutableString *text = [NSMutableString stringWithString:@"LumenStep restore details\n\n"];
    if (chosen) [text appendFormat:@"Copy %ld: %@, %@\n", (long)chosen->number, [chosen when:YES], chosen->label];
    for (NSDictionary *event in events) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:event options:0 error:NULL];
        if (data) [text appendFormat:@"%@\n", [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]];
    }
    NSString *log = [NSString stringWithContentsOfFile:LREnvironment("LUMEN_RESTORE_LOG") ?: @"/var/log/lumenstep-restore.log"
                                              encoding:NSUTF8StringEncoding error:NULL];
    if ([log length]) [text appendFormat:@"\n%@", log];
    NSString *path = LREnvironment("LUMEN_RESTORE_SAVE_TO");
    if (!path) {
        NSSavePanel *panel = [NSSavePanel savePanel];
        [panel setTitle:LRText(@"stop.saveDetails")];
        NSString *documents = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        BOOL folder = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:documents isDirectory:&folder] || !folder)
            documents = NSHomeDirectory();
        if ([panel runModalForDirectory:documents file:LRText(@"stop.saveName")] != NSOKButton) return;
        path = [panel filename];
    }
    BOOL saved = [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [note setStatus:saved ? LRFormat(@"stop.saved", [path stringByAbbreviatingWithTildeInPath]) : LRText(@"stop.saveFailed")
          attention:!saved];
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // A helper that exits early must not take the app with it.
    signal(SIGPIPE, SIG_IGN);
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LRController *controller = [LRController new];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 0;
}

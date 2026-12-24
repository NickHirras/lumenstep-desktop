// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenSetup.inc>
#import <LumenStep/LumenHelper.inc>

// Collects what a helper program reports.
@interface Listener : NSObject <LMHelperDelegate> {
@public
    NSMutableArray *reports;
    int status;
    BOOL finished;
}
@end
@implementation Listener
- (void)task:(LMHelper *)task report:(NSDictionary *)report { [reports addObject:report]; }
- (void)task:(LMHelper *)task finished:(int)code { status = code; finished = YES; }
@end

static void runHelper(Listener *listener, NSString *script, NSData *input) {
    listener->reports = [NSMutableArray array];
    listener->finished = NO;
    LMHelper *helper = [[[LMHelper alloc] initWithName:@"test" delegate:listener] autorelease];
    BOOL launched = [helper launch:[NSArray arrayWithObjects:@"/bin/sh", @"-c", script, nil] input:input];
    NSCAssert(launched, @"the helper starts");
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!listener->finished && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    NSCAssert(listener->finished, @"the helper's end is reported");
}

@interface Owner : NSObject <LMSetupFlowDelegate> {
@public
    NSMutableArray *actions;
    NSUInteger changes, settled;
}
@end
@implementation Owner
- (void)setupFlow:(LMSetupFlow *)flow perform:(LMSetupAction)action {
    [actions addObject:[NSNumber numberWithInt:action]];
}
- (void)setupFlowDidSettle:(LMSetupFlow *)flow { settled++; }
- (void)changed:(id)sender { changes++; }
// A set too large to list: one suggestion until something is typed.
- (NSArray *)townsFor:(NSString *)typed {
    if (![typed length]) return [NSArray arrayWithObject:[LMOption optionWithKey:@"zone" title:@"Central Time" detail:nil]];
    // The words arrive trimmed, as typed. Folding them is the source's to do.
    if (![[typed lowercaseString] hasPrefix:@"pen"]) return [NSArray array];
    return [NSArray arrayWithObjects:[LMOption optionWithKey:@"pensacola" title:@"Pensacola" detail:nil],
        [LMOption optionWithKey:@"penticton" title:@"Penticton" detail:nil], nil];
}
@end

static NSEvent *key(unichar c) {
    NSString *s = [NSString stringWithCharacters:&c length:1];
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:0 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Owner *owner = [Owner new];
    owner->actions = [NSMutableArray new];

    // A disabled option keeps its reason and can never be chosen.
    LMOption *small = [LMOption optionWithKey:@"small" title:@"Pocket Drive" detail:@"Too small."];
    small->disabled = YES;
    LMOption *big = [LMOption optionWithKey:@"big" title:@"Studio SSD" detail:@"Has about 212 GB of files."];
    LMOption *other = [LMOption optionWithKey:@"other" title:@"Zürich Disk" detail:nil];
    LMOptionList *list = [[LMOptionList alloc] initWithFrame:NSMakeRect(0, 0, 400, 10)];
    [list setTarget:owner changed:@selector(changed:) activated:NULL];
    [list setOptions:[NSArray arrayWithObjects:small, big, other, nil] selected:nil];
    CGFloat height = [list fitWidth:400];
    NSCAssert(height >= 3 * LMSizeOptionRow && NSHeight([list frame]) == height, @"rows measured");
    NSCAssert(![list selectedKey], @"no preselection");
    NSCAssert(![list selectRow:0] && ![list selectedKey] && !owner->changes, @"disabled row refused");
    NSCAssert([list selectRow:1] && [[list selectedKey] isEqual:@"big"] && owner->changes == 1, @"chosen once");
    NSCAssert([list selectRow:1] && owner->changes == 1, @"same choice is not a change");
    NSCAssert(![list selectRow:NSNotFound] && [[list selectedKey] isEqual:@"big"], @"a radio group keeps its choice");
    NSCAssert([[list lumenAccessibilityLabelAtIndex:0] hasSuffix:@"Unavailable"], @"reason is spoken");
    NSCAssert(NSMinY([list rectForKey:@"other"]) > NSMaxY([list rectForKey:@"big"]), @"rows in order");
    // A long detail makes its own row taller instead of being cut off.
    LMOption *wordy = [LMOption optionWithKey:@"wordy" title:@"Archive"
        detail:@"Has Windows 11, another system LumenStep does not recognize and about 1.8 TB of files that will all be erased."];
    [list setOptions:[NSArray arrayWithObjects:big, wordy, nil] selected:@"big"];
    [list fitWidth:320];
    NSCAssert(NSHeight([list rectForKey:@"wordy"]) > NSHeight([list rectForKey:@"big"]), @"detail wraps");
    // So does a long title: the words that tell two options apart are never cut.
    LMOption *named = [LMOption optionWithKey:@"named" title:@"WDC WD20EZAZ-00L9GB0 Archive Drive · 2 TB" detail:@"Empty."];
    named->icon = big->icon = LMIconDrive;
    [list setOptions:[NSArray arrayWithObjects:big, named, nil] selected:@"big"];
    CGFloat roomy = [list fitWidth:560];
    NSCAssert(NSHeight([list rectForKey:@"named"]) == NSHeight([list rectForKey:@"big"]), @"a title that fits stays one line");
    NSCAssert([list heightForWidth:240] > roomy && NSHeight([list frame]) == roomy, @"measuring does not resize");
    [list fitWidth:240];
    NSCAssert(NSHeight([list rectForKey:@"named"]) > NSHeight([list rectForKey:@"big"]), @"title wraps");
    // A narrow list gives the icon tiles' room to the words.
    [list fitWidth:LMLayoutDetailMin];
    NSCAssert([list showsIcons], @"tiles when there is room");
    CGFloat tiled = [list heightForWidth:300];
    [list fitWidth:LMLayoutDetailMin - 1];
    NSCAssert(![list showsIcons], @"no tiles when narrow");
    named->icon = big->icon = -1;
    NSCAssert([list heightForWidth:300] == tiled, @"a narrow row measures the same with or without an icon");

    // A short list rests at its own height, and its scroller follows the room
    // it has now, not the room it had a moment ago.
    LMOptionPicker *drives = [[LMOptionPicker alloc] initWithFrame:NSMakeRect(0, 0, 420, 400)
        name:@"Drives" searchable:NO compact:NO];
    [drives setOptions:[NSArray arrayWithObjects:big, named, wordy, nil] selected:nil];
    CGFloat rest = [drives restingHeightForWidth:420];
    NSCAssert(rest == [[drives list] heightForWidth:420] && rest < 400, @"resting height");
    NSCAssert(NSWidth([[drives list] frame]) == 420, @"no scroller while everything shows");
    [drives setFrame:NSMakeRect(0, 0, 420, 120)];
    NSCAssert(NSWidth([[drives list] frame]) < 420, @"a scroller when rows are out of sight");
    [drives setFrame:NSMakeRect(0, 0, 420, rest)];
    NSCAssert(NSWidth([[drives list] frame]) == 420, @"the scroller leaves when the list fits again");
    [drives release];

    // Typing offers a match. Return takes it before the page can continue.
    LMOptionPicker *picker = [[LMOptionPicker alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)
        name:@"Cities" searchable:YES compact:YES];
    [picker setTarget:owner changed:@selector(changed:)];
    [picker setOptions:[NSArray arrayWithObjects:big, other, wordy, nil] selected:@"big"];
    NSCAssert(![picker lumenSetupConsumeReturn], @"nothing pending");
    [[picker searchField] setStringValue:@"zurich"];
    [(id)picker controlTextDidChange:nil];
    NSCAssert([[[picker list] options] count] == 1 && [[picker list] candidate] == 0, @"accent-insensitive match offered");
    NSCAssert([[picker selectedKey] isEqual:@"big"], @"offering is not choosing");
    NSUInteger before = owner->changes;
    NSCAssert([picker lumenSetupConsumeReturn] && [[picker selectedKey] isEqual:@"other"]
        && owner->changes == before + 1, @"Return chose the match");
    NSCAssert(![picker lumenSetupConsumeReturn], @"second Return continues");
    [[picker searchField] setStringValue:@"qqq"];
    [(id)picker controlTextDidChange:nil];
    NSCAssert(![[[picker list] options] count] && [[picker selectedKey] isEqual:@"other"], @"no match keeps the choice");
    [[picker searchField] setStringValue:@""];
    [(id)picker controlTextDidChange:nil];
    NSCAssert([[[picker list] options] count] == 3 && [[[picker list] selectedKey] isEqual:@"other"], @"choice restored");

    // A source answers each search itself, and the choice outlives its row.
    LMOptionPicker *towns = [[LMOptionPicker alloc] initWithFrame:NSMakeRect(0, 0, 400, 300)
        name:@"Towns" searchable:YES compact:YES];
    [towns setSource:owner options:@selector(townsFor:) hint:@"Type a town."];
    NSCAssert([[[towns list] options] count] == 1 && ![towns selectedKey], @"suggestions before anything is typed, none chosen");
    [[towns searchField] setStringValue:@" Pen "];
    [(id)towns controlTextDidChange:nil];
    NSCAssert([[[towns list] options] count] == 2 && [[towns list] candidate] == 0 && ![towns selectedKey],
        @"the source's matches, best offered");
    NSCAssert([towns lumenSetupConsumeReturn] && [[towns selectedKey] isEqual:@"pensacola"], @"Return chose the offer");
    [[towns searchField] setStringValue:@""];
    [(id)towns controlTextDidChange:nil];
    NSCAssert([[[towns list] options] count] == 1 && [[towns selectedOption]->title isEqual:@"Pensacola"],
        @"the choice is kept when the list no longer shows it");
    [[towns searchField] setStringValue:@"qqq"];
    [(id)towns controlTextDidChange:nil];
    NSCAssert(![[[towns list] options] count] && [[towns selectedKey] isEqual:@"pensacola"], @"no match keeps the choice");
    [towns choose:[LMOption optionWithKey:@"zone" title:@"Central Time" detail:nil]];
    NSCAssert([[towns selectedOption]->title isEqual:@"Central Time"], @"chosen from outside");
    [towns release];

    // A compact row keeps its note beside the title, or under it when both
    // would not fit. Neither is ever cut.
    LMOptionList *zones = [[LMOptionList alloc] initWithFrame:NSMakeRect(0, 0, 420, 100)];
    [zones setCompact:YES];
    LMOption *eastern = [LMOption optionWithKey:@"east" title:@"Eastern Time" detail:nil];
    eastern->note = @"Same time as New York";
    [zones setOptions:[NSArray arrayWithObjects:eastern, [LMOption optionWithKey:@"plain" title:@"Plain" detail:nil], nil]
        selected:nil];
    NSCAssert([zones heightForWidth:420] == 2 * LMSizeOptionRowCompact, @"side by side when there is room");
    NSCAssert([zones heightForWidth:260] == LMSizeOptionRowCompact + LMSpace2 * 2 + LMTypeBodyHeight + LMTypeLabelHeight,
        @"the note goes under the title when there is not");
    [zones release];

    // Pages keep their actions in place. Return is always the safe action.
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 600)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    LMSetupFlow *flow = [[LMSetupFlow alloc] initWithFrame:NSMakeRect(0, 0, 960, 600) delegate:owner];
    [window setContentView:flow];
    LMSetupPage *first = [LMSetupPage pageWithIdentifier:@"pick" title:@"Choose a drive" message:@"Nothing is erased yet."];
    first->body = [picker retain];
    first->primary = @"Continue"; first->leading = @"Back";
    [flow present:first forward:YES animated:YES];
    NSCAssert(![flow isMoving] && owner->settled == 1, @"first page needs no motion");
    NSRect primaryFrame = [[flow buttonFor:LMSetupActionPrimary] frame];
    NSRect body = [picker frame];
    NSCAssert(NSWidth(body) >= 400 && NSMinX(body) > LMLayoutSetupLead, @"two panes when wide");
    NSCAssert(NSMaxX(primaryFrame) > NSMaxX([[flow buttonFor:LMSetupActionLeading] frame]), @"primary trails");
    // A field's editor keeps the arrows to itself, so from the search field the
    // flow hands them to the list.
    [window makeFirstResponder:[picker searchField]];
    NSUInteger highlighted = [[picker list] candidate];
    BOOL walked = [flow performKeyEquivalent:key(NSDownArrowFunctionKey)] && [[picker list] candidate] != highlighted;
    NSCAssert(walked, @"Down from the search field moves the highlight");
    [window makeFirstResponder:[picker list]];
    highlighted = [[picker list] candidate];
    [flow performKeyEquivalent:key(NSDownArrowFunctionKey)];
    NSCAssert([[picker list] candidate] == highlighted, @"with the keyboard in the list, its arrows are its own");
    LMSetupPage *confirm = [LMSetupPage pageWithIdentifier:@"confirm" title:@"Erase this drive?" message:@"This can't be undone."];
    confirm->tone = LMSetupToneConsequence;
    confirm->primary = @"Erase and Install"; confirm->leading = @"Go Back";
    NSRect target = [flow bodyFrameForPage:confirm];
    NSCAssert(NSWidth(target) > 0 && [picker superview] != nil, @"probing leaves the shown body alone");
    [flow present:confirm forward:YES animated:NO];
    // Forward and back keep their places. The act is the page's one coloured
    // button, and the way back holds the keyboard.
    LMBarButton *act = [flow buttonFor:LMSetupActionPrimary], *back = [flow buttonFor:LMSetupActionLeading];
    BOOL oneRed = [act isDestructive] && ![back isDestructive];
    NSCAssert(oneRed, @"only the act is red");
    BOOL safeReturn = [[back keyEquivalent] isEqual:@"\r"] && ![[act keyEquivalent] length];
    NSCAssert(safeReturn, @"Return is never the destructive action");
    NSCAssert([window firstResponder] == back, @"focus starts on the way back");
    NSCAssert(NSMaxX(primaryFrame) == NSMaxX([act frame]), @"trailing edge is stable");
    // It sits where Continue sat, so it does not answer at once.
    [owner->actions removeAllObjects];
    NSCAssert(![act isEnabled], @"the act waits before it answers");
    [act performClick:nil];
    NSCAssert(![owner->actions count], @"an early click does nothing");
    [flow setBusy:YES];
    [flow setBusy:NO];
    NSCAssert(![act isEnabled], @"a short check does not arm it early");
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:LMTimeConfirmArm / 1000.0 + 0.3]];
    NSCAssert([act isEnabled], @"then it answers");
    [flow performKeyEquivalent:key(27)];
    BOOL escaped = [owner->actions count] == 1 && [[owner->actions lastObject] intValue] == LMSetupActionLeading;
    NSCAssert(escaped, @"Escape takes the way back on a consequence page");
    [flow performKeyEquivalent:key('\r')];
    BOOL returned = [owner->actions count] == 2 && [[owner->actions lastObject] intValue] == LMSetupActionLeading;
    NSCAssert(returned, @"Return takes the way back on a consequence page");
    [act performClick:nil];
    BOOL acted = [owner->actions count] == 3 && [[owner->actions lastObject] intValue] == LMSetupActionPrimary;
    NSCAssert(acted, @"a deliberate click acts");
    // A lasting change that loses nothing is guarded the same way, and keeps
    // the accent: red is only for a loss.
    LMSetupPage *commit = [LMSetupPage pageWithIdentifier:@"commit" title:@"Make room and install?" message:@"Nothing is erased."];
    commit->tone = LMSetupToneCommit;
    commit->primary = @"Make Room and Install"; commit->leading = @"Go Back";
    [flow present:commit forward:YES animated:NO];
    act = [flow buttonFor:LMSetupActionPrimary];
    back = [flow buttonFor:LMSetupActionLeading];
    BOOL noRed = ![act isDestructive] && ![back isDestructive];
    NSCAssert(noRed, @"a commit page has no red");
    BOOL guarded = [[back keyEquivalent] isEqual:@"\r"] && ![[act keyEquivalent] length]
        && [window firstResponder] == back && ![act isEnabled];
    NSCAssert(guarded, @"a commit page keeps the keyboard on the way back and waits before it answers");
    [owner->actions removeAllObjects];
    [act performClick:nil];
    NSCAssert(![owner->actions count], @"an early click commits nothing");
    [flow performKeyEquivalent:key('\r')];
    [flow performKeyEquivalent:key(27)];
    BOOL bothBack = [owner->actions count] == 2 && [[owner->actions objectAtIndex:0] intValue] == LMSetupActionLeading
        && [[owner->actions lastObject] intValue] == LMSetupActionLeading;
    NSCAssert(bothBack, @"Return and Escape take the way back on a commit page");
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:LMTimeConfirmArm / 1000.0 + 0.3]];
    [act performClick:nil];
    BOOL committed = [act isEnabled] && [[owner->actions lastObject] intValue] == LMSetupActionPrimary;
    NSCAssert(committed, @"then a deliberate click commits");
    [flow present:first forward:NO animated:NO];
    NSCAssert([[flow buttonFor:LMSetupActionPrimary] isEnabled] && ![[flow buttonFor:LMSetupActionPrimary] isDestructive],
        @"an ordinary page's way forward is accent and answers at once");
    [owner->actions removeAllObjects];
    [flow performKeyEquivalent:key(27)];
    NSCAssert([[owner->actions lastObject] intValue] == LMSetupActionLeading, @"Escape goes back elsewhere");
    [flow setBusy:YES];
    [owner->actions removeAllObjects];
    [flow performKeyEquivalent:key(27)];
    NSCAssert(![owner->actions count], @"a busy page ignores actions");
    [flow setBusy:NO];
    // Narrow windows use one column and stack actions that cannot share a row.
    [window setContentSize:NSMakeSize(320, 560)];
    [flow setFrame:NSMakeRect(0, 0, 320, 560)];
    NSCAssert(NSMinX([picker frame]) <= LMLayoutPageInset && NSWidth([picker frame]) <= 320, @"one column when narrow");
    LMSetupPage *wide = [LMSetupPage pageWithIdentifier:@"wide" title:@"Install beside Windows 11?" message:@""];
    wide->primary = @"Shrink Windows and Install"; wide->leading = @"Go Back and Change Something";
    wide->tone = LMSetupToneCommit;
    [flow present:wide forward:YES animated:NO];
    NSRect a = [[flow buttonFor:LMSetupActionLeading] frame], b = [[flow buttonFor:LMSetupActionPrimary] frame];
    NSCAssert(NSMinY(b) > NSMinY(a) && NSWidth(a) == NSWidth(b), @"stacked in reading order");

    // The way back looks the same on every page that has one, a stopped page included.
    LMSetupPage *stopped = [LMSetupPage pageWithIdentifier:@"stopped" title:@"Windows isn't fully shut down" message:@""];
    stopped->tone = LMSetupToneStopped;
    stopped->primary = @"Check Again"; stopped->leading = @"Back";
    [flow present:stopped forward:YES animated:NO];
    NSCAssert([[flow buttonFor:LMSetupActionLeading] icon] == LMIconBack, @"back keeps its mark on a stopped page");
    stopped = [LMSetupPage pageWithIdentifier:@"dead-end" title:@"No drive found" message:@""];
    stopped->tone = LMSetupToneStopped;
    stopped->primary = @"Check Again";
    [flow present:stopped forward:YES animated:NO];
    NSCAssert([[flow buttonFor:LMSetupActionLeading] icon] != LMIconBack, @"no mark without a way back");

    // A title that wraps never leaves one word alone on its last line.
    NSFont *titleFont = LMFont(LMTypeTitleSize, YES);
    NSString *joined = [NSString stringWithFormat:@"Share the drive with Windows%C11", (unichar)0x00a0];
    NSCAssert([LMSetupTitle(@"Share the drive with Windows 11", titleFont, LMLayoutSetupLead) isEqual:joined],
        @"the last two words stay together");
    NSCAssert([LMSetupTitle(@"Welcome", titleFont, LMLayoutSetupLead) isEqual:@"Welcome"]
        && [LMSetupTitle(@"Two words", titleFont, LMLayoutSetupLead) isEqual:@"Two words"], @"short titles are left alone");
    NSCAssert([LMSetupTitle(@"Share the drive with Windows 11", titleFont, 40) isEqual:@"Share the drive with Windows 11"],
        @"words too wide to share a line may part");

    // Ready-made bodies keep room for their status line, so showing it moves nothing.
    LMSetupNote *note = [[[LMSetupNote alloc] initWithHeading:@"What to do next" text:@"Try again."] autorelease];
    LMBarButton *save = [note setAction:@"Save Details…" target:owner selector:@selector(changed:)];
    [note setFrame:NSMakeRect(0, 0, 400, 300)];
    NSRect saveFrame = [save frame];
    [note setStatus:@"Saved to Documents" attention:NO];
    NSCAssert(NSEqualRects(saveFrame, [save frame]) && NSWidth(saveFrame) <= 400, @"a status moves nothing");
    [note setWaiting:@"Saving…"];
    [note setStatus:@"That place is full." attention:YES];
    LMSetupChooser *chooser = [[[LMSetupChooser alloc] initWithName:@"Copies" searchable:NO compact:NO] autorelease];
    [chooser setFrame:NSMakeRect(0, 0, 400, 400)];
    [chooser setOptions:[NSArray arrayWithObjects:
        [LMOption optionWithKey:@"a" title:@"Today" detail:@"Before an update"],
        [LMOption optionWithKey:@"b" title:@"Yesterday" detail:nil], nil] selected:nil];
    NSRect listFrame = [[chooser picker] frame];
    NSCAssert(NSHeight(listFrame) < 400 && ![[chooser picker] selectedKey], @"a short list is as tall as its rows, with nothing chosen");
    [chooser setCaption:@"Choose a copy to continue." attention:YES];
    NSCAssert(NSEqualRects(listFrame, [[chooser picker] frame]), @"a caption moves nothing");
    [chooser setWaiting:@"Looking…"];
    NSCAssert([[chooser picker] isHidden] && ![chooser lumenSetupConsumeReturn], @"a wait takes the list's place");
    [chooser setWaiting:nil];
    NSCAssert(![[chooser picker] isHidden], @"and gives it back");

    // A helper's reports arrive whole and in order. Anything that is not a report is ignored.
    Listener *listener = [[Listener new] autorelease];
    runHelper(listener, @"printf '{\"event\":\"one\"}\\nnot a report\\n[1]\\n{\"event\":'; sleep 0.2; "
        @"printf '\"two\",\"n\":2}\\n{\"event\":\"last\"}'; exit 3", nil);
    NSCAssert([listener->reports count] == 3 && listener->status == 3, @"three reports and the exit status");
    NSCAssert([[[listener->reports objectAtIndex:1] objectForKey:@"n"] intValue] == 2
        && [[[listener->reports lastObject] objectForKey:@"event"] isEqual:@"last"], @"split and unterminated lines are joined");
    // Input reaches the helper on standard input and nowhere else.
    runHelper(listener, @"read secret; printf '{\"event\":\"got\",\"length\":%s}\\n' \"${#secret}\"",
        [@"tide pool 42\n" dataUsingEncoding:NSUTF8StringEncoding]);
    NSCAssert([[[listener->reports lastObject] objectForKey:@"length"] intValue] == 12, @"input arrives");
    LMHelper *missing = [[[LMHelper alloc] initWithName:@"missing" delegate:listener] autorelease];
    BOOL began = [missing launch:[NSArray arrayWithObject:@"/nonexistent/helper"] input:nil];
    NSCAssert(!began && ![missing isRunning], @"a helper that is not there does not start");
    setenv("LUMEN_TEST_HELPER", "/tmp/stand-in", 1);
    NSArray *standard = [NSArray arrayWithObjects:@"/usr/bin/sudo", @"-n", @"/usr/lib/real", nil];
    NSArray *stood = [LMHelper commandFromEnvironment:"LUMEN_TEST_HELPER" standard:standard action:@"probe"];
    NSArray *expected = [NSArray arrayWithObjects:@"/tmp/stand-in", @"probe", nil];
    NSCAssert([stood isEqual:expected], @"a stand-in replaces the whole command");
    unsetenv("LUMEN_TEST_HELPER");
    stood = [LMHelper commandFromEnvironment:"LUMEN_TEST_HELPER" standard:standard action:@"probe"];
    NSCAssert([stood count] == 4, @"the standard command otherwise");

    [flow release]; [window release]; [picker release]; [list release]; [owner release];
    [pool drain];
    printf("LumenKit setup options, picker, wrapping, pages, bodies, actions, helpers and compact layout passed\n");
    return 0;
}

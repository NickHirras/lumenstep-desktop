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

// What a flow is made of, to measure it.
@interface LMSetupFlow (Checks)
- (void)lmFollowFocus:(NSNotification *)note;
@end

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

// Everything a page shows is whole and in reach at one window size: the actions
// inside the window with their whole labels, and the words and the body inside
// what the page shows or scrolls to, above the actions.
static void checkWhole(LMSetupFlow *flow, NSString *where) {
    CGFloat top = NSHeight([flow bounds]);
    for (int i = 0; i < 3; i++) {
        LMBarButton *button = [flow buttonFor:i];
        if ([button isHidden]) continue;
        NSRect frame = [button frame];
        NSCAssert(NSContainsRect([flow bounds], frame), @"%@: action %d is in the window: %@", where, i, NSStringFromRect(frame));
        NSCAssert(NSWidth(frame) >= [button fittingSize].width, @"%@: “%@” shows its whole label", where, [button title]);
        NSCAssert(NSHeight(frame) >= [[button font] boundingRectForFont].size.height * 0.8, @"%@: and is tall enough for it", where);
        top = MIN(top, NSMinY(frame));
    }
    LMSetupSheet *sheet = flow->current;
    NSView *content = sheet->content;
    NSRect seen = [flow convertRect:[sheet->scroll bounds] fromView:sheet->scroll];
    NSCAssert(NSMaxY(seen) <= top, @"%@: the page ends above the actions", where);
    NSCAssert([sheet->scroll hasVerticalScroller] == [sheet scrolls], @"%@: what goes on below has a scroller", where);
    NSCAssert(!(!NSIsEmptyRect([flow->emblem frame]) && ![flow->emblem isHidden] && [sheet scrolls]),
        @"%@: the symbol does not lie over a page that scrolls", where);
    NSMutableArray *parts = [NSMutableArray arrayWithObjects:sheet->heading, sheet->explanation, nil];
    if (sheet->page->body) {
        [parts addObject:sheet->page->body];
        for (NSView *view in [sheet->page->body subviews]) if (![view isHidden]) [parts addObject:view];
    }
    for (NSView *view in parts) {
        if ([view isHidden]) continue;
        NSRect frame = [content convertRect:[view bounds] fromView:view];
        NSCAssert(NSContainsRect([content bounds], frame), @"%@: %@ %@ is on the page %@", where, [view class],
            NSStringFromRect(frame), NSStringFromRect([content bounds]));
        if (![view isKindOfClass:[NSTextField class]] || [(NSTextField *)view isEditable]) continue;
        NSTextField *label = (NSTextField *)view;
        CGFloat words = LMSetupTextHeight([label stringValue], [label font], NSWidth(frame));
        NSCAssert(NSHeight(frame) >= words, @"%@: “%@” is whole", where, [label stringValue]);
    }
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
    CGFloat iconHeight = [list heightForWidth:LMLayoutDetailMin];
    named->icon = big->icon = -1;
    named->image = [[NSImage alloc] initWithSize:NSMakeSize(40,20)];
    big->image = [[NSImage alloc] initWithSize:NSMakeSize(20,40)];
    NSCAssert([list heightForWidth:LMLayoutDetailMin] == iconHeight, @"pictures have the same place as icons");
    NSCAssert([list heightForWidth:300] == tiled, @"narrow rows give picture space to text");
    [named->image release]; named->image = nil;
    [big->image release]; big->image = nil;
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
    [note setHeading:@"Connected" text:@"alex@example.com\nalex@work.example"];
    NSCAssert(NSMinY([save frame]) > NSMinY(saveFrame) && NSMaxY([save frame]) < 300, @"new words move the action below them");
    [note setHeading:nil text:nil];
    NSCAssert(NSMinY([save frame]) == 0, @"with no words the action leads");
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
    // Where two lines do not hold the sentence, it is shown whole and the list gives up the room.
    [chooser setFrame:NSMakeRect(0, 0, 280, 150)];
    [chooser setCaption:nil attention:NO];
    [chooser arrange];
    CGFloat short_ = NSHeight([[chooser picker] frame]);
    [chooser setCaption:@"This account isn't allowed to join Wi-Fi networks on this computer. Skip this for now, "
        @"or ask the person who set this computer up to let you." attention:YES];
    NSCAssert(NSHeight([[chooser picker] frame]) < short_, @"a long caption in a narrow pane takes its room from the list");
    [chooser setFrame:NSMakeRect(0, 0, 400, 400)];
    [chooser setCaption:@"Choose a copy to continue." attention:YES];
    [chooser arrange];
    NSCAssert(NSEqualRects(listFrame, [[chooser picker] frame]), @"and gives it back");
    [chooser setWaiting:@"Looking…"];
    NSCAssert([[chooser picker] isHidden] && ![chooser lumenSetupConsumeReturn], @"a wait takes the list's place");
    [chooser setWaiting:nil];
    NSCAssert(![[chooser picker] isHidden], @"and gives it back");

    // A grid of pictures is one radio group. Its tiles shrink before a narrow page drops below five across.
    NSMutableArray *faces = [NSMutableArray array];
    NSArray *spoken = [NSArray arrayWithObjects:@"Alex", @"Orange cat", @"Spotted dog", @"Red fox", @"Brown owl",
        @"Potted plant", @"Golden sunflower", nil];
    for (NSString *name in spoken) {
        LMOption *face = [LMOption optionWithKey:[name lowercaseString] title:name detail:nil];
        if ([faces count]) {
            face->image = [[NSImage alloc] initWithSize:NSMakeSize(64, 48)];
            [face->image lockFocus]; [[NSColor orangeColor] setFill]; NSRectFill(NSMakeRect(0, 0, 64, 48)); [face->image unlockFocus];
        } else {
            face->note = @"A";
        }
        [faces addObject:face];
    }
    LMOptionGrid *grid = [[[LMOptionGrid alloc] initWithFrame:NSZeroRect] autorelease];
    [grid setName:@"Pictures"];
    NSWindow *album = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 600, 400) styleMask:NSTitledWindowMask
        backing:NSBackingStoreBuffered defer:NO] autorelease];
    [[album contentView] addSubview:grid];
    [grid setTarget:owner changed:@selector(changed:) activated:NULL];
    [grid setOptions:faces selected:@"alex"];
    owner->changes = 0;
    CGFloat gridHeight = [grid fitWidth:560];
    NSCAssert([grid columns] == 5 && gridHeight == 2 * LMSizeOptionTile + LMSpace3 && NSHeight([grid frame]) == gridHeight,
        @"full-size tiles, as many as fit");
    NSCAssert([[grid selectedKey] isEqual:@"alex"] && !owner->changes, @"the starting choice is not a change");
    NSCAssert(NSMinX([grid rectForRow:1]) > NSMinX([grid rectForRow:0]) && NSMinY([grid rectForRow:5]) > NSMinY([grid rectForRow:0])
        && NSMinX([grid rectForRow:5]) == NSMinX([grid rectForRow:0]), @"tiles run across, then down");
    [grid keyDown:key(NSRightArrowFunctionKey)];
    NSCAssert([[grid selectedKey] isEqual:@"orange cat"] && owner->changes == 1, @"the choice follows an arrow across");
    [grid keyDown:key(NSDownArrowFunctionKey)];
    NSCAssert([[grid selectedKey] isEqual:@"golden sunflower"] && owner->changes == 2, @"and an arrow down");
    [grid keyDown:key(NSDownArrowFunctionKey)];
    NSCAssert([[grid selectedKey] isEqual:@"golden sunflower"] && owner->changes == 2, @"the last row is the end");
    NSCAssert([grid selectRow:0] && [[grid selectedOption]->note isEqual:@"A"] && owner->changes == 3, @"back to the initial");
    NSCAssert(![grid selectRow:99] && [[grid selectedKey] isEqual:@"alex"], @"a radio group keeps its choice");
    NSCAssert([[grid lumenAccessibilityLabelAtIndex:2] isEqual:@"Spotted dog"]
        && [[grid accessibilityLabel] isEqual:@"Pictures"], @"each picture has a spoken name");
    [grid fitWidth:312];
    NSCAssert([grid columns] == 5 && NSWidth([grid rectForRow:0]) >= LMSizeOptionTileMin
        && NSWidth([grid rectForRow:0]) < LMSizeOptionTile && NSMaxX([grid rectForRow:4]) <= 312,
        @"five smaller tiles across a narrow page");
    [grid fitWidth:240];
    NSCAssert([grid columns] == 3 && NSWidth([grid rectForRow:0]) >= LMSizeOptionTileMin
        && NSMaxX([grid rectForRow:2]) <= 240, @"fewer only when five cannot fit");
    NSImage *rendered = [[[NSImage alloc] initWithSize:[grid bounds].size] autorelease];
    [rendered lockFocus]; [grid drawRect:[grid bounds]]; [rendered unlockFocus];

    LMSetupGallery *gallery = [[[LMSetupGallery alloc] initWithName:@"Pictures"] autorelease];
    LMBarButton *pick = [gallery setAction:@"Choose a File…" target:owner selector:@selector(changed:)];
    [gallery setFrame:NSMakeRect(0, 0, 560, 400)];
    [gallery setOptions:faces selected:@"alex"];
    NSRect pickFrame = [pick frame], gridFrame = [[gallery grid] frame];
    NSCAssert(NSHeight(gridFrame) == gridHeight && NSMinY(pickFrame) > gridHeight && NSMaxY(pickFrame) < 400
        && ![[[gallery grid] enclosingScrollView] hasVerticalScroller], @"pictures that fit do not scroll");
    [gallery setCaption:@"That file isn't a picture." attention:YES];
    NSCAssert(NSEqualRects(pickFrame, [pick frame]) && NSEqualRects(gridFrame, [[gallery grid] frame]), @"a caption moves nothing");
    [gallery setFrame:NSMakeRect(0, 0, 288, 200)];
    NSCAssert([[[gallery grid] enclosingScrollView] hasVerticalScroller] && NSMaxY([pick frame]) < 200
        && [[gallery grid] columns] >= 3, @"a short page scrolls the pictures and keeps the action in view");
    // Shift+Tab leaves pictures that scroll. The clip view around them would hand focus straight back.
    LMBarButton *wayBack = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 300, 80, 32)] autorelease];
    [wayBack setTitle:@"Back"];
    [[album contentView] addSubview:wayBack];
    [[album contentView] addSubview:gallery];
    [album recalculateKeyViewLoop];
    [album makeFirstResponder:[gallery grid]];
    [album selectKeyViewPrecedingView:[gallery grid]];
    NSCAssert([album firstResponder] != [gallery grid] && [[gallery grid] previousValidKeyView] != [gallery grid]
        && ![[gallery grid] isDescendantOf:[[gallery grid] previousValidKeyView]],
        @"Shift+Tab leaves a grid inside a scroll view");
    [album makeFirstResponder:[gallery grid]];
    [album selectKeyViewFollowingView:[gallery grid]];
    NSCAssert([album firstResponder] == pick, @"Tab goes from the pictures to their action");
    // A second action sits beside the first while both fit, and Tab reaches them in reading order.
    [gallery setFrame:NSMakeRect(0, 0, 560, 400)];
    NSRect alone = [pick frame], captionAlone = NSZeroRect;
    for (NSView *view in [gallery subviews])
        if ([view isKindOfClass:[NSTextField class]]) captionAlone = [view frame];
    LMBarButton *photo = [gallery setSecondAction:@"Take a Photo…" target:owner selector:@selector(changed:)];
    NSCAssert(NSEqualRects(alone, [pick frame]) && NSMinY([photo frame]) == NSMinY(alone)
        && NSMinX([photo frame]) == NSMaxX(alone) + LMSpace2 && NSMaxX([photo frame]) <= 560
        && NSHeight([[gallery grid] frame]) == gridHeight, @"two actions share a row, and the first keeps its place");
    for (NSView *view in [gallery subviews])
        if ([view isKindOfClass:[NSTextField class]])
            NSCAssert(NSEqualRects(captionAlone, [view frame]), @"a second action in the same row moves nothing");
    [album recalculateKeyViewLoop];
    [album makeFirstResponder:[gallery grid]];
    [album selectKeyViewFollowingView:[gallery grid]];
    NSCAssert([album firstResponder] == pick, @"Tab goes to the first action");
    [album selectKeyViewFollowingView:pick];
    NSCAssert([album firstResponder] == photo, @"then to the second");
    // On a narrow page both keep their whole words: too wide for one row, they stack at full width.
    [gallery setFrame:NSMakeRect(0, 0, 288, 420)];
    BOOL together = NSMinY([photo frame]) == NSMinY([pick frame]);
    NSCAssert(together ? NSMaxX([photo frame]) <= 288 && NSMinX([photo frame]) >= NSMaxX([pick frame]) + LMSpace2
        : NSMinY([photo frame]) == NSMaxY([pick frame]) + LMSpace2 && NSWidth([pick frame]) == 288 && NSWidth([photo frame]) == 288,
        @"at 288 the actions share the row or stack, and never overlap or leave the page");
    NSCAssert(NSWidth([pick frame]) >= ceil([pick fittingSize].width) && NSWidth([photo frame]) >= ceil([photo fittingSize].width),
        @"neither label is cut short");
    [gallery setFrame:NSMakeRect(0, 0, 200, 420)];
    NSCAssert(NSMinY([photo frame]) == NSMaxY([pick frame]) + LMSpace2 && NSWidth([pick frame]) == 200
        && NSWidth([photo frame]) == 200 && NSMaxY([photo frame]) < 420
        && NSMaxY([[[gallery grid] enclosingScrollView] frame]) <= NSMinY([pick frame]), @"too narrow for a row, they stack under the pictures");
    // Taking the second away puts the page back as it was.
    [gallery setFrame:NSMakeRect(0, 0, 560, 400)];
    NSCAssert(![gallery setSecondAction:nil target:nil selector:NULL] && NSEqualRects(alone, [pick frame])
        && [photo superview] == nil, @"without its second action the gallery is as before");
    [gallery removeFromSuperview];
    [wayBack removeFromSuperview];

    // Something to read before answering: the text scrolls and the choice below keeps its full height.
    NSMutableString *long_ = [NSMutableString string];
    for (int i = 0; i < 60; i++) [long_ appendFormat:@"Line %d of the report\n", i];
    LMSetupDocument *document = [[[LMSetupDocument alloc] initWithName:@"Send the report?" text:long_] autorelease];
    [document setFrame:NSMakeRect(0, 0, 560, 400)];
    [document setOptions:[NSArray arrayWithObjects:
        [LMOption optionWithKey:@"no" title:@"Don't send" detail:nil],
        [LMOption optionWithKey:@"yes" title:@"Send this report" detail:nil], nil] selected:@"no"];
    NSRect choiceFrame = [[document list] frame];
    NSScrollView *reading = nil;
    for (NSView *view in [document subviews]) if ([view isKindOfClass:[NSScrollView class]]) reading = (NSScrollView *)view;
    NSCAssert(NSHeight(choiceFrame) >= 2 * LMSizeOptionRow && NSMaxY(choiceFrame) < 400
        && NSMinY(choiceFrame) > NSMaxY([reading frame]), @"the choice sits whole under the text");
    NSCAssert([[document text] isEqual:long_] && [[[document list] selectedKey] isEqual:@"no"]
        && NSHeight([[reading documentView] frame]) > NSHeight([reading frame]), @"all of the text is there to scroll");
    [document setCaption:@"Sent. Thank you." attention:NO];
    NSCAssert(NSEqualRects(choiceFrame, [[document list] frame]), @"a caption moves nothing");
    [document setFrame:NSMakeRect(0, 0, 288, 300)];
    NSCAssert(NSMaxY([[document list] frame]) <= 300 && NSHeight([reading frame]) >= LMSizeOptionRow, @"both fit a narrow page");

    // In one column a text to read asks for its room, and the symbol gives way
    // to it. A list asks for nothing more, so its symbol stays.
    NSString *asking = @"This report lists what this computer is made of and which parts LumenStep recognized, with no "
        @"names or serial numbers. If you choose Send, it goes to the LumenStep project through a Google form.";
    LMSetupPage *reportPage = [LMSetupPage pageWithIdentifier:@"report" title:@"Help LumenStep work on more computers"
        message:asking];
    reportPage->body = [document retain];
    reportPage->primary = @"Continue"; reportPage->leading = @"Back";
    LMSetupPage *listPage = [LMSetupPage pageWithIdentifier:@"list" title:@"Help LumenStep work on more computers"
        message:asking];
    listPage->body = [chooser retain];
    listPage->primary = @"Continue"; listPage->leading = @"Back";
    NSView *symbol = nil;
    for (NSView *view in [flow subviews]) if ([view isKindOfClass:[LMSetupEmblem class]]) symbol = view;
    NSTextView *words = [reading documentView];
    CGFloat line = [[words layoutManager] defaultLineHeightForFont:[words font]];
    [window setContentSize:NSMakeSize(360, 640)];
    [flow setFrame:NSMakeRect(0, 0, 360, 640)];
    [flow present:listPage forward:YES animated:NO];
    NSCAssert(symbol && ![symbol isHidden], @"a list keeps the symbol at 360 by 640");
    [flow present:reportPage forward:YES animated:NO];
    CGFloat shown = [reading contentSize].height - 2 * LMSpace3;
    NSCAssert([symbol isHidden] && shown >= 7 * line, @"a text has the symbol's room: seven lines at 360 by 640");
    NSCAssert(NSHeight([[document list] frame]) >= 2 * LMSizeOptionRow, @"with its choice in full rows");
    for (NSValue *size in [NSArray arrayWithObjects:[NSValue valueWithSize:NSMakeSize(360, 640)],
            [NSValue valueWithSize:NSMakeSize(LMLayoutCompactMin, LMLayoutSetupMinHeight)], nil]) {
        [window setContentSize:[size sizeValue]];
        [flow setFrame:NSMakeRect(0, 0, [size sizeValue].width, [size sizeValue].height)];
        [document setCaption:@"Sending…" attention:NO];
        CGFloat floor = NSMinY([flow convertRect:[[flow buttonFor:LMSetupActionPrimary] bounds]
            fromView:[flow buttonFor:LMSetupActionPrimary]]);
        for (NSView *part in [document subviews]) {
            NSRect placed = [flow convertRect:[part bounds] fromView:part];
            BOOL inside = NSMaxY(placed) <= NSHeight([document frame]) + NSMinY([flow convertRect:[document bounds] fromView:document])
                && NSMaxY(placed) <= floor && NSMinX(placed) >= 0 && NSMaxX(placed) <= [size sizeValue].width;
            NSCAssert(inside, @"every part of the page is inside it, above the actions");
        }
        shown = [reading contentSize].height - 2 * LMSpace3;
        NSCAssert(shown >= 2 * line, @"and the text keeps lines to read at the smallest window");
    }
    NSCAssert(NSHeight([[document list] frame]) == 2 * LMSizeOptionRowCompact, @"the choice takes compact rows when short of room");
    [window setContentSize:NSMakeSize(360, 900)];
    [flow setFrame:NSMakeRect(0, 0, 360, 900)];
    NSCAssert(![symbol isHidden] && NSHeight([[document list] frame]) >= 2 * LMSizeOptionRow,
        @"with room for both, the symbol and the full rows are back");

    // Large text and small windows: nothing is cut off and every action is in reach.
    LMSetupNote *said = [[[LMSetupNote alloc] initWithHeading:@"What to do next"
        text:@"Start Windows, choose Restart, and start from the USB drive again. Your files stay as they are."] autorelease];
    [said setAction:@"Save Details…" target:owner selector:@selector(changed:)];
    [said setStatus:@"The details could not be saved there. Choose another place, such as the USB drive." attention:YES];
    LMSetupChooser *places = [[[LMSetupChooser alloc] initWithName:@"Town" searchable:YES compact:YES] autorelease];
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 30; i++) {
        LMOption *town = [LMOption optionWithKey:[NSString stringWithFormat:@"%d", i]
            title:[NSString stringWithFormat:@"Saint Bartholomew upon the River %d, Territory", i] detail:nil];
        town->note = @"2:05 PM";
        [many addObject:town];
    }
    [places setOptions:many selected:@"0"];
    [places setCaption:@"Choose the nearest town. The clock follows it." attention:NO];
    LMSetupGallery *portraits = [[[LMSetupGallery alloc] initWithName:@"Your picture"] autorelease];
    NSMutableArray *tiles = [NSMutableArray array];
    for (int i = 0; i < 12; i++) [tiles addObject:[LMOption optionWithKey:[NSString stringWithFormat:@"%d", i] title:@"Picture" detail:nil]];
    [portraits setOptions:tiles selected:@"0"];
    [portraits setAction:@"Choose a File…" target:owner selector:@selector(changed:)];
    [portraits setSecondAction:@"Take a Photo…" target:owner selector:@selector(changed:)];
    [portraits setCaption:@"This picture is shown when you sign in." attention:NO];
    NSArray *bodies = [NSArray arrayWithObjects:said, places, portraits, document, chooser, [NSNull null], nil];
    NSSize sizes[] = { { LMLayoutCompactMin, LMLayoutSetupMinHeight }, { 480, LMLayoutSetupMinHeight },
        { 800, LMLayoutSetupMinHeight }, { LMLayoutSetupWidth, LMLayoutSetupHeight }, { 1600, 1000 } };
    double scales[] = { 1, 1.25, 1.5, 2 };
    int scrolled = 0;
    for (size_t n = 0; n < sizeof scales / sizeof *scales; n++) {
        double scale = scales[n];
        [[NSUserDefaults standardUserDefaults] setDouble:scale forKey:@"LumenTextScale"];
        for (id body in bodies) for (size_t i = 0; i < sizeof sizes / sizeof *sizes; i++) {
            LMSetupPage *each = [LMSetupPage pageWithIdentifier:@"each" title:@"Make room for LumenStep beside Windows 11?"
                message:asking];
            if (body != [NSNull null]) each->body = [body retain];
            each->icon = LMIconDrive;
            each->primary = @"Make Room and Install"; each->leading = @"Go Back"; each->secondary = @"Set Up for Someone Else";
            [window setContentSize:sizes[i]];
            [flow setFrame:NSMakeRect(0, 0, sizes[i].width, sizes[i].height)];
            [flow present:each forward:YES animated:NO];
            checkWhole(flow, [NSString stringWithFormat:@"%@ at %g × %g by %g", [body class], scale, sizes[i].width, sizes[i].height]);
            if ([flow->current scrolls]) scrolled++;
            else NSCAssert(scale < 2 || i, @"twice the size cannot all fit the smallest window");
        }
    }
    NSCAssert(scrolled, @"some pages scrolled");

    // Large text is larger, and a page's words, rows and buttons grow together.
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    LMSetupPage *big_ = [LMSetupPage pageWithIdentifier:@"big" title:@"Choose a drive" message:@"Nothing is erased yet."];
    said = [[[LMSetupNote alloc] initWithHeading:@"What to do next" text:asking] autorelease];
    LMBarButton *details = [said setAction:@"Save Details…" target:owner selector:@selector(changed:)];
    big_->body = [said retain];
    big_->primary = @"Continue"; big_->leading = @"Back";
    [window setContentSize:NSMakeSize(480, LMLayoutSetupMinHeight)];
    [flow setFrame:NSMakeRect(0, 0, 480, LMLayoutSetupMinHeight)];
    [flow present:big_ forward:YES animated:NO];
    NSCAssert([[flow->current->heading font] pointSize] == 2 * LMTypeTitleSize
        && [[flow->current->explanation font] pointSize] == 2 * LMTypeBodySize
        && [[[flow buttonFor:LMSetupActionPrimary] font] pointSize] == 2 * LMTypeActionSize, @"twice the size");
    // The page starts at its start. The keyboard is never out of sight, and Tab brings the page along.
    NSScrollView *paper = flow->current->scroll;
    [flow lmFollowFocus:[NSNotification notificationWithName:NSWindowDidUpdateNotification object:window]];
    NSCAssert([flow->current scrolls] && NSMinY([paper documentVisibleRect]) == 0, @"a page starts at its start");
    NSRect at = [flow->current->content convertRect:[details bounds] fromView:details];
    NSCAssert(NSMaxY(at) > NSMaxY([paper documentVisibleRect]), @"the button starts out of sight");
    [window makeFirstResponder:details];
    [flow lmFollowFocus:[NSNotification notificationWithName:NSWindowDidUpdateNotification object:window]];
    NSCAssert([window firstResponder] == details && NSContainsRect([paper documentVisibleRect], at), @"the page follows the keyboard");
    // With nothing on the page to focus, its keys read it.
    [flow keyDown:key(NSHomeFunctionKey)];
    NSCAssert(NSMinY([paper documentVisibleRect]) == 0, @"Home goes to the start");
    [flow keyDown:key(NSPageDownFunctionKey)];
    CGFloat paged = NSMinY([paper documentVisibleRect]);
    [flow keyDown:key(NSEndFunctionKey)];
    NSCAssert(paged > 0 && NSMaxY([paper documentVisibleRect]) == NSHeight([flow->current->content frame]), @"and End to its end");
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"LumenTextScale"];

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
    printf("LumenKit setup options, picker, picture grid, wrapping, pages, bodies, actions, helpers, compact layout and large text passed\n");
    return 0;
}

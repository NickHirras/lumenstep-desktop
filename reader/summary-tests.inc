// SPDX-License-Identifier: GPL-3.0-or-later
// Private article summaries, against the stand-in model of desktop/local_summarize.py.
// reader/test.sh names the fixture and the session folder before launch, because
// a task inherits the environment this process started with.
#import "LRWindow.h"

// Runs the app until the test holds, for at most six seconds.
#define LRWaitUntil(test) ({ \
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6]; \
    while (!(test) && [deadline timeIntervalSinceNow] > 0) \
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]]; \
    (test); })
// Counts running helpers, so a cancelled one cannot linger unnoticed.
static NSUInteger LRSummaryHelpers(void) {
    NSUInteger count = 0;
    for (NSString *pid in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/proc" error:NULL]) {
        if (![pid intValue]) continue;
        NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithFormat:@"/proc/%@/cmdline",pid]];
        NSString *command = [[[NSString alloc] initWithData:data ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease];
        if ([command rangeOfString:@"local_summarize.py"].location != NSNotFound) count++;
    }
    return count;
}
static void LRSummaryFixture(NSString *json) {
    [json writeToFile:[NSString stringWithUTF8String:getenv("LUMEN_LOCAL_SUMMARIZE_FIXTURE")]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

@interface LRReaderController (SummaryTests)
- (void)exerciseSummaries;
@end
@implementation LRReaderController (SummaryTests)
- (BOOL)waitForSummary:(LMSummaryState)state {
    return LRWaitUntil([summaryCard state] == state);
}
- (BOOL)summaryGone {
    return ![summaryCard isShown] && [summaryCard isHidden] && ![summaryCard summary] &&
        LRWaitUntil(LRSummaryHelpers() == 0);
}
- (BOOL)summaryOffers:(NSString *)titles {
    NSMutableArray *found = [NSMutableArray array];
    for (NSButton *button in [summaryCard visibleButtons])
        if (![button isHidden] && [button isEnabled] && !NSIsEmptyRect([button visibleRect])) [found addObject:[button title]];
    return [[found componentsJoinedByString:@"|"] isEqual:titles];
}
- (void)pressSummaryKey:(NSString *)key modifiers:(NSUInteger)modifiers {
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:modifiers timestamp:0
        windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
- (void)exerciseSummaries {
    const char *run = getenv("LUMEN_RUN");
    if (!run || !getenv("LUMEN_LOCAL_SUMMARIZE_FIXTURE")) { check(NO,@"The summary fixture is named"); return; }
    NSString *lock = [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"locked"];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *ready = @"{\"bullets\":[\"The survey counted terns at first light.\",\"Dunes were mapped again.\",\"Volunteers meet on Friday.\"]}";
    NSString *slow = @"{\"delay_ms\":60000}";
    NSUInteger chord = NSControlKeyMask|NSShiftKeyMask;

    [self dismissBanner:nil];
    [window setContentSize:NSMakeSize(1280,720)];
    [self choose:[NSNumber numberWithInt:LRFilterAll]];
    [self selectArticleAtIndex:0];
    [self drainLayout];
    LRArticle *article = [self selectedArticle];
    NSMutableString *story = [NSMutableString string];
    for (int i=0;i<80;i++) [story appendFormat:@"<p>Survey %d. At first light we counted the terns and mapped the dunes.</p>",i];
    [article setContentHTML:story];
    [self reload];
    [articleTextView scrollPoint:NSMakePoint(0,360)];
    CGFloat y = NSMinY([articleTextView visibleRect]);
    NSRect frame = [articleScroll frame];

    // A result, from the keyboard.
    LRSummaryFixture([ready stringByReplacingOccurrencesOfString:@"{" withString:@"{\"delay_ms\":300,"]);
    [self pressSummaryKey:@"S" modifiers:chord];
    check([summaryCard state]==LMSummaryWorking && [[summaryCard message] isEqual:@"Summarizing on this device…"] &&
        [self summaryOffers:@"Stop"],@"Ctrl+Shift+S shows work on this device with Stop");
    check([self waitForSummary:LMSummaryReady] &&
        [[summaryCard message] isEqual:@"Summary · On this device (Qwen 3 · 4B)"] &&
        [[[summaryCard summary] componentsSeparatedByString:@"\n"] count]==3,
        @"The card names the device and model above three points");
    check([self summaryOffers:@"Copy Summary|Dismiss"] && ![summaryCard isHidden] &&
        NSMaxY([summaryCard frame])<=NSMinY([articleScroll frame]) && NSMinY([summaryCard frame])>=NSMinY(frame) &&
        fabs(NSMinY([articleTextView visibleRect])-y)<2,@"The card sits above the article, which keeps its place");
    [window makeFirstResponder:articleTextView];
    NSMutableArray *order = [NSMutableArray array];
    NSView *stop = articleTextView;
    for (int i=0;i<4 && (stop=[stop nextValidKeyView]);i++) [order addObject:stop];
    NSArray *buttons = [summaryCard visibleButtons];
    check([order count]==4 && [[order objectAtIndex:0] isKindOfClass:[NSTextView class]] &&
        [[order objectAtIndex:0] isDescendantOf:summaryCard] && [order objectAtIndex:1]==[buttons objectAtIndex:0] &&
        [order objectAtIndex:2]==[buttons objectAtIndex:1] && ![[order objectAtIndex:3] isDescendantOf:summaryCard],
        @"Tab goes from the article through the card and out again");
    [[buttons objectAtIndex:0] performClick:nil];
    check([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] isEqual:
        @"• The survey counted terns at first light.\n• Dunes were mapped again.\n• Volunteers meet on Friday."],
        @"Copy Summary copies plain text");
    [window makeFirstResponder:[buttons objectAtIndex:1]];
    [[buttons objectAtIndex:1] performClick:nil];
    check([self summaryGone] && NSEqualRects(frame,[articleScroll frame]) && [window firstResponder]==articleTextView &&
        fabs(NSMinY([articleTextView visibleRect])-y)<2,@"Dismiss restores the article, its place and the keyboard");

    // Reading themes, text size, one pane and Reading Mode.
    LRSummaryFixture(ready);
    check(![summarize isHidden] && ![copyLink isHidden] && NSMaxX([copyLink frame])<=NSMaxX([surface bounds]),
        @"The article bar has room for Summarize beside the earlier actions");
    [summarize performClick:nil];
    check([self waitForSummary:LMSummaryReady],@"The Summarize button starts a summary");
    [self setThemeSepia:nil];
    LMPalette paper = [self summaryPalette];
    check(paper.ink==[LRHTMLRenderer paletteForTheme:LRThemeSepia].ink && [summaryCard state]==LMSummaryReady,
        @"The card follows the reading theme");
    [self setThemeAuto:nil];
    [self toggleReadingMode:nil]; [self drainLayout];
    check([summaryCard isShown] && ![summaryCard isHidden],@"Reading Mode keeps the summary");
    [self toggleReadingMode:nil]; [self drainLayout];
    [self showDetail:nil];
    [window setContentSize:NSMakeSize(320,460)];
    check(![summaryCard isHidden] && NSMinX([summaryCard frame])>=0 && NSMaxX([summaryCard frame])<=320 &&
        NSMaxY([summaryCard frame])<=NSMinY([articleScroll frame]) && NSHeight([articleScroll frame])>=80,
        @"One narrow pane holds the card and the article");
    [window setContentSize:NSMakeSize(1280,720)];
    [self pressSummaryKey:@"\033" modifiers:0];
    check([self summaryGone] && [self selectedArticle]==article,@"Escape removes the card and keeps the article");

    // Moving on ends the work and forgets the text.
    [self summarizeArticle:nil];
    check([self waitForSummary:LMSummaryReady],@"Another summary is ready");
    [self selectNextArticle:nil];
    check([self summaryGone],@"Another article removes the summary");
    LRSummaryFixture(slow);
    [self summarizeArticle:nil];
    check(LRWaitUntil(LRSummaryHelpers() == 1),@"A slow summary is running");
    [[[summaryCard visibleButtons] objectAtIndex:0] performClick:nil];
    check([self summaryGone],@"Stop ends the helper");
    [self summarizeArticle:nil];
    [self choose:[store feedWithId:[article feedId]]];
    check([self summaryGone],@"Another feed ends the work");
    [self summarizeArticle:nil];
    check([summaryCard state]==LMSummaryWorking,@"A feed article can be summarized");
    [self filterUnreadAction:nil];
    check([self summaryGone],@"Another filter ends the work");
    [self filterAllAction:nil];

    // No model, and a failure.
    LRSummaryFixture(@"{\"status\":\"not_installed\"}");
    [self summarizeArticle:nil];
    check([self waitForSummary:LMSummaryMissing] && [self summaryOffers:@"Set Up On-Device Models…|Ask Assistant…|Dismiss"] &&
        [[summaryCard message] isEqual:@"No on-device model is installed yet. Download a local model to summarize articles "
            "privately on this computer, or stage an unsent draft in Assistant."],@"A missing model offers three ways on");
    LRSummaryFixture(@"{\"status\":\"error\",\"error\":\"Not enough memory for this model.\"}");
    [self summarizeArticle:nil];
    check([self waitForSummary:LMSummaryFailed] && [[summaryCard message] isEqual:@"Not enough memory for this model."] &&
        [self summaryOffers:@"Try Again|Dismiss"],@"A failure is explained and can be tried again");
    LRSummaryFixture(ready);
    [[[summaryCard visibleButtons] objectAtIndex:0] performClick:nil];
    check([self waitForSummary:LMSummaryReady],@"Try Again summarizes the same article");

    // Forms, a locked session and closing.
    [self showSubscribePanel:nil]; [self drainLayout];
    check([summaryCard isHidden] && ![self available:@selector(summarizeArticle:)],@"A form covers the card and Summarize");
    [self cancelForm:nil]; [self drainLayout];
    check(![summaryCard isHidden],@"The card returns after the form");
    [files createFileAtPath:lock contents:[NSData data] attributes:nil];
    check(LRWaitUntil(![summaryCard isShown]) && [self summaryGone] && ![summarize isEnabled],
        @"Locking removes the summary and Summarize");
    [self pressSummaryKey:@"S" modifiers:chord];
    check([summaryCard state]==LMSummaryIdle && !LRSummaryHelpers(),@"Nothing starts while locked");
    [files removeItemAtPath:lock error:NULL];
    [self available:@selector(summarizeArticle:)];  // The menu can notice the end of the lock first.
    check(LRWaitUntil([summarize isEnabled]),@"Summarize returns after the lock");
    LRSummaryFixture(slow);
    [self summarizeArticle:nil];
    LRWaitUntil(LRSummaryHelpers() == 1);
    [window performClose:nil];
    check([self summaryGone],@"Closing the window ends the work");
}
@end

// SPDX-License-Identifier: GPL-2.0-or-later
// What only Assistant itself can tell about its work log: that a message it cannot lay out leaves the others in
// their places, where it looks for a reader's place, and what it lets go of. desktop/assistant-worklog-test runs
// it in a headless session, with no broker.
#define main LumenAssistantMain
#include "LumenAssistant.m"
#undef main
#import <objc/runtime.h>

static int failures;
static void check(BOOL ok, NSString *what) {
    if (!ok) { failures++; fprintf(stderr, "FAILED: %s\n", [what UTF8String]); }
}
static void swap(SEL one, SEL other) {
    method_exchangeImplementations(class_getInstanceMethod([AssistantWindowController class], one),
                                   class_getInstanceMethod([AssistantWindowController class], other));
}

static BOOL breaks;
static NSUInteger released;
@interface AssistantWindowController (WorkLogTest)
- (CGFloat)testPlaceProvenance:(NSDictionary *)m at:(NSPoint)at width:(CGFloat)width;
- (void)testDealloc;
@end
@implementation AssistantWindowController (WorkLogTest)
- (CGFloat)testPlaceProvenance:(NSDictionary *)m at:(NSPoint)at width:(CGFloat)width {
    if (breaks && [dictStr(m, @"id") isEqual:@"broken"]) [NSException raise:NSInvalidArgumentException format:@"made for a test"];
    return [self testPlaceProvenance:m at:at width:width];
}
- (void)testDealloc { released++; [self testDealloc]; }
@end

static void turn(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSEvent *event = [NSApp nextEventMatchingMask:NSAnyEventMask untilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
        [pool drain];
    }
}
static NSDictionary *parsed(NSString *json) {
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
}
static NSString *reply(NSString *name, NSString *words, NSString *more) {
    return [NSString stringWithFormat:@"{\"id\": \"%@\", \"role\": \"assistant\", \"text\": \"%@\", \"started\": 1798500000, \"steps\": ["
        "{\"id\": \"a\", \"kind\": \"text\", \"text\": \"I look first.\"}, {\"id\": \"b\", \"kind\": \"tool\", \"tool\": \"command\", \"title\": \"ls\", \"state\": \"done\"},"
        "{\"id\": \"c\", \"kind\": \"text\", \"text\": \"%@\"}] %@}", name, words, words, more];
}
static NSString *thread(NSString *name, NSArray *messages, NSString *more) {
    return [NSString stringWithFormat:@"{\"id\": \"%@\", \"title\": \"%@\", \"numeric_id\": %d, \"messages\": [%@] %@}", name, name,
        [[name substringFromIndex:2] intValue], [messages componentsJoinedByString:@", "], more];
}
static void show(NSArray *threads) {
    NSString *json = [NSString stringWithFormat:@"{\"op\": \"state\", \"active_thread_id\": \"t-1\", \"providers\": [], \"threads\": [%@]}",
        [threads componentsJoinedByString:@", "]];
    AssistantBrokerClient *broker = [AssistantBrokerClient shared];
    NSDictionary *state = parsed(json);
    check(state != nil, @"the test's own state can be read");
    [broker->state release];
    broker->state = [state retain];
    [(AssistantAppDelegate *)[NSApp delegate] brokerDidUpdateState:state raiseWindow:NO];
}
static NSUInteger headings(AssistantWindowController *c) {
    NSUInteger n = 0;
    for (AssistantFeedCard *card in c->feedDoc->cards) n += [card->key hasSuffix:@"#head"];
    return n;
}

static AssistantFeedCard *cardNamed(AssistantWindowController *c, NSString *key) {
    for (AssistantFeedCard *card in c->feedDoc->cards) if ([card->key isEqual:key]) return card;
    return nil;
}

static void zoomKey(AssistantWindowController *c, NSString *key) {
    NSEvent *event = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint
        modifierFlags:NSControlKeyMask timestamp:0 windowNumber:[c->window windowNumber]
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
    [c->window sendEvent:event];
}

static void checkReadingZoom(AssistantWindowController *c) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:1.5 forKey:@"LumenTextScale"];
    NSMutableArray *messages = [NSMutableArray array];
    NSString *words = [@"These lines wrap inside the window and stay readable when the font size changes. "
        stringByPaddingToLength:1400 withString:@"One more line of the same example before the next. " startingAtIndex:0];
    [messages addObject:@"{\"id\": \"prompt\", \"role\": \"user\", \"text\": \"Show some sample code.\"}"];
    for (NSUInteger i = 0; i < 8; i++) {
        NSString *text = [words stringByAppendingString:@"\\n\\n```sh\\nprintf 'hello'\\n```"];
        NSString *metadata = i == 2 ? @", \"ended\": 1798500050, \"checkpoint\": {\"files_changed\":1, \"files\":[{\"rel_path\":\"example.txt\"}]}"
                                    : @", \"ended\": 1798500050";
        [messages addObject:reply([NSString stringWithFormat:@"zoom%lu", (unsigned long)i], text, metadata)];
    }
    show([NSArray arrayWithObject:thread(@"t-1", messages, @"")]);
    check([c->feedDoc lumenZoomScale] == 1 && [c->readingZoomButton isHidden], @"zoom starts at the user's normal size");
    check([c->feedDoc readingScale] == 1.5, @"normal size follows the system text scale");
    NSString *key = @"t-1/zoom2#x:c";
    AssistantFeedCard *original = cardNamed(c, key);
    check(original && [original->codeBlocks count] > 0, @"a sample reply contains code");
    if (!original || ![original->codeBlocks count]) return;
    NSRange code = [[[original->codeBlocks firstObject] objectForKey:@"range"] rangeValue];
    NSFont *originalCodeFont = [original->bodyStorage attribute:NSFontAttributeName atIndex:code.location effectiveRange:NULL];
    CGFloat codeSize = [originalCodeFont pointSize];
    CGFloat composeSize = [[c->composerText font] pointSize];
    NSClipView *clip = [c->feedScroll contentView];
    CGFloat to = assistantCharacterTop(original, 220) - 75;
    [clip scrollToPoint:NSMakePoint(0, to)];
    [c->feedScroll reflectScrolledClipView:clip];
    [c feedClipBoundsChanged:nil];

    NSRange selected = NSMakeRange(original->transcriptRange.location + 211, 20);
    [c->feedDoc setSelectionRange:selected];
    NSString *selection = [[c->feedDoc->selection copy] autorelease];
    AssistantZoomAnchor *anchor = [c readingAnchorAt:[c readingZoomPoint]];
    [c->window makeFirstResponder:c->composerText];
    zoomKey(c, @"=");
    AssistantFeedCard *larger = cardNamed(c, key);
    NSFont *largerCodeFont = [larger->bodyStorage attribute:NSFontAttributeName atIndex:code.location effectiveRange:NULL];
    check(fabs([largerCodeFont pointSize] / codeSize - LMZoomStepFactor) < 0.01, @"Ctrl+= enlarges code in the reply");
    check([[c->composerText font] pointSize] == composeSize && [c->window firstResponder] == c->composerText,
          @"reading zoom leaves composer size and focus alone");
    check([c->feedDoc->selection isEqual:selection], @"reply selection survives reflow");
    CGFloat now = assistantCharacterTop(larger, anchor->character) - NSMinY([clip bounds]);
    check([anchor->key isEqual:key] && fabs(now - anchor->displacement) <= 1, @"the selected line holds its viewport position");
    check(![c->readingZoomButton isHidden] && [[c->readingZoomButton title] isEqual:@"110%"], @"the reset control shows the current scale");

    NSMenu *viewMenu = [[[NSApp mainMenu] itemWithTitle:@"View"] submenu];
    NSMenuItem *zoomIn = [viewMenu itemWithTitle:@"Zoom In"];
    check([NSApp sendAction:[zoomIn action] to:[zoomIn target] from:zoomIn], @"Zoom In is reachable from View");
    check([c->feedDoc lumenZoomScale] > LMZoomStepFactor, @"the View command uses reading zoom");
    zoomKey(c, @"-");
    CGFloat committed = [c->feedDoc lumenZoomScale];
    AssistantFeedView *reopened = [[[AssistantFeedView alloc] initWithFrame:NSZeroRect] autorelease];
    check(fabs(reopened->readingZoom - committed) < 0.00001, @"a new conversation view reads the saved zoom");

    NSPoint point = [c readingZoomPoint];
    NSPoint onscreen = [c->feedDoc convertPoint:point toView:nil];
    NSRect composer = [c->composerScroll bounds];
    NSPoint draft = [c->composerScroll convertPoint:NSMakePoint(NSMidX(composer), NSMidY(composer)) toView:nil];
    check(LMZoomTarget(c->window, onscreen) == c->feedDoc && LMZoomTarget(c->window, draft) == nil,
          @"the shared pointer router zooms the conversation");
    CGFloat initialY = NSMinY([clip bounds]);
    [c->feedDoc lumenSetZoom:committed at:point phase:LMZoomBegin];
    [c->feedDoc lumenSetZoom:100 at:point phase:LMZoomChange];
    check([c->feedDoc lumenZoomScale] == LMZoomTextMax, @"pinch clamps the requested scale");
    [c->feedDoc lumenSetZoom:2 at:point phase:LMZoomChange];
    check([c->feedDoc lumenZoomScale] == 2 && fabs([defaults doubleForKey:AssistantReadingZoomKey] - committed) < 0.00001,
          @"pinch updates are absolute and unsaved until the gesture ends");
    [c->feedDoc lumenSetZoom:committed at:point phase:LMZoomCancel];
    check([c->feedDoc lumenZoomScale] == committed && fabs(NSMinY([clip bounds]) - initialY) <= 1,
          @"cancelling pinch restores both scale and reading position");
    [c->feedDoc lumenSetZoom:committed at:point phase:LMZoomBegin];
    [c->feedDoc lumenSetZoom:0.1 at:point phase:LMZoomEnd];
    check([c->feedDoc lumenZoomScale] == LMZoomTextMin && [defaults doubleForKey:AssistantReadingZoomKey] == LMZoomTextMin,
          @"a finished pinch saves its clamped scale");
    [c->window setContentSize:NSMakeSize(360, 460)];
    [c layoutInterface];
    NSRect zoom = [c->readingZoomButton frame];
    check(![c->readingZoomButton isHidden] &&
          !NSIntersectsRect(zoom, [c->modeBtn frame]) && !NSIntersectsRect(zoom, [c->mcpStatusBtn frame]),
          @"the percentage button fits beside conversation controls in a compact window");
    [c->readingZoomButton performClick:nil];
    check([c->feedDoc lumenZoomScale] == 1 && [c->readingZoomButton isHidden], @"the percentage button resets to normal");
    zoomKey(c, @"+");
    zoomKey(c, @"0");
    check([c->feedDoc lumenZoomScale] == 1 && [c->feedDoc readingScale] == 1.5, @"Ctrl+0 restores the user's baseline");

    AssistantCheckpointCard *checkpoint = [c->checkpointCards objectForKey:@"zoom2"];
    check(checkpoint != nil, @"the sample checkpoint appears");
    if (!checkpoint) return;
    NSString *patch = @"@@ -1 +1 @@\n-before zoom\n+after zoom";
    [checkpoint->toggle setExpanded:YES];
    [checkpoint showDiffs:[NSArray arrayWithObject:patch] patch:patch];
    [c rebuildFeedFromThread:[c currentThread]];
    AssistantDiffView *diff = nil;
    for (NSView *view in [checkpoint->detail subviews]) {
        if (![view isKindOfClass:[AssistantDiffView class]]) continue;
        diff = (AssistantDiffView *)view;
        break;
    }
    check(diff != nil, @"the checkpoint has code to read");
    if (!diff) return;
    [c->window makeFirstResponder:diff];
    [diff setSelectedRange:NSMakeRange(1, 6)];
    NSFont *diffFont = [[diff textStorage] attribute:NSFontAttributeName atIndex:1 effectiveRange:NULL];
    CGFloat diffSize = [diffFont pointSize];
    zoomKey(c, @"=");
    diffFont = [[diff textStorage] attribute:NSFontAttributeName atIndex:1 effectiveRange:NULL];
    check(fabs([diffFont pointSize] / diffSize - LMZoomStepFactor) < 0.01 &&
          [c->window firstResponder] == diff && NSEqualRanges([diff selectedRange], NSMakeRange(1, 6)),
          @"checkpoint code zoom preserves its selection and focus");
    zoomKey(c, @"0");
}

@interface TouchReadingProbe : AssistantReading {
@public
    NSUInteger followed;
}
@end
@implementation TouchReadingProbe
- (void)follow:(AssistantLinkView *)view { if (view) followed++; }
@end

static void touchSelection(NSView *parent) {
    AssistantFeedView *feed = [[[AssistantFeedView alloc] initWithFrame:NSMakeRect(0, 0, 350, 140)] autorelease];
    [parent addSubview:feed];
    [feed->reading invalidate];
    [feed->reading release];
    TouchReadingProbe *reading = [[TouchReadingProbe alloc] initWithFeed:feed];
    feed->reading = reading;
    AssistantFeedCard *card = [[[AssistantFeedCard alloc] init] autorelease];
    card->selectableBody = YES;
    NSSize size = [card layoutBody:@"One two three\nOther words." width:300 markdown:NO caption:NO];
    card->bodyRect = NSMakeRect(10, 10, 300, size.height);
    [feed->cards addObject:card];
    [feed rebuildTranscriptAndRestoreThread:@"touch" previousRange:NSMakeRange(0, 0)];
    NSRect start = [feed lumenTouchTextCaret:4];
    NSRect end = [feed lumenTouchTextCaret:5];
    NSPoint word = NSMakePoint((NSMinX(start) + NSMinX(end)) / 2, NSMidY(start));
    check(NSHeight(start) > 0 && NSMinX(end) > NSMinX(start), @"touch carets follow the text");
    check([feed lumenTouchTextAt:word] && ![feed lumenTouchTextAt:NSMakePoint(300, word.y)],
          @"only the line's text receives touch selection");
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(word.x - 5, word.y - 5, 10, 10)] autorelease];
    [feed addSubview:button];
    check(![feed lumenTouchTextAt:word], @"a button above the transcript keeps its own hit target");
    [button removeFromSuperview];
    [feed lumenTouchTextTap:word count:2];
    check([feed->selection isEqual:@"two"], @"holding selects the touched word");
    [feed lumenTouchTextTap:word count:3];
    check([feed->selection isEqual:@"One two three"], @"three taps select the paragraph");
    [feed lumenTouchTextSelect:NSMakeRange(4, 3)];
    check(NSEqualRanges([feed lumenTouchTextRange], NSMakeRange(4, 3)), @"drag endpoints update the transcript selection");
    NSUInteger caret = NSNotFound;
    NSString *sample = [feed lumenTouchTextSample:4 caret:&caret];
    check([sample isEqual:@"One two thre"] && caret == 4, @"the sample stops on the same line and exposes its caret");
    [feed lumenTouchTextTap:word count:1];
    check([feed lumenTouchTextRange].location == NSNotFound, @"a plain tap clears the selection");
    size = [card layoutBody:@"[Linked words](https://example.invalid/)" width:300 markdown:YES caption:NO];
    card->bodyRect.size.height = size.height;
    [feed rebuildTranscriptAndRestoreThread:@"touch" previousRange:NSMakeRange(0, 0)];
    AssistantLinkView *link = [reading->order firstObject];
    check(link != nil, @"the transcript has a link target");
    if (link) {
        NSRect rect = [link firstRect];
        NSPoint linkedText = NSMakePoint(NSMinX(rect) + 2, NSMidY(rect));
        [feed lumenTouchTextTap:linkedText count:2];
        check([feed->selection isEqual:@"Linked"] && reading->followed == 0,
              @"holding linked text selects its word without following it");
        [feed lumenTouchTextTap:linkedText count:1];
        check(reading->followed == 1, @"a plain tap follows the link once");
    }
    [feed removeFromSuperview];
}

int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [AssistantApplication sharedApplication];
    AssistantAppDelegate *app = [AssistantAppDelegate new];
    [NSApp setDelegate:app];
    [NSApp finishLaunching];
    [app installMainMenu];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:AssistantReadingZoomKey];
    swap(@selector(placeProvenance:at:width:), @selector(testPlaceProvenance:at:width:));
    swap(@selector(dealloc), @selector(testDealloc));

    // A message that raises has a line in its place. Those around it, and the next update, are as ever.
    NSString *done = @", \"ended\": 1798500050";
    NSArray *talk = [NSArray arrayWithObjects:reply(@"one", @"First.", done), reply(@"broken", @"Second.", done), reply(@"three", @"Third.", done), nil];
    NSArray *threads = [NSArray arrayWithObject:thread(@"t-1", talk, @"")];
    AssistantWindowController *c = [app openWindowWithThreadID:@"t-1" beside:nil];
    turn(0.3);
    touchSelection([c->window contentView]);
    breaks = YES;
    @try { show(threads); } @catch (NSException *wrong) { check(NO, @"an error in one message stops the whole update"); }
    check(headings(c) == 2, @"the messages around a broken one show");
    check(!c->buildingFeed && !c->work->anchors, @"a layout with a broken message is finished");
    check(NSHeight([c->feedDoc frame]) > 100, @"the conversation has its height");
    BOOL left = NO;
    for (NSString *key in c->work->views) left = left || [key hasPrefix:@"t-1/broken"];
    check(!left, @"a broken message leaves no lines behind");
    breaks = NO;
    @try { show(threads); } @catch (NSException *wrong) { check(NO, @"the next update fails too"); }
    check(headings(c) == 3, @"the next update shows every message");

    // Text has no view. Its place comes from its card alone, and once.
    AssistantWorkRow *row = [c->work->views objectForKey:@"t-1/one#log"];
    [c toggleWork:row];
    [c beginWork];
    NSMutableSet *keys = [NSMutableSet set];
    for (NSArray *place in c->work->anchors) {
        NSString *key = [place objectAtIndex:0];
        check(![keys containsObject:key], [@"a place is taken twice: " stringByAppendingString:key]);
        [keys addObject:key];
    }
    check([keys containsObject:@"t-1/one#x:a"], @"narration is a place to come back to");
    [c rebuildFeedFromThread:[c currentThread]];

    // What was opened goes with the reply, and with the conversation.
    NSString *other = thread(@"t-2", [NSArray arrayWithObject:reply(@"far", @"Far.", done)], @"");
    show([NSArray arrayWithObjects:thread(@"t-1", talk, @""), other, nil]);
    check([c->work->logs count] == 3, @"three replies are remembered");
    show([NSArray arrayWithObjects:thread(@"t-1", [talk subarrayWithRange:NSMakeRange(0, 1)], @""), other, nil]);
    check([c->work->logs count] == 1, @"replies that are gone are forgotten");

    // A window that closes during a long turn is let go at once, not when its clock comes round.
    NSString *going = [NSString stringWithFormat:@"{\"id\": \"long\", \"role\": \"assistant\", \"text\": \"\", \"started\": %.0f, \"steps\": ["
        "{\"id\": \"b\", \"kind\": \"tool\", \"tool\": \"command\", \"title\": \"make\", \"state\": \"running\", \"started\": %.0f, \"detail\": true}]}",
        [[NSDate date] timeIntervalSince1970] - 7200, [[NSDate date] timeIntervalSince1970] - 7100];
    show([NSArray arrayWithObject:thread(@"t-1", [NSArray arrayWithObject:going], @", \"running\": true, \"status\": \"Bash\"")]);
    NSAutoreleasePool *inner = [NSAutoreleasePool new];
    AssistantWindowController *second = [app openWindowWithThreadID:@"t-1" beside:nil];
    turn(0.5);
    [second toggleWork:[second->work->views objectForKey:@"#now"]];
    turn(0.5);
    [second->window close];
    [inner drain];
    turn(1.5);
    check(released == 1, @"a closed window is let go");

    checkReadingZoom(c);

    if (!failures) fprintf(stderr, "Assistant's work log and reading zoom from inside: passed\n");
    [pool drain];
    return failures ? 1 : 0;
}

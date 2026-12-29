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

int main(int argc, const char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [AssistantApplication sharedApplication];
    AssistantAppDelegate *app = [AssistantAppDelegate new];
    [NSApp setDelegate:app];
    [NSApp finishLaunching];
    swap(@selector(placeProvenance:at:width:), @selector(testPlaceProvenance:at:width:));
    swap(@selector(dealloc), @selector(testDealloc));

    // A message that raises has a line in its place. Those around it, and the next update, are as ever.
    NSString *done = @", \"ended\": 1798500050";
    NSArray *talk = [NSArray arrayWithObjects:reply(@"one", @"First.", done), reply(@"broken", @"Second.", done), reply(@"three", @"Third.", done), nil];
    NSArray *threads = [NSArray arrayWithObject:thread(@"t-1", talk, @"")];
    AssistantWindowController *c = [app openWindowWithThreadID:@"t-1" beside:nil];
    turn(0.3);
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

    if (!failures) fprintf(stderr, "Assistant's work log from inside: passed\n");
    [pool drain];
    return failures ? 1 : 0;
}

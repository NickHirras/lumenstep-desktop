// SPDX-License-Identifier: GPL-2.0-or-later
// What the chat list's glue decides where a real compositor cannot set the scene: what AppKit
// says before the keyboard has been announced, a window off every screen, and values no broker
// should send. Run by desktop/assistant-sidebar-test.
#define main assistantMain
#import "LumenAssistant.m"
#undef main
#include <math.h>

static int failures;
#define CHECK(condition) do { if (!(condition)) { \
    failures++; fprintf(stderr, "sidebar-test: line %d: %s\n", __LINE__, #condition); } } while (0)

static NSMutableArray *sent;
@implementation AssistantBrokerClient (Test)
- (void)sendOp:(NSDictionary *)payload { [sent addObject:payload]; }
@end

static NSDictionary *parsed(NSString *json) {
    return [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
}
static NSMutableDictionary *chat(NSString *unread) {
    NSDictionary *reply = [NSDictionary dictionaryWithObjectsAndKeys:@"assistant", @"role", unread, @"id",
        @"Done.", @"text", nil];
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:@"t-1", @"id", [NSNumber numberWithInt:1], @"numeric_id",
        @"Report", @"title", @"claude", @"provider", [NSArray arrayWithObject:reply], @"messages", unread, @"unread", nil];
}
static void take(NSDictionary *t) {
    AssistantBrokerClient *client = [AssistantBrokerClient shared];
    [client->state release];
    client->state = [[NSDictionary alloc] initWithObjectsAndKeys:@"t-1", @"active_thread_id",
        [NSArray arrayWithObject:t], @"threads", nil];
}
static void show(AssistantWindowController *ctrl, NSDictionary *t) {
    take(t);
    [ctrl applyBrokerState:[AssistantBrokerClient shared]->state];
}
// The replies the window has told the broker it saw, then forgotten.
static NSArray *seen(void) {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *op in sent)
        if ([[op objectForKey:@"op"] isEqual:@"mark_read"]) [ids addObject:[op objectForKey:@"message_id"]];
    [sent removeAllObjects];
    return ids;
}
static void post(NSString *name, id object) {
    [[NSNotificationCenter defaultCenter] postNotificationName:name object:object];
}
static void keyboard(NSInteger window) { post(@"LumenKeyboardFocus", [NSNumber numberWithInteger:window]); }

// What a person's hand does, delivered to the window as the backend delivers it.
@interface TestScroll : NSEvent { @public BOOL wheel, coasting; }
@end
@implementation TestScroll
- (BOOL)lumenIsMouseWheel { return wheel; }
- (BOOL)lumenIsMomentum { return coasting; }
@end
static NSEvent *mouse(Class class, NSEventType type, NSWindow *window) {
    return [class mouseEventWithType:type location:NSMakePoint(1, 1) modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil eventNumber:0 clickCount:1 pressure:1];
}
static void press(NSWindow *window) {
    [NSApp postEvent:mouse([NSEvent class], NSLeftMouseUp, window) atStart:NO];  // ends any tracking
    [window sendEvent:mouse([NSEvent class], NSLeftMouseDown, window)];
}
static void type(NSWindow *window) {
    [window sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[window windowNumber] context:nil characters:@"a" charactersIgnoringModifiers:@"a"
        isARepeat:NO keyCode:0]];
}
static void scroll(NSWindow *window, BOOL wheel, BOOL coasting) {
    TestScroll *event = (TestScroll *)mouse([TestScroll class], NSScrollWheel, window);
    event->wheel = wheel; event->coasting = coasting;
    [window sendEvent:event];
}

// A touch-only tablet, or a session that passes on no notice: nothing ever says where the
// keyboard is, so this has to run before anything does.
static void testNeverTold(AssistantWindowController *ctrl) {
    NSWindow *window = ctrl->window;
    [window makeKeyAndOrderFront:nil];
    CHECK([window isKeyWindow] && [window isVisible]);
    show(ctrl, chat(@"n-1"));
    CHECK([seen() count] == 0);  // nobody has done anything here
    press(window);
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"n-1"]]);
    // What arrives after they last acted waits for them to act again.
    show(ctrl, chat(@"n-2"));
    CHECK([seen() count] == 0);
    CHECK([[[ctrl tabStatusForID:1] words] isEqual:@"Finished"]);
    type(window);
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"n-2"]]);
    show(ctrl, chat(@"n-3"));
    scroll(window, YES, NO);   // a mouse wheel
    scroll(window, NO, YES);   // a list still coasting
    CHECK([seen() count] == 0);
    scroll(window, NO, NO);    // a finger
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"n-3"]]);
    post(@"LumenWindowDidLeaveScreens", window);
    show(ctrl, chat(@"n-4"));
    press(window);
    CHECK([seen() count] == 0);
    post(@"LumenWindowDidEnterScreens", window);
    [seen() count];
    // A notice for any window: from then on only the compositor's word counts.
    keyboard([window windowNumber] + 1);
    show(ctrl, chat(@"n-5"));
    press(window);
    type(window);
    CHECK([seen() count] == 0);
    keyboard([window windowNumber]);
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"n-5"]]);
    keyboard(0);
}

static void testSeen(AssistantWindowController *ctrl) {
    NSWindow *window = ctrl->window;
    [window makeKeyAndOrderFront:nil];
    CHECK([window isKeyWindow] && [window isVisible]);
    // AppKit calls it key, and the compositor has not yet said a word.
    show(ctrl, chat(@"m-1"));
    CHECK([seen() count] == 0);
    CHECK([[[ctrl tabStatusForID:1] words] isEqual:@"Finished"]);
    keyboard(0);                              // another app has the keyboard
    keyboard([window windowNumber] + 1);      // another of Assistant's windows has it
    CHECK([seen() count] == 0);
    keyboard([window windowNumber]);
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"m-1"]]);
    // Off every screen, whatever AppKit still says about it.
    post(@"LumenWindowDidLeaveScreens", window);
    show(ctrl, chat(@"m-2"));
    CHECK([seen() count] == 0);
    CHECK([[[ctrl tabStatusForID:1] words] isEqual:@"Finished"]);
    post(@"LumenWindowDidEnterScreens", window);
    CHECK([seen() isEqual:[NSArray arrayWithObject:@"m-2"]]);
}

static NSDictionary *activity(NSString *json) {
    NSMutableDictionary *t = chat(@"");
    [t setObject:[NSNumber numberWithBool:YES] forKey:@"running"];
    [t setObject:parsed(json) forKey:@"activity"];
    return t;
}
static void testNumbers(AssistantWindowController *ctrl) {
    show(ctrl, activity(@"{\"kind\": \"summarizing\", \"part\": 1, \"of\": 5}"));
    CHECK([[[ctrl tabStatusForID:1] detail] isEqual:@"Summarizing section 1 of 5"]);
    for (NSString *json in [NSArray arrayWithObjects:@"{\"kind\": \"summarizing\", \"part\": true, \"of\": 5}",
            @"{\"kind\": \"summarizing\", \"part\": 1, \"of\": true}", nil]) {
        show(ctrl, activity(json));
        CHECK([[[ctrl tabStatusForID:1] detail] isEqual:@""]);
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSArray *unknown = [NSArray arrayWithObjects:[NSNumber numberWithDouble:INFINITY], [NSNumber numberWithDouble:NAN],
        [NSNumber numberWithDouble:-5], [NSNumber numberWithDouble:now + 2 * 86400], [NSNumber numberWithBool:YES],
        @"soon", nil];
    for (id value in unknown) {
        NSMutableDictionary *t = chat(@"");
        [t setObject:value forKey:@"activity_at"];
        show(ctrl, t);
        CHECK([[ctrl tabStatusForID:1] since] == 0);
        [t setObject:[NSNumber numberWithBool:YES] forKey:@"running"];
        [t setObject:value forKey:@"turn_started"];
        show(ctrl, t);
        CHECK([[ctrl tabStatusForID:1] since] == 0);
    }
    // A clock a little ahead of this one is still a time.
    NSMutableDictionary *t = chat(@"");
    [t setObject:[NSNumber numberWithDouble:now + 3600] forKey:@"activity_at"];
    show(ctrl, t);
    CHECK([[ctrl tabStatusForID:1] since] == now + 3600);
}

// What needs a person is as old as the request, whatever else has happened to the chat since.
static void testRequestAge(AssistantWindowController *ctrl) {
    NSTimeInterval asked = floor([[NSDate date] timeIntervalSince1970]) - 600;
    NSDictionary *request = [NSDictionary dictionaryWithObjectsAndKeys:@"r-1", @"id",
        [NSNumber numberWithDouble:asked], @"asked_at", nil];
    for (NSString *field in [NSArray arrayWithObjects:@"pending_question", @"pending_approval", nil]) {
        NSMutableDictionary *t = chat(@"");
        [t setObject:[NSNumber numberWithDouble:asked + 590] forKey:@"activity_at"];
        [t setObject:request forKey:field];
        show(ctrl, t);
        CHECK([[ctrl tabStatusForID:1] state] == LMRowNeedsYou);
        CHECK([[ctrl tabStatusForID:1] since] == asked);
    }
}

static void testGroupSwipes(AssistantWindowController *ctrl) {
    NSMutableDictionary *t = chat(@"");
    [t setObject:@"release" forKey:@"group_id"];
    [t setObject:@"Release work" forKey:@"group_title"];
    show(ctrl, t);
    LMTabSidebar *sidebar = ctrl->sidebar;
    NSWindow *window = ctrl->window;
    NSButton *folder = [[sidebar valueForKey:@"groupHeadings"] objectForKey:@"release"];
    CHECK(folder && ![folder isHidden]);
    [folder performClick:nil];
    CHECK([[sidebar openGroup] isEqual:@"release"]);
    [window makeFirstResponder:ctrl->composerText];
    [ctrl->composerText setString:@"Keep this draft"];
    [ctrl->composerText setSelectedRange:NSMakeRange(4, 0)];
    NSPoint editor = [ctrl->composerText convertPoint:NSMakePoint(10,10) toView:nil];
    CHECK(![window lumenBeginNavigation:-1 at:editor]);
    for (NSView *view in [NSArray arrayWithObjects:sidebar, ctrl->feedScroll, nil]) {
        NSRect bounds = [view bounds];
        NSPoint p = [view convertPoint:NSMakePoint(NSMidX(bounds), NSMidY(bounds)) toView:nil];
        for (int direction = -1; direction <= 1; direction += 2) {
            CHECK([window lumenBeginNavigation:direction at:p]);
            [window lumenUpdateNavigation:1];
            [window lumenEndNavigation:YES];
            CHECK(direction < 0 ? ![sidebar openGroup] : [[sidebar openGroup] isEqual:@"release"]);
            CHECK([window firstResponder] == ctrl->composerText);
            CHECK([[ctrl->composerText string] isEqual:@"Keep this draft"]);
            CHECK([ctrl->composerText selectedRange].location == 4);
        }
    }
}

static int check(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [AssistantApplication sharedApplication];
    [NSApp setDelegate:[AssistantAppDelegate new]];
    sent = [NSMutableArray new];
    take(chat(@""));
    AssistantWindowController *ctrl = [[AssistantWindowController alloc] initWithThreadID:@"t-1"];
    testNeverTold(ctrl);
    testSeen(ctrl);
    testNumbers(ctrl);
    testRequestAge(ctrl);
    testGroupSwipes(ctrl);
    [pool drain];
    if (!failures) printf("Assistant chat list, seen, numbers and request ages: passed\n");
    return failures != 0;
}

int main(void) {
    // An assertion ends the test. GNUstep would show it in an alert and wait.
    @try { return check(); }
    @catch (NSException *problem) { fprintf(stderr, "%s\n", [[problem description] UTF8String]); }
    return 1;
}

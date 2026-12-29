// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenForm.inc"
#import "LNChangeReview.h"
#include <assert.h>

@interface NSButton (LNPress)
- (BOOL)accessibilityPerformPress;
- (NSString *)accessibilityLabel;
- (id)accessibilityValue;
@end

@interface ReviewSink : NSObject {
@public
    NSWindow *window;
    NSSet *answer;
    NSInteger replies;
}
@end
@implementation ReviewSink
- (void)reviewIncludedChanges:(NSSet *)indexes {
    assert(![LNChangeReview activeIn:window]);
    replies++;
    answer = indexes;
}
@end

static void press(NSWindow *window, unichar c) {
    NSString *key = [NSString stringWithCharacters:&c length:1];
    for (int i = 0; i < 2; i++)
        [window sendEvent:[NSEvent keyEventWithType:i ? NSKeyUp : NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
            isARepeat:NO keyCode:0]];
}

static void clickLabel(NSButton *row) {
    NSWindow *window = [row window];
    NSPoint point = [row convertPoint:NSMakePoint(NSMidX([row bounds]), NSMidY([row bounds])) toView:nil];
    [NSApp postEvent:[NSEvent mouseEventWithType:NSLeftMouseUp location:point modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:2 clickCount:1 pressure:0] atStart:YES];
    // AppKit's cell tracking reads the current event from NSApp.
    [NSApp postEvent:[NSEvent mouseEventWithType:NSLeftMouseDown location:point modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1] atStart:YES];
    [window sendEvent:[NSApp nextEventMatchingMask:NSLeftMouseDownMask untilDate:[NSDate distantPast]
        inMode:NSDefaultRunLoopMode dequeue:YES]];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"LumenReducedMotion"];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,780,720)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    NSButton *opener = [[[NSButton alloc] initWithFrame:NSMakeRect(0,0,100,44)] autorelease];
    [[window contentView] addSubview:opener];
    [window makeKeyAndOrderFront:nil];
    assert([window makeFirstResponder:opener]);
    ReviewSink *sink = [[[ReviewSink alloc] init] autorelease];
    sink->window = window;
    NSMutableArray *changes = [NSMutableArray arrayWithObject:@"Update · Validate deposit"];
    [changes addObject:@"Add · Ask for the name and address to use for the confirmation after the deposit has cleared."];
    while ([changes count] < 73) [changes addObject:@"Add · Show receipt"];
    NSSet *initial = [NSSet setWithObject:[NSNumber numberWithInt:0]];
    assert([LNChangeReview presentIn:window title:@"Choose Changes" changes:changes included:initial owner:sink]);
    assert(![LNChangeReview presentIn:window title:@"Second" changes:changes included:nil owner:sink]);
    [window display];
    NSButton *first = (NSButton *)[window firstResponder];
    assert([[first title] isEqual:[changes firstObject]] && [first state] == NSOnState);
    press(window, ' ');
    assert([first state] == NSOffState);
    press(window, NSDownArrowFunctionKey);
    NSButton *second = (NSButton *)[window firstResponder];
    assert([[second accessibilityRole] isEqual:NSAccessibilityCheckBoxRole]);
    assert([[second accessibilityLabel] isEqual:[changes objectAtIndex:1]]);
    clickLabel(second);
    assert([[second accessibilityValue] boolValue]);
    clickLabel(second);
    assert(![[second accessibilityValue] boolValue]);
    assert([second accessibilityPerformPress] && [second state] == NSOnState);
    [window setContentSize:NSMakeSize(320,600)];
    [[LMReview activeIn:window] setTextScale:2 touch:YES rightToLeft:NO];
    [window display];
    assert(NSHeight([second frame]) > NSHeight([first frame]));
    assert(NSHeight([first frame]) >= LMSizeTouchTarget && !NSIntersectsRect([first frame],[second frame]));
    assert(NSMaxX([second frame]) <= NSWidth([[second superview] bounds]));
    assert(!NSIsEmptyRect([second visibleRect]));
    press(window, NSEndFunctionKey);
    NSButton *last = (NSButton *)[window firstResponder];
    assert([last tag] == 72 && !NSIsEmptyRect([last visibleRect]));
    press(window, ' ');
    press(window, '\t');
    assert([[(NSButton *)[window firstResponder] title] isEqual:@"Cancel"]);
    press(window, '\t');
    assert([[(NSButton *)[window firstResponder] title] isEqual:@"Preview Changes"]);
    press(window, '\r');
    NSSet *chosen = [NSSet setWithObjects:[NSNumber numberWithInt:1],[NSNumber numberWithInt:72],nil];
    assert(sink->replies == 1 && [sink->answer isEqual:chosen] && [window firstResponder] == opener);
    assert([LNChangeReview presentIn:window title:@"Choose Changes" changes:changes included:chosen owner:sink]);
    [[LMReview activeIn:window] setTextScale:2 touch:YES rightToLeft:YES];
    first = (NSButton *)[window firstResponder];
    assert([first imagePosition] == NSImageRight);
    NSRect before = [first frame];
    press(window, '\031');
    assert([[(NSButton *)[window firstResponder] title] isEqual:@"None"]);
    press(window, ' ');
    press(window, '\031');
    assert([[(NSButton *)[window firstResponder] title] isEqual:@"All"]);
    press(window, '\r');
    assert(NSEqualRects(before,[first frame]));
    press(window, '\t');
    press(window, '\t');
    press(window, '\r');
    assert(sink->replies == 2 && [sink->answer count] == [changes count]);
    assert([LNChangeReview presentIn:window title:@"Choose Changes" changes:changes included:initial owner:sink]);
    press(window, '\031');
    press(window, ' ');
    assert([[[window defaultButtonCell] title] isEqual:@"Clear Preview"]);
    press(window, '\t');
    press(window, '\r');
    assert(sink->replies == 3 && sink->answer && ![sink->answer count]);
    assert([LNChangeReview presentIn:window title:@"Choose Changes" changes:changes included:initial owner:sink]);
    press(window, ' ');
    press(window, '\033');
    assert(sink->replies == 4 && !sink->answer && [window firstResponder] == opener);
    assert([LNChangeReview presentIn:window title:@"Choose Changes" changes:[NSArray arrayWithObject:@"One"]
        included:initial owner:sink]);
    [window close];
    assert(sink->replies == 5 && !sink->answer);
    [pool drain];
    return 0;
}

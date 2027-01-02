// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenForm.inc>
#import <LumenStep/LumenBar.inc>
#import <LumenStep/LumenTransition.inc>
#import <LumenStep/LumenComparison.inc>
#include <assert.h>

@interface ComparisonProbe : NSWindow <LMComparisonTarget> {
    LMComparison *comparison;
    NSString *last, *selected;
}
- (void)exercise;
@end

@implementation ComparisonProbe
- (NSString *)comparisonText:(NSString *)key {
    if ([key isEqual:@"long"]) return [@"Intro\n" stringByPaddingToLength:600 withString:@"Intro\n" startingAtIndex:0];
    if ([key isEqual:@"lost"]) return nil;
    if ([key isEqual:@"blank"]) return @"";
    if ([key isEqual:@"first"]) return @"Field notes\n\nMeet at the station at nine.\nPack a map.\n";
    return @"Field notes\n\nMeet at the pier at nine.\nBring coffee and a thermos.\n\nRoute\nFollow the old coast path.\nReturn before sunset.\n";
}
- (void)comparisonCommand:(NSString *)command version:(NSString *)key {
    [last release]; last = [command copy];
    [selected release]; selected = [key copy];
    if (getenv("LM_COMPARISON_PROBE")) {
        NSLog(@"%@ %@",last,selected);
        if ([command isEqual:@"Done"]) [NSApp terminate:self];
    }
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && [comparison handleKey:event]) return;
    [super sendEvent:event];
}
- (void)key:(unichar)ch {
    NSString *s = [NSString stringWithCharacters:&ch length:1];
    [self sendEvent:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:[self windowNumber] context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
}
- (void)dealloc {
    [selected release]; [last release];
    [super dealloc];
}
- (void)exercise {
    [self setTitle:@"Comparison probe"];
    comparison = [[[LMComparison alloc] initWithFrame:[[self contentView] bounds]] autorelease];
    [self setContentView:comparison];
    NSArray *keys = [NSArray arrayWithObjects:@"latest",@"first",@"lost",@"blank",nil];
    NSMutableArray *metadata = [NSMutableArray array];
    for (NSString *key in keys) {
        [metadata addObject:[NSDictionary dictionaryWithObjectsAndKeys:key,@"id",
            [NSDate dateWithTimeIntervalSince1970:1787148000-[metadata count]*90000],@"date",
            [metadata count] ? @"Before Save" : @"Before Restore",@"reason",@"Alex",@"author",nil]];
    }
    NSString *now = @"Field notes\n\nMeet at the pier at ten.\nBring coffee and a thermos.\n\nRoute\nFollow the old coast path.\nStop for lunch at the lighthouse.\nReturn before sunset.\n";
    [comparison configureTitle:@"Coast walk.txt" current:now versions:metadata target:self];
    [self makeKeyAndOrderFront:nil];
    [comparison focusSelection];
    if (getenv("LM_COMPARISON_PROBE")) { [NSApp run]; return; }
    LMRevisionText *before = nil, *after = nil;
    for (id view in [comparison subviews]) {
        if (![view isKindOfClass:[LMScrollView class]]) continue;
        LMRevisionText *body = [view documentView];
        if (![body isKindOfClass:[LMRevisionText class]]) continue;
        if (body->addition) after = body;
        else before = body;
    }
    assert(before && after && ![before isEditable] && ![after isEditable]);
    assert([[before string] isEqual:[self comparisonText:@"latest"]] && [[after string] isEqual:now]);
    assert([before->changes count] == 1 && [after->changes count] == 2);
    assert([[before accessibilityHelp] isEqual:@"Lines removed 3"]);
    assert([[after accessibilityHelp] isEqual:@"Lines added 3, 8"]);
    assert(NSLocationInRange([[before string] rangeOfString:@"nine"].location, [[before->changes firstObject] rangeValue]));
    assert(NSLocationInRange([now rangeOfString:@"ten"].location, [[after->changes firstObject] rangeValue]));
    assert(NSLocationInRange([now rangeOfString:@"lighthouse"].location, [[after->changes lastObject] rangeValue]));
    assert([[(id)[self firstResponder] accessibilityLabel] containsString:@"Before Restore"]);
    NSView *history = [comparison valueForKey:@"history"];
    LMSidebarToggle(comparison);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (![history isHidden] && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert([history isHidden] && ![(NSView *)[self firstResponder] isHiddenOrHasHiddenAncestor]);
    LMSidebarToggle(comparison);
    assert(![history isHidden]);
    [comparison focusSelection];
    [self key:NSDownArrowFunctionKey];
    assert([[before string] isEqual:[self comparisonText:@"first"]]);
    assert([(id)[self firstResponder] accessibilitySelected]);
    [self key:'\r'];
    assert([self firstResponder] == before);
    [before setSelectedRange:NSMakeRange(0,5)];
    [comparison refreshAppearance];
    [self setContentSize:NSMakeSize(320,272)];
    [self display];
    assert(![before isHiddenOrHasHiddenAncestor] && [after isHiddenOrHasHiddenAncestor]);
    assert([before selectedRange].length == 5);
    LMSidebarToggle(comparison);
    assert([history isHidden] && [before selectedRange].length == 5);
    LMSidebarToggle(comparison);
    assert(![history isHidden] && [before selectedRange].length == 5);
    LMBarButton *copyButton = [comparison valueForKey:@"copyButton"];
    LMBarButton *save = [comparison valueForKey:@"save"];
    LMBarButton *restore = [comparison valueForKey:@"restore"];
    assert(NSMinX([copyButton frame]) >= 0 && NSMaxX([restore frame]) <= 320);
    assert([copyButton accessibilityPerformPress]);
    assert([[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] isEqual:@"Field"]);
    assert([before selectedRange].length == 5);
    assert([save accessibilityPerformPress] && [last isEqual:@"Save a Copy…"] && [selected isEqual:@"first"]);
    assert([restore accessibilityPerformPress] && [last isEqual:@"Restore This Version"]);
    [comparison focusSelection];
    [self key:NSRightArrowFunctionKey];
    assert([before isHiddenOrHasHiddenAncestor] && ![after isHiddenOrHasHiddenAncestor]);
    assert(![restore accessibilityPerformPress] && ![save accessibilityPerformPress]);
    [self key:NSLeftArrowFunctionKey];
    assert([before selectedRange].length == 5);
    [self key:NSDownArrowFunctionKey];
    assert(![save isEnabled] && ![restore isEnabled] && ![before isSelectable]);
    [self key:NSEndFunctionKey];
    assert(![[before string] length] && [restore isEnabled] && [before isSelectable]);
    [self setContentSize:NSMakeSize(960,400)];
    [self display];
    assert(![before isHiddenOrHasHiddenAncestor] && ![after isHiddenOrHasHiddenAncestor]);
    [comparison configureTitle:@"Test" current:@"" versions:[[metadata reverseObjectEnumerator] allObjects] target:self];
    assert([[before string] isEqual:@""] && ![restore isEnabled] && [save isEnabled]);
    [self key:NSDownArrowFunctionKey];
    [self key:27];
    assert([last isEqual:@"Done"] && [selected isEqual:@"lost"]);
    assert([[comparison valueForKey:@"clear"] accessibilityPerformPress] && [last isEqual:@"Clear History…"]);
    [comparison configureTitle:@"Test" current:now versions:[NSArray array] target:self];
    [comparison focusSelection];
    [self display];
    assert(![restore isEnabled] && ![save isEnabled] && ![[comparison valueForKey:@"clear"] isEnabled]);
    assert([self firstResponder] == [comparison valueForKey:@"done"]);
    [self key:27];
    assert([last isEqual:@"Done"] && !selected);
    NSDictionary *longVersion = [NSDictionary dictionaryWithObjectsAndKeys:@"long",@"id",
        [NSDate dateWithTimeIntervalSince1970:1787148000],@"date",@"Before Save",@"reason",nil];
    NSString *extended = [[self comparisonText:@"long"] stringByAppendingString:@"Last line\n"];
    [comparison configureTitle:@"Test" current:extended versions:[NSArray arrayWithObject:longVersion] target:self];
    [comparison focusSelection];
    [self display];
    assert(NSMinY([before visibleRect]) > 0 && NSMinY([after visibleRect]) > 0);
    assert(![before->changes count] && [after->changes count] == 1);
    [self key:'\t'];
    assert([self firstResponder] == before && NSMinY([before visibleRect]) > 0);
    [self key:NSF6FunctionKey];
    assert([self firstResponder] == after);
    [self setContentSize:NSMakeSize(680,420)];
    [self display];
    assert([before isHiddenOrHasHiddenAncestor] && [self firstResponder] == after);
    [self setContentSize:NSMakeSize(872,420)];
    assert(![before isHiddenOrHasHiddenAncestor]);
    NSMutableArray *removed = [NSMutableArray array], *added = [NSMutableArray array];
    NSString *a = [@"" stringByPaddingToLength:2400 withString:@"A\n" startingAtIndex:0];
    NSString *b = [@"" stringByPaddingToLength:2400 withString:@"B\n" startingAtIndex:0];
    assert(!LMRevisionDiff(a,b,removed,added));
    assert([[removed firstObject] rangeValue].length == 2400 && [[added firstObject] rangeValue].length == 2400);
    puts("Version comparison, reflow, keyboard, copy and unavailable snapshots passed");
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    ComparisonProbe *window = [[ComparisonProbe alloc] initWithContentRect:NSMakeRect(0,0,1040,520)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window exercise];
    [window orderOut:nil];
    [window release];
    [pool drain];
    return 0;
}

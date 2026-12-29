// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNConnections.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#include <assert.h>

@interface ConnectionSink : NSObject {
@public
    NSDictionary *followed;
    BOOL placed, closed;
}
@end
@implementation ConnectionSink
- (void)followConnection:(NSDictionary *)row { followed = row; closed = !row; }
- (void)placeLink:(id)sender { placed = YES; }
@end

static NSDictionary *note(NSString *name, NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:name,@"id",name,@"title",reason,@"reason",nil];
}
static void press(NSWindow *window, unichar c) {
    NSString *key = [NSString stringWithCharacters:&c length:1];
    NSEvent *event = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil characters:key charactersIgnoringModifiers:key
        isARepeat:NO keyCode:0];
    [window sendEvent:event];
}
static void checkFrames(LMRowList *map) {
    NSUInteger count = [[map lumenAccessibilityItemIDs] count];
    for (NSUInteger i=0; i<count; i++) {
        NSRect r = [map rectForRow:i];
        assert(NSContainsRect([map bounds],r) && NSHeight(r) >= LMSizeTouchTarget);
        for (NSUInteger j=0; j<i; j++) assert(!NSIntersectsRect(r,[map rectForRow:j]));
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,1080,720)
        styleMask:NSTitledWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window makeKeyAndOrderFront:nil];
    ConnectionSink *sink = [[[ConnectionSink alloc] init] autorelease];
    NSArray *incoming = [NSArray arrayWithObjects:note(@"Project brief",@"Links here"),
        note(@"Design review",@"Links here"),note(@"Testing",@"Links here"),note(@"Research",@"Links here"),nil];
    NSArray *outgoing = [NSArray arrayWithObjects:note(@"Design review",@"Linked note"),
        note(@"Decision log",@"Excerpt"),nil];
    NSArray *related = [NSArray arrayWithObjects:note(@"Open questions",@"Shared tag · #payments"),
        note(@"Sprint notes",@"Both mention “balance”"),note(@"Release checklist",@"Shared tag · #launch"),nil];
    NSDictionary *data = [NSDictionary dictionaryWithObjectsAndKeys:incoming,@"incoming",outgoing,@"outgoing",
        related,@"related",[NSArray arrayWithObject:@"Wireframes"],@"unresolved",nil];
    LNConnectionsView *view = [LNConnectionsView showIn:[window contentView] title:@"Deposit Funds"
        connections:data owner:sink];
    [window display];
    LMRowList *map = (LMRowList *)[window firstResponder];
    assert([map isKindOfClass:[LMRowList class]]);
    assert([[NSSet setWithArray:[map lumenAccessibilityItemIDs]] count]==9);
    assert([[map accessibilityLabel] containsString:@"Wireframes"]);
    checkFrames(map);
    assert(NSMinX([map rectForRow:0]) != NSMinX([map rectForRow:4]));
    press(window,'\t');
    assert([[window firstResponder] isKindOfClass:[LMBarButton class]]);
    press(window,'\t');
    press(window,'\r');
    assert(sink->placed); sink->placed = NO;
    press(window,'\t');
    assert([window firstResponder]==map);
    press(window,NSRightArrowFunctionKey);
    assert([map focusedRow] == 4);
    press(window,NSLeftArrowFunctionKey);
    assert([map focusedRow] == 0);
    press(window,NSDownArrowFunctionKey);
    press(window,'\r');
    assert(sink->followed == [incoming objectAtIndex:1]);
    [window setContentSize:NSMakeSize(320,560)];
    [window display];
    checkFrames(map);
    assert(NSMinX([map rectForRow:0]) == NSMinX([map rectForRow:4]));
    press(window,NSEndFunctionKey);
    assert(NSIntersectsRect([map visibleRect],[map rectForRow:8]));
    press(window,'\r');
    assert(sink->followed == [related lastObject]);
    assert([map lumenAccessibilityActivateAtIndex:3] && sink->followed == [incoming lastObject]);
    NSRect r = [map rectForRow:4];
    NSPoint center = [map convertPoint:NSMakePoint(NSMidX(r),NSMidY(r)) toView:nil];
    [map mouseDown:[NSEvent mouseEventWithType:NSLeftMouseDown location:center modifierFlags:0
        timestamp:0 windowNumber:[window windowNumber] context:nil eventNumber:1 clickCount:1 pressure:1]];
    assert(sink->followed == [outgoing firstObject]);
    press(window,27);
    assert(sink->closed);
    [view removeFromSuperview];
    sink->closed = NO;
    [window setContentSize:NSMakeSize(1080,720)];
    view = [LNConnectionsView showIn:[window contentView] title:@"Decision log"
        connections:[NSDictionary dictionaryWithObject:outgoing forKey:@"outgoing"] owner:sink];
    map = (LMRowList *)[window firstResponder];
    checkFrames(map);
    [window setContentSize:NSMakeSize(320,440)];
    [[NSUserDefaults standardUserDefaults] setDouble:2 forKey:@"LumenTextScale"];
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAppearanceDidChangeNotification object:nil];
    [window display];
    checkFrames(map);
    assert(NSHeight([map rectForRow:0]) >= 2*LMSizeTouchTarget);
    [view removeFromSuperview];
    view = [LNConnectionsView showIn:[window contentView] title:@"New note" connections:[NSDictionary dictionary] owner:sink];
    [window display];
    press(window,'\r');
    assert(sink->placed);
    press(window,27);
    assert(sink->closed);
    [view removeFromSuperview];
    [window close];
    [pool drain];
    return 0;
}

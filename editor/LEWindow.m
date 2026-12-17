// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"

// The Wayland backend maps Control to Command. X11 configurations can
// deliver either mask. Handle each chord once before AppKit's field bindings.
@implementation LEWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LEEditor *c = [self delegate];
    if (!c || !c->tab) return [super performKeyEquivalent:event];
    NSString *s = [[event charactersIgnoringModifiers] lowercaseString];
    NSUInteger flags = [event modifierFlags];
    if ([s length] == 1 && [s characterAtIndex:0] == 27 && c->showFind) {
        [c command:@"Hide Find"];
        return YES;
    }
    if (flags & (NSCommandKeyMask | NSControlKeyMask)) {
        BOOL shift = (flags & NSShiftKeyMask) != 0;
        if ([s isEqual:@"s"] && shift) {
            [c command:@"Save As…"];
            return YES;
        }
        if ([s isEqual:@"z"] && shift) {
            [c command:@"Redo"];
            return YES;
        }
        NSArray *keys =
            List(@"=", @"+", @"-", @"0", @"n", @"t", @"w", @"s", @"f", @"g", @"o", @"[", @"]", @"q");
        NSArray *commands =
            List(@"Zoom In", @"Zoom In", @"Zoom Out", @"Reset Zoom", @"New Tab", @"New Tab", @"Close Tab",
                 @"Save", @"Find…", @"Go to Line…", @"Open…", @"Previous Tab", @"Next Tab", @"Quit Editor");
        NSUInteger index = [keys indexOfObject:s];
        if (index != NSNotFound) {
            [c command:[commands objectAtIndex:index]];
            return YES;
        }
        if ([self firstResponder] == c->text) {
            if ([c offersFormatting] && [List(@"b", @"i", @"k") containsObject:s]) {
                [c command:[s isEqual:@"b"] ? @"Bold" : [s isEqual:@"i"] ? @"Italic" : @"Link"];
                return YES;
            }
            if ([s isEqual:@"z"] || [s isEqual:@"y"]) {
                [c command:[s isEqual:@"z"] ? @"Undo" : @"Redo"];
                return YES;
            }
            if ([s isEqual:@"a"]) {
                [c->text selectAll:nil];
                return YES;
            }
            if ([s isEqual:@"c"]) {
                [c->text copy:nil];
                return YES;
            }
            if ([s isEqual:@"v"]) {
                [c->text paste:nil];
                return YES;
            }
            if ([s isEqual:@"x"]) {
                [c->text cut:nil];
                return YES;
            }
        }
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && (([event modifierFlags] & NSControlKeyMask) || [[event charactersIgnoringModifiers] isEqual:@"\033"]) &&
        [self performKeyEquivalent:event])
        return;
    [super sendEvent:event];
}
@end

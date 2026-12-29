// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"

// The Wayland backend maps Control to Command. X11 configurations can
// deliver either mask. Handle each chord once before AppKit's field bindings.
@implementation LEEditor (Navigation)
- (BOOL)navigateBars:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return NO;
    unichar ch = [key characterAtIndex:0];
    if (ch != 9 && ch != 25 && ch != NSF6FunctionKey) return NO;
    BOOL reverse = ([event modifierFlags] & NSShiftKeyMask) || ch == 25;
    id focus = [window firstResponder];
    NSMutableArray *regions = [NSMutableArray arrayWithObject:List(text)];
    for (LEPanel *bar in List(status,strip,toolbar,find)) {
        if (bar == toolbar && ![self showsMarkdownControls]) continue;
        if (bar == find && !showFind) continue;
        if (![bar isHiddenOrHasHiddenAncestor] && [bar->order count]) [regions addObject:bar->order];
    }
    for (NSArray *items in regions) {
        for (id control in items) {
            if (control != focus && (![control isKindOfClass:[NSTextField class]] || [control currentEditor] != focus)) continue;
            NSArray *choices = items;
            NSUInteger i = [items indexOfObject:control];
            if (ch == NSF6FunctionKey) {
                choices = regions;
                i = [regions indexOfObject:items];
            } else if ((ch != 9 && ch != 25) || control == (id)text) return NO;
            NSUInteger count = [choices count];
            id next = [choices objectAtIndex:(i + count + (reverse ? -1 : 1)) % count];
            return [window makeFirstResponder:choices == regions ? [next firstObject] : next];
        }
    }
    return NO;
}
@end
@interface LEEditor (LEDocumentMenuActions)
- (BOOL)canRevealTab:(LETab *)target;
- (void)revealTab:(LETab *)target;
@end

@implementation LEWindow
- (NSMenu *)lumenDocumentMenu {
    LEEditor *editor = [self delegate];
    if (!editor || !editor->tab || editor->comparison || [LMReview activeIn:self] || [LMPrintSheet activeIn:self]) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Document"] autorelease];
    for (NSString *name in List(@"Version History…", @"Save As…", @"Save a Copy…", @"Reveal in Files", @"Print…", @"Open Beside")) {
        NSMenuItem *item = [menu addItemWithTitle:name action:@selector(documentAction:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:editor->tab];
        [item setEnabled:[self validateMenuItem:item]];
    }
    return menu;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    LEEditor *editor = [self delegate];
    if (!editor || !editor->tab || editor->comparison || editor->busy ||
        [LMReview activeIn:self] || [LMPrintSheet activeIn:self]) return NO;
    LETab *target = [item representedObject] ?: editor->tab;
    if (![editor->tabs containsObject:target]) return NO;
    NSString *title = [item title];
    if ([title isEqual:@"Reveal in Files"]) return [editor canRevealTab:target];
    if ([title isEqual:@"Version History…"]) {
        NSMenuItem *probe = [[[NSMenuItem alloc] initWithTitle:@"Version History" action:NULL keyEquivalent:@""] autorelease];
        return [editor validateMenuItem:probe];
    }
    return [editor validateMenuItem:item];
}
- (void)documentAction:(id)sender {
    LEEditor *editor = [self delegate];
    LETab *target = [sender representedObject];
    if (!editor || editor->comparison || editor->busy ||
        [LMReview activeIn:self] || [LMPrintSheet activeIn:self] ||
        !target || ![editor->tabs containsObject:target]) return;
    if (editor->tab != target) [editor activate:target];
    NSString *title = [sender title];
    if ([title isEqual:@"Version History…"] || [title isEqual:@"Version History"])
        [editor command:@"Version History"];
    else if ([title isEqual:@"Reveal in Files"])
        [editor revealTab:target];
    else
        [editor command:title];
}
- (NSString *)lumenDocumentTitle {
    LEEditor *editor = [self delegate];
    return editor && editor->tab ? [editor titleForTab:editor->tab] : nil;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LEEditor *c = [self delegate];
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:self];
    if (printSheet) {
        if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"] &&
            ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) [printSheet cancel:self];
        else if (![printSheet performKeyEquivalent:event] && !([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) return NO;
        return YES;
    }
    LMReview *sheet = [LMReview activeIn:self];
    if (sheet) {
        if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"] &&
            ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) [sheet cancel:self];
        else if (![sheet performKeyEquivalent:event] && !([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) return NO;
        return YES;
    }
    if (!c || !c->tab) return [super performKeyEquivalent:event];
    NSString *s = [[event charactersIgnoringModifiers] lowercaseString];
    NSUInteger flags = [event modifierFlags];
    if (c->comparison) {
        if ([c->comparison handleKey:event]) return YES;
        if (!(flags & (NSCommandKeyMask|NSControlKeyMask))) return NO;
        if ([s isEqual:@"w"] || [s isEqual:@"h"]) [c endHistory];
        if ([s isEqual:@"q"]) [NSApp terminate:self];
        return YES;
    }
    if ([s length] == 1 && [s characterAtIndex:0] == 27 && c->showFind) {
        [c command:@"Hide Find"];
        return YES;
    }
    if (flags & (NSCommandKeyMask | NSControlKeyMask)) {
        BOOL shift = (flags & NSShiftKeyMask) != 0;
        if ([s isEqual:@"\t"] || [s isEqual:@"\031"]) {
            [c command:shift || [s isEqual:@"\031"] ? @"Previous Tab" : @"Next Tab"];
            return YES;
        }
        if (shift && [s length] && ([s characterAtIndex:0] == NSPageUpFunctionKey || [s characterAtIndex:0] == NSPageDownFunctionKey)) {
            [c command:[s characterAtIndex:0] == NSPageUpFunctionKey ? @"Move Tab Left" : @"Move Tab Right"];
            return YES;
        }
        if ([s isEqual:@"w"] && shift) { [c closeWindow]; return YES; }
        if ([s isEqual:@"h"]) { [c command:shift ? @"Version History" : @"Replace…"]; return YES; }
        if ([s isEqual:@"n"] && (shift || (flags & NSAlternateKeyMask))) {
            [c command:shift ? @"New Window" : @"Open Beside"];
            return YES;
        }
        if ([s isEqual:@"s"] && shift) {
            [c command:@"Save As…"];
            return YES;
        }
        if ([s isEqual:@"z"] && shift) {
            [c command:@"Redo"];
            return YES;
        }
        NSArray *keys =
            List(@"=", @"+", @"-", @"0", @"n", @"t", @"w", @"s", @"p", @"f", @"g", @"o", @"[", @"]", @"q");
        NSArray *commands =
            List(@"Zoom In", @"Zoom In", @"Zoom Out", @"Reset Zoom", @"New Tab", @"New Tab", @"Close Tab",
                 @"Save", @"Print…", @"Find…", @"Go to Line…", @"Open…", @"Previous Tab", @"Next Tab", @"Quit Editor");
        NSUInteger index = [keys indexOfObject:s];
        if (index != NSNotFound) {
            [c command:[commands objectAtIndex:index]];
            return YES;
        }
        if ([self firstResponder] == c->text) {
            if ([s length] == 1 && ([s characterAtIndex:0] == NSHomeFunctionKey ||
                                    [s characterAtIndex:0] == NSEndFunctionKey)) {
                BOOL start = [s characterAtIndex:0] == NSHomeFunctionKey;
                NSRange range = c->tab->selection;
                NSUInteger length = [c->tab->doc->buffer length];
                c->tab->selection = !shift ? NSMakeRange(start ? 0 : length,0) :
                    (start ? NSMakeRange(0,NSMaxRange(range)) : NSMakeRange(range.location,length-range.location));
                [c showSelection];
                return YES;
            }
            if ([c offersFormatting] && [List(@"b", @"i", @"k") containsObject:s]) {
                [c command:[s isEqual:@"b"] ? @"Bold" : [s isEqual:@"i"] ? @"Italic" : @"Link"];
                return YES;
            }
            if ([s isEqual:@"\r"] && [[c selectedCheckboxes] count]) {
                [c command:@"Check or Uncheck"];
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
    if ([event type] == NSKeyDown) {
        LEEditor *editor = [self delegate];
        if (editor && [[event charactersIgnoringModifiers] isEqual:@"\033"] && [editor->strip cancelTabDrag]) return;
        if ((editor && editor->comparison) || [LMReview activeIn:self] || [LMPrintSheet activeIn:self] || ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) ||
            [[event charactersIgnoringModifiers] isEqual:@"\033"]) {
            if ([self performKeyEquivalent:event]) return;
        } else if ([editor navigateBars:event]) return;
    }
    [super sendEvent:event];
}
@end

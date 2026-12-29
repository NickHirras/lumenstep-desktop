// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../../kit/LumenScroll.h"
#include <assert.h>

static NSButton *ButtonTitled(NSView *root, NSString *title) {
    if ([root isKindOfClass:[NSButton class]] && [[(NSButton *)root title] isEqual:title]) return (NSButton *)root;
    for (NSView *view in [root subviews]) {
        NSButton *found = ButtonTitled(view, title);
        if (found) return found;
    }
    return nil;
}
static void SpinUntilMatches(LEEditor *c) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while ((!c->matches || c->busy) && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(c->matches && !c->busy);
}
// Blank lines after "fi" and "fl" ligatures used to borrow the next line's rect.
static void CheckLineRects(LEEditor *c, NSString *source) {
    [c->tab->doc->buffer setString:source];
    c->tab->selection = NSMakeRange(0, 0);
    [c refresh];
    CGFloat bottom = 0;
    NSUInteger lines = [c->tab->doc->buffer lineCount];
    for (NSUInteger i = 0; i < lines; i++) {
        NSRect r = [c->text lineRectAt:[c->tab->doc->buffer startOfLine:i]];
        assert(NSHeight(r) > 8 && NSMinY(r) >= bottom - 1);
        assert(!i || NSMinY(r) - bottom < NSHeight(r)); // no line skipped
        bottom = NSMaxY(r);
    }
}
static void CheckHighlight(LEEditor *c, NSRange active, NSRange passive) {
    assert([c->text selectionIsMatch] && NSEqualRanges(c->tab->selection, active));
    assert([c->text matchFill:active] == (c->palette.dark ? 0xffc338 : 0xffa600));
    assert([c->text matchFill:passive] == (c->palette.dark ? 0x4d4023 : 0xffebb0));
    NSDictionary *attrs = [c->text selectedTextAttributes];
    assert([[attrs objectForKey:NSBackgroundColorAttributeName] isEqual:LMRawColor([c->text matchFill:active])]);
    assert([[attrs objectForKey:NSForegroundColorAttributeName] isEqual:LMRawColor(0x241600)]);
    assert([c->query currentEditor] && [c->window firstResponder] == [c->query currentEditor]);
    [c->text display];
}
static void CheckCleared(LEEditor *c) {
    assert(!c->matches && ![c->text selectionIsMatch]);
    NSDictionary *attrs = [c->text selectedTextAttributes];
    assert([[attrs objectForKey:NSBackgroundColorAttributeName] isEqual:LMRawColor(c->palette.accentSoft)]);
    assert([[attrs objectForKey:NSForegroundColorAttributeName] isEqual:LMRawColor(c->palette.ink)]);
}
static void CheckFind(LEEditor *c) {
    LETab *t = c->tab;
    BOOL dirty = t->doc->dirty;
    NSUInteger undo = [[t->doc->history valueForKey:@"canUndo"] boolValue];
    NSAttributedString *before = [[[c->text textStorage] copy] autorelease];
    t->selection = NSMakeRange(10, 0);
    [c showSelection];
    [c command:@"Find…"];
    [c->query setStringValue:@"the"];
    [c updateMatchCount:nil];
    SpinUntilMatches(c);
    NSUInteger count = [c->matches length] / sizeof(NSRange);
    const NSRange *r = [c->matches bytes];
    assert(count == 12);
    for (NSUInteger i = 0; i < count; i++)
        assert([[[t->doc->buffer substringWithRange:r[i]] lowercaseString] isEqual:@"the"]);
    NSRange first = r[1], second = r[2];
    assert([t->doc->buffer lineAt:first.location] == [t->doc->buffer lineAt:second.location]);
    for (NSString *theme in List(@"Light", @"Dark", @"Light")) {
        [c command:theme];
        assert(c->palette.dark == [theme isEqual:@"Dark"]);
        CheckHighlight(c, first, second);
        [c command:@"Next"];
        SpinUntilMatches(c);
        CheckHighlight(c, second, first);
        [c command:@"Previous"];
        SpinUntilMatches(c);
        CheckHighlight(c, first, second);
    }
    assert(t->doc->dirty == dirty && [[t->doc->history valueForKey:@"canUndo"] boolValue] == undo);
    assert([[[c->text textStorage] string] isEqual:[before string]]);
    for (NSUInteger i = 0; i < [before length]; i++)
        assert(![[c->text textStorage] attribute:NSBackgroundColorAttributeName atIndex:i effectiveRange:NULL]);
    [c->query setStringValue:@""];
    [c updateMatchCount:nil];
    CheckCleared(c);
    [c->query setStringValue:@"the"];
    [c updateMatchCount:nil];
    SpinUntilMatches(c);
    [c command:@"Hide Find"];
    CheckCleared(c);
    // A page change must fetch the new page's matches.
    [t->doc->buffer setString:[@"" stringByPaddingToLength:200000 withString:@"the line\n" startingAtIndex:0]];
    t->selection = NSMakeRange(0, 0);
    [c showSelection];
    [c command:@"Find…"];
    SpinUntilMatches(c);
    [c browse:150000];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (c->matchBase != t->base && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(t->base && c->matchBase == t->base);
    assert(NSLocationInRange(((const NSRange *)[c->matches bytes])->location, NSMakeRange(t->base - 3, 32768)));
    [c command:@"Hide Find"];
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LEEditor *c = [LEEditor new];
    [c build];
    [c command:@"New Tab"];
    assert([c->strip isHidden]);
    NSString *notes =
        @"# The light before sunrise\n\nNorth Shore · Lake Superior · October 12\n\n"
         "We reached the water just as the first strip of blue appeared above the pines.\n"
         "The lake was still dark enough to hold a few stars.\n\n## 06:18 · At the breakwater\n\n"
         "A freighter crossed the horizon from east to west. For a moment its lights\n"
         "seemed to float in the sky. Then the far shore came into view, and the ship\n"
         "settled back onto the water.\n";
    CheckLineRects(c, notes);
    CheckLineRects(c, [notes stringByAppendingString:@"\n\n"]);
    CheckLineRects(c, @"\n\n");
    CheckLineRects(c, @"first\n\nfloat\n\nno final newline");
    CheckLineRects(c, @"");
    CheckLineRects(c, notes);
    CheckFind(c);
    assert(!c->tab->doc->dirty);
    [c command:@"New Tab"];
    LETab *t = c->tab;
    [c command:@"Undo"];
    [c command:@"UTF-8"];
    [c command:@"LF"];
    assert(!t->doc->dirty);
    NSString *source = [@"" stringByPaddingToLength:900000 withString:@"12345678\n" startingAtIndex:0];
    [t->doc->buffer appendString:source];
    [c refresh];
    assert([[c->text string] length] <= 32768);
    [c command:@"Go to Line…"];
    [c->jump setIntegerValue:95000];
    [c command:@"Go"];
    assert(t->selection.location == 94999 * 9 && t->base > 0);
    [c browse:30];
    assert(c->detached && t->selection.location == 94999 * 9);
    [c showSelection];
    assert(!c->detached);
    [c->text insertText:@"🙂"];
    assert([t->doc->buffer length] == 900002 && t->doc->dirty);
    [c command:@"Undo"];
    assert([source isEqual:t->doc->buffer]);
    [c->text selectAll:nil];
    assert(t->selection.length == 900000 && [[c->text string] length] <= 32768);
    [c->text insertText:@"replacement"];
    assert([t->doc->buffer isEqual:@"replacement"]);
    [c command:@"Undo"];
    assert([source isEqual:t->doc->buffer]);
    [c command:@"New Tab"];
    assert([[c->tab title] isEqual:@"Untitled"]);
    [c->text insertText:@"ab\r\ncd\ref"];
    assert([c->tab->doc->buffer isEqual:@"ab\ncd\nef"]);
    assert([[c->tab title] isEqual:@"ab"]);
    [c command:@"Word Wrap"];
    [c command:@"Line Numbers"];
    [c command:@"Dark"];
    assert(c->palette.dark && !c->tab->wrap && !c->tab->numbers);
    [c command:@"Zoom In"];
    assert(fabs(c->tab->zoom - 110) < 1e-8);
    NSPoint zoomPoint = NSMakePoint(30,30);
    [c->text lumenSetZoom:1.103 at:zoomPoint phase:LMZoomStep];
    assert(fabs([c->text lumenZoomScale] - 1.103) < 1e-8);
    [c->text lumenSetZoom:1.103 at:zoomPoint phase:LMZoomBegin];
    [c->text lumenSetZoom:1.37 at:zoomPoint phase:LMZoomChange];
    [c->text lumenSetZoom:1.4 at:zoomPoint phase:LMZoomChange];
    assert(fabs([c->text lumenZoomScale] - 1.4) < 1e-8);
    [c->text lumenSetZoom:1.103 at:zoomPoint phase:LMZoomCancel];
    assert(fabs([c->text lumenZoomScale] - 1.103) < 1e-8);
    [c command:@"Previous Tab"];
    assert(c->tab == t && t->zoom == 100);
    [c command:@"Light"];
    assert(!c->palette.dark);
    // Hidden commands must leave the focus order, and each visible command
    // must fit through both toolbar breakpoints and at the compact minimum.
    assert(![c->strip isHidden]);
    [c command:@"Move Tab Left"];
    assert([c->tabs firstObject] == t);
    [c command:@"Move Tab Right"];
    assert([c->tabs objectAtIndex:1] == t);
    [c command:@"New Tab"];
    assert([c->tabs objectAtIndex:2] == c->tab);
    [c command:@"Markdown"];
    [c command:@"Replace…"];
    for (NSString *width in [@"320 399 400 649 650 759 760 960 1500" componentsSeparatedByString:@" "]) {
        [c->window setContentSize:NSMakeSize([width integerValue],560)];
        for (LEPanel *bar in List(c->strip,c->status,c->toolbar,c->find)) {
            assert(![bar isHidden] && [bar->order count]);
            if (bar == c->strip) {
                NSMutableArray *chrome = [NSMutableArray array];
                if (bar->tabScroll && ![bar->tabScroll isHidden]) [chrome addObject:bar->tabScroll];
                if (bar->tabAddBtn && ![bar->tabAddBtn isHidden]) [chrome addObject:bar->tabAddBtn];
                if (bar->allTabsBtn && ![bar->allTabsBtn isHidden]) [chrome addObject:bar->allTabsBtn];
                for (NSView *v in chrome) {
                    assert(NSContainsRect([bar bounds], [v frame]));
                    assert(NSHeight([v frame]) >= LMSizeTarget);
                    if (v != bar->tabScroll) assert(NSWidth([v frame]) >= LMSizeTarget);
                    for (NSView *peer in chrome)
                        assert(v == peer || !NSIntersectsRect([v frame], [peer frame]));
                }
                for (NSView *v in bar->order) {
                    assert(![v isHidden] && NSContainsRect([[v superview] bounds], [v frame]));
                    assert(NSWidth([v frame]) >= LMSizeTarget && NSHeight([v frame]) >= LMSizeTarget);
                }
                for (NSView *tb in bar->tabButtons) {
                    assert(NSWidth([tb frame]) >= 2 * LMSizeTarget);
                    for (NSView *peer in bar->tabButtons)
                        assert(tb == peer || !NSIntersectsRect([tb frame], [peer frame]));
                }
                continue;
            }
            for (NSView *v in bar->order) {
                assert(![v isHidden] && NSContainsRect([bar bounds],[v frame]));
                assert(NSWidth([v frame]) >= LMSizeTarget && NSHeight([v frame]) >= LMSizeTarget);
                for (NSView *peer in bar->order)
                    assert(v == peer || !NSIntersectsRect([v frame],[peer frame]));
            }
        }
    }
    assert([c->query currentEditor]);
    [c command:@"Hide Find"];
    [c closeTab];
    assert(c->tab == [c->tabs lastObject] && [c->tabs count] == 3);
    // Explicitly closing a modified scratch tab prompts to protect unsaved text.
    [c closeTab];
    LMReview *sheet = [LMReview activeIn:c->window];
    assert(sheet);
    // Save is the one filled button, at the trailing edge. Losing the text is
    // red ink at the leading edge, and Cancel still answers Return.
    NSButton *save = ButtonTitled(sheet, @"Save"), *keep = ButtonTitled(sheet, @"Cancel");
    NSButton *discard = ButtonTitled(sheet, @"Discard Changes");
    assert([save lmButtonRole] == LMButtonRolePrimary && [keep lmButtonRole] == LMButtonRoleSecondary);
    assert([discard lmButtonRole] == LMButtonRoleDestructiveAlternative);
    assert([c->window defaultButtonCell] == [keep cell]);
    assert(NSMaxX([discard frame]) < NSMinX([keep frame]) && NSMaxX([keep frame]) < NSMinX([save frame]));
    [c command:@"New Tab"];
    assert([c->tabs count] == 3);
    [sheet cancel:nil];
    assert(![LMReview activeIn:c->window] && [c->tabs count] == 3);
    // Closing the Editor window parks all open tabs and drafts silently with no prompt.
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    c->session = [[LESession alloc] initAt:dir];
    [c closeWindow];
    assert(!c->window && ![c->windows count]);
    NSUInteger active = 0;
    NSArray *restored = [c->session restore:&active errors:[NSMutableArray array]];
    assert([restored count] == 3 && active == 2 && [[[restored lastObject] title] isEqual:@"ab"]);
    [c->session release];
    c->session = nil;
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    assert(LEStep(400,1) == 400 && LEStep(50,-1) == 50 && LEStep(110,-1) == 100);
    [pool drain];
    return 0;
}

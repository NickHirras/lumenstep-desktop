// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>
#include "open.h"

static void paste(LEEditor *editor, NSString *s) {
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb declareTypes:List(NSStringPboardType) owner:nil];
    [pb setString:s forType:NSStringPboardType];
    [editor->text paste:nil];
}

static void checkDelays(NSMenu *delay, NSInteger seconds) {
    [delay update];
    assert([delay numberOfItems] == 5);
    for (NSMenuItem *item in [delay itemArray]) {
        assert([item changesState]);
        assert([item state] == ([[item title] integerValue] == seconds ? NSOnState : NSOffState));
    }
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LEEditor *c = [LEEditor new];
    [c build];
    [c command:@"New Tab"];
    assert([c->toolbar isHidden]);
    [c->text insertText:@"What are we doing...\n"];
    assert([c->mode isEqual:@"Plain Text"] && [c->toolbar isHidden]);
    [c command:@"New Tab"];
    NSMenu *app = [[[NSApp mainMenu] itemWithTitle:@"Editor"] submenu];
    assert([app itemWithTitle:@"Quit Editor"]);
    NSMenu *settings = [[app itemWithTitle:@"Settings"] submenu];
    assert(![settings itemWithTitle:@"Delay"]);
    NSMenu *save = [[settings itemWithTitle:@"Auto Save"] submenu];
    NSMenu *delay = [[save itemWithTitle:@"After Delay"] submenu];
    checkDelays(delay, 0);
    [c action:[delay itemWithTitle:@"2 seconds"]];
    checkDelays(delay, 2);
    [c action:[delay itemWithTitle:@"3 seconds"]];
    checkDelays(delay, 3);
    assert([Preferences integerForKey:@"Delay"] == 3);
    assert([[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"]);
    [c command:@"Off"];
    checkDelays(delay, 0);

    assert(!LELooksLikeMarkdown(@"This is #1.\nHello world."));
    assert(LELooksLikeMarkdown(@"- first\n- second"));
    assert(LELooksLikeMarkdown(@"| A | B |\n|---|---|"));
    NSString *source = @"# Title\n**Bright** and *blue* [sky](https://example.org)\n- Steps\n"
                       "| Item | Time |\n| --- | --- |\n| Walk | 8am |\n"
                       "```\n**raw**\n```\n🙂";
    [c command:@"Markdown Formatting"];
    paste(c, source);
    assert(!c->markdown && [c->mode isEqual:@"Plain Text"] && [c->toolbar isHidden]);
    [c command:@"Markdown Formatting"];
    [c command:@"New Tab"];
    paste(c, source);
    LETab *t = c->tab;
    LEText *v = c->text;
    assert(c->markdown && ![c->toolbar isHidden] && [t->doc->buffer isEqual:source]);
    assert([[v string] isEqual:@"Title\nBright and blue sky\n• Steps\nItem\tTime\nWalk\t8am\n```\n**raw**\n```\n🙂"]);
    NSFont *heading = [[v textStorage] attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    NSFont *body = [[v textStorage] attribute:NSFontAttributeName atIndex:13 effectiveRange:NULL];
    assert([heading pointSize] > [body pointSize]);
    [v setSelectedRange:[[v string] rangeOfString:@"sky"]];
    assert(NSEqualRanges(t->selection, [source rangeOfString:@"sky"]));
    [c command:@"Source"];
    assert(!c->markdown && ![c->toolbar isHidden] && [[v string] isEqual:source]);
    [c command:@"Formatted"];
    assert(NSEqualRanges([v selectedRange], [[v string] rangeOfString:@"sky"]));
    [v insertText:@"sea"];
    assert([t->doc->buffer rangeOfString:@"[sea](https://example.org)"].length);
    [v setSelectedRange:[[v string] rangeOfString:@"Walk"]];
    paste(c, @"Run");
    assert([t->doc->buffer rangeOfString:@"| Run | 8am |"].length);
    [v setSelectedRange:[[v string] rangeOfString:@"Bright"]];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    [v deleteBackward:nil];
    assert([t->doc->buffer hasPrefix:@"# Title\n and"]);
    [c command:@"Undo"];
    assert([t->doc->buffer hasPrefix:@"# Title\n**Bright**"]);
    [v setSelectedRange:[[v string] rangeOfString:@"ght and bl"]];
    [v insertText:@" / "];
    assert([t->doc->buffer hasPrefix:@"# Title\n**Bri** / *ue*"]);
    [v selectAll:nil];
    [v insertText:@"Now"];
    assert([t->doc->buffer isEqual:@"Now"]);
    [c command:@"Bold"];
    [v insertText:@"a"];
    [v insertText:@"b"];
    assert([t->doc->buffer isEqual:@"Now**ab**"]);
    [c command:@"Source"];
    [c command:@"New Tab"];
    assert([c->toolbar isHidden]);
    [c command:@"Previous Tab"];
    assert(c->tab == t && ![c->toolbar isHidden]);
    assert(!c->markdown && [[v string] isEqual:t->doc->buffer]);
    [c command:@"Formatted"];
    [v setSelectedRange:[[v string] rangeOfString:@"ab"]];
    [c command:@"Italic"];
    assert([t->doc->buffer isEqual:@"Now***ab***"] && [[v string] isEqual:@"Nowab"]);
    assert(NSEqualRanges([v selectedRange], [[v string] rangeOfString:@"ab"]));
    [c command:@"Bold"];
    assert([t->doc->buffer isEqual:@"Now*ab*"] && [[v string] isEqual:@"Nowab"]);
    [c command:@"Heading"];
    assert([t->doc->buffer isEqual:@"# Now*ab*"] && [[v string] isEqual:@"Nowab"]);
    [c command:@"Heading"];
    assert([t->doc->buffer isEqual:@"Now*ab*"]);

    [c command:@"Spelling"];
    [c command:@"Autocorrect"];
    [v selectAll:nil];
    [v insertText:@"**wrongg**"];
    [v insertText:@" "];
    assert([t->doc->buffer isEqual:@"**wrong** "]);
    assert(t->selection.location == [t->doc->buffer length]);
    [c command:@"Autocorrect"];
    [c command:@"Spelling"];

    // A page has fewer visible characters than source characters. Editing on
    // the next page must still address the correct line in the whole file.
    [c command:@"New Tab"];
    NSString *large = [@"" stringByPaddingToLength:50000 withString:@"**word**\n\n" startingAtIndex:0];
    paste(c, large);
    assert(c->markdown && c->tab->base > 0);
    [v setSelectedRange:[[v string] rangeOfString:@"word" options:NSBackwardsSearch]];
    [v insertText:@"last"];
    assert([c->tab->doc->buffer hasSuffix:@"**word**\n\n**last**\n\n"]);
    [v selectAll:nil];
    [v insertText:@"short"];
    assert([c->tab->doc->buffer isEqual:@"short"]);
    [c command:@"New Tab"];
    [c command:@"Plain Text"];
    paste(c, source);
    assert(!c->markdown && [c->mode isEqual:@"Plain Text"] && [c->toolbar isHidden]);
    [c command:@"Markdown"];
    assert(c->markdown && ![c->toolbar isHidden]);
    [c command:@"Markdown Formatting"];
    assert(!c->markdown && [[v string] isEqual:source]);
    [c command:@"Markdown Formatting"];
    assert(c->markdown && [c->tab->doc->buffer isEqual:source]);
    assert([LEStripMarkdown(@"[sky](https://example.org)") isEqual:@"sky"]);
    // Round-trip the actual file. Switching views must leave undo and dirty
    // state alone. Turning on delayed saving also picks up a pending edit.
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    c->session = [[LESession alloc] initAt:dir];
    c->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    assert(c->session && ![c->session forward:[NSArray array] recordRecent:YES line:0 guarded:NO]);
    NSString *path = [dir stringByAppendingPathComponent:@"draft.md"];
    assert([source writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    openFile(c, path);
    t = c->tab;
    assert(c->markdown);
    [c command:@"Source"];
    [c command:@"Formatted"];
    assert(!t->doc->dirty && ![t->doc->history canUndo] && [t->doc->buffer isEqual:source]);
    [v setSelectedRange:[[v string] rangeOfString:@"blue"]];
    [v insertText:@"green"];
    assert(t->doc->dirty && !t->doc->timer);
    [c action:[delay itemWithTitle:@"1 second"]];
    assert(t->doc->timer);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (t->doc->dirty && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    assert(!t->doc->dirty);
    NSString *saved = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    assert([saved isEqual:[source stringByReplacingOccurrencesOfString:@"blue" withString:@"green"]]);
    // Incomplete heading marker stays visible until text follows, and Backspace at column 0 strips a hidden heading prefix.
    [c command:@"New Tab"];
    [c command:@"Markdown"];
    [v insertText:@"#"];
    assert([[v string] isEqual:@"#"] && [c->tab->doc->buffer isEqual:@"#"]);
    [v insertText:@" "];
    assert([[v string] isEqual:@"# "] && [c->tab->doc->buffer isEqual:@"# "]);
    [v deleteBackward:nil];
    assert([[v string] isEqual:@"#"] && [c->tab->doc->buffer isEqual:@"#"]);
    [v insertText:@" "];
    [v insertText:@"Title"];
    assert([[v string] isEqual:@"Title"] && [c->tab->doc->buffer isEqual:@"# Title"]);
    unichar bsChar = 127;
    NSString *bsStr = [NSString stringWithCharacters:&bsChar length:1];
    NSEvent *bsEvent = [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:[c->window windowNumber] context:nil
        characters:bsStr charactersIgnoringModifiers:bsStr isARepeat:NO keyCode:0];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    [v setSelectedRange:NSMakeRange(0, 0)];
    [v keyDown:bsEvent];
    assert([[v string] isEqual:@"Title"] && [c->tab->doc->buffer isEqual:@"Title"]);
    [c command:@"Undo"];
    assert([[v string] isEqual:@"Title"] && [c->tab->doc->buffer isEqual:@"# Title"]);
    [v setSelectedRange:NSMakeRange([[v string] length], 0)];
    [v insertText:@"\n## Section"];
    assert([[v string] isEqual:@"Title\nSection"] && [c->tab->doc->buffer isEqual:@"# Title\n## Section"]);
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    [v setSelectedRange:NSMakeRange(6, 0)];
    [v keyDown:bsEvent];
    assert([[v string] isEqual:@"Title\nSection"] && [c->tab->doc->buffer isEqual:@"# Title\nSection"]);
    [c command:@"Undo"];
    assert([c->tab->doc->buffer isEqual:@"# Title\n## Section"]);
    // Table cells keep their leading pipe on column-0 Backspace.
    [c command:@"New Tab"];
    [c->tab edit:NSMakeRange(0, 0) with:@"| Item | Qty |\n| --- | --- |\n| Apples | 3 |"];
    [c loadPage:0];
    [c command:@"Markdown"];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    [v setSelectedRange:NSMakeRange(0, 0)];
    [v keyDown:bsEvent];
    assert([c->tab->doc->buffer hasPrefix:@"| Item | Qty |"]);
    [c command:@"Off"];
    [c->session release];
    [c->versions release];
    c->versions = nil;
    c->session = nil;
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    [pool drain];
    return 0;
}

// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    LEEditor *c = [LEEditor new];
    [c build];
    [c command:@"New Tab"];
    LETab *t = c->tab;
    [c command:@"Undo"];
    [c command:@"UTF-8"];
    [c command:@"LF"];
    assert(!t->dirty);
    NSString *source = [@"" stringByPaddingToLength:900000 withString:@"12345678\n" startingAtIndex:0];
    [t->buffer appendString:source];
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
    assert([t->buffer length] == 900002 && t->dirty);
    [c command:@"Undo"];
    assert([source isEqual:t->buffer]);
    [c->text selectAll:nil];
    assert(t->selection.length == 900000 && [[c->text string] length] <= 32768);
    [c->text insertText:@"replacement"];
    assert([t->buffer isEqual:@"replacement"]);
    [c command:@"Undo"];
    assert([source isEqual:t->buffer]);
    [c command:@"New Tab"];
    [c->text insertText:@"ab\r\ncd\ref"];
    assert([c->tab->buffer isEqual:@"ab\ncd\nef"]);
    [c command:@"Word Wrap"];
    [c command:@"Line Numbers"];
    [c command:@"Dark"];
    assert(c->palette.dark && !c->tab->wrap && !c->tab->numbers);
    [c command:@"Zoom In"];
    assert(c->tab->zoom == 110);
    [c command:@"Previous Tab"];
    assert(c->tab == t && t->zoom == 100);
    [c command:@"Light"];
    assert(!c->palette.dark);
    [pool drain];
    return 0;
}

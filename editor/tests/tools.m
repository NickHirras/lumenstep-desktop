// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#include <assert.h>

// Headless controller fixture. Use the real search queue, buffer, undo and
// selection logic, replacing only the text fields and viewport rendering.
@interface SearchFixture : LEEditor
@end
@implementation SearchFixture
- (void)showSelection { assert([NSThread isMainThread]); }
@end

static void waitForResult(LEEditor *editor)
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (editor->busy && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(!editor->busy);
}

static void searchTests(void)
{
    SearchFixture *editor = [SearchFixture new];
    editor->root = editor;
    editor->queue = [NSOperationQueue new];
    LEBuffer *doc = [[LEBuffer alloc] initWithString:
        [@"" stringByPaddingToLength:65535 withString:@" " startingAtIndex:0]];
    [doc appendString:@"123 and 123"];
    editor->tab = [[LETab alloc] initWithBuffer:doc path:nil];
    editor->query = (id)[NSNumber numberWithInt:123];
    editor->replacement = (id)[NSNumber numberWithInt:456];
    [editor search:@"Next"];
    waitForResult(editor);
    assert(NSEqualRanges(editor->tab->selection, NSMakeRange(65535, 3)));
    assert([editor->notice isEqual:@"1 of 2"]);
    assert([LEMatchLabel(doc, NSMakeRange(0, 0), @"absent", 0, NSMakeRange(0, 0), nil, NULL, NULL) isEqual:@"No results"]);
    [editor search:@"Replace"];
    waitForResult(editor);
    assert([doc hasSuffix:@"456 and 123"]);

    // A revision made after dispatch must win over Replace All.
    [editor search:@"Replace All"];
    [editor->tab edit:NSMakeRange([doc length], 0) with:@"!"];
    [editor modified];
    waitForResult(editor);
    assert([doc hasSuffix:@"456 and 123!"]);
    [editor search:@"Replace All"];
    waitForResult(editor);
    assert([doc hasSuffix:@"456 and 456!"]);
    [doc release];
    [editor->queue release];
    [editor->tab release];
    [editor->notice release];
    [editor release];
}

static void CheckScratchNames(void)
{
    // Text, tab title, suggested filename.
    NSString *cases[][3] = {
        { @"", @"Untitled", @"Untitled.txt" },
        { @"\n \t\n----\n***\n", @"Untitled", @"Untitled.txt" },
        { @"1. ", @"Untitled", @"Untitled.txt" },
        { @"4.", @"Untitled", @"Untitled.txt" },
        { @"TODO\n----\n\n1. Record", @"TODO", @"TODO.txt" },
        { @"\n---\n## Trip   plan\t2026\n", @"Trip plan 2026", @"Trip plan 2026.txt" },
        { @"> - [x] Call home", @"Call home", @"Call home.txt" },
        { @"12) Twelve", @"Twelve", @"Twelve.txt" },
        { @"3.5 miles", @"3.5 miles", @"3.5 miles.txt" },
        { @"#tag", @"#tag", @"#tag.txt" },
        { @"a/b\\c: \"d\"?", @"a/b\\c: \"d\"?", @"a-b-c- -d.txt" },
        { @"../../etc/passwd", @"../../etc/passwd", @"etc-passwd.txt" },
        { @".hidden", @".hidden", @"hidden.txt" },
        { @"notes.TXT", @"notes.TXT", @"notes.TXT" },
        { @"﻿evil‮txt‬\x01!", @"eviltxt !", @"eviltxt !.txt" },
        { @"文書 🙂", @"文書 🙂", @"文書 🙂.txt" },
        { @"Get wifi managed by nm-applet instead of hardcoded config",
          @"Get wifi managed by nm-applet instead of…", @"Get wifi managed by nm-applet instead of.txt" },
    };
    for (NSUInteger i = 0; i < sizeof cases / sizeof *cases; i++) {
        NSString *title = LEScratchTitle(cases[i][0]), *name = LEScratchFilename(cases[i][0], nil);
        if (![title isEqual:cases[i][1]] || ![name isEqual:cases[i][2]]) {
            NSLog(@"Scratch name %lu: “%@” “%@”", (unsigned long)i, title, name);
            assert(0);
        }
    }
    assert([LEScratchFilename(@"# Plan", @"Markdown") isEqual:@"Plan.md"]);
    assert([LEScratchFilename(@"", @"Markdown") isEqual:@"Untitled.md"]);

    // Unbroken lines are cut without splitting a surrogate pair.
    NSString *faces = [@"" stringByPaddingToLength:20000 withString:@"🙂" startingAtIndex:0];
    for (NSString *start in [NSArray arrayWithObjects:@"a", @"ab", nil]) {
        NSString *title = LEScratchTitle([start stringByAppendingString:faces]);
        assert([title length] <= 41 && [title hasSuffix:@"🙂…"] && [title UTF8String]);
    }
    LEBuffer *b = [[[LEBuffer alloc] initWithString:@"First\nSecond"] autorelease];
    assert([LEScratchTitle(b) isEqual:@"First"]);
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    CheckScratchNames();
    NSRange selection = NSMakeRange(0, 0);
    NSString *s = @"abc AB ab\na.b";
    NSString *err = nil;
    assert(LEFind(s, selection, @"ab", LEWord, &err).location == 4);
    assert(LEFind(s, selection, @"ab", LECase | LEWord, &err).location == 7);
    assert(LEFind(s, selection, @"ab", LEPrevious | LEWrap, &err).location == 7);
    assert(LEFind(s, selection, @"ab", LEPrevious, &err).location == NSNotFound);
    assert(LEFind(s, selection, @"a.b", 0, &err).location == 10);
    assert(LEFind(s, selection, @"^a.b", LERegex, &err).location == 10);
    assert(LEFind(s, selection, @"^", LERegex, &err).location == 0);
    assert(LEFind(s, selection, @"^", LERegex | LEAdvance, &err).location == 10);
    assert(LEFind(s, selection, @"^", LERegex | LEAdvance | LEWrap | LEPrevious, &err).location == 10);
    assert(LEFind(s, selection, @"(", LERegex, &err).location == NSNotFound && err);
    assert([LEReplace(s, &selection, @"(a)(b)", @"$2$1", LERegex | LEWord, YES, &err) isEqual:@"BA ba"]);
    assert(NSEqualRanges(selection, NSMakeRange(4, 5)));
    selection = NSMakeRange(0, 2);
    assert(!LEReplace(s, &selection, @"ab", @"x", LEWord, NO, &err));
    assert([LEReplace(s, &selection, @"ab", @"$1", 0, NO, &err) isEqual:@"$1"]);
    assert([LEReplace(s, &selection, @"a.b", @"", 0, YES, &err) isEqual:@""]);
    assert([LEReplace(s, &selection, @"a[.]b", @"", LERegex, YES, &err) isEqual:@""]);
    assert([LEStripMarkdown(@"# **Hello**\n1. *one*\n    - two") isEqual:@"Hello\none\n    two"]);
    selection = NSMakeRange(2, 2);
    assert([LETransform(@"b\na\nc", &selection, @"Move Lines Up") isEqual:@"a\nb"]);
    assert(NSEqualRanges(selection, NSMakeRange(0, 3)));
    assert([LETransform(@"b\na\nc", &selection, @"Sort Lines") isEqual:@"a\nb"]);
    assert([LETransform(@"b\na\nc", &selection, @"Move Lines Down") isEqual:@"c\nb\na"]);
    assert([LETransform(@"b\na\nc", &selection, @"Numbered List") isEqual:@"1. b\n2. a\n3. c"]);
    selection = NSMakeRange(0, 0);
    NSString *table = LETransform(@"First", &selection, @"Table");
    assert([LEStripMarkdown(table) isEqual:@"Item\tValue\nFirst"]);
    assert([LEStripMarkdown(@"left | right\n| a\\|b | c |") isEqual:@"left | right\na|b\tc"]);
    assert([LEDetect(@"x.M", @"") isEqual:@"Objective-C"]);
    assert([LEDetect(nil, @"#!/usr/bin/env python3\n") isEqual:@"Python"]);
    assert([LEDetect(nil, @"#!/bin/bash") isEqual:@"Shell"]);

    [NSApplication sharedApplication];
    NSString *code = @"# Heading\nint main = 123; <!-- x --> <tag> \"string\" **LumenStep**";
    NSTextStorage *storage = [[NSTextStorage alloc] initWithString:code];
    NSLayoutManager *layout = [NSLayoutManager new];
    [storage addLayoutManager:layout];
    for (NSString *lang in LELanguages()) {
        LEHighlight(layout, NSMakeRange(0, [code length]), @"Plain Text", YES);
        NSColor *ink = [storage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
        LEHighlight(layout, NSMakeRange(0, [code length]), lang, YES);
        BOOL colored = NO;
        for (NSUInteger i = 0; i < [code length]; ++i) {
            NSColor *color = [storage attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:NULL];
            if (![color isEqual:ink]) colored = YES;
        }
        assert(colored == ![lang isEqual:@"Plain Text"]);
        assert([[storage string] isEqual:code]);
    }
    LEHighlight(layout, NSMakeRange(0, [code length]), @"Markdown", NO);
    for (NSString *token in List(@"Heading", @"LumenStep")) {
        NSUInteger i = [code rangeOfString:token].location;
        assert([[storage attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:NULL] isEqual:LMRawColor(0x743abb)]);
    }
    LEHighlight(layout, NSMakeRange(0, [code length]), @"Plain Text", NO);
    assert(![[storage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:LMRawColor(0x743abb)]);
    [layout release];
    [storage release];
    searchTests();
    [pool drain];
    return 0;
}

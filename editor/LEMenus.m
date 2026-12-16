// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "LESpeller.h"
@implementation LEEditor (Menus)
- (id)add:(NSString *)title to:(NSMenu *)menu key:(NSString *)key {
    id item = [menu addItemWithTitle:title action:@selector(action:) keyEquivalent:key ?: @""];
    [item setTarget:self];
    return item;
}
- (void)submenu:(NSMenu *)sub in:(NSMenu *)menu {
    [[menu addItemWithTitle:[sub title] action:NULL keyEquivalent:@""] setSubmenu:sub];
}
- (NSMenu *)options:(NSString *)name {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:name] autorelease];
    NSArray *items = nil;
    if ([name isEqual:@"Language"]) items = [List(@"Automatic") arrayByAddingObjectsFromArray:LELanguages()];
    if ([name isEqual:@"Encoding"] || [name isEqual:@"Open with Encoding"]) items = [LEBuffer encodings];
    if ([name isEqual:@"Line Endings"]) items = List(@"LF", @"CRLF", @"CR");
    if ([name isEqual:@"Appearance"]) items = List(@"System", @"Light", @"Dark");
    if ([name isEqual:@"Auto Save"])
        items = List(@"Off", @"After Delay", @"On Focus Change", @"On Window Blur / Close");
    if ([name isEqual:@"Delay"])
        items = List(@"1 second", @"2 seconds", @"3 seconds", @"4 seconds", @"5 seconds");
    if ([name isEqual:@"Lines"]) items = LELineCommands();
    if ([name isEqual:@"Markdown"]) items = LEMarkdownCommands();
    if ([name isEqual:@"Zoom"] || [name isEqual:@"Default Zoom"]) {
        for (NSString *n in LEZooms())
            [self add:[n stringByAppendingString:@"%"] to:menu key:nil];
    }
    for (NSString *value in items)
        [self add:value to:menu key:nil];
    return menu;
}
- (void)recents:(NSString *)path {
    NSMutableArray *files =
        [NSMutableArray arrayWithArray:[Preferences arrayForKey:@"Recent"] ?: [NSArray array]];
    if (path) {
        [files removeObject:path];
        [files insertObject:path atIndex:0];
        if ([files count] > 12) [files removeLastObject];
        [Preferences setObject:files forKey:@"Recent"];
    }
    while ([recent numberOfItems])
        [recent removeItemAtIndex:0];
    for (NSString *file in files)
        [self add:file to:recent key:nil];
    [self add:@"Clear Recent" to:recent key:nil];
}
- (void)editing:(NSMenu *)menu {
    [menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSString *name in List(@"Lines", @"Markdown"))
        [self submenu:[self options:name] in:menu];
}
- (NSMenu *)context {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Editor"] autorelease];
    if ([self spell]) {
        NSRange word = LEWordAt([text string], [text selectedRange].location);
        if (word.location != NSNotFound) {
            NSString *value = [[text string] substringWithRange:word];
            if (LEMisspelled(value))
                for (NSString *guess in LESuggestions(value)) {
                    id item = [self add:guess to:menu key:nil];
                    [item setRepresentedObject:[NSValue valueWithRange:word]];
                }
        }
    }
    [self editing:menu];
    [self add:@"Word Wrap" to:menu key:nil];
    for (NSString *name in List(@"Zoom", @"Encoding", @"Line Endings", @"Language"))
        [self submenu:[self options:name] in:menu];
    return menu;
}
- (void)menus {
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Editor"] autorelease];
    NSMenu *file = [self options:@"File"], *edit = [self options:@"Edit"], *view = [self options:@"View"],
           *settings = [self options:@"Settings"];
    for (NSMenu *m in List(file, edit, view, settings))
        [self submenu:m in:main];
    [self add:@"New Tab" to:file key:@"n"];
    [self add:@"Open…" to:file key:@"o"];
    [self submenu:[self options:@"Open with Encoding"] in:file];
    recent = [self options:@"Recent Files"];
    [self submenu:recent in:file];
    [self recents:nil];
    [self add:@"Save" to:file key:@"s"];
    [self add:@"Save As…" to:file key:@"S"];
    [self add:@"Export Plain Text…" to:file key:nil];
    [self add:@"Close Tab" to:file key:@"w"];
    [self add:@"Quit Editor" to:file key:@"q"];
    [self add:@"Undo" to:edit key:@"z"];
    [self add:@"Redo" to:edit key:@"Z"];
    [self editing:edit];
    [self add:@"Find…" to:edit key:@"f"];
    [self add:@"Go to Line…" to:edit key:@"g"];
    [self add:@"Word Wrap" to:view key:nil];
    [self add:@"Line Numbers" to:view key:nil];
    [self add:@"Zoom In" to:view key:@"="];
    [self add:@"Zoom Out" to:view key:@"-"];
    [self add:@"Reset Zoom" to:view key:@"0"];
    [self add:@"Previous Tab" to:view key:@"["];
    [self add:@"Next Tab" to:view key:@"]"];
    for (NSString *name in List(@"Zoom", @"Encoding", @"Line Endings", @"Language"))
        [self submenu:[self options:name] in:view];
    for (NSString *name in List(@"Appearance", @"Auto Save", @"Delay", @"Default Zoom"))
        [self submenu:[self options:name] in:settings];
    for (NSString *name in List(@"Show Line Numbers by Default", @"Wrap by Default", @"Indent Wrapped Lines",
                                @"Highlight Current Line", @"Syntax Highlighting", @"Spelling",
                                @"Autocorrect", @"Markdown Formatting"))
        [self add:name to:settings key:nil];
    [NSApp setMainMenu:main];
}
- (NSString *)preference:(NSString *)key {
    if ([key isEqual:@"Show Line Numbers by Default"]) return @"HideNumbers";
    if ([key isEqual:@"Wrap by Default"]) return @"NoWrap";
    if ([key isEqual:@"Syntax Highlighting"]) return @"NoHighlight";
    if ([key isEqual:@"Markdown Formatting"]) return @"NoFormatting";
    if ([key isEqual:@"Highlight Current Line"]) return @"NoLineHighlight";
    if ([key isEqual:@"Indent Wrapped Lines"]) return key;
    if ([key isEqual:@"Spelling"] || [key isEqual:@"Autocorrect"]) return key;
    return nil;
}
- (BOOL)validateMenuItem:(id)item {
    if (!tab) return YES;
    NSString *key = [item title], *group = [[item menu] title], *pref = [self preference:key];
    BOOL on = NO;
    if (pref) on = [Preferences boolForKey:pref] ^ ([pref hasPrefix:@"No"] || [pref hasPrefix:@"Hide"]);
    if ([key isEqual:@"Word Wrap"]) on = tab->wrap;
    if ([key isEqual:@"Line Numbers"]) on = tab->numbers;
    if ([key isEqual:@"Undo"]) return [tab->history canUndo];
    if ([key isEqual:@"Redo"]) return [tab->history canRedo];
    if ([group isEqual:@"Markdown"] || [key isEqual:@"Export Plain Text…"])
        return ![Preferences boolForKey:@"NoFormatting"];
    if ([group isEqual:@"Language"]) on = [key isEqual:tab->language ?: @"Automatic"];
    if ([group isEqual:@"Encoding"]) on = [key isEqual:tab->buffer.encoding];
    if ([group isEqual:@"Line Endings"]) on = [key isEqual:tab->buffer.eol];
    if ([group isEqual:@"Zoom"]) on = [key integerValue] == tab->zoom;
    if ([group isEqual:@"Default Zoom"])
        on = [key integerValue] == ([Preferences integerForKey:@"Zoom"] ?: 100);
    if ([group isEqual:@"Delay"]) on = [key integerValue] == ([Preferences integerForKey:@"Delay"] ?: 2);
    if ([group isEqual:@"Auto Save"]) on = [key isEqual:[Preferences stringForKey:group] ?: @"Off"];
    if ([group isEqual:@"Appearance"])
        on = [key isEqual:[Preferences stringForKey:@"LumenApplicationAppearance"] ?: @"System"];
    [item setState:on ? NSOnState : NSOffState];
    return YES;
}
- (void)action:(id)item {
    NSString *group = [[item menu] title], *key = [item title];
    if ([group isEqual:@"Open with Encoding"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setAllowsMultipleSelection:NO];
        if ([panel runModalForTypes:nil] == NSOKButton) [self open:[panel filename] encoding:key];
        return;
    }
    if ([item representedObject]) {
        NSRange word = [[item representedObject] rangeValue];
        word.location += tab->base;
        [tab edit:word with:key];
        [self modified];
        [self showSelection];
        return;
    }
    if ([group isEqual:@"Default Zoom"]) {
        [Preferences setInteger:[key integerValue] forKey:@"Zoom"];
        return;
    }
    [self command:key];
}
- (void)command:(NSString *)key {
#define Is(s) [key isEqual:@s]
    NSString *pref = [self preference:key];
    if (Is("New Tab")) {
        LETab *t = [[[LETab alloc] initWithBuffer:[[[LEBuffer alloc] initWithString:@""] autorelease]
                                             path:nil] autorelease];
        [tabs addObject:t];
        [self activate:t];
        return;
    }
    if (Is("Quit Editor")) {
        [NSApp terminate:self];
        return;
    }
    if (Is("Open…")) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setAllowsMultipleSelection:YES];
        if ([panel runModalForTypes:nil] == NSOKButton)
            for (NSString *path in [panel filenames])
                [self open:path];
        return;
    }
    if ([key isAbsolutePath]) {
        [self open:key];
        return;
    }
    if (Is("Clear Recent")) {
        [Preferences removeObjectForKey:@"Recent"];
        [self recents:nil];
        return;
    }
    if (Is("Save") || Is("Save As…")) {
        [self save:tab as:Is("Save As…")];
        return;
    }
    if (Is("Close Tab")) {
        [self closeTab];
        return;
    }
    if (Is("Next Tab") || Is("Previous Tab")) {
        NSUInteger n = [tabs count];
        [self activate:[tabs objectAtIndex:([tabs indexOfObject:tab] + n + (Is("Next Tab") ? 1 : -1)) % n]];
        return;
    }
    if (Is("Undo") || Is("Redo")) {
        if (Is("Undo") ? ![tab->history canUndo] : ![tab->history canRedo]) return;
        if (Is("Undo"))
            [tab->history undo];
        else
            [tab->history redo];
        [self modified];
        [self showSelection];
        return;
    }
    if (Is("Go to Line…")) {
        revision++;
        showFind = jumping = YES;
        [self updateMatchCount:nil];
        [self layout];
        [jump setIntegerValue:[tab->buffer lineAt:tab->selection.location] + 1];
        [jump selectText:nil];
        return;
    }
    if (Is("Go")) {
        NSInteger line = [jump integerValue];
        if (line < 1 || line > [tab->buffer lineCount]) {
            NSBeep();
            [jump selectText:nil];
            return;
        }
        [self command:@"Hide Find"];
        tab->selection = NSMakeRange([tab->buffer startOfLine:line - 1], 0);
        [self showSelection];
        return;
    }
    if (Is("Find…") || Is("Hide Find")) {
        revision++;
        jumping = NO;
        showFind = Is("Find…");
        [self updateMatchCount:nil];
        [self layout];
        [self message:nil];
        [window makeFirstResponder:showFind ? (NSResponder *)query : (NSResponder *)text];
        return;
    }
    if (Is("Next") || Is("Previous") || Is("Replace") || Is("Replace All")) {
        [self search:key];
        return;
    }
    NSArray *options = List(@"Match Case", @"Whole Word", @"Regex", @"Wrap Around");
    if ([options containsObject:key]) {
        flags ^= 1 << [options indexOfObject:key];
        [self updateMatchCount:nil];
        [find setNeedsDisplay:YES];
        return;
    }

    if (Is("Zoom In") || Is("Zoom Out") || Is("Reset Zoom") || [key hasSuffix:@"%"]) {
        NSInteger z = Is("Reset Zoom")       ? 100
                      : [key hasSuffix:@"%"] ? [key integerValue]
                                             : LEStep(tab->zoom, Is("Zoom In") ? 1 : -1);
        [self zoom:z at:NSMakePoint(NSMidX([text visibleRect]), NSMidY([text visibleRect]))];
        return;
    }
    if ([Preferences boolForKey:@"NoFormatting"] &&
        (Is("Export Plain Text…") || [LEMarkdownCommands() containsObject:key]))
        return;
    if (Is("Export Plain Text…")) {
        LEBuffer *b = [[[LEBuffer alloc] initWithString:LEStripMarkdown(tab->buffer)] autorelease];
        LETab *copy = [[[LETab alloc] initWithBuffer:b path:nil] autorelease];
        [self save:copy as:YES];
        return;
    }
    if ([LELineCommands() containsObject:key] || [LEMarkdownCommands() containsObject:key]) {
        NSRange range = tab->selection;
        NSString *value = LETransform(tab->buffer, &range, key);
        if (value) {
            [tab edit:range with:value];
            [self modified];
            if ([LEMarkdownCommands() containsObject:key] && [mode isEqual:@"Plain Text"]) {
                [tab->language release];
                tab->language = [@"Markdown" copy];
            }
            [self showSelection];
        }
        return;
    }
    if (pref)
        [Preferences setBool:![Preferences boolForKey:pref] forKey:pref];
    else if (Is("Word Wrap"))
        tab->wrap = !tab->wrap;
    else if (Is("Line Numbers"))
        tab->numbers = !tab->numbers;
    else if (Is("Automatic") || [LELanguages() containsObject:key]) {
        [tab->language release];
        tab->language = Is("Automatic") ? nil : [key copy];
    } else if ([[LEBuffer encodings] containsObject:key]) {
        if ([key isEqual:tab->buffer.encoding]) return;
        if (![tab->buffer canEncode:key]) {
            NSRunAlertPanel(@"Cannot convert without losing text", @"Choose a different encoding.", @"OK",
                            nil, nil);
            return;
        }
        tab->buffer.encoding = key;
        [self modified];
    } else if (Is("CR") || Is("LF") || Is("CRLF")) {
        if ([key isEqual:tab->buffer.eol]) return;
        tab->buffer.eol = key;
        [self modified];
    } else if ([key hasSuffix:@"second"] || [key hasSuffix:@"seconds"])
        [Preferences setInteger:[key integerValue] forKey:@"Delay"];
    else if (Is("System") || Is("Light") || Is("Dark"))
        [Preferences setObject:key forKey:@"LumenApplicationAppearance"];
    else
        [Preferences setObject:key forKey:@"Auto Save"];
    [self refresh];
#undef Is
}
@end

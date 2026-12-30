// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "LESpeller.h"
#import "../kit/LumenRecents.h"
#import "../kit/LumenSend.inc"

// Only commands declared with a permanent identifier can be rebound.
// Settings choices, suggestions and recent file names share the action too.
@interface LECommandItem : NSMenuItem {
@public
    NSString *identifier;
}
@end
@implementation LECommandItem
- (void)dealloc { [identifier release]; [super dealloc]; }
@end

static NSArray *findOptions(void) {
    return List(@"Match Case", @"Whole Word", @"Regex", @"Wrap Around");
}

static NSComparisonResult compareEditorRecentEntries(id a, id b, void *ctx) {
    (void)ctx;
    double ta = [[[a objectForKey:@"apps"] objectForKey:@"Editor"] doubleValue];
    double tb = [[[b objectForKey:@"apps"] objectForKey:@"Editor"] doubleValue];
    if (ta > tb) return NSOrderedAscending;
    if (ta < tb) return NSOrderedDescending;
    NSString *pa = [a objectForKey:@"path"];
    NSString *pb = [b objectForKey:@"path"];
    return [pa compare:pb];
}

static NSArray *LERecentPaths(void) {
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSDictionary *entry in LMRecentItems()) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        id path = [entry objectForKey:@"path"];
        id apps = [entry objectForKey:@"apps"];
        id stamp = [apps isKindOfClass:[NSDictionary class]] ? [apps objectForKey:@"Editor"] : nil;
        if (![path isKindOfClass:[NSString class]] || ![stamp isKindOfClass:[NSNumber class]]) continue;
        [filtered addObject:entry];
    }
    NSArray *ordered = [filtered sortedArrayUsingFunction:compareEditorRecentEntries context:NULL];
    NSMutableArray *paths = [NSMutableArray array];
    for (NSDictionary *entry in ordered) {
        [paths addObject:[entry objectForKey:@"path"]];
        if ([paths count] == 12) break;
    }
    return paths;
}

@implementation LEEditor (Menus)
// A saved document is bound by path; unsaved text is kept as a note.
- (NSString *)savedDesktopPath {
    NSString *path = tab->doc->path;
    return path && [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}
- (void)keepOnDesktop {
    if (!tab) return;
    NSString *path = [self savedDesktopPath], *body = tab->doc->buffer;
    NSDictionary *request;
    if (path) {
        request = LMWidgetBindRequest(path);
    } else {
        if (![body length]) return;
        if ([body length] > 600)
            body = [body substringToIndex:[body rangeOfComposedCharacterSequenceAtIndex:600].location];
        request = LMWidgetPinRequest(@"note", [NSDictionary dictionaryWithObjectsAndKeys:
            [self titleForTab:tab] ?: @"Quick Note", @"title", [NSString stringWithString:body], @"text", nil]);
    }
    [LMSend widget:request target:self then:@selector(keptOnDesktop:)];
}
- (void)keptOnDesktop:(LMSend *)sent { [self message:LMWidgetSendMessage([sent widgetResult])]; }
- (NSString *)lumenShortcutIdentifierForMenuItem:(NSMenuItem *)item {
    return [item isKindOfClass:[LECommandItem class]] ? ((LECommandItem *)item)->identifier : nil;
}
- (id)commandItem:(NSString *)identifier title:(NSString *)title to:(NSMenu *)menu key:(NSString *)key {
    LECommandItem *item = [[[LECommandItem alloc] initWithTitle:title action:@selector(action:)
                                             keyEquivalent:key ?: @""] autorelease];
    item->identifier = [identifier copy];
    [item setTarget:self];
    [menu addItem:item];
    return item;
}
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
    if ([name isEqual:@"Find Options"]) items = findOptions();
    if ([name isEqual:@"Document"])
        for (NSString *field in List(@"Encoding",@"Line Endings",@"Language"))
            [self submenu:[self options:field] in:menu];
    if ([name isEqual:@"Language"]) items = [List(@"Automatic") arrayByAddingObjectsFromArray:LELanguages()];
    if ([name isEqual:@"Encoding"] || [name isEqual:@"Open with Encoding"]) items = [LEBuffer encodings];
    if ([name isEqual:@"Line Endings"]) items = List(@"LF", @"CRLF", @"CR");
    if ([name isEqual:@"Appearance"]) items = List(@"System", @"Light", @"Dark");
    if ([name isEqual:@"Auto Save"])
        items = List(@"Off", @"After Delay", @"On Focus Change", @"On Window Blur / Close");
    if ([name isEqual:@"After Delay"])
        items = List(@"1 second", @"2 seconds", @"3 seconds", @"4 seconds", @"5 seconds");
    if ([name isEqual:@"Lines"]) items = LELineCommands();
    if ([name isEqual:@"Markdown"]) items = [LEMarkdownCommands() arrayByAddingObject:@"Check or Uncheck"];
    if ([name isEqual:@"Zoom"] || [name isEqual:@"Default Zoom"]) {
        for (NSString *n in LEZooms())
            [self add:[n stringByAppendingString:@"%"] to:menu key:nil];
    }
    for (NSString *value in items) {
        if ([value isEqual:@"After Delay"])
            [self submenu:[self options:value] in:menu];
        else
            [self add:value to:menu key:nil];
    }
    return menu;
}
- (void)recordFileActivity:(NSString *)path {
    LMRecentRecord(path, @"Editor");
    root->recentReloadTime = 0;
}
- (void)reloadRecentMenu {
    recentReloadTime = LMMotionNow();
    NSArray *paths = LERecentPaths();
    NSUInteger count = [paths count];
    if ([recent numberOfItems] == count + (count ? 2 : 1)) {
        NSUInteger matching = 0;
        while (matching < count && [[[recent itemAtIndex:matching] title] isEqual:[paths objectAtIndex:matching]])
            matching++;
        if (matching == count) return;
    }
    while ([recent numberOfItems])
        [recent removeItemAtIndex:0];
    for (NSString *file in paths)
        [self add:file to:recent key:nil];
    if (count) [recent addItem:[NSMenuItem separatorItem]];
    [self add:@"Clear Recent" to:recent key:nil];
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    // DBusMenu validates menus periodically, including while the app is idle.
    // Recent file items carry no key equivalents, so skip reloading during key dispatch.
    if (menu != recent) return;
    NSEvent *ev = [NSApp currentEvent];
    if (recentReloadTime > 0 && ev && ([ev type] == NSKeyDown || [ev type] == NSKeyUp))
        return;
    if (LMMotionNow() - recentReloadTime >= LMTimeCheckpoint / 1000.)
        [self reloadRecentMenu];
}
- (void)menuWillOpen:(NSMenu *)menu {
    if (menu == recent) [self reloadRecentMenu];
}
- (void)editing:(NSMenu *)menu {
    [menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    if ([NSTextView instancesRespondToSelector:@selector(lumenPasteFromHistory:)])
        [menu addItemWithTitle:@"Paste from History…" action:@selector(lumenPasteFromHistory:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSString *name in List(@"Lines", @"Markdown"))
        [self submenu:[self options:name] in:menu];
}
- (NSMenu *)context {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Editor"] autorelease];
    [self add:@"Undo" to:menu key:@"z"];
    [self add:@"Redo" to:menu key:@"Z"];
    [menu addItem:[NSMenuItem separatorItem]];
    [self editing:menu];
    [self add:@"Word Wrap" to:menu key:nil];
    // File conversion is available in View and in the status bar.
    for (NSString *name in List(@"Zoom", @"Language"))
        [self submenu:[self options:name] in:menu];
    if ([self spell]) {
        NSRange word = LEWordAt([text string], [text selectedRange].location);
        if (word.location != NSNotFound) {
            NSString *value = [[text string] substringWithRange:word];
            NSArray *suggestions = LESuggestions(value);
            if ([suggestions count]) {
                [menu addItem:[NSMenuItem separatorItem]];
                for (NSString *guess in suggestions) {
                    id item = [self add:guess to:menu key:nil];
                    [item setRepresentedObject:[NSValue valueWithRange:word]];
                }
            }
        }
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:@"Open Beside" to:menu key:nil];
    [self add:@"Version History" to:menu key:nil];
    return menu;
}
- (void)menus {
    NSMenu *main = [[[NSMenu alloc] initWithTitle:@"Editor"] autorelease];
    NSMenu *file = [self options:@"File"], *edit = [self options:@"Edit"], *view = [self options:@"View"],
           *settings = [self options:@"Settings"];
    NSMenu *app = [self options:@"Editor"];
    [self submenu:settings in:app];
    [app addItem:[NSMenuItem separatorItem]];
    [self commandItem:@"quit-editor" title:@"Quit Editor" to:app key:@"q"];
    for (NSMenu *m in List(app, file, edit, view))
        [self submenu:m in:main];
    [self commandItem:@"new-tab" title:@"New Tab" to:file key:@"n"];
    [self commandItem:@"open" title:@"Open…" to:file key:@"o"];
    [self submenu:[self options:@"Open with Encoding"] in:file];
    recent = [self options:@"Recent Files"];
    [self submenu:recent in:file];
    [recent setDelegate:self];
    // Earlier releases kept an undated list that included background saves.
    [Preferences removeObjectForKey:@"Recent"];
    [self reloadRecentMenu];
    [self commandItem:@"save" title:@"Save" to:file key:@"s"];
    [self commandItem:@"save-as" title:@"Save As…" to:file key:@"S"];
    [self commandItem:@"save-a-copy" title:@"Save a Copy…" to:file key:nil];
    [self commandItem:@"version-history" title:@"Version History" to:file key:@"H"];
    [self commandItem:@"keep-on-desktop" title:@"Keep on Desktop" to:file key:nil];
    NSMenu *windowsMenu = [self options:@"Window"];
    [self submenu:windowsMenu in:main];
    [self commandItem:@"new-window" title:@"New Window" to:windowsMenu key:@"N"];
    id beside = [self commandItem:@"open-beside" title:@"Open Beside" to:windowsMenu key:@"n"];
    [beside setKeyEquivalentModifierMask:NSCommandKeyMask|NSAlternateKeyMask];
    [self commandItem:@"move-tab-to-new-window" title:@"Move Tab to New Window" to:windowsMenu key:nil];
    [self commandItem:@"close-window" title:@"Close Window" to:file key:@"W"];
    [self commandItem:@"export-plain-text" title:@"Export Plain Text…" to:file key:nil];
    [self commandItem:@"print" title:@"Print…" to:file key:@"p"];
    [self commandItem:@"close-tab" title:@"Close Tab" to:file key:@"w"];
    [self commandItem:@"undo" title:@"Undo" to:edit key:@"z"];
    [self commandItem:@"redo" title:@"Redo" to:edit key:@"Z"];
    [self editing:edit];
    [self commandItem:@"find" title:@"Find…" to:edit key:@"f"];
    [self commandItem:@"replace" title:@"Replace…" to:edit key:@"h"];
    [self commandItem:@"go-to-line" title:@"Go to Line…" to:edit key:@"g"];
    [self commandItem:@"formatted" title:@"Formatted" to:view key:nil];
    [self commandItem:@"source" title:@"Source" to:view key:nil];
    [self commandItem:@"word-wrap" title:@"Word Wrap" to:view key:nil];
    [self commandItem:@"line-numbers" title:@"Line Numbers" to:view key:nil];
    [self commandItem:@"zoom-in" title:@"Zoom In" to:view key:@"="];
    [self commandItem:@"zoom-out" title:@"Zoom Out" to:view key:@"-"];
    [self commandItem:@"reset-zoom" title:@"Reset Zoom" to:view key:@"0"];
    [self commandItem:@"previous-tab" title:@"Previous Tab" to:view key:@"["];
    [self commandItem:@"next-tab" title:@"Next Tab" to:view key:@"]"];
    [self commandItem:@"move-tab-left" title:@"Move Tab Left" to:view key:nil];
    [self commandItem:@"move-tab-right" title:@"Move Tab Right" to:view key:nil];
    for (NSString *name in List(@"Zoom", @"Encoding", @"Line Endings", @"Language"))
        [self submenu:[self options:name] in:view];
    for (NSString *name in List(@"Appearance", @"Auto Save", @"Default Zoom"))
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
    if (self == root && front && front != self) return [front validateMenuItem:item];
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return NO;
    if (comparison && ![[[item menu] title] isEqual:@"Appearance"]) return NO;
    if ([[item title] isEqual:@"Clear Recent"]) return [root->recent numberOfItems] > 1;
    if ([[item title] isEqual:@"Move Tab to New Window"]) return [tabs count] > 1 && !busy && ![LMReview activeIn:window] && ![LMPrintSheet activeIn:window];
    if (!tab) return YES;
    NSString *key = [item title], *group = [[item menu] title], *pref = [self preference:key];
    // Asked with every key: the disk is not. The command looks whether the file is still there.
    if ([key isEqual:@"Keep on Desktop"] && [group isEqual:@"File"])
        return tab->doc->path != nil || [tab->doc->buffer length] > 0;
    if ([key isEqual:@"Undo"]) return [tab->doc->history canUndo];
    if ([key isEqual:@"Redo"]) return [tab->doc->history canRedo];
    if ([key isEqual:@"Check or Uncheck"]) return [[self selectedCheckboxes] count] > 0;
    if ([group isEqual:@"Markdown"] || [key isEqual:@"Export Plain Text…"])
        return ![Preferences boolForKey:@"NoFormatting"];

    BOOL on, enabled = YES;
    if ([key isEqual:@"Move Tab Left"]) return [tabs indexOfObject:tab] > 0;
    if ([key isEqual:@"Move Tab Right"]) return [tabs indexOfObject:tab]+1 < [tabs count];
    if ([group isEqual:@"Find Options"]) on = (flags & (1 << [findOptions() indexOfObject:key])) != 0;
    else if (pref) on = [Preferences boolForKey:pref] ^ ([pref hasPrefix:@"No"] || [pref hasPrefix:@"Hide"]);
    else if ([key isEqual:@"Word Wrap"]) on = tab->wrap;
    else if ([key isEqual:@"Line Numbers"]) on = tab->numbers;
    else if ([group isEqual:@"Language"]) on = [key isEqual:tab->language ?: @"Automatic"];
    else if ([group isEqual:@"Encoding"]) on = [key isEqual:tab->doc->buffer.encoding];
    else if ([group isEqual:@"Line Endings"]) on = [key isEqual:tab->doc->buffer.eol];
    else if ([group isEqual:@"Zoom"]) on = [key integerValue] == lround(tab->zoom);
    else if ([group isEqual:@"Default Zoom"])
        on = [key integerValue] == ([Preferences integerForKey:@"Zoom"] ?: 100);
    else if ([group isEqual:@"After Delay"])
        on = [[Preferences stringForKey:@"Auto Save"] isEqual:@"After Delay"] &&
             [key integerValue] == ([Preferences integerForKey:@"Delay"] ?: 2);
    else if ([key isEqual:@"Formatted"] || [key isEqual:@"Source"]) {
        enabled = [self showsMarkdownControls];
        on = enabled && ([key isEqual:@"Source"] == tab->sourceView);
    } else if ([group isEqual:@"Auto Save"]) on = [key isEqual:[Preferences stringForKey:group] ?: @"Off"];
    else if ([group isEqual:@"Appearance"])
        on = [key isEqual:[Preferences stringForKey:@"LumenApplicationAppearance"] ?: @"System"];
    else return YES;

    // GNUstep otherwise marks an item as checkable only after its first state change.
    if (![item changesState]) [item setChangesState:YES];
    [item setState:on ? NSOnState : NSOffState];
    return enabled;
}
- (void)action:(id)item {
    if (self == root && front && front != self) { [front action:item]; return; }
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if (comparison && ![[[item menu] title] isEqual:@"Appearance"]) return;
    NSString *group = [[item menu] title], *key = [item title];
    if ([group isEqual:@"Open with Encoding"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setAllowsMultipleSelection:NO];
        if ([panel runModalForTypes:nil] == NSOKButton) [self open:[panel filename] encoding:key];
        return;
    }
    if ([item representedObject]) {
        NSRange word = [[item representedObject] rangeValue];
        word = [self documentRange:word];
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
- (void)finishLink:(id)sender {
    [NSApp stopModalWithCode:[sender tag]];
}
- (NSString *)linkAddress {
    NSPanel *panel = [[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,410,108)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [panel setTitle:@"Link address"];
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(16,62,378,28)] autorelease];
    [[field cell] setPlaceholderString:@"https://example.org"];
    [field setTag:NSOKButton];
    [field setTarget:self];
    [field setAction:@selector(finishLink:)];
    [[panel contentView] addSubview:field];
    for (NSInteger i = 0; i < 2; i++) {
        NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(188+104*i,16,100,30)] autorelease];
        [button setTitle:i ? @"Insert Link" : @"Cancel"];
        [button setTag:i ? NSOKButton : NSCancelButton];
        [button setKeyEquivalent:i ? @"\r" : @"\033"];
        [button setTarget:self];
        [button setAction:@selector(finishLink:)];
        [[panel contentView] addSubview:button];
    }
    [panel center];
    [panel setInitialFirstResponder:field];
    [panel makeKeyAndOrderFront:nil];
    [field selectText:nil];
    NSInteger result = [NSApp runModalForWindow:panel];
    [panel orderOut:nil];
    if (result != NSOKButton) return nil;
    return [[field stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}
- (void)command:(NSString *)key {
#define Is(s) [key isEqual:@s]
    if ([LMReview activeIn:window] || [LMPrintSheet activeIn:window]) return;
    if (comparison) {
        if (Is("Close Tab")) [self endHistory];
        else if (Is("System") || Is("Light") || Is("Dark")) {
            [Preferences setObject:key forKey:@"LumenApplicationAppearance"];
            [self theme:nil];
        }
        return;
    }
    if (Is("Version History")) { [self showHistory]; return; }
    if (Is("Keep on Desktop")) { [self keepOnDesktop]; return; }
    if (Is("Print…")) { [self printDocument]; return; }
    if (Is("New Window")) { [self openWindowFor:nil beside:NO]; return; }
    if (Is("Move Tab to New Window") || Is("Open Beside")) {
        [self openWindowFor:tab beside:Is("Open Beside")];
        return;
    }
    NSString *pref = [self preference:key];
    if (Is("New Tab")) {
        LETab *t = [[[LETab alloc] initWithBuffer:[[[LEBuffer alloc] initWithString:@""] autorelease]
                                             path:nil] autorelease];
        [tabs insertObject:t atIndex:tab ? [tabs indexOfObject:tab]+1 : [tabs count]];
        [self activate:t];
        [window makeFirstResponder:text];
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
        // An expired, excluded, or forgotten entry may still be on screen.
        if ([LERecentPaths() containsObject:key]) [self open:key];
        return;
    }
    if (Is("Clear Recent")) {
        if (!LMRecentClearForApp(@"Editor")) [self message:@"Could not clear recent files."];
        [root reloadRecentMenu];
        return;
    }
    if (Is("Save") || Is("Save As…")) {
        if (Is("Save")) [self savePressed:tab];
        else [self save:tab as:YES];
        return;
    }
    if (Is("Close Window")) { [self closeWindow]; return; }
    if (Is("Save a Copy…")) {
        LEBuffer *buffer = [[tab->doc->buffer mutableCopy] autorelease];
        LETab *copy = [[[LETab alloc] initWithBuffer:buffer path:nil] autorelease];
        copy->language = [tab->language copy];
        if ([self save:copy as:YES]) [self message:@"Copy saved"];
        return;
    }
    if (Is("Move Tab Left") || Is("Move Tab Right")) {
        [self moveTab:tab to:[tabs indexOfObject:tab]+(Is("Move Tab Left") ? -1 : 1)];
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
        if (Is("Undo") ? ![tab->doc->history canUndo] : ![tab->doc->history canRedo]) return;
        if (Is("Undo"))
            [tab->doc->history undo];
        else
            [tab->doc->history redo];
        tab->selection = NSMakeRange(tab->doc->editEnd,0);
        [self modified];
        [self showSelection];
        return;
    }
    if (Is("Go to Line…")) {
        revision++;
        showFind = jumping = YES;
        lastJumping = YES;
        [self updateMatchCount:nil];
        [self layout];
        [status acknowledge:@"Go to Line…"];
        [jump setIntegerValue:[tab->doc->buffer lineAt:tab->selection.location] + 1];
        [jump selectText:nil];
        return;
    }
    if (Is("Go")) {
        NSInteger line = [jump integerValue];
        if (line < 1 || line > [tab->doc->buffer lineCount]) {
            NSBeep();
            [jump selectText:nil];
            return;
        }
        [self command:@"Hide Find"];
        tab->selection = NSMakeRange([tab->doc->buffer startOfLine:line - 1], 0);
        [self showSelection];
        return;
    }
    if (Is("Toggle Replace")) {
        replacing = !replacing;
        lastReplacing = replacing;
        [self layout];
        [(replacing ? replacement : query) selectText:nil];
        return;
    }
    if (Is("Find…") || Is("Replace…") || Is("Hide Find")) {
        revision++;
        if (Is("Hide Find")) {
            showFind = NO;
            jumping = NO;
            replacing = NO;
        } else {
            jumping = NO;
            showFind = YES;
            replacing = Is("Replace…");
            lastJumping = NO;
            lastReplacing = replacing;
        }
        [self updateMatchCount:nil];
        [self layout];
        [self message:nil];
        [window makeFirstResponder:showFind ? (NSResponder *)query : (NSResponder *)text];
        return;
    }
    if (Is("Next") || Is("Previous") || Is("Replace") || Is("Replace All")) {
        [find acknowledge:key];
        [self search:key];
        return;
    }
    NSArray *options = findOptions();
    if ([options containsObject:key]) {
        flags ^= 1 << [options indexOfObject:key];
        [self updateMatchCount:nil];
        [find arrange];
        return;
    }

    if (Is("Zoom In") || Is("Zoom Out") || Is("Reset Zoom") || [key hasSuffix:@"%"]) {
        CGFloat z = Is("Reset Zoom")       ? 100
                      : [key hasSuffix:@"%"] ? [key integerValue]
                                             : LEStep(tab->zoom, Is("Zoom In") ? 1 : -1);
        NSRect visible = [text visibleRect];
        NSPoint anchor = NSMakePoint(NSMidX(visible),NSMidY(visible));
        NSUInteger caret = [text selectedRange].location;
        if (!detached && caret < [[text string] length]) {
            NSLayoutManager *lm = [text layoutManager];
            NSRange glyph = [lm glyphRangeForCharacterRange:NSMakeRange(caret,1) actualCharacterRange:NULL];
            NSRect rect = [lm boundingRectForGlyphRange:glyph inTextContainer:[text textContainer]];
            NSPoint origin = [text textContainerOrigin];
            NSPoint point = NSMakePoint(NSMidX(rect)+origin.x,NSMidY(rect)+origin.y);
            if (NSPointInRect(point,visible)) anchor = point;
        }
        [self zoom:z at:anchor];
        return;
    }
    if ([Preferences boolForKey:@"NoFormatting"] &&
        (Is("Export Plain Text…") || [LEMarkdownCommands() containsObject:key]))
        return;
    if (Is("Formatted") || Is("Source")) {
        if (![self showsMarkdownControls]) return;
        tab->sourceView = Is("Source");
        pending = YES;
        [self showSelection];
        return;
    }
    if (Is("Export Plain Text…")) {
        LEBuffer *b = [[[LEBuffer alloc] initWithString:LEStripMarkdown(tab->doc->buffer)] autorelease];
        LETab *copy = [[[LETab alloc] initWithBuffer:b path:nil] autorelease];
        copy->language = [@"Plain Text" copy];
        [self save:copy as:YES];
        return;
    }
    if (Is("Check or Uncheck")) {
        [self toggleCheckboxes:[self selectedCheckboxes]];
        return;
    }
    if ([LELineCommands() containsObject:key] || [LEMarkdownCommands() containsObject:key]) {
        [toolbar acknowledge:key];
        NSRange range = tab->selection;
        if (markdown && !range.length && !detached) range = [self documentRange:[text selectedRange]];
        NSString *value;
        NSRange selected = NSMakeRange(0, 0);
        if (Is("Link")) {
            NSString *url = [self linkAddress];
            if (![url length]) return;
            NSString *label = range.length ? [tab->doc->buffer substringWithRange:range] : @"Link";
            if (!range.length) selected = NSMakeRange(range.location + 1, [label length]);
            value = F(@"[%@](%@)", label, url);
        } else {
            NSUInteger length = range.length;
            value = LETransform(tab->doc->buffer, &range, key);
            if (Is("Bold") || Is("Italic")) {
                // Keep the word selected so another click can toggle or combine styles.
                NSUInteger body = length ?: [key length];
                selected = NSMakeRange(range.location + ([value length] - body) / 2, body);
            }
        }
        if (value) {
            if (([LELineCommands() containsObject:key] || [value rangeOfString:@"\n"].length) &&
                ![self preserveWorkingCopy:F(@"Before %@",key)]) return;
            [tab edit:range with:value];
            if (selected.length) tab->selection = selected;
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
        if ([key isEqual:tab->doc->buffer.encoding]) return;
        if (![tab->doc->buffer canEncode:key]) {
            NSRunAlertPanel(@"Cannot convert without losing text", @"Choose a different encoding.", @"OK",
                            nil, nil);
            return;
        }
        tab->doc->editRevision++;
        tab->doc->buffer.encoding = key;
        [self modified];
    } else if (Is("CR") || Is("LF") || Is("CRLF")) {
        if ([key isEqual:tab->doc->buffer.eol]) return;
        tab->doc->editRevision++;
        tab->doc->buffer.eol = key;
        [self modified];
    } else if (Is("System") || Is("Light") || Is("Dark"))
        [Preferences setObject:key forKey:@"LumenApplicationAppearance"];
    else {
        if ([key hasSuffix:@"second"] || [key hasSuffix:@"seconds"]) {
            [Preferences setInteger:[key integerValue] forKey:@"Delay"];
            key = @"After Delay";
        }
        [Preferences setObject:key forKey:@"Auto Save"];
        for (LEEditor *peer in root->windows)
            for (LETab *target in peer->tabs) [peer scheduleSave:target];
    }
    [self refresh];
#undef Is
}
@end

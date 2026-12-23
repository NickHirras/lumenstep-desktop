// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "LESpeller.h"
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
// Hands one Keep on Desktop request to the Widgets broker. Returns 1 when sent,
// 2 when left for Widgets to pick up, and 0 on failure.
static int lumenSendWidgetBrokerOp(NSDictionary *payload) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    const char *run = getenv("LUMEN_RUN");
    if (!run || !run[0]) run = getenv("XDG_RUNTIME_DIR");
    if (!json || !run || !run[0]) return 0;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];

    struct sockaddr_un address;
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    int length = snprintf(address.sun_path, sizeof address.sun_path, "%s/lumen-widgets.sock", run);
    int fd = length > 0 && (size_t)length < sizeof address.sun_path
        ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
    if (fd >= 0) {
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        struct timeval wait = { 1, 500000 };
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
        BOOL sent = NO;
        if (connect(fd, (struct sockaddr *)&address, sizeof address) == 0) {
            // Drain the state snapshot the broker greets each client with.
            char reply[4096];
            ssize_t got;
            size_t total = 0;
            while ((got = recv(fd, reply, sizeof reply, 0)) > 0 && total < 8 * 1024 * 1024) {
                total += (size_t)got;
                if (memchr(reply, '\n', (size_t)got)) break;
            }
            const char *bytes = [line bytes];
            size_t left = [line length];
            while (left > 0 && (got = send(fd, bytes, left, MSG_NOSIGNAL)) > 0) {
                bytes += got;
                left -= (size_t)got;
            }
            sent = left == 0;
            if (sent) {
                wait.tv_sec = 0;
                wait.tv_usec = 400000;
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
                got = recv(fd, reply, sizeof reply, 0);
            }
        }
        close(fd);
        if (sent) return 1;
    }

    NSString *launcher = @"/usr/lib/lumenstep/show-notifications";
    BOOL canLaunch = [[NSFileManager defaultManager] isExecutableFileAtPath:launcher];
    NSArray *arguments = nil;
    int file = open([[[NSString stringWithUTF8String:run]
        stringByAppendingPathComponent:@"lumen-widgets-pending.jsonl"] fileSystemRepresentation],
        O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (file < 0) return 0;
    BOOL queued = fchmod(file, 0600) == 0 &&
        write(file, [line bytes], [line length]) == (ssize_t)[line length];
    close(file);
    if (!queued) return 0;
    arguments = [NSArray arrayWithObjects:@"widgets", @"--background-drain", nil];
    if (canLaunch) {
        @try {
            [NSTask launchedTaskWithLaunchPath:launcher arguments:arguments];
        } @catch (NSException *exception) {
            NSLog(@"Keep on Desktop: %@", [exception reason]);
        }
    }
    return 2;
}

static NSArray *findOptions(void) {
    return List(@"Match Case", @"Whole Word", @"Regex", @"Wrap Around");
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
        request = [NSDictionary dictionaryWithObjectsAndKeys:@"drop_bind", @"op",
            [NSArray arrayWithObject:path], @"paths", [NSNumber numberWithBool:YES], @"place", nil];
    } else {
        if (![body length]) return;
        if ([body length] > 600)
            body = [body substringToIndex:[body rangeOfComposedCharacterSequenceAtIndex:600].location];
        request = [NSDictionary dictionaryWithObjectsAndKeys:@"pin_object", @"op", @"note", @"kind",
            [self titleForTab:tab] ?: @"Quick Note", @"title", [NSString stringWithString:body], @"text", nil];
    }
    int result = lumenSendWidgetBrokerOp(request);
    [self message:result == 1 ? @"Sent to the Desktop"
        : result == 2 ? @"It will appear when Widgets is running" : @"Could not reach Widgets"];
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
    if ([name isEqual:@"Markdown"]) items = LEMarkdownCommands();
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
- (void)recents:(NSString *)path {
    if (root != self) { [root recents:path]; return; }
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
    [self add:@"Quit Editor" to:app key:@"q"];
    for (NSMenu *m in List(app, file, edit, view))
        [self submenu:m in:main];
    [self add:@"New Tab" to:file key:@"n"];
    [self add:@"Open…" to:file key:@"o"];
    [self submenu:[self options:@"Open with Encoding"] in:file];
    recent = [self options:@"Recent Files"];
    [self submenu:recent in:file];
    [self recents:nil];
    [self add:@"Save" to:file key:@"s"];
    [self add:@"Save As…" to:file key:@"S"];
    [self add:@"Save a Copy…" to:file key:nil];
    [self add:@"Version History" to:file key:@"H"];
    [self add:@"Keep on Desktop" to:file key:nil];
    NSMenu *windowsMenu = [self options:@"Window"];
    [self submenu:windowsMenu in:main];
    [self add:@"New Window" to:windowsMenu key:@"N"];
    id beside = [self add:@"Open Beside" to:windowsMenu key:@"n"];
    [beside setKeyEquivalentModifierMask:NSCommandKeyMask|NSAlternateKeyMask];
    [self add:@"Move Tab to New Window" to:windowsMenu key:nil];
    [self add:@"Close Window" to:file key:@"W"];
    [self add:@"Export Plain Text…" to:file key:nil];
    [self add:@"Print…" to:file key:@"p"];
    [self add:@"Close Tab" to:file key:@"w"];
    [self add:@"Undo" to:edit key:@"z"];
    [self add:@"Redo" to:edit key:@"Z"];
    [self editing:edit];
    [self add:@"Find…" to:edit key:@"f"];
    [self add:@"Replace…" to:edit key:@"h"];
    [self add:@"Go to Line…" to:edit key:@"g"];
    [self add:@"Formatted" to:view key:nil];
    [self add:@"Source" to:view key:nil];
    [self add:@"Word Wrap" to:view key:nil];
    [self add:@"Line Numbers" to:view key:nil];
    [self add:@"Zoom In" to:view key:@"="];
    [self add:@"Zoom Out" to:view key:@"-"];
    [self add:@"Reset Zoom" to:view key:@"0"];
    [self add:@"Previous Tab" to:view key:@"["];
    [self add:@"Next Tab" to:view key:@"]"];
    [self add:@"Move Tab Left" to:view key:nil];
    [self add:@"Move Tab Right" to:view key:nil];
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
    if ([[item title] isEqual:@"Move Tab to New Window"]) return [tabs count] > 1 && !busy && ![LMReview activeIn:window] && ![LMPrintSheet activeIn:window];
    if (!tab) return YES;
    NSString *key = [item title], *group = [[item menu] title], *pref = [self preference:key];
    if ([key isEqual:@"Keep on Desktop"] && [group isEqual:@"File"])
        return [self savedDesktopPath] != nil || [tab->doc->buffer length] > 0;
    if ([key isEqual:@"Undo"]) return [tab->doc->history canUndo];
    if ([key isEqual:@"Redo"]) return [tab->doc->history canRedo];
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
    else if ([group isEqual:@"Zoom"]) on = [key integerValue] == tab->zoom;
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
    if (Is("Close Window")) { [self closeWindow]; return; }
    if (Is("Save a Copy…")) {
        LEBuffer *buffer = [[tab->doc->buffer mutableCopy] autorelease];
        LETab *copy = [[[LETab alloc] initWithBuffer:buffer path:nil] autorelease];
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
        NSInteger z = Is("Reset Zoom")       ? 100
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
        [self save:copy as:YES];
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

// SPDX-License-Identifier: GPL-2.0-or-later
// Part of SettingsView. Only a confirmed edit crosses the preferences socket.
// Each edit includes the displaced shortcuts, so Undo restores them together.
- (NSArray *)shortcutCommands { return field(field(state,@"inputs"),@"shortcutCommands"); }
- (NSDictionary *)shortcutApp:(NSString *)name {
    return field(field(field(state,@"inputs"),@"appCommands"),name);
}
- (NSDictionary *)shortcutMap {
    NSDictionary *inputs=field(state,@"inputs"), *desktop=field(inputs,@"shortcuts");
    if (![field(inputs,@"appCommands") count]) return desktop;
    NSMutableDictionary *map=[NSMutableDictionary dictionaryWithDictionary:desktop];
    for (NSString *name in field(inputs,@"appCommands"))
        [map setObject:field(field(inputs,@"appShortcuts"),name) ?: field([self shortcutApp:name],@"defaults") forKey:name];
    return map;
}
- (NSString *)shortcutHint:(NSString *)label command:(NSString *)command fallback:(NSString *)fallback {
    NSString *combo=[self shortcutMap] ? [field([self shortcutMap],command) firstObject] : fallback;
    return combo ? [NSString stringWithFormat:@"%@ (%@)",label,combo] : label;
}
- (NSString *)shortcutTitle:(NSString *)name {
    for (NSArray *row in [self shortcutCommands])
        if ([[row firstObject] isEqual:name]) return [row objectAtIndex:1];
    return nil;
}
- (BOOL)lumenWantsPhysicalKeys { return recording; }
- (BOOL)lumenRecordsShortcut { return recording; }
- (BOOL)acceptsFirstResponder { return recording; }
- (void)stopRecording {
    if (recording) LMWindowSetInhibitsShortcuts([self window], NO);
    recording=NO;
}
- (void)closeShortcutEdit {
    [self stopRecording];
    [shortcutEdit release]; shortcutEdit=nil;
}
- (void)returnToShortcuts {
    NSString *origin=[[[shortcutEdit objectForKey:@"source"] retain] autorelease];
    [self closeShortcutEdit];
    [self render];
    [self focusControl:[controls objectForKey:origin] ?: [controls objectForKey:@"keys.filter"]];
}
- (void)recordShortcut {
    if (![[self window] isKeyWindow] || !LMWindowSetInhibitsShortcuts([self window],YES)) {
        [shortcutEdit setObject:@"Recording is unavailable in this session." forKey:@"message"];
    } else {
        recording=YES;
        [shortcutEdit removeObjectForKey:@"message"];
    }
    [shortcutEdit removeObjectForKey:@"proposed"];
    [self render];
    [form scrollPoint:NSZeroPoint];
    if (recording) [[self window] makeFirstResponder:self];
    else [self focusControl:[controls objectForKey:@"keys.cancel"]];
}
// Resolve a reset or a recorded combination against every owner, including
// commands outside the visible category. Never drop another key without review.
- (void)proposeShortcuts:(NSDictionary *)changes summary:(NSString *)summary {
    NSMutableDictionary *proposed=[NSMutableDictionary dictionaryWithDictionary:[self shortcutMap]];
    NSMutableArray *warnings=[NSMutableArray array];
    for (NSString *name in changes) {
        NSString *scope=text([self shortcutApp:name],@"app");
        for (NSString *combo in [changes objectForKey:name]) {
            for (NSString *other in [shortcutEdit objectForKey:@"original"]) {
                if ([changes objectForKey:other] || ![[proposed objectForKey:other] containsObject:combo]) continue;
                NSString *owner=text([self shortcutApp:other],@"app");
                if (![scope isEqual:owner]) {
                    if ([scope length] && [owner length]) continue;
                    if (![owner length] && [field([self shortcutApp:name],@"defaults") containsObject:combo]) {
                        [warnings addObject:[NSString stringWithFormat:@"The desktop still uses %@ for %@.",combo,[self shortcutTitle:other]]];
                        continue;
                    }
                    NSString *where=[owner length] ? text([self shortcutApp:other],@"group") : @"the desktop";
                    NSString *conflict=[NSString stringWithFormat:@"%@ is assigned to %@ in %@. Change that shortcut first.",
                        combo,[self shortcutTitle:other],where];
                    if (![owner length] || field(field(field(state,@"inputs"),@"appShortcuts"),other)) {
                        [shortcutEdit setObject:conflict forKey:@"message"];
                        [shortcutEdit removeObjectForKey:@"proposed"];
                        return;
                    }
                    [warnings addObject:[NSString stringWithFormat:@"%@ will take precedence over %@ in %@.",
                        combo,[self shortcutTitle:other],where]];
                    continue;
                }
                NSMutableArray *left=[NSMutableArray arrayWithArray:[proposed objectForKey:other]];
                [left removeObject:combo];
                [proposed setObject:left forKey:other];
                NSString *title=[self shortcutTitle:other];
                if ([title hasSuffix:@"…"]) title=[title substringToIndex:[title length]-1];
                [warnings addObject:[NSString stringWithFormat:@"%@ will be removed from %@.",combo,title]];
            }
        }
    }
    [proposed addEntriesFromDictionary:changes];
    if ([warnings count]) summary=[NSString stringWithFormat:@"%@ %@",summary,[warnings componentsJoinedByString:@" "]];
    [shortcutEdit setObject:summary forKey:@"message"];
    [shortcutEdit setObject:[warnings count] ? @"Reassign" : @"Save" forKey:@"verb"];
    if (![proposed isEqual:[self shortcutMap]]) [shortcutEdit setObject:proposed forKey:@"proposed"];
    else {
        [shortcutEdit removeObjectForKey:@"proposed"];
        [shortcutEdit setObject:@"This command already uses its default shortcuts." forKey:@"message"];
    }
}
- (void)reviewShortcut:(NSString *)combo {
    NSString *name=text(shortcutEdit,@"name");
    NSString *reserved=field(field(field(state,@"inputs"),@"shortcutReserved"),combo);
    if (![name length]) {
        [draft removeObjectForKey:@"keys.custom"];
        [draft setObject:combo forKey:@"keys.exact"];
        [draft setObject:combo forKey:@"keys.query"];
        [self returnToShortcuts];
        return;
    }
    NSDictionary *app=[self shortcutApp:name], *inputs=field(state,@"inputs");
    if (app && !reserved) reserved=field(field(field(inputs,@"appReserved"),text(app,@"app")),combo);
    NSArray *now=field([self shortcutMap],name);
    NSString *message=nil;
    if (reserved) message=[NSString stringWithFormat:@"%@ is reserved for %@.",combo,reserved];
    else if ([now containsObject:combo]) message=[NSString stringWithFormat:@"%@ is already assigned here.",combo];
    else if (![field(inputs,app ? @"appChoices" : @"shortcutChoices") containsObject:combo])
        message=[NSString stringWithFormat:app ? @"Received %@. Use Ctrl or Alt with a letter or number. Shift is optional." :
            @"Received %@. Try Super, Ctrl+Shift or Ctrl+Alt with a letter or number.",combo];
    if (message) [shortcutEdit setObject:message forKey:@"message"];
    else {
        NSMutableArray *keys=[NSMutableArray arrayWithArray:now];
        NSUInteger slot=number(shortcutEdit,@"slot");
        if (slot<[keys count]) [keys replaceObjectAtIndex:slot withObject:combo];
        else [keys addObject:combo];
        NSString *summary=[NSString stringWithFormat:@"Use %@ for %@?",combo,[self shortcutTitle:name]];
        if (!app && ![combo containsString:@"Super+"] && [combo hasPrefix:@"Ctrl+"])
            summary=[summary stringByAppendingString:@" Desktop shortcuts take priority over app shortcuts."];
        [self proposeShortcuts:[NSDictionary dictionaryWithObject:keys forKey:name] summary:summary];
    }
    [self render];
    [self focusControl:[controls objectForKey:@"keys.save"] ?: [controls objectForKey:@"keys.retry"]];
    NSAccessibilityPostNotificationWithUserInfo(self,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text(shortcutEdit,@"message") forKey:NSAccessibilityAnnouncementKey]);
}
- (BOOL)captureShortcut:(NSEvent *)event {
    if (!recording) return NO;
    if ([event type]==NSLeftMouseDown || [event type]==NSRightMouseDown || [event type]==NSOtherMouseDown) {
        [self stopRecording];
        [shortcutEdit setObject:@"Recording stopped." forKey:@"message"];
        [self render];
        return NO;
    }
    if ([event type]!=NSKeyDown && [event type]!=NSKeyUp) return NO;
    if ([event isARepeat]) return YES;
    NSString *key=[event charactersIgnoringModifiers];
    BOOL logo=[key hasPrefix:@"Super_"];
    if ([event type]==NSKeyUp) {
        if (logo) {
            [self stopRecording]; [self reviewShortcut:@"Super"];
        }
        return YES;
    }
    if (logo || [key hasPrefix:@"Control_"] || [key hasPrefix:@"Alt_"] ||
        [key hasPrefix:@"Shift_"] || [key hasPrefix:@"ISO_Level"]) return YES;
    NSUInteger flags=[event modifierFlags];
    [self stopRecording];
    if ([key isEqual:@"Tab"] && !(flags&(NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask))) {
        [shortcutEdit setObject:@"Choose an option or try again to record." forKey:@"message"];
        [self render];
        [self focusControl:[controls objectForKey:@"keys.remove"] ?: [controls objectForKey:@"keys.retry"]];
        return YES;
    }
    if ([key isEqual:@"Escape"] && !(flags&(NSControlKeyMask|NSCommandKeyMask|NSAlternateKeyMask|NSShiftKeyMask))) {
        [self returnToShortcuts]; return YES;
    }
    NSDictionary *names=[NSDictionary dictionaryWithObjectsAndKeys:@"Esc",@"Escape",@"Space",@"space",
        @"/",@"slash",@".",@"period",@",",@"comma",@"-",@"minus",@"=",@"equal",nil];
    NSMutableArray *parts=[NSMutableArray array];
    if (flags&NSCommandKeyMask) [parts addObject:@"Ctrl"];
    if (flags&NSControlKeyMask) [parts addObject:@"Super"];
    if (flags&NSAlternateKeyMask) [parts addObject:@"Alt"];
    if (flags&NSShiftKeyMask) [parts addObject:@"Shift"];
    [parts addObject:[names objectForKey:key] ?: ([key length]==1 ? [key uppercaseString] : key)];
    [self reviewShortcut:[parts componentsJoinedByString:@"+"]];
    return YES;
}
- (void)shortcutAction:(NSString *)key {
    if (recording) [self stopRecording];
    if ([key isEqual:@"input.shortcuts"] || [key isEqual:@"keys.back"]) {
        [self rememberLocation];
        tab=tab==7 ? 0 : 7;
        [self render];
        [self focusControl:[controls objectForKey:tab==7 ? @"keys.filter" : @"input.shortcuts"]];
    } else if ([key isEqual:@"keys.custom"]) {
        [draft setObject:[NSNumber numberWithBool:!number(draft,key)] forKey:key]; [self render];
        [form scrollPoint:NSZeroPoint];
    } else if ([key isEqual:@"keys.filter"]) {
        if (firstShortcut) [self focusControl:[controls objectForKey:firstShortcut]];
    } else if ([key isEqual:@"keys.cancel"]) [self returnToShortcuts];
    else if ([key isEqual:@"keys.retry"]) [self recordShortcut];
    else if ([key isEqual:@"keys.save"]) {
        if ([field(shortcutEdit,@"original") isEqual:[self shortcutMap]]) {
            NSDictionary *proposed=field(shortcutEdit,@"proposed");
            NSMutableDictionary *apps=[NSMutableDictionary dictionary], *desktop=[NSMutableDictionary dictionary];
            for (NSString *name in proposed) {
                NSDictionary *app=[self shortcutApp:name];
                NSArray *keys=field(proposed,name);
                if (!app) [desktop setObject:keys forKey:name];
                else if (![keys isEqual:field(app,@"defaults")]) [apps setObject:keys forKey:name];
            }
            BOOL appEdit=[desktop isEqual:field(field(state,@"inputs"),@"shortcuts")];
            [self send:appEdit ? @"input.appShortcuts" : @"input.shortcuts" value:appEdit ? apps : desktop
                from:text(shortcutEdit,@"source")];
        }
        [self returnToShortcuts];
    } else if ([key isEqual:@"keys.remove"]) {
        NSString *name=text(shortcutEdit,@"name");
        NSMutableArray *left=[NSMutableArray arrayWithArray:field([self shortcutMap],name)];
        [left removeObjectAtIndex:number(shortcutEdit,@"slot")];
        [self proposeShortcuts:[NSDictionary dictionaryWithObject:left forKey:name]
            summary:[NSString stringWithFormat:@"Remove %@ from %@?",text(shortcutEdit,@"old"),[self shortcutTitle:name]]];
        [self render]; [self focusControl:[controls objectForKey:@"keys.save"]];
    } else if ([key hasPrefix:@"keys.restore."] || [key isEqual:@"keys.default"]) {
        BOOL single=[key isEqual:@"keys.default"];
        if (!single) shortcutEdit=[[NSMutableDictionary alloc] initWithObjectsAndKeys:key,@"source",[self shortcutMap],@"original",nil];
        NSString *group=single ? [self shortcutTitle:text(shortcutEdit,@"name")] : [key substringFromIndex:[@"keys.restore." length]];
        NSMutableDictionary *changes=[NSMutableDictionary dictionary];
        for (NSArray *row in [self shortcutCommands])
            if (single ? [[row firstObject] isEqual:text(shortcutEdit,@"name")] :
                ([group isEqual:@"All"] ? ![self shortcutApp:[row firstObject]] : [[row objectAtIndex:2] isEqual:group]))
                [changes setObject:[row lastObject] forKey:[row firstObject]];
        [self proposeShortcuts:changes summary:[group isEqual:@"All"] ? @"Restore all desktop shortcuts?" :
            [NSString stringWithFormat:@"Restore the default shortcuts for %@?",group]];
        [self render]; [form scrollPoint:NSZeroPoint]; [self focusControl:[controls objectForKey:@"keys.cancel"]];
    } else {
        shortcutEdit=[[NSMutableDictionary alloc] initWithObjectsAndKeys:key,@"source",[self shortcutMap],@"original",nil];
        if (![key isEqual:@"keys.find"]) {
            NSString *name=[key pathExtension];
            int slot=[key hasPrefix:@"keys.alt."];
            NSArray *keys=field([self shortcutMap],name);
            [shortcutEdit setObject:name forKey:@"name"];
            [shortcutEdit setObject:[NSNumber numberWithInt:slot] forKey:@"slot"];
            if (slot<[keys count]) [shortcutEdit setObject:[keys objectAtIndex:slot] forKey:@"old"];
        }
        [self recordShortcut];
    }
}
- (void)shortcutPage {
    if (shortcutEdit) {
        NSString *name=text(shortcutEdit,@"name"), *old=text(shortcutEdit,@"old");
        BOOL find=[text(shortcutEdit,@"source") isEqual:@"keys.find"];
        [self heading:find ? @"Find by Shortcut" : [self shortcutTitle:name] ?: @"Restore Defaults"];
        if ([self shortcutApp:name]) [self row:@"Application" detail:text([self shortcutApp:name],@"group")];
        if ([old length]) [self row:@"Current shortcut" detail:old];
        [self help:recording ? @"Press a key combination. Tab moves to options. Esc cancels." : text(shortcutEdit,@"message")];
        NSMutableArray *buttons=[NSMutableArray arrayWithObject:[self button:@"Cancel" key:@"keys.cancel"]];
        if (!recording && (find || [name length])) [buttons addObject:[self button:@"Try Again" key:@"keys.retry"]];
        if (field(shortcutEdit,@"proposed")) [buttons addObject:[self button:text(shortcutEdit,@"verb") key:@"keys.save"]];
        [self buttons:buttons];
        if ([name length] && !field(shortcutEdit,@"proposed")) {
            NSMutableArray *options=[NSMutableArray array];
            if ([old length]) [options addObject:[self button:@"Remove" key:@"keys.remove"]];
            [options addObject:[self button:@"Restore Default" key:@"keys.default"]];
            [self buttons:options];
        }
        return;
    }
    [firstShortcut release]; firstShortcut=nil;
    NSString *query=text(draft,@"keys.query");
    NSTextField *filter=[self input:query key:@"keys.filter"];
    [(LMLabeledField *)filter setSearchMode:YES];
    [[filter cell] setPlaceholderString:@"Search commands"];
    [form addRow:nil controls:[NSArray arrayWithObjects:filter,[self button:@"Find by Shortcut…" key:@"keys.find"],nil]];
    [self check:@"Customized only" key:@"keys.custom" on:number(draft,@"keys.custom")];
    NSString *prior=nil;
    NSDictionary *map=[self shortcutMap];
    for (NSArray *row in [self shortcutCommands]) {
        NSString *name=[row firstObject], *title=[row objectAtIndex:1], *group=[row objectAtIndex:2];
        NSArray *keys=field(map,name);
        BOOL changed=![keys isEqual:[row lastObject]];
        if (number(draft,@"keys.custom") && !changed) continue;
        NSString *haystack=[NSString stringWithFormat:@"%@ %@ %@",title,group,[keys componentsJoinedByString:@" "]];
        if (field(draft,@"keys.exact") ? ![keys containsObject:query] :
            ([query length] && [haystack rangeOfString:query options:NSCaseInsensitiveSearch].location==NSNotFound)) continue;
        if (![prior isEqual:group]) {
            [self heading:group]; prior=group;
        }
        NSMutableArray *buttons=[NSMutableArray array];
        for (int i=0;i<2;i++) {
            NSString *label=i<[keys count] ? [keys objectAtIndex:i] : i ? @"Add Alternate…" : @"Set Shortcut…";
            NSString *key=[(i ? @"keys.alt." : @"keys.set.") stringByAppendingString:name];
            if (!firstShortcut) firstShortcut=[key copy];
            NSString *accessible=[NSString stringWithFormat:@"%@, %@, %@",title,i ? @"alternate" : @"primary",label];
            if ([self shortcutApp:name]) accessible=[NSString stringWithFormat:@"%@, %@",group,accessible];
            [buttons addObject:[self button:label about:accessible key:key]];
            if (![keys count]) break;
        }
        LMPreferenceRow *line=[form addRow:title controls:buttons];
        if (changed) [line setDetail:@"Customized"];
    }
    if (!prior) {
        NSString *owner=field(field(field(state,@"inputs"),@"shortcutReserved"),query);
        [self help:owner ? [NSString stringWithFormat:@"%@ is reserved for %@.",query,owner] :
            field(draft,@"keys.exact") ? @"No listed command uses this shortcut." :
            [query length] ? @"No matching commands." : @"All shortcuts use their defaults."];
    }
    NSMutableArray *groups=[NSMutableArray array];
    BOOL desktopChanges=NO;
    for (NSArray *row in [self shortcutCommands]) {
        NSString *group=[row objectAtIndex:2];
        if (![[row lastObject] isEqual:field(map,[row firstObject])]) {
            if (![groups containsObject:group]) [groups addObject:group];
            if (![self shortcutApp:[row firstObject]]) desktopChanges=YES;
        }
    }
    if ([groups count]) {
        [self heading:@"Restore Defaults"];
        for (NSString *group in groups)
            [form addRow:group controls:[NSArray arrayWithObject:[self button:@"Restore…" about:
                [@"Restore " stringByAppendingString:group] key:[@"keys.restore." stringByAppendingString:group]]]];
        if (desktopChanges) [self buttons:[NSArray arrayWithObject:[self button:@"Restore All Desktop Shortcuts…" key:@"keys.restore.All"]]];
    }
    [self buttons:[NSArray arrayWithObject:[self button:@"Back to Keyboard" key:@"keys.back"]]];
}

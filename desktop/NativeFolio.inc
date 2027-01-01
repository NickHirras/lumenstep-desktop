// SPDX-License-Identifier: GPL-2.0-or-later
// Only an explicit cover activation changes the running desktop.
- (NSDictionary *)selectedFolio {
    if (folioEdit) return folioEdit;
    NSArray *packs=field(state,@"folios");
    NSString *wanted=folioChoice ?: text(state,@"folioActive");
    for (NSDictionary *pack in packs) if ([text(pack,@"id") isEqual:wanted]) return pack;
    return [packs firstObject];
}
- (void)editFolio:(NSDictionary *)pack source:(NSString *)path {
    [accentPanel close];
    if (studioUsed) [self send:@"folio.dismiss" value:@""];
    studioUsed=studioConsent=studioKeeping=NO; studioImages=YES;
    studioMode=studioModel=versionIndex=0;
    [studioPrompt release]; studioPrompt=nil;
    [studioIdeas release]; studioIdeas=nil;
    [studioLocks release]; studioLocks=nil;
    [versions release]; versions=nil;
    [lastEdit release]; lastEdit=nil;
    studioRevision=number(state,@"studioRevision");
    folioPage=0;
    folioSharing=folioPermission=NO;
    [folioEdit autorelease]; folioEdit=[pack mutableCopy];
    [folioImport autorelease]; folioImport=[path length] ? [path copy] : nil;
    folioDark=NO;
    for (NSString *side in words(@"light|dark"))
        if (pack) [folioEdit setObject:[[field(pack,side) mutableCopy] autorelease] forKey:side];
}
- (void)folioUpdate:(NSString *)key value:(id)value {
    NSString *side=folioDark ? @"dark" : @"light";
    BOOL global=[words(@"name|author|description") containsObject:key];
    NSMutableDictionary *target=global ? folioEdit : field(folioEdit,side);
    [target setObject:[[value copy] autorelease] forKey:key];
    if (!global) {
        if ([key isEqual:@"wallpaper"]) {
            [target removeObjectForKey:@"preview"];
            // Built-in names refer to procedural pictures. Use the shell's prepared thumbnails.
            for (NSDictionary *pack in field(state,@"folios"))
                for (NSString *mode in words(@"light|dark")) {
                    NSDictionary *face=field(pack,mode);
                    if ([value isEqual:field(face,@"wallpaper")] && field(face,@"preview"))
                        [target setObject:field(face,@"preview") forKey:@"preview"];
                }
        }
        if ([words(@"surface|ink|accent") containsObject:key]) {
            NSButton *well=field(controls,[@"folio.well." stringByAppendingString:key]);
            [self showAccent:LMColorFromHex(value) onButton:well];
            [well setToolTip:[NSString stringWithFormat:@"Choose %@ color",[key isEqual:@"ink"] ? @"text" : key]];
            LMPreferenceLabel *ratio=field(controls,@"folio.contrast");
            [ratio setStringValue:folioContrast(target,folioDark)]; [ratio setToolTip:[ratio stringValue]];
        }
        FolioSample *sample=field(controls,[@"folio.sample." stringByAppendingString:side]);
        [sample show:target label:folioDark ? @"Dark" : @"Light" scale:scale rtl:rtl];
    }
    [self studioRecord:[side stringByAppendingString:key]];
}
- (void)folioField:(NSString *)name key:(NSString *)key data:(NSDictionary *)data {
    LMLabeledField *t=(LMLabeledField *)[self input:text(data,key) key:[@"folio.field." stringByAppendingString:key]];
    LMPreferenceRow *r=[form addRow:name controls:[NSArray arrayWithObject:t]];
    [t setFieldLabel:r->label]; r->minimum=LMLayoutNavigationMin; r->gap=LMSpace4;
}
- (NSArray *)folioWallpapers {
    NSMutableArray *walls=[NSMutableArray arrayWithArray:words(@"Dawn|Dusk|Aurora|Dunes|Fjord|Canopy|Prism|Obsidian")];
    for (NSString *side in words(@"light|dark")) {
        NSString *wall=text(field(folioEdit,side),@"wallpaper");
        if (![walls containsObject:wall]) [walls addObject:wall];
    }
    return walls;
}
- (NSArray *)folioReveals {
    return words(@"surprise|light|dissolve|curtain|drift|iris|horizon|off");
}
- (void)folioColor:(NSString *)name key:(NSString *)key data:(NSDictionary *)data {
    NSString *hex=text(data,key);
    LMLabeledField *t=(LMLabeledField *)[self input:hex key:[@"folio.field." stringByAppendingString:key]];
    NSButton *well=[self button:@"Choose…" key:[@"folio.well." stringByAppendingString:key]];
    [self showAccent:LMColorFromHex(hex) onButton:well];
    [well setToolTip:[NSString stringWithFormat:@"Choose %@ color", [name lowercaseString]]];
    LMPreferenceRow *r=[form addRow:name controls:[NSArray arrayWithObjects:t,well,nil]];
    [t setFieldLabel:r->label]; r->gap=LMSpace4;
}
- (void)folioSlider:(NSString *)name key:(NSString *)key data:(NSDictionary *)v min:(int)low max:(int)high {
    NSString *command=[@"folio." stringByAppendingString:key];
    LMValueSlider *s=[self control:[LMValueSlider class] key:command];
    [s setMinValue:low]; [s setMaxValue:high]; [s setContinuous:YES];
    [s setIntValue:round(100*[field(v,key) doubleValue])];
    NSString *title=[name stringByAppendingString:@" (%)"];
    [s setToolTip:title];
    NSTextField *exact=[self input:[NSString stringWithFormat:@"%d",[s intValue]] key:[@"exact." stringByAppendingString:command]];
    [exact setToolTip:title];
    [form addRow:title controls:[NSArray arrayWithObjects:s,exact,nil]]->gap=LMSpace4;
}
- (void)editFolioDark:(BOOL)dark focus:(NSPoint)point {
    if (!folioEdit || folioImport) return;
    [accentPanel close];
    // End the old field editor before reusing its field for the other variant.
    [[self window] makeFirstResponder:field(controls,@"folio.variant")];
    folioDark=dark;
    if (point.x>=0 && point.y>=0) {
        [self folioUpdate:@"x" value:[NSNumber numberWithDouble:MIN(1,point.x)]];
        [self folioUpdate:@"y" value:[NSNumber numberWithDouble:MIN(1,point.y)]];
    }
    [self render];
}
- (void)folioEditor {
    [self folioField:@"Name" key:@"name" data:folioEdit];
    [self choice:@"Editing" key:@"folio.variant" items:words(@"Light|Dark") index:folioDark];
    NSDictionary *v=field(folioEdit,folioDark ? @"dark" : @"light");
    NSArray *sections=words(@"Palette|Picture|Material|Fonts|Details");
    if (!folioTabs) {
        folioTabs=[[LMSegments alloc] initWithFrame:NSZeroRect labels:sections target:self action:@selector(action:)];
        [folioTabs setEqualWidths:NO];
    }
    [folioTabs setSegmentFont:LMFont(LMTypeLabelSize*scale,NO)];
    if (folioMenu) [self choice:@"Section" key:@"folio.section" items:sections index:folioPage];
    else {
        [folioTabs setSelectedIndex:folioPage];
        [nextControls setObject:folioTabs forKey:@"folio.section"];
        [order addObject:[folioTabs selectedButton]];
        [self tiles:[NSArray arrayWithObject:folioTabs] height:ceil(LMSizeControl*scale)];
    }
    if (folioPage==0) {
        [self folioColor:@"Accent" key:@"accent" data:v];
        [self folioColor:@"Surface" key:@"surface" data:v];
        [self folioColor:@"Text" key:@"ink" data:v];
        LMPreferenceLabel *ratio=[self row:@"Text contrast" detail:folioContrast(v,folioDark)];
        [nextControls setObject:ratio forKey:@"folio.contrast"];
    } else if (folioPage==1) {
        NSArray *walls=[self folioWallpapers];
        NSMutableArray *names=[NSMutableArray array];
        for (NSString *wall in walls) [names addObject:wallpaperDisplayTitle(wall)];
        [self choice:@"Wallpaper" key:@"folio.wallpaper" items:names index:[walls indexOfObject:text(v,@"wallpaper")]];
        [self buttons:[NSArray arrayWithObjects:[self button:@"Choose Picture…" key:@"folio.art"],
            [self button:@"Swap Pictures" key:@"folio.swap"],[self button:@"Reset Crop" key:@"folio.reset"],nil]];
        [self help:@"Click the picture to center the crop on a detail, or adjust its position below."];
        [self folioSlider:@"Zoom" key:@"zoom" data:v min:100 max:300];
        [self folioSlider:@"From left" key:@"x" data:v min:0 max:100];
        [self folioSlider:@"From top" key:@"y" data:v min:0 max:100];
    } else if (folioPage==2) {
        int finish=[words(@"plain|frosted|tinted") indexOfObject:text(v,@"treatment")];
        [self choice:@"Surface" key:@"folio.treatment" items:words(@"Plain|Frosted|Tinted") index:finish];
        [self folioSlider:@"Warmth" key:@"warmth" data:v min:-100 max:100];
        if (finish!=0) [self folioSlider:@"Translucency" key:@"translucency" data:v min:0 max:100];
        [self help:@"Warmth shifts windows from cool to warm. Plain keeps the Dock and menu bar opaque."];
    } else if (folioPage==3) {
        int i=0;
        for (NSString *k in words(@"font|heading|mono")) {
            NSArray *choices=[k isEqual:@"mono"] ? field(state,@"terminalFonts") : field(state,@"fonts");
            NSMutableArray *fonts=[NSMutableArray arrayWithArray:choices ?: [NSArray array]];
            NSString *family=text(v,k);
            if (![fonts containsObject:family]) [fonts insertObject:family atIndex:0];
            [self choice:[words(@"Interface|Headings|Monospace") objectAtIndex:i++] key:[@"folio." stringByAppendingString:k]
                items:fonts index:[fonts indexOfObject:family]];
        }
        [self sample:@"Aa   The quick brown fox" face:text(v,@"heading") size:LMTypeHeadingSize];
        [self sample:@"~/Studio   0O 1il  {} []" face:text(v,@"mono") size:LMTypeLabelSize];
    } else {
        [self folioField:@"Creator" key:@"author" data:folioEdit];
        [self folioField:@"Description" key:@"description" data:folioEdit];
    }
    BOOL active=[field(folioEdit,@"id") isEqual:text(state,@"folioActive")];
    [self buttons:[NSArray arrayWithObjects:[self button:@"Cancel" key:@"folio.cancel"],
        [self button:active ? @"Save & Apply" : @"Save Folio" key:@"folio.save"],nil]];
}
- (void)syncFolio {
    if (studioRevision!=number(state,@"studioRevision")) {
        studioRevision=number(state,@"studioRevision");
        if (studioMode && [field(state,@"studioResults") count]) {
            [studioIdeas release]; studioIdeas=[field(state,@"studioResults") copy];
        }
    }
    if (folioRevision!=number(state,@"folioRevision")) {
        folioRevision=number(state,@"folioRevision");
        if ([field(state,@"folioDraft") count] && ![text(state,@"folioMessage") length]) [self editFolio:field(state,@"folioDraft") source:text(state,@"folioImport")];
        else if ([text(state,@"folioSelected") length]) {
            [self editFolio:nil source:nil];
            [folioChoice autorelease]; folioChoice=[text(state,@"folioSelected") copy];
        }
    }
}
- (void)folios {
    NSArray *packs=field(state,@"folios");
    if (![packs count]) {
        if (!folioRequested && packs) {
            folioRequested=YES;
            [self send:@"folio.list" value:@""];
        }
        [self help:text(state,@"folioMessage")];
        return;
    }
    NSDictionary *pack=[self selectedFolio];
    if (folioSharing) {
        [self heading:@"Share Folio"];
        [self row:@"Theme" detail:text(pack,@"name")];
        NSMutableOrderedSet *families=[NSMutableOrderedSet orderedSet];
        for (NSString *side in words(@"light|dark"))
            for (NSString *role in words(@"font|heading|mono"))
                [families addObject:text(field(pack,side),role)];
        [self row:@"Fonts" detail:[[families array] componentsJoinedByString:@", "]];
        [self help:@"Share names only unless the licenses allow others to receive the font files. A license to use a font may not allow sharing it."];
        [self check:@"I have permission to share these font files" key:@"folio.permission" on:folioPermission];
        if (folioPermission)
            [self help:@"Choose up to eight .ttf or .otf files, then one UTF-8 text file with all required copyright and license notices. Folio checks the files. You confirm the rights."];
        [self buttons:[NSArray arrayWithObjects:[self button:@"Cancel" key:@"folio.cancel"],
            [self button:folioPermission ? @"Choose Font Files…" : @"Share Names Only…" key:@"folio.export"],nil]];
        [self help:text(state,@"folioMessage")];
        return;
    }
    if (!folioEdit) {
        // Keep the heading's height stable as Undo appears and expires.
        NSButton *undo=[self button:@"Undo" key:@"folio.undo"];
        [undo setHidden:!number(state,@"folioUndo")];
        LMPreferenceRow *head=[form addRow:@"Folio" controls:[NSArray arrayWithObject:undo]];
        head->size=LMTypeHeadingSize; head->bold=head->hugControls=head->ungrouped=YES; head->gap=LMSpace1;
        [self buttons:[NSArray arrayWithObjects:[self button:@"Create Folio…" key:@"folio.create"],
            [self button:@"Imagine…" key:@"folio.start"],[self button:@"From Pictures…" key:@"folio.picture"],[self button:@"Install…" key:@"folio.preview"],nil]];
        FolioGrid *gallery=field(controls,@"folio.grid") ?: [[[FolioGrid alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:gallery forKey:@"folio.grid"];
        NSMutableArray *tiles=[NSMutableArray array];
        for (NSDictionary *item in packs) {
            NSString *uid=text(item,@"id"), *name=text(item,@"name");
            FolioTile *tile=[self control:[FolioTile class] key:[@"folio.tile." stringByAppendingString:uid]];
            [tile setTitle:name]; [tile setToolTip:[NSString stringWithFormat:@"Use %@. %@",name,text(item,@"description")]];
            tile->active=[uid isEqual:text(state,@"folioActive")]; tile->mirror=rtl;
            [tile->cover show:item scale:scale rtl:rtl];
            [tile setNeedsDisplay:YES];
            FolioActions *more=[self control:[FolioActions class] key:[@"folio.more." stringByAppendingString:uid]];
            [more setToolTip:[@"Actions for " stringByAppendingString:name]];
            NSArray *items=number(item,@"builtin") ? words(@"Customize…|Share…|Duplicate…") :
                words(@"Edit…|Share…|Duplicate…|Rename…|Move to Trash");
            if (![[more itemTitles] isEqual:items]) {
                [more removeAllItems]; [more addItemsWithTitles:items]; [[more menu] setAutoenablesItems:NO];
            }
            if ([items count]>3) [[more itemAtIndex:4] setEnabled:!tile->active];
            if (![more accessibilityExpanded]) [more selectItemAtIndex:-1];
            tile->more=more;
            if ([tile superview]!=gallery) [gallery addSubview:tile];
            if ([more superview]!=gallery) [gallery addSubview:more];
            [tiles addObject:tile];
        }
        for (FolioTile *old in gallery->tiles) if (![tiles containsObject:old]) {
            [old->more removeFromSuperview]; [old removeFromSuperview];
        }
        [gallery->tiles release]; gallery->tiles=[tiles copy];
        LMPreferenceRow *row=[self tiles:[NSArray arrayWithObject:gallery] height:LMSizeMessageRow];
        [cardRows addObject:row];
        [self help:text(state,@"folioMessage")];
        return;
    }
    [self heading:folioImport ? @"Install Folio" : @"Folio Studio"];
    if (folioImport) [self row:@"Name" detail:text(pack,@"name")];
    NSMutableArray *samples=[NSMutableArray array];
    for (NSString *side in words(@"light|dark")) {
        NSString *key=[@"folio.sample." stringByAppendingString:side];
        FolioSample *sample=field(controls,key) ?: [[[FolioSample alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:sample forKey:key];
        BOOL editing=folioEdit && !folioImport;
        [sample editor:editing ? self : nil selected:editing && (folioDark==[side isEqual:@"dark"]) crop:editing && folioPage==1];
        [sample show:field(pack,side) label:[side capitalizedString] scale:scale rtl:rtl];
        [sample setDeveloping:[text(state,@"studioBusy") length]>0];
        [samples addObject:sample];
    }
    LMPreferenceRow *r=[self tiles:samples height:LMSizeMessageRow*2+ceil(LMTypeHeadingSize*scale*2)];
    r->minimum=LMLayoutNavigationMin;
    if (folioImport) {
        [self help:text(pack,@"description")];
        [self row:@"Creator" detail:text(pack,@"author")];
        if ([field(pack,@"fonts") count]) {
            [self row:@"Included fonts" detail:[[field(pack,@"fonts") valueForKey:@"face"] componentsJoinedByString:@", "]];
            [self help:@"These fonts become available when you apply this Folio. Switching away removes them from the session font list. Reopen apps that still show the old fonts."];
        }
        for (NSString *side in words(@"light|dark")) {
            NSDictionary *v=field(pack,side);
            [self row:[side capitalizedString] detail:[NSString stringWithFormat:@"%@ · %@ · %@",
                text(v,@"font"),text(v,@"heading"),text(v,@"mono")]];
        }
        [self buttons:[NSArray arrayWithObjects:[self button:@"Cancel" key:@"folio.cancel"],
            [self button:@"Install" key:@"folio.install"],nil]];
    } else {
        [self studioTools];
        if (!studioMode) [self folioEditor];
    }
    [self help:text(state,@"folioMessage")];
}
- (void)folioAction:(NSString *)key control:(NSControl *)sender {
    NSDictionary *pack=[self selectedFolio];
    NSString *k=[key pathExtension];
    if ([key hasPrefix:@"folio.field."]) return;
    if ([k isEqual:@"undo"]) { [self send:key value:@""]; return; }
    if (folioEdit && !folioImport && [self studioCommand:key sender:sender]) return;
    if ([k isEqual:@"create"] || [k isEqual:@"start"]) {
        [self editFolio:pack source:nil];
        if (!number(pack,@"builtin")) [folioEdit setObject:text(pack,@"id") forKey:@"source"];
        [folioEdit removeObjectForKey:@"id"];
        for (NSString *fieldName in words(@"name|author|description")) [folioEdit setObject:@"" forKey:fieldName];
        if ([k isEqual:@"start"]) { [self studioCommand:@"folio.describe" sender:nil]; [form scrollPoint:NSZeroPoint]; return; }
        [self render]; [form scrollPoint:NSZeroPoint]; [self focusControl:field(controls,@"folio.field.name")];
        return;
    }
    if ([key hasPrefix:@"folio.more."] || [key hasPrefix:@"folio.tile."]) {
        [folioChoice autorelease]; folioChoice=[k copy];
        pack=[self selectedFolio];
        if ([sender isKindOfClass:[FolioActions class]]) {
            NSInteger index=[(FolioActions *)sender indexOfSelectedItem];
            if (index<0) return;
            k=[words(@"edit|share|duplicate|edit|delete") objectAtIndex:index];
            key=[@"folio." stringByAppendingString:k];
            [(FolioActions *)sender selectItemAtIndex:-1];
        } else k=@"apply";
    }
    if ([k isEqual:@"apply"]) {
        NSView *sample=((FolioTile *)sender)->cover;
        NSRect rect=[sample convertRect:[sample bounds] toView:nil];
        CGFloat h=NSHeight([[[self window] contentView] bounds]);
        [self send:@"folio.apply" value:[NSDictionary dictionaryWithObjectsAndKeys:text(pack,@"id"),@"id",
            [NSNumber numberWithInt:round(NSMidX(rect))],@"x",[NSNumber numberWithInt:round(h-NSMidY(rect))],@"y",nil]];
        return;
    }
    if ([k isEqual:@"reveal"]) {
        [self send:key value:[[self folioReveals] objectAtIndex:[(NSPopUpButton *)sender indexOfSelectedItem]]]; return;
    }
    if ([k isEqual:@"delete"]) { [self send:key value:text(pack,@"id")]; return; }
    if ([key hasPrefix:@"folio.well."]) {
        [accentPanel close];
        folioPicker=[k copy];
        [self chooseAccent];
        return;
    }
    if ([k isEqual:@"install"]) { [self send:key value:folioImport]; return; }
    if ([k isEqual:@"save"] || [k isEqual:@"try"]) {
        NSMutableDictionary *copy=[[pack mutableCopy] autorelease];
        [copy removeObjectForKey:@"builtin"];
        if ([self folioTryIsActive] && ![[text(copy,@"name") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length])
            [copy setObject:@"Untitled Folio" forKey:@"name"];
        for (NSString *side in words(@"light|dark")) {
            NSMutableDictionary *variant=[[field(pack,side) mutableCopy] autorelease];
            [variant removeObjectForKey:@"preview"];
            [copy setObject:variant forKey:side];
        }
        [self send:key value:copy]; return;
    }
    if ([k isEqual:@"share"]) {
        folioSharing=YES; folioPermission=NO;
        [self render]; [self focusControl:field(controls,@"folio.permission")]; return;
    }
    if ([k isEqual:@"permission"]) {
        folioPermission=[(NSSwitch *)sender state]!=0;
        [self render]; return;
    }
    if ([k isEqual:@"export"]) {
        NSMutableDictionary *request=[NSMutableDictionary dictionaryWithObject:text(pack,@"id") forKey:@"id"];
        if (folioPermission) {
            NSOpenPanel *picker=[NSOpenPanel openPanel];
            [picker setTitle:@"Choose Font Files"];
            [picker setCanChooseFiles:YES]; [picker setCanChooseDirectories:NO];
            [picker setAllowsMultipleSelection:YES]; [picker setNameFieldStringValue:@""];
            if ([picker runModalForDirectory:NSHomeDirectory() file:nil types:words(@"ttf|otf")
                     relativeToWindow:[self window]]!=NSOKButton) return;
            [request setObject:[NSArray arrayWithArray:[picker filenames]] forKey:@"fonts"];
            [picker setTitle:@"Choose Font Licenses and Copyright Notices"];
            [picker setAllowsMultipleSelection:NO]; [picker setNameFieldStringValue:@""];
            if ([picker runModalForDirectory:NSHomeDirectory() file:nil types:nil
                     relativeToWindow:[self window]]!=NSOKButton) return;
            [request setObject:[[picker filenames] firstObject] forKey:@"license"];
            [request setObject:[NSNumber numberWithBool:YES] forKey:@"confirmed"];
        }
        NSSavePanel *panel=[NSSavePanel savePanel];
        [panel setTitle:@"Share Folio"]; [panel setRequiredFileType:@"lumenfolio"];
        NSString *name=[text(pack,@"name") stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        if ([panel runModalForDirectory:NSHomeDirectory() file:[name stringByAppendingPathExtension:@"lumenfolio"]
                relativeToWindow:[self window]]==NSOKButton) {
            [request setObject:[panel filename] forKey:@"path"];
            [self send:@"folio.share" value:request];
            folioSharing=folioPermission=NO;
            [self render];
        }
        return;
    }
    if ([words(@"preview|picture|art") containsObject:k]) {
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        BOOL archive=[k isEqual:@"preview"];
        [panel setTitle:archive ? @"Preview Folio" : [k isEqual:@"picture"] ? @"Choose One Picture or a Light and Dark Pair" : @"Choose Picture"];
        [panel setAllowsMultipleSelection:[k isEqual:@"picture"]]; [panel setCanChooseDirectories:NO]; [panel setCanChooseFiles:YES];
        [panel setNameFieldStringValue:@""];
        NSArray *types=archive ? words(@"lumenfolio") : words(@"png|jpg|jpeg|webp");
        if ([panel runModalForDirectory:NSHomeDirectory() file:nil types:types relativeToWindow:[self window]]!=NSOKButton) return;
        NSString *path=[[panel filenames] firstObject];
        if ([k isEqual:@"picture"]) { [self send:key value:[panel filenames]]; return; }
        if (![k isEqual:@"art"]) { [self send:key value:path]; return; }
        [self folioUpdate:@"wallpaper" value:path];
    } else if ([k isEqual:@"edit"] || [k isEqual:@"duplicate"]) {
        [self editFolio:pack source:nil];
        if (number(pack,@"builtin") || [k isEqual:@"duplicate"]) {
            if (!number(pack,@"builtin")) [folioEdit setObject:text(pack,@"id") forKey:@"source"];
            [folioEdit removeObjectForKey:@"id"];
            [folioEdit setObject:[text(pack,@"name") stringByAppendingString:@" Copy"] forKey:@"name"];
        }
    } else if ([k isEqual:@"section"]) {
        [accentPanel close];
        folioPage=folioMenu ? [(NSPopUpButton *)sender indexOfSelectedItem] : [folioTabs selectedIndex];
    } else if ([k isEqual:@"reset"]) {
        [self folioUpdate:@"x" value:[NSNumber numberWithDouble:.5]];
        [self folioUpdate:@"y" value:[NSNumber numberWithDouble:.5]];
        [self folioUpdate:@"zoom" value:[NSNumber numberWithDouble:1]];
    } else if ([k isEqual:@"cancel"]) [self editFolio:nil source:nil];
    else if ([k isEqual:@"variant"]) { [accentPanel close]; folioDark=[(NSPopUpButton *)sender indexOfSelectedItem]==1; }
    else if ([k isEqual:@"wallpaper"])
        [self folioUpdate:k value:[[self folioWallpapers] objectAtIndex:[(NSPopUpButton *)sender indexOfSelectedItem]]];
    else if ([k isEqual:@"treatment"]) {
        NSString *finish=[[(NSPopUpButton *)sender titleOfSelectedItem] lowercaseString];
        [self folioUpdate:k value:finish];
        [self folioUpdate:@"tinted" value:[NSNumber numberWithBool:[finish isEqual:@"tinted"]]];
    }
    else if ([sender isKindOfClass:[NSPopUpButton class]]) [self folioUpdate:k value:[(NSPopUpButton *)sender titleOfSelectedItem]];
    else if ([sender isKindOfClass:[NSSlider class]]) {
        NSTextField *exact=field(controls,[@"exact." stringByAppendingString:key]);
        if (![exact currentEditor]) [exact setIntValue:[sender intValue]];
        [self folioUpdate:k value:[NSNumber numberWithDouble:[sender intValue]/100.0]]; return;
    }
    [self render];
    if ([k isEqual:@"edit"] || [k isEqual:@"duplicate"]) {
        [form scrollPoint:NSZeroPoint];
        [self focusControl:field(controls,@"folio.field.name")];
    }
    if ([k isEqual:@"cancel"]) [self focusControl:field(controls,[@"folio.tile." stringByAppendingString:text([self selectedFolio],@"id")])];
}

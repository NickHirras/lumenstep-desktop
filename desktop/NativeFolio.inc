// SPDX-License-Identifier: GPL-2.0-or-later
// A selection is a preview. Only Apply changes the running desktop.
- (NSDictionary *)selectedFolio {
    if (folioEdit) return folioEdit;
    NSArray *packs=field(state,@"folios");
    NSString *wanted=folioChoice ?: text(state,@"folioActive");
    for (NSDictionary *pack in packs) if ([text(pack,@"id") isEqual:wanted]) return pack;
    return [packs firstObject];
}
- (void)editFolio:(NSDictionary *)pack source:(NSString *)path {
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
        FolioSample *sample=field(controls,[@"folio.sample." stringByAppendingString:side]);
        [sample show:target label:folioDark ? @"Dark" : @"Light" scale:scale rtl:rtl];
    }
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
- (void)folioEditor {
    [self folioField:@"Name" key:@"name" data:folioEdit];
    [self folioField:@"Creator" key:@"author" data:folioEdit];
    [self folioField:@"Description" key:@"description" data:folioEdit];
    [self choice:@"Editing" key:@"folio.variant" items:words(@"Light|Dark") index:folioDark];
    NSDictionary *v=field(folioEdit,folioDark ? @"dark" : @"light");
    NSArray *walls=[self folioWallpapers];
    NSMutableArray *names=[NSMutableArray array];
    for (NSString *wall in walls) [names addObject:wallpaperDisplayTitle(wall)];
    [self choice:@"Wallpaper" key:@"folio.wallpaper" items:names index:[walls indexOfObject:text(v,@"wallpaper")]];
    [self buttons:[NSArray arrayWithObject:[self button:@"Choose Picture…" key:@"folio.art"]]];
    [self help:@"Use hex colors such as #9C4059. Keep at least 4.5:1 contrast between text and surface, with darker text in Light and brighter text in Dark."];
    [self folioField:@"Accent" key:@"accent" data:v];
    [self folioField:@"Surface" key:@"surface" data:v];
    [self folioField:@"Text" key:@"ink" data:v];
    [self check:@"Tint window surfaces" key:@"folio.tinted" on:number(v,@"tinted")];
    int i=0;
    for (NSString *k in words(@"font|heading|mono")) {
        NSArray *choices=[k isEqual:@"mono"] ? field(state,@"terminalFonts") : field(state,@"fonts");
        NSMutableArray *fonts=[NSMutableArray arrayWithArray:choices ?: [NSArray array]];
        NSString *family=text(v,k);
        if (![fonts containsObject:family]) [fonts insertObject:family atIndex:0];
        [self choice:[words(@"Interface|Headings|Monospace") objectAtIndex:i++] key:[@"folio." stringByAppendingString:k]
            items:fonts index:[fonts indexOfObject:family]];
    }
    for (NSString *axis in words(@"x|y")) {
        LiveSlider *s=[self control:[LiveSlider class] key:[@"folio." stringByAppendingString:axis]];
        [s setMinValue:0]; [s setMaxValue:100]; [s showLevel:round([field(v,axis) doubleValue]*100)];
        NSString *title=[axis isEqual:@"x"] ? @"Reveal from left (%)" : @"Reveal from top (%)";
        [s setToolTip:title]; [form addRow:title controls:[NSArray arrayWithObject:s]];
    }
    [self buttons:[NSArray arrayWithObjects:[self button:@"Cancel" key:@"folio.cancel"],
        [self button:@"Save Folio" key:@"folio.save"],nil]];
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
    if (folioRevision!=number(state,@"folioRevision")) {
        folioRevision=number(state,@"folioRevision");
        if ([field(state,@"folioDraft") count] && ![text(state,@"folioMessage") length]) [self editFolio:field(state,@"folioDraft") source:text(state,@"folioImport")];
        else if ([text(state,@"folioSelected") length]) {
            [self editFolio:nil source:nil];
            [folioChoice autorelease]; folioChoice=[text(state,@"folioSelected") copy];
        }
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
    [self heading:folioImport ? @"Install Folio" : folioEdit ? @"Customize Folio" : @"Folio"];
    if (!folioEdit) {
        NSString *active=@"";
        for (NSDictionary *p in packs) if ([text(p,@"id") isEqual:text(state,@"folioActive")]) active=text(p,@"name");
        [self choice:@"Preview" detail:[active length] ? [@"In use: " stringByAppendingString:active] : nil
            key:@"folio.choose" items:[packs valueForKey:@"name"] index:[packs indexOfObject:pack]];
    } else if (folioImport) [self row:@"Name" detail:text(pack,@"name")];
    NSMutableArray *samples=[NSMutableArray array];
    for (NSString *side in words(@"light|dark")) {
        NSString *key=[@"folio.sample." stringByAppendingString:side];
        FolioSample *sample=field(controls,key) ?: [[[FolioSample alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:sample forKey:key];
        [sample show:field(pack,side) label:[side capitalizedString] scale:scale rtl:rtl];
        [samples addObject:sample];
    }
    LMPreferenceRow *r=[self tiles:samples height:LMSizeMessageRow*2+ceil(LMTypeHeadingSize*scale)];
    r->minimum=LMLayoutNavigationMin;
    if (folioImport || !folioEdit) {
        [self help:text(pack,@"description")];
        if (folioImport) {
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
            [self buttons:[NSArray arrayWithObjects:[self button:@"Apply" key:@"folio.apply"],
                [self button:@"Customize…" key:@"folio.edit"],[self button:@"Share…" key:@"folio.share"],
                [self button:@"Install…" key:@"folio.preview"],[self button:@"From Picture…" key:@"folio.picture"],nil]];
        }
    } else [self folioEditor];
    [self help:text(state,@"folioMessage")];
}
- (void)folioAction:(NSString *)key control:(NSControl *)sender {
    NSDictionary *pack=[self selectedFolio];
    NSString *k=[key pathExtension];
    if ([key hasPrefix:@"folio.field."]) return;
    if ([k isEqual:@"apply"]) { [self send:key value:text(pack,@"id")]; return; }
    if ([k isEqual:@"install"]) { [self send:key value:folioImport]; return; }
    if ([k isEqual:@"save"]) {
        NSMutableDictionary *copy=[[pack mutableCopy] autorelease];
        [copy removeObjectForKey:@"id"];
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
        [panel setTitle:archive ? @"Preview Folio" : @"Choose Picture"];
        [panel setAllowsMultipleSelection:NO]; [panel setCanChooseDirectories:NO]; [panel setCanChooseFiles:YES];
        [panel setNameFieldStringValue:@""];
        NSArray *types=archive ? words(@"lumenfolio") : words(@"png|jpg|jpeg|webp");
        if ([panel runModalForDirectory:NSHomeDirectory() file:nil types:types relativeToWindow:[self window]]!=NSOKButton) return;
        NSString *path=[[panel filenames] firstObject];
        if (![k isEqual:@"art"]) { [self send:key value:path]; return; }
        [self folioUpdate:@"wallpaper" value:path];
    } else if ([k isEqual:@"choose"]) {
        NSDictionary *p=[field(state,@"folios") objectAtIndex:[(NSPopUpButton *)sender indexOfSelectedItem]];
        [folioChoice autorelease]; folioChoice=[text(p,@"id") copy];
    } else if ([k isEqual:@"edit"]) {
        [self editFolio:pack source:nil];
        [folioEdit setObject:[text(pack,@"name") stringByAppendingString:@" Copy"] forKey:@"name"];
    } else if ([k isEqual:@"cancel"]) [self editFolio:nil source:nil];
    else if ([k isEqual:@"variant"]) folioDark=[(NSPopUpButton *)sender indexOfSelectedItem]==1;
    else if ([k isEqual:@"wallpaper"])
        [self folioUpdate:k value:[[self folioWallpapers] objectAtIndex:[(NSPopUpButton *)sender indexOfSelectedItem]]];
    else if ([k isEqual:@"tinted"]) [self folioUpdate:k value:[NSNumber numberWithBool:[(NSSwitch *)sender state]]];
    else if ([sender isKindOfClass:[NSPopUpButton class]]) [self folioUpdate:k value:[(NSPopUpButton *)sender titleOfSelectedItem]];
    else if ([sender isKindOfClass:[NSSlider class]]) {
        [self folioUpdate:k value:[NSNumber numberWithDouble:[sender intValue]/100.0]]; return;
    }
    [self render];
    if ([k isEqual:@"edit"]) [self focusControl:field(controls,@"folio.field.name")];
    if ([k isEqual:@"cancel"]) [self focusControl:field(controls,@"folio.choose")];
}

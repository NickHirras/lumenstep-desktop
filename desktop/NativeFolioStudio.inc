// SPDX-License-Identifier: GPL-2.0-or-later
// Versions keep paths, never decoded wallpapers. The shell owns the temporary files.
- (NSMutableDictionary *)studioCopy:(NSDictionary *)pack {
    NSMutableDictionary *copy=[[pack mutableCopy] autorelease];
    for (NSString *side in words(@"light|dark"))
        [copy setObject:[[field(pack,side) mutableCopy] autorelease] forKey:side];
    return copy;
}
- (void)studioRecord:(NSString *)key {
    if (!folioEdit || folioImport) return;
    if (!versions) versions=[NSMutableArray new];
    if ([versions count] && [[versions objectAtIndex:versionIndex] isEqual:folioEdit]) return;
    NSDictionary *copy=[self studioCopy:folioEdit];
    if (key && [key isEqual:lastEdit] && versionIndex>0 && versionIndex+1==[versions count])
        [versions replaceObjectAtIndex:versionIndex withObject:copy];
    else {
        [versions addObject:copy];
        versionIndex=[versions count]-1;
    }
    [lastEdit release]; lastEdit=[key copy];
}
- (void)studioRestore:(NSDictionary *)pack {
    [accentPanel close];
    [[self window] makeFirstResponder:nil];
    [lastEdit release]; lastEdit=nil;
    [folioEdit autorelease]; folioEdit=[[self studioCopy:pack] retain];
}
- (void)studioCards:(NSArray *)cards history:(BOOL)history {
    NSMutableArray *row=[NSMutableArray array];
    NSInteger n=[cards count];
    for (NSInteger i=0;i<n;i++) {
        NSDictionary *pack=[cards objectAtIndex:i];
        NSString *title=history ? [NSString stringWithFormat:@"Version %ld",(long)i+1] :
            (studioMode==2 ? [words(@"Faithful|Soft|Expressive|Contrast") objectAtIndex:i] : text(pack,@"name"));
        NSString *key=[NSString stringWithFormat:@"folio.%@.%ld",history ? @"version" : @"idea",(long)i];
        FolioVersion *card=[self control:[FolioVersion class] key:key];
        [card show:pack label:title selected:[pack isEqual:folioEdit] scale:scale rtl:rtl];
        [row addObject:card];
        if ([row count]==(studioMode==2 ? 4 : 3) || i==n-1) {
            [self tiles:row height:LMSizeMessageRow+ceil(LMSizeControl*scale)]->minimum=LMSizeControl*3;
            row=[NSMutableArray array];
        }
    }
}
- (void)studioTools {
    if (![versions count]) [self studioRecord:nil];
    NSString *busy=text(state,@"studioBusy");
    if ([busy length]) {
        [self row:@"Studio" detail:busy];
        [self buttons:[NSArray arrayWithObject:[self button:@"Stop" key:@"folio.stop"]]];
        return;
    }
    if (studioMode==3) {
        [self studioCards:versions history:YES];
        NSButton *backward=[self button:@"Undo" key:@"folio.earlier"];
        NSButton *forward=[self button:@"Redo" key:@"folio.later"];
        [backward setEnabled:versionIndex>0]; [forward setEnabled:versionIndex+1<[versions count]];
        [self buttons:[NSArray arrayWithObjects:backward,forward,[self button:@"Done" key:@"folio.manual"],nil]];
        return;
    }
    if (studioMode) {
        [self help:text(state,@"studioError")];
        [self studioCards:studioIdeas history:NO];
        if (studioMode==1) {
            LMLabeledField *prompt=(id)[self input:studioPrompt ?: @"" key:@"folio.prompt"];
            [[prompt cell] setPlaceholderString:@"Autumn in Kyoto, lanterns at dusk"];
            LMPreferenceRow *line=[form addRow:@"Describe it" controls:[NSArray arrayWithObject:prompt]];
            [prompt setFieldLabel:line->label];
            NSArray *models=field(state,@"studioModels");
            if (studioModel>=[models count]) studioModel=0;
            if ([models count]) {
                [self choice:@"Design with" key:@"folio.model" items:[models valueForKey:@"name"] index:studioModel];
                NSDictionary *model=[models objectAtIndex:studioModel];
                if ([text(model,@"id") isEqual:@"offline"])
                    [self help:@"Offline design uses color and landscape keywords. Choose a connected model for more detailed instructions."];
                if (![studioLocks containsObject:@"wallpaper"])
                    [self check:number(model,@"images") ? @"Generate wallpapers" : @"Draw matching wallpapers locally"
                        key:@"folio.images" on:studioImages];
                if (number(model,@"cloud"))
                    [self check:@"Allow this request" detail:@"The service may receive your description and design choices. Your pictures stay here."
                        key:@"folio.consent" on:studioConsent];
                NSButton *go=[self button:[studioIdeas count] ? @"Refine" : @"Imagine" key:@"folio.imagine"];
                [go setEnabled:!number(model,@"cloud") || studioConsent];
                [self buttons:[NSArray arrayWithObjects:go,[self button:studioKeeping ? @"Hide locks" : @"Keep…" key:@"folio.keep"],
                    [self button:@"Done" key:@"folio.manual"],nil]];
                if (studioKeeping) {
                    for (NSString *key in words(@"wallpaper|colors|fonts|light|dark"))
                        [self check:[@"Keep " stringByAppendingString:key] key:[@"folio.lock." stringByAppendingString:key]
                            on:[studioLocks containsObject:key]];
                }
            } else [self buttons:[NSArray arrayWithObjects:[self button:@"Check Models" key:@"folio.describe"],
                        [self button:@"Done" key:@"folio.manual"],nil]];
        } else [self buttons:[NSArray arrayWithObjects:[self button:@"Refresh Palettes" key:@"folio.palettes"],
                  [self button:@"Done" key:@"folio.manual"],nil]];
        return;
    }
    [self buttons:[NSArray arrayWithObjects:[self button:@"Imagine…" key:@"folio.describe"],
        [self button:@"Palettes" key:@"folio.palettes"],[self button:@"Versions" key:@"folio.history"],
        [self button:@"Try on Desktop" key:@"folio.try"],nil]];
}
- (BOOL)studioCommand:(NSString *)key sender:(NSControl *)sender {
    NSString *k=[key pathExtension];
    if ([k isEqual:@"prompt"]) return YES;
    if ([k isEqual:@"swap"]) {
        NSDictionary *before=[self studioCopy:folioEdit];
        for (NSString *side in words(@"light|dark")) {
            NSDictionary *other=field(before,[side isEqual:@"light"] ? @"dark" : @"light");
            for (NSString *name in words(@"wallpaper|preview|x|y|zoom"))
                [field(folioEdit,side) setValue:field(other,name) forKey:name];
        }
        [self studioRecord:nil]; [self render]; return YES;
    }
    if ([k isEqual:@"describe"] || [k isEqual:@"palettes"]) {
        [accentPanel close];
        [self studioRecord:nil];
        studioMode=[k isEqual:@"describe"] ? 1 : 2;
        [studioIdeas release]; studioIdeas=nil;
        studioUsed=YES;
        if (studioMode==1) { studioModel=0; studioConsent=NO; [self send:@"folio.models" value:@""]; }
        else [self send:key value:folioEdit];
    } else if ([k isEqual:@"manual"]) studioMode=0;
    else if ([k isEqual:@"history"]) { [self studioRecord:nil]; studioMode=3; }
    else if ([k isEqual:@"keep"]) studioKeeping=!studioKeeping;
    else if ([key hasPrefix:@"folio.lock."]) {
        if (!studioLocks) studioLocks=[NSMutableSet new];
        if ([(NSSwitch *)sender state]) [studioLocks addObject:k]; else [studioLocks removeObject:k];
    } else if ([k isEqual:@"images"]) studioImages=[(NSSwitch *)sender state];
    else if ([k isEqual:@"consent"]) studioConsent=[(NSSwitch *)sender state];
    else if ([k isEqual:@"model"]) { studioModel=[(NSPopUpButton *)sender indexOfSelectedItem]; studioConsent=NO; }
    else if ([k isEqual:@"stop"]) { [self send:key value:@""]; return YES; }
    else if ([k isEqual:@"imagine"]) {
        if (![[studioPrompt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            [self focusControl:field(controls,@"folio.prompt")]; return YES;
        }
        NSDictionary *model=[field(state,@"studioModels") objectAtIndex:studioModel];
        NSMutableDictionary *base=[self studioCopy:folioEdit];
        if (![text(base,@"name") length]) [base setObject:@"Untitled" forKey:@"name"];
        [self send:key value:[NSDictionary dictionaryWithObjectsAndKeys:text(model,@"id"),@"model",studioPrompt,@"prompt",
            base,@"pack",[studioLocks allObjects] ?: [NSArray array],@"locks",[NSNumber numberWithBool:studioImages],@"images",
            [NSNumber numberWithBool:studioConsent],@"consent",nil]];
        studioConsent=NO;
        [form scrollPoint:NSZeroPoint]; return YES;
    } else if ([key hasPrefix:@"folio.idea."]) {
        NSMutableDictionary *choice=[self studioCopy:[studioIdeas objectAtIndex:[k integerValue]]];
        for (NSString *prop in words(@"id|source|fonts"))
            if (field(folioEdit,prop)) [choice setObject:field(folioEdit,prop) forKey:prop];
        [self studioRestore:choice]; [self studioRecord:nil];
    } else if ([key hasPrefix:@"folio.version."] || [k isEqual:@"earlier"] || [k isEqual:@"later"]) {
        NSInteger i=[key hasPrefix:@"folio.version."] ? [k integerValue] : versionIndex+([k isEqual:@"earlier"] ? -1 : 1);
        if (i<0 || i>=[versions count]) return YES;
        versionIndex=i;
        [self studioRestore:[versions objectAtIndex:i]];
    } else return NO;
    [self render];
    return YES;
}

// Accept local artwork only on the gallery. A drop never discards an open draft.
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (page!=4 || !visibleCount || folioEdit || folioSharing || browsing || [content isHidden]) return NSDragOperationNone;
    NSView *gridView=field(controls,@"folio.grid");
    if (!gridView || !NSPointInRect([gridView convertPoint:[sender draggingLocation] fromView:nil],[gridView bounds]))
        return NSDragOperationNone;
    return NSDragOperationCopy;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self draggingEntered:sender]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (![self draggingEntered:sender]) return NO;
    id paths=[[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![paths isKindOfClass:[NSArray class]] || ![paths count] || [paths count]>2) return NO;
    for (NSString *path in paths)
        if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath] ||
            ![words(@"png|jpg|jpeg|webp") containsObject:[[path pathExtension] lowercaseString]]) return NO;
    [self send:@"folio.picture" value:paths]; return YES;
}

// SPDX-License-Identifier: GPL-2.0-or-later
// Included by LNApp. Commands from the pen, the panel and the keyboard
// share the same immutable note revision and the same undo history.
- (void)finishPosition:(LMFormSheet *)sheet {
    if (![sheet confirmed]) return;
    NSRect box=[canvas selectionBounds];
    double values[4]={0,0,NSWidth(box),NSHeight(box)};
    NSUInteger i=0;
    for (NSString *key in [NSArray arrayWithObjects:@"posX",@"posY",@"posWidth",@"posHeight",nil])
        if ([sheet fieldForKey:key] && !LMParseNumber([sheet stringForKey:key],&values[i++])) return;
    [canvas positionSelection:NSMakeRect(values[0],values[1],values[2],values[3])];
}
- (void)positionArtwork {
    NSRect box=[canvas selectionBounds];
    if (NSIsEmptyRect(box)) return;
    NSArray *ids=[canvas selectedIDs];
    NSString *kind=[ids count]==1 ? LNKind(LNFind(contents([self note]),[ids firstObject])) : nil;
    BOOL fixed=[kind isEqual:@"text"] || [kind isEqual:@"check"];
    LMFormSheet *sheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:fixed ? @"Position" : @"Position and Size" explanation:@"Distances are in points from the top left of the canvas."
        confirm:@"Apply" target:self action:@selector(finishPosition:)];
    [sheet setValidator:self];
    NSString *labels[]={@"Left",@"Top",@"Width",@"Height"};
    NSString *keys[]={@"posX",@"posY",@"posWidth",@"posHeight"};
    CGFloat values[]={NSMinX(box),NSMinY(box),NSWidth(box),NSHeight(box)};
    for (NSUInteger i=0;i<(fixed ? 2 : 4);i++) [sheet addField:keys[i] label:labels[i] required:YES
        value:LMFormatNumber(values[i],2) help:nil remedy:i<2 ? @"Enter a position within 100,000 points." : @"Enter a size from 0.1 to 100,000 points."];
    [sheet focusFieldForKey:@"posX" selectingRange:NSMakeRange(0,[[sheet stringForKey:@"posX"] length])];
}
- (LMChoice *)layerChoice:(LMFormSheet *)sheet key:(NSString *)key label:(NSString *)label items:(NSArray *)items {
    LMChoice *choice=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    for (NSString *value in items) [choice addItemWithTitle:value];
    [sheet addControl:key label:label control:choice help:nil];
    return choice;
}
- (void)loadLayerValues:(LMChoice *)choice {
    NSString *key=[[choice selectedItem] representedObject];
    NSDictionary *row=LNFind(LNLayerList([self note]),key);
    [layerSheet setString:[row objectForKey:@"title"] forKey:@"layerTitle"];
    NSNumber *alpha=[row objectForKey:@"opacity"];
    [layerSheet setString:alpha ? LMFormatInteger(llround(100*[alpha doubleValue])) : @"100" forKey:@"opacity"];
    [(LMChoice *)[layerSheet controlForKey:@"visibility"] selectItemAtIndex:[[row objectForKey:@"hidden"] boolValue]];
    [(LMChoice *)[layerSheet controlForKey:@"lock"] selectItemAtIndex:[[row objectForKey:@"locked"] boolValue]];
    [(LMChoice *)[layerSheet controlForKey:@"order"] selectItemAtIndex:0];
}
- (void)finishLayer:(LMFormSheet *)sheet {
    layerSheet=nil;
    if (![sheet confirmed]) return;
    NSDictionary *note=[self note];
    NSMutableArray *layers=[NSMutableArray arrayWithArray:LNLayerList(note)];
    LMChoice *choice=(LMChoice *)[sheet controlForKey:@"layer"];
    NSString *key=[[choice selectedItem] representedObject];
    NSString *title=[[sheet stringForKey:@"layerTitle"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSDictionary *old=key ? LNFind(layers,key) : nil;
    if (key && !old) return;
    if (!key) key=LNID();
    for (NSDictionary *item in layers)
        if (item!=old && [[item objectForKey:@"title"] caseInsensitiveCompare:title]==NSOrderedSame) {
            [self message:@"Choose a different layer name."]; return;
        }
    NSMutableDictionary *row=[NSMutableDictionary dictionaryWithObjectsAndKeys:title,@"title",key,@"id",nil];
    NSInteger order=0;
    if (old) {
        double opacity;
        if (!LMParseNumber([sheet stringForKey:@"opacity"],&opacity)) return;
        [row setObject:[NSNumber numberWithDouble:opacity/100] forKey:@"opacity"];
        [row setObject:[NSNumber numberWithBool:[(LMChoice *)[sheet controlForKey:@"visibility"] indexOfSelectedItem]==1] forKey:@"hidden"];
        [row setObject:[NSNumber numberWithBool:[(LMChoice *)[sheet controlForKey:@"lock"] indexOfSelectedItem]==1] forKey:@"locked"];
        order=[(LMChoice *)[sheet controlForKey:@"order"] indexOfSelectedItem];
    }
    NSUInteger i=old ? [layers indexOfObjectIdenticalTo:old] : [layers count];
    if (old) [layers removeObjectAtIndex:i];
    if (order==1 && i<[layers count]) i++;
    if (order==2 && i) i--;
    [layers insertObject:[NSDictionary dictionaryWithDictionary:row] atIndex:i];
    NSArray *next=LNApplyLayers(library,note,[NSArray arrayWithArray:layers],key);
    if ([(LMChoice *)[sheet controlForKey:@"move"] indexOfSelectedItem]==1 && LNWritableLayer(row))
        next=LNMoveArtwork(next,LNFind(next,current),[canvas selectedIDs],key);
    [self edit:next select:current];
    if (!LNWritableLayer(LNLayerForID([self note],LNActiveLayer([self note]))))
        [self message:@"All layers are hidden or locked. Choose Layers to make one editable."];
}
- (void)showLayers:(BOOL)create {
    NSDictionary *note=[self note];
    NSArray *layers=LNLayerList(note);
    if (create && [layers count]>=32) { [self message:@"A note can have up to 32 layers."]; return; }
    layerSheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:create ? @"New Layer" : @"Layers"
        explanation:create ? @"Add a transparent layer above your drawing." :
        @"Choose a layer to work on. Hidden layers stay out of shared views and printed pages."
        confirm:create ? @"Create" : @"Apply" target:self action:@selector(finishLayer:)];
    [layerSheet setValidator:self];
    LMChoice *choice=nil;
    if (!create) {
        choice=[self layerChoice:layerSheet key:@"layer" label:@"Layer" items:nil];
        for (NSDictionary *layer in [layers reverseObjectEnumerator]) {
            [choice addItemWithTitle:[layer objectForKey:@"title"]];
            [[choice lastItem] setRepresentedObject:LNKey(layer)];
            if ([LNKey(layer) isEqual:LNActiveLayer(note)]) [choice selectItem:[choice lastItem]];
        }
        [choice setTarget:self]; [choice setAction:@selector(loadLayerValues:)];
    }
    NSString *name=create ? [NSString stringWithFormat:@"Layer %@",LMFormatInteger([layers count]+1)] : @"";
    [layerSheet addField:@"layerTitle" label:@"Name" required:YES value:name help:nil remedy:@"Use a unique name up to 64 characters."];
    if (!create) {
        [self layerChoice:layerSheet key:@"visibility" label:@"Visibility" items:[NSArray arrayWithObjects:@"Visible",@"Hidden",nil]];
        [self layerChoice:layerSheet key:@"lock" label:@"Editing" items:[NSArray arrayWithObjects:@"Editable",@"Locked",nil]];
        [layerSheet addField:@"opacity" label:@"Opacity (%)" required:YES value:@"100" help:nil remedy:@"Enter a value from 1 to 100."];
        [self layerChoice:layerSheet key:@"order" label:@"Stacking" items:[NSArray arrayWithObjects:@"Keep position",@"Move up",@"Move down",nil]];
        [self loadLayerValues:choice];
    }
    if ([[canvas selectedIDs] count]) [self layerChoice:layerSheet key:@"move" label:@"Selection"
        items:[NSArray arrayWithObjects:@"Leave in place",@"Move to this layer",nil]];
    if (create) [layerSheet focusFieldForKey:@"layerTitle" selectingRange:NSMakeRange(0,[name length])];
}
- (void)projectCommands:(NSMenu *)menu {
    [self add:menu title:@"Project Sources…" key:@"" action:@"project.status"];
    [self add:menu title:@"Link File or Folder…" key:@"" action:@"project.link"];
    [self add:menu title:@"Check Sources" key:@"" action:@"project.refresh"];
    [self add:menu title:@"Review Project with Assistant…" key:@"" action:@"project.review"];
    [self add:menu title:@"Mark Changes Reviewed…" key:@"" action:@"project.accept"];
    [self add:menu title:@"Unlink Source…" key:@"" action:@"project.remove"];
}
- (void)assetCommands:(NSMenu *)menu {
    [self add:menu title:@"Insert Symbol…" key:@"" action:@"insertSymbol"];
    [self add:menu title:@"Save Selection as Symbol…" key:@"" action:@"saveSymbol"];
    [self add:menu title:@"New Notebook from Template…" key:@"" action:@"newFromTemplate"];
    [self add:menu title:@"Save Page as Template…" key:@"" action:@"saveTemplate"];
}
- (void)precisionCommands:(NSMenu *)menu {
    [self add:menu title:@"Group" key:@"" action:@"group"];
    [self add:menu title:@"Ungroup" key:@"" action:@"ungroup"];
    [self add:menu title:@"Position and Size…" key:@"" action:@"positionArt"];
}
- (void)pickLayer:(NSMenuItem *)sender {
    if (proposal || connections || [LMReview activeIn:window] || [LNPresentation activeInView:host]) return;
    [canvas finishEditing];
    NSString *key=[sender representedObject];
    NSDictionary *note=[self note];
    NSDictionary *layer=LNLayerForID(note,key);
    if (!layer || !LNWritableLayer(layer)) return;
    [self edit:LNApplyLayers(library,note,LNLayerList(note),key) select:current];
    [window makeFirstResponder:canvas];
}
- (NSMenu *)studioMenu {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Notebook Tools"] autorelease];
    NSDictionary *note=[self note];
    NSArray *layers=[note objectForKey:@"layers"];
    if ([layers count]>1 && !proposal) {
        NSMenu *picker=LMSubmenu(menu,@"Draw on Layer");
        [picker setAutoenablesItems:NO];
        for (NSDictionary *layer in [layers reverseObjectEnumerator]) {
            NSString *name=[layer objectForKey:@"title"];
            if (!LNLayerOpacity(layer)) name=[name stringByAppendingString:@" · Hidden"];
            else if (!LNWritableLayer(layer)) name=[name stringByAppendingString:@" · Locked"];
            id item=[picker addItemWithTitle:name action:@selector(pickLayer:) keyEquivalent:@""];
            [item setTarget:self]; [item setRepresentedObject:LNKey(layer)];
            [item setEnabled:LNWritableLayer(layer)];
            [item setState:[LNKey(layer) isEqual:LNActiveLayer(note)] ? NSOnState : NSOffState];
        }
    }
    [self add:menu title:@"Layers…" key:@"" action:@"layers"];
    [self add:menu title:@"New Layer…" key:@"" action:@"newLayer"];
    if ([[canvas selectedIDs] count]) [self precisionCommands:menu];
    [self assetCommands:LMSubmenu(menu,@"Symbols and Templates")];
    [menu addItem:[NSMenuItem separatorItem]];
    [self projectCommands:LMSubmenu(menu,@"Project")];
    [self add:menu title:@"Present" key:@"" action:@"presentNote"];
    [self add:menu title:@"Name Version…" key:@"" action:@"nameVersion"];
    [self add:menu title:@"Version History…" key:@"" action:@"versionHistory"];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:menu title:@"Import Notebook…" key:@"" action:@"bundle.import"];
    [self sampleCommands:LMSubmenu(menu,@"Sample Notebooks")];
    [self add:menu title:@"Export Notebook…" key:@"" action:@"bundle.export"];
    return menu;
}

// SPDX-License-Identifier: GPL-2.0-or-later
// LNApp owns the sheet request. Retain the identity and revision shown to
// the user, never a list index that another edit could silently repurpose.
- (BOOL)assetDestinationShared {
    NSDictionary *note=[self note];
    NSDictionary *root=LNFind(library,[note objectForKey:@"source"]);
    return [[note objectForKey:@"shared"] boolValue] || [[root objectForKey:@"shared"] boolValue];
}

- (void)finishAsset:(LMFormSheet *)sheet {
    NSDictionary *request=[assetRequest autorelease]; assetRequest=nil;
    if (![sheet confirmed] || LNLocked()) return;
    NSString *action=[request objectForKey:@"action"], *name=[sheet stringForKey:@"assetName"];
    BOOL insert=[action isEqual:@"insertSymbol"], create=[action isEqual:@"newFromTemplate"];
    if (proposal || connections || ![current isEqual:keyOf(request)] ||
        ![[[self note] objectForKey:@"revision"] isEqual:[request objectForKey:@"revision"]] ||
        (insert && [self assetDestinationShared]!=[[request objectForKey:@"shared"] boolValue])) {
        [self message:@"The note changed. Check the page and try again."];
        return;
    }
    NSUInteger page=[[request objectForKey:@"page"] unsignedIntegerValue];
    if (!insert && !create) {
        BOOL symbol=[action isEqual:@"saveSymbol"];
        NSDictionary *asset=symbol ? LNSymbolNote([self note],[request objectForKey:@"selection"],name)
                                   : LNTemplateNote([self note],page,name);
        if (!asset) {
            [self message:symbol ? @"Select editable artwork instead of a live link." :
                @"Add editable artwork to this page first."];
            return;
        }
        [self edit:[library arrayByAddingObject:asset] select:current];
        if (!saveFailed) [self message:symbol ? @"Symbol added to Symbols." : @"Page added to Templates."];
        return;
    }
    LMChoice *choice=(LMChoice *)[sheet controlForKey:@"asset"];
    NSDictionary *chosen=[[choice selectedItem] representedObject];
    NSDictionary *asset=LNFind(library,keyOf(chosen));
    if (!asset || [asset objectForKey:@"trash"] ||
        ![[asset objectForKey:@"revision"] isEqual:[chosen objectForKey:@"revision"]]) {
        [self message:@"The saved artwork changed. Choose it again."];
        return;
    }
    if (insert) {
        NSRect area=[canvas visiblePaperRect];
        NSArray *items=LNSymbolPlacement(asset,[self note],area,page);
        if (![items count]) {
            [self message:@"Check that the symbol has editable artwork and the active layer is visible and unlocked."];
            return;
        }
        [self edit:LNEdit(library,current,[contents([self note]) arrayByAddingObjectsFromArray:items]) select:current];
        [workspace showDetail];
        [canvas setTool:@"select"]; [workspace setTool:@"select"];
        [canvas selectIDs:[items valueForKey:@"id"]];
    } else {
        NSDictionary *book=LNNotebookFromTemplate(asset,name);
        if (!book) { [self message:@"Open the template and add editable artwork to its first page."]; return; }
        [waypoints removeAllObjects]; [self updateReturn];
        [self edit:[[NSArray arrayWithObject:book] arrayByAddingObjectsFromArray:library] select:keyOf(book)];
        [workspace showInbox];
        [canvas setTool:@"pen"]; [workspace setTool:@"pen"]; [canvas goToPage:1];
    }
    [window makeFirstResponder:canvas];
}

- (BOOL)assetAction:(NSString *)action {
    BOOL symbol=[action isEqual:@"saveSymbol"], page=[action isEqual:@"saveTemplate"];
    BOOL insert=[action isEqual:@"insertSymbol"], create=[action isEqual:@"newFromTemplate"];
    if (!symbol && !page && !insert && !create) return NO;
    if (proposal || connections || [LMReview activeIn:window] || LNLocked()) return YES;
    if (symbol && ![[canvas selectedIDs] count]) { [self message:@"Select artwork to save as a symbol."]; return YES; }
    if (page && ![canvas pageCount]) { [self message:@"Choose notebook paper first."]; return YES; }
    if ((page || insert) && [canvas annotationsHidden]) { [self message:@"Choose Show Annotations first."]; return YES; }
    if (insert && !LNWritableLayer(LNLayerForID([self note],LNActiveLayer([self note])))) {
        [self message:@"Choose a visible, unlocked layer before inserting a symbol."];
        return YES;
    }
    NSArray *assets=nil;
    if (insert || create) {
        assets=LNAssetsOfKind(library,insert ? @"symbol" : @"template");
        if (![assets count]) {
            [self message:insert ? @"Select artwork and choose Save Selection as Symbol first." :
                @"Open a notebook and choose Save Page as Template first."];
            return YES;
        }
    }
    BOOL shared=insert && [self assetDestinationShared];
    NSString *title=symbol ? @"Save Selection as Symbol" : page ? @"Save Page as Template" :
        insert ? @"Insert Symbol" : @"New Notebook from Template";
    NSString *detail=symbol ? @"Save a private copy of the editable selection in Symbols. Live links stay here." :
        page ? @"Save a private copy of this page in Templates. Locked items and live links stay here." :
        create ? @"Create a private notebook in Inbox. Your template stays unchanged." :
        shared ? @"Insert an editable copy. Agents with access to this note or its original can read it." :
                 @"Insert an editable copy on the active layer. The saved symbol stays unchanged.";
    LMFormSheet *sheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:title explanation:detail confirm:insert ? @"Insert" : create ? @"Create" : @"Save"
        target:self action:@selector(finishAsset:)];
    if (!sheet) return YES;
    assetRequest=[[NSDictionary alloc] initWithObjectsAndKeys:action,@"action",current,@"id",
        [[self note] objectForKey:@"revision"],@"revision",[NSNumber numberWithBool:shared],@"shared",
        [NSNumber numberWithUnsignedInteger:[canvas currentPage]],@"page",[canvas selectedIDs],@"selection",nil];
    if (assets) {
        LMChoice *choice=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        NSString *label=insert ? @"Symbol" : @"Template";
        [choice setToolTip:label];
        for (NSDictionary *asset in assets) {
            NSString *name=[asset objectForKey:@"title"], *display=name;
            for (NSInteger i=2; [choice itemWithTitle:display]; ++i)
                display=[NSString stringWithFormat:@"%@ (%@)",name,LMFormatInteger(i)];
            [choice addItemWithTitle:display];
            [[choice lastItem] setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
                keyOf(asset),@"id",[asset objectForKey:@"revision"],@"revision",nil]];
        }
        [choice selectItemAtIndex:0];
        [sheet addControl:@"asset" label:label control:choice help:nil];
    }
    if (!insert) {
        [sheet setValidator:self];
        [sheet addField:@"assetName" label:create ? @"Notebook name" : symbol ? @"Symbol name" : @"Template name"
            required:YES value:create ? @"Untitled" : @"" help:nil
            remedy:[NSString stringWithFormat:@"Enter a name on one line, up to %@ characters.",LMFormatInteger(LNAssetNameLimit)]];
    }
    return YES;
}

// SPDX-License-Identifier: GPL-2.0-or-later
// LNApp keeps review state out of the library until acceptance.
- (NSArray *)reviewBase { return draftTitle ? [NSArray array] : contents([self note]); }

- (void)previewChanges:(NSArray *)changes {
    NSArray *copy=[changes copy];
    [proposal release]; proposal=copy;
    NSString *message;
    if (convertingInk) message=@"Ink conversion · Accept to add a copy. Your writing stays editable.";
    else if (draftTitle) message=draftInbox ? @"Assistant · Accept to create a private note in Inbox." :
        @"Assistant · Accept to create a private note.";
    else message=[NSString stringWithFormat:@"Assistant · %@ in “%@”",
        [changes count]==1 ? @"One change" : [LMFormatInteger([changes count]) stringByAppendingString:@" changes"],
        [[self note] objectForKey:@"title"]];
    [canvas reviewNewDraft:draftTitle!=nil];
    [workspace showDetail];
    [workspace showProposal:message draftTitle:draftTitle];
    NSArray *preview=LNReviewPreview([self reviewBase],proposal);
    if (!draftTitle && [[[self note] objectForKey:@"layers"] count]) {
        NSMutableArray *visible=[NSMutableArray array];
        for (NSDictionary *o in preview) if (LNArtworkOpacity([self note],o)>0) [visible addObject:o];
        preview=visible;
    }
    [canvas showProposedObjects:preview];
    [canvas showProposalBounds];
}
- (void)stageChanges:(NSArray *)changes {
    [canvas setAnnotationsHidden:NO];
    if ([canvas isWritingZoom]) [canvas toggleWritingZoom:nil];
    proposalRevision=[[[self note] objectForKey:@"revision"] copy];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSDictionary *o in [canvas sizedAdditions:changes]) {
        NSMutableDictionary *row=[[o mutableCopy] autorelease];
        if (!draftTitle && [[[self note] objectForKey:@"layers"] count] && !LNFind(contents([self note]),keyOf(o)))
            [row setObject:LNActiveLayer([self note]) forKey:@"layer"];
        [row setObject:convertingInk ? @"Ink conversion" : @"Assistant" forKey:@"attribution"];
        [rows addObject:row];
    }
    allChanges=[rows copy];
    [self previewChanges:allChanges];
}
- (void)chooseChanges {
    if (!proposal) return;
    NSSet *keys=[NSSet setWithArray:[proposal valueForKey:@"id"]];
    NSMutableArray *labels=[NSMutableArray array];
    NSMutableSet *included=[NSMutableSet set];
    for (NSDictionary *item in allChanges) {
        if ([keys containsObject:keyOf(item)]) [included addObject:[NSNumber numberWithUnsignedInteger:[labels count]]];
        NSDictionary *old=LNFind([self reviewBase],keyOf(item));
        NSString *label=[item objectForKey:@"text"];
        NSString *was=[old objectForKey:@"text"];
        if (![label length]) label=[LNKind(item) capitalizedString];
        NSString *anchor=[item objectForKey:@"anchor"];
        NSString *subject=anchor ? [LNFind([self reviewBase],anchor) objectForKey:@"text"] : nil;
        if ([subject length]) label=[NSString stringWithFormat:@"%@ · %@",subject,label];
        NSString *verb=old ? @"Update" : @"Add";
        if ([was length] && ![label isEqual:was]) label=[NSString stringWithFormat:@"%@ → %@",was,label];
        [labels addObject:[NSString stringWithFormat:@"%@ · %@",verb,label]];
    }
    [LNChangeReview presentIn:window title:@"Choose Changes" changes:labels included:included owner:self];
}
- (void)reviewIncludedChanges:(NSSet *)indexes {
    if (!indexes || !proposal) return;
    if (![indexes count]) { [self clearProposal]; return; }
    NSArray *subset=LNReviewSubset([self reviewBase],allChanges,indexes);
    if (![subset count]) {
        [self message:@"Include a connected shape with its arrow. The preview is unchanged."];
        return;
    }
    [self previewChanges:subset];
    if ([subset count]!=[indexes count]) [self message:@"Arrows to excluded shapes were left out."];
}
- (void)accept {
    if (!proposal || LNLocked()) return;
    if (![proposalRevision isEqual:[[self note] objectForKey:@"revision"]] ||
        (requiresGrant && ![[[self note] objectForKey:@"shared"] boolValue])) {
        [self clearProposal]; [self message:@"That version changed. Ask for a fresh proposal."]; return;
    }
    NSArray *ids=[proposal valueForKey:@"id"];
    NSArray *merged=LNReviewMerge([self reviewBase],proposal);
    BOOL inbox=draftInbox;
    NSArray *next=library;
    NSString *target=current;
    if (draftTitle) {
        NSDictionary *note=LNBlank(draftTitle,inbox ? [NSArray arrayWithObject:@"Inbox"] : [NSArray array]);
        next=[[NSArray arrayWithObject:note] arrayByAddingObjectsFromArray:library];
        target=keyOf(note);
    }
    [self clearProposal];
    [self edit:LNEdit(next,target,merged) select:target];
    if (inbox) [workspace showInbox];
    [canvas setTool:@"select"]; [workspace setTool:@"select"];
    [canvas selectIDs:ids];
    [canvas zoomToSelection:nil];
    [window makeFirstResponder:canvas];
}

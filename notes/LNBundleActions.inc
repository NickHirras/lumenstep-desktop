// SPDX-License-Identifier: GPL-2.0-or-later
// Inside LNApp. Read and validate exactly once. The sheet owns the new private
// snapshots until confirmation, never a path to reopen after the review.
static id readNotebook(NSString *path, id context, LMDiskAsk *ask) {
    NSData *data=LMLoadBytes(path,[NSNumber numberWithUnsignedInteger:LNBundleBytes],ask);
    if (!data || [ask isCancelled]) return nil;
    NSArray *copies=LNBundleCopies(data);
    if (!copies) [ask fail:EINVAL reason:@"Couldn’t read this notebook. Choose an intact .lumenbook file exported by Notes."];
    return copies;
}
- (void)acceptNotebook:(LMReview *)sheet {
    NSArray *copies=[bundleCopies autorelease]; bundleCopies=nil;
    if (![sheet confirmed] || ![copies count] || LNLocked()) return;
    [canvas finishEditing];
    [self edit:[copies arrayByAddingObjectsFromArray:library] select:keyOf([copies firstObject])];
    [workspace showInbox]; [workspace showDetail];
    [window makeFirstResponder:canvas];
}
- (void)reviewNotebook:(LMLoad *)load {
    if ([load isStopped] || LNLocked()) return;
    if (![load result]) { [self message:[load failureMessage]]; return; }
    if (proposal || connections || [LMReview activeIn:window]) {
        [self message:@"Finish the current review, then import the notebook again."]; return;
    }
    bundleCopies=[[load result] copy];
    NSString *folder=[[[bundleCopies firstObject] objectForKey:@"collections"] lastObject];
    NSString *location=[folder isEqual:@"Inbox"] ? @"Inbox" :
        [NSString stringWithFormat:@"Inbox and “%@”",folder];
    NSString *explanation=[NSString stringWithFormat:
        @"Add private copies to %@. Existing notes stay unchanged. Undo removes all the copies together.",location];
    LMReview *sheet=[LMReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:[bundleCopies count]==1 ? @"Import this note?" :
            [NSString stringWithFormat:@"Import %@ notes?",LMFormatInteger([bundleCopies count])]
        explanation:explanation confirm:@"Import" target:self action:@selector(acceptNotebook:)];
    [sheet setConstructive:YES];
    [sheet setDocument:[[bundleCopies valueForKey:@"title"] componentsJoinedByString:@"\n"]];
}
- (void)exportNotebook:(LMFormSheet *)sheet {
    if (![sheet confirmed] || LNLocked()) return;
    LMChoice *choice=(LMChoice *)[sheet controlForKey:@"scope"];
    NSDictionary *snapshot=[[choice selectedItem] representedObject];
    if (!snapshot) return;
    if ([[snapshot objectForKey:@"notes"] count]>LNBundleNotes) {
        [self message:[NSString stringWithFormat:@"Choose a collection with up to %@ notes.",LMFormatInteger(LNBundleNotes)]];
        return;
    }
    // The modal file panel pauses the outgoing sheet animation.
    [sheet removeFromSuperview];
    [window displayIfNeeded];
    LNExportNote(snapshot,LNBundleExtension,window,self);
}
static NSString *sampleDirectory(void) {
    NSString *bundled=[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"samples"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:bundled]) return bundled;
    return nil;
}
static NSString *sampleTitle(NSString *stem) {
    if ([stem isEqual:@"cedar-street-kitchen"]) return @"Cedar Street Kitchen Remodel";
    if ([stem isEqual:@"trailmap-app-studio"]) return @"TrailMap App Studio";
    return [[stem stringByReplacingOccurrencesOfString:@"-" withString:@" "] capitalizedString];
}
- (void)sampleCommands:(NSMenu *)menu {
    NSString *dir=sampleDirectory();
    if (!dir) return;
    NSArray *files=[[[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *file in files) {
        if (![[file pathExtension] isEqual:LNBundleExtension]) continue;
        NSString *stem=[file stringByDeletingPathExtension];
        [self add:menu title:sampleTitle(stem) key:@"" action:[@"bundle.sample." stringByAppendingString:stem]];
    }
}
- (void)bundleAction:(NSString *)action {
    if (LNLocked() || [[LMLoad loadsIn:window] count]) return;
    if ([action hasPrefix:@"bundle.sample."]) {
        NSString *dir=sampleDirectory();
        NSString *stem=[action substringFromIndex:[@"bundle.sample." length]];
        if (!dir || ![stem length] || [stem containsString:@"/"] || [stem containsString:@".."]) return;
        NSString *path=[dir stringByAppendingPathComponent:[stem stringByAppendingPathExtension:LNBundleExtension]];
        if ([[NSFileManager defaultManager] isReadableFileAtPath:path])
            [LMLoad open:path work:readNotebook context:nil in:window
                target:self action:@selector(reviewNotebook:)];
        return;
    }
    if ([action isEqual:@"bundle.import"]) {
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        [panel setTitle:@"Import Editable Notebook"]; [panel setPrompt:@"Review"];
        [panel setCanChooseFiles:YES]; [panel setCanChooseDirectories:NO]; [panel setAllowsMultipleSelection:NO];
        [panel setAllowedFileTypes:[NSArray arrayWithObject:LNBundleExtension]];
        if ([panel runModal]==NSOKButton && !LNLocked())
            [LMLoad open:[[panel filenames] firstObject] work:readNotebook context:nil in:window
                target:self action:@selector(reviewNotebook:)];
        return;
    }
    NSDictionary *note=[self note];
    LMChoice *scope=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [scope addItemWithTitle:[NSString stringWithFormat:@"This note · %@",[note objectForKey:@"title"]]];
    [[scope lastItem] setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [note objectForKey:@"title"],@"title",[NSArray arrayWithObject:note],@"notes",nil]];
    for (NSString *folder in [note objectForKey:@"collections"]) {
        NSMutableArray *members=[NSMutableArray arrayWithObject:note];
        for (NSDictionary *other in library)
            if (other!=note && ![other objectForKey:@"trash"] &&
                [[other objectForKey:@"collections"] containsObject:folder]) [members addObject:other];
        NSString *count=[members count]==1 ? [NSString stringWithFormat:@"%@ note",LMFormatInteger(1)] :
            [NSString stringWithFormat:@"%@ notes",LMFormatInteger([members count])];
        [scope addItemWithTitle:[NSString stringWithFormat:@"%@ · %@",count,folder]];
        [[scope lastItem] setRepresentedObject:[NSDictionary dictionaryWithObjectsAndKeys:
            folder,@"title",folder,@"collection",members,@"notes",nil]];
    }
    [scope selectItemAtIndex:0];
    BOOL grouped=[scope numberOfItems]>1;
    LMFormSheet *sheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:@"Export Editable Notebook"
        explanation:@"The file includes all layers, even hidden ones, page images and links within the notebook. Recordings, source paths, access settings and history stay here."
        confirm:@"Choose Location…" target:self action:@selector(exportNotebook:)];
    [sheet addControl:@"scope" label:@"Include" control:scope help:grouped ? @"Choose a note or an entire collection." : nil];
}

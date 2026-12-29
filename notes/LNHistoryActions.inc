// SPDX-License-Identifier: GPL-2.0-or-later
// Preview drawings in the same read-only canvas used for reading beside a note.
@interface LNVersionChoice : LMChoice
@end
@implementation LNVersionChoice
- (void)keyDown:(NSEvent *)event {
    // GNUstep delivers unmodified arrows straight to the first responder.
    if (![(LMFormSheet *)[self target] performKeyEquivalent:event]) [super keyDown:event];
}
@end

@interface LNHistorySheet : LMFormSheet <LMFormSheetValidator> {
    LNCanvas *drawing;
    LMChoice *choice;
    NSArray *versions;
    NSDictionary *sourceNote, *preview;
    NSNumber *loading;
    NSUInteger page;
}
- (void)showVersions:(NSArray *)rows of:(NSDictionary *)note page:(NSUInteger)number;
- (NSArray *)versions;
- (NSDictionary *)preview;
@end

@implementation LNHistorySheet
- (void)dealloc {
    [versions release]; [sourceNote release]; [preview release]; [loading release];
    [super dealloc];
}
- (NSArray *)versions { return versions; }
- (NSDictionary *)preview { return preview; }
- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key {
    NSString *name=[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [name length] && [name length]<=80 &&
        ![name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length;
}
- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y=[super measureBody:width];
    if (!drawing) return y;
    CGFloat height=MAX(3*LMSizeTouchTarget,MIN(width,NSHeight([self bounds])/3));
    [drawing setFrame:NSMakeRect(0,y+LMSpace3,width,height)];
    return y+LMSpace3+height;
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    if (!choice || [[self window] firstResponder]!=choice) return;
    // Keep the selector reachable at 200% text. Include the drawing in
    // the visible region wherever both fit.
    NSView *document=[body documentView];
    NSRect area=NSUnionRect([choice frame],[drawing frame]);
    if (!drawing || NSHeight(area)>NSHeight([document visibleRect])) area=[choice frame];
    [document scrollRectToVisible:area];
}
- (void)showDrawing:(NSDictionary *)note {
    NSDictionary *prior=preview;
    preview=note==sourceNote ? nil : [note retain];
    [prior release];
    [confirmButton setEnabled:preview!=nil];
    [drawing setHidden:!note];
    if (!note) {
        [self setHelp:@"Couldn’t read this version. Choose another version or reopen history." forKey:@"version"];
        return;
    }
    [drawing setLayers:[note objectForKey:@"layers"] active:[note objectForKey:@"activeLayer"]];
    [drawing showObjects:contents(note) paper:[note objectForKey:@"paper"]];
    [drawing setMinimumPages:[[note objectForKey:@"pages"] unsignedIntegerValue]];
    if ([drawing pageCount]) [drawing goToPage:page];
    else [drawing zoomToFit:nil];
    NSUInteger count=[contents(note) count];
    NSString *words=[NSString stringWithFormat:@"%@ · %@ %@",[note objectForKey:@"title"],
        LMFormatInteger(count),count==1 ? @"object" : @"objects"];
    if ([drawing pageCount]) words=[words stringByAppendingFormat:@" · Page %@ of %@",
        LMFormatInteger([drawing currentPage]),LMFormatInteger([drawing pageCount])];
    [self setHelp:words forKey:@"version"];
}
- (void)readDrawing:(NSNumber *)version {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSDictionary *note=nil;
    @try { note=LNHistoryRead(LNPath(),keyOf(sourceNote),version); }
    @catch (NSException *exception) { note=nil; }
    [self performSelectorOnMainThread:@selector(receivedDrawing:) withObject:note waitUntilDone:NO];
    [pool drain];
}
- (void)selectVersion:(id)sender {
    NSNumber *version=[[choice selectedItem] representedObject];
    if (!version) { [self showDrawing:sourceNote]; return; }
    [preview release]; preview=nil;
    [drawing setHidden:YES]; [confirmButton setEnabled:NO];
    [self setHelp:@"Opening version…" forKey:@"version"];
    // Keep only one read outstanding. Fast arrowing skips superseded work.
    if (loading) return;
    loading=[version retain];
    [NSThread detachNewThreadSelector:@selector(readDrawing:) toTarget:self withObject:version];
}
- (void)receivedDrawing:(NSDictionary *)note {
    NSNumber *version=[loading autorelease]; loading=nil;
    if (dismissed || ![self window] || LNLocked()) return;
    if ([version isEqual:[[choice selectedItem] representedObject]]) [self showDrawing:note];
    else [self selectVersion:nil];
}
- (void)showVersions:(NSArray *)rows of:(NSDictionary *)note page:(NSUInteger)number {
    sourceNote=[note retain]; versions=[rows copy]; page=MAX(1,number);
    choice=[[[LNVersionChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [choice setTarget:self]; [choice setAction:@selector(selectVersion:)];
    for (NSDictionary *row in rows) {
        NSString *label=[NSString stringWithFormat:@"%@ · %@",[row objectForKey:@"reason"],
            LMFormatDateTime([row objectForKey:@"date"],nil,LMDateYear|LMDateSeconds)];
        NSString *title=label;
        for (NSUInteger i=2; [choice itemWithTitle:title]; i++)
            title=[label stringByAppendingFormat:@" (%@)",LMFormatInteger(i)];
        [choice addItemWithTitle:title];
        [[choice lastItem] setRepresentedObject:keyOf(row)];
    }
    [choice addItemWithTitle:@"Current"];
    [choice selectItemAtIndex:0];
    [self addControl:@"version" label:@"Version" control:choice help:nil];
    drawing=[[[LNCanvas alloc] initWithFrame:NSZeroRect] autorelease];
    [drawing setReadOnly:YES]; [drawing setTool:@"hand"];
    [[body documentView] addSubview:drawing];
    [self offerAlternative:@"Clear History…"];
    [self selectVersion:nil];
}
- (void)submitSheet:(id)sender {
    if (!choice || (preview && [confirmButton isEnabled])) [super submitSheet:sender];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (choice && [[self window] firstResponder]==choice && [event type]==NSKeyDown) {
        NSString *key=[event charactersIgnoringModifiers];
        unichar c=[key length] ? [key characterAtIndex:0] : 0;
        if (c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey) {
            NSInteger index=[choice indexOfSelectedItem]+(c==NSUpArrowFunctionKey ? -1 : 1);
            if (index>=0 && index<[choice numberOfItems]) {
                [choice selectItemAtIndex:index];
                [self selectVersion:choice];
            }
            return YES;
        }
        if ((c==NSPageUpFunctionKey || c==NSPageDownFunctionKey) && [drawing pageCount] && ![drawing isHidden]) {
            page=MIN([drawing pageCount],MAX(1,(NSInteger)[drawing currentPage]+(c==NSPageUpFunctionKey ? -1 : 1)));
            [self showDrawing:preview ?: sourceNote];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation LNApp (History)
- (BOOL)historyMatches:(NSDictionary *)note {
    return !LNLocked() && !proposal && !connections && [current isEqual:keyOf(note)] &&
        [[[self note] objectForKey:@"revision"] isEqual:[note objectForKey:@"revision"]];
}
- (void)showHistoryJob:(id)sender {
    [window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}
- (void)historyWorker:(NSDictionary *)request {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSDictionary *note=[request objectForKey:@"note"];
    NSString *name=[request objectForKey:@"name"];
    NSArray *reviewed=[request objectForKey:@"reviewed"];
    NSMutableDictionary *answer=[[request mutableCopy] autorelease];
    @try {
        if ([writer flush] && !LNLocked()) {
            if (name || reviewed) {
                BOOL ok=name ? LNHistoryName(LNPath(),note,name) : LNHistoryClear(LNPath(),note,reviewed);
                if (ok) [answer setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
            } else {
                NSArray *rows=LNHistoryList(LNPath(),keyOf(note));
                if (rows) [answer setObject:rows forKey:@"rows"];
            }
        }
    } @catch (NSException *exception) { /* The owner reports failure without logging note contents. */ }
    [self performSelectorOnMainThread:@selector(historyFinished:) withObject:answer waitUntilDone:NO];
    [pool drain];
}
- (void)runHistory:(NSDictionary *)note name:(NSString *)name clear:(NSArray *)reviewed {
    historyBusy=YES;
    NSString *label=name ? @"Saving a version" : reviewed ? @"Clearing version history" : @"Opening version history";
    LMActivity *job=[LMActivity begin:label owner:self show:@selector(showHistoryJob:) stop:NULL];
    NSMutableDictionary *request=[NSMutableDictionary dictionaryWithObjectsAndKeys:note,@"note",job,@"job",nil];
    if (name) {
        // An untouched sheet has no durable row yet.
        [writer save:library];
        [request setObject:[[name copy] autorelease] forKey:@"name"];
    }
    if (reviewed) [request setObject:reviewed forKey:@"reviewed"];
    [NSThread detachNewThreadSelector:@selector(historyWorker:) toTarget:self withObject:request];
}
- (void)historyFinished:(NSDictionary *)result {
    historyBusy=NO;
    [[result objectForKey:@"job"] finish];
    NSDictionary *note=[result objectForKey:@"note"];
    if (LNLocked() || ![window isVisible]) return;
    if ([result objectForKey:@"name"] || [result objectForKey:@"reviewed"]) {
        BOOL naming=[result objectForKey:@"name"]!=nil;
        if ([result objectForKey:@"ok"]) {
            if (!saveFailed && [current isEqual:keyOf(note)])
                [self message:naming ? @"Version saved on this device." : @"Local version history cleared."];
        } else if (!saveFailed) [self message:naming ?
            @"Couldn’t save that version. Check free space and name the current version again." :
            @"Couldn’t clear history. Reopen Version History and check the list."];
        return;
    }
    if (![self historyMatches:note] || [LMReview activeIn:window]) return;
    NSArray *rows=[result objectForKey:@"rows"];
    if (![rows count]) {
        if (!saveFailed) [self message:rows ? @"No versions yet. Choose Name Version to keep the current note." :
            @"Couldn’t open version history. Check storage permissions and try again."];
        return;
    }
    historyRequest=[note retain];
    LNHistorySheet *sheet=[LNHistorySheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:@"Version History" explanation:@"Recover all pages from a local version as a new private note in Inbox."
        confirm:@"Recover Copy" target:self action:@selector(historyReviewed:)];
    [sheet showVersions:rows of:note page:[canvas currentPage]];
}
- (void)historyReviewed:(LNHistorySheet *)sheet {
    NSDictionary *note=[historyRequest autorelease]; historyRequest=nil;
    if (![sheet confirmed] && ![sheet choseAlternative]) return;
    if (![self historyMatches:note]) { [self message:@"The note changed. Reopen Version History."]; return; }
    if ([sheet choseAlternative]) {
        NSArray *rows=[sheet versions];
        historyRequest=[[NSDictionary alloc] initWithObjectsAndKeys:note,@"note",rows,@"rows",nil];
        NSString *message=[NSString stringWithFormat:@"Permanently delete all local versions of “%@” (%@). The current note stays. This can’t be undone.",
            [note objectForKey:@"title"],LMFormatInteger([rows count])];
        [LMReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0 title:@"Clear Version History?"
            explanation:message confirm:@"Clear History" target:self action:@selector(clearHistoryReviewed:)];
        return;
    }
    NSDictionary *copy=LNHistoryPrivateCopy([sheet preview]);
    if (!copy) return;
    [self edit:[[NSArray arrayWithObject:copy] arrayByAddingObjectsFromArray:library] select:keyOf(copy)];
    [workspace showInbox]; [workspace showDetail];
    if (![canvas pageCount]) [canvas revealContents];
    [window makeFirstResponder:canvas];
    [self message:@"Recovered a private copy in Inbox."];
}
- (void)clearHistoryReviewed:(LMReview *)sheet {
    NSDictionary *request=[historyRequest autorelease]; historyRequest=nil;
    if (![sheet confirmed]) return;
    NSDictionary *note=[request objectForKey:@"note"];
    if ([self historyMatches:note]) [self runHistory:note name:nil clear:[request objectForKey:@"rows"]];
    else [self message:@"The note changed. Reopen Version History."];
}
- (void)historyNamed:(LMFormSheet *)sheet {
    NSDictionary *note=[historyRequest autorelease]; historyRequest=nil;
    if (![sheet confirmed]) return;
    if ([self historyMatches:note]) [self runHistory:note name:[sheet stringForKey:@"name"] clear:nil];
    else [self message:@"The note changed. Name the current version again."];
}
- (BOOL)historyAction:(NSString *)action {
    BOOL naming=[action isEqual:@"nameVersion"];
    if (!naming && ![action isEqual:@"versionHistory"]) return NO;
    if (historyBusy || proposal || connections || LNLocked() || [LMReview activeIn:window]) return YES;
    if (naming) {
        historyRequest=[[self note] retain];
        LNHistorySheet *sheet=[LNHistorySheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
            title:@"Name Version" explanation:@"Keep this note on this device. Version History holds the latest 20 named and automatic versions."
            confirm:@"Save Version" target:self action:@selector(historyNamed:)];
        [sheet setValidator:sheet];
        [sheet addField:@"name" label:@"Version name" required:YES value:@"" help:nil
            remedy:@"Enter a name of up to 80 characters on one line."];
    } else [self runHistory:[self note] name:nil clear:nil];
    return YES;
}
@end

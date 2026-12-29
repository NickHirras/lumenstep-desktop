// SPDX-License-Identifier: GPL-2.0-or-later
// LNApp owns the document and its playback session. The reference pane
// only borrows a snapshot, and can request an excerpt in the writing pane.
- (void)closeReference:(id)sender {
    [reference close]; reference=nil;
    [workspace setReadingBeside:NO];
    [referenceID release]; referenceID=nil;
    [window makeFirstResponder:canvas];
}
- (void)openReference:(NSDictionary *)source {
    if (!source || [source objectForKey:@"trash"] || [current isEqual:keyOf(source)]) return;
    if (reference) [self closeReference:nil];
    referenceID=[keyOf(source) copy];
    [workspace setReadingBeside:YES];
    reference=[LNReferencePane showIn:host workspace:workspace source:source owner:self];
}
- (void)insertExcerpt:(NSDictionary *)card atWindowPoint:(NSPoint)point {
    if (!reference || [LMReview activeIn:window] || proposal || connections) return;
    if (!card) { [self message:@"Select part of the original page first."]; return; }
    [canvas finishEditing];
    [canvas setAnnotationsHidden:NO];
    NSMutableDictionary *placed=[NSMutableDictionary dictionaryWithDictionary:card];
    NSRect frame=LNFrame(card);
    BOOL drop=!NSEqualPoints(point,NSZeroPoint);
    if (drop) {
        NSPoint center=[canvas paperPoint:[canvas convertPoint:point fromView:nil]];
        frame.origin=LNOffset(center,-NSWidth(frame)/2,-NSHeight(frame)/2);
    }
    if ([canvas pageCount]) {
        NSRect page=LNPageContentRect([canvas currentPage]);
        if (!drop) {
            frame.origin=page.origin;
            for (NSDictionary *item in contents([self note]))
                if (NSIntersectsRect(LNFrame(item),page)) frame.origin.y=MAX(NSMinY(frame),NSMaxY(LNFrame(item))+LMSpace3);
            if (NSMaxY(frame)>NSMaxY(page)) frame.origin=LNPageContentRect([canvas pageCount]+1).origin;
        } else {
            frame.origin.x=MAX(NSMinX(page),MIN(frame.origin.x,NSMaxX(page)-NSWidth(frame)));
            frame.origin.y=MAX(NSMinY(page),MIN(frame.origin.y,NSMaxY(page)-NSHeight(frame)));
        }
    }
    LNSetFrame(placed,frame);
    [self edit:LNEdit(library,current,[contents([self note]) arrayByAddingObject:placed]) select:current];
    [canvas setTool:@"select"]; [workspace setTool:@"select"];
    [canvas selectIDs:[NSArray arrayWithObject:keyOf(placed)]];
    if (!drop) {
        if ([canvas pageCount]) [canvas goToPage:LNPageAtY(NSMidY(frame))];
        else [canvas revealContents];
    }
    [window makeFirstResponder:canvas];
}
- (void)placeReferenceIDs:(NSArray *)ids atWindowPoint:(NSPoint)p {
    [self insertExcerpt:LNReferenceCard(LNFind(library,referenceID),ids,[self note]) atWindowPoint:p];
}
- (void)placeReferenceCrop:(NSRect)rect atWindowPoint:(NSPoint)p {
    [self insertExcerpt:LNRegionCard(LNFind(library,referenceID),rect,[self note]) atWindowPoint:p];
}
- (void)addDocument:(NSDictionary *)document {
    NSDictionary *note=LNDocumentNote(document);
    if (!note || LNLocked()) return;
    [canvas finishEditing];
    BOOL stay=connections || proposal || [LMReview activeIn:window];
    [self edit:[[NSArray arrayWithObject:note] arrayByAddingObjectsFromArray:library]
        select:stay ? current : keyOf(note)];
    if (stay) { [self message:@"Imported into Inbox."]; return; }
    [workspace showInbox]; [workspace showDetail];
    [canvas setTool:@"pen"]; [workspace setTool:@"pen"]; [canvas goToPage:1];
    [window makeFirstResponder:canvas];
    if ([[document objectForKey:@"kind"] isEqual:@"slides"])
        [self message:@"Imported slide text. For slides with graphics, import a PDF."];
}
- (void)imported:(LMLoad *)load {
    if ([load isStopped]) return;
    if (![load result]) { [self message:[load failureMessage]]; return; }
    [self addDocument:[load result]];
}
- (void)importFile:(NSString *)path {
    if (![path isAbsolutePath] || LNLocked() || [[LMLoad loadsIn:window] count]) return;
    [LMLoad open:path work:LNImportDocument context:nil in:window target:self action:@selector(imported:)];
}
- (void)importDocument {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setTitle:@"Import Document"];
    [panel setPrompt:@"Import"];
    [panel setCanChooseFiles:YES]; [panel setCanChooseDirectories:NO]; [panel setAllowsMultipleSelection:NO];
    [panel setAllowedFileTypes:LNImportExtensions()];
    if ([panel runModal]==NSOKButton) [self importFile:[[panel filenames] firstObject]];
}
- (void)clipArticle:(LMFormSheet *)sheet {
    NSString *body=[articleText autorelease]; articleText=nil;
    if (![sheet confirmed]) return;
    NSDictionary *clip=LNArticle([sheet stringForKey:@"name"],body,[sheet stringForKey:@"url"]);
    if (!clip) { [self message:@"Check the web address and try a shorter selection."]; return; }
    [self addDocument:clip];
}
- (void)clipFromClipboard {
    NSString *text=[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType];
    if (![text length] || [text length]>250000) {
        [self message:@"Copy the article text in your browser first. Long articles may need a shorter selection."];
        return;
    }
    articleText=[text copy];
    LMFormSheet *sheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:@"Clip Article" explanation:@"Save the copied text with its web address. Notes won’t contact the website."
        confirm:@"Clip" target:self action:@selector(clipArticle:)];
    [sheet addField:@"url" label:@"Web address" required:YES value:@"" help:@"Paste the address from your browser."
        remedy:@"Enter an HTTP or HTTPS address."];
    [sheet addField:@"name" label:@"Title" required:NO value:@"" help:@"Leave blank to use the website name."
        remedy:@"Use a shorter title."];
}
- (void)showPenMenuAt:(NSPoint)point {
    if (!proposal && !connections && ![LMReview activeIn:window]) [workspace showPenMenuAt:point];
}
- (BOOL)notebookAction:(NSString *)action value:(NSString *)value {
    if ([action isEqual:@"measure"]) {
        NSArray *next=LNMeasureLine(library,current,[canvas selectedIDs]);
        if (next==library) [self message:@"Select one unlabelled straight line inside the picture."];
        else [self edit:next select:current];
    } else if ([action hasPrefix:@"audio."]) {
        NSString *uri=LNAudioURI([self note]);
        if (!uri) { [self message:@"Open a note captured from Recorder first."]; return YES; }
        if ([action isEqual:@"audio.play"]) [audio playURI:uri at:-1];
        else if ([action isEqual:@"audio.pause"]) [audio pause];
        else if ([action isEqual:@"audio.rewind"]) [audio skip:-10];
        else if ([action isEqual:@"audio.forward"]) [audio skip:10];
        else if ([action isEqual:@"audio.link"]) {
            double at=[audio positionForURI:uri];
            if (at<0) [self message:@"Play the recording to choose a moment."];
            else {
                [self edit:LNLinkAudio(library,current,[canvas selectedIDs],at) select:current];
                [self message:@"Selection linked to this moment in the recording."];
            }
        } else {
            double at=LNAudioMoment([self note],[canvas selectedIDs]);
            if (at>=0) [audio playURI:uri at:at];
            else [self message:@"Select ink written during playback or link a selection first."];
        }
    } else if ([action isEqual:@"penMenu"]) [self showPenMenuAt:LNCenter([canvas bounds])];
    else if ([action isEqual:@"favorite"]) [workspace saveFavorite:nil];
    else if ([action isEqual:@"leftHanded"]) [workspace toggleHandedness:nil];
    else if ([action isEqual:@"advanceLine"]) [canvas advanceWritingLine:nil];
    else if ([action isEqual:@"nib"]) {
        [canvas setNibAngle:[value doubleValue]]; [workspace refreshInk];
        [[NSUserDefaults standardUserDefaults] setDouble:[canvas nibAngle] forKey:@"NibAngle"];
    } else if ([action isEqual:@"ruler"] || [action isEqual:@"writingZoom"]) {
        if (![[NSArray arrayWithObjects:@"pen",@"fountain",@"fineliner",@"brush",@"pencil",@"highlighter",nil]
            containsObject:[canvas tool]]) [self workspaceAction:@"tool" value:@"pen"];
        if ([action isEqual:@"ruler"]) [canvas setRulerAngle:[value doubleValue]];
        else [canvas toggleWritingZoom:nil];
        [window makeFirstResponder:canvas];
    } else if ([action isEqual:@"newBook"]) {
        NSMutableDictionary *book=[NSMutableDictionary dictionaryWithDictionary:LNBlank(@"Untitled",[NSArray array])];
        [book setObject:@"notebook:ruled" forKey:@"paper"];
        [self edit:[[NSArray arrayWithObject:book] arrayByAddingObjectsFromArray:library] select:keyOf(book)];
        [workspace showDetail]; [canvas goToPage:1];
    } else if ([action isEqual:@"import"]) [self importDocument];
    else if ([action isEqual:@"annotateFile"]) {
        NSString *uri=[[[self note] objectForKey:@"capture"] objectForKey:@"uri"];
        if ([uri hasPrefix:@"file:"]) [self importFile:LNCaptureDestination(uri)];
    } else if ([action isEqual:@"clip"]) [self clipFromClipboard];
    else if ([action isEqual:@"reference"]) {
        if ([LNVisible(library) count]<2) [self message:@"Create another note or import a document to open beside this one."];
        else { choosingReference=YES; [self chooseDestination:NO]; }
    } else if ([action isEqual:@"closeReference"]) [self closeReference:nil];
    else if ([action isEqual:@"annotations"]) {
        [canvas setAnnotationsHidden:![canvas annotationsHidden]];
        if ([canvas annotationsHidden]) [self message:@"Original only. Choose Show Annotations to resume writing."];
    } else if ([action isEqual:@"bookmark"]) {
        NSUInteger page=[canvas currentPage];
        [self edit:LNToggleBookmark(library,current,page) select:current];
    } else if ([action isEqual:@"nextBookmark"]) {
        NSUInteger page=LNNextBookmark([self note],[canvas currentPage]);
        if (page) [canvas goToPage:page];
    } else if ([action isEqual:@"addPage"]) {
        NSUInteger page=[canvas pageCount]+1;
        [self edit:LNChange(library,current,@"pages",[NSNumber numberWithUnsignedInteger:page]) select:current];
        [canvas setAnnotationsHidden:NO]; [canvas goToPage:page];
    } else if ([action isEqual:@"goPage"]) [canvas goToPage:[value integerValue]];
    else if ([action isEqual:@"nextPage"]) [canvas goToPage:[canvas currentPage]+1];
    else if ([action isEqual:@"prevPage"]) [canvas goToPage:MAX(1,[canvas currentPage]-1)];
    else if ([action isEqual:@"fitPage"]) [canvas fitPage:nil];
    else return NO;
    return YES;
}

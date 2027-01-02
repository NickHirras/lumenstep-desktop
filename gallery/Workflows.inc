// SPDX-License-Identifier: GPL-2.0-or-later
// These are the same components a generated app uses. Resizing a specimen
// never recreates its editing session or its list and reading positions.
- (void)workflow {
    narrow=button(page,@"Compact",NSZeroRect,self,@selector(changePreview:));
    large=button(page,@"200% text",NSZeroRect,self,@selector(changePreview:));
    mirror=button(page,@"RTL",NSZeroRect,self,@selector(changePreview:));
    for (NSButton *b in [NSArray arrayWithObjects:narrow,large,mirror,nil]) {
        [b setButtonType:NSPushOnPushOffButton];
        [b setState:NSOffState];
    }
    dimensions=label(page,@"",0,0,120,LMTypeCaptionSize,YES,muted);
    [dimensions setAlignment:NSRightTextAlignment];
    if (current==10) {
        reader=[[[LMReader alloc] initWithFrame:R(0,0,780,400) title:@"Field guide"
            readingSample:@"Keep the work still when a message arrives."] autorelease];
        [reader setArticles:[NSArray arrayWithObjects:
            [LMArticle articleWithKey:@"selection" title:@"Text selection"
                body:@"Select a few words with the pointer, then hold Shift and press an arrow key. The moving end changes while the starting point stays in place.\n\nCopy the selection. Its highlight should remain, ready for a correction."],
            [LMArticle articleWithKey:@"focus" title:@"Keyboard focus"
                body:@"Press Return on a row to enter the reader. Press Escape to return to the same row.\n\nChange the text size while reading. The same passage should stay in view."],
            [LMArticle articleWithKey:@"recovery" title:@"Recovering an edit"
                body:@"Undo reverses a single intention. Moving three files is one step. Saving a document keeps the undo history available.\n\nIf you notice a mistake tomorrow, open Version History to copy the paragraph you need. Restoring an older version creates a new revision.\n\nFor a deleted document, open Trash and choose Restore. Keep Both protects any new file with the same name."],nil]];
        sample=reader;
    } else {
        BOOL sheet=current==11;
        form=[[[LMForm alloc] initWithFrame:R(0,0,780,420)
            title:sheet?@"Draft invitation":@"Reading time"
            action:sheet?@"Discard draft…":@"Calculate"
            resultExample:sheet?@"Draft kept.":@"About 500 minutes." delegate:self] autorelease];
        if (sheet) {
            [form addField:@"subject" label:@"Subject" icon:LMIconMail required:NO value:@"Exhibition opening"
                help:@"This draft stays in the gallery." remedy:@"Enter a shorter value."];
            [form addField:@"venue" label:@"Venue" icon:LMIconBuilding required:NO value:@"North Shore Gallery"
                help:@"Nothing is sent." remedy:@"Enter a shorter value."];
            [form addAction:@"Create archive…" target:self selector:@selector(openArchiveSheet:)];
        } else {
            [form addField:@"words" label:@"Word count" icon:LMIconDocument required:YES value:@"1200"
                help:@"Use the total number of words in your draft." remedy:@"Enter a whole number from 1 to 999999."];
            [form addField:@"speed" label:@"Words per minute" icon:LMIconClock required:YES value:@"240"
                help:@"Adjust this to match your reading pace." remedy:@"Enter a whole number from 1 to 999999."];
            [form pairField:@"words" withField:@"speed"];
        }
        sample=form;
    }
    [page addSubview:sample];
}
- (BOOL)form:(LMForm *)sender acceptsValue:(NSString *)value forKey:(NSString *)key {
    if (current==11) return [value length]<=100;
    return [value length]<=6 && [value integerValue]>0 &&
        [value rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location==NSNotFound;
}
- (void)reviewFinished:(LMReview *)decision {
    review=nil;
    BOOL discarded=[decision confirmed];
    if (discarded) {
        [[form fieldForKey:@"subject"] setStringValue:@""];
        [[form fieldForKey:@"venue"] setStringValue:@""];
    }
    [form showResult:discarded?@"Draft discarded.":@"Draft kept."];
    if (getenv("LUMEN_TEST")) NSLog(@"Review %@",discarded?@"discarded":@"kept");
}
- (void)archiveSheetFormatChanged:(LMChoice *)sender {
    if (![review isKindOfClass:[LMFormSheet class]]) return;
    LMFormSheet *fs=(LMFormSheet *)review;
    LMArchiveFormat fmts[]={LMArchiveFormatZIP,LMArchiveFormatTarGz,LMArchiveFormat7z};
    NSInteger idx=[sender indexOfSelectedItem];
    if (idx<0 || idx>2) idx=0;
    NSString *updated=LMArchiveApplyFormatToFilename([fs stringForKey:@"archive"],fmts[idx]);
    [fs setString:updated forKey:@"archive"];
    NSString *stem=LMArchiveStemForFilename(updated);
    [fs focusFieldForKey:@"archive" selectingRange:NSMakeRange(0,[stem length])];
}
- (void)archiveSheetFinished:(LMFormSheet *)decision {
    review=nil;
    if ([decision confirmed]) {
        [form showResult:[NSString stringWithFormat:@"Ready: %@",[decision stringForKey:@"archive"]]];
    } else {
        [form showResult:@"Archive canceled."];
    }
}
- (void)openArchiveSheet:(id)sender {
    (void)sender;
    if (review) return;
    NSString *subj=[[form stringForKey:@"subject"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *initial=LMArchiveApplyFormatToFilename([subj length]?subj:@"Invitation",LMArchiveFormatZIP);
    LMFormSheet *fs=[LMFormSheet presentFormIn:window header:header title:@"Create Archive"
        explanation:@"Choose a filename and format for this sample bundle."
        confirm:@"Create Archive" target:self action:@selector(archiveSheetFinished:)];
    if (!fs) return;
    review=fs;
    [fs addField:@"archive" label:@"Archive name" required:YES value:initial
        help:@"Compatible with Files and standard archive tools." remedy:@"Enter a filename without slashes."];
    LMChoice *fmt=[[[LMChoice alloc] initWithFrame:R(0,0,240,LMSizeControl) pullsDown:NO] autorelease];
    [fmt addItemsWithTitles:[NSArray arrayWithObjects:
        @"ZIP (.zip) — Compatible everywhere",
        @"TAR.GZ (.tar.gz) — Linux & macOS archive",
        @"7-Zip (.7z) — High compression",nil]];
    [fmt selectItemAtIndex:0];
    [fmt setTarget:self];
    [fmt setAction:@selector(archiveSheetFormatChanged:)];
    [fs addControl:@"format" label:@"Format" control:fmt help:nil];
    [fs setTextScale:[large state]?2:1 touch:NO rightToLeft:[mirror state]];
    NSString *stem=LMArchiveStemForFilename(initial);
    [fs focusFieldForKey:@"archive" selectingRange:NSMakeRange(0,[stem length])];
}
- (void)submitForm:(LMForm *)sender {
    if (review || sender!=form) return;
    if (current==11) {
        review=[LMReview presentIn:window header:header title:@"Discard this invitation?"
            explanation:@"The subject and venue will be cleared from this sample."
            confirm:@"Discard draft" target:self action:@selector(reviewFinished:)];
        [review setTextScale:[large state]?2:1 touch:NO rightToLeft:[mirror state]];
        return;
    }
    NSInteger words=[[form stringForKey:@"words"] integerValue];
    NSInteger speed=[[form stringForKey:@"speed"] integerValue];
    long minutes=(words+speed-1)/speed;
    [form showResult:[NSString stringWithFormat:@"About %ld %@.",minutes,minutes==1?@"minute":@"minutes"]];
    if (getenv("LUMEN_TEST")) NSLog(@"Reading time %ld",minutes);
}
- (void)changePreview:(id)sender {
    CGFloat scale=[large state]?2:1;
    [form setTextScale:scale touch:NO];
    [reader setTextScale:scale rightToLeft:[mirror state]];
    [self reflow];
}
- (void)layoutWorkflow:(CGFloat)width height:(CGFloat)height {
    CGFloat inset=LMPageInset(width);
    CGFloat inner=width-2*inset;
    CGFloat x=inset, y=112;
    for (NSButton *button in [NSArray arrayWithObjects:narrow,large,mirror,nil]) {
        if (button==mirror && !reader && current!=11) { [button setHidden:YES]; continue; }
        CGFloat w=ceil([[button cell] cellSize].width)+2*LMSpace3;
        if (x+w>width-inset) { x=inset; y+=LMSpace8; }
        [button setFrame:R(x,y,w,LMSizeControl)];
        x+=w+LMSpace2;
    }
    CGFloat extent=[narrow state]?MIN(inner,LMLayoutCompactMin):inner;
    [dimensions setHidden:x+120>width-inset];
    [dimensions setFrame:R(width-inset-120,y+8,120,22)];
    [dimensions setStringValue:[NSString stringWithFormat:@"%.0f × %.0f",extent,height-y-LMSpace9-inset]];
    y+=LMSpace9;
    [sample setFrame:R(floor((width-extent)/2),y,extent,height-y-inset)];
    if (getenv("LUMEN_TEST")) NSLog(@"Preview %.0f scale %d",extent,[large state]?2:1);
}
- (void)sidebarShowPage:(LMPane)destination { showingLibrary=destination==LMNavigation; }
- (void)reflow {
    if (layingOut || !page) return;
    layingOut=YES;
    NSRect bounds=[root bounds];
    bounds.origin.y+=header;
    bounds.size.height=MAX(1,NSHeight(bounds)-header);
    LMColumnOptions options={.hasNavigation=YES,.page=showingLibrary?LMNavigation:LMDetail};
    LMLayout panes=LMSidebarColumns(root,self,@selector(reflow),bounds,options);
    if (header) LMSidebarHeaderButtons(root,@"Controls",@"Library",nil);
    BOOL single=NSIsEmptyRect(panes.navigation) || NSIsEmptyRect(panes.detail);
    if (!single) showingLibrary=NO;
    [libraryScroll setHidden:NSIsEmptyRect(panes.navigation)];
    if (!NSIsEmptyRect(panes.navigation)) [libraryScroll setFrame:panes.navigation];
    [back setHidden:!single || showingLibrary];
    [scrollPage setHidden:NSIsEmptyRect(panes.detail)];
    if (NSIsEmptyRect(panes.detail)) { layingOut=NO; return; }
    NSRect area=panes.detail;
    if (single) {
        [back setFrame:R(LMSpace4,header+LMSpace2,128,LMSizeControl)];
        area.origin.y+=LMSizeHeader;
        area.size.height=MAX(1,NSHeight(area)-LMSizeHeader);
    }
    [scrollPage setFrame:area];
    // Fixed-size AppKit examples retain their natural target sizes. Reflow
    // them in reading order, reserving scrolling only for oversized examples.
    CGFloat required=current==8?380:0;
    BOOL paired=NSWidth(area)>=820;
    CGFloat needed=sample?390:paired?716:120;
    if (!sample && !paired) for (NSView *v in [page subviews])
        if ([v isKindOfClass:[Card class]]) needed+=NSHeight([v frame])+LMSpace4;
    BOOL horizontal=!sample && NSWidth(area)<required;
    BOOL vertical=NSHeight(area)-(horizontal?[NSScroller scrollerWidth]:0)<needed;
    if (vertical && !sample && NSWidth(area)-[NSScroller scrollerWidth]<required) horizontal=YES;
    [scrollPage setHasVerticalScroller:vertical];
    [scrollPage setHasHorizontalScroller:horizontal];
    [scrollPage tile];
    CGFloat width=MAX(sample?1:required,[scrollPage contentSize].width);
    CGFloat height=MAX(needed,[scrollPage contentSize].height);
    [page setFrameSize:NSMakeSize(width,height)];
    CGFloat margin=paired?floor((width-780)/2):MIN(LMPageInset(width),floor((width-260)/2));
    if (sample) margin=LMPageInset(width);
    [heading setFrame:R(margin,22,width-2*margin-90,LMTypeTitleHeight)];
    [subtitle setFrame:R(margin,61,width-2*margin,46)];
    [[subtitle cell] setWraps:YES];
    [reset setFrame:R(width-margin-86,22,86,LMSizeControl)];
    if (sample) [self layoutWorkflow:width height:height];
    else {
        // Sort by original row, then column. No focus or selection is replaced.
        NSMutableArray *cards=[NSMutableArray array];
        for (NSView *v in [page subviews]) if ([v isKindOfClass:[Card class]]) [cards addObject:v];
        [cards sortUsingSelector:@selector(comparePosition:)];
        CGFloat y=120;
        for (Card *card in cards) {
            NSRect r=card->sampleFrame;
            if (paired) r.origin.x=margin+r.origin.x-39;
            else {
                CGFloat min=MIN(300,width);
                if (current==8 && NSWidth(r)==380) min=380;
                r.size.width=MIN(NSWidth(r),MAX(min,width-2*margin));
                r.origin.x=floor((width-NSWidth(r))/2);
                r.origin.y=y;
                y+=NSHeight(r)+LMSpace4;
            }
            [card fitSample:r];
        }
    }
    layingOut=NO;
}

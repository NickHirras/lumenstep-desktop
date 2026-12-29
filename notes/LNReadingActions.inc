// SPDX-License-Identifier: GPL-2.0-or-later
- (void)libraryInkFinished:(NSArray *)results {
    indexing=NO;
    if (LNLocked() || !results) return;
    if (proposal || [LMReview activeIn:window]) {
        [self message:@"Finish reviewing, then index your handwriting again."];
        return;
    }
    NSArray *next=library;
    NSUInteger count=0;
    for (NSDictionary *result in results) {
        NSDictionary *note=LNFind(next,keyOf(result));
        if (!note || [note objectForKey:@"trash"]) continue;
        NSArray *indexed=LNIndexInk(next,result,[result objectForKey:@"text"]);
        if (indexed && indexed!=next) { next=indexed; count++; }
    }
    if (count) [self edit:next select:current];
    [self message:count ? [NSString stringWithFormat:@"Updated handwriting search in %@. Use Find Notes to search.",
        count==1 ? @"one note" : [LMFormatInteger(count) stringByAppendingString:@" notes"]] :
        @"No new handwriting was indexed. Select ink to correct its search words."];
}
- (void)startIndex:(LMReview *)sheet {
    if ([sheet confirmed] && !indexing) {
        indexing=LNReadLibraryInk(library,window,self);
        if (!indexing) [self message:@"No new handwriting to read."];
        else [self message:@"Reading handwriting on this device…"];
    }
}
- (void)readSelection:(NSString *)purpose {
    if (recognizing || proposal || LNLocked()) return;
    if ([purpose hasPrefix:@"convert."] && !LNWritableLayer(LNLayerForID([self note],LNActiveLayer([self note])))) {
        [self message:@"Choose an editable layer before converting handwriting."]; return;
    }
    NSArray *ids=[canvas selectedIDs];
    if (![ids count]) { [self message:@"Select part of your note first."]; return; }
    readingPurpose=[purpose copy];
    readingSelection=[ids copy];
    if (([purpose isEqual:@"askInk"] && ![LNInkIDs([self note],ids) count]) || [purpose isEqual:@"convert.diagram"]) {
        NSArray *strokes=LNInkIDs([self note],ids);
        [self recognitionFinished:[NSDictionary dictionaryWithObjectsAndKeys:current,@"id",
            [[self note] objectForKey:@"revision"],@"revision",strokes,@"ids",@"",@"text",nil]];
        return;
    }
    recognizing=LNRecognizeInk([self note],ids,window,self,[purpose isEqual:@"convert.table"]);
    if (!recognizing) {
        [readingPurpose release]; readingPurpose=nil;
        [readingSelection release]; readingSelection=nil;
        [self message:@"Select handwriting with the lasso first."];
    }
}
- (void)showReading:(NSString *)error {
    NSString *purpose=[reading objectForKey:@"purpose"];
    BOOL ask=[purpose isEqual:@"askInk"];
    NSString *kind=[purpose hasPrefix:@"convert."] ? [purpose substringFromIndex:8] : nil;
    NSString *name=ask ? @"Ask Assistant" : kind ? [@"Convert to " stringByAppendingString:[kind capitalizedString]] :
        @"Make Handwriting Searchable";
    NSString *hint=ask ? @"Check your question. Assistant will show the selection and question for review before you send." :
        kind ? LNConversionHint(kind) : @"Correct the private search words or clear them to remove this reading.";
    if (error) hint=[NSString stringWithFormat:@"%@\n%@",error,hint];
    LNInkReview *sheet=[LNInkReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0 title:name
        explanation:hint confirm:ask ? @"Open Assistant" : kind ? @"Preview" : @"Save"
        target:self action:@selector(reviewedInk:)];
    [sheet startWithText:[reading objectForKey:@"text"] multiline:ask || kind!=nil];
}
- (void)recognitionFinished:(NSDictionary *)result {
    recognizing=NO;
    NSString *purpose=[readingPurpose autorelease]; readingPurpose=nil;
    NSArray *ids=[readingSelection autorelease]; readingSelection=nil;
    if (!purpose || connections || [[result objectForKey:@"cancelled"] boolValue] || ![self currentReading:result] ||
        ![ids isEqual:[canvas selectedIDs]] || [LMReview activeIn:window]) return;
    NSMutableDictionary *record=[[result mutableCopy] autorelease];
    [record setObject:purpose forKey:@"purpose"];
    [record setObject:ids forKey:@"selection"];
    reading=[record copy];
    [self showReading:[result objectForKey:@"error"] ? @"Check or type the words below." : nil];
}
- (void)reviewedInk:(LNInkReview *)sheet {
    NSDictionary *result=[reading autorelease]; reading=nil;
    if (![sheet confirmed]) return;
    NSArray *ids=[result objectForKey:@"selection"];
    if (![self currentReading:result] || ![ids isEqual:[canvas selectedIDs]]) {
        [self message:@"The selection changed. Select the ink again."]; return;
    }
    NSString *words=[sheet words];
    if (![[result objectForKey:@"purpose"] isEqual:@"convert.table"])
        words=[words stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *purpose=[result objectForKey:@"purpose"];
    if ([purpose isEqual:@"recognize"]) {
        NSArray *next=LNIndexInk(library,result,words);
        if (next) [self edit:next select:current];
        return;
    }
    NSString *error=nil;
    NSMutableDictionary *record=[[result mutableCopy] autorelease];
    [record setObject:words forKey:@"text"];
    if ([purpose isEqual:@"askInk"]) {
        NSArray *selected=LNKeep(library,current,ids);
        if ([words length] && selected!=library) {
            LNAskInk([selected firstObject],[self note],words,self);
            return;
        }
        error=@"Enter a question for Assistant.";
    } else {
        NSArray *items=LNConvertInk([self note],[result objectForKey:@"ids"],[purpose substringFromIndex:8],words,&error);
        if ([items count]) {
            convertingInk=YES;
            [self stageChanges:items];
            return;
        }
    }
    reading=[record copy];
    [self showReading:error];
}

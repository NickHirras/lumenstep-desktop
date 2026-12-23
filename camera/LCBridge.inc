// SPDX-License-Identifier: GPL-2.0-or-later
// Showing one photo on request, from the command line or org.lumenstep.MCP.
// The webcam belongs to the person at the computer. No request here can start
// it, stop it or read from it, and context never describes its picture.
static NSString *const LCWebcamRefusal = @"Webcam hardware cannot be controlled via MCP.";

static BOOL sessionLocked(void) {
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return NO;
    return !access([[[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"]
        fileSystemRepresentation],F_OK);
}
static NSDictionary *refusal(NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",reason,@"error",nil];
}
static NSString *trimmed(NSDictionary *args, NSString *key) {
    id value = [args objectForKey:key];
    return [value isKindOfClass:[NSString class]] ?
        [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
}
static BOOL mentionsWebcam(NSString *text) {
    for (NSString *word in [@"webcam|web_cam|capture|record|frame|still|/dev/" componentsSeparatedByString:@"|"])
        if ([text rangeOfString:word options:NSCaseInsensitiveSearch].length) return YES;
    return NO;
}
static BOOL asksForWebcam(NSString *operation, NSDictionary *args) {
    if (mentionsWebcam(operation) || [trimmed(args,@"path") hasPrefix:@"/dev/"]) return YES;
    for (NSString *key in args) {
        if (mentionsWebcam(key)) return YES;
        if ([trimmed(args,key) caseInsensitiveCompare:@"webcam"]==NSOrderedSame) return YES;
    }
    return NO;
}
- (NSString *)viewModeName {
    return viewMode==LCModeWebcam ? @"webcam" : viewMode==LCModeLoupe ? @"loupe" : @"grid";
}

static BOOL photoMatches(LCPhotoItem *item, NSString *path, NSString *name, NSString *query) {
    if ([path length]) return [[item sourcePath] isEqual:path];
    if ([name length]) return [[item filename] caseInsensitiveCompare:name]==NSOrderedSame ||
        [[[item filename] stringByDeletingPathExtension] caseInsensitiveCompare:name]==NSOrderedSame;
    NSString *described = [NSString stringWithFormat:@"%@ %@ %@ %@ %@",[item filename],[item relativeFolder] ?: @"",
        [item caption] ?: @"",[item cameraDisplayName] ?: @"",[item captureDateDay] ?: @""];
    BOOL any = NO;
    for (NSString *word in [query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
        if (![word length]) continue;
        any = YES;
        if (![described rangeOfString:word options:NSCaseInsensitiveSearch].length) return NO;
    }
    return any;
}
- (BOOL)showPhotoAtPath:(NSString *)path name:(NSString *)name query:(NSString *)query {
    NSMutableArray *sources = [NSMutableArray array];
    if (activeSource) [sources addObject:activeSource];
    [sources addObjectsFromArray:folderSources];
    [sources addObjectsFromArray:gphotoSources];
    [sources addObject:importedSource];
    for (LCPhotoSource *source in sources) {
        if (worker && source!=activeSource) continue;
        for (LCPhotoItem *item in [source items]) {
            if (!photoMatches(item,path,name,query)) continue;
            [[item retain] autorelease];
            if (source!=activeSource || viewMode==LCModeWebcam) [self selectSource:source];
            if (![visible containsObject:item]) { filterMode=LCFilterAll; [self publish]; }
            NSUInteger index = [visible indexOfObject:item];
            if (index==NSNotFound) return NO;
            [selection focusIndex:index];
            // Keep a batch that someone already chose for import.
            if (![[selection indexes] count]) [selection replaceSelection:[NSIndexSet indexSetWithIndex:index]];
            [self setViewMode:LCModeLoupe];
            return YES;
        }
    }
    return NO;
}
// Shows an open photo now, or scans its folder first without blocking the caller.
- (NSDictionary *)openPhoto:(NSDictionary *)args {
    NSString *path = trimmed(args,@"path"), *name = trimmed(args,@"name"), *query = trimmed(args,@"query");
    if (![path length] && ![name length] && ![query length]) return refusal(@"Give a path, a name or words to search for.");
    if (scanning) return refusal(@"Camera is scanning. Try again when it finishes.");
    if ([NSApp modalWindow] || [window attachedSheet]) return refusal(@"Finish the open dialog in Camera first.");
    if ([path length]) {
        path = [[path stringByExpandingTildeInPath] stringByStandardizingPath];
        struct stat info;
        if (![path isAbsolutePath] || lstat([path fileSystemRepresentation],&info) || !S_ISREG(info.st_mode) ||
            ![LCPhotoItem isSupportedImagePath:path])
            return refusal([NSString stringWithFormat:@"Camera cannot open %@.",[path lastPathComponent]]);
    }
    BOOL shown = [self showPhotoAtPath:path name:name query:query];
    if (!shown && ![path length]) {
        NSMutableDictionary *missing = [NSMutableDictionary dictionaryWithDictionary:
            refusal([NSString stringWithFormat:@"No open photo matches “%@”.",[name length] ? name : query])];
        [missing setObject:[NSNumber numberWithBool:YES] forKey:@"not_found"];
        return missing;
    }
    if (!shown) {
        if (worker) return refusal(@"Camera is importing. Try again when it finishes.");
        [pendingPhotoPath release]; pendingPhotoPath=[path copy];
        [self beginAsyncScanForSource:[self folderSourceForPath:[path stringByDeletingLastPathComponent]]];
    }
    LCPhotoItem *item = shown ? [self focusedItem] : nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        item ? [item filename] : [path lastPathComponent],@"name",
        [NSNumber numberWithBool:!shown],@"opening",[self viewModeName],@"view_mode",
        (item ? [item sourcePath] : path) ?: nil,@"path",nil];
}
- (void)openStartupPhoto:(NSString *)request {
    if (![request length]) return;
    NSString *key = [request isAbsolutePath] || [request hasPrefix:@"~"] ? @"path" : @"name";
    NSDictionary *outcome = [self openPhoto:[NSDictionary dictionaryWithObject:request forKey:key]];
    if (![[outcome objectForKey:@"ok"] boolValue]) [self setBanner:[outcome objectForKey:@"error"] isError:YES];
}

- (NSDictionary *)lumenMCPContext {
    if (sessionLocked()) return refusal(@"Session is locked.");
    NSMutableDictionary *context = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"running",
        [NSNumber numberWithBool:[window isVisible]],@"window_visible",
        [self viewModeName],@"view_mode",
        [NSNumber numberWithBool:worker!=nil],@"importing",
        [NSNumber numberWithBool:scanning],@"scanning",
        viewMode==LCModeWebcam ? @"Webcam" : [activeSource name] ?: @"",@"source_name",
        [NSNumber numberWithUnsignedInteger:viewMode==LCModeWebcam ? 0 : [visible count]],@"photo_count",
        [NSNumber numberWithUnsignedInteger:viewMode==LCModeWebcam ? 0 : [[selection indexes] count]],@"selected_count",nil];
    LCPhotoItem *item = viewMode==LCModeWebcam ? nil : [self focusedItem];
    if (!item) return context;
    NSMutableDictionary *photo = [NSMutableDictionary dictionaryWithObjectsAndKeys:[item filename] ?: @"",@"name",
        [NSNumber numberWithInteger:[item pixelWidth]],@"width",[NSNumber numberWithInteger:[item pixelHeight]],@"height",
        [item captureDateDisplay] ?: @"",@"date",[item cameraDisplayName] ?: @"",@"camera_model",nil];
    if ([item sourcePath]) [photo setObject:[item sourcePath] forKey:@"path"];
    LCPhotoText *found = [self focusedText];
    if (found) {
        NSString *text = [found text];
        if ([text length]>16384)
            text = [text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:16384].location];
        [photo setObject:text forKey:@"extracted_text"];
        [photo setObject:[found codes] forKey:@"codes"];
    }
    [context setObject:photo forKey:@"focused_photo"];
    return context;
}
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    if (sessionLocked()) return refusal(@"Session is locked.");
    if (![args isKindOfClass:[NSDictionary class]]) args=[NSDictionary dictionary];
    // Leaving the live view would switch the device off, which is also theirs to decide.
    if (asksForWebcam(operation,args) || [webcam isActive]) return refusal(LCWebcamRefusal);
    if ([operation isEqual:@"open_photo"]) {
        NSDictionary *outcome = [self openPhoto:args];
        if ([[outcome objectForKey:@"ok"] boolValue]) [window makeKeyAndOrderFront:self];
        return outcome;
    }
    if ([operation isEqual:@"set_view_mode"]) {
        NSString *mode = [trimmed(args,@"mode") lowercaseString];
        if (![mode isEqual:@"grid"] && ![mode isEqual:@"loupe"]) return refusal(@"Choose grid or loupe.");
        if ([mode isEqual:@"loupe"] && ![self focusedItem]) return refusal(@"There is no photo to show in Loupe.");
        [self setViewMode:[mode isEqual:@"loupe"] ? LCModeLoupe : LCModeGrid];
        return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
            [self viewModeName],@"view_mode",nil];
    }
    return refusal(@"Unknown Camera operation.");
}

// SPDX-License-Identifier: GPL-2.0-or-later
// Archive browsing actions, one-click Compress / Extract, and LMFormSheet
// workflows for Create Archive… and Extract to Folder… in LumenFiles.

static NSString *resolveBrowsePath(NSString *path)
{
    if (![path length] || [path isEqual:FilesRecents]) return path;
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        NSString *realArc = [arcFile stringByResolvingSymlinksInPath];
        return LMArchiveVirtualPath([realArc length] ? realArc : arcFile, arcInner);
    }
    return [path stringByResolvingSymlinksInPath];
}

- (BOOL)isBrowsingArchive
{
    return LMArchiveIsVirtualPath([self currentPath]);
}

- (NSString *)currentBrowsedArchiveFile
{
    NSString *arcFile = nil;
    return LMArchiveParseVirtualPath([self currentPath], &arcFile, NULL) ? arcFile : nil;
}

- (NSArray *)compressibleSelectedPaths
{
    if ([self inRecents] || isTrashDirectory([self currentPath]) || [self isBrowsingArchive]) return [NSArray array];
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[sel count]];
    for (FSNode *n in sel) {
        if (![n isValid] || [n isLink] || [n isVirtualArchiveEntry]) return [NSArray array];
        NSString *real = [[n path] stringByResolvingSymlinksInPath];
        if (![real length] || !isInsideRoot(real) || driveRoot(real)) return [NSArray array];
        [out addObject:real];
    }
    return out;
}

- (NSArray *)extractableSelectedArchiveFiles
{
    if ([self inRecents] || isTrashDirectory([self currentPath]) || [self isBrowsingArchive]) return [NSArray array];
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[sel count]];
    for (FSNode *n in sel) {
        if (![n isArchive]) return [NSArray array];
        NSString *real = [[n path] stringByResolvingSymlinksInPath];
        if (![real length] || !isInsideRoot(real) || driveRoot(real)) return [NSArray array];
        [out addObject:real];
    }
    return out;
}

- (NSArray *)extractableSelectedVirtualNodes
{
    if (![self isBrowsingArchive]) return [NSArray array];
    NSArray *sel = [self selectedNodes];
    if (![sel count]) return [NSArray array];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[sel count]];
    for (FSNode *n in sel) {
        if ([n isVirtualArchiveEntry] && [[n virtualArchiveInnerPath] length] > 0) {
            [out addObject:n];
        }
    }
    return out;
}

- (BOOL)isWritableExtractionDirectory:(NSString *)dirPath
{
    if (![dirPath length] || LMArchiveIsVirtualPath(dirPath)) return NO;
    NSString *real = [dirPath stringByResolvingSymlinksInPath];
    if (![real length] || !isInsideRoot(real) || isTrashDirectory(real) || driveRoot(real)) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    return [fm fileExistsAtPath:real isDirectory:&isDir] && isDir &&
           [fm isWritableFileAtPath:real] && [fm isExecutableFileAtPath:real];
}

- (void)appendWritableCandidate:(NSString *)rawDir
                     suffixNote:(NSString *)suffixNote
                           seen:(NSMutableSet *)seen
                         labels:(NSMutableArray *)labels
                          paths:(NSMutableArray *)paths
{
    if (![rawDir length] || [rawDir isEqual:FilesRecents] || LMArchiveIsVirtualPath(rawDir)) return;
    NSString *real = [rawDir stringByResolvingSymlinksInPath];
    if (![real length] || [seen containsObject:real]) return;
    if (![self isWritableExtractionDirectory:real]) return;
    [seen addObject:real];
    NSString *baseName = [self favoriteName:real];
    if (![baseName length]) baseName = [real lastPathComponent];
    NSString *title = [suffixNote length]
        ? [NSString stringWithFormat:@"%@ (%@)", baseName, suffixNote]
        : baseName;
    [labels addObject:title];
    [paths addObject:real];
}

- (NSArray *)writableDestinationLabelsWithPreferred:(NSString *)preferredDir
                                      preferredNote:(NSString *)preferredNote
                                           outPaths:(NSArray **)outPaths
{
    NSMutableArray *labels = [NSMutableArray array];
    NSMutableArray *paths = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];

    if ([preferredDir length]) {
        [self appendWritableCandidate:preferredDir suffixNote:preferredNote seen:seen labels:labels paths:paths];
    }
    if (![self isBrowsingArchive]) {
        [self appendWritableCandidate:[self currentPath] suffixNote:@"Current folder" seen:seen labels:labels paths:paths];
    }
    for (FilesTab *t in tabs) {
        if (!t || !t->currentPath || LMArchiveIsVirtualPath(t->currentPath)) continue;
        [self appendWritableCandidate:t->currentPath suffixNote:@"Open tab" seen:seen labels:labels paths:paths];
    }
    for (NSString *fav in favoritePaths) {
        [self appendWritableCandidate:fav suffixNote:nil seen:seen labels:labels paths:paths];
    }
    for (NSString *builtIn in favorites()) {
        [self appendWritableCandidate:favoritePath(builtIn) suffixNote:nil seen:seen labels:labels paths:paths];
    }
    [self appendWritableCandidate:documentsRoot() suffixNote:nil seen:seen labels:labels paths:paths];

    if (outPaths) *outPaths = paths;
    return labels;
}

// --- 1-Click Compress (.zip) ---

- (void)compressSelected:(id)sender
{
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    NSArray *sources = [self compressibleSelectedPaths];
    if (![sources count]) {
        [self showStatus:@"Select one or more local files or folders to compress"];
        return;
    }
    NSString *curDir = [[self currentPath] stringByResolvingSymlinksInPath];
    if (![self isWritableExtractionDirectory:curDir]) {
        [self presentCreateArchiveSheet:sender];
        return;
    }
    NSString *baseArchiveName = ([sources count] == 1)
        ? [NSString stringWithFormat:@"%@.zip", LMArchiveStemForFilename([[sources firstObject] lastPathComponent])]
        : @"Archive.zip";
    NSString *destArchive = uniqueDestinationPath(curDir, baseArchiveName);
    FilesTransfer *jobItem = [FilesTransfer compressSources:sources
                                                  toArchive:destArchive
                                                     format:LMArchiveFormatZIP];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: compress count=%lu format=zip target=%@",
              (unsigned long)[sources count], destArchive);
    }
    [self startBatch:[NSArray arrayWithObject:jobItem] name:@"Compress" history:0];
}

// --- Create Archive… Owner-Bound Form Sheet ---

static LMArchiveFormat lmFilesSelectableArchiveFormatAtIndex(NSInteger idx)
{
    static const LMArchiveFormat kFormats[] = {
        LMArchiveFormatZIP,
        LMArchiveFormatTarGz,
        LMArchiveFormatTarXz,
        LMArchiveFormatTarZst,
        LMArchiveFormat7z
    };
    if (idx < 0 || (size_t)idx >= sizeof(kFormats) / sizeof(kFormats[0])) {
        return LMArchiveFormatZIP;
    }
    return kFormats[idx];
}

- (void)clearArchiveSheetContext
{
    activeArchiveFormSheet = nil;
    archiveSheetIsExtract = NO;
    archiveExtractSelective = NO;
    archiveFormatChoice = nil;
    archiveDestinationChoice = nil;
    [pendingArchiveSources release]; pendingArchiveSources = nil;
    [pendingArchiveDestDirs release]; pendingArchiveDestDirs = nil;
    [pendingExtractArchiveFile release]; pendingExtractArchiveFile = nil;
    [pendingExtractInnerPaths release]; pendingExtractInnerPaths = nil;
}

- (void)archiveFormatChoiceChanged:(LMChoice *)sender
{
    if (!activeArchiveFormSheet || archiveSheetIsExtract) return;
    LMArchiveFormat fmt = lmFilesSelectableArchiveFormatAtIndex([sender indexOfSelectedItem]);
    NSString *currentName = [activeArchiveFormSheet stringForKey:@"name"] ?: @"Archive";
    NSString *updated = LMArchiveApplyFormatToFilename(currentName, fmt);
    [activeArchiveFormSheet setString:updated forKey:@"name"];
    [activeArchiveFormSheet revalidateKey:@"name"];
    NSTextField *nameField = [activeArchiveFormSheet fieldForKey:@"name"];
    if (nameField && [nameField currentEditor]) {
        NSString *stem = LMArchiveStemForFilename(updated);
        [activeArchiveFormSheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0, [stem length])];
    }
}

- (void)archiveSaveInChoiceChanged:(LMChoice *)sender
{
    (void)sender;
    if (!activeArchiveFormSheet || archiveSheetIsExtract) return;
    [activeArchiveFormSheet revalidateKey:@"name"];
}

- (void)extractPresetChoiceChanged:(LMChoice *)sender
{
    if (!activeArchiveFormSheet || !archiveSheetIsExtract) return;
    NSInteger idx = [sender indexOfSelectedItem];
    if (idx >= 0 && (NSUInteger)idx < [pendingArchiveDestDirs count]) {
        NSString *chosenDir = [pendingArchiveDestDirs objectAtIndex:(NSUInteger)idx];
        [activeArchiveFormSheet setString:chosenDir forKey:@"folder"];
        [activeArchiveFormSheet revalidateKey:@"folder"];
    }
}

- (NSString *)resolveExtractSheetDirectoryInput:(NSString *)rawInput
                                       outError:(NSString **)outError
                                   outNeedsMake:(BOOL *)outNeedsMake
{
    if (outError) *outError = nil;
    if (outNeedsMake) *outNeedsMake = NO;
    NSString *baseDir = ([pendingArchiveDestDirs count] > 0)
        ? [pendingArchiveDestDirs objectAtIndex:0]
        : documentsRoot();
    NSString *trimmed = [rawInput ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) {
        if (outError) *outError = @"Enter a destination folder.";
        return nil;
    }
    NSString *resolved = normalizeUserPathInput(trimmed, baseDir);
    if (![resolved length] || LMArchiveIsVirtualPath(resolved)) {
        if (outError) *outError = @"Choose a regular writable folder.";
        return nil;
    }
    if (!isInsideRoot(resolved)) {
        if (outError) *outError = @"Destination is outside this workspace.";
        return nil;
    }
    if (isTrashDirectory(resolved) || driveRoot(resolved)) {
        if (outError) *outError = @"Choose a local writable folder.";
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if ([fm fileExistsAtPath:resolved isDirectory:&isDir]) {
        if (!isDir) {
            if (outError) *outError = @"A file with that name already exists.";
            return nil;
        }
        if (![fm isWritableFileAtPath:resolved] || ![fm isExecutableFileAtPath:resolved]) {
            if (outError) *outError = @"That folder is read-only. Choose another folder.";
            return nil;
        }
        return [resolved stringByResolvingSymlinksInPath];
    }
    // Allow creating one new subfolder inside an existing writable folder.
    NSString *parent = [resolved stringByDeletingLastPathComponent];
    BOOL parentDir = NO;
    if ([parent length] && isInsideRoot(parent) &&
        [fm fileExistsAtPath:parent isDirectory:&parentDir] && parentDir &&
        [fm isWritableFileAtPath:parent] && [fm isExecutableFileAtPath:parent]) {
        NSString *leaf = [resolved lastPathComponent];
        if (![leaf length] || [leaf isEqualToString:@"."] || [leaf isEqualToString:@".."]) {
            if (outError) *outError = @"Enter a valid folder name.";
            return nil;
        }
        if (outNeedsMake) *outNeedsMake = YES;
        return [[parent stringByResolvingSymlinksInPath] stringByAppendingPathComponent:leaf];
    }
    if (outError) *outError = @"Parent folder does not exist or is read-only.";
    return nil;
}

- (NSString *)archiveFormErrorForSheet:(LMFormSheet *)sheet key:(NSString *)key value:(NSString *)value
{
    if (sheet != activeArchiveFormSheet) return nil;
    if (!archiveSheetIsExtract && [key isEqualToString:@"name"]) {
        NSString *trimmed = [value ?: @"" stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![trimmed length]) return @"Enter an archive name.";
        if ([trimmed isEqualToString:@"."] || [trimmed isEqualToString:@".."] ||
            [trimmed rangeOfString:@"/"].location != NSNotFound) {
            return @"Archive name cannot include slashes.";
        }
        NSInteger fmtIdx = archiveFormatChoice ? [archiveFormatChoice indexOfSelectedItem] : 0;
        LMArchiveFormat wantFmt = lmFilesSelectableArchiveFormatAtIndex(fmtIdx);
        NSString *wantExt = [@"." stringByAppendingString:LMArchiveExtensionForFormat(wantFmt)];
        if (![[trimmed lowercaseString] hasSuffix:wantExt] || [trimmed length] <= [wantExt length]) {
            return [NSString stringWithFormat:@"Include a name before %@.", wantExt];
        }
        NSInteger destIdx = archiveDestinationChoice ? [archiveDestinationChoice indexOfSelectedItem] : 0;
        NSString *destDir = (destIdx >= 0 && (NSUInteger)destIdx < [pendingArchiveDestDirs count])
            ? [pendingArchiveDestDirs objectAtIndex:(NSUInteger)destIdx]
            : nil;
        if (!destDir || ![self isWritableExtractionDirectory:destDir]) {
            return @"Selected destination folder is not writable.";
        }
        NSString *candidate = [destDir stringByAppendingPathComponent:trimmed];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
            return [NSString stringWithFormat:@"“%@” already exists in %@.",
                trimmed, [self favoriteName:destDir]];
        }
        return nil;
    }
    if (archiveSheetIsExtract && [key isEqualToString:@"folder"]) {
        NSString *err = nil;
        [self resolveExtractSheetDirectoryInput:value outError:&err outNeedsMake:NULL];
        return err;
    }
    return nil;
}

- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key
{
    if (sheet == imageSheet) return [self imageFormErrorForKey:key value:value] == nil;
    return [self archiveFormErrorForSheet:sheet key:key value:value] == nil;
}

- (NSString *)formSheet:(LMFormSheet *)sheet remedyForKey:(NSString *)key value:(NSString *)value
{
    if (sheet == imageSheet) return [self imageFormErrorForKey:key value:value];
    return [self archiveFormErrorForSheet:sheet key:key value:value];
}

- (void)createArchiveSheetFinished:(LMFormSheet *)sheet
{
    BOOL confirmed = [sheet confirmed];
    NSArray *sources = [[pendingArchiveSources retain] autorelease];
    NSArray *destDirs = [[pendingArchiveDestDirs retain] autorelease];
    NSInteger fmtIdx = archiveFormatChoice ? [archiveFormatChoice indexOfSelectedItem] : 0;
    NSInteger destIdx = archiveDestinationChoice ? [archiveDestinationChoice indexOfSelectedItem] : 0;
    NSString *archiveName = [[sheet stringForKey:@"name"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self clearArchiveSheetContext];

    if (!confirmed || ![sources count] || ![archiveName length]) return;
    NSString *destDir = (destIdx >= 0 && (NSUInteger)destIdx < [destDirs count])
        ? [destDirs objectAtIndex:(NSUInteger)destIdx]
        : nil;
    if (![destDir length]) return;

    LMArchiveFormat fmt = lmFilesSelectableArchiveFormatAtIndex(fmtIdx);
    NSString *destArchive = [destDir stringByAppendingPathComponent:archiveName];
    FilesTransfer *jobItem = [FilesTransfer compressSources:sources toArchive:destArchive format:fmt];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: create count=%lu format=%@ target=%@",
              (unsigned long)[sources count], LMArchiveExtensionForFormat(fmt), destArchive);
    }
    [self startBatch:[NSArray arrayWithObject:jobItem] name:@"Compress" history:0];
}

- (void)presentCreateArchiveSheet:(id)sender
{
    (void)sender;
    if (LMWindowHasActiveSheet([self window])) return;
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    NSArray *sources = [self compressibleSelectedPaths];
    if (![sources count]) {
        [self showStatus:@"Select one or more local files or folders to archive"];
        return;
    }

    NSString *curDir = [[self currentPath] stringByResolvingSymlinksInPath];
    NSArray *destPaths = nil;
    NSArray *destLabels = [self writableDestinationLabelsWithPreferred:curDir
                                                         preferredNote:@"Current folder"
                                                              outPaths:&destPaths];
    if (![destPaths count]) {
        [self showStatus:@"No writable folder is available in this workspace"];
        return;
    }

    [self clearArchiveSheetContext];
    pendingArchiveSources = [sources copy];
    pendingArchiveDestDirs = [destPaths copy];
    archiveSheetIsExtract = NO;

    NSString *targetDir = [destPaths objectAtIndex:0];
    NSString *defaultStem = ([sources count] == 1)
        ? LMArchiveStemForFilename([[sources firstObject] lastPathComponent])
        : ([curDir isEqual:documentsRoot()] ? @"Archive" : LMArchiveStemForFilename([curDir lastPathComponent]));
    if (![defaultStem length]) defaultStem = @"Archive";
    NSString *defaultFile = [[uniqueDestinationPath(targetDir, [defaultStem stringByAppendingString:@".zip"])
        lastPathComponent] copy];
    [defaultFile autorelease];

    NSString *title = ([sources count] == 1)
        ? [NSString stringWithFormat:@"Create archive of “%@”", [[sources firstObject] lastPathComponent]]
        : [NSString stringWithFormat:@"Create archive of %lu items", (unsigned long)[sources count]];

    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window]
                                             header:[self reviewHeaderHeight]
                                              title:title
                                        explanation:@"Original files stay untouched. ZIP opens everywhere; TAR and 7-Zip offer stronger compression."
                                            confirm:@"Create Archive"
                                             target:self
                                             action:@selector(createArchiveSheetFinished:)];
    if (!sheet) {
        [self clearArchiveSheetContext];
        return;
    }
    activeArchiveFormSheet = sheet;
    [sheet setValidator:self];
    [sheet addField:@"name"
              label:@"Archive name"
           required:YES
              value:defaultFile
               help:nil
             remedy:@"Enter a valid archive filename."];

    LMChoice *fmtChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 260, LMSizeControl)] autorelease];
    [fmtChoice addItemsWithTitles:[NSArray arrayWithObjects:
        @"ZIP (.zip) — Compatible everywhere",
        @"TAR.GZ (.tar.gz) — Linux & macOS archive",
        @"TAR.XZ (.tar.xz) — Smaller size, slower",
        @"TAR.ZST (.tar.zst) — Fast high compression",
        @"7-Zip (.7z) — High compression",
        nil]];
    [fmtChoice selectItemAtIndex:0];
    [fmtChoice setTarget:self];
    [fmtChoice setAction:@selector(archiveFormatChoiceChanged:)];
    archiveFormatChoice = fmtChoice;
    [sheet addControl:@"format" label:@"Format" control:fmtChoice help:nil];

    LMChoice *destChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 260, LMSizeControl)] autorelease];
    [destChoice addItemsWithTitles:destLabels];
    [destChoice selectItemAtIndex:0];
    [destChoice setTarget:self];
    [destChoice setAction:@selector(archiveSaveInChoiceChanged:)];
    archiveDestinationChoice = destChoice;
    [sheet addControl:@"destination" label:@"Save in" control:destChoice help:nil];

    NSString *stem = LMArchiveStemForFilename(defaultFile);
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0, [stem length])];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: sheet=create sources=%lu default=%@",
              (unsigned long)[sources count], defaultFile);
    }
    [[[self window] contentView] setNeedsDisplay:YES];
}

// --- Smart Extraction (1-Click & Extract to Folder…) ---

- (void)dispatchExtractArchives:(NSArray *)archiveFiles
                    toDirectory:(NSString *)destDir
                 navigateOnDone:(BOOL)navigateOnDone
{
    if (![archiveFiles count] || ![destDir length]) return;
    NSMutableArray *batch = [NSMutableArray arrayWithCapacity:[archiveFiles count]];
    for (NSString *arc in archiveFiles) {
        FilesTransfer *item = [FilesTransfer extractArchive:arc entry:nil to:destDir explicitTarget:NO];
        item->navigateToExtractedOnSuccess = navigateOnDone;
        [batch addObject:item];
    }
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: extract count=%lu dest=%@", (unsigned long)[batch count], destDir);
    }
    [self startBatch:batch name:@"Extract" history:0];
}

- (void)dispatchExtractVirtualEntries:(NSArray *)innerPaths
                          fromArchive:(NSString *)arcFile
                          toDirectory:(NSString *)destDir
                       navigateOnDone:(BOOL)navigateOnDone
{
    if (![innerPaths count] || ![arcFile length] || ![destDir length]) return;
    NSMutableArray *batch = [NSMutableArray arrayWithCapacity:[innerPaths count]];
    for (NSString *inner in innerPaths) {
        NSString *leaf = [inner lastPathComponent];
        if (![leaf length]) continue;
        NSString *target = [destDir stringByAppendingPathComponent:leaf];
        FilesTransfer *item = [FilesTransfer extractArchive:arcFile entry:inner to:target explicitTarget:YES];
        item->navigateToExtractedOnSuccess = navigateOnDone;
        [batch addObject:item];
    }
    if (![batch count]) return;
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: extract-selected count=%lu archive=%@ dest=%@",
              (unsigned long)[batch count], [arcFile lastPathComponent], destDir);
    }
    [self startBatch:batch name:@"Extract" history:0];
}

- (void)extractSheetFinished:(LMFormSheet *)sheet
{
    BOOL confirmed = [sheet confirmed];
    BOOL selective = archiveExtractSelective;
    NSString *singleArc = [[pendingExtractArchiveFile retain] autorelease];
    NSArray *innerList = [[pendingExtractInnerPaths retain] autorelease];
    NSArray *multiArcs = [[pendingArchiveSources retain] autorelease];
    NSString *rawFolder = [sheet stringForKey:@"folder"];
    BOOL needsMake = NO;
    NSString *err = nil;
    NSString *destDir = confirmed
        ? [self resolveExtractSheetDirectoryInput:rawFolder outError:&err outNeedsMake:&needsMake]
        : nil;
    [self clearArchiveSheetContext];

    if (!confirmed || !destDir || err) return;
    if (needsMake) {
        if (mkdir([destDir fileSystemRepresentation], 0777) != 0 && errno != EEXIST) {
            [self showStatus:@"Could not create destination folder"];
            return;
        }
    }
    BOOL wasInsideThisArchive = ([singleArc length] > 0 && [[self currentBrowsedArchiveFile] isEqualToString:singleArc]);
    if (selective && [singleArc length] && [innerList count]) {
        [self dispatchExtractVirtualEntries:innerList fromArchive:singleArc toDirectory:destDir navigateOnDone:wasInsideThisArchive];
    } else if ([multiArcs count]) {
        [self dispatchExtractArchives:multiArcs toDirectory:destDir navigateOnDone:wasInsideThisArchive];
    }
}

- (void)presentExtractSheetForArchives:(NSArray *)archiveFiles
                            innerNodes:(NSArray *)virtualNodes
{
    if (LMWindowHasActiveSheet([self window])) return;
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    BOOL selective = ([virtualNodes count] > 0);
    NSString *primaryArc = selective
        ? [[virtualNodes firstObject] virtualArchiveFilePath]
        : [archiveFiles firstObject];
    if (![primaryArc length]) return;

    NSString *enclosing = [[primaryArc stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    NSArray *destPaths = nil;
    NSArray *destLabels = [self writableDestinationLabelsWithPreferred:enclosing
                                                         preferredNote:@"Beside archive"
                                                              outPaths:&destPaths];
    if (![destPaths count]) {
        [self showStatus:@"No writable folder is available in this workspace"];
        return;
    }

    [self clearArchiveSheetContext];
    archiveSheetIsExtract = YES;
    archiveExtractSelective = selective;
    pendingArchiveDestDirs = [destPaths copy];
    if (selective) {
        pendingExtractArchiveFile = [primaryArc copy];
        NSMutableArray *inners = [NSMutableArray arrayWithCapacity:[virtualNodes count]];
        for (FSNode *vn in virtualNodes) {
            NSString *ip = [vn virtualArchiveInnerPath];
            if ([ip length]) [inners addObject:ip];
        }
        pendingExtractInnerPaths = [inners copy];
    } else {
        pendingExtractArchiveFile = ([archiveFiles count] == 1) ? [primaryArc copy] : nil;
        pendingArchiveSources = [archiveFiles copy];
    }

    NSString *title = nil;
    NSString *explanation = nil;
    if (selective) {
        title = ([virtualNodes count] == 1)
            ? [NSString stringWithFormat:@"Extract “%@”", [[virtualNodes firstObject] name]]
            : [NSString stringWithFormat:@"Extract %lu selected items", (unsigned long)[virtualNodes count]];
        explanation = [NSString stringWithFormat:@"Extracts the selected %@ from %@ without modifying the archive.",
            [virtualNodes count] == 1 ? @"item" : @"items", [primaryArc lastPathComponent]];
    } else if ([archiveFiles count] == 1) {
        title = [NSString stringWithFormat:@"Extract “%@”", [primaryArc lastPathComponent]];
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:primaryArc error:NULL];
        NSArray *top = idx ? [idx topLevelPayloadEntries] : nil;
        if ([top count] == 1) {
            LMArchiveEntry *only = [top objectAtIndex:0];
            explanation = [NSString stringWithFormat:@"Extracts “%@” directly into the chosen folder without extra nested folders.",
                [only name]];
        } else {
            explanation = [NSString stringWithFormat:@"Places all extracted items neatly inside a “%@” folder.",
                LMArchiveStemForFilename([primaryArc lastPathComponent])];
        }
    } else {
        title = [NSString stringWithFormat:@"Extract %lu archives", (unsigned long)[archiveFiles count]];
        explanation = @"Each archive extracts cleanly without scattering loose files.";
    }

    NSString *defaultDir = [destPaths objectAtIndex:0];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window]
                                             header:[self reviewHeaderHeight]
                                              title:title
                                        explanation:explanation
                                            confirm:@"Extract"
                                             target:self
                                             action:@selector(extractSheetFinished:)];
    if (!sheet) {
        [self clearArchiveSheetContext];
        return;
    }
    activeArchiveFormSheet = sheet;
    [sheet setValidator:self];

    LMChoice *presetChoice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 260, LMSizeControl)] autorelease];
    [presetChoice addItemsWithTitles:destLabels];
    [presetChoice selectItemAtIndex:0];
    [presetChoice setTarget:self];
    [presetChoice setAction:@selector(extractPresetChoiceChanged:)];
    archiveDestinationChoice = presetChoice;
    [sheet addControl:@"preset" label:@"Destination" control:presetChoice help:nil];
    [sheet addField:@"folder"
              label:@"Folder path"
           required:YES
              value:defaultDir
               help:@"Type a new subfolder path to create it automatically."
             remedy:@"Choose a writable destination folder."];
    if (getenv("LUMEN_FILES_TEST")) {
        NSLog(@"FilesArchive: sheet=extract selective=%d default=%@", selective ? 1 : 0, defaultDir);
    }
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)extractSelectedHere:(id)sender
{
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    if ([self isBrowsingArchive]) {
        NSArray *vnodes = [self extractableSelectedVirtualNodes];
        if ([vnodes count]) [self extractSelectedFromCurrentArchive:sender];
        else [self extractAllFromCurrentArchive:sender];
        return;
    }
    NSArray *archives = [self extractableSelectedArchiveFiles];
    if (![archives count]) return;
    NSString *parentDir = [[[archives firstObject] stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    if (![self isWritableExtractionDirectory:parentDir]) {
        [self presentExtractSheetForArchives:archives innerNodes:nil];
        return;
    }
    // Check readability upfront on single archive so damaged/password archives show immediate status.
    if ([archives count] == 1) {
        NSString *idxErr = nil;
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:[archives firstObject] error:&idxErr];
        if (!idx) {
            [self showStatus:idxErr ?: @"This archive is damaged or cannot be read."];
            return;
        }
    }
    [self dispatchExtractArchives:archives toDirectory:parentDir navigateOnDone:NO];
}

- (void)extractAllFromCurrentArchive:(id)sender
{
    if (sender != extractArchiveButton && sender != [extractArchiveButton primaryButton]) {
        [extractArchiveButton acknowledgePress];
    }
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    NSString *arcFile = [self currentBrowsedArchiveFile];
    if (![arcFile length]) {
        [self extractSelectedHere:sender];
        return;
    }
    NSString *parentDir = [[arcFile stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    if (![self isWritableExtractionDirectory:parentDir]) {
        [self presentExtractSheetForArchives:[NSArray arrayWithObject:arcFile] innerNodes:nil];
        return;
    }
    [self dispatchExtractArchives:[NSArray arrayWithObject:arcFile] toDirectory:parentDir navigateOnDone:YES];
}

- (void)extractSelectedFromCurrentArchive:(id)sender
{
    if ([FilesActivity shared]->registration) {
        [self showActivity:self];
        return;
    }
    NSArray *vnodes = [self extractableSelectedVirtualNodes];
    NSString *arcFile = [self currentBrowsedArchiveFile];
    if (![vnodes count] || ![arcFile length]) return;
    NSString *parentDir = [[arcFile stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    if (![self isWritableExtractionDirectory:parentDir]) {
        [self presentExtractSheetForArchives:nil innerNodes:vnodes];
        return;
    }
    NSMutableArray *inners = [NSMutableArray arrayWithCapacity:[vnodes count]];
    for (FSNode *vn in vnodes) {
        NSString *ip = [vn virtualArchiveInnerPath];
        if ([ip length]) [inners addObject:ip];
    }
    [self dispatchExtractVirtualEntries:inners fromArchive:arcFile toDirectory:parentDir navigateOnDone:YES];
}

- (void)presentExtractDestinationSheet:(id)sender
{
    (void)sender;
    if ([self isBrowsingArchive]) {
        NSString *arcFile = [self currentBrowsedArchiveFile];
        if ([arcFile length]) {
            [self presentExtractSheetForArchives:[NSArray arrayWithObject:arcFile] innerNodes:nil];
        }
        return;
    }
    NSArray *archives = [self extractableSelectedArchiveFiles];
    if ([archives count]) {
        [self presentExtractSheetForArchives:archives innerNodes:nil];
    }
}

- (void)presentExtractSelectedDestinationSheet:(id)sender
{
    (void)sender;
    NSArray *vnodes = [self extractableSelectedVirtualNodes];
    if ([vnodes count]) {
        [self presentExtractSheetForArchives:nil innerNodes:vnodes];
    }
}

- (void)inspectorArchiveAction:(id)sender
{
    if ([self isBrowsingArchive]) {
        if ([[self extractableSelectedVirtualNodes] count] > 0) {
            [self extractSelectedFromCurrentArchive:sender];
        } else {
            [self extractAllFromCurrentArchive:sender];
        }
        return;
    }
    if ([self writableDiskImage]) {
        [self writeSelectedImage:sender];
        return;
    }
    if ([[self extractableSelectedArchiveFiles] count] > 0) {
        [self extractSelectedHere:sender];
        return;
    }
    if ([[self compressibleSelectedPaths] count] > 0) {
        [self compressSelected:sender];
    }
}

- (NSMenu *)menuForSplitButton:(LMSplitButton *)splitButton
{
    if (splitButton != extractArchiveButton || ![self isBrowsingArchive]) return nil;
    NSString *arcFile = [self currentBrowsedArchiveFile];
    if (![arcFile length]) return nil;

    NSString *parentDir = [[arcFile stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
    BOOL parentWritable = [self isWritableExtractionDirectory:parentDir];
    NSArray *vnodes = [self extractableSelectedVirtualNodes];

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Extract"] autorelease];
    [menu setAutoenablesItems:NO];

    NSString *hereTitle = parentWritable
        ? [NSString stringWithFormat:@"Extract All to %@", [self favoriteName:parentDir]]
        : @"Extract All…";
    NSMenuItem *allHere = [menu addItemWithTitle:hereTitle
                                          action:@selector(extractAllFromCurrentArchive:)
                                   keyEquivalent:@""];
    [allHere setTarget:self];
    [allHere setEnabled:YES];

    NSMenuItem *allTo = [menu addItemWithTitle:@"Extract to Folder…"
                                        action:@selector(presentExtractDestinationSheet:)
                                 keyEquivalent:@""];
    [allTo setTarget:self];
    [allTo setEnabled:YES];

    [menu addItem:[NSMenuItem separatorItem]];
    NSString *selHereTitle = ([vnodes count] > 1)
        ? [NSString stringWithFormat:@"Extract %lu Selected Items", (unsigned long)[vnodes count]]
        : @"Extract Selected";
    NSMenuItem *selHere = [menu addItemWithTitle:selHereTitle
                                          action:@selector(extractSelectedFromCurrentArchive:)
                                   keyEquivalent:@""];
    [selHere setTarget:self];
    [selHere setEnabled:([vnodes count] > 0)];

    NSMenuItem *selTo = [menu addItemWithTitle:@"Extract Selected to Folder…"
                                        action:@selector(presentExtractSelectedDestinationSheet:)
                                 keyEquivalent:@""];
    [selTo setTarget:self];
    [selTo setEnabled:([vnodes count] > 0)];

    return menu;
}

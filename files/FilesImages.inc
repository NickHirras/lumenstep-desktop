// SPDX-License-Identifier: GPL-2.0-or-later
// Open Image, Write Image to Drive…, Create Disk Image… and Format Drive… in LumenFiles.

- (NSString *)selectedDiskImage
{
    NSArray *sel = [self selectedNodes];
    if (!installedSession() || [sel count] != 1 || [self isBrowsingArchive]) return nil;
    FSNode *node = [sel firstObject];
    return [node isDiskImage] ? LMFSReal([node path]) : nil;
}

- (NSString *)writableDiskImage
{
    NSString *image = isTrashDirectory([self currentPath]) ? nil : [self selectedDiskImage];
    return image && !remoteRoot(image) ? image : nil;
}

// Drives answer from another process, and the image or the folders may be on
// a drive that answers late, so nothing here is asked on the main thread.
// Everything the sheets say about them is read now and handed over.
- (void)findDrives:(NSMutableDictionary *)request
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil, *path = [request objectForKey:@"path"];
    NSArray *drives = attachedDrives(&failure);
    if (drives) [request setObject:drives forKey:@"drives"];
    if (failure) [request setObject:failure forKey:@"failure"];
    if ([[request objectForKey:@"next"] isEqual:@"presentWriteImage:"]) {
        FilesInstaller *installer = [drives count] ? installerInImage(path) : nil;
        if (installer) [request setObject:installer forKey:@"installer"];
        NSMutableArray *refusals = [NSMutableArray array];
        for (FilesDrive *drive in drives)
            [refusals addObject:[drive refusalForImage:path installer:installer] ?: (id)[NSNull null]];
        [request setObject:refusals forKey:@"refusals"];
        struct stat st;
        [request setObject:[NSNumber numberWithUnsignedLongLong:stat([path fileSystemRepresentation],&st) ? 0 : st.st_size]
            forKey:@"size"];
        FilesImageTraits traits = imageTraitsAtPath(path);
        [request setObject:[NSNumber numberWithBool:traits.disc && !traits.startsFromDrive] forKey:@"forDisc"];
        NSString *stamp = fileStamp(path,NO);
        if (stamp) [request setObject:stamp forKey:@"stamp"];
    }
    if ([[request objectForKey:@"next"] isEqual:@"presentFormat:"]) {
        NSMutableArray *refusals = [NSMutableArray array], *formats = [NSMutableArray array];
        for (FilesDrive *drive in drives) {
            [refusals addObject:[drive refusalForFormat] ?: (id)[NSNull null]];
            [formats addObject:[drive formats]];
        }
        [request setObject:refusals forKey:@"refusals"];
        [request setObject:formats forKey:@"formats"];
    }
    if (![[request objectForKey:@"next"] isEqual:@"presentWriteImage:"]) {
        // Which drives hold each folder, and the room each folder has.
        NSMutableDictionary *held = [NSMutableDictionary dictionary], *room = [NSMutableDictionary dictionary];
        NSArray *folders = [request objectForKey:@"folders"] ?: [NSArray array];
        for (NSString *folder in path ? [folders arrayByAddingObject:path] : folders) {
            NSMutableArray *holders = [NSMutableArray array];
            for (FilesDrive *drive in drives) if ([drive holds:folder]) [holders addObject:drive];
            [held setObject:holders forKey:folder];
            struct statfs space;
            if (!statfs([folder fileSystemRepresentation],&space))
                [room setObject:[NSArray arrayWithObjects:
                    [NSNumber numberWithUnsignedLongLong:(unsigned long long)space.f_bavail * space.f_bsize],
                    [NSNumber numberWithLong:(long)space.f_type],nil] forKey:folder];
        }
        [request setObject:held forKey:@"held"];
        [request setObject:room forKey:@"room"];
    }
    [self performSelectorOnMainThread:NSSelectorFromString([request objectForKey:@"next"]) withObject:request waitUntilDone:NO];
    [pool drain];
}

- (void)findDrivesFor:(NSString *)path then:(SEL)next
{
    if (findingDrives || LMWindowHasActiveSheet([self window])) return;
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    findingDrives = YES;
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        NSStringFromSelector(next),@"next",path,@"path",nil];
    if (sel_isEqual(next,@selector(presentCreateImage:))) {
        NSArray *folders = nil;
        NSArray *labels = [self writableDestinationLabelsWithPreferred:nil preferredNote:nil outPaths:&folders];
        [request setObject:folders ?: [NSArray array] forKey:@"folders"];
        [request setObject:labels ?: [NSArray array] forKey:@"labels"];
    }
    [NSThread detachNewThreadSelector:@selector(findDrives:) toTarget:self withObject:request];
}

- (void)clearImageSheet
{
    imageSheet = nil;
    imageDriveChoice = imageFolderChoice = formatUseChoice = nil;
    [formatUses release]; formatUses = nil;
    [imageDrives release]; imageDrives = nil;
    [imageFolders release]; imageFolders = nil;
    [imagePath release]; imagePath = nil;
    [imageStamp release]; imageStamp = nil;
    [imageInstaller release]; imageInstaller = nil;
    [imageHeld release]; imageHeld = nil;
    [imageRoom release]; imageRoom = nil;
}

// As the drives said when the sheet was made. Never asks the disk.
- (BOOL)imageDrive:(FilesDrive *)drive holds:(NSString *)folder
{
    return drive && [[imageHeld objectForKey:folder] indexOfObjectIdenticalTo:drive] != NSNotFound;
}

- (BOOL)canPresentImageSheet { return [self window] && !LMWindowHasActiveSheet([self window]) && ![FilesActivity shared]->registration; }

- (FilesDrive *)chosenImageDrive
{
    NSInteger i = [imageDriveChoice indexOfSelectedItem];
    return i >= 0 && (NSUInteger)i < [imageDrives count] ? [imageDrives objectAtIndex:i] : nil;
}

- (LMChoice *)imageChoice:(NSArray *)titles selected:(NSUInteger)index
{
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0,0,260,LMSizeControl)] autorelease];
    // addItemsWithTitles: drops a repeated title, and two sticks can be alike.
    for (NSString *title in titles) {
        NSString *label = title;
        for (int n = 2; [choice indexOfItemWithTitle:label] >= 0; n++) label = [title stringByAppendingFormat:@" (%d)",n];
        [choice addItemWithTitle:label];
    }
    [choice selectItemAtIndex:index];
    return choice;
}

// --- Open ---

- (void)openDiskImageWorker:(NSString *)path
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil, *folder = openDiskImage(path,NULL,&failure);
    [self performSelectorOnMainThread:@selector(diskImageOpened:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:
        path,@"path",folder ?: @"",@"folder",failure ?: @"",@"failure",nil] waitUntilDone:NO];
    [pool drain];
}

- (void)openDiskImageAtPath:(NSString *)path
{
    if (openingImage) return;
    if (remoteRoot(path)) { [self showStatus:@"Copy this image to your computer to open it"]; return; }
    openingImage = YES;
    [self showStatus:[NSString stringWithFormat:@"Opening %@…",[path lastPathComponent]]];
    [NSThread detachNewThreadSelector:@selector(openDiskImageWorker:) toTarget:self withObject:path];
}

- (void)diskImageOpened:(NSDictionary *)result
{
    openingImage = NO;
    NSString *path = [result objectForKey:@"path"], *folder = [result objectForKey:@"folder"];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: opened %@ at %@ %@",path,folder,[result objectForKey:@"failure"]);
    if (![folder length]) { [self showStatus:[result objectForKey:@"failure"]]; return; }
    LMRecentRecord(path,@"Files");
    [self checkDrives:nil];
    if ([self window] && !LMWindowHasActiveSheet([self window])) [self navigate:folder record:YES];
}

- (void)openSelectedImage:(id)sender
{
    (void)sender;
    NSString *image = [self selectedDiskImage];
    if (image) [self openDiskImageAtPath:image];
}

// Enter opens an image here unless the user gave images to another app.
- (BOOL)opensDiskImage:(FSNode *)node
{
    if (!installedSession() || ![node isDiskImage]) return NO;
    NSString *type = filesContentTypeForNode(node), *owner = nil;
    if ([type length]) filesHandlersForContentType(type,&owner,NULL);
    return ![owner length] || [owner isEqual:@"org.lumenstep.files.desktop"];
}

// --- Write ---

- (void)writeSelectedImage:(id)sender
{
    (void)sender;
    NSString *image = [self writableDiskImage];
    if (image) [self findDrivesFor:image then:@selector(presentWriteImage:)];
}

- (void)presentWriteImage:(NSDictionary *)found
{
    findingDrives = NO;
    if (![self canPresentImageSheet]) return;
    NSString *image = [found objectForKey:@"path"], *name = [image lastPathComponent];
    FilesInstaller *installer = [found objectForKey:@"installer"];
    NSMutableArray *usable = [NSMutableArray array], *refused = [NSMutableArray array];
    NSArray *drives = [found objectForKey:@"drives"], *refusals = [found objectForKey:@"refusals"];
    for (NSUInteger i = 0; i < [drives count]; i++) {
        id why = i < [refusals count] ? [refusals objectAtIndex:i] : nil;
        if (!why || why == [NSNull null]) [usable addObject:[drives objectAtIndex:i]];
        else if (![refused containsObject:why]) [refused addObject:why];
    }
    NSString *reasons = [refused componentsJoinedByString:@"\n"];
    if (![usable count]) {
        NSString *message = [found objectForKey:@"failure"];
        if (!message) message = [@"Connect a USB drive or insert a blank disc, then choose Write Image to Drive again."
            stringByAppendingString:[refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""];
        [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"No drive to write to"
            explanation:message confirm:nil target:nil action:NULL];
        return;
    }
    unsigned long long size = [[found objectForKey:@"size"] unsignedLongLongValue];
    NSString *message = [NSString stringWithFormat:@"The image takes %@. You can check what will be erased before anything is written.%@%@",
        diskSize(installer ? installer->needs : size),[refused count] ? @"\n\n" : @"",reasons];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:[NSString stringWithFormat:@"Write “%@” to a drive",name] explanation:message
        confirm:@"Continue" target:self action:@selector(writeImageChosen:)];
    if (!sheet) return;
    imageSheet = sheet;
    imagePath = [image copy];
    imageStamp = [[found objectForKey:@"stamp"] copy];
    imageForDisc = [[found objectForKey:@"forDisc"] boolValue];
    imageInstaller = [installer retain];
    imageDrives = [usable copy];
    imageDriveChoice = [self imageChoice:[usable valueForKey:@"label"] selected:0];
    [sheet addControl:@"drive" label:@"Write to" control:imageDriveChoice help:nil];
    [[self window] makeFirstResponder:imageDriveChoice];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: write sheet %@",[[usable valueForKey:@"label"] componentsJoinedByString:@" | "]);
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)writeImageChosen:(LMFormSheet *)sheet
{
    FilesDrive *drive = [[[self chosenImageDrive] retain] autorelease];
    FilesInstaller *installer = [[imageInstaller retain] autorelease];
    NSString *image = [[imagePath retain] autorelease], *name = [image lastPathComponent];
    NSString *stamp = [[imageStamp retain] autorelease];
    BOOL forDisc = imageForDisc;
    [self clearImageSheet];
    if (![sheet confirmed] || !drive) return;
    [reviewedDiskJob release];
    // Both ends are fixed here, as they were read when the drives were found.
    // The review and the job use this same item.
    reviewedDiskJob = [[FilesTransfer writeImage:image as:stamp toDrive:drive installer:installer] retain];
    BOOL erases = !drive->blank;
    NSMutableString *message = [NSMutableString string];
    if (!erases) [message appendFormat:@"The blank %@ will be filled with this image.",drive->media];
    else if ([drive->volumes count])
        [message appendFormat:@"Everything on %@ will be lost, including “%@”. This can’t be undone.",
            drive->optical ? @"the disc" : @"this drive",[drive->volumes componentsJoinedByString:@"”, “"]];
    else [message appendFormat:@"Everything on %@ will be lost. This can’t be undone.",drive->optical ? @"the disc" : @"this drive"];
    [message appendFormat:@"\n\nDrive\n%@\n%@\n\nImage\n%@",[drive label],drive->device,image];
    if (reviewedDiskJob->installer)
        [message appendString:@"\n\nThis is a Windows installer. Its files are set up so that a PC can start from the drive. "
            "PCs without UEFI, mostly from before 2012, can’t."];
    else if (!drive->optical && forDisc)
        [message appendString:@"\n\nThis image is made for a disc. A computer may not start from it on a USB drive."];
    if (!drive->optical && !reviewedDiskJob->installer) [message appendString:@"\n\nYou may be asked for your password."];
    LMReview *review = [LMReview presentIn:[self window] header:[self reviewHeaderHeight]
        title:erases ? [NSString stringWithFormat:@"Erase “%@” and write “%@”?",drive->title,name]
            : [NSString stringWithFormat:@"Write “%@” to the disc?",name]
        explanation:message confirm:erases ? @"Erase and Write" : @"Write Disc" target:self action:@selector(writeImageReviewed:)];
    if (!erases) [review setConstructive:YES];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: review %@",drive->device);
}

- (void)writeImageReviewed:(LMReview *)review
{
    FilesTransfer *item = [reviewedDiskJob autorelease];
    reviewedDiskJob = nil;
    if (![review confirmed] || !item) return;
    if ([item->drive holdsPath:[self currentPath]]) [self navigate:NSHomeDirectory() record:YES];
    [self startBatch:[NSArray arrayWithObject:item] name:@"Write Image" history:0];
}

// --- Create ---

- (void)createDiskImage:(id)sender
{
    (void)sender;
    [self findDrivesFor:[self currentPath] then:@selector(presentCreateImage:)];
}
- (void)createContextDiskImage:(id)sender
{
    (void)sender;
    [self findDrivesFor:contextTargetPath then:@selector(presentCreateImage:)];
}

- (NSString *)imageNameFor:(FilesDrive *)drive
{
    NSString *stem = [drive->volumes count] == 1 ? [drive->volumes firstObject] : drive->title;
    stem = [[stem stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@". "]];
    return [([stem length] ? stem : @"Drive") stringByAppendingPathExtension:drive->optical ? @"iso" : @"img"];
}

- (NSString *)chosenImageFolder
{
    NSInteger i = [imageFolderChoice indexOfSelectedItem];
    return i >= 0 && (NSUInteger)i < [imageFolders count] ? [imageFolders objectAtIndex:i] : nil;
}

- (void)offerImageName
{
    FilesDrive *drive = [self chosenImageDrive];
    NSString *folder = [self chosenImageFolder];
    if (!drive || !folder) return;
    NSString *name = [uniqueDestinationPath(folder,[self imageNameFor:drive]) lastPathComponent];
    [imageSheet setString:name forKey:@"name"];
    [imageSheet revalidateKey:@"name"];
}
- (void)imageDriveChanged:(id)sender { (void)sender; [self offerImageName]; }
- (void)imageFolderChanged:(id)sender { (void)sender; [imageSheet revalidateKey:@"name"]; }

- (NSString *)imageFormErrorForKey:(NSString *)key value:(NSString *)value
{
    if (formatUseChoice) {
        NSString *problem = nil;
        const FilesFormat *format = [self chosenFormat];
        if ([key isEqual:@"name"] && format) formatVolumeName(format,value,&problem);
        return problem;
    }
    FilesDrive *drive = [self chosenImageDrive];
    NSString *folder = [self chosenImageFolder];
    if (![key isEqual:@"name"] || !drive) return nil;
    NSString *name = [value ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *extension = drive->optical ? @"iso" : @"img";
    if ([name rangeOfString:@"/"].location != NSNotFound) return @"A name can’t include slashes.";
    if (![[[name pathExtension] lowercaseString] isEqual:extension] || ![[name stringByDeletingPathExtension] length])
        return [NSString stringWithFormat:@"Enter a name that ends in .%@.",extension];
    if (!folder || ![self isWritableExtractionDirectory:folder]) return @"Files can’t be saved in that folder.";
    if ([self imageDrive:drive holds:folder]) return @"Save the image somewhere other than the drive it is made from.";
    // The room the folder had when the sheet was made. The job checks again.
    NSArray *room = [imageRoom objectForKey:folder];
    if (room) {
        unsigned long long available = [[room objectAtIndex:0] unsignedLongLongValue];
        if (available < drive->size)
            return [NSString stringWithFormat:@"The image needs %@ and this folder has %@ available.",diskSize(drive->size),diskSize(available)];
        if ([[room objectAtIndex:1] longValue] == 0x4d44 && drive->size >= 1ULL << 32) return @"That folder’s drive can’t hold files over 4 GB.";
    }
    if (LMFSExists([folder stringByAppendingPathComponent:name],NULL))
        return [NSString stringWithFormat:@"“%@” already exists in %@.",name,[self favoriteName:folder]];
    return nil;
}

- (void)presentCreateImage:(NSDictionary *)found
{
    findingDrives = NO;
    if (![self canPresentImageSheet]) return;
    NSMutableArray *usable = [NSMutableArray array], *refused = [NSMutableArray array];
    NSUInteger preferred = 0;
    NSDictionary *held = [found objectForKey:@"held"];
    NSArray *here = [found objectForKey:@"path"] ? [held objectForKey:[found objectForKey:@"path"]] : nil;
    for (FilesDrive *drive in [found objectForKey:@"drives"]) {
        NSString *why = [drive refusalAsSource];
        if (why) { [refused addObject:why]; continue; }
        if ([here indexOfObjectIdenticalTo:drive] != NSNotFound) preferred = [usable count];
        [usable addObject:drive];
    }
    NSString *reasons = [refused componentsJoinedByString:@"\n"];
    if (![usable count]) {
        NSString *message = [found objectForKey:@"failure"];
        if (!message) message = [@"Connect a USB drive or insert a disc, then choose Create Disk Image again."
            stringByAppendingString:[refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""];
        [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"No drive to make an image of"
            explanation:message confirm:nil target:nil action:NULL];
        return;
    }
    NSArray *folders = [found objectForKey:@"folders"], *labels = [found objectForKey:@"labels"];
    if (![folders count]) { [self showStatus:@"No writable folder is available"]; return; }
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:@"Create a disk image" explanation:[@"The image is an exact copy of the whole drive in one file, including space that looks "
            "empty. The drive closes while it is copied, and nothing on it changes." stringByAppendingString:
            [refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""]
        confirm:@"Create Image" target:self action:@selector(createImageChosen:)];
    if (!sheet) return;
    imageSheet = sheet;
    imageDrives = [usable copy];
    imageFolders = [folders copy];
    imageHeld = [held copy];
    imageRoom = [[found objectForKey:@"room"] copy];
    [sheet setValidator:self];
    imageDriveChoice = [self imageChoice:[usable valueForKey:@"label"] selected:preferred];
    [imageDriveChoice setTarget:self];
    [imageDriveChoice setAction:@selector(imageDriveChanged:)];
    [sheet addControl:@"drive" label:@"Drive" control:imageDriveChoice help:nil];
    [sheet addField:@"name" label:@"Image name" required:YES value:@"" help:nil remedy:@"Enter a name for the image."];
    NSUInteger folder = 0;
    while (folder + 1 < [folders count] && [self imageDrive:[self chosenImageDrive] holds:[folders objectAtIndex:folder]]) folder++;
    imageFolderChoice = [self imageChoice:labels selected:folder];
    [imageFolderChoice setTarget:self];
    [imageFolderChoice setAction:@selector(imageFolderChanged:)];
    [sheet addControl:@"folder" label:@"Save in" control:imageFolderChoice help:nil];
    [self offerImageName];
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[[[sheet stringForKey:@"name"] stringByDeletingPathExtension] length])];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: create sheet %@ as %@",[[self chosenImageDrive] label],[sheet stringForKey:@"name"]);
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)createImageChosen:(LMFormSheet *)sheet
{
    FilesDrive *drive = [[[self chosenImageDrive] retain] autorelease];
    NSString *folder = [[[self chosenImageFolder] retain] autorelease];
    NSString *name = [[sheet stringForKey:@"name"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self clearImageSheet];
    if (![sheet confirmed] || !drive || !folder || ![name length]) return;
    if (!drive->optical && [drive holdsPath:[self currentPath]]) [self navigate:folder record:YES];
    [self make:[NSDictionary dictionaryWithObjectsAndKeys:@"image",@"make",@"Create Image",@"title",
        drive,@"drive",folder,@"folder",name,@"name",nil] at:folder];
}

// --- Format ---

- (void)formatDrive:(id)sender
{
    (void)sender;
    [self findDrivesFor:[self currentPath] then:@selector(presentFormat:)];
}
- (void)formatContextDrive:(id)sender
{
    (void)sender;
    [self findDrivesFor:contextTargetPath then:@selector(presentFormat:)];
}

- (const FilesFormat *)chosenFormat
{
    NSInteger drive = [imageDriveChoice indexOfSelectedItem], use = [formatUseChoice indexOfSelectedItem];
    NSArray *uses = drive >= 0 && (NSUInteger)drive < [formatUses count] ? [formatUses objectAtIndex:drive] : nil;
    return use >= 0 && (NSUInteger)use < [uses count] ? &diskFormats[[[uses objectAtIndex:use] intValue]] : NULL;
}

- (void)formatUseChanged:(id)sender
{
    (void)sender;
    const FilesFormat *format = [self chosenFormat];
    if (!format) return;
    [imageSheet setHelp:format->note forKey:@"use"];
    // A name can be right for one use and too long for another.
    if ([[imageSheet stringForKey:@"name"] length]) [imageSheet revalidateKey:@"name"];
}

// What the chosen drive can be used with, and a name to start from: its own
// when the drive has one that fits, so formatting doesn't rename it unasked.
- (void)formatDriveChanged:(id)sender
{
    (void)sender;
    FilesDrive *drive = [self chosenImageDrive];
    NSInteger index = [imageDriveChoice indexOfSelectedItem];
    if (!drive || index < 0) return;
    const FilesFormat *before = [self chosenFormat];
    [formatUseChoice removeAllItems];
    for (NSNumber *use in [formatUses objectAtIndex:index]) {
        const FilesFormat *format = &diskFormats[[use intValue]];
        [formatUseChoice addItemWithTitle:format->use];
        if (format == before) [formatUseChoice selectItemAtIndex:[formatUseChoice numberOfItems] - 1];
    }
    const FilesFormat *format = [self chosenFormat];
    NSString *kept = [drive->volumes count] == 1 ? formatVolumeName(format,[drive->volumes firstObject],NULL) : nil;
    [imageSheet setString:kept ?: formatVolumeName(format,@"Untitled",NULL) forKey:@"name"];
    [self formatUseChanged:nil];
}

- (void)presentFormat:(NSDictionary *)found
{
    findingDrives = NO;
    if (![self canPresentImageSheet]) return;
    NSMutableArray *usable = [NSMutableArray array], *uses = [NSMutableArray array], *refused = [NSMutableArray array];
    NSArray *drives = [found objectForKey:@"drives"], *refusals = [found objectForKey:@"refusals"];
    NSArray *here = [found objectForKey:@"path"] ? [[found objectForKey:@"held"] objectForKey:[found objectForKey:@"path"]] : nil;
    NSUInteger preferred = 0;
    for (NSUInteger i = 0; i < [drives count]; i++) {
        id why = [refusals objectAtIndex:i];
        if (why != [NSNull null]) { [refused addObject:why]; continue; }
        if ([here indexOfObjectIdenticalTo:[drives objectAtIndex:i]] != NSNotFound) preferred = [usable count];
        [usable addObject:[drives objectAtIndex:i]];
        [uses addObject:[[found objectForKey:@"formats"] objectAtIndex:i]];
    }
    NSString *reasons = [refused componentsJoinedByString:@"\n"];
    if (![usable count]) {
        NSString *message = [found objectForKey:@"failure"];
        if (!message) message = [@"Connect a USB drive or memory card, then choose Format Drive again."
            stringByAppendingString:[refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""];
        [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"No drive to format"
            explanation:message confirm:nil target:nil action:NULL];
        return;
    }
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:@"Format a drive" explanation:[@"Formatting erases a drive and gets it ready for where you will use it. "
            "You can check what will be erased before anything changes." stringByAppendingString:
            [refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""]
        confirm:@"Continue" target:self action:@selector(formatChosen:)];
    if (!sheet) return;
    imageSheet = sheet;
    imageDrives = [usable copy];
    formatUses = [uses copy];
    [sheet setValidator:self];
    imageDriveChoice = [self imageChoice:[usable valueForKey:@"label"] selected:preferred];
    [imageDriveChoice setTarget:self];
    [imageDriveChoice setAction:@selector(formatDriveChanged:)];
    [sheet addControl:@"drive" label:@"Drive" control:imageDriveChoice help:nil];
    formatUseChoice = [self imageChoice:[NSArray array] selected:0];
    [formatUseChoice setTarget:self];
    [formatUseChoice setAction:@selector(formatUseChanged:)];
    [sheet addControl:@"use" label:@"Use with" control:formatUseChoice help:nil];
    [sheet addField:@"name" label:@"Name" required:YES value:@"" help:nil remedy:@"Enter a name for the drive."];
    [self formatDriveChanged:nil];
    [[self window] makeFirstResponder:formatUseChoice];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: format sheet %@ as %@ for %@",[[self chosenImageDrive] label],
        [sheet stringForKey:@"name"],[formatUseChoice titleOfSelectedItem]);
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)formatChosen:(LMFormSheet *)sheet
{
    FilesDrive *drive = [[[self chosenImageDrive] retain] autorelease];
    const FilesFormat *format = [self chosenFormat];
    NSString *name = format ? formatVolumeName(format,[sheet stringForKey:@"name"],NULL) : nil;
    [self clearImageSheet];
    if (![sheet confirmed] || !drive || !name) return;
    [reviewedDiskJob release];
    // The drive is fixed here, as it was when the drives were found. The
    // review and the job use this same item.
    reviewedDiskJob = [[FilesTransfer formatDrive:drive for:format name:name] retain];
    NSString *loss = [drive->volumes count] ? [NSString stringWithFormat:@"Everything on this drive will be lost, including “%@”. "
        "This can’t be undone.",[drive->volumes componentsJoinedByString:@"”, “"]] : @"Everything on this drive will be lost. This can’t be undone.";
    [LMReview presentIn:[self window] header:[self reviewHeaderHeight]
        title:[NSString stringWithFormat:@"Erase and format “%@”?",drive->title]
        explanation:[NSString stringWithFormat:@"%@\n\nDrive\n%@\n%@\n\nNew name\n%@\n\nUse with\n%@ (%@)",
            loss,[drive label],drive->device,name,format->use,format->name]
        confirm:@"Erase and Format" target:self action:@selector(formatReviewed:)];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: format review %@ as %@ (%@)",drive->device,name,format->name);
}

- (void)formatReviewed:(LMReview *)review
{
    FilesTransfer *item = [reviewedDiskJob autorelease];
    reviewedDiskJob = nil;
    if (![review confirmed] || !item) return;
    if ([item->drive holdsPath:[self currentPath]]) [self navigate:NSHomeDirectory() record:YES];
    [self startBatch:[NSArray arrayWithObject:item] name:@"Format Drive" history:0];
}
